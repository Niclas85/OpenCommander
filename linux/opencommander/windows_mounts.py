"""WinFsp/rclone mounts with authenticated graceful shutdown and discovery."""
from collections import Counter
import configparser
import hashlib
import json
import os
import re
from pathlib import Path, PurePosixPath
import secrets
import socket
import stat
import subprocess
from tempfile import TemporaryDirectory
import time
import urllib.request

_known_roots = set()
_pcloud_webdav_roots = frozenset()


def pcloud_webdav_host(host):
    return host.casefold().rstrip('.') in ('webdav.pcloud.com', 'ewebdav.pcloud.com')


def pcloud_webdav_url(url):
    from urllib.parse import urlsplit
    try:
        return pcloud_webdav_host(urlsplit(url).hostname or '')
    except ValueError:
        return False


def pcloud_webdav_path(main, path):
    from .operations import windows_smb_share
    from .provider_mounts import rclone_mount
    from .external_cloud import profile_at_path, config_for

    mount = rclone_mount(path)
    if mount:
        if mount[0] in _pcloud_webdav_roots:
            return True
        match = profile_at_path(main, path, {'webdav'})
        if match:
            profile, _ = match
            section = _mount_config_section(config_for(main, profile), profile['id'])
            return section is None or pcloud_webdav_url(section.get('url', ''))
        return False
    share = windows_smb_share(path)
    return bool(share and pcloud_webdav_host(share.lstrip('\\').split('\\', 1)[0].split('@', 1)[0]))


def named_pcloud_mounts(main):
    from .places_ui import local_provider_kind
    roots = {Path(root) for root in getattr(main, 'local_cloud_places', ()) if local_provider_kind(root) == 'pcloud'}
    roots.update(Path(row['path']) for row in getattr(main, 'integration_locations', ()) or ()
                 if row.get('path') and local_provider_kind(row.get('name', '')) == 'pcloud')
    return roots


def pcloud_trash_mounts(main):
    from .provider_mounts import mounted_provider_roots
    from .platform_support import canonical_path

    roots = mounted_provider_roots() | named_pcloud_mounts(main) | {Path.home() / 'pCloud Drive'}
    roots.update(Path(location['path']) for location in getattr(main, 'integration_locations', ()) or ()
                 if location.get('path') and pcloud_webdav_path(main, Path(location['path'])))
    aliases = {canonical_path(root) for root in roots}
    return roots | aliases


def _mount_endpoints(args):
    """Skip rclone options with known arity ahead of its mount operands."""
    index = args.index('mount') + 1
    while index < len(args):
        option, separator, _ = args[index].partition('=')
        if option not in ('--bwlimit', '--bwlimit-file', '--config'):
            break
        if not separator:
            index += 1
            if index >= len(args) or args[index].startswith('--'):
                raise ValueError('Missing rclone mount option value')
        index += 1
    if index < len(args) and args[index] == '--':
        index += 1
    remote, root = args[index:index + 2]
    return remote, root


def processes():
    import psutil
    user = psutil.Process().username().casefold()
    result = []
    for process in psutil.process_iter(['pid', 'name', 'username', 'cmdline']):
        try:
            data = process.info
            if ((data['name'] or '').lower() not in ('rclone.exe', 'opencommandercloudrclone.exe')
                    or (data['username'] or '').casefold() != user):
                continue
            args = data['cmdline'] or []
            if 'mount' not in args:
                continue
            remote, root = _mount_endpoints(args)
            if re.fullmatch(r'[A-Za-z]:', root):
                root += '\\'
            if ':' not in remote or not Path(root).is_absolute():
                continue
            result.append((process, args, remote, Path(root)))
        except (psutil.Error, ValueError, IndexError):
            continue
    return result


def option(args, key, default=''):
    if key in args:
        index = args.index(key) + 1
        return args[index] if index < len(args) else ''
    return next((arg.split('=', 1)[1] for arg in args if arg.startswith(key + '=')), default)


def mounted_process(path):
    from .platform_support import canonical_path
    from .provider_mounts import managed

    path = canonical_path(path)
    if not managed(path):
        return None
    matches = (entry for entry in processes() if path.is_relative_to(entry[3]))
    return max(matches, key=lambda entry: len(entry[3].parts), default=None)


def is_active_mount_root(path):
    """Distinguish a WinFsp mount point from an ordinary directory junction."""
    import pywintypes
    import win32api
    import win32file
    from .platform_support import native_path
    from .provider_mounts import mount_namespace_path

    root = mount_namespace_path(path)
    mount = mounted_process(root)
    if mount is None or mount[3] != root or native_path(root).is_symlink():
        return False
    try:
        volume = win32file.GetVolumePathName(str(native_path(root)))
        return win32api.GetVolumeInformation(volume)[-1].casefold() == 'fuse-rclone'
    except (OSError, pywintypes.error):
        return False


def writeback_cache_enabled(path):
    mount = mounted_process(path)
    return mount is not None and option(mount[1], '--vfs-cache-mode') in ('writes', 'full')


def cached_upload_paths(payload, mount, check_cancel):
    """Map the staged object's regular files to the local rclone cache."""
    from .operations import SafetyError
    from .platform_support import native_path, validate_component
    from .windows_native import lexical_remote_location

    process, args, remote, mount_root = mount
    cache_option = option(args, '--cache-dir')
    if cache_option:
        cache = Path(cache_option)
    else:
        env = process.environ()
        cache = Path(env.get('RCLONE_CACHE_DIR') or Path(env['LOCALAPPDATA']) / 'rclone')
    if not cache.is_absolute():
        cache = Path(process.cwd()) / cache
    name, directory = remote.split(':', 1)
    if not name:
        raise ValueError('Unrecognized rclone cache namespace')
    namespace = (name, *PurePosixPath(directory.strip('/')).parts)
    for part in namespace:
        validate_component(part)
        if part in ('.', '..') or Path(part).name != part or '/' in part:
            raise ValueError('Unrecognized rclone cache namespace')

    def files(path):
        check_cancel()
        info = path.lstat()
        if getattr(info, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
            raise SafetyError('Verknüpfung im rclone-Zwischenstand / Link in rclone staging: ' + str(path))
        if stat.S_ISDIR(info.st_mode):
            for child in path.iterdir():
                yield from files(child)
        elif stat.S_ISREG(info.st_mode):
            yield path, info.st_size

    root = native_path(mount_root)
    checked = set()
    for file, size in files(native_path(payload)):
        relative = file.relative_to(root)
        metadata = cache.joinpath('vfsMeta', *namespace, relative)
        data = cache.joinpath('vfs', *namespace, relative)
        for path in (metadata, data):
            for parent in reversed(path.parents):
                if parent in checked:
                    continue
                if lexical_remote_location(parent) or parent.is_symlink() or parent.is_junction():
                    raise ValueError('Unrecognized rclone cache location')
                checked.add(parent)
        yield native_path(metadata), native_path(data), size


def wait_for_writeback(payload, check_cancel):
    """Let rclone finish uploading staged files before issuing the rename."""
    import psutil
    from .operations import SafetyError
    from .windows_native import open_regular

    mount = mounted_process(payload)
    if mount is None or option(mount[1], '--vfs-cache-mode') not in ('writes', 'full'):
        return
    error = ('rclone-Upload am Zwischenpfad nicht bestätigt. Fortsetzen versucht erneut. / '
             'Staged rclone upload not confirmed. Resume to retry: ' + str(payload))
    try:
        pending = list(cached_upload_paths(payload, mount, check_cancel))
    except (OSError, ValueError, KeyError, psutil.Error) as cause:
        raise SafetyError(error) from cause
    deadline = time.monotonic() + 120
    while pending:
        check_cancel()
        if time.monotonic() >= deadline:
            raise SafetyError(error)
        remaining = []
        for meta, data, size in pending:
            check_cancel()
            try:
                with os.fdopen(open_regular(meta, os.O_RDONLY), 'rb') as stream:
                    value = json.loads(stream.read(1024 * 1024))
                cached = data.lstat()
                if (isinstance(value, dict) and value.get('Dirty') is False and value.get('Size') == size
                        and stat.S_ISREG(cached.st_mode)
                        and not cached.st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT
                        and cached.st_size == size):
                    continue
            except (OSError, ValueError):
                pass  # A concurrent rclone metadata update can temporarily hide the proof.
            remaining.append((meta, data, size))
        if len(remaining) < len(pending):
            deadline = time.monotonic() + 120
        pending = remaining
        if pending:
            time.sleep(0.2)
    if not mount[0].is_running():
        raise SafetyError(error)


def ensure_move_destination(path):
    if writeback_cache_enabled(path):
        from .operations import SafetyError
        raise SafetyError(
            'Das Ziel verwendet einen rclone-Schreibcache. Die Serverkopie kann nicht bestätigt werden. '
            'Quelldaten bleiben erhalten. Ziel ohne Schreibcache verbinden und erneut versuchen. / '
            'The destination uses an rclone write-back cache. The server copy cannot be verified. '
            'Source data retained. Reconnect without write-back caching and retry: ' + str(path))


def _mount_config_section(config, remote):
    from .operations import SafetyError
    from .windows_native import lexical_remote_location, open_regular
    import msvcrt
    import pywintypes
    import win32api
    import win32con
    import win32security

    if not config.is_absolute():
        return None
    try:
        # Examine the local prefixes before opening anything through an alias.
        for path in (*reversed(config.parents), config):
            if lexical_remote_location(path) or path.is_symlink() or path.is_junction():
                return None
        with os.fdopen(open_regular(config, os.O_RDONLY), 'rb') as stream:
            token = win32security.OpenProcessToken(win32api.GetCurrentProcess(), win32con.TOKEN_QUERY)
            try:
                user = win32security.GetTokenInformation(token, win32security.TokenUser)[0]
            finally:
                token.Close()
            owner = win32security.GetSecurityInfo(msvcrt.get_osfhandle(stream.fileno()), win32security.SE_FILE_OBJECT,
                                                  win32security.OWNER_SECURITY_INFORMATION).GetSecurityDescriptorOwner()
            if owner != user:
                return None
            limit = 4 * 1024**2
            data = stream.read(limit + 1)
            if len(data) > limit:
                return None
        parser = configparser.ConfigParser(interpolation=None)
        parser.read_string(data.decode('utf-8-sig'))
        return parser[remote.split(':', 1)[0]]
    except (OSError, ValueError, KeyError, configparser.Error, SafetyError, pywintypes.error):
        return None


def external_config_kind(config, remote):
    section = _mount_config_section(config, remote)
    return section.get('type') if section is not None else None


def ftp_mount_identity(path):
    from .provider_mounts import rclone_mount

    mount = rclone_mount(path)
    if mount is None:
        return None
    root, _ = mount
    for _, args, remote, mounted_root in processes():
        if mounted_root != root:
            continue
        if any(arg.startswith('--ftp-') and arg.split('=', 1)[0] != '--ftp-idle-timeout' for arg in args):
            return None
        config = mount_config(args)
        section = _mount_config_section(config, remote)
        if section is None or section.get('type') != 'ftp' or not section.get('host'):
            return None
        settings = [section.get(key, '') for key in ('host', 'port', 'user', 'tls', 'explicit_tls')]
        address = json.dumps([str(root), str(config), remote, settings], ensure_ascii=False)
        return hashlib.sha256(address.encode('utf-8')).hexdigest()
    return None


def server_recovery_mount(path, state_dir):
    from .online_ui import mount_path, private_config_path
    from .provider_mounts import rclone_mount

    mounted = rclone_mount(path)
    if not mounted:
        return None
    root, _ = mounted
    if root != mount_path(state_dir, root.name):
        return None
    for _, args, remote, mounted_root in processes():
        if mounted_root != root:
            continue
        config = mount_config(args)
        if config != private_config_path(state_dir) or remote.partition(':')[0] != root.name:
            return None
        if any(arg.startswith(('--sftp-', '--ftp-')) and arg.split('=', 1)[0] != '--ftp-idle-timeout'
               for arg in args):
            return None
        section = _mount_config_section(config, remote)
        if section is None or section.get('type') not in ('sftp', 'ftp') or not section.get('host'):
            return None
        fingerprint = json.dumps([remote, dict(section)], sort_keys=True)
        return {'root': str(root), 'connection': hashlib.sha256(fingerprint.encode()).hexdigest()}
    return None


def mount_config(args):
    default = Path(os.environ.get('APPDATA', Path.home() / 'AppData/Roaming')) / 'rclone/rclone.conf'
    return Path(option(args, '--config', str(default)))


def webdav_mount(path):
    from .provider_mounts import rclone_mount

    mount = rclone_mount(path)
    if mount is not None:
        root, _ = mount
        for _, args, remote, mounted_root in processes():
            if mounted_root == root and external_config_kind(mount_config(args), remote) == 'webdav':
                return root
    return None


def webdav_recovery_binding(root):
    import psutil

    claims = [entry for entry in processes() if entry[3] == root]
    if len(claims) != 1:
        return None
    process, args, remote, _ = claims[0]
    if any(arg.startswith(('--webdav-', '--header', '--http-')) for arg in args):
        return None
    config = mount_config(args)
    section = _mount_config_section(config, remote)
    if section is None or section.get('type') != 'webdav' or not section.get('url'):
        return None
    prefix = 'RCLONE_CONFIG_' + remote.split(':', 1)[0].upper() + '_'
    try:
        if any(name.upper().startswith(('RCLONE_WEBDAV_', 'RCLONE_HEADER', 'RCLONE_HTTP_', prefix))
               and name.upper() != prefix + 'PASS' for name in process.environ()):
            return None
    except psutil.Error:
        return None
    address = json.dumps([str(root), str(config), remote, dict(section)], sort_keys=True)
    return hashlib.sha256(address.encode('utf-8')).hexdigest()


def register_live_mounts(running):
    from .provider_mounts import register
    for entry in running:
        _, _, _, root = entry
        # WinFsp folder mounts are junctions. Check the reparse point before
        # probing the mounted filesystem for the drive-root case.
        if root.is_junction() or root.is_mount():
            register(root)
            _known_roots.add(root)
            yield entry


def register_mounts_for_paths(paths):
    paths = [Path(os.path.abspath(path)) for path in paths]
    matching = (entry for entry in processes() if any(path.is_relative_to(entry[3]) for path in paths))
    for _ in register_live_mounts(matching):
        pass


def discover():
    global _pcloud_webdav_roots
    from .cloud_config import is_icloud_drive
    from .provider_mounts import _roots
    from .external_cloud import KINDS
    result = []
    pcloud_webdav = set()
    running = processes()
    claims = Counter(root for _, _, _, root in running)
    _roots.difference_update(_known_roots - claims.keys())
    _known_roots.intersection_update(claims)
    for _, args, remote, root in register_live_mounts(running):
        # A second rclone can claim this path while its mount is still starting.
        # Keep the filesystem registered, but require one owner for provider actions.
        if claims[root] != 1:
            continue
        if any(arg.split('=')[0] in {'--drive-root-folder-id', '--drive-shared-with-me', '--drive-team-drive',
                                    '--onedrive-drive-id', '--onedrive-root-folder-id'} for arg in args):
            continue
        config = mount_config(args)
        section = _mount_config_section(config, remote)
        kind = section.get('type') if section is not None else None
        if kind == 'iclouddrive' and (not is_icloud_drive(section)
                                     or option(args, '--iclouddrive-service', 'drive') != 'drive'):
            continue
        if kind == 'webdav' and pcloud_webdav_url(option(args, '--webdav-url', section.get('url', ''))):
            pcloud_webdav.add(root)
        if kind in KINDS:
            result.append(dict(id='external_' + hashlib.sha256(str(root).encode()).hexdigest()[:16],
                               kind=kind, name=root.name or str(root), external=True, mount_root=str(root),
                               config_path=str(config), remote_base=remote))
    _pcloud_webdav_roots = frozenset(pcloud_webdav)
    return result


def _diagnose_icloud_mount_failure(configuration, profile, remote, cancel):
    from . import rclone_runtime, server_connections
    from .cloud_listing import CloudError, query
    from .platform_support import host_environment
    from .windows_native import protect_private_directory

    binary = rclone_runtime.icloud_binary()
    if not binary or cancel.is_set():
        return
    identifier = profile['id']
    try:
        saved = server_connections.read_config(configuration, strict=True)[identifier]
        session_keys = ('type', 'service', 'apple_id', 'client_id', 'cookies', 'trust_token',
                        'session_token', '_auth_session', 'encoding')
        # Diagnose the saved session without allowing the probe to sign in again
        # or to write to the authoritative configuration.
        session = {key: saved[key] for key in session_keys if key in saved}
        with TemporaryDirectory(prefix='icloud-mount-check-', dir=configuration.parent) as directory:
            protect_private_directory(directory)
            snapshot = Path(directory) / 'rclone.conf'
            server_connections.write_config(snapshot, identifier, session)
            env = {key: value for key, value in host_environment().items() if not key.upper().startswith('RCLONE_')}
            query([binary, '--config', str(snapshot), 'lsjson', '--stat', '--ask-password=false',
                   '--contimeout', '4s', '--timeout', '5s', '--retries', '1', '--low-level-retries', '1',
                   '--', remote], cancel, time.monotonic() + 6, environment=env,
                  provider_kind='iclouddrive', result_type=dict)
    except CloudError as error:
        if error.repair_login:
            raise
    except (OSError, KeyError, configparser.Error):
        # A failed diagnosis must leave the existing mount error available.
        pass


def winfsp_installed():
    import winreg
    denied = None
    for view in (winreg.KEY_WOW64_32KEY, winreg.KEY_WOW64_64KEY):
        try:
            with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r'SOFTWARE\WinFsp', 0, winreg.KEY_READ | view):
                return True
        except FileNotFoundError:
            continue
        except OSError as error:
            denied = error
    if denied:
        raise RuntimeError('WinFsp-Registrierung konnte nicht gelesen werden. Windows-Zugriff prüfen. / '
                           'Could not read the WinFsp registration. Check Windows access.') from denied
    return False


def require_winfsp(parent, de):
    from PySide6.QtWidgets import QMessageBox
    from PySide6.QtGui import QDesktopServices
    from PySide6.QtCore import QUrl
    try:
        if winfsp_installed():
            return True
    except RuntimeError as error:
        QMessageBox.warning(parent, 'WinFsp', str(error))
        return False
    box = QMessageBox(parent)
    box.setWindowTitle('WinFsp')
    box.setText('Windows benötigt WinFsp zum Einbinden dieses Online-Laufwerks.' if de else
                'Windows needs WinFsp to mount this online drive.')
    box.setInformativeText('Installiere den Treiber einmal über winfsp.dev. Klicke danach auf „Erneut prüfen“. Gespeicherte Konten bleiben erhalten.' if de else
                           'Install the driver once from winfsp.dev, then choose Check again. Saved accounts are kept.')
    download = box.addButton('Download öffnen' if de else 'Open download', QMessageBox.ActionRole)
    retry = box.addButton('Erneut prüfen' if de else 'Check again', QMessageBox.AcceptRole)
    cancel = box.addButton(QMessageBox.Cancel)
    box.setDefaultButton(cancel)
    while True:
        box.exec()
        if box.clickedButton() is download:
            QDesktopServices.openUrl(QUrl('https://winfsp.dev/rel/'))
        elif box.clickedButton() is retry:
            try:
                if winfsp_installed():
                    return True
                box.setText('WinFsp wurde noch nicht gefunden.' if de else 'WinFsp has not been detected yet.')
            except RuntimeError as error:
                QMessageBox.warning(parent, 'WinFsp', str(error))
                return False
        else:
            return False


def mount_profile(main, profile, cancel):
    from . import rclone_runtime, server_connections
    from .online_ui import mount_path, private_config
    from .provider_mounts import register
    from .windows_native import keyring
    root = mount_path(main.state_dir, profile['id'])
    config = private_config(main.state_dir)
    remote = profile['id'] + ':' + profile.get('remote_directory', '')
    for _, args, mounted_remote, mounted_root in processes():
        if mounted_root == root:
            if mounted_remote != remote or Path(option(args, '--config')) != config:
                raise RuntimeError('Mount path already used by another connection')
            if root.is_mount() or root.is_junction():
                register(root)
                _known_roots.add(root)
                return root
            raise RuntimeError('Verbindung startet noch; erneut versuchen / Mount is still starting; retry')
    if not winfsp_installed():
        raise RuntimeError('WinFsp fehlt. Installiere WinFsp über https://winfsp.dev/rel/ und öffne den Ort erneut. / '
                           'Install WinFsp from https://winfsp.dev/rel/ and reopen this location.')
    binary = rclone_runtime.ensure_cloud_backend(cancel)
    renewal_environment = {}
    if profile['kind'] in ('onedrive', 'drive', 'dropbox') and not profile.get('external'):
        from .cloud_binding import check, mount_environment
        from .cloud_listing import CloudListings, LISTING_TIMEOUT

        # The mount would otherwise rotate an expired token outside the account-binding transaction.
        listings = main.__dict__.setdefault('cloud_listings', CloudListings())
        listings.renew_oauth(binary, config, profile['id'], cancel, time.monotonic() + LISTING_TIMEOUT,
                            provider_kind=profile['kind'])
        check(config, profile)
        verified_runtime = rclone_runtime.verified_listing_binary()
        if verified_runtime:
            renewal_environment = mount_environment(config, profile)
            if renewal_environment:
                binary = verified_runtime
    root.parent.mkdir(parents=True, exist_ok=True)
    if os.path.lexists(root):
        # Only rmdir an empty, ordinary leftover mount directory. Never recurse.
        if root.is_junction() or root.is_symlink() or not root.is_dir():
            raise RuntimeError('Mount path is occupied: ' + str(root))
        root.rmdir()
    with socket.socket() as listener:
        listener.bind(('127.0.0.1', 0))
        port = listener.getsockname()[1]
    password = secrets.token_urlsafe(32)
    env = server_connections.credential_environment(main, profile)
    if renewal_environment:
        # The signed receipt must describe the saved profile, without inherited
        # backend or remote configuration overrides.
        env = {name: value for name, value in env.items()
               if not name.upper().startswith(('RCLONE_', 'OPENCOMMANDER_MOUNT_RENEWAL_'))}
        env.update(renewal_environment)
    env.update(RCLONE_RC_USER='OpenCommander', RCLONE_RC_PASS=password)
    command = [binary, '--config', str(config), 'mount', remote, str(root),
               '--vfs-cache-mode', 'off', '--dir-cache-time', '5s', '--contimeout', '10s', '--timeout', '20s',
               '--low-level-retries', '2', '--retries', '1', '--rc', '--rc-addr', f'127.0.0.1:{port}']
    if profile['kind'] in ('ftp', 'ftps'):
        # Drop idle control connections before their 20-second I/O deadline.
        # Otherwise rclone may keep returning a timed-out connection from its pool.
        command += ['--ftp-idle-timeout', '8s']
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    keyring(root, 'mount-control', 'store', json.dumps(dict(port=port, password=password)))
    process = None
    try:
        process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL, env=env)
        deadline = time.monotonic() + 20
        while process.poll() is None and time.monotonic() < deadline:
            if cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            if root.is_mount() or root.is_junction():
                register(root)
                _known_roots.add(root)
                return root
            time.sleep(.1)
        if cancel.is_set():
            raise RuntimeError('Abgebrochen / Cancelled')
        if profile['kind'] == 'iclouddrive' and process.poll() is not None:
            _diagnose_icloud_mount_failure(config, profile, remote, cancel)
        if profile.get('kind') == 'sftp' and profile.get('auth_mode') == 'agent' and process.poll() is not None:
            raise RuntimeError(
                'SFTP-Verbindung konnte nicht geöffnet werden. Server, WinFsp und SSH-Hostschlüssel prüfen. '
                'Falls der Schlüssel im SSH-Agent abgelaufen ist, Schlüssel erneut laden und verbinden. / '
                'SFTP connection failed. Check the server, WinFsp and SSH host key. '
                'If the key in the SSH agent has expired, reload it and reconnect.')
        if profile.get('kind') == 'sftp':
            raise RuntimeError('Online-Ort nicht eingebunden. Server, Anmeldung, WinFsp und SSH-Hostschlüssel prüfen. / '
                               'Mount failed. Check the server, sign-in, WinFsp and SSH host key.')
        raise RuntimeError('Online-Ort nicht eingebunden. Verbindung, Anmeldung und WinFsp prüfen. / '
                           'Mount failed. Check the connection, sign-in and WinFsp.')
    except BaseException:
        # No file operations are possible until this method publishes the mount.
        try:
            if process is not None and process.poll() is None:
                process.terminate()
                process.wait(timeout=5)
        finally:
            keyring(root, 'mount-control', 'clear')
        raise


def detach_for_cloud_binding(root, configuration, profile):
    """Retire the old provider process before a different account can use its path."""
    expected_remote = profile['id'] + ':' + profile.get('remote_directory', '')
    matches = [(args, remote) for _, args, remote, mounted_root in processes() if mounted_root == root]
    if not matches and not (root.is_mount() or root.is_junction()):
        return False
    if (len(matches) != 1 or matches[0][1] != expected_remote
            or mount_config(matches[0][0]) != configuration):
        raise RuntimeError('Externe Verbindung bitte im ursprünglichen Programm trennen. / '
                           'Disconnect the external mount in its owning application.')
    unmount(root)
    return True


def unmount(root):
    import base64
    from .windows_native import keyring
    from .provider_mounts import _roots
    control = keyring(root, 'mount-control', 'lookup')
    if control is None:
        raise RuntimeError('Externe Verbindung bitte im ursprünglichen Programm trennen / Disconnect external mounts in their owning application')
    value = json.loads(control)
    request = urllib.request.Request(f"http://127.0.0.1:{int(value['port'])}/core/quit", data=b'{}',
        headers={'Content-Type': 'application/json', 'Authorization': 'Basic ' + base64.b64encode(
            ('OpenCommander:' + value['password']).encode()).decode()})
    with urllib.request.urlopen(request, timeout=10) as response:
        response.read()
    for _ in range(100):
        try:
            mounted = root.is_mount() or root.is_junction()
        except OSError as error:
            # WinFsp can leave the volume name briefly invalid during teardown.
            # Keep the control credential until detachment is confirmed.
            if getattr(error, 'winerror', None) != 123:
                raise
        else:
            if not mounted:
                _roots.discard(root)
                keyring(root, 'mount-control', 'clear')
                return
        time.sleep(.1)
    raise RuntimeError('Laufwerk noch verbunden / Mount is still connected')


def settle(path):
    """Forget a published parent before reading descendants or undo proofs.

    WinFsp/rclone can retain a negative stat or a moved directory's empty staging
    cache even though SFTP already has all data. Only use our authenticated loopback control;
    external mounts without an OpenCommander control credential remain untouched.
    """
    import base64
    from .provider_mounts import _roots, mount_namespace_path
    from .windows_native import keyring
    path = mount_namespace_path(path)
    root = next((root for root in sorted(_roots, key=lambda p: len(p.parts), reverse=True)
                 if root == path or root in path.parents), None)
    if root is None:
        return False
    control = keyring(root, 'mount-control', 'lookup')
    if control is None:
        return False
    value = json.loads(control)
    port = int(value['port'])
    if not 1 <= port <= 65535:
        raise ValueError('Invalid mount control port')
    parent = path.parent if path != root else root
    relative = parent.relative_to(root).as_posix()
    data = json.dumps(dict(dir='' if relative == '.' else relative)).encode('utf-8')
    request = urllib.request.Request(f'http://127.0.0.1:{port}/vfs/forget', data=data,
        headers={'Content-Type': 'application/json', 'Authorization': 'Basic ' + base64.b64encode(
            ('OpenCommander:' + value['password']).encode()).decode()})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open(request, timeout=5) as response:
        json.loads(response.read())
    return True


def icloud_upload_diagnostic(target, profile, started):
    """Read the recent rclone result for this exact private upload, in memory only."""
    import base64
    from datetime import datetime
    from http.client import HTTPConnection, HTTPException
    import psutil
    import pywintypes
    from .cloud_listing import icloud_upload_error
    from .provider_mounts import mount_namespace_path
    from .windows_native import keyring

    path = mount_namespace_path(target)
    root = mount_namespace_path(Path(profile['root']))
    if not path.is_relative_to(root):
        return None
    try:
        mount = mounted_process(path)
        if mount is None or mount[3] != root or mount[2].partition(':')[0] != profile['id']:
            return None
        control = keyring(root, 'mount-control', 'lookup')
        if control is None:
            return None
        credentials = json.loads(control)
        port = credentials['port']
        if (type(port) is not int or not 1 <= port <= 65535
                or option(mount[1], '--rc-addr') != f'127.0.0.1:{port}'):
            return None
        auth = base64.b64encode(('OpenCommander:' + credentials['password']).encode()).decode()
        connection = HTTPConnection('127.0.0.1', port, timeout=2)
        try:
            connection.request('POST', '/core/transferred', b'{}',
                               {'Content-Type': 'application/json', 'Authorization': 'Basic ' + auth})
            with connection.getresponse() as response:
                if response.status != 200:
                    return None
                data = response.read(1024 * 1024 + 1)
        finally:
            connection.close()
        if len(data) > 1024 * 1024:
            return None
        readings = json.loads(data)
        transfers = readings.get('transferred') if isinstance(readings, dict) else None
        if not isinstance(transfers, list):
            return None
        name = path.relative_to(root).as_posix()
        relevant = []
        for row in transfers:
            if not isinstance(row, dict) or row.get('name') != name or row.get('checked') is not False:
                continue
            start = datetime.fromisoformat(row['started_at'])
            end = datetime.fromisoformat(row['completed_at'])
            if start.tzinfo is not None and end.tzinfo is not None and start.timestamp() >= started and end >= start:
                relevant.append((end, row.get('error')))
        if relevant:
            _, message = max(relevant, key=lambda result: result[0])
            if isinstance(message, str):
                return icloud_upload_error(message)
    except (OSError, ValueError, KeyError, TypeError, OverflowError, RuntimeError, HTTPException,
            psutil.Error, pywintypes.error):
        pass  # Preserve the original copy error when the provider result cannot be verified.
    return None


def evicted_target(path):
    from .provider_mounts import mount_namespace_path, rclone_mount
    path = mount_namespace_path(path)
    profiles = discover()
    mounted = rclone_mount(path)
    if mounted is None:
        return None
    root, _ = mounted
    for profile in profiles:
        if (profile['kind'] != 'drive' or mount_namespace_path(profile['mount_root']) != root
                or not profile['remote_base'].endswith(':')):
            continue
        for _, args, remote, mounted_root in processes():
            if mounted_root != root or remote != profile['remote_base']:
                continue
            cache = Path(option(args, '--cache-dir'))
            if option(args, '--vfs-cache-mode') not in ('full', 'writes') or not cache.is_absolute():
                continue
            namespace = remote[:-1]
            if not (cache / 'vfsMeta' / namespace).is_dir():
                continue
            relative = path.relative_to(root)
            guard = (cache / 'vfsMeta' / namespace / relative, cache / 'vfs' / namespace / relative)
            if any(os.path.lexists(item) for item in guard):
                return None
            return profile, relative.as_posix(), guard
    return None
