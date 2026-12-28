from pathlib import Path
from types import SimpleNamespace
import json
import threading
import pytest
from opencommander import external_cloud, provider_mounts, online_ui, cloud_actions, cloud_trash
from opencommander.filesystem import Entry


@pytest.mark.parametrize('kind', ['drive', 'onedrive', 'dropbox', 'iclouddrive', 'pcloud'])
def test_external_mount_discovery_keeps_namespace_and_never_returns_secrets(tmp_path, monkeypatch, kind):
    proc = tmp_path / 'proc'; proc.mkdir()
    process = proc / '123'; process.mkdir()
    root = tmp_path / 'cloud'
    config = tmp_path / 'rclone.conf'
    config.write_text(f'[fixture]\ntype = {kind}\ntoken = PRIVATE_TEST_TOKEN\n')
    (process / 'cmdline').write_bytes('\0'.join(['/usr/bin/rclone', 'mount', 'fixture:subfolder', str(root), '--config', str(config)]).encode())
    (process / 'environ').write_bytes(b'PATH=/usr/bin\0')
    monkeypatch.setattr(provider_mounts, 'rclone_mount', lambda path: (root, '99'))
    profiles = external_cloud.discover(proc)
    assert len(profiles) == 1
    profile = profiles[0]
    assert profile['kind'] == kind and profile['remote_base'] == 'fixture:subfolder' and profile['readback']
    assert 'PRIVATE_TEST_TOKEN' not in json.dumps(profiles)
    main = SimpleNamespace(online_profiles=[], external_cloud_profiles=profiles)
    entry = Entry('photo.jpg', root / 'folder/photo.jpg', False)
    assert cloud_trash.location(main, entry.path) == profile
    if kind != 'pcloud':
        assert cloud_actions.cloud_target(main, entry) == (profile, 'folder/photo.jpg')
    assert external_cloud.remote_for(profile, 'folder/photo.jpg') == 'fixture:subfolder/folder/photo.jpg'
    (process / 'environ').write_bytes(b'RCLONE_CONFIG_FIXTURE_TOKEN=PRIVATE_TEST_OVERRIDE\0')
    [unverified] = external_cloud.discover(proc)
    assert not unverified['readback'] and 'PRIVATE_TEST_OVERRIDE' not in json.dumps(unverified)
    (process / 'cmdline').write_bytes('\0'.join(['/usr/bin/rclone', 'mount', 'fixture:', str(root), '--config', str(config), '--drive-shared-with-me']).encode())
    assert not external_cloud.discover(proc)
    (process / 'cmdline').write_bytes(b'bad\x00mount')
    assert not external_cloud.discover(proc)


def test_external_list_and_share_use_same_config_and_remote_root(tmp_path, monkeypatch):
    config = tmp_path / 'external.conf'
    root = tmp_path / 'drive'
    profile = dict(id='external_fixture', external=True, name='Drive', kind='drive', mount_root=str(root),
                   config_path=str(config), remote_base='fixture:photos')
    config.write_text('[fixture]\ntype = drive\ntoken = external-test-account\n')
    main = SimpleNamespace(state_dir=tmp_path / 'state', online_profiles=[], external_cloud_profiles=[profile])
    script = tmp_path / 'rclone'
    script.write_text('#!/usr/bin/python3\nimport sys,json\n'
                      f'assert sys.argv[sys.argv.index("--config")+1] == {str(config)!r}\n'
                      'if "lsjson" in sys.argv:\n'
                      ' assert "fixture:photos/folder" in sys.argv\n'
                      ' print(json.dumps([{"Name":"image.jpg","Path":"image.jpg","ID":"file-id","IsDir":False,"Size":12,'
                      '"ModTime":"2026-12-12T19:00:00Z"}]))\n'
                      'else:\n'
                      ' assert "fixture:photos/folder/image.jpg" in sys.argv\n'
                      ' print("https://drive.google.com/share")\n')
    script.chmod(0o700)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: str(script))
    rows = online_ui.list_cloud(main, profile, root / 'folder', threading.Event())
    assert rows[0].path == root / 'folder/image.jpg'
    assert cloud_actions.share_link(main, profile, 'folder/image.jpg', rows[0], threading.Event()) == 'https://drive.google.com/share'
    assert not (main.state_dir / 'online/rclone.conf').exists()


def test_external_pcloud_listing_validates_the_real_config_section(tmp_path, monkeypatch):
    config = tmp_path / 'external.conf'
    root = tmp_path / 'pcloud'
    profile = dict(id='external_fixture', external=True, name='pCloud',
                   kind='pcloud', mount_root=str(root), config_path=str(config), remote_base='fixture:Work')
    config.write_text('[fixture]\ntype = pcloud\nhostname = eapi.pcloud.com\ntoken = {"access_token":"test"}\n')
    main = SimpleNamespace(state_dir=tmp_path / 'state', online_profiles=[], external_cloud_profiles=[profile])

    def query(command, *_args, **_kwargs):
        assert command[-1] == 'fixture:Work/Reports'
        assert command[command.index('--config') + 1] == str(config)
        return [dict(Name='File.txt', Path='File.txt', ID='id', IsDir=False, Size=5)]

    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    [item] = online_ui.list_cloud(main, profile, root / 'Reports', threading.Event())
    assert item.path == root / 'Reports' / 'File.txt'
    assert item.cloud_stamp[1] == 'id'


@pytest.mark.parametrize('kind', ['drive', 'onedrive', 'dropbox', 'iclouddrive'])
def test_all_cloud_backends_error_recovery_and_cancellation(tmp_path, monkeypatch, kind):
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind=kind)
    if kind == 'iclouddrive':
        online_ui.private_config(main.state_dir).write_text('[oc_fixture]\ntype = iclouddrive\nservice = drive\n')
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


@pytest.mark.parametrize('service,drive', [
    ('', True), ('service = drive', True), ('service = photos', False),
    ('service = other', False), ('service =', False),
    ('service = drive\nservice = photos', False),
])
def test_icloud_service_discovery_keeps_independent_mount(tmp_path, monkeypatch, service, drive):
    proc = tmp_path / 'proc'
    roots = [tmp_path / 'apple', tmp_path / 'second']
    for index, (root, kind) in enumerate(zip(roots, ['iclouddrive', 'dropbox'])):
        process = proc / str(index + 1)
        process.mkdir(parents=True)
        config = tmp_path / f'fixture{index}.conf'
        config.write_text(f'[other]\ntype = iclouddrive\nservice = photos\n[qa]\ntype = {kind}\n'
                          + (service if index == 0 else '') + '\n')
        args = ['rclone', 'mount', 'qa:', str(root), '--config', str(config)]
        (process / 'cmdline').write_bytes('\0'.join(args).encode())
        (process / 'environ').write_bytes(b'')
    monkeypatch.setattr(provider_mounts, 'rclone_mount', lambda path: (path, '99'))
    profiles = external_cloud.discover(proc)
    assert {item['kind'] for item in profiles} == ({'iclouddrive', 'dropbox'} if drive else {'dropbox'})
    main = SimpleNamespace(online_profiles=[], external_cloud_profiles=profiles)
    for root, expected in zip(roots, [drive, True]):
        entry = Entry('image.jpg', root / 'image.jpg', False)
        assert bool(cloud_actions.cloud_target(main, entry)) == expected


@pytest.mark.parametrize('service', ['photos', 'other', '', 'drive\nservice = photos'])
def test_icloud_service_blocks_wrong_listing_before_provider(tmp_path, monkeypatch, service):
    from opencommander.cloud_listing import CloudError

    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind='iclouddrive')
    config = online_ui.private_config(main.state_dir)
    config.write_text(f'[oc_fixture]\ntype = iclouddrive\nservice = {service}\n')
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: pytest.fail('Unexpected provider call'))
    root = online_ui.mount_path(main.state_dir, profile['id'])
    with pytest.raises(CloudError, match='iCloud Drive') as error:
        online_ui.list_cloud(main, profile, root, threading.Event())
    assert error.value.authentication and not error.value.retryable
