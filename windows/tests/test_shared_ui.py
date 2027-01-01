"""The same Qt interaction tests for both desktop platforms."""
from test_ui import *


def test_windows_folder_tree_sizes_the_visible_names_after_scrolling(app):
    from PySide6.QtGui import QStandardItem, QStandardItemModel
    from PySide6.QtWidgets import QHeaderView
    from opencommander.ui import FolderTree

    tree = FolderTree(None)
    model = QStandardItemModel(tree)
    for index in range(1200):
        model.appendRow(QStandardItem(f'Folder {index}'))
    long_name = 'A long folder name that is outside the initial visible rows ' * 4
    model.appendRow(QStandardItem(long_name))
    tree.setModel(model)
    tree.setTextElideMode(Qt.ElideNone)
    tree.header().setStretchLastSection(False)
    tree.header().setSectionResizeMode(0, QHeaderView.ResizeToContents)
    tree.resize(240, 210)
    tree.show()
    try:
        wait(app, lambda: tree.verticalScrollBar().maximum() > 0)
        assert tree.horizontalScrollBar().maximum() == 0
        tree.verticalScrollBar().setValue(tree.verticalScrollBar().maximum())
        wait(app, lambda: tree.horizontalScrollBar().maximum() > 0
             and tree.columnWidth(0) >= tree.fontMetrics().horizontalAdvance(long_name))
        tree.verticalScrollBar().setValue(0)
        wait(app, lambda: tree.horizontalScrollBar().maximum() == 0)
        tree.scrollTo(model.index(model.rowCount() - 1, 0))
        assert tree.columnWidth(0) >= tree.fontMetrics().horizontalAdvance(long_name)
    finally:
        tree.close()
        tree.deleteLater()


@pytest.mark.parametrize(('language', 'expected'), [
    ('en', 'Confirm account binding for QA OneDrive'),
    ('de', 'Kontobindung für QA OneDrive bestätigen'),
])
def test_windows_online_status_waits_for_account_binding(window, language, expected):
    from opencommander.cloud_binding import CloudBindingChanged

    window.change_language(language)
    profile = {'id': 'qa-cloud', 'name': 'QA OneDrive', 'kind': 'onedrive'}
    other_profile = {'id': 'qa-other-cloud', 'name': 'Different OneDrive', 'kind': 'onedrive'}
    pane = window.panes[1]
    window.show_online_connected(profile)
    pane.online_restore = (profile, '')
    pane.show_online_restore_error(CloudBindingChanged())

    assert window.status.text() == expected
    window.update_online_listing_status(profile, state='online_connected')
    window.update_online_listing_status(other_profile, state='online_sign_in_required')
    assert window.status.text() == expected

    pane.online_restore = None
    pane.reconfirm_profile = None
    window.update_online_listing_status(profile, state='online_connected')
    assert window.status.text() == window.tr_key('online_connected').format(name=profile['name'])

    window.status.setText('Unrelated operation in progress')
    window.update_online_listing_status(profile, state='online_binding_required')
    assert window.status.text() == 'Unrelated operation in progress'


def test_windows_pane_summary_uses_selected_or_visible_file_sizes(window, app, monkeypatch):
    from PySide6.QtCore import QItemSelectionModel

    window.change_language('en')
    pane, other = window.panes
    directory = other.directory / 'Data Folder'
    directory.mkdir()
    (directory / 'Nested.txt').write_bytes(b'ignored')
    (other.directory / 'Alpha.txt').write_bytes(b'A' * 31)
    (other.directory / 'Beta.txt').write_bytes(b'B' * 59)
    other.refresh()
    wait(app, lambda: other.selected_label.text() == '0/3  ·  ≥ 90 B')

    selection = other.table.selectionModel()
    selection.select(other.proxy.index(1, 0), QItemSelectionModel.Select | QItemSelectionModel.Rows)
    assert other.selected_label.text() == '1/3  ·  31 B'
    selection.select(other.proxy.index(2, 0), QItemSelectionModel.Select | QItemSelectionModel.Rows)
    assert other.selected_label.text() == '2/3  ·  90 B'
    assert pane.selected_label.text() != other.selected_label.text()
    selection.clearSelection()

    with monkeypatch.context() as patch:
        mapped = []
        entry_at = other.entry_at

        def track_mapping(index):
            mapped.append(index.row())
            return entry_at(index)

        patch.setattr(other, 'entry_at', track_mapping)
        other.filter.setText('a')
        assert other.selected_label.text() == '0/3  ·  ≥ 90 B'
        assert not mapped

    other.filter.setText('Beta')
    assert other.selected_label.text() == '0/1  ·  59 B'
    window.change_language('de')
    assert '59 B aus bekannten Dateigrößen' in other.selected_label.toolTip()
    other.filter.setText('Folder')
    assert other.selected_label.text() == '0/1'
    assert 'Dateigrößen' not in other.selected_label.toolTip()
    other.filter.setText('No results')
    assert other.selected_label.text() == '0/0'


@pytest.mark.parametrize('language, copy_label, cut_label, transfer_label', [
    ('en', 'Copy', 'Cut', 'Copy to other pane'),
    ('de', 'Kopieren', 'Ausschneiden', 'In anderen Bereich kopieren'),
])
def test_windows_file_context_menu_separates_clipboard_and_pane_transfer(
        window, app, monkeypatch, language, copy_label, cut_label, transfer_label):
    from PySide6.QtGui import QKeySequence
    from PySide6.QtWidgets import QMenu
    from opencommander import ui

    window.change_language(language)
    pane, other = window.panes
    original = pane.directory / 'Menu fixture.txt'
    original.write_text('Context menu fixture', encoding='utf-8')
    pane.refresh()

    def row():
        return next((pane.proxy.index(i, 0) for i in range(pane.proxy.rowCount())
                     if pane.entry_at(pane.proxy.index(i, 0)).path == original), None)

    wait(app, lambda: row() is not None)
    calls = []
    monkeypatch.setattr(window, 'copy_clipboard', lambda move: calls.append(('clipboard', move)))
    monkeypatch.setattr(window, 'transfer', lambda move: calls.append(('pane', move)))

    actions = {}

    class InspectableMenu:
        def __init__(self, parent):
            self.menu = QMenu(parent)

        def __getattr__(self, key):
            return getattr(self.menu, key)

        def exec(self, *_):
            actions.update((action.text(), action) for action in self.menu.actions())

    monkeypatch.setattr(ui, 'QMenu', InspectableMenu)
    window.activate(other)
    pane.table.context_menu(pane.table.visualRect(row()).center())
    assert window.active is pane
    assert [entry.path for entry in pane.selected()] == [original]
    transfer_entry = f'{transfer_label}\tF5'
    assert {copy_label, cut_label, transfer_entry} <= actions.keys()
    assert actions[copy_label].shortcut() == QKeySequence('Ctrl+C')
    assert actions[cut_label].shortcut() == QKeySequence('Ctrl+X')
    assert actions[transfer_entry].shortcut().isEmpty()
    assert window.actions['copy'].text() == copy_label
    assert window.actions['copy'].shortcut() == QKeySequence('F5')
    for label in (copy_label, cut_label, transfer_entry):
        actions[label].trigger()
    assert calls == [('clipboard', False), ('clipboard', True), ('pane', False)]
    assert not (other.directory / original.name).exists()


@pytest.mark.parametrize('reason, focus_selected', [('Keyboard', True), ('Keyboard', False), ('Mouse', True)])
def test_windows_file_context_menu_targets_the_input_origin(window, app, monkeypatch, reason, focus_selected):
    from PySide6.QtCore import QItemSelectionModel
    from PySide6.QtGui import QContextMenuEvent
    from PySide6.QtWidgets import QMenu
    from opencommander import ui

    pane, other = window.panes
    table = pane.table
    files = [pane.directory / name for name in ('A selected.txt', 'B selected.txt', 'C pointer.txt')]
    for path in files:
        path.write_text(path.name, encoding='utf-8')
    pane.refresh()

    def matching_rows():
        indexes = (pane.proxy.index(row, 0) for row in range(pane.proxy.rowCount()))
        by_path = {pane.entry_at(index).path: index for index in indexes}
        return [by_path[path] for path in files] if all(path in by_path for path in files) else None

    wait(app, lambda: matching_rows() is not None)
    first, second, pointer = matching_rows()
    selection = table.selectionModel()
    selection.clearSelection()
    for index in (first, second):
        selection.select(index, QItemSelectionModel.Select | QItemSelectionModel.Rows)
    selection.setCurrentIndex(second if focus_selected else pointer, QItemSelectionModel.NoUpdate)
    activations, anchors = [], []
    monkeypatch.setattr(window, 'transfer', lambda move: activations.append((move, [entry.path for entry in pane.selected()])))

    class InspectableMenu:
        def __init__(self, parent):
            self.menu = QMenu(parent)

        def __getattr__(self, name):
            return getattr(self.menu, name)

        def exec(self, anchor):
            anchors.append(table.indexAt(table.viewport().mapFromGlobal(anchor)).row())
            next(action for action in self.menu.actions() if action.text().endswith('\tF5')).trigger()

    monkeypatch.setattr(ui, 'QMenu', InspectableMenu)
    window.activate(other)
    point = table.visualRect(pointer).center()
    assert table.indexAt(point).row() == pointer.row()
    event = QContextMenuEvent(getattr(QContextMenuEvent.Reason, reason), point, table.viewport().mapToGlobal(point))
    app.sendEvent(table.viewport(), event)

    expected = files[:2] if reason == 'Keyboard' else files[2:]
    assert window.active is pane
    assert [entry.path for entry in pane.selected()] == expected
    assert activations == [(False, expected)]
    assert len(anchors) == 1
    if reason == 'Keyboard':
        assert anchors[0] in (first.row(), second.row())
    else:
        assert anchors[0] == pointer.row()


def test_windows_path_field_shortens_display_without_changing_navigation(window, app, monkeypatch):
    from PySide6.QtWidgets import QStyle, QStyleOptionFrame, QStylePainter

    left, right = window.panes
    directory = left.directory / 'Long path component for the address bar' / 'Zielordner'
    directory.mkdir(parents=True)
    left.navigate(directory)
    left.table.setFocus()
    editor = left.path_edit
    frame = QStyleOptionFrame()
    editor.initStyleOption(frame)
    contents = editor.style().subElementRect(QStyle.SE_LineEditContents, frame, editor)
    padding = editor.width() - contents.marginsRemoved(editor.textMargins()).width() + 4
    minimum = editor.fontMetrics().horizontalAdvance(directory.drive + '…\\' + directory.name)
    editor.setFixedWidth(minimum + padding + 8)
    rendered = []
    draw_text = QStylePainter.drawText

    def record_text(painter, rect, flags, text):
        rendered.append(text)
        return draw_text(painter, rect, flags, text)

    monkeypatch.setattr(QStylePainter, 'drawText', record_text)
    editor.grab()
    assert rendered and rendered[-1].startswith(directory.drive)
    assert '…' in rendered[-1] and rendered[-1].endswith(directory.name)
    assert editor.text() == str(directory)

    window.focus_path()
    assert editor.hasFocus() and editor.selectedText() == str(directory)
    rendered.clear()
    editor.grab()
    assert not rendered

    editor.setText(str(right.directory))
    QTest.keyClick(editor, Qt.Key_Return)
    assert left.directory == right.directory


def test_windows_search_preserves_full_path_when_shortened(window, app, monkeypatch):
    from PySide6.QtWidgets import QStylePainter

    folder = window.panes[0].directory / ('Long search path ' * 4 + 'parent') / 'Zielordner'
    folder.mkdir(parents=True)
    match = folder / 'qa-match.txt'
    match.write_text('synthetic search fixture')
    window.show_tools('search')
    dialog = window.tools_dialog
    try:
        dialog.path.setText(str(folder))
        dialog.path.setFixedWidth(dialog.path.fontMetrics().horizontalAdvance(folder.drive + '…\\Zielordner') + 40)
        dialog.query.setFocus()
        assert not dialog.path.hasFocus()
        rendered = []
        draw_text = QStylePainter.drawText

        def record_text(painter, rect, flags, text):
            rendered.append(text)
            return draw_text(painter, rect, flags, text)

        monkeypatch.setattr(QStylePainter, 'drawText', record_text)
        dialog.path.grab()
        assert rendered and rendered[-1].startswith(folder.drive)
        assert '…' in rendered[-1] and rendered[-1].endswith(folder.name)

        dialog.path.setFocus()
        QTest.keyClick(dialog.path, Qt.Key_A, Qt.ControlModifier)
        assert dialog.path.selectedText() == str(folder)
        dialog.query.setText(match.name)
        dialog.run_button.click()
        wait(app, lambda: not dialog.pending)
        assert dialog.items.topLevelItemCount() == 1
        assert dialog.items.topLevelItem(0).toolTip(0) == str(match)
    finally:
        dialog.close()


@pytest.mark.parametrize('view_name', ['table', 'tree'])
@pytest.mark.parametrize('stale_drop_modifiers', [False, True])
@pytest.mark.parametrize(('modifier', 'toggle', 'move'), [
    (Qt.NoModifier, 0, False),
    (Qt.ShiftModifier, 0, True),
    (Qt.ControlModifier, 1, False),
    (Qt.ControlModifier | Qt.ShiftModifier, 1, None),
    (Qt.AltModifier, 1, None),
])
def test_windows_explorer_drop_modifiers(window, app, monkeypatch, view_name, stale_drop_modifiers,
                                        modifier, toggle, move):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QDragEnterEvent

    left, right = window.panes
    target = getattr(right, view_name)
    if view_name == 'tree':
        index = right.tree_model.index(str(right.directory))
        assert index.isValid()
        monkeypatch.setattr(target, 'indexAt', lambda point: index)
    source = left.directory / 'Grüße.txt'
    data = source.read_bytes()
    window.mode.setCurrentIndex(toggle)
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(source))])
    effects = Qt.CopyAction | Qt.MoveAction | Qt.LinkAction
    entering = QDragEnterEvent(QPoint(20, 250), effects, mime, Qt.LeftButton, modifier)
    target.dragEnterEvent(entering)
    assert entering.isAccepted() == (move is not None)
    if move is not None:
        assert entering.dropAction() == (Qt.MoveAction if move else Qt.CopyAction)

    drop = QDropEvent(QPointF(20, 250), effects, mime, Qt.LeftButton,
                      Qt.NoModifier if stale_drop_modifiers else modifier)
    target.dropEvent(drop)
    destination = right.directory / source.name
    if move is None:
        assert not drop.isAccepted()
        assert source.read_bytes() == data and not destination.exists() and not window.engine.history
        assert not window.engine.transfers.jobs()
        return
    assert drop.isAccepted() and drop.dropAction() == Qt.CopyAction
    wait(app, lambda: not window.busy and destination.exists())
    assert destination.read_bytes() == data and source.exists() == (not move)
    assert window.engine.history[-1]['label'] == ('move' if move else 'copy')
    window.actions['undo'].trigger()
    wait(app, lambda: not window.busy and not destination.exists())
    assert source.read_bytes() == data


def test_windows_explorer_hover_scrolls_and_stops_without_a_drop(window_without_integration_scan, app):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QDragEnterEvent, QDragLeaveEvent, QDragMoveEvent
    from opencommander.file_drag import clipped_viewport

    window = window_without_integration_scan
    window.resize(1350, 850)
    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    before = {f'Row {index:02d}.txt' for index in range(40)}
    for name in before:
        (right.directory / name).write_text(name)
    right.refresh()
    wait(app, lambda: right.proxy.rowCount() == len(before))
    table = right.table
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(source))])
    viewport = table.viewport()
    app.processEvents()
    visible = clipped_viewport(viewport, window.centralWidget())
    assert visible.height() > 24 and table.verticalScrollBar().maximum() > 0
    pos = QPoint(visible.center().x(), visible.bottom() - 8)
    table.verticalScrollBar().setValue(0)
    table.dragEnterEvent(QDragEnterEvent(pos, Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier))
    table.dragMoveEvent(QDragMoveEvent(pos, Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier))
    wait(app, lambda: table.verticalScrollBar().value() > 0, timeout=2)
    table.dragLeaveEvent(QDragLeaveEvent())
    scroll = table.verticalScrollBar().value()
    QTest.qWait(180)
    assert table.verticalScrollBar().value() == scroll
    assert source.is_file()
    assert {path.name for path in right.directory.iterdir()} == before
    assert not window.engine.history and not window.engine.transfers.jobs()


@pytest.mark.parametrize('pointer_stays_inside', [True, False])
def test_windows_explorer_hover_tracks_the_pointer_after_the_view_moves(
        window_without_integration_scan, app, pointer_stays_inside):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QDragEnterEvent, QDragLeaveEvent
    from opencommander.file_drag import clipped_viewport

    window = window_without_integration_scan
    left, right = window.panes
    for row in range(40):
        (right.directory / f'Row {row:02d}.txt').write_text(str(row), encoding='utf-8')
    right.refresh()
    wait(app, lambda: right.proxy.rowCount() == 40)
    table = right.table
    viewport = table.viewport()
    bar = table.verticalScrollBar()
    app.processEvents()
    visible = clipped_viewport(viewport, window.centralWidget())
    assert visible.height() > 90 and bar.maximum() > 0
    offset = 42 if pointer_stays_inside else 8
    position = QPoint(visible.center().x(), visible.bottom() - offset)
    stationary_pointer = viewport.mapToGlobal(position)
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(left.directory / 'Grüße.txt'))])
    bar.setValue(0)
    event = QDragEnterEvent(position, Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
    table.dragEnterEvent(event)
    assert event.isAccepted()
    window.move(window.pos() - QPoint(0, offset - 8 if pointer_stays_inside else 30))
    mapped = viewport.mapFromGlobal(stationary_pointer)
    assert visible.contains(mapped) == pointer_stays_inside
    try:
        if pointer_stays_inside:
            assert mapped.y() > visible.bottom() - 24
            wait(app, lambda: bar.value() > 0, timeout=2)
        else:
            wait(app, lambda: not table.windows_drop_hover.timer.isActive(), timeout=2)
            assert bar.value() == 0
    finally:
        table.dragLeaveEvent(QDragLeaveEvent())
    assert not window.engine.transfers.jobs() and not window.engine.history


def test_windows_explorer_hover_expands_a_tree_branch_without_dropping(window, app):
    from PySide6.QtCore import QPoint
    from PySide6.QtGui import QDragEnterEvent, QDragLeaveEvent, QDragMoveEvent

    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    branch = right.directory / 'QA expand'
    child = branch / 'QA child'
    child.mkdir(parents=True)
    tree = right.tree
    model = right.tree_model
    start = model.index(str(right.directory))
    assert start.isValid()
    tree.setRootIndex(start)
    wait(app, lambda: model.index(str(branch)).isValid())
    index = model.index(str(branch))
    tree.collapse(index)
    tree.scrollTo(index)
    wait(app, lambda: not tree.visualRect(index).isEmpty())
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(source))])
    rect = tree.visualRect(index)
    pos = QPoint(rect.left() + 20, rect.center().y())
    enter = QDragEnterEvent(pos, Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
    tree.dragEnterEvent(enter)
    assert enter.isAccepted() and not tree.isExpanded(index)
    tree.dragMoveEvent(QDragMoveEvent(pos, Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier))
    wait(app, lambda: tree.isExpanded(index) and model.index(str(child)).isValid(), timeout=2)
    tree.dragLeaveEvent(QDragLeaveEvent())
    assert source.is_file() and not list(child.iterdir())
    assert not window.engine.history and not window.engine.transfers.jobs()


def test_windows_default_manager_distinguishes_missing_and_empty_verb(window, monkeypatch):
    from PySide6.QtWidgets import QMessageBox

    monkeypatch.setattr(QMessageBox, 'exec', lambda prompt: QMessageBox.Yes)
    shell = r'Software\Classes\Directory\shell'
    backup = (r'Software\OpenCommander', 'PreviousDirectoryVerb')
    saved, _ = stub_windows_folder_association(monkeypatch)
    saved.pop((shell, ''))
    saved[backup] = 'stale previous verb'
    native_ask_default(window)
    assert saved[shell, ''] == 'OpenCommander'
    assert backup not in saved

    window.settings.setValue('windows_default_prompted', False)
    saved[shell, ''] = ''
    native_ask_default(window)
    assert saved[shell, ''] == 'OpenCommander'
    assert saved[backup] == ''


def test_windows_missing_transfer_target_requests_pause_without_marking_it_saved(window, app, monkeypatch, tmp_path):
    from threading import Event
    from types import SimpleNamespace
    from opencommander import external_cloud, integrations, transfer_store

    window.integration_timer.stop()
    wait(app, lambda: not window.integration_scanning)
    window.language = 'en'
    monkeypatch.setattr(external_cloud, 'discover', lambda: [])
    monkeypatch.setattr(integrations, 'invoke', lambda **_kwargs: [])
    target = tmp_path / 'mounted-target'
    target.mkdir()
    monkeypatch.setattr(transfer_store, 'mount_identity',
                        lambda path: None if Path(path) == target else {'filesystem': 'NTFS'})
    mount = {'root': str(target), 'filesystem': 'fuse.rclone', 'device': str(target)}
    job = window.engine.transfers.create([tmp_path / 'own-file.txt'], target, 'keep',
                                        [{'path': str(target), 'mount': mount}])
    other = window.engine.transfers.create([tmp_path / 'other-file.txt'], tmp_path, 'keep')
    cards = []
    for transfer in (job, other):
        card = window.transfers.add(transfer)
        card.engine = SimpleNamespace(pause=Event(), cancel=Event())
        card.task = object()
        card.state = 'running'
        window.transfers.active[transfer['id']] = card
        cards.append(card)
    affected, unaffected = cards
    try:
        window.scan_integrations()
        wait(app, lambda: not window.integration_scanning)
        assert affected.state == 'pausing'
        assert affected.engine.pause.is_set() and affected.engine.cancel.is_set()
        assert 'Destination disconnected' in affected.title.text()
        assert window.engine.transfers.get(job['id'])['status'] != 'paused'
        assert unaffected.state == 'running' and not unaffected.engine.cancel.is_set()
    finally:
        for card in cards:
            window.transfers.active.pop(card.job['id'])
            window.engine.transfers.delete(card.job['id'])
            card.state = 'cancelled'
        window.transfers.clear_completed()


def test_unmounted_windows_portable_device_visibility_is_persisted(window, app, monkeypatch):
    from PySide6.QtCore import QSettings
    from opencommander import windows_devices
    from opencommander.location_preferences import load_preferences

    window.integration_timer.stop()
    wait(app, lambda: not window.integration_scanning)
    path = window.state_dir / 'device-mount'
    monkeypatch.setattr(windows_devices, 'paths', lambda identifier: (path, path.parent / 'device-private'))
    device = dict(id='wpd:qa-portable-device', name='QA portable device (MTP)',
                  kind='MTP', path='', mounted=False)

    def labels():
        return [button.text() for button in window.place_buttons]

    window.integration_locations = [device]
    window.update_places()
    assert device['name'] in labels()
    window.location_settings()
    dialog = window.location_settings_dialog
    row = next(index for index, value in enumerate(dialog.rows) if value['name'] == device['name'])
    dialog.table.item(row, 0).setCheckState(Qt.Unchecked)
    assert device['name'] not in labels()
    dialog.close()

    saved = QSettings(window.settings.fileName(), QSettings.IniFormat)
    window.location_preferences = load_preferences(saved.value('locations', '[]'))
    window.integration_locations = [dict(device, path=str(path), mounted=True)]
    window.update_places()
    assert device['name'] not in labels()
    window.integration_locations = [device]
    window.update_places()
    assert device['name'] not in labels()

    window.location_settings()
    dialog = window.location_settings_dialog
    row = next(index for index, value in enumerate(dialog.rows) if value['name'] == device['name'])
    dialog.table.item(row, 0).setCheckState(Qt.Checked)
    assert device['name'] in labels()


def test_windows_portable_device_uses_device_icon(app):
    from PySide6.QtGui import QIcon
    from PySide6.QtWidgets import QStyle
    from opencommander.places_ui import drive_icon

    if app.platformName() != 'windows':
        pytest.skip('requires the native Windows device icon theme')
    portable = drive_icon(app.style(), 'MTP').pixmap(24).toImage()
    phone_receiver = QIcon.fromTheme(QIcon.ThemeIcon.Phone).pixmap(24).toImage()
    disk = app.style().standardIcon(QStyle.SP_DriveHDIcon).pixmap(24).toImage()
    assert not portable.isNull()
    assert portable != phone_receiver
    assert portable != disk


@pytest.mark.parametrize('result', ['mounted', 'path_missing', 'pane_changed'])
def test_windows_connections_opens_just_mounted_device(window_without_integration_scan, app, monkeypatch, tmp_path, result):
    from opencommander import integrations

    window = window_without_integration_scan
    mount = tmp_path / 'Device'
    mount.mkdir()
    changed = tmp_path / 'Other folder'
    changed.mkdir()
    device = dict(id='wpd:test-device', name='Portable test device', kind='MTP', path='',
                  mounted=False, eject=False, unmount=False)
    calls = []

    def invoke(action='list', identifier=''):
        calls.append((action, identifier))
        if action == 'mount' and result != 'path_missing':
            return [dict(device, path=str(mount), mounted=True, unmount=True)]
        return [device]

    monkeypatch.setattr(integrations, 'invoke', invoke)
    pane = window.active
    original = pane.directory
    window.connections()
    dialog = window.connections_dialog
    dialog.timer.stop()
    try:
        wait(app, lambda: not dialog.pending)
        dialog.items.setCurrentRow(0)
        dialog.open_selected()
        if result == 'pane_changed':
            pane.navigate(changed)
        wait(app, lambda: not dialog.pending)
        assert calls == [('list', ''), ('mount', device['id'])]
        if result == 'mounted':
            assert pane.directory == mount
            assert not dialog.isVisible()
        else:
            assert pane.directory == (changed if result == 'pane_changed' else original)
            assert dialog.isVisible()
            if result == 'path_missing':
                assert dialog.status.text()
    finally:
        dialog.close()


@pytest.mark.parametrize('paused', [False, True])
def test_windows_portable_disconnect_preserves_pane_and_pending_transfers(
        window_without_integration_scan, app, monkeypatch, tmp_path, paused):
    from PySide6.QtWidgets import QMessageBox
    from opencommander import integrations

    window = window_without_integration_scan
    window.change_language('de' if paused else 'en')
    left, right = window.panes
    previous, control = left.directory, right.directory
    mount = tmp_path / 'Portable'
    mount.mkdir()
    source = mount / 'source.txt'
    source.write_bytes(b'portable test data')
    device = dict(id='wpd:test-device', name='Portable test device', kind='MTP', path=str(mount),
                  mounted=True, eject=False, unmount=True)
    history = []

    def invoke(action='list', identifier=''):
        history.append((action, identifier))
        return [dict(device, path='', mounted=False, unmount=False)] if action == 'unmount' else [device]

    monkeypatch.setattr(integrations, 'invoke', invoke)
    monkeypatch.setattr(QMessageBox, 'question', lambda *args: QMessageBox.Yes)
    left.navigate(mount)
    if paused:
        job = window.engine.transfers.create([source], control, 'keep', [])
        card = window.transfers.add(job)
        card.state = 'paused'
    window.connections()
    dialog = window.connections_dialog
    dialog.timer.stop()
    try:
        wait(app, lambda: not dialog.pending)
        dialog.items.setCurrentRow(0)
        dialog.disconnect()
        wait(app, lambda: not dialog.pending)
        if paused:
            assert history == [('list', '')]
            assert left.directory == mount and card.state == 'paused'
            assert dialog.status.text() == 'Ein offener Auftrag verwendet diesen Datenträger.'
        else:
            assert history == [('list', ''), ('unmount', device['id'])]
            assert left.directory == previous
            assert dialog.status.text() == 'Portable device disconnected.'
        assert right.directory == control
        assert source.read_bytes() == b'portable test data'
    finally:
        dialog.close()


def test_windows_webdav_connection_opens_the_selected_folder(window_without_integration_scan, app, monkeypatch, tmp_path):
    from opencommander import integrations, windows_native

    window = window_without_integration_scan
    folder = tmp_path / 'WebDAV test folder'
    folder.mkdir()
    uri = 'davs://localhost:8443/test'
    calls = []

    def invoke(action='list', identifier=''):
        calls.append((action, identifier))
        return []

    monkeypatch.setattr(integrations, 'invoke', invoke)
    monkeypatch.setattr(windows_native, 'network_path', lambda address: str(folder))
    window.connections()
    dialog = window.connections_dialog
    dialog.timer.stop()
    try:
        wait(app, lambda: not dialog.pending)
        dialog.address.setText(uri)
        dialog.connect_network()
        wait(app, lambda: not dialog.pending)
        assert calls == [('list', ''), ('connect', uri)]
        assert window.active.directory == folder
        assert not dialog.isVisible()
    finally:
        dialog.close()


@pytest.mark.parametrize('keyboard', [False, True])
def test_windows_parent_navigation_reveals_the_previous_folder(window_without_integration_scan, app, keyboard):
    from PySide6.QtWidgets import QAbstractButton

    window = window_without_integration_scan
    pane, sibling = window.panes
    sibling_path = sibling.directory
    parent = pane.directory
    for number in range(46):
        (parent / f'A Fixture {number:02}').mkdir()
    child = parent / 'ZZ Previous folder'
    child.mkdir()
    witness = child / 'fixture.txt'
    witness.write_bytes(b'unchanged navigation fixture')

    window.resize(790, 510)
    pane.navigate(child)
    wait(app, lambda: pane.proxy.rowCount() == 1)
    window.activateWindow()
    if keyboard:
        pane.table.setFocus()
        wait(app, pane.table.hasFocus)
        QTest.keyClick(pane.table, Qt.Key_Up, Qt.AltModifier)
    else:
        up = next(button for button in pane.findChildren(QAbstractButton) if button.text() == '↑')
        up.setFocus()
        up.click()

    wait(app, lambda: [entry.path for entry in pane.selected()] == [child])
    table = pane.table
    viewports = (table.viewport(), window.content_splitter.widget(0).viewport(), window.centralWidget().viewport())

    def visible_row():
        row = table.visualRect(table.currentIndex())
        return row.isValid() and all(viewport.rect().contains(table.viewport().mapTo(viewport, corner))
                                     for viewport in viewports for corner in (row.topLeft(), row.bottomLeft()))

    wait(app, visible_row, timeout=3)
    assert pane.directory == parent and sibling.directory == sibling_path
    assert witness.read_bytes() == b'unchanged navigation fixture'


def test_windows_native_title_bars_follow_theme(tmp_path, app):
    import ctypes
    from ctypes import wintypes

    if app.platformName() != 'windows' or sys.getwindowsversion().build < 22000:
        pytest.skip('requires Windows 11 native window frames')
    hints = app.styleHints()
    if hints.accessibility().contrastPreference() == Qt.ContrastPreference.HighContrast:
        pytest.skip('system high contrast owns the native window frame')
    attribute = ctypes.windll.dwmapi.DwmGetWindowAttribute
    attribute.argtypes = [wintypes.HWND, wintypes.DWORD, ctypes.c_void_p, wintypes.DWORD]
    attribute.restype = ctypes.c_long

    def dark_frame(widget):
        value = wintypes.BOOL()
        assert attribute(int(widget.winId()), 20, ctypes.byref(value), ctypes.sizeof(value)) == 0
        return bool(value.value)

    window = MainWindow(tmp_path / 'state', tmp_path, tmp_path)
    try:
        window.dark = True
        window.apply_theme()
        window.show()
        window.help()
        dialog = window.help_dialog
        wait(app, lambda: dialog.isVisible() and dark_frame(window) and dark_frame(dialog))
        window.toggle_theme()
        wait(app, lambda: not dark_frame(window) and not dark_frame(dialog))
        window.toggle_theme()
        wait(app, lambda: dark_frame(window) and dark_frame(dialog))
    finally:
        window.close()
        wait(app, lambda: not window.isVisible() and not window.tasks)
        hints.unsetColorScheme()


@pytest.mark.parametrize(('language', 'failure', 'message'), [
    ('de', 'metadata', 'Ordner «QA OneDrive» wurde erstellt. Rückgängig ist nicht verfügbar.'),
    ('en', 'account', 'Folder “QA OneDrive” was created. Undo is unavailable.'),
])
def test_onedrive_created_folder_without_undo_proof(window, app, monkeypatch, language, failure, message):
    from PySide6.QtWidgets import QInputDialog
    from opencommander import external_cloud, operations
    from opencommander.cloud_listing import CloudAccountCheckError

    window.language = language
    directory = window.panes[0].directory
    window.activate(window.panes[0])
    window.engine.mkdir(directory, 'Earlier operation')
    target = directory / 'QA OneDrive'
    match = external_cloud.profile_at_path

    def profile_at_path(owner, path, kinds=None):
        if owner is window and path == directory and kinds == {'onedrive'}:
            return {'kind': 'onedrive'}, ''
        return match(owner, path, kinds)

    monkeypatch.setattr(external_cloud, 'profile_at_path', profile_at_path)
    monkeypatch.setattr(QInputDialog, 'getText', lambda *args: (target.name, True))
    if failure == 'metadata':
        snapshot = operations.safe_snapshot
        monkeypatch.setattr(operations, 'safe_snapshot',
                            lambda path, *args, **kwargs: None if Path(path).name == target.name else snapshot(path, *args, **kwargs))
    else:
        record = window.engine.record

        def record_with_changed_binding(operation, source, destination, *args):
            if destination.name == target.name:
                raise CloudAccountCheckError('Cannot verify the provider account')
            return record(operation, source, destination, *args)

        monkeypatch.setattr(window.engine, 'record', record_with_changed_binding)

    window.history_dock.show()
    signals = QSignalSpy(window.operation_finished)
    window.new_folder()
    wait(app, lambda: signals.count() == 1)
    assert signals.at(0)[0] is None
    assert target.is_dir() and list(target.iterdir()) == []
    assert window.status.text() == message
    assert len(window.engine.history) == 2
    operation = window.engine.history[-1]
    assert operation['undo_unavailable'] and not operation.get('error') and len(operation['records']) == 1
    assert operation['records'][0]['snapshot'] is None
    wait(app, lambda: 0 in window.history_cards)
    assert window.history_list.item(0).data(Qt.UserRole) == operation['id']
    assert window.history_cards[0].undo_button.isHidden()
    assert not window.actions['undo'].isEnabled()

    window.engine.undo(operation['id'])
    assert target.is_dir() and (directory / 'Earlier operation').is_dir()
    window.new_folder()
    wait(app, lambda: signals.count() == 2)
    assert isinstance(signals.at(1)[0], FileExistsError)
    assert target.is_dir() and len(window.engine.history) == 2


@pytest.mark.parametrize('provider', ['dropbox', 'onedrive'])
@pytest.mark.parametrize('after_scan', [False, True])
def test_windows_custom_sync_location_and_junction_cannot_use_local_trash(window, tmp_path, monkeypatch,
                                                                        provider, after_scan):
    import _winapi
    import json
    from opencommander import cloud_trash, filesystem
    from opencommander.filesystem import Entry
    from PySide6.QtWidgets import QMessageBox

    sync = tmp_path / 'Company Sync Area'
    sync.mkdir()
    filename = sync / 'guard.txt'
    filename.write_bytes(b'guarded content')
    alias = tmp_path / 'sync shortcut'
    _winapi.CreateJunction(str(sync), str(alias))
    app_data = tmp_path / 'appdata'
    monkeypatch.setenv('LOCALAPPDATA', str(app_data))
    if provider == 'onedrive':
        monkeypatch.setenv('OneDrive', str(sync))
    else:
        dropbox = app_data / 'Dropbox'
        dropbox.mkdir(parents=True)
        (dropbox / 'info.json').write_text(json.dumps({'personal': {'path': str(sync)}}), encoding='utf-8')
    if after_scan:
        roots = filesystem.cloud_locations(with_providers=True)
        assert roots[sync] == provider
        monkeypatch.setattr(window, 'local_cloud_providers', roots, raising=False)
    else:
        monkeypatch.delattr(window, 'local_cloud_providers', raising=False)
    warnings = []
    monkeypatch.setattr(QMessageBox, 'information', lambda owner, title, message: warnings.append(message))
    monkeypatch.setattr(QMessageBox, 'question', lambda *_: pytest.fail('Local trash confirmation appeared'))
    try:
        for path in (filename, alias / filename.name):
            assert cloud_trash.provider_for(window, path) == provider
            assert window.confirm_removal([Entry(path.name, path, False)], window) is None
        assert len(warnings) == 2 and all('provider website' in text for text in warnings)
        assert filename.read_bytes() == b'guarded content' and not window.engine.history
    finally:
        alias.rmdir()


def test_windows_registered_sync_folder_cannot_enter_local_trash(window, tmp_path, monkeypatch):
    from opencommander import cloud_trash, windows_native
    from opencommander.filesystem import Entry
    from PySide6.QtWidgets import QMessageBox

    folder = tmp_path / 'Unknown Sync Offering'
    folder.mkdir()
    pending_upload = folder / 'new local file.txt'
    pending_upload.write_bytes(b'waiting for upload')
    lookups = []

    def query(path, kind, buffer, size, length):
        lookups.append((Path(path), kind))
        return 0 if Path(path) == folder else -1

    monkeypatch.setattr(windows_native, '_sync_root_query', lambda: query)
    monkeypatch.setattr(window, 'local_cloud_providers', {}, raising=False)
    monkeypatch.setattr(QMessageBox, 'information', lambda *_: None)
    monkeypatch.setattr(QMessageBox, 'question', lambda *_: pytest.fail('Local trash confirmation appeared'))
    assert cloud_trash.provider_for(window, folder) == 'sync'
    assert window.confirm_removal([Entry(folder.name, folder, True)], window) is None
    window.run_trash([folder])
    assert (folder, 0) in lookups
    assert pending_upload.read_bytes() == b'waiting for upload'
    assert not window.engine.history
    assert 'provider website' in window.status.text()


def test_windows_history_keeps_long_source_and_destination_on_separate_lines(window, app):
    from opencommander.controls import ElidedLabel

    window.language = 'en'
    left, right = (pane.directory for pane in window.panes)
    source_dir = left / ('source-folder-' * 6)
    destination_dir = right / ('destination-folder-' * 6)
    source_dir.mkdir()
    destination_dir.mkdir()
    source = source_dir / 'Gruesse aus Windows.txt'
    source.write_bytes(b'history path test')
    window.engine.transfer([source], destination_dir)
    window.resize(900, 600)
    window.history_dock.show()
    wait(app, lambda: bool(window.history_cards))

    card, = window.history_cards.values()
    shown = card.findChildren(ElidedLabel)
    assert len(shown) == 2
    wait(app, lambda: all(label.contentsRect().width() > 0 for label in shown))
    expected = [str(source), str(destination_dir / source.name)]
    assert [label.text() for label in shown] == expected
    assert [label.toolTip() for label in shown] == expected
    assert [label.accessibleName() for label in shown] == [f'Source: {expected[0]}', f'Destination: {expected[1]}']
    assert shown[0].geometry().bottom() < shown[1].geometry().top()
    for label in shown:
        assert not label.wordWrap()
        width = label.contentsRect().width()
        visible = label.fontMetrics().elidedText(label.text(), label.elide_mode, width)
        assert visible.endswith(source.suffix) and visible.startswith("\u2026")


def test_windows_history_window_survives_restart_and_stays_docked_after_reattach(window, app, tmp_path, monkeypatch):
    from PySide6.QtWidgets import QAbstractButton
    from opencommander.ui import MainWindow

    monkeypatch.setattr(MainWindow, 'scan_integrations', lambda self: None)
    directories = [pane.directory for pane in window.panes]
    profile = tmp_path / 'history-restart'
    source = directories[0] / 'Grüße.txt'
    target = directories[1] / source.name

    def reopen():
        instance = MainWindow(profile, *directories)
        instance.show()
        wait(app, instance.isVisible)
        return instance

    def title_controls(instance, detach, close):
        buttons = [instance.history_dock.findChild(QAbstractButton, name) for name in
                   ('qt_dockwidget_floatbutton', 'qt_dockwidget_closebutton')]
        return [(button.accessibleName(), button.toolTip()) for button in buttons] == [
            (detach, detach), (close, close)]

    first = reopen()
    first.change_language('de')
    first.engine.transfer([source], directories[1])
    first.history_dock.show()
    wait(app, lambda: title_controls(first, 'Historie abtrennen', 'Historie schliessen'))
    first.history_dock.setFloating(True)
    wait(app, first.history_reattach_button.isVisible)
    first.close()
    wait(app, lambda: not first.isVisible())

    second = reopen()
    wait(app, lambda: second.history_dock.isVisible() and bool(second.history_cards))
    assert second.history_dock.isFloating() and second.history_reattach_button.isVisible()
    QTest.mouseClick(second.history_reattach_button, Qt.LeftButton)
    assert not second.history_dock.isFloating() and second.history_dock.isVisible()
    wait(app, lambda: title_controls(second, 'Historie abtrennen', 'Historie schliessen'))
    second.change_language('en')
    wait(app, lambda: title_controls(second, 'Detach history', 'Close history'))
    second.close()
    wait(app, lambda: not second.isVisible())

    third = reopen()
    wait(app, lambda: third.history_dock.isVisible() and bool(third.history_cards))
    assert not third.history_dock.isFloating() and not third.history_reattach_button.isVisible()
    wait(app, lambda: title_controls(third, 'Detach history', 'Close history'))
    card, = third.history_cards.values()
    QTest.mouseClick(card.undo_button, Qt.LeftButton)
    wait(app, lambda: not third.busy and not target.exists())
    assert source.is_file() and not third.engine.history
    third.history_dock.setFloating(True)
    third.history_dock.close()
    third.close()
    wait(app, lambda: not third.isVisible())

    fourth = reopen()
    assert fourth.history_dock.isHidden()
    fourth.toggle_history()
    wait(app, fourth.history_reattach_button.isVisible)
    assert fourth.history_dock.isFloating()
    fourth.close()
    wait(app, lambda: not fourth.isVisible())


@pytest.mark.parametrize('language, title, contents, dismiss', [
    ('de', 'Teilen mit Link', 'diesen Ordner und seinen Inhalt', 'Abbrechen'),
    ('en', 'Share with link', 'this folder and its contents', 'Cancel'),
])
def test_windows_share_folder_warning_and_cancel_follow_selected_language(window, app, monkeypatch,
                                                                         language, title, contents, dismiss):
    from PySide6.QtCore import QTimer, Qt
    from PySide6.QtTest import QTest
    from PySide6.QtWidgets import QLabel, QMenu
    from types import SimpleNamespace
    from opencommander import cloud_actions, online_ui
    from opencommander.filesystem import Entry

    window.change_language(language)
    profile = dict(id='oc_folder', kind='drive', name='Drive')
    window.online_profiles = [profile]
    config = cloud_actions.config_for(window, profile)
    config.parent.mkdir(parents=True, exist_ok=True)
    config.write_text('[oc_folder]\ntype = drive\n', encoding='utf-8')
    name = 'Projektordner 日本語 %@ 100%'
    path = online_ui.mount_path(window.state_dir, profile['id']) / name
    entry = Entry(name, path, True, provider_id='dirID', provider_version=('dirID', True))
    requests = []
    monkeypatch.setattr(cloud_actions, 'share_selected', lambda *args: requests.append(args))
    menu = QMenu(window)
    cloud_actions.add_cloud_actions(menu, SimpleNamespace(main=window, archive=None, selected=lambda: [entry]))
    submenu = next(item.menu() for item in menu.actions() if item.menu())
    share = submenu.actions()[0]
    assert share.text() == title + ' …'
    observations = {}

    def inspect_and_cancel():
        dialog = app.activeModalWidget()
        observations.update(title=dialog.windowTitle(), warning=dialog.message.text(),
                            displayed_names=[item.text() for item in dialog.findChildren(QLabel)],
                            link=dialog.url.text(), button=dialog.close_button.text())
        QTest.mouseClick(dialog.close_button, Qt.LeftButton)

    QTimer.singleShot(0, inspect_and_cancel)
    share.trigger()
    assert observations['title'] == title and observations['button'] == dismiss
    assert contents in observations['warning'] and 'Drive · ' + name in observations['displayed_names']
    assert not observations['link'] and not requests and not window.engine.history and not window.engine.transfers.jobs()


@pytest.mark.parametrize('language, online_places_open', [
    ('de', False), ('de', True), ('en', False), ('en', True),
])
def test_windows_share_cancellation_warning_remains_visible(window, app, monkeypatch, language, online_places_open):
    from threading import Event
    from PySide6.QtWidgets import QMessageBox
    from opencommander import cloud_actions
    from opencommander.filesystem import Entry
    from opencommander.ui import Task

    window.change_language(language)
    if online_places_open:
        window.online_locations()

    profile = {'id': 'oc_test', 'kind': 'drive', 'name': 'Drive QA'}
    entry = Entry('Own sample.txt', window.panes[0].directory / 'Own sample.txt', False)
    requested = Event()
    release = Event()
    release_other = Event()
    requests = []

    def held_response(_main, _selection, cancel):
        requests.append('create')
        requested.set()
        if not release.wait(12):
            raise RuntimeError('Test response not released')
        assert cancel.is_set()
        return 'https://drive.google.com/open?id=synthetic'

    monkeypatch.setattr(cloud_actions, 'share_selected', held_response)
    dialog = cloud_actions.ShareDialog(window, profile, entry.name, entry, selection=object())
    dialog.show()
    # Device discovery or a pane refresh may still be running when the share response arrives.
    other_task = Task(release_other.wait)
    window.start_background(other_task)
    scheduled = []
    start_background = window.start_background

    def capture_share_task(task):
        scheduled.append(task)
        start_background(task)

    try:
        with monkeypatch.context() as patch:
            patch.setattr(window, 'start_background', capture_share_task)
            QTest.mouseClick(dialog.create, Qt.LeftButton)
        share_task, = scheduled
        wait(app, requested.is_set)
        QTest.mouseClick(dialog.close_button, Qt.LeftButton)
        assert not dialog.isVisible()
        notice = app.activeModalWidget()
        assert isinstance(notice, QMessageBox)
        assert notice.objectName() == 'cloudShareCancellationNotice'
        assert ('Link kann beim Anbieter weiterhin aktiv sein' if language == 'de'
                else 'link may still be active at the provider') in notice.text()
        assert requests == ['create']
        assert not dialog.url.text() and not dialog.copy.isEnabled() and not dialog.open.isEnabled()

        release.set()
        wait(app, lambda: share_task not in window.tasks)
        assert other_task in window.tasks
        assert notice.isVisible()
        assert not dialog.url.text() and not dialog.copy.isEnabled() and not dialog.open.isEnabled()
        QTest.mouseClick(notice.button(QMessageBox.Ok), Qt.LeftButton)
        assert app.activeModalWidget() is None
    finally:
        release.set()
        release_other.set()
        wait(app, lambda: other_task not in window.tasks)


def test_windows_archive_drop_remains_readable_by_late_shell_copy(window, app, monkeypatch, tmp_path):
    import os
    import pythoncom
    from win32com.shell import shell, shellcon
    from opencommander.file_drag import ARCHIVE_EXPORT_MAX_AGE, prune_archive_exports

    pane, archive, name = archive_drag_fixture(window, app)
    offered = []

    def accept(paths, preview, cursor, blocked_cursor, move, *, reenter, preserve_names, explorer_may_trim,
               virtual_export):
        assert not move and preserve_names and not explorer_may_trim and virtual_export is None
        offered.extend(paths)
        return True

    monkeypatch.setattr(pane.table, 'export_drag', accept)
    pane.table.startDrag(Qt.CopyAction)
    pane.table.file_drag.export_native()
    assert {path.name for path in offered} == {name, 'folder.with.dot'}
    destination = tmp_path / 'shell-target'
    destination.mkdir()
    operation = pythoncom.CoCreateInstance(shell.CLSID_FileOperation, None, pythoncom.CLSCTX_INPROC_SERVER,
                                           shell.IID_IFileOperation)
    operation.SetOperationFlags(shellcon.FOF_SILENT | shellcon.FOF_NOERRORUI | shellcon.FOF_NOCONFIRMATION)
    target = shell.SHCreateItemFromParsingName(str(destination), None, shell.IID_IShellItem)
    for path in offered:
        item = shell.SHCreateItemFromParsingName(str(path), None, shell.IID_IShellItem)
        operation.CopyItem(item, target, None, None)
    operation.PerformOperations()
    assert not operation.GetAnyOperationsAborted()
    exported_files = [path for path in destination.iterdir() if path.is_file()]
    exported_file, = exported_files
    assert exported_file.name in (name, name.lstrip(' '))
    assert exported_file.read_text() == 'member bytes'
    assert (destination / 'folder.with.dot/nested.txt').read_text() == 'folder bytes'
    assert archive.exists()

    staged = offered[0].parent
    unknown = staged.parent / 'non-export'
    unknown.mkdir()
    prune_archive_exports(window.state_dir)
    assert staged.exists()
    expired = time.time() - ARCHIVE_EXPORT_MAX_AGE - 5
    os.utime(staged, (expired, expired))
    os.utime(unknown, (expired, expired))
    prune_archive_exports(window.state_dir)
    assert not staged.exists() and unknown.exists()


def test_windows_drop_rejects_destination_replaced_during_conflict(window, app, monkeypatch):
    from PySide6.QtCore import QMimeData, QPointF, QUrl, Qt
    from PySide6.QtGui import QDropEvent

    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    target = right.directory
    previous = target.with_name('original-drop-target')
    (target / source.name).write_bytes(b'keep this existing file')

    def confirm(collisions, move=False):
        assert collisions == [source.name]
        target.rename(previous)
        target.mkdir()
        (target / 'marker.txt').write_bytes(b'keep replacement marker')
        return 'replace'

    monkeypatch.setattr(window, 'conflict_mode', confirm)
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(source))])
    event = QDropEvent(QPointF(20, 260), Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
    right.table.dropEvent(event)
    assert event.isAccepted()
    assert 'The destination folder changed' in window.status.text()
    assert not window.engine.transfers.jobs() and not window.engine.history
    assert (previous / source.name).read_bytes() == b'keep this existing file'
    assert [item.name for item in target.iterdir()] == ['marker.txt']


@pytest.mark.parametrize('changed_before_provider', [False, True])
def test_windows_checks_cloud_transfer_destination_on_both_sides_of_provider_access(window, monkeypatch,
                                                                                 changed_before_provider):
    from opencommander import online_ui
    from opencommander.operations import SafetyError
    from opencommander.server_connections import write_config
    from opencommander.transfer_store import guards_for

    profile = dict(id='oc_qadrop', kind='dropbox', name='Dropbox test place')
    configuration = online_ui.private_config_path(window.state_dir)
    configuration.parent.mkdir(parents=True, exist_ok=True)
    write_config(configuration, profile['id'], dict(type='dropbox', token='{"access_token":"fixture"}'))
    root = online_ui.mount_path(window.state_dir, profile['id'])
    root.mkdir(parents=True, exist_ok=True)
    source = root / 'data.txt'
    source.write_bytes(b'isolated provider data')
    target = window.panes[1].directory
    previous = target.with_name('cloud-original-target')
    window.online_profiles = [profile]
    job = window.engine.transfers.create([source], target, 'keep', guards_for([source, target]),
                                         [dict(**profile, root=str(root), remote_directory='')])
    calls = []

    def swap_target():
        target.rename(previous)
        target.mkdir()
        (target / 'marker.txt').write_bytes(b'untouched marker')

    def connect_provider(*args):
        calls.append('provider')
        swap_target()

    monkeypatch.setattr(online_ui, 'mount_profile', connect_provider)
    if changed_before_provider:
        swap_target()
    with pytest.raises(SafetyError, match='Destination folder is missing or was replaced'):
        window.run_copy_job(job['id'])
    assert calls == ([] if changed_before_provider else ['provider'])
    assert not window.engine.history and window.engine.transfers.get(job['id'])['status'] == 'blocked'
    assert source.read_bytes() == b'isolated provider data'
    assert [item.name for item in target.iterdir()] == ['marker.txt']


def test_windows_transfer_cards_follow_visual_order_and_escape_returns_to_files(window):
    from PySide6.QtCore import Qt
    from PySide6.QtTest import QTest
    from PySide6.QtWidgets import QApplication

    source, target = (pane.directory for pane in window.panes)
    cards = []
    for index, state in enumerate(('complete', 'paused', 'paused', 'paused')):
        path = source / f'transfer-{index}.txt'
        path.write_bytes(bytes([index]))
        job = window.engine.transfers.create([path], target, 'keep')
        job.update(status=state, manual_pause=True)
        window.engine.transfers.save(job)
        cards.append(window.transfers.add(job))
    order = [card.job['id'] for card in cards]
    journal = window.engine.transfers.jobs()
    window.transfers.render()
    window.transfers.toggle.setChecked(False)
    window.show()
    window.activateWindow()
    QTest.qWait(30)
    table = window.active.table
    table.setFocus()

    QTest.keyClick(table, Qt.Key_T, Qt.ControlModifier | Qt.ShiftModifier)
    assert QApplication.focusWidget() is cards[-1]
    QTest.keyClick(cards[-1], Qt.Key_Tab)
    assert QApplication.focusWidget() is cards[-2]
    QTest.keyClick(cards[-2], Qt.Key_Space)
    assert [card.minimize.isChecked() for card in cards] == [True, True, False, True]
    QTest.keyClick(cards[-2], Qt.Key_Tab, Qt.ShiftModifier)
    assert QApplication.focusWidget() is cards[-1]
    QTest.keyClick(cards[-1], Qt.Key_Escape)
    assert QApplication.focusWidget() is table and not window.transfers.body.isVisible()
    assert [job['id'] for job in window.engine.transfers.jobs()] == order
    assert window.engine.transfers.jobs() == journal
    assert not tuple(target.iterdir())
    assert [(source / f'transfer-{i}.txt').read_bytes() for i in range(4)] == [bytes([i]) for i in range(4)]


def test_windows_folder_transfer_estimate_requires_agreeing_file_and_byte_progress(window, monkeypatch):
    from types import SimpleNamespace
    from opencommander import transfers_ui

    now = [100.0]
    monkeypatch.setattr(transfers_ui, 'time', SimpleNamespace(monotonic=lambda: now[0]))
    source, target = (pane.directory for pane in window.panes)
    job = window.engine.transfers.create([source / 'tree'], target, 'keep')
    card = window.transfers.add(job)
    card.state = 'running'
    card.started = 99.5
    progress = dict(phase='copying', name='tree', has_directories=True, bytes_done=2048,
                    bytes_total=8192, files_done=2, files_total=8)
    card.metrics = progress
    first = card.render()
    assert 'Restzeit unbekannt' in first and 'KiB/s' not in first

    now[0] += 1
    card.metrics = dict(progress, bytes_done=3072, files_done=3)
    details = card.render()
    assert 'Rest ca.' in details and '1.0 KiB/s' in details
    now[0] += 1
    card.metrics = dict(progress, bytes_done=6144)
    details = card.render()
    assert 'Restzeit unbekannt' in details and '3.0 KiB/s' in details

    card.metrics = dict(progress, bytes_done=4096, files_done=4, bytes_resumed=3072, files_resumed=3)
    details = card.render()
    assert 'Restzeit unbekannt' in details and 'KiB/s' not in details
    now[0] += 1
    card.metrics = dict(progress, bytes_done=5120, files_done=5, bytes_resumed=3072, files_resumed=3)
    assert 'Rest ca.' in card.render()

    card.metrics = dict(card.metrics, phase='downloading_onedrive', download_bytes=2048, download_total=4096)
    details = card.render()
    assert 'Heruntergeladen' in details and 'KiB/s' not in details
    now[0] += 1
    card.metrics = dict(progress, bytes_done=6144, files_done=6, bytes_resumed=3072, files_resumed=3)
    assert 'KiB/s' not in card.render()
    now[0] += 6
    assert 'Restzeit unbekannt' in card.render()

    card.metrics = dict(progress, phase='verifying', bytes_done=8192, files_done=8, verify_bytes_checked=8192)
    assert 'Rest ca.' not in card.render()
    assert card.progress.value() == 99
    card.state = 'complete'
    assert 'Rest ca.' not in card.render()
    assert card.progress.value() == 100
    window.engine.transfers.delete(job['id'])



@pytest.mark.parametrize('scenario', ['save', 'cancel', 'changed', 'conflict'])
def test_open_with_saves_verified_local_cloud_copy(window, app, monkeypatch, scenario):
    from opencommander import cloud_trash, external_cloud, integrations
    from opencommander.operations import SafetyError
    from PySide6.QtWidgets import QFileDialog

    source_pane, target_pane = window.panes
    source = source_pane.directory / 'Grüße.txt'
    target = target_pane.directory / source.name
    before = source.read_bytes()
    if scenario == 'conflict':
        target.write_bytes(b'Existing local file')
    window.activate(source_pane)
    source_pane.table.selectRow(0)

    profile = {'kind': 'dropbox', 'name': 'Test Dropbox'}
    selection = object()
    monkeypatch.setattr(external_cloud, 'profile_at_path',
                        lambda *_: (profile, source.name))
    monkeypatch.setattr(cloud_trash, 'select', lambda *_: selection)
    checked = []
    opened = []
    def verify(_main, chosen, _cancel):
        assert chosen is selection
        checked.append(True)
        if scenario == 'changed' and len(checked) == 2:
            raise SafetyError('Provider object changed')
    def pick_app(action, identifier):
        assert action == 'open-with' and identifier['path'] == str(target)
        assert target.read_bytes() == before
        opened.append(identifier)
        return {'launched': False}
    monkeypatch.setattr(cloud_trash, 'verify_read_selection', verify)
    monkeypatch.setattr(integrations, 'invoke', pick_app)
    monkeypatch.setattr(QFileDialog, 'getSaveFileName',
                        lambda *_args, **_kwargs: ('' if scenario == 'cancel' else str(target), ''))
    window.actions['open_with'].trigger()
    expected = {
        'save': ('Abgebrochen', 'Cancelled'),
        'cancel': ('Abgebrochen', 'Cancelled'),
        'changed': ('Provider object changed',),
        'conflict': ('Neuen Dateinamen auswählen', 'Choose a new file name'),
    }
    wait(app, lambda: window.status.text() in expected[scenario])
    assert len(checked) == (0 if scenario == 'cancel' else 2)
    assert source.read_bytes() == before
    assert not list(target.parent.glob('.OpenCommanderTransfer-*'))
    assert bool(opened) == (scenario == 'save')
    if scenario in ('cancel', 'changed'):
        assert not target.exists()
    elif scenario == 'conflict':
        assert target.read_bytes() == b'Existing local file'



def test_large_cloud_text_preview_and_full_default_open(window, app, monkeypatch):
    from opencommander import cloud_trash, external_cloud
    from opencommander.ui import TEXT_PREVIEW_LIMIT
    from PySide6.QtGui import QDesktopServices
    from PySide6.QtWidgets import QFileDialog, QPlainTextEdit

    pane, other = window.panes
    source = pane.directory / 'large.txt'
    destination = other.directory / 'downloaded.txt'
    payload = b'BEGIN' + b'x' * (TEXT_PREVIEW_LIMIT - 7) + b'END'
    assert len(payload) == TEXT_PREVIEW_LIMIT + 1
    source.write_bytes(payload)
    pane.refresh()
    wait(app, lambda: any(entry.path == source for entry in pane.model.entries))
    window.activate(pane)
    row = next(row for row in range(pane.proxy.rowCount())
               if pane.entry_at(pane.proxy.index(row, 0)).path == source)
    pane.table.selectRow(row)
    selection = object()
    monkeypatch.setattr(external_cloud, 'profile_at_path',
                        lambda _window, path, *_: ({'kind': 'dropbox'}, source.name) if path == source else None)
    monkeypatch.setattr(cloud_trash, 'select', lambda *_: selection)

    verified = []
    launched = []
    def verify(_window, chosen, _cancel):
        assert chosen is selection
        verified.append(True)
    def launch(url):
        path = Path(url.toLocalFile())
        assert path == destination and path.read_bytes() == payload
        launched.append(path)
        return True
    preview_reads = []
    def read_preview(path):
        preview_reads.append(path)
        return 'unexpected preview read'

    monkeypatch.setattr(cloud_trash, 'verify_read_selection', verify)
    monkeypatch.setattr(QDesktopServices, 'openUrl', launch)
    monkeypatch.setattr(window, 'read_text_preview', read_preview)
    window.actions['preview'].trigger()
    dialog = window.preview_dialog
    assert dialog.findChild(QPlainTextEdit).toPlainText() == window.tr_key('cloud_preview_large')
    assert not preview_reads and not verified and not launched

    monkeypatch.setattr(QFileDialog, 'getSaveFileName', lambda *_a, **_k: ('', ''))
    window.actions['open'].trigger()
    assert window.status.text() in ('Abgebrochen', 'Cancelled')
    assert not destination.exists() and not verified and not launched

    monkeypatch.setattr(QFileDialog, 'getSaveFileName', lambda *_a, **_k: (str(destination), ''))
    window.actions['open'].trigger()
    wait(app, lambda: bool(launched))
    assert verified == [True, True] and source.read_bytes() == destination.read_bytes()
    assert not preview_reads
    assert not list(destination.parent.glob('.OpenCommanderTransfer-*'))
    dialog.close()



@pytest.mark.parametrize('folder', [False, True])
def test_drive_type_change_at_publication_blocks_and_can_resume(window, monkeypatch, folder):
    from hashlib import md5
    from opencommander import cloud_listing, cloud_trash, online_ui
    from opencommander.operations import SafetyError
    from opencommander.transfer_store import guards_for

    mount = window.panes[0].directory
    destination = window.panes[1].directory
    source = mount / ('Folder' if folder else 'fixture.docx')
    if folder:
        source.mkdir()
    member = source / 'fixture.docx' if folder else source
    data = b'ordinary binary copy fixture'
    member.write_bytes(data)
    profile = {'id': 'oc_drivefixture', 'kind': 'drive', 'remote_directory': '', 'name': 'Drive QA'}
    window.online_profiles = [profile]
    config = window.state_dir / 'online/rclone.conf'
    config.parent.mkdir(parents=True, exist_ok=True)
    config.write_text('[oc_drivefixture]\ntype = drive\n', encoding='utf-8')
    monkeypatch.setattr(online_ui, 'mount_path', lambda *_: mount)
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *_: mount)
    monkeypatch.setattr(cloud_trash.rclone_runtime, 'binary', lambda: 'rclone')
    row = dict(ID='item', IsDir=False, Name=member.name, Path=member.name, Size=len(data),
               Hashes={'md5': md5(data, usedforsecurity=False).hexdigest()},
               Metadata={'content-type': 'application/octet-stream'})
    directory = dict(ID='folder', IsDir=True, Name=source.name, Path=source.name, Size=-1)
    observed = []

    def listing(command, *_args, **_kwargs):
        if folder and '--recursive' not in command:
            return [directory]
        observed.append(command[-1])
        if len(observed) == 2:
            return [dict(row, Metadata={'content-type': 'application/vnd.google-apps.document'})]
        return [row]

    monkeypatch.setattr(cloud_listing, 'query', listing)
    guards = guards_for([source, destination])
    job = window.engine.transfers.create(
        [source], destination, 'keep', guards, [dict(profile, root=str(mount))],
        drive_copy_selections={str(source): cloud_trash.version(directory if folder else row, kind='drive')})
    with pytest.raises(SafetyError, match='Cloud item or connection changed|explicit export'):
        window.run_copy_job(job['id'])
    persisted = window.engine.transfers.get(job['id'])
    assert persisted['status'] == 'blocked' and persisted['drive_copy_fingerprints']
    assert member.read_bytes() == data and not (destination / source.name).exists()
    assert not any(operation['records'] for operation in window.engine.history)

    window.run_copy_job(job['id'])
    result = destination / source.name
    assert (result / member.name if folder else result).read_bytes() == data
    assert not window.engine.transfers.jobs()
    assert sum(len(operation['records']) for operation in window.engine.history) == 1


@pytest.mark.parametrize(('language', 'summary'), [
    ('de', 'Laufwerk schreibgeschützt'),
    ('en', 'Drive is write-protected'),
])
def test_saved_winerror_19_is_visible_on_compact_card(window, language, summary):
    job = window.engine.transfers.create([window.panes[0].directory / 'Grüße.txt'],
                                         window.panes[1].directory, 'keep')
    failure = '[WinError 19] Native write protection'
    job.update(status='blocked', error=failure)
    window.engine.transfers.save(job)
    card = window.transfers.add(window.engine.transfers.get(job['id']))
    window.change_language(language)
    card.minimize.setChecked(True)
    card.render()
    assert summary in card.title.text()
    card.minimize.setChecked(False)
    assert summary + '.\n' + failure in card.render()
    assert window.engine.transfers.get(job['id'])['error'] == failure

    card.error = '[WinError 5] Access is denied'
    card.minimize.setChecked(True)
    card.render()
    assert summary not in card.title.text()
    window.engine.transfers.delete(job['id'])


@pytest.mark.parametrize('winerror', [5, 19])
def test_private_trash_persists_only_confirmed_write_protection(window, app, monkeypatch, winerror):
    from opencommander import operations

    source = window.panes[0].directory / 'Grüße.txt'
    original = source.read_bytes()
    initial_history = list(window.engine.history)

    def reject_recovery_folder(directory, prefix):
        assert prefix == '.OpenCommanderTrash-'
        raise OSError(0, 'Native filesystem refusal', str(directory), winerror)

    monkeypatch.setattr(operations, 'make_private_directory', reject_recovery_folder)
    complete = QSignalSpy(window.operation_finished)
    window.run_trash([source])
    wait(app, lambda: complete.count() == 1)
    receipts = window.engine.transfers.blocked_private_trash()
    assert source.read_bytes() == original and window.engine.history == initial_history
    assert not window.engine.transfers.jobs()
    if winerror == 5:
        assert not receipts and not window.transfers.cards
        return

    receipt, = receipts
    assert receipt['sources'] == [str(source)]
    card = window.transfers.cards.pop(receipt['id'])
    card.deleteLater()
    window.transfers.restore(automatic=True)
    restored = window.transfers.cards[receipt['id']]
    assert restored.state == 'blocked' and restored.resume.isHidden()
    assert 'Laufwerk schreibgeschützt' in restored.title.text()
    restored.cancel.click()
    assert restored.state == 'cancelled'
    assert not window.engine.transfers.blocked_private_trash()
    assert source.read_bytes() == original and window.engine.history == initial_history


@pytest.mark.parametrize(('language', 'outcome', 'nested'), [
    ('de', 'external', False),
    ('en', 'external', False),
    ('en', 'cancel', False),
    ('en', 'internal', False),
    ('de', 'ordinary', False),
    ('de', 'external', True),
    ('en', 'external', True),
])
def test_archive_drag_maps_explorer_names_and_warns_about_nested_paths(window, app, monkeypatch, language, outcome, nested):
    from PySide6.QtGui import QDrag
    from opencommander import ui
    from opencommander.windows_archive_drag import ArchiveData

    window.change_language(language)
    pane, archive, name = archive_drag_fixture(window, app, nested_name='  nested.txt' if nested else 'nested.txt')
    if nested:
        monkeypatch.setattr(ArchiveData, 'from_staging', lambda root: None)
    if outcome == 'ordinary':
        index = next(pane.proxy.index(row, 0) for row in range(pane.proxy.rowCount())
                     if pane.entry_at(pane.proxy.index(row, 0)).name == 'folder.with.dot')
        pane.table.selectRow(index.row())
    warning = window.tr_key('windows_archive_drag_name_warning')
    initial = 'Earlier operation status'
    window.status.setText(initial)
    offered = []
    reentered = []
    other = window.panes[1].directory

    class RecordingDrag(QDrag):
        def exec(self, _):
            mime = self.mimeData()
            offered.extend(Path(url.toLocalFile()) for url in mime.urls())
            mapping = bytes(mime.data('application/x-qt-windows-mime;value="FileNameMapW"'))
            expected = '\0'.join(path.name for path in offered) + '\0\0'
            assert mapping == (b'' if outcome == 'ordinary' else expected.encode('utf-16-le'))
            assert (warning in window.status.text()) == nested
            if outcome == 'internal':
                window.native_file_drag['directory'] = other
            return Qt.IgnoreAction if outcome == 'cancel' else Qt.CopyAction

    def receive(_archive, _entries, _prefix, directory):
        reentered.append(directory)

    monkeypatch.setattr(ui, 'QDrag', RecordingDrag)
    monkeypatch.setattr(window, 'drop_archive', receive)
    pane.table.startDrag(Qt.CopyAction)
    pane.table.file_drag.export_native()

    assert window.native_file_drag is None and offered
    assert window.status.text() == (warning if nested and outcome == 'external' else initial)
    assert reentered == ([other] if outcome == 'internal' else [])
    if outcome == 'external':
        assert (offered[0].parent / name).read_text() == 'member bytes'
    elif outcome in ('internal', 'cancel'):
        assert not any(path.exists() for path in offered)


@pytest.mark.parametrize('language', ['en', 'de'])
def test_archive_drag_rejects_unrepresentable_virtual_filename_before_shell_transfer(window, app, monkeypatch, language):
    from opencommander import ui
    from opencommander.platform_support import native_path

    window.change_language(language)
    folders = ('folder.with.dot', 'a' * 118, 'b' * 110)
    prefix = '/'.join(folders[1:]) + '/'
    leaf = '  Datei-\U00020bb7.txt'
    member = '/'.join((*folders, leaf))
    assert len(member.encode('utf-16-le')) // 2 == 260
    pane, archive, _ = archive_drag_fixture(window, app, nested_name=prefix + leaf)
    original = archive.read_bytes()
    local = window.panes[1].directory
    pending = pane.selected()
    offered = []

    class DragProbe:
        def __init__(self, table):
            offered.append(table)

        def setMimeData(self, _):
            pass

        def setPixmap(self, _):
            pass

        def setHotSpot(self, _):
            pass

        def setDragCursor(self, *_):
            pass

        def exec(self, _):
            return Qt.IgnoreAction

        def deleteLater(self):
            pass

    monkeypatch.setattr(ui, 'QDrag', DragProbe)
    pane.table.startDrag(Qt.CopyAction)
    pane.table.file_drag.export_native()
    assert not offered
    assert window.status.text() == window.tr_key('windows_archive_drag_descriptor_limit')
    assert not list((window.state_dir / 'archive-drag-exports').iterdir())
    assert not native_path(local).joinpath(*member.split('/')).exists()
    window.drop_archive(archive, pending, 'parent/', local)
    wait(app, lambda: not window.busy)
    assert native_path(local).joinpath(*member.split('/')).read_text() == 'folder bytes'
    assert archive.read_bytes() == original


def test_archive_virtual_drop_streams_nested_members_and_accepts_only_its_return_token(window, app, monkeypatch):
    import pythoncom
    from PySide6.QtCore import QMimeData, QPointF
    from PySide6.QtGui import QDropEvent
    from opencommander.windows_archive_drag import ArchiveData, INTERNAL_MIME

    prefix = 'folder.with.dot'
    member = '  nested-日本語.txt'
    pane, archive, top_file = archive_drag_fixture(window, app, nested_name=member)
    other = window.panes[1]
    extracted = []

    def handoff(data, closing):
        assert not closing()
        native = data.interface()
        formats = native.EnumFormatEtc(pythoncom.DATADIR_GET).Next(16)
        streams = [fmt for fmt in formats if fmt[0] == data.contents]
        assert len(streams) == 2
        assert {native.GetData(fmt).data.Read(32) for fmt in streams} == {b'member bytes', b'folder bytes'}
        descriptor = next(fmt for fmt in formats if fmt[0] == data.descriptor)
        names = native.GetData(descriptor).data
        assert (prefix + '\\' + member).encode('utf-16-le') in names
        assert top_file.encode('utf-16-le') in names

        mime = QMimeData()
        mime.setData(INTERNAL_MIME, b'unrelated')
        event = QDropEvent(QPointF(), Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
        assert not window.file_drop_urls(event)
        mime.setData(INTERNAL_MIME, data.token + b'\0')
        window.finish_file_drop(other.table, event, other.directory)
        assert event.isAccepted()
        return True

    def receive(original, entries, archive_prefix, directory):
        extracted.append((original, archive_prefix, directory, {entry.name for entry in entries}))

    monkeypatch.setattr(ArchiveData, 'drag', handoff)
    monkeypatch.setattr(window, 'drop_archive', receive)
    pane.table.startDrag(Qt.CopyAction)
    pane.table.file_drag.export_native()
    assert extracted == [(archive, 'parent/', other.directory, {top_file, prefix})]
    assert window.native_file_drag is None
    assert not list((window.state_dir / 'archive-drag-exports').iterdir())


@pytest.mark.parametrize(('language', 'state', 'expected'), [
    ('de', 'paused', 'Pausiert – gespeichert'),
    ('en', 'paused', 'Paused – saved'),
    ('de', 'cancelled', 'Abgebrochen'),
    ('en', 'cancelled', 'Cancelled'),
])
def test_settled_transfer_details_use_the_state_not_the_last_active_phase(window, language, state, expected):
    window.change_language(language)
    left, right = window.panes
    job = window.engine.transfers.create([left.directory / 'Grüße.txt'], right.directory, 'keep')
    job.update(status=state, progress=dict(phase='copying', name='Grüße.txt', bytes_done=1024,
                                           bytes_total=2048, files_done=0, files_total=1))
    window.engine.transfers.save(job)
    card = window.transfers.add(window.engine.transfers.get(job['id']))
    card.minimize.setChecked(False)
    assert card.render().startswith(f'{expected} · 50%')
    assert card.progress.value() == 50
    window.engine.transfers.delete(job['id'])

def test_windows_folder_tree_localizes_only_unlabeled_local_drives(window, app):
    from pathlib import Path
    from PySide6.QtCore import Qt
    from PySide6.QtWidgets import QFileSystemModel

    root = Path(window.panes[0].directory.anchor)
    windows_path = str(root)
    window.set_integration_locations([
        dict(id=windows_path, path=windows_path, name=windows_path, kind='Drive', mounted=True),
    ])
    indexes = [pane.tree_model.index(windows_path) for pane in window.panes]
    assert all(index.isValid() for index in indexes)
    window.change_language('en')
    for pane, index in zip(window.panes, indexes):
        assert pane.tree_model.data(index, Qt.DisplayRole) == f'Local Disk ({root.drive})'
        assert pane.tree_model.filePath(index).casefold() == root.as_posix().casefold()
        assert pane.tree_model.data(pane.tree_model.index(str(pane.directory))) == pane.directory.name

    window.change_language('de')
    for pane, index in zip(window.panes, indexes):
        assert pane.tree_model.data(index, Qt.AccessibleTextRole) == f'Lokaler Datenträger ({root.drive})'

    window.set_integration_locations([
        dict(id=windows_path, path=windows_path, name='Named Volume', kind='Drive', mounted=True),
    ])
    window.update_places()
    for pane, index in zip(window.panes, indexes):
        # Use the scanner's current label even when Qt has a stale name.
        assert pane.tree_model.data(index) == 'Named Volume'
        assert pane.tree_model.data(index, Qt.AccessibleTextRole) == 'Named Volume'


def test_windows_default_drop_over_folder_and_ntfs_setting(window, app):
    from PySide6.QtTest import QTest
    from test_ui import begin_file_drag, move_file_drag, wait

    left, right = window.panes
    folder = right.directory / 'Subfolder'
    folder.mkdir()
    window.resize(1350, 850)
    right.refresh()
    wait(app, lambda: right.proxy.rowCount() == 1)
    checks = window.transfers.ntfs_checks
    assert not checks.isChecked()
    checks.click()
    assert window.settings.value('extra_ntfs_checks', type=bool)
    viewport, drag = begin_file_drag(window, app)
    point = right.table.viewport().mapToGlobal(right.table.visualRect(right.proxy.index(0, 0)).center())
    move_file_drag(viewport, point, app)
    assert drag.target[3] == right.directory
    QTest.mouseRelease(viewport, Qt.LeftButton, pos=viewport.mapFromGlobal(point))
    wait(app, lambda: not window.busy)
    assert (right.directory / 'Grüße.txt').read_bytes() == (left.directory / 'Grüße.txt').read_bytes()
    assert not list(folder.iterdir())

@pytest.fixture(autouse=True)
def windows_preview_choice(request, monkeypatch):
    """Drive the Windows choice replacing the shared preview's Yes/No prompt."""
    if request.node.name not in {'test_preview_delete_moves_to_recoverable_trash_and_advances',
                                  'test_preview_delete_cancel_preserves_file',
                                  'test_media_removal_waits_for_its_own_operation',
                                  'test_cancel_queued_preview_removal_restores_viewer_controls'}:
        return
    from PySide6.QtWidgets import QDialog, QDialogButtonBox
    from PySide6.QtCore import QTimer
    from opencommander.windows_recycle import Plan
    original = QDialog.exec

    def answer(dialog):
        if dialog.objectName() == 'deleteChoice':
            timer = QTimer(dialog)
            timer.setInterval(25)
            ok = dialog.findChild(QDialogButtonBox).button(QDialogButtonBox.Ok)
            timer.timeout.connect(lambda: ok.click() if ok.isEnabled() else None)
            timer.start()
            QTimer.singleShot(0 if 'delete_cancel' in request.node.name else 5000, dialog.reject)
        return original(dialog)

    monkeypatch.setattr(QDialog, 'exec', answer)
    if request.node.name == 'test_media_removal_waits_for_its_own_operation':
        # Keep the shared delayed FileEngine.trash fixture on the private route.
        apply = Plan.apply
        def apply_private(plan, engine):
            plan.mode = 'private'
            return apply(plan, engine)
        monkeypatch.setattr(Plan, 'apply', apply_private)


def test_windows_root_paint_uses_cached_drive_names(window, monkeypatch):
    from PySide6.QtCore import Qt
    from pathlib import Path

    pane = window.panes[0]
    model = pane.tree_model
    root = Path(pane.directory.anchor)
    index = model.index(str(root))
    assert index.isValid() and not index.parent().isValid()

    def no_disk_probe(*args):
        raise AssertionError('Synchronous drive root filePath probe')

    monkeypatch.setattr(model, 'filePath', no_disk_probe)
    model.set_drive_names({root.as_posix().casefold(): 'QA local'})
    for role in (Qt.DisplayRole, Qt.AccessibleTextRole):
        assert model.data(index, role) == 'QA local'
    assert pane.folder_tree_path(index) == root
    model.set_drive_names({})
    assert Path(model.data(index)) == root
