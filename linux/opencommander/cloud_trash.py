"""Move direct cloud entries to their provider's trash without opening the mount."""
import configparser
from dataclasses import asdict, dataclass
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


@dataclass(frozen=True)
class Selection:
    path: Path
    name: str
    profile: dict
    relative: str
    version: tuple
    identity: str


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
        if pcloud_webdav_path(main, path) or any(path.is_relative_to(canonical_path(root))
                                                 for root in named_pcloud_mounts(main)):
            return 'pcloud'
        alias = profile_at_path(main, path, {'pcloud'})
        if alias:
            return 'pcloud'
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


def _identity(config, profile):
    return _section_identity(_read_section(config, profile))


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


def _parent_rows(binary, config, selection, cancel, deadline=None):
    from .cloud_listing import query
    parent = str(PurePosixPath(selection.relative).parent)
    command = [binary, '--config', str(config), 'lsjson', remote_for(selection.profile, '' if parent == '.' else parent),
               '--no-mimetype', '--contimeout', '8s', '--timeout', '15s', '--retries', '1', '--low-level-retries', '1']
    kind = selection.profile['kind']
    if kind == 'iclouddrive' or (os.name == 'nt' and kind == 'drive'):
        command.append('--metadata')
    return query(command, cancel, time.monotonic() + 26 if deadline is None else deadline, environment=_environment())


def _current_item(binary, config, selection, cancel, *, exact_version=True, deadline=None):
    expected = unicodedata.normalize('NFC', selection.name).casefold()
    # Keep the same name and object ID even when the caller only needs current metadata.
    rows = _parent_rows(binary, config, selection, cancel, deadline)
    matches = [row for row in rows if isinstance(row.get('Name'), str)
               and unicodedata.normalize('NFC', row['Name']).casefold() == expected]
    if len(matches) != 1 or matches[0].get('Path') != selection.name:
        raise SafetyError(_CHANGED)
    observed = version(matches[0], kind=selection.profile['kind'])
    if observed[:2] != selection.version[:2] or (exact_version and observed != selection.version):
        raise SafetyError(_CHANGED)
    return matches[0]


def _read_selected_item(main, selection, cancel, *, exact_version=True, deadline=None):
    profile = selection.profile
    if profile_at_path(main, selection.path, KINDS) != (profile, selection.relative):
        raise SafetyError(_CHANGED)
    config = config_for(main, profile)
    if _identity(config, profile) != selection.identity:
        raise SafetyError(_CHANGED)
    binary = rclone_runtime.binary()
    if not binary:
        raise SafetyError('Cloud-Backend nicht verfügbar / Cloud backend unavailable')
    row = _current_item(binary, config, selection, cancel, exact_version=exact_version, deadline=deadline)
    if (profile_at_path(main, selection.path, KINDS) != (profile, selection.relative)
            or _identity(config, profile) != selection.identity):
        raise SafetyError(_CHANGED)
    return row


def verify_read_selection(main, selection, cancel):
    """Check the exact version of a displayed item before or after reading its contents."""
    _read_selected_item(main, selection, cancel)


def read_verified_profile(main, selection, cancel):
    """Read credentials from the same profile verified against the displayed item."""
    _read_selected_item(main, selection, cancel, exact_version=False)
    section = _read_section(config_for(main, selection.profile), selection.profile)
    if _section_identity(section) != selection.identity:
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


def read_selected_directory_size(main, selection, cancel):
    """Check the selected directory before and after the recursive count."""
    from .cloud_listing import CloudListings, cloud_directory_size
    profile = selection.profile
    config = config_for(main, profile)
    binary = rclone_runtime.binary()
    if not binary:
        raise SafetyError('Cloud-Backend nicht verfügbar / Cloud backend unavailable')
    deadline = time.monotonic() + 15
    if not hasattr(main, 'cloud_listings'):
        main.__dict__.setdefault('cloud_listings', CloudListings())
    with main.cloud_listings.configuration_access(config, cancel, deadline):
        _read_selected_item(main, selection, cancel, exact_version=False, deadline=deadline)
        result = cloud_directory_size(binary, config, remote_for(profile, selection.relative),
                                      cancel, provider_kind=profile['kind'], deadline=deadline)
        _read_selected_item(main, selection, cancel, exact_version=False, deadline=deadline)
        return result


def native_google_document(entry):
    return (not entry.directory and not entry.link and not entry.member
            and len(entry.provider_version or ()) == 5
            and entry.provider_version[4] == 'application/vnd.google-apps.document'
            and entry.path.suffix.casefold() == '.docx')


def drive_export_record(engine, selection):
    from .operations import make_private_directory
    from .platform_support import native_path

    stage = make_private_directory(engine.state_dir, '.OpenCommanderDriveExport-')
    info = native_path(stage).lstat()
    saved = asdict(selection)
    saved['path'] = str(selection.path)
    saved['version'] = list(selection.version)
    return stage, dict(stage=str(stage), identity=[info.st_dev, info.st_ino], selection=saved)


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
        selection = Selection(**{**saved, 'path': Path(saved['path']), 'version': tuple(saved['version'])})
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


def drive_copy_inventory(main, path, cancel, *, selected_version=None):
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
    if selected_version is not None and version(root, kind='drive') != tuple(selected_version):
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
        identifier, directory, size, _, content_type = observed
        if not identifier or type(directory) is not bool:
            raise SafetyError(_CHANGED)
        checksum = None
        if not directory:
            if (isinstance(content_type, str) and content_type.startswith('application/vnd.google-apps.')
                    or type(size) is int and size < 0):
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
            try:
                if profile['kind'] == 'onedrive':
                    from .onedrive_recycle import prepare_recycle, recycle
                    base = PurePosixPath(profile.get('remote_directory', '').strip('/'))
                    drive_relative = (base / relative).as_posix()
                    target = prepare_recycle(config, profile['id'], drive_relative, entry, engine.cancel)
                    if _identity(config, profile) != selection.identity:
                        raise SafetyError(_CHANGED)
                    recycle(config, profile['id'], target, engine.cancel)
                else:
                    command = _arguments(binary, config, profile, relative, entry.directory)
                    result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                            stderr=subprocess.PIPE, env=_environment(), timeout=38)
                    if result.returncode:
                        if any(code in result.stderr.lower() for code in (b'permission denied', b'403 forbidden')):
                            raise SafetyError('Anbieter verweigert den Papierkorb. Berechtigungen prüfen. / '
                                              'Provider denied the trash operation. Check permissions.')
                        raise SafetyError(_UNCERTAIN)
            except (subprocess.TimeoutExpired, OSError):
                raise SafetyError(_UNCERTAIN) from None
            engine.record_provider_trash(operation, selection.path, PROVIDERS[profile['kind']])
    finally:
        engine.finish(operation)
    return operation
