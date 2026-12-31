"""Checkpointed copies into private target-volume staging.

Pause keeps staging; explicit cancel removes unpublished staging. Published
destinations are never removed on error. An ambiguous interrupted publication
stops for inspection rather than guessing which file belongs to this job.
"""
import hashlib
import errno
import os
from pathlib import Path
import shutil
import sys
import stat
import sqlite3
import subprocess
import tempfile
import time

from . import cloud_checksums, cloud_readback, dropbox_exports
from .operations import (Cancelled, ConflictChanged, SafetyError, UndoConflict, exists, selected_roots,
                         validate_target, unique_path, rename_new, safe_snapshot, recorded_snapshot,
                         fingerprint, history_error_key)
from .transfer_store import allows_alternate_name, mount_identity, prepare_component_budget, same_volume, verify_drop
from .platform_support import canonical_path, is_link, native_path, publication_identity
from .provider_mounts import rclone_mount, same_mount


PUBLICATION_LINK = 'publication-link'
LOCAL_LINK_FILESYSTEMS = {'ext2', 'ext3', 'ext4', 'btrfs', 'xfs', 'f2fs', 'zfs', 'tmpfs', 'overlay'}
LOCAL_NAME_ATTEMPTS = 4
ONLINE_DRIVE_DISCONNECTED = 'Online-Laufwerk nicht verbunden.'
CONNECTION_ERRORS = {getattr(errno, name, None) for name in (
    'ENETDOWN', 'ENETUNREACH', 'ENETRESET', 'EHOSTUNREACH', 'ECONNABORTED', 'ECONNREFUSED', 'ECONNRESET',
)} - {None}


def signature(info):
    return [info.st_mode, info.st_size, info.st_mtime_ns]


def destination_stamp(info):
    return [info.st_dev, info.st_ino, *signature(info)]


def open_regular(path, flags):
    if os.name == 'nt':
        from .windows_native import open_regular as windows_open
        return windows_open(path, flags)
    fd = os.open(path, flags | os.O_NOFOLLOW)
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        raise SafetyError(f'Keine reguläre Datei / Not a regular file: {path}')
    return fd


def create_staging_file(path):
    return os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL |
                   getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_BINARY', 0), 0o600)


def copy_digests(*algorithms):
    digests = {'sha256': hashlib.sha256()}
    for algorithm in algorithms:
        if algorithm and algorithm not in digests:
            digests[algorithm] = cloud_checksums.new_digest(algorithm)
    return digests


def download_directory(engine, job):
    identifier = job['id']
    if len(identifier) != 32 or any(char not in '0123456789abcdef' for char in identifier):
        raise SafetyError('Invalid download job')
    directory = engine.state_dir / 'cloud-downloads' / identifier
    if is_link(directory.parent) or is_link(directory):
        raise SafetyError('Gespeicherter Download geändert. / Saved download changed.')
    return directory


def prepare_download(engine, job, index, relative, source, info, provider, saved):
    """Keep one checked source file across pauses while its destination is written."""
    directory = download_directory(engine, job)
    key = hashlib.sha256(os.fsencode(f'{index}/{relative}')).hexdigest()
    payload = directory / key
    if 'download_sha256' in saved:
        try:
            cached = payload.lstat()
        except FileNotFoundError:
            raise SafetyError('Gespeicherter Download fehlt. / Saved download is missing.') from None
        if not stat.S_ISREG(cached.st_mode) or cached.st_size != info.st_size:
            raise SafetyError('Gespeicherter Download geändert. / Saved download changed.')
        return payload

    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    partial = payload.with_suffix('.part')
    partial.unlink(missing_ok=True)  # Unverified data from an interrupted download.
    digests = copy_digests(provider[0] if provider else None)
    downloaded = 0
    engine.transfer_metrics.update(download_bytes=0, download_total=info.st_size)
    engine.report_transfer('downloading_cloud', source.name)
    try:
        with os.fdopen(open_regular(source, os.O_RDONLY), 'rb') as inp:
            with os.fdopen(create_staging_file(partial), 'wb') as out:
                while True:
                    engine.check_cancel()
                    block = inp.read(1024 * 1024)
                    if not block:
                        break
                    engine.check_cancel()
                    downloaded += len(block)
                    if downloaded > info.st_size:
                        break
                    out.write(block)
                    for digest in digests.values():
                        digest.update(block)
                    engine.transfer_metrics['download_bytes'] = downloaded
                    engine.report_transfer('downloading_cloud', source.name)
                out.flush()
                os.fsync(out.fileno())
        if (downloaded != info.st_size or signature(source.lstat()) != signature(info) or
                (provider and digests[provider[0]].hexdigest() != provider[1])):
            from .cloud_trash import CHANGED
            raise SafetyError(CHANGED)
        os.replace(partial, payload)
        saved['download_sha256'] = digests['sha256'].hexdigest()
        engine.transfers.checkpoint(job['id'], index, relative, saved)
    finally:
        partial.unlink(missing_ok=True)
        engine.transfer_metrics.pop('download_bytes', None)
        engine.transfer_metrics.pop('download_total', None)
    engine.report_transfer('copying', source.name)
    return payload


def clean_downloads(engine, job):
    if not job.get('cloud_sources'):
        return
    directory = download_directory(engine, job)
    if directory.is_dir():
        shutil.rmtree(directory)


def digest_file(engine, path, resuming=False, provider=None):
    digests = copy_digests(provider[0] if provider else None)
    with os.fdopen(open_regular(path, os.O_RDONLY), 'rb') as stream:
        while True:
            engine.check_cancel()
            block = stream.read(1024 * 1024)
            if not block:
                break
            for digest in digests.values():
                digest.update(block)
            if resuming:
                engine.transfer_metrics['resume_bytes_checked'] += len(block)
                engine.report_transfer('resuming', path.name)
    if provider is not None and digests[provider[0]].hexdigest() != provider[1]:
        from .cloud_trash import CHANGED
        raise SafetyError(CHANGED)
    return digests['sha256'].hexdigest()


def verify_saved_file(engine, target, size, expected, *, provider=None):
    engine.transfer_metrics.pop('verification_source', None)
    baseline = engine.transfer_metrics['resume_bytes_checked']
    try:
        if target.lstat().st_size != size or digest_file(engine, target, resuming=True, provider=provider) != expected:
            raise SafetyError(f'Zwischenstand geändert / Partial copy changed: {target}')
    except OSError as error:
        if error.errno != errno.EIO or (provider is not None and provider != ('sha256', expected)):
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


def local_move_identity(job, index, source, target, info):
    """Only retain original inodes for ordinary same-volume replacements."""
    if (sys.platform == 'linux' and job.get('move') and str(source) in job.get('replacements', {})
            and job['roots'][index].get('track_destination')
            and not (job.get('cloud_sources') or job.get('cloud_target') or job.get('external_unverified'))
            and info.st_nlink == 1 and info.st_dev == target.parent.stat().st_dev
            and has_stable_publication_inode(source.parent)):
        return publication_identity(source)


class ClosedNetworkWriter(OSError):
    """The rclone staging writer closed before successful completion."""


class _RetryClosedWriter(Exception):
    """Re-enter checkpoint verification after closing the source descriptor."""


def copy_file(engine, source, target):
    before = engine.bytes_done
    try:
        return _copy_file(engine, source, target, retry_writer=True)
    except _RetryClosedWriter:
        # Only an incomplete rclone rewrite (offset zero) can request this.
        # Do not double count the abandoned write, or retry a second failure.
        engine.bytes_done = before
    engine.check_cancel()
    return _copy_file(engine, source, target, retry_writer=False)


def _copy_file(engine, source, target, *, retry_writer):
    store = engine.transfers
    job, index, origin = engine.resuming_copy
    relative = source.relative_to(origin).as_posix()
    saved = store.file(job['id'], index, relative)
    has_checkpoint = saved is not None
    credited = bool(saved and saved.get('complete'))
    engine.check_cancel()
    deferred = getattr(engine, 'deferred_copy_checks', None)
    if credited and deferred is not None:
        # Resume unfinished work first. Completed subtrees stay read-only and
        # are fully verified below before anything is published or removed.
        deferred.append((source, target))
        return
    name = source.name
    if (engine.transfer_metrics or {}).get('download_destination'):
        engine.transfer_metrics['destination_write_rate'] = 0
    engine.report_transfer('resuming' if credited else 'copying', name)
    cloud_version = job.get('cloud_sources', {}).get(str(origin))
    planned = getattr(engine, 'source_tree', None)
    binding = job.get('drive_files', {}).get(str(source)) or (cloud_version if planned is None else None)
    children = None
    export_proof = None
    download = None
    if planned is not None:
        from . import google_documents
        from .cloud_trash import CHANGED
        stamp = planned['stamps'].get(relative)
        if stamp is None:
            raise SafetyError(CHANGED)
        if stamp[2]:
            children = planned['children'][relative]
        elif stamp[3] == -1 and cloud_version is None:
            key = google_documents.tree_export_key(index, relative)
            source, export_proof = google_documents.prepared_source(engine, job, key)
        else:
            binding = {'stamp': stamp}
    if cloud_version and binding and dropbox_exports.is_export(cloud_version['scope'], binding['stamp']):
        source, export_proof = dropbox_exports.job_file(engine, job, index, relative)
        if not export_proof:
            raise SafetyError(dropbox_exports.FAILED)
        binding = None
    info = source.lstat()
    if children is not None and (not stat.S_ISDIR(info.st_mode) or is_link(source)):
        raise SafetyError(CHANGED)
    algorithm = expected = None
    if binding is not None:
        from .google_documents import require_type
        from .cloud_trash import CHANGED
        stamp = binding['stamp']
        if cloud_version is None:
            require_type(stamp, native=False)
        if not stat.S_ISREG(info.st_mode) or is_link(source) or info.st_size != stamp[3]:
            raise SafetyError(CHANGED)
        algorithm, expected = cloud_checksums.provider_checksum(stamp)
    elif export_proof is not None:
        algorithm, expected = 'sha256', export_proof['sha256']
    # Check denied reads before saving or comparing permission bits. Otherwise
    # restoring the original access can look like a source change on retry.
    if os.name == 'posix' and stat.S_ISREG(info.st_mode) and not job.get('move'):
        owner_readable = info.st_uid == os.geteuid() and info.st_mode & stat.S_IRUSR
        if not owner_readable and not os.access(source, os.R_OK):
            # Let the real open decide and preserve its precise error.
            os.close(open_regular(source, os.O_RDONLY))
    current = signature(info)
    if saved and saved['source'] != current:
        raise SafetyError(f'Quelle seit Pause geändert / Source changed since pause: {source}')
    if not saved:
        if exists(target) and not job.get('legacy_staging'):
            # A process may have died after mkdir/create but before its checkpoint.
            raise SafetyError(f'Unbekannter Zwischenstand / Unrecognized partial file: {target}')
        saved = dict(source=current, complete=False)
        if stat.S_ISDIR(info.st_mode):
            saved['children'] = children if children is not None else sorted(child.name for child in source.iterdir())
            if job['roots'][index].get('portable_names'):
                from .linux_portable_names import portable_names
                saved['target_names'] = portable_names(saved['children'])
        store.checkpoint(job['id'], index, relative, saved)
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
        current_children = children if children is not None else sorted(child.name for child in source.iterdir())
        if current_children != saved['children']:
            raise SafetyError(f'Quellordner geändert / Source folder changed: {source}')
        mapping = saved.get('target_names', {})
        if mapping:
            from .linux_portable_names import portable_names
            if mapping != portable_names(current_children):
                raise SafetyError('Zielnamen geändert / Destination names changed')
        if exists(target):
            expected_names = {mapping.get(name, name) for name in saved['children']}
            if is_link(target) or not target.is_dir() or any(child.name not in expected_names for child in target.iterdir()):
                raise SafetyError(f'Zwischenordner geändert / Partial folder changed: {target}')
        else:
            target.mkdir()
        for name in saved['children']:
            engine.copy_file(source / name, target / mapping.get(name, name))
        if 'new_folder' not in job:
            engine.copy_metadata(source, target)
    elif stat.S_ISREG(info.st_mode):
        # Older jobs could leave a hard link to the source in staging. Never
        # write through it or publish it as an independent copy.
        if saved.get('local_move_identity') and exists(target):
            raise SafetyError('Alter Verschiebe-Zwischenstand. / Inspect legacy move staging.')
        if relative == '.' and expected is None and not saved['complete']:
            identity = local_move_identity(job, index, source, target, info)
            if identity and not saved.get('original_identity'):
                saved['original_identity'] = identity
                store.checkpoint(job['id'], index, relative, saved)
            if saved.get('original_identity') != identity:
                raise SafetyError('Quelle geändert. / Source changed.')
        if saved['complete']:
            # Older journals may lack proof for a provider checksum that this
            # version now recognizes. Verify the staged bytes without rewriting.
            pending_proof = ((algorithm, expected) if expected is not None and
                             (saved.get('provider_algorithm') != algorithm or saved.get('provider_digest') != expected)
                             else None)
            # exFAT can preserve a coarse timestamp across same-size edits.
            # Compare both sides with the checkpoint before publishing a resumed copy.
            if job['roots'][index].get('exfat_source') and digest_file(engine, source) != saved['digest']:
                raise SafetyError(f'Quellinhalt seit Pause geändert / Source content changed since pause: {source}')
            verify_saved_file(engine, target, info.st_size, saved['digest'], provider=pending_proof)
            if pending_proof is not None:
                saved.update(provider_algorithm=algorithm, provider_digest=expected)
        else:
            scope = cloud_readback.target_scope(job)
            target_algorithm = cloud_readback.TARGET_ALGORITHMS.get(scope['kind']) if scope is not None else None
            digests = copy_digests(algorithm, target_algorithm)
            if sys.platform == 'linux' and cloud_version and binding and scope is None and not job.get('move'):
                provider = (algorithm, expected) if expected is not None else None
                download = prepare_download(engine, job, index, relative, source, info, provider, saved)
            offset = 0
            rewrite_mount = None
            write_started = time.time()
            with os.fdopen(open_regular(download or source, os.O_RDONLY), 'rb') as inp:
                fd = previous_fd = None
                early = getattr(engine, 'early_copy', None)
                adopted = early is not None and not has_checkpoint and early.adopt(source, inp, target)
                if exists(target):
                    from .provider_mounts import portable
                    if portable(target):
                        # A paused upload can still have rclone's synthetic
                        # timestamp cached. Refresh before opening the read-only
                        # verification handle so both metadata checks describe
                        # the device object, not two different cache generations.
                        from .windows_devices import settle
                        settle(target)
                    try:
                        previous_fd = open_regular(target, os.O_RDONLY)
                    except OSError as error:
                        if error.errno != errno.EIO or not has_checkpoint or job.get('move'):
                            raise
                        from .server_connections import webdav_recovery_scope
                        from .cloud_targets import missing_dropbox_stage_file

                        if not (webdav_recovery_scope(engine.state_dir, target) or
                                (scope is not None and missing_dropbox_stage_file(
                                    engine.state_dir, job, staging_for(job, job['roots'][index]),
                                    target, engine.cancel))):
                            raise
                        engine.check_cancel()
                        # Cache-off mounts can retain a failed upload as an unreadable entry.
                        # Exclusive creation protects any existing staged file.
                        fd = create_staging_file(target)
                if previous_fd is not None:
                    with os.fdopen(previous_fd, 'rb') as previous:
                        partial_info = os.fstat(previous.fileno())
                        while True:
                            engine.check_cancel()
                            block = previous.read(1024 * 1024)
                            if not block:
                                break
                            if inp.read(len(block)) != block:
                                raise SafetyError(f'Unvollständige Datei stimmt nicht überein / Partial data mismatch: {target}')
                            for digest in digests.values():
                                digest.update(block)
                            offset += len(block)
                            if download is not None:
                                engine.transfer_metrics.update(partial_bytes_checked=offset,
                                                               partial_bytes_total=partial_info.st_size,
                                                               partial_written_total=engine.bytes_done + partial_info.st_size)
                            engine.report_transfer('copying' if adopted else 'checking_partial', name)
                    # A legacy or interrupted checkpoint can contain a full file.
                    # Its prefix was compared to the source; do not open it for
                    # writing, since cloud mounts may upload on writable close.
                    if offset < info.st_size:
                        from .provider_mounts import rclone_mount, portable
                        engine.check_cancel()
                        mounted = rclone_mount(target)
                        if mounted is not None:
                            # Cache-off rclone accepts an append descriptor but
                            # fails on write (ESPIPE); closing it may also fail.
                            # Only restart our verified incomplete staging file.
                            # Finished files above remain read-only. Be conservative
                            # for external mounts whose cache mode can change.
                            inp.seek(0)
                            if portable(target):
                                # The device bridge rejects replacement PUTs.
                                # This is exclusively our incomplete staging
                                # file, whose entire prefix was just compared to
                                # the source. Recreate it with exclusive creation
                                # rather than asking WPD to overwrite an object.
                                current_partial = target.lstat()
                                if (not stat.S_ISREG(current_partial.st_mode) or current_partial.st_size != offset or
                                        (current_partial.st_dev, current_partial.st_ino, current_partial.st_mtime_ns) !=
                                        (partial_info.st_dev, partial_info.st_ino, partial_info.st_mtime_ns)):
                                    raise SafetyError(f'Zwischenstand geändert / Partial copy changed: {target}')
                                target.unlink()
                                fd = create_staging_file(target)
                            else:
                                fd = open_regular(target, os.O_WRONLY | os.O_TRUNC)
                                if (has_checkpoint and sys.platform == 'linux' and not adopted
                                        and not job.get('move') and not job.get('archive')
                                        and not job.get('extraction') and not job.get('cloud_sources')
                                        and not job.get('cloud_target') and scope is None):
                                    rewrite_mount = mounted
                            digests = copy_digests(algorithm, target_algorithm)
                            offset = 0
                            engine.compatibility_warnings.add(
                                'rclone: Unvollständige Datei beim Fortsetzen neu geschrieben; fertige Dateien erhalten / '
                                'Partial file restarted on resume; completed files retained')
                        else:
                            fd = open_regular(target, os.O_WRONLY | os.O_APPEND)
                            if os.fstat(fd).st_size != offset:
                                os.close(fd)
                                raise SafetyError(f'Zwischenstand geändert / Partial copy changed: {target}')
                elif fd is None:
                    fd = create_staging_file(target)
                engine.bytes_done += offset
                if adopted:
                    engine.progress(engine.bytes_done, name)
                else:
                    engine.transfer_metrics['bytes_resumed'] += offset
                if fd is not None:
                    try:
                        if download is None:
                            write_rest(engine, inp, fd, name, target, digests.values())
                        else:
                            write_rest(engine, inp, fd, name, target, digests.values(), measure_rate=True)
                    except OSError as error:
                        if error.errno == errno.EBADF and rewrite_mount is not None:
                            engine.check_cancel()
                            # A cache-off writer can close during a resumed write.
                            # Never accept an ambiguous full-size upload as success.
                            if retry_writer and rclone_mount(target) == rewrite_mount:
                                verify_mounts(job['guards'])
                                partial = target.lstat()
                                if stat.S_ISREG(partial.st_mode) and partial.st_size < info.st_size:
                                    raise _RetryClosedWriter from error
                            raise ClosedNetworkWriter(errno.EBADF, os.strerror(errno.EBADF), name) from error
                        if error.errno == errno.EIO:
                            from .webdav_transfer_status import confirmed_write_errno
                            if number := confirmed_write_errno(engine.state_dir, target, write_started):
                                raise UploadError(number, os.strerror(number), name) from None
                        raise
            # GVFS can reject a pathname query while the SMB read handle is open.
            if signature(source.lstat()) != current:
                engine.check_cancel()
                raise SafetyError(f'Quelle während Kopie geändert / Source changed while copying: {source}')
            saved['digest'] = digests['sha256'].hexdigest()
            if download is not None and saved['digest'] != saved['download_sha256']:
                raise SafetyError('Gespeicherter Download geändert. / Saved download changed.')
            verify_staging_size(engine, job, target, info.st_size)
            engine.copy_metadata(source, target)
            source_smb, target_smb = getattr(engine, 'smb_copy_context', None) or (False, False)
            if target_smb:
                staged = target.lstat()
                if staged.st_mtime_ns != info.st_mtime_ns:
                    saved['smb_times'] = [info.st_atime_ns, info.st_mtime_ns]
                    saved['smb_staging_stamp'] = destination_stamp(staged)
            elif source_smb:
                try:
                    restore_smb_times(engine, source, target, info, saved['digest'])
                except (OSError, sqlite3.Error):
                    engine.compatibility_warnings.add('SMB: Präzisionszeit nicht wiederhergestellt / Exact timestamps could not be restored')
            if ((saved.get('original_identity') or job['roots'][index].get('ntfs_readback'))
                    and digest_file(engine, target) != saved['digest']):
                raise SafetyError('Zwischenstand geändert / Partial copy changed')
            if target_algorithm:
                saved['target_hashes'] = {target_algorithm: digests[target_algorithm].hexdigest()}
            if expected is not None:
                if digests[algorithm].hexdigest() != expected:
                    raise SafetyError(CHANGED)
                saved.update(provider_algorithm=algorithm, provider_digest=expected)
    else:
        raise SafetyError(f'Unsupported file: {source}')
    if signature(source.lstat()) != current:
        raise SafetyError(f'Quelle während Kopie geändert / Source changed while copying: {source}')
    saved['complete'] = True
    if job['roots'][index].get('track_destination'):
        saved['destination_stamp'] = destination_stamp(target.lstat())
    store.checkpoint(job['id'], index, relative, saved)
    if download is not None:
        download.unlink(missing_ok=True)
    if not stat.S_ISDIR(info.st_mode):
        if credited:
            engine.transfer_metrics['resume_files_checked'] += 1
        else:
            engine.transfer_metrics['files_done'] += 1
        engine.report_transfer('resuming' if credited else 'copying', name)


def smb_time_binding(path, info):
    return [mount_identity(path), info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns]


def restore_smb_times(engine, source, target, info, digest):
    # Hashing uses the bytes already read by the transfer. A filename or a
    # rounded timestamp alone is never enough to restore older metadata.
    saved = engine.transfers.smb_times(source)
    if not saved or saved['digest'] != digest or saved['binding'] != smb_time_binding(source, info):
        return False
    if smb_time_binding(source, source.lstat()) != saved['binding']:
        return False
    os.utime(target, ns=tuple(saved['times']), follow_symlinks=False)
    return True


def remember_smb_times(engine, job, index, target):
    rows = []
    for relative, saved in engine.transfers.file_checkpoints(job['id'], index).items():
        if 'smb_times' not in saved:
            continue
        engine.check_cancel()
        path = target / relative
        info = path.lstat()
        if (not stat.S_ISREG(info.st_mode) or
                destination_stamp(info) != saved['smb_staging_stamp'] or
                digest_file(engine, path) != saved['digest']):
            continue
        binding = smb_time_binding(path, info)
        if binding == smb_time_binding(path, path.lstat()):
            rows.append((path, dict(binding=binding, times=saved['smb_times'], digest=saved['digest'])))
    if rows:
        engine.transfers.save_smb_times(rows)


def verify_staging_size(engine, job, target, size):
    if target.lstat().st_size == size:
        return
    archive = job.get('archive')
    if archive and archive['scope']['kind'] == 'pcloud' and not archive['scope'].get('external_config'):
        # The cache-off mount can briefly report the previous size after closing a ZIP upload.
        for delay in (.2, .4, .8, 1.2, 2.4):
            engine.cancel.wait(delay)
            engine.check_cancel()
            if target.lstat().st_size == size:
                return
    engine.check_cancel()
    raise SafetyError(f'Grösse der Zwischendatei stimmt nicht / Staged copy size does not match: {target}')


def write_rest(engine, inp, fd, name, target, digests, *, measure_rate=False):
    written = write_seconds = 0
    with os.fdopen(fd, 'wb') as out:
        try:
            while True:
                engine.check_cancel()
                block = inp.read(1024 * 1024)
                if not block:
                    break
                engine.check_cancel()
                if measure_rate:
                    started = time.monotonic()
                    written += out.write(block)
                    write_seconds += time.monotonic() - started
                    engine.transfer_metrics['destination_write_rate'] = written / max(write_seconds, .001)
                else:
                    out.write(block)
                for digest in digests:
                    digest.update(block)
                engine.bytes_done += len(block)
                engine.progress(engine.bytes_done, name)
            engine.report_transfer('copying', name)
            engine.report_transfer('uploading', name)
        finally:
            out.flush()
            if not engine.cancel.is_set() or engine.pause.is_set():
                try:
                    os.fsync(out.fileno())
                except OSError as error:
                    engine.unsupported_provider_feature(error, target,
                        'NAS/Online: Server-Dauerhaftigkeit nicht bestätigt / Server durability not confirmed')


def smb_stage_owner(stage):
    info = stage.lstat()
    if not stat.S_ISDIR(info.st_mode):
        raise SafetyError('SMB staging is not a directory')
    return [info.st_dev, info.st_ino, info.st_uid]


def staging_for(job, root):
    stage = Path(root['staging'])
    if stage.parent != Path(job['directory']) or not stage.name.startswith('.OpenCommanderTransfer-'):
        raise SafetyError(f'Invalid copy staging: {stage}')
    if exists(stage):
        if is_link(stage) or not stage.is_dir():
            raise SafetyError(f'Copy staging changed: {stage}')
        owner = root.get('smb_stage_owner')
        if owner is not None and owner != smb_stage_owner(stage):
            raise SafetyError(f'SMB-Zwischenordner wurde ersetzt. / SMB staging ownership changed: {stage}')
    return stage


def remove_completed_stage(root, stage):
    if root.get('track_destination'):
        shutil.rmtree(stage)
    else:
        # Provider write-back can leave a pending payload in the directory.
        # Only remove an empty directory when we have no publication anchor.
        stage.rmdir()


def publish_exclusive_onedrive(engine, scope, stage, target, root):
    from . import cloud_trash, onedrive_batch_rename as graph

    session = graph.Session(scope, engine.check_cancel)
    identity = graph.item_id(root['cloud_upload_id'], session.drive)
    staged = session.item(identity)
    container = session.item(graph.item_id(root['cloud_stage_id'], session.drive))
    if (not container['folder'] or container['name'] != stage.name or
            not graph.same_id(staged['parent'], container['id']) or staged['name'] != 'payload'):
        raise SafetyError(cloud_trash.CHANGED)
    if scope['folder'] or scope['remote'].partition(':')[2]:
        stamp = cloud_trash.directory_stamp(scope, engine.cancel)
        if not stamp[1] or stamp[0] != scope.get('folder_id', stamp[0]):
            raise SafetyError(cloud_trash.CHANGED)
        parent = graph.item_id(stamp[0], session.drive)
    else:
        root_id = session.section().get('root_folder_id')
        if not root_id:
            root_id = session.fetch(f'drives/{session.drive}/root?$select=id')['id']
        parent = graph.item_id(root_id, session.drive)
    if not graph.same_id(parent, container['parent']):
        raise SafetyError(cloud_trash.CHANGED)
    graph.validate_name(target.name)
    try:
        moved = session.item(identity, name=target.name, etag=staged['etag'], parent=parent)
    except graph.NameOccupied as error:
        raise FileExistsError(errno.EEXIST, str(error), str(target)) from error
    if (not graph.same_id(moved['parent'], parent) or moved['name'] != target.name or
            any(moved[key] != staged[key] for key in ('folder', 'size', 'content'))):
        raise SafetyError(cloud_readback.UNCONFIRMED)


def wait_for_onedrive_mount(engine, scope, target):
    from .webdav_transfer_status import forget_onedrive_directory

    # The provider commits first. Refresh the mount before recording the copy.
    forget_onedrive_directory(engine.state_dir, target.parent, scope['remote'])
    deadline = time.monotonic() + 12
    while not exists(target):
        engine.check_cancel()
        if time.monotonic() >= deadline:
            raise SafetyError(cloud_readback.WAITING)
        engine.cancel.wait(.2)


def clean_exclusive_onedrive_stage(engine, scope, stage, root):
    from . import cloud_trash, provider_process

    stamp = cloud_trash.fresh_stamp(scope, scope['folder'], stage.name, engine.cancel, allow_missing=True)
    if stamp is None:
        return
    if not stamp[1] or stamp[0] != root.get('cloud_stage_id'):
        raise SafetyError(cloud_trash.CHANGED)
    folder = '/'.join(filter(None, (scope['folder'], stage.name)))
    command = cloud_trash.provider_command(scope) + ['rmdir', '--', cloud_trash.scoped_remote(scope, folder)]
    env = cloud_trash.environment()
    # The mount can keep a virtual entry for its own uploaded payload even
    # after Graph moved it. Remove only the verified empty provider folder.
    engine.check_cancel()
    result = provider_process.run(command, environment=env, deadline=time.monotonic() + 25,
                                  cancel=engine.cancel, capture=False)
    if result is None:
        result = subprocess.run(command, env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=25)
    if result.returncode:
        raise SafetyError(cloud_readback.UNCONFIRMED)


def still_staged(root, stage):
    return exists(stage / 'payload') and not exists(stage / 'previous') and not root.get('backup')


def local_copy_mount(directory):
    from .filesystem import remote_location
    from .provider_mounts import managed, portable

    if managed(directory) or portable(directory) or remote_location(directory):
        return None
    resolved = canonical_path(directory)
    if resolved != directory and (managed(resolved) or portable(resolved) or remote_location(resolved)):
        return None
    return mount_identity(resolved)


def has_stable_publication_inode(directory):
    mount = local_copy_mount(directory)
    supported = {'ntfs'} if os.name == 'nt' else LOCAL_LINK_FILESYSTEMS
    return bool(mount and mount['filesystem'].casefold() in supported)


def is_ntfs_mount(mount):
    from .filesystem import NTFS_FUSE, block_properties

    kind = mount['filesystem'].casefold()
    return (kind in ('ntfs3', *NTFS_FUSE)
            or (kind == 'fuseblk' and block_properties(mount['device']).get('ID_FS_TYPE') == 'ntfs'))


def supports_inventory_source(directory):
    mount = local_copy_mount(directory)
    # Inventory reads check the opened file's identity and compare its bytes
    # again before adopting the prefix. They do not require a durable
    # publication receipt on the source volume.
    return bool(mount and (mount['filesystem'].casefold() in LOCAL_LINK_FILESYSTEMS | {'exfat'} or is_ntfs_mount(mount)))


def publication_receipt(engine, job, index, stage, target, *, replacing=False):
    saved = engine.transfers.file(job['id'], index, '.')
    if not saved or not saved['complete']:
        return None

    payload, anchor = stage / 'payload', stage / PUBLICATION_LINK
    info = payload.lstat()
    if not info.st_ino or is_link(payload):
        return None
    if stat.S_ISDIR(info.st_mode) or replacing:
        identity = publication_identity(payload)
        if identity is None or identity[:2] != [info.st_dev, info.st_ino]:
            return None
        checkpoints = engine.transfers.file_checkpoints(job['id'], index)
        digests = {path: row['digest'] for path, row in checkpoints.items() if row.get('complete') and 'digest' in row}
        snapshot = fingerprint(payload, engine.check_cancel, root_name=target.name, file_digests=digests)
        return dict(identity=identity, snapshot=snapshot)
    if not stat.S_ISREG(info.st_mode) or not saved.get('digest'):
        return None
    try:
        os.link(payload, anchor)
    except FileExistsError:
        pass  # A previous no-replace publication may have failed before moving the payload.
    except (NotImplementedError, PermissionError):
        return None
    except OSError as error:
        if error.errno in (errno.EOPNOTSUPP, errno.ENOSYS, errno.EXDEV, errno.EMLINK):
            return None
        raise
    linked = anchor.lstat()
    if not stat.S_ISREG(linked.st_mode) or not os.path.samestat(info, linked):
        raise SafetyError(f'Kopierbeleg geändert / Copy publication proof changed: {stage}')
    # The private hard link holds the inode across process exits. The complete
    # copy checkpoint already contains the digest, so preparation does not reread the bytes.
    snapshot = fingerprint(payload, engine.check_cancel, root_name=target.name, file_digests={'.': saved['digest']})
    return dict(inode=[linked.st_dev, linked.st_ino], snapshot=snapshot)


def verified_publication(root, stage, target):
    receipt = root['publication_receipt']
    identity = receipt.get('identity') or receipt.get('directory')
    try:
        entries = {child.name for child in stage.iterdir()}
        if identity is not None:
            previous = stage / 'previous'
            expected_entries = {previous.name} if receipt.get('previous') else set()
            expected_backup = str(previous) if expected_entries else None
            if entries == expected_entries and root.get('backup') == expected_backup and publication_identity(target) == identity:
                return receipt['snapshot']
        elif not root.get('backup') and entries == {PUBLICATION_LINK}:
            linked = (stage / PUBLICATION_LINK).lstat()
            current = target.lstat()
            if (stat.S_ISREG(linked.st_mode) and stat.S_ISREG(current.st_mode) and
                    [linked.st_dev, linked.st_ino] == receipt['inode'] and os.path.samestat(linked, current)):
                return receipt['snapshot']
    except FileNotFoundError:
        pass
    if identity is not None and root['status'] == 'published':
        raise SafetyError(f'Kopiertes Ziel geändert / Published copy changed: {target}')
    raise SafetyError(f'Unterbrochene Veröffentlichung prüfen / Inspect interrupted publication: {target}\n{stage}')


def check_replacement_target(engine, job, target):
    engine.check_cancel()
    directory = target.parent
    if directory != Path(job['directory']):
        raise SafetyError('Invalid copy destination')
    guards = {guard['path']: guard for guard in job['guards']}
    if guard := guards.get(str(directory)):
        verify_mounts([guard])
    if drop := job.get('drop'):
        verify_drop(drop, directory, guards=guards)


def resume_replacement(engine, job, root, stage, target, *, cancel=False):
    receipt = root['publication_receipt']
    payload, previous = stage / 'payload', stage / 'previous'
    changed = f'Unterbrochenes Ersetzen prüfen / Inspect interrupted replacement: {target}\n{stage}'
    entries = {child.name for child in stage.iterdir()}
    if entries == {payload.name}:
        if not exists(target) or fingerprint(target, engine.check_cancel, root_name=previous.name) != receipt['previous']:
            raise SafetyError(changed)
        root['status'] = 'copying'
    elif entries in ({previous.name}, {payload.name, previous.name}):
        if fingerprint(previous, engine.check_cancel) != receipt['previous']:
            raise SafetyError(changed)
        if payload.name in entries:
            if exists(target) or publication_identity(payload) != receipt['identity']:
                raise SafetyError(changed)
            if not cancel and fingerprint(payload, engine.check_cancel, root_name=target.name) != receipt['snapshot']:
                raise SafetyError(changed)
            check_replacement_target(engine, job, target)
            rename_new(previous if cancel else payload, target)
            if cancel:
                root['status'] = 'copying'
                engine.transfers.save(job)
                return
        root.update(status='published', backup=str(previous))
    else:
        raise SafetyError(changed)
    engine.transfers.save(job)


def verify_published_copy(engine, job, index, target, relative=Path('.')):
    """Check existing objects against completed checkpoints without writing to them."""
    engine.check_cancel()
    saved = engine.transfers.file(job['id'], index, relative.as_posix())
    changed = f'Kopiertes Ziel geändert / Published copy changed: {target}'
    if not saved or not saved['complete']:
        raise SafetyError(changed)
    try:
        info = target.lstat()
        kind = stat.S_IFMT(info.st_mode)
        expected = saved.get('destination_stamp')
        if kind != stat.S_IFMT(saved['source'][0]) or (expected and destination_stamp(info) != expected):
            raise SafetyError(changed)
        if stat.S_ISDIR(kind):
            if is_link(target):
                raise SafetyError(changed)
            with engine.checking_folder(target, 'destination'):
                children = {child.name: child for child in target.iterdir()}
            mapping = saved.get('target_names', {})
            if set(children) != {mapping.get(name, name) for name in saved['children']}:
                raise SafetyError(changed)
            for name in saved['children']:
                verify_published_copy(engine, job, index, children[mapping.get(name, name)], relative / name)
        elif stat.S_ISLNK(kind):
            if os.readlink(target) != saved.get('link'):
                raise SafetyError(changed)
        elif stat.S_ISREG(kind) and 'digest' in saved:
            verify_saved_file(engine, target, saved['source'][1], saved['digest'])
        else:
            raise SafetyError(changed)
        if expected and destination_stamp(target.lstat()) != expected:
            raise SafetyError(changed)
    except FileNotFoundError as error:
        raise SafetyError(changed) from error
    if not stat.S_ISDIR(kind):
        engine.transfer_metrics['resume_files_checked'] += 1
        engine.report_transfer('resuming', target.name)


def verify_move_source(engine, job, index, source, origin=None):
    """Never remove a source that changed after its checkpointed copy."""
    origin = origin or Path(job['roots'][index]['source'])
    saved = engine.transfers.file(job['id'], index, source.relative_to(origin).as_posix())
    engine.check_cancel()
    info = source.lstat()
    if (not saved or not saved['complete'] or signature(info) != saved['source']
            or (saved.get('original_identity') and source == Path(job['roots'][index]['source'])
                and publication_identity(source) != saved['original_identity'])):
        raise SafetyError(f'Quelle seit Kopie geändert; bleibt erhalten / Changed source retained: {source}')
    if stat.S_ISDIR(info.st_mode):
        with engine.checking_folder(source, 'source'):
            children = sorted(child.name for child in source.iterdir())
        if children != saved['children']:
            raise SafetyError(f'Quellordner geändert; bleibt erhalten / Changed source retained: {source}')
        for name in saved['children']:
            verify_move_source(engine, job, index, source / name, origin)
    elif stat.S_ISREG(info.st_mode) and digest_file(engine, source) != saved['digest']:
        raise SafetyError(f'Quellinhalt geändert; bleibt erhalten / Changed source retained: {source}')
    elif stat.S_ISLNK(info.st_mode) and os.readlink(source) != saved.get('link'):
        raise SafetyError(f'Quellverknüpfung geändert; bleibt erhalten / Changed source retained: {source}')


def remove_move_backup(engine, job, index, path, origin):
    engine.check_cancel()
    saved = engine.transfers.file(job['id'], index, path.relative_to(origin).as_posix())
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
        verify_move_source(engine, job, index, path, origin)
        path.unlink()


def remove_move_container(engine, container, guards, version):
    if not exists(container):
        return
    try:
        container.rmdir()
    except FileNotFoundError:
        if not version or version['external'] or version['scope']['kind'] != 'pcloud':
            raise
        from . import cloud_trash

        scope = version['scope']
        parent = version['relative'].rpartition('/')[0]

        def current_stamp():
            verify_mounts(guards)
            digest = cloud_trash.configuration_digest(Path(scope['config']), version['identity_remote'], 'pcloud')
            if digest != version['stamp'][0]:
                raise SafetyError(cloud_trash.CHANGED)
            return cloud_trash.fresh_stamp(scope, parent, container.name, engine.cancel, allow_missing=True)

        initial = current_stamp()
        if initial is None:
            return
        if not initial[1]:
            raise SafetyError(cloud_trash.CHANGED)
        # pCloud's mounted directory can report ENOENT immediately after the
        # backup file is removed. Recheck the same provider folder before
        # retrying only the non-recursive removal of the empty container.
        for delay in (.25, 1, 2, 3):
            engine.cancel.wait(delay)
            engine.check_cancel()
            current = current_stamp()
            if current is None:
                return
            if current[:2] != initial[:2]:
                raise SafetyError(cloud_trash.CHANGED)
            try:
                container.rmdir()
                return
            except FileNotFoundError:
                continue
        if current_stamp() is not None:
            raise


def install_move_original(engine, job, index, root, record, backup, target):
    """Exchange the parked original and the verified, independent publication.

    The file checkpoint and publication receipt identify both sides even if
    the process stops between the exchange and saving the new undo record.
    """
    receipt = root.get('publication_receipt') or {}
    copy_id = receipt.get('identity')
    if sys.platform != 'linux' or not copy_id or not receipt.get('previous'):
        return
    saved = engine.transfers.file(job['id'], index, '.')
    original = saved.get('original_identity') if saved else None
    if not original:
        return
    changed = 'Verschiebe-Zwischenstand geändert. / Move staging changed.'
    if (not saved.get('complete') or original == copy_id
            or record.get('publication_identity') not in (copy_id, original)):
        raise SafetyError(changed)
    if publication_identity(target) == copy_id:
        if (publication_identity(backup) != original or record['snapshot'] != receipt['snapshot']
                or recorded_snapshot(record, target, engine.check_cancel) != receipt['snapshot']):
            raise SafetyError(changed)
        verify_move_source(engine, job, index, backup, backup)
        engine.check_cancel()
        if publication_identity(backup) != original or publication_identity(target) != copy_id:
            raise SafetyError(changed)
        from .operations import exchange_local_files
        if not exchange_local_files(backup, target):
            return  # Unsupported filesystem: retain ordinary copy-and-remove semantics.
    if publication_identity(target) != original or (
            exists(backup) and publication_identity(backup) != copy_id):
        raise SafetyError(changed)
    if record['publication_identity'] == copy_id:
        if (not exists(backup) or signature(target.lstat()) != saved['source']
                or destination_stamp(backup.lstat()) != saved['destination_stamp']):
            raise SafetyError(changed)
        snapshot = fingerprint(target, engine.check_cancel, file_digests={'.': saved['digest']})
        with engine.history_lock:
            record.update(publication_identity=original, snapshot=snapshot)
            engine.save()


def finish_move(engine, job, index, root, operation, guards, scope=None):
    source, target = Path(root['source']), Path(root['target'])
    record = next(row for row in operation['records'] if row['destination'] == str(target))
    if root['status'] == 'published':
        if record['snapshot'] is None:
            raise SafetyError('Ziel nicht verifizierbar; Quelle bleibt erhalten / Unverifiable target; source retained')
        receipt = cloud_readback.verify(engine, job, index, target, scope) if scope is not None else None
        verify_move_source(engine, job, index, source)
        if version := job.get('cloud_sources', {}).get(str(source)):
            from .cloud_read import verify_transfer
            verify_transfer(version, engine.source_tree, engine.cancel, engine.check_cancel)
        if receipt is not None:
            cloud_readback.confirm_metadata(engine, scope, target, receipt)
            cloud_readback.remember_publication(engine, record, scope, receipt)
        onedrive_return = None
        if (sys.platform.startswith('linux') and scope is None and version and version.get('profile')
                and not version['external'] and version['scope']['kind'] == 'onedrive' and not version['stamp'][2]):
            from .onedrive_move_undo import binding

            onedrive_return = binding(engine, version)
        predecessor = engine.verify_move_predecessor(operation, source, target) if scope is None else None
        engine.check_cancel()
        verify_mounts(guards)
        container = Path(tempfile.mkdtemp(prefix='.OpenCommanderMove-', dir=source.parent))
        root.update(status='source-moving', source_backup=str(container / source.name))
        engine.transfers.save(job)
        rename_new(source, container / source.name)
        root['status'] = 'cleanup'
        with engine.history_lock:
            record['kind'] = 'move'
            record['source_backup'] = root['source_backup']
            if scope and record.get('backup'):
                from .cross_cloud_move import binding
                if retained := binding(job, source, scope):
                    record['cross_cloud'] = retained
                    root['originals_retained'] = True
            if onedrive_return is not None:
                record['onedrive_return'] = onedrive_return
            if predecessor is not None:
                record['move_predecessor'] = predecessor
            engine.save()
        engine.transfers.save(job)
    elif scope is not None and not record.get('cloud_publication', {}).get('stamps'):
        receipt = cloud_readback.verify(engine, job, index, target, scope)
        cloud_readback.remember_publication(engine, record, scope, receipt)
    backup = Path(root['source_backup'])
    if backup.parent.parent != source.parent or not backup.parent.name.startswith('.OpenCommanderMove-') or backup.name != source.name or is_link(backup.parent):
        raise SafetyError('Ungültiger Verschiebe-Zwischenstand / Invalid move recovery path')
    if scope is None:
        install_move_original(engine, job, index, root, record, backup, target)
    # A restart must verify the only published original before continuing cleanup.
    snapshot = recorded_snapshot(record, target, engine.check_cancel)
    if snapshot != record['snapshot'] or snapshot is None:
        changed = 'Ziel geändert; Quellkopie bleibt erhalten / Changed target; source backup retained'
        proof = record.get('cloud_publication') or {}
        if (snapshot is None or record['snapshot'] is None or record.get('snapshot_version') != 2
                or not scope or scope['kind'] != 'drive' or scope.get('external_config') or proof.get('scope') != scope
                or not (proof.get('stamps') or {}).get('.', ('', '', False))[2]):
            raise SafetyError(changed)
        # Drive's mounted folder metadata can settle after provider readback.
        # Keep the original provider tree and require matching mounted bytes.
        try:
            cloud_readback.verify_managed_drive_folder(engine, target, proof)
        except UndoConflict:
            raise SafetyError(changed) from None
        if recorded_snapshot(record, target, engine.check_cancel) != snapshot:
            raise SafetyError(changed)
        with engine.history_lock:
            record['snapshot'] = snapshot
            engine.save()
    engine.report_transfer('cleanup', source.name)
    verify_mounts(guards)
    if scope is not None:
        proof = record['cloud_publication']
        if proof['scope'] != scope:
            raise SafetyError(cloud_readback.UNCONFIRMED)
        cloud_readback.confirm_metadata(engine, scope, target, proof['stamps'])
    if record.get('cross_cloud'):
        from .cross_cloud_move import verify_originals
        verify_move_source(engine, job, index, backup, backup)
        verify_originals(engine, record)
        return
    if exists(backup):
        receipt = root.get('publication_receipt') or {}
        if (receipt.get('identity') and record.get('publication_identity') != receipt['identity']
                and publication_identity(backup) != receipt['identity']):
            raise SafetyError('Verschiebe-Zwischenstand geändert. / Move staging changed.')
        remove_move_backup(engine, job, index, backup, backup)
    remove_move_container(engine, backup.parent, guards, job.get('cloud_sources', {}).get(str(source)))
    with engine.history_lock:
        record.pop('source_backup', None)
        engine.save()


def verify_drive_folder_destination(engine, job, index, target, tree):
    error = 'Die bestätigte Google-Ordnerkopie fehlt am Ziel. / Verified Google folder copy missing at destination.'
    for relative, stamp in tree['stamps'].items():
        engine.check_cancel()
        item = target / relative
        saved = engine.transfers.file(job['id'], index, relative)
        if saved is None or not saved['complete'] or is_link(item):
            raise SafetyError(error)
        if stamp[2]:
            if not item.is_dir() or sorted(child.name for child in item.iterdir()) != tree['children'][relative]:
                raise SafetyError(error)
        elif item.lstat().st_size != saved['source'][1] or digest_file(engine, item) != saved['digest']:
            raise SafetyError(error)


def native_destination(engine, job, index, root, operation, tree=None):
    """Keep an Undo-capable copy receipt before changing the Drive source."""
    from .google_relocation import verify_destination_scope

    binding = job.get('target_config')
    verify_destination_scope(binding)
    target = Path(root['target'])
    if tree is None:
        proof = job.get('prepared_exports', {}).get(str(index))
        if proof is None or target.lstat().st_size != proof['size'] or digest_file(engine, target) != proof['sha256']:
            raise SafetyError('Der bestätigte Google-Export fehlt am Ziel. / Verified Google export missing at destination.')
    record = next((row for row in operation['records'] if row['destination'] == str(target)), None)
    if record is None:
        scope = cloud_readback.target_scope(job)
        publication = dict(scope=scope, stamps=None) if scope is not None else None
        engine.record(operation, root['source'], target, 'copy', root.get('backup'), cancellable=True,
                      cloud_publication=publication)
        record = operation['records'][-1]
    if tree is not None and not record.get('native_folder_verified'):
        verify_drive_folder_destination(engine, job, index, target, tree)
    if record['snapshot'] is None or recorded_snapshot(record, target, engine.check_cancel) != record['snapshot']:
        raise SafetyError('Ziel geändert; die Google-Quelle ist geschützt. / Destination changed; Google source protected.')
    if record['backup']:
        snapshot = recorded_snapshot(record, Path(record['backup']), engine.check_cancel)
        if snapshot is None or ('native_backup_snapshot' in record and record['native_backup_snapshot'] != snapshot):
            raise SafetyError('Sicherung der ersetzten Datei hat sich geändert. / Replaced-file backup changed.')
        record['native_backup_snapshot'] = snapshot
    if tree is not None:
        record['native_folder_verified'] = True
    record['native_destination'] = binding
    engine.save()
    return record


class DownloadDestinationOffline(SafetyError):
    """A cloud download is waiting for its original destination mount."""


def verify_download_destination(job):
    for guard in job['guards']:
        expected = guard['mount']
        if guard['path'] != job['directory'] or not expected:
            continue
        current = mount_identity(guard['path'])
        if not same_volume(expected, current) and (not current or current['root'] != expected['root']):
            raise DownloadDestinationOffline(
                'Ziellaufwerk getrennt. Ursprüngliches Ziel wieder verbinden. / '
                'Destination disconnected. Reconnect the original destination.')
        verify_mounts([guard])


def discard(engine, identifier, *, elapsed=0):
    engine.transfers.request_cancel(identifier)
    try:
        _discard(engine, identifier, elapsed)
    except Exception as error:
        job = engine.transfers.get(identifier)
        if job:
            if isinstance(error, DownloadDestinationOffline):
                block_transfer(job, error)
            else:
                job.update(status='blocked', error=str(error))
            engine.transfers.save(job)
        raise


def verify_mounts(guards, *, sources=()):
    for guard in guards:
        expected = guard['mount']
        current = mount_identity(guard['path'])
        if same_volume(expected, current):
            continue
        if expected and expected.get('filesystem') == 'fuse.rclone' and (
                not current or current.get('root') != expected['root']):
            raise SafetyError(f'{ONLINE_DRIVE_DISCONNECTED} Wieder verbinden und danach Fortsetzen wählen; '
                              'der Kopierstand bleibt gespeichert. / Reconnect the online drive, then resume; saved progress is retained: ' +
                              guard['path'])
        if guard['path'] in sources:
            # Report a different drive only when both filesystem identifiers
            # are known. A missing identifier is not proof of replacement.
            uuid = (expected or {}).get('volume', {}).get('uuid')
            if uuid and expected.get('root'):
                if not current or current.get('root') != expected['root']:
                    raise SafetyError('Quelllaufwerk nicht verbunden. Original wieder verbinden. / '
                                      'Source drive disconnected. Reconnect the original source drive: ' + guard['path'])
                current_uuid = current.get('volume', {}).get('uuid')
                if current_uuid and current_uuid != uuid:
                    raise SafetyError('Anderes Quelllaufwerk verbunden. Original wieder verbinden. / '
                                      'Different source drive connected. Reconnect the original source drive: ' + guard['path'])
            raise SafetyError('Quelllaufwerk fehlt oder wurde ersetzt. Ursprüngliches Quelllaufwerk wieder verbinden. / '
                              'Source drive missing or replaced. Reconnect the original source drive: ' + guard['path'])
        if expected and expected.get('filesystem') == 'exfat':
            uuid = expected.get('volume', {}).get('uuid')
            if uuid and expected.get('root'):
                if not current or current.get('root') != expected['root']:
                    raise SafetyError('Ziellaufwerk nicht verbunden. Original wieder verbinden. / '
                                      'Destination drive disconnected. Reconnect the original destination drive: ' + guard['path'])
                current_uuid = current.get('volume', {}).get('uuid')
                if current_uuid and current_uuid != uuid:
                    raise SafetyError('Anderes Ziellaufwerk verbunden. Original wieder verbinden. / '
                                      'Different destination drive connected. Reconnect the original destination drive: ' + guard['path'])
        raise SafetyError(f'Laufwerk fehlt oder wurde ersetzt / Drive missing or replaced: {guard["path"]}')


def new_operation(engine, job):
    if extraction := job.get('extraction'):
        operation = engine.begin('extract')
        operation['inputs'] = extraction['inputs']
        operation['archive_failures'] = extraction['failures']
    elif archive := job.get('archive'):
        operation = engine.begin('zip')
        operation['inputs'] = archive['inputs']
    elif 'new_folder' in job:
        operation = engine.begin('mkdir')
    elif 'new_file' in job:
        operation = engine.begin('new_file')
    elif job.get('cloud_duplicate'):
        operation = engine.begin('duplicate')
    else:
        operation = engine.begin('move' if job.get('move') else 'copy')
    return operation


def committed_progress(job, operation):
    """Only a completed history write after cleanup can supersede cancellation."""
    receipt = job.get('completion')
    roots = job.get('roots')
    if (not receipt or not roots or not operation or operation.get('error') or
            operation.get('paused') or receipt.get('operation') != operation['id'] or
            job.get('operation') != operation['id'] or
            operation['label'] not in ('copy', 'move') or job.get('external_unverified')):
        return None
    records = {record['destination']: record for record in operation['records']}
    if (len(records) != len(roots) or len(records) != len(operation['records']) or
            set(records) != {root.get('target') for root in roots}):
        return None
    scope = cloud_readback.target_scope(job)
    for root in roots:
        record = records.get(root.get('target'))
        if (root['status'] != 'done' or not record or record.get('reverted') or
                record['source'] != root['source'] or record['kind'] != operation['label'] or
                record.get('snapshot') is None):
            return None
        publication = record.get('cloud_publication') or {}
        if scope and (publication.get('scope') != scope or not publication.get('stamps')):
            return None
    files = sum(root['files'] for root in roots)
    progress = dict(receipt['progress'], phase='complete', files_done=files, files_total=files)
    progress.setdefault('name', '')
    if all(type(root.get('size')) is int and root['size'] >= 0 for root in roots):
        size = sum(root['size'] for root in roots)
        progress.update(bytes_done=size, bytes_total=size)
    else:
        progress.update(bytes_unknown=True, bytes_done=0, bytes_total=0)
    return progress


def confirm_published_download(engine, job, operation, elapsed):
    verify_download_destination(job)
    if operation is None:
        operation = new_operation(engine, job)
        job['operation'] = operation['id']
        engine.transfers.save(job)
    reader = engine.fork()
    reader.transfer_metrics = dict(resume_bytes_checked=0, resume_files_checked=0)
    for index, root in enumerate(job['roots']):
        target = Path(root['target'])
        if target.parent != Path(job['directory']):
            raise SafetyError('Invalid copy destination')
        stage = staging_for(job, root)
        receipt = root.get('publication_receipt') or {}
        record = next((row for row in operation['records'] if row['destination'] == str(target)), None)
        if record is not None:
            if (not record.get('snapshot') or recorded_snapshot(record, target, reader.check_cancel,
                                                               state=engine.state_dir) != record['snapshot']):
                raise SafetyError(f'Kopiertes Ziel geändert / Published copy changed: {target}')
        else:
            snapshot = verified_publication(root, stage, target) if receipt.get('identity') else None
            if snapshot is None:
                verify_published_copy(reader, job, index, target)
            reader.record(operation, root['source'], target, 'copy', root.get('backup'), cancellable=True,
                          expected_snapshot=snapshot, expected_identity=receipt.get('identity'),
                          expected_backup=receipt.get('previous'))
        if exists(stage) and not root.get('backup'):
            remove_completed_stage(root, stage)
        root['status'] = 'done'
        engine.transfers.save(job)
    clean_downloads(engine, job)
    with engine.history_lock:
        for key in ('error', 'error_key', 'paused'):
            operation.pop(key, None)
        finish_history(engine, job, operation)
    job['completion'] = dict(operation=operation['id'], progress=job.get('progress') or {})
    engine.transfers.save(job)
    progress = committed_progress(job, operation)
    if progress is None:
        raise SafetyError('Kopierbeleg unvollständig. / Completed copy receipt is incomplete.')
    engine.transfers.finish(job, 'complete', progress=progress, elapsed=elapsed,
                            notice='\n'.join(operation.get('warnings', [])))


def _discard(engine, identifier, elapsed):
    from . import cloud_targets, cloud_trash, extract_upload, google_documents, zip_upload

    job = engine.transfers.get(identifier)
    if job is None:
        return
    if job.get('inventory_stage'):
        from .early_copy import discard_named
        discard_named(engine.transfers, job)
    extraction = job.get('extraction')
    operation = next((row for row in engine.history if row['id'] == job.get('operation')), None)
    roots = job.get('roots') or []
    if (job.get('recover_cloud_download') and not job.get('external_unverified') and roots
            and all(root.get('staging') and root['status'] in ('published', 'done') for root in roots)):
        return confirm_published_download(engine, job, operation, elapsed)
    if (job.get('move') and operation and len(operation['records']) == len(job.get('roots') or []) == 1
            and operation['records'][0].get('cross_cloud') and not job.get('completion')):
        from .cross_cloud_move import verify_completed

        root, = job['roots']
        record, = operation['records']
        if (root['status'] not in ('cleanup', 'done') or root.get('source_backup') != record['source_backup']
                or root.get('backup') != record['backup'] or record.get('reverted')
                or record['source'] != root['source'] or record['destination'] != root['target']
                or record['kind'] != operation['label'] or operation['label'] != 'move'
                or job.get('errors') or job.get('external_unverified')):
            raise SafetyError(cloud_readback.UNCONFIRMED)
        saved = Path(record['source_backup'])
        verify_completed(engine, record)
        verify_move_source(engine, job, 0, saved, saved)
        with engine.history_lock:
            for key in ('error', 'error_key', 'paused'):
                operation.pop(key, None)
            finish_history(engine, job, operation)
        root['status'] = 'done'
        job['completion'] = dict(operation=operation['id'], progress=job.get('progress') or {})
        engine.transfers.save(job)
    if progress := committed_progress(job, operation):
        engine.transfers.finish(job, 'complete', progress=progress, elapsed=elapsed,
                                notice='\n'.join(operation.get('warnings', [])))
        return
    if any(root.get('staging') and root['status'] != 'done' for root in job.get('roots') or []):
        for guard in job['guards']:
            if guard['path'] == job['directory'] and not same_volume(guard['mount'], mount_identity(guard['path'])):
                raise SafetyError('Ziellaufwerk zum Entfernen des Zwischenstands verbinden / Reconnect destination to discard partial copy')
        if extraction is not None:
            cloud_trash.verify_directory(extraction['scope'], engine.fork().cancel)
    for index, root in enumerate(job.get('roots') or []):
        if not root.get('staging') or root['status'] == 'done':
            continue
        stage = staging_for(job, root)
        receipt = root.get('publication_receipt') or {}
        if receipt.get('previous') and root['status'] == 'publishing':
            resume_replacement(engine.fork(), job, root, stage, Path(root['target']), cancel=True)
        if root['status'] in ('published', 'renamed'):
            if operation is None:
                operation = new_operation(engine, job)
                job['operation'] = operation['id']
                engine.transfers.save(job)
            folder = root['source'] in job.get('drive_folders', {})
            if job.get('native_move') and (folder or root['source'] in job.get('exports', {})):
                # A published Drive export still needs a verified Undo receipt.
                tree = engine.transfers.drive_tree(job['id'], index) if folder else None
                if folder and tree is None:
                    raise SafetyError('Google-Ordnerbeleg fehlt. / Google folder proof missing.')
                reader = engine.fork()
                record = native_destination(reader, job, index, root, operation, tree)
                if (publication := record.get('cloud_publication')) and publication['stamps'] is None:
                    reader.transfer_metrics = {}
                    target = Path(root['target'])
                    scope = publication['scope']
                    stamps = cloud_readback.verify(reader, job, index, target, scope)
                    cloud_readback.remember_publication(reader, record, scope, stamps)
            elif not any(record['destination'] == root['target'] for record in operation['records']):
                if receipt.get('previous'):
                    target = Path(root['target'])
                    snapshot = verified_publication(root, stage, target)
                    engine.fork().record(operation, root['source'], target, 'copy', root['backup'], cancellable=True,
                                         expected_snapshot=snapshot, expected_identity=receipt['identity'],
                                         expected_backup=receipt['previous'])
                    continue  # Keep the verified backup for Undo.
                # Cancellation must not spend hours hashing an already published
                # folder. Retain its history, but never allow unverified undo.
                with engine.history_lock:
                    source = root['target'] if 'archive' in job or cloud_targets.creation_name(job) else root['source']
                    if extraction is not None:
                        source = extraction['artifacts'][source]['origin']
                    operation['records'].append(dict(source=source, destination=root['target'],
                        kind='move' if root['status'] == 'renamed' else 'copy', backup=root.get('backup'), snapshot=None, reverted=False))
                    engine.save()
        # Displaced originals and ambiguous publication are retained for recovery.
        if root['status'] in ('publishing', 'renaming', 'source-moving'):
            raise SafetyError(f'Unterbrochene Veröffentlichung prüfen / Inspect interrupted publication: {root["target"]}\n{stage}')
        if root['status'] == 'cleanup':
            raise SafetyError('Verschobene Daten sind am Ziel; Quellbereinigung bleibt gespeichert. Fortsetzen zum Abschließen. / Move cleanup saved; resume to finish')
        if exists(stage / 'previous'):
            continue
        if root['status'] == 'published' and root.get('cloud_stage_id'):
            clean_exclusive_onedrive_stage(engine.fork(), cloud_readback.target_scope(job), stage, root)
        elif exists(stage):
            shutil.rmtree(stage, ignore_errors=False)
    google_documents.clean_job(engine, job)
    dropbox_exports.clean_job(engine, job)
    clean_downloads(engine, job)
    zip_upload.clean(engine, job)
    extract_upload.clean(engine, job)
    cloud_targets.clean_creation(engine, job)
    if job.get('native_move') and operation and operation['records'] and all(
            record['kind'] == 'copy' and not record.get('drive_source') for record in operation['records']):
        with engine.history_lock:
            operation['label'] = 'copy'
            engine.save()
    unverified = bool(operation and any(record.get('snapshot') is None or
                     (record.get('cloud_publication') and record['cloud_publication'].get('stamps') is None)
                     for record in operation['records']))
    engine.transfers.finish(job, 'cancelled', progress=engine.transfer_metrics, elapsed=elapsed,
                            unverified_publication=unverified)


def finish_history(engine, job, operation):
    if job.get('errors'):
        with engine.history_lock:
            operation['transfer_errors'] = list(job['errors'])
    engine.finish(operation)


class OneDriveFolderVerificationPending(SafetyError):
    """The published folder still needs provider readback before Undo."""


def block_transfer(job, error):
    message = str(error)
    offline = isinstance(error, DownloadDestinationOffline)
    job.update(status='paused' if offline else 'blocked', error=message, last_error=message)
    if offline:
        job['waiting_destination'] = True
    else:
        job.pop('waiting_destination', None)
    failure = dict(time=time.time(), message=message)
    if key := transfer_error_key(job, error):
        failure['key'] = key
    job['errors'] = (job.get('errors', []) + [failure])[-20:]


class StagingOwnershipError(PermissionError):
    """The external write cache has no durable private staging receipt."""


class UploadError(OSError):
    """An exact provider write receipt was available for the failed file."""


def transfer_error_key(job, error):
    if isinstance(error, DownloadDestinationOffline):
        return 'transfer_error_connection'
    if isinstance(error, ClosedNetworkWriter):
        return 'transfer_writer_closed'
    if isinstance(error, StagingOwnershipError):
        return 'transfer_error_external_stage'
    if isinstance(error, UploadError):
        if error.errno == errno.EFBIG:
            return 'transfer_error_upload_size'
        if error.errno == errno.EAGAIN:
            return 'transfer_error_upload_limit'

    from .cloud_trash import CloudConnectionChanged
    if isinstance(error, CloudConnectionChanged):
        return 'transfer_error_cloud_binding'
    if isinstance(error, OneDriveFolderVerificationPending):
        return 'transfer_error_onedrive_folder_unverified'
    from .filesystem import NTFS_FUSE, remote_filesystem

    if isinstance(error, SafetyError) and str(error).startswith(ONLINE_DRIVE_DISCONNECTED):
        return 'transfer_error_connection'
    key = history_error_key(error)
    if key or not isinstance(error, OSError):
        return key
    if error.errno in CONNECTION_ERRORS:
        return 'transfer_error_connection'
    if error.errno not in (errno.EIO, errno.ETIMEDOUT, errno.ENOTCONN):
        return None
    affected = [Path(os.fsdecode(path)) for path in (error.filename, error.filename2) if path]
    for guard in job.get('guards', []):
        mount = guard.get('mount') or {}
        if (remote_filesystem(mount.get('filesystem') or '') and
                (not affected or any(path.is_relative_to(mount['root']) for path in affected))):
            # Mounted providers can map connection, permission or quota
            # failures to the same EIO. Keep the diagnosis conditional.
            return 'transfer_error_remote_io' if error.errno == errno.EIO else 'transfer_error_connection'
    if sys.platform == 'linux' and error.errno == errno.EIO and affected:
        for guard in job.get('guards', []):
            mount = guard.get('mount') or {}
            if (mount.get('filesystem') in ('ntfs3', 'ntfs', *NTFS_FUSE, 'exfat', 'vfat')
                    and any(path.is_relative_to(mount['root']) for path in affected)):
                return 'transfer_error_disk_io'
    return None


def transfer(engine, identifier):
    store = engine.transfers
    job = store.get(identifier)
    if job is None:
        return
    if job.get('cancel_pending'):
        return discard(engine, identifier)
    operation = None
    drop = job.get('drop')
    resume_paper_exports = bool(job.get('dropbox_exports'))
    started = time.monotonic()
    move = job.get('move', False)
    engine.source_tree = None
    engine.early_copy = None
    try:
        engine.check_cancel()
        from . import cloud_read, cloud_targets, cloud_trash, extract_upload, google_documents, google_relocation, zip_upload
        archive = job.get('archive')
        extraction = job.get('extraction')
        exports = job.get('exports', {})
        drive_folders = job.get('drive_folders', {})
        cloud_sources = job.get('cloud_sources', {})
        cloud_target = job.get('cloud_target')
        copy_suffix = {'de': ' Kopie', 'en': ' copy'}.get(job.get('cloud_duplicate'), '')
        creation = cloud_targets.creation_name(job)
        creation_folder = 'new_folder' in job
        destination_scope = cloud_readback.target_scope(job)
        allow_alternate_name = allows_alternate_name(job)
        native_move = job.get('native_move') is True
        resumed_native_exports = set(job.get('prepared_exports', ())) if native_move else set()
        drive_roots = exports.keys() | drive_folders.keys()
        if ((native_move and (not move or not drive_roots or not drive_roots.issubset(job['sources']) or
                             not exports.keys().isdisjoint(drive_folders))) or
                (move and drive_roots and not native_move)):
            raise SafetyError(google_documents.MOVE_REQUIRES_ORIGINAL)
        if native_move:
            google_relocation.verify_destination_scope(job.get('target_config'))
        if job.get('recover_cloud_download'):
            verify_download_destination(job)
            job.pop('waiting_destination', None)
        verify_mounts(job['guards'], sources=set(job['sources']))
        if job.get('inventory_stage'):
            from .early_copy import discard_named
            discard_named(store, job)
        component_budget = prepare_component_budget(job)
        guards_by_path = {guard['path']: guard for guard in job['guards']}
        directory = Path(job['directory'])
        if drop is not None:
            verify_drop(drop, directory, job['sources'] if job['roots'] is None else (), guards=guards_by_path)
        if not directory.is_dir():
            raise NotADirectoryError(str(directory))
        if canonical_path(directory) == canonical_path(engine.state_dir) or canonical_path(engine.state_dir) in canonical_path(directory).parents:
            raise SafetyError('The recovery profile cannot be a destination')
        if cloud_target is not None:
            cloud_trash.verify_directory(cloud_target['scope'], engine.cancel)
        if creation:
            cloud_targets.prepare_creation(engine, job)
        if archive is not None:
            zip_upload.verify_target(job, engine.cancel)
            if job['roots'] is None or any(root['status'] != 'done' for root in job['roots']):
                zip_upload.prepare(engine, job)
        if extraction is not None:
            cloud_trash.verify_directory(extraction['scope'], engine.cancel)
            extract_upload.prepare(engine, job)
        if job['roots'] is None:
            sources = selected_roots(job['sources'])
            if move:
                engine.protect_state(sources)
            ordinary = [source for source in sources if str(source) not in exports]
            for source in ordinary:
                version = cloud_sources.get(str(source))
                if version is None or version['stamp'][2]:
                    validate_target(source, directory)
            ordinary = [source for source in ordinary if str(source) not in drive_folders and str(source) not in cloud_sources]
            if (sys.platform == 'linux' and hasattr(os, 'O_TMPFILE') and not move and
                    not (archive or extraction or cloud_target or job.get('legacy_staging')) and
                    ordinary and len(ordinary) == len(sources) and
                    all(stat.S_ISDIR(path.lstat().st_mode) for path in ordinary) and
                    all(supports_inventory_source(path) for path in ordinary)):
                source_device = ordinary[0].stat().st_dev
                if has_stable_publication_inode(directory):
                    from .early_copy import EarlyCopy
                    engine.early_copy = EarlyCopy(directory, engine.cancel, source_device)
                elif (job['conflict'] == 'keep' and not job.get('replacements') and
                      (mount := local_copy_mount(directory)) and is_ntfs_mount(mount)):
                    from .early_copy import prepare_named
                    engine.early_copy = prepare_named(store, job, directory, mount, engine.cancel, source_device)
            totals = ({sources[0]: tuple(job['legacy_totals'])} if job.get('legacy_totals') is not None
                      else engine.plan_transfer(ordinary))
            roots = []
            for index, source in enumerate(sources):
                origin = str(source)
                selection = exports.get(origin) or drive_folders.get(origin)
                if selection is not None:
                    engine.report_transfer('planning', source.name)
                    if native_move:
                        pins = job.setdefault('native_source_pins', {})
                        if str(index) not in pins:
                            pins[str(index)] = google_relocation.export_identity(engine, selection)
                            store.save(job)
                    if origin in drive_folders:
                        totals[source] = google_documents.plan_folder(engine, job, index, selection)
                    else:
                        _, size = google_documents.job_source(engine, job, index, source)
                        totals[source] = (size, 1)
                elif version := cloud_sources.get(origin):
                    engine.report_transfer('planning', source.name)
                    tree = None
                    if version['stamp'][2]:
                        tree = store.drive_tree(identifier, index)
                        if tree is None:
                            tree = cloud_read.read_transfer_tree(version, engine.cancel, engine.check_cancel)
                            store.save_drive_tree(identifier, index, tree)
                        files = [stamp[3] for stamp in tree['stamps'].values() if not stamp[2]]
                    else:
                        files = [version['stamp'][3]]
                    provider_exports = cloud_read.export_versions(version, tree)
                    if provider_exports and move:
                        raise SafetyError(dropbox_exports.COPY_REQUIRED)
                    size = sum(max(0, size) for size in files)
                    for relative, export in provider_exports.items():
                        size += dropbox_exports.prepare_job_file(engine, job, index, relative, export)
                    totals[source] = size, len(files)
                size, files = totals[source]
                roots.append(dict(source=str(source), status='pending', size=size, files=files))
            job['roots'] = roots
            store.save(job)
        operation = next((row for row in engine.history if row['id'] == job.get('operation')), None)
        if operation is None:
            operation = new_operation(engine, job)
            job['operation'] = operation['id']
        else:
            engine.bytes_done = 0
            engine.compatibility_warnings.clear()
            with engine.history_lock:
                operation.pop('paused', None)
                operation.pop('error', None)
                operation.pop('error_key', None)
                if extraction is not None:
                    operation['archive_failures'] = extraction['failures']
        if job.get('external_unverified'):
            engine.compatibility_warnings.add(cloud_targets.UNVERIFIED)
        engine.transfer_metrics = dict(phase='copying', name='', bytes_done=0,
            bytes_resumed=0,
            bytes_total=sum(root['size'] for root in job['roots']),
            files_total=sum(root['files'] for root in job['roots']), files_done=0,
            resume_files_total=0, resume_files_checked=0,
            resume_bytes_total=0, resume_bytes_checked=0)
        download_destination = bool(sys.platform == 'linux' and cloud_sources and not move and destination_scope is None)
        if download_destination:
            engine.transfer_metrics['download_destination'] = True
            job['recover_cloud_download'] = True
        completed = store.completed_totals(identifier)
        credited_roots = set()
        for index, root in enumerate(job['roots']):
            if root['status'] in ('done', 'renamed', 'cleanup'):
                size, files = root['size'], root['files']
                credited_roots.add(index)
            elif root['status'] in ('copying', 'publishing', 'published'):
                size, files = completed.get(index, (0, 0))
                engine.transfer_metrics['resume_files_total'] += files
                engine.transfer_metrics['resume_bytes_total'] += size
            else:
                size = files = 0
            engine.bytes_done += size
            engine.transfer_metrics['files_done'] += files
        engine.transfer_metrics['bytes_resumed'] = engine.bytes_done
        engine.transfer_metrics['files_resumed'] = engine.transfer_metrics['files_done']
        if job.get('error'):
            job['last_error'] = job['error']
        engine.report_transfer('resuming' if engine.transfer_metrics['resume_files_total'] else 'copying')
        job.update(status='running', error=None)
        store.save(job)
        for index, root in enumerate(job['roots']):
            engine.check_cancel()
            source = Path(root['source'])
            if download_destination:
                engine.transfer_metrics['download_destination'] = str(source) in cloud_sources
                engine.transfer_metrics.pop('verify_entries_total', None)
            retain_drive = native_move and root['source'] in drive_roots
            if root['status'] == 'done':
                if root.get('staging') and not root.get('backup'):
                    stage = staging_for(job, root)
                    if exists(stage) and not root.get('cloud_stage_id'):
                        # Publication was recorded before cleanup. A failed
                        # cleanup must not turn into an unchecked success.
                        if guard := guards_by_path.get(job['directory']):
                            verify_mounts([guard])
                        target = Path(root['target'])
                        if target.parent != directory:
                            raise SafetyError('Invalid copy destination')
                        record = next((row for row in operation['records'] if row['destination'] == str(target)), None)
                        if (not record or not record.get('snapshot') or
                                recorded_snapshot(record, target, engine.check_cancel, state=engine.state_dir) != record['snapshot']):
                            raise SafetyError(f'Kopiertes Ziel geändert / Published copy changed: {target}')
                        remove_completed_stage(root, stage)
                continue
            active_guards = [guards_by_path[path] for path in dict.fromkeys((str(source), job['directory']))
                             if path in guards_by_path]
            verify_mounts(active_guards, sources=(str(source),))
            if drop is not None:
                verify_drop(drop, directory, (source,) if root['status'] == 'pending' else (), guards=guards_by_path)
            replacement = job.get('replacements', {}).get(str(source))
            exclusive_cloud_name = bool(cloud_target and
                                        str(source) in cloud_target.get('exclusive_sources', ()))
            keep_both = allow_alternate_name and replacement is None
            onedrive_graph_copy = bool(cloud_target and destination_scope['kind'] == 'onedrive'
                                       and not destination_scope.get('external_config')
                                       and not move and not creation and replacement is None
                                       and (exclusive_cloud_name or (sys.platform == 'linux' and not copy_suffix
                                            and rclone_mount(directory) is not None)))
            expected_snapshot = None
            if root['status'] == 'publishing':
                # On tracked local filesystems a Keep Both publication cannot
                # have committed while its original payload is still staged.
                stage = staging_for(job, root)
                target = Path(root['target'])
                if target.parent != directory:
                    raise SafetyError('Invalid copy destination')
                local_conflict = keep_both and root.get('track_destination')
                if root.get('cloud_stage_id') and root.get('cloud_upload_id'):
                    existing = cloud_trash.fresh_stamp(destination_scope, destination_scope['folder'],
                                                       target.name, engine.cancel, allow_missing=True)
                    if existing and existing[0] == root['cloud_upload_id']:
                        root['status'] = 'published'
                        store.save(job)
                if (root.get('publication_receipt') or {}).get('previous'):
                    resume_replacement(engine, job, root, stage, target)
                elif root['status'] == 'publishing' and still_staged(root, stage) and (local_conflict or not exists(target)):
                    root['status'] = 'copying'
                    store.save(job)
            if (root['status'] in ('renaming', 'source-moving') or
                    root['status'] == 'publishing' and not root.get('publication_receipt')):
                raise SafetyError(f'Unterbrochene Veröffentlichung prüfen / Inspect interrupted publication: {root["target"]}\n{root["staging"]}')
            read_source = source
            if extraction is not None and root['status'] in ('pending', 'copying'):
                extract_upload.verify_payload(engine, job, source, source)
            export_proof = archive['proof'] if archive is not None else None
            drive_binding = job.get('drive_files', {}).get(str(source))
            if drive_binding is not None and root['status'] in ('pending', 'copying'):
                google_documents.verify(drive_binding, engine.cancel, engine.check_cancel)
            drive_folder = drive_folders.get(str(source))
            expected_tree = store.drive_tree(identifier, index) if drive_folder is not None else None
            if drive_folder is not None:
                if expected_tree is None:
                    raise SafetyError('Google-Ordnerbeleg fehlt. / Google folder proof missing.')
                if root['status'] in ('pending', 'copying'):
                    google_documents.verify_tree(drive_folder, expected_tree, engine.cancel, engine.check_cancel)
            cloud_version = cloud_sources.get(str(source))
            direct_cloud = bool(cloud_target and cloud_version and not cloud_version['external'] and
                                not destination_scope.get('external_config') and
                                cloud_target.get('profile') == cloud_version.get('profile') and
                                all(destination_scope.get(key) == value for key, value in cloud_version['scope'].items()))
            source_tree = expected_tree
            provider_exports = {}
            if cloud_version is not None:
                if cloud_version['stamp'][2]:
                    source_tree = store.drive_tree(identifier, index)
                    if source_tree is None:
                        raise SafetyError(cloud_trash.CHANGED)
                if root['status'] == 'copying':
                    cloud_read.require_resume_revisions(cloud_version, source_tree, root if not move else None)
                if root['status'] in ('pending', 'copying'):
                    if not move:
                        cloud_read.verify_download_identity(cloud_version, root, engine.cancel, engine.check_cancel,
                                                            tree=source_tree)
                    cloud_read.verify_transfer(cloud_version, source_tree, engine.cancel, engine.check_cancel)
                    provider_exports = cloud_read.export_versions(cloud_version, source_tree)
                    if provider_exports and move:
                        raise SafetyError(dropbox_exports.COPY_REQUIRED)
                    for relative, export in provider_exports.items():
                        dropbox_exports.verify_job_file(engine, job, index, relative, export)
            if str(source) in exports:
                export_proof = job.get('prepared_exports', {}).get(str(index))
                if export_proof is None:
                    raise SafetyError('Google-Exportbeleg fehlt. / Google export proof missing.')
                read_source, _ = google_documents.job_source(engine, job, index, source)
                if str(index) in resumed_native_exports and root['status'] in ('pending', 'copying'):
                    pin = job.get('native_source_pins', {}).get(str(index))
                    if pin is None:
                        raise SafetyError('Google-Quellbeleg fehlt. / Google source proof missing.')
                    google_relocation.verify_unpublished_export(engine, pin, read_source)
            if cloud_target is not None:
                folder = drive_folder is not None or (cloud_version['stamp'][2] if cloud_version else source.is_dir())
            if root['status'] == 'pending':
                preferred = directory / source.name
                if move and source == preferred:
                    root['status'] = 'done'
                    engine.bytes_done += root['size']
                    engine.transfer_metrics['files_done'] += root['files']
                    store.save(job)
                    continue
                replace = replacement is not None or (cloud_target is None and job['conflict'] == 'replace')
                exclusive_zip = archive is not None and job['conflict'] == 'fail'
                if exclusive_zip and exists(preferred):
                    raise ConflictChanged('ZIP-Ziel ist inzwischen vorhanden. / A file now exists at the ZIP destination.')
                if creation or exclusive_cloud_name:
                    target = cloud_targets.free_path(cloud_target, source, directory, engine.cancel, exclusive=True)
                elif exclusive_zip or (replace and source != preferred):
                    target = preferred
                else:
                    if cloud_target is None:
                        if drive_folder is not None:
                            folder = True
                        elif cloud_version is not None:
                            folder = cloud_version['stamp'][2]
                        else:
                            folder = stat.S_ISDIR(native_path(read_source).lstat().st_mode)
                    output_name = source.name
                    if (sys.platform == 'linux' and not move and not replace and allow_alternate_name
                            and not (cloud_version or drive_folder or drive_binding or creation or job.get('legacy_staging'))
                            and (mount := local_copy_mount(directory))):
                        ntfs = is_ntfs_mount(mount) or mount['filesystem'] == 'ntfs'
                        if ntfs or mount['filesystem'] in ('vfat', 'exfat'):
                            from .linux_portable_names import portable_names
                            root['portable_names'] = True
                            output_name = portable_names([source.name]).get(source.name, source.name)
                        if ntfs and folder and job.get('extra_ntfs_checks'):
                            root['ntfs_readback'] = True
                    target = unique_path(directory, output_name, component_budget=component_budget,
                                         copy_suffix=copy_suffix, folder=folder)
                if job.get('legacy_staging'):
                    stage = Path(job['legacy_staging'])
                    if stage.parent != directory or not stage.name.startswith('.OpenCommanderTransfer-') or is_link(stage) or not stage.is_dir():
                        raise SafetyError('Invalid legacy copy staging')
                    if exists(stage / 'previous') or not exists(stage / 'payload') or is_link(stage / 'payload'):
                        raise SafetyError('Legacy staging requires inspection; original or payload not identifiable')
                else:
                    stage = Path(tempfile.mkdtemp(prefix='.OpenCommanderTransfer-', dir=directory))
                    from .filesystem import smb_mount_key
                    if smb_mount_key(directory):
                        root['smb_stage_owner'] = smb_stage_owner(stage)
                root.update(status='copying', staging=str(stage), target=str(target))
                try:
                    store.save(job)
                except PermissionError as error:
                    if not job.get('external_unverified'):
                        raise
                    raise StagingOwnershipError(error.errno, 'Cannot save external staging receipt') from None
                if (move and not retain_drive and replacement is None and not exists(target) and
                        (destination_scope is None or (direct_cloud and same_mount(source, target)))):
                    verify_mounts(active_guards, sources=(str(source),))
                    if drop is not None:
                        verify_drop(drop, directory, (source,), guards=guards_by_path)
                    if cloud_target is not None:
                        target = cloud_targets.free_path(cloud_target, source, directory, engine.cancel, folder=folder)
                        root['target'] = str(target)
                        cloud_read.verify_transfer(cloud_version, source_tree, engine.cancel, engine.check_cancel)
                    root['status'] = 'renaming'
                    store.save(job)
                    try:
                        rename_new(source, target)
                    except FileExistsError:
                        if not keep_both or not has_stable_publication_inode(directory):
                            raise
                        # Use the verified staged move path if a new item won
                        # the race with the direct rename.
                        root.update(status='copying', track_destination=True)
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
            engine.source_tree = source_tree
            if root['status'] == 'copying':
                if 'exfat_source' not in root and not move and not cloud_version:
                    root['exfat_source'] = any(
                        guard['path'] == str(source) and (guard.get('mount') or {}).get('filesystem') == 'exfat'
                        for guard in job['guards'])
                if 'track_destination' not in root:
                    root['track_destination'] = has_stable_publication_inode(directory)
                from .filesystem import smb_mount_key
                engine.smb_copy_context = bool(smb_mount_key(read_source)), bool(smb_mount_key(stage))
                engine.resuming_copy = (job, index, read_source)
                engine.deferred_copy_checks = []
                try:
                    engine.copy_file(read_source, stage / 'payload')
                    pending_checks = engine.deferred_copy_checks
                    engine.deferred_copy_checks = None
                    for saved_source, saved_target in pending_checks:
                        engine.check_cancel()
                        engine.copy_file(saved_source, saved_target)
                finally:
                    engine.deferred_copy_checks = None
                    engine.resuming_copy = None
                    engine.smb_copy_context = None
                engine.check_cancel()
                if creation:
                    cloud_targets.verify_empty_creation(stage / 'payload', folder=creation_folder)
                    checkpoints = store.file_checkpoints(identifier, index)
                    checkpoint = checkpoints.get('.', {})
                    if (set(checkpoints) != {'.'} or not checkpoint.get('complete') or
                            (not creation_folder and checkpoint.get('digest') != cloud_targets.EMPTY_DIGEST)):
                        raise SafetyError(cloud_targets.CREATION_CHANGED)
                if export_proof is not None:
                    copied = store.file(identifier, index, '.') or {}
                    if not copied.get('complete') or copied.get('digest') != export_proof['sha256']:
                        message = ('Gespeichertes ZIP wurde geändert. / The saved ZIP changed.' if archive is not None else
                                   'Google-Export hat sich geändert. / Google export bytes changed.')
                        raise SafetyError(message)
                if drive_binding is not None:
                    google_documents.verify(drive_binding, engine.cancel, engine.check_cancel)
                if drive_folder is not None:
                    google_documents.verify_tree(drive_folder, expected_tree, engine.cancel, engine.check_cancel)
                if cloud_version is not None:
                    cloud_read.verify_transfer(cloud_version, source_tree, engine.cancel, engine.check_cancel)
                    if not move:
                        cloud_read.verify_download_identity(cloud_version, root, engine.cancel, engine.check_cancel,
                                                            publishing=True, tree=source_tree)
                    for relative, export in provider_exports.items():
                        dropbox_exports.verify_job_file(engine, job, index, relative, export,
                                                        recheck_export=resume_paper_exports)
                if os.name == 'posix':
                    from .vfs_writeback import wait_for_publication
                    wait_for_publication(engine, stage / 'payload', lambda: store.file_checkpoints(identifier, index))
                engine.report_transfer('publishing', source.name)
                if root.get('smb_stage_owner') is not None:
                    staging_for(job, root)
                verify_mounts(active_guards, sources=(str(source),))
                if drop is not None:
                    verify_drop(drop, directory, guards=guards_by_path)
                if archive is not None:
                    zip_upload.verify_target(job, engine.cancel, name=target.name, replacement=replacement is not None)
                    if replacement is not None:
                        from .transfer_store import drop_identity
                        current = drop_identity(target, directory=False)
                        if replacement[2:5] != current[2:5]:
                            raise ConflictChanged('ZIP-Ziel wurde geändert. / The ZIP destination changed.')
                        replacement = current
                if extraction is not None:
                    extract_upload.verify_payload(engine, job, source, stage / 'payload')
                    target = extract_upload.publication_target(engine, job, source, directory)
                    root['target'] = str(target)
                if cloud_target is not None:
                    if replacement is None:
                        target = cloud_targets.free_path(cloud_target, source, directory, engine.cancel,
                                                         folder=folder, exclusive=bool(creation) or exclusive_cloud_name,
                                                         copy_suffix=copy_suffix)
                        root['target'] = str(target)
                    else:
                        replacement = cloud_targets.replacement_stamp(cloud_target, source, target, replacement)
                if onedrive_graph_copy:
                    stage_stamp = cloud_trash.fresh_stamp(destination_scope, destination_scope['folder'],
                                                           stage.name, engine.cancel)
                    if not stage_stamp[1]:
                        raise SafetyError(cloud_trash.CHANGED)
                    root['cloud_stage_id'] = stage_stamp[0]
                    folder_path = '/'.join(filter(None, (destination_scope['folder'], stage.name)))
                    root['cloud_upload_id'] = cloud_trash.fresh_stamp(
                        destination_scope, folder_path, 'payload', engine.cancel)[0]
                replace = target != source and (replacement is not None or (cloud_target is None and job['conflict'] == 'replace'))
                confirmed_replace = replace and replacement is not None
                record_publication = (
                    root['track_destination'] and (confirmed_replace or (not replace and not move)) and
                    destination_scope is None and cloud_target is None and
                    archive is None and extraction is None and not job.get('external_unverified')
                )
                retry_keep_both = (keep_both and root['track_destination']) or (
                    onedrive_graph_copy and not exclusive_cloud_name)
                options = {'expected': replacement} if replacement is not None else {}
                if cloud_target is not None and replacement is not None:
                    options['confirm_replace'] = lambda: cloud_targets.verify_replacement(
                        cloud_target, source, target, engine.cancel)
                rejected = set()
                for attempt in range(LOCAL_NAME_ATTEMPTS):
                    if rejected:
                        engine.check_cancel()
                        verify_mounts(active_guards, sources=(str(source),))
                        if drop is not None:
                            verify_drop(drop, directory, guards=guards_by_path)
                        if onedrive_graph_copy:
                            target = cloud_targets.free_path(cloud_target, source, directory, engine.cancel,
                                                             folder=folder, copy_suffix=copy_suffix, rejected=rejected)
                        else:
                            target = unique_path(directory, source.name, occupied=rejected,
                                                 folder=stat.S_ISDIR(native_path(stage / 'payload').lstat().st_mode),
                                                 component_budget=component_budget)
                        root['target'] = str(target)
                    if record_publication:
                        known_previous = (root.get('publication_receipt') or {}).get('previous')
                        receipt = publication_receipt(engine, job, index, stage, target, replacing=confirmed_replace)
                        if known_previous is not None:
                            if receipt is None:
                                raise SafetyError(f'Kopierbeleg fehlt / Copy publication proof missing: {stage}')
                            receipt['previous'] = known_previous
                        root['publication_receipt'] = receipt
                        if confirmed_replace and receipt is not None:
                            def remember_replace(snapshot):
                                if known_previous is not None and known_previous != snapshot:
                                    raise ConflictChanged('Konfliktdatei seit der Auswahl geändert. / Conflict destination changed after the choice.')
                                receipt['previous'] = snapshot
                                root['status'] = 'publishing'
                                store.save(job)
                            options['remember_replace'] = remember_replace
                    if 'remember_replace' not in options:
                        root['status'] = 'publishing'
                        store.save(job)
                    try:
                        if onedrive_graph_copy:
                            publish_exclusive_onedrive(engine, destination_scope, stage, target, root)
                            backup = None
                        else:
                            backup = engine.publish(stage / 'payload', target, replace, **options)
                    except FileExistsError as error:
                        if not still_staged(root, stage):
                            raise
                        if retry_keep_both or extraction is not None or (cloud_target is not None and replacement is None):
                            root['status'] = 'copying'
                            store.save(job)
                        if exclusive_cloud_name:
                            raise ConflictChanged(f'{cloud_targets.NAME_OCCUPIED}\n{target}') from error
                        if not retry_keep_both:
                            raise
                        if attempt + 1 == LOCAL_NAME_ATTEMPTS:
                            raise ConflictChanged(f'{cloud_targets.NAME_OCCUPIED}\n{target}') from error
                        rejected.add(cloud_targets.key(target.name))
                        continue
                    except (Cancelled, ConflictChanged):
                        if (replacement is not None or archive is not None) and still_staged(root, stage):
                            root['status'] = 'copying'
                            store.save(job)
                        raise
                    break
                root.update(status='published', backup=str(backup) if backup else None)
                store.save(job)
                if 'identity' in (root.get('publication_receipt') or {}):
                    expected_snapshot = verified_publication(root, stage, target)
            elif root['status'] in ('publishing', 'published') and root.get('publication_receipt'):
                expected_snapshot = verified_publication(root, stage, target)
            elif root['status'] == 'published' and creation:
                # An unconfirmed creation retries only readback. In particular,
                # copying an empty directory would recreate a missing target.
                cloud_targets.verify_empty_creation(target, folder=creation_folder)
            elif (root['status'] == 'published' and not root.get('cloud_stage_id') and
                  not (retain_drive and drive_folder is not None)):
                verify_published_copy(engine, job, index, target)
            elif root['status'] in ('renamed', 'cleanup'):
                if index not in credited_roots:
                    engine.bytes_done += root['size']
                    engine.transfer_metrics['files_done'] += root['files']
            engine.check_cancel()
            if cloud_version and engine.transfer_metrics.get('download_destination'):
                engine.transfer_metrics.update(verify_bytes_total=root['size'],
                                               verify_entries_total=store.file_checkpoint_count(identifier, index),
                                               verify_entries_checked=0, verify_bytes_checked=0)
            engine.report_transfer('verifying', source.name)
            if retain_drive:
                record = native_destination(engine, job, index, root, operation, expected_tree)
                pin = job.get('native_source_pins', {}).get(str(index))
                if pin is None:
                    raise SafetyError('Google-Quellbeleg fehlt. / Google source proof missing.')
                if expected_tree is not None:
                    pin = dict(pin, folder_digest=google_documents.descendant_digest(expected_tree))
                engine.report_transfer('cleanup', source.name)
                frozen = target if expected_tree is not None else read_source

                def verify_target():
                    native_destination(engine, job, index, root, operation, expected_tree)
                    if destination_scope is not None:
                        stamps = cloud_readback.verify(engine, job, index, target, destination_scope)
                        cloud_readback.remember_publication(engine, record, destination_scope, stamps)

                google_relocation.retain_exported_source(engine, record, pin, frozen, f'{identifier}-{index}', verify_target)
            else:
                record = next((row for row in operation['records'] if row['destination'] == str(target)), None)
                confirm_cloud_target = (destination_scope is not None and not creation and
                                        (root['status'] == 'published' or (direct_cloud and root['status'] == 'renamed')))
                verified_upload = (cloud_readback.verify(engine, job, index, target, destination_scope,
                                                         expected_item_id=root['cloud_upload_id'])
                                   if confirm_cloud_target and (exclusive_cloud_name or root.get('cloud_stage_id')) else None)
                if root.get('cloud_stage_id') and verified_upload is not None:
                    wait_for_onedrive_mount(engine, destination_scope, target)
                cloud_creation = None
                if creation:
                    try:
                        stamps = cloud_readback.verify(engine, job, index, target, destination_scope)
                    except Cancelled:
                        raise
                    except (cloud_readback.CloudError, OSError, SafetyError) as error:
                        if (creation_folder and destination_scope['kind'] == 'onedrive'
                                and root['status'] == 'published' and record is None):
                            raise OneDriveFolderVerificationPending(str(error)) from error
                        raise
                    cloud_targets.verify_empty_creation(target, folder=creation_folder)
                    cloud_creation = dict(scope=destination_scope, stamps=stamps)
                    if record is not None and record.get('cloud_creation') != cloud_creation:
                        raise SafetyError(cloud_readback.UNCONFIRMED)
                receipt = root.get('publication_receipt') or {}
                expected_identity = receipt.get('identity') or receipt.get('directory')
                expected_backup = receipt.get('previous')
                already_recorded = record is not None
                if record is None:
                    origin = extraction['artifacts'][str(source)]['origin'] if extraction is not None else (
                        target if archive is not None or creation else source)
                    proof = {'cloud_creation': cloud_creation} if creation else {}
                    if confirm_cloud_target:
                        proof['cloud_publication'] = dict(scope=destination_scope, stamps=None)
                    if expected_snapshot is not None:
                        proof['expected_snapshot'] = expected_snapshot
                    if expected_identity is not None:
                        proof['expected_identity'] = expected_identity
                    if expected_backup is not None:
                        proof['expected_backup'] = expected_backup
                    engine.record(operation, origin, target,
                                  'move' if root['status'] == 'renamed' else 'copy', root.get('backup'),
                                  cancellable=True, **proof)
                    record = operation['records'][-1]
                elif expected_snapshot is not None and (
                        record['snapshot'] != expected_snapshot or
                        (record.get('publication_identity') or record.get('directory_identity')) != expected_identity or
                        recorded_snapshot(record, target, engine.check_cancel) != expected_snapshot):
                    raise SafetyError(f'Kopiertes Ziel geändert / Published copy changed: {target}')
                if replacement is not None and record['backup'] and (expected_backup is None or already_recorded):
                    backup_proof = recorded_snapshot(record, Path(record['backup']), engine.check_cancel)
                    if (backup_proof is None or ('backup_snapshot' in record and record['backup_snapshot'] != backup_proof) or
                            (expected_backup is not None and backup_proof != expected_backup)):
                        raise SafetyError('Konfliktsicherung geändert. / Conflict backup changed.')
                    record['backup_snapshot'] = backup_proof
                    engine.save()
                if move and root['status'] in ('published', 'cleanup'):
                    finish_move(engine, job, index, root, operation, active_guards, destination_scope)
                elif confirm_cloud_target:
                    if verified_upload is not None:
                        stamps = verified_upload
                    elif root['status'] == 'renamed':
                        stamps = cloud_readback.verify_relocated(engine, destination_scope, target, cloud_version, source_tree)
                    else:
                        stamps = cloud_readback.verify(engine, job, index, target, destination_scope)
                    sha256 = None
                    if (root['status'] == 'published' and destination_scope['kind'] == 'pcloud' and
                            not destination_scope.get('external_config') and not record.get('backup') and
                            stamps.keys() == {'.'} and not stamps['.'][2]):
                        sha256 = store.file(identifier, index, '.')['digest']
                    cloud_readback.remember_publication(engine, record, destination_scope, stamps, sha256=sha256)
            verify_mounts(active_guards, sources=(str(source),))
            if root.get('cloud_stage_id'):
                clean_exclusive_onedrive_stage(engine, destination_scope, stage, root)
            completed_publication = root['status'] == 'published'
            root['status'] = 'done'
            store.save(job)
            if not root.get('backup') and not root.get('cloud_stage_id'):
                remove_completed_stage(root, stage)
            from .filesystem import smb_mount_key
            if completed_publication and smb_mount_key(target):
                try:
                    remember_smb_times(engine, job, index, target)
                except (OSError, sqlite3.Error):
                    engine.compatibility_warnings.add('SMB: Präzisionszeit nicht gespeichert / Exact timestamps could not be saved')
        engine.report_transfer('complete')
        google_documents.clean_job(engine, job)
        dropbox_exports.clean_job(engine, job)
        clean_downloads(engine, job)
        zip_upload.clean(engine, job)
        extract_upload.clean(engine, job)
        cloud_targets.clean_creation(engine, job)
        if job.get('inventory_stage'):
            from .early_copy import discard_named
            engine.early_copy.close()
            engine.early_copy = None
            discard_named(store, job)
        finish_history(engine, job, operation)
        completed, operation = operation, None
        if completed['label'] in ('copy', 'move') and completed['records']:
            # Preserve the final counters independently of the last UI sample.
            job['completion'] = dict(operation=completed['id'], progress=dict(engine.transfer_metrics))
            store.save(job)
        notice = '\n'.join(completed.get('warnings', []) + completed.get('archive_failures', []))
        store.finish(job, 'complete', progress=engine.transfer_metrics, elapsed=time.monotonic() - started, notice=notice)
        return completed
    except Cancelled:
        if engine.pause.is_set():
            job.update(status='paused', error=None)
            metrics = engine.transfer_metrics
            if metrics is not None:
                metrics['bytes_done'] = engine.bytes_done
            if metrics and engine.bytes_done > metrics.get('bytes_resumed', engine.bytes_done):
                previous = job.get('last_error') or ''
                failure = (job.get('errors') or [{}])[-1]
                # Successful I/O supersedes reconnect guidance. Keep the original
                # failure in the journal for diagnostics.
                if (previous.startswith(ONLINE_DRIVE_DISCONNECTED) or
                        (previous == failure.get('message') and failure.get('key') == 'transfer_error_connection')):
                    job.pop('last_error', None)
            store.save(job)
        else:
            if engine.early_copy is not None:
                engine.early_copy.close()
                engine.early_copy = None
            discard(engine, identifier, elapsed=time.monotonic() - started)
        raise
    except Exception as error:
        failed_extraction = job.get('extraction')
        if operation is None and failed_extraction and failed_extraction.get('failures') and not job['sources']:
            operation = next((row for row in engine.history if row['id'] == job.get('operation')), None)
            if operation is None:
                operation = new_operation(engine, job)
                job['operation'] = operation['id']
            operation['archive_failures'] = failed_extraction['failures']
        block_transfer(job, error)
        store.save(job)
        raise
    finally:
        if engine.early_copy is not None:
            engine.early_copy.close()
            engine.early_copy = None
        engine.resuming_copy = None
        engine.source_tree = None
        if job['status'] in ('paused', 'blocked'):
            if engine.transfer_metrics is not None:
                job['progress'] = dict(engine.transfer_metrics)
            job['elapsed'] = job.get('elapsed', 0) + time.monotonic() - started
            store.save(job)
        engine.transfer_metrics = None
        if operation is not None:
            finish_history(engine, job, operation)
            if job['status'] == 'paused' and operation in engine.history:
                with engine.history_lock:
                    operation.pop('error', None)
                    operation.pop('error_key', None)
                    operation['paused'] = True
                    engine.save()
