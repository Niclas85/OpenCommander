"""Isolated Windows checks for private Cloud OAuth transactions."""
import hashlib
from pathlib import Path
import threading

from PySide6.QtCore import Qt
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
