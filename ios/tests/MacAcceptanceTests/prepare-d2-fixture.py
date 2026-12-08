#!/usr/bin/env python3
"""Prepare a D2 workload in new, private test directories."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import time
import uuid


GIB = 1024**3
MIB = 1024**2
TEMP_PARENT = Path("/private/tmp")
EVIDENCE_DIRECTORY = (
    Path(__file__).resolve().parents[3]
    / "ntfs/NTFS3G/.build-native/acceptance-20261030"
)


def verify_written_file(path, size, expected_digest):
    digest = hashlib.sha256()
    observed_size = 0
    with path.open("rb") as stream:
        for piece in iter(lambda: stream.read(MIB), b""):
            observed_size += len(piece)
            digest.update(piece)
    if observed_size != size or digest.hexdigest() != expected_digest:
        raise RuntimeError(f"Test file read-back does not match written data: {path}")


def write_file(source, relative, size, block):
    path = source / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    digest = hashlib.sha256()
    with path.open("xb") as stream:
        remaining = size
        while remaining:
            piece = block[:min(remaining, len(block))]
            stream.write(piece)
            digest.update(piece)
            remaining -= len(piece)
        stream.flush()
        os.fsync(stream.fileno())
    if size >= MIB and path.stat().st_blocks * 512 < size:
        raise RuntimeError(f"Expected a fully allocated test file: {relative}")
    expected_digest = digest.hexdigest()
    verify_written_file(path, size, expected_digest)
    return {"path": relative, "bytes": size, "sha256": expected_digest}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-parent", type=Path, default=TEMP_PARENT,
                        help="Existing directory on the volume for source and target data")
    parser.add_argument("--evidence", type=Path, help="New JSON evidence file")
    parser.add_argument("--check-only", action="store_true", help="Report capacity without creating files")
    parser.add_argument("--full", action="store_true", help="Use the original 7 GiB D2 workload")
    options = parser.parse_args()
    parent = options.data_parent.resolve(strict=True)
    if not parent.is_dir() or not os.access(parent, os.W_OK | os.X_OK):
        parser.error("The data parent must be a writable directory")
    capacity = shutil.disk_usage(parent).free
    profile_capacity = shutil.disk_usage(TEMP_PARENT).free
    workload_with_overhead = 7 * GIB + 256 * MIB if options.full else 500_000_000 + 128 * MIB
    reserve = 3 * GIB if options.full else 512 * MIB
    required = 2 * workload_with_overhead + reserve
    profile = "full" if options.full else "500MB"
    ready = capacity >= required and profile_capacity >= reserve
    preflight = {
        "profile": profile,
        "data_parent": str(parent),
        "data_volume_free_bytes": capacity,
        "profile_volume_free_bytes": profile_capacity,
        "required_data_volume_bytes": required,
        "required_profile_volume_bytes": reserve,
        "ready": ready,
    }
    if options.check_only or not ready:
        print(json.dumps(preflight, indent=2))
        return 0 if ready else 78

    identity = str(uuid.uuid4()).upper()
    name = "OpenCommander-MacUITest-" + identity
    evidence = options.evidence or EVIDENCE_DIRECTORY / f"d2-fixture-{identity}.json"
    if not evidence.parent.is_dir() or evidence.exists() or evidence.is_symlink():
        parser.error("The evidence parent must exist and the evidence file must be new")
    root = TEMP_PARENT / name
    data_root = parent / name
    root.mkdir(mode=0o700)
    if data_root != root:
        data_root.mkdir(mode=0o700)
    for name in ("Left", "Right"):
        (root / name).mkdir()
    source = data_root / "QueueControls/D2Input"
    target = data_root / "QueueControls/D2Output"
    (source / "Mixed").mkdir(parents=True)
    target.mkdir()
    (root / "PreserveAppState.txt").write_text("Own D2 acceptance fixture\n")
    if data_root == root:
        (root / "SlowQueueControls.txt").write_text("Pace control tests only; remove before throughput measurement\n")
    print(f"D2_PROFILE_ROOT {root}", flush=True)
    print(f"D2_DATA_ROOT {data_root}", flush=True)

    started = time.monotonic()
    manifest = []
    large_files = (
        (("Large2GiB.bin", 2 * GIB), ("Mixed/A/Chunk.bin", 2 * GIB),
         ("Mixed/B/Chunk.bin", 2 * GIB), ("Mixed/C/Chunk.bin", GIB))
        if options.full else
        (("Large200MB.bin", 200_000_000), ("Mixed/A/Chunk.bin", 100_000_000),
         ("Mixed/B/Chunk.bin", 100_000_000), ("Mixed/C/Chunk.bin", 89_760_000))
    )
    for relative, size in large_files:
        manifest.append(write_file(source, relative, size, os.urandom(MIB)))
        if shutil.disk_usage(data_root).free < workload_with_overhead + reserve:
            raise RuntimeError("Target reserve exhausted during source preparation")
        print("Written", relative, flush=True)
    small_files = 0
    for group, count in (("A", 7000), ("B", 7000), ("C", 6000)):
        for i in range(count):
            relative = f"Mixed/{group}/Batch-{i // 200:03}/Prüfung-{i:05}-日本語.txt"
            data = (f"OpenCommander D2 {group} {i}\nGrüße 日本語\n" * 8).encode()
            if not options.full:
                data = data.ljust(512, b" ")
            manifest.append(write_file(source, relative, len(data), data))
        (source / f"Mixed/{group}/Empty").mkdir()
        small_files += count
        print("Written small files", group, count, flush=True)

    if shutil.disk_usage(data_root).free < workload_with_overhead + reserve:
        raise RuntimeError("Target reserve exhausted during source preparation")

    record = {
        "profile": profile,
        "root": str(root), "data_root": str(data_root), "source": str(source), "target": str(target),
        "files": len(manifest), "small_files": small_files,
        "logical_bytes": sum(entry["bytes"] for entry in manifest),
        "mixed_bytes": sum(entry["bytes"] for entry in manifest if entry["path"].startswith("Mixed/")),
        "preparation_seconds": time.monotonic() - started,
        "free_after": shutil.disk_usage(data_root).free,
        "fully_written": True, "sparse": False, "readback_verified": True,
    }
    with (root / "D2Manifest.json").open("x") as stream:
        json.dump({**record, "manifest": manifest}, stream, ensure_ascii=False, indent=2)
        stream.write("\n")
    with evidence.open("x") as stream:
        json.dump(record, stream, indent=2)
        stream.write("\n")
    print(json.dumps(record, indent=2), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
