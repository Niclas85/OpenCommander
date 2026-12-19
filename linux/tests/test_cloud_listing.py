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


def test_provider_json_uses_utf8_independent_of_system_encoding():
    rows = [{'Name': 'Grüße 日本語.txt', 'Size': 41, 'IsDir': False}]
    payload = json.dumps(rows, ensure_ascii=False).encode('utf-8')
    command = [sys.executable, '-c', f'import sys; sys.stdout.buffer.write({payload!r})']
    assert cloud_listing.query(command, threading.Event(), time.monotonic() + 5) == rows


def test_unverified_onedrive_parent_rejects_listing_without_exposing_provider_output():
    diagnostic = 'Failed to lsjson: OpenCommander: OneDrive listing item has an unverified parent'
    error = cloud_listing.provider_error(diagnostic + ' TEST_PRIVATE_FIXTURE')
    assert not error.retryable
    assert 'unverified folder' in str(error)
    assert 'TEST_PRIVATE_FIXTURE' not in str(error)


@pytest.mark.skipif(os.name != 'nt', reason='Windows bundled iCloud runtime')
def test_icloud_thumbnail_cache_requires_server_revision(tmp_path, monkeypatch):
    from opencommander.media import ThumbnailCache

    row = dict(Name='fixture.png', Size=42, IsDir=False, ID='test-provider-item',
               ModTime='2026-12-08T10:00:00Z', Metadata={'icloud-etag': 'first'})
    warning = ''

    def list_files(*args, **kwargs):
        return cloud_listing.CloudRows([row], warning)

    monkeypatch.setattr(online_ui.rclone_runtime, 'icloud_binary', lambda: 'patched-rclone.exe')
    profile = dict(id='oc_fixture', kind='iclouddrive')
    main = SimpleNamespace(state_dir=tmp_path / 'state', online_profiles=[profile],
                           cloud_listings=SimpleNamespace(read=list_files))
    online_ui.private_config(main.state_dir).write_text('[oc_fixture]\ntype=iclouddrive\n', encoding='utf-8')
    root = online_ui.mount_path(main.state_dir, profile['id'])

    def key():
        return ThumbnailCache.key(online_ui.list_cloud(main, profile, root, FastCancel())[0])

    first = key()
    assert first == key()
    row['Metadata']['icloud-etag'] = 'second'
    second = key()
    assert second != first and second == key()
    warning = 'offline'
    assert key() != second and key() != key()
    warning = ''
    row['Metadata'].clear()
    assert key() != key()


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
    if os.name == 'nt':
        popen = cloud_listing.subprocess.Popen

        def launch_test_script(command, *args, **kwargs):
            if command[0] == str(script):
                command = [sys.executable, *command]
            return popen(command, *args, **kwargs)

        monkeypatch.setattr(cloud_listing.subprocess, 'Popen', launch_test_script)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: str(script))
    profile = dict(id='oc_fixture', kind=kind)
    main = SimpleNamespace(state_dir=tmp_path / 'state', online_profiles=[profile])
    online_ui.private_config(main.state_dir).write_text(f"[oc_fixture]\ntype={kind}\n", encoding='utf-8')
    root = online_ui.mount_path(main.state_dir, profile['id'])
    rows = online_ui.list_cloud(main, profile, root, FastCancel())
    assert [row.name for row in rows] == ['photo.jpg'] and not rows.warning
    assert counter.read_text() == '3'


@pytest.mark.parametrize('stalled', ['before', 'after'])
def test_account_check_deadline_is_shared_and_discards_unverified_rows(monkeypatch, stalled):
    listing = CloudListings()
    provider_reads, checks = [], []
    started, release, finished = (threading.Event() for _ in range(3))
    round_ = 'warmup'
    key = ('drive', 'file')
    timeout = .35

    def identity():
        checks.append(round_)
        if round_ == 'blocked' and (stalled == 'before' or checks.count('blocked') == 2):
            started.set()
            if not release.wait(5):
                raise AssertionError('test probe was not released')
            finished.set()
            return 'old-other-account'
        return 'current-account'

    def query(command, cancel, deadline):
        provider_reads.append(round_)
        return [{'Name': round_ + '.txt'}]

    monkeypatch.setattr(cloud_listing, 'query', query)
    rows = listing.read(key, [], threading.Event(), timeout=timeout, account_identity=identity)
    assert rows == [{'Name': 'warmup.txt'}]
    round_ = 'blocked'
    try:
        with concurrent.futures.ThreadPoolExecutor() as pool:
            first = pool.submit(listing.read, key, [], threading.Event(), timeout, account_identity=identity)
            assert started.wait(1)
            second = pool.submit(listing.read, key, [], threading.Event(), timeout, account_identity=identity)
            for waiting in (first, second):
                with pytest.raises(cloud_listing.CloudAccountCheckError, match='account check timed out'):
                    waiting.result(timeout=2)
        assert checks.count('blocked') == (1 if stalled == 'before' else 2)
        assert provider_reads.count('blocked') == (0 if stalled == 'before' else 1)
        assert key not in listing.cache
        round_ = 'retry'
        rows = listing.read(key, [], threading.Event(), timeout=timeout, account_identity=identity)
        assert rows == [{'Name': 'retry.txt'}] and not rows.warning
        assert provider_reads.count('retry') == 1 and not release.is_set()
    finally:
        release.set()
    assert finished.wait(1)
    assert listing.cache[key].rows == [{'Name': 'retry.txt'}]


@pytest.mark.parametrize('changed', [False, True])
def test_account_check_validates_fallback_after_provider_deadline(monkeypatch, changed):
    backend_expired = False
    account = 'current-account'
    listing = CloudListings()
    key = ('dropbox', 'file')

    def query(command, cancel, deadline):
        nonlocal account
        if backend_expired:
            if changed:
                account = 'different-account'
            time.sleep(max(0, deadline - time.monotonic()) + .01)
            raise cloud_listing.CloudRequestTimeout('Cloud request timed out', True)
        return [{'Name': 'cached.txt'}]

    monkeypatch.setattr(cloud_listing, 'query', query)
    assert listing.read(key, [], threading.Event(), account_identity=lambda: account)
    backend_expired = True
    if changed:
        with pytest.raises(cloud_listing.CloudAccountCheckError, match='account changed'):
            listing.read(key, [], threading.Event(), .1, account_identity=lambda: account)
        assert key not in listing.cache
    else:
        stale = listing.read(key, [], threading.Event(), .1, account_identity=lambda: account)
        assert stale == [{'Name': 'cached.txt'}] and 'Cached listing' in stale.warning


def test_slow_onedrive_renewal_outlives_expired_folder_reads(tmp_path, monkeypatch):
    from opencommander import server_connections
    from pathlib import Path

    remote = 'oc_fixture'
    config = tmp_path / 'rclone.conf'
    expired = {'access_token': 'fixture-old', 'refresh_token': 'fixture-renewal',
               'expiry': '2000-01-01T00:00:00Z'}
    original = dict(type='onedrive', token=json.dumps(expired))
    server_connections.write_config(config, remote, original)
    ready, release = threading.Event(), threading.Event()
    listings = CloudListings()
    renewed = []
    requests = []
    key = ('onedrive', 'config', 'warm')
    cold = ('onedrive', 'config', 'cold')

    def token_identity():
        return server_connections.read_config(config)[remote]['token']

    def about(binary, conf, name, expected, worker, manager, *, force=False):
        assert expected == original
        assert not force
        renewed.append(name)
        ready.set()
        assert release.wait(4)
        assert not worker.cancel.is_set()
        fresh = dict(expired, access_token='fixture-new', refresh_token='fixture-rotated',
                     expiry='2099-01-01T00:00:00Z')
        server_connections.write_config(Path(conf), name, dict(expected, token=json.dumps(fresh)))

    def query(command, cancel, deadline, **kwargs):
        requests.append(command[0])
        name = 'new.txt' if 'fixture-new' in token_identity() else 'old.txt'
        return [{'Name': name}]

    monkeypatch.setattr(cloud_listing, '_renew_oauth_token', about)
    monkeypatch.setattr(cloud_listing, 'query', query)
    assert listings.read(key, ['warm'], threading.Event(), account_identity=token_identity) == [{'Name': 'old.txt'}]
    requests.clear()

    def read(folder):
        return listings.read(folder, [folder[2]], threading.Event(), timeout=.3, account_identity=token_identity,
                             prepare=lambda cancel, deadline: listings.renew_oauth('rclone', config, remote, cancel, deadline,
                                                                                  provider_kind='onedrive'))

    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
            first = pool.submit(read, key)
            assert ready.wait(1)
            shared, new_folder = pool.submit(read, key), pool.submit(read, cold)
            for task in (first, shared):
                result = task.result(timeout=2)
                assert result == [{'Name': 'old.txt'}] and 'Cached listing' in result.warning
                assert 'still being renewed' in result.warning
            with pytest.raises(CloudError, match='still being renewed'):
                new_folder.result(timeout=2)
        assert not requests and renewed == [remote]
    finally:
        release.set()
    assert ready.is_set()
    with listings.lock:
        pending = list(listings.renewals.values())
    for worker in pending:
        assert worker.finished.wait(2)
    assert read(key) == [{'Name': 'new.txt'}]
    assert requests == ['warm'] and renewed == [remote]


@pytest.mark.skipif(os.name != 'nt', reason='Private Windows OneDrive profile renewal')
@pytest.mark.parametrize(('reconnected', 'valid_token'), [(True, True), (False, False)])
def test_onedrive_renewal_preserves_reconnected_session_and_rejects_invalid_token(
        tmp_path, monkeypatch, reconnected, valid_token):
    from pathlib import Path
    from opencommander import server_connections

    config = tmp_path / 'rclone.conf'
    remote = 'oc_fixture'
    token = {'access_token': 'initial', 'refresh_token': 'fixture', 'expiry': '2000-01-01T00:00:00Z'}
    original = {'type': 'onedrive', 'token': json.dumps(token)}
    replacement = dict(original, token=json.dumps(dict(token, refresh_token='reconnected')))
    server_connections.write_config(config, remote, original)

    def query(command, cancel, deadline, **kwargs):
        assert command[3] == 'about' and kwargs['result_type'] is dict
        isolated = Path(command[2])
        assert isolated != config and dict(server_connections.read_config(isolated)[remote]) == original
        new_token = dict(token, access_token='new' if valid_token else '', expiry='2099-01-01T00:00:00Z')
        server_connections.write_config(isolated, remote, dict(original, token=json.dumps(new_token)))
        if reconnected:
            server_connections.write_config(config, remote, replacement)
        return {}

    monkeypatch.setattr(cloud_listing, 'query', query)
    with pytest.raises(CloudError):
        cloud_listing._renew_oauth_token('rclone', config, remote, original,
                                        cloud_listing._TokenRenewal(), CloudListings())
    assert dict(server_connections.read_config(config)[remote]) == (replacement if reconnected else original)
    assert not list(tmp_path.glob('onedrive-renew-*'))


@pytest.mark.skipif(os.name != 'nt', reason='Windows private-profile sharing violations')
@pytest.mark.parametrize('interruption', ['read', 'write', 'binding', 'reconnect', 'cancel'])
def test_onedrive_persists_rotated_grant_after_local_sharing_violation(tmp_path, monkeypatch, interruption):
    from pathlib import Path
    from opencommander import cloud_binding, server_connections

    config = tmp_path / 'rclone.conf'
    remote = 'oc_fixture'
    profile = dict(id=remote, kind='onedrive')
    token = dict(access_token='old', refresh_token='original', expiry='2000-01-01T00:00:00Z')
    original = dict(type='onedrive', token=json.dumps(token))
    refreshed = dict(original, token=json.dumps(dict(token, access_token='new', refresh_token='rotated',
                                                      expiry='2099-01-01T00:00:00Z')))
    replacement = dict(original, token=json.dumps(dict(token, refresh_token='reconnected')))
    read, write = server_connections.read_config, server_connections.write_config
    write(config, remote, original)
    control = dict(type='dropbox', token='{"access_token":"independent"}')
    write(config, 'oc_control', control)
    identity = cloud_binding.check(config, profile)
    renewal = cloud_listing._TokenRenewal()
    provider_calls = []
    failed = []

    def blocked():
        failed.append(interruption)
        if interruption == 'reconnect':
            write(config, remote, replacement)
        if interruption == 'cancel':
            renewal.cancel.set()
        raise OSError(13, 'Sharing violation', str(config), 32)

    def local_read(path, **options):
        if path == config and provider_calls and not failed and interruption == 'read':
            blocked()
        return read(path, **options)

    def local_write(path, identifier, section):
        if path == config and not failed and interruption in ('write', 'reconnect', 'cancel'):
            blocked()
        return write(path, identifier, section)

    save_binding = cloud_binding._write

    def local_binding(path, state):
        if interruption == 'binding' and provider_calls and not failed and 'pending' not in state:
            assert dict(read(config)[remote]) == refreshed
            blocked()
        return save_binding(path, state)

    def query(command, cancel, deadline, **options):
        provider_calls.append(command[3])
        write(Path(command[2]), remote, refreshed)
        return {}

    monkeypatch.setattr(server_connections, 'read_config', local_read)
    monkeypatch.setattr(server_connections, 'write_config', local_write)
    monkeypatch.setattr(cloud_binding, '_write', local_binding)
    monkeypatch.setattr(cloud_listing, 'query', query)

    def renew():
        cloud_listing._renew_oauth_token('rclone', config, remote, original, renewal, CloudListings())

    if interruption == 'reconnect':
        with pytest.raises(cloud_listing.CloudAccountCheckError):
            renew()
        assert dict(read(config)[remote]) == replacement
    elif interruption == 'cancel':
        with pytest.raises(RuntimeError, match='Cancelled'):
            renew()
        assert dict(read(config)[remote]) == original
    else:
        renew()
        assert dict(read(config)[remote]) == refreshed
        assert cloud_binding.check(config, profile) == identity
    assert dict(read(config)['oc_control']) == control
    assert failed == [interruption] and provider_calls == ['about']
    assert not list(tmp_path.glob('onedrive-renew-*'))


@pytest.mark.skipif(os.name != 'nt', reason='Private Windows Google Drive listing renewal')
@pytest.mark.parametrize('outcome', ['renewed', 'revoked', 'reconnected', 'repeated_401', 'rotated_then_401'])
def test_drive_listing_retries_a_rejected_bearer_without_overwriting_a_reconnection(tmp_path, monkeypatch, outcome):
    from pathlib import Path
    from opencommander.cloud_binding import CloudBindingChanged, check
    from opencommander.server_connections import read_config, write_config

    config = tmp_path / 'rclone.conf'
    profile = {'id': 'oc_fixture', 'kind': 'drive'}
    remote = profile['id']
    token = {'access_token': 'old', 'refresh_token': 'original', 'expiry': '2099-01-01T00:00:00Z'}
    original = {'type': 'drive', 'token': json.dumps(token)}
    write_config(config, remote, original)
    relogin = dict(original, token=json.dumps(dict(token, refresh_token='new-account')))
    identity = check(config, profile)
    calls = []

    def query(command, cancel, deadline, **kwargs):
        staged = Path(command[2])
        calls.append(staged)
        if len(calls) == 1:
            assert staged != config
            assert json.loads(read_config(staged)[remote]['token']) == token
            diagnostic = 'invalid_grant' if outcome == 'revoked' else 'googleapi: Error 401: Invalid credentials'
            raise cloud_listing.provider_error(diagnostic)
        assert command[3:] == ['lsjson', remote + ':folder']
        assert str(json.loads(read_config(staged)[remote]['token'])['expiry']) == '1970-01-01T00:00:00Z'
        refreshed = {'access_token': 'fresh', 'expiry': '2099-01-02T00:00:00Z'}
        if outcome != 'repeated_401':
            write_config(staged, remote, dict(original, token=json.dumps(refreshed)))
        if outcome in ('repeated_401', 'rotated_then_401'):
            raise cloud_listing.provider_error('googleapi: Error 401: Invalid credentials')
        if outcome == 'reconnected':
            write_config(config, remote, relogin)
        return [{'Name': 'fresh.txt'}]

    monkeypatch.setattr(cloud_listing, 'query', query)

    def listing():
        return CloudListings().read(('drive', 'fixture'), ['rclone', '--config', str(config), 'lsjson', remote + ':folder'],
                                    threading.Event(), configuration=config, account_identity=lambda: check(config, profile),
                                    oauth_remote=remote)

    if outcome == 'renewed':
        assert listing() == [{'Name': 'fresh.txt'}]
        updated = json.loads(read_config(config)[remote]['token'])
        assert updated['access_token'] == 'fresh' and updated['refresh_token'] == 'original'
        assert check(config, profile) == identity
    elif outcome == 'revoked':
        with pytest.raises(cloud_listing.CloudAuthenticationError, match='Sign in again'):
            listing()
        assert dict(read_config(config)[remote]) == original
    elif outcome == 'reconnected':
        with pytest.raises(CloudBindingChanged):
            listing()
        assert dict(read_config(config)[remote]) == relogin
    else:
        with pytest.raises(cloud_listing.CloudError) as caught:
            listing()
        assert caught.value.retryable and not caught.value.repair_login
        saved = json.loads(read_config(config)[remote]['token'])
        assert saved['refresh_token'] == 'original'
        assert saved['access_token'] == ('fresh' if outcome == 'rotated_then_401' else 'old')
        assert check(config, profile) == identity
    assert len(calls) == (1 if outcome == 'revoked' else 2)
    assert all(staged != config and not staged.parent.exists() for staged in calls)


@pytest.mark.skipif(os.name != 'nt', reason='Private Windows OneDrive listing renewal')
@pytest.mark.parametrize('outcome', ['renewed', 'revoked', 'reconnected', 'transient_after_rotation'])
def test_onedrive_listing_renews_a_rejected_bearer_before_expiry(tmp_path, monkeypatch, outcome):
    from pathlib import Path
    from opencommander.cloud_binding import check
    from opencommander.server_connections import read_config, write_config

    config = tmp_path / 'rclone.conf'
    profile = {'id': 'oc_fixture', 'kind': 'onedrive'}
    remote = profile['id']
    token = {'access_token': 'old', 'refresh_token': 'original', 'expiry': '2099-01-01T00:00:00Z'}
    original = dict(type='onedrive', token=json.dumps(token))
    refreshed = dict(token, access_token='fresh', refresh_token='rotated')
    renewed = dict(original, token=json.dumps(refreshed))
    reconnected = dict(original, token=json.dumps(dict(refreshed, refresh_token='new-account')))
    write_config(config, remote, original)
    identity = check(config, profile)
    calls = []

    def query(command, cancel, deadline, **kwargs):
        command_name = command[3]
        calls.append(command_name)
        if command_name == 'about':
            isolated = Path(command[2])
            assert isolated != config
            assert json.loads(read_config(isolated)[remote]['token']) == dict(token, expiry='1970-01-01T00:00:00Z')
            if outcome == 'revoked':
                raise cloud_listing.provider_error('invalid_grant')
            write_config(isolated, remote, renewed)
            if outcome == 'reconnected':
                write_config(config, remote, reconnected)
            return {}
        if calls == ['lsjson']:
            raise cloud_listing.provider_error('HTTP 401 Unauthorized')
        assert dict(read_config(config)[remote]) == renewed
        if outcome == 'transient_after_rotation':
            raise cloud_listing.provider_error('HTTP 503 Service Unavailable')
        return [{'Name': 'fresh.txt'}]

    monkeypatch.setattr(cloud_listing, 'query', query)
    listings = CloudListings()

    def prepare(waiters, deadline, rejected=None):
        return listings.renew_oauth('rclone', config, remote, waiters, deadline,
                                    provider_kind='onedrive', rejected=rejected)

    def listing():
        return listings.read(('onedrive', 'fixture'), ['rclone', '--config', str(config), 'lsjson', remote + ':'],
                             FastCancel(), timeout=1, configuration=config, account_identity=lambda: check(config, profile),
                             prepare=prepare, onedrive_remote=remote)

    if outcome == 'renewed':
        assert listing() == [{'Name': 'fresh.txt'}]
    elif outcome == 'revoked':
        with pytest.raises(cloud_listing.CloudAuthenticationError, match='Sign in again'):
            listing()
    elif outcome == 'reconnected':
        with pytest.raises(cloud_listing.CloudAccountCheckError, match='account changed'):
            listing()
    else:
        with pytest.raises(CloudError, match='Temporary cloud connection error'):
            listing()
    expected = {'revoked': original, 'reconnected': reconnected}.get(outcome, renewed)
    assert dict(read_config(config)[remote]) == expected
    if outcome != 'reconnected':
        assert check(config, profile) == identity
    assert calls == ['lsjson', 'about'] + (['lsjson'] if expected == renewed else [])
    assert not list(tmp_path.glob('onedrive-renew-*'))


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
    assert stale.expires_at == 400
    assert listing.cache['drive'].checked_at.isoformat(sep=' ', timespec='seconds') in stale.warning
    assert listing.read('drive', [], threading.Event()).warning and len(calls) == 2
    clock[0] += 11
    fresh = listing.read('drive', [], threading.Event())
    assert fresh[0]['Name'] == 'new' and not fresh.warning and fresh.expires_at is None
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


def test_retired_cloud_session_discards_late_reply_while_new_session_loads(tmp_path, monkeypatch):
    old, new = CloudListings(), CloudListings()
    entered, release = threading.Event(), threading.Event()
    cancel = threading.Event()
    config = tmp_path / 'fixture.conf'

    def query(command, transport_cancel, deadline):
        if command == ['old']:
            entered.set()
            assert release.wait(5)
            assert transport_cancel.is_set()
        return [{'Name': command[0]}]

    monkeypatch.setattr(cloud_listing, 'query', query)
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        pending = pool.submit(old.read, 'folder', ['old'], cancel, configuration=config)
        try:
            assert entered.wait(3)
            old.retire()
            assert cancel.is_set()
            with pytest.raises(RuntimeError, match='Cancelled'):
                old.read('folder', ['old'], threading.Event(), configuration=config)
            current = pool.submit(new.read, 'folder', ['new'], threading.Event(), configuration=config)
            assert current.result(3) == [{'Name': 'new'}]
            assert not pending.done()
        finally:
            release.set()
        with pytest.raises(RuntimeError, match='Cancelled'):
            pending.result(3)


def test_distinct_listings_wait_for_same_configuration_without_blocking_other_files(tmp_path, monkeypatch):
    listings = CloudListings()
    entered, release = threading.Event(), threading.Event()
    config = tmp_path / 'rclone.conf'
    separate = tmp_path / 'separate.conf'
    calls = []

    def query(command, cancel, deadline):
        name = command[0]
        calls.append(name)
        if name == 'first':
            entered.set()
            assert release.wait(4)
        return [{'Name': name}]

    monkeypatch.setattr(cloud_listing, 'query', query)
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        first = pool.submit(listings.read, 'a', ['first'], threading.Event(), configuration=config)
        try:
            assert entered.wait(3)
            queued = pool.submit(listings.read, 'b', ['queued'], threading.Event(), configuration=config)
            aborted = threading.Event()
            waiting = pool.submit(listings.read, 'c', ['cancelled'], aborted, configuration=config)
            other = pool.submit(listings.read, 'd', ['independent'], threading.Event(), configuration=separate)
            assert other.result(3) == [{'Name': 'independent'}]
            aborted.set()
            with pytest.raises(RuntimeError, match='Abgebrochen'):
                waiting.result(3)
            assert calls == ['first', 'independent']
            assert not queued.done()
        finally:
            release.set()
        assert first.result(3) == [{'Name': 'first'}]
        assert queued.result(3) == [{'Name': 'queued'}]
    assert calls == ['first', 'independent', 'queued']


@pytest.mark.parametrize('cancel_both', [False, True])
def test_listing_transport_follows_all_waiters_when_first_reader_cancels(monkeypatch, cancel_both):
    listing = CloudListings()
    started, release, stopped = threading.Event(), threading.Event(), threading.Event()
    first_cancel, second_cancel = threading.Event(), threading.Event()
    processed_first_cancel = threading.Event()
    calls = []
    def query(command, cancel, deadline, **kwargs):
        calls.append(cancel)
        started.set()
        while not release.wait(.01):
            if first_cancel.is_set():
                processed_first_cancel.set()
            if cancel.is_set():
                stopped.set()
                raise RuntimeError('Abgebrochen / Cancelled')
        return [{'Name': 'kept-for-other-pane'}]
    monkeypatch.setattr(cloud_listing, 'query', query)

    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        first = pool.submit(listing.read, ('iclouddrive', 'fixture'), [], first_cancel)
        try:
            assert started.wait(3)
            second = pool.submit(listing.read, ('iclouddrive', 'fixture'), [], second_cancel)
            until = time.monotonic() + 3
            while listing.request_serial < 2 and time.monotonic() < until:
                time.sleep(.01)
            assert listing.request_serial == 2
            first_cancel.set()
            assert processed_first_cancel.wait(3)
            assert not calls[0].is_set()
            if cancel_both:
                second_cancel.set()
                assert stopped.wait(3)
                with pytest.raises(RuntimeError, match='Cancelled'):
                    second.result(3)
            else:
                release.set()
                assert second.result(3) == [{'Name': 'kept-for-other-pane'}]
                assert not stopped.is_set()
            with pytest.raises(RuntimeError, match='Cancelled'):
                first.result(3)
        finally:
            release.set()
    assert len(calls) == 1
    assert not listing.waiters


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


@pytest.mark.parametrize('message,retryable', [('429 Too Many Requests', True),
    ('403 rateLimitExceeded', True), ('503 Service Unavailable', True), ('proxyconnect tcp: Bad Gateway', True),
    ('HTTP 503: serviceNotAvailable', True), ('status detail: HTTP status code: 503', True),
    ('Failed to lsjson: reading "HTTP 503: serviceNotAvailable.txt"', False),
    ('403 permission denied', False), ('401 Unauthorized', False), ('invalid_grant', False)])
def test_provider_errors_distinguish_throttling_from_permissions_and_login(message, retryable):
    error = cloud_listing.provider_error(message + ' PRIVATE_FIXTURE')
    assert error.retryable is retryable and 'PRIVATE_FIXTURE' not in str(error)


def test_graph_service_unavailable_code_is_retryable_without_a_status():
    diagnostic = json.dumps({'level': 'error', 'msg': 'failed: {"code":"serviceNotAvailable"} PRIVATE_FIXTURE'})
    error = cloud_listing.provider_error(diagnostic)
    assert error.retryable and 'PRIVATE_FIXTURE' not in str(error)


def test_graph_service_unavailable_rclone_diagnostic_offers_retry():
    diagnostic = json.dumps({'level': 'error', 'msg': "error listing: couldn't list files: serviceUnavailable: PRIVATE_FIXTURE"})
    error = cloud_listing.provider_error(diagnostic, provider_kind='onedrive')
    assert error.retryable and not error.repair_login
    assert 'Temporary cloud connection error' in str(error)
    assert 'PRIVATE_FIXTURE' not in str(error)


@pytest.mark.parametrize('diagnostic,retryable,expected', [
    ('proxyconnect tcp: EOF', True, 'Temporary cloud connection error'),
    ('Get "https://example.test/item": unexpected EOF', True, 'Temporary cloud connection error'),
    ('proxyconnect tcp: Proxy Authentication Required', False, 'Check the proxy credentials'),
    ('proxyconnect tcp: 407', False, 'Check the proxy credentials'),
    ('tls: failed to verify certificate: x509: certificate signed by unknown authority',
     False, 'Could not verify the TLS certificate'),
])
def test_cloud_listing_separates_transport_end_from_proxy_and_certificate_errors(diagnostic, retryable, expected):
    error = cloud_listing.provider_error(json.dumps({'level': 'error', 'msg': diagnostic}), provider_kind='onedrive')
    assert error.retryable is retryable and expected in str(error)
    assert not error.repair_login and not error.retry_authorization


@pytest.mark.parametrize('diagnostic', [
    '2026/12/11 11:00:00 ERROR : Unauthorized report.txt: failed to list: connection reset by peer',
    '{"level":"error","object":"401 Unauthorized.txt","msg":"failed to list: connection reset by peer"}',
    'Failed to lsjson: Get "https://example.test/401 Unauthorized report.txt": connection reset by peer',
])
def test_cloud_error_with_auth_words_in_path_keeps_cache_and_reloads(monkeypatch, diagnostic):
    listings = CloudListings()
    key = ('dropbox', 'config', 'fixture:', '/fixture')
    cancel = threading.Event()
    initial = [{'Name': 'visible-before.txt'}]
    replacement = [{'Name': 'visible-after.txt'}]
    monkeypatch.setattr(cloud_listing, 'query', lambda *_: initial)
    assert listings.read(key, [], cancel) == initial

    error = cloud_listing.provider_error(diagnostic)
    assert error.retryable and 'Temporary cloud connection error' in str(error)
    assert 'Sign in again' not in str(error) and 'report.txt' not in str(error)

    def unavailable(*_):
        raise error

    monkeypatch.setattr(cloud_listing, 'query', unavailable)
    stale = listings.read(key, [], cancel)
    assert stale == initial and 'Cached listing' in stale.warning
    monkeypatch.setitem(listings.cooldowns, key, (time.monotonic() - 1, error))
    monkeypatch.setattr(cloud_listing, 'query', lambda *_: replacement)
    assert listings.read(key, [], cancel) == replacement


@pytest.mark.parametrize(('diagnostic', 'auth_failed', 'may_renew'), [
    ('2026/12/11 11:00:00 ERROR : Unauthorized report.txt: 403 permission denied', False, False),
    ('{"level":"error","object":"Unauthorized report.txt","msg":"HTTP 403: access denied"}', False, False),
    ('{"level":"error","object":"ordinary.txt","msg":"HTTP status code: 401 ({})"}', True, True),
    ('401 Unauthorized: InvalidAuthenticationToken', True, True),
    ('googleapi: Error 401: Request had invalid authentication credentials', True, True),
    ('oauth2: cannot fetch token: 400 Bad Request\nResponse: {"error":"invalid_grant"}', True, False),
    ('{"level":"error","msg":"error listing: invalid_access_token/"}', True, False),
])
def test_cloud_auth_requires_provider_diagnostic_evidence(diagnostic, auth_failed, may_renew):
    error = cloud_listing.provider_error(diagnostic)
    assert ('Sign in again' in str(error)) is auth_failed
    assert error.retry_authorization is may_renew
    assert error.repair_login is auth_failed
    assert not error.retryable
    assert 'report.txt' not in str(error)


@pytest.mark.parametrize(('code', 'retryable'), [('temporarily_unavailable', True), ('invalid_grant', False)])
def test_rclone_quoted_oauth_token_error(code, retryable):
    diagnostic = json.dumps({
        'level': 'error',
        'msg': f'error listing: Post "https://api.dropboxapi.com/2/files/list_folder": '
               f'couldn\'t fetch token: oauth2: "{code}"',
        'object': 'PRIVATE_FIXTURE',
    })
    error = cloud_listing.provider_error(diagnostic, provider_kind='dropbox')
    assert error.retryable is retryable
    assert error.repair_login is not retryable
    assert not error.retry_authorization
    assert ('Temporary cloud connection error' if retryable else 'Sign in again') in str(error)
    assert 'PRIVATE_FIXTURE' not in str(error)


@pytest.mark.parametrize('message', ['507 Insufficient Storage', '403 storageQuotaExceeded',
                                     'storage quota exceeded', 'insufficient_space'])
def test_storage_quota_requests_freeing_space_without_retrying_or_exposing_provider_output(message):
    error = cloud_listing.provider_error(message + ' PRIVATE_FIXTURE')
    assert not error.retryable
    assert 'Free some space' in str(error)
    assert 'PRIVATE_FIXTURE' not in str(error)


@pytest.mark.parametrize('provider_code', ['invalid_access_token', 'expired_access_token', 'InvalidAuthenticationToken'])
def test_provider_token_rejection_prompts_for_sign_in(provider_code):
    error = cloud_listing.provider_error(f'{provider_code}: PRIVATE_FIXTURE')
    assert not error.retryable
    assert 'Sign in again' in str(error)
    assert 'PRIVATE_FIXTURE' not in str(error)


def test_queued_panes_share_final_authentication_error_and_next_refresh_retries(monkeypatch):
    listings = CloudListings()
    key = ('dropbox', 'config', 'folder')
    started, response = threading.Event(), threading.Event()
    calls = []

    def query(command, cancel, deadline):
        calls.append(command)
        if len(calls) != 2:
            return [{'Name': 'current.txt'}]
        started.set()
        assert response.wait(5)
        raise cloud_listing.provider_error('invalid_access_token')

    monkeypatch.setattr(cloud_listing, 'query', query)
    assert listings.read(key, [], threading.Event())
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        first = pool.submit(listings.read, key, [], threading.Event())
        try:
            assert started.wait(2)
            second = pool.submit(listings.read, key, [], threading.Event())
            until = time.monotonic() + 2
            while listings.request_serial < 3 and time.monotonic() < until:
                time.sleep(.01)
            assert listings.request_serial == 3
        finally:
            response.set()
        for future in (first, second):
            with pytest.raises(cloud_listing.CloudAuthenticationError, match='Sign in again') as error:
                future.result(timeout=4)
            assert error.value.repair_login
    assert len(calls) == 2 and key not in listings.cache
    assert listings.read(key, [], threading.Event()) == [{'Name': 'current.txt'}]
    assert len(calls) == 3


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


@pytest.mark.parametrize('detail, expected', [
    ('failed to validate session: HTTP error 421', 'iCloud-Sitzung ist abgelaufen'),
    ('HTTP 421: Invalid global session', 'iCloud-Sitzung ist abgelaufen'),
    ('HTTP 421: unrelated request error', 'Cloud-Ordner nicht erreichbar'),
])
def test_icloud_421_listing_distinguishes_session_from_other_errors(detail, expected):
    from opencommander.cloud_listing import provider_error
    diagnostic = provider_error(detail + '\nsynthetic-private-reply')
    assert expected in str(diagnostic)
    assert 'synthetic-private-reply' not in str(diagnostic)
    assert not diagnostic.retryable


@pytest.mark.parametrize(('provider_kind', 'detail', 'expected', 'repair'), [
    ('iclouddrive', 'trust token expired, please reauth', 'Gerätebestätigung', True),
    ('iclouddrive', 'requestPCS: missing PCS cookies', 'Webzugriff nicht bestätigt', True),
    ('iclouddrive', 'requestPCS: timed out waiting for device approval', 'Webzugriff nicht bestätigt', True),
    ('iclouddrive', 'requestPCS(): timed out waiting for device approval', 'Webzugriff nicht bestätigt', True),
    ('iclouddrive', 'requestPCS: missing x-apple-webauth-token cookie', 'Webzugriff nicht bestätigt', True),
    ('iclouddrive', 'requestPCS: HTTP status 503 Service Unavailable', 'vorübergehend unterbrochen', False),
    ('iclouddrive', 'requestPCS: dial tcp 127.0.0.1:503: connection refused', 'vorübergehend unterbrochen', False),
    ('iclouddrive', 'HTTP 421 Misdirected Request', 'Cloud-Ordner nicht erreichbar', False),
    ('dropbox', 'requestPCS: missing PCS cookies', 'Cloud-Ordner nicht erreichbar', False),
])
def test_provider_listing_repair_requires_icloud_login_diagnostic(provider_kind, detail, expected, repair):
    message = cloud_listing.provider_error(detail + ' PRIVATE_FIXTURE', provider_kind=provider_kind)
    assert expected in str(message) and 'PRIVATE_FIXTURE' not in str(message)
    assert message.repair_login is repair
    if repair:
        assert not message.retryable


def test_icloud_421_invalid_session_discards_cached_files(monkeypatch):
    listing = CloudListings()
    monkeypatch.setattr(cloud_listing, 'query', lambda *_: [{'Name': 'old-fixture.txt'}])
    assert listing.read('icloud', [], threading.Event())

    def failed(*args):
        raise cloud_listing.provider_error('HTTP 421: Invalid global session')

    monkeypatch.setattr(cloud_listing, 'query', failed)
    with pytest.raises(CloudError, match='Gerätebestätigung'):
        listing.read('icloud', [], threading.Event())
    assert 'icloud' not in listing.cache


@pytest.mark.parametrize(('reply', 'calls_expected'), [
    ('401 Unauthorized: InvalidAuthenticationToken', 2),
    ('invalid_grant: refresh revoked', 1),
])
def test_onedrive_retries_a_stale_bearer_but_not_revocation(monkeypatch, reply, calls_expected):
    calls = []
    def query(*args):
        calls.append(1)
        if len(calls) == 1:
            raise cloud_listing.provider_error(reply)
        return [{'Name': 'recovered'}]
    monkeypatch.setattr(cloud_listing, 'query', query)
    listing = CloudListings()
    key = ('onedrive', 'fixture.conf', 'fixture:', '/fixture')
    if calls_expected == 2:
        assert listing.read(key, [], FastCancel()) == [{'Name': 'recovered'}]
    else:
        with pytest.raises(CloudError, match='Sign in again'):
            listing.read(key, [], FastCancel())
    assert len(calls) == calls_expected


def test_repeated_onedrive_401_invalidates_listing_without_asking_to_sign_in(monkeypatch):
    listing = CloudListings()
    key = ('onedrive', 'fixture.conf', 'fixture:', '/fixture')
    monkeypatch.setattr(cloud_listing, 'query', lambda *_: [{'Name': 'old'}])
    assert listing.read(key, [], FastCancel()) == [{'Name': 'old'}]
    calls = []

    def query(*args):
        calls.append(None)
        if len(calls) <= 2:
            raise cloud_listing.provider_error('Graph HTTP 401: invalid access token')
        return [{'Name': 'recovered'}]

    monkeypatch.setattr(cloud_listing, 'query', query)
    with pytest.raises(CloudError, match='Your sign-in is still saved') as result:
        listing.read(key, [], FastCancel())
    assert result.value.retryable and 'Sign in again' not in str(result.value)
    assert key not in listing.cache and len(calls) == 2
    assert listing.read(key, [], FastCancel()) == [{'Name': 'recovered'}]
def test_drive_folder_size_skips_shortcuts_and_reports_unreadable_child(monkeypatch):
    children = {
        'fixture:Measured': [
            dict(Name='A.txt', IsDir=False, Size=41),
            dict(Name='B.txt', IsDir=False, Size=58),
            dict(Name='Child A', IsDir=True, Size=-1),
            dict(Name='Child B:', IsDir=True, Size=-1),
        ],
        'fixture:Measured/Child A': [],
        'fixture:Measured/Child B:': [dict(Name='Nested', IsDir=True, Size=-1)],
        'fixture:Measured/Child B:/Nested': [],
    }
    calls = []
    unreadable = set()

    def query(arguments, cancel, deadline):
        assert '--drive-skip-shortcuts' in arguments
        path = arguments[-1]
        calls.append(path)
        if path in unreadable:
            raise cloud_listing.CloudError('The test provider denied access')
        return children[path]

    monkeypatch.setattr(cloud_listing, 'query', query)
    result = cloud_listing.cloud_directory_size('rclone', 'config', 'fixture:Measured', threading.Event(),
                                                 provider_kind='drive')
    assert result == dict(bytes=99, files=2, directories=3, errors=0, complete=True)
    assert len(calls) == 4
    unreadable.add('fixture:Measured/Child A')
    result = cloud_listing.cloud_directory_size('rclone', 'config', 'fixture:Measured', threading.Event(),
                                                 provider_kind='drive')
    assert result == dict(bytes=99, files=2, directories=3, errors=1, complete=False)


def test_onedrive_folder_size_skips_foreign_items_and_reports_missing_id():
    def listing(arguments, cancel, deadline):
        assert arguments[-1] == 'fixture:Measured'
        return [
            dict(Name='Own.txt', ID='OwnDrive#file', IsDir=False, Size=5),
            dict(Name='Shared.txt', ID='OtherDrive#file', IsDir=False, Size=73),
            dict(Name='Shared folder', ID='OtherDrive#folder', IsDir=True, Size=-1),
            dict(Name='Disappeared.txt', ID='OwnDrive#', IsDir=False, Size=0),
        ]

    result = cloud_listing.cloud_directory_size(
        'rclone', 'config', 'fixture:Measured', threading.Event(),
        provider_kind='onedrive', onedrive_owner='OwnDrive', read_folder=listing,
    )
    assert result == dict(bytes=5, files=1, directories=0, errors=1, complete=False)
