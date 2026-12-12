import io
import json
import os
from pathlib import Path
import subprocess
import sys
from types import SimpleNamespace
from urllib.parse import parse_qs, urlsplit
from zipfile import ZipFile, ZipInfo

import pytest

from opencommander import cloud_trash, google_documents, google_relocation, resumable_copy
from opencommander.operations import Cancelled, FileEngine, SafetyError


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
        rows = [self.row()] if self.document['parents'][0]['id'] == self.folders[relative] else []
        if self.collision and relative == 'right':
            rows.append(dict(Name='Plan.docx', Path='Plan.docx', ID='binary_other_id', IsDir=False, Size=3))
        return rows

    def request(self, token, resource, query, body=None, etag=None):
        assert token.startswith('fixture-')
        if resource == 'about':
            return {'user': {'permissionId': self.account}, 'rootFolderId': 'provider_root'}
        assert resource == 'files/' + self.document['id']
        if body is not None:
            assert etag == self.document['etag'] and query['modifiedDateBehavior'] == 'noChange'
            assert all(key == 'title' for key in body)
            assert query['supportsAllDrives'] == 'true'
            self.patches.append((dict(query), dict(body)))
            if 'removeParents' in query:
                assert self.document['parents'] == [dict(id=query['removeParents'])]
                self.document['parents'] = [dict(id=query['addParents'])]
            if 'title' in body:
                self.document['title'] = body['title']
                self.document['etag'] = '"revision-' + str(len(self.patches) + 1) + '"'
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

    def list_rows(self, selection, relative, *args):
        parent = next(path for path, identifier in self.folders.items() if identifier == self.document['parents'][0]['id'])
        if relative == parent + '/' + self.document['title']:
            return self.children[:]
        return super().list_rows(selection, relative, *args)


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
    operation = google_relocation.relocate(engine, drive.selection(), tmp_path / 'left/Plan.docx',
                                           tmp_path / 'right/Plan.docx', 'right/Plan.docx', 'move', keep_both=True)
    assert drive.document['title'] == 'Plan (2)'
    assert operation['records'][0]['destination'] == str(tmp_path / 'right/Plan (2).docx')
    engine.undo(operation['id'])
    assert drive.collision and len(drive.patches) == 2 and not engine.history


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
    reopened.undo()
    assert target.read_bytes() == previous and not reopened.history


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
