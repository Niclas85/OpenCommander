"""Private rclone configuration wizard and on-demand provider mounts.

No sync client is required. Settings never touch the user's global rclone config.
Secrets are passed in the child environment, not command-line arguments or logs.
"""
import json
import configparser
import os
import shutil
import subprocess
import threading
import tempfile
import weakref
import time
import uuid
import re
import queue
from datetime import datetime
from pathlib import Path
from urllib.parse import urlsplit
from PySide6.QtCore import Qt, Signal, Slot, QUrl, QTimer, QSignalBlocker
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import (QDialog, QVBoxLayout, QHBoxLayout, QLabel, QLineEdit,
    QComboBox, QPushButton, QProgressBar, QMessageBox, QWidget, QScrollArea, QLayout, QSizePolicy, QCheckBox, QApplication,
    QDialogButtonBox, QFileDialog, QFormLayout, QInputDialog)
from .cloud_config import BROWSER_PROVIDERS, CLOUD_PROVIDERS
from .desktop import host_environment
from .filesystem import remote_location
from . import rclone_runtime
from . import server_connections as server
from .server_ui import ServerForm
from .places_ui import provider_icon


PROVIDERS = [('OneDrive online', 'onedrive'), ('Google Drive online', 'drive'),
             ('Dropbox online', 'dropbox'), ('iCloud Drive online', 'iclouddrive'), ('pCloud online', 'pcloud'),
             ('FTP', 'ftp'), ('FTPS (TLS)', 'ftps'), ('SSH / SFTP', 'sftp'), ('HTTPS / WebDAV', 'webdav')]


def automatic_auth_answer(kind, option):
    name = option.get('Name', '')
    if name == 'config_is_local':
        return 'true'  # Browser OAuth, never ask users to paste access tokens.
    if name == 'config_refresh_token':
        return 'true'  # Explicit reconnect must refresh the existing login.
    if kind == 'drive' and name == 'config_change_team_drive':
        return 'false'  # Keep personal Drive / existing shared-drive mapping.
    if kind == 'iclouddrive' and name == 'service':
        return 'drive'
    # Only harmless defaults are automatic. Credentials, 2FA, drive choice and
    # device approval remain explicit user decisions.
    if name in ('config_advanced', 'config_fs_advanced', 'client_id', 'client_secret', 'region', 'encoding',
                'root_folder_id', 'team_drive', 'chunk_size', 'upload_cutoff',
                'list_chunk', 'pacer_min_sleep', 'pacer_burst', 'use_trash'):
        return str(option.get('DefaultStr', ''))
    return None


def private_config_path(state):
    return Path(state) / 'online' / 'rclone.conf'


def private_config(state):
    path = private_config_path(state)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if os.name == 'nt':
        from .windows_native import protect_cloud_config
        protect_cloud_config(path.parent.parent)
    else:
        os.chmod(path.parent, 0o700)
    descriptor = os.open(path, os.O_CREAT | os.O_WRONLY, 0o600)
    os.close(descriptor)
    os.chmod(path, 0o600)
    return path


def probe_cloud_profile(binary, config, profile, cancel):
    from .cloud_listing import CloudAccountCheckError

    kind, identifier = profile['kind'], profile['id']
    if os.name != 'nt' or kind not in ('drive', 'dropbox', 'onedrive'):
        return _probe_cloud_profile(binary, config, profile, cancel)
    parsed = server.read_config(config, strict=True)
    original = dict(parsed[identifier]) if parsed.has_section(identifier) else {}
    renewable = _renewable_cloud_token(original)
    if renewable is None:
        return _probe_cloud_profile(binary, config, profile, cancel)

    # rclone may update its configuration while checking the listing. A
    # renewable draft remains authoritative until the new token is verified.
    with tempfile.TemporaryDirectory(prefix='cloud-verify-', dir=config.parent) as directory:
        from .windows_native import protect_private_directory

        protected = Path(directory)
        protect_private_directory(protected)
        snapshot = protected / 'rclone.conf'
        server.write_config(snapshot, identifier, original)
        _probe_cloud_profile(binary, snapshot, profile, cancel, initial_token=renewable)
        if cancel.is_set():
            raise RuntimeError('Abgebrochen / Cancelled')
        parsed = server.read_config(snapshot, strict=True)
        updated = dict(parsed[identifier]) if parsed.has_section(identifier) else {}
        token = _renewable_cloud_token(updated)
        if token is None or not isinstance(token.get('access_token'), str) or not token['access_token'].strip():
            raise _incomplete_cloud_sign_in()
        if dict(updated, token=original['token']) != original:
            raise CloudAccountCheckError('Cloud-Profil während der Prüfung geändert. / '
                                         'The cloud profile changed during verification.')
        if token != renewable:
            current = server.read_config(config, strict=True)
            if not current.has_section(identifier) or dict(current[identifier]) != original:
                raise CloudAccountCheckError('Cloud-Profil während der Prüfung geändert. / '
                                             'The cloud profile changed during verification.')
            server.write_config(config, identifier, dict(original, token=updated['token']))


def _renewable_cloud_token(section):
    if section.get('client_credentials', 'false').lower() != 'false':
        return None
    try:
        token = json.loads(section.get('token', ''))
    except ValueError:
        return None
    refresh = token.get('refresh_token') if isinstance(token, dict) else None
    return token if isinstance(refresh, str) and refresh.strip() else None


def _incomplete_cloud_sign_in():
    from .cloud_listing import CloudError

    return CloudError('Erneuerte Cloud-Anmeldung unvollständig. Verbindung erneut prüfen. / '
                      'The refreshed cloud sign-in is incomplete. Check the connection again.', True)


def _probe_cloud_profile(binary, config, profile, cancel, *, initial_token=None):
    from .cloud_listing import CloudAuthenticationError, query
    from .external_cloud import remote_for

    kind, identifier = profile['kind'], profile['id']
    deadline = time.monotonic() + 30

    def read(configuration):
        query([binary, '--config', str(configuration), '--ask-password=false', 'lsjson', '--no-mimetype',
               '--contimeout', '5s', '--timeout', '10s', '--retries', '1', '--low-level-retries', '1',
               '--', remote_for(profile, '')], cancel, deadline, provider_kind=kind)

    try:
        read(config)
    except CloudAuthenticationError as error:
        if not error.retry_authorization or kind not in ('drive', 'dropbox', 'onedrive'):
            raise
        parsed = server.read_config(config, strict=True)
        section = dict(parsed[identifier]) if parsed.has_section(identifier) else {}
        token = _renewable_cloud_token(section)
        if token is None:
            if initial_token is not None:
                raise _incomplete_cloud_sign_in() from None
            raise
        if cancel.is_set():
            raise RuntimeError('Abgebrochen / Cancelled')

        # Let rclone use the provider's existing OAuth configuration. Force a
        # renewal only in a disposable copy so a rejected probe cannot alter
        # the draft or any saved connection.
        with tempfile.TemporaryDirectory(prefix='cloud-probe-', dir=config.parent) as directory:
            retry = Path(directory) / 'rclone.conf'
            if os.name == 'nt':
                from .windows_native import protect_private_directory
                protect_private_directory(retry.parent)
            forced = initial_token is None or token == initial_token
            if forced:
                token['expiry'] = '1970-01-01T00:00:00Z'
            server.write_config(retry, identifier, dict(section, token=json.dumps(token)))
            read(retry)
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            updated = dict(server.read_config(retry, strict=True)[identifier])
            # A successful read does not mean rclone replaced the synthetic expiry.
            if initial_token is not None and forced and _renewable_cloud_token(updated) == token:
                updated['token'] = section['token']
            server.write_config(config, identifier, updated)


def verify_imported_cloud_profile(config, profile, source, remote, cancel):
    """Check a single copied configuration without reading or refreshing the original via rclone."""
    from .cloud_config import validate

    parser = configparser.ConfigParser(interpolation=None, delimiters=('=',))
    try:
        if not source.is_file():
            raise OSError
        with source.open(encoding='utf-8-sig') as handle:
            data = handle.read(2 * 1024 * 1024 + 1)
        if len(data) > 2 * 1024 * 1024:
            raise ValueError
        parser.read_string(data)
    except (OSError, ValueError, configparser.Error):
        raise ValueError('Private rclone-Konfiguration nicht lesbar. Eine unverschlüsselte .conf-Datei auswählen. / '
                         'Cannot read configuration. Choose an unencrypted rclone .conf file.') from None
    if parser.defaults() or remote not in parser or parser[remote].get('type') != profile['kind']:
        raise ValueError('Der rclone-Profilname muss zum gewählten Cloud-Dienst gehören. / '
                         'The rclone remote must match the selected cloud provider.')
    section = dict(parser[remote])
    if any(any(character in value for character in '\r\n\x00') for value in section.values()):
        raise ValueError('Ungültige mehrzeilige rclone-Einstellung / Invalid multiline rclone setting')
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    identifier = profile['id']
    with tempfile.TemporaryDirectory(prefix='cloud-import-', dir=config.parent) as directory:
        from .windows_native import protect_private_directory
        protect_private_directory(Path(directory))
        staging = Path(directory) / 'rclone.conf'
        server.write_config(staging, identifier, section)
        validate(staging, identifier)
        binary = rclone_runtime.ensure_cloud_backend(cancel)
        probe_cloud_profile(binary, staging, profile, cancel)
        try:
            return dict(server.read_config(staging)[identifier])
        except (OSError, UnicodeError, KeyError, configparser.Error):
            raise ValueError('Privates Profil konnte nicht geprüft werden. / Cannot verify the private profile.') from None


def save_drive_client(config, identifier, client_id, client_secret):
    """Persist user-supplied OAuth details only in the private backend config."""
    if not re.fullmatch(r'[A-Za-z0-9._-]+\.apps\.googleusercontent\.com', client_id) or not client_secret or any(
            ord(c) < 32 for c in client_secret):
        raise ValueError('Google OAuth-Client-ID und Client-Secret gemeinsam eingeben. / Enter both Google OAuth client fields')
    parser = server.read_config(config)
    section = dict(parser[identifier]) if parser.has_section(identifier) else {'type': 'drive'}
    if section.get('type') != 'drive':
        raise ValueError('Kein Google-Drive-Profil / Not a Google Drive profile')
    if section.get('client_id') != client_id or section.get('client_secret') != client_secret:
        section.pop('token', None)  # Tokens belong to the OAuth client that issued them.
    section.update(client_id=client_id, client_secret=client_secret)
    server.write_config(config, identifier, section)


def native_login(config, identifier, kind, client, cancel, browser_callback, *, device_callback=None, german=False):
    from .native_oauth import authorize, authorize_device, PROVIDERS
    # Keep the previous login intact until the user has successfully authorized.
    parser = server.read_config(config)
    section = dict(parser[identifier]) if parser.has_section(identifier) else {'type': kind}
    if section.get('type') != kind:
        raise ValueError('Online-Profil gehört zu einem anderen Dienst / Provider mismatch')
    device_code = kind == 'onedrive' and device_callback is not None
    token = (authorize_device(client, cancel, device_callback, german=german) if device_code
             else authorize(kind, client, cancel, browser_callback))
    section.update(client_id=client['client_id'], client_secret='',
                   oc_oauth_flow='device_code' if device_code else 'pkce', token=json.dumps(token))
    if kind == 'onedrive':
        section.update(access_scopes=PROVIDERS[kind][2], disable_site_permission='true')
    # A short Windows file lock must not discard an already granted OneDrive session.
    delays = (0.2, 0.4, 0.8, 1.6, None) if os.name == 'nt' and kind == 'onedrive' else (None,)
    for delay in delays:
        if cancel.is_set():
            raise RuntimeError('Abgebrochen / Cancelled')
        try:
            server.write_config(config, identifier, section)
        except OSError as error:
            if delay is None or getattr(error, 'winerror', None) not in (5, 32, 33):
                raise
            cancel.wait(delay)
        else:
            return


def oauth_browser_url(stderr):
    """Accept only rclone's loopback OAuth endpoint, never provider/log URLs."""
    if isinstance(stderr, bytes):
        stderr = stderr.decode('utf-8', errors='replace')
    match = re.search(r'http://127\.0\.0\.1:53682/auth\?state=[A-Za-z0-9_-]{22}(?=\s|$)', stderr or '')
    return match.group() if match else None


def command_json(config, arguments, cancel, result=None, timeout=180, browser_callback=None, password_result=False):
    executable = rclone_runtime.binary()
    if not executable:
        raise RuntimeError('Für Online-Orte bitte rclone und FUSE installieren / Install rclone and FUSE')
    env = host_environment()
    # rclone's *all-set wrapper writes answers verbatim, unlike the backend
    # authentication states. IsPassword answers need the stored wire format.
    if password_result and '--state' in arguments and arguments[arguments.index('--state') + 1].startswith('*all-set,'):
        from .cloud_config import obscure
        result = obscure(result, cancel)
    if result is not None:
        env['RCLONE_RESULT'] = result
    arguments = list(arguments)
    if '--state' in arguments:
        index = arguments.index('--state')
        env['RCLONE_STATE'] = arguments[index + 1]
        del arguments[index:index + 2]
    if browser_callback is not None and len(arguments) >= 3 and arguments[:2] == ['config', 'update']:
        env['RCLONE_CONFIG_' + arguments[2].upper() + '_CONFIG_AUTH_NO_BROWSER'] = 'true'
    browser_sent = False
    command = [executable, '--config', str(config), *arguments]
    launch = subprocess.Popen
    if os.name == 'nt' and browser_callback is not None:
        from .windows_native import owned_oauth_process
        launch = owned_oauth_process
    with launch(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                stderr=subprocess.PIPE, text=True, env=env) as process:
        # Windows communicate(timeout) does not expose partial stderr. Drain both
        # pipes ourselves so the browser URL arrives while OAuth is still waiting.
        output_parts, error_parts, read_errors = [], [], []
        messages = queue.SimpleQueue()
        def read_output():
            try:
                output_parts.append(process.stdout.read())
            except Exception as error:
                read_errors.append(error)
        def read_errors_stream():
            try:
                for line in process.stderr:
                    error_parts.append(line)
                    messages.put(line)
            except Exception as error:
                read_errors.append(error)
        readers = [threading.Thread(target=read_output, daemon=True),
                   threading.Thread(target=read_errors_stream, daemon=True)]
        for reader in readers:
            reader.start()
        def deliver_browser():
            nonlocal browser_sent
            while not messages.empty():
                line = messages.get()
                if browser_callback is not None and not browser_sent:
                    url = oauth_browser_url(line)
                    if url:
                        browser_sent = True
                        browser_callback(url)
        deadline = time.monotonic() + timeout
        try:
            while True:
                deliver_browser()
                if cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                if time.monotonic() > deadline:
                    raise RuntimeError('Browser-Anmeldung abgelaufen. „Neue Anmeldung beginnen“ wählen und nur den neu geöffneten Browser-Tab verwenden. '
                                       'Die alte Rückleitungsadresse ist nicht mehr erreichbar. / Authentication timed out. Start a new sign-in and use the new browser tab.')
                try:
                    process.wait(timeout=0.1)
                    break
                except subprocess.TimeoutExpired:
                    continue
            for reader in readers:
                reader.join()
            if read_errors:
                raise read_errors[0]
            output, error_output = ''.join(output_parts), ''.join(error_parts)
            if process.returncode:
                # rclone errors can echo configuration/token fragments; never expose them.
                from .cloud_config import config_login_error
                raise RuntimeError(config_login_error(config, arguments[2] if len(arguments) >= 3 else '', error_output))
            value = json.loads(output)
            if not value.get('State') and not value.get('Error') and len(arguments) >= 3 and arguments[:2] in (['config', 'create'], ['config', 'update']):
                from .cloud_config import validate
                validate(config, arguments[2])
            return value
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
            for reader in readers:
                reader.join()
            os.chmod(config, 0o600)


def mount_path(state, identifier):
    # Keep remote user data outside recovery metadata protected by FileEngine.
    state = Path(state)
    return state.parent / (state.name + '-online-mounts') / identifier


def list_cloud(main, profile, directory, cancel, timeout=30):
    """Read provider metadata directly; a stale FUSE daemon cannot stall listing."""
    from .filesystem import Entry
    from .cloud_trash import version as provider_version
    from .external_cloud import root_for, config_for, remote_for
    root = root_for(main, profile)
    relative = Path(directory).relative_to(root).as_posix()
    remote = remote_for(profile, '' if relative == '.' else relative)
    config_path = config_for(main, profile)
    icloud_thumbnail_listing = None
    if profile['kind'] == 'iclouddrive':
        from .cloud_config import ICLOUD_DRIVE_REQUIRED, is_icloud_drive
        from .cloud_listing import CloudError

        try:
            drive = is_icloud_drive(server.read_config(config_path)[remote.partition(':')[0]])
        except (OSError, KeyError, ValueError, configparser.Error):
            drive = False
        if not drive:
            raise CloudError(ICLOUD_DRIVE_REQUIRED, repair_login=not profile.get('external'))
        if os.name == 'nt':
            icloud_thumbnail_listing = ('icloud-listing', object())
    binary = None
    if profile['kind'] == 'iclouddrive' and not profile.get('external'):
        binary = rclone_runtime.icloud_binary()
    icloud_versioned = binary is not None
    if profile['kind'] == 'onedrive' and not profile.get('external'):
        binary = rclone_runtime.verified_listing_binary()
    binary = binary or rclone_runtime.binary()
    if not binary:
        raise RuntimeError('Cloud-Backend fehlt. Online-Orte öffnen und erneut anmelden. / Cloud backend unavailable')
    command = [binary, '--config', str(config_path),
               'lsjson', remote, '--no-mimetype', '--contimeout', '5s', '--timeout', '10s',
               '--retries', '1', '--low-level-retries', '1']
    thumbnail_hash_type = None
    if os.name == 'nt' and not profile.get('external'):
        if profile['kind'] in ('drive', 'iclouddrive'):
            command.append('--metadata')
        # These backends include the content hash in the listing metadata.
        thumbnail_hash_type = {'drive': 'md5', 'dropbox': 'dropbox'}.get(profile['kind'])
        if thumbnail_hash_type:
            command.extend(('--hash-type', thumbnail_hash_type))
    from .cloud_listing import CloudListings, CloudRows
    # One cache per window/profile session; no credentials or listings on disk.
    main.__dict__.setdefault('cloud_listings', CloudListings())
    key = (profile['kind'], str(config_path), remote, str(root))
    identity = None
    if os.name == 'nt' and profile['kind'] in CLOUD_PROVIDERS and not profile.get('external'):
        from .cloud_trash import _identity
        from .external_cloud import profile_at_path

        def identity():
            location = profile_at_path(main, directory)
            if location is None or location[0] != profile:
                return None
            return _identity(config_path, profile)

    listings = main.cloud_listings
    prepare = None
    onedrive_remote = None
    if identity is not None and profile['kind'] == 'onedrive':
        onedrive_remote = profile['id']

        def prepare(waiters, deadline, rejected=None):
            return listings.renew_oauth(rclone_runtime.binary() or binary, config_path, onedrive_remote,
                                        waiters, deadline, provider_kind='onedrive', rejected=rejected)

    oauth_remote = profile['id'] if identity is not None and profile['kind'] in ('drive', 'dropbox') else None
    rows = listings.read(key, command, cancel, timeout,
                        configuration=config_path if os.name == 'nt' else None,
                        account_identity=identity, prepare=prepare,
                        oauth_remote=oauth_remote, onedrive_remote=onedrive_remote)
    result = []
    for row in rows:
        name = row.get('Name')
        if not isinstance(name, str) or name in ('.', '..') or '/' in name or '\x00' in name:
            continue
        if not isinstance(row.get('IsDir'), bool) or not isinstance(row.get('Size', 0), (int, float)):
            continue
        try:
            modified = datetime.fromisoformat(row.get('ModTime', '').replace('Z', '+00:00')).timestamp()
        except (ValueError, OverflowError, AttributeError):
            modified = 0
        provider_id = row.get('ID')
        entry = Entry(name, Path(directory) / name, row['IsDir'], max(0, row.get('Size', 0)), modified,
                      provider_id=provider_id if isinstance(provider_id, str) else '',
                      provider_version=provider_version(row, kind=profile['kind']))
        hashes = row.get('Hashes')
        if icloud_thumbnail_listing and not entry.directory:
            revision = entry.provider_version[4]
            if (icloud_versioned and entry.provider_id and not rows.warning
                    and isinstance(revision, str) and re.fullmatch(r'[ -~]{1,1024}', revision)):
                entry.thumbnail_version = ('icloud-etag', entry.provider_id, revision)
            else:
                entry.thumbnail_version = icloud_thumbnail_listing
        elif thumbnail_hash_type and not entry.directory and isinstance(hashes, dict):
            content_hash = next((value for key, value in hashes.items() if key.casefold() == thumbnail_hash_type), '')
            if isinstance(content_hash, str) and content_hash:
                entry.thumbnail_version = (entry.provider_id, content_hash.casefold())
        result.append(entry)
    return CloudRows(result, rows.warning, expires_at=rows.expires_at, retry_at=rows.retry_at)


def ssh_fingerprints(host, port):
    if not server.valid_server_host(host) or not 1 <= int(port) <= 65535:
        raise ValueError('Ungültiger SSH-Server / Invalid SSH host')
    if os.name == 'nt':
        from .windows_native import invoke
        try:
            result = invoke('ssh-fingerprints', dict(host=host, port=int(port)))
        except subprocess.TimeoutExpired:
            raise RuntimeError(f'SSH {host}:{port}: Zeitüberschreitung bei der Serveridentität. '
                               'Server, Port und Firewall prüfen. / SSH identity discovery timed out. '
                               'Check server, port and firewall; password authentication has not started.') from None
        return result['fingerprints'], result['keys'].encode('utf-8')
    result = subprocess.run(['ssh-keyscan', '-T', '5', '-p', str(port), host],
                             capture_output=True, timeout=20, env=host_environment())
    if not result.stdout:
        raise RuntimeError('Keine SSH-Schlüssel empfangen / No SSH host keys received')
    fingerprints = subprocess.run(['ssh-keygen', '-lf', '-', '-E', 'sha256'], input=result.stdout,
                                  capture_output=True, timeout=5, env=host_environment(), check=True)
    return fingerprints.stdout.decode(), result.stdout


def save_hostkeys(target, keys):
    lines = [line.split() for line in keys.decode().splitlines() if line and not line.startswith('#')]
    if not lines or any(len(line) != 3 for line in lines):
        raise ValueError('Ungültige SSH-Schlüssel / Invalid SSH keys')
    if target.exists():
        existing = subprocess.run(['ssh-keygen', '-F', lines[0][0], '-f', str(target)],
                                  capture_output=True, timeout=5, env=host_environment())
        if existing.returncode not in (0, 1):
            raise RuntimeError('known_hosts nicht lesbar / Could not read known_hosts')
        recorded = [row.split() for row in existing.stdout.decode().splitlines() if row and not row.startswith('#')]
        if recorded:
            known = {tuple(row[-2:]) for row in recorded}
            incoming = {tuple(row[-2:]) for row in lines}
            if any(kind == other_kind and key != other_key for kind, key in known for other_kind, other_key in incoming):
                raise RuntimeError('SSH-Hostschlüssel geändert; nicht gespeichert / SSH host key changed; not saved')
            return
    target.parent.mkdir(mode=0o700, exist_ok=True)
    with target.open('ab') as stream:
        stream.write(b'\n' + keys)
    os.chmod(target, 0o600)


_mount_locks = weakref.WeakValueDictionary()
_mount_locks_guard = threading.Lock()


def profile_mount_lock(main, profile):
    key = (str(main.state_dir), profile['id'])
    with _mount_locks_guard:
        return _mount_locks.setdefault(key, threading.Lock())


def mount_profile(main, profile, cancel):
    # Parallel transfers and pane navigation can request the same mount.
    # Only one daemon may be launched; waiting remains independently cancellable.
    lock = profile_mount_lock(main, profile)
    while not lock.acquire(timeout=.1):
        if cancel.is_set():
            raise RuntimeError('Abgebrochen / Cancelled')
    try:
        if cancel.is_set():
            raise RuntimeError('Abgebrochen / Cancelled')
        return _mount_profile(main, profile, cancel)
    finally:
        lock.release()


def _mount_profile(main, profile, cancel):
    # Windows secures the config at startup. Reopening it for writing here races
    # with a second pane reading or atomically replacing an OAuth grant.
    config = private_config_path(main.state_dir) if os.name == 'nt' else private_config(main.state_dir)
    if profile['kind'] in CLOUD_PROVIDERS:
        from .cloud_config import validate
        validate(config, profile['id'])
        if os.name == 'nt':
            from .cloud_binding import check

            check(config, profile)
    if os.name == 'nt':
        for delay in (.05, .15, .4, 1, None):
            try:
                settings = server.read_config(config, strict=True)
                break
            except PermissionError as error:
                if delay is None or getattr(error, 'winerror', None) not in (5, 32, 33):
                    raise
                if cancel.wait(delay):
                    raise RuntimeError('Abgebrochen / Cancelled') from None
    else:
        settings = server.read_config(config)
    section = settings[profile['id']]
    if profile['kind'] == 'webdav':
        server.check_webdav_section(section, profile)
    if profile['kind'] == 'ftps' and (section.get('explicit_tls') != 'true' or
                                     section.get('tls', 'false') == 'true' or
                                     section.get('no_check_certificate', 'false') == 'true'):
        raise RuntimeError('FTPS benötigt explizites TLS und gültige Zertifikate / FTPS requires verified TLS')
    if profile['kind'] == 'sftp' and section.get('known_hosts_file') != str(Path.home() / '.ssh/known_hosts'):
        raise RuntimeError('SSH benötigt geprüfte Hostschlüssel / SSH requires verified host keys')
    if os.name == 'nt':
        from .windows_mounts import mount_profile as windows_mount
        return windows_mount(main, profile, cancel)
    mount = mount_path(main.state_dir, profile['id'])
    if remote_location(mount):
        from .provider_mounts import register
        register(mount)
        return mount
    mount.mkdir(parents=True, mode=0o700, exist_ok=True)
    if not rclone_runtime.binary() or not (shutil.which('fusermount3') or shutil.which('fusermount')):
        raise RuntimeError('rclone und FUSE benötigt / rclone and FUSE required')
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    # Cache-off keeps upload completion tied to close(), avoiding false success from
    # queued write-back. Provider operations still have their own atomicity limits.
    env = server.credential_environment(main, profile)
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    result = subprocess.run([rclone_runtime.binary(), '--config', str(config), 'mount', profile['id'] + ':' + profile.get('remote_directory', ''), str(mount),
                             '--daemon', '--daemon-wait', '15s', '--vfs-cache-mode', 'off',
                             '--dir-cache-time', '5s', '--contimeout', '10s', '--timeout', '20s',
                             # Avoid ten internal attempts keeping a FUSE read blocked
                             # for minutes after Pause. Recovery remains checkpointed.
                             '--low-level-retries', '2', '--retries', '1',
                             '--umask', '077'], capture_output=True, timeout=25, env=env)
    if result.returncode or not remote_location(mount):
        raise RuntimeError('Online-Ort nicht eingebunden. Anmeldung, FUSE oder SSH-Hostschlüssel prüfen. / Mount failed.')
    from .provider_mounts import register
    register(mount)
    return mount


class OnlineDialog(QDialog):
    browser_requested = Signal(object, str)
    device_code_requested = Signal(object, str, str)
    login_check_notice = Signal(object, str)

    def __init__(self, main):
        super().__init__(main)
        self.main = main
        self.de = main.language == 'de'
        self.pending = False
        self.cancel = threading.Event()
        self.profile = None
        self.state = ''
        self.auth_option_name = ''
        self.icloud_sms_requested_at = None
        self.icloud_rate_limit_until = None
        self.connected_profile_id = None
        self.cloud_auth = False
        self.icloud_setup = False
        self.onedrive_rclone = False
        self.browser_url = None
        self.browser_requested.connect(self.browser_ready)
        self.device_code_requested.connect(self.device_code_ready)
        self.login_check_notice.connect(self.show_login_check_notice)
        self.device_user_code = None
        self.config = private_config(main.state_dir)
        self.login_directory = None
        self.login_ready = False
        self.login_verified = False
        self.setWindowTitle('Online-Orte' if self.de else 'Online locations')
        self.resize(760, 520)
        outer = QVBoxLayout(self)
        self.saved_dialog = None
        if os.name == 'nt':
            self.connection_header = QWidget()
            header = QHBoxLayout(self.connection_header)
            header.setContentsMargins(0, 0, 0, 0)
            self.connection_title = QLabel('Neue Verbindung' if self.de else 'New connection')
            self.connection_title.setObjectName('paneSectionLabel')
            header.addWidget(self.connection_title, 1)
            manage = QPushButton('Gespeicherte Konten verwalten' if self.de else 'Manage saved accounts')
            manage.setObjectName('manageSavedOnlineAccounts')
            manage.setAutoDefault(False)
            manage.clicked.connect(self.manage_saved)
            header.addWidget(manage)
            outer.addWidget(self.connection_header)
            self.saved_dialog = QDialog(self)
            self.saved_dialog.setObjectName('savedOnlineAccounts')
            self.saved_dialog.setWindowTitle(manage.text())
            self.saved_dialog.resize(660, 175)
            QVBoxLayout(self.saved_dialog)
        self.icloud_header = QWidget()
        self.icloud_header.hide()
        self.icloud_header_layout = QHBoxLayout(self.icloud_header)
        self.icloud_header_layout.setContentsMargins(0, 0, 0, 0)
        title = QLabel('iCloud Drive online')
        title.setObjectName('paneSectionLabel')
        self.icloud_header_layout.addWidget(title, 1)
        outer.addWidget(self.icloud_header)
        scroll = QScrollArea()
        self.form_scroll = scroll
        self.icloud_footer_spacer = None
        scroll.setWidgetResizable(True)
        body = QWidget()
        body.setObjectName('onlineBody')
        layout = QVBoxLayout(body)
        self.form_layout = layout
        layout.setSizeConstraint(QLayout.SetMinAndMaxSize)
        scroll.setWidget(body)
        outer.addWidget(scroll, 1)
        self.saved_controls = QWidget()
        if self.saved_dialog is not None:
            self.saved_dialog.layout().addWidget(self.saved_controls)
        else:
            layout.addWidget(self.saved_controls)
        saved_layout = QVBoxLayout(self.saved_controls)
        saved_layout.setContentsMargins(0, 0, 0, 0)
        self.saved = QComboBox()
        self.reload()
        saved_layout.addWidget(self.saved)
        row = QHBoxLayout()
        open_button = QPushButton('Im aktiven Bereich öffnen' if self.de else 'Open in active pane')
        open_button.clicked.connect(self.open_saved)
        row.addWidget(open_button)
        self.open_button = open_button
        login_button = QPushButton('Erneut anmelden' if self.de else 'Sign in again')
        login_button.clicked.connect(self.start_saved_sign_in if self.saved_dialog is not None else self.reconnect_saved)
        row.addWidget(login_button)
        edit_button = QPushButton('Bearbeiten' if self.de else 'Edit')
        edit_button.clicked.connect(self.prepare_saved_edit if self.saved_dialog is not None else self.edit_saved)
        row.addWidget(edit_button)
        disconnect_button = QPushButton('Trennen' if self.de else 'Disconnect')
        disconnect_button.clicked.connect(self.disconnect_saved)
        row.addWidget(disconnect_button)
        hide_button = QPushButton('Verknüpfung entfernen' if self.de else 'Remove shortcut')
        hide_button.clicked.connect(self.remove_saved)
        row.addWidget(hide_button)
        saved_layout.addLayout(row)
        if self.saved_dialog is not None:
            actions = QHBoxLayout()
            for title, callback in (
                ('Verbindung reparieren' if self.de else 'Repair connection', self.repair_saved),
                ('Anzeigename ändern' if self.de else 'Change display name', self.rename_saved),
                ('Eigenschaften' if self.de else 'Properties', self.properties_saved),
                ('Schliessen' if self.de else 'Close', self.saved_dialog.hide),
            ):
                button = QPushButton(title)
                button.clicked.connect(callback)
                actions.addWidget(button)
            saved_layout.addLayout(actions)
            self.account_message = QLabel()
            self.account_message.setWordWrap(True)
            saved_layout.addWidget(self.account_message)
        trust_button = QPushButton('SSH-Serverschlüssel prüfen …' if self.de else 'Check SSH host key …')
        trust_button.clicked.connect(self.check_hostkey)
        self.trust_button = trust_button
        layout.addWidget(trust_button)
        self.name = QLineEdit()
        self.name.setPlaceholderText('Anzeigename / Display name')
        layout.addWidget(self.name)
        save_name = QPushButton('Anzeigename speichern' if self.de else 'Save display name')
        save_name.clicked.connect(self.save_display_name)
        self.save_name_button = save_name
        layout.addWidget(save_name)
        if self.saved_dialog is not None:
            save_name.hide()
        self.provider = QComboBox()
        for label, kind in PROVIDERS:
            self.provider.addItem(provider_icon(kind), label, kind)
        layout.addWidget(self.provider)
        self.provider.currentIndexChanged.connect(self.provider_changed)
        self.microsoft_device_code = QCheckBox('Microsoft-Gerätecode verwenden' if self.de else 'Use Microsoft device code')
        self.microsoft_device_code.toggled.connect(self.provider_changed)
        layout.addWidget(self.microsoft_device_code)
        self.icloud_web_button = QPushButton('iCloud.com ansehen (keine App-Verbindung)' if self.de else 'View iCloud.com (does not connect the app)')
        self.icloud_web_button.setFlat(True)
        self.icloud_web_button.setAutoDefault(False)
        self.icloud_web_button.clicked.connect(self.open_icloud_web)
        layout.addWidget(self.icloud_web_button)
        self.icloud_web_feedback = QLabel()
        self.icloud_web_feedback.setTextFormat(Qt.PlainText)
        self.icloud_web_feedback.setWordWrap(True)
        self.icloud_web_feedback.hide()
        layout.addWidget(self.icloud_web_feedback)
        self.icloud_web_hint = QLabel()
        self.icloud_web_hint.setWordWrap(True)
        self.icloud_web_hint.setTextFormat(Qt.PlainText)
        layout.addWidget(self.icloud_web_hint)
        self.google_custom = QCheckBox('Eigene Google-Anwendung verwenden (optional)' if self.de else 'Use your own Google application (optional)')
        layout.addWidget(self.google_custom)
        self.google_custom.toggled.connect(self.google_mode_changed)
        self.google_client_id = QLineEdit()
        self.google_client_id.setPlaceholderText('Eigene Google OAuth-Client-ID / Own Google OAuth client ID')
        layout.addWidget(self.google_client_id)
        self.google_client_secret = QLineEdit()
        self.google_client_secret.setEchoMode(QLineEdit.Password)
        self.google_client_secret.setPlaceholderText('Google OAuth Client-Secret (nur privates Profil / private profile only)')
        layout.addWidget(self.google_client_secret)
        self.google_guide = QPushButton('Eigene Google-Anmeldung einrichten: Anleitung' if self.de else 'Set up your own Google sign-in: guide')
        self.google_guide.clicked.connect(self.open_oauth_guide)
        layout.addWidget(self.google_guide)
        self.server_form = ServerForm(self)
        layout.addWidget(self.server_form)
        self.note = QLabel('Direkter Online-Zugriff über rclone/FUSE, ohne Sync-App. Anmeldung öffnet gegebenenfalls den Browser.\n'
                           'Cloud-Zugangsdaten: nur für deinen Benutzer lesbares Profil, keine Schlüsselbund-Verschlüsselung.\n'
                           'Server-Passwörter: nur Sitzung oder optional Linux-Schlüsselbund; SSH-Keys bleiben in ihrer Datei.\n'
                           'SSH verwendet ~/.ssh/known_hosts; unbekannte/geänderte Hostschlüssel werden abgewiesen.' if self.de else
                           'Direct online access through rclone/FUSE without a sync app. Authentication may open a browser.\n'
                           'Cloud credentials: user-only OpenCommander profile; no keychain encryption.\n'
                           'Server passwords: session only or optional Linux keyring; SSH keys stay in their file.\n'
                           'SSH uses ~/.ssh/known_hosts and rejects unknown/changed host keys.')
        self.note.setWordWrap(True)
        if os.name == 'nt':
            self.note.setText(self.note.text()
                              .replace('rclone/FUSE, ohne Sync-App.', 'rclone. WinFsp bindet Online-Orte als Laufwerke ein.')
                              .replace('rclone/FUSE without a sync app.', 'rclone. WinFsp mounts locations as drives.')
                              .replace('Linux-Schlüsselbund', 'Windows-Anmeldeinformationen')
                              .replace('Linux keyring', 'Windows Credential Manager'))
        layout.addWidget(self.note)
        safety_text = ('Online-Aktionen prüfen vorhandene Ziele, sind aber keine atomaren Transaktionen mit anderen Clients. '
                       'Uploads werden ohne verzögerte Schreibwarteschlange ausgeführt.' if self.de else
                       'Online actions check existing targets but are not atomic transactions with other clients. '
                       'Uploads use no deferred write-back queue.')
        if os.name == 'nt':
            removal_note = ('Bei unterstützten direkten Cloud-Verbindungen findest du gelöschte Dateien und Ordner '
                            'im Papierkorb des Anbieters. Die Löschbestätigung nennt den Anbieter.' if self.de else
                            'For supported direct cloud connections, restore deleted files and folders from the provider’s trash. '
                            'The confirmation names the provider.')
        else:
            removal_note = 'Entfernen nutzt Wiederherstellungskopien.' if self.de else 'Removal uses recovery copies.'
        safety = QLabel(f'{safety_text} {removal_note}')
        safety.setWordWrap(True)
        self.safety_note = safety
        layout.addWidget(safety)
        self.help = QLabel()
        self.help.setWordWrap(True)
        self.help.setSizePolicy(QSizePolicy.Preferred, QSizePolicy.Minimum)
        self.help.setTextFormat(Qt.PlainText)
        layout.addWidget(self.help)
        self.answer = QComboBox()
        self.answer.setEditable(True)
        self.answer.hide()
        layout = outer  # Keep login/progress/cancel reachable while reading long instructions.
        self.auth_field_label = QLabel()
        self.auth_field_label.setWordWrap(True)
        self.auth_field_label.setSizePolicy(QSizePolicy.Preferred, QSizePolicy.Minimum)
        self.auth_field_label.setTextFormat(Qt.PlainText)
        self.auth_field_label.hide()
        layout.addWidget(self.auth_field_label)
        layout.addWidget(self.answer)
        self.icloud_sms_button = QPushButton()
        self.icloud_sms_button.setAutoDefault(False)
        self.icloud_sms_button.clicked.connect(self.request_icloud_sms)
        self.icloud_sms_button.hide()
        layout.addWidget(self.icloud_sms_button)
        self.icloud_sms_timer = QTimer(self)
        self.icloud_sms_timer.setInterval(1000)
        self.icloud_sms_timer.timeout.connect(self.update_icloud_sms_button)
        self.next_button = QPushButton('Ort einrichten' if self.de else 'Configure location')
        self.next_button.setDefault(True)
        self.next_button.clicked.connect(self.next)
        layout.addWidget(self.next_button)
        self.progress = QProgressBar()
        self.progress.setRange(0, 0)
        self.progress.hide()
        layout.addWidget(self.progress)
        self.status = QLabel()
        self.status.setWordWrap(True)
        self.status.setTextFormat(Qt.PlainText)
        layout.addWidget(self.status)
        self.browser_button = QPushButton('Anmeldebrowser nach vorne holen' if self.de else 'Show sign-in browser')
        self.browser_button.clicked.connect(self.open_browser)
        self.browser_button.hide()
        layout.addWidget(self.browser_button)
        self.copy_browser_button = QPushButton('Anmeldelink kopieren' if self.de else 'Copy sign-in link')
        self.copy_browser_button.setAutoDefault(False)
        self.copy_browser_button.clicked.connect(self.copy_browser)
        self.copy_browser_button.hide()
        layout.addWidget(self.copy_browser_button)
        cancel_button = QPushButton('Abbrechen' if self.de else 'Cancel')
        cancel_button.setObjectName('cancelOnlineLogin')
        self.cancel_button = cancel_button
        cancel_button.clicked.connect(self.cancel_online_login)
        layout.addWidget(cancel_button)
        restart = QPushButton('Neue Anmeldung beginnen' if self.de else 'Start a new sign-in')
        restart.clicked.connect(self.reset_login)
        self.restart_button = restart
        layout.addWidget(restart)
        self.import_button = QPushButton('Vorhandene private Konfiguration verwenden …' if self.de else
                                         'Use an existing private configuration …')
        self.import_button.setAutoDefault(False)
        self.import_button.clicked.connect(self.import_cloud_configuration)
        layout.addWidget(self.import_button)
        self.provider_changed()

    def set_icloud_setup(self, enabled):
        if enabled != self.icloud_setup:
            self.icloud_setup = enabled
            self.layout_icloud_setup()
        self.setWindowTitle('iCloud Drive online' if enabled else
                            ('Online-Orte' if self.de else 'Online locations'))
        for widget in (self.provider, self.note, self.safety_note):
            widget.setVisible(not enabled)
        if self.saved_dialog is None:
            self.saved_controls.setVisible(not enabled)
            self.save_name_button.setVisible(not enabled)
        else:
            self.connection_header.setVisible(not enabled)
        if enabled:
            self.provider.setCurrentIndex(self.provider.findData('iclouddrive'))
        self.restart_button.setVisible(not enabled or self.profile is not None)

    def layout_icloud_setup(self):
        outer = self.layout()
        web_widgets = (self.icloud_web_hint, self.icloud_web_button, self.icloud_web_feedback)
        if self.icloud_setup:
            self.locations_size = self.size()
            self.resize(self.width(), 400)
            self.form_layout.setAlignment(Qt.AlignTop)
            self.icloud_header.show()
            self.icloud_header_layout.addWidget(self.cancel_button)
            outer.insertWidget(outer.indexOf(self.next_button) + 1, self.import_button)
            for widget in web_widgets:
                outer.addWidget(widget)
            if os.name == 'nt':
                # Extra room belongs below the actions instead of between the
                # instructions and sign-in. The form can still scroll when it grows.
                outer.setStretchFactor(self.form_scroll, 0)
                self.form_scroll.setSizeAdjustPolicy(QScrollArea.AdjustToContents)
                outer.addStretch(1)
                self.icloud_footer_spacer = outer.itemAt(outer.count() - 1)
            # Reparenting into the fixed footer changes Qt's implicit tab order.
            self.setTabOrder(self.next_button, self.import_button)
            self.setTabOrder(self.import_button, self.restart_button)
            self.setTabOrder(self.restart_button, self.icloud_web_button)
            self.setTabOrder(self.icloud_web_button, self.cancel_button)
            self.name.setPlaceholderText('iCloud Drive online')
        else:
            if self.icloud_footer_spacer is not None:
                outer.removeItem(self.icloud_footer_spacer)
                self.icloud_footer_spacer = None
                self.form_scroll.setSizeAdjustPolicy(QScrollArea.AdjustIgnored)
                outer.setStretchFactor(self.form_scroll, 1)
            self.resize(self.locations_size)
            self.form_layout.setAlignment(Qt.Alignment())
            self.icloud_header.hide()
            outer.insertWidget(outer.indexOf(self.restart_button), self.cancel_button)
            outer.addWidget(self.import_button)
            for widget in (self.icloud_web_button, self.icloud_web_feedback, self.icloud_web_hint):
                self.form_layout.insertWidget(self.form_layout.indexOf(self.google_custom), widget)
            self.setTabOrder(self.microsoft_device_code, self.icloud_web_button)
            self.setTabOrder(self.copy_browser_button, self.cancel_button)
            self.setTabOrder(self.cancel_button, self.restart_button)
            self.setTabOrder(self.restart_button, self.import_button)
            self.name.setPlaceholderText('Anzeigename / Display name')
        self.provider_changed()

    @property
    def login_config(self):
        return private_config_path(self.login_directory.name) if self.login_directory else self.config

    def begin_login(self, *, reconnecting=False):
        self.discard_login()
        try:
            self.login_directory = tempfile.TemporaryDirectory(prefix='cloud-login-', dir=self.config.parent)
            directory = Path(self.login_directory.name)
            if os.name == 'nt':
                from .windows_native import protect_private_directory
                protect_private_directory(directory)
            config = private_config(directory)
            if reconnecting:
                identifier = self.profile['id']
                previous = server.read_config(self.config)
                if previous.has_section(identifier):
                    server.write_config(config, identifier, dict(previous[identifier]))
        except (OSError, ValueError, configparser.Error):
            self.discard_login()
            self.status.setText('Private Anmeldung konnte nicht vorbereitet werden. / Cannot prepare the private sign-in.')
            return False
        return True

    def discard_login(self):
        if self.login_ready:
            self.saved_controls.setEnabled(True)
            self.save_name_button.setEnabled(True)
            self.import_button.setEnabled(True)
        self.login_ready = False
        self.login_verified = False
        if self.login_directory:
            self.login_directory.cleanup()
            self.login_directory = None

    def clear_auth_step(self):
        self.state = ''
        self.auth_option_name = ''
        self.icloud_sms_requested_at = None
        if self.icloud_rate_limit_until is not None:
            self.icloud_rate_limit_until = None
            self.next_button.setEnabled(not self.pending)
        self.auth_field_label.hide()
        self.answer.clear()
        self.answer.hide()
        self.update_icloud_sms_button()
        self.provider_changed()

    def reset_login(self):
        if self.pending:
            return
        self.discard_login()
        self.profile = None
        self.provider.setEnabled(True)
        self.connected_profile_id = None
        self.editing_profile = None
        self.server_form.identifier = None
        self.server_form.existing_secret = False
        self.server_form.secret.clear()
        self.server_form.secret.setPlaceholderText('')
        self.onedrive_rclone = False
        if self.saved_dialog is not None:
            self.connection_title.setText('Neue Verbindung' if self.de else 'New connection')
            self.name.clear()
        self.clear_auth_step()
        self.restart_button.setVisible(not self.icloud_setup)
        self.status.clear()

    def setup_onedrive(self, *, use_rclone):
        from .public_oauth import native_client

        self.reset_login()
        self.provider.setCurrentIndex(self.provider.findData('onedrive'))
        self.onedrive_rclone = use_rclone
        with QSignalBlocker(self.microsoft_device_code), QSignalBlocker(self.google_custom):
            self.microsoft_device_code.setChecked(not use_rclone)
            self.google_custom.setChecked(not use_rclone and native_client('onedrive') is None)
        self.google_client_id.clear()
        self.google_client_secret.clear()
        self.provider_changed()
        if not use_rclone:
            QTimer.singleShot(0, self.reveal_device_code_form)

    def reveal_device_code_form(self):
        if (not self.isVisible() or self.pending or self.state
                or not self.microsoft_device_code.isChecked()):
            return
        target = self.google_client_id if self.google_client_id.isVisible() else self.next_button
        target.setFocus()
        self.form_scroll.verticalScrollBar().setValue(self.help.y() - self.form_layout.spacing())

    def reload(self, select_id=None):
        current = self.saved.currentData()
        selected = select_id or (current or {}).get('id')
        self.saved.clear()
        for profile in self.main.online_profiles:
            self.saved.addItem(provider_icon(profile.get('kind')), profile['name'], profile)
            if profile['id'] == selected:
                self.saved.setCurrentIndex(self.saved.count() - 1)

    def work(self, callback, after, finished=None, *, signing_in=False, on_error=None):
        if self.pending:
            return
        from .ui import Task
        self.pending = True
        if self.icloud_setup or signing_in:
            self.restart_button.show()
        self.update_icloud_sms_button()
        self.cancel = threading.Event()
        self.hide_sign_in_browser()
        self.progress.show()
        self.next_button.setEnabled(False)
        self.open_button.setEnabled(False)
        self.provider.setEnabled(False)
        self.server_form.setEnabled(False)
        self.microsoft_device_code.setEnabled(False)
        self.answer.setEnabled(False)
        self.icloud_web_button.setEnabled(False)
        self.import_button.setEnabled(False)
        for field in (self.google_custom, self.google_client_id, self.google_client_secret, self.google_guide):
            field.setEnabled(False)
        self.status.setText('Bitte warten … / Please wait …')
        task = Task(callback)
        def done(value, error):
            if finished:
                finished()
            self.pending = False
            self.hide_sign_in_browser()
            self.progress.hide()
            self.next_button.setEnabled(True)
            self.open_button.setEnabled(True)
            self.provider.setEnabled(True)
            self.server_form.setEnabled(True)
            self.microsoft_device_code.setEnabled(True)
            self.answer.setEnabled(True)
            self.icloud_web_button.setEnabled(True)
            self.import_button.setEnabled(True)
            for field in (self.google_custom, self.google_client_id, self.google_client_secret, self.google_guide):
                field.setEnabled(True)
            if on_error is not None and (error or self.cancel.is_set()):
                on_error(error)
                return
            self.status.setText(str(error) if error else '')
            if signing_in and (error or self.cancel.is_set()):
                self.discard_login()
                self.clear_auth_step()
                if self.cancel.is_set():
                    self.status.setText('Abgebrochen / Cancelled')
                return
            expired = error and ('Authentication timed out' in str(error) or 'Sign-in timed out' in str(error))
            if error and self.profile and self.state and (self.profile['kind'] == 'iclouddrive' or expired):
                # Fatal backend sign-in failures cannot resume an advanced-option
                # state as though it were another password question.
                self.state = ''
                self.auth_option_name = ''
                self.auth_field_label.hide()
                self.answer.clear()
                self.answer.hide()
                self.provider_changed()
            self.update_icloud_sms_button()
            if not error:
                after(value)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def can_save_profiles(self, profiles):
        try:
            self.main.online_profiles_value(profiles)
        except (TypeError, ValueError):
            self.status.setText(
                'Gespeicherte Verbindungen sind beschädigt oder die Verbindungskennung ist mehrdeutig.'
                if self.de else 'Saved connections are damaged or the connection identity is ambiguous.')
            return False
        return True

    def next(self):
        if self.pending:
            return
        if self.login_ready:
            if self.login_verified:
                self.save_authenticated_profile()
            else:
                self.verify_login()
            return
        if not self.state and self.connected_profile_id:
            self.open_saved()
            return
        if self.state and self.profile and self.profile['kind'] == 'drive' and self.auth_option_name == 'config_shared_client_id':
            if self.answer.currentData() == 'false':
                # rclone asks for a client after No. Generic automatic defaults
                # would submit empty values and return to the same warning.
                self.discard_login()
                self.clear_auth_step()
                self.provider.setEnabled(True)
                self.google_custom.setChecked(True)
                self.provider_changed()
                self.status.setText('Google-Client-ID und Client-Secret eingeben. Die Anleitung oben erklärt die Einrichtung.' if self.de else
                                    'Enter your Google client ID and client secret. Use the guide above to set them up.')
                self.google_client_id.setFocus()
                return
        editing = getattr(self, 'editing_profile', None)
        if not self.state and editing and editing['kind'] not in server.SERVER_KINDS and self.provider.currentData() == editing['kind']:
            self.reconnect_saved()
            return
        if not self.state:
            kind = self.provider.currentData()
            if kind in server.SERVER_KINDS:
                self.connect_server()
                return
            if kind == 'ftp' and QMessageBox.question(self, 'FTP', 'FTP überträgt Zugangsdaten unverschlüsselt. Fortfahren? / FTP is unencrypted. Continue?') != QMessageBox.Yes:
                return
            name = self.name.text().strip()
            if not name:
                label = self.provider.currentText()
                existing = {row['name'].casefold() for row in self.main.online_profiles}
                name = label
                number = 2
                while name.casefold() in existing:
                    name = f'{label} ({number})'
                    number += 1
            self.profile = dict(id='oc_' + uuid.uuid4().hex, name=name, kind=kind)
            if not self.can_save_profiles([*self.main.online_profiles, self.profile]):
                return
            self.cloud_auth = kind in CLOUD_PROVIDERS
            arguments = ['config', 'create', self.profile['id'], 'ftp' if kind == 'ftps' else kind,
                         '--non-interactive']
            if kind not in BROWSER_PROVIDERS:
                arguments += ['--all']
            if kind == 'ftps':
                arguments += ['explicit_tls', 'true']
            if kind == 'sftp':
                arguments += ['known_hosts_file', str(Path.home() / '.ssh/known_hosts')]
            client_id = self.google_client_id.text().strip() if kind == 'drive' else ''
            client_secret = self.google_client_secret.text() if kind == 'drive' else ''
            if kind == 'drive' and self.google_custom.isChecked() and (not client_id or not client_secret):
                self.status.setText('Google-Client-ID und Client-Secret eingeben, bevor die Browser-Anmeldung startet.' if self.de else
                                    'Enter the Google client ID and client secret before starting browser sign-in.')
                return
            if kind == 'drive':
                from .public_oauth import select_client
                client_id, client_secret = select_client(client_id, client_secret)
            from .public_oauth import select_native
            try:
                if kind in ('onedrive', 'dropbox') and self.google_custom.isChecked() and not self.google_client_id.text().strip():
                    raise ValueError('Client-ID / App key eingeben / Enter the public application ID')
                shared_onedrive = kind == 'onedrive' and self.onedrive_rclone
                native = (select_native(kind, self.google_client_id.text().strip())
                          if kind in ('onedrive', 'dropbox') and not shared_onedrive else None)
            except ValueError as error:
                self.status.setText(str(error)); return
            use_device_code = os.name == 'nt' and kind == 'onedrive' and self.microsoft_device_code.isChecked()
            if use_device_code and native is None:
                self.google_custom.setChecked(True)
                self.google_client_id.setFocus()
                self.status.setText(
                    'Für den Microsoft-Gerätecode die Client-ID einer öffentlichen Microsoft-App eingeben.'
                    if self.de else 'Enter the client ID of a public Microsoft app to use a device code.')
                return
            self.native_authenticated = False
            self.google_client_secret.clear()
            if self.cloud_auth and not self.begin_login():
                return
            config = self.login_config
            def start():
                if self.cloud_auth:
                    rclone_runtime.ensure_cloud_backend(self.cancel)
                if native:
                    self.authorize_native(config, self.profile['id'], kind, native, use_device_code)
                    value = command_json(config, ['config', 'update', self.profile['id'], '--non-interactive'], self.cancel)
                    value['_oc_native_authenticated'] = True
                    return value
                if kind == 'drive' and (client_id or client_secret):
                    save_drive_client(config, self.profile['id'], client_id, client_secret)
                    return command_json(config, ['config', 'update', self.profile['id'], '--non-interactive'], self.cancel)
                return command_json(config, arguments, self.cancel)
            self.work(start, self.question, signing_in=self.cloud_auth)
            if self.cloud_auth:
                self.status.setText('Anmeldung wird vorbereitet; aktuelles Backend wird bei Bedarf geladen … / Preparing sign-in …')
        else:
            answer = (str(self.answer.currentData()) if self.answer.currentData() is not None and
                      self.answer.currentText() == self.answer.itemText(self.answer.currentIndex()) else self.answer.currentText())
            self.continue_auth(answer)

    def connect_server(self):
        kind = self.provider.currentData()
        try:
            section, extra = self.server_form.values(kind)
        except (ValueError, OSError) as error:
            self.status.setText(str(error))
            return
        if kind == 'ftp' and QMessageBox.question(self, 'FTP',
                'FTP sendet Passwort und Dateien unverschlüsselt. Besser SFTP oder FTPS verwenden. Trotzdem verbinden? / FTP is unencrypted. Continue?',
                QMessageBox.Yes | QMessageBox.No, QMessageBox.No) != QMessageBox.Yes:
            return
        default_name = urlsplit(section['url']).hostname if kind == 'webdav' else section['user'] + '@' + section['host']
        profile = dict(id=self.server_form.identifier or 'oc_' + uuid.uuid4().hex,
                       name=self.name.text().strip() or default_name, kind=kind, **extra)
        profiles = [row for row in self.main.online_profiles if row['id'] != profile['id']] + [profile]
        if not self.can_save_profiles(profiles):
            return
        if kind == 'webdav':
            try:
                duplicate = server.duplicate_webdav_profile(self.config, self.main.online_profiles, profile['id'], section)
            except (OSError, ValueError, configparser.Error):
                self.status.setText('Gespeicherte WebDAV-Verbindungen konnten nicht geprüft werden.' if self.de else
                                    'Could not check saved WebDAV connections.')
                return
            if duplicate:
                self.status.setText(('Diese WebDAV-Adresse ist für diesen Benutzer bereits gespeichert. Öffne den vorhandenen Ort.'
                                     if self.de else 'This WebDAV address is already saved for this user. Open the existing location.'))
                return
        if remote_location(mount_path(self.main.state_dir, profile['id'])):
            self.status.setText('Vor Änderungen an der Anmeldung bitte Trennen wählen / Disconnect before editing login')
            return
        secret = self.server_form.secret.text()
        existing_secret = self.server_form.existing_secret
        if any(c in secret for c in '\r\n\x00'):
            self.status.setText('Passwort/Passphrase darf keinen Zeilenumbruch enthalten / Credentials cannot contain newlines')
            return
        remember = self.server_form.remember.isChecked() and extra['auth_mode'] != 'agent'
        use_existing = not secret and existing_secret and self.server_form.loaded_mode == extra['auth_mode']
        if kind == 'webdav':
            use_existing = use_existing and self.server_form.matches_webdav_login(section['url'], section['user'])
            remember = remember and bool(section['user'])
            if not secret and existing_secret and section['user'] and not use_existing:
                self.status.setText('Passwort für diese WebDAV-Adresse und diesen Benutzer eingeben.' if self.de else
                                    'Enter the password for this WebDAV address and user.')
                return
            try:
                server.check_webdav_credentials(section['user'], secret or ('saved' if use_existing else ''))
            except ValueError as error:
                self.status.setText(str(error))
                return
        if extra['secret_required'] and not secret and not use_existing:
            self.status.setText('Passwort/Passphrase eingeben / Enter password or passphrase')
            return
        def save_and_open():
            def save():
                if self.cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                password = server.keyring(self.main.state_dir, profile['id'], 'lookup') if use_existing else secret
                if password is None and extra['auth_mode'] != 'agent':
                    raise RuntimeError('Passwort/Passphrase erneut eingeben / Enter credentials again')
                if os.name == 'nt' and kind == 'sftp' and extra['auth_mode'] == 'password':
                    server.verify_sftp_password(self.main.state_dir, profile, section, password, self.cancel)
                if kind == 'webdav':
                    server.verify_webdav(self.main.state_dir, profile, section, password, self.cancel)
                if remember:
                    server.keyring(self.main.state_dir, profile['id'], 'store', password)
                elif existing_secret:
                    server.keyring(self.main.state_dir, profile['id'], 'clear')
                if self.cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                server.write_config(self.config, profile['id'], section)
                profile['remember_secret'] = remember
                return password
            def saved(password):
                self.server_form.secret.clear()
                if not hasattr(self.main, 'server_secrets'):
                    self.main.server_secrets = {}
                self.main.server_secrets[profile['id']] = password
                self.main.save_online_profiles(profiles)
                self.reload()
                self.saved.setCurrentIndex(self.saved.findData(profile))
                self.server_form.identifier = profile['id']
                self.server_form.existing_secret = remember
                self.server_form.loaded_mode = profile['auth_mode']
                self.server_form.loaded_endpoint = (section.get('url'), section['user'])
                self.server_form.update_password_hint()
                pane = self.main.active
                self.mount_saved(profile, lambda path: (self.main.connection_opened(path, pane),
                                                         self.status.setText('Verbunden: ' + profile['name'])))
            self.work(save, saved)
        if kind != 'sftp':
            save_and_open()
            return
        def check():
            fingerprints, keys = ssh_fingerprints(section['host'], section['port'])
            status = server.hostkey_status(Path.home() / '.ssh/known_hosts', keys)
            return status, fingerprints, keys
        def checked(value):
            status, fingerprints, keys = value
            if self.cancel.is_set():
                return
            if status == 'known':
                save_and_open()
                return
            message = (f"Server: {section['host']}:{section['port']}\n\n" + fingerprints +
                       '\nFingerabdruck unabhängig beim Serverbetreiber vergleichen. Nur bei Übereinstimmung vertrauen. / Verify with the server administrator. Trust this server?')
            if QMessageBox.question(self, 'SSH – Serveridentität', message,
                                   QMessageBox.Yes | QMessageBox.No, QMessageBox.No) == QMessageBox.Yes:
                self.work(lambda: save_hostkeys(Path.home() / '.ssh/known_hosts', keys), lambda _: save_and_open())
            else:
                self.status.setText('Verbindung abgebrochen; Server nicht vertraut / Server not trusted')
        self.work(check, checked)

    def continue_auth(self, answer, *, state=None):
        if self.pending:
            return
        if self.profile['kind'] == 'onedrive' and self.auth_option_name == 'config_driveid' and not answer.strip():
            self.status.setText('Wähle ein OneDrive-Laufwerk.' if self.de else 'Choose a OneDrive drive.')
            self.answer.setFocus()
            return
        if self.profile['kind'] == 'iclouddrive':
            if self.icloud_rate_limit_until is not None and time.monotonic() < self.icloud_rate_limit_until:
                return
            field = self.auth_option_name
            if field in ('apple_id', 'config_2fa', 'config_2fa_sms', 'config_2fa_phone'):
                answer = answer.strip()
            missing = not answer and not (field == 'password' and getattr(self, 'password_default', ''))
            if missing and field in ('apple_id', 'password', 'config_2fa', 'config_2fa_sms'):
                labels = {'apple_id': ('Apple-ID', 'Apple ID'), 'password': ('reguläres Apple-Passwort', 'regular Apple password'),
                          'config_2fa': ('Bestätigungscode oder sms', 'verification code or sms'),
                          'config_2fa_sms': ('SMS-Bestätigungscode', 'SMS verification code')}
                self.status.setText('Bitte ' + labels[field][0] + ' eingeben.' if self.de else 'Enter ' + labels[field][1] + '.')
                self.answer.setFocus()
                return
        arguments = ['config', 'update', self.profile['id'], '--continue', '--non-interactive', '--state', self.state if state is None else state]
        if self.profile['kind'] not in BROWSER_PROVIDERS:
            arguments += ['--all']
        password_result = getattr(self, 'answer_is_password', False)
        if password_result and not answer and getattr(self, 'password_default', ''):
            answer = self.password_default
            password_result = False  # Reuse the existing stored value verbatim.
        if self.answer.lineEdit():
            self.answer.lineEdit().clear()
        def authenticate():
            cancel = self.cancel
            return command_json(self.login_config, arguments, cancel, result=answer, timeout=600,
                                browser_callback=lambda url: self.browser_requested.emit(cancel, url),
                                password_result=password_result)
        self.work(authenticate, self.question, signing_in=self.login_directory is not None)
        if self.profile['kind'] in BROWSER_PROVIDERS and answer == 'true':
            self.status.setText('Bitte im Browser anmelden. Das Fenster bleibt währenddessen geöffnet. / Sign in in your browser.')

    def update_icloud_sms_button(self):
        available = bool(self.profile and self.profile['kind'] == 'iclouddrive' and (
            self.auth_option_name == 'config_2fa' and self.state == '2fa_do' or
            self.auth_option_name == 'config_2fa_sms' and re.fullmatch(r'2fa_sms_\d+_(sms|voice)', self.state)))
        self.icloud_sms_button.setVisible(available)
        remaining = max(0, 30 - int(time.monotonic() - self.icloud_sms_requested_at)) if self.icloud_sms_requested_at is not None else 0
        caption = ('SMS-Code erneut senden' if self.de else 'Resend SMS code') if self.auth_option_name == 'config_2fa_sms' else ('SMS-Code anfordern' if self.de else 'Request SMS code')
        self.icloud_sms_button.setText(caption + (f' ({remaining} s)' if remaining else ''))
        rate_limit = self.icloud_rate_limit_until
        wait_for_service = rate_limit is not None and time.monotonic() < rate_limit
        if rate_limit is not None:
            self.next_button.setEnabled(not self.pending and not wait_for_service)
            if not wait_for_service:
                self.icloud_rate_limit_until = None
        self.icloud_sms_button.setEnabled(available and not self.pending and not remaining and not wait_for_service)
        if (available and remaining) or wait_for_service:
            if not self.icloud_sms_timer.isActive():
                self.icloud_sms_timer.start()
        else:
            self.icloud_sms_timer.stop()

    def request_icloud_sms(self):
        self.update_icloud_sms_button()
        if not self.icloud_sms_button.isEnabled():
            return
        self.icloud_sms_requested_at = time.monotonic()
        # rclone 1.75.2 preserves _auth_session through both code questions.
        # Its 2fa_do + sms branch requests a code without a new SRP/password
        # login. Never send "sms" to 2fa_sms_* (that branch validates a code).
        self.continue_auth('sms', state='2fa_do')
        self.update_icloud_sms_button()

    def authorize_native(self, config, identifier, kind, native, use_device_code):
        cancel = self.cancel
        options = {}
        if use_device_code:
            options = {'device_callback': lambda url, code: self.device_code_requested.emit(cancel, url, code),
                       'german': self.de}
        native_login(config, identifier, kind, native, cancel, lambda url: self.browser_requested.emit(cancel, url), **options)

    def hide_sign_in_browser(self):
        self.browser_url = None
        self.device_user_code = None
        self.browser_button.setText('Anmeldebrowser nach vorne holen' if self.de else 'Show sign-in browser')
        self.browser_button.hide()
        self.copy_browser_button.hide()

    @Slot(object, str, str)
    def device_code_ready(self, cancel, url, code):
        if cancel is self.cancel and self.pending and not cancel.is_set():
            self.device_user_code = code
            self.browser_url = url
            self.browser_button.setText('Code kopieren und Browser öffnen' if self.de else 'Copy code and open browser')
            self.browser_button.show()
            self.status.setText(self.device_code_message())

    def device_code_message(self):
        code = self.device_user_code
        return (f'Microsoft-Anmeldecode: {code}. Im Browser mit Strg+V einfügen und den Zugriff bestätigen.'
                if self.de else f'Microsoft sign-in code: {code}. Paste it in the browser with Ctrl+V and confirm access.')

    @Slot(object, str)
    def browser_ready(self, cancel, url):
        if cancel is self.cancel and self.pending and not cancel.is_set():
            self.browser_url = url
            self.browser_button.show()
            self.open_browser()

    def open_browser(self):
        if not self.pending or self.cancel.is_set() or not self.browser_url:
            return
        if self.device_user_code:
            QApplication.clipboard().setText(self.device_user_code)
            self.browser_button.setText('Code erneut kopieren und Browser öffnen' if self.de else 'Copy code and reopen browser')
        opened = self.open_browser_url(self.browser_url)
        # Windows can accept the handoff without showing a browser window.
        google_handoff = os.name == 'nt' and self.provider.currentData() == 'drive'
        self.copy_browser_button.setVisible(not opened or google_handoff)
        if not opened:
            message = self.browser_open_failure()
            if self.device_user_code:
                message = self.device_code_message() + '\n' + message
            self.status.setText(message)
        elif self.device_user_code:
            self.status.setText(self.device_code_message())
        elif google_handoff:
            self.status.setText(
                'Google Drive: Anmeldung im Browser abschließen. Bei einer Google-Warnung zur '
                'App-Prüfung abbrechen und die Freigabe abwarten.' if self.de else
                'Google Drive: Finish signing in in your browser. If Google warns that the app '
                'is unverified, cancel and wait for approval.')

    def copy_browser(self):
        if self.pending and not self.cancel.is_set() and self.browser_url:
            QApplication.clipboard().setText(self.browser_url)
            message = ('Anmeldelink kopiert. Öffne ihn im Browser.' if self.de else
                       'Sign-in link copied. Open it in your browser.')
            if self.device_user_code:
                message = self.device_code_message() + '\n' + message
            self.status.setText(message)

    def cancel_online_login(self):
        if self.icloud_setup and not self.pending:
            self.reject()
            return
        self.cancel.set()
        if self.login_directory and not self.pending:
            self.discard_login()
            self.clear_auth_step()
            self.status.setText('Abgebrochen / Cancelled')
        self.hide_sign_in_browser()

    def open_icloud_web(self):
        if self.pending or self.provider.currentData() != 'iclouddrive':
            return
        if self.open_browser_url('https://www.icloud.com/iclouddrive/'):
            message = 'iCloud-Webansicht geöffnet.' if self.de else 'iCloud web view opened.'
        else:
            message = self.browser_open_failure()
        self.icloud_web_feedback.setText(message)
        self.icloud_web_feedback.show()

    def open_browser_url(self, url):
        # Qt requests an XDG activation token from the focused Wayland window.
        # Restore host libraries for the desktop launcher in packaged builds.
        keys = ('LD_LIBRARY_PATH', 'QT_PLUGIN_PATH', 'QT_QPA_PLATFORM_PLUGIN_PATH')
        previous = {key: os.environ.get(key) for key in keys}
        env = host_environment()
        try:
            for key in keys:
                if key in env:
                    os.environ[key] = env[key]
                else:
                    os.environ.pop(key, None)
            opened = QDesktopServices.openUrl(QUrl(url))
        finally:
            for key, value in previous.items():
                if value is None:
                    os.environ.pop(key, None)
                else:
                    os.environ[key] = value
        return opened

    def browser_open_failure(self):
        return ('Browser konnte nicht geöffnet werden. Bitte Standardbrowser prüfen und erneut versuchen.' if self.de else
                'Could not open browser. Check your default browser and try again.')

    def google_mode_changed(self, checked):
        if not checked:
            self.google_client_id.clear()
            self.google_client_secret.clear()
        self.provider_changed()

    def open_oauth_guide(self):
        urls = {'drive': 'https://rclone.org/drive/#making-your-own-client-id',
                'onedrive': 'https://learn.microsoft.com/en-us/entra/identity-platform/scenario-desktop-app-configuration',
                'dropbox': 'https://developers.dropbox.com/oauth-guide'}
        if self.provider.currentData() in urls:
            QDesktopServices.openUrl(QUrl(urls[self.provider.currentData()]))

    def import_cloud_configuration(self):
        kind = self.provider.currentData()
        if self.pending or self.state or self.login_ready or kind not in CLOUD_PROVIDERS:
            return
        if not self.can_save_profiles(self.main.online_profiles):
            return
        dialog = QDialog(self)
        dialog.setWindowTitle(self.import_button.text().rstrip(' …'))
        dialog.resize(600, 240)
        form = QFormLayout(dialog)
        hint = QLabel('OpenCommander prüft den Ordner und übernimmt das gewählte Profil in die private App-Konfiguration. '
                      'Die ausgewählte Datei bleibt unverändert.' if self.de else
                      'OpenCommander checks the folder and copies the selected profile into its private configuration. '
                      'The selected file stays unchanged.')
        hint.setWordWrap(True)
        form.addRow(hint)
        name = QLineEdit(self.name.text().strip() or self.provider.currentText())
        remote = QLineEdit()
        path = QLineEdit()
        folder = QLineEdit()
        name.setObjectName('cloudImportName')
        path.setObjectName('cloudImportPath')
        remote.setObjectName('cloudImportRemote')
        folder.setObjectName('cloudImportFolder')
        folder.setPlaceholderText('Leer für den obersten Ordner' if self.de else 'Leave empty for the top-level folder')
        file_row = QHBoxLayout()
        file_row.addWidget(path)
        browse = QPushButton('Auswählen …' if self.de else 'Browse …')
        browse.setAutoDefault(False)
        file_row.addWidget(browse)
        def choose_file():
            selected, _ = QFileDialog.getOpenFileName(dialog, dialog.windowTitle(), path.text(),
                'rclone (*.conf);;Alle Dateien (*)' if self.de else 'rclone (*.conf);;All files (*)')
            if selected:
                path.setText(selected)
                remote.setFocus()
        browse.clicked.connect(choose_file)
        form.addRow('Anzeigename' if self.de else 'Display name', name)
        file_label = QLabel('Konfigurationsdatei' if self.de else 'Configuration file')
        file_label.setBuddy(path)
        form.addRow(file_label, file_row)
        form.addRow('rclone-Profilname' if self.de else 'rclone remote name', remote)
        form.addRow('Cloud-Ordner' if self.de else 'Cloud folder', folder)
        validation = QLabel()
        validation.setWordWrap(True)
        validation.setTextFormat(Qt.PlainText)
        form.addRow(validation)
        buttons = QDialogButtonBox()
        submit = buttons.addButton('Prüfen und speichern' if self.de else 'Test and save', QDialogButtonBox.AcceptRole)
        buttons.addButton('Abbrechen' if self.de else 'Cancel', QDialogButtonBox.RejectRole)
        buttons.rejected.connect(dialog.reject)
        form.addRow(buttons)
        def accept():
            identifier = remote.text().strip()
            root = folder.text().strip()
            if (not name.text().strip() or not Path(path.text().strip()).is_absolute()
                    or not identifier or identifier.startswith('-') or re.search(r'[:/\\\x00]', identifier)
                    or re.search(r'[\\\x00]', root)
                    or (root and any(part in ('', '.', '..') for part in root.split('/')))):
                validation.setText('Anzeigename, vollständigen Dateipfad und rclone-Profilnamen eingeben. '
                                   'Einen relativen Cloud-Ordner wie Ordner/Unterordner verwenden.' if self.de else
                                   'Enter a display name, an absolute file path and a rclone remote name. '
                                   'Use a relative cloud folder such as Folder/Subfolder.')
                return
            dialog.accept()
        submit.clicked.connect(accept)
        path.setFocus()
        if dialog.exec() != QDialog.Accepted:
            return
        profile = dict(id='oc_' + uuid.uuid4().hex, name=name.text().strip(), kind=kind,
                       remote_directory=folder.text().strip())
        source = Path(path.text().strip())
        selected_remote = remote.text().strip()
        pane = self.main.active
        def verified(section):
            if self.cancel.is_set() or self.main.closing:
                self.status.setText('Abgebrochen / Cancelled')
                return
            profiles = [*self.main.online_profiles, profile]
            if not self.can_save_profiles(profiles):
                return
            try:
                server.write_config(self.config, profile['id'], section)
            except (OSError, ValueError, configparser.Error):
                self.status.setText('Private Konfiguration konnte nicht gespeichert werden. / Cannot save private configuration.')
                return
            self.main.save_online_profiles(profiles)
            self.reload(select_id=profile['id'])
            self.connected_profile_id = profile['id']
            self.next_button.setText('Gespeicherten Ort öffnen' if self.de else 'Open saved location')
            def opened(location):
                self.main.connection_opened(location, pane)
                self.status.setText(('Verbunden und gespeichert: ' if self.de else 'Connected and saved: ') + profile['name'])
            self.mount_saved(profile, opened)
        self.work(lambda: verify_imported_cloud_profile(self.config, profile, source, selected_remote, self.cancel), verified)

    def provider_changed(self, *args):
        if self.state or self.pending:
            return
        self.connected_profile_id = None
        kind = self.provider.currentData()
        self.note.setVisible(not self.icloud_setup)
        self.safety_note.setVisible(not self.icloud_setup)
        self.icloud_web_button.setVisible(kind == 'iclouddrive')
        self.icloud_web_hint.setVisible(kind == 'iclouddrive')
        if self.icloud_setup:
            self.icloud_web_hint.setText('Die Website richtet keine Dateiverbindung ein.' if self.de else
                                         'The website does not set up a file connection.')
        else:
            self.icloud_web_hint.setText('Webansicht: iCloud.com richtet keine Dateiverbindung in OpenCommander ein. '
                                         'Verwende dafür unten „Mit Apple-ID verbinden“.' if self.de else
                                         'Web view: iCloud.com does not set up a file connection in OpenCommander. '
                                         'Use “Connect with Apple ID” below for that.')
        self.icloud_web_feedback.clear()
        self.icloud_web_feedback.hide()
        self.import_button.setVisible(os.name == 'nt' and kind in CLOUD_PROVIDERS)
        if getattr(self, '_client_provider', kind) != kind:
            self.onedrive_rclone = False
            with QSignalBlocker(self.microsoft_device_code):
                self.microsoft_device_code.setChecked(False)
            self.google_client_id.clear()
            self.google_client_secret.clear()
            self.google_custom.blockSignals(True)
            self.google_custom.setChecked(False)
            self.google_custom.blockSignals(False)
        self._client_provider = kind
        shared_onedrive = kind == 'onedrive' and self.onedrive_rclone
        device_available = os.name == 'nt' and kind == 'onedrive' and not shared_onedrive
        device_mode = device_available and self.microsoft_device_code.isChecked()
        self.microsoft_device_code.setVisible(device_available)
        help_index = self.form_layout.indexOf(self.help)
        if device_mode and help_index > self.form_layout.indexOf(self.google_custom):
            self.form_layout.removeWidget(self.help)
            self.form_layout.insertWidget(self.form_layout.indexOf(self.google_custom), self.help)
        elif not device_mode and help_index != self.form_layout.count() - 1:
            self.form_layout.removeWidget(self.help)
            self.form_layout.addWidget(self.help)
        from .public_oauth import bundled_client, native_client
        public_google = bundled_client() is not None if kind == 'drive' else native_client(kind) is not None
        oauth_kind = kind in ('drive', 'onedrive', 'dropbox') and not shared_onedrive
        brand = {'drive': 'Google', 'onedrive': 'Microsoft', 'dropbox': 'Dropbox'}.get(kind, '')
        self.google_custom.setText(('Eigene Anwendung verwenden (optional)' if self.de else 'Use your own application (optional)'))
        self.google_custom.setVisible(oauth_kind)
        expert = oauth_kind and (self.google_custom.isChecked() or (kind == 'drive' and not public_google))
        self.google_client_id.setVisible(expert)
        self.google_client_secret.setVisible(expert and kind == 'drive')
        self.google_guide.setVisible(expert)
        self.google_client_id.setPlaceholderText(f'{brand} – Client-ID / App key')
        self.google_guide.setText(('Eigene Anmeldung einrichten: Anleitung' if self.de else 'Set up your own sign-in: guide'))
        self.trust_button.hide()
        self.server_form.setVisible(kind in server.SERVER_KINDS)
        self.server_form.protocol_changed(kind)
        if kind in ('onedrive', 'drive', 'dropbox'):
            brand = {'onedrive': 'Microsoft', 'drive': 'Google', 'dropbox': 'Dropbox'}[kind]
            self.next_button.setText(f'Mit {brand} im Browser anmelden' if self.de else f'Sign in with {brand} in browser')
            self.help.setText((f'1. Anzeigename eingeben und Anmeldung starten.\n2. Im Browser bei {brand} anmelden und Zugriff erlauben.\n'
                               '3. Falls gefragt, das gewünschte Laufwerk auswählen und bestätigen.\n'
                               'Die Verbindung wird gespeichert und automatisch geöffnet. Nach einem Neustart links auf den gespeicherten Namen klicken. '
                               'Direkter Online-Zugriff; Ordnerlisten kurz zwischengespeichert (5 Sekunden). Strg+R aktualisiert die Ansicht.') if self.de else
                              (f'1. Enter a display name and start sign-in.\n2. Sign in to {brand} in your browser and allow access.\n'
                               '3. Select and confirm your drive if asked.\n'
                               'The connection is saved and opened automatically. After restarting, click its saved name on the left. '
                               'Direct online access; directory lists cached briefly (5 seconds). Ctrl+R refreshes the view.'))
            if shared_onedrive:
                self.next_button.setText('OneDrive über rclone verbinden' if self.de else 'Connect OneDrive using rclone')
                self.help.setText('Bei Microsoft im Browser anmelden. Diese Verbindung verwendet die rclone-Anwendung.'
                                  if self.de else 'Sign in to Microsoft in your browser. This connection uses the rclone application.')
            elif public_google:
                self.help.setText(self.help.text() + (f'\nDie {brand}-Anwendung von OpenCommander ist bereits eingerichtet. Du meldest dich mit deinem eigenen Konto an; Dateien und Zugriffsrechte bleiben bei deinem Konto.' if self.de else
                    f'\nOpenCommander’s {brand} application is configured. Sign in with your own account; your files and permissions belong to your account.'))
            elif kind == 'drive':
                self.help.setText(self.help.text() + ('\nGoogle: Für dauerhaften Zugriff eine eigene OAuth-Anwendung vom Typ Desktop-App einrichten (Anleitung oben). Die gemeinsam genutzte rclone-Anwendung hat geteilte Abfragelimits und wird 2026 eingestellt. Client-ID und Secret bleiben im privaten Profil; anschließend im Browser anmelden.' if self.de else
                    '\nGoogle: For continued access, create your own Desktop app OAuth client (guide above). The shared rclone app has shared rate limits and is being retired in 2026. Client ID and secret stay in the private profile; then sign in using your browser.'))
            elif self.google_custom.isChecked():
                self.help.setText(self.help.text() + ('\nNur die öffentliche Desktop-Client-ID / den App-Key eingeben. Die Anmeldung verwendet PKCE; kein Server-Secret erforderlich. Rückleitungsadresse: http://localhost:53682/.' if self.de else
                    '\nEnter only the public desktop client ID / app key. Sign-in uses PKCE without a server secret. Redirect URI: http://localhost:53682/.'))
            else:
                self.help.setText(self.help.text() + ('\nDieses Paket verwendet derzeit die gemeinsame rclone-Anwendung. Die eigene OpenCommander-Registrierung ist noch nicht eingebettet.' if self.de else
                    '\nThis package currently uses the shared rclone application. OpenCommander’s own registration has not yet been bundled.'))
            if device_mode:
                self.next_button.setText('Microsoft-Anmeldecode anfordern' if self.de else 'Request Microsoft sign-in code')
                instructions = ('Code anfordern, Microsoft im Browser öffnen und den Code eingeben.' if self.de else
                                'Request a code, open Microsoft in the browser and enter it.')
                if expert:
                    instructions = ('Client-ID einer Microsoft-App mit öffentlichen Clientflows eingeben. ' if self.de else
                                    'Enter the client ID of a Microsoft app with public client flows enabled. ') + instructions
                self.help.setText(instructions)
        elif kind == 'webdav':
            self.next_button.setText('Verbinden und öffnen' if self.de else 'Connect and open')
            self.help.setText('HTTPS-Adresse und WebDAV-Zugangsdaten eingeben. Für pCloud Europa die pCloud-E-Mail '
                              'und das Passwort verwenden. Für Gastzugriff beide Anmeldefelder leer lassen.' if self.de else
                              'Enter the HTTPS address and WebDAV credentials. For pCloud Europe, use your pCloud '
                              'email address and password. Leave both sign-in fields empty for guest access.')
        elif kind == 'pcloud':
            self.next_button.setText('Mit pCloud im Browser anmelden' if self.de else 'Sign in with pCloud in browser')
            self.help.setText('Melde dich im Browser bei pCloud an und erlaube den Dateizugriff. '
                              'Die Verbindung wird anschliessend gespeichert und geöffnet.' if self.de else
                              'Sign in to pCloud in your browser and allow file access. '
                              'OpenCommander then saves and opens the connection.')
        elif kind == 'iclouddrive':
            self.next_button.setText('Mit Apple-ID verbinden' if self.de else 'Connect with Apple ID')
            if self.icloud_setup:
                self.help.setText(
                    'Melde dich mit deiner Apple-ID und dem regulären Passwort an. App-spezifische Passwörter '
                    'funktionieren nicht. Erlaube auf deinem Apple-Gerät den Webzugriff auf iCloud-Daten und '
                    'bestätige die Anmeldung per Gerätecode oder SMS. OpenCommander speichert die Verbindung '
                    'im privaten lokalen Profil.' if self.de else
                    'Sign in with your Apple ID and regular password. App-specific passwords do not work. '
                    'Allow web access to iCloud data on your Apple device and confirm the sign-in with a device '
                    'code or SMS. OpenCommander saves the connection in its private local profile.')
                return
            self.help.setText('1. Auf dem iPhone: Einstellungen → Apple Account → iCloud → „Auf iCloud-Daten im Internet zugreifen“ aktivieren.\n'
                              '2. Hier deine Apple-ID und dein reguläres Apple-Passwort eingeben. App-spezifische Passwörter funktionieren nicht.\n'
                              '3. Anmeldung auf deinem Apple-Gerät bestätigen und den Code hier eingeben. Alternativ „SMS-Code anfordern“ wählen. Ein SMS-Code kann erneut angefordert werden.\n'
                              '4. Verbindung abschließen; nach einem Neustart den gespeicherten Ort links öffnen.\n'
                              'iCloud verwendet diesen Assistenten statt einer Browseranmeldung. Apple kann nach Ablauf der Sitzung erneut einen Code verlangen. '
                              'Jeder Benutzer verbindet sein eigenes Konto; Zugangsdaten bleiben im privaten lokalen Profil.' if self.de else
                              '1. On iPhone: Settings → Apple Account → iCloud → enable “Access iCloud Data on the Web”.\n'
                              '2. Enter your Apple ID and regular Apple password here. App-specific passwords do not work.\n'
                              '3. Approve on your Apple device and enter its code here. Alternatively choose “Request SMS code”. You can request another SMS code.\n'
                              '4. Complete setup; after restarting, open the saved location on the left.\n'
                              'iCloud uses this assistant instead of browser sign-in. Apple may request another code after session expiry. '
                              'Each user connects their own account; credentials stay in the private local profile.')
        else:
            self.next_button.setText('Verbinden und öffnen' if self.de else 'Connect and open')
            key_help_de = ('Verschlüsselte OpenSSH-Schlüssel werden beim Verbinden mit der Passphrase entsperrt. '
                           if os.name == 'nt' else
                           'Verschlüsselte OpenSSH-Schlüssel werden für eine Stunde im bestehenden SSH-Agent entsperrt. ')
            key_help_en = ('Connecting with an encrypted OpenSSH key unlocks the key with its passphrase. '
                           if os.name == 'nt' else
                           'Encrypted OpenSSH keys are unlocked in your existing SSH agent for one hour. ')
            self.help.setText('Server, Benutzer und Anmeldung eingeben. SFTP ist verschlüsselt und unterstützt Passwort, SSH-Key und SSH-Agent. '
                              f'{key_help_de}'
                              'FTPS prüft TLS-Zertifikate; FTP ist unverschlüsselt. Reine SCP-Server ohne SFTP werden nicht unterstützt. '
                              'Die Verbindung bleibt gespeichert; ohne Schlüsselbund wird die Anmeldung nach Neustart erneut abgefragt.' if self.de else
                              'Enter server, user and credentials. SFTP supports password, private key or SSH agent. '
                              f'{key_help_en}'
                              'FTPS validates TLS certificates; FTP is unencrypted. SCP-only servers are unsupported. '
                              'Connections are saved; credentials are requested again after restarting unless saved in the keyring.')
        if kind == 'drive' and os.name == 'nt':
            guidance = ('Wenn Google die App als nicht verifiziert anzeigt oder die Anmeldung blockiert, beende die Anmeldung im Browser. '
                        'Verwende die Anleitung zur Einrichtung eines eigenen Desktop-Clients, sofern du einen hast.'
                        if self.de else 'If Google reports an unverified app or blocks sign-in, exit the sign-in in your browser. '
                        'Use the setup guide if you have your own Desktop OAuth client.')
            self.help.setText(self.help.text() + '\n' + guidance)
        if self.saved_dialog is not None and kind in CLOUD_PROVIDERS:
            if any(profile['kind'] == kind for profile in self.main.online_profiles):
                from .cloud_properties import PROVIDERS as CLOUD_NAMES
                provider = CLOUD_NAMES[kind]
                self.next_button.setText(f'Weiteres {provider}-Konto anmelden' if self.de
                                         else f'Add another {provider} account')

    def question(self, value):
        from .cloud_config import (browser_login_error, icloud_credentials_rejected, icloud_rate_limited,
                                   icloud_service_unavailable, icloud_session_expired, icloud_web_approval_required,
                                   login_error)

        if value.get('_oc_native_authenticated'):
            self.native_authenticated = True
        kind = self.profile['kind']
        error = value.get('Error')
        icloud_error = str(error).casefold() if error and kind == 'iclouddrive' else ''
        restart_icloud = icloud_error and (icloud_session_expired(icloud_error)
                                         or icloud_web_approval_required(icloud_error)
                                         or icloud_credentials_rejected(icloud_error))
        if error and (restart_icloud or not value.get('State') or not value.get('Option')):
            if kind in ('drive', 'iclouddrive'):
                message = login_error(kind, error)
            else:
                message = browser_login_error(error) if kind in BROWSER_PROVIDERS else None
                message = message or ('Anmeldung nicht abgeschlossen. „Neue Anmeldung beginnen“ wählen und den neuen Browser-Tab verwenden. '
                                      '/ Start a new sign-in and use the new browser tab.')
            self.status.setText(message)
            if self.profile['kind'] in CLOUD_PROVIDERS:
                self.discard_login()
                self.clear_auth_step()
            self.provider.setEnabled(not bool(self.state))
            return
        if self.profile['kind'] == 'pcloud' and not value.get('State'):
            from .cloud_config import CloudSetupError, validate
            try:
                validate(self.login_config, self.profile['id'])
            except CloudSetupError as error:
                self.question({'Error': str(error)})
                return
        self.state = value.get('State', '')
        self.provider.setEnabled(not bool(self.state))
        if not self.state:
            if os.name == 'nt' and self.cloud_auth and self.login_directory:
                self.login_ready = True
                self.clear_auth_step()
                self.verify_login(retry_project_quota=True)
            else:
                self.save_authenticated_profile()
            return
        option = value.get('Option') or {}
        self.auth_option_name = option.get('Name', '')
        self.update_icloud_sms_button()
        # Each question owns its password semantics, including automatic answers.
        # A new login must not inherit the previous password question's flag.
        self.answer_is_password = bool(option.get('IsPassword'))
        self.password_default = ''
        auto = automatic_auth_answer(self.profile['kind'], option) if self.cloud_auth and not value.get('Error') else None
        if option.get('Name') == 'config_refresh_token' and getattr(self, 'native_authenticated', False) and not value.get('Error'):
            auto = 'false'  # The PKCE flow just obtained this token; do not authenticate twice.
        if self.profile['kind'] == 'onedrive' and option.get('Name') == 'config_type' and getattr(self, 'native_authenticated', False) and not value.get('Error'):
            auto = 'onedrive'  # Personal/business files; no broad SharePoint site search scope.
        if auto is not None:
            self.continue_auth(auto)
            return
        self.answer.show()
        labels = {'apple_id': ('Apple-ID', 'Apple ID'),
                  'password': ('Reguläres Apple-Passwort', 'Regular Apple password'),
                  'config_2fa': ('Apple-Bestätigungscode', 'Apple verification code'),
                  'config_2fa_sms': ('SMS-Bestätigungscode', 'SMS verification code'),
                  'config_2fa_phone': ('Telefonnummer für den SMS-Code', 'Phone number for SMS code')}
        label = labels.get(self.auth_option_name) if self.profile['kind'] == 'iclouddrive' else None
        self.auth_field_label.setVisible(label is not None)
        field_name = label[0 if self.de else 1] if label else ''
        self.auth_field_label.setText(field_name)
        self.answer.setAccessibleName(field_name)
        self.help.setText(option.get('Help', option.get('Name', '')))
        if self.de and self.profile['kind'] == 'iclouddrive':
            prompts = {'apple_id': 'Apple-ID (E-Mail-Adresse)',
                       'config_2fa': 'Bestätige die Anmeldung auf deinem Apple-Gerät und gib den dort angezeigten Code ein. Kein Code erhalten? „SMS-Code anfordern“ wählen.',
                       'config_2fa_sms': 'Gib den zuletzt erhaltenen SMS-Code ein. Kein Code erhalten? Nach der kurzen Wartezeit „SMS-Code erneut senden“ wählen. Bei mehreren hinterlegten Telefonnummern wirst du erneut nach der Nummer gefragt.',
                       'config_2fa_phone': 'Wähle eine bei deinem Apple Account hinterlegte Telefonnummer. Apple sendet den Bestätigungscode dorthin.'}
            if option.get('Name') in prompts:
                self.help.setText(prompts[option['Name']])
            if option.get('Name') == 'password':
                # UI help only; never a credential stored in source.
                self.help.setText('Reguläres Apple-ID-Passwort. App-spezifische Passwörter werden nicht unterstützt.')
        if icloud_error and icloud_rate_limited(icloud_error):
            self.icloud_rate_limit_until = time.monotonic() + 30
            self.update_icloud_sms_button()
            self.status.setText(login_error(kind, error))
        elif icloud_error and icloud_service_unavailable(icloud_error):
            self.status.setText(login_error(kind, error))
        elif icloud_error and self.auth_option_name in ('config_2fa', 'config_2fa_sms'):
            self.status.setText('Bestätigungscode abgelehnt. Den neuesten Code eingeben oder einen neuen SMS-Code anfordern. '
                                '/ Verification code rejected. Enter the latest code or request a new SMS code.')
        else:
            self.status.setText('Eingabe nicht akzeptiert / Input not accepted' if error else '')
        self.answer.clear()
        is_drive = self.profile['kind'] == 'onedrive' and option.get('Name') == 'config_driveid'
        examples = option.get('Examples', [])
        personal_drives = ([row for row in examples if row.get('Help', '').strip().casefold() == 'onedrive (personal)']
                           if is_drive else [])
        recommended = len(personal_drives) == 1
        if recommended:
            examples = personal_drives + [row for row in examples if row not in personal_drives]
        is_icloud_phone = self.profile['kind'] == 'iclouddrive' and self.auth_option_name == 'config_2fa_phone'
        self.answer.setEditable(not ((is_drive or is_icloud_phone) and examples))
        for i, example in enumerate(examples):
            name = example.get('Help', '')
            if example in personal_drives:
                name = 'OneDrive – persönliche Dateien' if self.de else 'OneDrive – personal files'
                if recommended:
                    name += ' (empfohlen)' if self.de else ' (recommended)'
                else:
                    name += ' · ' + str(example['Value'])
            self.answer.addItem((name or str(example['Value'])) if is_drive else str(example['Value']) + ' · ' + name,
                                str(example['Value']))
            if is_drive:
                self.answer.setItemData(i, str(example['Value']), Qt.ToolTipRole)
        if is_drive and examples:
            drive_hint = (
                ('Das empfohlene Laufwerk ist vorausgewählt. Mit „Verbinden und öffnen“ bestätigst du die Auswahl.' if self.de else
                 'The recommended drive is selected. Choose “Connect and open” to confirm it.') if recommended else
                ('Wähle das gewünschte Laufwerk und bestätige mit „Verbinden und öffnen“.' if self.de else
                 'Choose the drive you want, then select “Connect and open”.'))
            if os.name == 'nt':
                self.help.clear()
                self.auth_field_label.setText(drive_hint)
                self.auth_field_label.show()
                self.answer.setAccessibleName('OneDrive-Laufwerk' if self.de else 'OneDrive drive')
            else:
                self.help.setText(drive_hint)
        elif self.profile['kind'] == 'onedrive' and option.get('Name') == 'config_type':
            self.help.setText('Für normale Dateien „OneDrive Personal or Business“ wählen. SharePoint-Suche benötigt eine gesonderte Firmenfreigabe; bei gesperrter Firmenanmeldung den Administrator kontaktieren.' if self.de else
                              'Choose “OneDrive Personal or Business” for ordinary files. SharePoint search requires separate company permissions; contact your administrator if company sign-in is blocked.')
        default = str(option.get('DefaultStr', ''))
        self.answer_is_password = bool(option.get('IsPassword'))
        from .cloud_config import obscured
        self.password_default = default if self.answer_is_password and self.state.startswith('*all-set,') and obscured(default) else ''
        if self.answer_is_password:
            default = ''
        index = self.answer.findData(default)
        if is_drive and examples:
            self.answer.setCurrentIndex(0 if recommended else -1)
        elif index >= 0:
            self.answer.setCurrentIndex(index)
        else:
            self.answer.setEditText(default)
        secret = option.get('IsPassword') or any(key in option.get('Name', '').lower() for key in ('token', 'secret', 'pass', '2fa'))
        if self.answer.lineEdit():
            self.answer.lineEdit().setEchoMode(QLineEdit.Password if secret else QLineEdit.Normal)
            self.answer.lineEdit().setPlaceholderText(('Leer lassen: gespeichertes Passwort behalten' if self.de else 'Leave empty to keep the saved password') if self.password_default else '')
        self.next_button.setText(('Verbinden und öffnen' if self.de else 'Connect and open') if is_drive else ('Weiter' if self.de else 'Next'))
        if self.profile['kind'] == 'drive' and self.auth_option_name == 'config_shared_client_id':
            self.help.clear()
            self.auth_field_label.setText('Vor dem Öffnen des Browsers den Anmeldeweg wählen. Google stellt die gemeinsame rclone-Anwendung im Jahr 2026 ein. '
                              'Mit ihr lässt sich die Browser-Anmeldung noch versuchen; für dauerhaften Zugriff eine eigene Google-Anwendung einrichten.' if self.de else
                              'Choose a sign-in method before the browser opens. Google is retiring rclone’s shared application during 2026. '
                              'You can try browser sign-in with it, or set up your own Google application for continued access.')
            self.auth_field_label.show()
            self.answer.setAccessibleName('Google-Anmeldeweg' if self.de else 'Google sign-in method')
            self.answer.clear()
            self.answer.setEditable(False)
            self.answer.addItem('Eigene Google-Anwendung einrichten' if self.de else 'Set up my own Google application', 'false')
            self.answer.addItem('Browser-Anmeldung mit gemeinsamer Anwendung versuchen' if self.de else 'Try browser sign-in with the shared application', 'true')
            self.answer.setCurrentIndex(self.answer.findData('true'))
            self.next_button.setText('Ausgewählten Anmeldeweg starten' if self.de else 'Start selected sign-in method')
        if self.profile['kind'] == 'iclouddrive':
            buttons = {'apple_id': ('Weiter zum Passwort', 'Continue to password'),
                       'password': ('Anmeldung prüfen', 'Check sign-in'),
                       'config_2fa': ('Bestätigungscode senden', 'Submit verification code'),
                       'config_2fa_sms': ('SMS-Code bestätigen', 'Verify SMS code'),
                       'config_2fa_phone': ('SMS-Code senden', 'Send SMS code')}
            if self.auth_option_name in buttons:
                self.next_button.setText(buttons[self.auth_option_name][0 if self.de else 1])

    @Slot(object, str)
    def show_login_check_notice(self, cancel, text):
        if self.pending and self.cancel is cancel and not cancel.is_set():
            self.status.setText(text)

    def verify_login(self, *, retry_project_quota=False):
        from .cloud_listing import CloudAuthenticationError, CloudError, GoogleProjectQuotaError

        profile, config = dict(self.profile), self.login_config
        self.saved_controls.setEnabled(False)
        self.save_name_button.setEnabled(False)
        self.provider.setEnabled(False)
        self.next_button.setText('Testen und speichern' if self.de else 'Test and save')
        self.help.setText('Die Dateiliste wird geprüft. Erst danach wird die Verbindung gespeichert.' if self.de else
                          'The file list is checked before OpenCommander saves the connection.')

        def check():
            cancel = self.cancel
            binary = rclone_runtime.ensure_cloud_backend(cancel)
            try:
                probe_cloud_profile(binary, config, profile, cancel)
            except GoogleProjectQuotaError as error:
                if not retry_project_quota or profile['kind'] != 'drive' or not 0 < error.cooldown <= 60:
                    raise
                delay = error.cooldown
                self.login_check_notice.emit(cancel, (
                    f'Google-Anfragelimit erreicht. Die Dateiliste wird nach {delay} Sekunden einmal erneut geprüft.'
                    if self.de else
                    f'Google request limit reached. Retrying the file list once after {delay} seconds.'))
                if cancel.wait(delay):
                    return
                self.login_check_notice.emit(cancel, 'Dateiliste wird erneut geprüft …' if self.de else
                                             'Checking the file list again …')
                probe_cloud_profile(binary, config, profile, cancel)

        def failed(error):
            if self.cancel.is_set():
                self.discard_login()
                self.clear_auth_step()
                self.status.setText('Abgebrochen / Cancelled')
                return
            if isinstance(error, CloudAuthenticationError) or getattr(error, 'repair_login', False):
                self.discard_login()
                self.clear_auth_step()
                if any(saved['id'] == profile['id'] for saved in self.main.online_profiles):
                    self.reload(select_id=profile['id'])
                    self.provider.setCurrentIndex(self.provider.findData(profile['kind']))
                    self.editing_profile = profile
                self.next_button.setText('Neue Anmeldung beginnen' if self.de else 'Start a new sign-in')
                self.restart_button.hide()
            else:
                self.provider.setEnabled(False)
                self.import_button.setEnabled(False)
            if isinstance(error, CloudError):
                diagnostic = str(error)
                if profile['kind'] == 'drive' and isinstance(error, CloudAuthenticationError):
                    from .cloud_config import login_error
                    diagnostic = login_error('drive', '401')
                german, _, english = diagnostic.partition(' / ')
                message = german if self.de else (english or german)
            else:
                message = 'Dateiliste konnte nicht geprüft werden.' if self.de else 'Could not verify the file list.'
            self.status.setText(('Verbindungsprüfung: ' if self.de else 'Connection check: ') + message)

        def verified(_):
            self.login_verified = True
            self.save_authenticated_profile()

        self.work(check, verified, on_error=failed)
        self.status.setText('Dateiliste wird geprüft …' if self.de else 'Checking the file list …')

    def save_authenticated_profile(self):
        # Re-authentication updates the existing shortcut, never duplicates it.
        profiles = {row['id']: row for row in self.main.online_profiles}
        profiles[self.profile['id']] = self.profile
        profiles = list(profiles.values())
        if not self.can_save_profiles(profiles):
            self.discard_login()
            self.clear_auth_step()
            return
        if self.login_directory:
            identifier = self.profile['id']
            try:
                section = dict(server.read_config(self.login_config, strict=True)[identifier])
                server.write_config(self.config, identifier, section)
            except (OSError, ValueError, KeyError, configparser.Error) as error:
                if os.name == 'nt' and self.login_verified and getattr(error, 'winerror', None) in (5, 32, 33):
                    self.provider.setEnabled(False)
                    self.import_button.setEnabled(False)
                    self.next_button.setText('Erneut speichern' if self.de else 'Retry saving')
                    self.status.setText(
                        'Die Anmeldung wurde bestätigt. Das lokale Profil ist belegt. Wähle «Erneut speichern».'
                        if self.de else 'Sign-in was verified. The local profile is busy. Select “Retry saving”.')
                    return
                self.discard_login()
                self.status.setText('Private Anmeldung konnte nicht gespeichert werden. / Cannot save the private sign-in.')
                self.clear_auth_step()
                return
            self.discard_login()
        self.auth_option_name = ''
        self.icloud_sms_requested_at = None
        self.update_icloud_sms_button()
        self.auth_field_label.hide()
        self.main.save_online_profiles(profiles)
        self.main.reload_cloud_listings()
        self.connected_profile_id = self.profile['id']
        self.reload(select_id=self.profile['id'])
        self.status.setText('Verbindung gespeichert. Beim nächsten Start den Ort links öffnen; keine neue Anmeldung nötig, solange die Sitzung gültig ist.' if self.de else
                            'Connection saved. Open this location on the left after restarting; no new sign-in is needed while the session is valid.')
        self.next_button.setText('Gespeicherten Ort öffnen' if self.de else 'Open saved location')
        self.help.clear()
        self.answer.clear()
        self.answer.hide()
        if self.cloud_auth:
            profile, pane = dict(self.profile), self.main.active
            def opened(path):
                self.main.connection_opened(path, pane)
                self.status.setText('Verbunden und gespeichert: ' + profile['name'] if self.de else 'Connected and saved: ' + profile['name'])
            self.mount_saved(profile, opened)

    def manage_saved(self):
        if self.pending or self.login_ready:
            return
        self.reload()
        self.account_message.setText('' if self.saved.count() else
                                     ('Noch keine Konten gespeichert.' if self.de else 'No saved accounts yet.'))
        self.saved_dialog.open()

    def prepare_saved_edit(self):
        self.saved_dialog.hide()
        self.edit_saved()
        self.raise_()

    def start_saved_sign_in(self):
        self.prepare_saved_edit()
        self.reconnect_saved()

    def repair_saved(self):
        profile = self.saved.currentData()
        if profile and not self.pending:
            self.saved_dialog.hide()
            self.main.open_online_profile(profile, repair=True)

    def properties_saved(self):
        profile = self.saved.currentData()
        if profile and profile['kind'] in CLOUD_PROVIDERS:
            self.saved_dialog.hide()
            self.main.show_cloud_properties(profile)

    def rename_saved(self):
        profile = self.saved.currentData()
        if not profile or self.pending:
            return
        name, ok = QInputDialog.getText(self.saved_dialog,
            'Anzeigename ändern' if self.de else 'Change display name',
            'Anzeigename' if self.de else 'Display name', text=profile['name'])
        if ok:
            self.save_display_name(name=name.strip())

    def mount_saved(self, profile, opened):
        def error(failure):
            from .winfsp import WinFspUnavailable
            if self.cancel.is_set():
                self.status.setText('Abgebrochen / Cancelled')
            elif isinstance(failure, WinFspUnavailable):
                self.status.setText(str(failure))
                self.main.offer_winfsp_setup(profile, failure, lambda: self.mount_saved(profile, opened))
            elif failure:
                self.status.setText(str(failure))
        self.work(lambda: mount_profile(self.main, profile, self.cancel), opened, on_error=error)

    def edit_saved(self):
        profile = self.saved.currentData()
        if not profile or self.pending:
            return
        self.state = ''
        self.connected_profile_id = None
        self.provider.setCurrentIndex(self.provider.findData(profile['kind']))
        self.provider_changed()
        self.name.setText(profile['name'])
        self.editing_profile = dict(profile)
        if self.saved_dialog is not None:
            self.connection_title.setText('Gespeicherte Verbindung bearbeiten' if self.de else 'Edit saved connection')
        if profile['kind'] in server.SERVER_KINDS:
            self.server_form.load(profile)
            self.status.setText('Trenne die Verbindung, bevor du die Server-Einstellungen speicherst.' if self.de else
                                'Disconnect before saving the server settings.')
        else:
            self.next_button.setText('Erneut anmelden' if self.de else 'Sign in again')
            self.help.clear()
            self.note.hide()
            self.safety_note.hide()
            self.status.setText('Melde dich erneut an, um diese gespeicherte Verbindung zu aktualisieren.' if self.de else
                                'Sign in again to update this saved connection.')
        self.answer.hide()

    def save_display_name(self, *, name=None):
        profile = self.saved.currentData()
        if name is None:
            name = self.name.text().strip()
        if not profile or self.pending or not name:
            return
        updated = dict(profile, name=name)
        profiles = [updated if row['id'] == profile['id'] else row for row in self.main.online_profiles]
        if not self.can_save_profiles(profiles):
            return
        self.main.save_online_profiles(profiles)
        self.reload()
        index = next((i for i in range(self.saved.count()) if self.saved.itemData(i)['id'] == profile['id']), -1)
        self.saved.setCurrentIndex(index)
        self.status.setText('Anzeigename gespeichert / Display name saved')
        if self.saved_dialog is not None:
            self.account_message.setText('Anzeigename gespeichert' if self.de else 'Display name saved')

    def open_saved(self):
        profile = self.saved.currentData()
        if profile and not self.pending:
            if self.saved_dialog is not None:
                self.saved_dialog.hide()
            self.main.open_online_profile(profile)

    def reconnect_saved(self):
        profile = self.saved.currentData()
        if not profile or self.pending or not self.can_save_profiles(self.main.online_profiles):
            return
        self.connected_profile_id = None
        if remote_location(mount_path(self.main.state_dir, profile['id'])):
            self.status.setText('Vor erneuter Anmeldung bitte Trennen wählen. / Disconnect before signing in again.')
            return
        if profile['kind'] in server.SERVER_KINDS:
            self.state = ''
            self.provider.setCurrentIndex(self.provider.findData(profile['kind']))
            self.provider_changed()
            self.name.setText(profile['name'])
            self.server_form.load(profile)
            self.answer.hide()
            self.status.setText('Anmeldung bearbeiten und Verbinden wählen / Edit login and connect')
            return
        self.profile = dict(profile)
        self.cloud_auth = profile['kind'] in CLOUD_PROVIDERS
        self.state = ''
        arguments = ['config', 'update', profile['id'], '--non-interactive']
        if profile['kind'] not in BROWSER_PROVIDERS:
            arguments += ['--all']
        matching_provider = self.provider.currentData() == profile['kind']
        client_id = self.google_client_id.text().strip() if profile['kind'] == 'drive' and matching_provider else ''
        client_secret = self.google_client_secret.text() if profile['kind'] == 'drive' and matching_provider else ''
        if profile['kind'] == 'drive':
            from .public_oauth import select_client
            client_id, client_secret = select_client(client_id, client_secret, self.config, profile['id'])
        from .public_oauth import select_native
        try:
            native = select_native(profile['kind'], self.google_client_id.text().strip() if matching_provider else '', self.config, profile['id']) if profile['kind'] in ('onedrive', 'dropbox') else None
        except ValueError as error:
            self.status.setText(str(error)); return
        self.native_authenticated = False
        self.google_client_secret.clear()
        if self.cloud_auth and not self.begin_login(reconnecting=True):
            return
        config = self.login_config
        use_device_code = False
        if os.name == 'nt' and native and profile['kind'] == 'onedrive':
            saved = server.read_config(config)
            use_device_code = saved.get(profile['id'], 'oc_oauth_flow', fallback='') == 'device_code'
            use_device_code |= matching_provider and self.microsoft_device_code.isChecked()
        def start():
            if client_id or client_secret:
                save_drive_client(config, profile['id'], client_id, client_secret)
            if self.cloud_auth:
                rclone_runtime.ensure_cloud_backend(self.cancel)
            if native:
                self.authorize_native(config, profile['id'], profile['kind'], native, use_device_code)
            value = command_json(config, arguments, self.cancel)
            if native:
                value['_oc_native_authenticated'] = True
            return value
        self.work(start, self.question, signing_in=self.cloud_auth)

    def check_hostkey(self):
        if self.pending:
            return
        from PySide6.QtWidgets import QInputDialog
        host, accepted = QInputDialog.getText(self, 'SSH', 'Server / Host')
        if not accepted:
            return
        port, accepted = QInputDialog.getInt(self, 'SSH', 'Port', 22, 1, 65535)
        if accepted:
            self.work(lambda: ssh_fingerprints(host, port), self.confirm_hostkey)

    def confirm_hostkey(self, value):
        fingerprints, keys = value
        # Only explicit user confirmation after independent comparison records trust.
        message = ('Diese Fingerabdrücke unabhängig beim Serverbetreiber prüfen. Nur bei Übereinstimmung vertrauen.\n'
                   'Geänderte bestehende Schlüssel werden nicht ersetzt.\n\n' if self.de else
                   'Verify these fingerprints independently with the server administrator before trusting.\n'
                   'Changed existing host keys are not replaced.\n\n') + fingerprints
        if QMessageBox.question(self, 'SSH', message, QMessageBox.Yes | QMessageBox.No, QMessageBox.No) != QMessageBox.Yes:
            return
        self.work(lambda: save_hostkeys(Path.home() / '.ssh/known_hosts', keys),
                  lambda _: self.status.setText('SSH-Schlüssel geprüft / SSH host keys checked'))

    def remove_saved(self):
        profile = self.saved.currentData()
        if not profile or self.pending:
            return
        profiles = [row for row in self.main.online_profiles if row['id'] != profile['id']]
        if not self.can_save_profiles(profiles):
            return
        self.main.save_online_profiles(profiles)
        self.reload()
        self.status.setText('Verknüpfung entfernt; Zugangsdaten und Serverdateien erhalten. / Shortcut removed; credentials and server files retained.')

    def disconnect_saved(self):
        profile = self.saved.currentData()
        if not profile or self.pending:
            return
        if self.main.busy:
            self.status.setText('Zuerst laufende Dateivorgänge pausieren oder abschließen. / Pause or finish file operations first.')
            return
        root = mount_path(self.main.state_dir, profile['id'])
        if not remote_location(root):
            if self.saved_dialog is not None:
                self.account_message.setText('Kein Laufwerk eingebunden.' if self.de else 'No drive mounted.')
            return
        for pane in self.main.panes:
            if pane.directory == root or root in pane.directory.parents:
                pane.navigate(Path.home())
        self.main.busy = True
        def unmount():
            if os.name == 'nt':
                from .windows_mounts import unmount as windows_unmount
                return windows_unmount(root)
            binary = shutil.which('fusermount3') or shutil.which('fusermount')
            if not binary:
                raise RuntimeError('FUSE fehlt / FUSE unavailable')
            result = subprocess.run([binary, '-u', str(root)], capture_output=True,
                                    timeout=15, env=host_environment())
            if result.returncode:
                raise RuntimeError('Ort noch in Benutzung; nicht getrennt / Location still in use; not disconnected')
        # Busy belongs to the GUI scheduler; release it on the GUI thread on
        # both success and failure, after the worker's result is delivered.
        def detached(_):
            self.main.update_places()
            self.status.setText('Getrennt / Disconnected')
            if self.saved_dialog is not None:
                self.account_message.setText('Getrennt' if self.de else 'Disconnected')
        self.work(unmount, detached, finished=lambda: setattr(self.main, 'busy', False))

    def reject(self):
        if self.pending:
            self.cancel_online_login()
        else:
            if self.login_directory:
                self.reset_login()
            super().reject()

    def closeEvent(self, event):
        if self.pending:
            self.cancel_online_login()
            if self.login_directory:
                super().reject()
                event.accept()
            else:
                event.ignore()
        else:
            if self.login_directory:
                self.reset_login()
            super().closeEvent(event)
