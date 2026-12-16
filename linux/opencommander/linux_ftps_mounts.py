"""Ownership records for Linux FTPS mounts started by OpenCommander."""
from contextlib import suppress
import ctypes
import json
import os
from pathlib import Path
import secrets
from tempfile import NamedTemporaryFile

from .filesystem import linux_mounts

_STATX_MNT_ID = 0x1000
_STATX_MNT_ID_UNIQUE = 0x4000
_AT_EMPTY_PATH = 0x1000
_AT_STATX_DONT_SYNC = 0x4000


class _Statx(ctypes.Structure):
    # The Linux statx UAPI is 256 bytes, with stx_mnt_id at offset 144.
    _fields_ = [('mask', ctypes.c_uint32), ('_unused_before_id', ctypes.c_byte * 140),
                ('mount_id', ctypes.c_uint64), ('_unused_after_id', ctypes.c_byte * 104)]


def _statx_mount_id(fd, mask):
    statx = getattr(ctypes.CDLL(None), 'statx', None)
    if statx is None:
        return None
    statx.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_uint, ctypes.POINTER(_Statx))
    statx.restype = ctypes.c_int
    value = _Statx()
    if statx(fd, b'', _AT_EMPTY_PATH | _AT_STATX_DONT_SYNC, mask, ctypes.byref(value)) == 0 and value.mask & mask:
        return value.mount_id
    return None


def new_device(profile_id):
    return f'{profile_id}:ftps-{secrets.token_hex(16)}'


def _identity(root, device):
    try:
        fd = os.open(root, os.O_PATH | os.O_NOFOLLOW | os.O_CLOEXEC)
        try:
            mount_id = _statx_mount_id(fd, _STATX_MNT_ID)
            unique_id = _statx_mount_id(fd, _STATX_MNT_ID_UNIQUE)
            if mount_id is None or unique_id is None:
                return None
            layers = [entry for entry in linux_mounts() if entry.root == str(root)]
            if len(layers) != 1:
                return None
            layer = layers[0]
            if layer.mount_id != str(mount_id) or layer.filesystem != 'fuse.rclone' or layer.source != device:
                return None
            return dict(device=device, unique_mount_id=unique_id, root=str(root),
                        boot=Path('/proc/sys/kernel/random/boot_id').read_text().strip(),
                        namespace=os.readlink('/proc/self/ns/mnt'))
        finally:
            os.close(fd)
    except OSError:
        return None


def _record_path(state, root):
    return Path(state) / 'online' / (root.name + '-ftps-mount.json')


def remember(state, root, device):
    identity = _identity(root, device)
    if identity is None:
        return
    path = _record_path(state, root)
    temporary = None
    try:
        with NamedTemporaryFile(mode='w', encoding='utf-8', dir=path.parent, delete=False) as output:
            temporary = Path(output.name)
            json.dump(identity, output)
        os.replace(temporary, path)
    except OSError:
        # Missing ownership evidence must never authorize a later disconnect.
        return
    finally:
        if temporary is not None:
            with suppress(OSError):
                temporary.unlink(missing_ok=True)


def ownership(state, root):
    try:
        expected = json.loads(_record_path(state, root).read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return None
    if not isinstance(expected, dict) or not isinstance(expected.get('device'), str):
        return None
    return expected if _identity(root, expected['device']) == expected else None


def forget(state, root):
    try:
        _record_path(state, root).unlink(missing_ok=True)
    except OSError:
        # A stale record cannot match a new mount's unique kernel identity.
        pass
