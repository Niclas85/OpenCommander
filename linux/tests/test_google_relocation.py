import io
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
from types import SimpleNamespace
from urllib.parse import parse_qs, urlsplit
from zipfile import ZipFile, ZipInfo

import pytest

from opencommander import cloud_checksums, cloud_trash, google_documents, google_relocation, resumable_copy
from opencommander.operations import Cancelled, FileEngine, SafetyError, UndoConflict
from opencommander.transfer_store import drop_identity


class FakeDrive:
    modified = '2026-12-12T10:20:00Z'

    def __init__(self, config, monkeypatch):
        self.config = config
        self.write_token('fixture-original-token')
        self.folders = {'left': 'folder_left', 'right': 'folder_right'}
        self.document = dict(id='google_native_id', title='Plan', mimeType='application/vnd.google-apps.document',
                             version='12', etag='"revision-one"', modifiedDate=self.modified,
                             parents=[dict(id=self.folders['left'])], labels={'trashed': False})
        self.account = 'account_fixture'
        self.patches = []
        self.collision = False
        self.lose_response = False
        monkeypatch.setattr(google_relocation, 'request', self.request)
        monkeypatch.setattr(google_documents, 'list_rows', self.list_rows)

    def write_token(self, token):
        self.config.write_text('[oc_drive]\ntype = drive\ntoken = ' + json.dumps({'access_token': token}) + '\n')

    def row(self):
        alias = self.document['title'] + '.docx'
        return dict(Name=alias, Path=alias, ID=self.document['id'], IsDir=False, Size=-1, ModTime=self.modified)

    def selection(self):
        digest = cloud_trash.configuration_digest(self.config, 'oc_drive:', 'drive')
        stamp = list(cloud_trash.selection_stamp(digest, self.row()))
        return dict(config=str(self.config), remote='oc_drive:', relative='left/Plan.docx', stamp=stamp)

    def list_rows(self, _selection, relative, *_):
        if not relative:
            return [dict(Name=name, Path=name, ID=identifier, IsDir=True, Size=-1)
                    for name, identifier in self.folders.items()]
        rows = [self.row()] if (self.document['parents'][0]['id'] == self.folders[relative]
                                and not self.document['labels']['trashed']) else []
        if self.collision == relative or (self.collision is True and relative == 'right'):
            rows.append(dict(Name='Plan.docx', Path='Plan.docx', ID='binary_other_id', IsDir=False, Size=3))
        return rows

    def request(self, token, resource, query, body=None, etag=None):
        assert token.startswith('fixture-')
        if resource == 'about':
            return {'user': {'permissionId': self.account}, 'rootFolderId': 'provider_root'}
        assert resource == 'files/' + self.document['id']
        if body is not None:
            assert etag == self.document['etag'] and query['modifiedDateBehavior'] == 'noChange'
            assert set(body) <= {'title', 'labels'}
            assert query['supportsAllDrives'] == 'true'
            self.patches.append((dict(query), dict(body)))
            if 'removeParents' in query:
                assert self.document['parents'] == [dict(id=query['removeParents'])]
                self.document['parents'] = [dict(id=query['addParents'])]
            if 'title' in body:
                self.document['title'] = body['title']
                self.document['etag'] = '"revision-' + str(len(self.patches) + 1) + '"'
            if 'labels' in body:
                assert set(body['labels']) == {'trashed'}
                self.document['labels'].update(body['labels'])
            self.document['version'] = str(int(self.document['version']) + 1)
            if self.lose_response:
                self.lose_response = False
                raise SafetyError(google_relocation.UNCONFIRMED)
        return json.loads(json.dumps(self.document))


class FakeFolderDrive(FakeDrive):
    def __init__(self, config, monkeypatch):
        super().__init__(config, monkeypatch)
        self.document.update(id='folder_project', title='Projekt', mimeType='application/vnd.google-apps.folder')
        self.children = [dict(Name='Notes.docx', Path='Notes.docx', ID='child_document_id', IsDir=False, Size=-1),
                         dict(Name='Empty', Path='Empty', ID='child_empty_id', IsDir=True, Size=-1)]

    def row(self):
        name = self.document['title']
        return dict(Name=name, Path=name, ID=self.document['id'], IsDir=True, Size=-1, ModTime=self.modified)

    def selection(self):
        definition = super().selection()
        return dict(definition, relative='left/Projekt')

    def list_rows(self, selection, relative, *args, **kwargs):
        parent = next(path for path, identifier in self.folders.items() if identifier == self.document['parents'][0]['id'])
        if relative == parent + '/' + self.document['title']:
            return self.children[:]
        return super().list_rows(selection, relative, *args)


class FakeBatchDrive(FakeDrive):
    def __init__(self, config, monkeypatch):
        super().__init__(config, monkeypatch)
        self.objects = {'google_native_id': self.document}
        for identifier, title, mime in [('project_folder', 'Projekt', 'application/vnd.google-apps.folder'),
                                        ('regular_file', 'Bericht.txt', 'text/plain')]:
            self.objects[identifier] = dict(self.document, id=identifier, title=title, mimeType=mime)
        self.extra_rows = []

    def list_rows(self, selection, relative, *args, **kwargs):
        if not relative:
            return super().list_rows(selection, relative, *args)
        if relative not in self.folders:
            parent, _, name = relative.rpartition('/')
            folder = self.objects['project_folder']
            if folder['title'] == name and folder['parents'] == [{'id': self.folders.get(parent)}]:
                return []
        result = []
        for item in self.objects.values():
            if item['parents'][0]['id'] != self.folders[relative]:
                continue
            kind = item['mimeType']
            native = kind == 'application/vnd.google-apps.document'
            folder = kind == 'application/vnd.google-apps.folder'
            title = item['title'] + ('.docx' if native else '')
            result.append(dict(Name=title, Path=title, ID=item['id'], Size=-1 if native or folder else 4,
                               IsDir=folder, ModTime=item['modifiedDate']))
        return result + self.extra_rows

    def request(self, token, resource, query, body=None, etag=None):
        if resource != 'about':
            self.document = self.objects[resource.removeprefix('files/')]
        return super().request(token, resource, query, body, etag)


@pytest.fixture
def native_drive(tmp_path, monkeypatch):
    drive = FakeDrive(tmp_path / 'drive.conf', monkeypatch)
    engine = FileEngine(tmp_path / 'state')
    return drive, engine


@pytest.mark.parametrize(('action', 'destination', 'title', 'parent'), [
    ('rename', 'left/Neuer Plan.docx', 'Neuer Plan', 'folder_left'),
    ('move', 'right/Plan.docx', 'Plan', 'folder_right'),
])
def test_native_relocation_undo_after_restart_and_token_refresh(native_drive, tmp_path, action, destination, title, parent):
    drive, engine = native_drive
    operation = google_relocation.relocate(engine, drive.selection(), tmp_path / 'left/Plan.docx',
                                           tmp_path / destination, destination, action)
    assert drive.document['title'] == title and drive.document['parents'] == [{'id': parent}]
    assert drive.document['id'] == 'google_native_id' and drive.document['mimeType'].endswith('.document')
    assert drive.document['modifiedDate'] == drive.modified
    assert 'fixture-original-token' not in engine.history_file.read_text()
    drive.write_token('fixture-refreshed-token')
    reopened = FileEngine(engine.state_dir)
    reopened.undo(operation['id'])
    assert drive.document['title'] == 'Plan' and drive.document['parents'] == [{'id': 'folder_left'}]
    assert drive.document['id'] == 'google_native_id' and drive.document['modifiedDate'] == drive.modified
    assert len(drive.patches) == 2 and not reopened.history


def test_native_move_keeps_an_existing_binary_of_the_same_name(native_drive, tmp_path):
    drive, engine = native_drive
    drive.collision = True
    paths = tmp_path / 'left/Plan.docx', tmp_path / 'right/Plan.docx'
    with pytest.raises(SafetyError, match='Cloud selection changed'):
        google_relocation.relocate(engine, drive.selection(), *paths, 'right/Plan.docx', 'move',
                                   keep_both=True, expected_parent='replaced-folder')
    assert not drive.patches and not engine.history
    operation = google_relocation.relocate(engine, drive.selection(), *paths, 'right/Plan.docx', 'move',
                                           keep_both=True, expected_parent='folder_right')
    assert drive.document['title'] == 'Plan (2)'
    assert operation['records'][0]['destination'] == str(tmp_path / 'right/Plan (2).docx')
    engine.undo(operation['id'])
    assert drive.collision and len(drive.patches) == 2 and not engine.history


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux managed Drive trash')
@pytest.mark.parametrize('scenario', ['restart', 'occupied', 'edited', 'replaced_parent', 'different_account',
                                      'lost_restore_reply'])
def test_native_trash_undo_uses_provider_identity_after_restart(native_drive, tmp_path, scenario):
    drive, engine = native_drive
    selection = drive.selection()
    operation = engine.begin('provider_trash')
    operation['provider'] = 'drive'
    engine.prepare_provider_trash(operation, ['Plan.docx'])
    proof = google_relocation.trash_native(engine, selection)
    engine.record_provider_trash(operation, tmp_path/'left/Plan.docx', 'Google Drive', drive_proof=proof)
    engine.finish(operation)
    assert drive.document['labels']['trashed'] and engine.can_undo
    assert 'fixture-original-token' not in engine.history_file.read_text()
    drive.write_token('fixture-refreshed-token')
    reopened = FileEngine(engine.state_dir)
    assert reopened.can_undo
    if scenario == 'occupied':
        drive.collision = 'left'
    if scenario == 'edited':
        drive.document['version'] = str(int(drive.document['version']) + 1)
    if scenario == 'replaced_parent':
        drive.folders['left'] = 'other_parent'
    if scenario == 'different_account':
        drive.account = 'different_account'
    if scenario in ('occupied', 'edited', 'replaced_parent', 'different_account'):
        with pytest.raises(SafetyError):
            reopened.undo(operation['id'])
        assert len(drive.patches) == 1 and drive.document['labels']['trashed'] and reopened.history
        return
    if scenario == 'lost_restore_reply':
        drive.lose_response = True
        with pytest.raises(SafetyError):
            reopened.undo(operation['id'])
        reopened = FileEngine(engine.state_dir)
    reopened.undo(operation['id'])
    assert not reopened.history
    assert [body for _,body in drive.patches] == [{'labels': {'trashed': True}}, {'labels': {'trashed': False}}]
    assert drive.document['id'] == 'google_native_id' and drive.document['title'] == 'Plan'
    assert drive.document['mimeType'] == 'application/vnd.google-apps.document'
    assert drive.document['parents'] == [{'id': 'folder_left'}] and drive.document['modifiedDate'] == drive.modified


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux managed Drive trash')
def test_provider_trash_records_native_drive_receipt_only_after_confirmation(tmp_path, monkeypatch):
    from opencommander.filesystem import Entry
    from opencommander.online_ui import mount_path, private_config

    profile = {'id': 'oc_drive', 'kind': 'drive', 'name': 'Drive fixture'}
    main = SimpleNamespace(state_dir=tmp_path / 'state', online_profiles=[profile], external_cloud_profiles=[])
    drive = FakeDrive(private_config(main.state_dir), monkeypatch)
    root = mount_path(main.state_dir, profile['id'])
    entry = Entry('Plan.docx', root/'left/Plan.docx', False,
                  cloud_stamp=tuple(drive.selection()['stamp']), google_native=True)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: '/fixture/rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', lambda *args, **kwargs: [drive.row()])
    monkeypatch.setattr(cloud_trash.provider_process, 'run', lambda *args, **kwargs: pytest.fail('Path mutation'))
    engine = FileEngine(main.state_dir)
    drive.lose_response = True
    with pytest.raises(SafetyError):
        cloud_trash.execute(main, profile, [entry], engine)
    pending, = engine.history
    assert pending['trash_unconfirmed'] == [entry.name] and not pending['records'] and not engine.can_undo

    drive.document['labels']['trashed'] = False
    operation = cloud_trash.execute(main, profile, [entry], engine)
    assert 'trash_unconfirmed' not in operation and engine.can_undo
    record, = operation['records']
    assert record['drive_trash']['after']['id'] == drive.document['id']
    assert drive.document['labels']['trashed']
    engine.undo(operation['id'])
    assert not drive.document['labels']['trashed'] and engine.history == [pending]


@pytest.mark.parametrize(('action', 'destination', 'title', 'parent'), [
    ('rename', 'left/Projekt neu', 'Projekt neu', 'folder_left'),
    ('move', 'right/Projekt', 'Projekt', 'folder_right'),
])
def test_drive_folder_metadata_move_and_undo_preserve_child_ids(tmp_path, monkeypatch, action, destination, title, parent):
    drive = FakeFolderDrive(tmp_path / 'drive.conf', monkeypatch)
    engine = FileEngine(tmp_path / 'state')
    selection = drive.selection()
    source = tmp_path / selection['relative']
    children = drive.children[:]
    if action == 'move':
        with pytest.raises(SafetyError, match='inside the Google source folder'):
            google_relocation.relocate(engine, selection, source, source / 'Empty' / source.name,
                                       'left/Projekt/Empty/Projekt', 'move')
        assert not drive.patches

    operation = google_relocation.relocate(engine, selection, source, tmp_path / destination, destination, action)
    assert drive.document['id'] == 'folder_project'
    assert drive.document['title'] == title and drive.document['parents'] == [{'id': parent}]
    assert drive.list_rows(selection, destination) == children
    drive.write_token('fixture-refreshed-token')
    reopened = FileEngine(engine.state_dir)
    reopened.undo(operation['id'])
    assert drive.document['title'] == 'Projekt' and drive.document['parents'] == [{'id': 'folder_left'}]
    assert drive.list_rows(selection, selection['relative']) == children
    assert len(drive.patches) == 2 and not reopened.history


def test_drive_folder_rename_resume_undo_refuses_changed_child(tmp_path, monkeypatch):
    drive = FakeFolderDrive(tmp_path / 'drive.conf', monkeypatch)
    engine = FileEngine(tmp_path / 'state')
    selection = drive.selection()
    source = tmp_path / selection['relative']
    destination = source.with_name('pROJEKT')

    # The rename is acknowledged by Drive, but the caller loses its reply.
    drive.lose_response = True
    with pytest.raises(SafetyError, match='Google operation not confirmed'):
        google_relocation.relocate(engine, selection, source, destination,
                                   'left/pROJEKT', 'rename')

    record = FileEngine(engine.state_dir).history[0]['records'][0]
    assert record['drive_relocation'].get('descendants')
    assert not record['drive_relocation'].get('after')
    drive.children[0] = dict(drive.children[0], ModTime='2026-01-02T00:00:00Z')
    reopened = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError, match='Cloud selection changed'):
        reopened.undo()
    assert drive.document['title'] == 'pROJEKT'
    assert len(drive.patches) == 1 and len(reopened.history) == 1


@pytest.mark.parametrize('lost_step', ['forward', 'undo'])
def test_native_relocation_reconciles_one_patch_with_a_lost_response(native_drive, tmp_path, lost_step):
    drive, engine = native_drive
    selection = drive.selection()
    arguments = (engine, selection, tmp_path / 'left/Plan.docx', tmp_path / 'right/Plan.docx', 'right/Plan.docx', 'move')
    if lost_step == 'forward':
        drive.lose_response = True
        with pytest.raises(SafetyError, match='Google operation not confirmed'):
            google_relocation.relocate(*arguments)
    else:
        operation = google_relocation.relocate(*arguments)
        drive.lose_response = True
        with pytest.raises(SafetyError, match='Google operation not confirmed'):
            engine.undo(operation['id'])
    reopened = FileEngine(engine.state_dir)
    reopened.undo()
    assert drive.document['parents'] == [{'id': 'folder_left'}] and drive.document['title'] == 'Plan'
    assert len(drive.patches) == 2 and not reopened.history


@pytest.mark.parametrize('change', ['account', 'revision', 'parent'])
def test_native_undo_refuses_to_move_a_changed_object_or_destination(native_drive, tmp_path, change):
    drive, engine = native_drive
    google_relocation.relocate(engine, drive.selection(), tmp_path / 'left/Plan.docx',
                               tmp_path / 'right/Plan.docx', 'right/Plan.docx', 'move')
    if change == 'account':
        drive.account = 'other_account'
    elif change == 'revision':
        drive.document['version'] = '999'
    else:
        drive.folders['left'] = 'replacement_folder'
    reopened = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError, match='Cloud selection changed'):
        reopened.undo()
    assert drive.document['parents'] == [{'id': 'folder_right'}] and len(drive.patches) == 1
    assert len(reopened.history) == 1


@pytest.mark.parametrize('status', [200, 412])
def test_google_metadata_transport_sends_conditional_patch_to_drive_only(monkeypatch, status):
    observed = {}

    class Connection:
        def __init__(self, host, timeout):
            observed.update(host=host, timeout=timeout)

        def request(self, method, address, body, headers):
            observed.update(method=method, address=address, body=body, headers=headers)

        def getresponse(self):
            return SimpleNamespace(status=status, read=lambda limit: b'{"id":"google_native_id"}')

        def close(self):
            observed['closed'] = True

    monkeypatch.setattr(google_relocation.http.client, 'HTTPSConnection', Connection)
    def send():
        return google_relocation.request('fixture-private-header', 'files/google_native_id', {'removeParents': 'from',
            'addParents': 'to', 'modifiedDateBehavior': 'noChange'}, body={}, etag='"fixture-etag"')
    if status == 200:
        assert send() == {'id': 'google_native_id'}
    else:
        with pytest.raises(SafetyError, match='Cloud selection changed') as error:
            send()
        assert 'fixture-private-header' not in str(error.value)
    address = urlsplit(observed['address'])
    assert observed['host'] == 'www.googleapis.com' and observed['method'] == 'PATCH' and observed['closed']
    assert address.path == '/drive/v2/files/google_native_id' and parse_qs(address.query)['addParents'] == ['to']
    assert observed['headers']['Authorization'] == 'Bearer fixture-private-header'
    assert observed['headers']['If-Match'] == '"fixture-etag"' and json.loads(observed['body']) == {}


@pytest.fixture
def cross_move(native_drive, tmp_path, monkeypatch):
    drive, engine = native_drive
    source = tmp_path / 'left' / 'Plan.docx'
    output = tmp_path / 'destination'
    output.mkdir()
    target = output / source.name
    previous = b'existing destination document'
    target.write_bytes(previous)
    saved_config = tmp_path / 'destination.conf'
    saved_config.write_text('[destination]\ntype = dropbox\n')
    binding = dict(kind='dropbox', remote='destination:', config=str(saved_config),
                   digest=cloud_trash.configuration_digest(saved_config, 'destination:', 'dropbox'))
    job = engine.transfers.create([source], output, 'replace', move=True, native_move=True, target_config=binding,
                                  exports={str(source): drive.selection()})
    exports = []

    def export(selection, destination, _cancel, check):
        check()
        assert selection['stamp'][1] == drive.document['id']
        content = io.BytesIO()
        timestamp = 10 + 2 * len(exports)
        with ZipFile(content, 'w') as output:
            output.writestr(ZipInfo('word/document.xml', (2026, 12, 12, 0, 0, timestamp)), '<text>Fixture</text>')
        exports.append((selection['relative'], content.getvalue()))
        destination.write_bytes(content.getvalue())
        return google_documents.snapshot(destination)

    monkeypatch.setattr(google_documents, 'export', export)
    return drive, engine, job, target, previous, saved_config, exports


def test_native_cross_move_recovers_lost_reply_and_undoes_replacement(cross_move, tmp_path):
    drive, engine, job, target, previous, _, exports = cross_move
    drive.lose_response = True
    with pytest.raises(SafetyError, match='Google operation not confirmed'):
        resumable_copy.transfer(engine, job['id'])
    assert target.read_bytes() == exports[0][1]
    assert drive.document['title'].startswith('.OpenCommander-Recovery-') and len(drive.patches) == 1
    assert engine.transfers.get(job['id'])['status'] == 'blocked'
    reply = tmp_path / 'provider-revision.json'
    reply.write_text(json.dumps(drive.document))
    resume = '''import sys, json
from pathlib import Path
from zipfile import ZipFile, ZipInfo
from pytest import MonkeyPatch
from test_google_relocation import FakeDrive
from opencommander import google_documents, resumable_copy
from opencommander.operations import FileEngine

with MonkeyPatch.context() as patch:
    drive = FakeDrive(Path(sys.argv[3]), patch)
    drive.document = json.loads(Path(sys.argv[4]).read_text())
    exports = []
    def export(selection, path, cancel, check):
        exports.append(selection['relative'])
        with ZipFile(path, 'w') as output:
            output.writestr(ZipInfo('word/document.xml', (2026, 12, 12, 0, 0, 58)), '<text>Fixture</text>')
        return google_documents.snapshot(path)
    patch.setattr(google_documents, 'export', export)
    resumable_copy.transfer(FileEngine(sys.argv[1]), sys.argv[2])
    assert len(exports) == 1 and not drive.patches
'''
    test_dir = Path(__file__).resolve().parent
    env = dict(os.environ, PYTHONPATH=os.pathsep.join(map(str, (test_dir.parent, test_dir))))
    result = subprocess.run([sys.executable, '-c', resume, str(engine.state_dir), job['id'], str(drive.config), str(reply)],
                            capture_output=True, text=True, env=env, timeout=10)
    assert result.returncode == 0, result.stderr
    reopened = FileEngine(engine.state_dir)
    [operation] = reopened.history
    assert len(drive.patches) == 1 and target.read_bytes() == exports[0][1]
    assert not reopened.transfers.jobs() and operation['records'][0]['drive_source']['after']['id'] == drive.document['id']
    reopened.undo(operation['id'])
    assert target.read_bytes() == previous and not reopened.history
    assert drive.document['title'] == 'Plan' and drive.document['id'] == 'google_native_id'
    assert drive.document['mimeType'].endswith('.document') and len(drive.patches) == 2


@pytest.mark.parametrize('edited', [True, False], ids=['changed-content', 'version-only'])
def test_native_move_rechecks_saved_document_before_writing(cross_move, monkeypatch, edited):
    drive, engine, job, target, previous, _, exports = cross_move
    with monkeypatch.context() as stopped:
        def pause_after_export(*_):
            engine.pause.set()
            raise Cancelled('pause after saving the export')

        stopped.setattr(google_documents, 'prepared_source', pause_after_export)
        with pytest.raises(Cancelled):
            resumable_copy.transfer(engine, job['id'])
    assert len(exports) == 1 and not drive.patches and target.read_bytes() == previous

    # Drive may advance the version while the other export metadata is stable.
    drive.document['version'] = '100'
    if edited:
        def export_edited(_selection, path, _cancel, check):
            check()
            with ZipFile(path, 'w') as output:
                output.writestr('word/document.xml', '<text>Edited fixture</text>')
            return google_documents.snapshot(path)

        monkeypatch.setattr(google_documents, 'export', export_edited)
    resumed = FileEngine(engine.state_dir)
    if not edited:
        operation = resumable_copy.transfer(resumed, job['id'])
        assert target.read_bytes() == exports[0][1] and len(drive.patches) == 1
        resumed.undo(operation['id'])
    else:
        def unexpected_write(*_):
            pytest.fail('A changed source must block before any destination copy')

        monkeypatch.setattr(resumed, 'copy_file', unexpected_write)
        with pytest.raises(SafetyError, match='Cloud selection changed'):
            resumable_copy.transfer(resumed, job['id'])
        assert resumed.transfers.get(job['id'])['status'] == 'blocked'
        assert not drive.patches
        resumable_copy.discard(resumed, job['id'])
        reopened = FileEngine(resumed.state_dir)
        assert not reopened.transfers.jobs() and not reopened.history
    assert target.read_bytes() == previous


def test_native_cross_move_cancels_as_verified_copy_before_touching_source(cross_move, monkeypatch):
    drive, engine, job, target, previous, _, exports = cross_move

    def cancel(*_):
        engine.cancel.set()
        raise Cancelled('cancel before source retention')

    monkeypatch.setattr(google_relocation, 'retain_exported_source', cancel)
    with pytest.raises(Cancelled):
        resumable_copy.transfer(engine, job['id'])
    assert not drive.patches and drive.document['title'] == 'Plan'
    assert target.read_bytes() == exports[0][1] and not engine.transfers.jobs()
    reopened = FileEngine(engine.state_dir)
    [operation] = reopened.history
    assert operation['label'] == 'copy'
    assert len(operation['records']) == 1 and 'drive_source' not in operation['records'][0]
    reopened.undo()
    assert target.read_bytes() == previous and not reopened.history


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux provider publication and inotify')
def test_native_replace_discard_after_restart_does_not_write_to_providers(cross_move, monkeypatch):
    import ctypes

    drive, engine, job, target, previous, config, exports = cross_move
    source, = job['sources']
    original_checksum = cloud_checksums.new_digest('dropbox')
    original_checksum.update(previous)
    prior = dict(Name=target.name, Path=target.name, ID='old-document', IsDir=False, Size=len(previous),
                 Hashes={'DropboxHash': original_checksum.hexdigest()})
    scope = dict(kind='dropbox', remote='destination:', config=str(config), folder='')
    job['cloud_target'] = dict(scope=scope, replacements={source: list(cloud_trash.selection_stamp('', prior)[1:])})
    job['replacements'] = {source: drop_identity(target, directory=False)}
    engine.transfers.save(job)

    def rows(request, parent, _cancel, **_kwargs):
        assert request['kind'] == 'dropbox'
        result = []
        directory = target.parent / parent
        for path in sorted(directory.iterdir()):
            if path.is_dir():
                result.append(dict(Name=path.name, Path=path.name, ID='stage', IsDir=True, Size=-1))
                continue
            payload = path.read_bytes()
            checksum = cloud_checksums.new_digest('dropbox')
            checksum.update(payload)
            result.append(dict(Name=path.name, Path=path.name, IsDir=False, Size=len(payload),
                               ID='old-document' if payload == previous else 'published-export',
                               Hashes={'DropboxHash': checksum.hexdigest()}))
        return result

    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    with monkeypatch.context() as interrupted:
        def stop_after_publication(*_):
            raise SystemExit('after publication and before source retention')

        interrupted.setattr(google_relocation, 'retain_exported_source', stop_after_publication)
        with pytest.raises(SystemExit, match='after publication'):
            resumable_copy.transfer(engine, job['id'])

    saved = engine.transfers.get(job['id'])
    root, = saved['roots']
    assert root['status'] == 'published'
    backup = Path(root['backup'])
    assert backup.read_bytes() == previous and target.read_bytes() == exports[0][1]
    for title in ('Temporary title', 'Plan'):
        drive.request('fixture-control-client', 'files/google_native_id', {
            'modifiedDateBehavior': 'noChange', 'supportsAllDrives': 'true'},
            {'title': title}, drive.document['etag'])
    previous_revision = dict(drive.document)
    previous_patches = drive.patches[:]

    # Watch the Dropbox fixture and its existing staging directory for changes
    # while the reopened engine discards the job. Local queue writes are outside
    # these watches. The Drive adapter separately records each provider PATCH.
    libc = ctypes.CDLL(None, use_errno=True)
    watch = libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
    assert watch >= 0
    # inotify events for writes, attributes, moves, creation and removal.
    mutations = 0x2 | 0x4 | 0x8 | 0x40 | 0x80 | 0x100 | 0x200 | 0x400 | 0x800
    try:
        for directory in {target.parent, backup.parent}:
            assert libc.inotify_add_watch(watch, os.fsencode(directory), mutations) >= 0
        reopened = FileEngine(engine.state_dir)
        resumable_copy.discard(reopened, job['id'])
        with pytest.raises(BlockingIOError):
            os.read(watch, 64 * 1024)
    finally:
        os.close(watch)
    assert drive.patches == previous_patches and drive.document == previous_revision
    assert backup.read_bytes() == previous and target.read_bytes() == exports[0][1]
    restarted = FileEngine(engine.state_dir)
    operation, = restarted.history
    assert operation['label'] == 'copy' and len(operation['records']) == 1
    assert not restarted.transfers.jobs()
    restarted.undo(operation['id'])
    assert target.read_bytes() == previous and drive.document == previous_revision
    assert not FileEngine(engine.state_dir).history


def test_native_cloud_move_undo_checks_destination_before_restoring_the_drive_original(cross_move, monkeypatch):
    drive, engine, job, target, previous, config, exports = cross_move
    [source] = job['sources']
    prior = dict(Name=target.name, Path=target.name, ID='old-document', IsDir=False, Size=len(previous))
    scope = dict(kind='dropbox', remote='destination:', config=str(config), folder='')
    job['cloud_target'] = dict(scope=scope, replacements={source: list(cloud_trash.selection_stamp('', prior)[1:])})
    job['replacements'] = {source: drop_identity(target, directory=False)}
    engine.transfers.save(job)
    observed_id = 'published-export'

    def rows(_scope, parent, _cancel, **_kwargs):
        assert parent == ''
        payload = target.read_bytes()
        if payload == previous:
            return [prior]
        digest = cloud_checksums.new_digest('dropbox')
        digest.update(payload)
        return [dict(prior, ID=observed_id, Size=len(payload), Hashes={'DropboxHash': digest.hexdigest()})]

    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    operation = resumable_copy.transfer(engine, job['id'])
    assert drive.document['title'].startswith('.OpenCommander-Recovery-') and len(drive.patches) == 1
    [record] = operation['records']
    assert record['cloud_publication']['stamps']['.'][1] == observed_id
    observed_id = 'external-replacement'
    restarted = FileEngine(engine.state_dir)
    with pytest.raises(UndoConflict):
        restarted.undo(operation['id'])
    assert len(drive.patches) == 1 and target.read_bytes() == exports[0][1]
    assert Path(record['backup']).read_bytes() == previous
    observed_id = 'published-export'
    restarted.undo(operation['id'])
    assert drive.document['title'] == 'Plan' and len(drive.patches) == 2
    assert target.read_bytes() == previous and not restarted.history


def test_native_cross_move_accepts_version_only_change_after_rechecking_export(cross_move, monkeypatch):
    drive, engine, job, target, previous, _, exports = cross_move
    publish = engine.publish

    def advance_version(*args):
        backup = publish(*args)
        drive.document['version'] = '100'
        return backup

    monkeypatch.setattr(engine, 'publish', advance_version)
    operation = resumable_copy.transfer(engine, job['id'])
    assert operation['records'][0]['drive_source']['before']['version'] == '100'
    assert len(drive.patches) == 1 and target.read_bytes() == exports[0][1]
    engine.undo()
    assert target.read_bytes() == previous and drive.document['title'] == 'Plan'


@pytest.fixture
def cross_folder_move(tmp_path, monkeypatch):
    drive = FakeFolderDrive(tmp_path / 'drive.conf', monkeypatch)
    engine = FileEngine(tmp_path / 'state')
    source = tmp_path / 'left' / drive.document['title']
    source.mkdir(parents=True)
    (source / 'Empty').mkdir()
    binary = b'ordinary binary payload'
    (source / 'File.bin').write_bytes(binary)
    drive.children.append(dict(Name='File.bin', Path='File.bin', ID='child_binary_id', IsDir=False,
                               Size=len(binary), Hashes={'sha256': hashlib.sha256(binary).hexdigest()}))
    destination = tmp_path / 'destination'
    destination.mkdir()
    target = destination / source.name
    target.mkdir()
    (target / 'Previous.txt').write_bytes(b'previous folder contents')
    config = tmp_path / 'destination.conf'
    config.write_text('[destination]\ntype = dropbox\n')
    binding = dict(kind='dropbox', remote='destination:', config=str(config),
                   digest=cloud_trash.configuration_digest(config, 'destination:', 'dropbox'))
    job = engine.transfers.create([source], destination, 'replace', move=True, native_move=True, target_config=binding,
                                  drive_folders={str(source): drive.selection()})
    document = [b'google workspace export contents']
    calls = []

    def export(selection, path, cancel, check):
        google_documents.verify(selection, cancel, check)
        assert selection['stamp'][1] == 'child_document_id'
        calls.append(selection['relative'])
        path.write_bytes(document[0])
        return google_documents.snapshot(path)

    monkeypatch.setattr(google_documents, 'export', export)
    return SimpleNamespace(drive=drive, engine=engine, source=source, target=target, job=job, config=config,
                           binary=binary, native=document, calls=calls)


def test_drive_folder_cross_move_resumes_lost_reply_and_undoes_replacement(cross_folder_move, tmp_path):
    case = cross_folder_move
    case.drive.lose_response = True
    with pytest.raises(SafetyError, match='Google operation not confirmed'):
        resumable_copy.transfer(case.engine, case.job['id'])
    assert case.drive.document['title'].startswith('.OpenCommander-Recovery-')
    assert (case.target / 'Notes.docx').read_bytes() == case.native[0]
    assert (case.target / 'File.bin').read_bytes() == case.binary and (case.target / 'Empty').is_dir()
    case.source.rename(case.source.with_name(case.drive.document['title']))
    provider = tmp_path / 'folder-provider.json'
    provider.write_text(json.dumps([case.drive.document, case.drive.children, case.native[0].decode()]))
    resume = '''import sys, json
from pathlib import Path
from pytest import MonkeyPatch
from test_google_relocation import FakeFolderDrive
from opencommander import google_documents, resumable_copy
from opencommander.operations import FileEngine

with MonkeyPatch.context() as patch:
    drive = FakeFolderDrive(Path(sys.argv[3]), patch)
    drive.document, drive.children, native = json.loads(Path(sys.argv[4]).read_text())
    drive.write_token('fixture-refreshed-token')
    calls = []
    def export(selection, path, cancel, check):
        google_documents.verify(selection, cancel, check)
        calls.append(selection['relative'])
        path.write_bytes(native.encode())
        return google_documents.snapshot(path)
    patch.setattr(google_documents, 'export', export)
    resumable_copy.transfer(FileEngine(sys.argv[1]), sys.argv[2])
    assert len(calls) == 1 and not drive.patches
'''
    test_dir = Path(__file__).resolve().parent
    env = dict(os.environ, PYTHONPATH=os.pathsep.join(map(str, (test_dir.parent, test_dir))))
    result = subprocess.run([sys.executable, '-c', resume, str(case.engine.state_dir), case.job['id'],
                             str(case.drive.config), str(provider)], capture_output=True, text=True, env=env, timeout=10)
    assert result.returncode == 0, result.stderr
    reopened = FileEngine(case.engine.state_dir)
    [operation] = reopened.history
    assert len(case.drive.patches) == 1 and not reopened.transfers.jobs()
    assert operation['records'][0]['drive_source']['after']['id'] == 'folder_project'
    FileEngine(case.engine.state_dir).undo(operation['id'])
    assert case.drive.document['title'] == 'Projekt' and len(case.drive.patches) == 2
    assert [entry.name for entry in case.target.iterdir()] == ['Previous.txt']
    assert (case.target / 'Previous.txt').read_bytes() == b'previous folder contents'


def test_drive_folder_cross_move_can_share_a_job_with_an_ordinary_file(cross_folder_move, tmp_path):
    case = cross_folder_move
    ordinary = tmp_path / 'Ordinary.txt'
    ordinary.write_text('local file in the same move')
    case.job['sources'].append(str(ordinary))
    case.engine.transfers.save(case.job)
    operation = resumable_copy.transfer(case.engine, case.job['id'])
    other_target = case.target.parent / ordinary.name
    assert other_target.read_text() == 'local file in the same move' and not ordinary.exists()
    assert (case.target / 'File.bin').read_bytes() == case.binary and len(case.drive.patches) == 1
    case.engine.undo(operation['id'])
    assert ordinary.read_text() == 'local file in the same move' and not other_target.exists()
    assert (case.target / 'Previous.txt').exists() and case.drive.document['title'] == 'Projekt'


@pytest.mark.parametrize('change', ['target', 'source'])
def test_drive_folder_cross_move_keeps_original_if_published_bytes_or_source_changed(cross_folder_move, monkeypatch, change):
    case = cross_folder_move
    publish = case.engine.publish

    def changed_publish(*args):
        backup = publish(*args)
        if change == 'target':
            (case.target / 'File.bin').write_bytes(b'X' * len(case.binary))
        else:
            case.drive.children[-1]['ID'] = 'replaced_provider_file_id'
        return backup

    monkeypatch.setattr(case.engine, 'publish', changed_publish)
    with pytest.raises(SafetyError, match='Verified Google folder copy missing|Cloud selection changed'):
        resumable_copy.transfer(case.engine, case.job['id'])
    assert not case.drive.patches and case.drive.document['title'] == 'Projekt'
    assert case.source.is_dir() and case.engine.transfers.get(case.job['id'])['status'] == 'blocked'


def test_drive_folder_cross_move_undo_preserves_new_native_child_content(cross_folder_move):
    case = cross_folder_move
    operation = resumable_copy.transfer(case.engine, case.job['id'])
    original = case.native[0]
    case.native[0] = b'new native content even with unchanged list metadata'
    with pytest.raises(SafetyError, match='Cloud selection changed'):
        FileEngine(case.engine.state_dir).undo(operation['id'])
    assert case.drive.document['title'].startswith('.OpenCommander-Recovery-') and len(case.drive.patches) == 1
    assert (case.target / 'Notes.docx').read_bytes() == original


def test_drive_folder_cross_move_cancel_retains_a_verified_copy_for_undo(cross_folder_move, monkeypatch):
    case = cross_folder_move

    def cancel(*_):
        case.engine.cancel.set()
        raise Cancelled('cancel before Drive source retention')

    monkeypatch.setattr(google_relocation, 'retain_exported_source', cancel)
    with pytest.raises(Cancelled):
        resumable_copy.transfer(case.engine, case.job['id'])
    assert (case.target / 'Notes.docx').read_bytes() == case.native[0]
    assert case.source.is_dir() and not case.drive.patches and not case.engine.transfers.jobs()
    FileEngine(case.engine.state_dir).undo()
    assert (case.target / 'Previous.txt').read_bytes() == b'previous folder contents'


def test_native_cross_move_refuses_a_retained_document_edited_after_lost_reply(cross_move):
    drive, engine, job, target, _, _, exports = cross_move
    drive.lose_response = True
    with pytest.raises(SafetyError, match='Google operation not confirmed'):
        resumable_copy.transfer(engine, job['id'])
    drive.document.update(version='999', etag='"external-edit"', modifiedDate='2026-12-12T10:31:00Z')
    reopened = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError, match='Google operation not confirmed'):
        resumable_copy.transfer(reopened, job['id'])
    assert len(drive.patches) == 1 and target.read_bytes() == exports[0][1]
    assert reopened.transfers.get(job['id'])['status'] == 'blocked'


@pytest.mark.parametrize('change', ['destination_bytes', 'destination_scope', 'retained_revision'])
def test_native_cross_move_undo_protects_later_changes(cross_move, change):
    drive, engine, job, target, _, config, exports = cross_move
    resumable_copy.transfer(engine, job['id'])
    if change == 'destination_bytes':
        target.write_bytes(b'newer edited destination')
    elif change == 'destination_scope':
        config.write_text('[destination]\ntype = dropbox\ndifferent_account = yes\n')
    else:
        drive.document['etag'] = '"revision-external-edit"'
    reopened = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError):
        reopened.undo()
    assert len(drive.patches) == 1 and drive.document['title'].startswith('.OpenCommander-Recovery-')
    assert target.read_bytes() == (b'newer edited destination' if change == 'destination_bytes' else exports[0][1])


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux process recovery')
def test_gdoc08_process_exit_after_folder_ack(tmp_path, monkeypatch):
    drive = FakeFolderDrive(tmp_path / 'drive.conf', monkeypatch)
    drive.children.append(dict(Name='a.txt', Path='a.txt', ID='child_binary', IsDir=False, Size=7))
    children = drive.children[:]
    state = tmp_path / 'state'
    receipt = tmp_path / 'remote.json'
    change = google_relocation.change

    def stop_after_ack(*args):
        change(*args)
        receipt.write_text(json.dumps([drive.document, drive.patches]))
        os._exit(23)

    pid = os.fork()
    if pid == 0:
        try:
            google_relocation.change = stop_after_ack
            google_relocation.relocate(FileEngine(state), drive.selection(), tmp_path / 'left/Projekt',
                                       tmp_path / 'left/pROJEKT', 'left/pROJEKT', 'rename')
        finally:
            os._exit(24)
    assert os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]) == 23
    drive.document, drive.patches = json.loads(receipt.read_text())
    engine = FileEngine(state)
    [op] = engine.history
    assert google_relocation.pending_folder_rename(op)
    drive.children[0] = dict(children[0], ModTime='2026-12-01T00:00:00Z')
    with pytest.raises(SafetyError):
        google_relocation.confirm_folder_rename(engine, op['id'])
    drive.children = children[:]
    for _ in range(2):
        google_relocation.confirm_folder_rename(engine, op['id'])
    fresh = FileEngine(state)
    [reconciled] = fresh.history
    assert reconciled['id'] == op['id'] and not google_relocation.pending_folder_rename(reconciled)
    assert len(drive.patches) == 1 and drive.document['title'] == 'pROJEKT'
    fresh.undo(op['id'])
    assert drive.document['title'] == 'Projekt' and drive.document['id'] == 'folder_project'
    assert len(drive.patches) == 2 and not fresh.history and drive.children == children


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux process recovery')
@pytest.mark.parametrize('edited', [False, True], ids=['unchanged', 'edited-content'])
def test_interrupted_retention_after_provider_confirmation(cross_move, tmp_path, monkeypatch, edited):
    drive, engine, job, target, previous, _, _ = cross_move
    receipt = tmp_path / 'saved-reply.json'
    child = """
import json, os, sys
from pathlib import Path
from pytest import MonkeyPatch
from test_google_relocation import FakeDrive
from opencommander import google_relocation, resumable_copy
from opencommander.operations import FileEngine
from zipfile import ZipFile

with MonkeyPatch.context() as patch:
    engine = FileEngine(Path(sys.argv[1]))
    drive = FakeDrive(Path(sys.argv[3]), patch)
    original = google_relocation.change
    def export(selection, path, cancel, check):
        with ZipFile(path, 'w') as z:
            z.writestr('word/document.xml', '<text>Fixture</text>')
        return google_relocation.google_documents.snapshot(path)
    patch.setattr(google_relocation.google_documents, 'export', export)
    def checkpoint(*args):
        original(*args)
        assert len(drive.patches) == 1
        Path(sys.argv[4]).write_text(json.dumps(drive.document))
        os._exit(72)
    patch.setattr(google_relocation, 'change', checkpoint)
    resumable_copy.transfer(engine, sys.argv[2])
"""
    test_dir = Path(__file__).resolve().parent
    modules = (Path(google_relocation.__file__).resolve().parents[1], test_dir)
    env = dict(os.environ, PYTHONPATH=os.pathsep.join(map(str, modules)))
    result = subprocess.run([sys.executable, '-B', '-c', child, engine.state_dir, job['id'],
                             drive.config, receipt], timeout=15, env=env, check=False)
    assert result.returncode == 72
    drive.document = json.loads(receipt.read_text())
    assert drive.document['title'].startswith('.OpenCommander-Recovery-')
    assert drive.document['id'] == 'google_native_id'
    published = target.read_bytes()
    with ZipFile(target) as z:
        assert z.read('word/document.xml') == b'<text>Fixture</text>'
    reopened = FileEngine(engine.state_dir)
    operation, = reopened.history
    record, = operation['records']
    assert not record['drive_source'].get('after')
    backup = Path(record['backup'])
    assert backup.read_bytes() == previous
    if edited:
        def changed_export(selection, path, cancel, check):
            with ZipFile(path, 'w') as z:
                z.writestr('word/document.xml', '<text>Independent edit</text>')
            return google_documents.snapshot(path)
        monkeypatch.setattr(google_documents, 'export', changed_export)
        with pytest.raises(SafetyError, match='Cloud selection changed'):
            resumable_copy.transfer(reopened, job['id'])
        assert reopened.transfers.get(job['id'])['status'] == 'blocked'
        assert target.read_bytes() == published and backup.read_bytes() == previous
        assert not drive.patches and drive.document == json.loads(receipt.read_text())
    else:
        resumable_copy.transfer(reopened, job['id'])
        assert not drive.patches and not reopened.transfers.jobs()
        assert len(reopened.history) == 1
        assert target.read_bytes() == published
        final = FileEngine(engine.state_dir)
        final.undo(operation['id'])
        assert drive.document['title'] == 'Plan' and len(drive.patches) == 1
        assert target.read_bytes() == previous and not final.history
