from pathlib import Path
from types import SimpleNamespace
import threading
import pytest
from PySide6.QtWidgets import QApplication, QMenu
from opencommander import cloud_actions as cloud, cloud_trash
from opencommander.filesystem import Entry
from opencommander.online_ui import list_cloud, mount_path, private_config
from opencommander.operations import FileEngine, SafetyError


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


@pytest.mark.parametrize('output', ['http://example.org/link', 'javascript:alert(1)', 'https://user:pass@example.org/link', ''])
def test_share_link_rejects_invalid_output(tmp_path, monkeypatch, output):
    main, profile = main_fixture(tmp_path)
    fake_backend(tmp_path, monkeypatch, f'print({output!r})\n')
    with pytest.raises(RuntimeError, match='HTTPS'):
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


@pytest.mark.parametrize('relative', ['', '../outside', 'folder/../outside', '/outside'])
def test_share_link_rejects_root_or_outside_target(tmp_path, relative):
    main, profile = main_fixture(tmp_path)
    with pytest.raises(ValueError):
        cloud.share_link(main, profile, relative, threading.Event())


def test_cloud_context_capabilities_files_folders_multiselect(tmp_path):
    app = QApplication.instance() or QApplication([])
    for kind, enabled in [('drive', True), ('onedrive', True), ('dropbox', True), ('iclouddrive', False)]:
        main, profile = main_fixture(tmp_path, kind)
        root = mount_path(tmp_path, profile['id'])
        for directory in (False, True):
            entry = Entry('item', root / 'item', directory)
            pane = SimpleNamespace(main=main, archive=None, selected=lambda: [entry])
            menu = QMenu()
            cloud.add_cloud_actions(menu, pane)
            submenu = menu.actions()[-1].menu()
            assert submenu.actions()[0].isEnabled() == enabled
            submenu.actions()[1].trigger()
            assert app.clipboard().text() == '/item'
        pane.selected = lambda: [entry, Entry('other', root / 'other', False)]
        menu = QMenu()
        cloud.add_cloud_actions(menu, pane)
        assert not menu.actions()[-1].menu().actions()[0].isEnabled()
        pane.archive = root / 'file.zip'
        menu = QMenu()
        cloud.add_cloud_actions(menu, pane)
        assert not menu.actions()
    app.clipboard().clear()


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
    listings = []
    def listing(command, cancel, deadline, *, environment):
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
    assert len(listings) == 2
    assert calls[0][-3:] == ['deletefile', '--', 'oc_test:Ordner/Grüße.txt']
    folder = 'Prüfungen' if kind == 'iclouddrive' else 'Pru\u0308fungen'
    assert calls[1][-6:] == ['rc', '--loopback', '--', 'operations/purge', 'fs=oc_test:', 'remote=Ordner/' + folder]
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


def test_provider_trash_records_confirmed_items_when_second_request_fails(tmp_path, monkeypatch):
    main, profile, _, entries, _, _, calls = trash_fixture(tmp_path, monkeypatch, 'onedrive')
    engine = FileEngine(main.state_dir)
    actual = cloud_trash.subprocess.run
    def fail_second(command, **kwargs):
        result = actual(command, **kwargs)
        return result if len(calls) == 1 else SimpleNamespace(returncode=1)
    monkeypatch.setattr(cloud_trash.subprocess, 'run', fail_second)
    with pytest.raises(SafetyError, match='1/2'):
        cloud_trash.execute(main, profile, entries, engine)
    assert len(calls) == 2
    [operation] = FileEngine(main.state_dir).history
    assert [row['source'] for row in operation['records']] == [str(entries[0].path)]
    assert 'not confirmed' in operation['error']


def test_provider_trash_suppresses_stale_listing_but_keeps_replacement(tmp_path, monkeypatch):
    main, profile, _, entries, rows, _, _ = trash_fixture(tmp_path, monkeypatch, 'onedrive')
    cloud_trash.execute(main, profile, entries[:1], FileEngine(main.state_dir))
    main.cloud_listings.invalidate()
    root = entries[0].path.parent
    assert [row.name for row in list_cloud(main, profile, root, threading.Event())] == [rows[1]['Name']]
    rows[0]['ID'] = 'replacement'
    main.cloud_listings.invalidate()
    assert [row.name for row in list_cloud(main, profile, root, threading.Event())] == [row['Name'] for row in rows]
