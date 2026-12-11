"""Windows acceptance of existing private cloud configurations."""
import json
import locale
from pathlib import Path
import threading

import pytest
from PySide6.QtCore import QTimer
from PySide6.QtWidgets import QApplication, QDialog, QLineEdit, QPushButton

from desktop_test_support import assert_private_file
from opencommander import cloud_listing, online_ui, server_connections
from test_ui import app, wait, window


def make_config(path):
    token = json.dumps({'access_token': 'fixture-token'})
    contents = (f'[selected]\ntype = dropbox\ntoken = {token}\nencoding = 東京\n'
                '[other]\ntype = drive\ntoken = never-import-this\n')
    path.write_text(contents, encoding='utf-8-sig')
    return path.read_bytes()


@pytest.mark.parametrize('outcome', ['success', 'denied', 'cancelled', 'wrong-provider', 'invalid'])
def test_verify_cloud_config_copies_one_remote_and_never_changes_source(tmp_path, monkeypatch, outcome):
    destination = online_ui.private_config(tmp_path / 'state')
    existing = b'[oc_existing]\ntype = webdav\n'
    destination.write_bytes(existing)
    source = tmp_path / 'private.conf'
    original = make_config(source)
    profile = dict(id='oc_selected', kind='dropbox', remote_directory='Ordner/Dateien')
    started = []
    cancel = threading.Event()
    if outcome == 'wrong-provider':
        profile['kind'] = 'onedrive'
    elif outcome == 'invalid':
        source.write_bytes(b'fixture config is not valid INI')
        original = source.read_bytes()
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'bundle-rclone.exe')
    def query(command, event, deadline, *, provider_kind):
        assert provider_kind == profile['kind']
        started.append(True)
        index = command.index('--config') + 1
        staging = Path(command[index])
        assert staging.parent.parent == destination.parent
        assert staging != destination and staging != source
        assert_private_file(staging)
        stored = server_connections.read_config(staging)
        assert stored.sections() == ['oc_selected']
        assert stored['oc_selected']['encoding'] == '東京'
        assert command[-1] == 'oc_selected:Ordner/Dateien'
        assert not any('fixture-token' in argument for argument in command)
        if outcome == 'denied':
            raise cloud_listing.CloudError('Cloud access denied')
        if outcome == 'cancelled':
            event.set()
            raise RuntimeError('Cancelled')
        stored['oc_selected']['token'] = '{"access_token":"rotated-fixture-token"}'
        server_connections.write_config(staging, 'oc_selected', dict(stored['oc_selected']))
        return []
    monkeypatch.setattr(cloud_listing, 'query', query)
    if outcome == 'success':
        section = online_ui.verify_imported_cloud_profile(destination, profile, source, 'selected', cancel)
        assert json.loads(section['token']) == {'access_token': 'rotated-fixture-token'}
    else:
        expected = {'denied': 'Cloud access denied', 'cancelled': 'Cancelled',
                    'wrong-provider': 'match the selected cloud provider', 'invalid': 'Cannot read configuration'}
        with pytest.raises((ValueError, RuntimeError), match=expected[outcome]):
            online_ui.verify_imported_cloud_profile(destination, profile, source, 'selected', cancel)
    assert len(started) == (outcome in ('success', 'denied', 'cancelled'))
    assert destination.read_bytes() == existing
    assert source.read_bytes() == original
    assert not list(destination.parent.glob('cloud-import-*'))


def test_windows_cloud_config_dialog_checks_then_saves_and_opens(window, app, tmp_path, monkeypatch):
    source = tmp_path / 'existing.conf'
    original = make_config(source)
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('dropbox'))
    assert dialog.import_button.isVisible()
    destination = dialog.config
    opened = []
    verified = []
    def verify(config, profile, path, remote, cancel):
        assert config == destination and path == source and remote == 'selected'
        assert not server_connections.read_config(destination).sections()
        verified.append(dict(profile))
        return dict(type='dropbox', token='{"access_token":"fixture-token"}')
    def mount(main, profile, cancel):
        assert profile in main.online_profiles
        assert server_connections.read_config(destination).sections() == [profile['id']]
        return tmp_path
    monkeypatch.setattr(online_ui, 'verify_imported_cloud_profile', verify)
    monkeypatch.setattr(online_ui, 'mount_profile', mount)
    original_open = window.connection_opened
    def open_location(path, pane):
        opened.append(path)
        original_open(path, pane)
    monkeypatch.setattr(window, 'connection_opened', open_location)

    def fill():
        form = QApplication.activeModalWidget()
        assert isinstance(form, QDialog)
        for field, value in dict(Name='Privater Prüfzugang', Remote='selected',
                                 Path=str(source), Folder='Ein Ordner/Unterordner').items():
            form.findChild(QLineEdit, 'cloudImport' + field).setText(value)
        next(button for button in form.findChildren(QPushButton) if button.text() == 'Prüfen und speichern').click()
    QTimer.singleShot(0, fill)
    dialog.import_button.click()
    wait(app, lambda: opened and not dialog.pending)
    assert verified[0]['remote_directory'] == 'Ein Ordner/Unterordner'
    assert opened == [tmp_path]
    assert not dialog.isVisible()
    assert json.loads(window.settings.value('online_profiles')) == verified
    assert source.read_bytes() == original


def test_legacy_windows_config_is_preserved_by_utf8_update(tmp_path):
    path = tmp_path / 'rclone.conf'
    path.write_bytes('[oc_existing]\nuser = Jörg\n'.encode(locale.getencoding()))
    server_connections.write_config(path, 'oc_selected', dict(type='dropbox', encoding='東京'))
    assert path.read_text(encoding='utf-8').find('東京') >= 0
    assert server_connections.read_config(path)['oc_existing']['user'] == 'Jörg'
