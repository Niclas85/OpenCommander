"""Conditional OneDrive Graph operations for app-managed Windows connections."""
import configparser
from dataclasses import dataclass
from datetime import datetime
from http.client import HTTPException
import json
import re
import ssl
from urllib.error import HTTPError, URLError
from urllib.parse import quote, unquote, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


_GRAPH = 'https://graph.microsoft.com/v1.0'
_CHANGED = 'OneDrive-Element hat sich geändert. Dateiliste neu laden. / OneDrive item changed; reload the folder.'
_UNVERIFIED = 'OneDrive-Element konnte nicht sicher zugeordnet werden. / Could not verify the OneDrive item.'
_RECYCLE_UNCERTAIN = ('Ergebnis unklar. OneDrive-Papierkorb und Dateiliste prüfen. / '
                      'Check the OneDrive recycle bin and file list.')


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, request, fp, code, message, headers, url):
        return None


class OneDriveNameConflict(FileExistsError):
    """The provider declined to publish because the name is occupied."""


def _request(route, token, *, etag=None, patch=None, create=None, missing_ok=False):
    method = 'POST' if create is not None else 'PATCH' if patch is not None else 'DELETE' if etag else 'GET'
    headers = {'Authorization': 'Bearer ' + token, 'Cache-Control': 'no-cache'}
    if etag:
        headers['If-Match'] = etag
    data = None
    if create is not None or patch is not None:
        headers['Content-Type'] = 'application/json'
        data = json.dumps(create if create is not None else patch).encode()
    request = Request(_GRAPH + route, data=data, headers=headers, method=method)
    try:
        with build_opener(_NoRedirect).open(request, timeout=10) as response:
            if method == 'DELETE':
                if response.status != 204:
                    raise RuntimeError(_RECYCLE_UNCERTAIN)
                return
            data = response.read(65537)
            if len(data) <= 65536:
                value = json.loads(data)
                if isinstance(value, dict):
                    return value
    except HTTPError as error:
        with error:
            status = error.code
        if status == 404 and missing_ok:
            return None
        if status == 409 and (patch is not None or create is not None):
            raise OneDriveNameConflict() from None
        if status in (404, 412):
            raise RuntimeError(_CHANGED) from None
        if status in (401, 403):
            raise RuntimeError('OneDrive-Anmeldung oder Berechtigung prüfen. / Check OneDrive sign-in and permissions.') from None
        if method == 'DELETE' and (300 <= status < 400 or status == 408 or status >= 500):
            raise RuntimeError(_RECYCLE_UNCERTAIN) from None
        raise RuntimeError(f'OneDrive-Anfrage fehlgeschlagen (HTTP {status}). / OneDrive request failed.') from None
    except (URLError, OSError, HTTPException) as error:
        if method == 'DELETE':
            raise RuntimeError(_RECYCLE_UNCERTAIN) from None
        reason = error.reason if isinstance(error, URLError) else error
        if isinstance(reason, ssl.SSLCertVerificationError):
            raise RuntimeError('OneDrive-Zertifikat konnte nicht geprüft werden. / Could not verify the OneDrive TLS certificate.') from None
        # Report only the exception class and numeric system code. Provider
        # replies, proxy addresses and request headers can contain account data.
        error_number = getattr(reason, 'errno', None)
        detail = f'{type(reason).__name__} {error_number}' if isinstance(error_number, int) else type(reason).__name__
        raise RuntimeError(f'OneDrive ist vorübergehend nicht erreichbar ({detail}). / OneDrive is temporarily unreachable.') from None
    except (ValueError, UnicodeError):
        pass
    raise RuntimeError(_UNVERIFIED)


@dataclass(frozen=True)
class RecycleTarget:
    drive: str
    item: str
    etag: str


def _session(config, profile_id):
    parser = configparser.ConfigParser(interpolation=None)
    try:
        parser.read(config, encoding='utf-8-sig')
        section = parser[profile_id]
        drive = section['drive_id']
        token = json.loads(section['token'])['access_token']
        if (section.get('type') != 'onedrive' or section.get('region', 'global') != 'global'
                or any(section.get(key) for key in ('root_folder_id', 'tenant_url'))
                or not isinstance(token, str) or not re.fullmatch(r'[!-~]+', token)
                or not re.fullmatch(r'[A-Za-z0-9._!~-]+', drive)):
            raise ValueError()
    except (KeyError, TypeError, ValueError, configparser.Error, OSError):
        raise RuntimeError('Diese OneDrive-Verbindung unterstützt den direkten Papierkorb nicht. / Direct recycling is unavailable for this OneDrive connection.') from None
    return drive, token


def _item_route(drive, relative):
    root = '/drives/' + quote(drive, safe='') + '/root'
    if not relative:
        return root
    parts = relative.split('/')
    if not all(part and part not in ('.', '..') and '\\' not in part and part.isprintable() for part in parts):
        raise RuntimeError(_UNVERIFIED)
    return root + ':/' + '/'.join(quote(part, safe='') for part in parts)


def publish_target_info(config, profile_id, relative):
    """Get a file or folder straight from Graph, independently of the WinFsp cache."""
    drive, token = _session(config, profile_id)
    fields = '?$select=id,name,size,folder,parentReference,remoteItem'
    return _request(_item_route(drive, relative) + fields, token, missing_ok=True)


def publish_file(config, profile_id, version, parent_path, name, cancel):
    """Publish the known staging object with Microsoft's no-replace policy."""
    from .operations import Cancelled

    drive, token = _session(config, profile_id)
    owner, identifier, etag, _, _, times = version
    if owner != drive or '/' in name or '\\' in name or not name or not name.isprintable():
        raise RuntimeError(_UNVERIFIED)
    folder = _request(_item_route(drive, parent_path) + '?$select=id,folder,parentReference,remoteItem', token)
    parent_id = folder.get('id')
    if (not isinstance(folder.get('folder'), dict) or 'remoteItem' in folder
            or not isinstance(parent_id, str) or not re.fullmatch(r'[A-Za-z0-9._!~-]+', parent_id)
            or (parent_path and not _same_drive_id(drive, (folder.get('parentReference') or {}).get('driveId')))):
        raise RuntimeError(_UNVERIFIED)
    if cancel.is_set():
        raise Cancelled()
    path = '/drives/' + quote(drive, safe='') + '/items/' + quote(identifier, safe='')
    fields = {'name': name, 'parentReference': {'id': parent_id, 'driveId': drive}}
    if times:
        fields['fileSystemInfo'] = times
    result = _request(path + '?@microsoft.graph.conflictBehavior=fail', token, etag=etag, patch=fields)
    if result.get('id') != identifier or result.get('name') != name:
        raise RuntimeError(_UNVERIFIED)


def file_version(config, profile_id, relative, cancel, *, include_times=False):
    """Read the provider's version of a regular file in its owning drive."""
    from .operations import Cancelled

    if cancel.is_set():
        raise Cancelled()
    parts = relative.split('/')
    if not all(part and part not in ('.', '..') and '\\' not in part and part.isprintable() for part in parts):
        raise RuntimeError(_UNVERIFIED)
    drive, token = _session(config, profile_id)
    base = '/drives/' + quote(drive, safe='')
    route = base + '/root:/' + '/'.join(quote(part, safe='') for part in parts)
    fields = '?$select=id,name,eTag,cTag,size,parentReference,remoteItem,file,deleted'
    if include_times:
        fields += ',fileSystemInfo'
    item = _request(route + fields, token)
    parent = item.get('parentReference')
    identifier, etag, ctag, size = (item.get(key) for key in ('id', 'eTag', 'cTag', 'size'))
    if (item.get('name') != parts[-1] or not isinstance(item.get('file'), dict)
            or any(key in item for key in ('remoteItem', 'deleted'))
            or not isinstance(parent, dict) or not _same_drive_id(drive, parent.get('driveId'))
            or not isinstance(identifier, str) or not re.fullmatch(r'[A-Za-z0-9._!~-]+', identifier)
            or not all(isinstance(tag, str) and re.fullmatch(r'"[ !#-~]+"', tag) for tag in (etag, ctag))
            or type(size) is not int or size < 0):
        raise RuntimeError(_UNVERIFIED)
    if cancel.is_set():
        raise Cancelled()
    result = [drive, identifier, etag, ctag, size]
    if include_times:
        values = item.get('fileSystemInfo') or {}
        if not isinstance(values, dict):
            raise RuntimeError(_UNVERIFIED)
        result.append({key: values[key] for key in ('createdDateTime', 'lastModifiedDateTime')
                       if isinstance(values.get(key), str)})
    return result


def folder_versions(config, profile_id, relative, check):
    """Read a scoped tree of OneDrive object versions without reading file data."""
    drive, token = _session(config, profile_id)
    base = '/drives/' + quote(drive, safe='')
    fields = 'id,name,size,eTag,cTag,file,folder,parentReference,remoteItem,deleted'
    versions, identities = {}, set()
    missing_file_version = False

    def version(item, path, name, parent_id=None, *, root=False):
        nonlocal missing_file_version
        if not isinstance(item, dict):
            raise RuntimeError(_UNVERIFIED)
        identifier, parent, etag = (item.get(key) for key in ('id', 'parentReference', 'eTag'))
        valid_id = lambda value: isinstance(value, str) and re.fullmatch(r'[A-Za-z0-9._!~-]+', value)
        directory = isinstance(item.get('folder'), dict)
        file = isinstance(item.get('file'), dict)
        tag, size = item.get('cTag'), item.get('size')
        if (not valid_id(identifier) or identifier in identities or item.get('name') != name
                or not name or name in ('.', '..') or '/' in name or chr(92) in name or not name.isprintable()
                or path in versions or any(key in item for key in ('remoteItem', 'deleted'))
                or not isinstance(parent, dict) or not _same_drive_id(drive, parent.get('driveId'))
                or not valid_id(parent.get('id'))
                or (parent_id is not None and parent['id'] != parent_id)
                or directory == file or (root and not directory)
                or not isinstance(etag, str) or not re.fullmatch(r'"[ !#-~]+"', etag)
                or type(size) is not int or size < 0):
            raise RuntimeError(_UNVERIFIED)
        if file and (not isinstance(tag, str) or not re.fullmatch(r'"[ !#-~]+"', tag)):
            missing_file_version = True
        # OneDrive updates eTags for metadata too. Folder membership, object
        # identity and file cTags provide the content proof across these updates.
        versions[path] = (directory, None if directory else size, identifier, parent['id'],
                          None if directory else tag)
        identities.add(identifier)
        return identifier, directory

    check()
    item = _request(_item_route(drive, relative) + '?$select=' + fields, token)
    identifier, _ = version(item, '.', relative.rsplit('/', 1)[-1], root=True)
    folders = [('.', identifier)]
    while folders:
        path, identifier = folders.pop()
        children = f'{base}/items/{quote(identifier, safe="")}/children'
        route = children + '?$top=50&$select=' + fields
        pages = set()
        while route:
            check()
            if route in pages:
                raise RuntimeError(_UNVERIFIED)
            pages.add(route)
            page = _request(route, token)
            items = page.get('value')
            if not isinstance(items, list):
                raise RuntimeError(_UNVERIFIED)
            for child in items:
                name = child.get('name') if isinstance(child, dict) else None
                if not isinstance(name, str):
                    raise RuntimeError(_UNVERIFIED)
                key = name if path == '.' else f'{path}/{name}'
                child_id, directory = version(child, key, name, identifier)
                if directory:
                    folders.append((key, child_id))
            next_page = page.get('@odata.nextLink')
            route = None
            if next_page is not None:
                if not isinstance(next_page, str) or not next_page.isascii() or not next_page.isprintable():
                    raise RuntimeError(_UNVERIFIED)
                url = urlsplit(next_page)
                if (url.scheme != 'https' or url.netloc != 'graph.microsoft.com' or url.fragment
                        or unquote(url.path) != '/v1.0' + unquote(children) or not url.query):
                    raise RuntimeError(_UNVERIFIED)
                route = children + '?' + url.query
    check()
    return None if missing_file_version else (drive, versions)


def prepare_recycle(config, profile_id, relative, entry, cancel):
    from .operations import Cancelled

    if cancel.is_set():
        raise Cancelled()
    parts = relative.split('/')
    if not all(part and part not in ('.', '..') and '\\' not in part and part.isprintable() for part in parts):
        raise RuntimeError(_UNVERIFIED)
    if parts[-1] != entry.name or entry.link or entry.member:
        raise RuntimeError(_UNVERIFIED)
    drive, token = _session(config, profile_id)
    item_id = entry.provider_id
    if '#' in item_id:
        owner, _, item_id = item_id.partition('#')
        if not _same_drive_id(drive, owner):
            raise RuntimeError(_UNVERIFIED)
    if not re.fullmatch(r'[A-Za-z0-9._!~-]+', item_id):
        raise RuntimeError(_UNVERIFIED)
    base = '/drives/' + quote(drive, safe='')
    path_route = base + '/root:/' + '/'.join(quote(part, safe='') for part in parts)
    item = _request(path_route, token)
    parent = item.get('parentReference')
    etag = item.get('eTag')
    facets_match = isinstance(item.get('folder' if entry.directory else 'file'), dict)
    if (item.get('id') != item_id or item.get('name') != entry.name or not facets_match
            or any(key in item for key in ('remoteItem', 'root', 'deleted'))
            or not isinstance(parent, dict) or not _same_drive_id(drive, parent.get('driveId')) or not parent.get('id')
            or not isinstance(etag, str) or not re.fullmatch(r'"[ !#-~]+"', etag)):
        raise RuntimeError(_CHANGED)
    if not entry.directory:
        info = item.get('fileSystemInfo')
        changed = info.get('lastModifiedDateTime') if isinstance(info, dict) else None
        changed = changed or item.get('lastModifiedDateTime')
        try:
            modified = datetime.fromisoformat(changed.replace('Z', '+00:00')).timestamp()
        except (ValueError, AttributeError, OverflowError, OSError):
            raise RuntimeError(_UNVERIFIED) from None
        if item.get('size') != entry.size or abs(modified - entry.modified) >= 1:
            raise RuntimeError(_CHANGED)
    return RecycleTarget(drive, item_id, etag)


def _same_drive_id(configured, observed):
    if configured == observed:
        return True
    # Personal OneDrive CIDs are 16 hex digits. Graph and rclone can spell the
    # same CID in different case. Opaque drive IDs must still compare exactly.
    return (isinstance(observed, str) and re.fullmatch(r'[0-9a-fA-F]{16}', configured) is not None
            and configured.lower() == observed.lower())


def recycle(config, profile_id, target, cancel):
    from .operations import Cancelled

    if cancel.is_set():
        raise Cancelled()
    drive, token = _session(config, profile_id)
    if target.drive != drive:
        raise RuntimeError(_CHANGED)
    # Never retry an ambiguous DELETE. Another attempt needs a fresh confirmation.
    route = '/drives/' + quote(drive, safe='') + '/items/' + quote(target.item, safe='')
    _request(route, token, etag=target.etag)
