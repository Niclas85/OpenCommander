"""Linux Secret Service persistence for individual rclone cloud sessions."""
from concurrent.futures import ThreadPoolExecutor
import configparser
import hashlib
import os
from pathlib import Path
import re
import stat
import threading
import weakref

from . import server_connections
from .cloud_config import validate

UNAVAILABLE = ('Cloud-Schlüsselbund oder Laufzeitordner nicht verfügbar. Erneut versuchen. / '
               'Cloud keyring or runtime directory unavailable. Retry.')
_locks_guard = threading.Lock()
_locks = weakref.WeakValueDictionary()
_saved = {}


def _session_lock(path):
    # A Secret Service prompt for one account must not stall another account.
    # Keep the registry lock only while handing out the per-session lock.
    with _locks_guard:
        lock = _locks.get(path)
        if lock is None:
            lock = _locks[path] = threading.RLock()
        return lock


def session_path(state, identifier):
    if not re.fullmatch(r'oc_[A-Za-z0-9]+', identifier):
        raise OSError(UNAVAILABLE)
    root = Path(os.environ.get('XDG_RUNTIME_DIR') or f'/run/user/{os.getuid()}')
    digest = hashlib.sha256(os.fsencode(Path(state).resolve())).hexdigest()
    return root / ('opencommander-' + digest) / (identifier + '.conf')


def runtime_is_tmpfs(root):
    if os.environ.get('SNAP_NAME') == 'opencommander':
        # The confined mount guard supplies an ID, not a filesystem type.
        import subprocess
        from .platform_support import host_environment
        try:
            result = subprocess.run(['/usr/bin/stat', '-f', '-c', '%T', '--', str(root)],
                                    env=dict(host_environment(), LC_ALL='C'), timeout=3,
                                    capture_output=True, check=True)
        except (OSError, subprocess.SubprocessError):
            return False
        return result.stdout.strip() == b'tmpfs'
    from .transfer_store import mount_identity
    return (mount_identity(root) or {}).get('filesystem') == 'tmpfs'


def verify_directory(path):
    root = path.parent.parent
    if not root.is_absolute() or not runtime_is_tmpfs(root):
        raise OSError(UNAVAILABLE)
    for directory in (root, path.parent):
        if directory != root:
            directory.mkdir(mode=0o700, exist_ok=True)
        info = directory.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise OSError(UNAVAILABLE)


def begin(state, profile):
    path = session_path(state, profile['id'])
    verify_directory(path)
    os.close(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
    profile['cloud_keyring'] = True
    return path


def matches(state, remote, path):
    if Path(path) == Path(state) / 'online' / 'rclone.conf':
        return True
    if os.name != 'posix':
        return False
    try:
        return Path(path) == session_path(state, remote.partition(':')[0])
    except OSError:
        return False


def credential(state, identifier, action, value=None):
    try:
        return server_connections.keyring(state, 'cloud-' + identifier, action, value)
    except RuntimeError:
        raise OSError(UNAVAILABLE) from None


def restore(state, profile):
    identifier = profile['id']
    path = session_path(state, identifier)
    verify_directory(path)
    with _session_lock(path):
        if not path.exists():
            value = credential(state, identifier, 'lookup')
            if not value:
                raise OSError(UNAVAILABLE)
            parser = configparser.ConfigParser(interpolation=None)
            try:
                parser.read_string(value)
                if parser.sections() != [identifier] or parser[identifier].get('type') != profile['kind']:
                    raise OSError(UNAVAILABLE)
                server_connections.write_config(path, identifier, dict(parser[identifier]))
            except (ValueError, configparser.Error):
                raise OSError(UNAVAILABLE) from None
            _saved[path] = hashlib.sha256(path.read_bytes()).digest()
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or not info.st_size:
            raise OSError(UNAVAILABLE)
    return path


def save(state, profile):
    identifier = profile['id']
    path = session_path(state, identifier)
    with _session_lock(path):
        try:
            # A backend can renew the session while Secret Service is busy.
            # At shutdown there may be no next timer tick to pick that up.
            for _ in range(2):
                value = path.read_bytes()
                digest = hashlib.sha256(value).digest()
                if _saved.get(path) == digest:
                    return
                validate(path, identifier, expected_kind=profile['kind'])
                if value != path.read_bytes():
                    continue
                if not credential(state, identifier, 'store', value.decode('utf-8')):
                    raise OSError(UNAVAILABLE)
                _saved[path] = digest
                if value == path.read_bytes():
                    return
            raise OSError(UNAVAILABLE)
        except (ValueError, RuntimeError, configparser.Error, OSError):
            raise OSError(UNAVAILABLE) from None


def flush(state, profiles):
    def persist(profile):
        try:
            if session_path(state, profile['id']).exists():
                save(state, profile)
        except OSError:
            return False
        return True

    pending = [profile for profile in profiles if profile.get('cloud_keyring')]
    if len(pending) <= 1:
        results = [persist(profile) for profile in pending]
    else:
        # A slow Secret Service request must not hold up unrelated renewals.
        # Consume every result before reporting a failure to the exit dialog.
        with ThreadPoolExecutor(max_workers=min(4, len(pending))) as pool:
            results = list(pool.map(persist, pending))
    if not all(results):
        raise OSError(UNAVAILABLE)
