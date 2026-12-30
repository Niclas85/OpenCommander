"""Move a verified selection to the provider's trash using metadata only."""

import configparser
import hashlib
import json
import re
import subprocess
import sys
import time
import unicodedata
from pathlib import Path
from urllib.parse import unquote, urlsplit

from . import cloud_listing, provider_process, rclone_runtime
from .desktop import host_environment
from .external_cloud import config_for, remote_for, root_for
from .operations import Cancelled, SafetyError
from .platform_support import validate_component


WEBSITES = {'drive': 'https://drive.google.com/drive/trash',
            'onedrive': 'https://onedrive.live.com/?qt=recyclebin',
            'dropbox': 'https://www.dropbox.com/deleted_files',
            'iclouddrive': 'https://www.icloud.com/iclouddrive/',
            'pcloud': 'https://my.pcloud.com/#page=trash'}
PROVIDER_NAMES = {'drive': 'Google Drive', 'onedrive': 'OneDrive', 'dropbox': 'Dropbox',
                  'iclouddrive': 'iCloud Drive', 'pcloud': 'pCloud'}
CHANGED = 'Cloud-Auswahl wurde geändert. Ansicht neu laden. / Cloud selection changed; refresh the view.'
if sys.platform == 'linux':
    WEBSITES.update(onedrive='https://onedrive.live.com/recycle',
                    iclouddrive='https://www.icloud.com/iclouddrive/#/recently_deleted')
TREE_LIMIT = 100_000


def place_name(profile):
    # Keep the display name at deletion time even if a profile is later renamed.
    return ' '.join((profile.get('name') or '').split())


def restoration_hint(label, kind, place=''):
    lines = [label('provider_trash_restore_hint').format(provider=PROVIDER_NAMES[kind])]
    if place:
        lines.append(label('trash_browser_account').format(place=place))
    if kind == 'iclouddrive':
        lines.append(label('icloud_restore_items'))
    return '\n'.join(lines)


def location(main, path):
    path = Path(path)
    for profile in (*main.online_profiles, *getattr(main, 'external_cloud_profiles', ())):
        if profile['kind'] in WEBSITES and path.is_relative_to(root_for(main, profile)):
            return profile
    return None


def is_pcloud_webdav(uri):
    return (uri.scheme in ('http', 'https', 'dav', 'davs') and uri.hostname and
            uri.hostname.removesuffix('.') in ('webdav.pcloud.com', 'ewebdav.pcloud.com'))


def gvfs_provider_kind(path):
    """Recognize provider aliases even before the desktop volume monitor replies.

    This identifies a route to offer, never an account for a destructive call.
    Read the GVFS mount name only, without fetching remote metadata.
    """
    if sys.platform != 'linux':
        return None
    from .filesystem import _linux_remote_location
    directory, mount = _linux_remote_location(path.parent)
    if not mount or mount.filesystem != 'fuse.gvfsd-fuse':
        return None
    parts = directory.relative_to(mount.root).parts or (path.name,)
    scheme, _, options = parts[0].partition(':')
    if scheme in ('dav', 'davs'):
        for pair in options.split(','):
            key, _, value = pair.partition('=')
            if key in ('host', 'server') and unquote(value).casefold().rstrip('.') in (
                    'ewebdav.pcloud.com', 'webdav.pcloud.com'):
                return 'pcloud'
    return {'google-drive': 'drive', 'onedrive': 'onedrive'}.get(scheme)


def alias_roots(main, kind=None, *, include_unknown=True):
    from .places_ui import local_provider_kind
    places = getattr(main, 'local_cloud_places', ())
    for path in places:
        provider = local_provider_kind(path, places)
        if kind is None or provider == kind or (include_unknown and provider is None):
            yield Path(path)
    if kind in (None, 'pcloud'):
        for profile in getattr(main, 'online_profiles', ()):
            if profile['kind'] != 'webdav' or not isinstance(profile.get('webdav_url'), str):
                continue
            try:
                uri = urlsplit(profile['webdav_url'])
            except ValueError:
                continue
            if is_pcloud_webdav(uri):
                yield root_for(main, profile)
    for mount in getattr(main, 'integration_locations', ()):
        if not mount.get('path'):
            continue
        try:
            uri = urlsplit(mount['id'])
            provider = {'google-drive': 'drive', 'onedrive': 'onedrive'}.get(uri.scheme)
            if is_pcloud_webdav(uri):
                provider = 'pcloud'
        except (KeyError, ValueError):
            continue
        if provider and kind in (None, provider):
            yield Path(mount['path'])


def needs_provider_trash(main, entry):
    if entry.cloud_stamp or location(main, entry.path) or gvfs_provider_kind(entry.path):
        return True
    roots = [*alias_roots(main)]
    roots.extend(root_for(main, row) for row in (*main.online_profiles, *getattr(main, 'external_cloud_profiles', ()))
                 if row['kind'] in WEBSITES)
    if not roots:
        return False
    from .transfers_ui import reservation_path
    path = entry.path
    resolved = reservation_path(path.parent) / path.name
    return any(path.is_relative_to(root) or resolved.is_relative_to(root) for root in roots)


def preview_trash_key(main, entry):
    online = (entry.cloud_stamp or location(main, entry.path) or gvfs_provider_kind(entry.path) or
              any(entry.path.is_relative_to(root) for root in alias_roots(main)))
    return 'provider_trash' if online else 'trash'


def relative_path(value):
    if (not value or len(value.encode('utf-8')) > 4096 or '\\' in value or
            any(ord(char) < 32 or ord(char) == 127 for char in value) or
            any(part in ('', '.', '..') for part in value.split('/'))):
        raise SafetyError(CHANGED)
    return value


def configuration_section(config, remote, kind):
    name, separator, root = remote.partition(':')
    if not separator or not re.fullmatch(r'[A-Za-z0-9_-]+', name) or kind not in WEBSITES:
        raise SafetyError(CHANGED)
    if root:
        relative_path(root)
    parser = configparser.ConfigParser(interpolation=None)
    try:
        with config.open(encoding='utf-8') as stream:
            parser.read_file(stream)
        if not parser.has_section(name) or parser[name].get('type') != kind:
            raise ValueError
        return dict(parser[name])
    except (OSError, ValueError, configparser.Error):
        raise SafetyError(CHANGED) from None


def configuration_digest(config, remote, kind, *, stable_access_token=False):
    return section_digest(remote, configuration_section(config, remote, kind), stable_access_token=stable_access_token)


def section_digest(remote, section, *, stable_access_token=False):
    if stable_access_token and 'token' in section:
        try:
            token = json.loads(section['token'])
        except ValueError:
            token = None
        if isinstance(token, dict) and isinstance(token.get('refresh_token'), str) and token['refresh_token']:
            # Access-token renewal does not change the account. Different
            # refresh credentials still invalidate a queued external target.
            for key in ('access_token', 'expiry', 'expires_in', 'token_type'):
                token.pop(key, None)
            section = dict(section, token=json.dumps(token, sort_keys=True))
    return hashlib.sha256(json.dumps([remote, sorted(section.items())], ensure_ascii=True).encode()).hexdigest()


def selection_stamp(digest, row):
    name = row.get('Name')
    identifier = row.get('ID')
    if (not isinstance(name, str) or row.get('Path') != name or not isinstance(identifier, str) or
            not identifier or len(identifier.encode('utf-8')) > 1024 or
            any(ord(char) < 32 or ord(char) == 127 for char in identifier) or
            type(row.get('IsDir')) is not bool or type(row.get('Size')) is not int):
        return None
    metadata = row.get('Metadata')
    version = metadata.get('icloud-etag', '') if isinstance(metadata, dict) else ''
    return (digest, identifier, row['IsDir'], row['Size'], row.get('ModTime') or '', row.get('Hashes') or {}, version)


def same_object_stamp(kind, previous, current):
    # OneDrive can update a directory's aggregate size after listing the
    # complete tree. Every other directory field and every file field matter.
    return previous == current or (
        kind == 'onedrive' and previous[2] and current[2] and
        previous[:3] == current[:3] and previous[4:] == current[4:])


def same_tree_stamps(kind, previous, current):
    return previous.keys() == current.keys() and all(
        same_object_stamp(kind, stamp, current[path]) for path, stamp in previous.items())


def selection_tree(root, rows, check, *, validate_stamp):
    """Build a single-valued, complete tree from a recursive provider listing."""
    stamps = {'.': list(root)}
    names = set()
    ids = {root[1]}
    for row in rows:
        check()
        path = row.get('Path')
        if not isinstance(path, str):
            raise SafetyError(CHANGED)
        parts = relative_path(path).split('/')
        name = parts[-1]
        key = unicodedata.normalize('NFC', path).casefold()
        if key in names or row.get('Name') != name or len(parts) >= 100:
            raise SafetyError(CHANGED)
        validate_component(name)
        stamp = selection_stamp(root[0], dict(row, Path=name))
        if stamp is None or stamp[1] in ids:
            raise SafetyError(CHANGED)
        validate_stamp(stamp)
        ids.add(stamp[1])
        names.add(key)
        stamps[path] = list(stamp)
    children = {path: [] for path, stamp in stamps.items() if stamp[2]}
    for path in sorted(stamps.keys() - {'.'}):
        parent, _, name = path.rpartition('/')
        if (parent or '.') not in children:
            raise SafetyError(CHANGED)
        children[parent or '.'].append(name)
    return dict(stamps=stamps, children=children)


def matching_selection(digest, entry, matches):
    return (len(matches) == 1 and matches[0]['Name'] == entry.name and
            selection_stamp(digest, matches[0]) == entry.cloud_stamp)


def listing_flags(kind):
    if kind == 'iclouddrive':
        return ['--metadata']
    # These backends expose hashes in listing metadata. In pCloud they require
    # a separate request per object, so use its ID, size and modification time.
    return ['--hash'] if kind in ('drive', 'onedrive', 'dropbox') else []


def environment():
    # Prevent inherited overrides from replacing the selected backend, account
    # or deletion policy. The only remote definition is the selected config.
    return {key: value for key, value in host_environment().items() if not key.upper().startswith('RCLONE_')}


def remote_scope(main, profile):
    root = '' if profile.get('external') else profile.get('remote_directory', '').strip('/')
    return dict(config=str(config_for(main, profile)), kind=profile['kind'],
                remote=remote_for(profile, relative_path(root) if root else ''))


def scoped_remote(scope, relative):
    base = scope['remote']
    return base + ('' if base.endswith(':') or not relative else '/') + relative


def provider_command(scope):
    binary = rclone_runtime.binary()
    if not binary:
        raise SafetyError('Cloud-Backend fehlt. / Cloud backend unavailable.')
    return [binary, '--config', scope['config'], '--ask-password=false',
            '--contimeout', '5s', '--timeout', '15s', '--retries', '1', '--low-level-retries', '1']


def fresh_rows(scope, parent, cancel, *, deadline=None, recursive=False, properties=False):
    flags = ['--recursive', '--max-depth', '101'] if recursive else []
    if properties:
        flags += ['--metadata', '--default-time', '0001-01-01T00:00:00Z']
    else:
        flags += ['--no-mimetype', *listing_flags(scope['kind'])]
    command = provider_command(scope) + ['lsjson', *flags, '--', scoped_remote(scope, parent)]
    try:
        limit = time.monotonic() + (90 if recursive else 25)
        return cloud_listing.query(command, cancel, min(limit, deadline) if deadline is not None else limit,
                                   environment=environment())
    except RuntimeError:
        if cancel.is_set():
            raise Cancelled('Cancelled') from None
        raise


def fresh_stamp(scope, parent, name, cancel, *, allow_missing=False, deadline=None, canonical_folder=False):
    rows = fresh_rows(scope, parent, cancel, deadline=deadline)
    key = unicodedata.normalize('NFC', name).casefold()
    matches = [row for row in rows if isinstance(row.get('Name'), str) and
               unicodedata.normalize('NFC', row['Name']).casefold() == key]
    if allow_missing and not matches:
        return None
    if len(matches) != 1:
        raise SafetyError(CHANGED)
    row = matches[0]
    if row['Name'] != name and not (
            canonical_folder and row.get('IsDir') is True and
            unicodedata.normalize('NFC', row['Name']) == unicodedata.normalize('NFC', name)):
        raise SafetyError(CHANGED)
    stamp = selection_stamp('', row)
    if stamp is None:
        raise SafetyError(CHANGED)
    return list(stamp[1:])


def directory_stamp(scope, cancel, *, download=False):
    if folder := scope['folder']:
        parent, _, name = folder.rpartition('/')
        return fresh_stamp(scope, parent, name, cancel)
    # pCloud's lsjson --stat can omit a folder ID. Look up the saved start
    # folder by exact name in its parent, inside the same configured remote.
    remote, _, start = scope['remote'].partition(':')
    parent, _, name = relative_path(start).rpartition('/')
    # Only an iCloud download may resolve a saved start folder with a
    # different Unicode composition. Keep file and mutation checks exact.
    return fresh_stamp(dict(scope, remote=remote + ':'), parent, name, cancel,
                       canonical_folder=download and scope['kind'] == 'iclouddrive')


def directory_scope(main, profile, directory, cancel):
    relative = directory.relative_to(root_for(main, profile)).as_posix()
    folder = relative_path(relative) if relative != '.' else ''
    scope = dict(remote_scope(main, profile), folder=folder)
    if folder or (scope['kind'] == 'pcloud' and not profile.get('external')
                  and scope['remote'].partition(':')[2]):
        stamp = directory_stamp(scope, cancel)
        if stamp[1] is not True:
            raise SafetyError(CHANGED)
        scope['folder_id'] = stamp[0]
    return scope


class CloudConnectionChanged(SafetyError):
    """The saved provider configuration belongs to a different connection."""


def verify_scope_config(scope):
    if digest := scope.get('external_config'):
        if configuration_digest(Path(scope['config']), scope['remote'], scope['kind'], stable_access_token=True) != digest:
            raise CloudConnectionChanged(CHANGED)


def same_directory_identity(kind, expected, actual):
    if expected == actual:
        return True
    if kind != 'iclouddrive' or not isinstance(expected, str) or not isinstance(actual, str):
        return False
    from .icloud_batch_rename import drive_id
    # rclone appends an iCloud folder's ETag to its ID. Creating or removing
    # a child can change that ETag without replacing the destination folder.
    try:
        return drive_id(expected.partition('#')[0]) == drive_id(actual.partition('#')[0])
    except SafetyError:
        return False


def verify_directory(scope, cancel):
    verify_scope_config(scope)
    if scope['folder'] or 'folder_id' in scope:
        stamp = directory_stamp(scope, cancel)
        if not stamp[1] or not same_directory_identity(scope['kind'], scope['folder_id'], stamp[0]):
            raise SafetyError(CHANGED)
        verify_scope_config(scope)


def execute(main, profile, entries, engine, *, acknowledged=None):
    """Revalidate the selected batch, then record only acknowledged mutations."""
    kind = profile['kind']
    config = config_for(main, profile)
    root = root_for(main, profile)
    scope = remote_scope(main, profile)
    account_remote = remote_for(profile, '')
    digest = configuration_digest(config, account_remote, kind)
    binary = rclone_runtime.binary()
    if not binary:
        raise SafetyError('Cloud-Backend fehlt. / Cloud backend unavailable.')
    base = [binary, '--config', str(config), '--ask-password=false', '--contimeout', '5s',
            '--timeout', '15s', '--retries', '1', '--low-level-retries', '1']
    items = {Path(entry.path): entry for entry in entries}
    targets = []
    selected_folders = {path for path, entry in items.items() if entry.directory and not entry.link}
    for path in items:
        if not selected_folders.isdisjoint(path.parents):
            continue
        entry = items[path]
        relative = relative_path(path.relative_to(root).as_posix())
        if (entry.link or entry.member or not entry.cloud_stamp or entry.cloud_stamp[0] != digest or
                entry.cloud_stamp[2] != entry.directory or path.name != entry.name):
            raise SafetyError(CHANGED)
        targets.append((relative, entry))

    def verify(relative, entry, cache):
        parent = relative.rpartition('/')[0]
        checked, names = cache.get(parent, (0, {}))
        if time.monotonic() - checked > 10 or parent not in cache:
            rows = cloud_listing.query(base + ['lsjson', '--no-mimetype'] + listing_flags(kind) +
                                       ['--', scoped_remote(scope, parent)], engine.cancel,
                                       time.monotonic() + 25, environment=environment())
            names = {}
            for row in rows:
                if isinstance(row.get('Name'), str):
                    key = unicodedata.normalize('NFC', row['Name']).casefold()
                    names.setdefault(key, []).append(row)
            cache[parent] = (time.monotonic(), names)
        matches = names.get(unicodedata.normalize('NFC', entry.name).casefold(), ())
        if not matching_selection(digest, entry, matches):
            raise SafetyError(CHANGED)

    def check_uploads(batch):
        if sys.platform == 'linux' and profile.get('external'):
            from .vfs_writeback import require_uploaded
            require_uploaded(profile, batch, engine.check_cancel)

    if len(targets) > 1:
        check_uploads([entry for _, entry in targets])
        # Verify the whole selection before sending its first mutation.
        selection = {}
        for relative, entry in targets:
            engine.check_cancel()
            verify(relative, entry, selection)

    if kind == 'iclouddrive':
        from . import icloud_batch_rename as apple
        apple_plan = apple.prepare_trash(scope, targets, engine.check_cancel)
    native_drive = (sys.platform == 'linux' and kind == 'drive' and not profile.get('external') and
                    all(entry.google_native for _, entry in targets))
    if native_drive:
        from .google_documents import definition
        from .google_relocation import trash_native

    flags = {'drive': ['--drive-use-trash=true'], 'onedrive': ['--onedrive-hard-delete=false']}.get(kind, [])
    operation = engine.begin('provider_trash')
    operation['provider'] = kind
    if name := place_name(profile):
        operation['trash_place'] = name
        operation['trash_root'] = str(root)

    def prepare_mutation():
        if not operation['records']:
            # A lost first reply is ambiguous too. Persist the planned
            # selection before the provider can change anything.
            engine.prepare_provider_trash(operation, [item.name for _, item in targets])
        engine.check_cancel()

    try:
        for relative, entry in targets:
            engine.check_cancel()
            # A prior request can take time. Never use a preflight listing to
            # address a destructive, path-based command after that interval.
            verify(relative, entry, {})
            check_uploads([entry])
            engine.check_cancel()
            if configuration_digest(config, account_remote, kind) != digest:
                raise SafetyError(CHANGED)
            drive_proof = None
            if native_drive:
                drive_proof = trash_native(engine, definition(main, entry),
                                           keyring=bool(profile.get('cloud_keyring')), prepare=prepare_mutation)
            else:
                prepare_mutation()
            if kind == 'iclouddrive':
                apple.move_to_trash(*apple_plan[relative])
            elif not native_drive:
                if entry.directory:
                    command = ['rc', '--loopback', '--', 'operations/purge', 'fs=' + scope['remote'], 'remote=' + relative]
                else:
                    command = ['deletefile', '--', scoped_remote(scope, relative)]
                try:
                    command = base + flags + command
                    env = environment()
                    result = provider_process.run(command, environment=env, deadline=time.monotonic() + 30,
                                                  capture=False)
                    if result is None:
                        result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                                stderr=subprocess.DEVNULL, timeout=30, env=env)
                except (OSError, subprocess.TimeoutExpired):
                    result = None
                if result is None or result.returncode:
                    raise SafetyError('Cloud-Papierkorb nicht bestätigt. Ansicht und Anbieter-Papierkorb prüfen. / '
                                      'Cloud trash not confirmed; check the view and provider trash before retrying.')
            if acknowledged is not None:
                acknowledged(entry.path)
            if listings := getattr(main, 'cloud_listings', None):
                listings.note_provider_trash(entry.path, entry.cloud_stamp)
            engine.record_provider_trash(operation, entry.path, PROVIDER_NAMES[kind], drive_proof=drive_proof)
    except (SafetyError, cloud_listing.CloudError, Cancelled) as error:
        confirmed = len(operation['records'])
        if not confirmed:
            raise
        raise SafetyError(f'{confirmed}/{len(targets)} · {error}') from None
    finally:
        engine.finish(operation)
    return operation
