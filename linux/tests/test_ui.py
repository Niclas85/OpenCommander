import sys
import time
import os
from pathlib import Path

import pytest
from PySide6.QtCore import Qt, QUrl, QMimeData, QPoint, QPointF, QEvent
from PySide6.QtGui import QDropEvent
from PySide6.QtTest import QTest, QSignalSpy
from PySide6.QtWidgets import QApplication, QScrollArea

from opencommander.ui import MainWindow

if os.name == 'nt':
    # The Windows suite suppresses startup prompts when constructing windows.
    from opencommander.windows_shell import ask_default as native_ask_default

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


def watch_task_lifetime(monkeypatch, pool):
    from weakref import ref

    start = pool.start
    workers = []

    def track(task, *args, **kwargs):
        workers.extend((ref(task), ref(task.signals)))
        return start(task, *args, **kwargs)

    monkeypatch.setattr(pool, 'start', track)
    return workers


@pytest.fixture
def window(tmp_path, app):
    left, right = tmp_path / 'left', tmp_path / 'right'
    left.mkdir()
    right.mkdir()
    (left / 'Grüße.txt').write_text('Hello from OpenCommander')
    main = MainWindow(tmp_path / 'state', left, right)
    main.transfers.set_parallel_limit(1)  # Existing cases explicitly exercise serial queue behavior.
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


@pytest.mark.parametrize(('language', 'damaged', 'expected'), [
    ('en', ('transfers.sqlite3',), ('Transfer queue could not be read',)),
    ('de', ('history.json',), ('Verlauf konnte nicht gelesen werden',)),
    ('en', ('history.json', 'transfers.sqlite3'), ('History could not be read', 'Transfer queue could not be read')),
])
def test_startup_identifies_damaged_recovery_metadata(app, tmp_path, language, damaged, expected):
    from PySide6.QtCore import QSettings

    state = tmp_path / 'profile'
    left, right = tmp_path / 'left', tmp_path / 'right'
    for directory in (state, left, right):
        directory.mkdir()
    sample = left / 'test.txt'
    sample.write_bytes(b'original data')
    for name in damaged:
        (state / name).write_bytes(b'invalid test metadata')
    settings = QSettings(str(state / 'settings.ini'), QSettings.IniFormat)
    settings.setValue('language', language)
    settings.sync()
    main = MainWindow(state, left, right)
    try:
        main.show()
        wait(app, lambda: main.panes[0].proxy.rowCount() == 1)
        message = main.status.text()
        assert all(label in message for label in expected)
        assert ('Sicherung' if language == 'de' else 'backup') in message
        assert all((state / name).read_bytes() == b'invalid test metadata' for name in damaged)
        assert sample.read_bytes() == b'original data'
        assert not list(right.iterdir())
    finally:
        main.close()
        wait(app, lambda: not main.isVisible())
        main.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)


@pytest.mark.parametrize('choice', ['cancel', 'replace', 'keep'])
def test_remote_conflict_dialog_lists_name_and_respects_choice(window_without_integration_scan, app, monkeypatch, choice):
    import threading
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QMessageBox
    from opencommander import ui

    window = window_without_integration_scan
    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    destination = right.directory / source.name
    destination.write_bytes(b'previous target')
    actual_listing = ui.listing
    gui_thread = threading.get_ident()
    calls = []

    def listing(directory, *args, **kwargs):
        if directory == right.directory:
            calls.append(threading.get_ident())
        return actual_listing(directory, *args, **kwargs)

    monkeypatch.setattr(ui, 'listing', listing)
    monkeypatch.setattr(ui, 'remote_location', lambda path: path == right.directory)
    seen = []
    timer = QTimer(window)

    def choose():
        dialog = QApplication.activeModalWidget()
        if isinstance(dialog, QMessageBox):
            seen.append(dialog.informativeText())
            role = {'cancel': QMessageBox.RejectRole, 'replace': QMessageBox.DestructiveRole,
                    'keep': QMessageBox.AcceptRole}[choice]
            next(button for button in dialog.buttons() if dialog.buttonRole(button) == role).click()
            timer.stop()

    timer.timeout.connect(choose)
    timer.start(10)
    try:
        window.transfer(True, [source], right.directory)
        wait(app, lambda: seen and not window.tasks and not window.busy)
    finally:
        timer.stop()
    assert seen == [source.name] and calls and calls[0] != gui_thread
    if choice == 'cancel':
        assert source.exists() and destination.read_bytes() == b'previous target'
        assert not window.engine.history and not window.engine.transfers.jobs()
    elif choice == 'replace':
        assert not source.exists() and destination.read_bytes() == b'Hello from OpenCommander'
    else:
        assert not source.exists() and destination.read_bytes() == b'previous target'
        assert any(p.read_bytes() == b'Hello from OpenCommander' for p in right.directory.glob('*.txt'))


def test_repeating_copy_action_resumes_failed_job_instead_of_waiting_behind_itself(window, app, monkeypatch):
    import errno
    from opencommander.operations import FileEngine
    source,target=window.panes
    source.table.selectRow(0);window.activate(source)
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
    source.table.selectRow(0);window.actions['copy'].trigger()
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
    assert 'Wartet auf:' in waiting.details.text()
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


@pytest.mark.skipif(os.name != 'nt', reason='Windows direct Dropbox transport')
def test_saved_dropbox_copy_checks_original_selection_before_resuming(window, monkeypatch):
    from opencommander import cloud_trash
    from opencommander.operations import SafetyError

    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    profile = {'id': 'oc_syntheticDropbox', 'kind': 'dropbox'}
    selection = cloud_trash.Selection(source, source.name, profile, source.name,
                                      ('id:original', False, source.stat().st_size, '', None), 'test-binding')
    store = window.engine.transfers
    job = store.create([source], right.directory, 'keep',
                       dropbox_source_selections={str(source): cloud_trash.selection_record(selection)})
    job.update(status='paused', manual_pause=True)
    store.save(job)

    def reject_replacement(main, saved, cancel):
        assert main is window and saved == selection
        raise SafetyError('Cloud item or connection changed.')

    monkeypatch.setattr(cloud_trash, 'verify_read_selection', reject_replacement)
    with pytest.raises(SafetyError, match='Cloud item or connection changed'):
        window.run_copy_job(job['id'])

    blocked = store.get(job['id'])
    assert blocked['status'] == 'blocked'
    assert blocked['dropbox_source_selections'] == job['dropbox_source_selections']
    assert not list(right.directory.iterdir())
    assert not window.engine.history

    monkeypatch.setattr(cloud_trash, 'verify_read_selection', lambda main, saved, cancel: None)
    window.run_copy_job(job['id'])
    assert not store.jobs()
    assert (right.directory / source.name).read_bytes() == source.read_bytes()
    assert len(window.engine.history) == 1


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


@pytest.mark.parametrize('action', ['rename', 'trash'])
def test_file_action_uses_the_active_pane_selection(window, app, monkeypatch, action):
    from PySide6.QtWidgets import QInputDialog, QMessageBox

    def unexpected_dialog(*args, **kwargs):
        pytest.fail('Opened a dialog for a file selected in the inactive pane')

    monkeypatch.setattr(QInputDialog, 'getText', unexpected_dialog)
    monkeypatch.setattr(QMessageBox, 'question', unexpected_dialog)
    left, right = window.panes
    if os.name == 'nt':
        from PySide6.QtCore import QItemSelectionModel
        left.table.selectionModel().setCurrentIndex(left.proxy.index(0, 0),
            QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
    else:
        left.table.selectRow(0)
    selected = left.selected()
    assert len(selected) == 1
    original = selected[0].path.read_bytes()
    window.activate(right)
    assert right.selected() == []
    window.status.setText('Previous action')

    window.actions[action].trigger()

    assert window.status.text() == window.tr_key('no_selection')
    assert selected[0].path.read_bytes() == original
    assert not window.engine.history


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


@pytest.mark.parametrize('cut_again', [False, True])
def test_completed_cut_keeps_new_clipboard_selection_with_same_paths(window, app, monkeypatch, cut_again):
    left, right = window.panes
    window.activate(left)
    left.table.selectRow(0)
    window.copy_clipboard(True)
    completions = []
    monkeypatch.setattr(window, 'transfer', lambda move, paths, directory, after: completions.append(after))
    window.activate(right)
    window.paste_clipboard()

    window.activate(left)
    window.copy_clipboard(cut_again)
    new_urls = app.clipboard().mimeData().urls()
    assert new_urls
    (completed,) = completions
    completed(None)

    assert app.clipboard().mimeData() is not None
    assert app.clipboard().mimeData().urls() == new_urls


@pytest.mark.parametrize('address', ['https://example.invalid/test.txt', 'file:relative.txt'])
def test_paste_reports_unsupported_file_address_without_copy(window, app, address):
    pane, target = window.panes
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(pane.directory / 'Grüße.txt')), QUrl(address)])
    app.clipboard().setMimeData(mime)
    window.activate(target)
    window.paste_clipboard()
    assert 'unsupported file address' in window.status.text()
    assert not (target.directory / 'Grüße.txt').exists()
    assert not window.engine.transfers.jobs()


def test_drop_uses_selected_transfer_mode(window, app):
    left, right = window.panes
    window.mode.setCurrentIndex(1)
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(left.directory / 'Grüße.txt'))])
    event = QDropEvent(QPointF(20, 250), Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
    right.table.dropEvent(event)
    wait(app, lambda: not window.busy)
    assert event.isAccepted()
    assert event.dropAction() == Qt.CopyAction  # The engine already moved; sender must not delete again.
    assert (right.directory / 'Grüße.txt').exists()
    assert not (left.directory / 'Grüße.txt').exists()


@pytest.mark.parametrize('view_name', ['table', 'tree'])
@pytest.mark.parametrize('address', ['https://example.test/file.txt', 'file:relative.txt', None])
def test_reject_unsupported_drag_without_acknowledging_transfer(window, app, monkeypatch, view_name, address):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QDragEnterEvent

    left, right = window.panes
    target = getattr(right, view_name)
    if view_name == 'tree':
        index = right.tree_model.index(str(right.directory))
        assert index.isValid()
        monkeypatch.setattr(target, 'indexAt', lambda point: index)
    source = left.directory / 'Grüße.txt'
    mime = QMimeData()
    if address is None:
        mime.setText('plain text')
        event = QDragEnterEvent(QPoint(10, 10), Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
        target.dragEnterEvent(event)
    else:
        mime.setUrls([QUrl.fromLocalFile(str(source)), QUrl(address)])
        event = QDropEvent(QPointF(20, 250), Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
        target.dropEvent(event)
    assert not event.isAccepted()
    assert 'kann nicht abgelegt' in window.status.text() or 'cannot be dropped' in window.status.text()
    assert source.is_file()
    assert not (right.directory / source.name).exists()
    assert not window.engine.transfers.jobs()


@pytest.mark.parametrize('kind', ['file', 'folder', 'multiple'])
@pytest.mark.parametrize('direction', ['import', 'export'])
def test_external_drag_payload_matrix(window, app, monkeypatch, kind, direction):
    from PySide6.QtCore import QPoint
    from opencommander import ui

    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    if kind == 'folder':
        source = left.directory / 'Ordner 日本語'
        source.mkdir()
        (source / 'Inhalt.txt').write_bytes(b'nested content')
    paths = [source]
    if kind == 'multiple':
        second = left.directory / '日本語.txt'
        second.write_bytes(b'second file')
        paths.append(second)
    if direction == 'import':
        mime = QMimeData()
        mime.setUrls([QUrl.fromLocalFile(str(path)) for path in paths])
        event = QDropEvent(QPointF(20, 250), Qt.CopyAction, mime, Qt.LeftButton, Qt.ControlModifier)
        right.table.dropEvent(event)
        wait(app, lambda: not window.busy)
        assert event.isAccepted()
        assert len(window.engine.history) == 1
        for path in paths:
            relative = path.relative_to(left.directory)
            if path.is_dir():
                relative /= 'Inhalt.txt'
            assert (right.directory / relative).read_bytes() == (left.directory / relative).read_bytes()
        window.actions['undo'].trigger()
        wait(app, lambda: not window.busy)
        assert all(path.exists() and not (right.directory / path.name).exists() for path in paths)
    else:
        from PySide6.QtCore import QItemSelectionModel
        left.refresh()
        wait(app, lambda: all(any(entry.path == path for entry in left.model.entries) for path in paths))
        selection = left.table.selectionModel()
        selection.clearSelection()
        for row in range(left.proxy.rowCount()):
            index = left.proxy.index(row, 0)
            if left.entry_at(index).path in paths:
                selection.select(index, QItemSelectionModel.Select | QItemSelectionModel.Rows)
        offered = []

        class DragReceiver:
            def __init__(self, parent): pass
            def setMimeData(self, mime): offered.extend(Path(url.toLocalFile()) for url in mime.urls())
            def setPixmap(self, pixmap): pass
            def setHotSpot(self, point): pass
            def setDragCursor(self, cursor, action): pass
            def exec(self, action):
                assert action == Qt.CopyAction
                return Qt.CopyAction
            def deleteLater(self): pass

        monkeypatch.setattr(ui, 'QDrag', DragReceiver)
        left.table.drag_position = left.table.mapToGlobal(QPoint(20, 20))
        left.table.startDrag(Qt.CopyAction)
        assert left.table.file_drag is not None
        left.table.file_drag.export_native()
        assert set(offered) == set(paths) and len(offered) == len(paths)
        assert all(path.exists() for path in paths) and not window.engine.history


@pytest.mark.skipif(os.name != 'nt', reason='Windows direct online trash')
@pytest.mark.parametrize('language,action,cancel_text', [
    ('de', 'In den Papierkorb legen', 'Abbrechen'), ('en', 'Move to trash', 'Cancel'),
])
@pytest.mark.parametrize('accept', [False, True])
def test_provider_trash_has_localized_confirmation_and_safe_default(window, app, monkeypatch,
                                                                  language, action, cancel_text, accept):
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QMessageBox
    from opencommander import cloud_trash

    entry = window.panes[0].model.entries[0]
    selection = object()
    window.language = language
    monkeypatch.setattr(cloud_trash, 'provider_for', lambda *_: 'iclouddrive')
    monkeypatch.setattr(cloud_trash, 'select', lambda *_: selection)
    visible = {}

    def dismiss():
        dialog = app.activeModalWidget()
        visible['title'] = dialog.windowTitle()
        visible['message'] = dialog.text()
        visible['default'] = dialog.defaultButton().text()
        visible['escape'] = dialog.escapeButton().text()
        visible['buttons'] = {button.text() for button in dialog.buttons()}
        if accept:
            next((button for button in dialog.buttons() if button.text() == action), dialog.defaultButton()).click()
        else:
            QTest.keyClick(dialog, Qt.Key_Escape)

    QTimer.singleShot(0, dismiss)
    result = window.confirm_removal([entry], window)
    assert visible['title'] == action and visible['buttons'] == {action, cancel_text}
    assert 'iCloud Drive' in visible['message'] and entry.name in visible['message']
    assert visible['default'] == visible['escape'] == cancel_text
    assert result == (([entry.path], [(selection, entry)]) if accept else None)


@pytest.mark.skipif(os.name != 'nt', reason='Windows direct online trash')
@pytest.mark.parametrize('language', ['de', 'en'])
def test_provider_trash_confirmation_keeps_full_names_available(window, app, monkeypatch, language):
    from PySide6.QtCore import QTimer
    from opencommander import cloud_trash
    from opencommander.filesystem import Entry

    names = ['QA ' + 'Long report & supporting notes ' * 3 + '.txt', 'Second.txt', 'Third.txt', 'Fourth.txt']
    directory = window.panes[0].directory
    entries = [Entry(name, directory / name, False) for name in names]
    window.language = language
    monkeypatch.setattr(cloud_trash, 'provider_for', lambda *_: 'onedrive')
    monkeypatch.setattr(cloud_trash, 'select', lambda *_: object())
    monkeypatch.setattr(cloud_trash, 'prepare_trash_confirmation', lambda _, items, __: items)
    observed = {}

    def inspect_dialog():
        dialog = app.activeModalWidget()
        observed['summary'] = dialog.text()
        observed['details'] = dialog.detailedText().splitlines()
        observed['format'] = dialog.textFormat()
        QTest.keyClick(dialog, Qt.Key_Escape)

    QTimer.singleShot(0, inspect_dialog)
    assert window.confirm_removal(entries, window) is None
    assert names[0] not in observed['summary'] and names[-1] not in observed['summary']
    assert observed['details'][1:] == names
    assert observed['format'] == Qt.PlainText


@pytest.mark.skipif(os.name != 'nt', reason='Windows direct online trash')
@pytest.mark.parametrize('provider', ['onedrive', 'dropbox'])
def test_provider_trash_confirmation_waits_for_version(window, app, monkeypatch, provider):
    from threading import Event

    from PySide6.QtCore import QTimer
    from opencommander import cloud_trash

    entry = window.panes[0].model.entries[0]
    window.language = 'en'
    entry_selection, prepared_selection = object(), object()
    release = Event()
    observed = {}
    monkeypatch.setattr(cloud_trash, 'provider_for', lambda *_: provider)
    monkeypatch.setattr(cloud_trash, 'select', lambda *_: entry_selection)

    def prepare(_, selections, cancel):
        assert selections == [(entry_selection, entry)] and not cancel.is_set()
        if not release.wait(10):
            raise AssertionError('Confirmation window did not inspect its pending state')
        return [(prepared_selection, entry)]

    monkeypatch.setattr(cloud_trash, 'prepare_trash_confirmation', prepare)

    def inspect_dialog():
        dialog = app.activeModalWidget()
        confirm = next(button for button in dialog.buttons() if button.text() == 'Move to trash')
        observed['disabled_during_check'] = not confirm.isEnabled()
        observed['status'] = dialog.informativeText()
        release.set()

        def accept_ready():
            if confirm.isEnabled():
                confirm.click()
            elif dialog.informativeText() != observed['status']:
                dialog.reject()
            else:
                QTimer.singleShot(25, accept_ready)

        QTimer.singleShot(0, accept_ready)

    QTimer.singleShot(0, inspect_dialog)
    result = window.confirm_removal([entry], window)
    assert observed['disabled_during_check'] and observed['status'] == window.tr_key('provider_trash_check')
    assert result == ([entry.path], [(prepared_selection, entry)])


def test_path_delete_is_text_editing_not_file_removal(window, app):
    pane = window.panes[0]
    pane.table.selectRow(0)
    window.activate(pane)
    window.actions['trash'].triggered.disconnect()
    spy = QSignalSpy(window.actions['trash'].triggered)
    pane.path_edit.setFocus()
    pane.path_edit.selectAll()
    QTest.keyClick(pane.path_edit, Qt.Key_Delete)
    app.processEvents()
    assert spy.count() == 0
    assert pane.path_edit.text() == ''
    assert (pane.directory / 'Grüße.txt').exists()


def test_name_sort_keeps_folders_first_and_preserves_qstring_order(window, app):
    from opencommander.filesystem import Entry
    pane = window.panes[0]
    entries = [
        Entry(name, pane.directory / name, directory)
        for name, directory in [('z', True), ('B', False), ('a', False),
                                ('A', True), (chr(0xE000), False), (chr(0x10000), False)]
    ]
    pane.model.replace(entries)
    for order, expected in [
        (Qt.AscendingOrder, ['A', 'z', 'a', 'B', chr(0x10000), chr(0xE000)]),
        (Qt.DescendingOrder, ['z', 'A', chr(0xE000), chr(0x10000), 'B', 'a']),
    ]:
        pane.table.sortByColumn(0, order)
        assert [pane.entry_at(pane.proxy.index(row, 0)).name for row in range(6)] == expected


def test_metadata_sort_keeps_folders_first_and_rebuilds_type_keys(window):
    from PySide6.QtCore import QPersistentModelIndex
    from opencommander.filesystem import Entry

    pane = window.panes[0]
    names = ['large.a', 'small.Z', 'middle.' + chr(0xE000), 'old.' + chr(0x10000)]
    entries = [Entry(name, pane.directory / name, False, size, modified)
               for name, size, modified in zip(names, (9, 1, 6, 4), (2., 4., 3., 1.))]
    folder = Entry('folder', pane.directory / 'folder', True)
    for refresh in (entries, list(reversed(entries))):
        pane.model.replace([folder, *refresh])
        for column, order in ((1, (1, 3, 2, 0)), (2, (1, 0, 3, 2)), (3, (3, 0, 2, 1))):
            for direction, sequence in ((Qt.AscendingOrder, order), (Qt.DescendingOrder, reversed(order))):
                pane.table.sortByColumn(column, direction)
                assert [pane.entry_at(pane.proxy.index(row, 0)).name for row in range(5)] == [
                    folder.name, *(names[index] for index in sequence)]

    pane.filter.setText('a')
    pane.table.selectRow(next(row for row in range(pane.proxy.rowCount())
                              if pane.proxy.index(row, 0).data() == names[0]))
    selected = QPersistentModelIndex(pane.table.selectionModel().selectedRows()[0])
    pane.table.sortByColumn(1, Qt.AscendingOrder)
    assert selected.isValid() and selected.data() == names[0]
    assert [entry.name for entry in pane.selected()] == [names[0]]
    pane.filter.clear()
    assert [pane.proxy.index(row, 0).data() for row in range(5)] == [folder.name, names[1], names[3], names[2], names[0]]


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


def test_missing_folder_is_reported_not_shown_as_empty(window, app):
    pane = window.panes[0]
    missing = pane.directory / 'missing-folder-qa'
    pane.navigate(missing)
    wait(app, lambda: not pane.retry_loading.isHidden())
    if os.name == 'nt':
        assert pane.message.text() == ('Ordner nicht gefunden. Prüfe den Pfad.' if window.language == 'de'
                                       else 'Folder not found. Check the path.')
    else:
        assert missing.name in pane.message.text()
    assert Path(pane.path_edit.text()) == missing
    assert pane.proxy.rowCount() == 0
    assert pane.listed_location != pane.location()
    missing.mkdir()
    (missing / 'recovered.txt').write_text('available')
    pane.retry_loading.click()
    wait(app, lambda: pane.listed_location == pane.location() and pane.retry_loading.isHidden())
    assert [entry.name for entry in pane.model.entries] == ['recovered.txt']


@pytest.mark.skipif(os.name != 'nt', reason='Windows drive errors')
@pytest.mark.parametrize('code, language, message', [
    (1117, 'de', 'Laufwerk nicht lesbar. Prüfe die Verbindung und lade erneut.'),
    (1117, 'en', 'Cannot read the drive. Check its connection, then retry.'),
    (1005, 'en', 'Windows does not recognize this drive’s file system.'),
    (1005, 'de', 'Windows erkennt das Dateisystem dieses Laufwerks nicht.'),
])
def test_windows_drive_read_error_shows_localized_message_and_keeps_retry(window, app, monkeypatch, code,
                                                                         language, message):
    from opencommander import ui

    left, right = window.panes
    window.language = language
    original = ui.listing
    failed = True

    def listing(directory, *args, **kwargs):
        if failed and directory == left.directory:
            raise OSError(0, 'fixture system message', str(directory), code)
        return original(directory, *args, **kwargs)

    monkeypatch.setattr(ui, 'listing', listing)
    left.refresh()
    wait(app, lambda: left.message.text() == message)
    assert not left.message.isHidden()
    assert f'WinError {code}' in left.message.toolTip()
    assert left.proxy.rowCount() == 0 and not left.retry_loading.isHidden()
    (right.directory / 'other-pane.txt').write_text('still available')
    right.refresh()
    wait(app, lambda: any(entry.name == 'other-pane.txt' for entry in right.model.entries))

    failed = False
    left.retry_loading.click()
    wait(app, lambda: left.retry_loading.isHidden() and left.proxy.rowCount() == 1)
    assert not left.message.toolTip() and left.message.isHidden()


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
    window.actions['copy'].trigger()
    wait(app, lambda: not window.busy)
    assert (right.directory / 'folder' / 'note.txt').read_text() == 'inside archive'


@pytest.mark.parametrize('use_keyboard', [False, True])
def test_text_preview(window, app, use_keyboard):
    from PySide6.QtWidgets import QPlainTextEdit
    left = window.panes[0]
    window.activate(left)
    left.table.selectRow(0)
    if use_keyboard:
        window.activateWindow()
        left.table.setFocus()
        app.processEvents()
        QTest.keyClick(left.table, Qt.Key_Y, Qt.ControlModifier)
    else:
        window.actions['preview'].trigger()
    wait(app, lambda: hasattr(window, 'preview_dialog'))
    area = window.preview_dialog.findChild(QPlainTextEdit)
    wait(app, lambda: area.toPlainText() == 'Hello from OpenCommander')
    window.preview_dialog.close()


def test_text_preview_long_line_stays_intact_without_wrapping(window, app):
    from PySide6.QtWidgets import QPlainTextEdit
    path = window.panes[0].directory / 'long-line.txt'
    prefix = 'x' * (2 * 1024**2)
    path.write_text(prefix + 'outside preview', encoding='utf-8')

    window.show_preview(path)
    area = window.preview_dialog.findChild(QPlainTextEdit)
    expected = prefix + '\n\n' + window.tr_key('preview_large')
    wait(app, lambda: area.toPlainText() == expected)
    assert area.lineWrapMode() == QPlainTextEdit.NoWrap
    window.preview_dialog.close()


def test_connections_open_mount_and_busy_eject(window_without_integration_scan, app, monkeypatch, tmp_path):
    from weakref import ref
    from opencommander import integrations, ui
    from opencommander.connections_ui import ConnectionsDialog
    window = window_without_integration_scan
    mount = tmp_path / 'Google Drive'
    mount.mkdir()
    records = [dict(id='cloud://test', name='Google Drive', kind='Cloud', path=str(mount),
                    mounted=True, eject=False, unmount=True),
               dict(id='usb-test', name='USB', kind='USB', path=None,
                    mounted=False, eject=False, unmount=False)]
    calls = []
    def invoke(action='list', identifier=''):
        calls.append((action, identifier))
        return records
    monkeypatch.setattr(integrations, 'invoke', invoke)
    make_task = ui.Task
    workers = []

    def track_task(callback):
        task = make_task(callback)
        if callback is invoke or callback.__module__ == ConnectionsDialog.__module__:
            workers.extend((ref(task), ref(task.signals)))
        return task

    monkeypatch.setattr(ui, 'Task', track_task)
    dialog = ConnectionsDialog(window)
    wait(app, lambda: not dialog.pending)
    assert dialog.items.count() == 2
    dialog.items.setCurrentRow(0)
    dialog.open_selected()
    assert window.active.directory == mount
    window.busy = True
    dialog.disconnect()
    assert not any(action == 'unmount' for action, _ in calls)
    window.busy = False
    dialog.items.setCurrentRow(1)
    dialog.open_selected()
    wait(app, lambda: not dialog.pending)
    assert ('mount', 'usb-test') in calls
    opened = []
    monkeypatch.setattr(window, 'connection_opened', opened.append)
    dialog.address.setText('smb://nas/share')
    dialog.connect_network()
    wait(app, lambda: not dialog.pending)
    assert ('connect', 'smb://nas/share') in calls
    if os.name == 'nt':
        assert opened == [Path(r'\\nas\share')]
    dialog.close()
    assert len(workers) == 6
    wait(app, lambda: all(worker() is None for worker in workers), timeout=2)


@pytest.mark.skipif(os.name != 'nt', reason='Windows drive presentation')
def test_windows_connections_refresh_preserves_action_status(window_without_integration_scan, app, monkeypatch):
    window = window_without_integration_scan
    from opencommander import integrations
    from opencommander.connections_ui import ConnectionsDialog

    rows = [dict(id=kind, path=path, name=kind, kind=kind, mounted=True, eject=False, unmount=False)
            for kind, path in [('Drive', 'X:/'), ('DVD', 'Y:/'), ('Network', 'Z:/')]]
    monkeypatch.setattr(integrations, 'invoke', lambda *args: rows)
    window.change_language('de')
    dialog = ConnectionsDialog(window)
    dialog.timer.stop()
    wait(app, lambda: not dialog.pending)
    try:
        assert '[Laufwerk]' in dialog.items.item(0).text()
        assert '[Netzwerk · Verbunden]' in dialog.items.item(2).text()
        icons = [dialog.items.item(index).icon().pixmap(24, 24).toImage() for index in range(3)]
        assert all(not icon.isNull() for icon in icons)
        assert icons[0] != icons[1] and icons[0] != icons[2]
        assert 'nas/Share' in dialog.address.placeholderText()
        dialog.items.setCurrentRow(1)
        dialog.status.setText('Ein offener Auftrag verwendet diesen Datenträger.')
        dialog.timer.timeout.emit()
        assert not dialog.progress.isVisible()
        wait(app, lambda: not dialog.pending)
        assert dialog.selected()['id'] == 'DVD'
        assert dialog.status.text() == 'Ein offener Auftrag verwendet diesen Datenträger.'
        dialog.refresh()
        wait(app, lambda: not dialog.pending)
        assert not dialog.status.text()
    finally:
        dialog.close()


def test_connections_refresh_discards_older_background_mount_list(window, app, monkeypatch, tmp_path):
    from threading import Event
    from opencommander import external_cloud, integrations, ui
    from opencommander.connections_ui import ConnectionsDialog

    window.integration_timer.stop()
    wait(app, lambda: not window.integration_scanning)
    started, release = Event(), Event()
    disconnected = Event()
    mount = tmp_path / 'Mounted share'
    mount.mkdir()
    record = dict(id='smb://nas.example.org/Public', name='QA share', path=str(mount),
                  mounted=True, kind='Network', eject=False, unmount=True)

    def invoke(*args, **kwargs):
        if disconnected.is_set():
            return []
        if not started.is_set():
            started.set()
            if not release.wait(10):
                raise TimeoutError('Test did not release the earlier scan')
            return []
        return [record]

    monkeypatch.setattr(integrations, 'invoke', invoke)
    monkeypatch.setattr(external_cloud, 'discover', lambda: [])
    monkeypatch.setattr(ui, 'cloud_locations', lambda **kwargs: [])
    dialog = None
    try:
        window.scan_integrations()
        wait(app, started.is_set)
        dialog = ConnectionsDialog(window)
        dialog.timer.stop()
        wait(app, lambda: not dialog.pending)
        assert dialog.items.count() == 1
        assert window.integration_locations == [record]
        release.set()
        wait(app, lambda: not window.integration_scanning)
        assert window.integration_locations == [record]
        assert any(button.text() == 'QA share' for button in window.place_buttons)

        disconnected.set()
        window.scan_integrations()
        wait(app, lambda: not window.integration_scanning)
        assert not window.integration_locations
        assert all(button.text() != 'QA share' for button in window.place_buttons)
    finally:
        release.set()
        if dialog is not None:
            dialog.close()


def test_connections_disconnect_failure_clears_busy(window_without_integration_scan, app, monkeypatch, tmp_path):
    window = window_without_integration_scan
    from opencommander import integrations
    from opencommander.connections_ui import ConnectionsDialog
    from PySide6.QtWidgets import QMessageBox
    mount = tmp_path / 'USB'
    mount.mkdir()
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
    dialog.items.setCurrentRow(0)
    window.active.navigate(mount)
    dialog.disconnect()
    wait(app, lambda: not dialog.pending)
    assert not window.busy
    assert 'Device busy' in dialog.status.text()
    expected = mount if os.name == 'nt' else Path.home()
    assert window.active.directory == expected
    dialog.close()


@pytest.mark.skipif(os.name != 'nt', reason='Windows safe eject')
def test_windows_eject_keeps_a_paused_transfer_source_attached(window, monkeypatch, tmp_path):
    from opencommander import integrations
    from PySide6.QtWidgets import QMessageBox

    media = tmp_path / 'media'
    media.mkdir()
    source = media / 'source.txt'
    source.write_text('unfinished transfer data', encoding='utf-8')
    job = window.engine.transfers.create([source], window.panes[1].directory, 'keep', [])
    card = window.transfers.add(job)
    card.state = 'paused'
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)

    def unexpected_eject(*args):
        pytest.fail('A reserved drive must not reach the eject helper')

    monkeypatch.setattr(integrations, 'invoke', unexpected_eject)
    window.change_language('en')
    window.disconnect_windows_place(dict(id=str(media), path=str(media), name='test medium', eject=True))
    assert window.status.text() == 'An unfinished transfer uses this drive.'
    assert card.state == 'paused'
    assert source.read_text(encoding='utf-8') == 'unfinished transfer data'


@pytest.mark.skipif(os.name != 'nt', reason='Windows UNC namespace')
def test_connections_disconnect_resets_extended_unc_pane_but_not_sibling(window, app, monkeypatch):
    from opencommander import integrations
    from opencommander.connections_ui import ConnectionsDialog
    from PySide6.QtWidgets import QMessageBox

    record = dict(id='qa-share', name='QA SMB', kind='Network',
                  path=r'\\fixture\share\Folder', mounted=True, eject=False, unmount=True)
    detached = []

    def invoke(action='list', identifier='', cancel=None):
        if action == 'disconnect-network':
            detached.append(identifier)
            if len(detached) == 1:
                raise RuntimeError('Files on the share are still open. Close them and try again.')
            return []
        return [record]

    monkeypatch.setattr(integrations, 'invoke', invoke)
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)
    dialog = ConnectionsDialog(window)
    dialog.timer.stop()
    wait(app, lambda: not dialog.pending)
    left, right = window.panes
    left.directory = Path(r'\\?\UNC\fixture\share\Folder\Nested')
    right.directory = Path(r'\\?\UNC\fixture\share\Folder-neighbor')
    previous = left.navigation[0][0]
    calls = []
    monkeypatch.setattr(left, 'navigate', lambda path: calls.append(('left', path)))
    monkeypatch.setattr(right, 'navigate', lambda path: calls.append(('right', path)))
    dialog.items.setCurrentRow(0)
    dialog.disconnect()
    wait(app, lambda: not dialog.pending)
    assert not calls and 'still open' in dialog.status.text()
    assert not window.busy
    dialog.disconnect()
    wait(app, lambda: not dialog.pending)
    assert calls == [('left', previous)]
    assert detached == [dict(id='qa-share', remote=record['path'])] * 2
    assert not window.busy and not window.integration_locations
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


def stub_windows_folder_association(monkeypatch):
    from contextlib import nullcontext
    import winreg

    shell = r'Software\Classes\Directory\shell'
    settings = {(shell, ''): 'explore'}
    writes = []

    def create(hive, path):
        assert hive == winreg.HKEY_CURRENT_USER
        return nullcontext(path)

    def query(key, name):
        try:
            return settings[key, name], winreg.REG_SZ
        except KeyError:
            raise FileNotFoundError from None

    def write(key, name, reserved, kind, value):
        assert reserved == 0 and kind == winreg.REG_SZ
        settings[key, name] = value
        writes.append((key, name, value))

    monkeypatch.setattr(winreg, 'CreateKey', create)
    monkeypatch.setattr(winreg, 'QueryValueEx', query)
    monkeypatch.setattr(winreg, 'SetValueEx', write)
    def delete(key, name):
        try:
            settings.pop((key, name))
        except KeyError:
            raise FileNotFoundError from None

    monkeypatch.setattr(winreg, 'DeleteValue', delete)
    from opencommander import windows_shell
    monkeypatch.setattr(windows_shell, 'notify_folder_association', lambda: None)
    monkeypatch.setattr(windows_shell, 'association_string',
                        lambda field, kind: settings.get((shell + r'\OpenCommander\command', '')) if field == 1 else None)
    return settings, writes


@pytest.mark.parametrize('accept', [False, True])
@pytest.mark.parametrize('language, labels', [('de', ('&Ja', '&Nein')), ('en', ('&Yes', '&No'))])
def test_default_manager_prompt_once(window, monkeypatch, tmp_path, accept, language, labels):
    from opencommander import desktop
    from PySide6.QtWidgets import QMessageBox
    from types import SimpleNamespace
    questions, calls = [], []
    def question(*args):
        questions.append(args)
        return QMessageBox.Yes if accept else QMessageBox.No
    monkeypatch.setattr(QMessageBox, 'question', question)
    window.language = language
    if os.name == 'nt':
        def choose(prompt):
            yes, no = prompt.button(QMessageBox.Yes), prompt.button(QMessageBox.No)
            assert (yes.text(), no.text()) == labels
            assert prompt.defaultButton() == no
            assert prompt.escapeButton() == no
            return question(prompt)
        monkeypatch.setattr(QMessageBox, 'exec', choose)
        settings, writes = stub_windows_folder_association(monkeypatch)
        native_ask_default(window)
        native_ask_default(window)
        assert len(questions) == 1
        assert window.settings.value('windows_default_prompted', False, type=bool)
        if accept:
            assert settings[r'Software\Classes\Directory\shell', ''] == 'OpenCommander'
            assert settings[r'Software\OpenCommander', 'PreviousDirectoryVerb'] == 'explore'
            created = [value for key, name, value in writes if key.endswith(r'\command')]
            assert len(created) == 2 and all(value.endswith(' "%1"') for value in created)
        else:
            assert not writes
        return
    applications = tmp_path / 'applications'
    applications.mkdir()
    (applications / 'opencommander.desktop').write_text('[Desktop Entry]\n')
    monkeypatch.setenv('XDG_DATA_HOME', str(tmp_path))
    def run(command, **kwargs):
        calls.append(command)
        return SimpleNamespace(stdout='opencommander.desktop\n')
    monkeypatch.setattr(desktop.subprocess, 'run', run)
    desktop.ask_default(window)
    desktop.ask_default(window)
    assert len(questions) == 1
    assert len(calls) == (2 if accept else 0)
    if accept:
        assert calls[0] == ['xdg-mime', 'default', 'opencommander.desktop', 'inode/directory']
        assert calls[1][:2] == ['/usr/bin/python3', '-c']
        assert 'Gio.AppInfo.get_default_for_type' in calls[1][2]


@pytest.mark.skipif(os.name != 'nt', reason='Native Windows association confirmation')
@pytest.mark.parametrize('previous', ['explore', None])
def test_windows_default_manager_keeps_existing_verb_when_effective_command_differs(window, monkeypatch, previous):
    from opencommander import windows_shell
    from PySide6.QtWidgets import QMessageBox
    shell = r'Software\Classes\Directory\shell'
    settings, _ = stub_windows_folder_association(monkeypatch)
    if previous is None:
        settings.pop((shell, ''))
    messages = []
    monkeypatch.setattr(QMessageBox, 'exec', lambda prompt: QMessageBox.Yes)
    monkeypatch.setattr(QMessageBox, 'warning', lambda *args: messages.append(args[-1]))
    monkeypatch.setattr(windows_shell, 'association_string',
                        lambda field, kind: 'explorer.exe "%1"' if field == 1 else None)
    native_ask_default(window)
    assert settings.get((shell, '')) == previous
    assert len(messages) == 1 and 'nicht' in messages[0]
    assert not window.settings.value('windows_default_prompted', False, type=bool)


def test_default_manager_failure_can_retry(window, monkeypatch):
    from opencommander import desktop
    from PySide6.QtWidgets import QMessageBox
    import subprocess
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)
    warnings = []
    monkeypatch.setattr(QMessageBox, 'warning', lambda *args: warnings.append(args))
    if os.name == 'nt':
        import winreg

        monkeypatch.setattr(QMessageBox, 'exec', lambda prompt: QMessageBox.Yes)

        def refused(*args):
            raise PermissionError('fixture registry access denied')

        settings, writes = stub_windows_folder_association(monkeypatch)
        with monkeypatch.context() as denied:
            denied.setattr(winreg, 'CreateKey', refused)
            native_ask_default(window)
        assert len(warnings) == 1 and 'fixture registry access denied' in warnings[0][-1]
        assert not window.settings.value('windows_default_prompted', False, type=bool)
        assert not writes
        native_ask_default(window)
        assert settings[r'Software\Classes\Directory\shell', ''] == 'OpenCommander'
        assert window.settings.value('windows_default_prompted', False, type=bool)
        return
    def fail(*args, **kwargs):
        raise subprocess.CalledProcessError(1, 'xdg-mime')
    monkeypatch.setattr(desktop.subprocess, 'run', fail)
    desktop.ask_default(window)
    assert warnings
    assert not window.settings.value('default_manager_prompted', False, type=bool)


def test_media_navigation_thumbnails_and_toggle(window, app):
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
    key = window.thumbnails.key(entry)
    wait(app, lambda: key in window.thumbnails.cache)
    assert window.thumbnails.cache[key] is not None
    assert not isinstance(window.mode, QComboBox)
    QTest.mouseClick(window.mode.switch, Qt.LeftButton)
    assert window.mode.currentData() == 'move'
    window.activate(pane)
    window.open_entry(entry)
    viewer = window.preview_dialog
    wait(app, lambda: not viewer.current_image.isNull())
    assert viewer.current_image.pixelColor(0, 0).red() == 255
    viewer.activateWindow()
    viewer.setFocus()
    QTest.keyClick(viewer, Qt.Key_Right)
    wait(app, lambda: viewer.index == 1 and not viewer.current_image.isNull())
    assert viewer.current_image.pixelColor(0, 0).blue() == 255
    QTest.keyClick(viewer, Qt.Key_Left)
    wait(app, lambda: viewer.index == 0 and not viewer.current_image.isNull())
    viewer.close()


@pytest.mark.parametrize('remote', (False, True))
def test_thumbnail_releases_completed_worker(window_without_integration_scan, app, monkeypatch, remote):
    from weakref import ref
    from PySide6.QtCore import QSize
    from PySide6.QtGui import QColor, QImage
    from opencommander import media, ui
    from opencommander.filesystem import Entry

    window = window_without_integration_scan
    pane = window.panes[0]
    path = pane.directory / 'Thumbnail.png'
    original = QImage(96, 64, QImage.Format_RGB32)
    original.fill(QColor('gold'))
    assert original.save(str(path))
    entry = Entry(path.name, path, False, size=path.stat().st_size)
    calls = []
    refs = []
    make_task = ui.Task

    def track_task(callback):
        task = make_task(callback)
        if callback.__module__ == media.__name__:
            refs.extend((ref(task), ref(task.signals)))
        return task

    def read_remote(entry, size, cancel, report):
        assert size == QSize(96, 64) and not cancel.is_set()
        calls.append(entry.path)
        report(1, 2)
        return QImage(str(entry.path))

    monkeypatch.setattr(ui, 'Task', track_task)
    monkeypatch.setattr(media, 'online_image', read_remote)
    pane.remote = remote
    window.thumbnails.get(entry, pane.model, 0)
    key = window.thumbnails.key(entry)
    wait(app, lambda: key in window.thumbnails.cache)
    assert window.thumbnails.cache[key] is not None
    assert calls == ([path] if remote else [])
    assert len(refs) == 2
    wait(app, lambda: all(reference() is None for reference in refs), timeout=2)


@pytest.mark.skipif(os.name != 'nt', reason='Native Windows file-version metadata')
def test_windows_thumbnail_refreshes_when_only_file_version_changes(tmp_path, app, monkeypatch):
    from PySide6.QtCore import QSize
    from PySide6.QtGui import QColor, QImage

    directory = tmp_path / 'Files'
    directory.mkdir()
    source = directory / 'Photo.bmp'
    neighbor = directory / 'Neighbor.bmp'
    replacement = tmp_path / 'Replacement.bmp'

    def write_image(path, color):
        image = QImage(96, 64, QImage.Format_RGB32)
        image.fill(QColor(color))
        assert image.save(str(path))

    write_image(source, 'red')
    write_image(neighbor, 'magenta')
    original = source.stat()
    monkeypatch.setattr(MainWindow, 'scan_integrations', lambda self: None)
    main = MainWindow(tmp_path / 'state', directory, tmp_path)
    main.show()
    pane = main.panes[0]

    def thumbnail(path, color):
        entry = next(entry for entry in pane.model.entries if entry.path == path)
        index = pane.model.index(pane.model.entries.index(entry), 0)
        pane.model.data(index, Qt.DecorationRole)
        key = main.thumbnails.key(entry)
        wait(app, lambda: bool(main.thumbnails.cache.get(key)))
        icon = main.thumbnails.cache[key]
        assert icon.pixmap(QSize(64, 44)).toImage().pixelColor(32, 21).name() == QColor(color).name()
        return icon

    def refresh():
        previous = pane.model.entries
        pane.refresh()
        wait(app, lambda: pane.model.entries is not previous and pane.model.rowCount() == 2)

    try:
        wait(app, lambda: pane.model.rowCount() == 2)
        thumbnail(source, 'red')
        cached_neighbor = thumbnail(neighbor, 'magenta')

        write_image(replacement, 'blue')
        os.utime(replacement, ns=(original.st_atime_ns, original.st_mtime_ns))
        replacement.replace(source)
        replaced = source.stat()
        assert (replaced.st_size, replaced.st_mtime_ns) == (original.st_size, original.st_mtime_ns)
        refresh()
        thumbnail(source, 'blue')

        write_image(replacement, 'green')
        source.write_bytes(replacement.read_bytes())
        os.utime(source, ns=(original.st_atime_ns, original.st_mtime_ns))
        updated = source.stat()
        assert (updated.st_ino, updated.st_size, updated.st_mtime_ns) == (
            replaced.st_ino, replaced.st_size, replaced.st_mtime_ns)
        refresh()
        thumbnail(source, 'green')
        assert thumbnail(neighbor, 'magenta') is cached_neighbor
    finally:
        main.close()
        wait(app, lambda: not main.isVisible())


@pytest.mark.skipif(os.name != 'nt', reason='WinFsp folder mount discovery')
@pytest.mark.parametrize('present_at_start', [True, False])
def test_windows_external_mount_applies_thumbnail_limit(tmp_path, app, monkeypatch, present_at_start):
    from dataclasses import replace
    from PySide6.QtGui import QIcon
    from opencommander import provider_mounts, windows_mounts

    mount = tmp_path / 'webdav'
    local = tmp_path / 'local'
    mount.mkdir()
    local.mkdir()
    (mount / 'large.jpg').touch()
    args = ['rclone.exe', 'mount', 'fixture:', str(mount), '--drive-shared-with-me']
    running = [(None, args, 'fixture:', mount)]
    monkeypatch.setattr(provider_mounts, '_roots', set())
    monkeypatch.setattr(windows_mounts, '_known_roots', set())
    monkeypatch.setattr(windows_mounts, 'processes', lambda: running if present_at_start else [])
    monkeypatch.setattr(Path, 'is_mount', lambda path: path == mount)

    main = MainWindow(tmp_path / 'state', mount, local)
    try:
        pane = main.panes[0]
        assert pane.remote is present_at_start
        wait(app, lambda: pane.model.rowCount() == 1 and not main.integration_scanning)
        if not present_at_start:
            pane.filter.setText('large')
            monkeypatch.setattr(windows_mounts, 'processes', lambda: running)
            main.scan_integrations()
            wait(app, lambda: not main.integration_scanning and pane.loading_bar.isHidden())
            assert pane.filter.text() == 'large'
        assert pane.remote and not pane.watcher.directories()
        entry = replace(pane.model.entries[0], size=32 * 1024**2 + 1)
        key = main.thumbnails.key(entry)
        main.thumbnails.cache[key] = QIcon()
        assert main.thumbnails.get(entry, pane.model, 0) is None
        assert key not in main.thumbnails.pending
    finally:
        main.close()
        wait(app, lambda: not main.tasks and not main.isVisible())


@pytest.mark.skipif(os.name != 'nt', reason='Windows SMB thumbnail limits')
def test_windows_smb_thumbnail_keeps_one_slot_and_leaves_local_pool_free(window, app, monkeypatch):
    from threading import Event
    from PySide6.QtGui import QImage
    from opencommander import media
    from opencommander.filesystem import Entry

    window.integration_timer.stop()
    wait(app, lambda: not window.integration_scanning)
    left, right = window.panes
    left.remote = True
    share = r'\\server\share'
    first = Entry('First.png', left.directory / 'First.png', False, thumbnail_share=share)
    second = Entry('Second.png', left.directory / 'Second.png', False, thumbnail_share=share)
    online = Entry('Cloud.png', left.directory / 'Cloud.png', False)
    local = Entry('Local.png', right.directory / 'Local.png', False)
    first_release, cloud_release = Event(), Event()
    cancelled = Event()
    started = []

    def load_online(entry, size, cancel, report):
        started.append(entry.name)
        if entry is first:
            assert cancel.wait(10)
            cancelled.set()
            assert first_release.wait(10)
        elif entry is online:
            assert cloud_release.wait(10)
        return QImage(24, 24, QImage.Format_RGB32)

    monkeypatch.setattr(media, 'online_image', load_online)
    monkeypatch.setattr(media, 'thumbnail', lambda path, kind: QImage(24, 24, QImage.Format_RGB32))
    cache = window.thumbnails
    try:
        cache.get(first, left.model, 0)
        wait(app, lambda: started == ['First.png'])
        cache.get(second, left.model, 0)
        assert cache.key(second) not in cache.pending
        cache.get(online, left.model, 0)
        wait(app, lambda: started == ['First.png', 'Cloud.png'])
        cache.get(local, right.model, 0)
        wait(app, lambda: cache.key(local) in cache.cache)
        assert len(cache.remote_jobs) == 2

        cloud_release.set()
        wait(app, lambda: cache.key(online) in cache.cache)
        cache.cancel_remote(left)
        wait(app, cancelled.is_set)
        cache.get(second, left.model, 0)
        assert cache.key(second) not in cache.pending
        first_release.set()
        wait(app, lambda: not cache.remote_jobs)
        assert cache.key(first) not in cache.cache
        cache.get(second, left.model, 0)
        wait(app, lambda: cache.key(second) in cache.cache)
        assert started == ['First.png', 'Cloud.png', 'Second.png']
    finally:
        first_release.set()
        cloud_release.set()
        wait(app, lambda: not cache.remote_jobs)


@pytest.mark.skipif(os.name != 'nt', reason='Windows remote thumbnail scheduling')
@pytest.mark.parametrize('trigger', ['scroll', 'filter'])
def test_windows_view_change_cancels_hidden_remote_thumbnails(window, app, monkeypatch, trigger):
    from threading import Event
    from PySide6.QtGui import QImage
    from opencommander import media
    from opencommander.filesystem import Entry

    window.integration_timer.stop()
    wait(app, lambda: not window.integration_scanning)
    pane = window.panes[0]
    pane.remote = True
    share = r'\\server\share'
    first = Entry('00.png', pane.directory / '00.png', False, thumbnail_share=share)
    last = Entry('99.png', pane.directory / '99.png', False, thumbnail_share=share)
    fillers = [Entry(f'{i:02}.txt', pane.directory / f'{i:02}.txt', False)
               for i in range(1, 30)]
    started, cancelled, release = Event(), Event(), Event()

    def load(entry, size, cancel, report):
        if entry is first:
            started.set()
            if cancel.wait(10):
                cancelled.set()
            assert release.wait(10)
        return QImage(24, 24, QImage.Format_RGB32)

    monkeypatch.setattr(media, 'online_image', load)
    try:
        pane.model.replace([first, *fillers, last])
        cache = window.thumbnails
        wait(app, started.is_set)
        first_key = cache.key(first)
        last_key = cache.key(last)
        assert pane.table.verticalScrollBar().maximum() > 0
        assert not cache.remote_jobs[first_key][1].is_set()
        if trigger == 'scroll':
            pane.table.scrollToBottom()
        else:
            pane.filter.setText('.png')
            app.processEvents()
            assert pane.table.verticalScrollBar().value() == 0
            assert not cache.remote_jobs[first_key][1].is_set()
            pane.filter.setText(last.name)
            assert pane.table.verticalScrollBar().value() == 0
        wait(app, cancelled.is_set, timeout=2)
        assert first_key in cache.remote_jobs
        assert last_key not in cache.remote_jobs
        release.set()
        wait(app, lambda: cache.cache.get(last_key) is not None)
        assert first_key not in cache.cache
    finally:
        release.set()
        window.thumbnails.cancel_remote(pane)
        wait(app, lambda: not window.thumbnails.remote_jobs)


def test_audio_opens_in_media_viewer_and_stops_on_close(window, app):
    import wave
    from opencommander.filesystem import Entry
    from PySide6.QtMultimedia import QMediaPlayer
    path = window.panes[0].directory / 'tone.wav'
    with wave.open(str(path), 'wb') as output:
        output.setnchannels(1)
        output.setsampwidth(2)
        output.setframerate(8000)
        output.writeframes(b'\x00\x00' * 8000)
    window.open_entry(Entry(path.name, path, False))
    viewer = window.preview_dialog
    wait(app, lambda: Path(viewer.player.source().toLocalFile()) == path)
    assert viewer.play.isEnabled()
    wait(app, lambda: viewer.player.duration() > 0)
    viewer.shutdown()
    assert viewer.player.playbackState() == QMediaPlayer.StoppedState
    assert viewer.player.source().isEmpty()
    viewer.close()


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


def begin_file_drag(window, app):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QMouseEvent
    left = window.panes[0]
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
    elif target_kind == 'area':
        point = right.table.viewport().mapToGlobal(QPoint(20, 150))
    before = len(window.engine.transfers.jobs())
    history_before = len(window.engine.history)
    viewport, drag = begin_file_drag(window, app)
    if target_kind == 'folder':
        target_viewport = right.table.viewport()

        def folder_rectangle():
            index = right.proxy.index(0, 0)
            return right.table.visualRect(index).intersected(target_viewport.rect())

        def folder_is_visible():
            rect = folder_rectangle()
            if rect.isEmpty():
                return False
            entry = right.entry_at(right.table.indexAt(rect.center()))
            return entry is not None and entry.path == destination

        # Focus and layout events from starting the drag can move the rendered row.
        wait(app, folder_is_visible)
        point = target_viewport.mapToGlobal(folder_rectangle().center())
    if os.name == 'nt' and target_kind != 'area':
        move_file_drag(viewport, point, app)
        assert drag.target[3] == right.directory
        if target_kind == 'folder':
            # The first preview pumps pending layout events. Reacquire the
            # visible row rather than sending Shift to obsolete screen pixels.
            wait(app, folder_is_visible)
            point = target_viewport.mapToGlobal(folder_rectangle().center())
    modifiers = Qt.ShiftModifier if os.name == 'nt' and target_kind != 'area' else Qt.NoModifier
    move_file_drag(viewport, point, app, modifiers)
    assert drag.ghost.isVisible() and drag.marker.isVisible()
    assert drag.target[3] == destination
    assert not (destination / 'Grüße.txt').exists()
    assert (left.directory / 'Grüße.txt').exists()
    assert len(window.engine.transfers.jobs()) == before  # Holding never creates a copy.
    offset = drag.root.mapFromGlobal(point) + QPoint(14, 14)
    assert drag.ghost.pos() == QPoint(max(0, min(offset.x(), drag.root.width() - drag.ghost.width())),
                                      max(0, min(offset.y(), drag.root.height() - drag.ghost.height())))
    assert drag.root.rect().contains(drag.ghost.geometry())
    QTest.mouseRelease(viewport, Qt.LeftButton, modifiers, pos=viewport.mapFromGlobal(point))
    wait(app, lambda: not window.busy)
    assert drag.finished and left.table.file_drag is None
    from PySide6.QtWidgets import QLabel
    previews = window.findChildren(QLabel, 'fileDragPreview')
    assert all(not preview.isVisible() for preview in previews)
    # Cleanup hides the preview synchronously and deletes it on the next event turn.
    app.sendPostedEvents(None, QEvent.DeferredDelete)
    assert not window.findChildren(QLabel, 'fileDragPreview')
    assert (destination / 'Grüße.txt').read_text() == 'Hello from OpenCommander'
    assert (left.directory / 'Grüße.txt').exists() == (not move)
    assert len(window.engine.history) == history_before + 1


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


@pytest.mark.parametrize('move', [False, True])
def test_drag_does_not_fall_back_to_parent_when_highlighted_folder_disappears(window, app, move):
    left, right = window.panes
    folder = right.directory / 'Destination'
    folder.mkdir()
    window.language = 'en'
    window.mode.setCurrentIndex(int(move))
    window.resize(1350, 850)
    right.refresh()
    wait(app, lambda: right.proxy.rowCount() == 1)

    viewport, drag = begin_file_drag(window, app)
    target_viewport = right.table.viewport()
    rect = right.table.visualRect(right.proxy.index(0, 0)).intersected(target_viewport.rect())
    assert not rect.isEmpty()
    point = target_viewport.mapToGlobal(rect.center())
    modifiers = Qt.ShiftModifier if os.name == 'nt' else Qt.NoModifier
    move_file_drag(viewport, point, app, modifiers)
    assert drag.target and drag.target[3] == folder and drag.marker.isVisible()

    folder.rename(right.directory.with_name('Removed destination'))
    right.refresh()
    wait(app, lambda: right.proxy.rowCount() == 0)
    # The refresh can resize the native viewport. Release inside the current empty
    # table without sending another hover event that would replace the old target.
    if drag.target_at(point) is None:
        visible = drag.clipped_viewport(target_viewport)
        assert not visible.isEmpty()
        point = target_viewport.mapToGlobal(visible.center())
    assert drag.target_at(point)[3] == right.directory
    QTest.mouseRelease(viewport, Qt.LeftButton, modifiers, pos=viewport.mapFromGlobal(point))

    assert drag.finished and not window.engine.transfers.jobs() and not window.engine.history
    assert window.status.text() == 'Drop target changed. Drag the selection again.'
    assert not (right.directory / 'Grüße.txt').exists()
    assert (left.directory / 'Grüße.txt').read_text() == 'Hello from OpenCommander'


def test_native_export_reentry_defers_copy_until_native_drag_ends(window, app, monkeypatch):
    from opencommander import ui
    from PySide6.QtCore import QPoint
    before = len(window.engine.transfers.jobs())
    previous_status = window.status.text()
    captured = []
    class Drag:
        def __init__(self, source): pass
        def setMimeData(self, mime): self.mime = mime
        def setPixmap(self, pixmap): assert not pixmap.isNull()
        def setHotSpot(self, point): pass
        def setDragCursor(self, pixmap, action): assert not pixmap.isNull()
        def deleteLater(self): pass
        def exec(self, action):
            captured.extend(self.mime.urls())
            assert action == Qt.CopyAction
            if os.name == 'nt':
                assert window.status.text() == window.tr_key('windows_drag_handoff')
            else:
                assert window.status.text() == previous_status
            event = QDropEvent(QPointF(20, 150), action, self.mime, Qt.LeftButton, Qt.NoModifier)
            window.panes[1].table.dropEvent(event)
            assert event.isAccepted()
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
    assert window.status.text() != window.tr_key('windows_drag_handoff')
    assert (window.panes[1].directory / 'Grüße.txt').exists()
    assert (window.panes[0].directory / 'Grüße.txt').exists()


def archive_drag_fixture(window, app, *, nested_name='nested.txt'):
    import zipfile
    pane = window.panes[0]
    archive = pane.directory / 'fixture.zip'
    name = '  Datei-' + chr(0x65e5) + '.txt'
    with zipfile.ZipFile(archive, 'w') as stream:
        stream.writestr('parent/' + name, 'member bytes')
        stream.writestr('parent/folder.with.dot/' + nested_name, 'folder bytes')
        stream.writestr('outside.txt', 'unselected')
    pane.navigate(pane.directory, archive, 'parent/')
    wait(app, lambda: pane.proxy.rowCount() == 2 and pane.entry_at(pane.proxy.index(0, 0)).member)
    pane.table.selectAll()
    return pane, archive, name


@pytest.mark.parametrize('mode', ['keep', 'replace', None])
@pytest.mark.parametrize('swap', [False, True])
def test_archive_drag_checks_directory_and_supports_undo(window, app, monkeypatch, mode, swap):
    from PySide6.QtCore import QPoint
    pane, archive, name = archive_drag_fixture(window, app)
    target_pane = window.panes[1]
    target = target_pane.directory
    (target / name).write_text('original')
    previous = target.with_name('old-target')
    def choose(collisions):
        assert collisions == [name]
        if swap:
            target.rename(previous)
            target.mkdir()
            (target / 'sentinel').write_text('untouched')
        return mode
    monkeypatch.setattr(window, 'conflict_mode', choose)
    window.mode.setCurrentIndex(1)
    window.resize(1300, 800)
    app.processEvents()
    viewport, drag = begin_file_drag(window, app)
    assert len(drag.entries) == 2 and not drag.move_files
    point = target_pane.table.viewport().mapToGlobal(QPoint(20, 150))
    move_file_drag(viewport, point, app)
    drag.release(point)
    wait(app, lambda: not window.busy)
    assert archive.exists()
    if swap or not mode:
        assert not window.engine.history
        if swap:
            assert list(target.iterdir()) == [target / 'sentinel']
            assert (previous / name).read_text() == 'original'
            if mode:
                assert 'Zielordner' in window.status.text()
        else:
            assert (target / name).read_text() == 'original'
        return
    saved = target / (name if mode == 'replace' else name[:-4] + ' (2).txt')
    assert saved.read_text() == 'member bytes'
    assert (target / 'folder.with.dot/nested.txt').read_text() == 'folder bytes'
    assert not (target / 'outside.txt').exists()
    assert len(window.engine.history) == 1
    window.engine.undo()
    assert (target / name).read_text() == 'original'
    assert not (target / 'folder.with.dot').exists()


def test_archive_native_drag_stages_selection_and_cleans_up(window, app, monkeypatch):
    pane, archive, name = archive_drag_fixture(window, app)
    staged = []
    def receive(paths, preview, cursor, blocked_cursor, move, *, reenter, preserve_names, explorer_may_trim,
                virtual_export):
        assert not move and not explorer_may_trim and preserve_names == (os.name == 'nt') and virtual_export is None
        staged.extend(paths)
        assert {path.name for path in paths} == {name, 'folder.with.dot'}
        assert (paths[0].parent / name).read_text() == 'member bytes'
        assert (paths[0].parent / 'folder.with.dot/nested.txt').read_text() == 'folder bytes'
    monkeypatch.setattr(pane.table, 'export_drag', receive)
    pane.table.startDrag(Qt.CopyAction)
    pane.table.file_drag.export_native()
    assert archive.exists()
    assert staged and not any(path.exists() for path in staged)


def test_drag_tree_hover_expands_folder_without_copying(window, app):
    right = window.panes[1]
    folder = right.directory / 'Destination'
    (folder / 'Child').mkdir(parents=True)
    right.tree.setRootIndex(right.tree_model.index(str(right.directory)))
    index = right.tree_model.index(str(folder))
    right.tree.collapse(index); right.tree.scrollTo(index)
    wait(app, lambda: right.tree.visualRect(index).intersects(right.tree.viewport().rect()))
    viewport, drag = begin_file_drag(window, app)
    right.tree.collapse(index); right.tree.scrollTo(index)
    wait(app, lambda: right.tree.visualRect(index).intersects(right.tree.viewport().rect()))
    rect = right.tree.visualRect(index).intersected(right.tree.viewport().rect())
    point = right.tree.viewport().mapToGlobal(rect.center())
    modifiers = Qt.ShiftModifier if os.name == 'nt' else Qt.NoModifier
    move_file_drag(viewport, point, app, modifiers)
    assert drag.target and drag.target[3] == folder
    wait(app, lambda: right.tree.isExpanded(index))
    assert not window.engine.transfers.jobs()
    QTest.keyClick(viewport, Qt.Key_Escape)


@pytest.mark.skipif(os.name != 'nt', reason='Windows folder tree uses compact indentation')
def test_long_folder_name_keeps_drive_label_visible(window, app):
    pane = window.panes[0]
    folder = pane.directory.joinpath('a', 'b', 'c', 'd', 'e', 'f', 'g', ('Long Folder Name ' * 5).strip())
    folder.mkdir(parents=True)
    tree = pane.tree
    index = pane.tree_model.index(str(folder))
    drive = pane.tree_model.index(folder.anchor)
    tree.setFixedWidth(16 * (len(folder.parts) + 1) + 60)
    pane.navigate(folder)
    wait(app, lambda: tree.visualRect(index).isValid() and tree.horizontalScrollBar().maximum() > 0)
    tree.scrollTo(index)
    assert tree.visualRect(index).right() >= tree.viewport().width()
    assert 0 <= tree.visualRect(drive).left()
    assert 0 <= tree.visualRect(index).left() < tree.viewport().width()

    tree.setFixedWidth(tree.minimumSizeHint().width())
    app.processEvents()
    assert tree.indentation() == 12
    bar = tree.horizontalScrollBar()
    bar.setValue(0)
    label_start = tree.visualRect(index).left()
    visible_start = max(0, tree.viewport().width() - tree.fontMetrics().horizontalAdvance('MMMM'))
    tree.scrollTo(index)
    assert bar.value() == max(0, label_start - visible_start)
    assert 0 <= tree.visualRect(index).left() < tree.viewport().width()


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



@pytest.mark.parametrize('language', ['de', 'en'])
def test_provider_trash_history_opens_only_known_recovery_sites(window, app, monkeypatch, language):
    from PySide6.QtWidgets import QPushButton
    from opencommander import history_ui

    opened = []
    monkeypatch.setattr(history_ui.QDesktopServices, 'openUrl', lambda url: opened.append(url.toString()) or True)
    window.language = language
    foreign = 'https://example.invalid/history-is-not-a-link'

    def card(providers):
        operation = dict(label='provider_trash', id='qa-recovery', time=0, records=[
            dict(source=f'Fixture-{i}.txt', destination=provider, kind='provider_trash')
            for i, provider in enumerate(providers)])
        return history_ui.HistoryCard(window, operation)

    pcloud = card(['pCloud', 'pCloud', foreign])
    button = pcloud.findChild(QPushButton, 'providerRecovery')
    assert button.text() == ('Wiederherstellung öffnen' if language == 'de' else 'Open recovery')
    assert not pcloud.undo_button.isEnabled() and pcloud.undo_button.isHidden()
    button.click()
    assert opened == ['https://my.pcloud.com/#page=trash']

    mixed = card(['pCloud', 'iCloud Drive', 'Dropbox', 'Google Drive', 'OneDrive', 'pCloud'])
    menu = mixed.findChild(QPushButton, 'providerRecovery').menu()
    actions = {action.text(): action for action in menu.actions()}
    assert list(actions) == ['Google Drive', 'OneDrive', 'Dropbox', 'iCloud Drive', 'pCloud']
    for action in actions.values():
        action.trigger()
    assert opened[1:] == [
        'https://drive.google.com/drive/trash',
        'https://onedrive.live.com/recycle' if os.name == 'nt' else 'https://onedrive.live.com/',
        'https://www.dropbox.com/deleted_files',
        'https://www.icloud.com/iclouddrive/#/recently_deleted' if os.name == 'nt' else 'https://www.icloud.com/iclouddrive/',
        'https://my.pcloud.com/#page=trash']
    assert not card([foreign]).findChild(QPushButton, 'providerRecovery')


def test_history_details_thumbnail_and_individual_undo(window, app, monkeypatch):
    from weakref import ref
    from PySide6.QtGui import QImage, QColor
    from opencommander import history_ui, ui

    make_task = ui.Task
    worker_refs = []

    def track_task(callback):
        task = make_task(callback)
        if callback.__module__ == history_ui.__name__:
            worker_refs.extend((ref(task), ref(task.signals)))
        return task

    monkeypatch.setattr(ui, 'Task', track_task)
    left, right = window.panes
    image_path = left.directory / 'Photo.png'
    image = QImage(96, 64, QImage.Format_RGB32)
    image.fill(QColor('gold'))
    image.save(str(image_path))
    window.engine.transfer([image_path], right.directory)
    window.engine.transfer([left.directory / 'Grüße.txt'], right.directory)
    window.reload_history()
    window.history_dock.show()
    app.processEvents()
    assert window.history_list.count() == 2
    image_item = window.history_list.item(1)
    card = window.history_list.itemWidget(image_item)
    assert str(image_path) in card.details.toPlainText()
    assert str(right.directory / 'Photo.png') in card.details.toPlainText()
    window.history_list.scrollToItem(image_item)
    window.load_history_previews()
    wait(app, lambda: not card.thumbnail_label.pixmap().isNull())
    assert len(worker_refs) == 2
    wait(app, lambda: all(worker() is None for worker in worker_refs), timeout=2)
    QTest.mouseClick(card.undo_button, Qt.LeftButton)
    wait(app, lambda: not window.busy)
    assert not (right.directory / 'Photo.png').exists()
    assert image_path.exists()
    assert (right.directory / 'Grüße.txt').exists()
    assert window.history_list.count() == 1


def test_compact_history_reveals_focused_control_and_opens_selected_details(window, app):
    left, right = (pane.directory for pane in window.panes)
    first = left / 'Grüße.txt'
    second = left / 'Second.txt'
    second.write_text('Second operation', encoding='utf-8')
    for path in (first, second):
        window.engine.transfer([path], right)
    window.resize(1230, 750)
    window.history_dock.show()
    window.reload_history()
    window.resizeDocks([window.history_dock], [150], Qt.Vertical)
    view = window.history_list
    wait(app, lambda: bool(window.history_cards) and view.verticalScrollBar().maximum() > 0)
    view.setCurrentRow(1)
    view.scrollToItem(view.currentItem())
    window.load_history_previews()
    card = view.itemWidget(view.currentItem())
    assert card is not None
    button = card.info_button
    viewport = view.viewport()

    def button_visible():
        bounds = button.rect().translated(button.mapTo(viewport, QPoint()))
        return viewport.rect().contains(bounds)

    window.activateWindow()
    view.setFocus()
    wait(app, view.hasFocus)
    view.verticalScrollBar().setValue(0)
    assert not button_visible()
    button.setFocus(Qt.TabFocusReason)
    wait(app, button_visible)
    assert view.verticalScrollBar().value() > 0

    view.setFocus()
    QTest.keyClick(view, Qt.Key_Return)
    wait(app, lambda: getattr(card, 'info_dialog', None) and card.info_dialog.isVisible())
    from PySide6.QtWidgets import QTextEdit
    details = card.info_dialog.findChild(QTextEdit).toPlainText()
    assert str(first) in details and str(right / first.name) in details
    assert second.name not in details
    from shiboken6 import isValid
    card.info_dialog.close()
    app.sendPostedEvents(None, QEvent.DeferredDelete)
    assert not isValid(card.info_dialog)
    assert view.count() == 2 and all((right / path.name).is_file() for path in (first, second))


def test_floating_history_can_undo_and_dock_again(window, app):
    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    window.engine.transfer([source], right.directory)
    window.reload_history()
    dock = window.history_dock
    dock.show()
    dock.setFloating(True)
    wait(app, lambda: window.history_reattach_button.isVisible() and bool(window.history_cards))
    assert dock.isFloating()
    dock.activateWindow()
    window.history_list.setFocus()
    wait(app, lambda: dock.isActiveWindow())
    QTest.keyClick(window.history_list, Qt.Key_Z, Qt.ControlModifier)
    wait(app, lambda: not (right.directory / source.name).exists() and not window.busy)
    assert source.exists()
    QTest.mouseClick(window.history_reattach_button, Qt.LeftButton)
    assert not dock.isFloating() and dock.isVisible()
    assert not window.history_reattach_button.isVisible()


@pytest.mark.skipif(os.name != 'nt', reason='Windows history work-area change handling')
def test_floating_history_stays_reachable_when_work_area_shrinks(window, app, monkeypatch):
    from PySide6.QtCore import QRect
    from PySide6.QtGui import QScreen

    large_area = QRect(0, 0, 1800, 1040)
    small_area = QRect(0, 0, 800, 480)
    monkeypatch.setattr(QScreen, 'availableGeometry', lambda _: large_area)
    source = window.panes[0].directory / 'Grüße.txt'
    destination = window.panes[1].directory
    window.engine.transfer([source], destination)
    window.reload_history()
    dock = window.history_dock
    dock.show()
    dock.setFloating(True)
    dock.resize(760, 320)
    dock.move(750, 490)
    wait(app, lambda: dock.isFloating() and window.history_reattach_button.isVisible())
    assert not small_area.contains(dock.frameGeometry())

    monkeypatch.setattr(QScreen, 'availableGeometry', lambda _: small_area)
    dock.screen().availableGeometryChanged.emit(small_area)
    wait(app, lambda: small_area.contains(dock.frameGeometry()), timeout=3)
    button = window.history_reattach_button
    assert small_area.contains(button.mapToGlobal(button.rect().center()))
    dock.activateWindow()
    window.history_list.setFocus()
    wait(app, dock.isActiveWindow)
    QTest.keyClick(window.history_list, Qt.Key_Z, Qt.ControlModifier)
    wait(app, lambda: not (destination / source.name).exists() and not window.busy)
    assert source.is_file()
    QTest.mouseClick(button, Qt.LeftButton)
    assert not dock.isFloating() and dock.isVisible()


@pytest.mark.skipif(os.name != 'nt', reason='Windows compact main workspace')
def test_windows_short_work_area_keeps_docked_history_and_transfers_reachable(
        window_without_integration_scan, app, monkeypatch):
    from PySide6.QtCore import QRect
    from PySide6.QtGui import QScreen

    window = window_without_integration_scan
    left, right = (pane.directory for pane in window.panes)
    source = left / 'Grüße.txt'
    window.transfer(False, [source], right)
    wait(app, lambda: (right / source.name).is_file() and not window.busy and bool(window.engine.history))
    window.resize(1000, 710)
    dock = window.history_dock
    dock.show()
    dock.setFloating(True)
    wait(app, lambda: window.history_reattach_button.isVisible())
    window.show_transfers()
    assert window.transfers.body.isVisible()

    work_area = QRect(0, 0, 800, 480)
    monkeypatch.setattr(QScreen, 'availableGeometry', lambda _: work_area)
    window.screen().availableGeometryChanged.emit(work_area)
    wait(app, lambda: work_area.contains(window.frameGeometry()))
    QTest.mouseClick(window.history_reattach_button, Qt.LeftButton)
    wait(app, lambda: not dock.isFloating() and dock.isVisible())
    app.processEvents()
    assert work_area.contains(window.frameGeometry()), window.frameGeometry()
    assert window.transfers.body.isVisible()
    workspace = window.centralWidget()
    bar = workspace.verticalScrollBar()
    assert bar.maximum() > 0
    bar.setValue(bar.minimum())
    assert workspace.viewport().rect().contains(
        window.location_settings_button.mapTo(workspace.viewport(), window.location_settings_button.rect().center()))
    bar.setValue(bar.maximum())
    file_scroll = window.content_splitter.widget(0)
    assert file_scroll.minimumHeight() >= window.panes[0].table.verticalHeader().defaultSectionSize()
    assert workspace.viewport().rect().contains(
        window.transfers.status_filter.mapTo(workspace.viewport(), window.transfers.status_filter.rect().center()))
    QTest.mouseClick(window.transfers.parallel.button(4), Qt.LeftButton)
    assert window.transfers.parallel.checkedId() == 4
    window.dark = True
    window.apply_theme()
    app.processEvents()
    assert workspace.viewport().grab().toImage().pixelColor(2, 2).name() == '#171e2d'
    assert source.read_bytes() == (right / source.name).read_bytes()


@pytest.mark.skipif(os.name != 'nt', reason='Windows scrollable main workspace')
@pytest.mark.parametrize('wrapped_status', [False, True])
def test_windows_file_keyboard_navigation_reveals_the_current_row(window_without_integration_scan, app, wrapped_status):
    window = window_without_integration_scan
    pane = window.panes[0]
    (pane.directory / 'Zweite.txt').write_text('second file', encoding='utf-8')
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 2)
    window.resize(790, 480)
    if wrapped_status:
        pane.message.setText('Vorschaubilder werden nach dem Lesen des Online-Ordners geladen. ' * 4)
        pane.message.show()
    window.activateWindow()
    table = pane.table
    table.setFocus()
    table.setCurrentIndex(pane.proxy.index(0, 0))
    wait(app, table.hasFocus)
    scroll_areas = (window.content_splitter.widget(0), window.centralWidget())
    for area in scroll_areas:
        area.verticalScrollBar().setValue(0)
    app.processEvents()

    QTest.keyClick(table, Qt.Key_Down)
    assert table.currentIndex().row() == 1

    def current_row_is_visible():
        row = table.visualRect(table.currentIndex())
        return all(area.viewport().rect().contains(table.viewport().mapTo(area.viewport(), corner))
                   for area in (table, *scroll_areas) for corner in (row.topLeft(), row.bottomLeft()))

    # Nested scroll areas may still process layout events after the key event.
    wait(app, current_row_is_visible, timeout=2)


@pytest.mark.skipif(os.name != 'nt', reason='Windows compact file table')
def test_windows_compact_file_table_home_end_use_visible_rows(window_without_integration_scan, app):
    window = window_without_integration_scan
    pane = window.panes[0]
    for index in range(20):
        (pane.directory / f'File {index:02}.txt').touch()
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 21)
    window.resize(790, 535)
    table = pane.table
    table.setFocus()
    wait(app, lambda: table.hasFocus() and table.isColumnHidden(table.model().columnCount() - 1))
    table.setCurrentIndex(pane.proxy.index(0, 0))

    QTest.keyClick(table, Qt.Key_End, Qt.ShiftModifier)
    assert table.currentIndex().row() == 20
    assert len(table.selectionModel().selectedRows()) == 21
    wait(app, lambda: table.viewport().rect().contains(
        table.visualRect(table.currentIndex()).bottomLeft()), timeout=2)

    QTest.keyClick(table, Qt.Key_Home)
    assert table.currentIndex().row() == 0
    assert table.selectionModel().selectedRows() == [pane.proxy.index(0, 0)]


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
    app.sendPostedEvents(None, QEvent.DeferredDelete)
    assert not pane.table.findChildren(QMenu)
    assert pane.selected() == [clicked]
    monkeypatch.setattr(properties_ui, 'invoke', lambda *args:
                        dict(name=clicked.name, path=str(clicked.path), size=12345, directory=False))
    from weakref import ref
    start_background = window.start_background
    worker_refs = []

    def track_worker(task):
        worker_refs.extend((ref(task), ref(task.signals)))
        start_background(task)

    # Only observe work started by opening the dialog. Event processing below
    # can also start a drive scan or a file-pane refresh.
    with monkeypatch.context() as properties_call:
        properties_call.setattr(window, 'start_background', track_worker)
        window.info()
    wait(app, lambda: '12,345 Bytes' in window.properties_dialog.details.toPlainText())
    assert clicked.name in window.properties_dialog.details.toPlainText()
    window.properties_dialog.close()
    assert len(worker_refs) == 2
    wait(app, lambda: all(worker() is None for worker in worker_refs), timeout=2)


def test_compact_header_and_location_settings_fit_a_short_screen(tmp_path, app, monkeypatch):
    from PySide6.QtCore import QRect
    from PySide6.QtGui import QScreen

    work_area = QRect(0, 0, 683, 360)
    monkeypatch.setattr(QScreen, 'availableGeometry', lambda screen: work_area)
    window = MainWindow(tmp_path / 'state', tmp_path, tmp_path)
    try:
        window.show()
        app.processEvents()
        assert work_area.contains(window.frameGeometry()), window.frameGeometry()
        assert window.location_settings_button.isVisible()
        assert work_area.contains(window.location_settings_button.mapToGlobal(
            window.location_settings_button.rect().center()))
        window.location_settings_button.click()
        dialog = window.location_settings_dialog
        app.processEvents()
        assert work_area.contains(dialog.frameGeometry()), dialog.frameGeometry()
        assert dialog.connections_button.isVisible()
        assert work_area.contains(dialog.connections_button.mapToGlobal(dialog.connections_button.rect().center()))
        dialog.close()
    finally:
        window.close()
        wait(app, lambda: not window.isVisible() and not window.tasks)


@pytest.mark.skipif(os.name != 'nt', reason='Windows work-area change handling')
@pytest.mark.parametrize('resolution', [(1366, 768), (1920, 1080)])
@pytest.mark.parametrize('scale', [1, 1.5, 2])
def test_windows_main_window_refits_when_work_area_shrinks(tmp_path, app, monkeypatch, resolution, scale):
    from PySide6.QtCore import QRect
    from PySide6.QtGui import QScreen

    if app.platformName() != 'windows':
        pytest.skip('Requires Qt with native Windows window frames')

    width, height = resolution
    smaller_area = QRect(0, 0, int(width / scale), int((height - 48) / scale))
    large_area = QRect(0, 0, 2100, 1300)
    monkeypatch.setattr(QScreen, 'availableGeometry', lambda _: large_area)
    (tmp_path / 'test.txt').touch()
    window = MainWindow(tmp_path / 'state', tmp_path, tmp_path)
    try:
        window.show()
        wait(app, lambda: window.panes[0].proxy.rowCount() >= 1)
        window.move(250, 160)
        window.resize(1850, 1100)
        app.processEvents()
        assert not smaller_area.contains(window.frameGeometry())

        monkeypatch.setattr(QScreen, 'availableGeometry', lambda _: smaller_area)
        window.screen().availableGeometryChanged.emit(smaller_area)
        wait(app, lambda: smaller_area.contains(window.frameGeometry()), timeout=3)

        assert smaller_area.contains(window.location_settings_button.mapToGlobal(
            window.location_settings_button.rect().center()))
        assert all(pane.table.viewport().height() > 60 for pane in window.panes)
    finally:
        window.close()
        wait(app, lambda: not window.isVisible() and not window.tasks)


@pytest.mark.skipif(os.name != 'nt', reason='Windows auxiliary dialog frame and work area')
@pytest.mark.parametrize('scale', [1.5, 2])
@pytest.mark.parametrize(('opener', 'options', 'dialog_name'), [
    ('show_tools', {'mode': 'search'}, 'tools_dialog'),
    ('online_locations', {'icloud_setup': True}, 'online_dialog'),
    ('connections', {}, 'connections_dialog'),
    ('location_settings', {}, 'location_settings_dialog'),
    ('help', {}, 'help_dialog'),
])
def test_windows_open_dialog_refits_when_work_area_shrinks(window, app, monkeypatch, opener, options, dialog_name, scale):
    from PySide6.QtCore import QRect
    from PySide6.QtGui import QScreen
    from shiboken6 import isValid
    from opencommander import integrations

    if app.platformName() != 'windows':
        pytest.skip('Requires Qt with native Windows window frames')

    large_area = QRect(0, 0, 1600, 950)
    smaller_area = QRect(0, 0, int(1366 / scale), int((768 - 48) / scale))
    monkeypatch.setattr(QScreen, 'availableGeometry', lambda _: large_area)
    monkeypatch.setattr(integrations, 'invoke', lambda *args, **kwargs: [])
    getattr(window, opener)(**options)
    dialog = getattr(window, dialog_name)
    try:
        app.processEvents()
        dialog.move(500, 290)
        app.processEvents()
        assert dialog.isVisible() and not smaller_area.contains(dialog.frameGeometry())
        monkeypatch.setattr(QScreen, 'availableGeometry', lambda _: smaller_area)
        dialog.screen().availableGeometryChanged.emit(smaller_area)
        wait(app, lambda: smaller_area.contains(dialog.frameGeometry()), timeout=3)
        if opener == 'help':
            close_button = dialog.close_button
            assert smaller_area.contains(close_button.mapToGlobal(close_button.rect().center()))
    finally:
        wait(app, lambda: not getattr(dialog, 'pending', False))
        dialog.close()
        wait(app, lambda: not isValid(dialog) or not dialog.isVisible())


@pytest.mark.parametrize('size_error', [False, True])
def test_directory_size_survives_late_properties_result(window, app, monkeypatch, size_error):
    from threading import Event
    from PySide6.QtWidgets import QPushButton
    from opencommander import properties_ui
    from opencommander.filesystem import Entry

    release_metadata = Event()
    path = window.panes[0].directory
    window.change_language('en')

    def invoke(action, *_):
        if action == 'properties':
            assert release_metadata.wait(20)
            return dict(name=path.name, path=str(path), directory=True)
        assert action == 'directory-size'
        if size_error:
            raise TimeoutError('Folder size calculation timed out')
        return dict(bytes=123, files=1, directories=0, errors=0, complete=True)

    monkeypatch.setattr(properties_ui, 'invoke', invoke)
    dialog = properties_ui.PropertiesDialog(window, Entry(path.name, path, True))
    dialog.show()
    message = 'Folder size calculation timed out' if size_error else '(123 Bytes)'
    try:
        next(button for button in dialog.findChildren(QPushButton)
             if button.text() == 'Calculate folder size').click()
        wait(app, lambda: message in dialog.details.toPlainText())
        release_metadata.set()
        wait(app, lambda: f'Name: {path.name}' in dialog.details.toPlainText())
        assert message in dialog.details.toPlainText()
        scrollbar = dialog.details.verticalScrollBar()
        assert scrollbar.value() == scrollbar.maximum()
    finally:
        release_metadata.set()
        dialog.close()


@pytest.mark.parametrize(('language', 'button_label', 'pending_label'), [
    ('en', 'Calculate folder size', 'Calculating folder size …'),
    ('de', 'Ordnergröße berechnen', 'Ordnergröße wird berechnet …'),
])
def test_recalculating_folder_size_replaces_stale_total(window, app, monkeypatch, language, button_label, pending_label):
    from threading import Event
    from PySide6.QtWidgets import QPushButton
    from opencommander import properties_ui
    from opencommander.filesystem import Entry

    wait_for_timeout = Event()
    path = window.panes[0].directory
    window.change_language(language)
    sizes = iter((555, None, 811))

    def invoke(action, *_):
        if action == 'properties':
            return dict(name=path.name, path=str(path), directory=True)
        assert action == 'directory-size'
        size = next(sizes)
        if size is None:
            assert wait_for_timeout.wait(10)
            raise TimeoutError('Test query timed out')
        return dict(bytes=size, files=2, directories=0, errors=0, complete=True)

    monkeypatch.setattr(properties_ui, 'invoke', invoke)
    dialog = properties_ui.PropertiesDialog(window, Entry(path.name, path, True))
    dialog.show()
    try:
        button = next(widget for widget in dialog.findChildren(QPushButton) if widget.text() == button_label)
        button.click()
        wait(app, lambda: button.isEnabled() and '(555 Bytes)' in dialog.details.toPlainText())
        button.click()
        assert not button.isEnabled()
        assert pending_label in dialog.details.toPlainText()
        assert '(555 Bytes)' not in dialog.details.toPlainText()
        wait_for_timeout.set()
        wait(app, lambda: button.isEnabled() and 'Test query timed out' in dialog.details.toPlainText())
        button.click()
        assert 'Test query timed out' not in dialog.details.toPlainText()
        wait(app, lambda: button.isEnabled() and '(811 Bytes)' in dialog.details.toPlainText())
    finally:
        wait_for_timeout.set()
        dialog.close()


@pytest.mark.skipif(os.name != 'nt', reason='Windows folder identity from native helper')
def test_directory_size_waits_to_verify_identity_against_pending_properties(window, app, monkeypatch):
    from threading import Event
    from PySide6.QtWidgets import QPushButton
    from opencommander import properties_ui
    from opencommander.filesystem import Entry

    expected = [42, 1, 700]
    release_metadata = Event()
    path = window.panes[0].directory
    window.change_language('en')

    def invoke(action, *_):
        if action == 'properties':
            assert release_metadata.wait(20)
            return dict(name=path.name, path=str(path), directory=True, folder_identity=expected)
        return dict(bytes=71, files=1, directories=0, errors=0, complete=True, folder_identity=[42, 2, 800])

    monkeypatch.setattr(properties_ui, 'invoke', invoke)
    dialog = properties_ui.PropertiesDialog(window, Entry(path.name, path, True))
    dialog.show()
    try:
        button = next(widget for widget in dialog.findChildren(QPushButton)
                      if widget.text() == 'Calculate folder size')
        button.click()
        wait(app, lambda: len(window.tasks) == 1)
        assert not button.isEnabled()
        assert '71 Bytes' not in dialog.details.toPlainText()
        release_metadata.set()
        wait(app, lambda: button.isEnabled() and 'folder identity no longer matches' in dialog.details.toPlainText())
        assert '71 Bytes' not in dialog.details.toPlainText()
    finally:
        release_metadata.set()
        dialog.close()


@pytest.mark.parametrize(('language', 'button_label', 'notice'), [
    ('de', 'Ordnergröße berechnen', 'Die Größe gilt für den aktuellen Pfad.'),
    ('en', 'Calculate folder size', 'The size is for the current path.'),
])
def test_folder_size_explains_limited_folder_identity(window, app, monkeypatch, language, button_label, notice):
    from PySide6.QtWidgets import QPushButton
    from opencommander import properties_ui
    from opencommander.filesystem import Entry

    path = window.panes[0].directory
    window.change_language(language)

    def invoke(action, *_):
        if action == 'properties':
            return dict(name=path.name, path=str(path), directory=True, folder_identity=[42, 700])
        return dict(bytes=71, files=1, directories=0, errors=0, complete=True,
                    folder_identity=[42, 700], folder_identity_limited=True)

    monkeypatch.setattr(properties_ui, 'invoke', invoke)
    dialog = properties_ui.PropertiesDialog(window, Entry(path.name, path, True))
    dialog.show()
    try:
        button = next(widget for widget in dialog.findChildren(QPushButton) if widget.text() == button_label)
        button.click()
        wait(app, lambda: notice in dialog.details.toPlainText())
        assert '(71 Bytes)' in dialog.details.toPlainText()
    finally:
        dialog.close()


def test_repeated_enter_during_folder_size_does_not_close_properties(window, app, monkeypatch):
    from threading import Event
    from PySide6.QtWidgets import QPushButton
    from shiboken6 import isValid
    from opencommander import properties_ui
    from opencommander.filesystem import Entry

    path = window.panes[0].directory
    window.change_language('en')
    calls = []
    cancelled = Event()

    def calculate(main, path, cancel, expected_identity):
        calls.append(path)
        if cancel.wait(10):
            cancelled.set()
        return dict(bytes=555, files=2, directories=0, errors=0, complete=True)

    monkeypatch.setattr(properties_ui, 'directory_size', calculate)
    dialog = properties_ui.PropertiesDialog(window, Entry(path.name, path, True))
    dialog.show()
    button = next(button for button in dialog.findChildren(QPushButton)
                  if button.text() == 'Calculate folder size')
    try:
        dialog.activateWindow()
        button.setFocus()
        wait(app, button.hasFocus)
        QTest.keyClick(button, Qt.Key_Return)
        wait(app, lambda: calls == [path])
        assert not button.isEnabled()
        QTest.keyClick(dialog, Qt.Key_Return)
        assert dialog.isVisible() and calls == [path]
        QTest.keyClick(dialog, Qt.Key_Escape)
        wait(app, cancelled.is_set)
    finally:
        if isValid(dialog):
            dialog.close()


@pytest.mark.skipif(os.name != 'nt', reason='Windows direct online properties')
@pytest.mark.parametrize('stalled', ['metadata', 'child'])
def test_cloud_folder_size_deadline_allows_retry_before_old_response(window, app, monkeypatch, stalled):
    from threading import Event
    from PySide6.QtWidgets import QPushButton
    from opencommander import cloud_listing, cloud_trash, online_ui, properties_ui
    from opencommander.filesystem import Entry

    window.change_language('en')
    profile = dict(id='oc_fixture', name='QA', kind='dropbox', remote_directory='')
    window.online_profiles = [profile]
    config = online_ui.private_config(window.state_dir)
    config.write_text('[oc_fixture]\ntype=dropbox\n', encoding='utf-8')
    path = online_ui.mount_path(window.state_dir, profile['id']) / 'Counted'
    folder = dict(Name=path.name, Path=path.name, ID='provider-folder', IsDir=True)
    entry = Entry(path.name, path, True, provider_id=folder['ID'],
                  provider_version=cloud_trash.version(folder))
    waiting, release, old_cancelled = Event(), Event(), Event()
    calls = []

    def delayed_reply(cancel):
        if not waiting.is_set():
            waiting.set()
            assert release.wait(12)
            if cancel.is_set():
                old_cancelled.set()

    def parent_rows(*args, guard):
        with guard:
            rows = [folder]
        if stalled == 'metadata':
            delayed_reply(args[3])
        return rows

    def query(command, cancel, deadline, *, guard, **kwargs):
        remote = command[-1]
        with guard:
            calls.append(remote)
        if remote.endswith('/Child'):
            if stalled == 'child':
                delayed_reply(cancel)
            return [dict(Name='child.txt', IsDir=False, Size=7)]
        return [dict(Name='direct.txt', IsDir=False, Size=5), dict(Name='Child', IsDir=True)]

    monkeypatch.setattr(cloud_trash, '_parent_rows', parent_rows)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture')
    monkeypatch.setattr(cloud_listing, 'query', query)
    retry_timeout = properties_ui.CLOUD_SIZE_TIMEOUT
    monkeypatch.setattr(properties_ui, 'CLOUD_SIZE_TIMEOUT', .4)
    monkeypatch.setattr(properties_ui, 'display_properties',
                        lambda *_: dict(name=path.name, path=str(path), directory=True))
    dialog = properties_ui.PropertiesDialog(window, entry)
    dialog.show()
    try:
        button = next(widget for widget in dialog.findChildren(QPushButton)
                      if widget.text() == 'Calculate folder size')
        assert not calls and not waiting.is_set()
        button.click()
        wait(app, waiting.is_set)
        wait(app, button.isEnabled)
        text = dialog.details.toPlainText()
        if stalled == 'metadata':
            assert 'Size unknown' in text and '(0 Bytes)' not in text and not calls
        else:
            assert 'Partial result (time limit reached, try again)' in text
            assert '(5 Bytes)' in text and '1 files, 1 folders' in text
        # Only accelerate the stalled request. The retry still has to finish
        # within the normal deadline while the original reply remains locked.
        monkeypatch.setattr(properties_ui, 'CLOUD_SIZE_TIMEOUT', retry_timeout)
        button.click()
        wait(app, lambda: button.isEnabled() and 'Complete: 12 B (12 Bytes)' in dialog.details.toPlainText())
        assert not release.is_set()
        confirmed = dialog.details.toPlainText()
        release.set()
        wait(app, old_cancelled.is_set)
        wait(app, lambda: not window.tasks)
        assert dialog.details.toPlainText() == confirmed
    finally:
        release.set()
        dialog.close()


def test_toolbar_archive_extract_rejects_replaced_target(window, app, monkeypatch):
    from zipfile import ZipFile
    from opencommander import archives

    left, right = window.panes
    source, destination = left.directory / 'pending.zip', right.directory
    prior = destination.with_name('previous-target')
    (destination / 'control.txt').write_bytes(b'original destination')
    with ZipFile(source, 'w') as package:
        package.writestr('result.txt', b'archive member')
    left.refresh()
    wait(app, lambda: left.proxy.rowCount() == 2)
    index = next(i for i in range(left.proxy.rowCount())
                 if left.entry_at(left.proxy.index(i, 0)).path == source)
    left.table.selectRow(index)
    window.activate(left)
    open_original = archives.open_archive

    def replace_target(path):
        destination.rename(prior)
        destination.mkdir()
        (destination / 'control.txt').write_bytes(b'replacement destination')
        return open_original(path)

    monkeypatch.setattr(archives, 'open_archive', replace_target)
    completed = QSignalSpy(window.operation_finished)
    window.extract_selected()
    wait(app, lambda: completed.count() == 1)
    assert 'destination folder changed' in window.status.text().lower()
    assert [(item.name, item.read_bytes()) for item in prior.iterdir()] == [('control.txt', b'original destination')]
    assert [(item.name, item.read_bytes()) for item in destination.iterdir()] == [('control.txt', b'replacement destination')]
    assert not window.engine.history


def test_toolbar_extract_only_for_archive_and_no_folder_button(window, app):
    import zipfile
    pane = window.panes[0]
    window.activate(pane)
    pane.table.selectRow(0)
    assert not window.actions['extract'].isVisible()
    assert window.actions['folder'] not in window.toolbar.actions()
    path = pane.directory / 'test.zip'
    with zipfile.ZipFile(path, 'w') as archive:
        archive.writestr('a.txt', 'text')
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 2)
    row = next(row for row in range(2) if pane.entry_at(pane.proxy.index(row, 0)).name == 'test.zip')
    pane.table.selectRow(row)
    assert window.actions['extract'].isVisible()
    window.activate(window.panes[1])
    assert not window.actions['extract'].isVisible()
    window.activate(pane)
    pane.open_entry(pane.selected()[0])
    wait(app, lambda: pane.archive == path and pane.proxy.rowCount() == 1)
    assert window.actions['extract'].isVisible()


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
    path = str(pane.directory / 'Grüße.txt')
    assert calls == [('open-with', {'path': path, 'owner': int(window.winId())} if os.name == 'nt' else path)]
    assert not window.engine.history
    assert window.status.text() in ('Abgebrochen', 'Cancelled')
    assert (pane.directory / 'Grüße.txt').exists()


@pytest.mark.skipif(os.name != 'nt', reason='The Windows FTP location uses a native app picker')
@pytest.mark.parametrize('choice', ['cancel', 'save', 'conflict', 'disconnected'])
def test_ftp_archive_open_with_uses_the_selected_local_copy(window, app, monkeypatch, choice):
    import zipfile
    from opencommander import external_cloud, integrations, windows_mounts
    from PySide6.QtWidgets import QFileDialog

    pane, target_pane = window.panes
    archive = pane.directory / 'Archive.zip'
    with zipfile.ZipFile(archive, 'w') as fixture:
        fixture.writestr('Archive member.txt', 'Original archive content')
    original = archive.read_bytes()
    destination = target_pane.directory / archive.name
    if choice == 'conflict':
        destination.write_bytes(b'Existing local file')
    window.activate(pane)
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 2)
    archive_row = next(row for row in range(pane.proxy.rowCount())
                       if pane.entry_at(pane.proxy.index(row, 0)).path == archive)
    pane.table.selectRow(archive_row)
    profile = {'kind': 'ftp', 'name': 'Test FTP'}
    monkeypatch.setattr(external_cloud, 'profile_at_path', lambda *_: (profile, archive.name))
    monkeypatch.setattr(windows_mounts, 'ftp_mount_identity', lambda _: None if choice == 'disconnected' else 'fixture')
    saved = []
    invoked = []

    def save_dialog(*args, **kwargs):
        saved.append(args[2])
        return '' if choice == 'cancel' else str(destination), ''

    def choose_application(action, identifier):
        invoked.append((action, identifier))
        assert destination.read_bytes() == original
        return {'launched': False}

    monkeypatch.setattr(QFileDialog, 'getSaveFileName', save_dialog)
    monkeypatch.setattr(integrations, 'invoke', choose_application)
    window.actions['open_with'].trigger()
    expected_status = {
        'cancel': ('Abgebrochen', 'Cancelled'),
        'save': ('Abgebrochen', 'Cancelled'),
        'conflict': ('Neuen Dateinamen auswählen', 'Choose a new file name'),
        'disconnected': ('FTP-Verbindung erneut öffnen', 'Reopen the FTP connection'),
    }
    wait(app, lambda: window.status.text() in expected_status[choice])
    assert len(saved) == 1 and Path(saved[0]).name == archive.name
    if choice == 'save':
        assert invoked == [('open-with', {'path': str(destination), 'owner': int(window.winId())})]
        assert destination.read_bytes() == original
    else:
        assert not invoked
        if choice == 'conflict':
            assert destination.read_bytes() == b'Existing local file'
        else:
            assert not destination.exists()
    assert archive.read_bytes() == original and pane.archive is None
    assert not window.engine.history
    assert not list(destination.parent.glob('.OpenCommanderTransfer-*'))


@pytest.mark.skipif(os.name != 'nt', reason='Windows provider archive verification')
@pytest.mark.parametrize('action', ['open', 'extract'])
@pytest.mark.parametrize('change', ['before', 'after', None])
def test_cloud_archive_uses_the_displayed_provider_version(window, app, monkeypatch, action, change):
    from threading import Event
    from zipfile import ZipFile
    from opencommander import cloud_trash, online_ui, operations, ui
    from opencommander.cloud_listing import CloudRows
    from opencommander.filesystem import Entry

    pane, target = window.panes
    profile = {'id': 'oc_testArchive', 'kind': 'drive', 'name': 'Test Drive'}
    window.online_profiles = [profile]
    mounted = online_ui.mount_path(window.state_dir, profile['id'])
    mounted.mkdir(parents=True)
    path = mounted / 'archive.zip'
    with ZipFile(path, 'w') as archive:
        archive.writestr('test.txt', 'original content')
    original = path.read_bytes()
    listed = {'ID': 'expected-version', 'Name': path.name, 'Path': path.name,
              'Size': len(original), 'IsDir': False, 'ModTime': '2026-12-11T09:00:00Z'}
    entry = Entry(path.name, path, False, len(original), provider_id=listed['ID'],
                  provider_version=cloud_trash.version(listed))
    monkeypatch.setattr(ui, 'remote_location', lambda directory: directory == mounted)
    monkeypatch.setattr(online_ui, 'list_cloud', lambda *args: CloudRows([entry]))
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(cloud_trash, '_identity', lambda *_: 'fixture-account')
    state = {'changed': change == 'before', 'checks': 0, 'reads': 0}
    refresh_during_open = action == 'open' and change == 'after'
    started, resume = Event(), Event()

    def server_rows(*_):
        state['checks'] += 1
        return [dict(listed, ID='different-version') if state['changed'] else listed]

    def after_read(read):
        def wrapped(*args, **kwargs):
            state['reads'] += 1
            result = read(*args, **kwargs)
            if change == 'after':
                state['changed'] = True
            if refresh_during_open:
                started.set()
                assert resume.wait(10), 'The test did not release the archive read'
            return result
        return wrapped

    monkeypatch.setattr(cloud_trash, '_parent_rows', server_rows)
    monkeypatch.setattr(ui, 'archive_listing', after_read(ui.archive_listing))
    monkeypatch.setattr(operations, '_unpack_members', after_read(operations._unpack_members))
    pane.navigate(mounted)
    wait(app, lambda: pane.proxy.rowCount() == 1 and pane.loading_bar.isHidden())
    pane.table.selectRow(0)
    if action == 'open':
        pane.open_entry(entry)
        if refresh_during_open:
            try:
                wait(app, started.is_set)
                pane.refresh(automatic=True)
            finally:
                resume.set()
    else:
        window.extract_selected()
    wait(app, lambda: not window.tasks and not window.busy and pane.loading_bar.isHidden())
    if change is not None:
        assert pane.archive is None and pane.directory == mounted
        assert not (target.directory / 'test.txt').exists()
        assert not window.engine.history
        assert not list(target.directory.glob('.OpenCommanderTransfer-*'))
        assert 'Cloud item or connection changed' in window.status.text()
    elif action == 'open':
        assert pane.archive == path and pane.proxy.rowCount() == 1
    else:
        assert (target.directory / 'test.txt').read_text() == 'original content'
        assert len(window.engine.history) == 1
    assert state['checks'] == (1 if change == 'before' else 2)
    assert state['reads'] == (0 if change == 'before' else 1)


def test_text_preview_retains_prefix_at_utf8_boundary_and_explains_binary(window):
    root = window.panes[0].directory
    path = root / 'limit.txt'
    prefix = b'a' * (2 * 1024**2 - 1)
    for letter in ('ä', '日', '👋'):
        path.write_bytes(prefix + letter.encode() + b'text beyond the limit')
        preview = window.read_text_preview(path)
        assert preview == prefix.decode() + '\n\n' + window.tr_key('preview_large')
    for payload in (b'a\0z', b'a\xffz', b'a\xc3', prefix + b'\xe2A', prefix + b'\xf0\x9f'):
        path.write_bytes(payload)
        assert window.read_text_preview(path) == window.tr_key('preview_binary')


def test_closing_online_playback_waits_for_worker_to_release_download(window, app, monkeypatch):
    from pathlib import Path
    from threading import Event
    from opencommander import filesystem, media
    from opencommander.filesystem import Entry

    path = window.panes[0].directory / 'video.mp4'
    opened, release = Event(), Event()
    targets = []

    def downloading(entry, target, cancel, report, **_):
        targets.append(target)
        with target.open('xb') as stream:
            stream.write(b'partial')
            opened.set()
            assert release.wait(5)
        assert cancel.is_set()
        # Also exercise a successful result already queued as the viewer closes.
        return target

    monkeypatch.setattr(filesystem, 'remote_location', lambda value: value == path)
    monkeypatch.setattr(media, 'download_online', downloading)
    window.open_media(Entry(path.name, path, False, 1024))
    viewer = window.preview_dialog
    try:
        wait(app, opened.is_set)
        viewer.close()
        assert viewer.closed and viewer.load_cancel.is_set()
        assert targets[0].exists()
    finally:
        release.set()
    wait(app, lambda: not window.tasks)
    assert not Path(targets[0]).parent.exists()


def test_archive_image_preview_removes_temporary_copy_on_close(window, app):
    from pathlib import Path
    from zipfile import ZipFile
    from PySide6.QtGui import QImage
    from opencommander.filesystem import Entry

    directory = window.panes[0].directory
    image = QImage(16, 16, QImage.Format_RGB32)
    image.fill(0xffa00000)
    file = directory / 'fixture.png'
    assert image.save(str(file))
    archive_path = directory / 'fixture.zip'
    with ZipFile(archive_path, 'w') as archive:
        archive.write(file, file.name)
    contents = archive_path.read_bytes()
    window.open_media(Entry(file.name, archive_path, False, member=file.name))
    viewer = window.preview_dialog
    wait(app, lambda: not viewer.current_image.isNull())
    cache = Path(viewer.media_cache.name)
    assert (cache / file.name).is_file()
    assert not viewer.delete_button.isEnabled()
    viewer.close()
    assert not cache.exists() and archive_path.read_bytes() == contents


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
    trash = window.trash_dialog
    assert trash.items.topLevelItemCount() == 1
    trash.items.setCurrentItem(trash.items.topLevelItem(0))
    trash.restore()
    wait(app, lambda: not window.busy and paths[0].exists())
    assert trash.items.topLevelItemCount() == 0
    viewer.close(); trash.close()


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
    dialog.query.setText('Grüße')
    dialog.run()
    wait(app, lambda: not dialog.pending)
    assert dialog.items.topLevelItemCount() == 1
    assert str(window.active.directory) in dialog.items.topLevelItem(0).text(0)
    dialog.close()
    from opencommander.location_settings import LocationSettingsDialog
    settings = LocationSettingsDialog(window, window.known_locations)
    settings.language_combo.setCurrentIndex(0)
    assert window.language == 'de'
    settings.close()


@pytest.mark.parametrize(('dark', 'background'), [(True, '#171e2d'), (False, '#eaf0fa')])
def test_search_dialog_scroll_content_uses_theme_background(window, app, dark, background):
    window.dark = dark
    window.apply_theme()
    window.show_tools('search')
    dialog = window.tools_dialog
    content = dialog.findChild(QScrollArea).widget()
    app.processEvents()
    assert content.grab().toImage().pixelColor(2, 2).name() == background
    dialog.close()


def test_search_result_opens_parent_and_selects_matched_entry(window, app):
    folder = window.panes[1].directory / 'nested'
    folder.mkdir()
    (folder / 'match.txt').write_text('fixture')
    (folder / 'unrelated.txt').write_text('another fixture')
    pane = window.panes[0]
    window.activate(pane)
    window.show_tools('search')
    dialog = window.tools_dialog
    dialog.path.setText(str(folder.parent))
    dialog.query.setText('MATCH')
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending)
    assert dialog.items.topLevelItemCount() == 1
    result = dialog.items.topLevelItem(0)
    if os.name == 'nt':
        dialog.resize(430, 420)
        app.processEvents()
        assert dialog.items.visualItemRect(result).height() >= 2 * dialog.items.fontMetrics().lineSpacing()
        assert result.toolTip(0) == str(folder / 'match.txt')
        dialog.items.setCurrentItem(result)
        dialog.items.setFocus()
        QTest.keyClick(dialog.items, Qt.Key_Return)
    else:
        dialog.items.itemDoubleClicked.emit(result, 0)
    wait(app, lambda: pane.directory == folder and bool(pane.selected()))
    assert [entry.name for entry in pane.selected()] == ['match.txt']
    dialog.close()


def test_cancelled_folder_load_ignores_stale_result(window, app, monkeypatch):
    import threading
    import opencommander.ui as ui
    entered, released = threading.Event(), threading.Event()
    def slow(*args, **kwargs):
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
    assert pane.message.text() == 'Abgebrochen / Cancelled'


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


@pytest.mark.skipif(os.name != 'nt', reason='Windows iCloud setup dialog')
def test_icloud_setup_tabs_follow_visible_actions(window, app):
    for _ in range(2):
        window.online_locations(icloud_setup=True)
        dialog = window.online_dialog
        app.processEvents()
        expected = (dialog.next_button, dialog.import_button, dialog.icloud_web_button, dialog.cancel_button)
        current = dialog.name
        for action in expected:
            current = current.nextInFocusChain()
            while not (current.isVisible() and current.isEnabled() and current.focusPolicy() & Qt.TabFocus):
                current = current.nextInFocusChain()
            assert current is action

        dialog.hide()
        window.online_locations()
        assert not dialog.icloud_setup
        dialog.hide()
    dialog.close()


@pytest.mark.skipif(os.name != 'nt', reason='Windows iCloud setup dialog')
@pytest.mark.parametrize('width', [580, 760])
def test_icloud_setup_places_the_first_action_near_the_instructions(window, app, width):
    from PySide6.QtCore import QPoint

    window.online_locations(icloud_setup=True)
    dialog = window.online_dialog
    dialog.resize(width, 400)
    app.processEvents()
    help_bottom = dialog.help.mapTo(dialog, QPoint(0, dialog.help.height())).y()
    action_top = dialog.next_button.mapTo(dialog, QPoint()).y()
    assert 0 <= action_top - help_bottom <= 44
    assert dialog.form_scroll.verticalScrollBar().maximum() == 0
    assert dialog.icloud_web_button.isVisible()

    dialog.help.setText(dialog.help.text() * 30)
    app.processEvents()
    assert dialog.form_scroll.verticalScrollBar().maximum() > 0
    assert dialog.rect().contains(dialog.next_button.geometry())
    assert dialog.rect().contains(dialog.icloud_web_button.geometry())

    dialog.hide()
    window.online_locations()
    assert dialog.layout().stretch(dialog.layout().indexOf(dialog.form_scroll)) == 1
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
    def work(callback, after, *, signing_in=False):
        monkeypatch.setattr('opencommander.online_ui.command_json',lambda *a,**kw:calls.append(kw))
        callback()
    monkeypatch.setattr(dialog,'work',work)
    dialog.continue_auth('  123456  ')
    assert calls[0]['result']=='123456' and calls[0]['password_result'] is False
    dialog.state='';dialog.close()


def test_cancel_button_stops_current_online_login_worker(window, app, monkeypatch):
    import threading
    from PySide6.QtWidgets import QPushButton
    from opencommander import online_ui
    entered = threading.Event()
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    def command(config, arguments, cancel, **kwargs):
        entered.set()
        if not cancel.wait(3):
            raise AssertionError('Cancel button did not stop the current login')
        raise RuntimeError('Abgebrochen / Cancelled')
    monkeypatch.setattr(online_ui, 'command_json', command)
    window.online_locations()
    dialog = window.online_dialog
    dialog.next()
    wait(app, entered.is_set)
    dialog.findChild(QPushButton, 'cancelOnlineLogin').click()
    wait(app, lambda: not dialog.pending)
    assert 'Cancelled' in dialog.status.text()
    assert not window.online_profiles
    dialog.close()


@pytest.mark.skipif(os.name != 'nt', reason='Windows uses the private sign-in transaction')
@pytest.mark.parametrize('kind', ['onedrive', 'drive', 'dropbox'])
@pytest.mark.parametrize('first_result', ['denied', 'expired', 'closed'])
def test_windows_cloud_login_retries_without_saving_the_old_attempt(window, app, monkeypatch, kind, first_result):
    from threading import Event
    from opencommander import online_ui, public_oauth, server_connections

    target = window.panes[1].directory
    (target / 'new-login.txt').write_bytes(b'new session file')
    entered, release = Event(), Event()
    attempts, probes, mounts = [], [], []
    private_detail = 'synthetic-provider-private-detail'

    def command(config, args, cancel):
        identifier = args[2]
        attempts.append(identifier)
        if len(attempts) == 1:
            if first_result == 'denied':
                return {'Error': 'Error: Auth Error\nDescription: No code returned by remote server: access_denied: ' + private_detail}
            if first_result == 'expired':
                return {'Error': 'oauth authentication: context deadline exceeded'}
            entered.set()
            assert release.wait(3)
        section = {'type': kind, 'token': '{"access_token":"fixture"}'}
        if kind == 'onedrive':
            section.update(drive_id='fixture', drive_type='personal')
        server_connections.write_config(config, identifier, section)
        return {'State': ''}

    def probe(binary, config, profile, cancel):
        probes.append(profile['id'])
        assert server_connections.read_config(config).has_section(profile['id'])

    def mount(main, profile, cancel):
        mounts.append(profile['id'])
        return target

    monkeypatch.setattr(public_oauth, 'select_native', lambda *args: None)
    monkeypatch.setattr(public_oauth, 'select_client', lambda *args: ('', ''))
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    monkeypatch.setattr(online_ui, 'command_json', command)
    monkeypatch.setattr(online_ui, 'probe_cloud_profile', probe)
    monkeypatch.setattr(online_ui, 'mount_profile', mount)
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData(kind))
    dialog.next_button.click()
    if first_result == 'closed':
        try:
            wait(app, entered.is_set)
            dialog.close()
            assert not dialog.isVisible()
        finally:
            release.set()
    wait(app, lambda: not dialog.pending)
    if first_result == 'closed':
        assert not dialog.isVisible()
    else:
        assert ('sign-in denied' if first_result == 'denied' else 'sign-in timed out') in dialog.status.text()
    assert private_detail not in dialog.status.text()
    assert not window.online_profiles and not probes and not mounts
    assert dialog.login_directory is None
    assert not server_connections.read_config(dialog.config).sections()

    if not dialog.isVisible():
        window.online_locations()
    dialog.next_button.click()
    wait(app, lambda: not dialog.pending
         and getattr(window.active, 'listed_location', None) == (target, None, ''))
    previous, current = attempts
    assert previous != current
    assert [profile['id'] for profile in window.online_profiles] == [current]
    assert server_connections.read_config(dialog.config).sections() == [current]
    assert probes == mounts == [current]
    assert window.active.proxy.rowCount() == 1
    assert window.active.proxy.index(0, 0).data() == 'new-login.txt'
    dialog.close()


@pytest.mark.parametrize('kind,brand', [('onedrive', 'Microsoft'), ('drive', 'Google'), ('dropbox', 'Dropbox')])
def test_all_oauth_providers_explain_browser_and_saved_connection(window, kind, brand):
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData(kind))
    assert brand in dialog.next_button.text()
    assert 'browser' in dialog.next_button.text().lower()
    assert 'restart' in dialog.help.text().lower() or 'Neustart' in dialog.help.text()
    dialog.close()


@pytest.mark.parametrize('language,reopen_label', [
    ('de', 'Code erneut kopieren und Browser öffnen'),
    ('en', 'Copy code and reopen browser'),
])
def test_device_code_remains_available_during_browser_retry(window, monkeypatch, language, reopen_label):
    from types import SimpleNamespace
    from opencommander import online_ui

    window.language = language
    window.online_locations()
    dialog = window.online_dialog
    code = 'TEST-1234'
    url = 'https://test.invalid/verification'
    copied, attempts = [], []
    monkeypatch.setattr(online_ui, 'QApplication', SimpleNamespace(
        clipboard=lambda: SimpleNamespace(setText=copied.append)))

    def open_browser(address):
        assert copied[-1] == code
        attempts.append(address)
        return len(attempts) > 1

    monkeypatch.setattr(dialog, 'open_browser_url', open_browser)
    try:
        dialog.pending = True
        dialog.device_code_ready(dialog.cancel, url, code)
        assert code in dialog.status.text()
        assert not attempts
        dialog.browser_button.click()
        assert attempts == [url]
        assert dialog.browser_button.text() == reopen_label
        assert not dialog.copy_browser_button.isHidden()
        assert code in dialog.status.text()

        dialog.copy_browser_button.click()
        assert copied[-1] == url
        assert code in dialog.status.text()
        copied.append('independent clipboard value')
        dialog.browser_button.click()
        assert copied[-1] == code and attempts == [url, url]
        assert dialog.copy_browser_button.isHidden()
        assert code in dialog.status.text()

        dialog.cancel_online_login()
        assert dialog.device_user_code is None and dialog.browser_button.isHidden()
        dialog.open_browser()
        assert attempts == [url, url]
    finally:
        dialog.pending = False
        dialog.close()


@pytest.mark.skipif(os.name != 'nt', reason='Windows OneDrive connection choices')
def test_connections_distinguishes_microsoft_device_and_rclone_onedrive(
        window_without_integration_scan, app, monkeypatch):
    from PySide6.QtWidgets import QPushButton
    from opencommander import online_ui, public_oauth
    from opencommander.connections_ui import ConnectionsDialog

    window = window_without_integration_scan
    client = {'client_id': '12345678-1234-1234-1234-123456789abc', 'flow': 'pkce'}
    calls = []

    def native_login(config, identifier, kind, selected_client, cancel, browser_callback, *, device_callback, german):
        calls.append(('device', kind, selected_client))
        device_callback('https://www.microsoft.com/devicelogin', 'QA-TEST')
        assert cancel.wait(10)
        raise RuntimeError('Cancelled')

    def command_json(config, arguments, cancel):
        calls.append(('rclone', arguments[0], arguments[3]))
        assert cancel.wait(10)
        raise RuntimeError('Cancelled')

    monkeypatch.setattr(ConnectionsDialog, 'refresh', lambda *args, **kwargs: None)
    monkeypatch.setattr(public_oauth, 'native_client', lambda kind: client if kind == 'onedrive' else None)
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda *_: None)
    monkeypatch.setattr(online_ui, 'native_login', native_login)
    monkeypatch.setattr(online_ui, 'command_json', command_json)
    window.change_language('en')
    window.connections()
    connections = window.connections_dialog
    connections.findChild(QPushButton, 'openOneDriveDevice').click()
    dialog = window.online_dialog
    assert dialog.provider.currentData() == 'onedrive' and dialog.microsoft_device_code.isChecked()
    assert dialog.next_button.text() == 'Request Microsoft sign-in code'
    dialog.next_button.click()
    wait(app, lambda: dialog.device_user_code == 'QA-TEST')
    connections.open_onedrive_setup(True)
    assert dialog.pending and not dialog.onedrive_rclone
    dialog.cancel_button.click()
    wait(app, lambda: not dialog.pending)
    assert dialog.login_directory is None and not window.online_profiles

    with monkeypatch.context() as registration:
        registration.setattr(public_oauth, 'native_client', lambda _: None)
        dialog.resize(690, 460)
        connections.findChild(QPushButton, 'openOneDriveDevice').click()
        wait(app, lambda: (dialog.help.visibleRegion().boundingRect().height() == dialog.help.height()
                          and dialog.google_client_id.visibleRegion().boundingRect().height()
                          == dialog.google_client_id.height()))
        assert dialog.focusWidget() is dialog.google_client_id
        dialog.next_button.click()
        assert not dialog.pending and dialog.login_directory is None
        assert 'Enter the public application ID' in dialog.status.text()

    connections.findChild(QPushButton, 'openOneDriveRclone').click()
    assert dialog.provider.currentData() == 'onedrive' and dialog.onedrive_rclone
    assert dialog.microsoft_device_code.isHidden() and dialog.google_client_id.isHidden()
    assert dialog.next_button.text() == 'Connect OneDrive using rclone'
    dialog.next_button.click()
    wait(app, lambda: len(calls) == 2)
    assert calls == [('device', 'onedrive', client), ('rclone', 'config', 'onedrive')]
    dialog.cancel_button.click()
    wait(app, lambda: not dialog.pending)
    assert dialog.login_directory is None and not window.online_profiles
    dialog.close()
    connections.close()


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


@pytest.mark.parametrize(('labels', 'recommended'), [
    (['OneDrive (business)', 'OneDrive (personal)'], True),
    (['OneDrive (business)', 'OCMetadataArchive (personal)'], False),
    (['OneDrive (personal)', 'OneDrive (personal)'], False),
])
def test_onedrive_drive_choice_persists_only_after_confirmation(window, app, monkeypatch, labels, recommended):
    from PySide6.QtWidgets import QPushButton
    from opencommander import online_ui, server_connections as server

    window.online_locations()
    dialog = window.online_dialog
    profile = dict(id='oc_fixture', name='Drive Choice Fixture', kind='onedrive')
    dialog.profile = profile
    dialog.cloud_auth = True
    if os.name == 'nt':
        assert dialog.begin_login()
    option = {'Name': 'config_driveid', 'DefaultStr': 'first',
              'Examples': [{'Value': key, 'Help': name} for key, name in zip(('first', 'second'), labels)]}
    sent = []
    mounted = []
    target = window.panes[1].directory
    (target / 'selected-drive.txt').write_text('fixture', encoding='utf-8')

    def command(config, args, cancel, *, result, **kwargs):
        sent.append(result)
        server.write_config(config, profile['id'], {
            'type': 'onedrive', 'drive_id': result, 'drive_type': 'personal',
            'token': '{"access_token":"fixture"}',
        })
        return {'State': ''}

    def probe(binary, config, selected, cancel):
        assert server.read_config(config)[selected['id']]['drive_id'] == 'second'

    def mount(main, selected, cancel):
        mounted.append(server.read_config(dialog.config)[selected['id']]['drive_id'])
        return target

    monkeypatch.setattr(online_ui, 'command_json', command)
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    monkeypatch.setattr(online_ui, 'probe_cloud_profile', probe)
    monkeypatch.setattr(online_ui, 'mount_profile', mount)
    dialog.question({'State': 'drive-choice', 'Option': option})
    if os.name == 'nt':
        assert dialog.auth_field_label.isVisible()
        assert dialog.next_button.text() in dialog.auth_field_label.text()
        assert dialog.answer.accessibleName() == ('OneDrive-Laufwerk' if dialog.de else 'OneDrive drive')
    if recommended:
        assert dialog.answer.currentIndex() == 0
        assert dialog.answer.currentData() == 'second'
    else:
        assert dialog.answer.currentIndex() == -1
        assert dialog.answer.itemText(0) != dialog.answer.itemText(1)
        dialog.next_button.click()
        assert not sent and not dialog.pending
        assert 'OneDrive' in dialog.status.text()
        dialog.answer.setCurrentIndex(1)
    assert not sent and not window.online_profiles
    dialog.next_button.click()
    wait(app, lambda: not dialog.pending and window.active.directory == target)
    assert sent == ['second']
    assert mounted == ['second']
    assert server.read_config(dialog.config)[profile['id']]['drive_id'] == 'second'
    dialog.close()

    left = window.panes[0].directory
    window.close()
    wait(app, lambda: not window.isVisible())
    monkeypatch.setattr(MainWindow, 'scan_integrations', lambda self: None)
    restarted = MainWindow(window.state_dir, left, target)
    restarted.show()
    try:
        button = next(button for button in restarted.findChildren(QPushButton, 'place')
                      if button.text() == profile['name'])
        button.click()
        wait(app, lambda: len(mounted) == 2
             and getattr(restarted.active, 'listed_location', None) == (target, None, ''))
        assert restarted.active.proxy.rowCount() == 1
        assert restarted.active.proxy.index(0, 0).data() == 'selected-drive.txt'
        assert mounted == ['second', 'second'] and sent == ['second']
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible())
        restarted.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)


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


@pytest.mark.parametrize('kind',['drive','onedrive','dropbox','iclouddrive','sftp','ftp','ftps'])
def test_saved_connection_survives_restart_and_opens_from_sidebar(window, app, monkeypatch, kind):
    from PySide6.QtWidgets import QPushButton
    from opencommander import online_ui
    import configparser,json,secrets
    profile = dict(id='oc_persistentfixture', name='Saved Connection Fixture', kind=kind)
    config=online_ui.private_config(window.state_dir)
    parser=configparser.ConfigParser(interpolation=None)
    section={'type':'ftp' if kind=='ftps' else kind}
    if kind in ('drive','onedrive','dropbox'):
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
    # This fixture exercises a saved profile and a controlled mount. Avoid
    # enumerating unrelated host drives or providers in the restored window.
    monkeypatch.setattr(MainWindow, 'scan_integrations', lambda self: None)
    restarted = MainWindow(window.state_dir, window.panes[0].directory, window.panes[1].directory)
    restarted.show()
    try:
        restored_profile = dict(profile, remote_directory='') if os.name == 'nt' else profile
        assert restarted.online_profiles == [restored_profile]
        if kind in ('drive','onedrive','dropbox','iclouddrive'):
            from opencommander.cloud_config import validate
            validate(config,profile['id'])
        button = next(button for button in restarted.findChildren(QPushButton, 'place') if button.text() == profile['name'])
        calls = []
        target = window.panes[1].directory
        monkeypatch.setattr(online_ui, 'mount_profile', lambda main, selected, cancel: calls.append(selected) or target)
        monkeypatch.setattr(online_ui,'command_json',lambda *a,**kw:pytest.fail('Opening a saved connection must not start a new login'))
        button.click()
        # Await the saved place's actual listing in the active pane.
        wait(app, lambda: calls and restarted.active.directory == target
             and getattr(restarted.active, 'listed_location', None) == (target, None, ''))
        assert calls == [restored_profile]
        assert config.read_bytes()==before_config
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible(), timeout=20)
        restarted.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)
        app.processEvents()


@pytest.mark.parametrize('kind',['drive','onedrive','dropbox','iclouddrive'])
def test_completed_cloud_login_selects_saved_place_and_next_opens_without_another_login(window, app, monkeypatch, kind):
    from opencommander import online_ui
    window.online_profiles=[dict(id='oc_existing',name='Existing',kind='onedrive')]
    window.online_locations();dialog=window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData(kind))
    dialog.profile=dict(id='oc_newfixture',name='New Connection',kind=kind)
    dialog.cloud_auth=True
    mounts=[]
    monkeypatch.setattr(online_ui,'mount_profile',lambda main,p,c:mounts.append(dict(p)) or window.panes[1].directory)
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


@pytest.mark.parametrize('provider_reply', [
    {'Error': 'invalid global session'},
    {'Error': 'missing pcs cookies'},
    {'State': '*verification-code,', 'Option': {'Name': 'config_2fa'}, 'Error': 'synthetic rejection'},
])
@pytest.mark.parametrize('browser_started', [True, False])
def test_icloud_website_preserves_specific_sign_in_guidance(window, app, monkeypatch, provider_reply, browser_started):
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('iclouddrive'))
    dialog.profile = {'id': 'oc_icloud', 'kind': 'iclouddrive', 'name': 'iCloud QA'}
    dialog.question(provider_reply)
    status_before = dialog.status.text()
    assert status_before and not dialog.icloud_web_feedback.isVisible()
    requests = []
    def open_site(url):
        requests.append(url)
        return browser_started
    monkeypatch.setattr(dialog, 'open_browser_url', open_site)
    dialog.icloud_web_button.click()
    assert dialog.icloud_web_feedback.isVisible()
    assert ('geöffnet' if browser_started else 'Standardbrowser') in dialog.icloud_web_feedback.text()
    assert dialog.status.text() == status_before
    assert requests == ['https://www.icloud.com/iclouddrive/']
    assert not window.online_profiles
    dialog.reset_login()
    assert not dialog.icloud_web_feedback.isVisible()
    dialog.close()


@pytest.mark.skipif(os.name != 'nt', reason='Windows connection entry')
def test_windows_connections_open_icloud_directly_without_changing_accounts(window, app, monkeypatch):
    from PySide6.QtWidgets import QPushButton
    from opencommander import integrations
    monkeypatch.setattr(integrations, 'invoke', lambda **kwargs: [])
    window.connections()
    connections = window.connections_dialog
    wait(app, lambda: not connections.pending)
    direct = connections.findChild(QPushButton, 'openICloudSetup')
    assert direct.isVisible() and 'Momentan nicht verbunden' in direct.text()
    QTest.mouseClick(direct, Qt.LeftButton)
    dialog = window.online_dialog
    assert dialog.isVisible() and dialog.provider.currentData() == 'iclouddrive'
    assert dialog.next_button.text() == 'Mit Apple-ID verbinden'
    if os.name == 'nt':
        assert dialog.windowTitle() == 'iCloud Drive online'
        assert not dialog.saved_controls.isVisible() and dialog.provider.isHidden()
        assert dialog.restart_button.isHidden()
        assert dialog.name.isVisible() and dialog.import_button.isVisible()
        assert dialog.icloud_web_button.isVisible() and dialog.icloud_web_hint.isVisible()
        assert dialog.icloud_header.isVisible() and dialog.cancel_button.parentWidget() is dialog.icloud_header
        assert dialog.next_button.y() < dialog.import_button.y() < dialog.icloud_web_button.y()
        assert dialog.name.placeholderText() == 'iCloud Drive online'
    dialog.profile = {'id': 'oc_icloud', 'kind': 'iclouddrive', 'name': 'iCloud QA'}
    dialog.question({'State': '*verification-code,', 'Option': {'Name': 'config_2fa'}})
    connections.open_icloud_setup()
    assert dialog.auth_option_name == 'config_2fa'
    QTest.keyClick(dialog, Qt.Key_Escape)
    assert not dialog.isVisible()
    connections.open_icloud_setup()
    assert dialog.provider.currentData() == 'iclouddrive' and not dialog.state
    QTest.keyClick(dialog, Qt.Key_Escape)
    assert not dialog.isVisible() and not window.online_profiles
    assert not dialog.config.read_bytes()
    if os.name == 'nt':
        window.online_locations()
        assert not dialog.saved_controls.isVisible() and dialog.provider.isVisible()
        assert dialog.connection_header.isVisible()
        assert dialog.restart_button.isVisible() and dialog.cancel_button.isVisible()
        assert dialog.icloud_header.isHidden() and dialog.cancel_button.parentWidget() is dialog
        assert dialog.icloud_web_button.parentWidget() is dialog.help.parentWidget()
        connections.open_icloud_setup()
        QTest.mouseClick(dialog.cancel_button, Qt.LeftButton)
        assert not dialog.isVisible()
    connections.close()


def test_darkmode_checkbox_is_visible_and_persisted(window, app):
    from PySide6.QtWidgets import QCheckBox
    checkbox = window.findChild(QCheckBox, 'darkModeCheckbox')
    assert checkbox.isVisible()
    previous = window.dark
    checkbox.click()
    assert window.dark is not previous
    assert checkbox.isChecked() == window.dark
    assert window.settings.value('dark', type=bool) == window.dark


def test_remote_jpg_thumbnails_and_viewer_navigation(window, app, monkeypatch):
    from PySide6.QtGui import QImage, QColor
    from opencommander import filesystem
    pane = window.panes[0]
    for name, color in [('one.jpg', 'red'), ('two.JPG', 'blue')]:
        image = QImage(100, 50, QImage.Format_RGB32)
        image.fill(QColor(color))
        assert image.save(str(pane.directory / name))
    pane.remote = True
    real_remote = filesystem.remote_location
    monkeypatch.setattr(filesystem, 'remote_location', lambda path: pane.directory == path or pane.directory in path.parents or real_remote(path))
    pane.refresh()
    wait(app, lambda: pane.proxy.rowCount() == 3)
    entries = [entry for entry in pane.model.entries if entry.name == 'one.jpg']
    entry = entries[0]
    key = window.thumbnails.key(entry)
    row = pane.model.entries.index(entry)
    window.thumbnails.get(entry, pane.model, row)
    wait(app, lambda: key in window.thumbnails.cache)
    assert window.thumbnails.cache[key] is not None
    try:
        wait(app, lambda: pane.proxy.rowCount() == 3 and not pane.loading_bar.isVisible())
    except AssertionError:
        raise AssertionError((str(pane.directory), pane.proxy.rowCount(), pane.message.text(), pane.loading_bar.isVisible(), [item.name for item in pane.model.entries], len(window.tasks), window.pool.activeThreadCount()))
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
    assert ('/s' in details) == (os.name != 'nt')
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


@pytest.mark.parametrize(('language', 'stored_hint', 'changed_hint', 'changed_message'), [
    ('de', 'Leer = gespeicherte Anmeldung verwenden', 'Passwort für diese Adresse und diesen Benutzer eingeben',
     'Passwort für diese WebDAV-Adresse und diesen Benutzer eingeben.'),
    ('en', 'Leave empty to use the saved credentials', 'Enter the password for this address and user',
     'Enter the password for this WebDAV address and user.'),
])
def test_webdav_password_hint_tracks_saved_address_and_user(
        window_without_integration_scan, monkeypatch, language, stored_hint, changed_hint, changed_message):
    from opencommander import online_ui, server_connections

    window = window_without_integration_scan
    window.change_language(language)
    dialog = online_ui.OnlineDialog(window)
    dialog.provider.setCurrentIndex(dialog.provider.findData('webdav'))
    form = dialog.server_form
    address = 'https://localhost:12345/folder/'
    section, options = server_connections.settings('webdav', address, '', 'qa-user', 'password')
    profile = dict(id='oc_webdavtest', kind='webdav', name='QA WebDAV', remember_secret=True, **options)
    server_connections.write_config(dialog.config, profile['id'], section)
    form.load(profile)
    assert form.secret.placeholderText() == stored_hint

    def unexpected_call(*args, **kwargs):
        pytest.fail('An incomplete WebDAV login must not read the old password or contact the server')

    monkeypatch.setattr(server_connections, 'keyring', unexpected_call)
    monkeypatch.setattr(server_connections, 'verify_webdav', unexpected_call)
    for field, changed in ((form.host, 'https://localhost:23456/other/'), (form.user, 'other-user')):
        original = field.text()
        field.setText(changed)
        assert form.secret.placeholderText() == changed_hint
        dialog.connect_server()
        assert dialog.status.text() == changed_message
        assert not dialog.pending
        assert dict(server_connections.read_config(dialog.config)[profile['id']]) == section
        field.setText(original)
        assert form.secret.placeholderText() == stored_hint
    dialog.close()


def test_server_form_has_password_key_agent_and_saved_values(window, app):
    from opencommander.online_ui import OnlineDialog
    from opencommander.server_connections import settings, write_config
    dialog = OnlineDialog(window)
    dialog.provider.setCurrentIndex(dialog.provider.findData('sftp'))
    dialog.show()
    assert dialog.server_form.isVisible()
    assert dialog.server_form.port.text() == '22'
    from PySide6.QtWidgets import QLineEdit
    assert dialog.server_form.secret.echoMode() == QLineEdit.Password
    assert not dialog.server_form.remember.isChecked()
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
    assert dialog.server_form.port.text() == '2222'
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
    from opencommander.cloud_listing import LISTING_TIMEOUT
    from opencommander.filesystem import Entry
    state = tmp_path / 'state'; state.mkdir()
    local = tmp_path / 'local'; local.mkdir()
    profile = dict(id='oc_fixture', name='OneDrive fixture', kind='onedrive')
    root = online_ui.mount_path(state, profile['id'])
    settings = QSettings(str(state / 'settings.ini'), QSettings.IniFormat)
    import json
    settings.setValue('online_profiles', json.dumps([profile]))
    settings.setValue('pane1', str(root)); settings.setValue('pane2', str(local)); settings.sync()
    if os.name == 'nt':
        monkeypatch.setattr(online_ui, 'mount_profile', lambda main, profile, cancel: root)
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
            # Windows allows separate bounded account checks before and after the provider read.
            checks = 3 if os.name == 'nt' else 1
            patch.setattr(ui.time, 'monotonic', lambda: original_clock() + checks * LISTING_TIMEOUT + 3)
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
    app.sendPostedEvents(None, QEvent.DeferredDelete)
    assert not pane.table.findChildren(QMenu)


def test_new_text_file_menu_action_creates_file_and_supports_undo(window, app, monkeypatch):
    from PySide6.QtWidgets import QInputDialog
    assert window.actions['new_file'] in window.new_menu_button.menu().actions()
    monkeypatch.setattr(QInputDialog,'getText',lambda *a,**kw:('Notizen.txt',True))
    workers = watch_task_lifetime(monkeypatch, window.operation_pool)
    done=QSignalSpy(window.operation_finished)
    window.actions['new_file'].trigger()
    wait(app,lambda:done.count()==1)
    assert done.at(0)[0] is None
    target=window.active.directory/'Notizen.txt'
    assert target.read_bytes()==b''
    window.actions['undo'].trigger()
    wait(app,lambda:done.count()==2)
    assert not target.exists()
    assert len(workers) == 4
    wait(app, lambda: all(reference() is None for reference in workers), timeout=2)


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


def test_transfer_estimate_disappears_during_a_stall_and_returns_with_progress(window, monkeypatch):
    from types import SimpleNamespace
    from opencommander import transfers_ui

    now = [100.0]
    monkeypatch.setattr(transfers_ui, 'time', SimpleNamespace(monotonic=lambda: now[0]))
    source, target = window.panes
    job = window.engine.transfers.create([source.directory / 'Grüße.txt'], target.directory, 'keep')
    card = window.transfers.add(job)
    card.state = 'running'
    card.started = now[0] - 1.5
    card.metrics = dict(phase='copying', name='Grüße.txt', bytes_done=0, bytes_total=4096,
                        files_done=0, files_total=4)
    card.render()
    now[0] += .5
    card.metrics = dict(card.metrics, bytes_done=1024, files_done=1)
    assert 'Rest ca.' in card.render()

    now[0] += 6
    details = card.render()
    assert 'Restzeit unbekannt' in details and 'Rest ca.' not in details
    assert 'Zeit insgesamt (aktiv) 8 s' in details and '25%' in details

    now[0] += .25
    card.metrics = dict(card.metrics, bytes_done=2048, files_done=2)
    assert 'Rest ca.' in card.render()
    window.engine.transfers.delete(job['id'])


def test_transfer_verification_shows_its_own_progress_instead_of_stuck_99(window, app):
    job=window.engine.transfers.create([window.panes[0].directory/'Grüße.txt'],window.panes[1].directory,'keep')
    card=window.transfers.add(job)
    card.state='running'
    card.metrics=dict(phase='verifying',name='Grüße.txt',bytes_done=1024,bytes_total=1024,
                      files_done=1,files_total=1,verify_bytes_checked=512)
    details = card.render()
    assert 'Kopiert: 1.0 KiB / 1.0 KiB' in details
    assert 'Geprüft: 512 B / 1.0 KiB' in details
    assert card.progress.value()==50 and '50%' in card.title.text()
    assert '99%' not in card.title.text() and 'Prüfen' in card.title.text()
    window.language = 'en'
    details = card.render()
    assert 'Copied: 1.0 KiB / 1.0 KiB' in details
    assert 'Checked: 512 B / 1.0 KiB' in details
    card.state = 'blocked'
    card.error = 'History is locked'
    for language, status in [('de', 'Angehalten – Fehler · Details öffnen'),
                             ('en', 'Stopped – error · open details')]:
        window.language = language
        assert 'History is locked' in card.render()
        assert card.title.text().count(status) == 1
        assert '50%' in card.title.text() and card.progress.value() == 50
        assert not card.resume.isHidden()
    card.state = 'running'
    card.error = ''
    window.language = 'de'
    card.metrics=dict(card.metrics,verify_bytes_checked=1024);card.render()
    assert card.progress.value()==99
    card.metrics=dict(card.metrics,phase='publishing');card.render()
    assert card.progress.maximum()==0 and 'übernehmen' in card.title.text()
    card.state = 'complete'
    card.render()
    assert card.progress.value() == 100
    window.engine.transfers.delete(job['id']);card.state='cancelled'
    window.transfers.clear_completed()


def test_provider_folder_progress_uses_the_smaller_of_files_and_bytes(window):
    source, target = window.panes
    job = window.engine.transfers.create([source.directory / 'Grüße.txt'], target.directory, 'keep')
    card = window.transfers.add(job)
    card.state = 'running'
    card.metrics = dict(phase='copying', name='folder', provider_directory=True,
                        bytes_done=1048861, bytes_total=1049411, files_done=14, files_total=37)
    assert '37%' in card.render()
    assert card.progress.value() == 37

    card.metrics = dict(card.metrics, phase='verifying', bytes_done=1049411, files_done=37,
                        verify_bytes_checked=1048861, verify_files_checked=14)
    assert '14 / 37 Dateien geprüft' in card.render()
    assert card.progress.value() == 37
    card.metrics = dict(card.metrics, verify_bytes_checked=1049411, verify_files_checked=37)
    assert '99%' in card.render()
    card.state = 'complete'
    card.metrics = dict(card.metrics, phase='complete')
    assert '100%' in card.render()
    window.engine.transfers.delete(job['id'])


@pytest.mark.parametrize('format,suffix', [('ustar','.tar'),('7zip','.7z')])
def test_native_archive_opens_in_pane_and_materializes_member(window, app, format, suffix):
    import libarchive
    pane=window.panes[0]
    archive_path=pane.directory/('fixture'+suffix)
    with libarchive.file_writer(str(archive_path),format) as writer:
        writer.add_file_from_memory('folder/hello.txt',5,b'hello')
    pane.refresh()
    wait(app,lambda:any(entry.path==archive_path for entry in pane.model.entries))
    pane.open_entry(next(entry for entry in pane.model.entries if entry.path==archive_path))
    wait(app,lambda:pane.archive==archive_path and pane.proxy.rowCount()==1)
    pane.open_entry(pane.model.entries[0])
    wait(app,lambda:bool(pane.model.entries) and pane.model.entries[0].member=='folder/hello.txt')
    member=pane.model.entries[0]
    assert window.materialize(member).read_bytes()==b'hello'
    assert window.actions['extract'].isVisible()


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
    downloads = []
    def delayed(entry, target, cancel, report, **kwargs):
        downloads.append(target)
        report(entry.size // 2, entry.size)
        while not release.wait(.01):
            if cancel.is_set():
                raise RuntimeError('Cancelled')
        return original(entry, target, cancel, report, **kwargs)
    monkeypatch.setattr(media, 'download_online', delayed)
    viewer = media.MediaViewer(window, [entry], 0)
    first_frame = threading.Event()

    def record_frame(frame):
        if frame.isValid():
            first_frame.set()

    viewer.video.videoSink().videoFrameChanged.connect(record_frame)
    viewer.show()
    try:
        wait(app, lambda: viewer.download_progress.value() >= 49)
        assert not viewer.download_progress.isHidden()
        assert not viewer.cancel_download.isHidden()
        assert 'MiB' in viewer.message.text()
        assert viewer.player.source().isEmpty()
        cache = downloads[0].parent
        assert cache.is_dir()
        release.set()
        try:
            wait(app, first_frame.is_set, timeout=10)
        except AssertionError as error:
            pytest.fail(f'{error}: no decoded video frame; '
                        f'media status={viewer.player.mediaStatus().name}, '
                        f'player error={viewer.player.errorString()!r}, '
                        f'preview message={viewer.message.text()!r}')
        local = Path(viewer.player.source().toLocalFile())
        assert local.parent == cache and local.suffix == '.mp4' and local != source
        assert viewer.download_progress.isHidden()
        viewer.shutdown()
        assert not cache.exists()
    finally:
        release.set()
        viewer.close()


def test_online_video_cancel_keeps_player_empty(window, app, monkeypatch, tmp_path):
    from opencommander import media, filesystem
    monkeypatch.setattr(filesystem, 'remote_location', lambda path: True)
    downloads = []
    def blocked(entry, target, cancel, report, **_):
        downloads.append(target)
        cancel.wait(3)
        raise RuntimeError('Cancelled')
    monkeypatch.setattr(media, 'download_online', blocked)
    viewer = media.MediaViewer(window, [filesystem.Entry('blocked.mp4', tmp_path / 'blocked.mp4', False)], 0)
    viewer.show()
    wait(app, lambda: downloads)
    cache = downloads[0].parent
    assert cache.is_dir()
    viewer.cancel_download.click()
    wait(app, lambda: viewer.download_progress.isHidden())
    assert viewer.player.source().isEmpty()
    wait(app, lambda: not cache.exists())
    viewer.close()


def test_cloud_share_dialog_async_progress_result_and_cancel(window, app, monkeypatch):
    import threading
    from opencommander import cloud_actions as cloud
    from opencommander.filesystem import Entry
    profile = dict(id='oc_fixture', kind='drive', label='Fixture cloud')
    entry = Entry('folder', Path('/not-read/folder'), True)
    release = threading.Event()
    def delayed(main, profile, relative, cancel):
        while not release.wait(.01):
            if cancel.is_set():
                raise RuntimeError('Cancelled')
        return 'https://example.org/fixture-share'
    monkeypatch.setattr(cloud, 'share_link', delayed)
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
    assert 'bestehen bleiben' in cancelled.message.text() or 'leave a share' in cancelled.message.text()
    cancelled.close()
    wait(app, lambda: cancelled.cancel.is_set() and not window.tasks)
    assert cancelled.url.text() == ''
    assert 'widerrufen' in window.status.text() or 'revoke' in window.status.text()


def test_online_preview_timeout_does_not_wait_for_stalled_io(window, app, monkeypatch):
    import threading
    from opencommander import filesystem, media

    release = threading.Event()
    downloads = []

    def finish_late(entry, target, cancel, *_, **_kwargs):
        downloads.append((target, cancel))
        assert release.wait(10)
        target.write_bytes(b'Late media bytes')
        return target

    monkeypatch.setattr(filesystem, 'remote_location', lambda _: True)
    monkeypatch.setattr(media, 'download_online', finish_late)
    path = window.panes[0].directory / 'stalled.mp4'
    viewer = media.MediaViewer(window, [filesystem.Entry(path.name, path, False)], 0)
    viewer.show()
    try:
        wait(app, lambda: downloads and viewer.download_progress.isVisible())
        target, cancel = downloads[0]
        viewer.download_idle.start(1)
        wait(app, lambda: viewer.message.text() == media.ONLINE_TIMEOUT_MESSAGE)
        assert cancel.is_set() and window.tasks
        assert viewer.download_progress.isHidden() and viewer.cancel_download.isHidden()
    finally:
        release.set()
    wait(app, lambda: not window.tasks)
    assert viewer.player.source().isEmpty() and not target.parent.exists()
    assert viewer.message.text() == media.ONLINE_TIMEOUT_MESSAGE
    viewer.close()


def test_online_image_retry_after_timeout_keeps_late_result_out(window, app, monkeypatch):
    import threading
    from PySide6.QtGui import QColor, QImage
    from opencommander import filesystem, media

    started = threading.Event()
    release = threading.Event()
    attempts = []

    def image(entry, size, cancel, report, *, limit_exceeded=None):
        attempts.append((entry, cancel))
        late = len(attempts) == 1
        if late:
            started.set()
            assert release.wait(10)
        result = QImage(16, 16, QImage.Format_RGB32)
        result.fill(QColor('#b31a58' if late else '#5b43aa'))
        return result

    monkeypatch.setattr(filesystem, 'remote_location', lambda _: True)
    monkeypatch.setattr(media, 'online_image', image)
    path = window.panes[0].directory / 'retry.png'
    entry = filesystem.Entry(path.name, path, False)
    viewer = media.MediaViewer(window, [entry], 0)
    viewer.show()
    try:
        wait(app, started.is_set)
        assert viewer.retry_load.isHidden()
        viewer.download_idle.timeout.emit()
        wait(app, viewer.retry_load.isVisible)
        assert viewer.message.text() == media.ONLINE_TIMEOUT_MESSAGE
        assert attempts[0][1].is_set()
        viewer.retry_load.click()
        wait(app, lambda: not viewer.current_image.isNull())
        assert [item for item, _ in attempts] == [entry, entry]
        assert viewer.retry_load.isHidden() and viewer.message.text() == ''
        release.set()
        wait(app, lambda: not window.tasks)
        assert viewer.current_image.pixelColor(0, 0) == QColor('#5b43aa')
    finally:
        release.set()
        viewer.close()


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


def test_saved_online_place_opens_directly_without_settings(window, app, monkeypatch):
    from opencommander import online_ui, provider_mounts
    import opencommander.ui as ui
    profile = dict(id='oc_fixture', kind='drive', name='Saved cloud')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    root.mkdir(parents=True)
    window.online_profiles = [profile]
    monkeypatch.setattr(window, 'online_locations', lambda: pytest.fail('Opening must not show settings'))
    calls = []
    monkeypatch.setattr(online_ui, 'mount_profile', lambda main, row, cancel: calls.append(row['id']) or root)
    monkeypatch.setattr(ui, 'remote_location', lambda path: False)
    monkeypatch.setattr(provider_mounts, 'managed', lambda path: False)
    window.update_places()
    button = next(window.places.itemAt(i).widget() for i in range(window.places.count())
                  if window.places.itemAt(i).widget() and window.places.itemAt(i).widget().text() == profile['name'])
    button.click()
    wait(app, lambda: window.active.directory == root and not window.opening_online)
    assert calls == ['oc_fixture']
    monkeypatch.setattr(ui, 'remote_location', lambda path: path == root)
    monkeypatch.setattr(provider_mounts, 'managed', lambda path: path == root)
    window.open_online_profile(profile)
    assert not window.opening_online
    assert calls == ['oc_fixture']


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
    pane.model.replace([Entry('file.jpg', root / 'file.jpg', False), Entry('folder', root / 'folder', True)])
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


def test_sidebar_shows_unmounted_drive_mounts_and_opens_without_dialog(window, app, monkeypatch):
    from opencommander import integrations
    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()  # Keep the fake device independent of real host scans.
    mount = window.state_dir.parent / 'USB-test'
    mount.mkdir()
    device = dict(id='fixture-volume', name='Reise USB', path=None, mounted=False, kind='Drive', eject=False, unmount=False)
    mounted = dict(device, id=mount.as_uri(), volume_id=device['id'], path=str(mount), mounted=True)
    window.integration_locations = [device]
    calls = []
    monkeypatch.setattr(integrations, 'invoke', lambda action, identifier: calls.append((action, identifier)) or [mounted])
    monkeypatch.setattr(window, 'connections', lambda: pytest.fail('Must open directly'))
    window.update_places()
    button = next(window.places.itemAt(i).widget() for i in range(window.places.count())
                  if window.places.itemAt(i).widget() and window.places.itemAt(i).widget().objectName() == 'unmountedDevice')
    assert 'Reise USB' in button.text()
    button.click()
    wait(app, lambda: window.active.directory == mount and not window.opening_devices)
    assert calls == [('mount', 'fixture-volume')]
    assert 'Reise USB' in window.active.title.text()
    assert not any(window.places.itemAt(i).widget().objectName() == 'unmountedDevice'
                   for i in range(window.places.count()) if window.places.itemAt(i).widget())


def test_sidebar_mount_failure_keeps_device_and_does_not_navigate(window, app, monkeypatch):
    from opencommander import integrations
    device = dict(id='fixture-volume', name='USB fixture', path=None, mounted=False, kind='Drive')
    window.integration_locations = [device]
    original = window.active.directory
    def failed(*args):
        raise RuntimeError('Device disconnected')
    monkeypatch.setattr(integrations, 'invoke', failed)
    window.open_device(device)
    wait(app, lambda: not window.opening_devices)
    assert window.active.directory == original
    assert 'Device disconnected' in window.status.text()


def test_external_google_drive_context_and_direct_listing(window, app, monkeypatch):
    from opencommander import online_ui
    from opencommander.filesystem import Entry
    from opencommander.cloud_actions import add_cloud_actions, cloud_target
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
        return [Entry('photo.jpg', directory / 'photo.jpg', False)]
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
    share = submenu.actions()[0]
    assert share.isEnabled() == (os.name != 'nt')
    if os.name == 'nt':
        assert share.isVisible()
        website = next(action for action in submenu.actions()
                       if action.text() == 'Freigaben im Cloud-Browser verwalten …')
        assert website.isEnabled()
        from opencommander import provider_mounts

        nested_root = root / 'inner'
        nested = dict(profile, id='external_nested', kind='dropbox', name='Inner Dropbox',
                      mount_root=str(nested_root), remote_base='dropbox:fixture')
        entry = Entry('photo.jpg', nested_root / 'photo.jpg', False)
        monkeypatch.setattr(provider_mounts, '_roots', {root, nested_root})
        assert cloud_target(window, entry) is None
        window.external_cloud_profiles.append(nested)
        assert cloud_target(window, entry) == (nested, 'photo.jpg')
        pane.navigate(nested_root)
        wait(app, lambda: pane.listed_location == pane.location())
        assert calls[-1] == nested
        assert 'Inner Dropbox' in pane.title.text()


def test_folder_tree_wider_unelided_and_width_persisted(window, app):
    pane = window.panes[0]
    assert pane.tree.textElideMode() == Qt.ElideNone
    sizes = pane.tree_splitter.sizes()
    file_list_minimum = pane.tree_splitter.widget(1).minimumWidth()
    tree_space = sum(sizes) - file_list_minimum
    # A compact screen must still leave room for the file list.
    assert sizes[1] >= file_list_minimum
    if os.name == 'nt':
        assert sizes[0] == min(180, tree_space)
        assert pane.tree_splitter.handleWidth() == 8
    else:
        assert sizes[0] >= min(220, tree_space)
    pane.tree_splitter.setSizes([320, 340])
    pane.tree_splitter.splitterMoved.emit(320, 1)
    assert window.settings.value('pane1_tree_sizes') == pane.tree_splitter.sizes()


def test_external_drive_survives_failed_desktop_scan(window, app, monkeypatch):
    from opencommander import external_cloud, integrations
    wait(app, lambda: not window.integration_scanning)
    window.integration_timer.stop()
    profile = dict(id='external_fixture', kind='drive', name='Google Drive', external=True,
                   mount_root=str(window.state_dir.parent / 'drive'), config_path='/unused.conf', remote_base='gdrive:')
    def unavailable(*args, **kwargs):
        raise RuntimeError('GVFS unavailable')
    monkeypatch.setattr(integrations, 'invoke', unavailable)
    monkeypatch.setattr(external_cloud, 'discover', lambda: [profile])
    workers = watch_task_lifetime(monkeypatch, window.pool)
    window.scan_integrations()
    wait(app, lambda: not window.integration_scanning)
    assert window.external_cloud_profiles == [profile]
    assert len(workers) == 2
    wait(app, lambda: all(reference() is None for reference in workers), timeout=2)


@pytest.mark.skipif(os.name != 'nt', reason='Windows removable-volume discovery')
@pytest.mark.parametrize('kind, language, message, replacement', [
    ('USB', 'de', 'Datenträger entfernt.', None),
    ('DVD', 'en', 'Drive removed.', None),
    ('USB', 'en', 'Drive removed.', {'volume_id': 'new-volume'}),
    ('DVD', 'de', 'Datenträger entfernt.', {'media_serial': 200}),
])
def test_removed_windows_volume_restores_only_the_affected_pane(window, app, monkeypatch, tmp_path, kind, language,
                                                              message, replacement):
    from opencommander import external_cloud, integrations

    window.integration_timer.stop()
    wait(app, lambda: not window.integration_scanning)
    window.language = language
    left, right = window.panes
    previous = left.directory
    volume = tmp_path / 'drive'
    volume.mkdir()
    sibling = tmp_path / 'drive-neighbor'
    sibling.mkdir()
    left.navigate(volume)
    right.navigate(sibling)
    location = dict(id=str(volume), path=str(volume), name='QA test drive', mounted=True, kind=kind, media_serial=100)
    if kind == 'USB':
        location['volume_id'] = 'original-volume'
    window.integration_locations = [location]
    inventory = [dict(location, **replacement)] if replacement else []
    monkeypatch.setattr(integrations, 'invoke', lambda **kwargs: inventory)
    monkeypatch.setattr(external_cloud, 'discover', lambda: [])

    window.scan_integrations()
    wait(app, lambda: not window.integration_scanning)

    assert window.integration_locations == inventory
    assert left.directory == previous
    assert right.directory == sibling
    assert window.active is right
    assert window.status.text() == message


@pytest.mark.skipif(os.name != 'nt', reason='Windows removable-volume discovery')
@pytest.mark.parametrize('current_serial', [17, 19, None])
def test_windows_removable_place_checks_media_before_opening(window, app, monkeypatch, tmp_path, current_serial):
    from opencommander import integrations

    window.integration_timer.stop()
    wait(app, lambda: not window.integration_scanning)
    window.language = 'en'
    left, right = window.panes
    original = left.directory
    mount = tmp_path / 'disc'
    mount.mkdir()
    place = dict(id=str(mount), path=str(mount), name='QA disc', mounted=True, kind='DVD', media_serial=17)
    window.integration_locations = [place]
    monkeypatch.setattr(window, 'scan_integrations', lambda: None)
    requests = []

    def lookup(action, path):
        requests.append((action, path))
        return dict(place, media_serial=current_serial) if current_serial is not None else None

    monkeypatch.setattr(integrations, 'invoke', lookup)
    window.activate(left)
    window.update_places()
    next(button for button in window.place_buttons if button.text() == place['name']).click()
    wait(app, lambda: left.directory == mount or window.status.text() == 'Drive changed. Select the drive again.')

    assert requests == [('drive-location', str(mount))]
    assert left.directory == (mount if current_serial == 17 else original)
    assert right.directory == tmp_path / 'right'


@pytest.fixture
def window_without_integration_scan(request, monkeypatch):
    # These tests provide their own cloud profiles and provider responses.
    monkeypatch.setattr(MainWindow, 'scan_integrations', lambda self: None)
    return request.getfixturevalue('window')


def test_cloud_list_retains_files_on_transient_error_and_stops_retry_after_navigation(window_without_integration_scan, app, monkeypatch):
    from opencommander import online_ui
    from opencommander.cloud_listing import CloudError, CloudRows
    from opencommander.filesystem import Entry
    from PySide6.QtCore import QTimer
    import opencommander.ui as ui
    window = window_without_integration_scan
    pane = window.panes[0]
    local = pane.directory
    root = window.state_dir.parent / 'drive'
    profile = dict(id='external_fixture', kind='drive', name='Google Drive', external=True,
                   mount_root=str(root), config_path='/unused.conf', remote_base='gdrive:')
    window.external_cloud_profiles = [profile]
    monkeypatch.setattr(ui, 'remote_location', lambda path: root == path or root in path.parents)
    rows = CloudRows([Entry('photo.jpg', root / 'photo.jpg', False)])
    replies = [rows, 'cached', CloudError('Provider rate limit', True)]
    def cloud_list(*args):
        reply = replies.pop(0)
        if reply == 'cached':
            return CloudRows(rows, 'Gespeicherte Dateiliste · 5 s alt', expires_at=time.monotonic() + 300)
        if isinstance(reply, Exception):
            raise reply
        return reply
    monkeypatch.setattr(online_ui, 'list_cloud', cloud_list)
    scheduled = []
    real_single_shot = QTimer.singleShot
    def schedule_retry(delay, *args):
        if delay in (10000, 20000):
            scheduled.append((delay, args[-1]))
        else:
            real_single_shot(delay, *args)
    monkeypatch.setattr(QTimer, 'singleShot', schedule_retry)
    pane.navigate(root)
    wait(app, lambda: pane.proxy.rowCount() == 1 and not pane.loading_bar.isVisible())
    pane.refresh()
    wait(app, lambda: not pane.loading_bar.isVisible())
    assert pane.proxy.rowCount() == 1 and 'Gespeicherte Dateiliste · 5 s alt' in pane.message.text()
    assert pane.retry_loading.isVisible() and scheduled[-1][0] == 10000
    assert pane.cloud_fallback_timer.isActive()
    pane.cloud_fallback_timer.stop()
    pane.cloud_fallback_timer.timeout.emit()
    assert pane.proxy.rowCount() == 0
    expired = pane.message.text()
    assert pane.retry_loading.isVisible() and '10 s' in expired
    assert 'expired' in expired or 'abgelaufen' in expired
    assert len(replies) == 1
    scheduled[-1][1]()
    wait(app, lambda: not pane.loading_bar.isVisible())
    assert pane.proxy.rowCount() == 0 and 'Provider rate limit' in pane.message.text()
    assert scheduled[-1][0] == 20000
    pane.navigate(local)
    wait(app, lambda: getattr(pane, 'listed_location', None) == pane.location())
    scheduled[-1][1]()
    assert pane.directory == local and not pane.loading_bar.isVisible()


def test_onedrive_place_reopen_uses_existing_listing_retry_deadline(window_without_integration_scan, app, monkeypatch):
    from types import SimpleNamespace
    from opencommander import cloud_listing, online_ui, ui

    window = window_without_integration_scan
    left, right = window.panes
    root = window.state_dir.parent / 'onedrive'
    profile = dict(id='qa_onedrive', kind='onedrive', name='QA OneDrive', external=True,
                   mount_root=str(root), config_path=str(root.parent / 'qa.conf'), remote_base='qa_onedrive:')
    window.external_cloud_profiles = [profile]
    monkeypatch.setattr(ui, 'remote_location', lambda path: path == root)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'fixture-rclone')
    clock = [100.0]
    monkeypatch.setattr(cloud_listing, 'time', SimpleNamespace(monotonic=lambda: clock[0]))
    monkeypatch.setattr(ui, 'time', SimpleNamespace(monotonic=lambda: clock[0], time=time.time,
                                                  monotonic_ns=time.monotonic_ns))

    calls = []
    def query(command, *_):
        calls.append((command[4], clock[0]))
        if len(calls) == 2:
            raise cloud_listing.CloudError('Temporary provider error', retryable=True, cooldown=10)
        name = 'Old.txt' if len(calls) == 1 else 'New.txt'
        return [{'Name': name, 'IsDir': False, 'ID': name}]

    monkeypatch.setattr(cloud_listing, 'query', query)
    window.update_places()
    button = next(button for button in window.place_buttons if button.toolTip().splitlines()[0] == str(root))
    window.activate(left)
    left.navigate(root)
    wait(app, lambda: [row.name for row in left.model.entries] == ['Old.txt'])
    clock[0] = 101.0
    left.refresh()
    wait(app, lambda: 'Temporary provider error' in left.message.text())
    assert '10 s' in left.message.text()
    snapshot = next(iter(window.cloud_listings.cache.values()))

    clock[0] = 108.0
    window.activate(right)
    button.click()
    wait(app, lambda: 'Temporary provider error' in right.message.text())
    assert [row.name for row in right.model.entries] == ['Old.txt']
    assert snapshot.checked_at.isoformat(sep=' ', timespec='seconds') in right.message.text()
    assert calls == [('qa_onedrive:', 100.0), ('qa_onedrive:', 101.0)]
    assert '3 s / Retrying' in right.message.text()

    clock[0] = 111.0
    right.refresh()
    wait(app, lambda: [row.name for row in right.model.entries] == ['New.txt'])
    assert 'Cached listing' not in right.message.text()
    assert calls == [('qa_onedrive:', 100.0), ('qa_onedrive:', 101.0), ('qa_onedrive:', 111.0)]


@pytest.mark.parametrize('detail', ['trust token expired, please reauth', 'requestPCS: missing PCS cookies'])
def test_saved_icloud_listing_opens_repair_for_affected_profile(window_without_integration_scan, app, monkeypatch, detail):
    from opencommander import online_ui, ui
    from opencommander.cloud_listing import CloudRows, provider_error
    from opencommander.filesystem import Entry
    window = window_without_integration_scan
    saved = dict(id='oc_icloud', kind='iclouddrive', name='Saved iCloud fixture')
    other = dict(id='oc_other', kind='dropbox', name='Independent cloud fixture')
    window.online_profiles = [other, saved]
    mount = online_ui.mount_path(window.state_dir, saved['id'])
    mount.mkdir(parents=True)
    monkeypatch.setattr(ui, 'remote_location', lambda path: path == mount)
    def read_fixture(*args):
        if expired:
            raise provider_error(detail, provider_kind='iclouddrive')
        return CloudRows([Entry('fixture.txt', mount / 'fixture.txt', False)])
    expired = False
    monkeypatch.setattr(online_ui, 'list_cloud', read_fixture)
    for pane in window.panes:
        pane.navigate(mount)
    wait(app, lambda: all(pane.proxy.rowCount() == 1 for pane in window.panes))
    expired = True
    for pane in window.panes:
        pane.refresh()
    wait(app, lambda: all(pane.retry_loading.isVisible() for pane in window.panes))
    for pane in window.panes:
        assert pane.proxy.rowCount() == 0
        assert 'Verbindung reparieren' in pane.retry_loading.text()
    window.panes[0].retry_loading.click()
    dialog = window.online_dialog
    assert dialog.isVisible()
    assert dialog.saved.currentData() == saved
    assert dialog.provider.currentData() == 'iclouddrive'
    assert dialog.next_button.text() == 'Erneut anmelden'
    QTest.keyClick(dialog, Qt.Key_Escape)
    assert not dialog.isVisible()
    assert all(pane.retry_loading.isVisible() for pane in window.panes)
    assert window.online_profiles == [other, saved]


@pytest.mark.parametrize(('language', 'required', 'connected', 'notice'), [
    ('de', 'Erneut anmelden bei Testablage', 'Verbunden: Testablage', 'Unter Einstellungen → Online-Orte'),
    ('en', 'Sign in again to Testablage', 'Connected: Testablage', 'Settings → Online locations'),
])
def test_online_footer_reflects_listing_authentication(window_without_integration_scan, app, monkeypatch,
                                                     language, required, connected, notice):
    from opencommander import online_ui, ui
    from opencommander.cloud_listing import CloudRows, provider_error
    from opencommander.filesystem import Entry

    window = window_without_integration_scan
    window.change_language(language)
    profile = dict(id='oc_fixture', kind='dropbox', name='Testablage')
    other = dict(id='oc_other', kind='dropbox', name=profile['name'])
    window.online_profiles = [profile, other]
    mount = online_ui.mount_path(window.state_dir, profile['id'])
    mount.mkdir(parents=True)
    monkeypatch.setattr(ui, 'remote_location', lambda path: path == mount)

    def list_fixture(*args):
        if expired:
            raise provider_error('invalid_access_token')
        return CloudRows([Entry('file.txt', mount / 'file.txt', False)])

    expired = False
    monkeypatch.setattr(online_ui, 'list_cloud', list_fixture)
    window.show_online_connected(other)
    for pane in window.panes:
        pane.navigate(mount)
    wait(app, lambda: all(pane.proxy.rowCount() == 1 for pane in window.panes))
    expired = True
    window.refresh_all()
    wait(app, lambda: all(pane.repair_profile for pane in window.panes))
    assert window.status.text() == connected  # Same display name, different place.

    window.show_online_connected(profile)
    window.refresh_all()
    wait(app, lambda: all(pane.repair_profile for pane in window.panes))
    assert all(notice in pane.message.text() and ' / ' not in pane.message.text() for pane in window.panes)
    assert window.status.text() == required

    expired = False
    left = window.panes[0]
    left.refresh()
    wait(app, lambda: left.proxy.rowCount() == 1)
    assert window.status.text() == required  # The other pane still has the authentication error.
    window.refresh_all()
    wait(app, lambda: all(pane.proxy.rowCount() == 1 for pane in window.panes))
    assert window.status.text() == connected

    expired = True
    window.status.setText('File operation in progress')
    window.refresh_all()
    wait(app, lambda: all(pane.repair_profile for pane in window.panes))
    assert window.status.text() == 'File operation in progress'


def test_google_oauth_fields_are_provider_specific_and_stay_out_of_profile_settings(window, app, monkeypatch):
    from opencommander import online_ui, public_oauth
    from PySide6.QtWidgets import QLineEdit
    # Exercise the unbundled-client flow independently of publisher build assets.
    monkeypatch.setattr(public_oauth, 'bundled_client', lambda: None)
    window.online_locations()
    dialog = window.online_dialog
    assert dialog.google_client_id.isHidden()
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    assert not dialog.google_client_id.isHidden()
    assert dialog.google_client_secret.echoMode() == QLineEdit.Password
    assert '2026' in dialog.help.text()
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


def test_close_saves_current_and_queued_copies_for_restart(window, app):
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
    saved = window.engine.transfers.jobs()
    assert len(saved) == 2
    if os.name == 'nt':
        assert all(job['status'] == 'paused' and job['manual_pause'] for job in saved)
    restarted = MainWindow(state, source.directory, destination)
    restarted.show()
    try:
        if os.name == 'nt':
            wait(app, lambda: len(restarted.transfers.cards) == 2)
            assert not restarted.busy
            assert not (destination / first.name).exists()
            assert not (destination / second.name).exists()
            assert all(card.state == 'paused' for card in restarted.transfers.cards.values())
            restarted.resume_button.click()
        wait(app, lambda: not restarted.busy and not restarted.engine.transfers.jobs(), timeout=10)
        assert (destination / first.name).read_bytes() == first.read_bytes()
        assert (destination / second.name).read_text() == 'queued copy'
        assert not list(destination.glob('.OpenCommanderTransfer-*'))
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible(), timeout=10)
        restarted.deleteLater()


@pytest.mark.parametrize('storage_failure', [False, True], ids=['normal-startup', 'retry-full-storage'])
def test_explicit_pause_remains_paused_across_restart(window, app, monkeypatch, storage_failure):
    import errno
    import sqlite3
    import threading
    source, target = window.panes
    file = source.directory / 'paused.bin'
    content = b'x' * (3 * 1024**2)
    file.write_bytes(content)
    entered = threading.Event()
    engine = window.engine
    copy_file = engine.copy_file
    def wait_for_pause(src, dst):
        def notify(count, name):
            entered.set()
            assert engine.cancel.wait(8)
        engine.progress = notify
        return copy_file(src, dst)
    monkeypatch.setattr(engine, 'copy_file', wait_for_pause)
    window.transfer(paths=[file], directory=target.directory)
    wait(app, entered.is_set)
    window.pause_button.click()
    wait(app, lambda: not window.busy)
    saved, = engine.transfers.jobs()
    assert saved['status'] == 'paused' and saved['manual_pause']
    payload = Path(saved['roots'][0]['staging']) / 'payload'
    partial_size = payload.stat().st_size
    assert partial_size == 1024**2

    window.close()
    wait(app, lambda: not window.isVisible())
    if storage_failure:
        full = threading.Event()
        full.set()
        connect = sqlite3.connect
        queue_path = window.engine.transfers.path

        def connect_to_queue(path, *args, **kwargs):
            if path == queue_path and full.is_set():
                raise OSError(errno.ENOSPC, 'Test queue storage is full')
            return connect(path, *args, **kwargs)

        monkeypatch.setattr(sqlite3, 'connect', connect_to_queue)

    restarted = MainWindow(window.state_dir, source.directory, target.directory)
    restarted.show()
    try:
        if storage_failure:
            retry = restarted.transfer_retry_button
            assert retry.isVisible()
            message = restarted.transfer_storage_message()
            assert message in restarted.status.text() and retry.toolTip() == message
            assert 'Test queue storage is full' not in restarted.status.text()
            assert saved['id'] not in restarted.transfers.cards
            retry.click()
            assert not retry.isEnabled()
            wait(app, retry.isEnabled)
            assert retry.isVisible() and saved['id'] not in restarted.transfers.cards
            assert restarted.status.text() == message
            assert payload.stat().st_size == partial_size
            full.clear()
            retry.click()
            wait(app, lambda: not retry.isVisible())
        wait(app, lambda: saved['id'] in restarted.transfers.cards)
        card = restarted.transfers.cards[saved['id']]
        assert card.state == 'paused' and card.resume.isEnabled()
        assert restarted.engine.transfers.get(saved['id'])['status'] == 'paused'
        assert not restarted.busy and payload.stat().st_size == partial_size
        assert not (target.directory / file.name).exists()
        card.resume.click()
        wait(app, lambda: not restarted.busy and not restarted.engine.transfers.jobs())
        assert (target.directory / file.name).read_bytes() == content
        assert len(restarted.engine.history) == 1
    finally:
        restarted.close()
        wait(app, lambda: not restarted.isVisible())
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


@pytest.mark.skipif(os.name != 'nt', reason='Windows OneDrive target cache')
@pytest.mark.parametrize('files,expected_done', [(2, 1), (1, 0)])
def test_interrupted_onedrive_job_waits_for_resume_and_shows_confirmed_files(window, app, monkeypatch,
                                                                           files, expected_done):
    import stat

    left, right = (pane.directory for pane in window.panes)
    original = left / 'Grüße.txt'
    size = 1024 * 1024
    store = window.engine.transfers
    job = store.create([original], right, 'keep')
    job.update(status='running', onedrive_cache=True, has_directories=files > 1,
               roots=[dict(source=str(original), status='copying', size=files * size, files=files)],
               progress=dict(phase='downloading_onedrive', name=original.name,
                             bytes_done=size, bytes_total=size * files,
                             files_done=files, files_total=files, download_bytes=500000))
    store.save(job)
    store.checkpoint(job['id'], 0, 'first' if files > 1 else '.',
                     dict(complete=True, source=[stat.S_IFREG, size, 0]))
    if files > 1:
        store.checkpoint(job['id'], 0, 'second', dict(complete=False, source=[stat.S_IFREG, size, 0]))
    calls = []
    monkeypatch.setattr(window, 'run_copy_job', lambda *args: calls.append(args))
    window.transfers.restore(automatic=True)
    app.processEvents()
    saved = store.get(job['id'])
    assert saved['status'] == 'paused' and saved['manual_pause']
    assert saved['progress']['bytes_done'] == size
    assert saved['progress']['files_done'] == expected_done
    assert 'download_bytes' not in saved['progress']
    card = window.transfers.cards[job['id']]
    assert card.state == 'paused' and card.progress.value() < 100
    assert not calls and not window.engine.history
    store.delete(job['id'])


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
    window.transfers.set_parallel_limit(2)
    ticks = []
    steps = []
    timer = QTimer(window)
    timer.setInterval(10)
    timer.setTimerType(Qt.TimerType.PreciseTimer)
    timer.timeout.connect(lambda: ticks.append(time.perf_counter()))
    timer.start()
    try:
        # Measure from before the first input until after the last one. Give
        # Qt a turn between inputs that a user would send separately.
        wait(app, lambda: len(ticks) >= 2)
        steps.append((time.perf_counter(), 'queue first transfer'))
        window.transfer(paths=[first], directory=target.directory)
        app.processEvents()
        steps.append((time.perf_counter(), 'queue second transfer'))
        window.transfer(paths=[second], directory=target.directory)
        steps.append((time.perf_counter(), 'wait for both transfers to start'))
        wait(app, lambda: all(event.is_set() for event in entered.values()))
        steps.append((time.perf_counter(), 'toggle transfer details and pause first job'))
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
        app.processEvents()
        QTest.mouseClick(one.minimize, Qt.LeftButton)
        assert one.route.isVisible() and one.details.isVisible()
        app.processEvents()
        QTest.mouseClick(one.pause, Qt.LeftButton)
        assert one.state == 'pausing' and one.engine.pause.is_set() and one.engine.cancel.is_set()
        assert not two.engine.cancel.is_set()
        assert 'warte' in one.title.text() or 'waiting' in one.title.text()
        app.processEvents()
        steps.append((time.perf_counter(), 'open Settings / Locations'))
        window.location_settings()
        assert window.location_settings_dialog.isVisible()
        app.processEvents()
        steps.append((time.perf_counter(), 'close Settings / Locations'))
        window.location_settings_dialog.close()
        app.processEvents()
        steps.append((time.perf_counter(), 'navigate to the other directory'))
        source.navigate(target.directory)
        steps.append((time.perf_counter(), 'wait for GUI heartbeats'))
        previous_ticks = len(ticks)
        wait(app, lambda: len(ticks) >= previous_ticks + 2)
        start, end = max(zip(ticks, ticks[1:]), key=lambda interval: interval[1] - interval[0])
        gap = end - start
        steps.append((time.perf_counter(), 'heartbeat check finished'))
        overlapping = [(name, after - before) for (before, name), (after, _) in zip(steps, steps[1:])
                       if before < end and after > start]
        assert gap < .5, f'GUI heartbeat gap {gap:.3f}s; overlapping steps: {overlapping}'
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


def test_parallel_selector_changes_capacity_without_interrupting_running_jobs(window, app, monkeypatch):
    import threading
    from opencommander.operations import FileEngine

    source, target = window.panes
    files = [source.directory / f'capacity-{number}.bin' for number in range(5)]
    tokens = {file.name: (threading.Event(), threading.Event()) for file in files}
    for number, file in enumerate(files):
        file.write_bytes(bytes([number]) * 1000)

    original = FileEngine.copy_file

    def held_copy(engine, src, dst):
        if src.name in tokens and engine.resuming_copy:
            started, release = tokens[src.name]
            started.set()
            assert release.wait(15)
        return original(engine, src, dst)

    monkeypatch.setattr(FileEngine, 'copy_file', held_copy)
    transfers = window.transfers
    QTest.mouseClick(transfers.parallel.button(1), Qt.LeftButton)
    assert transfers.parallel_label.text() == 'Parallel: 0/1'
    assert transfers.parallel_label.isVisible()
    try:
        for file in files:
            window.transfer(paths=[file], directory=target.directory)
        wait(app, lambda: tokens[files[0].name][0].is_set())
        assert transfers.parallel_label.text() == 'Parallel: 1/1'
        assert not any(tokens[file.name][0].is_set() for file in files[1:])

        QTest.mouseClick(transfers.parallel.button(4), Qt.LeftButton)
        wait(app, lambda: all(tokens[file.name][0].is_set() for file in files[:4]))
        assert transfers.parallel_label.text() == 'Parallel: 4/4'
        assert not tokens[files[4].name][0].is_set()

        QTest.mouseClick(transfers.parallel.button(2), Qt.LeftButton)
        assert transfers.parallel_label.text() == 'Parallel: 4/2'
        assert all(not card.engine.cancel.is_set() for card in transfers.active.values())
        for number in range(2):
            tokens[files[number].name][1].set()
            wait(app, lambda: len(transfers.active) == 3 - number)
            assert not tokens[files[4].name][0].is_set()

        tokens[files[2].name][1].set()
        wait(app, lambda: tokens[files[4].name][0].is_set())
        assert transfers.parallel_label.text() == 'Parallel: 2/2'
        assert window.settings.value('transfer_parallel', type=int) == 2
    finally:
        for _, release in tokens.values():
            release.set()
    wait(app, lambda: not window.busy)
    assert transfers.parallel_label.text() == 'Parallel: 0/2'
    for file in files:
        assert (target.directory / file.name).read_bytes() == file.read_bytes()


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
    window.transfers.set_parallel_limit(2)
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
    window.transfers.set_parallel_limit(2)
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
    window.transfers.set_parallel_limit(2)
    for file in files:
        window.transfer(paths=[file], directory=target.directory)
    wait(app, lambda: all(event.is_set() for event in entered))
    minimized = next(iter(window.transfers.cards.values()))
    minimized.minimize.setChecked(True)
    minimized_id = minimized.job['id']
    window.close()
    wait(app, lambda: not window.isVisible(), timeout=10)
    saved = window.engine.transfers.jobs()
    assert len(saved) == 2
    assert all(job['status'] == 'paused' for job in saved)
    if os.name == 'nt':
        assert all(job['manual_pause'] for job in saved)
    monkeypatch.setattr(FileEngine, 'copy_file', original)
    restored = MainWindow(window.state_dir, source.directory, target.directory)
    restored.show()
    try:
        assert restored.transfers.parallel.checkedId() == 2
        wait(app, lambda: minimized_id in restored.transfers.cards)
        assert restored.transfers.cards[minimized_id].minimize.isChecked()
        if os.name == 'nt':
            assert not restored.busy
            assert all(card.state == 'paused' for card in restored.transfers.cards.values())
            assert not any((target.directory / file.name).exists() for file in files)
            restored.resume_button.click()
        wait(app, lambda: not restored.busy and not restored.engine.transfers.jobs(), timeout=10)
        assert all((target.directory / file.name).read_bytes() == file.read_bytes() for file in files)
    finally:
        restored.close()
        wait(app, lambda: not restored.isVisible(), timeout=10)
        restored.deleteLater()


def test_transfer_resource_checks_never_probe_provider_paths(tmp_path, monkeypatch):
    import opencommander.filesystem as fs
    from opencommander.provider_mounts import mount_namespace_path
    from opencommander.transfers_ui import resources, conflicts
    from desktop_test_support import directory_alias
    remote = tmp_path / 'provider'
    remote.mkdir()
    monkeypatch.setattr(fs, 'remote_location', lambda path: mount_namespace_path(path).is_relative_to(remote))
    if os.name == 'nt':
        from opencommander import provider_mounts
        monkeypatch.setattr(provider_mounts, '_roots', {remote})
    probe = Path.is_symlink
    def local_only(path):
        assert not fs.remote_location(path), 'GUI must not stat a provider'
        return probe(path)
    monkeypatch.setattr(Path, 'is_symlink', local_only)
    alias = tmp_path / 'alias'
    copy = dict(sources=[str(remote / 'source')], directory=str(tmp_path / 'destination'))
    move = dict(sources=[str(alias / 'source')], directory=str(tmp_path / 'other'), move=True)
    with directory_alias(alias, remote):
        assert conflicts(resources(copy), resources(move))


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
    window.transfers.set_parallel_limit(2)
    window.transfer(paths=[file], directory=target.directory)
    wait(app, entered.is_set)
    card = next(iter(window.transfers.cards.values()))
    card.pause.click()
    wait(app, lambda: not window.busy)
    monkeypatch.setattr(FileEngine, 'copy_file', original)
    window.transfer(True, paths=[file], directory=other)
    move = next(card for card in window.transfers.cards.values() if card.job.get('move'))
    assert move.state == 'waiting' and not window.busy and file.exists()
    window.transfer(True, paths=[file], directory=other)
    assert len(window.operation_queue) == 1 and move.state == 'waiting'
    assert window.status.text() == move.title.text()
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


@pytest.mark.skipif(os.name != 'nt', reason='Windows mounted pCloud aliases')
def test_pcloud_trash_reserves_mounted_aliases(window, app, monkeypatch, tmp_path):
    from threading import Event
    from types import SimpleNamespace
    from opencommander import cloud_trash, provider_mounts
    from opencommander.transfers_ui import conflicts

    mounted = tmp_path / 'external mount'
    mounted.mkdir()
    monkeypatch.setattr(provider_mounts, '_roots', {mounted})
    direct = tmp_path / 'direct provider' / 'file.txt'
    destination = window.panes[1].directory
    prior = window.engine.transfers.create([mounted / 'earlier.txt'], destination, 'keep')
    prior.update(status='paused', manual_pause=True)
    window.engine.transfers.save(prior)
    card = window.transfers.add(prior)
    launched = Event()
    release = Event()

    def fake_remove(main, engine, selections):
        launched.set()
        assert release.wait(12)
        return dict(records=[])

    def copy(path, content):
        path.write_bytes(content)
        job = window.engine.transfers.create([path], destination, 'keep')
        window.transfers.submit(job['id'])
        return window.transfers.cards[job['id']]

    monkeypatch.setattr(cloud_trash, 'move_to_trash', fake_remove)
    selection = SimpleNamespace(profile={'kind': 'pcloud'})
    finished = []
    try:
        window.run_trash([direct], lambda value, error: finished.append(error), selections=[(selection, None)])
        assert not launched.is_set()
        assert len(window.operation_queue) == 1
        action = window.operation_queue[0][0]
        assert conflicts(action.reserved, card.reserved)
        overlap = copy(mounted / 'same-object.txt', b'alias source')
        first = copy(tmp_path / 'independent-before.txt', b'first local copy')
        wait(app, lambda: first.state == 'complete')
        assert overlap.state == 'waiting' and not launched.is_set()
        assert (destination / 'independent-before.txt').read_bytes() == b'first local copy'

        card.state = 'cancelled'
        window.engine.transfers.delete(prior['id'])
        window.transfers.pump()
        wait(app, launched.is_set)
        second = copy(tmp_path / 'independent-during.txt', b'second local copy')
        wait(app, lambda: second.state == 'complete')
        assert overlap.state == 'waiting' and not finished
        assert (destination / 'independent-during.txt').read_bytes() == b'second local copy'
        assert not (destination / 'same-object.txt').exists()
    finally:
        release.set()
    wait(app, lambda: bool(finished) and overlap.state == 'complete')
    assert finished == [None] and (destination / 'same-object.txt').read_bytes() == b'alias source'


@pytest.mark.skipif(os.name != 'nt', reason='Windows mounted pCloud aliases')
@pytest.mark.parametrize('queued', (False, True))
def test_pcloud_trash_reserves_alias_detected_after_submission(window, app, monkeypatch, tmp_path, queued):
    from threading import Event
    from types import SimpleNamespace
    from opencommander import cloud_trash, external_cloud, integrations, provider_mounts

    window.integration_timer.stop()
    wait(app, lambda: not window.integration_scanning)
    mount = tmp_path / 'new mount'
    mount.mkdir()
    source = mount / 'same-object.txt'
    source.write_bytes(b'newly detected alias')
    destination = window.panes[1].directory
    monkeypatch.setattr(provider_mounts, '_roots', set())
    launched, release = Event(), Event()

    if queued:
        original_mount = tmp_path / 'original mount'
        original_mount.mkdir()
        provider_mounts.register(original_mount)
        prior = window.engine.transfers.create([original_mount / 'earlier.txt'], destination, 'keep')
        prior.update(status='paused', manual_pause=True)
        window.engine.transfers.save(prior)
        previous = window.transfers.add(prior)

    def fake_remove(*_):
        launched.set()
        assert release.wait(20)
        return dict(records=[])

    def discover():
        provider_mounts.register(mount)
        return []

    monkeypatch.setattr(cloud_trash, 'move_to_trash', fake_remove)
    monkeypatch.setattr(external_cloud, 'discover', discover)
    monkeypatch.setattr(integrations, 'invoke', lambda **_: [])
    monkeypatch.setattr(window, 'update_places', lambda: None)
    direct = tmp_path / 'direct provider' / 'file.txt'
    selection = SimpleNamespace(profile={'kind': 'pcloud'})
    try:
        window.run_trash([direct], selections=[(selection, None)])
        if queued:
            assert not launched.is_set()
        else:
            wait(app, launched.is_set)
        window.scan_integrations()
        wait(app, lambda: not window.integration_scanning)
        job = window.engine.transfers.create([source], destination, 'keep')
        window.transfers.submit(job['id'])
        card = window.transfers.cards[job['id']]
        assert card.state == 'waiting'
        assert not (destination / source.name).exists()
        unrelated = tmp_path / 'independent.txt'
        unrelated.write_bytes(b'independent copy')
        other = window.engine.transfers.create([unrelated], destination, 'keep')
        window.transfers.submit(other['id'])
        wait(app, lambda: window.transfers.cards[other['id']].state == 'complete')
        assert (destination / unrelated.name).read_bytes() == unrelated.read_bytes()
        if queued:
            previous.state = 'cancelled'
            window.engine.transfers.delete(prior['id'])
            window.transfers.pump()
            wait(app, launched.is_set)
            assert card.state == 'waiting'
    finally:
        release.set()
    wait(app, lambda: card.state == 'complete')
    assert (destination / source.name).read_bytes() == source.read_bytes()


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
    source = window.panes[0].directory / 'Grüße.txt'
    window.engine.transfer([source], window.panes[1].directory)
    window.reload_history()
    assert window.history_dirty
    assert window.history_list.count() == 0
    window.history_dock.show()
    app.processEvents()
    assert not window.history_dirty
    assert window.history_list.count() == 1
    assert window.history_list.itemWidget(window.history_list.item(0)) is not None


def test_independent_removal_runs_during_copy_and_preserves_worker_state(window, app, monkeypatch):
    import threading
    from opencommander.operations import FileEngine
    from opencommander.cloud_listing import CloudListings
    source, target = window.panes
    file = source.directory / 'Grüße.txt'
    removed = source.directory / 'remove.txt'
    removed.write_text('recover this independently')
    entered, release = threading.Event(), threading.Event()
    original = FileEngine.copy_file
    def copying(engine, src, dst):
        if src == file:
            entered.set()
            # Keep the real copy paused until the test has checked the concurrent removal.
            release.wait()
        return original(engine, src, dst)
    monkeypatch.setattr(FileEngine, 'copy_file', copying)
    window.cloud_listings = CloudListings()
    try:
        window.transfer(paths=[file], directory=target.directory)
        wait(app, entered.is_set)
        window.run_trash([removed])
        wait(app, lambda: not window.transfers.generic_running)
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


def test_large_history_creates_only_visible_cards_and_releases_old_cards(window, app):
    original = window.engine.history[:]
    window.engine.history[:] = [dict(id=f'fixture-{i}', label='copy', time=1700000000+i,
                                    records=[], inputs=[]) for i in range(1000)]
    try:
        window.reload_history()
        window.history_dock.show()
        wait(app, lambda: bool(window.history_cards))
        assert window.history_list.count() == 1000
        assert len(window.history_cards) <= 6
        item = window.history_list.item(900)
        window.history_list.scrollToItem(item)
        window.load_history_previews()
        wait(app, lambda: 900 in window.history_cards)
        assert len(window.history_cards) <= 6
        assert 0 not in window.history_cards
        from opencommander.history_ui import HistoryCard
        app.sendPostedEvents(None, QEvent.DeferredDelete)
        assert len(window.history_list.findChildren(HistoryCard)) <= 6
    finally:
        window.engine.history[:] = original
        window.reload_history()


def test_failed_online_disconnect_releases_scheduler_in_gui_thread(window, app, monkeypatch):
    from types import SimpleNamespace
    from PySide6.QtCore import QThread
    from opencommander import online_ui
    profile = dict(id='oc_disconnect_fixture', kind='dropbox', name='Fixture')
    window.online_profiles = [profile]
    dialog = online_ui.OnlineDialog(window)
    monkeypatch.setattr(online_ui, 'remote_location', lambda _: True)
    observed = []
    if os.name == 'nt':
        from opencommander import windows_mounts

        native_unmount = windows_mounts.unmount
        def unmount(root):
            observed.append((QThread.currentThread(), window.busy))
            return native_unmount(root)
        monkeypatch.setattr(windows_mounts, 'unmount', unmount)
        expected = 'Disconnect external mounts'
    else:
        def unmount(*args, **kwargs):
            observed.append((QThread.currentThread(), window.busy))
            return SimpleNamespace(returncode=1)
        monkeypatch.setattr(online_ui.shutil, 'which', lambda _: '/fixture/fusermount3')
        monkeypatch.setattr(online_ui.subprocess, 'run', unmount)
        expected = 'nicht getrennt'
    dialog.disconnect_saved()
    wait(app, lambda: not dialog.pending)
    assert observed[0][0] != app.thread() and observed[0][1]
    assert not window.busy
    assert expected in dialog.status.text()
    dialog.close()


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
    def removing(engine, paths):
        entered.set()
        assert release.wait(5)
        return original(engine, paths)
    monkeypatch.setattr(FileEngine, 'trash', removing)
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)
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


def test_online_place_icons_keep_names_and_unavailable_order(window, app, monkeypatch, tmp_path):
    from opencommander.online_ui import mount_path
    profiles = [dict(id='oc_' + str(index), name=name, kind=kind)
                for index, (name, kind) in enumerate([
                    ('OneDrive Nikki', 'onedrive'), ('Drive Reisen', 'drive'),
                    ('Dropbox Fotos', 'dropbox'), ('iCloud', 'iclouddrive'),
                    ('QA WebDAV', 'webdav')])]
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

    window.online_locations()
    dialog = window.online_dialog
    webdav_kind = dialog.provider.findData('webdav')
    webdav_saved = dialog.saved.findData(profiles[-1])
    assert webdav_kind >= 0 and webdav_saved >= 0
    assert not dialog.provider.itemIcon(webdav_kind).isNull()
    assert not dialog.saved.itemIcon(webdav_saved).isNull()
    dialog.close()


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
            assert point == QPoint(2, 2)
        def deleteLater(self):
            captured['released'] = True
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
    assert captured['released']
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
        if os.name == 'nt':
            assert '/s' not in card.details.text()
        else:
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


def test_history_translates_saved_undo_conflict_without_rewriting_it():
    from opencommander.history_ui import describe

    details = dict(code='source_occupied', path='QA/Résumé.txt')
    operation = dict(records=[], undo_error=details)
    assert describe(operation) == 'Rückgängig gestoppt. Der ursprüngliche Pfad ist belegt.\nQA/Résumé.txt'
    assert describe(operation, False) == 'Undo stopped. The original path is occupied.\nQA/Résumé.txt'
    assert operation['undo_error'] == details
    assert describe(dict(records=[])) == ''
    assert describe(dict(records=[], undo_error={'code': [], 'path': 'unknown'})) == ''


@pytest.mark.skipif(os.name != 'nt', reason='Windows history card')
@pytest.mark.parametrize('language, message', [
    ('de', 'Rückgängig gestoppt. Die Zieldatei wurde geändert oder konnte nicht geprüft werden.'),
    ('en', 'Undo stopped. The destination changed or could not be verified.'),
])
def test_windows_history_card_exposes_saved_destination_conflict(window, language, message):
    from PySide6.QtWidgets import QLabel
    from opencommander.history_ui import HistoryCard

    window.language = language
    details = dict(code='destination_changed', path=str(window.panes[1].directory / 'QA.txt'))
    operation = dict(id='qa', label='copy', time=0, records=[], undo_error=details)
    card = HistoryCard(window, operation)
    try:
        status = card.findChild(QLabel, 'historyStatus')
        assert message in status.text() and status.wordWrap()
        assert details['path'] not in status.text()
        assert details['path'] in card.details.toPlainText() and card.details.isHidden()
    finally:
        card.close()


def test_help_is_nonmodal_reused_and_links_to_offline_chapter(window, app, monkeypatch):
    from opencommander import help_ui
    opened = []
    monkeypatch.setattr(help_ui.QDesktopServices, 'openUrl', lambda url: opened.append(url) or True)
    window.help()
    dialog = window.help_dialog
    assert dialog.isVisible() and not dialog.isModal()
    window.help()
    assert window.help_dialog is dialog
    dialog.buttons['uebertragungen'].click()
    assert opened[-1].isLocalFile()
    assert opened[-1].fragment() == 'uebertragungen'
    assert Path(opened[-1].toLocalFile()).is_file()
    monkeypatch.setattr(help_ui, 'handbook_path', lambda: window.state_dir / 'missing.html')
    dialog.retranslate()
    assert not dialog.buttons['anfang'].isEnabled()
    assert 'fehlt' in dialog.notice.text() if window.language == 'de' else 'missing' in dialog.notice.text()
    assert 'F5 / F6' in dialog.shortcuts.toPlainText()
    dialog.online_help_button.click()
    platform = 'windows' if sys.platform == 'win32' else 'linux'
    assert opened[-1].toString() == f'https://opencommander.top/docs/#{platform}'
    dialog.more_apps_button.click()
    assert opened[-1].toString() == 'https://haenggi.vip/'
    dialog.close()


def test_handbook_path_in_portable_installation(tmp_path, monkeypatch):
    from opencommander import help_ui
    monkeypatch.setattr(help_ui.sys, 'frozen', True, raising=False)
    monkeypatch.setattr(help_ui.sys, 'executable', str(tmp_path / 'opencommander'))
    assert help_ui.handbook_path() == tmp_path / 'docs/handbuch/index.html'


def test_help_search_filters_chapters_and_shortcuts(window):
    window.change_language('en')
    window.help()
    dialog = window.help_dialog
    assert dialog.search.accessibleName() == 'Search help'
    dialog.search.setText('F2')
    assert dialog.shortcuts.isVisible()
    assert 'Rename the selected file' in dialog.shortcuts.toPlainText()
    assert 'F5 / F6' not in dialog.shortcuts.toPlainText()
    assert all(button.isHidden() for button in dialog.buttons.values())
    dialog.search.setText(' CLOUD services ')
    assert dialog.buttons['cloud'].isVisible()
    assert dialog.shortcuts.isHidden() and dialog.no_matches.isHidden()
    window.change_language('de')
    window.help()
    assert dialog.no_matches.isVisible()
    assert dialog.search.accessibleName() == 'Hilfe durchsuchen'
    dialog.search.setText('datei umbenennen')
    assert 'Ausgewählte Datei umbenennen' in dialog.shortcuts.toPlainText()
    dialog.search.clear()
    assert all(button.isVisible() for button in dialog.buttons.values())
    assert dialog.no_matches.isHidden()
    dialog.close()


@pytest.mark.parametrize(('language', 'query', 'expected', 'other'), [
    ('de', 'Ctrl+Y', 'Leertaste / Strg+Y', 'Space'),
    ('en', 'Strg+Y', 'Space / Ctrl+Y', 'Leertaste'),
])
def test_help_shows_localized_shortcuts_and_searches_both_spellings(window, language, query, expected, other):
    window.change_language(language)
    window.help()
    dialog = window.help_dialog
    try:
        dialog.search.setText(query)
        assert dialog.shortcuts.isVisible()
        shortcuts = dialog.shortcuts.toPlainText()
        assert expected in shortcuts and other not in shortcuts
    finally:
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


@pytest.mark.parametrize('language, stopped, uploading', [
    ('de', 'Angehalten', 'Schreiben abschließen / Upload'),
    ('en', 'Stopped', 'Finishing writes / upload'),
])
def test_blocked_upload_details_use_current_state_and_keep_last_progress(window, language, stopped, uploading):
    window.change_language(language)
    job = window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],
                                        window.panes[1].directory, 'keep')
    card = window.transfers.add(job)
    card.metrics = dict(phase='uploading', name='Grüße.txt', bytes_done=1024, bytes_total=1024,
                        files_done=0, files_total=1)
    card.state = 'running'
    assert card.render().startswith(uploading)
    card.state = 'blocked'
    card.error = 'Provider rejected the upload'
    details = card.render()
    assert details.startswith(stopped) and uploading not in details
    assert '0 / 1' in details and 'Provider rejected the upload' in details
    assert card.progress.value() == 99 and card.resume.isEnabled()
    window.engine.transfers.delete(job['id'])


@pytest.mark.parametrize('language, flushing, completed', [
    ('de', 'Schreiben abschließen', 'Abgeschlossen'),
    ('en', 'Finishing writes', 'Completed'),
])
def test_local_flush_and_completed_card_show_the_actual_phase(window, language, flushing, completed):
    window.change_language(language)
    job = window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],
                                        window.panes[1].directory, 'keep')
    card = window.transfers.add(job)
    card.metrics = dict(phase='flushing', name='Grüße.txt', bytes_done=1024, bytes_total=1024,
                        files_done=0, files_total=1)
    card.state = 'running'
    assert card.render().startswith(flushing + ' · 99%')
    for last_phase in ('flushing', 'uploading', 'planning', 'verifying'):
        card.metrics = dict(card.metrics, phase=last_phase)
        card.state = 'complete'
        assert card.render().startswith(completed + ' · 100%')
        assert card.progress.value() == 100
    window.engine.transfers.delete(job['id'])


@pytest.mark.parametrize(
    ('failure', 'german', 'english'),
    [
        ('[Errno 28] No space left on device',
         'Nicht genügend Speicherplatz. Platz freigeben',
         'Not enough free space. Free up space'),
        ('[WinError 5] Zugriff verweigert',
         'Zugriff verweigert. Prüfe den Lesezugriff auf die Quelle und den Schreibzugriff auf das Ziel.',
         'Access denied. Check read access to the source and write access to the destination.'),
    ],
)
def test_saved_transfer_error_explains_how_to_resume_in_both_languages(window, failure, german, english):
    from opencommander.cloud_binding import describe_transfer_failure

    job = window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],
                                        window.panes[1].directory, 'keep')
    job.update(status='blocked', error=failure, last_error=failure)
    window.engine.transfers.save(job)
    card = window.transfers.add(window.engine.transfers.get(job['id']))
    card.minimize.setChecked(False)
    for language, instruction, resume in [('de', german, 'Fortsetzen'), ('en', english, 'Resume')]:
        window.change_language(language)
        details = card.render()
        assert instruction in details and resume in details and failure in details
    assert window.engine.transfers.get(job['id'])['last_error'] == failure
    assert describe_transfer_failure(failure, german=False).endswith('\n' + failure)
    window.engine.transfers.delete(job['id'])


def test_location_settings_removal_guidance_and_theme_sync(window):
    from opencommander.location_settings import LocationSettingsDialog
    window.change_language('de')
    window.location_preferences = [dict(name='Custom', path=str(window.state_dir), enabled=True, custom=True)]
    dialog = LocationSettingsDialog(window, [('Builtin', window.panes[0].directory)])
    window.location_settings_dialog = dialog
    dialog.show()
    dialog.table.selectRow(1)
    assert not dialog.buttons[1].isEnabled()
    assert 'ausblenden' in dialog.buttons[1].toolTip()
    dialog.table.selectRow(0)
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
    card.engine = SimpleNamespace(pause=threading.Event(), cancel=threading.Event())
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


@pytest.mark.skipif(os.name != 'nt', reason='Windows compact pane sizing')
def test_small_window_keeps_file_rows_scrollable_with_transfers_and_history(tmp_path, app, monkeypatch):
    from PySide6.QtCore import QPoint

    source_dir, destination = tmp_path / 'Left', tmp_path / 'Right'
    source_dir.mkdir()
    destination.mkdir()
    monkeypatch.setattr(MainWindow, 'scan_integrations', lambda self: None)
    window = MainWindow(tmp_path / 'state', source_dir, destination)
    window.show()
    left, right = window.panes
    try:
        window.resize(790, 520)
        for index in range(3):
            source = source_dir / f'Compact-{index}.txt'
            source.write_text(f'Compact transfer {index}')
            window.transfer(False, [source], destination)
            wait(app, lambda: len(window.engine.history) == index + 1 and not window.busy)
            assert (destination / source.name).read_bytes() == source.read_bytes()
        window.toggle_history()
        wait(app, lambda: left.proxy.rowCount() == right.proxy.rowCount() == 3)
        app.processEvents()
        assert window.history_dock.isVisible() and window.transfers.body.isVisible()

        for pane in (left, right):
            pane.filter.setText('Compact')
            pane.message.setText('The connection was interrupted. Reopen the original folder to continue.')
        window.content_splitter.setSizes([0, 10000])
        app.processEvents()

        file_scroll = window.content_splitter.widget(0)
        for pane in (left, right):
            table = pane.table
            first_row = table.visualRect(pane.proxy.index(0, 0))
            assert table.viewport().rect().contains(first_row.topLeft())
            assert table.viewport().height() >= first_row.height() > 0
            def show_full_row():
                center = table.viewport().mapTo(file_scroll.widget(), first_row.center())
                file_scroll.ensureVisible(center.x(), center.y(), 0, first_row.height() // 2 + 1)
                viewport_offset = table.viewport().mapTo(file_scroll.viewport(), QPoint())
                visible_row = first_row.intersected(table.viewport().rect()).translated(viewport_offset)
                return file_scroll.viewport().rect().intersected(visible_row).height() == first_row.height()

            wait(app, show_full_row, timeout=2)
    finally:
        window.close()


@pytest.mark.skipif(os.name != 'nt', reason='Windows has a scrollable toolbar')
@pytest.mark.parametrize('language', ['de', 'en'])
def test_windows_compact_toolbar_scrolls_to_its_last_action(window, app, language):
    window.change_language(language)
    window.resize(640, 500)
    scroll = window.toolbar_scroll
    bar = scroll.horizontalScrollBar()
    hidden = window.toolbar.widgetForAction(window.actions['hidden'])

    wait(app, lambda: bar.isVisible() and bar.maximum() > 0)
    assert hidden.isVisible() and window.tools_button.isVisible()
    assert not scroll.viewport().rect().contains(hidden.mapTo(scroll.viewport(), hidden.rect().center()))

    bar.setValue(bar.maximum())
    assert scroll.viewport().rect().contains(hidden.mapTo(scroll.viewport(), hidden.rect().center()))


@pytest.mark.skipif(os.name != 'nt', reason='Windows has a scrollable toolbar')
def test_windows_compact_toolbar_keeps_focused_action_visible_after_resize(window, app):
    window.change_language('en')
    window.resize(1420, 700)
    scroll = window.toolbar_scroll
    bar = scroll.horizontalScrollBar()
    action = window.toolbar.widgetForAction(window.actions['hidden'])
    action.setFocus(Qt.TabFocusReason)
    wait(app, lambda: window.focusWidget() is action and bar.maximum() == 0)

    window.resize(790, 520)
    wait(app, lambda: bar.isVisible() and bar.maximum() > 0)
    assert window.focusWidget() is action
    visible = action.rect().translated(action.mapTo(scroll.viewport(), action.rect().topLeft()))
    assert scroll.viewport().rect().contains(visible)


@pytest.mark.skipif(os.name != 'nt', reason='Windows compact places focus')
def test_windows_compact_places_keeps_focused_favorite_visible_after_resize(window_without_integration_scan, app, tmp_path):
    window = window_without_integration_scan
    window.change_language('en')
    rows = []
    for index in range(6):
        path = tmp_path / f'favorite-{index}'
        path.mkdir()
        rows.append(dict(path=str(path), name=f'QA Favorite {index:02d} · Sample Folder',
                         enabled=True, custom=True))
    window.location_preferences = rows
    window.place_order = ['path:' + row['path'] for row in rows]
    window.update_places()
    scroll = window.findChild(QScrollArea, 'locationsScroll')
    favorite = next(button for button in window.place_buttons if button.place_key == window.place_order[-1])

    def visible():
        left = favorite.mapTo(scroll.viewport(), favorite.rect().topLeft()).x()
        return 0 <= left and left + favorite.width() <= scroll.viewport().width()

    scroll.setFixedWidth(1600)
    app.processEvents()
    scroll.ensureWidgetVisible(favorite, 0, 0)
    wait(app, visible)
    favorite.setFocus(Qt.TabFocusReason)
    wide_range = scroll.horizontalScrollBar().maximum()
    scroll.setFixedWidth(650)
    wait(app, lambda: scroll.horizontalScrollBar().maximum() > wide_range)
    assert window.focusWidget() is favorite
    assert visible()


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
    monkeypatch.setattr(dialog, 'work', lambda operation, done, *, signing_in=False: operation())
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


@pytest.mark.parametrize(('language', 'provider_notice', 'recovery_notice'), [
    ('de', 'Papierkorb des Anbieters', 'Entfernen nutzt Wiederherstellungskopien.'),
    ('en', 'from the provider’s trash', 'Removal uses recovery copies.'),
])
def test_online_setup_describes_removal_for_the_platform(window, language, provider_notice, recovery_notice):
    window.language = language
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    try:
        note = dialog.safety_note.text()
        assert (provider_notice in note) == (os.name == 'nt')
        assert (recovery_notice in note) == (os.name != 'nt')
    finally:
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
    wait(app, lambda: getattr(dialog, 'editing_profile', None) == profile)
    assert not repaired
    dialog.next_button.click()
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
    monkeypatch.setattr(dialog, 'work', lambda operation, done, *, signing_in=False: operation())
    monkeypatch.setattr(online_ui, 'command_json', lambda *a, **kw: calls.append(kw))
    dialog.question({'State': '*all-set,service', 'Option': {'Name': 'service'}})
    assert calls[-1]['result'] == 'drive'
    assert calls[-1]['password_result'] is False
    dialog.state = ''
    dialog.close()


@pytest.mark.parametrize('bytes_checked, files_checked, percent', [(250, 5, 25), (1000, 0, 99), (1000, 20, 100)])
def test_resume_card_shows_verification_progress_separately_from_copied_bytes(window, bytes_checked, files_checked, percent):
    job = window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],window.panes[1].directory,'keep')
    job.update(status='blocked', progress=dict(phase='resuming', name='saved.jpg',
        bytes_done=1000, bytes_total=1000, files_done=20, files_total=20,
        resume_files_total=20, resume_files_checked=files_checked, resume_bytes_total=1000,
        resume_bytes_checked=bytes_checked, verification_source='provider'))
    window.engine.transfers.save(job)
    window.change_language('de')
    card = window.transfers.add(job)
    card.render()
    assert card.progress.value() == percent
    assert f'Prüfung {percent}%' in card.details.text()
    assert 'Bereits kopiert:' in card.details.text()
    assert '20 / 20 Dateien' in card.details.text()
    assert f'Geprüft: {files_checked} / 20' in card.details.text()
    assert 'Direkte Cloud-Prüfsumme bestätigt' in card.details.text()
    assert '0 B/s' not in card.details.text()
    card.minimize.setChecked(True)
    assert f'Prüfung {percent}%' in card.title.text()


@pytest.mark.skipif(os.name != 'nt', reason='Windows verifies an authenticated draft before saving')
@pytest.mark.parametrize('outcome', ['save', 'cancel', 'manual'])
def test_google_initial_listing_retries_project_quota_once(window, app, monkeypatch, outcome):
    from threading import Event
    from opencommander import cloud_listing, online_ui, public_oauth, server_connections

    commands, probes = [], []
    target = window.panes[1].directory
    allow_retry = Event()

    def wait_for_controlled_retry(cancel, timeout):
        assert timeout == .5
        assert allow_retry.wait(20)
        return cancel.is_set()

    def sign_in(config, args, cancel):
        identifier = args[2]
        commands.append(identifier)
        server_connections.write_config(config, identifier, {'type': 'drive', 'token': '{"access_token":"test"}'})
        return {'State': ''}

    def probe(binary, config, profile, cancel):
        probes.append(config)
        assert config.exists() and not window.online_profiles
        if len(probes) == 1 or (outcome == 'manual' and len(probes) == 2):
            error = cloud_listing.provider_error('HTTP 403: defaultPerMinutePerProject', provider_kind='drive')
            error.cooldown = .5
            if len(probes) == 1:
                monkeypatch.setattr(cancel, 'wait', lambda timeout: wait_for_controlled_retry(cancel, timeout))
            raise error

    monkeypatch.setattr(public_oauth, 'select_client', lambda *args: ('', ''))
    monkeypatch.setattr(online_ui.rclone_runtime, 'ensure_cloud_backend', lambda _: 'fixture')
    monkeypatch.setattr(online_ui, 'command_json', sign_in)
    monkeypatch.setattr(online_ui, 'probe_cloud_profile', probe)
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *args: target)
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    dialog.next_button.click()
    try:
        wait(app, lambda: dialog.pending and 'einmal erneut' in dialog.status.text())
        assert not dialog.next_button.isEnabled()
        assert len(probes) == 1 and not window.online_profiles
        if outcome == 'cancel':
            dialog.cancel_online_login()
    finally:
        allow_retry.set()

    if outcome == 'cancel':
        wait(app, lambda: not dialog.pending)
        assert len(probes) == 1 and not window.online_profiles and not dialog.login_directory
    else:
        wait(app, lambda: not dialog.pending and len(probes) >= 2)
        if outcome == 'manual':
            assert len(probes) == 2 and not window.online_profiles and dialog.login_ready
            assert dialog.next_button.isEnabled()
            dialog.next_button.click()
            wait(app, lambda: not dialog.pending and bool(window.online_profiles))
        assert [profile['id'] for profile in window.online_profiles] == commands
        assert len(probes) == (3 if outcome == 'manual' else 2)
        assert len(set(probes)) == 1
    assert len(commands) == 1


@pytest.mark.parametrize('publisher_available', [False, True])
def test_google_shared_client_question_preselects_browser_sign_in(window, monkeypatch, publisher_available):
    from opencommander import public_oauth

    client = {'client_id': 'fixture.apps.googleusercontent.com', 'client_secret': 'fixture'} if publisher_available else None
    monkeypatch.setattr(public_oauth, 'bundled_client', lambda: client)
    window.online_locations()
    dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    dialog.profile = {'kind': 'drive'}
    dialog.cloud_auth = True
    dialog.question({'State': 'shared', 'Option': {'Name': 'config_shared_client_id', 'DefaultStr': 'false'}})
    assert dialog.answer.currentData() == 'true'
    assert dialog.answer.findData('false') >= 0
    assert dialog.google_client_id.isHidden() == publisher_available


def test_publisher_google_client_removes_console_setup_from_user_flow(window,app,monkeypatch):
    from opencommander import public_oauth,online_ui
    import secrets
    data=dict(client_id='123-fixture.apps.googleusercontent.com',client_secret=secrets.token_urlsafe(20))
    monkeypatch.setattr(public_oauth,'bundled_client',lambda:data)
    window.online_locations();dialog=window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    assert dialog.google_client_id.isHidden() and dialog.google_client_secret.isHidden()
    assert 'bereits eingerichtet' in dialog.help.text()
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
    p=configparser.ConfigParser(interpolation=None);p.read(dialog.login_config)
    assert p[dialog.profile['id']]['client_id']==data['client_id']
    assert not dialog.config.read_bytes()
    assert data['client_secret'] not in str(window.settings.value('online_profiles'))
    dialog.state='';dialog.close()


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
    parser=configparser.ConfigParser(interpolation=None);parser.read(dialog.login_config)
    section=parser[dialog.profile['id']]
    assert not dialog.config.read_bytes()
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


def test_google_browser_failure_copies_only_active_sign_in_link(window, app, monkeypatch):
    from opencommander import online_ui
    dialog = online_ui.OnlineDialog(window)
    dialog.show()
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    clipboard = app.clipboard()
    clipboard.setText('previous value')
    url = 'http://localhost:53682/auth?state=test-attempt'
    monkeypatch.setattr(online_ui.QDesktopServices, 'openUrl', lambda url: False)
    dialog.pending = True
    dialog.browser_ready(dialog.cancel, url)
    assert dialog.copy_browser_button.isVisible()
    assert url not in dialog.status.text()
    dialog.copy_browser_button.click()
    assert clipboard.text() == url
    dialog.findChild(online_ui.QPushButton, 'cancelOnlineLogin').click()
    assert not dialog.copy_browser_button.isVisible()
    clipboard.setText('replacement value')
    dialog.copy_browser()
    assert clipboard.text() == 'replacement value'
    dialog.close()


@pytest.mark.skipif(os.name != 'nt', reason='Windows browser handoff')
def test_windows_google_link_remains_available_after_browser_handoff(window, app, monkeypatch):
    from types import SimpleNamespace

    from opencommander import online_ui

    dialog = online_ui.OnlineDialog(window)
    dialog.show()
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    address = 'http://127.0.0.1:53682/auth?state=isolated-test'
    opened = []
    copied = []

    def accept_handoff(url):
        opened.append(url.toString())
        return True

    monkeypatch.setattr(online_ui.QDesktopServices, 'openUrl', accept_handoff)
    monkeypatch.setattr(online_ui, 'QApplication', SimpleNamespace(
        clipboard=lambda: SimpleNamespace(setText=copied.append)))

    dialog.pending = True
    dialog.browser_ready(dialog.cancel, address)
    assert opened == [address]
    assert 'Google Drive' in dialog.status.text()
    assert dialog.copy_browser_button.isVisible()
    dialog.copy_browser_button.click()
    assert copied == [address]

    cancelled = dialog.cancel
    dialog.cancel_online_login()
    dialog.browser_ready(cancelled, address)
    assert dialog.copy_browser_button.isHidden()
    dialog.copy_browser()
    assert copied == [address]
    dialog.close()


@pytest.mark.skipif(os.name != 'nt', reason='Windows network folder tree')
@pytest.mark.parametrize('share_path', [r'\\qa-server\Share', r'\\?\UNC\qa-server\Share', 'Q:\\', '\\\\?\\Q:\\'])
def test_windows_network_tree_preserves_alias_and_ignores_stale_branch(
        window_without_integration_scan, app, monkeypatch, share_path):
    from threading import Event, get_ident
    from opencommander import ui
    from opencommander.filesystem import Entry
    import win32file

    window = window_without_integration_scan
    left, right = window.panes
    local = right.directory
    share = Path(share_path)
    folder = share / 'QA 25% Grüße 日本語'
    child = folder / 'Child'
    deep = child / 'Deep'
    delayed = folder / 'Delayed'
    get_drive_type = win32file.GetDriveType
    monkeypatch.setattr(win32file, 'GetDriveType',
                        lambda path: 4 if Path(path).drive == 'Q:' else get_drive_type(path))
    started, release = Event(), Event()
    actual_listing = ui.listing
    gui_thread = get_ident()
    network_reads = []

    def listing(directory, hidden=False, cancel=None):
        if not directory.is_relative_to(share):
            return actual_listing(directory, hidden, cancel=cancel)
        assert get_ident() != gui_thread
        network_reads.append(directory)
        if directory == delayed:
            started.set()
            assert release.wait(10)
            return [Entry('Old', delayed / 'Old', True)]
        contents = {folder: [child, delayed], child: [deep]}
        return [Entry(path.name, path, True) for path in contents[directory]]

    monkeypatch.setattr(ui, 'listing', listing)
    right.path_edit.setText(str(folder))
    right.navigate_text()
    wait(app, lambda: {entry.name for entry in right.model.entries} == {'Child', 'Delayed'})
    assert right.folder_tree_path(right.tree.currentIndex()) == folder
    assert right.path_edit.text() == str(folder)
    model = right.tree.model()
    assert right.folder_tree_path(model.index(0, 0)) == share
    assert network_reads == [folder]
    right.tree.expand(model.folders[child].index())
    wait(app, lambda: deep in model.folders)
    right.tree.activated.emit(model.folders[child].index())
    wait(app, lambda: right.folder_tree_path(right.tree.currentIndex()) == child)
    assert right.path_edit.text() == str(child)
    right.travel(-1)
    wait(app, lambda: right.folder_tree_path(right.tree.currentIndex()) == folder)
    try:
        right.tree.expand(model.folders[delayed].index())
        wait(app, started.is_set)
        left.filter.setText('no match')
        assert left.proxy.rowCount() == 0
        right.navigate(local)
        assert right.tree.model() is right.tree_model
    finally:
        release.set()
    wait(app, lambda: not window.tasks)
    assert right.directory == local and right.tree.model() is right.tree_model
    assert share not in network_reads


@pytest.mark.skipif(os.name != 'nt', reason='Windows server folder tree')
def test_external_folder_mount_uses_its_own_pane_heading_and_tree(window_without_integration_scan, app, monkeypatch):
    from opencommander import provider_mounts, ui

    window = window_without_integration_scan
    left, right = window.panes
    local = left.directory
    root = local / 'QA WebDAV'
    child = root / 'Documents'
    child.mkdir(parents=True)
    (child / 'QA.txt').write_text('independent test file', encoding='utf-8')
    window.integration_locations = [{'path': local.anchor, 'name': 'Local system drive', 'kind': 'Disk'}]
    monkeypatch.setattr(provider_mounts, '_roots', set())
    provider_mounts.register(root)
    monkeypatch.setattr(ui, 'remote_location', provider_mounts.managed)

    left.navigate(root)
    wait(app, lambda: any(entry.name == child.name for entry in left.model.entries))
    assert 'QA WebDAV' in left.title.text()
    assert 'Local system drive' not in left.title.text()
    assert 'Local system drive' in right.title.text()
    remote_tree = left.remote_tree
    assert remote_tree.root == root and remote_tree.item(0).text() == root.name
    assert child in remote_tree.folders
    left.navigate(child)
    wait(app, lambda: left.folder_tree_path(left.tree.currentIndex()) == child)
    assert 'QA WebDAV' in left.title.text()
    left.navigate(local)
    assert left.tree.model() is left.tree_model and 'Local system drive' in left.title.text()


@pytest.mark.skipif(os.name != 'nt', reason='Windows server folder tree')
@pytest.mark.parametrize('kind', ['webdav', 'sftp', 'ftp', 'ftps'])
def test_windows_server_folder_tree_follows_file_pane(window_without_integration_scan, app, monkeypatch, kind):
    from threading import Event, get_ident
    from opencommander import online_ui, provider_mounts, ui

    window = window_without_integration_scan
    left, right = window.panes
    local = right.directory
    profile = {'id': 'oc_server', 'kind': kind, 'name': 'QA server'}
    root = online_ui.mount_path(window.state_dir, profile['id'])
    child = root / 'Child'
    deep = child / 'Deep'
    deep.mkdir(parents=True)
    (child / 'QA.txt').write_text('isolated test file', encoding='utf-8')
    (root / 'root.txt').write_text('root listing', encoding='utf-8')
    monkeypatch.setattr(provider_mounts, '_roots', set())
    provider_mounts.register(root)
    monkeypatch.setattr(ui, 'remote_location', provider_mounts.managed)
    window.online_profiles = [profile]
    gui_thread = get_ident()
    started, release = Event(), Event()
    actual_listing = ui.listing

    def listing(directory, hidden=False, cancel=None):
        if directory == child:
            assert get_ident() != gui_thread
            started.set()
            assert release.wait(10)
        return actual_listing(directory, hidden, cancel=cancel)

    monkeypatch.setattr(ui, 'listing', listing)
    right.navigate(root)
    wait(app, lambda: {entry.name for entry in right.model.entries} == {'Child', 'root.txt'})
    assert right.folder_tree_path(right.tree.currentIndex()) == root
    model = right.remote_tree
    assert set(model.folders) == {root, child}
    assert left.tree.model() is left.tree_model
    try:
        right.tree.expand(model.folders[child].index())
        wait(app, started.is_set)
        assert right.directory == root
        left.filter.setText('Grüße')
        assert left.proxy.rowCount() == 1
    finally:
        release.set()
    wait(app, lambda: deep in model.folders)
    right.tree.activated.emit(model.folders[child].index())
    wait(app, lambda: {entry.name for entry in right.model.entries} == {'Deep', 'QA.txt'})
    assert right.folder_tree_path(right.tree.currentIndex()) == child
    right.travel(-1)
    wait(app, lambda: right.folder_tree_path(right.tree.currentIndex()) == root)
    right.navigate(local)
    assert right.tree.model() is right.tree_model


@pytest.mark.skipif(os.name != 'nt', reason='Windows saved OneDrive view')
def test_saved_onedrive_waits_for_shared_fresh_parent_listing(app, tmp_path, monkeypatch):
    import json
    from threading import Event
    from PySide6.QtCore import QSettings
    from opencommander import cloud_listing, cloud_trash, online_ui, provider_mounts, ui

    state = tmp_path / 'state'
    state.mkdir()
    profile = {'id': 'oc_saved', 'kind': 'onedrive', 'name': 'OneDrive test'}
    root = online_ui.mount_path(state, profile['id'])
    parent, nested = root / 'Parent', root / 'Parent' / 'Nested'
    settings = QSettings(str(state / 'settings.ini'), QSettings.IniFormat)
    settings.setValue('online_profiles', json.dumps([profile]))
    settings.setValue('pane1', str(nested))
    settings.setValue('pane2', str(parent))
    settings.setValue('language', 'de')
    settings.sync()
    parent_started, release_parent = Event(), Event()
    calls = []
    rate_limited = False
    account_unavailable = False

    def query(command, cancel, deadline):
        location = command[command.index('lsjson') + 1]
        calls.append(location)
        if location == 'oc_saved:Parent':
            parent_started.set()
            assert release_parent.wait(10)
            if rate_limited:
                raise cloud_listing.CloudError('Provider rate limit', True, cooldown=30)
            return [{'Name': 'Nested', 'IsDir': True}]
        if location == 'oc_saved:Parent/Nested/Child':
            return [{'Name': 'Deep', 'IsDir': True}]
        assert location == 'oc_saved:Parent/Nested'
        return [{'Name': 'nested-document.txt', 'IsDir': False}, {'Name': 'Child', 'IsDir': True}]

    def mount(*args):
        provider_mounts.register(root)
        return root

    monkeypatch.setattr(MainWindow, 'scan_integrations', lambda self: None)
    monkeypatch.setattr(online_ui, 'mount_profile', mount)
    monkeypatch.setattr(online_ui.rclone_runtime, 'verified_listing_binary', lambda: None)
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: 'controlled-adapter')
    monkeypatch.setattr(cloud_listing.CloudListings, 'renew_oauth', lambda *args, **kwargs: False)
    monkeypatch.setattr(cloud_trash, '_identity', lambda *args: None if account_unavailable else 'fixed-fixture-account')
    monkeypatch.setattr(cloud_listing, 'query', query)
    monkeypatch.setattr(ui, 'remote_location', provider_mounts.managed)
    monkeypatch.setattr(provider_mounts, '_roots', set())
    monkeypatch.setattr(cloud_listing, '_CACHE_LIFETIME', 300)
    main = MainWindow(state)
    try:
        main.show()
        wait(app, parent_started.is_set)
        left, right = main.panes
        right.refresh()
        def both_views_waiting():
            with main.cloud_listings.lock:
                return any(key[2] == 'oc_saved:Parent' and sum(not token.is_set() for token in waiters.requests.values()) >= 2
                           for key, waiters in main.cloud_listings.waiters.items())
        wait(app, both_views_waiting)
        assert calls == ['oc_saved:Parent']
        assert left.directory == nested and not left.model.entries
        release_parent.set()
        wait(app, lambda: bool(left.model.entries and right.model.entries))
        assert calls == ['oc_saved:Parent', 'oc_saved:Parent/Nested']
        assert {entry.name for entry in left.model.entries} == {'nested-document.txt', 'Child'}
        assert [entry.name for entry in right.model.entries] == ['Nested']
        assert left.folder_tree_path(left.tree.currentIndex()) == nested
        assert right.folder_tree_path(right.tree.currentIndex()) == parent
        child = nested / 'Child'
        left.tree.expand(left.remote_tree.folders[child].index())
        wait(app, lambda: child / 'Deep' in left.remote_tree.folders)
        assert left.directory == nested
        assert calls[-1] == 'oc_saved:Parent/Nested/Child'
        assert settings.value('pane1') == str(nested)

        rate_limited = True
        left.navigate(nested, confirm_saved_parent=True)
        right.refresh()
        wait(app, lambda: left.retry_loading.isVisible() and right.retry_loading.isVisible())
        assert calls == ['oc_saved:Parent', 'oc_saved:Parent/Nested',
                         'oc_saved:Parent/Nested/Child', 'oc_saved:Parent']
        assert left.directory == nested and not left.model.entries
        assert [entry.name for entry in right.model.entries] == ['Nested']
        assert 'Cached listing' in right.message.text()
        assert 'wartet auf Bestätigung' in left.message.text()
        assert not left.tree.currentIndex().isValid()
        account_unavailable = True
        right.refresh()
        wait(app, lambda: not right.tree.currentIndex().isValid() and len(right.remote_tree.folders) == 1)
        assert not right.model.entries
        left.navigate(tmp_path)
        assert left.tree.model() is left.tree_model
    finally:
        release_parent.set()
        main.close()
        wait(app, lambda: not main.isVisible())
        main.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)


@pytest.mark.skipif(os.name != 'nt', reason='Windows WinFsp restore')
@pytest.mark.parametrize('leave_second', [False, True])
@pytest.mark.parametrize('offline', [False, True])
def test_windows_restores_both_saved_cloud_views_after_mount(app, tmp_path, monkeypatch, offline, leave_second):
    import json
    import threading
    from PySide6.QtCore import QSettings
    from opencommander import online_ui, provider_mounts, ui

    state = tmp_path / 'state'
    state.mkdir()
    profile = dict(id='oc_pcloudfixture', name='pCloud', kind='pcloud')
    mount = online_ui.mount_path(state, profile['id'])
    nested = mount / 'saved-folder'
    settings = QSettings(str(state / 'settings.ini'), QSettings.IniFormat)
    settings.setValue('online_profiles', json.dumps([profile]))
    settings.setValue('pane1', str(mount))
    settings.setValue('pane2', str(nested))
    settings.sync()
    started, allow_mount = threading.Event(), threading.Event()
    calls = []
    listings = []

    def mount_profile(main, saved, cancel):
        calls.append(saved['id'])
        started.set()
        if not allow_mount.wait(5) or cancel.is_set():
            raise RuntimeError('fixture mount cancelled')
        if offline and len(calls) == 1:
            raise RuntimeError('Mount failed: test connection unavailable')
        provider_mounts.register(mount)
        return mount

    def list_cloud(main, saved, path, cancel):
        listings.append(path)
        return []

    monkeypatch.setattr(online_ui, 'mount_profile', mount_profile)
    monkeypatch.setattr(online_ui, 'list_cloud', list_cloud)
    monkeypatch.setattr(ui, 'remote_location', provider_mounts.managed)
    monkeypatch.setattr(ui, 'listing', lambda *args, **kwargs: [])
    monkeypatch.setattr(MainWindow, 'scan_integrations', lambda self: None)
    main = MainWindow(state)
    try:
        main.show()
        wait(app, started.is_set)
        left, right = main.panes
        assert [pane.directory for pane in main.panes] == [mount, nested]
        assert main.settings.value('pane1') == str(mount)
        assert main.settings.value('pane2') == str(nested)
        assert not listings and all(not pane.model.entries for pane in main.panes)
        if leave_second:
            right.navigate(tmp_path)
        allow_mount.set()
        if offline:
            wait(app, left.retry_loading.isVisible)
            assert 'test connection unavailable' in left.message.text()
            assert left.directory == mount and main.settings.value('pane1') == str(mount)
            assert right.retry_loading.isVisible() is not leave_second
            assert not listings and calls == [profile['id']]
            left.retry_loading.click()
        wait(app, lambda: left.online_restore is None and right.online_restore is None)
        destinations = [mount] if leave_second else [mount, nested]
        wait(app, lambda: set(listings) == set(destinations))
        assert left.directory == mount and left.remote
        assert right.directory == (tmp_path if leave_second else nested)
        assert right.remote is not leave_second
        assert main.active is (right if leave_second else left)
        assert calls == [profile['id']] * (2 if offline else 1)
    finally:
        allow_mount.set()
        main.close()
        wait(app, lambda: not main.isVisible())
        main.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)
        provider_mounts._roots.discard(mount)


def test_writeback_warning_is_restored_and_can_be_dismissed_without_removing_history(window, app, monkeypatch):
    from opencommander.operations import UndoConflict

    left, right = (pane.directory for pane in window.panes)
    source = left / 'Grüße.txt'
    target = right / source.name
    target.write_bytes(source.read_bytes())
    receipt = window.engine.begin('copy')
    window.engine.record(receipt, source, target, 'copy')
    receipt.update(provider_sync_unverified=True, transfer_id='writeback-fixture')
    window.engine.finish(receipt)
    window.close()
    wait(app, lambda: not window.isVisible())
    monkeypatch.setattr(MainWindow, 'scan_integrations', lambda self: None)

    reopened = MainWindow(window.state_dir, left, right)
    reopened.show()
    try:
        wait(app, lambda: 'writeback-fixture' in reopened.transfers.cards)
        card = reopened.transfers.cards['writeback-fixture']
        assert card.state == 'complete' and card.provider_sync_unverified
        assert card.title.property('transferState') == 'sync-unverified'
        assert card.progress.value() == 100
        result = QSignalSpy(reopened.operation_finished)
        reopened.actions['undo'].trigger()
        wait(app, lambda: result.count() == 1)
        error = result.at(0)[0]
        assert isinstance(error, UndoConflict) and error.details['code'] == 'cloud_sync_unverified'
        assert target.read_bytes() == source.read_bytes()
        reopened.transfers.clear_button.click()
        reopened.transfers.restore(automatic=True)
        assert 'writeback-fixture' not in reopened.transfers.cards
        assert [operation['id'] for operation in reopened.engine.history] == [receipt['id']]
    finally:
        reopened.close()
        wait(app, lambda: not reopened.isVisible())
        reopened.deleteLater()
        app.sendPostedEvents(None, QEvent.DeferredDelete)


@pytest.mark.skipif(os.name != 'nt', reason='Windows transfer filter and paging controls')
def test_windows_clear_completed_restarts_paging_and_explains_empty_filters(window):
    from uuid import uuid4

    source, target = window.panes
    overview = window.transfers
    for index in range(103):
        status = 'paused' if index < 52 else 'complete'
        overview.add(dict(id=uuid4().hex, status=status, sources=[str(source.directory / f'item-{index}.txt')],
                          directory=str(target.directory), created=index))
    overview.toggle.setChecked(True)
    overview.render()
    overview.next_page.click()
    overview.next_page.click()
    assert overview.page_label.text() == '3/3'
    overview.clear_button.click()
    assert overview.page_label.text() == '1/2'
    assert sum(card.isVisible() for card in overview.cards.values()) == 50
    assert len(overview.cards) == 52 and all(card.state == 'paused' for card in overview.cards.values())

    overview.status_filter.setCurrentIndex(overview.status_filter.count() - 1)
    assert overview.empty_filter_message.isVisible()
    assert not overview.next_page.isVisible() and not overview.previous_page.isVisible()
    assert not any(card.isVisible() for card in overview.cards.values())
    overview.status_filter.setCurrentIndex(0)
    assert not overview.empty_filter_message.isVisible()
    assert overview.page_label.text() == '1/2'


def test_transfer_pages_disappear_after_removing_completed_cards(window, app):
    from uuid import uuid4
    source, target = window.panes
    keep = None
    for number in range(51):
        path = source.directory / f'page-{number}.bin'
        job = dict(id=uuid4().hex, status='paused' if number == 0 else 'complete',
                   sources=[str(path)], directory=str(target.directory), created=number)
        card = window.transfers.add(job)
        if number == 0:
            keep = card

    overview = window.transfers
    if not overview.toggle.isChecked():
        overview.toggle.click()
    overview.render()
    assert overview.next_page.isVisible() and overview.next_page.isEnabled()
    assert overview.page_label.text() == '1/2' and keep.isHidden()
    overview.next_page.click()
    assert overview.page_label.text() == '2/2' and keep.isVisible()
    assert not overview.next_page.isEnabled()
    before = list(window.engine.history)
    overview.clear_button.click()
    assert not overview.next_page.isVisible() and not overview.previous_page.isVisible()
    assert list(overview.cards.values()) == [keep] and keep.isVisible()
    assert window.engine.history == before


def test_file_list_keeps_name_readable_on_narrow_scaled_panes(window, app):
    pane = window.panes[0]
    table = pane.table
    table.setFixedWidth(340)
    app.processEvents()
    assert table.isColumnHidden(3)
    assert not table.isColumnHidden(0)
    name_space = table.iconSize().width() + table.fontMetrics().horizontalAdvance('Project overview')
    assert table.columnWidth(0) >= name_space

    table.setFixedWidth(650)
    app.processEvents()
    assert all(not table.isColumnHidden(column) for column in range(4))


@pytest.mark.skipif(os.name != 'nt', reason='Windows folder tabs')
def test_independent_windows_folder_tabs_restore_after_restart(window, app):
    from opencommander.ui import MainWindow

    left, right = window.panes
    root = left.directory
    first, second = root / 'R&D 日本', root / 'Ops && QA 100%'
    first.mkdir()
    second.mkdir()
    left.navigate(first)
    assert left.tab_bar.tabText(0) == 'R&&D 日本'
    assert left.tab_bar.tabToolTip(0) == str(first)
    left.add_tab_button.click()
    assert (left.tab_bar.count(), left.tab_bar.currentIndex()) == (2, 1)
    left.navigate(second)
    assert left.tab_bar.tabText(1) == 'Ops &&&& QA 100%'
    assert left.tab_bar.tabToolTip(1) == str(second)
    left.tab_bar.setCurrentIndex(0)
    assert left.directory == first
    left.travel(-1)
    assert left.directory == root
    left.travel(1)
    left.tab_bar.setCurrentIndex(1)
    assert left.directory == second
    assert right.tab_bar.count() == 1
    window.settings.sync()

    restored = MainWindow(window.state_dir)
    restored.show()
    try:
        pane = restored.panes[0]
        assert (pane.tab_bar.count(), pane.tab_bar.currentIndex()) == (2, 1)
        assert pane.directory == second
        assert [pane.tab_bar.tabText(i) for i in range(2)] == ['R&&D 日本', 'Ops &&&& QA 100%']
        pane.close_tab(0)
        assert pane.tab_bar.count() == 1 and pane.directory == second
        assert restored.panes[1].directory == right.directory
    finally:
        restored.close()


@pytest.mark.skipif(os.name != 'nt', reason='Windows folder tabs')
def test_windows_online_tab_shows_saved_connection_name(window, monkeypatch):
    from opencommander.online_ui import mount_path
    from opencommander.ui import MainWindow

    pane = window.panes[0]
    original = pane.location()
    profile = dict(id='oc_icloudtabs', name='iCloud R&D 日本', kind='iclouddrive', remote_directory='')
    window.online_profiles = [profile]
    window.save_online_profiles()
    root = mount_path(window.state_dir, profile['id'])

    pane.navigate(root, online_restore=(profile, ''))
    assert pane.tab_bar.tabText(0) == 'iCloud R&&D 日本'
    assert pane.tab_bar.tabToolTip(0) == str(root)
    assert pane.tab_sessions[0].location == original
    assert not pane.add_tab_button.isEnabled()

    child = root / 'QA Projects'
    pane.navigate(child, online_restore=(profile, 'QA Projects'))
    assert pane.tab_bar.tabText(0) == 'QA Projects'
    pane.navigate(root, online_restore=(profile, ''))
    tree = pane.remote_tree
    child_item = tree.ensure_path(child)
    renamed = dict(profile, name='iCloud & Projects')
    window.save_online_profiles([renamed])
    assert 'iCloud & Projects' in pane.title.text()
    assert pane.tab_bar.tabText(0) == 'iCloud && Projects'
    assert pane.remote_tree is tree and tree.folders[child] is child_item
    assert tree.folders[root].text() == 'iCloud & Projects'
    window.settings.sync()
    monkeypatch.setattr(MainWindow, 'retry_online_restore', lambda *_: None)
    restored = MainWindow(window.state_dir)
    restored.show()
    try:
        restored_pane = restored.panes[0]
        assert restored_pane.directory == root
        assert restored_pane.tab_bar.tabText(0) == 'iCloud && Projects'
        assert not restored_pane.tab_bar.isEnabled()
        assert not restored_pane.add_tab_button.isEnabled()
        restored_pane.navigate(*original)
        assert restored_pane.tab_bar.tabText(0) == original[0].name
        assert restored_pane.add_tab_button.isEnabled()
    finally:
        restored.close()


def test_place_button_preserves_ampersands_in_its_label(window):
    from opencommander.places_ui import PlaceButton

    button = PlaceButton(window, 'R&D && QA', 'fixture')
    assert button.text() == 'R&&D &&&& QA'
    assert button.accessibleName() == 'R&D && QA'
    assert button.shortcut().isEmpty()


def test_search_dialog_matches_folder_pattern_and_status_controls(window, app):
    from opencommander.tools_ui import ToolsDialog
    pane = window.active
    dialog = ToolsDialog(window, 'search')
    dialog.show()
    assert dialog.path.text() == str(pane.directory)
    assert dialog.query.text() == '*' and not dialog.sensitive.isChecked()
    assert dialog.cancel_button.isEnabled() and dialog.run_button.isDefault()
    if os.name == 'nt':
        app.processEvents()
        assert dialog.run_button.geometry().bottom() < dialog.items.geometry().top()
        assert dialog.cancel_button.geometry().bottom() < dialog.items.geometry().top()
        assert dialog.items.columnCount() == 1
    dialog.query.setText('Grüße.txt')
    dialog.run_button.click()
    wait(app, lambda: not dialog.pending)
    assert dialog.items.topLevelItemCount() == 1
    assert str(pane.directory / 'Grüße.txt') in dialog.items.topLevelItem(0).text(0)
    dialog.cancel_button.click()
    assert not dialog.isVisible()


@pytest.mark.parametrize('language, action, status', [
    ('de', 'Prüfung fortsetzen', 'Prüfung erforderlich'),
    ('en', 'Continue verification', 'verification required'),
])
def test_persisted_cloud_cancellation_offers_verification(window, language, action, status):
    window.language = language
    source, target = window.panes
    job = window.engine.transfers.create([source.directory / 'fixture'], target.directory, 'keep', move=True)
    job.update(status='blocked', discard_pending='provider-folder-publication', error='Cloud folder changed')
    card = window.transfers.add(job)
    card.render()
    assert card.resume.text() == action and status in card.title.text()
    assert card.cancel.isHidden()
    card.job['discard_pending'] = 'mount'
    card.render()
    assert card.resume.text() == ('Bereinigung fortsetzen' if language == 'de' else 'Continue cleanup')


@pytest.mark.skipif(os.name != 'nt', reason='Native Windows WebDAV progress')
@pytest.mark.parametrize('route_kind', ['unc', 'mapped-webdav', 'mapped-smb'])
@pytest.mark.parametrize('language, unknown, buffered', [
    ('de', 'Serverfortschritt unbekannt', 'An Windows übergeben'),
    ('en', 'Server progress unknown', 'Handed to Windows'),
])
def test_webdav_upload_does_not_display_buffered_bytes_as_server_progress(window, language, unknown, buffered, route_kind):
    from opencommander.transfers_ui import TransferCard

    window.language = language
    source, target = window.panes
    route = r'\\localhost@51281\DavWWWRoot\QA'
    original = window.engine.transfers.create([source.directory / 'fixture'], target.directory, 'keep')
    if route_kind != 'unc':
        device = (r'\\localhost@51281\davwwwroot\qa' if route_kind == 'mapped-webdav'
                  else r'\\localhost\qa')
        route = r'U:\QA'
        original['guards'].append({'path': route, 'mount': {'root': 'U:\\', 'filesystem': 'smb', 'device': device}})
    original.update(directory=route, status='blocked', discard_pending='mount',
                    progress=dict(phase='uploading', name='fixture', bytes_done=16*1024**2,
                                  bytes_total=16*1024**2, files_done=0, files_total=1))
    window.engine.transfers.save(original)
    saved = window.engine.transfers.get(original['id'])
    card = TransferCard(window.transfers, saved)
    if route_kind == 'mapped-smb':
        assert unknown not in card.title.text() and '99%' in card.title.text()
        assert not card.progress.isHidden()
        return
    assert unknown in card.title.text() and '99%' not in card.title.text()
    assert buffered in card.details.text() and '16.0 MiB / 16.0 MiB' in card.details.text()
    assert card.progress.isHidden()
    card.state = 'running'
    card.render()
    assert not card.progress.isHidden() and card.progress.maximum() == 0
    assert unknown in card.title.text()
    card.state = 'complete'
    card.render()
    assert '100%' in card.title.text() and unknown not in card.details.text()
    assert card.progress.maximum() == card.progress.value() == 100


@pytest.mark.skipif(os.name != 'nt', reason='Windows WinFsp destination reconnect')
@pytest.mark.parametrize(('language', 'unknown', 'buffered'), [
    ('de', 'Zielfortschritt nicht bestätigt', 'An Windows übergeben'),
    ('en', 'Target progress unverified', 'Handed to Windows'),
])
def test_disconnected_winfsp_destination_does_not_show_unverified_percent(window, language, unknown, buffered):
    from opencommander.transfers_ui import TransferCard

    window.language = language
    source, target = (pane.directory for pane in window.panes)
    store = window.engine.transfers
    job = store.create([source / 'fixture.bin'], target, 'keep')
    job.update(status='paused', manual_pause=True, waiting_for_rclone_destination=True,
               progress=dict(phase='copying', name='fixture.bin', bytes_done=17*1024**2,
                             bytes_total=96*1024**2, files_done=0, files_total=1))
    store.save(job)
    card = TransferCard(window.transfers, store.get(job['id']))

    assert unknown in card.title.text() and '17%' not in card.title.text()
    assert buffered in card.details.text() and '17.0 MiB / 96.0 MiB' in card.details.text()
    assert card.progress.isHidden()

    card.job.pop('waiting_for_rclone_destination')
    card.render()
    assert '17%' in card.title.text() and unknown not in card.details.text()
    assert not card.progress.isHidden()

    card.state = 'complete'
    card.render()
    assert '100%' in card.title.text() and card.progress.value() == 100


def test_resume_all_keeps_previous_error_when_provider_binding_is_missing(window, app):
    source, target = (pane.directory for pane in window.panes)
    file = source / 'Grüße.txt'
    previous = 'Earlier test provider transport failure'
    profile = {'id': 'missing-provider', 'kind': 'drive', 'root': str(source), 'remote_directory': ''}
    store = window.engine.transfers
    original = file.read_bytes()
    job = store.create([file], target, 'replace', profiles=[profile])
    job.update(status='blocked', error=previous)
    store.save(job)
    card = window.transfers.add(job)
    window.transfers.render()
    assert window.resume_button.isVisible() and window.resume_button.isEnabled()

    for _ in range(2):
        window.resume_button.click()
        wait(app, lambda: card.state == 'blocked' and job['id'] not in window.transfers.active)
        saved = store.get(job['id'])
        assert saved['status'] == 'blocked' and 'Saved connection changed' in saved['error']
        assert saved['last_error'] == previous
        assert [error['message'] for error in saved['errors']] == [previous, saved['error']]
        details = card.render()
        assert previous in details and saved['error'] in details
        assert saved['roots'] is None and not window.engine.history
        assert file.read_bytes() == original and not (target / file.name).exists()
    store.delete(job['id'])


@pytest.mark.parametrize(('error_name', 'free_bytes', 'message'), [
    ('UnknownError', 0, 'profile is full'),
    ('PermissionError', 8192, 'could not lock the profile'),
    ('LockFailedError', 0, 'already using this profile'),
])
def test_startup_distinguishes_profile_lock_errors(app, tmp_path, monkeypatch, capsys,
                                                   error_name, free_bytes, message):
    from types import SimpleNamespace
    from opencommander import main

    errors = main.QLockFile.LockError
    (tmp_path / 'settings.ini').write_text('[General]'+chr(10)+'language=en', encoding='ascii')
    def try_lock(delay):
        assert free_bytes, 'Do not create a Qt lock file on a full volume'
        return False

    lock = SimpleNamespace(tryLock=try_lock, error=lambda: getattr(errors, error_name),
                           getLockInfo=lambda: (error_name == 'LockFailedError', 0, '', ''))

    def create_lock(path):
        return lock

    create_lock.LockError = errors
    monkeypatch.setattr(main, 'QLockFile', create_lock)
    monkeypatch.setattr(main, 'forward', lambda *_: False)
    monkeypatch.setattr(main.shutil, 'disk_usage', lambda _: SimpleNamespace(free=free_bytes))
    monkeypatch.setattr(main, 'QApplication', lambda _: app)
    monkeypatch.setattr(main.sys, 'argv', ['opencommander', '--state-dir', str(tmp_path),
                                          '--screenshot', str(tmp_path / 'unused.png')])

    assert main.main() == 1
    assert message in capsys.readouterr().err
    assert not (tmp_path / 'unused.png').exists()


def test_transfer_shows_partial_verification_bytes_separately(window):
    source, target = (pane.directory for pane in window.panes)
    job = window.engine.transfers.create([source / 'Grüße.txt'], target, 'keep')
    card = window.transfers.add(job)
    card.state = 'running'
    card.metrics = dict(phase='checking_partial', name='Grüße.txt', bytes_done=1024, bytes_total=4096,
                        files_done=1, files_total=4, partial_bytes_checked=1024, partial_bytes_total=2048)
    details = card.render()
    assert 'Geprüfter Zwischenstand: 1.0 KiB / 2.0 KiB' in details
    assert '1 / 4 Dateien' in details and card.progress.value() == 25
    card.metrics = dict(card.metrics, phase='copying')
    assert 'Geprüfter Zwischenstand' not in card.render()
    window.engine.transfers.delete(job['id'])


def test_native_readback_counts_target_and_source_without_resetting(window, monkeypatch):
    import hashlib
    from opencommander import resumable_copy

    left, right = (pane.directory for pane in window.panes)
    source, destination = left / 'readback.txt', right / 'readback.txt'
    content = b'independent readback test'
    source.write_bytes(content)
    destination.write_bytes(content)
    engine = window.engine
    job = engine.transfers.create([source], right, 'keep')
    card = window.transfers.add(job)
    card.state = 'running'
    engine.transfer_metrics = dict(phase='copying', name='', bytes_done=len(content),
                                   bytes_total=len(content), files_done=0, files_total=1)
    engine.bytes_done = len(content)
    observed = []
    engine.metrics_report = observed.append
    monkeypatch.setattr(resumable_copy, 'needs_native_network_readback', lambda path: True)
    resumable_copy.verify_written_copy(engine, source, destination,
                                       hashlib.sha256(content).hexdigest(), len(content))
    assert all(step['phase'] == 'readback' for step in observed)
    assert [step['readback_bytes_checked'] for step in observed] == [0, len(content), len(content) * 2]
    card.metrics = observed[-1]
    assert 'Kopierdaten erneut lesen' in card.render() and card.progress.value() == 99
    card.metrics = dict(card.metrics, phase='verifying', verify_bytes_checked=0)
    assert 'Prüfen und abschließen' in card.render() and 'Kopierdaten erneut lesen' not in card.render()
    engine.transfers.delete(job['id'])

def test_full_receipt_storage_requires_saving_then_explicit_resume(window, app, monkeypatch):
    import errno
    from pathlib import Path
    from opencommander import operations
    from opencommander.transfer_store import TransferStorageFull

    source_pane, target_pane = window.panes
    source = source_pane.directory / 'storage-receipt.bin'
    target = target_pane.directory / source.name
    contents = b'Complete published transfer'
    source.write_bytes(contents)
    engine = window.engine
    original_replace = operations.os.replace
    original_pause = engine.transfers.pause_after_storage_failure
    storage_full = True
    attempts = []

    def replace_history(src, dst, *args, **kwargs):
        if storage_full and Path(dst) == operations.native_path(engine.history_file) and target.exists():
            raise OSError(errno.ENOSPC, 'Synthetic full profile')
        return original_replace(src, dst, *args, **kwargs)

    def save_paused(identifiers):
        attempts.append(set(identifiers))
        if storage_full:
            raise TransferStorageFull(errno.ENOSPC, 'Synthetic full journal')
        return original_pause(identifiers)

    monkeypatch.setattr(operations.os, 'replace', replace_history)
    monkeypatch.setattr(engine.transfers, 'pause_after_storage_failure', save_paused)
    window.transfer(paths=[source], directory=target.parent)
    wait(app, lambda: not window.busy and window.transfer_retry_button.isVisible())
    pending, = engine.transfers.jobs()
    identifier = pending['id']
    card = window.transfers.cards[identifier]
    assert card.state == 'paused' and not card.resume.isEnabled()
    assert identifier in window.transfers.storage_blocked
    assert target.read_bytes() == contents
    assert not any(h['records'] for h in engine.history)
    target_identity = target.stat().st_ino
    window.transfers.resume_one(identifier)
    assert not window.busy
    window.transfer_retry_button.click()
    wait(app, window.transfer_retry_button.isEnabled)
    assert window.transfer_retry_button.isVisible()
    assert attempts == [{identifier}]

    storage_full = False
    window.transfer_retry_button.click()
    wait(app, lambda: not window.transfer_retry_button.isVisible())
    paused, = engine.transfers.jobs()
    assert paused['id'] == identifier and paused['status'] == 'paused' and paused['manual_pause']
    assert not window.busy and not any(h['records'] for h in engine.history)
    assert card.resume.isEnabled()

    card.resume.click()
    wait(app, lambda: not window.busy and not engine.transfers.jobs())
    assert len([r for h in engine.history for r in h['records']]) == 1
    assert target.stat().st_ino == target_identity and target.read_bytes() == source.read_bytes() == contents

@pytest.mark.parametrize('delete_fails_once', [False, True])
def test_retry_finalizes_saved_cloud_receipt_without_reopening_provider(window, app, monkeypatch,
                                                                       delete_fails_once):
    import errno
    from opencommander import online_ui
    from opencommander.transfer_store import TransferStorageFull

    source_pane, target_pane = window.panes
    source = source_pane.directory / 'receipt-source.txt'
    target = target_pane.directory / source.name
    source.write_text('verified cloud contents')
    target.write_bytes(source.read_bytes())
    engine = window.engine
    job = engine.transfers.create([source], target.parent, 'keep')
    operation = engine.begin('copy')
    operation['paused'] = True
    engine.record(operation, source, target, 'copy')
    job['operation'] = operation['id']
    job.update(status='running', roots=[dict(source=str(source), target=str(target), status='done')])
    job['profiles'] = [{'id': 'missing_test_account', 'kind': 'onedrive', 'root': str(target.parent)}]
    receipt = dict(operation, transfer_id=job['id'])
    receipt.pop('paused')
    job['completion_receipt'] = receipt
    engine.transfers.save(job)
    baseline = engine.history_file.read_bytes()
    original_delete = engine.transfers.delete

    def delete(identifier):
        nonlocal delete_fails_once
        if delete_fails_once:
            delete_fails_once = False
            raise TransferStorageFull(errno.ENOSPC, 'Synthetic index deletion failure')
        return original_delete(identifier)

    monkeypatch.setattr(engine.transfers, 'delete', delete)
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *_: pytest.fail('A finalized receipt opened the provider'))
    window.resume_saved_transfers(automatic=True)
    retry = window.transfer_retry_button
    assert retry.isVisible() and job['id'] in window.transfers.storage_blocked
    assert engine.history_file.read_bytes() == baseline and not window.busy

    retry.click()
    retry.click()
    wait(app, lambda: retry.isEnabled() and not window.busy)
    if engine.transfers.jobs():
        assert len([r for group in engine.history for r in group['records']]) == 1
        retry.click()
        wait(app, lambda: not window.busy and not engine.transfers.jobs())
    [confirmed] = engine.history
    assert confirmed['id'] == operation['id'] and confirmed['transfer_id'] == job['id']
    assert 'paused' not in confirmed and len(confirmed['records']) == 1
    assert source.read_bytes() == target.read_bytes()


def test_preview_reports_size_limit_while_download_worker_still_owns_cache(window, app, monkeypatch, tmp_path):
    import threading
    from PySide6.QtGui import QColor, QImage
    from opencommander import filesystem, media

    stale = tmp_path / 'stale.mp4'
    control = tmp_path / 'control.png'
    image = QImage(24, 18, QImage.Format_RGB32)
    image.fill(QColor('green'))
    assert image.save(str(control))
    message = 'Online media too large (limit 1 MiB)'
    release = threading.Event()
    active_download = []

    def hold_download(entry, target, cancel, report, *, limit_exceeded):
        target.write_bytes(b'private intermediate data')
        active_download.append((target, cancel))
        limit_exceeded(message)
        assert release.wait(10)
        raise ValueError(message)

    monkeypatch.setattr(filesystem, 'remote_location', lambda path: path == stale)
    monkeypatch.setattr(media, 'download_online', hold_download)
    entries = [filesystem.Entry(path.name, path, False) for path in (stale, control)]
    viewer = media.MediaViewer(window, entries, 0)
    viewer.show()
    try:
        wait(app, lambda: viewer.message.text() == message)
        target, cancel = active_download[0]
        assert cancel.is_set() and window.tasks and target.exists()
        assert viewer.retry_load.isVisible() and viewer.download_progress.isHidden()
        viewer.next.click()
        wait(app, lambda: not viewer.current_image.isNull())
        assert viewer.current_image.pixelColor(12, 9) == QColor('green')
        assert target.exists()
        release.set()
        wait(app, lambda: not target.parent.exists())
        assert viewer.caption.text().endswith(control.name)
        assert viewer.current_image.pixelColor(12, 9) == QColor('green')
        assert viewer.message.text() == ''
    finally:
        release.set()
        viewer.close()
