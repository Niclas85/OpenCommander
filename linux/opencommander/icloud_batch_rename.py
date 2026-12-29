"""Rename selected iCloud Drive items with their captured version and session."""
from dataclasses import dataclass, replace
from datetime import datetime
import hashlib
import http.client
import json
from pathlib import Path
import re
import time
import unicodedata
from urllib.parse import urlsplit

from . import cloud_config, cloud_readback, cloud_rename, cloud_targets, cloud_trash, commander_tools
from .cloud_rename import Rejected
from .operations import Cancelled, SafetyError


ROOT = 'FOLDER::com.apple.CloudDocs::root'
SETUP = 'setup.icloud.com'
VALIDATE = '/setup/ws/1/validate'
FOLDERS = '/retrieveItemDetailsInFolders'
RENAME = '/renameItems'
TRASH = '/moveItemsToTrash'
TRASH_UNCONFIRMED = ('iCloud-Papierkorb nicht bestätigt. Ansicht und Anbieter-Papierkorb prüfen. / '
                     'iCloud trash not confirmed. Check the view and provider trash.')
# Match the browser headers used by rclone's iCloud Drive backend.
USER_AGENT = ('Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 '
              '(KHTML, like Gecko) Version/18.3.1 Safari/605.1.15')
EXPIRED = ('iCloud-Sitzung nicht erreichbar. Ordner neu laden oder Verbindung prüfen. / '
           'iCloud session unavailable. Reload the folder or check the connection.')
UNCONFIRMED = ('iCloud-Umbenennung nicht bestätigt. Historie und Rückgängig prüfen. / '
               'iCloud rename unconfirmed. Check History and Undo.')


class SessionRejected(Rejected):
    """Apple rejected the stored session during account validation."""


def drive_host(host):
    return isinstance(host, str) and re.fullmatch(r'(?:p[0-9]+-)?drivews\.icloud\.com', host) is not None


def session_host(value):
    try:
        url = urlsplit(value)
        if (url.scheme != 'https' or not drive_host(url.hostname) or url.netloc not in (url.hostname, url.hostname + ':443') or
                url.path not in ('', '/') or url.query or url.fragment):
            raise ValueError
        return url.hostname
    except (TypeError, ValueError, AttributeError):
        raise SafetyError(EXPIRED) from None


def cookies(value):
    # The rclone configuration stores the session as a Cookie header value.
    if not isinstance(value, str) or len(value) > 32768 or '\r' in value or '\n' in value:
        raise SafetyError(EXPIRED)
    result = []
    names = set()
    for part in value.split(';'):
        name, separator, secret = part.strip().partition('=')
        if not separator or not re.fullmatch(r'X-APPLE-[A-Za-z0-9_-]{1,120}', name, re.IGNORECASE):
            continue
        key = name.casefold()
        if key in names or not re.fullmatch(r'[\x21\x23-\x2b\x2d-\x3a\x3c-\x5b\x5d-\x7e]{1,8192}', secret):
            raise SafetyError(EXPIRED)
        names.add(key)
        result.append(f'{name}={secret}')
    if not result:
        raise SafetyError(EXPIRED)
    return '; '.join(result)


def request(host, path, cookie, data=None, *, timeout=15):
    if not (host == SETUP and path == VALIDATE or drive_host(host) and path in (FOLDERS, RENAME, TRASH)):
        raise SafetyError(EXPIRED)
    if not cookie:
        raise SafetyError(EXPIRED)
    headers = {'Cookie': cookie, 'Content-Type': 'application/json', 'Accept': 'application/json',
               'Origin': 'https://www.icloud.com', 'Referer': 'https://www.icloud.com/', 'User-Agent': USER_AGENT}
    connection = http.client.HTTPSConnection(host, timeout=timeout)
    error = {RENAME: UNCONFIRMED, TRASH: TRASH_UNCONFIRMED}.get(path, EXPIRED)
    try:
        connection.request('POST', path, body=json.dumps(data).encode() if data is not None else None, headers=headers)
        response = connection.getresponse()
        if response.status == 429:
            raise Rejected(cloud_config.ICLOUD_ERRORS['icloud_error_limit'])
        if path == VALIDATE:
            if response.status == 401:
                raise SessionRejected(EXPIRED)
            if response.status == 421:
                raw = response.read(4097)
                result = json.loads(raw) if len(raw) <= 4096 else None
                reason = result.get('reason') if isinstance(result, dict) else None
                if isinstance(reason, str) and reason.strip().casefold() == 'invalid global session':
                    raise SessionRejected(EXPIRED)
        if response.status in (401, 403, 421, 423):
            raise Rejected(EXPIRED)
        if response.status == 409 and path == RENAME:
            raise SafetyError(UNCONFIRMED)
        if response.status in (404, 409, 412):
            raise Rejected(cloud_trash.CHANGED)
        if response.status != 200:
            raise SafetyError(error)
        limit = 16 * 1024 ** 2
        payload = response.read(limit + 1)
        if len(payload) > limit:
            raise ValueError
        return json.loads(payload)
    except (OSError, ValueError, RecursionError, http.client.HTTPException):
        raise SafetyError(error) from None
    finally:
        connection.close()


def drive_id(value):
    if not isinstance(value, str) or not re.fullmatch(r'(?:FILE|FOLDER|APP_CONTAINER|APP_LIBRARY)::[\w.-]{1,150}::[\w.-]{1,160}', value, re.ASCII):
        raise SafetyError(cloud_trash.CHANGED)
    return value


def component(value):
    if not isinstance(value, str) or '/' in value:
        raise SafetyError(cloud_trash.CHANGED)
    return cloud_trash.relative_path(unicodedata.normalize('NFC', value))


def stamp_id(stamp):
    return drive_id(stamp[0].partition('#')[0])


def item_metadata(row, parent):
    if not isinstance(row, dict) or row.get('status') not in (None, '', 'OK'):
        raise SafetyError(cloud_trash.CHANGED)
    identity = drive_id(row.get('drivewsid'))
    kind = row.get('type')
    if kind not in ('FILE', 'FOLDER', 'APP_LIBRARY', 'APP_CONTAINER'):
        raise SafetyError(cloud_trash.CHANGED)
    reported_parent, etag = row.get('parentId'), row.get('etag')
    if (reported_parent and reported_parent not in (parent, parent.rsplit('::', 1)[-1]) or
            not isinstance(etag, str) or not re.fullmatch(r'[!-~]{1,1024}', etag)):
        raise SafetyError(cloud_trash.CHANGED)
    raw, ext = row.get('name'), row.get('extension')
    if not isinstance(raw, str) or (ext and not isinstance(ext, str)):
        raise SafetyError(cloud_trash.CHANGED)
    name = component(raw + ('.' + ext if ext else ''))
    size = row.get('size', 0)
    if kind == 'FILE' and (type(size) is not int or size < 0):
        raise SafetyError(cloud_trash.CHANGED)
    return dict(id=identity, parent=parent, kind=kind, name=name, etag=etag, size=size if kind == 'FILE' else None,
                modified=row.get('dateModified') if kind == 'FILE' else None)


def validated_listing(response, parent, check):
    if not isinstance(response, list) or len(response) != 1 or not isinstance(response[0], dict):
        raise SafetyError(cloud_trash.CHANGED)
    folder = response[0]
    rows = folder.get('items')
    if (folder.get('drivewsid') != parent or folder.get('status') not in (None, '', 'OK') or
            not isinstance(rows, list) or len(rows) > cloud_trash.TREE_LIMIT):
        raise SafetyError(cloud_trash.CHANGED)
    items, names = {}, set()
    for row in rows:
        check()
        item = item_metadata(row, parent)
        key = cloud_targets.key(item['name'])
        if key in names or item['id'] in items:
            raise SafetyError(cloud_trash.CHANGED)
        items[item['id']] = item
        names.add(key)
    return items


def validate_account(cookie, *, timeout=None):
    options = {} if timeout is None else {'timeout': timeout}
    account = request(SETUP, VALIDATE, cookie, **options)
    try:
        dsid = str(account['dsInfo']['dsid'])
        if not re.fullmatch(r'[0-9]{1,24}', dsid):
            raise ValueError
        host = session_host(account['webservices']['drivews']['url'])
    except (KeyError, TypeError, ValueError):
        raise SafetyError(EXPIRED) from None
    return host, hashlib.sha256(dsid.encode()).hexdigest()


class Session:
    def __init__(self, scope, check):
        self.scope = scope
        self.check = check
        self.digests = {}
        section = self.section()
        self.digest = cloud_trash.section_digest(scope['remote'], section)
        self.cookie = cookies(section.get('cookies'))
        self.check()
        self.host, account_id = validate_account(self.cookie)
        for key in ('cookies', 'trust_token', 'password'):
            section.pop(key, None)
        self.binding = [cloud_trash.section_digest(scope['remote'], section), account_id]
        prefix = scope['remote'].partition(':')[2]
        relative = '/'.join(filter(None, (prefix, scope['folder'])))
        self.parts = cloud_trash.relative_path(relative).split('/') if relative else []
        self.parent = self.folder_id()

    def section(self):
        return cloud_trash.configuration_section(Path(self.scope['config']), self.scope['remote'], 'iclouddrive')

    def check_session(self):
        self.check()
        if cloud_trash.section_digest(self.scope['remote'], self.section()) != self.digest:
            raise SafetyError(cloud_trash.CHANGED)

    def fetch(self, route, data):
        self.check_session()
        return request(self.host, route, self.cookie, data)

    def listing(self, parent):
        parent = drive_id(parent)
        response = self.fetch(FOLDERS, [{'drivewsid': parent, 'partialData': False, 'includeHierarchy': False}])
        return validated_listing(response, parent, self.check)

    def folder_id(self):
        parent = ROOT
        for part in self.parts:
            names = self.listing(parent)
            child = next((row for row in names.values() if row['name'] == component(part)), None)
            if not child or child['kind'] == 'FILE':
                raise SafetyError(cloud_trash.CHANGED)
            parent = child['id']
        if (expected := self.scope.get('folder_id')) and parent != drive_id(expected.partition('#')[0]):
            raise SafetyError(cloud_trash.CHANGED)
        return parent

    def item(self, identifier):
        result = self.listing(self.parent).get(drive_id(identifier))
        if result is None:
            raise SafetyError(cloud_trash.CHANGED)
        return result

    def require_location(self, item, name):
        if item['parent'] != self.parent or item['name'] != component(name):
            raise SafetyError(cloud_trash.CHANGED)

    def move(self, item, name):
        name = component(name)
        listing = self.listing(self.parent)
        if listing.get(item['id']) != item or any(cloud_targets.key(row['name']) == cloud_targets.key(name)
                                                  for row in listing.values()):
            raise Rejected(cloud_trash.CHANGED)
        response = self.fetch(RENAME, {'items': [{'drivewsid': item['id'], 'etag': item['etag'], 'name': name}]})
        rows = response.get('items') if isinstance(response, dict) else None
        if not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict):
            raise SafetyError(UNCONFIRMED)
        status = rows[0].get('status')
        if status in ('ETAG_CONFLICT', 'NAME_CONFLICT', 'ALREADY_EXISTS', 'NOT_FOUND', 'PERMISSION_DENIED'):
            raise Rejected(cloud_trash.CHANGED)
        if status != 'OK' or rows[0].get('drivewsid') != item['id']:
            raise SafetyError(UNCONFIRMED)
        try:
            after = self.item(item['id'])
        except Rejected as error:
            raise SafetyError(UNCONFIRMED) from error
        self.require_location(after, name)
        return after

    def file_digest(self, item, relative):
        key = item['id'], item['etag']
        if key not in self.digests:
            self.digests[key] = cloud_readback.read_sha256(self.scope, relative, self.check_session, error=EXPIRED)
        return self.digests[key]

    def fingerprint(self, item):
        base = '/'.join(filter(None, (self.scope['folder'], item['name'])))
        if item['kind'] == 'FILE':
            result = self.file_digest(item, base)
        else:
            stack, children, listings = [(item['id'], '')], [], []
            seen = {item['id']}
            deadline = time.monotonic() + 900
            while stack:
                folder, prefix = stack.pop()
                if time.monotonic() >= deadline or prefix.count('/') >= 99:
                    raise SafetyError(EXPIRED)
                rows = self.listing(folder)
                listings.append((folder, rows))
                if len(children) + len(rows) > cloud_trash.TREE_LIMIT:
                    raise SafetyError(cloud_trash.CHANGED)
                for child in rows.values():
                    self.check()
                    path = prefix + child['name']
                    identity = child['id']
                    if identity in seen:
                        raise SafetyError(cloud_trash.CHANGED)
                    seen.add(identity)
                    if child['kind'] != 'FILE':
                        stack.append((identity, path + '/'))
                        children.append((path, identity, None))
                    else:
                        children.append((path, identity, self.file_digest(child, base + '/' + path)))
            for folder, rows in listings:
                if self.listing(folder) != rows:
                    raise SafetyError(cloud_trash.CHANGED)
            result = hashlib.sha256(json.dumps(sorted(children), ensure_ascii=True).encode()).hexdigest()
        if self.item(item['id']) != item:
            raise SafetyError(cloud_trash.CHANGED)
        return result

    def verify_content(self, current, before, tree):
        if (any(current[key] != before[key] for key in ('id', 'parent', 'kind', 'size')) or
                self.fingerprint(current) != tree):
            raise SafetyError(cloud_trash.CHANGED)


@dataclass(frozen=True)
class Row:
    source: Path
    destination: Path
    stamp: tuple
    before: dict
    tree: str


def verify_entry(session, item, name, stamp):
    if item['parent'] != session.parent:
        raise SafetyError(cloud_trash.CHANGED)
    verify_listed_item(item, name, stamp)


def verify_listed_item(item, name, stamp):
    _, folder, size, modified, _, etag = stamp
    if item['name'] != component(name):
        raise SafetyError(cloud_trash.CHANGED)
    expected_etag = etag or stamp[0].partition('#')[2]
    if (item['kind'] != ('FOLDER' if folder else 'FILE') or (expected_etag and item['etag'] != expected_etag) or
            (not folder and item['size'] != size)):
        raise SafetyError(cloud_trash.CHANGED)
    if not folder and modified:
        try:
            if datetime.fromisoformat(modified) != datetime.fromisoformat(item['modified']):
                raise ValueError
        except (TypeError, ValueError):
            raise SafetyError(cloud_trash.CHANGED) from None


def capture_versions(main, profile, directory, entries, cancel):
    """Bind displayed rows lacking an rclone version to one Apple folder snapshot."""
    from .external_cloud import root_for

    def missing(entry):
        stamp = entry.cloud_stamp
        return (stamp and not stamp[-1] and not stamp[1].partition('#')[2]
                and entry.icloud_revision is None)

    if not any(missing(entry) for entry in entries):
        return entries

    def check():
        if cancel.is_set():
            raise Cancelled('Cancelled')

    check()
    listing = {}
    try:
        scope = cloud_trash.remote_scope(main, profile)
        relative = directory.relative_to(root_for(main, profile)).as_posix()
        scope['folder'] = '' if relative == '.' else relative
        session = Session(scope, check)
        account = scope['remote'].partition(':')[0] + ':'
        digest = cloud_trash.section_digest(account, session.section())
        listing = session.listing(session.parent)
        session.check_session()
    except Cancelled:
        raise
    except (SafetyError, OSError, ValueError):
        listing = {}

    result = []
    for entry in entries:
        check()
        if not missing(entry):
            result.append(entry)
            continue
        # Empty means the pane attempted verification but did not obtain a
        # matching version. A later delete must not silently adopt a new one.
        revision = ''
        if listing and entry.cloud_stamp[0] == digest:
            stamp = entry.cloud_stamp[1:]
            try:
                item = listing[stamp_id(stamp)]
                verify_entry(session, item, entry.name, stamp)
                revision = item['etag']
            except (KeyError, SafetyError):
                pass
        result.append(replace(entry, icloud_revision=revision, thumbnail_revision=revision))
    return result


def prepare_trash(scope, targets, check):
    """Capture Apple versions for the entire selection before the first move."""
    folders = {}
    plan = {}
    for relative, entry in targets:
        check()
        parent = relative.rpartition('/')[0]
        if parent not in folders:
            session = Session(dict(scope, folder=parent), check)
            folders[parent] = session, session.listing(session.parent)
        session, listing = folders[parent]
        stamp = entry.cloud_stamp[1:]
        item = listing.get(stamp_id(stamp))
        if not item:
            raise SafetyError(cloud_trash.CHANGED)
        verify_entry(session, item, entry.name, stamp)
        if entry.icloud_revision is not None and entry.icloud_revision != item['etag']:
            raise SafetyError(cloud_trash.CHANGED)
        plan[relative] = session, item
    return plan


def move_to_trash(session, item):
    # Never replace the selected ETag with a newer one after a conflict.
    identifier = item['id']
    if session.item(identifier) != item:
        raise SafetyError(cloud_trash.CHANGED)
    session.check()
    response = session.fetch(TRASH, {'items': [
        {'drivewsid': identifier, 'etag': item['etag'], 'clientId': identifier}]})
    rows = response.get('items') if isinstance(response, dict) else None
    if not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict):
        raise SafetyError(TRASH_UNCONFIRMED)
    if rows[0].get('status') in ('ETAG_CONFLICT', 'NOT_FOUND'):
        raise SafetyError(cloud_trash.CHANGED)
    if rows[0].get('status') != 'OK' or rows[0].get('drivewsid') != identifier:
        raise SafetyError(TRASH_UNCONFIRMED)


def preview(main, profile, entries, rule, cancel, report):
    scope, selected, rules, listed_remote, listed = cloud_rename.preview_selection(main, profile, entries, rule, cancel)
    session = Session(scope, lambda: commander_tools.check(cancel))
    if cloud_trash.section_digest(listed_remote, session.section()) != listed:
        raise SafetyError(cloud_trash.CHANGED)
    result, names = [], set()
    for row in rules:
        name = component(row.destination.name)
        if name == component(row.source.name):
            continue
        if cloud_targets.key(name) in names:
            raise SafetyError(cloud_trash.CHANGED)
        names.add(cloud_targets.key(name))
        stamp = selected[row.source]
        before = session.item(stamp_id(stamp))
        verify_entry(session, before, row.source.name, stamp)
        result.append(Row(row.source, row.destination.with_name(name), stamp, before, session.fingerprint(before)))
        report(len(result), row.source.name)
    return cloud_rename.Plan(profile['id'], scope, [*session.binding, session.parent], tuple(result))


def apply(main, engine, plan, *, label='multi_rename'):
    if not plan.rows:
        return
    cloud_rename.verify_profile(main, plan)
    names = cloud_targets.listing(plan.scope, engine.cancel)
    session = Session(plan.scope, engine.check_cancel)
    if [*session.binding, session.parent] != plan.account:
        raise SafetyError(cloud_trash.CHANGED)
    for row in plan.rows:
        cloud_rename.verify_selection(names, row)
        if session.item(row.before['id']) != row.before:
            raise SafetyError(cloud_trash.CHANGED)
        session.verify_content(row.before, row.before, row.tree)
    operation = engine.begin(label)
    try:
        for row in plan.rows:
            cloud_rename.publish_staged(engine, operation, session, row, 'icloud_rename')
    finally:
        engine.finish(operation)


def restore(engine, operation, record):
    proof = record['icloud_rename']
    cloud_targets.listing(proof['scope'], engine.cancel)
    session = Session(proof['scope'], engine.check_cancel)
    cloud_rename.restore_staged(engine, operation, record, session, proof, UNCONFIRMED)
