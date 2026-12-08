#!/usr/bin/env python3
"""Independently verify a completed D2 copy against its preparation manifest."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import stat
import unicodedata
from uuid import UUID


STAGE_PREFIXES = (".OpenCommanderExclusive-", ".OpenCommanderTransfer-", ".OpenCommanderJob-")


def normalized(path):
    return unicodedata.normalize("NFC", path.as_posix())


def inventory(root, excluded):
    files, directories = {}, {}
    for parent, children, names in os.walk(root, followlinks=False, onerror=raise_walk_error):
        parent = Path(parent)
        for child in list(children):
            path = parent / child
            if path in excluded:
                children.remove(child)
                continue
            key = normalized(path.relative_to(root))
            if key in directories or key in files:
                raise ValueError(f"Duplicate canonical directory: {path}")
            directories[key] = directory_identity(path)
        for name in names:
            path = parent / name
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode):
                raise ValueError(f"Expected a regular file: {path}")
            key = normalized(path.relative_to(root))
            if key in files or key in directories:
                raise ValueError(f"Duplicate canonical file: {path}")
            files[key] = (path, file_identity(info))
    return files, directories


def raise_walk_error(error):
    raise error


def file_identity(info):
    return (info.st_dev, info.st_ino, stat.S_IFMT(info.st_mode), info.st_size,
            info.st_mtime_ns, info.st_ctime_ns)


def directory_identity(path):
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode):
        raise ValueError(f"Expected a directory: {path}")
    return info.st_dev, info.st_ino


def verify_file(path, entry):
    digest = hashlib.sha256()
    size = 0
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as stream:
        before = os.fstat(fd)
        if not stat.S_ISREG(before.st_mode) or before.st_size != entry["bytes"]:
            raise ValueError(f"Unexpected file type or size: {path}")
        # SMB can return a different change time immediately after close.
        # Compare the path and descriptor while the same handle is open.
        listed = path.lstat()
        if file_identity(listed) != file_identity(before):
            raise ValueError(f"File changed before verification: {path}")
        for block in iter(lambda: stream.read(1024**2), b""):
            size += len(block)
            digest.update(block)
        after = os.fstat(fd)
        current = path.lstat()
        if (size != entry["bytes"] or digest.hexdigest() != entry["sha256"]
                or file_identity(before) != file_identity(after) or file_identity(after) != file_identity(current)):
            raise ValueError(f"SHA-256, size or file identity mismatch: {path}")
        verified = file_identity(after)
    settled = file_identity(path.lstat())
    # A read-only SMB handle can refresh the reported change time on close.
    # Keep the post-close stamp for the final pass, but require the verified
    # inode, size and modification time to survive that transition.
    if settled[:-1] != verified[:-1]:
        raise ValueError(f"File changed after closing its verification handle: {path}")
    return settled


def require_current_inventory(root, expected, excluded=()):
    root_identity, files, directories = expected
    actual_files, actual_directories = inventory(root, excluded)
    if (root_identity != directory_identity(root) or actual_files != files
            or actual_directories != directories):
        raise ValueError(f"File inventory changed during verification: {root}")


def verify(root, entries, directories, excluded=(), source_files=()):
    root_identity = directory_identity(root)
    files, actual_directories = inventory(root, excluded)
    if files.keys() != entries.keys():
        raise ValueError(f"{root}: {len(entries.keys() - files.keys())} missing and "
                         f"{len(files.keys() - entries.keys())} unexpected files")
    if actual_directories.keys() != directories:
        raise ValueError(f"{root}: missing or unexpected directories")
    identities = set()
    verified_files = {}
    for index, (name, entry) in enumerate(entries.items(), 1):
        path, listed = files[name]
        stamp = verify_file(path, entry)
        if stamp[:4] != listed[:4]:
            raise ValueError(f"File identity changed after enumeration: {path}")
        identity = stamp[:2]
        if identity in source_files:
            raise ValueError(f"Destination shares a file with the source: {path}")
        identities.add(identity)
        verified_files[name] = (path, stamp)
        if index % 5000 == 0:
            print(f"{root}: verified {index} files", flush=True)
    verified = root_identity, verified_files, actual_directories
    require_current_inventory(root, verified, excluded)
    return identities, verified


def verify_pair(source, destination, entries, directories, destination_journals=()):
    identities, verified_source = verify(source, entries, directories)
    _, verified_destination = verify(destination, entries, directories, destination_journals,
                                     source_files=identities)
    require_current_inventory(source, verified_source)
    require_current_inventory(destination, verified_destination, destination_journals)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("destination", type=Path,
                        help="Copy root containing the large file and Mixed")
    parser.add_argument("--job", choices=["Large2GiB.bin", "Large200MB.bin", "Mixed"],
                        help="Independently verify only the selected job in an incomplete run")
    parser.add_argument("--journal", type=Path, action="append", default=[],
                        help="Exact private staging directory reported for a completed destination job")
    args = parser.parse_args()
    if args.job and args.journal:
        parser.error("--journal applies to the full copy root only")
    manifest = json.loads(args.manifest.read_text())
    profile = manifest.get("profile", "full")
    if profile not in ("full", "500MB"):
        parser.error("Unknown D2 profile")
    large_file = "Large2GiB.bin" if profile == "full" else "Large200MB.bin"
    if args.job and args.job not in (large_file, "Mixed"):
        parser.error(f"The {profile} profile uses {large_file}")
    source = Path(manifest["source"]).resolve(strict=True)
    destination = args.destination.resolve(strict=True)
    if source == destination or source in destination.parents or destination in source.parents:
        parser.error("Source and destination must be disjoint")
    journals = set()
    for journal in args.journal:
        resolved = journal.resolve(strict=True)
        prefix = next((item for item in STAGE_PREFIXES if resolved.name.startswith(item)), None)
        if (journal.is_symlink() or not stat.S_ISDIR(journal.lstat().st_mode)
                or destination not in resolved.parents or prefix is None):
            parser.error(f"Invalid private staging directory: {journal}")
        try:
            UUID(resolved.name.removeprefix(prefix))
        except ValueError:
            parser.error(f"Invalid private staging directory ID: {journal}")
        journals.add(resolved)
    entries = {normalized(Path(row["path"])): row for row in manifest["manifest"]}
    total_bytes = sum(row["bytes"] for row in entries.values())
    if profile == "full":
        valid_sizes = (entries.get(large_file, {}).get("bytes") == 2 * 1024**3
                       and total_bytes >= 7 * 1024**3)
    else:
        valid_sizes = (entries.get(large_file, {}).get("bytes") == 200_000_000
                       and total_bytes == 500_000_000)
    if (len(entries) != 20_004 or len(manifest["manifest"]) != len(entries)
            or not valid_sizes
            or any(not name.startswith("Mixed/") and name != large_file for name in entries)
            or sum(row["bytes"] >= 1024**2 for row in entries.values()) != 4):
        parser.error(f"Expected the complete 20,004-file {profile} D2 manifest")
    directories = {normalized(parent) for name in entries
                   for parent in Path(name).parents if parent != Path(".")}
    directories.update(f"Mixed/{group}/Empty" for group in "ABC")
    if args.job == "Mixed":
        entries = {name.removeprefix("Mixed/"): row for name, row in entries.items() if name.startswith("Mixed/")}
        directories = {name.removeprefix("Mixed/") for name in directories if name.startswith("Mixed/")}
        source_folder = source / args.job
        destination_folder = destination / args.job
        for folder in (source_folder, destination_folder):
            if not stat.S_ISDIR(folder.lstat().st_mode):
                raise ValueError(f"Expected a directory: {folder}")
        verify_pair(source_folder, destination_folder, entries, directories)
    elif args.job == large_file:
        entries = {args.job: entries[args.job]}
        directories = set()
        source_path, target_path = source / args.job, destination / args.job
        source_before = file_identity(source_path.lstat())
        target_before = file_identity(target_path.lstat())
        source_stamp = verify_file(source_path, entries[args.job])
        target_stamp = verify_file(target_path, entries[args.job])
        if source_stamp[:2] == target_stamp[:2]:
            raise ValueError(f"Destination shares a file with the source: {target_path}")
        if (source_stamp[:4] != source_before[:4] or target_stamp[:4] != target_before[:4]
                or file_identity(source_path.lstat()) != source_stamp
                or file_identity(target_path.lstat()) != target_stamp):
            raise ValueError("Large file changed during verification")
    else:
        verify_pair(source, destination, entries, directories, journals)
    print(json.dumps({"profile": profile, "files_per_root": len(entries), "directories_per_root": len(directories),
                      "bytes_per_root": sum(entry["bytes"] for entry in entries.values()),
                      "excluded_journals": sorted(str(path) for path in journals),
                      **({"job": args.job} if args.job else {}),
                      "checksums_match": True}))


if __name__ == "__main__":
    main()
