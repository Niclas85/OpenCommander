"""Validated server settings; credentials stay outside the rclone config."""
import base64
import configparser
import hashlib
from ipaddress import IPv6Address
import json
import os
from pathlib import Path
import re
import ssl
import struct
import subprocess
import tempfile
from urllib.parse import urlsplit

from .desktop import host_environment
from . import rclone_runtime

SERVER_KINDS = ('sftp', 'ftp', 'ftps', 'webdav')
DEFAULT_PORTS = {'sftp': 22, 'ftp': 21, 'ftps': 21}
WEBDAV_TLS_FLAGS = ('--no-check-certificate=false', '--webdav-auth-redirect=false')
FTPS_TLS_FLAGS = ('--ftp-explicit-tls=true', '--ftp-tls=false', '--no-check-certificate=false',
                  '--ftp-no-check-certificate=false')


class WebDAVConnectionError(RuntimeError):
    def __init__(self, message, key='connection_webdav_unavailable'):
        super().__init__(message)
        self.key = key


class WebDAVAuthenticationError(WebDAVConnectionError):
    authentication = True

    def __init__(self, message):
        super().__init__(message, 'connection_webdav_auth')


def settings(kind, host, port, user, mode, key='', directory='', ca_certificate=''):
    if kind == 'webdav':
        return webdav_settings(host, user, mode, ca_certificate)
    host, user, directory = host.strip(), user.strip(), directory.strip()
    address = host[1:-1] if host.startswith('[') and host.endswith(']') else host
    try:
        host = str(IPv6Address(address)) if ':' in address else host.encode('idna').decode('ascii')
    except (UnicodeError, ValueError):
        host = ''
    if kind not in SERVER_KINDS or not (':' in host or re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9.-]*', host)):
        raise ValueError('Server ohne Protokoll/Pfad eingeben, z. B. nas.example.org / Enter a host name only')
    if not 1 <= int(port) <= 65535 or not user or any(c in user + directory for c in '\r\n\x00'):
        raise ValueError('Benutzer, Port oder Startordner ungültig / Invalid user, port or folder')
    if mode not in ('password', 'key', 'agent') or (kind != 'sftp' and mode != 'password'):
        raise ValueError('FTP/FTPS verwendet Benutzer und Passwort / FTP requires password authentication')
    section = {'type': 'sftp' if kind == 'sftp' else 'ftp', 'host': host, 'port': str(port), 'user': user}
    encrypted_openssh = False
    encrypted_pem = False
    if kind == 'sftp':
        section.update(known_hosts_file=str(Path.home() / '.ssh/known_hosts'), shell_type='none')
        if mode == 'key':
            keypath = Path(key).expanduser().absolute()
            if not keypath.is_file() or keypath.stat().st_size > 1024 * 1024:
                raise ValueError('Private SSH-Schlüsseldatei auswählen / Select a private SSH key')
            if os.name != 'nt' and keypath.stat().st_mode & 0o077:
                raise ValueError('SSH-Schlüssel ist für andere Benutzer lesbar. Rechte auf 600 setzen / Set private key permissions to 600')
            data = keypath.read_bytes()
            encrypted_pem = b'ENCRYPTED' in data
            if b'PRIVATE KEY-----' not in data:
                raise ValueError('Privaten Schlüssel auswählen; .pub und PuTTY .ppk werden nicht unterstützt / Select a private OpenSSH or PEM key')
            if os.name == 'nt':
                from .windows_native import private_key_readers
                if not private_key_readers(keypath):
                    raise ValueError('Privater SSH-Schlüssel ist für andere Benutzer lesbar. NTFS-Leserechte auf dein Konto beschränken. / Restrict private SSH key NTFS read permissions to your account.')
            if b'BEGIN OPENSSH PRIVATE KEY' in data:
                try:
                    raw = base64.b64decode(b''.join(data.splitlines()[1:-1]), validate=True)
                    offset = len(b'openssh-key-v1\x00')
                    if not raw.startswith(b'openssh-key-v1\x00'):
                        raise ValueError()
                    length = struct.unpack('>I', raw[offset:offset + 4])[0]
                    encrypted_openssh = raw[offset + 4:offset + 4 + length] != b'none'
                except Exception:
                    raise ValueError('Ungültiger OpenSSH-Schlüssel / Invalid OpenSSH key') from None
            if encrypted_openssh:
                section['key_use_agent'] = 'true'
                if Path(str(keypath) + '.pub').is_file():
                    section['key_file'] = str(keypath)
            else:
                section['key_file'] = str(keypath)
        elif mode == 'agent':
            section['key_use_agent'] = 'true'
    elif kind == 'ftps':
        section.update(explicit_tls='true', tls='false', no_check_certificate='false')
    options = {'auth_mode': mode, 'key_path': str(Path(key).expanduser().absolute()) if mode == 'key' else '',
               'agent_key': encrypted_openssh, 'secret_required': mode == 'password' or encrypted_openssh or encrypted_pem,
               'remote_directory': directory, 'server_login': True}
    if kind == 'ftps' and ca_certificate.strip():
        path, digest = trusted_ca(ca_certificate.strip())
        options.update(tls_ca_path=path, tls_ca_sha256=digest)
    return section, options


def trusted_ca(value):
    try:
        path = Path(value).expanduser()
        if not path.is_absolute() or not path.is_file():
            raise ValueError
        path = path.resolve(strict=True)
        with path.open('rb') as stream:
            contents = stream.read(2 * 1024**2 + 1)
        if len(contents) > 2 * 1024**2 or b'PRIVATE KEY-----' in contents:
            raise ValueError
        ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT).load_verify_locations(cadata=contents.decode('ascii'))
    except (OSError, RuntimeError, ValueError):
        raise ValueError('Lesbare PEM-CA-Datei auswählen. / Select a readable PEM CA certificate.') from None
    return str(path), hashlib.sha256(contents).hexdigest()


def ftps_flags(profile, section):
    if (section.get('type') != 'ftp' or section.get('explicit_tls') != 'true' or
            section.get('tls', 'false') != 'false' or section.get('no_check_certificate', 'false') != 'false' or
            any(key.startswith('override.') for key in section)):
        raise RuntimeError('FTPS benötigt explizites TLS und gültige Zertifikate. / FTPS requires verified TLS.')
    return tls_ca_flags(profile, FTPS_TLS_FLAGS, 'FTPS')


def tls_ca_flags(profile, flags, protocol):
    path, expected = profile.get('tls_ca_path'), profile.get('tls_ca_sha256')
    if path is None and expected is None:
        return flags
    try:
        actual_path, digest = trusted_ca(path)
    except (TypeError, ValueError):
        actual_path, digest = None, None
    if not actual_path or actual_path != path or digest != expected:
        raise RuntimeError(f'{protocol}-CA-Datei fehlt oder wurde geändert. CA in der Anmeldung erneut auswählen. / '
                           f'The {protocol} CA certificate is missing or changed. Select it again in the sign-in form.')
    return (*flags, '--ca-cert', path)


def file_server_identity(profile, section):
    kind = profile['kind']
    return (kind, section.get('host', '').casefold(), section.get('port', str(DEFAULT_PORTS[kind])),
            section.get('user'), profile.get('auth_mode', 'password'), profile.get('key_path', ''),
            profile.get('remote_directory', ''), profile.get('tls_ca_path'), profile.get('tls_ca_sha256'))


def clean_rclone_environment(env):
    return {key: value for key, value in env.items() if not key.upper().startswith('RCLONE_')}


def obscure(executable, password, env):
    result = subprocess.run([executable, 'obscure', '-'], input=password + '\n', capture_output=True,
                            text=True, env=env, timeout=10)
    if result.returncode or not result.stdout.strip():
        raise RuntimeError('Anmeldung konnte nicht vorbereitet werden. / Could not prepare login.')
    return result.stdout.strip()


def check_ftps(executable, profile, section, password, cancel):
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    flags = ftps_flags(profile, section)
    env = clean_rclone_environment(host_environment())
    prefix = f"RCLONE_CONFIG_{profile['id'].upper()}_"
    env.update({prefix + key.upper(): value for key, value in section.items()})
    env[prefix + 'PASS'] = obscure(executable, password, env)
    command = [executable, '--config', os.devnull, '--ask-password=false', *flags,
               'lsjson', '--no-mimetype', '--no-modtime', '--contimeout', '5s', '--timeout', '8s',
               '--low-level-retries', '1', '--retries', '1', '--', profile['id'] + ':' + profile['remote_directory']]
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    try:
        result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.PIPE, text=True, env=env, timeout=18)
    except subprocess.TimeoutExpired:
        raise RuntimeError('FTPS antwortet nicht rechtzeitig. / FTPS server timed out.') from None
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    if result.returncode:
        raise ftps_error(result.stderr)


def ftps_error(stderr):
    error = stderr.lower()
    if 'x509:' in error or 'certificate' in error or 'tls handshake' in error:
        return RuntimeError('FTPS-Zertifikat konnte nicht geprüft werden. Servername und CA prüfen. / '
                            'Could not verify the FTPS certificate. Check the server name and CA.')
    if re.search(r'\b530\b', error) or 'login incorrect' in error:
        return RuntimeError('FTPS-Anmeldung abgelehnt. Benutzer und Passwort prüfen. / FTPS sign-in rejected.')
    return RuntimeError('FTPS-Ordner nicht erreichbar. Server, Port und Ordner prüfen. / FTPS folder unavailable.')


def webdav_settings(address, user, mode, ca_certificate=''):
    from .integrations import network_address

    try:
        url = urlsplit(network_address(address, 'davs'))
        if url.scheme not in ('davs', 'dav') or url.username is not None:
            raise ValueError()
    except ValueError:
        raise ValueError('HTTPS-Adresse ohne Zugangsdaten eingeben. / Enter an HTTPS address without credentials.') from None
    user = user.strip()
    valid_user = user and ':' not in user and not any(ord(char) < 32 or ord(char) == 127 for char in user)
    if mode not in ('password', 'token') or (mode == 'password' and not valid_user):
        raise ValueError('WebDAV benötigt Benutzer und Passwort oder ein Token. / Enter a WebDAV user and password or a token.')
    scheme = 'https' if url.scheme == 'davs' else 'http'
    host = url.hostname
    authority = f'[{host}]' if ':' in host else host
    if url.port not in (None, 443 if scheme == 'https' else 80):
        authority += f':{url.port}'
    endpoint = url._replace(scheme=scheme, netloc=authority, path=url.path.rstrip('/') + '/').geturl()
    account = user if mode == 'password' else ''
    section = dict(type='webdav', url=endpoint, user=account, vendor='other', auth_redirect='false')
    extra = dict(server_login=True, auth_mode=mode, secret_required=True, remote_directory='',
                 webdav_url=endpoint, webdav_user=account)
    if ca_certificate.strip():
        if scheme != 'https':
            raise ValueError('WebDAV mit eigener CA benötigt HTTPS. / A custom WebDAV CA requires HTTPS.')
        path, digest = trusted_ca(ca_certificate.strip())
        extra.update(tls_ca_path=path, tls_ca_sha256=digest)
    return section, extra


def webdav_flags(profile, section):
    expected, _ = webdav_settings(profile['webdav_url'], profile['webdav_user'], profile['auth_mode'])
    if dict(section) != expected or profile.get('remote_directory'):
        raise RuntimeError('Gespeichertes WebDAV-Profil wurde geändert. / Saved WebDAV configuration changed.')
    flags = tls_ca_flags(profile, WEBDAV_TLS_FLAGS, 'WebDAV')
    if '--ca-cert' in flags and urlsplit(expected['url']).scheme != 'https':
        raise RuntimeError('WebDAV mit eigener CA benötigt HTTPS. / A custom WebDAV CA requires HTTPS.')
    return flags


def server_device(profile, section):
    """Bind the Linux mount label to the endpoint without exposing the login or folder."""
    endpoint = [profile['kind'], section['host'], section.get('port'), section.get('user'),
                profile.get('remote_directory', '')]
    digest = hashlib.sha256(json.dumps(endpoint).encode('utf-8')).hexdigest()
    return f"{profile['id']}:{profile['kind']}-{digest}"


def webdav_device(identifier, section, ca_sha256=None):
    """Name a verified password-based mount independently of rclone's random password encoding."""
    endpoint = json.dumps([section['url'], section['user']], ensure_ascii=False).encode('utf-8')
    device = f'{identifier}:webdav-{hashlib.sha256(endpoint).hexdigest()}'
    return f'{device}-{ca_sha256}' if ca_sha256 else device


def webdav_recovery_scope(state, path):
    """Bind a recovery receipt to a live OpenCommander WebDAV mount and profile."""
    from .online_ui import mount_path
    from .transfer_store import mount_identity

    path = Path(path)
    state = Path(state)
    if not path.is_relative_to(mount_path(state, '')):
        return None
    try:
        mount = mount_identity(path)
        if not mount or mount['filesystem'] != 'fuse.rclone':
            return None
        root = Path(mount['root'])
        identifier = root.name
        if not re.fullmatch(r'oc_[a-f0-9]{32}', identifier) or root != mount_path(state, identifier):
            return None
        config = configparser.ConfigParser(interpolation=None)
        with (state / 'online' / 'rclone.conf').open(encoding='utf-8') as stream:
            config.read_file(stream)
        section = dict(config[identifier])
        mode = 'password' if section.get('user') else 'token'
        expected, _ = webdav_settings(section['url'], section['user'], mode)
        if section != expected:
            return None
        device = mount['device']
        if device != identifier + ':':
            # Keep the mount's pinned CA in the receipt so changing trust
            # cannot reuse a receipt for the previous served filesystem.
            label = re.escape(webdav_device(identifier, section))
            if mode != 'password' or not re.fullmatch(label + r'(?:-[a-f0-9]{64})?', device):
                return None
    except (OSError, ValueError, KeyError, configparser.Error):
        return None
    identity = json.dumps([str(root), mount['device'], section], sort_keys=True).encode()
    return hashlib.sha256(identity).hexdigest()


def webdav_credentials(env, executable, identifier, mode, secret):
    # Inherited rclone flags can disable TLS or add credentials/headers.
    env = clean_rclone_environment(env)
    prefix = f'RCLONE_CONFIG_{identifier.upper()}_'
    if not secret or any(ord(char) < 32 or ord(char) == 127 for char in secret):
        raise ValueError('Gültiges WebDAV-Passwort oder Token eingeben. / Enter a valid WebDAV password or token.')
    if mode == 'token':
        env[prefix + 'BEARER_TOKEN'] = secret
    else:
        env[prefix + 'PASS'] = obscure(executable, secret, env)
    return env


def check_webdav(executable, profile, section, secret, cancel):
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    flags = webdav_flags(profile, section)
    identifier = profile['id']
    env = webdav_credentials(host_environment(), executable, identifier, profile['auth_mode'], secret)
    env.update({f'RCLONE_CONFIG_{identifier.upper()}_{key.upper()}': value for key, value in section.items()})
    command = [executable, '--config', os.devnull, '--ask-password=false', *flags,
               'lsjson', '--no-mimetype', '--no-modtime', '--contimeout', '5s', '--timeout', '8s',
               '--low-level-retries', '1', '--retries', '1', '--', identifier + ':']
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    try:
        result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.PIPE, text=True, env=env, timeout=18)
    except subprocess.TimeoutExpired:
        raise WebDAVConnectionError('WebDAV antwortet nicht rechtzeitig. / WebDAV server timed out.',
                                    'connection_webdav_timeout') from None
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    if result.returncode:
        raise webdav_error(result.stderr)


def webdav_error(stderr):
    error = stderr.lower()
    if re.search(r'\b(401|403)\b', error) or 'unauthorized' in error or 'forbidden' in error:
        return WebDAVAuthenticationError('WebDAV-Zugriff abgelehnt. Zugangsdaten und Rechte prüfen. / WebDAV access denied.')
    if 'x509:' in error or 'certificate' in error:
        return WebDAVConnectionError('WebDAV-Zertifikat konnte nicht geprüft werden. / Could not verify the WebDAV certificate.',
                                     'connection_webdav_tls')
    return WebDAVConnectionError('WebDAV-Ordner nicht erreichbar. Adresse und Freigabe prüfen. / WebDAV folder unavailable.')


def write_config(path, identifier, section):
    if not re.fullmatch(r'oc_[A-Za-z0-9]+', identifier):
        raise ValueError('Invalid profile')
    parser = configparser.ConfigParser(interpolation=None)
    parser.read(path)
    if section is None:
        if not parser.remove_section(identifier):
            return
    else:
        parser[identifier] = section  # Replace removes stale passwords and alternative auth modes.
    fd, temporary = tempfile.mkstemp(dir=path.parent, prefix='.server-')
    try:
        with os.fdopen(fd, 'w') as stream:
            parser.write(stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def desktop_webdav_supported(profile):
    if (os.name == 'nt' or profile.get('kind') != 'webdav' or profile.get('auth_mode') != 'password'
            or profile.get('tls_ca_path') or profile.get('tls_ca_sha256') or not profile.get('webdav_user')):
        return False
    url = urlsplit(profile['webdav_url'])
    return (url.scheme == 'https' and url.netloc in ('webdav.pcloud.com', 'ewebdav.pcloud.com')
            and not url.query and not url.fragment)


def desktop_webdav_login(state, profile, section):
    from http.client import HTTPSConnection, HTTPException

    webdav_flags(profile, section)
    if not desktop_webdav_supported(profile):
        raise WebDAVAuthenticationError('Desktop-Anmeldung nicht verfügbar / Desktop login unavailable')
    url = urlsplit(section['url'])
    # GNOME stores HTTPS Basic logins as HTTP with an explicit port and realm.
    # Obtain that realm from this TLS origin without following redirects.
    connection = HTTPSConnection(url.hostname, 443, timeout=8)
    try:
        connection.request('HEAD', url.path or '/')
        response = connection.getresponse()
        match = re.fullmatch(r'Basic realm="([^"\r\n]+)"', response.getheader('WWW-Authenticate', ''), re.I)
        if response.status != 401 or not match:
            raise WebDAVAuthenticationError('WebDAV-Anmeldebereich unbekannt / Unknown WebDAV realm')
    except (OSError, HTTPException, UnicodeError):
        raise WebDAVConnectionError('WebDAV nicht erreichbar / WebDAV unavailable') from None
    finally:
        connection.close()
    attributes = dict(server=url.hostname, user=section['user'], protocol='http', port='443',
                      authtype='basic', object=match[1])
    password = keyring(state, profile['id'], 'desktop_webdav', network=attributes)
    if not password:
        raise WebDAVAuthenticationError('Keine passende entsperrte Anmeldung / No matching unlocked login')
    return password


def keyring(state, identifier, action, secret=None, *, network=None):
    if os.name == 'nt':
        from .windows_native import keyring as windows_keyring
        return windows_keyring(state, identifier, action, secret)
    scope = Path(state).resolve()
    env = host_environment()
    if env.get('SNAP_NAME') == 'opencommander' and env.get('SNAP'):
        platform = Path(env['SNAP']) / 'gnome-platform/usr/lib'
        env['PYTHONPATH'] = str(platform / 'python3/dist-packages')
        env['GI_TYPELIB_PATH'] = str(platform / 'x86_64-linux-gnu/girepository-1.0')
        if env.get('SNAP_USER_DATA') and env.get('SNAP_USER_COMMON'):
            # Revision paths change on refresh. Keep distinct profile subpaths.
            data = Path(env['SNAP_USER_DATA']).resolve()
            if scope.is_relative_to(data):
                scope = Path(env['SNAP_USER_COMMON']) / 'keyring' / scope.relative_to(data)
    request = dict(state=str(scope), profile=identifier, action=action)
    if network is not None:
        request['network'] = network
    if secret is not None:
        request['secret'] = secret
    try:
        result = subprocess.run(['/usr/bin/python3', str(Path(__file__).with_name('secret_bridge.py'))],
                                input=json.dumps(request), text=True, capture_output=True,
                                env=env, timeout=60)
        value = json.loads(result.stdout)
    except Exception:
        raise RuntimeError('Linux-Schlüsselbund nicht verfügbar / Linux keyring unavailable') from None
    if result.returncode or 'error' in value:
        raise RuntimeError('Linux-Schlüsselbund nicht verfügbar oder gesperrt / Linux keyring unavailable or locked')
    return value.get('result')


def server_secret(main, profile):
    secret = getattr(main, 'server_secrets', {}).get(profile['id'])
    if profile.get('desktop_webdav'):
        config = configparser.ConfigParser(interpolation=None)
        config.read(Path(main.state_dir) / 'online' / 'rclone.conf')
        return desktop_webdav_login(main.state_dir, profile, config[profile['id']])
    if secret is None and profile.get('remember_secret'):
        secret = keyring(main.state_dir, profile['id'], 'lookup')
    mode = profile.get('auth_mode')
    if secret is None and profile.get('secret_required', mode == 'password'):
        error = WebDAVAuthenticationError if profile.get('kind') == 'webdav' else RuntimeError
        raise error('Anmeldung benötigt: „Erneut anmelden“ wählen / Sign in again to enter credentials')
    return secret


def require_ssh_agent_identity(env):
    if not env.get('SSH_AUTH_SOCK'):
        raise RuntimeError('SSH-Agent fehlt. SSH-Agent starten und Schlüssel laden. / '
                           'SSH agent unavailable. Start the agent and load your key.')
    try:
        result = subprocess.run(['ssh-add', '-l'], stdin=subprocess.DEVNULL, capture_output=True,
                                timeout=5, env=dict(env, LC_ALL='C'))
    except (OSError, subprocess.TimeoutExpired):
        raise RuntimeError('SSH-Agent konnte nicht geprüft werden. SSH-Agent und ssh-add prüfen. / '
                           'Could not check the SSH agent. Check the agent and ssh-add.') from None
    if result.returncode == 0:
        return
    if result.returncode == 1 and b'The agent has no identities' in result.stdout + result.stderr:
        raise RuntimeError('SSH-Agent enthält keine Schlüssel. Ein Schlüssel kann abgelaufen sein. '
                           'Schlüssel erneut laden und verbinden. / SSH agent has no keys. '
                           'A key may have expired. Reload your key and reconnect.')
    raise RuntimeError('SSH-Agent nicht erreichbar. SSH-Agent starten und Schlüssel laden. / '
                       'Could not reach the SSH agent. Start the agent and load your key.')


def credential_environment(main, profile):
    env = host_environment()
    if profile.get('kind') == 'ftps':
        env = clean_rclone_environment(env)
    if not profile.get('server_login'):
        return env
    secret = server_secret(main, profile)
    mode = profile.get('auth_mode')
    if profile.get('kind') == 'webdav':
        return webdav_credentials(env, rclone_runtime.binary(), profile['id'], mode, secret)
    if profile.get('agent_key'):
        if os.name == 'nt':
            from cryptography.hazmat.primitives import serialization
            try:
                key = serialization.load_ssh_private_key(Path(profile['key_path']).read_bytes(),
                                                         password=secret.encode() if secret else None)
                pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                        serialization.NoEncryption()).decode('ascii')
            except (ValueError, TypeError):
                raise RuntimeError('SSH-Schlüssel konnte nicht entsperrt werden / Could not unlock SSH key') from None
            prefix = 'RCLONE_CONFIG_' + profile['id'].upper()
            env[prefix + '_KEY_PEM'] = pem.replace('\n', r'\n')
            env[prefix + '_KEY_USE_AGENT'] = 'false'
            return env
        if not env.get('SSH_AUTH_SOCK'):
            raise RuntimeError('SSH-Agent fehlt. Linux-Schlüsselverwaltung aktivieren / SSH agent unavailable')
        askpass = Path(__file__).with_name('secret_bridge.py')
        agent_env = dict(env, SSH_ASKPASS=str(askpass), SSH_ASKPASS_REQUIRE='force',
                         DISPLAY=env.get('DISPLAY', ':0'), OPENCOMMANDER_ASKPASS='1',
                         OPENCOMMANDER_KEY_PASSPHRASE=secret or '')
        result = subprocess.run(['ssh-add', '-t', '3600', profile['key_path']], stdin=subprocess.DEVNULL,
                                capture_output=True, env=agent_env, timeout=30)
        if result.returncode:
            raise RuntimeError('SSH-Schlüssel konnte nicht entsperrt werden. Passphrase und Agent prüfen / Could not unlock SSH key')
    elif mode == 'agent' and os.name != 'nt':
        require_ssh_agent_identity(env)
    elif secret:
        # Obscure only for rclone's wire format, not for persistent storage.
        option = 'PASS' if mode == 'password' else 'KEY_FILE_PASS'
        env['RCLONE_CONFIG_' + profile['id'].upper() + '_' + option] = obscure(rclone_runtime.binary(), secret, env)
    return env


def sftp_host_keys(section):
    host, port = section['host'], section.get('port', '22')
    endpoint = host if port == '22' else f'[{host}]:{port}'
    try:
        result = subprocess.run(['ssh-keygen', '-F', endpoint, '-f', section['known_hosts_file']],
                                capture_output=True, text=True, timeout=5, env=host_environment())
    except (OSError, subprocess.TimeoutExpired):
        return ()
    if result.returncode:
        return ()
    return tuple(line for line in result.stdout.splitlines() if line and not line.startswith('#'))


def hostkey_status(target, keys):
    """Untrusted scans never replace a known key, even before the trust prompt."""
    rows = [row.split() for row in keys.decode().splitlines() if row and not row.startswith('#')]
    if not rows or any(len(row) != 3 for row in rows):
        raise ValueError('Ungültige SSH-Serverschlüssel / Invalid host keys')
    if not target.exists():
        return 'unknown'
    result = subprocess.run(['ssh-keygen', '-F', rows[0][0], '-f', str(target)],
                            capture_output=True, timeout=5, env=host_environment())
    if result.returncode not in (0, 1):
        raise RuntimeError('known_hosts nicht lesbar / Could not read known_hosts')
    known = [row.split() for row in result.stdout.decode().splitlines() if row and not row.startswith('#')]
    if not known:
        return 'unknown'
    incoming = {tuple(row[-2:]) for row in rows}
    recorded = {tuple(row[-2:]) for row in known}
    if any(kind == other and key != value for kind, key in recorded for other, value in incoming):
        raise RuntimeError('SSH-Serverschlüssel geändert! Verbindung abgebrochen. Beim Betreiber prüfen; kein automatisches Ersetzen. / SSH host key changed; connection refused')
    if not incoming & recorded:
        raise RuntimeError('SSH-Serverschlüssel stimmt nicht überein / SSH host key does not match')
    return 'known'
