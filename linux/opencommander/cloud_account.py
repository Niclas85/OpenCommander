"""Provider account display names, adapted from the desktop connection handoff."""
import json
from urllib.error import URLError
from urllib.request import HTTPRedirectHandler, Request, build_opener


def _account_name(values):
    keys = ('displayname', 'name', 'email', 'emailaddress', 'mail', 'account', 'username', 'appleid', 'userprincipalname')
    details = {str(key).casefold().replace('_', '').replace(' ', ''): value for key, value in values.items()}
    for key in keys:
        value = details.get(key)
        if isinstance(value, str) and 0 < len(value.strip()) <= 255 and value.strip().isprintable():
            return value.strip()
    return ''


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *_args, **_kwargs):
        return None


def provider_account(kind, section, timeout):
    if kind == 'iclouddrive':
        from . import icloud_batch_rename as icloud
        icloud.validate_account(icloud.cookies(section.get('cookies')), timeout=timeout)
        return _account_name({'appleid': section.get('apple_id')})
    if kind not in ('drive', 'onedrive', 'dropbox', 'pcloud'):
        return ''
    overrides = ('auth_url', 'token_url', 'impersonate', 'impersonate_email',
                 'service_account_file', 'service_account_credentials', 'client_credentials')
    if any(section.get(key) not in (None, '', 'false') for key in overrides):
        return ''
    try:
        token = json.loads(section.get('token', '{}')).get('access_token')
    except (ValueError, TypeError, AttributeError):
        return ''
    if not isinstance(token, str) or not token or len(token) > 16384 or not token.isascii() or not token.isprintable():
        return ''

    headers = {'Authorization': 'Bearer ' + token, 'Accept': 'application/json'}
    if kind == 'drive':
        url = 'https://www.googleapis.com/drive/v3/about?fields=user(displayName,emailAddress)'
    elif kind == 'onedrive':
        if section.get('region', '') not in ('', 'global'):
            return ''
        url = 'https://graph.microsoft.com/v1.0/me/drive?$select=owner,id'
    elif kind == 'dropbox':
        url = 'https://api.dropboxapi.com/2/users/get_current_account'
    else:
        host = section.get('hostname') or 'api.pcloud.com'
        if host not in ('api.pcloud.com', 'eapi.pcloud.com'):
            return ''
        url = f'https://{host}/userinfo'

    request = Request(url, headers=headers, method='POST' if kind == 'dropbox' else 'GET')
    try:
        with build_opener(_NoRedirect()).open(request, timeout=timeout) as response:
            raw = response.read(65_537)
        if len(raw) > 65_536:
            return ''
        payload = json.loads(raw)
        if not isinstance(payload, dict):
            return ''
    except (URLError, OSError, ValueError):
        return ''
    if kind == 'drive':
        payload = payload.get('user')
    if kind == 'onedrive':
        if not section.get('drive_id') or payload.get('id') != section['drive_id']:
            return ''
        owner = payload.get('owner')
        payload = owner.get('user') if isinstance(owner, dict) else None
    if not isinstance(payload, dict):
        return ''
    if kind == 'dropbox':
        name = payload.get('name')
        if isinstance(name, dict):
            payload = dict(payload, displayName=name.get('display_name'))
    if kind == 'pcloud' and payload.get('result') != 0:
        return ''
    return _account_name(payload)


def icloud_storage(section, timeout):
    """Read the iCloud account quota without traversing Drive or following redirects."""
    import http.client
    from . import icloud_batch_rename as icloud
    from .operations import SafetyError

    try:
        cookie = icloud.cookies(section.get('cookies'))
    except SafetyError:
        return {}
    connection = http.client.HTTPSConnection(icloud.SETUP, timeout=timeout)
    try:
        connection.request('GET', '/setup/ws/1/storageUsageInfo', headers={
            'Cookie': cookie, 'Accept': 'application/json', 'User-Agent': icloud.USER_AGENT,
            'Origin': 'https://www.icloud.com', 'Referer': 'https://www.icloud.com/'})
        response = connection.getresponse()
        if response.status != 200:
            return {}
        raw = response.read(65537)
        if len(raw) > 65536:
            return {}
        payload = json.loads(raw)
    except (OSError, http.client.HTTPException, ValueError, RecursionError):
        return {}
    finally:
        connection.close()
    usage = payload.get('storageUsageInfo') if isinstance(payload, dict) else None
    if not isinstance(usage, dict):
        return {}
    quota = {}
    for key in ('total', 'used'):
        value = usage.get(key + 'StorageInBytes')
        if type(value) is int and 0 <= value < 2**63:
            quota[key] = value
    if 'total' in quota and 'used' in quota:
        quota['free'] = max(0, quota['total'] - quota['used'])
    return quota
