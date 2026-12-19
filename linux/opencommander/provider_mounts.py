"""Explicitly registered application-managed mounts with provider semantics."""
import os
import re
from pathlib import Path

_roots = set()
_portable_roots = set()


def mount_namespace_path(path):
    """Compare mount paths lexically, including Windows I/O path prefixes."""
    path = Path(os.path.abspath(path))
    if os.name == 'nt':
        value = str(path)
        if value.casefold().startswith('\\\\?\\unc\\'):
            return Path('\\\\' + value[8:])
        if value.startswith('\\\\?\\') and len(path.drive) == 6 and path.drive[-1] == ':':
            return Path(value[4:])
    return path


def register(path, *, portable=False):
    root = mount_namespace_path(path)
    _roots.add(root)
    if portable:
        _portable_roots.add(root)


def _registered_root(path):
    return next((part for part in (path, *path.parents) if part in _roots), None)


def portable(path):
    path = mount_namespace_path(path)
    root = _registered_root(path)
    return root if root in _portable_roots else None


def managed(path):
    path = mount_namespace_path(path)
    return any(root == path or root in path.parents for root in _roots)


def mounted_provider_roots():
    return _roots - _portable_roots


def same_mount(a, b):
    a, b = mount_namespace_path(a), mount_namespace_path(b)
    if os.name == 'nt':
        first = _registered_root(a)
        return first is not None and first == _registered_root(b)
    if any((root == a or root in a.parents) and (root == b or root in b.parents) for root in _roots):
        return True
    first = provider_mount(a)
    return first is not None and first == provider_mount(b)


def rclone_mount(path):
    """Recognize an external rclone mount without contacting its provider."""
    if os.name == 'nt':
        root = _registered_root(mount_namespace_path(path))
        return (root, str(root)) if root is not None else None
    mount = _closest_mount(path)
    return mount[:2] if mount and mount[2] == 'fuse.rclone' else None


def provider_mount(path):
    """GVFS shares are separate providers even within one FUSE mount."""
    if os.name == 'nt':
        return rclone_mount(path)
    mount = _closest_mount(path)
    if not mount:
        return None
    if mount[2] == 'fuse.rclone':
        return mount[:2]
    if mount[2] == 'fuse.gvfsd-fuse':
        relative = Path(os.path.abspath(path)).relative_to(mount[0])
        if relative.parts:
            return (mount[0] / relative.parts[0], mount[1])
    return None


def _closest_mount(path):
    path = Path(os.path.abspath(path))
    closest = None
    try:
        for line in Path('/proc/self/mountinfo').read_text().splitlines():
            before, after = line.split(' - ', 1)
            fields = before.split()
            root = Path(re.sub(r'\\([0-7]{3})', lambda match: chr(int(match[1], 8)), fields[4]))
            if root == path or root in path.parents:
                if closest is None or len(root.parts) > len(closest[0].parts):
                    closest = (root, fields[0], after.split()[0])
    except (OSError, IndexError, ValueError):
        return None
    return closest
