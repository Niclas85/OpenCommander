"""Read listed online archive versions into private staging before extraction."""
from pathlib import Path
from dataclasses import dataclass
import tempfile
from zipfile import BadZipFile

from libarchive.exception import ArchiveError

from . import cloud_read, cloud_trash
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
    version = cloud_read.listed_version(main, profile, entry)
    if version['stamp'][3] > ARCHIVE_MAX_BYTES:
        raise SafetyError(ARCHIVE_LIMIT)
    return version


def download(version, target, engine, *, still_selected=lambda: True):
    name = version['relative'].rsplit('/', 1)[-1]
    engine.transfer_metrics = dict(phase='downloading_archive', name='', bytes_done=0,
                                   bytes_total=version['stamp'][3], files_done=0, files_total=1)

    def progress(count, _total):
        engine.bytes_done = count
        engine.report_transfer('downloading_archive', name)

    cloud_read.download(version, target, engine.cancel, progress, still_selected=still_selected, error=DOWNLOAD_FAILED)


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
