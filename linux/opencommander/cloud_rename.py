"""Common preview and history checks for provider-backed batch renames."""
from dataclasses import dataclass
from pathlib import Path

from . import cloud_targets, cloud_tools, cloud_trash, commander_tools
from .external_cloud import remote_for, root_for
from .operations import SafetyError


@dataclass(frozen=True)
class Plan:
    profile_id: str
    scope: dict
    account: list
    rows: tuple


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
        available=lambda source, target: available(names, target.name, selected[source][0]))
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
