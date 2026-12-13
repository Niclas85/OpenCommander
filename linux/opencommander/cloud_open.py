"""Publish an editable copy of a verified online document before opening it."""
import os
from pathlib import Path
import shutil
import stat
import tempfile

from PySide6.QtCore import QStandardPaths
from PySide6.QtWidgets import QFileDialog
from shiboken6 import isValid

from . import cloud_read, cloud_trash, google_documents
from .filesystem import remote_location
from .operations import ConflictChanged, SafetyError, exists, unique_path
from .platform_support import native_path, validate_component
from .transfer_store import drop_identity, verify_drop
from .transfers_ui import conflicts, reservation_path, resources


def save_for_open(window, entry, parent, opened, finished):
    profile = cloud_trash.location(window, entry.path)
    if profile is None or entry.link:
        window.status.setText(cloud_trash.CHANGED)
    elif window.busy and not window.operation_running:
        window.status.setText(window.tr_key('working'))
    else:
        title = window.tr_key('cloud_open_save')
        downloads = QStandardPaths.writableLocation(QStandardPaths.DownloadLocation)
        preferred = Path(downloads or Path.home()) / entry.name
        owner = parent if parent is not None and isValid(parent) and parent.isVisible() else window
        filename, _ = QFileDialog.getSaveFileName(owner, title, str(preferred), options=QFileDialog.DontConfirmOverwrite)
        if filename and not window.closing:
            try:
                if schedule_save(window, entry, profile, Path(os.path.abspath(filename)), opened, finished):
                    return
            except (OSError, SafetyError, ValueError) as error:
                window.status.setText(str(error))
        else:
            window.status.setText(window.tr_key('open_cancelled'))
    if finished:
        finished(False)


def schedule_save(window, entry, profile, target, opened, finished):
    engine = window.engine.fork()
    validate_component(target.name)
    local_target = reservation_path(target.parent) / target.name
    if (remote_location(local_target.parent) or cloud_trash.location(window, local_target) or
            any(local_target.is_relative_to(root) for root in cloud_trash.alias_roots(window))):
        raise SafetyError(window.tr_key('cloud_open_local_destination'))
    engine.protect_state([local_target])
    binding = dict(directory=drop_identity(target.parent, directory=True), sources={})
    try:
        approved = drop_identity(target, directory=False)
    except FileNotFoundError:
        approved = None
    choice = 'new'
    if approved is not None:
        choice = window.transfer_conflict_choice(target.name, target.parent, approved[2] == stat.S_IFREG)
        if choice not in ('keep', 'replace'):
            window.status.setText(window.tr_key('transfer_cancelled'))
            return False
        if choice == 'replace' and approved[2] != stat.S_IFREG:
            raise ConflictChanged(window.tr_key('cloud_open_copy_changed'))
    if window.closing or (window.busy and not window.operation_running):
        return False

    def action():
        if any(conflicts(action.reserved, resources(job)) for job in engine.transfers.jobs()):
            raise SafetyError(window.tr_key('cloud_open_reserved'))
        return publish_copy(window, engine, entry, profile, target, binding, choice, approved)

    def saved(result, error):
        if not error and not window.closing:
            opened(*result)
        elif finished:
            finished(False)

    destination = target.parent if choice == 'keep' else target
    action.engine = engine
    action.reserved = [(path, write) for source, write in ((entry.path, False), (destination, True))
                       for path in (source, reservation_path(source))]
    action.label = window.tr_key('cloud_open_save') + ' · ' + entry.name
    action.finished = saved
    window.run_operation(action)
    return True


def publish_copy(window, engine, entry, profile, target, binding, choice, approved):
    def check():
        engine.check_cancel()
        verify_drop(binding, target.parent)
        if cloud_trash.location(window, entry.path) != profile:
            raise SafetyError(cloud_trash.CHANGED)

    check()
    operation = engine.begin('copy')
    staging = None
    try:
        staging = Path(tempfile.mkdtemp(prefix='.OpenCommanderTransfer-', dir=native_path(target.parent)))
        payload = staging / 'payload'
        engine.transfer_metrics = dict(phase='copying', name=entry.name, files_total=1, bytes_total=0,
                                       files_done=0, bytes_done=0)
        engine.report_transfer('copying', entry.name)

        def progress(current, total):
            engine.bytes_done = current
            engine.transfer_metrics['bytes_total'] = total
            engine.report_transfer('copying', entry.name)

        if entry.google_native:
            selection = google_documents.definition(window, entry)
            if selection is None:
                raise SafetyError(cloud_trash.CHANGED)
            google_documents.export(selection, payload, engine.cancel, check)
        else:
            version = cloud_read.listed_version(window, profile, entry)
            cloud_read.download(version, payload, engine.cancel, progress,
                                still_selected=lambda: cloud_trash.location(window, entry.path) == profile)
        with payload.open('rb+') as stream:
            os.fsync(stream.fileno())
        proof = drop_identity(payload, directory=False)[:5]
        if proof[2] != stat.S_IFREG:
            raise SafetyError(cloud_trash.CHANGED)
        check()
        final = unique_path(target.parent, target.name) if choice == 'keep' else target
        expected = approved if choice == 'replace' else None
        backup = engine.publish(payload, final, replace=expected is not None, expected=expected, confirm_replace=check)
        actual = drop_identity(final, directory=False)
        if actual[:5] != proof:
            raise SafetyError(window.tr_key('cloud_open_copy_changed'))
        engine.record(operation, entry.path, final, 'copy', backup, verify_backup=True)
        check()
        if drop_identity(final, directory=False) != actual:
            raise SafetyError(window.tr_key('cloud_open_copy_changed'))
        engine.transfer_metrics.update(files_done=1, bytes_total=proof[3])
        engine.bytes_done = proof[3]
        engine.report_transfer('complete', final.name)
        return final, actual
    finally:
        if staging is not None and not exists(staging / 'previous'):
            shutil.rmtree(staging, ignore_errors=True)
        engine.transfer_metrics = None
        engine.finish(operation)
