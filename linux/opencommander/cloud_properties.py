"""Account-level cloud metadata. This path never lists or downloads files."""
from contextlib import nullcontext
from dataclasses import dataclass
from threading import Event
import json
import os
import time
from urllib.error import URLError
from urllib.request import HTTPRedirectHandler, Request, build_opener

from . import rclone_runtime
from .cloud_listing import CloudError, CloudListings, query, read_account_identity
from .cloud_trash import _identity, _read_section
from .external_cloud import config_for, remote_for
from .platform_support import host_environment

PROVIDERS = {'drive': 'Google Drive', 'onedrive': 'OneDrive', 'dropbox': 'Dropbox',
             'iclouddrive': 'iCloud Drive', 'pcloud': 'pCloud'}
_RENEWABLE = {'drive', 'onedrive', 'dropbox'}


@dataclass(frozen=True)
class CloudProperties:
    total: int | None = None
    used: int | None = None
    free: int | None = None
    account: str = ''
    reachable: bool = False
    repair_login: bool = False
    reconfirm_binding: bool = False


def _available_bytes(value):
    return value if type(value) is int and 0 <= value <= (1 << 63) - 1 else None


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


def _provider_account(kind, section, timeout):
    if kind == 'iclouddrive':
        return _account_name(section)
    if any(section.get(key) for key in ('impersonate', 'impersonate_email', 'service_account_file',
                                       'service_account_credentials', 'client_credentials')):
        return ''
    try:
        token = json.loads(section.get('token', '{}')).get('access_token')
    except (ValueError, TypeError, AttributeError):
        return ''
    if not isinstance(token, str) or not token or not token.isascii() or not token.isprintable():
        return ''

    headers = {'Authorization': 'Bearer ' + token, 'Accept': 'application/json'}
    if kind == 'drive':
        url = 'https://www.googleapis.com/drive/v3/about?fields=user(displayName,emailAddress)'
    elif kind == 'onedrive':
        if section.get('region', '') not in ('', 'global'):
            return ''
        url = 'https://graph.microsoft.com/v1.0/me?$select=displayName,mail,userPrincipalName'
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
    if not isinstance(payload, dict):
        return ''
    if kind == 'dropbox':
        name = payload.get('name')
        if isinstance(name, dict):
            payload = dict(payload, displayName=name.get('display_name'))
    if kind == 'pcloud' and payload.get('result') != 0:
        return ''
    return _account_name(payload)


def read_properties(main, profile, cancel: Event):
    kind = profile['kind']
    if kind not in PROVIDERS:
        raise ValueError('Unsupported cloud provider')
    binary = (rclone_runtime.icloud_binary() if kind == 'iclouddrive' else None) or rclone_runtime.binary()
    config = config_for(main, profile)
    if binary is None:
        return CloudProperties()

    # Account commands address the configured remote, including its drive/team
    # settings, without querying the selected folder or scanning its contents.
    remote, delimiter, _ = remote_for(profile, '').partition(':')
    if not delimiter or not remote:
        return CloudProperties()
    deadline = time.monotonic() + 20
    coordinated = os.name == 'nt' and not profile.get('external')
    listings = main.__dict__.setdefault('cloud_listings', CloudListings())
    environment = {key: value for key, value in host_environment().items()
                   if not key.upper().startswith('RCLONE_')}
    options = ['--contimeout', '5s', '--timeout', '8s', '--retries', '1', '--low-level-retries', '1']

    def request(*command):
        return query([binary, '--config', str(config), *command, '--json', *options, '--', remote + ':'],
                     cancel, min(deadline, time.monotonic() + 8), environment=environment,
                     provider_kind=kind, result_type=dict, optional_feature=True)

    try:
        if coordinated and kind in _RENEWABLE:
            listings.renew_oauth(rclone_runtime.binary() or binary, config, remote, cancel, deadline,
                                 provider_kind=kind)
        guard = listings.configuration_access(config, cancel, deadline) if coordinated else nullcontext()
        with guard:
            bound = dict(profile, id=remote) if profile.get('external') else profile
            section = _read_section(config, bound)
            identity = _identity(config, bound, snapshot=section)
            quota = request('about')
            try:
                info = request('config', 'userinfo') if kind != 'iclouddrive' else {}
            except CloudError as error:
                if not quota and error.repair_login:
                    raise
                info = {}
            account = _account_name(info)
            if not account and not profile.get('external'):
                remaining = min(5, deadline - time.monotonic())
                if remaining > 0:
                    try:
                        account = read_account_identity(lambda: _provider_account(kind, section, remaining),
                                                        cancel, time.monotonic() + remaining)
                    except CloudError:
                        account = ''
            if (_identity(config, bound) != identity or profile not in
                    main.online_profiles + getattr(main, 'external_cloud_profiles', [])):
                return CloudProperties(reconfirm_binding=True)
    except CloudError as error:
        return CloudProperties(repair_login=error.repair_login,
                               reconfirm_binding=getattr(error, 'reconfirm_binding', False))
    free = _available_bytes(quota.get('free'))
    if free is None:
        free = _available_bytes(quota.get('remaining'))
    return CloudProperties(_available_bytes(quota.get('total')), _available_bytes(quota.get('used')), free, account=account,
                           reachable=bool(quota or info or (account and kind != 'iclouddrive')))
