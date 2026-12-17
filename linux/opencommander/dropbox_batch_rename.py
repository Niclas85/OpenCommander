"""Preview, apply and recover Dropbox renames by provider file and folder IDs."""
from dataclasses import dataclass
from datetime import datetime
import hashlib
import http.client
import json
from pathlib import Path
import re
import time
import uuid

from . import cloud_checksums, cloud_rename, cloud_targets, cloud_trash, commander_tools, dropbox_exports
from .cloud_rename import Rejected
from .operations import SafetyError


UNCONFIRMED = ('Dropbox-Umbenennung nicht bestätigt. Historie und Rückgängig prüfen. / '
               'Dropbox rename unconfirmed. Check History and Undo.')
ROUTES = {'users/get_current_account', 'files/get_metadata', 'files/list_folder', 'files/list_folder/continue', 'files/move_v2'}
RESERVED = {'.dropbox', '.dropbox.attr', '.ds_store', 'desktop.ini', 'thumbs.db'}


def request(token, route, data, root=None):
    if route not in ROUTES:
        raise SafetyError(cloud_trash.CHANGED)
    headers = {'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json', 'Accept': 'application/json'}
    if root:
        headers['Dropbox-API-Path-Root'] = json.dumps(root, separators=(',', ':'))
    connection = http.client.HTTPSConnection('api.dropboxapi.com', timeout=12)
    try:
        connection.request('POST', '/2/' + route, body=json.dumps(data).encode(), headers=headers)
        response = connection.getresponse()
        if response.status in (404, 409, 422):
            raise Rejected(cloud_trash.CHANGED)
        if response.status in (401, 403):
            raise Rejected('Dropbox verweigert den Zugriff. Anmeldung und Freigabe prüfen. / Check Dropbox sign-in and access.')
        if response.status == 400 and route == 'files/move_v2':
            raise Rejected('Dropbox lehnt den neuen Namen ab. / Dropbox rejected the new name.')
        if response.status == 429:
            raise Rejected('Dropbox begrenzt die Anfragen. Bitte später erneut versuchen. / Dropbox rate limit; retry later.')
        if response.status != 200:
            raise SafetyError(UNCONFIRMED)
        limit = 8 * 1024 ** 2
        payload = response.read(limit + 1)
        if len(payload) > limit:
            raise ValueError
        value = json.loads(payload)
        if not isinstance(value, dict):
            raise ValueError
        return value
    except (OSError, ValueError, http.client.HTTPException):
        raise SafetyError(UNCONFIRMED) from None
    finally:
        connection.close()


def valid_id(value):
    return isinstance(value, str) and re.fullmatch(r'id:[A-Za-z0-9_-]{1,256}', value) is not None


def component(name):
    if not isinstance(name, str) or '/' in name or name != name.rstrip():
        raise SafetyError(cloud_trash.CHANGED)
    return cloud_trash.relative_path(name)


def metadata(row):
    if not isinstance(row, dict) or not valid_id(row.get('id')) or row.get('.tag') not in ('file', 'folder'):
        raise SafetyError(cloud_trash.CHANGED)
    name = component(row.get('name'))
    path = row.get('path_lower')
    if not isinstance(path, str) or not path.startswith('/') or cloud_targets.key(path.rsplit('/', 1)[1]) != cloud_targets.key(name):
        raise SafetyError(cloud_trash.CHANGED)
    cloud_trash.relative_path(path[1:])
    data = dict(id=row['id'], name=name, path=cloud_targets.key(path), folder=row['.tag'] == 'folder')
    if not data['folder']:
        size, modified, rev = row.get('size'), row.get('client_modified'), row.get('rev')
        content = cloud_checksums.checksum_value({'DropboxHash': row.get('content_hash')}, 'dropbox')
        if type(size) is not int or size < 0 or not isinstance(modified, str) or not isinstance(rev, str) or not rev:
            raise SafetyError(cloud_trash.CHANGED)
        data.update(size=size, modified=modified, rev=rev, content=content or '')
    return data


class Session:
    def __init__(self, scope, check):
        self.scope = scope
        self.check = check
        section = self.section()
        try:
            token = json.loads(section['token'])
            self.token = token['access_token']
            if (not re.fullmatch(r'[!-~]{1,16384}', self.token) or token.get('token_type', 'Bearer').lower() != 'bearer' or
                    any(section.get(key) for key in ('auth_url', 'token_url', 'impersonate', 'impersonate_admin')) or
                    any(section.get(key, '') not in ('', 'false') for key in ('shared_files', 'shared_folders'))):
                raise ValueError
        except (ValueError, TypeError, KeyError, AttributeError):
            raise SafetyError('Dropbox-Anmeldung oder Verbindungsart prüfen. / Check the Dropbox sign-in and connection type.') from None
        self.digest = cloud_trash.section_digest(scope['remote'], section)
        self.root = None
        account = self.fetch('users/get_current_account', None)
        account_id, root_info = account.get('account_id'), account.get('root_info')
        if not isinstance(account_id, str) or not re.fullmatch(r'dbid:[A-Za-z0-9_-]{1,256}', account_id) or not isinstance(root_info, dict):
            raise SafetyError(cloud_trash.CHANGED)
        override = section.get('root_namespace')
        namespace = override or root_info.get('home_namespace_id')
        if not isinstance(namespace, str) or not re.fullmatch(r'[0-9]{1,40}', namespace):
            raise SafetyError(cloud_trash.CHANGED)
        self.root = {'.tag': 'namespace_id', 'namespace_id': namespace} if override else None
        del section['token']
        self.binding = [cloud_trash.section_digest(scope['remote'], section), account_id, namespace]
        prefix = scope['remote'].partition(':')[2]
        parts = '/'.join(filter(None, (prefix, scope['folder'])))
        self.path = '/' + cloud_trash.relative_path(parts) if parts else ''
        self.parent = self.folder_id()

    def section(self):
        return cloud_trash.configuration_section(Path(self.scope['config']), self.scope['remote'], 'dropbox')

    def fetch(self, route, data):
        self.check()
        if cloud_trash.section_digest(self.scope['remote'], self.section()) != self.digest:
            raise SafetyError(cloud_trash.CHANGED)
        return request(self.token, route, data, self.root)

    def folder_id(self):
        if not self.path:
            return None
        folder = self.item(self.path)
        if (not folder['folder'] or folder['path'] != cloud_targets.key(self.path) or
                (self.scope.get('folder_id') and self.scope['folder_id'] != folder['id'])):
            raise SafetyError(cloud_trash.CHANGED)
        return folder['id']

    def item(self, path):
        return metadata(self.fetch('files/get_metadata', {'path': path}))

    def require_location(self, item, name):
        if item['name'] != name or item['path'] != cloud_targets.key(self.path + '/' + name):
            raise SafetyError(cloud_trash.CHANGED)

    def move(self, item, name):
        return metadata(self.fetch('files/move_v2', {'from_path': item['id'],
                                                     'to_path': (self.parent or '') + '/' + component(name),
                                                     'autorename': False, 'allow_ownership_transfer': False}).get('metadata'))

    def verify_content(self, current, before, tree):
        if current['id'] != before['id'] or current['folder'] != before['folder']:
            raise SafetyError(cloud_trash.CHANGED)
        if current['folder']:
            if self.tree(current) != tree:
                raise SafetyError(cloud_trash.CHANGED)
        elif isinstance(tree, dict):
            if current != before and dropbox_exports.content_digest(self, current, tree['format']) != tree['digest']:
                raise SafetyError(cloud_trash.CHANGED)
        elif any(current[key] != before[key] for key in ('size', 'modified', 'content')):
            raise SafetyError(cloud_trash.CHANGED)

    def tree(self, folder):
        prefix = folder['path'] + '/'
        route, data = 'files/list_folder', dict(path=folder['id'], recursive=True, limit=500)
        entries, identifiers, cursors = {}, {folder['id']}, set()
        root_seen = False
        deadline = time.monotonic() + 90
        while time.monotonic() < deadline:
            page = self.fetch(route, data)
            rows, more = page.get('entries'), page.get('has_more')
            if not isinstance(rows, list) or type(more) is not bool:
                raise SafetyError(cloud_trash.CHANGED)
            for row in rows:
                self.check()
                item = metadata(row)
                # Dropbox may include the selected folder in its recursive listing.
                if not root_seen and item == folder:
                    root_seen = True
                    continue
                path = item.pop('path')
                if (len(entries) >= cloud_trash.TREE_LIMIT or not path.startswith(prefix)
                        or path in entries or item['id'] in identifiers):
                    raise SafetyError(cloud_trash.CHANGED)
                identifiers.add(item['id'])
                if item.get('content'):
                    del item['rev']  # The content hash survives a rename; the path's revision may change.
                entries[path] = item
            if not more:
                if any(path.rpartition('/')[0] != folder['path'] and
                       not entries.get(path.rpartition('/')[0], {}).get('folder') for path in entries):
                    raise SafetyError(cloud_trash.CHANGED)
                relative = {path[len(prefix):]: item for path, item in entries.items()}
                if self.item(folder['id']) != folder:
                    raise SafetyError(cloud_trash.CHANGED)
                return hashlib.sha256(json.dumps(relative, sort_keys=True).encode()).hexdigest()
            cursor = page.get('cursor')
            if not isinstance(cursor, str) or not cursor or len(cursor) > 16384 or cursor in cursors:
                raise SafetyError(cloud_trash.CHANGED)
            cursors.add(cursor)
            route, data = 'files/list_folder/continue', {'cursor': cursor}
        raise SafetyError('Dropbox-Ordnerprüfung hat zu lange gedauert. / Dropbox folder verification timed out.')


@dataclass(frozen=True)
class Row:
    source: Path
    destination: Path
    stamp: tuple
    before: dict
    tree: str | dict | None
    native_name: str | None = None


def verify_entry(session, snapshot, name, stamp):
    identifier, folder, size, modified, hashes, _ = stamp
    session.require_location(snapshot, name)
    if (snapshot['id'] != identifier or snapshot['folder'] != folder or
            (not folder and (snapshot['size'] != size or not snapshot['content'] or
                             snapshot['content'] != cloud_checksums.checksum_value(hashes, 'dropbox')))):
        raise SafetyError(cloud_trash.CHANGED)
    if not folder and modified:
        try:
            if datetime.fromisoformat(modified) != datetime.fromisoformat(snapshot['modified']):
                raise ValueError
        except (TypeError, ValueError):
            raise SafetyError(cloud_trash.CHANGED) from None


def preview(main, profile, entries, rule, cancel, report):
    scope, selected, rules, listed_remote, listed = cloud_rename.preview_selection(main, profile, entries, rule, cancel)
    session = Session(scope, lambda: commander_tools.check(cancel))
    if cloud_trash.section_digest(listed_remote, session.section()) != listed:
        raise SafetyError(cloud_trash.CHANGED)
    result = []
    for row in rules:
        if component(row.destination.name).casefold() in RESERVED:
            raise SafetyError('Dieser Name ist für Dropbox reserviert. / This name is reserved by Dropbox.')
        stamp = selected[row.source]
        if stamp[1] is False and stamp[2] == -1:
            metadata_row = session.fetch('files/get_metadata', {'path': stamp[0]})
            before, export_format = dropbox_exports.observe(session, metadata_row, row.source.name, (listed, *stamp))
            extension = row.source.suffix
            if row.destination.suffix != extension or not row.destination.name.removesuffix(extension):
                raise SafetyError('Die Dropbox-Exportendung muss erhalten bleiben. / Keep the Dropbox export extension.')
            provider_suffix = '.paper' if before['name'].endswith('.paper') else ''
            native_name = component(row.destination.name.removesuffix(extension) + provider_suffix)
            if native_name.casefold() in RESERVED:
                raise SafetyError('Dieser Name ist für Dropbox reserviert. / This name is reserved by Dropbox.')
            tree = dropbox_exports.rename_proof(session, before, export_format, native_name)
            result.append(Row(row.source, row.destination, stamp, before, tree, native_name))
        else:
            before = session.item(stamp[0])
            verify_entry(session, before, row.source.name, stamp)
            result.append(Row(row.source, row.destination, stamp, before, session.tree(before) if before['folder'] else None))
        report(len(result), row.source.name)
    return cloud_rename.Plan(profile['id'], scope, [*session.binding, session.parent], tuple(result))


def confirm_export_name(engine, scope, row):
    for delay in (0, .2, .6):
        if delay:
            engine.cancel.wait(delay)
            engine.check_cancel()
        matches = cloud_targets.listing(scope, engine.cancel).get(cloud_targets.key(row.destination.name))
        if matches:
            stamp = cloud_trash.selection_stamp('', matches[0]) if len(matches) == 1 else None
            if (stamp is not None and stamp[1:4] == (row.before['id'], False, -1) and
                    matches[0]['Name'] == row.destination.name):
                return
            break
    raise SafetyError(UNCONFIRMED)


def verify_paper_step(session, item, proof, name):
    session.require_location(item, name)
    confirmed = proof['confirmed']
    if item != dict(confirmed, name=name, path=item['path'], modified=item['modified'], rev=item['rev']):
        raise SafetyError(cloud_trash.CHANGED)
    tree = proof['tree']
    reserved = (proof['original']['name'], proof['stage'], proof['destination'])
    if 'undo_stage' in proof:
        reserved += (proof['undo_stage'],)
    in_transition = confirmed != proof['original'] or bool(proof.get('pending'))
    digest = dropbox_exports.verify_rename_export(session, item, tree, reserved, in_transition=in_transition)
    if not in_transition and (item != confirmed or digest != tree['digest']):
        raise SafetyError(cloud_trash.CHANGED)
    return digest


def acknowledge_export(session, item, proof):
    if item['id'] != proof['original']['id'] or item['folder']:
        raise SafetyError(cloud_trash.CHANGED)
    # Paper's exported title can change on rename. Pin the new revision and
    # its export from the MoveV2 response before allowing a subsequent Undo.
    tree = proof['tree']
    if 'normalized_heading_digest' in tree:
        digest = verify_paper_step(session, item, proof, proof['pending'])
    else:
        digest = dropbox_exports.content_digest(session, item, tree['format'])
    return dict(tree, digest=digest)


def refresh_paper_confirmation(engine, session, proof):
    tree = proof['tree']
    expected = tree.get('renamed_heading_digest')
    confirmed = proof['confirmed']
    destination = proof['destination']
    if not expected or proof.get('pending') or confirmed['name'] != destination:
        return
    if session.binding != proof['account'] or session.parent != proof['parent']:
        raise SafetyError(cloud_trash.CHANGED)
    current = session.item(proof['original']['id'])
    if current == confirmed and tree['digest'] == expected:
        return
    session.require_location(current, destination)
    if current != dict(confirmed, modified=current.get('modified'), rev=current.get('rev')):
        raise SafetyError(cloud_trash.CHANGED)
    # Dropbox can publish the new heading later without updating the revision.
    # Only accept the recorded export or the exact projected heading change.
    digest = dropbox_exports.content_digest(session, current, tree['format'])
    if current == confirmed and digest == tree['digest']:
        return
    if digest != expected:
        raise SafetyError(cloud_trash.CHANGED)
    proof['confirmed'] = current
    proof['tree'] = dict(tree, digest=expected)
    try:
        engine.save()
    except (OSError, SafetyError):
        proof['confirmed'] = confirmed
        proof['tree'] = tree
        raise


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
            extension = '.paper' if row.native_name and row.before['name'].endswith('.paper') else ''
            verify = verify_paper_step if isinstance(row.tree, dict) and 'normalized_heading_digest' in row.tree else None
            cloud_rename.publish_staged(engine, operation, session, row, 'dropbox_rename',
                                        native_name=row.native_name, stage_suffix=extension,
                                        acknowledge=acknowledge_export if row.native_name is not None else None,
                                        verify=verify)
            if row.native_name is not None:
                confirm_export_name(engine, plan.scope, row)
    finally:
        engine.finish(operation)


def restore(engine, operation, record):
    proof = record['dropbox_rename']
    # Refresh the existing login through the provider backend before reading its token.
    cloud_targets.listing(proof['scope'], engine.cancel)
    session = Session(proof['scope'], engine.check_cancel)
    acknowledge = acknowledge_export if isinstance(proof['tree'], dict) else None
    verify = verify_paper_step if acknowledge and 'normalized_heading_digest' in proof['tree'] else None
    if acknowledge is not None and verify is None:
        refresh_paper_confirmation(engine, session, proof)
    if proof['stage'] and acknowledge is not None and 'undo_stage' not in proof:
        # Reusing the forward path can leave Dropbox exporting that temporary title
        # after the original name is restored. Keep both names for journal recovery.
        proof['undo_stage'] = '.OpenCommander-Rename-' + uuid.uuid4().hex + '.paper'
    cloud_rename.restore_staged(engine, operation, record, session, proof, UNCONFIRMED,
                               acknowledge=acknowledge, verify=verify)
