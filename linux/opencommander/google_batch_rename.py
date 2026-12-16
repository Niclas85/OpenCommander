"""Preview and journal a batch of Drive renames without using an export mount."""
from dataclasses import dataclass
from pathlib import Path
from types import SimpleNamespace

from . import cloud_tools, cloud_trash, commander_tools, google_documents, google_relocation as drive
from .external_cloud import remote_for
from .operations import SafetyError


@dataclass(frozen=True)
class Row:
    source: Path
    destination: Path
    selection: dict
    before: dict
    title: str


@dataclass(frozen=True)
class Plan:
    profile_id: str
    scope: dict
    folder: str
    parent_id: str
    account: list
    rows: tuple


def drive_profile(main, directory):
    profile = cloud_tools.profile_for(main, directory)
    return profile if profile and profile['kind'] == 'drive' else None


def selections(main, profile, entries, scope, check):
    values = {}
    alias, _, prefix = scope['remote'].partition(':')
    base = alias + ':'
    config = Path(scope['config'])
    base_digest = cloud_trash.configuration_digest(config, base, 'drive')
    listed_remote = remote_for(profile, '')
    listed_digest = (base_digest if listed_remote == base else
                     cloud_trash.configuration_digest(config, listed_remote, 'drive'))
    for entry in entries:
        check()
        if entry.path in values or drive_profile(main, entry.path) != profile:
            raise SafetyError(cloud_trash.CHANGED)
        selection = google_documents.definition(main, entry, directory=entry.directory)
        if (selection is None or selection['config'] != scope['config'] or selection['remote'] != listed_remote or
                selection['stamp'][0] != listed_digest):
            raise SafetyError(cloud_trash.CHANGED)
        relative = selection['relative']
        if profile.get('external') and prefix:
            relative = prefix + '/' + relative
        values[entry.path] = dict(selection, remote=base, relative=relative,
                                  stamp=[base_digest, *selection['stamp'][1:]])
    return values


def siblings(session, folder):
    result = {}
    for row in session.siblings(folder):
        session.engine.check_cancel()
        if isinstance(row.get('Name'), str):
            result.setdefault(drive.name_key(row['Name']), []).append(row)
    return result


def require_row(session, names, name, parent_id, before):
    rows = names.get(drive.name_key(name), ())
    if len(rows) != 1:
        raise SafetyError(cloud_trash.CHANGED)
    drive.require_listed_revision(session, rows[0], name, parent_id, before)
    if cloud_trash.selection_stamp(session.digest, rows[0]) != tuple(session.selection['stamp']):
        raise SafetyError(cloud_trash.CHANGED)


def available(names, path, object_id):
    rows = names.get(drive.name_key(path.name), ())
    return not rows or (len(rows) == 1 and rows[0].get('ID') == object_id)


def preview(main, profile, entries, rule, cancel, report):
    if not entries or len(entries) > 10000 or len({entry.path.parent for entry in entries}) != 1:
        raise SafetyError('Ungültige Auswahl / Invalid selection')
    context = SimpleNamespace(cancel=cancel, check_cancel=lambda: commander_tools.check(cancel))
    scope = cloud_trash.remote_scope(main, profile)
    selected = selections(main, profile, entries, scope, context.check_cancel)
    first = next(iter(selected.values()))
    folder = first['relative'].rpartition('/')[0]
    session = drive.DriveSession(first, context)
    parent_id = session.parent(folder)
    names = siblings(session, folder)
    rules = commander_tools.rename_plan(
        selected, *rule, inspect=lambda path: (selected[path]['stamp'][2], ()),
        available=lambda source, target: available(names, target, selected[source]['stamp'][1]), cancel=cancel)
    result = []
    for row in rules:
        if row.source.name == row.destination.name:
            continue
        source = session.for_selection(selected[row.source])
        before = source.revision(source.selection['stamp'][1])
        require_row(source, names, row.source.name, parent_id, before)
        title, _ = drive.destination_title(source, before, row.source.name, row.destination.name)
        cloud_trash.relative_path(title)
        result.append(Row(row.source, row.destination, source.selection, before, title))
        report(len(result), row.source.name)
    return Plan(profile['id'], scope, folder, parent_id, session.identity, tuple(result))


def apply(main, engine, plan, *, label='multi_rename'):
    if not plan.rows:
        return
    first = plan.rows[0]
    profile = drive_profile(main, first.source)
    if not profile or profile['id'] != plan.profile_id or cloud_trash.remote_scope(main, profile) != plan.scope:
        raise SafetyError(cloud_trash.CHANGED)
    session = drive.DriveSession(first.selection, engine)
    if session.identity != plan.account or session.parent(plan.folder) != plan.parent_id:
        raise SafetyError(cloud_trash.CHANGED)
    names = siblings(session, plan.folder)
    for row in plan.rows:
        source = session.for_selection(row.selection)
        if source.revision(row.before['id']) != row.before or not available(names, row.destination, row.before['id']):
            raise SafetyError(cloud_trash.CHANGED)
        require_row(source, names, row.source.name, plan.parent_id, row.before)

    operation = engine.begin(label)
    try:
        for row in plan.rows:
            source = session.for_selection(row.selection)
            relative = '/'.join(filter(None, (plan.folder, row.destination.name)))
            drive.publish_relocation(engine, operation, source, row.before, row.source, row.destination,
                                     relative, row.title, plan.parent_id)
    finally:
        engine.finish(operation)
