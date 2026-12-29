"""OneDrive rename previews and recoverable Graph renames by item ID."""
from dataclasses import dataclass
from datetime import datetime
import http.client
import json
from pathlib import Path
import re
from urllib.parse import quote, urlencode

from . import cloud_rename, cloud_targets, cloud_trash, commander_tools
from .operations import SafetyError


HOSTS = {'global': 'graph.microsoft.com', 'us': 'graph.microsoft.us', 'de': 'graph.microsoft.de',
         'cn': 'microsoftgraph.chinacloudapi.cn'}
FIELDS = 'id,name,eTag,cTag,size,folder,file,parentReference,deleted,remoteItem,fileSystemInfo,lastModifiedDateTime'
UNCONFIRMED = ('OneDrive-Umbenennung nicht bestätigt. Historie und Rückgängig prüfen. / '
               'OneDrive rename unconfirmed. Check History and Undo.')


class Rejected(SafetyError):
    """An explicit provider rejection, before the requested change was applied."""


class NameOccupied(Rejected):
    """Microsoft Graph rejected a move into an occupied name."""


def request(host, token, resource, *, name=None, etag=None, parent=None):
    if host not in HOSTS.values():
        raise SafetyError(cloud_trash.CHANGED)
    headers = {'Authorization': 'Bearer ' + token, 'Accept': 'application/json'}
    body = None
    if name is not None:
        headers.update({'Content-Type': 'application/json', 'If-Match': etag})
        body = {'name': name}
        if parent is not None:
            drive, item = map(segment, parent)
            body['parentReference'] = {'driveId': drive, 'id': item}
    connection = http.client.HTTPSConnection(host, timeout=12)
    try:
        connection.request('GET' if name is None else 'PATCH', '/v1.0/' + resource,
                           body=None if body is None else json.dumps(body).encode(), headers=headers)
        response = connection.getresponse()
        if response.status == 409 and parent is not None:
            raise NameOccupied(cloud_targets.NAME_OCCUPIED)
        if response.status in (404, 409, 412):
            raise Rejected(cloud_trash.CHANGED)
        if response.status == 400 and name is not None:
            raise Rejected('OneDrive lehnt den neuen Namen ab. / OneDrive rejected the new name.')
        if response.status in (401, 403):
            raise Rejected('OneDrive verweigert den Zugriff. Anmeldung und Berechtigung prüfen. / Check OneDrive sign-in and access.')
        if response.status == 429:
            raise Rejected('OneDrive begrenzt die Anfragen. Bitte später erneut versuchen. / OneDrive rate limit; retry later.')
        if response.status != 200:
            raise SafetyError(UNCONFIRMED)
        data = response.read(131_073)
        if len(data) > 131_072:
            raise ValueError
        value = json.loads(data)
        if not isinstance(value, dict):
            raise ValueError
        return value
    except (OSError, ValueError, http.client.HTTPException):
        raise SafetyError(UNCONFIRMED) from None
    finally:
        connection.close()


def segment(value):
    if not isinstance(value, str) or value in ('.', '..') or not re.fullmatch(r'[A-Za-z0-9!_.=-]{1,256}', value):
        raise SafetyError(cloud_trash.CHANGED)
    return value


def item_id(raw, default_drive):
    prefix, separator, item = raw.partition('#')
    return [segment(prefix or default_drive), segment(item)] if separator else [segment(default_drive), segment(prefix)]


def tag(value):
    return isinstance(value, str) and re.fullmatch(r'(?:W/)?"[!#-~]{1,1024}"', value) is not None


class Session:
    def __init__(self, scope, check):
        self.scope = scope
        self.check = check
        section = self.section()
        self.drive = segment(section.get('drive_id'))
        self.host = HOSTS.get(section.get('region') or 'global')
        try:
            token = json.loads(section['token'])
            self.token = token['access_token']
            if (not self.host or not re.fullmatch(r'[!-~]{1,16384}', self.token) or
                    token.get('token_type', 'Bearer').lower() != 'bearer' or
                    section.get('client_credentials', '') not in ('', 'false') or
                    any(section.get(key) for key in ('auth_url', 'token_url', 'tenant_url'))):
                raise ValueError
        except (ValueError, TypeError, KeyError, AttributeError):
            raise SafetyError('OneDrive-Anmeldung oder Verbindungsart prüfen. / Check the OneDrive sign-in and connection type.') from None
        self.digest = cloud_trash.section_digest(scope['remote'], section)
        del section['token']
        account = self.fetch('me/drive?' + urlencode({'$select': 'id'}))
        self.binding = [cloud_trash.section_digest(scope['remote'], section), segment(account.get('id'))]

    def section(self):
        return cloud_trash.configuration_section(Path(self.scope['config']), self.scope['remote'], 'onedrive')

    def fetch(self, resource, **options):
        self.check()
        if cloud_trash.section_digest(self.scope['remote'], self.section()) != self.digest:
            raise SafetyError(cloud_trash.CHANGED)
        return request(self.host, self.token, resource, **options)

    def item(self, identity, *, name=None, etag=None, parent=None):
        drive, item = map(segment, identity)
        resource = f'drives/{quote(drive, safe="")}/items/{quote(item, safe="")}'
        if name is not None:
            options = {'parent': parent} if parent is not None else {}
            acknowledged = self.fetch(resource, name=name, etag=etag, **options)
            if acknowledged.get('id') != item or acknowledged.get('name') != name:
                raise SafetyError(UNCONFIRMED)
        try:
            row = self.fetch(resource + '?' + urlencode({'$select': FIELDS}))
        except Rejected as error:
            if name is not None:
                raise SafetyError(UNCONFIRMED) from error
            raise
        parent = row.get('parentReference')
        folder = isinstance(row.get('folder'), dict)
        size, ctag, modified = row.get('size'), row.get('cTag') or '', row.get('lastModifiedDateTime')
        if isinstance(info := row.get('fileSystemInfo'), dict):
            modified = info.get('lastModifiedDateTime') or modified
        if (row.get('id') != item or not isinstance(parent, dict) or row.get('deleted') is not None or
                row.get('remoteItem') is not None or not tag(row.get('eTag')) or
                (ctag and not tag(ctag)) or not isinstance(row.get('name'), str) or
                (not folder and (not isinstance(row.get('file'), dict) or type(size) is not int or size < 0))):
            raise SafetyError(UNCONFIRMED)
        parent_id = item_id(segment(parent.get('id')), segment(parent.get('driveId') or drive))
        if parent_id[0].casefold() != drive.casefold():
            raise SafetyError(cloud_trash.CHANGED)
        return dict(id=[drive, item], parent=parent_id, name=row['name'], folder=folder, size=None if folder else size,
                    modified=modified, etag=row['eTag'], content=ctag)


@dataclass(frozen=True)
class Row:
    source: Path
    destination: Path
    stamp: tuple
    before: dict


def same_id(left, right):
    return left[0].casefold() == right[0].casefold() and left[1] == right[1]


def verify_entry(session, snapshot, name, stamp):
    _, folder, size, modified, _, _ = stamp
    if snapshot['name'] != name or snapshot['folder'] != folder or (not folder and snapshot['size'] != size):
        raise SafetyError(cloud_trash.CHANGED)
    if not folder and modified:
        try:
            if datetime.fromisoformat(modified) != datetime.fromisoformat(snapshot['modified']):
                raise ValueError
        except (TypeError, ValueError):
            raise SafetyError(cloud_trash.CHANGED) from None
    if (folder_id := session.scope.get('folder_id')) and not same_id(snapshot['parent'], item_id(folder_id, session.drive)):
        raise SafetyError(cloud_trash.CHANGED)


def preview(main, profile, entries, rule, cancel, report):
    scope, selected, rules, listed_remote, listed = cloud_rename.preview_selection(main, profile, entries, rule, cancel)
    session = Session(scope, lambda: commander_tools.check(cancel))
    if cloud_trash.section_digest(listed_remote, session.section()) != listed:
        raise SafetyError(cloud_trash.CHANGED)
    result = []
    for row in rules:
        validate_name(row.destination.name)
        stamp = selected[row.source]
        before = session.item(item_id(stamp[0], session.drive))
        verify_entry(session, before, row.source.name, stamp)
        result.append(Row(row.source, row.destination, stamp, before))
        report(len(result), row.source.name)
    if len({tuple(row.before['parent']) for row in result}) > 1:
        raise SafetyError(cloud_trash.CHANGED)
    return cloud_rename.Plan(profile['id'], scope, session.binding, tuple(result))


def validate_name(name):
    cloud_trash.relative_path(name)
    if any(char in name for char in '"*:<>?/\\|') or name != name.strip() or name.endswith('.'):
        raise SafetyError('Ungültiger OneDrive-Dateiname. / Invalid OneDrive name.')


def rename_result(before, after, name):
    return (after['name'] == name and after['etag'] != before['etag'] and
            all(after[key] == before[key] for key in ('id', 'parent', 'folder', 'size', 'content')))


def apply(main, engine, plan, *, label='multi_rename'):
    if not plan.rows:
        return
    cloud_rename.verify_profile(main, plan)
    names = cloud_targets.listing(plan.scope, engine.cancel)
    session = Session(plan.scope, engine.check_cancel)
    if session.binding != plan.account:
        raise SafetyError(cloud_trash.CHANGED)
    for row in plan.rows:
        cloud_rename.verify_selection(names, row)
        if session.item(row.before['id']) != row.before:
            raise SafetyError(cloud_trash.CHANGED)
    operation = engine.begin(label)
    try:
        for row in plan.rows:
            publish(engine, operation, session, row)
    finally:
        engine.finish(operation)


def publish(engine, operation, session, row):
    engine.check_cancel()
    cloud_trash.verify_directory(session.scope, engine.cancel)
    engine.check_cancel()
    proof = dict(scope=session.scope, account=session.binding, listed_id=row.stamp[0], before=row.before,
                 name=row.destination.name)
    record = cloud_rename.append_record(engine, operation, row, 'onedrive_rename', proof)
    try:
        after = session.item(row.before['id'], name=row.destination.name, etag=row.before['etag'])
    except Rejected:
        cloud_rename.remove_record(engine, operation, record)
        raise
    if not rename_result(row.before, after, row.destination.name):
        raise SafetyError(UNCONFIRMED)
    with engine.history_lock:
        proof['after'] = after
        engine.save()


def restore(engine, operation, record):
    proof = record['onedrive_rename']
    before, saved = proof['before'], proof.get('after')
    scope = proof['scope']
    names = cloud_targets.listing(scope, engine.cancel)
    session = Session(scope, engine.check_cancel)
    if session.binding != proof['account']:
        raise SafetyError(cloud_trash.CHANGED)
    current = session.item(before['id'])
    original_name = before['name']
    if current == before or (proof.get('undoing') and saved and rename_result(saved, current, original_name)):
        if cloud_rename.listed_stamp(names, original_name)[0] != proof['listed_id']:
            raise SafetyError(cloud_trash.CHANGED)
    else:
        if (not rename_result(before, current, proof['name']) or (saved is not None and current != saved) or
                cloud_rename.listed_stamp(names, proof['name'])[0] != proof['listed_id'] or
                not cloud_rename.available(names, original_name, proof['listed_id'])):
            raise SafetyError(cloud_trash.CHANGED)
        proof.update(after=current, undoing=True)
        engine.save()
        restored = session.item(before['id'], name=original_name, etag=current['etag'])
        if not rename_result(current, restored, original_name):
            raise SafetyError(UNCONFIRMED)
    cloud_rename.remove_record(engine, operation, record)
