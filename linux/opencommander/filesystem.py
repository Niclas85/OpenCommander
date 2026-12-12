from dataclasses import dataclass
from pathlib import Path, PurePosixPath
import os
import re
import zipfile
import subprocess
import json
import stat
from .operations import checked_members


@dataclass
class Entry:
    name: str
    path: Path
    directory: bool
    size: int = 0
    modified: float = 0
    link: bool = False
    member: str | None = None
    error: str = ''
    cloud_stamp: tuple | None = None
    archive_stamp: tuple | None = None
    google_native: bool = False


def listing(directory: Path, hidden=False, cancel=None):
    if cancel is not None and cancel.is_set():
        return []
    if remote_location(directory):
        from .integrations import invoke
        try:
            records = invoke('scan', str(directory), cancel=cancel) if cancel is not None else invoke('scan', str(directory))
        except subprocess.TimeoutExpired:
            raise OSError('Network / Cloud: Zeitüberschreitung / connection timed out (15 s)') from None
        entries = [Entry(**dict(record, path=Path(record['path']))) for record in records
                   if hidden or not record['name'].startswith('.')]
        return sorted(entries, key=lambda e: (not e.directory, e.name.casefold()))
    entries = []
    with os.scandir(directory) as stream:
        for item in stream:
            if cancel is not None and cancel.is_set():
                return []
            if not hidden and item.name.startswith('.'):
                continue
            try:
                info = item.stat(follow_symlinks=False)
                if not hidden and (item.name.startswith('.') or getattr(info, 'st_file_attributes', 0) & 2):
                    continue
                entries.append(Entry(item.name, Path(item.path), item.is_dir(), info.st_size,
                                     info.st_mtime, item.is_symlink() or (os.name == 'nt' and item.is_junction())))
            except FileNotFoundError:
                continue  # An external writer removed this entry while listing.
            except PermissionError as error:
                entries.append(Entry(item.name, Path(item.path), False, error=str(error)))
    return sorted(entries, key=lambda e: (not e.directory, e.name.casefold()))


class ArchiveRows(list):
    def __init__(self, rows, stamp):
        super().__init__(rows)
        self.stamp = stamp


def archive_listing(path: Path, prefix=''):
    result = {}
    from .archives import archive_snapshot, member_timestamp
    with archive_snapshot(path) as (archive, stamp):
        for item in checked_members(archive):
            if not item.filename.startswith(prefix):
                continue
            remainder = item.filename[len(prefix):].rstrip('/')
            if not remainder:
                continue
            name, separator, _ = remainder.partition('/')
            directory = bool(separator) or item.is_dir()
            if separator and name in result:
                continue  # An explicit directory header has its own timestamp.
            modified = (member_timestamp(item) or 0) if not separator else 0
            result[name] = Entry(name, path, directory, item.file_size if not directory else 0, modified,
                                 member=prefix + name + ('/' if directory else ''), archive_stamp=stamp)
    rows = sorted(result.values(), key=lambda e: (not e.directory, e.name.casefold()))
    return ArchiveRows(rows, stamp)


@dataclass(frozen=True)
class LinuxMount:
    root: str
    filesystem: str
    source: str
    readonly: bool
    mount_id: str
    parent_id: str
    subtree: str


def unescape_mount_field(value):
    return re.sub(r'\\([0-7]{3})', lambda match: chr(int(match[1], 8)), value)


def linux_mounts():
    """Read mount metadata without making filesystem calls on mounted volumes."""
    for line in Path('/proc/self/mountinfo').read_text(errors='surrogateescape').splitlines():
        before, separator, after = line.partition(' - ')
        fields, filesystem = before.split(), after.split()
        if not separator or len(fields) < 6 or len(filesystem) < 3:
            continue
        yield LinuxMount(unescape_mount_field(fields[4]), filesystem[0], filesystem[1],
                         'ro' in fields[5].split(',') or 'ro' in filesystem[2].split(','),
                         fields[0], fields[1], unescape_mount_field(fields[3]))


def block_properties(source):
    """Read udev's cached metadata without opening a block device."""
    if not source.startswith('/dev/'):
        return {}
    try:
        device = Path(unescape_mount_field(source)).stat()
        if not stat.S_ISBLK(device.st_mode):
            return {}
        database = Path(f'/run/udev/data/b{os.major(device.st_rdev)}:{os.minor(device.st_rdev)}')
        return dict(line[2:].split('=', 1) for line in database.read_text(errors='replace').splitlines()
                    if line.startswith('E:') and '=' in line)
    except OSError:
        return {}


NTFS_FUSE = ('fuse.ntfs-3g', 'fuse.lowntfs-3g')


def mounted_locations():
    if os.name == 'nt':
        from .windows_native import drive_roots
        return drive_roots()
    result = []
    try:
        for mount in linux_mounts():
            if mount.root.startswith(('/media/', '/mnt/', '/run/media/')):
                path = Path(mount.root)
                if path not in result:
                    result.append(path)
    except OSError:
        pass
    return result


def cloud_locations(home=None):
    home = Path(home or Path.home())
    candidates = [home / name for name in ('Dropbox', 'OneDrive', 'Google Drive', 'Nextcloud',
                                            'iCloud', 'iCloud Drive', 'iCloudDrive')]
    if os.name == 'nt':
        candidates.extend(Path(os.environ[key]) for key in ('OneDrive', 'OneDriveConsumer', 'OneDriveCommercial')
                          if os.environ.get(key))
        try:
            info = json.loads((Path(os.environ.get('LOCALAPPDATA', home / 'AppData/Local')) / 'Dropbox/info.json').read_text(encoding='utf-8'))
            candidates.extend(Path(account['path']) for account in info.values()
                              if isinstance(account, dict) and isinstance(account.get('path'), str))
        except (OSError, ValueError, AttributeError):
            pass
    # Dropbox's public installation metadata may point outside the home folder.
    try:
        info = json.loads((home / '.dropbox/info.json').read_text())
        for account in info.values():
            if isinstance(account, dict) and isinstance(account.get('path'), str):
                candidates.append(Path(account['path']))
    except (OSError, ValueError, AttributeError):
        pass
    return list(dict.fromkeys(p for p in candidates if p.is_absolute() and (remote_location(p) or p.is_dir())))



def remote_location(directory):
    """Identify provider paths without probing a potentially unavailable server."""
    if os.name == 'nt':
        from .windows_native import remote_location as windows_remote
        return windows_remote(directory)
    directory = Path(os.path.abspath(directory))
    mounts = []
    try:
        for mount in linux_mounts():
            if mount.filesystem not in ('fuseblk', *NTFS_FUSE) and mount.filesystem.startswith(('fuse', 'nfs', 'cifs', 'smb', '9p')):
                mounts.append(Path(mount.root))
    except OSError:
        pass
    for _ in range(16):
        if any(mount == directory or mount in directory.parents for mount in mounts):
            return True
        # Resolve links only on local ancestors. Never stat/readlink a provider:
        # a local Downloads/OneDrive symlink can otherwise bypass remote guards.
        prefix = Path('/')
        changed = False
        for index, part in enumerate(directory.parts[1:], 1):
            prefix /= part
            if any(mount == prefix or mount in prefix.parents for mount in mounts):
                return True
            try:
                link = os.readlink(prefix)
            except OSError:
                continue
            destination = Path(link) if os.path.isabs(link) else prefix.parent / link
            directory = Path(os.path.abspath(destination.joinpath(*directory.parts[index + 1:])))
            changed = True
            break
        if not changed:
            return False
    return True  # Cyclic links must not trigger synchronous GUI filesystem probes.
