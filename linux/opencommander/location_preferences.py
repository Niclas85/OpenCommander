"""Location shortcuts only: changing these preferences never changes files."""
import json
import os
import re
from urllib.parse import quote, unquote, urlsplit

from .integrations import network_address, smb_login_uri


def smb_location(value):
    """Return the canonical, credential-free form of an SMB shortcut."""
    if not isinstance(value, str):
        return None
    try:
        parsed = urlsplit(network_address(value, 'smb'))
        if (parsed.scheme != 'smb' or parsed.username is not None or parsed.query or parsed.fragment or
                re.search(r'%(?![0-9a-fA-F]{2})', parsed.path)):
            return None
        parts = [unquote(part, errors='strict') for part in parsed.path.split('/') if part]
        if any(part in ('.', '..') or '/' in part or '\\' in part or
               any(ord(char) < 32 or ord(char) == 127 for char in part) for part in parts):
            return None
        host = parsed.hostname
        if ':' in host:
            host = f'[{host}]'
        else:
            host = host.encode('idna').decode('ascii').lower()
            if not re.fullmatch(r'[a-z0-9_][a-z0-9._-]*', host):
                return None
        authority = f'{host}:{parsed.port}' if parsed.port not in (None, 445) else host
        return 'smb://' + authority + ''.join('/' + quote(part, safe='') for part in parts)
    except ValueError:
        return None


def smb_name(uri):
    parsed = urlsplit(uri)
    return unquote(parsed.path.rsplit('/', 1)[-1]) or parsed.hostname


def smb_account(uri, value):
    if not isinstance(uri, str) or not isinstance(value, dict):
        return None
    username, domain = value.get('username'), value.get('domain', '')
    if not isinstance(username, str) or not isinstance(domain, str):
        return None
    try:
        smb_login_uri(uri, username, domain)
    except ValueError:
        return None
    return dict(username=username, domain=domain)


def smb_mount(row, mounts, *, root_only=False):
    """Find a unique mounted share. Never infer a local path for a subfolder."""
    target = urlsplit(row['path'])
    share, _, inner = target.path.lstrip('/').partition('/')
    if not share or (inner and root_only):
        return None
    account = row.get('smb_account')

    def matches(mount):
        if not mount['mounted'] or not mount.get('path'):
            return False
        try:
            source = urlsplit(mount['id'])
            if account:
                domain, _, user = unquote(source.username or '').rpartition(';')
                if user != account['username'] or (
                        account['domain'] and domain.casefold() != account['domain'].casefold()):
                    return False
            return (source.scheme == 'smb' and source.hostname == target.hostname and
                    (source.port or 445) == (target.port or 445) and
                    unquote(source.path.lstrip('/').split('/', 1)[0]).casefold() == unquote(share).casefold())
        except ValueError:
            return False
    found = [mount for mount in mounts if matches(mount)]
    return found[0] if len(found) == 1 else None


def location_path(value):
    if value.lower().startswith('smb://'):
        return smb_location(value)
    return os.path.normpath(value) if os.path.isabs(value) else None


def location_identity(path):
    if not path or not path.startswith('smb://'):
        return path
    parsed = urlsplit(path)
    share, _, folder = parsed.path.lstrip('/').partition('/')
    return parsed.netloc, unquote(share).casefold(), folder


def load_preferences(value):
    try:
        rows = json.loads(value)
    except (TypeError, ValueError):
        return []
    if not isinstance(rows, list):
        return []
    result, seen = [], set()
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get('path'), str):
            continue
        path = location_path(row['path'])
        key = location_identity(path)
        if path is None or key in seen:
            continue
        seen.add(key)
        name = row.get('name')
        saved = dict(path=path, name=name.strip() if isinstance(name, str) and name.strip() else path,
                     enabled=row.get('enabled') is not False,
                     custom=path.startswith('smb://') or row.get('custom') is True)
        if path.startswith('smb://') and (account := smb_account(path, row.get('smb_account'))):
            saved['smb_account'] = account
        result.append(saved)
    return result


def configured_locations(locations, preferences):
    overrides = {location_identity(row['path']): row for row in preferences}
    result, seen = [], set()
    locations = list(locations) + [(row['name'], row['path']) for row in preferences if row['custom']]
    for name, path in locations:
        path = location_path(str(path))
        key = location_identity(path)
        row = overrides.get(key)
        if path is None or key in seen or (row and not row['enabled']):
            continue
        seen.add(key)
        result.append((row['name'], row['path']) if row else (name, path))
    return result
