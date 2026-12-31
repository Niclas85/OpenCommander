import errno
import time
import os
import sys
from pathlib import Path

import pytest
from PySide6.QtCore import Qt, QUrl, QMimeData, QPointF, QEvent, QItemSelectionModel
from PySide6.QtGui import QDropEvent
from PySide6.QtTest import QTest, QSignalSpy
from PySide6.QtWidgets import QApplication

from opencommander.ui import MainWindow


@pytest.fixture(scope='session')
def app():
    return QApplication.instance() or QApplication([])


def wait(app, predicate, timeout=None):
    # Cold helper startup and filesystem scans on hosted Windows runners can
    # exceed five seconds. Explicit interaction deadlines keep their own limits.
    if timeout is None:
        timeout = 20 if os.name == 'nt' else 5
    until = time.monotonic() + timeout
    while time.monotonic() < until:
        app.processEvents()
        if predicate():
            return
        QTest.qWait(10)
    raise AssertionError('Timed out waiting for desktop event')


@pytest.mark.parametrize('kind', ['drive', 'onedrive', 'dropbox', 'pcloud', 'iclouddrive'])
def test_cloud_place_properties(window, app, monkeypatch, kind):
    import threading
    from PySide6.QtCore import QTimer
    from opencommander import cloud_listing, rclone_runtime
    from opencommander.online_ui import private_config
    from opencommander.properties_ui import CloudPlaceDialog

    profile = dict(id='oc_demo', kind=kind, name='Demo', remote_directory='folder')
    window.online_profiles = [profile]
    private_config(window.state_dir).write_text(f'[oc_demo]\ntype = {kind}\n')
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'rclone')
    commands = []

    def request(command, cancel, deadline, **kwargs):
        assert threading.current_thread() is not threading.main_thread()
        assert command[-1] == 'oc_demo:'
        commands.append(command)
        if 'about' in command:
            return dict(total=2048, used=0, free=-1)
        assert 'userinfo' in command
        return {'Name': 'QA account'}

    monkeypatch.setattr(cloud_listing, 'query', request)
    window.update_places(mounts=[])
    button = next(b for b in window.place_buttons if hasattr(b, 'cloud_profile'))

    def trigger():
        menu = app.activePopupWidget()
        menu.close()
        next(a for a in menu.actions() if a.text() == window.tr_key('info')).trigger()

    QTimer.singleShot(0, trigger)
    window.place_menu(button, button.rect().center())
    dialog = window.findChild(CloudPlaceDialog)
    wait(app, lambda: 'QA account' in dialog.details.toPlainText())
    result = dialog.details.toPlainText()
    assert '2.0 KiB' in result and '0 B' in result
    assert window.tr_key('properties_provider_unknown') in result
    assert window.tr_key('connection_active') in result
    assert len(commands) == 2
    dialog.close()


def test_cloud_place_discards_removed_profile(window, app, monkeypatch):
    from opencommander import properties_ui

    profile = dict(id='oc_saved', kind='drive', name='Demo')
    window.online_profiles = [profile]
    monkeypatch.setattr(properties_ui, 'cloud_place_properties', lambda *_: ('Old account', {'free': 42}))
    dialog = properties_ui.CloudPlaceDialog(window, profile)
    window.online_profiles.clear()
    dialog.show()
    wait(app, lambda: dialog.details.toPlainText() == window.tr_key('cloud_properties_location_changed'))
    dialog.close()


def connection_rows(dialog, *, include_setup=False):
    return {item.data(Qt.UserRole)['id']: item for index in range(dialog.items.count())
            if (item := dialog.items.item(index)).data(Qt.UserRole) is not None and
            (include_setup or not item.data(Qt.UserRole).get('setup_kind'))}


def published_provider_rows(directory, recursive=False):
    from hashlib import sha256

    paths = directory.rglob('*') if recursive else directory.iterdir()
    rows = []
    for path in paths:
        relative = path.relative_to(directory)
        if any(part.startswith('.OpenCommanderTransfer-') for part in relative.parts):
            continue
        folder = path.is_dir()
        rows.append(dict(Name=path.name, Path=relative.as_posix(), ID='published:' + str(path),
                         IsDir=folder, Size=-1 if folder else path.stat().st_size,
                         Hashes={} if folder else {'SHA-256': sha256(path.read_bytes()).hexdigest()}))
    return rows


@pytest.fixture
def window(tmp_path, app):
    left, right = tmp_path / 'left', tmp_path / 'right'
    left.mkdir()
    right.mkdir()
    (left / 'Grüße.txt').write_text('Hello from OpenCommander')
    main = MainWindow(tmp_path / 'state', left, right)
    main.transfers.parallel.setValue(1)  # Existing cases explicitly exercise serial queue behavior.
    main.show()
    wait(app, lambda: main.panes[0].proxy.rowCount() == 1)
    yield main
    wait(app, lambda: not main.busy)
    QApplication.clipboard().clear()
    main.close()
    wait(app, lambda: not main.isVisible(), timeout=20)
    main.deleteLater()
    app.sendPostedEvents(None, QEvent.DeferredDelete)
    app.processEvents()


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux Secret Service')
@pytest.mark.parametrize('retry', [True, False])
def test_close_handles_unstored_cloud_renewal(window, app, monkeypatch, retry):
    from PySide6.QtWidgets import QMessageBox
    from opencommander import cloud_vault
    profile = dict(id='oc_qa', kind='drive', name='QA', cloud_keyring=True)
    window.online_profiles = [profile]
    window.use_cloud_keyring = True
    calls = []
    def flush(state, profiles):
        calls.append(list(profiles))
        if len(calls) == 1:
            raise OSError('PRIVATE_FIXTURE')
    monkeypatch.setattr(cloud_vault, 'flush', flush)
    try:
        window.close()
        wait(app, lambda: window.findChild(QMessageBox, 'cloudSaveOnExit') or not window.isVisible())
        box = window.findChild(QMessageBox, 'cloudSaveOnExit')
        assert box is not None and window.isVisible() and box.isVisible()
        assert 'PRIVATE_FIXTURE' not in box.text()
        assert box.defaultButton().text() == window.tr_key('retry_transfer_storage')
        assert calls == [[profile]]
        window.close()
        assert window.isVisible()
        choice = 'retry_transfer_storage' if retry else 'quit_without_cloud_save'
        next(button for button in box.buttons() if button.text() == window.tr_key(choice)).click()
        wait(app, lambda: not window.isVisible())
        assert calls == [[profile]] * (2 if retry else 1)
        assert window.online_profiles == [profile]
    finally:
        window.use_cloud_keyring = False


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux Secret Service')
def test_removed_cloud_shortcut_keeps_last_renewal_on_exit(window, app, tmp_path, monkeypatch):
    from PySide6.QtWidgets import QMessageBox
    from opencommander import cloud_vault, server_connections

    runtime = tmp_path / 'runtime'
    runtime.mkdir(mode=0o700)
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(runtime))
    monkeypatch.setattr(cloud_vault, 'runtime_is_tmpfs', lambda _: True)
    saved = {}
    def keyring(state, identifier, action, value=None):
        if action == 'store':
            saved[identifier] = value
            return True
        return saved[identifier]
    monkeypatch.setattr(server_connections, 'keyring', keyring)
    profile = dict(id='oc_removed', kind='drive', name='QA')
    path = cloud_vault.begin(window.state_dir, profile)
    def renew(version):
        server_connections.write_config(path, profile['id'], dict(
            type='drive', token='{"access_token":"synthetic-' + version + '"}'))
    renew('initial')
    cloud_vault.save(window.state_dir, profile)
    window.online_profiles = [profile]
    window.use_cloud_keyring = True
    window.online_locations()
    dialog = window.online_dialog
    dialog.profile = profile
    monkeypatch.setattr(QMessageBox, 'exec', lambda box: QMessageBox.Yes)
    dialog.hide_button.click()
    dialog.close()
    assert window.online_profiles == [] and path.is_file()
    # A metadata request started before removal finishes after the dialog closes.
    renew('last')
    window.close()
    wait(app, lambda: not window.isVisible())
    assert window.settings.value('online_profiles') == '[]'
    path.unlink()
    assert 'synthetic-last' in cloud_vault.restore(window.state_dir, profile).read_text()


def test_automatic_restore_pauses_cloud_copy_waiting_for_its_completion_card(window, monkeypatch):
    manager = window.transfers
    store = window.engine.transfers
    left, right = (pane.directory for pane in window.panes)
    source = left / 'published-cloud.txt'
    source.write_bytes(b'synthetic published cloud file')

    def saved_cloud_job(root_status):
        job = store.create([source], right, 'keep', cloud_sources={str(source): {'fixture': True}})
        job.update(status='running', roots=[{'status': root_status}])
        store.save(job)
        return job['id']

    published = saved_cloud_job('done')
    unfinished = saved_cloud_job('copying')
    submitted = []
    monkeypatch.setattr(manager, 'submit', submitted.append)
    manager.restore(automatic=True)
    assert submitted == [unfinished]
    assert store.get(published)['status'] == 'paused'
    assert manager.cards[published].state == 'paused'
    submitted.clear()
    manager.restore(automatic=True)
    assert submitted == [unfinished]
    submitted.clear()
    manager.restore()
    assert set(submitted) == {published, unfinished}


@pytest.mark.parametrize('single', [False, True], ids=['folder', 'single-file'])
def test_interrupted_cloud_download_restores_durable_progress_without_starting(window, monkeypatch, single):
    manager = window.transfers
    store = window.engine.transfers
    left, right = (pane.directory for pane in window.panes)
    source = left / ('second.bin' if single else 'Online folder')
    job = store.create([source], right, 'keep', cloud_sources={str(source): {'fixture': True}})
    total, files = (4096, 1) if single else (5120, 2)
    job.update(status='running', recover_cloud_download=True,
               roots=[{'status': 'copying', 'size': total, 'files': files}],
               progress=dict(bytes_done=3072, files_done=0 if single else 1))
    store.save(job)
    if single:
        store.checkpoint(job['id'], 0, '.', dict(source=[0o100600, 4096, 1], complete=False,
                                                  download_sha256='synthetic'))
    else:
        store.checkpoint(job['id'], 0, 'first.bin', dict(source=[0o100600, 1024, 1], complete=True))
        store.checkpoint(job['id'], 0, 'second.bin', dict(source=[0o100600, 4096, 1], complete=False))
    submitted = []
    monkeypatch.setattr(manager, 'submit', lambda identifier, *_: submitted.append(identifier))
    manager.restore(automatic=True)
    manager.restore(automatic=True)
    assert not submitted
    saved = store.get(job['id'])
    assert manager.cards[job['id']].state == saved['status'] == 'paused'
    assert manager.cards[job['id']].progress.value() < 100
    assert saved['progress']['bytes_done'] == (4096 if single else 1024)
    assert saved['progress']['files_done'] == (0 if single else 1)
    assert saved['progress']['bytes_total'] == total and saved['progress']['files_total'] == files
    manager.resume_one(job['id'])
    assert submitted == [job['id']]


@pytest.mark.parametrize('outcome', ['retry', 'cancel', 'unattended'])
def test_profile_creation_recovers_before_queue_start(tmp_path, app, monkeypatch, outcome):
    from PySide6.QtCore import QLockFile
    from PySide6.QtWidgets import QMessageBox
    from opencommander import main
    from opencommander.i18n import desktop_locales, text

    state = tmp_path / 'profile'
    lock = QLockFile(str(state / 'session.lock'))
    mkdir = Path.mkdir
    attempts, dialogs = [], []

    def create(path, *args, **kwargs):
        if path == state:
            attempts.append(path)
            if len(attempts) <= 2:
                raise OSError(errno.ENOSPC, 'private diagnostic')
        return mkdir(path, *args, **kwargs)

    def choose(box):
        dialogs.append(box.text())
        assert 'private diagnostic' not in box.text() and box.informativeText() == str(state)
        role = QMessageBox.AcceptRole if outcome == 'retry' else QMessageBox.RejectRole
        next(b for b in box.buttons() if box.buttonRole(b) == role).click()

    monkeypatch.setattr(Path, 'mkdir', create)
    monkeypatch.setattr(QMessageBox, 'exec', choose)
    monkeypatch.setenv('LC_ALL', 'fr_FR.UTF-8')
    result = main.claim_profile(state, lock, 'unused', None, interactive=outcome != 'unattended')
    assert dialogs == [text('fr', 'profile_write_failed')] * {'retry': 2, 'cancel': 1, 'unattended': 0}[outcome]
    if outcome == 'retry':
        assert result == 'primary' and lock.isLocked() and len(attempts) == 3
        lock.unlock()
    else:
        assert result == 'failed' and not lock.isLocked() and not state.exists()
    for language, catalog in desktop_locales().items():
        assert text(language, 'profile_write_failed') == catalog['messages']['profile_write_failed']


@pytest.mark.parametrize('accepted', [True, False])
def test_profile_storage_retry_never_repeats_forwarding(tmp_path, app, monkeypatch, accepted):
    from PySide6.QtCore import QLockFile
    from PySide6.QtWidgets import QMessageBox
    from opencommander import main, desktop

    path = str(tmp_path / 'session.lock')
    primary = QLockFile(path)
    assert primary.tryLock(0)
    requests = []
    monkeypatch.setattr(desktop, 'forward', lambda name, folder: requests.append(folder) or accepted)
    monkeypatch.setattr(QMessageBox, 'exec', lambda *_: pytest.fail('Second instance offered a storage retry'))
    try:
        result = main.claim_profile(tmp_path, QLockFile(path), 'private', tmp_path, interactive=True)
        assert result == ('forwarded' if accepted else 'failed')
        assert requests == [tmp_path] and primary.isLocked()
    finally:
        primary.unlock()


def test_retry_transfer_storage_restores_the_saved_manual_pause(tmp_path, app, monkeypatch):
    import sqlite3
    from PySide6.QtCore import QSettings
    from opencommander.transfer_store import TransferStore

    left, right = (tmp_path / name for name in ('left', 'right'))
    left.mkdir()
    right.mkdir()
    source = left / 'paused.txt'
    source.write_bytes(b'paused transfer')
    state = tmp_path / 'state'
    state.mkdir()
    store = TransferStore(state)
    job = store.create([source], right, 'keep')
    job['status'] = 'paused'
    store.save(job)
    settings = QSettings(str(state / 'settings.ini'), QSettings.IniFormat)
    settings.setValue('transfer_manual_pause/' + job['id'], True)
    settings.sync()

    connect = sqlite3.connect
    profile_full = True

    def connect_when_space_available(path, *args, **kwargs):
        if profile_full and path == store.path:
            raise sqlite3.OperationalError('database or disk is full')
        return connect(path, *args, **kwargs)

    monkeypatch.setattr(sqlite3, 'connect', connect_when_space_available)
    main = MainWindow(state, left, right)
    main.show()
    try:
        assert main.status.text() == 'database or disk is full'
        assert main.retry_transfer_storage_button.isVisible()
        main.retry_transfer_storage_button.click()
        assert main.retry_transfer_storage_button.isVisible()

        profile_full = False
        main.retry_transfer_storage_button.click()
        assert not main.retry_transfer_storage_button.isVisible()
        assert main.engine.transfers.jobs() == [job]
        assert main.transfers.cards[job['id']].state == 'paused'
        assert not (right / source.name).exists()
        main.resume_button.click()
        wait(app, lambda: not main.busy and (right / source.name).exists())
        assert (right / source.name).read_bytes() == source.read_bytes()
        assert len(main.engine.history) == 1
        assert main.engine.transfers.jobs() == []
    finally:
        main.close()
        wait(app, lambda: not main.isVisible(), timeout=20)
        main.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)
        app.processEvents()


def test_toolbar_copy_and_undo(window, app):
    left, right = window.panes
    window.activate(left)
    left.table.selectRow(0)
    result = QSignalSpy(window.operation_finished)
    window.actions['copy'].trigger()
    wait(app, lambda: result.count() == 1)
    assert result.at(0)[0] is None
    assert (right.directory / 'Grüße.txt').exists()
    window.actions['undo'].trigger()
    wait(app, lambda: result.count() == 2)
    assert result.at(1)[0] is None
    assert not (right.directory / 'Grüße.txt').exists()


def test_duplicate_shortcut_copies_into_same_pane_and_undo_preserves_previous_copy(window, app):
    left, right = window.panes
    original = left.directory / 'Grüße.txt'
    previous = left.directory / 'Grüße (2).txt'
    previous.write_bytes(b'previous copy')
    left.refresh()
    wait(app, lambda: left.proxy.rowCount() == 2)
    row = next(row for row in range(2) if left.entry_at(left.proxy.index(row, 0)).path == original)
    left.table.setFocus()
    left.table.selectRow(row)
    result = QSignalSpy(window.operation_finished)
    QTest.keyClick(left.table, Qt.Key_D, Qt.ControlModifier)
    wait(app, lambda: result.count() == 1)
    duplicate = left.directory / 'Grüße (3).txt'
    assert result.at(0)[0] is None and duplicate.read_bytes() == original.read_bytes()
    assert previous.read_bytes() == b'previous copy' and not list(right.directory.iterdir())

    QTest.keyClick(left.table, Qt.Key_Z, Qt.ControlModifier)
    wait(app, lambda: result.count() == 2)
    assert result.at(1)[0] is None and not duplicate.exists()
    assert original.exists() and previous.read_bytes() == b'previous copy'


@pytest.mark.parametrize('language,folder', [('de', False), ('en', True)], ids=['german-file', 'english-folder'])
def test_cloud_duplicate_shortcut_names_the_copy_and_undo_preserves_originals(window, app, monkeypatch, language, folder):
    from PySide6.QtWidgets import QLabel, QTextEdit
    from opencommander import cloud_trash, integrations, online_ui, ui
    from opencommander.filesystem import Entry
    from opencommander.transfer_store import probe_conflicts

    profile = dict(id='oc_duplicate', kind='onedrive', name='OneDrive fixture')
    window.online_profiles = [profile]
    config = online_ui.private_config(window.state_dir)
    config.write_text('[oc_duplicate]\ntype = onedrive\n')
    digest = cloud_trash.configuration_digest(config, 'oc_duplicate:', 'onedrive')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    root.mkdir(parents=True)
    source = root / 'Prüfung.txt'
    suffix = ' Kopie' if language == 'de' else ' copy'
    stem, extension = (source.name, '') if folder else (source.stem, source.suffix)
    existing = root / (stem + suffix + extension)
    duplicate = root / (stem + suffix + ' 3' + extension)
    if folder:
        source.mkdir()
        existing.mkdir()

    def data(path):
        return path / 'Inhalt.txt' if folder else path

    data(source).write_bytes(b'original copy contents')
    data(existing).write_bytes(b'existing different contents')
    provider_only = (stem + suffix + ' 2' + extension).upper()
    collision = dict(Name=provider_only, Path=provider_only, ID='provider-only', IsDir=folder,
                     Size=-1 if folder else 1)

    def rows(_scope, parent, _cancel, *, recursive=False, **_kwargs):
        result = published_provider_rows(root / parent, recursive=recursive)
        return result if parent else result + [collision]

    def list_cloud(*_):
        return [Entry(row['Name'], root / row['Name'], row['IsDir'],
                      size=max(0, row['Size']),
                      cloud_stamp=cloud_trash.selection_stamp(digest, row)) for row in published_provider_rows(root)]

    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    monkeypatch.setattr(online_ui, 'list_cloud', list_cloud)
    mount_check = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path).is_relative_to(root) or mount_check(path))
    invoke = integrations.invoke
    def use_test_mount(action='list', request='', **options):
        if action == 'transfer-conflicts':
            return probe_conflicts(request['directory'], request['names'])
        return invoke(action, request, **options)
    monkeypatch.setattr(integrations, 'invoke', use_test_mount)
    monkeypatch.setattr(window, 'transfer_mount_profiles', lambda _guards: [])
    monkeypatch.setattr(window, 'transfer_conflict_choice', lambda *_: pytest.fail('Duplicate should choose a free name'))
    window.change_language(language)
    left, right = window.panes
    left.navigate(root)
    wait(app, lambda: any(entry.path == source and entry.cloud_stamp for entry in left.model.entries))
    row = next(row for row in range(left.proxy.rowCount()) if left.entry_at(left.proxy.index(row, 0)).path == source)
    left.table.selectRow(row)
    left.table.setFocus()
    result = QSignalSpy(window.operation_finished)
    if folder:
        window.transfers_paused = True
    QTest.keyClick(left.table, Qt.Key_D, Qt.ControlModifier)
    if folder:
        wait(app, lambda: bool(window.engine.transfers.jobs()))
        [job] = window.engine.transfers.jobs()
        assert job['cloud_duplicate'] == 'en' and not duplicate.exists()
        assert window.engine.transfers.matching([source], root) is None
        window.change_language('de')
        QTest.keyClick(left.table, Qt.Key_D, Qt.ControlModifier)
        assert [row['id'] for row in window.engine.transfers.jobs()] == [job['id']]
    wait(app, lambda: result.count() == 1)
    assert result.at(0)[0] is None
    assert data(duplicate).read_bytes() == data(source).read_bytes() == b'original copy contents'
    assert data(existing).read_bytes() == b'existing different contents' and not list(right.directory.iterdir())
    [operation] = window.engine.history
    assert operation['label'] == 'duplicate' and operation['records'][0]['destination'] == str(duplicate)
    window.history_dock.show()
    wait(app, lambda: 0 in window.history_panel.cards)
    card = window.history_panel.cards[0]
    expected_path = f"{profile['name']}:/{duplicate.name}"
    assert card.findChild(QLabel, 'historyRoute').text().endswith('→ ' + expected_path)
    card.info_button.click()
    details = card.info_dialog.findChild(QTextEdit).toPlainText()
    assert expected_path in details and str(root) not in details
    card.info_dialog.close()
    card.undo_button.click()
    wait(app, lambda: result.count() == 2)
    assert result.at(1)[0] is None and not duplicate.exists()
    assert data(source).read_bytes() == b'original copy contents'
    assert data(existing).read_bytes() == b'existing different contents'


def test_google_native_entry_exports_in_copy_and_open_with(window, app, monkeypatch):
    from PySide6.QtWidgets import QFileDialog
    from opencommander import cloud_trash, google_documents, integrations, online_ui, ui
    from opencommander.filesystem import Entry

    left, right = window.panes
    profile = dict(id='oc_drive', name='Google Drive', kind='drive')
    window.online_profiles = [profile]
    mount = online_ui.mount_path(window.state_dir, profile['id'])
    config = online_ui.private_config(window.state_dir)
    config.write_text('[oc_drive]\ntype = drive\n')
    row = dict(Name='Plan.docx', Path='Plan.docx', IsDir=False, Size=-1, ID='native_object')
    stamp = cloud_trash.selection_stamp(cloud_trash.configuration_digest(config, 'oc_drive:', 'drive'), row)
    entry = Entry(row['Name'], mount / row['Name'], False, cloud_stamp=stamp, google_native=True)
    remote = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path) == mount or remote(path))
    monkeypatch.setattr(online_ui, 'list_cloud', lambda *_: [entry])
    left.navigate(mount)
    wait(app, lambda: left.model.entries == [entry])
    left.table.selectRow(0)
    assert left.proxy.index(0, 1).data() == '—'
    assert 'Google' in left.proxy.index(0, 2).data()

    attempts = []
    def export(definition, target, cancel, check):
        assert definition['stamp'][1] == 'native_object'
        check()
        attempts.append(target)
        target.write_bytes(b'Google Workspace export')
        return google_documents.snapshot(target)

    chooser = []
    def invoke(action='list', identifier='', **kwargs):
        if action == 'open-with':
            chooser.append(Path(identifier))
            assert chooser[-1].name == entry.name
            assert chooser[-1].read_bytes() == b'Google Workspace export'
            return dict(launched=False)
        return []

    monkeypatch.setattr(google_documents, 'export', export)
    monkeypatch.setattr(google_documents, 'list_rows', lambda *_args, **_kwargs: [row])
    monkeypatch.setattr(integrations, 'invoke', invoke)
    saved = right.directory / 'editor' / entry.name
    saved.parent.mkdir()
    monkeypatch.setattr(QFileDialog, 'getSaveFileName', lambda *_args, **_kwargs: (str(saved), ''))
    window.open_with_selected()
    wait(app, lambda: len(chooser) == 1 and window.status.text() == window.tr_key('open_cancelled'))
    assert chooser == [saved] and saved.read_bytes() == b'Google Workspace export'
    window.activate(left)
    left.table.selectionModel().select(left.proxy.index(0, 0),
                                       QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
    assert left.selected() == [entry]
    window.actions['copy'].trigger()
    target = right.directory / entry.name
    wait(app, lambda: not window.busy and target.exists())
    assert target.read_bytes() == b'Google Workspace export' and len(attempts) == 2
    assert [Path(item['records'][0]['destination']) for item in window.engine.history] == [saved, target]
    assert all(item['records'][0]['source'] == str(entry.path) for item in window.engine.history)
    assert not entry.path.exists()


@pytest.mark.parametrize('replaced', [False, True])
def test_google_drive_binary_copy_from_the_visible_panel(window, app, monkeypatch, replaced):
    from hashlib import sha256
    from opencommander import cloud_trash, google_documents
    from opencommander.filesystem import Entry

    left, right = window.panes
    source = left.directory / 'Binary.docx'
    source.write_bytes(b'ordinary Drive document')
    config = window.state_dir / 'fixture-drive.conf'
    config.write_text('[drive_fixture]\ntype = drive\n')
    profile = dict(id='drive_fixture', name='Drive fixture', kind='drive', external=True,
                   mount_root=str(left.directory), config_path=str(config), remote_base='drive_fixture:')
    window.external_cloud_profiles = [profile]
    row = dict(Name=source.name, Path=source.name, IsDir=False, Size=source.stat().st_size, ID='binary_fixture',
               Hashes={'sha256': sha256(source.read_bytes()).hexdigest()})
    stamp = cloud_trash.selection_stamp(cloud_trash.configuration_digest(config, 'drive_fixture:', 'drive'), row)
    left.model.replace([Entry(source.name, source, False, size=source.stat().st_size, cloud_stamp=stamp)])
    replacement = dict(row, Size=-1, Hashes={}, ID='native_fixture')
    monkeypatch.setattr(google_documents.rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(google_documents.cloud_listing, 'query', lambda *a, **kw: [replacement if replaced else row])
    window.activate(left)
    left.table.selectRow(0)
    result = QSignalSpy(window.operation_finished)
    window.actions['copy'].trigger()
    wait(app, lambda: result.count() == 1)
    target = right.directory / source.name
    if replaced:
        assert 'Cloud selection changed' in str(result.at(0)[0])
        assert not target.exists() and not window.engine.history
    else:
        assert result.at(0)[0] is None and target.read_bytes() == source.read_bytes()
        assert window.engine.history[-1]['records'][0]['destination'] == str(target)


def test_google_drive_folder_copy_from_the_visible_panel(window, app, monkeypatch):
    from opencommander import cloud_trash, google_documents
    from opencommander.filesystem import Entry

    left, right = window.panes
    folder = left.directory / 'Projekt'
    folder.mkdir()
    config = window.state_dir / 'fixture-drive.conf'
    config.write_text('[drive_fixture]\ntype = drive\n')
    window.external_cloud_profiles = [dict(id='drive_fixture', name='Drive fixture', kind='drive', external=True,
        mount_root=str(left.directory), config_path=str(config), remote_base='drive_fixture:')]
    row = dict(Name=folder.name, Path=folder.name, IsDir=True, Size=-1, ID='folder_id')
    native = dict(Name='Projektplan.docx', Path='Projektplan.docx', IsDir=False, Size=-1, ID='native_id')
    stamp = cloud_trash.selection_stamp(cloud_trash.configuration_digest(config, 'drive_fixture:', 'drive'), row)
    left.model.replace([Entry(folder.name, folder, True, cloud_stamp=stamp)])
    reports = []

    def query(command, *args, **kwargs):
        reports.append(command[-1])
        return [native] if '--recursive' in command else [row]

    def export(selection, target, *args):
        assert selection['relative'] == 'Projekt/Projektplan.docx' and selection['stamp'][1] == 'native_id'
        target.write_bytes(b'downloaded from the selected Drive folder')
        return google_documents.snapshot(target)

    monkeypatch.setattr(google_documents.rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(google_documents.cloud_listing, 'query', query)
    monkeypatch.setattr(google_documents, 'export', export)
    left.table.selectRow(0)
    window.activate(left)
    result = QSignalSpy(window.operation_finished)
    window.actions['copy'].trigger()
    wait(app, lambda: result.count() == 1)
    assert result.at(0)[0] is None and 'drive_fixture:Projekt' in reports
    assert (right.directory / 'Projekt' / native['Name']).read_bytes() == b'downloaded from the selected Drive folder'
    assert not list(folder.iterdir())


@pytest.mark.parametrize('changed', [False, True], ids=['archive-and-undo', 'changed-provider-file'])
def test_zip_exports_selected_google_objects_by_id(window, app, monkeypatch, changed):
    from hashlib import sha256
    import subprocess
    from types import SimpleNamespace
    import zipfile
    from PySide6.QtWidgets import QFileDialog
    from opencommander import cloud_trash, google_documents
    from opencommander.filesystem import Entry

    left, right = window.panes
    mount = window.state_dir.parent / 'drive-fixture'
    config = window.state_dir / 'drive.conf'
    config.write_text('[oc_drive]\ntype = drive\n')
    window.external_cloud_profiles = [dict(id='fixture-drive', kind='drive', name='Drive fixture', external=True,
        mount_root=str(mount), config_path=str(config), remote_base='oc_drive:')]
    digest = cloud_trash.configuration_digest(config, 'oc_drive:', 'drive')
    content = {'root_doc': b'native document export', 'nested_doc': b'nested document export',
               'root_data': b'root binary data', 'nested_data': b'nested binary data'}

    def folder(name, identifier):
        return dict(Name=name, Path=name, ID=identifier, IsDir=True, Size=-1)

    def file(path, identifier, *, native=False):
        data = content[identifier]
        return dict(Name=Path(path).name, Path=path, ID=identifier, IsDir=False, Size=-1 if native else len(data),
                    Hashes={} if native else {'sha256': sha256(data).hexdigest()})

    root = [folder('Projekt', 'root_folder'), file('Notiz.docx', 'root_doc', native=True), file('Daten.bin', 'root_data')]
    tree = [folder('Leer', 'empty_folder'), folder('Unterlagen', 'sub_folder'), file('Liste.bin', 'nested_data'),
            file('Unterlagen/Plan.docx', 'nested_doc', native=True)]
    entries = [Entry(row['Name'], mount / row['Name'], row['IsDir'], max(0, row['Size']),
                     cloud_stamp=cloud_trash.selection_stamp(digest, row), google_native=row['Size'] == -1 and not row['IsDir'])
               for row in root]

    def query(command, cancel, deadline, *, environment):
        parent = command[-1]
        if parent == 'oc_drive:':
            return root
        if parent == 'oc_drive:Projekt':
            return tree if '--recursive' in command else [row for row in tree if '/' not in row['Path']]
        assert parent == 'oc_drive:Projekt/Unterlagen'
        return [dict(tree[-1], Path=tree[-1]['Name'])]

    downloads = {}
    class Transfer:
        def __init__(self, command, **kwargs):
            self.returncode = 0
            assert command[-5:-2] == ['copyid', '--', 'oc_drive:']
            identifier = command[-2]
            native = identifier.endswith('_doc')
            assert ('--drive-skip-gdocs=false' if native else '--drive-skip-gdocs=true') in command
            downloads[identifier] = Path(command[-1])
            downloads[identifier].write_bytes(content[identifier])
            if changed and identifier == 'nested_doc':
                tree[-1] = dict(tree[-1], ID='replacement')
        def __enter__(self):
            return self
        def __exit__(self, *_):
            return False
        def poll(self):
            return self.returncode

    monkeypatch.setattr(google_documents.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(google_documents.cloud_listing, 'query', query)
    monkeypatch.setattr(google_documents, 'subprocess', SimpleNamespace(Popen=Transfer, DEVNULL=subprocess.DEVNULL))
    target = right.directory / 'Sicherung.zip'
    with zipfile.ZipFile(target, 'w') as old:
        old.writestr('old.txt', 'prior archive')
    previous = target.read_bytes()
    monkeypatch.setattr(QFileDialog, 'getSaveFileName', lambda *args, **kwargs: (str(target), 'ZIP'))
    monkeypatch.setattr(window, 'transfer_conflict_choice', lambda *args: 'replace')
    left.model.replace(entries)
    left.table.selectAll()
    window.activate(left)

    finished = QSignalSpy(window.operation_finished)
    window.actions['zip'].trigger()
    wait(app, lambda: finished.count() == 1)
    assert downloads and all(not path.parents[3].exists() for path in downloads.values())
    assert not mount.exists()
    if changed:
        assert 'Cloud selection changed' in str(finished.at(0)[0])
        assert target.read_bytes() == previous and not window.engine.history
        return
    assert finished.at(0)[0] is None and set(downloads) == set(content)
    with zipfile.ZipFile(target) as archive:
        assert sorted(archive.namelist()) == ['Daten.bin', 'Notiz.docx', 'Projekt/', 'Projekt/Leer/',
                                              'Projekt/Liste.bin', 'Projekt/Unterlagen/', 'Projekt/Unterlagen/Plan.docx']
        assert archive.read('Daten.bin') == content['root_data'] and archive.read('Notiz.docx') == content['root_doc']
        assert archive.read('Projekt/Liste.bin') == content['nested_data']
        assert archive.read('Projekt/Unterlagen/Plan.docx') == content['nested_doc']
    [operation] = window.engine.history
    assert set(operation['inputs']) == {str(entry.path) for entry in entries}
    window.actions['undo'].trigger()
    wait(app, lambda: finished.count() == 2)
    assert finished.at(1)[0] is None and target.read_bytes() == previous


@pytest.mark.parametrize('kind', ['onedrive', 'dropbox', 'iclouddrive', 'pcloud'])
@pytest.mark.parametrize('changed', [False, True], ids=['archive-and-undo', 'changed-folder'])
def test_zip_downloads_selected_cloud_tree(window, app, monkeypatch, kind, changed):
    from datetime import datetime
    from hashlib import sha256
    import subprocess
    from types import SimpleNamespace
    import zipfile
    from PySide6.QtWidgets import QFileDialog
    from opencommander import cloud_read, cloud_trash, online_ui
    from opencommander.filesystem import Entry

    left, right = window.panes
    profile = dict(id='oc_zip_source', kind=kind, name='Source fixture')
    window.online_profiles = [profile]
    mount = online_ui.mount_path(window.state_dir, profile['id'])
    config = online_ui.private_config(window.state_dir)
    config.write_text(f'[oc_zip_source]\ntype = {kind}\n')
    digest = cloud_trash.configuration_digest(config, 'oc_zip_source:', kind)
    contents = b'selected cloud bytes'
    modified = '2026-12-11T12:30:08Z'
    folder = dict(Name='Folder', Path='Folder', ID='folder-id', Size=-1, IsDir=True, ModTime=modified)
    empty = dict(Name='!Empty', Path='!Empty', ID='empty-id', Size=-1, IsDir=True)
    selected = dict(Name='Selected.txt', Path='Selected.txt', ID='file-id', IsDir=False, Size=len(contents), ModTime=modified,
                    Hashes={'sha256': sha256(contents).hexdigest()})
    downloaded = []

    def query(command, *_args, **_kwargs):
        if command[-1] == 'oc_zip_source:':
            return [folder]
        assert command[-1] == 'oc_zip_source:Folder'
        if changed and downloaded and '--recursive' in command:
            return [dict(empty, ID='replacement-folder'), selected]
        return [empty, selected]

    class Download:
        def __init__(self, command, *, stdout, **_kwargs):
            assert command[-5:] == ['cat', '--count', str(len(contents) + 1), '--',
                                   'oc_zip_source:Folder/Selected.txt']
            downloaded.append(Path(stdout.name))
            self.returncode = 0
            stdout.write(contents)

        def __enter__(self):
            return self

        def __exit__(self, *_):
            return False

        def poll(self):
            return self.returncode

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    monkeypatch.setattr(cloud_read, 'subprocess', SimpleNamespace(Popen=Download, DEVNULL=subprocess.DEVNULL))
    path = mount / folder['Name']
    stamp = cloud_trash.selection_stamp(digest, folder)
    left.model.replace([Entry(folder['Name'], path, True, cloud_stamp=stamp)])
    left.table.selectAll()
    window.activate(left)
    target = right.directory / 'Cloud.zip'
    with zipfile.ZipFile(target, 'w') as previous:
        previous.writestr('Previous.txt', b'previous zip data')
    original = target.read_bytes()
    monkeypatch.setattr(QFileDialog, 'getSaveFileName', lambda *_args, **_kwargs: (str(target), 'ZIP'))
    monkeypatch.setattr(window, 'transfer_conflict_choice', lambda *_: 'replace')
    finished = QSignalSpy(window.operation_finished)
    window.actions['zip'].trigger()
    wait(app, lambda: finished.count() == 1)
    assert len(downloaded) == 1 and not downloaded[0].exists() and not mount.exists()
    if changed:
        assert str(finished.at(0)[0]) == cloud_trash.CHANGED
        assert target.read_bytes() == original and not window.engine.history
        return
    assert finished.at(0)[0] is None
    with zipfile.ZipFile(target) as archive:
        assert archive.read('Folder/Selected.txt') == contents
        assert sorted(archive.namelist()) == ['Folder/', 'Folder/!Empty/', 'Folder/Selected.txt']
        local_time = datetime.fromisoformat(modified).astimezone().timetuple()[:6]
        assert archive.getinfo('Folder/').date_time == archive.getinfo('Folder/Selected.txt').date_time == local_time
    assert window.engine.history[-1]['inputs'] == [str(path)]
    window.actions['undo'].trigger()
    wait(app, lambda: finished.count() == 2)
    assert finished.at(1)[0] is None and target.read_bytes() == original


@pytest.mark.parametrize('label', ['rename', 'move'])
def test_native_google_relocation_from_the_visible_panel(window, app, monkeypatch, label):
    from PySide6.QtWidgets import QInputDialog
    from opencommander.filesystem import Entry
    from test_google_relocation import FakeDrive

    left, right = window.panes
    drive = FakeDrive(window.state_dir / 'drive-fixture.conf', monkeypatch)
    profile = dict(id='drive_fixture', name='Drive fixture', kind='drive', external=True,
                   mount_root=str(window.state_dir.parent), config_path=str(drive.config), remote_base='oc_drive:')
    window.external_cloud_profiles = [profile]
    selection = drive.selection()
    left.model.replace([Entry('Plan.docx', left.directory / 'Plan.docx', False,
                              cloud_stamp=tuple(selection['stamp']), google_native=True)])
    left.table.selectRow(0)
    window.activate(left)
    monkeypatch.setattr(QInputDialog, 'getText', lambda *a, **kw: ('Neuer Plan.docx', True))
    result = QSignalSpy(window.operation_finished)
    window.actions[label].trigger()
    wait(app, lambda: result.count() == 1)
    assert result.at(0)[0] is None and len(drive.patches) == 1
    destination = right.directory / 'Plan.docx' if label == 'move' else left.directory / 'Neuer Plan.docx'
    [operation] = window.engine.history
    assert operation['records'][0]['destination'] == str(destination)
    window.actions['undo'].trigger()
    wait(app, lambda: result.count() == 2)
    assert result.at(1)[0] is None and len(drive.patches) == 2
    assert drive.document['parents'] == [{'id': 'folder_left'}] and drive.document['title'] == 'Plan'


def test_native_google_export_move_from_the_visible_panel(window, app, monkeypatch):
    from opencommander import google_documents, history_ui
    from opencommander.filesystem import Entry
    from test_google_relocation import FakeDrive

    left, right = window.panes
    drive = FakeDrive(window.state_dir / 'drive-fixture.conf', monkeypatch)
    cloud_root = window.state_dir.parent / 'drive-mount'
    window.external_cloud_profiles = [dict(id='drive_fixture', name='Drive fixture', kind='drive', external=True,
        mount_root=str(cloud_root), config_path=str(drive.config), remote_base='oc_drive:')]
    source = cloud_root / 'left/Plan.docx'
    stamp = tuple(drive.selection()['stamp'])
    left.model.replace([Entry(source.name, source, False, cloud_stamp=stamp, google_native=True)])
    left.table.selectRow(0)
    window.activate(left)

    def export(selection, target, *_):
        assert selection['stamp'][1] == drive.document['id']
        target.write_bytes(b'export payload')
        return google_documents.snapshot(target)

    monkeypatch.setattr(google_documents, 'export', export)
    result = QSignalSpy(window.operation_finished)
    window.actions['move'].trigger()
    wait(app, lambda: result.count() == 1)
    assert result.at(0)[0] is None and len(drive.patches) == 1
    assert drive.document['title'].startswith('.OpenCommander-Recovery-')
    target = right.directory / source.name
    assert target.read_bytes() == b'export payload'
    assert 'Google-Original gesichert' in history_ui.describe(window.engine.history[-1])
    window.actions['undo'].trigger()
    wait(app, lambda: result.count() == 2)
    assert result.at(1)[0] is None and len(drive.patches) == 2
    assert drive.document['title'] == 'Plan' and not target.exists()


def test_repeating_copy_action_resumes_failed_job_instead_of_waiting_behind_itself(window, app, monkeypatch):
    import errno
    from opencommander.operations import FileEngine
    source,target=window.panes
    selection = QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows
    source.table.selectionModel().select(source.proxy.index(0, 0), selection)
    window.activate(source)
    original=FileEngine.publish
    attempted=[]
    def fail_once(engine,*args,**kwargs):
        attempted.append(1)
        if len(attempted)==1:raise OSError(errno.EINVAL,'publication rejected')
        return original(engine,*args,**kwargs)
    monkeypatch.setattr(FileEngine,'publish',fail_once)
    done=QSignalSpy(window.operation_finished)
    window.actions['copy'].trigger();wait(app,lambda:done.count()==1)
    assert done.at(0)[0] is not None
    jobs=window.engine.transfers.jobs();assert len(jobs)==1
    identifier=jobs[0]['id'];payload=Path(jobs[0]['roots'][0]['staging'])/'payload'
    inode=payload.stat().st_ino
    wait(app,lambda:source.proxy.rowCount()==1)
    source.table.selectionModel().select(source.proxy.index(0, 0), selection)
    assert source.selected()[0].path == source.directory / 'Grüße.txt'
    window.actions['copy'].trigger()
    wait(app,lambda:done.count()==2)
    assert done.at(1)[0] is None and not window.engine.transfers.jobs()
    assert list(window.transfers.cards)==[identifier]
    card=window.transfers.cards[identifier]
    assert card.state=='complete' and card.progress.value()==100
    assert (target.directory/'Grüße.txt').stat().st_ino==inode
    assert not (target.directory/'Grüße (2).txt').exists()


def test_repeating_active_copy_action_does_not_queue_duplicate(window, app, monkeypatch):
    import threading
    from opencommander.operations import FileEngine
    entered=threading.Event();release=threading.Event()
    original=FileEngine.copy_file
    def hold(engine,source,target):
        entered.set();assert release.wait(5)
        return original(engine,source,target)
    monkeypatch.setattr(FileEngine,'copy_file',hold)
    window.active.table.selectRow(0)
    window.actions['copy'].trigger();wait(app,entered.is_set)
    try:
        window.actions['copy'].trigger()
        assert len(window.transfers.cards)==1 and len(window.engine.transfers.jobs())==1
        assert not window.operation_queue
    finally:release.set()
    wait(app,lambda:not window.busy)
    assert next(iter(window.transfers.cards.values())).state=='complete'


def test_waiting_copy_names_blocking_job_and_runs_after_its_cancel(window, app):
    source,target=window.panes
    original=source.directory/'Grüße.txt'
    old=window.state_dir/'earlier-source'/original.name
    old.parent.mkdir();old.write_text('previous job')
    job=window.engine.transfers.create([old],target.directory,'keep')
    job.update(status='blocked',error='Test: disconnected drive');window.engine.transfers.save(job)
    blocked=window.transfers.add(job)
    window.transfer(paths=[original],directory=target.directory)
    waiting=next(c for c in window.transfers.cards.values() if c is not blocked)
    assert waiting.state=='waiting' and job['id'][:8] in waiting.title.text()
    blocker = f"{original.name} [{job['id'][:8]}]"
    assert window.tr_key('transfer_waiting_jobs').format(jobs=blocker) in waiting.details.text()
    blocked.cancel.click()
    wait(app,lambda:not window.busy and not window.operation_queue)
    assert waiting.state=='complete' and waiting.progress.value()==100
    assert (target.directory/original.name).read_bytes()==original.read_bytes()


def test_copy_action_resumes_matching_paused_job_after_global_pause(window, app):
    source,target=window.panes
    file=source.directory/'Grüße.txt'
    job=window.engine.transfers.create([file],target.directory,'keep')
    job['status']='paused';window.engine.transfers.save(job)
    window.transfers.add(job);window.transfers_paused=True
    source.table.selectRow(0);window.actions['copy'].trigger()
    wait(app,lambda:not window.busy and not window.engine.transfers.jobs())
    assert list(window.transfers.cards)==[job['id']]
    assert window.transfers.cards[job['id']].state=='complete'
    assert (target.directory/file.name).read_bytes()==file.read_bytes()


@pytest.mark.parametrize('surface', ['title', 'selected_label', 'path_edit', 'filter', 'tree', 'header', 'margin'])
def test_click_any_pane_surface_activates_it_without_stealing_editor_focus(window, app, surface):
    left, right = window.panes
    left.path_edit.setFocus()
    window.activate(left)
    widgets = {'title': right.title, 'selected_label': right.selected_label,
               'path_edit': right.path_edit, 'filter': right.filter,
               'tree': right.tree.viewport(), 'header': right.table.horizontalHeader().viewport(),
               'margin': right}
    from PySide6.QtCore import QPoint
    target = widgets[surface]
    point = QPoint(2, 2) if surface == 'margin' else target.rect().center()
    QTest.mouseClick(target, Qt.LeftButton, pos=point)
    app.processEvents()
    assert window.active is right
    assert window.tr_key('active') in right.title.text()
    assert window.tr_key('active') not in left.title.text()
    if surface in ('path_edit', 'filter'):
        assert target.hasFocus()
    elif surface in ('title', 'selected_label', 'margin'):
        assert right.table.hasFocus()


def test_title_click_routes_clipboard_paste_to_clicked_pane(window, app):
    left, right = window.panes
    left.table.selectRow(0)
    window.activate(left)
    window.copy_clipboard(False)
    QTest.mouseClick(right.title, Qt.LeftButton)
    window.paste_clipboard()
    wait(app, lambda: not window.busy)
    assert (right.directory / 'Grüße.txt').read_text() == 'Hello from OpenCommander'


def test_clipboard_cut_paste_uses_active_destination(window, app):
    left, right = window.panes
    window.activate(left)
    left.table.selectRow(0)
    window.copy_clipboard(True)
    window.activate(right)
    window.paste_clipboard()
    wait(app, lambda: not window.busy)
    assert (right.directory / 'Grüße.txt').exists()
    assert not (left.directory / 'Grüße.txt').exists()
    assert QApplication.clipboard().mimeData() is None or not QApplication.clipboard().mimeData().hasUrls()


@pytest.mark.parametrize('kind', ['drive', 'onedrive', 'dropbox', 'iclouddrive', 'pcloud'])
@pytest.mark.parametrize('move,changed', [(False, False), (False, True), (True, False), (True, True)])
def test_cloud_clipboard_uses_original_file_selection(window, app, monkeypatch, kind, move, changed):
    from opencommander import cloud_trash, filesystem, online_ui
    from opencommander.file_clipboard import DRIVE_OFFER
    from opencommander.filesystem import Entry

    profile = dict(id='oc_clipboard', kind=kind, name='Fixture')
    window.online_profiles = [profile]
    config = online_ui.private_config(window.state_dir)
    config.write_text(f'[oc_clipboard]\ntype = {kind}\n')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    root.mkdir(parents=True)
    source = root / 'Selection.txt'
    source.write_bytes(b'first')
    row = dict(Name=source.name, Path=source.name, ID='original', Size=5, IsDir=False)
    digest = cloud_trash.configuration_digest(config, 'oc_clipboard:', kind)
    monkeypatch.setattr(cloud_trash, 'fresh_rows', lambda *_args, **_kwargs: [dict(row)])
    # Only the provider listing is synthetic. File operations go through the
    # regular queue and filesystem using small isolated test files.
    monkeypatch.setattr(window, 'transfer_mount_profiles', lambda _guards: [])
    monkeypatch.setattr(filesystem, 'remote_location', lambda path: Path(path).is_relative_to(root))
    left, right = window.panes

    def display_current_selection():
        stamp = cloud_trash.selection_stamp(digest, row)
        left.model.replace([Entry(source.name, source, False, 5, cloud_stamp=stamp)])
        left.table.selectionModel().select(left.proxy.index(0, 0),
                                          QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)

    display_current_selection()
    window.activate(left)
    window.copy_clipboard(move)
    clipboard = QApplication.clipboard()
    assert clipboard.mimeData().hasFormat(DRIVE_OFFER)
    assert Path(clipboard.mimeData().urls()[0].toLocalFile()) == source
    assert clipboard.mimeData().data('x-special/gnome-copied-files').startsWith(b'cut\n' if move else b'copy\n')
    if changed:
        row['ID'] = 'replacement'
        source.write_bytes(b'other')
        display_current_selection()
    else:
        # In-app profiles may refresh their token while the offer is active.
        config.write_text(f'[oc_clipboard]\ntype = {kind}\ntoken = renewed\n')
    result = QSignalSpy(window.operation_finished)
    window.activate(right)
    window.paste_clipboard()
    wait(app, lambda: result.count() == 1)
    target = right.directory / source.name
    if changed:
        assert str(result.at(0)[0]) == cloud_trash.CHANGED
        assert not target.exists() and source.read_bytes() == b'other'
        assert clipboard.mimeData().hasFormat(DRIVE_OFFER)
    else:
        assert result.at(0)[0] is None
        assert target.read_bytes() == b'first'
        if move:
            assert not source.exists()
            current = clipboard.mimeData()
            assert current is None or not current.hasFormat(DRIVE_OFFER)
        else:
            assert source.read_bytes() == b'first'


def select_workspace_document(window, monkeypatch):
    from opencommander import online_ui
    from opencommander.filesystem import Entry
    from test_google_relocation import FakeDrive

    left = window.panes[0]
    drive = FakeDrive(online_ui.private_config(window.state_dir), monkeypatch)
    window.online_profiles = [dict(id='oc_drive', name='Drive fixture', kind='drive')]
    source = online_ui.mount_path(window.state_dir, 'oc_drive') / 'left/Plan.docx'
    stamp = tuple(drive.selection()['stamp'])
    left.model.replace([Entry(source.name, source, False, cloud_stamp=stamp, google_native=True)])
    left.table.selectRow(0)
    window.activate(left)
    return drive, source


@pytest.mark.parametrize('move', [False, True])
def test_google_native_clipboard_exports_copy_and_moves_original_on_cut(window, app, monkeypatch, move):
    from opencommander import google_documents
    from opencommander.file_clipboard import DRIVE_OFFER

    left, right = window.panes
    drive, source = select_workspace_document(window, monkeypatch)
    clipboard = QApplication.clipboard()
    payload = b'verified workspace clipboard bytes'

    def export(selection, target, cancel, check):
        assert selection['stamp'] == drive.selection()['stamp']
        check()
        target.write_bytes(payload)
        return google_documents.snapshot(target)

    monkeypatch.setattr(google_documents, 'export', export)
    window.copy_clipboard(move)
    assert clipboard.mimeData().hasFormat(DRIVE_OFFER)
    if move:
        assert not clipboard.mimeData().hasUrls() and not drive.patches
    else:
        wait(app, lambda: clipboard.mimeData().hasUrls())
        mime = clipboard.mimeData()
        [url] = mime.urls()
        offered = Path(url.toLocalFile())
        assert offered != source and offered.name == source.name and offered.read_bytes() == payload
        assert bytes(mime.data('x-special/gnome-copied-files')).startswith(b'copy\n')
        assert bytes(mime.data('application/x-kde-cutselection')) == b'0'
    left.model.replace([])
    window.activate(right)
    result = QSignalSpy(window.operation_finished)
    window.paste_clipboard()
    wait(app, lambda: result.count() == 1)
    destination = right.directory / source.name
    assert result.at(0)[0] is None and destination.read_bytes() == payload
    if move:
        assert drive.document['title'].startswith('.OpenCommander-Recovery-')
        assert not clipboard.mimeData() or not clipboard.mimeData().hasFormat(DRIVE_OFFER)
        window.actions['undo'].trigger()
        wait(app, lambda: result.count() == 2)
        assert result.at(1)[0] is None and not destination.exists()
    assert drive.document['title'] == 'Plan' and not source.exists()


def test_google_native_clipboard_late_result_preserves_new_clipboard(window, app, monkeypatch):
    from threading import Event
    from opencommander import google_documents

    drive, _ = select_workspace_document(window, monkeypatch)
    clipboard = QApplication.clipboard()
    ready, proceed = Event(), Event()
    prepared = []

    def export(selection, target, cancel, check):
        assert selection['stamp'] == drive.selection()['stamp']
        target.write_bytes(b'clipboard fixture')
        prepared.append(target)
        ready.set()
        assert proceed.wait(3)
        assert cancel.is_set()
        return google_documents.snapshot(target)

    monkeypatch.setattr(google_documents, 'export', export)
    window.copy_clipboard(False)
    try:
        assert ready.wait(3) and prepared[0].is_file()
        clipboard.setText('New clipboard content')
    finally:
        proceed.set()
    wait(app, lambda: not prepared[0].exists() and not window.tasks)
    assert clipboard.text() == 'New clipboard content' and not drive.patches


def test_google_drive_folder_cut_paste_moves_the_original_and_undoes(window, app, monkeypatch):
    from opencommander import online_ui
    from opencommander.file_clipboard import DRIVE_OFFER
    from opencommander.filesystem import Entry
    from test_google_relocation import FakeFolderDrive

    left, right = window.panes
    drive = FakeFolderDrive(online_ui.private_config(window.state_dir), monkeypatch)
    window.online_profiles = [dict(id='oc_drive', name='Drive fixture', kind='drive')]
    root = online_ui.mount_path(window.state_dir, 'oc_drive')
    selection = drive.selection()
    source = root / selection['relative']
    left.model.replace([Entry(source.name, source, True, cloud_stamp=tuple(selection['stamp']))])
    left.table.selectRow(0)
    window.activate(left)
    window.copy_clipboard(True)
    clipboard = QApplication.clipboard()
    assert clipboard.mimeData().hasFormat(DRIVE_OFFER) and not clipboard.mimeData().hasUrls()
    left.model.replace([])
    right.directory = root / 'right'
    window.activate(right)
    done = QSignalSpy(window.operation_finished)
    window.paste_clipboard()
    wait(app, lambda: done.count() == 1)
    assert done.at(0)[0] is None and len(drive.patches) == 1
    assert drive.document['parents'] == [{'id': 'folder_right'}]
    assert drive.list_rows(selection, 'right/Projekt') == drive.children
    assert not clipboard.mimeData() or not clipboard.mimeData().hasFormat(DRIVE_OFFER)
    window.actions['undo'].trigger()
    wait(app, lambda: done.count() == 2)
    assert done.at(1)[0] is None and drive.document['parents'] == [{'id': 'folder_left'}]
    assert drive.list_rows(selection, 'left/Projekt') == drive.children


def test_google_drive_folder_move_to_local_pane_and_undo(window, app, monkeypatch):
    from opencommander import google_documents, online_ui, ui
    from opencommander.filesystem import Entry
    from test_google_relocation import FakeFolderDrive

    left, right = window.panes
    drive = FakeFolderDrive(online_ui.private_config(window.state_dir), monkeypatch)
    window.online_profiles = [dict(id='oc_drive', name='Drive fixture', kind='drive', remote_directory='')]
    root = online_ui.mount_path(window.state_dir, 'oc_drive')
    selection = drive.selection()
    source = root / selection['relative']
    (source / 'Empty').mkdir(parents=True)
    left.model.replace([Entry(source.name, source, True, cloud_stamp=tuple(selection['stamp']))])
    left.table.selectRow(0)
    window.activate(left)
    payload = b'native test contents'
    original_remote_location = ui.remote_location

    def export(selection, path, cancel, check):
        google_documents.verify(selection, cancel, check)
        path.write_bytes(payload)
        return google_documents.snapshot(path)

    monkeypatch.setattr(google_documents, 'export', export)
    monkeypatch.setattr(ui, 'remote_location', lambda path: path.is_relative_to(root) or original_remote_location(path))
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *_: root)
    result = QSignalSpy(window.operation_finished)
    window.actions['move'].trigger()
    wait(app, lambda: result.count() == 1)
    target = right.directory / source.name
    assert result.at(0)[0] is None and len(drive.patches) == 1
    assert (target / 'Notes.docx').read_bytes() == payload and (target / 'Empty').is_dir()
    assert drive.document['title'].startswith('.OpenCommander-Recovery-')
    window.actions['undo'].trigger()
    wait(app, lambda: result.count() == 2)
    assert result.at(1)[0] is None and not target.exists() and drive.document['title'] == 'Projekt'


def test_drop_uses_selected_transfer_mode(window, app):
    left, right = window.panes
    window.mode.setCurrentIndex(1)
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(left.directory / 'Grüße.txt'))])
    event = QDropEvent(QPointF(right.table.viewport().rect().center()), Qt.CopyAction,
                       mime, Qt.LeftButton, Qt.NoModifier)
    right.table.dropEvent(event)
    wait(app, lambda: not window.busy)
    assert event.isAccepted()
    assert event.dropAction() == Qt.CopyAction  # The engine already moved; sender must not delete again.
    assert (right.directory / 'Grüße.txt').exists()
    assert not (left.directory / 'Grüße.txt').exists()


@pytest.mark.parametrize('modifiers', [Qt.NoModifier, Qt.ControlModifier])
def test_path_delete_is_text_editing_not_file_removal(window, app, modifiers):
    from PySide6.QtWidgets import QLineEdit

    pane = window.panes[0]
    pane.table.selectRow(0)
    window.activate(pane)
    window.actions['trash'].triggered.disconnect()
    spy = QSignalSpy(window.actions['trash'].triggered)
    pane.path_edit.setFocus()
    pane.path_edit.selectAll()
    baseline = QLineEdit(pane.path_edit.text())
    baseline.selectAll()
    QTest.keyClick(baseline, Qt.Key_Delete, modifiers)
    QTest.keyClick(pane.path_edit, Qt.Key_Delete, modifiers)
    app.processEvents()
    assert spy.count() == 0
    assert pane.path_edit.text() == baseline.text()
    assert (pane.directory / 'Grüße.txt').exists()
    pane.table.setFocus()
    QTest.keyClick(pane.table, Qt.Key_Delete, modifiers)
    assert spy.count() == 1


def test_keyboard_switches_file_panes_without_intercepting_text_editing(window, app):
    left, right = window.panes
    left.table.setFocus()
    left.table.selectRow(0)
    QTest.keyClick(left.table, Qt.Key_Escape)
    assert not left.selected()

    QTest.keyClick(left.table, Qt.Key_Tab)
    assert window.active is right and right.table.hasFocus()
    QTest.keyClick(right.table, Qt.Key_Tab)
    assert window.active is left and left.table.hasFocus()

    modifiers = Qt.ControlModifier | Qt.ShiftModifier
    QTest.keyClick(left.table, Qt.Key_G, modifiers)
    assert left.path_edit.hasFocus() and left.path_edit.selectedText() == str(left.directory)
    left.path_edit.setText('folder name with space')
    QTest.keyClick(left.path_edit, Qt.Key_A, Qt.ControlModifier)
    QTest.keyClick(left.path_edit, Qt.Key_C, Qt.ControlModifier)
    assert app.clipboard().text() == 'folder name with space'
    QTest.keyClick(left.path_edit, Qt.Key_Tab)
    assert not left.path_edit.hasFocus() and not right.table.hasFocus()


def test_long_location_elides_in_the_middle_without_changing_the_editable_path(window, app):
    pane = window.panes[0]
    folder = pane.directory / ('Unterlagen-' * 12) / 'Ziel'
    folder.mkdir(parents=True)
    pane.navigate(folder)
    pane.table.setFocus()
    app.processEvents()
    field = pane.path_edit
    rendered = field.displayed_location(165)
    assert rendered.startswith(str(folder.anchor)) and '…' in rendered and rendered.endswith(os.sep + 'Ziel')
    assert field.text() == str(folder)
    assert not field.grab().isNull()
    window.focus_path()
    assert field.hasFocus() and field.selectedText() == str(folder)


@pytest.mark.parametrize('external', [False, True])
def test_connection_navigation_stops_at_root_and_keeps_per_tab_history(window, app, monkeypatch, external):
    from opencommander import online_ui, ui

    left, right = window.panes
    right_location = right.location()
    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    profile = dict(id='oc_test', kind='onedrive', name='OneDrive Prüfung')
    root = window.state_dir.parent / 'external-drive' if external else online_ui.mount_path(window.state_dir, profile['id'])
    folder = root / 'Bücher'
    folder.mkdir(parents=True)
    if external:
        window.external_cloud_profiles = [dict(profile, external=True, mount_root=str(root))]
    else:
        window.online_profiles = [profile]
    real_remote = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path).is_relative_to(root) or real_remote(path))
    monkeypatch.setattr(online_ui, 'list_cloud', lambda *args: [])

    assert not left.back_button.isEnabled() and not left.forward_button.isEnabled()
    left.navigate(root)
    assert left.path_edit.displayed_location(400) == 'OneDrive Prüfung:/'
    assert left.tabs.bar.tabText(0) == 'OneDrive Prüfung'
    assert left.back_button.isEnabled() and not left.up_button.isEnabled()
    left.table.setFocus()
    QTest.keyClick(left.table, Qt.Key_Up, Qt.AltModifier)
    assert left.directory == root
    left.navigate(folder)
    assert left.path_edit.displayed_location(400) == 'OneDrive Prüfung:/Bücher'
    assert left.tabs.bar.tabText(0) == 'Bücher'
    left.up_button.click()
    assert left.directory == root
    left.back_button.click()
    assert left.directory == folder and left.forward_button.isEnabled()
    left.navigate(folder)  # Refreshing/reopening the current folder preserves Forward.
    assert left.forward_button.isEnabled()
    left.tabs.open()
    assert left.directory == folder and not left.back_button.isEnabled() and not left.forward_button.isEnabled()
    left.tabs.bar.setCurrentIndex(0)
    assert left.forward_button.isEnabled()
    left.forward_button.click()
    assert left.directory == root and not left.up_button.isEnabled()
    profiles = window.external_cloud_profiles if external else window.online_profiles
    profiles[0]['name'] = 'Testkonto'
    window.update_places()
    assert left.path_edit.displayed_location(400) == 'Testkonto:/'
    assert left.tabs.bar.tabText(0) == 'Testkonto'
    assert left.cloud_tree.index(0, 0).data() == 'Testkonto'
    assert right.location() == right_location


@pytest.fixture
def cloud_tree_fixture(window, app, monkeypatch):
    from opencommander import cloud_trash, online_ui, ui
    from opencommander.filesystem import Entry

    window.resize(1366, 768)
    app.processEvents()
    window.integration_timer.stop()
    wait(app, lambda: not window.integration_scanning)
    profile = dict(id='oc_tree', kind='onedrive', name='OneDrive Prüfung')
    window.online_profiles = [profile]
    config = online_ui.private_config(window.state_dir)
    config.write_text('[oc_tree]\ntype = onedrive\n')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    projects, hidden = root / 'Projekte', root / '.Archiv'
    leaf = projects / 'München'
    root.mkdir(parents=True)
    def row(path, folder=True):
        return dict(Name=path.name, Path=path.name, ID=str(path), IsDir=folder, Size=-1 if folder else 5)
    listings = {root: [row(projects), row(hidden), row(root / 'Datei.txt', False)],
                projects: [row(leaf)], leaf: []}
    reads = []
    digest = cloud_trash.configuration_digest(config, 'oc_tree:', 'onedrive')
    def list_cloud(_main, selected, directory, _cancel):
        assert selected == profile
        reads.append(directory)
        return [Entry(item['Name'], directory / item['Name'], item['IsDir'],
                      size=max(0, item['Size']),
                      cloud_stamp=cloud_trash.selection_stamp(digest, item)) for item in listings[directory]]
    remote = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path).is_relative_to(root) or remote(path))
    monkeypatch.setattr(online_ui, 'list_cloud', list_cloud)
    monkeypatch.setattr(window, 'transfer_mount_profiles', lambda _guards: [])
    return root, projects, leaf, hidden, listings, reads


def test_cloud_tree_navigates_and_refreshes_provider_folders(window, app, cloud_tree_fixture):
    root, projects, leaf, hidden, listings, reads = cloud_tree_fixture
    left, right = window.panes
    right_location = right.location()
    left.navigate(root)
    model, view = left.cloud_tree, left.tree
    wait(app, lambda: projects in model.items)
    assert view.model() is model and model.rowCount() == 1
    assert model.index(0, 0).data() == 'OneDrive Prüfung'
    assert list(model.items) == [root, projects] and reads == [root]
    assert not projects.exists()

    view.expand(model.items[projects].index())
    wait(app, lambda: leaf in model.items)
    assert reads.count(projects) == 1 and left.directory == root
    index = model.items[leaf].index()
    wait(app, lambda: view.visualRect(index).intersects(view.viewport().rect()))
    QTest.mouseClick(view.viewport(), Qt.LeftButton, pos=view.visualRect(index).center())
    wait(app, lambda: left.listed_location[0] == leaf)
    assert model.path(view.currentIndex()) == leaf and right.location() == right_location
    online_path = 'OneDrive Prüfung:/Projekte/München'
    width = left.path_edit.fontMetrics().horizontalAdvance(online_path) + 1
    assert left.path_edit.displayed_location(width) == online_path

    left.back_button.click()
    wait(app, lambda: left.listed_location[0] == root)
    assert model.path(view.currentIndex()) == root
    left.forward_button.click()
    wait(app, lambda: left.listed_location[0] == leaf)
    assert model.path(view.currentIndex()) == leaf
    view.setCurrentIndex(model.items[root].index())
    view.setFocus()
    QTest.keyClick(view, Qt.Key_Return)
    wait(app, lambda: left.listed_location[0] == root)
    assert not left.up_button.isEnabled()

    listings[root][0]['ID'] = 'replacement-folder'
    left.refresh()
    wait(app, lambda: leaf not in model.items)
    assert projects in model.items
    window.toggle_hidden()
    wait(app, lambda: hidden in model.items)
    assert right.location() == right_location and view.model() is model



@pytest.mark.skipif(sys.platform != 'linux', reason='Linux SMB mount metadata')
def test_smb_tree_reveals_selected_folder_while_listing_waits(window, app, monkeypatch):
    from threading import Event
    from opencommander import filesystem, ui
    from opencommander.filesystem import Entry, LinuxMount

    window.integration_timer.stop()
    wait(app, lambda: not window.integration_scanning)
    left, right = window.panes
    local = left.directory
    root = local / 'share'
    folder = root / 'QA Ä %'
    root.mkdir()
    folder.mkdir()
    monkeypatch.setattr(filesystem, 'linux_mounts', lambda: [
        LinuxMount(str(root), 'cifs', '//qa.invalid/share', False, '17', '1', '/'),
    ])
    waiting, release, returned = Event(), Event(), Event()
    local_listing = filesystem.listing

    def list_folder(directory, hidden, cancel=None):
        if directory == folder:
            waiting.set()
            assert release.wait(8)
            returned.set()
            return []
        if directory == root:
            return [Entry(folder.name, folder, True)]
        return local_listing(directory, hidden, cancel)

    monkeypatch.setattr(ui, 'listing', list_folder)
    monkeypatch.setattr(filesystem, 'listing', list_folder)
    try:
        left.navigate(folder)
        wait(app, waiting.is_set)
        assert left.tree.model() is left.cloud_tree
        selected = left.tree.currentIndex()
        assert left.cloud_tree.path(selected) == folder
        assert selected.data() == folder.name
        assert left.path_edit.text() == str(folder)
        right.navigate(local)
        wait(app, lambda: right.listed_location[0] == local)
        left.navigate(local)
        wait(app, lambda: left.listed_location[0] == local)
        assert left.tree.model() is left.tree_model
    finally:
        release.set()
    wait(app, returned.is_set)
    assert left.directory == local and left.tree.model() is left.tree_model


@pytest.mark.parametrize('scenario', ['file', 'folder', 'folder_replaced', 'tab_changed', 'cancel'])
def test_connection_actions_upload_to_the_verified_pane(window, app, monkeypatch, cloud_tree_fixture, scenario):
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QFileDialog
    from opencommander import cloud_trash, integrations
    from opencommander.transfer_store import probe_conflicts

    root, projects, leaf, _, listings, _ = cloud_tree_fixture
    leaf.mkdir(parents=True)
    left, right = window.panes
    local = left.directory
    left.tabs.open()
    left.navigate(root)
    wait(app, lambda: projects in left.cloud_tree.items)
    left.tree.expand(left.cloud_tree.items[projects].index())
    wait(app, lambda: leaf in left.cloud_tree.items)
    left.navigate(leaf)
    wait(app, lambda: left.listed_location == left.location() and left.stop_loading.isHidden())
    assert left.connection_actions.isVisible() and right.connection_actions.isHidden()

    def rows(_scope, folder, _cancel, **options):
        directory = root / folder
        return published_provider_rows(directory, options.get('recursive', False)) if directory.is_relative_to(leaf) else listings[directory]

    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    payload = b'Cloud action upload'
    source = right.directory / ('Projekt' if scenario == 'folder' else 'Quelle.txt')
    if scenario == 'folder':
        source.mkdir()
        (source / 'Leer').mkdir()
        (source / 'Prüfung.txt').write_bytes(payload)
    else:
        source.write_bytes(payload)

    real_invoke = integrations.invoke
    def test_mount(action='list', request='', **options):
        if action == 'transfer-conflicts':
            return probe_conflicts(request['directory'], request['names'])
        return real_invoke(action, request, **options)
    monkeypatch.setattr(integrations, 'invoke', test_mount)
    selections = []

    def choose(*_args):
        selections.append(True)
        if scenario == 'folder_replaced':
            listings[projects][0]['ID'] = 'different-folder'
        elif scenario == 'tab_changed':
            left.tabs.bar.setCurrentIndex(0)
        return ([] if scenario == 'cancel' else [str(source)], '')

    monkeypatch.setattr(QFileDialog, 'getOpenFileNames', choose)
    def choose_folder(*_args):
        selections.append(True)
        return str(source)
    monkeypatch.setattr(QFileDialog, 'getExistingDirectory', choose_folder)
    done = QSignalSpy(window.operation_finished)
    target = leaf / source.name
    action_name = 'connection_upload_folder' if source.is_dir() else 'connection_upload_files'
    clicked = []

    def use_menu():
        actions = {action.objectName(): action for action in left.connection_menu.actions()}
        action = actions.get(action_name)
        clicked.append(bool(action and action.isEnabled()))
        left.connection_menu.close()
        if action:
            action.trigger()

    window.activate(right)
    QTimer.singleShot(0, use_menu)
    left.connection_actions.showMenu()
    assert clicked == [True]
    wait(app, lambda: selections and not window.tasks)
    if scenario in ('folder', 'file'):
        wait(app, lambda: done.count() == 1)
        assert done.at(0)[0] is None
        if source.is_dir():
            assert (target / 'Prüfung.txt').read_bytes() == payload
            assert (target / 'Leer').is_dir() and not list((target / 'Leer').iterdir())
        else:
            assert target.read_bytes() == source.read_bytes() == payload
        assert window.active is left and left.directory == leaf
        window.actions['undo'].trigger()
        wait(app, lambda: done.count() == 2)
        assert done.at(1)[0] is None and not target.exists()
    else:
        assert done.count() == 0 and not target.exists() and not window.engine.transfers.jobs()
        if scenario == 'folder_replaced':
            assert window.status.text() == cloud_trash.CHANGED
        if scenario == 'tab_changed':
            assert left.directory == local and left.connection_actions.isHidden()
    assert source.exists()


def test_expired_cloud_login_clears_tree_and_discards_pending_branch(window, app, monkeypatch, cloud_tree_fixture):
    import threading
    from opencommander import online_ui
    from opencommander.cloud_listing import CloudError

    root, projects, leaf, *_ = cloud_tree_fixture
    pane = window.panes[0]
    pane.navigate(root)
    tree = pane.cloud_tree
    wait(app, lambda: projects in tree.items and pane.model.entries)
    original = online_ui.list_cloud
    entered, released = threading.Event(), threading.Event()
    branch_cancel = []

    def unavailable(main, profile, path, cancel):
        if path == projects:
            branch_cancel.append(cancel)
            entered.set()
            assert released.wait(10)
            return original(main, profile, path, cancel)
        raise CloudError('Stored session rejected', authentication=True)

    monkeypatch.setattr(online_ui, 'list_cloud', unavailable)
    try:
        pane.tree.expand(tree.items[projects].index())
        wait(app, entered.is_set)
        pane.refresh()
        wait(app, pane.repair_loading.isVisible)
        assert not pane.model.entries
        assert set(tree.items) == {root}
        assert branch_cancel[0].is_set()
    finally:
        released.set()
    wait(app, lambda: not window.tasks)
    assert set(tree.items) == {root} and leaf not in tree.items
    assert pane.directory == root
    monkeypatch.setattr(online_ui, 'list_cloud', original)
    pane.refresh()
    wait(app, lambda: projects in tree.items and pane.model.entries)
    assert not pane.repair_loading.isVisible()


def test_cloud_tree_discards_a_late_branch_after_switching_to_a_local_tab(window, app, monkeypatch, cloud_tree_fixture):
    import threading
    from opencommander import online_ui

    root, projects, leaf, *_ = cloud_tree_fixture
    left = window.panes[0]
    local = left.directory
    left.tabs.open()
    left.navigate(root)
    model = left.cloud_tree
    wait(app, lambda: projects in model.items)
    listing = online_ui.list_cloud
    release, returned = threading.Event(), threading.Event()
    requests = []
    def delayed(main, profile, directory, cancel):
        if directory == projects:
            requests.append(cancel)
            assert release.wait(4)
            returned.set()
        return listing(main, profile, directory, cancel)
    monkeypatch.setattr(online_ui, 'list_cloud', delayed)
    try:
        left.tree.expand(model.items[projects].index())
        wait(app, lambda: bool(requests))
        left.tabs.bar.setCurrentIndex(0)
        assert left.directory == local and left.tree.model() is left.tree_model
        assert requests[0].is_set()
        release.set()
        wait(app, lambda: returned.is_set() and not window.tasks)
        assert not model.items and leaf not in model.items
        assert left.directory == local and left.tree.model() is left.tree_model
    finally:
        release.set()


@pytest.mark.parametrize('replaced', [False, True], ids=['copies', 'target-replaced'])
def test_cloud_tree_native_drag_expands_branch_and_copies_to_hovered_folder(window, app, monkeypatch,
                                                                          cloud_tree_fixture, replaced):
    from PySide6.QtGui import QDragEnterEvent
    from opencommander import cloud_trash, integrations
    from opencommander.transfer_store import probe_conflicts

    root, projects, leaf, _, listings, _ = cloud_tree_fixture
    leaf.mkdir(parents=True)
    left, right = window.panes
    left.navigate(root)
    model, view = left.cloud_tree, left.tree
    wait(app, lambda: projects in model.items)
    def rows(_scope, folder, _cancel, **_kwargs):
        directory = root / folder
        return published_provider_rows(directory) if directory == leaf else listings[directory]
    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    invoke = integrations.invoke
    def test_mount(action='list', request='', **options):
        if action == 'transfer-conflicts':
            return probe_conflicts(request['directory'], request['names'])
        return invoke(action, request, **options)
    monkeypatch.setattr(integrations, 'invoke', test_mount)

    source = right.directory / 'Quelle.txt'
    payload = b'Cloud tree drop fixture'
    source.write_bytes(payload)
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(source))])
    at_projects = view.visualRect(model.items[projects].index()).center()
    entered = QDragEnterEvent(at_projects, Qt.CopyAction, mime, Qt.LeftButton, Qt.ControlModifier)
    view.dragEnterEvent(entered)
    assert entered.isAccepted()
    wait(app, lambda: leaf in model.items)
    assert left.directory == root and model.path(view.currentIndex()) == root
    assert not window.engine.transfers.jobs() and not (leaf / source.name).exists()

    finished = QSignalSpy(window.operation_finished)
    if replaced:
        listings[projects][0]['ID'] = 'different-folder-at-the-same-path'
    at_leaf = view.visualRect(model.items[leaf].index()).center()
    dropped = QDropEvent(QPointF(at_leaf), Qt.CopyAction, mime, Qt.LeftButton, Qt.ControlModifier)
    view.dropEvent(dropped)
    assert dropped.isAccepted()
    if replaced:
        wait(app, lambda: not window.pending_transfer_checks and window.status.text() == cloud_trash.CHANGED)
        assert not window.engine.transfers.jobs() and finished.count() == 0
        assert not list(leaf.iterdir()) and source.read_bytes() == payload
        return
    wait(app, lambda: finished.count() == 1)
    assert finished.at(0)[0] is None
    assert (leaf / source.name).read_bytes() == source.read_bytes() == payload
    assert left.directory == root and model.path(view.currentIndex()) == root


@pytest.mark.parametrize('scenario', ['folder', 'background', 'provider_replaced', 'background_replaced',
                                     'row_refreshed', 'in_window_replaced'])
def test_cloud_file_list_drop_preserves_the_hovered_folder_identity(window, app, monkeypatch, cloud_tree_fixture, scenario):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QDragEnterEvent, QDragMoveEvent
    from opencommander import cloud_trash, integrations
    from opencommander.transfer_store import probe_conflicts

    root, projects, _, _, listings, _ = cloud_tree_fixture
    projects.mkdir()
    left, right = window.panes
    left.navigate(root)
    wait(app, lambda: projects in left.cloud_tree.items)
    background = scenario.startswith('background')
    if background:
        left.navigate(projects)
        wait(app, lambda: left.listed_location == left.location())
        point = QPoint(20, 140)
    else:
        point = left.table.visualRect(left.proxy.index(0, 0)).center()

    def rows(_scope, folder, _cancel, **_kwargs):
        directory = root / folder
        return published_provider_rows(projects) if directory == projects else listings[directory]

    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    invoke = integrations.invoke
    def test_mount(action='list', request='', **options):
        if action == 'transfer-conflicts':
            return probe_conflicts(request['directory'], request['names'])
        return invoke(action, request, **options)
    monkeypatch.setattr(integrations, 'invoke', test_mount)

    source = right.directory / 'Quelle.txt'
    payload = b'Copy to the indicated cloud folder'
    source.write_bytes(payload)
    if scenario == 'in_window_replaced':
        right.refresh()
        wait(app, lambda: right.proxy.rowCount() == 1)
        viewport, drag = begin_file_drag(window, app, pane=right)
        point = left.table.viewport().mapToGlobal(point)
        modifiers = Qt.AltModifier if sys.platform == 'linux' else Qt.NoModifier
        move_file_drag(viewport, point, app, modifiers)
        assert drag.target[3] == projects and drag.target[5] == ('oc_tree', str(projects))
        listings[root][0]['ID'] = 'new-folder-same-name'
        QTest.mouseRelease(viewport, Qt.LeftButton, modifiers, pos=viewport.mapFromGlobal(point))
        wait(app, lambda: not window.pending_transfer_checks and window.status.text() == cloud_trash.CHANGED)
        assert drag.finished and not list(projects.iterdir()) and not window.engine.history
        assert source.read_bytes() == payload
        return

    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(source))])
    entered = QDragEnterEvent(point, Qt.CopyAction, mime, Qt.LeftButton, Qt.ControlModifier)
    left.table.dragEnterEvent(entered)
    assert entered.isAccepted() and left.table.drop_hover.destination == (projects, ('oc_tree', str(projects)))
    if scenario in ('provider_replaced', 'background_replaced', 'row_refreshed'):
        listings[root][0]['ID'] = 'new-folder-same-name'
    if scenario == 'row_refreshed':
        left.refresh()
        wait(app, lambda: (target := left.table.drop_target(point)) and target[2] == ('oc_tree', 'new-folder-same-name'))
        left.table.dragMoveEvent(QDragMoveEvent(point, Qt.CopyAction, mime, Qt.LeftButton, Qt.ControlModifier))

    finished = QSignalSpy(window.operation_finished)
    dropped = QDropEvent(QPointF(point), Qt.CopyAction, mime, Qt.LeftButton, Qt.ControlModifier)
    left.table.dropEvent(dropped)
    assert dropped.isAccepted() == (scenario != 'row_refreshed')
    if scenario in ('folder', 'background'):
        wait(app, lambda: finished.count() == 1)
        assert finished.at(0)[0] is None and (projects / source.name).read_bytes() == payload
        window.undo()
        wait(app, lambda: finished.count() == 2)
        assert finished.at(1)[0] is None and not (projects / source.name).exists()
    else:
        wait(app, lambda: not window.pending_transfer_checks and window.status.text() == cloud_trash.CHANGED)
        assert not window.engine.history and not window.engine.transfers.jobs() and not list(projects.iterdir())
    assert source.read_bytes() == payload


def test_typed_path_opens_unicode_folder_file_url_and_archive_in_the_same_pane(window, app):
    import zipfile

    left, right = window.panes
    original = left.directory
    right_location = right.location()
    folder = original / 'Piñata 日本語 #1'
    folder.mkdir()
    archive = folder / 'Unterlagen.zip'
    with zipfile.ZipFile(archive, 'w') as stream:
        stream.writestr('Notiz.txt', 'kleiner Inhalt')
    left.table.setFocus()
    QTest.keyClick(left.table, Qt.Key_L, Qt.ControlModifier)
    assert left.path_edit.hasFocus()

    left.path_edit.setText(folder.as_uri())
    QTest.keyClick(left.path_edit, Qt.Key_Return)
    wait(app, lambda: left.listed_location == (folder, None, ''))
    assert left.path_edit.text() == str(folder) and right.location() == right_location
    left.path_edit.setText(str(archive))
    QTest.keyClick(left.path_edit, Qt.Key_Return)
    wait(app, lambda: left.listed_location == (folder, archive, ''))
    assert left.archive_tree.isVisible() and left.model.entries[0].name == 'Notiz.txt'
    left.travel(-1)
    wait(app, lambda: left.listed_location == (folder, None, ''))
    left.travel(-1)
    wait(app, lambda: left.listed_location == (original, None, ''))


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux symbolic links')
def test_unicode_folder_alias_preserves_navigation_and_independent_pane(window, app):
    from hashlib import sha256

    left, right = window.panes
    original = left.directory
    target = original / 'Ziel 日本語'
    child = target / 'Sous-dossier'
    child.mkdir(parents=True)
    visible, hidden = target / 'Öffentlich.txt', target / '.versteckt.txt'
    visible.write_bytes(b'Visible test data')
    hidden.write_bytes(b'Hidden test data')
    expected = {p: sha256(p.read_bytes()).hexdigest() for p in (visible, hidden)}
    alias = original / 'Ordnerverknüpfung 日本語'
    alias.symlink_to(target, target_is_directory=True)
    absent = original / 'Nicht vorhanden'
    absent.symlink_to(original / 'Unbenutzter Zielname', target_is_directory=True)
    marker = right.directory / 'QA control.txt'
    marker.write_bytes(b'Other pane')
    right.refresh()
    wait(app, lambda: any(e.name == marker.name for e in right.model.entries))
    row = next(row for row in range(right.proxy.rowCount()) if right.entry_at(right.proxy.index(row, 0)).name == marker.name)
    right.table.selectRow(row)
    other = right.location()
    window.activate(right)
    assert right.property('activePane') and not left.property('activePane')

    def enter(path):
        left.path_edit.setFocus()
        left.path_edit.setText(str(path))
        QTest.keyClick(left.path_edit, Qt.Key_Return)

    enter(alias)
    wait(app, lambda: left.listed_location == (alias, None, ''))
    assert left.path_edit.text() == str(alias)
    assert left.property('activePane') and not right.property('activePane')
    if not window.hidden:
        window.toggle_hidden()
    wait(app, lambda: {e.name for e in left.model.entries} == {child.name, visible.name, hidden.name})
    left.filter.setText('Öffentlich')
    assert left.proxy.rowCount() == 1
    assert left.entry_at(left.proxy.index(0, 0)).name == visible.name
    left.filter.clear()
    entry = next(e for e in left.model.entries if e.name == child.name)
    left.open_entry(entry)
    wait(app, lambda: left.listed_location == (alias / child.name, None, ''))
    left.up()
    wait(app, lambda: left.listed_location == (alias, None, ''))
    left.travel(-1)
    wait(app, lambda: left.listed_location == (alias / child.name, None, ''))
    left.travel(1)
    wait(app, lambda: left.listed_location == (alias, None, ''))
    state = left.navigation[:], left.nav_index
    enter(absent)
    wait(app, lambda: window.status.text() == window.tr_key('path_missing'))
    assert left.directory == alias and (left.navigation, left.nav_index) == state
    assert right.location() == other and [e.path for e in right.selected()] == [marker]
    assert marker.read_bytes() == b'Other pane'
    assert all(sha256(path.read_bytes()).hexdigest() == digest for path, digest in expected.items())


def test_rejected_typed_path_keeps_confirmed_location_selection_and_history(window, app, monkeypatch):
    from opencommander import desktop

    left = window.panes[0]
    directory = left.directory
    original = directory / 'Grüße.txt'
    left.table.setFocus()
    left.table.selectRow(0)
    before = left.navigation[:], left.nav_index
    for value, error in ((str(directory / 'missing'), 'missing'), (str(original), 'not_folder'),
                         ('relative/path', 'invalid'), (directory.as_uri() + '?bad=1', 'invalid')):
        left.path_edit.setText(value)
        left.navigate_text()
        wait(app, lambda: window.status.text() == window.tr_key('path_' + error))
        assert (left.navigation, left.nav_index) == before
        assert left.directory == directory and left.path_edit.text() == str(directory)
        assert [entry.path for entry in left.selected()] == [original]
        assert not left.stop_path_check.isVisible()

    monkeypatch.setattr(desktop, 'check_typed_path', lambda *args: 'denied')
    left.path_edit.setText(str(directory / 'access denied'))
    left.navigate_text()
    wait(app, lambda: window.status.text() == window.tr_key('path_denied'))
    assert left.directory == directory and (left.navigation, left.nav_index) == before


def test_typed_path_timeout_and_cancel_keep_the_pane_usable(window, app, monkeypatch):
    import sys
    from opencommander import desktop, platform_support

    left, right = window.panes
    before = left.location()
    slow = left.directory / 'slow'
    slow.mkdir()
    probe = desktop.check_typed_path
    monkeypatch.setattr(platform_support, 'helper_command', lambda _: [sys.executable, '-c', 'import time; time.sleep(5)'])
    monkeypatch.setattr(desktop, 'check_typed_path', lambda *args: probe(*args, timeout=0.2))
    left.path_edit.setText(str(slow))
    left.navigate_text()
    wait(app, lambda: window.status.text() == window.tr_key('path_timeout'))
    assert left.location() == before and not left.stop_path_check.isVisible()

    monkeypatch.setattr(desktop, 'check_typed_path', probe)
    left.path_edit.setText(str(slow))
    left.navigate_text()
    assert left.stop_path_check.isVisible()
    QTest.mouseClick(left.stop_path_check, Qt.LeftButton)
    wait(app, lambda: not window.tasks)
    assert window.status.text() == window.tr_key('path_cancelled') and left.location() == before

    left.path_edit.setFocus()
    left.path_edit.setText(str(slow))
    QTest.keyClick(left.path_edit, Qt.Key_Return)
    assert left.path_check is not None
    QTest.keyClick(left.path_edit, Qt.Key_Escape)
    wait(app, lambda: not window.tasks)
    assert left.path_check is None and left.location() == before
    right.table.setFocus()
    assert window.active is right


def test_typed_path_replacement_while_other_pane_filters(window, app, monkeypatch):
    import threading
    from opencommander import desktop

    left, right = window.panes
    delayed, local = (window.state_dir.parent / name for name in ('Delayed', 'Local'))
    for folder in (delayed, local):
        folder.mkdir()
        (folder / (folder.name + '.txt')).write_text(folder.name)
    side = right.directory
    for name in ('Alpha.txt', 'Beta.txt'):
        (side / name).write_text(name)
    right.refresh()
    wait(app, lambda: right.proxy.rowCount() == 2)
    entered, release, returned = threading.Event(), threading.Event(), threading.Event()
    probe = desktop.check_typed_path

    def delayed_result(path, archive, cancel):
        result = probe(path, archive, cancel)
        if path == delayed and not entered.is_set():
            assert result == 'directory'
            entered.set()
            assert release.wait(10)
            returned.set()
        return result

    def enter(folder):
        left.path_edit.setFocus()
        left.path_edit.setText(str(folder))
        QTest.keyClick(left.path_edit, Qt.Key_Return)

    def filtered():
        return (right.directory == side and right.filter.text() == 'Beta' and right.proxy.rowCount() == 1
                and right.entry_at(right.proxy.index(0, 0)).name == 'Beta.txt')

    monkeypatch.setattr(desktop, 'check_typed_path', delayed_result)
    try:
        enter(delayed)
        wait(app, entered.is_set)
        right.filter.setFocus()
        QTest.keyClicks(right.filter, 'Beta')
        wait(app, filtered)
        enter(local)
        wait(app, lambda: left.directory == local and [e.name for e in left.model.entries] == ['Local.txt'])
        assert not returned.is_set()
    finally:
        release.set()
    wait(app, lambda: returned.is_set() and not window.tasks)
    assert left.directory == local and left.path_edit.text() == str(local) and filtered()
    assert all(location[0] != delayed for location in left.navigation)
    enter(delayed)
    wait(app, lambda: left.directory == delayed and [e.name for e in left.model.entries] == ['Delayed.txt'])
    assert filtered()


def test_saved_slow_location_survives_startup_and_explicit_replacement(tmp_path, app, monkeypatch):
    import threading
    from opencommander import ui

    state, remote, side, local = (tmp_path / s for s in ('state', 'share', 'right', 'chosen'))
    for folder in (remote, side, local):
        folder.mkdir()
        (folder / 'marker.txt').write_text(folder.name)
    (side / 'other.txt').write_text('second')
    original = ui.listing
    remote_location = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: path == remote or remote_location(path))
    entered, release = threading.Event(), threading.Event()

    def listing(path, *args, **kwargs):
        if path != remote:
            return original(path, *args, **kwargs)
        rows = original(path, *args, **kwargs)
        if phase in ('offline', 'explicit'):
            entered.set()
            assert release.wait(10)
        if phase == 'offline':
            raise OSError('Test share offline')
        return rows

    monkeypatch.setattr(ui, 'listing', listing)
    for phase in ('seed', 'offline', 'reopen', 'explicit'):
        entered.clear()
        release.clear()
        args = (remote, side) if phase in ('seed', 'explicit') else ()
        main = MainWindow(state, *args)
        main.show()
        left, right = main.panes
        try:
            wait(app, lambda: right.directory == side and right.proxy.rowCount() == 2)
            if phase in ('seed', 'reopen'):
                wait(app, lambda: left.directory == remote and left.proxy.rowCount() == 1)
                assert left.model.entries[0].path == remote / 'marker.txt'
                if phase == 'reopen':
                    # The next launch must honour explicit arguments over different saved paths.
                    left.navigate(local)
                    right.navigate(local)
                    wait(app, lambda: all(pane.directory == local and pane.proxy.rowCount() == 1
                                          for pane in main.panes))
                    assert all(main.settings.value(f'pane{i}') == str(local) for i in (1, 2))
            else:
                wait(app, entered.is_set)
                right.filter.setFocus()
                QTest.keyClicks(right.filter, 'other')
                wait(app, lambda: right.proxy.rowCount() == 1)
                assert right.entry_at(right.proxy.index(0, 0)).name == 'other.txt'
                if phase == 'explicit':
                    left.navigate(local)
                    wait(app, lambda: left.directory == local and left.proxy.rowCount() == 1)
                release.set()
                wait(app, lambda: not main.tasks)
                assert right.directory == side and right.filter.text() == 'other'
                if phase == 'offline':
                    assert 'Test share offline' in left.message.text()
                else:
                    assert left.directory == local and left.model.entries[0].path == local / 'marker.txt'
        finally:
            release.set()
            main.close()
            wait(app, lambda: not main.isVisible())
            main.deleteLater()
            app.sendPostedEvents(None, QEvent.DeferredDelete)
            app.processEvents()


def test_late_typed_path_check_cannot_replace_a_newer_tab_location(window, app, monkeypatch):
    import threading
    from opencommander import desktop

    pane = window.panes[0]
    slow = pane.directory / 'slow'
    chosen = pane.directory / 'chosen'
    slow.mkdir()
    chosen.mkdir()
    entered, release = threading.Event(), threading.Event()
    requests = []
    def delayed(path, archive, cancel):
        requests.append((path, cancel))
        entered.set()
        assert release.wait(5)
        return 'directory'
    monkeypatch.setattr(desktop, 'check_typed_path', delayed)
    pane.path_edit.setText(str(slow))
    try:
        pane.navigate_text()
        wait(app, entered.is_set)
        pane.tabs.open()
        pane.navigate(chosen)
        wait(app, lambda: pane.listed_location == (chosen, None, ''))
        assert requests[0][0] == slow and requests[0][1].is_set()
    finally:
        release.set()
    wait(app, lambda: not window.tasks)
    assert pane.directory == chosen and pane.path_edit.text() == str(chosen)
    assert all(location[0] != slow for location in pane.navigation)


def test_typed_path_to_an_offline_saved_location_reuses_the_connection(window, app, monkeypatch):
    from opencommander.online_ui import mount_path

    pane = window.panes[0]
    profile = dict(id='oc_typed_drive', kind='drive', name='Test Drive')
    window.online_profiles = [profile]
    directory = mount_path(window.state_dir, profile['id']) / 'Testdaten'
    requests = []
    monkeypatch.setattr(window, 'open_online_profile', lambda profile, **request: requests.append((profile, request)))
    pane.path_edit.setText(str(directory))
    pane.navigate_text()
    wait(app, lambda: bool(requests))
    assert requests == [(profile, {'pane': pane, 'saved_path': directory})]
    assert pane.directory == directory and not pane.model.entries


def test_keyboard_opens_transfer_queue_and_server_address(window, app, monkeypatch):
    from opencommander import integrations

    monkeypatch.setattr(integrations, 'invoke', lambda *args: [])
    pane = window.panes[1]
    pane.table.setFocus()
    assert window.transfer_area.isHidden()
    QTest.keyClick(pane.table, Qt.Key_T, Qt.ControlModifier | Qt.ShiftModifier)
    queue = window.transfers
    assert queue.isVisible() and queue.empty.isVisible()
    assert queue.toggle.hasFocus() and pane.tabs.bar.count() == 1
    QTest.keyClick(queue.toggle, Qt.Key_Escape)
    assert window.transfer_area.isHidden() and pane.table.hasFocus()

    QTest.keyClick(pane.table, Qt.Key_K, Qt.ControlModifier)
    dialog = window.connections_dialog
    wait(app, dialog.address.hasFocus)
    QTest.keyClicks(dialog.address, 'nas.example.org')
    assert window.active is pane and dialog.address.text() == 'nas.example.org'
    dialog.close()


@pytest.mark.parametrize('language,dark', [('de', False), ('en', True)])
def test_compact_main_window_keeps_toolbar_and_transfer_controls_reachable(window, app, monkeypatch, language, dark):
    from PySide6.QtCore import QPoint
    from PySide6.QtWidgets import QAbstractButton
    from opencommander import integrations

    monkeypatch.setattr(integrations, 'invoke', lambda *args: [])
    window.change_language(language)
    if window.dark != dark:
        window.toggle_theme()
    # Approximate 1366×768 at 200% without changing the host display.
    window.resize(683, 384)
    wait(app, lambda: window.width() == 683 and window.height() == 384)
    scroll = window.main_scroll
    viewport = scroll.viewport()
    buttons = [control for control in window.toolbar.findChildren(QAbstractButton, options=Qt.FindDirectChildrenOnly)
               if control.isVisible()]
    assert [control.property('actionKind') for control in buttons[:-1]] == [
        'rename', 'new_folder', 'trash', 'zip', 'preview', 'undo', 'history', 'search', 'tools']
    assert len({control.y() // 20 for control in buttons}) >= 2
    if sys.platform == 'linux':
        # The active file list is initially in view. Navigate back to the header.
        window.activateWindow()
        wait(app, window.active.table.hasFocus)
        for _ in range(60):
            if window.help_button.hasFocus():
                break
            QTest.keyClick(app.focusWidget(), Qt.Key_Backtab, Qt.ShiftModifier)
            app.processEvents()
        assert window.help_button.hasFocus()
    for control in (*buttons, window.help_button, window.location_settings_button,
                    window.transfer_button, window.connections_button):
        top_left = control.mapTo(viewport, QPoint())
        assert viewport.rect().contains(control.rect().translated(top_left))

    pane = window.panes[1]
    pane.table.setFocus()
    QTest.mouseClick(window.connections_button, Qt.LeftButton)
    dialog = window.connections_dialog
    wait(app, lambda: dialog.isVisible() and not dialog.pending)
    assert window.active is pane
    dialog.resize(620, 330)
    assert not dialog.server_scroll.isVisible()
    dialog.server_toggle.click()
    dialog.address.setText('nas.example.org/Public')
    if os.name != 'nt':
        dialog.smb_login.setChecked(True)
        app.processEvents()
        form_view = dialog.server_scroll.viewport()
        form_bar = dialog.server_scroll.verticalScrollBar()
        assert form_bar.maximum() > 0
        form_bar.setValue(form_bar.maximum())
        password_origin = dialog.smb_password.mapTo(form_view, QPoint())
        assert form_view.rect().contains(dialog.smb_password.rect().translated(password_origin))
    dialog.close()
    window.activateWindow()
    wait(app, window.isActiveWindow)
    scroll.verticalScrollBar().setValue(0)

    QTest.mouseClick(window.transfer_button, Qt.LeftButton)
    queue = window.transfers
    wait(app, lambda: queue.toggle.hasFocus() and queue.empty.isVisible())
    # The queue schedules its header reveal after the outer scrollbar range changes.
    wait(app, lambda: viewport.rect().contains(
        queue.toggle.rect().translated(queue.toggle.mapTo(viewport, QPoint()))))
    assert scroll.verticalScrollBar().value() > 0
    QTest.keyClick(queue.toggle, Qt.Key_Escape)
    assert window.transfer_area.isHidden() and pane.table.hasFocus()
    assert pane.directory.name == 'right'


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux compact desktop')
def test_compact_window_reveals_file_list_after_keyboard_focus(window, app):
    from PySide6.QtCore import QPoint

    window.change_language('en')
    window.resize(683, 384)
    window.activateWindow()
    left, right = window.panes
    wait(app, left.table.hasFocus)
    scroll = window.main_scroll
    viewport = scroll.viewport()

    def visible(table):
        area = table.viewport()
        return viewport.rect().contains(area.rect().translated(area.mapTo(viewport, QPoint())))

    for pane, other in ((left, right), (right, left)):
        scroll.verticalScrollBar().setValue(0)
        assert not visible(other.table)
        QTest.keyClick(pane.table, Qt.Key_Tab)
        wait(app, lambda: other.table.hasFocus() and visible(other.table))
    QTest.keyClick(left.table, Qt.Key_T, Qt.ControlModifier | Qt.ShiftModifier)
    wait(app, window.transfers.toggle.hasFocus)
    QTest.keyClick(window.transfers.toggle, Qt.Key_Escape)
    wait(app, lambda: left.table.hasFocus() and visible(left.table))


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux initial pane focus')
def test_initial_focus_allows_keyboard_selection_and_tab(window, app):
    left, right = window.panes
    assert window.focusWidget() is left.table
    window.activateWindow()
    wait(app, left.table.hasFocus)
    QTest.keyClick(app.focusWidget(), Qt.Key_A, Qt.ControlModifier)
    assert [entry.name for entry in left.selected()] == ['Grüße.txt']
    QTest.keyClick(app.focusWidget(), Qt.Key_Tab)
    assert right.table.hasFocus() and window.active is right


def test_keyboard_navigation_and_tab_shortcuts_target_active_pane(window, app, monkeypatch):
    from opencommander import ui

    left, right = window.panes
    left_root = left.directory
    folder = right.directory
    child, downloads = folder / 'Unterordner', folder.parent / 'Downloads'
    child.mkdir()
    downloads.mkdir()
    monkeypatch.setattr(ui.QStandardPaths, 'writableLocation', lambda _: str(downloads))
    right.refresh()
    wait(app, lambda: right.proxy.rowCount() == 1)
    right.table.setFocus()
    right.table.selectRow(0)
    QTest.keyClick(right.table, Qt.Key_Down, Qt.ControlModifier)
    assert right.directory == child and left.directory == left_root
    QTest.keyClick(right.table, Qt.Key_Up, Qt.ControlModifier)
    assert right.directory == folder

    QTest.keyClick(right.table, Qt.Key_BracketLeft, Qt.ControlModifier)
    assert right.directory == child
    QTest.keyClick(right.table, Qt.Key_BracketRight, Qt.ControlModifier)
    assert right.directory == folder
    QTest.keyClick(right.table, Qt.Key_T, Qt.ControlModifier)
    QTest.keyClick(right.table, Qt.Key_L, Qt.ControlModifier | Qt.AltModifier)
    assert right.directory == downloads
    QTest.keyClick(right.table, Qt.Key_BracketLeft, Qt.ControlModifier | Qt.ShiftModifier)
    assert right.directory == folder
    QTest.keyClick(right.table, Qt.Key_BracketRight, Qt.ControlModifier | Qt.ShiftModifier)
    assert right.directory == downloads and left.directory == left_root


@pytest.mark.skipif(os.name == 'nt', reason='Linux GVFS SMB credentials')
def test_connections_smb_password_retry_browse_and_open_in_the_same_pane(window, app, monkeypatch):
    from opencommander import integrations
    from PySide6.QtWidgets import QLineEdit

    share = window.state_dir.parent / 'smb-fixture'
    share.mkdir()
    (share / 'probe.txt').write_bytes(b'fixture on SMB')
    calls = []

    def invoke(action='list', identifier='', *, credentials=None):
        if action == 'list':
            return []
        calls.append((action, identifier, credentials))
        if credentials and credentials['password'] == 'wrong fixture':
            raise RuntimeError('SMB-Anmeldung abgelehnt.')
        if action == 'browse-shares':
            return ['Public', 'Other']
        return dict(path=str(share), mounts=[])

    monkeypatch.setattr(integrations, 'invoke', invoke)
    selected = window.panes[1]
    selected.table.setFocus()
    QTest.keyClick(selected.table, Qt.Key_K, Qt.ControlModifier)
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    dialog.address.setText('nas.example.org')
    dialog.smb_login.setChecked(True)
    dialog.smb_user.setText('alice')
    dialog.smb_password.setText('discard when host changes')
    dialog.address.setText('192.168.0.22')
    assert not dialog.smb_password.text() and dialog.smb_password.echoMode() == QLineEdit.Password

    dialog.smb_domain.setText('WORKGROUP')
    assert dialog.smb_store_secret.isChecked()
    dialog.smb_password.setText('wrong fixture')
    dialog.connect_button.click()
    wait(app, lambda: not dialog.pending)
    assert 'Anmeldung abgelehnt' in dialog.status.text() and not dialog.shares.isVisible()
    dialog.smb_password.setText('valid fixture')
    dialog.connect_button.click()
    wait(app, lambda: not dialog.pending and dialog.shares.count() == 2)
    dialog.shares.setCurrentIndex(0)
    dialog.connect_button.click()
    wait(app, lambda: not dialog.pending and selected.directory == share)
    assert calls[-1] == ('connect-location', 'smb://192.168.0.22/Public',
                         dict(username='alice', domain='WORKGROUP', password='valid fixture', remember=True))
    assert 'valid fixture' not in str(window.settings.value('locations'))
    assert any(row['path'] == 'smb://192.168.0.22/Public' for row in window.location_preferences)
    assert not dialog.smb_password.text()
    assert (share / 'probe.txt').read_bytes() == b'fixture on SMB'
    assert window.location_preferences[0]['smb_account'] == dict(username='alice', domain='WORKGROUP')
    window.open_saved_smb('smb://192.168.0.22/Public')
    wait(app, lambda: not window.opening_network_location)
    assert calls[-1] == ('connect-location', 'smb://WORKGROUP;alice@192.168.0.22/Public', None)


def test_edit_smb_preserves_account_only_for_an_equivalent_or_confirmed_address(window, monkeypatch):
    from PySide6.QtWidgets import QInputDialog, QMessageBox

    original = 'smb://qa.invalid/Public'
    account = dict(username='test-user', domain='QA')
    window.remember_smb(original, account=account)
    window.location_settings()
    dialog = window.location_settings_dialog
    assert dialog.select_path(original)
    dialog.table.item(dialog.table.currentRow(), 1).setText('QA share')

    address = 'smb://QA.invalid:445/public'
    monkeypatch.setattr(QInputDialog, 'getText', lambda *args, **kwargs: (address, True))
    dialog.smb_edit_button.click()
    saved, = window.saved_smb_locations()
    assert saved['path'] == 'smb://qa.invalid/public'
    assert saved['name'] == 'QA share'
    assert saved['smb_account'] == account

    address = 'smb://qa-alias.invalid/public'
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Cancel)
    dialog.smb_edit_button.click()
    assert window.saved_smb_locations() == [saved]

    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)
    dialog.smb_edit_button.click()
    saved, = window.saved_smb_locations()
    assert saved['path'] == address
    assert saved['smb_account'] == account

    address = 'smb://qa.invalid/other'
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.No)
    dialog.smb_edit_button.click()
    saved, = window.saved_smb_locations()
    assert saved['path'] == address
    assert saved['name'] == 'QA share'
    assert 'smb_account' not in saved
    dialog.close()


@pytest.mark.skipif(os.name == 'nt', reason='Linux GVFS SMB credentials')
@pytest.mark.parametrize('result', ['authenticated', 'reused', 'failed'])
def test_reconnecting_saved_smb_updates_only_a_confirmed_account(window, app, monkeypatch, result):
    from opencommander import integrations

    uri = 'smb://qa.invalid/Public'
    alias = 'smb://QA.invalid:445/public'
    share = window.state_dir.parent / 'smb-account-fixture'
    share.mkdir()
    previous = dict(username='alice', domain='QA')
    current = dict(username='bob', domain='QA')
    credentials = dict(current, password='synthetic test password', remember=True)
    window.remember_smb(uri, account=previous)
    window.remember_smb('smb://qa.invalid/Other')
    saved = dict(window.saved_smb_locations()[0], name='Custom share label')
    window.save_location_preferences([saved, window.saved_smb_locations()[1]])
    calls = []

    def invoke(action='list', identifier='', *, credentials=None):
        if action == 'list':
            return []
        calls.append(identifier)
        if credentials and result == 'failed':
            raise RuntimeError('Synthetic login rejection')
        return dict(path=str(share), mounts=[], existing_smb_login=bool(credentials and result == 'reused'))

    monkeypatch.setattr(integrations, 'invoke', invoke)
    assert window.open_gvfs_location(alias, remember=True, credentials=credentials)
    wait(app, lambda: not window.opening_network_location)
    expected = current if result == 'authenticated' else previous
    assert len(window.saved_smb_locations()) == 2
    assert window.saved_smb_locations()[0] == dict(saved, smb_account=expected)
    assert credentials['password'] not in window.settings.value('locations')

    window.open_saved_smb(uri)
    wait(app, lambda: not window.opening_network_location)
    assert calls == [alias, f'smb://QA;{expected["username"]}@qa.invalid/Public']


@pytest.mark.skipif(os.name == 'nt', reason='Linux OpenSSH SCP download')
def test_connections_dispatches_scp_to_the_local_copy_queue(window, app, monkeypatch):
    from PySide6.QtWidgets import QFileDialog
    from opencommander import scp_transfer

    folder = window.state_dir.parent / 'scp-target'
    folder.mkdir()
    calls = []
    monkeypatch.setattr(QFileDialog, 'getExistingDirectory', lambda *_: str(folder))
    monkeypatch.setattr(scp_transfer, 'download', lambda engine, source, target: calls.append((source.path.name, target)))
    window.connect_to_server()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    dialog.protocol.setCurrentIndex(dialog.protocol.findData('scp'))
    dialog.address.setText('scp://qa@127.0.0.1/data/QA%20File.txt')
    dialog.connect_button.click()
    wait(app, lambda: not dialog.pending and bool(calls))
    assert calls == [('QA File.txt', folder)]
    assert not window.saved_smb_locations()
    dialog.close()


@pytest.mark.skipif(os.name == 'nt', reason='Linux OpenSSH SCP upload')
def test_connections_scp_upload_requires_explicit_confirmation(window, app, monkeypatch):
    from PySide6.QtWidgets import QFileDialog, QMessageBox
    from opencommander import scp_transfer

    source = window.state_dir.parent / 'scp-source.txt'
    source.write_bytes(b'synthetic data')
    choice = [QMessageBox.No]
    calls = []
    confirmed = []

    def question(_parent, _title, message, _buttons, default):
        assert default == QMessageBox.No
        confirmed.append(message)
        return choice[0]

    monkeypatch.setattr(QFileDialog, 'getOpenFileName', lambda *_: (str(source), ''))
    monkeypatch.setattr(QMessageBox, 'question', question)
    monkeypatch.setattr(scp_transfer, 'upload', lambda engine, path, destination: calls.append((path, destination.uri)))
    window.connect_to_server()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    dialog.protocol.setCurrentIndex(dialog.protocol.findData('scp'))
    dialog.address.setText('scp://qa@127.0.0.1/data/Output.txt')
    assert dialog.scp_upload_button.isVisible()
    dialog.scp_upload_button.click()
    assert not calls and not dialog.pending
    choice[0] = QMessageBox.Yes
    dialog.scp_upload_button.click()
    wait(app, lambda: not dialog.pending and bool(calls))
    expected = 'scp://qa@127.0.0.1:22/data/Output.txt'
    assert calls == [(source, expected)]
    assert len(confirmed) == 2 and all(expected in message for message in confirmed)
    dialog.close()


def test_connections_refresh_discards_older_background_mount_list(window, app, monkeypatch):
    from threading import Event
    from opencommander import integrations
    from opencommander.connections_ui import ConnectionsDialog

    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    started, release = Event(), Event()
    mount = window.state_dir.parent / 'Mounted share'
    mount.mkdir()
    record = dict(id='smb://nas.example.org/Public', name='Public', path=str(mount),
                  mounted=True, kind='Network', eject=False, unmount=True)

    def invoke(*_):
        if not started.is_set():
            started.set()
            assert release.wait(10)
            return []
        return [record]

    monkeypatch.setattr(integrations, 'invoke', invoke)
    window.scan_integrations()
    try:
        wait(app, started.is_set)
        dialog = ConnectionsDialog(window)
        wait(app, lambda: not dialog.pending and window.integration_locations == [record])
        release.set()
        wait(app, lambda: not window.integration_scanning)
        assert window.integration_locations == [record]
    finally:
        release.set()


def test_connections_keyboard_filter_tracks_refresh_and_opens_the_visible_match(window, app, monkeypatch):
    from opencommander import integrations

    directory = window.state_dir.parent / 'network fixture'
    directory.mkdir()
    unrelated = dict(id='usb-fixture', name='Alpha USB', path=None, mounted=False,
                     kind='Drive', eject=False, unmount=False)
    remote = dict(id='smb://nas.example.org/Public', name='Beta Public', path=str(directory), mounted=True,
                  kind='Network fixture', eject=False, unmount=True)
    monkeypatch.setattr(integrations, 'invoke', lambda *args: [unrelated, remote])
    window.active.table.setFocus()
    QTest.keyClick(window.active.table, Qt.Key_K, Qt.ControlModifier)
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending and dialog.address.hasFocus())
    QTest.keyClick(dialog.address, Qt.Key_F, Qt.ControlModifier)
    assert dialog.search.hasFocus()
    QTest.keyClicks(dialog.search, 'not present')
    assert dialog.selected() is None and not dialog.open_button.isEnabled()
    dialog.search.clear()
    QTest.keyClicks(dialog.search, 'BETA fixture')
    assert dialog.items.item(0).isHidden() and dialog.selected()['id'] == remote['id']

    dialog.populate([unrelated, dict(remote, name='Beta updated Public')])
    assert dialog.selected()['name'] == 'Beta updated Public'
    QTest.keyClick(dialog.search, Qt.Key_Return)
    assert dialog.items.hasFocus()
    QTest.keyClick(dialog.items, Qt.Key_Return)
    wait(app, lambda: window.active.directory == directory)


def test_all_five_setup_rows_start_matching_provider(window, app, monkeypatch):
    from opencommander import integrations, online_ui
    wait(app, lambda: not window.integration_scanning)
    monkeypatch.setattr(integrations, 'invoke', lambda *_: [])
    opened = []
    monkeypatch.setattr(online_ui.OnlineDialog, 'next', lambda dialog: opened.append(dialog.provider.currentData()))
    window.connections()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    for name, kind in [('Dropbox', 'dropbox'), ('Google Drive', 'drive'), ('pCloud', 'pcloud'),
                       ('OneDrive', 'onedrive'), ('iCloud', 'iclouddrive')]:
        dialog.search.setText(name)
        assert dialog.selected()['id'] == 'setup:' + kind
        dialog.open_button.click()
        assert opened == [kind]
        opened.clear()
        window.online_dialog.close()
    dialog.close()


@pytest.mark.parametrize('language,dark', [('de', False), ('en', True)])
def test_connections_group_cloud_folders_devices_and_servers(window, app, monkeypatch, language, dark):
    from PySide6.QtWidgets import QPushButton
    from opencommander import connections_ui, integrations, online_ui, ui

    window.change_language(language)
    if window.dark != dark:
        window.toggle_theme()
    synced = window.state_dir.parent / 'Dropbox'
    synced.mkdir()
    wait(app, lambda: not window.integration_scanning)
    monkeypatch.setattr(ui, 'cloud_locations', lambda: [synced])
    window.local_cloud_places = [synced]
    drive = dict(id='oc_group_drive', kind='drive', name='Project Drive')
    window.online_profiles = [drive]
    records = [
        dict(id='smb://nas.example.org/Public', name='Public', kind='Network', path='/fixture/share', mounted=True),
        dict(id='usb-unmounted', name='Spare USB', kind='USB', path=None, mounted=False),
        dict(id='afc://fixture/', name='iPhone', kind='Apple mobile device', path=None, mounted=False),
        dict(id='file:///fixture/drive', name='Media', kind='Drive', path='/fixture/drive', mounted=True),
        dict(id='dropbox://fixture/', name='Dropbox local', kind='Cloud', path=str(synced), mounted=True),
    ]
    for row in records:
        row.update(eject=False, unmount=False)
    opened = []
    monkeypatch.setattr(integrations, 'invoke', lambda *_: records)
    monkeypatch.setattr(connections_ui, 'check_cloud', lambda *_: 'active')
    monkeypatch.setattr(online_ui.OnlineDialog, 'next', lambda dialog: opened.append(dialog.provider.currentData()))
    window.connections()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending and dialog.cloud_states.get(drive['id']) == 'active')
    assert not dialog.server_scroll.isVisible()
    rows = connection_rows(dialog, include_setup=True)
    sections = {item.data(connections_ui.GROUP_ROLE): item for index in range(dialog.items.count())
                if (item := dialog.items.item(index)).data(Qt.UserRole) is None}
    assert list(sections) == ['setup', 'online', 'synced', 'devices', 'volumes', 'unmounted', 'servers']
    assert all(not (item.flags() & Qt.ItemIsSelectable) for item in sections.values())
    assert set(rows) == {drive['id'], 'setup:onedrive', 'setup:iclouddrive', 'setup:dropbox', 'setup:pcloud', *(row['id'] for row in records)}
    assert sum(item.data(Qt.UserRole)['path'] == str(synced) for item in rows.values()) == 1

    dialog.search.setText('icloud')
    assert [key for key, item in sections.items() if not item.isHidden()] == ['setup']
    assert dialog.selected()['id'] == 'setup:iclouddrive'
    dialog.open_button.click()
    assert opened == ['iclouddrive']
    window.online_dialog.close()

    dialog.search.clear()
    dialog.items.setCurrentItem(rows[drive['id']])
    dialog.items.setFocus()
    QTest.keyClick(dialog.items, Qt.Key_Down)
    assert dialog.selected()['id'] == 'dropbox://fixture/'

    add = dialog.findChild(QPushButton, 'addConnection')
    server = next(action for action in add.menu().actions() if action.text() in
                  ('Mit Server verbinden …', 'Connect to Server …'))
    server.trigger()
    assert dialog.server_scroll.isVisible() and dialog.address.hasFocus()
    QTest.keyClick(dialog.address, Qt.Key_Escape)
    assert dialog.isVisible() and not dialog.server_scroll.isVisible()
    dialog.close()


@pytest.mark.parametrize('remaining_match', [False, True])
def test_location_refresh_keeps_filter_when_selected_name_stops_matching(window, app, remaining_match):
    from opencommander.location_settings import LocationSettingsDialog

    first, second = (window.state_dir.parent / part for part in ('first', 'second'))
    first.mkdir()
    second.mkdir()
    dialog = LocationSettingsDialog(window, [('Team One', first), ('Other', second)])
    dialog.show()
    dialog.activateWindow()
    wait(app, dialog.isActiveWindow)
    dialog.table.setFocus()
    QTest.keyClick(dialog.table, Qt.Key_F, Qt.ControlModifier)
    QTest.keyClicks(dialog.search, 'team')
    assert dialog.selected_row() == 0
    dialog.reload_locations([('Offline', first), ('Team Two' if remaining_match else 'Other', second)])
    assert dialog.search.hasFocus() and dialog.search.text() == 'team'
    assert dialog.table.isRowHidden(0)
    assert dialog.selected_row() == (1 if remaining_match else -1)
    QTest.keyClick(dialog.search, Qt.Key_Return)
    QTest.keyClick(dialog.table, Qt.Key_Space)
    assert [row['enabled'] for row in dialog.rows] == [True, not remaining_match]
    # Explicitly opening a hidden shortcut still reveals it.
    assert dialog.select_path(str(first)) and not dialog.search.text()
    assert dialog.selected_row() == 0
    dialog.close()


def test_location_settings_keyboard_filter_and_delete_only_remove_selected_shortcut(window, app):
    from opencommander.location_settings import LocationSettingsDialog

    root = window.state_dir.parent
    first, second = root / 'Alpha', root / 'Beta'
    first.mkdir()
    second.mkdir()
    marker = second / 'contents.txt'
    marker.write_bytes(b'file in a bookmarked folder')
    window.location_preferences = [dict(path=str(path), name=f'{path.name} bookmark', enabled=True, custom=True)
                                   for path in (first, second)]
    dialog = LocationSettingsDialog(window, [])
    dialog.show()
    dialog.activateWindow()
    wait(app, dialog.isActiveWindow)
    dialog.table.setFocus()
    QTest.keyClick(dialog.table, Qt.Key_F, Qt.ControlModifier)
    assert dialog.search.hasFocus()
    QTest.keyClicks(dialog.search, 'beta bookmark')
    assert dialog.table.isRowHidden(0) and dialog.selected_row() == 1
    QTest.keyClick(dialog.search, Qt.Key_Return)
    assert dialog.table.hasFocus()
    QTest.keyClick(dialog.table, Qt.Key_Space)
    assert not window.location_preferences[1]['enabled']
    QTest.keyClick(dialog.table, Qt.Key_Delete)
    assert [row['path'] for row in window.location_preferences] == [str(first)]
    assert marker.read_bytes() == b'file in a bookmarked folder'

    dialog.search.setFocus()
    QTest.keyClick(dialog.search, Qt.Key_Escape)
    assert dialog.isVisible() and dialog.table.hasFocus() and not dialog.search.text()
    assert not dialog.table.isRowHidden(0)
    dialog.close()


def test_locations_settings_order_is_shared_with_toolbar_and_reopened_profile(window, app):
    from opencommander.ui import MainWindow

    root = window.state_dir.parent
    first, hidden, last = (root / name for name in ('Alpha', 'Beta', 'Gamma'))
    for path in (first, hidden, last):
        path.mkdir()
        (path / 'proof.txt').write_bytes(path.name.encode())
    paths = [str(path) for path in (first, hidden, last)]
    window.save_location_preferences([dict(path=str(path), name=path.name, enabled=path != hidden, custom=True)
                                      for path in (first, hidden, last)])
    window.place_order = ['trash', window.place_key(first), 'device:temporarily-unavailable',
                          window.place_key(hidden), window.place_key(last)]
    window.update_places()
    window.location_settings()
    dialog = window.location_settings_dialog
    wait(app, dialog.isActiveWindow)

    def rows(settings):
        return [row['path'] for row in settings.rows if row['path'] in paths]

    def buttons(main):
        return [button.text() for button in main.place_buttons if button.text() in {'Alpha', 'Beta', 'Gamma'}]

    assert rows(dialog) == paths and buttons(window) == ['Alpha', 'Gamma']
    assert window.place_buttons[0].place_key == 'trash'
    assert dialog.select_path(str(hidden))
    dialog.table.setFocus()
    QTest.keyClick(dialog.table, Qt.Key_Up, Qt.AltModifier)
    assert rows(dialog) == [str(hidden), str(first), str(last)]
    assert dialog.rows[dialog.selected_row()]['path'] == str(hidden) and dialog.table.hasFocus()
    assert buttons(window) == ['Alpha', 'Gamma']
    assert window.place_order[2] == 'device:temporarily-unavailable'
    QTest.keyClick(dialog.table, Qt.Key_Space)
    assert buttons(window) == ['Beta', 'Alpha', 'Gamma']
    window.reorder_place(window.place_key(last), window.place_key(hidden))
    assert rows(dialog) == [str(last), str(hidden), str(first)]
    assert buttons(window) == ['Gamma', 'Beta', 'Alpha']
    assert window.place_buttons[0].place_key == 'trash'
    assert 'device:temporarily-unavailable' in window.place_order
    assert all((path / 'proof.txt').read_bytes() == path.name.encode() for path in (first, hidden, last))
    dialog.close()
    left, right = [pane.directory for pane in window.panes]
    window.close()
    wait(app, lambda: not window.isVisible())

    reopened = MainWindow(window.state_dir, left, right)
    reopened.show()
    try:
        reopened.location_settings()
        assert rows(reopened.location_settings_dialog) == [str(last), str(hidden), str(first)]
        assert buttons(reopened) == ['Gamma', 'Beta', 'Alpha']
        assert 'device:temporarily-unavailable' in reopened.place_order
    finally:
        reopened.location_settings_dialog.close()
        reopened.close()
        wait(app, lambda: not reopened.isVisible())
        reopened.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)


def test_location_settings_drag_is_internal_and_filter_disables_reordering(window, app, monkeypatch):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QDragEnterEvent, QDragMoveEvent
    from opencommander import location_settings

    root = window.state_dir.parent
    locations = [(f'{name} place', root / name) for name in ('Alpha', 'Beta', 'Gamma')]
    window.save_location_preferences([dict(path=str(path), name=name, enabled=True, custom=True) for name, path in locations])
    window.location_settings()
    dialog = window.location_settings_dialog
    table = dialog.table
    wait(app, dialog.isActiveWindow)
    dialog.resize(560, 384)
    app.processEvents()
    assert table.viewport().height() >= 3 * table.rowHeight(0)
    first, last = (str(locations[index][1]) for index in (0, 2))
    discovered = root / 'Mounted test drive'
    discovered.mkdir()
    assert dialog.select_path(last)

    class Enter(QDragEnterEvent):
        def source(self):
            return table

    class Move(QDragMoveEvent):
        def source(self):
            return table

    class Drop(QDropEvent):
        def source(self):
            return table

    def point_at(path):
        row = next(i for i, entry in enumerate(dialog.rows) if entry['path'] == path)
        item = table.item(row, 1)
        table.scrollToItem(item)
        return table.visualItemRect(item).topLeft() + QPoint(15, 3)

    def drop_at(point, mime):
        return Drop(QPointF(point), Qt.MoveAction, mime, Qt.LeftButton, Qt.NoModifier)

    class OrderDrag:
        def __init__(self, source):
            assert source is table

        def setMimeData(self, mime):
            assert mime.hasFormat(location_settings.PLACE_MIME) and not mime.hasUrls()
            self.mime = mime

        def setPixmap(self, preview):
            assert not preview.isNull()

        def exec(self, action):
            assert action == Qt.MoveAction
            window.integration_locations.append(dict(id='settings-order-test-drive', path=str(discovered),
                                                     kind='Drive', mounted=True, name=discovered.name))
            window.update_places()
            assert any(row['path'] == str(discovered) for row in dialog.rows)
            point = point_at(first)
            enter = Enter(point, action, self.mime, Qt.LeftButton, Qt.NoModifier)
            table.dragEnterEvent(enter)
            assert enter.isAccepted()
            move = Move(point, action, self.mime, Qt.LeftButton, Qt.NoModifier)
            table.dragMoveEvent(move)
            assert move.isAccepted() and table.marker.isVisible()
            drop = drop_at(point, self.mime)
            table.dropEvent(drop)
            assert drop.isAccepted() and not table.marker.isVisible()
            return action

    monkeypatch.setattr(location_settings, 'QDrag', OrderDrag)
    point = point_at(last)
    QTest.mousePress(table.viewport(), Qt.LeftButton, pos=point)
    QTest.mouseMove(table.viewport(), point + QPoint(QApplication.startDragDistance() + 6, 3))
    QTest.mouseRelease(table.viewport(), Qt.LeftButton, pos=point)
    assert [row['path'] for row in dialog.rows if row['name'].endswith(' place')][0] == last
    assert table.drag_path is None and dialog.rows[dialog.selected_row()]['path'] == last
    assert [button.text() for button in window.place_buttons if button.text().endswith(' place')][0] == 'Gamma place'
    assert window.place_buttons[0].place_key == 'trash'
    assert not window.busy
    saved = list(window.place_order)
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(first)])
    drop = drop_at(point_at(first), mime)
    table.dropEvent(drop)
    assert not drop.isAccepted() and window.place_order == saved and not window.busy

    dialog.search.setText('Gamma place')
    table.setFocus()
    assert not table.dragEnabled()
    QTest.keyClick(table, Qt.Key_Down, Qt.AltModifier)
    table.startDrag(Qt.MoveAction)
    assert window.place_order == saved
    dialog.close()


def test_system_language_setting_follows_desktop_locale_after_restart(window, app, monkeypatch):
    monkeypatch.delenv('LC_ALL', raising=False)
    monkeypatch.setenv('LC_MESSAGES', 'de_CH.UTF-8')
    monkeypatch.setenv('LANG', 'en_US.UTF-8')
    window.change_language('en')
    window.location_settings()
    dialog = window.location_settings_dialog
    assert dialog.language_combo.currentData() == 'en'
    dialog.language_combo.setCurrentIndex(dialog.language_combo.findData(''))
    assert window.language == 'de' and window.actions['copy'].text() == 'Kopieren'
    assert dialog.language_combo.currentText() == 'Systemsprache' and window.settings.value('language') == ''
    dialog.close()
    left, right = [pane.directory for pane in window.panes]
    window.close()
    wait(app, lambda: not window.isVisible())

    # Follow the new desktop locale and retain the system choice.
    monkeypatch.setenv('LC_ALL', 'fr_CH.UTF-8')
    reopened = MainWindow(window.state_dir, left, right)
    reopened.show()
    try:
        reopened.location_settings()
        assert reopened.language == 'fr' and reopened.actions['copy'].text() == 'Copier'
        assert reopened.location_settings_dialog.language_combo.currentData() == ''
    finally:
        reopened.location_settings_dialog.close()
        reopened.close()
        wait(app, lambda: not reopened.isVisible())
        reopened.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)


def test_desktop_language_choices_retranslate_visible_settings_and_file_controls(window, app):
    from opencommander.i18n import desktop_locales

    window.location_settings()
    settings = window.location_settings_dialog
    catalog = desktop_locales()
    expected_codes = {'de', 'en', 'fr', 'es', 'it', 'pt', 'nl', 'zh-Hans', 'ja', 'ko',
                      'ar', 'hi', 'ru', 'tr', 'pl', 'id', 'vi', 'th', 'uk', 'sv'}
    assert {settings.language_combo.itemData(index) for index in range(settings.language_combo.count())} == expected_codes | {''}
    left, right = window.panes
    original_paths = tuple(pane.directory for pane in window.panes)
    for code in sorted(expected_codes - {'de', 'en'}):
        settings.language_combo.setCurrentIndex(settings.language_combo.findData(code))
        app.processEvents()
        labels = catalog[code]['messages']
        assert window.actions['copy'].text() == labels['copy']
        assert window.actions['search'].text() == labels['search']
        assert settings.windowTitle() == labels['location_settings']
        assert settings.table.horizontalHeaderItem(0).text() == labels['visible']
        assert left.files_heading.text() == labels['files'] and right.files_heading.text() == labels['files']
        assert left.model.headerData(0, Qt.Horizontal) == labels['name']
        assert left.tabs.add_button.toolTip() == labels['tab_new']
        assert tuple(pane.directory for pane in window.panes) == original_paths
        assert window.layoutDirection() == settings.layoutDirection() == (Qt.RightToLeft if code == 'ar' else Qt.LeftToRight)
        if code == 'ar':
            assert left.x() > right.x() and left.title.text().startswith(labels['right'])
            assert left.back_button.text() == '›' and left.path_edit.layoutDirection() == Qt.LeftToRight
            assert left.tree.layoutDirection() == Qt.LeftToRight and left.archive_tree.layoutDirection() == Qt.LeftToRight
        else:
            assert left.x() < right.x() and left.title.text().startswith(labels['left'])
        assert window.settings.value('language') == code
    assert catalog['fr']['messages']['copy'] == 'Copier' and catalog['zh-Hans']['messages']['copy'] == '复制'
    settings.language_combo.setCurrentIndex(settings.language_combo.findData('de'))
    assert window.actions['copy'].text() == 'Kopieren' and settings.windowTitle() == 'Einstellungen / Orte'
    settings.close()


@pytest.mark.parametrize('locale,expected', [('zh_CN.UTF-8', 'zh-Hans'), ('zh-Hant-TW', 'en'), ('pt_BR.UTF-8', 'pt'),
                                           ('ar_EG.UTF-8', 'ar'), ('C.UTF-8', 'en')])
def test_desktop_language_matches_locale_variant(monkeypatch, locale, expected):
    from opencommander.i18n import interface_language

    monkeypatch.setenv('LC_ALL', locale)
    assert interface_language('') == expected
    assert interface_language('de') == 'de'


def test_filter_language_and_theme(window, app):
    pane = window.panes[0]
    pane.filter.setText('missing')
    assert pane.proxy.rowCount() == 0
    pane.filter.clear()
    assert pane.proxy.rowCount() == 1
    window.change_language('de')
    assert window.actions['copy'].text() == 'Kopieren'
    window.change_language('en')
    assert window.actions['copy'].text() == 'Copy'
    previous = window.dark
    window.toggle_theme()
    assert window.dark != previous


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux first-run Downloads folder')
@pytest.mark.parametrize('mode', ['missing', 'empty', 'present', 'explicit', 'saved'])
def test_first_run_downloads_fallback(tmp_path, app, monkeypatch, mode):
    from PySide6.QtCore import QSettings, QStandardPaths
    from opencommander import ui
    home = tmp_path / 'home'
    home.mkdir()
    left = tmp_path / 'left'
    left.mkdir()
    state = tmp_path / 'state'
    state.mkdir()
    downloads = home / 'Downloads'
    monkeypatch.setenv('HOME', str(home))
    class Paths(QStandardPaths):
        @staticmethod
        def writableLocation(key):
            if key == QStandardPaths.DownloadLocation:
                return '' if mode == 'empty' else str(downloads)
            return QStandardPaths.writableLocation(key)
    monkeypatch.setattr(ui, 'QStandardPaths', Paths)
    if mode == 'present':
        downloads.mkdir()
    if mode == 'saved':
        settings = QSettings(str(state / 'settings.ini'), QSettings.IniFormat)
        settings.setValue('pane2', str(downloads))
        settings.sync()
    expected = home if mode in ('missing', 'empty') else downloads
    (home / 'home.txt').write_text('QA')
    main = MainWindow(state, left, downloads if mode == 'explicit' else None)
    main.show()
    try:
        pane = main.panes[1]
        wait(app, lambda: pane.retry_loading.isVisible() or getattr(pane, 'listed_location', None))
        assert pane.directory == expected and pane.tabs.current().directory == expected
        assert pane.navigation == [(expected, None, '')]
        assert main.settings.value('pane2') == str(expected)
        assert pane.retry_loading.isVisible() == (mode in ('explicit', 'saved'))
        if expected == home:
            assert [entry.name for entry in pane.model.entries] == ['home.txt']
        assert downloads.exists() == (mode == 'present')
    finally:
        main.close()
        wait(app, lambda: not main.isVisible(), timeout=15)


def test_missing_folder_is_reported_not_shown_as_empty(window, app):
    pane = window.panes[0]
    missing = pane.directory / 'missing'
    with pytest.raises(FileNotFoundError) as error:
        list(missing.iterdir())
    pane.navigate(missing)
    wait(app, lambda: error.value.strerror in pane.message.text() and str(missing) in pane.message.text())
    assert pane.proxy.rowCount() == 0


def test_operation_failure_unlocks_actions(window, app):
    def failure():
        raise PermissionError('fixture read-only destination')
    result = QSignalSpy(window.operation_finished)
    window.run_operation(failure)
    wait(app, lambda: result.count() == 1)
    assert not window.busy
    assert window.actions['copy'].isEnabled()
    assert 'fixture read-only' in window.status.text()


def test_browse_zip_and_copy_selected_member(window, app):
    import zipfile
    left, right = window.panes
    archive = left.directory / 'fixture.zip'
    with zipfile.ZipFile(archive, 'w') as stream:
        stream.writestr('folder/note.txt', 'inside archive')
    left.refresh()
    wait(app, lambda: left.proxy.rowCount() == 2)
    entry = next(e for e in left.model.entries if e.name == 'fixture.zip')
    left.open_entry(entry)
    wait(app, lambda: len(left.model.entries) == 1 and left.model.entries[0].name == 'folder')
    left.open_entry(left.model.entries[0])
    wait(app, lambda: len(left.model.entries) == 1 and left.model.entries[0].name == 'note.txt')
    left.table.selectRow(0)
    window.activate(left)
    completed = QSignalSpy(window.operation_finished)
    window.actions['copy'].trigger()
    wait(app, lambda: completed.count() == 1)
    assert completed.at(0)[0] is None
    assert (right.directory / 'folder' / 'note.txt').read_text() == 'inside archive'


def test_text_preview(window, app):
    from PySide6.QtWidgets import QTextEdit
    left = window.panes[0]
    window.activate(left)
    left.table.selectRow(0)
    window.actions['preview'].trigger()
    wait(app, lambda: hasattr(window, 'preview_dialog'))
    area = window.preview_dialog.findChild(QTextEdit)
    wait(app, lambda: area.toPlainText() == 'Hello from OpenCommander')
    window.preview_dialog.close()


@pytest.mark.parametrize('language, external_label', (
    ('fr', 'Ouvrir dans l’application par défaut'),
    ('ar', 'فتح بالتطبيق الافتراضي'),
    ('zh-Hans', '使用默认应用打开'),
))
def test_text_preview_localizes_open_in_default_application(window, app, language, external_label):
    from PySide6.QtWidgets import QPushButton

    window.change_language(language)
    left = window.panes[0]
    wait(app, lambda: len(left.model.entries) == 1)
    entry, = left.model.entries
    window.show_preview(entry)
    external = next(button for button in window.preview_dialog.findChildren(QPushButton)
                    if button.text() == external_label)
    wait(app, external.isEnabled)
    window.preview_dialog.close()


@pytest.fixture
def preview_pdf(tmp_path, app):
    from PySide6.QtGui import QColor, QPainter, QPdfWriter

    path = tmp_path / 'Vorschau.pdf'
    writer = QPdfWriter(str(path))
    writer.setResolution(72)
    painter = QPainter(writer)
    assert painter.isActive()
    painter.fillRect(painter.viewport(), QColor('red'))
    painter.drawText(70, 90, 'OpenCommander 123')
    assert writer.newPage()
    painter.fillRect(painter.viewport(), QColor('blue'))
    painter.drawText(70, 90, 'OpenCommander 456')
    assert painter.end()
    return path


@pytest.mark.parametrize('source', ('local', 'archive', 'online'))
def test_pdf_preview_renders_and_releases_its_copy(window, app, monkeypatch, preview_pdf, source):
    from zipfile import ZipFile
    from PySide6.QtCore import QSize
    from PySide6.QtPdfWidgets import QPdfView
    from opencommander import ui
    from opencommander.pdf_preview import PdfPreview

    pane = window.panes[0]
    if source == 'archive':
        original = pane.directory / 'Prüfung.zip'
        with ZipFile(original, 'w') as archive:
            archive.write(preview_pdf, preview_pdf.name)
    else:
        original = pane.directory / preview_pdf.name
        original.write_bytes(preview_pdf.read_bytes())
    original_bytes = original.read_bytes()
    if source == 'online':
        monkeypatch.setattr(ui, 'remote_location', lambda path: path == original)
    pane.refresh()
    wait(app, lambda: any(entry.path == original for entry in pane.model.entries))
    if source == 'archive':
        pane.open_entry(next(entry for entry in pane.model.entries if entry.path == original))
        wait(app, lambda: pane.archive == original and pane.proxy.rowCount() == 1)
    row = next(row for row in range(pane.proxy.rowCount())
               if pane.entry_at(pane.proxy.index(row, 0)).name == preview_pdf.name)
    window.activate(pane)
    pane.table.setFocus()
    pane.table.selectionModel().select(pane.proxy.index(row, 0), QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
    QTest.keyClick(pane.table, Qt.Key_Space)
    wait(app, lambda: hasattr(window, 'preview_dialog') and window.preview_dialog.findChild(PdfPreview))
    dialog = window.preview_dialog
    dialog.resize(1090, 720)
    panel = dialog.findChild(PdfPreview)
    assert panel.document.pageCount() == 2
    assert 'OpenCommander 123' in panel.document.getAllText(0).text()
    assert 'OpenCommander 456' in panel.document.getAllText(1).text()
    assert not panel.document.render(1, QSize(120, 160)).isNull()
    wait(app, lambda: panel.following.isVisible() and panel.view.verticalScrollBar().maximum() > 0)
    assert panel.page.text() == '1 / 2' and not panel.previous.isEnabled()
    QTest.mouseClick(panel.following, Qt.LeftButton)
    wait(app, lambda: panel.page.text() == '2 / 2' and not panel.following.isEnabled())

    def center_is_blue():
        image = panel.view.viewport().grab().toImage()
        color = image.pixelColor(image.rect().center())
        return color.blue() > 200 and color.red() < 30

    wait(app, center_is_blue)
    panel.zoom.setCurrentIndex(panel.zoom.findText('200 %'))
    app.processEvents()
    assert panel.view.zoomFactor() == 2.0 and panel.page.text() == '2 / 2'
    wait(app, center_is_blue)
    panel.zoom.setCurrentIndex(panel.zoom.findText('75 %'))
    panel.zoom.setCurrentIndex(1)
    app.processEvents()
    assert panel.view.zoomMode() == QPdfView.ZoomMode.FitToWidth and panel.page.text() == '2 / 2'
    wait(app, center_is_blue)
    QTest.mouseClick(panel.previous, Qt.LeftButton)
    wait(app, lambda: panel.page.text() == '1 / 2')
    panel.zoom.setCurrentIndex(panel.zoom.findText('150 %'))
    assert panel.view.zoomMode() == QPdfView.ZoomMode.Custom and panel.view.zoomFactor() == 1.5
    panel.zoom.setCurrentIndex(1)
    assert panel.view.zoomMode() == QPdfView.ZoomMode.FitToWidth
    staged = panel.path
    assert staged.read_bytes() == preview_pdf.read_bytes()
    assert (staged == original) == (source == 'local')
    dialog.close()
    if source != 'local':
        assert not staged.parent.exists()
    assert original.read_bytes() == original_bytes


@pytest.fixture
def verified_cloud_preview(window, app, monkeypatch):
    from types import SimpleNamespace
    import subprocess
    import threading
    from opencommander import cloud_checksums, cloud_read, cloud_trash, online_ui, ui

    pane = window.panes[0]
    profile = dict(id='oc_preview', kind='onedrive', name='OneDrive fixture')
    window.online_profiles = [profile]
    mount = online_ui.mount_path(window.state_dir, profile['id'])
    config = online_ui.private_config(window.state_dir)
    config.write_text('[oc_preview]\ntype = onedrive\n')
    original_remote = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path).is_relative_to(mount) or original_remote(path))
    state = dict(data=b'', mode='', row={})
    requests = []
    waiting, killed = threading.Event(), threading.Event()

    def display(name, data, mode='', *, size=None):
        digest = cloud_checksums.new_digest('quickxor')
        digest.update(data)
        state.update(data=data, mode=mode, row=dict(Name=name, Path=name, ID='listed_object',
                                                    Size=len(data) if size is None else size,
                                                    IsDir=False, Hashes={'QuickXorHash': digest.hexdigest()}))
        pane.navigate(mount)
        wait(app, lambda: pane.model.entries and pane.model.entries[0].path == mount / name)
        entry = pane.model.entries[0]
        pane.table.selectionModel().select(pane.proxy.index(0, 0), QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
        assert not entry.path.exists()
        return entry

    class Fetch:
        def __init__(self, command, *, stdout, **_kwargs):
            assert command[-5:-3] == ['cat', '--count'] and command[-2:] == ['--', 'oc_preview:' + state['row']['Name']]
            limit = int(command[-3])
            requests.append((Path(stdout.name), limit))
            data = state['data'][:limit]
            if state['mode'] == 'checksum':
                data = bytes([data[0] ^ 1]) + data[1:]
            self.returncode = None if state['mode'] == 'stall' else 0
            stdout.write(data if self.returncode is not None else data[:32])
            stdout.flush()
            if state['mode'] == 'changed':
                state['row']['ID'] = 'new_object'
            waiting.set()

        def __enter__(self):
            return self

        def __exit__(self, *_args):
            return False

        def poll(self):
            return self.returncode

        def wait(self, timeout=None):
            if self.returncode is None:
                time.sleep(.01)
                raise subprocess.TimeoutExpired('fixture-rclone', timeout)
            return self.returncode

        def kill(self):
            killed.set()
            self.returncode = -9

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', lambda *_args, **_kwargs: [state['row']])
    monkeypatch.setattr(cloud_read, 'subprocess', SimpleNamespace(
        Popen=Fetch, DEVNULL=subprocess.DEVNULL, TimeoutExpired=subprocess.TimeoutExpired))
    return SimpleNamespace(display=display, requests=requests, waiting=waiting, killed=killed, pane=pane)


@pytest.mark.parametrize('mode', ['', 'changed', 'checksum', 'detached'])
def test_direct_cloud_image_preview_and_thumbnail_verify_listed_bytes(window, app, monkeypatch, verified_cloud_preview, mode):
    from PySide6.QtCore import QBuffer, QByteArray, QIODevice
    from PySide6.QtGui import QColor, QImage

    data = QByteArray()
    buffer = QBuffer(data)
    assert buffer.open(QIODevice.WriteOnly)
    expected = QColor('#963f18')
    original = QImage(16, 8, QImage.Format_RGB32)
    original.fill(expected)
    assert original.save(buffer, 'PNG')
    buffer.close()
    fixture = verified_cloud_preview
    if mode:
        monkeypatch.setattr(window.thumbnails, 'eligible', lambda *_: None)
    entry = fixture.display('Photo.png', bytes(data), mode)
    if mode == 'detached':
        window.online_profiles = []
    if not mode:
        def rendered_thumbnail():
            icon = window.thumbnails.get(entry, fixture.pane.model, 0)
            return icon is not None and icon.pixmap(16, 8).toImage().pixelColor(0, 0) == expected
        wait(app, rendered_thumbnail)
    window.actions['preview'].trigger()
    wait(app, lambda: hasattr(window, 'preview_dialog') and
         (not window.preview_dialog.current_image.isNull() or window.preview_dialog.retry.isVisible()))
    viewer = window.preview_dialog
    if mode:
        assert viewer.current_image.isNull()
        assert viewer.message.text() == window.tr_key('preview_cloud_changed')
        assert len(fixture.requests) == (0 if mode == 'detached' else 1)
    else:
        assert viewer.current_image.pixelColor(0, 0) == expected and len(fixture.requests) >= 2
    assert all(not path.exists() and limit == len(data) + 1 for path, limit in fixture.requests)
    viewer.close()


@pytest.mark.parametrize('truncated', [False, True])
def test_direct_cloud_text_preview_keeps_full_file_for_open(window, app, monkeypatch, verified_cloud_preview, truncated):
    from PySide6.QtWidgets import QFileDialog, QPushButton, QTextEdit
    from opencommander import integrations
    from opencommander.path_probe import TEXT_LIMIT

    seed = b'OpenCommander Zeile\n'
    head = (seed * (TEXT_LIMIT // len(seed) + 1))[:TEXT_LIMIT - 1]
    original = head + 'é\nOriginal am Ende'.encode() if truncated else b'Original short document'
    fixture = verified_cloud_preview
    fixture.display('Langer Text.txt', original)
    saved = window.panes[1].directory / 'Langer Text.txt'
    monkeypatch.setattr(QFileDialog, 'getSaveFileName', lambda *_args, **_kwargs: (str(saved), ''))
    opened = []
    real = integrations.invoke

    def launch(action, path, *args, **kwargs):
        if action == 'open-default':
            opened.append(Path(path).read_bytes())
            return dict(launched=True)
        return real(action, path, *args, **kwargs)

    monkeypatch.setattr(integrations, 'invoke', launch)
    window.actions['preview'].trigger()
    dialog = window.preview_dialog
    text = dialog.findChild(QTextEdit)
    expected = window.tr_key('preview_text_truncated') if truncated else original.decode()
    wait(app, lambda: expected in text.toPlainText(), timeout=10)
    if truncated:
        assert 'Original am Ende' not in text.toPlainText()
    cached, limit = fixture.requests[0]
    assert limit == min(len(original) + 1, TEXT_LIMIT + 1)
    assert cached.stat().st_size == min(len(original), TEXT_LIMIT + 1)
    button = next(button for button in dialog.findChildren(QPushButton) if button.text() == window.tr_key('open_external'))
    button.click()
    wait(app, lambda: opened and button.isEnabled())
    assert opened == [original] and fixture.requests[-1][1] == len(original) + 1
    dialog.close()
    wait(app, lambda: not cached.exists())
    assert saved.read_bytes() == original


@pytest.mark.parametrize('scenario', ['new', 'cancel_picker', 'cancel_download', 'changed_source',
                                     'late_collision', 'replace', 'keep', 'changed_replacement',
                                     'changed_before_launch', 'changed_backup'])
def test_cloud_external_open_publishes_only_the_approved_copy(window, app, monkeypatch, verified_cloud_preview, scenario):
    from PySide6.QtWidgets import QFileDialog
    from opencommander import cloud_open, cloud_read, integrations

    fixture = verified_cloud_preview
    content = b'complete document for the editor'
    mode = {'cancel_download': 'stall', 'changed_source': 'changed'}.get(scenario, '')
    entry = fixture.display('Bericht.txt', content, mode)
    directory = window.panes[1].directory
    target = directory / 'Prüfung.txt'
    launched = []
    launch_reports = []
    real_invoke = integrations.invoke

    def launch(action, *args, **kwargs):
        if action == 'open-default':
            path = Path(args[0])
            launched.append(path)
            launch_reports.append(path.read_bytes())
            return dict(launched=True)
        return real_invoke(action, *args, **kwargs)

    monkeypatch.setattr(integrations, 'invoke', launch)
    monkeypatch.setattr(QFileDialog, 'getSaveFileName',
                        lambda *_args, **_kwargs: ('' if scenario == 'cancel_picker' else str(target), ''))
    download = cloud_read.download
    if scenario in ('late_collision', 'changed_replacement'):
        def collision(*args, **kwargs):
            result = download(*args, **kwargs)
            target.write_bytes(b'new entry from another app')
            return result
        monkeypatch.setattr(cloud_read, 'download', collision)
    if scenario == 'changed_before_launch':
        publish = cloud_open.publish_copy
        def replace_published(*args, **kwargs):
            path, stamp = publish(*args, **kwargs)
            path.write_bytes(b'new entry from another app')
            return path, stamp
        monkeypatch.setattr(cloud_open, 'publish_copy', replace_published)
    if scenario in ('replace', 'keep', 'changed_replacement', 'changed_backup'):
        target.write_bytes(b'original destination')
        monkeypatch.setattr(window, 'transfer_conflict_choice',
                            lambda *_args: 'keep' if scenario == 'keep' else 'replace')

    changes = QSignalSpy(window.operation_finished)
    QTest.keyClick(fixture.pane.table, Qt.Key_Return)
    if scenario == 'cancel_picker':
        assert window.status.text() == window.tr_key('open_cancelled')
        assert not fixture.requests and changes.count() == 0 and not target.exists()
        return
    if scenario == 'cancel_download':
        wait(app, fixture.waiting.is_set)
        window.cancel_button.click()
    wait(app, lambda: changes.count() == 1)
    if scenario == 'changed_before_launch':
        wait(app, lambda: window.status.text() == window.tr_key('cloud_open_copy_changed'))
        assert not launched and target.read_bytes() == b'new entry from another app'
    elif scenario in ('cancel_download', 'changed_source', 'late_collision', 'changed_replacement'):
        assert changes.at(0)[0] is not None and not launched and not window.engine.history
        if scenario in ('late_collision', 'changed_replacement'):
            assert target.read_bytes() == b'new entry from another app'
        else:
            assert not target.exists()
        assert fixture.killed.is_set() == (scenario == 'cancel_download')
    else:
        wait(app, lambda: len(launch_reports) == 1)
        assert changes.at(0)[0] is None and launch_reports == [content]
        [saved] = launched
        assert saved == (directory / 'Prüfung (2).txt' if scenario == 'keep' else target)
        assert saved.read_bytes() == content
        [row] = window.engine.history
        assert row['records'][0]['source'] == str(entry.path)
        if scenario == 'changed_backup':
            Path(row['records'][0]['backup']).write_bytes(b'changed recovery file')
        window.actions['undo'].trigger()
        wait(app, lambda: changes.count() == 2)
        if scenario == 'changed_backup':
            assert changes.at(1)[0] is not None and saved.read_bytes() == content
            assert window.engine.history[0]['undo_error']['key'] == 'undo_backup_changed'
        elif scenario in ('keep', 'replace'):
            assert changes.at(1)[0] is None and not window.engine.history
            assert target.read_bytes() == b'original destination'
        else:
            assert changes.at(1)[0] is None and not window.engine.history
            assert not target.exists()
    assert not entry.path.exists()
    if scenario != 'changed_backup':
        assert not list(directory.glob('.OpenCommanderTransfer-*'))


@pytest.mark.parametrize('cancel', [False, True])
def test_direct_cloud_pdf_download_is_verified_and_can_be_closed(window, app, monkeypatch, verified_cloud_preview,
                                                              preview_pdf, cancel):
    from opencommander.pdf_preview import PdfPreview

    fixture = verified_cloud_preview
    data = preview_pdf.read_bytes()
    monkeypatch.setattr(window.thumbnails, 'eligible', lambda *_: None)
    fixture.display('Prüfung.pdf', data, 'stall' if cancel else '')
    window.actions['preview'].trigger()
    wait(app, fixture.waiting.is_set)
    dialog = window.preview_dialog
    path, limit = fixture.requests[0]
    if not cancel:
        wait(app, lambda: dialog.findChild(PdfPreview) is not None)
        assert dialog.findChild(PdfPreview).document.pageCount() == 2 and path.read_bytes() == data
    dialog.close()
    wait(app, lambda: not path.exists())
    assert fixture.killed.is_set() == cancel and limit == len(data) + 1


def test_direct_cloud_playback_loads_a_verified_local_file(window, app, verified_cloud_preview):
    from io import BytesIO
    import wave

    buffer = BytesIO()
    with wave.open(buffer, 'wb') as wav:
        wav.setparams((1, 2, 8000, 0, 'NONE', 'not compressed'))
        wav.writeframes(b'\0' * 1600)
    fixture = verified_cloud_preview
    data = buffer.getvalue()
    entry = fixture.display('Tone.wav', data)
    window.actions['preview'].trigger()
    wait(app, lambda: hasattr(window, 'preview_dialog') and window.preview_dialog.player.source().isLocalFile())
    viewer = window.preview_dialog
    target = Path(viewer.player.source().toLocalFile())
    assert target != entry.path and target.read_bytes() == data
    assert fixture.requests == [(target, len(data) + 1)] and viewer.play.isEnabled()
    viewer.close()
    wait(app, lambda: not target.exists())


@pytest.mark.parametrize('extension', ['txt', 'mp4'])
def test_cloud_preview_ceiling_does_not_limit_external_open(window, app, monkeypatch, verified_cloud_preview, extension):
    from PySide6.QtWidgets import QFileDialog, QTextEdit
    from opencommander import cloud_read, integrations

    limit = 3 * 1024**2
    content = b'HEAD' + b'a' * (limit - 7) + b'TAIL'
    assert len(content) == limit + 1
    preview = cloud_read.preview

    def small_preview(*args, **kwargs):
        return preview(*args, **dict(kwargs, limit=limit))

    monkeypatch.setattr(cloud_read, 'preview', small_preview)
    fixture = verified_cloud_preview
    entry = fixture.display('QA.' + extension, content)
    window.actions['preview'].trigger()
    wait(app, lambda: getattr(window, 'preview_dialog', None) is not None)
    dialog = window.preview_dialog
    expected = window.tr_key('cloud_preview_too_large').format(limit=3)
    if extension == 'txt':
        text = dialog.findChild(QTextEdit)
        wait(app, lambda: expected in text.toPlainText() or fixture.requests)
        assert expected in text.toPlainText()
    else:
        wait(app, lambda: dialog.retry.isVisible() or fixture.requests)
        assert expected in dialog.message.text()
    assert not fixture.requests
    dialog.close()
    app.processEvents()
    action = 'open' if extension == 'txt' else 'open_with'
    dest = window.panes[1].directory / entry.name
    calls = []
    real = integrations.invoke

    def launch(command, path, *args, **kwargs):
        if command in ('open-default', 'open-with'):
            calls.append((command, Path(path), Path(path).read_bytes() == content))
            return dict(launched=True)
        return real(command, path, *args, **kwargs)

    monkeypatch.setattr(integrations, 'invoke', launch)
    monkeypatch.setattr(QFileDialog, 'getSaveFileName', lambda *_a, **_kw: ('', ''))
    window.actions[action].trigger()
    assert not dest.exists() and not calls and not fixture.requests
    monkeypatch.setattr(QFileDialog, 'getSaveFileName', lambda *_a, **_kw: (str(dest), ''))
    window.actions[action].trigger()
    wait(app, lambda: bool(calls))
    assert calls == [('open-default' if extension == 'txt' else 'open-with', dest, True)]
    assert len(fixture.requests) == 1 and dest.read_bytes() == content


def test_direct_cloud_preview_rejects_size_before_downloading(window, app, verified_cloud_preview):
    fixture = verified_cloud_preview
    fixture.display('Large.png', b'no large test data', size=128 * 1024**2 + 1)
    window.actions['preview'].trigger()
    wait(app, lambda: hasattr(window, 'preview_dialog') and window.preview_dialog.retry.isVisible())
    assert 'too large' in window.preview_dialog.message.text() and not fixture.requests
    window.preview_dialog.close()


def test_pdf_preview_corrupt_file_can_still_open_externally(window, app, monkeypatch):
    from PySide6.QtWidgets import QPushButton
    from opencommander import desktop_open
    from opencommander.pdf_preview import PdfPreview

    pane = window.panes[0]
    original = pane.directory / 'broken.pdf'
    original.write_bytes(b'invalid PDF')
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 2)
    row = next(row for row in range(2) if pane.entry_at(pane.proxy.index(row, 0)).path == original)
    window.activate(pane)
    pane.table.selectRow(row)
    opened = []
    def request_open(window, entry, **options):
        opened.append((entry.path, options['path']))
        options['finished'](True)
    monkeypatch.setattr(desktop_open, 'request_open', request_open)
    window.actions['preview'].trigger()
    dialog = window.preview_dialog
    wait(app, lambda: dialog.findChild(PdfPreview))
    panel = dialog.findChild(PdfPreview)
    assert panel.message.text() == window.tr_key('pdf_cannot_read')
    button = next(button for button in dialog.findChildren(QPushButton)
                  if button.text() == window.tr_key('open_external'))
    QTest.mouseClick(button, Qt.LeftButton)
    assert opened == [(original, original)] and original.read_bytes() == b'invalid PDF'
    dialog.close()


def test_pdf_preview_password_retries_in_the_same_dialog(window, app, monkeypatch):
    from PySide6.QtPdf import QPdfDocument
    from opencommander import desktop_open
    from opencommander.pdf_preview import PdfPreview

    external = []
    monkeypatch.setattr(desktop_open, 'request_open', lambda *args, **kwargs: external.append(True))
    pane = window.panes[0]
    fixture = Path(__file__).with_name('fixtures') / 'password-protected.pdf'
    original = pane.directory / fixture.name
    original.write_bytes(fixture.read_bytes())
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 2)
    row = next(row for row in range(2) if pane.entry_at(pane.proxy.index(row, 0)).path == original)
    window.activate(pane)
    pane.table.selectRow(row)
    window.actions['preview'].trigger()
    dialog = window.preview_dialog
    wait(app, lambda: dialog.findChild(PdfPreview))
    panel = dialog.findChild(PdfPreview)
    assert panel.document.error() == QPdfDocument.Error.IncorrectPassword
    assert panel.password_prompt.isVisible()
    panel.password.setText('incorrect')
    QTest.keyClick(panel.password, Qt.Key_Return)
    assert panel.message.text() == window.tr_key('pdf_password_invalid')
    assert panel.password.text() == '' and panel.password_prompt.isVisible()
    panel.password.setText('test-only')
    QTest.keyClick(panel.password, Qt.Key_Return)
    assert panel.document.pageCount() == 1 and not panel.password_prompt.isVisible()
    assert not external
    dialog.close()
    assert original.read_bytes() == fixture.read_bytes()


def test_closing_online_pdf_cancels_download_and_removes_partial_copy(window, app, monkeypatch, preview_pdf):
    import threading
    from opencommander import media, ui

    pane = window.panes[0]
    original = pane.directory / preview_pdf.name
    original.write_bytes(preview_pdf.read_bytes())
    started = threading.Event()
    cancelled = threading.Event()
    staged = []
    def download(entry, target, cancel, report):
        target.write_bytes(b'partial copy')
        staged.append(target)
        report(12, 60)
        started.set()
        assert cancel.wait(5)
        cancelled.set()
        raise RuntimeError('Download cancelled')
    monkeypatch.setattr(media, 'download_online', download)
    monkeypatch.setattr(ui, 'remote_location', lambda path: path == original)
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 2)
    row = next(row for row in range(2) if pane.entry_at(pane.proxy.index(row, 0)).path == original)
    window.activate(pane)
    pane.table.selectRow(row)
    window.actions['preview'].trigger()
    dialog = window.preview_dialog
    wait(app, started.is_set)
    from PySide6.QtWidgets import QProgressBar
    progress = dialog.findChild(QProgressBar)
    wait(app, lambda: progress.value() == 20)
    assert progress.format() == '12 B / 60 B'
    assert staged[0].is_file() and dialog.isVisible()
    dialog.close()
    wait(app, lambda: cancelled.is_set() and not staged[0].parent.exists())
    assert original.read_bytes() == preview_pdf.read_bytes()


def test_connections_retranslate_local_sync_and_network_form(window, app, monkeypatch, tmp_path):
    from opencommander import integrations

    monkeypatch.setattr(integrations, 'invoke', lambda *_: [])
    window.integration_timer.stop()
    sync = tmp_path / 'iCloud QA'
    sync.mkdir()
    window.connections()
    dialog = window.connections_dialog
    try:
        wait(app, lambda: not dialog.pending)
        dialog.timer.stop()
        window.local_cloud_places = [sync]
        dialog.render()
        dialog.search.setText(sync.name)
        dialog.items.setCurrentItem(connection_rows(dialog)[sync.as_uri()])
        for code, kind, availability, hint, connect in (
            ('fr', 'Dossier cloud', 'Disponible localement', 'Adresse IP, domaine ou URL complète',
             'Connecter un emplacement réseau'),
            ('ar', 'مجلد سحابي', 'متاح محليًا', 'عنوان IP أو نطاق أو عنوان URL كامل',
             'الاتصال بموقع على الشبكة'),
        ):
            window.change_language(code)
            assert dialog.search.text() == sync.name
            assert dialog.selected()['id'] == sync.as_uri()
            item = connection_rows(dialog)[sync.as_uri()]
            assert kind in item.text() and availability in item.text()
            assert dialog.address.placeholderText() == hint
            assert dialog.connect_button.text() == connect
            assert dialog.layoutDirection() == (Qt.RightToLeft if code == 'ar' else Qt.LeftToRight)
            assert dialog.address.layoutDirection() == Qt.LeftToRight
    finally:
        dialog.close()


def test_connections_open_mount_and_busy_eject(window, app, monkeypatch, tmp_path):
    from opencommander import external_cloud, integrations, ui
    from opencommander.connections_ui import ConnectionsDialog
    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    window.local_cloud_places = []
    window.external_cloud_profiles = []
    monkeypatch.setattr(ui, 'cloud_locations', lambda: [])
    monkeypatch.setattr(external_cloud, 'discover', lambda: [])
    mount = tmp_path / 'Google Drive'
    mount.mkdir()
    records = [dict(id='cloud://test', name='Google Drive', kind='Cloud', path=str(mount),
                    mounted=True, eject=False, unmount=True),
               dict(id='usb-test', name='USB', kind='USB', path=None,
                    mounted=False, eject=False, unmount=False)]
    calls = []
    def invoke(action='list', identifier=''):
        calls.append((action, identifier))
        if action == 'connect-location':
            return dict(mounts=records, path=None)
        if action == 'browse-shares':
            return ['Public']
        return records
    monkeypatch.setattr(integrations, 'invoke', invoke)
    dialog = ConnectionsDialog(window)
    wait(app, lambda: not dialog.pending)
    assert set(connection_rows(dialog)) == {'cloud://test', 'usb-test'}
    dialog.items.setCurrentItem(connection_rows(dialog)['cloud://test'])
    dialog.open_selected()
    assert window.active.directory == mount
    window.busy = True
    dialog.disconnect()
    assert not any(action == 'unmount' for action, _ in calls)
    window.busy = False
    dialog.items.setCurrentItem(connection_rows(dialog)['usb-test'])
    dialog.open_selected()
    wait(app, lambda: not dialog.pending)
    assert ('mount', 'usb-test') in calls
    dialog.address.setText('smb://nas/share')
    dialog.connect_network()
    wait(app, lambda: not dialog.pending)
    assert ('connect' if os.name == 'nt' else 'connect-location', 'smb://nas/share') in calls
    dialog.address.setText('192.168.0.22')
    dialog.address.returnPressed.emit()
    wait(app, lambda: not dialog.pending)
    assert ('connect' if os.name == 'nt' else 'browse-shares', 'smb://192.168.0.22') in calls
    dialog.protocol.setCurrentIndex(dialog.protocol.findData('davs'))
    dialog.address.setText('https://example.org/dav/')
    dialog.connect_network(system_webdav=True)
    wait(app, lambda: not dialog.pending)
    assert ('connect' if os.name == 'nt' else 'connect-location', 'davs://example.org/dav/') in calls
    dialog.close()


@pytest.mark.skipif(os.name == 'nt', reason='The GVFS share browser runs on Linux')
def test_connections_browse_smb_and_open_selected_share(window, app, monkeypatch, tmp_path):
    from opencommander import integrations
    from threading import Event
    root = tmp_path / 'Public'
    root.mkdir()
    (root / 'Proof.txt').write_text('SMB share fixture')
    first_request, release = Event(), Event()
    calls = []
    def invoke(action='list', identifier=''):
        calls.append((action, identifier))
        if action == 'browse-shares':
            if identifier == 'smb://other.local':
                first_request.set()
                assert release.wait(5)
                return ['Stale share']
            return ['Other share', 'Public #1', '../invalid']
        if action == 'connect-location':
            row = dict(id=identifier, name='Public #1', path=str(root), mounted=True,
                       eject=False, unmount=True, kind='Network')
            return dict(mounts=[row], path=str(root))
        return []

    monkeypatch.setattr(integrations, 'invoke', invoke)
    window.connections()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    dialog.focus_server_address()
    dialog.address.setText('other.local')
    try:
        dialog.connect_button.click()
        assert first_request.wait(5)
        dialog.address.setText('192.168.0.22')
    finally:
        release.set()
    wait(app, lambda: not dialog.pending)
    assert dialog.shares.count() == 0
    dialog.connect_button.click()
    wait(app, lambda: not dialog.pending and dialog.shares.count() == 2)
    assert dialog.isVisible() and dialog.shares.isVisible()
    assert not any(action == 'connect-location' for action, _ in calls)
    dialog.shares.setCurrentIndex(1)
    dialog.connect_button.click()
    wait(app, lambda: window.active.directory == root)
    assert ('connect-location', 'smb://192.168.0.22/Public%20%231') in calls
    wait(app, lambda: window.active.model.rowCount() == 1)
    assert window.active.model.data(window.active.model.index(0, 0), Qt.DisplayRole) == 'Proof.txt'
    assert not dialog.isVisible()
    assert any(button.text() == 'Public #1' for button in window.place_buttons)
    assert [profile['path'] for profile in window.saved_smb_locations()] == ['smb://192.168.0.22/Public%20%231']
    assert sum(button.text() == 'Public #1' for button in window.place_buttons) == 1


@pytest.mark.skipif(os.name == 'nt', reason='Saved GVFS share integration runs on Linux')
def test_saved_smb_location_survives_restart_and_can_be_removed(window, app, monkeypatch, tmp_path):
    from PySide6.QtWidgets import QInputDialog
    from opencommander import integrations

    root = tmp_path / 'Public'
    root.mkdir()
    test_file = root / 'proof.txt'
    test_file.write_text('folder remains readable')
    uri = 'smb://nas.local/Public'
    mount = dict(id='smb://NAS.local:445/public/', name='Public mount', path=str(root),
                 mounted=True, eject=False, unmount=True, kind='Network')
    mounted = False
    calls = []

    def invoke(action='list', identifier=''):
        nonlocal mounted
        calls.append((action, identifier))
        if action == 'connect-location':
            assert identifier == uri
            mounted = True
            return dict(mounts=[mount], path=str(root))
        assert action == 'list'
        return [mount] if mounted else []

    monkeypatch.setattr(integrations, 'invoke', invoke)
    window.location_settings()
    settings = window.location_settings_dialog
    monkeypatch.setattr(QInputDialog, 'getText', lambda *args, **kwargs: ('NAS.local/Archive/', True))
    settings.smb_button.click()
    assert settings.table.currentRow() >= 0
    assert settings.smb_edit_button.isEnabled()
    monkeypatch.setattr(QInputDialog, 'getText', lambda *args, **kwargs: ('NAS.local/Public/', True))
    settings.smb_edit_button.click()
    settings.table.item(settings.table.currentRow(), 1).setText('Public NAS')
    assert window.saved_smb_locations() == [dict(path=uri, name='Public NAS', enabled=True, custom=True)]
    assert not any(action != 'list' for action, _ in calls)
    settings.close()
    left, right = [pane.directory for pane in window.panes]
    window.close()
    wait(app, lambda: not window.isVisible())

    reopened = MainWindow(window.state_dir, left, right)
    reopened.show()
    try:
        reopened.connections()
        dialog = reopened.connections_dialog
        wait(app, lambda: not dialog.pending)
        dialog.items.setCurrentItem(connection_rows(dialog)[uri])
        assert dialog.selected()['name'] == 'Public NAS'
        assert dialog.selected()['state'] == 'disconnected'
        assert dialog.edit_button.isEnabled()
        shortcut = next(button for button in reopened.place_buttons if button.place_key == uri)
        shortcut.click()
        wait(app, lambda: reopened.active.directory == root and not reopened.opening_network_location)
        assert not dialog.isVisible()
        assert [button.text() for button in reopened.place_buttons if 'Public' in button.text()] == ['Public NAS']
        reopened.connections()
        wait(app, lambda: not dialog.pending)
        dialog.items.setCurrentItem(connection_rows(dialog)[uri])
        assert dialog.selected()['state'] == 'mounted'
        assert dialog.selected()['mount_id'] == mount['id']
        dialog.edit_button.click()
        settings = reopened.location_settings_dialog
        settings.buttons[1].click()
        assert not reopened.saved_smb_locations()
        assert {identifier for identifier in connection_rows(dialog) if identifier.lower().startswith('smb:')} == {mount['id']}
        assert test_file.read_text() == 'folder remains readable'
        assert mounted and ('unmount', mount['id']) not in calls
        settings.close()
        dialog.items.setCurrentItem(connection_rows(dialog)[mount['id']])
        assert dialog.edit_button.text() in ('Ort speichern …', 'Save location …')
        dialog.edit_button.click()
        assert len(reopened.saved_smb_locations()) == 1
        reopened.location_settings_dialog.close()
        dialog.close()
    finally:
        reopened.close()
        wait(app, lambda: not reopened.isVisible())
        reopened.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)


@pytest.mark.skipif(os.name == 'nt', reason='Saved GVFS server browser runs on Linux')
def test_saved_smb_server_requires_share_selection_on_each_open(window, app, monkeypatch):
    from opencommander import integrations
    uri = 'smb://nas.local'
    window.remember_smb(uri)
    commands = []

    def invoke(action='list', identifier=''):
        if action == 'list':
            return []
        commands.append((action, identifier))
        assert action == 'browse-shares'
        return ['Public', 'Archive']

    monkeypatch.setattr(integrations, 'invoke', invoke)
    for attempts in (1, 2):
        shortcut = next(button for button in window.place_buttons if button.place_key == uri)
        shortcut.click()
        dialog = window.connections_dialog
        wait(app, lambda: not dialog.pending and dialog.shares.count() == 2)
        assert commands == [('browse-shares', uri)] * attempts
        dialog.close()


def test_connections_windows_retains_direct_network_path(window, app, monkeypatch):
    from opencommander import connections_ui, integrations
    from types import SimpleNamespace
    monkeypatch.setattr(connections_ui, 'os', SimpleNamespace(name='nt'))
    calls = []
    def invoke(action='list', identifier=''):
        calls.append((action, identifier))
        return []
    monkeypatch.setattr(integrations, 'invoke', invoke)
    window.connections()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    dialog.address.setText('nas.local/Public')
    dialog.connect_button.click()
    wait(app, lambda: not dialog.pending)
    assert ('connect', 'smb://nas.local/Public') in calls
    assert dialog.shares.isHidden()
    dialog.close()


@pytest.mark.skipif(os.name == 'nt', reason='The GVFS mount result runs on Linux')
@pytest.mark.parametrize('path_available', [True, False])
def test_connections_webdav_mount_result(window, app, monkeypatch, tmp_path, path_available):
    from opencommander import integrations
    root = tmp_path / 'WebDAV'
    root.mkdir()
    calls = []
    def invoke(action='list', identifier=''):
        calls.append((action, identifier))
        if action == 'connect-location':
            return dict(mounts=[], path=str(root) if path_available else None)
        return []
    monkeypatch.setattr(integrations, 'invoke', invoke)
    window.connections()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    previous = window.active.directory
    dialog.focus_server_address()
    dialog.protocol.setCurrentIndex(dialog.protocol.findData('davs'))
    dialog.address.setText('https://dav.example.org/team/')
    assert dialog.system_webdav.isVisible()
    dialog.system_webdav.click()
    wait(app, lambda: not dialog.pending)
    assert calls[-1] == ('connect-location', 'davs://dav.example.org/team/')
    assert window.active.directory == (root if path_available else previous)
    assert dialog.isVisible() != path_available
    if not path_available:
        assert 'gvfs-fuse' in dialog.status.text()
        dialog.close()


@pytest.mark.skipif(os.name == 'nt', reason='Linux GIO server mounts')
@pytest.mark.parametrize('protocol,address,uri,path_available', [
    ('nfs', 'nas.local/Exports', 'nfs://nas.local/Exports', True),
    ('afp', 'nas.local/Archive', 'afp://nas.local/Archive', True),
    ('nfs', 'nas.local/Exports', 'nfs://nas.local/Exports', False),
    ('smb', '2001:db8::1/Team%20Share', 'smb://[2001:db8::1]/Team%20Share', True),
])
def test_connections_opens_share_in_the_active_pane(window, app, monkeypatch, protocol, address, uri, path_available):
    from opencommander import integrations

    pane, target = window.panes
    old = pane.directory
    test_file = target.directory / 'Test.txt'
    test_file.write_bytes(b'Test bytes from the server')
    calls = []

    def invoke(action='list', identifier=''):
        if action == 'list':
            return []
        calls.append((action, identifier))
        return dict(path=str(target.directory) if path_available else None, mounts=[])

    monkeypatch.setattr(integrations, 'invoke', invoke)
    window.activate(pane)
    window.connect_to_server()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    dialog.protocol.setCurrentIndex(dialog.protocol.findData(protocol))
    dialog.address.setText(address)
    QTest.keyClick(dialog.address, Qt.Key_Return)
    wait(app, lambda: not dialog.pending)
    assert calls == [('connect-location', uri)]
    assert pane.directory == (target.directory if path_available else old)
    assert test_file.read_bytes() == b'Test bytes from the server'
    if not path_available:
        assert 'gvfs-fuse' in dialog.status.text() and dialog.isVisible()
        dialog.close()


def test_connections_routes_ftps_to_explicit_tls_setup(window, app, monkeypatch):
    from opencommander import integrations, server_connections

    def invoke(action='list', *_args):
        assert action == 'list', 'FTPS must use the validated TLS setup'
        return []

    monkeypatch.setattr(integrations, 'invoke', invoke)
    window.connect_to_server()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    if os.name != 'nt':
        dialog.protocol.setCurrentIndex(dialog.protocol.findData('ftps'))
        dialog.address.setText('ftp://nas.example.org/Archive')
        QTest.keyClick(dialog.address, Qt.Key_Return)
        assert 'ftps://' in dialog.status.text() and not hasattr(window, 'online_dialog')
    dialog.address.setText('ftps://test-user@nas.example.org:2121/Archive%20Folder')
    QTest.keyClick(dialog.address, Qt.Key_Return)
    form = window.online_dialog.server_form
    assert form.host.text() == 'nas.example.org' and form.port.value() == 2121
    assert form.user.text() == 'test-user' and form.directory.text() == '/Archive Folder'
    assert not form.secret.text()
    assert form.ca_row.isVisible()
    settings, _ = form.values('ftps')
    assert settings['explicit_tls'] == 'true' and settings['no_check_certificate'] == 'false'
    assert settings['port'] == '2121' and settings['type'] == 'ftp'
    window.online_dialog.close()
    dialog.close()


def test_connections_routes_sftp_to_host_key_aware_setup(window, app, monkeypatch):
    from opencommander import integrations

    def invoke(action='list', *_args):
        assert action == 'list'
        return []

    monkeypatch.setattr(integrations, 'invoke', invoke)
    window.connect_to_server()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    dialog.address.setText('sftp://fixture@nas.example.org:2222/Backup%20Folder')
    QTest.keyClick(dialog.address, Qt.Key_Return)
    setup = window.online_dialog
    assert setup.provider.currentData() == 'sftp'
    form = setup.server_form
    assert form.host.text() == 'nas.example.org' and form.port.value() == 2222
    assert form.user.text() == 'fixture' and form.directory.text() == '/Backup Folder'
    assert not form.ca_row.isVisible() and not form.secret.text()
    assert {form.mode.itemData(index) for index in range(form.mode.count())} == {'password', 'key', 'agent'}
    settings, _ = form.values('sftp')
    assert Path(settings['known_hosts_file']).parts[-2:] == ('.ssh', 'known_hosts')
    setup.close()
    dialog.close()


def test_ftp_warning_uses_selected_language_and_cancels_by_default(window, app):
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QMessageBox
    from opencommander.i18n import desktop_locales

    window.online_locations()
    dialog = window.online_dialog
    dialog.start_new('ftp')
    form = dialog.server_form
    form.user.setText('fixture')
    form.secret.setText('synthetic')
    for code, locale in desktop_locales().items():
        window.language = code
        dialog.retranslate_server_fields()
        labels = locale['messages']
        warning = labels['server_ftp_warning']
        assert 'SFTP' in warning and 'FTPS' in warning
        assert dialog.help.text() == warning
        assert dialog.next_button.text() == labels['connection_connect']
        assert form.secret.text() == 'synthetic' and form.user.text() == 'fixture'
        if os.name != 'nt':
            assert form.secret.accessibleName() == labels['connection_password']
            assert form.remember.text() == window.tr_key('server_keyring_credentials')
        assert form.ca_certificate.accessibleName() == window.tr_key('server_ca')
        observed = []

        def inspect_prompt():
            box = app.activeModalWidget()
            if isinstance(box, QMessageBox):
                observed.append((box.text(), box.defaultButton().text(), box.button(QMessageBox.Yes).text()))
                QTest.keyClick(box, Qt.Key_Return)

        QTimer.singleShot(0, inspect_prompt)
        assert not dialog.confirm_ftp()
        assert observed == [(warning, labels['cancel'], labels['connection_connect'])]
    dialog.close()


@pytest.mark.parametrize('kind', ['sftp', 'ftps'])
def test_server_protocol_help_follows_selected_language(window, kind):
    from opencommander.i18n import desktop_locales

    window.online_locations()
    dialog = window.online_dialog
    dialog.start_new(kind)
    dialog.server_form.user.setText('fixture')
    dialog.server_form.secret.setText('synthetic')
    help_key = 'server_' + kind + '_help'
    for language, catalog in desktop_locales().items():
        window.language = language
        dialog.retranslate_server_fields()
        labels = catalog['messages']
        assert dialog.help.text() == labels[help_key]
        assert dialog.next_button.text() == labels['connection_connect']
        assert dialog.server_form.user.text() == 'fixture'
        assert dialog.server_form.secret.text() == 'synthetic'
    dialog.close()


@pytest.mark.parametrize('kind', ['ftp', 'sftp'])
def test_server_account_change_preserves_original_location(window, app, monkeypatch, kind):
    import configparser
    from opencommander import online_ui, server_connections as server
    from PySide6.QtWidgets import QMessageBox

    section, options = server.settings(kind, 'localhost', 2222, 'first', 'password')
    original = dict(id='oc_original', kind=kind, name='QA', remember_secret=True, **options)
    window.online_profiles = [original]
    window.online_locations()
    dialog = window.online_dialog
    server.write_config(dialog.config, original['id'], section)
    dialog.reconnect_saved()
    form = dialog.server_form
    monkeypatch.setattr(dialog, 'confirm_ftp', lambda: True)
    monkeypatch.setattr(QMessageBox, 'question', lambda *_: QMessageBox.Yes)
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *_: window.active.directory)
    monkeypatch.setattr(online_ui, "ssh_fingerprints", lambda *_: ("fixture", []))
    monkeypatch.setattr(server, "hostkey_status", lambda *_: "known")
    monkeypatch.setattr(server, 'keyring', lambda *_: pytest.fail('Original account must stay untouched'))
    form.secret.setText('test-input')
    form.user.setText('second')
    assert not form.secret.text() and form.remember.isChecked() == (os.name != 'nt')
    form.remember.setChecked(False)
    dialog.next_button.click()
    assert not dialog.pending and 'Enter password' in dialog.status.text()
    form.secret.setText('new-test-input')
    dialog.next_button.click()
    wait(app, lambda: not dialog.pending and len(window.online_profiles) == 2)
    first, second = window.online_profiles
    assert first == original and second['id'] != original['id'] and second['name'] != original['name']
    config = configparser.ConfigParser(interpolation=None)
    config.read(dialog.config)
    assert dict(config[first['id']]) == section
    assert config[second['id']]['user'] == 'second'
    dialog.close()


def test_ftps_setup_validates_before_saving_and_keeps_the_old_endpoint(window, app, monkeypatch):
    from opencommander import online_ui, server_connections as server

    initial_section, initial_options = server.settings('ftps', 'old.example.org', 21, 'fixture', 'password')
    initial = dict(id='oc_original', kind='ftps', name='Old FTPS', remember_secret=True, **initial_options)
    window.online_profiles = [initial]
    window.online_locations()
    dialog = window.online_dialog
    server.write_config(dialog.config, initial['id'], initial_section)
    dialog.edit_saved()
    form = dialog.server_form
    form.secret.setText('discard on host change')
    form.host.setText('new.example.org')
    assert not form.secret.text()
    checks = []
    certificate = window.state_dir.parent / 'Own CA.pem'
    monkeypatch.setattr(server, 'trusted_ca', lambda path: (str(Path(path)), 'a' * 64))
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *_: window.active.directory)
    monkeypatch.setattr(server, 'keyring', lambda *_: pytest.fail('The prior FTPS keyring entry must stay untouched'))

    def verify(executable, profile, settings, password, cancel):
        assert executable == 'rclone-fixture' and not cancel.is_set()
        assert profile['id'] != initial['id'] and settings['host'] == 'new.example.org'
        assert profile['tls_ca_path'] == str(certificate)
        assert server.ftps_flags(profile, settings)[-2:] == ('--ca-cert', str(certificate))
        checks.append(password)
        if password == 'fixture-wrong':
            raise server.ftps_error('530 Login incorrect')

    monkeypatch.setattr(server, 'check_ftps', verify)
    form.ca_certificate.setText(str(certificate))
    form.remember.setChecked(False)
    dialog.next_button.click()
    assert not checks and 'Passwort' in dialog.status.text()
    form.secret.setText('fixture-wrong')
    dialog.next_button.click()
    wait(app, lambda: not dialog.pending)
    assert 'FTPS-Anmeldung abgelehnt' in dialog.status.text()
    assert window.online_profiles == [initial] and dialog.config.read_text().count('[oc_') == 1
    form.secret.setText('fixture-right')
    dialog.next_button.click()
    wait(app, lambda: not dialog.pending and len(window.online_profiles) == 2)
    assert checks == ['fixture-wrong', 'fixture-right'] and window.online_profiles[0] == initial
    [updated] = [row for row in window.online_profiles if row['id'] != initial['id']]
    assert updated['tls_ca_sha256'] == 'a' * 64 and updated['tls_ca_path'] == str(certificate)
    assert 'fixture-right' not in dialog.config.read_text() and 'old.example.org' in dialog.config.read_text()
    dialog.close()


@pytest.mark.skipif(os.name == 'nt', reason='Managed WebDAV is enabled on Linux')
@pytest.mark.parametrize('mode', ['password', 'token'])
def test_managed_webdav_signup_verifies_credentials_before_saving(window, app, monkeypatch, tmp_path, mode):
    import json
    from types import SimpleNamespace
    from opencommander import cloud_trash, integrations, online_ui, rclone_runtime, server_connections

    root = tmp_path / 'WebDAV'
    root.mkdir()
    (root / 'Prüfung.txt').write_bytes(b'isolated WebDAV test data')
    calls = []
    wrong = 'fixture-wrong'
    correct = 'fixture-correct'
    endpoint = 'https://ewebdav.pcloud.com/remote/'

    def verify(executable, profile, section, secret, cancel):
        assert executable == 'fixture-rclone' and not cancel.is_set()
        assert profile['kind'] == 'webdav' and profile['auth_mode'] == mode
        assert section['url'] == endpoint and section['user'] == ('test-user' if mode == 'password' else '')
        calls.append(('verify', secret))
        if secret == wrong:
            raise server_connections.webdav_error('Unauthorized')

    def keyring(state, identifier, action, secret=None):
        assert state == window.state_dir
        assert identifier.startswith('oc_')
        calls.append((action, secret))

    monkeypatch.setattr(integrations, 'invoke', lambda *args: [])
    monkeypatch.setattr(rclone_runtime, 'ensure_cloud_backend', lambda cancel: 'fixture-rclone')
    monkeypatch.setattr(server_connections, 'check_webdav', verify)
    monkeypatch.setattr(server_connections, 'keyring', keyring)
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *args: root)
    right = window.panes[1]
    window.activate(right)
    window.connections()
    connections = window.connections_dialog
    wait(app, lambda: not connections.pending)
    connections.focus_server_address()
    connections.protocol.setCurrentIndex(connections.protocol.findData('davs'))
    connections.address.setText(endpoint.removeprefix('https://').rstrip('/'))
    assert connections.system_webdav.isVisible()
    connections.connect_button.click()
    dialog = window.online_dialog
    form = dialog.server_form
    assert dialog.provider.currentData() == 'webdav' and form.host.text() == endpoint.rstrip('/')
    form.mode.setCurrentIndex(form.mode.findData(mode))
    if mode == 'password':
        form.user.setText('test-user')
    assert form.user.isEnabled() == (mode == 'password')
    form.secret.setText(wrong)
    assert form.remember.isChecked()
    if mode == 'token':
        window.change_language('fr')
        assert dialog.next_button.text() == 'Connecter'
        assert form.layout().labelForField(form.secret).text() == 'Jeton d’accès'
        assert form.mode.currentData() == 'token' and form.secret.text() == wrong and form.remember.isChecked()
    dialog.next_button.click()
    wait(app, lambda: not dialog.pending)
    assert dialog.status.text() == window.tr_key('connection_webdav_auth')
    assert calls == [('verify', wrong)]
    assert not window.online_profiles and not dialog.config.read_text()

    form.secret.setText(correct)
    dialog.next_button.click()
    wait(app, lambda: not dialog.pending and right.directory == root)
    assert calls == [('verify', wrong), ('verify', correct), ('store', correct)]
    profile, = window.online_profiles
    assert profile['webdav_url'] == endpoint and profile['remember_secret']
    assert all(secret not in dialog.config.read_text() + json.dumps(window.online_profiles)
               for secret in (wrong, correct))
    alias = online_ui.mount_path(window.state_dir, profile['id'])
    assert alias in cloud_trash.alias_roots(window, 'pcloud')
    entry = SimpleNamespace(path=alias / 'Prüfung.txt', cloud_stamp=None)
    assert cloud_trash.needs_provider_trash(window, entry)

    if mode == 'password':
        dialog.start_new('webdav')
        form.host.setText(endpoint)
        form.user.setText('test-user')
        dialog.next_button.click()
        assert not dialog.pending and window.online_profiles == [profile]
        assert dialog.saved.currentData() == profile
    else:
        # A session-only bearer cannot be replaced under the old profile ID.
        profile['remember_secret'] = False
        window.server_secrets.clear()
        dialog.reload(profile['id'])
        window.open_online_profile(profile)
        assert dialog.isVisible() and form.mode.currentData() == 'token'
        assert not dialog.pending and not form.secret.text()
        form.secret.setText(correct)
        dialog.next_button.click()
        wait(app, lambda: not dialog.pending)
        assert len(window.online_profiles) == 2
        assert window.online_profiles[0] == profile
        assert window.online_profiles[1]['id'] != profile['id']

    saved_profiles = window.online_profiles.copy()
    dialog.start_new('webdav')
    dialog.show()
    form.secret.setText(wrong)
    dialog.cancel_button.click()
    assert not dialog.isVisible() and not form.secret.text()
    assert window.online_profiles == saved_profiles


@pytest.mark.parametrize('action', ['edit_saved', 'reconnect_saved'])
def test_missing_server_settings_do_not_discard_saved_connection(window, monkeypatch, action):
    from opencommander import server_connections as server, online_ui

    section, options = server.webdav_settings('https://qa.example.org/first', 'qa', 'password')
    profile = dict(id='oc_offline', kind='webdav', name='QA WebDAV', remember_secret=True, **options)
    window.online_profiles = [profile]
    monkeypatch.setattr(online_ui, 'remote_location', lambda *_: False)
    window.online_locations()
    dialog = window.online_dialog
    dialog.reload(profile['id'])
    getattr(dialog, action)()
    assert dialog.status.text() == window.tr_key('connection_changed')
    assert dialog.server_form.identifier is None and not dialog.server_form.secret.text()
    assert window.online_profiles == [profile] and dialog.saved.currentData() == profile
    server.write_config(dialog.config, profile['id'], section)
    getattr(dialog, action)()
    assert dialog.server_form.identifier == profile['id']
    assert dialog.server_form.existing_secret and not dialog.server_form.secret.text()
    dialog.close()


@pytest.mark.skipif(os.name == 'nt', reason='Managed WebDAV is enabled on Linux')
@pytest.mark.parametrize('scenario', ['edit', 'legacy_duplicates', 'same_profile', 'other_user'])
def test_webdav_existing_endpoint_does_not_duplicate_profiles(window, monkeypatch, scenario):
    from opencommander import server_connections as server

    profiles = []
    for name in ('original', 'saved', 'duplicate'):
        host = 'https://qa.example.org/' + ('first' if name == 'original' else 'second')
        _, options = server.webdav_settings(host, 'qa', 'password')
        profiles.append(dict(id='oc_' + name, kind='webdav', name=name, **options))
    window.online_profiles = profiles[:] if scenario == 'legacy_duplicates' else profiles[:2]
    original = [dict(profile) for profile in window.online_profiles]
    window.online_locations()
    dialog = window.online_dialog
    for profile in original:
        section, _ = server.webdav_settings(profile['webdav_url'], 'qa', 'password')
        server.write_config(dialog.config, profile['id'], section)
    previous = dialog.config.read_bytes()
    dialog.reload('oc_original')
    if scenario in ('same_profile', 'edit'):
        dialog.edit_saved()
    else:
        dialog.start_new('webdav')
    form = dialog.server_form
    form.host.setText('https://qa.example.org/' + ('first/' if scenario == 'same_profile' else 'second/'))
    form.user.setText('other' if scenario == 'other_user' else 'qa')
    form.secret.setText('synthetic')
    calls = []
    monkeypatch.setattr(dialog, 'work', lambda *args: calls.append('verify'))
    dialog.connect_server()
    assert dialog.config.read_bytes() == previous
    assert window.online_profiles == original
    if scenario in ('edit', 'legacy_duplicates'):
        assert not calls
        assert dialog.status.text() == window.tr_key('webdav_already_saved')
        assert not form.secret.text() and not form.identifier
        if scenario == 'edit':
            assert dialog.saved.currentData()['id'] == 'oc_saved'
        else:
            assert dialog.saved.currentIndex() == -1
    else:
        assert calls == ['verify']
    dialog.close()


@pytest.mark.parametrize('kind', ['sftp', 'ftp', 'ftps'])
@pytest.mark.parametrize('scenario', ['new_duplicate', 'edit_into_duplicate', 'same_profile', 'other_user', 'other_folder'])
def test_file_server_reuses_matching_saved_place(window, monkeypatch, kind, scenario):
    from opencommander import server_connections as server

    window.online_locations()
    dialog = window.online_dialog
    profiles = []
    for name, directory in [('original', 'first'), ('saved', 'second')]:
        section, options = server.settings(kind, 'qa.example.org', server.DEFAULT_PORTS[kind],
                                           'qa', 'password', directory=directory)
        profile = dict(id='oc_' + name, kind=kind, name=name, **options)
        profiles.append(profile)
        server.write_config(dialog.default_config, profile['id'], section)
    window.online_profiles = profiles[:]
    previous = dialog.default_config.read_bytes()
    dialog.reload('oc_original')
    if scenario in ('edit_into_duplicate', 'same_profile'):
        dialog.edit_saved()
    else:
        dialog.start_new(kind)
    form = dialog.server_form
    form.host.setText('QA.Example.ORG')
    form.port.setValue(server.DEFAULT_PORTS[kind])
    form.user.setText('other' if scenario == 'other_user' else 'qa')
    form.directory.setText({'same_profile': 'first', 'other_folder': 'third'}.get(scenario, 'second'))
    form.secret.setText('synthetic')
    calls = []
    monkeypatch.setattr(dialog, 'work', lambda *args: calls.append('save'))
    monkeypatch.setattr(dialog, 'confirm_ftp', lambda: True)
    dialog.connect_server()
    assert dialog.default_config.read_bytes() == previous
    assert window.online_profiles == profiles
    if scenario in ('new_duplicate', 'edit_into_duplicate'):
        assert not calls
        assert dialog.status.text() == window.tr_key('server_already_saved')
        assert dialog.saved.currentData() == profiles[1]
        assert not form.secret.text() and not form.identifier
    else:
        assert calls == ['save']
    dialog.close()


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux saved cloud connections')
@pytest.mark.parametrize('scenario', ['duplicate', 'other_account', 'other_start_folder', 'old_session_unavailable'])
def test_cloud_sign_in_keeps_distinct_connections(window, app, monkeypatch, scenario):
    import json
    from opencommander import cloud_account, cloud_vault, online_ui, server_connections

    saved = dict(id='oc_saved', kind='pcloud', name='Saved cloud', remote_directory='first')
    pending = dict(id='oc_pending', kind='pcloud', name='New cloud', cloud_keyring=True,
                   remote_directory='second' if scenario == 'other_start_folder' else 'first')
    window.online_profiles = [saved]
    window.online_locations()
    dialog = window.online_dialog
    dialog.start_new('pcloud')
    dialog.cloud_auth = True
    dialog.profile = pending
    pending_path = window.state_dir / 'pending.conf'
    dialog.config = pending_path
    section = dict(type='pcloud', hostname='eapi.pcloud.com')
    server_connections.write_config(dialog.default_config, saved['id'],
                                    dict(section, token='{"access_token":"saved"}'))
    server_connections.write_config(pending_path, pending['id'],
                                    dict(section, token='{"access_token":"pending"}'))
    previous = dialog.default_config.read_bytes()
    calls, stores, mounts = [], [], []

    def identity(kind, values, timeout):
        token = json.loads(values['token'])['access_token']
        calls.append(token)
        if token == 'saved' and scenario == 'old_session_unavailable':
            return ()
        return (kind, 'other' if token == 'saved' and scenario == 'other_account' else 'same')

    monkeypatch.setattr(cloud_account, 'provider_identity', identity)
    monkeypatch.setattr(cloud_vault, 'session_path', lambda *_: pending_path)
    monkeypatch.setattr(cloud_vault, 'save', lambda main, profile: stores.append(profile['id']))
    monkeypatch.setattr(online_ui, 'mount_profile',
                        lambda main, profile, cancel: mounts.append(profile['id']) or window.active.directory)
    dialog.question({})
    wait(app, lambda: not dialog.pending)
    assert dialog.default_config.read_bytes() == previous
    assert calls == ([] if scenario == 'other_start_folder' else ['pending', 'saved'])
    if scenario == 'duplicate':
        assert window.online_profiles == [saved] and dialog.saved.currentData() == saved
        assert dialog.status.text() == window.tr_key('server_already_saved')
        assert dialog.connected_profile_id == saved['id']
        assert not pending_path.exists() and not stores and not mounts
    else:
        assert window.online_profiles == [saved, pending]
        assert stores == mounts == [pending['id']]
        assert pending_path.exists()
    dialog.close()


@pytest.mark.skipif(os.name == 'nt', reason='Managed WebDAV is enabled on Linux')
def test_webdav_dialog_authenticates_a_loopback_https_server_with_its_ca(window, app, monkeypatch, tmp_path):
    import configparser
    import re
    import shutil
    import subprocess
    from opencommander import integrations, online_ui, rclone_runtime, server_connections as server

    rclone, openssl = shutil.which('rclone'), shutil.which('openssl')
    if not rclone or not openssl:
        pytest.skip('rclone and openssl are needed for the HTTPS test server')
    root = tmp_path / 'server-files'
    root.mkdir()
    mirror = tmp_path / 'verified-download'
    mirror.mkdir()
    cert, key, setup = (tmp_path / name for name in ('server.pem', 'key.pem', 'openssl.cnf'))
    setup.write_text('''[req]
distinguished_name=dn
x509_extensions=extensions
prompt=no
[dn]
CN=OpenCommander test server
[extensions]
basicConstraints=critical,CA:true
subjectAltName=IP:127.0.0.1
keyUsage=critical,digitalSignature,keyCertSign,keyEncipherment
extendedKeyUsage=serverAuth
''')
    subprocess.run([openssl, 'req', '-newkey', 'rsa:2048', '-nodes', '-x509', '-days', '1',
                    '-config', str(setup), '-out', str(cert), '-keyout', str(key)],
                   check=True, capture_output=True, timeout=10)
    log_path = tmp_path / 'webdav.log'
    username, password = 'fixture-user', 'loopback-fixture-password'
    environment = server.clean_rclone_environment(server.host_environment())
    environment.update(RCLONE_USER=username, RCLONE_PASS=password)
    with log_path.open('wb') as log:
        process = subprocess.Popen([rclone, '--config', os.devnull, 'serve', 'webdav', str(root),
                                    '--addr', '127.0.0.1:0', '--cert', str(cert), '--key', str(key),
                                    '--baseurl', '/dav/', '--log-level', 'INFO'],
                                   env=environment, stdin=subprocess.DEVNULL, stdout=log, stderr=log)
        try:
            def listening():
                output = log_path.read_text(errors='replace')
                if process.poll() is not None:
                    pytest.fail('Loopback WebDAV server stopped: ' + output)
                return re.search(r'https://127\.0\.0\.1:(\d+)', output)

            wait(app, listening)
            url = f'https://127.0.0.1:{listening()[1]}/dav/'
            payload = tmp_path / 'Prüfung.txt'
            payload.write_bytes(b'isolated OpenCommander WebDAV check\n')

            def read_back(main, profile, cancel):
                # The OS mount boundary uses a scratch directory here. The
                # transfer to and from the HTTPS server uses the saved profile.
                config = online_ui.private_config(main.state_dir)
                sections = configparser.ConfigParser(interpolation=None)
                sections.read(config)
                flags = server.webdav_flags(profile, sections[profile['id']])
                assert flags[-2:] == ('--ca-cert', str(cert.resolve())) and not cancel.is_set()
                environment = server.credential_environment(main, profile)
                prefix = [rclone, '--config', str(config), *flags, '--retries', '1', '--low-level-retries', '1']
                remote = profile['id'] + ':'
                for operation, origin, destination in (
                        ('copyto', str(payload), remote + 'Upload.txt'),
                        ('moveto', remote + 'Upload.txt', remote + payload.name),
                        ('copyto', remote + payload.name, str(mirror / payload.name))):
                    subprocess.run([*prefix, operation, '--', origin, destination], env=environment,
                                   capture_output=True, check=True, timeout=10)
                assert not (root / 'Upload.txt').exists()
                return mirror

            monkeypatch.setattr(integrations, 'invoke', lambda *args: [])
            monkeypatch.setattr(rclone_runtime, 'binary', lambda: rclone)
            monkeypatch.setattr(rclone_runtime, 'ensure_cloud_backend', lambda _: rclone)
            monkeypatch.setattr(online_ui, 'mount_profile', read_back)
            monkeypatch.setattr(server, 'keyring', lambda *args: pytest.fail('Fixture login is session only'))
            right = window.panes[1]
            window.activate(right)
            window.connections()
            connections = window.connections_dialog
            wait(app, lambda: not connections.pending)
            connections.focus_server_address()
            connections.protocol.setCurrentIndex(connections.protocol.findData('davs'))
            connections.address.setText(url)
            QTest.keyClick(connections.address, Qt.Key_Return)
            dialog = window.online_dialog
            form = dialog.server_form
            assert form.ca_row.isVisible()
            form.remember.setChecked(False)
            assert dialog.saved_controls.isHidden() and dialog.save_name.isHidden()
            form.user.setText(username)
            form.secret.setText(password)
            dialog.next_button.click()
            wait(app, lambda: not dialog.pending)
            assert dialog.status.text() == window.tr_key('connection_webdav_tls')
            assert not window.online_profiles
            form.ca_certificate.setText(str(cert))
            form.host.setText(url.replace('127.0.0.1', 'localhost'))
            form.secret.setText(password)
            dialog.next_button.click()
            wait(app, lambda: not dialog.pending)
            assert dialog.status.text() == window.tr_key('connection_webdav_tls')
            assert not window.online_profiles

            form.host.setText(url)
            form.secret.setText('incorrect-fixture-password')
            dialog.next_button.click()
            wait(app, lambda: not dialog.pending)
            assert dialog.status.text() == window.tr_key('connection_webdav_auth')
            assert not window.online_profiles and not dialog.config.read_text()

            form.secret.setText(password)
            dialog.next_button.click()
            wait(app, lambda: not dialog.pending, timeout=15)
            assert right.directory == mirror, dialog.status.text()
            assert (mirror / payload.name).read_bytes() == (root / payload.name).read_bytes() == payload.read_bytes()
            [profile] = window.online_profiles
            assert not dialog.saved_controls.isHidden() and not dialog.save_name.isHidden()
            assert profile['tls_ca_path'] == str(cert.resolve()) and not profile['remember_secret']
            assert password not in (dialog.config.read_text() + window.settings.value('online_profiles'))
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=5)


def test_connections_disconnect_failure_clears_busy(window, app, monkeypatch, tmp_path):
    from opencommander import integrations
    from opencommander.connections_ui import ConnectionsDialog
    from PySide6.QtWidgets import QMessageBox
    mount = tmp_path / 'USB'
    mount.mkdir()
    fixture = mount / 'Prüfung.txt'
    fixture.write_bytes(b'mounted test data')
    record = dict(id='file:///test', name='USB', kind='USB', path=str(mount),
                  mounted=True, eject=True, unmount=True)
    def invoke(action='list', identifier=''):
        if action == 'eject':
            raise RuntimeError('Device busy')
        return [record]
    monkeypatch.setattr(integrations, 'invoke', invoke)
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)
    dialog = ConnectionsDialog(window)
    wait(app, lambda: not dialog.pending)
    dialog.items.setCurrentItem(connection_rows(dialog)[record['id']])
    window.active.navigate(mount)
    pane = window.active
    wait(app, lambda: pane.listed_location == (mount, None, '') and pane.proxy.rowCount() == 1)
    pane.table.selectRow(0)
    old_history = list(pane.navigation)
    dialog.disconnect()
    wait(app, lambda: not dialog.pending)
    assert not window.busy
    assert 'Device busy' in dialog.status.text()
    assert pane.directory == mount and pane.navigation == old_history
    assert [entry.path for entry in pane.selected()] == [fixture]
    assert fixture.read_bytes() == b'mounted test data'
    dialog.close()


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux Secret Service')
def test_pcloud_regional_profiles_keep_separate_saved_account_properties(window, app, monkeypatch, tmp_path):
    import io
    import json
    from opencommander import cloud_account, cloud_listing, cloud_vault, online_ui, properties_ui, rclone_runtime
    from opencommander.server_connections import write_config
    from opencommander.ui import human_size

    runtime = tmp_path / 'pcloud-runtime'
    runtime.mkdir(mode=0o700)
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(runtime))
    monkeypatch.setattr(cloud_vault, 'runtime_is_tmpfs', lambda root: root == runtime)
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(online_ui, 'command_json', lambda *_a, **_kw: pytest.fail('Unexpected new login'))
    fixtures = {
        'oc_eu': ('EU Test', 'eapi.pcloud.com', 'eu-account@example.invalid', 8192),
        'oc_us': ('USA Test', 'api.pcloud.com', 'us-account@example.invalid', 16384),
    }
    profiles = [dict(id=key, name=row[0], kind='pcloud') for key, row in fixtures.items()]
    credentials = {}
    unavailable = set()
    quotas = []
    regional_requests = []

    def keyring(_state, identifier, action, value=None):
        if action == 'store':
            credentials[identifier] = value
            return True
        assert action == 'lookup'
        if identifier in unavailable:
            raise OSError('Private fixture keyring temporarily unavailable')
        return credentials[identifier]

    def metadata(command, cancel, deadline, *, environment, single_item, kind):
        assert single_item and kind == 'pcloud'
        identifier = command[-1].removesuffix(':')
        assert identifier in fixtures
        assert Path(command[command.index('--config') + 1]).stem == identifier
        if 'about' in command:
            quotas.append(identifier)
            return {'total': fixtures[identifier][3], 'used': 1024}
        assert 'config' in command and 'userinfo' in command
        return {}

    class Opener:
        def open(self, request, timeout):
            regional_requests.append(request.host)
            (identifier, row), = [(key, row) for key, row in fixtures.items() if row[1] == request.host]
            assert request.get_header('Authorization') == f'Bearer {identifier}_fixture'
            assert request.type == 'https' and request.selector == '/userinfo'
            return io.BytesIO(json.dumps({'result': 0, 'email': row[2]}).encode())

    monkeypatch.setattr(cloud_vault, 'credential', keyring)
    monkeypatch.setattr(cloud_listing, 'query', metadata)
    monkeypatch.setattr(cloud_account, 'build_opener', lambda *_: Opener())
    for profile in profiles:
        identifier = profile['id']
        path = cloud_vault.begin(window.state_dir, profile)
        write_config(path, identifier, {'type': 'pcloud', 'hostname': fixtures[identifier][1],
                                        'token': json.dumps({'access_token': identifier + '_fixture'})})
        cloud_vault.save(window.state_dir, profile)
        path.unlink()
    before = credentials.copy()
    window.online_profiles = profiles
    window.save_online_profiles()
    restarted = type(window)(window.state_dir, window.panes[0].directory, window.panes[1].directory)
    restarted.show()
    try:
        restarted.change_language('en')
        assert restarted.online_profiles == profiles
        assert not any(marker in online_ui.private_config(window.state_dir).read_text() for marker in ('api.pcloud.com', '_fixture'))
        unavailable.add('oc_eu')
        failed, healthy = [properties_ui.CloudPlaceDialog(restarted, profile) for profile in profiles]
        try:
            wait(app, lambda: restarted.tr_key('connection_unavailable') in failed.details.toPlainText()
                 and fixtures['oc_us'][2] in healthy.details.toPlainText())
            assert regional_requests == ['api.pcloud.com'] and quotas == ['oc_us']
            assert restarted.tr_key('connection_needs_login') not in failed.details.toPlainText()
            assert restarted.tr_key('cloud_total') + '  ' + human_size(16384) in healthy.details.toPlainText()
        finally:
            failed.close()
            healthy.close()
        unavailable.clear()
        recovered = properties_ui.CloudPlaceDialog(restarted, profiles[0])
        try:
            wait(app, lambda: fixtures['oc_eu'][2] in recovered.details.toPlainText())
            info = recovered.details.toPlainText()
            assert restarted.tr_key('cloud_total') + '  ' + human_size(8192) in info
            assert fixtures['oc_us'][2] not in info
            assert restarted.tr_key('cloud_free') + '  ' + restarted.tr_key('properties_provider_unknown') in info
            assert regional_requests == ['api.pcloud.com', 'eapi.pcloud.com'] and quotas == ['oc_us', 'oc_eu']
            assert credentials == before
        finally:
            recovered.close()
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible(), timeout=20)
        restarted.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux Secret Service')
def test_cloud_status_during_another_accounts_keyring_lookup(window, app, monkeypatch, tmp_path):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Event
    from opencommander import cloud_vault, connections_ui, integrations, server_connections

    runtime = tmp_path / 'private-runtime'
    runtime.mkdir(mode=0o700)
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(runtime))
    monkeypatch.setattr(cloud_vault, 'runtime_is_tmpfs', lambda root: root == runtime)
    slow = dict(id='oc_slow', name='Work', kind='drive', cloud_keyring=True)
    fast = dict(id='oc_fast', name='Personal', kind='drive', cloud_keyring=True)
    window.online_profiles = [slow, fast]
    monkeypatch.setattr(integrations, 'invoke', lambda *_: [])
    entered, release = Event(), Event()
    calls = []

    def backend(state, identifier, action, value=None):
        assert action == 'lookup'
        calls.append(identifier)
        if identifier == 'cloud-oc_slow':
            entered.set()
            assert release.wait(12)
        return f'[{identifier.removeprefix("cloud-")}]\ntype = drive\n'

    def check(config, profile, cancel, main):
        assert config.read_text().startswith('[' + profile['id'] + ']')
        return 'active'

    monkeypatch.setattr(server_connections, 'keyring', backend)
    monkeypatch.setattr(connections_ui, 'check_cloud', check)
    with ThreadPoolExecutor(max_workers=1) as pool:
        pending = pool.submit(cloud_vault.restore, window.state_dir, slow)
        try:
            wait(app, entered.is_set)
            window.connections()
            dialog = window.connections_dialog
            dialog.search.setText('Personal')
            wait(app, lambda: dialog.cloud_states.get('oc_fast') == 'active', timeout=3)
            assert dialog.cloud_states['oc_slow'] == 'checking'
            assert dialog.selected()['id'] == 'oc_fast'
            assert not pending.done()
        finally:
            release.set()
        assert pending.result().name == 'oc_slow.conf'
    wait(app, lambda: dialog.check_cancel is None)
    assert dialog.cloud_states == {'oc_slow': 'active', 'oc_fast': 'active'}
    assert calls == ['cloud-oc_slow', 'cloud-oc_fast']
    assert not hasattr(window, 'online_dialog')
    dialog.close()


def test_cloud_status_appears_while_another_account_waits(window, app, monkeypatch):
    from threading import Event
    from opencommander import connections_ui, integrations

    slow = dict(id='oc_slow', name='Work', kind='drive')
    fast = dict(id='oc_fast', name='Personal', kind='drive')
    offline = dict(id='oc_offline', name='Other', kind='dropbox')
    window.online_profiles = [slow, fast, offline]
    monkeypatch.setattr(integrations, 'invoke', lambda *_: [])
    waiting, release = Event(), Event()

    def check(config, profile, cancel, main):
        if profile == slow:
            waiting.set()
            release.wait(12)
            return 'repair'
        if profile == offline:
            raise OSError('private diagnostic')
        return 'active'

    monkeypatch.setattr(connections_ui, 'check_cloud', check)
    window.connections()
    dialog = window.connections_dialog
    try:
        wait(app, waiting.is_set)
        dialog.search.setText('Personal')
        wait(app, lambda: dialog.cloud_states.get('oc_fast') == 'active'
             and dialog.cloud_states.get('oc_offline') == 'unavailable', timeout=3)
        assert dialog.cloud_states['oc_slow'] == 'checking'
        assert dialog.selected()['id'] == 'oc_fast'
        assert window.tr_key('connection_active') in connection_rows(dialog)['oc_fast'].text()
        assert not hasattr(window, 'online_dialog')
    finally:
        release.set()
    wait(app, lambda: dialog.check_cancel is None)
    assert dialog.cloud_states == {'oc_slow': 'repair', 'oc_fast': 'active', 'oc_offline': 'unavailable'}
    assert dialog.search.text() == 'Personal' and dialog.selected()['id'] == 'oc_fast'
    dialog.search.setText('Other')
    assert dialog.repair_button.isEnabled()
    assert dialog.repair_button.text() == window.tr_key('connection_retry')
    assert 'private diagnostic' not in connection_rows(dialog)['oc_offline'].text()
    dialog.close()


def test_manual_refresh_replaces_pending_cloud_check(window, app, monkeypatch):
    from threading import Event
    from opencommander import connections_ui, integrations

    first_started, release_first = Event(), Event()
    checks = []
    window.online_profiles = [dict(id='oc_test', name='QA', kind='dropbox')]
    monkeypatch.setattr(integrations, 'invoke', lambda *_: [])

    def check(config, profile, cancel, main):
        checks.append(cancel)
        if len(checks) == 1:
            first_started.set()
            release_first.wait(5)
            return 'unavailable'
        return 'active'

    monkeypatch.setattr(connections_ui, 'check_cloud', check)
    window.connections()
    dialog = window.connections_dialog
    try:
        wait(app, first_started.is_set)
        dialog.refresh_button.click()
        assert checks[0].is_set()
        wait(app, lambda: dialog.check_cancel is None)
        assert len(checks) == 2 and dialog.cloud_states == {'oc_test': 'active'}
    finally:
        release_first.set()
    wait(app, lambda: not window.tasks and not dialog.pending)
    assert dialog.cloud_states == {'oc_test': 'active'}
    dialog.close()


def test_connections_edit_and_remove_one_saved_shortcut(window, app, monkeypatch):
    import json
    from opencommander import integrations, online_ui
    from PySide6.QtWidgets import QMessageBox

    first = dict(id='oc_one', kind='dropbox', name='One')
    second = dict(id='oc_two', kind='dropbox', name='Two')
    window.online_profiles = [first, second]
    config = online_ui.private_config(window.state_dir)
    config.write_text('[oc_one]\ntype = dropbox\n[oc_two]\ntype = dropbox\n')
    initial = config.read_bytes()
    monkeypatch.setattr(integrations, 'invoke', lambda *_: [])
    window.connections()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending and dialog.check_cancel is None)
    dialog.items.setCurrentItem(connection_rows(dialog)['oc_two'])
    assert dialog.edit_button.isEnabled()
    dialog.edit_button.click()
    wizard = window.online_dialog
    assert wizard.editing_profile == second
    wizard.name.setText('QA second')
    wizard.save_name.click()
    renamed = dict(second, name='QA second')
    assert window.online_profiles == [first, renamed]
    # A freshly connected profile can still be referenced by the wizard.
    wizard.profile = renamed
    wizard.close()
    wait(app, lambda: dialog.check_cancel is None)
    assert dialog.selected()['profile'] == renamed
    for language in ('fr', 'ar', 'zh-Hans', 'de'):
        window.change_language(language)
        app.processEvents()
        assert dialog.remove_button.isVisible()
        assert dialog.remove_button.text() == window.tr_key('settings_remove_shortcut')
        assert dialog.remove_button.width() >= dialog.remove_button.sizeHint().width()
    answers = iter([QMessageBox.No, QMessageBox.Yes])
    def answer(box):
        assert box.defaultButton() == box.button(QMessageBox.No)
        assert 'QA second' in box.text()
        return next(answers)
    monkeypatch.setattr(QMessageBox, 'exec', answer)
    dialog.remove_button.click()
    assert window.online_profiles == [first, renamed]
    dialog.remove_button.click()
    wait(app, lambda: dialog.check_cancel is None)
    assert window.online_profiles == [first] == json.loads(window.settings.value('online_profiles'))
    assert wizard.saved.count() == 1 and wizard.saved.currentData() == first
    assert not wizard.editing_profile and 'oc_two' not in connection_rows(dialog)
    assert config.read_bytes() == initial
    dialog.close()


@pytest.mark.parametrize('blocker', ['transfer', 'mounted', 'changed', 'login'])
def test_shortcut_removal_guard(window, monkeypatch, blocker):
    from opencommander import online_ui
    from PySide6.QtWidgets import QMessageBox

    profile = dict(id='oc_one', name='First', kind='dropbox')
    window.online_profiles = [profile]
    window.online_locations()
    wizard = window.online_dialog
    root = online_ui.mount_path(window.state_dir, profile['id'])
    pending = []
    monkeypatch.setattr(window.engine.transfers, 'jobs', lambda: pending)
    monkeypatch.setattr(online_ui, 'remote_location', lambda path: False)
    def answer(box):
        if blocker == 'mounted':
            monkeypatch.setattr(online_ui, 'remote_location', lambda path: path == root)
        if blocker == 'changed':
            window.online_profiles = [dict(profile, name='Second')]
        if blocker == 'login':
            wizard.profile = dict(profile, id='oc_login')
        if blocker == 'transfer':
            pending.append(dict(sources=[str(root / 'file.txt')], directory=str(window.state_dir),
                                component_budget=(255, False), move=False))
        return QMessageBox.Yes
    monkeypatch.setattr(QMessageBox, 'exec', answer)
    wizard.hide_button.click()
    assert window.online_profiles == [dict(profile, name='Second' if blocker == 'changed' else 'First')]
    assert wizard.status.text()
    pending.clear()
    wizard.profile = None
    wizard.close()


def test_connections_cloud_states_and_direct_repair(window, app, monkeypatch):
    from opencommander import cloud_listing, integrations, online_ui, rclone_runtime
    from PySide6.QtWidgets import QPushButton

    healthy = dict(id='oc_healthy', kind='onedrive', name='Healthy OneDrive', remote_directory='Work')
    expired = dict(id='oc_expired', kind='dropbox', name='Expired Dropbox')
    missing = dict(id='oc_missing', kind='drive', name='Missing Google login')
    offline = dict(id='oc_offline', kind='pcloud', name='Offline pCloud')
    window.online_profiles = [healthy, expired, missing, offline]
    config = online_ui.private_config(window.state_dir)
    config.write_text('''
[oc_healthy]
type = onedrive
token = {"access_token":"fixture"}
drive_id = fixture
drive_type = personal
[oc_expired]
type = dropbox
token = {"access_token":"fixture"}
[oc_offline]
type = pcloud
token = {"access_token":"fixture"}
''')
    calls = []
    monkeypatch.setattr(integrations, 'invoke', lambda *_: [])
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setenv('RCLONE_CONFIG_OC_HEALTHY_TYPE', 'local')

    def query(command, cancel, deadline, *, environment, kind, single_item, recover_access=None):
        if sys.platform == 'linux':
            assert callable(recover_access) == (kind in ('onedrive', 'dropbox'))
        remote = command[-1]
        assert kind == next(item['kind'] for item in window.online_profiles if item['id'] == remote.split(':')[0])
        calls.append(remote)
        assert single_item and '--ask-password=false' in command
        if remote == 'oc_healthy:Work':
            assert 'lsjson' in command and '--stat' in command
        else:
            assert 'about' in command and '--json' in command and 'lsjson' not in command
        assert 'RCLONE_CONFIG_OC_HEALTHY_TYPE' not in environment
        if remote == 'oc_expired:':
            raise cloud_listing.provider_error('invalid_grant')
        if remote == 'oc_offline:':
            raise cloud_listing.provider_error('503 Service Unavailable')
        return {'IsDir': True}

    logins = []
    monkeypatch.setattr(cloud_listing, 'query', query)
    monkeypatch.setattr(online_ui.OnlineDialog, 'reconnect_saved', lambda dialog: logins.append(dialog.saved.currentData()))
    monkeypatch.setattr(online_ui.OnlineDialog, 'next', lambda dialog: logins.append(dialog.provider.currentData()))
    window.connections()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending and dialog.check_cancel is None)
    assert sorted(calls) == ['oc_expired:', 'oc_healthy:Work', 'oc_offline:']
    assert dialog.cloud_states == {healthy['id']: 'active', expired['id']: 'repair',
                                  missing['id']: 'repair', offline['id']: 'unavailable'}
    assert all(dialog.cloud_states[row['id']] != 'checking' for row in window.online_profiles)
    assert 'fixture' not in '\n'.join(dialog.items.item(i).text() for i in range(dialog.items.count()))
    assert not logins and not hasattr(window, 'online_dialog')
    dialog.items.setCurrentItem(connection_rows(dialog)[offline['id']])
    assert dialog.repair_button.text() == window.tr_key('connection_retry')
    calls.clear()
    dialog.repair_button.click()
    wait(app, lambda: dialog.check_cancel is None)
    assert calls == ['oc_offline:']
    assert dialog.cloud_states[healthy['id']] == 'active'
    assert dialog.cloud_states[offline['id']] == 'unavailable'
    assert not logins and not hasattr(window, 'online_dialog')
    dialog.items.setCurrentItem(connection_rows(dialog)[expired['id']])
    dialog.search.setText('Dropbox')
    window.change_language('fr')
    assert dialog.search.text() == 'Dropbox'
    assert dialog.selected()['id'] == expired['id']
    assert dialog.findChild(QPushButton, 'addConnection').text() == 'Nouvelle connexion'
    assert connection_rows(dialog)[healthy['id']].text().split('\n')[1] == 'Active'
    assert dialog.repair_button.text() == 'Se reconnecter…'
    window.change_language('ar')
    assert dialog.layoutDirection() == Qt.RightToLeft and dialog.address.layoutDirection() == Qt.LeftToRight
    dialog.repair_button.click()
    assert logins == [expired]
    dialog.findChild(QPushButton, 'addConnection').menu().actions()[4].trigger()
    assert logins == [expired, 'pcloud']
    assert window.online_profiles == [healthy, expired, missing, offline]
    assert 'fixture' in config.read_text()
    dialog.close()


@pytest.mark.parametrize('suffix', ['png', 'jpg'])
def test_open_image_uses_internal_viewer(window, app, tmp_path, monkeypatch, suffix):
    from PySide6.QtGui import QImage, QColor, QDesktopServices
    from PySide6.QtWidgets import QLabel
    from opencommander.filesystem import Entry
    image = QImage(80, 60, QImage.Format_RGB32)
    image.fill(QColor('coral'))
    path = tmp_path / ('Bild.' + suffix)
    assert image.save(str(path))
    external = []
    monkeypatch.setattr(QDesktopServices, 'openUrl', lambda url: external.append(url))
    window.active.open_entry(Entry(path.name, path, False))
    wait(app, lambda: hasattr(window, 'preview_dialog'))
    wait(app, lambda: not window.preview_dialog.current_image.isNull())
    labels = window.preview_dialog.findChildren(QLabel)
    assert any(not label.pixmap().isNull() for label in labels)
    assert not external
    assert window.preview_dialog.play.isHidden()
    assert window.preview_dialog.seek.isHidden()
    window.preview_dialog.close()


def test_broken_image_shows_error(window, app, tmp_path):
    from PySide6.QtWidgets import QLabel
    from opencommander.filesystem import Entry
    path = tmp_path / 'broken.png'
    path.write_bytes(b'not a PNG image')
    window.open_entry(Entry(path.name, path, False))
    wait(app, lambda: hasattr(window, 'preview_dialog'))
    wait(app, lambda: window.preview_dialog.message.text() not in ('', 'Loading …', 'Laden …'))
    assert window.preview_dialog.current_image.isNull()
    assert not window.busy
    window.preview_dialog.close()


@pytest.mark.parametrize('accept', [False, True])
def test_default_manager_prompt_once(window, app, monkeypatch, tmp_path, accept):
    from opencommander import desktop
    from PySide6.QtWidgets import QMessageBox
    from types import SimpleNamespace
    applications = tmp_path / 'applications'
    applications.mkdir()
    (applications / 'opencommander.desktop').write_text('[Desktop Entry]\n')
    monkeypatch.setenv('XDG_DATA_HOME', str(tmp_path))
    questions, calls = [], []
    current = ['org.gnome.Nautilus.desktop']
    def question(*args):
        questions.append(args)
        return QMessageBox.Yes if accept else QMessageBox.No
    def run(command, **kwargs):
        calls.append(command)
        if command[:2] == ['xdg-mime', 'default']:
            current[0] = command[2]
        return SimpleNamespace(stdout=current[0] + '\n')
    monkeypatch.setattr(QMessageBox, 'question', question)
    monkeypatch.setattr(desktop.subprocess, 'run', run)
    desktop.ask_default(window)
    desktop.ask_default(window)
    assert len(questions) == 1
    wait(app, lambda: window.settings.value('default_manager_prompted', False, type=bool))
    assert len(calls) == (4 if accept else 0)
    if accept:
        assert calls[0][:2] == ['/usr/bin/python3', '-c']
        assert 'Gio.AppInfo.get_default_for_type' in calls[0][2]
        assert calls[2] == ['xdg-mime', 'default', 'opencommander.desktop', 'inode/directory']
        assert window.settings.value(desktop.PREVIOUS_HANDLER) == 'org.gnome.Nautilus.desktop'


@pytest.mark.parametrize('unchanged_mapping', [False, True])
def test_default_manager_failure_can_retry(window, app, monkeypatch, tmp_path, unchanged_mapping):
    from opencommander import desktop
    from PySide6.QtWidgets import QMessageBox
    from types import SimpleNamespace
    import subprocess
    applications = tmp_path / 'applications'
    applications.mkdir()
    (applications / 'opencommander.desktop').write_text('[Desktop Entry]\n')
    monkeypatch.setenv('XDG_DATA_HOME', str(tmp_path))
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)
    warnings = []
    monkeypatch.setattr(QMessageBox, 'warning', lambda *args: warnings.append(args))
    def fail(command, **kwargs):
        if command[:2] == ['xdg-mime', 'default']:
            if not unchanged_mapping:
                raise subprocess.CalledProcessError(1, 'xdg-mime')
            return SimpleNamespace(stdout='', returncode=0)
        return SimpleNamespace(stdout='org.gnome.Nautilus.desktop\n')
    monkeypatch.setattr(desktop.subprocess, 'run', fail)
    desktop.ask_default(window)
    wait(app, lambda: warnings)
    assert not window.settings.value('default_manager_prompted', False, type=bool)
    if unchanged_mapping:
        expected = ('Der Desktop hat die Zuordnung nicht übernommen.' if window.language == 'de' else
                    'The desktop did not apply the folder association.')
        assert warnings[0][-1] == expected


@pytest.mark.skipif(os.name == 'nt', reason='Linux user MIME association')
@pytest.mark.parametrize('external_change', [False, True])
def test_default_manager_settings_restore_previous_without_overwriting_external_change(window, app, monkeypatch, tmp_path,
                                                                                       external_change):
    from types import SimpleNamespace
    from PySide6.QtCore import QSettings
    from opencommander import desktop
    applications = tmp_path / 'applications'
    applications.mkdir()
    (applications / desktop.DESKTOP_ID).write_text('[Desktop Entry]\n')
    monkeypatch.setenv('XDG_DATA_HOME', str(tmp_path))
    previous = 'org.gnome.Nautilus.desktop'
    current = [previous]
    edited = []

    def xdg(command, **kwargs):
        if command[:2] == ['xdg-mime', 'default']:
            assert command[3] == 'inode/directory'
            edited.append(command[2])
            current[0] = command[2]
        return SimpleNamespace(stdout=current[0] + '\n')

    monkeypatch.setattr(desktop.subprocess, 'run', xdg)
    window.location_settings()
    window.location_settings_dialog.default_manager_button.click()
    settings = window.default_manager_dialog
    wait(app, lambda: settings.current == previous)
    settings.enable.click()
    wait(app, lambda: settings.current == desktop.DESKTOP_ID and settings.restore.isEnabled())
    saved = QSettings(window.settings.fileName(), QSettings.IniFormat)
    assert saved.value(desktop.PREVIOUS_HANDLER) == previous
    if external_change:
        current[0] = 'org.kde.dolphin.desktop'
    settings.restore.click()
    wait(app, lambda: not window.default_manager_pending)
    if external_change:
        assert current[0] == settings.current == 'org.kde.dolphin.desktop'
        assert edited == [desktop.DESKTOP_ID] and not settings.restore.isEnabled()
        assert settings.message.text() and window.settings.value(desktop.PREVIOUS_HANDLER) == previous
    else:
        assert current[0] == settings.current == previous
        assert edited == [desktop.DESKTOP_ID, previous]
        assert not window.settings.contains(desktop.PREVIOUS_HANDLER)
    settings.close()


def test_media_navigation_thumbnails_and_toggle(window, app):
    from opencommander.filesystem import Entry
    from PySide6.QtGui import QImage, QColor
    from PySide6.QtWidgets import QComboBox
    pane = window.panes[0]
    for name, color in [('01.png', 'red'), ('02.png', 'blue')]:
        image = QImage(120, 60, QImage.Format_RGB32)
        image.fill(QColor(color))
        assert image.save(str(pane.directory / name))
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 3)
    entry = next(e for e in pane.model.entries if e.name == '01.png')
    row = pane.model.entries.index(entry)
    pane.model.data(pane.model.index(row, 0), Qt.DecorationRole)
    key = window.thumbnails.key(entry, pane)
    wait(app, lambda: key in window.thumbnails.cache)
    assert window.thumbnails.cache[key] is not None
    assert not isinstance(window.mode, QComboBox)
    QTest.mouseClick(window.mode.switch, Qt.LeftButton)
    assert window.mode.currentData() == 'move'
    window.activate(pane)
    native = Entry('015.png', pane.directory / '015.png', False, google_native=True)
    pane.model.replace([*pane.model.entries, native])
    window.open_entry(entry)
    viewer = window.preview_dialog
    wait(app, lambda: not viewer.current_image.isNull())
    assert viewer.current_image.pixelColor(0, 0).red() == 255
    assert len(viewer.entries) == 2 and viewer.mute.isHidden() and viewer.volume.isHidden()
    viewer.activateWindow()
    viewer.setFocus()
    QTest.keyClick(viewer, Qt.Key_Right)
    wait(app, lambda: viewer.index == 1 and not viewer.current_image.isNull())
    assert viewer.current_image.pixelColor(0, 0).blue() == 255
    QTest.keyClick(viewer, Qt.Key_Left)
    wait(app, lambda: viewer.index == 0 and not viewer.current_image.isNull())
    viewer.close()


def test_audio_opens_in_media_viewer_and_stops_on_close(window, app):
    import wave
    from opencommander.filesystem import Entry
    from PySide6.QtMultimedia import QMediaPlayer
    path = window.panes[0].directory / 'tone.wav'
    with wave.open(str(path), 'wb') as output:
        output.setnchannels(1)
        output.setsampwidth(2)
        output.setframerate(8000)
        output.writeframes(b'\x00\x00' * 24000)
    window.open_entry(Entry(path.name, path, False))
    viewer = window.preview_dialog
    wait(app, lambda: Path(viewer.player.source().toLocalFile()) == path)
    assert viewer.play.isEnabled() and viewer.play.isVisible() and viewer.seek.isVisible()
    wait(app, lambda: viewer.player.duration() > 0 and viewer.player.playbackState() == QMediaPlayer.PlayingState)
    assert viewer.playback_clock.isVisible() and viewer.playback_clock.text().endswith(' / 0:03')
    assert viewer.mute.isVisible() and viewer.volume.isVisible()
    viewer.volume.setFocus()
    QTest.keyClick(viewer.volume, Qt.Key_Left)
    wait(app, lambda: abs(viewer.audio.volume() - 0.55) < 0.01)
    assert viewer.index == 0 and window.settings.value('preview_volume', type=int) == 55
    viewer.mute.setFocus()
    QTest.keyClick(viewer.mute, Qt.Key_Space)
    wait(app, viewer.audio.isMuted)
    assert viewer.player.playbackState() == QMediaPlayer.PlayingState
    assert window.settings.value('preview_muted', type=bool)
    viewer.play.click()
    wait(app, lambda: viewer.player.playbackState() == QMediaPlayer.PausedState)
    from PySide6.QtWidgets import QAbstractSlider
    viewer.seek.setPageStep(700)
    viewer.seek.triggerAction(QAbstractSlider.SliderPageStepAdd)
    wait(app, lambda: viewer.player.position() >= 700)
    viewer.seek_to(viewer.player.duration() - 10)
    viewer.play.click()
    wait(app, lambda: viewer.player.mediaStatus() == QMediaPlayer.EndOfMedia)
    viewer.play.click()
    wait(app, lambda: viewer.player.playbackState() == QMediaPlayer.PlayingState and viewer.player.position() < 2000)
    viewer.shutdown()
    wait(app, lambda: viewer.player.source().isEmpty())
    assert viewer.player.playbackState() == QMediaPlayer.StoppedState
    assert viewer.player.source().isEmpty()
    viewer.close()
    window.open_entry(Entry(path.name, path, False))
    reopened = window.preview_dialog
    assert reopened.volume.value() == 55 and reopened.audio.isMuted()
    reopened.close()


def test_video_plays_in_viewer(window, app, tmp_path):
    import shutil
    import subprocess
    from opencommander.filesystem import Entry
    if not shutil.which('ffmpeg'):
        pytest.skip('ffmpeg fixture generator not installed')
    path = tmp_path / 'movie.mp4'
    subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'color=c=red:s=160x90:d=1',
                    '-c:v', 'mpeg4', str(path)], check=True, timeout=10)
    window.open_entry(Entry(path.name, path, False))
    viewer = window.preview_dialog
    wait(app, lambda: viewer.video.videoSink().videoFrame().isValid())
    assert viewer.stack.currentWidget() == viewer.video
    assert not viewer.play.isHidden()
    assert not viewer.seek.isHidden()
    assert viewer.player.duration() > 0
    viewer.close()


def begin_file_drag(window, app, pane=None):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QMouseEvent
    left = pane or window.panes[0]
    viewport = left.table.viewport()
    start = left.table.visualRect(left.proxy.index(0, 0)).center()
    QTest.mousePress(viewport, Qt.LeftButton, pos=start)
    point = start + QPoint(QApplication.startDragDistance() + 25, 0)
    event = QMouseEvent(QEvent.MouseMove, QPointF(point), QPointF(viewport.mapToGlobal(point)),
                        Qt.NoButton, Qt.LeftButton, Qt.NoModifier)
    QApplication.sendEvent(viewport, event)
    app.processEvents()
    assert left.table.file_drag is not None
    return viewport, left.table.file_drag


def move_file_drag(viewport, global_point, app, modifiers=Qt.NoModifier):
    from PySide6.QtGui import QMouseEvent
    event = QMouseEvent(QEvent.MouseMove, QPointF(viewport.mapFromGlobal(global_point)), QPointF(global_point),
                        Qt.NoButton, Qt.LeftButton, modifiers)
    QApplication.sendEvent(viewport, event)
    app.processEvents()


def archive_drag_fixture(window, app):
    import zipfile
    left = window.panes[0]
    archive = left.directory / 'Fixture.zip'
    with zipfile.ZipFile(archive, 'w') as output:
        output.writestr('Sub/Readme.txt', b'ZIP drag contents')
        output.writestr('Sub/Photos/proof.txt', b'folder contents')
        output.writestr('unselected.txt', b'not dragged')
    left.navigate(archive.parent, archive, 'Sub/')
    wait(app, lambda: left.proxy.rowCount() == 2 and all(entry.archive_stamp for entry in left.model.entries))
    return archive


def test_archive_drag_copies_nested_members_on_move_mode_and_can_undo(window, app):
    from PySide6.QtCore import QPoint
    archive = archive_drag_fixture(window, app)
    proof = archive.read_bytes()
    left, right = window.panes
    output = right.directory / 'Readme.txt'
    output.write_text('existing contents')
    left.table.selectAll()
    window.mode.setCurrentIndex(1)
    viewport, drag = begin_file_drag(window, app)
    target = right.table.viewport().mapToGlobal(QPoint(20, 150))
    move_file_drag(viewport, target, app)
    assert drag.preview_mode == 'copy' and drag.marker.isVisible()
    assert not (right.directory / 'Photos').exists()
    QTest.mouseRelease(viewport, Qt.LeftButton, Qt.ShiftModifier, viewport.mapFromGlobal(target))
    copy = right.directory / 'Readme (2).txt'
    wait(app, lambda: not window.busy and copy.exists())
    assert output.read_text() == 'existing contents' and copy.read_bytes() == b'ZIP drag contents'
    assert (right.directory / 'Photos' / 'proof.txt').read_bytes() == b'folder contents'
    assert not (right.directory / 'Sub').exists() and archive.read_bytes() == proof
    assert window.engine.history[-1]['label'] == 'extract'
    window.undo()
    wait(app, lambda: not window.busy and not copy.exists())
    assert not (right.directory / 'Photos').exists()
    assert output.read_text() == 'existing contents' and archive.read_bytes() == proof


def test_archive_drag_rejects_an_archive_replaced_after_the_list_was_read(window, app):
    import zipfile
    from PySide6.QtCore import QPoint
    archive = archive_drag_fixture(window, app)
    left, right = window.panes
    viewport, _ = begin_file_drag(window, app)
    replacement = left.directory / 'Replacement.zip'
    with zipfile.ZipFile(replacement, 'w') as output:
        output.writestr('Sub/Photos/proof.txt', b'changed archive')
    os.replace(replacement, archive)
    target = right.table.viewport().mapToGlobal(QPoint(20, 150))
    move_file_drag(viewport, target, app)
    QTest.mouseRelease(viewport, Qt.LeftButton, pos=viewport.mapFromGlobal(target))
    wait(app, lambda: not window.busy and 'Archive changed' in window.status.text())
    assert not list(right.directory.iterdir()) and not window.engine.history


@pytest.mark.parametrize('reenter', [False, True])
def test_archive_drag_native_export_offers_files_and_copy_safe_reentry(window, app, monkeypatch, reenter):
    from PySide6.QtCore import QPoint
    from opencommander import ui
    archive = archive_drag_fixture(window, app)
    original = archive.read_bytes()
    window.mode.setCurrentIndex(1)
    right = window.panes[1]
    offered = []

    class Drag:
        def __init__(self, source): pass
        def setMimeData(self, mime): self.mime = mime
        def setPixmap(self, pixmap): assert not pixmap.isNull()
        def setHotSpot(self, point): pass
        def setDragCursor(self, pixmap, action): assert not pixmap.isNull()
        def deleteLater(self): pass
        def exec(self, actions, default):
            assert default == Qt.CopyAction
            assert actions == Qt.CopyAction
            offered.extend(Path(url.toLocalFile()) for url in self.mime.urls())
            folder, = offered
            assert folder.name == 'Photos' and (folder / 'proof.txt').read_bytes() == b'folder contents'
            if reenter:
                event = QDropEvent(QPointF(20, 150), actions, self.mime, Qt.LeftButton, Qt.ShiftModifier)
                right.table.dropEvent(event)
                assert event.isAccepted()
                assert not (right.directory / 'Photos').exists()
            return Qt.CopyAction

    monkeypatch.setattr(ui, 'QDrag', Drag)
    viewport, drag = begin_file_drag(window, app)
    try:
        target = window.mapToGlobal(QPoint(window.width() + 20, 200))
        move_file_drag(viewport, target, app)
        wait(app, lambda: bool(offered) and not window.busy and not window.tasks)
        assert drag.finished and window.native_file_drag is None and archive.read_bytes() == original
        if reenter:
            assert (right.directory / 'Photos' / 'proof.txt').read_bytes() == b'folder contents'
            wait(app, lambda: not offered[0].exists())
            assert window.engine.history[-1]['label'] == 'extract'
        else:
            assert offered[0].is_dir() and not list(right.directory.iterdir())
            assert not window.engine.history
    finally:
        QTest.mouseRelease(viewport, Qt.LeftButton)


def test_archive_drag_release_discards_a_late_export(window, app, monkeypatch):
    from threading import Event
    from PySide6.QtCore import QPoint
    from opencommander import file_drag, ui
    archive = archive_drag_fixture(window, app)
    proof = archive.read_bytes()
    export = file_drag.prepare_drag_export
    ready, proceed = Event(), Event()
    prepared = []

    def delayed_export(*args, **kwargs):
        result = export(*args, **kwargs)
        prepared.append(result[0])
        ready.set()
        assert proceed.wait(5)
        return result

    native_drags = []
    monkeypatch.setattr(file_drag, 'prepare_drag_export', delayed_export)
    monkeypatch.setattr(ui, 'QDrag', lambda *_: native_drags.append(True))
    viewport, drag = begin_file_drag(window, app)
    target = window.mapToGlobal(QPoint(window.width() + 20, 200))
    try:
        move_file_drag(viewport, target, app)
        assert ready.wait(5)
        assert prepared[0].is_dir()
        QTest.mouseRelease(viewport, Qt.LeftButton, pos=viewport.mapFromGlobal(target))
        assert drag.finished
    finally:
        proceed.set()
    wait(app, lambda: not prepared[0].exists())
    assert not native_drags and not window.engine.history and archive.read_bytes() == proof


@pytest.mark.parametrize('reentry', [None, 'copy', 'move'])
def test_google_native_drag_offers_export_and_reenters_with_original(window, app, monkeypatch, reentry):
    from PySide6.QtCore import QPoint
    from opencommander import google_documents, ui

    left, right = window.panes
    drive, source = select_workspace_document(window, monkeypatch)
    offered, exports = [], []
    destination = right.directory / source.name

    def export(selection, target, *_):
        assert selection['config'] == str(drive.config)
        assert selection['stamp'] == drive.selection()['stamp']
        assert selection['relative'] == 'left/' + drive.row()['Name']
        exports.append(target)
        target.write_bytes(b'verified export bytes')
        return google_documents.snapshot(target)

    class Drag:
        def __init__(self, source): pass
        def setMimeData(self, mime): self.mime = mime
        def setPixmap(self, pixmap): assert not pixmap.isNull()
        def setHotSpot(self, point): pass
        def setDragCursor(self, pixmap, action): assert not pixmap.isNull()
        def deleteLater(self): pass
        def exec(self, actions, default):
            assert default == Qt.CopyAction
            assert actions == Qt.CopyAction
            offered.extend(Path(url.toLocalFile()) for url in self.mime.urls())
            [staged] = offered
            assert staged != source and staged.name == source.name
            assert staged.read_bytes() == b'verified export bytes'
            if reentry is not None:
                # The source listing can refresh while Qt is processing the
                # native drag. Its snapshot still refers to the provider file.
                left.model.replace([])
                modifiers = Qt.ShiftModifier if reentry == 'move' else Qt.NoModifier
                event = QDropEvent(QPointF(20, 150), actions, self.mime, Qt.LeftButton, modifiers)
                right.table.dropEvent(event)
                assert event.isAccepted() and event.dropAction() == Qt.CopyAction
            assert not window.engine.transfers.jobs() and not destination.exists()
            return Qt.CopyAction

    monkeypatch.setattr(google_documents, 'export', export)
    monkeypatch.setattr(ui, 'QDrag', Drag)
    result = QSignalSpy(window.operation_finished)
    viewport, drag = begin_file_drag(window, app)
    try:
        point = window.mapToGlobal(QPoint(window.width() + 20, 200))
        move_file_drag(viewport, point, app)
        wait(app, lambda: drag.finished)
        assert offered and window.native_file_drag is None, window.status.text()
        assert drag.finished and not source.exists()
        if reentry is None:
            assert offered[0].is_file() and exports == offered
            assert drive.document['title'] == 'Plan' and not window.engine.history
            assert not destination.exists() and result.count() == 0
        else:
            wait(app, lambda: result.count() == 1 or (not window.busy and not offered[0].exists()))
            assert result.count() == 1, window.status.text()
            assert result.at(0)[0] is None
            wait(app, lambda: not offered[0].exists())
            assert destination.read_bytes() == b'verified export bytes'
            assert exports[0] == offered[0] and offered[0] not in exports[1:] and exports[1:]
            if reentry == 'move':
                assert drive.document['title'].startswith('.OpenCommander-Recovery-')
                window.actions['undo'].trigger()
                wait(app, lambda: result.count() == 2)
                assert result.at(1)[0] is None and not destination.exists()
            assert drive.document['title'] == 'Plan'
    finally:
        QTest.mouseRelease(viewport, Qt.LeftButton)


@pytest.mark.parametrize('route', ['toolbar', 'history', 'restart'])
def test_cloud_drop_immediate_undo(window, app, monkeypatch, verified_cloud_preview, route):
    from hashlib import sha256
    from threading import Event, current_thread, main_thread
    from PySide6.QtWidgets import QToolButton
    from opencommander import transfer_store

    left, right = window.panes
    window.resize(1350, 850)
    dest = right.directory / 'Destination'
    dest.mkdir()
    control = dest / 'Control.txt'
    control.write_bytes(b'keep')
    right.refresh()
    wait(app, lambda: right.proxy.rowCount() == 1)
    data = b'cloud drop'
    entry = verified_cloud_preview.display('Example.bin', data)
    # The simulated mount serves the same bytes as the provider listing.
    entry.path.parent.mkdir(parents=True, exist_ok=True)
    entry.path.write_bytes(data)
    target = dest / entry.name
    monkeypatch.setattr(window, 'transfer_mount_profiles', lambda _guards: [])
    window.history_dock.hide()
    hold, started, returned = Event(), Event(), Event()
    original = transfer_store.probe_conflicts

    def delayed(directory, names):
        if not started.is_set():
            started.set()
            assert current_thread() != main_thread()
            assert hold.wait(10)
            returned.set()
        return original(directory, names)

    def drop():
        point = right.table.viewport().mapToGlobal(right.table.visualRect(right.proxy.index(0, 0)).center())
        viewport, drag = begin_file_drag(window, app)
        modifiers = Qt.AltModifier if sys.platform == 'linux' else Qt.NoModifier
        move_file_drag(viewport, point, app, modifiers)
        assert drag.target[3] == dest
        QTest.mouseRelease(viewport, Qt.LeftButton, modifiers, pos=viewport.mapFromGlobal(point))
        assert drag.finished and left.table.file_drag is None

    def click(main, key):
        button = next(b for b in main.toolbar.findChildren(QToolButton) if b.property('actionKind') == key)
        assert button.isVisible() and button.isEnabled()
        QTest.mouseClick(button, Qt.LeftButton)

    result = QSignalSpy(window.operation_finished)
    try:
        if route != 'toolbar':
            monkeypatch.setattr(transfer_store, 'probe_conflicts', delayed)
            drop()
            wait(app, started.is_set)
            assert window.cancel_check_button.isVisible()
            QTest.mouseClick(window.cancel_check_button, Qt.LeftButton)
            assert not window.pending_transfer_checks and not target.exists() and not window.engine.history
        drop()
        wait(app, lambda: result.count() == 1)
        assert result.at(0)[0] is None
        assert sha256(target.read_bytes()).digest() == sha256(data).digest()
    finally:
        hold.set()
    if route != 'toolbar':
        wait(app, returned.is_set)
        wait(app, lambda: not window.pool.activeThreadCount())
        app.processEvents()
    assert len(window.engine.history) == 1
    assert not window.pending_transfer_checks and not window.engine.transfers.jobs()
    main = window
    if route == 'restart':
        window.close()
        wait(app, lambda: not window.isVisible())
        main = MainWindow(window.state_dir, right.directory, right.directory)
        main.show()
        wait(app, lambda: main.isVisible() and main.engine.can_undo)
    try:
        if route == 'toolbar':
            click(main, 'undo')
        else:
            click(main, 'history')
            wait(app, lambda: main.history_dock.isVisible() and main.history_panel.cards)
            QTest.mouseClick(main.history_panel.cards[0].undo_button, Qt.LeftButton)
        wait(app, lambda: not main.busy and not target.exists())
        assert sha256(control.read_bytes()).digest() == sha256(b'keep').digest()
        assert sha256(entry.path.read_bytes()).digest() == sha256(data).digest()
    finally:
        if main is not window:
            main.close()
            wait(app, lambda: not main.isVisible())


@pytest.mark.parametrize('kind,scenario', [('drive', 'file'), ('onedrive', 'file'), ('dropbox', 'folder'),
                                         ('pcloud', 'move-back'), ('iclouddrive', 'changed'),
                                         ('onedrive', 'changed-after-export'), ('onedrive', 'cancel')])
def test_native_cloud_drag_offers_only_verified_files(window, app, monkeypatch, kind, scenario):
    from hashlib import sha256
    import subprocess
    import threading
    from types import SimpleNamespace
    from PySide6.QtCore import QPoint
    from opencommander import cloud_read, cloud_trash, filesystem, online_ui, ui
    from opencommander.filesystem import Entry

    left, right = window.panes
    profile = dict(id='oc_drag', kind=kind, name='Cloud drag fixture')
    window.online_profiles = [profile]
    config = online_ui.private_config(window.state_dir)
    config.write_text(f'[oc_drag]\ntype = {kind}\n')
    mount = online_ui.mount_path(window.state_dir, profile['id'])
    folder = scenario == 'folder'
    source = mount / ('Cloud Folder' if folder else 'Cloud File.txt')
    contents = b'verified drag bytes'
    row = dict(Name=source.name, Path=source.name, ID='object-id',
               Size=-1 if folder else len(contents), IsDir=folder)
    digest = cloud_trash.configuration_digest(config, 'oc_drag:', kind)
    leaf = dict(Name='File.txt', Path='File.txt', ID='file-id', Size=len(contents), IsDir=False,
                Hashes={'sha256': sha256(contents).hexdigest()})
    empty = dict(Name='Empty', Path='Empty', ID='empty-id', Size=-1, IsDir=True)
    if scenario in ('move-back', 'changed-after-export'):
        mount.mkdir(parents=True)
        source.write_bytes(contents)
    if folder:
        remote_file = f'oc_drag:{source.name}/File.txt'
    else:
        remote_file = f'oc_drag:{source.name}'

    def query(command, *_args, **_kwargs):
        if command[-1] == 'oc_drag:':
            return [row]
        assert folder and command[-1] == f'oc_drag:{source.name}'
        return [leaf, empty]

    downloaded, offered = [], []
    downloading = threading.Event()
    killed = threading.Event()

    class Download:
        def __init__(self, command, *, stdout, **_kwargs):
            assert command[-1] == remote_file
            downloaded.append(Path(stdout.name))
            self.returncode = None if scenario == 'cancel' else 0
            stdout.write(contents[:8] if self.returncode is None else contents)
            stdout.flush()
            if scenario == 'changed':
                row['ID'] = 'different-id'
            downloading.set()

        def __enter__(self):
            return self

        def __exit__(self, *_):
            return False

        def poll(self):
            return self.returncode

        def wait(self, timeout=None):
            if self.returncode is None:
                time.sleep(.01)
                raise subprocess.TimeoutExpired('fixture-rclone', timeout)
            return self.returncode

        def kill(self):
            self.returncode = -9
            killed.set()

    class Drag:
        def __init__(self, _source): pass
        def setMimeData(self, mime): self.mime = mime
        def setPixmap(self, _pixmap): pass
        def setHotSpot(self, _point): pass
        def setDragCursor(self, _pixmap, _action): pass
        def deleteLater(self): pass

        def exec(self, action, default):
            assert default == Qt.CopyAction
            assert action == Qt.CopyAction
            [url] = self.mime.urls()
            staged = Path(url.toLocalFile())
            assert staged != source and staged.name == source.name
            offered.append(staged)
            if folder:
                assert (staged / leaf['Name']).read_bytes() == contents and (staged / empty['Name']).is_dir()
            else:
                assert staged.read_bytes() == contents
            if scenario in ('move-back', 'changed-after-export'):
                if scenario == 'changed-after-export':
                    row['ID'] = 'new-id'
                    source.write_bytes(b'new contents')
                    left.model.replace([Entry(source.name, source, False, 12,
                                              cloud_stamp=cloud_trash.selection_stamp(digest, row))])
                event = QDropEvent(QPointF(20, 150), action, self.mime, Qt.LeftButton, Qt.ShiftModifier)
                right.table.dropEvent(event)
                assert event.isAccepted() and event.dropAction() == Qt.CopyAction
                assert not window.engine.transfers.jobs()
            return Qt.CopyAction

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    monkeypatch.setattr(cloud_read, 'subprocess', SimpleNamespace(Popen=Download, DEVNULL=subprocess.DEVNULL,
                                                               TimeoutExpired=subprocess.TimeoutExpired))
    monkeypatch.setattr(filesystem, 'remote_location', lambda path: Path(path).is_relative_to(mount))
    monkeypatch.setattr(window, 'transfer_mount_profiles', lambda _guards: [])
    monkeypatch.setattr(ui, 'QDrag', Drag)
    left.model.replace([Entry(source.name, source, folder, max(0, row['Size']),
                              cloud_stamp=cloud_trash.selection_stamp(digest, row))])
    if scenario in ('file', 'folder'):
        window.mode.setCurrentIndex(1)
    result = QSignalSpy(window.operation_finished)
    viewport, drag = begin_file_drag(window, app)
    try:
        move_file_drag(viewport, window.mapToGlobal(QPoint(window.width() + 20, 200)), app)
        if scenario == 'cancel':
            wait(app, downloading.is_set)
            wait(app, lambda: '8 B' in window.status.text() and source.name in window.status.text())
            QTest.keyClick(viewport, Qt.Key_Escape)
            wait(app, lambda: killed.is_set() and not downloaded[0].exists())
            assert window.status.text() == window.tr_key('transfer_cancelled')
        wait(app, lambda: drag.finished)
        assert len(downloaded) == 1 and getattr(window, 'native_file_drag', None) is None
        target = right.directory / source.name
        if scenario in ('changed', 'cancel'):
            assert not offered and not target.exists() and result.count() == 0
            assert not downloaded[0].exists()
            if scenario == 'changed':
                assert window.status.text() == cloud_trash.CHANGED
        elif scenario in ('move-back', 'changed-after-export'):
            wait(app, lambda: result.count() == 1 and not offered[0].exists())
            if scenario == 'move-back':
                assert result.at(0)[0] is None and target.read_bytes() == contents and not source.exists()
            else:
                assert str(result.at(0)[0]) == cloud_trash.CHANGED
                assert not target.exists() and source.read_bytes() == b'new contents'
        else:
            assert offered[0].exists() and not mount.exists() and not target.exists() and not window.engine.history
    finally:
        QTest.mouseRelease(viewport, Qt.LeftButton)


@pytest.mark.parametrize('action', ['drag', 'clipboard'])
def test_google_drive_folder_offers_export_directory(window, app, monkeypatch, action):
    from PySide6.QtCore import QPoint
    from opencommander import cloud_trash, google_documents, ui
    from opencommander.filesystem import Entry

    drive, doc = select_workspace_document(window, monkeypatch)
    left = window.panes[0]
    source = doc.parent
    folder = dict(Name='left', Path='left', ID='folder_left', IsDir=True, Size=-1)
    digest = drive.selection()['stamp'][0]
    stamp = cloud_trash.selection_stamp(digest, folder)
    left.model.replace([Entry(source.name, source, True, cloud_stamp=stamp)])
    left.table.selectRow(0)
    replies = {
        '': [folder],
        'left': [dict(Name='Empty', Path='Empty', ID='empty_folder', IsDir=True, Size=-1), drive.row()],
    }
    monkeypatch.setattr(google_documents, 'list_rows', lambda _, relative, *a, **kw: replies[relative])

    def export(selection, target, *_):
        assert selection == drive.selection()
        target.write_bytes(b'native folder contents')
        return google_documents.snapshot(target)

    offered = []

    def receive(mime):
        [url] = mime.urls()
        path = Path(url.toLocalFile())
        assert path != source and path.name == source.name
        assert (path / 'Empty').is_dir()
        assert (path / 'Plan.docx').read_bytes() == b'native folder contents'
        offered.append(path)

    class Drag:
        def __init__(self, source): pass
        def setMimeData(self, mime): self.mime = mime
        def setPixmap(self, pixmap): pass
        def setHotSpot(self, point): pass
        def setDragCursor(self, pixmap, action): pass
        def deleteLater(self): pass
        def exec(self, actions, default):
            assert default == Qt.CopyAction
            assert actions == Qt.CopyAction
            receive(self.mime)
            return Qt.CopyAction

    monkeypatch.setattr(google_documents, 'export', export)
    if action == 'clipboard':
        clipboard = QApplication.clipboard()
        window.copy_clipboard(False)
        wait(app, lambda: clipboard.mimeData() and clipboard.mimeData().hasUrls())
        receive(clipboard.mimeData())
    else:
        monkeypatch.setattr(ui, 'QDrag', Drag)
        viewport, drag = begin_file_drag(window, app)
        try:
            move_file_drag(viewport, window.mapToGlobal(QPoint(window.width() + 20, 200)), app)
            wait(app, lambda: drag.finished)
        finally:
            QTest.mouseRelease(viewport, Qt.LeftButton)
    assert offered and not drive.patches and not window.engine.history and not source.exists()


@pytest.mark.parametrize('move', [False, True])
@pytest.mark.parametrize('target_kind', ['area', 'folder', 'tree'])
def test_mouse_gesture_starts_drag_and_transfers(window, app, move, target_kind):
    from PySide6.QtCore import QPoint
    left, right = window.panes
    window.resize(1350, 850); app.processEvents()
    window.mode.setCurrentIndex(int(move))
    destination = right.directory
    if target_kind != 'area':
        destination = right.directory / 'Destination'
        destination.mkdir()
        right.refresh()
        wait(app, lambda: right.proxy.rowCount() == 1)
    if target_kind == 'tree':
        index = right.tree_model.index(str(destination))
        # Keep this synthetic drop target independent of host drive enumeration
        # and asynchronous expansion/scrolling of the full filesystem tree.
        right.tree.setRootIndex(right.tree_model.index(str(right.directory)))
        right.tree.expand(right.tree_model.index(str(right.directory)))
        right.tree.scrollTo(index)
        wait(app, lambda: right.tree.visualRect(index).isValid())
        point = right.tree.viewport().mapToGlobal(right.tree.visualRect(index).intersected(right.tree.viewport().rect()).center())
    elif target_kind == 'folder':
        point = right.table.viewport().mapToGlobal(right.table.visualRect(right.proxy.index(0, 0)).center())
    else:
        point = right.table.viewport().mapToGlobal(QPoint(20, 150))
    modifiers = Qt.AltModifier if target_kind != 'area' and sys.platform == 'linux' else Qt.NoModifier
    before = len(window.engine.transfers.jobs())
    history_before = len(window.engine.history)
    viewport, drag = begin_file_drag(window, app)
    move_file_drag(viewport, point, app, modifiers)
    assert drag.ghost.isVisible() and drag.marker.isVisible()
    assert drag.target[3] == destination
    assert not (destination / 'Grüße.txt').exists()
    assert (left.directory / 'Grüße.txt').exists()
    assert len(window.engine.transfers.jobs()) == before  # Holding never creates a copy.
    assert drag.ghost.pos() == drag.root.mapFromGlobal(point) + QPoint(14, 14)
    QTest.mouseRelease(viewport, Qt.LeftButton, modifiers, pos=viewport.mapFromGlobal(point))
    wait(app, lambda: not window.busy)
    assert drag.finished and left.table.file_drag is None
    from PySide6.QtWidgets import QLabel
    assert not window.findChildren(QLabel, 'fileDragPreview')
    assert (destination / 'Grüße.txt').read_text() == 'Hello from OpenCommander'
    assert (left.directory / 'Grüße.txt').exists() == (not move)
    assert len(window.engine.history) == history_before + 1


@pytest.mark.parametrize('move', [False, True])
def test_internal_drag_of_folder_and_file_checks_both_roots_and_undo(window, app, move):
    from hashlib import sha256
    left, right = window.panes
    source = left.directory
    destination = right.directory / 'Destination'
    destination.mkdir()
    preserved = destination / 'Control.txt'
    preserved.write_bytes(b'Independent destination contents')
    folder = source / 'A folder 日本語'
    nested = folder / 'Subfolder'
    folder.mkdir()
    nested.mkdir()
    (nested / 'Payload.txt').write_bytes(b'File inside the selected folder')
    (folder / 'Empty').mkdir()
    standalone = source / 'Grüße.txt'
    standalone.write_bytes(b'Selected stand-alone file')
    files = {path.relative_to(source): sha256(path.read_bytes()).hexdigest()
             for path in (standalone, nested / 'Payload.txt')}
    window.resize(1350, 850)
    window.mode.setCurrentIndex(int(move))
    left.refresh()
    right.refresh()
    wait(app, lambda: left.proxy.rowCount() == 2 and right.proxy.rowCount() == 1)
    for row in range(left.proxy.rowCount()):
        left.table.selectionModel().select(left.proxy.index(row, 0),
                                          QItemSelectionModel.Select | QItemSelectionModel.Rows)
    assert {e.path for e in left.selected()} == {folder, standalone}
    target_index = right.proxy.index(0, 0)
    target_rect = right.table.visualRect(target_index).intersected(right.table.viewport().rect())
    assert target_rect.isValid()
    point = right.table.viewport().mapToGlobal(target_rect.center())
    viewport, drag = begin_file_drag(window, app)
    try:
        modifiers = Qt.AltModifier if sys.platform == 'linux' else Qt.NoModifier
        move_file_drag(viewport, point, app, modifiers)
        assert drag.target[3] == destination
        assert not window.engine.transfers.jobs()
    finally:
        QTest.mouseRelease(viewport, Qt.LeftButton, modifiers, pos=viewport.mapFromGlobal(point))
    wait(app, lambda: len(window.engine.history) == 1 and not window.busy)
    assert drag.finished
    for path, digest in files.items():
        assert sha256((destination / path).read_bytes()).hexdigest() == digest
        assert (source / path).exists() != move
    assert (destination / folder.name / 'Empty').is_dir()
    assert preserved.read_bytes() == b'Independent destination contents'
    window.undo()
    wait(app, lambda: not window.busy and not window.engine.history)
    public_names = {p.name for p in destination.iterdir() if not p.name.startswith('.OpenCommanderUndo-')}
    assert public_names == {preserved.name}
    assert preserved.read_bytes() == b'Independent destination contents'
    assert (folder / 'Empty').is_dir()
    assert all(sha256((source / path).read_bytes()).hexdigest() == digest for path, digest in files.items())


@pytest.mark.parametrize('cancel', ['escape', 'invalid_release', 'lost_focus'])
def test_drag_cancel_never_creates_transfer_or_leaves_preview(window, app, cancel):
    viewport, drag = begin_file_drag(window, app)
    before = len(window.engine.transfers.jobs())
    if cancel == 'escape':
        QTest.keyClick(viewport, Qt.Key_Escape)
    elif cancel == 'lost_focus':
        QApplication.sendEvent(window, QEvent(QEvent.WindowDeactivate))
    else:
        point = window.panes[0].title.mapToGlobal(window.panes[0].title.rect().center())
        move_file_drag(viewport, point, app)
        QTest.mouseRelease(viewport, Qt.LeftButton, pos=viewport.mapFromGlobal(point))
    assert drag.finished and not drag.ghost.isVisible()
    assert window.panes[0].table.file_drag is None
    assert QApplication.overrideCursor() is None
    assert len(window.engine.transfers.jobs()) == before
    assert (window.panes[0].directory / 'Grüße.txt').exists()


@pytest.mark.parametrize('destination', ['other_pane', 'external_window'])
@pytest.mark.parametrize('directory', [False, True], ids=['file', 'folder'])
def test_drag_rejects_source_replaced_after_mouse_press(window, app, monkeypatch, destination, directory):
    from PySide6.QtCore import QPoint
    from opencommander import ui

    left, right = window.panes
    name = 'Quellordner' if directory else 'Grüße.txt'
    source = left.directory / name
    if directory:
        source.mkdir()
        (source / 'contents.txt').write_bytes(b'original contents')
        left.refresh()
        wait(app, lambda: left.proxy.rowCount() == 2 and left.entry_at(left.proxy.index(0, 0)).path == source)
    viewport, drag = begin_file_drag(window, app)
    assert drag.paths == (source,) and str(source) in drag.source_stamps
    original = left.directory / 'Original'
    source.rename(original)
    content = b'other program replacement'
    if directory:
        source.mkdir()
        (source / 'contents.txt').write_bytes(content)
    else:
        source.write_bytes(content)
    native_calls = []
    monkeypatch.setattr(ui, 'QDrag', lambda *_args: native_calls.append(True))
    if destination == 'other_pane':
        point = right.table.viewport().mapToGlobal(QPoint(20, 150))
        move_file_drag(viewport, point, app)
        QTest.mouseRelease(viewport, Qt.LeftButton, Qt.ShiftModifier, viewport.mapFromGlobal(point))
    else:
        point = window.mapToGlobal(QPoint(window.width() + 20, 220))
        move_file_drag(viewport, point, app)
        QTest.mouseRelease(viewport, Qt.LeftButton)
    wait(app, lambda: drag.finished and not window.busy)
    assert 'drag source or destination has changed' in window.status.text()
    assert not native_calls and not window.engine.transfers.jobs() and not window.engine.history
    assert not (right.directory / name).exists()
    assert (source / 'contents.txt' if directory else source).read_bytes() == content
    assert original.exists()


@pytest.mark.parametrize(('mode', 'modifiers', 'keys', 'expected'), [
    ('move', Qt.ControlModifier, (Qt.Key_Control,), 'copy'),
    ('copy', Qt.ShiftModifier, (Qt.Key_Shift,), 'move'),
    ('copy', Qt.ControlModifier | Qt.ShiftModifier, (Qt.Key_Control, Qt.Key_Shift), 'blocked'),
])
def test_drag_modifiers_update_preview_and_queued_action(window, app, monkeypatch, mode, modifiers, keys, expected):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QKeyEvent
    window.mode.setCurrentIndex(int(mode == 'move'))
    left, right = window.panes
    queued = []
    monkeypatch.setattr(window, 'transfer', lambda move, paths, directory, **kw: queued.append((move, paths, directory)))
    viewport, drag = begin_file_drag(window, app)
    pos = right.table.viewport().mapToGlobal(QPoint(20, 150))
    move_file_drag(viewport, pos, app)
    assert drag.preview_mode == mode
    held = Qt.NoModifier
    for key in keys:
        QApplication.sendEvent(viewport, QKeyEvent(QEvent.KeyPress, key, held))
        held |= Qt.ShiftModifier if key == Qt.Key_Shift else Qt.ControlModifier
    assert drag.preview_mode == expected
    assert drag.marker.isVisible() == (expected != 'blocked') and not queued
    QTest.mouseRelease(viewport, Qt.LeftButton, modifiers, viewport.mapFromGlobal(pos))
    assert drag.finished and QApplication.overrideCursor() is None
    expected_calls = [(expected == 'move', (left.directory / 'Grüße.txt',), right.directory)]
    assert queued == (expected_calls if expected != 'blocked' else [])


@pytest.mark.parametrize(('mode', 'modifiers', 'actions', 'payload', 'move'), [
    ('move', Qt.ControlModifier, Qt.CopyAction | Qt.MoveAction, 'file', False),
    ('copy', Qt.ShiftModifier, Qt.CopyAction | Qt.MoveAction, 'file', True),
    ('copy', Qt.ControlModifier | Qt.ShiftModifier, Qt.CopyAction | Qt.MoveAction | Qt.LinkAction, 'file', None),
    ('move', Qt.ShiftModifier, Qt.MoveAction, 'file', None),
    ('copy', Qt.NoModifier, Qt.CopyAction, 'mixed', None),
    ('copy', Qt.NoModifier, Qt.CopyAction, 'relative', None),
])
def test_native_drop_negotiation_protects_sender_and_dispatches_selected_action(
        window, app, monkeypatch, mode, modifiers, actions, payload, move):
    left, right = window.panes
    window.mode.setCurrentIndex(int(mode == 'move'))
    queued = []
    monkeypatch.setattr(window, 'transfer', lambda name, paths, directory, **kw: queued.append((name, paths, directory)))
    path = left.directory / 'Grüße.txt'
    mime = QMimeData()
    if payload == 'relative':
        mime.setUrls([QUrl('file:relative.txt')])
    else:
        urls = [QUrl.fromLocalFile(str(path))]
        if payload == 'mixed':
            urls.append(QUrl('https://example.org/file.txt'))
        mime.setUrls(urls)
    event = QDropEvent(QPointF(20, 150), actions, mime, Qt.LeftButton, modifiers)
    right.table.dropEvent(event)
    assert path.exists()
    if move is None:
        assert not queued and not event.isAccepted()
    else:
        assert queued == [(move, [path], right.directory)]
        assert event.isAccepted() and event.dropAction() == Qt.CopyAction


@pytest.mark.parametrize(('widget', 'kind', 'language'), [
    ('table', 'text', 'fr'),
    ('tree', 'url', 'ar'),
])
def test_unsupported_native_drag_explains_how_to_drop_files(window, app, widget, kind, language):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QDragEnterEvent

    window.change_language(language)
    view = getattr(window.panes[1], widget)
    mime = QMimeData()
    if kind == 'text':
        mime.setText('A synthetic note')
    else:
        mime.setUrls([QUrl('https://example.invalid/synthetic')])
    hover = QDragEnterEvent(QPoint(15, 25), Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
    view.dragEnterEvent(hover)
    assert not hover.isAccepted() and not view.drop_hover.marker.isVisible()
    assert window.status.text() == window.tr_key('drop_unsupported_offer')
    assert 'synthetic' not in window.status.text()
    event = QDropEvent(QPointF(15, 25), Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
    view.dropEvent(event)
    assert not event.isAccepted() and not window.engine.transfers.jobs()
    assert window.status.text() == window.tr_key('drop_unsupported_offer')
    assert not window.engine.history
    assert (window.panes[0].directory / 'Grüße.txt').read_text() == 'Hello from OpenCommander'


@pytest.mark.parametrize('complete_selection', [True, False])
def test_wayland_move_receipt_waits_for_the_entire_selected_transfer(window, app, monkeypatch, complete_selection):
    from PySide6.QtCore import QObject

    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    second = left.directory / 'Second.txt'
    second.write_bytes(b'Second source')
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(path)) for path in (source, second)])
    receipt = QObject()
    mime.setProperty('openCommanderWaylandDropReceipt', receipt)
    dispatched = []

    def transfer(move, paths, directory, **options):
        dispatched.append((move, paths, directory, options['on_result'], options['drop']))
        return True

    monkeypatch.setattr(window, 'transfer', transfer)
    drop = QDropEvent(QPointF(20, 150), Qt.CopyAction | Qt.MoveAction, mime, Qt.LeftButton, Qt.NoModifier)
    right.table.dropEvent(drop)
    assert drop.isAccepted() and drop.dropAction() == Qt.MoveAction
    assert receipt.property('openCommanderWaylandDropDeferred') is True
    assert receipt.property('openCommanderWaylandDropResult') is None and not dispatched
    wait(app, lambda: dispatched)
    move, paths, destination, after, guards = dispatched[0]
    assert move and paths == [source, second] and destination == right.directory
    assert guards['sources'].keys() == {str(source), str(second)}
    records = [dict(source=str(path), kind='move', snapshot='verified') for path in paths]
    if not complete_selection:
        records.pop()
    after(dict(records=records))
    assert receipt.property('openCommanderWaylandDropResult') is complete_selection


@pytest.mark.parametrize('staged_move', [True, False])
def test_wayland_reentry_uses_the_compositor_move_only_for_a_staged_drag(window, staged_move):
    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(source))])
    mime.setProperty('openCommanderWaylandOfferAction', Qt.MoveAction.value)
    window.native_file_drag = dict(paths=(source,), mime=mime, directory=None, move_default=False,
                                   archive=None, source_entries=None, cloud_sources=None, staged_move=staged_move)
    drop = QDropEvent(QPointF(20, 150), Qt.CopyAction | Qt.MoveAction, mime, Qt.LeftButton, Qt.NoModifier)
    right.table.dropEvent(drop)
    assert drop.isAccepted()
    assert drop.dropAction() == (Qt.MoveAction if staged_move else Qt.CopyAction)
    assert window.native_file_drag['move'] is staged_move
    assert window.native_file_drag['directory'] == right.directory
    assert not window.engine.transfers.jobs()


def test_blocked_wayland_move_rejects_the_receipt_before_resume(window, app, monkeypatch):
    from PySide6.QtCore import QObject

    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(source))])
    receipt = QObject()
    mime.setProperty('openCommanderWaylandDropReceipt', receipt)
    run = window.run_copy_job

    def fail(identifier, engine):
        job = engine.transfers.get(identifier)
        job['status'] = 'blocked'
        engine.transfers.save(job)
        raise PermissionError('Test destination write rejected')

    monkeypatch.setattr(window, 'run_copy_job', fail)
    drop = QDropEvent(QPointF(20, 150), Qt.CopyAction | Qt.MoveAction, mime, Qt.LeftButton, Qt.NoModifier)
    right.table.dropEvent(drop)
    wait(app, lambda: receipt.property('openCommanderWaylandDropResult') is False)
    job, = window.engine.transfers.jobs()
    assert job['status'] == 'blocked' and source.exists() and not (right.directory / source.name).exists()
    monkeypatch.setattr(window, 'run_copy_job', run)
    window.transfers.resume_one(job['id'])
    wait(app, lambda: not window.engine.transfers.jobs())
    assert window.engine.transfers.finished_card(job['id'])['status'] == 'complete'
    assert receipt.property('openCommanderWaylandDropResult') is False


def test_move_conflict_dialog_accepts_escape_while_shift_is_active(window, app):
    from PySide6.QtCore import QTimer

    cancelled = []

    def press_escape():
        dialog = app.activeModalWidget()
        QTest.keyClick(dialog, Qt.Key_Escape, Qt.ShiftModifier)
        cancelled.append(dialog.clickedButton() == dialog.escapeButton())
        if dialog.isVisible():
            dialog.reject()

    QTimer.singleShot(0, press_escape)
    assert window.transfer_conflict_choice('test.txt', window.panes[0].directory, True) is None
    assert cancelled == [True]


def test_wayland_move_rejects_a_cancelled_conflict_prompt(window, app, monkeypatch):
    from PySide6.QtCore import QObject

    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    target = right.directory / source.name
    target.write_bytes(b'Existing destination')
    monkeypatch.setattr(window, 'transfer_conflict_choice', lambda *_args, **_kwargs: None)
    receipt = QObject()
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(source))])
    mime.setProperty('openCommanderWaylandDropReceipt', receipt)
    drop = QDropEvent(QPointF(20, 150), Qt.CopyAction | Qt.MoveAction, mime, Qt.LeftButton, Qt.NoModifier)
    right.table.dropEvent(drop)
    wait(app, lambda: receipt.property('openCommanderWaylandDropResult') is False)
    assert drop.isAccepted() and drop.dropAction() == Qt.MoveAction
    assert not window.engine.transfers.jobs() and not window.engine.history
    assert source.read_text() == 'Hello from OpenCommander' and target.read_bytes() == b'Existing destination'


@pytest.mark.parametrize('drag', [True, False])
def test_transfer_rechecks_target_after_conflict_dialog(window, app, monkeypatch, drag):
    left, right = window.panes
    target = right.directory
    original = target.with_name('previous-target')
    source = left.directory / 'Grüße.txt'
    (target / source.name).write_text('previous destination')

    def replace_target(name, directory, can_replace):
        assert name == source.name and can_replace
        assert directory == target
        target.rename(original)
        target.mkdir()
        return 'replace'

    monkeypatch.setattr(window, 'transfer_conflict_choice', replace_target)
    if drag:
        window.drop_files([source], True, target)
    else:
        window.activate(left)
        left.table.setFocus()
        left.table.selectionModel().select(left.proxy.index(0, 0), QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
        assert [entry.path for entry in left.selected()] == [source]
        QTest.keyClick(left.table, Qt.Key_F6)
    assert 'has changed' in window.status.text()
    assert not window.engine.transfers.jobs() and not window.engine.history
    assert source.read_text() == 'Hello from OpenCommander' and not list(target.iterdir())


@pytest.mark.parametrize('choice', ['keep', 'replace', 'skip', 'cancel'])
def test_local_transfer_resolves_distinct_conflicts_in_one_dialog(window, app, choice):
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QMessageBox

    left, right = window.panes
    sources = [left.directory / name for name in ('Bericht.txt', 'Fotos.txt', 'Frisch.txt')]
    for index, source in enumerate(sources):
        source.write_bytes(f'Quelle {index}'.encode())
    for index, source in enumerate(sources[:2]):
        (right.directory / source.name).write_bytes(f'Vorhanden {index}'.encode())
    expected_button = ('Überspringen' if window.language == 'de' else 'Skip') if choice == 'skip' else window.tr_key(choice)
    seen = []
    timer = QTimer()
    def answer():
        dialog = app.activeModalWidget()
        if not isinstance(dialog, QMessageBox):
            return
        seen.append((dialog.text(), dialog.detailedText()))
        button = next((button for button in dialog.buttons() if button.text() == expected_button), None)
        if button is None:
            dialog.reject()
        else:
            button.click()
    timer.timeout.connect(answer)
    timer.start(10)
    finished = QSignalSpy(window.operation_finished)
    try:
        window.transfer(False, sources, right.directory)
    finally:
        timer.stop()
    assert len(seen) == 1 and window.tr_key('transfer_conflicts_count').format(count=2) in seen[0][0]
    assert 'Bericht.txt' in seen[0][1] and 'Fotos.txt' in seen[0][1] and 'Frisch.txt' not in seen[0][1]
    fresh = right.directory / 'Frisch.txt'
    if choice == 'cancel':
        assert not window.engine.transfers.jobs() and not window.engine.history and not fresh.exists()
    else:
        wait(app, lambda: finished.count() == 1)
        assert finished.at(0)[0] is None and fresh.read_bytes() == sources[-1].read_bytes()
    for index, source in enumerate(sources[:2]):
        existing = right.directory / source.name
        assert existing.read_bytes() == (source.read_bytes() if choice == 'replace' else f'Vorhanden {index}'.encode())
        duplicate = right.directory / (source.stem + ' (2).txt')
        assert duplicate.exists() == (choice == 'keep')
        if choice == 'keep':
            assert duplicate.read_bytes() == source.read_bytes()
    if choice == 'replace':
        window.actions['undo'].trigger()
        wait(app, lambda: finished.count() == 2)
        assert finished.at(1)[0] is None and not fresh.exists()
        assert [(right.directory / item.name).read_bytes() for item in sources[:2]] == [b'Vorhanden 0', b'Vorhanden 1']


def test_keep_both_copy_retries_a_collision_at_the_final_rename(window, app, monkeypatch):
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QMessageBox
    from opencommander import operations

    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    original = right.directory / source.name
    original.write_bytes(b'already present')
    late = right.directory / 'Grüße (2).txt'
    final = right.directory / 'Grüße (3).txt'
    rename = operations.rename_new

    def other_client_arrives(payload, target):
        if target == late:
            with late.open('xb') as contender:
                contender.write(b'other application')
        return rename(payload, target)

    monkeypatch.setattr(operations, 'rename_new', other_client_arrives)
    choices = []
    timer = QTimer()

    def choose_keep():
        dialog = app.activeModalWidget()
        if isinstance(dialog, QMessageBox):
            name = window.tr_key('keep')
            for button in dialog.buttons():
                if button.text() == name:
                    choices.append(name)
                    button.click()
                    return
            dialog.reject()

    timer.timeout.connect(choose_keep)
    timer.start(10)
    finished = QSignalSpy(window.operation_finished)
    try:
        left.table.setFocus()
        left.table.selectRow(0)
        QTest.keyClick(left.table, Qt.Key_F5)
        wait(app, lambda: finished.count() >= 1)
    finally:
        timer.stop()
    assert choices == [window.tr_key('keep')]
    assert finished.at(0)[0] is None and final.read_bytes() == source.read_bytes()
    assert list(window.transfers.cards.values())[0].state == 'complete'
    window.actions['undo'].trigger()
    wait(app, lambda: finished.count() == 2)
    assert finished.at(1)[0] is None and not final.exists()
    assert original.read_bytes() == b'already present' and late.read_bytes() == b'other application'


def test_local_transfer_does_not_approve_the_same_destination_twice(window, app, monkeypatch):
    left, right = window.panes
    first = left.directory / 'Grüße.txt'
    second = left.directory / 'Other' / first.name
    second.parent.mkdir()
    second.write_bytes(b'other copy')
    target = right.directory / first.name
    target.write_bytes(b'old target')
    choices = []
    def choose(name, directory, can_replace):
        choices.append((name, directory, can_replace))
        return 'replace' if can_replace else 'keep'
    monkeypatch.setattr(window, 'transfer_conflict_choice', choose)
    finished = QSignalSpy(window.operation_finished)
    window.transfer(False, [first, second], right.directory)
    wait(app, lambda: finished.count() == 1)
    assert finished.at(0)[0] is None
    assert choices == [(first.name, right.directory, True), (first.name, right.directory, False)]
    assert target.read_bytes() == first.read_bytes()
    assert (right.directory / 'Grüße (2).txt').read_bytes() == second.read_bytes()


def test_keyboard_transfer_cannot_use_a_different_source_while_queued(window, app):
    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    original = source.read_bytes()
    window.transfers_paused = True
    window.activate(left)
    left.table.setFocus()
    left.table.selectionModel().select(left.proxy.index(0, 0), QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
    assert [entry.path for entry in left.selected()] == [source]
    QTest.keyClick(left.table, Qt.Key_F5)
    job, = window.engine.transfers.jobs()
    renamed = source.with_suffix('.retained')
    source.rename(renamed)
    source.write_bytes(b'unrelated source bytes')
    signal = QSignalSpy(window.operation_finished)
    window.transfers.resume_one(job['id'])
    wait(app, lambda: signal.count() == 1)
    assert 'The transfer source or destination has changed' in str(signal.at(0)[0])
    assert not list(right.directory.iterdir()) and not window.engine.history
    assert source.read_bytes() == b'unrelated source bytes' and renamed.read_bytes() == original
    assert window.engine.transfers.get(job['id'])['status'] == 'blocked'


@pytest.mark.parametrize('scenario', ['replace', 'changed_item', 'changed_folder', 'provider_only',
                                      'late_collision', 'late_keep_both', 'keep_both_lost_reply', 'paused',
                                      'mount_after_probe', 'retry_probe',
                                      'undo_replaced', 'undo_move_replaced', 'undo_abandoned'])
def test_managed_cloud_conflicts_use_provider_identity(window, app, monkeypatch, scenario):
    from opencommander import cloud_trash, integrations, online_ui, resumable_copy, transfer_store, ui
    from opencommander.cloud_listing import CloudError
    from opencommander.operations import Cancelled, FileEngine
    from opencommander.transfer_store import probe_conflicts

    left, _ = window.panes
    source = left.directory / 'Sample.txt'
    source.write_bytes(b'new data')
    profile = dict(id='oc_transfer', kind='onedrive', name='Fixture')
    window.online_profiles = [profile]
    online_ui.private_config(window.state_dir).write_text('[oc_transfer]\ntype = onedrive\n')
    mount = online_ui.mount_path(window.state_dir, profile['id'])
    destination = mount / 'Folder'
    if scenario != 'mount_after_probe':
        destination.mkdir(parents=True)
    old = destination / source.name
    late_target = destination / 'Sample (2).txt'
    alternate_target = destination / 'Sample (3).txt'
    publication_attempts = []
    keep_both = scenario in ('late_keep_both', 'keep_both_lost_reply')
    folder = dict(Name=destination.name, Path=destination.name, ID='parent-id', IsDir=True, Size=-1)
    item = dict(Name=source.name, Path=source.name, ID='old-id', IsDir=False, Size=8)
    rows = []
    if keep_both or scenario in ('replace', 'changed_item', 'changed_folder', 'paused', 'retry_probe'):
        old.write_bytes(b'old data')
        rows.append(item)
    elif scenario == 'provider_only':
        rows.extend([dict(item, Name='SAMPLE.TXT', Path='SAMPLE.TXT'),
                     dict(item, ID='other-id', Name='Sample (2).txt', Path='Sample (2).txt')])

    offline = None
    published = False
    replaced_after_copy = False

    def query(command, *_args, **_kwargs):
        nonlocal offline
        if offline:
            offline = False
            raise CloudError('Simulated provider disconnect', True)
        if command[-1] == 'oc_transfer:':
            return [folder]
        assert command[-1] == 'oc_transfer:Folder'
        if published:
            entries = published_provider_rows(destination)
            if replaced_after_copy:
                entries = [dict(row, ID='different-provider-object') for row in entries]
            return entries
        return list(rows)

    def invoke(action, request):
        assert action == 'transfer-conflicts'
        assert scenario != 'mount_after_probe'
        return probe_conflicts(request['directory'], request['names'])

    prompts = []

    def choose(name, directory, allow_replace):
        assert directory == destination
        prompts.append((name, allow_replace))
        return 'replace' if allow_replace and not keep_both else 'keep'

    original_report = FileEngine.report_transfer
    paused = False

    def report(engine, phase, name=''):
        nonlocal offline, paused, published
        original_report(engine, phase, name)
        if phase == 'verifying_provider':
            published = True
            if scenario == 'undo_abandoned' and offline is None:
                offline = True
        if phase == 'publishing':
            if scenario == 'changed_item':
                item['ID'] = 'new-id'
            elif scenario == 'changed_folder':
                folder['ID'] = 'new-folder-id'
            elif scenario == 'late_collision':
                old.write_bytes(b'old data')
                rows[:] = [item]
            elif scenario == 'paused' and not paused:
                paused = True
                engine.pause.set()
                engine.cancel.set()
                engine.check_cancel()
            elif scenario == 'retry_probe' and offline is None:
                offline = True

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    monkeypatch.setattr(integrations, 'invoke', invoke)
    monkeypatch.setattr(ui, 'remote_location', lambda path: mount.exists() and Path(path).is_relative_to(mount))
    if scenario == 'mount_after_probe':
        mount_stamp = dict(root=str(mount), filesystem='fuse.rclone', device='oc_transfer:')
        original_identity = transfer_store.mount_identity

        def mount_identity(path):
            return mount_stamp if mount.exists() and Path(path).is_relative_to(mount) else original_identity(path)

        def mount_profile(_main, selected, _cancel):
            assert selected['id'] == profile['id']
            assert not mount.exists()
            destination.mkdir(parents=True)
            return mount

        monkeypatch.setattr(transfer_store, 'mount_identity', mount_identity)
        monkeypatch.setattr(resumable_copy, 'mount_identity', mount_identity)
        monkeypatch.setattr(online_ui, 'mount_profile', mount_profile)
    else:
        monkeypatch.setattr(window, 'transfer_mount_profiles', lambda _guards: [])
    if keep_both:
        monkeypatch.setattr(resumable_copy, 'rclone_mount', lambda _path: (mount, 'oc_transfer:'), raising=False)
    if keep_both or scenario in ('mount_after_probe', 'undo_replaced', 'undo_abandoned'):
        original_stamp = cloud_trash.fresh_stamp

        def staged_stamp(scope, parent, name, cancel, **options):
            if parent == 'Folder' and name.startswith('.OpenCommanderTransfer-'):
                assert (destination / name).is_dir()
                return ['staging-folder', True, -1, '', {}, '']
            if parent.startswith('Folder/.OpenCommanderTransfer-') and name == 'payload':
                payload = mount / parent / name
                assert payload.read_bytes() == source.read_bytes()
                target = alternate_target if keep_both else old
                return ['published:' + str(target), False, payload.stat().st_size, '', {}, '']
            return original_stamp(scope, parent, name, cancel, **options)

        def publish_graph_stage(_engine, _scope, stage, target, root):
            nonlocal published
            assert root['cloud_stage_id'] == 'staging-folder'
            if keep_both:
                publication_attempts.append(target)
                if target == late_target:
                    # Graph sees the name before the mount or the next
                    # listing does. Only the explicit rejection is visible.
                    raise FileExistsError(errno.EEXIST, 'Provider rejected the occupied name')
                assert target == alternate_target
                late_target.write_bytes(b'second client')
            else:
                assert target == old and not old.exists()
            assert root['cloud_upload_id'] == 'published:' + str(target)
            (stage / 'payload').rename(target)
            if scenario == 'keep_both_lost_reply':
                published = True
                raise CloudError('Provider reply lost after publish', True)

        def remove_graph_stage(_engine, _scope, stage, root):
            assert root['cloud_stage_id'] == 'staging-folder'
            stage.rmdir()

        monkeypatch.setattr(cloud_trash, 'fresh_stamp', staged_stamp)
        monkeypatch.setattr(resumable_copy, 'publish_exclusive_onedrive', publish_graph_stage)
        monkeypatch.setattr(resumable_copy, 'clean_exclusive_onedrive_stage', remove_graph_stage)
    monkeypatch.setattr(window, 'transfer_conflict_choice', choose)
    monkeypatch.setattr(FileEngine, 'report_transfer', report)
    result = QSignalSpy(window.operation_finished)
    move = scenario.startswith('changed') or scenario in ('paused', 'undo_move_replaced')
    window.transfer(move, [source], destination)
    wait(app, lambda: result.count() == 1)
    if scenario == 'undo_move_replaced':
        assert not source.exists()
    else:
        assert source.read_bytes() == b'new data'
    if scenario == 'late_collision':
        assert 'The name is already in use' in str(result.at(0)[0])
        assert old.read_bytes() == b'old data' and not (destination / 'Sample (2).txt').exists()
        assert not prompts and not window.engine.can_undo
        assert window.engine.transfers.jobs()[0]['status'] == 'blocked'
        return
    if keep_both:
        engine = window.engine
        if scenario == 'keep_both_lost_reply':
            assert str(result.at(0)[0]) == 'Provider reply lost after publish'
            job, = engine.transfers.jobs()
            root, = job['roots']
            assert job['status'] == 'blocked' and root['status'] == 'publishing'
            assert alternate_target.read_bytes() == source.read_bytes()
            engine = FileEngine(window.state_dir)
            resumable_copy.transfer(engine, job['id'])
            assert not engine.transfers.jobs()
            assert not Path(root['staging']).exists()
        else:
            assert result.at(0)[0] is None
        assert prompts == [(source.name, True)]
        assert publication_attempts == [late_target, alternate_target]
        assert old.read_bytes() == b'old data'
        assert late_target.read_bytes() == b'second client'
        assert alternate_target.read_bytes() == source.read_bytes()
        operation, = engine.history
        record, = operation['records']
        assert record['cloud_publication']['stamps']['.'][1] == 'published:' + str(alternate_target)
        return
    if scenario == 'undo_abandoned':
        assert str(result.at(0)[0]) == 'Simulated provider disconnect'
        [job] = window.engine.transfers.jobs()
        assert job['status'] == 'blocked' and job['roots'][0]['status'] == 'published'
        window.transfers.cards[job['id']].cancel.click()
        wait(app, lambda: not window.busy and not window.transfers.generic_running
             and not window.engine.transfers.jobs())
        [operation] = FileEngine(window.state_dir).history
        window.engine.history[:] = [operation]
        [record] = operation['records']
        assert not (record.get('cloud_publication') or {}).get('stamps')
        undo_count = result.count() + 1
        window.actions['undo'].trigger()
        wait(app, lambda: result.count() == undo_count)
        assert operation['undo_error']['key'] == 'undo_target_changed'
        assert source.read_bytes() == old.read_bytes() == b'new data'
        assert list(destination.iterdir()) == [old]
        return
    if scenario == 'paused':
        assert isinstance(result.at(0)[0], Cancelled)
        job, = window.engine.transfers.jobs()
        assert job['status'] == 'paused' and old.read_bytes() == b'old data'
        assert (Path(job['roots'][0]['staging']) / 'payload').read_bytes() == b'new data'
        item['ID'] = 'new-id'
        window.transfers.cards[job['id']].resume.click()
        wait(app, lambda: result.count() == 2)
    elif scenario == 'retry_probe':
        assert str(result.at(0)[0]) == 'Simulated provider disconnect'
        job, = window.engine.transfers.jobs()
        assert job['status'] == 'blocked' and job['roots'][0]['status'] == 'copying'
        assert old.read_bytes() == b'old data'
        assert (Path(job['roots'][0]['staging']) / 'payload').read_bytes() == b'new data'
        window.transfers.cards[job['id']].resume.click()
        wait(app, lambda: result.count() == 2)
    if scenario.startswith('changed') or scenario == 'paused':
        assert str(result.at(result.count() - 1)[0]) == cloud_trash.CHANGED
        assert old.read_bytes() == b'old data'
        assert source.read_bytes() == b'new data'
        assert prompts == [(source.name, True)]
        job, = window.engine.transfers.jobs()
        assert job['status'] == 'blocked'
        binding = job['cloud_target']
        assert binding['scope']['folder_id'] == 'parent-id'
        assert binding['replacements'][str(source)][0] == 'old-id'
    else:
        assert result.at(result.count() - 1)[0] is None
        if scenario in ('replace', 'retry_probe'):
            assert prompts == [(source.name, True)]
            target = old
        elif scenario in ('mount_after_probe', 'undo_replaced', 'undo_move_replaced'):
            assert not prompts
            target = old
        else:
            assert prompts == [(source.name, False)] and not old.exists()
            target = destination / 'Sample (3).txt'
        assert target.read_bytes() == b'new data'
        if scenario in ('undo_replaced', 'undo_move_replaced'):
            # The mounted file still has the same contents and local stat data.
            # A fresh provider listing reports a different object at that name.
            replaced_after_copy = True
            [operation] = FileEngine(window.state_dir).history
            window.engine.history[:] = [operation]
            undo_count = result.count() + 1
            window.actions['undo'].trigger()
            wait(app, lambda: result.count() == undo_count)
            assert operation['undo_error']['key'] == 'undo_target_changed'
            assert source.exists() == (not move) and target.read_bytes() == b'new data'
            [record] = operation['records']
            assert record['cloud_publication']['stamps']['.'][1] == 'published:' + str(target)
            replaced_after_copy = False
            offline = True
            undo_count += 1
            window.actions['undo'].trigger()
            wait(app, lambda: result.count() == undo_count)
            assert operation['undo_error']['message'] == 'Simulated provider disconnect'
            assert source.exists() == (not move) and target.read_bytes() == b'new data'
        undo_count = result.count() + 1
        window.actions['undo'].trigger()
        wait(app, lambda: result.count() == undo_count)
        assert result.at(undo_count - 1)[0] is None
        if scenario in ('replace', 'retry_probe'):
            assert target.read_bytes() == b'old data'
        else:
            assert not target.exists()
        assert source.read_bytes() == b'new data'


def test_cloud_readback_and_local_copies_share_parallel_limit(window, app, monkeypatch):
    from hashlib import sha256
    from threading import Event
    from opencommander import cloud_trash, external_cloud, integrations, resumable_copy, transfer_store, ui
    from opencommander.operations import FileEngine

    source, target = (pane.directory for pane in window.panes)
    cloud_source = source / 'Upload.txt'
    cloud_source.write_bytes(b'Synthetic cloud content')
    locals_ = [source / f'Local-{index}.txt' for index in range(1, 5)]
    for path in locals_:
        path.write_bytes(path.name.encode())
    mount = window.state_dir.parent / 'cloud-mount'
    cloud = mount / 'Team'
    cloud.mkdir(parents=True)
    uploaded = cloud / cloud_source.name
    config = window.state_dir / 'shared-rclone.conf'
    config.write_text('[external]\ntype = drive\ntoken = {"access_token":"fixture","refresh_token":"fixture"}\n')
    profile = dict(id='external_fixture', name='QA Drive', kind='drive', external=True, readback=True,
                   mount_root=str(mount), config_path=str(config), remote_base='external:Work')
    window.external_cloud_profiles = [profile]
    monkeypatch.setattr(external_cloud, 'discover', lambda: [profile])
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path).is_relative_to(mount))
    monkeypatch.setattr(integrations, 'invoke', lambda action, request:
                        transfer_store.probe_conflicts(request['directory'], request['names']))
    original_mount = transfer_store.mount_identity
    def mount_identity(path):
        if Path(path).is_relative_to(mount):
            return dict(root=str(mount), filesystem='fuse.rclone', device='external:Work')
        return original_mount(path)
    monkeypatch.setattr(transfer_store, 'mount_identity', mount_identity)
    monkeypatch.setattr(resumable_copy, 'mount_identity', mount_identity)
    started = {p: Event() for p in [cloud_source, *locals_]}
    release = {p: Event() for p in started}

    def query(command, *_args, **_kwargs):
        if command[-1] == 'external:Work':
            return [dict(Name='Team', Path='Team', ID='team', IsDir=True, Size=-1)]
        assert command[-1] == 'external:Work/Team'
        if uploaded.is_file():
            started[cloud_source].set()
            assert release[cloud_source].wait(15)
            data = uploaded.read_bytes()
            return [dict(Name=uploaded.name, Path=uploaded.name, ID='file', IsDir=False, Size=len(data),
                         Hashes={'SHA-256': sha256(data).hexdigest()})]
        return []

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    original_copy = FileEngine.copy_file
    def copy(engine, path, destination):
        if path in locals_ and engine.resuming_copy:
            started[path].set()
            assert release[path].wait(15)
        return original_copy(engine, path, destination)
    monkeypatch.setattr(FileEngine, 'copy_file', copy)
    queue = window.transfers
    queue.parallel.setValue(1)
    finished = []
    try:
        window.transfer(paths=[cloud_source], directory=cloud, on_result=finished.append)
        wait(app, started[cloud_source].is_set)
        assert len(queue.active) == 1
        for path in locals_:
            window.transfer(paths=[path], directory=target, on_result=finished.append)
        assert all(not started[path].is_set() for path in locals_)
        for count in (2, 3, 4):
            queue.parallel.group.button(count).click()
            wait(app, started[locals_[count - 2]].is_set)
            assert len(queue.active) == count
        assert not started[locals_[3]].is_set()
        queue.parallel.group.button(1).click()
        assert len(queue.active) == 4
        for remaining, path in zip((3, 2, 1), locals_):
            release[path].set()
            wait(app, lambda: len(queue.active) == remaining)
            assert not started[locals_[3]].is_set()
        release[cloud_source].set()
        wait(app, started[locals_[3]].is_set)
        assert len(queue.active) == 1
    finally:
        for event in release.values():
            event.set()
    wait(app, lambda: not window.busy and len(finished) == 5)
    assert all(isinstance(result, dict) for result in finished)
    assert all(card.state == 'complete' for card in queue.cards.values())
    assert len(window.engine.history) == 5
    assert uploaded.read_bytes() == cloud_source.read_bytes()
    assert all((target / path.name).read_bytes() == path.read_bytes() for path in locals_)


@pytest.mark.parametrize('resume', ['writeback', 'same_account', 'mixed_queue', 'different_account', 'unknown_namespace'])
def test_external_writeback_move_waits_for_provider_bytes(window, app, monkeypatch, resume):
    from hashlib import sha256
    import json
    import threading
    from opencommander import cloud_targets, cloud_trash, external_cloud, integrations, resumable_copy, transfer_store, ui
    from opencommander.operations import Cancelled

    left, _ = window.panes
    source = left.directory / 'Local.txt'
    payload = b'small external upload'
    source.write_bytes(payload)
    mount = window.state_dir.parent / 'external'
    destination = mount / 'Team'
    destination.mkdir(parents=True)
    target = destination / source.name
    config = window.state_dir / 'shared-rclone.conf'

    def authorize(access, account):
        token = json.dumps(dict(access_token=access, refresh_token=account, expiry='2026-12-31'))
        config.write_text(f'[external]\ntype = drive\ntoken = {token}\n')

    authorize('first-access', 'first-account')
    profile = dict(id='external_fixture', name='External Drive', kind='drive', external=True,
                   readback=resume != 'unknown_namespace',
                   mount_root=str(mount), config_path=str(config), remote_base='external:Work')
    window.external_cloud_profiles = [profile]
    monkeypatch.setattr(external_cloud, 'discover', lambda: [profile])
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path).is_relative_to(mount))
    monkeypatch.setattr(integrations, 'invoke',
                        lambda action, request: transfer_store.probe_conflicts(request['directory'], request['names']))
    original_mount = transfer_store.mount_identity
    mount_proof = dict(root=str(mount), filesystem='fuse.rclone', device='external:Work')

    def mounted(path):
        return mount_proof if Path(path).is_relative_to(mount) else original_mount(path)

    monkeypatch.setattr(transfer_store, 'mount_identity', mounted)
    monkeypatch.setattr(resumable_copy, 'mount_identity', mounted)
    verifying = threading.Event()
    synced = threading.Event()
    requests = []
    folder = dict(Name='Team', Path='Team', ID='folderId', IsDir=True, Size=-1)
    item = dict(Name=target.name, Path=target.name, ID='newFileId', IsDir=False, Size=len(payload),
                Hashes={'SHA-256': sha256(payload).hexdigest()})

    def query(command, *_args, **_kwargs):
        remote = command[-1]
        requests.append(remote)
        if remote == 'external:Work':
            return [folder]
        assert remote == 'external:Work/Team'
        if target.is_file():
            verifying.set()
            if synced.is_set():
                return [item]
        return []

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    result = QSignalSpy(window.operation_finished)
    window.transfer(True, [source], destination)
    if resume == 'unknown_namespace':
        assert window.status.text() == cloud_targets.UNVERIFIED
        assert source.exists() and not target.exists() and not window.engine.transfers.jobs()
        window.transfer(False, [source], destination)
        wait(app, lambda: result.count() == 1)
        assert result.at(0)[0] is None and not requests
        assert source.read_bytes() == target.read_bytes() == payload
        [card] = window.transfers.cards.values()
        assert window.tr_key('transfer_state_unconfirmed') in card.title.text()
        assert cloud_targets.UNVERIFIED in window.engine.history[-1]['warnings']
        from opencommander.operations import SafetyError
        operation = window.engine.history[-1]
        with pytest.raises(SafetyError, match='server version'):
            window.engine.undo(operation['id'])
        assert window.engine.history[-1]['id'] == operation['id']
        assert 'server version' in operation['undo_error']['message']
        assert source.read_bytes() == target.read_bytes() == payload
        assert not requests
        return
    wait(app, verifying.is_set)
    job, = window.engine.transfers.jobs()
    assert result.count() == 0 and job['roots'][0]['status'] == 'published'
    assert source.read_bytes() == target.read_bytes() == payload
    assert 'first-account' not in json.dumps(job) and job['cloud_target']['scope']['external_config']
    card = window.transfers.cards[job['id']]
    if resume != 'writeback':
        card.pause.click()
        wait(app, lambda: result.count() == 1)
        assert isinstance(result.at(0)[0], Cancelled)
        assert window.engine.transfers.get(job['id'])['status'] == 'paused'
        authorize('renewed-access', 'first-account' if resume in ('same_account', 'mixed_queue') else 'other-account')
        synced.set()
        before = len(requests)
        if resume == 'mixed_queue':
            store = window.engine.transfers
            offline = left.directory / 'Offline.txt'
            offline.write_bytes(b'untouched')
            missing = store.create([offline], window.panes[1].directory, 'keep',
                                   cloud_target={'profile': 'missing', 'scope': {'folder': '', 'kind': 'drive'}})
            missing.update(status='blocked', error='Previous offline failure')
            store.save(missing)
            window.transfers.add(missing)
            window.resume_button.click()
            wait(app, lambda: result.count() == 3 and not window.busy)
            [blocked] = store.jobs()
            assert blocked['id'] == missing['id'] and blocked['status'] == 'blocked'
            assert blocked['errors'][-2]['message'] == 'Previous offline failure'
            assert blocked['errors'][-1]['key'] == 'transfer_error_cloud_binding'
            assert offline.read_bytes() == b'untouched' and not (window.panes[1].directory / offline.name).exists()
            assert store.finished_card(job['id'])['status'] == 'complete'
            assert len(window.engine.history) == 1
            assert not source.exists() and target.read_bytes() == payload
            return
        card.resume.click()
        wait(app, lambda: result.count() == 2)
        if resume == 'different_account':
            assert str(result.at(1)[0]) == cloud_trash.CHANGED
            assert len(requests) == before and source.read_bytes() == payload
            stopped = window.engine.transfers.get(job['id'])
            assert stopped['status'] == 'blocked'
            assert stopped['errors'][-1]['key'] == 'transfer_error_cloud_binding'
            assert window.tr_key('transfer_error_cloud_binding') in card.render()
            authorize('restored-access', 'first-account')
            card.resume.click()
            wait(app, lambda: result.count() == 3)
            operation = window.engine.history[-1]
            assert operation['transfer_errors'][-1]['key'] == 'transfer_error_cloud_binding'
            from opencommander.history_ui import diagnostic_lines
            assert any(window.tr_key('transfer_error_cloud_binding') in line
                       for line in diagnostic_lines(operation, window.language))
    else:
        synced.set()
        wait(app, lambda: result.count() == 1)
    assert result.at(result.count() - 1)[0] is None
    assert not source.exists() and target.read_bytes() == payload
    assert not window.engine.transfers.jobs()


@pytest.mark.parametrize('choice', ['replace', 'keep', 'skip', 'cancel'])
def test_online_transfer_offers_each_conflict_choice_without_blocking(window, app, monkeypatch, choice):
    from threading import Event
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QMessageBox
    from opencommander import integrations, ui
    from opencommander.transfer_store import probe_conflicts

    left, right = window.panes
    old = right.directory / 'Grüße.txt'
    old.write_text('original destination')
    second = left.directory / 'Second.txt'
    second.write_text('regular source')
    paths = [left.directory / old.name, second]
    started, proceed = Event(), Event()
    probes, prompt = [], []
    original_invoke = integrations.invoke

    def invoke(action='list', identifier='', **kwargs):
        if action != 'transfer-conflicts':
            return original_invoke(action, identifier, **kwargs)
        probes.append(action)
        started.set()
        assert proceed.wait(3)
        return probe_conflicts(identifier['directory'], identifier['names'])

    monkeypatch.setattr(integrations, 'invoke', invoke)
    monkeypatch.setattr(ui, 'remote_location', lambda path: path == right.directory)
    done = QSignalSpy(window.operation_finished)
    title = ('Überspringen' if window.language == 'de' else 'Skip') if choice == 'skip' else window.tr_key(choice)
    timer = QTimer()
    timer.setInterval(10)

    def choose():
        dialog = app.activeModalWidget()
        if isinstance(dialog, QMessageBox):
            prompt.append(dialog.text())
            button = next((button for button in dialog.buttons() if button.text() == title), None)
            if button is None:
                dialog.reject()
            else:
                button.click()

    timer.timeout.connect(choose)
    timer.start()
    try:
        window.transfer(False, paths, right.directory)
        assert started.wait(3) and not window.engine.transfers.jobs()
        window.transfer(False, paths, right.directory)
        responsive = []
        QTimer.singleShot(0, lambda: responsive.append(True))
        wait(app, lambda: responsive)
        assert not prompt
        proceed.set()
        wait(app, lambda: bool(prompt) and not window.pending_transfer_checks)
        assert probes == ['transfer-conflicts'] and prompt == [old.name + '\n' + str(right.directory)]
        if choice == 'cancel':
            assert done.count() == 0 and not window.engine.history and not (right.directory / second.name).exists()
        else:
            wait(app, lambda: done.count() == 1)
            assert done.at(0)[0] is None and (right.directory / second.name).read_text() == 'regular source'
        if choice == 'replace':
            assert old.read_text() == 'Hello from OpenCommander'
            window.actions['undo'].trigger()
            wait(app, lambda: done.count() == 2)
            assert done.at(1)[0] is None and not (right.directory / second.name).exists()
        suffix = right.directory / 'Grüße (2).txt'
        assert suffix.exists() == (choice == 'keep')
        if choice == 'keep':
            assert suffix.read_text() == 'Hello from OpenCommander'
        assert old.read_text() == 'original destination'
    finally:
        proceed.set()
        timer.stop()


@pytest.mark.parametrize('reentry', ['copy', 'move', None])
def test_native_export_reentry_defers_copy_until_native_drag_ends(window, app, monkeypatch, reentry):
    from opencommander import ui
    from PySide6.QtCore import QPoint
    before = len(window.engine.transfers.jobs())
    captured = []
    class Drag:
        def __init__(self, source): pass
        def setMimeData(self, mime): self.mime = mime
        def setPixmap(self, pixmap): assert not pixmap.isNull()
        def setHotSpot(self, point): pass
        def setDragCursor(self, pixmap, action): assert not pixmap.isNull()
        def deleteLater(self): pytest.fail('Qt owns the MIME data until the native drop finishes')
        def exec(self, action, default):
            assert default == Qt.CopyAction
            captured.extend(self.mime.urls())
            assert action == Qt.CopyAction
            if reentry is not None:
                modifiers = Qt.ShiftModifier if reentry == 'move' else Qt.NoModifier
                event = QDropEvent(QPointF(20, 150), action, self.mime, Qt.LeftButton, modifiers)
                window.panes[1].table.dropEvent(event)
                assert event.isAccepted() and event.dropAction() == Qt.CopyAction
            assert len(window.engine.transfers.jobs()) == before
            assert not (window.panes[1].directory / 'Grüße.txt').exists()
            return Qt.CopyAction
    monkeypatch.setattr(ui, 'QDrag', Drag)
    viewport, drag = begin_file_drag(window, app)
    point = window.mapToGlobal(QPoint(window.width() + 20, 200))
    move_file_drag(viewport, point, app)
    wait(app, lambda: not window.busy)
    assert captured and captured[0].toLocalFile().endswith('Grüße.txt')
    assert drag.finished and window.native_file_drag is None
    assert (window.panes[1].directory / 'Grüße.txt').exists() == (reentry is not None)
    assert (window.panes[0].directory / 'Grüße.txt').exists() == (reentry != 'move')


def test_drag_tree_hover_expands_folder_without_copying(window, app):
    right = window.panes[1]
    folder = right.directory / 'Destination'
    (folder / 'Child').mkdir(parents=True)
    index = right.tree_model.index(str(folder))
    base = right.tree_model.index(str(right.directory))
    right.tree.setRootIndex(base)
    right.tree.expand(base)
    right.tree.collapse(index); right.tree.scrollTo(index)
    wait(app, lambda: right.tree.visualRect(index).isValid())
    viewport, drag = begin_file_drag(window, app)
    right.tree.expand(base)
    right.tree.collapse(index); right.tree.scrollTo(index)
    app.processEvents()
    rect = right.tree.visualRect(index).intersected(right.tree.viewport().rect())
    assert not rect.isEmpty()
    point = right.tree.viewport().mapToGlobal(rect.center())
    move_file_drag(viewport, point, app, Qt.AltModifier if sys.platform == 'linux' else Qt.NoModifier)
    assert drag.target and drag.target[3] == folder
    wait(app, lambda: right.tree.isExpanded(index))
    assert not window.engine.transfers.jobs()
    QTest.keyClick(viewport, Qt.Key_Escape)


def test_native_tree_hover_expands_without_changing_destination_or_selection(window, app):
    from PySide6.QtCore import QPersistentModelIndex
    from PySide6.QtGui import QDragEnterEvent, QDragLeaveEvent
    left, right = window.panes
    folder = right.directory / 'Destination'
    (folder / 'Child').mkdir(parents=True)
    tree = right.tree
    base = right.tree_model.index(str(right.directory))
    tree.setRootIndex(base)
    tree.expand(base)
    index = right.tree_model.index(str(folder))
    tree.collapse(index)
    tree.scrollTo(index)
    wait(app, lambda: tree.visualRect(index).intersects(tree.viewport().rect()))
    # The filesystem model may insert preceding rows while reading directories.
    previous = QPersistentModelIndex(tree.currentIndex())
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(left.directory / 'Grüße.txt'))])
    pos = tree.visualRect(index).intersected(tree.viewport().rect()).center()
    event = QDragEnterEvent(pos, Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
    tree.dragEnterEvent(event)
    assert event.isAccepted() and tree.drop_hover.marker.isVisible()
    wait(app, lambda: tree.isExpanded(index))
    assert QPersistentModelIndex(tree.currentIndex()) == previous and right.directory == folder.parent
    assert not window.engine.transfers.jobs()
    tree.dragLeaveEvent(QDragLeaveEvent())
    assert not tree.drop_hover.marker.isVisible() and not tree.drop_hover.scroll.isActive()


def test_native_hover_scrolls_list_before_any_drop(window, app):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QDragEnterEvent, QDragLeaveEvent
    left, right = window.panes
    for index in range(30):
        (right.directory / f'Test {index:02}').mkdir()
    right.refresh()
    wait(app, lambda: right.proxy.rowCount() == 30)
    table = right.table
    # This synthetic drag uses one viewport coordinate throughout the gesture.
    table.setFixedSize(360, 300)
    scrollbar = table.verticalScrollBar()
    assert scrollbar.maximum() > 0
    scrollbar.setValue(0)
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(left.directory / 'Grüße.txt'))])
    point = QPoint(15, table.viewport().height() - 5)
    event = QDragEnterEvent(point, Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
    table.dragEnterEvent(event)
    wait(app, lambda: scrollbar.value() > 0)
    assert event.isAccepted() and table.drop_hover.marker.isVisible()
    assert not window.engine.transfers.jobs() and not window.engine.history
    table.dragLeaveEvent(QDragLeaveEvent())
    assert not table.drop_hover.marker.isVisible()


def test_drag_folder_into_its_child_is_rejected_before_transfer(window, app):
    left, right = window.panes
    (left.directory / 'Grüße.txt').unlink()
    source = left.directory / 'Folder'
    child = source / 'Child'
    child.mkdir(parents=True)
    left.refresh(); right.navigate(child)
    wait(app, lambda: left.proxy.rowCount() == 1 and left.model.entries[0].path == source)
    from PySide6.QtCore import QPoint
    point = right.table.viewport().mapToGlobal(QPoint(20, 150))
    viewport, drag = begin_file_drag(window, app)
    move_file_drag(viewport, point, app)
    assert drag.target is None and not drag.marker.isVisible()
    QTest.mouseRelease(viewport, Qt.LeftButton, pos=viewport.mapFromGlobal(point))
    assert not window.engine.transfers.jobs() and not window.engine.history
    assert source.is_dir() and not (child / 'Folder').exists()



def test_history_details_thumbnail_and_individual_undo(window, app):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QImage, QColor
    from PySide6.QtWidgets import QLabel, QTextEdit
    from opencommander.history_ui import timestamp

    left, right = window.panes
    window.resize(683, 384)
    image_path = left.directory / 'Photo.png'
    image = QImage(96, 64, QImage.Format_RGB32)
    image.fill(QColor('gold'))
    image.save(str(image_path))
    window.engine.transfer([image_path], right.directory)
    image_operation = window.engine.history[-1]
    image_operation['warnings'] = ['Testhinweis für die Bildkopie']
    window.engine.transfer([left.directory / 'Grüße.txt'], right.directory)
    window.reload_history()
    window.history_dock.show()
    app.processEvents()
    history = window.history_panel
    assert history.list.count() == 2
    scrollbar = history.list.verticalScrollBar()
    wait(app, lambda: scrollbar.maximum() > 0)
    scrollbar.setValue(scrollbar.maximum())
    wait(app, lambda: 1 in history.cards and not history.cards[1].thumbnail_label.pixmap().isNull())
    card = history.cards[1]
    assert 'Testhinweis' in card.findChild(QLabel, 'historyWarning').text()
    viewport = history.list.viewport()
    for control in (card.findChild(QLabel, 'historyTime'), card.undo_button, card.info_button):
        assert viewport.rect().contains(control.rect().translated(control.mapTo(viewport, QPoint())))
    card.info_button.click()
    dialog = card.info_dialog
    details = dialog.findChild(QTextEdit)
    assert dialog.isVisible() and details.isReadOnly()
    assert timestamp(image_operation, window.language == 'de') in details.toPlainText()
    assert str(image_path) in details.toPlainText()
    assert str(right.directory / 'Photo.png') in details.toPlainText()
    assert 'Testhinweis für die Bildkopie' in details.toPlainText()
    dialog.close()
    QTest.mouseClick(card.undo_button, Qt.LeftButton)
    wait(app, lambda: not window.busy)
    assert not (right.directory / 'Photo.png').exists()
    assert image_path.exists()
    assert (right.directory / 'Grüße.txt').exists()
    assert history.list.count() == 1


def test_history_thumbnail_only_reads_local_materialised_candidates(window, app, monkeypatch, tmp_path):
    from PySide6.QtGui import QColor, QImage
    from opencommander import history_ui
    cloud = tmp_path / 'Sync'
    cloud.mkdir()
    source = cloud / 'Photo.png'
    target = tmp_path / 'lokal.png'
    image = QImage(16, 16, QImage.Format_RGB32)
    image.fill(QColor('green'))
    assert image.save(str(source)) and image.save(str(target))
    link = tmp_path / 'Link.png'
    link.symlink_to(source)
    window.integration_timer.stop()
    wait(app, lambda: not window.integration_scanning)
    window.local_cloud_places = [cloud]
    captured = []
    original = history_ui.thumbnail
    def thumbnail(path, kind, cancel):
        captured.append(path)
        return original(path, kind, cancel)
    monkeypatch.setattr(history_ui, 'thumbnail', thumbnail)
    window.engine.history.extend(dict(id=identifier, label='copy', records=[dict(source=str(source), destination=str(path))])
                                 for identifier, path in [('local', target), ('alias', link)])
    window.reload_history()
    window.history_dock.show()
    panel = window.history_panel
    wait(app, lambda: 0 in panel.cards and panel.cards[0].preview_requested)
    assert panel.cards[0].thumbnail_label.pixmap().isNull()
    panel.list.scrollToBottom()
    wait(app, lambda: 1 in panel.cards and not panel.cards[1].thumbnail_label.pixmap().isNull())
    assert panel.preview_pool is not window.thumbnails.local_pool
    assert panel.preview_pool is not window.thumbnails.online_pool
    assert captured == [target]


def test_history_recovery_filter_restores_only_opencommander_trash(window, app, monkeypatch):
    from opencommander import history_ui
    from PySide6.QtWidgets import QPushButton

    left, right = window.panes
    original = left.directory / 'entfernt.txt'
    original.write_bytes(b'Zeile 1\nZeile 2\n')
    private = window.engine.trash([original])
    copy_source = left.directory / 'Grüße.txt'
    window.engine.transfer([copy_source], right.directory)
    provider = window.engine.begin('provider_trash')
    provider['provider'] = 'dropbox'
    window.engine.record_provider_trash(provider, left.directory / 'online.txt', 'dropbox')
    window.engine.finish(provider)
    recovery_path = Path(private['records'][0]['destination'])
    assert recovery_path.read_bytes() == b'Zeile 1\nZeile 2\n'

    urls = []
    monkeypatch.setattr('PySide6.QtGui.QDesktopServices.openUrl', lambda url: urls.append(url.toString()) or True)
    window.history_dock.show()
    history = window.history_panel
    wait(app, lambda: 0 in history.cards)
    assert history.list.count() == 3
    card = history.cards[0]
    assert card.operation['id'] == provider['id'] and card.undo_button.isHidden()
    next(button for button in card.findChildren(QPushButton)
         if button.text() == window.tr_key('restore_provider_trash')).click()
    assert urls == [history_ui.WEBSITES['dropbox']]

    history.recovery.click()
    wait(app, lambda: 0 in history.cards)
    assert history.list.count() == 1 and history.hint.isVisible()
    card = history.cards[0]
    assert card.operation['id'] == private['id']
    card.undo_button.click()
    wait(app, lambda: original.exists() and not window.busy)
    assert original.read_bytes() == b'Zeile 1\nZeile 2\n' and not recovery_path.exists()
    assert (right.directory / copy_source.name).read_bytes() == copy_source.read_bytes()
    assert history.empty.isVisible() and history.recovery.isChecked()
    history.recovery.click()
    assert history.list.count() == 2 and not history.hint.isVisible()
    assert history.list.item(0).data(Qt.UserRole) == provider['id']


def test_history_persists_undo_conflict_and_displays_it_in_the_current_language(window, app):
    from PySide6.QtWidgets import QLabel, QTextEdit
    from opencommander.operations import FileEngine, UndoConflict

    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    payload = source.read_bytes()
    target = right.directory / source.name
    window.engine.transfer([source], right.directory, move=True)
    identifier = window.engine.history[-1]['id']
    assert not source.exists() and target.read_bytes() == payload
    source.write_bytes(b'Neue unabhaengige Datei')
    window.change_language('de')
    window.history_dock.show()
    history = window.history_panel
    wait(app, lambda: 0 in history.cards)
    result = QSignalSpy(window.operation_finished)
    history.cards[0].undo_button.click()
    wait(app, lambda: result.count() == 1)
    assert isinstance(result.at(0)[0], UndoConflict)
    assert target.read_bytes() == payload and source.read_bytes() == b'Neue unabhaengige Datei'
    persisted, = FileEngine(window.state_dir).history
    assert persisted['id'] == identifier and persisted['undo_error']['key'] == 'undo_source_occupied'
    assert persisted['undo_error']['path'] == str(source)
    wait(app, lambda: 0 in history.cards)
    assert 'ursprüngliche Pfad ist belegt' in history.cards[0].findChild(QLabel, 'historyWarning').text()
    assert window.tr_key('undo_source_occupied') in window.status.text()

    window.change_language('fr')
    wait(app, lambda: 0 in history.cards)
    french = history.cards[0]
    assert french.operation['id'] == identifier and french.undo_button.text() == 'Annuler'
    assert 'existe déjà à destination' in french.findChild(QLabel, 'historyWarning').text()

    window.change_language('en')
    wait(app, lambda: 0 in history.cards)
    card = history.cards[0]
    assert card.operation['id'] == identifier
    assert 'original path is occupied' in card.findChild(QLabel, 'historyWarning').text()
    card.info_button.click()
    info = card.info_dialog
    assert str(source) in info.findChild(QTextEdit).toPlainText()
    info.close()
    unrelated = source.with_name('unrelated.txt')
    source.rename(unrelated)
    card.undo_button.click()
    wait(app, lambda: result.count() == 2)
    assert result.at(1)[0] is None and not window.engine.history
    assert source.read_bytes() == payload and not target.exists()
    assert unrelated.read_bytes() == b'Neue unabhaengige Datei'


@pytest.mark.parametrize('language,title,folder_text,close', [
    ('de', 'Teilen mit Link', 'Ordnerinhalt', 'Schließen'),
    ('fr', 'Partager par lien', 'contenu du dossier', 'Fermer'),
    ('ja', 'リンクで共有', 'フォルダーの内容', '閉じる'),
])
def test_folder_share_localizes_disclosure_and_closes_without_request(
        window, monkeypatch, language, title, folder_text, close):
    from types import SimpleNamespace
    from PySide6.QtCore import Qt
    from opencommander import cloud_actions

    window.change_language(language)
    entry = SimpleNamespace(name='QA 100% %@', directory=True)
    profile = dict(name='QA Online')
    monkeypatch.setattr(cloud_actions, 'share_link', lambda *args: pytest.fail('Share submitted on close'))
    dialog = cloud_actions.ShareDialog(window, profile, entry.name, entry)
    assert dialog.windowTitle() == title
    assert folder_text in dialog.message.text()
    assert dialog.layout().itemAt(0).widget().text() == f'QA Online · {entry.name}'
    assert dialog.layout().itemAt(0).widget().textFormat() == Qt.PlainText
    assert dialog.close_button.text() == close
    assert not dialog.url.text() and not dialog.copy.isEnabled() and not dialog.open.isEnabled()
    dialog.close_button.click()
    assert dialog.closed and not dialog.pending


def test_history_localizes_a_saved_filesystem_failure_and_keeps_technical_details(window, app, monkeypatch):
    import errno
    from PySide6.QtWidgets import QLabel, QTextEdit
    from opencommander.operations import FileEngine

    left, right = window.panes
    first, second = left.directory / 'Grüße.txt', left.directory / 'Too-large.txt'
    second.write_bytes(b'small test file')
    original_copy = window.engine.copy_to

    def copy(source, destination, replace):
        if source == second:
            raise OSError(errno.ENOSPC, 'fixture diagnostic', str(destination))
        return original_copy(source, destination, replace)

    monkeypatch.setattr(window.engine, 'copy_to', copy)
    window.change_language('fr')
    window.history_dock.show()
    result = QSignalSpy(window.operation_finished)
    window.run_operation(lambda: window.engine.transfer([first, second], right.directory))
    wait(app, lambda: result.count() == 1 and 0 in window.history_panel.cards)
    saved, = FileEngine(window.state_dir).history
    assert saved['error_key'] == 'history_error_space' and 'fixture diagnostic' in saved['error']
    card = window.history_panel.cards[0]
    summary = card.findChild(QLabel, 'historyWarning').text()
    assert 'L’espace libre' in summary and summary == window.status.text()
    assert 'Libérez de l’espace' in summary and 'réessayez' in summary
    card.info_button.click()
    details = card.info_dialog.findChild(QTextEdit).toPlainText()
    assert 'fixture diagnostic' in details and summary in details
    assert 'Destination: ' + str(right.directory / first.name) in details
    assert (right.directory / first.name).read_bytes() == first.read_bytes()
    assert not (right.directory / second.name).exists() and second.read_bytes() == b'small test file'
    card.info_dialog.close()


@pytest.mark.parametrize('dark', [True, False])
def test_properties_errors_report_selected_item_without_helper_output(window, app, monkeypatch, dark):
    from opencommander import cloud_listing, properties_ui
    from opencommander.i18n import desktop_locales, text

    if window.dark != dark:
        window.toggle_theme()
    original = window.panes[0].directory / 'Grüße.txt'
    entry = next(item for item in window.panes[0].model.entries if item.path == original)
    marker = 'synthetic-diagnostic-only'
    errors = [(PermissionError(errno.EACCES, marker), 'history_error_permission'),
              (ConnectionError(marker), 'properties_read_failed'),
              (cloud_listing.CloudError(marker, retryable=True), 'properties_read_failed'),
              (RuntimeError(marker), 'properties_read_failed')]
    if hasattr(errno, 'EDQUOT'):
        errors.append((OSError(errno.EDQUOT, marker), 'history_error_quota'))
    for failure, key in errors:
        def fail(_entry, error=failure):
            raise error
        monkeypatch.setattr(properties_ui, 'properties', fail)
        dialog = properties_ui.PropertiesDialog(window, entry)
        dialog.show()
        try:
            wait(app, lambda: dialog.details.toPlainText() != window.tr_key('loading'))
            shown = dialog.details.toPlainText()
            assert entry.name in shown and window.tr_key('info') in shown
            assert window.tr_key(key) in shown and marker not in shown
        finally:
            dialog.close()
    for language, catalog in desktop_locales().items():
        for key in ('properties_read_failed', 'history_error_quota'):
            assert text(language, key) == catalog['messages'][key]
            if language != 'en':
                assert text(language, key) != text('en', key)


def test_properties_online_error_keeps_provider_hint_and_visible_path(window, app, monkeypatch, cloud_tree_fixture):
    from opencommander import cloud_listing, cloud_trash

    root, *_ = cloud_tree_fixture
    pane = window.panes[0]
    pane.navigate(root)
    wait(app, lambda: pane.proxy.rowCount() == 2)
    pane.table.selectRow(1)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    for reason, hint in [('network is unreachable', 'Temporary cloud connection error'),
                         ('403 Forbidden', 'Check permissions'),
                         ('tls: failed to verify certificate', 'certificate chain')]:
        def offline(*args, diagnostic=reason, **kwargs):
            raise cloud_listing.provider_error(diagnostic + ' synthetic-diagnostic-only')

        monkeypatch.setattr(cloud_listing, 'query', offline)
        window.actions['info'].trigger()
        dialog = window.properties_dialog
        try:
            wait(app, lambda: dialog.details.toPlainText() != window.tr_key('loading'))
            shown = dialog.details.toPlainText()
            assert 'OneDrive Prüfung:/Datei.txt' in shown and hint in shown
            assert str(root) not in shown and 'synthetic-diagnostic-only' not in shown
        finally:
            dialog.close()


def test_folder_size_error_keeps_context_and_hides_diagnostic(window, app, monkeypatch):
    from opencommander import properties_ui
    from opencommander.filesystem import Entry

    root = window.panes[1].directory
    def probe(self, action, *_args, **_kwargs):
        if action == 'folder-identity':
            return [1, 2]
        raise RuntimeError('synthetic-diagnostic-only')

    monkeypatch.setattr(properties_ui.PropertiesDialog, 'folder_probe', probe)
    dialog = properties_ui.PropertiesDialog(window, Entry(root.name, root, True))
    dialog.show()
    try:
        wait(app, lambda: dialog.calculate.isEnabled())
        dialog.calculate.click()
        wait(app, lambda: dialog.scan is None)
        shown = dialog.details.toPlainText()
        assert root.name in shown and window.tr_key('properties_read_failed') in shown
        assert 'synthetic-diagnostic-only' not in shown and dialog.calculate.isEnabled()
    finally:
        dialog.close()


def test_context_properties_uses_clicked_file_and_fresh_metadata(window, app, monkeypatch):
    from PySide6.QtWidgets import QMenu
    from opencommander import properties_ui
    pane = window.panes[0]
    (pane.directory / 'Zweite.txt').write_text('different')
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 2)
    pane.table.selectRow(0)
    from PySide6.QtCore import QTimer
    QTimer.singleShot(30, lambda: app.activePopupWidget().close() if app.activePopupWidget() else None)
    index = pane.proxy.index(1, 0)
    clicked = pane.entry_at(index)
    pane.table.context_menu(pane.table.visualRect(index).center())
    assert pane.selected() == [clicked]
    monkeypatch.setattr(properties_ui, 'invoke', lambda *args:
                        dict(name=clicked.name, path=str(clicked.path), size=12345, directory=False))
    window.info()
    wait(app, lambda: '12,345 Bytes' in window.properties_dialog.details.toPlainText())
    assert clicked.name in window.properties_dialog.details.toPlainText()
    window.properties_dialog.close()


@pytest.mark.parametrize('scenario', ['fresh', 'unknown', 'replacement', 'changed_type',
                                     'incomplete_stat', 'navigated', 'closed'])
def test_cloud_properties_reads_only_the_selected_provider_file(window, app, monkeypatch, cloud_tree_fixture, scenario):
    window.change_language('de')
    import threading
    from opencommander import cloud_listing, cloud_trash, properties_ui

    root, _, _, _, listings, _ = cloud_tree_fixture
    pane, other = window.panes
    pane.navigate(root)
    wait(app, lambda: pane.proxy.rowCount() == 2)
    pane.table.selectRow(1)
    [entry] = pane.selected()
    assert entry.name == 'Datei.txt'
    shown = next(row for row in listings[root] if row['Name'] == entry.name)
    row = dict(shown, Size=12345, ModTime='2026-12-01T10:00:00Z', Metadata={'btime': '2026-11-30T08:00:00Z'},
               MimeType='text/plain; charset=utf-8')
    if scenario == 'unknown':
        row.update(Size=-1, ModTime='0001-01-01T00:00:00Z', Metadata={'btime': 'not available'})
    elif scenario == 'replacement':
        row['ID'] = 'same-name-new-object'
    elif scenario == 'changed_type':
        row['IsDir'] = True

    queries = []
    release = threading.Event()
    request_cancel = []
    if scenario not in ('navigated', 'closed'):
        release.set()

    def lookup(command, cancel, _deadline, *, single_item=False, **_kwargs):
        queries.append(command)
        request_cancel.append(cancel)
        assert '--metadata' in command
        if not single_item:
            assert scenario == 'incomplete_stat' and command[-1] == 'oc_tree:'
            return [row]
        assert '--stat' in command
        assert command[-1] == 'oc_tree:Datei.txt'
        assert release.wait(timeout=4)
        return dict(row, ID='') if scenario == 'incomplete_stat' else row

    native_calls = []
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing, 'query', lookup)
    monkeypatch.setattr(properties_ui, 'invoke', lambda *_args: native_calls.append(True))
    try:
        window.actions['info'].trigger()
        dialog = window.properties_dialog
        wait(app, lambda: queries)
        if scenario == 'closed':
            dialog.close()
            assert request_cancel[0].is_set()
            return
        if scenario == 'navigated':
            pane.navigate(other.directory)
            release.set()
        wait(app, lambda: dialog.details.toPlainText() != window.tr_key('loading'))
        details = dialog.details.toPlainText()
        if scenario == 'navigated':
            assert details == window.tr_key('cloud_properties_location_changed')
        elif scenario in ('replacement', 'changed_type'):
            assert details == cloud_trash.CHANGED
        else:
            assert 'OneDrive Prüfung:/Datei.txt' in details and 'text/plain' in details
            assert str(root) not in details and 'POSIX' not in details
            if scenario == 'unknown':
                assert 'Größe: Nicht vom Anbieter gemeldet' in details and 'Erstellt: Nicht vom Anbieter gemeldet' in details
                assert '0 Bytes' not in details and '0001' not in details
            else:
                assert '12,345 Bytes' in details and '30.11.2026' in details and '01.12.2026' in details
        assert not native_calls and len(queries) == (2 if scenario == 'incomplete_stat' else 1)
        assert not entry.path.exists()
        dialog.close()
    finally:
        release.set()


@pytest.mark.parametrize('replaced', [False, True])
def test_cloud_properties_folder_verifies_identity_before_publishing_size(window, app, monkeypatch, cloud_tree_fixture, replaced):
    window.change_language('de')
    from opencommander import cloud_listing, cloud_trash

    root, projects, _, _, listings, _ = cloud_tree_fixture
    pane = window.panes[0]
    pane.navigate(root)
    wait(app, lambda: pane.proxy.rowCount() == 2)
    pane.table.selectRow(0)
    calls = []
    original = listings[root][0]

    def query(command, _cancel, _deadline, **_options):
        calls.append(command[-1])
        if command[-1] == 'oc_tree:':
            if '--metadata' in command:
                return [dict(original, ModTime='2026-12-01T10:00:00Z')]
            if replaced and len(calls) > 2:
                return [dict(original, ID='new-folder')]
            return [original]
        assert command[-1] == 'oc_tree:Projekte'
        return [dict(Name='Prüfung.txt', Path='Prüfung.txt', ID='child', Size=42, IsDir=False)]

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing, 'query', query)
    window.actions['info'].trigger()
    dialog = window.properties_dialog
    wait(app, dialog.calculate.isEnabled)
    assert 'OneDrive Prüfung:/' + projects.name in dialog.details.toPlainText()
    assert calls == ['oc_tree:'] and 'Ordnerinhalt nicht rekursiv berechnet' in dialog.details.toPlainText()
    dialog.calculate.click()
    wait(app, lambda: dialog.scan is None)
    assert calls == ['oc_tree:', 'oc_tree:', 'oc_tree:Projekte', 'oc_tree:']
    details = dialog.details.toPlainText()
    if replaced:
        assert cloud_trash.CHANGED in details and '42 Bytes' not in details
    else:
        assert '42 Bytes' in details and '1 Datei · 0 Unterordner' in details
    dialog.close()


def test_folder_size_keyboard_waits_for_one_online_query_and_escape_stops_it(
        window, app, monkeypatch, cloud_tree_fixture, tmp_path):
    import threading
    from opencommander import cloud_listing, cloud_trash

    window.change_language('de')
    root, _, _, _, listings, _ = cloud_tree_fixture
    pane = window.panes[0]
    pane.navigate(root)
    wait(app, lambda: pane.proxy.rowCount() == 2)
    pane.table.selectRow(0)
    scans = []
    stopped = threading.Event()
    started = tmp_path / 'started'
    run_query = cloud_listing.query

    def query(command, cancel, _deadline, **_options):
        if command[-1] == 'oc_tree:':
            return [dict(listings[root][0], ModTime='2026-12-01T10:00:00Z')]
        assert command[-1] == 'oc_tree:Projekte'
        scans.append(cancel)
        if len(scans) == 1:
            script = ("import os, pathlib, sys, time; "
                      "pathlib.Path(sys.argv[1]).write_text(str(os.getpid())); time.sleep(10)")
            try:
                return run_query([sys.executable, '-c', script, str(started)], cancel, _deadline)
            finally:
                stopped.set()
        return [dict(Name=name, Path=name, ID=name, Size=size, IsDir=False)
                for name, size in [('a.txt', 187), ('b.txt', 368)]]

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_listing, 'query', query)
    window.actions['info'].trigger()
    dialog = window.properties_dialog
    wait(app, dialog.calculate.isEnabled)
    assert not scans
    dialog.calculate.setFocus()
    QTest.keyClick(dialog.calculate, Qt.Key_Return)
    wait(app, lambda: started.exists() and started.stat().st_size > 0)
    try:
        QTest.keyClick(dialog.focusWidget(), Qt.Key_Return)
        assert len(scans) == 1 and not scans[0].is_set() and not stopped.is_set()
        assert not dialog.calculate.isEnabled() and dialog.cancel_scan.isEnabled()
    finally:
        QTest.keyClick(dialog, Qt.Key_Escape)
    wait(app, stopped.is_set)
    assert scans[0].is_set()
    if sys.platform == 'linux':
        assert not Path('/proc', started.read_text()).exists()
    window.actions['info'].trigger()
    reopened = window.properties_dialog
    wait(app, reopened.calculate.isEnabled)
    QTest.keyClick(reopened.calculate, Qt.Key_Space)
    wait(app, lambda: reopened.scan is None)
    assert len(scans) == 2 and reopened.calculate.isEnabled()
    assert '555 Bytes' in reopened.details.toPlainText() and '2 Dateien' in reopened.details.toPlainText()
    reopened.close()


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux cloud listing subprocess')
def test_cloud_size_late_reply_preserves_visible_listing(window, app, monkeypatch, cloud_tree_fixture, tmp_path):
    """REG-CLOUD-38: release an old provider response only after a successful retry."""
    import hashlib
    import json
    import threading
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from opencommander import cloud_trash

    window.change_language('en')
    root, folder, child, _, listings, reads = cloud_tree_fixture
    pane = window.panes[0]
    pane.navigate(root)
    wait(app, lambda: pane.proxy.rowCount() == 2)
    pane.table.selectRow(0)
    assert pane.selected()[0].path == folder

    def visible():
        model = pane.table.model()
        rows = tuple(tuple(model.index(r, c).data() for c in range(model.columnCount())
                           if not pane.table.isColumnHidden(c)) for r in range(model.rowCount())
                     if not pane.table.isRowHidden(r))
        return pane.location(), rows, [(item.path, item.cloud_stamp) for item in pane.selected()]

    def file(name, contents):
        path = tmp_path / name
        path.write_bytes(contents)
        return dict(Name=name, Path=name, ID='qa-' + name, Size=path.stat().st_size, IsDir=False)

    listings[folder].append(file('five.txt', b'12345'))
    listings[child].append(file('seven.txt', b'1234567'))
    def inventory():
        return [(row['ID'], hashlib.sha256((tmp_path / row['Name']).read_bytes()).hexdigest())
                for directory in (folder, child) for row in listings[directory] if not row['IsDir']]

    original = inventory()
    held, release, delivered = (threading.Event() for _ in range(3))
    responses = {'oc_tree:': listings[root], 'oc_tree:' + folder.name: listings[folder],
                 'oc_tree:' + child.relative_to(root).as_posix(): listings[child]}

    class Provider(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            remote = self.rfile.read(int(self.headers['Content-Length'])).decode()
            rows = responses[remote]
            delayed = rows is listings[child] and not held.is_set()
            payload = json.dumps(rows).encode()
            if delayed:
                held.set()
                if not release.wait(25):
                    return
            try:
                self.send_response(200)
                self.end_headers()
                self.wfile.write(payload)
            except (BrokenPipeError, ConnectionResetError):
                pass  # The previous listing subprocess already timed out.
            if delayed:
                delivered.set()

    with ThreadingHTTPServer(('127.0.0.1', 0), Provider) as server:
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        script = tmp_path / 'provider.py'
        script.write_text("import http.client, sys\n"
                          f"c = http.client.HTTPConnection('127.0.0.1', {server.server_port}, timeout=25)\n"
                          "c.request('POST', '/', body=sys.argv[-1].encode())\n"
                          "sys.stdout.buffer.write(c.getresponse().read())\n")
        monkeypatch.setattr(cloud_trash, 'provider_command', lambda scope: [sys.executable, str(script)])
        try:
            window.actions['info'].trigger()
            dialog = window.properties_dialog
            wait(app, dialog.calculate.isEnabled)
            before = visible()
            assert folder.name in str(before[1]) and not held.is_set()
            dialog.calculate.click()
            wait(app, held.is_set)
            wait(app, lambda: dialog.scan is None, timeout=13)
            partial = dialog.details.toPlainText()
            assert '(5 Bytes)' in partial and 'Time limit reached' in partial and not delivered.is_set()
            dialog.calculate.click()
            wait(app, lambda: dialog.scan is None)
            complete = dialog.details.toPlainText()
            assert '(12 Bytes)' in complete and '2 files' in complete
            assert visible() == before and not delivered.is_set()
            prior_reads = list(reads)
            release.set()
            wait(app, delivered.is_set)
            QTest.qWait(300)
            assert dialog.details.toPlainText() == complete and visible() == before
            assert prior_reads == reads and original == inventory()
            dialog.close()
        finally:
            release.set()
            server.shutdown()
            worker.join(3)


def test_properties_folder_size_requires_click_and_cancels_a_slow_read(window, app, monkeypatch):
    window.change_language('de')
    from opencommander import properties_ui
    from opencommander.filesystem import Entry
    folder = window.panes[0].directory / 'Prüfung'
    folder.mkdir()
    (folder / 'inhalt.txt').write_bytes(b'Inhalt')
    entry = Entry(folder.name, folder, True)
    calls = []
    real_helper = properties_ui.read_only_helper
    def probe(name, request, cancel, **kwargs):
        calls.append(request['action'])
        if calls.count('folder-size') > 1:
            assert cancel.wait(3)
            return dict(bytes=999)  # A late reply must not replace cancellation.
        return real_helper(name, request, cancel, **kwargs)
    monkeypatch.setattr(properties_ui, 'read_only_helper', probe)
    dialog = properties_ui.PropertiesDialog(window, entry)
    dialog.show()
    wait(app, dialog.calculate.isEnabled)
    assert calls == ['folder-identity'] and 'Ordnerinhalt nicht rekursiv berechnet' in dialog.details.toPlainText()
    dialog.calculate.click()
    wait(app, lambda: dialog.scan is None)
    assert '6 Bytes' in dialog.details.toPlainText() and dialog.calculate.isEnabled()
    assert 'Ordnerinhalt nicht rekursiv berechnet' not in dialog.details.toPlainText()
    dialog.calculate.click()
    assert dialog.scan is not None
    try:
        wait(app, lambda: calls.count('folder-size') == 2)
    except AssertionError as error:
        raise AssertionError(
            f'Second folder scan did not reach the helper. Calls: {calls}. Details: {dialog.details.toPlainText()}'
        ) from error
    dialog.cancel_scan.click()
    wait(app, dialog.calculate.isEnabled)
    assert 'abgebrochen' in dialog.details.toPlainText() and '999' not in dialog.details.toPlainText()
    dialog.close()


@pytest.mark.parametrize('choice', ['keep', 'replace'])
def test_zip_save_dialog_uses_selected_location_and_conflict_choice(window, app, monkeypatch, choice):
    import zipfile
    from PySide6.QtWidgets import QFileDialog
    from opencommander.operations import unique_path
    source, destination = window.panes
    original = source.directory / 'Grüße.txt'
    target = destination.directory / 'Prüfung.zip'
    with zipfile.ZipFile(target, 'w') as archive:
        archive.writestr('previous.txt', 'previous archive')
    old_bytes = target.read_bytes()
    final = unique_path(target.parent, target.name) if choice == 'keep' else target
    suggested, choices = [], []
    def save(parent, title, path, filters, **kwargs):
        suggested.append(Path(path))
        return str(target.with_suffix('')), filters
    def conflict(name, directory, can_replace):
        choices.append((name, directory, can_replace))
        return choice
    monkeypatch.setattr(QFileDialog, 'getSaveFileName', save)
    monkeypatch.setattr(window, 'transfer_conflict_choice', conflict)
    source.table.selectRow(0)
    window.activate(source)
    finished = QSignalSpy(window.operation_finished)
    window.actions['zip'].trigger()
    wait(app, lambda: finished.count() == 1)
    assert finished.at(0)[0] is None
    assert suggested == [source.directory / 'Grüße.zip']
    assert choices == [(target.name, target.parent, True)]
    with zipfile.ZipFile(final) as archive:
        assert archive.read(original.name) == original.read_bytes()
    if choice == 'keep':
        assert target.read_bytes() == old_bytes
    window.actions['undo'].trigger()
    wait(app, lambda: finished.count() == 2)
    assert target.read_bytes() == old_bytes
    if choice == 'keep':
        assert not final.exists()


def test_extract_button_rejects_replaced_archive_from_file_listing(window, app):
    import zipfile
    source, destination = window.panes
    archive = source.directory / 'selected.zip'
    with zipfile.ZipFile(archive, 'w') as output:
        output.writestr('original.txt', 'Original')
    source.refresh()
    wait(app, lambda: any(entry.path == archive for entry in source.model.entries))
    row = next(row for row in range(source.proxy.rowCount()) if source.entry_at(source.proxy.index(row, 0)).path == archive)
    source.table.selectRow(row)
    window.activate(source)
    replacement = archive.with_name('replacement.zip')
    with zipfile.ZipFile(replacement, 'w') as output:
        output.writestr('unexpected.txt', 'Replacement')
    replacement.replace(archive)
    finished = QSignalSpy(window.operation_finished)
    window.actions['extract'].trigger()
    wait(app, lambda: finished.count() == 1)
    assert 'Archive changed' in str(finished.at(0)[0])
    assert not list(destination.directory.iterdir()) and not window.engine.history


@pytest.mark.parametrize('failure', [None, 'version', 'checksum', 'corrupt', 'empty', 'cancel'])
def test_extract_online_archive_batch_verifies_each_version_and_keeps_both(window, app, monkeypatch, failure):
    from hashlib import sha256
    from io import BytesIO
    from types import SimpleNamespace
    import subprocess
    import threading
    import time
    import zipfile
    from opencommander import cloud_read, cloud_trash, online_ui
    from opencommander.filesystem import Entry
    from opencommander.operations import Cancelled

    def archive(contents):
        buffer = BytesIO()
        with zipfile.ZipFile(buffer, 'w') as stream:
            for name, data in contents.items():
                stream.writestr(name, data)
        return buffer.getvalue()

    source, destination = window.panes
    profile = dict(id='oc_archive', name='OneDrive fixture', kind='onedrive')
    window.online_profiles = [profile]
    mount = online_ui.mount_path(window.state_dir, profile['id'])
    config = online_ui.private_config(window.state_dir)
    config.write_text('[oc_archive]\ntype = onedrive\n')
    remote = profile['id'] + ':'
    digest = cloud_trash.configuration_digest(config, remote, profile['kind'])
    contents = {'A.zip': archive({'Folder/A.txt': b'first', 'Folder/Empty/': b''}),
                'B.zip': archive({'B.txt': b'middle'}) if failure != 'corrupt' else b'unreadable ZIP',
                'C.zip': archive({'Folder/C.txt': b'last'}),
                'Notes.txt': b'not part of the archive action'}
    if failure == 'empty':
        for name in ('A.zip', 'B.zip', 'C.zip'):
            contents[name] = archive({})
    rows = [dict(Name=name, Path=name, ID=f'item_{index}', IsDir=False, Size=len(data),
                 Hashes={'sha256': sha256(data).hexdigest()}) for index, (name, data) in enumerate(contents.items())]

    def query(command, *_args, **_kwargs):
        assert command[-1] == remote
        return rows

    downloads = {}
    downloading, killed = threading.Event(), threading.Event()

    class Fetch:
        def __init__(self, command, *, stdout, **_kwargs):
            assert command[-5:-3] == ['cat', '--count'] and command[-2] == '--'
            name = command[-1].removeprefix(remote)
            downloads[name] = Path(stdout.name)
            data = contents[name]
            assert int(command[-3]) == len(data) + 1
            if failure == 'checksum' and name == 'B.zip':
                data = b'x' + data[1:]
            self.returncode = 0
            if failure == 'cancel' and name == 'B.zip':
                self.returncode = None
                data = data[:20]
            stdout.write(data)
            stdout.flush()
            if failure == 'version' and name == 'B.zip':
                rows[1]['ID'] = 'different_version'
            if self.returncode is None:
                downloading.set()

        def __enter__(self):
            return self

        def __exit__(self, *_args):
            return False

        def poll(self):
            return self.returncode

        def wait(self, timeout=None):
            if self.returncode is None:
                time.sleep(.01)
                raise subprocess.TimeoutExpired('fixture-rclone', timeout)
            return self.returncode

        def kill(self):
            killed.set()
            self.returncode = -9

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    monkeypatch.setattr(cloud_read, 'subprocess',
                        SimpleNamespace(Popen=Fetch, DEVNULL=subprocess.DEVNULL, TimeoutExpired=subprocess.TimeoutExpired))
    source.directory = mount
    source.model.replace([Entry(row['Name'], mount / row['Name'], False, row['Size'],
                                cloud_stamp=cloud_trash.selection_stamp(digest, row)) for row in rows])
    source.table.selectAll()
    window.activate(source)
    assert window.actions['extract'].isVisible()
    previous = destination.directory / 'Folder'
    previous.mkdir()
    (previous / 'prior.txt').write_bytes(b'existing contents')
    earlier_copy = destination.directory / 'Earlier.txt'
    if failure == 'empty':
        earlier_copy.write_bytes(b'copied earlier')
        prior = window.engine.begin('copy')
        window.engine.record(prior, earlier_copy, earlier_copy, 'copy')
        window.engine.finish(prior)
    finished = QSignalSpy(window.operation_finished)
    window.actions['extract'].trigger()
    if failure == 'cancel':
        wait(app, downloading.is_set)
        window.cancel_button.click()
    wait(app, lambda: finished.count() == 1)
    assert set(downloads) == ({'A.zip', 'B.zip'} if failure == 'cancel' else {'A.zip', 'B.zip', 'C.zip'})
    assert all(not path.parent.exists() for path in downloads.values())
    assert not mount.exists()  # Bytes came from the provider rather than the projected path.
    operation = window.engine.history[-1]
    assert operation['inputs'] == [str(mount / name) for name in ('A.zip', 'B.zip', 'C.zip')]
    if failure == 'empty':
        assert len(operation['archive_failures']) == 3
        assert all('This archive is empty' in error for error in operation['archive_failures'])
        assert not operation['records'] and window.engine.can_undo
        window.actions['undo'].trigger()
        wait(app, lambda: finished.count() == 2)
        assert not earlier_copy.exists() and window.engine.history == [operation]
        assert sorted(path.name for path in destination.directory.iterdir() if not path.name.startswith('.')) == ['Folder']
        return
    assert (destination.directory / 'Folder (2)' / 'A.txt').read_bytes() == b'first'
    assert (destination.directory / 'Folder (2)' / 'Empty').is_dir()
    tail = destination.directory / 'Folder (3)' / 'C.txt'
    middle = destination.directory / 'B.txt'
    if failure == 'cancel':
        assert isinstance(finished.at(0)[0], Cancelled) and killed.is_set()
        assert not tail.exists() and not middle.exists()
    else:
        assert tail.read_bytes() == b'last'
    if failure in ('version', 'checksum', 'corrupt'):
        assert not middle.exists()
        error, = operation['archive_failures']
        assert 'B.zip' in error and finished.at(0)[0] is not None
    elif failure is None:
        assert finished.at(0)[0] is None and middle.read_bytes() == b'middle'
    window.actions['undo'].trigger()
    wait(app, lambda: finished.count() == 2)
    assert finished.at(1)[0] is None
    assert (previous / 'prior.txt').read_bytes() == b'existing contents'
    assert sorted(path.name for path in destination.directory.iterdir() if not path.name.startswith('.')) == ['Folder']


def test_toolbar_extract_only_for_archive_and_no_folder_button(window, app):
    import zipfile
    from PySide6.QtWidgets import QToolButton
    pane = window.panes[0]
    window.activate(pane)
    pane.table.selectRow(0)
    actions = {button.defaultAction(): button for button in window.toolbar.findChildren(QToolButton)}
    extract = actions[window.actions['extract']]
    assert extract.isHidden()
    assert window.actions['folder'] not in actions
    path = pane.directory / 'test.zip'
    with zipfile.ZipFile(path, 'w') as archive:
        archive.writestr('a.txt', 'text')
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 2)
    row = next(row for row in range(2) if pane.entry_at(pane.proxy.index(row, 0)).name == 'test.zip')
    pane.table.selectRow(row)
    assert extract.isVisible()
    window.activate(window.panes[1])
    assert extract.isHidden()
    window.activate(pane)
    pane.open_entry(pane.selected()[0])
    wait(app, lambda: pane.archive == path and pane.proxy.rowCount() == 1)
    assert extract.isVisible()


@pytest.mark.parametrize('case', ['browse', 'queue', 'cancel', 'unreadable'])
def test_cloud_archive_opens_verified_snapshot_in_current_pane(window, app, monkeypatch, case):
    from hashlib import sha256
    from io import BytesIO
    from types import SimpleNamespace
    import subprocess
    import threading
    import zipfile
    from PySide6.QtWidgets import QTextEdit
    from opencommander import cloud_read, cloud_trash, online_ui, resumable_copy, transfer_store, ui
    from opencommander.filesystem import Entry

    def archive(text):
        stream = BytesIO()
        with zipfile.ZipFile(stream, 'w') as output:
            output.writestr('Folder/Readme.txt', text)
        return stream.getvalue()

    left, right = window.panes
    initial = left.directory
    profile = dict(id='oc_browser', name='OneDrive test', kind='onedrive')
    target_profile = dict(id='oc_destination', name='Dropbox test', kind='dropbox')
    window.online_profiles = [profile, target_profile] if case == 'queue' else [profile]
    window.save_online_profiles()
    source = online_ui.mount_path(window.state_dir, profile['id'])
    origin = source / 'Game.zip'
    destination = online_ui.mount_path(window.state_dir, target_profile['id'])
    destination.mkdir(parents=True)
    config = online_ui.private_config(window.state_dir)
    config.write_text('[oc_browser]\ntype = onedrive\n[oc_destination]\ntype = dropbox\n')
    data = b'not a ZIP file' if case == 'unreadable' else archive(b'original cloud bytes')
    row = dict(Name=origin.name, Path=origin.name, ID='version-a', Size=len(data), IsDir=False,
               Hashes={'sha256': sha256(data).hexdigest()})

    def list_cloud(_main, selected, _directory, _cancel):
        if selected['id'] != profile['id']:
            return []
        proof = cloud_trash.configuration_digest(config, 'oc_browser:', 'onedrive')
        return [Entry(origin.name, origin, False, row['Size'], cloud_stamp=cloud_trash.selection_stamp(proof, row))]

    reachable = True
    normal_location = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path).is_relative_to(destination) or
                        (reachable and Path(path).is_relative_to(source)) or normal_location(path))
    monkeypatch.setattr(online_ui, 'list_cloud', list_cloud)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    def query(command, *_args, **_kwargs):
        remote = command[-1]
        if remote == 'oc_browser:':
            return [row]
        directory = destination / remote.removeprefix('oc_destination:')
        if remote.startswith('oc_destination:') and directory.is_dir():
            return published_provider_rows(directory, '--recursive' in command)
        return []

    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    if case == 'queue':
        local_mount = transfer_store.mount_identity
        identity = dict(root=str(destination), filesystem='fuse.rclone', device='oc_destination:')
        def mount_for(path):
            return identity if Path(path).is_relative_to(destination) else local_mount(path)
        monkeypatch.setattr(transfer_store, 'mount_identity', mount_for)
        monkeypatch.setattr(resumable_copy, 'mount_identity', mount_for)
        monkeypatch.setattr(online_ui, 'mount_profile', lambda *_: destination)

    started, killed = threading.Event(), threading.Event()
    copies = []

    class Fetch:
        def __init__(self, command, *, stdout, **_kwargs):
            assert command[-1] == 'oc_browser:Game.zip'
            copies.append(Path(stdout.name))
            stdout.write(data)
            stdout.flush()
            self.returncode = None if case == 'cancel' else 0
            started.set()

        def __enter__(self):
            return self

        def __exit__(self, *_args):
            return False

        def poll(self):
            return self.returncode

        def wait(self, timeout=None):
            if self.returncode is None:
                time.sleep(.01)
                raise subprocess.TimeoutExpired('rclone', timeout)
            return self.returncode

        def kill(self):
            killed.set()
            self.returncode = -9

    monkeypatch.setattr(cloud_read, 'subprocess',
                        SimpleNamespace(Popen=Fetch, DEVNULL=subprocess.DEVNULL, TimeoutExpired=subprocess.TimeoutExpired))
    left.navigate(source)
    wait(app, lambda: left.model.entries and left.model.entries[0].path == origin)
    left.open_entry(left.model.entries[0])
    wait(app, started.is_set)
    if case == 'cancel':
        left.navigate(initial)
        wait(app, lambda: killed.is_set() and not copies[0].exists())
        assert left.directory == initial and left.archive is None
        return
    if case == 'unreadable':
        wait(app, lambda: 'not a zip file' in left.message.text())
        assert left.directory == source and left.archive is None and not copies[0].exists()
        return
    wait(app, lambda: left.archive == copies[0] and left.model.entries and left.model.entries[0].name == 'Folder')
    assert left.path_edit.text() == str(origin) + '!/'
    assert left.tabs.bar.tabToolTip(left.tabs.bar.currentIndex()) == left.path_edit.text()
    assert not origin.exists()
    data = archive(b'replacement bytes')
    row.update(ID='version-b', Size=len(data), Hashes={'sha256': sha256(data).hexdigest()})

    if case == 'browse':
        left.tabs.open()
        left.tabs.advance(-1)
        wait(app, lambda: left.archive == copies[0] and left.model.entries and left.model.entries[0].name == 'Folder')
        reachable = False
        left.open_entry(left.model.entries[0])
        wait(app, lambda: left.prefix == 'Folder/' and left.model.entries and left.model.entries[0].name == 'Readme.txt')
        left.table.selectionModel().select(left.proxy.index(0, 0), QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
        window.preview_selected()
        wait(app, lambda: 'original cloud bytes' in window.preview_dialog.findChild(QTextEdit).toPlainText())
        window.preview_dialog.close()
        app.sendPostedEvents(None, QEvent.DeferredDelete)
        reachable = True
        left.travel(-1)   # Back to the root of the same opened archive.
        wait(app, lambda: left.prefix == '' and left.model.entries and left.model.entries[0].name == 'Folder')
        left.travel(-1)   # Back from the archive to the original cloud folder.
        wait(app, lambda: left.archive is None and left.model.entries and left.model.entries[0].path == origin)
        wait(app, lambda: not copies[0].exists())
        left.travel(1)    # Reopen the archive from the refreshed provider listing.
        wait(app, lambda: len(copies) == 2 and left.archive == copies[-1] and left.model.entries)
        left.open_entry(left.model.entries[0])
        wait(app, lambda: left.model.entries and left.model.entries[0].member == 'Folder/Readme.txt')
        extracted = window.materialize(left.model.entries[0])
        assert extracted.read_bytes() == b'replacement bytes'
        return

    right.navigate(destination, activate=False)
    window.transfers_paused = True
    window.actions['extract'].trigger()
    wait(app, lambda: len(window.engine.transfers.jobs()) == 1)
    job, = window.engine.transfers.jobs()
    captured = Path(job['extraction']['archives'][0]['snapshot'])
    assert job['extraction']['inputs'] == [str(origin)] and captured.is_file()
    window.close()
    wait(app, lambda: not window.isVisible(), timeout=10)
    restarted = MainWindow(window.state_dir, initial, destination)
    restarted.show()
    try:
        wait(app, lambda: not restarted.busy and not restarted.engine.transfers.jobs(), timeout=10)
        assert (destination / 'Folder' / 'Readme.txt').read_bytes() == b'original cloud bytes'
        assert len(copies) == 1 and not captured.exists()
        assert restarted.engine.history[-1]['inputs'] == [str(origin)]
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible(), timeout=10)
        restarted.deleteLater()


def test_open_with_selected_application_and_cancel(window, app, monkeypatch):
    from opencommander import integrations
    pane = window.panes[0]
    window.activate(pane)
    pane.table.selectRow(0)
    calls = []
    def invoke(action, identifier):
        calls.append((action, identifier))
        return {'launched': False}
    monkeypatch.setattr(integrations, 'invoke', invoke)
    window.actions['open_with'].trigger()
    wait(app, lambda: window.status.text() in ('Abgebrochen', 'Cancelled'))
    assert calls == [('open-with', str(pane.directory / 'Grüße.txt'))]
    assert not window.engine.history
    assert window.status.text() in ('Abgebrochen', 'Cancelled')
    assert (pane.directory / 'Grüße.txt').exists()


@pytest.mark.parametrize('open_anyway', [True, False])
def test_default_open_failure_offers_the_same_file_to_native_chooser(window, app, monkeypatch, open_anyway):
    import zipfile
    from PySide6.QtWidgets import QDialog, QPushButton, QTextEdit
    from opencommander import integrations

    pane = window.panes[0]
    archive = pane.directory / 'Test.zip'
    payload = b'open with test'
    with zipfile.ZipFile(archive, 'w') as stream:
        stream.writestr('Datei #1.txt', payload)
    original = archive.read_bytes()
    pane.navigate(pane.directory, archive)
    wait(app, lambda: getattr(pane, 'listed_location', None) == pane.location())
    pane.table.selectRow(0)
    calls = []

    def invoke(action='list', identifier='', **kwargs):
        if action == 'open-default':
            calls.append((action, Path(identifier)))
            return dict(launched=False, reason='Fixture default application failed')
        if action == 'open-with':
            calls.append((action, Path(identifier)))
            assert Path(identifier).read_bytes() == payload
            return dict(launched=open_anyway)
        return []

    monkeypatch.setattr(integrations, 'invoke', invoke)
    QTest.keyClick(pane.table, Qt.Key_Return)
    wait(app, lambda: any(child.isVisible() for child in window.findChildren(QDialog, 'openFailureDialog')))
    dialog = window.findChild(QDialog, 'openFailureDialog')
    details = dialog.findChild(QTextEdit).toPlainText()
    assert 'Datei #1.txt' in details and 'Fixture default application failed' in details
    pending_copy = calls[0][1]
    assert pending_copy.read_bytes() == payload
    # The chooser must keep the original context even if another pane becomes active.
    window.activate(window.panes[1])
    QTest.mouseClick(dialog.findChild(QPushButton, 'chooseOtherApplication'), Qt.LeftButton)
    expected_status = 'archive_copy' if open_anyway else 'open_cancelled'
    wait(app, lambda: window.status.text() == window.tr_key(expected_status))
    assert calls == [('open-default', pending_copy), ('open-with', pending_copy)]
    assert pending_copy.exists() == open_anyway
    assert archive.read_bytes() == original and not window.engine.history


def test_default_open_uses_qt_when_native_helper_is_missing(window, app, monkeypatch):
    from opencommander import desktop_open, integrations
    served = []
    path = window.panes[0].directory / 'Grüße.txt'
    window.panes[0].table.selectRow(0)

    def invoke(action, identifier):
        assert (action, identifier) == ('open-default', str(path))
        raise integrations.DesktopHelperUnavailable('No helper')

    monkeypatch.setattr(integrations, 'invoke', invoke)
    monkeypatch.setattr(desktop_open.QDesktopServices, 'openUrl', lambda uri: served.append(Path(uri.toLocalFile())) or True)
    window.open_selected()
    wait(app, lambda: window.status.text() == window.tr_key('open_handed_off'))
    assert served == [path]


def test_preview_folder_opens_properties(window, app, monkeypatch):
    from opencommander import properties_ui
    pane = window.panes[0]
    folder = pane.directory / 'Test folder'
    folder.mkdir()
    pane.refresh()
    wait(app, lambda: any(item.path == folder for item in pane.model.entries))
    row = next(row for row in range(pane.proxy.rowCount()) if pane.entry_at(pane.proxy.index(row, 0)).path == folder)
    pane.table.selectRow(row)
    monkeypatch.setattr(properties_ui, 'invoke', lambda action, path: dict(name=folder.name, path=path, directory=True))
    QTest.keyClick(pane.table, Qt.Key_Space)
    wait(app, lambda: hasattr(window, 'properties_dialog') and str(folder) in window.properties_dialog.details.toPlainText())
    assert pane.directory == folder.parent
    window.properties_dialog.close()


def test_bounded_text_preview_preserves_utf8_at_the_limit(window, tmp_path):
    from opencommander.path_probe import text_snapshot
    path = tmp_path / 'preview.txt'
    limit = 2 * 1024**2
    prefix = b'x' * (limit - 1)
    path.write_bytes(prefix + 'ä'.encode())
    text = window.format_text_preview(text_snapshot(path))
    assert text == prefix.decode() + '\n\n' + window.tr_key('preview_text_truncated')
    path.write_bytes(prefix + b'\xc3!')
    assert window.format_text_preview(text_snapshot(path)) == window.tr_key('preview_text_unsupported')
    path.write_bytes(b'hello\0world')
    assert window.format_text_preview(text_snapshot(path)) == window.tr_key('preview_text_unsupported')


def test_preview_removal_message_is_available_in_every_interface_language():
    from opencommander.i18n import language_choices, text

    languages = [code for code, _ in language_choices()]
    messages = [text(code, 'preview_remove_changed') for code in languages]
    assert {'de', 'en', 'fr', 'ar', 'zh-Hans'} <= set(languages)
    assert all(message.strip() and message != 'preview_remove_changed' for message in messages)
    assert len(set(messages)) == len(languages)


@pytest.mark.parametrize(('language', 'changed'), [
    ('en', True), ('en', False), ('fr', True), ('ar', True), ('zh-Hans', True),
])
def test_cloud_document_removal_rejects_stale_preview(window, app, monkeypatch, language, changed):
    from PySide6.QtWidgets import QLabel, QPushButton
    from opencommander import cloud_trash, online_ui
    from opencommander.filesystem import Entry
    from opencommander.operations import SafetyError

    window.change_language(language)
    profile = dict(kind='pcloud', id='oc_docs', name='QA')
    window.online_profiles = [profile]
    path = online_ui.mount_path(window.state_dir, profile['id']) / 'note.txt'
    cached = window.state_dir / 'previews' / 'test' / path.name
    cached.parent.mkdir(parents=True, exist_ok=True)
    cached.write_bytes(b'original')
    entry = Entry(path.name, path, False, 8, cloud_stamp=('fixture', 'item', False, 8))
    monkeypatch.setattr(window, 'materialize', lambda *args, **kwargs: cached)
    monkeypatch.setattr(window, 'confirm_removal', lambda *args: True)

    def reject(*args, **kwargs):
        raise SafetyError(cloud_trash.CHANGED if changed else 'Offline')

    monkeypatch.setattr(cloud_trash, 'execute', reject)
    window.show_preview(entry)
    dialog = window.preview_dialog
    remove = dialog.findChild(QPushButton, 'documentPreviewTrash')
    wait(app, remove.isEnabled)
    finished = QSignalSpy(window.operation_finished)
    remove.click()
    wait(app, lambda: finished.count() == 1)
    expected = window.tr_key('preview_remove_changed') if changed else 'Offline'
    assert any(label.text() == expected for label in dialog.findChildren(QLabel))
    assert remove.isEnabled() == (not changed)
    assert dialog.layoutDirection() == window.layoutDirection()
    external = next(b for b in dialog.findChildren(QPushButton) if b.text() == window.tr_key('open_external'))
    close = next(b for b in dialog.findChildren(QPushButton) if b.text() == window.tr_key('close'))
    assert (close.x() < external.x()) == (language == 'ar')
    from opencommander import desktop_open
    callbacks = []
    monkeypatch.setattr(desktop_open, 'request_open', lambda *args, **kwargs: callbacks.append(kwargs['finished']))
    external.click()
    assert not remove.isEnabled()
    callbacks.pop()(False)
    assert external.isEnabled()
    assert remove.isEnabled() == (not changed)
    assert not window.engine.history
    dialog.close()


@pytest.mark.parametrize('replaced', [False, True], ids=['remove-and-undo', 'replacement'])
def test_text_preview_removal_validates_the_file_after_queue_wait(window, app, monkeypatch, replaced):
    from PySide6.QtWidgets import QMessageBox, QPushButton, QLabel, QTextEdit
    from opencommander.filesystem import Entry
    from opencommander.operations import PreviewSelectionChanged
    from shiboken6 import isValid

    pane, target = window.panes
    path = pane.directory / 'Prüfung.txt'
    original = b'Original contents'
    path.write_bytes(original)
    job = window.engine.transfers.create([path], target.directory, 'keep')
    blocker = window.transfers.add(job)
    blocker.state = 'paused'
    window.show_preview(Entry(path.name, path, False))
    dialog = window.preview_dialog
    view = dialog.findChild(QTextEdit)
    remove = dialog.findChild(QPushButton, 'documentPreviewTrash')
    wait(app, remove.isEnabled)
    assert view.toPlainText() == original.decode()
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)
    finished = QSignalSpy(window.operation_finished)
    remove.click()
    assert not remove.isEnabled() and window.operation_queue and path.read_bytes() == original
    if replaced:
        displaced = path.with_name('Original.txt')
        path.rename(displaced)
        path.write_bytes(b'Replacement bytes')
    blocker.state = 'complete'
    window.transfers.pump()
    wait(app, lambda: finished.count() == 1)
    if replaced:
        assert isinstance(finished.at(0)[0], PreviewSelectionChanged)
        assert path.read_bytes() == b'Replacement bytes' and displaced.read_bytes() == original
        assert not window.engine.history and not list(pane.directory.glob('.OpenCommanderTrash-*'))
        assert dialog.isVisible() and not remove.isEnabled() and view.toPlainText() == original.decode()
        assert any(label.text() == window.tr_key('preview_remove_changed') for label in dialog.findChildren(QLabel))
        dialog.close()
    else:
        assert finished.at(0)[0] is None and not path.exists()
        assert not isValid(dialog) or not dialog.isVisible()
        assert window.engine.history[-1]['label'] == 'trash'
        window.actions['undo'].trigger()
        wait(app, path.exists)
        assert path.read_bytes() == original
    window.engine.transfers.delete(job['id'])


def test_closing_a_slow_text_preview_cancels_the_helper(window, app, monkeypatch, tmp_path):
    import sys
    from opencommander import platform_support
    from opencommander.filesystem import Entry
    path = tmp_path / 'slow.txt'
    path.write_bytes(b'Test contents')
    started = tmp_path / 'started'
    original = platform_support.helper_command
    def command(name):
        if name == 'path_probe':
            return [sys.executable, '-c', 'import json,pathlib,sys,time\n'
                    'assert json.load(sys.stdin)["action"] == "text-preview"\n'
                    'pathlib.Path(sys.argv[1]).touch(); time.sleep(8)', str(started)]
        return original(name)
    monkeypatch.setattr(platform_support, 'helper_command', command)
    window.show_preview(Entry(path.name, path, False))
    wait(app, started.exists)
    window.preview_dialog.close()
    wait(app, lambda: not window.tasks, timeout=2)
    assert path.read_bytes() == b'Test contents'


def test_text_preview_removes_the_selected_symlink_and_keeps_its_target(window, app, monkeypatch):
    from PySide6.QtWidgets import QMessageBox, QPushButton, QTextEdit
    from opencommander.filesystem import Entry
    directory = window.panes[0].directory
    source, link = directory / 'target.txt', directory / 'link.txt'
    source.write_bytes(b'Target contents')
    link.symlink_to(source)
    window.show_preview(Entry(link.name, link, False, link=True))
    dialog = window.preview_dialog
    remove = dialog.findChild(QPushButton, 'documentPreviewTrash')
    wait(app, remove.isEnabled)
    assert dialog.findChild(QTextEdit).toPlainText() == 'Target contents'
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)
    completed = QSignalSpy(window.operation_finished)
    remove.click()
    wait(app, lambda: completed.count() == 1)
    assert completed.at(0)[0] is None and not link.is_symlink()
    assert source.read_bytes() == b'Target contents'


def test_preview_delete_moves_to_recoverable_trash_and_advances(window, app, monkeypatch):
    from PySide6.QtGui import QImage, QColor
    from PySide6.QtWidgets import QMessageBox
    pane = window.panes[0]
    paths = [pane.directory / name for name in ('first.png', 'second.png')]
    for path in paths:
        image = QImage(20, 20, QImage.Format_RGB32)
        image.fill(QColor('red'))
        assert image.save(str(path))
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 3)
    entry = next(entry for entry in pane.model.entries if entry.name == 'first.png')
    window.open_media(entry)
    viewer = window.preview_dialog
    wait(app, lambda: not viewer.current_image.isNull())
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)
    viewer.trash_current()
    wait(app, lambda: not window.busy and not viewer.deleting)
    wait(app, lambda: not viewer.current_image.isNull())
    assert not paths[0].exists()
    assert viewer.entries[viewer.index].path == paths[1]
    assert window.engine.history[-1]['label'] == 'trash'
    window.show_trash()
    history = window.history_panel
    wait(app, lambda: 0 in history.cards)
    assert window.history_dock.isVisible() and history.recovery.isChecked() and history.list.count() == 1
    history.cards[0].undo_button.click()
    wait(app, lambda: not window.busy and paths[0].exists())
    assert history.list.count() == 0
    viewer.close()
    window.history_dock.hide()


def test_preview_delete_cancel_preserves_file(window, app, monkeypatch):
    from PySide6.QtGui import QImage
    from PySide6.QtWidgets import QMessageBox
    path = window.panes[0].directory / 'keep.png'
    image = QImage(20, 20, QImage.Format_RGB32); image.fill(Qt.green); image.save(str(path))
    window.panes[0].refresh()
    wait(app, lambda: window.panes[0].proxy.rowCount() == 2)
    entry = next(entry for entry in window.panes[0].model.entries if entry.name == path.name)
    window.open_media(entry)
    viewer = window.preview_dialog
    wait(app, lambda: not viewer.current_image.isNull())
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.No)
    viewer.trash_current()
    assert path.exists() and not window.engine.history and not window.busy
    viewer.close()


def test_search_dialog_and_settings_language(window, app):
    window.show_tools('search')
    dialog = window.tools_dialog
    assert dialog.path.text() == str(window.active.directory)
    assert not dialog.sensitive.isChecked()
    assert dialog.query.text() == '*'
    dialog.query.setText('Grüße')
    dialog.run()
    wait(app, lambda: not dialog.pending)
    assert dialog.results.rowCount() == 1
    assert str(window.active.directory) in dialog.results.index(0, 0).data(Qt.AccessibleDescriptionRole)
    dialog.close()
    from opencommander.location_settings import LocationSettingsDialog
    settings = LocationSettingsDialog(window, window.known_locations)
    settings.language_combo.setCurrentIndex(settings.language_combo.findData('de'))
    assert window.language == 'de'
    settings.close()


def test_french_commander_tools_show_the_actual_results_in_french(window, app):
    from PySide6.QtWidgets import QLabel

    left, right = window.panes
    window.change_language('fr')
    (right.directory / 'Grüße.txt').write_bytes((left.directory / 'Grüße.txt').read_bytes())
    window.show_tools('search')
    search = window.tools_dialog
    assert search.run_button.text() == 'Démarrer' and search.sensitive.text() == 'Respecter la casse'
    assert not search.sensitive.isChecked()
    search.query.setText('GRÜẞE.txt')
    search.run_button.click()
    wait(app, lambda: not search.pending and search.results.rowCount() == 1)
    result = search.results.index(0, 0)
    assert result.data() == 'Grüße.txt' and result.data(Qt.ToolTipRole) == str(left.directory / 'Grüße.txt')
    assert search.status.text() == 'Résultats · 1'
    search.close()

    window.show_tools('compare')
    compare = window.tools_dialog
    compare.run_button.click()
    wait(app, lambda: not compare.pending and compare.results.rowCount() == 1)
    assert compare.results.index(0, 0).data() == 'Identique'
    compare.close()

    wait(app, lambda: left.model.rowCount() > 0)
    left.table.selectRow(0)
    window.show_tools('rename')
    rename = window.tools_dialog
    assert 'Modèle de nom' in [label.text() for label in rename.findChildren(QLabel)]
    rename.pattern.setText('Nouveau-[N][E]')
    rename.run_button.click()
    wait(app, rename.apply_button.isEnabled)
    assert rename.results.index(0, 0).data() == 'Grüße.txt → Nouveau-Grüße.txt'
    assert not (left.directory / 'Nouveau-Grüße.txt').exists()
    rename.close()


@pytest.mark.parametrize('activation', ['enter', 'click', 'replaced', 'replaced_without_direntry_ids'])
def test_search_uses_edited_path_and_reveals_selected_result(window, app, tmp_path, monkeypatch, activation):
    from shiboken6 import isValid
    from opencommander import commander_tools, ui
    pane = window.active
    other = window.panes[1]
    root = tmp_path / 'test search'
    child = root / 'subfolder'
    child.mkdir(parents=True)
    result = child / 'Bericht.TXT'
    result.write_bytes(b'search fixture')
    if activation == 'replaced_without_direntry_ids':
        listing = ui.listing

        def without_scandir_identity(*args, **options):
            rows = listing(*args, **options)
            for entry in rows:
                entry.file_stamp = None
            return rows

        monkeypatch.setattr(commander_tools, 'listing', without_scandir_identity)
        monkeypatch.setattr(ui, 'listing', without_scandir_identity)
    window.show_tools('search')
    dialog = window.tools_dialog
    assert dialog.windowModality() == Qt.WindowModal
    dialog.query.clear()
    dialog.run_button.click()
    assert not dialog.pending and dialog.status.text() in ('Bitte Suchmuster eingeben.', 'Enter a search pattern.')
    dialog.path.setText(root.as_uri())
    dialog.query.setText('bericht.*')
    QTest.keyClick(dialog.query, Qt.Key_Return)
    wait(app, lambda: not dialog.pending and dialog.results.rowCount() == 1)
    item = dialog.results.index(0, 0)
    assert item.data(Qt.ToolTipRole) == str(result)
    replaced = activation.startswith('replaced')
    if replaced:
        result.rename(child / 'previous.txt')
        result.write_bytes(b'replacement fixture')
    window.activate(other)
    if activation == 'enter':
        dialog.items.setCurrentIndex(item)
        dialog.items.setFocus()
        QTest.keyClick(dialog.items, Qt.Key_Return)
    else:
        wait(app, lambda: not dialog.items.visualRect(item).isEmpty())
        QTest.mouseClick(dialog.items.viewport(), Qt.LeftButton, pos=dialog.items.visualRect(item).center())
    wait(app, lambda: not isValid(dialog) or not dialog.isVisible())
    wait(app, lambda: pane.listed_location == (child, None, ''))
    if replaced:
        assert not pane.selected() and pane.message.text() == window.tr_key('tools_search_file_changed')
        assert pane.message.text() == window.status.text()
        assert (child / 'previous.txt').read_bytes() == b'search fixture'
        assert result.read_bytes() == b'replacement fixture'
    else:
        assert [entry.path for entry in pane.selected()] == [result]
        assert result.read_bytes() == b'search fixture'
    assert window.active is pane and other.directory != child


def test_equal_search_names_keep_distinct_folder_paths_and_open_the_selected_match(window, app, tmp_path):
    from PySide6.QtGui import QFontMetrics
    from opencommander.tools_ui import RESULT_DETAIL

    left, right = window.panes
    original_right = right.location()
    root = tmp_path / ('Long-root-' + 'a' * 70)
    name = 'Long shared report name-' + 'x' * 100 + '.txt'
    paths = []
    for folder in ('Nord', 'Süd'):
        directory = root / folder
        directory.mkdir(parents=True)
        path = directory / name
        path.write_text(folder)
        paths.append(path)
    window.activate(left)
    window.show_tools('search')
    dialog = window.tools_dialog
    dialog.path.setText(str(root))
    dialog.query.setText('Long shared report name*')
    QTest.keyClick(dialog.query, Qt.Key_Return)
    wait(app, lambda: not dialog.pending and dialog.results.rowCount() == 2)
    results = {Path(dialog.results.index(row, 0).data(Qt.UserRole)): dialog.results.index(row, 0)
               for row in range(2)}
    assert set(results) == set(paths)
    metrics = QFontMetrics(dialog.items.font())
    assert all(metrics.elidedText(index.data(RESULT_DETAIL), Qt.ElideMiddle, 220).endswith(path.parent.name)
               for path, index in results.items())
    for path, index in results.items():
        assert index.data(Qt.DisplayRole) == name
        assert index.data(Qt.ToolTipRole) == index.data(Qt.AccessibleDescriptionRole) == str(path)
    selected = paths[1]
    dialog.items.setCurrentIndex(results[selected])
    dialog.items.setFocus()
    QTest.keyClick(dialog.items, Qt.Key_Return)
    wait(app, lambda: left.listed_location == (selected.parent, None, ''))
    assert window.active is left and right.location() == original_right
    assert [entry.path for entry in left.selected()] == [selected]
    assert paths[0].read_text() == 'Nord' and selected.read_text() == 'Süd'


@pytest.mark.parametrize('replaced', [False, True])
def test_local_search_reveals_only_the_folder_seen_during_the_scan(window, app, tmp_path, replaced):
    pane = window.active
    root = tmp_path / 'test search'
    folder = root / 'Berichte'
    folder.mkdir(parents=True)
    (folder / 'file.txt').write_bytes(b'isolated search result')
    window.show_tools('search')
    dialog = window.tools_dialog
    dialog.path.setText(str(root))
    dialog.query.setText('Berichte')
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending and dialog.results.rowCount() == 1)
    if replaced:
        folder.rename(root / 'old')
        folder.mkdir()
    item = dialog.results.index(0, 0)
    dialog.items.setCurrentIndex(item)
    dialog.items.setFocus()
    QTest.keyClick(dialog.items, Qt.Key_Return)
    wait(app, lambda: pane.listed_location == (root, None, ''))
    if replaced:
        assert not pane.selected()
        assert pane.message.text() == window.tr_key('tools_search_folder_changed')
        assert (root / 'old/file.txt').read_bytes() == b'isolated search result'
    else:
        assert [entry.path for entry in pane.selected()] == [folder]


@pytest.mark.parametrize('outcome', ['open', 'replaced_before', 'replaced_during', 'cancel', 'pane_changed'])
def test_cloud_search_folder_opens_only_the_verified_result(window, app, monkeypatch, outcome):
    from threading import Event
    from shiboken6 import isValid
    from opencommander import cloud_tools, cloud_trash, online_ui, ui

    pane, other = window.panes
    previous_location = pane.directory
    profile = dict(id='oc_folder_search', name='OneDrive Prüfung', kind='onedrive')
    window.online_profiles = [profile]
    online_ui.private_config(window.state_dir).write_text('[oc_folder_search]\ntype = onedrive\n')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    target = root / 'Prüfordner'
    folder = dict(Name=target.name, Path=target.name, ID='found-folder', IsDir=True, Size=-1)
    proof = dict(Name='Nachweis.txt', Path='Nachweis.txt', ID='child-file', IsDir=False, Size=17)
    hidden = dict(proof, Name='.Geheim', Path='.Geheim', ID='hidden-child')
    calls = []
    mounted = []
    listing_started = Event()

    def connected(path):
        return bool(mounted) and Path(path).is_relative_to(root)

    monkeypatch.setattr(cloud_tools, 'remote_location', connected)
    monkeypatch.setattr(ui, 'remote_location', connected)

    def mount(_main, selected, _cancel):
        assert selected == profile
        mounted.append(root)
        return root

    def query(command, cancel, *_args, **_options):
        remote = command[-1]
        calls.append(remote)
        if remote == 'oc_folder_search:':
            if '--recursive' in command:
                return [folder, dict(proof, Path=f'{target.name}/Nachweis.txt')]
            return [folder]
        assert remote == f'oc_folder_search:{target.name}' and '--recursive' not in command
        listing_started.set()
        if outcome == 'replaced_during':
            folder['ID'] = 'swapped-during-listing'
        if outcome == 'cancel':
            assert cancel.wait(4)
        return [proof, hidden]

    monkeypatch.setattr(online_ui, 'mount_profile', mount)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    window.show_tools('search')
    dialog = window.tools_dialog
    dialog.path.setText(root.as_uri())
    dialog.query.setText(target.name)
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending and dialog.results.rowCount() == 1)
    item = dialog.results.index(0, 0)
    assert item.data(Qt.ToolTipRole) == f"OneDrive Prüfung:/{target.name}"
    assert not mounted
    if outcome == 'replaced_before':
        folder['ID'] = 'swapped-before-listing'
    elif outcome == 'pane_changed':
        pane.navigate(previous_location.parent)
        previous_location = pane.directory
    wait(app, lambda: not dialog.items.visualRect(item).isEmpty())
    QTest.mouseClick(dialog.items.viewport(), Qt.LeftButton, pos=dialog.items.visualRect(item).center())
    if outcome == 'cancel':
        wait(app, listing_started.is_set)
        dialog.cancel_button.click()
    if outcome == 'open':
        wait(app, lambda: not isValid(dialog) or not dialog.isVisible())
        wait(app, lambda: pane.listed_location == (target, None, ''))
        assert pane.directory == target and [item.name for item in pane.model.entries] == ['Nachweis.txt']
        assert window.active is pane and other.directory != target
        assert mounted == [root] and calls.count(f'oc_folder_search:{target.name}') == 1
    else:
        wait(app, lambda: not dialog.pending)
        assert dialog.isVisible() and dialog.results.rowCount() == 1
        assert pane.directory == previous_location
        if outcome == 'cancel':
            assert dialog.status.text() == 'Abgebrochen.'
        elif outcome == 'pane_changed':
            assert 'Dateibereich hat sich geändert' in dialog.status.text() and not mounted
        else:
            assert dialog.status.text() == cloud_trash.CHANGED
            assert bool(mounted) == (outcome == 'replaced_during')
        dialog.close()


@pytest.mark.parametrize('kind,outcome', [('onedrive', 'open'), ('drive', 'open'), ('onedrive', 'replaced'),
                                        ('onedrive', 'cancel'), ('onedrive', 'limit')])
def test_direct_cloud_search_uses_provider_tree_and_reveals_the_selected_version(window, app, monkeypatch, kind, outcome):
    import threading
    from shiboken6 import isValid
    from opencommander import cloud_trash, online_ui, ui

    pane, other = window.panes
    profile = dict(id='oc_search', kind=kind, name='Online Test', remote_directory='Company/Shared')
    window.online_profiles = [profile]
    online_ui.private_config(window.state_dir).write_text(f'[oc_search]\ntype = {kind}\n')
    mount = online_ui.mount_path(window.state_dir, profile['id'])
    pane.directory = mount / 'Home'
    base = 'oc_search:Company/Shared'
    calls = []
    started = threading.Event()
    team = dict(Name='Team', Path='Team', ID='team', IsDir=True, Size=-1)
    nested = dict(Name='Nested', Path='Nested', ID='nested', IsDir=True, Size=-1)
    hidden = dict(Name='.Hidden', Path='.Hidden', ID='hidden', IsDir=True, Size=-1)
    name = 'Bericht.DOCX' if kind == 'drive' else 'Bericht.TXT'
    item = dict(Name=name, Path=f'Nested/{name}', ID='original', IsDir=False, Size=-1 if kind == 'drive' else 14)
    hidden_result = dict(item, ID='hidden-result', Path=f'.Hidden/{name}')
    distractor = dict(item, Name='Other.txt', Path='Other.txt', ID='other', Size=8)

    def query(command, cancel, *_args, **_kwargs):
        path = command[-1]
        calls.append((path, '--recursive' in command))
        if path == base:
            return [team]
        if path == base + '/Team':
            assert '--recursive' in command
            started.set()
            if outcome == 'cancel':
                assert cancel.wait(4)
            return [nested, hidden, item, hidden_result, distractor]
        assert path == base + '/Team/Nested'
        return [dict(item, Path=name)]

    def mounted(_main, selected, _cancel):
        assert selected == profile
        (mount / 'Team' / 'Nested').mkdir(parents=True)
        return mount

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    if outcome == 'limit':
        monkeypatch.setattr(cloud_trash, 'TREE_LIMIT', 1)
    monkeypatch.setattr(online_ui, 'mount_profile', mounted)
    previous_remote = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location',
                        lambda path: Path(path).is_relative_to(mount) and mount.exists() or previous_remote(path))
    window.activate(pane)
    window.show_tools('search')
    dialog = window.tools_dialog
    assert dialog.path.text() == 'Online Test:/Home'
    dialog.path.setText((mount / 'Team').as_uri() if kind == 'drive' else 'Online Test:/Team')
    dialog.query.setText('bericht.*')
    assert not dialog.sensitive.isChecked()
    dialog.run_button.click()
    wait(app, started.is_set)
    if outcome == 'cancel':
        dialog.cancel_button.click()
        wait(app, lambda: not dialog.pending)
        assert dialog.results.rowCount() == 0 and not mount.exists()
        assert dialog.status.text() == window.tr_key('tools_cancelled')
        dialog.close()
        return
    wait(app, lambda: not dialog.pending)
    if outcome == 'limit':
        assert not mount.exists() and dialog.results.rowCount() == 0
        assert 'Limit: 1' in dialog.status.text()
        dialog.close()
        return
    assert not mount.exists() and dialog.results.rowCount() == 1
    index = dialog.results.index(0, 0)
    assert index.data(Qt.ToolTipRole) == f'Online Test:/Team/Nested/{name}'
    if outcome == 'replaced':
        item['ID'] = 'replacement'
    window.activate(other)
    dialog.items.setCurrentIndex(index)
    QTest.keyClick(dialog.items, Qt.Key_Return)
    wait(app, lambda: not isValid(dialog) or not dialog.isVisible())
    wait(app, lambda: pane.directory == mount / 'Team' / 'Nested' and pane.model.rowCount() == 1)
    assert window.active is pane and other.directory != pane.directory
    assert calls.count((base + '/Team', True)) == 1 and (base + '/Team/Nested', False) in calls
    if outcome == 'replaced':
        assert not pane.selected()
        assert pane.message.text() == cloud_trash.CHANGED
    else:
        [selection] = pane.selected()
        assert selection.name == name and selection.google_native == (kind == 'drive')


@pytest.mark.parametrize('mode', ['search', 'compare', 'rename'])
def test_commander_tools_discard_late_results_after_cancel(window, app, monkeypatch, mode):
    import threading
    from opencommander import commander_tools

    ready, release = threading.Event(), threading.Event()
    pane = window.active
    pane.table.selectRow(0)
    entry = pane.selected()[0]
    if mode == 'search':
        operation, result = 'search', ([entry], [])
    elif mode == 'compare':
        operation, result = 'compare', ([('file.txt', 'equal', '')], [])
    else:
        operation = 'rename_plan'
        result = [commander_tools.Rename(entry.path, entry.path.with_name('renamed.txt'), ())]

    def finish_late(*args, **_options):
        ready.set()
        assert release.wait(5)
        return result

    monkeypatch.setattr(commander_tools, operation, finish_late)
    window.show_tools(mode)
    dialog = window.tools_dialog
    try:
        dialog.run_button.click()
        assert ready.wait(5)
        assert dialog.pending
        dialog.cancel_button.click()
        assert dialog.cancel.is_set() and dialog.isVisible()
    finally:
        release.set()
    wait(app, lambda: not dialog.pending)
    assert not dialog.results.rowCount() and not dialog.apply_button.isEnabled() and dialog.plan is None
    assert dialog.status.text() in ('Abgebrochen.', 'Cancelled.')
    dialog.cancel_button.click()


@pytest.mark.parametrize('view', ['online', 'external_webdav'])
def test_pcloud_files_never_fall_back_to_an_unconditional_mount_rename(window, app, monkeypatch, view):
    from PySide6.QtWidgets import QInputDialog
    from opencommander import online_ui, pcloud_batch_rename

    pane = window.active
    profile = dict(id='oc_protected_pcloud', kind='pcloud', name='pCloud test')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    root.mkdir(parents=True)
    if view == 'online':
        window.online_profiles = [profile]
    else:
        window.integration_timer.stop()
        wait(app, lambda: not window.integration_scanning)
        window.integration_locations = [dict(id='davs://ewebdav.pcloud.com/', kind='Network / Cloud',
                                             name='pCloud EU', path=str(root), mounted=True)]
    source = root / 'Bericht.txt'
    source.write_bytes(b'original pCloud file')
    occupied = root / 'Belegt.txt'
    occupied.write_bytes(b'other client file')
    pane.navigate(root, reconnect=False)
    monkeypatch.setattr(QInputDialog, 'getText', lambda *_args, **_kwargs: pytest.fail('unsafe fallback prompt'))
    if view == 'online':
        from opencommander.filesystem import Entry
        pane.model.replace([Entry(source.name, source, False)])
    else:
        wait(app, lambda: pane.proxy.rowCount() == 2)
    index = next(pane.proxy.index(row, 0) for row in range(pane.proxy.rowCount())
                 if pane.entry_at(pane.proxy.index(row, 0)).path == source)
    pane.table.selectionModel().select(index, QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
    window.actions['rename'].trigger()
    assert window.status.text() == pcloud_batch_rename.FILES_UNSUPPORTED
    assert not window.busy and not window.engine.history
    assert source.read_bytes() == b'original pCloud file' and occupied.read_bytes() == b'other client file'


@pytest.mark.parametrize('outcome', ['success', 'batch', 'delayed_f2', 'delayed_batch',
                                     'head_forbidden_once', 'head_forbidden_always',
                                     'pending_forward', 'pending_reverse', 'stale_reverse',
                                     'lagging_old_tag', 'lagging_new_tag',
                                     'persistent_old_tag', 'persistent_new_tag',
                                     'head_unauthorized', 'move_forbidden', 'new_source_after_move',
                                     'collision', 'changed', 'lost_reply', 'no_revision',
                                     'no_move', 'undo_conflict', 'undo_saved_transfer'])
def test_pcloud_webdav_rename_uses_conditional_move_and_undo(window, app, monkeypatch, outcome):
    import base64
    import http.client
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    import shutil
    import socket
    import ssl
    import subprocess
    from threading import Thread
    from urllib.parse import unquote, urlsplit

    from PySide6.QtWidgets import QInputDialog
    from opencommander import online_ui, server_connections, ui, webdav_rename
    from opencommander.operations import FileEngine

    openssl = shutil.which('openssl')
    if not openssl:
        pytest.skip('OpenSSL is required for the isolated TLS fixture')
    fixture = window.state_dir.parent
    cert, key, configuration = (fixture / name for name in ('server.pem', 'server-key.pem', 'openssl.cnf'))
    configuration.write_text('[req]\ndistinguished_name=dn\nprompt=no\nx509_extensions=ext\n'
                             '[dn]\nCN=ewebdav.pcloud.com\n[ext]\n'
                             'subjectAltName=DNS:ewebdav.pcloud.com\nbasicConstraints=critical,CA:TRUE\n')
    subprocess.run([openssl, 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
                    '-config', str(configuration), '-keyout', str(key), '-out', str(cert)],
                   check=True, capture_output=True, timeout=10)
    section, metadata = server_connections.webdav_settings(
        'https://ewebdav.pcloud.com/test/', 'fixture-user', 'password', str(cert))
    profile = dict(metadata, id='oc_webdavrename', kind='webdav', name='pCloud WebDAV fixture')
    window.online_profiles = [profile]
    window.server_secrets = {profile['id']: 'fixture-only-password'}
    server_connections.write_config(online_ui.private_config(window.state_dir), profile['id'], section)
    mount = online_ui.mount_path(window.state_dir, profile['id'])
    mount.mkdir(parents=True)
    source = mount / 'Bericht.txt'
    target = mount / ('Grüße [QA F2].txt' if outcome == 'delayed_f2' else 'Neuer Bericht.txt')
    content = b'pCloud rename proof'
    source.write_bytes(content)
    batch = outcome in ('batch', 'delayed_batch')
    delayed = outcome in ('delayed_f2', 'delayed_batch')
    if batch:
        (mount / 'Foto2.txt').write_bytes(b'second report proof')
    etags = {path.name: f'"{number}"' for number, path in enumerate(mount.iterdir(), 1)}
    moves = []
    stale_heads = {}
    stale_reads = []
    denied = []
    if outcome.endswith('_tag') or outcome in ('pending_forward', 'pending_reverse', 'stale_reverse'):
        monkeypatch.setattr(webdav_rename, 'MOVE_CONFIRMATION_DELAYS', (0, .01, .02))
    stale = []
    authorization = 'Basic ' + base64.b64encode(b'fixture-user:fixture-only-password').decode()

    class Dav(BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def reply(self, status, **headers):
            self.send_response(status)
            for name, value in headers.items():
                self.send_header(name.replace('_', '-'), value)
            self.end_headers()

        def leaf(self, address):
            assert self.headers['Authorization'] == authorization
            path = unquote(urlsplit(address).path)
            assert path.startswith('/test/') and '/' not in path[len('/test/'):]
            return mount / path[len('/test/'):]

        def do_OPTIONS(self):
            self.leaf(self.path)
            self.reply(200, DAV='1', Allow='OPTIONS, HEAD' if outcome == 'no_move' else 'OPTIONS, HEAD, MOVE')

        def do_HEAD(self):
            path = self.leaf(self.path)
            if outcome.endswith('_tag') and len(moves) == 2:
                old, new, _, _ = moves[-1]
                probe = old if outcome.endswith('old_tag') else new
                if path.name == probe and (outcome.startswith('persistent') or len(stale) < 2):
                    stale.append(path.name)
                    self.reply(200, Content_Length=str(len(content)), ETag='"other-version"')
                    return
            if outcome in ('pending_forward', 'pending_reverse', 'stale_reverse') and (
                    len(moves) == (1 if outcome == 'pending_forward' else 2)):
                old, new, _, revision = moves[-1]
                if len(stale) < (4 if outcome == 'stale_reverse' else 8):
                    stale.append(path.name)
                    if path.name == old:
                        self.reply(200, Content_Length=str(len(content)), ETag=revision)
                    else:
                        self.reply(404)
                    return
            if moves and path.name == moves[-1][1] and (
                    outcome in ('head_forbidden_always', 'head_unauthorized', 'new_source_after_move') or
                    outcome == 'head_forbidden_once' and len(denied) < len(moves)):
                denied.append(path.name)
                self.reply(401 if outcome == 'head_unauthorized' else 403)
                return
            if path.name in stale_heads:
                stale_reads.append(path.name)
                status, headers = stale_heads.pop(path.name)
                self.reply(status, **headers)
                return
            if not path.exists():
                self.reply(404)
            elif outcome == 'no_revision':
                self.reply(200, Content_Length=str(path.stat().st_size))
            else:
                self.reply(200, Content_Length=str(path.stat().st_size), ETag=etags[path.name])

        def do_MOVE(self):
            old, new = self.leaf(self.path), self.leaf(self.headers['Destination'])
            expect = self.headers['If-Match']
            moves.append((old.name, new.name, self.headers['Overwrite'], expect))
            if outcome == 'move_forbidden':
                self.reply(403)
                return
            if outcome == 'collision' and len(moves) == 1:
                new.write_bytes(b'late arrival remains intact')
                etags[new.name] = '"new-client-id"'
            if outcome == 'changed' and len(moves) == 1:
                old.write_bytes(b'new source revision')
                etags[old.name] = '"edited-id"'
            if self.headers['Overwrite'] != 'F':
                self.reply(400)
            elif new.exists() or etags[old.name] != expect:
                self.reply(412)
            else:
                if delayed:
                    stale_heads[old.name] = (200, dict(Content_Length=str(old.stat().st_size), ETag=expect))
                    stale_heads[new.name] = (404, {})
                old.rename(new)
                etags[new.name] = etags.pop(old.name)
                if outcome == 'new_source_after_move':
                    old.write_bytes(b'another document')
                    etags[old.name] = '"other-document"'
                if outcome == 'lost_reply' and len(moves) == 1:
                    self.connection.shutdown(socket.SHUT_RDWR)
                    return
                self.reply(201)

    server = ThreadingHTTPServer(('127.0.0.1', 0), Dav)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(cert, key)
    server.socket = tls.wrap_socket(server.socket, server_side=True)
    worker = Thread(target=server.serve_forever, daemon=True)
    worker.start()
    real_connection = http.client.HTTPSConnection

    class FixtureConnection(real_connection):
        def __init__(self, host, port, **options):
            assert (host, port) == ('ewebdav.pcloud.com', 443)
            super().__init__(host, port, **options)
            self._create_connection = lambda _address, timeout, *_args: socket.create_connection(server.server_address, timeout)

    monkeypatch.setattr(webdav_rename, 'HTTPSConnection', FixtureConnection)
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path).is_relative_to(mount))
    prompts = []
    monkeypatch.setattr(QInputDialog, 'getText', lambda *_args, **_kwargs: (prompts.append(True) or target.name, True))
    pane = window.active
    pane.navigate(mount)
    changes = QSignalSpy(window.operation_finished)
    try:
        wait(app, lambda: pane.listed_location == (mount, None, ''))
        if batch:
            pane.table.selectAll()
            window.show_tools('rename')
            dialog = window.tools_dialog
            dialog.pattern.setText('Neu-[N][E]')
            dialog.run_button.click()
            wait(app, dialog.apply_button.isEnabled)
            dialog.apply_button.click()
        else:
            pane.table.selectionModel().select(pane.proxy.index(0, 0),
                                               QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
            window.actions['rename'].trigger()
        if outcome == 'no_revision':
            wait(app, lambda: window.status.text() == webdav_rename.NO_REVISION)
            assert not prompts and not moves and source.read_bytes() == content
            return
        try:
            wait(app, lambda: changes.count() == 1)
        except AssertionError as error:
            raise AssertionError((window.status.text(), prompts, moves)) from error
        assert all(move[2] == 'F' and move[3].startswith('"') for move in moves)
        if outcome.endswith('_tag'):
            assert changes.at(0)[0] is None and len(moves) == 1
            window.actions['undo'].trigger()
            wait(app, lambda: changes.count() == 2)
            assert len(moves) == 2 and source.read_bytes() == content and not target.exists()
            if outcome.startswith('persistent'):
                assert len(stale) == 3 and changes.at(1)[0] is not None
                assert window.engine.history[-1]['records'][0]['webdav_pending_confirmation'] == 'reverse'
            else:
                assert len(stale) == 2 and changes.at(1)[0] is None and not window.engine.history
        elif outcome in ('pending_forward', 'pending_reverse', 'stale_reverse'):
            assert len(moves) == 1 and target.read_bytes() == content
            if outcome == 'pending_forward':
                assert changes.at(0)[0] is not None and len(stale) == 6
                window.engine = FileEngine(window.state_dir)
                window.reload_history()
            else:
                assert changes.at(0)[0] is None
            window.actions['undo'].trigger()
            wait(app, lambda: changes.count() == 2)
            if outcome == 'pending_reverse':
                assert changes.at(1)[0] is not None and len(stale) == 6
                assert len(moves) == 2 and source.read_bytes() == content
                window.engine = FileEngine(window.state_dir)
                window.reload_history()
                window.actions['undo'].trigger()
                wait(app, lambda: changes.count() == 3)
            assert changes.at(changes.count() - 1)[0] is None
            assert not window.engine.history and len(moves) == 2
            assert source.read_bytes() == content and not target.exists()
        elif outcome in ('head_forbidden_always', 'head_unauthorized'):
            assert changes.at(0)[0] is not None and len(moves) == 1 and window.engine.history
            assert len(denied) == (2 if outcome == 'head_forbidden_always' else 1)
            assert not source.exists() and target.read_bytes() == content
        elif outcome == 'new_source_after_move':
            assert changes.at(0)[0] is not None and len(moves) == 1 and window.engine.history
            assert not denied and source.read_bytes() == b'another document' and target.read_bytes() == content
        elif outcome == 'move_forbidden':
            assert changes.at(0)[0] is not None and len(moves) == 1 and not window.engine.history
            assert source.read_bytes() == content and not target.exists()
        elif outcome == 'no_move':
            assert str(changes.at(0)[0]) == webdav_rename.NO_MOVE
            assert not moves and not window.engine.history and source.read_bytes() == content
        elif outcome == 'collision':
            assert changes.at(0)[0] is not None and not window.engine.history
            assert source.read_bytes() == content and target.read_bytes() == b'late arrival remains intact'
        elif outcome == 'changed':
            assert changes.at(0)[0] is not None and not window.engine.history
            assert source.read_bytes() == b'new source revision' and not target.exists()
        else:
            assert (changes.at(0)[0] is not None) == (outcome == 'lost_reply')
            assert not source.exists()
            assert bool(prompts) == (not batch)
            renamed = mount / 'Neu-Bericht.txt' if batch else target
            assert renamed.read_bytes() == content
            assert 'fixture-only-password' not in window.engine.history_file.read_text()
            if batch:
                assert (mount / 'Neu-Foto2.txt').read_bytes() == b'second report proof'
                dialog.close()
            if outcome == 'lost_reply':
                window.engine = FileEngine(window.state_dir)
                window.reload_history()
            if outcome == 'undo_conflict':
                source.write_bytes(b'new unrelated original name')
                etags[source.name] = '"unrelated-original-name"'
            if outcome == 'undo_saved_transfer':
                job = window.engine.transfers.create([renamed], window.panes[1].directory, 'keep')
            window.actions['undo'].trigger()
            wait(app, lambda: changes.count() == 2)
            if outcome == 'undo_conflict':
                assert changes.at(1)[0] is not None and window.engine.history and len(moves) == 1
                assert source.read_bytes() == b'new unrelated original name' and renamed.read_bytes() == content
            elif outcome == 'undo_saved_transfer':
                assert changes.at(1)[0] is not None and window.engine.history and len(moves) == 1
                assert window.engine.transfers.jobs()[0]['id'] == job['id']
                assert not source.exists() and renamed.read_bytes() == content
            else:
                assert changes.at(1)[0] is None and not window.engine.history
                assert source.read_bytes() == content and not renamed.exists()
                if outcome == 'head_forbidden_once':
                    assert denied == [target.name, source.name] and len(moves) == 2
                if delayed:
                    assert len(moves) == (4 if batch else 2)
                    assert len(stale_reads) == 2 * len(moves)
                if batch:
                    assert (mount / 'Foto2.txt').read_bytes() == b'second report proof'
                    assert not (mount / 'Neu-Foto2.txt').exists()
    finally:
        server.shutdown()
        server.server_close()
        worker.join(timeout=3)


@pytest.mark.skipif(__import__('sys').platform != 'linux', reason='Linux volume names')
@pytest.mark.parametrize('filesystem', ['ntfs3', 'exfat'])
def test_multi_rename_correct_invalid_volume_preview_and_undo(window, app, monkeypatch, filesystem):
    from opencommander import transfer_store

    pane = window.active
    source = pane.directory / 'Grüße.txt'
    original = source.read_bytes()
    mount = transfer_store.mount_identity

    def volume(path):
        identity = mount(path)
        if path == source.parent:
            return dict(identity or {}, filesystem=filesystem)
        return identity

    monkeypatch.setattr(transfer_store, 'mount_identity', volume)
    pane.table.selectRow(0)
    window.show_tools('rename')
    dialog = window.tools_dialog
    dialog.pattern.setText('[N][E]')
    dialog.find.setText('Grüße')

    def preview(replacement):
        dialog.replacement.setText(replacement)
        assert not dialog.apply_button.isEnabled() and not dialog.results.rowCount()
        dialog.run_button.click()
        wait(app, lambda: not dialog.pending)

    preview('Entwurf')
    assert dialog.apply_button.isEnabled()
    for replacement in ('COM1', 'Foto?', '🎨' * 126):
        preview(replacement)
        assert dialog.status.text() and not dialog.apply_button.isEnabled()
        assert dialog.plan is None and not dialog.results.rowCount()
        assert source.read_bytes() == original and not window.engine.history

    target = pane.directory / 'Grüße-冬-🎨.txt'
    preview(target.stem)
    assert dialog.apply_button.isEnabled()
    assert dialog.results.index(0, 0).data() == f'{source.name} → {target.name}'
    changes = QSignalSpy(window.operation_finished)
    dialog.apply_button.click()
    wait(app, lambda: changes.count() == 1 and not dialog.pending)
    assert changes.at(0)[0] is None and not source.exists() and target.read_bytes() == original
    dialog.close()
    window.actions['undo'].trigger()
    wait(app, lambda: changes.count() == 2 and not window.busy)
    assert changes.at(1)[0] is None and source.read_bytes() == original and not target.exists()


def test_multi_rename_preview_displays_changes_and_invalidates_when_edited(window, app):
    from PySide6.QtCore import QPoint

    pane = window.active
    window.show_tools('rename')
    assert not hasattr(window, 'tools_dialog')
    pane.table.selectRow(0)
    window.show_tools('rename')
    dialog = window.tools_dialog
    dialog.resize(620, 320)
    app.processEvents()
    assert dialog.height() == 320
    for button in (dialog.run_button, dialog.apply_button, dialog.cancel_button):
        assert dialog.rect().contains(button.rect().translated(button.mapTo(dialog, QPoint())))
    form_bar = dialog.form_scroll.verticalScrollBar()
    assert form_bar.maximum() > 0
    dialog.pattern.setText('Kopie-[C]-[N][E]')
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending and dialog.apply_button.isEnabled())
    assert 'Grüße.txt → Kopie-001-Grüße.txt' in dialog.results.index(0, 0).data()
    assert (pane.directory / 'Grüße.txt').exists()
    assert not (pane.directory / 'Kopie-001-Grüße.txt').exists()
    dialog.digits.setValue(4)
    assert dialog.plan is None and not dialog.apply_button.isEnabled() and not dialog.results.rowCount()
    dialog.close()


@pytest.mark.parametrize('scenario', ['success', 'reserved_source', 'reserved_destination', 'reserved_alias',
                                      'stale', 'cancel', 'partial'])
def test_multi_rename_dialog_keeps_progress_conflicts_and_history_visible(window, app, monkeypatch, scenario):
    from threading import Event
    from opencommander import rename_history
    from opencommander.operations import Cancelled, SafetyError

    pane, other = window.panes
    first = pane.directory / 'Foto2.txt'
    second = pane.directory / 'Foto10.txt'
    first.write_bytes(b'first photograph fixture')
    second.write_bytes(b'second photograph fixture')
    first_target, second_target = (pane.directory / name for name in ('001-Foto2.txt', '002-Foto10.txt'))
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 3)
    for index in range(pane.proxy.rowCount()):
        cell = pane.proxy.index(index, 0)
        if pane.entry_at(cell).path in (first, second):
            pane.table.selectionModel().select(cell, QItemSelectionModel.Select | QItemSelectionModel.Rows)
    window.show_tools('rename')
    dialog = window.tools_dialog
    dialog.pattern.setText('[C]-[N][E]')
    dialog.run_button.click()
    wait(app, dialog.apply_button.isEnabled)
    assert [dialog.results.index(row, 0).data() for row in range(2)] == [
        'Foto2.txt → 001-Foto2.txt', 'Foto10.txt → 002-Foto10.txt']
    assert not first_target.exists() and not second_target.exists()
    changes = QSignalSpy(window.operation_finished)

    if scenario.startswith('reserved'):
        source, destination = first, other.directory
        if scenario == 'reserved_destination':
            source, destination = other.directory / first_target.name, pane.directory
            source.write_bytes(b'pending copy fixture')
        elif scenario == 'reserved_alias':
            alias = window.state_dir.parent / 'source alias'
            alias.symlink_to(pane.directory, target_is_directory=True)
            source = alias / first.name
        job = window.engine.transfers.create([source], destination, 'keep')
        job['status'] = 'paused'
        window.engine.transfers.save(job)
        if scenario == 'reserved_source':
            window.transfers.add(job)
        dialog.apply_button.click()
        assert not dialog.pending and dialog.isVisible() and dialog.apply_button.isEnabled()
        assert 'gespeicherter Auftrag' in dialog.status.text()
        assert not window.busy and changes.count() == 0 and not first_target.exists()
        assert window.engine.transfers.get(job['id'])['status'] == 'paused'
        window.engine.transfers.delete(job['id'])
        dialog.close()
        return

    if scenario == 'stale':
        first.rename(first.with_suffix('.original'))
        first.write_bytes(b'replacement source fixture')

    checkpoint = Event()
    if scenario in ('cancel', 'partial'):
        commit = rename_history.commit

        def hold(engine, *args):
            commit(engine, *args)
            if not checkpoint.is_set():
                checkpoint.set()
                assert engine.cancel.wait(6)

        monkeypatch.setattr(rename_history, 'commit', hold)
    dialog.apply_button.click()
    assert dialog.isVisible() and dialog.pending and dialog.progress.isVisible()
    assert not dialog.apply_button.isEnabled()
    if scenario in ('cancel', 'partial'):
        wait(app, checkpoint.is_set)
        assert first_target.read_bytes() == b'first photograph fixture'
        if scenario == 'partial':
            first_target.write_bytes(b'independent edit after rename')
        dialog.cancel_button.click()
        assert dialog.isVisible() and not dialog.cancel_button.isEnabled()
    wait(app, lambda: changes.count() == 1 and not dialog.pending)
    assert dialog.isVisible() and dialog.progress.isHidden() and dialog.cancel_button.isEnabled()
    assert not dialog.plan and not window.busy
    error = changes.at(0)[0]
    if scenario == 'stale':
        assert isinstance(error, SafetyError) and 'Vorschau veraltet' in dialog.status.text()
        assert not window.engine.history and first.read_bytes() == b'replacement source fixture'
        assert first.with_suffix('.original').read_bytes() == b'first photograph fixture'
        assert not first_target.exists()
    elif scenario in ('cancel', 'partial'):
        assert isinstance(error, Cancelled) and 'Abgebrochen' in dialog.status.text()
        assert not second_target.exists() and second.read_bytes() == b'second photograph fixture'
        if scenario == 'partial':
            assert len(window.engine.history[0]['records']) == 1 and 'Ein Schritt in der Historie' in dialog.status.text()
            assert first_target.read_bytes() == b'independent edit after rename'
        else:
            assert not window.engine.history and first.read_bytes() == b'first photograph fixture'
            assert not first_target.exists()
    else:
        assert error is None and '2 umbenannt' in dialog.status.text()
        assert first_target.read_bytes() == b'first photograph fixture'
        assert second_target.read_bytes() == b'second photograph fixture'
    dialog.close()
    if scenario == 'success':
        window.actions['undo'].trigger()
        wait(app, lambda: changes.count() == 2 and not window.busy)
        assert changes.at(1)[0] is None
        assert first.read_bytes() == b'first photograph fixture' and second.read_bytes() == b'second photograph fixture'
        assert not first_target.exists() and not second_target.exists()


def test_cancelling_multi_rename_leaves_an_independent_copy_running(window, app, monkeypatch):
    from threading import Event
    from opencommander import rename_history
    from opencommander.operations import Cancelled

    pane, other = window.panes
    original = pane.directory / 'Grüße.txt'
    renamed = pane.directory / 'Neu-Grüße.txt'
    copy_source = other.directory / 'copy.txt'
    copy_source.write_bytes(b'independent copy')
    destination = window.state_dir.parent / 'copy destination'
    destination.mkdir()
    copy_entered, copy_release, renamed_entered = Event(), Event(), Event()
    original_copy = window.engine.copy_file
    original_commit = rename_history.commit
    copy_engine = window.engine

    def hold_copy(source, target):
        copy_entered.set()
        assert copy_release.wait(8)
        return original_copy(source, target)

    def hold_rename(engine, *args):
        assert engine is not copy_engine
        original_commit(engine, *args)
        renamed_entered.set()
        assert engine.cancel.wait(6)
        engine.check_cancel()

    monkeypatch.setattr(copy_engine, 'copy_file', hold_copy)
    monkeypatch.setattr(rename_history, 'commit', hold_rename)
    changes = QSignalSpy(window.operation_finished)
    window.transfer(paths=[copy_source], directory=destination)
    try:
        wait(app, copy_entered.is_set)
        pane.table.selectionModel().select(pane.proxy.index(0, 0),
                                           QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
        window.show_tools('rename')
        dialog = window.tools_dialog
        dialog.pattern.setText('Neu-[N][E]')
        dialog.run_button.click()
        wait(app, dialog.apply_button.isEnabled)
        dialog.apply_button.click()
        wait(app, renamed_entered.is_set)
        assert renamed.read_bytes() == b'Hello from OpenCommander'
        dialog.cancel_button.click()
        wait(app, lambda: changes.count() == 1 and not dialog.pending)
        assert isinstance(changes.at(0)[0], Cancelled)
        assert not copy_engine.cancel.is_set() and len(window.transfers.active) == 1
        assert original.read_bytes() == b'Hello from OpenCommander' and not renamed.exists()
        dialog.close()
    finally:
        copy_release.set()
    wait(app, lambda: changes.count() == 2 and not window.busy)
    assert changes.at(1)[0] is None
    assert (destination / copy_source.name).read_bytes() == copy_source.read_bytes()
    assert [entry['label'] for entry in window.engine.history] == ['copy']


def f2_rename(window, pane, app, monkeypatch, source, name, *, wait_for_result=True, suggested_name=None):
    from PySide6.QtWidgets import QInputDialog

    def get_name(*_args, **options):
        if suggested_name is not None:
            assert options['text'] == suggested_name
        return name, True

    monkeypatch.setattr(QInputDialog, 'getText', get_name)
    row = next(row for row in range(pane.proxy.rowCount()) if pane.entry_at(pane.proxy.index(row, 0)).name == source)
    pane.table.selectRow(row)
    pane.table.setFocus()
    result = QSignalSpy(window.operation_finished)
    QTest.keyClick(pane.table, Qt.Key_F2)
    if wait_for_result:
        wait(app, lambda: result.count() == 1 and not pane.loading_bar.isVisible())
    return result


@pytest.mark.parametrize('scenario', ['success', 'scoped_external', 'stale_version', 'new_collision', 'changed_account',
                                      'cancelled', 'lost_reply', 'single_file', 'single_native'])
def test_google_multi_rename_from_the_dialog_without_a_mount(window, app, monkeypatch, scenario):
    from opencommander import cloud_trash, external_cloud, google_relocation, online_ui, ui
    from opencommander.filesystem import Entry
    from test_google_relocation import FakeBatchDrive

    wait(app, lambda: not window.integration_scanning)
    pane = window.active
    profile = dict(id='oc_drive', kind='drive', name='Team Drive', remote_directory='left')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    pane.directory = root
    pane.remote = True
    drive = FakeBatchDrive(online_ui.private_config(window.state_dir), monkeypatch)
    if scenario == 'scoped_external':
        profile = dict(id='external_drive', kind='drive', name='Team Drive', external=True, readback=True,
                       mount_root=str(root), remote_base='oc_drive:left', config_path=str(drive.config))
        monkeypatch.setattr(external_cloud, 'discover', lambda: [profile])
        window.external_cloud_profiles = [profile]
    else:
        window.online_profiles = [profile]
    remote_location = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path) == root or remote_location(path))
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')

    def list_pane(command, *_args, **_kwargs):
        assert command[-1] == 'oc_drive:left'
        return drive.list_rows(None, 'left')

    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', list_pane)
    originals = {identifier: item['title'] for identifier, item in drive.objects.items()}
    expected = dict(regular_file='001-Bericht.txt', google_native_id='002-Plan', project_folder='003-Projekt')
    digest = cloud_trash.configuration_digest(drive.config, profile.get('remote_base', 'oc_drive:'), 'drive')
    rows = drive.list_rows(None, 'left')
    pane.model.replace([Entry(row['Name'], root / row['Name'], row['IsDir'], max(0, row['Size']),
                              cloud_stamp=cloud_trash.selection_stamp(digest, row),
                              google_native=row['Size'] == -1 and not row['IsDir']) for row in rows])
    if scenario.startswith('single_'):
        identifier, source, suffix = ('regular_file', 'Bericht.txt', '.txt') if scenario == 'single_file' else (
            'google_native_id', 'Plan.docx', '.docx')
        name = 'Neu [C]' + suffix
        result = f2_rename(window, pane, app, monkeypatch, source, name)
        if error := result.at(0)[0]:
            raise error
        assert len(drive.patches) == 1 and any(item.name == name for item in pane.model.entries)
        assert {key: item['title'] for key, item in drive.objects.items()} == dict(
            originals, **{identifier: name if scenario == 'single_file' else 'Neu [C]'})
        assert window.engine.history[0]['label'] == 'rename' and not root.exists()
        window.actions['undo'].trigger()
        wait(app, lambda: result.count() == 2 and not pane.loading_bar.isVisible())
        assert result.at(1)[0] is None and any(item.name == source for item in pane.model.entries)
        assert {key: item['title'] for key, item in drive.objects.items()} == originals
        return
    pane.table.selectAll()
    window.show_tools('rename')
    dialog = window.tools_dialog
    dialog.pattern.setText('[C]-[N][E]')
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending)
    assert dialog.apply_button.isEnabled(), dialog.status.text()
    assert dialog.results.index(0, 0).data(Qt.AccessibleTextRole) == 'Bericht.txt → 001-Bericht.txt\nTeam Drive:/'
    assert dialog.results.index(1, 0).data() == 'Plan.docx → 002-Plan.docx'
    assert dialog.results.index(2, 0).data() == 'Projekt → 003-Projekt'
    assert not root.exists() and not drive.patches

    if scenario == 'stale_version':
        drive.objects['project_folder']['version'] = '123'
    elif scenario == 'new_collision':
        drive.extra_rows.append(dict(Name='003-Projekt', Path='003-Projekt', ID='other', IsDir=True, Size=-1))
    elif scenario == 'changed_account':
        drive.account = 'fixture_replacement_account'
    elif scenario == 'cancelled':
        publish = google_relocation.publish_relocation
        def cancel_after_one(engine, *args):
            publish(engine, *args)
            engine.cancel.set()
        monkeypatch.setattr(google_relocation, 'publish_relocation', cancel_after_one)
    elif scenario == 'lost_reply':
        drive.lose_response = True
    else:
        drive.write_token('fixture-refreshed-token')

    result = QSignalSpy(window.operation_finished)
    dialog.apply_button.click()
    wait(app, lambda: result.count() == 1)
    if scenario in ('success', 'scoped_external') and (error := result.at(0)[0]) is not None:
        raise error
    wait(app, lambda: not pane.loading_bar.isVisible())
    assert {entry.name for entry in pane.model.entries} == {row['Name'] for row in drive.list_rows(None, 'left')}, (
        pane.message.text(), result.at(0)[0])
    titles = {identifier: item['title'] for identifier, item in drive.objects.items()}
    assert not root.exists()
    if scenario in ('stale_version', 'new_collision', 'changed_account'):
        assert titles == originals and not drive.patches and not window.engine.history
        assert cloud_trash.CHANGED in str(result.at(0)[0])
        return
    if scenario in ('success', 'scoped_external'):
        assert result.at(0)[0] is None and titles == expected and len(drive.patches) == 3
    else:
        assert result.at(0)[0] is not None
        assert titles == dict(originals, regular_file=expected['regular_file']) and len(drive.patches) == 1
    [operation] = window.engine.history
    assert operation['label'] == 'multi_rename' and len(operation['records']) == len(drive.patches)
    assert 'fixture-' not in window.engine.history_file.read_text()
    window.actions['undo'].trigger()
    wait(app, lambda: result.count() == 2)
    assert result.at(1)[0] is None and not window.engine.history
    assert {identifier: item['title'] for identifier, item in drive.objects.items()} == originals
    wait(app, lambda: not pane.loading_bar.isVisible())
    assert {entry.name for entry in pane.model.entries} == {'Bericht.txt', 'Plan.docx', 'Projekt'}, pane.message.text()


@pytest.mark.parametrize('scenario', ['success', 'stale_version', 'changed_account', 'new_collision', 'collision', 'cancelled',
                                      'lost_reply', 'ack_then_read_failure', 'lost_undo', 'changed_before_undo',
                                      'single', 'single_stale', 'single_collision', 'single_lost_reply', 'single_waiting'])
def test_onedrive_multi_rename_from_dialog_and_history(window, app, monkeypatch, scenario):
    from copy import deepcopy
    from urllib.parse import unquote
    from opencommander import cloud_trash, onedrive_batch_rename as graph, online_ui, ui
    from opencommander.operations import SafetyError

    pane = window.active
    library = 'b!fixture_library'
    folder_id = 'week_item'
    profile = dict(id='oc_one', kind='onedrive', name='OneDrive Team', remote_directory='Team')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    directory = root / 'Week'
    window.online_profiles = [profile]
    config = online_ui.private_config(window.state_dir)

    def write_token(value):
        config.write_text('[oc_one]\ntype = onedrive\ndrive_id = personal_drive\ndrive_type = personal\n'
                          'token = {"access_token":"' + value + '"}\n')

    write_token('fake_original_token')
    account = ['personal_drive']
    timestamp = '2026-12-12T10:20:00Z'
    objects = {
        'test_file': dict(id='test_file', name='Report.txt', eTag='"file_before"', cTag='"file_data"', size=4,
                          file={}, fileSystemInfo={'lastModifiedDateTime': timestamp}),
        'test_folder': dict(id='test_folder', name='Work', eTag='"folder_before"', size=0, folder={}),
    }
    patches, extra = [], []
    for item in objects.values():
        item['parentReference'] = dict(id=folder_id, driveId=library)
    fixture = {'lose_reply': False}

    def rows_here():
        return [dict(Name=item['name'], Path=item['name'], ID=library + '#' + item['id'], IsDir='folder' in item,
                     Size=-1 if 'folder' in item else item['size'], ModTime=timestamp)
                for item in objects.values()] + extra

    def list_provider(command, *_args, **_kw):
        if command[-1] == 'oc_one:Team':
            return [dict(Name='Week', Path='Week', ID=library + '#' + folder_id, IsDir=True, Size=-1)]
        assert command[-1] == 'oc_one:Team/Week'
        return rows_here()

    def api(host, token, resource, *, name=None, etag=None):
        assert host == 'graph.microsoft.com' and token in ('fake_original_token', 'fake_refreshed_token')
        if resource.startswith('me/drive?'):
            assert name is None
            return {'id': account[0]}
        prefix, _, identifier = unquote(resource.split('?', 1)[0]).rpartition('/')
        assert prefix == f'drives/{library}/items'
        item = objects[identifier]
        if name is None and fixture.pop('forget_read', False):
            raise graph.Rejected(cloud_trash.CHANGED)
        if name is not None:
            assert item['eTag'] == etag
            if scenario == 'collision' and identifier == 'test_folder' and name == '002-Work':
                extra.append(dict(Name=name, Path=name, ID=library + '#other', IsDir=True, Size=-1))
                raise graph.Rejected(cloud_trash.CHANGED)
            patches.append((identifier, name))
            item.update(name=name, eTag=f'"updated_{len(patches)}"')
            if fixture['lose_reply']:
                fixture['lose_reply'] = False
                raise SafetyError(graph.UNCONFIRMED)
            if scenario == 'ack_then_read_failure' and len(patches) == 1:
                fixture['forget_read'] = True
            return dict(id=identifier, name=name)
        return deepcopy(item)

    monkeypatch.setattr(graph, 'request', api)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', list_provider)
    remote = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path) == directory or remote(path))
    pane.navigate(directory, reconnect=False)
    wait(app, lambda: {entry.name for entry in pane.model.entries} == {'Report.txt', 'Work'})
    if scenario.startswith('single'):
        name = 'Neu [C].txt'
        blocker = None
        if scenario == 'single_stale':
            objects['test_file']['size'] = 5
        elif scenario == 'single_collision':
            extra.append(dict(Name=name, Path=name, ID=library + '#other', IsDir=False, Size=6))
        elif scenario == 'single_lost_reply':
            fixture['lose_reply'] = True
        elif scenario == 'single_waiting':
            blocker = window.engine.transfers.create([directory / 'Report.txt'], window.panes[1].directory, 'keep')
            blocker['status'] = 'paused'
            window.engine.transfers.save(blocker)
            window.transfers.add(blocker)
        result = f2_rename(window, pane, app, monkeypatch, 'Report.txt', name, wait_for_result=blocker is None)
        rename_result = 0
        if blocker is not None:
            assert result.count() == 0 and not patches and len(window.operation_queue) == 1
            window.transfers.cancel_one(blocker['id'])
            wait(app, lambda: result.count() == 2 and not pane.loading_bar.isVisible())
            assert not window.engine.transfers.jobs() and not window.operation_queue
            rename_result = 1
        if scenario in ('single_stale', 'single_collision'):
            assert result.at(rename_result)[0] is not None and not patches and not window.engine.history
            assert objects['test_file']['name'] == 'Report.txt'
            return
        assert (result.at(rename_result)[0] is not None) == (scenario == 'single_lost_reply')
        assert patches == [('test_file', name)] and objects['test_folder']['name'] == 'Work'
        assert {item.name for item in pane.model.entries} == {name, 'Work'} and not root.exists()
        assert window.engine.history[0]['label'] == 'rename'
        window.actions['undo'].trigger()
        wait(app, lambda: result.count() == rename_result + 2 and not pane.loading_bar.isVisible())
        assert result.at(rename_result + 1)[0] is None and not window.engine.history
        assert {item.name for item in pane.model.entries} == {'Report.txt', 'Work'}
        assert objects['test_file']['cTag'] == '"file_data"'
        return
    pane.table.selectAll()
    window.show_tools('rename')
    dialog = window.tools_dialog
    dialog.pattern.setText('[C]-[N][E]')
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending)
    assert dialog.apply_button.isEnabled(), dialog.status.text()
    assert dialog.results.index(0, 0).data(Qt.AccessibleTextRole) == 'Report.txt → 001-Report.txt\nOneDrive Team:/Week'
    assert dialog.results.index(1, 0).data() == 'Work → 002-Work'
    assert not patches and not root.exists()

    if scenario == 'stale_version':
        objects['test_folder']['eTag'] = '"folder_revised"'
    elif scenario == 'changed_account':
        account[0] = 'replacement_account'
    elif scenario == 'new_collision':
        extra.append(dict(Name='002-Work', Path='002-Work', ID=library + '#other', IsDir=True, Size=-1))
    elif scenario == 'cancelled':
        publish = graph.publish
        def stop_after_first(engine, *args):
            publish(engine, *args)
            engine.cancel.set()
        monkeypatch.setattr(graph, 'publish', stop_after_first)
    elif scenario == 'lost_reply':
        fixture['lose_reply'] = True
    else:
        write_token('fake_refreshed_token')

    result = QSignalSpy(window.operation_finished)
    dialog.apply_button.click()
    wait(app, lambda: result.count() == 1 and not pane.loading_bar.isVisible())
    assert {entry.name for entry in pane.model.entries} == {row['Name'] for row in rows_here()}
    if scenario in ('stale_version', 'changed_account', 'new_collision'):
        assert cloud_trash.CHANGED in str(result.at(0)[0]) and not patches and not window.engine.history
        return
    [operation] = window.engine.history
    assert len(operation['records']) == len(patches)
    assert 'fake_original_token' not in window.engine.history_file.read_text()
    assert 'fake_refreshed_token' not in window.engine.history_file.read_text()
    assert objects['test_file']['name'] == '001-Report.txt'
    if scenario in ('cancelled', 'collision', 'lost_reply', 'ack_then_read_failure'):
        assert result.at(0)[0] is not None and objects['test_folder']['name'] == 'Work'
    else:
        assert result.at(0)[0] is None and objects['test_folder']['name'] == '002-Work'

    if scenario == 'changed_before_undo':
        objects['test_folder']['eTag'] = '"folder_edited_after_rename"'
        window.actions['undo'].trigger()
        wait(app, lambda: result.count() == 2)
        assert cloud_trash.CHANGED in str(result.at(1)[0]) and len(patches) == 2 and len(window.engine.history) == 1
        return
    if scenario == 'lost_undo':
        fixture['lose_reply'] = True
        window.actions['undo'].trigger()
        wait(app, lambda: result.count() == 2)
        assert graph.UNCONFIRMED in str(result.at(1)[0]) and len(window.engine.history) == 1
    expected_signals = result.count() + 1
    window.actions['undo'].trigger()
    wait(app, lambda: result.count() == expected_signals and not pane.loading_bar.isVisible())
    assert result.at(expected_signals - 1)[0] is None and not window.engine.history
    assert {entry.name for entry in pane.model.entries} == {'Report.txt', 'Work', *[row['Name'] for row in extra]}
    assert objects['test_file']['cTag'] == '"file_data"' and not root.exists()


@pytest.mark.parametrize('scenario', ['success', 'changed_file', 'changed_descendant', 'collision', 'case_only',
                                      'case_cancelled', 'case_lost_reply', 'undo_changed', 'unconfirmed', 'reserved_name',
                                      'single'])
def test_dropbox_multi_rename_in_dialog_and_history(window, app, monkeypatch, scenario):
    from copy import deepcopy
    from opencommander import cloud_trash, dropbox_batch_rename as dropbox, online_ui, ui
    from opencommander.operations import FileEngine, SafetyError

    pane = window.active
    profile = dict(id='oc_dropbox', kind='dropbox', name='Dropbox Team', remote_directory='Team')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    directory = root / 'Week'
    window.online_profiles = [profile]
    config = online_ui.private_config(window.state_dir)
    override = '' if scenario == 'case_only' else 'root_namespace = 42\n'

    def write_token(token):
        config.write_text('[oc_dropbox]\ntype = dropbox\n' + override + 'token = {"access_token":"' + token + '"}\n')

    write_token('fake_saved_token')
    date = '2026-12-12T10:20:00Z'
    folder = {'.tag': 'folder', 'id': 'id:work', 'name': 'Work', 'path_lower': '/team/week/work'}
    document = {'.tag': 'file', 'id': 'id:report', 'name': 'Report.txt', 'path_lower': '/team/week/report.txt',
                'size': 4, 'content_hash': 'a' * 64, 'rev': 'before', 'client_modified': date}
    week = {'.tag': 'folder', 'id': 'id:week', 'name': 'Week', 'path_lower': '/team/week'}
    nested = dict(document, id='id:nested', name='Note.txt', content_hash='b' * 64)
    objects = {item['id']: item for item in (document, folder, week)}
    requests, extra = [], []

    def rows_here():
        return [dict(Name=item['name'], Path=item['name'], ID=item['id'], IsDir=item['.tag'] == 'folder',
                     Size=item.get('size', -1), ModTime=date, Hashes={'DropboxHash': item.get('content_hash', '')})
                for item in (document, folder)] + extra

    def list_provider(command, *_args, **_kw):
        if command[-1] == 'oc_dropbox:Team':
            return [dict(Name='Week', Path='Week', ID=week['id'], IsDir=True, Size=-1)]
        assert command[-1] == 'oc_dropbox:Team/Week'
        return rows_here()

    def api(token, route, data, path_root):
        assert token in ('fake_saved_token', 'fake_new_token')
        if route == 'users/get_current_account':
            assert data is None and path_root is None
            return {'account_id': 'dbid:fixture', 'root_info': {'home_namespace_id': '99', 'root_namespace_id': '42'}}
        assert path_root == ({'.tag': 'namespace_id', 'namespace_id': '42'} if override else None)
        if route == 'files/get_metadata':
            key = week['id'] if data['path'] == '/Team/Week' else data['path']
            return deepcopy(objects[key])
        if route == 'files/list_folder':
            assert data == dict(path=folder['id'], recursive=True, limit=500)
            return {'entries': [deepcopy(folder),
                                dict(week, id='id:empty', name='Empty', path_lower=folder['path_lower'] + '/empty')],
                    'has_more': True, 'cursor': 'folder-page-2'}
        if route == 'files/list_folder/continue':
            assert data == {'cursor': 'folder-page-2'}
            return {'entries': [dict(nested, path_lower=folder['path_lower'] + '/empty/note.txt')], 'has_more': False}
        assert route == 'files/move_v2' and data['autorename'] is False and data['allow_ownership_transfer'] is False
        item = objects[data['from_path']]
        parent, name = data['to_path'].rsplit('/', 1)
        assert parent == week['id'] and item['name'].casefold() != name.casefold()
        if scenario == 'collision' and name == '002-Work':
            extra.append(dict(Name=name, Path=name, ID='id:other', IsDir=True, Size=-1))
            raise dropbox.Rejected(cloud_trash.CHANGED)
        requests.append((item['id'], name))
        if scenario == 'unconfirmed':
            raise SafetyError(dropbox.UNCONFIRMED)
        item.update(name=name, path_lower=week['path_lower'] + '/' + name.lower())
        if item['.tag'] == 'file':
            item['rev'] = 'moved-' + str(len(requests))
        if len(requests) == 1:
            if scenario == 'case_cancelled':
                window.transfers.generic_engine.cancel.set()
            elif scenario == 'case_lost_reply':
                raise SafetyError(dropbox.UNCONFIRMED)
        return {'metadata': deepcopy(item)}

    monkeypatch.setattr(dropbox, 'request', api)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', list_provider)
    remote = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path) == directory or remote(path))
    pane.navigate(directory, reconnect=False)
    wait(app, lambda: {entry.name for entry in pane.model.entries} == {'Report.txt', 'Work'})
    if scenario == 'single':
        result = f2_rename(window, pane, app, monkeypatch, 'Report.txt', 'report.txt')
        if error := result.at(0)[0]:
            raise error
        assert len(requests) == 2 and requests[0][1].startswith('.OpenCommander-Rename-')
        assert {item.name for item in pane.model.entries} == {'report.txt', 'Work'} and not root.exists()
        assert window.engine.history[0]['label'] == 'rename'
        window.actions['undo'].trigger()
        wait(app, lambda: result.count() == 2 and not pane.loading_bar.isVisible())
        assert result.at(1)[0] is None and not window.engine.history
        assert {item.name for item in pane.model.entries} == {'Report.txt', 'Work'}
        assert document['content_hash'] == 'a' * 64
        return
    if scenario == 'reserved_name':
        pane.table.selectRow(0)
    else:
        pane.table.selectAll()
    window.show_tools('rename')
    dialog = window.tools_dialog
    case_only = scenario.startswith('case_')
    if case_only:
        dialog.find.setText('Report')
        dialog.replacement.setText('report')
    elif scenario == 'reserved_name':
        dialog.pattern.setText('.DS_Store')
    else:
        dialog.pattern.setText('[C]-[N][E]')
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending)
    if scenario == 'reserved_name':
        assert not dialog.apply_button.isEnabled() and 'reserviert' in dialog.status.text() and not requests
        return
    assert dialog.apply_button.isEnabled(), dialog.status.text()
    expected = 'report.txt' if case_only else '001-Report.txt'
    assert dialog.results.index(0, 0).data(Qt.AccessibleTextRole) == f'Report.txt → {expected}\nDropbox Team:/Week'
    assert not requests and not root.exists()
    if scenario == 'changed_file':
        document['rev'] = 'edited'
    elif scenario == 'changed_descendant':
        nested['content_hash'] = 'd' * 64
    else:
        write_token('fake_new_token')

    result = QSignalSpy(window.operation_finished)
    dialog.apply_button.click()
    wait(app, lambda: result.count() == 1 and not pane.loading_bar.isVisible())
    assert {entry.name for entry in pane.model.entries} == {row['Name'] for row in rows_here() if not row['Name'].startswith('.')}
    if scenario in ('changed_file', 'changed_descendant'):
        assert cloud_trash.CHANGED in str(result.at(0)[0]) and not requests and not window.engine.history
        return
    [operation] = window.engine.history
    saved = window.engine.history_file.read_text()
    assert all(token not in saved for token in ('fake_saved_token', 'fake_new_token'))
    if case_only:
        assert requests[0][1].startswith('.OpenCommander-Rename-')
    if scenario in ('collision', 'case_cancelled', 'case_lost_reply', 'unconfirmed'):
        assert result.at(0)[0] is not None and len(operation['records']) == 1
    else:
        assert result.at(0)[0] is None and document['name'] == expected
    if scenario == 'undo_changed':
        nested['content_hash'] = 'e' * 64
    if scenario == 'case_lost_reply':
        window.engine = FileEngine(window.state_dir)
        assert window.engine.history[0]['records'][0]['dropbox_rename']['pending'] == requests[0][1]
        window.reload_history()

    window.actions['undo'].trigger()
    wait(app, lambda: result.count() == 2 and not pane.loading_bar.isVisible())
    if scenario in ('undo_changed', 'unconfirmed'):
        assert result.at(1)[0] is not None and len(window.engine.history) == 1
        assert len(requests) == (2 if scenario == 'undo_changed' else 1)
        return
    assert result.at(1)[0] is None and not window.engine.history
    assert {entry.name for entry in pane.model.entries} == {'Report.txt', 'Work', *[row['Name'] for row in extra]}
    assert document['content_hash'] == 'a' * 64 and not root.exists()


@pytest.mark.parametrize('scenario', ['success', 'collision', 'changed_descendant', 'changed_account',
                                      'case_lost_reply', 'mixed_file_selection', 'changed_before_undo', 'single', 'single_stale_read'])
@pytest.mark.parametrize('root_id', ['d9', '9'])
def test_pcloud_folder_batch_rename_and_history(window, app, monkeypatch, scenario, root_id):
    from copy import deepcopy
    from opencommander import cloud_trash, online_ui, pcloud_batch_rename as pcloud, ui
    from opencommander.operations import FileEngine, SafetyError

    pane = window.active
    profile = dict(id='oc_pcloud', kind='pcloud', name='pCloud EU', remote_directory='Team')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    directory = root / 'Week'
    window.online_profiles = [profile]
    config = online_ui.private_config(window.state_dir)

    def write_token(token):
        config.write_text(f'[oc_pcloud]\ntype = pcloud\nhostname = eapi.pcloud.com\nroot_folder_id = {root_id}\n'
                          'token = {"access_token":"' + token + '"}\n')

    write_token('fixture_original_bearer')
    parent, account = 21, [42]
    folders = {identifier: dict(id='d' + str(identifier), folderid=identifier, parentfolderid=above,
                                name=name, isfolder=True)
               for identifier, above, name in ((9, 0, 'Start'), (20, 9, 'Team'), (parent, 20, 'Week'),
                                                (30, parent, 'Archive'), (31, parent, 'Work'), (32, 31, 'Nested'))}
    nested = dict(id='f101', fileid=101, parentfolderid=32, name='Contents.txt', isfolder=False,
                  size=5, hash=2**63 + 7, modified='Sat, 12 Dec 2026 10:20:00 +0000')
    top = dict(id='f102', fileid=102, parentfolderid=parent, name='Keep.txt', isfolder=False,
               size=4, hash=6, modified=nested['modified'])
    moves = []
    stale_recursive_names = {}
    retry_delays = []

    monkeypatch.setattr(pcloud, 'sleep', retry_delays.append)

    def api_folder(identifier, recursive):
        children = [item['folderid'] for item in folders.values() if item['parentfolderid'] == identifier]
        contents = [api_folder(child, True) if recursive else folders[child] for child in children]
        contents.extend(item for item in (top, nested) if item['parentfolderid'] == identifier)
        return dict(folders[identifier], contents=contents)

    def display_rows(identifier):
        return [dict(Name=row['name'], Path=row['name'], ID=row['id'], IsDir=row['isfolder'], Size=row.get('size', -1))
                for row in api_folder(identifier, False)['contents']]

    def query(command, *_args, **_kwargs):
        if command[-1] == 'oc_pcloud:Team':
            return display_rows(20)
        assert command[-1] == 'oc_pcloud:Team/Week'
        return display_rows(parent)

    def api(host, token, route, **parameters):
        assert host == 'eapi.pcloud.com' and token in ('fixture_original_bearer', 'fixture_new_bearer')
        if route == 'userinfo':
            return dict(result=0, userid=account[0])
        identifier = parameters['folderid']
        if route == 'listfolder':
            recursive = parameters.get('recursive') == 1
            metadata = deepcopy(api_folder(identifier, recursive))
            if recursive and identifier in stale_recursive_names:
                metadata['name'] = stale_recursive_names.pop(identifier)
            return dict(result=0, metadata=metadata)
        assert route == 'renamefolder' and parameters['tofolderid'] == parent
        name = parameters['toname']
        if scenario == 'collision' and name == '002-Work':
            folders[100] = dict(id='d100', folderid=100, parentfolderid=parent, name=name, isfolder=True)
        if any(row['name'].casefold() == name.casefold() for row in api_folder(parent, False)['contents']):
            raise pcloud.Rejected(cloud_trash.CHANGED)
        moves.append((identifier, name))
        if scenario == 'single_stale_read':
            stale_recursive_names[identifier] = folders[identifier]['name']
        folders[identifier]['name'] = name
        if scenario == 'case_lost_reply' and len(moves) == 1:
            raise SafetyError(pcloud.UNCONFIRMED)
        return dict(result=0, metadata=deepcopy(folders[identifier]))

    monkeypatch.setattr(pcloud, 'request', api)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    remote = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path) == directory or remote(path))
    pane.navigate(directory, reconnect=False)
    original = {'Archive', 'Work', 'Keep.txt'}
    wait(app, lambda: {entry.name for entry in pane.model.entries} == original)
    if scenario in ('single','single_stale_read'):
        result = f2_rename(window, pane, app, monkeypatch, 'Work', 'Archiv [C]')
        if error := result.at(0)[0]:
            raise error
        assert moves == [(31, 'Archiv [C]')] and not root.exists()
        assert {item.name for item in pane.model.entries} == {'Archive', 'Archiv [C]', 'Keep.txt'}
        assert window.engine.history[0]['label'] == 'rename'
        window.actions['undo'].trigger()
        wait(app, lambda: result.count() == 2 and not pane.loading_bar.isVisible())
        assert result.at(1)[0] is None and not window.engine.history
        assert {item.name for item in pane.model.entries} == original
        assert nested['parentfolderid'] == 32 and nested['hash'] == 2**63 + 7
        assert moves == [(31, 'Archiv [C]'), (31, 'Work')]
        assert len(retry_delays) == (2 if scenario == 'single_stale_read' else 0)
        return
    for index in range(pane.proxy.rowCount()):
        item = pane.proxy.index(index, 0)
        entry = pane.entry_at(item)
        if entry.directory or scenario == 'mixed_file_selection':
            pane.table.selectionModel().select(item, QItemSelectionModel.Select | QItemSelectionModel.Rows)
    window.show_tools('rename')
    dialog = window.tools_dialog
    if scenario == 'case_lost_reply':
        dialog.find.setText('Work')
        dialog.replacement.setText('work')
    else:
        dialog.pattern.setText('[C]-[N][E]')
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending)
    assert not moves and not root.exists()
    if scenario == 'mixed_file_selection':
        assert not dialog.apply_button.isEnabled() and dialog.status.text() == pcloud.FILES_UNSUPPORTED
        assert not window.engine.history and top['name'] == 'Keep.txt'
        return
    assert dialog.apply_button.isEnabled(), dialog.status.text()
    expected = 'Work → work' if scenario == 'case_lost_reply' else 'Archive → 001-Archive'
    assert dialog.results.index(0, 0).data(Qt.AccessibleTextRole) == expected + '\npCloud EU:/Week'
    if scenario == 'changed_descendant':
        nested['hash'] += 1
    elif scenario == 'changed_account':
        account[0] += 1
    else:
        write_token('fixture_new_bearer')
    result = QSignalSpy(window.operation_finished)
    dialog.apply_button.click()
    wait(app, lambda: result.count() == 1 and not pane.loading_bar.isVisible())
    assert {entry.name for entry in pane.model.entries} == {row['Name'] for row in display_rows(parent) if not row['Name'].startswith('.')}
    if scenario in ('changed_descendant', 'changed_account'):
        assert cloud_trash.CHANGED in str(result.at(0)[0]) and not moves and not window.engine.history
        return
    [operation] = window.engine.history
    if scenario in ('collision', 'case_lost_reply'):
        assert result.at(0)[0] is not None and len(operation['records']) == 1
    else:
        assert result.at(0)[0] is None and len(operation['records']) == 2
    saved = window.engine.history_file.read_text()
    assert all(token not in saved for token in ('fixture_original_bearer', 'fixture_new_bearer'))
    if scenario == 'case_lost_reply':
        assert moves[0][1].startswith('.OpenCommander-Rename-')
        window.engine = FileEngine(window.state_dir)
        window.reload_history()
    if scenario == 'changed_before_undo':
        nested['hash'] += 1
    window.actions['undo'].trigger()
    wait(app, lambda: result.count() == 2 and not pane.loading_bar.isVisible())
    if scenario == 'changed_before_undo':
        assert cloud_trash.CHANGED in str(result.at(1)[0]) and len(moves) == 2 and window.engine.history
        return
    assert result.at(1)[0] is None and not window.engine.history
    assert {entry.name for entry in pane.model.entries} == original | ({'002-Work'} if scenario == 'collision' else set())
    assert nested['parentfolderid'] == 32 and nested['hash'] == 2**63 + 7


@pytest.mark.parametrize('scenario', ['success', 'stale_file', 'changed_descendant', 'changed_account', 'late_conflict',
                                      'late_etag', 'read_after_ack_failed', 'case_lost_reply', 'single'])
def test_icloud_batch_rename_with_versioned_items_and_history(window, app, monkeypatch, scenario):
    from copy import deepcopy
    from hashlib import sha256
    import unicodedata
    from opencommander import cloud_readback, cloud_trash, icloud_batch_rename as icloud, online_ui, ui
    from opencommander.operations import FileEngine, SafetyError

    pane = window.active
    profile = dict(id='oc_icloud', kind='iclouddrive', name='iCloud Drive', remote_directory='Team')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    directory = root / 'Week'
    window.online_profiles = [profile]
    config = online_ui.private_config(window.state_dir)

    def write_cookie(value):
        config.write_text('[oc_icloud]\ntype = iclouddrive\napple_id = fixture@example.invalid\n'
                          'password = synthetic\ntrust_token = synthetic\ncookies = X-APPLE-WEBAUTH-TOKEN=' + value + '\n')

    write_cookie('session_original_fixture')
    dsid, writes, failed_read = ['9123'], [], [False]
    date = '2026-12-12T10:20:00Z'
    host = 'p99-drivews.icloud.com'
    team, week = ('FOLDER::com.apple.CloudDocs::' + part for part in ('team', 'week'))
    work, report, child = ('FOLDER::com.apple.CloudDocs::work', 'FILE::com.apple.CloudDocs::report',
                           'FILE::com.apple.CloudDocs::note')

    def row(identity, parent, name, extension=''):
        return dict(drivewsid=identity, parentId=parent, name=name, extension=extension, type=identity.partition('::')[0],
                    etag='first-' + identity.rsplit('::', 1)[1], dateModified=date, size=3)

    items = {identity: row(identity, parent, name, ext) for identity, parent, name, ext in
             ((team, icloud.ROOT, 'Team', ''), (week, team, 'Week', ''), (work, week, 'Work', ''),
              (report, week, unicodedata.normalize('NFD', 'Prüfung'), 'txt'), (child, work, 'Note', 'txt'))}
    contents = {report: b'one', child: b'two'}

    def full_name(item):
        return item['name'] + ('.' + item['extension'] if item['extension'] else '')

    def provider_rows(parent):
        rows = []
        for item in items.values():
            if item['parentId'] == parent:
                name = full_name(item)
                folder = item['type'] == 'FOLDER'
                rows.append(dict(Name=name, Path=name, ID=item['drivewsid'] + ('#' + item['etag'] if folder else ''),
                                 IsDir=folder, Size=0 if folder else item['size'], ModTime=date))
        return rows

    def list_provider(command, *_args, **_kw):
        if command[-1] == 'oc_icloud:Team':
            return provider_rows(team)
        assert command[-1] == 'oc_icloud:Team/Week'
        return provider_rows(week)

    def api(endpoint, path, cookie, data=None):
        assert cookie in ('X-APPLE-WEBAUTH-TOKEN=session_original_fixture', 'X-APPLE-WEBAUTH-TOKEN=session_new_fixture')
        if path == icloud.VALIDATE:
            assert endpoint == icloud.SETUP and data is None
            return dict(dsInfo={'dsid': dsid[0]}, webservices={'drivews': {'url': 'https://' + host + ':443'}})
        assert endpoint == host
        if path == icloud.FOLDERS:
            if failed_read[0]:
                failed_read[0] = False
                raise icloud.Rejected(cloud_trash.CHANGED)
            [request] = data
            assert request['partialData'] is False and request['includeHierarchy'] is False
            parent = request['drivewsid']
            return [dict(drivewsid=parent, items=[deepcopy(entry) for entry in items.values() if entry['parentId'] == parent])]
        assert path == icloud.RENAME
        [request] = data['items']
        assert set(request) == {'drivewsid', 'etag', 'name'}
        identifier, name = request['drivewsid'], request['name']
        item = items[identifier]
        assert item['etag'] == request['etag'] and name == unicodedata.normalize('NFC', name)
        writes.append((identifier, name, request['etag']))
        if identifier == work and scenario in ('late_etag', 'late_conflict'):
            if scenario == 'late_etag':
                item['etag'] = 'changed-at-provider'
            return {'items': [{'status': 'ETAG_CONFLICT' if scenario == 'late_etag' else 'NAME_CONFLICT',
                               'drivewsid': identifier, 'etag': item['etag']}]}
        assert not any(entry['parentId'] == item['parentId'] and unicodedata.normalize('NFC', full_name(entry)).casefold() == name.casefold()
                       for entry in items.values())
        new_name, ext = os.path.splitext(unicodedata.normalize('NFD', name)) if item['type'] == 'FILE' else (name, '')
        item.update(name=new_name, extension=ext.removeprefix('.'), etag='updated-' + str(len(writes)))
        if len(writes) == 1:
            if scenario == 'case_lost_reply':
                raise SafetyError(icloud.UNCONFIRMED)
            if scenario == 'read_after_ack_failed':
                failed_read[0] = True
        return {'items': [{'drivewsid': identifier, 'status': 'OK'}]}

    def read(scope, relative, check, *, error):
        assert scope['remote'] == 'oc_icloud:Team'
        check()
        by_path = {}
        for identifier, content in contents.items():
            item = items[identifier]
            base = 'Week/' if item['parentId'] == week else 'Week/' + full_name(items[item['parentId']]) + '/'
            by_path[unicodedata.normalize('NFC', base + full_name(item))] = content
        return sha256(by_path[relative]).hexdigest()

    monkeypatch.setattr(icloud, 'request', api)
    monkeypatch.setattr(cloud_readback, 'read_sha256', read)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', list_provider)
    remote = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path) == directory or remote(path))
    pane.navigate(directory, reconnect=False)

    def visible():
        return {unicodedata.normalize('NFC', entry.name) for entry in pane.model.entries}

    original = {'Prüfung.txt', 'Work'}
    wait(app, lambda: visible() == original)
    if scenario == 'single':
        name = 'Neu [C] – Zürich.txt'
        result = f2_rename(window, pane, app, monkeypatch, full_name(items[report]), name)
        if error := result.at(0)[0]:
            raise error
        assert [(identifier, target) for identifier, target, _ in writes] == [(report, name)]
        assert visible() == {name, 'Work'} and not root.exists()
        assert window.engine.history[0]['label'] == 'rename'
        window.actions['undo'].trigger()
        wait(app, lambda: result.count() == 2 and not pane.loading_bar.isVisible())
        assert result.at(1)[0] is None and not window.engine.history and visible() == original
        assert contents == {report: b'one', child: b'two'}
        return
    pane.table.selectAll()
    window.show_tools('rename')
    dialog = window.tools_dialog
    if scenario == 'case_lost_reply':
        dialog.find.setText(unicodedata.normalize('NFD', 'Prüfung'))
        dialog.replacement.setText('prüfung')
    else:
        dialog.pattern.setText('[C]-[N][E]')
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending)
    assert dialog.apply_button.isEnabled(), dialog.status.text()
    assert dialog.results.index(0, 0).data(Qt.AccessibleTextRole).endswith('iCloud Drive:/Week')
    assert not writes and not root.exists()
    if scenario == 'stale_file':
        items[report]['etag'] = 'new-editor-etag'
    elif scenario == 'changed_descendant':
        items[child]['etag'], contents[child] = 'child-edited', b'new'
    elif scenario == 'changed_account':
        dsid[0] = '1000'
    else:
        write_cookie('session_new_fixture')

    result = QSignalSpy(window.operation_finished)
    dialog.apply_button.click()
    wait(app, lambda: result.count() == 1 and not pane.loading_bar.isVisible())
    if scenario in ('stale_file', 'changed_descendant', 'changed_account'):
        assert cloud_trash.CHANGED in str(result.at(0)[0]) and not writes and not window.engine.history
        return
    [operation] = window.engine.history
    assert 'session_new_fixture' not in window.engine.history_file.read_text()
    if scenario == 'success':
        assert result.at(0)[0] is None and visible() == {'001-Prüfung.txt', '002-Work'}
    else:
        assert result.at(0)[0] is not None and len(operation['records']) == 1
    if scenario in ('late_etag', 'late_conflict'):
        assert len(writes) == 2 and full_name(items[work]) == 'Work'
    if scenario == 'case_lost_reply':
        assert writes[0][1].startswith('.OpenCommander-Rename-')
        window.engine = FileEngine(window.state_dir)
        window.reload_history()
    window.actions['undo'].trigger()
    wait(app, lambda: result.count() == 2 and not pane.loading_bar.isVisible())
    assert result.at(1)[0] is None and not window.engine.history and visible() == original
    assert contents == {report: b'one', child: b'two'} and not root.exists()


@pytest.mark.parametrize('scenario', ['preview', 'zip', 'copy', 'replace', 'resume', 'changed_revision',
                                      'changed_content_same_revision', 'move',
                                      'bad_hash', 'redirect', 'size_limit', 'changed_during_export', 'clipboard', 'drag', 'folder_copy',
                                      'folder_zip', 'folder_move', 'rename_html', 'rename_markdown', 'rename_case',
                                      'rename_collision', 'rename_lost_reply', 'rename_changed_content',
                                      'rename_edit_before_undo', 'rename_batch', 'rename_delayed_listing',
                                      'rename_title_in_export', 'rename_lost_reply_with_title',
                                      'rename_delayed_html_heading', 'rename_delayed_markdown_heading',
                                      'rename_case_delayed_heading_stable_revision',
                                      'rename_case_delayed_stage_heading', 'rename_case_lost_undo_bridge_reply',
                                      'rename_case_edited_body_stable_revision',
                                      'rename_delayed_heading_and_body_edit'])
def test_dropbox_paper_export_from_the_file_list(window, app, monkeypatch, scenario):
    from io import BytesIO
    import json
    import zipfile
    from PySide6.QtWidgets import QTextEdit
    from opencommander import cloud_checksums, cloud_trash, dropbox_batch_rename, dropbox_exports, online_ui, ui
    from opencommander.filesystem import Entry
    from opencommander.operations import FileEngine, SafetyError

    pane, destination = window.panes
    profile = dict(id='oc_paper', kind='dropbox', name='Dropbox Test')
    window.online_profiles = [profile]
    root = online_ui.mount_path(window.state_dir, profile['id'])
    config = online_ui.private_config(window.state_dir)
    config.write_text('[oc_paper]\ntype = dropbox\ntoken = {"access_token": "fixture-access"}\n')
    folder = dict(Name='Folder', Path='Folder', ID='id:folder', IsDir=True, Size=-1)
    nested = scenario.startswith('folder_')
    if nested:
        (root / folder['Name']).mkdir(parents=True)
        monkeypatch.setattr(window, 'transfer_mount_profiles', lambda _: [])
    suffix = '.md' if scenario in ('rename_markdown', 'rename_delayed_markdown_heading') else '.html'
    selection = dict(Name='Notiz' + suffix, Path='Notiz' + suffix, IsDir=False, Size=-1, ID='id:paper',
                     ModTime='2026-12-12T12:00:00Z')
    metadata = {'.tag': 'file', 'id': selection['ID'], 'name': 'Notiz.paper',
                'path_lower': ('/folder' if nested else '') + '/notiz.paper',
                'is_downloadable': False, 'export_info': {'export_as': 'html', 'export_options': ['markdown']},
                'rev': 'original', 'client_modified': selection['ModTime'], 'size': 0}
    contents = b'<p>Dropbox Paper fixture</p>'
    requests = []
    native_moves = []
    stale_listing = scenario == 'rename_delayed_listing'
    lost_undo_bridge = scenario == 'rename_case_lost_undo_bridge_reply'
    stable_revision = lost_undo_bridge or scenario in ('rename_case_delayed_heading_stable_revision',
                                                        'rename_case_edited_body_stable_revision')
    delayed_stage = scenario == 'rename_case_delayed_stage_heading'
    case_only = scenario == 'rename_case' or stable_revision or delayed_stage
    delayed_heading = stable_revision or delayed_stage or scenario in (
        'rename_delayed_html_heading', 'rename_delayed_markdown_heading', 'rename_delayed_heading_and_body_edit')
    paper_heading = 'Notiz'
    stage_export_read = False
    stage_exports = {}

    def display_name():
        return metadata['name'].removesuffix('.paper') + suffix

    def rendered_export():
        if delayed_heading:
            name = paper_heading.encode()
            if suffix == '.md':
                return b'# ' + name + b'\n' + contents
            return (b'<div dir="auto" style="font-weight: 400; font-size: 40px; line-height: 48px;"'
                    b' class="ace-line "><span>' + name + b'</span></div>' + contents)
        if scenario in ('rename_title_in_export', 'rename_lost_reply_with_title'):
            return b'<title>' + metadata['name'].removesuffix('.paper').encode() + b'</title>' + contents
        return contents

    def request(token, route, data, namespace=None):
        nonlocal contents, paper_heading, stage_export_read
        assert token == 'fixture-access' and namespace is None
        if route == 'users/get_current_account':
            return dict(account_id='dbid:fixture', root_info={'home_namespace_id': '123'})
        if route == 'files/move_v2':
            assert data['from_path'] == metadata['id'] and not data['autorename'] and not data['allow_ownership_transfer']
            name = data['to_path'].removeprefix('/')
            assert name.endswith('.paper') and '/' not in name
            native_moves.append(name)
            metadata.update(name=name, path_lower='/' + name.lower(), rev='renamed-' + str(len(native_moves)))
            response = dict(metadata=dict(metadata))
            if len(native_moves) == 1:
                if scenario in ('rename_lost_reply', 'rename_lost_reply_with_title'):
                    raise SafetyError(dropbox_batch_rename.UNCONFIRMED)
                if scenario == 'rename_changed_content':
                    contents = b'<p>Edited by another client</p>'
                    metadata['rev'] = 'edited'
            if lost_undo_bridge and len(native_moves) == 3:
                raise SafetyError(dropbox_batch_rename.UNCONFIRMED)
            return response
        assert route == 'files/get_metadata'
        if nested and data == {'path': '/Folder'}:
            return {'.tag': 'folder', 'id': folder['ID'], 'name': 'Folder', 'path_lower': '/folder'}
        assert data == {'path': selection['ID']}
        if delayed_stage and stage_export_read:
            stage_export_read = False
            heading = metadata['name'].removesuffix('.paper')
            if paper_heading != heading:
                paper_heading = heading
                metadata.update(rev=metadata['rev'] + '-heading', client_modified='2026-12-12T12:00:08Z')
        return dict(metadata)

    class Response(BytesIO):
        status = 302 if scenario == 'redirect' else 200

        def getheader(self, name, _default):
            assert name == 'Dropbox-API-Result' and self.status == 200
            if delayed_stage and len(native_moves) in (1, 3):
                step = len(native_moves)
                stage_exports[step] = stage_exports.get(step, 0) + 1
            file = {key: value for key, value in metadata.items() if key != '.tag'}
            if delayed_stage and len(native_moves) in (2, 4) and paper_heading != display_name().removesuffix(suffix):
                previous_name = native_moves[-2]
                file.update(name=previous_name, path_lower='/' + previous_name.lower(), rev='export-from-stage')
            exported = rendered_export()
            size = 2 * 1024 ** 3 + 1 if scenario == 'size_limit' else len(exported)
            checksum = cloud_checksums.new_digest('dropbox')
            checksum.update(exported)
            return json.dumps(dict(file_metadata=file, export_metadata=dict(name=display_name(), size=size,
                                   export_hash='0' * 64 if scenario == 'bad_hash' else checksum.hexdigest())))

        def read(self, size):
            nonlocal stage_export_read
            assert scenario != 'size_limit'
            result = super().read(size)
            if result and delayed_stage and stage_exports.get(len(native_moves)) == 2:
                stage_export_read = True
            if result and scenario == 'changed_during_export':
                metadata['rev'] = 'concurrent edit'
            return result

    class Connection:
        def __init__(self, host, *, timeout):
            assert host == 'content.dropboxapi.com' and timeout == 12

        def request(self, method, path, *, headers):
            assert (method, path) == ('POST', '/2/files/export')
            assert headers['Authorization'] == 'Bearer fixture-access'
            requests.append(json.loads(headers['Dropbox-API-Arg']))

        def getresponse(self):
            return Response(rendered_export())

        def close(self):
            pass

    def rows(command, *_args, **_kwargs):
        nonlocal stale_listing
        if command[-1] == 'oc_paper:':
            if nested:
                return [folder]
            if native_moves and stale_listing:
                stale_listing = False
                return [selection]
            rows = [dict(selection, Name=display_name(), Path=display_name())]
            if scenario == 'rename_collision':
                rows.append(dict(Name='Neu [C].html', Path='Neu [C].html', ID='id:other', IsDir=False, Size=12))
            return rows
        assert nested and command[-1] == 'oc_paper:Folder'
        return [selection]

    monkeypatch.setattr(dropbox_batch_rename, 'request', request)
    monkeypatch.setattr(dropbox_exports.http.client, 'HTTPSConnection', Connection)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', rows)
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *_args: pytest.fail('Paper export does not need a mount'))
    digest = cloud_trash.configuration_digest(config, 'oc_paper:', 'dropbox')
    listed = folder if nested else selection
    source = root / listed['Name']
    original = source / selection['Name'] if nested else source
    entry = Entry(source.name, source, nested, cloud_stamp=cloud_trash.selection_stamp(digest, listed))
    pane.model.replace([entry])
    pane.table.selectRow(0)
    window.activate(pane)
    output = destination.directory / source.name
    expected = [{'path': 'id:paper', 'export_format': 'markdown' if suffix == '.md' else 'html'}]

    if scenario.startswith('rename_'):
        remote_location = ui.remote_location
        monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path) == root or remote_location(path))
        pane.navigate(root, reconnect=False)
        wait(app, lambda: any(item.name == selection['Name'] for item in pane.model.entries))
        title = 'notiz' if case_only else 'Neu [C]'
        if scenario == 'rename_batch':
            pane.table.selectRow(0)
            window.show_tools('rename')
            dialog = window.tools_dialog
            dialog.pattern.setText('[C]-[N][E]')
            dialog.run_button.click()
            wait(app, lambda: not dialog.pending)
            assert dialog.apply_button.isEnabled(), dialog.status.text()
            title = '001-Notiz'
            assert dialog.results.index(0, 0).data() == 'Notiz.html → 001-Notiz.html'
            changes = QSignalSpy(window.operation_finished)
            dialog.apply_button.click()
            wait(app, lambda: changes.count() == 1 and not pane.loading_bar.isVisible())
        else:
            changes = f2_rename(window, pane, app, monkeypatch, selection['Name'], title, suggested_name='Notiz')
        if scenario == 'rename_collision':
            assert changes.at(0)[0] is not None and not native_moves and not window.engine.history
            assert metadata['name'] == 'Notiz.paper'
            return
        assert metadata['name'] == title + '.paper' and metadata['id'] == 'id:paper' and not root.exists()
        if case_only:
            assert len(native_moves) == 2 and native_moves[0].startswith('.OpenCommander-Rename-')
        else:
            assert native_moves == [title + '.paper']
        assert all(arguments == expected[0] for arguments in requests)
        lost_reply = scenario in ('rename_lost_reply', 'rename_lost_reply_with_title')
        assert len(requests) >= (1 if lost_reply else 2)
        operation, = window.engine.history
        assert operation['label'] == ('multi_rename' if scenario == 'rename_batch' else 'rename')
        record, = operation['records']
        assert Path(record['destination']).name == title + suffix
        if scenario == 'rename_changed_content' or lost_reply:
            assert changes.at(0)[0] is not None and record['dropbox_rename']['pending'] == title + '.paper'
            window.engine = FileEngine(window.state_dir)
            window.reload_history()
        else:
            assert changes.at(0)[0] is None and any(item.name == title + suffix for item in pane.model.entries)
            assert not stale_listing
        if scenario == 'rename_edit_before_undo':
            contents = b'<p>Edited after rename</p>'
            metadata['rev'] = 'editor-after'
        if delayed_heading:
            paper_heading = title
            if not stable_revision:
                metadata.update(rev='published-heading', client_modified='2026-12-12T12:00:09Z')
            if scenario in ('rename_delayed_heading_and_body_edit', 'rename_case_edited_body_stable_revision'):
                contents = b'<p>Edited after rename</p>'
            window.engine = FileEngine(window.state_dir)
            window.reload_history()
        window.actions['undo'].trigger()
        wait(app, lambda: changes.count() == 2 and not pane.loading_bar.isVisible())
        if scenario in ('rename_changed_content', 'rename_edit_before_undo', 'rename_lost_reply_with_title',
                        'rename_delayed_heading_and_body_edit', 'rename_case_edited_body_stable_revision'):
            assert changes.at(1)[0] is not None and window.engine.history and len(native_moves) == (2 if case_only else 1)
            assert metadata['name'] == title + '.paper'
            if scenario != 'rename_lost_reply_with_title':
                assert contents.startswith(b'<p>Edited')
        else:
            if lost_undo_bridge:
                assert changes.at(1)[0] is not None and len(native_moves) == 3
                window.engine = FileEngine(window.state_dir)
                recovered_record, = window.engine.history[0]['records']
                assert recovered_record['dropbox_rename']['pending'] == native_moves[-1]
                window.reload_history()
                window.actions['undo'].trigger()
                wait(app, lambda: changes.count() == 3 and not pane.loading_bar.isVisible())
            assert changes.at(changes.count() - 1)[0] is None and not window.engine.history
            if case_only:
                assert len(native_moves) == 4
                assert native_moves[2].startswith('.OpenCommander-Rename-')
                assert native_moves[2] != native_moves[0]
            assert metadata['name'] == 'Notiz.paper' and contents == b'<p>Dropbox Paper fixture</p>'
            assert any(item.name == selection['Name'] for item in pane.model.entries)
            assert len(requests) >= 2
        return

    if scenario == 'preview':
        window.preview_selected()
        field = window.preview_dialog.findChild(QTextEdit)
        wait(app, lambda: field.toPlainText() == contents.decode())
        assert requests == expected and not root.exists()
        window.preview_dialog.close()
        return
    if scenario == 'move':
        window.actions['move'].trigger()
        assert 'Dropbox-Export als Kopie' in window.status.text()
        assert not requests and not output.exists() and not window.engine.transfers.jobs()
        return
    if scenario == 'clipboard':
        window.copy_clipboard(False)
        clipboard = QApplication.clipboard()
        wait(app, lambda: clipboard.mimeData() is not None and clipboard.mimeData().hasUrls())
        [file] = [Path(url.toLocalFile()) for url in clipboard.mimeData().urls()]
        assert file.name == source.name and file.read_bytes() == contents and file != source
        assert requests == expected and not root.exists()
        return
    if scenario == 'drag':
        from PySide6.QtCore import QPoint
        from opencommander import ui

        offered = []

        class Drag:
            def __init__(self, _source): pass
            def setMimeData(self, mime): self.mime = mime
            def setPixmap(self, _pixmap): pass
            def setHotSpot(self, _point): pass
            def setDragCursor(self, _pixmap, _action): pass
            def deleteLater(self): pass

            def exec(self, action, default):
                assert default == Qt.CopyAction
                assert action == Qt.CopyAction
                [url] = self.mime.urls()
                file = Path(url.toLocalFile())
                assert file.name == source.name and file.read_bytes() == contents and file != source
                offered.append(file)
                return Qt.CopyAction

        monkeypatch.setattr(ui, 'QDrag', Drag)
        viewport, drag = begin_file_drag(window, app)
        try:
            move_file_drag(viewport, window.mapToGlobal(QPoint(window.width() + 20, 200)), app)
            wait(app, lambda: drag.finished)
            assert len(offered) == 1 and requests == expected and not root.exists()
        finally:
            QTest.mouseRelease(viewport, Qt.LeftButton)
        return

    changes = QSignalSpy(window.operation_finished)
    if scenario in ('zip', 'folder_zip'):
        output = destination.directory / 'Paper.zip'
        window.prepare_zip([entry], output)
    else:
        if scenario == 'replace':
            output.write_bytes(b'previous export')
            monkeypatch.setattr(window, 'transfer_conflict_choice', lambda *_args: 'replace')
        if scenario in ('resume', 'changed_revision', 'changed_content_same_revision'):
            report = FileEngine.report_transfer
            paused = []

            def pause_at_publication(engine, phase, name=''):
                report(engine, phase, name)
                if phase == 'publishing' and not paused:
                    paused.append(True)
                    engine.pause.set()
                    engine.cancel.set()
                    engine.check_cancel()

            monkeypatch.setattr(FileEngine, 'report_transfer', pause_at_publication)
        window.actions['move' if scenario == 'folder_move' else 'copy'].trigger()
    wait(app, lambda: changes.count() == 1)
    assert not original.exists() and metadata['is_downloadable'] is False
    if scenario == 'folder_move':
        assert dropbox_exports.COPY_REQUIRED == str(changes.at(0)[0]) and not requests and not output.exists()
        return
    assert requests == expected
    signal_index = 0
    if scenario in ('resume', 'changed_revision', 'changed_content_same_revision'):
        job, = window.engine.transfers.jobs()
        assert job['status'] == 'paused' and not output.exists()
        [proof] = job['dropbox_exports'].values()
        assert proof['size'] == len(contents) and proof['revision'] == 'original'
        if scenario == 'changed_revision':
            metadata['rev'] = 'edited-with-same-display-time'
        if scenario == 'changed_content_same_revision':
            contents = b'<p>Dropbox published a new Paper export with the same file revision</p>'
        window.engine = FileEngine(window.state_dir)
        window.run_operation(None, transfer_id=job['id'])
        wait(app, lambda: changes.count() == 2)
        signal_index += 1

    if scenario in ('changed_revision', 'changed_content_same_revision', 'bad_hash', 'redirect',
                    'size_limit', 'changed_during_export'):
        assert changes.at(signal_index)[0] is not None and not output.exists()
        if scenario == 'size_limit':
            assert str(changes.at(signal_index)[0]) == dropbox_exports.TOO_LARGE
        assert all(not operation['records'] for operation in window.engine.history)
        assert requests == (expected * 2 if scenario == 'changed_content_same_revision' else expected)
        return
    assert changes.at(signal_index)[0] is None and not window.engine.transfers.jobs()
    if scenario in ('zip', 'folder_zip'):
        member = f'{source.name}/{selection["Name"]}' if nested else source.name
        with zipfile.ZipFile(output) as archive:
            assert archive.read(member) == contents
    elif nested:
        assert (output / selection['Name']).read_bytes() == contents
    else:
        assert output.read_bytes() == contents
    window.actions['undo'].trigger()
    wait(app, lambda: changes.count() == signal_index + 2)
    assert changes.at(signal_index + 1)[0] is None and not original.exists()
    if scenario == 'replace':
        assert output.read_bytes() == b'previous export'
    else:
        assert not output.exists()
    assert requests == (expected * 2 if scenario == 'resume' else expected) and metadata['rev'] == 'original'


def test_search_uses_lazy_rows_and_clears_results_when_the_query_changes(window, app, monkeypatch):
    from opencommander import commander_tools
    from opencommander.filesystem import Entry
    from opencommander.tools_ui import ToolResults

    directory = window.active.directory
    entries = [Entry(f'Bericht {index}.txt', directory / f'Bericht {index}.txt', False) for index in range(2500)]
    monkeypatch.setattr(commander_tools, 'search', lambda *args: (entries, []))
    queried = set()
    original = ToolResults.data
    def data(model, index, role=Qt.DisplayRole):
        if role == Qt.DisplayRole and index.isValid():
            queried.add(index.row())
        return original(model, index, role)
    monkeypatch.setattr(ToolResults, 'data', data)
    window.show_tools('search')
    dialog = window.tools_dialog
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending)
    assert dialog.results.rows is entries and dialog.results.rowCount() == 2500
    assert len(queried) < 100
    last = dialog.results.index(2499, 0)
    assert last.data() == 'Bericht 2499.txt'
    assert last.data(Qt.AccessibleTextRole).splitlines()[-1] == str(entries[-1].path)
    dialog.query.setText('anders')
    assert dialog.results.rowCount() == 0 and not dialog.items.currentIndex().isValid()
    dialog.close()


@pytest.mark.parametrize('scenario', ['cloud_local', 'cloud_peer', 'changed', 'replaced_empty', 'replaced_local', 'cancelled', 'unreadable'])
def test_direct_cloud_compare_reads_provider_contents_and_verifies_snapshot(window, app, monkeypatch, scenario):
    from hashlib import sha256
    from threading import Event
    from opencommander import cloud_readback, cloud_trash, google_documents, online_ui
    from opencommander.cloud_listing import CloudError

    left, right = window.panes
    kind = 'drive' if scenario == 'cloud_peer' else 'onedrive'
    profile = dict(id='oc_compare', kind=kind, name='Linke Cloud', remote_directory='Work')
    left_root = online_ui.mount_path(window.state_dir, profile['id'])
    left.directory = left_root / 'Empty' if scenario == 'replaced_empty' else left_root
    window.online_profiles = [profile]
    config = online_ui.private_config(window.state_dir)
    config.write_text(f'[oc_compare]\ntype = {kind}\n')
    nested = dict(Name='Nested', Path='Nested', ID='directory', IsDir=True, Size=-1)
    same = dict(Name='Equal.txt', Path='Nested/Equal.txt', ID='same', IsDir=False, Size=3,
                Hashes={'SHA-256': sha256(b'one').hexdigest()})
    different = dict(Name='Different.txt', Path='Nested/Different.txt', ID='different', IsDir=False, Size=3)
    left_only = dict(Name='Left.txt', Path='Left.txt', ID='left', IsDir=False, Size=3)
    tree = [nested, same, different, left_only]
    expected = {'Left.txt': 'left', 'Nested/Equal.txt': 'equal', 'Nested/Different.txt': 'different'}
    prior_right = right.directory
    hashed, exports, queries = [], [], []
    read_started = Event()
    right_root = None
    if scenario == 'cloud_peer':
        peer = dict(id='oc_peer', kind='dropbox', name='Rechte Cloud')
        right_root = online_ui.mount_path(window.state_dir, peer['id'])
        right.directory = right_root
        window.online_profiles.append(peer)
        with config.open('a') as stream:
            stream.write('[oc_peer]\ntype = dropbox\n')
        native = dict(Name='Plan.docx', Path='Nested/Plan.docx', ID='native', IsDir=False, Size=-1)
        tree.append(native)
        peer_tree = [nested, same, dict(different, Hashes={'SHA-256': sha256(b'xyz').hexdigest()}),
                     dict(native, ID='regular', Size=3, Hashes={'SHA-256': sha256(b'doc').hexdigest()})]
        expected['Nested/Plan.docx'] = 'equal'
    else:
        (prior_right / 'Nested').mkdir()
        (prior_right / 'Nested' / 'Equal.txt').write_bytes(b'one')
        (prior_right / 'Nested' / 'Different.txt').write_bytes(b'xyz')
        (prior_right / 'Right.txt').write_bytes(b'two')
        expected['Right.txt'] = 'right'

    def query(command, *_args, **_kwargs):
        remote = command[-1]
        queries.append(remote)
        if scenario == 'replaced_empty':
            if remote == 'oc_compare:Work/Empty':
                assert '--recursive' in command
                return []
            assert remote == 'oc_compare:Work' and '--recursive' not in command
            folder_id = 'original' if queries.count(remote) <= 2 else 'replacement'
            return [dict(Name='Empty', Path='Empty', ID=folder_id, IsDir=True, Size=-1)]
        assert '--recursive' in command
        if remote == 'oc_compare:Work':
            return list(tree)
        assert scenario == 'cloud_peer' and remote == 'oc_peer:'
        return list(peer_tree)

    def hash_remote(scope, relative, check, *, error):
        hashed.append((scope['remote'], relative))
        assert (scope['remote'], relative) == ('oc_compare:Work', 'Nested/Different.txt')
        read_started.set()
        if scenario == 'cancelled':
            deadline = time.monotonic() + 4
            while time.monotonic() < deadline:
                check()
                time.sleep(.01)
            pytest.fail('Provider read was not cancelled')
        if scenario == 'changed':
            different['ID'] = 'replacement'
        if scenario == 'replaced_local':
            previous = prior_right / 'Nested'
            previous.rename(prior_right / 'Retained')
            previous.mkdir()
            (previous / 'Different.txt').write_bytes(b'xyz')
        if scenario == 'unreadable':
            raise CloudError('provider fixture unreadable')
        return sha256(b'abc').hexdigest()

    def export(selection, target, cancel, check):
        assert selection['remote'] == 'oc_compare:Work' and selection['relative'] == 'Nested/Plan.docx'
        assert selection['stamp'][1] == 'native'
        exports.append(target)
        target.write_bytes(b'doc')
        return google_documents.snapshot(target)

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    monkeypatch.setattr(cloud_readback, 'read_sha256', hash_remote)
    monkeypatch.setattr(google_documents, 'export', export)
    window.activate(left)
    window.show_tools('compare')
    dialog = window.tools_dialog
    dialog.run_button.click()
    if scenario == 'cancelled':
        wait(app, read_started.is_set)
        dialog.cancel_button.click()
    wait(app, lambda: not dialog.pending)
    assert not left_root.exists() and (right_root is None or not right_root.exists())
    assert hashed == ([] if scenario == 'replaced_empty' else [('oc_compare:Work', 'Nested/Different.txt')])
    if scenario == 'replaced_local':
        assert dialog.results.rowCount() == 0 and str(prior_right) in dialog.status.text()
        assert (prior_right / 'Retained' / 'Different.txt').read_bytes() == b'xyz'
    elif scenario in ('changed', 'replaced_empty', 'cancelled'):
        assert dialog.results.rowCount() == 0
        assert dialog.status.text() == ('Abgebrochen.' if scenario == 'cancelled' else cloud_trash.CHANGED)
    else:
        if scenario == 'unreadable':
            expected['Nested/Different.txt'] = 'unreadable'
        assert {name: state for name, state, _ in dialog.results.rows} == expected
        if scenario == 'unreadable':
            assert 'provider fixture unreadable' in dialog.warnings.toPlainText()
        assert queries.count('oc_compare:Work') == 2
        if scenario == 'cloud_peer':
            assert queries.count('oc_peer:') == 2
            assert len(exports) == 1 and not exports[0].exists()
    dialog.close()


def test_compare_exposes_read_errors_in_results_and_bounded_warnings(window, app, monkeypatch):
    from opencommander import commander_tools

    left, right = window.panes
    for pane in (left, right):
        (pane.directory / 'Vergleich.txt').write_bytes(b'Pruefung')
        (pane.directory / 'Gleich.txt').write_bytes(b'gleiche Daten')
    digest = commander_tools.digest
    blocked = right.directory / 'Vergleich.txt'
    def fail(path, cancel):
        if path == blocked:
            raise PermissionError('Lesetest: Zugriff verweigert')
        return digest(path, cancel)
    monkeypatch.setattr(commander_tools, 'digest', fail)
    window.show_tools('compare')
    dialog = window.tools_dialog
    dialog.resize(650, 350)
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending)
    rows = [dialog.results.index(i, 0) for i in range(dialog.results.rowCount())]
    assert any(index.data() == dialog.t('Gleich', 'Equal') and 'Gleich.txt' in index.data(Qt.ToolTipRole) for index in rows)
    error_row = next(index for index in rows if index.data() == dialog.t('Nicht lesbar / verändert', 'Unreadable / changed'))
    assert 'Vergleich.txt' in error_row.data(Qt.AccessibleDescriptionRole)
    assert 'Lesetest: Zugriff verweigert' in error_row.data(Qt.ToolTipRole)
    assert dialog.t('Unvollständig', 'Incomplete') in dialog.status.text()
    assert dialog.warning_button.isVisible() and not dialog.warnings.isVisible()
    dialog.warning_button.click()
    assert dialog.warnings.isVisible() and dialog.warnings.isReadOnly()
    assert 'Lesetest: Zugriff verweigert' in dialog.warnings.toPlainText()
    assert dialog.warnings.height() <= 92 and dialog.cancel_button.isVisible()
    dialog.close()


@pytest.mark.skipif(not sys.platform.startswith('linux'), reason='Linux mounted folder comparison')
def test_mounted_compare_shows_matching_bytes_without_confirming_folder_equality(window, app, monkeypatch):
    from opencommander import commander_tools

    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    (right.directory / source.name).write_bytes(source.read_bytes())
    for pane in (left, right):
        (pane.directory / 'Empty folder').mkdir()
    monkeypatch.setattr(commander_tools, 'remote_location', lambda path: path.is_relative_to(left.directory))
    window.show_tools('compare')
    dialog = window.tools_dialog
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending)
    try:
        assert dialog.results.rows == [(source.name, 'content_matches', '')]
        assert dialog.results.index(0, 0).data() == window.tr_key('tools_content_matches')
        assert window.tr_key('tools_incomplete') in dialog.status.text()
        assert dialog.warning_button.isVisible()
        assert 'Mounted folder identity unverified' in dialog.warnings.toPlainText()
    finally:
        dialog.close()


def test_compare_cancels_a_blocked_online_checksum_process(window, app, monkeypatch):
    import sys
    from opencommander import commander_tools, platform_support

    left, right = window.panes
    for pane in (left, right):
        (pane.directory / 'online.bin').write_bytes(b'data for comparison')
    delayed = right.directory / 'online.bin'
    started = window.state_dir / 'checksum-started'
    original = platform_support.helper_command
    def command(name):
        if name != 'media_fetch':
            return original(name)
        return [sys.executable, '-c', 'import json, pathlib, sys, time; json.load(sys.stdin); '
                'pathlib.Path(sys.argv[1]).touch(); time.sleep(10)', str(started)]
    monkeypatch.setattr(platform_support, 'helper_command', command)
    monkeypatch.setattr(commander_tools, 'remote_location', lambda path: path == delayed)
    window.show_tools('compare')
    dialog = window.tools_dialog
    dialog.run_button.click()
    wait(app, started.exists)
    assert dialog.pending
    dialog.cancel_button.click()
    wait(app, lambda: not dialog.pending, timeout=3)
    assert not dialog.results.rowCount() and not dialog.warning_button.isVisible()
    assert dialog.status.text() == dialog.t('Abgebrochen.', 'Cancelled.')
    dialog.close()


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux desktop folder handoff')
def test_second_instance_while_folder_listing_is_pending(window, app, monkeypatch, tmp_path):
    from subprocess import Popen
    from threading import Event
    from PySide6.QtCore import QLockFile
    from opencommander import desktop, ui

    pane, other = window.panes
    window.activate(pane)
    slow, local = tmp_path / 'Share', tmp_path / 'Neu Ä'
    slow.mkdir()
    local.mkdir()
    (slow / 'Old.txt').write_text('old')
    (local / 'New.txt').write_text('new')
    entered, release, returned = Event(), Event(), Event()
    listing = ui.listing

    def delayed(directory, hidden, cancel=None):
        if directory == slow and not release.is_set():
            rows = listing(directory, hidden, cancel)
            entered.set()
            assert release.wait(15)
            returned.set()
            return rows
        return listing(directory, hidden, cancel)

    monkeypatch.setattr(ui, 'listing', delayed)
    lock = QLockFile(str(window.state_dir / 'session.lock'))
    assert lock.tryLock(0)
    server = desktop.listen(window, desktop.socket_name(window.state_dir))

    def handoff(folder):
        argv = [sys.executable, '-m', 'opencommander.main', '--state-dir', str(window.state_dir), str(folder)]
        # pytest adds linux/ to its own import path, but the new interpreter
        # also needs to find this checkout when CI runs from the repo root.
        with Popen(argv, cwd=Path(__file__).resolve().parents[1]) as client:
            try:
                wait(app, lambda: client.poll() is not None, timeout=12)
                assert client.returncode == 0
            finally:
                if client.poll() is None:
                    client.terminate()

    try:
        handoff(slow)
        wait(app, entered.is_set)
        assert pane.stop_loading.isVisible()
        assert pane.stop_loading.accessibleName() == window.tr_key('cancel_loading')
        pane.stop_loading.setFocus()
        QTest.mouseClick(pane.stop_loading, Qt.LeftButton)
        assert pane.retry_loading.isVisible()
        assert window.active is pane and pane.table.hasFocus()
        assert pane.retry_loading.text() == window.tr_key('media_retry')
        assert not returned.is_set()
        handoff(local)
        wait(app, lambda: pane.listed_location[0] == local)
        assert [entry.name for entry in pane.model.entries] == ['New.txt']
        assert not returned.is_set()
        release.set()
        wait(app, lambda: returned.is_set() and not window.tasks)
        assert pane.directory == local and pane.path_edit.text() == str(local)
        assert [entry.name for entry in pane.model.entries] == ['New.txt']
        assert other.directory == tmp_path / 'right'
        pane.navigate(slow)
        wait(app, lambda: pane.listed_location[0] == slow)
        assert [entry.name for entry in pane.model.entries] == ['Old.txt']
    finally:
        release.set()
        server.close()
        lock.unlock()


def test_cancelled_folder_load_ignores_stale_result(window, app, monkeypatch):
    import threading
    import opencommander.ui as ui
    entered, released = threading.Event(), threading.Event()
    listing = ui.listing

    def slow(*args, **kwargs):
        if released.is_set():
            return listing(*args, **kwargs)
        entered.set()
        released.wait(2)
        return []
    monkeypatch.setattr(ui, 'listing', slow)
    pane = window.panes[0]
    pane.refresh()
    wait(app, entered.is_set)
    assert pane.loading_bar.isVisible()
    pane.cancel_loading()
    assert not pane.loading_bar.isVisible()
    released.set()
    wait(app, lambda: not window.tasks)
    assert pane.message.text() == window.tr_key('tools_cancelled')
    assert pane.retry_loading.isVisible()
    pane.retry_loading.setFocus()
    QTest.mouseClick(pane.retry_loading, Qt.LeftButton)
    wait(app, lambda: not window.tasks and pane.loading_bar.isHidden())
    assert window.active is pane and pane.table.hasFocus()
    assert not pane.retry_loading.isVisible()
    assert [entry.name for entry in pane.model.entries] == ['Grüße.txt']


def test_onedrive_button_starts_browser_flow_without_expert_questions(window, app, monkeypatch):
    from opencommander import online_ui
    calls = []
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    def command(config, arguments, cancel, result=None, **kwargs):
        calls.append((list(arguments), result))
        if arguments[1] == 'create':
            return {'State': 'oauth-start', 'Option': {'Name': 'config_is_local', 'DefaultStr': 'false'}}
        return {'State': 'drive-choice', 'Option': {'Name': 'config_driveid', 'Help': 'Select drive',
                'DefaultStr': 'drive1', 'Examples': [{'Value': 'drive1', 'Help': 'OneDrive (personal)'}]}}
    monkeypatch.setattr(online_ui, 'command_json', command)
    window.online_locations()
    dialog = window.online_dialog
    assert dialog.provider.currentData() == 'onedrive'
    assert 'Browser' in dialog.next_button.text() or 'browser' in dialog.next_button.text()
    dialog.next()
    wait(app, lambda: not dialog.pending and dialog.state == 'drive-choice')
    assert calls[1][1] == 'true'
    assert '--all' not in calls[0][0]
    assert dialog.answer.currentData() == 'drive1'
    assert not window.online_profiles
    dialog.close()


@pytest.mark.parametrize('language,connect,web,password,sms', [
    ('fr', 'Se connecter avec un identifiant Apple', 'sans connecter', 'mot de passe', 'Demander un code par SMS'),
    ('ar', 'الاتصال باستخدام حساب Apple', 'دون ربط', 'كلمة سر', 'طلب رمز عبر SMS'),
    ('zh-Hans', '使用 Apple 账户连接', '不会连接', '密码', '请求短信验证码'),
])
def test_icloud_localized_setup(window, app, monkeypatch, language, connect, web, password, sms):
    window.change_language(language)
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('iclouddrive'))
    assert dialog.provider.layoutDirection() == Qt.LeftToRight
    assert dialog.next_button.text() == connect
    assert web in dialog.icloud_web_button.text()
    assert connect in dialog.icloud_web_hint.text()
    assert password in dialog.help.text() and sms in dialog.help.text()
    assert dialog.layoutDirection() == (Qt.RightToLeft if language == 'ar' else Qt.LeftToRight)
    opened = []
    monkeypatch.setattr(dialog, 'open_browser_url', lambda url: opened.append(url) or True)
    before = list(window.online_profiles)
    dialog.icloud_web_button.click()
    assert opened == ['https://www.icloud.com/iclouddrive/']
    assert connect in dialog.icloud_web_hint.text() and not dialog.pending and window.online_profiles == before
    dialog.profile = dict(id='oc_fixture', kind='iclouddrive', name='iCloud')
    dialog.cloud_auth = True
    for field in ('apple_id', 'password', 'config_2fa', 'config_2fa_sms', 'config_2fa_phone'):
        dialog.question({'State': '*all-set,fixture', 'Option': {'Name': field, 'IsPassword': field == 'password',
                                                                  'Help': 'English backend prompt'}})
        assert dialog.answer.accessibleName() == dialog.auth_field_label.text()
        assert dialog.help.text() and 'English backend prompt' not in dialog.help.text()
        if field == 'config_2fa':
            assert dialog.icloud_sms_button.text() == sms
    for reason, key in [('session expired', 'expired'), ('missing pcs cookies', 'web_access'),
                        ('invalid credentials', 'rejected'), ('other', 'failed')]:
        dialog.question({'Error': reason + ' synthetic-private-reply'})
        expected = window.tr_key('icloud_error_' + key)
        assert dialog.status.text() == expected and not expected.startswith('icloud_error_')
        assert 'synthetic-private-reply' not in dialog.status.text()
    dialog.state = ''
    dialog.close()


def test_icloud_dialog_explains_apple_credentials_and_masks_password(window, app):
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('iclouddrive'))
    assert 'Apple' in dialog.next_button.text()
    dialog.profile = dict(id='oc_fixture', kind='iclouddrive', name='iCloud')
    dialog.cloud_auth = True
    dialog.question({'State': 'password', 'Option': {'Name': 'password', 'IsPassword': True, 'DefaultStr': ''}})
    from PySide6.QtWidgets import QLineEdit
    assert dialog.answer.lineEdit().echoMode() == QLineEdit.Password
    dialog.close()


@pytest.mark.parametrize('field', ['apple_id', 'password', 'config_2fa', 'config_2fa_sms'])
def test_icloud_empty_required_field_cannot_advance_login(window, app, monkeypatch, field):
    window.online_locations();dialog=window.online_dialog
    dialog.profile=dict(id='oc_fixture',kind='iclouddrive',name='iCloud')
    dialog.cloud_auth=True
    dialog.question({'State':'*all-set,fixture','Option':{'Name':field,'IsPassword':field=='password'}})
    called=[]
    monkeypatch.setattr(dialog,'work',lambda *a:called.append(a))
    dialog.continue_auth('')
    assert not called and 'eingeben' in dialog.status.text()
    assert dialog.auth_field_label.isVisible()
    assert not dialog.provider.isEnabled()
    dialog.state='';dialog.close()


def test_icloud_enter_advances_correct_field_with_label_visible(window, app, monkeypatch):
    window.online_locations();dialog=window.online_dialog
    dialog.profile=dict(id='oc_fixture',kind='iclouddrive',name='iCloud')
    dialog.cloud_auth=True
    dialog.question({'State':'*all-set,fixture','Option':{'Name':'apple_id','IsPassword':False}})
    answers=[]
    monkeypatch.setattr(dialog,'continue_auth',lambda answer:answers.append(answer))
    dialog.answer.setEditText('test@example.invalid')
    QTest.keyClick(dialog.answer.lineEdit(),Qt.Key_Return)
    assert answers==['test@example.invalid']
    assert dialog.auth_field_label.text()=='Apple-ID'
    assert 'Passwort' in dialog.next_button.text()
    dialog.state='';dialog.close()


def test_icloud_backend_failure_returns_to_new_login_instead_of_advanced_state(window, app):
    window.online_locations();dialog=window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('iclouddrive'))
    dialog.profile=dict(id='oc_fixture',kind='iclouddrive',name='iCloud')
    dialog.state='*all-set,config_fs_advanced'
    dialog.auth_option_name='config_fs_advanced'
    def fail():
        raise RuntimeError('Apple-Anmeldung abgelehnt (HTTP 401)')
    dialog.work(fail,lambda _:None)
    wait(app,lambda:not dialog.pending)
    assert dialog.state=='' and dialog.auth_option_name==''
    assert dialog.answer.isHidden() and dialog.auth_field_label.isHidden()
    assert dialog.provider.isEnabled() and 'Apple' in dialog.next_button.text()
    assert '401' in dialog.status.text() and not window.online_profiles
    dialog.close()


@pytest.mark.parametrize('field, state, instruction', [
    ('config_2fa', '2fa_do', 'Neuesten Code eingeben'),
    ('config_2fa_sms', '2fa_sms_1_sms', 'Letzten SMS-Code eingeben'),
])
def test_icloud_code_retry_shows_next_step_without_echoing_reply(window, app, field, state, instruction):
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('iclouddrive'))
    dialog.profile = dict(id='oc_fixture', kind='iclouddrive', name='iCloud')
    dialog.cloud_auth = True
    option = {'Name': field}
    dialog.question({'State': state, 'Option': option})
    dialog.answer.setEditText('123456')
    dialog.question({'State': state, 'Option': option, 'Error': 'synthetic-private-reply 123456'})
    assert instruction in dialog.status.text()
    assert '123456' not in dialog.status.text()
    assert not dialog.answer.currentText()
    assert dialog.state == state and dialog.next_button.isEnabled()
    assert dialog.icloud_sms_button.isVisible() and not window.online_profiles
    dialog.state = ''
    dialog.close()


@pytest.mark.parametrize('field,state', [('config_2fa','2fa_do'), ('config_2fa_sms','2fa_sms_1_sms')])
def test_icloud_sms_request_and_resend_reuse_session_without_password_login(window, app, monkeypatch, field, state):
    import threading
    from opencommander import online_ui
    window.online_locations();dialog=window.online_dialog
    dialog.profile=dict(id='oc_fixture',kind='iclouddrive',name='iCloud')
    dialog.cloud_auth=True
    # Start with a password step to detect inherited password semantics.
    dialog.question({'State':'*all-set,2,false','Option':{'Name':'password','IsPassword':True}})
    dialog.question({'State':state,'Option':{'Name':field}})
    if field == 'config_2fa_sms':
        assert not dialog.icloud_sms_button.isEnabled()
        dialog.icloud_sms_requested_at -= 31
        dialog.update_icloud_sms_button()
    dialog.answer.setEditText('old-code-must-not-be-submitted')
    calls=[];entered=threading.Event();release=threading.Event()
    def command(config,args,cancel,**kwargs):
        calls.append((args,kwargs));entered.set()
        assert release.wait(3)
        return {'State':'2fa_sms_1_sms','Option':{'Name':'config_2fa_sms'}}
    monkeypatch.setattr(online_ui,'command_json',command)
    assert dialog.icloud_sms_button.isVisible() and dialog.icloud_sms_button.isEnabled()
    QTest.mouseClick(dialog.icloud_sms_button,Qt.LeftButton)
    wait(app,entered.is_set)
    assert dialog.pending and not dialog.icloud_sms_button.isEnabled()
    dialog.request_icloud_sms()  # A queued/double click must not request another SMS.
    release.set();wait(app,lambda:not dialog.pending)
    assert len(calls)==1
    args,kwargs=calls[0]
    assert args[:3]==['config','update','oc_fixture']
    assert args[args.index('--state')+1]=='2fa_do' and kwargs['result']=='sms'
    assert kwargs['password_result'] is False
    assert dialog.state=='2fa_sms_1_sms' and dialog.answer.currentText()==''
    assert 'erneut' in dialog.icloud_sms_button.text()
    assert not dialog.icloud_sms_button.isEnabled()
    dialog.request_icloud_sms();assert len(calls)==1
    dialog.icloud_sms_requested_at=time.monotonic()-31
    dialog.update_icloud_sms_button();assert dialog.icloud_sms_button.isEnabled()
    QTest.mouseClick(dialog.icloud_sms_button,Qt.LeftButton)
    wait(app,lambda:not dialog.pending)
    assert len(calls)==2 and calls[1][0][calls[1][0].index('--state')+1]=='2fa_do'
    assert calls[1][1]['result']=='sms'
    assert not window.online_profiles  # Receiving a code is not a completed connection.
    dialog.state='';dialog.close()


@pytest.mark.parametrize('kind,field,state', [('iclouddrive','password','*all-set,2,false'),
    ('iclouddrive','config_2fa_phone','2fa_sms_select'), ('iclouddrive','config_2fa_sms','unknown-state'),
    ('onedrive','config_2fa','2fa_do')])
def test_icloud_sms_control_is_only_available_in_supported_code_states(window, app, monkeypatch, kind, field, state):
    window.online_locations();dialog=window.online_dialog
    dialog.profile=dict(id='oc_fixture',kind=kind,name='Fixture')
    dialog.question({'State':state,'Option':{'Name':field}})
    calls=[];monkeypatch.setattr(dialog,'continue_auth',lambda *a,**kw:calls.append((a,kw)))
    assert dialog.icloud_sms_button.isHidden()
    dialog.request_icloud_sms();assert not calls
    dialog.state='';dialog.close()


def test_icloud_sms_phone_selection_and_trimmed_code_use_backend_values(window, app, monkeypatch):
    window.online_locations();dialog=window.online_dialog
    dialog.profile=dict(id='oc_fixture',kind='iclouddrive',name='iCloud')
    dialog.question({'State':'2fa_sms_select','Option':{'Name':'config_2fa_phone',
        'Examples':[{'Value':'1_sms','Help':'***01'},{'Value':'2_sms','Help':'***02'}]}})
    assert not dialog.answer.isEditable() and 'Telefonnummer' in dialog.auth_field_label.text()
    submitted=[]
    monkeypatch.setattr(dialog,'continue_auth',lambda answer:submitted.append(answer))
    dialog.answer.setCurrentIndex(1);dialog.next()
    assert submitted==['2_sms']
    monkeypatch.undo()
    dialog.question({'State':'2fa_sms_2_sms','Option':{'Name':'config_2fa_sms'}})
    calls=[]
    def work(callback,after):
        monkeypatch.setattr('opencommander.online_ui.command_json',lambda *a,**kw:calls.append(kw))
        callback()
    monkeypatch.setattr(dialog,'work',work)
    dialog.continue_auth('  123456  ')
    assert calls[0]['result']=='123456' and calls[0]['password_result'] is False
    dialog.state='';dialog.close()


@pytest.mark.parametrize('kind', ['dropbox', 'drive', 'iclouddrive'])
def test_cancel_button_stops_current_online_login_worker(window, app, monkeypatch, kind):
    import configparser
    import threading
    from PySide6.QtWidgets import QPushButton
    from opencommander import online_ui

    entered = threading.Event()
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    monkeypatch.setattr('opencommander.public_oauth.select_native', lambda *args: None)

    def command(config, arguments, cancel, **kwargs):
        online_ui.server.write_config(config, arguments[2], {'type': kind})
        entered.set()
        if not cancel.wait(3):
            raise AssertionError('Cancel button did not stop the current login')
        raise RuntimeError('Abgebrochen / Cancelled')

    monkeypatch.setattr(online_ui, 'command_json', command)
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData(kind))
    saved = {'type': 'dropbox', 'description': 'Existing test connection'}
    online_ui.server.write_config(dialog.config, 'oc_saved', saved)
    window.online_profiles = [dict(id='oc_saved', kind='dropbox', name='Saved')]
    dialog.next()
    wait(app, entered.is_set)
    before = configparser.ConfigParser(interpolation=None)
    before.read(dialog.config)
    assert set(before.sections()) == {'oc_saved', dialog.profile['id']}
    dialog.findChild(QPushButton, 'cancelOnlineLogin').click()
    wait(app, lambda: not dialog.pending)
    assert 'Cancelled' in dialog.status.text()
    after = configparser.ConfigParser(interpolation=None)
    after.read(dialog.config)
    assert after.sections() == ['oc_saved']
    assert dict(after['oc_saved']) == saved
    assert [profile['id'] for profile in window.online_profiles] == ['oc_saved']
    assert not dialog.state and dialog.profile is None
    dialog.close()


@pytest.mark.parametrize('action', ['start_new', 'reject', 'close'])
@pytest.mark.parametrize('kind', ['drive', 'iclouddrive'])
def test_abandon_idle_cloud_login_preserves_saved_connection(window, app, action, kind):
    import configparser
    from opencommander import online_ui

    window.online_locations()
    dialog = window.online_dialog
    pending = dict(id='oc_draft', kind=kind, name='Draft')
    dialog.profile = pending
    dialog.state = 'waiting-for-user'
    saved = dict(id='oc_saved', kind=kind, name='Saved')
    window.online_profiles = [saved]
    for profile in (pending, saved):
        online_ui.server.write_config(dialog.config, profile['id'], {'type': profile['kind']})
    getattr(dialog, action)()
    config = configparser.ConfigParser(interpolation=None)
    config.read(dialog.config)
    assert config.sections() == ['oc_saved']
    assert window.online_profiles == [saved]
    assert not dialog.state and dialog.profile is None


@pytest.mark.parametrize('kind,brand', [('onedrive', 'Microsoft'), ('drive', 'Google'),
                                        ('dropbox', 'Dropbox'), ('pcloud', 'pCloud')])
def test_all_oauth_providers_explain_browser_and_saved_connection(window, kind, brand):
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData(kind))
    assert brand in dialog.next_button.text()
    assert 'browser' in dialog.next_button.text().lower()
    assert 'restart' in dialog.help.text().lower() or 'Neustart' in dialog.help.text()
    dialog.close()


@pytest.mark.parametrize('language,first_button,label', [
    ('de', 'Google im Browser anmelden (rclone)', 'Google-Anmeldeweg wählen'),
    ('en', 'Sign in with Google in browser (rclone)', 'Choose a Google sign-in method'),
])
def test_shared_google_sign_in_without_explicit_request_exposes_method(window, monkeypatch,
                                                                     language, first_button, label):
    from opencommander import public_oauth
    monkeypatch.setattr(public_oauth, 'bundled_client', lambda: None)
    window.language = language
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    assert dialog.next_button.text() == first_button
    dialog.profile = dict(id='oc_fixture', name='fixture', kind='drive')
    browser_requests = QSignalSpy(dialog.browser_requested)
    dialog.question({'State': 'shared-client', 'Option': {'Name': 'config_shared_client_id'}})
    assert dialog.auth_field_label.isVisible()
    assert dialog.auth_field_label.text() == dialog.answer.accessibleName() == label
    assert dialog.auth_field_label.buddy() is dialog.answer
    assert dialog.focusWidget() is dialog.answer
    assert dialog.answer.currentData() == 'false'
    assert browser_requests.count() == 0
    dialog.close()


@pytest.mark.parametrize('language,localized_browser_text', [
    ('fr', 'Connectez-vous'),
    ('ar', 'سجّل الدخول'),
    ('zh-Hans', '在浏览器中登录'),
])
def test_google_sign_in_instructions_follow_live_language_changes(window, monkeypatch, language,
                                                                  localized_browser_text):
    from opencommander import public_oauth

    monkeypatch.setattr(public_oauth, 'bundled_client', lambda: None)
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))

    window.change_language(language)
    assert localized_browser_text in dialog.help.text()
    assert dialog.help.text() == window.tr_key('google_setup_browser') + '\n' + window.tr_key('google_setup_limit')
    assert dialog.google_client_id.isHidden() and dialog.google_client_secret.isHidden()

    dialog.google_custom.setChecked(True)
    assert dialog.help.text() == window.tr_key('google_setup_custom')
    assert dialog.google_client_secret.isVisible()
    window.change_language('en')
    assert dialog.help.text() == window.tr_key('google_setup_custom')
    assert dialog.google_client_secret.isVisible()
    dialog.close()


@pytest.mark.parametrize('outcome', ['success', 'retry', 'cancel', 'storage'])
def test_drive_first_listing_precedes_account_publication(window, app, monkeypatch, tmp_path, outcome):
    from opencommander import cloud_listing, online_ui, server_connections

    runtime = tmp_path / 'runtime'
    runtime.mkdir(mode=0o700)
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(runtime))
    monkeypatch.setattr('opencommander.transfer_store.mount_identity', lambda _: {'filesystem': 'tmpfs'})
    window.use_cloud_keyring = True
    existing = dict(id='oc_existing', name='Existing', kind='drive')
    window.online_profiles = [existing]
    window.online_locations()
    dialog = window.online_dialog
    dialog.start_new('drive')
    saved = dialog.config
    server_connections.write_config(saved, existing['id'], dict(type='drive', scope='drive.file'))
    before = saved.read_bytes()
    calls, drafts, stores, mounts = [], [], [], []

    def authorize(path, args, cancel, **kwargs):
        calls.append(args[2])
        server_connections.write_config(path, args[2], dict(type='drive', token='{"access_token":"synthetic"}'))
        return {'State': ''}

    def listing(command, cancel, deadline, **kwargs):
        config = Path(command[command.index('--config') + 1])
        assert config.is_relative_to(runtime) and config.exists()
        assert 'lsjson' in command and command[-1] == calls[0] + ':'
        assert not stores and not mounts and window.online_profiles == [existing]
        drafts.append(config)
        if outcome != 'success' and len(drafts) == 1:
            raise cloud_listing.provider_error('403 rateLimitExceeded defaultPerMinutePerProject QA-PRIVATE', kind='drive')
        return []

    def store(state, identifier, action, value):
        stores.append(identifier)
        if outcome == 'storage' and len(stores) == 1:
            raise RuntimeError('locked')
        return True

    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda *_: '/fixture')
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: '/fixture')
    monkeypatch.setattr(online_ui, 'command_json', authorize)
    monkeypatch.setattr(cloud_listing, 'query', listing)
    monkeypatch.setattr(server_connections, 'keyring', store)
    monkeypatch.setattr(online_ui, 'mount_profile', lambda _, p, c: mounts.append(p['id']) or window.panes[1].directory)
    dialog.next()
    wait(app, lambda: not dialog.pending)
    assert len(drafts) == 1
    if outcome != 'success':
        assert dialog.status.text() == window.tr_key('google_list_limit')
        assert 'QA-PRIVATE' not in dialog.status.text()
        assert not dialog.provider.isEnabled() and not dialog.next_button.isEnabled()
        assert dialog.drive_retry_until - time.monotonic() > 55
        dialog.next()
        assert len(drafts) == 1 and not stores and not mounts
        if outcome == 'cancel':
            dialog.reject()
            assert not drafts[0].exists() and window.online_profiles == [existing]
            assert before == saved.read_bytes()
            return
        dialog.drive_retry_until = time.monotonic() - 1
        wait(app, dialog.next_button.isEnabled)
        dialog.next_button.click()
        wait(app, lambda: not dialog.pending)
        assert drafts == [drafts[0], drafts[0]]
        if outcome == 'storage':
            assert dialog.pending_keyring and window.online_profiles == [existing]
            dialog.next_button.click()
            wait(app, lambda: not dialog.pending)
            assert len(drafts) == 2
    assert len(calls) == 1 and mounts == calls and stores
    assert [p['id'] for p in window.online_profiles] == [existing['id'], calls[0]]
    assert dialog.saved.currentData()['id'] == calls[0] and before == saved.read_bytes()
    dialog.close()


def test_drive_limit_preserves_draft_across_connection_shortcuts(window, app, monkeypatch):
    from opencommander import cloud_listing, online_ui, server_connections
    from opencommander.connections_ui import ConnectionsDialog
    from opencommander.i18n import desktop_locales, text
    from types import SimpleNamespace

    window.use_cloud_keyring = False
    window.online_locations()
    dialog = window.online_dialog
    calls = []
    def authorize(path, args, cancel, **kwargs):
        calls.append(args[2])
        server_connections.write_config(path, args[2], dict(type='drive', token='{"access_token":"synthetic"}'))
        return {'State': ''}

    def limited(*args, **kwargs):
        raise cloud_listing.provider_error('403 rateLimitExceeded', kind='drive')

    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda *_: '/fixture')
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: '/fixture')
    monkeypatch.setattr(online_ui, 'command_json', authorize)
    monkeypatch.setattr(cloud_listing, 'query', limited)
    connections = SimpleNamespace(main=window)
    ConnectionsDialog.start_new(connections, 'drive')
    wait(app, lambda: not dialog.pending)
    try:
        assert dialog.pending_drive_check and not window.online_profiles
        assert not dialog.google_client_id.isVisible() and not dialog.google_client_secret.isVisible()
        assert dialog.status.text() == window.tr_key('google_list_limit')
        for lang in desktop_locales():
            assert text(lang, 'google_list_limit') == desktop_locales()[lang]['messages']['google_list_limit']
        ConnectionsDialog.start_new(connections, 'dropbox')
        assert calls == [dialog.profile['id']] and dialog.provider.currentData() == 'drive'
        assert not dialog.next_button.isEnabled() and dialog.drive_timer.isActive()
    finally:
        dialog.reject()
    assert not dialog.pending_drive_check and not dialog.drive_timer.isActive()
    assert not window.online_profiles and not dialog.profile


def test_google_shared_button_answers_once_and_reports_limit(window, app, monkeypatch):
    from opencommander import online_ui, public_oauth
    monkeypatch.setattr(public_oauth, 'bundled_client', lambda: None)
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda cancel: '/fixture')
    prompt = {'State': 'shared-client', 'Option': {'Name': 'config_shared_client_id'}}
    monkeypatch.setattr(online_ui, 'command_json', lambda *args: prompt)
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    answers = []
    monkeypatch.setattr(dialog, 'continue_auth', answers.append)
    dialog.next_button.click()
    wait(app, lambda: answers == ['true'])
    dialog.question(prompt)
    assert answers == ['true'] and dialog.answer.isVisible()
    dialog.question({'Error': 'rate_limit_exceeded sensitive-fixture', **prompt})
    assert '403' in dialog.status.text() and 'sensitive-fixture' not in dialog.status.text()
    assert not dialog.state and not dialog.pending
    dialog.close()


def test_onedrive_selection_labels_keep_actual_ids(window):
    window.online_locations()
    dialog = window.online_dialog
    dialog.profile = dict(id='oc_fixture', name='fixture', kind='onedrive')
    dialog.question({'State': 'drive-choice', 'Option': {'Name': 'config_driveid', 'DefaultStr': 'internal',
        'Examples': [{'Value': 'internal', 'Help': 'OCMetadataArchive (personal)'},
                     {'Value': 'real-drive-id', 'Help': 'OneDrive (personal)'}]}})
    assert dialog.answer.currentData() == 'real-drive-id'
    assert dialog.answer.currentText().startswith('OneDrive')
    assert 'real-drive-id' not in dialog.answer.currentText()
    assert not dialog.answer.isEditable()
    assert dialog.answer.count() == 2
    dialog.close()


def test_browser_signal_runs_on_gui_and_ignores_cancelled_flow(window, monkeypatch):
    import threading
    from opencommander import online_ui
    opened = []
    monkeypatch.setattr(online_ui.QDesktopServices, 'openUrl', lambda url: opened.append(url.toString()) or True)
    window.online_locations()
    dialog = window.online_dialog
    dialog.pending = True
    url = 'http://127.0.0.1:53682/auth?state=' + 'a' * 22
    dialog.browser_ready(threading.Event(), url)
    assert not opened
    dialog.browser_ready(dialog.cancel, url)
    assert opened == [url]
    assert not dialog.browser_button.isHidden()
    dialog.cancel.set()
    dialog.open_browser()
    assert opened == [url]
    dialog.pending = False
    dialog.close()


@pytest.mark.skipif(sys.platform != 'linux', reason='GIO browser registrations')
def test_pending_sign_in_can_use_registered_browser(window, app, monkeypatch):
    from opencommander import integrations, online_ui

    launches = []
    registered = [{'id': 'qa-browser.desktop', 'name': 'QA Browser'}]
    def invoke(action, identifier=None):
        if action == 'sign-in-browsers':
            return registered
        assert action == 'open-sign-in'
        launches.append(identifier)
        return True

    monkeypatch.setattr(integrations, 'invoke', invoke)
    monkeypatch.setattr(online_ui.QDesktopServices, 'openUrl', lambda _: False)
    window.online_locations()
    dialog = window.online_dialog
    dialog.pending = True
    url = 'http://127.0.0.1:53682/auth?state=' + 'c' * 22
    dialog.browser_ready(dialog.cancel, url)
    assert not dialog.choose_browser_button.isHidden()
    dialog.choose_browser_button.click()
    wait(app, lambda: bool(dialog.browser_menu.actions()))
    action = dialog.browser_menu.actions()[0]
    assert action.text() == 'QA Browser'
    action.trigger()
    wait(app, lambda: len(launches) == 1)
    assert launches == [{'url': url, 'app': 'qa-browser.desktop'}]
    dialog.reject()
    assert dialog.choose_browser_button.isHidden()
    assert not dialog.browser_menu.isVisible()
    action.trigger()
    app.processEvents()
    assert len(launches) == 1
    dialog.pending = False
    dialog.close()


def test_pending_sign_in_link_can_be_copied_and_cancelled(window, app, monkeypatch, capsys):
    from PySide6.QtCore import qWarning
    from opencommander import online_ui

    def unavailable(url):
        qWarning(f'Could not launch {url.toString()}')
        return False

    monkeypatch.setattr(online_ui.QDesktopServices, 'openUrl', unavailable)
    window.online_locations()
    dialog = window.online_dialog
    dialog.pending = True
    url = 'http://127.0.0.1:53682/auth?state=' + 'b' * 22
    dialog.browser_ready(dialog.cancel, url)
    assert not dialog.copy_browser_button.isHidden()
    assert dialog.status.text() == window.tr_key('provider_browser_failed')
    assert url not in dialog.status.text()
    diagnostic = capsys.readouterr().err
    assert url not in diagnostic
    assert '[sign-in link]' in diagnostic
    dialog.copy_browser_button.click()
    assert app.clipboard().text() == url
    dialog.reject()
    assert dialog.copy_browser_button.isHidden()
    assert dialog.browser_url is None
    dialog.copy_browser_url()
    assert app.clipboard().text() != url
    dialog.pending = False
    dialog.close()


@pytest.mark.parametrize('kind',['drive','onedrive','dropbox','iclouddrive','pcloud','sftp','ftp','ftps'])
def test_saved_connection_survives_restart_and_opens_from_sidebar(window, app, monkeypatch, kind):
    from PySide6.QtWidgets import QPushButton
    from opencommander import online_ui
    import configparser,json,secrets
    profile = dict(id='oc_persistentfixture', name='Saved Connection Fixture', kind=kind)
    config=online_ui.private_config(window.state_dir)
    parser=configparser.ConfigParser(interpolation=None)
    section={'type':'ftp' if kind=='ftps' else kind}
    if kind in ('drive','onedrive','dropbox','pcloud'):
        section['token']=json.dumps({'access_token':secrets.token_urlsafe(20),'refresh_token':secrets.token_urlsafe(20)})
        if kind=='onedrive':section.update(drive_id='fixture-drive',drive_type='personal')
    elif kind=='iclouddrive':
        import base64
        section.update(apple_id='test@example.invalid',password=base64.urlsafe_b64encode(secrets.token_bytes(32)).decode(),
                       trust_token=secrets.token_urlsafe(20),cookies=secrets.token_urlsafe(20))
    parser[profile['id']]=section
    with config.open('w') as stream:parser.write(stream)
    before_config=config.read_bytes()
    window.online_profiles = [profile]
    window.save_online_profiles()
    restarted = MainWindow(window.state_dir, window.panes[0].directory, window.panes[1].directory)
    restarted.show()
    try:
        assert restarted.online_profiles == [profile]
        if kind in ('drive','onedrive','dropbox','iclouddrive','pcloud'):
            from opencommander.cloud_config import validate
            validate(config,profile['id'])
        button = next(button for button in restarted.findChildren(QPushButton, 'place') if button.text() == profile['name'])
        calls = []
        target = window.panes[1].directory
        monkeypatch.setattr(online_ui, 'mount_profile', lambda main, selected, cancel: calls.append(selected) or target)
        monkeypatch.setattr(online_ui,'command_json',lambda *a,**kw:pytest.fail('Opening a saved connection must not start a new login'))
        button.click()
        wait(app, lambda: not restarted.tasks)
        wait(app, lambda: restarted.active.directory == target)
        assert calls == [profile]
        assert config.read_bytes()==before_config
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible(), timeout=20)
        # Closing hides a window. Destroy its panes and their application-wide
        # event filters before running the next provider in this process.
        restarted.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)


@pytest.mark.parametrize('kind',['drive','onedrive','dropbox','iclouddrive','pcloud'])
def test_completed_cloud_login_selects_saved_place_and_next_opens_without_another_login(window, app, monkeypatch, kind):
    from opencommander import online_ui
    window.change_language('de')
    window.online_profiles=[dict(id='oc_existing',name='Existing',kind='onedrive')]
    window.online_locations();dialog=window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData(kind))
    dialog.profile=dict(id='oc_newfixture',name='New Connection',kind=kind)
    dialog.cloud_auth=True
    mounts=[]
    monkeypatch.setattr(online_ui,'mount_profile',lambda main,p,c:mounts.append(dict(p)) or window.panes[1].directory)
    if kind == 'pcloud':
        dialog.question({'State': ''})
        assert not mounts and len(window.online_profiles) == 1
        dialog.config.write_text('[oc_newfixture]\ntype = pcloud\nhostname = eapi.pcloud.com\n'
                                 'token = {"access_token":"synthetic-fixture"}\n')
    dialog.question({'State':''})
    wait(app,lambda:not dialog.pending)
    assert mounts==[dialog.profile] and dialog.saved.currentData()==dialog.profile
    assert 'gespeichert' in dialog.status.text()
    assert dialog.next_button.text()=='Gespeicherten Ort öffnen'
    opened=[]
    monkeypatch.setattr(window,'open_online_profile',lambda p:opened.append(dict(p)))
    monkeypatch.setattr(online_ui,'command_json',lambda *a,**kw:pytest.fail('Completed connection must not reauthenticate'))
    dialog.next_button.click()
    assert opened==[dialog.profile] and len(window.online_profiles)==2
    # The saved-location selector remains authoritative when changing accounts.
    dialog.saved.setCurrentIndex(0);dialog.next_button.click()
    assert opened[-1]['id']=='oc_existing'
    dialog.close()


@pytest.mark.parametrize('kind', ['drive', 'onedrive', 'dropbox', 'pcloud', 'iclouddrive'])
@pytest.mark.parametrize('completed', [False, True])
def test_cloud_sign_in_again_keeps_the_original_location(window, app, monkeypatch, kind, completed):
    import configparser
    from opencommander import cloud_account, cloud_listing, online_ui, public_oauth

    existing = dict(id='oc_original', name='Saved account', kind=kind)
    window.online_profiles = [existing]
    previous_root = online_ui.mount_path(window.state_dir, existing['id'])
    monkeypatch.setattr(online_ui, 'remote_location', lambda path: path == previous_root)
    window.online_locations()
    dialog = window.online_dialog
    original = dict(type=kind, token='{"access_token":"old-fixture"}')
    if kind == 'drive':
        original.update(client_id='fixture.apps.googleusercontent.com',
                        client_secret='client-fixture', root_folder_id='old-root')
    elif kind == 'onedrive':
        original.update(drive_id='old-drive', drive_type='personal', oc_oauth_flow='pkce',
                        client_id='11111111-2222-4333-8444-555555555555')
    online_ui.server.write_config(dialog.config, existing['id'], original)
    monkeypatch.setattr(public_oauth, 'native_client', lambda _: None)
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: None)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: '/fixture/rclone')
    monkeypatch.setattr(cloud_listing, 'query', lambda *args, **kwargs: [])
    monkeypatch.setattr(cloud_account, 'provider_identity', lambda *args: ())
    calls = []

    def native_login(config, identifier, provider, client, cancel, browser_callback):
        assert identifier != existing['id'] and provider == 'onedrive'
        assert client == dict(client_id=original['client_id'], flow='pkce')
        online_ui.server.write_config(config, identifier,
                                      dict(type=provider, token='{"access_token":"new-fixture"}'))

    monkeypatch.setattr(online_ui, 'native_login', native_login)

    def command(config, arguments, cancel, **kwargs):
        calls.append(arguments)
        identifier = arguments[2]
        settings = configparser.ConfigParser(interpolation=None)
        settings.read(config)
        if kind == 'drive':
            assert arguments[:2] == ['config', 'update']
            assert dict(settings[identifier]) == {key: original[key] for key in
                                                   ('type', 'client_id', 'client_secret')}
        elif kind == 'onedrive':
            assert arguments[:2] == ['config', 'update']
            assert dict(settings[identifier]) == dict(type=kind, token='{"access_token":"new-fixture"}')
        else:
            assert arguments[:4] == ['config', 'create', identifier, kind]
            assert identifier not in settings
        if not completed:
            raise RuntimeError('Cancelled')
        online_ui.server.write_config(config, identifier, dict(type=kind, token='{"access_token":"new-fixture"}'))
        return {}

    monkeypatch.setattr(online_ui, 'command_json', command)
    mounted, opened = [], []

    def mount(main, profile, cancel):
        mounted.append(profile)
        return online_ui.mount_path(main.state_dir, profile['id'])

    monkeypatch.setattr(online_ui, 'mount_profile', mount)
    monkeypatch.setattr(window, 'connection_opened', lambda path, pane: opened.append(path))
    dialog.reconnect_saved()
    wait(app, lambda: not dialog.pending)
    assert dialog.profile['id'] != existing['id']
    assert len(calls) == 1 and calls[0][2] == dialog.profile['id']
    assert window.online_profiles == ([existing, dialog.profile] if completed else [existing])
    assert mounted == ([dialog.profile] if completed else [])
    assert opened == ([online_ui.mount_path(window.state_dir, dialog.profile['id'])] if completed else [])
    settings = configparser.ConfigParser(interpolation=None)
    settings.read(dialog.config)
    assert dict(settings[existing['id']]) == original
    assert online_ui.remote_location(previous_root)
    dialog.close()


@pytest.mark.parametrize('language, label', [('de', 'neue Anmeldung'), ('en', 'new sign-in')])
def test_cloud_sign_in_again_distinguishes_previous_logins(window, monkeypatch, language, label):
    window.language = language
    names = ['QA', f'QA ({label})', f'qa ({label} 2)', f'QA ({label} 4)']
    saved = [dict(id=f'oc_{i}', name=name, kind='pcloud') for i, name in enumerate(names)]
    window.online_profiles = saved
    window.online_locations()
    dialog = window.online_dialog
    monkeypatch.setattr(dialog, 'work', lambda callback, after: None)
    dialog.reconnect_saved()
    assert dialog.profile['name'] == f'QA ({label} 3)'
    assert dialog.profile['id'] not in {row['id'] for row in saved}
    assert [row['name'] for row in window.online_profiles] == names
    dialog.close()


def test_saved_location_actions_follow_language(window):
    profile = dict(id='oc_saved', name='QA Online', kind='dropbox')
    window.online_profiles = [profile]
    window.online_locations()
    dialog = window.online_dialog
    for language in ('fr', 'ar', 'zh-Hans', 'de', 'en'):
        window.language = language
        window.setLayoutDirection(Qt.RightToLeft if language == 'ar' else Qt.LeftToRight)
        dialog.retranslate_server_fields()
        assert dialog.saved.layoutDirection() == Qt.LeftToRight
        assert dialog.layoutDirection() == window.layoutDirection()
        buttons = (dialog.open_button, dialog.login_button, dialog.edit_button,
                   dialog.disconnect_button, dialog.hide_button)
        if language == 'de':
            expected = ['Im aktiven Bereich öffnen', 'Erneut anmelden', 'Bearbeiten', 'Trennen', 'Verknüpfung entfernen']
        elif language == 'en':
            expected = ['Open in active pane', 'Sign in again', 'Edit', 'Disconnect', 'Remove shortcut']
        else:
            expected = [window.tr_key(key) for key in ('connection_open', 'connection_repair', 'settings_edit_place',
                                                        'connection_disconnect', 'settings_remove_shortcut')]
        assert [button.text() for button in buttons] == expected
        assert dialog.saved.currentData() == profile
    dialog.close()


def test_icloud_web_view_is_explicitly_separate_and_never_saves_authentication(window, app, monkeypatch):
    window.online_locations();dialog=window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('iclouddrive'))
    assert 'keine App-Verbindung' in dialog.icloud_web_button.text()
    assert dialog.icloud_web_button.isFlat() and not dialog.icloud_web_button.autoDefault()
    assert dialog.next_button.text()=='Mit Apple-ID verbinden'
    urls=[]
    monkeypatch.setattr(dialog,'open_browser_url',lambda url:urls.append(url) or True)
    before=list(window.online_profiles)
    dialog.icloud_web_button.click()
    assert urls==['https://www.icloud.com/iclouddrive/']
    assert not dialog.pending and window.online_profiles==before
    dialog.close()


def test_darkmode_checkbox_is_visible_and_persisted(window, app):
    window.location_settings_button.click()
    dialog = window.location_settings_dialog
    checkbox = dialog.theme_checkbox
    assert checkbox.isVisible()
    previous = window.dark
    checkbox.click()
    assert window.dark is not previous
    assert checkbox.isChecked() == window.dark
    assert window.settings.value('dark', type=bool) == window.dark
    dialog.close()


def test_remote_jpg_thumbnails_and_viewer_navigation(window, app, monkeypatch):
    from PySide6.QtGui import QImage, QColor
    from opencommander import filesystem, integrations
    pane = window.panes[0]
    for name, color in [('one.jpg', 'red'), ('two.JPG', 'blue')]:
        image = QImage(100, 50, QImage.Format_RGB32)
        image.fill(QColor(color))
        assert image.save(str(pane.directory / name))
    pane.remote = True
    real_remote = filesystem.remote_location
    monkeypatch.setattr(filesystem, 'remote_location', lambda path: pane.directory == path or pane.directory in path.parents or real_remote(path))
    original_invoke = integrations.invoke
    def invoke(action='list', identifier='', **kwargs):
        if action != 'scan' or Path(identifier) != pane.directory:
            return original_invoke(action, identifier, **kwargs)
        records = []
        for path in pane.directory.iterdir():
            info = path.stat()
            records.append(dict(name=path.name, path=str(path), directory=path.is_dir(),
                                size=info.st_size, modified=info.st_mtime))
        return records
    monkeypatch.setattr(integrations, 'invoke', invoke)
    pane.refresh()
    try:
        wait(app, lambda: pane.proxy.rowCount() == 3 and pane.loading_bar.isHidden())
    except AssertionError:
        raise AssertionError((str(pane.directory), pane.proxy.rowCount(), pane.message.text(), pane.loading_bar.isVisible(), [item.name for item in pane.model.entries], len(window.tasks), window.pool.activeThreadCount()))
    entries = [entry for entry in pane.model.entries if entry.name == 'one.jpg']
    entry = entries[0]
    row = pane.model.entries.index(entry)
    # A view can ask for the icon again after a pending worker slot is freed.
    wait(app, lambda: window.thumbnails.get(entry, pane.model, row) is not None, timeout=15)
    entry = next(item for item in pane.model.entries if item.name == 'one.jpg')
    window.activate(pane)
    window.open_media(entry)
    viewer = window.preview_dialog
    try:
        wait(app, lambda: not viewer.current_image.isNull(), timeout=15)
    except AssertionError:
        raise AssertionError((viewer.message.text(), viewer.closed, viewer.generation, [item.name for item in viewer.entries], len(window.tasks), window.pool.activeThreadCount()))
    assert viewer.current_image.pixelColor(0, 0).red() > 200
    blue_index = next(i for i, item in enumerate(viewer.entries) if item.name == 'two.JPG')
    viewer.step(blue_index - viewer.index)
    try:
        wait(app, lambda: not viewer.current_image.isNull(), timeout=15)
    except AssertionError:
        raise AssertionError((viewer.message.text(), viewer.closed, viewer.generation, [item.name for item in viewer.entries], len(window.tasks), window.pool.activeThreadCount()))
    assert viewer.current_image.pixelColor(0, 0).blue() > 200
    assert viewer.download_progress.isHidden()
    viewer.close()


def test_local_thumbnail_changes_when_replacement_preserves_size_and_mtime(window, app, tmp_path):
    from PySide6.QtGui import QColor, QImage
    pane = window.panes[0]
    photo = pane.directory / 'same.bmp'
    replacement = tmp_path / 'replacement.bmp'
    for file, colour in ((photo, 'red'), (replacement, 'blue')):
        image = QImage(16, 16, QImage.Format_RGB32)
        image.fill(QColor(colour))
        assert image.save(str(file))
    assert photo.stat().st_size == replacement.stat().st_size
    old_info = photo.stat()
    os.utime(replacement, ns=(old_info.st_atime_ns, old_info.st_mtime_ns))
    pane.refresh()
    wait(app, lambda: any(row.path == photo for row in pane.model.entries))
    old_entry = next(row for row in pane.model.entries if row.path == photo)
    cache = window.thumbnails
    old_key = cache.key(old_entry, pane)
    wait(app, lambda: bool(cache.cache.get(old_key)))
    replacement.replace(photo)
    pane.refresh()
    wait(app, lambda: any(row.path == photo and row.file_stamp != old_entry.file_stamp for row in pane.model.entries))
    new_entry = next(row for row in pane.model.entries if row.path == photo)
    assert (new_entry.size, new_entry.modified) == (old_entry.size, old_entry.modified)
    new_key = cache.key(new_entry, pane)
    assert old_key != new_key
    wait(app, lambda: bool(cache.cache.get(new_key)))
    icon = cache.cache[new_key].pixmap(48, 48).toImage()
    assert icon.pixelColor(0, 0) == QColor('blue')


def test_cloud_thumbnail_uses_the_provider_version_and_reuses_it_in_a_new_listing(window, app, monkeypatch):
    from PySide6.QtGui import QColor, QImage
    from opencommander import cloud_read, media
    from opencommander.filesystem import Entry
    pane = window.panes[0]
    pane.remote = True
    monkeypatch.setattr(cloud_read, 'profile_for', lambda *_: dict(id='thumb_test', kind='dropbox'))
    path = pane.directory / 'same.jpg'
    calls = []
    def online(entry, size, cancel, report, *, reader):
        assert reader is not None
        version = entry.cloud_stamp[-1]
        calls.append(version)
        image = QImage(16, 16, QImage.Format_RGB32)
        image.fill(QColor(version))
        return image
    monkeypatch.setattr(media, 'online_image', online)
    entries = [Entry(path.name, path, False, 128, 1700000000, cloud_stamp=('account', 'object', False, 128, 'same', {'md5': version}, version))
               for version in ('red', 'blue')]
    cache = window.thumbnails
    for entry in entries:
        pane.model.replace([entry])
        key = cache.key(entry, pane)
        wait(app, lambda: cache.get(entry, pane.model, 0) is not None)
        icon = cache.cache[key].pixmap(48, 48).toImage()
        assert icon.pixelColor(0, 0) == QColor(entry.cloud_stamp[-1])
    pane.generation += 1
    pane.model.replace([entries[1]])
    index = pane.model.index(0, 0)
    assert pane.model.data(index, Qt.DecorationRole).cacheKey() == cache.cache[key].cacheKey()
    assert calls == ['red', 'blue']


def test_thumbnail_scroll_cancels_offscreen_reads_and_prioritises_visible_rows(window, app, monkeypatch):
    import threading
    from PySide6.QtGui import QColor, QImage
    from opencommander import media
    from opencommander.filesystem import Entry
    pane = window.panes[0]
    pane.remote = True
    entries = [Entry(f'{row:02}.jpg', pane.directory / f'{row:02}.jpg', False, 128) for row in range(48)]
    started, cancelled = [], []
    release = threading.Event()
    def online(entry, size, cancel, report):
        started.append(entry.name)
        report(4, 0)
        while not release.wait(.01):
            if cancel.is_set():
                cancelled.append(entry.name)
                raise RuntimeError('Cancelled')
        image = QImage(16, 16, QImage.Format_RGB32)
        image.fill(QColor('blue'))
        return image
    monkeypatch.setattr(media, 'online_image', online)
    pane.model.replace(entries)
    cache = window.thumbnails
    try:
        wait(app, lambda: len(started) == 2)
        first = set(started)
        assert len(cache.pending) == 2 and all(name < '30.jpg' for name in first)
        wait(app, lambda: pane.thumbnail_status.isVisible())
        assert '%' not in pane.thumbnail_status.text()
        pane.table.scrollToBottom()
        wait(app, lambda: set(cancelled) >= first and len(started) >= 4)
        visible = cache.visible_keys(pane)
        assert all(key in visible for key in cache.pending)
        assert not any(key[0].name in first for key in cache.cache)
        assert any(name >= '30.jpg' for name in started[2:])
    finally:
        release.set()
    wait(app, lambda: not cache.pending and not pane.thumbnail_status.isVisible())


def test_local_thumbnail_can_finish_while_both_online_slots_wait(window, app, monkeypatch):
    from threading import Event
    from PySide6.QtGui import QColor, QImage
    from opencommander import media
    from opencommander.filesystem import Entry

    online, local = window.panes
    online.remote = True
    waiting = [Entry(f'{n}.png', online.directory / f'{n}.png', False, 32) for n in range(3)]
    new_local = Entry('new.png', local.directory / 'new.png', False, 32)
    started = []
    release = Event()

    def image(color):
        result = QImage(16, 16, QImage.Format_RGB32)
        result.fill(QColor(color))
        return result

    def online_image(entry, *args):
        started.append(entry.path)
        assert release.wait(10)
        return image('blue')

    monkeypatch.setattr(media, 'online_image', online_image)
    monkeypatch.setattr(media, 'thumbnail', lambda *args, **kwargs: image('green'))
    cache = window.thumbnails
    try:
        online.model.replace(waiting)
        wait(app, lambda: len(started) == 2)
        local.model.replace([new_local])
        local_key = cache.key(new_local, local)
        wait(app, lambda: cache.cache.get(local_key) is not None)
        assert len(started) == 2
        assert all(key[0] in started for key in cache.pending)
        assert len(cache.pending) == 2
        assert cache.cache[local_key].pixmap(48, 48).toImage().pixelColor(0, 0) == QColor('green')
    finally:
        release.set()
    wait(app, lambda: len(started) == 3 and not cache.pending)


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux mount metadata')
@pytest.mark.parametrize('backend', ['cifs', 'fuse.gvfsd-fuse'])
def test_smb_thumbnail_shares_two_slots_with_cloud(window, app, monkeypatch, backend):
    import threading
    from PySide6.QtGui import QColor, QImage
    from opencommander import cloud_read, filesystem, media
    from opencommander.filesystem import Entry, LinuxMount

    smb, cloud = window.panes
    smb.remote = cloud.remote = True
    share = smb.directory / 'smb-share:server=qa.invalid,share=images' if backend == 'fuse.gvfsd-fuse' else smb.directory
    monkeypatch.setattr(filesystem, 'linux_mounts', lambda: iter([
        LinuxMount(str(smb.directory), backend, '//qa.invalid/images', False, '17', '1', '/'),
    ]))
    smb.smb_thumbnail_mount = filesystem.smb_mount_key(share)
    assert smb.smb_thumbnail_mount is not None
    monkeypatch.setattr(cloud_read, 'profile_for', lambda _, entry:
                        {'kind': 'drive'} if entry.path.parent == cloud.directory else None)
    first, second = [Entry(name, share / name, False, 128) for name in ('a.jpg', 'b.jpg')]
    online = Entry('cloud.jpg', cloud.directory / 'cloud.jpg', False, 128)
    started = []
    release = threading.Event()

    def load_image(entry, size, cancel, report, *, reader=None):
        started.append(entry.name)
        if reader is None and entry.name == first.name:
            assert release.wait(10)
        image = QImage(16, 16, QImage.Format_RGB32)
        image.fill(QColor('blue'))
        return image

    monkeypatch.setattr(media, 'online_image', load_image)
    cache = window.thumbnails
    try:
        smb.model.replace([first, second])
        cloud.model.replace([online])
        wait(app, lambda: cache.key(online, cloud) in cache.cache and first.name in started)
        assert second.name not in started
        assert cache.key(first, smb) in cache.pending
    finally:
        release.set()
    wait(app, lambda: cache.key(second, smb) in cache.cache and not cache.pending)


def test_smb_thumbnail_cache_is_reused_only_within_its_listing(window, app, monkeypatch):
    from PySide6.QtGui import QColor, QImage
    from opencommander import media
    from opencommander.filesystem import Entry

    pane = window.panes[0]
    pane.remote = True
    pane.smb_thumbnail_mount = ('17', 'smb-share:server=qa.invalid,share=images')
    path = pane.directory / 'same.jpg'
    entry = Entry(path.name, path, False, 128, 1700000000,
                  file_stamp=(9, 17, 0o100000, 128, 1700000000000000000, 1700000000000000000))
    colors = iter(('blue', 'magenta'))
    calls = []

    def load_image(*args):
        calls.append(next(colors))
        image = QImage(16, 16, QImage.Format_RGB32)
        image.fill(QColor(calls[-1]))
        return image

    monkeypatch.setattr(media, 'online_image', load_image)
    pane.model.replace([entry])
    cache = window.thumbnails
    previous = cache.key(entry, pane)
    wait(app, lambda: cache.cache.get(previous) is not None)
    assert cache.get(entry, pane.model, 0) is cache.cache[previous]
    pane.generation += 1
    pane.model.replace([entry])
    current = cache.key(entry, pane)
    assert current != previous
    wait(app, lambda: cache.cache.get(current) is not None)
    icon = cache.get(entry, pane.model, 0)
    assert icon.pixmap(48, 48).toImage().pixelColor(0, 0) == QColor('magenta')
    assert calls == ['blue', 'magenta']


@pytest.mark.parametrize('outcome', ['fresh_stamp', 'still_stale', 'leave_during_refresh'])
def test_smb_thumbnail_refreshes_after_a_stale_stamp(window, app, monkeypatch, tmp_path, outcome):
    from dataclasses import replace
    from threading import Event
    from PySide6.QtGui import QColor, QImage
    from opencommander import media, ui
    from opencommander.filesystem import Entry

    pane = window.panes[0]
    root = pane.directory
    pane.remote = True
    mount = ('17', 'smb-share:server=qa.invalid,share=images')
    pane.smb_thumbnail_mount = mount
    monkeypatch.setattr(ui, 'smb_mount_key', lambda directory: mount if directory == root else None)
    old = Entry('same.jpg', root / 'same.jpg', False, 128, file_stamp=(1, 8, 0o100000, 128, 1, 1))
    current = replace(old, modified=2, file_stamp=(1, 8, 0o100000, 128, 2, 2))
    other = tmp_path / 'other'
    other.mkdir()
    marker = other / 'keep.txt'
    marker.write_text('Local selection')
    listing_calls = []
    reads = []
    scan_started = Event()
    release_scan = Event()
    real_listing = ui.listing

    def listing(directory, *args, **kwargs):
        if directory != root:
            return real_listing(directory, *args, **kwargs)
        listing_calls.append(directory)
        scan_started.set()
        if outcome == 'leave_during_refresh':
            assert release_scan.wait(10)
        return [old if outcome == 'still_stale' else current]

    def load_image(entry, *args, **kwargs):
        reads.append(entry.file_stamp)
        if entry.file_stamp == old.file_stamp:
            raise media.MediaVersionChanged()
        image = QImage(16, 16, QImage.Format_RGB32)
        image.fill(QColor('magenta'))
        return image

    monkeypatch.setattr(ui, 'listing', listing)
    monkeypatch.setattr(media, 'online_image', load_image)
    pane.model.replace([old])
    try:
        wait(app, scan_started.is_set)
        if outcome == 'leave_during_refresh':
            pane.navigate(other, select_name=marker.name)
            wait(app, lambda: [entry.path for entry in pane.selected()] == [marker])
            release_scan.set()
            wait(app, lambda: not window.tasks)
            assert pane.directory == other and [entry.path for entry in pane.selected()] == [marker]
            assert reads == [old.file_stamp]
        elif outcome == 'still_stale':
            wait(app, lambda: len(reads) == 2 and not window.thumbnails.pending)
            assert reads == [old.file_stamp, old.file_stamp]
        else:
            cache = window.thumbnails
            wait(app, lambda: cache.cache.get(cache.key(current, pane)) is not None)
            icon = cache.get(current, pane.model, 0)
            assert icon.pixmap(48, 48).toImage().pixelColor(0, 0) == QColor('magenta')
            assert reads == [old.file_stamp, current.file_stamp]
        assert listing_calls == [root]
    finally:
        release_scan.set()


def test_inventory_card_shows_discovered_files_without_false_totals(window, app):
    from opencommander.ui import human_size
    source, destination = window.panes
    job = window.engine.transfers.create([source.directory], destination.directory, 'keep')
    card = window.transfers.add(job)
    card.state = 'running'
    card.metrics = dict(phase='planning', name='next.bin', bytes_done=0, bytes_total=0,
                        files_done=0, files_total=0, scanned_files=37, scanned_bytes=3145728,
                        staged_bytes=1048576)
    card.render()
    assert card.progress.maximum() == 0
    for value in [card.title.text(), card.details.text()]:
        assert '37' in value and human_size(3145728) in value
        assert '%' not in value and '0 / 0' not in value
    assert human_size(1048576) in card.details.text()
    card.state = 'complete'
    window.engine.transfers.delete(job['id'])


def test_copy_progress_has_totals_and_keeps_summary(window, app):
    from PySide6.QtCore import Qt
    left, right = window.panes
    left.table.selectRow(0)
    window.activate(left)
    window.transfer(False)
    wait(app, lambda: not window.busy)
    details = next(iter(window.transfers.cards.values())).details.text()
    assert '100%' in details
    assert '1 / 1' in details
    assert '/s' in details
    assert 'Zeit ' in details or 'Time ' in details
    assert ' s' in details
    assert next(iter(window.transfers.cards.values())).title.isVisible()
    assert (right.directory / 'Grüße.txt').exists()


def test_refresh_keeps_media_neighbors_until_new_listing(window, app, monkeypatch):
    import threading
    import opencommander.ui as ui
    pane = window.panes[0]
    before = list(pane.model.entries)
    released = threading.Event()
    monkeypatch.setattr(ui, 'listing', lambda *args, **kwargs: released.wait(2) and before)
    pane.refresh()
    assert pane.model.entries == before
    released.set()
    wait(app, lambda: not pane.loading_bar.isVisible())


def test_up_selects_previous_folder_after_async_listing(window, app):
    pane = window.panes[0]
    child = pane.directory / 'previous folder'
    child.mkdir()
    pane.navigate(child)
    wait(app, lambda: getattr(pane, 'listed_location', None) == pane.location())
    pane.up()
    wait(app, lambda: bool(pane.selected()))
    assert [entry.path for entry in pane.selected()] == [child]
    assert pane.entry_at(pane.table.currentIndex()).path == child


def test_up_selects_archive_folder_and_archive_file(window, app):
    import zipfile
    pane = window.panes[0]
    archive = pane.directory / 'fixture.zip'
    with zipfile.ZipFile(archive, 'w') as stream:
        stream.writestr('folder/inside/file.txt', 'fixture')
    pane.navigate(pane.directory, archive, 'folder/inside/')
    wait(app, lambda: getattr(pane, 'listed_location', None) == pane.location())
    pane.up()
    wait(app, lambda: bool(pane.selected()))
    assert pane.selected()[0].member == 'folder/inside/'
    pane.navigate(pane.directory, archive)
    wait(app, lambda: getattr(pane, 'listed_location', None) == pane.location())
    pane.up()
    wait(app, lambda: bool(pane.selected()))
    assert pane.selected()[0].path == archive


@pytest.mark.parametrize('suffix', ['.zip', '.tar'])
def test_archive_tree_follows_navigation_visibility_and_refresh(window, app, tmp_path, suffix):
    import io
    import tarfile
    import zipfile

    def write(path, files):
        if suffix == '.zip':
            with zipfile.ZipFile(path, 'w') as stream:
                for name in files:
                    stream.writestr(name, '' if name.endswith('/') else 'fixture')
        else:
            with tarfile.open(path, 'w') as stream:
                for name in files:
                    item = tarfile.TarInfo(name)
                    if name.endswith('/'):
                        item.type = tarfile.DIRTYPE
                        stream.addfile(item)
                    else:
                        item.size = 7
                        stream.addfile(item, io.BytesIO(b'fixture'))

    pane, other = window.panes
    directory = pane.directory
    initial_other = other.location()
    archive = directory / ('Fixture' + suffix)
    write(archive, ('Documents/Long folder/Read me.txt', 'Empty/', '.private/hidden.txt'))
    pane.navigate(directory, archive)
    wait(app, lambda: getattr(pane, 'listed_location', None) == pane.location())
    tree = pane.archive_tree
    model = tree.model()
    root = model.index_for_prefix('')
    assert tree.isVisible() and pane.tree.isHidden()
    assert tree.currentIndex() == root and root.data() == archive.name and tree.isExpanded(root)
    documents = model.index_for_prefix('Documents/')
    empty = model.index_for_prefix('Empty/')
    assert documents.isValid() and empty.isValid() and model.rowCount(empty) == 0
    assert not model.index_for_prefix('.private/').isValid()

    QTest.mouseClick(tree.viewport(), Qt.LeftButton, pos=tree.visualRect(documents).center())
    wait(app, lambda: pane.prefix == 'Documents/' and pane.listed_location == pane.location())
    tree.expand(documents)
    subfolder = model.index_for_prefix('Documents/Long folder/')
    tree.setCurrentIndex(subfolder)
    tree.setFocus()
    QTest.keyClick(tree, Qt.Key_Return)
    wait(app, lambda: pane.prefix == 'Documents/Long folder/' and pane.listed_location == pane.location())
    assert [item.name for item in pane.model.entries] == ['Read me.txt']
    assert tree.currentIndex() == subfolder and other.location() == initial_other
    assert not tree.acceptDrops() and pane.tree.drop_target(pane.tree.viewport().rect().center()) is None

    pane.travel(-1)
    wait(app, lambda: pane.prefix == 'Documents/' and pane.listed_location == pane.location())
    assert tree.currentIndex() == documents and tree.isExpanded(documents)
    pane.travel(1)
    wait(app, lambda: pane.prefix == 'Documents/Long folder/' and pane.listed_location == pane.location())
    assert tree.currentIndex() == subfolder
    pane.travel(-1)
    wait(app, lambda: pane.prefix == 'Documents/' and pane.listed_location == pane.location())
    pane.up()
    wait(app, lambda: pane.listed_location == pane.location())
    window.toggle_hidden()
    wait(app, lambda: model.index_for_prefix('.private/').isValid())
    assert '.private' in [item.name for item in pane.model.entries]
    window.toggle_hidden()
    wait(app, lambda: not model.index_for_prefix('.private/').isValid())
    assert '.private' not in [item.name for item in pane.model.entries]

    replacement = tmp_path / ('replacement' + suffix)
    write(replacement, ('New folder/new.txt',))
    replacement.replace(archive)
    pane.refresh()
    wait(app, lambda: model.index_for_prefix('New folder/').isValid())
    assert not model.index_for_prefix('Documents/').isValid()
    pane.up()
    wait(app, lambda: pane.archive is None and pane.listed_location == pane.location())
    assert tree.isHidden() and pane.tree.isVisible()
    assert [item.path for item in pane.selected()] == [archive]


def test_archive_tree_and_files_normalize_member_paths(window, app):
    import zipfile
    from opencommander.properties_ui import properties

    pane = window.panes[0]
    archive = pane.directory / 'Relative.zip'
    with zipfile.ZipFile(archive, 'w') as stream:
        stream.writestr('./Folder//Child.txt', 'hello')
    pane.path_edit.setText(str(archive) + '!/./Folder')
    pane.navigate_text()
    wait(app, lambda: pane.listed_location == (archive.parent, archive, 'Folder/'))
    entry, = pane.model.entries
    assert entry.member == 'Folder/Child.txt' and pane.prefix == 'Folder/'
    assert pane.archive_tree.currentIndex().data() == 'Folder'
    assert properties(entry)['size'] == 5
    assert window.materialize(entry).read_bytes() == b'hello'
    pane.path_edit.setText(str(archive) + '!/missing/')
    pane.navigate_text()
    wait(app, lambda: pane.retry_loading.isVisible())
    assert 'Archive member missing' in pane.message.text()
    assert not pane.model.entries


def test_archive_tree_ignores_late_snapshot_after_leaving_archive(window, app, monkeypatch):
    import threading
    import zipfile
    from opencommander import ui

    entered, release = threading.Event(), threading.Event()
    original = ui.archive_listing

    def delayed(*args, **kwargs):
        rows = original(*args, **kwargs)
        entered.set()
        assert release.wait(5)
        return rows

    monkeypatch.setattr(ui, 'archive_listing', delayed)
    pane = window.panes[0]
    archive = pane.directory / 'Delayed.zip'
    with zipfile.ZipFile(archive, 'w') as stream:
        stream.writestr('Late/File.txt', 'fixture')
    pane.navigate(pane.directory, archive)
    try:
        wait(app, entered.is_set)
        pane.up()
        wait(app, lambda: pane.archive is None and pane.listed_location == pane.location())
    finally:
        release.set()
    wait(app, lambda: not window.tasks)
    assert pane.tree.isVisible() and pane.archive_tree.isHidden()
    assert pane.archive_tree.model().rowCount() == 0
    assert {entry.name for entry in pane.model.entries} == {'Delayed.zip', 'Grüße.txt'}


def test_copy_keeps_navigation_preview_and_queue_available(window, app):
    import threading
    from PySide6.QtGui import QImage
    pane, target = window.panes
    image = QImage(20, 20, QImage.Format_RGB32)
    image.fill(Qt.red)
    photo = pane.directory / 'photo.jpg'
    image.save(str(photo))
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 2)
    started, release = threading.Event(), threading.Event()
    original = window.engine.transfer
    calls = []
    def slow_transfer(*args):
        calls.append(args)
        if len(calls) == 1:
            started.set()
            assert release.wait(10)
        return original(*args)
    window.engine.transfer = slow_transfer
    try:
        source = pane.directory / 'Grüße.txt'
        window.transfer(paths=[source], directory=target.directory)
        wait(app, started.is_set)
        assert window.busy
        assert window.actions['preview'].isEnabled()
        assert window.actions['search'].isEnabled()
        assert window.actions['info'].isEnabled()
        window.open_entry(next(entry for entry in pane.model.entries if entry.path == photo))
        assert window.preview_dialog.isVisible()
        window.transfer(paths=[photo], directory=target.directory)
        assert len(window.operation_queue) == 1
        assert len(calls) == 1
        assert window.queue_label.text()
        pane.navigate(target.directory)
        wait(app, lambda: getattr(pane, 'listed_location', None) == pane.location())
        assert window.busy
    finally:
        release.set()
    wait(app, lambda: not window.busy and not window.operation_queue)
    assert (target.directory / 'Grüße.txt').exists()
    assert (target.directory / 'photo.jpg').exists()
    assert len(window.engine.history) == 2
    assert not window.queue_label.text()


@pytest.mark.skipif(os.name == 'nt', reason='Linux desktop keyring')
def test_legacy_session_login_persists_after_restart(window, app, monkeypatch):
    from opencommander import online_ui, server_connections as server
    from PySide6.QtWidgets import QInputDialog
    import secrets

    section, options = server.settings('webdav', 'https://example.invalid/test/', 443, 'qa', 'password')
    profile = dict(id='oc_legacy', name='QA WebDAV', kind='webdav', remember_secret=False, **options)
    window.online_profiles = [profile]
    window.save_online_profiles()
    server.write_config(online_ui.private_config(window.state_dir), profile['id'], section)
    store = {}
    def keyring(state, identifier, action, secret=None):
        assert state == window.state_dir and identifier == profile['id']
        if action == 'store':
            store[identifier] = secret
            return True
        assert action == 'lookup'
        return store[identifier]

    monkeypatch.setattr(server, 'keyring', keyring)
    monkeypatch.setattr(server, 'check_webdav', lambda *args: None)
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    monkeypatch.setattr(QInputDialog, 'getText', lambda *args: pytest.fail('Unexpected password prompt'))
    opened = []
    def mount(main, selected, cancel):
        opened.append(server.server_secret(main, selected))
        return window.panes[1].directory

    monkeypatch.setattr(online_ui, 'mount_profile', mount)
    window.open_online_profile(profile)
    dialog = window.online_dialog
    assert dialog.server_form.remember.isChecked()
    secret = secrets.token_urlsafe(20)
    dialog.server_form.secret.setText(secret)
    dialog.next_button.click()
    wait(app, lambda: not dialog.pending and len(opened) == 1)
    assert window.online_profiles[0]['remember_secret']
    assert secret not in dialog.config.read_text() and secret not in window.settings.value('online_profiles')
    restarted = MainWindow(window.state_dir, window.panes[0].directory, window.panes[1].directory)
    try:
        restarted.open_online_profile(restarted.online_profiles[0])
        wait(app, lambda: not restarted.tasks)
        assert opened == [secret, secret]
        assert not getattr(restarted, 'online_dialog', None)
    finally:
        restarted.close()
        dialog.close()


def test_server_form_has_password_key_agent_and_saved_values(window, app):
    from opencommander.online_ui import OnlineDialog
    from opencommander.server_connections import settings, write_config
    dialog = OnlineDialog(window)
    dialog.provider.setCurrentIndex(dialog.provider.findData('sftp'))
    dialog.show()
    assert dialog.server_form.isVisible()
    assert dialog.server_form.port.value() == 22
    from PySide6.QtWidgets import QLineEdit
    assert dialog.server_form.secret.echoMode() == QLineEdit.Password
    assert dialog.server_form.remember.isChecked() == (os.name != 'nt')
    dialog.server_form.mode.setCurrentIndex(dialog.server_form.mode.findData('agent'))
    assert not dialog.server_form.remember.isEnabled() and not dialog.server_form.remember.isChecked()
    dialog.server_form.mode.setCurrentIndex(dialog.server_form.mode.findData('key'))
    assert dialog.server_form.key_row.isVisible()
    dialog.provider.setCurrentIndex(dialog.provider.findData('ftps'))
    assert dialog.server_form.mode.currentData() == 'password'
    assert not dialog.server_form.mode.isEnabled()
    section, extra = settings('sftp', 'nas.example.org', 2222, 'alice', 'password', directory='/data')
    profile = dict(id='oc_fixture', name='Test NAS', kind='sftp', **extra)
    write_config(dialog.config, profile['id'], section)
    window.online_profiles = [profile]
    window.save_online_profiles()
    dialog.reload()
    dialog.edit_saved()
    assert dialog.server_form.host.text() == 'nas.example.org'
    assert dialog.server_form.port.value() == 2222
    assert dialog.server_form.directory.text() == '/data'
    assert not dialog.pending
    dialog.close()


def test_cancel_discards_waiting_operations(window, app):
    import threading
    started, release = threading.Event(), threading.Event()
    following = []
    def slow():
        started.set()
        assert release.wait(10)
    try:
        window.run_operation(slow)
        wait(app, started.is_set)
        window.run_operation(lambda: following.append('must not run'))
        assert len(window.operation_queue) == 1
        window.cancel_button.click()
        assert window.engine.cancel.is_set()
        assert not window.operation_queue
    finally:
        release.set()
    wait(app, lambda: not window.busy)
    assert not following


def test_startup_cloud_uses_direct_listing_and_can_be_cancelled(tmp_path, app, monkeypatch):
    import threading
    from PySide6.QtCore import QSettings
    from opencommander import online_ui, ui
    from opencommander.filesystem import Entry
    state = tmp_path / 'state'; state.mkdir()
    local = tmp_path / 'local'; local.mkdir()
    profile = dict(id='oc_fixture', name='OneDrive fixture', kind='onedrive')
    root = online_ui.mount_path(state, profile['id'])
    settings = QSettings(str(state / 'settings.ini'), QSettings.IniFormat)
    import json
    settings.setValue('online_profiles', json.dumps([profile]))
    settings.setValue('pane1', str(root)); settings.setValue('pane2', str(local)); settings.sync()
    original_remote = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path) == root or root in Path(path).parents or original_remote(path))
    started = threading.Event()
    def stalled(main, row, directory, cancel):
        started.set()
        assert cancel.wait(5)
        raise RuntimeError('Cancelled fixture')
    monkeypatch.setattr(online_ui, 'list_cloud', stalled)
    main = MainWindow(state)
    main.show()
    try:
        wait(app, started.is_set)
        pane = main.panes[0]
        assert pane.loading_bar.isVisible()
        from PySide6.QtCore import QTimer
        original_clock = time.monotonic
        with monkeypatch.context() as patch:
            patch.setattr(ui.time, 'monotonic', lambda: original_clock() + 60)
            for timer in pane.findChildren(QTimer):
                if timer.isActive() and not timer.isSingleShot() and timer.interval() == 250:
                    timer.timeout.emit()
        assert pane.load_cancel.is_set()
        assert 'antwortet nicht' in pane.message.text()
        assert pane.retry_loading.isVisible()
        pane.navigate(local)
        wait(app, lambda: getattr(pane, 'listed_location', None) == pane.location())
        assert not pane.loading_bar.isVisible()
        assert not main.busy
    finally:
        main.close()
        wait(app, lambda: not main.isVisible(), timeout=20)
        main.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)


@pytest.mark.parametrize('cut', [False, True])
def test_context_clipboard_uses_clicked_row_and_blank_space(window, app, monkeypatch, cut):
    from PySide6.QtCore import QPoint, QTimer
    from PySide6.QtWidgets import QInputDialog

    left, right = window.panes
    source, control = left.directory / 'QA.txt', right.directory / 'control.txt'
    source.write_bytes(b'clipboard payload')
    control.write_bytes(b'keep this')
    left.refresh()
    right.refresh()
    wait(app, lambda: left.proxy.rowCount() == 2 and right.proxy.rowCount() == 1)

    def menu_at(pane, point, key):
        selected = []
        def inspect():
            menu = app.activePopupWidget()
            if menu:
                for action in menu.actions():
                    if action.text() == window.tr_key(key) and action.isEnabled():
                        selected.append(action)
                    if action.menu() and window.actions['new_folder'] in action.menu().actions() and key == 'new_folder':
                        selected.append(window.actions['new_folder'])
                menu.close()
        QTimer.singleShot(0, inspect)
        pane.table.context_menu(point)
        assert len(selected) == 1 and window.active is pane
        selected[0].trigger()

    row = next(i for i in range(2) if left.entry_at(left.proxy.index(i, 0)).path == source)
    left.table.selectRow(1 - row)
    window.activate(right)
    menu_at(left, left.table.visualRect(left.proxy.index(row, 0)).center(),
            'clipboard_cut_files' if cut else 'clipboard_copy_files')
    assert [item.path for item in left.selected()] == [source]
    right.table.selectRow(0)
    menu_at(right, right.table.visualRect(right.proxy.index(0, 0)).center(), 'clipboard_paste_files')
    destination = right.directory / source.name
    wait(app, lambda: not window.busy and destination.exists() and right.proxy.rowCount() == 2)
    assert destination.read_bytes() == b'clipboard payload' and source.exists() != cut
    assert (left.directory / 'Grüße.txt').read_text() == 'Hello from OpenCommander'
    right.table.selectRow(0)
    point = QPoint(5, right.table.viewport().height() - 3)
    assert not right.table.indexAt(point).isValid()
    monkeypatch.setattr(QInputDialog, 'getText', lambda *_a, **_kw: ('QA folder', True))
    menu_at(right, point, 'new_folder')
    assert not right.selected()
    wait(app, lambda: not window.busy and (right.directory / 'QA folder').is_dir())
    assert control.read_bytes() == b'keep this' and not (left.directory / 'QA folder').exists()


def test_online_actions_offer_selected_row_clipboard_commands(window, app, cloud_tree_fixture):
    from PySide6.QtCore import QTimer

    left, right = window.panes
    root = cloud_tree_fixture[0]
    left.navigate(root)
    wait(app, lambda: left.listed_location == left.location() and left.proxy.rowCount() == 2)
    row = next(i for i in range(2) if left.entry_at(left.proxy.index(i, 0)).name == 'Datei.txt')
    left.table.selectRow(row)
    window.activate(right)
    commands = []
    def inspect():
        for action in left.connection_menu.actions():
            if action.text() == window.tr_key('connection_selection') and action.menu():
                commands.extend(item.text() for item in action.menu().actions())
        left.connection_menu.close()
    QTimer.singleShot(0, inspect)
    left.connection_actions.showMenu()
    assert window.active is left and [entry.name for entry in left.selected()] == ['Datei.txt']
    for key in ('clipboard_copy_files', 'clipboard_cut_files', 'clipboard_paste_files'):
        assert commands.count(window.tr_key(key)) == 1


def test_blank_space_context_menu_activates_pane_and_offers_folder_actions(window, app, monkeypatch):
    from PySide6.QtWidgets import QMenu
    from PySide6.QtCore import QPoint
    pane=window.panes[1]
    actions=[]
    from opencommander import ui
    menus=[]
    class Menu:
        def __init__(self,parent):
            self.real=QMenu(parent)
            menus.append(self)
        def __getattr__(self,name):
            return getattr(self.real,name)
        def exec(self,*args):
            actions.extend(self.real.actions())
    monkeypatch.setattr(ui,'QMenu',Menu)
    point=QPoint(10,pane.table.viewport().height()-2)
    assert not pane.table.indexAt(point).isValid()
    pane.table.context_menu(point)
    assert window.active is pane
    new=next(action.menu() for action in actions if action.text() in ('Neu','New'))
    assert window.actions['new_folder'] in new.actions()
    assert window.actions['new_file'] in new.actions()
    assert any(action.text() in ('Einfügen','Paste') for action in actions)
    assert any(action.text()==window.tr_key('refresh') for action in actions)
    assert window.actions['trash'] not in actions


@pytest.mark.parametrize('folder', [False, True])
def test_local_creation_menu_action_supports_undo(window, app, monkeypatch, folder):
    from PySide6.QtWidgets import QInputDialog
    action = window.actions['new_folder' if folder else 'new_file']
    name = 'Notizen' if folder else 'Notizen.txt'
    assert action in window.new_menu_button.menu().actions()
    monkeypatch.setattr(QInputDialog, 'getText', lambda *_a, **_kw: (name, True))
    done = QSignalSpy(window.operation_finished)
    action.trigger()
    wait(app, lambda: done.count() == 1)
    assert done.at(0)[0] is None
    target = window.active.directory / name
    if folder:
        assert target.is_dir() and not list(target.iterdir())
    else:
        assert target.read_bytes() == b''
    window.actions['undo'].trigger()
    wait(app, lambda: done.count() == 2)
    assert done.at(1)[0] is None
    assert not target.exists()


@pytest.mark.parametrize(('folder', 'scenario'), [
    (folder, scenario)
    for folder in (False, True)
    for scenario in ('create', 'occupied', 'late_conflict', 'resume', 'undo_replaced', 'cancel')
] + [(True, 'undo_child'), (True, 'resume_removed'), (True, 'local_child_before_confirmation')]
  + [(folder, 'occupied_' + kind) for folder in (False, True) for kind in ('drive', 'iclouddrive')])
def test_cloud_creation_requires_provider_confirmation_and_exclusive_name(window, app, monkeypatch, folder, scenario):
    from PySide6.QtWidgets import QInputDialog
    from opencommander import cloud_trash, online_ui, resumable_copy, transfer_store, ui
    from opencommander.filesystem import Entry
    from opencommander.operations import FileEngine

    kind = scenario.removeprefix('occupied_') if scenario.startswith('occupied_') else 'onedrive'
    if scenario.startswith('occupied_'):
        scenario = 'occupied'
    profile = dict(id='oc_newfile', name=kind + ' test', kind=kind)
    window.online_profiles = [profile]
    window.save_online_profiles()
    online_ui.private_config(window.state_dir).write_text(f'[oc_newfile]\ntype = {kind}\n')
    mount = online_ui.mount_path(window.state_dir, profile['id'])
    mount.mkdir(parents=True)
    target = mount / ('Notizen' if folder else 'Notizen.txt')
    action = 'new_folder' if folder else 'new_file'
    restarting = scenario in ('resume', 'resume_removed')
    visible = not restarting
    other_id = False
    remote_child = False
    occupied_name = target.name.upper() if kind == 'onedrive' else target.name
    collisions = [dict(Name=occupied_name, Path=occupied_name, ID='prior', IsDir=False, Size=5)]

    def assert_empty():
        if folder:
            assert target.is_dir() and not list(target.iterdir())
        else:
            assert target.read_bytes() == b''

    def rows():
        if scenario == 'occupied':
            return collisions
        if visible:
            items = published_provider_rows(mount)
            if other_id:
                for row in items:
                    row['ID'] = 'replacement'
            return items
        return []

    def query(command, *_args, **_kwargs):
        if folder and command[-1] == 'oc_newfile:' + target.name and '--recursive' in command:
            if remote_child:
                return [dict(Name='Fremd.txt', Path='Fremd.txt', ID='child', IsDir=False, Size=5)]
            if scenario == 'local_child_before_confirmation':
                return []
            return published_provider_rows(target, recursive=True)
        assert command[-1] == 'oc_newfile:'
        return rows()

    def list_cloud(*_args):
        return [Entry(row['Name'], mount / row['Name'], row['IsDir'], row['Size']) for row in rows()]

    local_mount = transfer_store.mount_identity
    identity = dict(root=str(mount), filesystem='fuse.rclone', device='oc_newfile:')

    def mount_for(path):
        return identity if Path(path).is_relative_to(mount) else local_mount(path)

    monkeypatch.setattr(transfer_store, 'mount_identity', mount_for)
    monkeypatch.setattr(resumable_copy, 'mount_identity', mount_for)
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path).is_relative_to(mount))
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *_: mount)
    monkeypatch.setattr(online_ui, 'list_cloud', list_cloud)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    monkeypatch.setattr(QInputDialog, 'getText', lambda *_a, **_kw: (target.name, True))
    publish = FileEngine.report_transfer

    def report(engine, phase, name=''):
        if phase == 'publishing' and scenario == 'late_conflict':
            target.write_bytes(b'other client')
        if phase == 'verifying_provider' and scenario == 'local_child_before_confirmation':
            (target / 'Fremd.txt').write_bytes(b'other client')
        publish(engine, phase, name)

    monkeypatch.setattr(FileEngine, 'report_transfer', report)
    window.panes[0].navigate(mount)
    window.transfers_paused = scenario == 'cancel'
    finished = QSignalSpy(window.operation_finished)
    window.actions[action].trigger()
    if scenario == 'cancel':
        wait(app, lambda: len(window.engine.transfers.jobs()) == 1)
        job, = window.engine.transfers.jobs()
        source = Path(job['sources'][0])
        assert not source.exists()
        window.transfers.cancel_one(job['id'])
        wait(app, lambda: not window.engine.transfers.jobs())
        assert not target.exists() and not source.exists() and not window.engine.history
        return

    wait(app, lambda: finished.count() == 1)
    if scenario == 'occupied':
        assert 'already in use' in str(finished.at(0)[0])
        assert not target.exists() and not window.engine.transfers.jobs()
        assert not window.engine.history
        return
    if scenario == 'late_conflict':
        assert 'already in use' in str(finished.at(0)[0])
        job, = window.engine.transfers.jobs()
        assert target.read_bytes() == b'other client' and not window.engine.history
        window.transfers.cancel_one(job['id'])
        wait(app, lambda: not window.engine.transfers.jobs())
        assert not Path(job['sources'][0]).exists() and target.read_bytes() == b'other client'
        return
    if scenario == 'local_child_before_confirmation':
        assert finished.at(0)[0] is not None and not window.engine.history
        job, = window.engine.transfers.jobs()
        assert job['status'] == 'blocked' and (target / 'Fremd.txt').read_bytes() == b'other client'
        return

    active = window
    if restarting:
        assert finished.at(0)[0] is not None
        assert_empty()
        job, = window.engine.transfers.jobs()
        assert job['status'] == 'blocked' and not window.engine.history
        if folder:
            assert job['errors'][-1]['key'] == 'transfer_error_onedrive_folder_unverified'
            card = window.transfers.cards[job['id']]
            assert window.tr_key('transfer_error_onedrive_folder_unverified') in card.render()
        inode = target.stat().st_ino
        window.close()
        wait(app, lambda: not window.isVisible())
        visible = True
        active = MainWindow(window.state_dir, mount, window.panes[1].directory)
        active.show()
    else:
        assert finished.at(0)[0] is None

    try:
        if restarting:
            wait(app, lambda: job['id'] in active.transfers.cards)
            resumed = QSignalSpy(active.operation_finished)
            if scenario == 'resume_removed':
                target.rmdir()
            active.transfers.resume_one(job['id'])
            wait(app, lambda: resumed.count() == 1)
            if scenario == 'resume_removed':
                assert resumed.at(0)[0] is not None and not target.exists()
                assert active.engine.transfers.get(job['id'])['status'] == 'blocked'
                assert not active.engine.history
                return
            if error := resumed.at(0)[0]:
                raise error
            assert target.stat().st_ino == inode
            assert not Path(job['sources'][0]).exists()
        assert not active.engine.transfers.jobs()
        assert_empty()
        operation, = active.engine.history
        assert operation['label'] == ('mkdir' if folder else 'new_file')
        assert operation['records'][0]['source'] == str(target)
        assert operation['records'][0]['cloud_creation']['stamps']['.'][1] == 'published:' + str(target)
        assert any(active.tr_key(action) in card.title.text() for card in active.transfers.cards.values())
        wait(app, lambda: any(entry.path == target for entry in active.panes[0].model.entries))
        undo = QSignalSpy(active.operation_finished)
        other_id = scenario == 'undo_replaced'
        remote_child = scenario == 'undo_child'
        active.actions['undo'].trigger()
        wait(app, lambda: undo.count() == 1)
        blocked = other_id or remote_child
        assert (undo.at(0)[0] is not None) == blocked
        assert target.exists() == blocked
        assert bool(active.engine.history) == blocked
        if not blocked:
            wait(app, lambda: all(entry.path != target for entry in active.panes[0].model.entries))
    finally:
        if active is not window:
            active.close()
            wait(app, lambda: not active.isVisible())
            active.deleteLater()


def test_zip_has_archive_icon_type_and_opens_in_pane(window, app):
    import zipfile
    pane=window.panes[0]
    path=pane.directory/'Daten.ZIP'
    with zipfile.ZipFile(path,'w') as archive:archive.writestr('inside.txt','test')
    pane.refresh();wait(app,lambda:any(row.name==path.name for row in pane.model.entries))
    row=next(i for i,e in enumerate(pane.model.entries) if e.name==path.name)
    assert pane.model.data(pane.model.index(row,2)).startswith('Archiv')
    assert pane.model.data(pane.model.index(row,0),Qt.DecorationRole).cacheKey()==pane.model.archive_icon.cacheKey()
    pane.table.selectRow(pane.proxy.mapFromSource(pane.model.index(row,0)).row())
    window.activate(pane);window.open_selected()
    wait(app,lambda:pane.archive==path and any(e.name=='inside.txt' for e in pane.model.entries))


def test_finished_card_keeps_unknown_bytes_separate_from_file_count(window, app):
    left, right = window.panes
    job = window.engine.transfers.create([left.directory / 'Grüße.txt'], right.directory, 'keep')
    card = window.transfers.add(job)
    card.state = 'complete'
    card.metrics = dict(phase='complete', name='Grüße.txt', bytes_unknown=True, bytes_done=0,
                        bytes_total=0, files_done=1, files_total=1)
    details = card.render()
    for text in (card.title.text(), details):
        assert '1 / 1' in text and '100%' in text and '0 B' not in text
    assert '—' in details and card.progress.value() == 100
    window.engine.transfers.delete(job['id'])


@pytest.mark.parametrize('mixed', [False, True])
def test_directory_estimate_compares_actual_file_and_byte_progress(window, app, mixed):
    from opencommander.transfer_store import guards_for
    left, right = (pane.directory for pane in window.panes)
    source = left / 'estimate'
    source.mkdir()
    for index in range(8):
        (source / str(index)).write_bytes(bytes([index]) * (65536 if mixed and index == 7 else 128))
    engine = window.engine
    job = engine.transfers.create([source], right, 'keep', guards_for([source, right]))
    card = window.transfers.add(job)
    samples = []
    engine.metrics_report = samples.append
    engine.transfer(job['sources'], job['directory'], False, job['conflict'], job['id'])
    for path in source.iterdir():
        assert (right / source.name / path.name).read_bytes() == path.read_bytes()
    halfway = next(v for v in samples if v['phase'] == 'copying' and v['files_done'] == 4)
    card.metrics = halfway
    card.state = 'running'
    label = window.tr_key('transfer_remaining')
    card.started = time.monotonic() - 2
    details = card.render()
    assert '/s' in details and (label in details) == (not mixed)
    card.started -= 4
    assert label not in card.render()
    card.metrics = dict(halfway, phase='verifying')
    assert label not in card.render()
    card.metrics = dict(halfway, bytes_done=halfway['bytes_total'], files_done=8)
    card.render()
    assert card.progress.value() == 99
    card.state = 'complete'
    card.started = None
    assert label not in card.render() and card.progress.value() == 100
    engine.transfers.delete(job['id'])


def test_directory_estimate_excludes_prior_run_and_waits_for_progress():
    from opencommander.transfers_ui import CopyEstimate
    estimate = CopyEstimate()
    metrics = dict(phase='copying', bytes_done=600, bytes_resumed=400, bytes_total=800,
                   files_done=6, files_resumed=4, files_total=8)
    assert estimate.remaining(metrics, .5, 400) is None
    assert estimate.remaining(dict(metrics, files_resumed=5), 2, 100) is None
    assert estimate.remaining(metrics, 2, 100) == 2
    assert estimate.remaining(dict(metrics, files_total=10), 2, 100) == 2
    assert estimate.remaining(dict(metrics, files_total=11), 2, 100) is None
    assert estimate.remaining(metrics, 4, 50) is None
    assert estimate.remaining(dict(metrics, bytes_done=650), 5, 50) == 3


def test_cloud_folder_progress_accounts_for_files_and_bytes(window, app):
    source=window.panes[0].directory/'QA folder'
    job=window.engine.transfers.create([source],window.panes[1].directory,'keep')
    job['cloud_target']={'scope': {'kind': 'onedrive'}}
    card=window.transfers.add(job)
    card.state='running'
    metrics=dict(phase='copying',name='00-large.bin',bytes_done=1048861,bytes_total=1049411,
                 files_done=14,files_total=37)
    card.metrics=metrics
    card.render()
    assert card.progress.value()==37 and '37%' in card.title.text()

    card.metrics=dict(metrics,phase='verifying_provider',bytes_done=1049411,files_done=37,
                      provider_bytes_checked=1048861,provider_files_checked=14)
    details=card.render()
    assert card.progress.value()==37 and '37%' in card.title.text() and '14 / 37' in details
    card.metrics=dict(card.metrics,provider_bytes_checked=1049411,provider_files_checked=37)
    card.render()
    assert card.progress.value()==99
    card.state='complete'
    card.render()
    assert card.progress.value()==100

    card.state='running'
    card.metrics=dict(card.metrics,bytes_done=0,bytes_total=0,provider_bytes_checked=0,provider_files_checked=14)
    assert '14 / 37' in card.render()
    assert card.progress.value()==37
    window.engine.transfers.delete(job['id'])
    card.state='cancelled'
    window.transfers.clear_completed()


def test_provider_verification_does_not_show_completion_before_settled_target(window, monkeypatch):
    from opencommander import operations, provider_mounts

    source = window.panes[0].directory / 'Grüße.txt'
    target = window.panes[1].directory / source.name
    data = b'QA provider verification' * 65536
    source.write_bytes(data)
    target.write_bytes(data)
    engine = window.engine
    job = engine.transfers.create([source], target.parent, 'keep')
    card = window.transfers.add(job)
    card.state = 'running'
    engine.bytes_done = len(data)
    engine.transfer_metrics = dict(phase='verifying', name=target.name, bytes_total=len(data),
                                   bytes_done=len(data), files_total=1, files_done=1)
    original = operations.safe_snapshot
    snapshots, samples = [], []

    def snapshot(*args, **kwargs):
        snapshots.append(original(*args, **kwargs))
        return 'pending metadata' if len(snapshots) == 1 else snapshots[-1]

    def observe(metrics):
        card.metrics = metrics
        card.render()
        samples.append((metrics['verify_bytes_checked'], card.progress.value()))

    monkeypatch.setattr(provider_mounts, 'provider_mount',
                        lambda path: (target.parent, 'QA') if path == target else None)
    monkeypatch.setattr(operations, 'safe_snapshot', snapshot)
    monkeypatch.setattr(engine, 'metrics_report', observe)
    operation = engine.begin('copy')
    try:
        engine.record(operation, source, target, 'copy', cancellable=True)
        assert len(snapshots) == 3 and operation['records'][0]['snapshot'] == snapshots[-1]
        assert samples[-1][0] == 3 * len(data)
        assert all(a[0] < b[0] and a[1] <= b[1] for a, b in zip(samples, samples[1:]))
        assert max(percent for _, percent in samples) < 100
        engine.finish(operation)
        card.state = 'complete'
        engine.report_transfer('complete', target.name)
        assert card.progress.value() == 100 and target.read_bytes() == data
    finally:
        engine.transfer_metrics = None
        engine.transfers.delete(job['id'])


@pytest.mark.parametrize("cloud_source", [False, True])
def test_transfer_verification_shows_its_own_progress_instead_of_stuck_99(window, app, cloud_source):
    window.change_language('en')
    job=window.engine.transfers.create([window.panes[0].directory/'Grüße.txt'],window.panes[1].directory,'keep')
    if cloud_source:
        job['cloud_sources'] = {job['sources'][0]: {'scope': {'kind': 'onedrive'}}}
    card=window.transfers.add(job)
    card.state='running'
    card.metrics=dict(phase='verifying',name='Grüße.txt',bytes_done=1024,bytes_total=1024,
                      files_done=1,files_total=1,verify_bytes_checked=512)
    card.render()
    assert card.progress.value()==50 and '50%' in card.title.text()
    assert '99%' not in card.title.text() and window.tr_key('phase_verifying') in card.title.text()
    card.metrics=dict(card.metrics,verify_bytes_checked=1024);card.render()
    assert card.progress.value() == (99 if cloud_source else 100)
    if cloud_source:
        card.metrics = dict(card.metrics, phase='copying')
        card.set_minimized(False)
        assert '0 / 1' in card.render() and card.progress.value() == 99
        card.state = 'complete'
        card.metrics = dict(card.metrics, phase='complete')
        assert '1 / 1' in card.render() and card.progress.value() == 100
        card.state = 'running'
    card.metrics = dict(card.metrics, phase='publishing')
    details = card.render()
    assert card.progress.maximum() == 0 and window.tr_key('phase_publish') in details
    window.engine.transfers.delete(job['id']);card.state='cancelled'
    window.transfers.clear_completed()


def test_resuming_cloud_folder_keeps_job_progress_separate_from_saved_file_checks(window):
    window.change_language('en')
    left, right = (pane.directory for pane in window.panes)
    source = left / 'Online folder'
    job = window.engine.transfers.create([source], right, 'keep')
    job['cloud_sources'] = {str(source): {'scope': {'kind': 'onedrive'}}}
    card = window.transfers.add(job)
    card.state = 'running'
    card.metrics = dict(phase='resuming', name='first.bin', bytes_done=4, bytes_total=16,
                        files_done=1, files_total=2, resume_files_total=1, resume_files_checked=1,
                        resume_bytes_total=4, resume_bytes_checked=4)
    card.set_minimized(False)
    assert '1 / 2' in card.render()
    assert card.progress.value() == 25
    card.metrics = dict(card.metrics, bytes_done=16, files_done=2)
    card.set_minimized(True)
    card.render()
    assert '99%' in card.title.text() and card.progress.value() == 99
    card.state = 'complete'
    card.metrics = dict(card.metrics, phase='complete')
    card.render()
    assert card.progress.value() == 100
    window.engine.transfers.delete(job['id'])
    card.state = 'cancelled'
    window.transfers.clear_completed()


def test_cloud_download_details_separate_writes_and_verification(window):
    window.change_language('en')
    left, right = (pane.directory for pane in window.panes)
    source = left / 'Online folder'
    job = window.engine.transfers.create([source], right, 'keep')
    job['cloud_sources'] = {str(source): {'scope': {'kind': 'onedrive'}}}
    card = window.transfers.add(job)
    card.state = 'running'
    card.started = time.monotonic() - 60
    card.set_minimized(False)
    checked = window.tr_key('transfer_checked')
    counters = dict(name='second.bin', bytes_done=1024, bytes_total=4096,
                    files_done=1, files_total=2, download_destination=True)
    card.metrics = dict(counters, phase='downloading_cloud', download_bytes=3072, download_total=3072,
                        destination_write_rate=4096)
    assert '3.0 KiB / 3.0 KiB' in card.render() and '/s' not in card.details.text()
    card.metrics = dict(counters, phase='copying', destination_write_rate=0)
    assert '/s' not in card.render()
    card.metrics = dict(counters, phase='copying', destination_write_rate=4096)
    assert '4.0 KiB/s' in card.render()
    card.metrics = dict(counters, phase='checking_partial', partial_written_total=3072,
                        partial_bytes_checked=1024, partial_bytes_total=2048)
    details = card.render()
    assert 'Already copied · 3.0 KiB / 4.0 KiB' in details
    assert f'{checked} · 1.0 KiB / 2.0 KiB' in details and '/s' not in details

    final = dict(counters, bytes_done=4096, files_done=2)
    card.metrics = dict(final, phase='verifying', verify_bytes_checked=4096, verify_bytes_total=4096)
    assert f'{checked} · 4.0 KiB / 4.0 KiB' in card.render() and card.progress.value() == 99
    card.metrics = dict(final, phase='verifying_metadata', verify_entries_checked=3, verify_entries_total=3)
    assert f'{checked} · 3 / 3 {window.tr_key("items")}' in card.render() and card.progress.value() == 99
    card.metrics = dict(final, phase='publishing')
    card.render()
    assert card.progress.maximum() == 100 and card.progress.value() == 99
    card.state = 'complete'
    card.metrics = dict(final, phase='complete')
    card.render()
    assert card.progress.value() == 100
    window.engine.transfers.delete(job['id'])
    card.state = 'cancelled'
    window.transfers.clear_completed()


def test_receipt_folder_wait_keeps_reservation_and_other_pane_available(window, app, monkeypatch, tmp_path):
    from contextlib import contextmanager
    from threading import Event
    from types import SimpleNamespace
    from opencommander import operations

    window.change_language('en')
    left, right = window.panes
    source = left.directory / 'QA folder'
    leaf = source / 'Ordner-日本語'
    leaf.mkdir(parents=True)
    (leaf / 'inside.txt').write_bytes(b'Inside')
    (source / 'outside.txt').write_bytes(b'Outside')
    target = right.directory / source.name
    other = tmp_path / 'independent'
    other.mkdir()
    (other / 'marker.txt').write_bytes(b'Control')
    entered, release = Event(), Event()
    snapshot = operations.safe_snapshot

    def held_snapshot(path, *args, **kwargs):
        access = kwargs.get('folder_access')
        if path == target and access:
            @contextmanager
            def hold_folder(folder):
                with access(folder):
                    if folder == target / leaf.name:
                        entered.set()
                        assert release.wait(15)
                    yield

            kwargs['folder_access'] = hold_folder
        return snapshot(path, *args, **kwargs)

    monkeypatch.setattr(operations, 'safe_snapshot', held_snapshot)
    try:
        window.transfer(paths=[source], directory=right.directory)
        wait(app, entered.is_set)
        card, = window.transfers.cards.values()
        card.minimize.setChecked(True)
        card.render()
        assert 'Checking destination folder' in card.title.text() and leaf.name in card.title.text()
        card.minimize.setChecked(False)
        assert str(target / leaf.name) in card.render()
        assert not window.transfers.can_run_file_action(SimpleNamespace(reserved=[(target / leaf.name, True)]))
        assert window.transfers.can_run_file_action(SimpleNamespace(reserved=[(other, True)]))
        right.navigate(other)
        wait(app, lambda: right.listed_location == right.location()
             and [entry.name for entry in right.model.entries] == ['marker.txt'])
        assert card.state == 'running'
        assert not any(item.get('records') for item in window.engine.history)
    finally:
        release.set()
    wait(app, lambda: card.state == 'complete' and not window.busy)
    assert 'Checking destination folder' not in card.render()
    assert len([item for item in window.engine.history if item.get('records')]) == 1
    for folder in (source, target):
        assert (folder / leaf.name / 'inside.txt').read_bytes() == b'Inside'
        assert (folder / 'outside.txt').read_bytes() == b'Outside'


def test_transfer_card_keeps_folder_wait_active_until_access_returns(window, app):
    import time

    window.change_language('en')
    engine = window.engine
    source = window.panes[0].directory / 'Grüße.txt'
    directory = window.panes[1].directory
    folder = directory / 'QA 日本語'
    job = engine.transfers.create([source], directory, 'keep')
    card = window.transfers.add(job)
    card.engine = engine
    card.state = 'running'
    card.started = time.monotonic() - 8
    try:
        card.minimize.setChecked(True)
        with engine.checking_folder(folder, 'destination'):
            engine.folder_check = 'destination', folder, time.monotonic() - 2
            card.render()
            assert 'Checking destination folder · Waiting 2 s · QA 日本語' in card.title.text()

            card.state = 'pausing'
            card.pause_requested_at = time.monotonic()
            engine.folder_check = 'destination', folder, time.monotonic() - 4
            card.minimize.setChecked(False)
            details = card.render()
            assert 'Checking destination folder · Waiting 4 s' in details
            assert str(folder) in details
            assert 'Preparing pause' in details
            assert 'folder_check' not in engine.transfers.get(job['id'])

        card.state = 'paused'
        card.started = None
        assert 'Checking destination folder' not in card.render()
        card.state = 'running'
        with engine.checking_folder(folder, 'source'):
            assert 'Checking source folder' in card.render()
        assert 'Checking source folder' not in card.render()
    finally:
        card.engine = None
        engine.transfers.delete(job['id'])
        card.state = 'cancelled'
        window.transfers.clear_completed()


@pytest.mark.parametrize('format,suffix', [('ustar','.tar'),('7zip','.7z')])
def test_native_archive_opens_in_pane_and_materializes_member(window, app, format, suffix):
    import libarchive
    from PySide6.QtWidgets import QTextEdit

    pane = window.panes[0]
    archive_path = pane.directory / ('fixture' + suffix)
    with libarchive.file_writer(str(archive_path), format) as writer:
        writer.add_file_from_memory('folder/hello.txt', 5, b'hello')
    pane.refresh()
    wait(app, lambda: any(entry.path == archive_path for entry in pane.model.entries))
    pane.open_entry(next(entry for entry in pane.model.entries if entry.path == archive_path))
    wait(app, lambda: pane.archive == archive_path and pane.proxy.rowCount() == 1)
    pane.open_entry(pane.model.entries[0])
    wait(app, lambda: bool(pane.model.entries) and pane.model.entries[0].member == 'folder/hello.txt')
    pane.table.selectRow(0)
    window.info()
    info = window.properties_dialog
    wait(app, lambda: '5 Bytes' in info.details.toPlainText())
    assert suffix[1:].upper() in info.details.toPlainText()
    assert 'Schreibgeschützt: Ja' in info.details.toPlainText()
    info.close()
    window.preview_selected()
    wait(app, lambda: getattr(window, 'preview_dialog', None) is not None)
    dialog = window.preview_dialog
    view = dialog.findChild(QTextEdit)
    wait(app, lambda: view.toPlainText() == 'hello')
    cache = window.state_dir / 'previews'
    assert next(cache.glob('*/hello.txt')).read_bytes() == b'hello'
    dialog.close()
    wait(app, lambda: not list(cache.iterdir()))
    assert window.actions['extract'].isVisible()


def test_archive_image_preview_steps_and_cleans_copies(window, app, tmp_path):
    import zipfile
    from PySide6.QtGui import QColor, QImage
    from opencommander.operations import SafetyError

    pane = window.panes[0]
    container = pane.directory / 'Images.zip'
    with zipfile.ZipFile(container, 'w') as archive:
        for name, colour in [('01.png', 'red'), ('02.png', 'blue')]:
            image = QImage(12, 12, QImage.Format_RGB32)
            image.fill(QColor(colour))
            original = tmp_path / name
            assert image.save(str(original))
            archive.write(original, name)
    archive_bytes = container.read_bytes()
    pane.refresh()
    wait(app, lambda: any(entry.path == container for entry in pane.model.entries))
    pane.open_entry(next(entry for entry in pane.model.entries if entry.path == container))
    wait(app, lambda: pane.archive == container and pane.proxy.rowCount() == 2)
    pane.table.selectRow(0)
    first, = pane.selected()
    assert all(not window.actions[key].isEnabled() for key in ('move', 'rename', 'trash', 'zip', 'new_folder', 'new_file'))
    window.preview_selected()
    viewer = window.preview_dialog
    wait(app, lambda: not viewer.current_image.isNull())
    assert viewer.current_image.pixelColor(0, 0) == QColor('red')
    assert not viewer.delete_button.isEnabled()
    initial = Path(viewer.media_cache.name)
    assert next(initial.glob('*/01.png')).read_bytes() == (tmp_path / '01.png').read_bytes()
    QTest.keyClick(viewer, Qt.Key_Right)
    wait(app, lambda: viewer.index == 1 and not viewer.current_image.isNull())
    assert viewer.current_image.pixelColor(0, 0) == QColor('blue') and not initial.exists()
    last = Path(viewer.media_cache.name)
    viewer.close()
    assert not last.exists() and container.read_bytes() == archive_bytes

    replacement = tmp_path / 'Replacement.zip'
    with zipfile.ZipFile(replacement, 'w') as archive:
        archive.write(tmp_path / '02.png', '01.png')
    replacement.replace(container)
    with pytest.raises(SafetyError, match='Archive changed'):
        window.materialize(first)
    assert not list((window.state_dir / 'previews').iterdir())
    finished = QSignalSpy(window.operation_finished)
    window.actions['copy'].trigger()
    wait(app, lambda: finished.count() == 1)
    assert 'Archive changed' in str(finished.at(0)[0])
    assert not list(window.panes[1].directory.iterdir())


def test_online_video_loading_progress_local_playback_and_cleanup(window, app, monkeypatch, tmp_path):
    import shutil
    import subprocess
    import threading
    from opencommander import media, filesystem
    if not shutil.which('ffmpeg'):
        pytest.skip('ffmpeg required for playback fixture')
    source = tmp_path / 'online.mp4'
    subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'color=c=blue:s=160x90:d=1',
                    '-c:v', 'mpeg4', str(source)], check=True, timeout=10)
    entry = filesystem.Entry(source.name, source, False, source.stat().st_size)
    monkeypatch.setattr(filesystem, 'remote_location', lambda path: True)
    release = threading.Event()
    original = media.download_online
    def delayed(entry, target, cancel, report):
        report(entry.size // 2, entry.size)
        while not release.wait(.01):
            if cancel.is_set():
                raise RuntimeError('Cancelled')
        return original(entry, target, cancel, report)
    monkeypatch.setattr(media, 'download_online', delayed)
    viewer = media.MediaViewer(window, [entry], 0)
    viewer.show()
    try:
        wait(app, lambda: viewer.download_progress.value() >= 49)
        assert not viewer.download_progress.isHidden()
        assert not viewer.cancel_download.isHidden()
        assert 'MiB' in viewer.message.text()
        assert viewer.player.source().isEmpty()
        assert viewer.media_cache is None
        release.set()
        wait(app, lambda: viewer.video.videoSink().videoFrame().isValid(), timeout=10)
        local = Path(viewer.player.source().toLocalFile())
        cache = Path(viewer.media_cache.name)
        assert local.parent == cache and local.suffix == '.mp4' and local != source
        assert viewer.download_progress.isHidden()
        viewer.shutdown()
        wait(app, lambda: not cache.exists())
    finally:
        release.set()
        viewer.close()


def test_online_video_cancel_keeps_player_empty(window, app, monkeypatch, tmp_path):
    from opencommander import media, filesystem
    monkeypatch.setattr(filesystem, 'remote_location', lambda path: True)
    assigned = []
    def blocked(entry, target, cancel, report):
        assigned.append(target)
        assert cancel.wait(3)
        target.write_bytes(b'result produced just after cancellation')
        return target
    monkeypatch.setattr(media, 'download_online', blocked)
    viewer = media.MediaViewer(window, [filesystem.Entry('blocked.mp4', tmp_path / 'blocked.mp4', False)], 0)
    viewer.show()
    wait(app, lambda: bool(assigned))
    cache = assigned[0].parent
    viewer.cancel_download.click()
    wait(app, lambda: viewer.download_progress.isHidden())
    assert viewer.player.source().isEmpty()
    assert not cache.exists()
    assert viewer.retry.isVisible() and viewer.message.text() == window.tr_key('media_download_cancelled')
    viewer.close()


def test_media_preview_retries_after_a_read_error(window, app, tmp_path):
    from PySide6.QtGui import QColor, QImage
    from opencommander.filesystem import Entry
    from opencommander.media import MediaViewer
    path = tmp_path / 'image.png'
    path.write_bytes(b'invalid image')
    viewer = MediaViewer(window, [Entry(path.name, path, False)], 0)
    viewer.show()
    wait(app, viewer.retry.isVisible)
    image = QImage(10, 10, QImage.Format_RGB32)
    colour = QColor('green')
    image.fill(colour)
    assert image.save(str(path))
    viewer.retry.click()
    wait(app, lambda: not viewer.current_image.isNull())
    assert viewer.current_image.pixelColor(0, 0) == colour
    assert viewer.retry.isHidden() and viewer.play.isHidden() and viewer.seek.isHidden() and viewer.playback_clock.isHidden()
    viewer.close()


@pytest.mark.parametrize('when', ['before_open', 'during_decode'])
def test_media_preview_rejects_a_replaced_listed_image(window, app, monkeypatch, when):
    from PySide6.QtGui import QColor, QImage
    from opencommander import media

    pane = window.active
    path = pane.directory / 'original.png'
    replacement = window.state_dir.parent / 'replacement.png'
    for target, color in ((path, 'red'), (replacement, 'blue')):
        image = QImage(20, 20, QImage.Format_RGB32)
        image.fill(QColor(color))
        assert image.save(str(target))
    replacement_bytes = replacement.read_bytes()
    pane.refresh()
    wait(app, lambda: any(entry.path == path for entry in pane.model.entries))
    entry = next(row for row in pane.model.entries if row.path == path)
    if when == 'before_open':
        replacement.replace(path)
    else:
        read = media.read_image

        def read_and_replace(selected, size, **options):
            result = read(selected, size, **options)
            replacement.replace(path)
            return result

        monkeypatch.setattr(media, 'read_image', read_and_replace)
    window.open_entry(entry)
    viewer = window.preview_dialog
    wait(app, lambda: viewer.message.text() == window.tr_key('preview_file_changed'))
    assert viewer.current_image.isNull() and not viewer.delete_button.isEnabled()
    assert viewer.retry.isHidden() and path.read_bytes() == replacement_bytes
    viewer.close()


@pytest.mark.skipif(os.name == 'nt', reason='Uses the Linux mounted-file listing helper')
@pytest.mark.parametrize('when', ['before_open', 'during_decode'])
def test_mounted_image_preview_rejects_changed_listing_version(window, app, monkeypatch, tmp_path, when):
    from PySide6.QtGui import QColor, QImage
    from opencommander import filesystem, media

    folder = tmp_path / 'mounted-images'
    folder.mkdir()
    path = folder / 'Image.png'
    original = QImage(24, 24, QImage.Format_RGB32)
    original.fill(QColor('red'))
    assert original.save(str(path))
    monkeypatch.setattr(filesystem, 'remote_location', lambda location: Path(location).is_relative_to(folder))
    [entry] = filesystem.listing(folder)
    assert entry.file_stamp and entry.file_stamp[3] == path.stat().st_size
    updated = QImage(31, 18, QImage.Format_RGB32)
    updated.fill(QColor('blue'))
    if when == 'before_open':
        assert updated.save(str(path))
    else:
        read = media.read_image

        def save_new_revision_while_decoding(selected, size, **options):
            assert selected != path  # The copied bytes are decoded locally.
            assert updated.save(str(path))
            return read(selected, size, **options)

        monkeypatch.setattr(media, 'read_image', save_new_revision_while_decoding)
    viewer = media.MediaViewer(window, [entry], 0)
    viewer.show()
    try:
        wait(app, lambda: viewer.message.text() == window.tr_key('preview_file_changed'))
        assert viewer.current_image.isNull() and not viewer.delete_button.isEnabled()
        assert QImage(str(path)).pixelColor(0, 0) == QColor('blue')
    finally:
        viewer.close()


def test_cloud_image_preview_rejects_version_changed_during_decode(window, app, monkeypatch):
    from contextlib import nullcontext
    from types import SimpleNamespace
    from PySide6.QtGui import QColor, QImage
    from opencommander import cloud_read, cloud_trash, filesystem, media, online_ui

    profile = dict(kind='dropbox', id='oc_preview', name='Test Cloud')
    window.online_profiles = [profile]
    config = online_ui.private_config(window.state_dir)
    config.write_text('[oc_preview]\ntype = dropbox\n')
    photo = online_ui.mount_path(window.state_dir, profile['id']) / 'Image.png'
    photo.parent.mkdir(parents=True)
    image = QImage(16, 16, QImage.Format_RGB32)
    image.fill(QColor('blue'))
    assert image.save(str(photo))
    original = photo.read_bytes()
    row = dict(Name=photo.name, Path=photo.name, ID='test-image', Size=len(original), IsDir=False)
    stamp = cloud_trash.selection_stamp(cloud_trash.configuration_digest(config, 'oc_preview:', 'dropbox'), row)
    entry = filesystem.Entry(photo.name, photo, False, len(original), cloud_stamp=stamp)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    queries = []

    def listing(*_args, **_kwargs):
        queries.append(row['Size'])
        return [dict(row)]

    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', listing)

    def download(command, *, stdout, **_kwargs):
        assert command[-1] == 'oc_preview:Image.png'
        stdout.write(original)
        return nullcontext(SimpleNamespace(poll=lambda: 0, returncode=0))

    monkeypatch.setattr(cloud_read, 'subprocess', SimpleNamespace(Popen=download, DEVNULL=None))
    read = media.read_image
    decoded = []

    def decode(path, size):
        result = read(path, size)
        decoded.append(result.pixelColor(0, 0))
        row['Size'] += 1  # A newly saved version of the same object during decoding.
        return result

    monkeypatch.setattr(media, 'read_image', decode)
    window.change_language('zh-Hans')
    viewer = media.MediaViewer(window, [entry], 0)
    viewer.show()
    try:
        wait(app, lambda: viewer.download_progress.isHidden())
        assert decoded == [QColor('blue')]
        assert viewer.message.text() == window.tr_key('preview_cloud_changed')
        assert viewer.current_image.isNull() and not viewer.delete_button.isEnabled()
        assert queries == [len(original), len(original) + 1]
    finally:
        viewer.close()


@pytest.mark.parametrize('kind', ['onedrive', 'pcloud'])
def test_preview_removal_uses_the_cloud_provider_trash(window, app, monkeypatch, kind):
    import subprocess
    from types import SimpleNamespace
    from PySide6.QtGui import QColor, QImage
    from PySide6.QtWidgets import QMessageBox
    from opencommander import cloud_read, cloud_trash, filesystem, online_ui
    from opencommander.media import MediaViewer
    from opencommander.operations import FileEngine
    profile = dict(kind=kind, id='oc_preview', name='Test Cloud')
    window.online_profiles = [profile]
    config = online_ui.private_config(window.state_dir)
    config.write_text(f'[oc_preview]\ntype = {kind}\n')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    root.mkdir(parents=True)
    photo = root / 'Test.png'
    image = QImage(16, 16, QImage.Format_RGB32)
    image.fill(QColor('blue'))
    assert image.save(str(photo))
    original = photo.read_bytes()
    row = dict(Name=photo.name, Path=photo.name, ID='test-image', Size=len(original), IsDir=False)
    stamp = cloud_trash.selection_stamp(cloud_trash.configuration_digest(config, 'oc_preview:', kind), row)
    entry = filesystem.Entry(photo.name, photo, False, len(original), cloud_stamp=stamp)
    monkeypatch.setattr(filesystem, 'remote_location', lambda path: path == photo)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', lambda *args, **kwargs: [row])
    class Fetch:
        def __init__(self, command, *, stdout, **kwargs):
            assert command[-1] == 'oc_preview:Test.png'
            stdout.write(original)
            self.returncode = 0
        def __enter__(self):
            return self
        def __exit__(self, *_):
            return False
        def poll(self):
            return self.returncode
    monkeypatch.setattr(cloud_read, 'subprocess', SimpleNamespace(Popen=Fetch, DEVNULL=subprocess.DEVNULL))
    calls = []
    original_run = cloud_trash.subprocess.run
    def run(command, **kwargs):
        if command[0] == 'fixture-rclone':
            calls.append(command)
            return SimpleNamespace(returncode=0)
        return original_run(command, **kwargs)
    monkeypatch.setattr(cloud_trash.subprocess, 'run', run)
    monkeypatch.setattr(FileEngine, 'trash', lambda *args: pytest.fail('Unexpected local recovery operation'))
    monkeypatch.setattr(QMessageBox, 'exec', lambda box: QMessageBox.Yes)
    viewer = MediaViewer(window, [entry], 0)
    viewer.show()
    assert viewer.delete_button.text() == window.tr_key('provider_trash')
    wait(app, lambda: not viewer.current_image.isNull())
    completed = QSignalSpy(window.operation_finished)
    viewer.delete_button.click()
    wait(app, lambda: completed.count() == 1)
    assert completed.at(0)[0] is None
    assert len(calls) == 1 and calls[0][-3:] == ['deletefile', '--', 'oc_preview:Test.png']
    assert window.engine.history[-1]['label'] == 'provider_trash' and photo.read_bytes() == original


def test_cloud_share_dialog_async_progress_result_and_cancel(window, app, monkeypatch):
    import threading
    from opencommander import cloud_actions as cloud
    from opencommander.filesystem import Entry
    profile = dict(id='oc_fixture', kind='drive', label='Fixture cloud')
    entry = Entry('folder', Path('/not-read/folder'), True)
    release = threading.Event()
    calls = []
    def delayed(main, profile, relative, selected, cancel):
        calls.append(selected)
        while not release.wait(.01):
            if cancel.is_set():
                raise cloud.UnconfirmedShare(cloud.LINK_MAY_REMAIN)
        return 'https://example.org/fixture-share'
    monkeypatch.setattr(cloud, 'share_link', delayed)
    dismissed = cloud.ShareDialog(window, profile, 'folder', entry)
    dismissed.show()
    QTest.keyClick(dismissed, Qt.Key_Return)
    assert dismissed.closed and not calls
    dialog = cloud.ShareDialog(window, profile, 'folder', entry)
    dialog.show()
    assert dialog.url.text() == ''
    dialog.create.click()
    assert not dialog.progress.isHidden()
    assert not dialog.create.isEnabled()
    app.processEvents()
    release.set()
    wait(app, lambda: dialog.copy.isEnabled())
    assert dialog.progress.isHidden()
    dialog.copy.click()
    assert QApplication.clipboard().text() == 'https://example.org/fixture-share'
    dialog.reject()
    assert dialog.cancel.is_set() and dialog.closed
    release.clear()
    cancelled = cloud.ShareDialog(window, profile, 'folder', entry)
    cancelled.show()
    cancelled.create.click()
    wait(app, lambda: calls == [entry, entry])
    cancelled.close()
    wait(app, lambda: cancelled.cancel.is_set() and not window.tasks and not cancelled.pending)
    assert cancelled.isVisible() and 'may remain' in cancelled.message.text()
    assert cancelled.url.text() == '' and not cancelled.copy.isEnabled() and not cancelled.create.isEnabled()
    cancelled.reject()
    assert cancelled.closed


@pytest.mark.parametrize('succeeds', [True, False])
def test_connect_dialogs_close_only_after_successful_saved_connection(window, app, monkeypatch, tmp_path, succeeds):
    from opencommander import online_ui
    import opencommander.ui as ui
    root = tmp_path / 'connected'; root.mkdir()
    profile = dict(id='oc_dialog_fixture', kind='sftp', name='Fixture server')
    window.online_profiles = [profile]
    window.connections()
    wait(app, lambda: not window.connections_dialog.pending)
    window.online_locations()
    dialog = window.online_dialog
    dialog.reload()
    dialog.saved.setCurrentIndex(dialog.saved.findData(profile))
    monkeypatch.setattr(ui, 'remote_location', lambda _: False)
    def connect(*_):
        if not succeeds:
            raise RuntimeError('Synthetic connection failure')
        return root
    monkeypatch.setattr(online_ui, 'mount_profile', connect)
    dialog.open_saved()
    wait(app, lambda: not window.opening_online)
    if succeeds:
        assert window.active.directory == root
        assert not dialog.isVisible() and not window.connections_dialog.isVisible()
        assert not window.connections_dialog.timer.isActive()
    else:
        assert dialog.isVisible() and window.connections_dialog.isVisible()
        assert 'Synthetic connection failure' in window.status.text()


@pytest.mark.parametrize('missing,handled,snap', [
    (True, True, False), (True, False, False), (False, False, False),
    (True, True, True), (False, True, True),
])
def test_fuse_setup_saved_place(window, app, monkeypatch, missing, handled, snap):
    from PySide6.QtWidgets import QDialog, QPushButton, QLabel
    from opencommander import online_ui, ui
    profile = dict(id='oc_fixture', kind='drive', name='Cloud fixture')
    window.online_profiles = [profile]
    root = online_ui.mount_path(window.state_dir, profile['id'])
    root.mkdir(parents=True)
    calls, urls = [], []
    def mount(main, row, cancel):
        calls.append(row['id'])
        if len(calls) == 1:
            online_ui.check_fuse_failure(b'fusermount3: executable file not found' if missing else
                                         b'fusermount3: mount failed: Operation not permitted', 'en')
        return root
    monkeypatch.setattr(online_ui, 'mount_profile', mount)
    monkeypatch.setattr(online_ui, 'supports_fuse_package', lambda: not snap)
    if snap:
        monkeypatch.setenv('SNAP_NAME', 'opencommander')
    else:
        monkeypatch.delenv('SNAP_NAME', raising=False)
    monkeypatch.setattr(online_ui.QDesktopServices, 'openUrl', lambda url: urls.append(url.toString()) or handled)
    monkeypatch.setattr(ui, 'remote_location', lambda path: False)
    monkeypatch.setattr(window, 'edit_online_profile', lambda *a, **kw: pytest.fail('Unexpected sign-in'))
    window.open_online_profile(profile)
    wait(app, lambda: window.findChild(QDialog, 'fuseSetup'))
    dialog = window.findChild(QDialog, 'fuseSetup')
    buttons = {b.text(): b for b in dialog.findChildren(QPushButton)}
    assert not urls and buttons[window.tr_key('close')].isDefault()
    package = buttons.get(window.tr_key('fuse_package'))
    assert bool(package) == (missing and not snap)
    linux_packages = buttons.get(window.tr_key('fuse_linux_packages'))
    assert bool(linux_packages) == snap
    if snap:
        assert dialog.findChild(QLabel).text() == window.tr_key('fuse_snap_unavailable')
        linux_packages.click()
        assert urls == ['https://opencommander.top/linux/']
        assert window.online_profiles == [profile]
    elif missing:
        package.click()
        assert urls == ['apt:fuse3']
        if not handled:
            assert dialog.findChild(QLabel).text() == window.tr_key('fuse_manual')
    assert calls == ['oc_fixture']
    buttons[window.tr_key('media_retry')].click()
    wait(app, lambda: window.active.directory == root and not window.opening_online)
    assert calls == ['oc_fixture'] * 2


def test_snap_new_cloud_location_shows_packages_before_sign_in(window, app, monkeypatch):
    from PySide6.QtWidgets import QDialog, QLabel, QPushButton
    from opencommander import online_ui

    monkeypatch.setenv('SNAP_NAME', 'opencommander')
    window.online_locations()
    dialog = window.online_dialog
    monkeypatch.setattr(dialog, 'work', lambda *_: pytest.fail('Cloud sign-in started'))
    urls = []
    monkeypatch.setattr(online_ui.QDesktopServices, 'openUrl', lambda url: urls.append(url.toString()) or True)

    for kind in ('drive', 'onedrive', 'dropbox', 'pcloud', 'iclouddrive'):
        dialog.start_new(kind)
        dialog.next()
        prompt = dialog.findChild(QDialog, 'fuseSetup')
        assert prompt is not None and prompt.isVisible()
        assert prompt.findChild(QLabel).text() == window.tr_key('fuse_snap_new_location')
        buttons = {button.text(): button for button in prompt.findChildren(QPushButton)}
        assert set(buttons) == {window.tr_key('fuse_linux_packages'), window.tr_key('close')}
        assert not urls and dialog.profile is None and not window.online_profiles
        buttons[window.tr_key('close')].click()
        wait(app, lambda: dialog.findChild(QDialog, 'fuseSetup') is None)

    dialog.next()
    prompt = dialog.findChild(QDialog, 'fuseSetup')
    packages = next(button for button in prompt.findChildren(QPushButton)
                    if button.text() == window.tr_key('fuse_linux_packages'))
    packages.click()
    assert urls == ['https://opencommander.top/linux/']
    prompt.close()
    dialog.close()


def test_fuse_setup_after_login_retries_only_mount(window, app, monkeypatch):
    from PySide6.QtWidgets import QDialog, QPushButton
    from opencommander import online_ui, server_connections
    window.use_cloud_keyring = False
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('dropbox'))
    calls = []
    def command(path, args, cancel, **kwargs):
        calls.append('login')
        server_connections.write_config(path, dialog.profile['id'],
                                        dict(type='dropbox', token='{"access_token":"synthetic-key"}'))
        return {'State': ''}
    def mount(main, profile, cancel):
        calls.append('mount')
        if len(calls) == 2:
            raise online_ui.FuseUnavailable('FUSE unavailable')
        return main.panes[1].directory
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda *_: '/fixture')
    monkeypatch.setattr(online_ui, 'command_json', command)
    monkeypatch.setattr(online_ui, 'mount_profile', mount)
    dialog.next()
    wait(app, lambda: dialog.findChild(QDialog, 'fuseSetup'))
    notice = dialog.findChild(QDialog, 'fuseSetup')
    assert len(window.online_profiles) == 1
    before = dialog.config.read_bytes()
    next(b for b in notice.findChildren(QPushButton) if b.text() == window.tr_key('media_retry')).click()
    wait(app, lambda: not dialog.pending)
    assert calls == ['login', 'mount', 'mount']
    assert len(window.online_profiles) == 1 and dialog.config.read_bytes() == before
    dialog.close()


def test_saved_online_place_opens_directly_without_settings(window, app, monkeypatch):
    from opencommander import online_ui
    import opencommander.ui as ui
    profile = dict(id='oc_fixture', kind='drive', name='Saved cloud')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    root.mkdir(parents=True)
    window.online_profiles = [profile]
    monkeypatch.setattr(window, 'online_locations', lambda: pytest.fail('Opening must not show settings'))
    calls = []
    monkeypatch.setattr(online_ui, 'mount_profile', lambda main, row, cancel: calls.append(row['id']) or root)
    monkeypatch.setattr(ui, 'remote_location', lambda path: False)
    window.update_places()
    button = next(window.places.itemAt(i).widget() for i in range(window.places.count())
                  if window.places.itemAt(i).widget() and window.places.itemAt(i).widget().text() == profile['name'])
    button.click()
    wait(app, lambda: window.active.directory == root and not window.opening_online)
    assert calls == ['oc_fixture']
    monkeypatch.setattr(ui, 'remote_location', lambda path: path == root)
    window.open_online_profile(profile)
    assert calls == ['oc_fixture']


@pytest.mark.parametrize('kind', ['drive', 'webdav'])
def test_saved_place_edit_stays_bound_to_selected_account(window, monkeypatch, kind):
    from opencommander.online_ui import private_config
    profiles = [dict(id=f'oc_{i}', kind=kind, name=f'Account {i}') for i in (1, 2)]
    window.online_profiles = profiles
    config = private_config(window.state_dir)
    config.write_text(''.join(f'[oc_{i}]\ntype = {kind}\nurl = https://qa{i}.invalid/\n' for i in (1, 2)))
    initial = config.read_bytes()
    window.edit_online_profile(profiles[0])
    dialog = window.online_dialog
    attempts = []
    monkeypatch.setattr(dialog, 'reconnect_saved', lambda: attempts.append(dialog.saved.currentData()))
    dialog.name.setText('Only for account 1')
    dialog.saved.setCurrentIndex(1)
    assert dialog.save_name.isHidden()
    dialog.save_display_name()
    assert window.online_profiles == profiles
    if kind == 'drive':
        dialog.next()
        assert not attempts
    else:
        with monkeypatch.context() as guard:
            guard.setattr(dialog.server_form, 'values', lambda *_: pytest.fail('Wrong saved server'))
            dialog.connect_server()
    assert dialog.status.text() == window.tr_key('connection_changed')
    dialog.edit_saved()
    assert dialog.name.text() == 'Account 2'
    dialog.name.setText('Updated')
    dialog.save_display_name()
    assert window.online_profiles == [profiles[0], dict(profiles[1], name='Updated')]
    assert config.read_bytes() == initial
    dialog.close()


def test_browser_login_translations_preserve_input_and_pending_step(window, app, monkeypatch):
    from opencommander import public_oauth
    from opencommander.i18n import language_choices
    monkeypatch.setattr(public_oauth, 'bundled_client', lambda: None)
    window.online_locations()
    dialog = window.online_dialog
    dialog.resize(660, 580)
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    dialog.advanced.setChecked(True)
    dialog.google_custom.setChecked(True)
    dialog.google_client_secret.setText('synthetic')
    for code, _ in language_choices():
        window.change_language(code)
        app.processEvents()
        assert dialog.google_client_secret.text() == 'synthetic'
        assert dialog.google_client_secret.placeholderText() == window.tr_key('oauth_secret_hint')
        assert dialog.google_client_secret.accessibleName() == window.tr_key('oauth_secret_hint')
        for control, key in [(dialog.google_custom, 'oauth_custom'), (dialog.advanced, 'oauth_advanced'),
                             (dialog.google_guide, 'oauth_guide'), (dialog.next_button, 'oauth_browser'),
                             (dialog.browser_button, 'oauth_show_browser'), (dialog.copy_browser_button, 'oauth_copy_link'),
                             (dialog.restart_button, 'oauth_restart')]:
            assert control.text() == window.tr_key(key).format(brand='Google')
            if control.isVisible():
                assert control.width() >= control.sizeHint().width(), (code, key)
    dialog.pending = True
    dialog.next_button.setText('QA step')
    window.change_language('fr')
    assert dialog.next_button.text() == 'QA step'
    dialog.pending = False
    dialog.close()


def test_online_edit_labels_in_each_language(window, app):
    from opencommander.i18n import language_choices
    profile = dict(id='oc_keep', kind='drive', name='QA')
    window.online_profiles = [profile]
    window.edit_online_profile(profile)
    dialog = window.online_dialog
    dialog.resize(660, 580)
    for code, _ in language_choices():
        window.change_language(code)
        app.processEvents()
        assert dialog.name.text() == 'QA'
        assert dialog.name.accessibleName() == window.tr_key('cloud_display_name')
        assert dialog.save_name.text() == window.tr_key('cloud_save_name')
        assert dialog.save_name.width() >= dialog.save_name.sizeHint().width()
        assert dialog.next_button.text() == dialog.login_button.text()
        assert dialog.status.text() == window.tr_key('cloud_switch_account')
    dialog.close()


def test_edit_saved_place_preserves_connection_and_saves_name(window, app, monkeypatch):
    from opencommander import online_ui
    profile = dict(id='oc_fixture', kind='drive', name='Original cloud')
    window.online_profiles = [profile]
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *_: pytest.fail('Editing must not connect'))
    window.edit_online_profile(profile)
    dialog = window.online_dialog
    assert dialog.isVisible()
    assert dialog.name.text() == 'Original cloud'
    assert dialog.provider.currentData() == 'drive'
    dialog.name.setText('Renamed cloud')
    dialog.save_display_name()
    assert window.online_profiles == [dict(profile, name='Renamed cloud')]
    assert 'Renamed cloud' in window.settings.value('online_profiles')
    dialog.close()


def test_pane_header_shows_saved_connection_in_subfolders_and_updates_name(window, app):
    from opencommander.online_ui import mount_path
    profile = dict(id='oc_fixture', kind='sftp', name='OneDrive Nikki')
    window.online_profiles = [profile]
    root = mount_path(window.state_dir, profile['id'])
    subfolder = root / 'Weltreise'
    subfolder.mkdir(parents=True)
    left, right = window.panes
    left.navigate(root)
    assert 'OneDrive Nikki' in left.title.text()
    assert 'OneDrive Nikki' not in right.title.text()
    left.navigate(subfolder)
    assert 'OneDrive Nikki' in left.title.text()
    profile['name'] = 'Nikki online'
    window.save_online_profiles()
    assert 'Nikki online' in left.title.text() and 'OneDrive Nikki' not in left.title.text()
    window.activate(right)
    assert 'Nikki online' in left.title.text()
    left.navigate(window.state_dir.parent)
    assert 'Nikki online' not in left.title.text()


def test_onedrive_context_menu_opens_for_remote_file_and_folder(window, app, monkeypatch):
    from opencommander.online_ui import mount_path
    from opencommander.filesystem import Entry
    from PySide6.QtWidgets import QMenu
    from PySide6.QtCore import QTimer
    profile = dict(id='oc_fixture', kind='onedrive', name='OneDrive Nikki')
    window.online_profiles = [profile]
    pane = window.panes[0]
    root = mount_path(window.state_dir, profile['id'])
    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    pane.load_cancel.set()
    pane.generation += 1
    pane.directory = root
    pane.remote = True
    entries = [Entry('file.jpg', root / 'file.jpg', False), Entry('folder', root / 'folder', True)]
    for entry in entries:
        entry.cloud_stamp = ('digest', entry.name, entry.directory, 0, '2026-12-17T12:00:00Z', {}, '')
    pane.model.replace(entries)
    recorded = []
    def inspect():
        menu = app.activePopupWidget()
        if menu:
            online = next((a.menu() for a in menu.actions() if a.text() == 'Online · OneDrive Nikki'), None)
            recorded.append(online.actions()[0].text() if online else 'missing')
            menu.close()
    for row in range(2):
        QTimer.singleShot(30, inspect)
        index = pane.proxy.index(row, 0)
        pane.table.context_menu(pane.table.visualRect(index).center())
    assert recorded == ['Teilen mit Link …', 'Teilen mit Link …']


@pytest.mark.parametrize('readonly', [False, True])
def test_sidebar_shows_ntfs_write_mode_after_mount(window, app, monkeypatch, readonly):
    from opencommander import integrations
    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()  # Keep the fake device independent of real host scans.
    mount = window.state_dir.parent / 'USB-test'
    mount.mkdir()
    device = dict(id='fixture-volume', name='Reise USB', path=None, mounted=False, kind='Drive', eject=False, unmount=False)
    mounted = dict(device, id=mount.as_uri(), volume_id=device['id'], path=str(mount), mounted=True,
                   ntfs_readonly=readonly)
    window.integration_locations = [device]
    calls = []
    monkeypatch.setattr(integrations, 'invoke',
                        lambda action='list', identifier='': calls.append((action, identifier)) or [mounted])
    window.update_places()
    button = next(window.places.itemAt(i).widget() for i in range(window.places.count())
                  if window.places.itemAt(i).widget() and window.places.itemAt(i).widget().objectName() == 'unmountedDevice')
    assert 'Reise USB' in button.text()
    button.click()
    wait(app, lambda: window.active.directory == mount and not window.opening_devices)
    assert calls == [('mount', 'fixture-volume')]
    assert 'Reise USB' in window.active.title.text()
    mode = 'schreibgeschützt' if readonly else 'Schreibmodus'
    assert mode in window.status.text() and mode in window.active.title.text()
    assert not any(window.places.itemAt(i).widget().objectName() == 'unmountedDevice'
                   for i in range(window.places.count()) if window.places.itemAt(i).widget())
    place = next(button for button in window.place_buttons if button.text() == 'Reise USB')
    assert mode in place.toolTip()
    window.connections()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    assert any('Reise USB' in dialog.items.item(i).text() and mode in dialog.items.item(i).text()
               for i in range(dialog.items.count()))
    window.change_language('fr')
    mount_mode = window.tr_key('device_ntfs_readonly' if readonly else 'device_ntfs_writable')
    assert 'NTFS · ' + mount_mode in window.active.title.toolTip()
    assert mount_mode in connection_rows(dialog)[mounted['id']].text()
    dialog.close()


def test_read_only_transfer_shows_the_mount_error_and_resumes_after_write_access(window, app, monkeypatch):
    import errno
    from opencommander.operations import FileEngine

    window.change_language('fr')
    source, target = window.panes
    item = source.directory / 'Grüße.txt'
    initial = item.read_bytes()
    destination = target.directory / item.name
    copy = FileEngine.copy_file
    writable = False

    def copy_file(engine, path, output):
        if path == item and not writable:
            raise OSError(errno.EROFS, 'test filesystem is read-only', str(output))
        return copy(engine, path, output)

    monkeypatch.setattr(FileEngine, 'copy_file', copy_file)
    window.transfer(paths=[item], directory=target.directory)
    wait(app, lambda: any(card.state == 'blocked' for card in window.transfers.cards.values()))
    [card] = window.transfers.cards.values()
    reason = window.tr_key('history_error_read_only')
    assert reason in card.title.text()
    assert item.name in card.title.text()
    assert reason in card.details.text() and 'test filesystem is read-only' in card.details.text()
    assert window.status.text() == reason
    assert item.read_bytes() == initial and not destination.exists()

    writable = True
    card.resume.click()
    wait(app, lambda: card.state == 'complete' and not window.busy)
    assert item.read_bytes() == destination.read_bytes() == initial
    assert [error['key'] for error in window.engine.history[-1]['transfer_errors']] == ['history_error_read_only']
    undo = QSignalSpy(window.operation_finished)
    window.undo()
    wait(app, lambda: undo.count() == 1)
    assert undo.at(0)[0] is None and not destination.exists() and item.read_bytes() == initial


def test_read_only_trash_restores_a_dismissible_card_without_retrying(window, app, monkeypatch):
    from opencommander.operations import FileEngine

    left, right = (pane.directory for pane in window.panes)
    source = left / 'Grüße.txt'
    payload = source.read_bytes()
    attempts = []

    def reject(engine, paths, **kwargs):
        attempts.append(list(paths))
        raise OSError(errno.EROFS, 'Test filesystem is read-only')

    monkeypatch.setattr(FileEngine, 'trash', reject)
    window.run_trash([source])
    wait(app, lambda: bool(window.transfers.cards) and not window.busy)
    [job] = window.engine.transfers.jobs()
    [card] = window.transfers.cards.values()
    assert job['status'] == 'blocked'
    assert window.tr_key('history_error_read_only') in card.title.text()
    assert card.resume.isHidden()
    assert not window.engine.history

    window.close()
    wait(app, lambda: not window.isVisible())
    reopened = MainWindow(window.state_dir, left, right)
    reopened.show()
    try:
        wait(app, lambda: job['id'] in reopened.transfers.cards)
        restored = reopened.transfers.cards[job['id']]
        assert reopened.tr_key('history_error_read_only') in restored.title.text()
        assert restored.resume.isHidden()
        reopened.resume_saved_transfers()
        assert not reopened.operation_queue
        restored.cancel.click()
        wait(app, lambda: not reopened.transfers.cards)
        assert not reopened.engine.transfers.jobs()
        assert not reopened.engine.transfers.finished_cards()
        assert not reopened.engine.history
        assert attempts == [[source]]
        assert source.read_bytes() == payload
    finally:
        reopened.close()
        wait(app, lambda: not reopened.isVisible())


@pytest.mark.parametrize('timeout', [False, True])
def test_sidebar_mount_failure_keeps_device_and_does_not_navigate(window, app, monkeypatch, timeout):
    from subprocess import TimeoutExpired
    from opencommander import integrations
    device = dict(id='fixture-volume', name='USB fixture', path=None, mounted=False, kind='Drive')
    window.integration_locations = [device]
    original = window.active.directory
    rescans = []
    monkeypatch.setattr(window, 'scan_integrations', lambda: rescans.append(1))
    def failed(*args):
        if timeout:
            raise TimeoutExpired('gio_bridge.py', 120)
        raise RuntimeError('Device disconnected')
    monkeypatch.setattr(integrations, 'invoke', failed)
    window.open_device(device)
    wait(app, lambda: not window.opening_devices)
    assert window.active.directory == original
    assert ('Zeitüberschreitung' if timeout else 'Device disconnected') in window.status.text()
    assert rescans == ([1] if timeout else [])


@pytest.mark.parametrize('state', ['unmounted', 'missing-path', 'trust'])
def test_iphone_place_uses_desktop_mount_or_shows_next_step(window, app, monkeypatch, state):
    from opencommander import integrations

    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    mount = window.state_dir.parent / 'iPhone'
    (mount / 'DCIM').mkdir(parents=True)
    (mount / 'DCIM' / 'Proof.jpg').write_bytes(b'controlled media file')
    uri = 'iphone:setup' if state == 'trust' else 'afc://fixture-phone'
    device = dict(id=uri, name='iPhone fixture', path=None, mounted=state == 'missing-path',
                  kind='Apple mobile device', eject=False, unmount=state == 'missing-path')
    window.integration_locations = [device]
    original = window.active.directory
    mounted = dict(device, id=uri + '/', volume_id=uri, path=str(mount), mounted=True, unmount=True)
    calls = []

    def invoke(action='list', identifier=''):
        if action == 'list':
            return [device]
        calls.append((action, identifier))
        return [mounted]

    monkeypatch.setattr(integrations, 'invoke', invoke)
    window.update_places()
    button = next(button for button in window.place_buttons if button.text() == device['name'])
    assert not button.icon().isNull()
    from opencommander.connections_ui import ConnectionsDialog
    dialog = ConnectionsDialog(window)
    wait(app, lambda: not dialog.pending)
    dialog.items.setCurrentItem(connection_rows(dialog)[uri])
    if state == 'unmounted':
        assert dialog.open_button.text() == window.tr_key('connection_mount')
        assert not dialog.open_button.toolTip()
    else:
        assert dialog.open_button.text() == window.tr_key('help')
        assert dialog.open_button.toolTip() == button.toolTip().splitlines()[0]
        dialog.open_button.click()
        assert dialog.status.text() == button.toolTip().splitlines()[0]
        assert not dialog.pending and not calls
    dialog.close()
    button.click()
    if state == 'unmounted':
        wait(app, lambda: window.active.directory == mount and window.active.proxy.rowCount() == 1)
        assert window.active.proxy.index(0, 0).data() == 'DCIM'
        assert calls == [('mount', uri)]
        [current] = [button for button in window.place_buttons if button.text() == device['name']]
        assert current.remove_device['id'] == mounted['id']
        window.active.table.selectRow(0)
        result = QSignalSpy(window.operation_finished)
        window.actions['copy'].trigger()
        wait(app, lambda: result.count() == 1)
        assert result.at(0)[0] is None
        local = window.panes[1].directory / 'DCIM' / 'Proof.jpg'
        assert local.read_bytes() == (mount / 'DCIM' / 'Proof.jpg').read_bytes()
    else:
        assert window.active.directory == original and not calls
        assert ('usbmuxd' if state == 'trust' else 'gvfs-fuse') in window.status.text()


def test_safe_eject_checks_saved_jobs_across_partitions_and_ignores_old_discovery(window, app, monkeypatch):
    from threading import Event
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QMenu
    from opencommander import external_cloud, integrations

    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    root = window.state_dir.parent
    first, second, home = root / 'NTFS', root / 'SecondPartition', root / 'home'
    for path in (first, second, home):
        path.mkdir()
    monkeypatch.setattr(Path, 'home', staticmethod(lambda: home))
    monkeypatch.setattr(external_cloud, 'discover', lambda: [])
    base = dict(kind='USB', mounted=True, eject=True, unmount=True, drive_id='/dev/sdc', physical_removal=True)
    primary = dict(base, id=first.as_uri(), volume_id='ntfs-primary', name=first.name, path=str(first))
    sibling = dict(base, id=second.as_uri(), volume_id='ntfs-sibling', name=second.name, path=str(second))
    window.integration_locations = [primary, sibling]
    left, right = window.panes
    fallback = left.directory, right.directory
    left.navigate(first)
    parked = left.tabs.current()
    left.tabs.open()
    left.navigate(second)
    right.navigate(second)
    window.update_places()
    file = second / 'reserved.txt'
    file.write_text('resume data')
    job = window.engine.transfers.create([file], home, 'keep')
    job['status'] = 'paused'
    window.engine.transfers.save(job)

    observed, release = Event(), Event()
    commands = []

    def invoke(action='list', argument=''):
        if action == 'list':
            observed.set()
            assert release.wait(4)
            return [primary, sibling]
        commands.append((action, argument))
        return []

    monkeypatch.setattr(integrations, 'invoke', invoke)
    assert not window.disconnect_device(primary)
    assert not commands and ('Auftrag' in window.status.text() or 'saved transfer' in window.status.text())
    window.engine.transfers.delete(job['id'])

    def invoke_menu_action():
        menu = app.activePopupWidget()
        if isinstance(menu, QMenu):
            action = next((row for row in menu.actions() if row.text() in ('Sicher auswerfen', 'Safely eject')), None)
            menu.close()
            if action:
                action.trigger()

    window.scan_integrations()
    try:
        assert observed.wait(3)
        button = next(button for button in window.place_buttons if button.text() == first.name)
        QTimer.singleShot(25, invoke_menu_action)
        window.place_menu(button, button.rect().center())
        wait(app, lambda: bool(commands) and not window.disconnecting_device)
        assert commands[0][0] == 'eject'
        if os.name == 'nt':
            assert commands[0][1] == primary['id']
        else:
            assert set(commands[0][1]['mounts']) == {(first.as_uri(), 'ntfs-primary', str(first)),
                                                     (second.as_uri(), 'ntfs-sibling', str(second))}
        assert left.directory == home and right.directory == fallback[1]
        assert parked.directory == fallback[0] and len(left.tabs.tabs) == 2
        assert all(item[0] not in (first, second)
                   for pane in window.panes for tab in pane.tabs.tabs for item in tab.navigation)
    finally:
        release.set()
    wait(app, lambda: not window.integration_scanning)
    assert not window.integration_locations and file.read_text() == 'resume data'
    assert not any(button.text() in (first.name, second.name) for button in window.place_buttons)


@pytest.mark.skipif(os.name == 'nt', reason='Linux mounts that are absent from the GIO device list')
def test_places_refresh_for_mount_changes_without_a_gio_change(window, app, monkeypatch, tmp_path):
    from opencommander import external_cloud, integrations, ui

    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    monkeypatch.setattr(integrations, 'invoke', lambda: [])
    monkeypatch.setattr(external_cloud, 'discover', lambda: [])
    monkeypatch.setattr(ui, 'cloud_locations', lambda: [])
    mount = tmp_path / 'Test mount'
    mount.mkdir()
    mounts = [mount]
    monkeypatch.setattr(ui, 'mounted_locations', lambda: list(mounts))
    window.place_order = ['online:oc_qa1', 'path:' + str(mount), 'online:oc_qa2']
    window.online_profiles = [
        dict(id='oc_qa1', name='Drive test profile', kind='drive'),
        dict(id='oc_qa2', name='Dropbox test profile', kind='dropbox'),
    ]
    window.update_places()
    expected = ['Drive test profile', mount.name, 'Dropbox test profile']

    def visible_order():
        return [button.text() for button in window.place_buttons if button.text() in expected]

    assert visible_order() == expected
    mounts.clear()
    window.scan_integrations()
    wait(app, lambda: not window.integration_scanning)
    assert visible_order() == [expected[0], expected[2]]
    assert 'path:' + str(mount) in window.place_order

    mounts.append(mount)
    window.scan_integrations()
    wait(app, lambda: not window.integration_scanning)
    assert visible_order() == expected


@pytest.mark.parametrize('replacement', (False, True))
def test_drive_discovery_prunes_detached_history_without_navigating_an_unaffected_pane(
        window, app, monkeypatch, replacement):
    from opencommander import integrations

    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    left, right = window.panes
    origin = left.directory
    target = origin / 'Testvolume'
    target.mkdir()
    fixture = target / 'Prüfung.txt'
    fixture.write_bytes(b'old mount fixture')
    after = origin / 'Weiter'
    after.mkdir()
    old = dict(id=target.as_uri(), volume_id='old-volume', name='Testvolume', kind='USB',
               path=str(target), mounted=True, eject=True, unmount=True)
    fresh = [dict(old, volume_id='other-volume')] if replacement else []
    window.integration_locations = [old]
    left.navigate(target)
    left.navigate(after)
    left.travel(-1)
    wait(app, lambda: left.listed_location == (target, None, ''))
    untouched = right.directory, list(right.navigation)

    monkeypatch.setattr(integrations, 'invoke', lambda *_: fresh)
    window.scan_integrations()
    wait(app, lambda: not window.integration_scanning)
    assert left.directory == origin and left.forward_button.isEnabled()
    assert left.navigation == [(origin, None, ''), (after, None, '')]
    assert (right.directory, right.navigation) == untouched
    left.travel(1)
    assert left.directory == after and fixture.read_bytes() == b'old mount fixture'


@pytest.mark.skipif(os.name == 'nt', reason='GIO drive removal without a mounted path')
@pytest.mark.parametrize('remains', [False, True])
def test_unmounted_usb_eject_checks_its_mounted_sibling_and_device_disappearance(window, app, monkeypatch, remains):
    from PySide6.QtWidgets import QMessageBox
    from opencommander import integrations

    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    source = window.active.directory / 'Grüße.txt'
    sibling = window.state_dir.parent / 'sibling'
    sibling.mkdir()
    proof = sibling / 'Existing.txt'
    proof.write_bytes(b'sibling fixture')
    flags = dict(kind='USB', drive_id='/dev/qa-usb', physical_removal=True, eject=True)
    unmounted = dict(flags, id='unmounted-volume', name='NTFS Test', path=None, mounted=False, unmount=False)
    mounted = dict(flags, id=sibling.as_uri(), volume_id='mounted-volume', name='Sibling',
                   path=str(sibling), mounted=True, unmount=True)
    devices = [unmounted, mounted]
    commands = []

    def invoke(action='list', request=None):
        if action == 'eject':
            commands.append(request)
            devices[:] = [unmounted] if remains else []
        return list(devices)

    monkeypatch.setattr(integrations, 'invoke', invoke)
    monkeypatch.setattr(QMessageBox, 'question', lambda *_: QMessageBox.Yes)
    window.integration_locations = devices.copy()
    window.update_places()
    place = next(button for button in window.place_buttons if button.text() == unmounted['name'])
    assert place.remove_device == unmounted
    window.connections()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    dialog.items.setCurrentItem(connection_rows(dialog)[unmounted['id']])
    assert dialog.disconnect_button.isEnabled()

    job = window.engine.transfers.create([source], sibling, 'keep')
    job['status'] = 'paused'
    window.engine.transfers.save(job)
    dialog.disconnect_button.click()
    assert not commands and not dialog.pending
    assert dialog.status.text() == window.tr_key('connection_transfer_in_use')
    window.engine.transfers.delete(job['id'])

    dialog.disconnect_button.click()
    wait(app, lambda: not window.disconnecting_device and not window.integration_scanning and not dialog.pending)
    assert commands == [dict(mount_id=None, unmounted_volume_id=unmounted['id'], drive_id=flags['drive_id'],
                             physical_removal=True, mounts=[(mounted['id'], mounted['volume_id'], str(sibling))])]
    status_key = 'device_disconnect_unconfirmed' if remains else 'device_disconnected'
    assert dialog.status.text() == window.tr_key(status_key)
    assert (unmounted['id'] in connection_rows(dialog)) == remains
    assert proof.read_bytes() == b'sibling fixture' and source.is_file()
    dialog.close()


@pytest.mark.parametrize('language', ['de', 'fr', 'ar'])
def test_partial_eject_reports_the_remaining_partition_and_keeps_its_current_folder(window, app, monkeypatch, language):
    from threading import Event
    from opencommander import integrations

    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    window.change_language(language)
    left, right = window.panes
    initial = left.directory
    primary, sibling = (window.state_dir.parent / name for name in ('Primary', 'Sibling'))
    for path in (primary, sibling):
        path.mkdir()
    (sibling / 'Proof.txt').write_bytes(b'partition still mounted')

    def record(path):
        return dict(id=path.as_uri(), name=path.name, volume_id=path.name, path=str(path),
                    drive_id='fixture-drive', physical_removal=True, mounted=True,
                    kind='USB', unmount=True, eject=True)

    first, remaining = record(primary), record(sibling)
    window.integration_locations = [first, remaining]
    left.navigate(primary)
    right.navigate(sibling)
    wait(app, lambda: right.proxy.rowCount() == 1)
    right.table.selectionModel().select(right.proxy.index(0, 0),
                                        QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
    release = Event()
    def invoke(action='list', *_):
        if action == 'eject':
            assert release.wait(4)
        return [remaining]
    monkeypatch.setattr(integrations, 'invoke', invoke)
    try:
        assert window.disconnect_device(first)
        window.transfers.render()
        assert window.progress.isVisible() and window.progress.maximum() == 0
        assert window.cancel_button.isHidden()
        assert left.directory == primary and right.directory == sibling
    finally:
        release.set()
    wait(app, lambda: not window.disconnecting_device and not window.integration_scanning)
    assert window.progress.isHidden()
    assert window.status.text() == window.tr_key('device_disconnect_unconfirmed') + '\n' + sibling.name
    assert left.directory == initial and right.directory == sibling
    assert [entry.path for entry in right.selected()] == [sibling / 'Proof.txt']
    assert (sibling / 'Proof.txt').read_bytes() == b'partition still mounted'


def test_icloud_pane_passes_displayed_version_to_trash(window, app, monkeypatch):
    from dataclasses import replace
    from opencommander import icloud_batch_rename, online_ui, ui
    from opencommander.filesystem import Entry

    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    root = window.state_dir.parent / 'icloud-qa'
    profile = dict(id='external_fixture', kind='iclouddrive', name='QA', external=True,
                   mount_root=str(root), config_path=str(window.state_dir.parent / 'external.conf'),
                   remote_base='qa:')
    window.external_cloud_profiles = [profile]
    monkeypatch.setattr(ui, 'remote_location', lambda path: root == path or root in path.parents)
    stamp = ('binding', 'FILE::com.apple.CloudDocs::qa', False, 4, '', {}, '')
    entry = Entry('QA.txt', root / 'QA.txt', False, 4, cloud_stamp=stamp)
    monkeypatch.setattr(online_ui, 'list_cloud', lambda *args: [entry])

    def capture(main, received, directory, entries, cancel):
        assert received == profile and directory == root
        return [replace(row, icloud_revision='v1') for row in entries]

    monkeypatch.setattr(icloud_batch_rename, 'capture_versions', capture)
    pane = window.panes[0]
    pane.navigate(root)
    wait(app, lambda: pane.proxy.rowCount() == 1 and pane.model.entries[0].name == 'QA.txt')
    pane.table.selectRow(0)
    confirmed = []
    monkeypatch.setattr(window, 'confirm_removal', confirmed.extend)
    window.trash_selected()
    assert [(row.name, row.icloud_revision) for row in confirmed] == [('QA.txt', 'v1')]


def test_external_google_drive_context_and_direct_listing(window, app, monkeypatch):
    from opencommander import online_ui
    from opencommander.filesystem import Entry
    from opencommander.cloud_actions import add_cloud_actions
    from PySide6.QtWidgets import QMenu
    import opencommander.ui as ui
    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    root = window.state_dir.parent / 'google-drive-live'
    profile = dict(id='external_fixture', kind='drive', name='Google Drive Nikki', external=True,
                   mount_root=str(root), config_path=str(window.state_dir.parent / 'external.conf'), remote_base='gdrive:')
    window.external_cloud_profiles = [profile]
    calls = []
    monkeypatch.setattr(ui, 'remote_location', lambda path: root == path or root in path.parents)
    def cloud_list(main, received, directory, cancel):
        calls.append(received)
        stamp = ('fixture-account', 'fixture-file', False, 128, 'fixture-time', {}, 'fixture-version')
        return [Entry('photo.jpg', directory / 'photo.jpg', False, 128, cloud_stamp=stamp)]
    monkeypatch.setattr(online_ui, 'list_cloud', cloud_list)
    pane = window.panes[0]
    pane.navigate(root)
    wait(app, lambda: pane.proxy.rowCount() == 1 and pane.model.entries[0].name == 'photo.jpg')
    assert calls == [profile]
    assert 'Google Drive Nikki' in pane.title.text()
    pane.table.selectRow(0)
    menu = QMenu()
    add_cloud_actions(menu, pane)
    submenu = menu.actions()[-1].menu()
    assert submenu.title() == 'Online · Google Drive Nikki'
    assert submenu.actions()[0].isEnabled()


def test_folder_tree_unelided_and_width_persisted(window, app):
    pane = window.panes[0]
    assert pane.tree.textElideMode() == Qt.ElideNone
    sizes = pane.tree_splitter.sizes()
    assert 0.25 <= sizes[0] / sum(sizes) <= 0.35
    pane.tree_splitter.setSizes([320, 340])
    pane.tree_splitter.splitterMoved.emit(320, 1)
    assert window.settings.value('pane1_tree_sizes') == pane.tree_splitter.sizes()


def test_narrow_panes_keep_a_readable_name_column(window, app):
    window.resize(1000, 630)
    pane = window.panes[0]
    pane.tree_splitter.setSizes([280, 220])
    wait(app, lambda: pane.table.horizontalScrollBar().maximum() > 0)
    assert pane.table.columnWidth(0) >= 126
    index = pane.proxy.index(0, 0)
    assert pane.table.visualRect(index).right() < pane.table.viewport().width()
    assert pane.tree_heading.text() == window.tr_key('tree')
    assert pane.files_heading.text() == window.tr_key('files')
    assert window.hidden_checkbox.isVisible()
    window.activate(window.panes[1])
    assert window.panes[1].property('activePane') and not pane.property('activePane')


@pytest.mark.parametrize('dark', [False, True])
def test_tree_divider_can_move_at_minimum_window_width(window, app, dark):
    if window.dark != dark:
        window.toggle_theme()
    window.resize(window.minimumWidth(), 680)

    for pane in window.panes:
        splitter = pane.tree_splitter
        wait(app, lambda: splitter.getRange(1)[1] > splitter.getRange(1)[0])
        minimum, maximum = splitter.getRange(1)
        splitter.moveSplitter(minimum, 1)
        narrow_tree = splitter.sizes()[0]
        splitter.moveSplitter(maximum, 1)
        assert splitter.sizes()[0] > narrow_tree
        wait(app, lambda: pane.table.horizontalScrollBar().maximum() > 0)
        assert pane.table.columnWidth(0) >= pane.table.MIN_NAME_WIDTH
        assert pane.table.columnWidth(0) <= pane.table.viewport().width()
        bar = pane.table.horizontalScrollBar()
        bar.setValue(bar.maximum())
        header = pane.table.horizontalHeader()
        assert header.sectionViewportPosition(3) + header.sectionSize(3) <= pane.table.viewport().width()
        splitter.moveSplitter(minimum, 1)
        assert splitter.sizes()[0] == narrow_tree


@pytest.mark.parametrize('dark', [False, True])
def test_default_file_columns_fit_both_panes_and_keep_full_date_on_hover(window, app, dark):
    from PySide6.QtCore import QPoint, QRect
    from PySide6.QtWidgets import QStyleOptionViewItem

    if window.dark != dark:
        window.toggle_theme()
    window.resize(900, 570)
    left = window.panes[0]
    for number in range(15):
        (left.directory / f'Prüfung-{number}.txt').write_text('Kleine Testdatei')
    left.refresh()
    wait(app, lambda: left.proxy.rowCount() == 16 and left.table.verticalScrollBar().isVisible())
    for pane in window.panes:
        table = pane.table
        assert table.columnWidth(0) >= 126
        assert table.horizontalScrollBar().maximum() == 0
        assert table.horizontalHeader().sectionViewportPosition(3) + table.columnWidth(3) <= table.viewport().width()
        assert table.horizontalHeader().model().headerData(3, Qt.Horizontal) == window.tr_key('date_column')

    table = left.table
    header = table.horizontalHeader()
    QTest.mouseClick(header.viewport(), Qt.LeftButton, pos=QPoint(
        header.sectionViewportPosition(3) + table.columnWidth(3) // 2, header.height() // 2))
    assert header.sortIndicatorSection() == 3
    index = table.model().index(0, 3)
    full_date = index.data()
    date = full_date.split(' ')[0]
    option = QStyleOptionViewItem()
    option.initFrom(table)
    option.rect = QRect(0, 0, 54, table.rowHeight(0))
    table.itemDelegateForIndex(index).initStyleOption(option, index)
    assert option.text == date[:-4] + date[-2:]
    assert index.data(Qt.ToolTipRole).splitlines()[0] == full_date
    table.setColumnWidth(3, 147)
    window.resize(1280, 720)
    wait(app, lambda: table.viewport().width() > 380)
    assert table.columnWidth(3) == 147
    assert table.horizontalScrollBar().maximum() == 0


@pytest.mark.parametrize('dark', [False, True])
def test_locations_scrollbar_has_its_own_track_and_can_be_dragged(window, app, tmp_path, dark):
    from PySide6.QtCore import QPoint
    from PySide6.QtWidgets import QStyle, QStyleOptionSlider

    window.resize(1000, 640)
    if window.dark != dark:
        window.toggle_theme()
    window.location_preferences = [
        dict(name=f'Test location {i:02} with a descriptive title', path=str(tmp_path / str(i)),
             enabled=True, custom=True) for i in range(16)]
    window.update_places()
    scroll = window.places_scroll
    bar = scroll.horizontalScrollBar()
    wait(app, lambda: bar.isVisible() and bar.maximum() > 0)
    viewport_bottom = scroll.viewport().mapToGlobal(scroll.viewport().rect().bottomLeft()).y()
    assert bar.mapToGlobal(QPoint()).y() > viewport_bottom
    assert window.places_manage.isVisible()
    option = QStyleOptionSlider()
    bar.initStyleOption(option)
    thumb = bar.style().subControlRect(QStyle.CC_ScrollBar, option, QStyle.SC_ScrollBarSlider, bar)
    assert thumb.height() >= 10 and thumb.width() > 0
    start = thumb.center()
    target = QPoint(start.x() + 150, start.y())
    QTest.mousePress(bar, Qt.LeftButton, pos=start)
    QTest.mouseMove(bar, target)
    QTest.mouseRelease(bar, Qt.LeftButton, pos=target)
    assert bar.value() > 0


def test_folder_tabs_keep_independent_history_and_restore_after_restart(window, app):
    left, right = window.panes
    first = left.directory
    second, child = first / 'Testordner', first / 'Testordner' / 'Unterordner'
    child.mkdir(parents=True)
    other = right.directory / 'Rechts'
    other.mkdir()
    left.table.setFocus()
    QTest.keyClick(left.table, Qt.Key_T, Qt.ControlModifier)
    assert left.tabs.bar.count() == 2
    left.navigate(second)
    left.navigate(child)
    left.travel(-1)
    assert left.directory == second
    QTest.keyClick(left.table, Qt.Key_Tab, Qt.ControlModifier)
    assert left.directory == first and left.tabs.bar.currentIndex() == 0
    left.travel(-1)
    assert left.directory == first
    QTest.keyClick(left.table, Qt.Key_Tab, Qt.ControlModifier | Qt.ShiftModifier)
    assert left.directory == second
    left.travel(1)
    assert left.directory == child

    right.tabs.add_button.click()
    right.navigate(other)
    window.close()
    wait(app, lambda: not window.isVisible(), timeout=20)
    reopened = MainWindow(window.state_dir)
    reopened.show()
    try:
        assert [pane.tabs.bar.count() for pane in reopened.panes] == [2, 2]
        assert [pane.directory for pane in reopened.panes] == [child, other]
        reopened.activateWindow()
        wait(app, reopened.isActiveWindow)
        reopened.panes[0].table.setFocus()
        QTest.keyClick(reopened.panes[0].table, Qt.Key_W, Qt.ControlModifier)
        assert reopened.panes[0].directory == first
        QTest.keyClick(reopened.panes[0].table, Qt.Key_W, Qt.ControlModifier)
        assert reopened.panes[0].tabs.bar.count() == 1
    finally:
        reopened.close()
        wait(app, lambda: not reopened.isVisible(), timeout=20)
        reopened.deleteLater()


def test_folder_tabs_limit_and_migrate_an_existing_profile(app, tmp_path):
    from PySide6.QtCore import QSettings
    from opencommander.pane_tabs import PaneTabs

    settings = QSettings(str(tmp_path / 'settings.ini'), QSettings.IniFormat)
    settings.setValue('pane1_tabs_v1', '{"active":12,"paths":"invalid"}')
    tabs = PaneTabs(settings, 1, tmp_path)
    assert tabs.bar.count() == 1 and tabs.current().directory == tmp_path
    for _ in range(15):
        tabs.open()
    assert tabs.bar.count() == 12 and not tabs.add_button.isEnabled()
    settings.sync()
    reopened = PaneTabs(settings, 1, tmp_path, tmp_path / 'explicit')
    assert reopened.bar.count() == 12 and reopened.bar.currentIndex() == 11
    assert reopened.current().directory == tmp_path / 'explicit'
    reopened.close_current()
    assert reopened.bar.count() == 11 and reopened.add_button.isEnabled()


def test_saved_cloud_tabs_coalesce_mount_and_leave_switched_tab_unchanged(window, app, monkeypatch):
    import threading
    from opencommander import online_ui, ui
    from opencommander.filesystem import Entry

    profile = dict(id='oc_tabfixture', name='Test online', kind='drive')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    first, second = root / 'First', root / 'Second'
    window.online_profiles = [profile]
    mounted, entered, release = threading.Event(), threading.Event(), threading.Event()
    calls = []
    def mount(*args):
        calls.append(1)
        entered.set()
        assert release.wait(4)
        mounted.set()
        return root
    monkeypatch.setattr(online_ui, 'mount_profile', mount)
    monkeypatch.setattr(ui, 'remote_location', lambda path: mounted.is_set() and path.is_relative_to(root))
    monkeypatch.setattr(online_ui, 'list_cloud', lambda _, p, path, cancel:
                        [Entry('fixture.txt', path / 'fixture.txt', False)])
    left, right = window.panes
    local = left.directory
    left.tabs.open()
    left.navigate(first)
    wait(app, entered.is_set)
    try:
        right.navigate(second)
        wait(app, lambda: len(window.online_destinations[profile['id']]) == 2)
        right.refresh()
        wait(app, lambda: window.online_destinations[profile['id']][right][0] == right.generation)
        left.tabs.bar.setCurrentIndex(0)
    finally:
        release.set()
    wait(app, lambda: right.listed_location == (second, None, '') and right.proxy.rowCount() == 1)
    assert calls == [1] and left.directory == local and window.active is left


@pytest.mark.parametrize('mounted', [False, True])
@pytest.mark.parametrize('rejected, repair_required', [
    ('401 Unauthorized', False),
    ('invalid_grant', True),
    ("token expired and there's no refresh token", True),
])
def test_saved_cloud_tab_offers_repair_only_for_confirmed_auth_error(
        window, app, monkeypatch, mounted, rejected, repair_required):
    from opencommander import cloud_listing, online_ui, ui

    profile = dict(id='oc_tabfixture', name='Test online', kind='onedrive')
    window.online_profiles = [profile]
    path = online_ui.mount_path(window.state_dir, profile['id']) / 'Saved'
    error = cloud_listing.provider_error(rejected)

    def disconnected(*args):
        raise error

    monkeypatch.setattr(online_ui, 'mount_profile', disconnected)
    monkeypatch.setattr(online_ui, 'list_cloud', disconnected)
    monkeypatch.setattr(ui, 'remote_location', lambda directory: mounted and directory == path)
    monkeypatch.setattr(window, 'online_locations', lambda: pytest.fail('Tab restoration started sign-in'))
    repairs = []
    monkeypatch.setattr(window, 'edit_online_profile', repairs.append)
    pane = window.panes[0]
    pane.navigate(path)
    wait(app, lambda: pane.retry_loading.isVisible())
    assert pane.directory == pane.tabs.current().directory == path
    assert str(error) in pane.message.text() and not pane.loading_bar.isVisible()
    assert pane.repair_loading.isVisible() is repair_required
    assert not repairs
    if pane.repair_loading.isVisible():
        pane.repair_loading.click()
        assert repairs == [profile]


def test_external_drive_survives_failed_desktop_scan(window, app, monkeypatch):
    from opencommander import external_cloud, integrations
    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    profile = dict(id='external_fixture', kind='drive', name='Google Drive', external=True,
                   mount_root=str(window.state_dir.parent / 'drive'), config_path='/unused.conf', remote_base='gdrive:')
    def unavailable(*args):
        raise RuntimeError('GVFS unavailable')
    monkeypatch.setattr(integrations, 'invoke', unavailable)
    monkeypatch.setattr(external_cloud, 'discover', lambda: [profile])
    window.scan_integrations()
    wait(app, lambda: not window.integration_scanning)
    assert window.external_cloud_profiles == [profile]


def test_cloud_list_retains_files_on_transient_error_and_stops_retry_after_navigation(window, app, monkeypatch):
    from opencommander import online_ui
    from opencommander.cloud_listing import CloudError, CloudRows
    from opencommander.filesystem import Entry
    from PySide6.QtCore import QTimer
    import opencommander.ui as ui
    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    pane = window.panes[0]
    local = pane.directory
    root = window.state_dir.parent / 'drive'
    profile = dict(id='external_fixture', kind='drive', name='Google Drive', external=True,
                   mount_root=str(root), config_path='/unused.conf', remote_base='gdrive:')
    window.external_cloud_profiles = [profile]
    monkeypatch.setattr(ui, 'remote_location', lambda path: root == path or root in path.parents)
    rows = CloudRows([Entry('photo.jpg', root / 'photo.jpg', False)])
    replies = [rows, CloudError('Provider rate limit', True), CloudRows(rows, 'Gespeicherte Dateiliste')]
    def cloud_list(*args):
        reply = replies.pop(0)
        if isinstance(reply, Exception):
            raise reply
        return reply
    monkeypatch.setattr(online_ui, 'list_cloud', cloud_list)
    from types import SimpleNamespace
    clock = ui.time.monotonic()
    monkeypatch.setattr(ui, 'time', SimpleNamespace(**{**vars(ui.time), 'monotonic': lambda: clock}))
    scheduled = []
    real_single_shot = QTimer.singleShot
    def schedule_retry(delay, *args):
        if getattr(args[-1], '__name__', '') == 'update_retry_countdown':
            scheduled.append((delay, args[-1]))
        else:
            real_single_shot(delay, *args)
    monkeypatch.setattr(QTimer, 'singleShot', schedule_retry)
    pane.navigate(root)
    wait(app, lambda: pane.proxy.rowCount() == 1 and not pane.loading_bar.isVisible())
    pane.refresh()
    wait(app, lambda: not pane.loading_bar.isVisible())
    assert pane.proxy.rowCount() == 1 and 'Last loaded listing' in pane.message.text()
    assert pane.retry_loading.isVisible() and 'in 10 s' in pane.message.text()
    assert scheduled[-1][0] == 1000
    clock += 10
    scheduled[-1][1]()
    wait(app, lambda: not pane.loading_bar.isVisible())
    assert pane.proxy.rowCount() == 1 and 'Gespeicherte Dateiliste' in pane.message.text()
    assert 'in 20 s' in pane.message.text() and scheduled[-1][0] == 1000
    pane.navigate(local)
    wait(app, lambda: getattr(pane, 'listed_location', None) == pane.location())
    scheduled[-1][1]()
    assert pane.directory == local and not pane.loading_bar.isVisible()


@pytest.mark.parametrize('language', ['de', 'en'])
def test_online_dialog_browser_layout_and_compact_client_fields(window, app, monkeypatch, language):
    from opencommander import public_oauth
    monkeypatch.setattr(public_oauth, 'bundled_client', lambda: {'client_id': 'fixture'})
    window.language = language
    window.online_profiles = [dict(id='oc_example', kind='drive', name='Example ' * 40)]
    window.online_locations()
    dialog = window.online_dialog
    viewport = dialog.scroll.viewport()

    def visible(widget):
        app.processEvents()
        assert widget.isVisible()
        assert viewport.rect().contains(widget.rect().translated(widget.mapTo(viewport, widget.rect().topLeft())))

    server_kinds = ('sftp',) if os.name == 'nt' else ('webdav', 'sftp')
    for kind in server_kinds:
        dialog.provider.setCurrentIndex(dialog.provider.findData(kind))
        app.processEvents()
        visible(dialog.server_form.secret)
        visible(dialog.server_form.remember)
    for kind in ('dropbox', 'onedrive', 'drive'):
        dialog.provider.setCurrentIndex(dialog.provider.findData(kind))
        app.processEvents()
        assert not dialog.google_custom.isVisible() and not dialog.google_client_secret.isVisible()
        assert not dialog.save_name.isVisible() and not dialog.answer.isVisible()
        visible(dialog.provider)
        visible(dialog.help)
        assert not dialog.scroll.verticalScrollBar().maximum()
    dialog.resize(550, 390)
    app.processEvents()
    assert dialog.setup_heading.y() < dialog.saved_controls.y()
    dialog.scroll.ensureWidgetVisible(dialog.saved_controls, 0, 0)
    for action in (dialog.open_button, dialog.login_button, dialog.edit_button,
                   dialog.disconnect_button, dialog.hide_button):
        visible(action)
        assert action.width() >= action.sizeHint().width()
    dialog.position_setup()
    dialog.advanced.click()
    app.processEvents()
    visible(dialog.google_custom)
    dialog.google_custom.click()
    app.processEvents()
    visible(dialog.google_client_id)
    visible(dialog.google_client_secret)
    assert dialog.next_button.isVisible() and dialog.cancel_button.isVisible()
    dialog.google_client_secret.setText('fixture')
    dialog.advanced.click()
    assert not dialog.google_custom.isChecked() and not dialog.google_client_secret.text()
    dialog.edit_button.click()
    assert dialog.save_name.isVisible()
    dialog.close()


@pytest.mark.parametrize('mode', ['id-only', 'spaces', 'change', 'empty', 'unavailable'])
def test_google_custom_client_reconnect_preserves_saved_account(window, app, monkeypatch, mode):
    import configparser
    from opencommander import online_ui
    existing = dict(id='oc_saved', kind='drive', name='QA original')
    window.online_profiles = [existing]
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    dialog.google_custom.setChecked(True)
    original = dict(type='drive', client_id='first.apps.googleusercontent.com',
                    client_secret='first-qa', token='{"access_token":"first-qa-session"}', scope='drive.file')
    online_ui.server.write_config(dialog.config, existing['id'], original)
    new_id = 'second.apps.googleusercontent.com'
    if mode != 'empty':
        dialog.google_client_id.setText(new_id)
    dialog.google_client_secret.setText({'change': 'second-qa', 'spaces': '   ', 'unavailable': 'second-qa'}.get(mode, ''))
    if mode == 'unavailable':
        def unavailable(*args, **kwargs):
            raise OSError('PRIVATE_FIXTURE')
        monkeypatch.setattr('opencommander.cloud_config.checked_section', unavailable)
    backend, requests = [], []
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: backend.append(True))
    def authorize(config, arguments, cancel):
        parser = configparser.ConfigParser(interpolation=None)
        parser.read(config)
        requests.append((arguments, dict(parser[arguments[2]])))
        return {'State': 'fixture-wait', 'Option': {'Name': 'scope'}}
    monkeypatch.setattr(online_ui, 'command_json', authorize)
    dialog.reconnect_saved()
    wait(app, lambda: not dialog.pending)
    parser = configparser.ConfigParser(interpolation=None)
    parser.read(dialog.config)
    assert dict(parser[existing['id']]) == original and window.online_profiles == [existing]
    if mode in ('id-only', 'spaces', 'unavailable'):
        assert not backend and not requests and parser.sections() == [existing['id']]
        expected = online_ui.cloud_vault.UNAVAILABLE if mode == 'unavailable' else window.tr_key('google_client_pair')
        assert dialog.status.text() == expected
    else:
        (args, selected), = requests
        assert args[2] != existing['id'] and 'token' not in selected
        assert selected['client_id'] == (new_id if mode == 'change' else original['client_id'])
        assert selected['client_secret'] == ('second-qa' if mode == 'change' else original['client_secret'])
        assert selected.get('scope') == original['scope']
        assert selected['client_secret'] not in str(args)
    dialog.state = ''
    dialog.close()


def test_google_oauth_fields_are_provider_specific_and_stay_out_of_profile_settings(window, app, monkeypatch):
    from opencommander import online_ui
    from PySide6.QtWidgets import QLineEdit
    window.online_locations()
    dialog = window.online_dialog
    assert dialog.google_client_id.isHidden()
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    assert dialog.google_client_id.isHidden() and dialog.google_client_secret.isHidden()
    dialog.google_custom.setChecked(True)
    assert not dialog.google_client_id.isHidden()
    assert dialog.google_client_secret.echoMode() == QLineEdit.Password
    assert 'Desktop' in dialog.help.text()
    dialog.google_client_id.setText('fixture.apps.googleusercontent.com')
    dialog.google_client_secret.setText('fixture-client-value')
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda cancel: '/fixture')
    calls = []
    def command(config, arguments, cancel):
        import configparser
        saved = configparser.ConfigParser(interpolation=None)
        saved.read(config)
        assert saved[arguments[2]]['client_id'] == 'fixture.apps.googleusercontent.com'
        assert saved[arguments[2]]['client_secret'] == 'fixture-client-value'
        calls.append(arguments)
        return {'State': 'fixture-wait', 'Option': {'Name': 'scope'}}
    monkeypatch.setattr(online_ui, 'command_json', command)
    dialog.next()
    wait(app, lambda: not dialog.pending)
    assert calls and 'fixture-client-value' not in str(calls)
    assert not dialog.google_client_secret.text()
    assert 'fixture-client-value' not in str(dialog.profile)
    assert 'fixture-client-value' not in str(window.settings.value('online_profiles'))
    dialog.state = ''
    dialog.close()


def test_settings_and_gui_stay_usable_during_real_transfer(window, app):
    import threading
    from PySide6.QtCore import QTimer
    source_pane, target = window.panes
    source = source_pane.directory / 'Grüße.txt'
    destination = target.directory / source.name
    original = window.engine.copy_file
    started, release = threading.Event(), threading.Event()
    def paused_copy(src, dst):
        started.set()
        assert release.wait(10)
        return original(src, dst)
    window.engine.copy_file = paused_copy
    ticks = []
    heartbeat = QTimer(window)
    heartbeat.setInterval(10)
    heartbeat.timeout.connect(lambda: ticks.append(True))
    heartbeat.start()
    try:
        window.transfer(paths=[source], directory=target.directory)
        wait(app, started.is_set)
        assert window.busy
        window.location_settings_button.click()
        settings = window.location_settings_dialog
        assert settings.isVisible() and not settings.isModal()
        assert app.activeModalWidget() is None
        initial = window.dark
        settings.theme_checkbox.click()
        assert window.dark != initial
        window.location_settings_button.click()
        assert window.location_settings_dialog is settings
        window.activate(target)
        target.navigate(source_pane.directory)
        wait(app, lambda: len(ticks) >= 5)
        assert window.busy and window.active is target
        settings.close()
    finally:
        release.set()
        heartbeat.stop()
    wait(app, lambda: not window.busy)
    assert destination.read_text() == source.read_text()
    assert len(window.engine.history) == 1


def test_transfer_ui_updates_run_on_application_thread(window, app, monkeypatch):
    from PySide6.QtCore import QThread
    threads = []
    original = window.status.setText
    def track(text):
        threads.append(QThread.currentThread())
        original(text)
    monkeypatch.setattr(window.status, 'setText', track)
    source, target = window.panes
    window.transfer(paths=[source.directory / 'Grüße.txt'], directory=target.directory)
    wait(app, lambda: not window.busy)
    assert threads and all(thread == app.thread() for thread in threads)


@pytest.mark.parametrize('language', ['de', 'en'])
def test_places_only_open_locations_and_management_is_in_settings(window, app, monkeypatch, language):
    from PySide6.QtWidgets import QPushButton
    calls = []
    monkeypatch.setattr(window, 'online_locations', lambda: calls.append('online'))
    monkeypatch.setattr(window, 'connections', lambda: calls.append('connections'))
    window.change_language(language)
    forbidden = {'Online-Orte …', 'Online locations …', 'Verbindungen …', 'Connections …'}
    buttons = [window.places.itemAt(i).widget() for i in range(window.places.count())]
    assert all(button.text() not in forbidden for button in buttons if isinstance(button, QPushButton))
    assert any(button.objectName() == 'place' for button in buttons if button)
    window.location_settings()
    settings = window.location_settings_dialog
    assert settings.online_button.text() == ('Online-Orte verwalten …' if language == 'de' else 'Manage online locations …')
    settings.online_button.click()
    assert calls == ['online'] and not settings.isVisible()
    app.sendPostedEvents(None, QEvent.DeferredDelete)
    window.location_settings()
    settings = window.location_settings_dialog
    assert settings.connections_button.text() == ('Verbindungen verwalten …' if language == 'de' else 'Manage connections …')
    settings.connections_button.click()
    assert calls == ['online', 'connections'] and not settings.isVisible()


@pytest.mark.parametrize(('error_number', 'key', 'dark'), [
    pytest.param(errno.EIO, 'transfer_error_remote_io', True, id='remote-io'),
    pytest.param(errno.EACCES, 'history_error_permission', True, id='permission-dark'),
    pytest.param(errno.EACCES, 'history_error_permission', False, id='permission-light'),
    pytest.param(getattr(errno, 'EDQUOT', None), 'history_error_quota', True, id='quota-dark'),
    pytest.param(getattr(errno, 'EDQUOT', None), 'history_error_quota', False, id='quota-light'),
])
def test_mounted_copy_io_failure_shows_resume_guidance_and_recovers(
    window, app, monkeypatch, error_number, key, dark,
):
    if error_number is None:
        pytest.skip('The system has no quota errno.')
    if window.dark != dark:
        window.toggle_theme()
    from opencommander import resumable_copy, transfer_store
    from opencommander.operations import FileEngine

    source, target = window.panes
    original = source.directory / 'Grüße.txt'
    payload = original.read_bytes()
    other = source.directory / 'Independent.txt'
    other.write_bytes(b'Independent synthetic file.')
    online = target.directory
    measure_mount = transfer_store.mount_identity

    def fixture_mount(path):
        if Path(path).is_relative_to(online):
            return dict(root=str(online), filesystem='fuse.rclone', device='loopback-fixture:')
        return measure_mount(path)

    disconnected = True
    copy = FileEngine.copy_file

    def write(engine, path, destination):
        if path == original and disconnected:
            raise OSError(error_number, 'synthetic remote write failure', str(destination))
        return copy(engine, path, destination)

    monkeypatch.setattr(transfer_store, 'mount_identity', fixture_mount)
    monkeypatch.setattr(resumable_copy, 'mount_identity', fixture_mount)
    monkeypatch.setattr(FileEngine, 'copy_file', write)
    window.transfer(paths=[original], directory=online)
    wait(app, lambda: any(card.state == 'blocked' for card in window.transfers.cards.values()))
    [blocked] = [card for card in window.transfers.cards.values() if card.state == 'blocked']
    identifier = blocked.job['id']
    guidance = window.tr_key(key)
    assert guidance == window.status.text()
    assert guidance in blocked.render() and blocked.resume.isEnabled() and not blocked.resume.isHidden()
    assert blocked.job['errors'][-1]['key'] == key
    assert not (online / original.name).exists()
    window.transfer(paths=[other], directory=online)
    wait(app, lambda: (online / other.name).is_file() and not window.busy)
    assert blocked.state == 'blocked' and (online / other.name).read_bytes() == other.read_bytes()
    disconnected = False
    window.transfers.resume_one(identifier)
    wait(app, lambda: blocked.state == 'complete' and not window.busy)
    assert (online / original.name).read_bytes() == original.read_bytes() == payload
    assert window.engine.history[-1]['transfer_errors'][-1]['key'] == key


def test_pause_resume_buttons_keep_pending_queue(window, app):
    import threading
    source, target = window.panes
    large = source.directory / 'large.bin'
    large.write_bytes(b'a' * 3 * 1024**2)
    small = source.directory / 'later.txt'
    small.write_text('queued copy')
    original = window.engine.copy_file
    entered = threading.Event()
    def pause_in_copy(src, dst):
        report = window.engine.progress
        def blocked_progress(count, name):
            entered.set()
            assert window.engine.cancel.wait(5)
            report(count, name)
        window.engine.progress = blocked_progress
        return original(src, dst)
    window.engine.copy_file = pause_in_copy
    window.transfer(paths=[large], directory=target.directory)
    wait(app, entered.is_set)
    window.transfer(paths=[small], directory=target.directory)
    assert window.pause_button.isVisible()
    window.pause_button.click()
    wait(app, lambda: not window.busy)
    assert window.resume_button.isVisible() and window.resume_button.isEnabled()
    assert len(window.engine.transfers.jobs()) == 2
    paused = next(job for job in window.engine.transfers.jobs() if job['status'] == 'paused')
    payload = Path(paused['roots'][0]['staging']) / 'payload'
    assert payload.stat().st_size == 1024**2
    assert not (target.directory / small.name).exists()
    window.engine.copy_file = original
    window.resume_button.click()
    wait(app, lambda: not window.busy and not window.operation_queue)
    assert (target.directory / large.name).read_bytes() == large.read_bytes()
    assert (target.directory / small.name).read_text() == 'queued copy'
    assert not window.engine.transfers.jobs()
    assert not window.resume_button.isVisible()


def test_close_saves_current_and_queued_copies_then_restart_resumes(window, app):
    import threading
    source, target = window.panes
    first = source.directory / 'first.bin'
    first.write_bytes(b'a' * 3 * 1024**2)
    second = source.directory / 'later.txt'
    second.write_text('queued copy')
    destination, state = target.directory, window.state_dir
    entered = threading.Event()
    original = window.engine.copy_file
    def wait_for_close(src, dst):
        report = window.engine.progress
        def blocked_progress(count, name):
            entered.set()
            assert window.engine.cancel.wait(5)
            report(count, name)
        window.engine.progress = blocked_progress
        return original(src, dst)
    window.engine.copy_file = wait_for_close
    window.transfer(paths=[first], directory=destination)
    wait(app, entered.is_set)
    window.transfer(paths=[second], directory=destination)
    window.close()
    wait(app, lambda: not window.isVisible(), timeout=10)
    assert not window.busy
    assert len(window.engine.transfers.jobs()) == 2
    restarted = MainWindow(state, source.directory, destination)
    restarted.show()
    try:
        wait(app, lambda: not restarted.busy and not restarted.engine.transfers.jobs(), timeout=10)
        assert (destination / first.name).read_bytes() == first.read_bytes()
        assert (destination / second.name).read_text() == 'queued copy'
        assert not list(destination.glob('.OpenCommanderTransfer-*'))
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible(), timeout=10)
        restarted.deleteLater()


@pytest.mark.parametrize('outcome', ['new', 'replace', 'changed', 'late_conflict'])
@pytest.mark.parametrize('source_kind', ['local', 'online'])
def test_online_zip_upload_recovers_after_app_restart(window, app, monkeypatch, outcome, source_kind):
    from hashlib import sha256
    import subprocess
    import threading
    import zipfile
    from types import SimpleNamespace
    from PySide6.QtWidgets import QFileDialog
    from opencommander import cloud_read, cloud_trash, online_ui, resumable_copy, transfer_store, ui
    from opencommander.filesystem import Entry
    from opencommander.operations import FileEngine

    source, other = window.panes
    original = source.directory / 'Grüße.txt'
    expected = original.read_bytes()
    profile = dict(id='oc_zip', kind='onedrive', name='OneDrive test')
    window.online_profiles = [profile]
    window.save_online_profiles()
    root = online_ui.mount_path(window.state_dir, profile['id'])
    folder = root / 'Test'
    folder.mkdir(parents=True)
    target = folder / 'Archive.zip'
    replace = outcome in ('replace', 'changed')
    if replace:
        with zipfile.ZipFile(target, 'w') as previous:
            previous.writestr('previous.txt', 'previous archive')
    previous_bytes = target.read_bytes() if replace else None

    local_mount = transfer_store.mount_identity
    identity = dict(root=str(root), filesystem='fuse.rclone', device=profile['id'] + ':')
    def mount_for(path):
        return identity if Path(path).is_relative_to(root) else local_mount(path)
    monkeypatch.setattr(transfer_store, 'mount_identity', mount_for)
    monkeypatch.setattr(resumable_copy, 'mount_identity', mount_for)
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path).is_relative_to(root))
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *_: root)
    remote_folder = []
    if replace:
        remote_folder.append(dict(Name=target.name, Path=target.name, ID='file_id', IsDir=False, Size=len(previous_bytes)))
    remote = {profile['id'] + ':': [dict(Name=folder.name, Path=folder.name, ID='parent_id', IsDir=True, Size=-1)],
              profile['id'] + ':' + folder.name: remote_folder}
    downloads = []
    if source_kind == 'online':
        source_profile = dict(id='oc_zip_input', kind='pcloud', name='pCloud test')
        window.online_profiles.append(source_profile)
        window.save_online_profiles()
        config = online_ui.private_config(window.state_dir)
        config.write_text('[oc_zip_input]\ntype = pcloud\n')
        original = online_ui.mount_path(window.state_dir, source_profile['id']) / 'Original.txt'
        row = dict(Name=original.name, Path=original.name, ID='original-id', Size=len(expected), IsDir=False)
        remote['oc_zip_input:'] = [row]
        digest = cloud_trash.configuration_digest(config, 'oc_zip_input:', 'pcloud')
        source.model.replace([Entry(original.name, original, False, len(expected),
                                    cloud_stamp=cloud_trash.selection_stamp(digest, row))])

        class Download:
            def __init__(self, command, *, stdout, **_kwargs):
                assert command[-1] == 'oc_zip_input:Original.txt'
                downloads.append(command[-1])
                self.returncode = 0
                stdout.write(expected)

            def __enter__(self):
                return self

            def __exit__(self, *_):
                return False

            def poll(self):
                return self.returncode

        monkeypatch.setattr(cloud_read, 'subprocess', SimpleNamespace(Popen=Download, DEVNULL=subprocess.DEVNULL))
    published = False

    def query(command, *_args, **_kwargs):
        if published and command[-1] == 'oc_zip:Test':
            return published_provider_rows(folder)
        return remote[command[-1]]

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    monkeypatch.setattr(QFileDialog, 'getSaveFileName', lambda *_args, **_kwargs: (str(target), 'ZIP'))
    monkeypatch.setattr(window, 'transfer_conflict_choice', lambda *_: 'replace')

    first_upload = threading.Event()
    report = FileEngine.report_transfer
    def interrupt_publication(engine, phase, name=''):
        nonlocal published
        report(engine, phase, name)
        if phase == 'verifying_provider':
            published = True
        if phase == 'publishing' and not first_upload.is_set():
            first_upload.set()
            assert engine.cancel.wait(5)
            engine.check_cancel()
    monkeypatch.setattr(FileEngine, 'report_transfer', interrupt_publication)
    source.table.selectionModel().select(source.proxy.index(0, 0),
                                       QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
    window.activate(source)
    window.actions['zip'].trigger()
    wait(app, first_upload.is_set)
    window.close()
    wait(app, lambda: not window.isVisible(), timeout=10)
    job, = window.engine.transfers.jobs()
    packed = Path(job['sources'][0])
    assert job['status'] == 'paused' and packed.is_file() and job['archive']['proof']['sha256']
    assert (target.read_bytes() if target.exists() else None) == previous_bytes
    assert 'zip-uploads' not in window.transfers.cards[job['id']].route.text()
    if source_kind == 'online':
        assert job['archive']['cloud_sources'][str(original)]['stamp'][1] == 'original-id'
        del remote['oc_zip_input:']
    else:
        original.write_bytes(b'Edited after the archive was prepared')
    if outcome == 'changed':
        remote_folder[0]['ID'] = 'different_file_id'
    elif outcome == 'late_conflict':
        # Provider knows about a file which the mount still doesn't show.
        remote_folder.append(dict(Name=target.name, Path=target.name, ID='new_file_id', IsDir=False, Size=16))

    restarted = MainWindow(window.state_dir, source.directory, other.directory)
    restarted.show()
    try:
        blocked = outcome in ('changed', 'late_conflict')
        if blocked:
            def stopped():
                card = restarted.transfers.cards.get(job['id'])
                return card is not None and card.state == 'blocked' and not restarted.busy
            wait(app, stopped)
            assert (target.read_bytes() if target.exists() else None) == previous_bytes
            assert packed.exists()
            assert restarted.engine.transfers.get(job['id'])['id'] == job['id']
            restarted.transfers.cards[job['id']].cancel.click()
        wait(app, lambda: not restarted.busy and not restarted.engine.transfers.jobs(), timeout=10)
        assert not packed.exists()
        if not blocked:
            assert sha256(target.read_bytes()).hexdigest() == job['archive']['proof']['sha256']
            with zipfile.ZipFile(target) as result:
                assert result.read(original.name) == expected
            operation = restarted.engine.history[-1]
            assert operation['label'] == 'zip' and operation['inputs'] == [str(original)]
            undone = QSignalSpy(restarted.operation_finished)
            restarted.actions['undo'].trigger()
            wait(app, lambda: undone.count() == 1)
            assert undone.at(0)[0] is None
        assert (target.read_bytes() if target.exists() else None) == previous_bytes
        if source_kind == 'online':
            assert downloads == ['oc_zip_input:Original.txt'] and not original.exists()
        else:
            assert original.read_bytes() == b'Edited after the archive was prepared'
        assert not list(folder.glob('.OpenCommanderTransfer-*'))
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible(), timeout=10)
        restarted.deleteLater()


@pytest.mark.parametrize('case', ['local_restart', 'online_restart', 'cancel_after_publish',
                                  'cancel_after_verified_publish', 'changed_folder', 'changed_payload', 'all_failed'])
def test_extraction_to_online_destination_preserves_queue_and_undo(window, app, monkeypatch, case):
    from hashlib import sha256
    from io import BytesIO
    from types import SimpleNamespace
    import subprocess
    import threading
    import zipfile
    from opencommander import cloud_read, cloud_trash, extract_upload, online_ui, resumable_copy, transfer_store, ui
    from opencommander.filesystem import Entry
    from opencommander.operations import Cancelled, FileEngine, UndoConflict

    left, right = window.panes
    destination_profile = dict(id='oc_output', kind='onedrive', name='Cloud target')
    source_profile = dict(id='oc_input', kind='dropbox', name='Cloud source')
    mount = online_ui.mount_path(window.state_dir, destination_profile['id'])
    source_mount = online_ui.mount_path(window.state_dir, source_profile['id'])
    online_source = case == 'online_restart'
    window.online_profiles = [destination_profile, source_profile] if online_source else [destination_profile]
    window.save_online_profiles()
    destination = mount / 'Output'
    destination.mkdir(parents=True)
    right.directory = destination
    archive = (source_mount if online_source else left.directory) / 'Übung.zip'
    data = BytesIO()
    with zipfile.ZipFile(data, 'w') as container:
        container.writestr('A.txt', 'published first')
        container.writestr('Folder.v1/B.txt', 'queued bytes')
        container.writestr('Folder.v1/Empty/', '')
    archive_bytes = data.getvalue() if case != 'all_failed' else b'not a ZIP'

    local_mount = transfer_store.mount_identity
    identity = dict(root=str(mount), filesystem='fuse.rclone', device='oc_output:')

    def mount_for(path):
        return identity if Path(path).is_relative_to(mount) else local_mount(path)

    monkeypatch.setattr(transfer_store, 'mount_identity', mount_for)
    monkeypatch.setattr(resumable_copy, 'mount_identity', mount_for)
    existing = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path).is_relative_to(mount) or existing(path))
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *_: mount)
    parent = dict(Name='Output', Path='Output', ID='folder', IsDir=True, Size=-1)
    archives = dict(Name=archive.name, Path=archive.name, ID='source', IsDir=False, Size=len(archive_bytes),
                    Hashes={'sha256': sha256(archive_bytes).hexdigest()})
    # The provider sees a conflicting folder which the mount's directory cache does not show.
    rows = {'oc_output:': [parent], 'oc_output:Output': [dict(Name='FOLDER.V1')], 'oc_input:': [archives]}
    published = False

    def query(command, *_args, **_kwargs):
        if published and command[-1].startswith('oc_output:Output'):
            path = command[-1].removeprefix('oc_output:Output').lstrip('/')
            return rows.get(command[-1], []) + published_provider_rows(destination / path, '--recursive' in command)
        return rows[command[-1]]

    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', query)
    if online_source:
        config = online_ui.private_config(window.state_dir)
        config.write_text('[oc_input]\ntype = dropbox\n')
        digest = cloud_trash.configuration_digest(config, 'oc_input:', 'dropbox')
        left.directory = source_mount
        left.model.replace([Entry(archive.name, archive, False, len(archive_bytes),
                                  cloud_stamp=cloud_trash.selection_stamp(digest, archives))])
        downloads = []

        class Fetch:
            def __init__(self, command, *, stdout, **_kwargs):
                downloads.append(command[-1])
                stdout.write(archive_bytes)

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

            def poll(self):
                return 0

            returncode = 0

        monkeypatch.setattr(cloud_read, 'subprocess', SimpleNamespace(Popen=Fetch, DEVNULL=subprocess.DEVNULL))
    else:
        archive.write_bytes(archive_bytes)
        left.refresh()
        wait(app, lambda: any(entry.path == archive for entry in left.model.entries))

    held = threading.Event()
    report = FileEngine.report_transfer
    cancel = case.startswith('cancel_')
    unverified = case == 'cancel_after_publish'

    def hold(engine, phase, name=''):
        nonlocal published
        report(engine, phase, name)
        if phase == 'verifying_provider':
            published = True
        if not held.is_set() and (phase, name) == (('verifying', 'A.txt') if unverified else ('publishing', 'Folder.v1')):
            held.set()
            assert engine.cancel.wait(5)
            engine.check_cancel()

    monkeypatch.setattr(FileEngine, 'report_transfer', hold)
    row = next(row for row in range(left.proxy.rowCount()) if left.entry_at(left.proxy.index(row, 0)).path == archive)
    left.table.selectionModel().select(left.proxy.index(row, 0), QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
    window.activate(left)
    finished = QSignalSpy(window.operation_finished)
    window.actions['extract'].trigger()
    if case == 'all_failed':
        wait(app, lambda: finished.count() == 1)
        job, = window.engine.transfers.jobs()
        operation, = window.engine.history
        assert job['status'] == 'blocked' and not operation['records'] and not window.engine.can_undo
        assert len(operation['archive_failures']) == 1 and archive.name in operation['archive_failures'][0]
        window.transfers.cards[job['id']].cancel.click()
        wait(app, lambda: finished.count() == 2)
        assert not window.engine.transfers.jobs() and not extract_upload.workspace(window.engine, job).exists()
        assert window.engine.history == [operation] and not list(destination.iterdir())
        return
    wait(app, held.is_set)
    job, = window.engine.transfers.jobs()
    assert len(job['extraction']['artifacts']) == 2 and (destination / 'A.txt').read_text() == 'published first'
    assert 'extracted-uploads' not in window.transfers.cards[job['id']].route.text()
    private = extract_upload.workspace(window.engine, job)
    if cancel:
        window.transfers.cards[job['id']].cancel.click()
        wait(app, lambda: finished.count() == 1)
        assert isinstance(finished.at(0)[0], Cancelled) and not private.exists()
        assert not list(destination.glob('Folder*'))
        window.actions['undo'].trigger()
        wait(app, lambda: finished.count() == 2)
        card = window.transfers.cards[job['id']]
        if unverified:
            assert isinstance(finished.at(1)[0], UndoConflict)
            assert card.job['unverified_publication']
            assert 'Ziel ungeprüft' in card.title.text()
            assert (destination / 'A.txt').read_text() == 'published first'
        else:
            assert finished.at(1)[0] is None and not (destination / 'A.txt').exists()
            assert not card.job.get('unverified_publication')
        assert archive.read_bytes() == archive_bytes
        return

    if online_source:
        # The copied outputs are sealed. Disconnecting the source must not reread it.
        window.online_profiles = [destination_profile]
        window.save_online_profiles()
    window.close()
    wait(app, lambda: not window.isVisible(), timeout=10)
    saved = window.engine.transfers.get(job['id'])
    assert saved['status'] == 'paused' and saved['roots'][0]['status'] == 'done'
    if not online_source:
        archive.write_bytes(b'changed after extraction')
    if case == 'changed_folder':
        parent['ID'] = 'different_folder'
    elif case == 'changed_payload':
        pending = next(Path(path) for path in saved['sources'] if Path(path).is_dir())
        (pending / 'B.txt').write_bytes(b'changed private payload')

    restarted = MainWindow(window.state_dir, left.directory, destination)
    restarted.show()
    try:
        blocked = case in ('changed_folder', 'changed_payload')
        if blocked:
            wait(app, lambda: job['id'] in restarted.transfers.cards and restarted.transfers.cards[job['id']].state == 'blocked')
            assert private.exists() and not list(destination.glob('Folder*'))
            if case == 'changed_payload':
                assert 'Extracted data changed' in restarted.transfers.cards[job['id']].error
            parent['ID'] = 'folder'
            restarted.transfers.cards[job['id']].cancel.click()
        wait(app, lambda: not restarted.busy and not restarted.engine.transfers.jobs(), timeout=10)
        assert not private.exists()
        if not blocked:
            published = destination / 'Folder.v1 (2)'
            assert (published / 'B.txt').read_bytes() == b'queued bytes' and (published / 'Empty').is_dir()
            assert not (destination / 'Folder.v1').exists()
        assert not list(destination.glob('.OpenCommanderTransfer-*'))
        operation, = restarted.engine.history
        assert operation['label'] == 'extract' and operation['inputs'] == [str(archive)]
        assert all(record['source'] == str(archive) and record['snapshot'] for record in operation['records'])
        done = QSignalSpy(restarted.operation_finished)
        restarted.actions['undo'].trigger()
        wait(app, lambda: done.count() == 1)
        assert done.at(0)[0] is None and not (destination / 'A.txt').exists() and not list(destination.glob('Folder*'))
        if online_source:
            assert downloads == ['oc_input:Übung.zip']
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible(), timeout=10)
        restarted.deleteLater()


def test_cancel_button_stops_real_copy_and_discards_queue(window, app):
    import threading
    source, target = window.panes
    first = source.directory / 'first.bin'
    first.write_bytes(b'a' * 2 * 1024**2)
    second = source.directory / 'later.txt'
    second.write_text('queued copy')
    entered = threading.Event()
    original = window.engine.copy_file
    def wait_for_cancel(src, dst):
        report = window.engine.progress
        def blocked_progress(count, name):
            entered.set()
            assert window.engine.cancel.wait(5)
            report(count, name)
        window.engine.progress = blocked_progress
        return original(src, dst)
    window.engine.copy_file = wait_for_cancel
    window.transfer(paths=[first], directory=target.directory)
    wait(app, entered.is_set)
    window.transfer(paths=[second], directory=target.directory)
    window.cancel_button.click()
    wait(app, lambda: not window.busy and not window.operation_queue)
    assert not window.engine.transfers.jobs()
    assert not list(target.directory.iterdir())
    assert first.exists() and second.exists()


@pytest.mark.parametrize('scenario', ['failed', 'mixed', 'cloud', 'cloud_source', 'occupied'])
def test_resume_all_preserves_cancelled_jobs_and_retries_only_saved_work(window, app, scenario):
    store = window.engine.transfers
    left, right = (pane.directory for pane in window.panes)
    binding = {'profile': 'qa-offline', 'scope': {'folder': '', 'kind': 'onedrive'}} if scenario == 'cloud' else None

    def saved(name, status):
        path = left / name
        path.write_bytes(name.encode())
        sources = {str(path): {'profile': 'qa-offline'}} if scenario == 'cloud_source' else None
        replacements = {}
        if scenario == 'occupied' and status == 'blocked':
            from opencommander.transfer_store import probe_conflicts
            (right / name).write_bytes(b'original approved destination')
            replacements[str(path)] = probe_conflicts(right, [name])[name]
        job = store.create([path], right, 'keep', cloud_target=binding, cloud_sources=sources,
                           replacements=replacements)
        job.update(status=status)
        if status == 'blocked':
            job['error'] = 'Previous QA failure'
        if status == 'paused':
            window.settings.setValue('transfer_manual_pause/' + job['id'], True)
        store.save(job)
        return job

    cancelled = saved('cancelled.txt', 'queued')
    store.finish(cancelled, 'cancelled')
    previous = store.finished_card(cancelled['id'])
    jobs = [saved('failed.txt', 'blocked')]
    if scenario == 'mixed':
        jobs.append(saved('paused.txt', 'paused'))
    window.resume_saved_transfers(automatic=True)
    assert window.resume_button.isVisible() and window.resume_button.isEnabled()
    assert not window.busy
    if scenario == 'occupied':
        (right / 'failed.txt').write_bytes(b'unrelated test file')
    else:
        assert not list(right.iterdir())
    window.resume_button.click()
    wait(app, lambda: not window.busy and not window.operation_queue)
    assert store.finished_card(cancelled['id']) == previous
    if scenario == 'occupied':
        [blocked] = store.jobs()
        assert blocked['id'] == jobs[0]['id'] and blocked['status'] == 'blocked'
        assert (right / 'failed.txt').read_bytes() == b'unrelated test file'
        stage = Path(blocked['roots'][0]['staging'])
        assert set(right.iterdir()) == {right / 'failed.txt', stage}
        assert (stage / 'payload').read_bytes() == (left / 'failed.txt').read_bytes()
        assert not window.engine.history
    elif scenario.startswith('cloud'):
        [blocked] = store.jobs()
        assert blocked['id'] == jobs[0]['id'] and blocked['status'] == 'blocked'
        assert blocked['errors'][-1]['key'] == 'transfer_error_cloud_binding'
        assert blocked['errors'][-2]['message'] == 'Previous QA failure'
        assert window.tr_key('transfer_error_cloud_binding') in window.transfers.cards[blocked['id']].render()
        assert not list(right.iterdir()) and not window.engine.history
    else:
        assert not store.jobs()
        assert len(window.engine.history) == len(jobs)
        assert {row['records'][0]['source'] for row in window.engine.history} == {j['sources'][0] for j in jobs}
        for job in jobs:
            assert store.finished_card(job['id'])['status'] == 'complete'
            source = Path(job['sources'][0])
            assert (right / source.name).read_bytes() == source.read_bytes()
        assert len(list(right.iterdir())) == len(jobs)


def test_unavailable_restored_copy_remains_saved_for_retry(window, app):
    source, target = window.panes
    destination = target.directory / 'not-connected'
    job = window.engine.transfers.create([source.directory / 'Grüße.txt'], destination, 'keep')
    window.resume_saved_transfers()
    wait(app, lambda: not window.busy)
    assert window.engine.transfers.get(job['id'])['status'] == 'blocked'
    assert window.resume_button.isVisible()
    destination.mkdir()
    window.resume_button.click()
    wait(app, lambda: not window.busy)
    assert (destination / 'Grüße.txt').exists()
    assert not window.engine.transfers.jobs()


def test_restart_keeps_user_paused_job_and_resumes_shutdown_checkpoint(window, app):
    source, target = (pane.directory for pane in window.panes)
    paused = source / 'Grüße.txt'
    checkpoint = source / 'checkpoint.txt'
    checkpoint.write_text('Resume automatically', encoding='utf-8')
    store = window.engine.transfers
    manual = store.create([paused], target, 'keep')
    shutdown = store.create([checkpoint], target, 'keep')
    for job in (manual, shutdown):
        window.transfers.add(job)
    window.transfers.pause_one(manual['id'])
    window.closing = True
    window.transfers.pause_one(shutdown['id'])
    window.close()
    wait(app, lambda: not window.isVisible())

    restarted = MainWindow(window.state_dir, source, target)
    restarted.show()
    try:
        wait(app, lambda: restarted.engine.transfers.finished_card(shutdown['id']))
        assert restarted.engine.transfers.get(manual['id'])['status'] == 'paused'
        assert not (target / paused.name).exists()
        assert (target / checkpoint.name).read_bytes() == checkpoint.read_bytes()
        restarted.transfers.cards[manual['id']].resume.click()
        wait(app, lambda: restarted.engine.transfers.finished_card(manual['id']))
        assert (target / paused.name).read_bytes() == paused.read_bytes()
        assert not restarted.settings.contains('transfer_manual_pause/' + manual['id'])
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible())
        restarted.deleteLater()


def test_parallel_transfers_have_independent_controls_and_responsive_gui(window, app, monkeypatch):
    import threading
    from opencommander.operations import FileEngine
    from PySide6.QtCore import QTimer
    source, target = window.panes
    first, second = source.directory / 'first.bin', source.directory / 'second.bin'
    first.write_bytes(b'a' * 2 * 1024**2)
    second.write_bytes(b'b' * 2 * 1024**2)
    entered = {first.name: threading.Event(), second.name: threading.Event()}
    release = {first.name: threading.Event(), second.name: threading.Event()}
    original = FileEngine.copy_file
    def blocked_copy(engine, src, dst):
        if src.name in entered and engine.resuming_copy:
            entered[src.name].set()
            assert release[src.name].wait(10)
        return original(engine, src, dst)
    monkeypatch.setattr(FileEngine, 'copy_file', blocked_copy)
    window.transfers.parallel.setValue(2)
    ticks = []
    timer = QTimer(window)
    timer.setInterval(10)
    timer.timeout.connect(lambda: ticks.append(time.monotonic()))
    timer.start()
    try:
        window.transfer(paths=[first], directory=target.directory)
        window.transfer(paths=[second], directory=target.directory)
        wait(app, lambda: all(event.is_set() for event in entered.values()))
        assert len(window.transfers.active) == 2
        cards = {Path(card.job['sources'][0]).name: card for card in window.transfers.cards.values()}
        one, two = cards[first.name], cards[second.name]
        one.minimize.setChecked(False)
        two.minimize.setChecked(False)
        window.transfers.toggle.click() if not window.transfers.toggle.isChecked() else None
        assert window.transfers.body.isVisible()
        QTest.mouseClick(one.minimize, Qt.LeftButton)
        assert not one.route.isVisible() and not one.details.isVisible()
        assert one.progress.isVisible() and one.pause.isVisible() and one.cancel.isVisible()
        assert two.route.isVisible() and two.details.isVisible()
        assert one.state == two.state == 'running'
        assert not one.engine.cancel.is_set() and not two.engine.cancel.is_set()
        QTest.mouseClick(one.minimize, Qt.LeftButton)
        assert one.route.isVisible() and one.details.isVisible()
        QTest.mouseClick(one.pause, Qt.LeftButton)
        assert one.state == 'pausing' and one.engine.pause.is_set() and one.engine.cancel.is_set()
        assert not two.engine.cancel.is_set()
        assert 'warte' in one.title.text() or 'waiting' in one.title.text()
        window.location_settings()
        assert window.location_settings_dialog.isVisible()
        window.location_settings_dialog.close()
        source.navigate(target.directory)
        wait(app, lambda: len(ticks) >= 5)
        assert max(b-a for a, b in zip(ticks, ticks[1:])) < .5
        release[first.name].set()
        wait(app, lambda: one.state == 'paused')
        assert two.state == 'running' and not two.engine.cancel.is_set()
        release[second.name].set()
        wait(app, lambda: two.state == 'complete' and not window.busy)
        assert not (target.directory / first.name).exists()
        assert (target.directory / second.name).read_bytes() == second.read_bytes()
        QTest.mouseClick(one.resume, Qt.LeftButton)
        wait(app, lambda: one.state == 'complete' and not window.busy)
        assert (target.directory / first.name).read_bytes() == first.read_bytes()
        assert len(window.engine.history) == 2
        window.transfers.clear_button.click()
        assert not window.transfers.cards
    finally:
        for event in release.values():
            event.set()
        timer.stop()


def test_parallel_conflicting_copy_and_move_wait_for_same_path(window, app, monkeypatch):
    import threading
    from opencommander.operations import FileEngine
    source, target = window.panes
    file = source.directory / 'Grüße.txt'
    third = source.directory / 'third'
    third.mkdir()
    entered, release = threading.Event(), threading.Event()
    original = FileEngine.copy_file
    def blocked_copy(engine, src, dst):
        if src == file and not entered.is_set():
            entered.set()
            assert release.wait(10)
        return original(engine, src, dst)
    monkeypatch.setattr(FileEngine, 'copy_file', blocked_copy)
    window.transfers.parallel.setValue(2)
    try:
        window.transfer(paths=[file], directory=target.directory)
        wait(app, entered.is_set)
        window.transfer(True, paths=[file], directory=third)
        assert len(window.transfers.active) == 1 and len(window.operation_queue) == 1
        pending = next(card for card in window.transfers.cards.values() if card.job.get('move'))
        assert pending.state == 'waiting'
        assert file.exists()
    finally:
        release.set()
    wait(app, lambda: not window.busy and not window.operation_queue)
    assert (target.directory / file.name).exists() and (third / file.name).exists() and not file.exists()


def test_parallel_cancel_one_preserves_other_transfer(window, app, monkeypatch):
    import threading
    from opencommander.operations import FileEngine
    source, target = window.panes
    files = [source.directory / name for name in ('cancel.bin', 'keep.bin')]
    for file in files:
        file.write_bytes(b'a' * 2 * 1024**2)
    entered = [threading.Event(), threading.Event()]
    release = threading.Event()
    original = FileEngine.copy_file
    def blocked_copy(engine, src, dst):
        if src in files:
            entered[files.index(src)].set()
            assert release.wait(10)
        return original(engine, src, dst)
    monkeypatch.setattr(FileEngine, 'copy_file', blocked_copy)
    window.transfers.parallel.setValue(2)
    try:
        for file in files:
            window.transfer(paths=[file], directory=target.directory)
        wait(app, lambda: all(event.is_set() for event in entered))
        card = next(card for card in window.transfers.cards.values() if card.job['sources'] == [str(files[0])])
        QTest.mouseClick(card.cancel, Qt.LeftButton)
        assert card.state == 'cancelling' and card.engine.cancel.is_set()
        other = next(c for c in window.transfers.active.values() if c is not card)
        assert not other.engine.cancel.is_set()
    finally:
        release.set()
    wait(app, lambda: not window.busy)
    assert card.state == 'cancelled' and other.state == 'complete'
    assert not (target.directory / files[0].name).exists()
    assert (target.directory / files[1].name).exists()


def test_parallel_close_saves_all_active_transfers(window, app, monkeypatch):
    import threading
    from opencommander.operations import FileEngine
    source, target = window.panes
    files = [source.directory / name for name in ('first.bin', 'second.bin')]
    for file in files:
        file.write_bytes(b'a' * 2 * 1024**2)
    entered = [threading.Event(), threading.Event()]
    original = FileEngine.copy_file
    def wait_for_pause(engine, src, dst):
        if src in files:
            entered[files.index(src)].set()
            assert engine.cancel.wait(10)
        return original(engine, src, dst)
    monkeypatch.setattr(FileEngine, 'copy_file', wait_for_pause)
    window.transfers.parallel.setValue(2)
    for file in files:
        window.transfer(paths=[file], directory=target.directory)
    wait(app, lambda: all(event.is_set() for event in entered))
    minimized = next(iter(window.transfers.cards.values()))
    minimized.minimize.setChecked(True)
    minimized_id = minimized.job['id']
    window.close()
    wait(app, lambda: not window.isVisible(), timeout=10)
    assert len(window.engine.transfers.jobs()) == 2
    assert all(job['status'] == 'paused' for job in window.engine.transfers.jobs())
    monkeypatch.setattr(FileEngine, 'copy_file', original)
    restored = MainWindow(window.state_dir, source.directory, target.directory)
    restored.show()
    try:
        assert restored.transfers.parallel.value() == 2
        wait(app, lambda: minimized_id in restored.transfers.cards)
        assert restored.transfers.cards[minimized_id].minimize.isChecked()
        wait(app, lambda: not restored.busy and not restored.engine.transfers.jobs(), timeout=10)
        assert all((target.directory / file.name).read_bytes() == file.read_bytes() for file in files)
    finally:
        restored.close()
        wait(app, lambda: not restored.isVisible(), timeout=10)
        restored.deleteLater()


def test_transfer_resource_checks_never_probe_provider_paths(tmp_path, monkeypatch):
    import opencommander.filesystem as fs
    from opencommander.transfers_ui import resources, conflicts
    remote = tmp_path / 'provider'
    remote.mkdir()
    monkeypatch.setattr(fs, 'remote_location', lambda path: remote == Path(path) or remote in Path(path).parents)
    if os.name == 'nt':
        from opencommander import provider_mounts
        monkeypatch.setattr(provider_mounts, '_roots', {remote})
    probe = Path.is_symlink
    def local_only(path):
        assert not fs.remote_location(path), 'GUI must not stat a provider'
        return probe(path)
    monkeypatch.setattr(Path, 'is_symlink', local_only)
    alias = tmp_path / 'alias'
    alias.symlink_to(remote, target_is_directory=True)
    copy = dict(sources=[str(remote / 'source')], directory=str(tmp_path / 'destination'))
    move = dict(sources=[str(alias / 'source')], directory=str(tmp_path / 'other'), move=True)
    assert conflicts(resources(copy), resources(move))



@pytest.mark.skipif(os.name == 'nt', reason='Linux path reservation probes aliases one component at a time')
def test_blocked_transfer_keeps_reservation_when_mount_path_is_inaccessible(tmp_path, monkeypatch):
    from opencommander.transfers_ui import conflicts, resources

    mount = tmp_path / 'unavailable_mount'
    mount.mkdir()
    alias = tmp_path / 'target_alias'
    alias.symlink_to(mount, target_is_directory=True)
    inaccessible = mount / 'private'
    original_probe = Path.is_symlink

    def probe(path):
        if path == inaccessible:
            raise PermissionError(path)
        return original_probe(path)

    monkeypatch.setattr(Path, 'is_symlink', probe)
    copy = dict(sources=[str(tmp_path / 'payload')], directory=str(alias / 'private'))
    reservations = resources(copy)
    assert (alias / 'private' / 'payload', True) in reservations
    assert (inaccessible / 'payload', True) in reservations
    assert conflicts(reservations, [(inaccessible / 'payload', False)])
    assert not conflicts(reservations, [(tmp_path / 'other', True)])


def test_parallel_paused_job_reserves_source_against_later_move(window, app, monkeypatch):
    import threading
    from opencommander.operations import FileEngine
    source, target = window.panes
    file = source.directory / 'Grüße.txt'
    other = source.directory / 'other'
    other.mkdir()
    entered = threading.Event()
    original = FileEngine.copy_file
    def wait_pause(engine, src, dst):
        entered.set()
        assert engine.cancel.wait(10)
        return original(engine, src, dst)
    monkeypatch.setattr(FileEngine, 'copy_file', wait_pause)
    window.transfers.parallel.setValue(2)
    window.transfer(paths=[file], directory=target.directory)
    wait(app, entered.is_set)
    card = next(iter(window.transfers.cards.values()))
    card.pause.click()
    wait(app, lambda: not window.busy)
    monkeypatch.setattr(FileEngine, 'copy_file', original)
    window.transfer(True, paths=[file], directory=other)
    move = next(card for card in window.transfers.cards.values() if card.job.get('move'))
    assert move.state == 'waiting' and not window.busy and file.exists()
    card.resume.click()
    wait(app, lambda: not window.busy and not window.operation_queue)
    assert card.state == move.state == 'complete'
    assert (target.directory / file.name).exists() and (other / file.name).exists()


def test_parallel_reserves_keep_both_filename_family(tmp_path):
    from opencommander.transfers_ui import conflicts, resources
    a = dict(sources=[str(tmp_path / 'a' / 'photo.jpg')], directory=str(tmp_path / 'target'))
    b = dict(sources=[str(tmp_path / 'b' / 'photo (2).jpg')], directory=str(tmp_path / 'target'))
    assert conflicts(resources(a), resources(b))
    b['sources'] = [str(tmp_path / 'b' / 'other.jpg')]
    assert not conflicts(resources(a), resources(b))


def test_parallel_reserves_target_when_keep_both_can_shorten_name(tmp_path):
    from opencommander.transfers_ui import conflicts, resources

    target = tmp_path / 'target'
    originals = tmp_path / 'source'
    long_name = 'a' * 251 + '.txt'
    copy = dict(sources=[str(originals / long_name)], directory=str(target), component_budget=(255, False))
    rename = dict(sources=[str(originals / ('a' * 247 + ' (2).txt'))], directory=str(target), component_budget=(255, False))
    assert conflicts(resources(copy), resources(rename))
    rename['directory'] = str(tmp_path / 'elsewhere')
    assert not conflicts(resources(copy), resources(rename))


def test_refresh_preserves_selection_while_copy_changes_directory(window, app):
    pane = window.panes[0]
    selected = pane.directory / 'Grüße.txt'
    pane.table.selectRow(0)
    (pane.directory / 'new.txt').write_text('arrived during copy')
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 2 and not pane.loading_bar.isVisible())
    assert [entry.path for entry in pane.selected()] == [selected]
    assert pane.entry_at(pane.table.currentIndex()).path == selected
    selected.unlink()
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 1 and not pane.loading_bar.isVisible())
    assert not pane.selected()


def test_file_model_formats_only_requested_cells_and_handles_invalid_dates(window, monkeypatch):
    from opencommander import ui
    from opencommander.filesystem import Entry
    pane = window.panes[0]
    entries = [Entry('example.txt', pane.directory / 'example.txt', False, 2048, 1e30)]
    pane.model.replace(entries)
    calls = []
    original = ui.human_size
    monkeypatch.setattr(ui, 'human_size', lambda size: (calls.append(size), original(size))[1])
    assert pane.model.data(pane.model.index(0, 0)) == 'example.txt'
    assert pane.model.data(pane.model.index(0, 3)) == '—'
    assert not calls
    for _ in range(10):
        assert pane.model.data(pane.model.index(0, 1)) == '2.0 KiB'
    assert calls == [2048]
    entries[0].path = pane.directory / 'archive.zip'
    entries[0].member = 'example.txt'
    assert pane.model.data(pane.model.index(0, 2)) == 'TXT'
    assert pane.model.data(pane.model.index(0, 2), Qt.UserRole) == '.txt'
    entries[0].size = 4096
    pane.model.replace(entries)
    assert pane.model.data(pane.model.index(0, 1)) == '4.0 KiB'


def test_transfer_duration_and_idle_rendering(window, monkeypatch):
    job = window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],
                                        window.panes[1].directory, 'keep', [])
    card = window.transfers.add(job)
    card.state = 'paused'
    card.previous_elapsed = 7385
    card.metrics = dict(bytes_done=1024, bytes_total=2048, files_done=0, files_total=1,
                        phase='copying', name='Grüße.txt')
    window.change_language('de')
    window.transfers.render()
    assert 'Zeit insgesamt (aktiv) 2 h 3 min 5 s' in card.details.text()
    assert not window.transfers.timer.isActive()
    calls = []
    original = card.details.setText
    monkeypatch.setattr(card.details, 'setText', lambda text: (calls.append(text), original(text)))
    for _ in range(10):
        window.transfers.render()
    assert not calls
    window.change_language('en')
    window.transfers.render()
    assert 'Total active time 2 h 3 min 5 s' in card.details.text()
    assert calls
    window.engine.transfers.delete(job['id'])
    card.state = 'cancelled'
    window.transfers.clear_completed()


def test_hidden_history_defers_widget_rebuild(window, app):
    window.history_dock.hide()
    history = window.history_panel
    source = window.panes[0].directory / 'Grüße.txt'
    window.engine.transfer([source], window.panes[1].directory)
    window.reload_history()
    assert history.dirty
    assert history.list.count() == 0
    window.history_dock.show()
    app.processEvents()
    assert not history.dirty
    assert history.list.count() == 1
    assert history.list.itemWidget(history.list.item(0)) is not None


def test_independent_removal_runs_during_copy_and_preserves_worker_state(window, app, monkeypatch):
    import threading
    from opencommander.operations import FileEngine
    from opencommander.cloud_listing import CloudListings
    source, target = window.panes
    file = source.directory / 'Grüße.txt'
    removed = source.directory / 'remove.txt'
    removed.write_text('recover this independently')
    source.refresh()
    wait(app, lambda: {entry.path for entry in source.model.entries} == {removed, file})
    entered, release = threading.Event(), threading.Event()
    original = FileEngine.copy_file
    def copying(engine, src, dst):
        if src == file:
            entered.set()
            assert release.wait(5)
        return original(engine, src, dst)
    monkeypatch.setattr(FileEngine, 'copy_file', copying)
    window.cloud_listings = CloudListings()
    window.transfer(paths=[file], directory=target.directory)
    wait(app, entered.is_set)
    try:
        window.run_trash([removed])
        wait(app, lambda: not window.transfers.generic_running)
        wait(app, lambda: [entry.path for entry in source.model.entries] == [file])
        assert source.proxy.rowCount() == 1
        assert not removed.exists()
        assert window.busy and window.transfers.active
        assert not window.engine.cancel.is_set()
        assert window.cloud_listings.revision > 0
        record = next(op for op in window.engine.history if op['label'] == 'trash')
        assert Path(record['records'][0]['destination']).read_text() == 'recover this independently'
    finally:
        release.set()
    wait(app, lambda: not window.busy)
    assert (target.directory / file.name).read_bytes() == file.read_bytes()
    window.undo(record['id'])
    wait(app, lambda: not window.busy)
    wait(app, lambda: {entry.path for entry in source.model.entries} == {removed, file})
    assert source.proxy.rowCount() == 2
    assert removed.read_text() == 'recover this independently'


def test_removing_copy_source_waits_until_copy_completes(window, app, monkeypatch):
    import threading
    from opencommander.operations import FileEngine
    source, target = window.panes
    file = source.directory / 'Grüße.txt'
    entered, release = threading.Event(), threading.Event()
    original = FileEngine.copy_file
    def copying(engine, src, dst):
        entered.set()
        assert release.wait(5)
        return original(engine, src, dst)
    monkeypatch.setattr(FileEngine, 'copy_file', copying)
    window.transfer(paths=[file], directory=target.directory)
    wait(app, entered.is_set)
    try:
        window.run_trash([file])
        assert len(window.operation_queue) == 1
        assert 'Wartet' in window.status.text()
        assert 'wartend' in window.transfers.toggle.text()
        assert file.exists()
    finally:
        release.set()
    wait(app, lambda: not window.busy and not window.operation_queue)
    assert not file.exists()
    assert (target.directory / file.name).read_text() == 'Hello from OpenCommander'


def test_paused_transfer_source_is_protected_from_removal(window, app):
    source, target = window.panes
    file = source.directory / 'Grüße.txt'
    job = window.engine.transfers.create([file], target.directory, 'keep')
    card = window.transfers.add(job)
    card.state = 'paused'
    window.run_trash([file])
    app.processEvents()
    assert file.exists() and len(window.operation_queue) == 1
    assert not window.transfers.generic_running
    window.transfers_paused = True
    window.transfers.cancel_one(job['id'])
    wait(app, lambda: not window.busy and not window.operation_queue)
    assert not file.exists()
    assert window.transfers_paused  # Cancelling the conflicting job releases removal, not the copy pause.
    window.transfers.clear_completed()


@pytest.mark.parametrize(('edited_in_another_app', 'resume_copy'), [(False, False), (True, False), (False, True)])
def test_filesystem_rename_waits_for_paused_copy_and_keeps_source_identity(window, app, monkeypatch,
                                                                        edited_in_another_app, resume_copy):
    from PySide6.QtWidgets import QInputDialog

    left, right = window.panes
    original = left.directory / 'Grüße.txt'
    initial = original.read_bytes()
    unrelated = left.directory / 'Unrelated.txt'
    unrelated.write_text('Unrelated synthetic data')
    names = {original.name: 'Überarbeitet [1].txt', unrelated.name: 'Unrelated renamed.txt'}
    monkeypatch.setattr(QInputDialog, 'getText', lambda *_, text: (names[text], True))
    left.refresh()
    wait(app, lambda: left.proxy.rowCount() == 2)
    window.activate(left)
    job = window.engine.transfers.create([original], right.directory, 'keep')
    card = window.transfers.add(job)
    card.state = 'paused'

    def rename(path):
        index = next(left.proxy.index(row, 0) for row in range(left.proxy.rowCount())
                     if left.entry_at(left.proxy.index(row, 0)).path == path)
        left.table.selectionModel().select(index, QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
        window.actions['rename'].trigger()

    rename(original)
    wait(app, lambda: len(window.operation_queue) == 1)
    assert window.status.text() == (window.tr_key('rename') + ' · ' + original.name + ' · ' +
                                    window.tr_key('transfer_state_waiting'))
    assert original.read_bytes() == initial
    assert not (left.directory / names[original.name]).exists()
    rename(unrelated)
    independent = left.directory / names[unrelated.name]
    wait(app, lambda: independent.is_file() and not window.busy)
    assert independent.read_text() == 'Unrelated synthetic data'
    assert len(window.operation_queue) == 1 and card.state == 'paused'

    if edited_in_another_app:
        original.write_bytes(b'New synthetic revision')
    if resume_copy:
        window.transfers.resume_one(job['id'])
    else:
        window.transfers.cancel_one(job['id'])
    wait(app, lambda: not window.operation_queue and not window.busy)
    destination = left.directory / names[original.name]
    if edited_in_another_app:
        assert original.read_bytes() == b'New synthetic revision' and not destination.exists()
        assert 'Source changed' in window.status.text()
    else:
        assert not original.exists() and destination.read_bytes() == initial
    if resume_copy:
        assert (right.directory / original.name).read_bytes() == initial
    else:
        assert not list(right.directory.iterdir())


def test_large_history_creates_only_visible_cards_and_releases_old_cards(window, app):
    original = window.engine.history[:]
    window.engine.history[:] = [dict(id=f'fixture-{i}', label='copy', time=1700000000+i,
                                    records=[], inputs=[]) for i in range(1000)]
    try:
        history = window.history_panel
        window.reload_history()
        window.history_dock.show()
        wait(app, lambda: bool(history.cards))
        assert history.list.count() == 50 and history.page == 0
        assert history.page_label.text() == '1 / 20 · 1000'
        assert history.list.item(0).data(Qt.UserRole) == 'fixture-999'
        assert len(history.cards) <= 6
        history.last.click()
        assert history.page == 19 and history.list.item(0).data(Qt.UserRole) == 'fixture-49'
        item = history.list.item(49)
        history.list.scrollToItem(item)
        wait(app, lambda: 49 in history.cards)
        assert history.cards[49].operation['id'] == 'fixture-0'
        assert len(history.cards) <= 6 and 0 not in history.cards
        from opencommander.history_ui import HistoryCard
        app.sendPostedEvents(None, QEvent.DeferredDelete)
        assert len(history.list.findChildren(HistoryCard)) <= 6
        history.first.click()
        assert history.page == 0 and history.list.item(0).data(Qt.UserRole) == 'fixture-999'
    finally:
        window.engine.history[:] = original
        window.reload_history()


@pytest.mark.parametrize('result', ['success', 'busy', 'unconfirmed', 'queued', 'wrong_mount'])
def test_online_disconnect_retains_tabs_and_work(window, app, monkeypatch, cloud_tree_fixture, result):
    from types import SimpleNamespace
    from PySide6.QtCore import QThread
    from PySide6.QtWidgets import QMessageBox
    from opencommander import online_ui, transfer_store, ui, windows_mounts

    root, projects, _, _, _, reads = cloud_tree_fixture
    [profile] = window.online_profiles
    identity = Path(online_ui.private_config(window.state_dir)).read_text()
    left, right = window.panes
    left.navigate(root)
    wait(app, lambda: left.listed_location == left.location())
    left.navigate(projects)
    wait(app, lambda: left.listed_location == left.location() and not window.tasks)
    left.table.selectRow(0)
    tabs = list(left.navigation)
    selected = left.selected()
    reads_before_disconnect = list(reads)
    if result == 'queued':
        job = window.engine.transfers.create([right.directory / 'pending.txt'], projects, 'keep')
        job['status'] = 'paused'
        window.engine.transfers.save(job)
    disconnects = []
    mounted = True

    def remote(path):
        return Path(path).is_relative_to(root) and mounted

    monkeypatch.setattr(online_ui, 'remote_location', remote)
    monkeypatch.setattr(ui, 'remote_location', remote)
    monkeypatch.setattr(transfer_store, 'mount_identity',
                        lambda _path: dict(root=str(root), filesystem='fuse.rclone',
                                           device='other:' if result == 'wrong_mount' else 'oc_tree:'))
    monkeypatch.setattr(online_ui.shutil, 'which', lambda _: '/fixture/fusermount3')

    def outcome():
        nonlocal mounted
        disconnects.append((QThread.currentThread(), window.busy))
        if result == 'success':
            mounted = False

    def unmount(*args, **kwargs):
        assert args[0] == ['/fixture/fusermount3', '-u', str(root)]
        outcome()
        return SimpleNamespace(returncode=int(result == 'busy'))

    def windows_unmount(path):
        assert path == root
        outcome()
        if result in ('busy', 'wrong_mount'):
            raise RuntimeError(window.tr_key('connection_disconnect_failed'))

    monkeypatch.setattr(online_ui.subprocess, 'run', unmount)
    monkeypatch.setattr(windows_mounts, 'unmount', windows_unmount)
    if result in ('success', 'queued'):
        monkeypatch.setattr(QMessageBox, 'question', lambda *_args: QMessageBox.Yes)
        left.connection_menu.aboutToShow.emit()
        action = next(item for item in left.connection_menu.actions() if item.objectName() == 'connection_disconnect')
        action.trigger()
        wait(app, lambda: not window.busy)
        status = window.status.text()
    else:
        dialog = online_ui.OnlineDialog(window)
        dialog.disconnect_saved()
        wait(app, lambda: not dialog.pending)
        status = dialog.status.text()
        dialog.close()
    assert left.directory == projects and left.navigation == tabs and left.connection_actions.isVisible()
    assert window.online_profiles == [profile] and online_ui.private_config(window.state_dir).read_text() == identity
    assert not window.busy
    if result == 'success':
        assert not left.remote and not left.selected()
        assert reads == reads_before_disconnect
        assert status == window.tr_key('connection_disconnected')
        mounted_profiles = []
        def reconnect(_main, saved, _cancel):
            nonlocal mounted
            mounted_profiles.append(saved['id'])
            mounted = True
            return root
        monkeypatch.setattr(online_ui, 'mount_profile', reconnect)
        left.connection_menu.aboutToShow.emit()
        next(item for item in left.connection_menu.actions() if item.objectName() == 'connection_reconnect').trigger()
        wait(app, lambda: left.remote and left.proxy.rowCount() > 0)
        assert mounted_profiles == [profile['id']] and left.directory == projects and left.navigation == tabs
    else:
        assert left.remote and left.selected() == selected
        if result == 'queued':
            assert not disconnects and window.engine.transfers.get(job['id']) == job
            assert status == window.tr_key('connection_transfer_in_use')
        elif result == 'wrong_mount' and os.name != 'nt':
            assert not disconnects and status == window.tr_key('connection_changed')
        else:
            assert status == window.tr_key('connection_disconnect_failed')
    assert all(thread != app.thread() and busy for thread, busy in disconnects)


def test_media_removal_waits_for_its_own_operation(window, app, monkeypatch):
    import threading
    from PySide6.QtGui import QImage, QColor
    from PySide6.QtWidgets import QMessageBox
    from opencommander.media import MediaViewer
    from opencommander.filesystem import Entry
    from opencommander.operations import FileEngine
    directory = window.panes[0].directory
    entries = []
    for name in ['first.jpg', 'second.jpg']:
        path = directory / name
        image = QImage(20, 20, QImage.Format_RGB32)
        image.fill(QColor('blue'))
        assert image.save(str(path))
        entries.append(Entry(name, path, False, path.stat().st_size))
    viewer = MediaViewer(window, entries, 0)
    viewer.show()
    entered, release = threading.Event(), threading.Event()
    original = FileEngine.trash
    def removing(engine, paths, **kwargs):
        entered.set()
        assert release.wait(5)
        return original(engine, paths, **kwargs)
    monkeypatch.setattr(FileEngine, 'trash', removing)
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)
    wait(app, viewer.delete_button.isEnabled)
    viewer.trash_current()
    wait(app, entered.is_set)
    try:
        window.operation_finished.emit(None)  # Completion of an unrelated copy.
        app.processEvents()
        assert viewer.deleting and len(viewer.entries) == 2
        assert entries[0].path.exists()
    finally:
        release.set()
    wait(app, lambda: not viewer.deleting)
    assert len(viewer.entries) == 1 and viewer.entries[0].name == 'second.jpg'
    assert not entries[0].path.exists()
    viewer.close()


def test_cancel_queued_preview_removal_restores_viewer_controls(window, app, monkeypatch):
    from PySide6.QtGui import QImage, QColor
    from PySide6.QtWidgets import QMessageBox
    from opencommander.media import MediaViewer
    from opencommander.filesystem import Entry
    source, target = window.panes
    path = source.directory / 'queued.jpg'
    image = QImage(20, 20, QImage.Format_RGB32)
    image.fill(QColor('green'))
    assert image.save(str(path))
    job = window.engine.transfers.create([path], target.directory, 'keep')
    card = window.transfers.add(job)
    card.state = 'paused'
    viewer = MediaViewer(window, [Entry(path.name, path, False, path.stat().st_size)], 0)
    viewer.show()
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)
    wait(app, viewer.delete_button.isEnabled)
    viewer.trash_current()
    assert viewer.deleting and window.operation_queue
    window.cancel_operations()
    assert not viewer.deleting
    assert path.exists() and len(viewer.entries) == 1
    assert not window.operation_queue
    wait(app, lambda: not window.busy)
    viewer.close()


def test_place_drop_reorders_persists_and_does_not_open(window, app, monkeypatch):
    from PySide6.QtGui import QDragEnterEvent
    from PySide6.QtCore import QPoint, QSettings
    from opencommander.places_ui import PLACE_MIME, load_order
    buttons = window.place_buttons
    source, target = buttons[-1], buttons[0]
    clicked = QSignalSpy(source.clicked)
    mime = QMimeData()
    mime.setData(PLACE_MIME, source.place_key.encode())

    class Enter(QDragEnterEvent):
        def source(self):
            return source

    class Drop(QDropEvent):
        def source(self):
            return source

    enter = Enter(QPoint(1, 10), Qt.MoveAction, mime, Qt.LeftButton, Qt.NoModifier)
    target.dragEnterEvent(enter)
    assert enter.isAccepted() and target.drop_before is True
    drop = Drop(QPointF(1, 10), Qt.MoveAction, mime, Qt.LeftButton, Qt.NoModifier)
    target.dropEvent(drop)
    assert drop.isAccepted() and clicked.count() == 0
    assert window.place_buttons[0] is source
    saved = QSettings(str(window.state_dir / 'settings.ini'), QSettings.IniFormat)
    assert load_order(saved.value('place_order'))[0] == source.place_key
    # Device scans and language/theme rebuilds retain the new order.
    window.update_places()
    assert window.place_buttons[0].place_key == source.place_key
    assert clicked.count() == 0


def test_places_reject_file_transfer_drops(window):
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(window.panes[0].directory / 'Grüße.txt'))])
    drop = QDropEvent(QPointF(1, 10), Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
    before = [button.place_key for button in window.place_buttons]
    window.place_buttons[0].dropEvent(drop)
    assert not drop.isAccepted()
    assert before == [button.place_key for button in window.place_buttons]
    assert not window.busy


def test_place_icons_distinguish_cloud_and_server_profiles(window, app):
    kinds = ('pcloud', 'iclouddrive', 'webdav', 'ftp', 'ftps', 'sftp')
    window.online_profiles = [dict(id=f'oc_{i}', name=f'QA {kind}', kind=kind)
                              for i, kind in enumerate(kinds)]
    window.update_places()
    for dark in (False, True):
        if window.dark != dark:
            window.toggle_theme()
        app.processEvents()
        buttons = {button.text(): button for button in window.place_buttons}
        for size in (16, 24):
            images = set()
            for kind in kinds:
                button = buttons[f'QA {kind}']
                image = button.icon().pixmap(size, size).toImage()
                assert not image.isNull()
                images.add(bytes(image.constBits()))
            assert len(images) == len(kinds)


def test_online_place_icons_keep_names_and_unavailable_order(window, app, monkeypatch, tmp_path):
    from opencommander.online_ui import mount_path
    profiles = [dict(id='oc_' + str(index), name=name, kind=kind)
                for index, (name, kind) in enumerate([
                    ('OneDrive Nikki', 'onedrive'), ('Drive Reisen', 'drive'),
                    ('Dropbox Fotos', 'dropbox'), ('iCloud', 'iclouddrive'),
                    ('pCloud online', 'pcloud'), ('Team WebDAV', 'webdav')])]
    window.online_profiles = profiles
    window.external_cloud_profiles = [dict(id='external_fixture', name='Google extern', kind='drive',
                                           external=True, mount_root=str(tmp_path / 'external'))]
    window.update_places()
    for profile in profiles:
        button = next(b for b in window.place_buttons if b.text() == profile['name'])
        assert not button.icon().pixmap(24, 24).isNull()
    assert not next(b for b in window.place_buttons if b.text() == 'Google extern').icon().isNull()
    source = 'online:' + profiles[2]['id']
    window.reorder_place(source, 'trash', True)
    window.online_profiles = profiles[:2] + profiles[3:]
    window.update_places()
    window.reorder_place('trash', 'online:' + profiles[0]['id'], False)
    window.online_profiles = profiles
    window.update_places()
    assert window.place_buttons[0].place_key == source
    opened = []
    monkeypatch.setattr(window, 'open_online_profile', opened.append)
    next(b for b in window.place_buttons if b.place_key == source).click()
    assert opened == [profiles[2]]


def test_place_rebuild_waits_for_active_drag(window):
    before = list(window.place_buttons)
    window.place_drag_active = True
    window.update_places()
    assert window.places_update_pending and window.place_buttons == before
    window.place_drag_active = False
    window.update_places()
    assert window.place_buttons != before


def test_place_drag_release_never_activates_shortcut(window, app, monkeypatch):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QMouseEvent
    from opencommander import places_ui
    source = window.place_buttons[0]
    clicked = QSignalSpy(source.clicked)
    captured = {}

    class Drag:
        def __init__(self, parent):
            assert parent is source
        def setMimeData(self, mime):
            captured['mime'] = mime
        def setPixmap(self, pixmap):
            assert not pixmap.isNull()
        def setHotSpot(self, point):
            pass
        def exec(self, action):
            assert action == Qt.MoveAction
            window.update_places()
            assert window.place_drag_active and window.places_update_pending

    monkeypatch.setattr(places_ui, 'QDrag', Drag)
    QTest.mousePress(source, Qt.LeftButton, pos=QPoint(2, 2))
    move = QMouseEvent(QEvent.MouseMove, QPointF(30, 2), QPointF(30, 2),
                       Qt.NoButton, Qt.LeftButton, Qt.NoModifier)
    source.mouseMoveEvent(move)
    QTest.mouseRelease(source, Qt.LeftButton, pos=QPoint(30, 2))
    assert clicked.count() == 0
    assert captured['mime'].hasFormat(places_ui.PLACE_MIME)
    assert not captured['mime'].hasUrls()
    assert not window.place_drag_active
    app.processEvents()


def test_resume_card_keeps_progress_during_preflight_and_retains_error(window, app, monkeypatch):
    import threading
    job = window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],
                                        window.panes[1].directory, 'keep')
    job.update(status='blocked', error='Test: provider unavailable',
               progress=dict(phase='copying', name='Grüße.txt', bytes_done=1024,
                             bytes_total=2048, files_done=1, files_total=2))
    window.engine.transfers.save(job)
    card = window.transfers.add(job)
    entered, release = threading.Event(), threading.Event()
    def preflight(identifier, engine):
        entered.set()
        assert release.wait(10)
        engine.transfers.delete(identifier)
        return {}
    monkeypatch.setattr(window, 'run_copy_job', preflight)
    window.change_language('de')
    try:
        card.resume.click()
        wait(app, entered.is_set)
        window.transfers.render()
        assert card.progress.value() == 50
        assert 'Gespeicherten Stand prüfen' in card.details.text()
        assert 'Letzter Fehler vor Fortsetzung: Test: provider unavailable' in card.details.text()
        assert '0.0 B/s' in card.details.text() or '0 B/s' in card.details.text()
        card.pending_metrics[0] = dict(card.metrics, resume_files_total=1,
            resume_files_checked=0, resume_bytes_total=1024, resume_bytes_checked=512)
        window.transfers.render()
        assert 'Geprüft: 0 / 1 gespeicherte Dateien' in card.details.text()
    finally:
        release.set()
        wait(app, lambda: not window.busy)


def test_history_keeps_previous_transfer_failure_after_success():
    from opencommander.history_ui import describe
    operation = dict(records=[], transfer_errors=[dict(time=123, message='Test: offline')])
    assert 'Früherer Übertragungsfehler: Test: offline' in describe(operation)
    assert 'Earlier transfer error: Test: offline' in describe(operation, False)


def test_help_is_nonmodal_reused_and_links_to_offline_chapter(window, app, monkeypatch):
    from opencommander import help_ui
    opened = []
    monkeypatch.setattr(help_ui.QDesktopServices, 'openUrl', lambda url: opened.append(url) or True)
    window.help()
    dialog = window.help_dialog
    assert dialog.isVisible() and not dialog.isModal()
    window.help()
    assert window.help_dialog is dialog
    dialog.handbook.verticalScrollBar().setValue(0)
    dialog.buttons['uebertragungen'].click()
    assert not opened
    assert dialog.handbook.verticalScrollBar().value() > 0
    dialog.offline_browser.click()
    assert opened[-1].isLocalFile()
    assert opened[-1].fragment() == 'uebertragungen'
    assert Path(opened[-1].toLocalFile()).is_file()
    monkeypatch.setattr(help_ui, 'handbook_path', lambda _language: window.state_dir / 'missing.html')
    dialog.retranslate()
    assert not dialog.buttons['anfang'].isEnabled()
    assert not dialog.query.isEnabled() and not dialog.print_button.isEnabled()
    assert 'fehlt' in dialog.notice.text() if window.language == 'de' else 'missing' in dialog.notice.text()
    assert 'F5 / F6' in dialog.shortcuts.toPlainText()
    dialog.close()


@pytest.mark.parametrize(('language', 'shortcuts', 'cloud', 'search'), [
    ('fr', 'Raccourcis clavier', 'Services cloud', 'Rechercher dans le manuel…'),
    ('ar', 'اختصارات لوحة المفاتيح', 'الخدمات السحابية', 'البحث في الدليل…'),
    ('zh-Hans', '键盘快捷键', '云服务', '在手册中搜索…'),
])
def test_offline_handbook_controls_use_the_selected_language(window, language, shortcuts, cloud, search):
    window.change_language(language)
    window.help()
    dialog = window.help_dialog
    assert dialog.layoutDirection() == window.layoutDirection()
    assert dialog.handbook.layoutDirection() == Qt.LeftToRight
    assert dialog.buttons['tastatur'].text() == shortcuts
    assert dialog.buttons['cloud'].text() == cloud
    assert dialog.query.accessibleName() == search
    assert dialog.handbook.path.is_file()
    dialog.close()


def test_offline_handbook_search_navigates_matches_and_prints_preview(window, app, monkeypatch, tmp_path):
    from PySide6.QtPdf import QPdfDocument
    from PySide6.QtPrintSupport import QPrintPreviewDialog, QPrinter
    from opencommander import help_ui

    monkeypatch.setattr(help_ui.QDesktopServices, 'openUrl', lambda url: pytest.fail(f'Unexpected browser {url}'))
    window.change_language('de')
    window.help()
    dialog = window.help_dialog
    wait(app, dialog.isActiveWindow)
    dialog.focus_search()
    assert dialog.query.hasFocus()
    for phrase in ('einen registrierten Browser', 'Apple die gespeicherte iCloud-Sitzung ablehnt',
                   'blendet OpenCommander die alten Einträge aus'):
        dialog.query.setText(phrase)
        assert len(dialog.matches) == 1
    dialog.query.setText('OneDrive')
    count = len(dialog.matches)
    assert count > 2 and dialog.search_status.text() == f'1 / {count}'
    first = dialog.handbook.textCursor().selectionStart()
    dialog.next.click()
    assert dialog.handbook.textCursor().selectionStart() > first
    assert dialog.search_status.text() == f'2 / {count}'
    dialog.previous.click()
    assert dialog.handbook.textCursor().selectionStart() == first
    dialog.previous.click()
    assert dialog.search_status.text() == f'{count} / {count}'
    dialog.query.setText('no matching test text 900002')
    assert not dialog.next.isEnabled() and dialog.search_status.text() == 'Keine Treffer'
    window.change_language('en')
    assert dialog.search_status.text() == 'No matches'
    assert dialog.query.placeholderText() == 'Search handbook…'

    output = tmp_path / 'handbook-preview.pdf'
    def preview(dialog):
        printer = dialog.printer()
        printer.setOutputFormat(QPrinter.PdfFormat)
        printer.setOutputFileName(str(output))
        dialog.paintRequested.emit(printer)
        return 0

    monkeypatch.setattr(QPrintPreviewDialog, 'exec', preview)
    dialog.print_button.click()
    document = QPdfDocument(dialog)
    document.load(str(output))
    assert document.status() == QPdfDocument.Status.Ready and document.pageCount() > 5
    document.close()
    dialog.close()


def test_help_links_available_without_offline_handbook(window, monkeypatch):
    from opencommander import help_ui
    window.change_language('de')
    opened = []
    monkeypatch.setattr(help_ui.QDesktopServices, 'openUrl', lambda url: opened.append(url) or True)
    monkeypatch.setattr(help_ui, 'handbook_path', lambda _language: window.state_dir / 'missing.html')
    window.help()
    dialog = window.help_dialog
    dialog.online_help.click()
    dialog.more_apps.click()
    assert [url.toString() for url in opened] == [
        'https://opencommander.top/docs/#handbuch',
        'https://haenggi.vip/',
    ]
    dialog.close()


def test_online_help_tracks_language_and_reports_browser_failure(window, monkeypatch):
    from opencommander import help_ui, i18n
    opened = []
    monkeypatch.setattr(help_ui.QDesktopServices, 'openUrl', lambda url: opened.append(url.toString()) or False)
    window.help()
    dialog = window.help_dialog
    for language, _ in i18n.language_choices():
        window.change_language(language)
        dialog.online_help.click()
        prefix = '' if language == 'de' else language + '/'
        expected = f'https://opencommander.top/{prefix}docs/#handbuch'
        assert opened.pop() == expected
        assert dialog.notice.text() == window.tr_key('provider_browser_failed') + '\n' + expected
        dialog.more_apps.click()
        assert opened.pop() == ('https://haenggi.vip/' if language == 'de' else 'https://haenggi.vip/en/')
    monkeypatch.setattr(help_ui.QDesktopServices, 'openUrl', lambda url: True)
    dialog.online_help.click()
    assert not dialog.notice.text()
    dialog.close()


def test_handbook_path_in_portable_installation(tmp_path, monkeypatch):
    from opencommander import help_ui
    monkeypatch.setattr(help_ui.sys, 'frozen', True, raising=False)
    monkeypatch.setattr(help_ui.sys, 'executable', str(tmp_path / 'opencommander'))
    assert help_ui.handbook_path() == tmp_path / 'docs/handbuch/index.html'
    english = tmp_path / 'docs/handbuch/index.en.html'
    assert help_ui.handbook_path('en') == help_ui.handbook_path('de')
    english.parent.mkdir(parents=True)
    english.write_text('', encoding='utf-8')
    assert help_ui.handbook_path('en') == english
    assert help_ui.handbook_path('fr') == english
    assert help_ui.handbook_path('de') == english.with_name('index.html')


def test_handbook_switches_content_language_and_keeps_chapter(window, monkeypatch):
    from opencommander import help_ui

    opened = []
    monkeypatch.setattr(help_ui.QDesktopServices, 'openUrl', lambda url: opened.append(url) or True)
    window.change_language('de')
    window.help()
    dialog = window.help_dialog
    dialog.buttons['cloud'].click()
    assert dialog.handbook.path.name == 'index.html'
    dialog.query.setText('pCloud')
    assert dialog.matches

    window.change_language('en')
    assert dialog.handbook.path.name == 'index.en.html'
    assert 'Connect cloud accounts' in dialog.handbook.toPlainText()
    assert dialog.query.text() == 'pCloud' and dialog.matches
    dialog.offline_browser.click()
    assert Path(opened[-1].toLocalFile()) == dialog.handbook.path
    assert opened[-1].fragment() == 'cloud'
    dialog.close()


def test_filter_has_clear_empty_state_and_escape_does_not_remove_files(window, app):
    pane = window.panes[0]
    window.change_language('de')
    pane.filter.setText('no-such-file')
    assert pane.proxy.rowCount() == 0
    assert pane.filter_hint.isVisible() and pane.clear_filter.isVisible()
    assert 'Keine Treffer' in pane.filter_hint.text()
    pane.filter.setFocus()
    QTest.keyClick(pane.filter, Qt.Key_Escape)
    assert pane.filter.text() == ''
    assert not pane.filter_hint.isVisible()
    assert pane.proxy.rowCount() == 1
    assert (pane.directory / 'Grüße.txt').exists()
    pane.filter.setText('Grüße')
    assert '1 von 1' in pane.filter_hint.text()
    pane.clear_filter.click()
    assert not pane.filter.text()
    assert 'Strg+F' in pane.filter.toolTip()


def test_transfer_details_copy_includes_saved_error_and_route(window):
    job = window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],
                                        window.panes[1].directory, 'keep')
    job.update(status='paused', last_error='Test: Verbindung unterbrochen')
    window.engine.transfers.save(job)
    card = window.transfers.add(job)
    card.copy_details.click()
    text = QApplication.clipboard().text()
    assert job['id'] in text and job['sources'][0] in text
    assert job['directory'] in text and job['last_error'] in text
    from opencommander.platform_support import PLATFORM_NAME
    assert 'OpenCommander ' + PLATFORM_NAME in text
    card.minimize.setChecked(True)
    assert card.copy_details.isHidden()
    window.engine.transfers.delete(job['id'])
    card.state = 'cancelled'
    window.transfers.clear_completed()


def test_location_settings_removal_guidance_and_theme_sync(window):
    from opencommander.location_settings import LocationSettingsDialog
    window.change_language('de')
    window.location_preferences = [dict(name='Custom', path=str(window.state_dir), enabled=True, custom=True)]
    dialog = LocationSettingsDialog(window, [('Builtin', window.panes[0].directory)])
    window.location_settings_dialog = dialog
    dialog.show()
    dialog.select_path(str(window.panes[0].directory))
    assert not dialog.buttons[1].isEnabled()
    assert 'ausblenden' in dialog.buttons[1].toolTip()
    dialog.select_path(str(window.state_dir))
    assert dialog.buttons[1].isEnabled()
    before = window.dark
    window.toggle_theme()
    assert dialog.theme_checkbox.isChecked() == window.dark != before
    dialog.theme_checkbox.click()
    assert dialog.theme_checkbox.isChecked() == window.dark == before
    dialog.buttons[1].click()
    assert len(dialog.rows) == 1 and not dialog.rows[0]['custom']
    assert window.state_dir.exists()
    dialog.close()


def test_pause_request_is_immediate_and_explains_unsaved_wait(window):
    import threading
    from types import SimpleNamespace
    job = window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],
                                        window.panes[1].directory, 'keep')
    card = window.transfers.add(job)
    card.engine = SimpleNamespace(pause=threading.Event(), cancel=threading.Event(), folder_check=None)
    card.state = 'running'
    card.started = time.monotonic()
    window.transfers.active[job['id']] = card
    try:
        window.transfers.pause_one(job['id'])
        assert card.engine.pause.is_set() and card.engine.cancel.is_set()
        assert card.state == 'pausing' and not card.pause.isEnabled()
        card.pause_requested_at -= 65
        card._render_key = None
        assert 'Wartezeit' in card.render() and 'gesicherten Stand' in card.details.text()
        assert '1 min' in card.details.text()
        assert window.engine.transfers.get(job['id'])['status'] != 'paused'
    finally:
        window.transfers.active.pop(job['id'])
        window.engine.transfers.delete(job['id'])
        card.state = 'cancelled'
        window.transfers.clear_completed()


def test_expanded_transfer_has_one_summary_and_visible_controls(window, app):
    job = window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],
                                        window.panes[1].directory, 'keep')
    job['sources'] = ['/cloud/' + 'very-long-folder-name-' * 35 + '/Weltreise']
    card = window.transfers.add(job)
    card.minimize.setChecked(False)
    card.state = 'running'
    card.started = time.monotonic()
    card.metrics = dict(phase='copying', bytes_done=100, bytes_resumed=0,
                        bytes_total=200, files_done=1, files_total=2, name='photo.jpg')
    window.transfers.active[job['id']] = card
    try:
        window.resize(980, 800)
        window.transfers.toggle.setChecked(True)
        window.transfers.render()
        for _ in range(5):
            app.processEvents()
        assert not window.transfer_details.isVisible()
        assert not window.progress.isVisible()
        assert card.width() <= window.transfers.scroll.viewport().width()
        for control in (card.pause, card.cancel, card.minimize):
            assert control.isVisible()
            assert control.geometry().right() < card.width()
        assert 'Zeit insgesamt (aktiv)' in card.details.text()
        window.transfers.toggle.setChecked(False)
        assert not window.transfer_details.isVisible()
        assert not window.progress.isVisible()
    finally:
        window.transfers.active.pop(job['id'])
        window.engine.transfers.delete(job['id'])
        card.state = 'cancelled'
        window.transfers.clear_completed()


def test_transfers_default_to_single_rows_and_panel_height_stays_adjustable(window, app):
    window.resize(1080, 860)
    cards=[]
    for index in range(2):
        job=window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],window.panes[1].directory,'keep')
        job.update(status='blocked',error='Verbindung fehlt '+('very-long-path/'*20))
        window.engine.transfers.save(job)
        card=window.transfers.add(job);cards.append(card)
        card.metrics=dict(phase='copying',bytes_done=100,bytes_total=200,files_done=1,files_total=2,name='photo.jpg')
        card.render()
    window.transfers.toggle.setChecked(True);window.transfers.render();app.processEvents()
    for card in cards:
        assert card.minimize.isChecked() and not card.title.wordWrap()
        assert not card.route.isVisible() and not card.details.isVisible()
        assert card.height() <= 52
        assert abs(card.title.geometry().center().y()-card.resume.geometry().center().y())<5
        assert card.cancel.geometry().right()<card.width()
        assert '50%' in card.title.text() and 'Verbindung fehlt' in card.title.toolTip()
    assert 'Fehler' in window.transfers.toggle.text()
    before=window.content_splitter.sizes()[1]
    window.content_splitter.moveSplitter(window.content_splitter.sizes()[0]-90,1);app.processEvents()
    enlarged=window.content_splitter.sizes()[1]
    assert enlarged>before+40
    assert window.settings.value('transfer_panel_height',type=int)==enlarged
    window.transfers.render();app.processEvents()
    assert abs(window.content_splitter.sizes()[1]-enlarged)<5
    window.transfers.toggle.setChecked(False);app.processEvents()
    window.transfers.toggle.setChecked(True);app.processEvents()
    assert abs(window.content_splitter.sizes()[1]-enlarged)<10
    for card in cards:
        window.engine.transfers.delete(card.job['id']);card.state='cancelled'
    window.transfers.clear_completed()


def test_clear_completed_keeps_live_and_paused_jobs_and_both_panes_current(window, app, monkeypatch):
    import threading
    from opencommander.operations import FileEngine

    left, right = window.panes
    queue = window.transfers
    store = window.engine.transfers
    done, other, active, paused = [left.directory / name for name in
                                  ('Grüße.txt', 'second.txt', 'active.txt', 'paused.txt')]
    for path in (other, active, paused):
        path.write_text(path.stem)
    pending = store.create([paused], right.directory, 'keep')
    pending['status'] = 'paused'
    store.save(pending)
    saved = store.get(pending['id'])
    window.settings.setValue('transfer_manual_pause/' + saved['id'], True)
    queue.add(saved)
    entered, release = threading.Event(), threading.Event()
    original = FileEngine.copy_file

    def hold_active_copy(engine, src, dst):
        if src == active and engine.resuming_copy:
            entered.set()
            assert release.wait(20)
        return original(engine, src, dst)

    def current():
        return all({row.name for row in pane.model.entries} ==
                   {path.name for path in pane.directory.iterdir() if not path.name.startswith('.')}
                   for pane in (left, right))

    monkeypatch.setattr(FileEngine, 'copy_file', hold_active_copy)
    queue.parallel.setValue(2)
    try:
        window.transfer(paths=[active], directory=right.directory)
        wait(app, entered.is_set)
        running, = queue.active
        for count, path in enumerate((done, other), 1):
            window.transfer(paths=[path], directory=right.directory)
            wait(app, lambda: len(store.finished_cards()) == count and
                 sum(card.state == 'complete' for card in queue.cards.values()) == count)
        snapshot = [record['id'] for record in window.engine.history]
        copied = {str(right.directory / path.name) for path in (done, other)}
        history = [item['id'] for item in window.engine.history
                   if any(row.get('destination') in copied for row in item.get('records', []))]
        assert len(history) == 2 and len(queue.cards) == 4
        queue.clear_button.click()
        assert set(queue.cards) == {running, saved['id']}
        assert queue.cards[running].state == 'running' and queue.cards[saved['id']].state == 'paused'
        assert store.get(saved['id']) == saved and not store.finished_cards()
        assert [record['id'] for record in window.engine.history] == snapshot
        wait(app, current)
        for path in (done, other):
            assert (right.directory / path.name).read_bytes() == path.read_bytes()
    finally:
        release.set()
    wait(app, lambda: not window.busy)
    assert (right.directory / active.name).read_bytes() == active.read_bytes()
    for identifier in history:
        window.undo(identifier)
        wait(app, lambda: not window.busy and current())
    assert {row.name for row in right.model.entries} == {active.name}
    assert all(not (right.directory / path.name).exists() for path in (done, other, paused))
    assert all(path.is_file() for path in (done, other, active, paused))
    assert store.get(saved['id']) == saved


def test_transfer_filters_and_clear_completed_remove_obsolete_pages(window, app):
    window.change_language('de')
    overview = window.transfers
    source, destination = (pane.directory for pane in window.panes)
    status = ['complete'] * 50 + ['cancelled'] * 2 + ['paused', 'blocked', 'waiting', 'running']
    for index, state in enumerate(status):
        job = dict(id=f'job-{index}', created=index, sources=[str(source / f'{index}.txt')],
                   directory=str(destination), status=state)
        overview.add(job).state = state
    pending = window.engine.transfers.create([source / 'Grüße.txt'], destination, 'keep')
    pending['status'] = 'paused'
    window.engine.transfers.save(pending)
    pending = window.engine.transfers.get(pending['id'])
    overview.add(pending)
    overview.render()
    app.processEvents()
    assert overview.pages.isVisible() and overview.page_label.text().startswith('Seite 1/2')
    assert overview.visible_cards[0].job['id'] == pending['id']
    assert len(overview.visible_cards) == 50
    overview.older_page.click()
    assert overview.newer_page.isEnabled() and not overview.older_page.isEnabled()
    assert overview.page_label.text().startswith('Seite 2/2')
    window.change_language('fr')
    assert overview.page_index == 1 and overview.page_label.text() == 'Page 2 / 2 · 57 tâches'
    assert overview.filters.group.button(4).text() == 'Terminés (52)'
    assert overview.clear_button.text() == 'Retirer toutes les cartes terminées'
    assert overview.cards[pending['id']].render().splitlines()[1] == 'En pause — reprise manuelle'
    window.change_language('de')
    overview.newer_page.click()
    assert overview.page_label.text().startswith('Seite 1/2')

    filters = overview.filters.group
    assert filters.button(4).text() == 'Fertig (52)'
    for index, expected in [(1, {'running', 'waiting'}), (2, {'paused'}), (3, {'blocked'})]:
        filters.button(index).click()
        assert {card.state for card in overview.visible_cards} == expected
        assert overview.page_index == 0 and overview.pages.isHidden()
    filters.button(4).click()
    assert len(overview.visible_cards) == 50
    overview.older_page.click()
    assert len(overview.visible_cards) == 2
    overview.clear_button.click()
    assert overview.page_index == 0 and overview.pages.isHidden() and not overview.page_label.text()
    assert [card.state for card in overview.visible_cards] == ['cancelled', 'cancelled']
    assert overview.clear_button.isHidden()
    for card in list(overview.visible_cards):
        card.forget.click()
    assert overview.empty.isVisible()
    assert window.engine.transfers.get(pending['id']) == pending
    assert (source / 'Grüße.txt').read_text() == 'Hello from OpenCommander'
    filters.button(0).click()
    assert len(overview.visible_cards) == 5
    assert all(card.isVisible() for card in overview.visible_cards)
    window.engine.transfers.delete(pending['id'])


def test_finished_transfer_cards_survive_app_restart_and_removal_keeps_undo(window, app, monkeypatch):
    import sqlite3
    from opencommander.formatting import local_timestamp

    source, target = (pane.directory for pane in window.panes)
    original = source / 'Grüße.txt'
    copied = target / original.name
    cancelled = source / 'abbrechen.txt'
    cancelled.write_bytes(b'cancelled transfer fixture')
    state = window.state_dir
    window.transfer(paths=[original], directory=target)
    wait(app, lambda: copied.exists() and not window.busy)
    complete_id, = window.transfers.cards
    window.transfers_paused = True
    window.transfer(paths=[cancelled], directory=target)
    [cancel_id] = set(window.transfers.cards) - {complete_id}
    window.transfers.cards[cancel_id].cancel.click()
    wait(app, lambda: window.transfers.cards[cancel_id].state == 'cancelled')
    assert not window.engine.transfers.jobs()
    window.close()
    wait(app, lambda: not window.isVisible())

    restarted = MainWindow(state, source, target)
    restarted.show()
    try:
        overview = restarted.transfers
        wait(app, lambda: set(overview.cards) == {complete_id, cancel_id})
        assert not restarted.busy and not restarted.engine.transfers.jobs()
        assert [card.state for card in overview.visible_cards] == ['cancelled', 'complete']
        card = overview.cards[complete_id]
        card.minimize.click()
        assert local_timestamp(card.job['created'], restarted.language == 'de') in card.details.text()
        assert card.progress.value() == 100 and card.job['progress']['bytes_done'] == len(original.read_bytes())
        assert copied.read_bytes() == original.read_bytes() and cancelled.read_bytes() == b'cancelled transfer fixture'
        assert not (target / cancelled.name).exists()
        history, = restarted.engine.history
        assert history['records'][0]['destination'] == str(copied)

        def fail(_identifiers):
            raise sqlite3.OperationalError('test journal read only')

        with monkeypatch.context() as patch:
            patch.setattr(restarted.engine.transfers, 'forget_cards', fail)
            overview.clear_button.click()
            assert set(overview.cards) == {complete_id, cancel_id}
            assert 'test journal read only' in restarted.status.text()
        overview.clear_button.click()
        assert set(overview.cards) == {cancel_id} and overview.pages.isHidden()
        overview.cards[cancel_id].forget.click()
        assert not overview.cards and not restarted.engine.transfers.finished_cards()
        overview.restore(automatic=True)
        assert not overview.cards and copied.read_bytes() == original.read_bytes()

        restarted.undo(history['id'])
        wait(app, lambda: not copied.exists() and not restarted.busy)
        assert original.read_bytes() == b'Hello from OpenCommander' and cancelled.is_file()
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible())
        restarted.deleteLater()


def test_transfer_keyboard_actions_follow_the_selected_card_and_preserve_files(window, app):
    left, right = window.panes
    original = left.directory / 'Grüße.txt'
    paths = [original, left.directory / 'second.txt', left.directory / 'third.txt']
    for path in paths[1:]:
        path.write_text(path.stem)
    queue = window.transfers
    window.transfers_paused = True
    window.activate(left)
    left.table.setFocus()
    left.table.selectRow(0)
    for path in paths:
        window.transfer(paths=[path], directory=right.directory)
    first, second, third = (next(card for card in queue.cards.values() if card.job['sources'] == [str(path)])
                            for path in paths)
    assert first.state == second.state == third.state == 'queued'
    QTest.keyClick(left.table, Qt.Key_T, Qt.ControlModifier | Qt.ShiftModifier)
    wait(app, queue.items.hasFocus)
    assert queue.keyboard_card is third and third.property('keyboardSelected')
    QTest.keyClick(queue.items, Qt.Key_P)
    assert third.state == 'paused' and first.state == second.state == 'queued'
    QTest.keyClick(queue.items, Qt.Key_P, Qt.ShiftModifier)
    assert first.state == second.state == third.state == 'paused'
    assert len(window.engine.transfers.jobs()) == 3
    # Delete belongs to the queue, including when a toolbar/filter button is focused.
    QTest.keyClick(queue.items, Qt.Key_Delete)
    queue.filters.group.button(0).setFocus()
    QTest.keyClick(queue.filters.group.button(0), Qt.Key_Delete)
    assert original.is_file() and not window.busy and len(window.engine.transfers.jobs()) == 3
    queue.focus_panel()
    QTest.keyClick(queue.items, Qt.Key_Down)
    assert queue.keyboard_card is second and not third.property('keyboardSelected')
    QTest.keyClick(queue.items, Qt.Key_Space)
    assert second.details.isVisible() and not third.details.isVisible()
    QTest.keyClick(queue.items, Qt.Key_C)
    wait(app, lambda: second.state == 'cancelled')
    assert (first.state, third.state) == ('paused', 'paused')
    assert paths[1].is_file() and not (right.directory / paths[1].name).exists()
    QTest.keyClick(queue.items, Qt.Key_Delete)
    assert second.job['id'] not in queue.cards
    QTest.keyClick(queue.items, Qt.Key_Down)
    assert queue.keyboard_card is third
    QTest.keyClick(queue.items, Qt.Key_R)
    wait(app, lambda: third.state == 'complete')
    assert first.state == 'paused'
    QTest.keyClick(queue.items, Qt.Key_R, Qt.ShiftModifier)
    wait(app, lambda: first.state == 'complete')
    assert not window.engine.transfers.jobs() and len(window.engine.history) == 2
    QTest.keyClick(queue.items, Qt.Key_O)
    wait(app, lambda: left.listed_location == (right.directory, None, ''))
    assert left.table.hasFocus()
    QTest.keyClick(left.table, Qt.Key_T, Qt.ControlModifier | Qt.ShiftModifier)
    QTest.keyClick(queue.items, Qt.Key_Delete, Qt.ControlModifier | Qt.ShiftModifier)
    assert not queue.cards and len(window.engine.history) == 2
    for path in (paths[0], paths[2]):
        assert (right.directory / path.name).read_bytes() == path.read_bytes()
    QTest.keyClick(queue.items, Qt.Key_Escape)
    assert left.table.hasFocus()
    window.actions['undo'].trigger()
    wait(app, lambda: len(window.engine.history) == 1 and not window.busy)
    assert not (right.directory / original.name).exists() and original.is_file()
    assert (right.directory / paths[2].name).read_bytes() == paths[2].read_bytes()


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux compact transfer panel')
def test_transfer_keyboard_can_read_expanded_card_in_compact_window(window, app):
    from PySide6.QtCore import QPoint

    window.resize(683, 384)
    queue = window.transfers
    left, right = window.panes
    cards = [queue.add(dict(id=f'saved-{i}', created=i, sources=[str(left.directory / f'{i}.txt')],
                            directory=str(right.directory), status='paused')) for i in range(3)]
    card = cards[1]
    queue.focus_panel(card.job['id'])
    wait(app, queue.items.hasFocus)
    QTest.keyClick(queue.items, Qt.Key_Space)
    assert card.details.isVisible()

    def visible(widget):
        return all(view.rect().contains(widget.mapTo(view, widget.rect().center()))
                   for view in (queue.scroll.viewport(), window.main_scroll.viewport()))

    wait(app, lambda: visible(card.title))
    QTest.keyClick(queue.items, Qt.Key_PageDown)
    wait(app, lambda: visible(card.copy_details))
    assert queue.keyboard_card is card and queue.items.hasFocus()
    QTest.keyClick(queue.items, Qt.Key_PageUp)
    wait(app, lambda: visible(card.title))
    QTest.keyClick(queue.items, Qt.Key_Up)
    assert queue.keyboard_card is cards[2]


def test_transfer_tab_matches_arrow_navigation_on_filtered_cards(window, app):
    queue = window.transfers
    left, right = window.panes
    cards = [queue.add(dict(id=f'card-{i}', created=i, sources=[str(left.directory / f'{i}.txt')],
                            directory=str(right.directory), status='complete' if i == 1 else 'paused'))
             for i in range(4)]
    window.activateWindow()
    queue.focus_panel()
    queue.filters.setValue(2)
    wait(app, queue.items.hasFocus)
    assert queue.keyboard_card is cards[3]
    for key, modifiers, expected in (
        (Qt.Key_Tab, Qt.NoModifier, 2), (Qt.Key_Tab, Qt.NoModifier, 0),
        (Qt.Key_Tab, Qt.NoModifier, 3), (Qt.Key_Backtab, Qt.ShiftModifier, 0),
        (Qt.Key_Tab, Qt.ShiftModifier, 2), (Qt.Key_Backtab, Qt.NoModifier, 3),
    ):
        QTest.keyClick(queue.items, key, modifiers)
        assert queue.items.hasFocus() and queue.keyboard_card is cards[expected]
        assert [c for c in queue.visible_cards if c.property('keyboardSelected')] == [cards[expected]]
    QTest.keyClick(queue.items, Qt.Key_Tab)
    QTest.keyClick(queue.items, Qt.Key_Space)
    assert [c for c in cards if c.details.isVisible()] == [cards[2]]
    QTest.keyClick(queue.items, Qt.Key_Escape)
    assert window.active.table.hasFocus() and not queue.toggle.isChecked()


def test_transfer_keyboard_selection_crosses_pages_and_ignores_filtered_out_jobs(window, app):
    from PySide6.QtCore import QPoint

    queue = window.transfers
    left, right = window.panes
    window.resize(683, 384)
    for index in range(51):
        queue.add(dict(id=f'finished-{index}', created=index, sources=[str(left.directory / f'{index}.txt')],
                       directory=str(right.directory), status='complete'))
    paused = queue.add(dict(id='paused', created=52, sources=[str(left.directory / 'Grüße.txt')],
                            directory=str(right.directory), status='paused'))
    queue.focus_panel()
    wait(app, queue.items.hasFocus)
    assert queue.keyboard_card is paused
    QTest.keyClick(queue.items, Qt.Key_Up)
    assert queue.page_index == 1 and queue.keyboard_card.job['id'] == 'finished-0'
    title = queue.keyboard_card.title
    for viewport in (queue.scroll.viewport(), window.main_scroll.viewport()):
        wait(app, lambda: viewport.rect().contains(title.mapTo(viewport, QPoint(1, title.height() // 2))))
    QTest.keyClick(queue.items, Qt.Key_Up)
    assert queue.page_index == 1 and queue.keyboard_card.job['id'] == 'finished-1'
    QTest.keyClick(queue.items, Qt.Key_Up)
    assert queue.page_index == 0 and queue.keyboard_card.job['id'] == 'finished-2'
    queue.filters.setValue(2)
    assert queue.keyboard_card is None and queue.visible_cards == (paused,)
    QTest.keyClick(queue.items, Qt.Key_Delete)
    assert len(queue.cards) == 52
    QTest.keyClick(queue.items, Qt.Key_Down)
    assert queue.keyboard_card is paused
    queue.focus_panel('finished-0')
    assert queue.filters.value() == 0 and queue.page_index == 1
    assert queue.keyboard_card.job['id'] == 'finished-0'
    QTest.keyClick(queue.items, Qt.Key_Escape)
    assert not queue.toggle.isChecked()


def test_transfer_parallel_buttons_update_the_scheduler_limit(window, monkeypatch):
    overview = window.transfers

    def start(card):
        card.state = 'running'
        overview.active[card.job['id']] = card

    monkeypatch.setattr(overview, 'start', start)
    source, destination = (pane.directory for pane in window.panes)
    jobs = [window.engine.transfers.create([source / f'{index}.txt'], destination, 'keep')
            for index in range(5)]
    try:
        for job in jobs:
            overview.submit(job['id'])
        assert len(overview.active) == 1
        for value, active_count in ((2, 2), (3, 3), (4, 4), (1, 4)):
            overview.parallel.group.button(value).click()
            assert overview.parallel.value() == value
            assert window.settings.value('transfer_parallel', type=int) == value
            assert len(overview.active) == active_count
        assert [row[2] for row in window.operation_queue] == [jobs[-1]['id']]
        for identifier in tuple(overview.active):
            overview.active.pop(identifier).state = 'complete'
            overview.pump()
        assert list(overview.active) == [jobs[-1]['id']]
    finally:
        overview.active.clear()
        window.operation_queue.clear()
        overview.sync_busy()
        for job in jobs:
            window.engine.transfers.delete(job['id'])


@pytest.mark.parametrize(('kind', 'placement'), [('onedrive', 'item'), ('onedrive', 'separate'),
                                                ('pcloud', 'webdav-alias'), ('pcloud', 'separate')])
def test_provider_trash_action_checks_transfer_paths_and_offers_web_restore(window, app, monkeypatch, kind, placement):
    from types import SimpleNamespace
    from PySide6.QtWidgets import QMessageBox, QPushButton
    from opencommander import cloud_trash, history_ui, online_ui
    from opencommander.filesystem import Entry
    from opencommander.operations import FileEngine

    profile = dict(kind=kind, id='oc_cloud', name='Test online')
    window.online_profiles = [profile]
    root = online_ui.mount_path(window.state_dir, profile['id'])
    entry = Entry('Folder', root / 'Folder', True)
    config = online_ui.private_config(window.state_dir)
    config.write_text(f'[oc_cloud]\ntype = {kind}\n')
    provider_row = dict(Name=entry.name, Path=entry.name, IsDir=True, Size=-1, ID='provider-folder')
    entry.cloud_stamp = cloud_trash.selection_stamp(
        cloud_trash.configuration_digest(config, 'oc_cloud:', profile['kind']), provider_row)
    monkeypatch.setattr(window.active, 'selected', lambda: [entry])
    prompts = []
    monkeypatch.setattr(QMessageBox, 'exec', lambda box: prompts.append((box.windowTitle(), box.text())) or QMessageBox.Yes)
    monkeypatch.setattr(FileEngine, 'trash', lambda *args: pytest.fail('Unexpected local recovery operation'))
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', lambda *args, **kwargs: [provider_row])
    mutations = []
    native_run = cloud_trash.subprocess.run
    def run(command, **kwargs):
        if command[0] == 'fixture-rclone':
            mutations.append(command)
            return SimpleNamespace(returncode=0)
        return native_run(command, **kwargs)
    monkeypatch.setattr(cloud_trash.subprocess, 'run', run)
    alias = window.state_dir.parent / 'DAV'
    if kind == 'pcloud':
        window.integration_locations = [dict(id='davs://ewebdav.pcloud.com./', name='pCloud WebDAV',
                                             kind='Network / Cloud', mounted=True, path=str(alias))]
    if placement == 'webdav-alias':
        source = alias / 'child.txt'
    else:
        source = (entry.path if placement == 'item' else root / 'Separate folder') / 'child.txt'
    overlaps = placement != 'separate'
    job = dict(id='blocked-test-fixture', created=0, sources=[str(source)],
               directory=str(window.panes[1].directory), status='paused')
    blocker = window.transfers.add(job)
    done = QSignalSpy(window.operation_finished)
    window.trash_selected()
    provider = cloud_trash.PROVIDER_NAMES[kind]
    assert len(prompts) == 1 and prompts[0][0] == window.tr_key('provider_trash')
    assert window.tr_key('provider_trash_restore_hint').format(provider=provider) in prompts[0][1]
    assert bool(window.operation_queue) == overlaps
    if overlaps:
        assert window.status.text() == ' · '.join((
            window.tr_key('provider_trash'), entry.name, window.tr_key('transfer_state_waiting')))
        assert not mutations
        blocker.state = 'complete'
        window.transfers.pump()
    wait(app, lambda: done.count() == 1)
    assert done.at(0)[0] is None and len(mutations) == 1
    assert not window.actions['undo'].isEnabled()
    [operation] = window.engine.history
    card = history_ui.HistoryCard(window, operation)
    assert provider in card.title
    urls = []
    monkeypatch.setattr('PySide6.QtGui.QDesktopServices.openUrl', lambda url: urls.append(url.toString()) or True)
    next(button for button in card.findChildren(QPushButton)
         if button.text() == window.tr_key('restore_provider_trash')).click()
    assert urls == [cloud_trash.WEBSITES[kind]]
    assert card.undo_button.isHidden()
    card.deleteLater()


@pytest.mark.parametrize('language,button,title', [('de', 'Löschen', 'In den Papierkorb legen'),
                                                     ('en', 'Delete', 'Move to trash')])
def test_provider_trash_shared_action_labels(window, language, button, title):
    from PySide6.QtWidgets import QMenu, QToolButton
    from PySide6.QtGui import QKeySequence
    window.language = language
    window.retranslate()
    action = window.actions['trash']
    assert action.text() == button and action.shortcut() == QKeySequence('Delete')
    assert any(item.defaultAction() == action for item in window.toolbar.findChildren(QToolButton))
    menu = QMenu(window)
    window.active.table.add_selection_actions(menu)
    assert action in menu.actions()
    assert window.tr_key('provider_trash') == title


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux compact confirmation')
@pytest.mark.parametrize('answer', ['escape', 'default', 'confirm'])
def test_long_cloud_trash_prompt_scrolls_with_actions_in_view(window, answer):
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QDialogButtonBox, QPlainTextEdit
    from opencommander.filesystem import Entry
    from opencommander.online_ui import mount_path

    profile = dict(kind='onedrive', name='QA Team', id='oc_confirm')
    window.online_profiles = [profile]
    root = mount_path(window.state_dir, profile['id'])
    names = [f'QA {i} ' + 'segment ' * 27 + 'end.txt' for i in range(18)]
    entries = [Entry(name, root / name, False) for name in names]
    observations = []

    def respond():
        dialog = QApplication.activeModalWidget()
        body = dialog.findChild(QPlainTextEdit)
        buttons = dialog.findChild(QDialogButtonBox)
        if not body or not buttons:
            dialog.reject()
            return
        cancel = buttons.button(QDialogButtonBox.Cancel)
        confirm = buttons.button(QDialogButtonBox.Yes)
        body.setFocus()
        QTest.keyClick(body, Qt.Key_End, Qt.ControlModifier)
        scroll = body.verticalScrollBar()
        observations.append((body.toPlainText(), body.isReadOnly(), cancel.isDefault(),
                             scroll.value() == scroll.maximum() > 0,
                             all(b.isVisible() and dialog.rect().contains(b.mapTo(dialog, b.rect().center()))
                                 for b in (cancel, confirm))))
        if answer == 'confirm':
            QTest.mouseClick(confirm, Qt.LeftButton)
        elif answer == 'escape':
            QTest.keyClick(body, Qt.Key_Escape)
        else:
            cancel.setFocus()
            QTest.keyClick(cancel, Qt.Key_Return)
        if dialog.isVisible():
            observations.clear()
            dialog.reject()

    QTimer.singleShot(50, respond)
    assert window.confirm_removal(entries) == (answer == 'confirm')
    [(message, readonly, safe_default, scrolled, visible)] = observations
    assert readonly and safe_default and scrolled and visible
    assert 'QA Team' in message and message.splitlines()[-len(names):] == names
    assert not window.engine.history


@pytest.mark.parametrize('accept', [False, True])
def test_provider_trash_confirm_lists_items_and_defaults_to_cancel(window, accept):
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QMessageBox
    from opencommander.filesystem import Entry
    from opencommander.online_ui import mount_path
    profile = dict(kind='drive', name='QA', id='oc_confirm')
    window.online_profiles = [profile]
    root = mount_path(window.state_dir, profile['id'])
    entries = [Entry(f'QA {number}', root / f'QA {number}', True) for number in range(7)]
    seen = []
    def answer():
        box = QApplication.activeModalWidget()
        seen.append((box.text(), box.defaultButton() == box.button(QMessageBox.Cancel),
                     box.button(QMessageBox.Yes).text(), box.informativeText(), box.detailedText()))
        box.button(QMessageBox.Yes if accept else QMessageBox.Cancel).click()
    QTimer.singleShot(0, answer)
    assert window.confirm_removal(entries) == accept
    [(prompt, safe_default, caption, summary, details)] = seen
    assert window.tr_key('trash_browser_account').format(place=profile['name']) in prompt
    assert safe_default and caption == window.tr_key('provider_trash')
    assert 'QA 0' in summary and '(+1)' in summary
    assert details.splitlines() == [entry.name for entry in entries]


@pytest.mark.parametrize('kind,language', [('pcloud', 'de'), ('dropbox', 'fr'), ('drive', 'ar'),
                                          ('onedrive', 'en'), ('iclouddrive', 'zh-Hans')])
def test_unconfirmed_trash_exposes_public_address_when_browser_fails(window, app, monkeypatch, kind, language):
    from PySide6.QtWidgets import QDialog, QLabel, QLineEdit, QPushButton, QDialogButtonBox
    from opencommander import history_ui

    window.change_language(language)
    pending = dict(label='provider_trash', provider=kind, records=[], time=1, id='example',
                   trash_unconfirmed=['QA.txt', 'QA folder'])
    card = history_ui.HistoryCard(window, pending)
    assert card.undo_button.isHidden()
    assert any('0/2' in label.text() and window.tr_key('history_trash_unconfirmed') in label.text()
               for label in card.findChildren(QLabel))
    calls = []
    monkeypatch.setattr('PySide6.QtGui.QDesktopServices.openUrl', lambda url: calls.append(url.toString()) or False)
    app.clipboard().setText('QA clipboard')
    next(button for button in card.findChildren(QPushButton)
         if button.text() == window.tr_key('restore_provider_trash')).click()
    dialog = window.findChild(QDialog, 'providerAddress')
    assert dialog is not None and dialog.isVisible()
    field = dialog.findChild(QLineEdit)
    address = history_ui.WEBSITES[kind]
    assert calls == [address] and field.text() == address and field.isReadOnly()
    assert field.layoutDirection() == Qt.LeftToRight
    assert app.clipboard().text() == 'QA clipboard'
    assert dialog.findChild(QLabel).text() == window.tr_key('provider_browser_failed')
    buttons = dialog.findChild(QDialogButtonBox)
    copy = next(button for button in buttons.buttons() if button.text() == window.tr_key('share_copy'))
    copy.click()
    assert app.clipboard().text() == address and calls == [address]
    buttons.button(QDialogButtonBox.Close).click()
    assert not dialog.isVisible()
    card.deleteLater()


def test_provider_trash_history_disambiguates_two_icloud_places(window, app):
    from PySide6.QtWidgets import QPushButton, QTextEdit
    from opencommander import history_ui, online_ui
    window.online_profiles = [dict(id='oc_a', kind='iclouddrive', name='QA A'),
                              dict(id='oc_b', kind='iclouddrive', name='QA B renamed')]
    root = online_ui.mount_path(window.state_dir, 'oc_b')
    operation = dict(label='provider_trash', id='qa', provider='iclouddrive', time=1,
                     trash_place='QA B original', trash_root=str(root),
                     records=[dict(kind='provider_trash', source=str(root / 'Folder' / 'note.txt'),
                                   destination='iCloud Drive', reverted=False)])
    card = history_ui.HistoryCard(window, operation)
    assert 'QA B original' in card.title
    browser = next(b for b in card.findChildren(QPushButton)
                   if b.text() == window.tr_key('restore_provider_trash'))
    assert window.tr_key('icloud_restore_items') in browser.accessibleDescription()
    assert 'QA B original' in browser.toolTip()
    card.info_button.click()
    details = card.info_dialog.findChild(QTextEdit).toPlainText()
    card.info_dialog.close()
    card.deleteLater()
    assert 'QA B original:/Folder/note.txt' in details
    assert 'QA A' not in details and 'QA B renamed' not in details


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux direct online places')
@pytest.mark.parametrize('kind', ['onedrive', 'drive', 'dropbox', 'iclouddrive', 'pcloud'])
@pytest.mark.parametrize('route', ['toolbar', 'menu', 'delete'])
def test_provider_trash_and_restored_rows_in_both_panes(window, app, monkeypatch, route, kind):
    from types import SimpleNamespace
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QMessageBox, QToolButton
    from opencommander import cloud_trash, online_ui, ui

    window.integration_timer.stop()
    wait(app, lambda: not window.integration_scanning)
    profile = dict(kind=kind, id='oc_fixture', name='QA ' + cloud_trash.PROVIDER_NAMES[kind])
    window.online_profiles = [profile]
    root = online_ui.mount_path(window.state_dir, profile['id'])
    root.mkdir(parents=True)
    config = online_ui.private_config(window.state_dir)
    config.write_text(f'[oc_fixture]\ntype = {kind}\n' + 'token = {"access_token":"fixture"}\n')
    original = [dict(Name=name, Path=name, ID=name, IsDir=folder, Size=-1 if folder else 4)
                for name, folder in [('Folder', True), ('First.txt', False), ('Keep.txt', False)]]
    rows = original.copy()
    mutations = []
    if kind == 'iclouddrive':
        from opencommander import icloud_batch_rename as apple

        host = 'drivews.icloud.com'
        cookie = 'X-APPLE-SESSION=fixture'
        with config.open('a') as stream:
            stream.write(f'cookies = {cookie}\n')
        for row in original:
            file_kind = 'FOLDER' if row['IsDir'] else 'FILE'
            row.update(ID=f'{file_kind}::com.apple.CloudDocs::{row["Name"].replace(".", "_")}',
                       ModTime='2026-12-12T07:01:00Z')

        def apple_request(server, route, credentials, data=None, **_options):
            assert credentials == cookie
            if route == apple.VALIDATE:
                assert server == apple.SETUP and data is None
                return {'dsInfo': {'dsid': '123'}, 'webservices': {'drivews': {'url': f'https://{host}'}}}
            assert server == host
            if route == apple.FOLDERS:
                assert [request['drivewsid'] for request in data] == [apple.ROOT]
                return [{'drivewsid': apple.ROOT, 'items': [
                    {'drivewsid': row['ID'], 'type': 'FOLDER' if row['IsDir'] else 'FILE',
                     'parentId': apple.ROOT, 'name': row['Name'], 'etag': 'fixture-version',
                     'size': row['Size'], 'dateModified': row['ModTime']}
                    for row in rows]}]
            assert route == apple.TRASH
            item, = data['items']
            assert item == {'drivewsid': item['clientId'], 'clientId': item['clientId'], 'etag': 'fixture-version'}
            row = next(row for row in rows if row['ID'] == item['drivewsid'])
            rows.remove(row)
            mutations.append(row['Name'])
            return {'items': [{'drivewsid': row['ID'], 'status': 'OK'}]}

        monkeypatch.setattr(apple, 'request', apple_request)
    remote = ui.remote_location
    monkeypatch.setattr(ui, 'remote_location', lambda path: Path(path) == root or remote(path))
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', lambda *a, **kw: rows.copy())

    def run(command, **kwargs):
        assert kind != 'iclouddrive', 'Apple trash must use the verified provider object'
        if kind == 'onedrive':
            assert '--onedrive-hard-delete=false' in command
        if kind == 'drive':
            assert '--drive-use-trash=true' in command
        name = command[-1].split('=', 1)[1] if 'operations/purge' in command else command[-1].split(':', 1)[1]
        rows.remove(next(row for row in rows if row['Name'] == name))
        mutations.append(name)
        return SimpleNamespace(returncode=0)

    monkeypatch.setattr(cloud_trash.provider_process, 'run', run)
    left, right = window.panes

    def displayed(pane):
        return {entry.name for entry in pane.model.entries}

    names = {row['Name'] for row in original}
    for pane in (right, left):
        pane.navigate(root)
        wait(app, lambda: displayed(pane) == names)
    table = left.table
    table.setFocus()
    table.selectAll()
    for i in range(left.proxy.rowCount()):
        index = left.proxy.index(i, 0)
        if left.entry_at(index).name == 'Keep.txt':
            table.selectionModel().select(index, QItemSelectionModel.Deselect | QItemSelectionModel.Rows)
    chosen = names - {'Keep.txt'}
    assert {entry.name for entry in left.selected()} == chosen
    prompts = []

    def confirm():
        box = QApplication.activeModalWidget()
        if isinstance(box, QMessageBox):
            prompts.append((box.windowTitle(), set(box.informativeText().splitlines()),
                            box.defaultButton() == box.button(QMessageBox.Cancel)))
            box.button(QMessageBox.Yes).click()

    def choose_menu():
        menu = QApplication.activePopupWidget()
        if menu:
            QTimer.singleShot(0, confirm)
            QTest.mouseClick(menu, Qt.LeftButton, pos=menu.actionGeometry(window.actions['trash']).center())

    done = QSignalSpy(window.operation_finished)
    # A missing or disabled menu item must fail the test, not hang the Qt event loop.
    def dismiss_dialog():
        widget = QApplication.activeModalWidget() or QApplication.activePopupWidget()
        if widget:
            widget.close()

    timeout = QTimer(window)
    timeout.timeout.connect(dismiss_dialog)
    timeout.start(5000)
    try:
        if route == 'menu':
            QTimer.singleShot(0, choose_menu)
            table.context_menu(table.visualRect(table.selectionModel().selectedRows()[0]).center())
        else:
            QTimer.singleShot(0, confirm)
            if route == 'toolbar':
                button = next(b for b in window.toolbar.findChildren(QToolButton)
                              if b.defaultAction() == window.actions['trash'])
                QTest.mouseClick(button, Qt.LeftButton)
            else:
                QTest.keyClick(table, Qt.Key_Delete)
    finally:
        timeout.stop()
    assert prompts == [(window.tr_key('provider_trash'), chosen, True)]
    wait(app, lambda: done.count() == 1 and not window.tasks)
    assert done.at(0)[0] is None
    assert set(mutations) == chosen and len(mutations) == 2
    assert all(displayed(pane) == {'Keep.txt'} for pane in window.panes)
    assert root / 'Folder' not in left.cloud_tree.items
    rows[:] = original
    window.refresh_all()
    wait(app, lambda: all(displayed(pane) == names for pane in window.panes))
    assert root / 'Folder' in left.cloud_tree.items
    [operation] = window.engine.history
    assert operation['provider'] == kind and len(operation['records']) == 2
    assert all(record['backup'] is None for record in operation['records'])
    assert not window.engine.can_undo


def test_partial_provider_trash_updates_visible_rows_and_keeps_replacement(window, app, monkeypatch):
    from types import SimpleNamespace
    from opencommander import cloud_trash, online_ui
    from opencommander.filesystem import Entry

    profile = dict(kind='onedrive', id='oc_cloud', name='Test online')
    window.online_profiles = [profile]
    root = online_ui.mount_path(window.state_dir, profile['id'])
    config = online_ui.private_config(window.state_dir)
    config.write_text('[oc_cloud]\ntype = onedrive\n')
    digest = cloud_trash.configuration_digest(config, 'oc_cloud:', 'onedrive')
    rows = [dict(Name=name, Path=name, IsDir=False, Size=4, ID=identifier)
            for name, identifier in [('first.txt', 'original'), ('second.txt', 'remaining')]]

    def entry(row):
        name = row['Name']
        return Entry(name, root / name, False, cloud_stamp=cloud_trash.selection_stamp(digest, row))

    first, second = map(entry, rows)
    replacement = entry(dict(rows[0], ID='replacement'))
    left, right = window.panes
    left.model.replace([first, second])
    right.model.replace([replacement, second])
    # The provider may temporarily return a stale listing or fail to reload.
    monkeypatch.setattr(window, 'refresh_all', lambda: None)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash.cloud_listing, 'query', lambda *args, **kwargs: rows)
    mutations = []
    native_run = cloud_trash.subprocess.run

    def run(command, **kwargs):
        if command[0] == 'fixture-rclone':
            mutations.append(command[-1])
            return SimpleNamespace(returncode=int(len(mutations) > 1))
        return native_run(command, **kwargs)

    monkeypatch.setattr(cloud_trash.subprocess, 'run', run)
    done = QSignalSpy(window.operation_finished)
    window.run_trash([first, second])
    wait(app, lambda: done.count() == 1)
    assert '1/2' in str(done.at(0)[0])
    assert '1/2' in window.status.text()
    assert mutations == ['oc_cloud:first.txt', 'oc_cloud:second.txt']
    assert left.model.entries == [second]
    assert right.model.entries == [replacement, second]
    [operation] = window.engine.history
    assert [row['source'] for row in operation['records']] == [str(first.path)]

    from opencommander.history_ui import HistoryCard
    from PySide6.QtWidgets import QTextEdit

    card = HistoryCard(window, operation)
    card.show_info()
    try:
        details = card.info_dialog.findChild(QTextEdit)
        assert details.isReadOnly()
        confirmed, separator, pending = details.toPlainText().partition(window.tr_key('history_trash_unconfirmed'))
        assert separator and window.tr_key('history_provider_trash') in confirmed.splitlines()
        assert 'first.txt' in confirmed and 'second.txt' not in confirmed
        assert 'second.txt' in pending and 'first.txt' not in pending
        assert card.undo_button.isHidden()
    finally:
        card.info_dialog.close()


@pytest.mark.parametrize('use_alias', [False, True])
def test_cloud_sync_location_cannot_fall_back_to_local_recovery(window, monkeypatch, tmp_path, use_alias):
    from opencommander.operations import FileEngine
    root = tmp_path / 'Dropbox'
    root.mkdir()
    file = root / 'test.txt'
    file.write_bytes(b'original')
    window.local_cloud_places = [root]
    folder = root
    if use_alias:
        folder = tmp_path / 'alias'
        folder.symlink_to(root, target_is_directory=True)
    monkeypatch.setattr(FileEngine, 'trash', lambda *args: pytest.fail('Unexpected local recovery operation'))
    window.run_trash([folder / file.name])
    assert file.read_bytes() == b'original'
    assert window.status.text() == window.tr_key('provider_trash_use_online')


@pytest.mark.parametrize('managed', [True, False], ids=['saved', 'gvfs'])
def test_pcloud_webdav_alias_explains_removal_before_confirmation(window, monkeypatch, tmp_path, managed):
    from PySide6.QtWidgets import QMessageBox
    from opencommander.filesystem import Entry
    from opencommander.online_ui import mount_path

    if managed:
        profile = dict(id='oc_dav', kind='webdav', name='QA', webdav_url='https://ewebdav.pcloud.com/')
        window.online_profiles = [profile]
        root = mount_path(window.state_dir, profile['id'])
    else:
        root = tmp_path / 'DAV'
        window.integration_locations = [dict(id='davs://ewebdav.pcloud.com/', path=str(root), mounted=True)]
    root.mkdir(parents=True)
    source = root / 'QA.txt'
    source.write_bytes(b'unchanged')
    entry = Entry(source.name, source, False)
    prompts = []
    monkeypatch.setattr(window.active, 'selected', lambda: [entry])
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: pytest.fail('Unavailable removal offered'))
    if sys.platform == 'linux':
        def explain(box):
            assert box.defaultButton() == box.button(QMessageBox.Cancel)
            assert any(b.text() == window.tr_key('restore_provider_trash') for b in box.buttons())
            prompts.append((box.windowTitle(), box.text()))
            return QMessageBox.Cancel
        monkeypatch.setattr(QMessageBox, 'exec', explain)
    else:
        monkeypatch.setattr(QMessageBox, 'information', lambda parent, title, text: prompts.append((title, text)))
    monkeypatch.setattr(window, 'run_trash', lambda *args: pytest.fail('Unexpected trash operation'))
    window.trash_selected()
    assert prompts == [('pCloud', window.tr_key('provider_trash_use_online'))]
    assert source.read_bytes() == b'unchanged' and not window.engine.history


@pytest.mark.parametrize('pcloud, recovery_extra', [
    (False, False), (False, True), (True, False),
], ids=['webdav', 'recovery-contains-another-file', 'pcloud-alias'])
def test_webdav_mount_removal_uses_the_correct_recovery_policy(window, app, tmp_path, pcloud, recovery_extra):
    from opencommander import cloud_trash

    root = tmp_path / 'DAV'
    root.mkdir()
    source = root / 'Transfer.txt'
    source.write_bytes(b'WebDAV fixture')
    uri = 'davs://EWEBDAV.PCLOUD.COM.:443/' if pcloud else 'davs://nas.example.org/dav/'
    window.integration_locations = [dict(id=uri, name='DAV', kind='Network / Cloud', path=str(root),
                                         mounted=True, eject=False, unmount=True)]
    window.run_trash([source])
    if pcloud:
        assert list(cloud_trash.alias_roots(window, 'pcloud')) == [root]
        assert window.status.text() == window.tr_key('provider_trash_use_online')
        assert source.read_bytes() == b'WebDAV fixture' and not window.engine.history
        assert list(root.iterdir()) == [source]
        return
    wait(app, lambda: not window.busy and not source.exists())
    [operation] = window.engine.history
    [record] = operation['records']
    recovered = Path(record['destination'])
    assert recovered.parent.parent.samefile(root)
    assert recovered.read_bytes() == b'WebDAV fixture'
    extra = recovered.with_name('Nicht entfernen.txt')
    if recovery_extra:
        extra.write_bytes(b'Separate server file')
    source.write_bytes(b'New file with the original name')
    failed_undo = QSignalSpy(window.operation_finished)
    window.undo(operation['id'])
    wait(app, lambda: failed_undo.count() == 1)
    assert operation['undo_error']['key'] == 'undo_source_occupied'
    assert source.read_bytes() == b'New file with the original name'
    assert recovered.read_bytes() == b'WebDAV fixture'
    source.unlink()
    window.undo(operation['id'])
    wait(app, lambda: not window.busy and source.exists())
    assert source.read_bytes() == b'WebDAV fixture' and not recovered.exists() and not window.engine.history
    if recovery_extra:
        assert list(recovered.parent.iterdir()) == [extra] and extra.read_bytes() == b'Separate server file'


def test_terminal_cloud_auth_error_does_not_save_or_mount(window, app, monkeypatch):
    from opencommander import online_ui
    window.online_locations()
    dialog = window.online_dialog
    dialog.profile = {'id': 'oc_incomplete', 'kind': 'onedrive', 'name': 'Incomplete'}
    dialog.cloud_auth = True
    mounted = []
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *args: mounted.append(args))
    before = list(window.online_profiles)
    dialog.question({'Error': 'provider internal error', 'State': ''})
    assert window.online_profiles == before
    assert not mounted
    assert 'nicht abgeschlossen' in dialog.status.text()
    assert 'provider internal error' not in dialog.status.text()
    dialog.close()


def test_icloud_password_field_does_not_reuse_plaintext_default(window, app, monkeypatch):
    from opencommander import online_ui, cloud_config
    import threading
    window.online_locations()
    dialog = window.online_dialog
    dialog.profile = {'id': 'oc_fixture', 'kind': 'iclouddrive', 'name': 'Fixture'}
    dialog.cloud_auth = True
    option = {'Name': 'password', 'IsPassword': True, 'DefaultStr': 'short'}
    dialog.question({'State': '*all-set,password', 'Option': option})
    assert not dialog.answer.currentText() and not dialog.password_default
    calls = []
    monkeypatch.setattr(dialog, 'work', lambda operation, done: operation())
    monkeypatch.setattr(online_ui, 'command_json', lambda *a, **kw: calls.append(kw))
    dialog.continue_auth('new value')
    assert calls[-1]['password_result'] is True
    encoded = cloud_config.obscure('test input', threading.Event())
    dialog.question({'State': '*all-set,password', 'Option': dict(option, DefaultStr=encoded)})
    assert not dialog.answer.currentText() and dialog.password_default == encoded
    dialog.continue_auth('')
    assert calls[-1]['password_result'] is False and calls[-1]['result'] == encoded
    dialog.state = ''
    dialog.close()


def test_incomplete_cloud_place_opens_repair_assistant(window, app, monkeypatch):
    from opencommander import online_ui, cloud_config
    profile = {'id': 'oc_incomplete', 'kind': 'onedrive', 'name': 'Incomplete'}
    window.online_profiles = [profile]
    def incomplete(*args):
        raise cloud_config.CloudSetupError('Sign-in incomplete')
    monkeypatch.setattr(online_ui, 'mount_profile', incomplete)
    window.online_locations()
    dialog = window.online_dialog
    repaired = []
    monkeypatch.setattr(dialog, 'reconnect_saved', lambda: repaired.append(dict(dialog.editing_profile)))
    window.open_online_profile(profile)
    wait(app, lambda: bool(repaired))
    assert repaired == [profile]
    assert not window.opening_online
    dialog.close()


def test_automatic_cloud_answer_does_not_inherit_previous_password_question(window, app, monkeypatch):
    from opencommander import online_ui
    window.online_locations()
    dialog = window.online_dialog
    dialog.profile = {'id': 'oc_fixture', 'kind': 'iclouddrive', 'name': 'Fixture'}
    dialog.cloud_auth = True
    dialog.answer_is_password = True
    dialog.password_default = 'previous question value'
    calls = []
    monkeypatch.setattr(dialog, 'work', lambda operation, done: operation())
    monkeypatch.setattr(online_ui, 'command_json', lambda *a, **kw: calls.append(kw))
    dialog.question({'State': '*all-set,service', 'Option': {'Name': 'service'}})
    assert calls[-1]['result'] == 'drive'
    assert calls[-1]['password_result'] is False
    dialog.state = ''
    dialog.close()


def test_resume_card_shows_verification_progress_separately_from_copied_bytes(window, app):
    job = window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],window.panes[1].directory,'keep')
    job.update(status='blocked', progress=dict(phase='resuming', name='saved.jpg',
        bytes_done=1000, bytes_total=1000, files_done=20, files_total=20,
        resume_files_total=20, resume_files_checked=5, resume_bytes_total=1000,
        resume_bytes_checked=250, verification_source='provider'))
    window.engine.transfers.save(job)
    window.change_language('de')
    card = window.transfers.add(job)
    card.render()
    assert card.progress.value() == 25
    assert 'Prüfung 25%' in card.details.text()
    assert 'Bereits kopiert:' in card.details.text()
    assert '20 / 20 Dateien' in card.details.text()
    assert 'Geprüft: 5 / 20' in card.details.text()
    assert 'Direkte Cloud-Prüfsumme bestätigt' in card.details.text()
    assert '99%' not in card.details.text() and '0 B/s' not in card.details.text()
    card.minimize.setChecked(True)
    assert 'Prüfung 25%' in card.title.text()


def test_publisher_google_client_removes_console_setup_from_user_flow(window,app,monkeypatch):
    from opencommander import public_oauth,online_ui
    import secrets
    data=dict(client_id='123-fixture.apps.googleusercontent.com',client_secret=secrets.token_urlsafe(20))
    monkeypatch.setattr(public_oauth,'bundled_client',lambda:data)
    window.online_locations();dialog=window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    assert dialog.google_client_id.isHidden() and dialog.google_client_secret.isHidden()
    assert dialog.help.text().startswith(window.tr_key('google_setup_ready'))
    dialog.google_custom.setChecked(True)
    assert not dialog.google_client_id.isHidden()
    dialog.google_client_id.setText('discarded.apps.googleusercontent.com')
    dialog.google_client_secret.setText(secrets.token_urlsafe(20))
    dialog.google_custom.setChecked(False)
    assert not dialog.google_client_id.text() and not dialog.google_client_secret.text()
    assert dialog.google_client_id.isHidden()
    calls=[]
    monkeypatch.setattr(online_ui.rclone_runtime,'ensure_cloud_backend',lambda c:'/fixture')
    monkeypatch.setattr(online_ui,'command_json',lambda config,args,c: calls.append(args) or {'State':'fixture','Option':{'Name':'scope'}})
    dialog.next();wait(app,lambda:not dialog.pending)
    assert calls and calls[0][:2]==['config','update']
    import configparser
    p=configparser.ConfigParser(interpolation=None);p.read(dialog.config)
    assert p[dialog.profile['id']]['client_id']==data['client_id']
    assert data['client_secret'] not in str(window.settings.value('online_profiles'))
    dialog.state='';dialog.close()


def test_icloud_restart_discards_unsubmitted_code(window, app):
    window.online_locations()
    dialog = window.online_dialog
    dialog.start_new('iclouddrive')
    dialog.profile = dict(id='oc_fixture', kind='iclouddrive', name='iCloud')
    dialog.cloud_auth = True
    dialog.question({'State': '2fa_do', 'Option': {'Name': 'config_2fa'}})
    dialog.answer.setEditText('synthetic-only')
    assert dialog.restart_button.isVisible() and dialog.answer.currentText()
    dialog.restart_button.click()
    assert not dialog.state and not dialog.auth_option_name
    assert dialog.answer.isHidden() and not dialog.answer.currentText()
    assert not dialog.password_default and not dialog.answer_is_password
    assert not window.online_profiles
    dialog.close()


@pytest.mark.parametrize('failure,key', [
    ('Trust token expired', 'icloud_error_expired'),
    ('RequestPCS: waiting for device approval', 'icloud_error_web_access'),
    ('HTTP 429 Retry-After: 45', 'icloud_error_limit'),
    ('HTTP 503 Retry-After: 45', 'icloud_error_unavailable'),
])
def test_async_icloud_reset_and_provider_change(window, app, monkeypatch, failure, key):
    from opencommander import online_ui
    from opencommander.cloud_config import ICloudLoginError

    window.online_locations()
    dialog = window.online_dialog
    dialog.start_new('iclouddrive')
    dialog.profile = dict(id='oc_fixture', kind='iclouddrive', name='iCloud')
    dialog.cloud_auth = True
    dialog.question({'State': '2fa_do', 'Option': {'Name': 'config_2fa'}})
    dialog.answer.setEditText('synthetic-only')

    def failed(*args, **kwargs):
        raise ICloudLoginError(failure + ' internal-detail')

    monkeypatch.setattr(online_ui, 'command_json', failed)
    dialog.next_button.click()
    wait(app, lambda: not dialog.pending)
    assert not dialog.state and not dialog.auth_option_name
    assert dialog.answer.isHidden() and not dialog.answer.currentText()
    assert 'internal-detail' not in dialog.status.text() and 'synthetic-only' not in dialog.status.text()
    assert window.tr_key(key) in dialog.status.text()
    assert dialog.provider.isEnabled() and not dialog.icloud_sms_button.isVisible()
    limited = 'Retry-After' in failure
    assert dialog.next_button.isEnabled() != limited
    dialog.start_new('dropbox')
    assert dialog.next_button.isEnabled() and not dialog.status.text()
    dialog.start_new('iclouddrive')
    assert dialog.next_button.isEnabled() != limited
    if limited:
        assert dialog.icloud_sms_timer.isActive() and ' s)' in dialog.next_button.text()
    assert not window.online_profiles
    dialog.close()


def test_icloud_assistant_explains_personal_account_sms_and_web_access(window,app):
    window.online_locations();dialog=window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('iclouddrive'))
    help_text=dialog.help.text()
    assert 'Apple Account' in help_text and 'SMS' in help_text
    assert 'App-spezifische Passwörter funktionieren nicht' in help_text
    assert 'Jeder Benutzer verbindet sein eigenes Konto' in help_text
    assert 'statt einer Browseranmeldung' in help_text
    dialog.close()


@pytest.mark.parametrize('kind', ['onedrive', 'dropbox'])
def test_publisher_native_oauth_saves_private_token_and_avoids_second_login(window,app,monkeypatch,kind):
    import configparser, json, secrets
    from opencommander import public_oauth, native_oauth, online_ui
    data={'client_id':'12345678-1234-1234-1234-123456789abc' if kind=='onedrive' else 'fixtureappkey123', 'flow':'pkce'}
    monkeypatch.setattr(public_oauth,'native_client',lambda k:data if k==kind else None)
    obtained={'access_token':secrets.token_urlsafe(20),'refresh_token':secrets.token_urlsafe(20),'token_type':'Bearer','expiry':'2030-01-01T00:00:00Z'}
    monkeypatch.setattr(native_oauth,'authorize',lambda *a:obtained)
    monkeypatch.setattr(online_ui.rclone_runtime,'ensure_cloud_backend',lambda c:'/fixture')
    calls=[]
    def command(config,args,c,**kwargs):
        calls.append((args,kwargs))
        if len(calls)==1:
            return {'State':'fixture','Option':{'Name':'config_refresh_token'}}
        if kind=='onedrive' and len(calls)==2:
            return {'State':'fixture-type','Option':{'Name':'config_type'}}
        return {'State':'fixture-choice','Option':{'Name':'config_driveid','Examples':[]}}
    monkeypatch.setattr(online_ui,'command_json',command)
    window.online_locations();dialog=window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData(kind))
    assert dialog.google_client_id.isHidden() and dialog.google_client_secret.isHidden()
    assert 'bereits eingerichtet' in dialog.help.text()
    expected=3 if kind=='onedrive' else 2
    dialog.next();wait(app,lambda:len(calls)==expected and not dialog.pending)
    assert calls[1][1]['result']=='false'
    if kind=='onedrive':assert calls[2][1]['result']=='onedrive'
    parser=configparser.ConfigParser(interpolation=None);parser.read(dialog.config)
    section=parser[dialog.profile['id']]
    assert section['client_id']==data['client_id'] and section['client_secret']==''
    assert section['oc_oauth_flow']=='pkce' and json.loads(section['token'])==obtained
    import os
    if os.name != 'nt':
        assert dialog.config.stat().st_mode & 0o777 == 0o600
    assert obtained['access_token'] not in str(window.settings.value('online_profiles'))
    dialog.state='';dialog.close()


def test_oauth_provider_switch_clears_other_provider_identity_and_invalid_id_is_explained(window,app):
    window.online_locations();dialog=window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    dialog.google_client_id.setText('fixture.apps.googleusercontent.com')
    dialog.google_client_secret.setText('synthetic-value')
    dialog.provider.setCurrentIndex(dialog.provider.findData('onedrive'))
    assert not dialog.google_client_id.text() and not dialog.google_client_secret.text()
    dialog.google_custom.setChecked(True);dialog.google_client_id.setText('invalid')
    dialog.next()
    assert not dialog.pending and 'Invalid public application identifier' in dialog.status.text()
    assert dialog.google_client_secret.isHidden()
    dialog.close()


@pytest.mark.parametrize('error,expected', [
    ('Incorrect password', 'Apple-ID oder Passwort'),
    ('Trust token expired', 'Sitzung abgelaufen'),
    ('Missing PCS cookies', 'Webzugriff'),
    ('HTTP 429 Retry-After: 45', '45 s'),
    ('HTTP 503', 'nicht verfügbar'),
])
def test_icloud_wizard_rejects_stale_questions(window, app, error, expected):
    window.language = 'de'
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('iclouddrive'))
    dialog.profile = dict(id='oc_fixture', kind='iclouddrive', name='iCloud')
    field, state = ('password', '*all-set,2,false') if 'password' in error else ('config_2fa', '2fa_do')
    question = {'State': state, 'Option': {'Name': field}}
    dialog.question(question)
    dialog.question(dict(question, Error=error + ' private-fixture'))
    assert expected in dialog.status.text() + dialog.next_button.text() and 'private-fixture' not in dialog.status.text()
    assert not dialog.state and not dialog.auth_option_name and dialog.answer.isHidden()
    assert not window.online_profiles
    if '429' in error:
        assert not dialog.next_button.isEnabled()
        dialog.next()
        assert not dialog.pending
        dialog.start_new('iclouddrive')
        assert not dialog.next_button.isEnabled()
        dialog.icloud_retry_until -= 46
        dialog.update_icloud_sms_button()
    assert dialog.next_button.isEnabled()
    dialog.close()


@pytest.mark.parametrize('previous', ['password', 'config_2fa_phone'])
def test_icloud_wizard_sms_waits_for_recipient_and_resend(window, app, monkeypatch, previous):
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('iclouddrive'))
    dialog.profile = dict(id='oc_fixture', kind='iclouddrive', name='iCloud')
    calls = []
    monkeypatch.setattr(dialog, 'work', lambda fn, done: calls.append(True))
    if previous == 'config_2fa_phone':
        dialog.question({'State': '2fa_sms_select', 'Option': {'Name': previous, 'DefaultStr': '1_sms',
                         'Examples': [{'Value': '1_sms'}, {'Value': '02_sms'}]}})
        assert dialog.answer.currentIndex() == -1
        dialog.next()
        assert not calls and 'Telefonnummer' in dialog.status.text()
        dialog.answer.setCurrentIndex(1)
        with monkeypatch.context() as m:
            m.setattr(dialog, 'continue_auth', calls.append)
            dialog.next()
        assert calls == ['02_sms']
    else:
        dialog.question({'State': '*all-set,2,false', 'Option': {'Name': previous}})
    sms = {'State': '2fa_sms_2_sms', 'Option': {'Name': 'config_2fa_sms'}}
    dialog.question(sms)
    assert not dialog.icloud_sms_button.isEnabled() and '30 s' in dialog.icloud_sms_button.text()
    dialog.icloud_sms_requested_at -= 12
    start = dialog.icloud_sms_requested_at
    dialog.question(dict(sms, Error='HTTP 401 Incorrect verification code'))
    assert dialog.state == sms['State'] and 'Letzten SMS-Code' in dialog.status.text()
    assert dialog.icloud_sms_requested_at == start and dialog.next_button.isEnabled()
    assert not dialog.icloud_sms_button.isEnabled()
    dialog.state = ''
    dialog.close()


@pytest.mark.parametrize('reply', [
    {'Error': 'trust token expired, please reauth'},
    {'Error': 'missing PCS cookies'},
    {'Error': 'Incorrect verification code', 'State': '2fa_do', 'Option': {'Name': 'config_2fa'}},
])
def test_icloud_web_feedback_preserves_guidance(window, app, monkeypatch, reply):
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('iclouddrive'))
    dialog.profile = dict(id='oc_fixture', kind='iclouddrive', name='iCloud')
    dialog.question(reply)
    before = dialog.status.text()
    launches = []
    monkeypatch.setattr(dialog, 'open_browser_url', lambda url: launches.append(url) or True)
    dialog.icloud_web_button.click()
    assert before and dialog.status.text() == before
    assert dialog.icloud_web_hint.text() == window.tr_key('icloud_opened').format(connect=window.tr_key('icloud_connect'))
    assert launches == ['https://www.icloud.com/iclouddrive/']
    assert not dialog.pending and not window.online_profiles
    dialog.state = ''
    dialog.close()


@pytest.mark.parametrize('gesture', ['escape', 'button'])
def test_delayed_paste_cancel_then_paste_to_local_target(window, app, monkeypatch, tmp_path, gesture):
    from threading import Event
    from opencommander import integrations, ui
    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    remote = right.directory
    local = tmp_path / 'local'
    local.mkdir()
    started, release = Event(), Event()
    original = integrations.invoke

    def invoke(action='list', identifier='', **options):
        if action != 'transfer-conflicts':
            return original(action, identifier, **options)
        started.set()
        assert release.wait(10)
        return {}

    monkeypatch.setattr(integrations, 'invoke', invoke)
    monkeypatch.setattr(ui, 'remote_location', lambda path: path == remote)
    window.activate(left)
    left.table.selectRow(0)
    window.copy_clipboard(True)
    window.activate(right)
    right.table.setFocus()
    window.paste_clipboard()
    try:
        assert started.wait(4)
        assert window.status.text() == window.tr_key('checking_destination_names')
        window.change_language('fr' if gesture == 'escape' else 'ar')
        assert window.status.text() == window.tr_key('checking_destination_names')
        assert window.cancel_check_button.text() == window.tr_key('path_cancel')
        if gesture == 'escape':
            QTest.keyClick(right.table, Qt.Key_Escape)
        else:
            assert window.cancel_check_button.isVisible()
            QTest.mouseClick(window.cancel_check_button, Qt.LeftButton)
        assert window.status.text() == window.tr_key('path_cancelled')
        assert not window.pending_transfer_checks
        assert source.is_file() and not window.engine.transfers.jobs()
        right.navigate(local)
        wait(app, lambda: right.listed_location[0] == local)
        window.paste_clipboard()
        wait(app, lambda: not window.busy and not source.exists())
        assert (local / source.name).read_text() == 'Hello from OpenCommander'
    finally:
        release.set()
    wait(app, lambda: not window.tasks)
    assert not list(remote.iterdir())
    assert len(window.engine.history) == 1
    assert not window.cancel_check_button.isVisible()


def test_delayed_paste_old_reply_cannot_clear_identical_retry(window, app, monkeypatch):
    from threading import Event
    from opencommander import integrations, ui
    left, right = window.panes
    remote = right.directory
    started, release = [Event(), Event()], [Event(), Event()]
    calls = []
    original = integrations.invoke

    def invoke(action='list', identifier='', **options):
        if action != 'transfer-conflicts':
            return original(action, identifier, **options)
        index = len(calls)
        calls.append(identifier)
        started[index].set()
        assert release[index].wait(10)
        return {}

    monkeypatch.setattr(integrations, 'invoke', invoke)
    monkeypatch.setattr(ui, 'remote_location', lambda path: path == remote)
    window.activate(left)
    left.table.selectRow(0)
    window.copy_clipboard(False)
    window.activate(right)
    try:
        window.paste_clipboard()
        assert started[0].wait(3)
        previous_tasks = set(window.tasks)
        assert window.cancel_transfer_check()
        window.paste_clipboard()
        assert started[1].wait(3)
        release[0].set()
        wait(app, lambda: window.tasks.isdisjoint(previous_tasks))
        assert window.cancel_check_button.isVisible() and len(window.pending_transfer_checks) == 1
        assert not window.engine.transfers.jobs()
        assert window.cancel_transfer_check()
    finally:
        for event in release:
            event.set()
    wait(app, lambda: not window.tasks)
    assert not window.pending_transfer_checks and not window.engine.history
    assert not list(remote.iterdir())


@pytest.mark.parametrize('kind', ['ftp', 'ftps', 'sftp'])
def test_return_to_saved_server_keeps_thumbnails_until_explicit_refresh(window, app, monkeypatch, kind):
    from opencommander import ui

    pane = window.active
    folder = pane.directory
    child = folder / 'Neighbor'
    child.mkdir()
    profile = dict(kind=kind, id='oc_fixture', name='Test server')
    monkeypatch.setattr(window, 'saved_online_location', lambda path: profile if path in (folder, child) else None)
    monkeypatch.setattr(ui, 'remote_location', lambda path: path in (folder, child))
    invalidated = []
    monkeypatch.setattr(window.thumbnails, 'reload_directory', invalidated.append)
    pane.navigate(child)
    wait(app, lambda: pane.loading_bar.isHidden())
    pane.navigate(folder)
    wait(app, lambda: pane.loading_bar.isHidden())
    assert invalidated == []
    pane.refresh(reconnect=True)
    wait(app, lambda: pane.loading_bar.isHidden())
    pane.refresh(reload_previews=True)
    wait(app, lambda: pane.loading_bar.isHidden())
    assert invalidated == [folder, folder]


def test_server_and_preview_messages_are_translated():
    from opencommander.i18n import desktop_locales, text

    for language, catalog in desktop_locales().items():
        for key in ('preview_cloud_changed', 'checking_destination_name', 'checking_destination_names',
                    'path_cancel', 'path_cancelled'):
            assert text(language, key) == catalog['messages'][key]
            if language != 'en':
                assert text(language, key) != text('en', key)


@pytest.mark.skipif(os.name == 'nt', reason='GTK mount prompts are handled by GVFS')
@pytest.mark.parametrize('language,hint', [('de', 'melde dich an'), ('en', 'sign in')])
def test_smb_desktop_prompt_closed_preserves_pane(window, app, monkeypatch, language, hint):
    from opencommander import integrations

    directory = window.active.directory
    window.language = language
    original = integrations.invoke

    def invoke(action='list', identifier='', **kwargs):
        if action == 'connect-location':
            raise integrations.SmbDialogClosed('internal helper detail')
        return original(action, identifier, **kwargs)

    monkeypatch.setattr(integrations, 'invoke', invoke)
    window.open_saved_smb('smb://nas.invalid/Test')
    wait(app, lambda: not window.opening_network_location)
    assert window.active.directory == directory
    assert hint in window.status.text() and 'SMB' in window.status.text()
    assert 'internal helper detail' not in window.status.text()


@pytest.mark.skipif(os.name == 'nt', reason='Linux block devices in the places bar')
def test_same_label_block_devices_keep_distinct_place_keys(window, app, tmp_path):
    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    mount = tmp_path / 'Photos'
    mount.mkdir()
    disk = dict(name='Photos', id=mount.as_uri(), path=str(mount), volume_id='usb-1',
                mounted=True, kind='USB', block_device='sdb1')
    image = dict(name='Photos', id='image-2', path=None, mounted=False, kind='Drive', block_device='loop7')
    window.place_order = ['device:image-2', 'device:usb-1']

    def captions(*devices):
        window.integration_locations = list(devices)
        window.update_places(mounts=[mount])
        return [(b.place_key, b.text()) for b in window.place_buttons if b.text().startswith('Photos')]

    assert captions(disk, image) == [('device:image-2', 'Photos (loop7)'), ('device:usb-1', 'Photos (USB sdb1)')]
    assert captions(disk) == [('device:usb-1', 'Photos')]
    assert disk['name'] == image['name'] == 'Photos'
    assert window.place_order == ['device:image-2', 'device:usb-1']


@pytest.mark.parametrize('key', ['history_error_permission', 'history_error_quota'])
@pytest.mark.parametrize('stage', ['planning', 'pending', 'copying'])
def test_blocked_transfer_history_shows_route_without_undo(window, app, key, stage):
    from PySide6.QtWidgets import QTextEdit

    source = window.panes[0].directory / 'Grüße.txt'
    directory = window.panes[1].directory
    job = window.engine.transfers.create([source], directory, 'keep')
    target = directory / 'Chosen name.txt'
    root = dict(source=str(source), status=stage)
    if stage == 'copying':
        root['target'] = str(target)
    job.update(status='blocked', roots=None if stage == 'planning' else [root],
               errors=[dict(time=time.time(), key=key, message='private diagnostic')])
    window.engine.transfers.save(job)
    window.history_dock.show()
    window.transfers.restore(automatic=True)
    panel = window.history_panel
    wait(app, lambda: 0 in panel.cards)
    card = panel.cards[0]
    assert not card.undo_button.isVisible() and not window.engine.can_undo
    card.info_button.click()
    details = card.info_dialog.findChild(QTextEdit).toPlainText()
    destination = target if stage == 'copying' else directory
    assert str(source) in details and window.tr_key(key) in details
    assert window.tr_key('history_destination') + ': ' + str(destination) in details.splitlines()
    assert 'private diagnostic' not in details
    card.info_dialog.close()
    panel.recovery.click()
    assert not panel.list.count()
    panel.recovery.click()
    assert panel.list.count() == 1
    window.transfers.cards[job['id']].state = 'complete'
    window.reload_history()
    assert panel.list.count() == 0 and not window.engine.history


@pytest.mark.parametrize('language', ['en', 'de', 'fr'])
def test_unconfirmed_upload_header_separates_local_and_external_completion(window, language):
    window.change_language(language)
    overview = window.transfers
    source, target = (pane.directory for pane in window.panes)

    def add(identifier, state, external):
        return overview.add(dict(id=identifier, sources=[str(source / 'Test.txt')], directory=str(target),
                                 created=1, status=state, external_unverified=external))

    pending = add('remote', 'complete', True)
    overview.render()
    notice = window.tr_key('transfer_state_unconfirmed')
    done = window.tr_key('transfer_summary_completed')
    assert notice in overview.toggle.text() and done not in overview.toggle.text()
    assert pending.title.property('transferState') == 'unconfirmed'
    add('local', 'complete', False)
    add('cancelled', 'cancelled', True)
    overview.toggle.setChecked(False)
    overview.render()
    assert f'1 {done}' in overview.toggle.text() and f'1 {notice}' in overview.toggle.text()
    add('paused', 'paused', True)
    overview.render()
    assert f'1 {notice}' in overview.toggle.text()
    assert window.tr_key('transfer_summary_paused') in overview.toggle.text()
    overview.forget_finished('remote')
    assert notice not in overview.toggle.text()


@pytest.mark.parametrize('dark', [True, False])
def test_disabled_menu_action_has_distinct_text(window, dark):
    from PySide6.QtWidgets import QMenu

    if window.dark != dark:
        window.toggle_theme()
    menu = QMenu(window)
    action = menu.addAction('Share with link …')
    menu.adjustSize()

    def contrast(enabled):
        action.setEnabled(enabled)
        image = menu.grab(menu.actionGeometry(action)).toImage()
        background = image.pixelColor(2, image.height() // 2).lightness()
        return max(abs(image.pixelColor(x, y).lightness() - background)
                   for x in range(2, image.width() - 2) for y in range(2, image.height() - 2))

    enabled = contrast(True)
    disabled = contrast(False)
    assert 0 < disabled < enabled - 20


@pytest.mark.parametrize('language', ['fr', 'ar', 'zh-Hans'])
def test_history_unconfirmed_upload_warning(window, language):
    from PySide6.QtWidgets import QLabel
    from opencommander import cloud_targets, history_ui

    window.language = language
    operation = dict(label='copy', id='qa', time=time.time(), warnings=[cloud_targets.UNVERIFIED],
                     records=[dict(source='QA.txt', destination='Mount/QA.txt')])
    card = history_ui.HistoryCard(window, operation)
    warning = card.findChild(QLabel, 'historyWarning')
    assert warning.text() == window.tr_key('transfer_state_unconfirmed')
    details = history_ui.describe(operation, language)
    assert warning.text() in details and cloud_targets.UNVERIFIED in details
    assert operation['warnings'] == [cloud_targets.UNVERIFIED]
    card.deleteLater()


@pytest.mark.skipif(os.name == 'nt', reason='Linux Online Accounts integration')
def test_connections_filtered_icloud_language_change(window, app, monkeypatch):
    from opencommander import integrations, ui
    from opencommander.i18n import desktop_locales

    synced = window.state_dir.parent / 'iCloud Drive'
    synced.mkdir()
    wait(app, lambda: not window.integration_scanning)
    monkeypatch.setattr(ui, 'cloud_locations', lambda: [synced])
    monkeypatch.setattr(integrations, 'invoke', lambda *_: [])
    window.local_cloud_places = [synced]
    window.change_language('en')
    window.connections()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending)
    dialog.search.setText('iCloud')
    assert dialog.selected()['id'] == 'setup:iclouddrive'
    QTest.keyClick(dialog.search, Qt.Key_Return)
    QTest.keyClick(dialog.items, Qt.Key_Down)
    assert dialog.selected()['path'] == str(synced)
    accounts = dialog.new_connection.menu().actions()[-1]
    for language in ('fr', 'ar', 'zh-Hans', 'de', 'en'):
        window.change_language(language)
        app.processEvents()
        assert dialog.search.text() == 'iCloud' and dialog.selected()['path'] == str(synced)
        assert dialog.open_button.text() == window.tr_key('connection_open')
        assert dialog.address.layoutDirection() == Qt.LeftToRight
        assert accounts.text() == window.tr_key('connection_linux_accounts')
        display_path = f'\u2066{synced}\u2069' if language == 'ar' else str(synced)
        assert dialog.items.currentItem().text().endswith(display_path)
        assert dialog.items.currentItem().toolTip().endswith(display_path)
    for code, locale in desktop_locales().items():
        label = locale['messages']['connection_linux_accounts']
        assert 'Linux' in label and (code == 'en' or label != accounts.text())
    dialog.close()


@pytest.mark.parametrize('response', ['current', 'cached', 'missing'])
def test_onedrive_tab_parent_confirmation(window, app, monkeypatch, cloud_tree_fixture, response):
    import sys
    from opencommander import online_ui
    from opencommander.cloud_listing import CloudRows

    if sys.platform != 'linux':
        pytest.skip('Linux tab restoration')
    root, parent, child, _, _, reads = cloud_tree_fixture
    original = online_ui.list_cloud
    expected_reads = 2 if response == "cached" else 1
    pane = window.panes[0]

    def listing(main, profile, directory, cancel):
        entries = original(main, profile, directory, cancel)
        if directory == parent:
            if response == 'cached':
                return CloudRows(entries, 'Cached listing')
            if response == 'missing':
                return []
        return entries

    monkeypatch.setattr(online_ui, 'list_cloud', listing)
    pane.tabs.current().directory = child
    pane.show_current_tab()
    if response != 'current':
        wait(app, lambda: pane.retry_loading.isVisible())
        assert child not in reads and not pane.model.entries
        assert pane.restoring_parent == parent
        if response == 'missing':
            assert 'Saved folder missing' in pane.message.text()
            return
        assert 'Waiting for current folder' in pane.message.text()
        response = 'current'
        pane.refresh()
    wait(app, lambda: pane.listed_location == (child, None, ''))
    assert reads.count(parent) == expected_reads
    assert reads.count(child) == 1 and reads.index(parent) < reads.index(child)
    assert pane.restoring_parent is None and pane.cloud_tree.path(pane.tree.currentIndex()) == child


def test_compact_copy_readonly_survives_restart_without_mislabeling_permissions(window, app):
    left, right = (p.directory for p in window.panes)
    job = window.engine.transfers.create([left / 'Grüße.txt'], right, 'keep')
    job.update(status='blocked', error='fixture EROFS',
               errors=[dict(message='fixture EROFS', key='history_error_read_only')])
    window.engine.transfers.save(job)
    window.close()
    wait(app, lambda: not window.isVisible())
    reopened = MainWindow(window.state_dir, left, right)
    reopened.show()
    try:
        wait(app, lambda: job['id'] in reopened.transfers.cards)
        card = reopened.transfers.cards[job['id']]
        for language in ('de', 'fr', 'en'):
            reopened.language = language
            card.render()
            assert reopened.tr_key('history_error_read_only') in card.title.text()
            assert 'Grüße.txt' in card.title.text()
        card.error = 'permission denied'
        card.render()
        assert reopened.tr_key('history_error_read_only') not in card.title.text()
        assert not reopened.engine.history and not list(right.iterdir())
    finally:
        reopened.close()
        wait(app, lambda: not reopened.isVisible())


def test_compact_transfer_card_localizes_current_disk_full_error(window, app):
    job = window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],
                                         window.panes[1].directory, 'keep')
    job.update(status='blocked', error='Storage failure',
               errors=[dict(message='Storage failure', key='history_error_space')])
    card = window.transfers.add(job)
    card.minimize.setChecked(True)
    for language, hint in [('de', 'Speicherplatz'), ('en', 'free space'), ('fr', 'espace libre')]:
        window.language = language
        card.render()
        assert hint in card.title.text() and 'Grüße.txt' in card.title.text()
        assert 'NAS' not in card.title.text()
    card.error = 'Other failure'
    card.render()
    assert window.tr_key('transfer_state_blocked_compact') in card.title.text()
    assert 'espace libre' not in card.title.text()


@pytest.mark.parametrize('outcome', ['cached', 'preserved', 'recovered'])
def test_cloud_final_retry_expiry(window, app, monkeypatch, cloud_tree_fixture, outcome):
    from types import SimpleNamespace
    from opencommander import online_ui, ui
    from opencommander.cloud_listing import CloudError, CloudRows
    from PySide6.QtCore import QTimer

    root, projects, *_ = cloud_tree_fixture
    window.change_language('fr')
    pane = window.panes[0]
    original = online_ui.list_cloud
    calls = []
    now = ui.time.monotonic()
    monkeypatch.setattr(ui, 'time', SimpleNamespace(**{**vars(ui.time), 'monotonic': lambda: now}))
    timers = []
    single = QTimer.singleShot

    def schedule(delay, *args):
        if getattr(args[-1], '__name__', '') == 'expire_after_retries':
            timers.append((delay, args[-1]))
        else:
            single(delay, *args)

    def listing(*args):
        calls.append(args[2])
        if len(calls) == 2 and outcome == 'preserved':
            raise CloudError('Indisponible', True)
        warning = 'Indisponible' if len(calls) == 2 else ''
        return CloudRows(original(*args), warning, expires_at=now + 300)

    monkeypatch.setattr(QTimer, 'singleShot', schedule)
    monkeypatch.setattr(online_ui, 'list_cloud', listing)
    pane.navigate(root)
    wait(app, lambda: pane.listed_location == pane.location() and pane.proxy.rowCount() > 0)
    pane.cloud_retry_count = 3
    pane.refresh(automatic=True)
    wait(app, lambda: pane.retry_loading.isVisible() and not pane.loading_bar.isVisible())
    assert pane.proxy.rowCount() and projects in pane.cloud_tree.items
    assert len(timers) == 1 and timers[0][0] == 300000
    now += 299
    timers.pop()[1]()
    assert pane.proxy.rowCount() and timers[0][0] == 1000
    if outcome == 'recovered':
        pane.refresh()
        wait(app, lambda: len(calls) == 3 and not pane.loading_bar.isVisible())
    now += 1
    timers.pop()[1]()
    if outcome == 'recovered':
        assert pane.proxy.rowCount() and projects in pane.cloud_tree.items
        assert not pane.message.text()
    else:
        assert not pane.proxy.rowCount() and projects not in pane.cloud_tree.items
        assert 'expiré' in pane.message.text() and ' / ' not in pane.message.text()
        assert pane.retry_loading.isVisible() and calls == [root, root]
    assert not timers


def test_cloud_pane_clears_expired_rows_while_refresh_is_in_progress(window, app, monkeypatch, cloud_tree_fixture):
    import time
    from opencommander import online_ui
    from opencommander.cloud_listing import CloudError, CloudRows

    root, *_ = cloud_tree_fixture
    original = online_ui.list_cloud
    expired = False
    pane = window.panes[0]

    def listing(main, profile, path, cancel):
        if expired:
            raise CloudError('Temporary cloud connection error', True)
        return CloudRows(original(main, profile, path, cancel), expires_at=time.monotonic() + 300)

    monkeypatch.setattr(online_ui, 'list_cloud', listing)
    pane.navigate(root)
    wait(app, lambda: pane.listed_location == pane.location() and pane.proxy.rowCount() > 0)
    pane.cloud_rows_expire_at = time.monotonic() - 1
    expired = True
    pane.refresh()
    assert pane.proxy.rowCount() == 0
    wait(app, lambda: pane.retry_loading.isVisible())
    assert pane.proxy.rowCount() == 0
    assert 'Last loaded listing' not in pane.message.text()


@pytest.mark.parametrize('technical_label, duplicate', [
    ('Archive (personal)', False),
    ('OneDrive (business)', False),
    ('Archive (personal)', True),
])
def test_onedrive_requires_explicit_drive_choice_for_technical_or_ambiguous_options(
        window, app, monkeypatch, technical_label, duplicate):
    from opencommander import online_ui

    window.online_locations()
    dialog = window.online_dialog
    dialog.profile = dict(id='oc_fixture', name='Fixture', kind='onedrive')
    dialog.cloud_auth = True
    options = [{'Value': 'internal', 'Help': technical_label}]
    if duplicate:
        options.extend({'Value': identifier, 'Help': 'OneDrive (personal)'} for identifier in ('first', 'second'))
    dialog.question({'State': 'drive-choice', 'Option': {'Name': 'config_driveid',
                     'DefaultStr': 'internal', 'Examples': options}})
    calls = []
    monkeypatch.setattr(dialog, 'work', lambda work, _done: work())
    monkeypatch.setattr(online_ui, 'command_json', lambda *args, **kw: calls.append(kw['result']))
    assert dialog.answer.currentIndex() == -1
    dialog.next_button.click()
    assert not calls and 'Select a drive' in dialog.status.text()
    dialog.answer.setCurrentIndex(dialog.answer.findData('internal'))
    dialog.next_button.click()
    assert calls == ['internal']
    dialog.state = ''
    dialog.close()


@pytest.mark.parametrize('payload, message', [
    ('access_denied', 'Browser sign-in denied'),
    ('expired_token', 'Authentication timed out'),
])
@pytest.mark.parametrize('delivery', ['process_error', 'option_error'])
def test_browser_failure_allows_only_new_confirmed_connection(window, app, monkeypatch, payload, message, delivery):
    import configparser
    import threading
    from opencommander import online_ui
    from opencommander.cloud_config import config_login_exception

    window.language = 'en'
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('onedrive'))
    monkeypatch.setattr('opencommander.public_oauth.select_native', lambda *args: None)
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    entered, release = threading.Event(), threading.Event()
    identifiers = []
    marker = 'QA_INTERNAL_DIAGNOSTIC'

    def command(config, arguments, cancel, **kwargs):
        alias = arguments[2]
        identifiers.append(alias)
        online_ui.server.write_config(config, alias, {'type': 'onedrive'})
        if len(identifiers) == 1:
            if delivery == 'process_error':
                raise config_login_exception(config, alias, payload + ' ' + marker)
            return {'State': 'unfinished', 'Error': payload + ' ' + marker}
        if len(identifiers) == 2:
            entered.set()
            assert release.wait(4)
            return {}
        return {}

    def mount(main, profile, cancel):
        return main.panes[0].directory

    monkeypatch.setattr(online_ui, 'command_json', command)
    monkeypatch.setattr(online_ui, 'mount_profile', mount)
    dialog.next()
    wait(app, lambda: not dialog.pending)
    assert message in dialog.status.text() and 'Start a new sign-in' in dialog.status.text()
    assert marker not in dialog.status.text() and not dialog.state and not window.online_profiles
    parser = configparser.ConfigParser()
    parser.read(dialog.config)
    assert not parser.sections()

    dialog.next()
    wait(app, entered.is_set)
    dialog.close()
    assert not dialog.isVisible()
    release.set()
    wait(app, lambda: not dialog.pending)
    assert not window.online_profiles and not dialog.state
    assert not dialog.isVisible()

    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('onedrive'))
    dialog.next()
    wait(app, lambda: not dialog.pending and len(window.online_profiles) == 1)
    assert len(set(identifiers)) == 3
    assert window.online_profiles[0]['id'] == identifiers[-1]
    parser = configparser.ConfigParser()
    parser.read(dialog.config)
    assert parser.sections() == [identifiers[-1]]
    dialog.close()


@pytest.mark.skipif(os.name == 'nt', reason='GNOME keyring')
def test_gnome_webdav_login_is_explicit_and_not_copied(window, app, monkeypatch):
    from opencommander import online_ui, server_connections as server
    window.online_locations()
    dialog = window.online_dialog
    dialog.start_new('webdav')
    form = dialog.server_form
    form.host.setText('https://ewebdav.pcloud.com/QA/')
    form.user.setText('qa')
    assert form.desktop_login.isVisible() and not form.desktop_login.isChecked()
    form.desktop_login.setChecked(True)
    assert not form.secret.isEnabled()
    form.host.setText('https://example.org/QA/')
    assert not form.desktop_login.isChecked() and form.desktop_login.isHidden() and form.secret.isEnabled()
    form.host.setText('https://ewebdav.pcloud.com/QA/')
    form.desktop_login.setChecked(True)
    monkeypatch.setattr(server, 'keyring', lambda *args: pytest.fail('No copying credentials'))
    monkeypatch.setattr(server, 'desktop_webdav_login', lambda *args: 'synthetic')
    monkeypatch.setattr(server, 'check_webdav', lambda *args: None)
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *args: window.active.directory)
    dialog.next_button.click()
    wait(app, lambda: not dialog.pending)
    profile, = window.online_profiles
    assert profile['desktop_webdav'] and profile['remember_secret']
    assert profile['id'] not in window.server_secrets
    dialog.edit_saved()
    assert form.desktop_login.isChecked() and not form.secret.text()
    dialog.close()


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux sync navigation')
@pytest.mark.parametrize('folder,kind', [('Dropbox', 'dropbox'), ('OneDrive', 'onedrive'),
                                         ('iCloudDrive', 'iclouddrive'), ('Google Drive', 'drive'),
                                         ('pCloudDrive', 'pcloud'), ('QA Team', 'dropbox'),
                                         ('QA Office', 'onedrive')])
@pytest.mark.parametrize('choice', ['cancel', 'web', 'online', 'multiple'])
def test_linux_sync_trash_navigation_never_deletes(window, monkeypatch, tmp_path, folder, kind, choice):
    import json
    window.language = "de"
    from PySide6.QtWidgets import QMessageBox
    from PySide6.QtCore import QTimer
    from opencommander import connection_actions, cloud_actions
    from opencommander.filesystem import Entry
    root = tmp_path / folder
    root.mkdir()
    source = root / 'QA.txt'
    source.write_bytes(b'original')
    from opencommander.filesystem import cloud_locations
    if folder == 'QA Team':
        (tmp_path / '.dropbox').mkdir()
        (tmp_path / '.dropbox/info.json').write_text(json.dumps({'business': {'path': str(root)}}))
    if folder == 'QA Office':
        directory = tmp_path / '.config/onedrive'
        directory.mkdir(parents=True)
        (directory / 'config').write_text('# sync_dir = "~/Old"\nsync_dir = "~/QA Office"\n')
    window.local_cloud_places = cloud_locations(tmp_path)
    assert root in window.local_cloud_places
    profile = dict(id='oc_qa', name='Example', kind=kind)
    window.online_profiles = [profile]
    if choice == 'multiple':
        window.online_profiles.append(dict(profile, id='oc_second'))
    seen = []
    monkeypatch.setattr(window.active, 'selected', lambda: [Entry(source.name, source, False)])
    monkeypatch.setattr(window, 'open_online_profile', seen.append)
    monkeypatch.setattr(window, 'connections', lambda: seen.append('choose'))
    monkeypatch.setattr(window, 'run_trash', lambda *_: pytest.fail('Unexpected mutation'))
    monkeypatch.setattr(connection_actions.QDesktopServices, 'openUrl', lambda url: seen.append(url.toString()) or True)
    def answer():
        box = QApplication.activeModalWidget()
        target = {'web': window.tr_key('restore_provider_trash'), 'online': 'Online-Ort öffnen',
                  'multiple': 'Verbindungen öffnen', 'cancel': window.tr_key('cancel')}[choice]
        button = next((b for b in box.buttons() if b.text() == target), None)
        if button:
            button.click()
        else:
            box.reject()
    QTimer.singleShot(0, answer)
    window.trash_selected()
    assert seen == {'web': [cloud_actions.PROVIDER_HOME[kind]], 'online': [profile],
                    'multiple': ['choose'], 'cancel': []}[choice]
    assert source.read_bytes() == b'original' and not window.engine.history


@pytest.mark.skipif(__import__('sys').platform != 'linux', reason='Linux Secret Service')
@pytest.mark.parametrize('action', ['retry', 'restart', 'closemain', 'closewizard', 'escape', 'abandon', 'switchprovider', 'translatepending'])
def test_keyring_retry_keeps_completed_browser_login(window, app, monkeypatch, tmp_path, action):
    from opencommander import online_ui, server_connections
    runtime = tmp_path / 'runtime-vault'
    runtime.mkdir(mode=0o700)
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(runtime))
    monkeypatch.setattr('opencommander.transfer_store.mount_identity', lambda _: {'filesystem': 'tmpfs'})
    window.use_cloud_keyring = True
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('dropbox'))
    calls = []
    stores = []
    def command(path, args, cancel, **kwargs):
        calls.append(args)
        assert path.is_relative_to(runtime)
        server_connections.write_config(path, dialog.profile['id'],
                                        dict(type='dropbox', token='{"access_token":"synthetic-key"}'))
        return {'State': ''}
    def keyring(state, identifier, action, value):
        stores.append(action)
        if len(stores) == 1:
            raise RuntimeError('locked')
        return True
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda *_: '/fixture')
    monkeypatch.setattr(online_ui, 'command_json', command)
    monkeypatch.setattr(server_connections, 'keyring', keyring)
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *_: window.panes[1].directory)
    dialog.next()
    wait(app, lambda: not dialog.pending)
    assert dialog.pending_keyring and not window.online_profiles
    assert not dialog.provider.isEnabled()
    assert not dialog.login_button.isEnabled()
    assert dialog.next_button.isEnabled() and dialog.restart_button.isEnabled()
    if action == 'translatepending':
        from opencommander.i18n import desktop_locales
        snapshots = []
        for language in desktop_locales():
            window.change_language(language)
            snapshots.append((dialog.next_button.text(), window.tr_key('retry_transfer_storage'),
                              dialog.status.text(), window.tr_key('cloud_store_pending'),
                              dialog.google_custom.isEnabled(), dialog.advanced.isEnabled()))
        dialog.next()
        wait(app, lambda: not dialog.pending)
        assert len(snapshots) == 20
        for button, expected, message, translation, custom, advanced in snapshots:
            assert button == expected
            assert message == translation and message != 'cloud_store_pending'
            assert not custom and not advanced
        assert dialog.google_custom.isEnabled() and dialog.advanced.isEnabled()
        assert stores == ['store', 'store'] and len(calls) == 1
        assert window.online_profiles == [dialog.profile] and dialog.profile['cloud_keyring']
        return
    if action == 'switchprovider':
        from opencommander.connections_ui import ConnectionsDialog
        connections = ConnectionsDialog(window)
        connections.start_new('drive')
        connections.open_webdav_setup('davs://example.invalid/')
        connections.open_server_setup('sftp://example.invalid/')
        assert dialog.pending_keyring and dialog.provider.currentData() == 'dropbox'
        assert len(calls) == 1 and stores == ['store']
    if action in ('closemain', 'closewizard', 'escape', 'abandon'):
        pending_config = dialog.config
        box = online_ui.QMessageBox
        prompts = []
        def confirm(prompt):
            prompts.append((prompt.defaultButton(), prompt.escapeButton(), prompt.button(box.Cancel),
                            prompt.button(box.Discard).text(), prompt.button(box.Cancel).text()))
            return box.Discard if action == 'abandon' else box.Cancel
        monkeypatch.setattr(box, 'exec', confirm)
        if action == 'closemain':
            assert not window.close() and not window.closing
            assert not prompts
        else:
            if action == 'escape':
                dialog.reject()
            else:
                dialog.close()
            assert len(prompts) == 1
            default, escape, cancel, discard_label, cancel_label = prompts[0]
            assert default is escape is cancel
            assert discard_label == window.tr_key('cloud_discard_action')
            assert cancel_label == window.tr_key('cancel')
        if action == 'abandon':
            assert not pending_config.exists() and not dialog.isVisible()
            assert not dialog.pending_keyring and not window.online_profiles
            return
        assert dialog.isVisible() and dialog.pending_keyring and pending_config.exists()
    if action == 'restart':
        pending_config = dialog.config
        dialog.restart_button.click()
        assert not dialog.pending_keyring and dialog.profile is None
        assert dialog.provider.isEnabled() and dialog.login_button.isEnabled()
        assert not pending_config.exists() and not window.online_profiles
        assert len(calls) == 1 and stores == ['store']
        dialog.close()
        return
    dialog.next()
    wait(app, lambda: not dialog.pending)
    assert dialog.provider.isEnabled() and dialog.login_button.isEnabled()
    assert len(calls) == 1 and stores == ['store', 'store']
    assert window.online_profiles == [dialog.profile] and dialog.profile['cloud_keyring']
    assert 'synthetic-key' not in str(window.settings.value('online_profiles'))
    assert 'synthetic-key' not in dialog.default_config.read_text()
    dialog.close()


def test_retained_cross_cloud_move_waits_for_user_after_restart(window, monkeypatch):
    source = window.panes[0].directory / 'Grüße.txt'
    directory = window.panes[1].directory
    store = window.engine.transfers
    job = store.create([source], directory, 'keep', move=True, cloud_target=dict(scope=dict(kind='drive')))
    job.update(status='running', roots=[dict(source=str(source), target=str(directory / source.name),
                                            status='cleanup', originals_retained=True)])
    store.save(job)
    monkeypatch.setattr(window.transfers, 'submit', lambda *_: pytest.fail('unexpected automatic move'))
    window.transfers.restore(automatic=True)
    assert store.get(job['id'])['status'] == 'paused'
    assert window.transfers.cards[job['id']].cancel.isEnabled()


@pytest.mark.parametrize('ambiguous', [False, True])
def test_manual_onedrive_library_reopens_with_its_selected_id(tmp_path, app, monkeypatch, ambiguous):
    """The selected technical library must survive a fresh window and backend read."""
    import configparser
    from opencommander import online_ui

    choices = [{'Value': 'library', 'Help': 'Archive (personal)'}]
    if ambiguous:
        choices.extend({'Value': name, 'Help': 'OneDrive (personal)'} for name in ('first', 'second'))
    for name in ('library', 'first', 'second', 'left', 'right'):
        folder = tmp_path / name
        folder.mkdir()
        (folder / (name + '.txt')).write_text(name)
    answers, opened = [], []

    def command(config, arguments, cancel, result=None, **kwargs):
        if arguments[1] == 'create':
            return {'State': 'drive-choice', 'Option': {'Name': 'config_driveid',
                    'DefaultStr': 'library', 'Examples': choices}}
        answers.append(result)
        online_ui.server.write_config(config, arguments[2], {'type': 'onedrive', 'drive_id': result})
        return {}

    def mount(main, profile, cancel):
        config = configparser.ConfigParser()
        config.read(online_ui.private_config(main.state_dir))
        identifier = config[profile['id']]['drive_id']
        opened.append((profile['id'], identifier))
        return tmp_path / identifier

    monkeypatch.setattr('opencommander.public_oauth.select_native', lambda *args: None)
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    monkeypatch.setattr(online_ui, 'command_json', command)
    monkeypatch.setattr(online_ui, 'mount_profile', mount)
    for index in range(2):
        main = MainWindow(tmp_path / 'state', tmp_path / 'left', tmp_path / 'right')
        main.show()
        try:
            wait(app, lambda: main.active.proxy.rowCount() == 1)
            if index == 0:
                main.online_locations()
                dialog = main.online_dialog
                dialog.next_button.click()
                wait(app, lambda: not dialog.pending and dialog.state == 'drive-choice')
                assert dialog.answer.currentIndex() == -1
                dialog.next_button.click()
                assert not answers and not main.online_profiles
                dialog.answer.setCurrentIndex(dialog.answer.findData('library'))
                dialog.next_button.click()
            else:
                profile, = main.online_profiles
                assert profile['id'] == opened[0][0]
                main.open_online_profile(profile)
            wait(app, lambda: len(opened) == index + 1 and main.active.directory == tmp_path / 'library'
                 and [row.name for row in main.active.model.entries] == ['library.txt'])
            assert answers == ['library'] and opened[-1] == opened[0]
        finally:
            main.close()
            wait(app, lambda: not main.isVisible(), timeout=20)
            main.deleteLater()
            app.sendPostedEvents(None, QEvent.DeferredDelete)
            app.processEvents()


@pytest.mark.parametrize('reply,expected', [
    ('authorization_declined', 'Anmeldung abgelehnt'),
    ('expired_token', 'Anmeldung abgelaufen'),
    ('bad_verification_code', 'Anmeldecode'),
    ('invalid_client', 'App-Registrierung'),
    ('unsupported_fixture_error', 'Online-Konfiguration fehlgeschlagen'),
])
def test_onedrive_sign_in_diagnostic_keeps_saved_login(window, app, monkeypatch, reply, expected):
    import configparser
    from opencommander import online_ui
    from opencommander.cloud_config import config_login_exception

    window.change_language('de')
    previous = dict(id='oc_previous', name='QA', kind='onedrive')
    window.online_profiles = [previous]
    window.save_online_profiles()
    window.online_locations()
    dialog = window.online_dialog
    dialog.start_new('onedrive')
    monkeypatch.setattr('opencommander.public_oauth.select_native', lambda *args: None)
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    previous_config = {'type': 'onedrive', 'drive_id': 'qa-original'}
    online_ui.server.write_config(dialog.config, previous['id'], previous_config)
    marker = 'QA_PRIVATE_RESPONSE'

    def rejected(config, args, cancel, **kwargs):
        assert args[2] != previous['id']
        online_ui.server.write_config(config, args[2], {'type': 'onedrive'})
        raise config_login_exception(config, args[2], reply + ' ' + marker)

    monkeypatch.setattr(online_ui, 'command_json', rejected)
    dialog.next_button.click()
    wait(app, lambda: not dialog.pending)
    message = dialog.status.text()
    assert expected in message
    assert marker not in message and marker not in repr(window.engine.history)
    assert window.online_profiles == [previous]
    parser = configparser.ConfigParser()
    parser.read(dialog.config)
    assert dict(parser[previous['id']]) == previous_config
    dialog.close()


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux sync locations')
@pytest.mark.parametrize('count', [0, 2])
def test_sync_trash_replaces_stale_connection_filter(window, app, tmp_path, monkeypatch, count):
    from PySide6.QtCore import QTimer
    from opencommander import connections_ui, integrations
    from opencommander.filesystem import Entry

    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    monkeypatch.setattr(integrations, 'invoke', lambda *_: [])
    monkeypatch.setattr(connections_ui, 'check_cloud', lambda *_: 'active')
    root = tmp_path / 'Dropbox'
    folder = root / 'QA'
    folder.mkdir(parents=True)
    source = folder / 'Member.txt'
    source.write_bytes(b'QA')
    window.local_cloud_places = {root: 'dropbox'}
    window.online_profiles = [dict(id=f'oc_qa{i}', kind='dropbox', name=f'Team {i}') for i in range(count)]
    window.online_profiles.append(dict(id='oc_other', kind='drive', name='Dropbox online project'))
    window.connections()
    dialog = window.connections_dialog
    wait(app, lambda: not dialog.pending and dialog.check_cancel is None)
    dialog.search.setText('OneDrive')
    dialog.close()
    opened = []
    monkeypatch.setattr(window, 'open_online_profile', opened.append)

    def choose_connections():
        message = QApplication.activeModalWidget()
        for button in message.buttons():
            if button.text() == window.tr_key('sync_open_connections'):
                button.click()
                return
        message.reject()

    QTimer.singleShot(0, choose_connections)
    assert not window.confirm_removal([Entry(folder.name, folder, True)])
    wait(app, lambda: not dialog.pending and dialog.check_cancel is None)
    assert dialog.isVisible()
    visible = {key for key, item in connection_rows(dialog, include_setup=True).items() if not item.isHidden()}
    assert visible == ({'oc_qa0', 'oc_qa1'} if count else {'setup:dropbox'})
    assert dialog.search.text() == 'Dropbox online'
    dialog.search.setText('OneDrive')
    assert dialog.selected()['id'] == 'setup:onedrive'
    assert not opened and not window.engine.history and source.read_bytes() == b'QA'
    dialog.close()


def test_cloud_submenu_missing_browser_offers_provider_address(window, app, tmp_path, monkeypatch):
    from PySide6.QtWidgets import QDialog, QLineEdit, QMenu
    from opencommander import cloud_actions
    from opencommander.filesystem import Entry

    root = tmp_path / 'QA'
    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    window.external_cloud_profiles = [dict(id='external_qa', kind='pcloud', name='Team',
                                            external=True, mount_root=str(root))]
    pane = window.active
    monkeypatch.setattr(pane, 'selected', lambda: [Entry('QA.txt', root / 'QA.txt', False)])
    calls = []
    monkeypatch.setattr(cloud_actions.QDesktopServices, 'openUrl', lambda url: calls.append(url.toString()) or False)
    menu = QMenu(window)
    cloud_actions.add_cloud_actions(menu, pane)
    menu.actions()[-1].menu().actions()[-1].trigger()
    dialog = window.findChild(QDialog, 'providerAddress')
    assert dialog and dialog.isVisible()
    field = dialog.findChild(QLineEdit)
    assert field.isReadOnly() and calls == [field.text()] == [cloud_actions.PROVIDER_HOME['pcloud']]
    dialog.close()


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux pane drop policy')
@pytest.mark.parametrize('area', ['row', 'path_edit', 'title', 'tree'])
def test_cross_pane_uses_open_directory(window, app, area):
    left, right = window.panes
    folder = right.directory / 'Child'
    folder.mkdir()
    right.refresh()
    wait(app, lambda: right.proxy.rowCount() == 1)
    if area == 'row':
        point = right.table.viewport().mapToGlobal(right.table.visualRect(right.proxy.index(0, 0)).center())
    else:
        widget = getattr(right, area)
        point = widget.mapToGlobal(widget.rect().center())
    viewport, drag = begin_file_drag(window, app)
    move_file_drag(viewport, point, app)
    assert drag.target[3] == right.directory and not drag.expand_timer.isActive()
    QTest.mouseRelease(viewport, Qt.LeftButton, pos=viewport.mapFromGlobal(point))
    wait(app, lambda: bool(window.engine.history) and not window.busy)
    assert (right.directory / 'Grüße.txt').read_bytes() == (left.directory / 'Grüße.txt').read_bytes()
    assert not list(folder.iterdir())


def test_drive_warning_during_browser_handoff(window, monkeypatch):
    from opencommander import i18n
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    dialog.pending = True
    shown = []
    monkeypatch.setattr(dialog, 'open_browser', lambda: shown.append(dialog.help.text()))
    dialog.browser_ready(dialog.cancel, 'https://example.invalid/')
    assert shown == [window.tr_key('cloud_google_unverified')]
    assert all(locale['messages']['cloud_google_unverified'] for locale in i18n.desktop_locales().values())
    dialog.pending = False
    dialog.close()


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux native drag')
def test_native_cross_pane_path_bar_drop(window, app, monkeypatch):
    from PySide6.QtGui import QDragEnterEvent
    left, right = window.panes
    path = left.directory / 'Grüße.txt'
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(path))])
    window.native_file_drag = dict(mime=mime, source_pane=left, move_default=False, archive=None)
    received = []
    monkeypatch.setattr(window, 'drop_files', lambda paths, move, directory, **kw: received.append((paths, move, directory)))
    try:
        point = right.path_edit.rect().center()
        args = Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier
        enter = QDragEnterEvent(point, *args)
        QApplication.sendEvent(right.path_edit, enter)
        assert enter.isAccepted()
        drop = QDropEvent(QPointF(point), *args)
        QApplication.sendEvent(right.path_edit, drop)
        assert drop.isAccepted()
        assert received == [([path], False, right.directory)]
    finally:
        window.native_file_drag = None


def test_ntfs_extra_check_preference(window, app):
    panel = window.transfers
    panel.focus_panel()
    app.processEvents()
    button = panel.ntfs_checks
    assert button.isVisible() and not button.isChecked()
    assert button.accessibleName() == window.tr_key('transfer_ntfs_checks')
    QTest.mouseClick(button, Qt.LeftButton)
    assert window.settings.value('extra_ntfs_checks', False, type=bool)


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux desktop trash')
def test_linux_delete_choice_and_shift(window, app, monkeypatch, tmp_path):
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QCheckBox, QDialogButtonBox, QRadioButton, QPushButton
    from opencommander import linux_trash

    monkeypatch.setenv('XDG_DATA_HOME', str(tmp_path / 'data'))
    pane = window.active
    source = pane.directory / 'Grüße.txt'
    pane.table.selectRow(0)
    pane.table.setFocus()
    decisions = []

    def click():
        dialog = app.activeModalWidget()
        if not dialog or dialog.objectName() != 'DeleteChoice':
            return
        ok = dialog.findChild(QDialogButtonBox).button(QDialogButtonBox.Ok)
        if not ok.isEnabled():
            return
        permanent = dialog.findChild(QRadioButton, 'PermanentChoice')
        decisions.append(permanent.isChecked())
        dialog.findChild(QCheckBox, 'RememberChoice').setChecked(True)
        ok.click()

    timer = QTimer(window)
    timer.timeout.connect(click)
    timer.start(30)
    QTest.keyClick(pane.table, Qt.Key_Delete)
    wait(app, lambda: not window.busy and not source.exists())
    assert decisions == [False]
    key = linux_trash.volume_key([source])
    assert window.settings.value(key) == 'trash'
    window.manage_trash()
    panel = window.trash_panel
    item = panel.tree.topLevelItem(0)
    assert item.text(0) == str(source) and item.text(1) and item.text(2) != '—'
    item.setSelected(True)
    panel.findChild(QPushButton, 'bin_restore').click()
    wait(app, lambda: not window.busy and source.exists() and not panel.rows)
    panel.close()
    window.activateWindow()
    wait(app, lambda: pane.proxy.rowCount() == 1)
    pane.table.setFocus()
    wait(app, pane.table.hasFocus)
    pane.table.selectRow(0)
    QTest.keyClick(pane.table, Qt.Key_Delete, Qt.ShiftModifier)
    timer.stop()
    wait(app, lambda: not window.busy and not source.exists())
    assert decisions == [False, True] and not window.engine.history
    assert window.settings.value(key) == 'trash'


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux desktop trash')
def test_linux_empty_only_displayed(window, app, tmp_path, monkeypatch):
    from PySide6.QtWidgets import QPushButton
    from opencommander import linux_trash, linux_trash_ui
    monkeypatch.setenv('XDG_DATA_HOME', str(tmp_path / 'data'))
    paths = [window.active.directory / name for name in ('one', 'two')]
    for path in paths:
        path.write_bytes(b'test')
    window.engine.trash(paths, desktop=True)
    control = linux_trash.data_trash() / 'files' / 'control'
    control.write_bytes(b'keep')
    window.manage_trash()
    panel = window.trash_panel
    monkeypatch.setattr(linux_trash_ui, 'confirm', lambda *args: False)
    button = panel.findChild(QPushButton, 'bin_empty')
    button.click()
    assert len(panel.rows) == 2
    monkeypatch.setattr(linux_trash_ui, 'confirm', lambda *args: True)
    button.click()
    wait(app, lambda: not window.busy and not panel.rows)
    assert list(control.parent.iterdir()) == [control]
    assert control.read_bytes() == b'keep'
    assert not list((control.parent.parent / 'info').iterdir())
    panel.close()


def test_pcloud_saved_tab_reopens_and_old_transfer_error_stays_in_queue(window, app, monkeypatch):
    import json
    from opencommander import online_ui, pcloud_batch_rename, ui
    from opencommander.filesystem import Entry

    state = window.state_dir
    original_left, original_right = (pane.directory for pane in window.panes)
    profile = {'id': 'oc_pcloudfixture', 'name': 'pCloud fixture', 'kind': 'pcloud', 'remote_directory': ''}
    root = online_ui.mount_path(state, profile['id'])
    child = root / 'Saved'
    mounted = set()
    mounts = []

    def remount(main, selected, cancel):
        assert selected['id'] == profile['id'] and not cancel.is_set()
        mounts.append(selected['id'])
        mounted.add(root)
        return root

    def list_rows(_main, _profile, directory, _cancel, **_kwargs):
        if directory == root:
            return [Entry('Saved', child, True)]
        if directory == child:
            return [Entry('Demo.txt', child / 'Demo.txt', False, 5)]
        return []

    monkeypatch.setattr(ui, 'remote_location', lambda path: root in mounted and Path(path).is_relative_to(root))
    monkeypatch.setattr(online_ui, 'mount_profile', remount)
    monkeypatch.setattr(online_ui, 'list_cloud', list_rows)
    monkeypatch.setattr(pcloud_batch_rename, 'thumbnail_revisions', lambda _app, _profile, _path, rows, _cancel: rows)
    window.settings.setValue('online_profiles', json.dumps([profile]))
    job = window.engine.transfers.create([original_left / 'Grüße.txt'], original_right, 'keep')
    job.update(status='blocked', error='Previous synthetic connection error')
    window.engine.transfers.save(job)
    restarted = MainWindow(state, original_left, original_right)
    try:
        restarted.show()
        restarted.open_online_profile(restarted.online_profiles[0], pane=restarted.panes[0], saved_path=child)
        wait(app, lambda: any(entry.name == 'Demo.txt' for entry in restarted.panes[0].model.entries))
        assert mounts == [profile['id']]
        assert restarted.panes[0].directory == child
        assert restarted.transfers.cards[job['id']].state == 'blocked'
        assert job['error'] not in restarted.status.text()
        assert not getattr(restarted, 'online_dialog', None)
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible())
