import json
import os
from pathlib import Path
import stat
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
    ('2001:db8::1/Team%20Share', 'smb', 'smb://[2001:db8::1]/Team%20Share'),
    ('2001:db8::1/files/', 'sftp', 'sftp://[2001:db8::1]/files/'),
    ('[2001:db8::1]:2222/files', 'sftp', 'sftp://[2001:db8::1]:2222/files'),
    ('example.org:8443/dav/', 'davs', 'davs://example.org:8443/dav/'),
    ('https://example.org/dav', 'davs', 'davs://example.org/dav'),
    ('http://127.0.0.1:8080/dav', 'davs', 'dav://127.0.0.1:8080/dav'),
    ('http://[::1]:8080/dav', 'davs', 'dav://[::1]:8080/dav'),
    ('sftp://alice@server/folder', 'smb', 'sftp://alice@server/folder'),
    ('nas.local/Exports', 'nfs', 'nfs://nas.local/Exports'),
    ('afp://nas.local/Volume', 'smb', 'afp://nas.local/Volume'),
    ('nas.local:2121/Archive', 'ftps', 'ftps://nas.local:2121/Archive'),
])
def test_server_address_form(address, protocol, uri):
    assert integrations.network_address(address, protocol) == uri


@pytest.mark.parametrize('address,protocol', [
    ('ftp://nas.local/Archive', 'ftps'), ('nfs://nas.local/Export?key=value', 'nfs'),
    ('afp://user:password@nas.local/Volume', 'afp'),
])
def test_additional_protocols_reject_ambiguous_or_credential_bearing_addresses(address, protocol):
    with pytest.raises(ValueError):
        integrations.network_address(address, protocol)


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


@pytest.mark.parametrize('outcome', ['success', 'no_association', 'cancelled'])
def test_gio_default_application_returns_native_result(monkeypatch, tmp_path, outcome):
    import runpy
    import sys
    from collections import deque

    queue = deque()
    path = tmp_path / 'Datei #1.txt'

    class DesktopError(Exception):
        def matches(self, _domain, code):
            return outcome == 'cancelled'

    def launch(uri, _context, _cancel, callback, user_data):
        assert uri == path.as_uri()
        queue.append(lambda: callback(None, outcome, user_data))

    def finish(result):
        if result != 'success':
            raise DesktopError('Fixture native launch error')
        return True

    glib = SimpleNamespace(Error=DesktopError, MainLoop=lambda: SimpleNamespace(run=lambda: queue.popleft()(), quit=lambda: None))
    gio = SimpleNamespace(
        AppInfo=SimpleNamespace(launch_default_for_uri_async=launch, launch_default_for_uri_finish=finish),
        File=SimpleNamespace(new_for_path=lambda path: SimpleNamespace(get_uri=lambda: Path(path).as_uri())),
        IOErrorEnum=SimpleNamespace(CANCELLED=1), io_error_quark=lambda: 'fixture-domain')
    monkeypatch.setitem(sys.modules, 'gi', SimpleNamespace())
    monkeypatch.setitem(sys.modules, 'gi.repository', SimpleNamespace(Gio=gio, GLib=glib))
    bridge = runpy.run_path(str(Path(integrations.__file__).with_name('gio_bridge.py')))
    response = bridge['open_default_file'](str(path))
    assert response['launched'] == (outcome == 'success')
    assert response.get('cancelled', False) == (outcome == 'cancelled')
    assert bool(response.get('reason')) == (outcome == 'no_association')


@pytest.mark.skipif(not hasattr(os, 'getxattr'), reason='requires Linux extended attributes')
@pytest.mark.parametrize(('raw', 'expected'), [
    ((116_444_735_980_000_000).to_bytes(8, 'big'), -2),
    ((116_444_736_030_000_000).to_bytes(8, 'big'), 3),
    (bytes(8), None),
    (b'bad', None),
    (None, None),
])
def test_ntfs_creation_time_reads_filetime_without_following_symlinks(monkeypatch, tmp_path, raw, expected):
    import runpy
    import sys

    path = tmp_path / 'file.txt'
    monkeypatch.setitem(sys.modules, 'gi', SimpleNamespace())
    monkeypatch.setitem(sys.modules, 'gi.repository', SimpleNamespace(Gio=None, GLib=None))
    bridge = runpy.run_path(str(Path(integrations.__file__).with_name('gio_bridge.py')))

    def getxattr(target, attribute, *, follow_symlinks):
        assert (target, attribute, follow_symlinks) == (path, 'system.ntfs_crtime_be', False)
        if raw is None:
            raise OSError('No such attribute')
        return raw

    monkeypatch.setattr(os, 'getxattr', getxattr)
    assert bridge['ntfs_creation_time'](path) == expected


@pytest.mark.parametrize('winerror', [None, 1155, 1223])
def test_windows_default_open_uses_association_without_changing_it(monkeypatch, tmp_path, winerror):
    import runpy
    import sys

    path = tmp_path / 'Datei #1.txt'
    calls = []

    def startfile(identifier, verb):
        calls.append((Path(identifier), verb))
        if winerror is not None:
            error = OSError('Fixture ShellExecute failure')
            error.winerror = winerror
            raise error

    monkeypatch.setitem(sys.modules, 'pywintypes', SimpleNamespace(error=OSError))
    monkeypatch.setattr(os, 'startfile', startfile, raising=False)
    namespace = runpy.run_module('opencommander.windows_native')
    result = namespace['dispatch']('open-default', str(path))
    assert calls == [(path, 'open')]
    assert result['launched'] == (winerror is None)
    assert result.get('cancelled', False) == (winerror == 1223)
    assert bool(result.get('reason')) == (winerror == 1155)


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


def test_gvfs_lists_mounted_iphone_once_and_shows_unavailable_devices(monkeypatch, tmp_path):
    import runpy
    import sys
    from pathlib import Path

    monkeypatch.setitem(sys.modules, 'gi', SimpleNamespace())
    monkeypatch.setitem(sys.modules, 'gi.repository', SimpleNamespace(Gio=None, GLib=None))
    bridge = runpy.run_path(str(Path(integrations.__file__).with_name('gio_bridge.py')))
    for port, vendor, name in [('1-1', '05ac', 'iPhone'), ('1-2', '05ac', 'iPhone Pro'), ('1-3', '05ac', 'Keyboard')]:
        entry = tmp_path / port
        entry.mkdir()
        (entry / 'idVendor').write_text(vendor)
        (entry / 'product').write_text(name)
    assert bridge['usb_iphone_count'](tmp_path) == 2
    monkeypatch.setitem(bridge['locations'].__globals__, 'usb_iphone_count', lambda: 2)
    media = 'afc://example-device'
    documents = media + ':3'

    def volume(uri, name):
        return SimpleNamespace(get_activation_root=lambda: SimpleNamespace(get_uri=lambda: uri),
                               get_uuid=lambda: 'same-device', get_mount=lambda: None, can_mount=lambda: True,
                               get_name=lambda: name)

    path = '/run/user/1000/gvfs/afc:host=example-device'
    root = SimpleNamespace(get_uri=lambda: media + '/', get_path=lambda: path)
    mount = SimpleNamespace(is_shadowed=lambda: False, get_root=lambda: root, get_drive=lambda: None,
                            get_volume=lambda: None, get_name=lambda: 'iPhone test', can_eject=lambda: False,
                            can_unmount=lambda: True)
    volumes = [volume(media, 'iPhone test'), volume(documents, 'iPhone documents')]
    monitor = SimpleNamespace(get_mounts=lambda: [mount], get_volumes=lambda: volumes)
    mounted, apps, fallback = bridge['locations'](monitor)
    assert (mounted['volume_id'], apps['id'], fallback['id']) == (media, documents, 'iphone:setup')
    assert all(row['kind'] == 'Apple mobile device' for row in (mounted, apps, fallback))
    assert mounted['path'] == path and mounted['unmount'] and fallback['state'] == 'unavailable'


def test_gio_safe_eject_rechecks_physical_drive_and_sibling_mounts(monkeypatch):
    import runpy
    import sys
    from pathlib import Path

    shutdown = object()
    gio = SimpleNamespace(DriveStartStopType=SimpleNamespace(SHUTDOWN=shutdown))
    monkeypatch.setitem(sys.modules, 'gi', SimpleNamespace())
    monkeypatch.setitem(sys.modules, 'gi.repository', SimpleNamespace(Gio=gio, GLib=None))
    removal = runpy.run_path(str(Path(integrations.__file__).with_name('gio_bridge.py')))['removal_target']
    drive = SimpleNamespace(can_stop=lambda: True, can_eject=lambda: False,
                            get_start_stop_type=lambda: shutdown, get_identifier=lambda _: '/dev/sdc')

    def mount(path, identifier):
        root = SimpleNamespace(get_uri=lambda: 'file://' + path, get_path=lambda: path)
        volume = SimpleNamespace(get_activation_root=lambda: None, get_uuid=lambda: identifier)
        return SimpleNamespace(is_shadowed=lambda: False, get_root=lambda: root, get_drive=lambda: drive,
                               get_volume=lambda: volume, can_eject=lambda: False)

    initial = mount('/media/NTFS', 'volume-ntfs')
    sibling = mount('/media/Other', 'volume-other')
    drive.get_volumes = lambda: [SimpleNamespace(get_mount=lambda m=m: m) for m in (initial, sibling)]
    monitor = SimpleNamespace(get_mounts=lambda: [initial, sibling])
    plan = dict(mount_id='file:///media/NTFS', physical_removal=True, drive_id='/dev/sdc',
                mounts=[['file:///media/NTFS', 'volume-ntfs', '/media/NTFS']])
    with pytest.raises(RuntimeError, match='changed drive list'):
        removal(monitor, plan)
    plan['mounts'].append(['file:///media/Other', 'volume-other', '/media/Other'])
    assert removal(monitor, plan) == (drive, 'stop')
    sibling.get_volume = lambda: SimpleNamespace(get_activation_root=lambda: None, get_uuid=lambda: 'replaced-sibling')
    with pytest.raises(RuntimeError, match='changed drive list'):
        removal(monitor, plan)
    initial.get_volume = lambda: SimpleNamespace(get_activation_root=lambda: None, get_uuid=lambda: 'another-device')
    with pytest.raises(RuntimeError, match='selected drive has changed'):
        removal(monitor, plan)


@pytest.mark.skipif(not Path('/proc/self/fd').is_dir(), reason='Linux GVFS descriptor checks')
def test_gio_smb_disconnect_refuses_open_files_only_on_the_selected_share(tmp_path, monkeypatch):
    import runpy
    import sys

    monkeypatch.setitem(sys.modules, 'gi', SimpleNamespace())
    monkeypatch.setitem(sys.modules, 'gi.repository', SimpleNamespace(Gio=None, GLib=None))
    removal = runpy.run_path(str(Path(integrations.__file__).with_name('gio_bridge.py')))['removal_target']
    first, sibling = (tmp_path / name for name in ('share', 'share-other'))
    first.mkdir()
    sibling.mkdir()
    selected = first / 'test.txt'
    other = sibling / 'test.txt'
    selected.write_text('synthetic selected share')
    other.write_text('synthetic sibling share')
    uri = 'smb://127.0.0.1/share'
    root = SimpleNamespace(get_uri=lambda: uri, get_path=lambda: str(first))
    mount = SimpleNamespace(is_shadowed=lambda: False, get_root=lambda: root,
                            get_volume=lambda: None, get_drive=lambda: None)
    monitor = SimpleNamespace(get_mounts=lambda: [mount])
    plan = dict(mount_id=uri, physical_removal=False, mounts=[[uri, None, str(first)]])
    with other.open():
        assert removal(monitor, plan) == (mount, None)
        with selected.open():
            with pytest.raises(RuntimeError, match='share is still in use'):
                removal(monitor, plan)
        assert removal(monitor, plan) == (mount, None)


def test_gio_ejects_an_unmounted_volume_only_through_its_verified_drive(monkeypatch):
    import runpy
    import sys

    shutdown = object()
    gio = SimpleNamespace(DriveStartStopType=SimpleNamespace(SHUTDOWN=shutdown))
    monkeypatch.setitem(sys.modules, 'gi', SimpleNamespace())
    monkeypatch.setitem(sys.modules, 'gi.repository', SimpleNamespace(Gio=gio, GLib=None))
    bridge = runpy.run_path(str(Path(integrations.__file__).with_name('gio_bridge.py')))
    monkeypatch.setitem(bridge['locations'].__globals__, 'usb_iphone_count', lambda: 0)
    drive = SimpleNamespace(can_stop=lambda: True, can_eject=lambda: False, is_removable=lambda: True,
                            get_start_stop_type=lambda: shutdown, get_identifier=lambda _: '/dev/sdc')
    volume = SimpleNamespace(get_activation_root=lambda: None, get_uuid=lambda: 'fixture-ntfs',
                             get_identifier=lambda _: '/dev/sdc1',
                             get_drive=lambda: drive, get_mount=lambda: None, can_mount=lambda: True,
                             get_name=lambda: 'NTFS Test')
    sibling_root = SimpleNamespace(get_uri=lambda: 'file:///media/Sibling', get_path=lambda: '/media/Sibling')
    sibling = SimpleNamespace(get_root=lambda: sibling_root, get_volume=lambda: None)
    drive.get_volumes = lambda: [volume]
    volumes = [volume]
    monitor = SimpleNamespace(get_mounts=lambda: [], get_volumes=lambda: volumes)
    [shown] = bridge['locations'](monitor)
    assert shown['id'] == 'fixture-ntfs' and shown['drive_id'] == '/dev/sdc'
    assert shown['eject'] and shown['physical_removal'] and not shown['mounted'] and not shown['unmount']
    plan = dict(mount_id=None, unmounted_volume_id=shown['id'], physical_removal=True,
                drive_id=shown['drive_id'], mounts=[])
    assert bridge['removal_target'](monitor, plan) == (drive, 'stop')

    drive.get_volumes = lambda: [volume, SimpleNamespace(get_mount=lambda: sibling)]
    with pytest.raises(RuntimeError, match='changed drive list'):
        bridge['removal_target'](monitor, plan)
    plan['mounts'] = [['file:///media/Sibling', None, '/media/Sibling']]
    assert bridge['removal_target'](monitor, plan) == (drive, 'stop')
    volumes.append(volume)
    with pytest.raises(RuntimeError, match='selected drive has changed'):
        bridge['removal_target'](monitor, plan)
    volumes.pop()
    volume.get_mount = lambda: sibling
    with pytest.raises(RuntimeError, match='selected drive has changed'):
        bridge['removal_target'](monitor, plan)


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


@pytest.mark.skipif(os.name == 'nt', reason='Linux GVFS credential transport')
def test_smb_authentication_passes_password_only_on_stdin(monkeypatch):
    credentials = dict(username='test@example.org', domain='WORKGROUP', password='fictional-pass', remember=True)
    calls = []

    def helper(command, **kwargs):
        calls.append((command, kwargs))
        return SimpleNamespace(returncode=0, stdout='{"locations":["Public"]}')

    monkeypatch.setattr(integrations.subprocess, 'run', helper)
    assert integrations.invoke('browse-shares', 'smb://nas.local', credentials=credentials) == ['Public']
    command, options = calls[0]
    request = json.loads(options['input'])
    assert request['id'] == 'smb://WORKGROUP;test%40example.org@nas.local'
    assert request['smb_credentials'] == credentials
    assert credentials['password'] not in str(command) and credentials['password'] not in str(options['env'])
    with pytest.raises(ValueError):
        integrations.invoke('connect-location', 'davs://dav.example.org/', credentials=credentials)
    with pytest.raises(ValueError):
        integrations.invoke('connect-location', 'smb://another@nas.local/Public', credentials=credentials)
    assert len(calls) == 1
    monkeypatch.setattr(integrations.subprocess, 'run', lambda *args, **kwargs:
                        SimpleNamespace(returncode=1, stdout='{"smb_error":"rejected","error":"fictional-pass"}'))
    with pytest.raises(RuntimeError, match='SMB sign-in rejected') as issue:
        integrations.invoke('connect-location', 'smb://nas.local/Public', credentials=credentials)
    assert credentials['password'] not in str(issue.value)


def test_gvfs_smb_credentials_handle_one_challenge_and_respect_keyring_support(monkeypatch):
    import io
    import runpy
    import sys

    applied = {}
    replies = []
    operation = SimpleNamespace(**{f'set_{field}': lambda value, field=field: applied.update({field: value})
                                   for field in ('username', 'domain', 'password', 'password_save', 'anonymous')})
    operation.connect = lambda signal, callback: setattr(operation, signal, callback)
    operation.reply = replies.append
    gio = SimpleNamespace(MountOperation=SimpleNamespace(new=lambda: operation),
                          MountOperationResult=SimpleNamespace(HANDLED='handled', ABORTED='aborted'),
                          PasswordSave=SimpleNamespace(NEVER='never', PERMANENTLY='permanently'),
                          AskPasswordFlags=SimpleNamespace(NEED_PASSWORD=1, SAVING_SUPPORTED=2))
    monkeypatch.setitem(sys.modules, 'gi', SimpleNamespace())
    monkeypatch.setitem(sys.modules, 'gi.repository', SimpleNamespace(Gio=gio, GLib=None))
    bridge = runpy.run_path(str(Path(integrations.__file__).with_name('gio_bridge.py')))
    credentials = dict(username='alice', password='fictional-pass', remember=True)
    login = bridge['SmbLogin'](credentials)
    login.ask_password(operation, 'SMB', 'default', 'WORKGROUP', 1)
    assert applied == dict(username='alice', domain='WORKGROUP', password='fictional-pass',
                           password_save='never', anonymous=False)
    login.ask_password(operation, 'SMB', 'default', 'WORKGROUP', 3)
    assert replies == ['handled', 'aborted'] and login.rejected
    login = bridge['SmbLogin'](credentials)
    login.ask_password(operation, 'SMB', 'default', '', 3)
    assert applied['password_save'] == 'permanently'

    pending = []
    uri = 'smb://alice@nas.local/Public'

    def mount(_flags, supplied, _cancel, done, finish):
        assert supplied is operation
        pending.append(lambda: (getattr(operation, 'ask-password')(operation, 'SMB', 'alice', '', 1),
                                done(target, None, finish)))

    target = SimpleNamespace(mount_enclosing_volume=mount, mount_enclosing_volume_finish=lambda _: None,
                             get_path=lambda: '/mnt/fixture')
    gio.VolumeMonitor = SimpleNamespace(get=lambda: None)
    gio.File = SimpleNamespace(new_for_uri=lambda value: target if value == uri else None)
    gio.MountMountFlags = SimpleNamespace(NONE=0)
    bridge['main'].__globals__['GLib'] = SimpleNamespace(
        MainLoop=lambda: SimpleNamespace(run=lambda: pending.pop(0)(), quit=lambda: None))
    monkeypatch.setitem(bridge['main'].__globals__, 'locations', lambda _: [])
    monkeypatch.setattr(sys, 'stdin', io.StringIO(json.dumps(
        dict(action='connect-location', id=uri, smb_credentials=credentials))))
    assert bridge['main']() == dict(path='/mnt/fixture', mounts=[])


def test_helper_failure_reported(monkeypatch):
    monkeypatch.setattr(integrations.subprocess, 'run', lambda *a, **kw:
                        SimpleNamespace(returncode=1, stdout='{"error":"Authentication cancelled"}'))
    with pytest.raises(RuntimeError, match='Authentication cancelled'):
        integrations.invoke('connect', 'smb://nas/share')


@pytest.mark.skipif(os.name == 'nt', reason='Linux mount table and GVFS')
def test_linux_mount_reports_ntfs_write_mode_and_keeps_rclone_remote(monkeypatch):
    from opencommander import filesystem

    table = (r'10 1 8:1 / /media/Kernel\040NTFS rw - ntfs3 /dev/test1 ro' '\n'
             '11 1 0:30 / /media/fuse-ntfs rw - fuseblk /dev/test2 rw\n'
             '12 1 0:31 / /media/other-fuse ro - fuseblk /dev/test3 rw\n'
             '13 1 0:32 / /media/remote rw - fuse.rclone fixture: rw\n'
             '14 1 8:4 / /media/legacy ro - ntfs /dev/test4 rw\n'
             '16 15 8:6 / /media/stacked ro - ntfs3 /dev/test6 rw\n'
             '15 1 8:5 / /media/stacked rw - ntfs3 /dev/test5 rw\n'
             '17 1 8:7 / /media/ambiguous ro - ntfs3 /dev/test7 rw\n'
             '18 1 8:8 / /media/ambiguous rw - ntfs3 /dev/test8 rw\n')
    rows = [dict(id=Path(path).as_uri(), path=path, mounted=True) for path in
            ('/media/Kernel NTFS', '/media/fuse-ntfs', '/media/other-fuse', '/media/remote', '/media/legacy',
             '/media/stacked', '/media/ambiguous')]
    real_read = Path.read_text
    real_stat = Path.stat

    def read(path, *args, **kwargs):
        if str(path) == '/proc/self/mountinfo':
            return table
        if str(path).startswith('/run/udev/data/b'):
            return 'E:ID_FS_TYPE=ntfs\n' if path.name == 'b8:2' else 'E:ID_FS_TYPE=ext4\n'
        return real_read(path, *args, **kwargs)

    def device_stat(path, *args, **kwargs):
        if path in (Path('/dev/test2'), Path('/dev/test3')):
            return SimpleNamespace(st_mode=stat.S_IFBLK, st_rdev=os.makedev(8, int(path.name[-1])))
        return real_stat(path, *args, **kwargs)

    monkeypatch.setattr(Path, 'read_text', read)
    monkeypatch.setattr(Path, 'stat', device_stat)
    calls = []

    def helper(command, **kwargs):
        calls.append(kwargs)
        return SimpleNamespace(returncode=0, stdout=json.dumps(dict(locations=rows)))

    monkeypatch.setattr(integrations.subprocess, 'run', helper)
    described = integrations.invoke('mount', 'fixture-ntfs')
    assert calls[0]['timeout'] == 120
    assert [row.get('ntfs_readonly') for row in described] == [True, False, None, None, True, True, None]
    assert filesystem.mounted_locations() == [Path(row['path']) for row in rows]
    assert not filesystem.remote_location(Path('/media/fuse-ntfs/a'))
    assert filesystem.remote_location(Path('/media/remote/a'))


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


def test_gio_script_probes_existing_and_missing_transfer_targets(monkeypatch, tmp_path, capsys):
    import io
    import runpy
    import sys

    from opencommander.path_probe import file_stamp

    existing = tmp_path / 'already here.txt'
    existing.write_text('Original file', encoding='utf-8')
    missing = tmp_path / 'new file.txt'
    monkeypatch.setitem(sys.modules, 'gi', SimpleNamespace())
    monkeypatch.setitem(sys.modules, 'gi.repository', SimpleNamespace(Gio=None, GLib=None))
    bridge = Path(integrations.__file__).with_name('gio_bridge.py')
    monkeypatch.syspath_prepend(str(bridge.parent))
    monkeypatch.setattr(sys, 'stdin', io.StringIO(json.dumps({
        'action': 'transfer-conflicts',
        'id': {'directory': str(tmp_path), 'names': [missing.name, existing.name]},
    })))

    runpy.run_path(str(bridge), run_name='__main__')

    assert json.loads(capsys.readouterr().out) == {
        'locations': {existing.name: file_stamp(existing.lstat())},
    }
    assert existing.read_text(encoding='utf-8') == 'Original file'
    assert not missing.exists()
