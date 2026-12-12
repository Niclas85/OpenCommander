from pathlib import Path
import os
import json
import zipfile
import pytest
from opencommander.filesystem import Entry, archive_listing, cloud_locations
from opencommander.operations import SafetyError
from opencommander import properties_ui


def test_unknown_values_not_false_or_zero_and_directory_size():
    text = properties_ui.format_properties(dict(name='NAS', path='/nas', directory=True, size=0))
    assert 'Ordnerinhalt nicht rekursiv berechnet' in text
    assert 'Schreiben erlaubt: Nicht vom Dateisystem gemeldet' in text
    assert '0 Bytes' not in text
    assert '1970' not in text


def test_fresh_properties_not_cached_size(monkeypatch, tmp_path):
    entry = Entry('a.txt', tmp_path / 'a.txt', False, size=1)
    calls = []
    def invoke(action, path):
        calls.append((action, path))
        return dict(name='a.txt', size=999)
    monkeypatch.setattr(properties_ui, 'invoke', invoke)
    assert properties_ui.properties(entry)['size'] == 999
    assert calls == [('properties', str(entry.path))]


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


def test_invalid_provider_timestamp_is_unknown():
    text = properties_ui.format_properties(dict(name='NAS', path='/nas', modified=2**64-1))
    assert 'Geändert: Nicht vom Dateisystem gemeldet' in text
