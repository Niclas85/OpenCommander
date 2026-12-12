import json
from types import SimpleNamespace
import pytest
from opencommander import integrations


@pytest.mark.parametrize('uri', ['smb://nas/share', 'sftp://alice@server/folder', 'davs://example.org/files'])
def test_network_addresses(uri):
    assert integrations.validate_uri(' ' + uri + ' ') == uri


@pytest.mark.parametrize(('address', 'protocol', 'uri'), [
    (' 192.168.0.22 ', 'smb', 'smb://192.168.0.22'),
    ('nas.local/Public', 'smb', 'smb://nas.local/Public'),
    ('[2001:db8::1]/Public', 'smb', 'smb://[2001:db8::1]/Public'),
    ('2001:db8::1', 'smb', 'smb://[2001:db8::1]'),
    ('example.org:8443/dav/', 'davs', 'davs://example.org:8443/dav/'),
    ('https://example.org/dav', 'davs', 'davs://example.org/dav'),
    ('http://127.0.0.1:8080/dav', 'davs', 'dav://127.0.0.1:8080/dav'),
    ('http://[::1]:8080/dav', 'davs', 'dav://[::1]:8080/dav'),
    ('sftp://alice@server/folder', 'smb', 'sftp://alice@server/folder'),
])
def test_server_address_form(address, protocol, uri):
    assert integrations.network_address(address, protocol) == uri


def test_smb_share_address_uses_selected_server_and_escapes_name():
    server = 'smb://DOMAIN;nikki@[2001:db8::1]:1445/'
    assert integrations.is_smb_server(server)
    share = integrations.smb_share_address(server, 'Öffentlich #1%')
    assert share == 'smb://DOMAIN;nikki@[2001:db8::1]:1445/%C3%96ffentlich%20%231%25'
    assert not integrations.is_smb_server(share)


@pytest.mark.parametrize('name', ['', '.', '..', 'a/b', 'a\\b', 'a\nb'])
def test_smb_rejects_invalid_share_names(name):
    with pytest.raises(ValueError):
        integrations.smb_share_address('smb://nas', name)


def test_gvfs_share_enumerator_excludes_shortcuts_and_closes(monkeypatch):
    import runpy
    import sys
    from pathlib import Path

    mountable, shortcut, nofollow = object(), object(), object()
    gio = SimpleNamespace(FileQueryInfoFlags=SimpleNamespace(NOFOLLOW_SYMLINKS=nofollow),
                          FileType=SimpleNamespace(MOUNTABLE=mountable))
    monkeypatch.setitem(sys.modules, 'gi', SimpleNamespace())
    monkeypatch.setitem(sys.modules, 'gi.repository', SimpleNamespace(Gio=gio, GLib=None))
    bridge = runpy.run_path(str(Path(integrations.__file__).with_name('gio_bridge.py')))
    infos = iter(SimpleNamespace(get_file_type=lambda kind=kind: kind,
                                 get_name=lambda name=name: name)
                 for name, kind in [('Public', mountable), ('Other server', shortcut),
                                    ('Public', mountable), ('Archive', mountable)])
    closed = []
    stream = SimpleNamespace(next_file=lambda _: next(infos, None), close=lambda _: closed.append(True))
    def enumerate_children(attributes, flags, _):
        assert attributes == 'standard::name,standard::type'
        assert flags is nofollow
        return stream
    assert bridge['smb_shares'](SimpleNamespace(enumerate_children=enumerate_children)) == ['Archive', 'Public']
    assert closed == [True]


def test_gvfs_webdav_reuses_only_unambiguous_matching_mount(monkeypatch):
    import io
    from pathlib import Path
    import runpy
    import sys

    monitor = object()
    gio = SimpleNamespace(VolumeMonitor=SimpleNamespace(get=lambda: monitor))
    require_version = lambda *_: pytest.fail('An existing mount should not start a new mount request')
    monkeypatch.setitem(sys.modules, 'gi', SimpleNamespace(require_version=require_version))
    monkeypatch.setitem(sys.modules, 'gi.repository', SimpleNamespace(Gio=gio, GLib=None))
    bridge = runpy.run_path(str(Path(integrations.__file__).with_name('gio_bridge.py')))
    reuse = bridge['mounted_webdav_path']
    alice = dict(mounted=True, path='/run/user/1000/gvfs/dav-alice', id='davs://alice@DAV.EXAMPLE.org:443/team/')
    bob = dict(mounted=True, path='/run/user/1000/gvfs/dav-bob', id='davs://bob@dav.example.org/team')
    assert reuse('davs://dav.example.org/team', [alice]) == alice['path']
    assert reuse('davs://al%69ce@dav.example.org/team', [alice, bob]) == alice['path']
    assert reuse('davs://dav.example.org/team', [alice, bob]) is None
    assert reuse('davs://bob@dav.example.org/team', [alice]) is None
    assert reuse('davs://dav.example.org/Team', [alice]) is None
    assert reuse('davs://dav.example.org/team/subfolder', [alice]) is None
    assert reuse('davs://dav.example.org:8443/team', [alice]) is None
    assert reuse('dav://dav.example.org/team', [alice]) is None
    assert reuse('davs://dav.example.org/team', [dict(alice, path=None)]) is None
    encoded = dict(alice, id='davs://alice@dav.example.org/Öffentlich%20A%2Fb/')
    assert reuse('davs://dav.example.org/%C3%96ffentlich A%2fb', [encoded]) == alice['path']
    assert reuse('davs://dav.example.org/%C3%96ffentlich%20A/b', [encoded]) is None
    monkeypatch.setitem(bridge['main'].__globals__, 'locations', lambda seen: [alice] if seen is monitor else [])
    monkeypatch.setattr(sys, 'stdin', io.StringIO(json.dumps({'action': 'connect-location',
                                                            'id': 'davs://dav.example.org/team'})))
    assert bridge['main']() == dict(path=alice['path'], mounts=[alice])


@pytest.mark.parametrize('uri', ['file:///etc', 'https://example.org', 'smb:///share',
                                  'sftp://user:secret@server', 'smb://nas/a\nb', 'smb://nas/Work#1',
                                  'dav://example.org/team', 'davs://example.org/team?token=example',
                                  'davs://example.org/team#fragment'])
def test_invalid_or_password_addresses(uri):
    with pytest.raises(ValueError):
        integrations.validate_uri(uri)


@pytest.mark.parametrize('address', [
    '', 'https://alice:password@server/dav', 'http://server/dav',
    'two hosts/dav', 'example.org:0/dav', 'example.org:65536/dav',
])
def test_server_address_form_rejects_incomplete_or_unsafe_input(address):
    with pytest.raises(ValueError):
        integrations.network_address(address, 'davs')


def test_helper_uses_stdin_without_shell(monkeypatch):
    calls = []
    def run(command, **kwargs):
        calls.append((command, kwargs))
        return SimpleNamespace(returncode=0, stdout=json.dumps({'locations': []}))
    monkeypatch.setattr(integrations.subprocess, 'run', run)
    integrations.invoke('connect', 'smb://nas/share with spaces')
    command, arguments = calls[0]
    assert command[0] == '/usr/bin/python3'
    assert 'shell' not in arguments
    assert json.loads(arguments['input'])['id'] == 'smb://nas/share with spaces'


def test_helper_failure_reported(monkeypatch):
    monkeypatch.setattr(integrations.subprocess, 'run', lambda *a, **kw:
                        SimpleNamespace(returncode=1, stdout='{"error":"Authentication cancelled"}'))
    with pytest.raises(RuntimeError, match='Authentication cancelled'):
        integrations.invoke('connect', 'smb://nas/share')


def test_remote_listing_timeout_and_metadata(monkeypatch, tmp_path):
    import subprocess
    from opencommander import filesystem
    monkeypatch.setattr(filesystem, 'remote_location', lambda _: True)
    monkeypatch.setattr(integrations, 'invoke', lambda *args: [dict(name='cloud.txt',
                        path=str(tmp_path / 'cloud.txt'), directory=False, size=42, modified=1, link=False)])
    result = filesystem.listing(tmp_path)
    assert result[0].path == tmp_path / 'cloud.txt'
    assert result[0].size == 42
    def stalled(*args):
        raise subprocess.TimeoutExpired('helper', 15)
    monkeypatch.setattr(integrations, 'invoke', stalled)
    with pytest.raises(OSError, match='timed out'):
        filesystem.listing(tmp_path)


def test_inaccessible_remote_entry_remains_visible(monkeypatch, tmp_path):
    from opencommander import filesystem
    monkeypatch.setattr(filesystem, 'remote_location', lambda _: True)
    monkeypatch.setattr(integrations, 'invoke', lambda *args: [dict(name='restricted',
        path=str(tmp_path / 'restricted'), directory=False, error='Permission denied'),
        dict(name='readable', path=str(tmp_path / 'readable'), directory=True)])
    entries = filesystem.listing(tmp_path)
    assert len(entries) == 2
    assert entries[1].error == 'Permission denied'
