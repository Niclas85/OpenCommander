"""Change Google Drive metadata and keep a recoverable revision."""
import configparser
from copy import copy
from datetime import datetime
import hashlib
import http.client
import json
import re
from pathlib import Path
import tempfile
import unicodedata
from urllib.parse import urlencode

from . import cloud_trash, google_documents
from .operations import SafetyError
from .platform_support import validate_component


FIELDS = 'id,title,mimeType,version,etag,modifiedDate,parents(id),labels(trashed),driveId,teamDriveId'
MIME_PREFIX = 'application/vnd.google-apps.'
UNCONFIRMED = ('Google-Änderung noch nicht bestätigt. Status mit Rückgängig prüfen. / '
               'Google operation not confirmed. Use Undo to check its state.')


def object_id(value):
    return isinstance(value, str) and re.fullmatch(r'[A-Za-z0-9_-]{1,256}', value) is not None


def name_key(name):
    return unicodedata.normalize('NFC', name).casefold()


def request(token, resource, query, body=None, etag=None):
    """Send credentials only to the fixed Drive endpoint. Redirects are errors."""
    connection = http.client.HTTPSConnection('www.googleapis.com', timeout=12)
    headers = {'Authorization': 'Bearer ' + token, 'Accept': 'application/json'}
    if body is not None:
        headers.update({'Content-Type': 'application/json', 'If-Match': etag})
    try:
        connection.request('GET' if body is None else 'PATCH', '/drive/v2/' + resource + '?' + urlencode(query),
                           body=None if body is None else json.dumps(body).encode(), headers=headers)
        response = connection.getresponse()
        if response.status in (404, 409, 412):
            raise SafetyError(cloud_trash.CHANGED)
        if response.status in (401, 403):
            raise SafetyError('Google Drive verweigert den Zugriff. Anmeldung und Freigabe prüfen. / '
                              'Google Drive denied access. Check sign-in and permissions.')
        if response.status != 200:
            raise SafetyError(UNCONFIRMED)
        data = response.read(65_537)
        value = json.loads(data)
        if len(data) > 65_536 or not isinstance(value, dict):
            raise SafetyError(UNCONFIRMED)
        return value
    except (OSError, ValueError, http.client.HTTPException):
        raise SafetyError(UNCONFIRMED) from None
    finally:
        connection.close()


class DriveSession:
    def __init__(self, selection, engine):
        self.engine = engine
        path = Path(selection['config'])
        name, _, prefix = selection['remote'].partition(':')
        if prefix or not object_id(name):
            raise SafetyError('Öffne das Dokument über den vollständigen Drive-Ort. / Open the document from the full Drive location.')
        parser = configparser.ConfigParser(interpolation=None)
        try:
            with path.open('rb') as stream:
                data = stream.read(1024**2 + 1)
            if len(data) > 1024**2:
                raise ValueError
            parser.read_string(data.decode('utf-8'))
            section = dict(parser[name])
            payload = json.dumps([selection['remote'], sorted(section.items())], ensure_ascii=True).encode()
            digest = hashlib.sha256(payload).hexdigest()
            token = json.loads(section.pop('token'))
            access = token['access_token']
            if (section.get('type') != 'drive' or not re.fullmatch(r'[!-~]{1,16384}', access) or
                    token.get('token_type', 'Bearer').lower() != 'bearer' or
                    any(section.get(key) for key in ('auth_url', 'token_url', 'service_account_file',
                                                    'service_account_credentials', 'impersonate')) or
                    section.get('shared_with_me', 'false') not in ('', 'false') or
                    section.get('use_created_date', 'false') not in ('', 'false') or
                    section.get('use_shared_date', 'false') not in ('', 'false')):
                raise ValueError
        except (OSError, ValueError, TypeError, KeyError, AttributeError, configparser.Error):
            raise SafetyError('Google-Drive-Verbindung prüfen und gegebenenfalls erneut anmelden. / Check Google Drive sign-in.') from None
        self.token = access
        self.digest = digest
        self.set_selection(selection)
        if cloud_trash.configuration_digest(path, selection['remote'], 'drive') != self.digest:
            raise SafetyError(cloud_trash.CHANGED)
        # Retain a scope and an account ID, never a token, in the user's history.
        self.scope = hashlib.sha256(json.dumps(section, sort_keys=True).encode()).hexdigest()
        about = self.fetch('about', {'fields': 'rootFolderId,user(permissionId)'})
        user = about.get('user')
        self.account = user.get('permissionId') if isinstance(user, dict) else None
        self.drive = section.get('team_drive') or ''
        root = section.get('root_folder_id')
        self.root = (root if root and root != 'root' else None) or self.drive or about.get('rootFolderId')
        if not object_id(self.account) or not object_id(self.root) or (self.drive and not object_id(self.drive)):
            raise SafetyError(cloud_trash.CHANGED)

    @property
    def identity(self):
        return [self.scope, self.account, self.root, self.drive]

    def set_selection(self, selection):
        self.selection = dict(selection, stamp=[self.digest, *selection['stamp'][1:]])
        self.directory = selection['stamp'][2] is True
        self.native = not self.directory and selection['stamp'][3] == -1

    def for_selection(self, selection):
        if any(selection[key] != self.selection[key] for key in ('config', 'remote')):
            raise SafetyError(cloud_trash.CHANGED)
        session = copy(self)
        session.set_selection(selection)
        return session

    def fetch(self, resource, query, body=None, etag=None):
        self.engine.check_cancel()
        actual = cloud_trash.configuration_digest(Path(self.selection['config']), self.selection['remote'], 'drive')
        if actual != self.digest:
            raise SafetyError(cloud_trash.CHANGED)
        return request(self.token, resource, query, body, etag)

    def siblings(self, relative):
        return google_documents.list_rows(self.selection, relative, self.engine.cancel, self.engine.check_cancel)

    def parent(self, relative):
        identifier, prefix = self.root, ''
        for part in cloud_trash.relative_path(relative).split('/') if relative else ():
            match = matching(self.siblings(prefix), part)
            if (not match or match['Name'] != part or match.get('IsDir') is not True or
                    not object_id(match.get('ID'))):
                raise SafetyError(cloud_trash.CHANGED)
            identifier = match['ID']
            prefix = part if not prefix else prefix + '/' + part
        return identifier

    def revision(self, identifier, *, body=None, etag=None, parent_change=None, trashed=False):
        if not object_id(identifier):
            raise SafetyError(cloud_trash.CHANGED)
        query = {'fields': FIELDS, 'supportsAllDrives': 'true'}
        if body is not None:
            query['modifiedDateBehavior'] = 'noChange'
        if parent_change:
            query['removeParents'], query['addParents'] = parent_change
        row = self.fetch('files/' + identifier, query, body, etag)
        parents = row.get('parents')
        title, mime, current = row.get('title'), row.get('mimeType'), row.get('etag')
        modified, version = row.get('modifiedDate'), row.get('version')
        labels = row.get('labels')
        expected_mime = isinstance(mime, str) and bool(mime) and (
            mime == MIME_PREFIX + 'folder' if self.directory else
            mime.startswith(MIME_PREFIX) == self.native and mime not in (MIME_PREFIX + 'folder', MIME_PREFIX + 'shortcut'))
        if (row.get('id') != identifier or not isinstance(title, str) or not expected_mime or
                not isinstance(current, str) or not re.fullmatch(r'"[!#-~]{1,1024}"', current) or
                not isinstance(version, str) or not re.fullmatch(r'[0-9]{1,25}', version) or
                not isinstance(modified, str) or not isinstance(labels, dict) or
                type(labels.get('trashed')) is not bool or (trashed is not None and labels['trashed'] is not trashed) or
                (row.get('driveId') or row.get('teamDriveId') or '') != self.drive or
                not isinstance(parents, list) or len(parents) != 1 or not isinstance(parents[0], dict) or
                not object_id(parents[0].get('id'))):
            raise SafetyError(cloud_trash.CHANGED)
        cloud_trash.relative_path(title)
        if '/' in title:
            raise SafetyError(cloud_trash.CHANGED)
        revision = dict(id=identifier, title=title, mime=mime, etag=current, version=version,
                        modified=modified, parent=parents[0]['id'])
        if trashed is None:
            revision['trashed'] = labels['trashed']
        return revision


def matching(rows, name):
    key = name_key(name)
    found = [row for row in rows if isinstance(row.get('Name'), str) and name_key(row['Name']) == key]
    if len(found) > 1:
        raise SafetyError(cloud_trash.CHANGED)
    return found[0] if found else None


def require_visible(session, relative, revision):
    parent, _, name = cloud_trash.relative_path(relative).rpartition('/')
    row = matching(session.siblings(parent), name)
    require_listed_revision(session, row, name, session.parent(parent), revision)
    return row


def require_listed_revision(session, row, name, parent, revision):
    if (not row or row.get('Name') != name or row.get('ID') != revision['id'] or
            row.get('IsDir') is not session.directory or
            (not session.directory and row.get('Size') != session.selection['stamp'][3]) or
            parent != revision['parent']):
        raise SafetyError(cloud_trash.CHANGED)
    try:
        listed = datetime.fromisoformat(row['ModTime'])
        modified = datetime.fromisoformat(revision['modified'])
        if listed != modified:
            raise ValueError
    except (KeyError, TypeError, ValueError):
        raise SafetyError(cloud_trash.CHANGED) from None


def relocated(before, after, title, parent):
    previous_version, current_version = int(before['version']), int(after['version'])
    # Drive can keep the ETag for metadata-only changes made without changing
    # modifiedDate. A single version advance still identifies that mutation.
    metadata_changed = (title, parent) != (before['title'], before['parent'])
    revision_confirmed = (
        after['etag'] != before['etag'] or (metadata_changed and current_version == previous_version + 1)
    )
    return (after['id'] == before['id'] and after['title'] == title and after['parent'] == parent and
            after['mime'] == before['mime'] and after['modified'] == before['modified'] and
            current_version > previous_version and revision_confirmed)


def change(session, before, title, parent):
    if session.revision(before['id']) != before:
        raise SafetyError(cloud_trash.CHANGED)
    after = session.revision(before['id'], body={'title': title} if title != before['title'] else {}, etag=before['etag'],
                             parent_change=(before['parent'], parent) if parent != before['parent'] else None)
    if not relocated(before, after, title, parent):
        raise SafetyError(UNCONFIRMED)
    return after


def observe(engine, selection):
    stamp = selection['stamp']
    directory = stamp[2] is True
    google_documents.require_type(stamp, native=not directory and stamp[3] == -1, directory=directory)
    google_documents.verify(selection, engine.cancel, engine.check_cancel)
    session = DriveSession(selection, engine)
    if session.digest != stamp[0]:
        raise SafetyError(cloud_trash.CHANGED)
    before = session.revision(stamp[1])
    require_visible(session, selection['relative'], before)
    return session, before


def same_trash_object(before, after):
    return all(after[key] == before[key] for key in ('id', 'title', 'parent', 'mime', 'modified'))


def change_trash(session, before, *, trashed):
    if session.revision(before['id'], trashed=not trashed) != before:
        raise SafetyError(cloud_trash.CHANGED)
    after = session.revision(before['id'], body={'labels': {'trashed': trashed}},
                             etag=before['etag'], trashed=trashed)
    if (not same_trash_object(before, after) or int(after['version']) <= int(before['version'])):
        raise SafetyError(UNCONFIRMED)
    return after


def trash_native(engine, selection, *, keyring=False, prepare=None):
    google_documents.require_type(selection['stamp'], native=True)
    session, before = observe(engine, selection)
    if prepare is not None:
        prepare()
    after = change_trash(session, before, trashed=True)
    return dict(selection=selection, identity=session.identity, after=after, keyring=keyring)


def restore_native_trash(engine, operation, record):
    proof = record['drive_trash']
    selection = proof['selection']
    google_documents.require_type(selection['stamp'], native=True)
    if proof.get('keyring'):
        from . import cloud_vault
        identifier, _, prefix = selection['remote'].partition(':')
        if prefix or Path(selection['config']) != cloud_vault.session_path(engine.state_dir, identifier):
            raise SafetyError(cloud_trash.CHANGED)
        cloud_vault.restore(engine.state_dir, {'id': identifier, 'kind': 'drive', 'cloud_keyring': True})
    session = DriveSession(selection, engine)
    if session.identity != proof['identity']:
        raise SafetyError(cloud_trash.CHANGED)
    saved = proof['after']
    current = session.revision(saved['id'], trashed=None)
    in_trash = current.pop('trashed')
    relative = selection['relative']
    parent_path, _, name = cloud_trash.relative_path(relative).rpartition('/')
    if session.parent(parent_path) != saved['parent']:
        raise SafetyError(cloud_trash.CHANGED)
    if in_trash:
        if current != saved or proof.get('restored'):
            raise SafetyError(cloud_trash.CHANGED)
        rows = session.siblings(parent_path)
        if matching(rows, name) or matching(rows, saved['title']):
            raise SafetyError(cloud_trash.CHANGED)
        proof['undoing'] = True
        engine.save()
        current = change_trash(session, saved, trashed=False)
        proof['restored'] = current
        engine.save()
    elif (current != proof.get('restored') and
          not (proof.get('undoing') and not proof.get('restored') and same_trash_object(saved, current)
               and int(current['version']) == int(saved['version']) + 1)):
        raise SafetyError(cloud_trash.CHANGED)
    require_visible(session, relative, current)
    index = operation['records'].index(record)
    operation['records'].pop(index)
    try:
        engine.save()
    except Exception:
        operation['records'].insert(index, record)
        raise


def export_identity(engine, selection):
    session, before = observe(engine, selection)
    return dict(selection=selection, identity=session.identity, before=before)


def destination_title(session, before, source_name, name):
    validate_component(name)
    if not session.native:
        if source_name != before['title']:
            raise SafetyError(cloud_trash.CHANGED)
        return name, ''
    suffix = source_name.removeprefix(before['title'])
    if (not source_name.startswith(before['title']) or not re.fullmatch(r'\.[A-Za-z0-9]{1,15}', suffix) or
            not name.endswith(suffix) or len(name) <= len(suffix)):
        raise SafetyError('Die Endung des Google-Exports muss erhalten bleiben. / Keep the Google export extension.')
    return name[:-len(suffix)], suffix


def relocate(engine, selection, source, target, target_relative, label, *, keep_both=False, expected_parent=None):
    session, before = observe(engine, selection)
    parent_path, _, name = cloud_trash.relative_path(target_relative).rpartition('/')
    if session.directory:
        origin = selection['relative']
        if parent_path == origin or parent_path.startswith(origin + '/'):
            raise SafetyError('Ziel liegt im Google-Quellordner. / Destination is inside the Google source folder.')
    title, suffix = destination_title(session, before, source.name, name)
    cloud_trash.relative_path(title)
    parent = session.parent(parent_path)
    if expected_parent is not None and parent != expected_parent:
        raise SafetyError(cloud_trash.CHANGED)
    if parent == before['id']:
        raise SafetyError('Ziel liegt im Google-Quellordner. / Destination is inside the Google source folder.')
    siblings = session.siblings(parent_path)
    occupied = matching(siblings, name)
    if occupied and occupied.get('ID') != before['id']:
        if not keep_both:
            raise FileExistsError(str(target))
        names = {name_key(row['Name']) for row in siblings if isinstance(row.get('Name'), str)}
        original = title
        for number in range(2, len(names) + 3):
            title = f'{original} ({number})'
            if name_key(title + suffix) not in names:
                break
        name = title + suffix
        target = target.with_name(name)
        target_relative = '/'.join(filter(None, (parent_path, name)))
        cloud_trash.relative_path(target_relative)
    operation = engine.begin(label)
    try:
        publish_relocation(engine, operation, session, before, source, target, target_relative, title, parent)
        return operation
    finally:
        engine.finish(operation)


def folder_contents(session, relative, row):
    stamp = cloud_trash.selection_stamp(session.digest, row)
    if stamp is None:
        raise SafetyError(cloud_trash.CHANGED)
    selection = dict(session.selection, relative=relative, stamp=list(stamp))
    tree = google_documents.read_tree(selection, session.engine.cancel, session.engine.check_cancel)
    return google_documents.descendant_digest(tree)


def verify_relocation_location(session, relative, revision, proof):
    row = require_visible(session, relative, revision)
    contents = proof.get('descendants')
    if contents is not None and folder_contents(session, relative, row) != contents:
        raise SafetyError(cloud_trash.CHANGED)


def publish_relocation(engine, operation, session, before, source, target, target_relative, title, parent):
    engine.check_cancel()
    parent_path, _, name = target_relative.rpartition('/')
    occupied = matching(session.siblings(parent_path), name)
    if session.parent(parent_path) != parent or (occupied and occupied.get('ID') != before['id']):
        raise SafetyError(cloud_trash.CHANGED)
    engine.check_cancel()
    proof = dict(selection=session.selection, identity=session.identity, before=before, target_relative=target_relative,
                 title=title, parent=parent)
    if session.directory:
        source_relative = session.selection['relative']
        row = require_visible(session, source_relative, before)
        proof['descendants'] = folder_contents(session, source_relative, row)
    record = dict(source=str(source), destination=str(target), kind='move', backup=None, snapshot=None,
                  reverted=False, drive_relocation=proof)
    with engine.history_lock:
        operation['records'].append(record)
        try:
            engine.save()
        except Exception:
            operation['records'].pop()
            raise
    after = change(session, before, title, parent)
    verify_relocation_location(session, target_relative, after, proof)
    with engine.history_lock:
        proof['after'] = after
        engine.save()


def pending_folder_rename(operation):
    records = operation.get('records', ())
    if operation.get('label') != 'rename' or len(records) != 1:
        return False
    proof = records[0].get('drive_relocation') or {}
    return 'descendants' in proof and not proof.get('after') and not proof.get('undoing')


def confirm_folder_rename(engine, identifier):
    """Reconcile a lost Drive reply in the original journal without a second PATCH."""
    with engine.history_lock:
        operation = next((item for item in engine.history if item['id'] == identifier), None)
        if not operation or not pending_folder_rename(operation):
            return
        proof = operation['records'][0]['drive_relocation']
    session = DriveSession(proof['selection'], engine)
    if session.identity != proof['identity']:
        raise SafetyError(cloud_trash.CHANGED)
    before = proof['before']
    current = session.revision(before['id'])
    if (not relocated(before, current, proof['title'], proof['parent'])
            or int(current['version']) != int(before['version']) + 1):
        raise SafetyError(UNCONFIRMED)
    verify_relocation_location(session, proof['target_relative'], current, proof)
    engine.check_cancel()
    with engine.history_lock:
        if not any(item is operation for item in engine.history) or not pending_folder_rename(operation):
            return
        previous = operation.copy()
        proof['after'] = current
        operation.pop('error', None)
        operation.pop('error_key', None)
        try:
            engine.save()
        except Exception:
            proof.pop('after')
            operation.update(previous)
            raise
    return operation


def verify_destination_scope(binding):
    if binding is not None:
        digest = cloud_trash.configuration_digest(Path(binding['config']), binding['remote'], binding['kind'])
        if digest != binding['digest']:
            raise SafetyError(cloud_trash.CHANGED)


def same_export_metadata(left, right):
    return all(left[key] == right[key] for key in left.keys() - {'version'})


def identical_exports(left, right, suffix, check):
    from zipfile import ZipFile, is_zipfile
    from .operations import checked_members
    if suffix.lower() not in ('.docx', '.xlsx', '.pptx', '.odt', '.ods', '.odp', '.odg') or not is_zipfile(left):
        return google_documents.snapshot(left, check=check) == google_documents.snapshot(right, check=check)
    if not is_zipfile(right):
        return False
    with ZipFile(left) as original, ZipFile(right) as observed:
        entries = [sorted(checked_members(item), key=lambda member: member.filename) for item in (original, observed)]
        if len(entries[0]) != len(entries[1]):
            return False
        for first, second in zip(*entries):
            check()
            if (first.filename, first.file_size) != (second.filename, second.file_size):
                return False
            with original.open(first) as previous, observed.open(second) as current:
                while (block := previous.read(1024**2)):
                    check()
                    if block != current.read(len(block)):
                        return False
                if current.read(1):
                    return False
    return True


def verify_frozen_export(session, revision, relative, frozen, folder_digest=None):
    """Compare the revision's contents with the bytes that were published."""
    require_visible(session, relative, revision)
    parent, _, name = relative.rpartition('/')
    row = matching(session.siblings(parent), name)
    stamp = cloud_trash.selection_stamp(session.digest, row) if row else None
    if stamp is None or stamp[1] != revision['id']:
        raise SafetyError(cloud_trash.CHANGED)
    selection = dict(session.selection, relative=relative, stamp=list(stamp))
    engine = session.engine
    with tempfile.TemporaryDirectory(prefix='verify-relocation-', dir=session.engine.state_dir) as workspace:
        observed = Path(workspace) / 'payload'
        if session.directory:
            tree = google_documents.read_tree(selection, engine.cancel, engine.check_cancel)
            if not folder_digest or google_documents.descendant_digest(tree) != folder_digest:
                raise SafetyError(cloud_trash.CHANGED)
            for path, child_stamp in tree['stamps'].items():
                engine.check_cancel()
                if child_stamp[2] or child_stamp[3] != -1:
                    continue
                child = dict(selection, relative=cloud_trash.relative_path(relative + '/' + path), stamp=child_stamp)
                google_documents.export(child, observed, engine.cancel, engine.check_cancel)
                if not identical_exports(frozen / path, observed, Path(path).suffix, engine.check_cancel):
                    raise SafetyError(cloud_trash.CHANGED)
            google_documents.verify_tree(selection, tree, engine.cancel, engine.check_cancel)
        else:
            google_documents.export(selection, observed, engine.cancel, engine.check_cancel)
            if not identical_exports(frozen, observed, Path(name).suffix, engine.check_cancel):
                raise SafetyError(cloud_trash.CHANGED)
    confirmed = session.revision(revision['id'])
    if not same_export_metadata(revision, confirmed):
        raise SafetyError(cloud_trash.CHANGED)
    return confirmed


def verify_unpublished_export(engine, pin, frozen):
    """Check that a saved document still represents the source before resuming writes."""
    session = DriveSession(pin['selection'], engine)
    if session.identity != pin['identity']:
        raise SafetyError(cloud_trash.CHANGED)
    initial = pin['before']
    observed = session.revision(initial['id'])
    if not same_export_metadata(initial, observed):
        raise SafetyError(cloud_trash.CHANGED)
    verify_frozen_export(session, observed, pin['selection']['relative'], frozen)


def retain_exported_source(engine, record, pin, frozen, recovery_key, verify_target):
    current = record.get('drive_source')
    session = DriveSession(pin['selection'], engine)
    if session.identity != pin['identity']:
        raise SafetyError(cloud_trash.CHANGED)
    initial = pin['before']
    observed = session.revision(initial['id'])
    folder_digest = pin.get('folder_digest')
    if current is not None and current.get('folder_digest') != folder_digest:
        raise SafetyError(cloud_trash.CHANGED)
    verified_source = False
    if current is None:
        relative = pin['selection']['relative']
        parent, _, original_name = relative.rpartition('/')
        suffix = original_name.removeprefix(initial['title'])
        if (original_name != initial['title'] if session.directory else
                not original_name.startswith(initial['title']) or not re.fullmatch(r'\.[A-Za-z0-9]{1,15}', suffix)):
            raise SafetyError(cloud_trash.CHANGED)
        if not same_export_metadata(initial, observed):
            raise SafetyError(cloud_trash.CHANGED)
        observed = verify_frozen_export(session, observed, relative, frozen, folder_digest)
        verified_source = True
        title = '.OpenCommander-Recovery-' + recovery_key
        name = title + suffix
        if matching(session.siblings(parent), name):
            raise SafetyError(cloud_trash.CHANGED)
        current = dict(pin, before=observed, title=title, parent=observed['parent'],
                       target_relative='/'.join(filter(None, (parent, name))))
        with engine.history_lock:
            record['drive_source'] = current
            engine.save()
    if current.get('after'):
        if not same_export_metadata(current['after'], observed):
            raise SafetyError(cloud_trash.CHANGED)
    elif same_export_metadata(current['before'], observed):
        if not verified_source:
            observed = verify_frozen_export(session, observed, pin['selection']['relative'], frozen, folder_digest)
        parent, _, name = current['target_relative'].rpartition('/')
        if session.parent(parent) != current['parent'] or matching(session.siblings(parent), name):
            raise SafetyError(cloud_trash.CHANGED)
        current['before'] = observed
        engine.save()
        verify_target()
        observed = change(session, observed, current['title'], current['parent'])
        current['after'] = observed
        engine.save()
    elif not relocated(current['before'], observed, current['title'], current['parent']):
        raise SafetyError(UNCONFIRMED)
    # A lost reply is reconciled by native ID, revision metadata and export bytes.
    confirmed = verify_frozen_export(session, observed, current['target_relative'], frozen, folder_digest)
    verify_target()
    current['after'] = confirmed
    engine.save()


def restore_proof(engine, proof, *, frozen=None):
    before = proof['before']
    saved = proof.get('after')
    session = DriveSession(proof['selection'], engine)
    if session.identity != proof['identity']:
        raise SafetyError(cloud_trash.CHANGED)
    current = session.revision(before['id'])
    source = proof['selection']['relative']
    folder_digest = proof.get('folder_digest')
    unmoved = (frozen is not None and saved is None and
               all(current[key] == before[key] for key in ('title', 'parent', 'mime')))
    if current == before or unmoved or (proof.get('undoing') and saved and relocated(saved, current, before['title'], before['parent'])):
        verify_relocation_location(session, source, current, proof)
        if folder_digest is not None:
            verify_frozen_export(session, current, source, frozen, folder_digest)
    else:
        if saved is None:
            if not relocated(before, current, proof['title'], proof['parent']) or int(current['version']) != int(before['version']) + 1:
                raise SafetyError(UNCONFIRMED)
            proof['after'] = saved = current
        if current != saved or folder_digest is not None:
            if frozen is None or not same_export_metadata(current, saved):
                raise SafetyError(cloud_trash.CHANGED)
            current = verify_frozen_export(session, current, proof['target_relative'], frozen, folder_digest)
        verify_relocation_location(session, proof['target_relative'], current, proof)
        parent_path, _, name = source.rpartition('/')
        occupied = matching(session.siblings(parent_path), name)
        if session.parent(parent_path) != before['parent'] or (occupied and occupied.get('ID') != before['id']):
            raise SafetyError(cloud_trash.CHANGED)
        proof['undoing'] = True
        engine.save()
        restored = change(session, current, before['title'], before['parent'])
        verify_relocation_location(session, source, restored, proof)


def restore(engine, operation, record):
    restore_proof(engine, record['drive_relocation'])
    operation['records'].remove(record)
    engine.save()
