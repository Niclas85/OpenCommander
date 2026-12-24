"""Read-only recovery of evicted Google files when their FUSE read fails.

Never bypass locally cached data: they may contain writes not yet uploaded.
A matching server SHA-256 is a proof for the saved bytes, not just existence.
"""
import json
import os
from pathlib import Path
import re
import subprocess
import time

from . import cloud_checksums, rclone_runtime
from .desktop import host_environment
from .cloud_listing import CloudError, provider_error


def cache_paths(path, expected_remote=None, *, sync=False):
    """Resolve rclone VFS paths for an unambiguous current-user mount."""
    from .provider_mounts import rclone_mount

    path = Path(os.path.abspath(path))
    mounted = rclone_mount(path)
    if mounted is None:
        return None
    root = mounted[0]
    matches = []
    for process in Path('/proc').iterdir():
        if not process.name.isdigit():
            continue
        try:
            if process.stat().st_uid != os.getuid():
                continue
            args = (process / 'cmdline').read_bytes().decode().rstrip('\0').split('\0')
            if Path(args[0]).name != 'rclone' or 'mount' not in args:
                continue
            index = args.index('mount')
            remote, mountpoint = args[index + 1:index + 3]
            name, separator, prefix = remote.partition(':')
            scoped_parts = prefix.strip('/').split('/') if prefix.strip('/') else ()
            if (mountpoint != str(root) or not separator or not re.fullmatch(r'[A-Za-z0-9_-]+', name) or
                    any(part in ('', '.', '..') for part in scoped_parts) or
                    (expected_remote is not None and (remote != expected_remote or (prefix and not sync)))):
                continue

            def option(name):
                if name in args:
                    return args[args.index(name) + 1]
                return next((item.split('=', 1)[1] for item in args if item.startswith(name + '=')), '')

            cache = option('--cache-dir')
            mode = option('--vfs-cache-mode')
            if (expected_remote is None or sync) and (not cache or not mode):
                keys = {b'HOME', b'XDG_CACHE_HOME', b'RCLONE_CACHE_DIR', b'RCLONE_VFS_CACHE_MODE'}
                pairs = (item.partition(b'=') for item in (process / 'environ').read_bytes().split(b'\0'))
                options = {key: os.fsdecode(value) for key, _, value in pairs if key in keys}
                mode = mode or options.get(b'RCLONE_VFS_CACHE_MODE')
                cache_home = options.get(b'XDG_CACHE_HOME')
                if not cache_home and options.get(b'HOME'):
                    cache_home = str(Path(options[b'HOME']) / '.cache')
                cache = cache or options.get(b'RCLONE_CACHE_DIR') or (str(Path(cache_home) / 'rclone') if cache_home else '')
            if mode not in ('full', 'writes') or not Path(cache).is_absolute():
                continue
            namespace = Path(name).joinpath(*scoped_parts)
            meta_root = Path(cache) / 'vfsMeta' / namespace
            if not meta_root.is_dir():
                continue
            relative = path.relative_to(root)
            matches.append((meta_root / relative, Path(cache) / 'vfs' / namespace / relative))
        except (OSError, ValueError, IndexError, UnicodeError):
            continue
    if len(matches) == 1:
        return matches[0]
    return None


def evicted_target(path):
    if os.name == 'nt':
        from .windows_mounts import evicted_target as windows_evicted
        return windows_evicted(path)
    from .external_cloud import discover
    from .provider_mounts import rclone_mount

    path = Path(os.path.abspath(path))
    mounted = rclone_mount(path)
    if mounted is None:
        return None
    for profile in discover():
        root = Path(profile['mount_root'])
        if root != mounted[0] or profile['kind'] != 'drive':
            continue
        guard = cache_paths(path, profile['remote_base'])
        if guard is not None and not any(os.path.lexists(item) for item in guard):
            return profile, path.relative_to(root).as_posix(), guard
    return None


def server_digest(engine, path, size, timeout=20):
    target = evicted_target(path)
    binary = rclone_runtime.binary()
    if target is None or not binary:
        return None
    profile, relative, guard = target
    command = [binary, '--config', profile['config_path'], 'lsjson',
               profile['remote_base'] + relative, '--stat', '--hash', '--drive-skip-gdocs',
               '--retries', '1', '--low-level-retries', '1', '--contimeout', '5s', '--timeout', '10s']
    engine.check_cancel()
    with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True, env=host_environment()) as process:
        deadline = time.monotonic() + timeout
        try:
            while True:
                engine.check_cancel()
                if time.monotonic() >= deadline:
                    raise CloudError('Cloud-Prüfsumme nicht rechtzeitig verfügbar. Zwischenstand bleibt gespeichert. / Cloud verification timed out', True)
                try:
                    output, error = process.communicate(timeout=.1)
                    break
                except subprocess.TimeoutExpired:
                    continue
            if process.returncode:
                raise provider_error(error)
            try:
                row = json.loads(output)
                digest = cloud_checksums.checksum_value(row.get('Hashes'), 'sha256')
                valid = row.get('IsDir') is False and row.get('Size') == size and digest is not None
            except (ValueError, TypeError, AttributeError):
                return None
            # A concurrent local write makes the remote proof insufficient.
            if any(os.path.lexists(item) for item in guard):
                return None
            return digest if valid else None
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()
