import concurrent.futures
import json
import os
import sys
import threading
import time
from types import SimpleNamespace

import pytest

from opencommander import cloud_listing, online_ui
from opencommander.cloud_listing import CloudError, CloudListings


class FastCancel(threading.Event):
    def wait(self, timeout=None):
        return self.is_set()


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux-managed Dropbox renewal')
@pytest.mark.parametrize('outcome', ['renewed', 'revoked', 'network', 'unavailable', 'replaced'])
def test_dropbox_invalid_access_checks_refresh_before_prompt(tmp_path, monkeypatch, outcome):
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind='dropbox')
    root = online_ui.mount_path(main.state_dir, profile['id'])
    config = online_ui.private_config(main.state_dir)
    token = dict(access_token='synthetic-old', refresh_token='synthetic-refresh')
    original = '[oc_fixture]\ntype = dropbox\ntoken = ' + json.dumps(token) + '\n'
    config.write_text(original)
    calls = []

    def request(command, *, environment, **kwargs):
        override = environment.get('RCLONE_CONFIG_OC_FIXTURE_TOKEN')
        calls.append(bool(override))
        assert 'synthetic-' not in str(command)
        if len(calls) == 1:
            if outcome == 'replaced':
                config.write_text(original.replace('synthetic-old', 'synthetic-new'))
            if outcome == 'unavailable':
                config.unlink()
            return SimpleNamespace(returncode=1, stderr='{"error_summary":"invalid_access_token/"}')
        if override:
            assert json.loads(override) == dict(token, expiry='2000-01-01T00:00:00Z')
        if outcome in ('revoked', 'network'):
            reason = 'invalid_grant' if outcome == 'revoked' else '503 Service Unavailable'
            return SimpleNamespace(returncode=1, stderr=reason)
        if override:
            config.write_text(original.replace('synthetic-old', 'synthetic-new'))
        name = 'pending' if override else 'invalid_access_token'
        row = dict(Name=name, Path=name, IsDir=True, Size=0, ID='object')
        return SimpleNamespace(returncode=0, stdout=json.dumps([row]))

    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing.provider_process, 'run', request)
    if outcome == 'renewed':
        item, = online_ui.list_cloud(main, profile, root, FastCancel())
        assert item.name == 'invalid_access_token' and calls == [False, True, False]
        assert config.read_text() == original.replace('synthetic-old', 'synthetic-new')
    else:
        with pytest.raises(CloudError) as failure:
            online_ui.list_cloud(main, profile, root, FastCancel())
        assert failure.value.authentication == (outcome == 'revoked')
        assert 'synthetic-' not in str(failure.value)
        if outcome in ('replaced', 'unavailable'):
            assert calls == [False]
        else:
            assert calls[:2] == [False, True] and calls.count(True) == 1
            assert config.read_text() == original


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux-managed account status')
@pytest.mark.parametrize('kind,rejection', [('dropbox', 'invalid_access_token/'),
                                            ('drive', 'googleapi: Error 401: Invalid Credentials'),
                                            ('onedrive', '401 Unauthorized')])
@pytest.mark.parametrize('response,expected', [('ok', 'active'), ('invalid_grant', 'repair'),
                                                ('503 Service Unavailable', 'unavailable')])
def test_status_checks_renewal_before_login(tmp_path, monkeypatch, kind, rejection, response, expected):
    from opencommander import connections_ui

    config = online_ui.private_config(tmp_path)
    token = dict(access_token='synthetic', refresh_token='synthetic-refresh')
    config.write_text(f'[oc_fixture]\ntype = {kind}\ndrive_id = qa\ndrive_type = personal\n'
                      f'token = {json.dumps(token)}\n')
    profile = dict(id='oc_fixture', kind=kind)
    calls = []

    def request(command, *, environment, **kwargs):
        assert 'about' in command and 'lsjson' not in command
        override = environment.get('RCLONE_CONFIG_OC_FIXTURE_TOKEN')
        calls.append(bool(override))
        if not override:
            return SimpleNamespace(returncode=1, stderr=rejection)
        assert json.loads(override) == dict(token, expiry='2000-01-01T00:00:00Z')
        return SimpleNamespace(returncode=int(response != 'ok'), stderr=response, stdout='{"used":10}')

    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing.provider_process, 'run', request)
    assert connections_ui.check_cloud(config, profile, threading.Event()) == expected
    assert calls == [False, True]


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux-managed Dropbox status')
@pytest.mark.parametrize('outcome', ['revoked', 'network', 'new_session'])
def test_status_rejection_only_retires_probed_session(tmp_path, monkeypatch, outcome):
    from opencommander import connections_ui

    config = online_ui.private_config(tmp_path)
    profile = dict(id='oc_fixture', kind='dropbox')
    config.write_text('[oc_fixture]\ntype = dropbox\ntoken = {"access_token":"synthetic"}\n')
    cache = CloudListings()
    main = SimpleNamespace(cloud_listings=cache)
    scope = str(config), profile['id']
    _, session = cache.binding(scope, lambda: 'original')
    _, other = cache.binding((str(config), 'oc_second'), lambda: 'second')
    cancel = threading.Event()
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')

    def request(command, **kwargs):
        if 'about' not in command:
            return SimpleNamespace(returncode=0, stdout='[{"Name":"folder"}]')
        if outcome == 'new_session':
            cache.binding(scope, lambda: 'renewed')
        reason = '503 Service Unavailable' if outcome == 'network' else 'invalid_grant'
        return SimpleNamespace(returncode=1, stderr=reason)

    monkeypatch.setattr(cloud_listing.provider_process, 'run', request)
    for generation in (session, other):
        for key in ('root', 'child'):
            cache.read(key, ['lsjson'], cancel, retired=generation, kind='dropbox')
    assert len(cache.cache) == 4
    status = connections_ui.check_cloud(config, profile, cancel, main)
    assert status == ('unavailable' if outcome == 'network' else 'repair')
    assert not other.is_set() and cache.bindings[(str(config), 'oc_second')][1] is other
    assert session.is_set() == (outcome != 'network')
    assert len(cache.cache) == (4 if outcome == 'network' else 2)
    if outcome == 'new_session':
        assert cache.bindings[scope][0] == 'renewed' and not cache.bindings[scope][1].is_set()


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


@pytest.mark.parametrize('metadata', [{}, {'icloud-etag': ' '}, {'icloud-etag': 42}])
def test_icloud_thumbnail_needs_a_server_revision_for_cross_listing_cache(tmp_path, monkeypatch, metadata):
    from opencommander.media import ThumbnailCache

    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind='iclouddrive')
    root = online_ui.mount_path(main.state_dir, profile['id'])
    config = online_ui.private_config(main.state_dir)
    config.write_text('[oc_fixture]\ntype = iclouddrive\nservice = drive\n')
    row = dict(Name='Photo.png', Path='Photo.png', ID='FILE::fixture', IsDir=False,
               Size=12, ModTime='2026-01-01T00:00:00Z', Metadata={'icloud-etag': 'first'})
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing, 'query', lambda *args, **kwargs: [row.copy()])
    pane = SimpleNamespace(number=1, generation=1)

    def listed_key():
        entry, = online_ui.list_cloud(main, profile, root, threading.Event())
        assert entry.cloud_stamp[1] == row['ID']
        return ThumbnailCache.key(entry, pane)

    first = listed_key()
    pane.generation += 1
    assert listed_key() == first
    row['Metadata'] = {'icloud-etag': 'second'}
    assert listed_key() != first

    row['Metadata'] = metadata
    unverified = listed_key()
    assert listed_key() == unverified
    pane.generation += 1
    assert listed_key() != unverified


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


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux-managed rclone renewal')
@pytest.mark.parametrize('kind,diagnostic', [
    ('onedrive', 'InvalidAuthenticationToken: Fixture rejected'),
    ('dropbox', 'expired_access_token/'),
    ('drive', 'googleapi: Error 401, Invalid Credentials, authError'),
    ('drive', 'googleapi: Error 401: Synthetic invalid credentials\nMore details:\nReason: authError'),
])
def test_listing_renews_rejected_access_once_then_offers_sign_in(tmp_path, monkeypatch, kind, diagnostic):
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind=kind)
    root = online_ui.mount_path(main.state_dir, profile['id'])
    config = online_ui.private_config(main.state_dir)
    saved_token = dict(access_token='FIXTURE_ACCESS', refresh_token='FIXTURE_REFRESH', expiry='2099-01-01T00:00:00Z')
    original = f'[oc_fixture]\ntype = {kind}\ntoken = {json.dumps(saved_token)}\n'
    config.write_text(original)
    overrides = []

    def rejected(command, *, environment, **kwargs):
        override = environment.get('RCLONE_CONFIG_OC_FIXTURE_TOKEN')
        overrides.append(json.loads(override) if override else None)
        assert 'FIXTURE_ACCESS' not in command and 'FIXTURE_REFRESH' not in command
        return SimpleNamespace(returncode=1, stderr=diagnostic, stdout='')

    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing.provider_process, 'run', rejected)
    with pytest.raises(CloudError, match='Sign in again') as failure:
        online_ui.list_cloud(main, profile, root, FastCancel())
    assert failure.value.authentication and not failure.value.retryable
    assert overrides == [None, dict(saved_token, expiry='2000-01-01T00:00:00Z')]
    assert config.read_text() == original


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
    if kind == 'iclouddrive':
        online_ui.private_config(main.state_dir).write_text('[oc_fixture]\ntype = iclouddrive\nservice = drive\n')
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
    ('Failed to lsjson: invalid_access_token', False, True),
    ('HTTP 401 Unauthorized: invalid_access_token', False, True),
    ('{"error_summary":"invalid_access_token/"}', False, True),
    ('{"error":"invalid_grant"}', False, True),
    ('Failed to lsjson: expired_access_token', True, False),
    ("token expired and there's no refresh token - manually refresh with rclone config reconnect", False, True),
    ("pcloud error: Invalid 'access_token' provided. (2094)", False, True),
    ("pcloud error: Revoked 'access_token' provided, you need to re-authorize the application. (2095)", False, True),
    ("pcloud error: Invalid 'client_id'. (2095)", False, False)])
def test_provider_errors_distinguish_throttling_from_permissions_and_login(message, retryable, authentication):
    error = cloud_listing.provider_error(message + ' PRIVATE_FIXTURE')
    assert error.retryable is retryable and error.authentication is authentication
    assert 'PRIVATE_FIXTURE' not in str(error)


@pytest.mark.parametrize('detail, retryable', [
    ("couldn't list files: serviceNotAvailable: Service unavailable", True),
    ("couldn't list files: ServiceNotAvailable: Try again later", True),
    ("couldn't list files: accessDenied: serviceNotAvailable.txt", False),
    ("directory serviceNotAvailable: directory not found", False),
])
def test_onedrive_service_not_available(detail, retryable):
    message = 'ERROR : error listing: ' + detail
    error = cloud_listing.provider_error(message, kind='onedrive')
    assert error.retryable is retryable
    assert not error.authentication
    assert detail not in str(error)
    assert not cloud_listing.provider_error(message, kind='drive').retryable


def test_onedrive_activity_limit_without_numeric_status():
    detail = "couldn't list files: activityLimitReached: Try later"
    error = cloud_listing.provider_error(detail, kind='onedrive')
    assert error.retryable and 'Provider rate limit' in str(error)
    assert not cloud_listing.provider_error(detail, kind='drive').retryable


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


def test_trash_absence_requires_a_new_complete_listing_from_the_same_account(tmp_path):
    listings = CloudListings()
    item = tmp_path / 'Original.txt'
    stamp = ('account', 'id')
    listings.request_serial = 4
    listings.note_provider_trash(item, stamp)
    fresh = cloud_listing.CloudRows([], request_id=5)
    # Neither another folder nor another login at the same path can clear it.
    assert not listings.trash_snapshot(tmp_path.parent, 'account', fresh)
    assert not listings.trash_snapshot(tmp_path, 'other', fresh)
    for rows in (cloud_listing.CloudRows([]), cloud_listing.CloudRows([], request_id=4),
                 cloud_listing.CloudRows([], 'stale', request_id=5),
                 cloud_listing.CloudRows([{}], request_id=5),
                 cloud_listing.CloudRows([{'Name': item.name}], request_id=5)):
        assert listings.trash_snapshot(tmp_path, 'account', rows) == {item: stamp}
    listings.trash_snapshot(tmp_path, 'account', fresh)
    assert not listings.trash_snapshot(tmp_path, 'account', cloud_listing.CloudRows([]))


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
        with pytest.raises(CloudError, match='Anfragelimit') as error:
            listing.read('google', [], FastCancel())
        assert 'PRIVATE_FIXTURE' not in str(error.value)
        assert error.value.cooldown == 60
    assert len(calls) == 1


@pytest.mark.parametrize('diagnosis,category', [
    ('trust token expired, please reauth', 'expired'),
    ('missing PCS cookies', 'web_access'),
    ('requestPCS: timed out waiting for device approval after 5 minutes', 'web_access'),
    ('requestPCS(drive): timed out waiting for device approval', 'web_access'),
    ('requestPCS: missing webauth cookie', 'web_access'),
    ('requestPCS(drive): missing webauth cookie', 'web_access'),
    ('requestPCS(drive): server returned success but cookies still missing', 'web_access'),
    ('requestPCS: HTTP error 503', 'unavailable'),
    ('requestPCS(drive): HTTP 503 Service Unavailable', 'unavailable'),
    ('requestPCS: dial tcp example.invalid:503: connection refused', 'network'),
    ('requestPCS(drive): network is unreachable', 'network'),
    ('validateSession failed: HTTP error 421', 'expired'),
    ('validateSession failed: HTTP 421 {"reason":"Misdirected Request"}', 'failed'),
    ('HTTP 421: {"reason":"Not an invalid global session"}', 'failed'),
    ('HTTP 421: {"reason":"Invalid global session"}', 'expired'),
    ('HTTP 421: {"reason":"Misdirected Request"}', 'failed'),
    ('HTTP 421', 'failed'),
    ('requestPCS: unexpected reply', 'failed'),
])
def test_icloud_pcs_login_and_list_errors(tmp_path, monkeypatch, diagnosis, category):
    from opencommander.cloud_config import ICloudLoginError
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind='iclouddrive')
    root = online_ui.mount_path(main.state_dir, profile['id'])
    online_ui.private_config(main.state_dir).write_text('[oc_fixture]\ntype = iclouddrive\n')
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    reply = SimpleNamespace(returncode=0, stderr='', stdout='[{"Name":"old.txt","IsDir":false,"Size":1}]')
    monkeypatch.setattr(cloud_listing.provider_process, 'run', lambda *args, **kwargs: reply)
    assert online_ui.list_cloud(main, profile, root, FastCancel())[0].name == 'old.txt'
    reply.returncode = 1
    reply.stderr = diagnosis + '\nfixture-private'
    login = ICloudLoginError(reply.stderr)
    assert login.key == 'icloud_error_' + category and 'fixture-private' not in str(login)
    if category in ('unavailable', 'network'):
        rows = online_ui.list_cloud(main, profile, root, FastCancel())
        assert rows.warning and 'fixture-private' not in rows.warning
        assert 'Webzugriff' not in rows.warning
    else:
        with pytest.raises(CloudError) as caught:
            online_ui.list_cloud(main, profile, root, FastCancel())
        assert caught.value.authentication == (category != 'failed')
        assert 'fixture-private' not in str(caught.value)
        if category != 'failed':
            assert str(login) == str(caught.value)
        assert not main.cloud_listings.cache
    assert 'iCloud' not in str(cloud_listing.provider_error(reply.stderr))


@pytest.mark.parametrize('leave_both', [False, True])
def test_first_reader_leaving_only_stops_unneeded_transport(monkeypatch, leave_both):
    listing = CloudListings()
    started, joined, release = threading.Event(), threading.Event(), threading.Event()
    calls = []

    class WaitingReader(threading.Event):
        def is_set(self):
            joined.set()
            return super().is_set()

    def query(command, stop, deadline):
        calls.append(1)
        started.set()
        assert release.wait(3)
        if stop.is_set():
            raise RuntimeError('Cancelled')
        return [{'Name': 'shared'}]

    monkeypatch.setattr(cloud_listing, 'query', query)
    first, second = threading.Event(), WaitingReader()
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        left = pool.submit(listing.read, 'folder', [], first)
        assert started.wait(3)
        right = pool.submit(listing.read, 'folder', [], second)
        assert joined.wait(3)
        first.set()
        if leave_both:
            second.set()
        release.set()
        with pytest.raises(RuntimeError, match='Cancelled'):
            left.result(3)
        if leave_both:
            with pytest.raises(RuntimeError, match='Cancelled'):
                right.result(3)
            assert not listing.cache
        else:
            assert right.result(3) == [{'Name': 'shared'}]
    assert len(calls) == 1
    assert not listing.readers


def test_distinct_cloud_identities_do_not_keep_each_other_alive(monkeypatch):
    listing = CloudListings()
    gate = threading.Barrier(2)
    first = threading.Event()

    def query(command, stop, deadline):
        gate.wait(3)
        first.set()
        if stop.is_set():
            raise RuntimeError('Cancelled')
        return [{'Name': command[0]}]

    monkeypatch.setattr(cloud_listing, 'query', query)
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        left = pool.submit(listing.read, ('folder', 'first'), ['first'], first)
        right = pool.submit(listing.read, ('folder', 'second'), ['second'], threading.Event())
        with pytest.raises(RuntimeError, match='Cancelled'):
            left.result(4)
        assert right.result(4) == [{'Name': 'second'}]
    assert not listing.readers and ('folder', 'first') not in listing.cache


@pytest.mark.parametrize('name', ['Unauthorized report.txt', '401 report.txt', 'invalid_access_token',
                                   'invalid_grant', 'invalid_access_token report.txt'])
@pytest.mark.parametrize('reason', ['HTTP 403 permission denied', 'object unavailable'])
def test_provider_error_filename_is_not_an_authentication_response(name, reason):
    error = cloud_listing.provider_error(f'ERROR : {name}: Failed to list: {reason} /folder/{name}')
    assert not error.retryable and not error.authentication
    assert name not in str(error) and '/folder/' not in str(error)
    if '403' in reason:
        assert 'Access denied' in str(error)



def test_shared_retry_deadline_is_stable_and_elapsed_retries_reuse_fresh_result(monkeypatch):
    from opencommander.cloud_listing import CloudError, CloudListings

    clock = [100.0]
    calls = []

    def query(*args):
        calls.append(clock[0])
        if len(calls) == 2:
            raise CloudError('offline', True, 10)
        return [{'Name': 'old' if len(calls) == 1 else 'new'}]

    monkeypatch.setattr(cloud_listing.time, 'monotonic', lambda: clock[0])
    monkeypatch.setattr(cloud_listing, 'query', query)
    listing = CloudListings()
    listing.read('one-drive', [], threading.Event())
    clock[0] = 101
    stale = listing.read('one-drive', [], threading.Event())
    clock[0] = 106
    later_pane = listing.read('one-drive', [], threading.Event())
    assert stale.retry_at == later_pane.retry_at == 111
    assert stale[0]['Name'] == later_pane[0]['Name'] == 'old'
    assert len(calls) == 2

    clock[0] = 111
    first = listing.read('one-drive', [], threading.Event(), retry_at=later_pane.retry_at)
    clock[0] = 111.5
    second = listing.read('one-drive', [], threading.Event(), retry_at=later_pane.retry_at)
    assert first == second == [{'Name': 'new'}]
    assert first.retry_at is None and second.retry_at is None
    assert len(calls) == 3
    listing.read('one-drive', [], threading.Event())
    assert len(calls) == 4



@pytest.mark.parametrize('diagnostic,expected', [
    ('Proxy Authentication Required', 'Check the proxy credentials'),
    ('proxyconnect tcp: 407 Proxy Authentication Required', 'Check the proxy credentials'),
    ('tls: failed to verify certificate: x509: certificate signed by unknown authority',
     'Check the server name and certificate chain'),
    ('x509: certificate has expired or is not yet valid', 'Check the server name and certificate chain'),
])
def test_provider_error_proxy_tls(diagnostic, expected):
    error = cloud_listing.provider_error('Post "https://fixture.invalid/QA-PRIVATE-MARKER": '+diagnostic,
                                         kind='onedrive')
    assert expected in str(error)
    assert not error.retryable and not error.authentication
    assert 'QA-PRIVATE-MARKER' not in str(error) and 'fixture.invalid' not in str(error)


@pytest.mark.parametrize('change', ['before', 'during', 'renew', 'legacy', 'legacy-changed'])
def test_saved_icloud_source_checks_account_even_if_item_matches(tmp_path, monkeypatch, change):
    from opencommander import cloud_read, cloud_trash
    from opencommander.operations import SafetyError

    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind='iclouddrive')
    root = online_ui.mount_path(main.state_dir, profile['id'])
    config = online_ui.private_config(main.state_dir)

    def configure(account, session):
        config.write_text('[oc_fixture]\ntype = iclouddrive\nservice = drive\n'
                          f'apple_id = {account}@example.invalid\ncookies = {session}\n')

    configure('first', 'initial-session')
    row = dict(Name='Folder', Path='Folder', ID='FOLDER::fixture#1', IsDir=True, Size=-1,
               Metadata={'icloud-etag': '1'})
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing, 'query', lambda *args, **kwargs: [row.copy()])
    entry, = online_ui.list_cloud(main, profile, root, threading.Event())
    version = json.loads(json.dumps(cloud_read.listed_version(main, profile, entry, directory=True)))
    assert 'first@example.invalid' not in str(version) and 'initial-session' not in str(version)
    if change.startswith('legacy'):
        version.pop('icloud_binding', None)
    if change in ('before', 'legacy-changed'):
        configure('second', 'initial-session')
    if change == 'renew':
        configure('first', 'new-session')
    calls = []

    def fetch(*args, **kwargs):
        calls.append(True)
        if change == 'during':
            configure('second', 'initial-session')
        return [row.copy()]

    monkeypatch.setattr(cloud_listing, 'query', fetch)
    if change in ('legacy', 'renew'):
        cloud_read.verify_version(version, threading.Event())
    else:
        with pytest.raises(SafetyError):
            cloud_read.verify_version(version, threading.Event())
    assert len(calls) == (0 if change in ('before', 'legacy-changed') else 1)


@pytest.mark.parametrize('method,reason', [('Post', 'EOF'), ('Get', 'unexpected EOF'), ('PROPFIND', 'EOF')])
def test_http_transport_eof(method, reason):
    error = cloud_listing.provider_error(f'Failed to list: {method} "https://fixture.invalid/private": {reason}\n')
    assert error.retryable and error.cooldown == 10 and not error.authentication
    assert 'private' not in str(error)


@pytest.mark.parametrize('message', ['directory not found: EOF', 'Failed to read /folder/unexpected EOF',
                                     'Post "https://fixture.invalid": EOF while parsing JSON'])
def test_filename_eof(message):
    assert not cloud_listing.provider_error(message).retryable


@pytest.mark.parametrize('when', ['before', 'after'])
def test_new_configuration_retires_other_folder_requests(tmp_path, monkeypatch, when):
    main = SimpleNamespace(state_dir=tmp_path / 'state', cloud_listings=CloudListings())
    profile = dict(id='oc_fixture', kind='onedrive')
    root = online_ui.mount_path(main.state_dir, profile['id'])
    config = online_ui.private_config(main.state_dir)

    def switch(version):
        config.write_text(f'[oc_fixture]\ntype = onedrive\ndrive_id = {version}\n')

    switch('first')
    calls = []
    held = threading.Event()
    joining = threading.Event()
    release_left = threading.Event()
    release_right = threading.Event()
    old_readers = []

    def query(command, readers, *args, **kwargs):
        folder = command[-1].split(':')[-1]
        version = 'first' if 'first' in config.read_text() else 'second'
        calls.append((folder, version))
        if folder == 'left' and version == 'first':
            old_readers.append(readers)
            held.set()
            assert release_left.wait(5)
        elif folder == 'right' and version == 'first':
            switch('second')
        elif folder == 'right' and version == 'second':
            joining.set()
            assert release_right.wait(5)
        name = folder + '-' + version
        return [dict(Name=name, Path=name, ID=name, IsDir=False, Size=12)]

    def read(folder):
        entry, = online_ui.list_cloud(main, profile, root / folder, threading.Event())
        return entry.name

    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing, 'query', query)
    listings = main.cloud_listings
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        old = pool.submit(read, 'left')
        try:
            assert held.wait(2)
            if when == 'before':
                switch('second')
            right = pool.submit(read, 'right')
            assert joining.wait(2)
            assert old_readers[0].is_set()
            also_right = pool.submit(read, 'right')
            limit = time.monotonic() + 2
            while time.monotonic() < limit:
                with listings.lock:
                    if any(len(group.events) == 2 for group in listings.readers.values()):
                        break
                time.sleep(.01)
            else:
                pytest.fail('Second reader did not join the new request')
            release_right.set()
            assert right.result(2) == also_right.result(2) == 'right-second'
            assert read('left') == 'left-second'
        finally:
            release_left.set()
            release_right.set()
        with pytest.raises(CloudError, match='Cloud connection changed'):
            old.result(2)
    assert calls.count(('left', 'second')) == calls.count(('right', 'second')) == 1
    assert calls.count(('right', 'first')) == int(when == 'after')
    assert read('left') == 'left-second' and read('right') == 'right-second'
    assert all(rows[0]['Name'].endswith('-second') for _, rows in listings.cache.values())


@pytest.mark.parametrize('cached', [True, False])
def test_late_transport_does_not_hold_either_pane_or_replace_retry(monkeypatch, cached):
    listings = CloudListings()
    held, release, delivered = threading.Event(), threading.Event(), threading.Event()
    calls = []

    def query(command, readers, deadline):
        calls.append(command)
        if command == 'late':
            held.set()
            assert release.wait(4)
            delivered.set()
        return [command]

    monkeypatch.setattr(cloud_listing, 'query', query)
    if cached:
        listings.read('folder', 'original', threading.Event())

    def load():
        return listings.read('folder', 'late', threading.Event(), timeout=.25)

    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        try:
            left = pool.submit(load)
            assert held.wait(1)
            right = pool.submit(load)
            if cached:
                first, second = left.result(1), right.result(1)
                assert first == second == ['original']
                assert 'Cached listing' in first.warning and 'Cached listing' in second.warning
                assert first.retry_at == second.retry_at
                assert load().warning
            else:
                for result in (left, right):
                    with pytest.raises(CloudError, match='timed out') as exc:
                        result.result(1)
                    assert exc.value.retryable
            assert calls.count('late') == 1
            # Simulate expiry of the retry delay while the transport is still stuck.
            with listings.lock:
                listings.cooldowns.clear()
            assert listings.read('folder', 'fresh', threading.Event()) == ['fresh']
        finally:
            release.set()
        assert delivered.wait(1)
        assert listings.cache['folder'][1] == ['fresh']


@pytest.mark.parametrize('phase', ['before', 'after'])
def test_account_check_timeout_never_publishes_unverified_rows(tmp_path, monkeypatch, phase):
    from opencommander import cloud_trash

    main = SimpleNamespace(state_dir=tmp_path / 'state', cloud_listings=CloudListings())
    profile = dict(id='oc_fixture', kind='onedrive')
    root = online_ui.mount_path(main.state_dir, profile['id'])
    held, release, finished = threading.Event(), threading.Event(), threading.Event()
    checks, requests = [], []
    version = 'initial'

    def identity(*args):
        if version == 'unverified' and (phase == 'before' or requests):
            checks.append(phase)
            held.set()
            assert release.wait(4)
            finished.set()
            return 'obsolete'
        return 'current'

    def query(*args, **kwargs):
        if version == 'unverified':
            listings = main.cloud_listings
            limit = time.monotonic() + 1
            while time.monotonic() < limit:
                with listings.lock:
                    if any(len(group.events) == 2 for group in listings.readers.values()):
                        break
                time.sleep(.005)
        requests.append(version)
        return [dict(Name=version, Path=version, ID=version, IsDir=False, Size=12)]

    def load():
        return online_ui.list_cloud(main, profile, root, threading.Event(), timeout=.4)

    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash, 'configuration_digest', identity)
    monkeypatch.setattr(cloud_listing, 'query', query)
    assert load()[0].name == 'initial'
    requests.clear()
    version = 'unverified'
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        try:
            left = pool.submit(load)
            right = pool.submit(load)
            assert held.wait(1)
            for reader in (left, right):
                with pytest.raises(CloudError, match='timed out') as exc:
                    reader.result(1)
                assert exc.value.retryable and not exc.value.authentication
            assert checks == [phase]
            assert len(requests) == int(phase == 'after')
            assert all(rows[0]['Name'] == 'initial' for _, rows in main.cloud_listings.cache.values())
            version = 'fresh'
            assert load()[0].name == 'fresh'
        finally:
            release.set()
        assert finished.wait(1)
    assert all(rows[0]['Name'] == 'fresh' for _, rows in main.cloud_listings.cache.values())
    assert all(digest == 'current' for digest, _ in main.cloud_listings.bindings.values())


@pytest.mark.skipif(sys.platform != 'linux', reason='managed Linux OneDrive')
def test_expired_onedrive_shares_renewal_after_timeout(tmp_path, monkeypatch):
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    profile = dict(id='oc_fixture', kind='onedrive')
    root = online_ui.mount_path(main.state_dir, profile['id'])
    config = online_ui.private_config(main.state_dir)
    release = threading.Event()
    entered = threading.Event()
    commands = []

    def save(year):
        token = dict(access_token='fixture', refresh_token='refresh', expiry=f'{year}-01-01T00:00:00Z')
        config.write_text('[oc_fixture]\ntype = onedrive\ndrive_id = fixture\ntoken = ' + json.dumps(token) + '\n')

    def run(command, **kwargs):
        commands.append(command[4])
        if command[4] == 'about':
            entered.set()
            assert release.wait(4)
            save(2099)
            return SimpleNamespace(returncode=0, stdout='{}')
        return SimpleNamespace(returncode=0, stdout='[]')

    save(2001)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing.provider_process, 'run', run)
    try:
        for path in (root, root / 'other'):
            with pytest.raises(CloudError) as error:
                online_ui.list_cloud(main, profile, path, threading.Event(), timeout=.25)
            assert error.value.retryable and entered.is_set()
        assert commands == ['about']
        check, = main.cloud_listings.renewals.values()
    finally:
        release.set()
    check.result.result(timeout=2)
    assert commands == ['about']
    assert online_ui.list_cloud(main, profile, root, threading.Event()) == []
    assert commands == ['about', 'lsjson']


def test_cold_timeout_keeps_original_retry_deadline_on_manual_refresh(monkeypatch):
    clock = time.monotonic()
    monkeypatch.setattr(cloud_listing, 'time', SimpleNamespace(monotonic=lambda: clock))
    calls = []

    def query(*args, **kwargs):
        calls.append(True)
        raise cloud_listing.listing_timeout()

    monkeypatch.setattr(cloud_listing, 'query', query)
    listings = CloudListings()
    with pytest.raises(CloudError, match='Cloud request timed out') as initial:
        listings.read('cold', [], threading.Event(), 1)
    deadline = initial.value.retry_at
    assert deadline == clock + initial.value.cooldown
    clock += 3
    for _ in range(2):
        with pytest.raises(CloudError, match='Cloud request timed out') as again:
            listings.read('cold', [], threading.Event(), 1)
        assert again.value.retry_at == deadline
    assert len(calls) == 1
