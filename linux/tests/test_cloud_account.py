import io
import json

import pytest

from opencommander import cloud_account


@pytest.mark.parametrize('kind,payload,name', [
    ('drive', {'user': {'emailAddress': 'test@example.invalid'}}, 'test@example.invalid'),
    ('onedrive', {'owner': {'user': {'displayName': 'QA'}}, 'id': 'selected'}, 'QA'),
    ('onedrive', {'owner': {'user': {'displayName': 'Other'}}, 'id': 'different'}, ''),
    ('dropbox', {'name': {'display_name': 'QA'}}, 'QA'),
    ('pcloud', {'result': 0, 'email': 'test@example.invalid'}, 'test@example.invalid'),
    ('pcloud', {'result': 1000, 'email': 'test@example.invalid'}, ''),
])
def test_display_account_without_reading_folders(monkeypatch, kind, payload, name):
    class Opener:
        def open(self, request, timeout):
            assert request.type == 'https'
            assert 'fixture' not in request.full_url
            assert request.get_method() == ('POST' if kind == 'dropbox' else 'GET')
            assert 'files/' not in request.full_url
            if kind == 'pcloud':
                assert request.host == 'eapi.pcloud.com'
            return io.BytesIO(json.dumps(payload).encode())
    monkeypatch.setattr(cloud_account, 'build_opener', lambda _: Opener())
    config = dict(token='{"access_token":"fixture"}', hostname='eapi.pcloud.com', drive_id='selected')
    assert cloud_account.provider_account(kind, config, 4) == name


def test_apple_account_requires_valid_session(monkeypatch):
    from opencommander import icloud_batch_rename as icloud
    calls = []
    monkeypatch.setattr(icloud, 'cookies', lambda _: 'synthetic')
    monkeypatch.setattr(icloud, 'validate_account', lambda cookie, *, timeout: calls.append((cookie, timeout)))
    assert cloud_account.provider_account('iclouddrive', dict(apple_id='QA'), 5) == 'QA'
    assert calls == [('synthetic', 5)]


def test_apple_identity_uses_verified_session_namespace(monkeypatch):
    from opencommander import icloud_batch_rename as icloud
    from opencommander.operations import SafetyError

    def validate(cookie, *, timeout):
        assert timeout == 2
        if cookie.endswith('expired'):
            raise SafetyError('expired')
        return ('p1-drivews.icloud.com', 'verified-account')

    monkeypatch.setattr(icloud, 'validate_account', validate)
    config = {'cookies': 'X-APPLE-SESSION=fixture', 'apple_id': 'same@example.invalid'}
    assert cloud_account.provider_identity('iclouddrive', config, 2) == ('p1-drivews.icloud.com', 'verified-account')
    with pytest.raises(SafetyError, match='expired'):
        cloud_account.provider_identity('iclouddrive', dict(config, cookies='X-APPLE-SESSION=expired'), 2)


@pytest.mark.parametrize('kind,payload,expected', [
    ('drive', {'user': {'emailAddress': 'same@example.invalid', 'permissionId': 'user123'}}, ('user123',)),
    ('drive', {'user': {'emailAddress': 'same@example.invalid'}}, ()),
    ('onedrive', {'id': 'selected', 'owner': {'user': {'id': 'user123'}}}, ('user123', 'selected')),
    ('onedrive', {'id': 'other', 'owner': {'user': {'id': 'user123'}}}, ()),
    ('onedrive', {'id': 'selected', 'driveType': 'personal', 'owner': {'user': {'displayName': 'QA'}}},
     ('personal', 'selected')),
    ('onedrive', {'id': 'other', 'driveType': 'personal'}, ()),
    ('onedrive', {'id': 'selected', 'driveType': 'business'}, ()),
    ('dropbox', {'account_id': 'dbid:id', 'disabled': False,
                 'root_info': {'root_namespace_id': 'root', 'home_namespace_id': 'home'}}, ('dbid:id', 'root', 'home')),
    ('dropbox', {'account_id': 'dbid:id', 'disabled': False}, ()),
    ('pcloud', {'result': 0, 'userid': 700}, ('eapi.pcloud.com', '700')),
    ('pcloud', {'result': 0, 'userid': True}, ()),
])
def test_provider_identity_requires_account_and_namespace(monkeypatch, kind, payload, expected):
    class Opener:
        def open(self, request, timeout):
            assert request.type == 'https'
            return io.BytesIO(json.dumps(payload).encode())
    monkeypatch.setattr(cloud_account, 'build_opener', lambda _: Opener())
    section = dict(token='{"access_token":"fixture"}', drive_id='selected', drive_type='personal',
                   hostname='eapi.pcloud.com')
    assert cloud_account.provider_identity(kind, section, 2) == expected


def test_provider_identity_handles_a_truncated_metadata_response(monkeypatch):
    from http.client import IncompleteRead

    class Opener:
        def open(self, request, timeout):
            raise IncompleteRead(b'incomplete')

    monkeypatch.setattr(cloud_account, 'build_opener', lambda _: Opener())
    assert cloud_account.provider_identity('drive', {'token': '{"access_token":"fixture"}'}, 2) == ()


@pytest.mark.parametrize('scenario', ['duplicate', 'different_root', 'different_client', 'different_grant',
                                      'different_account', 'unavailable', 'cancelled'])
def test_matching_connection_requires_two_live_accounts(monkeypatch, tmp_path, scenario):
    from threading import Event
    from opencommander.server_connections import write_config

    path = tmp_path / 'rclone.conf'
    section = dict(type='drive', scope='drive', client_id='client', root_folder_id='root')
    write_config(path, 'oc_new', dict(section, token='{"access_token":"new","scope":"drive"}'))
    saved = dict(section, token='{"access_token":"old","scope":"drive"}')
    if scenario == 'different_root':
        saved['root_folder_id'] = 'other'
    if scenario == 'different_client':
        saved['client_id'] = 'other'
    if scenario == 'different_grant':
        saved['token'] = '{"access_token":"old","scope":"drive.readonly"}'
    write_config(path, 'oc_saved', saved)
    fixture = []

    def identity(kind, row, timeout):
        token = json.loads(row['token'])['access_token']
        fixture.append(token)
        if token == 'old' and scenario == 'unavailable':
            return ()
        return ('other',) if token == 'old' and scenario == 'different_account' else ('id',)

    monkeypatch.setattr(cloud_account, 'provider_identity', identity)
    cancel = Event()
    if scenario == 'cancelled':
        cancel.set()
    match = cloud_account.matching_connection('drive', path, 'oc_new', [('oc_saved', path)], cancel)
    assert match == ('oc_saved' if scenario == 'duplicate' else None)
    assert fixture == (['new', 'old'] if scenario in ('duplicate', 'different_account', 'unavailable') else [])


@pytest.mark.parametrize('kind', ['drive', 'onedrive', 'dropbox'])
@pytest.mark.parametrize('scenario', ['renewed', 'failed', 'different_account', 'changed_settings', 'quota_failed'])
def test_matching_connection_renews_expired_saved_oauth(monkeypatch, tmp_path, kind, scenario):
    from threading import Event, Lock
    from opencommander import cloud_listing, rclone_runtime
    from opencommander.server_connections import write_config

    path = tmp_path / 'rclone.conf'
    section = dict(type=kind, root_folder_id='fixture')
    fresh = '{"access_token":"new","refresh_token":"new-refresh","expiry":"2099-01-01T00:00:00Z"}'
    expired = '{"access_token":"expired","refresh_token":"existing-refresh","expiry":"2000-01-01T00:00:00Z"}'
    renewed = '{"access_token":"renewed","refresh_token":"existing-refresh","expiry":"2099-01-01T00:00:00Z"}'
    write_config(path, 'oc_new', dict(section, token=fresh))
    write_config(path, 'oc_saved', dict(section, token=expired))
    calls = []
    lock = Lock()
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: '/fixture/rclone')

    def query(command, cancel, deadline, **options):
        assert lock.locked()
        assert command[:4] == ['/fixture/rclone', '--config', str(path), '--ask-password=false']
        assert command[-4:] == ['about', '--json', '--', 'oc_saved:']
        assert options['kind'] == kind and options['single_item']
        calls.append('renew')
        if scenario == 'failed':
            raise cloud_listing.CloudError('unavailable', retryable=True)
        root = 'changed' if scenario == 'changed_settings' else 'fixture'
        write_config(path, 'oc_saved', dict(section, token=renewed, root_folder_id=root))
        if scenario == 'quota_failed':
            raise cloud_listing.CloudError('quota unavailable', retryable=True)
        return {}

    def identity(provider, row, timeout):
        assert provider == kind and 0 < timeout <= 2
        access = json.loads(row['token'])['access_token']
        assert access in ('new', 'renewed')
        calls.append(access)
        return ('other',) if access == 'renewed' and scenario == 'different_account' else ('same',)

    monkeypatch.setattr(cloud_listing, 'query', query)
    monkeypatch.setattr(cloud_account, 'provider_identity', identity)
    match = cloud_account.matching_connection(kind, path, 'oc_new', [('oc_saved', path)], Event(),
                                              renewal_locks={'oc_saved': lock})
    assert match == ('oc_saved' if scenario in ('renewed', 'quota_failed') else None)
    assert calls == (['new', 'renew'] if scenario in ('failed', 'changed_settings') else ['new', 'renew', 'renewed'])
    assert not lock.locked()


@pytest.mark.parametrize('status,usage,expected', [
    (200, {'totalStorageInBytes': 8192, 'usedStorageInBytes': 2048}, {'total': 8192, 'used': 2048, 'free': 6144}),
    (200, {'totalStorageInBytes': 8192, 'usedStorageInBytes': 0}, {'total': 8192, 'used': 0, 'free': 8192}),
    (200, {'totalStorageInBytes': 1024, 'usedStorageInBytes': 2048}, {'total': 1024, 'used': 2048, 'free': 0}),
    (200, {'usedStorageInBytes': 14}, {'used': 14}),
    (200, {'totalStorageInBytes': -1, 'usedStorageInBytes': False}, {}),
    (200, None, {}),
    (503, {}, {}),
])
def test_icloud_storage_reads_only_account_totals(monkeypatch, status, usage, expected):
    import http.client
    from opencommander import icloud_batch_rename as icloud

    calls = []
    class Connection:
        def __init__(self, host, timeout):
            assert host == 'setup.icloud.com' and timeout == 4

        def request(self, method, path, headers):
            assert headers['Cookie'] == 'fixture'
            calls.append((method, path))

        def getresponse(self):
            result = io.BytesIO(json.dumps({'storageUsageInfo': usage}).encode())
            result.status = status
            return result

        def close(self):
            calls.append('closed')

    monkeypatch.setattr(http.client, 'HTTPSConnection', Connection)
    monkeypatch.setattr(icloud, 'cookies', lambda _: 'fixture')
    assert cloud_account.icloud_storage({}, 4) == expected
    assert calls == [('GET', '/setup/ws/1/storageUsageInfo'), 'closed']


@pytest.mark.parametrize('status, payload, expected', [
    (200, {'dsInfo': {'dsid': '123'}, 'webservices': {'drivews': {'url': 'https://drivews.icloud.com'}}}, 'active'),
    (401, {}, 'repair'),
    (421, {'reason': 'Invalid global session'}, 'repair'),
    (421, {}, 'unavailable'),
    (403, {}, 'unavailable'),
    (429, {}, 'unavailable'),
    (503, {}, 'unavailable'),
])
def test_saved_icloud_status_distinguishes_expired_session(tmp_path, monkeypatch, status, payload, expected):
    import http.client
    from threading import Event
    from opencommander import connections_ui, rclone_runtime
    from opencommander.cloud_trash import configuration_section

    profile = dict(id='oc_qa', kind='iclouddrive', name='QA')
    config = tmp_path / 'rclone.conf'
    config.write_text('[oc_qa]\ntype = iclouddrive\ncookies = X-APPLE-QA=fixture\n')
    before = config.read_bytes()
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: '/fixture/rclone')
    monkeypatch.setattr(connections_ui, 'validate', lambda *args, **kwargs: None)

    class Connection:
        def __init__(self, host, timeout):
            assert host == 'setup.icloud.com'

        def request(self, method, path, body, headers):
            assert method == 'POST' and path == '/setup/ws/1/validate'
            assert headers['Cookie'] == 'X-APPLE-QA=fixture'

        def getresponse(self):
            response = io.BytesIO(json.dumps(payload).encode())
            response.status = status
            return response

        def close(self):
            pass

    monkeypatch.setattr(http.client, 'HTTPSConnection', Connection)
    assert configuration_section(config, 'oc_qa:', 'iclouddrive')['cookies'] == 'X-APPLE-QA=fixture'
    assert connections_ui.check_cloud(config, profile, Event()) == expected
    assert config.read_bytes() == before


@pytest.mark.parametrize('reported, direct, expected', [
    ({'used': -1}, {'used': 2, 'total': 8, 'free': 6}, {'used': 2, 'total': 8, 'free': 6}),
    ({'used': 3}, {}, {'used': 3}),
    ({'used': 3}, {'total': 8}, {'used': 3, 'total': 8}),
    ({'used': 3, 'free': 5}, {'used': 2, 'total': 8}, {'used': 3, 'free': 5}),
    ({'used': 0, 'total': 8, 'free': 8}, None, {'used': 0, 'total': 8, 'free': 8}),
])
def test_apple_metadata_fallback_never_scans_drive(tmp_path, monkeypatch, reported, direct, expected):
    import threading
    from types import SimpleNamespace
    from opencommander import cloud_listing, properties_ui, rclone_runtime
    from opencommander.online_ui import private_config

    main = SimpleNamespace(state_dir=tmp_path)
    profile = dict(id='oc_qa', kind='iclouddrive', name='QA')
    private_config(tmp_path).write_text('[oc_qa]\ntype = iclouddrive\n')
    calls = []

    def query(command, *args, **kwargs):
        assert command[-1] == 'oc_qa:'
        if 'about' in command:
            return reported
        assert 'userinfo' in command
        return {'Name': 'QA'}

    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_listing, 'query', query)
    monkeypatch.setattr(cloud_account, 'icloud_storage', lambda *_: calls.append('quota') or direct)
    assert properties_ui.cloud_place_properties(main, profile, threading.Event()) == ('QA', expected)
    assert calls == ([] if direct is None else ['quota'])


@pytest.mark.parametrize('outcome', ['temporary', 'revoked', 'no_quota'])
def test_account_name_failure_does_not_discard_verified_capacity(tmp_path, monkeypatch, outcome):
    from threading import Event
    from types import SimpleNamespace
    from opencommander import cloud_listing, icloud_batch_rename, properties_ui, rclone_runtime
    from opencommander.online_ui import private_config
    from opencommander.operations import SafetyError

    main = SimpleNamespace(state_dir=tmp_path)
    profile = dict(id='oc_qa', kind='iclouddrive', name='QA')
    private_config(tmp_path).write_text('[oc_qa]\ntype = iclouddrive\n')
    quota = {} if outcome == 'no_quota' else {'total': 8, 'used': 3, 'free': 5}
    calls = []

    def query(command, *args, **kwargs):
        assert command[-1] == 'oc_qa:'
        if 'about' in command:
            return quota
        assert 'userinfo' in command
        raise cloud_listing.CloudError('Name endpoint unavailable')

    def name(kind, section, timeout):
        assert kind == 'iclouddrive' and 0 < timeout <= 6
        calls.append('name')
        if outcome == 'revoked':
            raise icloud_batch_rename.SessionRejected('Synthetic rejection')
        raise SafetyError('Synthetic metadata outage')

    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'rclone')
    monkeypatch.setattr(cloud_listing, 'query', query)
    monkeypatch.setattr(cloud_account, 'provider_account', name)
    monkeypatch.setattr(cloud_account, 'icloud_storage', lambda *_: calls.append('quota') or {})
    if outcome == 'revoked':
        with pytest.raises(cloud_listing.CloudError) as error:
            properties_ui.cloud_place_properties(main, profile, Event())
        assert error.value.authentication
    else:
        assert properties_ui.cloud_place_properties(main, profile, Event()) == ('', quota)
    assert calls == (['quota', 'name'] if outcome == 'no_quota' else ['name'])
