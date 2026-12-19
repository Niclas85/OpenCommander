"""Validated server settings; credentials stay outside the rclone config."""
import base64
import configparser
import ipaddress
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile
from types import SimpleNamespace
from urllib.parse import unquote, urlsplit, urlunsplit

from .platform_support import host_environment
from . import rclone_runtime

SERVER_KINDS = ('sftp', 'ftp', 'ftps', 'webdav')
INVALID_SERVER_ADDRESS = 'Serveradresse ungültig / Invalid server address'
INVALID_SERVER_PORT = 'Port zwischen 1 und 65535 eingeben / Enter a port between 1 and 65535'


def valid_server_host(host):
    if ':' in host:
        try:
            ipaddress.IPv6Address(host)
        except ValueError:
            return False
        return True
    return bool(re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9.-]*', host))


def server_address(kind, address, port, directory):
    if any(char.isspace() or not char.isprintable() for char in address):
        raise ValueError(INVALID_SERVER_ADDRESS)
    try:
        address = str(ipaddress.IPv6Address(address))
    except ValueError:
        pass
    else:
        return address, port, directory

    try:
        parsed = urlsplit(address if '://' in address else f'{kind}://{address}')
    except ValueError:
        raise ValueError(INVALID_SERVER_ADDRESS) from None
    if parsed.username is not None or parsed.password is not None or parsed.query or parsed.fragment:
        raise ValueError('Serveradresse ohne Zugangsdaten oder Suchparameter eingeben / Enter a server address without credentials or query parameters')
    if not parsed.hostname or not valid_server_host(parsed.hostname):
        raise ValueError(INVALID_SERVER_ADDRESS)
    if parsed.scheme != kind:
        raise ValueError(f'Passendes Protokoll wählen oder eine Adresse mit {kind}:// eingeben. / '
                         f'Select the matching protocol or enter an address starting with {kind}://.')
    try:
        explicit_port = parsed.port
    except ValueError:
        raise ValueError(INVALID_SERVER_PORT) from None
    if parsed.netloc.endswith(':'):
        raise ValueError(INVALID_SERVER_PORT)
    if explicit_port is not None:
        port = explicit_port
    if not directory and parsed.path:
        directory = unquote(parsed.path)
    return parsed.hostname, port, directory


def webdav_address(address):
    message = ('Gültige WebDAV-HTTPS-Adresse ohne Zugangsdaten, Abfrage oder Fragment eingeben. / '
               'Enter a valid WebDAV HTTPS address without credentials, query or fragment.')
    try:
        if ('?' in address or '#' in address or '\\' in address
                or any(char.isspace() or not char.isprintable() for char in address)):
            raise ValueError()
        parsed = urlsplit(address)
        if (parsed.scheme != 'https' or not parsed.hostname or not valid_server_host(parsed.hostname)
                or parsed.username is not None or parsed.password is not None
                or parsed.netloc.endswith(':') or parsed.port == 0):
            raise ValueError()
        return urlunsplit(('https', parsed.netloc, parsed.path or '/', '', ''))
    except ValueError:
        raise ValueError(message) from None


def webdav_endpoint(address, user):
    """Compare collection addresses without changing the configured request URL."""
    parsed = urlsplit(webdav_address(address))
    return parsed.hostname.lower(), parsed.port or 443, parsed.path.removesuffix('/'), user


def duplicate_webdav_profile(config, profiles, identifier, section):
    endpoint = webdav_endpoint(section['url'], section['user'])
    saved = read_config(config, strict=True)
    for profile in profiles:
        remote = profile['id']
        if remote == identifier or profile['kind'] != 'webdav' or remote not in saved:
            continue
        previous = saved[remote]
        try:
            if webdav_endpoint(previous.get('url', ''), previous.get('user', '')) == endpoint:
                return profile
        except ValueError:
            continue
    return None


def check_webdav_credentials(user, password):
    if (bool(user) != bool(password) or ':' in user
            or any(len(value.encode('utf-8')) > 255 or any(not c.isprintable() for c in value)
                   for value in (user, password))):
        raise ValueError('WebDAV benötigt einen Benutzer und ein Passwort oder zwei leere Felder für den Gastzugriff. / '
                         'Enter a WebDAV username and password, or leave both fields empty for guest access.')


def check_webdav_section(section, profile):
    if (set(section) - {'type', 'url', 'vendor', 'user', 'auth_redirect'}
            or section.get('type') != 'webdav' or section.get('vendor') != 'other'
            or section.get('auth_redirect') != 'false' or profile.get('remote_directory')
            or bool(section.get('user')) != bool(profile.get('secret_required'))):
        raise ValueError('Ungültige WebDAV-Konfiguration / Invalid WebDAV configuration')
    webdav_address(section.get('url', ''))


def settings(kind, host, port, user, mode, key='', directory=''):
    host, user, directory = host.strip(), user.strip(), directory.strip()
    if kind not in SERVER_KINDS:
        raise ValueError('Serverprotokoll ungültig / Invalid server protocol')
    if kind == 'webdav':
        url = webdav_address(host)
        if ':' in user or any(not c.isprintable() for c in user) or len(user.encode('utf-8')) > 255:
            raise ValueError('WebDAV-Benutzer ungültig / Invalid WebDAV username')
        return dict(type='webdav', url=url, vendor='other', user=user, auth_redirect='false'), {
            'auth_mode': 'password', 'key_path': '', 'agent_key': False, 'secret_required': bool(user),
            'remote_directory': '', 'server_login': True,
        }
    host, port, directory = server_address(kind, host, port, directory)
    port = str(port).strip()
    if not re.fullmatch(r'[0-9]{1,5}', port) or not 1 <= int(port) <= 65535:
        raise ValueError(INVALID_SERVER_PORT)
    if not user or any(c in user + directory for c in '\r\n\x00'):
        raise ValueError('Benutzer oder Startordner ungültig / Invalid user or folder')
    if mode not in ('password', 'key', 'agent') or (kind != 'sftp' and mode != 'password'):
        raise ValueError('FTP/FTPS verwendet Benutzer und Passwort / FTP requires password authentication')
    section = {'type': 'sftp' if kind == 'sftp' else 'ftp', 'host': host, 'port': str(int(port)), 'user': user}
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
    return section, {'auth_mode': mode, 'key_path': str(Path(key).expanduser().absolute()) if mode == 'key' else '',
                     'agent_key': encrypted_openssh, 'secret_required': mode == 'password' or encrypted_openssh or encrypted_pem,
                     'remote_directory': directory, 'server_login': True}


def read_config(path, *, strict=False):
    parser = configparser.ConfigParser(interpolation=None)

    def load(encoding):
        if not strict:
            parser.read(path, encoding=encoding)
            return
        try:
            with open(path, encoding=encoding) as stream:
                parser.read_file(stream)
        except FileNotFoundError:
            # The first save creates the configuration.
            pass

    try:
        load('utf-8-sig')
    except UnicodeDecodeError:
        # Older Windows versions wrote through the active ANSI code page.
        load('locale')
    return parser


def write_config(path, identifier, section):
    if not re.fullmatch(r'oc_[A-Za-z0-9]+', identifier):
        raise ValueError('Invalid profile')
    parser = read_config(path, strict=True)
    parser[identifier] = section  # Replace removes stale passwords and alternative auth modes.
    fd, temporary = tempfile.mkstemp(dir=path.parent, prefix='.server-')
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as stream:
            parser.write(stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def keyring(state, identifier, action, secret=None):
    if os.name == 'nt':
        from .windows_native import keyring as windows_keyring
        return windows_keyring(state, identifier, action, secret)
    request = dict(state=str(Path(state).resolve()), profile=identifier, action=action)
    if secret is not None:
        request['secret'] = secret
    try:
        result = subprocess.run(['/usr/bin/python3', str(Path(__file__).with_name('secret_bridge.py'))],
                                input=json.dumps(request), text=True, capture_output=True,
                                env=host_environment(), timeout=60)
        value = json.loads(result.stdout)
    except Exception:
        raise RuntimeError('Linux-Schlüsselbund nicht verfügbar / Linux keyring unavailable') from None
    if result.returncode or 'error' in value:
        raise RuntimeError('Linux-Schlüsselbund nicht verfügbar oder gesperrt / Linux keyring unavailable or locked')
    return value.get('result')


def credential_environment(main, profile):
    env = host_environment()
    if profile.get('kind') == 'webdav':
        prefix = 'RCLONE_CONFIG_' + profile['id'].upper() + '_'
        env = {name: value for name, value in env.items()
               if not name.upper().startswith(('RCLONE_WEBDAV_', prefix))}
        env['RCLONE_NO_CHECK_CERTIFICATE'] = 'false'
    if not profile.get('server_login'):
        return env
    secret = getattr(main, 'server_secrets', {}).get(profile['id'])
    if secret is None and profile.get('remember_secret'):
        secret = keyring(main.state_dir, profile['id'], 'lookup')
    mode = profile.get('auth_mode')
    if secret is None and profile.get('secret_required', mode == 'password'):
        raise RuntimeError('Anmeldung benötigt: „Erneut anmelden“ wählen / Sign in again to enter credentials')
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
    elif mode == 'agent':
        if os.name == 'nt':
            from .windows_native import ssh_agent_available
            if not ssh_agent_available():
                raise RuntimeError(
                    'SSH-Agent fehlt. Pageant oder den Windows-OpenSSH-Agent starten, Schlüssel laden und erneut verbinden. / '
                    'SSH agent unavailable. Start Pageant or the Windows OpenSSH agent, load your key and reconnect.')
        elif not env.get('SSH_AUTH_SOCK'):
            raise RuntimeError('SSH-Agent fehlt / SSH agent unavailable')
    elif secret:
        # Obscure only for rclone's wire format, not for persistent storage.
        result = subprocess.run([rclone_runtime.binary(), 'obscure', '-'], input=secret + '\n',
                                capture_output=True, text=True, env=env, timeout=10)
        if result.returncode:
            raise RuntimeError('Anmeldung konnte nicht vorbereitet werden / Could not prepare login')
        option = 'PASS' if mode == 'password' else 'KEY_FILE_PASS'
        env['RCLONE_CONFIG_' + profile['id'].upper() + '_' + option] = result.stdout.strip()
    return env


def verify_webdav(state_dir, profile, section, password, cancel):
    check_webdav_section(section, profile)
    check_webdav_credentials(section['user'], password)
    binary = rclone_runtime.ensure_cloud_backend(cancel)
    candidate = SimpleNamespace(state_dir=state_dir, server_secrets={profile['id']: password})
    env = credential_environment(candidate, profile)
    prefix = 'RCLONE_CONFIG_' + profile['id'].upper() + '_'
    env.update({prefix + key.upper(): value for key, value in section.items()})
    command = [binary, '--config', 'NUL' if os.name == 'nt' else os.devnull, 'lsjson', profile['id'] + ':',
               '--dirs-only', '--max-depth', '1', '--contimeout', '5s', '--timeout', '7s', '--retries', '1', '--low-level-retries', '1']
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    try:
        result = subprocess.run(command, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, env=env, timeout=14)
    except subprocess.TimeoutExpired:
        raise RuntimeError('WebDAV antwortet nicht rechtzeitig. / WebDAV server timed out.') from None
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    if not result.returncode:
        return
    error = result.stderr.lower()
    if b'401' in error or b'unauthorized' in error or b'403' in error or b'forbidden' in error:
        raise RuntimeError('WebDAV-Anmeldung abgelehnt. Benutzer, Passwort und Freigabe prüfen. / '
                           'WebDAV sign-in rejected. Check your username, password and share permissions.')
    if b'x509' in error or b'certificate' in error:
        raise RuntimeError('WebDAV-TLS-Zertifikat konnte nicht geprüft werden. / Could not verify the WebDAV TLS certificate.')
    if b'timeout' in error or b'timed out' in error or b'deadline exceeded' in error:
        raise RuntimeError('WebDAV antwortet nicht rechtzeitig. / WebDAV server timed out.')
    raise RuntimeError('WebDAV-Verbindung fehlgeschlagen. HTTPS-Adresse und Erreichbarkeit prüfen. / '
                       'WebDAV connection failed. Check the HTTPS address and server availability.')


def verify_sftp_password(state_dir, profile, section, password, cancel):
    """Check a candidate login without replacing the saved remote or password."""
    binary = rclone_runtime.ensure_cloud_backend(cancel)
    candidate = SimpleNamespace(state_dir=state_dir, server_secrets={profile['id']: password})
    env = credential_environment(candidate, profile)
    prefix = 'RCLONE_CONFIG_' + profile['id'].upper() + '_'
    env.update({prefix + option.upper(): value for option, value in section.items()})
    command = [binary, '--config', 'NUL' if os.name == 'nt' else os.devnull,
               'lsjson', profile['id'] + ':' + profile['remote_directory'],
               '--stat', '--contimeout', '5s', '--timeout', '6s', '--retries', '1', '--low-level-retries', '1']
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    try:
        result = subprocess.run(command, capture_output=True, env=env, timeout=12)
    except subprocess.TimeoutExpired:
        raise RuntimeError('SFTP-Anmeldung dauerte zu lange. Server und Netzwerk prüfen. / SFTP sign-in timed out.') from None
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    if result.returncode == 0:
        return
    error = result.stderr.lower()
    if b'unable to authenticate' in error or b'authentication failed' in error or b'permission denied (password' in error:
        raise RuntimeError('SFTP-Anmeldung abgelehnt. Benutzername und Passwort prüfen. / SFTP sign-in rejected. Check username and password.')
    if b'knownhosts:' in error or b'host key' in error:
        raise RuntimeError('SSH-Serveridentität konnte nicht bestätigt werden. Fingerabdruck prüfen. / Verify the SSH host fingerprint.')
    if b'directory not found' in error or b'object not found' in error:
        raise RuntimeError('SFTP-Startordner wurde nicht gefunden. / SFTP initial folder not found.')
    raise RuntimeError('SFTP-Verbindung konnte nicht geprüft werden. Server, Port und Startordner prüfen. / Check the SFTP server, port and initial folder.')


def hostkey_status(target, keys):
    """Untrusted scans never replace a known key, even before the trust prompt."""
    rows = [row.split() for row in keys.decode().splitlines() if row and not row.startswith('#')]
    if not rows or any(len(row) != 3 for row in rows):
        raise ValueError('Ungültige SSH-Serverschlüssel / Invalid host keys')
    if not target.exists():
        return 'unknown'
    try:
        result = subprocess.run(['ssh-keygen', '-F', rows[0][0], '-f', str(target)],
                                capture_output=True, timeout=5, env=host_environment())
    except FileNotFoundError:
        raise RuntimeError('SSH-Hostschlüssel konnten nicht geprüft werden. OpenSSH-Client (ssh-keygen) installieren und erneut verbinden. / '
                           'SSH host keys could not be checked. Install the OpenSSH client (ssh-keygen), then reconnect.') from None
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
