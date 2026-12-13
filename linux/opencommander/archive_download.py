"""Read listed online archive versions into private staging before extraction."""
from pathlib import Path
from dataclasses import dataclass
import subprocess
import tempfile
import time
from zipfile import BadZipFile

from libarchive.exception import ArchiveError

from . import cloud_trash, google_documents
from .external_cloud import root_for, remote_for
from .operations import ARCHIVE_LIMIT, ARCHIVE_MAX_BYTES, Cancelled, SafetyError
from .archives import archive_identity
from .platform_support import validate_component
from .transfer_store import verify_drop


DOWNLOAD_FAILED = 'Online-Archiv konnte nicht geladen werden. / Could not download the online archive.'
READ_ERRORS = (OSError, ValueError, RuntimeError, SafetyError, BadZipFile, ArchiveError)


@dataclass(frozen=True)
class OnlineArchiveView:
    origin: Path
    path: Path
    stamp: tuple
    cache: tempfile.TemporaryDirectory


def open_view(main, profile, entry, engine):
    validate_component(entry.name)
    cache = tempfile.TemporaryDirectory(prefix='opencommander-archive-view-', ignore_cleanup_errors=True)
    try:
        path = Path(cache.name) / entry.name
        version = listed_version(main, profile, entry)
        download(version, path, engine, still_selected=lambda: cloud_trash.location(main, entry.path) == profile)
        return OnlineArchiveView(entry.path, path, archive_identity(path), cache)
    except Exception:
        cache.cleanup()
        raise


def listed_version(main, profile, entry):
    scope = cloud_trash.remote_scope(main, profile)
    config = Path(scope['config'])
    identity_remote = remote_for(profile, '')
    stamp = entry.cloud_stamp
    if (entry.directory or entry.link or entry.member or entry.google_native or not stamp or
            stamp[2] is not False or type(stamp[3]) is not int or stamp[3] < 0):
        raise SafetyError(cloud_trash.CHANGED)
    if stamp[3] > ARCHIVE_MAX_BYTES:
        raise SafetyError(ARCHIVE_LIMIT)
    if cloud_trash.configuration_digest(config, identity_remote, scope['kind']) != stamp[0]:
        raise SafetyError(cloud_trash.CHANGED)
    relative = cloud_trash.relative_path(entry.path.relative_to(root_for(main, profile)).as_posix())
    if relative.rsplit('/', 1)[-1] != entry.name:
        raise SafetyError(cloud_trash.CHANGED)
    return dict(scope=scope, identity_remote=identity_remote, relative=relative, stamp=list(stamp),
                profile=profile['id'], external=bool(profile.get('external')))


def download(version, target, engine, *, still_selected=lambda: True):
    scope, stamp, relative = version['scope'], version['stamp'], version['relative']
    parent, _, name = relative.rpartition('/')

    def check_version():
        engine.check_cancel()
        if (not still_selected() or
                cloud_trash.fresh_stamp(scope, parent, name, engine.cancel) != list(stamp[1:])):
            raise SafetyError(cloud_trash.CHANGED)
        if version['external']:
            digest = cloud_trash.configuration_digest(Path(scope['config']), version['identity_remote'], scope['kind'])
            if digest != stamp[0]:
                raise SafetyError(cloud_trash.CHANGED)

    check_version()
    size = stamp[3]
    flags = ['--drive-skip-gdocs=true'] if scope['kind'] == 'drive' else []
    args = cloud_trash.provider_command(scope) + [
        *flags, 'cat', '--count', str(size + 1), '--', cloud_trash.scoped_remote(scope, relative)]
    engine.bytes_done = 0
    engine.transfer_metrics = dict(phase='downloading_archive', name='', bytes_done=0,
                                   bytes_total=size, files_done=0, files_total=1)
    engine.report_transfer('downloading_archive', name)
    idle_deadline = time.monotonic() + 30
    with target.open('xb') as output, subprocess.Popen(
            args, stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.DEVNULL,
            env=cloud_trash.environment()) as process:
        try:
            while process.poll() is None:
                engine.check_cancel()
                current = target.stat().st_size
                if current > size or time.monotonic() >= idle_deadline:
                    raise SafetyError(DOWNLOAD_FAILED)
                if current > engine.bytes_done:
                    engine.bytes_done = current
                    idle_deadline = time.monotonic() + 30
                    engine.report_transfer('downloading_archive', name)
                try:
                    process.wait(timeout=.1)
                except subprocess.TimeoutExpired:
                    continue
            if process.returncode:
                raise SafetyError(DOWNLOAD_FAILED)
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
    algorithm, expected = google_documents.provider_checksum(stamp)
    algorithm = algorithm or 'sha256'
    proof = google_documents.snapshot(target, limit=size, minimum=size, algorithm=algorithm,
                                      check=engine.check_cancel, error=DOWNLOAD_FAILED)
    if expected is not None and proof[algorithm] != expected:
        raise SafetyError(cloud_trash.CHANGED)
    check_version()


def extract(main, profile, entries, directory, binding, engine):
    operation = engine.begin('extract')
    operation['inputs'] = [str(entry.path) for entry in entries]
    failures = []
    operation['archive_failures'] = failures
    try:
        for entry in entries:
            engine.check_cancel()
            verify_drop(binding, directory)
            try:
                validate_component(entry.name)
                with tempfile.TemporaryDirectory(prefix='opencommander-online-archive-') as cache:
                    local = Path(cache) / entry.name
                    version = listed_version(main, profile, entry)
                    download(version, local, engine, still_selected=lambda: cloud_trash.location(main, entry.path) == profile)
                    engine.extract_zip(local, directory, drop=binding, operation=operation, original=entry.path)
            except Cancelled:
                raise
            except READ_ERRORS as error:
                failures.append(f'{entry.name} · {error}')
                if len(entries) == 1:
                    raise
        if failures:
            raise SafetyError(main.tr_key('archive_batch_failed').format(count=len(failures)))
        engine.report_transfer('complete')
    finally:
        engine.transfer_metrics = None
        engine.finish(operation)
