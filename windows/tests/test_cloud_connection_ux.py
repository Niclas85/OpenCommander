"""Windows regressions for the direct cloud settings and WinFsp fallback."""
from contextlib import nullcontext
import io
import json
from threading import Event
from types import SimpleNamespace
import winreg

from PySide6.QtCore import Qt
from PySide6.QtWidgets import QPushButton
import pytest

from opencommander import cloud_binding, cloud_properties, rclone_runtime, server_connections, winfsp
from opencommander.cloud_config import login_error
from opencommander.cloud_listing import CloudError
from opencommander.filesystem import Entry
from opencommander.online_ui import private_config
from test_ui import app, window


@pytest.mark.parametrize('available_view', [winreg.KEY_WOW64_32KEY, winreg.KEY_WOW64_64KEY, None])
def test_winfsp_detects_both_views_and_default_path(tmp_path, monkeypatch, available_view):
    installed = tmp_path / 'WinFsp'
    library = installed / 'bin/winfsp-x64.dll'
    library.parent.mkdir(parents=True)
    library.touch()
    monkeypatch.setattr(winfsp.platform, 'machine', lambda: 'AMD64')
    monkeypatch.setenv('ProgramFiles(x86)', str(tmp_path))
    calls = []

    def read_key(hive, name, _, access):
        assert hive == winreg.HKEY_LOCAL_MACHINE and name == r'SOFTWARE\WinFsp'
        calls.append(access)
        if available_view is None or access != winreg.KEY_READ | available_view:
            raise FileNotFoundError
        return nullcontext()

    monkeypatch.setattr(winreg, 'OpenKey', read_key)
    monkeypatch.setattr(winreg, 'QueryValueEx', lambda *_: (str(installed), winreg.REG_SZ))
    assert winfsp.runtime() == library
    assert calls == [winreg.KEY_READ | winreg.KEY_WOW64_32KEY, winreg.KEY_READ | winreg.KEY_WOW64_64KEY]


def test_winfsp_setup_can_retry_or_open_read_only(window, monkeypatch):
    from opencommander.cloud_connection_ui import show_winfsp_setup

    attempts = []
    errors = iter([winfsp.WinFspUnavailable(), None])

    def check():
        current = next(errors)
        if current:
            raise current

    monkeypatch.setattr(winfsp, 'runtime', check)
    dialog = show_winfsp_setup(window, winfsp.WinFspUnavailable(), lambda: attempts.append('retry'),
                              direct=lambda: attempts.append('direct'))
    button = next(b for b in dialog.findChildren(QPushButton) if b.text() == window.tr_key('winfsp_recheck'))
    button.click()
    assert dialog.isVisible() and not attempts
    button.click()
    assert attempts == ['retry']
    other = show_winfsp_setup(window, winfsp.WinFspUnavailable(), lambda: attempts.append('retry'),
                             direct=lambda: attempts.append('direct'))
    next(b for b in other.findChildren(QPushButton) if b.text() == window.tr_key('cloud_direct')).click()
    assert attempts == ['retry', 'direct']


@pytest.mark.parametrize('kind', cloud_properties.PROVIDERS)
def test_properties_use_only_account_metadata_commands(monkeypatch, tmp_path, kind):
    profile = dict(id='oc_metadata', name='QA account', kind=kind, remote_directory='QA Folder')
    main = SimpleNamespace(state_dir=tmp_path, online_profiles=[profile])
    config = private_config(main.state_dir)
    section = {'type': kind}
    if kind == 'iclouddrive':
        section['apple_id'] = 'qa@example.invalid'
    if kind in ('drive', 'dropbox', 'onedrive'):
        section['token'] = json.dumps(dict(access_token='QA', refresh_token='QA', expiry='2099-01-01T00:00:00Z'))
    server_connections.write_config(config, profile['id'], section)
    cloud_binding.check(config, profile)
    settings = config.read_bytes()
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(rclone_runtime, 'icloud_binary', lambda: 'rclone-fixture')
    monkeypatch.setenv('RCLONE_CONFIG_METADATA_TOKEN', 'untrusted ambient override')
    calls = []

    def query(args, cancel, deadline, **options):
        calls.append(args[3])
        assert options['result_type'] is dict and options['optional_feature']
        assert not any(key.startswith('RCLONE_') for key in options['environment'])
        assert args[-2:] == ['--', 'oc_metadata:']
        if args[3] == 'config':
            assert args[4] == 'userinfo'
            return {'Display Name': 'QA account', 'token': 'must never appear'}
        return {} if kind == 'iclouddrive' else {'total': 2048, 'used': 0, 'free': -1,
                                                     'remaining': 0 if kind == 'onedrive' else None}

    monkeypatch.setattr(cloud_properties, 'query', query)
    result = cloud_properties.read_properties(main, profile, Event())
    if kind == 'iclouddrive':
        assert calls == ['about']
        assert result == cloud_properties.CloudProperties(account='qa@example.invalid')
    else:
        assert calls == ['about', 'config']
        assert result == cloud_properties.CloudProperties(total=2048, used=0, free=0 if kind == 'onedrive' else None,
                                                         account='QA account', reachable=True)
    assert config.read_bytes() == settings

@pytest.mark.parametrize(('kind', 'region', 'url', 'payload'), [
    ('drive', '', 'https://www.googleapis.com/drive/v3/about?fields=user(displayName,emailAddress)',
     {'user': {'displayName': 'Fixture account'}}),
    ('onedrive', '', 'https://graph.microsoft.com/v1.0/me?$select=displayName,mail,userPrincipalName',
     {'displayName': 'Fixture account'}),
    ('dropbox', '', 'https://api.dropboxapi.com/2/users/get_current_account',
     {'name': {'display_name': 'Fixture account'}}),
    ('pcloud', 'eapi.pcloud.com', 'https://eapi.pcloud.com/userinfo',
     {'result': 0, 'email': 'Fixture account'}),
])
def test_account_fallback_uses_only_official_metadata_endpoint(monkeypatch, kind, region, url, payload):
    def open_metadata(request, timeout):
        assert request.full_url == url
        assert request.get_header('Authorization') == 'Bearer synthetic-test'
        assert request.get_method() == ('POST' if kind == 'dropbox' else 'GET')
        return io.BytesIO(json.dumps(payload).encode())

    monkeypatch.setattr(cloud_properties, 'build_opener', lambda _: SimpleNamespace(open=open_metadata))
    section = dict(token=json.dumps({'access_token': 'synthetic-test'}), hostname=region)
    assert cloud_properties._provider_account(kind, section, 2) == 'Fixture account'
    assert cloud_properties._provider_account(kind, dict(section, impersonate='other'), 2) == ''


def test_property_error_distinguishes_invalid_session_without_discarding_profile(monkeypatch, tmp_path):
    profile = dict(id='oc_metadata', name='QA account', kind='pcloud')
    main = SimpleNamespace(state_dir=tmp_path, online_profiles=[profile])
    config = private_config(main.state_dir)
    server_connections.write_config(config, profile['id'], {'type': 'pcloud'})
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'rclone-fixture')

    def invalid(*_, **__):
        raise CloudError('private test reply', repair_login=True)

    monkeypatch.setattr(cloud_properties, 'query', invalid)
    before = config.read_bytes()
    assert cloud_properties.read_properties(main, profile, Event()).repair_login
    assert config.read_bytes() == before and main.online_profiles == [profile]


def test_new_connection_and_saved_accounts_are_separate(window, app, monkeypatch):
    profiles = [dict(id='oc_dropbox1', name='QA Dropbox 1', kind='dropbox'),
                dict(id='oc_dropbox2', name='QA Dropbox 2', kind='dropbox')]
    window.online_profiles = profiles
    window.location_settings()
    window.location_settings_dialog.online_button.click()
    dialog = window.online_dialog
    assert dialog.isVisible()
    dialog.provider.setCurrentIndex(dialog.provider.findData('dropbox'))
    assert 'Dropbox' in dialog.next_button.text()
    assert 'Weiteres' in dialog.next_button.text() or 'another' in dialog.next_button.text()
    assert not dialog.saved_controls.isVisible() and dialog.provider.isVisible()
    dialog.manage_saved()
    assert dialog.saved_dialog.isVisible() and dialog.saved.count() == 2
    dialog.saved.setCurrentIndex(1)
    opened = []
    monkeypatch.setattr(window, 'open_online_profile', lambda profile, **opts: opened.append((profile, opts)))
    dialog.repair_saved()
    assert opened == [(profiles[1], {'repair': True})]
    assert not dialog.saved_dialog.isVisible() and window.online_profiles == profiles
    dialog.close()


def test_direct_cloud_lists_only_the_selected_scope(window, app, monkeypatch):
    from opencommander import online_ui
    profile = dict(id='oc_direct', kind='dropbox', name='QA files', remote_directory='fixed-qa')
    window.online_profiles = [profile]
    root = online_ui.mount_path(window.state_dir, profile['id'])
    paths = []

    def listing(main, current, directory, cancel):
        assert current == profile
        paths.append(directory)
        return [Entry('QA child', directory / 'QA child', True, 0, 0)] if directory == root else []

    monkeypatch.setattr(online_ui, 'list_cloud', listing)
    dialog = window.open_direct_cloud(profile)
    from test_ui import wait
    wait(app, lambda: dialog.files.count() > 0)
    assert dialog.files.item(0).text() == 'QA child'
    assert dialog.files.item(0).data(Qt.UserRole) == 'QA child'
    dialog.open_folder(dialog.files.item(0))
    wait(app, lambda: len(paths) == 2 and dialog.files.count() > 0)
    assert paths == [root, root / 'QA child'] and not root.exists()
    dialog.close()


@pytest.mark.parametrize(('reply', 'expected'), [
    ('access_denied: App is not verified, confidential response', 'verification'),
    ('redirect_uri_mismatch: private callback', 'registration'),
    ('admin_policy_enforced: private org', 'Workspace'),
    ('access_denied', 'denied'),
])
def test_google_approval_errors_are_actionable_and_remove_raw_details(reply, expected):
    message = login_error('drive', reply)
    assert expected in message
    assert not any(value in message for value in ('confidential response', 'private callback', 'private org'))
