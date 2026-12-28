import sys
import threading

import pytest

from opencommander import cloud_config, cloud_vault, server_connections

pytestmark = pytest.mark.skipif(sys.platform != 'linux', reason='Linux Secret Service')


@pytest.mark.parametrize('kind', cloud_config.CLOUD_KINDS)
def test_restore_changed_session_without_logging_in(tmp_path, monkeypatch, kind):
    runtime = tmp_path / 'runtime'
    runtime.mkdir(mode=0o700)
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(runtime))
    monkeypatch.setattr('opencommander.transfer_store.mount_identity', lambda _: {'filesystem': 'tmpfs'})
    state = tmp_path / 'state'
    credentials = {}
    def backend(state, identifier, action, value=None):
        if action == 'store':
            credentials[identifier] = value
            return True
        return credentials[identifier]
    monkeypatch.setattr(server_connections, 'keyring', backend)
    for index in (1, 2):
        profile = dict(id=f'oc_test{index}', kind=kind)
        path = cloud_vault.begin(state, profile)
        assert path.stat().st_mode & 0o777 == 0o600
        for revision in (1, 2):
            marker = f'synthetic-{index}-{revision}'
            section = dict(type=kind, token='{"access_token":"' + marker + '"}')
            if kind == 'onedrive':
                section.update(drive_id='fixture', drive_type='personal')
            if kind == 'iclouddrive':
                section.update(apple_id='test@example.invalid', trust_token=marker, cookies=marker,
                               password=cloud_config.obscure('synthetic-password', threading.Event()))
            server_connections.write_config(path, profile['id'], section)
            cloud_vault.flush(state, [profile])
            path.unlink()
            cloud_vault._saved.clear()
            assert marker in cloud_vault.restore(state, profile).read_text()
            assert not (state / 'online/rclone.conf').exists()
    assert len(credentials) == 2
    previous = credentials.copy()
    def locked(*args):
        raise RuntimeError('synthetic private detail')
    monkeypatch.setattr(server_connections, 'keyring', locked)
    assert cloud_vault.restore(state, profile) == path
    path.unlink()
    with pytest.raises(OSError, match='keyring') as error:
        cloud_vault.restore(state, profile)
    assert 'private detail' not in str(error.value)
    assert not path.exists() and previous == credentials
    monkeypatch.setattr(server_connections, 'keyring', backend)
    assert marker in cloud_vault.restore(state, profile).read_text()


def test_snap_refresh_keeps_keyring_scope_and_distinct_profiles(tmp_path, monkeypatch):
    import json
    import subprocess
    monkeypatch.setenv('SNAP_NAME', 'opencommander')
    monkeypatch.setenv('SNAP_USER_COMMON', str(tmp_path / 'common'))
    requests = []

    def backend(argv, **kwargs):
        env = kwargs['env']
        assert env['PYTHONPATH'] == env['SNAP'] + '/gnome-platform/usr/lib/python3/dist-packages'
        assert env['GI_TYPELIB_PATH'].endswith('/x86_64-linux-gnu/girepository-1.0')
        requests.append(json.loads(kwargs['input'])['state'])
        return subprocess.CompletedProcess(argv, 0, '{"result":true}')

    monkeypatch.setattr(subprocess, 'run', backend)
    for revision in ('4', '5'):
        data = tmp_path / revision
        monkeypatch.setenv('SNAP_USER_DATA', str(data))
        monkeypatch.setenv('SNAP', '/snap/opencommander/' + revision)
        for profile in ('primary', 'secondary'):
            assert server_connections.keyring(data / profile, 'cloud-oc_fixture', 'lookup')
    assert requests[:2] == requests[2:]
    assert requests[0] != requests[1]


def test_snap_session_requires_confirmed_memory_storage(tmp_path, monkeypatch):
    import subprocess
    monkeypatch.setenv('SNAP_NAME', 'opencommander')
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(tmp_path))
    profile = dict(id='oc_fixture', kind='drive')
    for output in (b'ext4\n', b'', b'tmpfs\n'):
        monkeypatch.setattr(subprocess, 'run', lambda *a, **kw: subprocess.CompletedProcess(a, 0, output))
        if output == b'tmpfs\n':
            assert cloud_vault.begin(tmp_path, profile).stat().st_mode & 0o777 == 0o600
        else:
            with pytest.raises(OSError):
                cloud_vault.begin(tmp_path, profile)
            assert not list(tmp_path.iterdir())
