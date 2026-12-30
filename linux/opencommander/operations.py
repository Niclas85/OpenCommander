"""Recoverable local file operations. No shell commands and no following symlinks.

Each copy is prepared on the target volume and published with RENAME_NOREPLACE.
A failed source cleanup must retain the complete destination. History is persistent,
but this is not a filesystem journal or a guarantee against power loss.
"""
from __future__ import annotations

import sys
import ctypes
import copy
from contextlib import contextmanager, ExitStack
import errno
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
from .platform_support import is_link, canonical_path, has_webdav_unc_root, native_path
import re
import shutil
import stat
import threading
import time
import uuid
import zipfile


@contextmanager
def writing_path(path):
    try:
        yield
    except PermissionError as error:
        if os.name == 'nt':
            from .windows_native import explain_volume_write_error
            detail = explain_volume_write_error(path, error)
            if detail is not error:
                raise detail from error
        raise


def make_private_directory(directory, prefix):
    # On Windows tempfile.mkdtemp can retry an ACL denial as a name collision.
    path = Path(directory) / (prefix + uuid.uuid4().hex)
    with writing_path(path):
        os.mkdir(native_path(path), 0o700)
    return path


class SafetyError(Exception):
    pass


class VerificationTimeChanged(SafetyError):
    """The same object reported a different write timestamp during verification."""


class UndoConflict(SafetyError):
    def __init__(self, code, path, message):
        self.details = {'code': code, 'path': str(path)}
        super().__init__(f'{message}\n{path}')


class Cancelled(SafetyError):
    pass


class CleanupError(SafetyError):
    """The destination is complete and must not be rolled back."""


class SequentialZipOutput:
    """Write ZIP data descriptors without probing a provider's seek support.

    Cache-off device mounts accept seek(0) on a new file, then reject backward
    seeks after a write. ZipFile's initial probe would wrongly mark them seekable.
    Omitting tell/seek explicitly selects its supported streaming ZIP format.
    """
    def __init__(self, stream):
        self.stream = stream

    def write(self, data):
        return self.stream.write(data)

    def flush(self):
        self.stream.flush()


def exists(path: Path) -> bool:
    return os.path.lexists(native_path(path))


def rename_new(source: Path, target: Path):
    """Linux atomic no-replace rename, including dangling symlink conflicts."""
    if os.name == 'nt':
        # MoveFileEx without REPLACE_EXISTING: Windows os.rename never replaces.
        with writing_path(target):
            os.rename(native_path(source), native_path(target))
        return
    libc = ctypes.CDLL(None, use_errno=True)
    rename = libc.renameat2
    rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    if rename(-100, os.fsencode(source), -100, os.fsencode(target), 1):
        number = ctypes.get_errno()
        if number in (errno.EINVAL, errno.ENOSYS, errno.EOPNOTSUPP):
            from .provider_mounts import same_mount
            from .transfer_store import mount_identity
            source_mount, target_mount = mount_identity(source.parent), mount_identity(target.parent)
            local_compatibility = bool(source_mount and source_mount == target_mount and
                                       source_mount['filesystem'] in ('fuseblk', 'exfat', 'vfat'))
            if same_mount(source, target) or local_compatibility:
                # rclone/FUSE cannot implement RENAME_NOREPLACE. Known rclone
                # and configured online mounts use provider-style guarded rename.
                # NTFS-3G and some removable-volume drivers reject this flag too.
                # The fallback checks conflicts, including dangling links, but
                # has no cross-client atomicity guarantee.
                try:
                    target.lstat()
                except FileNotFoundError:
                    pass
                else:
                    raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST), str(target))
                os.rename(source, target)
                return
        raise OSError(number, os.strerror(number), str(target))


def remove_tree(path: Path):
    path = native_path(path)
    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(path)
    else:
        path.unlink()


REMOTE_MTIME_SECOND_NS = 1_000_000_000


def fingerprint(path: Path, check=None, progress=None, *, ignore_inode=False, ignore_device=False, mtime_resolution_ns=1,
                directory_mtime_resolution_ns=None, ftp_times=False, ftp_reconnect=False,
                verify_entry=None, include_root_name=True, directory_progress=None, verification_identities=None,
                file_verified=None, provider_checksums=None, onedrive_version=None, onedrive_tree=None,
                provider_checksum='md5'):
    digest = hashlib.sha256()
    provider_paths = set(provider_checksums) if provider_checksums is not None else None
    dropbox_checksums = provider_paths is not None and provider_checksum == 'dropbox'
    provider_name = 'Dropbox' if dropbox_checksums else 'Google Drive'
    provider_label = 'Dropbox' if dropbox_checksums else 'Google-Drive'
    onedrive_paths = set(onedrive_tree) if onedrive_tree is not None else None
    coarse_digest = hashlib.sha256() if ftp_times else None
    whole_file_times = True
    checked_directories = []

    def list_directory(directory):
        if check:
            check()
        if directory_progress:
            directory_progress(directory)
        try:
            children = sorted(directory.iterdir(), key=lambda child: child.name)
        finally:
            if directory_progress:
                directory_progress(None)
        if check:
            check()
        return children

    def encode(value):
        data = str(value).encode('utf-8', 'surrogateescape')
        return str(len(data)).encode() + b':' + data

    def field(value, coarse_value=None):
        data = encode(value)
        digest.update(data)
        if coarse_digest is not None:
            coarse_digest.update(data if coarse_value is None else encode(coarse_value))

    def metadata_identity(info, *, across_reads=False):
        if onedrive_version is not None and stat.S_ISREG(info.st_mode):
            # The caller brackets the checksum read with the same Graph version.
            # WinFsp can synthesize a new inode and write time after a rename.
            return info.st_dev, info.st_mode, info.st_size
        if (provider_checksums is not None or onedrive_tree is not None) and stat.S_ISDIR(info.st_mode):
            # WinFsp may refresh synthetic directory attributes during the walk.
            # Paired provider inventories bind the directory and the walk checks
            # membership again before the caller accepts the copy.
            return info.st_dev, info.st_mode
        identity = info.st_dev, info.st_ino, info.st_mode, info.st_size
        return (*identity, getattr(info, 'st_birthtime_ns', None)) if across_reads else identity

    def check_metadata(item, initial):
        current = item.lstat()
        if metadata_identity(initial) != metadata_identity(current):
            raise SafetyError(f'File changed while verifying: {item}')
        verified_directory = (onedrive_tree is not None or dropbox_checksums) and stat.S_ISDIR(initial.st_mode)
        if onedrive_version is None and not verified_directory and initial.st_mtime_ns != current.st_mtime_ns:
            raise VerificationTimeChanged(f'File changed while verifying: {item}')

    def visit(item, is_root=False):
        nonlocal whole_file_times
        if check:
            check()
        info = item.lstat()
        if provider_paths is not None:
            if item not in provider_paths or (provider_checksums[item] is None) != stat.S_ISDIR(info.st_mode):
                raise SafetyError(f'{provider_label}-Zielstruktur geändert / {provider_name} destination tree changed: {item}')
            provider_paths.remove(item)
        if onedrive_paths is not None:
            relative = item.relative_to(native_path(path)).as_posix()
            version = onedrive_tree.get(relative)
            directory = stat.S_ISDIR(info.st_mode) and not item.is_junction()
            if (relative not in onedrive_paths or version[0] != directory
                    or (not directory and (not stat.S_ISREG(info.st_mode) or version[1] != info.st_size))):
                raise SafetyError('OneDrive-Zielstruktur geändert / OneDrive destination tree changed: ' + str(item))
            onedrive_paths.remove(relative)
        if verification_identities is not None:
            identity = metadata_identity(info, across_reads=True)
            if verification_identities.setdefault(item, identity) != identity:
                raise SafetyError(f'File changed while verifying: {item}')
        if include_root_name or not is_root:
            field(item.name)
        resolution = (directory_mtime_resolution_ns if stat.S_ISDIR(info.st_mode) and directory_mtime_resolution_ns
                      else mtime_resolution_ns)
        mtime = info.st_mtime_ns - info.st_mtime_ns % resolution
        if not ftp_reconnect and not ignore_device:
            field(info.st_dev)
        if not ignore_inode:
            field(info.st_ino)
        field(info.st_mode)
        if onedrive_version is not None:
            for value in onedrive_version:
                field(value)
        elif not (ftp_reconnect and stat.S_ISDIR(info.st_mode)):
            field(mtime, mtime - mtime % REMOTE_MTIME_SECOND_NS)
        if ftp_times and stat.S_ISREG(info.st_mode):
            whole_file_times &= info.st_mtime_ns % REMOTE_MTIME_SECOND_NS == 0
        children = None
        if stat.S_ISLNK(info.st_mode) or (os.name == 'nt' and item.is_junction()):
            content_proof = os.readlink(item)
            field(content_proof)
        elif stat.S_ISDIR(info.st_mode):
            children = list_directory(item)
            field(len(children))
            if verify_entry:
                checked_directories.append((item, info, [child.name for child in children]))
            for child in children:
                visit(child)
        elif stat.S_ISREG(info.st_mode):
            if onedrive_paths is not None:
                from .windows_native import uncached_digest
                # Use the fresh bytes directly. Graph inventories bracket this
                # read and tie it to the same object, path and content version.
                checksum = bytes.fromhex(uncached_digest(item, info, check, progress=progress))
            else:
                content = hashlib.sha256()
                provider_content = None
                if provider_paths is not None:
                    provider_content = hashlib.sha256() if dropbox_checksums else hashlib.md5(usedforsecurity=False)
                block_size = 4 * 1024 * 1024 if dropbox_checksums else 1024 * 1024
                with item.open('rb') as stream:
                    for block in iter(lambda: stream.read(block_size), b''):
                        if check:
                            check()
                        content.update(block)
                        if provider_content is not None:
                            provider_content.update(hashlib.sha256(block).digest() if dropbox_checksums else block)
                        if progress:
                            progress(len(block), item.name)
                if provider_content is not None and provider_content.hexdigest() != provider_checksums[item]:
                    raise SafetyError(f'{provider_label}-Prüfsumme stimmt nicht überein / {provider_name} checksum mismatch: {item}')
                checksum = content.digest()
            content_proof = checksum.hex() if verify_entry else None
            digest.update(checksum)
            if coarse_digest is not None:
                coarse_digest.update(checksum)
        else:
            raise SafetyError(f'Unsupported file: {item}')
        check_metadata(item, info)
        if verify_entry and children is None:
            verify_entry(item, info.st_mode, content_proof)
            if os.name == 'nt' and stat.S_ISREG(info.st_mode) and provider_paths is None and onedrive_paths is None:
                from .windows_native import uncached_digest
                fresh_proof = uncached_digest(item, info, check, provider_identity=onedrive_version is not None)
                if fresh_proof != content_proof:
                    raise SafetyError('Zieldatei wurde während der Abschlussprüfung geändert / '
                                      f'Published file changed during final verification: {item}')
                check_metadata(item, info)
        if file_verified and children is None:
            file_verified(item.name)

    visit(native_path(path), is_root=True)
    if provider_paths:
        raise SafetyError(f'{provider_label}-Zielstruktur unvollständig / {provider_name} destination tree incomplete: {path}')
    if onedrive_paths:
        raise SafetyError('OneDrive-Zielstruktur unvollständig / OneDrive destination tree incomplete: ' + str(path))
    # A server can preserve the directory mtime when another writer adds a
    # name. Validate membership only after all file proofs have completed.
    for directory, initial, names in reversed(checked_directories):
        current_names = [child.name for child in list_directory(directory)]
        if current_names != names:
            raise SafetyError('Inhalt des veröffentlichten Ordners wurde geändert / '
                              f'Published directory contents changed while verifying: {directory}')
        check_metadata(directory, initial)
        verify_entry(directory, initial.st_mode, current_names)
    if coarse_digest is not None:
        return digest.hexdigest(), coarse_digest.hexdigest(), whole_file_times
    return digest.hexdigest()


def safe_snapshot(path, check=None, progress=None, *, ignore_inode=False, ignore_device=False, mtime_resolution_ns=1,
                  directory_mtime_resolution_ns=None, ftp_times=False, ftp_reconnect=False, file_verified=None):
    try:
        if file_verified:
            return fingerprint(path, check, progress, ignore_inode=ignore_inode, mtime_resolution_ns=mtime_resolution_ns,
                               directory_mtime_resolution_ns=directory_mtime_resolution_ns, ftp_times=ftp_times,
                               ftp_reconnect=ftp_reconnect, file_verified=file_verified)
        if directory_mtime_resolution_ns is not None or ftp_times or ftp_reconnect:
            return fingerprint(path, check, progress, ignore_inode=ignore_inode,
                               mtime_resolution_ns=mtime_resolution_ns, ftp_reconnect=ftp_reconnect,
                               directory_mtime_resolution_ns=directory_mtime_resolution_ns, ftp_times=ftp_times)
        if ignore_device or mtime_resolution_ns != 1:
            return fingerprint(path, check, progress, ignore_inode=ignore_inode, ignore_device=ignore_device,
                               mtime_resolution_ns=mtime_resolution_ns)
        if progress:
            return fingerprint(path, check, progress, ignore_inode=ignore_inode)
        if ignore_inode:
            return fingerprint(path, check, ignore_inode=True)
        return fingerprint(path, check) if check else fingerprint(path)
    except Cancelled:
        raise
    except (OSError, SafetyError):
        return None  # A failed verification never invalidates a completed transfer.


def server_trash_snapshot(path, check):
    # A fresh WinFsp mount can assign different volume and inode numbers.
    # The separate connection binding supplies the server identity.
    return safe_snapshot(path, check, ignore_inode=True, ftp_reconnect=True,
                         mtime_resolution_ns=REMOTE_MTIME_SECOND_NS)


def is_windows_ntfs_backup(backup, *, directory=False):
    if os.name != 'nt':
        return False
    from .windows_native import mount_identity
    identity = mount_identity(backup)
    if not identity or identity['filesystem'].casefold() != 'ntfs':
        return False
    try:
        info = native_path(backup).lstat()
    except OSError:
        return False
    match = stat.S_ISDIR if directory else stat.S_ISREG
    return match(info.st_mode) and not info.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT


def windows_smb_share(path):
    from .provider_mounts import mount_namespace_path
    import win32wnet
    from pywintypes import error

    drive = mount_namespace_path(path).drive
    if drive.startswith('\\\\'):
        return drive.rstrip('\\').casefold()
    try:
        return win32wnet.WNetGetConnection(drive).rstrip('\\').casefold()
    except error:
        return None


def windows_move_source_location(path):
    share = windows_smb_share(path)
    if share:
        return {'share': share}
    from .windows_native import mount_identity

    volume = mount_identity(path)
    if volume and volume['filesystem'].casefold() == 'ntfs':
        return {'volume': volume}
    return None


def windows_undo_directory(path):
    from .transfer_store import directory_identity, mount_identity

    mount = mount_identity(path)
    if not mount or mount['filesystem'].casefold() not in ('ntfs', 'exfat', 'smb'):
        return None
    try:
        identity = directory_identity(path)
    except OSError:
        return None
    if not identity or not identity[1]:
        return None
    # The mounted volume is checked separately. A reattachment can change st_dev.
    return [mount, identity[1:]]


def replacement_path(target):
    """Keep the directory entry's spelling when Windows resolves a name alias."""
    if os.name != 'nt':
        return target
    from .provider_mounts import managed
    from .windows_native import lexical_remote_location

    if managed(target):
        return target
    share = None
    if lexical_remote_location(target):
        share = windows_smb_share(target)
        if not share:
            return target
        if has_webdav_unc_root(share):
            if not exists(target):
                return target
            # The redirector can resolve an alias but publish a MOVE with its
            # requested spelling. Use the exposed directory entry for both moves.
            aliases = []
            with os.scandir(native_path(target.parent)) as entries:
                for entry in entries:
                    if entry.name == target.name:
                        return target
                    if entry.name.lower() == target.name.lower():
                        aliases.append(entry.name)
            if len(aliases) == 1:
                return target.with_name(aliases[0])
            raise SafetyError(f'WebDAV-Zielname nicht eindeutig bestätigt / WebDAV destination name could not be confirmed: {target}')

    from pywintypes import error
    from win32file import FindFilesW
    from winerror import ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND

    path = str(native_path(target))
    literal_name = not any(char in target.name for char in '*?')
    try:
        if share is None and literal_name:
            # GetLongPathName can echo an already-long name with the caller's case.
            # An exact directory lookup returns cFileName, the stored spelling.
            entries = FindFilesW(path)
            return target.with_name(entries[0][8]) if len(entries) == 1 else target
        import win32api

        name = Path(win32api.GetLongPathName(path)).name
    except error as exc:
        if exc.winerror not in (ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND):
            raise
        return target
    if share and name == target.name and literal_name:
        # SMB can also echo caller casing. Query the entry before publishing
        # the replacement under the stored destination name.
        try:
            entries = FindFilesW(path)
        except error as exc:
            if exc.winerror not in (ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND):
                raise
        else:
            if len(entries) == 1:
                name = entries[0][8]
    if share and name == target.name and share.startswith(('\\\\wsl.localhost\\', '\\\\wsl$\\')):
        # The WSL redirector can echo the queried spelling even after looking
        # up an existing alias on a case-insensitive filesystem such as exFAT.
        try:
            identity = native_path(target).lstat()
            aliases = []
            if identity.st_ino:
                with os.scandir(native_path(target.parent)) as entries:
                    for entry in entries:
                        if entry.name == name:
                            return target
                        if (entry.name.casefold() == name.casefold()
                                and os.path.samestat(identity, os.lstat(entry.path))):
                            aliases.append(entry.name)
            if len(aliases) == 1:
                name = aliases[0]
        except OSError:
            pass
    return target.with_name(name)


def undo_backup_proof(backup, check=None):
    from .windows_native import locked_undo_backup
    try:
        with locked_undo_backup(backup, check) as (proof, _):
            return proof
    except OSError:
        return None


def undo_tree_identity(path):
    info = native_path(path).lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
        raise OSError(f'Undo tree is not a local directory: {path}')
    return [info.st_dev, info.st_ino, info.st_birthtime_ns]


def is_plain_ntfs_backup_tree(path):
    if not is_windows_ntfs_backup(path, directory=True):
        return False
    pending = [native_path(path)]
    try:
        while pending:
            with os.scandir(pending.pop()) as children:
                for child in children:
                    info = child.stat(follow_symlinks=False)
                    if info.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                        return False
                    if stat.S_ISDIR(info.st_mode):
                        pending.append(child.path)
    except OSError:
        return False
    return True


def undo_tree_digest(path, check=None):
    try:
        undo_tree_identity(path)
        return fingerprint(path, check, ignore_inode=True, include_root_name=False)
    except Cancelled:
        raise
    except (OSError, SafetyError):
        return None


def require_recorded_provider_mount(path, record):
    from .provider_mounts import managed, provider_mount
    if not managed(path) and provider_mount(path) is None:
        raise UndoConflict('provider_mount_unavailable', path,
                           'Undo stopped: the provider mount is unavailable. Reconnect the original location.')
    if os.name == 'nt':
        from .cloud_binding import CloudBindingChanged, path_generation

        try:
            same_account = path_generation(path) == record.get('cloud_binding')
        except CloudBindingChanged:
            same_account = False
        except (OSError, ValueError, RuntimeError) as error:
            raise UndoConflict('provider_mount_unavailable', path,
                               'Undo stopped: the provider mount could not be verified.') from error
        if not same_account:
            raise UndoConflict('cloud_account_changed', path,
                               'Undo stopped: this operation belongs to the previous cloud account.')


def require_recorded_webdav_mount(record, path):
    from .windows_mounts import webdav_mount, webdav_recovery_binding

    expected = record.get('snapshot_mount')
    if not expected or webdav_mount(path) != Path(expected):
        raise UndoConflict('provider_mount_unavailable', path,
                           'Undo stopped: the original WebDAV provider mount is unavailable. Reconnect the original location.')
    if record.get('snapshot_version') == 10 and webdav_recovery_binding(Path(expected)) != record['webdav_binding']:
        raise UndoConflict('provider_mount_unavailable', path,
                           'Undo stopped: the original WebDAV connection could not be verified.')


def recorded_snapshot(record, path, check=None):
    """Apply the saved proof format consistently to undo and move cleanup."""
    if os.name == 'nt' and record.get('windows_streams'):
        try:
            verify_windows_stream_tree(path, record['windows_streams'], check)
        except Cancelled:
            raise
        except (OSError, SafetyError):
            return None
    version = record.get('snapshot_version', 1)
    if version == 9:
        return fingerprint(path, check, ignore_inode=True, ftp_reconnect=True)
    if version == 2:
        require_recorded_provider_mount(path, record)
        return safe_snapshot(path, check, ignore_inode=True)
    if version == 3 and os.name == 'nt':
        from .windows_native import mount_identity
        expected = record.get('snapshot_mount')
        if not expected or mount_identity(path) != expected:
            raise SafetyError(f'Undo stopped: the original exFAT volume is unavailable.\n{path}')
        return safe_snapshot(path, check, ignore_inode=True)
    if version in (4, 10) and os.name == 'nt':
        require_recorded_webdav_mount(record, path)
        return safe_snapshot(path, check, ignore_inode=True, ignore_device=version == 10,
                             mtime_resolution_ns=REMOTE_MTIME_SECOND_NS)
    if version in (5, 6, 7) and os.name == 'nt':
        from .windows_mounts import ftp_mount_identity
        expected = record.get('snapshot_mount')
        if not expected or ftp_mount_identity(path) != expected:
            raise SafetyError(f'Undo stopped: the original FTP mount is unavailable.\n{path}')
        result = safe_snapshot(path, check, ignore_inode=True,
                               directory_mtime_resolution_ns=REMOTE_MTIME_SECOND_NS,
                               ftp_times=version >= 6, ftp_reconnect=version == 7)
        if version == 5 or result is None:
            return result
        exact, coarse, whole_file_times = result
        if whole_file_times and coarse == record.get('snapshot_ftp_seconds'):
            return record['snapshot']
        return exact
    if version == 8 and os.name == 'nt' and record.get('server_trash'):
        return server_trash_snapshot(path, check)
    if version == 1:
        return safe_snapshot(path, check)
    raise SafetyError('Verification stopped: unsupported snapshot format.')


def verify_windows_stream_tree(root, streams, check=None):
    from .windows_native import verify_named_streams

    for relative, expected in streams.items():
        subpath = Path(relative)
        if subpath.anchor or '..' in subpath.parts or any(':' in part for part in subpath.parts):
            raise SafetyError('Ungültiger Pfad zum Dateidatenstrom / Invalid named stream path')
        path = Path(root) / subpath
        if is_link(path):
            raise SafetyError(f'Datei durch Verknüpfung ersetzt / File replaced by a link: {path}')
        verify_named_streams(path, expected, check)


def unique_path(directory: Path, name: str) -> Path:
    candidate = directory / name
    number = 2
    while exists(candidate):
        p = Path(name)
        stem, suffix = p.stem, p.suffix
        counter = f' ({number})'
        if os.name == 'nt':
            # Leave room for the counter when the original name is at the Win32 limit.
            # Supplementary characters take two UTF-16 code units.
            unit_budget = 255 - len(counter)
            while len((stem + suffix).encode('utf-16-le', errors='surrogatepass')) > unit_budget * 2:
                if stem:
                    stem = stem[:-1]
                else:
                    suffix = suffix[:-1]
        candidate = directory / (stem + counter + suffix)
        number += 1
    return candidate


def selected_roots(paths):
    # Preserve symlinks as objects; resolve only the parent for containment checks.
    from .provider_mounts import mount_namespace_path
    unique = list(dict.fromkeys(mount_namespace_path(path) for path in paths))
    return [p for p in unique if not any(q != p and q in p.parents and not native_path(q).is_symlink() for q in unique)]


def validate_target(source, directory, resolved_directory=None):
    probe = native_path(source)
    if probe.is_dir() and not probe.is_symlink():
        origin = canonical_path(source)
        target = resolved_directory if resolved_directory is not None else canonical_path(directory)
        if origin == target or origin in target.parents:
            raise SafetyError('Ein Ordner kann nicht in sich selbst kopiert oder verschoben werden. Anderen Zielordner wählen. / '
                              f'A folder cannot be copied into itself. Choose another destination.\n{source} → {directory}')


def validate_transfer_paths(sources, directory):
    target = canonical_path(directory)
    parents_checked = set()
    for source in sources:
        parent = source.parent
        if parent not in parents_checked:
            parents_checked.add(parent)
            if parent != directory and canonical_path(parent) == target:
                raise SafetyError('Quelle und Ziel liegen im selben Ordner. Anderen Zielordner wählen. / '
                                  f'Source and destination are in the same folder. Choose another destination.\n{source} → {directory}')
        validate_target(source, directory, target)


class FileEngine:
    def __init__(self, state_dir: Path):
        self.state_dir = Path(state_dir)
        native_path(self.state_dir).mkdir(parents=True, exist_ok=True, mode=0o700)
        self.history_file = native_path(self.state_dir / 'history.json')
        self.history = []
        self.pending_provider_trash = []
        self.history_lock = threading.RLock()
        self.load_error = None
        self.cancel = threading.Event()
        self.pause = threading.Event()
        self.manual_pause = False
        self.resuming_copy = None
        self.progress = lambda count, name: None
        self.bytes_done = 0
        self.metrics_report = lambda _: None
        self.transfer_metrics = None
        self.compatibility_warnings = set()
        from .transfer_store import TransferStore
        self.transfers = TransferStore(self.state_dir)
        if self.history_file.exists():
            try:
                data = json.loads(self.history_file.read_text())
                pending = data.get('pending_provider_trash', [])
                if data.get('version') != 1 or not isinstance(data['history'], list) or not isinstance(pending, list):
                    raise ValueError('Unsupported history format')
                self.history = data['history']
                self.pending_provider_trash = pending
            except (OSError, ValueError, KeyError) as error:
                # Keep the original file; do not silently overwrite unreadable recovery metadata.
                self.load_error = str(error)

    def fork(self):
        """Independent transfer state; recovery metadata remains shared and serialized."""
        engine = copy.copy(self)
        engine.cancel = threading.Event()
        engine.pause = threading.Event()
        engine.resuming_copy = None
        engine.progress = lambda *_: None
        engine.metrics_report = lambda _: None
        engine.transfer_metrics = None
        engine.bytes_done = 0
        engine.compatibility_warnings = set()
        return engine

    def save(self):
        with self.history_lock:
            self._save()

    def _save(self):
        if self.load_error:
            raise SafetyError(f'History could not be read: {self.history_file}\n{self.load_error}')
        temp = native_path(self.state_dir / f'.history-{uuid.uuid4().hex}')
        try:
            with temp.open('x', encoding='utf-8') as stream:
                os.chmod(temp, 0o600)
                # Unconfirmed provider mutations are kept separately from visible receipts.
                history = [row for row in self.history if row['label'] != 'provider_trash' or row['records']]
                data = {'version': 1, 'history': history}
                if self.pending_provider_trash:
                    data['pending_provider_trash'] = self.pending_provider_trash
                json.dump(data, stream, ensure_ascii=True, indent=2)
                stream.flush()
                os.fsync(stream.fileno())
            if os.name == 'nt':
                from .windows_native import replace_history_file

                replace_history_file(temp, self.history_file)
            else:
                os.replace(temp, self.history_file)
        except OSError as error:
            from .transfer_store import TransferStorageFull, is_full_storage

            if is_full_storage(error):
                raise TransferStorageFull(errno.ENOSPC, 'Transfer history storage is full') from error
            raise
        finally:
            temp.unlink(missing_ok=True)

    def begin(self, label):
        self.save()  # Verify recovery storage before modifying user files.
        self.bytes_done = 0
        self.compatibility_warnings.clear()
        operation = {'id': uuid.uuid4().hex, 'label': label, 'time': time.time(), 'records': []}
        with self.history_lock:
            self.history.append(operation)
        return operation

    def record(self, operation, source, destination, kind, backup=None, cancellable=False, *, refresh=None,
               ftp_reconnect=False, verify_entry=None, windows_streams=None, provider_inventory=None,
               smb_original_names=None, onedrive_receipt=None, onedrive_inventory=None, smb_publication_guard=None,
               provider_checksum='md5'):
        def save_record(record):
            with self.history_lock:
                if refresh is None:
                    operation['records'].append(record)
                    try:
                        self.save()
                    except Exception:
                        operation['records'].pop()
                        raise
                else:
                    previous = refresh.copy()
                    refresh.update(record)
                    try:
                        self.save()
                    except Exception:
                        refresh.clear()
                        refresh.update(previous)
                        raise

        check = self.check_cancel if cancellable else None
        if windows_streams:
            verify_windows_stream_tree(destination, windows_streams, check)
        def verification_progress(size, name):
            self.transfer_metrics['verify_bytes_checked'] = self.transfer_metrics.get('verify_bytes_checked', 0) + size
            self.report_transfer('verifying', name)
        progress = verification_progress if cancellable and self.transfer_metrics is not None else None
        verification_options = {}
        if progress and self.transfer_metrics.get('provider_directory'):
            def verify_file(name):
                self.transfer_metrics['verify_files_checked'] += 1
                self.report_transfer('verifying', name)

            verification_options['file_verified'] = verify_file
            verification_start = {key: self.transfer_metrics.get(key, 0)
                                  for key in ('verify_bytes_checked', 'verify_files_checked')}

        def directory_progress(directory):
            # An in-flight filesystem call belongs to the live view only.
            metrics = dict(self.transfer_metrics)
            if directory is not None:
                metrics['directory_check'] = {
                    'path': Path(destination.name) / directory.relative_to(native_path(destination)),
                    'started': time.monotonic(),
                }
            self.metrics_report(metrics)

        from .provider_mounts import managed, provider_mount
        provider = managed(destination) or provider_mount(destination) is not None
        exfat_mount = None
        cloud_binding = None
        webdav = None
        webdav_binding = None
        ftp_identity = None
        if os.name == 'nt':
            from .provider_mounts import portable
            from .windows_native import mount_identity
            if not provider:
                identity = mount_identity(destination)
                if identity and identity['filesystem'].casefold() == 'exfat':
                    exfat_mount = identity
            settle = None
            if portable(destination):
                from .windows_devices import settle
            elif provider:
                from .windows_mounts import ftp_mount_identity, settle, webdav_mount, webdav_recovery_binding
                from .cloud_binding import path_generation
                cloud_binding = path_generation(destination)
                webdav = webdav_mount(destination)
                if webdav is None:
                    ftp_identity = ftp_mount_identity(destination)
                elif operation['label'] == 'trash':
                    webdav_binding = webdav_recovery_binding(webdav)
            if settle is not None:
                try:
                    settle(destination)
                except (OSError, ValueError, KeyError, TypeError):
                    if verify_entry:
                        raise SafetyError('Zielprüfung vorübergehend nicht möglich. Fortsetzen versucht erneut. / '
                                          f'Cannot verify the destination yet. Resume to retry: {destination}') from None
                    # A retry has already verified the published bytes against
                    # the durable copy checkpoint. Still require a stable
                    # filesystem fingerprint even if mount control is offline.
                    if refresh is None:
                        save_record({'source': str(source), 'destination': str(destination),
                            'kind': kind, 'backup': str(backup) if backup else None,
                            'snapshot': None, 'snapshot_version': 2, 'reverted': False})
                        return
        def capture(report=True, *, provider_checksums=None, onedrive_tree=None):
            report_bytes = progress if report else None
            report_options = verification_options if report else {}
            if report_options:
                self.transfer_metrics.update(verification_start)
            if verify_entry:
                # A native network copy needs a successful proof against the
                # transfer checkpoints, even if a plain undo fingerprint could be made.
                options = dict(verify_entry=verify_entry, directory_progress=directory_progress if report_bytes else None,
                               verification_identities={}, ignore_inode=provider, **report_options)
                if provider_checksums is not None:
                    options.update(provider_checksums=provider_checksums, provider_checksum=provider_checksum)
                if onedrive_copy is not None:
                    options['onedrive_version'] = onedrive_copy['version']
                if onedrive_tree is not None:
                    options['onedrive_tree'] = onedrive_tree
                checked_before = self.transfer_metrics.get('verify_bytes_checked', 0) if report_bytes else 0
                retry_time_change = os.name == 'nt'
                # The SMB directory cache can outlive the shorter negative
                # entry cache. Keep checking while the saved share still matches.
                missing_delays = iter((.1, .2, .4, .8) + (1,) * 23)
                while True:
                    try:
                        return fingerprint(destination, check, report_bytes, **options)
                    except VerificationTimeChanged:
                        if not retry_time_change:
                            raise
                        retry_time_change = False
                    except FileNotFoundError as error:
                        if (smb_publication_guard is None or not error.filename
                                or native_path(error.filename) != native_path(destination)):
                            raise
                        delay = next(missing_delays, None)
                        if delay is None:
                            raise
                        # After a successful SMB rename, the redirector can briefly
                        # report the final name as missing. Keep the identities
                        # already observed and verify the entire copy again.
                        if check:
                            check()
                        time.sleep(delay)
                        if check:
                            check()
                        smb_publication_guard()
                    if report_bytes:
                        self.transfer_metrics['verify_bytes_checked'] = checked_before
                        if report_options:
                            self.transfer_metrics.update(verification_start)
            if webdav is not None:
                # The mount can show a cached, subsecond timestamp until a WebDAV refresh.
                # The consistency check during each read still compares the exact attributes.
                return safe_snapshot(destination, check, report_bytes, ignore_inode=True, ignore_device=webdav_binding is not None,
                                     mtime_resolution_ns=REMOTE_MTIME_SECOND_NS, **report_options)
            if ftp_identity is not None:
                # WinFsp can change the volume number on remount, and FTP can report
                # a cached directory timestamp after rename. The configured endpoint,
                # tree contents, modes and file timestamps still identify the transfer.
                return safe_snapshot(destination, check, report_bytes, ignore_inode=True,
                                     directory_mtime_resolution_ns=REMOTE_MTIME_SECOND_NS,
                                     ftp_times=True, ftp_reconnect=ftp_reconnect, **report_options)
            if provider or exfat_mount:
                # Provider refresh and exFAT directory-entry moves can change inode
                # numbers without changing data. The read still checks file identity
                # while computing the content fingerprint.
                return safe_snapshot(destination, check, report_bytes, ignore_inode=True, **report_options)
            return safe_snapshot(destination, check, report_bytes, **report_options)
        onedrive_copy = onedrive_receipt() if onedrive_receipt else None
        onedrive_before = onedrive_inventory() if onedrive_inventory else None
        if provider_inventory is not None:
            before = provider_inventory()
            checksums = {native_path(destination) / name: checksum for name, (_, checksum) in before[1].items()}
            # The same stream supplies the checkpoint SHA-256 and the checksum
            # reported by the provider. Recheck its identities and versions.
            snapshot = capture(provider_checksums=checksums)
            if provider_inventory() != before:
                provider_name = 'Dropbox' if provider_checksum == 'dropbox' else 'Google Drive'
                provider_label = 'Dropbox' if provider_checksum == 'dropbox' else 'Google-Drive'
                raise SafetyError(f'{provider_label}-Ziel während der Prüfung geändert / '
                                  f'{provider_name} destination changed during verification')
        elif onedrive_before is not None:
            snapshot = capture(onedrive_tree=onedrive_before[1])
            if onedrive_inventory() != onedrive_before:
                raise SafetyError('OneDrive-Ziel während der Prüfung geändert / OneDrive destination changed during verification')
        else:
            snapshot = capture()
        if provider and provider_inventory is None and onedrive_before is None:
            # FUSE may refresh attributes on the first read following a rename.
            # Record only a settled fingerprint, keeping undo's strict comparison.
            reported_tree = snapshot is not None
            for _ in range(3):
                time.sleep(0.02)
                # Confirm a settled fingerprint without counting the same files twice.
                current = capture(report=not verification_options or not reported_tree)
                if current is not None and current == snapshot:
                    break
                snapshot = current
                reported_tree |= current is not None
            else:
                snapshot = None
        if verify_entry and snapshot is None:
            raise SafetyError('Zielprüfung noch nicht abgeschlossen. Fortsetzen versucht erneut. / '
                              f'Destination verification did not settle. Resume to retry: {destination}')
        if onedrive_receipt and onedrive_receipt() != onedrive_copy:
            raise SafetyError('OneDrive-Veröffentlichung wurde während der Prüfung geändert / OneDrive publication changed during verification')
        record = {'source': str(source), 'destination': str(destination),
            'kind': kind, 'backup': str(backup) if backup else None,
            'snapshot': snapshot, 'reverted': False}
        if windows_streams:
            record['windows_streams'] = windows_streams
        if onedrive_copy:
            record['onedrive_copy'] = onedrive_copy
        if smb_original_names:
            record['smb_original_names'] = smb_original_names
        if backup and kind == 'copy' and is_windows_ntfs_backup(backup):
            proof = undo_backup_proof(backup, check)
            record['backup_digest'] = proof['digest'] if proof else None
            record['backup_identity'] = proof['identity'] if proof else None
        elif backup and kind == 'copy' and is_plain_ntfs_backup_tree(backup):
            record['backup_tree_digest'] = undo_tree_digest(backup, check)
            try:
                record['backup_tree_identity'] = undo_tree_identity(backup)
            except OSError:
                record['backup_tree_digest'] = None
        if webdav is not None:
            record.update(snapshot_version=4, snapshot_mount=str(webdav))
            if webdav_binding is not None:
                record.update(snapshot_version=10, webdav_binding=webdav_binding)
        elif ftp_identity is not None:
            exact, coarse = snapshot[:2] if snapshot is not None else (None, None)
            record.update(snapshot_version=7 if ftp_reconnect else 6, snapshot_mount=ftp_identity,
                          snapshot=exact, snapshot_ftp_seconds=coarse)
        elif provider:
            record['snapshot_version'] = 2
            if cloud_binding is not None:
                record['cloud_binding'] = cloud_binding
        elif exfat_mount:
            record.update(snapshot_version=3, snapshot_mount=exfat_mount)
        if os.name == 'nt' and operation['label'] == 'move' and record.get('snapshot_version', 1) in (1, 3):
            if location := windows_undo_directory(Path(source).parent):
                record['move_source_directory'] = location
        if verify_entry and check:
            check()
        save_record(record)

    def remember_provider_trash(self, operation, selection):
        from .cloud_trash import selection_record

        intent = dict(id=operation['id'], time=operation['time'], selection=selection_record(selection))
        with self.history_lock:
            # This object was just verified at its active path. Supersede any
            # earlier uncertain request for that same object and account.
            self.pending_provider_trash[:] = [row for row in self.pending_provider_trash if not (
                row['selection']['path'] == str(selection.path)
                and row['selection']['identity'] == selection.identity
                and row['selection']['version'][0] == selection.version[0])]
            self.pending_provider_trash.append(intent)
            self._save()
        return intent

    def discard_provider_trash_intent(self, intent):
        with self.history_lock:
            if intent in self.pending_provider_trash:
                self.pending_provider_trash.remove(intent)
                self._save()

    def record_provider_trash(self, operation, source, provider, *, intent=None):
        with self.history_lock:
            if intent is not None:
                if intent not in self.pending_provider_trash:
                    return False
                self.pending_provider_trash.remove(intent)
            if operation not in self.history:
                self.history.append(operation)
                self.history.sort(key=lambda row: row['time'])
            operation['records'].append({'source': str(source), 'destination': provider,
                                         'kind': 'provider_trash', 'reverted': False})
            self._save()
            return True

    def latest_undoable(self):
        latest = next((operation for operation in reversed(self.history)
                       if operation['label'] != 'provider_trash' and not operation.get('undone')
                       and not operation.get('retained_copy')), None)
        if latest is not None and not latest.get('undo_unavailable'):
            return latest

    def finish(self, operation):
        with self.history_lock:
            if self.compatibility_warnings:
                operation['warnings'] = sorted(self.compatibility_warnings)
            error = sys.exc_info()[1]
            if error is not None:
                operation['error'] = str(error)
            if not operation['records']:
                self.history.remove(operation)
            self.save()

    def check_cancel(self):
        if self.cancel.is_set():
            raise Cancelled('Cancelled')

    def report_transfer(self, phase, name=''):
        if self.transfer_metrics is not None:
            self.transfer_metrics.update(phase=phase, name=name, bytes_done=self.bytes_done)
            self.metrics_report(dict(self.transfer_metrics))

    def plan_transfer(self, sources):
        totals = {}
        self.transfer_metrics = dict(phase='planning', name='', bytes_done=0, bytes_total=0,
                                     files_done=0, files_total=0, has_directories=False)
        self.bytes_done = 0
        self.report_transfer('planning')
        for source in sources:
            size = files = 0
            queue = [native_path(source)]
            while queue:
                self.check_cancel()
                item = queue.pop()
                info = item.lstat()
                if os.name == 'nt' and item.is_junction():
                    raise SafetyError(f'Junction nicht rekursiv kopieren / Cannot recursively copy junction: {item}')
                if stat.S_ISDIR(info.st_mode):
                    self.transfer_metrics['has_directories'] = True
                    queue.extend(item.iterdir())
                else:
                    files += 1
                    if stat.S_ISREG(info.st_mode):
                        size += info.st_size
                self.report_transfer('planning', item.name)
            totals[source] = (size, files)
        self.transfer_metrics.update(bytes_total=sum(size for size, _ in totals.values()),
                                     files_total=sum(files for _, files in totals.values()))
        return totals

    def unsupported_provider_feature(self, error, target, warning):
        from .provider_mounts import managed, provider_mount
        if isinstance(error, NotImplementedError):
            # Python can lack a no-follow metadata API even on a local volume.
            # Do not fall back to following a potentially replaced symlink.
            self.compatibility_warnings.add(warning)
            return
        unsupported = error.errno in (errno.EOPNOTSUPP, errno.ENOSYS)
        if os.name == 'nt':
            # Windows may map ERROR_NOT_SUPPORTED to errno.EINVAL.
            from .windows_native import lexical_remote_location
            unsupported |= getattr(error, 'winerror', None) in (50, 120)
            remote = unsupported and lexical_remote_location(target)
        else:
            remote = unsupported and (managed(target) or provider_mount(target) is not None)
        if not remote:
            raise error
        self.compatibility_warnings.add(warning)

    def copy_metadata(self, source, target):
        if os.name == 'nt':
            from .provider_mounts import portable
            if portable(target):
                self.compatibility_warnings.add('MTP: Gerätezeitstempel und Dateirechte bleiben geräteabhängig / Device timestamps and permissions are device-specific')
                return
            from .windows_native import set_copy_attributes, set_times
            info = source.stat(follow_symlinks=False)
            for callback in (lambda: set_times(target, info),
                             lambda: set_copy_attributes(target, info.st_file_attributes)):
                try:
                    callback()
                except (OSError, NotImplementedError) as error:
                    self.unsupported_provider_feature(error, target,
                        'NAS/Online: Dateiattribute nur teilweise übernommen / Some file attributes unsupported')
            return
        try:
            shutil.copystat(source, target, follow_symlinks=False)
        except (OSError, NotImplementedError) as error:
            self.unsupported_provider_feature(error, target,
                'NAS/Online: Dateiattribute nur teilweise übernommen / Some file attributes unsupported')
            info = source.stat(follow_symlinks=False)
            # A missing chmod implementation must not prevent supported timestamps,
            # nor should unsupported timestamps prevent supported permissions.
            for callback in (lambda: os.utime(target, ns=(info.st_atime_ns, info.st_mtime_ns), follow_symlinks=False),
                             lambda: os.chmod(target, stat.S_IMODE(info.st_mode), follow_symlinks=False)):
                try:
                    callback()
                except (OSError, NotImplementedError) as unsupported:
                    self.unsupported_provider_feature(unsupported, target,
                        'NAS/Online: Dateiattribute nur teilweise übernommen / Some file attributes unsupported')

    def copy_file(self, source, target, *, allow_reparse=True):
        if self.resuming_copy is not None:
            from .resumable_copy import copy_file
            return copy_file(self, source, target)
        source, target = native_path(source), native_path(target)
        self.check_cancel()
        info = source.lstat()
        if not allow_reparse and info.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
            raise SafetyError(f'Undo cannot copy a reparse point in the backup: {source}')
        self.report_transfer('copying', source.name)
        windows_data = os.name == 'nt' and (stat.S_ISDIR(info.st_mode) or stat.S_ISREG(info.st_mode))
        if windows_data:
            from .windows_native import copy_named_streams, named_stream_proof, verify_named_streams
            streams = named_stream_proof(source, self.check_cancel)
        if stat.S_ISLNK(info.st_mode):
            os.symlink(os.readlink(source), target,
                       target_is_directory=bool(getattr(info, 'st_file_attributes', 0) & 16))
        elif stat.S_ISDIR(info.st_mode):
            target.mkdir()
            for item in sorted(source.iterdir()):
                if allow_reparse:
                    self.copy_file(item, target / item.name)
                else:
                    self.copy_file(item, target / item.name, allow_reparse=False)
        elif stat.S_ISREG(info.st_mode):
            from .resumable_copy import needs_native_network_readback, sync_copied_file, verify_written_copy
            verify = needs_native_network_readback(target) or needs_native_network_readback(source)
            digest = hashlib.sha256() if verify else None
            with source.open('rb') as inp, target.open('xb') as out:
                for block in iter(lambda: inp.read(1024 * 1024), b''):
                    self.check_cancel()
                    out.write(block)
                    if digest is not None:
                        digest.update(block)
                    self.bytes_done += len(block)
                    self.progress(self.bytes_done, source.name)
                    self.report_transfer('copying', source.name)
                self.report_transfer('flushing', source.name)
                out.flush()
                sync_copied_file(self, out.fileno(), target)
            if digest is not None:
                verify_written_copy(self, source, target, digest.hexdigest(), info.st_size)
        else:
            raise SafetyError(f'Unsupported file: {source}')
        if windows_data:
            copy_named_streams(source, target, streams, self.check_cancel)
            verify_named_streams(source, streams, self.check_cancel)
        if not stat.S_ISLNK(info.st_mode):
            self.copy_metadata(source, target)
        if not stat.S_ISDIR(info.st_mode) and self.transfer_metrics is not None:
            self.transfer_metrics['files_done'] += 1
            self.report_transfer('copying', source.name)

    def publish(self, payload: Path, target: Path, replace=False, *, backup_dir=None):
        backup = None
        if exists(target):
            if not replace:
                raise FileExistsError(str(target))
            backup = (backup_dir or payload.parent) / 'previous'
            rename_new(target, backup)
        try:
            rename_new(payload, target)
        except Exception as error:
            if backup:
                try:
                    rename_new(backup, target)
                except OSError as recovery_error:
                    raise SafetyError(f'{error}\nRecovery retained: {backup}\n{recovery_error}') from error
            raise
        return backup

    def copy_to(self, source: Path, target: Path, replace=False, *, before_publish=None, prepare_payload=None):
        staging = make_private_directory(native_path(target.parent), '.OpenCommanderTransfer-')
        try:
            payload = staging / 'payload'
            self.copy_file(source, payload)
            if prepare_payload is not None:
                prepare_payload(payload)
            if before_publish is not None:
                before_publish()
            self.check_cancel()
            return self.publish(payload, target, replace)
        finally:
            # Never discard a displaced original, even after a failed rollback.
            if not exists(staging / 'previous'):
                shutil.rmtree(staging, ignore_errors=True)

    def move_to(self, source, target, replace=False, *, prepare_payload=None):
        if os.name == 'nt':
            from .windows_mounts import ensure_move_destination
            ensure_move_destination(target.parent)
        present = exists(target)
        if present and not replace:
            raise FileExistsError(str(target))
        if not present and prepare_payload is None:
            try:
                rename_new(source, target)
                return None
            except OSError as error:
                if error.errno != errno.EXDEV:
                    raise
        options = {} if prepare_payload is None else {'prepare_payload': prepare_payload}
        # A replacement copy must finish before touching either original.
        backup = self.copy_to(source, target, True, **options) if present else self.copy_to(source, target, **options)
        if os.name == 'nt':
            ensure_move_destination(target.parent)
        try:
            remove_tree(source)
        except OSError as error:
            raise CleanupError(f'Source cleanup failed. Complete copy retained: {target}'
                + (f'\nPrevious version: {backup}' if backup else '')) from error
        return backup

    def protect_state(self, paths):
        for path in paths:
            path = Path(path)
            if not native_path(path).is_symlink():
                resolved = canonical_path(path)
                state = canonical_path(self.state_dir)
                if resolved == state or resolved in state.parents or state in resolved.parents:
                    raise SafetyError(f'The active recovery profile cannot be modified: {path}')

    def transfer(self, paths, directory, move=False, conflict='keep', job_id=None):
        if job_id is not None:
            from .resumable_copy import transfer
            return transfer(self, job_id)
        from .provider_mounts import mount_namespace_path
        directory = mount_namespace_path(directory) if os.name == 'nt' else Path(directory)
        if not native_path(directory).is_dir():
            raise NotADirectoryError(str(directory))
        sources = selected_roots(paths)
        if move:
            self.protect_state(sources)
        # Only forbid writing within the profile, not to its ancestors.
        if canonical_path(directory) == canonical_path(self.state_dir) or canonical_path(self.state_dir) in canonical_path(directory).parents:
            raise SafetyError('The recovery profile cannot be a destination')
        validate_transfer_paths(sources, directory)
        try:
            totals = self.plan_transfer(sources)
        except Exception:
            self.transfer_metrics = None
            raise
        try:
            operation = self.begin('move' if move else 'copy')
        except Exception:
            self.transfer_metrics = None
            raise
        try:
            for source in sources:
                self.check_cancel()
                preferred = directory / source.name
                if source == preferred:
                    if move:
                        size, files = totals[source]
                        self.bytes_done += size
                        self.transfer_metrics['files_done'] += files
                        continue
                    target = unique_path(directory, source.name)
                else:
                    target = unique_path(directory, source.name) if conflict == 'keep' else replacement_path(preferred)
                before_bytes = self.bytes_done
                before_files = self.transfer_metrics['files_done']
                self.report_transfer('moving' if move else 'copying', source.name)
                action = self.move_to if move else self.copy_to
                backup = action(source, target, conflict == 'replace')
                if move and self.transfer_metrics['files_done'] == before_files:
                    # A same-volume rename transfers logical bytes without copying.
                    size, files = totals[source]
                    self.bytes_done = before_bytes + size
                    self.transfer_metrics['files_done'] += files
                self.report_transfer('verifying', source.name)
                self.record(operation, source, target, 'move' if move else 'copy', backup)
            self.report_transfer('complete')
        finally:
            self.transfer_metrics = None
            self.finish(operation)
        return operation

    def rename(self, source, name):
        from .platform_support import validate_component
        validate_component(name)
        source = Path(source)
        self.protect_state([source])
        if not name or name in ('.', '..') or '/' in name or '\0' in name:
            raise SafetyError('Invalid name')
        target = source.parent / name
        operation = self.begin('rename')
        try:
            rename_new(source, target)
            self.record(operation, source, target, 'move')
        finally:
            self.finish(operation)

    def mkdir(self, directory, name, *, direct_onedrive=False):
        from .platform_support import validate_component
        validate_component(name)
        if not name or name in ('.', '..') or '/' in name or '\0' in name:
            raise SafetyError('Invalid name')
        target = native_path(Path(directory) / name)
        operation = self.begin('mkdir')
        try:
            with writing_path(target):
                target.mkdir()
            from .cloud_listing import CloudAccountCheckError
            try:
                self.record(operation, target, target, 'copy')
            except CloudAccountCheckError:
                if not direct_onedrive:
                    raise
                # The mount already confirmed creation. A changed account cannot supply an undo proof.
                operation['records'].append(dict(source=str(target), destination=str(target), kind='copy',
                                                 snapshot=None, backup=None, reverted=False))
            if direct_onedrive and operation['records'][0]['snapshot'] is None:
                operation['undo_unavailable'] = True
            return operation if direct_onedrive else None
        finally:
            self.finish(operation)

    def new_file(self, directory, name):
        from .platform_support import validate_component
        validate_component(name)
        if not name or name in ('.', '..') or '/' in name or '\0' in name:
            raise SafetyError('Invalid name')
        target = native_path(Path(directory) / name)
        operation = self.begin('new_file')
        try:
            # Exclusive creation never truncates an existing file or link.
            with writing_path(target), target.open('xb'):
                pass
            self.record(operation, target, target, 'copy')
        finally:
            self.finish(operation)

    def trash(self, paths):
        paths = selected_roots(paths)
        self.protect_state(paths)
        operation = self.begin('trash')
        try:
            for source in selected_roots(paths):
                self.check_cancel()
                if source == Path(source.anchor):
                    raise SafetyError('The filesystem root cannot be removed')
                binding = None
                if os.name == 'nt':
                    from .windows_mounts import server_recovery_mount
                    binding = server_recovery_mount(source, self.state_dir)
                if binding:
                    self._trash_server_item(operation, source, binding)
                    continue
                try:
                    root = make_private_directory(native_path(source.parent), '.OpenCommanderTrash-')
                except OSError as error:
                    if os.name == 'nt' and getattr(error, 'winerror', None) == 19:
                        # No recovery directory or move has been created for this item.
                        error.blocked_trash_source = source
                    raise
                target = root / source.name
                rename_new(source, target)
                self.record(operation, source, target, 'move')
        finally:
            self.finish(operation)
        return operation

    def _trash_server_item(self, operation, source, binding):
        proof = server_trash_snapshot(source, self.check_cancel)
        if proof is None:
            raise SafetyError('Serverdatei nicht verifizierbar / Server item could not be verified')
        folder = make_private_directory(source.parent, '.OpenCommanderTrash-')
        target = folder / source.name
        record = dict(kind='move', source=str(source), destination=str(target), backup=None, snapshot=proof,
                      snapshot_version=8, reverted=False, server_trash=binding, server_trash_pending=True)
        self._server_trash_paths(record)
        with self.history_lock:
            operation['records'].append(record)
            self.save()
        rename_error = None
        try:
            rename_new(source, target)
        except OSError as error:
            # WinFsp may return an I/O error after the server applied the rename.
            # Recheck by reading both paths instead of issuing another rename.
            rename_error = error
        result = self._observe_server_trash(record)
        if result == 'trashed':
            self._save_server_trash_result(operation, record, result)
            return
        if result == 'original':
            self._save_server_trash_result(operation, record, result)
            if rename_error is not None:
                raise rename_error
            raise SafetyError('Serverdatei blieb am Originalort / Server item remains at its original path')
        raise SafetyError('Servervorgang noch nicht bestätigt. Verbindung erneut öffnen. / '
                          'Server operation unconfirmed. Reopen the connection to check it.')

    def _server_trash_paths(self, record):
        from .windows_mounts import server_recovery_mount

        source, target = Path(record['source']), Path(record['destination'])
        binding = record['server_trash']
        if (target.parent.parent != source.parent or target.name != source.name
                or not re.fullmatch(r'\.OpenCommanderTrash-[a-f0-9]{32}', target.parent.name)
                or server_recovery_mount(source, self.state_dir) != binding
                or server_recovery_mount(target, self.state_dir) != binding
                or is_link(target.parent)):
            raise SafetyError('Ursprüngliche Serververbindung nicht verfügbar / Original server connection unavailable')
        return source, target

    def _observe_server_trash(self, record):
        from .windows_mounts import settle

        def present(path):
            try:
                native_path(path).lstat()
            except FileNotFoundError:
                return False
            return True

        for retry in range(3):
            self.check_cancel()
            try:
                source, target = self._server_trash_paths(record)
                if not settle(source) or not settle(target):
                    return None
                original, recovery = present(source), present(target)
                if original != recovery:
                    location = source if original else target
                    observed = server_trash_snapshot(location, self.check_cancel)
                    if observed == record['snapshot'] and (original, recovery) == (present(source), present(target)):
                        self._server_trash_paths(record)
                        return 'original' if original else 'trashed'
            except Cancelled:
                raise
            except (OSError, ValueError, KeyError, TypeError, SafetyError):
                pass
            if retry < 2:
                time.sleep(.12)
        return None

    def _save_server_trash_result(self, operation, record, result):
        with self.history_lock:
            if record in operation['records'] and record.pop('server_trash_pending', None):
                if result == 'original':
                    operation['records'].remove(record)
                self.save()

    def reconcile_server_trash(self, root):
        count = 0
        for operation in tuple(self.history):
            for record in tuple(operation['records']):
                if record.get('server_trash_pending') and record['server_trash']['root'] == str(root):
                    result = self._observe_server_trash(record)
                    if not result:
                        continue
                    with self.history_lock:
                        if operation not in self.history or not record.get('server_trash_pending'):
                            continue
                        self._save_server_trash_result(operation, record, result)
                        if not operation['records']:
                            self.history.remove(operation)
                        elif not any(row.get('server_trash_pending') for row in operation['records']):
                            operation.pop('error', None)
                        self.save()
                    count += 1
        return count

    def chained_move_source_proof(self, operation, source):
        """Bind the exact object at the public destination of an earlier move."""
        with self.history_lock:
            previous = next((dict(row) for entry in reversed(self.history) if entry is not operation
                             and not entry.get('undone') for row in reversed(entry['records'])
                             if not row.get('reverted') and row['destination'] == str(source)), None)
        if not previous or previous['kind'] != 'move' or previous.get('snapshot_version', 1) != 1:
            return None
        location = windows_move_source_location(source)
        if not location or not previous.get('snapshot') or recorded_snapshot(previous, source, self.check_cancel) != previous['snapshot']:
            return None
        proof = dict(location=location, snapshot=previous['snapshot'])
        if previous.get('windows_streams'):
            proof['windows_streams'] = previous['windows_streams']
        return proof

    def verify_chained_move_source(self, proof, path):
        if (windows_move_source_location(path) != proof['location']
                or recorded_snapshot(proof, path, self.check_cancel) != proof['snapshot']):
            raise UndoConflict('backup_changed', path, 'Undo stopped: source recovery changed or cannot be verified.')

    def undo_preserved_source(self, record, source, target, *, source_receipt_verified=False):
        """Restore a provider object using journaled same-provider renames."""
        from .provider_mounts import managed, provider_mount
        chained = record.get('chained_move_source')
        if chained:
            if windows_move_source_location(source.parent) != chained['location']:
                raise UndoConflict('backup_changed', source, 'Undo stopped: the original source volume is unavailable.')
        elif not managed(source) and provider_mount(source) is None:
            raise SafetyError('Source provider is unavailable')
        backup = Path(record['source_backup'])
        if (backup.parent.parent != source.parent or not backup.parent.name.startswith('.OpenCommanderMove-')
                or backup.name != source.name or is_link(backup.parent)):
            raise SafetyError('Invalid source recovery path')
        receipt = record.get('provider_source_receipt')
        if receipt:
            from .windows_mounts import settle

            settle(backup)
        backup_exists = exists(backup)
        if not backup_exists and not record.get('undo_destination_recovery'):
            raise SafetyError('Undo stopped: source recovery is missing')
        if not source_receipt_verified:
            original = backup if backup_exists else source
            if chained:
                self.verify_chained_move_source(chained, original)
                matches = True
            elif receipt:
                from .cloud_trash import _drive_history_main, mounted_move_file_receipt

                matches = mounted_move_file_receipt(_drive_history_main(self), original, self.cancel,
                                                   identity=receipt['identity']) == receipt
            else:
                proof = record['preserved_source_snapshot']
                matches = proof and safe_snapshot(original, self.check_cancel, ignore_inode=True) == proof
            if not matches:
                raise SafetyError('Undo stopped: source recovery changed or cannot be verified')
        if backup_exists and exists(source):
            raise SafetyError('Undo stopped: original path is occupied')
        recovery = record.get('undo_destination_recovery')
        if recovery:
            recovery = Path(recovery)
            if (recovery.parent.parent != target.parent or not recovery.parent.name.startswith('.OpenCommanderUndo-')
                    or recovery.name != target.name or is_link(recovery.parent)):
                raise SafetyError('Invalid destination recovery path')
        else:
            container = make_private_directory(native_path(target.parent), '.OpenCommanderUndo-')
            # Store the provider's registered namespace, not the Win32 extended
            # path alias used only for the mkdir system call.
            recovery = target.parent / container.name / target.name
            record['undo_destination_recovery'] = str(recovery)
            self.save()
        published = target if exists(target) else recovery
        if exists(target) and exists(recovery):
            raise SafetyError('Undo stopped: ambiguous destination recovery')
        if record['snapshot'] is None or recorded_snapshot(record, published, self.check_cancel) != record['snapshot']:
            raise SafetyError('Undo stopped: destination changed or cannot be verified')
        if exists(target):
            rename_new(target, recovery)
        if exists(backup):
            rename_new(backup, source)
        if chained:
            self.verify_chained_move_source(chained, source)
        record['recovery'] = str(recovery)
        record['reverted'] = True
        self.save()

    def _undo_provider_local_replacement(self, record, source, target, backup):
        from .cloud_trash import mounted_move_file_receipt
        from .resumable_copy import mount_completed_provider_move
        from .windows_native import locked_undo_backup

        saved = record['provider_local_replace']
        main = mount_completed_provider_move(self, [saved['profile']])
        expected = saved['receipt']
        cloud_backup = Path(record['source_backup'])
        backup_proof = {'digest': record['backup_digest'], 'identity': record['backup_identity']}

        def verify_cloud(*, allow_backup):
            original = mounted_move_file_receipt(main, source, self.cancel, identity=expected['identity'])
            retained = mounted_move_file_receipt(main, cloud_backup, self.cancel, identity=expected['identity'])
            if original == expected and retained is None:
                return
            if allow_backup and original is None and retained == expected:
                return
            raise UndoConflict('destination_changed', source, 'Undo stopped: the original cloud object changed or is missing.')

        verify_cloud(allow_backup=not record['reverted'])
        if not exists(backup):
            if record['reverted'] and undo_backup_proof(target, self.check_cancel) == backup_proof:
                return  # The last local rename completed before the previous process stopped.
            raise UndoConflict('backup_changed', backup, 'Undo stopped: the original local backup is missing.')
        if undo_backup_proof(backup, self.check_cancel) != backup_proof:
            raise UndoConflict('backup_changed', backup, 'Undo stopped: the original local backup changed.')
        if not record['reverted']:
            # The provider receipt already authenticates the recovery object's
            # identity and bytes. A WinFsp content read can fail after rename.
            self.undo_preserved_source(record, source, target, source_receipt_verified=True)
        verify_cloud(allow_backup=False)
        if exists(target):
            raise UndoConflict('target_occupied', target, 'Undo stopped: the destination path is occupied.')
        with locked_undo_backup(backup, self.check_cancel) as (observed, restore):
            if observed != backup_proof:
                raise UndoConflict('backup_changed', backup, 'Undo stopped: the original local backup changed.')
            self.check_cancel()
            restore(target)

    def undo(self, operation_id=None, *, only=None):
        if not self.history:
            return
        operation = next(op for op in self.history if op['id'] == operation_id) if operation_id else self.latest_undoable()
        if operation is None or any(operation.get(key) for key in ('undone', 'undo_unavailable', 'retained_copy')):
            return
        if operation['label'] == 'provider_trash':
            raise SafetyError('Beim Anbieter wiederherstellen / Restore using the provider trash')
        if not self.transfers.error and any(job.get('operation') == operation['id'] for job in self.transfers.jobs()):
            raise SafetyError('Kopierauftrag zuerst fortsetzen oder abbrechen / Resume or cancel the copy job before undo')
        try:
            if only is not None:
                if os.name != 'nt' or operation['label'] != 'trash' or not any(
                        row is only for row in operation['records']):
                    raise SafetyError('Invalid trash selection')
                self._undo_records(operation, only=only)
                with self.history_lock:
                    if only in operation['records']:
                        operation['records'].remove(only)
                    if operation['records']:
                        self.save()
                        return
            else:
                self._undo_records(operation)
        except (UndoConflict, Cancelled) as error:
            with self.history_lock:
                operation['undo_error'] = error.details if isinstance(error, UndoConflict) else {'code': 'cancelled'}
                self._save()
            raise
        with self.history_lock:
            saved_routes = operation.get('undo_history_records')
            provider_move = 'provider_move_profiles' in operation
            if saved_routes is None and not provider_move:
                self.history.remove(operation)
                self._save()
                return

            retained = list(operation.get('undo_retained_copies', ()))
            if provider_move:
                retained.extend(
                    {'source': record['source'], 'destination': record['recovery'], 'kind': 'copy'}
                    for record in operation['records']
                    if record.get('provider_move_receipt') and record.get('reverted') and record.get('recovery')
                )
            previous = operation.copy()
            operation.pop('undo_retained_copies', None)
            operation.pop('undo_history_records', None)
            if saved_routes is not None:
                operation['records'] = saved_routes
            operation['undone'] = True
            operation.pop('undo_error', None)
            if retained:
                self.history.append({'id': uuid.uuid4().hex, 'label': 'copy', 'time': time.time(),
                                     'records': retained, 'retained_copy': True})
            try:
                self._save()
            except Exception:
                # Keep the completed recovery checkpoint for a retry of the single history update.
                if retained:
                    self.history.pop()
                operation.clear()
                operation.update(previous)
                raise

    def _undo_smb_trash(self, operation, share, only=None):
        from .provider_mounts import mount_namespace_path

        pending = []
        for record in reversed(operation['records']):
            if only is not None and record is not only:
                continue
            self.check_cancel()
            source = mount_namespace_path(record['source'])
            recovery = mount_namespace_path(record['destination'])
            if windows_smb_share(source) != share or windows_smb_share(recovery) != share:
                raise UndoConflict('destination_changed', source, 'Undo stopped: the original SMB share is unavailable.')
            if (recovery.parent.parent != source.parent or not recovery.parent.name.startswith('.OpenCommanderTrash-')
                    or recovery.name != source.name or is_link(recovery.parent)):
                raise UndoConflict('destination_changed', recovery, 'Undo stopped: invalid SMB recovery path.')
            already_restored = record.get('reverted', False)
            if exists(source):
                if not (already_restored or record.get('undo_smb_rename')) or exists(recovery):
                    raise UndoConflict('source_occupied', source, 'Undo stopped: original path is occupied.')
                proof_path = source
            elif already_restored:
                raise UndoConflict('destination_changed', source, 'Undo stopped: restored item is missing.')
            else:
                proof_path = recovery
                pending.append((record, source, recovery))
            if not record['snapshot'] or recorded_snapshot(record, proof_path, self.check_cancel) != record['snapshot']:
                raise UndoConflict('destination_changed', proof_path, 'Undo stopped: file changed or cannot be verified.')

        for record, source, recovery in pending:
            self.check_cancel()
            if windows_smb_share(source) != share:
                raise UndoConflict('destination_changed', source, 'Undo stopped: the original SMB share is unavailable.')
            operation['undo_smb_share'] = share
            record['undo_smb_rename'] = True
            self.save()  # Preserve intent before the atomic SMB rename.
            try:
                rename_new(recovery, source)
            except FileExistsError as error:
                raise UndoConflict('source_occupied', source, 'Undo stopped: original path is occupied.') from error

    def _undo_records(self, operation, only=None):
        if operation.get('provider_sync_unverified') and operation['records'] and not operation.get('provider_copy_profiles'):
            for record in reversed(operation['records']):
                self.check_cancel()
                if record.get('snapshot_version') == 2:
                    require_recorded_provider_mount(Path(record['destination']), record)
                elif record.get('snapshot_version') in (4, 10) and os.name == 'nt':
                    require_recorded_webdav_mount(record, Path(record['destination']))
            target = operation['records'][-1]['destination']
            raise UndoConflict('cloud_sync_unverified', target, 'Undo stopped: cloud sync cannot be verified independently.')
        move_profile = None
        if 'provider_move_profiles' in operation:
            from .resumable_copy import mount_completed_provider_move
            move_profile = mount_completed_provider_move(self, operation['provider_move_profiles'])
        copy_profile = None
        if 'provider_copy_profiles' in operation:
            from .resumable_copy import mount_completed_provider_move
            copy_profile = mount_completed_provider_move(self, operation['provider_copy_profiles'])
        if os.name == 'nt':
            from .cloud_trash import preflight_drive_export_undo, preflight_drive_replacement_undo
            preflight_drive_replacement_undo(self, operation)
            preflight_drive_export_undo(self, operation)
        if os.name == 'nt' and operation['label'] == 'trash':
            share = operation.get('undo_smb_share')
            if not share and operation['records'] and all(
                    record.get('snapshot_version', 1) == 1 for record in operation['records']):
                shares = {windows_smb_share(record['source']) for record in operation['records']}
                if len(shares) == 1:
                    share = shares.pop()
            if share:
                return self._undo_smb_trash(operation, share, only)
        for record in list(reversed(operation['records'])):
            if only is not None and record is not only:
                continue
            self.check_cancel()
            source, target = Path(record['source']), Path(record['destination'])
            if os.name == 'nt' and operation['label'] == 'trash' and record.get('windows_bin'):
                from .windows_recycle import restore_bin
                restore_bin(record)
                with self.history_lock:
                    operation['records'].remove(record)
                    self.save()
                continue
            if os.name == 'nt' and record.get('server_trash'):
                self._server_trash_paths(record)
                if record.get('server_trash_pending'):
                    result = self._observe_server_trash(record)
                    if not result:
                        raise UndoConflict('destination_changed', target, 'Undo stopped: server operation is unconfirmed.')
                    self._save_server_trash_result(operation, record, result)
                    if result == 'original':
                        continue
                from .windows_mounts import settle
                settle(source)
                settle(target)
            if os.name == 'nt' and record.get('drive_native'):
                from .cloud_trash import undo_native_drive_rename
                undo_native_drive_rename(self, record)
                with self.history_lock:
                    operation['records'].remove(record)
                    self.save()
                continue
            if os.name == 'nt' and record.get('onedrive_copy'):
                from .onedrive_upload import undo_copy
                undo_copy(self, record, target)
                with self.history_lock:
                    operation['records'].remove(record)
                    self.save()
                continue
            backup = Path(record['backup']) if record.get('backup') else None
            if copy_profile is not None:
                from .cloud_trash import mounted_move_file_receipt
                publication = record['publication']
                current = Path(record['recovery']) if record['reverted'] else target
                binding = publication['target']['identity']
                if mounted_move_file_receipt(copy_profile, current, self.cancel, identity=binding,
                                             directory=None) != publication['target']:
                    raise UndoConflict('destination_changed', target, 'Undo stopped: the published cloud item changed.')
                if backup:
                    previous = target if record['reverted'] and not exists(backup) else backup
                    if mounted_move_file_receipt(copy_profile, previous, self.cancel, identity=binding,
                                                 directory=None) != publication['previous']:
                        raise UndoConflict('backup_changed', backup, 'Undo stopped: the previous cloud object changed.')
            if os.name == 'nt' and backup and record.get('provider_local_replace'):
                self._undo_provider_local_replacement(record, source, target, backup)
                with self.history_lock:
                    operation['records'].remove(record)
                    self.save()
                continue
            if (os.name == 'nt' and backup and record['kind'] == 'copy'
                    and ('backup_digest' in record or is_windows_ntfs_backup(backup))):
                self._undo_ntfs_replacement(record, target, backup)
                operation['records'].remove(record)
                self.save()
                continue
            if (os.name == 'nt' and backup and record['kind'] == 'copy'
                    and ('backup_tree_digest' in record or is_plain_ntfs_backup_tree(backup))):
                self._undo_ntfs_tree_replacement(record, target, backup)
                operation['records'].remove(record)
                self.save()
                continue
            preserved_source = (record.get('preserved_source_snapshot') or record.get('provider_source_receipt')
                                or record.get('chained_move_source'))
            windows_plain_move = (os.name == 'nt' and operation['label'] == 'move' and record['kind'] == 'move'
                                  and not preserved_source and record.get('snapshot_version', 1) in (1, 3))
            if windows_plain_move and not record['reverted']:
                original_source = record.get('move_source_directory')
                if (not native_path(source.parent).is_dir()
                        or (original_source and windows_undo_directory(source.parent) != original_source)):
                    raise UndoConflict('source_location_unavailable', source,
                                       'Rückgängig gestoppt: Ursprüngliche Quelle nicht verfügbar. / '
                                       'Undo stopped: the original source location is unavailable.')
            if (os.name == 'nt' and backup and record['kind'] == 'move'
                    and not preserved_source
                    and (record.get('undo_move') or self._same_ntfs_replacement(source, target, backup, record))):
                self._undo_ntfs_move_replacement(record, source, target, backup)
                operation['records'].remove(record)
                self.save()
                continue
            move_receipt = record.get('provider_move_receipt')
            if move_receipt:
                from .cloud_trash import _drive_history_main, mounted_move_file_receipt

                main = move_profile if move_profile is not None else _drive_history_main(self)
                receipt = move_receipt['backup']
                previous = backup if exists(backup) else target if record['reverted'] else None
                if (previous is None or mounted_move_file_receipt(
                        main, previous, self.cancel, identity=receipt['identity']) != receipt):
                    raise UndoConflict('backup_changed', backup, 'Undo stopped: the previous cloud object changed.')
            check_move_locations = (os.name == 'nt' and backup and record['kind'] == 'move'
                                    and not preserved_source and record.get('snapshot_version', 1) in (1, 3))
            if not record['reverted'] and preserved_source:
                self.undo_preserved_source(record, source, target)
            if not record['reverted']:
                snapshot = recorded_snapshot(record, target, self.check_cancel)
                if record['snapshot'] is None or snapshot != record['snapshot']:
                    raise UndoConflict('destination_changed', target, 'Undo stopped: file changed or cannot be verified.')
                if record['kind'] == 'move':
                    if record.get('snapshot_version') == 10:
                        require_recorded_webdav_mount(record, target)
                    if exists(source):
                        # Both spellings can resolve to the renamed file on Windows.
                        case_alias = (os.name == 'nt' and operation['label'] == 'rename'
                                      and source == target and source.name != target.name
                                      and os.path.samestat(native_path(source).lstat(), native_path(target).lstat()))
                        if not case_alias:
                            raise UndoConflict('source_occupied', source, 'Undo stopped: original path is occupied.')
                        rename_new(target, source)
                    else:
                        native_path(source.parent).mkdir(parents=True, exist_ok=True)
                        try:
                            if original_names := record.get('smb_original_names'):
                                from .resumable_copy import restore_smb_spelling

                                def prepare_payload(payload):
                                    restore_smb_spelling(payload, original_names, self.check_cancel)

                                self.move_to(target, source, prepare_payload=prepare_payload)
                            else:
                                self.move_to(target, source)
                        except CleanupError:
                            record['reverted'] = True
                            self.save()
                            raise
                else:
                    recovery = make_private_directory(native_path(target.parent), '.OpenCommanderUndo-') / target.name
                    rename_new(target, recovery)
                    record['recovery'] = str(recovery)
                    if os.name == 'nt':
                        from .windows_mounts import settle
                        try:
                            settle(target)
                        except (OSError, ValueError, KeyError, TypeError):
                            pass  # Undo retains its recovery data even if refresh is unavailable.
                record['reverted'] = True
                if check_move_locations:
                    record['undo_move_locations'] = [windows_undo_directory(source.parent),
                                                     windows_undo_directory(target.parent)]
                self.save()
            if check_move_locations:
                from_directory, to_directory = record.get('undo_move_locations', (None, None))
                if (not exists(source)
                        or (from_directory and windows_undo_directory(source.parent) != from_directory)):
                    raise UndoConflict('source_location_unavailable', source,
                                       'Rückgängig gestoppt: Ursprüngliche Quelle nicht verfügbar. / '
                                       'Undo stopped: the original source location is unavailable.')
                if to_directory and windows_undo_directory(target.parent) != to_directory:
                    raise UndoConflict('destination_location_unavailable', target,
                                       'Rückgängig gestoppt: Ursprüngliches Ziel nicht verfügbar. / '
                                       'Undo stopped: the original destination location is unavailable.')
                if not exists(backup):
                    raise UndoConflict('backup_changed', backup,
                                       'Rückgängig gestoppt: Ursprüngliche Sicherung fehlt. / '
                                       'Undo stopped: the original backup is missing.')
            if backup and ((not move_receipt and copy_profile is None) or exists(backup)):
                rename_new(backup, target)
            if move_profile is None:
                with self.history_lock:
                    completed = operation['records'].index(record)
                    operation['records'].pop(completed)
                    previous = operation.get('undo_retained_copies', [])
                    if move_receipt and record.get('recovery'):
                        route = {'source': record['source'], 'destination': record['recovery'], 'kind': 'copy'}
                        operation['undo_retained_copies'] = [*previous, route]
                    try:
                        self._save()  # A retry never repeats an already completed record.
                    except Exception:
                        operation['records'].insert(completed, record)
                        if not previous:
                            operation.pop('undo_retained_copies', None)
                        else:
                            operation['undo_retained_copies'] = previous
                        raise

    @staticmethod
    def _same_ntfs_replacement(source, target, backup, record):
        from .windows_native import mount_identity

        if source.name != target.name or record.get('snapshot_version', 1) != 1:
            return False
        identity = mount_identity(source)
        if not identity or identity['filesystem'].casefold() != 'ntfs' or mount_identity(target) != identity:
            return False
        try:
            devices = {native_path(path).stat().st_dev for path in (source.parent, target.parent, backup)}
        except OSError:
            return False
        return len(devices) == 1 and (is_windows_ntfs_backup(backup) or is_plain_ntfs_backup_tree(backup))

    def _undo_ntfs_move_replacement(self, record, source, target, backup):
        from .windows_native import mount_identity

        def original_proof(path):
            try:
                info = native_path(path).lstat()
                digest = fingerprint(path, self.check_cancel, include_root_name=False)
                return [info.st_birthtime_ns, digest]
            except Cancelled:
                raise
            except (OSError, SafetyError):
                return None

        def occupied_source():
            return UndoConflict('source_occupied', source, 'Undo stopped: original path is occupied.')

        def changed_backup():
            return UndoConflict('backup_changed', backup, 'Undo stopped: backup changed or cannot be verified.')

        def changed_destination():
            return UndoConflict('destination_changed', target, 'Undo stopped: file changed or cannot be verified.')

        saved = record.get('undo_move')
        if saved is None:
            if record['reverted']:
                if not record['snapshot'] or recorded_snapshot(record, source, self.check_cancel) != record['snapshot']:
                    raise occupied_source()
            else:
                if exists(source):
                    raise occupied_source()
                if not record['snapshot'] or recorded_snapshot(record, target, self.check_cancel) != record['snapshot']:
                    raise changed_destination()
            proof = original_proof(backup)
            if proof is None:
                raise changed_backup()
            if 'backup_digest' in record and undo_backup_proof(backup, self.check_cancel) != {
                    'digest': record['backup_digest'], 'identity': record['backup_identity']}:
                raise changed_backup()
            if 'backup_tree_digest' in record and (
                    undo_tree_digest(backup, self.check_cancel) != record['backup_tree_digest']
                    or undo_tree_identity(backup) != record['backup_tree_identity']):
                raise changed_backup()
            saved = {'mount': mount_identity(target), 'backup_proof': proof}
            record['undo_move'] = saved
            self.save()

        if mount_identity(source) != saved['mount'] or mount_identity(target) != saved['mount']:
            raise SafetyError('Undo stopped: the original NTFS volume is unavailable.')

        if exists(source):
            if recorded_snapshot(record, source, self.check_cancel) != record['snapshot']:
                raise occupied_source()
        elif not record['reverted']:
            if recorded_snapshot(record, target, self.check_cancel) != record['snapshot']:
                raise changed_destination()
            if original_proof(backup) != saved['backup_proof']:
                raise changed_backup()
            self.check_cancel()
            rename_new(target, source)
        else:
            raise UndoConflict('source_occupied', source, 'Undo stopped: the restored source is missing.')
        if not record['reverted']:
            record['reverted'] = True
            self.save()

        if exists(target):
            if not exists(backup) and original_proof(target) == saved['backup_proof']:
                return
            raise UndoConflict('target_occupied', target, 'Undo stopped: the destination path is occupied.')
        if original_proof(backup) != saved['backup_proof']:
            raise changed_backup()
        self.check_cancel()
        rename_new(backup, target)

    def _undo_ntfs_replacement(self, record, target, backup):
        from .windows_native import locked_undo_backup

        def changed_backup():
            return UndoConflict('backup_changed', backup, 'Undo stopped: backup changed or cannot be verified.')

        recovery = Path(record['recovery']) if record.get('recovery') else None
        if recovery is not None:
            if (recovery.parent.parent != native_path(target.parent) or recovery.name != target.name
                    or not recovery.parent.name.startswith('.OpenCommanderUndo-') or is_link(recovery.parent)):
                raise SafetyError('Invalid destination recovery path')
            if exists(recovery):
                if record['snapshot'] is None or recorded_snapshot(record, recovery, self.check_cancel) != record['snapshot']:
                    raise UndoConflict('destination_changed', recovery, 'Undo stopped: file changed or cannot be verified.')
                if not exists(target):
                    record['reverted'] = True
                elif record['reverted']:
                    if not exists(backup) and record.get('backup_identity'):
                        published = undo_backup_proof(target, self.check_cancel)
                        if published == {'digest': record['backup_digest'], 'identity': record['backup_identity']}:
                            return  # A previous process published the original before saving history.
                    raise UndoConflict('target_occupied', target, 'Undo stopped: the destination path is occupied.')

        observed = undo_backup_proof(backup, self.check_cancel)
        if not observed:
            raise changed_backup()
        expected = {field: record.get('backup_' + field, observed[field]) for field in ('digest', 'identity')}
        if observed != expected:
            raise changed_backup()
        stage = backup.parent
        cleanup_stage = bool(backup.name == 'previous' and native_path(stage.parent) == native_path(target.parent)
                             and re.fullmatch(r'\.OpenCommanderTransfer-[0-9a-f]{32}', stage.name))
        with ExitStack() as guards:
            try:
                proof, restore = guards.enter_context(locked_undo_backup(
                    backup, self.check_cancel, cleanup_stage=cleanup_stage))
            except OSError as error:
                raise changed_backup() from error
            if proof != expected:
                raise changed_backup()
            self.check_cancel()
            if 'backup_identity' not in record:
                record.update(backup_digest=proof['digest'], backup_identity=proof['identity'])
                self.save()
            displaced_here = False
            if not record['reverted']:
                if record['snapshot'] is None or recorded_snapshot(record, target, self.check_cancel) != record['snapshot']:
                    raise UndoConflict('destination_changed', target, 'Undo stopped: file changed or cannot be verified.')
                self.check_cancel()
                if recovery is None:
                    recovery = make_private_directory(native_path(target.parent), '.OpenCommanderUndo-') / target.name
                    record['recovery'] = str(recovery)
                    self.save()
                rename_new(target, recovery)
                displaced_here = True
                record['reverted'] = True
                self.save()
            try:
                if displaced_here and recorded_snapshot(record, recovery, self.check_cancel) != record['snapshot']:
                    raise UndoConflict('destination_changed', target, 'Undo stopped: file changed or cannot be verified.')
                restore(target)
            except (OSError, SafetyError):
                if displaced_here and not exists(target):
                    rename_new(recovery, target)
                    record['reverted'] = False
                    self.save()
                raise

    def _undo_ntfs_tree_replacement(self, record, target, backup):
        def changed(path):
            return UndoConflict('backup_changed', path, 'Undo stopped: backup changed or cannot be verified.')

        def changed_destination():
            return UndoConflict('destination_changed', target, 'Undo stopped: file changed or cannot be verified.')

        def occupied():
            return UndoConflict('target_occupied', target, 'Undo stopped: the destination path is occupied.')

        transaction = record.get('undo_tree')
        if transaction is None:
            private = make_private_directory(native_path(target.parent), '.OpenCommanderUndo-')
            transaction = {'root': str(private), 'identity': undo_tree_identity(private)}
            record['undo_tree'] = transaction
            self.save()
        else:
            private = Path(transaction['root'])
            if (private.parent != native_path(target.parent) or not private.name.startswith('.OpenCommanderUndo-')
                    or undo_tree_identity(private) != transaction['identity']):
                raise SafetyError('Invalid destination recovery path')

        staged = private / 'previous'
        displaced_parent = private / 'displaced'
        displaced = displaced_parent / target.name
        expected = record.get('backup_tree_digest')

        def is_verified_version(path, identity):
            if not exists(path) or not identity or not expected:
                return False
            try:
                return (undo_tree_identity(path) == identity
                        and undo_tree_digest(path, self.check_cancel) == expected)
            except OSError:
                return False

        def publish_original():
            if not is_verified_version(staged, transaction.get('staged_identity')):
                raise changed(staged)
            if not is_verified_version(backup, transaction.get('backup_identity')):
                raise changed(backup)
            self.check_cancel()
            # Publishing the original directory preserves its NTFS metadata,
            # streams, and file identities. The private copy verifies the read.
            rename_new(backup, target)

        def discard_incomplete_stage():
            if exists(staged):
                remove_tree(staged)
            private.rmdir()
            record.pop('undo_tree')
            self.save()

        try:
            if exists(displaced):
                if (record['snapshot'] is None
                        or recorded_snapshot(record, displaced, self.check_cancel) != record['snapshot']):
                    raise changed_destination()
                if exists(target):
                    if exists(backup) or not is_verified_version(target, transaction.get('backup_identity')):
                        raise occupied()
                else:
                    publish_original()
            else:
                if record['snapshot'] is None or recorded_snapshot(record, target, self.check_cancel) != record['snapshot']:
                    raise changed_destination()
                if not is_verified_version(staged, transaction.get('staged_identity')):
                    if exists(staged):
                        if transaction.get('staged_identity'):
                            raise changed(staged)
                        remove_tree(staged)  # A previous process stopped while preparing this copy.
                    observed = undo_tree_digest(backup, self.check_cancel)
                    if 'backup_tree_digest' not in record:
                        expected = observed
                    if not observed or observed != expected:
                        raise changed(backup)
                    try:
                        identity = undo_tree_identity(backup)
                    except OSError as error:
                        raise changed(backup) from error
                    if record.get('backup_tree_identity', identity) != identity:
                        raise changed(backup)
                    if 'backup_tree_identity' not in record:
                        record.update(backup_tree_digest=expected, backup_tree_identity=identity)
                        self.save()
                    transaction['backup_identity'] = identity
                    self.copy_file(backup, staged, allow_reparse=False)
                    if undo_tree_digest(staged, self.check_cancel) != expected:
                        raise changed(backup)
                    transaction['staged_identity'] = undo_tree_identity(staged)
                    self.save()
                if recorded_snapshot(record, target, self.check_cancel) != record['snapshot']:
                    raise changed_destination()
                displaced_parent.mkdir(exist_ok=True)
                undo_tree_identity(displaced_parent)
                self.check_cancel()
                rename_new(target, displaced)
                try:
                    if recorded_snapshot(record, displaced, self.check_cancel) != record['snapshot']:
                        raise changed_destination()
                    publish_original()
                except (OSError, SafetyError):
                    if not exists(target):
                        rename_new(displaced, target)
                    raise
        except Cancelled:
            if not exists(displaced):
                if exists(displaced_parent):
                    displaced_parent.rmdir()
                discard_incomplete_stage()
            raise
        record['recovery'] = str(displaced)
        # The verified original is live. A failed cleanup leaves the
        # independent private copy intact.
        if exists(staged):
            try:
                remove_tree(staged)
            except OSError:
                pass

    def make_zip(self, paths, target):
        sources = selected_roots(paths)
        target = Path(target)
        for source in sources:
            validate_target(source, target.parent)
        operation = self.begin('zip')
        operation['inputs'] = [str(source) for source in sources]
        staging = make_private_directory(native_path(target.parent), '.OpenCommanderTransfer-')
        try:
            payload = staging / 'payload'
            with payload.open('xb') as output, zipfile.ZipFile(
                    SequentialZipOutput(output), 'w', zipfile.ZIP_DEFLATED) as archive:
                def add(path, name):
                    self.check_cancel()
                    if is_link(path):
                        raise SafetyError(f'ZIP does not follow symbolic links: {path}')
                    if path.is_dir():
                        archive.mkdir(name + '/')
                        for child in sorted(path.iterdir()):
                            add(child, name + '/' + child.name)
                    elif path.is_file():
                        with path.open('rb') as inp, archive.open(name, 'w', force_zip64=True) as out:
                            for block in iter(lambda: inp.read(1024 * 1024), b''):
                                self.check_cancel()
                                out.write(block)
                                self.bytes_done += len(block)
                                self.progress(self.bytes_done, name)
                    else:
                        raise SafetyError(f'Unsupported ZIP input: {path}')
                for source in sources:
                    add(source, source.name)
            self.publish(payload, target)
            self.record(operation, target, target, 'copy')
        finally:
            shutil.rmtree(staging, ignore_errors=True)
            self.finish(operation)

    def queue_ftp_archive(self, archive_path, directory, members, prefix, conflict, check_target,
                          ftp_identity, profiles, *, check_source=lambda: None, source_version=None):
        from .archives import open_archive
        from .transfer_store import guards_for

        check_target()
        self.check_cancel()
        check_source()
        selection = sorted(members) if members else None
        request = dict(source=str(archive_path), members=selection, prefix=prefix, ftp=ftp_identity)
        if source_version is not None:
            request['source_version'] = source_version
        existing = next((job for job in self.transfers.jobs()
                         if job.get('archive') and job['directory'] == str(directory)
                         and job['conflict'] == conflict and job['archive']['request'] == request), None)
        if existing:
            return existing
        with open_archive(archive_path) as archive:
            entries = checked_members(archive)
            if not entries:
                raise SafetyError('Archiv enthält keine Einträge / Archive contains no entries')
            check_target()
            stage = make_private_directory(self.state_dir, '.OpenCommanderArchive-')
            try:
                _unpack_members(archive, entries, native_path(stage), members, prefix, self.check_cancel,
                                lambda count, name: self.progress(count, name))
                self.check_cancel()
                check_source()
                check_target()
                children = sorted(stage.iterdir())
                if not children:
                    raise SafetyError('Archiv enthält keine Einträge / Archive contains no entries')
                info = stage.lstat()
                archive_info = dict(request=request, stage=str(stage), identity=[info.st_dev, info.st_ino])
                return self.transfers.create(children, directory, conflict,
                                             guards_for([stage, directory]), profiles, archive=archive_info)
            except BaseException:
                shutil.rmtree(native_path(stage), ignore_errors=True)
                raise

    def extract_zip(self, archive_path, directory, members=None, *, prefix='',
                    conflict='keep', check_target=lambda: None, check_source=lambda: None):
        """Stage selected members, then publish top-level entries with undo support."""
        from contextlib import ExitStack
        from .archives import open_archive

        check_target()
        self.check_cancel()
        check_source()
        with ExitStack() as opened:
            archive = opened.enter_context(open_archive(archive_path))
            entries = checked_members(archive)
            if not entries:
                raise SafetyError('Archiv enthält keine Einträge / Archive contains no entries')
            self.check_cancel()
            self._extract_archive_members(archive_path, archive, entries, Path(directory), members,
                                          prefix, conflict, check_target, check_source, opened.close)

    def _extract_archive_members(self, archive_path, archive, entries, directory, members,
                                 prefix, conflict, check_target, check_source, close_archive):
        check_target()
        operation = self.begin('extract')
        operation['inputs'] = [str(archive_path)]
        staging = make_private_directory(native_path(directory), '.OpenCommanderTransfer-')
        published = []
        complete = False
        try:
            payload = staging / 'contents'
            payload.mkdir()
            def progress(count, name):
                self.bytes_done += count
                self.progress(self.bytes_done, name)
            _unpack_members(archive, entries, payload, members, prefix, self.check_cancel, progress)
            # The original archive may itself be a replacement destination on Windows.
            close_archive()
            check_source()
            for child in sorted(payload.iterdir()):
                check_target()
                replace = conflict == 'replace'
                target = directory / child.name if replace else unique_path(directory, child.name)
                backup = None
                if replace:
                    # Keep the displaced entry in its own recovery directory for undo.
                    recovery = make_private_directory(native_path(directory), '.OpenCommanderTransfer-')
                    try:
                        backup = self.publish(child, target, True, backup_dir=recovery)
                    finally:
                        if not exists(recovery / 'previous'):
                            recovery.rmdir()
                else:
                    rename_new(child, target)
                published.append((target, backup))
            complete = True
        finally:
            # A renamed/replaced destination no longer addresses our own staging.
            try:
                check_target()
            except (OSError, SafetyError):
                self.finish(operation)
                raise
            if complete:
                # All children were moved out. Never recursively traverse their
                # stale WinFsp staging aliases after publishing the real output.
                for empty in (payload, staging):
                    try:
                        empty.rmdir()
                    except OSError:
                        pass
            else:
                shutil.rmtree(staging, ignore_errors=True)
            if os.name == 'nt' and published:
                from .windows_mounts import settle
                for target, backup in published:
                    try:
                        settle(target)
                    except (OSError, ValueError, KeyError, TypeError):
                        pass  # Keep completed files; a later undo still verifies its proof.
                if complete:
                    for empty in (payload, staging):
                        try:
                            empty.rmdir()
                        except OSError:
                            pass
            try:
                # Staging cleanup can invalidate rclone's moved directory nodes.
                # Capture recovery proofs from the final, refreshed namespace,
                # just as copy_to() cleans staging before transfer() records it.
                for target, backup in published:
                    self.record(operation, target, target, 'copy', backup)
            finally:
                self.finish(operation)


def unpack_archive(archive_path, payload, members=None, prefix='', check=lambda: None,
                   progress=lambda *_: None):
    from .archives import open_archive

    with open_archive(archive_path) as archive:
        _unpack_members(archive, checked_members(archive), payload, members, prefix, check, progress)


def _unpack_members(archive, entries, payload, members, prefix, check, progress):
    from .archives import member_blocks

    selected = None if members is None else {member.rstrip('/') for member in members}
    matched = set()
    if selected is not None:
        def wanted(entry):
            member = PurePosixPath(entry.filename)
            matches = selected.intersection(str(path) for path in (member, *member.parents))
            matched.update(matches)
            return bool(matches)
        entries = [entry for entry in entries if wanted(entry)]
        if prefix and matched != selected:
            raise SafetyError('Archive entry no longer exists: ' + ', '.join(sorted(selected - matched)))
    for entry, blocks in member_blocks(archive, entries):
        check()
        target = payload.joinpath(*PurePosixPath(entry.filename).relative_to(PurePosixPath(prefix)).parts)
        if entry.is_dir():
            target.mkdir(parents=True, exist_ok=True)
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        with target.open('xb') as out:
            total = 0
            for block in blocks:
                check()
                total += len(block)
                if total > entry.file_size:
                    raise SafetyError('Archive size mismatch')
                out.write(block)
                progress(len(block), entry.filename)
            if total != entry.file_size:
                raise SafetyError('Archive size mismatch')


def checked_members(archive):
    entries = archive.infolist()
    if len(entries) > 100_000 or sum(e.file_size for e in entries) > 4 * 1024**3:
        raise SafetyError('Archive limit: 100,000 entries / 4 GiB unpacked')
    names = set()
    for entry in entries:
        name = entry.filename
        # ZipInfo can normalize separators on Windows and truncate NULs before
        # exposing filename. Reject those raw forms before listing or extraction.
        raw_name = getattr(entry, 'orig_filename', name)
        path = PurePosixPath(name)
        if not name or raw_name != name or path.is_absolute() or '..' in path.parts or '\\' in name or '\0' in name:
            raise SafetyError(f'Unsafe ZIP path: {raw_name!r}')
        normalized = str(path)
        if os.name == 'nt':
            from .platform_support import validate_component
            for component in path.parts:
                validate_component(component)
            normalized = normalized.casefold()
        if normalized in ('.', '') or normalized in names:
            raise SafetyError(f'Duplicate or empty ZIP path: {name}')
        names.add(normalized)
        mode = entry.external_attr >> 16
        if stat.S_ISLNK(mode) or (stat.S_IFMT(mode) not in (0, stat.S_IFREG, stat.S_IFDIR)):
            raise SafetyError(f'Unsupported archive entry type: {name}')
        if entry.flag_bits & 1:
            raise SafetyError('Encrypted ZIP archives are not supported')
    return entries
