"""Recoverable local file operations. No shell commands and no following symlinks.

Each copy is prepared on the target volume and published with RENAME_NOREPLACE.
A failed source cleanup must retain the complete destination. History is persistent,
but this is not a filesystem journal or a guarantee against power loss.
"""
from __future__ import annotations

import sys
import ctypes
from contextlib import ExitStack, contextmanager, nullcontext
import copy
import errno
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
from .platform_support import canonical_path, component_units, is_link, native_path, publication_identity
import shutil
import stat
import tempfile
import threading
import time
import uuid
import unicodedata
import zipfile


ARCHIVE_MAX_ENTRIES = 100_000
ARCHIVE_MAX_BYTES = 4 * 1024**3
ARCHIVE_LIMIT = 'Archive limit: 100,000 entries / 4 GiB unpacked'
MAX_COPY_SUFFIX_UNITS = len(f' ({sys.maxsize})')


class SafetyError(Exception):
    pass


class Cancelled(SafetyError):
    pass


class CleanupError(SafetyError):
    """The destination is complete and must not be rolled back."""


class ConflictChanged(SafetyError):
    """The approved destination changed before the replacement was published."""


class RecoveryStorageError(SafetyError):
    """The private operation journal could not be written."""

    key = 'transfer_error_recovery_storage'

    def __init__(self):
        from .i18n import text
        super().__init__(text('en', self.key))


class PreviewSelectionChanged(SafetyError):
    """A preview's confirmed file no longer owns the selected path."""


class UndoConflict(SafetyError):
    def __init__(self, key, path):
        from .i18n import text
        self.key, self.path = key, str(path)
        super().__init__(text('en', key) + '\n' + self.path)


HISTORY_ERRNO_KEYS = {
    errno.ENOENT: 'history_error_missing', errno.ENOTDIR: 'history_error_missing',
    errno.EACCES: 'history_error_permission', errno.EPERM: 'history_error_permission',
    errno.EROFS: 'history_error_read_only', errno.EEXIST: 'history_error_exists',
    errno.ENOSPC: 'history_error_space', errno.EBUSY: 'history_error_busy',
}
if hasattr(errno, 'EDQUOT'):
    HISTORY_ERRNO_KEYS[errno.EDQUOT] = 'history_error_quota'


def history_error_key(error):
    if isinstance(error, Cancelled):
        return 'history_error_cancelled'
    if isinstance(error, RecoveryStorageError):
        return error.key
    if isinstance(error, OSError):
        return HISTORY_ERRNO_KEYS.get(error.errno)
    return None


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
    return os.path.lexists(path)


def exchange_local_files(source: Path, target: Path):
    """Linux RENAME_EXCHANGE preserves both names and never unlinks either file."""
    rename = getattr(ctypes.CDLL(None, use_errno=True), 'renameat2', None)
    if rename is None:
        return False
    rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    if rename(-100, os.fsencode(source), -100, os.fsencode(target), 2) == 0:
        return True
    number = ctypes.get_errno()
    if number in (errno.EINVAL, errno.ENOSYS, errno.EOPNOTSUPP, errno.EXDEV):
        return False
    raise OSError(number, os.strerror(number), str(target))


def rename_new(source: Path, target: Path, *, allow_provider_fallback=True):
    """Linux atomic no-replace rename, including dangling symlink conflicts."""
    if os.name == 'nt':
        # MoveFileEx without REPLACE_EXISTING: Windows os.rename never replaces.
        os.rename(native_path(source), native_path(target))
        return
    libc = ctypes.CDLL(None, use_errno=True)
    rename = libc.renameat2
    rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    if rename(-100, os.fsencode(source), -100, os.fsencode(target), 1):
        number = ctypes.get_errno()
        if allow_provider_fallback and number in (errno.EINVAL, errno.ENOSYS, errno.EOPNOTSUPP):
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
    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(path)
    else:
        path.unlink()


def fingerprint(path: Path, check=None, progress=None, *, ignore_inode=False, ignore_device=False, root_name=None,
                content_only=False, file_digests=None, duplicate_root=None, folder_access=None,
                metadata_progress=None) -> str:
    digest = hashlib.sha256()

    def normalized(name):
        return unicodedata.normalize('NFC', name) if content_only else name

    def field(value):
        data = str(value).encode('utf-8', 'surrogateescape')
        digest.update(str(len(data)).encode() + b':' + data)

    def visit(item, name):
        if check:
            check()
        info = item.lstat()
        is_duplicate_root = duplicate_root is not None and item == path
        if is_duplicate_root and (not stat.S_ISDIR(info.st_mode) or [info.st_dev, info.st_ino] != duplicate_root):
            raise SafetyError(f'Duplicate folder changed: {item}')
        field(normalized(name))
        if content_only:
            values = (stat.S_IFMT(info.st_mode),)
        else:
            values = (info.st_mode,) if is_duplicate_root else (info.st_mode, info.st_mtime_ns)
            if not ignore_inode:
                values = (info.st_ino, *values)
            if not ignore_device:
                values = (info.st_dev, *values)
        for value in values:
            field(value)
        if stat.S_ISLNK(info.st_mode) or (os.name == 'nt' and item.is_junction()):
            field(os.readlink(item))
        elif stat.S_ISDIR(info.st_mode):
            with folder_access(item) if folder_access else nullcontext():
                children = sorted(item.iterdir(), key=lambda p: normalized(p.name))
            field(len(children))
            for child in children:
                visit(child, child.name)
        elif stat.S_ISREG(info.st_mode):
            if file_digests is not None:
                saved = file_digests.get(item.relative_to(path).as_posix())
                if saved is None:
                    raise SafetyError(f'Kopierbeleg fehlt / Copy publication proof missing: {item}')
                digest.update(bytes.fromhex(saved))
            else:
                content = hashlib.sha256()
                with item.open('rb') as stream:
                    for block in iter(lambda: stream.read(1024 * 1024), b''):
                        if check:
                            check()
                        content.update(block)
                        if progress:
                            progress(len(block), item.name)
                digest.update(content.digest())
        else:
            raise SafetyError(f'Unsupported file: {item}')
        current = item.lstat()
        if (info.st_dev, info.st_ino, info.st_mode, info.st_size, info.st_mtime_ns) != (current.st_dev, current.st_ino, current.st_mode, current.st_size, current.st_mtime_ns):
            raise SafetyError(f'File changed while verifying: {item}')
        if metadata_progress:
            metadata_progress(item.name)
    visit(path, path.name if root_name is None else root_name)
    return digest.hexdigest()


def safe_snapshot(path, check=None, progress=None, *, ignore_inode=False, ignore_device=False, folder_access=None,
                  metadata_progress=None):
    try:
        if metadata_progress:
            return fingerprint(path, check, progress, ignore_inode=ignore_inode, ignore_device=ignore_device,
                               folder_access=folder_access, metadata_progress=metadata_progress)
        if folder_access:
            return fingerprint(path, check, progress, ignore_inode=ignore_inode, ignore_device=ignore_device,
                               folder_access=folder_access)
        if ignore_device:
            return fingerprint(path, check, progress, ignore_inode=ignore_inode, ignore_device=True)
        if progress:
            return fingerprint(path, check, progress, ignore_inode=ignore_inode)
        if ignore_inode:
            return fingerprint(path, check, ignore_inode=True)
        return fingerprint(path, check) if check else fingerprint(path)
    except Cancelled:
        raise
    except (OSError, SafetyError):
        return None  # A failed verification never invalidates a completed transfer.


def verify_webdav_recovery_mount(record, state, path):
    from .server_connections import webdav_recovery_scope

    if not state or not record.get('webdav_mount') or webdav_recovery_scope(state, path) != record['webdav_mount']:
        raise UndoConflict('undo_target_changed', path)


def webdav_duplicate_proof(state, path):
    from .server_connections import webdav_recovery_scope

    scope = webdav_recovery_scope(state, path)
    if scope is None:
        return None
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or not info.st_ino:
        return None
    return dict(snapshot_version=4, webdav_mount=scope, duplicate_root=[info.st_dev, info.st_ino])


def webdav_duplicate_snapshot(record, state, path, check=None, progress=None):
    # WebDAV can return a different folder mtime after its cache settles. Bind
    # the copied directory to its mount and root inode, and verify descendants
    # and their metadata as before.
    verify_webdav_recovery_mount(record, state, path)
    try:
        result = fingerprint(path, check, progress, ignore_inode=True, duplicate_root=record['duplicate_root'])
    except Cancelled:
        raise
    except (OSError, SafetyError):
        return None
    verify_webdav_recovery_mount(record, state, path)
    return result


def recorded_snapshot(record, path, check=None, *, state=None):
    """Apply the saved proof format consistently to undo and move cleanup."""
    version = record.get('snapshot_version', 1)
    if version == 4:
        return webdav_duplicate_snapshot(record, state, path, check)
    if version == 3:
        verify_webdav_recovery_mount(record, state, path)
        snapshot = safe_snapshot(path, check, ignore_inode=True, ignore_device=True)
        verify_webdav_recovery_mount(record, state, path)
        return snapshot
    if version == 2:
        from .provider_mounts import managed, provider_mount
        if not managed(path) and provider_mount(path) is None:
            raise SafetyError(f'Verification stopped: provider mount is unavailable.\n{path}')
        return safe_snapshot(path, check, ignore_inode=True)
    if version == 1:
        snapshot = safe_snapshot(path, check)
        identity = record.get('publication_identity') or record.get('directory_identity')
        if identity is not None and path == Path(record['destination']) and publication_identity(path) != identity:
            return None
        return snapshot
    raise SafetyError('Verification stopped: unsupported snapshot format.')


def unique_path(directory: Path, name: str, *, occupied=(), folder=False, component_budget=None, copy_suffix='') -> Path:
    def available(candidate):
        if occupied and unicodedata.normalize('NFC', candidate.name).casefold() in occupied:
            return False
        try:
            native_path(candidate).lstat()
        except FileNotFoundError as error:
            if getattr(error, 'winerror', None) == 206:
                raise
            return True
        return False

    original = directory / name
    if not copy_suffix and available(original):
        return original
    stem, suffix = (name, '') if folder else (Path(name).stem, Path(name).suffix)
    limit, utf16 = component_budget or (None, False)
    for number in range(1 if copy_suffix else 2, sys.maxsize):
        if copy_suffix:
            ending = copy_suffix + (f' {number}' if number > 1 else '') + suffix
        else:
            ending = f' ({number}){suffix}'
        prefix = stem
        if limit is not None and component_units(stem + ending, utf16=utf16) > limit:
            remaining = limit - component_units(ending, utf16=utf16)
            count = 0
            for character in stem:
                units = component_units(character, utf16=utf16)
                if units > remaining:
                    break
                remaining -= units
                count += 1
            if not count:
                raise OSError(errno.ENAMETOOLONG, os.strerror(errno.ENAMETOOLONG), str(original))
            prefix = stem[:count]
        candidate = directory / (prefix + ending)
        if available(candidate):
            return candidate
    raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST), str(original))


def selected_roots(paths):
    # Preserve symlinks as objects; resolve only the parent for containment checks.
    unique = list(dict.fromkeys(Path(os.path.abspath(p)) for p in paths))
    return [p for p in unique if not any(q != p and not q.is_symlink() and q in p.parents for q in unique)]


def validate_target(source, directory):
    if source.is_dir() and not source.is_symlink():
        origin, target = canonical_path(source), canonical_path(directory)
        if origin == target or origin in target.parents:
            raise SafetyError(f'A folder cannot be copied into itself: {source}')


class FileEngine:
    def __init__(self, state_dir: Path):
        self.state_dir = Path(state_dir)
        self.state_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.history_file = self.state_dir / 'history.json'
        self.history = []
        self.empty_helpers = {}
        self.history_lock = threading.RLock()
        self.load_error = None
        self.cancel = threading.Event()
        self.pause = threading.Event()
        self.resuming_copy = None
        self.progress = lambda count, name: None
        self.bytes_done = 0
        self.metrics_report = lambda _: None
        self.transfer_metrics = None
        self.folder_check = None
        self.compatibility_warnings = set()
        from .transfer_store import TransferStore
        self.transfers = TransferStore(self.state_dir)
        if self.history_file.exists():
            try:
                data = json.loads(self.history_file.read_text())
                if data.get('version') != 1 or not isinstance(data['history'], list):
                    raise ValueError('Unsupported history format')
                self.history = data['history']
                self.empty_helpers = data.get('empty_helpers', {})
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
        temp = self.state_dir / f'.history-{uuid.uuid4().hex}'
        try:
            try:
                with temp.open('x', encoding='utf-8') as stream:
                    os.chmod(temp, 0o600)
                    data = {'version': 1, 'history': self.history}
                    if self.empty_helpers:
                        data['empty_helpers'] = self.empty_helpers
                    json.dump(data, stream, ensure_ascii=True, indent=2)
                    stream.flush()
                    os.fsync(stream.fileno())
                os.replace(temp, self.history_file)
            finally:
                temp.unlink(missing_ok=True)
        except OSError as error:
            storage_errors = {errno.EACCES, errno.EPERM, errno.EROFS, errno.ENOSPC, getattr(errno, 'EDQUOT', errno.ENOSPC)}
            if error.errno in storage_errors:
                raise RecoveryStorageError() from error
            raise

    def begin(self, label):
        self.save()  # Verify recovery storage before modifying user files.
        self.bytes_done = 0
        self.compatibility_warnings.clear()
        operation = {'id': uuid.uuid4().hex, 'label': label, 'time': time.time(), 'records': []}
        with self.history_lock:
            self.history.append(operation)
        return operation

    def record(self, operation, source, destination, kind, backup=None, cancellable=False, *,
               cloud_creation=None, cloud_publication=None, expected_snapshot=None, webdav_mount=None,
               verify_backup=False, expected_identity=None, expected_backup=None, trash_container=None, trash_receipt=None, trash_size=None):
        check = self.check_cancel if cancellable else None
        def verification_progress(size, name):
            # Provider metadata can require more reads after the first full pass.
            self.transfer_metrics['verify_provider_snapshot'] = provider
            self.transfer_metrics['verify_bytes_checked'] = self.transfer_metrics.get('verify_bytes_checked', 0) + size
            self.report_transfer('verifying', name)
        progress = verification_progress if cancellable and self.transfer_metrics is not None else None
        def metadata_progress(name):
            self.transfer_metrics['verify_entries_checked'] += 1
            self.report_transfer('verifying_metadata', name)

        download_checks = bool(progress and 'verify_entries_total' in self.transfer_metrics)
        from .provider_mounts import managed, provider_mount
        provider = managed(destination) or provider_mount(destination) is not None
        duplicate = None
        if (sys.platform.startswith('linux') and provider and operation['label'] == kind == 'copy'
                and Path(source) != Path(destination) and Path(source).parent == Path(destination).parent
                and backup is None and expected_snapshot is None and expected_identity is None
                and cloud_creation is None and cloud_publication is None and webdav_mount is None):
            try:
                duplicate = webdav_duplicate_proof(self.state_dir, Path(destination))
            except OSError:
                pass  # Keep the prior strict proof if the directory cannot be identified.
        if os.name == 'nt':
            from .provider_mounts import portable
            settle = None
            if portable(destination):
                from .windows_devices import settle
            elif provider:
                from .windows_mounts import settle
            if settle is not None:
                try:
                    settle(destination)
                except (OSError, ValueError, KeyError, TypeError):
                    # Preserve the completed data but never invent an undo proof.
                    with self.history_lock:
                        record = {'source': str(source), 'destination': str(destination), 'kind': kind,
                                  'backup': str(backup) if backup else None, 'snapshot': None,
                                  'snapshot_version': 2, 'reverted': False}
                        if cloud_publication is not None:
                            record['cloud_publication'] = cloud_publication
                        operation['records'].append(record)
                        self.save()
                    return
        def folder_access(path):
            return self.checking_folder(path, 'destination')

        def capture():
            if download_checks:
                self.transfer_metrics.update(verify_entries_checked=0, verify_bytes_checked=0)
                return safe_snapshot(destination, check, progress, ignore_inode=provider or bool(webdav_mount),
                                     ignore_device=bool(webdav_mount), folder_access=folder_access,
                                     metadata_progress=metadata_progress)
            if duplicate is not None:
                try:
                    return webdav_duplicate_snapshot(duplicate, self.state_dir, destination, check, progress)
                except Cancelled:
                    raise
                except (OSError, SafetyError):
                    return None
            if webdav_mount:
                return safe_snapshot(destination, check, progress, ignore_inode=True, ignore_device=True,
                                     **({'folder_access': folder_access} if progress else {}))
            if provider:
                # Provider mounts expose ephemeral inode numbers. Directory cache
                # refresh can assign a new inode to unchanged remote bytes.
                # Keep content, names, modes, times and mount identity in the hash;
                # fingerprint still rejects identity changes during a read.
                if progress:
                    return safe_snapshot(destination, check, progress, ignore_inode=True, folder_access=folder_access)
                return safe_snapshot(destination, check, ignore_inode=True)
            if progress:
                return safe_snapshot(destination, check, progress, folder_access=folder_access)
            return safe_snapshot(destination, check) if check else safe_snapshot(destination)
        snapshot = capture()
        if ((expected_snapshot is not None and snapshot != expected_snapshot) or
                (expected_identity is not None and publication_identity(destination) != expected_identity)):
            raise SafetyError(f'Kopiertes Ziel geändert / Published copy changed: {destination}')
        if provider:
            # FUSE may refresh attributes on the first read following a rename.
            # Record only a settled fingerprint, keeping undo's strict comparison.
            for _ in range(3):
                time.sleep(0.02)
                current = capture()
                if current is not None and current == snapshot:
                    break
                snapshot = current
            else:
                snapshot = None
        if webdav_mount:
            from .server_connections import webdav_recovery_scope
            if webdav_recovery_scope(self.state_dir, destination) != webdav_mount:
                snapshot = None
        record = {'source': str(source), 'destination': str(destination),
            'kind': kind, 'backup': str(backup) if backup else None,
            'snapshot': snapshot, 'reverted': False}
        if duplicate is not None:
            record.update(duplicate)
        elif webdav_mount:
            record.update(snapshot_version=3, webdav_mount=webdav_mount)
        elif provider:
            record['snapshot_version'] = 2
        if cloud_creation is not None:
            record['cloud_creation'] = cloud_creation
        if cloud_publication is not None:
            record['cloud_publication'] = cloud_publication
        if expected_identity is not None:
            record['publication_identity'] = expected_identity
        if trash_receipt is not None:
            record['system_trash'] = trash_receipt
        if trash_size is not None:
            record['trash_size'] = trash_size
        if trash_container is not None:
            record['trash_container'] = trash_container
        if expected_backup is not None or (verify_backup and backup):
            backup_check = check if expected_backup is not None else None
            backup_snapshot = recorded_snapshot(record, Path(backup), backup_check, state=self.state_dir) if backup else None
            if expected_backup is not None and backup_snapshot != expected_backup:
                raise SafetyError('Konfliktsicherung geändert. / Conflict backup changed.')
            record['backup_snapshot'] = backup_snapshot
        with self.history_lock:
            operation['records'].append(record)
            self.save()

    def finish(self, operation):
        with self.history_lock:
            if self.compatibility_warnings:
                operation['warnings'] = sorted(self.compatibility_warnings)
            error = sys.exc_info()[1]
            if error is not None:
                operation['error'] = str(error)
                if key := history_error_key(error):
                    operation['error_key'] = key
                else:
                    operation.pop('error_key', None)
            if not operation['records'] and not operation.get('archive_failures') and not operation.get('trash_unconfirmed'):
                self.history.remove(operation)
            self.save()

    def prepare_provider_trash(self, operation, names):
        with self.history_lock:
            operation['trash_unconfirmed'] = names
            try:
                self.save()
            except Exception:
                operation.pop('trash_unconfirmed')
                raise

    def record_provider_trash(self, operation, source, provider, *, drive_proof=None):
        with self.history_lock:
            pending = operation.get('trash_unconfirmed', ())
            if len(pending) > 1:
                operation['trash_unconfirmed'] = pending[1:]
            else:
                operation.pop('trash_unconfirmed', None)
            record = {'source': str(source), 'destination': provider,
                      'kind': 'provider_trash', 'backup': None,
                      'snapshot': None, 'reverted': False}
            if drive_proof is not None:
                record['drive_trash'] = drive_proof
            operation['records'].append(record)
            self.save()

    @staticmethod
    def can_undo_provider_trash(operation):
        return (sys.platform == 'linux' and operation.get('provider') == 'drive' and
                not operation.get('trash_unconfirmed') and bool(operation['records']) and
                all(record.get('drive_trash') for record in operation['records']))

    @property
    def can_undo(self):
        operation = self.undo_target()
        return (operation is not None and operation['label'] != 'scp_upload' and
                (operation['label'] != 'provider_trash' or self.can_undo_provider_trash(operation)))

    def check_cancel(self):
        if self.cancel.is_set():
            raise Cancelled('Cancelled')

    @contextmanager
    def checking_folder(self, path, side):
        # The live access belongs to this worker only. It must never enter the
        # saved progress snapshot or appear on a paused or finished card.
        self.folder_check = (side, path, time.monotonic())
        try:
            yield
        finally:
            self.folder_check = None

    def report_transfer(self, phase, name=''):
        if self.transfer_metrics is not None:
            self.transfer_metrics.update(phase=phase, name=name, bytes_done=self.bytes_done)
            self.metrics_report(dict(self.transfer_metrics))

    def plan_transfer(self, sources):
        totals = {}
        early = getattr(self, 'early_copy', None)
        self.transfer_metrics = dict(phase='planning', name='', bytes_done=0, bytes_total=0, files_done=0, files_total=0,
                                     scanned_files=0, scanned_bytes=0, staged_bytes=0)
        previous_size = previous_files = 0

        def inventory(name):
            self.transfer_metrics.update(scanned_files=previous_files + files, scanned_bytes=previous_size + size,
                                         staged_bytes=early.staged_bytes if early else 0)
            self.report_transfer('planning', name)

        self.bytes_done = 0
        self.report_transfer('planning')
        for source in sources:
            size = files = 0
            queue = [source]
            while queue:
                self.check_cancel()
                item = queue.pop()
                info = item.lstat()
                if os.name == 'nt' and item.is_junction():
                    raise SafetyError(f'Junction nicht rekursiv kopieren / Cannot recursively copy junction: {item}')
                if stat.S_ISDIR(info.st_mode):
                    if early is None:
                        queue.extend(item.iterdir())
                    else:
                        # Start writes even for a single large flat directory.
                        with os.scandir(item) as entries:
                            for entry in entries:
                                self.check_cancel()
                                child = item / entry.name
                                if not entry.is_file(follow_symlinks=False):
                                    queue.append(child)
                                    continue
                                child_info = entry.stat(follow_symlinks=False)
                                if not stat.S_ISREG(child_info.st_mode):
                                    queue.append(child)
                                    continue
                                files += 1
                                size += child_info.st_size
                                if child_info.st_dev == early.source_device:
                                    early.offer(child, child_info)
                                inventory(entry.name)
                else:
                    files += 1
                    if stat.S_ISREG(info.st_mode):
                        size += info.st_size
                        if early is not None and info.st_dev == early.source_device:
                            early.offer(item, info)
                inventory(item.name)
            totals[source] = (size, files)
            previous_size += size
            previous_files += files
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
        if (error.errno not in (errno.EOPNOTSUPP, errno.ENOSYS) or
                not (managed(target) or provider_mount(target) is not None)):
            raise error
        self.compatibility_warnings.add(warning)

    def copy_metadata(self, source, target):
        if os.name == 'nt':
            from .provider_mounts import portable
            if portable(target):
                self.compatibility_warnings.add('MTP: Gerätezeitstempel und Dateirechte bleiben geräteabhängig / Device timestamps and permissions are device-specific')
                return
            from .windows_native import set_times
            info = source.stat(follow_symlinks=False)
            for callback in (lambda: set_times(target, info),
                             lambda: os.chmod(target, stat.S_IMODE(info.st_mode), follow_symlinks=False)):
                try:
                    callback()
                except (OSError, NotImplementedError) as error:
                    self.unsupported_provider_feature(error, target,
                        'NAS/Online: Dateiattribute nur teilweise übernommen / Some file attributes unsupported')
            return
        from .filesystem import smb_mount_key
        smb = getattr(self, 'smb_copy_context', None)
        if smb is None:
            smb = bool(smb_mount_key(source)), bool(smb_mount_key(target))
        if any(smb):
            # SMB clients can synthesize ACL/mode and DOS attributes. Only copy
            # times, leaving target permissions and the server archive bit alone.
            info = source.lstat()
            try:
                os.utime(target, ns=(info.st_atime_ns, info.st_mtime_ns), follow_symlinks=False)
            except (OSError, NotImplementedError) as error:
                if isinstance(error, OSError) and error.errno not in (errno.EPERM, errno.EACCES, errno.EOPNOTSUPP, errno.ENOSYS):
                    raise
                self.compatibility_warnings.add('SMB: Zeitstempel vom Server nicht übernommen / Server did not accept timestamps')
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

    def copy_file(self, source, target):
        if self.resuming_copy is not None:
            from .resumable_copy import copy_file
            return copy_file(self, source, target)
        self.check_cancel()
        info = source.lstat()
        self.report_transfer('copying', source.name)
        if stat.S_ISLNK(info.st_mode):
            os.symlink(os.readlink(source), target,
                       target_is_directory=bool(getattr(info, 'st_file_attributes', 0) & 16))
        elif stat.S_ISDIR(info.st_mode):
            target.mkdir()
            for item in sorted(source.iterdir()):
                self.copy_file(item, target / item.name)
            self.copy_metadata(source, target)
        elif stat.S_ISREG(info.st_mode):
            with source.open('rb') as inp, target.open('xb') as out:
                for block in iter(lambda: inp.read(1024 * 1024), b''):
                    self.check_cancel()
                    out.write(block)
                    self.bytes_done += len(block)
                    self.progress(self.bytes_done, source.name)
                    self.report_transfer('copying', source.name)
                self.report_transfer('uploading', source.name)
                out.flush()
                try:
                    os.fsync(out.fileno())
                except OSError as error:
                    self.unsupported_provider_feature(error, target,
                        'NAS/Online: fsync nicht unterstützt; Server-Dauerhaftigkeit nicht bestätigt / Server durability not confirmed')
            self.copy_metadata(source, target)
        else:
            raise SafetyError(f'Unsupported file: {source}')
        if not stat.S_ISDIR(info.st_mode) and self.transfer_metrics is not None:
            self.transfer_metrics['files_done'] += 1
            self.report_transfer('copying', source.name)

    def publish(self, payload: Path, target: Path, replace=False, *, expected=None, confirm_replace=None, remember_replace=None):
        backup = None
        approved = None
        ignore_inode = False
        changed = 'Konfliktdatei seit der Auswahl geändert. / Conflict destination changed after the choice.'
        if expected is not None:
            from .filesystem import remote_location
            from .transfer_store import drop_identity

            try:
                if not replace or drop_identity(target, directory=False) != expected:
                    raise ConflictChanged(changed)
                ignore_inode = remote_location(target)
                approved = fingerprint(target, self.check_cancel, ignore_inode=ignore_inode, root_name='previous')
                if confirm_replace is not None:
                    confirm_replace()
                    self.check_cancel()
                if remember_replace is not None:
                    remember_replace(approved)
                    self.check_cancel()
                if drop_identity(target, directory=False) != expected:
                    raise ConflictChanged(changed)
            except FileNotFoundError as error:
                raise ConflictChanged(changed) from error
        if exists(target):
            if not replace:
                raise FileExistsError(str(target))
            backup = payload.parent / 'previous'
            rename_new(target, backup)
        try:
            if approved is not None and (backup is None or fingerprint(
                    backup, self.check_cancel, ignore_inode=ignore_inode) != approved):
                raise ConflictChanged(changed)
            rename_new(payload, target)
        except Exception as error:
            if backup:
                try:
                    rename_new(backup, target)
                except OSError as recovery_error:
                    raise SafetyError(f'{error}\nRecovery retained: {backup}\n{recovery_error}') from error
            raise
        return backup

    def copy_to(self, source: Path, target: Path, replace=False, *, verify_payload=None):
        staging = Path(tempfile.mkdtemp(prefix='.OpenCommanderTransfer-', dir=native_path(target.parent)))
        try:
            payload = staging / 'payload'
            self.copy_file(source, payload)
            self.check_cancel()
            if verify_payload is not None:
                verify_payload(payload)
            return self.publish(payload, target, replace)
        finally:
            # Never discard a displaced original, even after a failed rollback.
            if not exists(staging / 'previous'):
                shutil.rmtree(staging, ignore_errors=True)

    def move_to(self, source, target, replace=False, *, verify_payload=None):
        if exists(target):
            if not replace:
                raise FileExistsError(str(target))
            # A replacement copy must finish before touching either original.
            backup = self.copy_to(source, target, True)
        else:
            try:
                rename_new(source, target)
                return None
            except OSError as error:
                if error.errno != errno.EXDEV:
                    raise
            if verify_payload is None:
                backup = self.copy_to(source, target)
            else:
                backup = self.copy_to(source, target, verify_payload=verify_payload)
        try:
            remove_tree(source)
        except OSError as error:
            raise CleanupError(f'Source cleanup failed. Complete copy retained: {target}'
                + (f'\nPrevious version: {backup}' if backup else '')) from error
        return backup

    def protect_state(self, paths):
        for path in paths:
            path = Path(path)
            if not path.is_symlink():
                resolved = canonical_path(path)
                state = canonical_path(self.state_dir)
                if resolved == state or resolved in state.parents or state in resolved.parents:
                    raise SafetyError(f'The active recovery profile cannot be modified: {path}')

    def transfer(self, paths, directory, move=False, conflict='keep', job_id=None):
        if job_id is not None:
            from .resumable_copy import transfer
            return transfer(self, job_id)
        directory = Path(directory)
        if not directory.is_dir():
            raise NotADirectoryError(str(directory))
        sources = selected_roots(paths)
        if move:
            self.protect_state(sources)
        # Only forbid writing within the profile, not to its ancestors.
        if canonical_path(directory) == canonical_path(self.state_dir) or canonical_path(self.state_dir) in canonical_path(directory).parents:
            raise SafetyError('The recovery profile cannot be a destination')
        for source in sources:
            validate_target(source, directory)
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
                if source == preferred and move:
                    size, files = totals[source]
                    self.bytes_done += size
                    self.transfer_metrics['files_done'] += files
                    continue
                if source == preferred or conflict == 'keep':
                    target = unique_path(directory, source.name,
                                         folder=stat.S_ISDIR(native_path(source).lstat().st_mode))
                else:
                    target = preferred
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
        from .platform_support import local_name_budget, validate_component
        source = Path(source)
        validate_component(name, budget=local_name_budget(source.parent))
        self.protect_state([source])
        if not name or name in ('.', '..') or '/' in name or '\0' in name:
            raise SafetyError('Invalid name')
        target = source.parent / name
        from . import rename_history

        operation = self.begin('rename')
        try:
            if rename_history.same_name_family(source, target) and exists(target) and rename_history.case_alias(source, target):
                stage, record = rename_history.prepare(self, operation, source, target, rename_history.identity(source))
                try:
                    rename_history.move_entry(source, target, stage, rename_new, self.check_cancel)
                    rename_history.commit(self, record, target)
                except (OSError, SafetyError):
                    try:
                        rename_history.restore(self, operation, record, rename_new)
                    except (OSError, SafetyError):
                        # Keep the verified intent if the original name cannot be restored.
                        pass
                    raise
            else:
                rename_new(source, target)
                self.record(operation, source, target, 'move')
        finally:
            self.finish(operation)

    def mkdir(self, directory, name):
        from .platform_support import local_name_budget, validate_component
        validate_component(name, budget=local_name_budget(Path(directory)))
        if not name or name in ('.', '..') or '/' in name or '\0' in name:
            raise SafetyError('Invalid name')
        target = Path(directory) / name
        operation = self.begin('mkdir')
        try:
            target.mkdir()
            self.record(operation, target, target, 'copy')
        finally:
            self.finish(operation)

    def new_file(self, directory, name):
        from .platform_support import local_name_budget, validate_component
        validate_component(name, budget=local_name_budget(Path(directory)))
        if not name or name in ('.', '..') or '/' in name or '\0' in name:
            raise SafetyError('Invalid name')
        target = Path(directory) / name
        operation = self.begin('new_file')
        try:
            # Exclusive creation never truncates an existing file or link.
            with target.open('xb'):
                pass
            self.record(operation, target, target, 'copy')
        finally:
            self.finish(operation)

    def trash(self, paths, *, expected=None, desktop=False, approved=None):
        from .path_probe import preview_file_stamp
        from .server_connections import webdav_recovery_scope

        paths = selected_roots(paths)
        self.protect_state(paths)
        operation = self.begin('trash')
        try:
            for source in selected_roots(paths):
                self.check_cancel()
                if source == Path(source.anchor):
                    raise SafetyError('The filesystem root cannot be removed')
                size = None
                if desktop and sys.platform == 'linux':
                    from .linux_trash import inspect_selection, put
                    from .filesystem import remote_location
                    from .provider_mounts import managed
                    size, current = inspect_selection([source], self.check_cancel)
                    if approved is not None and approved.get(source) != current[source]:
                        raise UndoConflict('undo_target_changed', source)
                    if expected is not None and (expected.get(source) is None or
                                                 preview_file_stamp(source) != expected[source]):
                        raise PreviewSelectionChanged(str(source))
                    if not remote_location(source.parent) and not managed(source.parent):
                        target, receipt = put(source)
                        self.record(operation, source, target, 'move', trash_receipt=receipt, trash_size=size)
                        continue
                scope = webdav_recovery_scope(self.state_dir, source) if os.name != 'nt' else None
                if scope and webdav_recovery_scope(self.state_dir, source.parent) != scope:
                    raise UndoConflict('undo_target_changed', source)
                root = Path(tempfile.mkdtemp(prefix='.OpenCommanderTrash-', dir=native_path(source.parent)))
                target = root / source.name
                container = None
                try:
                    if sys.platform == 'linux' and not scope:
                        from .filesystem import remote_location
                        from .provider_mounts import managed
                        if not managed(root) and not remote_location(root):
                            container = publication_identity(root)
                    if expected is not None:
                        stamp = expected.get(source)
                        if stamp is None or preview_file_stamp(native_path(source)) != stamp:
                            raise PreviewSelectionChanged(str(source))
                    if scope and webdav_recovery_scope(self.state_dir, target) != scope:
                        raise UndoConflict('undo_target_changed', target)
                    rename_new(source, target)
                except (OSError, SafetyError):
                    # WebDAV collection deletion can race a write from another client.
                    if not scope:
                        try:
                            root.rmdir()
                        except OSError:
                            pass
                    raise
                self.record(operation, source, target, 'move', webdav_mount=scope, trash_container=container, trash_size=size)
        finally:
            self.finish(operation)
        return operation

    def undo_target(self, operation_id=None):
        with self.history_lock:
            return next((row for row in reversed(self.history)
                         if (row['records'] or row.get('trash_unconfirmed'))
                         and (operation_id is None or row['id'] == operation_id)), None)

    def undo(self, operation_id=None, *, webdav_main=None, only=None):
        operation = self.undo_target(operation_id)
        if operation is None:
            return
        if operation['label'] == 'provider_trash' and not self.can_undo_provider_trash(operation):
            raise SafetyError('Wiederherstellung im Anbieter-Papierkorb. / Restore from the provider trash.')
        if operation['label'] == 'scp_upload':
            raise SafetyError('SCP-Upload kann nicht rückgängig gemacht werden. / An SCP upload cannot be undone.')
        if not self.transfers.error and any(job.get('operation') == operation['id'] for job in self.transfers.jobs()):
            raise SafetyError('Kopierauftrag zuerst fortsetzen oder abbrechen / Resume or cancel the copy job before undo')
        try:
            if only is not None and (operation['label'] != 'trash' or not any(only is r for r in operation['records'])):
                raise SafetyError('Papierkorb geändert / Trash changed')
            self._undo_operation(operation, webdav_main=webdav_main, only=only)
        except (OSError, SafetyError) as error:
            with self.history_lock:
                if operation in self.history:
                    detail = {'message': str(error)}
                    if isinstance(error, UndoConflict):
                        detail.update(key=error.key, path=error.path)
                    elif isinstance(error, Cancelled):
                        detail['key'] = 'undo_interrupted'
                    elif key := history_error_key(error):
                        detail['key'] = key
                    operation['undo_error'] = detail
                    try:
                        self._save()
                    except (OSError, SafetyError) as persistence_error:
                        error.add_note(str(persistence_error))
            raise

    def _earlier_local_move(self, operation, source):
        with self.history_lock:
            earlier = self.history[:self.history.index(operation)]
            for entry in reversed(earlier):
                for record in reversed(entry['records']):
                    if record['destination'] != str(source) and record['source'] != str(source):
                        continue
                    if (entry['label'] == record['kind'] == 'move' and record['destination'] == str(source)
                            and record.get('snapshot_version', 1) == 1 and record['snapshot']
                            and not record['reverted'] and not record.get('source_backup')):
                        return entry['id'], record
                    return None
        return None

    def verify_move_predecessor(self, operation, source, target):
        """Tie an onward move to the original file while it still exists."""
        if not sys.platform.startswith('linux') or not stat.S_ISREG(source.lstat().st_mode):
            return None
        predecessor = self._earlier_local_move(operation, source)
        if predecessor is None:
            return None
        from .filesystem import remote_location
        if remote_location(source) or remote_location(target):
            return None
        identifier, earlier = predecessor
        if recorded_snapshot(earlier, source, self.check_cancel) == earlier['snapshot']:
            return [identifier, earlier['snapshot']]
        return None

    def _restore_local_move(self, operation, record, target, source):
        proof = record.get('move_predecessor')
        predecessor = self._earlier_local_move(operation, source) if proof else None
        if (predecessor is None or [predecessor[0], predecessor[1]['snapshot']] != proof
                or not stat.S_ISREG(target.lstat().st_mode)):
            self.move_to(target, source)
            return
        from .filesystem import remote_location
        if remote_location(source) or remote_location(target):
            self.move_to(target, source)
            return
        _, earlier = predecessor
        content = fingerprint(target, self.check_cancel, root_name=source.name, content_only=True)
        with ExitStack() as opened:
            staged = {}

            def verify_payload(payload):
                stream = opened.enter_context(payload.open('rb'))
                identity = publication_identity(payload)
                snapshot = fingerprint(payload, self.check_cancel, root_name=source.name)
                if (fingerprint(payload, self.check_cancel, root_name=source.name, content_only=True) != content
                        or recorded_snapshot(record, target, self.check_cancel) != record['snapshot']
                        or not os.path.samestat(os.fstat(stream.fileno()), payload.lstat())):
                    raise UndoConflict('undo_target_changed', target)
                staged.update(stream=stream, snapshot=snapshot, identity=identity)

            self.move_to(target, source, verify_payload=verify_payload)
            if not staged:
                return  # A same-volume rename preserved the existing proof.
            restored = safe_snapshot(source)
            if (restored != staged['snapshot'] or not os.path.samestat(os.fstat(staged['stream'].fileno()), source.lstat())
                    or staged['identity'] != publication_identity(source)):
                return  # Keep the older proof if this is no longer the file we restored.
            with self.history_lock:
                if self._earlier_local_move(operation, source) != predecessor or earlier['snapshot'] != proof[1]:
                    return
                earlier['snapshot'] = restored
                earlier.pop('undo_error', None)
                if staged['identity'] is not None:
                    earlier['publication_identity'] = staged['identity']
                else:
                    earlier.pop('publication_identity', None)
                record['reverted'] = True
                self._save()

    def _undo_local_copy_replacement(self, record, target):
        """Resume either filesystem rename using the proof saved before it."""
        backup = Path(record['backup'])
        self.protect_state([backup, target])
        pending = record.get('local_replace_undo')
        if pending is None:
            if recorded_snapshot(record, target, self.check_cancel) != record['snapshot']:
                raise UndoConflict('undo_target_changed', target)
            if recorded_snapshot(record, backup, self.check_cancel) != record['backup_snapshot']:
                raise UndoConflict('undo_backup_changed', target)
            directory = Path(tempfile.mkdtemp(prefix='.OpenCommanderUndo-', dir=target.parent))
            recovery = directory / target.name
            record['local_replace_undo'] = str(recovery)
            try:
                self.save()
            except Exception:
                record.pop('local_replace_undo')
                directory.rmdir()
                raise
        else:
            recovery = Path(pending)
            if (recovery.parent.parent != target.parent or recovery.name != target.name or
                    not recovery.parent.name.startswith('.OpenCommanderUndo-') or
                    not stat.S_ISDIR(recovery.parent.lstat().st_mode)):
                raise UndoConflict('undo_target_changed', target)

        if not exists(recovery):
            if recorded_snapshot(record, target, self.check_cancel) != record['snapshot']:
                raise UndoConflict('undo_target_changed', target)
            if recorded_snapshot(record, backup, self.check_cancel) != record['backup_snapshot']:
                raise UndoConflict('undo_backup_changed', target)
            self.check_cancel()
            rename_new(target, recovery)
        elif recorded_snapshot(record, recovery, self.check_cancel) != record['snapshot']:
            raise UndoConflict('undo_target_changed', recovery)

        if exists(backup):
            if exists(target):
                raise UndoConflict('undo_target_changed', target)
            if recorded_snapshot(record, backup, self.check_cancel) != record['backup_snapshot']:
                raise UndoConflict('undo_backup_changed', target)
            self.check_cancel()
            rename_new(backup, target)
        else:
            # The previous version may already have reached the visible name.
            try:
                proof = fingerprint(target, self.check_cancel, root_name=backup.name)
            except FileNotFoundError:
                proof = None
            if proof != record['backup_snapshot']:
                raise UndoConflict('undo_target_changed', target)
        if (backup.name == 'previous' and backup.parent.parent == target.parent and
                backup.parent.name.startswith('.OpenCommanderTransfer-')):
            try:
                backup.parent.rmdir()
            except OSError:
                pass

    def _undo_local_move_replacement(self, record, source, target):
        """Restore same-volume moves with an atomic rename back to the source."""
        backup = Path(record['backup'])
        self.protect_state([source, target, backup])
        if not record.get('local_move_undo'):
            if exists(source):
                raise UndoConflict('undo_source_occupied', source)
            if recorded_snapshot(record, target, self.check_cancel) != record['snapshot']:
                raise UndoConflict('undo_target_changed', target)
            if recorded_snapshot(record, backup, self.check_cancel) != record['backup_snapshot']:
                raise UndoConflict('undo_backup_changed', target)
            record['local_move_undo'] = True
            try:
                self.save()
            except Exception:
                record.pop('local_move_undo')
                raise

        if exists(source):
            if fingerprint(source, self.check_cancel, root_name=target.name) != record['snapshot']:
                raise UndoConflict('undo_source_occupied', source)
        else:
            if recorded_snapshot(record, target, self.check_cancel) != record['snapshot']:
                raise UndoConflict('undo_target_changed', target)
            if recorded_snapshot(record, backup, self.check_cancel) != record['backup_snapshot']:
                raise UndoConflict('undo_backup_changed', target)
            self.check_cancel()
            rename_new(target, source)

        if exists(backup):
            if exists(target):
                raise UndoConflict('undo_target_changed', target)
            if recorded_snapshot(record, backup, self.check_cancel) != record['backup_snapshot']:
                raise UndoConflict('undo_backup_changed', target)
            self.check_cancel()
            rename_new(backup, target)
        else:
            try:
                proof = fingerprint(target, self.check_cancel, root_name=backup.name)
            except FileNotFoundError:
                proof = None
            if proof != record['backup_snapshot']:
                raise UndoConflict('undo_target_changed', target)
        if (backup.name == 'previous' and backup.parent.parent == target.parent and
                backup.parent.name.startswith('.OpenCommanderTransfer-')):
            try:
                backup.parent.rmdir()
            except OSError:
                pass

    def _undo_operation(self, operation, *, webdav_main=None, only=None):
        from .cloud_targets import UNVERIFIED
        # Matching bytes in a write-back cache cannot identify the server version.
        if UNVERIFIED in operation.get('warnings', []):
            raise SafetyError('Rückgängig nicht möglich. Die Serverversion kann nicht geprüft werden. / '
                              'Cannot undo. The server version cannot be verified.')
        for record in list(reversed(operation['records'])):
            if only is not None and record is not only:
                continue
            self.check_cancel()
            if operation['label'] == 'provider_trash':
                from .google_relocation import restore_native_trash
                restore_native_trash(self, operation, record)
                continue
            if record.get('cross_cloud'):
                from .cross_cloud_move import restore
                restore(self, record)
                operation['records'].remove(record)
                self.save()
                continue
            if record.get('drive_relocation'):
                from .google_relocation import restore
                restore(self, operation, record)
                continue
            if record.get('onedrive_rename'):
                from .onedrive_batch_rename import restore
                restore(self, operation, record)
                continue
            if record.get('dropbox_rename'):
                from .dropbox_batch_rename import restore
                restore(self, operation, record)
                continue
            if record.get('pcloud_rename'):
                from .pcloud_batch_rename import restore
                restore(self, operation, record)
                continue
            if record.get('webdav_rename'):
                from .webdav_rename import restore
                restore(webdav_main, self, operation, record)
                continue
            if record.get('icloud_rename'):
                from .icloud_batch_rename import restore
                restore(self, operation, record)
                continue
            if record.get('rename_intent'):
                from .rename_history import restore
                restore(self, operation, record, rename_new, self.check_cancel)
                continue
            source, target = Path(record['source']), Path(record['destination'])
            direct_webdav = record.get('snapshot_version') == 3 and record['kind'] == 'move'
            if direct_webdav and webdav_main is not None and not record.get('backup'):
                from .webdav_recovery import restore

                if not record['reverted']:
                    restore(webdav_main, self, record, source, target)
                    record['reverted'] = True
                    self.save()
                operation['records'].remove(record)
                self.save()
                continue
            if (sys.platform.startswith('linux') and operation['label'] == record['kind'] in ('copy', 'move')
                    and record.get('snapshot_version', 1) == 1 and not record.get('reverted')
                    and record.get('backup') and record.get('backup_snapshot') and record.get('snapshot')
                    and not record.get('cloud_publication')):
                from .filesystem import remote_location

                backup = Path(record['backup'])
                local = not remote_location(target.parent) and not remote_location(backup.parent)
                move = record['kind'] == 'move'
                if move:
                    local = (local and not record.get('move_predecessor') and not remote_location(source.parent)
                             and source.parent.is_dir() and
                             source.parent.stat().st_dev == target.parent.stat().st_dev)
                if not local:
                    if 'local_replace_undo' in record or record.get('local_move_undo'):
                        raise UndoConflict('undo_target_changed', target)
                else:
                    if move:
                        self._undo_local_move_replacement(record, source, target)
                    else:
                        self._undo_local_copy_replacement(record, target)
                    index = operation['records'].index(record)
                    operation['records'].pop(index)
                    try:
                        self.save()
                    except Exception:
                        operation['records'].insert(index, record)
                        raise
                    continue
            if 'native_destination' in record:
                from .google_relocation import verify_destination_scope
                verify_destination_scope(record['native_destination'])
            if record['backup'] and ('backup_snapshot' in record or 'native_backup_snapshot' in record):
                expected_backup = record.get('backup_snapshot', record.get('native_backup_snapshot'))
                if expected_backup is None or recorded_snapshot(record, Path(record['backup']), self.check_cancel) != expected_backup:
                    raise UndoConflict('undo_backup_changed', target)
            if not record['reverted']:
                if (sys.platform.startswith('linux') and operation['label'] in ('mkdir', 'new_file')
                        and not record.get('cloud_creation')):
                    from .linux_webdav_creation import require_verifiable_undo
                    require_verifiable_undo(self.state_dir, target)
                snapshot = recorded_snapshot(record, target, self.check_cancel, state=self.state_dir)
                expected_snapshot = record['snapshot']
                publication = record.get('cloud_publication')
                has_local_proof = expected_snapshot is not None and snapshot == expected_snapshot
                drive_folder_move = (operation['label'] == 'move' and record.get('native_folder_verified')
                                     and record.get('drive_source'))
                if (not has_local_proof and snapshot is not None and expected_snapshot is not None
                        and record['kind'] == 'copy' and (operation['label'] == 'copy' or drive_folder_move)
                        and not record['backup']
                        and record.get('snapshot_version') == 2 and publication
                        and publication['scope']['kind'] == 'onedrive'
                        and not publication['scope'].get('external_config')
                        and (publication.get('stamps') or {}).get('.', ('', '', False))[2]):
                    # Check the provider before retrying a stale FUSE directory
                    # read. Undo still requires the original local fingerprint.
                    from .cloud_readback import verify_undo_target
                    verify_undo_target(self, target, publication)
                    snapshot = recorded_snapshot(record, target, self.check_cancel, state=self.state_dir)
                    has_local_proof = snapshot == expected_snapshot
                creation = record.get('cloud_creation')
                if (not has_local_proof and snapshot is not None and expected_snapshot is not None
                        and sys.platform.startswith('linux') and operation['label'] == 'mkdir'
                        and record['kind'] == 'copy' and not record['backup']
                        and record.get('snapshot_version') == 2 and creation
                        and creation['scope']['kind'] in ('onedrive', 'iclouddrive')):
                    from .cloud_readback import verify_managed_empty_folder_creation
                    verify_managed_empty_folder_creation(self, target, creation)
                    has_local_proof = True
                    creation = None
                if publication and publication.get('sha256') and not has_local_proof:
                    from .cloud_readback import verify_managed_pcloud_undo_file
                    verify_managed_pcloud_undo_file(self, target, publication)
                elif (not has_local_proof and snapshot is not None and expected_snapshot is not None
                        and operation['label'] == record['kind'] == 'copy' and not record['backup']
                        and record.get('snapshot_version') == 2 and publication
                        and publication['scope']['kind'] == 'drive'
                        and (publication.get('stamps') or {}).get('.', ('', '', False))[2]):
                    from .cloud_readback import verify_managed_drive_folder
                    verify_managed_drive_folder(self, target, publication)
                else:
                    # A failed mount read can hide a provider outage.
                    if publication and expected_snapshot is not None and snapshot in (None, expected_snapshot):
                        from .cloud_readback import verify_undo_target
                        verify_undo_target(self, target, publication)
                    if not has_local_proof:
                        raise UndoConflict('undo_target_changed', target)
                if creation:
                    from .cloud_readback import confirm_metadata
                    from .cloud_targets import verify_empty_creation
                    confirm_metadata(self, creation['scope'], target, creation['stamps'])
                    verify_empty_creation(target, folder=creation['stamps']['.'][2])
                if record.get('drive_source') and not record.get('drive_source_restored'):
                    from .google_relocation import restore_proof, verify_destination_scope
                    restore_proof(self, record['drive_source'], frozen=target)
                    record['drive_source_restored'] = True
                    self.save()
                    verify_destination_scope(record.get('native_destination'))
                    if recorded_snapshot(record, target, self.check_cancel) != snapshot:
                        raise UndoConflict('undo_target_changed', target)
                    if publication:
                        verify_undo_target(self, target, publication)
                if record.get('onedrive_return'):
                    from .onedrive_move_undo import restore

                    restore(self, record, source, target)
                elif record['kind'] == 'move':
                    if exists(source):
                        raise UndoConflict('undo_source_occupied', source)
                    if record.get('system_trash') and sys.platform == 'linux':
                        from .linux_trash import verify_receipt
                        metadata = verify_receipt(record, verified_restore=has_local_proof and operation['label'] == 'trash')
                        source.parent.mkdir(parents=True, exist_ok=True)
                        rename_new(target, source, allow_provider_fallback=False)
                        metadata.unlink()
                    elif record.get('webdav_mount'):
                        verify_webdav_recovery_mount(record, self.state_dir, source)
                        verify_webdav_recovery_mount(record, self.state_dir, target)
                        rename_new(target, source, allow_provider_fallback=False)
                    else:
                        source.parent.mkdir(parents=True, exist_ok=True)
                        try:
                            self._restore_local_move(operation, record, target, source)
                        except CleanupError:
                            record['reverted'] = True
                            self.save()
                            raise
                        if (operation['label'] == 'trash' and record.get('trash_container')
                                and target.parent.parent == source.parent
                                and target.parent.name.startswith('.OpenCommanderTrash-')):
                            try:
                                if publication_identity(target.parent) == record['trash_container']:
                                    target.parent.rmdir()
                            except OSError:
                                # A manual cleanup may retry rmdir after the folder becomes empty.
                                self.empty_helpers[str(target.parent)] = record['trash_container']
                else:
                    if record.get('snapshot_version') == 4:
                        verify_webdav_recovery_mount(record, self.state_dir, target)
                    recovery = Path(tempfile.mkdtemp(prefix='.OpenCommanderUndo-', dir=native_path(target.parent))) / target.name
                    if record.get('snapshot_version') == 4:
                        verify_webdav_recovery_mount(record, self.state_dir, target)
                    rename_new(target, recovery)
                    record['recovery'] = str(recovery)
                    if os.name == 'nt':
                        from .windows_mounts import settle
                        try:
                            settle(target)
                        except (OSError, ValueError, KeyError, TypeError):
                            pass  # Undo retains its recovery data even if refresh is unavailable.
                record['reverted'] = True
                self.save()
            if record['backup']:
                if ('backup_snapshot' in record or 'native_backup_snapshot' in record) and recorded_snapshot(
                        record, Path(record['backup']), self.check_cancel) != expected_backup:
                    raise UndoConflict('undo_backup_changed', target)
                backup = Path(record['backup'])
                rename_new(backup, target)
                if (backup.name == 'previous' and backup.parent.parent == target.parent and
                        backup.parent.name.startswith('.OpenCommanderTransfer-')):
                    try:
                        backup.parent.rmdir()
                    except OSError:
                        pass  # An unrelated entry may now occupy the staging folder.
            operation['records'].remove(record)
            self.save()  # A retry never repeats an already completed record.
        if not operation['records']:
            self.history.remove(operation)
        self.save()

    def make_zip(self, paths, target, *, binding=None, conflict='fail', destination_stamp=None, original_sources=None):
        from .archives import plan_zip
        from .transfer_store import drop_identity, verify_drop

        sources = selected_roots(paths)
        inputs = sources if original_sources is None else original_sources
        target = Path(os.path.abspath(target))
        if not sources or conflict != 'keep' and any(canonical_path(source) == canonical_path(target) for source in inputs):
            raise SafetyError('ZIP-Ziel muss sich von den ausgewählten Dateien unterscheiden. / The ZIP must use a different path from the selected files.')
        self.protect_state([target])
        binding = binding or dict(directory=drop_identity(target.parent, directory=True), sources={}, selection=True)
        verify_drop(binding, target.parent, sources)
        plan, total = plan_zip(sources, self.check_cancel)
        verify_drop(binding, target.parent)
        operation = self.begin('zip')
        operation['inputs'] = [str(source) for source in inputs]
        staging = None
        try:
            staging = Path(tempfile.mkdtemp(prefix='.OpenCommanderTransfer-', dir=native_path(target.parent)))
            payload = staging / 'payload'
            self.write_zip_payload(payload, plan, total)
            self.check_cancel()
            verify_drop(binding, target.parent)
            published = unique_path(target.parent, target.name) if conflict == 'keep' else target
            if conflict == 'replace' and (destination_stamp is None or destination_stamp[2] != stat.S_IFREG):
                raise ConflictChanged('ZIP-Zieldatei vor dem Ersetzen erneut auswählen. / Select the ZIP destination again before replacing it.')
            self.report_transfer('publishing', published.name)
            backup = self.publish(payload, published, conflict == 'replace', expected=destination_stamp)
            self.record(operation, published, published, 'copy', backup)
            self.report_transfer('complete', published.name)
            return published
        finally:
            if staging is not None and not exists(staging / 'previous'):
                shutil.rmtree(staging, ignore_errors=True)
            self.transfer_metrics = None
            self.finish(operation)

    def write_zip_payload(self, payload, plan, total, *, sync=False):
        from .archives import write_zip

        self.bytes_done = 0
        self.transfer_metrics = dict(phase='compressing', name='', bytes_done=0, bytes_total=total,
                                     files_done=0, files_total=len(plan))
        self.report_transfer('compressing')

        def count(size, name):
            self.bytes_done += size
            self.progress(self.bytes_done, name)
            self.report_transfer('compressing', name)

        with payload.open('xb') as output:
            with zipfile.ZipFile(SequentialZipOutput(output), 'w', zipfile.ZIP_DEFLATED) as archive:
                for entry in plan:
                    write_zip(archive, entry, self.check_cancel, count)
                    self.transfer_metrics['files_done'] += 1
                    self.report_transfer('compressing', entry[1])
            if sync:
                output.flush()
                os.fsync(output.fileno())

    def extract_zip(self, archive_path, directory, members=None, *, flatten=False, expected=None, drop=None,
                    operation=None, original=None):
        """Extract into private staging, then publish top-level entries without replacement."""
        archive_path = Path(archive_path)
        directory = Path(directory)
        from .archives import extract_payload
        from .transfer_store import verify_drop
        if drop is not None:
            verify_drop(drop, directory)
        state = canonical_path(self.state_dir)
        destination = canonical_path(directory)
        if destination == state or state in destination.parents:
            raise SafetyError('The recovery profile cannot be a destination')
        own_operation = operation is None
        if own_operation:
            operation = self.begin('extract')
            operation['inputs'] = [str(archive_path)]
        staging = None
        published = []
        complete = False
        try:
            staging = Path(tempfile.mkdtemp(prefix='.OpenCommanderTransfer-', dir=native_path(directory)))
            payload = staging / 'contents'
            payload.mkdir()
            self.bytes_done = 0
            self.transfer_metrics = dict(phase='extracting_archive', name='', bytes_done=0, bytes_total=0,
                                         files_done=0, files_total=0)
            self.report_transfer('extracting_archive', archive_path.name)

            def report(size, name):
                self.bytes_done += size
                self.progress(self.bytes_done, name)
                self.report_transfer('extracting_archive', name)

            extract_payload(archive_path, payload, members, check=self.check_cancel, report=report,
                            flatten=flatten, expected=expected)
            for child in sorted(payload.iterdir()):
                self.check_cancel()
                if drop is not None:
                    verify_drop(drop, directory)
                target = unique_path(directory, child.name)
                rename_new(child, target)
                published.append(target)
            complete = True
        finally:
            if complete:
                # All children were moved out. Never recursively traverse their
                # stale WinFsp staging aliases after publishing the real output.
                for empty in (payload, staging):
                    try:
                        empty.rmdir()
                    except OSError:
                        pass
            elif staging is not None:
                shutil.rmtree(staging, ignore_errors=True)
            if os.name == 'nt' and published:
                from .windows_mounts import settle
                for target in published:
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
                for target in published:
                    self.record(operation, original or target, target, 'copy')
                if complete:
                    self.transfer_metrics.update(bytes_total=self.bytes_done, files_done=len(published),
                                                 files_total=len(published))
                    if own_operation:
                        self.report_transfer('complete', archive_path.name)
            finally:
                if own_operation:
                    self.transfer_metrics = None
                    self.finish(operation)


def checked_members(archive):
    entries = archive.infolist()
    if len(entries) > ARCHIVE_MAX_ENTRIES or sum(e.file_size for e in entries) > ARCHIVE_MAX_BYTES:
        raise SafetyError(ARCHIVE_LIMIT)
    names = set()
    for entry in entries:
        name = entry.filename
        path = PurePosixPath(name)
        if not name or path.is_absolute() or '..' in path.parts or '\\' in name or '\0' in name:
            raise SafetyError(f'Unsafe ZIP path: {name}')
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
            raise SafetyError(f'Unsupported ZIP entry: {name}')
        if entry.flag_bits & 1:
            raise SafetyError('Encrypted ZIP archives are not supported')
    return entries
