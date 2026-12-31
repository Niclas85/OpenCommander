"""Checkpointed copies into private target-volume staging.

Pause keeps staging; explicit cancel removes unpublished staging. Published
destinations are never removed on error. An ambiguous interrupted publication
stops for inspection rather than guessing which file belongs to this job.
"""
import hashlib
import errno
import os
import re
from pathlib import Path
import shutil
import stat
import struct
from threading import Event
import time
from unicodedata import normalize
import uuid

from .operations import (Cancelled, SafetyError, exists, make_private_directory, selected_roots,
                         validate_transfer_paths, unique_path, rename_new, safe_snapshot, recorded_snapshot, fingerprint,
                         replacement_path)
from .transfer_store import TransferStorageFull, directory_identity, mount_identity, source_identity
from .platform_support import is_link, canonical_path, has_webdav_unc_root, native_path


class SourceChangedSincePause(SafetyError):
    def __init__(self, source):
        super().__init__(f'Quelle seit Pause geändert / Source changed since pause: {source}')


def signature(info):
    return [info.st_mode, info.st_size, info.st_mtime_ns]



def provider_directory_time_drift(path, current, saved):
    from .provider_mounts import managed, portable

    return (os.name == 'nt' and stat.S_ISDIR(current[0]) and current[:2] == saved[:2]
            and managed(path) and not portable(path) and not is_link(path))


def open_regular(path, flags):
    if os.name == 'nt':
        from .windows_native import open_regular as windows_open
        return windows_open(path, flags)
    fd = os.open(path, flags | os.O_NOFOLLOW)
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        raise SafetyError(f'Keine reguläre Datei / Not a regular file: {path}')
    return fd


def remove_verified_partial(target, verified, size):
    current = target.lstat()
    if (not stat.S_ISREG(current.st_mode) or current.st_size != size or
            (current.st_dev, current.st_ino, current.st_mtime_ns) !=
            (verified.st_dev, verified.st_ino, verified.st_mtime_ns)):
        raise SafetyError(f'Zwischenstand geändert / Partial copy changed: {target}')
    target.unlink()


def digest_file(engine, path, resuming=False, *, readback=False, minimum_size=0):
    digest = hashlib.sha256()
    size = 0
    with os.fdopen(open_regular(path, os.O_RDONLY), 'rb') as stream:
        while True:
            engine.check_cancel()
            block = stream.read(1024 * 1024)
            if not block:
                return digest.hexdigest() if size >= minimum_size else None
            digest.update(block)
            size += len(block)
            if resuming:
                engine.transfer_metrics['resume_bytes_checked'] += len(block)
                engine.report_transfer('resuming', path.name)
            elif readback:
                engine.transfer_metrics['readback_bytes_checked'] += len(block)
                engine.report_transfer('readback', path.name)


def needs_native_network_readback(path):
    if os.name != 'nt':
        return False
    from .provider_mounts import managed
    from .windows_native import lexical_remote_location
    return not managed(path) and lexical_remote_location(path)


def exfat_source(job, origin):
    # exFAT timestamps can be preserved across an in-place rewrite. An
    # unchanged size and timestamp alone cannot validate a saved checkpoint.
    return os.name == 'nt' and any(
        Path(guard['path']) == origin and (guard.get('mount') or {}).get('filesystem', '').casefold() == 'exfat'
        for guard in job['guards'])


def verify_read_source(engine, source, expected):
    if needs_native_network_readback(source):
        engine.report_transfer('verifying', source.name)
        if digest_file(engine, source) != expected:
            raise SafetyError('Die erneut gelesene Quelle hat eine andere Prüfsumme. Auftrag abbrechen und neu starten. / '
                              f'Source checksum mismatch on readback. Cancel the transfer and start it again: {source}')


def smb_matching_names(expected, actual):
    """Match canonical spellings only when every directory entry stays unambiguous."""
    if len(expected) == len(actual) and set(expected) == set(actual):
        return {name: name for name in expected}
    by_spelling = {normalize('NFC', name): name for name in actual}
    canonical = {normalize('NFC', name): name for name in expected}
    if len(by_spelling) != len(actual) or len(canonical) != len(expected) or by_spelling.keys() != canonical.keys():
        return None
    return {name: by_spelling[key] for key, name in canonical.items()}


def restore_smb_spelling(payload, names, check):
    """Restore recorded original names in the private Undo copy before publication."""
    for relative, spelling in sorted(names.items(), key=lambda pair: len(Path(pair[0]).parts), reverse=True):
        check()
        path = Path(relative)
        name = Path(spelling)
        if (path.anchor or not path.parts or '..' in path.parts or any(':' in part for part in path.parts)
                or name.parts != (spelling,) or spelling in ('.', '..') or ':' in spelling
                or normalize('NFC', path.name) != normalize('NFC', spelling)):
            raise SafetyError('Ungültiger Name in der SMB-Wiederherstellung / Invalid SMB recovery name')
        item = payload / path
        if any(is_link(parent) for parent in item.parents if parent.is_relative_to(payload)):
            raise SafetyError(f'Übergeordneter Pfad ist eine Verknüpfung / Parent path is a link: {item}')
        rename_new(item, item.with_name(spelling))


def published_copy_verifier(engine, identifier, index, target, *, original_names=None, smb_streams=None,
                            check_smb_identity=False):
    checkpoints = engine.transfers.checkpoints(identifier, index)
    smb = is_windows_smb_partial(target)
    normalized = {}
    if smb:
        for relative in checkpoints:
            key = normalize('NFC', relative)
            normalized[key] = relative if key not in normalized else None
    target = native_path(target)
    companions = set()

    def spelling(relative):
        return relative if relative in checkpoints else normalized.get(normalize('NFC', relative))

    def verify_entry(path, mode, proof):
        relative = path.relative_to(target).as_posix()
        original = spelling(relative)
        saved = checkpoints.get(original)
        if smb and saved is None and path != target and stat.S_ISREG(mode):
            parent = checkpoints.get(spelling(path.parent.relative_to(target).as_posix()), {})
            children = parent.get('children', ())
            sibling = path.name[2:]
            if any(normalize('NFC', name) == normalize('NFC', sibling) for name in children):
                if is_appledouble_companion(path, (sibling,)):
                    # Include the companion in the strict fingerprint used for Undo.
                    companions.add(path)
                    return
        if saved and saved['complete'] and stat.S_IFMT(saved['source'][0]) == stat.S_IFMT(mode):
            if stat.S_ISREG(mode):
                matches = proof == saved['digest']
            elif stat.S_ISDIR(mode):
                proof = [name for name in proof if path / name not in companions]
                expected = saved['children']
                matches = proof == expected or (smb and smb_matching_names(expected, proof) is not None)
            else:
                matches = proof == saved.get('link')
            if matches:
                if check_smb_identity and stat.S_ISREG(mode):
                    verify_smb_identity(path, saved)
                if smb_streams is not None and 'windows_streams' in saved:
                    from .windows_native import verify_named_streams
                    streams = saved['windows_streams']
                    verify_named_streams(path, streams, engine.check_cancel)
                    smb_streams[relative] = streams
                if original_names is not None and path.name != Path(original).name and relative != '.':
                    original_names[relative] = Path(original).name
                return
        raise SafetyError('Ziel stimmt nicht mit der Kopie überein; Abschluss nicht gespeichert / '
                          f'Published target does not match the copy; completion not recorded: {path}')

    return verify_entry


def is_appledouble_companion(path, expected_names=None):
    """Identify an extra v2 companion of an expected entry by its table."""
    sibling_name = path.name[2:]
    if not path.name.startswith('._') or sibling_name in ('', '.', '..'):
        return False
    if expected_names is not None and sibling_name not in expected_names:
        return False
    info = path.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT:
        return False
    if expected_names is None:
        try:
            sibling = path.with_name(sibling_name).lstat()
        except FileNotFoundError:
            return False
        if sibling.st_dev != info.st_dev or stat.S_IFMT(sibling.st_mode) not in (stat.S_IFREG, stat.S_IFDIR, stat.S_IFLNK):
            return False
    with os.fdopen(open_regular(path, os.O_RDONLY), 'rb') as stream:
        opened = os.fstat(stream.fileno())
        if not os.path.samestat(info, opened) or opened.st_size != info.st_size:
            return False
        size = opened.st_size
        header = stream.read(26)
        if len(header) != 26 or header[:8] != b'\x00\x05\x16\x07\x00\x02\x00\x00':
            return False
        count = int.from_bytes(header[24:], 'big')
        table_end = 26 + 12 * count
        if not 1 <= count <= 64 or table_end > size:
            return False
        table = stream.read(12 * count)
        if len(table) != 12 * count:
            return False
        entries = list(struct.iter_unpack('>III', table))
        return (any(kind in (2, 9) for kind, _, _ in entries)
                and all(kind > 1 and table_end <= offset <= size - length for kind, offset, length in entries))


def verify_written_copy(engine, source, target, expected, size):
    checks = []
    context = getattr(engine, 'resuming_copy', None)
    extra_ntfs = os.name == 'nt' and context and context[0].get('extra_ntfs_checks')
    if extra_ntfs or needs_native_network_readback(target):
        checks.append((target, 'Die Prüfsumme der Kopie stimmt nicht überein. Kopierauftrag abbrechen und neu starten. / '
                               'Copy checksum mismatch. Cancel the copy and start it again: '))
    if needs_native_network_readback(source):
        checks.append((source, 'Die erneut gelesene Quelle hat eine andere Prüfsumme. Auftrag abbrechen und neu starten. / '
                               'Source checksum mismatch on readback. Cancel the transfer and start it again: '))
    if not checks:
        return
    metrics = engine.transfer_metrics
    if metrics is not None:
        metrics.update(readback_bytes_checked=0, readback_bytes_total=size * len(checks))
        engine.report_transfer('readback', checks[0][0].name)
    for path, mismatch in checks:
        if digest_file(engine, path, readback=metrics is not None) != expected:
            raise SafetyError(mismatch + str(path))


def written_file_has_size(engine, target, size, expected, just_written):
    missing = None
    try:
        actual = target.lstat().st_size
    except FileNotFoundError as error:
        actual = None
        missing = error
    if actual == size:
        return True
    if just_written and os.name == 'nt' and (actual is None or actual < size):
        from .provider_mounts import managed, portable
        if managed(target) and not portable(target):
            return wait_for_staged_upload(engine, target, size, expected, actual)
    if missing is not None:
        raise missing
    return False


def wait_for_staged_upload(engine, target, size, expected, actual):
    # WinFsp can return from closing a staged upload before rclone publishes
    # its full contents in the mount. Keep the job uncommitted until readback.
    idle_until = time.monotonic() + 120
    confirmed = actual if actual is not None else -1
    while time.monotonic() < idle_until:
        engine.check_cancel()
        try:
            actual = target.lstat().st_size
        except FileNotFoundError:
            actual = None
        if actual == size:
            engine.report_transfer('verifying', target.name)
            digest = digest_file(engine, target, minimum_size=size)
            if digest == expected:
                return True
            if digest is not None:
                raise SafetyError('Prüfsumme der Zwischendatei stimmt nicht überein / '
                                  f'Staged upload checksum mismatch: {target}')
            # A provider can report the final size before the contents become
            # readable. Wait for a full read, without accepting a different hash.
        if actual is not None and actual > size:
            return False
        if actual is not None and actual > confirmed:
            confirmed = actual
            idle_until = time.monotonic() + 120
        time.sleep(0.25)
    engine.check_cancel()
    raise SafetyError('Upload der Zwischendatei nicht bestätigt. Verbindung prüfen und Fortsetzen wählen. / '
                      f'Staged upload not confirmed. Check the connection and choose Resume: {target}')


def is_windows_smb_partial(path):
    if not needs_native_network_readback(path):
        return False
    from .operations import windows_smb_share
    share = windows_smb_share(path)
    return bool(share and not has_webdav_unc_root(share))


def smb_partial_identity(info):
    if not info.st_ino:
        return None
    return [info.st_dev, info.st_ino, info.st_birthtime_ns]


def smb_identity_missing_message(path, german):
    reason = 'SMB-Zwischendatei konnte dem Auftrag nicht zugeordnet werden' if german else 'SMB partial file has no recorded identity'
    return f'{reason}: {path}'


class MissingSmbIdentity(SafetyError):
    def __init__(self, path):
        self.path = str(path)
        super().__init__(smb_identity_missing_message(path, True) + ' / ' + smb_identity_missing_message(path, False))


class ChangedSmbIdentity(SafetyError):
    pass


def verify_smb_identity(target, saved, info=None):
    expected = saved.get('smb_partial_identity')
    if not expected:
        raise MissingSmbIdentity(target)
    if smb_partial_identity(target.lstat() if info is None else info) != expected:
        raise ChangedSmbIdentity(f'SMB-Zwischendatei wurde ersetzt oder konnte nicht bestätigt werden / '
                                 f'SMB partial file was replaced or could not be verified: {target}')


SMB_RESERVATION_PREFIX = '.OpenCommanderAllocate-'


def allocate_smb_staging_file(target, stage, store, identifier, index, relative, saved):
    # Give the empty file its durable identity before it can appear at the
    # payload path. A lost rename acknowledgement can then be retried safely.
    name = hashlib.sha256(os.fsencode(relative)).hexdigest()
    pending = native_path(stage / (SMB_RESERVATION_PREFIX + name))
    if not saved.get('smb_partial_identity'):
        try:
            descriptor = os.open(pending, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_BINARY, 0o600)
        except FileExistsError as error:
            raise SafetyError(f'SMB-Dateireservierung nicht zugeordnet / Unrecognized SMB file reservation: {pending}') from error
        try:
            identity = smb_partial_identity(os.fstat(descriptor))
            if not identity:
                raise SafetyError(f'SMB meldet keine Dateiidentität / SMB does not report file identity: {target}')
            saved['smb_partial_identity'] = identity
            store.checkpoint(identifier, index, relative, saved)
        finally:
            os.close(descriptor)
    elif not exists(pending):
        raise SafetyError(f'SMB-Zwischendatei fehlt / SMB partial file is missing: {target}')

    info = pending.lstat()
    if not stat.S_ISREG(info.st_mode) or info.st_size != 0:
        raise SafetyError(f'SMB-Dateireservierung geändert / SMB file reservation changed: {pending}')
    verify_smb_identity(pending, saved, info)
    rename_new(pending, target)
    descriptor = open_regular(target, os.O_WRONLY | os.O_APPEND)
    try:
        info = os.fstat(descriptor)
        verify_smb_identity(target, saved, info)
        if info.st_size != 0:
            raise SafetyError(f'Zwischenstand geändert / Partial copy changed: {target}')
    except BaseException:
        os.close(descriptor)
        raise
    return descriptor


def preflight_completed_smb_files(engine, job, index, root, stage):
    if root.get('smb_identity_tracked') and native_webdav_stage(stage) and exists(stage):
        # Older Windows builds could leave a reservation without a recorded file identity.
        # At this point nothing in the transfer needs to be published or removed.
        with os.scandir(native_path(stage)) as entries:
            if any(entry.name.startswith(SMB_RESERVATION_PREFIX) for entry in entries):
                raise SafetyError(
                    'Unbestätigte Dateireservierung aus einem früheren WebDAV-Auftrag. '
                    'Übertragung abbrechen und fehlende Elemente erneut übertragen. / '
                    'Unverified reservation from an earlier WebDAV transfer. '
                    'Cancel this transfer and retry the remaining items.')
    for relative, saved in engine.transfers.checkpoints(job['id'], index).items():
        if (not saved.get('complete') or not stat.S_ISREG(saved['source'][0])
                or not (root.get('smb_identity_tracked') or 'smb_partial_identity' in saved)):
            continue
        engine.check_cancel()
        path = Path(relative)
        if path.drive or path.root or '..' in path.parts:
            raise SafetyError(f'Ungültiger SMB-Zwischenstand / Invalid SMB checkpoint path: {relative}')
        verify_smb_identity(native_path(stage / 'payload' / path), saved)


def verify_saved_file(engine, target, size, expected):
    engine.transfer_metrics.pop('verification_source', None)
    baseline = engine.transfer_metrics['resume_bytes_checked']
    try:
        if target.lstat().st_size != size or digest_file(engine, target, resuming=True) != expected:
            raise SafetyError(f'Zwischenstand geändert / Partial copy changed: {target}')
    except OSError as error:
        if error.errno != errno.EIO:
            raise
        from .cloud_verify import server_digest
        engine.check_cancel()
        digest = server_digest(engine, target, size)
        if digest is None:
            raise
        if digest != expected:
            raise SafetyError(f'Cloud-Zwischenstand geändert / Cloud partial copy changed: {target}') from None
        engine.transfer_metrics['resume_bytes_checked'] = baseline + size
        engine.transfer_metrics['verification_source'] = 'provider'
        engine.report_transfer('resuming', target.name)


def save_download_progress(engine, job):
    """Persist confirmed output separately from staging files still to be rechecked."""
    metrics = engine.transfer_metrics
    previous = job['windows_download_progress']
    progress = dict(phase='copying', name='', has_directories=metrics['has_directories'],
                    provider_directory=metrics['provider_directory'],
                    bytes_total=metrics['bytes_total'], files_total=metrics['files_total'])
    for unit in ('bytes', 'files'):
        done = unit + '_done'
        verified = metrics[done] - metrics[f'resume_{unit}_total'] + metrics[f'resume_{unit}_checked']
        progress[done] = max(previous.get(done, 0), verified)
    if not progress['has_directories'] and progress['files_total'] == 1:
        # The file is verified in staging, but the copy is still unpublished.
        progress['files_done'] = 0
    if progress != previous:
        job['windows_download_progress'] = progress
        engine.transfers.save(job)


def interrupted_onedrive_progress(store, job):
    """Report durable target checkpoints without opening the cloud or target."""
    roots = job.get('roots')
    if os.name != 'nt' or not job.get('onedrive_cache') or not roots:
        return None
    written = store.completed_totals(job['id'])
    written_bytes = written_files = total_bytes = total_files = 0
    for index, root in enumerate(roots):
        total_bytes += root['size']
        total_files += root['files']
        size, count = written.get(index, (0, 0))
        written_bytes += size
        written_files += count
    if total_files == 1 and any(root['status'] != 'done' for root in roots):
        written_files = 0
    has_directories = job.get('has_directories', False)
    return dict(phase='copying', name='', bytes_done=written_bytes, bytes_total=total_bytes,
                files_done=written_files, files_total=total_files,
                has_directories=has_directories, provider_directory=has_directories)


def onedrive_cache_path(engine, job, *, create=False):
    if not re.fullmatch(r'[a-f0-9]{32}', job['id']):
        raise SafetyError('Invalid OneDrive download cache identifier')
    stage = native_path(engine.state_dir / ('.OpenCommanderDownload-' + job['id']))
    if is_link(stage) or (exists(stage) and not stage.is_dir()):
        raise SafetyError('OneDrive-Download-Zwischenstand geändert / OneDrive download cache changed')
    if create and not exists(stage):
        stage.mkdir(mode=0o700)
    return stage


def cleanup_onedrive_cache(engine, job):
    if not job.get('onedrive_cache'):
        return
    stage = onedrive_cache_path(engine, job)
    if not exists(stage):
        return
    files = list(stage.iterdir())
    if any(is_link(path) or not path.is_file() or not re.fullmatch(r'[a-f0-9]{64}\.bin', path.name)
           for path in files):
        raise SafetyError('OneDrive-Download-Zwischenstand geändert / OneDrive download cache changed')
    for path in files:
        path.unlink()
    stage.rmdir()


def fetch_onedrive_cache(engine, binary, config, remote, path, size, name):
    import subprocess
    from .cloud_trash import _environment

    command = [binary, '--config', str(config), 'cat', remote, '--count', str(size + 1),
               '--contimeout', '10s', '--timeout', '20s', '--retries', '1', '--low-level-retries', '1']
    try:
        with path.open('xb') as stream, subprocess.Popen(
                command, stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.DEVNULL,
                env=_environment(), creationflags=subprocess.CREATE_NO_WINDOW) as process:
            try:
                while process.poll() is None:
                    engine.check_cancel()
                    engine.transfer_metrics.update(download_bytes=path.stat().st_size, download_total=size)
                    engine.report_transfer('downloading_onedrive', name)
                    engine.cancel.wait(.1)
                engine.check_cancel()
                if process.returncode or path.stat().st_size != size:
                    raise SafetyError('OneDrive-Download nicht bestätigt / OneDrive download could not be verified')
                os.fsync(stream.fileno())
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait()
    finally:
        engine.transfer_metrics.pop('download_bytes', None)
        engine.transfer_metrics.pop('download_total', None)


def onedrive_copy_input(engine, job, index, relative, source, saved):
    if (os.name != 'nt' or job.get('move') or saved['source'][1] <= 1024 * 1024
            or not any(profile['kind'] == 'onedrive' for profile in job['profiles'])):
        return None
    from . import rclone_runtime
    from .cloud_trash import _drive_history_main
    from .external_cloud import config_for, profile_at_path, remote_for
    from .onedrive_recycle import file_version
    from .provider_mounts import managed

    if managed(job['directory']):
        return None
    destination = next((guard.get('mount') for guard in job['guards']
                        if guard['path'] == job['directory']), None)
    if not destination or destination['filesystem'].casefold() not in ('ntfs', 'smb'):
        return None
    main = _drive_history_main(engine)
    mount = profile_at_path(main, source, {'onedrive'})
    binary = rclone_runtime.binary()
    previous = saved.get('onedrive_download')
    if mount is None or mount[0].get('external') or not binary:
        if previous is not None:
            raise SourceChangedSincePause(source)
        return None
    profile, provider_relative = mount
    config = config_for(main, profile)
    remote = remote_for(profile, provider_relative)
    path_in_drive = remote.partition(':')[2]
    size = saved['source'][1]

    def check_version(expected=None):
        version = file_version(config, profile['id'], path_in_drive, engine.cancel)
        if version[-1] != size or (expected is not None and version != expected):
            raise SourceChangedSincePause(source)
        return version

    try:
        version = check_version(previous['version'] if previous else None)
    except RuntimeError:
        if previous is not None:
            raise
        # Existing connections without a readable Graph version still use
        # the byte-by-byte resume check on the mounted stream.
        return None
    if saved['complete']:
        return None
    stage = onedrive_cache_path(engine, job)
    filename = hashlib.sha256(f'{index}/{relative}'.encode('utf-8')).hexdigest() + '.bin'
    cache = stage / filename
    if is_link(cache) or (exists(cache) and not cache.is_file()):
        raise SafetyError('OneDrive-Download-Zwischenstand geändert / OneDrive download cache changed')
    if previous and exists(cache):
        if cache.stat().st_size != size or digest_file(engine, cache) != previous['sha256']:
            raise SafetyError('OneDrive-Download-Zwischenstand geändert / OneDrive download cache changed')
    else:
        if shutil.disk_usage(native_path(engine.state_dir)).free < size:
            return None
        if not job.get('onedrive_cache'):
            job['onedrive_cache'] = True
            engine.transfers.save(job)
        onedrive_cache_path(engine, job, create=True)
        if exists(cache):
            # An interrupted attempt without a saved digest did not produce
            # a usable cache. Its deterministic path is private to this job.
            cache.unlink()
        try:
            fetch_onedrive_cache(engine, binary, config, remote, cache, size, source.name)
            check_version(version)
            saved['onedrive_download'] = dict(version=version, sha256=digest_file(engine, cache))
            engine.transfers.checkpoint(job['id'], index, relative, saved)
        except BaseException:
            cache.unlink(missing_ok=True)
            raise
    return cache, lambda: check_version(version)



def dropbox_upload_destination(engine, job, index, target, saved):
    """Resolve only private staging inside the transfer's saved Dropbox mount."""
    root = job['roots'][index]
    if os.name != 'nt' or root['status'] != 'copying' or not any(
            item['kind'] == 'dropbox' for item in job['profiles']):
        return None
    from .provider_mounts import rclone_mount, mount_namespace_path
    mount = rclone_mount(target)
    if mount is None or not target.is_relative_to(native_path(staging_for(job, root)) / 'payload'):
        return None
    if not saved.get('dropbox_upload') and exists(target):
        # Preserve older transfers that already have mount-written staging.
        return None

    from .cloud_trash import _drive_history_main
    from .external_cloud import profile_at_path
    from .cloud_binding import require_profile_generation

    main = _drive_history_main(engine)
    match = profile_at_path(main, target, {'dropbox'})
    if not match or match[0].get('external') or not match[1]:
        return None
    profile, relative = match
    required = next((item for item in job['profiles'] if item['id'] == profile['id']), None)
    if (required is None or mount[0] != mount_namespace_path(required['root'])
            or required['remote_directory'] != profile.get('remote_directory', '')):
        raise SafetyError('Gespeicherte Dropbox-Verbindung wurde geändert / Saved Dropbox connection changed')
    require_profile_generation(main, profile, required, for_transfer=True)
    return main, profile, relative


def send_dropbox_upload(engine, inp, source, modified, size, remote, config):
    """Stream an open source file to rclone with its original Last-Modified header."""
    from email.utils import formatdate
    from http.server import BaseHTTPRequestHandler, HTTPServer
    from secrets import token_urlsafe
    import subprocess
    from threading import Thread
    from .cloud_listing import upload_rejection
    from .cloud_trash import _environment
    from .rclone_runtime import binary

    backend = binary()
    if not backend:
        raise SafetyError('Dropbox-Backend fehlt / Dropbox backend is unavailable')
    route = '/' + token_urlsafe(32)
    sent = 0
    upload_requested = False

    class UploadSource(BaseHTTPRequestHandler):
        def do_GET(self):
            nonlocal sent, upload_requested
            if self.path != route or upload_requested:
                self.send_error(404)
                return
            upload_requested = True
            try:
                self.connection.settimeout(25)
                self.send_response(200)
                self.send_header('Content-Length', str(size))
                self.send_header('Last-Modified', formatdate(modified, usegmt=True))
                self.send_header('Connection', 'close')
                self.end_headers()
                while sent < size:
                    engine.check_cancel()
                    block = inp.read(min(1024 * 1024, size - sent))
                    if not block:
                        break
                    self.wfile.write(block)
                    sent += len(block)
            except (OSError, Cancelled):
                pass  # The client receives a short response. No public path is written.

        def log_message(self, *_):
            pass

    inp.seek(0)
    with HTTPServer(('127.0.0.1', 0), UploadSource) as server:
        url = f'http://127.0.0.1:{server.server_port}{route}'
        environment = _environment()
        bypass = environment.get('NO_PROXY', environment.pop('no_proxy', ''))
        environment['NO_PROXY'] = ','.join(filter(None, (bypass, '127.0.0.1')))
        command = [backend, '--config', str(config), 'copyurl', '--no-clobber', '--use-json-log', '--quiet',
                   '--contimeout', '10s', '--timeout', '20s', '--retries', '1', '--low-level-retries', '1',
                   '--', url, remote]
        worker = Thread(target=server.serve_forever, kwargs={'poll_interval': .1}, daemon=True)
        worker.start()
        previous = engine.bytes_done
        try:
            with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                  stderr=subprocess.PIPE, env=environment) as process:
                try:
                    while True:
                        engine.check_cancel()
                        try:
                            _, diagnostic = process.communicate(timeout=.1)
                            break
                        except subprocess.TimeoutExpired:
                            engine.bytes_done = previous + sent
                            engine.progress(engine.bytes_done, source.name)
                            engine.report_transfer('uploading' if sent == size else 'copying', source.name)
                finally:
                    if process.poll() is None:
                        process.kill()
                        process.wait()
            engine.check_cancel()
        finally:
            server.shutdown()
            worker.join()
        engine.bytes_done = previous + sent
        if process.returncode:
            return upload_rejection(diagnostic.decode('utf-8', errors='replace'))


def retain_interrupted_dropbox_upload(engine, job, index, relative, target, saved, get_receipt, original, size):
    """Keep an independently verified object when its upload never reached a checkpoint."""
    from .windows_mounts import settle

    records = saved.setdefault('dropbox_retained_uploads', [])
    retained = records[-1] if records and records[-1].get('pending') else None
    if retained is None:
        if original is None:
            return
        if original['checksum'] != saved['dropbox_upload']['checksum'] or original['version'][2] != size:
            raise SafetyError('Dropbox-Zwischenstand geändert / Dropbox staging has changed')
        retained = dict(name='.OpenCommanderUnconfirmed-' + uuid.uuid4().hex, receipt=original, pending=True)
        records.append(retained)
        engine.transfers.checkpoint(job['id'], index, relative, saved)

    if not re.fullmatch(r'\.OpenCommanderUnconfirmed-[0-9a-f]{32}', retained['name']):
        raise SafetyError('Dropbox-Sicherungspfad ungültig / Dropbox recovery path is invalid')
    recovery = native_path(staging_for(job, job['roots'][index]).parent / retained['name'])
    reserved = get_receipt(recovery)
    if original == retained['receipt'] and reserved is None:
        check_destination_identity(job)
        check_dropbox_destination(engine, job)
        settle(target)
        engine.check_cancel()
        if get_receipt(target) != retained['receipt']:
            raise SafetyError('Dropbox-Zwischenstand geändert / Dropbox staging has changed')
        try:
            rename_new(target, recovery)
        except OSError:
            # The backend may have committed a rename whose reply was lost.
            pass
        settle(recovery)
        original = get_receipt(target)
        reserved = get_receipt(recovery)
    if original is not None or reserved != retained['receipt']:
        raise SafetyError('Dropbox-Sicherung prüfen, danach fortsetzen / Inspect Dropbox recovery, then resume: '
                          + str(recovery))
    retained['pending'] = False
    engine.transfers.checkpoint(job['id'], index, relative, saved)


def cloud_copy_directory(job, directory):
    return (os.name == 'nt' and not job.get('move') and any(
        profile['kind'] in ('drive', 'dropbox') and directory.is_relative_to(Path(profile['root']))
        for profile in job.get('profiles', ())
    ))


def reserve_cloud_mkdir(state, prefix):
    if state.get('name'):
        # A stale provider listing cannot establish that this name was unused.
        state.setdefault('unconfirmed_dirs', []).append(state['name'])
    state['name'] = prefix + uuid.uuid4().hex
    return state['name']


def legacy_unconfirmed_cloud_directory(relative, saved, checkpoints):
    if relative == '.' or saved.get('complete') or saved.get('cloud_mkdir'):
        return False
    if not stat.S_ISDIR(saved.get('source', [0])[0]):
        return False
    return not any(path.startswith(relative + '/') for path in checkpoints)


def interrupted_cloud_mkdir(store, job):
    if not cloud_copy_directory(job, Path(job['directory'])):
        return False
    for index, root in enumerate(job.get('roots') or ()):
        if root.get('cloud_mkdir', {}).get('name'):
            return True
        if root['status'] != 'copying':
            continue
        checkpoints = store.checkpoints(job['id'], index)
        for relative, row in checkpoints.items():
            state = row.get('cloud_mkdir', {})
            pending = state and not state.get('complete')
            if pending or legacy_unconfirmed_cloud_directory(relative, row, checkpoints):
                return True
    return False


def move_proven_cloud_directory(engine, source, target, receipt, get_receipt):
    from .windows_mounts import settle

    identity = receipt['identity']
    current = get_receipt(target, identity)
    if current is None and get_receipt(source, identity) == receipt:
        settle(source)
        settle(target)
        engine.check_cancel()
        if get_receipt(source, identity) != receipt or get_receipt(target, identity) is not None:
            raise SafetyError('Cloud-Zwischenordner geändert / Cloud staging folder changed: ' + str(source))
        try:
            rename_new(source, target)
        except OSError:
            # The provider may have moved the directory before losing its reply.
            pass
        settle(target)
        current = get_receipt(target, identity)
    if current != receipt or get_receipt(source, identity) is not None:
        raise SafetyError('Cloud-Zwischenordner prüfen und fortsetzen / Inspect cloud staging folder, then resume: ' + str(source))


def create_cloud_copy_directory(engine, job, index, relative, target, saved, *, preserve_legacy=False):
    """Create a unique provider folder, then publish its verified ID into staging."""
    from .cloud_trash import _drive_history_main, mounted_move_file_receipt

    store = engine.transfers
    state = saved.setdefault('cloud_mkdir', {})
    directory = native_path(job['directory'])
    main = _drive_history_main(engine)

    def get_receipt(path, identity=None):
        return mounted_move_file_receipt(main, path, engine.cancel, identity=identity, directory=True)

    legacy = state.get('legacy_recovery')
    if preserve_legacy and legacy is None:
        if is_link(target) or not target.is_dir():
            raise SafetyError('Ungültiger Cloud-Zwischenordner / Invalid cloud staging folder')
        receipt = get_receipt(target)
        if receipt is None:
            raise SafetyError('Alter Cloud-Zwischenordner noch nicht bestätigt. Erneut fortsetzen. / '
                              'Legacy cloud staging folder is unconfirmed. Resume to retry.')
        legacy = dict(name='.OpenCommanderMkdir-' + uuid.uuid4().hex, receipt=receipt, pending=True)
        state['legacy_recovery'] = legacy
        store.checkpoint(job['id'], index, relative, saved)
    if legacy and legacy['pending']:
        if not re.fullmatch(r'\.OpenCommanderMkdir-[0-9a-f]{32}', legacy['name']):
            raise SafetyError('Ungültiger Cloud-Sicherungspfad / Invalid cloud recovery path')
        move_proven_cloud_directory(engine, target, directory / legacy['name'], legacy['receipt'], get_receipt)
        state.setdefault('unconfirmed_dirs', []).append(legacy['name'])
        legacy['pending'] = False
        store.checkpoint(job['id'], index, relative, saved)

    receipt = state.get('receipt')
    if receipt is None:
        reserve_cloud_mkdir(state, '.OpenCommanderMkdir-')
        store.checkpoint(job['id'], index, relative, saved)
        candidate = directory / state['name']
        candidate.mkdir()
        receipt = get_receipt(candidate)
        if receipt is None:
            raise SafetyError('Cloud-Ordner nicht bestätigt. Erneut fortsetzen. / Cloud folder creation unconfirmed. Resume to retry.')
        state['receipt'] = receipt
        store.checkpoint(job['id'], index, relative, saved)

    if not re.fullmatch(r'\.OpenCommanderMkdir-[a-f0-9]{32}', state['name']):
        raise SafetyError('Ungültiger Cloud-Zwischenordner / Invalid cloud staging folder')
    candidate = directory / state['name']
    move_proven_cloud_directory(engine, candidate, target, receipt, get_receipt)
    if not state.get('complete'):
        state['complete'] = True
        store.checkpoint(job['id'], index, relative, saved)


def interrupted_dropbox_staging(store, job):
    """Identify an unfinished provider request from the local transfer database."""
    if not any(row.get('kind') == 'dropbox' for row in job.get('profiles', ())):
        return False
    return any(
        row.get('dropbox_upload') and not row.get('complete')
        for index, root in enumerate(job.get('roots') or ())
        if root['status'] == 'copying'
        for row in store.checkpoints(job['id'], index).values()
    )


def upload_dropbox_staging(engine, job, index, relative, source, target, info, saved, destination, onedrive_cache):
    """Persist the expected bytes before uploading and confirm them at Dropbox."""
    import configparser
    from datetime import datetime
    from tempfile import TemporaryDirectory
    from .cloud_trash import _identity, _read_section, mounted_move_file_receipt
    from .external_cloud import config_for, remote_for
    from .online_ui import private_config
    from .windows_mounts import settle
    from .windows_native import file_change_time

    main, profile, remote_path = destination
    config = config_for(main, profile)
    section = _read_section(config, profile)
    binding = _identity(config, profile, snapshot=section)
    modified = info.st_mtime_ns // 1_000_000_000
    mismatch = 'Dropbox-Zwischenstand nicht bestätigt. Erneut fortsetzen. / Dropbox staging not confirmed. Resume to retry.'
    check_destination_identity(job)
    check_dropbox_destination(engine, job)
    identity = [info.st_dev, info.st_ino, info.st_birthtime_ns, stat.S_IFMT(info.st_mode)]
    read_path = onedrive_cache[0] if onedrive_cache else source
    with os.fdopen(open_regular(read_path, os.O_RDONLY), 'rb') as inp:
        opened = os.fstat(inp.fileno())
        opened_identity = [opened.st_dev, opened.st_ino, opened.st_birthtime_ns, stat.S_IFMT(opened.st_mode)]
        check_change_time = not onedrive_cache and ('ntfs_source_change_time' in saved or any(
            Path(guard['path']) == Path(job['roots'][index]['source'])
            and (guard.get('mount') or {}).get('filesystem', '').casefold() == 'ntfs'
            for guard in job['guards']))
        changed = file_change_time(inp.fileno()) if check_change_time else None
        if ((not onedrive_cache and (signature(opened) != signature(info) or opened_identity != identity))
                or source_identity(source) != identity or saved.get('ntfs_source_change_time', changed) != changed):
            raise SourceChangedSincePause(source)
        payload = hashlib.sha256()
        dropbox = hashlib.sha256()
        while block := inp.read(4 * 1024 * 1024):
            engine.check_cancel()
            payload.update(block)
            dropbox.update(hashlib.sha256(block).digest())
        if inp.tell() != info.st_size or (check_change_time and file_change_time(inp.fileno()) != changed):
            raise SourceChangedSincePause(source)
        expected = dict(identity=binding, sha256=payload.hexdigest(), checksum=dropbox.hexdigest())
        if onedrive_cache and expected['sha256'] != saved['onedrive_download']['sha256']:
            raise SafetyError('OneDrive-Download-Zwischenstand geändert / OneDrive download cache changed')
        intent = saved.get('dropbox_upload')
        if intent is not None and intent != expected:
            raise SourceChangedSincePause(source)
        def get_receipt(path):
            return mounted_move_file_receipt(main, path, engine.cancel, identity=binding)

        receipt = get_receipt(target)
        if intent is None and receipt is not None:
            raise SafetyError(mismatch)
        if intent is not None:
            retain_interrupted_dropbox_upload(engine, job, index, relative, target, saved, get_receipt,
                                               receipt, info.st_size)
        saved['dropbox_upload'] = expected
        if check_change_time:
            saved['ntfs_source_change_time'] = changed
        engine.transfers.checkpoint(job['id'], index, relative, saved)
        with TemporaryDirectory(prefix='dropbox-upload-', dir=engine.state_dir) as directory:
            snapshot = private_config(directory)
            settings = configparser.ConfigParser(interpolation=None)
            settings[profile['id']] = section
            with snapshot.open('w', encoding='utf-8') as stream:
                settings.write(stream)
            engine.check_cancel()
            rejection = send_dropbox_upload(engine, inp, source, modified, info.st_size,
                                            remote_for(profile, remote_path), snapshot)
        receipt = get_receipt(target)
        if (signature(source.lstat()) != signature(info) or source_identity(source) != identity
                or (check_change_time and file_change_time(inp.fileno()) != changed)):
            raise SourceChangedSincePause(source)
    if onedrive_cache:
        onedrive_cache[1]()
    if receipt is None and rejection is not None:
        raise rejection
    if receipt is None or receipt['checksum'] != expected['checksum'] or receipt['version'][2] != info.st_size:
        raise SafetyError(mismatch)
    reported_time = receipt['version'][3]
    try:
        observed = datetime.fromisoformat(reported_time.replace('Z', '+00:00'))
        if observed.tzinfo is None or abs(observed.timestamp() - modified) > 1:
            raise ValueError()
    except (AttributeError, OverflowError, ValueError):
        raise SafetyError('Dropbox-Änderungszeit nicht bestätigt / Dropbox modification time could not be verified') from None
    settle(target)
    verify_written_copy(engine, source, target, expected['sha256'], info.st_size)
    engine.copy_metadata(source, target)
    return expected['sha256']


def copy_file(engine, source, target):
    job, index, _ = engine.resuming_copy
    profile = None
    if os.name == 'nt':
        stage = job['roots'][index].get('staging') if job.get('roots') else None
        if stage and native_path(target).is_relative_to(native_path(Path(stage))):
            destination = native_path(Path(job['directory']))
            profile = next((row for row in job.get('profiles', ()) if row['kind'] == 'iclouddrive'
                            and destination.is_relative_to(native_path(Path(row['root'])))), None)
    if profile is None:
        return _copy_file(engine, source, target)

    started = time.time()
    try:
        return _copy_file(engine, source, target)
    except (Cancelled, TransferStorageFull):
        raise
    except (OSError, SafetyError) as error:
        if not engine.cancel.is_set() and not isinstance(error, SourceChangedSincePause):
            from .windows_mounts import icloud_upload_diagnostic
            diagnostic = icloud_upload_diagnostic(target, profile, started)
            if diagnostic is not None:
                raise diagnostic from None
        raise


def _copy_file(engine, source, target):
    store = engine.transfers
    job, index, origin = engine.resuming_copy
    source, target = native_path(source), native_path(target)
    relative = source.relative_to(native_path(origin)).as_posix()
    saved = store.file(job['id'], index, relative)
    credited = bool(saved and saved.get('complete'))
    engine.check_cancel()
    deferred = getattr(engine, 'deferred_copy_checks', None)
    if credited and deferred is not None:
        # Resume unfinished work first. Completed subtrees stay read-only and
        # are fully verified below before anything is published or removed.
        deferred.append((source, target))
        return
    engine.report_transfer('resuming' if credited else 'copying', source.name)
    info = source.lstat()
    if os.name == 'nt' and stat.S_ISDIR(info.st_mode) and source.is_junction():
        raise SafetyError(f'Junction nicht rekursiv kopieren / Cannot recursively copy junction: {source}')
    current = signature(info)
    recheck_source_tree = False
    if saved and saved['source'] != current:
        # An unchanged WinFsp directory can have a different timestamp after
        # reconnect. A copy may resume by verifying its children and their bytes.
        recheck_source_tree = not job.get('move') and provider_directory_time_drift(source, current, saved['source'])
        if not recheck_source_tree:
            raise SourceChangedSincePause(source)
    previously_checkpointed = saved is not None
    if not saved:
        if exists(target) and not job.get('legacy_staging'):
            # A process may have died after mkdir/create but before its checkpoint.
            raise SafetyError(f'Unbekannter Zwischenstand / Unrecognized partial file: {target}')
        saved = dict(source=current, complete=False)
        if stat.S_ISDIR(info.st_mode):
            saved['children'] = sorted(child.name for child in source.iterdir())
        store.checkpoint(job['id'], index, relative, saved)
    windows_data = os.name == 'nt' and (stat.S_ISDIR(info.st_mode) or stat.S_ISREG(info.st_mode))
    if windows_data:
        from .windows_native import copy_named_streams, named_stream_proof, verify_named_streams
        if 'windows_streams' not in saved:
            streams = named_stream_proof(source, engine.check_cancel)
            if saved['complete'] and streams:
                raise SafetyError(f'Gespeicherte Kopie kennt Dateidatenströme nicht; Auftrag neu starten / '
                                  f'Saved copy lacks named stream verification; start a new transfer: {source}')
            saved['windows_streams'] = streams
            store.checkpoint(job['id'], index, relative, saved)
        streams = saved['windows_streams']
    dropbox_destination = (dropbox_upload_destination(engine, job, index, target, saved)
                           if windows_data and stat.S_ISREG(info.st_mode) and not (streams or credited) else None)
    if (os.name == 'nt' and not credited and relative == '.' and stat.S_ISREG(info.st_mode)
            and str(origin) in job.get('source_identities', {}) and not streams
            and upload_onedrive_file(engine, job, index, origin, target, current, saved)):
        return
    onedrive_cache = (onedrive_copy_input(engine, job, index, relative, source, saved)
                      if stat.S_ISREG(info.st_mode) and not (windows_data and streams) else None)
    if stat.S_ISLNK(info.st_mode):
        link = os.readlink(source)
        if saved.get('link', link) != link:
            raise SafetyError(f'Quellverknüpfung geändert / Source link changed: {source}')
        saved['link'] = link
        if exists(target):
            if not target.is_symlink() or os.readlink(target) != link:
                raise SafetyError(f'Zwischenstand geändert / Partial copy changed: {target}')
        else:
            os.symlink(link, target, target_is_directory=bool(getattr(info, 'st_file_attributes', 0) & 16))
    elif stat.S_ISDIR(info.st_mode):
        engine.transfer_metrics['has_directories'] = True
        if sorted(child.name for child in source.iterdir()) != saved['children']:
            raise SafetyError(f'Quellordner geändert / Source folder changed: {source}')
        folder_state = saved.get('cloud_mkdir', {})
        if cloud_copy_directory(job, Path(job['directory'])):
            target_exists = exists(target)
            preserve_legacy = (target_exists and previously_checkpointed and not folder_state and
                               legacy_unconfirmed_cloud_directory(relative, saved, store.checkpoints(job['id'], index)))
            if folder_state or not target_exists or preserve_legacy:
                create_cloud_copy_directory(engine, job, index, relative, target, saved,
                                            preserve_legacy=preserve_legacy)
                if not exists(target):
                    raise SafetyError('Cloud-Zwischenordner noch nicht sichtbar. Erneut fortsetzen. / '
                                      'Cloud staging folder is not yet visible. Resume to retry.')
        children = saved['children']
        target_names = {name: name for name in children}
        if exists(target):
            if is_link(target) or not target.is_dir():
                raise SafetyError(f'Zwischenordner geändert / Partial folder changed: {target}')
            entries = list(target.iterdir())
            extra = [child for child in entries if child.name not in target_names]
            if extra:
                smb = is_windows_smb_partial(target)
                if smb and job['roots'][index]['status'] == 'published':
                    candidates = [child.name for child in entries if child.name in target_names or
                                  not is_appledouble_companion(child, children)]
                    equivalents = smb_matching_names(children, candidates)
                    if equivalents is not None:
                        target_names = equivalents
                        extra = []
                if extra and (not smb or any(not is_appledouble_companion(child, children) for child in extra)):
                    raise SafetyError(f'Zwischenordner geändert / Partial folder changed: {target}')
        else:
            target.mkdir()
        for name in children:
            engine.copy_file(source / name, target / target_names[name])
        if recheck_source_tree:
            for name in saved['children']:
                verify_source(engine, job, index, source / name, origin, allow_directory_time_drift=True)
        if windows_data and not credited:
            copy_named_streams(source, target, streams, engine.check_cancel)
        engine.copy_metadata(source, target)
    elif stat.S_ISREG(info.st_mode):
        change_time = saved.get('ntfs_source_change_time')
        if saved['complete']:
            if change_time is not None:
                from .windows_native import file_change_time
                with os.fdopen(open_regular(source, os.O_RDONLY), 'rb') as inp:
                    if file_change_time(inp.fileno()) != change_time:
                        raise SourceChangedSincePause(source)
            if job['roots'][index].get('smb_identity_tracked') or 'smb_partial_identity' in saved:
                verify_smb_identity(target, saved)
            verify_saved_file(engine, target, info.st_size, saved['digest'])
            if exfat_source(job, origin):
                if digest_file(engine, source) != saved['digest']:
                    raise SourceChangedSincePause(source)
            else:
                verify_read_source(engine, source, saved['digest'])
        elif dropbox_destination is not None:
            saved['digest'] = upload_dropbox_staging(engine, job, index, relative, source, target,
                                                    info, saved, dropbox_destination, onedrive_cache)
        else:
            digest = hashlib.sha256()
            offset = 0
            restarted_windows_upload = False
            smb_partial = 'smb_partial_identity' in saved or is_windows_smb_partial(target)
            credited_partial = False
            ntfs_source = os.name == 'nt' and any(
                Path(guard['path']) == origin and (guard.get('mount') or {}).get('filesystem', '').casefold() == 'ntfs'
                for guard in job['guards']
            )
            read_path = onedrive_cache[0] if onedrive_cache else source
            with os.fdopen(open_regular(read_path, os.O_RDONLY), 'rb') as inp:
                if ntfs_source or change_time is not None:
                    from .windows_native import file_change_time
                    opened_change_time = file_change_time(inp.fileno())
                    if change_time is not None and opened_change_time != change_time:
                        raise SourceChangedSincePause(source)
                    if change_time is None:
                        change_time = opened_change_time
                        saved['ntfs_source_change_time'] = change_time
                        store.checkpoint(job['id'], index, relative, saved)
                if exists(target):
                    from .provider_mounts import portable, rclone_mount
                    device = portable(target)
                    mounted = rclone_mount(target) is not None
                    if device:
                        # A paused upload can still have rclone's synthetic
                        # timestamp cached. Refresh before opening the read-only
                        # verification handle so both metadata checks describe
                        # the device object, not two different cache generations.
                        from .windows_devices import settle
                        settle(target)
                    with os.fdopen(open_regular(target, os.O_RDONLY), 'rb') as previous:
                        partial_info = os.fstat(previous.fileno())
                        if smb_partial:
                            verify_smb_identity(target, saved, partial_info)
                        while True:
                            engine.check_cancel()
                            block = previous.read(1024 * 1024)
                            if not block:
                                break
                            if read_source_chunk(inp, len(block), read_path) != block:
                                raise SafetyError(f'Unvollständige Datei stimmt nicht überein / Partial data mismatch: {target}')
                            digest.update(block)
                            offset += len(block)
                            engine.transfer_metrics.update(partial_bytes_checked=offset,
                                                           partial_bytes_total=partial_info.st_size)
                            engine.report_transfer('checking_partial', source.name)
                        if smb_partial and (offset != partial_info.st_size or
                                            signature(os.fstat(previous.fileno())) != signature(partial_info)):
                            raise SafetyError(f'Zwischenstand geändert / Partial copy changed: {target}')
                        if offset < info.st_size and mounted and os.name == 'nt' and not device:
                            engine.check_cancel()
                            inp.seek(0)
                            # WinFsp/rclone can assign a fresh inode when the last
                            # handle closes and its directory cache is refreshed.
                            # Compare and remove while the verified handle is alive.
                            remove_verified_partial(target, partial_info, offset)
                            restarted_windows_upload = True
                    if smb_partial:
                        engine.bytes_done += offset
                        engine.transfer_metrics['bytes_resumed'] += offset
                        credited_partial = True
                        engine.report_transfer('checking_partial', source.name)
                        engine.check_cancel()
                    # A legacy or interrupted checkpoint can contain a full file.
                    # Its prefix was compared to the source; do not open it for
                    # writing, since cloud mounts may upload on writable close.
                    fd = None
                    if offset < info.st_size:
                        engine.check_cancel()
                        if mounted:
                            # Cache-off rclone accepts an append descriptor but
                            # fails on write (ESPIPE); closing it may also fail.
                            # Only restart our verified incomplete staging file.
                            # Finished files above remain read-only. Be conservative
                            # for external mounts whose cache mode can change.
                            if not restarted_windows_upload:
                                inp.seek(0)
                            if device or restarted_windows_upload:
                                # WPD does not replace objects. WinFsp cache-off
                                # may retain the old remote object on truncate.
                                # Recreate only the verified staging object.
                                if device:
                                    remove_verified_partial(target, partial_info, offset)
                                fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL |
                                             getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_BINARY', 0), 0o600)
                            else:
                                fd = open_regular(target, os.O_WRONLY | os.O_TRUNC)
                            digest = hashlib.sha256()
                            offset = 0
                            engine.compatibility_warnings.add(
                                'rclone: Unvollständige Datei beim Fortsetzen neu geschrieben; fertige Dateien erhalten / '
                                'Partial file restarted on resume; completed files retained')
                        else:
                            fd = open_regular(target, os.O_WRONLY | os.O_APPEND)
                            try:
                                opened = os.fstat(fd)
                                if smb_partial:
                                    verify_smb_identity(target, saved, opened)
                                if opened.st_size != offset or (smb_partial and signature(opened) != signature(partial_info)):
                                    raise SafetyError(f'Zwischenstand geändert / Partial copy changed: {target}')
                            except BaseException:
                                os.close(fd)
                                raise
                elif smb_partial:
                    stage = staging_for(job, job['roots'][index])
                    fd = allocate_smb_staging_file(target, stage, store, job['id'], index, relative, saved)
                else:
                    fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_BINARY', 0), 0o600)
                if not credited_partial:
                    engine.bytes_done += offset
                    engine.transfer_metrics['bytes_resumed'] += offset
                if fd is not None:
                    write_rest(engine, inp, fd, source, target, digest, read_path=read_path)
                expected_digest = digest.hexdigest()
                if (signature(source.lstat()) != current
                        or (change_time is not None and file_change_time(inp.fileno()) != change_time)
                        or not written_file_has_size(engine, target, info.st_size, expected_digest, fd is not None)):
                    engine.check_cancel()
                    raise SafetyError(f'Quelle während Kopie geändert / Source changed while copying: {source}')
            if restarted_windows_upload:
                from .windows_mounts import settle
                settle(target)
                if digest_file(engine, target) != expected_digest:
                    raise SafetyError(f'Der neu geschriebene Cloud-Zwischenstand stimmt nicht überein / '
                                      f'Restarted cloud staging does not match: {target}')
            if onedrive_cache:
                if expected_digest != saved['onedrive_download']['sha256']:
                    raise SafetyError('OneDrive-Download-Zwischenstand geändert / OneDrive download cache changed')
                onedrive_cache[1]()
            verify_written_copy(engine, source, target, expected_digest, info.st_size)
            if windows_data:
                copy_named_streams(source, target, streams, engine.check_cancel)
            engine.copy_metadata(source, target)
            if os.name == 'nt' and (needs_native_network_readback(source) or needs_native_network_readback(target)):
                from .windows_smb_times import apply
                apply(engine, source, target, info, expected_digest)
            saved['digest'] = expected_digest
    else:
        raise SafetyError(f'Unsupported file: {source}')
    if windows_data:
        verify_named_streams(source, streams, engine.check_cancel)
        if credited or not streams:
            verify_named_streams(target, streams, engine.check_cancel)
    if signature(source.lstat()) != current:
        raise SafetyError(f'Quelle während Kopie geändert / Source changed while copying: {source}')
    saved['source'] = current
    saved['complete'] = True
    store.checkpoint(job['id'], index, relative, saved)
    if onedrive_cache:
        onedrive_cache[0].unlink(missing_ok=True)
    if not stat.S_ISDIR(info.st_mode):
        if credited:
            engine.transfer_metrics['resume_files_checked'] += 1
        else:
            engine.transfer_metrics['files_done'] += 1
        engine.report_transfer('resuming' if credited else 'copying', source.name)
        if 'windows_download_progress' in job:
            save_download_progress(engine, job)


def sync_copied_file(engine, descriptor, target):
    for attempt in range(3):
        try:
            os.fsync(descriptor)
            return
        except OSError as error:
            transient = (error.errno in (errno.EAGAIN, errno.EBUSY, errno.EINTR, errno.ETIMEDOUT)
                         or getattr(error, 'winerror', None) in (121, 170, 1237))
            if os.name == 'nt' and transient and attempt < 2:
                mount = mount_identity(target)
                if mount and mount['filesystem'] == 'smb':
                    # Retry the same handle. Reopening by path could address a replacement file.
                    time.sleep(0.05 * (attempt + 1))
                    continue
            engine.unsupported_provider_feature(error, target,
                'NAS/Online: Server-Dauerhaftigkeit nicht bestätigt / Server durability not confirmed')
            return


def read_source_chunk(stream, size, path):
    try:
        return stream.read(size)
    except OSError as error:
        if os.name == 'nt' and error.errno == errno.EINVAL:
            from .provider_mounts import managed, mount_namespace_path, portable

            if managed(path) and not portable(path):
                raise OSError(error.errno,
                              'Lesen vom Online-Laufwerk fehlgeschlagen. Verbindung und Datei prüfen, dann Fortsetzen wählen. / '
                              'Reading from the online drive failed. Check the connection and file, then choose Resume.',
                              str(mount_namespace_path(path))) from error
        raise


def write_rest(engine, inp, fd, source, target, digest, *, read_path=None):
    read_path = source if read_path is None else read_path
    with os.fdopen(fd, 'wb') as out:
        try:
            while True:
                engine.check_cancel()
                try:
                    block = read_source_chunk(inp, 1024 * 1024, read_path)
                except OSError:
                    # A pause can arrive while the source read is blocked.
                    # Keep the requested pause if that read ends in an error.
                    if engine.pause.is_set():
                        engine.check_cancel()
                    raise
                engine.check_cancel()
                if not block:
                    break
                out.write(block)
                digest.update(block)
                engine.bytes_done += len(block)
                engine.progress(engine.bytes_done, source.name)
                engine.report_transfer('copying', source.name)
            engine.report_transfer('flushing', source.name)
        finally:
            out.flush()
            if not engine.cancel.is_set() or engine.pause.is_set():
                sync_copied_file(engine, out.fileno(), target)


def staging_for(job, root):
    stage = Path(root['staging'])
    if stage.parent != Path(job['directory']) or not stage.name.startswith('.OpenCommanderTransfer-'):
        raise SafetyError(f'Invalid copy staging: {stage}')
    if exists(stage) and (is_link(stage) or not native_path(stage).is_dir()):
        raise SafetyError(f'Copy staging changed: {stage}')
    return stage



def native_webdav_stage(path):
    if os.name != 'nt':
        return False
    if has_webdav_unc_root(path):
        return True
    from .windows_native import lexical_remote_location

    if not lexical_remote_location(path):
        return False
    from .operations import windows_smb_share

    share = windows_smb_share(path)
    return bool(share and has_webdav_unc_root(share))


def cleanup_completed_stage(job, root):
    if not root.get('staging') or root.get('backup'):
        return
    stage = native_path(staging_for(job, root))
    webdav = native_webdav_stage(stage)
    cleanup = stage.with_name(stage.name + '-cleanup')
    try:
        stage.rmdir()
    except FileNotFoundError:
        if webdav:
            if is_link(cleanup):
                raise SafetyError(f'Copy staging changed: {cleanup}') from None
            try:
                cleanup.rmdir()
            except FileNotFoundError:
                pass
        return
    except PermissionError as error:
        if os.name != 'nt' or getattr(error, 'winerror', None) != 5:
            raise
        # Sync clients can mark the otherwise empty Windows directory read-only.
        from .windows_native import remove_readonly_empty_directory
        remove_readonly_empty_directory(stage)
    except OSError as error:
        if not webdav or getattr(error, 'winerror', None) != 145:
            raise
        payload = stage / 'payload'
        entries = list(stage.iterdir())
        if root.get('smb_identity_tracked') and any(entry.name.startswith(SMB_RESERVATION_PREFIX) for entry in entries):
            raise SafetyError(
                'Ziel bereits übertragen. Alter WebDAV-Zwischenordner bleibt zur Prüfung erhalten. / '
                'Destination was already written. The old WebDAV staging folder was retained for inspection.\n'
                f'{stage}') from error
        # WebClient can keep listing the old payload after a successful MOVE.
        if entries != [payload] or exists(payload):
            raise
        rename_new(stage, cleanup)
        cleanup.rmdir()


def verify_source(engine, job, index, source, origin=None, *, allow_directory_time_drift=False):
    """Check source checkpoints and bytes before publication after a reconnect or source removal."""
    origin = origin or Path(job['roots'][index]['source'])
    source = native_path(source)
    saved = engine.transfers.file(job['id'], index, source.relative_to(native_path(origin)).as_posix())
    engine.check_cancel()
    info = source.lstat()
    current = signature(info)
    if not saved or not saved['complete'] or (current != saved['source'] and not (
            allow_directory_time_drift and provider_directory_time_drift(source, current, saved['source']))):
        raise SafetyError(f'Quelle seit Kopie geändert; bleibt erhalten / Changed source retained: {source}')
    if stat.S_ISDIR(info.st_mode):
        if sorted(child.name for child in source.iterdir()) != saved['children']:
            raise SafetyError(f'Quellordner geändert; bleibt erhalten / Changed source retained: {source}')
        for name in saved['children']:
            verify_source(engine, job, index, source / name, origin, allow_directory_time_drift=allow_directory_time_drift)
    elif stat.S_ISREG(info.st_mode) and digest_file(engine, source) != saved['digest']:
        raise SafetyError(f'Quellinhalt geändert; bleibt erhalten / Changed source retained: {source}')
    elif stat.S_ISLNK(info.st_mode) and os.readlink(source) != saved.get('link'):
        raise SafetyError(f'Quellverknüpfung geändert; bleibt erhalten / Changed source retained: {source}')
    if os.name == 'nt' and (stat.S_ISREG(info.st_mode) or stat.S_ISDIR(info.st_mode)):
        from .windows_native import verify_named_streams
        verify_named_streams(source, saved.get('windows_streams', {}), engine.check_cancel)


def remove_move_backup(engine, job, index, path, origin):
    engine.check_cancel()
    path = native_path(path)
    saved = engine.transfers.file(job['id'], index, path.relative_to(native_path(origin)).as_posix())
    info = path.lstat()
    if not saved or not saved['complete']:
        raise SafetyError(f'Unbekannte Quelldaten bleiben erhalten / Unrecognized source retained: {path}')
    if path.is_dir() and not path.is_symlink():
        if any(child.name not in saved['children'] for child in path.iterdir()):
            raise SafetyError(f'Neue Quelldaten bleiben erhalten / New source data retained: {path}')
        for child in sorted(path.iterdir()):
            remove_move_backup(engine, job, index, child, origin)
        engine.check_cancel()
        path.rmdir()
    else:
        verify_source(engine, job, index, path, origin)
        path.unlink()


def finish_move(engine, job, index, root, operation):
    source, target = Path(root['source']), Path(root['target'])
    resuming_cleanup = root['status'] == 'cleanup'
    if os.name == 'nt':
        from .windows_mounts import ensure_move_destination
        ensure_move_destination(target.parent)
    record = next(row for row in operation['records'] if row['destination'] == str(target))
    source_receipt = root.get('provider_source_receipt')
    if root['status'] == 'published':
        if record['snapshot'] is None:
            raise SafetyError('Ziel nicht verifizierbar; Quelle bleibt erhalten / Unverifiable target; source retained')
        dropbox_file = (os.name == 'nt' and root.get('provider_publication') and root['files'] == 1
                        and not job.get('has_directories')
                        and any(profile['kind'] == 'dropbox' and source.is_relative_to(Path(profile['root']))
                                for profile in job['profiles']))
        if dropbox_file:
            from .cloud_trash import _drive_history_main, mounted_move_file_receipt

            main = _drive_history_main(engine)
            source_receipt = mounted_move_file_receipt(main, source, engine.cancel)
            if source_receipt is None:
                raise SafetyError('Dropbox-Quelle nicht bestätigt / Dropbox source could not be verified')
        verify_source(engine, job, index, source)
        if os.name == 'nt':
            chained = engine.chained_move_source_proof(operation, source)
            if chained:
                root['chained_move_source'] = chained
        engine.check_cancel()
        if dropbox_file:
            # Bind the provider object on both sides of the byte check before renaming it.
            if mounted_move_file_receipt(main, source, engine.cancel, identity=source_receipt['identity']) != source_receipt:
                raise SafetyError('Dropbox-Quelle wurde geändert / Dropbox source changed')
            root['provider_source_receipt'] = source_receipt
        if (os.name == 'nt' and record.get('backup_digest') and record.get('backup_identity')
                and not job.get('has_directories') and root['files'] == 1):
            from .cloud_trash import _drive_history_main, mounted_move_file_receipt
            original = next((profile for profile in job['profiles']
                             if profile['kind'] in ('drive', 'dropbox', 'onedrive')
                             and source.is_relative_to(Path(profile['root']))), None)
            if original:
                receipt = mounted_move_file_receipt(_drive_history_main(engine), source, engine.cancel)
                if receipt is None:
                    raise SafetyError('Online-Quelle konnte nicht bestätigt werden / Cloud source could not be verified')
                proof = {'profile': original, 'receipt': receipt}
                if record.get('provider_local_replace', proof) != proof:
                    raise SafetyError('Online-Quelle geändert / Cloud source changed')
                with engine.history_lock:
                    record['provider_local_replace'] = proof
                    engine.save()
        engine.check_cancel()
        container = make_private_directory(source.parent, '.OpenCommanderMove-')
        root.update(status='source-moving', source_backup=str(container / source.name))
        engine.transfers.save(job)
        rename_new(source, container / source.name)
        root['status'] = 'cleanup'
        with engine.history_lock:
            record['kind'] = 'move'
            record['source_backup'] = root['source_backup']
            engine.save()
        engine.transfers.save(job)
    backup = Path(root['source_backup'])
    if backup.parent.parent != source.parent or not backup.parent.name.startswith('.OpenCommanderMove-') or backup.name != source.name or is_link(backup.parent):
        raise SafetyError('Ungültiger Verschiebe-Zwischenstand / Invalid move recovery path')
    # A restart must verify the only published original before continuing cleanup.
    if recorded_snapshot(record, target, engine.check_cancel) != record['snapshot'] or record['snapshot'] is None:
        raise SafetyError('Ziel geändert; Quellkopie bleibt erhalten / Changed target; source backup retained')
    engine.report_transfer('cleanup', source.name)
    if chained := root.get('chained_move_source'):
        engine.verify_chained_move_source(chained, backup)
        with engine.history_lock:
            record['chained_move_source'] = chained
            engine.save()
        return
    from .provider_mounts import managed, provider_mount, portable
    if (managed(source) or provider_mount(source) is not None) and not portable(source):
        # Keep the provider object, not just its bytes: recreating it during Undo
        # changes IDs (and can break provider links). The private recovery folder
        # follows the existing displaced-target retention policy.
        if local_replace := record.get('provider_local_replace'):
            from .cloud_trash import _drive_history_main, mounted_move_file_receipt
            expected = local_replace['receipt']
            if mounted_move_file_receipt(_drive_history_main(engine), backup, engine.cancel,
                                         identity=expected['identity']) != expected:
                raise SafetyError('Online-Original im Sicherungsordner geändert / Cloud recovery item changed')
            return
        if source_receipt:
            from .cloud_trash import _drive_history_main, mounted_move_file_receipt

            main = _drive_history_main(engine)
            binding = source_receipt['identity']
            if (mounted_move_file_receipt(main, backup, engine.cancel, identity=binding) != source_receipt
                    or mounted_move_file_receipt(main, source, engine.cancel, identity=binding, directory=None) is not None):
                raise SafetyError('Dropbox-Quellsicherung geändert oder Quellpfad belegt / Dropbox recovery changed or source occupied')
        else:
            if os.name == 'nt':
                from .windows_mounts import settle

                # Forget any stale VFS entries left by the move into this private directory.
                settle(backup)
            proof = safe_snapshot(backup, engine.check_cancel, ignore_inode=True)
            if proof is None:
                raise SafetyError('Quelloriginal nicht verifizierbar / Source recovery cannot be verified')
            if record.get('preserved_source_snapshot') not in (None, proof):
                raise SafetyError('Quelloriginal geändert / Source recovery changed')
        receipt = None
        if (os.name == 'nt' and len(job['roots']) == 1 and root['files'] == 1
                and not job.get('has_directories') and job['conflict'] == 'replace'
                and record['backup'] and {row['kind'] for row in job['profiles']} == {'drive', 'dropbox'}):
            from .cloud_trash import _drive_history_main, mounted_move_file_receipt
            main = _drive_history_main(engine)
            files = {'destination': target, 'backup': Path(record['backup'])}
            receipt = {key: mounted_move_file_receipt(main, path, engine.cancel) for key, path in files.items()}
            receipt['source_backup'] = source_receipt or mounted_move_file_receipt(main, backup, engine.cancel)
            if not all(receipt.values()):
                raise SafetyError('Online-Verschiebung noch nicht bestätigt / Cloud move could not be verified')
            if source_receipt and (receipt['destination'] != root['provider_publication']['target']
                                   or receipt['backup'] != root['provider_publication']['previous']):
                raise SafetyError('Online-Ziel oder frühere Version geändert / Cloud target or previous version changed')
        with engine.history_lock:
            if source_receipt:
                record['provider_source_receipt'] = source_receipt
            else:
                record['preserved_source_snapshot'] = proof
            if receipt is not None:
                record['provider_move_receipt'] = receipt
            engine.save()
        return
    retry_webdav = resuming_cleanup and native_webdav_stage(backup)
    retry_delays = iter((1, 2, 4, 8, 16))
    while True:
        if exists(backup):
            remove_move_backup(engine, job, index, backup, backup)
        try:
            if exists(backup.parent):
                native_path(backup.parent).rmdir()
            break
        except OSError as error:
            if not retry_webdav or getattr(error, 'winerror', None) != 145:
                raise
            # WebClient may hide a file after a failed DELETE even while its parent is still nonempty.
            if is_link(backup.parent) or any(item.name != backup.name for item in native_path(backup.parent).iterdir()):
                raise
            delay = next(retry_delays, None)
            if delay is None:
                raise SafetyError(
                    'Quellbereinigung steht noch aus. WebDAV-Verbindung erneut öffnen und fortsetzen. / '
                    'Source cleanup is still pending. Reopen the WebDAV connection and resume.') from error
            engine.cancel.wait(delay)
            engine.check_cancel()
            if is_link(backup.parent):
                raise SafetyError(f'Ungültiger Verschiebe-Zwischenstand / Invalid move recovery path: {backup}')
            if recorded_snapshot(record, target, engine.check_cancel) != record['snapshot']:
                raise SafetyError('Ziel geändert; Quellkopie bleibt erhalten / Changed target; source backup retained')
    with engine.history_lock:
        record.pop('source_backup', None)
        engine.save()


def archive_staging(engine, job, *, allow_missing=False):
    archive = job.get('archive')
    if archive:
        return _prepared_staging(engine, job, archive, '.OpenCommanderArchive-', allow_missing)


def drive_export_staging(engine, job, *, allow_missing=False):
    export = job.get('drive_export')
    if export:
        return _prepared_staging(engine, job, export, '.OpenCommanderDriveExport-', allow_missing)


def _prepared_staging(engine, job, record, prefix, allow_missing):
    parent = native_path(engine.state_dir)
    stage = native_path(Path(record['stage']))
    if stage.parent != parent or not stage.name.startswith(prefix) or is_link(stage):
        raise SafetyError('Ungültiger Export-Zwischenstand / Invalid prepared staging')
    if any(native_path(Path(path)).parent != stage for path in job['sources']):
        raise SafetyError('Ungültige Exportquellen / Invalid prepared sources')
    try:
        info = stage.lstat()
    except FileNotFoundError:
        if allow_missing:
            return None
        raise SafetyError('Export-Zwischenstand fehlt / Prepared staging is missing') from None
    if not stat.S_ISDIR(info.st_mode) or [info.st_dev, info.st_ino] != record['identity']:
        raise SafetyError('Export-Zwischenstand wurde geändert / Prepared staging changed')
    return stage


def destination_mount_matches(job):
    return all(mount_identity(guard['path']) == guard['mount']
               for guard in job['guards'] if guard['path'] == job['directory'])


def legacy_mapped_share(guard):
    mount = guard.get('mount') or {}
    root = mount.get('root', '')
    return (os.name == 'nt' and mount.get('filesystem') == 'smb'
            and len(root) == 3 and root[1:] == ':\\' and mount.get('device') == root.casefold())


def unbound_smb_message(path):
    return ('Ursprüngliche SMB-Freigabe im alten Auftrag nicht gespeichert. Neuen Auftrag anlegen. '
            'Vorhandenen Zwischenstand manuell prüfen. / Original SMB share was not recorded in this older job. '
            'Start a new transfer and inspect any existing partial copy manually: ' + str(path))


class SmbDestinationMissing(SafetyError):
    def __init__(self, path):
        super().__init__('Ursprüngliche SMB-Freigabe erneut verbinden und fortsetzen. / '
                         f'Reconnect the original SMB share and resume: {path}')


def cloud_download_mount(job):
    if os.name != 'nt' or job.get('archive') or not job.get('roots'):
        return {}
    destination = next((guard for guard in job['guards'] if guard['path'] == job['directory']), {})
    mount = destination.get('mount')
    if not mount or legacy_mapped_share(destination):
        return {}
    from .cloud_config import CLOUD_PROVIDERS

    for profile in job['profiles']:
        root = profile.get('root')
        if profile['kind'] in CLOUD_PROVIDERS and root and any(Path(source).is_relative_to(root)
                                                             for source in job['sources']):
            return mount
    return {}


def cloud_download_to_mapped_smb(job):
    if job.get('move'):
        return False
    mount = cloud_download_mount(job)
    return mount.get('filesystem') == 'smb' and len(mount.get('root', '')) == 3


def cloud_download_to_local_volume(job):
    mount = cloud_download_mount(job)
    return mount.get('filesystem', '').casefold() in ('ntfs', 'refs', 'exfat', 'fat', 'fat32')


def interrupted_local_cloud_move(job):
    return (job.get('move') and cloud_download_to_local_volume(job)
            and any(root['status'] in ('published', 'source-moving', 'cleanup') for root in job['roots']))


def missing_mapped_smb_destination(job):
    if os.name != 'nt':
        return False
    destination = next((guard for guard in job.get('guards', ()) if guard['path'] == job['directory']), {})
    mount = destination.get('mount') or {}
    return (mount.get('filesystem') == 'smb' and len(mount.get('root', '')) == 3
            and not legacy_mapped_share(destination) and mount_identity(job['directory']) is None)


def pause_for_missing_smb_destination(job, error=None):
    if not isinstance(error, SmbDestinationMissing):
        if not missing_mapped_smb_destination(job):
            return False
        error = SmbDestinationMissing(job['directory'])
    job.update(status='paused', manual_pause=True, waiting_for_smb_destination=True, error=str(error))
    return True


def pause_for_missing_rclone_destination(job):
    if os.name != 'nt':
        return False
    destination = next((guard for guard in job['guards'] if guard['path'] == job['directory']), {})
    if (destination.get('mount') or {}).get('filesystem') != 'fuse.rclone' or mount_identity(job['directory']) is not None:
        return False
    job.update(status='paused', manual_pause=True, waiting_for_rclone_destination=True,
               error=('Ursprüngliches Ziellaufwerk erneut verbinden und fortsetzen. / '
                      f'Reconnect the original destination drive and resume: {job["directory"]}'))
    return True


def check_destination_identity(job):
    if missing_mapped_smb_destination(job):
        raise SmbDestinationMissing(job['directory'])
    expected = job.get('destination_identity')
    if expected is None:
        return  # Older jobs only have the mount and staging checks they recorded.
    directory = job['directory']
    try:
        actual = directory_identity(directory)
    except OSError:
        actual = None
    if actual != expected:
        raise SafetyError('Zielordner fehlt oder wurde ersetzt. Ursprünglichen Zielordner wiederherstellen und fortsetzen. / '
                          'Destination folder is missing or was replaced. Restore the original folder and resume: '
                          + directory)


def check_dropbox_destination(engine, job, *, bind=False, cancel=None):
    expected = job.get('dropbox_destination_receipt')
    if expected is None and (not bind or os.name != 'nt' or job['roots'] is not None
                             or not any(profile.get('kind') == 'dropbox' for profile in job['profiles'])):
        return
    from .cloud_trash import _drive_history_main, mounted_move_file_receipt
    from .external_cloud import profile_at_path

    directory = Path(job['directory'])
    main = _drive_history_main(engine)
    location = profile_at_path(main, directory, {'dropbox'})
    direct_subfolder = location and location[1] and not location[0].get('external')
    if not direct_subfolder and expected is None:
        return
    cancel = engine.cancel if cancel is None else cancel
    actual = None
    if direct_subfolder:
        try:
            actual = mounted_move_file_receipt(main, directory, cancel, directory=True)
        except RuntimeError:
            if cancel.is_set():
                engine.check_cancel()
            raise
    if actual is None or (expected is not None and actual != expected):
        raise SafetyError('Dropbox-Zielordner wurde geändert. Ursprünglichen Ordner wiederherstellen und fortsetzen. / '
                          'Dropbox destination folder changed. Restore the original folder and resume: ' + str(directory))
    if expected is None:
        job['dropbox_destination_receipt'] = actual


def has_pending_discard(job):
    pending = job.get('discard_pending')
    if pending is True and 'Destination folder is missing or was replaced.' in (job.get('error') or ''):
        # Earlier builds could set the flag even though a replacement folder
        # prevented cancellation from being accepted on the original volume.
        return False
    return bool(pending)


def completed_provider_move(engine, job):
    roots = job.get('roots') or []
    if not job.get('move') or len(roots) != 1 or roots[0]['status'] not in ('cleanup', 'done'):
        return None
    operation = next((row for row in engine.history if row['id'] == job.get('operation')), None)
    if operation is None or operation['label'] != 'move' or len(operation['records']) != 1:
        return None
    record = operation['records'][0]
    root = roots[0]
    if (record['kind'] == 'move' and record.get('provider_move_receipt') and not record.get('reverted')
            and all(record.get(key) for key in ('snapshot', 'backup', 'source_backup'))
            and (record.get('preserved_source_snapshot') or record.get('provider_source_receipt'))
            and record['destination'] == root['target'] and record['source'] == root['source']
            and record['source_backup'] == root['source_backup'] and record['backup'] == root['backup']):
        return operation
    return None


def mount_completed_provider_move(engine, profiles):
    from .cloud_binding import require_profile_generation
    from .cloud_trash import _drive_history_main
    from .online_ui import mount_path, mount_profile

    main = _drive_history_main(engine)
    for required in profiles:
        profile = next((row for row in main.online_profiles if row['id'] == required['id']), None)
        if (profile is None or profile['kind'] != required['kind']
                or profile.get('remote_directory', '') != required['remote_directory']
                or str(mount_path(main.state_dir, profile['id'])) != required['root']):
            raise SafetyError('Gespeicherte Online-Verbindung wurde geändert / Saved connection changed')
        require_profile_generation(main, profile, required)
        mount_profile(main, profile, engine.cancel)
    return main


def confirm_completed_provider_move(engine, job, operation):
    from .cloud_trash import mounted_move_file_receipt

    job['discard_pending'] = 'provider-move-receipt'
    engine.transfers.save(job)
    main = mount_completed_provider_move(engine, job['profiles'])
    if any(mount_identity(guard['path']) != guard['mount'] for guard in job['guards']):
        raise SafetyError('Online-Laufwerk fehlt oder wurde ersetzt / Cloud mount missing or replaced')
    check_destination_identity(job)
    record = operation['records'][0]
    receipt = record['provider_move_receipt']
    files = {key: Path(record[key]) for key in ('source_backup', 'destination', 'backup')}
    for key, path in files.items():
        if mounted_move_file_receipt(main, path, engine.cancel, identity=receipt[key]['identity']) != receipt[key]:
            raise SafetyError('Online-Verschiebeobjekt wurde geändert / Completed cloud move item changed')
    if mounted_move_file_receipt(main, Path(record['source']), engine.cancel,
                                 identity=receipt['source_backup']['identity']) is not None:
        raise SafetyError('Quellpfad ist wieder belegt / Original path is occupied')
    progress = dict(job.get('progress') or {})
    unknown_size = not progress.get('bytes_total')
    progress.update(phase='complete', name=Path(record['source']).name,
                    files_done=1, files_total=1, unknown_size=unknown_size,
                    bytes_done=progress.get('bytes_total', 0), bytes_total=progress.get('bytes_total', 0))
    with engine.history_lock:
        operation.pop('paused', None)
        operation.pop('error', None)
        operation['provider_move_profiles'] = job['profiles']
        engine.save()
    engine.transfers.delete(job['id'])
    engine.metrics_report(progress)
    return {'recovered_provider_move': True}


def direct_cross_cloud_move(job):
    kinds = {entry['kind'] for entry in job.get('profiles', ())}
    return (os.name == 'nt' and job.get('move') and not job.get('drive_export')
            and not job.get('drive_replacement') and not job.get('drive_rename')
            and len(kinds) == 2 and kinds <= {'drive', 'dropbox', 'onedrive'})


def _dropbox_transfer_inventory(engine, job, target):
    from .provider_mounts import mount_namespace_path

    target = mount_namespace_path(target)
    required = next((row for row in job['profiles']
                     if row['kind'] == 'dropbox' and target.is_relative_to(Path(row['root']))), None)
    if required is None:
        return None

    from .cloud_binding import require_profile_generation
    from .cloud_trash import _drive_history_main, dropbox_destination_inventory
    from .external_cloud import profile_at_path

    main = _drive_history_main(engine)
    match = profile_at_path(main, target, {'dropbox'})
    if match is None or match[0].get('external'):
        return None
    profile, relative = match
    if profile['id'] != required['id']:
        raise SafetyError('Gespeicherte Dropbox-Verbindung wurde geändert / Saved Dropbox connection changed')

    def inventory():
        require_profile_generation(main, profile, required, for_transfer=True)
        return dropbox_destination_inventory(main, target, profile, relative, engine.cancel)

    return inventory


def onedrive_transfer_location(engine, job, target):
    from .provider_mounts import mount_namespace_path

    target = mount_namespace_path(target)
    if os.name != 'nt' or not any(row['kind'] == 'onedrive' and target.is_relative_to(Path(row['root']))
                                  for row in job['profiles']):
        return None
    from .cloud_trash import _drive_history_main, _read_section
    from .external_cloud import config_for, profile_at_path, remote_for

    main = _drive_history_main(engine)
    match = profile_at_path(main, target, {'onedrive'})
    if match is None or match[0].get('external'):
        return None
    profile, relative = match
    config = config_for(main, profile)
    section = _read_section(config, profile)
    if (section.get('region', 'global') != 'global' or section.get('root_folder_id')
            or section.get('tenant_url')):
        return None
    return main, profile, config, remote_for(profile, relative).partition(':')[2]


def onedrive_upload_target(engine, job, target):
    if os.name != 'nt' or job['conflict'] != 'keep' or job.get('move') or job.get('has_directories'):
        return None
    location = onedrive_transfer_location(engine, job, target)
    if location is not None:
        _, profile, config, relative = location
        return config, profile['id'], relative


def onedrive_upload_entropy(job, index):
    return f'OpenCommander/OneDrive/upload/v1/{job["id"]}/{index}/{job["roots"][index]["staging"]}'.encode()


def upload_onedrive_file(engine, job, index, source, target, current, saved):
    from .cloud_binding import require_profile_generation
    from .cloud_trash import _drive_history_main
    from .external_cloud import profile_at_path
    from .onedrive_recycle import file_version
    from .onedrive_upload import FRAGMENT, folder_for, run_upload
    from .windows_mounts import settle
    from .windows_native import file_change_time, verify_named_streams

    transfer = saved.get('onedrive_transfer')
    if transfer is None and (current[1] <= FRAGMENT or exists(target)):
        return False
    context = onedrive_upload_target(engine, job, target)
    if context is None:
        if transfer is not None:
            raise SafetyError('OneDrive-Uploadverbindung geändert / OneDrive upload connection changed')
        return False
    main = _drive_history_main(engine)
    match = profile_at_path(main, target, {'onedrive'})
    requirement = next(row for row in job['profiles'] if row['id'] == context[1])
    config, profile_id, relative = context
    save = lambda: engine.transfers.checkpoint(job['id'], index, '.', saved)

    with os.fdopen(open_regular(source, os.O_RDONLY), 'rb') as stream:
        changed = file_change_time(stream.fileno())

        def check():
            engine.check_cancel()
            check_source_identity(job, source)
            if (signature(native_path(source).lstat()) != current or file_change_time(stream.fileno()) != changed):
                raise SourceChangedSincePause(source)
            if profile_at_path(main, target, {'onedrive'}) != match:
                raise SafetyError('OneDrive-Uploadverbindung geändert / OneDrive upload connection changed')
            require_profile_generation(main, match[0], requirement, for_transfer=True)

        check()
        base = engine.bytes_done
        confirmed = transfer['session'].get('offset', 0) if transfer is not None else 0
        if type(confirmed) is not int or not 0 <= confirmed <= current[1]:
            raise SafetyError('Gespeicherter OneDrive-Fortschritt ungültig / Saved OneDrive progress is invalid')
        if confirmed:
            engine.bytes_done = base + confirmed
            engine.transfer_metrics['bytes_resumed'] += confirmed
            # Show the saved checkpoint even when a provider request fails
            # before the upload session can be queried.
            engine.report_transfer('copying', source.name)
        destination = folder_for(config, profile_id, relative)
        digest = hashlib.sha256()
        while True:
            engine.check_cancel()
            block = stream.read(1024 * 1024)
            if not block:
                break
            digest.update(block)
        check()
        expected = digest.hexdigest()
        if transfer is None:
            transfer = saved['onedrive_transfer'] = dict(digest=expected, change_time=changed, session={})
            save()
        elif transfer['digest'] != expected or transfer['change_time'] != changed:
            raise SourceChangedSincePause(source)
        first = True

        def progress(offset):
            nonlocal first
            engine.bytes_done = base + offset
            if first:
                engine.transfer_metrics['bytes_resumed'] += offset - confirmed
                first = False
            engine.report_transfer('copying', source.name)

        item_id = run_upload(stream, current[1], destination, onedrive_upload_entropy(job, index),
                             transfer['session'], save, check, progress)
        check()
        settle(target)
        proof = file_version(*context, engine.cancel)
        if proof[:2] != [destination[0], item_id] or proof[4] != current[1] or digest_file(engine, target) != expected:
            raise SafetyError('OneDrive-Zwischendatei konnte nicht bestätigt werden / Could not verify the OneDrive staging file')
        verify_named_streams(source, saved['windows_streams'], engine.check_cancel)
        engine.copy_metadata(source, target)
        check()
        saved.update(digest=expected, complete=True)
        save()
        engine.transfer_metrics['files_done'] += 1
        progress(current[1])
    return True


def discard_onedrive_upload(engine, job, index, stage, transfer):
    from .cloud_binding import require_profile_generation
    from .cloud_trash import _drive_history_main
    from .external_cloud import profile_at_path
    from .onedrive_recycle import publish_target_info
    from .onedrive_upload import cancel_upload
    from .windows_mounts import settle

    session = transfer['session']
    if not session:
        return
    target = stage / 'payload'
    context = onedrive_upload_target(engine, job, target)
    main = _drive_history_main(engine)
    match = profile_at_path(main, target, {'onedrive'})
    if context is None or match is None:
        raise SafetyError('Ursprünglichen OneDrive-Ort zum Abbrechen verbinden / Reconnect the original OneDrive destination to cancel')
    requirement = next(row for row in job['profiles'] if row['id'] == context[1])
    require_profile_generation(main, match[0], requirement, for_transfer=True)
    cancel_upload(session, onedrive_upload_entropy(job, index))
    item = publish_target_info(*context)
    if item is not None and (not session.get('item') or item.get('id') != session['item']):
        raise SafetyError('OneDrive-Zwischendatei konnte nicht bestätigt werden / Could not verify the OneDrive staging file')
    settle(target)
    if exists(stage) and any(entry.name != 'payload' for entry in native_path(stage).iterdir()):
        raise SafetyError('OneDrive-Zwischenordner wurde geändert / OneDrive staging folder changed')
    if item is None and exists(target):
        raise SafetyError('OneDrive-Bereinigung noch nicht bestätigt / OneDrive cleanup has not been confirmed')


def onedrive_copy_receipt(engine, job, root, target):
    from .onedrive_recycle import file_version

    context = onedrive_upload_target(engine, job, target)
    if context is None:
        raise SafetyError('OneDrive-Veröffentlichung konnte nicht geprüft werden / Could not verify OneDrive publication')
    config, profile_id, relative = context
    version = file_version(config, profile_id, relative, engine.cancel)
    published = root['onedrive_publication']
    if version[:2] != published[:2] or version[4] != published[4]:
        raise SafetyError('OneDrive-Veröffentlichung wurde geändert / OneDrive publication changed')
    profile = next(row for row in job['profiles'] if row['id'] == profile_id)
    return dict(profile=profile, version=version)


def onedrive_name_conflict(target):
    return SafetyError('OneDrive-Namenskonflikt: Am Ziel ist bereits eine Datei oder ein Ordner mit diesem Namen vorhanden. '
                       f'Das vorhandene Element bleibt erhalten / A OneDrive item with this name already exists: {target}')


def check_onedrive_upload_target(context, target, *, expected=None):
    from .onedrive_recycle import publish_target_info

    item = publish_target_info(*context)
    if item is None:
        return False
    if (expected is not None and item.get('id') == expected[1] and item.get('name') == target.name
            and item.get('size') == expected[4] and 'folder' not in item and 'remoteItem' not in item):
        return True
    raise onedrive_name_conflict(target)


def recover_onedrive_publication(engine, job, root, stage, target, upload):
    from .onedrive_recycle import file_version

    receipt = root['onedrive_publication']
    if upload is None:
        raise SafetyError('OneDrive-Veröffentlichung konnte nicht geprüft werden / Could not verify OneDrive publication')
    if check_onedrive_upload_target(upload, target, expected=receipt):
        from .windows_mounts import settle

        settle(target)
        settle(stage / 'payload')
        root['status'] = 'published'
    else:
        staging = onedrive_upload_target(engine, job, stage / 'payload')
        if staging is None or file_version(*staging, engine.cancel, include_times=True) != receipt:
            raise SafetyError('OneDrive-Zwischendatei konnte nicht bestätigt werden / Could not verify the OneDrive staging file')
        root['status'] = 'copying'
    engine.transfers.save(job)


def cloud_transfer(job):
    from .cloud_config import CLOUD_PROVIDERS

    return os.name == 'nt' and (
        any(profile['kind'] in CLOUD_PROVIDERS for profile in job.get('profiles', ()))
        or any((guard.get('mount') or {}).get('filesystem') == 'fuse.rclone'
               for guard in job.get('guards', ()))
    )


def interrupted_cloud_publication(job):
    roots = job.get('roots') or []
    return direct_cross_cloud_move(job) and len(roots) == 1 and roots[0]['status'] in ('publishing', 'published')


def cloud_publication(job):
    roots = job.get('roots') or []
    if len(roots) == 1 and roots[0]['status'] in ('publishing', 'published'):
        return roots[0].get('provider_publication')
    return None


def prepare_cloud_publication(engine, job, payload, target):
    if not direct_cross_cloud_move(job) or len(job['roots']) != 1:
        return None
    mode = native_path(payload).lstat().st_mode
    if is_link(payload) or not (stat.S_ISDIR(mode) or stat.S_ISREG(mode)):
        return None
    from .cloud_trash import _drive_history_main, mounted_move_file_receipt

    main = _drive_history_main(engine)
    proof = mounted_move_file_receipt(main, payload, engine.cancel, directory=stat.S_ISDIR(mode))
    if proof is None:
        raise SafetyError('Online-Zwischenstand nicht bestätigt / Cloud staging item could not be verified')
    previous = None
    if job['conflict'] == 'replace':
        previous = mounted_move_file_receipt(main, target, engine.cancel, identity=proof['identity'], directory=None)
    engine.check_cancel()
    return dict(target=proof, previous=previous)


def unfinished_cloud_replacement(engine, job, main, proof):
    from .cloud_trash import mounted_move_file_receipt

    root, = job['roots']
    target = Path(root['target'])
    if root['status'] != 'publishing' or not proof.get('previous') or target.parent != Path(job['directory']):
        return None
    stage = staging_for(job, root)
    payload, previous = stage / 'payload', stage / 'previous'
    binding = proof['target']['identity']
    if mounted_move_file_receipt(main, target, engine.cancel, identity=binding, directory=None) is not None:
        return None
    if mounted_move_file_receipt(main, previous, engine.cancel, identity=binding, directory=None) != proof['previous']:
        return None
    if mounted_move_file_receipt(main, payload, engine.cancel, identity=binding,
                                 directory=proof['target']['version'][1]) != proof['target']:
        return None
    return payload, target, previous


def resume_unfinished_cloud_replacement(engine, job, proof):
    from .cloud_trash import _drive_history_main

    main = _drive_history_main(engine)
    paths = unfinished_cloud_replacement(engine, job, main, proof)
    if paths is None:
        return False
    payload, target, previous = paths
    verifier = published_copy_verifier(engine, job['id'], 0, payload)
    fingerprint(payload, engine.check_cancel, ignore_inode=True, ftp_reconnect=True, verify_entry=verifier)
    verify_source(engine, job, 0, Path(job['roots'][0]['source']), allow_directory_time_drift=True)
    check_destination_identity(job)
    engine.check_cancel()
    # The original target is already retained. Only publish the verified staged item.
    rename_new(payload, target)
    job['roots'][0].update(status='published', backup=str(previous))
    engine.transfers.save(job)
    return True


def remember_cloud_history_routes(operation):
    # Undo consumes its recovery records. Preserve only the display paths so
    # the successful receipt can still be shown after those records are gone.
    operation['undo_history_records'] = [
        {key: record[key] for key in ('source', 'destination', 'kind')} for record in operation['records']
    ]


def confirm_cancelled_cloud_publication(engine, job, proof):
    from .cloud_trash import mounted_move_file_receipt

    # Keep the existing persisted marker so interrupted folder jobs survive an upgrade.
    job['discard_pending'] = 'provider-folder-publication'
    engine.transfers.save(job)
    recovery = engine.fork()  # The original worker may already carry the user's cancel signal.
    main = mount_completed_provider_move(recovery, job['profiles'])
    if any(mount_identity(guard['path']) != guard['mount'] for guard in job['guards']):
        raise SafetyError('Online-Laufwerk fehlt oder wurde ersetzt / Cloud mount missing or replaced')
    check_destination_identity(job)
    root, = job['roots']
    stage = staging_for(job, root)
    target = Path(root['target'])
    source = Path(root['source'])
    if target.parent != Path(job['directory']) or not exists(source):
        raise SafetyError('Online-Verschiebeauftrag geändert / Cloud move changed')
    previous = stage / 'previous' if proof['previous'] else None
    if unfinished_cloud_replacement(recovery, job, main, proof) is not None:
        job.pop('discard_pending', None)
        raise SafetyError('Vorgängerversion gesichert. Fortsetzen wählen, um die neue Kopie zu veröffentlichen. / '
                          'Previous version backed up. Choose Resume to publish the new copy.')

    def verify_publication():
        binding = proof['target']['identity']
        directory = proof['target']['version'][1]
        current = mounted_move_file_receipt(main, target, recovery.cancel, identity=binding, directory=None)
        if (current != proof['target']
                or (previous and mounted_move_file_receipt(main, previous, recovery.cancel,
                                                            identity=binding, directory=None) != proof['previous'])):
            raise SafetyError('Veröffentlichter Online-Ordner wurde geändert / Published cloud folder changed' if directory else
                              'Veröffentlichte Online-Datei wurde geändert / Published cloud file changed')

    verify_publication()
    verifier = published_copy_verifier(recovery, job['id'], 0, target)
    snapshot = fingerprint(target, recovery.check_cancel, ignore_inode=True, ftp_reconnect=True, verify_entry=verifier)
    verify_publication()
    record = dict(source=str(source), destination=str(target), kind='copy', snapshot=snapshot,
                  snapshot_version=9, backup=str(previous) if previous else None, reverted=False, publication=proof)
    with engine.history_lock:
        operation = next((row for row in engine.history if row['id'] == job.get('operation')), None)
        if operation is None:
            operation = dict(id=job.get('operation') or job['id'], time=job['created'])
            engine.history.append(operation)
            engine.history.sort(key=lambda row: row['time'])
        operation.update(label='copy', records=[record], provider_copy_profiles=job['profiles'])
        remember_cloud_history_routes(operation)
        operation.pop('paused', None)
        operation.pop('error', None)
        engine.save()
    engine.transfers.delete(job['id'])
    progress = dict(job.get('progress') or {})
    progress.update(phase='complete', name=target.name, files_done=root['files'], files_total=root['files'],
                    bytes_done=root['size'], bytes_total=root['size'])
    engine.metrics_report(progress)
    return {'recovered_provider_move': True, 'retained_copy': True}


def discard_cloud_staging(engine, job, stage, cancel):
    from .cloud_binding import require_profile_generation
    from .cloud_trash import _drive_history_main, mounted_move_file_receipt
    from .external_cloud import profile_at_path
    from .windows_mounts import settle

    main = _drive_history_main(engine)
    location = profile_at_path(main, stage, {'drive', 'dropbox'})
    required = next((item for item in job['profiles'] if stage.is_relative_to(Path(item['root']))), None)
    if (location is None or required is None or location[0].get('external')
            or location[0]['id'] != required['id']
            or location[0].get('remote_directory', '') != required.get('remote_directory', '')):
        raise SafetyError('Ursprünglichen Online-Ort für Bereinigung verbinden / Reconnect the original cloud destination to clean up')
    require_profile_generation(main, location[0], required, for_transfer=True)
    receipt = mounted_move_file_receipt(main, stage, cancel, directory=True)
    if receipt is None:
        return  # The provider confirmed that the private directory is already gone.
    settle(stage)
    if not exists(stage) or is_link(stage):
        raise SafetyError('Zwischenordner noch nicht sichtbar. Bereinigung fortsetzen. / '
                          'Staging folder is not yet visible. Continue cleanup.')
    if mounted_move_file_receipt(main, stage, cancel, identity=receipt['identity'], directory=True) != receipt:
        raise SafetyError('Cloud-Zwischenordner geändert / Cloud staging folder changed')
    shutil.rmtree(native_path(stage))
    if mounted_move_file_receipt(main, stage, cancel, identity=receipt['identity'], directory=True) is not None:
        raise SafetyError('Cloud-Bereinigung noch nicht bestätigt / Cloud cleanup has not been confirmed')


def confirm_published_download(engine, job, index, root, stage, cancel, *, smb):
    """Verify the already published data before retaining it after cancellation."""
    recovery = engine.fork()
    recovery.cancel = engine.cancel if cancel is None else cancel
    target = Path(root['target'])
    if target.parent != Path(job['directory']):
        raise SafetyError('Invalid copy destination')
    if root.get('backup') and Path(root['backup']) != stage / 'previous':
        raise SafetyError('Invalid replacement backup')
    operation = next((row for row in engine.history if row['id'] == job.get('operation')), None)
    if operation is None:
        operation_id = job.get('operation') or job['id']
        operation = dict(id=operation_id, label='copy', time=job['created'], records=[], paused=True)
        job['operation'] = operation_id
        engine.transfers.save(job)
        with engine.history_lock:
            engine.history.append(operation)
            engine.history.sort(key=lambda row: row['time'])
    record = next((row for row in operation['records'] if row['destination'] == str(target)), None)
    if record and record['snapshot']:
        if record.get('backup') != root.get('backup'):
            raise SafetyError('Invalid replacement backup')
        if recorded_snapshot(record, target, recovery.check_cancel) != record['snapshot']:
            raise SafetyError('Veröffentlichte Datei hat sich geändert / Published copy changed: ' + str(target))
    else:
        checkpoints = engine.transfers.checkpoints(job['id'], index)
        streams = {} if any(saved.get('windows_streams') for saved in checkpoints.values()) else None
        verify = published_copy_verifier(recovery, job['id'], index, target, smb_streams=streams, check_smb_identity=smb)
        recovery.record(operation, Path(root['source']), target, 'copy', root.get('backup'), cancellable=True,
                        refresh=record, verify_entry=verify, windows_streams=streams)
    return operation


def recover_local_cloud_move(engine, job, root, operation, record, cancel):
    from .cloud_trash import mounted_move_file_receipt
    from .operations import undo_backup_proof

    saved = record.get('provider_local_replace') or job['local_move_recovery']
    source, target, cloud_backup = (Path(root[key]) for key in ('source', 'target', 'source_backup'))
    stage = staging_for(job, root)
    if (target.parent != Path(job['directory']) or str(target) != record['destination']
            or str(source) != record['source'] or record.get('backup') != str(stage / 'previous')
            or record['backup'] != root.get('backup') or cloud_backup.parent.parent != source.parent
            or not cloud_backup.parent.name.startswith('.OpenCommanderMove-') or cloud_backup.name != source.name
            or record.get('source_backup') not in (None, str(cloud_backup))):
        raise SafetyError('Ungültiger Verschiebe-Zwischenstand / Invalid move recovery path')
    recovery = engine.fork()
    recovery.cancel = engine.cancel if cancel is None else cancel
    if not destination_mount_matches(job):
        raise SafetyError('Ziellaufwerk fehlt oder wurde ersetzt / Destination drive missing or replaced')
    check_destination_identity(job)
    if recorded_snapshot(record, target, recovery.check_cancel) != record['snapshot']:
        raise SafetyError('Veröffentlichte Datei hat sich geändert / Published copy changed: ' + str(target))
    backup = Path(record['backup'])
    if undo_backup_proof(backup, recovery.check_cancel) != {
            'digest': record['backup_digest'], 'identity': record['backup_identity']}:
        raise SafetyError('Lokale Sicherung hat sich geändert / Local replacement backup changed: ' + str(backup))
    main = mount_completed_provider_move(recovery, [saved['profile']])
    expected = saved['receipt']
    original = mounted_move_file_receipt(main, source, recovery.cancel, identity=expected['identity'])
    retained = mounted_move_file_receipt(main, cloud_backup, recovery.cancel, identity=expected['identity'])
    still_a_copy = original == expected and retained is None
    moved = original is None and retained == expected
    if not (still_a_copy or moved):
        raise SafetyError('Cloud-Original nicht eindeutig zugeordnet / Cannot verify the original cloud file')
    recovery.check_cancel()
    if still_a_copy and 'local_move_recovery' not in job:
        # Keep the provider proof if history is saved before the queue entry is removed.
        job['local_move_recovery'] = saved
        engine.transfers.save(job)
    with engine.history_lock:
        if still_a_copy:
            operation['label'] = record['kind'] = 'copy'
            record.pop('provider_local_replace', None)
            record.pop('source_backup', None)
        else:
            record.update(kind='move', source_backup=str(cloud_backup))
        operation.pop('paused', None)
        operation.pop('error', None)
        engine.save()
    engine.transfers.delete(job['id'])
    total = root['size']
    engine.metrics_report(dict(phase='complete', name='', bytes_done=total, bytes_total=total,
                               files_done=1, files_total=1, has_directories=False, provider_directory=False))
    return {'recovered_provider_move': True, 'retained_copy': still_a_copy}


def discard(engine, identifier, *, cancel=None):
    job = engine.transfers.get(identifier)
    if job is None:
        return
    from .cloud_listing import CloudError
    from .provider_mounts import rclone_mount

    directory = Path(job['directory'])
    cloud_staging = (cloud_copy_directory(job, directory) and rclone_mount(directory) is not None
                     and any(root.get('staging') and root['status'] == 'copying' for root in job.get('roots') or ()))
    try:
        roots = job.get('roots') or ()
        published = any(root['status'] == 'published' for root in roots)
        smb_download = published and cloud_download_to_mapped_smb(job)
        local_download = (published and cloud_download_to_local_volume(job)
                          and (not job.get('move') or len(roots) == 1))
        local_move = len(roots) == 1 and interrupted_local_cloud_move(job)
        if smb_download or local_download or local_move:
            job['discard_pending'] = 'smb-cloud-publication' if smb_download else 'local-cloud-publication'
            engine.transfers.save(job)
            with engine.history_lock:
                operation = next((row for row in engine.history if row['id'] == job.get('operation')), None)
                if operation is not None and not operation.get('paused'):
                    operation['paused'] = True
                    engine.save()
        check_dropbox_destination(engine, job, cancel=cancel)
        if cloud_staging:
            job.setdefault('discard_pending', 'cloud-staging')
            engine.transfers.save(job)
        return _discard(engine, job, cancel=cancel)
    except SmbDestinationMissing:
        job.setdefault('discard_pending', 'mount')
        job.pop('waiting_for_smb_destination', None)
        message = ('Ziellaufwerk zum Entfernen des Zwischenstands verbinden / '
                   'Reconnect destination to discard partial copy')
        job.update(status='blocked', error=message)
        engine.transfers.save(job)
        raise SafetyError(message) from None
    except Exception as error:
        # UNC mount identity is derived from the path. It can still match after WebClient loses the server.
        if (isinstance(error, OSError) and getattr(error, 'winerror', None) == 53
                and native_webdav_stage(directory)
                and any(root.get('staging') and root['status'] != 'done' for root in job.get('roots') or ())):
            job.setdefault('discard_pending', 'mount')
            message = ('Ziellaufwerk zum Entfernen des Zwischenstands verbinden / '
                       'Reconnect destination to discard partial copy')
            job.update(status='blocked', error=message)
            engine.transfers.save(job)
            raise SafetyError(message) from error
        if cloud_staging and isinstance(error, CloudError) and error.retryable:
            # An unavailable provider is different from a proven replacement folder.
            job.setdefault('discard_pending', 'cloud-staging')
        if has_pending_discard(job) or not pause_for_missing_smb_destination(job, error):
            job.pop('waiting_for_smb_destination', None)
            job.update(status='blocked', error=str(error))
        engine.transfers.save(job)
        raise


def _discard(engine, job, *, cancel=None):
    roots = job.get('roots') or ()
    if (len(roots) == 1 and roots[0]['status'] in ('source-moving', 'cleanup')
            and interrupted_local_cloud_move(job)):
        operation = next((row for row in engine.history if row['id'] == job.get('operation')), None)
        if (operation and (operation['label'] == 'move' or job.get('local_move_recovery'))
                and len(operation['records']) == 1):
            record, = operation['records']
            if ((record.get('provider_local_replace') or job.get('local_move_recovery'))
                    and all(record.get(key) for key in ('snapshot', 'backup_digest', 'backup_identity'))):
                return recover_local_cloud_move(engine, job, roots[0], operation, record, cancel)
    completed = completed_provider_move(engine, job)
    if completed is not None:
        return confirm_completed_provider_move(engine, job, completed)
    publication = cloud_publication(job)
    if publication is not None:
        return confirm_cancelled_cloud_publication(engine, job, publication)
    if interrupted_cloud_publication(job):
        job['discard_pending'] = 'provider-folder-publication'
    if job.get('discard_pending') in ('provider-move-receipt', 'provider-folder-publication'):
        raise SafetyError('Online-Verschiebebeleg nicht verfügbar. Quelle und Ziel beim Anbieter prüfen. / '
                          'Cloud move receipt unavailable. Check the source and destination with the provider.')
    if job.get('drive_replacement'):
        from .cloud_trash import discard_drive_replacement
        discard_drive_replacement(engine, job)
        engine.transfers.delete(job['id'])
        return
    if (job.get('drive_export') or {}).get('native_move'):
        from .cloud_trash import discard_drive_export_move
        discard_drive_export_move(engine, job)
    if any(root.get('staging') for root in job.get('roots') or []):
        if any(guard['path'] == job['directory'] and legacy_mapped_share(guard) for guard in job['guards']):
            raise SafetyError(unbound_smb_message(job['directory']))
        if not destination_mount_matches(job):
            if missing_mapped_smb_destination(job):
                raise SmbDestinationMissing(job['directory'])
            job.setdefault('discard_pending', 'mount')
            raise SafetyError('Ziellaufwerk zum Entfernen des Zwischenstands verbinden / Reconnect destination to discard partial copy')
        check_destination_identity(job)
    retained = None
    for index, root in enumerate(job.get('roots') or []):
        if not root.get('staging') or root['status'] == 'done':
            continue
        stage = staging_for(job, root)
        pending = job.get('discard_pending')
        if pending in ('smb-cloud-publication', 'local-cloud-publication') and root['status'] == 'published':
            retained = confirm_published_download(engine, job, index, root, stage, cancel,
                                                  smb=pending == 'smb-cloud-publication')
        elif root['status'] in ('published', 'renamed'):
            operation = next((row for row in engine.history if row['id'] == job.get('operation')), None)
            if operation is None:
                operation = engine.begin('copy')
            if not any(record['destination'] == root['target'] for record in operation['records']):
                # Cancellation must not spend hours hashing an already published
                # folder. Retain its history, but never allow unverified undo.
                with engine.history_lock:
                    operation['records'].append(dict(source=root['source'], destination=root['target'],
                        kind='move' if root['status'] == 'renamed' else 'copy', backup=root.get('backup'), snapshot=None, reverted=False))
                    engine.save()
        # Displaced originals and ambiguous publication are retained for recovery.
        if root['status'] in ('publishing', 'renaming', 'source-moving'):
            job.pop('discard_pending', None)
            raise SafetyError(f'Unterbrochene Veröffentlichung prüfen / Inspect interrupted publication: {root["target"]}\n{stage}')
        if root['status'] == 'cleanup':
            job.pop('discard_pending', None)
            raise SafetyError('Verschobene Daten sind am Ziel; Quellbereinigung bleibt gespeichert. Fortsetzen zum Abschließen. / Move cleanup saved; resume to finish')
        if exists(stage / 'previous'):
            continue
        saved_copy = engine.transfers.file(job['id'], index, '.') if root['status'] == 'copying' else None
        if saved_copy and saved_copy.get('onedrive_transfer'):
            discard_onedrive_upload(engine, job, index, stage, saved_copy['onedrive_transfer'])
        if job.get('discard_pending') == 'cloud-staging' and root['status'] == 'copying':
            discard_cloud_staging(engine, job, stage, engine.cancel if cancel is None else cancel)
        elif exists(stage):
            shutil.rmtree(native_path(stage))
    stage = (archive_staging(engine, job, allow_missing=True)
             or drive_export_staging(engine, job, allow_missing=True))
    if stage is not None:
        shutil.rmtree(stage)
    cleanup_onedrive_cache(engine, job)
    if retained is not None:
        with engine.history_lock:
            if job.get('move') and job.get('discard_pending') == 'local-cloud-publication':
                # A published local file is only a copy until recovery of the cloud source begins.
                retained['label'] = 'copy'
                retained['records'][0].pop('provider_local_replace', None)
            retained.pop('paused', None)
            retained.pop('error', None)
            engine.save()
    engine.transfers.delete(job['id'])
    if retained is not None:
        roots = [root for root in job['roots'] if root['status'] in ('published', 'done')]
        size = sum(root['size'] for root in roots)
        files = sum(root['files'] for root in roots)
        directories = job.get('has_directories', files > 1)
        engine.metrics_report(dict(phase='complete', name='', bytes_done=size, bytes_total=size,
                                   files_done=files, files_total=files, has_directories=directories,
                                   provider_directory=directories))
        return {'retained_copy': True}


def check_source_identity(job, source):
    expected = job.get('source_identities', {}).get(str(source))
    if expected is None:
        return
    try:
        unchanged = source_identity(source) == expected
    except FileNotFoundError as error:
        raise SafetyError('Quelldatei oder Quellordner fehlt. Original wiederherstellen und fortsetzen / '
                          f'Source file or folder is missing. Restore the original and resume: {source}') from error
    if not unchanged:
        raise SafetyError('Die Quelldatei oder der Quellordner wurde ersetzt. Original wiederherstellen und fortsetzen / '
                          f'Source file or folder was replaced. Restore the original and resume: {source}')


def finalize_saved_cloud_receipt(engine, job):
    """Commit a verified transfer locally, without reopening its provider."""
    receipt = job['completion_receipt']
    identifier = job['id']
    if (receipt.get('id') != job.get('operation') or receipt.get('transfer_id') != identifier
            or not job.get('roots') or any(root['status'] != 'done' for root in job['roots'])
            or not receipt.get('records')):
        raise SafetyError('Gespeicherter Abschlussbeleg ungültig / Invalid saved completion receipt')
    with engine.history_lock:
        operation = next((row for row in engine.history if row['id'] == receipt['id']), None)
        if operation is None or operation.get('transfer_id') != identifier or operation.get('paused'):
            if operation is None:
                position = len(engine.history)
                engine.history.append(dict(receipt))
            else:
                position = engine.history.index(operation)
                engine.history[position] = dict(receipt)
            try:
                engine.save()
            except Exception:
                if operation is None:
                    engine.history.pop(position)
                else:
                    engine.history[position] = operation
                raise
        engine.transfers.delete(identifier)
    engine.report_transfer('complete')
    return receipt


def transfer(engine, identifier):
    store = engine.transfers
    job = store.get(identifier)
    if job is None:
        return
    if 'completion_receipt' in job:
        return finalize_saved_cloud_receipt(engine, job)
    if completed_provider_move(engine, job) is not None:
        return discard(engine, identifier)
    if has_pending_discard(job):
        recovered = discard(engine, identifier)
        if recovered is not None:
            return recovered
        raise Cancelled('Abgebrochen / Cancelled')
    job.pop('discard_pending', None)
    job.pop('waiting_for_smb_destination', None)
    job.pop('waiting_for_rclone_destination', None)
    operation = None
    history_finalization_attempted = False
    storage_failed = False
    keep_saved_progress = False
    started = time.monotonic()
    move = job.get('move', False)
    try:
        engine.check_cancel()
        for guard in job['guards']:
            actual_mount = mount_identity(guard['path'])
            expected_mount = guard.get('mount') or {}
            if (os.name == 'nt' and expected_mount.get('filesystem') == 'fuse.rclone'
                    and (actual_mount or {}).get('root') != expected_mount.get('root')):
                # Resume can arrive before the next Windows integration scan.
                from .windows_mounts import register_mounts_for_paths
                register_mounts_for_paths([guard['path']])
                engine.check_cancel()
                actual_mount = mount_identity(guard['path'])
            if actual_mount != guard['mount']:
                if legacy_mapped_share(guard):
                    raise SafetyError(unbound_smb_message(guard['path']))
                if expected_mount.get('filesystem') == 'fuse.rclone' and (not actual_mount or actual_mount.get('root') != expected_mount.get('root')):
                    raise SafetyError('Online-Laufwerk nicht verbunden. Wieder verbinden und danach Fortsetzen wählen; '
                                      'der Kopierstand bleibt gespeichert. / Reconnect the online drive, then resume; saved progress is retained: ' + guard['path'])
                if expected_mount.get('filesystem') == 'smb' and len(expected_mount.get('root', '')) == 3:
                    if guard['path'] in job['sources']:
                        if actual_mount is None:
                            raise SafetyError('SMB-Quelle nicht erreichbar. Ursprüngliche SMB-Freigabe erneut verbinden und fortsetzen. / '
                                              f'SMB source unavailable. Reconnect the original SMB share and resume: {guard["path"]}')
                        raise SafetyError('Am Quellpfad ist eine andere SMB-Freigabe verbunden. Ursprüngliche Freigabe erneut verbinden und fortsetzen. / '
                                          f'A different SMB source is connected. Reconnect the original SMB share and resume: {guard["path"]}')
                    raise SafetyError('Netzlaufwerk fehlt oder wurde ersetzt. Ursprüngliche SMB-Freigabe erneut verbinden und fortsetzen. / '
                                      f'Drive missing or replaced. Reconnect the original SMB share and resume: {guard["path"]}')
                if os.name == 'nt' and len(expected_mount.get('root', '')) == 3 and expected_mount.get('filesystem') != 'fuse.rclone':
                    if actual_mount is None:
                        raise SafetyError('Laufwerk fehlt oder ist nicht erreichbar. Ursprünglichen Datenträger verbinden und fortsetzen. / '
                                          f'Drive missing or unavailable. Reconnect the original drive and resume: {guard["path"]}')
                    raise SafetyError('Am Laufwerkspfad ist ein anderer Datenträger verbunden. Ursprünglichen Datenträger verbinden und fortsetzen. / '
                                      f'A different drive is connected at this path. Reconnect the original drive and resume: {guard["path"]}')
                raise SafetyError(f'Laufwerk fehlt oder wurde ersetzt / Drive missing or replaced: {guard["path"]}')
        roots = job.get('roots')
        if roots is None:
            for source in job['sources']:
                check_source_identity(job, source)
        else:
            for root in roots:
                if root['status'] in ('pending', 'copying', 'publishing', 'published'):
                    check_source_identity(job, root['source'])
        check_destination_identity(job)
        check_dropbox_destination(engine, job, bind=True)
        directory = Path(job['directory'])
        archive = job.get('archive')
        if archive:
            from .windows_mounts import ftp_mount_identity
            if ftp_mount_identity(directory) != archive['request']['ftp']:
                raise SafetyError('Gespeicherte FTP-Verbindung wurde geändert / Saved FTP connection changed')
        allow_missing = bool(roots) and all(row['status'] == 'done' for row in roots)
        prepared_stage = (archive_staging(engine, job, allow_missing=allow_missing)
                          or drive_export_staging(engine, job, allow_missing=allow_missing))
        if not native_path(directory).is_dir():
            raise NotADirectoryError(str(directory))
        if canonical_path(directory) == canonical_path(engine.state_dir) or canonical_path(engine.state_dir) in canonical_path(directory).parents:
            raise SafetyError('The recovery profile cannot be a destination')
        if os.name == 'nt':
            from .windows_mounts import ensure_move_destination, writeback_cache_enabled
            if move and any(Path(source).parent != directory for source in job['sources']):
                ensure_move_destination(directory)
            elif not move and not job.get('provider_sync_unverified') and writeback_cache_enabled(directory):
                job['provider_sync_unverified'] = True
        sources = (selected_roots(job['sources']) if job['roots'] is None
                   else [Path(root['source']) for root in job['roots'] if root['status'] != 'done'])
        validate_transfer_paths(sources, directory)
        # Stream a new native directory into private staging. Its exact totals
        # come from completed writes. After interruption use the regular planner
        # before crediting any saved file, even if the first run never counted it.
        if job.get('counting_during_copy') and job['roots']:
            size, files = engine.plan_transfer(sources)[sources[0]]
            job['roots'][0].update(size=size, files=files)
            job.pop('counting_during_copy')
            store.save(job)
        if job['roots'] is None:
            if move:
                engine.protect_state(sources)
            stream = (os.name == 'nt' and job.get('early_folder_copy') and len(sources) == 1
                      and not job.get('provider_sync_unverified')
                      and (mount_identity(sources[0]) or {}).get('filesystem', '').casefold() in ('ntfs', 'exfat')
                      and stat.S_ISDIR(native_path(sources[0]).lstat().st_mode))
            if stream:
                totals = {sources[0]: (0, 0)}
                job.update(has_directories=True, counting_during_copy=True)
                engine.transfer_metrics = None
            elif job.get('legacy_totals') is not None:
                totals = {sources[0]: tuple(job['legacy_totals'])}
            else:
                totals = engine.plan_transfer(sources)
            if engine.transfer_metrics is not None and job.get('legacy_totals') is None:
                job['has_directories'] = engine.transfer_metrics['has_directories']
            job['roots'] = [dict(source=str(source), status='pending', size=totals[source][0], files=totals[source][1]) for source in sources]
            store.save(job)
        operation = next((row for row in engine.history if row['id'] == job.get('operation')), None)
        if operation is None:
            operation = engine.begin('extract' if archive else 'move' if move else 'copy')
            if archive:
                operation['inputs'] = [archive['request']['source']]
            elif job.get('drive_export'):
                operation['inputs'] = [job['drive_export']['selection']['path']]
            job['operation'] = operation['id']
        else:
            engine.bytes_done = 0
            engine.compatibility_warnings.clear()
            with engine.history_lock:
                operation.pop('paused', None)
                operation.pop('error', None)
        if cloud_transfer(job) or cloud_download_to_mapped_smb(job) or cloud_download_to_local_volume(job):
            with engine.history_lock:
                operation['paused'] = True
        if job.get('provider_sync_unverified'):
            with engine.history_lock:
                operation.update(provider_sync_unverified=True, transfer_id=identifier)
        from .provider_mounts import managed, provider_mount

        has_directories = job.get('has_directories', any(root['files'] > 1 for root in job['roots']))
        provider_directory = has_directories and any(
            managed(path) or provider_mount(path) is not None for path in (directory, *sources))
        if (os.name == 'nt' and not move and not job.get('provider_sync_unverified')
                and (job.get('drive_copy_selections') or job.get('dropbox_source_selections'))
                and not (managed(directory) or provider_mount(directory) is not None)):
            job.setdefault('windows_download_progress', {})
        engine.transfer_metrics = dict(phase='copying', name='', bytes_done=0,
            bytes_resumed=0, files_resumed=0,
            has_directories=has_directories, provider_directory=provider_directory,
            counting_during_copy=job.get('counting_during_copy', False),
            bytes_total=sum(root['size'] for root in job['roots']),
            files_total=sum(root['files'] for root in job['roots']), files_done=0,
            verify_bytes_checked=0, verify_files_checked=0,
            resume_files_total=0, resume_files_checked=0,
            resume_bytes_total=0, resume_bytes_checked=0)
        completed = store.completed_totals(identifier)
        credited_roots = set()
        for index, root in enumerate(job['roots']):
            if root['status'] in ('done', 'renamed', 'cleanup'):
                size, files = root['size'], root['files']
                credited_roots.add(index)
                if root['status'] == 'done' and provider_directory:
                    engine.transfer_metrics['verify_bytes_checked'] += size
                    engine.transfer_metrics['verify_files_checked'] += files
            elif root['status'] in ('copying', 'publishing', 'published'):
                size, files = completed.get(index, (0, 0))
                engine.transfer_metrics['resume_files_total'] += files
                engine.transfer_metrics['resume_bytes_total'] += size
            else:
                size = files = 0
            engine.bytes_done += size
            engine.transfer_metrics['files_done'] += files
        initially_credited_bytes = engine.bytes_done
        engine.transfer_metrics['bytes_resumed'] = initially_credited_bytes
        engine.transfer_metrics['files_resumed'] = engine.transfer_metrics['files_done']
        if job.get('error'):
            job['last_error'] = job['error']
        engine.report_transfer('resuming' if engine.transfer_metrics['resume_files_total'] else 'copying')
        job.update(status='running', error=None, manual_pause=False)
        job.pop('smb_identity_missing_path', None)
        store.save(job)
        for index, root in enumerate(job['roots']):
            engine.check_cancel()
            check_destination_identity(job)
            source = Path(root['source'])
            if root['status'] == 'done':
                cleanup_completed_stage(job, root)
                continue
            if root['status'] in ('pending', 'copying', 'publishing', 'published'):
                check_source_identity(job, source)
            if root['status'] == 'publishing' and root.get('provider_publication'):
                resume_unfinished_cloud_replacement(engine, job, root['provider_publication'])
            if root['status'] == 'publishing' and root.get('onedrive_publication'):
                target = Path(root['target'])
                if target.parent != directory:
                    raise SafetyError('Invalid copy destination')
                recover_onedrive_publication(engine, job, root, staging_for(job, root), target,
                                             onedrive_upload_target(engine, job, target))
            if root['status'] == 'publishing':
                # A rejected no-replace rename leaves the complete payload in
                # staging. Retry only this unambiguous, unpublished case. The
                # normal copy path verifies completed checkpoints without writes.
                stage = staging_for(job, root)
                if (not exists(Path(root['target'])) and exists(stage / 'payload') and
                        not exists(stage / 'previous') and not root.get('backup')):
                    root['status'] = 'copying'
                    store.save(job)
            if root['status'] in ('publishing', 'renaming', 'source-moving'):
                raise SafetyError(f'Unterbrochene Veröffentlichung prüfen / Inspect interrupted publication: {root["target"]}\n{root["staging"]}')
            if root['status'] == 'pending':
                preferred = directory / source.name
                if move and source == preferred:
                    root['status'] = 'done'
                    engine.bytes_done += root['size']
                    engine.transfer_metrics['files_done'] += root['files']
                    store.save(job)
                    continue
                target = unique_path(directory, source.name) if job['conflict'] == 'keep' or source == preferred else preferred
                if job.get('legacy_staging'):
                    stage = Path(job['legacy_staging'])
                    if stage.parent != directory or not stage.name.startswith('.OpenCommanderTransfer-') or is_link(stage) or not native_path(stage).is_dir():
                        raise SafetyError('Invalid legacy copy staging')
                    if exists(stage / 'previous') or not exists(stage / 'payload') or is_link(stage / 'payload'):
                        raise SafetyError('Legacy staging requires inspection; original or payload not identifiable')
                elif cloud_copy_directory(job, directory):
                    state = root.setdefault('cloud_mkdir', {})
                    stage = directory / reserve_cloud_mkdir(state, '.OpenCommanderTransfer-')
                    store.save(job)
                    native_path(stage).mkdir(mode=0o700)
                    state.pop('name')
                else:
                    stage = make_private_directory(directory, '.OpenCommanderTransfer-')
                    if is_windows_smb_partial(stage):
                        root['smb_identity_tracked'] = True
                root.update(status='copying', staging=str(stage), target=str(target))
                store.save(job)
                if move and not exists(target):
                    root['status'] = 'renaming'
                    store.save(job)
                    try:
                        rename_new(source, target)
                    except OSError as error:
                        if error.errno not in (errno.EXDEV, errno.EOPNOTSUPP, errno.ENOSYS):
                            raise
                        root['status'] = 'copying'
                    else:
                        root['status'] = 'renamed'
                    store.save(job)
            stage = staging_for(job, root)
            target = Path(root['target'])
            if target.parent != directory:
                raise SafetyError('Invalid copy destination')
            onedrive_upload = onedrive_upload_target(engine, job, target) if root['status'] == 'copying' else None
            if root['status'] == 'copying':
                if onedrive_upload is not None:
                    check_onedrive_upload_target(onedrive_upload, target)
                if root.get('smb_identity_tracked') or is_windows_smb_partial(stage):
                    preflight_completed_smb_files(engine, job, index, root, stage)
                engine.resuming_copy = (job, index, source)
                engine.deferred_copy_checks = []
                try:
                    engine.copy_file(source, stage / 'payload')
                    pending_checks = engine.deferred_copy_checks
                    engine.deferred_copy_checks = None
                    for saved_source, saved_target in pending_checks:
                        engine.check_cancel()
                        engine.copy_file(saved_source, saved_target)
                finally:
                    engine.deferred_copy_checks = None
                    engine.resuming_copy = None
                engine.check_cancel()
                if job.pop('counting_during_copy', False):
                    files = engine.transfer_metrics['files_done']
                    root.update(size=engine.bytes_done, files=files)
                    engine.transfer_metrics.update(bytes_total=engine.bytes_done, files_total=files,
                                                   counting_during_copy=False)
                    store.save(job)
                if os.name == 'nt' and job.get('provider_sync_unverified'):
                    from .windows_mounts import wait_for_writeback
                    engine.report_transfer('waiting_writeback', source.name)
                    wait_for_writeback(stage / 'payload', engine.check_cancel)
                if not destination_mount_matches(job):
                    raise SafetyError('Ziellaufwerk fehlt oder wurde ersetzt / Destination drive missing or replaced: ' +
                                      job['directory'])
                validator = getattr(engine, 'drive_copy_validator', None)
                if validator is not None:
                    validator(source, stage / 'payload')
                icloud_validator = getattr(engine, 'icloud_source_validator', None)
                if icloud_validator is not None:
                    icloud_validator(source)
                engine.report_transfer('publishing', source.name)
                check_destination_identity(job)
                check_dropbox_destination(engine, job)
                if job['conflict'] == 'replace' and source != target:
                    target = replacement_path(target)
                    root['target'] = str(target)
                publication = prepare_cloud_publication(engine, job, stage / 'payload', target)
                if publication is not None:
                    root['provider_publication'] = publication
                if onedrive_upload is not None and native_path(stage / 'payload').is_file() and not is_link(native_path(stage / 'payload')):
                    from .onedrive_recycle import OneDriveNameConflict, file_version, publish_file
                    from .windows_mounts import settle

                    staging = onedrive_upload_target(engine, job, stage / 'payload')
                    if staging is None:
                        raise SafetyError('OneDrive-Zwischendatei konnte nicht bestätigt werden / Could not verify the OneDrive staging file')
                    receipt = file_version(*staging, engine.cancel, include_times=True)
                    root.update(status='publishing', onedrive_publication=receipt)
                    store.save(job)
                    try:
                        parent = onedrive_upload[2].rpartition('/')[0]
                        publish_file(*onedrive_upload[:2], receipt, parent, target.name, engine.cancel)
                    except OneDriveNameConflict:
                        root['status'] = 'copying'
                        root.pop('onedrive_publication', None)
                        store.save(job)
                        raise onedrive_name_conflict(target) from None
                    if not check_onedrive_upload_target(onedrive_upload, target, expected=receipt):
                        raise SafetyError('OneDrive-Veröffentlichung noch nicht bestätigt / OneDrive publication not confirmed yet')
                    settle(target)
                    settle(stage / 'payload')
                    backup = None
                else:
                    root['status'] = 'publishing'
                    store.save(job)
                    backup = engine.publish(stage / 'payload', target, job['conflict'] == 'replace' and source != target)
                root.update(status='published', backup=str(backup) if backup else None)
                store.save(job)
            elif root['status'] == 'published':
                # A pause during history verification already published this root.
                engine.resuming_copy = (job, index, source)
                try:
                    engine.copy_file(source, target)
                finally:
                    engine.resuming_copy = None
            elif root['status'] in ('renamed', 'cleanup'):
                if index not in credited_roots:
                    engine.bytes_done += root['size']
                    engine.transfer_metrics['files_done'] += root['files']
            engine.check_cancel()
            engine.report_transfer('verifying', source.name)
            record = next((row for row in operation['records'] if row['destination'] == str(target)), None)
            verify_cloud_copy = False
            if os.name == 'nt' and not move and root['status'] == 'published':
                from .cloud_config import CLOUD_PROVIDERS
                verify_cloud_copy = any(profile['kind'] in CLOUD_PROVIDERS
                                        and target.is_relative_to(Path(profile['root']))
                                        for profile in job['profiles'])
            if record is None or (verify_cloud_copy and record['snapshot'] is None):
                verification = {}
                if root['status'] == 'published':
                    smb = is_windows_smb_partial(target)
                    streams = {path: saved['windows_streams'] for path, saved in store.checkpoints(identifier, index).items()
                               if 'windows_streams' in saved} if os.name == 'nt' else {}
                    names = {} if smb and move else None
                    smb_streams = {} if smb and any(streams.values()) else None
                    if names is not None:
                        verification['smb_original_names'] = names
                    if any(streams.values()):
                        verification['windows_streams'] = smb_streams if smb else streams
                    # Compare the digest already computed for Undo with the
                    # checkpoint. This requires no additional target read.
                    if (verify_cloud_copy or needs_native_network_readback(target)
                            or exfat_source(job, source) or job.get('extra_ntfs_checks')):
                        verification['verify_entry'] = published_copy_verifier(
                            engine, identifier, index, target, original_names=names, smb_streams=smb_streams)
                        if smb:
                            def check_smb_publication():
                                check_destination_identity(job)
                                if not destination_mount_matches(job):
                                    raise SafetyError('Ziellaufwerk fehlt oder wurde ersetzt / '
                                                      'Destination drive missing or replaced: ' + job['directory'])

                            verification['smb_publication_guard'] = check_smb_publication
                        drive_inventory = getattr(engine, 'drive_destination_inventory', None)
                        if verify_cloud_copy and native_path(target).is_dir():
                            if drive_inventory is not None:
                                verification['provider_inventory'] = lambda: drive_inventory(target)
                            elif (dropbox_inventory := _dropbox_transfer_inventory(engine, job, target)) is not None:
                                verification.update(provider_inventory=dropbox_inventory, provider_checksum='dropbox')
                            else:
                                location = onedrive_transfer_location(engine, job, target)
                                if location is not None:
                                    from .cloud_binding import require_profile_generation
                                    from .onedrive_recycle import folder_versions

                                    def verify_onedrive_tree():
                                        main, profile, config, relative = location
                                        required = next(row for row in job['profiles'] if row['id'] == profile['id'])
                                        require_profile_generation(main, profile, required, for_transfer=True)
                                        return folder_versions(config, profile['id'], relative, engine.check_cancel)

                                    verification['onedrive_inventory'] = verify_onedrive_tree
                    if root.get('onedrive_publication'):
                        verification['onedrive_receipt'] = lambda: onedrive_copy_receipt(engine, job, root, target)
                engine.record(operation, source, target, 'move' if root['status'] == 'renamed' else 'copy',
                              root.get('backup'), cancellable=True, ftp_reconnect=bool(archive),
                              refresh=record, **verification)
            elif (move or archive) and root['status'] == 'published' and record['snapshot'] is None:
                # The published branch already rechecked the target against the
                # saved copy checkpoint. Retry the proof before moving the source.
                engine.record(operation, source, target, 'copy', root.get('backup'), cancellable=True,
                              refresh=record, ftp_reconnect=bool(archive))
            if archive and next(row for row in operation['records'] if row['destination'] == str(target))['snapshot'] is None:
                raise SafetyError('Archivziel nicht verifizierbar. Nach der Wiederverbindung fortsetzen. / '
                                  f'Archive destination cannot be verified. Reconnect and resume: {target}')
            if (job.get('drive_export') or {}).get('native_move'):
                from .cloud_trash import finish_drive_export_move
                recorded = next((row for row in operation['records'] if row['destination'] == str(target)), None)
                finish_drive_export_move(engine.drive_export_main, engine, job, target, operation, recorded)
            elif move and root['status'] in ('published', 'cleanup'):
                finish_move(engine, job, index, root, operation)
            root['status'] = 'done'
            store.save(job)
            cleanup_completed_stage(job, root)
        if prepared_stage is not None:
            shutil.rmtree(prepared_stage)
        if job.get('errors'):
            with engine.history_lock:
                operation['transfer_errors'] = list(job['errors'])
        if direct_cross_cloud_move(job) and operation['records']:
            with engine.history_lock:
                remember_cloud_history_routes(operation)
        if any(profile.get('kind') == 'dropbox' for profile in job.get('profiles', ())):
            for index in range(len(job['roots'])):
                for item in store.checkpoints(identifier, index).values():
                    for retained in item.get('dropbox_retained_uploads', ()):
                        if not retained['pending']:
                            recovery = Path(job['directory']) / retained['name']
                            engine.compatibility_warnings.add(
                                'Unbestätigter Dropbox-Upload separat erhalten / Unconfirmed Dropbox upload retained: '
                                + str(recovery))
        if cloud_copy_directory(job, directory):
            for index, root in enumerate(job['roots']):
                checkpoints = store.checkpoints(identifier, index)
                for item in (root, *checkpoints.values()):
                    for name in item.get('cloud_mkdir', {}).get('unconfirmed_dirs', ()):
                        engine.compatibility_warnings.add(
                            'Unbestätigter Cloud-Ordner separat belassen / Unconfirmed cloud folder retained: '
                            + str(directory / name))
        # Keep the durable job until the history can be saved. Cloud transfers
        # also retain the completed receipt so retry does not touch the provider.
        if cloud_transfer(job) and operation['records']:
            cleanup_onedrive_cache(engine, job)
            with engine.history_lock:
                receipt = dict(operation, transfer_id=identifier)
                receipt.pop('paused', None)
                receipt.pop('error', None)
                if engine.compatibility_warnings:
                    receipt['warnings'] = sorted(engine.compatibility_warnings)
                job['completion_receipt'] = receipt
                store.save(job)
            history_finalization_attempted = True
            return finalize_saved_cloud_receipt(engine, job)
        with engine.history_lock:
            operation.pop('paused', None)
        history_finalization_attempted = True
        engine.finish(operation)
        cleanup_onedrive_cache(engine, job)
        store.delete(identifier)
        engine.report_transfer('complete')
        return operation
    except Cancelled:
        if engine.pause.is_set():
            if not (pause_for_missing_smb_destination(job) or pause_for_missing_rclone_destination(job)):
                job.update(status='paused', error=None, manual_pause=engine.manual_pause)
            store.save(job)
        else:
            # The interrupted copy's cancellation flag must not cancel its cleanup check.
            recovered = discard(engine, identifier, cancel=Event())
            job['status'] = 'cancelled'
            if recovered is not None:
                operation = None  # Recovery already committed history without an error.
                return recovered
        raise
    except TransferStorageFull:
        # Leave the last committed queue version and any publication intact.
        storage_failed = True
        raise
    except Exception as error:
        # If source validation stops before the retry makes progress, the
        # previous checkpoint is still the amount stored on the destination.
        keep_saved_progress = (isinstance(error, SourceChangedSincePause)
                               and engine.bytes_done == initially_credited_bytes)
        if not (pause_for_missing_smb_destination(job, error) or pause_for_missing_rclone_destination(job)):
            job.update(status='blocked', error=str(error))
        job.pop('smb_identity_missing_path', None)
        if isinstance(error, MissingSmbIdentity):
            job['smb_identity_missing_path'] = error.path
        if isinstance(error, (MissingSmbIdentity, ChangedSmbIdentity)):
            # Keep the previous checkpoint separate from the bytes verified in this attempt.
            previous_bytes = (job.get('progress') or {}).get('bytes_done', 0)
            job['smb_unverified_saved_bytes'] = max(previous_bytes, job.get('smb_unverified_saved_bytes', 0))
        else:
            job.pop('smb_unverified_saved_bytes', None)
        job['last_error'] = str(error)
        job['errors'] = (job.get('errors', []) + [dict(time=time.time(), message=str(error))])[-20:]
        store.save(job)
        raise
    finally:
        engine.resuming_copy = None
        if not storage_failed and job['status'] in ('paused', 'blocked'):
            if engine.transfer_metrics is not None and not keep_saved_progress:
                job['progress'] = dict(engine.transfer_metrics)
            job['elapsed'] = job.get('elapsed', 0) + time.monotonic() - started
            store.save(job)
        engine.transfer_metrics = None
        if operation is not None and not history_finalization_attempted and not storage_failed:
            if job.get('errors'):
                with engine.history_lock:
                    operation['transfer_errors'] = list(job['errors'])
            engine.finish(operation)
            if job['status'] == 'paused' and operation in engine.history:
                with engine.history_lock:
                    operation.pop('error', None)
                    operation['paused'] = True
                    engine.save()
