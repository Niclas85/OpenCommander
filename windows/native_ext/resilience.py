"""Windows acceptance on disposable images only. Same CLI as check.py."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

from check import block_size, base, digest, drive, exe, mount, oracle, root, stop

if not __debug__:
    raise RuntimeError('Requires enabled assertions')


def exercise(kind, scenario, image, initial):
    image.write_bytes(initial)
    control = bytes(range(251))*271
    expected = {'control.bin': control}
    p = mount(image, 'rw')
    result = dict(block=block_size, kind=kind, scenario=scenario, driver=digest(exe.read_bytes()))
    try:
        with (root/'control.bin').open('xb') as handle:
            handle.write(control)
            handle.flush()
            os.fsync(handle.fileno())
        if scenario in ('interrupt', 'inflight'):
            # This process owns a synthetic file image, never a real partition.
            if scenario == 'inflight':
                from threading import Event
                started = Event()

                def writer():
                    try:
                        with (root/'pending.bin').open('xb', buffering=0) as f:
                            for _ in range(1024):
                                f.write(control)
                                started.set()
                    except OSError as error:
                        return error.errno

                with ThreadPoolExecutor(1) as pool:
                    future = pool.submit(writer)
                    assert started.wait(5) and not future.done()
                    p.kill()
                    result['interrupted_errno'] = future.result(timeout=10)
                    assert result['interrupted_errno'] not in (None, 28)
            else:
                p.kill()
            p.wait(timeout=10)
            for _ in range(100):
                if not root.exists():
                    break
                time.sleep(.05)
            assert not root.exists()
        elif scenario == 'reuse':
            # Make the allocator reuse nonzero data even on a fresh fixture.
            old = root/'old.bin'
            old.write_bytes(b'Q'*(3*1024*1024))
            old.unlink()
            sparse = root/'gap.bin'
            with sparse.open('xb', buffering=0) as f:
                for i in range(64):
                    f.seek(i*block_size+37)
                    assert f.write(b'XYZ') == 3
                f.flush()
                os.fsync(f.fileno())
            data = ((bytes(37)+b'XYZ'+bytes(block_size-40))*64)[:63*block_size+40]
            expected['gap.bin'] = data
            actual = sparse.read_bytes()
            assert actual == data, (kind, digest(actual), digest(data), actual[:40])
            result['sparse'] = digest(data)
        elif scenario == 'full':
            with (root/'fill.bin').open('xb', buffering=0) as f:
                for i in range(80):
                    try:
                        assert f.write(b'Z'*262144) == 262144
                        os.fsync(f.fileno())
                    except OSError as err:
                        result['errno'] = err.errno
                        result['winerror'] = getattr(err,'winerror',None)
                        break
                else:
                    raise AssertionError('no space error reported')
            assert (root/'control.bin').read_bytes() == control
            (root/'fill.bin').unlink()
            (root/'resume.bin').write_bytes(control)
            expected['resume.bin'] = control
        else:
            def work(i):
                folder = root/f'Grüsse-{i}'
                folder.mkdir()
                data = bytes([i+1])*(65537+33*i)
                tmp = folder/'Ω.tmp'
                final = folder/'final'
                final.write_bytes(b'previous')
                with tmp.open('xb') as f:
                    f.write(data)
                    f.seek(len(data)+8193)
                    f.write(b'end')
                    f.flush()
                    os.fsync(f.fileno())
                data += bytes(8193)+b'end'
                tmp.replace(final)
                actual = final.read_bytes()
                if actual != data:
                    offset = next((n for n, (a, b) in enumerate(zip(actual, data))
                                   if a != b), min(len(actual), len(data)))
                    raise AssertionError((kind, final, len(actual), len(data), offset,
                                          actual[offset:offset+16], data[offset:offset+16]))
                with final.open('r+b', buffering=0) as f:
                    f.seek(17)
                    assert f.write(b'new') == 3
                data = data[:17] + b'new' + data[20:]
                assert final.read_bytes() == data
                assert list(folder.iterdir()) == [final]
                return str(final.relative_to(root)), data
            with ThreadPoolExecutor(4) as pool:
                expected.update(pool.map(work, range(12)))
    finally:
        if p.poll() is None:
            stop(p)
    after = image.read_bytes()
    result['after'] = digest(after)
    if scenario in ('interrupt', 'inflight'):
        r = subprocess.run([exe, 'rw', 'image', image, drive], cwd=base, input=b'',timeout=10)
        result['reopen'] = r.returncode
        assert r.returncode == 6 and image.read_bytes() == after, result
        # Inspect the dirty image, then recover a RAM copy only.
        result['recovery_on_copy'] = True
        cmd = 'e2fsck -p "$img" >&2 || test $? = 1; '
    else:
        p = mount(image, 'ro')
        try:
            for name, data in expected.items():
                assert (root/name).read_bytes() == data, name
        finally:
            stop(p)
        assert image.read_bytes() == after
        cmd = ''
    if scenario == 'reuse':
        linux = oracle('cat > "$img"; debugfs -R "cat /gap.bin" "$img"', after)
        assert linux == expected['gap.bin']
    readback = oracle('cat > "$img"; '+cmd+'e2fsck -fn "$img" >&2; debugfs -R "cat /control.bin" "$img"',after)
    assert readback == control
    result.update(control=digest(readback), fsck=0, files=len(expected))
    print(json.dumps(result),flush=True)
    if scenario == 'full':
        assert result['errno'] == 28, result


with tempfile.TemporaryDirectory(dir=os.environ.get('OC_EXT_TEST_DIR',base)) as temp:
    for kind in sys.argv[3:] or ['ext4','ext3','ext2']:
        assert kind in ('ext4','ext3','ext2')
        initial = oracle(f'cat > "$img"; mke2fs -q -E nodiscard -F -t {kind} -b {block_size} "$img"; cat "$img"',
                         b'Q' * (16 * 1024**2))
        for scenario in ['reuse', 'parallel', 'full', 'interrupt', 'inflight']:
            exercise(kind, scenario, Path(temp)/'test.img',initial)
