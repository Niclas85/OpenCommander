import json
import os
import subprocess
import sys
import threading
import io
from types import SimpleNamespace
import pytest
from opencommander import online_ui


@pytest.mark.parametrize('case', ('owned', 'moved_root', 'other_remote', 'paused', 'non_io_error', 'published'))
def test_shutdown_releases_only_failed_pcloud_upload_mount(tmp_path, monkeypatch, case):
    from opencommander import provider_mounts, transfer_store

    state = tmp_path / 'state'
    profile = dict(id='oc_pcloud_fixture', kind='pcloud', remote_directory='QA')
    root = online_ui.mount_path(state, profile['id'])
    mount = dict(root=str(root), filesystem='fuse.rclone', device=f"{profile['id']}:QA")
    destination = root / 'Work'
    scope = dict(kind='pcloud', config=str(state / 'online/rclone.conf'), remote=f"{profile['id']}:QA")
    job = dict(status='blocked', directory=str(destination), extraction=dict(scope=scope),
               errors=[dict(key='transfer_error_remote_io')],
               roots=[dict(status='copying', staging=str(destination / '.OpenCommanderTransfer-fixture'))],
               guards=[dict(path=str(destination), profile=profile['id'], mount=mount)])
    live_mount = dict(mount)
    if case == 'moved_root':
        live_mount['device'] = 'oc_other:QA'
    elif case == 'other_remote':
        scope['remote'] = f"{profile['id']}:Other"
    elif case == 'paused':
        job['status'] = 'paused'
    elif case == 'non_io_error':
        job['errors'][-1]['key'] = 'transfer_error_connection'
    elif case == 'published':
        job['roots'][0]['status'] = 'published'
    calls, released = [], []
    monkeypatch.setattr(online_ui.sys, 'platform', 'linux')
    monkeypatch.setattr(online_ui.shutil, 'which', lambda _: '/test/fusermount3')
    monkeypatch.setattr(transfer_store, 'mount_identity', lambda path: live_mount if path == root else None)
    monkeypatch.setattr(provider_mounts, 'unregister', released.append)

    def unmount(command, **_kwargs):
        calls.append(command)
        return SimpleNamespace(returncode=0)

    monkeypatch.setattr(online_ui.subprocess, 'run', unmount)
    online_ui.release_failed_pcloud_upload_mounts(state, [profile], [job, job])
    assert calls == ([['/test/fusermount3', '-u', str(root)]] if case == 'owned' else [])
    assert released == ([root] if case == 'owned' else [])


def test_private_config_and_mount_are_separate(tmp_path):
    state = tmp_path / 'state'
    state.mkdir()
    path = online_ui.private_config(state)
    from desktop_test_support import assert_private_file
    assert_private_file(path)
    assert_private_file(path.parent)
    mount = online_ui.mount_path(state, 'oc_example')
    assert state not in mount.parents


def test_password_passed_without_arguments_or_logs(tmp_path, monkeypatch):
    config = online_ui.private_config(tmp_path / 'state')
    calls = []
    class Process:
        returncode = 0
        def __init__(self, command, **kwargs):
            calls.append((command, kwargs))
            self.stdout = io.StringIO('{"State":""}')
            self.stderr = io.StringIO('')
        def __enter__(self): return self
        def __exit__(self, *args): pass
        def wait(self, **kwargs): return 0
        def poll(self): return 0
    monkeypatch.setattr(online_ui.shutil, 'which', lambda _: '/usr/bin/rclone')
    monkeypatch.setattr(online_ui.subprocess, 'Popen', Process)
    value = online_ui.command_json(config, ['config', 'update', 'test'], threading.Event(), result='private-password')
    assert value == {'State': ''}
    command, arguments = calls[0]
    assert not any('private-password' in part for part in command)
    assert arguments['env']['RCLONE_RESULT'] == 'private-password'
    assert 'shell' not in arguments


def test_ftps_and_ssh_mount_reject_insecure_configuration(tmp_path):
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    config = online_ui.private_config(main.state_dir)
    config.write_text('[oc_test]\ntype = ftp\nexplicit_tls = false\n')
    with pytest.raises(RuntimeError, match='FTPS'):
        online_ui.mount_profile(main, dict(id='oc_test', kind='ftps'), threading.Event())
    with pytest.raises(RuntimeError, match='SSH'):
        online_ui.mount_profile(main, dict(id='oc_test', kind='sftp'), threading.Event())


def test_real_rclone_config_state_machine_without_account(tmp_path):
    if not online_ui.shutil.which('rclone'):
        pytest.skip('rclone not installed')
    config = online_ui.private_config(tmp_path / 'state')
    first = online_ui.command_json(config, ['config', 'create', 'oc_fixture', 'onedrive', '--non-interactive'], threading.Event())
    assert first['Option']['Name'] == 'config_is_local'
    second = online_ui.command_json(config, ['config', 'update', 'oc_fixture', '--continue', '--state', first['State'], '--non-interactive'],
                                    threading.Event(), result='false')
    assert second['Option']['Name'] == 'config_token'
    from desktop_test_support import assert_private_file
    assert_private_file(config)


def test_cancel_before_start(tmp_path):
    config = online_ui.private_config(tmp_path / 'state')
    cancel = threading.Event(); cancel.set()
    if not online_ui.shutil.which('rclone'):
        pytest.skip('rclone not installed')
    with pytest.raises(RuntimeError, match='Cancelled'):
        online_ui.command_json(config, ['config', 'providers'], cancel)


def test_rclone_mount_transfer_trash_and_recovery(tmp_path):
    from pathlib import Path
    from opencommander.operations import FileEngine
    if not Path('/dev/fuse').exists() or not online_ui.shutil.which('rclone') or not online_ui.shutil.which('fusermount3'):
        pytest.skip('FUSE/rclone unavailable')
    state, backing = tmp_path / 'state', tmp_path / 'backing'
    state.mkdir(); backing.mkdir()
    main = SimpleNamespace(state_dir=state)
    config = online_ui.private_config(state)
    config.write_text('[oc_fixture]\ntype = alias\nremote = ' + str(backing) + '\n')
    from PySide6.QtCore import QSize
    from PySide6.QtGui import QImage, QColor
    from opencommander.media import online_image
    from opencommander.filesystem import Entry
    photo = backing / 'fixture.JPG'
    image = QImage(120, 80, QImage.Format_RGB32); image.fill(QColor('green'))
    assert image.save(str(photo))
    mount = None
    try:
        mount = online_ui.mount_profile(main, dict(id='oc_fixture', kind='alias'), threading.Event())
        from opencommander import provider_mounts
        provider_mounts._roots.discard(mount)
        assert not provider_mounts.managed(mount)
        assert provider_mounts.same_mount(mount / 'a', mount / 'b')
        remote_photo = mount / photo.name
        preview = online_image(Entry(photo.name, remote_photo, False, photo.stat().st_size), QSize(96, 64), threading.Event())
        assert not preview.isNull()
        source = tmp_path / 'fixture.txt'; source.write_text('generated FUSE fixture')
        engine = FileEngine(state)
        engine.transfer([source], mount)
        assert (backing / source.name).read_text() == source.read_text()
        # Same-name transfer must keep both, not replace the original.
        engine.transfer([source], mount)
        assert (backing / 'fixture (2).txt').read_text() == source.read_text()
        engine.undo()
        assert not (backing / 'fixture (2).txt').exists()
        engine.trash([mount / source.name])
        assert not (backing / source.name).exists()
        engine.undo()
        assert (backing / source.name).read_text() == source.read_text()
    finally:
        if mount is not None:
            result = subprocess.run(['fusermount3', '-u', str(mount)], capture_output=True, timeout=10)
            assert result.returncode == 0


@pytest.mark.parametrize('host,port', [('-oBad', 22), ('host;cmd', 22), ('host\ncmd', 22), ('valid.host', 0)])
def test_hostkey_lookup_rejects_argument_injection(host, port):
    with pytest.raises(ValueError):
        online_ui.ssh_fingerprints(host, port)


def test_changed_hostkey_is_not_added(tmp_path, monkeypatch):
    path = tmp_path / 'known_hosts'
    original = 'example ssh-ed25519 original-key\n'
    path.write_text(original)
    monkeypatch.setattr(online_ui.subprocess, 'run', lambda *args, **kwargs:
                        SimpleNamespace(returncode=0, stdout=original.encode()))
    with pytest.raises(RuntimeError, match='changed'):
        online_ui.save_hostkeys(path, b'example ssh-ed25519 changed-key\n')
    assert path.read_text() == original


@pytest.mark.parametrize('url', ['https://example.com/auth?state=' + 'a' * 22,
    'http://127.0.0.1:53682/auth?state=short', 'http://127.0.0.1:53682/auth?state=' + 'a' * 23,
    'http://127.0.0.1:1234/auth?state=' + 'a' * 22])
def test_browser_url_rejects_unexpected_endpoints(url):
    assert online_ui.oauth_browser_url(url) is None


def test_browser_url_accepts_only_local_oauth():
    url = 'http://127.0.0.1:53682/auth?state=' + 'aB_9-' * 4 + 'aB'
    assert online_ui.oauth_browser_url(('NOTICE: Please go to: ' + url + '\n').encode()) == url


@pytest.mark.parametrize('provider', ['onedrive', 'pcloud'])
def test_real_oauth_delivers_browser_url_without_external_launch(tmp_path, monkeypatch, provider):
    if not online_ui.rclone_runtime.binary():
        pytest.skip('rclone unavailable')
    config = online_ui.private_config(tmp_path / 'state')
    first = online_ui.command_json(config, ['config', 'create', 'oc_fixture', provider, '--non-interactive'], threading.Event())
    # A fixture launcher must never be called: the GUI owns browser activation.
    marker = tmp_path / 'external-launch'
    for name in ('xdg-open', 'open'):
        launcher = tmp_path / name
        launcher.write_text('#!/bin/sh\ntouch "' + str(marker) + '"\n')
        launcher.chmod(0o700)
    monkeypatch.setenv('PATH', str(tmp_path) + os.pathsep + os.environ.get('PATH', ''))
    cancel = threading.Event()
    received = []
    def browser(url):
        received.append(url)
        cancel.set()
    with pytest.raises(RuntimeError, match='Cancelled'):
        online_ui.command_json(config, ['config', 'update', 'oc_fixture', '--continue', '--state', first['State'], '--non-interactive'],
                               cancel, result='true', timeout=10, browser_callback=browser)
    assert len(received) == 1
    assert online_ui.oauth_browser_url(received[0]) == received[0]
    assert not marker.exists()


def test_managed_fuse_record_waits_for_stable_verification(tmp_path, monkeypatch):
    from opencommander import operations, provider_mounts
    engine = operations.FileEngine(tmp_path / 'state')
    target = tmp_path / 'mount' / 'file'
    monkeypatch.setattr(provider_mounts, 'managed', lambda path: path == target)
    snapshots = iter(['initial-attributes', 'refreshed-attributes', 'refreshed-attributes'])
    monkeypatch.setattr(operations, 'safe_snapshot', lambda _, check=None, **kwargs: next(snapshots))
    operation = engine.begin('move')
    engine.record(operation, tmp_path / 'source', target, 'move')
    assert operation['records'][0]['snapshot'] == 'refreshed-attributes'


def test_verification_rejects_change_during_content_read(tmp_path, monkeypatch):
    from pathlib import Path
    from opencommander import operations
    target = tmp_path / 'file'
    target.write_text('initial')
    original = Path.open
    def changed_open(path, *args, **kwargs):
        if path == target and args == ('rb',):
            with original(path, 'w') as stream:
                stream.write('changed content and size')
        return original(path, *args, **kwargs)
    monkeypatch.setattr(Path, 'open', changed_open)
    with pytest.raises(operations.SafetyError, match='changed while verifying'):
        operations.fingerprint(target)


def test_rclone_detection_respects_other_nested_mounts(tmp_path, monkeypatch):
    from pathlib import Path
    from opencommander import provider_mounts
    monkeypatch.setattr(provider_mounts, '_roots', set())
    data = ('1 0 0:1 / / rw - ext4 /dev/root rw\n'
            '2 1 0:2 / /cloud rw - fuse.rclone remote: rw\n'
            '3 2 0:3 / /cloud/nested rw - ext4 /dev/other rw\n')
    real_read = Path.read_text
    monkeypatch.setattr(Path, 'read_text', lambda path, *args, **kwargs: data if str(path) == '/proc/self/mountinfo' else real_read(path, *args, **kwargs))
    assert provider_mounts.same_mount(Path('/cloud/a'), Path('/cloud/b'))
    assert not provider_mounts.same_mount(Path('/cloud/a'), Path('/cloud/nested/b'))
    assert not provider_mounts.same_mount(Path('/cloud/a'), Path('/elsewhere/b'))


def test_rclone_rename_fallback_preserves_existing_target(tmp_path, monkeypatch):
    import errno
    from opencommander import operations, provider_mounts, transfer_store
    class Rename:
        def __call__(self, *args): return -1
    monkeypatch.setattr(operations.ctypes, 'CDLL', lambda *args, **kwargs: SimpleNamespace(renameat2=Rename()))
    monkeypatch.setattr(operations.ctypes, 'get_errno', lambda: errno.EINVAL)
    monkeypatch.setattr(provider_mounts, 'same_mount', lambda *args: True)
    monkeypatch.setattr(transfer_store, 'mount_identity', lambda path: None)
    source, target = tmp_path / 'source', tmp_path / 'target'
    source.write_text('original source'); target.write_text('original target')
    with pytest.raises(FileExistsError):
        operations.rename_new(source, target)
    assert source.read_text() == 'original source'
    assert target.read_text() == 'original target'
    target.unlink()
    operations.rename_new(source, target)
    assert target.read_text() == 'original source'
    assert not source.exists()


def test_rclone_rename_fails_closed_when_target_cannot_be_checked(tmp_path, monkeypatch):
    import errno
    from pathlib import Path
    from opencommander import operations, provider_mounts, transfer_store
    class Rename:
        def __call__(self, *args): return -1
    monkeypatch.setattr(operations.ctypes, 'CDLL', lambda *args, **kwargs: SimpleNamespace(renameat2=Rename()))
    monkeypatch.setattr(operations.ctypes, 'get_errno', lambda: errno.EINVAL)
    monkeypatch.setattr(provider_mounts, 'same_mount', lambda *args: True)
    monkeypatch.setattr(transfer_store, 'mount_identity', lambda path: None)
    source, target = tmp_path / 'source', tmp_path / 'target'
    source.write_text('source retained')
    real_stat = Path.lstat
    def denied(path, *args, **kwargs):
        if path == target:
            raise PermissionError('Target cannot be checked')
        return real_stat(path, *args, **kwargs)
    monkeypatch.setattr(Path, 'lstat', denied)
    with pytest.raises(PermissionError):
        operations.rename_new(source, target)
    assert source.read_text() == 'source retained'


def test_gvfs_provider_detection_limits_rename_to_same_share(monkeypatch):
    from pathlib import Path
    from opencommander import provider_mounts
    monkeypatch.setattr(provider_mounts, '_roots', set())
    data = ('1 0 0:1 / / rw - ext4 /dev/root rw\n'
            '2 1 0:2 / /run/user/1000/gvfs rw - fuse.gvfsd-fuse gvfsd-fuse rw\n'
            '3 2 0:3 / /run/user/1000/gvfs/smb-share:server=test,share=a/nested rw - ext4 /dev/other rw\n')
    real_read = Path.read_text
    monkeypatch.setattr(Path, 'read_text', lambda path, *a, **kw: data if str(path) == '/proc/self/mountinfo' else real_read(path, *a, **kw))
    root = Path('/run/user/1000/gvfs')
    a = root / 'smb-share:server=test,share=a'
    b = root / 'smb-share:server=test,share=b'
    assert provider_mounts.provider_mount(a / 'file') == (a, '2')
    assert provider_mounts.same_mount(a / 'temporary/file', a / 'final')
    assert not provider_mounts.same_mount(a / 'file', b / 'file')
    assert not provider_mounts.same_mount(a / 'file', a / 'nested/file')
    assert provider_mounts.rclone_mount(a / 'file') is None
    assert provider_mounts.provider_mount(root) is None


def test_cloud_list_direct_metadata_and_cancellation(tmp_path, monkeypatch):
    import json
    import threading
    from types import SimpleNamespace
    from pathlib import Path
    script = tmp_path / 'rclone-fixture'
    script.write_text('#!/usr/bin/python3\nimport json\nprint(json.dumps(['
                      '{"Name":"photo.jpg","IsDir":False,"Size":123,"ModTime":"2026-10-10T10:00:00Z"},'
                      '{"Name":"folder","IsDir":True,"Size":-1,"ModTime":""},'
                      '{"Name":"../escape","IsDir":False,"Size":1}]))\n')
    script.chmod(0o700)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: str(script))
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind='onedrive')
    root = online_ui.mount_path(main.state_dir, profile['id'])
    cancel = threading.Event()
    entries = online_ui.list_cloud(main, profile, root, cancel)
    assert [entry.name for entry in entries] == ['photo.jpg', 'folder']
    assert entries[0].path == root / 'photo.jpg'
    assert entries[0].size == 123 and entries[0].modified > 0
    assert entries[1].size == 0 and entries[1].directory
    cancel.set()
    with pytest.raises(RuntimeError, match='Abgebrochen'):
        online_ui.list_cloud(main, profile, root, cancel)
    cancel.clear()
    from opencommander.cloud_listing import CloudError, CloudListings
    main.cloud_listings = CloudListings()  # Test a first load without a usable cached listing.
    script.write_text('#!/usr/bin/python3\nimport time\ntime.sleep(60)\n')
    with pytest.raises(RuntimeError, match='rechtzeitig'):
        online_ui.list_cloud(main, profile, root, cancel, timeout=.2)
    for reply, auth, label in [('401 unauthorized', False, 'Erneut laden'), ('invalid_grant', True, 'Anmeldung abgelaufen')]:
        main.cloud_listings = CloudListings()
        script.write_text(f'#!/usr/bin/python3\nimport sys\nprint("{reply} SECRET-TOKEN",file=sys.stderr)\nsys.exit(1)\n')
        with pytest.raises(CloudError, match=label) as error:
            online_ui.list_cloud(main, profile, root, cancel)
        assert error.value.authentication == auth and error.value.retryable != auth
        assert 'SECRET-TOKEN' not in str(error.value)


def test_remote_alias_detected_without_probing_provider(tmp_path, monkeypatch):
    from opencommander.filesystem import remote_location
    from pathlib import Path
    mount = tmp_path / 'cloud'
    alias = tmp_path / 'OneDrive'
    alias.symlink_to(mount)
    if os.name == 'nt':
        from opencommander import provider_mounts
        monkeypatch.setattr(provider_mounts, '_roots', {mount})
    data = f'1 0 0:1 / {mount} rw - fuse.rclone oc_fixture: rw\n'
    real_read, real_link = Path.read_text, os.readlink
    monkeypatch.setattr(Path, 'read_text', lambda path, *a, **kw: data if str(path) == '/proc/self/mountinfo' else real_read(path, *a, **kw))
    def readlink(path):
        assert mount != Path(path) and mount not in Path(path).parents, 'Must not probe the provider'
        return real_link(path)
    monkeypatch.setattr(os, 'readlink', readlink)
    assert remote_location(alias / 'folder/photo.jpg')
    assert not remote_location(tmp_path / 'local')


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux Snap mounts')
@pytest.mark.parametrize('already_mounted', [False, True])
def test_snap_mount_reuses_existing_location_without_starting_backend(tmp_path, monkeypatch, already_mounted):
    from opencommander import provider_mounts
    from opencommander.i18n import text

    monkeypatch.setenv('SNAP_NAME', 'opencommander')
    main = SimpleNamespace(state_dir=tmp_path / 'state', language='de')
    config = online_ui.private_config(main.state_dir)
    config.write_text('[oc_fixture]\ntype = dropbox\ntoken = {"access_token":"fixture"}\n')
    previous = config.read_bytes()
    mount = online_ui.mount_path(main.state_dir, 'oc_fixture')
    registered = []
    monkeypatch.setattr(online_ui, 'remote_location', lambda path: path == mount and already_mounted)
    monkeypatch.setattr(provider_mounts, 'register', registered.append)
    monkeypatch.setattr(online_ui.shutil, 'which', lambda *_: pytest.fail('Unexpected FUSE helper lookup'))
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: pytest.fail('Unexpected backend lookup'))
    monkeypatch.setattr(online_ui.subprocess, 'run', lambda *a, **kw: pytest.fail('Unexpected mount process'))
    profile = {'id': 'oc_fixture', 'kind': 'dropbox'}
    if already_mounted:
        assert online_ui.mount_profile(main, profile, threading.Event()) == mount
        assert registered == [mount]
    else:
        with pytest.raises(online_ui.FuseUnavailable) as failure:
            online_ui.mount_profile(main, profile, threading.Event())
        assert str(failure.value) == text('de', 'fuse_snap_unavailable')
        assert not registered
    assert not mount.exists() and config.read_bytes() == previous


def test_parallel_mount_requests_launch_one_daemon(tmp_path, monkeypatch):
    import concurrent.futures
    from opencommander import provider_mounts
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    config = online_ui.private_config(main.state_dir)
    config.write_text('[oc_parallel]\ntype = drive\ntoken = {"access_token":"synthetic-fixture"}\n')
    profile = dict(id='oc_parallel', kind='drive')
    entered, release, mounted = threading.Event(), threading.Event(), threading.Event()
    calls = []
    monkeypatch.setattr(online_ui, 'mount_path', lambda *_: tmp_path / 'mount')
    monkeypatch.setattr(online_ui, 'remote_location', lambda _: mounted.is_set())
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: '/fixture/rclone')
    monkeypatch.setattr(online_ui.shutil, 'which', lambda _: '/fixture/fusermount')
    monkeypatch.setattr(online_ui.server, 'credential_environment', lambda *_: {})
    monkeypatch.setattr(provider_mounts, 'register', lambda *_: None)
    def mount(*args, **kwargs):
        calls.append(args)
        entered.set()
        assert release.wait(5)
        mounted.set()
        return SimpleNamespace(returncode=0)
    monkeypatch.setattr(online_ui.subprocess, 'run', mount)
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        first = pool.submit(online_ui.mount_profile, main, profile, threading.Event())
        assert entered.wait(5)
        second = pool.submit(online_ui.mount_profile, main, profile, threading.Event())
        release.set()
        assert first.result(timeout=5) == second.result(timeout=5)
    assert len(calls) == 1


def test_waiting_for_same_mount_is_independently_cancellable(tmp_path, monkeypatch):
    import concurrent.futures
    main = SimpleNamespace(state_dir=tmp_path)
    profile = dict(id='oc_cancel', kind='drive')
    entered, release = threading.Event(), threading.Event()
    def mount(*args):
        entered.set()
        assert release.wait(5)
        return tmp_path
    monkeypatch.setattr(online_ui, '_mount_profile', mount)
    cancel = threading.Event()
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        first = pool.submit(online_ui.mount_profile, main, profile, threading.Event())
        assert entered.wait(5)
        second = pool.submit(online_ui.mount_profile, main, profile, cancel)
        try:
            cancel.set()
            with pytest.raises(RuntimeError, match='Cancelled'):
                second.result(timeout=1)
        finally:
            release.set()
        assert first.result(timeout=5) == tmp_path


def test_rclone_cache_off_partial_resume(tmp_path):
    from pathlib import Path
    from opencommander.operations import FileEngine, Cancelled
    if not Path('/dev/fuse').exists() or not online_ui.shutil.which('rclone') or not online_ui.shutil.which('fusermount3'):
        pytest.skip('FUSE/rclone unavailable')
    backing = tmp_path / 'backing'
    backing.mkdir()
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    config = online_ui.private_config(main.state_dir)
    config.write_text('[oc_fixture]\ntype = alias\nremote = ' + str(backing) + '\n')
    mount = None
    try:
        mount = online_ui.mount_profile(main, dict(id='oc_fixture', kind='alias'), threading.Event())
        source = tmp_path / 'resume.bin'
        source.write_bytes(b'a' * 1024**2 + b'b' * 1024**2)
        engine = FileEngine(main.state_dir)
        job = engine.transfers.create([source], mount, 'keep')
        def pause(*_):
            engine.pause.set()
            engine.cancel.set()
        engine.progress = pause
        with pytest.raises(Cancelled):
            engine.transfer([source], mount, job_id=job['id'])
        assert engine.transfers.get(job['id'])['status'] == 'paused'
        resumed = FileEngine(main.state_dir)
        resumed.transfer([source], mount, job_id=job['id'])
        assert (backing / source.name).read_bytes() == source.read_bytes()
        assert not resumed.transfers.jobs()
    finally:
        if mount is not None:
            result = subprocess.run(['fusermount3', '-u', str(mount)], capture_output=True, timeout=10)
            assert result.returncode == 0


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux FUSE device labels')
@pytest.mark.parametrize('kind', ['sftp', 'ftp'])
def test_server_mount_has_stable_profile_identity(tmp_path, monkeypatch, kind):
    from pathlib import Path
    from opencommander import cloud_read, provider_mounts

    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind=kind, auth_mode='password', server_login=True, remote_directory='/data')
    config = online_ui.private_config(main.state_dir)
    calls = []
    encodings = iter('abcd')
    monkeypatch.setattr(online_ui.subprocess, 'run', lambda command, **kwargs:
                        calls.append(command) or SimpleNamespace(returncode=0))
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: '/usr/bin/rclone')
    monkeypatch.setattr(online_ui.shutil, 'which', lambda name: '/usr/bin/' + name)
    monkeypatch.setattr(online_ui.server, 'credential_environment', lambda *args:
                        {'RCLONE_CONFIG_OC_FIXTURE_PASS': 'private-' + next(encodings)})
    monkeypatch.setattr(online_ui, 'remote_location', lambda path: bool(calls))
    monkeypatch.setattr(cloud_read, 'server_image_supported', lambda profile: False)
    monkeypatch.setattr(provider_mounts, 'register', lambda path: None)

    def label(host):
        config.write_text(f'[oc_fixture]\ntype = {kind}\nhost = {host}\nuser = fixture\n'
                          f'known_hosts_file = {Path.home() / ".ssh/known_hosts"}\n')
        calls.clear()
        online_ui.mount_profile(main, profile, threading.Event())
        command, = calls
        assert '--devname' in command
        device = command[command.index('--devname') + 1]
        assert device.partition(':')[:2] == ('oc_fixture', ':')
        assert not any(value in device for value in (host, '/data', 'private-'))
        return device

    original = label('server.test')
    assert label('server.test') == original
    assert label('other.test') != original
    profile['remote_directory'] = '/other'
    assert label('server.test') != original


def test_new_mount_limits_retry_wait_without_writeback(tmp_path, monkeypatch):
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    config = online_ui.private_config(main.state_dir)
    config.write_text('[oc_fixture]\ntype = alias\nremote = /tmp\n')
    calls = []
    def launch(command, **kwargs):
        calls.append(command)
        return SimpleNamespace(returncode=0)
    monkeypatch.setattr(online_ui.subprocess, 'run', launch)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: '/usr/bin/rclone')
    monkeypatch.setattr(online_ui.shutil, 'which', lambda name: '/usr/bin/' + name)
    monkeypatch.setattr(online_ui.server, 'credential_environment', lambda *args: {})
    monkeypatch.setattr(online_ui, 'remote_location', lambda path: bool(calls))
    from opencommander import provider_mounts
    monkeypatch.setattr(provider_mounts, 'register', lambda path: None)
    online_ui.mount_profile(main, dict(id='oc_fixture', kind='alias'), threading.Event())
    command = calls[0]
    assert command[command.index('--low-level-retries') + 1] == '2'
    assert command[command.index('--timeout') + 1] == '20s'
    assert command[command.index('--vfs-cache-mode') + 1] == 'off'


@pytest.mark.skipif(os.name == 'nt', reason='Managed WebDAV is enabled on Linux')
@pytest.mark.parametrize('custom_ca', [False, True])
def test_webdav_mount_refuses_endpoint_changes_and_keeps_tls_enabled(tmp_path, monkeypatch, custom_ca):
    main = SimpleNamespace(state_dir=tmp_path / 'state', server_secrets={'oc_fixture': 'webdav-token'})
    config = online_ui.private_config(main.state_dir)
    certificate = tmp_path / 'Own CA.pem'
    monkeypatch.setattr(online_ui.server, 'trusted_ca', lambda path: (str(certificate), 'a' * 64))
    section, extra = online_ui.server.webdav_settings('https://nas.example.org/test/', '', 'token',
                                                      str(certificate) if custom_ca else '')
    profile = dict(id='oc_fixture', kind='webdav', **extra)
    calls = []

    def launch(command, **kwargs):
        calls.append((command, kwargs['env']))
        return SimpleNamespace(returncode=0)

    runtime = online_ui.rclone_runtime
    monkeypatch.setattr(runtime, 'ensure_cloud_backend', lambda cancel: '/fixture/rclone')
    monkeypatch.setattr(online_ui.subprocess, 'run', launch)
    monkeypatch.setattr(online_ui.shutil, 'which', lambda name: '/fixture/' + name)
    monkeypatch.setattr(online_ui, 'remote_location', lambda path: bool(calls))
    from opencommander import provider_mounts
    monkeypatch.setattr(provider_mounts, 'register', lambda path: None)

    online_ui.server.write_config(config, 'oc_fixture', dict(section, url='https://unrelated.example.org/'))
    with pytest.raises(RuntimeError, match='Saved WebDAV configuration changed'):
        online_ui.mount_profile(main, profile, threading.Event())
    assert not calls

    online_ui.server.write_config(config, 'oc_fixture', section)
    assert online_ui.mount_profile(main, profile, threading.Event()) == online_ui.mount_path(main.state_dir, 'oc_fixture')
    (command, env), = calls
    assert command[0] == '/fixture/rclone' and 'oc_fixture:' in command
    assert all(flag in command for flag in online_ui.server.WEBDAV_TLS_FLAGS)
    assert ('--ca-cert' in command) == custom_ca
    if custom_ca:
        assert command[command.index('--ca-cert') + 1] == str(certificate)
        monkeypatch.setattr(online_ui.server, 'trusted_ca', lambda path: (str(certificate), 'b' * 64))
        with pytest.raises(RuntimeError, match='WebDAV CA certificate is missing or changed'):
            online_ui.mount_profile(main, profile, threading.Event())
        assert len(calls) == 1
    assert 'webdav-token' not in str(command) and 'webdav-token' not in config.read_text()
    assert env['RCLONE_CONFIG_OC_FIXTURE_BEARER_TOKEN'] == 'webdav-token'


@pytest.mark.skipif(os.name == 'nt', reason='Linux device name belongs to the FUSE mount')
def test_webdav_password_mount_name_survives_new_password_encoding(tmp_path, monkeypatch):
    from opencommander import provider_mounts, transfer_store

    identifier = 'oc_' + 'a' * 32
    server = online_ui.server
    main = SimpleNamespace(state_dir=tmp_path / 'state', server_secrets={identifier: 'synthetic-password'})
    config = online_ui.private_config(main.state_dir)
    section, options = server.webdav_settings('https://nas.example.org/folder/', 'qa', 'password')
    profile = dict(id=identifier, kind='webdav', **options)
    server.write_config(config, identifier, section)
    root = online_ui.mount_path(main.state_dir, identifier)
    devices, passwords = [], []
    current = {}
    encodings = iter(('first-encoding', 'second-encoding'))

    def launch(command, *, env, **kwargs):
        device = command[command.index('--devname') + 1]
        devices.append(device)
        passwords.append(env[f'RCLONE_CONFIG_{identifier.upper()}_PASS'])
        current.update(root=str(root), filesystem='fuse.rclone', device=device)
        return SimpleNamespace(returncode=0)

    binary = '/fixture/rclone'
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda cancel: binary)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: binary)
    monkeypatch.setattr(online_ui.shutil, 'which', lambda name: '/fixture/' + name)
    monkeypatch.setattr(server, 'obscure', lambda *_: next(encodings))
    monkeypatch.setattr(online_ui.subprocess, 'run', launch)
    monkeypatch.setattr(online_ui, 'remote_location', lambda path: bool(current))
    monkeypatch.setattr(provider_mounts, 'register', lambda path: None)
    monkeypatch.setattr(transfer_store, 'mount_identity', lambda path: current or None)

    assert online_ui.mount_profile(main, profile, threading.Event()) == root
    scope = server.webdav_recovery_scope(main.state_dir, root)
    assert scope
    current.clear()
    assert online_ui.mount_profile(main, profile, threading.Event()) == root
    assert server.webdav_recovery_scope(main.state_dir, root) == scope
    assert passwords == ['first-encoding', 'second-encoding']
    assert len(devices) == 2 and devices[0] == devices[1]
    assert not any(value in devices[0] for value in ('synthetic-password', *passwords))
    assert server.webdav_device(identifier, dict(section, user='other')) != devices[0]
    assert server.webdav_device(identifier, dict(section, url='https://nas.example.org/elsewhere/')) != devices[0]
    assert server.webdav_device(identifier, section, 'b' * 64) != devices[0]


def test_ftps_mount_uses_the_pinned_ca_on_the_current_platform(tmp_path, monkeypatch):
    from opencommander import provider_mounts, windows_mounts

    main = SimpleNamespace(state_dir=tmp_path / 'state')
    config = online_ui.private_config(main.state_dir)
    certificate = tmp_path / 'Test CA.pem'
    server = online_ui.server
    monkeypatch.setattr(server, 'trusted_ca', lambda path: (str(certificate), 'a' * 64))
    section, extra = server.settings('ftps', 'nas.example.org', 21, 'test', 'password',
                                     ca_certificate=str(certificate))
    profile = dict(id='oc_fixture', kind='ftps', **extra)
    server.write_config(config, profile['id'], section)
    calls = []

    def launch(command, **_kwargs):
        calls.append(command)
        return SimpleNamespace(returncode=0)

    def launch_windows(main, profile, cancel, *, security_flags):
        calls.append(security_flags)
        return online_ui.mount_path(main.state_dir, profile['id'])

    monkeypatch.setattr(windows_mounts, 'mount_profile', launch_windows)
    monkeypatch.setattr(online_ui.subprocess, 'run', launch)
    monkeypatch.setattr(online_ui.shutil, 'which', lambda name: '/fixture/' + name)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: '/fixture/rclone')
    monkeypatch.setattr(server, 'credential_environment', lambda *_: {})
    monkeypatch.setattr(online_ui, 'remote_location', lambda path: bool(calls))
    monkeypatch.setattr(provider_mounts, 'register', lambda path: None)
    assert online_ui.mount_profile(main, profile, threading.Event()) == online_ui.mount_path(main.state_dir, profile['id'])
    [command] = calls
    assert all(flag in command for flag in server.FTPS_TLS_FLAGS)
    assert command[command.index('--ca-cert') + 1] == str(certificate)

    monkeypatch.setattr(server, 'trusted_ca', lambda path: (str(certificate), 'b' * 64))
    with pytest.raises(RuntimeError, match='FTPS CA certificate is missing or changed'):
        online_ui.mount_profile(main, profile, threading.Event())
    assert calls == [command]
