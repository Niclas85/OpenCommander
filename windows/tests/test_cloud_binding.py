import json
import threading

import pytest

from opencommander import cloud_binding, cloud_listing, cloud_trash, online_ui
from opencommander.server_connections import read_config, write_config


@pytest.fixture
def place(tmp_path):
    configuration = tmp_path / 'online' / 'rclone.conf'
    configuration.parent.mkdir()
    profile = dict(id='oc_fixture', kind='onedrive', name='Fixture', remote_directory='')
    return configuration, profile


def credentials(name):
    return dict(type='onedrive', drive_type='personal', drive_id='isolated-drive',
                token=json.dumps(dict(access_token=f'access-{name}', refresh_token=f'refresh-{name}')))


@pytest.mark.parametrize('result', ['valid', 'forged', 'other-scope', 'unrelated', 'confirmed-other-account'])
def test_mount_renewal_requires_a_signed_chain_for_the_bound_place(place, monkeypatch, result):
    from hashlib import sha256
    import hmac
    from pathlib import Path

    from opencommander import windows_native

    configuration, profile = place
    remote = profile['id']
    keyring = {}

    def credentials_store(_configuration, _name, action, value=None):
        if action == 'lookup':
            return keyring.get('secret')
        keyring['secret'] = value

    monkeypatch.setattr(windows_native, 'keyring', credentials_store)
    monkeypatch.setattr(windows_native, 'protect_private_directory', lambda path: None)
    original = credentials('original')
    write_config(configuration, remote, original)
    identity = cloud_binding.check(configuration, profile)
    env = cloud_binding.mount_environment(configuration, profile)
    scope = env['OPENCOMMANDER_MOUNT_RENEWAL_SCOPE']
    receipt_dir = Path(env['OPENCOMMANDER_MOUNT_RENEWAL_DIRECTORY'])
    grant = lambda name: sha256(('refresh-' + name).encode()).hexdigest()

    def record(before, after, *, forged=False):
        before, after = grant(before), grant(after)
        payload = '\n'.join(('opencommander-oauth-renewal-v1', remote, scope, before, after))
        key = bytes(32) if forged else bytes.fromhex(keyring['secret'])
        signature = hmac.digest(key, payload.encode(), 'sha256').hex()
        receipt = {'Before': before, 'After': after, 'Signature': signature}
        (receipt_dir / (after + '.json')).write_text(json.dumps(receipt), encoding='utf-8')

    record('unrelated' if result == 'unrelated' else 'original', 'first', forged=result == 'forged')
    record('first', 'new')
    candidate = credentials('new')
    if result == 'confirmed-other-account':
        write_config(configuration, remote, credentials('replacement'))
        replacement = cloud_binding.confirm(configuration, profile, cloud_binding.preview(configuration, profile))
        assert replacement != identity
    if result == 'other-scope':
        candidate['drive_id'] = 'another-drive'
    write_config(configuration, remote, candidate)
    if result != 'valid':
        with pytest.raises(cloud_binding.CloudBindingChanged):
            cloud_binding.check(configuration, profile)
        return

    assert cloud_binding.check(configuration, profile) == identity
    assert cloud_binding.profile_generation(configuration, profile) is None
    assert cloud_binding.preview(configuration, profile)[0]['mount_anchor']['grant'] == grant('new')
    assert cloud_binding.check(configuration, profile) == identity


@pytest.mark.parametrize('published', [False, True])
def test_recovers_both_sides_of_an_interrupted_token_write(place, published):
    configuration, profile = place
    before, after = credentials('before'), credentials('renewed')
    write_config(configuration, profile['id'], before)
    original = cloud_binding.check(configuration, profile)

    class Interrupted(Exception):
        pass

    with pytest.raises(Interrupted):
        with cloud_binding.renewing(configuration, profile['id'], before, after):
            if published:
                write_config(configuration, profile['id'], after)
            raise Interrupted()

    assert cloud_binding.check(configuration, profile) == original
    metadata, _ = cloud_binding.preview(configuration, profile)
    assert 'pending' not in metadata and metadata['identity'] == original
    assert dict(read_config(configuration)[profile['id']]) == (after if published else before)


def test_unknown_account_requires_fresh_confirmation_and_retires_previous_binding(place):
    configuration, profile = place
    write_config(configuration, profile['id'], credentials('original'))
    original = cloud_trash._identity(configuration, profile)
    write_config(configuration, profile['id'], credentials('new'))
    with pytest.raises(cloud_binding.CloudBindingChanged):
        cloud_trash._identity(configuration, profile)

    preview = cloud_binding.preview(configuration, profile)
    assert preview == cloud_binding.preview(configuration, profile)
    assert preview[0]['identity'] == original and not preview[0].get('retired')
    write_config(configuration, profile['id'], credentials('different'))
    with pytest.raises(cloud_binding.CloudBindingChanged):
        cloud_binding.confirm(configuration, profile, preview)
    with pytest.raises(cloud_binding.CloudBindingChanged):
        cloud_trash._identity(configuration, profile)

    untouched = configuration.read_bytes()
    changed = cloud_binding.confirm(configuration, profile, cloud_binding.preview(configuration, profile))
    assert configuration.read_bytes() == untouched
    assert changed != original and cloud_trash._identity(configuration, profile) == changed
    assert cloud_binding.preview(configuration, profile)[0]['retired'][0]['identity'] == original
    with pytest.raises(cloud_binding.CloudBindingChanged):
        cloud_trash._identity(configuration, profile, snapshot=credentials('original'))


def test_list_blocks_unknown_account_before_provider_request(place, monkeypatch):
    from types import SimpleNamespace

    configuration, profile = place
    profile['kind'] = 'drive'
    fixture = SimpleNamespace(state_dir=configuration.parent.parent, online_profiles=[profile])
    folder = online_ui.mount_path(fixture.state_dir, profile['id'])
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture')
    calls = []

    def query(command, *_):
        calls.append(command)
        return [dict(Name='file.txt', IsDir=False, Size=1)]

    monkeypatch.setattr(cloud_listing, 'query', query)
    write_config(configuration, profile['id'], dict(credentials('old'), type='drive'))
    assert [entry.name for entry in online_ui.list_cloud(fixture, profile, folder, threading.Event())] == ['file.txt']
    write_config(configuration, profile['id'], dict(credentials('new'), type='drive'))
    restarted = SimpleNamespace(state_dir=fixture.state_dir, online_profiles=fixture.online_profiles)
    with pytest.raises(cloud_binding.CloudBindingChanged):
        online_ui.list_cloud(restarted, profile, folder, threading.Event())
    assert len(calls) == 1


@pytest.mark.parametrize('provider', ['onedrive', 'drive', 'dropbox'])
@pytest.mark.parametrize('complete', [False, True])
def test_saved_listing_preserves_bound_credentials_during_backend_refresh(place, monkeypatch, provider, complete):
    from pathlib import Path
    from types import SimpleNamespace

    configuration, profile = place
    profile['kind'] = provider
    remote = profile['id']
    state = configuration.parent.parent
    folder = online_ui.mount_path(state, remote)
    before = dict(access_token='initial access', refresh_token='initial grant', expiry='2099-01-01T00:00:00Z')
    after = dict(access_token='renewed access', expiry='2099-02-01T00:00:00Z')
    if complete:
        after['refresh_token'] = 'renewed grant'
    original = dict(type=provider, token=json.dumps(before))
    control = dict(type='dropbox', token='independent test session')
    write_config(configuration, remote, original)
    write_config(configuration, 'oc_control', control)
    identity = cloud_binding.check(configuration, profile)
    whole_before = configuration.read_bytes()
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture')
    monkeypatch.setattr(online_ui.rclone_runtime, 'verified_listing_binary', lambda: None)
    calls = []

    def query(command, cancel, deadline, **options):
        working = Path(command[2])
        calls.append(working)
        if len(calls) == 1:
            write_config(working, remote, dict(original, token=json.dumps(after)))
        else:
            assert json.loads(read_config(working)[remote]['token']) == after
        return [dict(Name='verified.txt', IsDir=False, Size=5)]

    monkeypatch.setattr(cloud_listing, 'query', query)
    main = SimpleNamespace(state_dir=state, online_profiles=[profile])
    if complete:
        assert [entry.name for entry in online_ui.list_cloud(main, profile, folder, threading.Event())] == ['verified.txt']
        reopened = SimpleNamespace(state_dir=state, online_profiles=[profile])
        assert [entry.name for entry in online_ui.list_cloud(reopened, profile, folder, threading.Event())] == ['verified.txt']
        assert json.loads(read_config(configuration)[remote]['token']) == after
    else:
        with pytest.raises(cloud_listing.CloudError) as rejected:
            online_ui.list_cloud(main, profile, folder, threading.Event(), timeout=.5)
        assert rejected.value.retryable and not rejected.value.repair_login
        assert configuration.read_bytes() == whole_before
    assert calls and all(path != configuration and not path.exists() for path in calls)
    assert cloud_binding.check(configuration, profile) == identity
    assert dict(read_config(configuration)['oc_control']) == control


@pytest.mark.parametrize('provider', ['onedrive', 'drive', 'dropbox'])
@pytest.mark.parametrize('rejected_access', [False, True])
def test_failed_saved_listing_keeps_a_completed_refresh_for_restart(place, monkeypatch, provider, rejected_access):
    from pathlib import Path
    from types import SimpleNamespace

    configuration, profile = place
    profile['kind'] = provider
    remote = profile['id']
    state = configuration.parent.parent
    folder = online_ui.mount_path(state, remote)
    before = dict(access_token='old bearer', refresh_token='single-use grant', expiry='2099-01-01T00:00:00Z')
    after = dict(access_token='new bearer', refresh_token='new grant', expiry='2099-02-01T00:00:00Z')
    original = dict(type=provider, token=json.dumps(before))
    control = dict(type='dropbox', token='independent session')
    write_config(configuration, remote, original)
    write_config(configuration, 'oc_control', control)
    identity = cloud_binding.check(configuration, profile)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture')
    monkeypatch.setattr(online_ui.rclone_runtime, 'verified_listing_binary', lambda: None)
    calls = []

    def query(command, *_args, **_options):
        working = Path(command[2])
        calls.append(working)
        assert working != configuration
        if len(calls) == 1:
            write_config(working, remote, dict(original, token=json.dumps(after)))
            if rejected_access:
                raise cloud_listing.provider_error('HTTP status 401: Invalid Credentials')
            raise cloud_listing.CloudError('temporary listing failure', True)
        assert json.loads(read_config(working)[remote]['token']) == after
        return [dict(Name='after-restart.txt', IsDir=False, Size=4)]

    monkeypatch.setattr(cloud_listing, 'query', query)
    main = SimpleNamespace(state_dir=state, online_profiles=[profile])
    with pytest.raises(cloud_listing.CloudError) as unavailable:
        online_ui.list_cloud(main, profile, folder, threading.Event(), timeout=.5)
    assert unavailable.value.retryable and not unavailable.value.repair_login
    assert len(calls) == 1
    assert json.loads(read_config(configuration)[remote]['token']) == after
    assert cloud_binding.check(configuration, profile) == identity
    assert dict(read_config(configuration)['oc_control']) == control
    reopened = SimpleNamespace(state_dir=state, online_profiles=[profile])
    assert [entry.name for entry in online_ui.list_cloud(reopened, profile, folder, threading.Event())] == ['after-restart.txt']
    assert len(calls) == 2 and all(not path.parent.exists() for path in calls)


@pytest.mark.parametrize('listing_failed', [False, True])
def test_refreshing_a_saved_listing_cannot_overwrite_a_reconnection(place, monkeypatch, listing_failed):
    from pathlib import Path
    from types import SimpleNamespace

    configuration, profile = place
    profile['kind'] = 'drive'
    remote = profile['id']
    original = dict(credentials('before'), type='drive')
    replacement = dict(credentials('different account'), type='drive')
    rotated = dict(credentials('rotated grant'), type='drive')
    rotated['token'] = json.dumps(dict(json.loads(rotated['token']), expiry='2099-02-01T00:00:00Z'))
    write_config(configuration, remote, original)
    state = configuration.parent.parent
    main = SimpleNamespace(state_dir=state, online_profiles=[profile])
    folder = online_ui.mount_path(state, remote)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture')

    def query(command, *_):
        snapshot = Path(command[2])
        assert snapshot != configuration
        write_config(snapshot, remote, rotated)
        write_config(configuration, remote, replacement)
        if listing_failed:
            raise cloud_listing.CloudError('temporary listing failure', True)
        return [dict(Name='previous-account.txt', IsDir=False, Size=1)]

    monkeypatch.setattr(cloud_listing, 'query', query)
    with pytest.raises(cloud_binding.CloudBindingChanged):
        online_ui.list_cloud(main, profile, folder, threading.Event())
    assert dict(read_config(configuration)[remote]) == replacement
    assert not list(configuration.parent.glob('cloud-listing-*'))


@pytest.mark.parametrize('provider, flow', [
    ('onedrive', 'listed'), ('drive', 'listed'), ('dropbox', 'failed'),
    ('drive', 'rejected'), ('dropbox', 'rejected'),
])
def test_rotated_listing_token_survives_a_real_windows_profile_lock(place, monkeypatch, provider, flow):
    from pathlib import Path
    from types import SimpleNamespace
    import win32con
    import win32file
    from opencommander import server_connections

    configuration, profile = place
    profile['kind'] = provider
    remote = profile['id']
    state = configuration.parent.parent
    folder = online_ui.mount_path(state, remote)
    before = dict(access_token='old access', refresh_token='single-use grant', expiry='2099-01-01T00:00:00Z')
    after = dict(access_token='new access', refresh_token='rotated grant', expiry='2099-02-01T00:00:00Z')
    original = dict(type=provider, token=json.dumps(before))
    renewed = dict(original, token=json.dumps(after))
    control = dict(type='dropbox', token='independent fixture')
    write_config(configuration, remote, original)
    write_config(configuration, 'oc_control', control)
    identity = cloud_binding.check(configuration, profile)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture')
    monkeypatch.setattr(online_ui.rclone_runtime, 'verified_listing_binary', lambda: None)
    query_calls, native_errors, pending_handles = [], [], []

    def query(command, *_args, **options):
        working = Path(command[2])
        query_calls.append(working)
        assert working != configuration
        if flow == 'rejected' and len(query_calls) == 1:
            diagnostic = ('HTTP status 401: Invalid Credentials' if provider == 'drive'
                          else 'error listing: invalid_access_token/...')
            raise cloud_listing.provider_error(diagnostic, **options)
        if len(query_calls) == (2 if flow == 'rejected' else 1):
            write_config(working, remote, renewed)
            pending_handles.append(win32file.CreateFile(str(configuration), win32con.GENERIC_READ,
                                   win32con.FILE_SHARE_READ, None, win32con.OPEN_EXISTING, 0, None))
            if flow == 'failed':
                raise cloud_listing.CloudError('temporary listing failure', True)
        else:
            assert dict(read_config(working)[remote]) == renewed
        return [dict(Name='after-restart.txt', IsDir=False, Size=4)]

    def save(path, identifier, section):
        if path != configuration or not pending_handles:
            return write_config(path, identifier, section)
        try:
            return write_config(path, identifier, section)
        except OSError as error:
            native_errors.append(error.winerror)
            raise
        finally:
            pending_handles.pop().Close()

    monkeypatch.setattr(cloud_listing, 'query', query)
    monkeypatch.setattr(server_connections, 'write_config', save)
    main = SimpleNamespace(state_dir=state, online_profiles=[profile])
    try:
        if flow == 'failed':
            with pytest.raises(cloud_listing.CloudError, match='temporary listing failure'):
                online_ui.list_cloud(main, profile, folder, threading.Event(), timeout=.8)
        else:
            assert [entry.name for entry in online_ui.list_cloud(main, profile, folder, threading.Event())] == ['after-restart.txt']
        assert native_errors and native_errors[0] in (5, 32, 33) and len(native_errors) == 1
        assert len(query_calls) == (2 if flow == 'rejected' else 1)
        assert dict(read_config(configuration)[remote]) == renewed
        assert cloud_binding.check(configuration, profile) == identity
        assert dict(read_config(configuration)['oc_control']) == control
        reopened = SimpleNamespace(state_dir=state, online_profiles=[profile])
        assert [entry.name for entry in online_ui.list_cloud(reopened, profile, folder, threading.Event())] == ['after-restart.txt']
        assert all(not item.parent.exists() for item in query_calls)
    finally:
        for handle in pending_handles:
            handle.Close()


@pytest.mark.parametrize('outcome', ['restored', 'revoked', 'expired-grant', 'rejected', 'renewal-unavailable'])
def test_saved_dropbox_listing_renews_after_a_rejected_bearer(place, monkeypatch, outcome):
    from pathlib import Path
    from types import SimpleNamespace

    configuration, profile = place
    profile.update(kind='dropbox', remote_directory='QA')
    remote = profile['id']
    state = configuration.parent.parent
    folder = online_ui.mount_path(state, remote) / 'child'
    token = dict(access_token='old', refresh_token='saved-grant', expiry='2099-01-01T00:00:00Z')
    original = dict(type='dropbox', token=json.dumps(token))
    write_config(configuration, remote, original)
    identity = cloud_binding.check(configuration, profile)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture')
    calls = []

    def query(command, cancel, deadline, **options):
        assert command[3:5] == ['lsjson', f'{remote}:QA/child']
        staged = Path(command[2])
        calls.append(staged)
        access_rejected = '{"level":"error","msg":"error listing: invalid_access_token/..."}'
        if len(calls) == 3:
            assert staged != configuration
            if outcome == 'renewal-unavailable':
                assert dict(read_config(staged)[remote]) == original
                return [dict(Name='after-retry.txt', IsDir=False, Size=3)]
            assert json.loads(read_config(staged)[remote]['token'])['access_token'] == 'new'
            return [dict(Name='after-restart.txt', IsDir=False, Size=3)]
        if len(calls) == 1 or outcome == 'rejected':
            raise cloud_listing.provider_error(access_rejected, **options)
        assert json.loads(read_config(staged)[remote]['token']) == dict(token, expiry='1970-01-01T00:00:00Z')
        if outcome == 'revoked':
            raise cloud_listing.provider_error('oauth2: cannot fetch token: {"error":"invalid_grant"}', **options)
        if outcome == 'expired-grant':
            raise cloud_listing.provider_error('HTTP 401: {".tag":"expired_refresh_token"}', **options)
        if outcome == 'renewal-unavailable':
            raise cloud_listing.provider_error('couldn\'t fetch token: oauth2: "temporarily_unavailable"', **options)
        refreshed = dict(access_token='new', expiry='2099-01-02T00:00:00Z')
        write_config(staged, remote, dict(original, token=json.dumps(refreshed)))
        return [dict(Name='result.txt', IsDir=False, Size=3)]

    monkeypatch.setattr(cloud_listing, 'query', query)
    window = SimpleNamespace(state_dir=state, online_profiles=[profile])
    if outcome == 'restored':
        assert [entry.name for entry in online_ui.list_cloud(window, profile, folder, threading.Event())] == ['result.txt']
        assert json.loads(read_config(configuration)[remote]['token']) == dict(token, access_token='new',
                                                                                expiry='2099-01-02T00:00:00Z')
    else:
        with pytest.raises(cloud_listing.CloudError) as failure:
            online_ui.list_cloud(window, profile, folder, threading.Event())
        assert failure.value.repair_login is (outcome in ('revoked', 'expired-grant'))
        assert dict(read_config(configuration)[remote]) == original
    assert cloud_binding.check(configuration, profile) == identity
    assert len(calls) == 2 and all(path != configuration and not path.parent.exists() for path in calls)
    if outcome == 'renewal-unavailable':
        assert failure.value.retryable
        assert 'Temporary cloud connection error' in str(failure.value)
        assert not failure.value.retry_authorization
        window.cloud_listings.invalidate()
        rows = online_ui.list_cloud(window, profile, folder, threading.Event())
        assert [entry.name for entry in rows] == ['after-retry.txt']
        assert len(calls) == 3
    if outcome == 'restored':
        reopened = SimpleNamespace(state_dir=state, online_profiles=[profile])
        rows = online_ui.list_cloud(reopened, profile, folder, threading.Event())
        assert [entry.name for entry in rows] == ['after-restart.txt']
        assert len(calls) == 3


@pytest.mark.parametrize('provider', ['drive', 'dropbox'])
@pytest.mark.parametrize('outcome', ['temporary', 'second-401', 'revoked', 'incomplete', 'changed-config'])
def test_forced_listing_refresh_preserves_only_a_valid_rotated_grant(place, monkeypatch, provider, outcome):
    from pathlib import Path
    from types import SimpleNamespace

    configuration, profile = place
    profile['kind'] = provider
    remote = profile['id']
    state = configuration.parent.parent
    folder = online_ui.mount_path(state, remote)
    original = dict(type=provider, token=json.dumps(dict(access_token='stale', refresh_token='single-use',
                                                         expiry='2099-01-01T00:00:00Z')))
    fresh = dict(access_token='issued', refresh_token='rotated', expiry='2099-02-01T00:00:00Z')
    renewed = dict(original, token=json.dumps(fresh))
    control = dict(type='dropbox', token='independent fixture')
    write_config(configuration, remote, original)
    write_config(configuration, 'oc_control', control)
    identity = cloud_binding.check(configuration, profile)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture')
    monkeypatch.setattr(online_ui.rclone_runtime, 'verified_listing_binary', lambda: None)
    calls = []
    rejected = ('HTTP status 401: Invalid Credentials' if provider == 'drive'
                else 'error listing: invalid_access_token/...')

    def query(command, *_args, **options):
        temporary = Path(command[2])
        calls.append(temporary)
        assert temporary != configuration
        if len(calls) == 1:
            assert dict(read_config(temporary)[remote]) == original
            raise cloud_listing.provider_error(rejected, **options)
        if len(calls) == 2:
            assert json.loads(read_config(temporary)[remote]['token'])['expiry'] == '1970-01-01T00:00:00Z'
            staged = dict(renewed)
            if outcome == 'incomplete':
                staged['token'] = json.dumps(dict(fresh, refresh_token=''))
            if outcome == 'changed-config':
                staged['client_id'] = 'independent registration'
            write_config(temporary, remote, staged)
            if outcome == 'second-401':
                raise cloud_listing.provider_error(rejected, **options)
            if outcome == 'revoked':
                raise cloud_listing.provider_error('oauth2: cannot fetch token: {"error":"invalid_grant"}', **options)
            raise cloud_listing.CloudError('temporary listing failure', True)
        assert dict(read_config(temporary)[remote]) == renewed
        return [dict(Name='after-restart.txt', IsDir=False, Size=4)]

    monkeypatch.setattr(cloud_listing, 'query', query)
    window = SimpleNamespace(state_dir=state, online_profiles=[profile])
    with pytest.raises(cloud_listing.CloudError) as failure:
        online_ui.list_cloud(window, profile, folder, threading.Event(), timeout=.8)
    assert len(calls) == 2
    assert failure.value.repair_login is (outcome == 'revoked')
    accepted = outcome in ('temporary', 'second-401')
    assert dict(read_config(configuration)[remote]) == (renewed if accepted else original)
    assert cloud_binding.check(configuration, profile) == identity
    assert dict(read_config(configuration)['oc_control']) == control
    if accepted:
        assert failure.value.retryable and not failure.value.retry_authorization
        reopened = SimpleNamespace(state_dir=state, online_profiles=[profile])
        assert [item.name for item in online_ui.list_cloud(reopened, profile, folder, threading.Event())] == ['after-restart.txt']
        assert len(calls) == 3
    assert all(not location.parent.exists() for location in calls)


@pytest.mark.parametrize(('provider', 'hash_type', 'hash_key'), [
    ('dropbox', 'dropbox', 'dropbox'),
    ('drive', 'md5', 'MD5'),
])
def test_windows_cloud_thumbnail_cache_detects_same_timestamp_replacement(tmp_path, monkeypatch,
                                                                        provider, hash_type, hash_key):
    from types import SimpleNamespace
    from opencommander.media import ThumbnailCache

    state = tmp_path / 'state'
    profile = dict(id='oc_fixture', kind=provider, name='Fixture')
    window = SimpleNamespace(state_dir=state, online_profiles=[profile])
    directory = online_ui.mount_path(state, profile['id'])
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture')
    listing = [
        dict(Name=name, ID=name, IsDir=False, Size=4096, ModTime='2025-01-01T00:00:00Z',
             Hashes={hash_key: content_hash})
        for name, content_hash in (('changed.png', 'abc123'), ('stable.png', 'def456'))
    ]

    def provider_read(_manager, _key, command, *_args, **_options):
        hash_option = command.index('--hash-type')
        assert command[hash_option + 1] == hash_type
        return cloud_listing.CloudRows(listing)

    monkeypatch.setattr(cloud_listing.CloudListings, 'read', provider_read)
    original, stable = online_ui.list_cloud(window, profile, directory, threading.Event())
    listing[0]['Hashes'] = {hash_key: '987654'}
    changed, unchanged = online_ui.list_cloud(window, profile, directory, threading.Event())

    assert original.provider_version == changed.provider_version
    assert ThumbnailCache.key(original) != ThumbnailCache.key(changed)
    assert ThumbnailCache.key(stable) == ThumbnailCache.key(unchanged)


def test_window_confirms_changed_account_only_after_user_accepts(place, monkeypatch):
    from time import monotonic

    from PySide6.QtTest import QTest
    from PySide6.QtWidgets import QApplication, QMessageBox

    from opencommander import ui

    configuration, profile = place
    profile['kind'] = 'drive'
    local = configuration.parent.parent / 'local'
    local.mkdir()
    (local / 'control.txt').write_text('local control', encoding='utf-8')
    state = configuration.parent.parent
    cloud = online_ui.mount_path(state, profile['id'])
    old = dict(credentials('old'), type='drive')
    new = dict(credentials('new'), type='drive')
    newer = dict(credentials('newer'), type='drive')

    def wait_for(condition):
        end = monotonic() + 10
        while monotonic() < end:
            app.processEvents()
            if condition():
                return
            QTest.qWait(20)
        raise AssertionError(left.message.text())

    def query(*_):
        token = json.loads(read_config(configuration)[profile['id']]['token'])
        return [dict(Name=token['access_token'] + '.txt', IsDir=False, Size=1)]

    def file_names(pane):
        return [entry.name for entry in pane.model.entries]

    app = QApplication.instance() or QApplication([])
    monkeypatch.setattr(ui.MainWindow, 'scan_integrations', lambda self: None)
    monkeypatch.setattr(ui, 'remote_location', lambda path: path == cloud)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture')
    monkeypatch.setattr(cloud_listing, 'query', query)
    write_config(configuration, profile['id'], old)
    window = ui.MainWindow(state, local, local)
    window.language = 'en'
    window.online_profiles = [profile]
    left, right = window.panes
    window.show()
    try:
        left.navigate(cloud)
        wait_for(lambda: file_names(left) == ['access-old.txt'] and file_names(right) == ['control.txt'])
        write_config(configuration, profile['id'], new)
        left.refresh()
        wait_for(lambda: left.retry_loading.text() == 'Confirm account binding …')
        assert not file_names(left)

        def dismiss(prompt):
            assert prompt.standardButton(prompt.defaultButton()) == QMessageBox.No
            return QMessageBox.No

        monkeypatch.setattr(QMessageBox, 'exec', dismiss)
        left.retry_loading.click()
        assert not file_names(left)

        def change_while_open(*_):
            write_config(configuration, profile['id'], newer)
            return QMessageBox.Yes

        monkeypatch.setattr(QMessageBox, 'exec', change_while_open)
        left.retry_loading.click()
        wait_for(lambda: 'account changed' in window.status.text() and not window.busy)
        assert not file_names(left)

        monkeypatch.setattr(QMessageBox, 'exec', lambda *_: QMessageBox.Yes)
        left.retry_loading.click()
        wait_for(lambda: file_names(left) == ['access-newer.txt'])
        assert window.status.text() == 'Account binding confirmed'
        assert file_names(right) == ['control.txt']
    finally:
        window.close()


@pytest.mark.parametrize('language,title,button_labels,action', [
    ('en', 'Confirm account binding', ('&Yes', '&No'), 'Confirm account binding …'),
    ('de', 'Kontobindung bestätigen', ('&Ja', '&Nein'), 'Kontobindung bestätigen …'),
])
def test_restored_place_repeats_account_confirmation_only_on_user_request(
        place, monkeypatch, language, title, button_labels, action):
    from time import monotonic

    from PySide6.QtTest import QTest
    from PySide6.QtWidgets import QApplication, QMessageBox

    from opencommander import ui

    config, profile = place
    state = config.parent.parent
    local = state / 'local'
    local.mkdir()
    cloud = online_ui.mount_path(state, profile['id'])
    write_config(config, profile['id'], credentials('accepted'))
    identity = cloud_binding.check(config, profile)
    write_config(config, profile['id'], credentials('current'))
    questions = []

    def decline(prompt):
        questions.append(prompt.windowTitle())
        assert prompt.standardButton(prompt.defaultButton()) == QMessageBox.No
        assert prompt.standardButton(prompt.escapeButton()) == QMessageBox.No
        assert (prompt.button(QMessageBox.Yes).text(), prompt.button(QMessageBox.No).text()) == button_labels
        return QMessageBox.No

    def invalid_mount(*_):
        raise cloud_binding.CloudBindingChanged()

    app = QApplication.instance() or QApplication([])
    monkeypatch.setattr(ui.MainWindow, 'scan_integrations', lambda self: None)
    monkeypatch.setattr(online_ui, 'mount_profile', invalid_mount)
    monkeypatch.setattr(QMessageBox, 'exec', decline)
    window = ui.MainWindow(state, local, local)
    window.language = language
    window.online_profiles = [profile]
    pane = window.panes[0]
    window.show()

    def restore():
        window.retry_online_restore(profile)
        deadline = monotonic() + 6
        while window.opening_online and monotonic() < deadline:
            app.processEvents()
            QTest.qWait(20)
        assert not window.opening_online

    try:
        pane.navigate(cloud, online_restore=(profile, ''))
        restore()
        assert questions == [title]
        restore()
        assert questions == [title]
        assert pane.retry_loading.text() == action
        pane.retry_loading.click()
        assert questions == [title] * 2
        assert cloud_binding.preview(config, profile)[0]['identity'] == identity
    finally:
        window.close()


def test_remounted_path_refuses_previous_cloud_transfer_and_undo(place, monkeypatch):
    from pathlib import Path
    from types import SimpleNamespace

    from opencommander import provider_mounts, windows_native
    from opencommander.operations import UndoConflict, require_recorded_provider_mount

    configuration, profile = place
    state = configuration.parent.parent
    root = online_ui.mount_path(state, profile['id'])
    target = root / 'Existing.txt'
    old_config = credentials('original')
    new_config = credentials('new')
    write_config(configuration, profile['id'], old_config)
    original = cloud_binding.check(configuration, profile)
    monkeypatch.setattr(provider_mounts, '_roots', {root})
    monkeypatch.setattr(Path, 'is_mount', lambda path: path == root)

    legacy = {}
    main = SimpleNamespace(state_dir=state)
    cloud_binding.require_profile_generation(main, profile, legacy)
    before = windows_native.mount_identity(target)
    assert before['device'] == str(root) and 'cloud_binding' not in before
    require_recorded_provider_mount(target, legacy)
    write_config(configuration, profile['id'], new_config)
    assert windows_native.mount_identity(target) is None
    with pytest.raises(UndoConflict):
        require_recorded_provider_mount(target, legacy)
    with pytest.raises(cloud_binding.CloudBindingChanged) as unconfirmed:
        cloud_binding.require_profile_generation(main, profile, legacy)
    with pytest.raises(cloud_listing.CloudAccountCheckError, match='Reconnect the original cloud account'):
        cloud_binding.require_profile_generation(main, profile, legacy, for_transfer=True)

    changed = cloud_binding.confirm(configuration, profile, cloud_binding.preview(configuration, profile))
    after = windows_native.mount_identity(target)
    assert changed != original and after['cloud_binding'] == changed and after != before
    with pytest.raises(cloud_listing.CloudAccountCheckError, match='previous cloud account') as previous:
        cloud_binding.require_profile_generation(main, profile, legacy)
    with pytest.raises(cloud_listing.CloudAccountCheckError, match='Reconnect the original cloud account') as resume:
        cloud_binding.require_profile_generation(main, profile, legacy, for_transfer=True)

    from opencommander.history_ui import describe
    for error in (unconfirmed.value, previous.value, resume.value):
        operation = {'records': [], 'transfer_errors': [{'message': str(error)}]}
        assert 'Früherer Übertragungsfehler: Stelle die ursprüngliche Cloud-Verbindung' in describe(operation)
        assert 'Earlier transfer error: Reconnect the original cloud account' in describe(operation, german=False)
    with pytest.raises(UndoConflict) as failure:
        require_recorded_provider_mount(target, legacy)
    assert failure.value.details['code'] == 'cloud_account_changed'
    from opencommander.history_ui import describe_undo_conflict
    assert 'previous cloud account' in describe_undo_conflict(failure.value.details, german=False)
    assert 'bisherigen Cloud-Konto' in describe_undo_conflict(failure.value.details, german=True)

    new_job = {'cloud_binding': changed}
    cloud_binding.require_profile_generation(main, profile, new_job)
    require_recorded_provider_mount(target, new_job)

    # Returning to the proven original credentials restores the legacy
    # generation without allowing either account to undo the other's work.
    write_config(configuration, profile['id'], old_config)
    with pytest.raises(cloud_binding.CloudBindingChanged):
        cloud_binding.require_profile_generation(main, profile, legacy)
    assert cloud_binding.confirm(configuration, profile, cloud_binding.preview(configuration, profile)) == original
    assert windows_native.mount_identity(target) == before
    cloud_binding.require_profile_generation(main, profile, legacy, for_transfer=True)
    require_recorded_provider_mount(target, legacy)
    with pytest.raises(cloud_listing.CloudAccountCheckError, match='Reconnect the original cloud account'):
        cloud_binding.require_profile_generation(main, profile, new_job, for_transfer=True)
    with pytest.raises(UndoConflict) as other_failure:
        require_recorded_provider_mount(target, new_job)
    assert other_failure.value.details['code'] == 'cloud_account_changed'

    write_config(configuration, profile['id'], new_config)
    assert cloud_binding.confirm(configuration, profile, cloud_binding.preview(configuration, profile)) == changed
    cloud_binding.require_profile_generation(main, profile, new_job, for_transfer=True)
    assert len(cloud_binding.preview(configuration, profile)[0]['retired']) == 2


def test_account_confirmation_detaches_only_its_managed_mount(place, monkeypatch):
    from opencommander import windows_mounts

    configuration, profile = place
    root = online_ui.mount_path(configuration.parent.parent, profile['id'])
    calls = []
    monkeypatch.setattr(windows_mounts, 'unmount', calls.append)
    monkeypatch.setattr(windows_mounts, 'processes', lambda: [
        (None, ['rclone.exe', '--config', str(configuration)], profile['id'] + ':', root)
    ])
    assert windows_mounts.detach_for_cloud_binding(root, configuration, profile)
    assert calls == [root]

    monkeypatch.setattr(windows_mounts, 'processes', lambda: [
        (None, ['rclone.exe', '--config', str(configuration.parent / 'other.conf')], profile['id'] + ':', root)
    ])
    with pytest.raises(RuntimeError, match='external mount'):
        windows_mounts.detach_for_cloud_binding(root, configuration, profile)
    assert calls == [root]


def test_read_only_transfer_checkpoint_has_recovery_guidance(tmp_path):
    from opencommander.cloud_binding import describe_transfer_failure
    from opencommander.transfer_store import READ_ONLY_RECOVERY_DATA, TransferStore

    store = TransferStore(tmp_path)
    with pytest.raises(PermissionError, match='profile is read-only') as refused:
        with store.connection() as db:
            db.execute('PRAGMA query_only=ON')
            db.execute('INSERT INTO files VALUES (?, ?, ?, ?)', ('fixture', 0, '.', '{}'))

    assert str(refused.value) == READ_ONLY_RECOVERY_DATA
    legacy = 'attempt to write a readonly database'
    english = describe_transfer_failure(READ_ONLY_RECOVERY_DATA, german=False, can_resume=True)
    german = describe_transfer_failure(READ_ONLY_RECOVERY_DATA, german=True, can_resume=True)
    assert english == describe_transfer_failure(legacy, german=False, can_resume=True)
    assert german == describe_transfer_failure(legacy, german=True, can_resume=True)
    assert 'free space, write access to the profile and the transfer' in english
    assert english.endswith('Then choose Resume.')
    assert 'Speicherplatz, den Schreibzugriff auf das Profil und die Übertragung' in german
    assert german.endswith('Wähle danach «Fortsetzen».')
    assert not store.checkpoints('fixture', 0)
