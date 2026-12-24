import configparser
import secrets
import threading

import pytest

from opencommander import cloud_config, online_ui, rclone_runtime


@pytest.mark.parametrize('error,expected', [
    ('403 shared client_id is retired; quota rateLimitExceeded', 'Herausgeber'),
    ('401 invalid_grant', 'Erneut anmelden'),
    ('403 userRateLimitExceeded quota', 'Später'),
])
def test_google_failure_explains_action_without_echoing_private_reply(error, expected):
    private = 'synthetic-private-token-should-not-appear'
    message = cloud_config.login_error('drive', error + '\n' + private)
    assert expected in message
    assert private not in message


@pytest.mark.parametrize('error,expected', [
    ('SRP complete: HTTP error 401 Unauthorized', '401'),
    ('Missing PCS cookies from the request', 'Webzugriff'),
    ('iCloud session expired (HTTP 401)', 'iCloud-Sitzung abgelaufen'),
    ('trust token expired', 'neuen Bestätigungscode'),
    ('password: base64 decode failed when revealing password - is it obscured?', 'Passwort'),
])
def test_icloud_auth_failure_explains_category_without_echoing_reply(error, expected):
    private = 'synthetic-private-provider-reply'
    message = cloud_config.login_error('iclouddrive', error + '\n' + private)
    assert expected in message
    assert private not in message


@pytest.mark.parametrize('length', [8, 22])
def test_actual_icloud_password_question_stores_encoded_value(tmp_path, length):
    if not rclone_runtime.binary():
        pytest.skip('rclone unavailable')
    config = online_ui.private_config(tmp_path / 'state')
    cancel = threading.Event()
    secret = secrets.token_urlsafe(32)[:length]
    value = online_ui.command_json(config, ['config', 'create', 'oc_fixture', 'iclouddrive', '--all', '--non-interactive'], cancel)
    for name, answer in [('service', 'drive'), ('apple_id', 'test@example.invalid'), ('password', secret)]:
        assert value['Option']['Name'] == name
        value = online_ui.command_json(config, ['config', 'update', 'oc_fixture', '--all', '--non-interactive', '--continue', '--state', value['State']],
                                       cancel, result=answer, password_result=name == 'password', timeout=5)
    # Stop before Apple's authentication: all-set must store rclone wire format,
    # and plaintext of either short or base64-shaped length must never persist.
    assert value['Option']['Name'] == 'config_fs_advanced'
    parser = configparser.ConfigParser(interpolation=None)
    parser.read(config)
    assert parser['oc_fixture']['password'] != secret
    assert cloud_config.obscured(parser['oc_fixture']['password'])
    from desktop_test_support import assert_private_file
    assert_private_file(config)


def test_incomplete_onedrive_requires_login_and_drive_selection(tmp_path):
    config = tmp_path / 'config'
    config.write_text('[oc_test]\ntype = onedrive\n')
    with pytest.raises(cloud_config.CloudSetupError, match='Anmeldung nicht abgeschlossen'):
        cloud_config.validate(config, 'oc_test')
    config.write_text('[oc_test]\ntype = onedrive\ntoken = {"access_token":"synthetic-fixture"}\n')
    with pytest.raises(cloud_config.CloudSetupError, match='Laufwerk'):
        cloud_config.validate(config, 'oc_test')
    config.write_text(config.read_text() + 'drive_id = fixture-drive\ndrive_type = personal\n')
    cloud_config.validate(config, 'oc_test')


@pytest.mark.parametrize('hostname', ['', 'api.pcloud.com', 'eapi.pcloud.com'])
def test_pcloud_accepts_us_and_eu_oauth_profiles(tmp_path, hostname):
    config = tmp_path / 'config'
    config.write_text('[oc_test]\ntype = pcloud\nhostname = ' + hostname + '\n')
    with pytest.raises(cloud_config.CloudSetupError, match='Sign-in incomplete'):
        cloud_config.validate(config, 'oc_test', expected_kind='pcloud')
    config.write_text(config.read_text() + 'token = {"access_token":"synthetic-fixture"}\n')
    cloud_config.validate(config, 'oc_test', expected_kind='pcloud')


@pytest.mark.parametrize('option', [
    'hostname = example.invalid', 'auth_url = https://example.invalid',
    'token_url = https://example.invalid', 'username = fixture', 'password = fixture',
    'client_credentials = true',
])
def test_pcloud_rejects_config_that_bypasses_official_oauth(tmp_path, option):
    config = tmp_path / 'config'
    config.write_text('[oc_test]\ntype = pcloud\ntoken = {"access_token":"synthetic-fixture"}\n' + option + '\n')
    with pytest.raises(cloud_config.CloudSetupError, match='official browser sign-in'):
        cloud_config.validate(config, 'oc_test', expected_kind='pcloud')


def test_icloud_cannot_complete_before_device_verification(tmp_path):
    config = tmp_path / 'config'
    value = cloud_config.obscure(secrets.token_urlsafe(12), threading.Event())
    config.write_text('[oc_test]\ntype = iclouddrive\napple_id = test@example.invalid\npassword = ' + value + '\n')
    with pytest.raises(cloud_config.CloudSetupError, match='Bestätigung'):
        cloud_config.validate(config, 'oc_test')
    config.write_text(config.read_text() + 'trust_token = synthetic-fixture\ncookies = synthetic-fixture\n')
    cloud_config.validate(config, 'oc_test')


def test_config_login_exception_keeps_apple_category_without_provider_reply(tmp_path):
    config = tmp_path / 'private.conf'
    config.write_text('[fixture]\ntype = iclouddrive\n')
    private = 'synthetic-private-provider-reply'
    failure = cloud_config.config_login_exception(config, 'fixture', 'session expired ' + private)
    assert isinstance(failure, cloud_config.ICloudLoginError)
    assert failure.key == 'icloud_error_expired'
    assert private not in str(failure)
    assert private not in repr(vars(failure))
    generic = cloud_config.config_login_exception(config, 'missing', private)
    assert type(generic) is RuntimeError and private not in str(generic)


@pytest.mark.parametrize('provider,reply', [
    ('iclouddrive', 'session expired'),
    ('drive', 'rate limit'),
    ('onedrive', 'unavailable'),
    (None, 'unavailable'),
])
def test_config_login_error_preserves_text_for_cloud_validation(tmp_path, provider, reply):
    from opencommander.cloud_config import config_login_error

    config = tmp_path / 'fixture.conf'
    if provider:
        config.write_text(f'[fixture]\ntype = {provider}\n')
    private = 'synthetic-private-reply'
    message = config_login_error(config, 'fixture', reply + ' ' + private)
    assert isinstance(message, str)
    assert message == cloud_config.login_error(provider, reply)
    assert private not in message


@pytest.mark.parametrize('service,allowed', [
    ('', True), ('service = drive', True), ('service = photos', False),
    ('service = other', False), ('service =', False), ('service = drive\nservice = photos', False),
])
def test_icloud_service_selection_before_login_or_listing(tmp_path, service, allowed):
    config = tmp_path / 'config'
    config.write_text('[unrelated]\ntype = iclouddrive\nservice = photos\n'
                      '[fixture]\ntype = iclouddrive\n' + service + '\n')
    if allowed:
        with pytest.raises(cloud_config.CloudSetupError, match='Apple-ID'):
            cloud_config.validate(config, 'fixture', expected_kind='iclouddrive')
    else:
        with pytest.raises(cloud_config.CloudSetupError, match='iCloud Drive'):
            cloud_config.validate(config, 'fixture', expected_kind='iclouddrive')


@pytest.mark.parametrize('reply, expected', [
    ('provider response error: access_denied', 'Browser sign-in denied'),
    ('provider response error: authorization_declined', 'Browser sign-in denied'),
    ('provider response error: expired_token', 'Authentication timed out'),
    ('provider response error: authorization_pending', 'Online configuration failed'),
])
def test_browser_login_errors_translate_only_terminal_provider_replies(reply, expected):
    detail = ' synthetic-private-reply'
    message = cloud_config.login_error('onedrive', reply + detail)
    assert expected in message
    assert detail not in message


@pytest.mark.parametrize('kind', ['drive', 'onedrive'])
def test_temporary_login_storage_failure_preserves_profile(tmp_path, monkeypatch, kind):
    from types import SimpleNamespace
    from opencommander import cloud_listing, connections_ui

    profile = dict(id='oc_storage', kind=kind, name='QA')
    missing = tmp_path / 'online/rclone.conf'
    assert connections_ui.check_cloud(missing, profile, threading.Event()) == 'unavailable'
    with pytest.raises(OSError, match='Online-Profil'):
        online_ui.mount_profile(SimpleNamespace(state_dir=tmp_path), profile, threading.Event())
    assert not missing.exists()
    config = online_ui.private_config(tmp_path)
    assert connections_ui.check_cloud(config, profile, threading.Event()) == 'unavailable'
    original = f'[oc_storage]\ntype = {kind}\ntoken = {{"access_token":"fixture"}}\ndrive_id = QA\ndrive_type = personal\n'
    config.write_text(original)
    def failed(*args, **kwargs):
        raise cloud_listing.provider_error('Failed to save config: no space left on device. Token expired', kind=kind)
    monkeypatch.setattr(cloud_listing, 'query', failed)
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'rclone-test')
    assert connections_ui.check_cloud(config, profile, threading.Event()) == 'unavailable'
    assert config.read_text() == original
    assert cloud_listing.provider_error('invalid_grant', kind=kind).authentication
