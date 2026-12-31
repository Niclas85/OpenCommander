"""Windows-only UI checks using the actual choice dialog and native operation queue."""
from test_ui import app, window, wait
from PySide6.QtCore import Qt, QTimer, QSettings
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QDialog, QDialogButtonBox, QComboBox, QCheckBox, QMessageBox
import pytest

from opencommander.windows_trash_ui import preference
from opencommander.windows_recycle import volume


@pytest.mark.parametrize('language', ['de', 'en'])
@pytest.mark.parametrize('confirm', [False, True])
def test_shift_delete(window, app, monkeypatch, confirm, language):
    window.change_language(language)
    pane = window.panes[0]
    path = pane.directory / 'Grüße.txt'
    assert path.is_file()
    window.activate(pane)
    pane.table.setFocus()
    wait(app, lambda: pane.proxy.rowCount() == 1)
    from PySide6.QtCore import QItemSelectionModel
    pane.table.selectionModel().setCurrentIndex(pane.proxy.index(0, 0),
        QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
    assert [entry.path for entry in pane.selected()] == [path]
    seen = []
    def step():
        dialog = app.activeModalWidget()
        if isinstance(dialog, QMessageBox):
            seen.append(('warning', dialog.defaultButton() == dialog.button(QMessageBox.No)))
            dialog.button(QMessageBox.Yes if confirm else QMessageBox.No).click()
        elif dialog and dialog.objectName() == 'deleteChoice':
            ok = dialog.findChild(QDialogButtonBox).button(QDialogButtonBox.Ok)
            if ok.isEnabled():
                seen.append((dialog.findChild(QComboBox).currentData(), True))
                ok.click()
    timer = QTimer(window)
    timer.timeout.connect(step)
    timer.start(35)
    try:
        QTest.keyClick(pane.table, Qt.Key_Delete, Qt.ShiftModifier)
        wait(app, lambda: not window.busy)
    finally:
        timer.stop()
    assert seen == [('permanent', True), ('warning', True)]
    assert path.exists() != confirm
    assert not window.engine.history


def test_remember_only_for_one_volume(window, app, monkeypatch):
    from opencommander.windows_trash_ui import choose
    path = window.panes[0].directory / 'Grüße.txt'
    observed = []
    def click():
        dialog = app.activeModalWidget()
        if dialog is None or dialog.objectName() != 'deleteChoice':
            return
        ok = dialog.findChild(QDialogButtonBox).button(QDialogButtonBox.Ok)
        if not ok.isEnabled():
            return
        combo = dialog.findChild(QComboBox)
        observed.append(combo.currentData())
        if len(observed) == 1:
            combo.setCurrentIndex(1)
            dialog.findChild(QCheckBox).setChecked(True)
            ok.click()
        else:
            dialog.reject()
    timer = QTimer(window)
    timer.timeout.connect(click)
    timer.start(25)
    monkeypatch.setattr('opencommander.windows_trash_ui.question', lambda *args: True)
    try:
        assert choose(window, window, [path])[1].mode == 'permanent'
        window.settings.sync()
        state = QSettings(window.settings.fileName(), QSettings.IniFormat)
        assert state.value(preference(volume(path))) == 'permanent'
        assert not state.contains(preference('other volume'))
        assert choose(window, window, [path]) is None
        assert observed == ['recycle', 'permanent']
        assert path.is_file()
    finally:
        timer.stop()

@pytest.mark.parametrize("choice,move", [("Skip",False),("Skip",True),("Replace",False),("Cancel",True)])
def test_collision_modes(window, app, choice, move):
    window.change_language('en')
    left, right = (pane.directory for pane in window.panes)
    src = left / 'Grüße.txt'
    fresh = left / 'frei.txt'
    fresh.write_bytes(b'new')
    before = src.read_bytes()
    old = right / src.name
    old.write_bytes(b'keep')
    displayed = []
    def answer():
        dialog = app.activeModalWidget()
        if isinstance(dialog, QMessageBox):
            displayed.append([b.text() for b in dialog.buttons()])
            button = next((b for b in dialog.buttons() if b.text().replace('&','') == choice), None)
            if button:
                button.click()
            else:
                dialog.reject()
    timer = QTimer(window)
    timer.timeout.connect(answer)
    timer.start(35)
    try:
        window.transfer(move, [src, fresh], right)
    finally:
        timer.stop()
    assert displayed and choice in [s.replace('&','') for s in displayed[0]]
    if choice != 'Cancel':
        wait(app, lambda: (right / fresh.name).exists() and not window.busy)
        assert (right / fresh.name).read_bytes() == b'new'
        assert fresh.exists() != move
    else:
        assert fresh.exists() and not (right / fresh.name).exists()
    assert old.read_bytes() == (before if choice == 'Replace' else b'keep')
    assert src.read_bytes() == before
    assert len(list(right.glob('*.txt'))) == (1 if choice == 'Cancel' else 2)
    if choice != 'Cancel':
        window.actions['undo'].trigger()
        wait(app, lambda: not window.busy and not (right / fresh.name).exists())
        assert fresh.read_bytes() == b'new'
        assert old.read_bytes() == b'keep'

@pytest.mark.parametrize('where', ['provider', 'identity'])
def test_cancel_slow_location(window, app, monkeypatch, where):
    from opencommander import cloud_trash, windows_trash_ui
    import threading
    release = threading.Event()
    started = threading.Event()
    ticks = []
    gui = threading.get_ident()

    def slow(*args):
        assert threading.get_ident() != gui
        started.set()
        release.wait(3)
        return None

    monkeypatch.setattr(cloud_trash, 'provider_for', slow if where == 'provider' else lambda *_: None)
    if where == 'identity':
        monkeypatch.setattr(windows_trash_ui, 'local_identity', slow)
    timer = QTimer(window)
    def tick():
        modal = app.activeModalWidget()
        if modal and modal.objectName() == 'deleteLocationCheck' and started.is_set():
            ticks.append(True)
            if len(ticks) >= 3:
                modal.reject()
    timer.timeout.connect(tick)
    timer.start(20)
    try:
        entry = window.panes[0].model.entries[0]
        assert window.confirm_removal([entry], window) is None
        assert len(ticks) >= 3
        assert entry.path.is_file() and not window.engine.history
    finally:
        release.set()
        timer.stop()
    wait(app, lambda: not window.tasks)

@pytest.mark.parametrize('folder', [False, True])
def test_reverse_drag_target(window, app, folder):
    from PySide6.QtCore import QPoint
    from test_ui import move_file_drag
    from hashlib import sha256
    target, source = window.panes
    window.resize(1350, 850)
    original = source.directory / 'Ost.txt'
    original.write_bytes(b'QA reverse drag')
    expected = sha256(original.read_bytes()).digest()
    end = target.directory
    if folder:
        end /= 'West'
        end.mkdir()
    source.refresh()
    target.refresh()
    wait(app, lambda: source.proxy.rowCount() == 1 and target.proxy.rowCount() == 1 + int(folder))
    viewport = source.table.viewport()
    start = source.table.visualRect(source.proxy.index(0, 0)).center()
    QTest.mousePress(viewport, Qt.LeftButton, pos=start)
    move_file_drag(viewport, viewport.mapToGlobal(start + QPoint(40, 0)), app)
    drag = source.table.file_drag
    assert drag
    point = QPoint(20, 195)
    if folder:
        row = next(i for i in range(2) if target.entry_at(target.proxy.index(i, 0)).path == end)
        point = target.table.visualRect(target.proxy.index(row, 0)).center()
    position = target.table.viewport().mapToGlobal(point)
    modifier = Qt.ShiftModifier if folder else Qt.NoModifier
    move_file_drag(viewport, position, app, modifier)
    assert drag.target[3] == end
    QTest.mouseRelease(viewport, Qt.LeftButton, modifier, pos=viewport.mapFromGlobal(position))
    wait(app, lambda: not window.busy)
    assert sha256((end / original.name).read_bytes()).digest() == expected
    assert sha256(original.read_bytes()).digest() == expected

def test_accessible_directory_flags_without_disk_probe(app, tmp_path, monkeypatch):
    from PySide6.QtCore import QDir, QModelIndex
    from PySide6.QtWidgets import QFileSystemModel
    from opencommander.ui import WindowsFolderModel
    model = WindowsFolderModel(None)
    model.setFilter(QDir.AllDirs | QDir.NoDotAndDotDot)
    index = model.index(str(tmp_path))
    assert index.isValid()
    expected = QFileSystemModel.flags(model, index)
    monkeypatch.setattr(QFileSystemModel, 'flags', lambda *_: pytest.fail('native isDir probe'))
    monkeypatch.setattr(QFileSystemModel, 'isDir', lambda *_: pytest.fail('filesystem probe'))
    monkeypatch.setattr(QFileSystemModel, 'hasChildren', lambda *_: pytest.fail('native hasChildren probe'))
    assert model.hasChildren() and model.hasChildren(index)
    assert not model.hasChildren(index.siblingAtColumn(1))
    assert model.flags(QModelIndex()) == Qt.NoItemFlags
    assert model.flags(index) == expected
    assert model.flags(index.siblingAtColumn(1)) == expected
    model.deleteLater()


@pytest.mark.parametrize('provider', ['drive', 'onedrive', 'dropbox', 'iclouddrive', 'pcloud'])
def test_unverified_sync_subfolder_never_falls_back_to_delete(window, monkeypatch, tmp_path, provider):
    from opencommander.filesystem import Entry
    from opencommander.cloud_trash import provider_for
    root = tmp_path / provider
    sub = root / 'Subfolder'
    sub.mkdir(parents=True)
    pending = sub / 'Pending.txt'
    pending.write_bytes(b'not uploaded')
    monkeypatch.setattr(window, 'local_cloud_providers', {root: provider}, raising=False)
    monkeypatch.setattr(QMessageBox, 'information', lambda *_: None)
    monkeypatch.setattr('opencommander.windows_trash_ui.choose', lambda *_: pytest.fail('local removal'))
    for path in (sub, pending):
        assert provider_for(window, path) == provider
        for permanent in (False, True):
            assert window.confirm_removal([Entry(path.name, path, path == sub)], window,
                                          permanent=permanent) is None
    assert pending.read_bytes() == b'not uploaded'
    assert not window.engine.history
