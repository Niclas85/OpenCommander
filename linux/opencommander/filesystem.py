from contextlib import contextmanager
from dataclasses import dataclass, field
from pathlib import Path, PurePosixPath
import os
import sys
import re
import zipfile
import subprocess
import json
import stat
from .operations import SafetyError, checked_members
from .path_probe import file_stamp, folder_identity, identified_entry_stat, link_stat
from .platform_support import native_path


class _EntryPath:
    """Keep scanned paths as strings until an entry's path is needed."""

    def __get__(self, entry, owner=None):
        if entry is None:
            # Dataclasses interprets this as a required constructor argument.
            raise AttributeError('An entry requires a path')
        path = entry._path
        if isinstance(path, str):
            path = entry._path = Path(path)
        return path

    def __set__(self, entry, path):
        entry._path = path


@dataclass
class Entry:
    name: str
    path: Path = _EntryPath()
    directory: bool
    size: int = 0
    modified: float = 0
    link: bool = False
    member: str | None = None
    error: str = ''
    cloud_stamp: tuple | None = None
    archive_stamp: tuple | None = None
    google_native: bool = False
    file_stamp: tuple | None = field(default=None, compare=False)
    archive_view: object | None = field(default=None, compare=False, repr=False)
    folder_stamp: tuple | None = field(default=None, compare=False, repr=False)
    mounted_folder_stamp: tuple | None = field(default=None, compare=False, repr=False)
    thumbnail_revision: str | None = field(default=None, compare=False, repr=False)
    icloud_revision: str | None = field(default=None, compare=False, repr=False)


class FolderListingChanged(SafetyError):
    def __init__(self, path):
        super().__init__(f'Ordner wurde beim Lesen geändert / Folder changed during scan: {path}')
        self.path = path


def folder_version(path):
    try:
        info = os.lstat(native_path(path))
    except (FileNotFoundError, NotADirectoryError):
        return None
    return tuple(file_stamp(info)) if folder_identity(info) else None


@contextmanager
def checked_scan_path(directory, expected):
    if expected is None:
        yield directory
        return
    if folder_version(directory) != expected:
        raise FolderListingChanged(directory)
    if os.scandir not in os.supports_fd:
        yield directory
    else:
        descriptor = os.open(native_path(directory), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            if tuple(file_stamp(os.fstat(descriptor))) != expected:
                raise FolderListingChanged(directory)
            yield descriptor
        finally:
            os.close(descriptor)
    if folder_version(directory) != expected:
        raise FolderListingChanged(directory)


def directory_index(directory):
    """Read the directory index only. These IDs are hints, never publication proofs."""
    with os.scandir(directory) as stream:
        return {item.name: item.inode() for item in stream}


def listing(directory: Path, hidden=False, cancel=None, *, folder_proof=None):
    if cancel is not None and cancel.is_set():
        return []
    directory = Path(directory)
    if remote_location(directory):
        from .integrations import invoke
        if folder_proof is not None and folder_version(directory) != folder_proof:
            raise FolderListingChanged(directory)
        try:
            records = invoke('scan', str(directory), cancel=cancel) if cancel is not None else invoke('scan', str(directory))
        except subprocess.TimeoutExpired:
            raise OSError('Network / Cloud: Zeitüberschreitung / connection timed out (15 s)') from None
        if folder_proof is not None and folder_version(directory) != folder_proof:
            raise FolderListingChanged(directory)
        entries = []
        for record in records:
            if hidden or not record['name'].startswith('.'):
                stamp = record.get('file_stamp')
                directory_stamp = record.get('mounted_folder_stamp')
                entries.append(Entry(**dict(record, path=Path(record['path']),
                                            file_stamp=tuple(stamp) if stamp is not None else None,
                                            mounted_folder_stamp=tuple(directory_stamp) if directory_stamp is not None else None)))
        return sorted(entries, key=lambda e: (not e.directory, e.name.casefold()))
    entries = []
    with checked_scan_path(directory, folder_proof) as scan_path, os.scandir(scan_path) as stream:
        # A descriptor-based scan returns bare names. Path-based scans already
        # supply the full entry path.
        descriptor_scan = isinstance(scan_path, int)
        for item in stream:
            if cancel is not None and cancel.is_set():
                return []
            if not hidden and item.name.startswith('.'):
                continue
            entry_path = directory / item.name if descriptor_scan else item.path
            try:
                info = identified_entry_stat(item)
                if not hidden and getattr(info, 'st_file_attributes', 0) & 2:
                    continue
                link = link_stat(info)
                stamp = tuple(file_stamp(info)) if not link and stat.S_ISREG(info.st_mode) and info.st_ino else None
                folder_stamp = (tuple(file_stamp(info)) if folder_proof is not None and folder_identity(info) else None)
                folder = item.is_dir() if link else stat.S_ISDIR(info.st_mode)
                entries.append(Entry(item.name, entry_path, folder, info.st_size,
                                     info.st_mtime, link, file_stamp=stamp, folder_stamp=folder_stamp))
            except FileNotFoundError:
                continue  # An external writer removed this entry while listing.
            except PermissionError as error:
                entries.append(Entry(item.name, entry_path, False, error=str(error)))
    return sorted(entries, key=lambda e: (not e.directory, e.name.casefold()))


@dataclass
class ArchiveFolder:
    name: str
    parent: int
    children: dict[str, int] = field(default_factory=dict)
    ordered: tuple[int, ...] = ()
    row: int = 0


class ArchiveRows(list):
    def __init__(self, rows, stamp, folders):
        super().__init__(rows)
        self.stamp = stamp
        self.folders = folders


def archive_listing(path: Path, prefix='', *, hidden=False, cancel=None, expected=None):
    from .archives import ARCHIVE_MEMBER_MISSING, archive_snapshot, member_path, member_timestamp
    from .operations import Cancelled, SafetyError

    result = {}
    folders = [ArchiveFolder(path.name, -1)]
    found = not prefix
    with archive_snapshot(path, expected) as (archive, stamp):
        for item in checked_members(archive):
            if cancel is not None and cancel.is_set():
                raise Cancelled('Abgebrochen / Cancelled')
            filename = member_path(item)
            parts = filename.rstrip('/').split('/')
            parent = 0
            for name in (parts if item.is_dir() else parts[:-1]):
                if not hidden and name.startswith('.'):
                    break
                children = folders[parent].children
                if name not in children:
                    children[name] = len(folders)
                    folders.append(ArchiveFolder(name, parent))
                parent = children[name]

            if not filename.startswith(prefix):
                continue
            found = True
            remainder = filename[len(prefix):].rstrip('/')
            if not remainder:
                continue
            name, separator, _ = remainder.partition('/')
            if not hidden and name.startswith('.'):
                continue
            directory = bool(separator) or item.is_dir()
            existing = result.get(name)
            if existing and existing.directory != directory:
                raise SafetyError('Datei und Ordner verwenden denselben Archivpfad. / File and folder share an archive path.')
            if separator and existing:
                continue  # An explicit directory header has its own timestamp.
            modified = (member_timestamp(item) or 0) if not separator else 0
            result[name] = Entry(name, path, directory, item.file_size if not directory else 0, modified,
                                 member=prefix + name + ('/' if directory else ''), archive_stamp=stamp)
    if not found:
        raise SafetyError(ARCHIVE_MEMBER_MISSING)
    for folder in folders:
        folder.ordered = tuple(folder.children[name] for name in sorted(folder.children, key=str.casefold))
        for row, child in enumerate(folder.ordered):
            folders[child].row = row
    rows = sorted(result.values(), key=lambda e: (not e.directory, e.name.casefold()))
    return ArchiveRows(rows, stamp, folders)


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


def visible_mount(stack):
    """Find the visible mount at an exact path, including overmounted layers."""
    hidden = {layer.parent_id for layer in stack if layer.mount_id != layer.parent_id}
    visible = [layer for layer in stack if layer.mount_id not in hidden]
    return visible[0] if len(visible) == 1 else None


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


def _onedrive_sync_folder(config, home):
    """Read only the Linux client's literal sync_dir, without shell expansion."""
    try:
        with config.open(encoding='utf-8') as stream:
            for line in stream:
                match = re.fullmatch(r'\s*sync_dir\s*=\s*"([^"\x00]+)"\s*(?:#.*)?', line)
                if match:
                    value = match[1]
                    path = home / value[2:] if value.startswith('~/') else Path(value)
                    if path.is_absolute() and path != home and path.parent != path and '..' not in path.parts:
                        return path
    except (OSError, ValueError):
        pass


def cloud_locations(home=None):
    """Map sync roots to optional provider hints for navigation, never mutation."""
    config = (Path(os.environ.get('XDG_CONFIG_HOME') or Path.home() / '.config')
              if home is None else Path(home) / '.config')
    home = Path(home or Path.home())
    hints = {}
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
    if sys.platform == 'linux':
        candidates.extend(home / name for name in ('pCloud', 'pCloudDrive', 'pCloud Drive'))
        if root := _onedrive_sync_folder(config / 'onedrive/config', home):
            candidates.append(root)
            hints[root] = 'onedrive'
    # Dropbox's public installation metadata may point outside the home folder.
    try:
        info = json.loads((home / '.dropbox/info.json').read_text())
        for account in info.values():
            if isinstance(account, dict) and isinstance(account.get('path'), str):
                root = Path(account['path'])
                if not root.is_absolute() or root == home or root.parent == root or '\x00' in str(root):
                    continue
                candidates.append(root)
                if sys.platform == 'linux':
                    hints[root] = 'dropbox' if root not in hints or hints[root] == 'dropbox' else 'unknown'
    except (OSError, ValueError, AttributeError):
        pass
    return {p: hints.get(p) for p in dict.fromkeys(candidates)
            if p.is_absolute() and (remote_location(p) or p.is_dir())}



def remote_filesystem(filesystem):
    return filesystem not in ('fuseblk', *NTFS_FUSE) and filesystem.startswith(('fuse', 'nfs', 'cifs', 'smb', '9p'))


def remote_location(directory):
    """Identify provider paths without probing a potentially unavailable server."""
    if os.name == 'nt':
        from .windows_native import remote_location as windows_remote
        return windows_remote(directory)
    path, _ = _linux_remote_location(directory)
    return path is not None


def gvfs_ftp_location(directory):
    """Recognize an FTP submount of GVFS without contacting the server."""
    if os.name == 'nt':
        return False
    path, mount = _linux_remote_location(directory)
    if mount is None or mount.filesystem != 'fuse.gvfsd-fuse':
        return False
    relative = path.relative_to(mount.root).parts
    return bool(relative and relative[0].startswith(('ftp:', 'ftps:')))


def smb_mount_key(directory):
    """Return the SMB share that owns a directory without contacting the server."""
    match = _smb_mount(directory)
    return match[0] if match else None


def smb_tree_location(directory):
    match = _smb_mount(directory)
    if match is None:
        return None
    key, root, resolved = match
    directory = Path(directory)
    # Retain the entered path spelling. An alias to part of a share can expose
    # only that branch and must not reveal unrelated siblings above the alias.
    branch = directory
    while resolved != root and branch.name == resolved.name:
        branch = branch.parent
        resolved = resolved.parent
    return key, branch


def _smb_mount(directory):
    if os.name == 'nt':
        return None
    path, mount = _linux_remote_location(directory)
    if mount is None:
        return None
    root = Path(mount.root)
    if mount.filesystem in ('cifs', 'smb3', 'smbfs'):
        return (mount.mount_id, mount.root), root, path
    if mount.filesystem == 'fuse.gvfsd-fuse':
        relative = path.relative_to(root).parts
        if relative and relative[0].startswith('smb-share:'):
            return (mount.mount_id, relative[0]), root / relative[0], path
    return None


def _linux_remote_location(directory):
    directory = Path(os.path.abspath(directory))
    mounts = []
    try:
        for mount in linux_mounts():
            if remote_filesystem(mount.filesystem):
                mounts.append((Path(mount.root), mount))
    except OSError:
        pass
    for _ in range(16):
        matches = (mount for root, mount in mounts if root == directory or root in directory.parents)
        mount = max(matches, key=lambda item: len(item.root), default=None)
        if mount is not None:
            return directory, mount
        # Resolve links only on local ancestors. Never stat/readlink a provider:
        # a local Downloads/OneDrive symlink can otherwise bypass remote guards.
        prefix = Path('/')
        changed = False
        for index, part in enumerate(directory.parts[1:], 1):
            prefix /= part
            try:
                link = os.readlink(prefix)
            except OSError:
                continue
            destination = Path(link) if os.path.isabs(link) else prefix.parent / link
            directory = Path(os.path.abspath(destination.joinpath(*directory.parts[index + 1:])))
            changed = True
            break
        if not changed:
            return None, None
    # Cyclic links must not trigger synchronous GUI filesystem probes.
    return directory, None
