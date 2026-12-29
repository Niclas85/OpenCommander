"""Desktop integration through the host's GIO/GVFS services."""
from collections import defaultdict
from ipaddress import IPv6Address, ip_address
from pathlib import Path
import json
import os
import subprocess
import time
from urllib.parse import quote, unquote, urlsplit
from .desktop import host_environment

SMB_LOGIN_ERRORS = {
    'rejected': 'SMB-Anmeldung abgelehnt. Benutzer, Arbeitsgruppe und Passwort prüfen. / SMB sign-in rejected.',
    'timeout': 'Der SMB-Server antwortet nicht rechtzeitig. / SMB server timed out.',
    'failed': 'SMB-Verbindung fehlgeschlagen. Serveradresse und Freigabe prüfen. / SMB connection failed.',
}


class SmbDialogClosed(RuntimeError):
    pass


class DesktopHelperUnavailable(RuntimeError):
    pass


def network_address(value, protocol):
    """Accept a hostname, IP, or full URI in the desktop connection form."""
    value = value.strip()
    if '://' not in value:
        host, separator, path = value.partition('/')
        try:
            address = IPv6Address(host)
        except ValueError:
            pass
        else:
            value = f'[{address}]{separator}{path}'
        value = f'{protocol}://{value}'
    elif protocol == 'davs':
        scheme, address = value.split('://', 1)
        if scheme.lower() in ('http', 'https'):
            value = ('davs://' if scheme.lower() == 'https' else 'dav://') + address
    elif protocol == 'ftps' and urlsplit(value).scheme != 'ftps':
        raise ValueError('Für FTPS eine Serveradresse oder ftps:// verwenden. / Enter a server name or an ftps:// URL.')
    return validate_uri(value)


def validate_uri(value):
    value = value.strip()
    if any(ord(c) < 32 for c in value):
        raise ValueError('Ungültiges Zeichen in der Adresse / Invalid character in the address')
    parsed = urlsplit(value)
    if parsed.scheme not in ('smb', 'sftp', 'dav', 'davs', 'ftp', 'ftps', 'nfs', 'afp') or not parsed.hostname:
        raise ValueError('Gib eine Serveradresse mit einem unterstützten Protokoll ein. / Enter a supported server address.')
    if parsed.password is not None:
        raise ValueError('Passwort im Anmeldedialog eingeben. / Enter the password in the sign-in dialog.')
    if parsed.scheme == 'smb' and (parsed.query or parsed.fragment):
        raise ValueError('Sonderzeichen im Freigabenamen codieren oder den Server durchsuchen. / Encode special characters in the share name or browse the server.')
    if parsed.scheme in ('dav', 'davs') and (parsed.query or parsed.fragment):
        raise ValueError('WebDAV-Adresse ohne Abfrage oder Fragment eingeben. / Enter a WebDAV address without a query or fragment.')
    if parsed.scheme in ('ftps', 'nfs', 'afp') and (parsed.query or parsed.fragment):
        raise ValueError('Serveradresse ohne Abfrage oder Fragment eingeben. / Enter a server address without a query or fragment.')
    if any(c.isspace() or c == '\\' for c in parsed.hostname) or parsed.port == 0:
        raise ValueError('Ungültiger Servername oder Port / Invalid server name or port')
    if parsed.scheme == 'dav' and not loopback(parsed.hostname):
        raise ValueError('Für WebDAV ist HTTPS erforderlich. / WebDAV requires HTTPS.')
    return value


def loopback(host):
    try:
        return ip_address(host).is_loopback
    except ValueError:
        return host == 'localhost'


def is_smb_server(uri):
    parsed = urlsplit(uri)
    return parsed.scheme == 'smb' and parsed.path in ('', '/') and not (parsed.query or parsed.fragment)


def smb_share_address(server, name):
    if (not name or name in ('.', '..') or '/' in name or '\\' in name or
            any(ord(char) < 32 or ord(char) == 127 for char in name)):
        raise ValueError('Invalid SMB share name')
    return f'smb://{urlsplit(server).netloc}/{quote(name, safe="")}'


def smb_login_uri(uri, username, domain=''):
    address = urlsplit(validate_uri(uri))
    if (address.scheme != 'smb' or not username or
            any(ord(char) < 32 or char in ';\\' for char in username + domain)):
        raise ValueError('SMB-Benutzer oder Arbeitsgruppe ungültig. / Invalid SMB user or workgroup.')
    account = f'{domain};{username}' if domain else username
    if address.username is not None and unquote(address.username) != account:
        raise ValueError('Benutzer in Adresse und Eingabefeld unterscheiden sich. / Address and form specify different users.')
    authority = address.netloc.rsplit('@', 1)[-1]
    encoded = quote(username, safe='')
    if domain:
        encoded = quote(domain, safe='') + ';' + encoded
    return address._replace(netloc=f'{encoded}@{authority}').geturl()


def describe_disk_mounts(locations):
    from .filesystem import NTFS_FUSE, block_properties, linux_mounts, visible_mount
    stacks = defaultdict(list)
    try:
        for mount in linux_mounts():
            stacks[mount.root].append(mount)
    except OSError:
        return
    for location in locations:
        if not (location.get('mounted') and location['id'].startswith('file:')):
            continue
        mount = visible_mount(stacks.get(location.get('path'), ()))
        if mount is None:
            continue
        if mount.filesystem in ('ntfs', 'ntfs3', *NTFS_FUSE) or (
                mount.filesystem == 'fuseblk' and block_properties(mount.source).get('ID_FS_TYPE') == 'ntfs'):
            location['ntfs_readonly'] = mount.readonly


def iphone_access_hint(location, language):
    if location.get('id') == 'iphone:setup':
        return {
            'de': 'Entsperre das iPhone, bestätige „Vertrauen“ auf dem Gerät und prüfe den Linux-AFC-Dienst (gvfs und usbmuxd).',
            'fr': 'Déverrouillez l’iPhone, touchez « Se fier » et vérifiez le service AFC Linux (GVFS et usbmuxd).',
            'ar': 'افتح قفل iPhone واضغط على «الوثوق» وتحقق من خدمة AFC على Linux ‏(GVFS وusbmuxd).',
            'zh-Hans': '请解锁 iPhone，轻点“信任”，并检查 Linux AFC 服务（GVFS 和 usbmuxd）。',
        }.get(language, 'Unlock the iPhone, tap Trust on the device and check the Linux AFC service (GVFS and usbmuxd).')
    if location.get('kind') == 'Apple mobile device' and location.get('mounted') and not location.get('path'):
        return {
            'de': 'iPhone erkannt. Der lokale Dateipfad fehlt. Prüfe gvfs-fuse und verbinde das iPhone erneut.',
            'fr': 'iPhone détecté sans chemin local. Vérifiez gvfs-fuse et reconnectez l’iPhone.',
            'ar': 'تم اكتشاف iPhone دون مسار محلي. تحقق من gvfs-fuse وأعد توصيل iPhone.',
            'zh-Hans': '已检测到 iPhone，但缺少本地路径。请检查 gvfs-fuse 并重新连接 iPhone。',
        }.get(language, 'iPhone detected. The local file path is missing. Check gvfs-fuse and reconnect the iPhone.')
    return ''


def ntfs_mount_message(location, language):
    from .i18n import text

    readonly = location.get('ntfs_readonly')
    if readonly is None:
        return ''
    return 'NTFS · ' + text(language, 'device_ntfs_readonly' if readonly else 'device_ntfs_writable')


def invoke(action='list', identifier='', cancel=None, *, credentials=None):
    if credentials is not None:
        if (os.name == 'nt' or cancel is not None or action not in ('browse-shares', 'connect-location') or
                urlsplit(validate_uri(identifier)).scheme != 'smb'):
            raise ValueError('Direkte Anmeldung ist hier nur für Linux-SMB verfügbar. / Direct login here requires Linux SMB.')
        if not credentials.get('password') or '\x00' in credentials['password']:
            raise ValueError('Gib ein gültiges SMB-Passwort ein. / Enter a valid SMB password.')
        identifier = smb_login_uri(identifier, credentials['username'], credentials.get('domain', ''))
    if os.name == 'nt':
        from .windows_native import invoke as windows_invoke
        return windows_invoke(action, identifier, cancel)
    if cancel is not None:
        return invoke_cancellable(action, identifier, cancel)
    timeout = None
    if action in ('browse-shares', 'connect-location'):
        validate_uri(identifier)
        timeout = 120  # Includes the desktop's interactive credentials prompt.
    elif action == 'mount':
        timeout = 120  # Includes desktop authorization for an external volume.
    elif action in ('list', 'scan', 'properties', 'directory-size', 'transfer-conflicts', 'open-default', 'sign-in-browsers', 'open-sign-in'):
        timeout = 15
    request = {'action': action, 'id': identifier}
    if credentials is not None:
        request['smb_credentials'] = credentials
    result = subprocess.run(['/usr/bin/python3', str(Path(__file__).with_name('gio_bridge.py'))],
                            input=json.dumps(request),
                            text=True, encoding='utf-8', capture_output=True, env=host_environment(),
                            timeout=timeout)
    try:
        response = json.loads(result.stdout)
    except ValueError:
        raise DesktopHelperUnavailable('GVFS nicht verfügbar. Benötigt: python3-gi, gir1.2-gtk-4.0, gvfs-backends und gvfs-fuse.') from None
    if result.returncode or response.get('error'):
        if credentials is not None:
            raise RuntimeError(SMB_LOGIN_ERRORS.get(response.get('smb_error'), SMB_LOGIN_ERRORS['failed']))
        if action == 'connect-location' and response.get('smb_error') == 'dialog-closed':
            raise SmbDialogClosed('SMB connection not established.')
        raise RuntimeError(response.get('error', 'GVFS operation failed'))
    locations = response['locations']
    if action in ('list', 'mount', 'unmount', 'eject'):
        describe_disk_mounts(locations)
    elif action == 'connect-location':
        describe_disk_mounts(locations['mounts'])
    return locations


def open_accounts():
    subprocess.Popen(['gnome-control-center', 'online-accounts'],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True, env=host_environment())


def invoke_cancellable(action, identifier, cancel):
    """Only read-only scans may be terminated; never interrupt a filesystem mutation."""
    if action != 'scan':
        raise ValueError('Cancellation is only supported for directory scans')
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    command = ['/usr/bin/python3', str(Path(__file__).with_name('gio_bridge.py'))]
    request = json.dumps({'action': action, 'id': identifier})
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True, env=host_environment()) as process:
        deadline = time.monotonic() + 15
        first = True
        try:
            while True:
                if cancel.is_set():
                    raise RuntimeError('Abgebrochen / Cancelled')
                if time.monotonic() >= deadline:
                    raise subprocess.TimeoutExpired(command, 15)
                try:
                    output, _ = process.communicate(input=request if first else None, timeout=0.1)
                    break
                except subprocess.TimeoutExpired:
                    first = False
            response = json.loads(output)
            if process.returncode or response.get('error'):
                raise RuntimeError(response.get('error', 'GVFS operation failed'))
            return response['locations']
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()
