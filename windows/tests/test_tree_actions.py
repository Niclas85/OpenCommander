"""Windows tree commands must never use the stale table selection."""
import pytest
from PySide6.QtCore import Qt, QTimer
from PySide6.QtGui import QContextMenuEvent
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QMenu, QMessageBox, QDialogButtonBox
from test_ui import app, window, wait, window_without_integration_scan


@pytest.mark.parametrize('side', [0, 1])
@pytest.mark.parametrize('source', ['menu', 'keyboard'])
def test_folder_target(window, app, monkeypatch, side, source):
    pane = window.panes[side]
    control = window.panes[0].directory / 'Grüße.txt'
    target = pane.directory / 'QA-Ä'
    target.mkdir()
    (target / 'nested.txt').write_text('QA')
    window.panes[0].table.selectRow(0)
    window.activate(window.panes[0])
    tree = pane.tree
    index = pane.tree_model.index(str(target))
    assert index.isValid()
    tree.setCurrentIndex(index)
    seen = []

    def confirm(entries, owner, **kwargs):
        seen.extend(e.path for e in entries)
        return None

    monkeypatch.setattr(window, 'confirm_removal', confirm)
    if source == 'menu':
        def pick():
            menu = app.activePopupWidget()
            if isinstance(menu, QMenu):
                items = [a for a in menu.actions() if a.text() == window.actions['trash'].text()]
                if len(menu.actions()) != 6 or not items:
                    menu.close()
                    return
                menu.setActiveAction(items[0])
                QTest.keyClick(menu, Qt.Key_Return)
        QTimer.singleShot(50, pick)
        pos = tree.visualRect(index).center()
        tree.contextMenuEvent(QContextMenuEvent(QContextMenuEvent.Keyboard, pos, tree.viewport().mapToGlobal(pos)))
    else:
        QTest.keyClick(tree, Qt.Key_Delete)
    wait(app, lambda: bool(seen))
    assert seen == [target] and window.active is pane
    assert control.exists() and target.exists()


def test_delete_right_open_folder(window_without_integration_scan, app):
    window = window_without_integration_scan
    left, pane = window.panes
    target = pane.directory / 'QA-right'
    target.mkdir()
    (target / 'nested.txt').write_text('QA')
    pane.refresh()
    wait(app, lambda: any(e.path == target for e in pane.model.entries))
    pane.navigate(target)
    wait(app, lambda: [e.name for e in pane.model.entries] == ['nested.txt'])
    pane.table.selectRow(0)
    pane.tree.setCurrentIndex(pane.tree_model.index(str(target)))
    seen = []

    def answer():
        dialog = app.activeModalWidget()
        if isinstance(dialog, QMessageBox):
            seen.append('warning')
            dialog.button(QMessageBox.Yes).click()
        elif dialog and dialog.objectName() == 'deleteChoice':
            ok = dialog.findChild(QDialogButtonBox).button(QDialogButtonBox.Ok)
            if ok.isEnabled():
                seen.append('choice')
                ok.click()
    timer = QTimer(window)
    timer.timeout.connect(answer)
    timer.start(35)
    try:
        QTest.keyClick(pane.tree, Qt.Key_Delete, Qt.ShiftModifier)
        wait(app, lambda: not target.exists() and not window.busy)
    finally:
        timer.stop()
        # Qt's offscreen plugin can retain Shift across nested confirmation
        # loops. Send a neutral event before the next selection test.
        QTest.keyClick(pane.table, Qt.Key_Escape)
    assert not (app.keyboardModifiers() & Qt.ShiftModifier)
    assert seen == ['choice', 'warning']
    assert pane.directory == target.parent
    assert (left.directory / 'Grüße.txt').exists()


def test_tree_guards(window, app, monkeypatch):
    pane = window.panes[1]
    original = pane.directory
    seen = []
    monkeypatch.setattr(window, 'confirm_removal', lambda *a: seen.append(a))
    pane.tree.folder_command(original.parents[-1], 'trash')
    assert pane.directory == original
    pane.tree.folder_command(original / 'missing', 'trash')
    pane.navigate(window.panes[0].directory)
    wait(app, lambda: pane.proxy.rowCount() == 1)
    assert not seen
    assert window.draw_action.shortcut().toString() == 'Ctrl+Alt+D'
    for lang in ('de', 'en'):
        window.change_language(lang)
        assert 'DrawCompare' in window.draw_action.text()
