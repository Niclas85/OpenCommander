from pathlib import Path
import os
import stat
import sys
import json
import threading
import zipfile
import pytest
from opencommander.filesystem import Entry, archive_listing, cloud_locations
from opencommander.operations import SafetyError
from opencommander import cloud_listing, cloud_trash, path_probe, properties_ui


def test_unknown_values_not_false_or_zero_and_directory_size():
    text = properties_ui.format_properties(dict(name='NAS', path='/nas', directory=True, size=0))
    assert 'Ordnerinhalt nicht rekursiv berechnet' in text
    assert 'Schreiben erlaubt: Nicht vom Dateisystem gemeldet' in text
    assert '0 Bytes' not in text
    assert '1970' not in text


@pytest.mark.parametrize(('language', 'modified', 'content_type', 'permissions'), [
    ('fr', 'Modifié', 'Type de contenu', 'Autorisations'),
    ('ar', 'تاريخ التعديل', 'نوع المحتوى', 'الأذونات'),
    ('zh-Hans', '修改时间', '内容类型', '权限'),
])
def test_metadata_fields_are_localized_without_replacing_values(language, modified, content_type, permissions):
    data = dict(name='QA Français 中文.txt', path='/QA Français 中文.txt', size=42,
                directory=False, type='regular', content_type='text/plain', modified=1)
    local = properties_ui.format_properties(data, False, language=language)
    assert f'{content_type}: text/plain' in local
    assert f'{modified}: ' in local and '42 B' in local
    assert data['path'] in local
    cloud = properties_ui.format_properties(dict(data, provider='iCloud Drive'), False, language=language)
    assert f'{permissions}: ' in cloud and 'iCloud Drive' in cloud
    assert 'Not reported by provider' not in cloud


def test_fresh_properties_not_cached_size(monkeypatch, tmp_path):
    entry = Entry('a.txt', tmp_path / 'a.txt', False, size=1)
    calls = []
    def invoke(action, path):
        calls.append((action, path))
        return dict(name='a.txt', size=999)
    monkeypatch.setattr(properties_ui, 'invoke', invoke)
    assert properties_ui.properties(entry)['size'] == 999
    assert calls == [('properties', str(entry.path))]


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux without GIO')
@pytest.mark.parametrize('change', ['unchanged', 'folder', 'disconnected'])
def test_fallback_properties_bind_access_to_original_file(tmp_path, monkeypatch, change):
    from types import SimpleNamespace

    path = tmp_path / 'qa.txt'
    saved = tmp_path / 'saved.txt'
    content = b'original metadata'
    path.write_bytes(content)
    original = path.stat()
    calls = []

    def unavailable(*args):
        raise RuntimeError('GIO unavailable')

    def access(target, flag, **kwargs):
        assert target == path
        if change != 'unchanged' and not calls:
            path.rename(saved)
            if change == 'folder':
                path.mkdir()
        calls.append(flag)
        return os.access(target, flag, **kwargs)

    monkeypatch.setattr(properties_ui, 'invoke', unavailable)
    monkeypatch.setattr(properties_ui, 'os', SimpleNamespace(**{**vars(os), 'access': access}))
    result = properties_ui.properties(Entry(path.name, path, False))
    assert result['type'] == 'file' and not result['directory']
    assert result['size'] == len(content) and result['modified'] == original.st_mtime
    if change == 'unchanged':
        assert result['read'] and result['write'] and path.read_bytes() == content
    else:
        assert calls and saved.read_bytes() == content
        assert result['read'] is None and result['write'] is None
        assert result.get('filesystem') is None and result.get('readonly') is None
        if change == 'folder':
            assert path.is_dir() and not list(path.iterdir())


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
        assert result['created'] == getattr(path.stat(), 'st_birthtime', None)


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux mount metadata')
@pytest.mark.parametrize('driver,readonly,gio', [
    ('ntfs3', True, False), ('fuse.ntfs-3g', False, True), ('fuseblk', True, None),
    ('ntfs3', False, None), ('exfat', False, False)])
def test_local_volume_mode_is_independent_of_file_access(tmp_path, monkeypatch, driver, readonly, gio):
    from dataclasses import replace
    from opencommander import filesystem
    path = tmp_path / 'document.txt'
    path.write_text('test')
    info = path.stat()
    mounts = list(filesystem.linux_mounts())
    monkeypatch.setattr(filesystem, 'linux_mounts', lambda: iter(
        replace(m, filesystem=driver, readonly=readonly) for m in mounts))
    monkeypatch.setattr(filesystem, 'block_properties', lambda source: {'ID_FS_TYPE': 'ntfs'})
    def query(*args):
        if gio is None:
            raise RuntimeError('no GVFS')
        return dict(name=path.name, uri=path.as_uri(), readonly=gio, write=True,
                    _native_identity=[info.st_dev, info.st_ino, stat.S_IFREG])
    monkeypatch.setattr(properties_ui, 'invoke', query)
    result = properties_ui.properties(Entry(path.name, path, False))
    assert result['readonly'] is bool(readonly or gio)
    assert result['write'] is not result['readonly']
    assert result['filesystem'] == ('ntfs' if driver == 'fuseblk' else driver)
    assert result['filesystem_size'] >= result['filesystem_free'] > 0
    assert '_native_identity' not in result


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux mount metadata')
def test_volume_flags_do_not_replace_individual_permissions(tmp_path, monkeypatch):
    path = tmp_path / 'sample.txt'
    path.write_text('test')
    info = path.stat()
    identity = [info.st_dev, info.st_ino, stat.S_IFREG]
    def query(*args):
        return dict(name=path.name, uri=path.as_uri(), write=False, _native_identity=identity)
    monkeypatch.setattr(properties_ui, 'invoke', query)
    entry = Entry(path.name, path, False)
    data = properties_ui.properties(entry)
    assert data['write'] is False and data['readonly'] is False
    identity[1] += 1
    assert 'readonly' not in properties_ui.properties(entry)


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux mount metadata')
def test_volume_flags_respect_kernel_and_unavailable_metadata(tmp_path, monkeypatch):
    from types import SimpleNamespace
    path = tmp_path / 'sample.txt'
    path.write_text('test')
    info = path.stat()
    def query(*args):
        return dict(name=path.name, uri=path.as_uri(), write=True,
                    _native_identity=[info.st_dev, info.st_ino, stat.S_IFREG])
    monkeypatch.setattr(properties_ui, 'invoke', query)
    entry = Entry(path.name, path, False)
    def unavailable(fd):
        raise OSError('unavailable')
    monkeypatch.setattr(os, 'fstatvfs', unavailable)
    assert 'readonly' not in properties_ui.properties(entry)
    flags = SimpleNamespace(f_flag=os.ST_RDONLY, f_frsize=512, f_blocks=10, f_bavail=0)
    monkeypatch.setattr(os, 'fstatvfs', lambda fd: flags)
    data = properties_ui.properties(entry)
    assert data['write'] is False and data['readonly'] is True
    assert data['filesystem_free'] == 0 and data['filesystem_size'] == 5120


def test_archive_readonly_label_is_distinct_from_mount_error():
    from opencommander.i18n import desktop_locales, text
    for language, locale in desktop_locales().items():
        label = locale['messages']['properties_archive_readonly']
        error = text(language, 'history_error_read_only')
        assert label and error and label != error
        report = properties_ui.format_properties(dict(archive_format='ZIP', readonly=True), language=language)
        assert error not in report
        if language not in ('de', 'en'):
            assert label in report


def test_archive_properties_use_member_not_container(tmp_path):
    path = tmp_path / 'test.zip'
    with zipfile.ZipFile(path, 'w') as archive:
        archive.writestr(zipfile.ZipInfo('folder/a.txt', (2026, 3, 29, 2, 30, 0)), 'hello')
        archive.writestr('folder-extra/b.txt', 'unrelated')
        archive.writestr('empty/', '')
    child = archive_listing(path, 'folder/')[0]
    result = properties_ui.properties(child)
    assert result['size'] == 5
    assert result['path'].endswith('!/folder/a.txt')
    assert result['modified'] == child.modified
    assert result['compressed'] == 5
    rendered = properties_ui.format_properties(result)
    assert '29.03.2026 02:30:00' in rendered and 'keine Zeitzone' in rendered
    entries = {entry.name: entry for entry in archive_listing(path)}
    assert properties_ui.properties(entries['folder'])['archive_bytes'] == 5
    assert properties_ui.properties(entries['folder'])['archive_entries'] == 1
    assert properties_ui.properties(entries['empty'])['archive_entries'] == 0


@pytest.mark.parametrize('replace_during_read', [False, True])
def test_archive_properties_reject_a_replaced_container(tmp_path, monkeypatch, replace_during_read):
    path, replacement = (tmp_path / name for name in ('old.zip', 'new.zip'))
    for container, content in ((path, 'old'), (replacement, 'different')):
        with zipfile.ZipFile(container, 'w') as archive:
            archive.writestr('a.txt', content)
    entry, = archive_listing(path)
    if replace_during_read:
        validate = properties_ui.checked_members

        def replace_after_metadata(archive):
            result = validate(archive)
            # Windows holders can block replacement while the ZIP is open.
            archive.close()
            replacement.replace(path)
            return result

        monkeypatch.setattr(properties_ui, 'checked_members', replace_after_metadata)
    else:
        replacement.replace(path)
    with pytest.raises(SafetyError, match='Archive changed'):
        properties_ui.properties(entry)


def test_cloud_locations_include_icloud_and_custom_dropbox(tmp_path):
    for name in ('Google Drive', 'OneDrive', 'iCloud Drive', 'Company Dropbox'):
        (tmp_path / name).mkdir()
    (tmp_path / '.dropbox').mkdir()
    (tmp_path / '.dropbox/info.json').write_text(json.dumps({'personal': {'path': str(tmp_path / 'Company Dropbox')}}))
    locations = cloud_locations(tmp_path)
    assert set(locations) == {tmp_path / name for name in ('Google Drive', 'OneDrive', 'iCloud Drive', 'Company Dropbox')}


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux sync metadata')
def test_sync_roots_with_two_claims_offer_no_specific_provider(tmp_path):
    from types import SimpleNamespace
    root = tmp_path / 'OneDrive'
    root.mkdir()
    directory = tmp_path / '.config/onedrive'
    directory.mkdir(parents=True)
    (directory / 'config').write_text(f'sync_dir = "{root}"\n')
    (tmp_path / '.dropbox').mkdir()
    (tmp_path / '.dropbox/info.json').write_text(json.dumps({'personal': {'path': str(root)}}))
    locations = cloud_locations(tmp_path)
    assert list(locations) == [root]
    main = SimpleNamespace(local_cloud_places=locations, online_profiles=[])
    assert list(cloud_trash.alias_roots(main)) == [root]
    for kind in ('onedrive', 'dropbox'):
        assert not list(cloud_trash.alias_roots(main, kind, include_unknown=False))
    assert cloud_trash.needs_provider_trash(main, Entry('QA.txt', root / 'QA.txt', False))


def test_invalid_provider_timestamp_is_unknown():
    text = properties_ui.format_properties(dict(name='NAS', path='/nas', modified=2**64-1))
    assert 'Geändert: Nicht vom Dateisystem gemeldet' in text


def test_folder_size_counts_regular_entries_and_excludes_recovery_and_links(tmp_path):
    root = tmp_path / 'Prüfung'
    root.mkdir()
    (root / 'regular.txt').write_bytes(b'abc')
    sub = root / 'Unterordner'
    sub.mkdir()
    (sub / 'another.txt').write_bytes(b'1234')
    backup = root / '.OpenCommanderTrash-u48bru79'
    backup.mkdir()
    (backup / 'saved.txt').write_bytes(b'saved elsewhere')
    (root / '.OpenCommanderTrash-not-an-id').write_bytes(b'normal file')
    (root / 'cycle').symlink_to(root, target_is_directory=True)
    if hasattr(os, 'mkfifo'):
        os.mkfifo(root / 'pipe')
    result = path_probe.measure_folder(root, path_probe.current_folder(root))
    assert result['complete'] and result['directories'] == 1 and result['files'] == 3
    assert result['bytes'] == len(b'abc1234normal file')


@pytest.mark.parametrize(('count', 'detail'), [
    (0, '0 entries checked · 0 read errors'),
    (1, '1 entry checked · 1 read error'),
    (2, '2 entries checked · 2 read errors'),
])
def test_partial_folder_size_inflects_diagnostic_counts(count, detail):
    from opencommander.properties_ui import format_folder_size

    report = dict(bytes=40, files=1, directories=2, complete=False, limit='',
                  entries=count, errors=count)
    assert format_folder_size(report, False).rsplit(' · ', 2)[-2:] == detail.split(' · ')
    german_entries = 'geprüfter Eintrag' if count == 1 else 'geprüfte Einträge'
    assert format_folder_size(report, True).endswith(f'{count} {german_entries} · {count} Lesefehler')


def test_folder_size_reports_budget_and_rejects_replaced_selection(tmp_path):
    root = tmp_path / 'selected'
    root.mkdir()
    (root / 'one').write_bytes(b'123')
    (root / 'two').write_bytes(b'456')
    token = path_probe.current_folder(root)
    timed_out = path_probe.measure_folder(root, token, timeout=0)
    assert not timed_out['complete'] and timed_out['limit'] == 'time' and timed_out['files'] == 0
    limited = path_probe.measure_folder(root, token, maximum=1)
    assert not limited['complete'] and limited['limit'] == 'entries'
    assert limited['bytes'] == 3 and limited['files'] == 1 and limited['errors'] == 0
    root.rename(root.with_name('original'))
    root.mkdir()
    assert path_probe.measure_folder(root, token) is None


def test_folder_size_remote_metadata_and_changed_root(tmp_path, monkeypatch):
    from types import SimpleNamespace
    from opencommander.online_ui import mount_path, private_config
    state = tmp_path / 'state'
    config = private_config(state)
    config.write_text('[oc_fixture]\ntype = drive\ntoken = dummy-account\n')
    profile = dict(id='oc_fixture', kind='drive', name='Test Drive', remote_directory='Shared/Team')
    main = SimpleNamespace(state_dir=state, online_profiles=[profile])
    def row(name, identifier, size=-1, directory=False, **extra):
        return dict(Name=name, Path=name, ID=identifier, Size=size, IsDir=directory, **extra)
    root = row('Ordner', 'folder-id', directory=True)
    entry = Entry('Ordner', mount_path(state, profile['id']) / 'Ordner', True,
                  cloud_stamp=cloud_trash.selection_stamp(cloud_trash.configuration_digest(config, 'oc_fixture:', 'drive'), root))
    calls = []
    replaced_during_scan = False
    responses = {
        '': [root],
        'Ordner': [row('Prüfung.txt', 'file-id', 5), row('UnknownSize.gdoc', 'doc-id'),
                   row('Kind', 'child-id', directory=True), row('Verknüpfung', 'never-visit', directory=True, IsLink=True)],
    }
    def query(command, cancel, deadline, *, environment):
        assert 'lsjson' in command and '--drive-skip-shortcuts' in command
        assert command[-1].startswith('oc_fixture:Shared/Team')
        relative = command[-1].removeprefix('oc_fixture:Shared/Team').lstrip('/')
        calls.append(relative)
        if relative == 'Ordner/Kind':
            if replaced_during_scan:
                responses[''][0] = dict(root, ID='replacement')
            raise cloud_listing.CloudError('Read denied')
        return responses[relative]
    monkeypatch.setattr(cloud_listing, 'query', query)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'test-rclone')
    report = properties_ui.cloud_folder_size(main, profile, entry, threading.Event())
    assert calls == ['', 'Ordner', 'Ordner/Kind', '']
    assert report['bytes'] == 5 and report['directories'] == 1 and report['files'] == 2
    assert report['errors'] == 2 and not report['complete']
    assert 'Teilresultat' in properties_ui.format_folder_size(report, True)
    calls.clear()
    replaced_during_scan = True
    with pytest.raises(SafetyError, match='selection changed'):
        properties_ui.cloud_folder_size(main, profile, entry, threading.Event())
    assert calls == ['', 'Ordner', 'Ordner/Kind', '']
    calls.clear()
    with pytest.raises(SafetyError, match='selection changed'):
        properties_ui.cloud_folder_size(main, profile, entry, threading.Event())
    assert calls == ['']


@pytest.mark.parametrize('refresh_account', [True, False], ids=['changed-account', 'renewed-access-token'])
def test_cloud_properties_preserves_only_the_bound_account(tmp_path, monkeypatch, refresh_account):
    from types import SimpleNamespace
    from opencommander.online_ui import mount_path, private_config

    state = tmp_path / 'state'
    config = private_config(state)
    section = '[oc_fixture]\ntype = drive\n'
    profile = dict(id='oc_fixture', kind='drive', name='Test Drive', remote_directory='Documents')
    window = SimpleNamespace(state_dir=state, online_profiles=[profile])
    old = dict(access_token='old-fixture', refresh_token='account-a', expiry='old')
    config.write_text(section + 'token = ' + json.dumps(old) + '\n')
    row = dict(Name='Native.docx', Path='Native.docx', ID='google-object', Size=-1, IsDir=False)
    digest = cloud_trash.configuration_digest(config, 'oc_fixture:', 'drive')
    entry = Entry(row['Name'], mount_path(state, profile['id']) / row['Name'], False,
                  google_native=True, cloud_stamp=cloud_trash.selection_stamp(digest, row))
    selection = properties_ui.cloud_selection(window, profile, entry)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')

    def query(command, _cancel, _deadline, *, single_item, environment):
        assert single_item and command[-1] == 'oc_fixture:Documents/Native.docx'
        updated = dict(old, access_token='renewed-fixture', expiry='new')
        if refresh_account:
            updated['refresh_token'] = 'account-b'
        config.write_text(section + 'token = ' + json.dumps(updated) + '\n')
        return row

    monkeypatch.setattr(cloud_listing, 'query', query)
    if refresh_account:
        with pytest.raises(SafetyError, match='selection changed'):
            properties_ui.cloud_properties(window, profile, entry, selection, threading.Event())
    else:
        data = properties_ui.cloud_properties(window, profile, entry, selection, threading.Event())
        assert data['path'] == 'Test Drive:/Native.docx'
        assert data['size'] is None


@pytest.mark.parametrize('directory', [True, False])
def test_onedrive_folder_size_skips_links_and_counts_deleted_once(tmp_path, monkeypatch, directory):
    from types import SimpleNamespace
    from opencommander.online_ui import mount_path, private_config

    state = tmp_path / 'state'
    config = private_config(state)
    config.write_text('[oc_fixture]\ntype = onedrive\ndrive_id = qa-drive\n')
    profile = dict(id='oc_fixture', kind='onedrive', name='OneDrive', remote_directory='QA')
    main = SimpleNamespace(state_dir=state, online_profiles=[profile])
    root = dict(Name='Folder', Path='Folder', ID='root', IsDir=True, Size=-1)
    digest = cloud_trash.configuration_digest(config, 'oc_fixture:', 'onedrive')
    entry = Entry('Folder', mount_path(state, profile['id']) / 'Folder', True,
                  cloud_stamp=cloud_trash.selection_stamp(digest, root))
    children = [
        dict(Name='Own.txt', Path='Own.txt', ID='own', IsDir=False, Size=5),
        dict(Name='Shared', Path='Shared', ID='link', IsDir=True, Size=-1, IsLink=True),
        dict(Name='Removed', Path='Removed', ID='gone', IsDir=directory, Size=-1 if directory else 41, Deleted=True),
    ]
    calls = []

    def query(command, cancel, deadline, *, environment):
        calls.append(command[-1])
        return {'oc_fixture:QA': [root], 'oc_fixture:QA/Folder': children}[command[-1]]

    monkeypatch.setattr(cloud_listing, 'query', query)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'test-rclone')
    report = properties_ui.cloud_folder_size(main, profile, entry, threading.Event())
    assert calls == ['oc_fixture:QA', 'oc_fixture:QA/Folder', 'oc_fixture:QA']
    assert (report['bytes'], report['files'], report['directories']) == (5, 1, 0)
    assert report['errors'] == 1 and not report['complete']


def test_folder_size_report_uses_desktop_language():
    from opencommander.i18n import desktop_locales, text

    report = dict(files=11, directories=3, entries=19, errors=5, bytes=2176, complete=False)
    assert len(desktop_locales()) == 20
    for language in desktop_locales().keys() - {'en', 'de'}:
        for limit, key in (('time', 'time_limit'), ('entries', 'entry_limit'), ('depth', 'depth_limit'),
                           ('overflow', 'overflow'), ('', 'read_errors')):
            result = properties_ui.format_folder_size(dict(report, limit=limit), language=language)
            cause = text(language, 'folder_size_' + key)
            assert cause in result and not cause.startswith('folder_size_')
            assert text(language, 'folder_size_subfolders') in result and text(language, 'files') in result
            assert all(number in result for number in ('11', '3', '19', '5', '2176'))
            assert not any(word in result for word in ('Partial result', 'Bytes', 'subfolders', '{', '%@'))
        full = properties_ui.format_folder_size(dict(report, complete=True, errors=0), language=language)
        assert text(language, 'folder_size_subfolders') in full
        assert '2176 B' in full and '19' not in full


def test_onedrive_remaining_quota_only_replaces_missing_free():
    from opencommander.properties_ui import quota_fields
    assert quota_fields(dict(total=-1, free=None, remaining=42)) == {'free': 42}
    assert quota_fields(dict(free=0, remaining=42)) == {'free': 0}
    assert quota_fields(dict(remaining=True, total=2**63, used=-1)) == {}
