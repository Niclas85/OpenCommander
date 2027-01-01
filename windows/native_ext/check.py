"""Native integration test. Linux only generates and independently checks test media."""
import gzip
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import json
import ctypes

base = Path(sys.argv[1]).resolve()
exe = base / 'OpenCommanderExt.exe'
distro = sys.argv[2]
block_size = int(os.environ.get('OC_EXT_BLOCK_SIZE', '4096'))
assert block_size in (1024, 2048, 4096)
drive = next(c+':' for c in 'RSTUVWXYQPONMLKJIHGF' if not ctypes.windll.kernel32.GetLogicalDrives() & (1 << (ord(c)-65)))
root = Path(drive + '\\')
body = bytes(range(256))*61 + 'Grüsse'.encode()
digest = lambda data: hashlib.sha256(data).hexdigest()


def oracle(script, data=b''):
    return subprocess.run(['wsl.exe', '-d', distro, '--exec', '/bin/sh', '-ec',
                           "img=$(mktemp /dev/shm/oc-ext-XXXXXXXX); trap 'rm -f \"$img\"' EXIT; " + script],
                          cwd=os.environ['SystemRoot'], input=data, stdout=subprocess.PIPE,
                          check=True, timeout=90).stdout


def mount(image, mode):
    p = subprocess.Popen([exe, mode, 'image', image, drive], cwd=base,
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    if p.stdout.readline().strip() != 'READY':
        raise RuntimeError(f'{mode} mount failed {p.wait(timeout=5)}')
    return p


def stop(p):
    for retry in range(50):
        p.stdin.write('stop\n')
        p.stdin.flush()
        reply = p.stdout.readline()
        if reply != 'BUSY\n':
            break
        time.sleep(.25)
    p.stdin.close()
    assert p.wait(timeout=12) == 0 and not reply and not root.exists(), (p.returncode, reply)


def test(path, kind):
    image = path / (kind + '.img')
    cache = os.environ.get('OC_EXT_FIXTURES')
    initial = gzip.decompress((Path(cache) / (kind + '.gz')).read_bytes()) if cache else oracle(f'truncate -s 16M "$img"; mke2fs -q -F -t {kind} -b {block_size} "$img"; cat "$img"')
    assert len(initial) == 16*1024*1024
    assert (1024 << int.from_bytes(initial[1048:1052], 'little')) == block_size
    def refused(file, letter, code):
        result = subprocess.run([exe, 'rw', 'image', file, letter], cwd=base, input=b'',
                                timeout=20)
        assert result.returncode == code, (result.returncode, code)

    for offset in [56,58,96,232] + ([1020] if kind=='ext4' else []):
        bad = bytearray(initial)
        bad[1024+offset] ^= 4
        image.write_bytes(bad)
        refused(image, drive, 6)
        assert image.read_bytes() == bad
    image.write_bytes(initial[:2**20])
    refused(image, drive, 6)
    image.write_bytes(initial)
    refused(image, 'C:', 2)
    print('testing', kind, flush=True)
    p = mount(image, 'ro')
    try:
        assert (root / 'lost+found').is_dir()
        refused(image, drive, 3)
        other_drive = next(c+':' for c in 'RSTUVWXYQPONMLKJIHGF' if not ctypes.windll.kernel32.GetLogicalDrives() & (1 << (ord(c)-65)))
        refused(image, other_drive, 4)
        try:
            (root / 'denied.txt').write_bytes(b'no')
        except PermissionError:
            pass
        except OSError as e:
            if e.winerror != 19:
                raise
        else:
            raise AssertionError('unexpected writable mount')
    finally:
        stop(p)
    assert image.read_bytes() == initial
    print('readonly ok', flush=True)
    p = mount(image, 'rw')
    directory = root / 'Album'
    final = directory / 'final.bin'
    try:
        directory.mkdir()
        name = directory / 'Grüsse-Ω.bin'
        with name.open('wb') as opened:
            opened.write(b'short')
            opened.flush()
            p.stdin.write('stop\n')
            p.stdin.flush()
            assert p.stdout.readline().strip() == 'BUSY'
        name.write_bytes(body)
        assert name.read_bytes() == body
        name.rename(final)
        other = directory / 'delete.txt'
        other.write_bytes(b'only QA')
        other.unlink()
        assert not other.exists()
    finally:
        stop(p)
    print('write ok', flush=True)
    updated = image.read_bytes()
    p = mount(image,'ro')
    try:
        assert final.read_bytes() == body
    finally:
        stop(p)
    assert image.read_bytes() == updated
    image.unlink()
    return kind, digest(initial), gzip.compress(updated)


def verify(kind, before, payload):
    updated = gzip.decompress(payload)
    checked = oracle('cat > "$img"; e2fsck -fn "$img" >&2; debugfs -R "cat /Album/final.bin" "$img"', updated)
    assert checked == body
    print(json.dumps(dict(kind=kind, block_size=block_size, driver=digest(exe.read_bytes()), before=before,
                          after=digest(updated), content=digest(checked), fsck=0, remount=True, guards=True, busy=True, readonly=True)),flush=True)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(dir=os.environ.get('OC_EXT_TEST_DIR',base)) as temp:
        cases = []
        for kind in sys.argv[3:] or ['ext4', 'ext3', 'ext2']:
            assert kind in ('ext4','ext3','ext2')
            cases.append(test(Path(temp), kind))
        for case in cases:
            verify(*case)
