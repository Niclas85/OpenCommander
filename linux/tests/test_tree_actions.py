import threading

import pytest
from PySide6.QtCore import Qt
from PySide6.QtGui import QContextMenuEvent
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QFileSystemModel, QMenu

from test_ui import app, wait, window


@pytest.mark.parametrize('side', [0, 1])
@pytest.mark.parametrize('use_menu', [False, True])
def test_tree_removal_selects_folder_not_stale_table_row(window, app, monkeypatch, side, use_menu):
    left, right = window.panes
    pane = (left, right)[side]
    control = left.directory / 'Grüße.txt'
    folder = pane.directory / 'Parent' / 'Selected'
    folder.mkdir(parents=True)
    (folder / 'nested.txt').write_text('test')
    window.activate(left)
    left.table.selectRow(0)
    index = pane.tree_model.index(str(folder))
    assert index.isValid()
    pane.tree.setCurrentIndex(index)
    seen = []

    from opencommander import linux_trash_ui
    monkeypatch.setattr(linux_trash_ui, 'choose',
                        lambda main, entries, immediate: seen.append(([e.path for e in entries], immediate)))
    if use_menu:
        point = pane.tree.visualRect(index).center()
        pane.tree.contextMenuEvent(QContextMenuEvent(
            QContextMenuEvent.Keyboard, point, pane.tree.viewport().mapToGlobal(point)))
        menu = app.activePopupWidget()
        assert isinstance(menu, QMenu)
        assert [item.text() for item in menu.actions()] == [
            window.actions[key].text() for key in ('open', 'copy', 'move', 'rename', 'trash', 'info')
        ]
        menu.setActiveAction(menu.actions()[4])
        QTest.keyClick(menu, Qt.Key_Return)
    else:
        pane.tree.setFocus()
        QTest.keyClick(pane.tree, Qt.Key_Delete, Qt.ShiftModifier)
    wait(app, lambda: seen)
    assert seen == [([folder], not use_menu)]
    assert pane.directory == folder.parent and window.active is pane
    assert folder.is_dir() and control.is_file()


def test_tree_f5_copies_selected_folder_to_the_other_pane(window, app):
    left, right = window.panes
    folder = left.directory / 'Copy me'
    folder.mkdir()
    (folder / 'nested.txt').write_text('test data')
    index = left.tree_model.index(str(folder))
    assert index.isValid()
    left.table.selectRow(0)
    left.tree.setCurrentIndex(index)
    left.tree.setFocus()
    QTest.keyClick(left.tree, Qt.Key_F5)
    copied = right.directory / folder.name / 'nested.txt'
    wait(app, lambda: copied.is_file() and not window.engine.transfers.jobs(), timeout=15)
    assert copied.read_text() == (folder / 'nested.txt').read_text() == 'test data'
    assert not list(right.directory.glob('Grüße*'))


def test_tree_command_drops_stale_listing_when_navigation_changes(window, app, monkeypatch):
    from opencommander import ui

    pane = window.panes[1]
    original = pane.directory
    target = original / 'Parent' / 'Folder'
    target.mkdir(parents=True)
    index = pane.tree_model.index(str(target))
    assert index.isValid()
    started, resume = threading.Event(), threading.Event()
    listing = ui.listing

    def delayed(path, *args, **kwargs):
        if path == target.parent:
            started.set()
            resume.wait(3)
        return listing(path, *args, **kwargs)

    seen = []
    monkeypatch.setattr(ui, 'listing', delayed)
    window.actions['copy'].triggered.connect(lambda: seen.append(pane.selected()))
    try:
        pane.tree.folder_command(index, 'copy')
        wait(app, started.is_set)
        pane.navigate(original)
    finally:
        resume.set()
    wait(app, lambda: not window.tasks)
    assert pane.directory == original and not seen


def test_tree_rejects_a_changed_online_folder(window, app, monkeypatch):
    pane = window.panes[0]
    folder = pane.directory / 'Online'
    folder.mkdir()
    pane.refresh()
    wait(app, lambda: any(entry.path == folder for entry in pane.model.entries))
    seen = []
    window.actions['info'].triggered.connect(lambda: seen.append(pane.selected()))
    for row in range(pane.proxy.rowCount()):
        index = pane.proxy.index(row, 0)
        if pane.entry_at(index).path == folder:
            pane.table.selectRow(row)
            break
    entry = pane.selected()[0]
    entry.cloud_stamp = ('account', 'new-object')
    monkeypatch.setattr(window, 'connection_location', lambda path: ({'id': 'provider'}, folder))
    pane.run_tree_command(folder, 'info', ('provider', 'old-object'))
    assert not seen and window.status.text() == window.tr_key('tree_folder_changed')
    assert pane.tree_model.testOption(QFileSystemModel.DontUseCustomDirectoryIcons)
    assert window.actions['drawing_title'].shortcut().toString() == 'Ctrl+Alt+D'
