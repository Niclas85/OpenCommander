"""Isolated Windows checks for private Cloud OAuth transactions."""
import hashlib
import json
from pathlib import Path
import threading

from PySide6.QtCore import QSettings, Qt
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QPushButton
import pytest

from desktop_test_support import assert_private_file
from opencommander import cloud_listing, online_ui, public_oauth, server_connections
from test_ui import app, wait, window


@pytest.mark.parametrize('kind', ['drive', 'dropbox'])
@pytest.mark.parametrize('action', ['cancel', 'reset', 'close', 'success', 'reconnect_cancel', 'reconnect_success'])
def test_cloud_login_commits_only_successful_attempt(window, app, monkeypatch, kind, action):
    config = online_ui.private_config(window.state_dir)
    existing = dict(id='oc_existing', name='Saved test connection', kind=kind)
    control = dict(id='oc_other', name='Independent test connection', kind='dropbox')
    window.online_profiles = [existing, control]
    window.save_online_profiles()
    old = dict(type=kind, token='{"access_token":"still-working"}')
    separate = dict(type='dropbox', token='{"access_token":"independent"}')
    server_connections.write_config(config, existing['id'], old)
    server_connections.write_config(config, control['id'], separate)
    def digest():
        return hashlib.sha256(config.read_bytes()).hexdigest()

    original = digest()
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    monkeypatch.setattr(cloud_listing, 'query', lambda *args, **kwargs: [])
    monkeypatch.setattr(public_oauth, 'select_client', lambda *args: ('', ''))
    monkeypatch.setattr(public_oauth, 'select_native', lambda *args: None)
    monkeypatch.setattr(online_ui, 'remote_location', lambda path: False)
    opened = []
    monkeypatch.setattr(online_ui, 'mount_profile',
                        lambda main, profile, event: opened.append(profile['id']) or main.active.directory)
    entered = threading.Event()
    attempted = []
    successful = action.endswith('success')
    reconnecting = action.startswith('reconnect')
    def authenticate(staging, arguments, cancel, **kwargs):
        assert staging != config and staging.is_relative_to(config.parent)
        assert_private_file(staging)
        identifier = arguments[2]
        if '--continue' not in arguments:
            assert bool(identifier == existing['id']) == reconnecting
            assert server_connections.read_config(staging).sections() == ([existing['id']] if reconnecting else [])
            assert digest() == original
            attempted.append(staging)
            server_connections.write_config(staging, identifier, dict(old, token='{"access_token":"in-flight"}'))
            return {'State': 'fixture', 'Option': {
                'Name': 'config_is_local' if action.endswith('cancel') else 'fixture_manual_question'}}
        assert digest() == original
        if action.endswith('cancel'):
            kwargs['browser_callback']('http://127.0.0.1:53682/auth')
            entered.set()
            assert cancel.wait(5)
            # Even a late nominal success must not replace the saved config.
        else:
            assert successful
        server_connections.write_config(staging, identifier, dict(old, token='{"access_token":"new-fixture"}'))
        return {}

    monkeypatch.setattr(online_ui, 'command_json', authenticate)
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData(kind))
    dialog.saved.setCurrentIndex(0)
    monkeypatch.setattr(dialog, 'open_browser_url', lambda url: True)
    if reconnecting:
        dialog.reconnect_saved()
    else:
        dialog.next_button.click()
    if action.endswith('cancel'):
        wait(app, entered.is_set)
        QTest.mouseClick(dialog.findChild(QPushButton, 'cancelOnlineLogin'), Qt.LeftButton)
        wait(app, lambda: not dialog.pending)
    else:
        wait(app, lambda: not dialog.pending and dialog.state == 'fixture')
        if action == 'reset':
            dialog.reset_login()
        elif action == 'close':
            QTest.keyClick(dialog, Qt.Key_Escape)
        else:
            dialog.continue_auth('ready')
            wait(app, lambda: opened and not dialog.pending)
    final = server_connections.read_config(config)
    assert attempted and not attempted[0].exists()
    assert not list(config.parent.glob('cloud-login-*'))
    assert dict(final[control['id']]) == separate
    if successful:
        assert final[opened[0]]['token'] == '{"access_token":"new-fixture"}'
        assert len(window.online_profiles) == (2 if reconnecting else 3)
        if not reconnecting:
            assert dict(final[existing['id']]) == old
    else:
        assert digest() == original
        assert window.online_profiles == [existing, control]
        assert not opened

@pytest.mark.parametrize('kind', ['drive', 'dropbox', 'onedrive', 'iclouddrive'])
@pytest.mark.parametrize('diagnostic', ['invalid_grant', 'HTTP 503 service unavailable', 'HTTP 429 too many requests'])
@pytest.mark.parametrize('reconnect', [False, True])
def test_cloud_draft_is_verified_before_replacing_saved_credentials(window, app, monkeypatch, kind, diagnostic, reconnect):
    config = online_ui.private_config(window.state_dir)
    saved = dict(id='oc_saved', name='Existing test connection', kind=kind)
    control = dict(id='oc_control', name='Independent connection', kind='dropbox')
    window.online_profiles = [saved, control]
    window.save_online_profiles()
    server_connections.write_config(config, saved['id'], dict(type=kind, token='{"access_token":"existing"}'))
    server_connections.write_config(config, control['id'], dict(type='dropbox', token='{"access_token":"control"}'))
    original = config.read_bytes()
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'controlled')
    monkeypatch.setattr(public_oauth, 'select_client', lambda *args: ('', ''))
    monkeypatch.setattr(public_oauth, 'select_native', lambda *args: None)
    monkeypatch.setattr(online_ui, 'remote_location', lambda path: False)
    opened = []
    monkeypatch.setattr(online_ui, 'mount_profile',
                        lambda main, profile, cancel: opened.append(profile['id']) or main.active.directory)
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData(kind))
    browser = []
    monkeypatch.setattr(dialog, 'open_browser_url', lambda url: browser.append(url) or True)
    signins = []
    probes = []

    def authenticate(staging, args, cancel, **kwargs):
        identifier = args[2]
        assert config.read_bytes() == original
        if '--continue' not in args:
            signins.append((identifier, staging))
            return {'State': 'controlled', 'Option': {'Name': 'fixture_manual_question'}}
        if kind != 'iclouddrive':
            kwargs['browser_callback']('http://127.0.0.1:53682/auth')
        server_connections.write_config(staging, identifier, dict(type=kind, token='{"access_token":"draft"}'))
        return {}

    def list_draft(command, cancel, deadline, *, provider_kind):
        draft = Path(command[command.index('--config') + 1])
        identifier = command[-1].removesuffix(':')
        assert provider_kind == kind and draft != config
        assert config.read_bytes() == original and window.online_profiles == [saved, control]
        assert_private_file(draft)
        probes.append((identifier, draft))
        if len(probes) == 1:
            raise cloud_listing.provider_error(diagnostic, provider_kind=kind)
        return []

    monkeypatch.setattr(online_ui, 'command_json', authenticate)
    monkeypatch.setattr(cloud_listing, 'query', list_draft)
    if reconnect:
        dialog.saved.setCurrentIndex(dialog.saved.findData(saved))
        dialog.reconnect_saved()
    else:
        dialog.next_button.click()
    wait(app, lambda: dialog.state == 'controlled' and not dialog.pending)
    dialog.continue_auth('ready')
    wait(app, lambda: len(probes) == 1 and not dialog.pending)
    assert config.read_bytes() == original and not opened
    assert 'Verbindungsprüfung' in dialog.status.text()
    assert len(browser) == (0 if kind == 'iclouddrive' else 1)
    if diagnostic == 'invalid_grant':
        assert dialog.next_button.text() == 'Neue Anmeldung beginnen'
        assert dialog.restart_button.isHidden() and not signins[0][1].exists()
        dialog.next_button.click()
        wait(app, lambda: dialog.state == 'controlled' and not dialog.pending)
        assert not dialog.restart_button.isHidden()
        assert len(signins) == 2 and signins[0] != signins[1]
        dialog.continue_auth('ready')
    else:
        assert dialog.next_button.text() == 'Testen und speichern'
        assert probes[0][1].exists()
        assert not dialog.saved_controls.isEnabled() and not dialog.import_button.isEnabled()
        dialog.next_button.click()
    wait(app, lambda: bool(opened) and not dialog.pending)
    assert len(probes) == 2
    assert (probes[0] != probes[1]) == (diagnostic == 'invalid_grant')
    final = server_connections.read_config(config)
    assert final[control['id']]['token'] == '{"access_token":"control"}'
    assert (opened[0] == saved['id']) == reconnect
    if not reconnect:
        assert final[saved['id']]['token'] == '{"access_token":"existing"}'
    assert final[opened[0]]['token'] == '{"access_token":"draft"}'
    assert not any(staging.exists() for _, staging in signins)

@pytest.mark.parametrize('action', ['retry', 'cancel'])
@pytest.mark.parametrize('language', ['de', 'en'])
def test_verified_icloud_sign_in_survives_a_locked_profile(window, app, monkeypatch, action, language):
    import win32con
    import win32file

    config = online_ui.private_config(window.state_dir)
    profile = dict(id='oc_icloud', name='iCloud fixture', kind='iclouddrive')
    control = dict(id='oc_control', kind='dropbox', name='Independent fixture')
    window.online_profiles = [control]
    window.save_online_profiles()
    save = server_connections.write_config
    separate = dict(type='dropbox', token='{"access_token":"independent"}')
    save(config, control['id'], separate)
    initial = config.read_bytes()

    window.language = language
    window.online_locations(icloud_setup=True)
    dialog = window.online_dialog
    dialog.profile = profile
    dialog.cloud_auth = True
    assert dialog.begin_login()
    draft = dialog.login_config
    section = dict(type='iclouddrive', trust_token='synthetic-trust')
    save(draft, profile['id'], section)
    dialog.login_ready = True
    probes, attempts, opened, lock_errors = [], [], [], []

    def write(path, identifier, value):
        assert path == config and identifier == profile['id'] and value == section
        attempts.append(identifier)
        try:
            save(path, identifier, value)
        except OSError as error:
            lock_errors.append(error.winerror)
            raise

    monkeypatch.setattr(server_connections, 'write_config', write)
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    monkeypatch.setattr(online_ui, 'probe_cloud_profile', lambda *_: probes.append(True))
    monkeypatch.setattr(online_ui, 'mount_profile',
                        lambda main, item, cancel: opened.append(item['id']) or main.active.directory)
    handle = win32file.CreateFile(str(config), win32con.GENERIC_READ, win32con.FILE_SHARE_READ,
                                  None, win32con.OPEN_EXISTING, 0, None)
    try:
        dialog.verify_login()
        wait(app, lambda: not dialog.pending)
    finally:
        handle.Close()
    assert len(lock_errors) == 1 and lock_errors[0] in (5, 32, 33)
    assert attempts == [profile['id']] and probes == [True]
    assert draft.is_file() and config.read_bytes() == initial
    assert not opened and window.online_profiles == [control]
    assert not dialog.import_button.isEnabled()
    assert str(config) not in dialog.status.text()
    assert dialog.next_button.text() == ('Erneut speichern' if language == 'de' else 'Retry saving')

    if action == 'cancel':
        dialog.cancel_button.click()
        assert not draft.exists()
        assert config.read_bytes() == initial and not opened
    else:
        dialog.next_button.click()
        wait(app, lambda: not dialog.pending and bool(opened))
        assert probes == [True] and attempts == [profile['id']] * 2
        assert opened == [profile['id']]
        saved = server_connections.read_config(config)
        assert dict(saved[profile['id']]) == section
        assert dict(saved[control['id']]) == separate
        assert not draft.exists()
        assert not dialog.isVisible()


@pytest.mark.parametrize('kind', ['drive', 'dropbox', 'onedrive'])
@pytest.mark.parametrize('accepted_after_renewal', [False, True])
def test_connection_check_renews_once_after_unauthorized(window, app, monkeypatch, kind, accepted_after_renewal):
    config = online_ui.private_config(window.state_dir)
    saved = dict(id='oc_saved', name='Existing test connection', kind=kind)
    control = dict(id='oc_control', name='Independent test connection', kind='dropbox')
    original_token = '{"access_token":"saved"}'
    control_token = '{"access_token":"other-account"}'
    server_connections.write_config(config, saved['id'], dict(type=kind, token=original_token))
    server_connections.write_config(config, control['id'], dict(type=control['kind'], token=control_token))
    window.online_profiles = [saved, control]
    window.save_online_profiles()
    before = config.read_bytes()
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData(kind))
    dialog.profile = saved
    dialog.cloud_auth = True
    assert dialog.begin_login(reconnecting=True)
    dialog.login_ready = True
    first_config = dialog.login_config
    draft = {'access_token': 'rejected', 'refresh_token': 'qa-refresh', 'expiry': '2099-01-01T00:00:00Z'}
    server_connections.write_config(first_config, saved['id'], dict(type=kind, token=json.dumps(draft)))
    paths, renewed, opened = [], [], []
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'controlled')
    monkeypatch.setattr(online_ui, 'mount_profile',
                        lambda main, profile, cancel: opened.append(profile['id']) or main.active.directory)

    def response(command, cancel, deadline, *, provider_kind):
        path = Path(command[command.index('--config') + 1])
        assert provider_kind == kind and command[-1] == saved['id'] + ':'
        assert config.read_bytes() == before and window.online_profiles == [saved, control]
        assert not cancel.is_set()
        assert_private_file(path)
        paths.append(path)
        data = server_connections.read_config(path)
        token = json.loads(data[saved['id']]['token'])
        if len(paths) == 1:
            assert path != first_config and token == draft
        else:
            assert len(paths) == 2 and path != first_config
            assert token['refresh_token'] == draft['refresh_token']
            assert token['expiry'] != draft['expiry'] and token['expiry'] < '2000'
            renewed.append(path)
            token = dict(token, access_token='refreshed', expiry=draft['expiry'])
            server_connections.write_config(path, saved['id'], dict(data[saved['id']], token=json.dumps(token)))
            if accepted_after_renewal:
                return []
        raise cloud_listing.provider_error('HTTP 401 Unauthorized: PRIVATE_PROVIDER_DIAGNOSTIC',
                                           provider_kind=provider_kind)

    monkeypatch.setattr(cloud_listing, 'query', response)
    dialog.verify_login()
    wait(app, lambda: not dialog.pending)
    assert len(paths) == 2 and len(renewed) == 1
    assert not any(path.exists() for path in paths)
    assert server_connections.read_config(config)[control['id']]['token'] == control_token
    if accepted_after_renewal:
        assert opened == [saved['id']]
        assert json.loads(server_connections.read_config(config)[saved['id']]['token'])['access_token'] == 'refreshed'
    else:
        assert not opened and config.read_bytes() == before
        assert 'PRIVATE_PROVIDER_DIAGNOSTIC' not in dialog.status.text()
        assert dialog.next_button.text() == 'Neue Anmeldung beginnen'
        if kind == 'drive':
            assert 'Google-Anmeldung' in dialog.status.text()
        assert dialog.saved_controls.isEnabled() and dialog.saved.findData(control) >= 0
    dialog.close()


@pytest.mark.parametrize('kind', ['onedrive', 'drive', 'dropbox'])
@pytest.mark.parametrize('force_retry', [False, True])
def test_cloud_probe_cannot_replace_a_renewable_draft_with_an_incomplete_token(tmp_path, monkeypatch, kind, force_retry):
    from threading import Event

    config = tmp_path / 'draft.conf'
    remote = 'oc_selected'
    profile = dict(id=remote, kind=kind)
    token = dict(access_token='existing access', refresh_token='existing renewal', expiry='2030-01-01T00:00:00Z')
    control = dict(type='dropbox', token='separate test authorization')
    server_connections.write_config(config, remote, dict(type=kind, token=json.dumps(token)))
    server_connections.write_config(config, 'oc_other', control)
    original = config.read_bytes()
    attempts = []

    def query(command, cancel, deadline, *, provider_kind):
        draft = Path(command[command.index('--config') + 1])
        assert provider_kind == kind
        attempts.append(draft)
        if force_retry and len(attempts) == 1:
            raise cloud_listing.provider_error('HTTP 401 Unauthorized', provider_kind=kind)
        section = dict(server_connections.read_config(draft)[remote])
        section['token'] = json.dumps(dict(access_token='new access', expiry=token['expiry']))
        server_connections.write_config(draft, remote, section)
        return []

    monkeypatch.setattr(cloud_listing, 'query', query)
    with pytest.raises(cloud_listing.CloudError) as reported:
        online_ui.probe_cloud_profile('synthetic backend', config, profile, Event())
    assert reported.value.retryable
    assert len(attempts) == (2 if force_retry else 1)
    assert all(path != config and not path.exists() for path in attempts)
    assert config.read_bytes() == original


def test_cloud_probe_reuses_already_rotated_token_before_retry(tmp_path, monkeypatch):
    from threading import Event

    config = tmp_path / 'draft.conf'
    remote = 'oc_selected'
    profile = dict(id=remote, kind='onedrive')
    token = dict(access_token='previous access', refresh_token='previous renewal', expiry='2026-01-01T00:00:00Z')
    rotated = dict(access_token='renewed access', refresh_token='renewed grant', expiry='2030-01-01T00:00:00Z')
    section = dict(type='onedrive', token=json.dumps(token))
    control = dict(type='dropbox', token='independent credential')
    server_connections.write_config(config, remote, section)
    server_connections.write_config(config, 'oc_other', control)
    attempts = []

    def query(command, cancel, deadline, *, provider_kind):
        draft = Path(command[command.index('--config') + 1])
        assert provider_kind == 'onedrive' and draft != config
        assert dict(server_connections.read_config(config)[remote]) == section
        current = json.loads(server_connections.read_config(draft)[remote]['token'])
        attempts.append(current)
        if current == token:
            server_connections.write_config(draft, remote, dict(section, token=json.dumps(rotated)))
            raise cloud_listing.provider_error('HTTP 401 Unauthorized', provider_kind=provider_kind)
        return []

    monkeypatch.setattr(cloud_listing, 'query', query)
    online_ui.probe_cloud_profile('synthetic backend', config, profile, Event())
    assert attempts == [token, rotated]
    updated = server_connections.read_config(config)
    assert json.loads(updated[remote]['token']) == rotated
    assert dict(updated['oc_other']) == control


def test_cloud_probe_does_not_publish_its_synthetic_expiry(tmp_path, monkeypatch):
    from threading import Event

    config = tmp_path / 'draft.conf'
    remote = 'oc_selected'
    token = dict(access_token='existing access', refresh_token='existing renewal', expiry='2030-01-01T00:00:00Z')
    server_connections.write_config(config, remote, dict(type='onedrive', token=json.dumps(token)))
    original = config.read_bytes()
    attempts = []

    def query(command, cancel, deadline, *, provider_kind):
        snapshot = Path(command[command.index('--config') + 1])
        attempts.append(json.loads(server_connections.read_config(snapshot)[remote]['token']))
        if len(attempts) == 1:
            raise cloud_listing.provider_error('HTTP 401 Unauthorized', provider_kind=provider_kind)
        return []

    monkeypatch.setattr(cloud_listing, 'query', query)
    online_ui.probe_cloud_profile('synthetic backend', config, dict(id=remote, kind='onedrive'), Event())
    assert attempts == [token, dict(token, expiry='1970-01-01T00:00:00Z')]
    assert config.read_bytes() == original


def test_incomplete_onedrive_draft_can_be_checked_again_without_new_consent(window, app, monkeypatch):
    config = online_ui.private_config(window.state_dir)
    profile = dict(id='oc_owned', name='OneDrive QA', kind='onedrive')
    control = dict(id='oc_other', name='Independent QA', kind='dropbox')
    old = dict(type='onedrive', token='previous signed-in session')
    other = dict(type='dropbox', token='independent signed-in session')
    server_connections.write_config(config, profile['id'], old)
    server_connections.write_config(config, control['id'], other)
    window.online_profiles = [profile, control]
    window.save_online_profiles()
    window.language = 'en'
    original = config.read_bytes()
    window.online_locations()
    dialog = window.online_dialog
    dialog.profile = profile
    dialog.cloud_auth = True
    assert dialog.begin_login(reconnecting=True)
    dialog.login_ready = True
    draft = dict(access_token='authorized', refresh_token='renewable grant', expiry='2030-01-01T00:00:00Z')
    renewed = dict(draft, access_token='verified access', refresh_token='verified grant')
    server_connections.write_config(dialog.login_config, profile['id'], dict(type='onedrive', token=json.dumps(draft)))
    draft_bytes = dialog.login_config.read_bytes()
    attempts, opened = [], []

    def response(command, cancel, deadline, *, provider_kind):
        private = Path(command[command.index('--config') + 1])
        assert provider_kind == 'onedrive' and private != dialog.login_config
        assert config.read_bytes() == original
        section = dict(server_connections.read_config(private)[profile['id']])
        attempts.append(json.loads(section['token']))
        changed = dict(access_token='incomplete') if len(attempts) == 1 else renewed
        server_connections.write_config(private, profile['id'], dict(section, token=json.dumps(changed)))
        return []

    monkeypatch.setattr(cloud_listing, 'query', response)
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'controlled')
    monkeypatch.setattr(online_ui, 'mount_profile',
                        lambda main, saved, cancel: opened.append(saved['id']) or main.active.directory)
    dialog.verify_login()
    wait(app, lambda: not dialog.pending)
    assert 'refresh' in dialog.status.text() and 'incomplete' in dialog.status.text()
    assert dialog.next_button.text() == 'Test and save'
    assert dialog.login_config.read_bytes() == draft_bytes and config.read_bytes() == original
    assert not opened
    dialog.next_button.click()
    wait(app, lambda: not dialog.pending and bool(opened))
    assert attempts == [draft, draft]
    assert opened == [profile['id']]
    saved = server_connections.read_config(config)
    assert json.loads(saved[profile['id']]['token']) == renewed
    assert dict(saved[control['id']]) == other
    dialog.close()


def test_saved_connections_preserve_unreadable_scope_while_adding_an_account(window, app, monkeypatch):
    from opencommander import external_cloud, integrations
    from opencommander.external_cloud import profile_at_path
    from opencommander.ui import MainWindow

    profile_root = window.state_dir.parent / 'connections-profile'
    profile_root.mkdir()
    intact = dict(id='oc_intact', name='Intact', kind='drive', remote_directory='Private/Ordner')
    damaged = dict(id='oc_damaged', name='Damaged', kind='drive', unknown_field={'keep': 7})
    settings = QSettings(str(profile_root / 'settings.ini'), QSettings.IniFormat)
    settings.setValue('online_profile_scope_version', 1)
    settings.setValue('online_profiles', json.dumps([damaged, intact]))
    settings.sync()

    damaged_mount = online_ui.mount_path(profile_root, damaged['id'])
    unrelated_mount = profile_root.parent / 'External cloud'
    stale = dict(id='external_stale', name='Stale', kind='drive', external=True,
                 mount_root=str(damaged_mount), config_path='unused', remote_base='oc_damaged:')
    external = dict(stale, id='external_unrelated', name='External', mount_root=str(unrelated_mount))
    monkeypatch.setattr(external_cloud, 'discover', lambda: [stale, external])
    monkeypatch.setattr(integrations, 'invoke', lambda **kwargs: [])
    ui = MainWindow(profile_root, window.active.directory, window.active.directory)
    ui.show()
    wait(app, lambda: ui.external_cloud_profiles == [external])
    ui.online_locations()
    dialog = ui.online_dialog
    assert ui.online_profiles == [intact]
    assert dialog.saved.count() == 1 and dialog.saved.currentData() == intact
    assert profile_at_path(ui, online_ui.mount_path(profile_root, damaged['id'])) is None
    assert profile_at_path(ui, online_ui.mount_path(profile_root, intact['id'])) == (intact, '')
    issued = []
    probes = []
    mounted = []

    def authenticate(staging, args, cancel, **kwargs):
        issued.append(args[2])
        server_connections.write_config(staging, args[2], dict(type='drive', token='{"access_token":"draft"}'))
        return {}

    def query(command, cancel, deadline, **kwargs):
        probes.append(command[-1])
        return []

    monkeypatch.setattr(online_ui, 'command_json', authenticate)
    monkeypatch.setattr(cloud_listing, 'query', query)
    monkeypatch.setattr(public_oauth, 'select_native', lambda *args: None)
    monkeypatch.setattr(public_oauth, 'select_client', lambda *args: ('', ''))
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda cancel: 'controlled')
    monkeypatch.setattr(online_ui, 'mount_profile',
                        lambda main, profile, cancel: mounted.append(profile['id']) or main.active.directory)

    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    dialog.name.setText('New account')
    QTest.mouseClick(dialog.next_button, Qt.LeftButton)
    wait(app, lambda: bool(mounted) and not dialog.pending)
    assert len(issued) == 1 and issued == mounted and probes == [issued[0]+':']
    saved = json.loads(ui.settings.value('online_profiles'))
    assert damaged in saved and intact in saved and len(saved) == 3
    added = next(row for row in saved if row['id'] == issued[0])
    assert added['remote_directory'] == ''
    ui.close()
    reopened = MainWindow(profile_root, window.active.directory, window.active.directory)
    assert reopened.online_profiles == [intact, added]
    assert profile_at_path(reopened, online_ui.mount_path(profile_root, damaged['id'])) is None
    reopened.close()


def test_windows_connection_registry_collision_and_invalid_json_preserve_original_data(window, app, monkeypatch):
    from opencommander.external_cloud import encode_windows_profiles, read_windows_profiles

    good = dict(id='oc_valid', name='Good', kind='drive', remote_directory='')
    malformed = dict(id='oc_aBcd', name='Bad', kind='drive')
    colliding = dict(id='oc_abCD', name='Collision', kind='drive', remote_directory='')
    stored = json.dumps([malformed, colliding, good, None])
    assert read_windows_profiles(stored, 1) == ([good], [malformed, colliding, None])
    with pytest.raises(ValueError, match='ambiguous'):
        encode_windows_profiles([good, colliding], stored, 1)
    legacy_root = dict(id='oc_oldroot', name='Legacy account root', kind='drive')
    assert read_windows_profiles(json.dumps([legacy_root]), 0) == ([legacy_root], [])
    upgraded = json.loads(encode_windows_profiles([legacy_root], json.dumps([legacy_root]), 0))
    assert upgraded == [dict(legacy_root, remote_directory='')]

    window.settings.setValue('online_profiles', '[{')
    config = online_ui.private_config(window.state_dir)
    before = config.read_bytes()
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    monkeypatch.setattr(online_ui, 'command_json', lambda *args: pytest.fail('Damaged storage started a new sign-in'))
    QTest.mouseClick(dialog.next_button, Qt.LeftButton)
    assert not dialog.pending and not dialog.login_directory
    assert 'beschädigt' in dialog.status.text()
    assert window.settings.value('online_profiles') == '[{' and config.read_bytes() == before
