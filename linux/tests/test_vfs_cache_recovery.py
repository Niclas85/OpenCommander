"""Real VFS cache recovery using only a temporary local alias backend."""
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import time

import pytest
from opencommander import rclone_runtime
from opencommander.desktop import host_environment


@contextmanager
def windows_cached_mount(binary, config, mount, cache, delay):
    from opencommander import windows_mounts, windows_native

    password = secrets.token_urlsafe(24)
    with socket.socket() as listener:
        listener.bind(('127.0.0.1', 0))
        port = listener.getsockname()[1]
    command = [binary, 'mount', 'fixture:', str(mount), '--config', str(config),
               '--cache-dir', str(cache), '--vfs-cache-mode', 'full',
               '--vfs-write-back', delay, '--rc', '--rc-addr', f'127.0.0.1:{port}']
    env = dict(host_environment(), RCLONE_RC_USER='OpenCommander', RCLONE_RC_PASS=password)
    process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=env)
    try:
        deadline = time.monotonic() + 20
        while process.poll() is None:
            if mount.is_mount() or mount.is_junction():
                break
            if time.monotonic() >= deadline:
                raise AssertionError('Timed out waiting for the WinFsp cache fixture')
            time.sleep(.1)
        else:
            raise AssertionError('The isolated WinFsp mount exited before becoming ready')
        windows_native.keyring(mount, 'mount-control', 'store', json.dumps(dict(port=port, password=password)))
        try:
            yield
        finally:
            windows_mounts.unmount(mount)
        process.wait(timeout=12)
        assert not mount.is_mount() and not mount.is_junction()
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=10)
        if not mount.is_mount() and not mount.is_junction():
            windows_native.keyring(mount, 'mount-control', 'clear')


def test_pending_full_cache_upload_survives_runtime_upgrade(tmp_path):
    new = rclone_runtime.binary()
    if os.name == 'nt':
        import winreg

        old = os.environ.get('OPENCOMMANDER_TEST_PREVIOUS_RCLONE')
        if not old or not new:
            pytest.skip('Windows compatibility test requires a previous rclone binary')
        try:
            with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r'SOFTWARE\WinFsp', 0,
                                winreg.KEY_READ | winreg.KEY_WOW64_32KEY):
                pass
        except FileNotFoundError:
            pytest.skip('WinFsp unavailable')
        with Path(old).open('rb') as previous, Path(new).open('rb') as current:
            assert hashlib.file_digest(previous, 'sha256').digest() != hashlib.file_digest(current, 'sha256').digest()
    else:
        old = shutil.which('rclone')
        unmount = shutil.which('fusermount3')
        if not old or not new or not unmount or not Path('/dev/fuse').exists():
            pytest.skip('rclone/FUSE unavailable')
    backing, mount, cache = (tmp_path / name for name in ('backing', 'mount', 'cache'))
    backing.mkdir()
    if os.name != 'nt':
        mount.mkdir()
    config = tmp_path / 'config'
    config.write_text('[fixture]\ntype=alias\nremote=' + str(backing) + '\n')
    config.chmod(0o600)
    @contextmanager
    def cached_mount(binary, delay):
        if os.name == 'nt':
            with windows_cached_mount(binary, config, mount, cache, delay):
                yield
            return
        subprocess.run([binary, 'mount', 'fixture:', str(mount), '--config', str(config),
                        '--cache-dir', str(cache), '--vfs-cache-mode', 'full',
                        '--vfs-write-back', delay, '--daemon', '--daemon-wait', '10s'],
                       capture_output=True, check=True, timeout=15, env=host_environment())
        try:
            yield
        finally:
            subprocess.run([unmount, '-u', str(mount)], capture_output=True, check=True, timeout=10)
            assert not mount.is_mount()
            time.sleep(2)  # Let the old daemon release its cache before another opens it.
    payload = b'pending upload recovery fixture'
    with cached_mount(old, '1h'):
        (mount / 'probe.txt').write_bytes(payload)
        time.sleep(1)
        assert not (backing / 'probe.txt').exists()
        assert any(json.loads(path.read_text()).get('Dirty')
                   for path in (cache / 'vfsMeta').rglob('*') if path.is_file())
    if os.name == 'nt':
        assert not (backing / 'probe.txt').exists()
    with cached_mount(new, '1s'):
        until = time.monotonic() + 20
        while not (backing / 'probe.txt').exists() and time.monotonic() < until:
            time.sleep(.2)
        assert (backing / 'probe.txt').read_bytes() == payload
