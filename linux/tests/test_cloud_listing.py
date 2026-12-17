import concurrent.futures
import json
import os
import threading
import time
from types import SimpleNamespace

import pytest

from opencommander import cloud_listing, online_ui
from opencommander.cloud_listing import CloudError, CloudListings


class FastCancel(threading.Event):
    def wait(self, timeout=None):
        return self.is_set()


def test_cloud_listing_distinguishes_google_native_documents_from_binary_files(tmp_path, monkeypatch):
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind='drive')
    root = online_ui.mount_path(main.state_dir, profile['id'])
    config = online_ui.private_config(main.state_dir)
    config.write_text('[oc_fixture]\ntype = drive\n')
    rows = [dict(Name=name, Path=name, ID=f'object_{i}', IsDir=False, Size=size)
            for i, (name, size) in enumerate([('Native.docx', -1), ('Ordinary.docx', 0)])]
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing, 'query', lambda *a, **kw: rows)
    native, binary = online_ui.list_cloud(main, profile, root, threading.Event())
    assert native.google_native and native.cloud_stamp[3] == -1
    assert not binary.google_native and binary.cloud_stamp[3] == 0


@pytest.mark.parametrize('stable', [True, False])
def test_cloud_listing_rechecks_identity_after_token_refresh(tmp_path, monkeypatch, stable):
    from opencommander import cloud_trash

    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind='onedrive')
    root = online_ui.mount_path(main.state_dir, profile['id'])
    config = online_ui.private_config(main.state_dir)
    original = '[oc_fixture]\ntype = onedrive\ndrive_id = fixture\n'
    config.write_text(original + 'token = OLD_FIXTURE\n')
    calls = []

    def query(*args, **kwargs):
        calls.append(1)
        if len(calls) == 1 or not stable:
            config.write_text(original + f'token = NEW_FIXTURE_{len(calls)}\n')
        name = 'old-result' if len(calls) == 1 else 'verified-result'
        return [dict(Name=name, Path=name, ID=name, IsDir=False, Size=12)]

    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing, 'query', query)
    if stable:
        entry, = online_ui.list_cloud(main, profile, root, threading.Event())
        assert entry.name == 'verified-result'
        assert entry.cloud_stamp[0] == cloud_trash.configuration_digest(config, 'oc_fixture:', 'onedrive')
    else:
        with pytest.raises(CloudError, match='Cloud connection changed') as error:
            online_ui.list_cloud(main, profile, root, threading.Event())
        assert error.value.retryable and not error.value.authentication
    assert len(calls) == 2


def test_saved_onedrive_listing_retries_rejected_access_token(tmp_path, monkeypatch):
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind='onedrive')
    root = online_ui.mount_path(main.state_dir, profile['id'])
    config = online_ui.private_config(main.state_dir)
    session = '[oc_fixture]\ntype = onedrive\ndrive_id = fixture\ntoken = SAVED_FIXTURE\n'
    config.write_text(session)
    calls = []

    def query(*args, **kwargs):
        calls.append(1)
        if len(calls) == 1:
            raise cloud_listing.provider_error('401 Unauthorized InvalidAuthenticationToken')
        return [dict(Name='photo.jpg', Path='photo.jpg', ID='file-id', IsDir=False, Size=12)]

    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing, 'query', query)
    entry, = online_ui.list_cloud(main, profile, root, FastCancel())
    assert entry.name == 'photo.jpg' and entry.cloud_stamp
    assert len(calls) == 2 and config.read_text() == session


@pytest.mark.skipif(os.name == 'nt', reason='Exercises the Linux FUSE mount subprocess')
@pytest.mark.parametrize('message,authentication', [('401 Unauthorized', False), ('invalid_grant', True)])
def test_saved_onedrive_mount_preserves_provider_failure_category(tmp_path, monkeypatch, message, authentication):
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind='onedrive')
    config = online_ui.private_config(main.state_dir)
    session = ('[oc_fixture]\ntype = onedrive\ndrive_id = fixture\ndrive_type = personal\n'
               'token = {"access_token":"fixture"}\n')
    config.write_text(session)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(online_ui.shutil, 'which', lambda name: name)
    monkeypatch.setattr(online_ui, 'remote_location', lambda _: False)
    monkeypatch.setattr(online_ui.subprocess, 'run', lambda *a, **kw: SimpleNamespace(
        returncode=1, stderr=f'{message} PRIVATE_FIXTURE'.encode()))

    with pytest.raises(CloudError) as error:
        online_ui.mount_profile(main, profile, threading.Event())
    assert error.value.authentication is authentication
    assert error.value.retryable is not authentication
    assert 'PRIVATE_FIXTURE' not in str(error.value) and config.read_text() == session


@pytest.mark.parametrize('kind', ['drive', 'onedrive', 'dropbox', 'iclouddrive'])
def test_first_cloud_listing_recovers_after_provider_rate_limits(tmp_path, monkeypatch, kind):
    script = tmp_path / 'rclone'
    counter = tmp_path / 'calls'
    script.write_text('#!/usr/bin/python3\nfrom pathlib import Path\nimport sys,json\n'
                      f'p=Path({str(counter)!r})\n'
                      'n=int(p.read_text()) if p.exists() else 0\np.write_text(str(n+1))\n'
                      'if n<2:\n print("403 Quota exceeded RATE_LIMIT_EXCEEDED PRIVATE_FIXTURE",file=sys.stderr)\n sys.exit(1)\n'
                      'print(json.dumps([{"Name":"photo.jpg","IsDir":False,"Size":12}]))\n')
    script.chmod(0o700)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: str(script))
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind=kind)
    root = online_ui.mount_path(main.state_dir, profile['id'])
    rows = online_ui.list_cloud(main, profile, root, FastCancel())
    assert [row.name for row in rows] == ['photo.jpg'] and not rows.warning
    assert counter.read_text() == '3'


def test_cache_survives_quota_cooldown_and_recovers_but_never_hides_auth_error(monkeypatch):
    listing = CloudListings()
    calls = []
    clock = [100.0]
    monkeypatch.setattr(cloud_listing.time, 'monotonic', lambda: clock[0])
    responses = [[{'Name': 'old'}], CloudError('Provider rate limit', True),
                 [{'Name': 'new'}], CloudError('Sign in again')]
    def query(*args):
        calls.append(1)
        value = responses.pop(0)
        if isinstance(value, Exception):
            raise value
        return value
    monkeypatch.setattr(cloud_listing, 'query', query)
    assert listing.read('drive', [], threading.Event())[0]['Name'] == 'old'
    clock[0] += 5
    stale = listing.read('drive', [], threading.Event())
    assert stale[0]['Name'] == 'old' and 'Gespeicherte Dateiliste' in stale.warning
    assert listing.read('drive', [], threading.Event()).warning and len(calls) == 2
    clock[0] += 11
    fresh = listing.read('drive', [], threading.Event())
    assert fresh[0]['Name'] == 'new' and not fresh.warning
    clock[0] += 1
    with pytest.raises(CloudError, match='Sign in again'):
        listing.read('drive', [], threading.Event())
    assert not listing.cache


def test_parallel_panes_share_one_request_and_wait_can_be_cancelled(monkeypatch):
    listing = CloudListings()
    started, release, queued = threading.Event(), threading.Event(), threading.Event()
    calls = []
    def query(*args):
        calls.append(1)
        started.set()
        assert release.wait(3)
        return [{'Name': 'photo'}]
    monkeypatch.setattr(cloud_listing, 'query', query)
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        first = pool.submit(listing.read, 'drive', [], threading.Event())
        assert started.wait(3)
        def read():
            queued.set()
            return listing.read('drive', [], threading.Event())
        second = pool.submit(read)
        assert queued.wait(3)
        cancel = threading.Event()
        third = pool.submit(listing.read, 'drive', [], cancel)
        cancel.set()
        with pytest.raises(RuntimeError, match='Abgebrochen'):
            third.result(3)
        release.set()
        assert first.result(3) == second.result(3) == [{'Name': 'photo'}]
    assert len(calls) == 1


def test_exhausted_rate_limit_is_bounded_and_never_repeated_during_cooldown(monkeypatch):
    listing = CloudListings()
    calls = []
    def limited(*args):
        calls.append(1)
        raise cloud_listing.provider_error('403 rateLimitExceeded PRIVATE_FIXTURE')
    monkeypatch.setattr(cloud_listing, 'query', limited)
    for _ in range(2):
        with pytest.raises(CloudError, match='begrenzt') as error:
            listing.read('drive', [], FastCancel())
        assert 'PRIVATE_FIXTURE' not in str(error.value)
    assert len(calls) == 3


def test_cancel_during_retry_wait_does_not_restart_query(monkeypatch):
    started = threading.Event()
    calls = []
    def query(*args):
        started.set()
        calls.append(1)
        raise CloudError('Temporary error', True)
    monkeypatch.setattr(cloud_listing, 'query', query)
    cancel = threading.Event()
    with concurrent.futures.ThreadPoolExecutor(1) as pool:
        task = pool.submit(CloudListings().read, 'drive', [], cancel)
        assert started.wait(3)
        cancel.set()
        with pytest.raises(RuntimeError, match='Abgebrochen'):
            task.result(3)
    assert len(calls) == 1


@pytest.mark.parametrize('message,retryable,authentication', [('429 Too Many Requests', True, False),
    ('403 rateLimitExceeded', True, False), ('503 Service Unavailable', True, False),
    ('Post "https://api.example.invalid/list": Service Unavailable', True, False),
    ('403 permission denied', False, False), ('401 Unauthorized', True, False),
    ('401 Unauthorized: invalid_grant', False, True), ('refresh token expired', False, True),
    ("pcloud error: Invalid 'access_token' provided. (2094)", False, True),
    ("pcloud error: Revoked 'access_token' provided, you need to re-authorize the application. (2095)", False, True),
    ("pcloud error: Invalid 'client_id'. (2095)", False, False)])
def test_provider_errors_distinguish_throttling_from_permissions_and_login(message, retryable, authentication):
    error = cloud_listing.provider_error(message + ' PRIVATE_FIXTURE')
    assert error.retryable is retryable and error.authentication is authentication
    assert 'PRIVATE_FIXTURE' not in str(error)


def test_own_google_client_is_private_preserves_other_profiles_and_invalidates_old_token(tmp_path):
    import configparser
    import stat
    config = online_ui.private_config(tmp_path / 'state')
    config.write_text('[oc_drive]\ntype = drive\ntoken = OLD_FIXTURE\nroot_folder_id = folder-id\n'
                      '[oc_other]\ntype = onedrive\ntoken = UNRELATED_FIXTURE\n')
    # Deliberately synthetic values; never authenticate a real account in this test.
    client = 'fixture.apps.googleusercontent.com'
    secret = 'fixture-client-value'
    online_ui.save_drive_client(config, 'oc_drive', client, secret)
    saved = configparser.ConfigParser(interpolation=None)
    saved.read(config)
    assert saved['oc_drive']['client_id'] == client and saved['oc_drive']['client_secret'] == secret
    assert 'token' not in saved['oc_drive'] and saved['oc_drive']['root_folder_id'] == 'folder-id'
    assert saved['oc_other']['token'] == 'UNRELATED_FIXTURE'
    from desktop_test_support import assert_private_file
    assert_private_file(config)
    with pytest.raises(ValueError):
        online_ui.save_drive_client(config, 'oc_other', client, secret)
    with pytest.raises(ValueError):
        online_ui.save_drive_client(config, 'oc_drive', client, '')


def test_mutation_invalidates_old_list_and_cooldown(monkeypatch):
    listing = CloudListings()
    responses = [[{'Name': 'deleted.txt'}], CloudError('Rate limited', True), []]
    def query(*args):
        value = responses.pop(0)
        if isinstance(value, Exception):
            raise value
        return value
    monkeypatch.setattr(cloud_listing, 'query', query)
    assert listing.read('dropbox', [], threading.Event())
    stale = listing.read('dropbox', [], threading.Event())
    assert stale.warning
    listing.invalidate()
    assert not listing.read('dropbox', [], threading.Event())
    assert not responses


def test_sequential_refreshes_are_not_coalesced_when_clock_ticks_match(monkeypatch):
    listing = CloudListings()
    monkeypatch.setattr(cloud_listing.time, 'monotonic', lambda: 123.0)
    calls = []
    def query(*args):
        calls.append(1)
        return [{'Name': str(len(calls))}]
    monkeypatch.setattr(cloud_listing, 'query', query)
    assert listing.read('drive', [], threading.Event())[0]['Name'] == '1'
    assert listing.read('drive', [], threading.Event())[0]['Name'] == '2'


def test_inflight_listing_before_deletion_cannot_restore_removed_file(monkeypatch):
    listing = CloudListings()
    entered, release = threading.Event(), threading.Event()
    calls = []
    def query(*args):
        calls.append(1)
        if len(calls) == 1:
            entered.set()
            assert release.wait(3)
            return [{'Name': 'deleted.txt'}]
        return []
    monkeypatch.setattr(cloud_listing, 'query', query)
    with concurrent.futures.ThreadPoolExecutor(1) as pool:
        request = pool.submit(listing.read, 'dropbox', [], threading.Event())
        assert entered.wait(3)
        listing.invalidate()
        release.set()
        assert request.result(3) == []
    assert len(calls) == 2
    assert listing.cache['dropbox'][1] == []


def test_google_project_quota_has_actionable_help_and_no_immediate_retries(monkeypatch):
    listing = CloudListings()
    calls = []
    def limited(*args):
        calls.append(1)
        raise cloud_listing.provider_error('403 rateLimitExceeded defaultPerMinutePerProject PRIVATE_FIXTURE')
    monkeypatch.setattr(cloud_listing, 'query', limited)
    for _ in range(2):
        with pytest.raises(CloudError, match='Google-Client-ID') as error:
            listing.read('google', [], FastCancel())
        assert 'PRIVATE_FIXTURE' not in str(error.value)
        assert error.value.cooldown == 60
    assert len(calls) == 1
