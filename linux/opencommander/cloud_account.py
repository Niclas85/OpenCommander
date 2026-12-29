"""Provider account metadata without traversing files."""
import configparser
from datetime import datetime, timedelta, timezone
from http.client import HTTPException
import json
import threading
import time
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


def _provider_response(kind, section, timeout, *, identify=False):
    if kind not in ('drive', 'onedrive', 'dropbox', 'pcloud'):
        return {}
    overrides = ('auth_url', 'token_url', 'impersonate', 'impersonate_email',
                 'service_account_file', 'service_account_credentials', 'client_credentials')
    if any(section.get(key) not in (None, '', 'false') for key in overrides):
        return {}
    try:
        token = json.loads(section.get('token', '{}')).get('access_token')
    except (ValueError, TypeError, AttributeError):
        return {}
    if not isinstance(token, str) or not token or len(token) > 16384 or not token.isascii() or not token.isprintable():
        return {}

    headers = {'Authorization': 'Bearer ' + token, 'Accept': 'application/json'}
    if kind == 'drive':
        fields = 'permissionId' if identify else 'displayName,emailAddress'
        url = f'https://www.googleapis.com/drive/v3/about?fields=user({fields})'
    elif kind == 'onedrive':
        if section.get('region', '') not in ('', 'global'):
            return {}
        fields = 'owner,id,driveType' if identify else 'owner,id'
        url = f'https://graph.microsoft.com/v1.0/me/drive?$select={fields}'
    elif kind == 'dropbox':
        url = 'https://api.dropboxapi.com/2/users/get_current_account'
    else:
        host = section.get('hostname') or 'api.pcloud.com'
        if host not in ('api.pcloud.com', 'eapi.pcloud.com'):
            return {}
        url = f'https://{host}/userinfo'

    request = Request(url, headers=headers, method='POST' if kind == 'dropbox' else 'GET')
    try:
        with build_opener(_NoRedirect()).open(request, timeout=timeout) as response:
            raw = response.read(65_537)
        if len(raw) > 65_536:
            return {}
        payload = json.loads(raw)
        if not isinstance(payload, dict):
            return {}
    except (URLError, OSError, HTTPException, ValueError, RecursionError):
        return {}
    if kind == 'onedrive' and (not section.get('drive_id') or payload.get('id') != section['drive_id']):
        return {}
    if kind == 'pcloud' and (type(payload.get('result')) is not int or payload['result'] != 0):
        return {}
    return payload


def provider_account(kind, section, timeout):
    if kind == 'iclouddrive':
        from . import icloud_batch_rename as icloud
        icloud.validate_account(icloud.cookies(section.get('cookies')), timeout=timeout)
        return _account_name({'appleid': section.get('apple_id')})
    payload = _provider_response(kind, section, timeout)
    if kind == 'drive':
        payload = payload.get('user')
    if kind == 'onedrive':
        owner = payload.get('owner')
        payload = owner.get('user') if isinstance(owner, dict) else None
    if not isinstance(payload, dict):
        return ''
    if kind == 'dropbox':
        name = payload.get('name')
        if isinstance(name, dict):
            payload = dict(payload, displayName=name.get('display_name'))
    return _account_name(payload)


def provider_identity(kind, section, timeout):
    """Return the verified account and namespace used by this connection."""
    if kind == 'iclouddrive':
        from . import icloud_batch_rename as icloud
        return icloud.validate_account(icloud.cookies(section.get('cookies')), timeout=timeout)
    payload = _provider_response(kind, section, timeout, identify=True)
    if kind == 'drive':
        user = payload.get('user')
        identity = (user.get('permissionId'),) if isinstance(user, dict) else ()
    elif kind == 'onedrive':
        owner = payload.get('owner')
        user = owner.get('user') if isinstance(owner, dict) else None
        if payload.get('driveType') == section.get('drive_type') == 'personal':
            # /me/drive identifies the signed-in user's own personal drive.
            # Graph may omit owner.user.id for a Microsoft consumer account.
            identity = ('personal', payload.get('id'))
        else:
            identity = (user.get('id'), payload.get('id')) if isinstance(user, dict) else ()
    elif kind == 'dropbox':
        root = payload.get('root_info')
        identity = ((payload.get('account_id'), root.get('root_namespace_id'), root.get('home_namespace_id'))
                    if isinstance(root, dict) and payload.get('disabled') is False else ())
    elif kind == 'pcloud':
        user_id = payload.get('userid')
        identity = (section.get('hostname') or 'api.pcloud.com', str(user_id)) if type(user_id) is int and user_id > 0 else ()
    else:
        return ()
    return identity if all(isinstance(value, str) and 0 < len(value) <= 255 and
                           value.isprintable() and not value.isspace() for value in identity) else ()


def _expired_credential(section):
    token = json.loads(section.get('token', '{}'))
    if not isinstance(token, dict) or not isinstance(token.get('refresh_token'), str) or not token['refresh_token']:
        return False
    value = token.get('expiry')
    if not isinstance(value, str):
        return False
    try:
        expiry = datetime.fromisoformat(value.replace('Z', '+00:00'))
    except ValueError:
        return False
    return expiry.tzinfo is not None and expiry <= datetime.now(timezone.utc) + timedelta(seconds=10)


def _renew_saved_connection(kind, path, candidate, saved, cancel, deadline, locks):
    from . import cloud_listing, cloud_trash
    from .cloud_config import checked_section

    lock = locks.setdefault(candidate, threading.Lock())
    while not cancel.is_set() and time.monotonic() < deadline:
        if lock.acquire(timeout=.05):
            break
    else:
        return {}
    try:
        current = checked_section(path, candidate, expected_kind=kind)
        if not _expired_credential(current) or dict(current) != dict(saved):
            return current
        if cancel.is_set() or time.monotonic() >= deadline:
            return {}
        command = cloud_trash.provider_command({'config': str(path)})
        try:
            cloud_listing.query([*command, 'about', '--json', '--', candidate + ':'],
                                cancel, deadline, environment=cloud_trash.environment(),
                                single_item=True, kind=kind)
        except cloud_listing.CloudError:
            # The renewal can be written even if the quota endpoint is unavailable.
            pass
        return checked_section(path, candidate, expected_kind=kind)
    finally:
        lock.release()


def matching_connection(kind, config, identifier, candidates, cancel, *, renewal_locks=None):
    """Compare live sessions only when their backend settings describe the same place."""
    from .cloud_config import checked_section, CloudSetupError
    from .operations import SafetyError

    def comparable(section):
        if kind == 'iclouddrive':
            return {key: value for key, value in section.items()
                    if key not in ('cookies', 'trust_token', 'password')}
        settings = {key: value for key, value in section.items() if key != 'token'}
        token = json.loads(section.get('token', '{}'))
        if not isinstance(token, dict):
            raise ValueError('Invalid token metadata')
        settings['token_grant'] = {key: token[key] for key in ('scope', 'scp', 'token_type') if key in token}
        return settings

    failures = (OSError, ValueError, configparser.Error, CloudSetupError, SafetyError, RecursionError)
    deadline = time.monotonic() + 10
    try:
        section = checked_section(config, identifier, expected_kind=kind)
        if section.get('type') != kind:
            return None
        settings = comparable(section)
    except failures:
        return None
    identity = None
    renewable = renewal_locks is not None and kind in ('drive', 'onedrive', 'dropbox')
    for candidate, path in candidates:
        timeout = min(2, deadline - time.monotonic())
        if cancel.is_set() or timeout <= 0:
            return None
        try:
            saved = checked_section(path, candidate, expected_kind=kind)
            if comparable(saved) != settings:
                continue
            if identity is None:
                identity = provider_identity(kind, section, timeout)
                if not identity:
                    return None
            if renewable and _expired_credential(saved):
                saved = _renew_saved_connection(kind, path, candidate, saved, cancel, deadline, renewal_locks)
                if comparable(saved) != settings or _expired_credential(saved):
                    continue
            timeout = min(2, deadline - time.monotonic())
            if not cancel.is_set() and timeout > 0 and provider_identity(kind, saved, timeout) == identity:
                return candidate
        except failures:
            continue
    return None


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
