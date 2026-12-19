import os
from pathlib import Path
import pytest
from opencommander.desktop import folder_argument, socket_name, host_environment


def test_file_url_and_space_path(tmp_path):
    path = tmp_path / 'Meine Bilder'
    assert folder_argument(path.as_uri()) == path
    assert folder_argument(str(path)) == path
    with pytest.raises(ValueError):
        folder_argument('smb://server/share')
    assert socket_name(tmp_path) != socket_name(tmp_path / 'other')


@pytest.mark.parametrize('suffix', ['%ZZ', '%00', '?query=1', '#fragment'])
def test_rejects_invalid_or_ambiguous_file_url(tmp_path, suffix):
    with pytest.raises(ValueError, match='Invalid file URL'):
        folder_argument((tmp_path / 'folder').as_uri() + suffix)


@pytest.mark.parametrize('value', ['file:', 'file://', 'file:relative', 'file://user@localhost/absolute'])
def test_rejects_missing_absolute_file_url(tmp_path, value):
    with pytest.raises(ValueError, match='Invalid file URL'):
        folder_argument(value)


def test_file_url_accepts_escaped_special_characters_and_localhost(tmp_path):
    path = tmp_path / 'Grüße & (Fotos) #100%'
    url = path.as_uri()
    assert folder_argument(url) == path
    assert folder_argument('FILE:' + url[5:]) == path
    assert folder_argument(url.replace('file:///', 'file://localhost/', 1)) == path


def test_external_environment(monkeypatch):
    monkeypatch.setenv('LD_LIBRARY_PATH', '/bundle')
    monkeypatch.setenv('LD_LIBRARY_PATH_ORIG', '/system')
    monkeypatch.setenv('QT_PLUGIN_PATH', '/bundle/plugins')
    env = host_environment()
    assert env['LD_LIBRARY_PATH'] == '/system'
    assert 'QT_PLUGIN_PATH' not in env


@pytest.mark.skipif(os.name != 'nt', reason='Windows volume name lookup')
def test_windows_socket_name_falls_back_to_distinct_native_volume_paths(tmp_path, monkeypatch):
    from winerror import ERROR_ACCESS_DENIED, ERROR_UNRECOGNIZED_VOLUME

    def fail_resolution(_path):
        raise OSError(0, 'no DOS volume name', None, ERROR_UNRECOGNIZED_VOLUME)

    other = tmp_path / 'other'
    other.mkdir()
    monkeypatch.setattr(Path, 'resolve', fail_resolution)
    name = socket_name(tmp_path)
    assert name == socket_name(other / '..')
    assert name != socket_name(other)

    def deny_resolution(_path):
        raise OSError(0, 'access denied', None, ERROR_ACCESS_DENIED)

    monkeypatch.setattr(Path, 'resolve', deny_resolution)
    with pytest.raises(OSError) as denied:
        socket_name(tmp_path)
    assert denied.value.winerror == ERROR_ACCESS_DENIED
