import json
from types import SimpleNamespace
from urllib.parse import parse_qs, urlsplit

import pytest

from opencommander import cloud_trash, google_documents, google_relocation
from opencommander.operations import FileEngine, SafetyError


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
