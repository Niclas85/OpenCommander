from pathlib import Path
import os
import json
import zipfile
from threading import Event
from types import SimpleNamespace

import pytest

from opencommander.filesystem import Entry, cloud_locations
from opencommander import properties_ui


def test_unknown_values_not_false_or_zero_and_directory_size():
    text = properties_ui.format_properties(dict(name='NAS', path='/nas', directory=True, size=0))
    assert 'Ordnerinhalt nicht rekursiv berechnet' in text
    assert 'Schreiben erlaubt: Nicht vom Dateisystem gemeldet' in text
    assert '0 Bytes' not in text
    assert '1970' not in text


@pytest.mark.parametrize(('kind', 'german'), [
    ('file', 'Datei'),
    ('regular', 'Datei'),
    ('directory', 'Ordner'),
    ('symbolic-link', 'Symbolischer Link'),
    ('ZIP file', 'ZIP-Datei'),
    ('ZIP directory', 'ZIP-Ordner'),
    ('custom provider type', 'custom provider type'),
])
def test_file_type_is_localized_without_replacing_custom_provider_types(kind, german):
    metadata = {'type': kind, 'content_type': 'text/plain'}
    assert f'Typ: {german}' in properties_ui.format_properties(metadata, de=True).splitlines()
    assert f'Type: {kind}' in properties_ui.format_properties(metadata, de=False).splitlines()
    assert 'Dateiformat: text/plain' in properties_ui.format_properties(metadata, de=True).splitlines()


def test_fresh_properties_not_cached_size(monkeypatch, tmp_path):
    entry = Entry('a.txt', tmp_path / 'a.txt', False, size=1)
    calls = []
    def invoke(action, path):
        calls.append((action, path))
        return dict(name='a.txt', size=999)
    monkeypatch.setattr(properties_ui, 'invoke', invoke)
    assert properties_ui.properties(entry)['size'] == 999
    assert calls == [('properties', str(entry.path))]


@pytest.mark.skipif(os.name != 'nt', reason='Direct cloud properties on Windows')
@pytest.mark.parametrize('kind', ['onedrive', 'dropbox', 'drive'])
def test_direct_cloud_properties_accept_fresh_metadata_and_reject_a_replacement(tmp_path, monkeypatch, kind):
    from opencommander import cloud_trash, online_ui
    from opencommander.operations import SafetyError

    profile = dict(id='oc_fixture', kind=kind)
    main = SimpleNamespace(state_dir=tmp_path, online_profiles=[profile])
    config = online_ui.private_config_path(tmp_path)
    config.parent.mkdir()
    config.write_text(f'[oc_fixture]\ntype = {kind}\n', encoding='utf-8')
    previous = dict(ID='old-item', Name='example.txt', Path='example.txt', IsDir=False,
                    Size=30, ModTime='2026-12-10T09:00:00Z')
    path = online_ui.mount_path(tmp_path, profile['id']) / previous['Name']
    entry = Entry(previous['Name'], path, False, size=30, provider_id='old-item',
                  provider_version=cloud_trash.version(previous))
    updated = dict(previous, Size=99, ModTime='2026-12-11T10:00:00Z')
    if kind == 'drive':
        updated['Metadata'] = {'content-type': 'application/pdf'}
    responses = [[updated], [dict(updated, ID='replacement', Size=222)]]
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'test-provider')
    monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *_: responses.pop(0))
    monkeypatch.setattr(properties_ui, 'properties', lambda *_: pytest.fail('Mount metadata was read'))
    result = properties_ui.display_properties(main, entry, Event())
    assert result['name'] == entry.name and result['path'] == str(path)
    assert result['size'] == 99 and result['modified'] == 1796983200
    assert result['content_type'] == ('application/pdf' if kind == 'drive' else 'text/plain')
    assert 'Eigentümer: Nicht vom Anbieter gemeldet' in properties_ui.format_properties(result)
    with pytest.raises(SafetyError, match='Cloud item or connection changed'):
        properties_ui.display_properties(main, entry, Event())


@pytest.mark.skipif(os.name != 'nt', reason='Direct OneDrive properties on Windows')
def test_direct_onedrive_size_checks_selection_after_counting(tmp_path, monkeypatch):
    from opencommander import cloud_listing, cloud_trash, online_ui
    from opencommander.operations import SafetyError

    profile = dict(id='oc_fixture', kind='onedrive')
    main = SimpleNamespace(state_dir=tmp_path, online_profiles=[profile])
    config = online_ui.private_config_path(tmp_path)
    config.parent.mkdir()
    config.write_text('[oc_fixture]\ntype = onedrive\n', encoding='utf-8')
    folder = dict(ID='original', Name='folder', Path='folder', IsDir=True, Size=-1)
    path = online_ui.mount_path(tmp_path, profile['id']) / folder['Name']
    entry = Entry(folder['Name'], path, True, provider_id='original',
                  provider_version=cloud_trash.version(folder))
    replies = [[folder], [folder], [folder], [dict(folder, ID='replacement')]]
    commands = []

    def count_query(command, cancel, deadline, **kwargs):
        commands.append(command)
        return [dict(Name='first', IsDir=False, Size=187), dict(Name='second', IsDir=False, Size=368)]

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'test-provider')
    monkeypatch.setattr(cloud_trash, '_parent_rows', lambda *_, **__: replies.pop(0))
    monkeypatch.setattr(cloud_listing, 'query', count_query)
    result = properties_ui.selected_directory_size(main, entry, Event(), None)
    assert result == dict(bytes=555, files=2, directories=0, errors=0, complete=True)
    assert commands[0][-1] == 'oc_fixture:folder'
    assert '--drive-skip-shortcuts' not in commands[0]
    with pytest.raises(SafetyError, match='Cloud item or connection changed'):
        properties_ui.selected_directory_size(main, entry, Event(), None)
    assert len(commands) == 2 and not replies


@pytest.mark.skipif(os.name != 'nt', reason='Windows cloud mount owner SID is synthetic')
def test_cloud_mount_omits_synthetic_owner_but_local_owner_is_preserved(monkeypatch, tmp_path):
    from opencommander import online_ui

    profile = {'id': 'oc_fixture', 'kind': 'dropbox'}
    main = SimpleNamespace(state_dir=tmp_path, online_profiles=[profile])
    mount = online_ui.mount_path(tmp_path, profile['id'])
    monkeypatch.setattr(properties_ui, 'properties', lambda _: dict(owner='Windows user', size=42))
    cloud_entry = Entry('fixture.txt', mount / 'fixture.txt', False)
    local_entry = Entry('fixture.txt', tmp_path / 'fixture.txt', False)
    assert properties_ui.display_properties(main, cloud_entry, Event()) == {'size': 42}
    assert properties_ui.display_properties(main, local_entry, Event()) == {'owner': 'Windows user', 'size': 42}


def test_local_properties_without_gvfs(monkeypatch, tmp_path):
    path = tmp_path / 'a.txt'
    path.write_text('abc')
    def unavailable(*args):
        raise RuntimeError('No gi')
    monkeypatch.setattr(properties_ui, 'invoke', unavailable)
    result = properties_ui.properties(Entry(path.name, path, False, size=99))
    assert result['size'] == 3
    if os.name == 'nt':
        assert result['created'] is not None
    else:
        assert result['created'] is None


@pytest.mark.skipif(os.name != 'nt', reason='Native Windows properties')
@pytest.mark.parametrize('replacement', ['file', 'directory', None])
def test_windows_properties_preserve_original_after_path_changes(tmp_path, monkeypatch, replacement):
    import shutil
    from opencommander.windows_native import properties

    path = tmp_path / 'original.txt'
    path.write_bytes(b'original content')
    original = properties(path)
    assert original['filesystem_size'] > 0
    disk_usage = shutil.disk_usage
    moved = tmp_path / 'moved.txt'

    def change_path(probe_path):
        assert probe_path == path
        path.rename(moved)
        if replacement == 'file':
            path.write_bytes(b'replacement content with a different size')
        elif replacement == 'directory':
            path.mkdir()
        return disk_usage(probe_path)

    with monkeypatch.context() as patch:
        patch.setattr(shutil, 'disk_usage', change_path)
        result = properties(path)
    for key in ('size', 'created', 'modified', 'type', 'content_type'):
        assert result[key] == original[key]
    assert result.get('owner') is None
    assert 'filesystem_size' not in result and 'filesystem_free' not in result
    if replacement == 'file':
        path.unlink()
    elif replacement == 'directory':
        folder = properties(path)
        assert folder['directory'] and folder['type'] == 'directory'
        assert folder['content_type'] is None
        path.rmdir()
    moved.rename(path)
    restored = properties(path)
    assert restored['size'] == original['size']
    assert restored['filesystem_size'] == original['filesystem_size']


@pytest.mark.skipif(os.name != 'nt', reason='Native Windows properties')
def test_winfsp_folder_identity_uses_creation_time_instead_of_unstable_index(tmp_path, monkeypatch):
    import stat
    from types import SimpleNamespace
    import win32api
    import win32file
    from opencommander.windows_native import folder_identity

    monkeypatch.setattr(win32file, 'GetVolumePathName', lambda path: str(tmp_path))
    monkeypatch.setattr(win32api, 'GetVolumeInformation', lambda volume: ('', 0, 255, 0, 'FUSE-rclone'))
    info = SimpleNamespace(st_mode=stat.S_IFDIR, st_ino=5, st_dev=42, st_file_attributes=0, st_birthtime_ns=11)
    original = folder_identity(tmp_path, info)
    info.st_ino = 8
    assert folder_identity(tmp_path, info) == original
    info.st_birthtime_ns = 12
    assert folder_identity(tmp_path, info) != original


@pytest.mark.skipif(os.name != 'nt', reason='Native Windows properties')
@pytest.mark.parametrize(('language', 'expected'), [
    ('en', 'The folder was replaced. Reopen its properties.'),
    ('de', 'Der Ordner wurde ausgetauscht. Eigenschaften erneut öffnen.'),
    (None, 'Der Ordner wurde ausgetauscht. Eigenschaften erneut öffnen. / The folder was replaced. Reopen its properties.'),
])
def test_windows_directory_size_uses_request_language_for_replacement(tmp_path, language, expected):
    from opencommander.windows_native import dispatch

    request = {'path': str(tmp_path), 'folder_identity': [-1]}
    if language is not None:
        request['language'] = language
    with pytest.raises(RuntimeError) as error:
        dispatch('directory-size', request)
    assert str(error.value) == expected


def test_archive_properties_use_member_not_container(tmp_path):
    path = tmp_path / 'test.zip'
    with zipfile.ZipFile(path, 'w') as archive:
        archive.writestr('folder/a.txt', 'hello')
    result = properties_ui.properties(Entry('a.txt', path, False, member='folder/a.txt'))
    assert result['size'] == 5
    assert result['path'].endswith('!/folder/a.txt')


def test_cloud_locations_include_icloud_and_custom_dropbox(tmp_path, monkeypatch):
    for name in ('Google Drive', 'OneDrive', 'iCloud Drive', 'Company Dropbox'):
        (tmp_path / name).mkdir()
    if os.name == 'nt':
        local_app_data = tmp_path / 'AppData' / 'Local'
        monkeypatch.setenv('LOCALAPPDATA', str(local_app_data))
        monkeypatch.setenv('OneDrive', str(tmp_path / 'OneDrive'))
        monkeypatch.setenv('OneDriveConsumer', str(tmp_path / 'OneDrive'))
        monkeypatch.delenv('OneDriveCommercial', raising=False)
        dropbox = local_app_data / 'Dropbox'
    else:
        dropbox = tmp_path / '.dropbox'
    dropbox.mkdir(parents=True)
    (dropbox / 'info.json').write_text(
        json.dumps({'personal': {'path': str(tmp_path / 'Company Dropbox')}}), encoding='utf-8')
    locations = cloud_locations(tmp_path)
    assert len(locations) == 4
    assert set(locations) == {tmp_path / name for name in ('Google Drive', 'OneDrive', 'iCloud Drive', 'Company Dropbox')}


def test_invalid_provider_timestamp_is_unknown():
    text = properties_ui.format_properties(dict(name='NAS', path='/nas', modified=2**64-1))
    assert 'Geändert: Nicht vom Dateisystem gemeldet' in text


def test_properties_shows_valid_dates_before_the_unix_epoch():
    text = properties_ui.format_properties(
        dict(name='File', created=-121045, modified=0), de=False,
    )
    created = next(line for line in text.splitlines() if line.startswith('Created: '))
    assert '.12.1969 ' in created
    assert 'Modified: Not reported by filesystem' in text.splitlines()
