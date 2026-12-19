from pathlib import Path
from types import SimpleNamespace
import json
import os
import threading
import pytest
from opencommander import external_cloud, provider_mounts, online_ui, cloud_actions
from opencommander.filesystem import Entry


@pytest.mark.parametrize('kind', ['drive', 'onedrive', 'dropbox', 'iclouddrive'])
def test_external_mount_discovery_keeps_namespace_and_never_returns_secrets(tmp_path, monkeypatch, kind):
    root = tmp_path / 'cloud'
    config = tmp_path / 'rclone.conf'
    config.write_text(f'[fixture]\ntype = {kind}\ntoken = PRIVATE_TEST_TOKEN\n')
    monkeypatch.setattr(provider_mounts, '_roots', set())
    if os.name == 'nt':
        import psutil
        from opencommander import windows_mounts

        process = SimpleNamespace(info=dict(name='rclone.exe', username=psutil.Process().username()))
        monkeypatch.setattr(psutil, 'process_iter', lambda _: [process])
        monkeypatch.setattr(windows_mounts, '_known_roots', set())
        is_mount = Path.is_mount
        monkeypatch.setattr(Path, 'is_mount', lambda path: path == root or is_mount(path))

        def discover(arguments):
            process.info['cmdline'] = ['rclone.exe', *arguments]
            return external_cloud.discover()
    else:
        proc = tmp_path / 'proc'
        process = proc / '123'
        process.mkdir(parents=True)
        monkeypatch.setattr(provider_mounts, 'rclone_mount', lambda path: (root, '99'))

        def discover(arguments):
            (process / 'cmdline').write_bytes('\0'.join(['/usr/bin/rclone', *arguments]).encode())
            return external_cloud.discover(proc)

    profiles = discover(['mount', 'fixture:subfolder', str(root), '--config', str(config)])
    assert len(profiles) == 1
    profile = profiles[0]
    assert profile['kind'] == kind and profile['remote_base'] == 'fixture:subfolder'
    assert 'PRIVATE_TEST_TOKEN' not in json.dumps(profiles)
    main = SimpleNamespace(online_profiles=[], external_cloud_profiles=profiles)
    assert cloud_actions.cloud_target(main, Entry('photo.jpg', root / 'folder/photo.jpg', False)) == (profile, 'folder/photo.jpg')
    assert external_cloud.remote_for(profile, 'folder/photo.jpg') == 'fixture:subfolder/folder/photo.jpg'
    assert not discover(['mount', 'fixture:', str(root), '--config', str(config), '--drive-shared-with-me'])
    assert not discover(['mount'])
    if kind == 'iclouddrive':
        arguments = ['mount', 'fixture:subfolder', str(root), '--config', str(config)]
        for service in ('photos', '', 'other'):
            config.write_text(f'[fixture]\ntype = iclouddrive\nservice = {service}\n')
            assert not discover(arguments)
        config.write_text('[fixture]\ntype = iclouddrive\nservice = drive\n\n[other]\nservice = photos\n')
        assert discover(arguments)[0]['kind'] == 'iclouddrive'
        if os.name == 'nt':
            assert not discover([*arguments, '--iclouddrive-service', 'photos'])


@pytest.mark.parametrize('service', ['', 'service = drive\n', 'service = photos\n',
                                     'service =\n', 'service = other\n', 'service = drive\nservice = photos\n'])
def test_icloud_listing_checks_the_selected_service_before_provider_access(tmp_path, monkeypatch, service):
    from opencommander.cloud_listing import CloudError, CloudListings, CloudRows

    profile = dict(id='oc_fixture', kind='iclouddrive')
    main = SimpleNamespace(state_dir=tmp_path / 'state', online_profiles=[profile])
    config = online_ui.private_config(main.state_dir)
    config.write_text('[oc_fixture]\ntype = iclouddrive\n' + service)
    requested = []
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture')
    monkeypatch.setattr(CloudListings, 'read', lambda self, key, command, *args, **kwargs: requested.append(command) or CloudRows([]))
    root = online_ui.mount_path(main.state_dir, profile['id'])
    if service in ('', 'service = drive\n'):
        assert online_ui.list_cloud(main, profile, root, threading.Event()) == []
        assert len(requested) == 1
    else:
        with pytest.raises(CloudError, match='requires iCloud Drive') as error:
            online_ui.list_cloud(main, profile, root, threading.Event())
        assert error.value.repair_login and not requested


@pytest.mark.parametrize(('profile','root','child'), [
    ({'id': 'oc_fixture', 'remote_directory': 'Photos/2026'}, 'oc_fixture:Photos/2026', 'oc_fixture:Photos/2026/a.jpg'),
    ({'id': 'oc_fixture', 'remote_directory': '/home/qa/'}, 'oc_fixture:/home/qa/', 'oc_fixture:/home/qa/a.jpg'),
    ({'id': 'oc_fixture', 'remote_directory': 'ignored', 'remote_base': 'external:/'}, 'external:/', 'external:/a.jpg'),
    ({'id': 'oc_fixture', 'remote_directory': 'Project:'}, 'oc_fixture:Project:', 'oc_fixture:Project:/a.jpg'),
    ({'id': 'oc_fixture'}, 'oc_fixture:', 'oc_fixture:a.jpg'),
])
def test_remote_paths_follow_mount_root(profile, root, child):
    assert external_cloud.remote_for(profile, '') == root
    assert external_cloud.remote_for(profile, 'a.jpg') == child


def test_saved_cloud_config_path_does_not_prepare_or_modify_credentials(tmp_path, monkeypatch):
    state = tmp_path / 'state'
    main = SimpleNamespace(state_dir=state)
    config = state / 'online' / 'rclone.conf'

    def prepare(_):
        pytest.fail('Looking up a saved cloud config must not prepare it for writing')

    monkeypatch.setattr(online_ui, 'private_config', prepare)
    assert external_cloud.config_for(main, {'id': 'oc_fixture'}) == config
    assert not state.exists()


def test_external_list_and_share_use_same_config_and_remote_root(tmp_path, monkeypatch):
    config = tmp_path / 'external.conf'
    root = tmp_path / 'drive'
    profile = dict(id='external_fixture', external=True, name='Drive', kind='drive', mount_root=str(root),
                   config_path=str(config), remote_base='fixture:photos')
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    script = tmp_path / 'rclone'
    script.write_text('#!/usr/bin/python3\nimport sys,json\n'
                      f'assert sys.argv[sys.argv.index("--config")+1] == {str(config)!r}\n'
                      'if "lsjson" in sys.argv:\n'
                      ' assert "fixture:photos/folder" in sys.argv\n'
                      ' print(json.dumps([{"Name":"image.jpg","IsDir":False,"Size":12}]))\n'
                      'else:\n'
                      ' assert "fixture:photos/folder/image.jpg" in sys.argv\n'
                      ' print("https://example.org/share")\n')
    script.chmod(0o700)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: str(script))
    rows = online_ui.list_cloud(main, profile, root / 'folder', threading.Event())
    assert rows[0].path == root / 'folder/image.jpg'
    assert cloud_actions.share_link(main, profile, 'folder/image.jpg', threading.Event()) == 'https://example.org/share'
    assert not (main.state_dir / 'online/rclone.conf').exists()


@pytest.mark.parametrize('kind', ['drive', 'onedrive', 'dropbox', 'iclouddrive'])
def test_all_cloud_backends_error_recovery_and_cancellation(tmp_path, monkeypatch, kind):
    profile = dict(id='oc_fixture', kind=kind)
    main = SimpleNamespace(state_dir=tmp_path / 'state', online_profiles=[profile])
    config = online_ui.private_config(main.state_dir)
    config.write_text(f"[oc_fixture]\ntype = {kind}\n", encoding='utf-8')
    script = tmp_path / 'rclone'
    script.write_text('#!/usr/bin/python3\nimport sys\nprint("couldn\'t decrypt password: PRIVATE_FIXTURE",file=sys.stderr)\nsys.exit(1)\n')
    script.chmod(0o700)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: str(script))
    root = online_ui.mount_path(main.state_dir, profile['id'])
    with pytest.raises(RuntimeError, match='Anmeldung') as error:
        online_ui.list_cloud(main, profile, root, threading.Event())
    assert 'PRIVATE_FIXTURE' not in str(error.value)
    script.write_text('#!/usr/bin/python3\nprint("[]")\n')
    assert online_ui.list_cloud(main, profile, root, threading.Event()) == []
    cancel = threading.Event(); cancel.set()
    with pytest.raises(RuntimeError, match='Cancelled'):
        online_ui.list_cloud(main, profile, root, cancel)

@pytest.mark.skipif(os.name != 'nt', reason='Windows WinFsp process association')
def test_windows_external_mount_requires_an_unambiguous_process(tmp_path, monkeypatch):
    from opencommander import windows_mounts

    root = tmp_path / 'Active Mount'
    config = tmp_path / 'rclone.conf'
    config.write_text('[cloud]\ntype = onedrive\n[other]\ntype = local\n', encoding='utf-8')
    second = str(root.with_name('active mount'))
    cloud = (None, ['rclone.exe', '--config', str(config), 'mount', 'cloud:', str(root)], 'cloud:', root)
    other = (None, ['rclone.exe', '--config', str(config), 'mount', 'other:', second], 'other:', Path(second))
    running = [cloud, other]
    monkeypatch.setattr(windows_mounts, 'processes', lambda: running[:])
    monkeypatch.setattr(windows_mounts, '_known_roots', set())
    monkeypatch.setattr(windows_mounts, '_pcloud_webdav_roots', frozenset())
    monkeypatch.setattr(provider_mounts, '_roots', set())
    monkeypatch.setattr(Path, 'is_junction', lambda path: path == root)

    assert external_cloud.discover() == []
    assert root in provider_mounts._roots
    running[:] = [cloud]
    profiles = external_cloud.discover()
    assert len(profiles) == 1
    assert profiles[0]['kind'] == 'onedrive'
    assert profiles[0]['mount_root'] == str(root)
