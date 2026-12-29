"""Private rclone configuration wizard and on-demand provider mounts.

No sync client is required. Settings never touch the user's global rclone config.
Secrets are passed in the child environment, not command-line arguments or logs.
"""
import json
import configparser
import os
import shutil
import subprocess
import sys
import threading
import weakref
import time
import uuid
import re
import queue
import sqlite3
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import urlsplit
from PySide6.QtCore import Qt, Signal, Slot, QUrl, QTimer, qFormatLogMessage, qInstallMessageHandler
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import (QApplication, QDialog, QVBoxLayout, QHBoxLayout, QLabel, QLineEdit,
    QComboBox, QMenu, QPushButton, QProgressBar, QMessageBox, QWidget, QScrollArea, QGridLayout, QLayout, QSizePolicy, QCheckBox)
from .desktop import host_environment
from .filesystem import remote_location
from . import rclone_runtime, cloud_vault
from . import server_connections as server
from .server_ui import ServerForm
from .places_ui import provider_icon
from .cloud_config import BROWSER_CLOUDS, CLOUD_KINDS, BrowserLoginError, CloudSetupError, ICloudLoginError, browser_login_failure, validate


PROVIDERS = [('OneDrive online', 'onedrive'), ('Google Drive online', 'drive'),
             ('Dropbox online', 'dropbox'), ('iCloud Drive online', 'iclouddrive'),
             ('pCloud online', 'pcloud'),
             ('FTP', 'ftp'), ('FTPS (TLS)', 'ftps'), ('SSH / SFTP', 'sftp')]
if os.name != 'nt':
    PROVIDERS.append(('WebDAV (HTTPS)', 'webdav'))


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


def private_config(state, *, create=True):
    path = Path(state) / 'online' / 'rclone.conf'
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(path.parent, 0o700)
    if os.name == 'nt':
        from .windows_native import protect_private_directory
        protect_private_directory(path.parent)
    try:
        descriptor = os.open(path, (os.O_CREAT if create else 0) | os.O_WRONLY, 0o600)
    except OSError:
        raise OSError('Online-Profil derzeit nicht verfügbar. Speicher prüfen und erneut versuchen. / '
                      'Online profile unavailable. Check storage and retry.') from None
    os.close(descriptor)
    os.chmod(path, 0o600)
    return path


def validate_drive_client(client_id, client_secret):
    if (not re.fullmatch(r'[A-Za-z0-9._-]+\.apps\.googleusercontent\.com', client_id)
            or not client_secret or any(c.isspace() or ord(c) < 32 for c in client_secret)):
        raise ValueError('Google OAuth-Client-ID und Client-Secret gemeinsam eingeben. / Enter both Google OAuth client fields')


def save_drive_client(config, identifier, client_id, client_secret):
    """Persist user-supplied OAuth details only in the private backend config."""
    validate_drive_client(client_id, client_secret)
    parser = configparser.ConfigParser(interpolation=None)
    parser.read(config)
    section = dict(parser[identifier]) if parser.has_section(identifier) else {'type': 'drive'}
    if section.get('type') != 'drive':
        raise ValueError('Kein Google-Drive-Profil / Not a Google Drive profile')
    if section.get('client_id') != client_id or section.get('client_secret') != client_secret:
        section.pop('token', None)  # Tokens belong to the OAuth client that issued them.
    section.update(client_id=client_id, client_secret=client_secret)
    server.write_config(config, identifier, section)


def native_login(config, identifier, kind, client, cancel, browser_callback):
    from .native_oauth import authorize, PROVIDERS
    # Keep the previous login intact until the user has successfully authorized.
    parser = configparser.ConfigParser(interpolation=None)
    parser.read(config)
    section = dict(parser[identifier]) if parser.has_section(identifier) else {'type': kind}
    if section.get('type') != kind:
        raise ValueError('Online-Profil gehört zu einem anderen Dienst / Provider mismatch')
    token = authorize(kind, client, cancel, browser_callback)
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    section.update(client_id=client['client_id'], client_secret='', oc_oauth_flow='pkce', token=json.dumps(token))
    if kind == 'onedrive':
        section.update(access_scopes=PROVIDERS[kind][2], disable_site_permission='true')
    server.write_config(config, identifier, section)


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
    scoped_drive_login = False
    if '--state' in arguments:
        index = arguments.index('--state')
        env['RCLONE_STATE'] = arguments[index + 1]
        del arguments[index:index + 2]
        if (browser_callback is not None and result == 'true' and arguments[:2] == ['config', 'update']
                and env['RCLONE_STATE'].split(',', 1)[0] == '*oauth-islocal'):
            settings = configparser.ConfigParser(interpolation=None)
            settings.read(config)
            remote = settings[arguments[2]] if settings.has_section(arguments[2]) else {}
            scope = remote.get('scope', '').strip()
            scoped_drive_login = remote.get('type') == 'drive' and bool(scope) and scope != 'drive'
            if scoped_drive_login:
                # rclone sets the Drive OAuth scope at the beginning of its
                # config flow. A separate continuation uses the default scope.
                env.pop('RCLONE_STATE', None)
                env.pop('RCLONE_RESULT', None)
                arguments = arguments[:3] + ['config_is_local', 'true', 'config_refresh_token', 'true',
                                             'config_change_team_drive', 'false', '--no-output']
    if browser_callback is not None and len(arguments) >= 3 and arguments[:2] == ['config', 'update']:
        env['RCLONE_CONFIG_' + arguments[2].upper() + '_CONFIG_AUTH_NO_BROWSER'] = 'true'
    browser_sent = False
    command = [executable, '--config', str(config), *arguments]
    if sys.platform.startswith('linux') and browser_callback is not None:
        from .platform_support import helper_command

        command = helper_command('oauth_child') + [str(os.getpid()), *command]
    with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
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
                    raise BrowserLoginError('expired')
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
                from .cloud_config import config_login_exception
                identifier = arguments[2] if len(arguments) >= 3 else ''
                raise config_login_exception(config, identifier, error_output)
            value = {'State': ''} if scoped_drive_login else json.loads(output)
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


def expired_access_override(config, remote, kind, expected_digest):
    from . import cloud_trash

    section = cloud_trash.configuration_section(config, remote, kind)
    if cloud_trash.section_digest(remote, section) != expected_digest:
        raise cloud_trash.SafetyError(cloud_trash.CHANGED)
    try:
        token = json.loads(section.get('token', 'null'))
        if not isinstance(token, dict) or not all(
                isinstance(token.get(key), str) and token[key] for key in ('access_token', 'refresh_token')):
            return None
        if token.get('expiry'):
            expiry = datetime.fromisoformat(token['expiry'].replace('Z', '+00:00'))
            if expiry <= datetime.now(timezone.utc) + timedelta(seconds=10):
                return None  # rclone already tries to renew an expired token.
    except (TypeError, ValueError, AttributeError):
        return None
    token['expiry'] = '2000-01-01T00:00:00Z'
    return json.dumps(token)


def supports_renewal(profile):
    return (sys.platform == 'linux' and not profile.get('external') and
            profile['kind'] in ('dropbox', 'drive', 'onedrive') and
            re.fullmatch(r'oc_[a-z0-9]+', profile['id']))


def retry_access(config, profile, remote_name, digest, command, cancel, deadline, environment,
                 rejection, *, single_item=False):
    """Retry once under the same provider binding while holding its renewal lock."""
    from . import cloud_trash
    from .cloud_listing import CloudError, connection_changed, query

    try:
        token = expired_access_override(config, remote_name, profile['kind'], digest)
    except cloud_trash.SafetyError:
        # Neither a simultaneous renewal nor a storage error proves revocation.
        # Never resubmit the original request under a different login.
        raise CloudError(str(connection_changed())) from None
    if token is None:
        raise rejection
    override = 'RCLONE_CONFIG_' + profile['id'].upper() + '_TOKEN'
    try:
        return query(command, cancel, deadline, environment={**environment, override: token},
                     kind=profile['kind'], single_item=single_item)
    except CloudError as error:
        if not error.access_rejected:
            raise
        raise CloudError('Cloud-Anmeldung abgelaufen oder ungültig. Unter Einstellungen → Verbindungen erneut anmelden. / Sign in again',
                         authentication=True) from None


def _onedrive_expiring(config, remote, digest):
    from . import cloud_trash

    try:
        section = cloud_trash.configuration_section(config, remote, 'onedrive')
        if cloud_trash.section_digest(remote, section) != digest:
            return False
        token = json.loads(section['token'])
        expires = datetime.fromisoformat(token['expiry'].replace('Z', '+00:00'))
        return bool(token.get('refresh_token')) and expires <= datetime.now(timezone.utc) + timedelta(seconds=10)
    except (cloud_trash.SafetyError, KeyError, TypeError, ValueError, AttributeError):
        return False


def list_cloud(main, profile, directory, cancel, timeout=30, *, folder_id=None, retry_at=None):
    """Read provider metadata directly; a stale FUSE daemon cannot stall listing."""
    from .filesystem import Entry
    from .external_cloud import root_for, config_for, remote_for
    from . import cloud_trash
    root = root_for(main, profile)
    relative = Path(directory).relative_to(root).as_posix()
    scope = cloud_trash.remote_scope(main, profile)
    remote = cloud_trash.scoped_remote(scope, '' if relative == '.' else relative)
    config = config_for(main, profile)

    def identity():
        if profile['kind'] == 'iclouddrive':
            from .cloud_config import checked_section
            try:
                checked_section(config, scope['remote'].partition(':')[0], expected_kind='iclouddrive')
            except CloudSetupError as error:
                raise CloudError(str(error), authentication=True) from None
        if profile['kind'] == 'pcloud':
            validate(config, scope['remote'].partition(':')[0], expected_kind='pcloud')
        try:
            return cloud_trash.configuration_digest(config, remote_for(profile, ''), profile['kind'])
        except cloud_trash.SafetyError:
            return None
    from .cloud_listing import CloudError, CloudListings, CloudRows, connection_changed, listing_timeout, query
    # One cache per window/profile session; no credentials or listings on disk.
    listings = main.__dict__.setdefault('cloud_listings', CloudListings())
    deadline = time.monotonic() + timeout
    binding_scope = (str(config), remote_for(profile, '').partition(':')[0])

    def checked_binding(phase, stop, limit):
        key = (binding_scope, profile['kind'], remote, phase)
        return listings.binding(binding_scope, lambda: listings.check_identity(key, identity, stop, limit))

    digest, retired = checked_binding('before', cancel, deadline)
    binary = rclone_runtime.binary()
    if not binary:
        raise RuntimeError('Cloud-Backend fehlt. Online-Orte öffnen und erneut anmelden. / Cloud backend unavailable')
    command = [binary, '--config', str(config), '--ask-password=false',
               'lsjson', '--no-mimetype', '--contimeout', '5s', '--timeout', '10s',
               '--retries', '1', '--low-level-retries', '1'] + cloud_trash.listing_flags(profile['kind']) + ['--', remote]
    environment = cloud_trash.environment()
    recover_access = prepare = None
    if supports_renewal(profile):
        remote_name = remote_for(profile, '')
        renewal_lock = main.__dict__.setdefault('cloud_renewal_locks', {}).setdefault(profile['id'], threading.Lock())
        attempted = False

        if profile['kind'] == 'onedrive':
            # Let rclone renew through a read-only drive metadata request.
            # This worker never requests folder contents, even if the caller
            # has already timed out by the time the server replies.
            probe = [binary, '--config', str(config), '--ask-password=false', 'about', '--json',
                     '--contimeout', '5s', '--timeout', '55s', '--retries', '1',
                     '--low-level-retries', '1', '--', remote_name]

            def prepare(readers, limit):
                generation, expected = retired, digest
                if not _onedrive_expiring(config, remote_name, expected):
                    return

                def refresh():
                    with renewal_lock:
                        if not generation.is_set() and _onedrive_expiring(config, remote_name, expected):
                            query(probe, generation, time.monotonic() + 60, environment=environment,
                                  kind='onedrive', single_item=True)

                listings.renew(generation, refresh, readers, limit)
                verify(readers, limit)

        def recover_access(readers, deadline, rejection):
            nonlocal attempted
            if attempted:
                raise rejection
            while not renewal_lock.acquire(timeout=.05):
                if readers.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                if time.monotonic() >= deadline:
                    raise listing_timeout()
            try:
                attempted = True
                return retry_access(config, profile, remote_name, digest, command, readers,
                                    deadline, environment, rejection)
            finally:
                renewal_lock.release()

    def verify(readers, limit):
        nonlocal replacement
        current, active = checked_binding('after', readers, limit)
        if active is not retired:
            replacement = (current, active)
            raise connection_changed()

    for attempt in range(2):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise connection_changed()
        key = (profile['kind'], str(config), remote, str(root), digest, folder_id)
        replacement = None
        try:
            rows = listings.read(key, command, cancel, remaining, environment=environment,
                                 kind=profile['kind'], retry_at=retry_at, recover_access=recover_access,
                                 retired=retired, verify=verify, prepare=prepare)
            if rows.warning:
                # A timeout can consume the entire transport budget. Check
                # the binding before returning any previously saved rows.
                verify(cancel, time.monotonic() + timeout)
            break
        except CloudError:
            # A provider can renew the saved login during its query. Do not
            # publish those rows until a new query confirms the new binding.
            if attempt or replacement is None or replacement[0] is None:
                raise
            digest, retired = replacement
    recently_trashed = listings.trash_snapshot(Path(directory), digest, rows)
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
        path = Path(directory) / name
        stamp = cloud_trash.selection_stamp(digest, row) if digest else None
        if stamp is not None and recently_trashed.get(path) == stamp:
            continue
        native = profile['kind'] == 'drive' and not row['IsDir'] and row.get('Size') == -1
        thumbnail_revision = None
        if profile['kind'] == 'iclouddrive' and stamp is not None:
            revision = stamp[-1]
            if not isinstance(revision, str) or not revision.strip():
                # An iCloud ID and timestamp can survive a content change.
                thumbnail_revision = ''
        result.append(Entry(name, path, row['IsDir'], max(0, row.get('Size', 0)), modified,
                            cloud_stamp=None if rows.warning else stamp, google_native=native,
                            thumbnail_revision=thumbnail_revision))
    return CloudRows(result, rows.warning, retry_at=rows.retry_at, expires_at=rows.expires_at)


def ssh_fingerprints(host, port):
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9.:-]*', host) or not 1 <= int(port) <= 65535:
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


def _profile_mount_lock(main, identifier):
    key = (str(main.state_dir), identifier)
    with _mount_locks_guard:
        lock = _mount_locks.get(key)
        if lock is None:
            lock = threading.Lock()
            _mount_locks[key] = lock
        return lock


def mount_profile(main, profile, cancel):
    # Parallel transfers and pane navigation can request the same mount.
    # Only one daemon may be launched; waiting remains independently cancellable.
    lock = _profile_mount_lock(main, profile['id'])
    while not lock.acquire(timeout=.1):
        if cancel.is_set():
            raise RuntimeError('Abgebrochen / Cancelled')
    try:
        if cancel.is_set():
            raise RuntimeError('Abgebrochen / Cancelled')
        return _mount_profile(main, profile, cancel)
    finally:
        lock.release()


def release_failed_pcloud_upload_mounts(state, profiles, jobs):
    """Release stale destination mounts after the app has drained its workers."""
    from .cloud_readback import target_scope
    from .provider_mounts import unregister
    from .transfer_store import mount_identity

    if sys.platform != 'linux':
        return
    binary = shutil.which('fusermount3') or shutil.which('fusermount')
    if not binary:
        return
    state = Path(state)
    destinations = {}
    pcloud_profiles = {profile['id']: profile for profile in profiles if profile['kind'] == 'pcloud'}
    for job in jobs:
        errors = job.get('errors', [])
        if (job['status'] != 'blocked' or not errors or
                errors[-1].get('key') != 'transfer_error_remote_io' or
                not any(root['status'] == 'copying' and root.get('staging') for root in job.get('roots') or [])):
            continue
        scope = target_scope(job)
        if not scope or scope['kind'] != 'pcloud' or scope.get('external_config'):
            continue
        identifier, _, folder = scope['remote'].partition(':')
        profile = pcloud_profiles.get(identifier)
        if (profile is None or folder != profile.get('remote_directory', '').strip('/') or
                not cloud_vault.matches(state, identifier, scope['config'])):
            continue
        root = mount_path(state, identifier)
        for guard in job['guards']:
            if guard['path'] != job['directory'] or guard.get('profile') != identifier:
                continue
            mount = guard.get('mount') or {}
            if (mount.get('root') == str(root) and mount.get('filesystem') == 'fuse.rclone' and
                    mount.get('device', '').partition(':')[:2] == (identifier, ':')):
                destinations[root] = mount
    for root, expected in destinations.items():
        try:
            if mount_identity(root) != expected:
                continue
            result = subprocess.run([binary, '-u', str(root)], capture_output=True,
                                    timeout=5, env=host_environment())
            if result.returncode == 0:
                unregister(root)
        except (OSError, subprocess.TimeoutExpired):
            # Avoid forced unmounts and leave the saved transfer intact.
            continue


class FuseUnavailable(RuntimeError):
    """Local mount failure, independent of the saved account."""


class MissingFuseHelper(FuseUnavailable):
    """Only a missing helper can be addressed by the package manager."""


def fuse_error(language, reason):
    from .i18n import text

    if os.environ.get('SNAP_NAME') == 'opencommander':
        return FuseUnavailable(text(language, 'fuse_snap_unavailable'))
    error_type = MissingFuseHelper if reason == 'fuse_install' else FuseUnavailable
    return error_type(text(language, reason))


def supports_fuse_package():
    import platform
    if sys.platform != 'linux' or os.environ.get('SNAP') or os.environ.get('FLATPAK_ID'):
        return False
    try:
        return platform.freedesktop_os_release().get('ID') in {'ubuntu', 'debian'}
    except OSError:
        return False


def show_fuse_setup(parent, main, error, retry):
    dialog = QDialog(parent)
    dialog.setObjectName('fuseSetup')
    dialog.setWindowTitle('FUSE')
    dialog.setAttribute(Qt.WA_DeleteOnClose)
    layout = QVBoxLayout(dialog)
    message = QLabel(str(error))
    message.setTextFormat(Qt.PlainText)
    message.setWordWrap(True)
    message.setTextInteractionFlags(Qt.TextSelectableByMouse | Qt.TextSelectableByKeyboard)
    layout.addWidget(message)
    if os.environ.get('SNAP_NAME') == 'opencommander':
        packages = QPushButton(main.tr_key('fuse_linux_packages'))
        packages.setAutoDefault(False)
        packages.clicked.connect(lambda: QDesktopServices.openUrl(QUrl('https://opencommander.top/linux/')))
        layout.addWidget(packages)
    elif isinstance(error, MissingFuseHelper) and supports_fuse_package():
        package = QPushButton(main.tr_key('fuse_package'))
        package.setAutoDefault(False)
        def offer_package():
            if not QDesktopServices.openUrl(QUrl('apt:fuse3')):
                message.setText(main.tr_key('fuse_manual'))
                package.hide()
        package.clicked.connect(offer_package)
        layout.addWidget(package)
    buttons = QHBoxLayout()
    again = QPushButton(main.tr_key('media_retry'))
    again.setAutoDefault(False)
    close = QPushButton(main.tr_key('close'))
    close.setDefault(True)
    buttons.addWidget(again)
    buttons.addWidget(close)
    layout.addLayout(buttons)
    again.clicked.connect(dialog.accept)
    close.clicked.connect(dialog.reject)
    dialog.accepted.connect(retry)
    close.setFocus()
    dialog.open()


FUSE_DEVICE = Path('/dev/fuse')
PROCESS_STATUS = Path('/proc/self/status')
CAP_SYS_ADMIN = 21


def daemon_mount_obstacle(stderr):
    # rclone --daemon may report only its child's exit. Keep any concrete
    # server diagnosis and never collect account details in a daemon log.
    lines = [line for line in stderr.lower().splitlines() if line.strip()]
    if (sys.platform != 'linux' or not lines or b'daemon exited with error code' not in lines[-1]
            or any(b'daemon timed out.' not in line for line in lines[:-1])):
        return None
    try:
        FUSE_DEVICE.stat()
    except FileNotFoundError:
        return 'fuse_device'
    except PermissionError:
        return 'fuse_denied'
    except OSError:
        return None
    try:
        fields = dict(line.split(':', 1) for line in PROCESS_STATUS.read_text().splitlines() if ':' in line)
        # A setuid fusermount cannot gain mount privileges in this session.
        if fields['NoNewPrivs'].strip() == '1' and not int(fields['CapPrm'], 16) & (1 << CAP_SYS_ADMIN):
            return 'fuse_denied'
    except (OSError, KeyError, ValueError):
        pass
    return None


def check_fuse_failure(stderr, language):
    for line in stderr.lower().splitlines():
        if b'fusermount' in line and b'executable file not found' in line:
            raise fuse_error(language, 'fuse_install')
        if b'fuse: device not found' in line or (b'/dev/fuse' in line and b'no such file' in line):
            raise fuse_error(language, 'fuse_device')
        if any(marker in line for marker in (b'fusermount:', b'fusermount3:', b'/dev/fuse', b'fuse: mount failed')):
            if b'operation not permitted' in line or b'permission denied' in line:
                raise fuse_error(language, 'fuse_denied')
    if obstacle := daemon_mount_obstacle(stderr):
        raise fuse_error(language, obstacle)


def _mount_profile(main, profile, cancel):
    cloud = profile['kind'] in CLOUD_KINDS
    if cloud and profile.get('cloud_keyring'):
        config = cloud_vault.restore(main.state_dir, profile)
    else:
        config = private_config(main.state_dir, create=False) if cloud else private_config(main.state_dir)
    if cloud:
        validate(config, profile['id'], expected_kind=profile['kind'])
    settings = configparser.ConfigParser(interpolation=None)
    try:
        with config.open(encoding='utf-8') as stream:
            settings.read_file(stream)
        section = settings[profile['id']]
    except (configparser.Error, OSError, UnicodeError, KeyError):
        raise OSError('Verbindungsprofil derzeit nicht lesbar. Erneut versuchen. / '
                      'Connection profile unavailable. Retry.') from None
    webdav = profile['kind'] == 'webdav'
    security_flags = server.webdav_flags(profile, section) if webdav else ()
    if profile['kind'] == 'ftps':
        security_flags = server.ftps_flags(profile, section)
    if profile['kind'] == 'sftp' and section.get('known_hosts_file') != str(Path.home() / '.ssh/known_hosts'):
        raise RuntimeError('SSH benötigt geprüfte Hostschlüssel / SSH requires verified host keys')
    if os.name == 'nt':
        from .windows_mounts import mount_profile as windows_mount
        return windows_mount(main, profile, cancel, security_flags=security_flags)
    mount = mount_path(main.state_dir, profile['id'])
    if remote_location(mount):
        from .provider_mounts import register
        register(mount)
        return mount
    if os.environ.get('SNAP_NAME') == 'opencommander':
        # The strict desktop snap cannot start a new unprivileged FUSE mount.
        raise fuse_error(getattr(main, 'language', 'en'), 'fuse_denied')
    if not (shutil.which('fusermount3') or shutil.which('fusermount')):
        raise fuse_error(getattr(main, 'language', 'en'), 'fuse_install')
    mount.mkdir(parents=True, mode=0o700, exist_ok=True)
    executable = rclone_runtime.ensure_cloud_backend(cancel) if webdav else rclone_runtime.binary()
    if not executable:
        raise RuntimeError('rclone und FUSE benötigt / rclone and FUSE required')
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    mount_flags = ()
    if sys.platform == 'linux' and profile['kind'] == 'ftps':
        from . import linux_ftps_mounts
        device = linux_ftps_mounts.new_device(profile['id'])
        mount_flags = ('--devname', device)
    elif sys.platform == 'linux' and profile['kind'] in ('sftp', 'ftp') and profile.get('server_login'):
        # Environment credentials make rclone append a changing suffix to
        # the remote name. Keep the exact profile prefix for safe disconnect.
        mount_flags = ('--devname', server.server_device(profile, section))
    elif sys.platform == 'linux' and (webdav or profile['kind'] in ('iclouddrive', 'onedrive')):
        from .webdav_transfer_status import private_socket
        if webdav and profile.get('auth_mode') == 'password':
            device = server.webdav_device(profile['id'], section, profile.get('tls_ca_sha256'))
            mount_flags = ('--devname', device)
        endpoint = private_socket(main.state_dir, profile['id'], create=True)
        if endpoint is not None and not os.path.lexists(endpoint):
            mount_flags += ('--rc', '--rc-addr', 'unix://' + str(endpoint))
            if profile['kind'] == 'onedrive':
                # rclone's cache commands require RC authorization. This
                # endpoint is a Unix socket inside a user-owned 0700 directory.
                mount_flags += ('--rc-no-auth',)
    # Cache-off keeps upload completion tied to close(), avoiding false success from
    # queued write-back. Provider operations still have their own atomicity limits.
    env = server.credential_environment(main, profile)
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    from . import cloud_read
    direct_images = cloud_read.server_image_supported(profile)
    ssh_host_keys = server.sftp_host_keys(section) if direct_images and profile['kind'] == 'sftp' else ()
    def current_preview_key():
        if ssh_host_keys and profile.get('auth_mode') == 'key':
            from hashlib import sha256
            try:
                return sha256(cloud_read.read_sftp_image_key(section)).hexdigest()
            except (OSError, ValueError):
                return None
        return None

    key_digest = current_preview_key()
    result = subprocess.run([executable, '--config', str(config), *security_flags, 'mount', profile['id'] + ':' + profile.get('remote_directory', ''), str(mount), *mount_flags,
                             '--daemon', '--daemon-wait', '15s', '--vfs-cache-mode', 'off',
                             '--dir-cache-time', '5s', '--contimeout', '10s', '--timeout', '20s',
                             # Avoid ten internal attempts keeping a FUSE read blocked
                             # for minutes after Pause. Recovery remains checkpointed.
                             '--low-level-retries', '2', '--retries', '1',
                             '--umask', '077'], capture_output=True, timeout=25, env=env)
    if result.returncode or not remote_location(mount):
        if result.returncode:
            check_fuse_failure(result.stderr, getattr(main, 'language', 'en'))
        if result.returncode and webdav:
            raise server.webdav_error(result.stderr.decode('utf-8', errors='replace'))
        if result.returncode and profile['kind'] == 'ftps':
            raise server.ftps_error(result.stderr.decode('utf-8', errors='replace'))
        if (result.returncode and profile['kind'] == 'sftp' and
                b'ssh: handshake failed: ssh: unable to authenticate, attempted methods ' in result.stderr):
            mode = profile.get('auth_mode')
            if mode == 'password':
                raise RuntimeError('SFTP-Anmeldung abgelehnt. Benutzername und Passwort prüfen. / '
                                   'SFTP sign-in rejected. Check your username and password.')
            if mode == 'agent':
                raise RuntimeError('SFTP-Schlüsselauthentifizierung abgelehnt. SSH-Agent prüfen, '
                                   'den passenden Schlüssel erneut laden und verbinden. / '
                                   'SFTP key authentication rejected. Check the SSH agent, '
                                   'reload the correct key and reconnect.')
        if result.returncode and profile['kind'] in CLOUD_KINDS:
            from .cloud_listing import provider_error
            stderr = getattr(result, 'stderr', b'').decode('utf-8', errors='replace')
            error = provider_error(stderr, kind=profile['kind'])
            if error.authentication or error.retryable:
                raise error
        raise RuntimeError('Online-Ort nicht eingebunden. Anmeldung, FUSE oder SSH-Hostschlüssel prüfen. / Mount failed.')
    if mount_flags and profile['kind'] == 'ftps':
        linux_ftps_mounts.remember(main.state_dir, mount, device)
    if sys.platform == 'linux' and direct_images:
        if key_digest != current_preview_key():
            key_digest = None
        cloud_read.remember_server_image_mount(main, profile, mount, section, env, ssh_host_keys, key_digest)
    from .provider_mounts import register
    register(mount)
    return mount


def remove_shortcut(parent, profile):
    """Remove only the selected saved place. Never unmount or modify login data."""
    from .transfers_ui import conflicts, resources
    main = parent.main
    identifier = profile['id']
    root = mount_path(main.state_dir, identifier)

    def allowed():
        wizard = getattr(main, 'online_dialog', None)
        draft = wizard and wizard.profile and not any(
            p['id'] == wizard.profile['id'] for p in main.online_profiles)
        if (main.closing or main.busy or identifier in getattr(main, 'opening_online', ())
                or (wizard and wizard.pending) or draft or parent.pending):
            parent.status.setText(main.tr_key('connection_operation_busy'))
            return False
        if profile.get('external') or [p for p in main.online_profiles if p['id'] == identifier] != [profile]:
            parent.status.setText(main.tr_key('connection_changed'))
            return False
        if remote_location(root):
            parent.status.setText(main.tr_key('connection_disconnect') + ' · ' + profile['name'])
            return False
        try:
            if any(conflicts([(root, True)], resources(job)) for job in main.engine.transfers.jobs()):
                parent.status.setText(main.tr_key('connection_transfer_in_use'))
                return False
        except (OSError, ValueError, RuntimeError, sqlite3.Error, TypeError, KeyError):
            parent.status.setText(main.tr_key('connection_operation_busy'))
            return False
        return True

    if not allowed():
        return
    question = QMessageBox(QMessageBox.Question, main.tr_key('settings_remove_shortcut'), '',
                           QMessageBox.Yes | QMessageBox.No, parent)
    question.setTextFormat(Qt.PlainText)
    question.setText(main.tr_key('settings_remove_shortcut') + ' · ' + profile['name'])
    question.setInformativeText(main.tr_key('shortcut_retained'))
    question.setDefaultButton(QMessageBox.No)
    if question.exec() != QMessageBox.Yes or not allowed():
        return
    wizard = getattr(main, 'online_dialog', None)
    if wizard and (identifier in ((wizard.profile or {}).get('id'), wizard.connected_profile_id,
                                  (getattr(wizard, 'editing_profile', None) or {}).get('id'))):
        # Reset while the login still counts as saved. Otherwise closing the
        # wizard can discard the configuration as an abandoned sign-in.
        wizard.start_new()
    if profile.get('cloud_keyring'):
        main.detached_cloud_sessions[identifier] = dict(id=identifier, kind=profile['kind'], cloud_keyring=True)
    main.online_profiles = [row for row in main.online_profiles if row['id'] != identifier]
    main.save_online_profiles()
    if wizard:
        wizard.reload()
    parent.status.setText(main.tr_key('shortcut_retained'))


def disconnect_profile(main, selected, *, parent=None, finished=None):
    from .transfers_ui import conflicts, resources
    from .ui import Task

    identifier = selected['id']
    root = mount_path(main.state_dir, identifier)

    def report(message):
        main.status.setText(message)
        if finished:
            finished(message)

    def available():
        wizard = getattr(main, 'online_dialog', None)
        if (main.closing or main.busy or identifier in getattr(main, 'opening_online', ())
                or (wizard is not None and wizard.pending)):
            report(main.tr_key('connection_operation_busy'))
            return False
        if selected not in main.online_profiles or not remote_location(root):
            report(main.tr_key('saved_location_disconnected'))
            return False
        try:
            if any(conflicts([(root, True)], resources(job)) for job in main.engine.transfers.jobs()):
                report(main.tr_key('connection_transfer_in_use'))
                return False
        except (OSError, ValueError, RuntimeError, sqlite3.Error) as error:
            report(str(error))
            return False
        return True

    if not available():
        return False
    ftps_owner = None
    if sys.platform == 'linux' and selected.get('kind') == 'ftps':
        from . import linux_ftps_mounts
        ftps_owner = linux_ftps_mounts.ownership(main.state_dir, root)
        if ftps_owner is None:
            report(main.tr_key('connection_changed'))
            return False
    if parent is not None:
        if QMessageBox.question(parent, main.tr_key('connection_disconnect'), selected['name']) != QMessageBox.Yes:
            return False
        if not available():
            return False

    main.disconnecting_online = identifier
    main.busy = True
    main.cancel_button.hide()
    main.progress.setRange(0, 0)
    main.progress.show()
    main.status.setText(main.tr_key('connection_disconnecting'))

    def unmount_fuse(owns):
        binary = shutil.which('fusermount3') or shutil.which('fusermount')
        if not owns():
            raise RuntimeError(main.tr_key('connection_changed'))
        if not binary:
            raise RuntimeError('FUSE fehlt / FUSE unavailable')
        result = subprocess.run([binary, '-u', str(root)], capture_output=True,
                                timeout=15, env=host_environment())
        if result.returncode:
            raise RuntimeError(main.tr_key('connection_disconnect_failed'))

    def legacy_mount_matches():
        from .transfer_store import mount_identity
        mount = mount_identity(root)
        return (mount and mount['root'] == str(root) and mount['filesystem'] == 'fuse.rclone'
                and mount['device'].partition(':')[:2] == (identifier, ':'))

    def unmount():
        if os.name == 'nt':
            from .windows_mounts import unmount as windows_unmount
            windows_unmount(root)
        elif ftps_owner is not None:
            with _profile_mount_lock(main, identifier):
                unmount_fuse(lambda: linux_ftps_mounts.ownership(main.state_dir, root) == ftps_owner)
                linux_ftps_mounts.forget(main.state_dir, root)
        else:
            unmount_fuse(legacy_mount_matches)
        if remote_location(root):
            raise RuntimeError(main.tr_key('connection_disconnect_failed'))
        from .provider_mounts import unregister
        unregister(root)

    def done(_value, error):
        main.disconnecting_online = None
        main.busy = False
        main.progress.hide()
        if not error:
            for pane in main.panes:
                if pane.directory.is_relative_to(root):
                    pane.remote = False
                    pane.cancel_archive_open()
                    pane.cloud_tree.leave()
                    pane.refresh()
            main.update_places()
            dialog = getattr(main, 'connections_dialog', None)
            if dialog is not None and dialog.isVisible():
                dialog.check_saved_clouds()
        report(str(error) if error else main.tr_key('connection_disconnected'))
        main.transfers.pump()

    task = Task(unmount)
    task.signals.result.connect(done, Qt.QueuedConnection)
    main.start_background(task)
    return True


class OnlineDialog(QDialog):
    browser_requested = Signal(object, str)

    def __init__(self, main):
        super().__init__(main)
        self.main = main
        self.pending = False
        self.cancel = threading.Event()
        self.profile = None
        self.state = ''
        self.auth_option_name = ''
        self.pending_drive_check = False
        self.drive_retry_until = 0
        self.drive_timer = QTimer(self)
        self.drive_timer.setInterval(500)
        self.drive_timer.timeout.connect(self.update_drive_retry)
        self.icloud_retry_until = 0
        self.icloud_sms_requested_at = None
        self.connected_profile_id = None
        self.cloud_auth = False
        self.browser_url = None
        self.browser_requested.connect(self.browser_ready)
        self.default_config = self.config = private_config(main.state_dir)
        self.pending_keyring = False
        self.setWindowTitle('Online-Orte' if self.de else 'Online locations')
        from .controls import size_desktop_dialog
        size_desktop_dialog(self, 860, 680)
        outer = QVBoxLayout(self)
        self.scroll = scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        body = QWidget()
        body.setObjectName('onlineBody')
        layout = QVBoxLayout(body)
        layout.setSizeConstraint(QLayout.SetMinAndMaxSize)
        scroll.setWidget(body)
        outer.addWidget(scroll, 1)
        self.saved_controls = QWidget()
        saved_layout = QVBoxLayout(self.saved_controls)
        saved_layout.setContentsMargins(0, 0, 0, 0)
        self.saved = QComboBox()
        # Keep the arrow clear of Latin profile names in a mirrored dialog,
        # as for the provider selector. Qt still shapes RTL text in the label.
        self.saved.setLayoutDirection(Qt.LeftToRight)
        self.saved.currentIndexChanged.connect(self.update_save_name)
        saved_layout.addWidget(QLabel('<b>Gespeicherte Verbindungen</b>' if self.de else '<b>Saved connections</b>'))
        saved_layout.addWidget(self.saved)
        self.saved_actions = QGridLayout()
        self.open_button = QPushButton()
        self.login_button = QPushButton()
        self.edit_button = QPushButton()
        self.disconnect_button = QPushButton()
        self.hide_button = QPushButton()
        self.translate_saved_actions()
        for button, action in ((self.open_button, self.open_saved), (self.login_button, self.reconnect_saved),
                               (self.edit_button, self.edit_saved), (self.disconnect_button, self.disconnect_saved),
                               (self.hide_button, self.remove_saved)):
            button.clicked.connect(action)
        saved_layout.addLayout(self.saved_actions)
        self.arrange_saved_actions()
        trust_button = QPushButton('SSH-Serverschlüssel prüfen …' if self.de else 'Check SSH host key …')
        trust_button.clicked.connect(self.check_hostkey)
        self.trust_button = trust_button
        saved_layout.addWidget(trust_button)
        self.name = QLineEdit()
        name_row = QHBoxLayout()
        name_row.addWidget(self.name, 1)
        self.save_name = QPushButton(main.tr_key('cloud_save_name'))
        self.save_name.clicked.connect(self.save_display_name)
        name_row.addWidget(self.save_name)
        self.provider = QComboBox()
        # Provider names and protocol abbreviations are Latin even in RTL dialogs.
        # Keep the drop-down arrow clear of the first characters.
        self.provider.setLayoutDirection(Qt.LeftToRight)
        for label, kind in PROVIDERS:
            self.provider.addItem(provider_icon(kind), label, kind)
        for combo in (self.saved, self.provider):
            combo.setMinimumContentsLength(1)
            combo.setSizeAdjustPolicy(QComboBox.AdjustToMinimumContentsLengthWithIcon)
        self.advanced = QPushButton()
        self.advanced.setAutoDefault(False)
        self.advanced.setCheckable(True)
        self.advanced.toggled.connect(self.toggle_advanced)
        provider_row = QHBoxLayout()
        provider_row.addWidget(self.provider, 1)
        provider_row.addWidget(self.advanced)
        layout.addSpacing(6)
        self.setup_heading = QLabel('<b>Verbindung einrichten</b>' if self.de else '<b>Set up connection</b>')
        layout.addWidget(self.setup_heading)
        layout.addLayout(provider_row)
        layout.addLayout(name_row)
        self.provider.currentIndexChanged.connect(self.provider_changed)
        self.icloud_web_button = QPushButton(main.tr_key('icloud_web'))
        self.icloud_web_button.setFlat(True)
        self.icloud_web_button.setAutoDefault(False)
        self.icloud_web_button.clicked.connect(self.open_icloud_web)
        layout.addWidget(self.icloud_web_button)
        self.icloud_web_hint = QLabel(main.tr_key('icloud_hint').format(connect=main.tr_key('icloud_connect')))
        self.icloud_web_hint.setWordWrap(True)
        self.icloud_web_hint.setTextFormat(Qt.PlainText)
        layout.addWidget(self.icloud_web_hint)
        self.google_custom = QCheckBox()
        layout.addWidget(self.google_custom)
        self.google_custom.toggled.connect(self.google_mode_changed)
        self.google_client_id = QLineEdit()
        layout.addWidget(self.google_client_id)
        self.google_client_secret = QLineEdit()
        self.google_client_secret.setEchoMode(QLineEdit.Password)
        layout.addWidget(self.google_client_secret)
        self.google_guide = QPushButton()
        self.google_guide.clicked.connect(self.open_oauth_guide)
        layout.addWidget(self.google_guide)
        self.server_form = ServerForm(self)
        layout.addWidget(self.server_form)
        self.note = QLabel('Direkter Online-Zugriff über rclone/FUSE, ohne Sync-App. Anmeldung öffnet gegebenenfalls den Browser.\n'
                           'Cloud-Zugangsdaten: nur für deinen Benutzer lesbares Profil, keine Schlüsselbund-Verschlüsselung.\n'
                           'Server-Passwörter werden standardmässig im Linux-Schlüsselbund gespeichert. SSH-Keys bleiben in ihrer Datei.\n'
                           'SSH verwendet ~/.ssh/known_hosts; unbekannte/geänderte Hostschlüssel werden abgewiesen.' if self.de else
                           'Direct online access through rclone/FUSE without a sync app. Authentication may open a browser.\n'
                           'Cloud credentials: user-only OpenCommander profile; no keychain encryption.\n'
                           'Server passwords are saved in the Linux keyring by default. SSH keys stay in their file.\n'
                           'SSH uses ~/.ssh/known_hosts and rejects unknown/changed host keys.')
        self.note.setWordWrap(True)
        if os.name == 'nt':
            self.note.setText(self.note.text().replace('rclone/FUSE', 'rclone/WinFsp')
                              .replace('werden standardmässig im Linux-Schlüsselbund gespeichert', 'können in den Windows-Anmeldeinformationen gespeichert werden')
                              .replace('are saved in the Linux keyring by default', 'can be saved in Windows Credential Manager'))
        self.safety = QLabel('OpenCommander prüft Online-Ziele vor Änderungen. Andere Programme können dieselben Dateien gleichzeitig ändern. '
                        'Bei verbundenen Cloud-Diensten verschiebt Entfernen in den Anbieter-Papierkorb.' if self.de else
                        'OpenCommander checks online targets before changes. Other applications can change the same files concurrently. '
                        'For connected cloud providers, Remove moves items to the provider trash.')
        self.safety.setWordWrap(True)
        self.help = QLabel()
        self.help.setWordWrap(True)
        self.help.setSizePolicy(QSizePolicy.Preferred, QSizePolicy.Minimum)
        self.help.setTextFormat(Qt.PlainText)
        layout.addWidget(self.help)
        layout.addWidget(self.note)
        layout.addWidget(self.safety)
        layout.addWidget(self.saved_controls)
        layout.addStretch()
        self.answer = QComboBox()
        self.answer.setEditable(True)
        self.answer.hide()
        layout = outer  # Keep login/progress/cancel reachable while reading long instructions.
        self.auth_field_label = QLabel()
        self.auth_field_label.setTextFormat(Qt.PlainText)
        self.auth_field_label.setBuddy(self.answer)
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
        self.next_button.setStyleSheet(
            'QPushButton:enabled {background: #1755a1; color: white; font-weight: 600;}'
            'QPushButton:hover {background: #1266bb;} QPushButton:focus {border: 2px solid #73bcff;}')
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
        self.browser_button = QPushButton()
        self.browser_button.clicked.connect(self.open_browser)
        self.browser_button.hide()
        layout.addWidget(self.browser_button)
        self.copy_browser_button = QPushButton()
        self.copy_browser_button.clicked.connect(self.copy_browser_url)
        self.copy_browser_button.hide()
        layout.addWidget(self.copy_browser_button)
        self.choose_browser_button = QPushButton()
        self.choose_browser_button.clicked.connect(self.choose_browser)
        self.choose_browser_button.hide()
        layout.addWidget(self.choose_browser_button)
        self.browser_menu = QMenu(self)
        self.cancel_button = QPushButton(main.tr_key('cancel'))
        self.cancel_button.setObjectName('cancelOnlineLogin')
        self.cancel_button.clicked.connect(self.reject)
        footer = QHBoxLayout()
        self.restart_button = QPushButton()
        self.restart_button.clicked.connect(lambda: self.start_new())
        footer.addWidget(self.restart_button)
        footer.addWidget(self.cancel_button)
        layout.addLayout(footer)
        self.default_title = self.windowTitle()
        self.default_note = self.note.text()
        self.default_safety = self.safety.text()
        self.translate_browser_controls()
        self.reload()
        self.provider_changed()

    def discard_unsaved_cloud_login(self):
        profile = self.profile
        if (not profile or profile['kind'] not in CLOUD_KINDS
                or any(row['id'] == profile['id'] for row in self.main.online_profiles)):
            return False
        if profile.get('cloud_keyring'):
            cloud_vault.session_path(self.main.state_dir, profile['id']).unlink(missing_ok=True)
        else:
            server.write_config(self.config, profile['id'], None)
        self.config = self.default_config
        self.pending_keyring = False
        self.pending_drive_check = False
        self.drive_timer.stop()
        self.drive_retry_until = 0
        self.name.setEnabled(True)
        self.next_button.setEnabled(True)
        self.set_client_fields_enabled(True)
        self.saved_controls.setEnabled(True)
        self.profile = None
        return True

    def clear_auth_answer(self):
        # An editable combo with no items keeps its typed text on clear().
        self.answer.clear()
        if editor := self.answer.lineEdit():
            editor.setText('')
            editor.setPlaceholderText('')
        self.answer.hide()
        self.password_default = ''
        self.answer_is_password = False

    def start_new(self, kind=None):
        if self.pending:
            return
        self.discard_unsaved_cloud_login()
        self.state = ''
        self.auth_option_name = ''
        self.icloud_sms_requested_at = None
        self.update_icloud_sms_button()
        self.auth_field_label.hide()
        self.provider.setEnabled(True)
        self.profile = None
        self.connected_profile_id = None
        self.editing_profile = None
        self.server_form.reset()
        self.clear_auth_answer()
        self.status.clear()
        if kind is not None:
            self.provider.setCurrentIndex(self.provider.findData(kind))
        self.provider_changed()
        if self.provider.currentData() in server.SERVER_KINDS:
            self.name.clear()
            self.server_form.mode.setCurrentIndex(self.server_form.mode.findData('password'))

    @property
    def de(self):
        return self.main.language == 'de'

    def resizeEvent(self, event):
        super().resizeEvent(event)
        self.arrange_saved_actions()
        if self.google_custom.isChecked():
            self.reveal_client_fields()

    def arrange_saved_actions(self):
        buttons = (self.open_button, self.login_button, self.edit_button, self.disconnect_button, self.hide_button)
        gap = self.saved_actions.horizontalSpacing()
        # Reserve the scrollbar even when it is currently hidden so wrapping
        # does not oscillate at the threshold as the form changes height.
        margins = self.layout().contentsMargins() + self.scroll.widget().layout().contentsMargins()
        available = (self.width() - margins.left() - margins.right() - 2 * self.scroll.frameWidth()
                     - self.scroll.verticalScrollBar().sizeHint().width())
        widths = [button.sizeHint().width() for button in buttons]
        for columns in (5, 3, 2, 1):
            if sum(max(widths[i::columns]) for i in range(columns)) + gap * (columns - 1) <= available:
                break
        if getattr(self, '_saved_columns', None) == columns:
            return
        self._saved_columns = columns
        for i, button in enumerate(buttons):
            self.saved_actions.removeWidget(button)
            self.saved_actions.addWidget(button, *divmod(i, columns))

    def translate_saved_actions(self):
        def label(key, english, german):
            if self.main.language in ('en', 'de'):
                return german if self.de else english
            return self.main.tr_key(key)

        self.open_button.setText(label('connection_open', 'Open in active pane', 'Im aktiven Bereich öffnen'))
        self.login_button.setText(label('connection_repair', 'Sign in again', 'Erneut anmelden'))
        self.edit_button.setText(label('settings_edit_place', 'Edit', 'Bearbeiten'))
        self.disconnect_button.setText(label('connection_disconnect', 'Disconnect', 'Trennen'))
        self.hide_button.setText(label('settings_remove_shortcut', 'Remove shortcut', 'Verknüpfung entfernen'))

    def translate_browser_controls(self):
        label = self.main.tr_key
        self.advanced.setText(label('oauth_advanced'))
        self.google_custom.setText(label('oauth_custom'))
        self.google_client_secret.setAccessibleName(label('oauth_secret_hint'))
        self.google_client_secret.setPlaceholderText(label('oauth_secret_hint'))
        self.google_guide.setText(label('oauth_guide'))
        self.browser_button.setText(label('oauth_show_browser'))
        self.copy_browser_button.setText(label('oauth_copy_link'))
        self.choose_browser_button.setText(label('open_with'))
        kind = self.provider.currentData()
        self.restart_button.setText(label('icloud_restart' if kind == 'iclouddrive' else 'oauth_restart'))
        if (kind in BROWSER_CLOUDS and not self.pending and not self.state
                and self.next_button.text() == getattr(self, '_browser_label', None)):
            self.set_browser_label(kind)
            if kind == 'drive':
                self.translate_google_setup()

    def set_browser_label(self, kind):
        brand = {'drive': 'Google', 'onedrive': 'Microsoft', 'dropbox': 'Dropbox', 'pcloud': 'pCloud'}[kind]
        self._browser_label = self.main.tr_key('oauth_browser').format(brand=brand)
        if kind == 'drive' and not self.has_bundled_client and not self.google_custom.isChecked():
            if self.de:
                self._browser_label = 'Google im Browser anmelden'
            self._browser_label += ' (rclone)'
        self.next_button.setText(self._browser_label)

    def translate_google_setup(self):
        label = self.main.tr_key
        if self.google_custom.isChecked():
            self.help.setText(label('google_setup_custom'))
        elif self.has_bundled_client:
            self.help.setText(label('google_setup_ready') + ' ' + label('google_setup_browser'))
        else:
            self.help.setText(label('google_setup_browser') + '\n' + label('google_setup_limit'))

    def retranslate_server_fields(self):
        editing_login = (getattr(self, 'editing_profile', None) and not self.pending and not self.state
                         and self.next_button.text() == self.login_button.text())
        self.translate_saved_actions()
        self.translate_browser_controls()
        if editing_login:
            self.next_button.setText(self.login_button.text())
            self.help.setText(self.main.tr_key('place_edit'))
        if self.pending_keyring and not self.pending:
            self.show_pending_store()
        if self.pending_drive_check and not self.pending:
            if self.drive_retry_until:
                self.status.setText(self.main.tr_key('google_list_limit'))
            self.update_drive_retry()
        if self.status.text() == getattr(self, 'edit_hint', None):
            self.show_edit_hint()
        self.arrange_saved_actions()
        self.setLayoutDirection(self.main.layoutDirection())
        self.translate_name_fields(self.provider.currentData())
        self.cancel_button.setText(self.main.tr_key('cancel'))
        self.server_form.retranslate()
        kind = self.provider.currentData()
        if kind in ('ftp', 'webdav') and not self.connected_profile_id and not editing_login:
            self.translate_server_prompt(kind)

    def translate_server_prompt(self, kind):
        self.next_button.setText(self.main.tr_key('connection_connect'))
        self.help.setText(self.main.tr_key('server_ftp_warning' if kind == 'ftp' else 'server_webdav_help'))

    def translate_name_fields(self, kind):
        self.name.setPlaceholderText(self.main.tr_key('cloud_display_name' if kind in BROWSER_CLOUDS else 'server_name'))
        self.name.setAccessibleName(self.name.placeholderText())
        self.save_name.setText(self.main.tr_key('cloud_save_name'))

    def reload(self, select_id=None):
        current = self.saved.currentData()
        selected = select_id or (current or {}).get('id')
        self.saved.clear()
        for profile in self.main.online_profiles:
            self.saved.addItem(provider_icon(profile.get('kind')), profile['name'], profile)
            if profile['id'] == selected:
                self.saved.setCurrentIndex(self.saved.count() - 1)
        has_profiles = self.saved.count() > 0
        self.saved_controls.setVisible(has_profiles)
        self.update_save_name()

    def display_name_target(self):
        selected = self.saved.currentData()
        kind = self.provider.currentData()
        if not selected or selected['kind'] != kind or selected not in self.main.online_profiles:
            return None
        if kind in server.SERVER_KINDS:
            return selected if self.server_form.identifier == selected['id'] else None
        return selected if selected == getattr(self, 'editing_profile', None) else None

    def update_save_name(self):
        self.save_name.setVisible(self.display_name_target() is not None)

    def show_pending_store(self):
        self.status.setText(self.main.tr_key('cloud_store_pending'))
        self.next_button.setText(self.main.tr_key('retry_transfer_storage'))
        self.note.setText(self.main.tr_key('cloud_vault_note'))

    def set_client_fields_enabled(self, enabled):
        for field in (self.advanced, self.google_custom, self.google_client_id, self.google_client_secret, self.google_guide):
            field.setEnabled(enabled)

    def work(self, callback, after):
        if self.pending:
            return
        from .ui import Task
        self.pending = True
        if self.provider.currentData() in BROWSER_CLOUDS:
            self.restart_button.show()
        self.update_icloud_sms_button()
        self.cancel = threading.Event()
        self.clear_browser_url()
        self.progress.show()
        self.next_button.setEnabled(False)
        self.saved_controls.setEnabled(False)
        self.provider.setEnabled(False)
        self.server_form.setEnabled(False)
        self.answer.setEnabled(False)
        self.icloud_web_button.setEnabled(False)
        self.set_client_fields_enabled(False)
        self.status.setText('Bitte warten … / Please wait …')
        task = Task(callback)
        def done(value, error):
            self.pending = False
            self.clear_browser_url()
            if self.cancel.is_set():
                try:
                    if self.discard_unsaved_cloud_login():
                        self.start_new()
                        error = RuntimeError('Abgebrochen / Cancelled')
                except (OSError, configparser.Error):
                    error = RuntimeError('Anmeldeversuch konnte nicht bereinigt werden. / Could not discard the sign-in attempt.')
            if isinstance(error, BrowserLoginError):
                try:
                    self.start_new()
                except (OSError, configparser.Error):
                    error = RuntimeError('Anmeldeversuch konnte nicht bereinigt werden. / Could not discard the sign-in attempt.')
            self.progress.hide()
            self.next_button.setEnabled(True)
            # Retry belongs to the already authorised account. Switching
            # providers here would present a different account for that retry.
            waiting_for_store = self.pending_keyring and bool(error)
            self.saved_controls.setEnabled(not waiting_for_store)
            self.provider.setEnabled(not waiting_for_store)
            self.server_form.setEnabled(True)
            self.answer.setEnabled(True)
            self.icloud_web_button.setEnabled(True)
            self.set_client_fields_enabled(not waiting_for_store)
            if self.pending_drive_check and error:
                self.drive_check_failed(error)
                return
            if waiting_for_store:
                self.show_pending_store()
                self.update_icloud_sms_button()
                return
            message = self.main.tr_key(error.key) if isinstance(error, server.WebDAVConnectionError) else str(error or '')
            self.status.setText(self.icloud_error_text(error) if isinstance(error, ICloudLoginError) else message)
            if isinstance(error, FuseUnavailable):
                if self.isVisible() and not self.main.closing:
                    show_fuse_setup(self, self.main, error, lambda: self.work(callback, after))
                return
            if isinstance(error, ICloudLoginError):
                self.apply_icloud_wait(error)
            expired = error and ('Authentication timed out' in str(error) or 'Sign-in timed out' in str(error))
            if error and self.profile and self.state and (self.profile['kind'] in ('iclouddrive', 'pcloud') or expired):
                # Fatal backend sign-in failures cannot resume an advanced-option
                # state as though it were another password question.
                self.state = ''
                self.auth_option_name = ''
                self.auth_field_label.hide()
                self.clear_auth_answer()
                self.provider_changed()
            self.update_icloud_sms_button()
            if not error:
                after(value)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def check_drive(self):
        from . import cloud_listing, cloud_trash

        identifier = self.profile['id']
        config = self.config
        self.pending_drive_check = True
        self.name.setEnabled(False)
        self.drive_timer.stop()
        self.drive_retry_until = 0

        def probe():
            validate(config, identifier, expected_kind='drive')
            binary = rclone_runtime.binary()
            if not binary:
                raise RuntimeError('Cloud backend unavailable')
            command = [binary, '--config', str(config), '--ask-password=false', 'lsjson',
                       '--no-mimetype', '--contimeout', '5s', '--timeout', '10s',
                       '--retries', '1', '--low-level-retries', '1', '--', identifier + ':']
            # An empty root is valid. Do not keep names or metadata from this check.
            cloud_listing.query(command, self.cancel, time.monotonic() + 25,
                                environment=cloud_trash.environment(), kind='drive')

        def verified(_result):
            self.pending_drive_check = False
            self.name.setEnabled(True)
            self.question({}, drive_checked=True)

        self.work(probe, verified)

    def drive_check_failed(self, error):
        from . import cloud_listing
        if isinstance(error, CloudSetupError) or (
                isinstance(error, cloud_listing.CloudError) and error.authentication):
            self.start_new('drive')
            self.status.setText(self.main.tr_key('connection_needs_login'))
            return
        self.provider.setEnabled(False)
        self.saved_controls.setEnabled(False)
        self.set_client_fields_enabled(False)
        if isinstance(error, cloud_listing.GoogleRequestLimit):
            self.drive_retry_until = time.monotonic() + error.cooldown
            self.help.clear()
            self.status.setText(self.main.tr_key('google_list_limit'))
            self.drive_timer.start()
        elif isinstance(error, cloud_listing.ProviderNotice):
            self.status.setText(str(error))
        else:
            self.status.setText(self.main.tr_key('connection_unavailable'))
        self.update_drive_retry()
        self.scroll.ensureWidgetVisible(self.status)

    def update_drive_retry(self):
        if not self.pending_drive_check or self.pending:
            return
        remaining = max(0, int(self.drive_retry_until - time.monotonic() + 0.999))
        self.next_button.setEnabled(remaining == 0)
        self.next_button.setText(self.main.tr_key('media_retry') + (f' ({remaining} s)' if remaining else ''))
        if not remaining:
            self.drive_timer.stop()

    def next(self):
        if self.pending or (self.provider.currentData() == 'iclouddrive' and time.monotonic() < self.icloud_retry_until):
            return
        if self.pending_drive_check:
            if time.monotonic() >= self.drive_retry_until:
                self.check_drive()
            return
        if self.pending_keyring:
            self.question({})
            return
        if not self.state and self.connected_profile_id:
            self.open_saved()
            return
        if self.state and self.profile and self.profile['kind'] == 'drive' and self.auth_option_name == 'config_shared_client_id':
            if self.answer.currentData() == 'false':
                # rclone asks for a client after No. Generic automatic defaults
                # would submit empty values and return to the same warning.
                self.state = ''
                self.auth_option_name = ''
                self.provider.setEnabled(True)
                self.answer.hide()
                self.google_custom.setChecked(True)
                self.provider_changed()
                self.status.setText('Google-Client-ID und Client-Secret eingeben. Die Anleitung oben erklärt die Einrichtung.' if self.de else
                                    'Enter your Google client ID and client secret. Use the guide above to set them up.')
                self.google_client_id.setFocus()
                return
        editing = getattr(self, 'editing_profile', None)
        if not self.state and editing and editing['kind'] not in server.SERVER_KINDS and self.provider.currentData() == editing['kind']:
            if self.display_name_target() is None:
                self.status.setText(self.main.tr_key('connection_changed'))
                return
            self.reconnect_saved()
            return
        if not self.state:
            kind = self.provider.currentData()
            if kind in server.SERVER_KINDS:
                self.connect_server()
                return
            self.discard_unsaved_cloud_login()
            self.config = self.default_config
            self.profile = dict(id='oc_' + uuid.uuid4().hex, name=self.name.text().strip() or self.provider.currentText(), kind=kind)
            self.cloud_auth = kind in CLOUD_KINDS
            self.shared_drive_request = None
            arguments = ['config', 'create', self.profile['id'], 'ftp' if kind == 'ftps' else kind,
                         '--non-interactive']
            if kind not in BROWSER_CLOUDS:
                arguments += ['--all']
            if kind == 'ftps':
                arguments += ['explicit_tls', 'true']
            if kind == 'sftp':
                arguments += ['known_hosts_file', str(Path.home() / '.ssh/known_hosts')]
            client_id = self.google_client_id.text().strip() if kind == 'drive' else ''
            client_secret = self.google_client_secret.text() if kind == 'drive' else ''
            if kind == 'drive' and self.google_custom.isChecked() and not self.valid_google_fields():
                return
            if kind == 'drive':
                from .public_oauth import select_client
                client_id, client_secret = select_client(client_id, client_secret)
                if not client_id and not client_secret:
                    # The button explicitly names rclone. Only this new login
                    # may answer its shared-client question, and only once.
                    self.shared_drive_request = self.profile['id']
            from .public_oauth import select_native
            try:
                if kind in ('onedrive', 'dropbox') and self.google_custom.isChecked() and not self.google_client_id.text().strip():
                    raise ValueError('Client-ID / App key eingeben / Enter the public application ID')
                native = select_native(kind, self.google_client_id.text().strip()) if kind in ('onedrive', 'dropbox') else None
            except ValueError as error:
                self.status.setText(str(error)); return
            self.native_authenticated = False
            self.google_client_secret.clear()
            def start():
                if self.cloud_auth:
                    if getattr(self.main, 'use_cloud_keyring', False):
                        self.config = cloud_vault.begin(self.main.state_dir, self.profile)
                    rclone_runtime.ensure_cloud_backend(self.cancel)
                if native:
                    native_login(self.config, self.profile['id'], kind, native, self.cancel,
                                 lambda url: self.browser_requested.emit(self.cancel, url))
                    value = command_json(self.config, ['config', 'update', self.profile['id'], '--non-interactive'], self.cancel)
                    value['_oc_native_authenticated'] = True
                    return value
                if kind == 'drive' and (client_id or client_secret):
                    save_drive_client(self.config, self.profile['id'], client_id, client_secret)
                    return command_json(self.config, ['config', 'update', self.profile['id'], '--non-interactive'], self.cancel)
                return command_json(self.config, arguments, self.cancel)
            self.work(start, self.question)
            if self.cloud_auth:
                self.status.setText('Anmeldung wird vorbereitet; aktuelles Backend wird bei Bedarf geladen … / Preparing sign-in …')
        else:
            answer = (str(self.answer.currentData()) if self.answer.currentData() is not None and
                      self.answer.currentText() == self.answer.itemText(self.answer.currentIndex()) else self.answer.currentText())
            self.continue_auth(answer)

    def confirm_ftp(self):
        box = QMessageBox(QMessageBox.Warning, 'FTP', self.main.tr_key('server_ftp_warning'),
                          QMessageBox.Yes | QMessageBox.No, self)
        box.setTextFormat(Qt.PlainText)
        box.button(QMessageBox.Yes).setText(self.main.tr_key('connection_connect'))
        box.button(QMessageBox.No).setText(self.main.tr_key('cancel'))
        box.setDefaultButton(QMessageBox.No)
        box.setEscapeButton(QMessageBox.No)
        return box.exec() == QMessageBox.Yes

    def connect_server(self):
        if self.server_form.identifier and self.display_name_target() is None:
            self.status.setText(self.main.tr_key('connection_changed'))
            return
        self.config = self.default_config
        kind = self.provider.currentData()
        try:
            section, extra = self.server_form.values(kind)
        except (ValueError, OSError) as error:
            self.status.setText(str(error))
            return
        webdav = kind == 'webdav'
        if webdav:
            endpoint = urlsplit(section['url'])
            default_name = 'WebDAV — ' + endpoint.netloc + endpoint.path.rstrip('/')
        else:
            default_name = section['user'] + '@' + section['host']
        profile = dict(id=self.server_form.identifier or 'oc_' + uuid.uuid4().hex,
                       name=self.name.text().strip() or default_name, kind=kind, **extra)
        secret = self.server_form.secret.text()
        existing_secret = self.server_form.existing_secret
        if webdav:
            identity = ('webdav_url', 'webdav_user', 'auth_mode', 'tls_ca_path', 'tls_ca_sha256')
            matching = [row for row in self.main.online_profiles if row['kind'] == 'webdav' and
                        all(profile.get(key) == row.get(key) for key in identity)]
            duplicate_key = 'webdav_already_saved' if extra['auth_mode'] == 'password' else None
        else:
            parser = configparser.ConfigParser(interpolation=None)
            try:
                parser.read(self.config, encoding='utf-8')
            except (configparser.Error, UnicodeError):
                self.status.setText(self.main.tr_key('connection_changed'))
                return
            identity = server.file_server_identity(profile, section)
            matching = [row for row in self.main.online_profiles
                        if row['kind'] == kind and parser.has_section(row['id']) and
                        server.file_server_identity(row, parser[row['id']]) == identity]
            duplicate_key = 'server_already_saved'
        same_profile = any(row['id'] == profile['id'] for row in matching)
        if duplicate_key and matching and not same_profile:
            self.start_new(kind)
            if len(matching) == 1:
                self.reload(matching[0]['id'])
            else:
                self.saved.setCurrentIndex(-1)
            self.status.setText(self.main.tr_key(duplicate_key))
            return
        if self.server_form.identifier and (not same_profile or
                                            (webdav and extra['auth_mode'] == 'token' and secret)):
            # A different endpoint or bearer identity must not retarget queued work.
            profile['id'] = 'oc_' + uuid.uuid4().hex
            profile['name'] = self.new_sign_in_name(profile['name'])
            existing_secret = False
        if kind == 'ftp' and not self.confirm_ftp():
            return
        if remote_location(mount_path(self.main.state_dir, profile['id'])):
            self.status.setText('Vor Änderungen an der Anmeldung bitte Trennen wählen / Disconnect before editing login')
            return
        if any(c in secret for c in '\r\n\x00'):
            self.status.setText('Passwort/Passphrase darf keinen Zeilenumbruch enthalten / Credentials cannot contain newlines')
            return
        desktop = (webdav and self.server_form.desktop_login.isChecked()
                   and server.desktop_webdav_supported(profile))
        if desktop:
            profile['desktop_webdav'] = True
        use_existing = not desktop and not secret and existing_secret and self.server_form.loaded_mode == extra['auth_mode']
        remember = (not desktop and self.server_form.remember.isChecked() and extra['auth_mode'] != 'agent'
                    and (bool(secret) or use_existing))
        if extra['secret_required'] and not secret and not use_existing and not desktop:
            self.status.setText('Zugriffstoken eingeben / Enter access token' if extra['auth_mode'] == 'token' else
                                'Passwort/Passphrase eingeben / Enter password or passphrase')
            return
        target_pane = self.main.active
        generation = target_pane.generation

        def save_and_open():
            def save():
                if self.cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                if desktop:
                    password = server.desktop_webdav_login(self.main.state_dir, profile, section)
                else:
                    password = server.keyring(self.main.state_dir, profile['id'], 'lookup') if use_existing else secret
                if password is None and extra['auth_mode'] != 'agent':
                    raise RuntimeError('Passwort/Passphrase erneut eingeben / Enter credentials again')
                if webdav:
                    executable = rclone_runtime.ensure_cloud_backend(self.cancel)
                    server.check_webdav(executable, profile, section, password, self.cancel)
                elif kind == 'ftps':
                    executable = rclone_runtime.binary() or rclone_runtime.ensure_cloud_backend(self.cancel)
                    server.check_ftps(executable, profile, section, password, self.cancel)
                if remember:
                    server.keyring(self.main.state_dir, profile['id'], 'store', password)
                elif existing_secret and not desktop:
                    server.keyring(self.main.state_dir, profile['id'], 'clear')
                if self.cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                server.write_config(self.config, profile['id'], section)
                profile['remember_secret'] = remember or desktop
                return None if desktop else password
            def saved(password):
                self.server_form.secret.clear()
                if not hasattr(self.main, 'server_secrets'):
                    self.main.server_secrets = {}
                if desktop:
                    self.main.server_secrets.pop(profile['id'], None)
                else:
                    self.main.server_secrets[profile['id']] = password
                self.main.online_profiles = [row for row in self.main.online_profiles if row['id'] != profile['id']] + [profile]
                self.main.save_online_profiles()
                self.reload()
                self.saved.setCurrentIndex(self.saved.findData(profile))
                self.server_form.identifier = profile['id']
                self.update_save_name()
                self.server_form.existing_secret = remember
                self.server_form.loaded_mode = profile['auth_mode']
                self.server_form.secret.setPlaceholderText('Leer = gespeicherte Anmeldung verwenden' if remember else '')
                def opened(path):
                    if self.main.active is target_pane and target_pane.generation == generation:
                        self.main.connection_opened(path, target_pane)
                    else:
                        self.main.update_places()
                    self.status.setText('Verbunden: ' + profile['name'])
                self.work(lambda: mount_profile(self.main, profile, self.cancel), opened)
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
            self.status.setText('Bitte ein Laufwerk auswählen. / Select a drive to continue.')
            self.answer.setFocus()
            return
        if self.profile['kind'] == 'iclouddrive':
            field = self.auth_option_name
            if field in ('apple_id', 'config_2fa', 'config_2fa_sms', 'config_2fa_phone'):
                answer = answer.strip()
            missing = not answer and not (field == 'password' and getattr(self, 'password_default', ''))
            if missing and field in ('apple_id', 'password', 'config_2fa', 'config_2fa_sms', 'config_2fa_phone'):
                self.status.setText(self.main.tr_key('icloud_required').format(field=self.main.tr_key('icloud_' + field)))
                self.answer.setFocus()
                return
        arguments = ['config', 'update', self.profile['id'], '--continue', '--non-interactive', '--state', self.state if state is None else state]
        if self.profile['kind'] not in BROWSER_CLOUDS:
            arguments += ['--all']
        password_result = getattr(self, 'answer_is_password', False)
        if password_result and not answer and getattr(self, 'password_default', ''):
            answer = self.password_default
            password_result = False  # Reuse the existing stored value verbatim.
        if self.answer.lineEdit():
            self.answer.lineEdit().clear()
        def authenticate():
            cancel = self.cancel
            return command_json(self.config, arguments, cancel, result=answer, timeout=600,
                                browser_callback=lambda url: self.browser_requested.emit(cancel, url),
                                password_result=password_result)
        self.work(authenticate, self.question)
        if self.profile['kind'] in BROWSER_CLOUDS and answer == 'true':
            self.status.setText('Bitte im Browser anmelden. Das Fenster bleibt währenddessen geöffnet. / Sign in in your browser.')

    def icloud_error_text(self, error):
        translated = self.main.tr_key(error.key)
        return str(error) if translated == error.key else translated

    def apply_icloud_wait(self, error):
        if error.retry_seconds:
            self.icloud_retry_until = time.monotonic() + error.retry_seconds

    def update_icloud_sms_button(self):
        waiting = self.provider.currentData() == 'iclouddrive' and time.monotonic() < self.icloud_retry_until
        if self.icloud_retry_until and not self.pending:
            self.next_button.setEnabled(not waiting)
            if waiting:
                seconds = max(1, int(self.icloud_retry_until - time.monotonic() + 0.999))
                self.next_button.setText(f"{self.main.tr_key('icloud_connect')} ({seconds} s)")
            elif self.provider.currentData() == 'iclouddrive' and not self.state:
                self.icloud_retry_until = 0
                self.next_button.setText(self.main.tr_key('icloud_connect'))
                self.status.clear()
        available = bool(self.profile and self.profile['kind'] == 'iclouddrive' and (
            self.auth_option_name == 'config_2fa' and self.state == '2fa_do' or
            self.auth_option_name == 'config_2fa_sms' and re.fullmatch(r'2fa_sms_\d+_(sms|voice)', self.state)))
        self.icloud_sms_button.setVisible(available)
        remaining = max(0, 30 - int(time.monotonic() - self.icloud_sms_requested_at)) if self.icloud_sms_requested_at is not None else 0
        caption = self.main.tr_key('icloud_resend' if self.auth_option_name == 'config_2fa_sms' else 'icloud_sms')
        self.icloud_sms_button.setText(caption + (f' ({remaining} s)' if remaining else ''))
        self.icloud_sms_button.setEnabled(available and not self.pending and not remaining)
        if waiting or (available and remaining):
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

    @Slot(object, str)
    def browser_ready(self, cancel, url):
        if cancel is self.cancel and self.pending and not cancel.is_set():
            self.browser_url = url
            self.browser_button.show()
            self.copy_browser_button.show()
            self.open_browser()

    def open_browser(self):
        if not self.pending or self.cancel.is_set() or not self.browser_url:
            return
        self.open_browser_url(self.browser_url, private=True)

    def choose_browser(self):
        from .integrations import invoke
        from .ui import Task

        cancel, url = self.cancel, self.browser_url

        def current():
            return self.pending and self.cancel is cancel and not cancel.is_set() and self.browser_url == url

        if not url or not current():
            return

        def launch(identifier):
            if not current():
                return
            task = Task(lambda: not cancel.is_set() and invoke('open-sign-in', {'url': url, 'app': identifier}))

            def done(opened, error):
                if current() and (error or not opened):
                    self.status.setText(self.main.tr_key('provider_browser_failed'))

            task.signals.result.connect(done, Qt.QueuedConnection)
            self.main.start_background(task)

        def populate(apps, error):
            if not current():
                return
            self.browser_menu.clear()
            if error or not apps:
                self.status.setText(self.main.tr_key('provider_browser_failed'))
                return
            for app in apps:
                action = self.browser_menu.addAction(app['name'].replace('&', '&&'))
                action.triggered.connect(lambda checked=False, identifier=app['id']: launch(identifier))
            button = self.choose_browser_button
            self.browser_menu.popup(button.mapToGlobal(button.rect().bottomLeft()))

        task = Task(lambda: invoke('sign-in-browsers'))
        task.signals.result.connect(populate, Qt.QueuedConnection)
        self.main.start_background(task)

    def copy_browser_url(self):
        if self.pending and not self.cancel.is_set() and self.browser_url:
            QApplication.clipboard().setText(self.browser_url)

    def clear_browser_url(self):
        clipboard = QApplication.clipboard()
        if self.browser_url and clipboard.text() == self.browser_url:
            clipboard.clear()
        self.browser_url = None
        self.browser_button.hide()
        self.copy_browser_button.hide()
        self.choose_browser_button.hide()
        self.browser_menu.hide()

    def open_icloud_web(self):
        if self.pending or self.provider.currentData() != 'iclouddrive':
            return
        # Browser feedback belongs beside the web button, even when launching fails.
        guidance = self.status.text()
        if self.open_browser_url('https://www.icloud.com/iclouddrive/'):
            self.icloud_web_hint.setText(self.main.tr_key('icloud_opened').format(connect=self.main.tr_key('icloud_connect')))
        else:
            self.icloud_web_hint.setText(self.status.text())
            self.status.setText(guidance)

    def open_browser_url(self, url, *, private=False):
        # Qt requests an XDG activation token from the focused Wayland window.
        # Restore host libraries for the desktop launcher in packaged builds.
        keys = ('LD_LIBRARY_PATH', 'QT_PLUGIN_PATH', 'QT_QPA_PLATFORM_PLUGIN_PATH')
        previous = {key: os.environ.get(key) for key in keys}
        env = host_environment()
        previous_handler = None

        def handle_message(kind, context, message):
            # Qt may include the one-time address in a launcher diagnostic.
            message = message.replace(url, '[sign-in link]')
            if previous_handler is not None:
                previous_handler(kind, context, message)
            elif sys.stderr is not None:
                print(qFormatLogMessage(kind, context, message), file=sys.stderr, flush=True)

        if private:
            previous_handler = qInstallMessageHandler(handle_message)
        try:
            for key in keys:
                if key in env:
                    os.environ[key] = env[key]
                else:
                    os.environ.pop(key, None)
            opened = QDesktopServices.openUrl(QUrl(url))
        finally:
            if private:
                qInstallMessageHandler(previous_handler)
            for key, value in previous.items():
                if value is None:
                    os.environ.pop(key, None)
                else:
                    os.environ[key] = value
        if not opened and private and self.browser_url == url and self.pending:
            self.status.setText(self.main.tr_key('provider_browser_failed'))
            if sys.platform == 'linux':
                self.choose_browser_button.show()
        elif not opened:
            self.status.setText('Browser konnte nicht geöffnet werden. Bitte Standardbrowser prüfen und erneut versuchen.' if self.de else
                                'Could not open browser. Check your default browser and try again.')
        return opened

    def position_setup(self):
        self.scroll.verticalScrollBar().setValue(0)

    def toggle_advanced(self, expanded):
        if not expanded:
            self.google_custom.setChecked(False)
        self.provider_changed()

    def reveal_client_fields(self):
        # Wait for the scroll area to lay out the newly visible rows.
        def reveal():
            if self.google_custom.isVisible() and self.google_custom.isChecked():
                field = self.google_client_secret if self.google_client_secret.isVisible() else self.google_client_id
                # A line edit's cursor rect is smaller than the full control.
                self.scroll.ensureVisible(0, field.geometry().bottom(), 0, self.google_guide.sizeHint().height() + 12)
        QTimer.singleShot(0, self, reveal)

    def valid_google_fields(self):
        try:
            validate_drive_client(self.google_client_id.text().strip(), self.google_client_secret.text())
        except ValueError:
            self.status.setText(self.main.tr_key('google_client_pair'))
            return False
        return True

    def google_mode_changed(self, checked):
        if checked:
            self.advanced.setChecked(True)
        else:
            self.google_client_id.clear()
            self.google_client_secret.clear()
        self.provider_changed()
        if checked:
            self.reveal_client_fields()

    def open_oauth_guide(self):
        urls = {'drive': 'https://rclone.org/drive/#making-your-own-client-id',
                'onedrive': 'https://learn.microsoft.com/en-us/entra/identity-platform/scenario-desktop-app-configuration',
                'dropbox': 'https://developers.dropbox.com/oauth-guide'}
        if self.provider.currentData() in urls:
            QDesktopServices.openUrl(QUrl(urls[self.provider.currentData()]))

    def provider_changed(self, *args):
        if self.state or self.pending:
            return
        self.connected_profile_id = None
        kind = self.provider.currentData()
        for control in (self.note, self.safety, self.restart_button):
            control.setVisible(kind != 'webdav')
        apple = kind == 'iclouddrive'
        if self.icloud_retry_until and not apple:
            self.update_icloud_sms_button()
        self.setWindowTitle(self.main.tr_key('icloud_title') if apple else self.default_title)
        self.note.setText(self.main.tr_key('icloud_storage') if apple else self.default_note)
        self.safety.setText(self.main.tr_key('icloud_changes') if apple else self.default_safety)
        self.restart_button.setText(self.main.tr_key('icloud_restart' if apple else 'oauth_restart'))
        self.icloud_web_button.setVisible(apple)
        self.icloud_web_hint.setVisible(apple)
        if apple:
            self.icloud_web_hint.setText(self.main.tr_key('icloud_hint').format(connect=self.main.tr_key('icloud_connect')))
        if getattr(self, '_client_provider', kind) != kind:
            QTimer.singleShot(0, self, self.position_setup)
            self.google_client_id.clear()
            self.google_client_secret.clear()
            self.google_custom.blockSignals(True)
            self.google_custom.setChecked(False)
            self.google_custom.blockSignals(False)
            self.advanced.blockSignals(True)
            self.advanced.setChecked(False)
            self.advanced.blockSignals(False)
        self._client_provider = kind
        from .public_oauth import bundled_client, native_client
        has_bundled_client = bundled_client() is not None if kind == 'drive' else native_client(kind) is not None
        self.has_bundled_client = has_bundled_client
        oauth_kind = kind in ('drive', 'onedrive', 'dropbox')
        brand = {'drive': 'Google', 'onedrive': 'Microsoft', 'dropbox': 'Dropbox'}.get(kind, '')
        self.translate_name_fields(kind)
        self.update_save_name()
        self.advanced.setVisible(oauth_kind)
        self.google_custom.setVisible(oauth_kind and self.advanced.isChecked())
        if kind in BROWSER_CLOUDS:
            self.restart_button.setVisible(bool(self.profile or getattr(self, 'editing_profile', None)))
            self.note.setText('OpenCommander speichert den Zugang in deinem lokalen Benutzerprofil ohne Schlüsselbund-Verschlüsselung.' if self.de else
                              'OpenCommander saves access in your local user profile without keyring encryption.')
            self.safety.setVisible(self.advanced.isChecked())
        if kind in CLOUD_KINDS and getattr(self.main, 'use_cloud_keyring', False):
            self.note.setText(self.main.tr_key('cloud_vault_note'))
        expert = oauth_kind and self.google_custom.isChecked()
        self.google_client_id.setVisible(expert)
        self.google_client_secret.setVisible(expert and kind == 'drive')
        self.google_guide.setVisible(expert)
        self.google_client_id.setPlaceholderText('Dropbox App Key' if kind == 'dropbox' else f'{brand} – Client-ID')
        self.google_client_id.setAccessibleName(self.google_client_id.placeholderText())
        self.trust_button.hide()
        self.server_form.setVisible(kind in server.SERVER_KINDS)
        self.server_form.protocol_changed(kind)
        if kind == 'pcloud':
            self.set_browser_label(kind)
            self.help.setText('Melde dich bei pCloud an und bestätige den Dateizugriff. Dein pCloud-Konto bestimmt die Datenregion. '
                              'Nach einem Neustart öffnest du die gespeicherte Verbindung unter Orte.' if self.de else
                              'Sign in to pCloud and approve file access. Your pCloud account determines the data region. '
                              'After a restart, open the saved connection under Locations.')
        elif kind in BROWSER_CLOUDS:
            self.set_browser_label(kind)
            if kind == 'drive':
                self.translate_google_setup()
            elif expert:
                self.help.setText('Nur für Entwickler. Die App verwendet PKCE mit der Rückleitungsadresse http://localhost:53682/.' if self.de else
                                  'For developers only. The app uses PKCE with the redirect URI http://localhost:53682/.')
            else:
                intro = ''
                if has_bundled_client:
                    intro = ('OpenCommander ist bereits eingerichtet. ' if self.de else 'OpenCommander is already configured. ')
                self.help.setText(intro + (
                    f'Melde dich im Browser mit deinem {brand}-Konto an und erlaube den Zugriff. '
                    'Nach einem Neustart findest du die Verbindung unter „Orte“.' if self.de else
                    f'Sign in with your {brand} account in the browser and allow access. '
                    'After a restart, find the saved connection under Locations.'))
        elif kind == 'iclouddrive':
            self.next_button.setText(self.main.tr_key('icloud_connect'))
            self.update_icloud_sms_button()
            self.help.setText(self.main.tr_key('icloud_help').format(sms=self.main.tr_key('icloud_sms')))
        elif kind in ('ftp', 'webdav'):
            self.translate_server_prompt(kind)
        else:
            self.next_button.setText('Verbinden und öffnen' if self.de else 'Connect and open')
            self.help.setText('Server, Benutzer und Anmeldung eingeben. SFTP ist verschlüsselt und unterstützt Passwort, SSH-Key und SSH-Agent. '
                              'Verschlüsselte OpenSSH-Keys werden für eine Stunde im bestehenden SSH-Agent entsperrt. '
                              'FTPS prüft TLS-Zertifikate; FTP ist unverschlüsselt. Reine SCP-Server ohne SFTP werden nicht unterstützt. '
                              'Die Verbindung bleibt gespeichert; ohne Schlüsselbund wird die Anmeldung nach Neustart erneut abgefragt.' if self.de else
                              'Enter server, user and credentials. SFTP supports password, private key or SSH agent. '
                              'Encrypted OpenSSH keys are unlocked in your existing SSH agent for one hour. '
                              'FTPS validates TLS certificates; FTP is unencrypted. SCP-only servers are unsupported. '
                              'Connections are saved; credentials are requested again after restarting unless saved in the keyring.')

    def check_saved_cloud_match(self, value):
        from .cloud_account import matching_connection

        kind = self.profile['kind']
        profile_id, config = self.profile['id'], self.config
        directory = self.profile.get('remote_directory', '')
        candidates = [
            (row['id'], cloud_vault.session_path(self.main.state_dir, row['id'])
             if row.get('cloud_keyring') else self.default_config)
            for row in self.main.online_profiles
            if row['kind'] == kind and row['id'] != profile_id and row.get('remote_directory', '') == directory
            and (not row.get('cloud_keyring') or re.fullmatch(r'oc_[A-Za-z0-9]+', row['id']))
        ]
        if not candidates:
            return False

        def checked(identifier):
            if identifier is not None and any(row['id'] == identifier for row in self.main.online_profiles):
                try:
                    self.start_new(kind)
                except (OSError, configparser.Error):
                    self.status.setText(cloud_vault.UNAVAILABLE)
                    return
                self.connected_profile_id = identifier
                self.reload(select_id=identifier)
                self.next_button.setText(self.main.tr_key('connection_open'))
                self.status.setText(self.main.tr_key('server_already_saved'))
            else:
                self.question(value, drive_checked=True, duplicate_checked=True)

        locks = self.main.__dict__.setdefault('cloud_renewal_locks', {})
        self.work(lambda: matching_connection(kind, config, profile_id, candidates, self.cancel,
                                              renewal_locks=locks), checked)
        return True

    def question(self, value, *, persisted=False, drive_checked=False, duplicate_checked=False):
        if value.get('_oc_native_authenticated'):
            self.native_authenticated = True
        # An error can include another prompt even when this sign-in is over.
        if value.get('Error') and (failure := browser_login_failure(self.profile['kind'], value['Error'])):
            try:
                self.start_new()
            except (OSError, configparser.Error):
                self.status.setText('Anmeldeversuch konnte nicht bereinigt werden. / Could not discard the sign-in attempt.')
            else:
                self.status.setText(str(failure))
            return
        apple_error = (ICloudLoginError(value['Error']) if value.get('Error')
                       and self.profile['kind'] == 'iclouddrive' else None)
        code_retry = (apple_error and apple_error.key == 'icloud_error_rejected'
                      and (value.get('Option') or {}).get('Name') in ('config_2fa', 'config_2fa_sms')
                      and re.search(r'(?i)(?:invalid|incorrect|wrong) (?:verification |sms |security )?code', str(value['Error'])))
        restart = apple_error and apple_error.key != 'icloud_error_failed' and not code_retry
        if value.get('Error') and (restart or not value.get('State') or not value.get('Option')):
            if apple_error:
                self.apply_icloud_wait(apple_error)
                self.password_default = ''
                self.answer_is_password = False
                self.icloud_sms_requested_at = None
            self.status.setText(self.icloud_error_text(apple_error) if apple_error else
                                'Anmeldung nicht abgeschlossen. „Neue Anmeldung beginnen“ wählen und den neuen Browser-Tab verwenden. / Start a new sign-in and use the new browser tab.')
            if self.profile['kind'] in CLOUD_KINDS:
                self.state = ''
                self.auth_option_name = ''
                self.auth_field_label.hide()
                self.clear_auth_answer()
                self.update_icloud_sms_button()
                self.provider_changed()
            self.provider.setEnabled(not bool(self.state))
            return
        self.state = value.get('State', '')
        self.provider.setEnabled(not bool(self.state))
        if not self.state:
            self.auth_option_name = ''
            self.icloud_sms_requested_at = None
            self.update_icloud_sms_button()
            self.auth_field_label.hide()
            if self.profile['kind'] == 'pcloud':
                try:
                    validate(self.config, self.profile['id'], expected_kind='pcloud')
                except (CloudSetupError, configparser.Error, OSError):
                    self.clear_auth_answer()
                    self.provider_changed()
                    self.status.setText('pCloud-Anmeldung unvollständig. Bitte im Browser erneut anmelden.' if self.de else
                                        'pCloud sign-in is incomplete. Sign in again in your browser.')
                    return
            if (self.cloud_auth and self.profile['kind'] == 'drive' and not drive_checked
                    and not persisted and not self.pending_keyring):
                self.check_drive()
                return
            if (sys.platform == 'linux' and self.cloud_auth and not duplicate_checked and not persisted and
                    not self.pending_keyring and self.check_saved_cloud_match(value)):
                return
            if self.profile.get('cloud_keyring') and not persisted:
                self.pending_keyring = True
                self.next_button.setText(self.main.tr_key('retry_transfer_storage'))
                profile = dict(self.profile)
                self.work(lambda: cloud_vault.save(self.main.state_dir, profile),
                          lambda _: self.question(value, persisted=True))
                return
            self.pending_keyring = False
            self.config = self.default_config
            self.main.__dict__.pop('cloud_listings', None)
            self.main.online_profiles.append(self.profile)
            self.main.online_profiles = list({row['id']: row for row in self.main.online_profiles}.values())
            self.main.save_online_profiles()
            self.connected_profile_id = self.profile['id']
            self.reload(select_id=self.profile['id'])
            self.status.setText('Verbindung gespeichert. Beim nächsten Start den Ort links öffnen; keine neue Anmeldung nötig, solange die Sitzung gültig ist.' if self.de else
                                'Connection saved. Open this location on the left after restarting; no new sign-in is needed while the session is valid.')
            self.next_button.setText('Gespeicherten Ort öffnen' if self.de else 'Open saved location')
            self.help.clear()
            self.clear_auth_answer()
            if self.cloud_auth:
                profile, pane = dict(self.profile), self.main.active
                def opened(path):
                    self.main.connection_opened(path, pane)
                    self.status.setText('Verbunden und gespeichert: ' + profile['name'] if self.de else 'Connected and saved: ' + profile['name'])
                self.work(lambda: mount_profile(self.main, profile, self.cancel), opened)
            return
        option = value.get('Option') or {}
        self.auth_option_name = option.get('Name', '')
        if (self.profile['kind'] == 'iclouddrive' and self.auth_option_name == 'config_2fa_sms'
                and not value.get('Error') and re.fullmatch(r'2fa_sms_\d+_(sms|voice)', self.state)):
            self.icloud_sms_requested_at = time.monotonic()
        self.update_icloud_sms_button()
        # Each question owns its password semantics, including automatic answers.
        # A new login must not inherit the previous password question's flag.
        self.answer_is_password = bool(option.get('IsPassword'))
        self.password_default = ''
        auto = automatic_auth_answer(self.profile['kind'], option) if self.cloud_auth and not value.get('Error') else None
        if self.profile['kind'] == 'drive' and self.auth_option_name == 'config_shared_client_id':
            requested = getattr(self, 'shared_drive_request', None)
            self.shared_drive_request = None
            if requested and requested == self.profile['id'] and not value.get('Error') and not self.answer_is_password:
                auto = 'true'
        if option.get('Name') == 'config_refresh_token' and getattr(self, 'native_authenticated', False) and not value.get('Error'):
            auto = 'false'  # The PKCE flow just obtained this token; do not authenticate twice.
        if self.profile['kind'] == 'onedrive' and option.get('Name') == 'config_type' and getattr(self, 'native_authenticated', False) and not value.get('Error'):
            auto = 'onedrive'  # Personal/business files; no broad SharePoint site search scope.
        if auto is not None:
            self.continue_auth(auto)
            return
        self.answer.show()
        field = self.auth_option_name
        apple_field = self.profile['kind'] == 'iclouddrive' and field in (
            'apple_id', 'password', 'config_2fa', 'config_2fa_sms', 'config_2fa_phone')
        self.auth_field_label.setVisible(apple_field)
        if apple_field:
            self.auth_field_label.setText(self.main.tr_key('icloud_' + field))
            self.answer.setAccessibleName(self.auth_field_label.text())
            self.help.setText(self.main.tr_key('icloud_prompt_' + field).format(
                sms=self.main.tr_key('icloud_sms'), resend=self.main.tr_key('icloud_resend')))
        else:
            self.answer.setAccessibleName('')
            self.help.setText(option.get('Help', option.get('Name', '')))
        error = value.get('Error')
        if error and self.profile['kind'] == 'iclouddrive' and self.auth_option_name in ('config_2fa', 'config_2fa_sms'):
            message = self.main.tr_key('icloud_retry_sms' if field == 'config_2fa_sms' else 'icloud_retry_device')
        else:
            message = 'Eingabe nicht akzeptiert / Input not accepted' if error else ''
        self.status.setText(message)
        self.answer.clear()
        is_drive = self.profile['kind'] == 'onedrive' and option.get('Name') == 'config_driveid'
        examples = option.get('Examples', [])
        personal_label = 'onedrive (personal)'
        if is_drive:
            examples = sorted(examples, key=lambda row: row.get('Help', '').strip().casefold() != personal_label)
        is_icloud_phone = self.profile['kind'] == 'iclouddrive' and self.auth_option_name == 'config_2fa_phone'
        self.answer.setEditable(not ((is_drive or is_icloud_phone) and examples))
        for example in examples:
            name = example.get('Help', '')
            label = (('OneDrive – persönliche Dateien' if self.de else 'OneDrive – personal files')
                     if is_drive and name.strip().casefold() == personal_label else name)
            self.answer.addItem((label or str(example['Value'])) if is_drive else str(example['Value']) + ' · ' + name,
                                str(example['Value']))
            if is_drive:
                self.answer.setItemData(self.answer.count() - 1, str(example['Value']), Qt.ToolTipRole)
        if is_drive:
            self.help.setText('Wähle „OneDrive – persönliche Dateien“ für deine normalen Dateien. Andere Einträge sind zusätzliche oder interne Bereiche. '
                              'Mit „Verbinden und öffnen“ wird die Verbindung gespeichert.' if self.de else
                              'Select “OneDrive – personal files” for your ordinary files. Other entries are additional or internal areas. '
                              '“Connect and open” saves the connection.')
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
            personal = [i for i, row in enumerate(examples) if row.get('Help', '').strip().casefold() == personal_label]
            self.answer.setCurrentIndex(personal[0] if len(personal) == 1 else -1)
        elif is_icloud_phone:
            self.answer.setCurrentIndex(-1)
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
            label = 'Google-Anmeldeweg wählen' if self.de else 'Choose a Google sign-in method'
            self.auth_field_label.setText(label)
            self.auth_field_label.show()
            self.answer.setAccessibleName(label)
            self.help.setText('Die gemeinsame rclone-Anwendung hat Anmeldelimits. '
                              'Mit ihr lässt sich die Browser-Anmeldung noch versuchen; für dauerhaften Zugriff eine eigene Google-Anwendung einrichten.' if self.de else
                              'The shared rclone application has sign-in limits. '
                              'You can try browser sign-in with it, or set up your own Google application for continued access.')
            self.answer.clear()
            self.answer.setEditable(False)
            self.answer.addItem('Eigene Google-Anwendung einrichten' if self.de else 'Set up my own Google application', 'false')
            self.answer.addItem('Browser-Anmeldung mit gemeinsamer Anwendung versuchen' if self.de else 'Try browser sign-in with the shared application', 'true')
            self.next_button.setText('Ausgewählten Anmeldeweg starten' if self.de else 'Start selected sign-in method')
            self.answer.setFocus()
        if apple_field:
            self.next_button.setText(self.main.tr_key('icloud_next_' + field))

    def edit_saved(self):
        profile = self.saved.currentData()
        if not profile or self.pending:
            return
        self.position_setup()
        self.state = ''
        self.connected_profile_id = None
        self.provider.setCurrentIndex(self.provider.findData(profile['kind']))
        self.provider_changed()
        self.name.setText(profile['name'])
        self.editing_profile = dict(profile)
        if profile['kind'] not in server.SERVER_KINDS:
            self.restart_button.show()
            self.next_button.setText(self.login_button.text())
            self.help.setText(self.main.tr_key('place_edit'))
        if profile['kind'] in server.SERVER_KINDS:
            self.config = self.default_config
            if not self.server_form.load(profile):
                self.update_save_name()
                self.status.setText(self.main.tr_key('connection_changed'))
                return
        self.update_save_name()
        self.answer.hide()
        self.show_edit_hint()

    def show_edit_hint(self):
        key = 'server_disconnect_edit' if self.provider.currentData() in server.SERVER_KINDS else 'cloud_switch_account'
        self.edit_hint = self.main.tr_key(key)
        self.status.setText(self.edit_hint)

    def save_display_name(self):
        profile = self.display_name_target()
        name = self.name.text().strip()
        if not profile or self.pending or not name:
            return
        updated = dict(profile, name=name)
        self.editing_profile = updated
        self.main.online_profiles = [updated if row['id'] == profile['id'] else row for row in self.main.online_profiles]
        self.main.save_online_profiles()
        self.reload()
        index = next((i for i in range(self.saved.count()) if self.saved.itemData(i)['id'] == profile['id']), -1)
        self.saved.setCurrentIndex(index)
        self.status.setText(self.main.tr_key('cloud_name_saved'))

    def open_saved(self):
        profile = self.saved.currentData()
        if profile and not self.pending:
            self.main.open_online_profile(profile)

    def new_sign_in_name(self, name):
        label = 'neue Anmeldung' if self.de else 'new sign-in'
        used = {row['name'].strip().casefold() for row in self.main.online_profiles}
        candidate = f'{name} ({label})'
        number = 2
        while candidate.casefold() in used:
            candidate = f'{name} ({label} {number})'
            number += 1
        return candidate

    def reconnect_saved(self, *, previous_config=None):
        profile = self.saved.currentData()
        if not profile or self.pending:
            return
        if (profile['kind'] == 'drive' and self.provider.currentData() == 'drive'
                and (self.google_client_id.text().strip() or self.google_client_secret.text())
                and not self.valid_google_fields()):
            return
        if profile.get('cloud_keyring') and previous_config is None:
            def ready(path):
                if profile == self.saved.currentData():
                    self.reconnect_saved(previous_config=path)
            self.work(lambda: cloud_vault.restore(self.main.state_dir, profile), ready)
            return
        self.connected_profile_id = None
        if profile['kind'] in server.SERVER_KINDS:
            if remote_location(mount_path(self.main.state_dir, profile['id'])):
                self.status.setText('Vor erneuter Anmeldung bitte Trennen wählen. / Disconnect before signing in again.')
                return
            self.state = ''
            self.provider.setCurrentIndex(self.provider.findData(profile['kind']))
            self.provider_changed()
            self.name.setText(profile['name'])
            self.config = self.default_config
            if not self.server_form.load(profile):
                self.update_save_name()
                self.status.setText(self.main.tr_key('connection_changed'))
                return
            self.update_save_name()
            self.answer.hide()
            self.status.setText('Anmeldung bearbeiten und Verbinden wählen / Edit login and connect')
            return
        # An explicit browser or Apple sign-in can select a different account.
        # Keep the old remote and the jobs bound to it intact.
        kind = profile['kind']
        self.discard_unsaved_cloud_login()
        self.config = self.default_config
        self.profile = dict(id='oc_' + uuid.uuid4().hex, kind=kind,
                            name=self.new_sign_in_name(profile['name']))
        identifier = self.profile['id']
        self.cloud_auth = True
        self.state = ''
        flags = ['--non-interactive']
        if kind not in BROWSER_CLOUDS:
            flags += ['--all']
        matching_provider = self.provider.currentData() == kind
        requested_client = self.google_client_id.text().strip() if matching_provider else ''
        previous_config = previous_config or self.default_config
        client_id, client_secret, native = '', '', None
        from .public_oauth import select_client, select_native
        previous_drive = None
        try:
            if kind == 'drive':
                from .cloud_config import checked_section
                try:
                    previous_drive = checked_section(previous_config, profile['id'], expected_kind='drive')
                    if previous_drive.get('type') != 'drive':
                        raise OSError()
                except (OSError, configparser.Error, UnicodeError, CloudSetupError):
                    self.status.setText(cloud_vault.UNAVAILABLE)
                    return
                secret = self.google_client_secret.text() if matching_provider else ''
                if requested_client or secret or not previous_drive.get('client_id'):
                    client_id, client_secret = select_client(requested_client, secret)
            elif kind in ('onedrive', 'dropbox'):
                native = select_native(kind, requested_client, previous_config, profile['id'])
        except ValueError as error:
            self.status.setText(str(error))
            return
        if not matching_provider:
            self.provider.setCurrentIndex(self.provider.findData(kind))
        self.native_authenticated = False
        self.google_client_secret.clear()
        def start():
            arguments = ['config', 'create', identifier, kind] + flags
            if getattr(self.main, 'use_cloud_keyring', False):
                self.config = cloud_vault.begin(self.main.state_dir, self.profile)
            rclone_runtime.ensure_cloud_backend(self.cancel)
            if native:
                native_login(self.config, identifier, kind, native, self.cancel,
                             lambda url: self.browser_requested.emit(self.cancel, url))
                arguments = ['config', 'update', identifier] + flags
            elif kind in ('drive', 'onedrive', 'dropbox'):
                if previous_drive is not None:
                    old = previous_drive
                else:
                    settings = configparser.ConfigParser(interpolation=None)
                    settings.read(previous_config)
                    old = settings[profile['id']] if settings.has_section(profile['id']) else {}
                # Inherit the OAuth application and its scope, never an account token
                # or the old drive/root selection.
                section = {'type': kind}
                if client_id or client_secret:
                    validate_drive_client(client_id, client_secret)
                    section.update(client_id=client_id, client_secret=client_secret)
                elif old.get('type') == kind and old.get('client_id'):
                    section['client_id'] = old['client_id']
                    if old.get('client_secret'):
                        section['client_secret'] = old['client_secret']
                if kind == 'drive' and old.get('scope'):
                    section['scope'] = old['scope']
                if 'client_id' in section or 'scope' in section:
                    server.write_config(self.config, identifier, section)
                    arguments = ['config', 'update', identifier] + flags
            value = command_json(self.config, arguments, self.cancel)
            if native:
                value['_oc_native_authenticated'] = True
            return value
        self.work(start, self.question)
        self.help.setText('Die Anmeldung erhält einen eigenen Ort. Der bisherige Ort bleibt für gespeicherte Vorgänge erhalten.' if self.de else
                          'This sign-in creates a separate location. The previous location remains available for saved operations.')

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
        remove_shortcut(self, profile)

    def disconnect_saved(self):
        profile = self.saved.currentData()
        if not profile or self.pending:
            return
        def done(message):
            self.pending = False
            self.progress.hide()
            self.status.setText(message)

        if disconnect_profile(self.main, profile, finished=done):
            self.pending = True
            self.progress.show()
            self.status.setText(self.main.tr_key('connection_disconnecting'))

    def allow_login_close(self):
        if not self.pending_keyring:
            return True
        if self.pending:
            return False
        box = QMessageBox(QMessageBox.Warning, self.windowTitle(), self.main.tr_key('cloud_discard_login'),
                          QMessageBox.Discard | QMessageBox.Cancel, self)
        box.button(QMessageBox.Discard).setText(self.main.tr_key('cloud_discard_action'))
        box.button(QMessageBox.Cancel).setText(self.main.tr_key('cancel'))
        box.setDefaultButton(QMessageBox.Cancel)
        box.setEscapeButton(QMessageBox.Cancel)
        return box.exec() == QMessageBox.Discard

    def reject(self):
        if not self.allow_login_close():
            return
        self.cancel.set()
        self.clear_browser_url()
        if not self.pending:
            if self.discard_unsaved_cloud_login():
                self.start_new()
            super().reject()

    def hideEvent(self, event):
        if self.provider.currentData() in server.SERVER_KINDS:
            self.server_form.secret.clear()
        super().hideEvent(event)

    def closeEvent(self, event):
        if not self.allow_login_close():
            event.ignore()
            return
        if self.pending:
            self.cancel.set()
            self.clear_browser_url()
            # Let the window close immediately. The existing task still
            # owns cleanup and cannot publish a cancelled sign-in.
            event.accept()
        else:
            if self.discard_unsaved_cloud_login():
                self.start_new()
            super().closeEvent(event)
