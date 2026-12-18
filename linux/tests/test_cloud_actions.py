from pathlib import Path
from io import BytesIO
from types import SimpleNamespace
from urllib.error import HTTPError
import json
import os
import threading
import pytest
from PySide6.QtWidgets import QApplication, QMenu
from opencommander import cloud_actions as cloud
from opencommander.filesystem import Entry
from opencommander.online_ui import mount_path


def main_fixture(tmp_path, kind='drive'):
    profile = dict(id='oc_test', kind=kind, name='Test cloud')
    return SimpleNamespace(state_dir=tmp_path, online_profiles=[profile], language='de', closing=False), profile


def test_cloud_target_uses_saved_mount_without_remote_stat(tmp_path, monkeypatch):
    main, profile = main_fixture(tmp_path)
    path = mount_path(tmp_path, profile['id']) / 'Grüße' / 'photo.jpg'
    monkeypatch.setattr(Path, 'resolve', lambda *_: pytest.fail('Must not resolve provider paths'))
    assert cloud.cloud_target(main, Entry(path.name, path, False)) == (profile, 'Grüße/photo.jpg')
    assert cloud.cloud_target(main, Entry('local', tmp_path / 'local', False)) is None
    assert cloud.cloud_target(main, Entry(path.name, path, False, member='archive')) is None
    assert cloud.cloud_target(main, Entry(path.name, path, False, link=True)) is None
    assert cloud.cloud_target(main, Entry('other', Path(str(mount_path(tmp_path, profile['id'])) + '-other/file'), False)) is None


def fake_backend(tmp_path, monkeypatch, code):
    binary = tmp_path / 'rclone-fixture'
    binary.write_text('#!/usr/bin/python3\n' + code, encoding='utf-8')
    binary.chmod(0o700)
    monkeypatch.setattr(cloud.rclone_runtime, 'binary', lambda: str(binary))


@pytest.mark.parametrize('kind', ['drive', 'onedrive', 'dropbox'])
def test_share_link_command_and_unicode_path(tmp_path, monkeypatch, kind):
    main, profile = main_fixture(tmp_path, kind)
    fake_backend(tmp_path, monkeypatch, '''import sys
assert 'oc_test:folder/Grüße.txt' in sys.argv
assert 'link' in sys.argv
assert '--config' in sys.argv
if '--onedrive-link-type' in sys.argv:
    assert sys.argv[sys.argv.index('--onedrive-link-type')+1] == 'view'
    assert sys.argv[sys.argv.index('--onedrive-link-scope')+1] == 'anonymous'
print('https://example.org/share/test')
''')
    assert cloud.share_link(main, profile, 'folder/Grüße.txt', threading.Event()) == 'https://example.org/share/test'


@pytest.mark.parametrize('output', ['http://example.org/link', 'javascript:alert(1)', 'https://user:pass@example.org/link',
                                    'https://[broken/link', 'https://example.org/embedded space', ''])
def test_share_link_rejects_invalid_output(tmp_path, monkeypatch, output):
    main, profile = main_fixture(tmp_path)
    fake_backend(tmp_path, monkeypatch, f'print({output!r})\n')
    with pytest.raises(cloud.ShareOutcomeUnknown, match='HTTPS'):
        cloud.share_link(main, profile, 'file', threading.Event())


def test_share_link_redacts_provider_error_and_is_bounded(tmp_path, monkeypatch):
    main, profile = main_fixture(tmp_path)
    fake_backend(tmp_path, monkeypatch, "import sys\nprint('PRIVATE_TOKEN_FIXTURE',file=sys.stderr)\nsys.exit(1)\n")
    with pytest.raises(RuntimeError) as error:
        cloud.share_link(main, profile, 'file', threading.Event())
    assert 'PRIVATE_TOKEN_FIXTURE' not in str(error.value)
    fake_backend(tmp_path, monkeypatch, 'import time\ntime.sleep(5)\n')
    with pytest.raises(RuntimeError, match='Timed out'):
        cloud.share_link(main, profile, 'file', threading.Event(), timeout=.1)
    cancel = threading.Event()
    cancel.set()
    with pytest.raises(RuntimeError, match='Cancelled'):
        cloud.share_link(main, profile, 'file', cancel)


@pytest.mark.parametrize('reply, expected, uncertain', [
    ('HTTP 503 Service Unavailable', 'may already be active', True),
    ('connection reset by peer', 'may already be active', True),
    ('HTTP 401 Unauthorized', 'Sign in again', False),
    ('googleapi: Error 403: domainPolicy', 'account policy', False),
    ('HTTP status code 429', 'rate limit', False),
])
def test_share_attempt_classifies_provider_error_without_resending(tmp_path, monkeypatch, reply, expected, uncertain):
    main, profile = main_fixture(tmp_path, 'onedrive')
    trace = tmp_path / 'started'
    fake_backend(tmp_path, monkeypatch, f'''
from pathlib import Path
import json, os, sys
assert os.environ['RCLONE_USE_JSON_LOG'] == 'true'
assert sys.argv[sys.argv.index('--retries')+1] == '1'
assert sys.argv[sys.argv.index('--low-level-retries')+1] == '1'
with Path({str(trace)!r}).open('a') as stream:
    stream.write('link\\n')
print(json.dumps({{'level': 'error', 'object': 'PRIVATE_OBJECT', 'msg': {reply!r} + ' PRIVATE_FIXTURE'}}), file=sys.stderr)
sys.exit(1)
''')
    with pytest.raises(RuntimeError, match=expected) as error:
        cloud.share_link(main, profile, 'fixture.txt', threading.Event())
    assert isinstance(error.value, cloud.ShareOutcomeUnknown) is uncertain
    assert 'PRIVATE_FIXTURE' not in str(error.value) and 'PRIVATE_OBJECT' not in str(error.value)
    assert trace.read_text().splitlines() == ['link']


@pytest.mark.parametrize('relative', ['', '../outside', 'folder/../outside', '/outside'])
def test_share_link_rejects_root_or_outside_target(tmp_path, relative):
    main, profile = main_fixture(tmp_path)
    with pytest.raises(ValueError):
        cloud.share_link(main, profile, relative, threading.Event())


@pytest.mark.parametrize(('rejection', 'denied'), [
    ({'.tag': 'access_denied'}, True),
    ({'.tag': 'settings_error', 'settings_error': {'.tag': 'not_authorized'}}, True),
    ({'.tag': 'settings_error', 'settings_error': {'.tag': 'invalid_settings'}}, False),
    ({'.tag': 'settings_error', 'settings_error': []}, False),
])
def test_dropbox_share_distinguishes_policy_denials_from_other_conflicts(monkeypatch, rejection, denied):
    requests = []

    def request(req, timeout):
        requests.append(req.full_url)
        body = BytesIO(json.dumps({'error': rejection, 'error_summary': 'PRIVATE_FIXTURE'}).encode())
        raise HTTPError(req.full_url, 409, 'Conflict', {}, body)

    monkeypatch.setattr(cloud, 'build_opener', lambda *_: SimpleNamespace(open=request))
    with pytest.raises(RuntimeError) as failure:
        cloud._dropbox_share({}, 'id:fixture', False, 'synthetic', threading.Event())
    assert ('Check account policy' in str(failure.value)) is denied
    assert isinstance(failure.value, cloud.ShareOutcomeUnknown) is not denied
    assert 'PRIVATE_FIXTURE' not in str(failure.value)
    assert requests == [cloud._DROPBOX + 'create_shared_link_with_settings']


@pytest.mark.parametrize('provider,item,other', [
    ('drive', 'ORIGINAL_1', 'REPLACEMENT_2'),
    ('onedrive', 'DRIVE!1#DRIVE!item-1', 'DRIVE!1#DRIVE!item-2'),
    ('dropbox', 'id:Original-1', 'id:Replacement-2'),
])
@pytest.mark.parametrize('already_replaced', [False, True])
def test_selected_share_survives_a_name_swap_without_sharing_replacement(tmp_path, monkeypatch, provider, item,
                                                                          other, already_replaced):
    from opencommander import cloud_trash
    from opencommander.operations import SafetyError

    main, profile = main_fixture(tmp_path, provider)
    name = 'Grüße %.txt'
    path = mount_path(tmp_path, profile['id']) / name
    row = dict(ID=item, Name=name, Path=name, IsDir=False, Size=21, ModTime='2026-01-20T10:00:00Z')
    entry = Entry(name, path, False, provider_id=item, provider_version=cloud_trash.version(row))
    config = cloud.config_for(main, profile)
    config.parent.mkdir(parents=True, exist_ok=True)
    config.write_text(f"[{profile['id']}]\ntype = {provider}\n"
                      'drive_id = DRIVE!1\nroot_namespace = 123456\n'
                      'token = {"access_token":"FIXTURE","refresh_token":"ORIGINAL_ACCOUNT"}\n', encoding='utf-8')
    selection = cloud_trash.select(main, entry)
    listing = [dict(row, ID=other) if already_replaced else row]
    monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *_: listing)
    monkeypatch.setattr(cloud.rclone_runtime, 'binary', lambda: 'fixture')
    actions = []
    states = {item: False, other: False}
    dropbox_receipt = {'id': item, '.tag': 'file', 'url': 'https://www.dropbox.com/scl/fi/original',
        'link_permissions': {'effective_audience': {'.tag': 'public'}, 'link_access_level': {'.tag': 'viewer'}}}

    def request(url, token, cancel, *, body=None, headers=None, writing=False, existing_link=False):
        assert token == 'FIXTURE'
        # Change the path mapping after the confirmed metadata lookup.
        listing[:] = [dict(row, ID=other)]
        if writing:
            actions.append((url, body))
            if provider == 'drive':
                assert '/files/ORIGINAL_1/permissions?' in url
                assert body == {'type': 'anyone', 'role': 'reader', 'allowFileDiscovery': False}
                states[item] = True
                return dict(id='anyoneWithLink', **body)
            if provider == 'onedrive':
                assert '/drives/DRIVE%211/items/DRIVE%21item-1/createLink' in url
                assert body == {'type': 'view', 'scope': 'anonymous', 'retainInheritedPermissions': True}
                states[item] = True
                return {'link': {'type': 'view', 'scope': 'anonymous', 'webUrl': 'https://1drv.ms/u/original'}}
            assert existing_link and body == {'path': item, 'settings': {'audience': 'public', 'access': 'viewer'}}
            assert json.loads(headers['Dropbox-API-Path-Root'])['namespace_id'] == '123456'
            if states[item]:
                raise cloud._ExistingDropboxLink()
            states[item] = True
            return dropbox_receipt
        if provider == 'drive':
            return {'id': item, 'mimeType': 'text/plain', 'trashed': False, 'resourceKey': 'KEY_123'}
        if provider == 'onedrive':
            return {'id': 'DRIVE!item-1', 'file': {}, 'parentReference': {'driveId': 'DRIVE!1'}}
        assert body == {'path': item, 'direct_only': True}
        return {'links': [dropbox_receipt], 'has_more': False}

    monkeypatch.setattr(cloud, '_provider_share_request', request)
    if already_replaced:
        with pytest.raises(SafetyError, match='Cloud item or connection changed'):
            cloud.share_selected(main, selection, threading.Event())
        assert not actions and not any(states.values())
        return
    assert cloud.share_selected(main, selection, threading.Event()) in (
        'https://drive.google.com/open?id=ORIGINAL_1&resourcekey=KEY_123',
        'https://1drv.ms/u/original', 'https://www.dropbox.com/scl/fi/original')
    assert len(actions) == 1 and states == {item: True, other: False}
    if provider == 'dropbox':
        listing[:] = [row]
        assert cloud.share_selected(main, selection, threading.Event()) == dropbox_receipt['url']
        assert len(actions) == 2 and states == {item: True, other: False}


@pytest.mark.parametrize('drive,owner,parent,allowed', [
    ('a123456789abcdef', 'A123456789ABCDEF', 'A123456789ABCDEF', True),
    ('a123456789abcdef', 'b123456789abcdef', 'A123456789ABCDEF', False),
    ('a123456789abcdef', 'A123456789ABCDEF', 'b123456789abcdef', False),
    ('b!Abc123', 'b!abc123', 'b!Abc123', False),
    ('b!Abc123', 'b!Abc123', 'b!abc123', False),
])
def test_onedrive_share_matches_personal_cid_without_folding_opaque_ids(monkeypatch, drive, owner, parent, allowed):
    item = 'A123456789ABCDEF!fixture'
    requests = []

    def request(url, token, cancel, *, writing=False, **kwargs):
        requests.append((url, writing))
        if writing:
            assert kwargs['body'] == {'type': 'view', 'scope': 'anonymous', 'retainInheritedPermissions': True}
            return {'link': {'type': 'view', 'scope': 'anonymous', 'webUrl': 'https://1drv.ms/u/fixture'}}
        return {'id': item, 'file': {}, 'parentReference': {'driveId': parent}}

    monkeypatch.setattr(cloud, '_provider_share_request', request)
    args = {'drive_id': drive}, f'{owner}#{item}', False, 'FIXTURE', threading.Event()
    if allowed:
        assert cloud._onedrive_share(*args) == 'https://1drv.ms/u/fixture'
        assert requests[-1][0].endswith('/items/A123456789ABCDEF%21fixture/createLink')
        assert [writing for _, writing in requests] == [False, True]
    else:
        with pytest.raises(RuntimeError, match='Could not verify this item or account'):
            cloud._onedrive_share(*args)
        assert not any(writing for _, writing in requests)


def test_cloud_context_capabilities_files_folders_multiselect(tmp_path):
    app = QApplication.instance() or QApplication([])
    for kind, enabled in [('drive', True), ('onedrive', True), ('dropbox', True), ('iclouddrive', False)]:
        main, profile = main_fixture(tmp_path, kind)
        root = mount_path(tmp_path, profile['id'])
        for directory in (False, True):
            entry = Entry('item', root / 'item', directory,
                          provider_id='confirmed-id', provider_version=('confirmed-id', directory, 0, '', None))
            pane = SimpleNamespace(main=main, archive=None, selected=lambda: [entry])
            menu = QMenu()
            cloud.add_cloud_actions(menu, pane)
            submenu = menu.actions()[-1].menu()
            assert submenu.actions()[0].isEnabled() == enabled
            next(action for action in submenu.actions() if action.text() == 'Online-Pfad kopieren').trigger()
            assert app.clipboard().text() == '/item'
        pane.selected = lambda: [entry, Entry('other', root / 'other', False)]
        menu = QMenu()
        cloud.add_cloud_actions(menu, pane)
        actions = menu.actions()[-1].menu().actions()
        share = actions[0]
        assert not share.isEnabled()
        assert share.isVisible() == (os.name != 'nt' or not enabled)
        assert next(action for action in actions if action.text() == 'Online-Pfad kopieren').isEnabled()
        pane.archive = root / 'file.zip'
        menu = QMenu()
        cloud.add_cloud_actions(menu, pane)
        assert not menu.actions()
    app.clipboard().clear()
