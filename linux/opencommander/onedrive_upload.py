"""Resume a single OneDrive upload session without replaying acknowledged fragments."""
from base64 import b64decode, b64encode
import json
import re
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlsplit
from urllib.request import Request, build_opener

from .onedrive_recycle import _NoRedirect, _item_route, _request, _session
from .operations import SafetyError

FRAGMENT = 10 * 320 * 1024
_CHANGED = ('OneDrive-Upload oder Quelle wurde geändert. Zwischenstand prüfen. / '
            'The OneDrive upload or source changed. Inspect the saved progress.')
_PENDING = ('OneDrive-Upload nicht bestätigt. Derselbe Auftrag kann fortgesetzt werden. / '
            'OneDrive did not confirm the upload. Resume the same job.')
_EXPIRED = ('OneDrive-Uploadsitzung fehlt oder ist abgelaufen. Ziel prüfen und Auftrag abbrechen. / '
            'The OneDrive upload session is missing or expired. Inspect the destination and cancel the job.')
_UNCONFIRMED_FINAL = ('OneDrive hat den Abschluss nicht bestätigt. Zieldatei prüfen. / '
                       'OneDrive did not confirm completion. Inspect the destination.')
_ID = re.compile(r'[A-Za-z0-9._!~-]{1,1024}')
_UPLOAD_HOSTS = ('1drv.com', 'onedrive.com', 'sharepoint.com', 'storage.live.com',
                 'graph.microsoft.com', 'microsoftpersonalcontent.com')


def _safe_url(address):
    if (not isinstance(address, str) or not 1 <= len(address) <= 16_384
            or any(not 33 <= ord(char) <= 126 for char in address)):
        raise SafetyError(_CHANGED)
    try:
        url = urlsplit(address)
        host = url.hostname or ''
        if (url.scheme != 'https' or url.username is not None or url.password is not None
                or url.port not in (None, 443) or not url.path or url.fragment
                or not any(host == allowed or host.endswith('.' + allowed) for allowed in _UPLOAD_HOSTS)):
            raise ValueError()
    except ValueError:
        raise SafetyError(_CHANGED) from None
    return address


def _encrypt(address, entropy):
    import win32crypt
    return b64encode(win32crypt.CryptProtectData(address.encode(), 'OpenCommander OneDrive', entropy,
                                                 None, None, 1)).decode('ascii')


def _decrypt(state, entropy):
    import pywintypes
    import win32crypt
    try:
        sealed = state['url']
        if not isinstance(sealed, str) or len(sealed) > 48_000:
            raise ValueError()
        address = win32crypt.CryptUnprotectData(b64decode(sealed, validate=True), entropy, None, None, 1)[1]
        return _safe_url(address.decode('ascii'))
    except (KeyError, TypeError, ValueError, UnicodeError, pywintypes.error):
        raise SafetyError(_CHANGED) from None


def _upload_request(address, method, *, data=None, headers=None):
    request = Request(_safe_url(address), data=data, headers=headers or {}, method=method)
    try:
        # This URL already authorizes only the upload. Do not attach Graph credentials.
        with build_opener(_NoRedirect).open(request, timeout=22) as response:
            if method == 'DELETE' and response.status == 204:
                return 204, {}
            raw = response.read(65_537)
            body = json.loads(raw) if len(raw) <= 65_536 else None
            if not isinstance(body, dict):
                raise ValueError()
            return response.status, body
    except HTTPError as error:
        with error:
            status = error.code
        if status in (404, 410):
            return status, {}
        raise SafetyError(f'{_PENDING} (HTTP {status})') from None
    except (URLError, OSError, ValueError):
        raise SafetyError(_PENDING) from None


def _offset(body, size):
    ranges = body.get('nextExpectedRanges')
    if not isinstance(ranges, list) or len(ranges) != 1 or not isinstance(ranges[0], str):
        raise SafetyError(_CHANGED)
    match = re.fullmatch(r'([0-9]{1,15})-([0-9]{0,15})', ranges[0])
    if not match:
        raise SafetyError(_CHANGED)
    start, end = match.groups()
    start = int(start)
    if start >= size or (end and int(end) != size - 1):
        raise SafetyError(_CHANGED)
    return start


def folder_for(config, profile_id, relative):
    drive, token = _session(config, profile_id)
    folder, separator, leaf = relative.rpartition('/')
    if (not leaf or leaf in ('.', '..') or '\\' in leaf or not leaf.isprintable()):
        raise SafetyError(_CHANGED)
    parent = _request(_item_route(drive, folder if separator else '')
                      + '?$select=id,folder,parentReference,remoteItem', token)
    reference = parent.get('parentReference')
    parent_id = parent.get('id')
    if (not isinstance(parent_id, str) or not _ID.fullmatch(parent_id)
            or not isinstance(parent.get('folder'), dict) or parent.get('remoteItem') is not None
            or (folder and (not isinstance(reference, dict) or reference.get('driveId') != drive))):
        raise SafetyError(_CHANGED)
    return drive, parent_id, leaf, token


def _require_result(item, target, size):
    drive, parent_id, leaf = target
    reference = item.get('parentReference')
    identifier = item.get('id')
    if (not isinstance(identifier, str) or not _ID.fullmatch(identifier)
            or item.get('name') != leaf or item.get('size') != size
            or not isinstance(item.get('file'), dict) or item.get('remoteItem') is not None
            or not isinstance(reference, dict) or reference.get('driveId') != drive or reference.get('id') != parent_id):
        raise SafetyError(_UNCONFIRMED_FINAL)
    return identifier


def run_upload(stream, size, destination, entropy, state, save, check, progress):
    """Return only an acknowledged provider item identifier, including after restart."""
    drive, parent_id, leaf, token = destination
    target = [drive, parent_id, leaf]
    check()
    if state:
        if state.get('target') != target or state.get('size') != size:
            raise SafetyError(_CHANGED)
        if 'item' in state:
            return state['item']
        acknowledged, attempted = state['offset'], state['attempted']
        if not 0 <= acknowledged <= attempted <= size:
            raise SafetyError(_CHANGED)
        address = _decrypt(state, entropy)
        status, body = _upload_request(address, 'GET')
        if status in (404, 410):
            raise SafetyError(_UNCONFIRMED_FINAL if attempted == size else _EXPIRED)
        offset = _offset(body, size)
        if offset not in (acknowledged, attempted):
            raise SafetyError(_CHANGED)
    else:
        route = '/drives/' + quote(drive, safe='') + '/items/' + quote(parent_id, safe='')
        route += ':/' + quote(leaf, safe='') + ':/createUploadSession'
        started = _request(route, token, create={'item': {'@microsoft.graph.conflictBehavior': 'fail', 'name': leaf}})
        address = _safe_url(started.get('uploadUrl'))
        state.update(target=target, size=size, url=_encrypt(address, entropy), offset=0, attempted=0)
        save()
        offset = 0
    stream.seek(offset)
    progress(offset)
    while offset < size:
        check()
        length = min(FRAGMENT, size - offset)
        chunk = stream.read(length)
        if len(chunk) != length:
            raise SafetyError(_CHANGED)
        end = offset + length
        state.update(offset=offset, attempted=end)
        save()
        status, body = _upload_request(address, 'PUT', data=chunk,
                                      headers={'Content-Range': f'bytes {offset}-{end-1}/{size}',
                                               'Content-Length': str(length)})
        if status in (404, 410):
            raise SafetyError(_UNCONFIRMED_FINAL if end == size else _EXPIRED)
        if end == size:
            if status not in (200, 201):
                raise SafetyError(_UNCONFIRMED_FINAL)
            identifier = _require_result(body, target, size)
            state.update(item=identifier, offset=end, attempted=end)
            state.pop('url')
            save()
            progress(end)
            return identifier
        if status != 202 or _offset(body, size) != end:
            raise SafetyError(_CHANGED)
        state['offset'] = end
        save()
        progress(end)
        offset = end
    raise SafetyError(_UNCONFIRMED_FINAL)


def cancel_upload(state, entropy):
    if 'url' not in state:
        return
    address = _decrypt(state, entropy)
    status, _ = _upload_request(address, 'DELETE')
    if status in (404, 410) and state['attempted'] == state['size']:
        raise SafetyError(_UNCONFIRMED_FINAL)


def undo_copy(engine, record, target):
    from .cloud_binding import require_profile_generation
    from .cloud_trash import _drive_history_main
    from .external_cloud import config_for, profile_at_path, remote_for
    from .onedrive_recycle import RecycleTarget, file_version, publish_target_info, recycle
    from .operations import UndoConflict
    from .windows_mounts import settle

    receipt = record['onedrive_copy']
    required = receipt['profile']
    main = _drive_history_main(engine)
    match = profile_at_path(main, target, {'onedrive'})
    if (match is None or match[0].get('external') or match[0]['id'] != required['id']
            or match[0].get('remote_directory', '') != required['remote_directory']):
        raise UndoConflict('destination_changed', target, 'Undo stopped: the original OneDrive location is unavailable.')
    profile, relative = match
    require_profile_generation(main, profile, required, for_transfer=True)
    config = config_for(main, profile)
    relative = remote_for(profile, relative).partition(':')[2]
    expected = receipt['version']
    engine.check_cancel()
    if record.get('onedrive_undo_pending') and publish_target_info(config, profile['id'], relative) is None:
        drive, token = _session(config, profile['id'])
        route = '/drives/' + quote(drive, safe='') + '/items/' + quote(expected[1], safe='')
        if drive == expected[0] and _request(route, token, missing_ok=True) is None:
            return  # Both the original path and the conditionally removed item are absent.
        raise UndoConflict('destination_changed', target, 'Undo stopped: the OneDrive file is no longer at the original path.')
    if file_version(config, profile['id'], relative, engine.cancel) != expected:
        raise UndoConflict('destination_changed', target, 'Undo stopped: the published OneDrive item changed.')
    record['onedrive_undo_pending'] = True
    engine.save()
    recycle(config, profile['id'], RecycleTarget(expected[0], expected[1], expected[2]), engine.cancel)
    try:
        settle(target)
    except (OSError, ValueError, KeyError, TypeError):
        pass  # The provider accepted the conditional operation; the mount may refresh after it.
