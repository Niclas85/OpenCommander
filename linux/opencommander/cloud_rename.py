"""Common preview and history checks for provider-backed batch renames."""
from dataclasses import dataclass
from pathlib import Path
import uuid

from . import cloud_targets, cloud_tools, cloud_trash, commander_tools
from .external_cloud import remote_for, root_for
from .operations import Cancelled, SafetyError


@dataclass(frozen=True)
class Plan:
    profile_id: str
    scope: dict
    account: list
    rows: tuple


class Rejected(SafetyError):
    """The provider refused the mutation before applying it."""


def backend_for(kind, *, entry=None):
    # pCloud's file endpoint can replace an occupied name.
    if kind == 'pcloud' and entry is not None and not entry.directory:
        return None
    from . import (dropbox_batch_rename, google_batch_rename, icloud_batch_rename,
                   onedrive_batch_rename, pcloud_batch_rename)

    return {'drive': google_batch_rename, 'onedrive': onedrive_batch_rename, 'dropbox': dropbox_batch_rename,
            'pcloud': pcloud_batch_rename, 'iclouddrive': icloud_batch_rename}.get(kind)


def listed_stamp(names, name):
    matches = names.get(cloud_targets.key(name), ())
    stamp = cloud_trash.selection_stamp('', matches[0]) if len(matches) == 1 and matches[0]['Name'] == name else None
    if stamp is None:
        raise SafetyError(cloud_trash.CHANGED)
    return stamp[1:]


def available(names, name, identifier):
    matches = names.get(cloud_targets.key(name), ())
    return not matches or (len(matches) == 1 and matches[0].get('ID') == identifier)


def preview_selection(main, profile, entries, rule, cancel):
    if not entries or len(entries) > 10000 or len({entry.path.parent for entry in entries}) != 1:
        raise SafetyError('Ungültige Auswahl / Invalid selection')
    scope = cloud_trash.directory_scope(main, profile, entries[0].path.parent, cancel)
    listed_remote = remote_for(profile, '')
    listed = cloud_trash.configuration_digest(Path(scope['config']), listed_remote, profile['kind'])
    names = cloud_targets.listing(scope, cancel)
    selected = {}
    for entry in entries:
        commander_tools.check(cancel)
        stamp = listed_stamp(names, entry.name)
        if (entry.path in selected or entry.link or entry.member or cloud_tools.profile_for(main, entry.path) != profile or
                entry.cloud_stamp != (listed, *stamp)):
            raise SafetyError(cloud_trash.CHANGED)
        selected[entry.path] = stamp
    rules = commander_tools.rename_plan(
        selected, *rule, inspect=lambda path: (selected[path][1], ()),
        available=lambda source, target: available(names, target.name, selected[source][0]), cancel=cancel)
    changed = [row for row in rules if row.source.name != row.destination.name]
    return scope, selected, changed, listed_remote, listed


def verify_profile(main, plan):
    directory = plan.rows[0].source.parent
    profile = cloud_tools.profile_for(main, directory)
    if not profile or profile['id'] != plan.profile_id or profile['kind'] != plan.scope['kind']:
        raise SafetyError(cloud_trash.CHANGED)
    folder = directory.relative_to(root_for(main, profile)).as_posix()
    scope = cloud_trash.remote_scope(main, profile)
    if folder != (plan.scope['folder'] or '.') or any(plan.scope.get(key) != value for key, value in scope.items()):
        raise SafetyError(cloud_trash.CHANGED)


def verify_selection(names, row):
    if listed_stamp(names, row.source.name) != row.stamp or not available(names, row.destination.name, row.stamp[0]):
        raise SafetyError(cloud_trash.CHANGED)


def append_record(engine, operation, row, field, proof):
    record = dict(source=str(row.source), destination=str(row.destination), kind='move', backup=None, snapshot=None,
                  reverted=False, **{field: proof})
    with engine.history_lock:
        operation['records'].append(record)
        try:
            engine.save()
        except Exception:
            operation['records'].pop()
            raise
    return record


def remove_record(engine, operation, record):
    with engine.history_lock:
        index = operation['records'].index(record)
        operation['records'].pop(index)
        try:
            engine.save()
        except Exception:
            operation['records'].insert(index, record)
            raise


def publish_staged(engine, operation, session, row, field, *, native_name=None, stage_suffix='',
                   acknowledge=None, verify=None):
    engine.check_cancel()
    name = native_name if native_name is not None else row.destination.name
    stage = None
    if cloud_targets.key(row.before['name']) == cloud_targets.key(name):
        stage = '.OpenCommander-Rename-' + uuid.uuid4().hex + stage_suffix
    proof = dict(scope=session.scope, account=session.binding, parent=session.parent, original=row.before,
                 confirmed=row.before, tree=row.tree, stage=stage, destination=name)
    record = append_record(engine, operation, row, field, proof)
    try:
        if stage:
            move_step(engine, session, proof, stage, acknowledge=acknowledge, verify=verify)
        move_step(engine, session, proof, name, acknowledge=acknowledge, verify=verify)
    except SafetyError:
        if proof['confirmed'] == row.before and 'pending' not in proof:
            remove_record(engine, operation, record)
        raise


def move_step(engine, session, proof, name, *, acknowledge=None, verify=None):
    if session.folder_id() != proof['parent']:
        raise SafetyError(cloud_trash.CHANGED)
    current = session.item(proof['original']['id'])
    if verify is not None:
        verify(session, current, proof, proof['confirmed']['name'])
    else:
        if current != proof['confirmed']:
            raise SafetyError(cloud_trash.CHANGED)
        session.verify_content(current, proof['original'], proof['tree'])
    engine.check_cancel()
    proof['pending'] = name
    engine.save()
    try:
        after = session.move(current, name)
    except (Rejected, Cancelled):
        del proof['pending']
        engine.save()
        raise
    session.require_location(after, name)
    if acknowledge is None:
        session.verify_content(after, proof['original'], proof['tree'])
    else:
        proof['tree'] = acknowledge(session, after, proof)
    proof['confirmed'] = after
    del proof['pending']
    engine.save()


def restore_staged(engine, operation, record, session, proof, unconfirmed, *, acknowledge=None, verify=None):
    before = proof['original']
    if session.binding != proof['account'] or session.parent != proof['parent']:
        raise SafetyError(cloud_trash.CHANGED)
    current = session.item(before['id'])
    pending = proof.get('pending')
    if verify is None:
        session.verify_content(current, before, proof['tree'])
    else:
        verify(session, current, proof, current['name'] if pending else proof['confirmed']['name'])
    if pending:
        if current == proof['confirmed']:
            raise SafetyError(unconfirmed)
        session.require_location(current, pending)
        proof['confirmed'] = current
        del proof['pending']
        engine.save()
    elif verify is None and current != proof['confirmed']:
        raise SafetyError(cloud_trash.CHANGED)
    if current['name'] != before['name']:
        stage = proof.get('undo_stage', proof['stage'])
        if stage and current['name'] == proof['destination']:
            move_step(engine, session, proof, stage, acknowledge=acknowledge, verify=verify)
        move_step(engine, session, proof, before['name'], acknowledge=acknowledge, verify=verify)
    remove_record(engine, operation, record)
