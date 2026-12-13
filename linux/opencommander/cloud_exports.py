"""Materialize verified cloud objects for ZIP and external file offers."""
from datetime import datetime
import os
from pathlib import Path
import shutil

from . import cloud_read, google_documents
from .archives import new_export_directory
from .operations import ARCHIVE_MAX_ENTRIES, SafetyError
from .platform_support import validate_component


DESKTOP_LIMIT = ('Die Online-Auswahl ist für die Übergabe zu gross. Kopiere sie in OpenCommander. / '
                 'This selection is too large for external export. Copy it in OpenCommander.')


def materialize_inputs(cache, entries, drive, cloud_sources, cancel, check, *, maximum_bytes, limit_error,
                       report=lambda *_: None):
    paths = [entry.path for entry in entries]
    cloud_inputs = {}
    size = count = 0
    for index, entry in enumerate(entries):
        version = cloud_sources.get(str(entry.path))
        if version is None:
            continue
        check()
        tree = cloud_read.read_transfer_tree(version, cancel, check) if entry.directory else None
        stamps = tree['stamps'] if tree is not None else {'.': version['stamp']}
        size += sum(max(0, stamp[3]) for stamp in stamps.values() if not stamp[2])
        count += len(stamps)
        if size > maximum_bytes or count > ARCHIVE_MAX_ENTRIES:
            raise SafetyError(limit_error)
        cloud_inputs[index] = (version, tree, stamps)

    completed = files_done = 0

    def progress(size, name):
        nonlocal completed, files_done
        completed = size
        files_done += 1
        report(completed, files_done, name)

    if drive:
        _, paths = google_documents.prepare_desktop_exports(
            cache, entries, drive, cancel, check,
            maximum_bytes=maximum_bytes - size, limit_error=limit_error, progress=progress)
        paths = list(paths)

    for index, (version, tree, stamps) in cloud_inputs.items():
        name = entries[index].name
        validate_component(name)
        parent = Path(cache) / ('cloud-' + str(index))
        parent.mkdir()
        target = parent / name
        if tree is not None:
            target.mkdir()
        for relative, stamp in sorted(stamps.items()):
            check()
            destination = target if relative == '.' else target / relative
            if stamp[2]:
                if relative != '.':
                    destination.mkdir()
                continue
            remote_path = version['relative'] if relative == '.' else version['relative'] + '/' + relative
            file_version = dict(version, relative=remote_path, stamp=stamp)
            if stamp[3] > maximum_bytes - completed:
                raise SafetyError(limit_error)
            cloud_read.download(file_version, destination, cancel,
                                lambda loaded, _total: report(completed + loaded, files_done, destination.name),
                                export_limit=maximum_bytes - completed)
            progress(completed + destination.stat().st_size, destination.name)
        if tree is not None:
            cloud_read.verify_transfer(version, tree, cancel, check)
        for relative, stamp in stamps.items():
            check()
            modified = stamp[4]
            if not isinstance(modified, str) or not modified:
                continue
            try:
                date = datetime.fromisoformat(modified)
            except ValueError:
                continue
            if date.tzinfo is not None and 1970 <= date.year <= 2107:
                seconds = max(0, date.timestamp())
                os.utime(target if relative == '.' else target / relative, (seconds, seconds))
        paths[index] = target
    return paths


def prepare_desktop_exports(cache, entries, drive, cloud_sources, cancel, check, *, report=lambda *_: None):
    output = new_export_directory(cache)
    try:
        paths = materialize_inputs(output, entries, drive, cloud_sources, cancel, check,
                                   maximum_bytes=google_documents.DESKTOP_EXPORT_LIMIT, limit_error=DESKTOP_LIMIT,
                                   report=report)
        return output, paths
    except Exception:
        shutil.rmtree(output, ignore_errors=True)
        raise
