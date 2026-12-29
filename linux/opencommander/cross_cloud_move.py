"""Retain both provider objects when replacing one Drive/Dropbox file."""
from pathlib import Path
import sys

from . import cloud_readback, cloud_trash
from .operations import SafetyError, UndoConflict, exists, recorded_snapshot, rename_new


def binding(job, source, scope):
    version = job.get('cloud_sources', {}).get(str(source))
    if (not sys.platform.startswith('linux') or not scope or not version or version['external']
            or scope.get('external_config') or version['stamp'][2] or not version.get('profile')
            or {scope['kind'], version['scope']['kind']} != {'dropbox', 'drive'}):
        return None
    previous = job['cloud_target'].get('replacements', {}).get(str(source))
    if previous:
        return dict(scope=version['scope'], parent=version['relative'].rpartition('/')[0],
                    original=version['stamp'][1:], previous=previous, guards=job['guards'])


def check(engine, scope, parent, name, expected):
    engine.check_cancel()
    cloud_trash.verify_scope_config(scope)
    stamp = cloud_trash.fresh_stamp(scope, parent, name, engine.cancel, allow_missing=True)
    cloud_trash.verify_scope_config(scope)
    if stamp != expected:
        raise SafetyError(cloud_trash.CHANGED)


def verify_originals(engine, record):
    from .resumable_copy import verify_mounts

    proof = record['cross_cloud']
    verify_mounts(proof['guards'])
    target = Path(record['destination'])
    source = Path(record['source'])
    saved = Path(record['source_backup'])
    old = Path(record['backup'])
    scope = record['cloud_publication']['scope']
    cloud_trash.verify_directory(scope, engine.cancel)
    if (saved.parent.parent != source.parent or not saved.parent.name.startswith('.OpenCommanderMove-')
            or saved.name != source.name or old.parent.parent != target.parent
            or not old.parent.name.startswith('.OpenCommanderTransfer-') or old.name != 'previous'):
        raise SafetyError(cloud_trash.CHANGED)
    for path, provider, parent, stamp in (
            (saved, proof['scope'], proof['parent'], proof['original']),
            (old, scope, scope['folder'], proof['previous'])):
        folder = '/'.join(filter(None, (parent, path.parent.name)))
        check(engine, provider, folder, path.name, stamp)
        if not path.is_file():
            raise SafetyError(cloud_trash.CHANGED)
    check(engine, proof['scope'], proof['parent'], source.name, None)
    if exists(source):
        raise UndoConflict('undo_source_occupied', source)
    if (not record.get('backup_snapshot') or
            recorded_snapshot(record, old, engine.check_cancel) != record['backup_snapshot']):
        raise UndoConflict('undo_backup_changed', target)


def verify_completed(engine, record):
    verify_originals(engine, record)
    target = Path(record['destination'])
    if not record['snapshot'] or recorded_snapshot(record, target, engine.check_cancel) != record['snapshot']:
        raise UndoConflict('undo_target_changed', target)
    cloud_readback.verify_undo_target(engine, target, record['cloud_publication'])


def relative_parent(path, base, parent):
    return parent if path.parent == base else '/'.join(filter(None, (parent, path.parent.name)))


def restore(engine, record):
    """Persist intent before each rename. Reconcile an interrupted rename by provider ID."""
    from .resumable_copy import verify_mounts

    proof = record['cross_cloud']
    publication = record['cloud_publication']
    scope = publication['scope']
    source, target = Path(record['source']), Path(record['destination'])
    old, saved = Path(record['backup']), Path(record['source_backup'])
    recovery = old.with_name('published')
    if 'step' not in proof:
        verify_completed(engine, record)
        proof['step'] = 0
        engine.save()
    moves = [(target, recovery, scope, scope['folder'], publication['stamps']['.'][1:]),
             (old, target, scope, scope['folder'], proof['previous']),
             (saved, source, proof['scope'], proof['parent'], proof['original'])]
    for index, (origin, destination, provider, parent, expected) in enumerate(moves):
        if index < proof['step']:
            continue
        verify_mounts(proof['guards'])
        cloud_trash.verify_directory(scope, engine.cancel)
        base = source.parent if index == 2 else target.parent
        before = relative_parent(origin, base, parent)
        after = relative_parent(destination, base, parent)
        if exists(origin):
            check(engine, provider, before, origin.name, expected)
            check(engine, provider, after, destination.name, None)
            engine.check_cancel()
            rename_new(origin, destination)
        check(engine, provider, after, destination.name, expected)
        check(engine, provider, before, origin.name, None)
        if exists(origin) or not destination.is_file():
            raise SafetyError(cloud_trash.CHANGED)
        proof['step'] = index + 1
        engine.save()
    check(engine, scope, scope['folder'], target.name, proof['previous'])
    check(engine, proof['scope'], proof['parent'], source.name, proof['original'])
