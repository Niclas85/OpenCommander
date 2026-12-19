import json
import os
import sys
from types import SimpleNamespace
import pytest
from opencommander import integrations


@pytest.mark.parametrize('uri', ['smb://nas/share', 'sftp://alice@server/folder', 'davs://example.org/files'])
def test_network_addresses(uri):
    assert integrations.validate_uri(' ' + uri + ' ') == uri


@pytest.mark.parametrize('uri', ['file:///etc', 'https://example.org', 'smb:///share',
                                  'sftp://user:secret@server', 'smb://nas/a\nb'])
def test_invalid_or_password_addresses(uri):
    with pytest.raises(ValueError):
        integrations.validate_uri(uri)


@pytest.mark.parametrize(('address', 'expected'), [
    ('nas', 'smb://nas'),
    ('nas/Share', 'smb://nas/Share'),
    (r'\\nas\Share', 'smb://nas/Share'),
])
def test_windows_smb_addresses(address, expected):
    assert integrations.validate_uri(address, allow_bare_smb=True) == expected


def test_helper_uses_stdin_without_shell(monkeypatch, tmp_path):
    address = 'smb://nas/share with spaces & Grüße'
    if os.name == 'nt':
        from opencommander import platform_support

        script = tmp_path / 'bridge fixture.py'
        script.write_text(
            'import json, sys\n'
            'assert not sys.argv[1:]\n'
            'print(json.dumps({"locations": [json.load(sys.stdin)]}))\n',
            encoding='utf-8',
        )
        commands = []

        def helper(name):
            commands.append(name)
            return [sys.executable, str(script)]

        monkeypatch.setattr(platform_support, 'helper_command', helper)
        assert integrations.invoke('connect', address) == [dict(action='connect', id=address)]
        assert commands == ['windows_bridge']
        return
    calls = []
    def run(command, **kwargs):
        calls.append((command, kwargs))
        return SimpleNamespace(returncode=0, stdout=json.dumps({'locations': []}))
    monkeypatch.setattr(integrations.subprocess, 'run', run)
    integrations.invoke('connect', address)
    command, arguments = calls[0]
    assert command[0] == '/usr/bin/python3'
    assert 'shell' not in arguments
    assert json.loads(arguments['input'])['id'] == address


def test_helper_failure_reported(monkeypatch, tmp_path):
    if os.name == 'nt':
        from opencommander import platform_support

        script = tmp_path / 'failing bridge.py'
        script.write_text(
            'import json, sys\n'
            'assert json.load(sys.stdin) == {"action": "connect", "id": "smb://nas/share"}\n'
            'print(json.dumps({"error": "Authentication cancelled"}))\n'
            'sys.exit(1)\n',
            encoding='utf-8',
        )
        monkeypatch.setattr(platform_support, 'helper_command', lambda _: [sys.executable, str(script)])
    else:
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


@pytest.mark.skipif(os.name != 'nt', reason='Windows removable storage device identity')
@pytest.mark.parametrize('sibling', [True, False])
def test_windows_eject_protects_only_partitions_on_the_selected_disk(monkeypatch, sibling):
    from pathlib import Path
    import win32file
    from opencommander import windows_native

    root = Path('X:/')
    reserved = Path('Y:/')
    monkeypatch.setattr(win32file, 'GetDriveType', lambda _: 3)
    monkeypatch.setattr(windows_native, 'storage_device_number',
                        {root: (7, 9), reserved: (7, 9 if sibling else 10)}.__getitem__)
    selected = dict(kind='USB', reserved_drives=[str(reserved)])
    if sibling:
        with pytest.raises(OSError, match='unfinished transfer uses a partition'):
            windows_native.ensure_removable_drive_can_eject(selected, root)
    else:
        windows_native.ensure_removable_drive_can_eject(selected, root)
