#!/usr/bin/env python3
"""Stage the Python sources used by both PyInstaller and the source bundle."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess


BUILD_INPUTS = ('launcher.py', 'requirements.txt', 'requirements-dev.txt',
                'requirements-build.txt', 'requirements-legacy-arm64.txt')


def tracked_sources(root):
    def git(*arguments):
        return subprocess.run(['git', '-C', str(root), *arguments], check=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout

    try:
        commit = git('rev-parse', '--verify', 'HEAD').decode('ascii').strip()
    except (OSError, subprocess.CalledProcessError):
        return None, {}
    if not re.fullmatch(r'[0-9a-f]{40}|[0-9a-f]{64}', commit):
        raise SystemExit('Unrecognized Git commit identifier.')
    listing = git('ls-tree', '-rz', commit, '--', 'linux/opencommander', *(f'linux/{name}' for name in BUILD_INPUTS))
    tracked = {}
    for line in listing.split(b'\0'):
        if not line:
            continue
        header, path = line.split(b'\t', 1)
        mode, kind, oid = header.decode('ascii').split()
        relative = Path(os.fsdecode(path)).relative_to('linux')
        if is_bundled(relative):
            tracked[relative.as_posix()] = oid if kind == 'blob' and mode in ('100644', '100755') else None
    return commit, tracked


def is_bundled(path):
    if path.parent == Path('.'):
        return path.name in BUILD_INPUTS
    return (path.parent == Path('opencommander') and (path.suffix == '.py' or path.name == 'gvfs_ftp_target.c') or
            path.is_relative_to('opencommander/assets'))


def stage(root, destination):
    commit, tracked = tracked_sources(root)
    linux = root / 'linux'
    files = [linux / name for name in BUILD_INPUTS]
    files += [path for path in (linux / 'opencommander').iterdir()
              if path.is_file() and is_bundled(path.relative_to(linux))]
    files += [asset for asset in (linux / 'opencommander/assets').rglob('*') if asset.is_file()]
    digests, blobs = {}, {}
    algorithm = 'sha1' if commit and len(commit) == 40 else 'sha256'
    for path in sorted(files):
        if not path.is_file() or path.is_symlink():
            raise SystemExit(f'Expected a regular source file: {path.relative_to(linux)}')
        relative = path.relative_to(linux)
        file = destination / relative
        file.parent.mkdir(parents=True, exist_ok=True)
        content = path.read_bytes()
        file.write_bytes(content)
        digests[relative.as_posix()] = hashlib.sha256(content).hexdigest()
        if commit:
            blob = hashlib.new(algorithm, usedforsecurity=False)
            blob.update(f'blob {len(content)}\0'.encode('ascii'))
            blob.update(content)
            blobs[relative.as_posix()] = blob.hexdigest()
    return dict(commit=commit, matches_commit=bool(commit and tracked == blobs), files=digests)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('repository', type=Path)
    parser.add_argument('destination', type=Path)
    parser.add_argument('--expect-commit')
    args = parser.parse_args()
    result = stage(args.repository, args.destination)
    if args.expect_commit and (result['commit'] != args.expect_commit or not result['matches_commit']):
        raise SystemExit('The staged application sources do not match the expected Git commit.')
    print(json.dumps(result, sort_keys=True, indent=2))
