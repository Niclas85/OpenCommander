"""Validated server settings; credentials stay outside the rclone config."""
import base64
import configparser
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile
from urllib.parse import urlsplit

from .desktop import host_environment
from . import rclone_runtime

SERVER_KINDS = ('sftp', 'ftp', 'ftps', 'webdav')
WEBDAV_TLS_FLAGS = ('--no-check-certificate=false', '--webdav-auth-redirect=false')


class WebDAVAuthenticationError(RuntimeError):
    authentication = True


def settings(kind, host, port, user, mode, key='', directory=''):
    if kind == 'webdav':
        return webdav_settings(host, user, mode)
    host, user, directory = host.strip(), user.strip(), directory.strip()
    if kind not in SERVER_KINDS or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9.:-]*', host):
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
    return section, {'auth_mode': mode, 'key_path': str(Path(key).expanduser().absolute()) if mode == 'key' else '',
                     'agent_key': encrypted_openssh, 'secret_required': mode == 'password' or encrypted_openssh or encrypted_pem,
                     'remote_directory': directory, 'server_login': True}


def webdav_settings(address, user, mode):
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
    return section, extra


def webdav_credentials(env, executable, identifier, mode, secret):
    # Inherited rclone flags can disable TLS or add credentials/headers.
    env = {key: value for key, value in env.items() if not key.upper().startswith('RCLONE_')}
    prefix = f'RCLONE_CONFIG_{identifier.upper()}_'
    if not secret or any(ord(char) < 32 or ord(char) == 127 for char in secret):
        raise ValueError('Gültiges WebDAV-Passwort oder Token eingeben. / Enter a valid WebDAV password or token.')
    if mode == 'token':
        env[prefix + 'BEARER_TOKEN'] = secret
    else:
        result = subprocess.run([executable, 'obscure', '-'], input=secret + '\n',
                                capture_output=True, text=True, env=env, timeout=10)
        if result.returncode or not result.stdout.strip():
            raise RuntimeError('WebDAV-Anmeldung konnte nicht vorbereitet werden. / Could not prepare WebDAV login.')
        env[prefix + 'PASS'] = result.stdout.strip()
    return env


def check_webdav(executable, profile, section, secret, cancel):
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    identifier = profile['id']
    env = webdav_credentials(host_environment(), executable, identifier, profile['auth_mode'], secret)
    env.update({f'RCLONE_CONFIG_{identifier.upper()}_{key.upper()}': value for key, value in section.items()})
    command = [executable, '--config', os.devnull, '--ask-password=false', *WEBDAV_TLS_FLAGS,
               'lsjson', '--no-mimetype', '--no-modtime', '--contimeout', '5s', '--timeout', '8s',
               '--low-level-retries', '1', '--retries', '1', '--', identifier + ':']
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    try:
        result = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.PIPE, text=True, env=env, timeout=18)
    except subprocess.TimeoutExpired:
        raise RuntimeError('WebDAV antwortet nicht rechtzeitig. / WebDAV server timed out.') from None
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    if result.returncode:
        raise webdav_error(result.stderr)


def webdav_error(stderr):
    error = stderr.lower()
    if re.search(r'\b(401|403)\b', error) or 'unauthorized' in error or 'forbidden' in error:
        return WebDAVAuthenticationError('WebDAV-Zugriff abgelehnt. Zugangsdaten und Rechte prüfen. / WebDAV access denied.')
    if 'x509:' in error or 'certificate' in error:
        return RuntimeError('WebDAV-Zertifikat konnte nicht geprüft werden. / Could not verify the WebDAV certificate.')
    return RuntimeError('WebDAV-Ordner nicht erreichbar. Adresse und Freigabe prüfen. / WebDAV folder unavailable.')


def write_config(path, identifier, section):
    if not re.fullmatch(r'oc_[A-Za-z0-9]+', identifier):
        raise ValueError('Invalid profile')
    parser = configparser.ConfigParser(interpolation=None)
    parser.read(path)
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
    if not profile.get('server_login'):
        return env
    secret = getattr(main, 'server_secrets', {}).get(profile['id'])
    if secret is None and profile.get('remember_secret'):
        secret = keyring(main.state_dir, profile['id'], 'lookup')
    mode = profile.get('auth_mode')
    if secret is None and profile.get('secret_required', mode == 'password'):
        error = WebDAVAuthenticationError if profile.get('kind') == 'webdav' else RuntimeError
        raise error('Anmeldung benötigt: „Erneut anmelden“ wählen / Sign in again to enter credentials')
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
    elif mode == 'agent' and not env.get('SSH_AUTH_SOCK') and os.name != 'nt':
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
