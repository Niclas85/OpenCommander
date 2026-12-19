"""Move direct cloud entries to their provider's trash without opening the mount."""
import configparser
from dataclasses import asdict, dataclass, replace
from hashlib import sha256
import os
import json
from pathlib import Path, PurePosixPath
import re
import subprocess
import time
import unicodedata

from .external_cloud import KINDS, config_for, profile_at_path, remote_for
from .operations import SafetyError
from .platform_support import host_environment
from . import rclone_runtime

_CHANGED = 'Online-Element oder Verbindung hat sich geändert. Ordner neu laden. / Cloud item or connection changed. Reload the folder.'
_UNSAFE = ('Kein sicherer Zugriff auf den Online-Papierkorb. Den direkten Online-Ort oder die Website des Anbieters öffnen. / '
           'Provider trash is unavailable here. Open the direct online location or the provider website.')
_UNCERTAIN = ('Anbieter hat den Papierkorb nicht bestätigt. Dateiliste und Anbieter-Papierkorb vor einem neuen Versuch prüfen. / '
              'The provider did not confirm trashing. Check the file list and provider trash before retrying.')

PROVIDERS = {'drive': 'Google Drive', 'onedrive': 'OneDrive', 'dropbox': 'Dropbox',
             'iclouddrive': 'iCloud Drive', 'pcloud': 'pCloud'}


class _ProviderTrashDenied(SafetyError):
    pass


@dataclass(frozen=True)
class Selection:
    path: Path
    name: str
    profile: dict
    relative: str
    version: tuple
    identity: str
    recycle_version: str | None = None


def unavailable_message():
    return _UNSAFE


def provider_for(main, path):
    match = profile_at_path(main, path, KINDS)
    if match:
        return match[0]['kind']
    from .places_ui import local_provider_kind
    if os.name == 'nt':
        from .platform_support import canonical_path
        from .windows_mounts import named_pcloud_mounts, pcloud_webdav_path
        path = canonical_path(path)
        alias = profile_at_path(main, path, KINDS)
        if alias:
            return alias[0]['kind']
        if pcloud_webdav_path(main, path) or any(path.is_relative_to(canonical_path(root))
                                                 for root in named_pcloud_mounts(main)):
            return 'pcloud'
        from .filesystem import cloud_provider_candidates

        roots = getattr(main, 'local_cloud_providers', None)
        if roots is None:
            roots = cloud_provider_candidates()
        for root, kind in roots.items():
            if kind and path.is_relative_to(canonical_path(root)):
                return kind
        from .windows_native import registered_sync_item

        if registered_sync_item(path):
            # Cloud Files membership alone does not identify a provider account
            # or guarantee remote trash semantics and upload completion.
            return 'sync'
    for root in getattr(main, 'local_cloud_places', ()):
        if path.is_relative_to(root):
            return local_provider_kind(root)
    return None


def version(row, *, kind=None):
    """Keep backend metadata used to re-identify the displayed object."""
    metadata = row.get('Metadata')
    field = 'content-type' if kind == 'drive' else 'icloud-etag'
    revision = metadata.get(field) if isinstance(metadata, dict) else None
    return (row.get('ID'), row.get('IsDir'), row.get('Size', 0), row.get('ModTime', ''), revision)


def _read_section(config, profile):
    parsed = configparser.ConfigParser(interpolation=None)
    try:
        parsed.read(config, encoding='utf-8-sig')
        section = dict(parsed[profile['id']])
        if (section.get('type') != profile['kind']
                or any(section.get(key) for key in ('service_account_file', 'service_account_credentials',
                                                     'impersonate', 'root_folder_id') if profile['kind'] == 'onedrive')):
            raise ValueError()
        return section
    except (ValueError, KeyError, OSError, configparser.Error):
        raise SafetyError(_CHANGED) from None


def _section_identity(section):
    details = dict(section)
    try:
        token = json.loads(details.pop('token', '{}'))
        # Ignore short-lived bearer renewals, but bind reconfiguration or a
        # changed refresh credential to a fresh selection and confirmation.
        session_key = token.get('refresh_token') or token.get('access_token', '')
        if not isinstance(session_key, str):
            raise ValueError()
        details['session_key'] = session_key
        return sha256(json.dumps(details, sort_keys=True).encode('utf-8')).hexdigest()
    except (ValueError, TypeError, AttributeError):
        raise SafetyError(_CHANGED) from None


def _identity(config, profile, *, snapshot=None):
    if os.name == 'nt' and Path(config).parent.name == 'online' and not profile.get('external'):
        from .cloud_binding import check

        return check(config, profile, snapshot=snapshot)
    return _section_identity(_read_section(config, profile) if snapshot is None else snapshot)


def has_provider_identity(entry):
    return (isinstance(entry.provider_id, str)
            and re.fullmatch(r'[!-~]{1,1024}', entry.provider_id) is not None
            and bool(entry.provider_version)
            and entry.provider_version[0] == entry.provider_id)


def select(main, entry):
    resolved = profile_at_path(main, entry.path, KINDS)
    if not resolved or resolved[0].get('external'):
        raise SafetyError(_UNSAFE)
    profile, relative = resolved
    parts = relative.split('/')
    base_parts = profile.get('remote_directory', '').strip('/').split('/') if profile.get('remote_directory') else []
    if (profile['kind'] not in PROVIDERS or not re.fullmatch(r'oc_[A-Za-z0-9]+', profile['id'])
            or not relative or any(not part or part in ('.', '..') or '\\' in part or
                                   not part.isprintable() or part.casefold().startswith('.opencommander')
                                   for part in base_parts + parts)
            or parts[-1] != entry.name or entry.link or entry.member
            or not has_provider_identity(entry)):
        raise SafetyError(_CHANGED)
    return Selection(entry.path, entry.name, dict(profile), relative, entry.provider_version,
                     _identity(config_for(main, profile), profile))


def _arguments(binary, config, profile, relative, directory):
    flags = ['--config', str(config), '--contimeout', '8s', '--timeout', '20s',
             '--retries', '1', '--low-level-retries', '1']
    flags += {'drive': ['--drive-use-trash=true'], 'onedrive': ['--onedrive-hard-delete=false']}.get(profile['kind'], [])
    if directory:
        if profile['kind'] == 'iclouddrive':
            relative = unicodedata.normalize('NFC', relative)
        return [binary, *flags, 'rc', '--loopback', '--', 'operations/purge',
                'fs=' + remote_for(profile, ''), 'remote=' + relative]
    return [binary, *flags, 'deletefile', '--', remote_for(profile, relative)]


def _environment():
    # The protected profile supplies credentials and the provider address.
    # Ambient rclone options can otherwise override a remote or trash mode.
    return {key: value for key, value in host_environment().items() if not key.upper().startswith('RCLONE_')}


def _parent_rows(binary, config, selection, cancel, deadline=None, *, trashed=False, hash_type=None, guard=None):
    from .cloud_listing import query
    parent = str(PurePosixPath(selection.relative).parent)
    kind = selection.profile['kind']
    if kind == 'iclouddrive' and not selection.profile.get('external'):
        binary = rclone_runtime.icloud_binary() or binary
    command = [binary, '--config', str(config), 'lsjson', remote_for(selection.profile, '' if parent == '.' else parent),
               '--no-mimetype', '--contimeout', '8s', '--timeout', '15s', '--retries', '1', '--low-level-retries', '1']
    if kind == 'iclouddrive' or (os.name == 'nt' and kind == 'drive'):
        command.append('--metadata')
    if trashed:
        command.append('--drive-trashed-only')
    if hash_type:
        command.extend(('--hash-type', hash_type))
        if kind == 'onedrive' and hash_type == 'quickxor':
            command.extend(('--onedrive-hash-type', 'quickxor'))
    kwargs = {'guard': guard} if guard is not None else {}
    return query(command, cancel, time.monotonic() + 26 if deadline is None else deadline, environment=_environment(), **kwargs)


def _current_item(binary, config, selection, cancel, *, exact_version=True, deadline=None, guard=None):
    expected = unicodedata.normalize('NFC', selection.name).casefold()
    # Keep the same name and object ID even when the caller only needs current metadata.
    kwargs = {'guard': guard} if guard is not None else {}
    rows = _parent_rows(binary, config, selection, cancel, deadline, **kwargs)
    matches = [row for row in rows if isinstance(row.get('Name'), str)
               and unicodedata.normalize('NFC', row['Name']).casefold() == expected]
    if len(matches) != 1 or matches[0].get('Path') != selection.name:
        raise SafetyError(_CHANGED)
    observed = version(matches[0], kind=selection.profile['kind'])
    if observed[:2] != selection.version[:2] or (exact_version and observed != selection.version):
        raise SafetyError(_CHANGED)
    return matches[0]


def _read_selected_item(main, selection, cancel, *, exact_version=True, deadline=None, guard=None):
    profile = selection.profile
    if profile_at_path(main, selection.path, KINDS) != (profile, selection.relative):
        raise SafetyError(_CHANGED)
    config = config_for(main, profile)
    if _identity(config, profile) != selection.identity:
        raise SafetyError(_CHANGED)
    binary = rclone_runtime.binary()
    if not binary:
        raise SafetyError('Cloud-Backend nicht verfügbar / Cloud backend unavailable')
    row = _current_item(binary, config, selection, cancel, exact_version=exact_version, deadline=deadline, guard=guard)
    if (profile_at_path(main, selection.path, KINDS) != (profile, selection.relative)
            or _identity(config, profile) != selection.identity):
        raise SafetyError(_CHANGED)
    return row


def verify_read_selection(main, selection, cancel):
    """Check the exact version of a displayed item before or after reading its contents."""
    _read_selected_item(main, selection, cancel)


def dropbox_folder_fingerprint(main, selection, cancel):
    """Bind a mounted Dropbox folder copy to its provider objects and file hashes."""
    inventory = _dropbox_folder_inventory(main, selection, cancel)
    return sha256(json.dumps([selection.identity, selection.version, inventory], sort_keys=True).encode()).hexdigest()


def _dropbox_folder_inventory(main, selection, cancel):
    from .cloud_listing import query

    if selection.profile['kind'] != 'dropbox' or selection.version[1] is not True:
        raise SafetyError(_CHANGED)
    deadline = time.monotonic() + 45
    _read_selected_item(main, selection, cancel, deadline=deadline)
    profile = selection.profile
    config = config_for(main, profile)
    binary = rclone_runtime.binary()
    if not binary:
        raise SafetyError(_CHANGED)
    command = [binary, '--config', str(config), 'lsjson', '--recursive', '--hash-type', 'dropbox',
               '--contimeout', '8s', '--timeout', '20s', '--retries', '1', '--low-level-retries', '1',
               '--', remote_for(profile, selection.relative)]
    rows = query(command, cancel, deadline, environment=_environment(), provider_kind='dropbox')
    inventory = {}
    names = set()
    for row in rows:
        path = row.get('Path')
        identifier, is_directory, size, modified, _ = version(row, kind='dropbox')
        if (not isinstance(path, str) or '\\' in path or '\x00' in path
                or any(part in ('', '.', '..') for part in path.split('/'))
                or not isinstance(identifier, str) or not identifier or type(is_directory) is not bool):
            raise SafetyError(_CHANGED)
        normalized = unicodedata.normalize('NFC', path).casefold()
        if normalized in names:
            raise SafetyError(_CHANGED)
        names.add(normalized)
        if is_directory:
            inventory[path] = (identifier, True)
            continue
        hashes = row.get('Hashes')
        if not isinstance(hashes, dict):
            raise SafetyError(_CHANGED)
        checksum = next((value for kind, value in hashes.items()
                         if kind.casefold() in ('dropbox', 'dropboxhash')), None)
        if (type(size) is not int or size < 0 or not isinstance(checksum, str)
                or not re.fullmatch(r'[a-f0-9]{64}', checksum)):
            raise SafetyError(_CHANGED)
        inventory[path] = (identifier, False, size, modified, checksum)
    _read_selected_item(main, selection, cancel, deadline=deadline)
    return inventory


def dropbox_destination_inventory(main, path, profile, relative, cancel):
    """Read the published Dropbox tree from the same managed profile as the mounted copy."""
    from .provider_mounts import mount_namespace_path

    path = mount_namespace_path(path)
    config = config_for(main, profile)
    binding = _identity(config, profile)
    binary = rclone_runtime.binary()
    if not relative or not binary or profile_at_path(main, path, {'dropbox'}) != (profile, relative):
        raise SafetyError(_CHANGED)
    selection = Selection(path, path.name, profile, relative, (), binding)
    rows = _parent_rows(binary, config, selection, cancel)
    name = unicodedata.normalize('NFC', path.name).casefold()
    matches = [row for row in rows if isinstance(row.get('Name'), str)
               and unicodedata.normalize('NFC', row['Name']).casefold() == name]
    if len(matches) != 1 or matches[0].get('Path') != path.name:
        raise SafetyError(_CHANGED)
    root = version(matches[0], kind='dropbox')
    if not isinstance(root[0], str) or not root[0] or root[1] is not True:
        raise SafetyError(_CHANGED)
    selection = Selection(path, path.name, profile, relative, root, binding)
    inventory = {'.': (root[:2], None)}
    for path_name, entry in _dropbox_folder_inventory(main, selection, cancel).items():
        inventory[path_name] = (entry[:2], None) if entry[1] else (entry[:-1], entry[-1])
    return binding, inventory


def read_verified_profile(main, selection, cancel):
    """Read credentials from the same profile verified against the displayed item."""
    _read_selected_item(main, selection, cancel, exact_version=False)
    config = config_for(main, selection.profile)
    section = _read_section(config, selection.profile)
    if _identity(config, selection.profile, snapshot=section) != selection.identity:
        raise SafetyError(_CHANGED)
    return section


def read_selected_metadata(main, selection, cancel):
    """Read current properties of the same item, independent of any cached listing."""
    from .cloud_listing import CloudListings
    deadline = time.monotonic() + 26
    if not hasattr(main, 'cloud_listings'):
        main.__dict__.setdefault('cloud_listings', CloudListings())
    with main.cloud_listings.configuration_access(config_for(main, selection.profile), cancel, deadline):
        return _read_selected_item(main, selection, cancel, exact_version=False, deadline=deadline)


def read_selected_directory_size(main, selection, cancel, *, deadline=None, progress=None):
    """Check the selected directory before and after a count against the provider."""
    from .cloud_listing import CloudListings, cloud_directory_size, query
    profile = selection.profile
    config = config_for(main, profile)
    binary = rclone_runtime.binary()
    if not binary:
        raise SafetyError('Cloud-Backend nicht verfügbar / Cloud backend unavailable')
    deadline = time.monotonic() + 8 if deadline is None else deadline
    if not hasattr(main, 'cloud_listings'):
        main.__dict__.setdefault('cloud_listings', CloudListings())

    def access():
        return main.cloud_listings.configuration_access(config, cancel, deadline)

    def read_folder(command, cancel, deadline):
        return query(command, cancel, deadline, environment=_environment(), provider_kind=profile['kind'], guard=access())

    def check_progress(value):
        if (profile_at_path(main, selection.path, KINDS) != (profile, selection.relative)
                or _identity(config, profile) != selection.identity):
            raise SafetyError(_CHANGED)
        if progress is not None:
            progress(value)

    folder = _read_selected_item(main, selection, cancel, exact_version=False, deadline=deadline, guard=access())
    onedrive_owner = ''
    if profile['kind'] == 'onedrive':
        owner, _, item = folder['ID'].partition('#')
        if item:
            onedrive_owner = owner
    result = cloud_directory_size(binary, config, remote_for(profile, selection.relative),
                                  cancel, provider_kind=profile['kind'], deadline=deadline,
                                  read_folder=read_folder, progress=check_progress, onedrive_owner=onedrive_owner)
    if result.get('timed_out'):
        check_progress(result)
    else:
        _read_selected_item(main, selection, cancel, exact_version=False, deadline=deadline, guard=access())
    return result


def native_google_document(entry):
    return (not entry.directory and not entry.link and not entry.member
            and len(entry.provider_version or ()) == 5
            and entry.provider_version[4] == 'application/vnd.google-apps.document'
            and entry.path.suffix.casefold() == '.docx')


def selection_record(selection):
    saved = asdict(selection)
    saved.pop('recycle_version')
    saved['path'] = str(selection.path)
    saved['version'] = list(selection.version)
    return saved


def selection_from_record(saved):
    return Selection(**{**saved, 'path': Path(saved['path']), 'version': tuple(saved['version'])})


def drive_native_same_profile(main, selection, directory):
    match = profile_at_path(main, directory, {'drive'})
    return match is not None and match[0] == selection.profile


def _drive_move_state(main, selection, destination, cancel, *, private_name=None):
    from .cloud_listing import query

    binary = rclone_runtime.binary()
    source = selection.path
    if not binary or source == destination and source.name == destination.name:
        raise SafetyError(_CHANGED)
    profile = selection.profile
    config = config_for(main, profile)
    if _identity(config, profile) != selection.identity:
        raise SafetyError(_CHANGED)
    common = [binary, '--config', str(config), 'lsjson', '--metadata', '--drive-skip-shortcuts',
              '--contimeout', '8s', '--timeout', '15s', '--retries', '1', '--low-level-retries', '1']
    deadline = time.monotonic() + 40
    listings = {}
    root = profile['id'] + ':'

    def rows(folder):
        if folder not in listings:
            listings[folder] = query([*common, '--', root + folder], cancel, deadline,
                                     environment=_environment(), provider_kind='drive')
        return listings[folder]

    def fold(name):
        return unicodedata.normalize('NFC', name).casefold()

    def exact(listing, name, *, case_rename=False):
        matches = [row for row in listing if isinstance(row.get('Name'), str)
                   and fold(row['Name']) == fold(name)]
        if len(matches) > 1:
            raise SafetyError(_CHANGED)
        if not matches:
            return None
        row = matches[0]
        if row['Name'] != name:
            if case_rename and row['Name'] in (source.name, destination.name):
                return None
            raise SafetyError(_CHANGED)
        if row.get('Path') != name:
            raise SafetyError(_CHANGED)
        return row

    observed = []
    for path in (source, destination):
        if (not path.name.isprintable()
                or path.name.casefold().startswith('.opencommander') and path.name != private_name):
            raise SafetyError(_CHANGED)
        if not selection.version[1] and path.suffix.casefold() != '.docx':
            raise SafetyError('Google-Dokumente behalten die DOCX-Endung / Native Google documents keep their .docx extension')
        binding = profile_at_path(main, path.parent, {'drive'})
        if binding is None or binding[0] != profile:
            raise SafetyError(_CHANGED)
        relative = '/'.join(part for part in (profile.get('remote_directory', ''), binding[1]) if part)
        if any(part.casefold().startswith('.opencommander') for part in relative.split('/')):
            raise SafetyError(_CHANGED)
        grandparent, _, parent_name = relative.rpartition('/')
        if relative:
            parent = exact(rows(grandparent), parent_name)
            if not parent or parent.get('IsDir') is not True or not parent.get('ID'):
                raise SafetyError(_CHANGED)
            parent_id = parent['ID']
        else:
            # A configured account root is bound by the same protected profile identity.
            parent_id = 'profile-root:' + selection.identity
        row = exact(rows(relative), path.name, case_rename=source == destination)
        observed.append((parent_id, version(row, kind='drive') if row else None))
    if _identity(config, profile) != selection.identity:
        raise SafetyError(_CHANGED)
    return observed


def _rename_binding(value):
    # Google can update a folder's modification time on a name-only PATCH.
    # Its identity and recursively verified children bind the transaction.
    if value and value[1]:
        return (*value[:3], '', value[4])
    return value


def _drive_rename_tree(main, selection, path, cancel):
    if not selection.version[1]:
        return None
    inventory = drive_copy_inventory(main, path, cancel, selected_version=selection.version, preserve_native=True)
    if inventory is None:
        raise SafetyError(_CHANGED)
    return inventory[0]


def _rename_drive_case(main, selection, start, end, parent_id, check_cancel, on_write=None):
    """WinFsp treats the two names as aliases. Change the Google object by ID."""
    from urllib.error import HTTPError, URLError
    from urllib.request import Request, urlopen

    profile = selection.profile
    config = config_for(main, profile)
    section = _read_section(config, profile)
    identifier = selection.version[0]
    if (_identity(config, profile, snapshot=section) != selection.identity or not isinstance(identifier, str)
            or not re.fullmatch(r'[A-Za-z0-9_-]+', identifier)):
        raise SafetyError(_CHANGED)
    token = json.loads(section.get('token', '{}')).get('access_token')
    if not isinstance(token, str) or not re.fullmatch(r'[!-~]+', token):
        raise SafetyError('Google-Verbindung erneut öffnen / Reopen the Google connection')
    fields = 'id,name,parents,trashed,mimeType'

    def api(item, *, payload=None, etag=None):
        check_cancel()
        url = f'https://www.googleapis.com/drive/v3/files/{item}?supportsAllDrives=true&fields={fields}'
        headers = {'Authorization': 'Bearer ' + token}
        data = None
        if payload is not None:
            data = json.dumps(payload).encode('utf-8')
            headers['Content-Type'] = 'application/json'
            if etag:
                headers['If-Match'] = etag
        try:
            request = Request(url, headers=headers, data=data, method='PATCH' if data is not None else 'GET')
            if data is not None and on_write is not None:
                on_write()
            with urlopen(request, timeout=15) as response:
                return json.load(response), response.headers.get('ETag')
        except HTTPError as error:
            raise OSError(f'Google-Namensänderung fehlgeschlagen / Google rename failed (HTTP {error.code})') from None
        except (URLError, TimeoutError, ValueError):
            raise OSError('Google-Namensänderung nicht bestätigt / Google rename not confirmed') from None

    if parent_id.startswith('profile-root:'):
        parent_id = section.get('root_folder_id') or section.get('team_drive') or api('root')[0].get('id')
    current, tag = api(identifier)
    expect_type = 'application/vnd.google-apps.folder' if selection.version[1] else 'application/vnd.google-apps.document'
    source_name, next_name = (start.name, end.name) if selection.version[1] else (start.stem, end.stem)
    if (current.get('id') != identifier or current.get('name') != source_name or not parent_id
            or current.get('parents') != [parent_id] or current.get('trashed') is not False
            or current.get('mimeType') != expect_type or _identity(config, profile) != selection.identity):
        raise SafetyError(_CHANGED)
    result, _ = api(identifier, payload={'name': next_name}, etag=tag)
    if result.get('id') != identifier or result.get('name') != next_name:
        raise OSError('Google-Namensänderung nicht bestätigt / Google rename not confirmed')


def _native_rename(engine, main, selection, destination, proof, *, tree=None, private_name=None, undo=False, on_write=None):
    from .operations import UndoConflict, rename_new
    from .online_ui import mount_profile
    from .platform_support import validate_component

    def conflict():
        return UndoConflict('drive_document_changed', destination,
                            'Google-Objekt, Name oder Ordner geändert. / Google item, name or folder changed.')

    validate_component(destination.name)
    mount_profile(main, selection.profile, engine.cancel)
    def state():
        options = {'private_name': private_name} if private_name else {}
        return [(parent, _rename_binding(value))
                for parent, value in _drive_move_state(main, selection, destination, engine.cancel, **options)]

    current = state()
    if [parent for parent, _ in current] != proof:
        raise conflict()
    binding = _rename_binding(selection.version)
    expected = [None, binding] if undo else [binding, None]
    versions = [value for _, value in current]
    start, end = (destination, selection.path) if undo else (selection.path, destination)
    completed = list(zip(proof, reversed(expected)))

    def verify_tree(path):
        if selection.version[1] and _drive_rename_tree(main, selection, path, engine.cancel) != tree:
            raise conflict()

    if current == completed:
        verify_tree(end)
        if on_write is not None:
            on_write()  # The provider already applied an earlier attempt.
        return
    if versions != expected:
        raise conflict()
    verify_tree(start)
    engine.check_cancel()
    try:
        if start == end and start.name != end.name:
            _rename_drive_case(main, selection, start, end, proof[1 if undo else 0], engine.check_cancel, on_write)
        else:
            if on_write is not None:
                on_write()
            rename_new(start, end)
    except OSError:
        # A network error can arrive after Google has accepted the update.
        if state() != completed:
            raise
    else:
        if state() != completed:
            raise conflict()
    verify_tree(end)


def _drive_rename_record(selection, destination, observed, tree, *, protected_target=False):
    return dict(source=str(selection.path), destination=str(destination), kind='move', backup=None,
                snapshot=None, reverted=False, drive_native=dict(
                    selection=selection_record(selection), parents=[parent for parent, _ in observed],
                    tree=tree, protected_target=protected_target))


def _apply_drive_rename_record(engine, main, record, *, undo=False, on_write=None):
    proof = record['drive_native']
    selection = selection_from_record(proof['selection'])
    destination = Path(record['destination'])
    if (str(selection.path) != record['source'] or selection.profile not in main.online_profiles
            or not drive_native_same_profile(main, selection, selection.path.parent)):
        raise SafetyError(_CHANGED)
    private_name = None
    if proof.get('protected_target'):
        pattern = (r'\.OpenCommanderDriveReplace-[a-f0-9]{32}' if selection.version[1]
                   else r'\.OpenCommanderDriveMove-[a-f0-9]{32}\.docx')
        if destination.parent != selection.path.parent or not re.fullmatch(pattern, destination.name):
            raise SafetyError(_CHANGED)
        private_name = destination.name
    _native_rename(engine, main, selection, destination, proof['parents'], tree=proof.get('tree'),
                   private_name=private_name, undo=undo, on_write=on_write)


def rename_native_drive(engine, main, selection, destination, *, label='rename', job_id=None, on_write=None):
    from .operations import UndoConflict
    from .platform_support import validate_component

    validate_component(destination.name)
    operation = next((row for row in engine.history if row['id'] == job_id), None) if job_id else None
    created = operation is None
    if created:
        observed = _drive_move_state(main, selection, destination, engine.cancel)
        if [value for _, value in observed] != [selection.version, None]:
            raise UndoConflict('drive_document_changed', destination,
                               'Die Google-Quelle oder der Zielname wurde geändert. / Google source or target name changed.')
        tree = _drive_rename_tree(main, selection, selection.path, engine.cancel)
        operation = engine.begin(label)
        if job_id:
            operation['id'] = job_id
        operation['error'] = 'Google-Bestätigung ausstehend / Waiting for Google confirmation'
        record = _drive_rename_record(selection, destination, observed, tree)
        with engine.history_lock:
            operation['records'].append(record)
            engine.save()  # Persist the provider IDs before the mutation.
    else:
        record, = operation['records']
        if record.get('drive_native', {}).get('selection') != selection_record(selection) or record['destination'] != str(destination):
            raise SafetyError(_CHANGED)
    issued = False

    def notify_write():
        nonlocal issued
        issued = True
        if on_write is not None:
            on_write()

    try:
        _apply_drive_rename_record(engine, main, record, on_write=notify_write)
    except Exception:
        if created and not issued and job_id is None:
            with engine.history_lock:
                engine.history.remove(operation)
                engine.save()
        raise
    with engine.history_lock:
        operation.pop('error', None)
        engine.save()
    return operation


def _drive_history_main(engine):
    from types import SimpleNamespace
    from PySide6.QtCore import QSettings
    from .external_cloud import read_windows_profiles

    options = QSettings(str(engine.state_dir / 'settings.ini'), QSettings.IniFormat)
    profiles, _ = read_windows_profiles(options.value('online_profiles', '[]'),
                                        options.value('online_profile_scope_version', 0))
    return SimpleNamespace(state_dir=engine.state_dir, online_profiles=profiles)


def mounted_move_file_receipt(main, path, cancel, *, identity=None, directory=False):
    """Read a file or folder proof, including paths in a recovery directory."""
    resolved = profile_at_path(main, path, {'drive', 'dropbox', 'onedrive'})
    binary = rclone_runtime.binary()
    if not resolved or resolved[0].get('external') or not binary:
        raise SafetyError(_CHANGED)
    profile, relative = resolved
    config = config_for(main, profile)
    binding = _identity(config, profile)
    if identity is not None and binding != identity:
        raise SafetyError(_CHANGED)
    selection = Selection(path, path.name, profile, relative, (), binding)
    name = unicodedata.normalize('NFC', path.name).casefold()
    hash_type, width = {'drive': ('md5', 32), 'dropbox': ('dropbox', 64),
                        'onedrive': ('quickxor', 40)}[profile['kind']]
    rows = _parent_rows(binary, config, selection, cancel, hash_type=None if directory is True else hash_type)
    matches = [row for row in rows if isinstance(row.get('Name'), str)
               and unicodedata.normalize('NFC', row['Name']).casefold() == name]
    if _identity(config, profile) != binding:
        raise SafetyError(_CHANGED)
    if not matches:
        return None
    if len(matches) != 1 or matches[0].get('Path') != path.name:
        raise SafetyError(_CHANGED)
    observed = version(matches[0], kind=profile['kind'])
    if not observed[0] or (directory is not None and observed[1] is not directory):
        raise SafetyError(_CHANGED)
    if observed[1] is True:
        return dict(identity=binding, version=[observed[0], True])
    checksums = matches[0].get('Hashes') or {}
    digest = next((value for kind, value in checksums.items()
                   if kind.casefold() in (hash_type, hash_type + 'hash')), None)
    if observed[1] is not False or not isinstance(digest, str) or not re.fullmatch(
            f'[a-f0-9]{{{width}}}', digest):
        raise SafetyError(_CHANGED)
    return dict(identity=binding, version=list(observed), checksum=digest)


def undo_native_drive_rename(engine, record):
    _apply_drive_rename_record(engine, _drive_history_main(engine), record, undo=True)


def _plan_drive_folder_replacement(engine, main, job, selection, destination):
    observed = _drive_move_state(main, selection, destination, engine.cancel)
    original, displaced = (value for _, value in observed)
    match = profile_at_path(main, destination, {'drive'})
    if (original != selection.version or not displaced or not displaced[1] or not displaced[0]
            or displaced[0] == original[0] or not match or match[0] != selection.profile
            or not re.fullmatch(r'[a-f0-9]{32}', job['id'])):
        raise SafetyError('Google-Quell- oder Zielordner geändert / Google source or target folder changed')
    target = Selection(destination, destination.name, selection.profile, match[1], displaced, selection.identity)
    backup = destination.with_name('.OpenCommanderDriveReplace-' + job['id'])
    backup_state = _drive_move_state(main, target, backup, engine.cancel, private_name=backup.name)
    if [value for _, value in backup_state] != [displaced, None]:
        raise SafetyError(_CHANGED)
    return dict(
        phase='planned',
        displaced=_drive_rename_record(target, backup, backup_state,
                                       _drive_rename_tree(main, target, destination, engine.cancel),
                                       protected_target=True),
        incoming=_drive_rename_record(selection, destination, observed,
                                      _drive_rename_tree(main, selection, selection.path, engine.cancel)))


def replace_drive_folder(engine, main, job, selection, destination):
    """Move both provider objects in place and journal each confirmed boundary."""
    plan = job.get('drive_replacement')
    if plan is None:
        plan = _plan_drive_folder_replacement(engine, main, job, selection, destination)
        job['drive_replacement'] = plan
        engine.transfers.save(job)
    previous, incoming = plan['displaced'], plan['incoming']
    if (incoming['drive_native']['selection'] != selection_record(selection)
            or incoming['destination'] != str(destination) or previous['source'] != str(destination)
            or Path(previous['destination']).name != '.OpenCommanderDriveReplace-' + job['id']):
        raise SafetyError(_CHANGED)
    if plan['phase'] == 'planned':
        _apply_drive_rename_record(engine, main, previous)
        plan['phase'] = 'backed_up'
        engine.transfers.save(job)
    if plan['phase'] != 'backed_up':
        raise SafetyError(_CHANGED)
    _verify_drive_replacement_backup(engine, main, previous)
    _apply_drive_rename_record(engine, main, incoming)
    with engine.history_lock:
        operation = next((row for row in engine.history if row['id'] == job['id']), None)
        if operation is None:
            operation = engine.begin('move')
            operation.update(id=job['id'], records=[previous, incoming])
            engine.save()
        elif operation['records'] != [previous, incoming]:
            raise SafetyError(_CHANGED)
    return operation


def _verify_drive_replacement_backup(engine, main, record):
    from .operations import UndoConflict

    proof = record['drive_native']
    displaced = selection_from_record(proof['selection'])
    backup = Path(record['destination'])
    if _drive_rename_tree(main, displaced, backup, engine.cancel) != proof['tree']:
        raise UndoConflict('drive_backup_changed', backup,
                           'Google-Sicherung geändert / Google recovery folder changed')


def preflight_drive_replacement_undo(engine, operation):
    if len(operation['records']) == 2:
        previous, incoming = operation['records']
        if previous.get('drive_native', {}).get('protected_target') and incoming.get('drive_native'):
            _verify_drive_replacement_backup(engine, _drive_history_main(engine), previous)


def discard_drive_replacement(engine, job):
    plan = job['drive_replacement']
    main = _drive_history_main(engine)
    rollback = engine.fork()  # Discard still needs to run after the worker's cancel signal.
    phase = job.get('discard_pending')
    if phase not in ('drive-source', 'drive-backup'):
        phase = 'drive-source' if plan['phase'] == 'backed_up' else 'drive-backup'
        job['discard_pending'] = phase
        engine.transfers.save(job)
    if phase == 'drive-source':
        _verify_drive_replacement_backup(rollback, main, plan['displaced'])
        _apply_drive_rename_record(rollback, main, plan['incoming'], undo=True)
        job['discard_pending'] = 'drive-backup'
        engine.transfers.save(job)
    _apply_drive_rename_record(rollback, main, plan['displaced'], undo=True)
    with engine.history_lock:
        engine.history[:] = [row for row in engine.history if row['id'] != job['id']]
        engine.save()


def dropbox_move_profile(main, directory):
    match = profile_at_path(main, directory, {'dropbox'})
    if not match or match[0].get('external'):
        return None
    profile = match[0]
    return dict(profile=profile, identity=_identity(config_for(main, profile), profile))


def drive_export_record(engine, selection):
    from .operations import make_private_directory
    from .platform_support import native_path

    stage = make_private_directory(engine.state_dir, '.OpenCommanderDriveExport-')
    info = native_path(stage).lstat()
    return stage, dict(stage=str(stage), identity=[info.st_dev, info.st_ino],
                       selection=selection_record(selection))


def prepare_drive_export(main, engine, job):
    """Seal the exported bytes before the queue can copy them to the target."""
    from .online_ui import mount_profile
    from .platform_support import native_path, is_link
    from .resumable_copy import digest_file, drive_export_staging
    from .operations import exists
    import stat
    from zipfile import BadZipFile, ZipFile

    record = job['drive_export']
    if job['roots'] and all(root['status'] == 'done' for root in job['roots']):
        return None
    drive_export_staging(engine, job)
    saved = record['selection']
    target, = (Path(source) for source in job['sources'])
    if target.name != saved['name'] or target.suffix.casefold() != '.docx':
        raise SafetyError(_CHANGED)
    target = native_path(target)
    if not record.get('sha256'):
        selection = selection_from_record(saved)
        if selection.profile['kind'] != 'drive' or selection.version[4] != 'application/vnd.google-apps.document':
            raise SafetyError(_CHANGED)
        profile = next((row for row in main.online_profiles if row == selection.profile), None)
        if profile is None:
            raise SafetyError(_CHANGED)
        mount_profile(main, dict(profile), engine.cancel)

        def verify_source():
            verify_read_selection(main, selection, engine.cancel)

        verify_source()
        if exists(target):
            # A process may have exited between writing to private staging and
            # sealing the result in the journal. Recheck the original first.
            if is_link(target) or not stat.S_ISREG(target.lstat().st_mode):
                raise SafetyError(_CHANGED)
            target.unlink()
        engine.copy_to(selection.path, target, before_publish=verify_source)
        try:
            with ZipFile(target) as document:
                if not {'[Content_Types].xml', 'word/document.xml'} <= set(document.namelist()):
                    raise BadZipFile()
        except BadZipFile as error:
            raise SafetyError('Ungültiger DOCX-Export / Invalid DOCX export') from error
        record['sha256'] = digest_file(engine, target)
        engine.transfers.save(job)

    def verify_payload(source, payload):
        if native_path(source) != target or digest_file(engine, payload) != record['sha256']:
            raise SafetyError('Vorbereiteter DOCX-Export wurde geändert / Prepared DOCX export changed')

    verify_payload(target, target)
    return verify_payload


def drive_export_backup(source, job_id):
    return Path(source).with_name('.OpenCommanderDriveMove-' + job_id + '.docx')


def _dropbox_content_hash(path, check_cancel):
    from .platform_support import native_path
    total = sha256()
    with native_path(path).open('rb') as stream:
        while block := stream.read(4 * 1024 * 1024):
            check_cancel()
            total.update(sha256(block).digest())
    return total.hexdigest()


def _read_move_dropbox(main, authorization, path, engine):
    from .cloud_listing import query
    profile = authorization['profile']
    matched = profile_at_path(main, path, {'dropbox'})
    if matched is None or matched[0] != profile or profile.get('external'):
        raise SafetyError(_CHANGED)
    relative = matched[1]
    config = config_for(main, profile)
    binary = rclone_runtime.binary()
    if not relative or not binary or _identity(config, profile) != authorization['identity']:
        raise SafetyError(_CHANGED)
    parent = str(PurePosixPath(relative).parent)
    command = [binary, '--config', str(config), 'lsjson', '--hash-type', 'dropbox',
               '--contimeout', '8s', '--timeout', '15s', '--retries', '1', '--low-level-retries', '1',
               '--', remote_for(profile, '' if parent == '.' else parent)]
    rows = query(command, engine.cancel, time.monotonic() + 25,
                 environment=_environment(), provider_kind='dropbox')
    matches = [row for row in rows if isinstance(row.get('Name'), str) and row['Name'].casefold() == path.name.casefold()]
    if len(matches) != 1 or matches[0].get('Path') != path.name:
        raise SafetyError(_CHANGED)
    item = matches[0]
    identifier = item.get('ID')
    hashes = item.get('Hashes') or {}
    value = next((value for kind, value in hashes.items() if kind.casefold() in ('dropbox', 'dropboxhash')), None)
    if (not identifier or item.get('IsDir') is not False or not isinstance(value, str)
            or not re.fullmatch(r'[a-f0-9]{64}', value) or _identity(config, profile) != authorization['identity']):
        raise SafetyError('Dropbox-Ziel nicht bestätigt / Dropbox destination could not be verified')
    return dict(hash=value, id=identifier)


def _verify_move_dropbox(main, authorization, path, engine, digest, *, expected_id=None):
    item = _read_move_dropbox(main, authorization, path, engine)
    if item['hash'] != digest or expected_id is not None and item['id'] != expected_id:
        raise SafetyError('Dropbox-Datei wurde geändert / Dropbox file changed')
    return item['id']


def _docx_contents(source, check_cancel):
    from zipfile import BadZipFile, ZipFile

    try:
        with ZipFile(source) as document:
            files = [entry for entry in document.infolist() if not entry.is_dir()]
            names = {entry.filename for entry in files}
            if (len(names) != len(files) or sum(entry.file_size for entry in files) > 128 * 1024**2
                    or not {'[Content_Types].xml', 'word/document.xml'} <= names):
                raise BadZipFile()
            contents = {}
            for entry in files:
                digest = sha256()
                with document.open(entry) as stream:
                    while block := stream.read(256 * 1024):
                        check_cancel()
                        digest.update(block)
                contents[entry.filename] = digest.digest()
            return contents
    except (BadZipFile, NotImplementedError, RuntimeError) as error:
        check_cancel()
        raise SafetyError('DOCX-Inhalt nicht verifizierbar / DOCX contents could not be verified') from error


def _fresh_drive_docx(main, selection, engine):
    from io import BytesIO
    from urllib.parse import urlencode
    from urllib.request import Request, urlopen

    identifier = selection.version[0]
    if not isinstance(identifier, str) or not re.fullmatch(r'[A-Za-z0-9_-]+', identifier):
        raise SafetyError(_CHANGED)
    section = read_verified_profile(main, selection, engine.cancel)
    token = json.loads(section.get('token', '{}')).get('access_token')
    if not token:
        raise SafetyError(_CHANGED)
    mime = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
    url = f'https://www.googleapis.com/drive/v3/files/{identifier}/export?' + urlencode({'mimeType': mime})
    request = Request(url, headers={'Authorization': 'Bearer ' + token})
    deadline = time.monotonic() + 30
    limit = 10 * 1024**2
    payload = BytesIO()
    try:
        with urlopen(request, timeout=8) as response:
            while block := response.read(256 * 1024):
                engine.check_cancel()
                if time.monotonic() > deadline or payload.tell() + len(block) > limit:
                    raise SafetyError('Google-Export nicht verifizierbar / Google export could not be verified')
                payload.write(block)
    except OSError as error:
        raise SafetyError('Google-Export nicht verifizierbar / Google export could not be verified') from error
    return _docx_contents(payload, engine.check_cancel)


def prepare_drive_export_move(main, engine, job):
    from .online_ui import mount_profile
    from .platform_support import native_path
    export = job['drive_export']
    authorization = export['native_move']
    if dropbox_move_profile(main, Path(job['directory'])) != authorization:
        raise SafetyError(_CHANGED)
    selection = selection_from_record(export['selection'])
    backup = drive_export_backup(selection.path, job['id'])
    prior = export.get('source_recovery')
    roots = job['roots'] or []
    if not roots or roots[0]['status'] in ('pending', 'copying', 'publishing'):
        mount_profile(main, selection.profile, engine.cancel)
        observed = _drive_move_state(main, selection, backup, engine.cancel, private_name=backup.name)
        current, retained = (value for _, value in observed)
        if (retained is not None or not current or current[:2] != selection.version[:2]
                or current[4] != selection.version[4]):
            raise SafetyError(_CHANGED)
        if prior is not None:
            prior_selection = selection_from_record(prior['drive_native']['selection'])
            expected = _drive_rename_record(replace(selection, version=prior_selection.version), backup,
                                            observed, None, protected_target=True)
            if prior != expected or prior_selection.version[:2] != current[:2] or prior_selection.version[4] != current[4]:
                raise SafetyError(_CHANGED)
        if current != selection.version:
            sealed, = map(Path, job['sources'])
            selection = replace(selection, version=current)
            if (_docx_contents(native_path(sealed), engine.check_cancel) != _fresh_drive_docx(main, selection, engine)
                    or _drive_move_state(main, selection, backup, engine.cancel, private_name=backup.name) != observed):
                raise SafetyError(_CHANGED)
        proof = _drive_rename_record(selection, backup, observed, None, protected_target=True)
        export['source_recovery'] = proof
        if not export.get('dropbox_hash'):
            export['dropbox_hash'] = _dropbox_content_hash(Path(job['sources'][0]), engine.check_cancel)
        if job['conflict'] == 'replace':
            target = Path(job['directory']) / selection.name
            old = _read_move_dropbox(main, authorization, target, engine)
            if export.get('dropbox_before', old) != old:
                raise SafetyError('Dropbox-Ziel wurde geändert / Dropbox destination changed')
            export['dropbox_before'] = old
        engine.transfers.save(job)
    elif not prior or not export.get('dropbox_hash'):
        raise SafetyError(_CHANGED)

    def verify_before_publish():
        verify_read_selection(main, selection, engine.cancel)
        previous = export.get('dropbox_before')
        if previous:
            _verify_move_dropbox(main, authorization, Path(job['directory']) / selection.name, engine,
                                 previous['hash'], expected_id=previous['id'])
    return verify_before_publish


def _confirm_drive_export_receipt(main, engine, job, target, copy_record):
    export = job['drive_export']
    authorization = export['native_move']
    digest = export['dropbox_hash']
    if copy_record is None or copy_record.get('snapshot') is None:
        raise SafetyError('Dropbox-Kopie nicht verifizierbar / Dropbox copy could not be verified')
    existing = copy_record.get('drive_export_target')
    identifier = _verify_move_dropbox(main, authorization, target, engine, digest,
                                      expected_id=existing['id'] if existing else None)
    previous = export.get('dropbox_before')
    if previous:
        if not copy_record.get('backup'):
            raise SafetyError('Ursprüngliche Dropbox-Datei fehlt / Original Dropbox file is missing')
        _verify_move_dropbox(main, authorization, Path(copy_record['backup']), engine,
                             previous['hash'], expected_id=previous['id'])
    with engine.history_lock:
        copy_record['drive_export_target'] = dict(authorization=authorization, hash=digest, id=identifier,
                                                  previous=previous)
        engine.save()
    return identifier


def finish_drive_export_move(main, engine, job, target, operation, copy_record):
    export = job['drive_export']
    source = export['source_recovery']
    identifier = _confirm_drive_export_receipt(main, engine, job, target, copy_record)
    _apply_drive_rename_record(engine, main, source)
    _verify_move_dropbox(main, export['native_move'], target, engine, export['dropbox_hash'], expected_id=identifier)
    with engine.history_lock:
        if source not in operation['records']:
            operation['records'].append(source)
        operation['label'] = 'move'
        engine.save()


def discard_drive_export_move(engine, job):
    from .online_ui import mount_profile
    from .resumable_copy import check_destination_identity, destination_mount_matches

    export = job.get('drive_export') or {}
    source = export.get('source_recovery')
    root = next((root for root in job['roots'] or [] if root['status'] in ('published', 'done')), None)
    if not source or root is None:
        return
    recovery_engine = engine.fork()
    main = _drive_history_main(engine)
    authorization = export['native_move']
    if dropbox_move_profile(main, Path(job['directory'])) != authorization:
        raise SafetyError(_CHANGED)
    mount_profile(main, authorization['profile'], recovery_engine.cancel)
    if not destination_mount_matches(job):
        raise SafetyError('Dropbox-Ziel nicht verbunden / Reconnect the Dropbox destination')
    check_destination_identity(job)
    target = Path(root['target'])
    operation = next((row for row in engine.history if row['id'] == job.get('operation')), None)
    if operation is None:
        raise SafetyError('Dropbox-Kopierbeleg fehlt / Dropbox copy receipt is missing')
    copy_record = next((record for record in operation['records'] if record['destination'] == str(target)), None)
    _confirm_drive_export_receipt(main, recovery_engine, job, target, copy_record)
    proof = source['drive_native']
    selection = selection_from_record(proof['selection'])
    backup = Path(source['destination'])
    state = _drive_move_state(main, selection, backup, recovery_engine.cancel, private_name=backup.name)
    if [parent for parent, _ in state] != proof['parents']:
        raise SafetyError(_CHANGED)
    current, retained = (value for _, value in state)
    if not (current and current[:2] == selection.version[:2] and retained is None):
        _apply_drive_rename_record(recovery_engine, main, source, undo=True)
    with engine.history_lock:
        operation['records'][:] = [record for record in operation['records'] if not record.get('drive_native')]
        operation['label'] = 'copy'
        engine.save()


def preflight_drive_export_undo(engine, operation):
    from .online_ui import mount_profile

    for record in operation['records']:
        proof = record.get('drive_export_target')
        if not proof or record.get('reverted'):
            continue
        main = _drive_history_main(engine)
        binding = proof['authorization']
        path = Path(record['destination'])
        if dropbox_move_profile(main, path.parent) != binding:
            raise SafetyError(_CHANGED)
        mount_profile(main, binding['profile'], engine.cancel)
        _verify_move_dropbox(main, binding, path, engine, proof['hash'], expected_id=proof['id'])
        if previous := proof.get('previous'):
            _verify_move_dropbox(main, binding, Path(record['backup']), engine,
                                 previous['hash'], expected_id=previous['id'])


def drive_copy_inventory(main, path, cancel, *, selected_version=None, preserve_native=False):
    """Read the identities and binary checksums of a managed Drive copy source."""
    from .cloud_listing import query
    from .provider_mounts import mount_namespace_path

    path = mount_namespace_path(path)
    matched = profile_at_path(main, path, {'drive'})
    if not matched or matched[0].get('external'):
        return None
    profile, relative = matched
    config = config_for(main, profile)
    identity = _identity(config, profile)
    binary = rclone_runtime.binary()
    if not binary or not relative:
        raise SafetyError(_CHANGED)
    deadline = time.monotonic() + 45

    def rows(folder, *, recursive=False):
        flags = ['--recursive'] if recursive else []
        return query([binary, '--config', str(config), 'lsjson', '--metadata',
                      '--hash-type', 'MD5', '--contimeout', '8s', '--timeout', '20s',
                      '--retries', '1', '--low-level-retries', '1', *flags, '--', remote_for(profile, folder)],
                     cancel, deadline, environment=_environment(), provider_kind='drive')

    parent = PurePosixPath(relative).parent.as_posix()
    matches = [row for row in rows('' if parent == '.' else parent)
               if isinstance(row.get('Name'), str) and row['Name'].casefold() == path.name.casefold()]
    if len(matches) != 1 or matches[0].get('Path') != path.name:
        raise SafetyError(_CHANGED)
    root = matches[0]
    root_version = version(root, kind='drive')
    if selected_version is not None:
        expected_version = tuple(selected_version)
        if preserve_native:
            root_version = _rename_binding(root_version)
            expected_version = _rename_binding(expected_version)
        if root_version != expected_version:
            raise SafetyError(_CHANGED)
    inventory = {}
    names = set()
    items = [('.', root)]
    if root.get('IsDir') is True:
        items.extend((row.get('Path'), row) for row in rows(relative, recursive=True))
    for name, row in items:
        if (not isinstance(name, str) or '\\' in name or '\x00' in name
                or (name != '.' and any(part in ('', '.', '..') for part in name.split('/')))
                or name.casefold() in names):
            raise SafetyError(_CHANGED)
        names.add(name.casefold())
        observed = version(row, kind='drive')
        if name == '.' and preserve_native:
            observed = _rename_binding(observed)
        identifier, directory, size, _, content_type = observed
        if not identifier or type(directory) is not bool:
            raise SafetyError(_CHANGED)
        checksum = None
        if not directory:
            native = isinstance(content_type, str) and content_type.startswith('application/vnd.google-apps.')
            if native and preserve_native:
                # For a provider-side rename the native identity is the input,
                # so no DOCX export or invented byte checksum is needed.
                inventory[name] = (observed, None)
                continue
            if native or type(size) is int and size < 0:
                raise SafetyError('Google-Dokument muss ausdrücklich exportiert werden. «Öffnen mit …» verwenden / '
                                  'A native Google document requires an explicit export. Use Open with: '
                                  + str(path if name == '.' else path / name))
            hashes = row.get('Hashes')
            checksum = hashes.get('md5', hashes.get('MD5')) if isinstance(hashes, dict) else None
            if (type(size) is not int or not isinstance(checksum, str)
                    or not re.fullmatch(r'[0-9a-fA-F]{32}', checksum)):
                raise SafetyError('Google-Drive-Datei nicht als Binärdatei bestätigt / '
                                  'Could not verify a binary Google Drive file: '
                                  + str(path if name == '.' else path / name))
        inventory[name] = (observed, checksum.lower() if checksum else None)
    if (profile_at_path(main, path, {'drive'}) != matched or _identity(config, profile) != identity):
        raise SafetyError(_CHANGED)
    fingerprint = sha256(json.dumps([identity, inventory], sort_keys=True, ensure_ascii=True).encode()).hexdigest()
    return fingerprint, inventory


def verify_drive_copy_payload(payload, inventory, check_cancel):
    """Verify staged bytes against Drive, independent of the mounted source."""
    from hashlib import md5
    from .operations import is_link
    from .platform_support import native_path

    def walk(path, name):
        check_cancel()
        if is_link(path) or name not in inventory:
            raise SafetyError(_CHANGED)
        observed, checksum = inventory[name]
        if observed[1]:
            if not path.is_dir():
                raise SafetyError(_CHANGED)
            for child in path.iterdir():
                relative = child.name if name == '.' else name + '/' + child.name
                walk(child, relative)
        else:
            if not path.is_file() or path.stat().st_size != observed[2]:
                raise SafetyError(_CHANGED)
            digest = md5(usedforsecurity=False)
            with path.open('rb') as stream:
                for block in iter(lambda: stream.read(1024**2), b''):
                    check_cancel()
                    digest.update(block)
            if digest.hexdigest() != checksum:
                raise SafetyError(_CHANGED)
        seen.add(name)

    seen = set()
    walk(native_path(payload), '.')
    if seen != set(inventory):
        raise SafetyError(_CHANGED)


def _drive_trash_confirmed(main, binary, config, selection, cancel):
    if selection.profile['kind'] != 'drive' or cancel.is_set():
        return False
    try:
        if _identity(config, selection.profile) != selection.identity:
            return False
        rows = _parent_rows(binary, config, selection, cancel, time.monotonic() + 12, trashed=True)
        matches = [row for row in rows if row.get('Path') == selection.name and row.get('Name') == selection.name
                   and version(row, kind='drive')[:2] == selection.version[:2]]
        return (not cancel.is_set() and len(matches) == 1
                and profile_at_path(main, selection.path, KINDS) == (selection.profile, selection.relative)
                and _identity(config, selection.profile) == selection.identity)
    except (SafetyError, RuntimeError, OSError):
        return False


def _send_to_trash(main, binary, config, selection, directory, cancel):
    command = _arguments(binary, config, selection.profile, selection.relative, directory)
    try:
        result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.PIPE, env=_environment(), timeout=38)
    except (subprocess.TimeoutExpired, OSError):
        if not _drive_trash_confirmed(main, binary, config, selection, cancel):
            raise SafetyError(_UNCERTAIN) from None
        return
    if result.returncode and not _drive_trash_confirmed(main, binary, config, selection, cancel):
        if any(code in result.stderr.lower() for code in (b'permission denied', b'403 forbidden')):
            if selection.profile['kind'] == 'drive':
                # Establish that the same object is still active before discarding
                # the pending mutation. A permissions error alone is insufficient.
                try:
                    _read_selected_item(main, selection, cancel, deadline=time.monotonic() + 12)
                except (SafetyError, RuntimeError, OSError):
                    raise SafetyError(_UNCERTAIN) from None
            raise _ProviderTrashDenied('Anbieter verweigert den Papierkorb. Berechtigungen prüfen. / '
                                       'Provider denied the trash operation. Check permissions.')
        raise SafetyError(_UNCERTAIN)


def reconcile_saved_drive_trash(main, engine, pending):
    """Recover only receipts for mutations the provider has already applied."""
    binary = rclone_runtime.binary()
    if not binary:
        return 0
    confirmed = 0
    for intent in pending:
        engine.check_cancel()
        selection = selection_from_record(intent['selection'])
        if profile_at_path(main, selection.path, {'drive'}) != (selection.profile, selection.relative):
            continue
        config = config_for(main, selection.profile)
        if _drive_trash_confirmed(main, binary, config, selection, engine.cancel):
            with engine.history_lock:
                operation = next((row for row in engine.history if row['id'] == intent['id']), None)
                if operation is None:
                    operation = dict(id=intent['id'], time=intent['time'], label='provider_trash', records=[])
                confirmed += engine.record_provider_trash(operation, selection.path, PROVIDERS['drive'], intent=intent)
    return confirmed


def _onedrive_recycle_target(config, selection, entry, cancel):
    from .onedrive_recycle import prepare_recycle

    profile = selection.profile
    base = PurePosixPath(profile.get('remote_directory', '').strip('/'))
    relative = (base / selection.relative).as_posix()
    return prepare_recycle(config, profile['id'], relative, entry, cancel)


def requires_trash_version(kind, directory):
    return kind == 'onedrive' or (kind == 'dropbox' and not directory)


def _dropbox_file_trash(config, selection, cancel, *, revision=None):
    """Read or recycle an app-managed Dropbox file by its verified path and revision."""
    from http.client import HTTPException
    from urllib.error import HTTPError, URLError
    from urllib.request import Request, build_opener

    from .cloud_actions import _NoRedirect
    from .operations import Cancelled

    profile = selection.profile
    section = _read_section(config, profile)
    if _identity(config, profile, snapshot=section) != selection.identity:
        raise SafetyError(_CHANGED)
    try:
        token = json.loads(section['token'])['access_token']
    except (KeyError, TypeError, ValueError):
        raise SafetyError(_UNSAFE) from None
    namespace = section.get('root_namespace', '')
    if (not isinstance(token, str) or not re.fullmatch(r'[!-~]{1,16384}', token)
            or (namespace and not re.fullmatch(r'[0-9]{1,32}', namespace))
            or any(section.get(name) for name in ('impersonate', 'endpoint'))):
        raise SafetyError(_UNSAFE)

    base = profile.get('remote_directory', '').strip('/')
    path = '/' + (PurePosixPath(base) / selection.relative).as_posix()
    body = {'path': path}
    route = 'get_metadata'
    if revision is not None:
        if not re.fullmatch(r'[0-9a-f]{9,256}', revision):
            raise SafetyError(_CHANGED)
        body['parent_rev'] = revision
        route = 'delete_v2'
    headers = {'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json',
               'Cache-Control': 'no-cache'}
    if namespace:
        headers['Dropbox-API-Path-Root'] = json.dumps({'.tag': 'namespace_id', 'namespace_id': namespace})
    request = Request('https://api.dropboxapi.com/2/files/' + route,
                      data=json.dumps(body).encode('utf-8'), headers=headers)
    if cancel.is_set():
        raise Cancelled()
    try:
        with build_opener(_NoRedirect).open(request, timeout=10) as response:
            data = response.read(65537)
        result = json.loads(data) if len(data) <= 65536 else None
    except HTTPError as error:
        with error:
            status = error.code
        if status in (404, 409):
            raise SafetyError(_CHANGED) from None
        if status == 403:
            raise _ProviderTrashDenied('Dropbox verweigert den Papierkorb. Berechtigungen prüfen. / '
                                       'Dropbox denied the trash operation. Check permissions.') from None
        if status == 401:
            raise SafetyError('Dropbox-Anmeldung prüfen. / Check Dropbox sign-in.') from None
        raise SafetyError(_UNCERTAIN if revision is not None else _UNSAFE) from None
    except (URLError, OSError, HTTPException, ValueError):
        raise SafetyError(_UNCERTAIN if revision is not None else _UNSAFE) from None
    if revision is not None and isinstance(result, dict):
        result = result.get('metadata')
    current_revision = result.get('rev') if isinstance(result, dict) else None
    if (not isinstance(current_revision, str) or not re.fullmatch(r'[0-9a-f]{9,256}', current_revision)
            or result.get('id') != selection.version[0] or result.get('.tag') != 'file'
            or result.get('size') != selection.version[2]):
        raise SafetyError(_UNCERTAIN if revision is not None else _CHANGED)
    if revision is not None and current_revision != revision:
        raise SafetyError(_UNCERTAIN)
    return current_revision


def prepare_trash_confirmation(main, selections, cancel):
    prepared = []
    for selection, entry in selections:
        profile = selection.profile
        if profile['kind'] == 'onedrive':
            verify_read_selection(main, selection, cancel)
            config = config_for(main, profile)
            target = _onedrive_recycle_target(config, selection, entry, cancel)
            if _identity(config, profile) != selection.identity:
                raise SafetyError(_CHANGED)
            selection = replace(selection, recycle_version=target.etag)
        elif requires_trash_version(profile['kind'], entry.directory):
            verify_read_selection(main, selection, cancel)
            config = config_for(main, profile)
            revision = _dropbox_file_trash(config, selection, cancel)
            selection = replace(selection, recycle_version=revision)
        prepared.append((selection, entry))
    return prepared


def move_to_trash(main, engine, selections):
    operation = engine.begin('provider_trash')
    try:
        for selection, entry in selections:
            engine.check_cancel()
            profile, relative = selection.profile, selection.relative
            if profile_at_path(main, selection.path, KINDS) != (profile, relative):
                raise SafetyError(_CHANGED)
            config = config_for(main, profile)
            if _identity(config, profile) != selection.identity:
                raise SafetyError(_CHANGED)
            binary = rclone_runtime.binary()
            if not binary:
                raise SafetyError(_UNSAFE)
            _current_item(binary, config, selection, engine.cancel)
            if _identity(config, profile) != selection.identity:
                raise SafetyError(_CHANGED)
            engine.check_cancel()
            intent = engine.remember_provider_trash(operation, selection) if profile['kind'] == 'drive' else None
            try:
                if profile['kind'] == 'onedrive':
                    from .onedrive_recycle import recycle
                    target = _onedrive_recycle_target(config, selection, entry, engine.cancel)
                    if ((_identity(config, profile) != selection.identity)
                            or (selection.recycle_version is not None and selection.recycle_version != target.etag)):
                        raise SafetyError(_CHANGED)
                    recycle(config, profile['id'], target, engine.cancel)
                elif requires_trash_version(profile['kind'], entry.directory):
                    if selection.recycle_version is None:
                        raise SafetyError(_CHANGED)
                    _dropbox_file_trash(config, selection, engine.cancel, revision=selection.recycle_version)
                else:
                    _send_to_trash(main, binary, config, selection, entry.directory, engine.cancel)
            except _ProviderTrashDenied:
                if intent is not None:
                    engine.discard_provider_trash_intent(intent)
                raise
            except (subprocess.TimeoutExpired, OSError):
                raise SafetyError(_UNCERTAIN) from None
            engine.record_provider_trash(operation, selection.path, PROVIDERS[profile['kind']], intent=intent)
    finally:
        engine.finish(operation)
    return operation
