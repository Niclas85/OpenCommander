"""Prepare and retain the verified ZIP source of a durable upload."""
from pathlib import Path
import re
import shutil
import tempfile
from types import SimpleNamespace

from . import cloud_trash, google_documents
from .archives import plan_zip
from .operations import ARCHIVE_LIMIT, ARCHIVE_MAX_BYTES, ConflictChanged, SafetyError, exists, selected_roots
from .platform_support import is_link, validate_component
from .transfer_store import drop_identity, verify_drop


def target_scope(main, profile, target, replace, cancel):
    from .external_cloud import root_for

    folder = target.parent.relative_to(root_for(main, profile)).as_posix()
    folder = cloud_trash.relative_path(folder) if folder != '.' else ''
    scope = dict(cloud_trash.remote_scope(main, profile), folder=folder)
    if folder:
        parent, _, name = folder.rpartition('/')
        stamp = cloud_trash.fresh_stamp(scope, parent, name, cancel)
        if stamp[1] is not True:
            raise SafetyError(cloud_trash.CHANGED)
        scope['folder_id'] = stamp[0]
    if replace:
        stamp = cloud_trash.fresh_stamp(scope, folder, target.name, cancel)
        if stamp[1] is not False:
            raise SafetyError(cloud_trash.CHANGED)
        scope['replacement'] = stamp
    return scope


def verify_target(job, cancel, *, name=None, replacement=False):
    archive = job['archive']
    scope = archive['scope']
    folder = scope['folder']
    if folder:
        parent, _, folder_name = folder.rpartition('/')
        if cloud_trash.fresh_stamp(scope, parent, folder_name, cancel)[:2] != [scope['folder_id'], True]:
            raise SafetyError(cloud_trash.CHANGED)
    if name is not None:
        stamp = cloud_trash.fresh_stamp(scope, folder, name, cancel, allow_missing=not replacement)
        if replacement and stamp != scope['replacement']:
            raise SafetyError(cloud_trash.CHANGED)
        if not replacement and stamp is not None:
            raise ConflictChanged('ZIP-Ziel ist inzwischen vorhanden. / A file now exists at the ZIP destination.')


def source_path(state, job):
    name = job['archive']['name']
    validate_component(name)
    if not re.fullmatch(r'[a-f0-9]{32}', job['id']) or not name.lower().endswith('.zip'):
        raise SafetyError('Invalid ZIP upload path')
    return Path(state) / 'zip-uploads' / job['id'] / name


def cache_path(engine, job):
    source = source_path(engine.state_dir, job)
    if job['sources'] != [str(source)] or is_link(source) or is_link(source.parent) or is_link(source.parent.parent):
        raise SafetyError('ZIP-Zwischenstand geändert. / ZIP staging changed.')
    return source


def prepare(engine, job):
    from .operations import rename_new
    from .resumable_copy import digest_file, verify_mounts

    archive = job['archive']
    source = cache_path(engine, job)
    proof = archive.get('proof')
    if proof:
        if drop_identity(source, directory=False) != proof['stamp'] or digest_file(engine, source) != proof['sha256']:
            raise SafetyError('Gespeichertes ZIP wurde geändert. / The saved ZIP changed.')
        return
    if job['roots'] is not None:
        raise SafetyError('ZIP-Uploadbeleg fehlt. / ZIP upload proof missing.')
    verify_mounts(archive['guards'])
    verify_drop(archive['binding'], Path(job['directory']), archive['inputs'])
    entries = [SimpleNamespace(path=Path(path), name=Path(path).name, directory=directory)
               for path, directory in zip(archive['inputs'], archive['directories'], strict=True)]
    selections = {int(index): selection for index, selection in archive['drive'].items()}
    with tempfile.TemporaryDirectory(prefix='opencommander-zip-inputs-') as temporary:
        paths = [entry.path for entry in entries]
        if selections:
            engine.bytes_done = 0
            engine.transfer_metrics = dict(phase='exporting', name='', bytes_done=0, bytes_total=0,
                                           files_done=0, files_total=0)
            engine.report_transfer('exporting')

            def progress(size, name):
                engine.bytes_done = size
                engine.transfer_metrics['files_done'] += 1
                engine.report_transfer('exporting', name)

            _, paths = google_documents.prepare_desktop_exports(
                temporary, entries, selections, engine.cancel, engine.check_cancel,
                maximum_bytes=ARCHIVE_MAX_BYTES, limit_error=ARCHIVE_LIMIT, progress=progress)
        plan, size = plan_zip(selected_roots(paths), engine.check_cancel)
        if exists(source.parent):
            # With no seal in SQLite, a crash here could only leave private
            # preparation files. The transfer has not touched the destination.
            shutil.rmtree(source.parent)
        source.parent.mkdir(mode=0o700, parents=True)
        with tempfile.TemporaryDirectory(dir=source.parent, prefix='.packing-') as staging:
            payload = Path(staging) / 'payload'
            engine.write_zip_payload(payload, plan, size, sync=True)
            digest = digest_file(engine, payload)
            engine.check_cancel()
            rename_new(payload, source)
        archive['proof'] = dict(stamp=drop_identity(source, directory=False), sha256=digest)
        engine.transfers.save(job)


def clean(engine, job):
    if 'archive' in job:
        directory = cache_path(engine, job).parent
        if exists(directory):
            shutil.rmtree(directory)
