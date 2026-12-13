"""Bind queued cloud writes to the provider folder and approved replacements."""
from pathlib import Path
import stat
import unicodedata

from . import cloud_trash
from .cloud_listing import CloudError
from .external_cloud import root_for
from .operations import ConflictChanged, SafetyError, unique_path
from .transfer_store import drop_identity


UNVERIFIED = ('Die externe Einbindung lässt sich keinem eindeutigen Cloud-Konto zuordnen. '
              'Der Uploadstatus bleibt offen. / The external mount cannot be matched to a single cloud account. '
              'Upload status is unconfirmed.')


def supports_readback(profile):
    return bool(profile and (not profile.get('external') or profile.get('readback')))


def key(name):
    return unicodedata.normalize('NFC', name).casefold()


def listing(scope, cancel):
    cloud_trash.verify_directory(scope, cancel)
    names = {}
    for row in cloud_trash.fresh_rows(scope, scope['folder'], cancel):
        if isinstance(row.get('Name'), str):
            names.setdefault(key(row['Name']), []).append(row)
    cloud_trash.verify_scope_config(scope)
    return names


def conflicts(main, profile, directory, requested, cancel):
    external_config = None
    if profile.get('external'):
        definition = cloud_trash.remote_scope(main, profile)
        external_config = cloud_trash.configuration_digest(
            Path(definition['config']), definition['remote'], definition['kind'], stable_access_token=True)
    scope = cloud_trash.directory_scope(main, profile, directory, cancel)
    if external_config is not None:
        scope['external_config'] = external_config
    binding = dict(profile=profile['id'], scope=scope, replacements={})
    names = listing(scope, cancel)
    result = {}
    for name in requested:
        matches = names.get(key(name))
        if matches:
            stamp = (cloud_trash.selection_stamp('', matches[0])
                     if len(matches) == 1 and matches[0]['Name'] == name else None)
            result[name] = list(stamp[1:]) if stamp is not None else None
    return binding, result


def check_binding(main, directory, binding):
    if binding['scope'].get('external_config'):
        from .external_cloud import discover
        profile = next((row for row in discover() if row['id'] == binding['profile'] and
                        Path(directory).is_relative_to(root_for(main, row))), None)
    else:
        profile = cloud_trash.location(main, directory)
    if not supports_readback(profile) or profile['id'] != binding['profile']:
        raise SafetyError(cloud_trash.CHANGED)
    scope = cloud_trash.remote_scope(main, profile)
    relative = Path(directory).relative_to(root_for(main, profile)).as_posix()
    folder = '' if relative == '.' else cloud_trash.relative_path(relative)
    if (binding['scope']['folder'] != folder or
            any(binding['scope'].get(field) != value for field, value in scope.items())):
        raise SafetyError(cloud_trash.CHANGED)
    cloud_trash.verify_scope_config(binding['scope'])


def can_replace(local, remote):
    if local is None or remote is None:
        return False
    return local[2] == stat.S_IFDIR if remote[1] else local[2] == stat.S_IFREG and local[3] == remote[2]


def free_path(binding, source, directory, cancel, *, folder=False):
    names = listing(binding['scope'], cancel)
    return unique_path(directory, source.name, occupied=names, folder=folder)


def verify_replacement(binding, source, target, cancel):
    scope = binding['scope']
    try:
        cloud_trash.verify_directory(scope, cancel)
        remote = cloud_trash.fresh_stamp(scope, scope['folder'], target.name, cancel)
        cloud_trash.verify_scope_config(scope)
    except (CloudError, OSError) as error:
        # This is a read-only check. Resume may retry it with the saved payload.
        raise ConflictChanged(str(error)) from error
    except SafetyError as error:
        raise ConflictChanged(cloud_trash.CHANGED) from error
    if remote != binding['replacements'].get(str(source)):
        raise ConflictChanged(cloud_trash.CHANGED)


def replacement_stamp(binding, source, target, expected):
    try:
        current = drop_identity(target, directory=False)
    except FileNotFoundError as error:
        raise ConflictChanged(cloud_trash.CHANGED) from error
    if not can_replace(current, binding['replacements'].get(str(source))) or current != expected:
        raise ConflictChanged(cloud_trash.CHANGED)
    return current
