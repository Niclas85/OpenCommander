import sys
import threading

import pytest

from opencommander import cloud_config, cloud_vault, server_connections

pytestmark = pytest.mark.skipif(sys.platform != 'linux', reason='Linux Secret Service')


@pytest.mark.parametrize('batch', [False, True])
def test_pending_keyring_write_does_not_delay_other_profiles(tmp_path, monkeypatch, batch):
    from concurrent.futures import ThreadPoolExecutor

    runtime = tmp_path / 'runtime'
    runtime.mkdir(mode=0o700)
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(runtime))
    monkeypatch.setattr(cloud_vault, 'runtime_is_tmpfs', lambda root: root == runtime)
    profiles = [dict(id='oc_' + name, kind='drive') for name in ('first', 'second')]
    paths = [cloud_vault.begin(tmp_path, profile) for profile in profiles]
    for path, profile in zip(paths, profiles):
        server_connections.write_config(path, profile['id'], dict(type='drive',
                                        token='{"access_token":"synthetic-' + profile['id'] + '"}'))
    entered, release, written = threading.Event(), threading.Event(), threading.Event()
    stored = {}

    def backend(state, identifier, action, value=None):
        if action == 'lookup':
            return stored[identifier]
        if identifier == 'cloud-oc_first' and not entered.is_set():
            entered.set()
            assert release.wait(10)
            raise RuntimeError('temporary failure')
        stored[identifier] = value
        if identifier == 'cloud-oc_second':
            written.set()
        return True

    monkeypatch.setattr(server_connections, 'keyring', backend)
    with ThreadPoolExecutor(max_workers=2) as workers:
        first = (workers.submit(cloud_vault.flush, tmp_path, profiles) if batch else
                 workers.submit(cloud_vault.save, tmp_path, profiles[0]))
        try:
            assert entered.wait(3)
            if not batch:
                workers.submit(cloud_vault.save, tmp_path, profiles[1]).result(timeout=3)
            assert written.wait(3)
            assert stored == {'cloud-oc_second': paths[1].read_text()}
            assert not first.done()
        finally:
            release.set()
        with pytest.raises(OSError):
            first.result()
    cloud_vault.flush(tmp_path, profiles)
    for profile, path in zip(profiles, paths):
        expected = path.read_bytes()
        path.unlink()
        assert cloud_vault.restore(tmp_path, profile).read_bytes() == expected


def test_flush_catches_session_renewal_during_keyring_write(tmp_path, monkeypatch):
    runtime = tmp_path / 'runtime'
    runtime.mkdir(mode=0o700)
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(runtime))
    monkeypatch.setattr('opencommander.transfer_store.mount_identity', lambda _: {'filesystem': 'tmpfs'})
    profile = dict(id='oc_qa', kind='drive')
    path = cloud_vault.begin(tmp_path, profile)
    def renew(version):
        server_connections.write_config(path, profile['id'], dict(type='drive',
                                        token='{"access_token":"synthetic-' + version + '"}'))
    stored = []
    def backend(state, identifier, action, value=None):
        if action == 'store':
            stored.append(value)
            if len(stored) == 1:
                renew('second')
            return True
        return stored[-1]
    monkeypatch.setattr(server_connections, 'keyring', backend)
    renew('first')
    cloud_vault.flush(tmp_path, [profile])
    assert len(stored) == 2 and stored[-1] == path.read_text()
    path.unlink()
    assert 'synthetic-second' in cloud_vault.restore(tmp_path, profile).read_text()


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


def test_failure_saving_one_login_does_not_prevent_other_saves(tmp_path, monkeypatch):
    runtime = tmp_path / 'runtime'
    runtime.mkdir(mode=0o700)
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(runtime))
    monkeypatch.setattr('opencommander.transfer_store.mount_identity', lambda _: {'filesystem': 'tmpfs'})
    profiles = [dict(id='oc_a', kind='drive'), dict(id='oc_b', kind='drive')]
    for profile in profiles:
        path = cloud_vault.begin(tmp_path, profile)
        server_connections.write_config(path, profile['id'], dict(type='drive', token='{"access_token":"qa"}'))
    calls = []
    def backend(state, identifier, action, value=None):
        calls.append(identifier)
        if identifier == 'cloud-oc_a' and calls.count(identifier) == 1:
            raise RuntimeError('temporary keyring failure')
        return True
    monkeypatch.setattr(server_connections, 'keyring', backend)
    with pytest.raises(OSError):
        cloud_vault.flush(tmp_path, profiles)
    assert sorted(calls) == ['cloud-oc_a', 'cloud-oc_b']
    cloud_vault.flush(tmp_path, profiles)
    assert len(calls) == 3 and calls[-1] == 'cloud-oc_a'


def test_exit_prompt_in_every_desktop_language():
    from opencommander.i18n import desktop_locales, text
    for code, locale in desktop_locales().items():
        for key in ('cloud_exit_failed', 'retry_transfer_storage', 'quit_without_cloud_save'):
            assert text(code, key) == locale['messages'][key] and text(code, key).strip()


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
