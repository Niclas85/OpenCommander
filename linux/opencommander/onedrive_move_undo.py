"""Verify a returned OneDrive file even when rclone reports a rename error."""
import errno
from pathlib import Path
import re
import uuid

from . import cloud_vault, cloud_readback, cloud_trash
from .cloud_listing import CloudError
from .online_ui import mount_path
from .operations import SafetyError, UndoConflict, exists, recorded_snapshot, rename_new
from .resumable_copy import digest_file
from .transfer_store import mount_identity


UNCONFIRMED = ('OneDrive-Wiederherstellung nicht bestätigt. Lokale Kopie bleibt erhalten. / '
               'OneDrive restore unconfirmed. Local copy retained.')


def settings_digest(scope):
    section = cloud_trash.configuration_section(Path(scope['config']), scope['remote'], 'onedrive')
    if not section.get('drive_id'):
        raise SafetyError(cloud_trash.CHANGED)
    # A refreshed access token still addresses the same configured drive and root.
    section.pop('token', None)
    return cloud_trash.section_digest(scope['remote'], section)


def binding(engine, version):
    scope = dict(version['scope'])
    folder = version['relative'].rpartition('/')[0]
    scope['folder'] = folder
    if folder:
        folder_stamp = cloud_trash.directory_stamp(scope, engine.cancel)
        if not folder_stamp[1]:
            raise SafetyError(cloud_trash.CHANGED)
        scope['folder_id'] = folder_stamp[0]
    return dict(scope=scope, profile=version['profile'], relative=version['relative'],
                settings=settings_digest(scope))


def restore(engine, record, source, target):
    proof = record['onedrive_return']
    scope = proof['scope']
    root = mount_path(engine.state_dir, proof['profile'])
    relative = cloud_trash.relative_path(proof['relative'])
    if (source != root / relative or scope['kind'] != 'onedrive' or
            scope['folder'] != relative.rpartition('/')[0] or
            not cloud_vault.matches(engine.state_dir, proof['profile'], scope['config']) or
            scope['remote'].partition(':')[0] != proof['profile']):
        raise SafetyError(cloud_trash.CHANGED)
    expected_mount = dict(root=str(root), filesystem='fuse.rclone', device=scope['remote'])

    def check_binding():
        engine.check_cancel()
        if mount_identity(source.parent) != expected_mount or settings_digest(scope) != proof['settings']:
            raise SafetyError(cloud_trash.CHANGED)
        cloud_trash.verify_directory(scope, engine.cancel)

    def stamp(name):
        return cloud_trash.fresh_stamp(scope, scope['folder'], name, engine.cancel, allow_missing=True)

    try:
        check_binding()
        sha256 = digest_file(engine, target)
        current = stamp(source.name)
        if saved := proof.get('publication'):
            name, identifier = saved
            if not re.fullmatch(r'\.OpenCommanderUndo-[0-9a-f]{32}', name):
                raise SafetyError(UNCONFIRMED)
        else:
            if current is not None or exists(source):
                raise UndoConflict('undo_source_occupied', source)
            name = '.OpenCommanderUndo-' + uuid.uuid4().hex
            engine.copy_file(target, source.with_name(name))
            staged = stamp(name)
            if staged is None or staged[1] or staged[2] != target.stat().st_size:
                raise SafetyError(UNCONFIRMED)
            identifier = staged[0]
            with engine.history_lock:
                proof['publication'] = [name, identifier]
                engine.save()
        if current is None:
            staged = stamp(name)
            if staged is None or staged[0] != identifier or staged[1]:
                raise SafetyError(UNCONFIRMED)
            stage_relative = '/'.join(filter(None, (scope['folder'], name)))
            if (cloud_readback.server_sha256(engine, scope, stage_relative) != sha256 or
                    stamp(name) != staged):
                raise SafetyError(UNCONFIRMED)
            check_binding()
            if stamp(source.name) is not None:
                raise UndoConflict('undo_source_occupied', source)
            try:
                rename_new(source.with_name(name), source)
            except OSError as error:
                if error.errno != errno.EIO:
                    raise
            current = stamp(source.name)
        if current is None or current[0] != identifier or current[1]:
            raise SafetyError(UNCONFIRMED)
        if cloud_readback.server_sha256(engine, scope, relative) != sha256:
            raise SafetyError(UNCONFIRMED)
        check_binding()
        if stamp(source.name) != current or stamp(name) is not None:
            raise SafetyError(UNCONFIRMED)
        if recorded_snapshot(record, target, engine.check_cancel) != record['snapshot']:
            raise UndoConflict('undo_target_changed', target)
    except CloudError:
        raise SafetyError(UNCONFIRMED) from None
    target.unlink()
