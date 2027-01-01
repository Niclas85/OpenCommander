"""Read-only check of the two detached QA VHDs from the rc21 device test."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import uuid


def digest(data):
    return hashlib.sha256(data).hexdigest()


def verify(original, tested, distro):
    before, after = original.read_bytes(), tested.read_bytes()
    if digest(before) != '49a7039c7d14aa403cd239727f7bace5e3dc89d3699814304efc91eb4b8c4710':
        raise ValueError('Expected the original rc21 fixture')
    start, end = 1024**2, 17 * 1024**2
    if before[:start] != after[:start] or before[end:] != after[end:]:
        raise ValueError('Bytes outside the test partition changed')
    part = uuid.UUID(bytes_le=after[1040:1056])
    if str(part) != '394f6b3b-73d4-473e-bb95-d4d34046f21f':
        raise ValueError('Unexpected partition')
    cmd = """set -e
img=$(mktemp /dev/shm/oc-check-XXXXXXXX)
trap 'rm -f "$img"' EXIT
cat > "$img"
e2fsck -fn "$img" >&2
debugfs -R "ls -l /OC-QA-9d4d8e75" "$img" >&2
debugfs -R "cat /OC-QA-9d4d8e75/native.txt" "$img"
"""
    data = after[start:end]
    result = subprocess.run(['wsl.exe', '-d', distro, '--exec', '/bin/sh', '-c', cmd],
                            input=data, capture_output=True, timeout=60, check=True)
    print(result.stderr.decode('utf-8', 'replace'), file=sys.stderr)
    if result.stdout != b'OpenCommander native GPT verification\n9d4d8e75':
        raise ValueError('Unexpected file content')
    if b'blocked.txt' in result.stderr or b'native.txt' not in result.stderr:
        raise ValueError('Unexpected directory contents')
    return {'vhd_sha256_before': digest(before), 'vhd_sha256_after': digest(after),
            'partition_sha256': digest(data), 'file_sha256': digest(result.stdout),
            'outside_partition_unchanged': True, 'e2fsck': result.returncode}


if __name__ == '__main__':
    print(json.dumps(verify(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]), indent=2))
