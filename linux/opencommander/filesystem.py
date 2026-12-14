from dataclasses import dataclass
from pathlib import Path, PurePosixPath
import os
import re
import zipfile
import subprocess
import json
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
    provider_id: str = ''
    provider_version: tuple = ()
    thumbnail_version: tuple = ()
    thumbnail_share: str = ''
    thumbnail_snapshot: tuple = ()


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
        if os.name == 'nt' and hidden and any(entry.name.startswith('._') for entry in entries):
            entries = without_smb_companions(directory, entries, cancel)
        return sorted(entries, key=lambda e: (not e.directory, e.name.casefold()))
    if os.name == 'nt':
        from .windows_native import local_directory_entries
        entries = local_directory_entries(directory, hidden, cancel)
        if hidden and any(entry.name.startswith('._') for entry in entries):
            entries = without_smb_companions(directory, entries, cancel)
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
                entries.append(Entry(item.name, Path(item.path), item.is_dir(), info.st_size,
                                     info.st_mtime, item.is_symlink()))
            except FileNotFoundError:
                continue  # An external writer removed this entry while listing.
            except PermissionError as error:
                entries.append(Entry(item.name, Path(item.path), False, error=str(error)))
    return sorted(entries, key=lambda e: (not e.directory, e.name.casefold()))


def without_smb_companions(directory, entries, cancel):
    from .operations import SafetyError
    from .platform_support import native_path
    from .resumable_copy import is_appledouble_companion, is_windows_smb_partial

    if not is_windows_smb_partial(directory):
        return entries
    names = {entry.name for entry in entries}
    visible = []
    for entry in entries:
        if cancel is not None and cancel.is_set():
            return []
        if not (entry.directory or entry.link or entry.error):
            try:
                if is_appledouble_companion(native_path(entry.path), names):
                    continue
            except (OSError, SafetyError):
                # Keep an unconfirmed companion accessible in the listing.
                pass
        visible.append(entry)
    return visible


def archive_listing(path: Path, prefix=''):
    result = {}
    from .archives import open_archive
    with open_archive(path) as archive:
        for item in checked_members(archive):
            if not item.filename.startswith(prefix):
                continue
            remainder = item.filename[len(prefix):].rstrip('/')
            if not remainder:
                continue
            name, separator, _ = remainder.partition('/')
            directory = bool(separator) or item.is_dir()
            result[name] = Entry(name, path, directory, item.file_size if not directory else 0,
                                 member=prefix + name + ('/' if directory else ''))
    return sorted(result.values(), key=lambda e: (not e.directory, e.name.casefold()))


def mounted_locations():
    if os.name == 'nt':
        from .windows_native import drive_roots
        return drive_roots()
    result = []
    try:
        for line in Path('/proc/self/mountinfo').read_text().splitlines():
            fields = line.split()
            mount = re.sub(r'\\([0-7]{3})', lambda m: chr(int(m[1], 8)), fields[4])
            if mount.startswith(('/media/', '/mnt/', '/run/media/')):
                path = Path(mount)
                if path not in result:
                    result.append(path)
    except (OSError, IndexError):
        pass
    return result


def cloud_provider_candidates(home=None):
    """Return known sync roots with the provider from their discovery source."""
    home = Path(home or Path.home())
    candidates = {home / name: kind for name, kind in (
        ('Dropbox', 'dropbox'), ('OneDrive', 'onedrive'), ('Google Drive', 'drive'), ('Nextcloud', None),
        ('iCloud', 'iclouddrive'), ('iCloud Drive', 'iclouddrive'), ('iCloudDrive', 'iclouddrive'))}
    dropbox_settings = [home / '.dropbox/info.json']
    if os.name == 'nt':
        candidates[home / 'pCloud Drive'] = 'pcloud'
        candidates.update({Path(os.environ[key]): 'onedrive'
                           for key in ('OneDrive', 'OneDriveConsumer', 'OneDriveCommercial') if os.environ.get(key)})
        dropbox_settings.insert(0, Path(os.environ.get('LOCALAPPDATA', home / 'AppData/Local')) / 'Dropbox/info.json')
    for settings in dropbox_settings:
        try:
            info = json.loads(settings.read_text(encoding='utf-8'))
            candidates.update({Path(account['path']): 'dropbox' for account in info.values()
                               if isinstance(account, dict) and isinstance(account.get('path'), str)})
        except (OSError, ValueError, AttributeError):
            pass
    return {path: kind for path, kind in candidates.items() if path.is_absolute()}


def cloud_locations(home=None, *, with_providers=False):
    locations = {path: kind for path, kind in cloud_provider_candidates(home).items()
                 if remote_location(path) or path.is_dir()}
    return locations if with_providers else list(locations)


def remote_location(directory):
    """Identify provider paths without probing a potentially unavailable server."""
    if os.name == 'nt':
        from .windows_native import remote_location as windows_remote
        return windows_remote(directory)
    directory = Path(os.path.abspath(directory))
    mounts = []
    try:
        for line in Path('/proc/self/mountinfo').read_text().splitlines():
            before, after = line.split(' - ', 1)
            filesystem = after.split()[0]
            if not filesystem.startswith(('fuse', 'nfs', 'cifs', 'smb', '9p')):
                continue
            mount = Path(re.sub(r'\\([0-7]{3})', lambda m: chr(int(m[1], 8)), before.split()[4]))
            mounts.append(mount)
    except (OSError, ValueError, IndexError):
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
