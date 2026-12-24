"""Rename pCloud folders by ID using the API's no-replacement folder behavior."""
from dataclasses import dataclass, replace
from email.utils import parsedate_to_datetime
import hashlib
import http.client
import json
from pathlib import Path
import re
from time import sleep
from urllib.parse import urlencode

from . import cloud_rename, cloud_targets, cloud_trash, commander_tools
from .cloud_rename import Rejected
from .operations import Cancelled, SafetyError


HOSTS = {'api.pcloud.com', 'eapi.pcloud.com'}
ROUTES = {'userinfo', 'listfolder', 'renamefolder'}
UNCONFIRMED = ('pCloud-Umbenennung nicht bestätigt. Historie und Rückgängig prüfen. / '
               'pCloud rename unconfirmed. Check History and Undo.')
FILES_UNSUPPORTED = ('pCloud bietet für Dateien kein direktes Umbenennen mit sicherem Schutz vor Überschreiben. '
                     '/ pCloud file rename has no supported no-overwrite option.')


def is_pcloud_path(main, path):
    from .transfers_ui import reservation_path

    roots = list(cloud_trash.alias_roots(main, 'pcloud', include_unknown=False))
    direct = cloud_trash.location(main, path)
    if (direct and direct['kind'] == 'pcloud') or cloud_trash.gvfs_provider_kind(path) == 'pcloud':
        return True
    if not roots:
        return False
    resolved = reservation_path(path.parent) / path.name
    return any(path.is_relative_to(root) or resolved.is_relative_to(root) for root in roots)


def request(host, token, route, **parameters):
    if host not in HOSTS or route not in ROUTES:
        raise SafetyError(cloud_trash.CHANGED)
    endpoint = '/' + route + ('?' + urlencode(parameters) if parameters else '')
    connection = http.client.HTTPSConnection(host, timeout=15)
    try:
        connection.request('POST' if route == 'renamefolder' else 'GET', endpoint,
                           headers={'Authorization': 'Bearer ' + token, 'Accept': 'application/json'})
        response = connection.getresponse()
        if response.status in (401, 403, 409, 429):
            raise Rejected(cloud_trash.CHANGED)
        if response.status != 200:
            raise SafetyError(UNCONFIRMED)
        limit = 16 * 1024 ** 2
        payload = response.read(limit + 1)
        if len(payload) > limit:
            raise ValueError
        value = json.loads(payload)
        if not isinstance(value, dict) or type(value.get('result')) is not int:
            raise ValueError
        result = value['result']
        if result in (1000, 2000, 2003):
            raise Rejected('pCloud verweigert den Zugriff. Anmeldung und Freigabe prüfen. / Check pCloud sign-in and access.')
        if result in (1002, 1017, 1037, 2001, 2002, 2004, 2005, 2008, 2023, 2042, 2043, 4000):
            raise Rejected(cloud_trash.CHANGED)
        if result != 0:
            raise SafetyError(UNCONFIRMED)
        return value
    except (OSError, ValueError, RecursionError, http.client.HTTPException):
        raise SafetyError(UNCONFIRMED) from None
    finally:
        connection.close()


def number(value):
    if type(value) is not int or not 0 <= value < 2**64:
        raise SafetyError(cloud_trash.CHANGED)
    return value


def folder_number(identifier):
    if not isinstance(identifier, str) or not re.fullmatch(r'd[0-9]{1,20}', identifier):
        raise SafetyError(cloud_trash.CHANGED)
    return number(int(identifier[1:]))


def name_component(name):
    if not isinstance(name, str) or '/' in name:
        raise SafetyError(cloud_trash.CHANGED)
    return cloud_trash.relative_path(name)


def folder_metadata(row):
    if not isinstance(row, dict) or row.get('isfolder') is not True:
        raise SafetyError(cloud_trash.CHANGED)
    identifier = number(row.get('folderid'))
    expected = 'd' + str(identifier)
    if row.get('id') != expected:
        raise SafetyError(cloud_trash.CHANGED)
    if identifier == 0:
        return dict(id=expected, name='', parent=None)
    return dict(id=expected, name=name_component(row.get('name')), parent=number(row.get('parentfolderid')))


class Session:
    def __init__(self, scope, check):
        self.scope = scope
        self.check = check
        section = self.section()
        self.host = section.get('hostname') or 'api.pcloud.com'
        root = section.get('root_folder_id') or 'd0'
        self.root = folder_number(f'd{root}' if root.isascii() and root.isdecimal() else root)
        try:
            token = json.loads(section['token'])
            self.token = token['access_token']
            if (self.host not in HOSTS or not re.fullmatch(r'[!-~]{1,16384}', self.token) or
                    token.get('token_type', 'Bearer').lower() != 'bearer' or
                    section.get('client_credentials', '') not in ('', 'false') or
                    any(section.get(key) for key in ('auth_url', 'token_url', 'username', 'password'))):
                raise ValueError
        except (ValueError, TypeError, KeyError, AttributeError):
            raise SafetyError('pCloud-Anmeldung prüfen. / Check the pCloud sign-in.') from None
        self.digest = cloud_trash.section_digest(scope['remote'], section)
        del section['token']
        account = self.fetch('userinfo')
        self.binding = [cloud_trash.section_digest(scope['remote'], section), number(account.get('userid'))]
        prefix = scope['remote'].partition(':')[2]
        relative = '/'.join(filter(None, (prefix, scope['folder'])))
        self.parts = cloud_trash.relative_path(relative).split('/') if relative else []
        self.parent = self.folder_id()

    def section(self):
        return cloud_trash.configuration_section(Path(self.scope['config']), self.scope['remote'], 'pcloud')

    def fetch(self, route, **parameters):
        self.check()
        if cloud_trash.section_digest(self.scope['remote'], self.section()) != self.digest:
            raise SafetyError(cloud_trash.CHANGED)
        return request(self.host, self.token, route, **parameters)

    def listing(self, folder, *, recursive=False):
        response = self.fetch('listfolder', folderid=folder, **({'recursive': 1} if recursive else {}))
        row = response.get('metadata')
        item = folder_metadata(row)
        if folder_number(item['id']) != folder or not isinstance(row.get('contents'), list):
            raise SafetyError(cloud_trash.CHANGED)
        return item, row['contents']

    def folder_id(self):
        parent = self.root
        for part in self.parts:
            _, rows = self.listing(parent)
            matches = [row for row in rows if isinstance(row, dict) and isinstance(row.get('name'), str) and
                       cloud_targets.key(row['name']) == cloud_targets.key(part)]
            if len(matches) != 1:
                raise SafetyError(cloud_trash.CHANGED)
            child = folder_metadata(matches[0])
            if child['name'] != part or child['parent'] != parent:
                raise SafetyError(cloud_trash.CHANGED)
            parent = folder_number(child['id'])
        if (expected := self.scope.get('folder_id')) and parent != folder_number(expected):
            raise SafetyError(cloud_trash.CHANGED)
        return parent

    def item(self, identity):
        item, _ = self.listing(folder_number(identity))
        return item

    def require_location(self, item, name):
        if item['name'] != name or item['parent'] != self.parent:
            raise SafetyError(cloud_trash.CHANGED)

    def move(self, item, name):
        result = self.fetch('renamefolder', folderid=folder_number(item['id']),
                            tofolderid=self.parent, toname=name_component(name))
        return folder_metadata(result.get('metadata'))

    def tree(self, folder, *, previous=None):
        children = []
        identifier = folder_number(folder['id'])
        current, rows = self.listing(identifier, recursive=True)
        # After an acknowledged rename, recursive reads can still return the
        # exact previous folder metadata. Retry only that read, never the move.
        for delay in (.1, .25, .5, 1):
            if current == folder or current != previous:
                break
            self.check()
            sleep(delay)
            current, rows = self.listing(identifier, recursive=True)
        if current != folder:
            raise SafetyError(cloud_trash.CHANGED)
        pending = [(current['id'], '', rows)]
        identifiers = {current['id']}
        while pending:
            parent, prefix, rows = pending.pop()
            if len(children) + len(rows) > cloud_trash.TREE_LIMIT or prefix.count('/') >= 99:
                raise SafetyError(cloud_trash.CHANGED)
            names = set()
            for row in rows:
                self.check()
                if not isinstance(row, dict) or type(row.get('isfolder')) is not bool:
                    raise SafetyError(cloud_trash.CHANGED)
                name = name_component(row.get('name'))
                path = prefix + name
                key = cloud_targets.key(name)
                if key in names or number(row.get('parentfolderid')) != folder_number(parent):
                    raise SafetyError(cloud_trash.CHANGED)
                names.add(key)
                if row['isfolder']:
                    identity = folder_metadata(row)['id']
                    if not isinstance(row.get('contents'), list):
                        raise SafetyError(cloud_trash.CHANGED)
                    pending.append((identity, path + '/', row['contents']))
                    children.append((path, identity, None))
                else:
                    identity = 'f' + str(number(row.get('fileid')))
                    if row.get('id') != identity or not isinstance(row.get('modified'), str):
                        raise SafetyError(cloud_trash.CHANGED)
                    children.append((path, identity, (number(row.get('size')), number(row.get('hash')), row['modified'])))
                if identity in identifiers:
                    raise SafetyError(cloud_trash.CHANGED)
                identifiers.add(identity)
        return hashlib.sha256(json.dumps(sorted(children), ensure_ascii=True).encode()).hexdigest()

    def verify_content(self, current, before, tree, *, previous=None):
        if current['id'] != before['id'] or self.tree(current, previous=previous) != tree:
            raise SafetyError(cloud_trash.CHANGED)


def thumbnail_revisions(main, profile, directory, entries, cancel):
    """Read pCloud's content hashes with one scoped folder listing."""
    from .external_cloud import root_for
    from .media import media_kind

    images = [entry for entry in entries if not entry.directory and entry.cloud_stamp
              and media_kind(entry.name) == 'image']
    if not images:
        return entries

    def check():
        if cancel.is_set():
            raise Cancelled('Cancelled')

    scope = cloud_trash.remote_scope(main, profile)
    relative = directory.relative_to(root_for(main, profile)).as_posix()
    scope['folder'] = relative if relative != '.' else ''
    versions = {}
    duplicates = set()
    try:
        session = Session(scope, check)
        _, rows = session.listing(session.parent)
        for row in rows:
            check()
            if not isinstance(row, dict) or row.get('isfolder') is not False or row.get('parentfolderid') != session.parent:
                continue
            identifier = row.get('id')
            name = row.get('name')
            size = row.get('size')
            content_hash = row.get('hash')
            if (not isinstance(identifier, str) or not isinstance(name, str) or type(size) is not int
                    or type(content_hash) is not int or not 0 <= content_hash < 2**64):
                continue
            try:
                modified = parsedate_to_datetime(row['modified']).timestamp()
            except (KeyError, ValueError, TypeError, OverflowError):
                continue
            if identifier in versions:
                duplicates.add(identifier)
            versions[identifier] = (name, size, modified, str(content_hash))
    except Cancelled:
        raise
    except SafetyError:
        versions.clear()

    revisions = {}
    for entry in images:
        identifier = entry.cloud_stamp[1]
        details = versions.get(identifier)
        if identifier not in duplicates and details and details[:3] == (entry.name, entry.size, entry.modified):
            revisions[id(entry)] = details[3]
        else:
            # A missing revision is safe for this listing only.
            revisions[id(entry)] = ''
    return [replace(entry, thumbnail_revision=revisions[id(entry)]) if id(entry) in revisions else entry
            for entry in entries]


def acknowledge(session, current, proof):
    session.verify_content(current, proof['original'], proof['tree'], previous=proof['confirmed'])
    return proof['tree']


@dataclass(frozen=True)
class Row:
    source: Path
    destination: Path
    stamp: tuple
    before: dict
    tree: str


def preview(main, profile, entries, rule, cancel, report):
    scope, selected, rules, listed_remote, listed = cloud_rename.preview_selection(main, profile, entries, rule, cancel)
    if any(not selected[row.source][1] for row in rules):
        raise SafetyError(FILES_UNSUPPORTED)
    session = Session(scope, lambda: commander_tools.check(cancel))
    if cloud_trash.section_digest(listed_remote, session.section()) != listed:
        raise SafetyError(cloud_trash.CHANGED)
    result = []
    for row in rules:
        name_component(row.destination.name)
        stamp = selected[row.source]
        before = session.item(stamp[0])
        session.require_location(before, row.source.name)
        result.append(Row(row.source, row.destination, stamp, before, session.tree(before)))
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
            cloud_rename.publish_staged(engine, operation, session, row, 'pcloud_rename', acknowledge=acknowledge)
    finally:
        engine.finish(operation)


def restore(engine, operation, record):
    proof = record['pcloud_rename']
    cloud_targets.listing(proof['scope'], engine.cancel)
    session = Session(proof['scope'], engine.check_cancel)
    cloud_rename.restore_staged(engine, operation, record, session, proof, UNCONFIRMED, acknowledge=acknowledge)
