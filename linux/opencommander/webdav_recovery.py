"""Restore files from the app's WebDAV recovery directory without overwriting."""
import stat

from .external_cloud import root_for
from .operations import ConflictChanged, UndoConflict, fingerprint, verify_webdav_recovery_mount
from .webdav_rename import Session


def restore(main, engine, record, source, recovery):
    if (record.get('backup') or not record.get('snapshot') or
            recovery.name != source.name or recovery.parent.parent != source.parent or
            not recovery.parent.name.startswith('.OpenCommanderTrash-')):
        raise UndoConflict('undo_target_changed', recovery)
    for path in (source, recovery):
        verify_webdav_recovery_mount(record, engine.state_dir, path)
    profile = next((item for item in main.online_profiles if item['kind'] == 'webdav' and
                    recovery.is_relative_to(root_for(main, item))), None)
    if profile is None:
        raise UndoConflict('undo_target_changed', recovery)
    session = Session(main, profile, engine.check_cancel)
    if session.present(source):
        raise UndoConflict('undo_source_occupied', source)
    if not stat.S_ISREG(recovery.lstat().st_mode):
        raise UndoConflict('undo_target_changed', recovery)
    version = session.version(recovery)
    if version is None:
        raise UndoConflict('undo_target_changed', recovery)
    session.require_move(recovery)
    digest = session.sha256(recovery, version)
    actual = fingerprint(recovery, engine.check_cancel, ignore_inode=True, ignore_device=True,
                         file_digests={'.': digest})
    if actual != record['snapshot']:
        raise UndoConflict('undo_target_changed', recovery)
    verify_webdav_recovery_mount(record, engine.state_dir, recovery)
    try:
        session.move(recovery, source, version)
    except ConflictChanged:
        if session.present(source):
            raise UndoConflict('undo_source_occupied', source) from None
        raise UndoConflict('undo_target_changed', recovery) from None
    restored = session.version(source)
    if (session.present(recovery) or restored is None or
            (restored != version and session.sha256(source, restored) != digest)):
        raise UndoConflict('undo_target_changed', recovery)
