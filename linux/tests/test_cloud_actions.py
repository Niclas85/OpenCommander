import sys
from pathlib import Path
from types import SimpleNamespace
import json
import threading
import pytest
from PySide6.QtWidgets import QApplication, QMenu
from opencommander import cloud_actions as cloud, cloud_trash
from opencommander.filesystem import Entry
from opencommander.online_ui import list_cloud, mount_path, private_config
from opencommander.operations import FileEngine, SafetyError


@pytest.mark.parametrize('status', [200, 302, 409, 412, 429, 503])
def test_onedrive_rename_sends_only_a_conditional_name_update_to_graph(monkeypatch, status):
    from opencommander import onedrive_batch_rename as graph

    calls = []

    class Response:
        def read(self, limit):
            assert limit == 131_073
            assert status == 200  # Redirect and error bodies are never consumed or logged.
            return b'{"id":"example","name":"New"}'

    class Connection:
        def __init__(self, host, timeout):
            assert host == 'graph.microsoft.com' and timeout == 12

        def request(self, method, path, *, body, headers):
            calls.append((method, path, json.loads(body), headers))

        def getresponse(self):
            response = Response()
            response.status = status
            return response

        def close(self):
            calls.append('closed')

    monkeypatch.setattr(graph.http.client, 'HTTPSConnection', Connection)
    args = ('graph.microsoft.com', 'test_access', 'drives/example/items/example')
    kwargs = dict(name='New', etag='"selected-version"')
    if status == 200:
        assert graph.request(*args, **kwargs) == {'id': 'example', 'name': 'New'}
    else:
        expected = graph.Rejected if status in (409, 412, 429) else SafetyError
        with pytest.raises(expected) as failure:
            graph.request(*args, **kwargs)
        assert 'test_access' not in str(failure.value)
    assert calls == [('PATCH', '/v1.0/drives/example/items/example', {'name': 'New'},
                      {'Authorization': 'Bearer test_access', 'Accept': 'application/json',
                       'Content-Type': 'application/json', 'If-Match': '"selected-version"'}), 'closed']


@pytest.mark.parametrize('status', [200, 302, 409, 422, 500])
def test_dropbox_rename_posts_ids_and_namespace_to_the_fixed_endpoint(monkeypatch, status):
    from opencommander import dropbox_batch_rename as dropbox

    calls = []

    class Response:
        def read(self, limit):
            assert limit == 8 * 1024 ** 2 + 1 and status == 200
            return b'{"metadata":{"id":"id:example","name":"New"}}'

    class Connection:
        def __init__(self, host, timeout):
            assert host == 'api.dropboxapi.com' and timeout == 12

        def request(self, method, path, *, body, headers):
            calls.append((method, path, json.loads(body), headers))

        def getresponse(self):
            response = Response()
            response.status = status
            return response

        def close(self):
            calls.append('closed')

    monkeypatch.setattr(dropbox.http.client, 'HTTPSConnection', Connection)
    data = dict(from_path='id:example', to_path='id:parent/New', autorename=False, allow_ownership_transfer=False)
    namespace = {'.tag': 'namespace_id', 'namespace_id': '42'}
    if status == 200:
        assert dropbox.request('test_access', 'files/move_v2', data, namespace)['metadata']['id'] == 'id:example'
    else:
        expected = dropbox.Rejected if status in (409, 422) else SafetyError
        with pytest.raises(expected) as failure:
            dropbox.request('test_access', 'files/move_v2', data, namespace)
        assert 'test_access' not in str(failure.value)
    assert calls == [('POST', '/2/files/move_v2', data,
                      {'Authorization': 'Bearer test_access', 'Accept': 'application/json', 'Content-Type': 'application/json',
                       'Dropbox-API-Path-Root': '{".tag":"namespace_id","namespace_id":"42"}'}), 'closed']


@pytest.mark.parametrize(('status', 'result'), [(200, 0), (200, 2004), (200, 5000), (302, None)])
def test_pcloud_only_routes_folder_rename_to_the_regional_provider(monkeypatch, status, result):
    from opencommander import pcloud_batch_rename as pcloud

    calls = []

    class Response:
        def read(self, limit):
            assert status == 200 and limit == 16 * 1024 ** 2 + 1
            return json.dumps(dict(result=result, metadata=dict(folderid=31))).encode()

    class Connection:
        def __init__(self, host, timeout):
            assert host == 'eapi.pcloud.com' and timeout == 15

        def request(self, method, path, *, headers):
            calls.append((method, path, headers))

        def getresponse(self):
            response = Response()
            response.status = status
            return response

        def close(self):
            calls.append('closed')

    monkeypatch.setattr(pcloud.http.client, 'HTTPSConnection', Connection)
    args = ('eapi.pcloud.com', 'fixture_bearer', 'renamefolder')
    kwargs = dict(folderid=31, tofolderid=21, toname='Neu & Büro')
    if result == 0:
        assert pcloud.request(*args, **kwargs)['metadata']['folderid'] == 31
    else:
        with pytest.raises(pcloud.Rejected if result == 2004 else SafetyError) as error:
            pcloud.request(*args, **kwargs)
        assert 'fixture_bearer' not in str(error.value)
    with pytest.raises(SafetyError):
        pcloud.request('eapi.pcloud.com', 'fixture_bearer', 'renamefile', **kwargs)
    assert calls == [('POST', '/renamefolder?folderid=31&tofolderid=21&toname=Neu+%26+B%C3%BCro',
                      {'Authorization': 'Bearer fixture_bearer', 'Accept': 'application/json'}), 'closed']


@pytest.mark.parametrize('status', [200, 302, 401, 409, 412, 429, 500])
def test_icloud_rename_uses_one_versioned_request_without_redirects(monkeypatch, status):
    from opencommander import icloud_batch_rename as icloud

    calls = []

    class Response:
        def read(self, limit):
            assert status == 200 and limit == 16 * 1024 ** 2 + 1
            return b'{"items":[{"status":"OK"}]}'

    class Connection:
        def __init__(self, host, timeout):
            assert host == 'p99-drivews.icloud.com' and timeout == 15

        def request(self, method, path, *, body, headers):
            calls.append((method, path, json.loads(body), headers))

        def getresponse(self):
            response = Response()
            response.status = status
            return response

        def close(self):
            calls.append('closed')

    monkeypatch.setattr(icloud.http.client, 'HTTPSConnection', Connection)
    host = icloud.session_host('https://p99-drivews.icloud.com:443/')
    cookie = icloud.cookies('X-APPLE-WEBAUTH-TOKEN=fixture_session===; locale=test; X-APPLE-PCS-DRIVE=fixture_drive')
    data = {'items': [dict(drivewsid='FILE::com.apple.CloudDocs::example', etag='selected-version', name='Neu & Büro')]}
    if status == 200:
        assert icloud.request(host, icloud.RENAME, cookie, data) == {'items': [{'status': 'OK'}]}
    else:
        with pytest.raises(icloud.Rejected if status in (401, 412, 429) else SafetyError) as error:
            icloud.request(host, icloud.RENAME, cookie, data)
        assert 'fixture_session' not in str(error.value)
        if status == 429:
            assert 'Too many requests. Please wait.' in str(error.value)
            assert 'Bitte warten.' in str(error.value)
        elif status == 401:
            assert str(error.value) == icloud.EXPIRED
    with pytest.raises(SafetyError):
        icloud.request(icloud.SETUP, icloud.RENAME, cookie, data)
    assert calls == [('POST', '/renameItems', data,
                      {'Cookie': 'X-APPLE-WEBAUTH-TOKEN=fixture_session===; X-APPLE-PCS-DRIVE=fixture_drive',
                       'Content-Type': 'application/json', 'Accept': 'application/json',
                       'Origin': 'https://www.icloud.com', 'Referer': 'https://www.icloud.com/',
                       'User-Agent': icloud.USER_AGENT}), 'closed']


@pytest.mark.parametrize('url', [
    'http://p99-drivews.icloud.com', 'https://p99-drivews.icloud.com.example.test',
    'https://test@p99-drivews.icloud.com', 'https://p99-drivews.icloud.com:444',
    'https://p99-drivews.icloud.com/internal?token=test',
])
def test_icloud_rejects_unexpected_session_endpoints(url):
    from opencommander import icloud_batch_rename as icloud

    with pytest.raises(SafetyError, match='iCloud session unavailable'):
        icloud.session_host(url)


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
    binary.write_text('#!/usr/bin/python3\n' + code)
    binary.chmod(0o700)
    monkeypatch.setattr(cloud.rclone_runtime, 'binary', lambda: str(binary))


def share_fixture(main, profile, monkeypatch, relative='folder/Grüße.txt', *, directory=False):
    config = private_config(main.state_dir)
    kind = profile['kind']
    config.write_text(f'[oc_test]\ntype = {kind}\ntoken = test-account\n')
    path = mount_path(main.state_dir, profile['id']) / relative
    row = dict(Name=path.name, Path=path.name, ID='original', Size=-1 if directory else 4,
               IsDir=directory, ModTime='2026-12-12T19:00:00Z')
    digest = cloud_trash.configuration_digest(config, 'oc_test:', kind)
    selection = Entry(path.name, path, directory, cloud_stamp=cloud_trash.selection_stamp(digest, row))
    monkeypatch.setattr(cloud.cloud_listing, 'query', lambda *args, **kwargs: [row.copy()])
    return config, row, selection


@pytest.mark.parametrize(('kind', 'host'), [('drive', 'drive.google.com'), ('onedrive', '1drv.ms'), ('dropbox', 'www.dropbox.com')])
@pytest.mark.parametrize('directory', [False, True], ids=['file', 'folder'])
@pytest.mark.parametrize('start_folder', ['', 'QA Gründer'], ids=['root', 'saved-start-folder'])
def test_share_link_command_and_unicode_path(tmp_path, monkeypatch, kind, host, directory, start_folder):
    main, profile = main_fixture(tmp_path, kind)
    if start_folder:
        profile['remote_directory'] = start_folder
    remote = 'oc_test:' + (start_folder + '/' if start_folder else '')
    relative = 'folder/Grüße' if directory else 'folder/Grüße.txt'
    with monkeypatch.context() as setup:
        _, row, selection = share_fixture(main, profile, setup, relative, directory=directory)
    monkeypatch.setenv('RCLONE_ONEDRIVE_LINK_TYPE', 'edit')
    fake_backend(tmp_path, monkeypatch, f'''import json, os, sys
assert not any(key.startswith('RCLONE_') for key in os.environ)
assert '--config' in sys.argv and '--ask-password=false' in sys.argv
assert ('--drive-skip-shortcuts' in sys.argv) == ({kind!r} == 'drive')
if 'lsjson' in sys.argv:
    assert sys.argv[-2:] == ['--', {remote + 'folder'!r}]
    print(json.dumps([{row!r}]))
    sys.exit(0)
assert 'link' in sys.argv
assert sys.argv[-2:] == ['--', {remote + relative!r}]
if {kind!r} == 'onedrive':
    assert sys.argv[sys.argv.index('--onedrive-link-type')+1] == 'view'
    assert sys.argv[sys.argv.index('--onedrive-link-scope')+1] == 'anonymous'
print('https://{host}/share/test')
''')
    assert cloud.share_link(main, profile, relative, selection, threading.Event()) == f'https://{host}/share/test'


def test_google_share_rejects_shortcut_omitted_by_verified_listing(tmp_path, monkeypatch):
    main, profile = main_fixture(tmp_path)
    _, _, selection = share_fixture(main, profile, monkeypatch, 'shortcut')
    monkeypatch.setattr(cloud.rclone_runtime, 'binary', lambda: 'fixture-rclone')

    def list_without_shortcuts(command, *_args, **_kwargs):
        assert '--drive-skip-shortcuts' in command
        return []

    monkeypatch.setattr(cloud.cloud_listing, 'query', list_without_shortcuts)
    monkeypatch.setattr(cloud.subprocess, 'Popen', lambda *args, **kwargs: pytest.fail('Unexpected share mutation'))
    with pytest.raises(SafetyError, match='refresh the view'):
        cloud.share_link(main, profile, 'shortcut', selection, threading.Event())


@pytest.mark.parametrize('output', ['http://drive.google.com/link', 'javascript:alert(1)', 'https://user:pass@drive.google.com/link',
                                    'https://drive.google.com:443/link', 'https://drive.google.com.example.org/link',
                                    'https://drive.google.com/\\link', 'https://drive.google.com/li\tnk', ''])
def test_share_link_rejects_invalid_output(tmp_path, monkeypatch, output):
    main, profile = main_fixture(tmp_path)
    _, _, selection = share_fixture(main, profile, monkeypatch, 'file')
    fake_backend(tmp_path, monkeypatch, f'print({output!r})\n')
    with pytest.raises(cloud.UnconfirmedShare, match='HTTPS') as result:
        cloud.share_link(main, profile, 'file', selection, threading.Event())
    assert 'may remain' in str(result.value)


@pytest.mark.parametrize('diagnostic, expected', [
    ('HTTP 401 Unauthorized', 'Erneut anmelden'),
    ('HTTP/2 429 Too Many Requests', 'Zu viele Anfragen'),
    ('503 Service Unavailable', cloud.LINK_MAY_REMAIN),
    ('Could not link file: 429', cloud.LINK_MAY_REMAIN),
    ('429 report.txt: connection reset', cloud.LINK_MAY_REMAIN),
    ('HTTP 401 Unauthorized: timed out', cloud.LINK_MAY_REMAIN),
])
def test_share_link_distinguishes_rejection_from_uncertain_result(tmp_path, monkeypatch, diagnostic, expected):
    main, profile = main_fixture(tmp_path)
    _, _, selection = share_fixture(main, profile, monkeypatch, 'file')
    fake_backend(tmp_path, monkeypatch,
                 f"import sys\nprint('PRIVATE_FIXTURE: {diagnostic}', file=sys.stderr)\nsys.exit(1)\n")
    with pytest.raises(RuntimeError) as caught:
        cloud.share_link(main, profile, 'file', selection, threading.Event())
    assert expected in str(caught.value)
    assert 'PRIVATE_FIXTURE' not in str(caught.value)
    assert (cloud.LINK_MAY_REMAIN in str(caught.value)) == (expected == cloud.LINK_MAY_REMAIN)


def test_share_link_redacts_provider_error_and_is_bounded(tmp_path, monkeypatch):
    main, profile = main_fixture(tmp_path)
    _, _, selection = share_fixture(main, profile, monkeypatch, 'file')
    fake_backend(tmp_path, monkeypatch, "import sys\nprint('PRIVATE_TOKEN_FIXTURE',file=sys.stderr)\nsys.exit(1)\n")
    with pytest.raises(cloud.UnconfirmedShare) as error:
        cloud.share_link(main, profile, 'file', selection, threading.Event())
    assert 'PRIVATE_TOKEN_FIXTURE' not in str(error.value)
    fake_backend(tmp_path, monkeypatch, 'import time\ntime.sleep(5)\n')
    with pytest.raises(RuntimeError, match='Timed out'):
        cloud.share_link(main, profile, 'file', selection, threading.Event(), timeout=.1)
    cancel = threading.Event()
    cancel.set()
    with pytest.raises(cloud.Cancelled, match='Cancelled'):
        cloud.share_link(main, profile, 'file', selection, cancel)


@pytest.mark.parametrize('relative', ['', '../outside', 'folder/../outside', '/outside'])
def test_share_link_rejects_root_or_outside_target(tmp_path, relative):
    main, profile = main_fixture(tmp_path)
    with pytest.raises(SafetyError):
        cloud.share_link(main, profile, relative, None, threading.Event())


@pytest.mark.parametrize('change', ['provider-id', 'version', 'duplicate', 'profile-removed', 'config-before', 'config-during', 'missing-proof'])
def test_share_link_checks_confirmed_selection_before_publication(tmp_path, monkeypatch, change):
    main, profile = main_fixture(tmp_path)
    config, row, entry = share_fixture(main, profile, monkeypatch, 'file')
    def fresh_rows(*args, **kwargs):
        current = row.copy()
        if change == 'provider-id':
            current['ID'] = 'replacement'
        elif change == 'version':
            current['ModTime'] = '2026-12-12T19:01:00Z'
        elif change == 'duplicate':
            return [current, dict(current, Name='FILE', Path='FILE', ID='different')]
        elif change == 'config-during':
            config.write_text('[oc_test]\ntype = drive\ntoken = different-account\n')
        return [current]
    monkeypatch.setattr(cloud.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud.cloud_listing, 'query', fresh_rows)
    monkeypatch.setattr(cloud.subprocess, 'Popen', lambda *args, **kwargs: pytest.fail('Unexpected share mutation'))
    if change == 'missing-proof':
        entry.cloud_stamp = None
    elif change == 'config-before':
        config.write_text('[oc_test]\ntype = drive\ntoken = different-account\n')
    elif change == 'profile-removed':
        main.online_profiles.clear()
    with pytest.raises(SafetyError, match='refresh the view'):
        cloud.share_link(main, profile, 'file', entry, threading.Event())


def test_cloud_context_capabilities_files_folders_multiselect(tmp_path):
    app = QApplication.instance() or QApplication([])
    for kind, enabled in [('drive', True), ('onedrive', True), ('dropbox', True), ('iclouddrive', False)]:
        main, profile = main_fixture(tmp_path, kind)
        main.language = 'en'
        root = mount_path(tmp_path, profile['id'])
        for directory in (False, True):
            entry = Entry('item', root / 'item', directory, cloud_stamp=('digest', 'id', directory, 4, '2026-12-12T19:00:00Z', {}, ''))
            pane = SimpleNamespace(main=main, archive=None, selected=lambda: [entry])
            menu = QMenu()
            cloud.add_cloud_actions(menu, pane)
            submenu = menu.actions()[-1].menu()
            assert submenu.parent() is menu
            assert submenu.actions()[0].isEnabled() == enabled
            submenu.actions()[1].trigger()
            assert app.clipboard().text() == '/item'
        entry.cloud_stamp = None
        menu = QMenu()
        cloud.add_cloud_actions(menu, pane)
        actions = menu.actions()[-1].menu().actions()
        if enabled:
            assert [action.text() for action in actions] == [
                'Copy online path', 'Manage sharing on provider website …',
            ]
            actions[0].trigger()
            assert app.clipboard().text() == '/item'
        else:
            assert not actions[0].isEnabled()
        entry.cloud_stamp = ('digest', 'id', True, -1, '', {}, '')
        menu = QMenu()
        cloud.add_cloud_actions(menu, pane)
        if enabled:
            actions = menu.actions()[-1].menu().actions()
            assert [action.text() for action in actions] == [
                'Copy online path', 'Manage sharing on provider website …',
            ]
        pane.selected = lambda: [entry, Entry('other', root / 'other', False)]
        menu = QMenu()
        cloud.add_cloud_actions(menu, pane)
        assert not menu.actions()[-1].menu().actions()[0].isEnabled()
        pane.archive = root / 'file.zip'
        menu = QMenu()
        cloud.add_cloud_actions(menu, pane)
        assert not menu.actions()
    app.clipboard().clear()


@pytest.mark.parametrize(('language', 'path_label', 'website_label'), [
    ('fr', 'Copier le chemin en ligne', 'Ouvrir le site du fournisseur'),
    ('ar', 'نسخ المسار على الإنترنت', 'فتح موقع مزوّد الخدمة'),
    ('zh-Hans', '复制在线路径', '打开服务提供商的网站'),
])
def test_cloud_context_localizes_path_and_website_actions(tmp_path, language, path_label, website_label):
    app = QApplication.instance() or QApplication([])
    main, profile = main_fixture(tmp_path, 'iclouddrive')
    main.language = language
    entry = Entry('item', mount_path(tmp_path, profile['id']) / 'item', False)
    pane = SimpleNamespace(main=main, archive=None, selected=lambda: [entry])
    menu = QMenu()
    cloud.add_cloud_actions(menu, pane)
    share, copy, website = menu.actions()[-1].menu().actions()
    assert not share.isEnabled()
    assert copy.text() == path_label
    assert website.text() == website_label
    assert share.toolTip() == website_label
    copy.trigger()
    assert app.clipboard().text() == '/item'
    app.clipboard().clear()


@pytest.mark.parametrize('mod_time', ['', '0001-01-01T00:00:00Z'])
def test_public_share_missing_version_stops_before_provider_access(tmp_path, monkeypatch, mod_time):
    main, profile = main_fixture(tmp_path)
    _, row, entry = share_fixture(main, profile, monkeypatch, 'folder', directory=True)
    row['ModTime'] = mod_time
    entry.cloud_stamp = cloud_trash.selection_stamp(entry.cloud_stamp[0], row)
    monkeypatch.setattr(cloud.rclone_runtime, 'binary', lambda: pytest.fail('Unexpected provider access'))
    with pytest.raises(SafetyError, match='refresh the view'):
        cloud.share_link(main, profile, 'folder', entry, threading.Event())


def trash_fixture(tmp_path, monkeypatch, kind):
    main, profile = main_fixture(tmp_path / 'state', kind)
    config = private_config(main.state_dir)
    config.write_text(f'[oc_test]\ntype = {kind}\nidentity = fixture\n'
                      'token = {"access_token":"fixture"}\n')
    root = mount_path(main.state_dir, profile['id']) / 'Ordner'
    file_name, folder_name = 'Grüße.txt', 'Pru\u0308fungen'
    rows = [dict(Name=name, Path=name, IsDir=directory, Size=-1 if directory else 4,
                 ModTime='2026-12-12T07:01:00Z', ID=id_)
            for name, directory, id_ in [(file_name, False, 'file-id'), (folder_name, True, 'folder-id')]]
    if kind == 'iclouddrive':
        from opencommander import icloud_batch_rename as apple
        rows[0]['ID'] = 'FILE::com.apple.CloudDocs::file'
        rows[1]['ID'] = 'FOLDER::com.apple.CloudDocs::folder#v2'

        def start(session, scope, check):
            assert scope['folder'] == 'Ordner'
            session.parent = apple.ROOT
            session.check = check

        def apple_listing(session, parent):
            return {row['ID'].partition('#')[0]: dict(
                id=row['ID'].partition('#')[0], parent=parent, name=apple.component(row['Name']),
                kind='FOLDER' if row['IsDir'] else 'FILE', modified=row['ModTime'],
                size=row['Size'], etag='v2' if row['IsDir'] else 'v1') for row in rows}

        def submit(session, path, data):
            assert path == '/moveItemsToTrash'
            item, = data['items']
            calls.append(item)
            return {'items': [dict(item, status='OK')]}

        monkeypatch.setattr(apple.Session, '__init__', start)
        monkeypatch.setattr(apple.Session, 'listing', apple_listing)
        monkeypatch.setattr(apple.Session, 'fetch', submit)
    listings = []
    def listing(command, cancel, deadline, *, environment, kind=None, recover_access=None):
        assert kind in (None, profile['kind'])
        assert recover_access is None or callable(recover_access)
        listings.append(command)
        assert command[-2:] == ['--', 'oc_test:Ordner']
        assert not any(key.startswith('RCLONE_') for key in environment)
        return [dict(row) for row in rows]
    monkeypatch.setenv('RCLONE_ONEDRIVE_HARD_DELETE', 'true')
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', listing)
    entries = list_cloud(main, profile, root, threading.Event())
    calls = []
    def run(command, **kwargs):
        calls.append(command)
        assert not any(key.startswith('RCLONE_') for key in kwargs['env'])
        assert kwargs['timeout'] == 30
        return SimpleNamespace(returncode=0)
    monkeypatch.setattr(cloud_trash.subprocess, 'run', run)
    return main, profile, config, entries, rows, listings, calls


@pytest.mark.parametrize('kind', list(cloud_trash.WEBSITES))
def test_provider_trash_sends_files_and_whole_folders_without_recovery_copy(tmp_path, monkeypatch, kind):
    main, profile, _, entries, _, listings, calls = trash_fixture(tmp_path, monkeypatch, kind)
    engine = FileEngine(main.state_dir)
    completed = cloud_trash.execute(main, profile, entries, engine)
    assert len(listings) == 4
    if kind == 'iclouddrive':
        assert len(calls) == 2
        for item, entry, version in zip(calls, entries, ('v1', 'v2')):
            identifier = entry.cloud_stamp[1].partition('#')[0]
            assert item == dict(drivewsid=identifier, clientId=identifier, etag=version)
    else:
        assert calls[0][-3:] == ['deletefile', '--', 'oc_test:Ordner/Grüße.txt']
        assert calls[1][-6:] == ['rc', '--loopback', '--', 'operations/purge', 'fs=oc_test:', 'remote=Ordner/Pru\u0308fungen']
    for command in calls:
        if kind == 'drive':
            assert '--drive-use-trash=true' in command
        if kind == 'onedrive':
            assert '--onedrive-hard-delete=false' in command
    assert completed['provider'] == kind
    assert [record['source'] for record in completed['records']] == [str(entry.path) for entry in entries]
    assert not any(record['snapshot'] for record in completed['records'])
    assert FileEngine(main.state_dir).history == [completed]
    assert not engine.can_undo
    with pytest.raises(SafetyError, match='provider trash'):
        engine.undo(completed['id'])
    assert not list(tmp_path.rglob('.OpenCommanderTrash-*'))


@pytest.mark.parametrize('change', ['account', 'duplicate', 'replacement', 'revision', 'missing'])
def test_provider_trash_refuses_ambiguous_changed_or_unverified_selection(tmp_path, monkeypatch, change):
    main, profile, config, entries, rows, _, calls = trash_fixture(tmp_path, monkeypatch, 'drive')
    engine = FileEngine(main.state_dir)
    if change == 'account':
        config.write_text(config.read_text().replace('fixture', 'different'))
    elif change == 'duplicate':
        rows.append(dict(rows[0], Name='GRÜSSE.TXT'))
    elif change == 'replacement':
        rows[1]['ID'] = 'replacement-id'
    elif change == 'revision':
        rows[0]['Hashes'] = {'md5': 'changed'}
    else:
        entries[0].cloud_stamp = None
    with pytest.raises(SafetyError, match='refresh the view'):
        cloud_trash.execute(main, profile, entries, engine)
    assert not calls and not engine.history


def test_provider_trash_requires_durable_plan_before_first_request(tmp_path, monkeypatch):
    from opencommander.operations import RecoveryStorageError

    main, profile, _, entries, _, _, calls = trash_fixture(tmp_path, monkeypatch, 'drive')
    engine = FileEngine(main.state_dir)
    save = engine.save

    def unavailable():
        if engine.history and engine.history[-1].get('trash_unconfirmed'):
            raise RecoveryStorageError()
        save()

    monkeypatch.setattr(engine, 'save', unavailable)
    with pytest.raises(RecoveryStorageError):
        cloud_trash.execute(main, profile, entries, engine)
    assert not calls and not engine.history and not FileEngine(main.state_dir).history


def test_trash_dialog_labels_in_every_desktop_language():
    from opencommander.i18n import desktop_locales, text
    for code, locale in desktop_locales().items():
        for key in ('provider_browser_failed', 'sync_open_online', 'sync_open_connections',
                    'sync_trash_reselect', 'history_trash_unconfirmed', 'share_copy',
                    'trash_browser_account', 'icloud_restore_items'):
            assert text(code, key) == locale['messages'][key] and text(code, key).strip()
        assert text(code, 'trash_browser_account').format(place='QA cloud').count('QA cloud') == 1


def test_provider_trash_preserves_place_label_after_rename(tmp_path, monkeypatch):
    from opencommander.history_ui import describe
    main, profile, _, entries, _, _, _ = trash_fixture(tmp_path, monkeypatch, 'iclouddrive')
    profile.update(name='QA Project B', username='not-for-history', token='not-for-history')
    cloud_trash.execute(main, profile, entries, FileEngine(main.state_dir))
    profile['name'] = 'QA New'
    operation, = FileEngine(main.state_dir).history
    assert operation['trash_place'] == 'QA Project B' and 'not-for-history' not in str(operation)
    assert Path(operation['trash_root']) == mount_path(main.state_dir, profile['id'])
    for lang, label in [('de', 'Zuletzt gelöscht'), ('en', 'Recently Deleted'), ('zh-Hans', '最近删除')]:
        details = describe(operation, lang)
        assert label in details and 'QA Project B' in details and 'QA New' not in details


@pytest.mark.parametrize('confirmed', [0, 1])
def test_provider_trash_persists_outstanding_names_before_dispatch(tmp_path, monkeypatch, confirmed):
    from opencommander.history_ui import describe
    main, profile, _, entries, _, _, _ = trash_fixture(tmp_path, monkeypatch, 'onedrive')
    engine = FileEngine(main.state_dir)
    earlier = engine.begin('copy')
    earlier['records'].append(dict(source='from', destination='to', kind='copy'))
    engine.finish(earlier)
    observations = []

    def respond(command, **kwargs):
        pending = FileEngine(main.state_dir).history[-1]
        observations.append((len(pending['records']), pending.get('trash_unconfirmed')))
        return SimpleNamespace(returncode=int(len(observations) > confirmed))

    monkeypatch.setattr(cloud_trash.subprocess, 'run', respond)
    with pytest.raises(SafetyError, match='not confirmed'):
        cloud_trash.execute(main, profile, entries, engine)
    names = [entry.name for entry in entries]
    assert observations == [(n, names[n:]) for n in range(confirmed + 1)]
    reopened = FileEngine(main.state_dir)
    assert len(reopened.history) == 2 and not reopened.can_undo
    pending = reopened.history[-1]
    assert pending['trash_unconfirmed'] == names[confirmed:]
    assert len(pending['records']) == confirmed
    assert all(name in describe(pending, 'en') for name in names)
    assert reopened.undo_target() == pending
    assert reopened.undo_target(earlier['id']) == earlier


def test_provider_trash_records_confirmed_items_when_second_request_fails(tmp_path, monkeypatch):
    main, profile, _, entries, _, _, calls = trash_fixture(tmp_path, monkeypatch, 'onedrive')
    engine = FileEngine(main.state_dir)
    actual = cloud_trash.subprocess.run
    def fail_second(command, **kwargs):
        result = actual(command, **kwargs)
        return result if len(calls) == 1 else SimpleNamespace(returncode=1)
    monkeypatch.setattr(cloud_trash.subprocess, 'run', fail_second)
    acknowledged = []
    with pytest.raises(SafetyError, match='1/2'):
        cloud_trash.execute(main, profile, entries, engine, acknowledged=acknowledged.append)
    assert len(calls) == 2
    assert acknowledged == [entries[0].path]
    [operation] = FileEngine(main.state_dir).history
    assert [row['source'] for row in operation['records']] == [str(entries[0].path)]
    assert 'not confirmed' in operation['error']
    from opencommander.history_ui import describe
    assert operation['trash_unconfirmed'] == [entries[1].name]
    for language, heading in [('de', 'Für diese Elemente fehlt die Bestätigung'),
                              ('en', 'No confirmation for these items')]:
        confirmed, pending = describe(operation, language).split(heading)
        assert entries[0].name in confirmed and entries[1].name not in confirmed
        assert entries[1].name in pending and 'OneDrive' in pending


@pytest.mark.parametrize(('field', 'value'), [('ID', 'replacement-id'), ('Hashes', {'sha1': 'changed'})])
def test_provider_trash_rechecks_remaining_item_after_first_acknowledgement(tmp_path, monkeypatch, field, value):
    main, profile, _, entries, rows, listings, calls = trash_fixture(tmp_path, monkeypatch, 'onedrive')
    actual = cloud_trash.subprocess.run

    def change_remaining_item(command, **kwargs):
        result = actual(command, **kwargs)
        rows[1][field] = value
        return result

    monkeypatch.setattr(cloud_trash.subprocess, 'run', change_remaining_item)
    with pytest.raises(SafetyError, match='1/2.*refresh the view'):
        cloud_trash.execute(main, profile, entries, FileEngine(main.state_dir))
    assert len(listings) == 4 and len(calls) == 1
    [operation] = FileEngine(main.state_dir).history
    assert [row['source'] for row in operation['records']] == [str(entries[0].path)]


@pytest.mark.parametrize('kind', list(cloud_trash.WEBSITES))
def test_provider_trash_restored_items_return_after_confirmed_absence(tmp_path, monkeypatch, kind):
    main, profile, _, entries, rows, _, calls = trash_fixture(tmp_path, monkeypatch, kind)
    folder = entries[0].path.parent
    originals = rows.copy()
    engine = FileEngine(main.state_dir)
    cloud_trash.execute(main, profile, entries, engine)
    main.cloud_listings.invalidate()

    def visible():
        return [entry.name for entry in list_cloud(main, profile, folder, threading.Event())]

    # Initial provider lag must not make removed objects flash back into view.
    assert visible() == []
    rows.pop(0)
    assert visible() == []
    rows[:] = originals
    assert visible() == [entries[0].name]
    rows.clear()
    assert visible() == []
    rows[:] = originals
    assert visible() == [entry.name for entry in entries]
    assert len(calls) == 2
    assert len(engine.history) == 1 and not engine.can_undo


def test_provider_trash_suppresses_stale_listing_but_keeps_replacement(tmp_path, monkeypatch):
    main, profile, _, entries, rows, _, _ = trash_fixture(tmp_path, monkeypatch, 'onedrive')
    cloud_trash.execute(main, profile, entries[:1], FileEngine(main.state_dir))
    main.cloud_listings.invalidate()
    root = entries[0].path.parent
    assert [row.name for row in list_cloud(main, profile, root, threading.Event())] == [rows[1]['Name']]
    rows[0]['ID'] = 'replacement'
    main.cloud_listings.invalidate()
    assert [row.name for row in list_cloud(main, profile, root, threading.Event())] == [row['Name'] for row in rows]


@pytest.mark.parametrize('code, expected', [
    ('accessDenied', 'Zugriff verweigert'),
    ('activityLimitReached', 'Zu viele Anfragen'),
    ('serviceNotAvailable', None),
    ('unknownError: Failed to link: accessDenied', None),
])
def test_onedrive_share_rejection_uses_only_final_graph_code(code, expected):
    diagnostic = f'2026/12/23 07:11:16 NOTICE: Failed to link: {code}: PRIVATE_FIXTURE'.encode()
    result = cloud.share_rejection(diagnostic, 'de', kind='onedrive')
    if expected:
        assert expected in result and 'PRIVATE_FIXTURE' not in result
    else:
        assert result is None
    assert cloud.share_rejection(diagnostic, 'de', kind='dropbox') is None
    assert cloud.share_rejection(diagnostic + b'\nconnection reset', 'de', kind='onedrive') is None


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux rclone mount')
@pytest.mark.parametrize('kind', ['onedrive', 'dropbox'])
@pytest.mark.parametrize('state', ['pending-child', 'pending-file', 'unconfirmed', 'offline', 'clean',
                                   'placeholder', 'read-only', 'changed', 'pending-later'])
def test_linux_sync_trash_checks_whole_batch_and_each_upload(tmp_path, monkeypatch, kind, state):
    from opencommander import external_cloud, cloud_verify

    main, profile, config, entries, _, _, calls = trash_fixture(tmp_path, monkeypatch, kind)
    root = mount_path(main.state_dir, profile['id'])
    profile.update(external=True, mount_root=str(root), remote_base='oc_test:', config_path=str(config),
                   readback=True, trash_writable=state != 'read-only')
    main.online_profiles = []
    main.external_cloud_profiles = [profile]
    monkeypatch.setattr(external_cloud, 'discover', lambda: [] if state == 'changed' else [profile])
    meta, data = tmp_path / 'metadata', tmp_path / 'data'
    meta.mkdir()
    data.mkdir()
    def cached(entry, suffix, dirty):
        path = entry.path.relative_to(root) / suffix
        for base in (meta, data):
            (base / path).parent.mkdir(parents=True, exist_ok=True)
        (data / path).write_bytes(b'test')
        if state != 'unconfirmed':
            (meta / path).write_text(json.dumps(dict(Dirty=dirty, Size=4)))
    if state != 'placeholder':
        cached(entries[0], '', state == 'pending-file')
        cached(entries[1], 'sub/folder/inside.txt', state == 'pending-child')
    def cache(path, remote, *, sync):
        assert path == root and remote == profile['remote_base'] and sync
        if state == 'pending-later' and calls:
            cached(entries[1], 'sub/folder/inside.txt', True)
        return None if state == 'offline' else (meta, data)
    monkeypatch.setattr(cloud_verify, 'cache_paths', cache)
    engine = FileEngine(main.state_dir)
    if state in ('placeholder', 'clean'):
        operation = cloud_trash.execute(main, profile, entries, engine)
        assert len(calls) == len(operation['records']) == 2
        assert all(not row['backup'] for row in operation['records'])
    else:
        with pytest.raises(SafetyError, match='Upload|Sync-Ordner'):
            cloud_trash.execute(main, profile, entries, engine)
        assert len(calls) == (1 if state == 'pending-later' else 0)
        if calls:
            assert engine.history[-1]['trash_unconfirmed'] == [entries[1].name]
        else:
            assert not engine.history


@pytest.mark.skipif(sys.platform != 'linux', reason='GNOME virtual mounts')
@pytest.mark.parametrize('share,provider', [
    ('dav:host=ewebdav.pcloud.com,ssl=true', 'pcloud'),
    ('dav:ssl=true,host=WEBDAV.PCLOUD.COM', 'pcloud'),
    ('google-drive:host=example.invalid', 'drive'),
    ('onedrive:host=example.invalid', 'onedrive'),
    ('dav:host=example.invalid,ssl=true', None),
    ('smb-share:server=nas,share=qa', None),
])
def test_linux_unreported_gvfs_provider_uses_online_route(tmp_path, monkeypatch, share, provider):
    from opencommander import filesystem, pcloud_batch_rename
    root = tmp_path / 'gvfs'
    mount = SimpleNamespace(root=str(root), filesystem='fuse.gvfsd-fuse')
    monkeypatch.setattr(filesystem, 'linux_mounts', lambda: [mount])
    main = SimpleNamespace(online_profiles=[], integration_locations=[])
    path = root / share / 'QA' / 'example.txt'
    entry = Entry(path.name, path, False)
    assert cloud_trash.gvfs_provider_kind(path) == provider
    assert cloud_trash.needs_provider_trash(main, entry) == bool(provider)
    assert cloud_trash.preview_trash_key(main, entry) == ('provider_trash' if provider else 'trash')
    assert pcloud_batch_rename.is_pcloud_path(main, path) == (provider == 'pcloud')


@pytest.mark.parametrize('outcome', ['changed', 'conflict', 'wrong_id', 'unknown'])
def test_icloud_conditional_trash_does_not_retry_or_confirm_a_new_version(tmp_path, monkeypatch, outcome):
    from opencommander import icloud_batch_rename as apple
    main, profile, _, entries, _, _, calls = trash_fixture(tmp_path, monkeypatch, 'iclouddrive')
    submit = apple.Session.fetch
    original = apple.Session.item

    def current(session, identifier):
        row = original(session, identifier)
        if outcome == 'changed' and calls:
            row['etag'] = 'new'
        return row

    def reply(session, path, data):
        response = submit(session, path, data)
        if len(calls) == 1:
            return response
        if outcome == 'conflict':
            return {'items': [dict(calls[-1], status='ETAG_CONFLICT', etag='new')]}
        if outcome == 'wrong_id':
            return {'items': [dict(calls[-1], status='OK', drivewsid='other')]}
        return {}

    monkeypatch.setattr(apple.Session, 'item', current)
    monkeypatch.setattr(apple.Session, 'fetch', reply)
    acknowledged = []
    with pytest.raises(SafetyError, match='1/2'):
        cloud_trash.execute(main, profile, entries, FileEngine(main.state_dir), acknowledged=acknowledged.append)
    assert len(calls) == (1 if outcome == 'changed' else 2)
    assert all(item['etag'] != 'new' for item in calls)
    assert len(acknowledged) == 1
    operation, = FileEngine(main.state_dir).history
    assert [record['source'] for record in operation['records']] == [str(entries[0].path)]


@pytest.mark.parametrize('state', ['unchanged', 'before', 'during', 'unavailable'])
def test_icloud_read_uses_revision_from_pane(tmp_path, monkeypatch, state):
    from dataclasses import replace
    from opencommander import cloud_read, icloud_batch_rename as apple

    main, profile, _, entries, _, _, calls = trash_fixture(tmp_path, monkeypatch, 'iclouddrive')
    entry = replace(entries[0], icloud_revision='' if state == 'unavailable' else 'v1')
    if state == 'unavailable':
        with pytest.raises(SafetyError):
            cloud_read.listed_version(main, profile, entry)
        return
    version = cloud_read.listed_version(main, profile, entry)
    assert version['icloud_revision'] == 'v1'
    listing = apple.Session.listing
    reads = []

    def snapshot(session, parent):
        rows = listing(session, parent)
        if state == 'before' or (state == 'during' and reads):
            rows[entry.cloud_stamp[1]]['etag'] = 'v2'
        return rows

    def read(args, target, size, *args_, **kwargs):
        reads.append(size)
        target.write_bytes(b'data')

    monkeypatch.setattr(apple.Session, 'listing', snapshot)
    monkeypatch.setattr(apple.Session, 'check_session', lambda session: session.check())
    monkeypatch.setattr(cloud_read, 'read_bounded', read)
    target = tmp_path / 'private-copy'
    if state == 'unchanged':
        assert cloud_read.download(version, target, threading.Event()).read_bytes() == b'data'
    else:
        with pytest.raises(SafetyError):
            cloud_read.download(version, target, threading.Event())
    assert reads == ([] if state == 'before' else [4])
    assert not calls


@pytest.mark.parametrize('state', ['unchanged', 'changed', 'unavailable', 'cancelled'])
def test_icloud_pane_revision_survives_until_trash(tmp_path, monkeypatch, state):
    from opencommander import icloud_batch_rename as apple
    from opencommander.operations import Cancelled

    main, profile, config, entries, _, _, calls = trash_fixture(tmp_path, monkeypatch, 'iclouddrive')
    directory = entries[0].path.parent
    original = apple.Session.listing
    snapshots = []

    def snapshot(session, parent):
        snapshots.append(parent)
        if len(snapshots) == 1 and state == 'unavailable':
            raise SafetyError('temporary failure')
        rows = original(session, parent)
        if len(snapshots) > 1 and state == 'changed':
            rows[entries[0].cloud_stamp[1]]['etag'] = 'later'
        return rows

    monkeypatch.setattr(apple.Session, 'listing', snapshot)
    monkeypatch.setattr(apple.Session, 'section', lambda _: cloud_trash.configuration_section(
        config, 'oc_test:', 'iclouddrive'))
    monkeypatch.setattr(apple.Session, 'check_session', lambda _: None)
    cancel = threading.Event()
    if state == 'cancelled':
        cancel.set()
        with pytest.raises(Cancelled):
            apple.capture_versions(main, profile, directory, entries, cancel)
        assert not snapshots
        return
    visible = apple.capture_versions(main, profile, directory, entries, cancel)
    assert len(snapshots) == 1
    assert visible[0].icloud_revision == ('' if state == 'unavailable' else 'v1')
    assert visible[0].thumbnail_revision == visible[0].icloud_revision
    assert visible[1] is entries[1]
    assert entries[0].icloud_revision is None
    engine = FileEngine(main.state_dir)
    if state == 'unchanged':
        cloud_trash.execute(main, profile, visible, engine)
        assert [item['etag'] for item in calls] == ['v1', 'v2']
    else:
        with pytest.raises(SafetyError):
            cloud_trash.execute(main, profile, visible, engine)
        assert not calls and not engine.history
