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
