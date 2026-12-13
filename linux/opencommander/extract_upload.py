"""Prepare and seal extracted roots for the durable transfer queue."""
from pathlib import Path
import os
import re
import shutil
import tempfile
import unicodedata
import uuid

from . import archive_download, cloud_trash
from .archives import ARCHIVE_CHANGED, archive_identity, extract_payload
from .operations import Cancelled, SafetyError, exists, fingerprint, unique_path
from .platform_support import is_link, validate_component


def workspace(engine, job, *, input_copy=False):
    if not re.fullmatch(r'[a-f0-9]{32}', job['id']):
        raise SafetyError('Invalid archive upload path')
    root = engine.state_dir.absolute() / ('extracted-inputs' if input_copy else 'extracted-uploads') / job['id']
    if is_link(root) or is_link(root.parent):
        raise SafetyError('Archiv-Zwischenstand geändert. / Archive staging changed.')
    return root


def capture_input(engine, view):
    identifier = uuid.uuid4().hex
    root = workspace(engine, {'id': identifier}, input_copy=True)
    root.mkdir(parents=True, mode=0o700)
    target = root / view.path.name
    try:
        if archive_identity(view.path) != view.stamp:
            raise SafetyError(ARCHIVE_CHANGED)
        shutil.copyfile(view.path, target)
        if archive_identity(view.path) != view.stamp or target.stat().st_size != view.stamp[2]:
            raise SafetyError(ARCHIVE_CHANGED)
        with target.open('rb+') as stream:
            os.fsync(stream.fileno())
        return identifier, target, archive_identity(target)
    except Exception:
        shutil.rmtree(root)
        raise


def seal(engine, path):
    return fingerprint(path, engine.check_cancel, content_only=True, root_name='.')


def verify_payload(engine, job, source, payload):
    expected = job['extraction']['artifacts'][str(source)]['digest']
    if seal(engine, payload) != expected:
        raise SafetyError('Entpackte Daten wurden geändert. / Extracted data changed.')


def prepare(engine, job):
    from .resumable_copy import verify_mounts

    request = job['extraction']
    root = workspace(engine, job)
    if 'artifacts' in request:
        if set(job['sources']) != set(request['artifacts']):
            raise SafetyError('Archiv-Zwischenstand geändert. / Archive staging changed.')
        for source in map(Path, job['sources']):
            if (source.parent.parent != root or not source.parent.name.isdecimal() or
                    is_link(source) or is_link(source.parent)):
                raise SafetyError('Archiv-Zwischenstand geändert. / Archive staging changed.')
        return
    if job['roots'] is not None:
        raise SafetyError('Archiv-Uploadbeleg fehlt. / Archive upload proof missing.')
    verify_mounts(request['guards'])
    if exists(root):
        # Preparation was interrupted before the complete set was sealed.
        shutil.rmtree(root)
    root.mkdir(parents=True, mode=0o700)
    artifacts, failures = {}, []
    for index, archive in enumerate(request['archives']):
        engine.check_cancel()
        path = Path(archive['path'])
        output = root / str(index)
        try:
            if archive.get('error'):
                raise SafetyError(archive['error'])
            output.mkdir(mode=0o700)
            with tempfile.TemporaryDirectory(dir=root, prefix='.download-') as cache:
                source = path
                if 'snapshot' in archive:
                    source = workspace(engine, job, input_copy=True) / path.name
                    if str(source) != archive['snapshot'] or is_link(source):
                        raise SafetyError(ARCHIVE_CHANGED)
                if 'version' in archive:
                    validate_component(path.name)
                    source = Path(cache) / path.name
                    archive_download.download(archive['version'], source, engine)
                engine.bytes_done = 0
                engine.transfer_metrics = dict(phase='extracting_archive', name='', bytes_done=0,
                                               bytes_total=0, files_done=0, files_total=0)
                engine.report_transfer('extracting_archive', path.name)

                def progress(count, name):
                    engine.bytes_done += count
                    engine.report_transfer('extracting_archive', name)

                stamp = archive.get('expected')
                extract_payload(source, output, archive.get('members'), check=engine.check_cancel,
                                report=progress, flatten=archive.get('flatten', False),
                                expected=tuple(stamp) if stamp is not None else None, sync=True)
            batch = {str(child): dict(origin=str(path), digest=seal(engine, child)) for child in sorted(output.iterdir())}
            artifacts.update(batch)
        except Cancelled:
            raise
        except archive_download.READ_ERRORS as error:
            failures.append(f'{path.name} · {error}')
            if exists(output):
                shutil.rmtree(output)
    if not artifacts:
        request['failures'] = failures
        raise SafetyError('Archive konnten nicht entpackt werden. Details stehen in der Historie. / Archive extraction failed. See History for details.')
    engine.check_cancel()
    request.update(artifacts=artifacts, failures=failures)
    job['sources'] = list(artifacts)
    engine.transfers.save(job)


def publication_target(engine, job, source, directory):
    scope = job['extraction']['scope']
    cloud_trash.verify_directory(scope, engine.cancel)
    rows = cloud_trash.fresh_rows(scope, scope['folder'], engine.cancel)
    occupied = {unicodedata.normalize('NFC', row['Name']).casefold()
                for row in rows if isinstance(row.get('Name'), str)}
    return unique_path(directory, source.name, occupied=occupied, folder=source.is_dir())


def clean(engine, job):
    if 'extraction' in job:
        for input_copy in (False, True):
            root = workspace(engine, job, input_copy=input_copy)
            if exists(root):
                shutil.rmtree(root)
