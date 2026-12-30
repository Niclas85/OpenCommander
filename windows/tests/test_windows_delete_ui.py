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
