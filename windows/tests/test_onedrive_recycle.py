from datetime import datetime
from io import BytesIO
from pathlib import Path
from threading import Event
from urllib.error import HTTPError, URLError

import pytest

from opencommander import onedrive_recycle
from opencommander.filesystem import Entry
from opencommander.operations import Cancelled


@pytest.fixture
def item(tmp_path):
    config = tmp_path / 'rclone.conf'
    config.write_text('[oc_fixture]\ntype = onedrive\ndrive_id = Drive42\ntoken = {"access_token":"fixture"}\n')
    timestamp = '2026-12-10T09:10:11+00:00'
    entry = Entry('Grüße #4.txt', Path('selection'), False, size=7,
                  modified=datetime.fromisoformat(timestamp).timestamp(), provider_id='Drive42#item42')
    metadata = dict(id='item42', name=entry.name, size=entry.size, file={},
                    eTag='"version-1"', lastModifiedDateTime=timestamp,
                    parentReference=dict(driveId='Drive42', id='parent42'))
    return config, entry, metadata


def test_recycle_uses_snapshot_etag_and_checked_item_id(monkeypatch, item):
    config, entry, metadata = item
    calls = []

    def request(route, token, *, etag=None):
        calls.append((route, etag))
        return metadata

    monkeypatch.setattr(onedrive_recycle, '_request', request)
    target = onedrive_recycle.prepare_recycle(config, 'oc_fixture', 'nested/' + entry.name, entry, Event())
    metadata['eTag'] = '"version-2"'
    onedrive_recycle.recycle(config, 'oc_fixture', target, Event())

    assert calls == [
        ('/drives/Drive42/root:/nested/Gr%C3%BC%C3%9Fe%20%234.txt', None),
        ('/drives/Drive42/items/item42', '"version-1"'),
    ]


@pytest.mark.parametrize(('drive', 'owner', 'parent', 'accepted'), [
    ('a0123456789bcdef', 'A0123456789BCDEF', 'A0123456789BCDEF', True),
    ('a0123456789bcdef', 'B0123456789BCDEF', 'A0123456789BCDEF', False),
    ('a0123456789bcdef', 'A0123456789BCDEF', 'B0123456789BCDEF', False),
    ('b!OpaqueId', 'b!opaqueid', 'b!OpaqueId', False),
    ('b!OpaqueId', 'b!OpaqueId', 'b!opaqueid', False),
])
def test_recycle_only_accepts_case_variants_of_personal_cids(monkeypatch, item, drive, owner, parent, accepted):
    config, entry, metadata = item
    config.write_text(config.read_text().replace('drive_id = Drive42', f'drive_id = {drive}'))
    entry.provider_id = owner + '#item42'
    metadata['parentReference']['driveId'] = parent
    monkeypatch.setattr(onedrive_recycle, '_request', lambda *args: metadata)

    if accepted:
        target = onedrive_recycle.prepare_recycle(config, 'oc_fixture', entry.name, entry, Event())
        assert target == onedrive_recycle.RecycleTarget(drive, 'item42', '"version-1"')
    else:
        with pytest.raises(RuntimeError, match='changed|Could not verify'):
            onedrive_recycle.prepare_recycle(config, 'oc_fixture', entry.name, entry, Event())


@pytest.mark.parametrize('change', [
    dict(id='replacement'),
    dict(eTag='*'),
    dict(parentReference=dict(driveId='other', id='parent42')),
    dict(remoteItem={}),
    dict(size=8),
    dict(lastModifiedDateTime='2026-12-10T09:10:20+00:00'),
])
def test_refuses_changed_or_cross_drive_target(monkeypatch, item, change):
    config, entry, metadata = item
    metadata.update(change)
    monkeypatch.setattr(onedrive_recycle, '_request', lambda *args: metadata)
    with pytest.raises(RuntimeError, match='changed'):
        onedrive_recycle.prepare_recycle(config, 'oc_fixture', entry.name, entry, Event())


def test_precondition_failure_is_not_retried_or_disclosed(monkeypatch, item):
    config, entry, metadata = item
    monkeypatch.setattr(onedrive_recycle, '_request', lambda *args: metadata)
    target = onedrive_recycle.prepare_recycle(config, 'oc_fixture', entry.name, entry, Event())
    monkeypatch.undo()
    calls = []

    class Opener:
        def open(self, request, timeout):
            calls.append((request.full_url, request.method, request.get_header('If-match')))
            raise HTTPError(request.full_url, 412, 'private provider reply', {}, BytesIO())

    monkeypatch.setattr(onedrive_recycle, 'build_opener', lambda *_: Opener())
    with pytest.raises(RuntimeError, match='changed') as error:
        onedrive_recycle.recycle(config, 'oc_fixture', target, Event())
    assert 'private provider reply' not in str(error.value)
    assert calls == [('https://graph.microsoft.com/v1.0/drives/Drive42/items/item42', 'DELETE', '"version-1"')]


def test_cancelled_confirmation_cannot_recycle(item):
    config, _, _ = item
    cancel = Event()
    cancel.set()
    with pytest.raises(Cancelled):
        onedrive_recycle.recycle(config, 'oc_fixture', None, cancel)


@pytest.mark.parametrize('status', [202, 307, 408, 500, 502, 503, 504])
def test_unconfirmed_delete_warns_to_check_provider_without_retry(monkeypatch, item, status):
    config, _, _ = item
    target = onedrive_recycle.RecycleTarget('Drive42', 'item42', '"version-1"')
    requests = []

    class Response(BytesIO):
        def __init__(self):
            super().__init__()
            self.status = status

    class Opener:
        def open(self, request, timeout):
            requests.append((request.method, request.get_header('If-match'), request.full_url))
            if status == 202:
                return Response()
            raise HTTPError(request.full_url, status, 'private provider reply', {}, BytesIO())

    monkeypatch.setattr(onedrive_recycle, 'build_opener', lambda *_: Opener())
    with pytest.raises(RuntimeError, match='Check the OneDrive recycle bin and file list') as error:
        onedrive_recycle.recycle(config, 'oc_fixture', target, Event())
    assert 'private provider reply' not in str(error.value)
    assert requests == [('DELETE', '"version-1"', 'https://graph.microsoft.com/v1.0/drives/Drive42/items/item42')]


def test_windows_menu_requires_identified_onedrive_items(tmp_path):
    from types import SimpleNamespace
    from PySide6.QtWidgets import QApplication, QMenu
    from opencommander import cloud_actions
    from opencommander.online_ui import mount_path

    app = QApplication.instance() or QApplication([])
    profile = dict(id='oc_fixture', kind='onedrive', name='OneDrive')
    main = SimpleNamespace(state_dir=tmp_path, online_profiles=[profile], language='en', closing=False)
    first = Entry('marked', mount_path(tmp_path, profile['id']) / 'marked', False, provider_id='Drive42#item42')
    second = Entry('other', first.path.with_name('other'), True, provider_id='Drive42#item43')
    selected = [first, second]
    confirmations, calls = [], []

    def confirm(entries, owner):
        confirmations.append((entries, owner))
        return ([entry.path for entry in entries], 'verified targets')

    main.confirm_removal = confirm
    main.run_trash = lambda paths, *, selections: calls.append((paths, selections))
    pane = SimpleNamespace(main=main, archive=None, selected=lambda: selected)

    def action_for_selection():
        menu = QMenu()
        cloud_actions.add_cloud_actions(menu, pane)
        action = next(action for action in menu.actions()[-1].menu().actions() if 'online trash' in action.text())
        return menu, action

    menu, item_action = action_for_selection()
    assert item_action.isEnabled()
    item_action.trigger()
    assert confirmations == [(selected, main)]
    assert calls == [([first.path, second.path], 'verified targets')]

    second.provider_id = ''
    menu, item_action = action_for_selection()
    assert not item_action.isEnabled()
    assert app is QApplication.instance()


def test_network_error_redacts_address_and_provider_details(monkeypatch):
    class Opener:
        def open(self, request, timeout):
            raise URLError(ConnectionError(1234, 'private proxy address'))

    monkeypatch.setattr(onedrive_recycle, 'build_opener', lambda *_: Opener())
    with pytest.raises(RuntimeError, match='ConnectionError 1234') as result:
        onedrive_recycle._request('/fixture', 'fixture-token')
    assert 'private proxy address' not in str(result.value)
    assert 'fixture-token' not in str(result.value)

def test_publish_uses_conditional_graph_patch_and_original_staging_etag(monkeypatch, item):
    config, entry, _ = item
    calls = []

    def request(route, token, **kwargs):
        calls.append((route, kwargs))
        if 'patch' not in kwargs:
            return {'id': 'parent43', 'folder': {}, 'parentReference': {'driveId': 'Drive42'}}
        return {'id': 'item42', 'name': entry.name}

    monkeypatch.setattr(onedrive_recycle, '_request', request)
    times = {'lastModifiedDateTime': '2026-12-10T09:10:11Z'}
    original = ['Drive42', 'item42', '"version-1"', '"content-1"', 7, times]
    onedrive_recycle.publish_file(config, 'oc_fixture', original, 'nested', entry.name, Event())
    assert calls == [
        ('/drives/Drive42/root:/nested?$select=id,folder,parentReference,remoteItem', {}),
        ('/drives/Drive42/items/item42?@microsoft.graph.conflictBehavior=fail',
         {'etag': '"version-1"', 'patch': {'name': entry.name, 'parentReference': {'id': 'parent43', 'driveId': 'Drive42'},
                                        'fileSystemInfo': times}}),
    ]


@pytest.mark.parametrize(('drive', 'reported', 'accepted'), [
    ('a0123456789bcdef', 'A0123456789BCDEF', True),
    ('a0123456789bcdef', 'B0123456789BCDEF', False),
    ('b!OpaqueId', 'b!opaqueid', False),
])
@pytest.mark.parametrize('action', ['file_version', 'folder_versions', 'publish_file'])
def test_transfer_metadata_only_accepts_personal_cid_case_variants(monkeypatch, item, drive, reported, accepted, action):
    config, entry, file = item
    config.write_text(config.read_text().replace('drive_id = Drive42', f'drive_id = {drive}'))
    file.update(cTag='"file-content"', parentReference=dict(driveId=reported, id='folder'))
    folder = dict(id='folder', name='gallery', size=7, folder={}, eTag='"tree-version"',
                  parentReference=dict(driveId=reported, id='root'))
    writes = []

    def request(route, token, **kwargs):
        if 'patch' in kwargs:
            writes.append(kwargs)
            return {'id': file['id'], 'name': entry.name}
        if '/children?' in route:
            return {'value': [file]}
        return file if action == 'file_version' else folder

    monkeypatch.setattr(onedrive_recycle, '_request', request)
    if action == 'file_version':
        call = lambda: onedrive_recycle.file_version(config, 'oc_fixture', entry.name, Event())
    elif action == 'folder_versions':
        call = lambda: onedrive_recycle.folder_versions(config, 'oc_fixture', 'gallery', lambda: None)
    else:
        original = [drive, file['id'], file['eTag'], file['cTag'], file['size'], {}]
        call = lambda: onedrive_recycle.publish_file(config, 'oc_fixture', original, 'gallery', entry.name, Event())

    if not accepted:
        with pytest.raises(RuntimeError, match='Could not verify'):
            call()
        assert not writes
    elif action == 'publish_file':
        call()
        assert writes == [{'etag': file['eTag'], 'patch': {'name': entry.name,
                           'parentReference': {'id': folder['id'], 'driveId': drive}}}]
    else:
        assert call()[0] == drive


def test_publish_graph_conflict_is_not_treated_as_completion(monkeypatch):
    calls = []

    class Opener:
        def open(self, request, timeout):
            calls.append((request.method, request.get_header('If-match'), request.full_url))
            raise HTTPError(request.full_url, 409, 'provider-private conflict detail', {}, BytesIO())

    monkeypatch.setattr(onedrive_recycle, 'build_opener', lambda *_: Opener())
    route = '/drives/Drive42/items/item42?@microsoft.graph.conflictBehavior=fail'
    with pytest.raises(onedrive_recycle.OneDriveNameConflict) as error:
        onedrive_recycle._request(route, 'fixture', etag='"version-1"', patch={'name': 'Equal.txt'})
    assert 'provider-private conflict detail' not in str(error.value)
    assert calls == [('PATCH', '"version-1"', 'https://graph.microsoft.com/v1.0' + route)]


def test_equal_size_foreign_onedrive_id_is_never_a_publication_receipt(monkeypatch):
    from opencommander import resumable_copy
    from opencommander.operations import SafetyError

    target = Path('Equal.txt')
    original = ['Drive42', 'item42', '"version-1"', '"content-1"', 7, {}]
    current = {'id': 'foreign', 'name': target.name, 'size': 7}
    monkeypatch.setattr(onedrive_recycle, 'publish_target_info', lambda *_: current)
    with pytest.raises(SafetyError, match='OneDrive-Namenskonflikt'):
        resumable_copy.check_onedrive_upload_target((None, None, None), target, expected=original)
    current['id'] = 'item42'
    assert resumable_copy.check_onedrive_upload_target((None, None, None), target, expected=original)

@pytest.mark.parametrize('fault', [None, 'wrong_parent', 'duplicate_id', 'wrong_page', 'missing_ctag'])
def test_folder_versions_binds_paged_children_to_their_parent(monkeypatch, item, fault):
    config, _, file = item
    root = dict(id='folder', name='gallery', size=14, folder={}, eTag='"folder-version"',
                parentReference=dict(driveId='Drive42', id='root'))
    file.update(cTag='"file-content"', parentReference=dict(driveId='Drive42', id='folder'))
    second = dict(file, name='other', id='another')
    if fault == 'wrong_parent':
        second['parentReference'] = dict(driveId='Drive42', id='elsewhere')
    elif fault == 'duplicate_id':
        second['id'] = file['id']
    elif fault == 'missing_ctag':
        second.pop('cTag')
    children = '/drives/Drive42/items/folder/children'
    page2 = children + '?$skiptoken=next'
    next_link = 'https://graph.microsoft.com/v1.0' + page2
    if fault == 'wrong_page':
        next_link = next_link.replace('/folder/', '/elsewhere/')
    calls = []

    def request(route, token):
        calls.append(route)
        if '/root:/gallery?' in route:
            return root
        if route.startswith(children + '?$top='):
            return {'value': [file], '@odata.nextLink': next_link}
        assert route == page2
        return {'value': [second]}

    monkeypatch.setattr(onedrive_recycle, '_request', request)
    call = lambda: onedrive_recycle.folder_versions(config, 'oc_fixture', 'gallery', lambda: None)
    if fault in ('wrong_parent', 'duplicate_id', 'wrong_page'):
        with pytest.raises(RuntimeError, match='Could not verify'):
            call()
        if fault == 'wrong_page':
            assert len(calls) == 2
    elif fault == 'missing_ctag':
        assert call() is None
    else:
        drive, entries = call()
        assert drive == 'Drive42'
        assert set(entries) == {'.', file['name'], 'other'}
        assert entries['other'] == (False, 7, 'another', 'folder', '"file-content"')
        root.update(eTag='"renamed"', size=0)
        second['eTag'] = '"metadata-only"'
        assert call() == (drive, entries)
        assert calls[-1] == page2


@pytest.mark.parametrize('fault', [None, 'changed_version', 'changed_content'])
def test_record_folder_uses_one_fresh_read_and_rejects_drift(tmp_path, monkeypatch, fault):
    from hashlib import sha256
    import stat
    from opencommander import windows_native
    from opencommander.operations import FileEngine, SafetyError, fingerprint
    from opencommander.platform_support import native_path

    target = tmp_path / 'gallery'
    target.mkdir()
    file = target / 'a.png'
    payload = b'qa-content'
    file.write_bytes(payload)
    expected = sha256(payload).hexdigest()
    version = {'.': (True, None, 'gallery', 'parent', None),
               file.name: (False, len(payload), 'file', 'gallery', '"ctag"')}
    reads, inventories = [], []

    def inventory():
        inventories.append(True)
        if len(inventories) == 2 and fault == 'changed_version':
            return 'drive', dict(version, **{file.name: (*version[file.name][:2], 'replacement', *version[file.name][3:])})
        return 'drive', version

    def uncached(path, initial, check, *, progress=None):
        assert path == native_path(file)
        reads.append(path)
        return sha256(b'bad-dataXX').hexdigest() if fault == 'changed_content' else expected

    def verify_entry(path, mode, proof):
        if stat.S_ISDIR(mode):
            assert (path, proof) == (native_path(target), [file.name])
        else:
            assert path == native_path(file)
            if proof != expected:
                raise SafetyError('Wrong contents')

    monkeypatch.setattr(windows_native, 'uncached_digest', uncached)
    engine = FileEngine(tmp_path / 'state')
    operation = engine.begin('copy')
    if fault:
        with pytest.raises(SafetyError, match='Wrong contents|destination changed'):
            engine.record(operation, tmp_path / 'source', target, 'copy',
                          verify_entry=verify_entry, onedrive_inventory=inventory)
        assert operation['records'] == []
    else:
        engine.record(operation, tmp_path / 'source', target, 'copy',
                      verify_entry=verify_entry, onedrive_inventory=inventory)
        assert operation['records'][0]['snapshot'] == fingerprint(target)
        assert len(inventories) == 2
    assert reads == [native_path(file)]
