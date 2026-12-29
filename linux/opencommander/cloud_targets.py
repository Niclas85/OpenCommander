"""Bind queued cloud writes to the provider folder and approved replacements."""
from hashlib import sha256
import os
from pathlib import Path
import re
import stat
import unicodedata

from . import cloud_vault, cloud_trash
from .cloud_listing import CloudError
from .external_cloud import root_for
from .operations import ConflictChanged, SafetyError, exists, unique_path
from .platform_support import is_link, validate_component
from .transfer_store import drop_identity


UNVERIFIED = ('Die externe Einbindung lässt sich keinem eindeutigen Cloud-Konto zuordnen. '
              'Der Uploadstatus bleibt offen. / The external mount cannot be matched to a single cloud account. '
              'Upload status is unconfirmed.')
NAME_OCCUPIED = 'Der Name ist bereits belegt. / The name is already in use.'
EMPTY_DIGEST = sha256(b'').hexdigest()
CREATION_CHANGED = 'Zwischenstand beim Anlegen geändert. / Creation staging changed.'


def supports_readback(profile):
    return bool(profile and (not profile.get('external') or profile.get('readback')))


def matches_folder(binding, expected):
    if expected is None:
        return True
    if not binding or len(expected) != 2 or binding['profile'] != expected[0]:
        return False
    scope = binding['scope']
    return cloud_trash.same_directory_identity(scope.get('kind'), scope.get('folder_id'), expected[1])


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
        raise cloud_trash.CloudConnectionChanged(cloud_trash.CHANGED)
    scope = cloud_trash.remote_scope(main, profile)
    relative = Path(directory).relative_to(root_for(main, profile)).as_posix()
    folder = '' if relative == '.' else cloud_trash.relative_path(relative)
    if any(binding['scope'].get(field) != value for field, value in scope.items()):
        raise cloud_trash.CloudConnectionChanged(cloud_trash.CHANGED)
    if binding['scope']['folder'] != folder:
        raise SafetyError(cloud_trash.CHANGED)
    cloud_trash.verify_scope_config(binding['scope'])


def can_replace(local, remote):
    if local is None or remote is None:
        return False
    return local[2] == stat.S_IFDIR if remote[1] else local[2] == stat.S_IFREG and local[3] == remote[2]


def missing_dropbox_stage_file(state, job, stage, target, cancel):
    """Check the provider before recreating a stale entry on a managed mount."""
    from .cloud_readback import target_scope
    from .online_ui import mount_path
    from .provider_mounts import rclone_mount

    scope = target_scope(job)
    if scope is None or scope['kind'] != 'dropbox' or scope.get('external_config'):
        return False
    directory = Path(job['directory'])
    if binding := job.get('cloud_target'):
        profile = binding['profile']
    else:
        # Archive uploads store their scope in the archive request and their
        # managed profile in the destination mount guard.
        profile = next((guard.get('profile') for guard in job['guards']
                        if guard['path'] == job['directory']), None)
    if not profile:
        return False
    mount = rclone_mount(directory)
    root = mount_path(state, profile)
    if (not mount or mount[0] != root or not cloud_vault.matches(Path(state), profile, scope['config'])
            or scope['remote'].partition(':')[0] != profile):
        return False
    if stage.parent != directory or not target.is_relative_to(stage / 'payload'):
        return False
    relative = directory.relative_to(root).as_posix()
    folder = '' if relative == '.' else cloud_trash.relative_path(relative)
    if scope['folder'] != folder:
        return False
    cloud_trash.configuration_section(Path(scope['config']), scope['remote'], 'dropbox')
    cloud_trash.verify_directory(scope, cancel)
    parent = '/'.join(filter(None, (folder, target.parent.relative_to(directory).as_posix())))
    cloud_trash.relative_path(parent)
    return cloud_trash.fresh_stamp(scope, parent, target.name, cancel, allow_missing=True) is None


def free_path(binding, source, directory, cancel, *, folder=False, exclusive=False, copy_suffix='', rejected=()):
    names = listing(binding['scope'], cancel)
    if exclusive:
        target = directory / source.name
        if key(source.name) in names or exists(target):
            raise ConflictChanged(NAME_OCCUPIED)
        return target
    return unique_path(directory, source.name, occupied=set(names).union(rejected), folder=folder, copy_suffix=copy_suffix)


def creation_name(job):
    return job.get('new_folder') or job.get('new_file')


def creation_source(state, job):
    name = creation_name(job)
    validate_component(name)
    if '/' in cloud_trash.relative_path(name) or not re.fullmatch(r'[a-f0-9]{32}', job['id']):
        raise SafetyError('Ungültiger Dateiname. / Invalid filename.')
    storage = 'new-folder-uploads' if 'new_folder' in job else 'new-file-uploads'
    return Path(state).absolute() / storage / job['id'] / name


def checked_creation_source(engine, job):
    source = creation_source(engine.state_dir, job)
    if (job['sources'] != [str(source)] or any(is_link(path) for path in
            (source, source.parent, source.parent.parent))):
        raise SafetyError(CREATION_CHANGED)
    return source


def prepare_creation(engine, job):
    source = checked_creation_source(engine, job)
    folder = 'new_folder' in job
    if job['roots'] is None and not exists(source):
        source.parent.parent.mkdir(mode=0o700, exist_ok=True)
        source.parent.mkdir(mode=0o700, exist_ok=True)
        if folder:
            source.mkdir()
        else:
            with source.open('xb') as stream:
                os.fsync(stream.fileno())
    verify_empty_creation(source, folder=folder)


def verify_empty_creation(path, *, folder):
    info = path.lstat()
    if folder:
        valid = stat.S_ISDIR(info.st_mode) and not is_link(path) and not any(path.iterdir())
    else:
        valid = stat.S_ISREG(info.st_mode) and info.st_size == 0 and info.st_nlink == 1
    if not valid:
        raise SafetyError(CREATION_CHANGED)


def clean_creation(engine, job):
    if not creation_name(job):
        return
    source = checked_creation_source(engine, job)
    if 'new_folder' in job:
        if exists(source):
            source.rmdir()
    else:
        source.unlink(missing_ok=True)
    if source.parent.is_dir():
        source.parent.rmdir()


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
