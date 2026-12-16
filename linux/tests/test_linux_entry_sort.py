from itertools import product

import pytest
from PySide6.QtCore import Qt
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication

from opencommander import ui
from opencommander.filesystem import Entry
from opencommander.linux_entry_sort import entry_sort_key


class ReferenceProxy(ui.QSortFilterProxyModel):
    """Prior Linux comparator, including the directories-first rule."""

    def lessThan(self, left, right):
        entries = self.sourceModel().entries
        a, b = entries[left.row()], entries[right.row()]
        if a.directory != b.directory:
            return a.directory if self.sortOrder() == Qt.AscendingOrder else b.directory
        return super().lessThan(left, right)


@pytest.fixture(scope='module')
def app():
    return QApplication.instance() or QApplication([])


@pytest.fixture
def entries(tmp_path):
    names = ['item2.txt', 'item10.txt', 'FILE.txt', 'file.txt', 'Straße.txt',
             'STRASSE.txt', 'é.md', 'e\u0301.md', 'İ.md', 'I.md', 'Σ', 'ς',
             '😀.txt', '\ue000.txt', '𐐀.txt', 'x\udc80', 'x\udcff',
             'Folder2', 'folder10', 'A-folder']
    return [Entry(name, tmp_path / name, i >= len(names) - 3, i % 4, float(i % 5))
            for i, name in enumerate(names)]


def make_proxy(cls, source):
    proxy = cls()
    proxy.setSourceModel(source)
    proxy.setSortRole(Qt.UserRole)
    proxy.setFilterCaseSensitivity(Qt.CaseInsensitive)
    proxy.setFilterKeyColumn(0)
    return proxy


def test_name_keys_match_qt_pairwise(app, entries):
    model = ui.EntryModel(None)
    model.replace(entries)
    original = make_proxy(ReferenceProxy, model)
    keys = [entry_sort_key(entry, 0, False) for entry in entries]
    for a, b in product(range(len(entries)), repeat=2):
        if entries[a].directory == entries[b].directory:
            actual = original.lessThan(model.index(a, 0), model.index(b, 0))
            assert (keys[a] < keys[b]) == actual, (repr(entries[a].name), repr(entries[b].name))
    assert keys[2] == keys[3]
    assert keys[4] == keys[5]
    # The existing file table orders strings lexicographically, including digits.
    assert keys[1] < keys[0]


def test_all_columns_and_filter_reset_match_original_qt_order(app, entries):
    source = ui.EntryModel(None)
    source.replace(entries)

    def visible_entries(proxy):
        model = proxy.sourceModel()
        return [model.entries[proxy.mapToSource(proxy.index(row, 0)).row()]
                for row in range(proxy.rowCount())]

    for column, direction in product(range(4), (Qt.AscendingOrder, Qt.DescendingOrder)):
        model = ui.EntryModel(None)
        candidate = make_proxy(ui.EntryFilter, model)
        candidate.sort(column, direction)
        model.replace(entries)
        original = make_proxy(ReferenceProxy, source)
        original.sort(column, direction)
        for text in ('', 'item', '', 'file', ''):
            original.setFilterFixedString(text)
            candidate.setFilterFixedString(text)
            actual, expected = visible_entries(candidate), visible_entries(original)
            descending = direction == Qt.DescendingOrder
            assert {entry.name for entry in actual} == {entry.name for entry in expected}
            assert [entry_sort_key(entry, column, descending) for entry in actual] == [
                entry_sort_key(entry, column, descending) for entry in expected
            ]


def test_filter_keeps_sort_selection_focus_and_second_pane(app, tmp_path, monkeypatch):
    left, right = tmp_path / 'left', tmp_path / 'right'
    left.mkdir()
    right.mkdir()
    for name in ('Mark2.txt', 'mark10.txt', 'ö.txt', '😀.txt'):
        (left / name).write_bytes(b'fixture')
    (right / 'control.txt').write_bytes(b'control')
    sorts = []
    sorted_rows = ui.EntryModel.sorted_rows

    def count_sort(model, entries):
        sorts.append(None)
        return sorted_rows(model, entries)

    monkeypatch.setattr(ui.EntryModel, 'sorted_rows', count_sort)
    window = ui.MainWindow(tmp_path / 'profile', left, right)
    window.show()

    def wait(predicate):
        for _ in range(500):
            app.processEvents()
            if predicate():
                return
            QTest.qWait(10)
        raise AssertionError('application did not settle')

    pane, other = window.panes
    try:
        wait(lambda: pane.proxy.rowCount() == 4 and other.proxy.rowCount() == 1)
        window.activate(pane)
        pane.table.sortByColumn(0, Qt.DescendingOrder)
        ordered = [pane.entry_at(pane.proxy.index(row, 0)).name for row in range(4)]
        assert ordered.index('Mark2.txt') < ordered.index('mark10.txt')
        assert sorts
        sorts.clear()
        target = next(row for row in range(4) if pane.entry_at(pane.proxy.index(row, 0)).name == 'Mark2.txt')
        pane.table.selectRow(target)
        pane.table.sortByColumn(0, Qt.AscendingOrder)
        assert [entry.name for entry in pane.selected()] == ['Mark2.txt']
        pane.table.sortByColumn(0, Qt.DescendingOrder)
        assert [entry.name for entry in pane.selected()] == ['Mark2.txt']
        sorts.clear()
        pane.filter.setFocus()
        QTest.keyClicks(pane.filter, 'mark')
        wait(lambda: pane.proxy.rowCount() == 2)
        assert [entry.name for entry in pane.selected()] == ['Mark2.txt']
        QTest.keyClick(pane.filter, Qt.Key_Escape)
        wait(lambda: pane.proxy.rowCount() == 4)
        assert [entry.name for entry in pane.selected()] == ['Mark2.txt']
        assert pane.filter.hasFocus()
        assert [pane.entry_at(pane.proxy.index(row, 0)).name for row in range(4)] == ordered
        assert not sorts
        window.activate(other)
        other.table.setFocus()
        assert other.table.hasFocus()
        assert other.entry_at(other.proxy.index(0, 0)).name == 'control.txt'
    finally:
        window.close()
        wait(lambda: not window.isVisible())


def test_resets_keep_sort_when_rows_change(app, tmp_path):
    model = ui.EntryModel(None)
    proxy = make_proxy(ui.EntryFilter, model)
    proxy.sort(0, Qt.AscendingOrder)

    def names():
        return [model.entries[proxy.mapToSource(proxy.index(row, 0)).row()].name
                for row in range(proxy.rowCount())]

    model.replace([Entry(name, tmp_path / name, False, 1, 0) for name in ('z-old', 'a-old')])
    assert names() == ['a-old', 'z-old']
    model.replace([Entry(name, tmp_path / name, False, 1, 0) for name in ('a-new', 'z-new')])
    assert names() == ['a-new', 'z-new']
    proxy.setFilterFixedString('z-new')
    assert names() == ['z-new']
    proxy.setFilterFixedString('')
    assert names() == ['a-new', 'z-new']
    model.replace([])
    assert names() == []
