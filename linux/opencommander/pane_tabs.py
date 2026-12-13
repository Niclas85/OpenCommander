"""Folder tabs preserve each pane's navigation and its last viewed folders."""

from dataclasses import dataclass, field
import json
from pathlib import Path

from PySide6.QtCore import Qt, Signal
from PySide6.QtWidgets import QHBoxLayout, QTabBar, QToolButton, QWidget


@dataclass(eq=False)
class FolderTab:
    directory: Path
    archive: Path | None = None
    prefix: str = ''
    navigation: list = field(default_factory=list)
    nav_index: int = -1
    archive_view: object | None = field(default=None, repr=False)

    def location(self):
        return self.directory, self.archive, self.prefix

    def leave_detached_mounts(self, contains, home):
        """Prune stale history while keeping the tab and its nearest safe entry."""
        def detached(location):
            directory, archive, _ = location
            return contains(directory) or (archive is not None and contains(archive))

        evicted = detached((self.directory, self.archive_view.origin if self.archive_view else self.archive, self.prefix))
        back = [entry for entry in self.navigation[:max(0, self.nav_index)] if not detached(entry)]
        forward = [entry for entry in self.navigation[self.nav_index + 1:] if not detached(entry)]
        if not evicted:
            current = self.navigation[self.nav_index:self.nav_index + 1] if self.nav_index >= 0 else []
        else:
            # A directory is a usable fallback even if an old archive's
            # in-memory snapshot is no longer available.
            current = [back.pop()] if back and back[-1][1] is None else [(home, None, '')]
            self.directory, self.archive, self.prefix = current[0]
            self.archive_view = None
        self.navigation[:] = back + current + forward
        self.nav_index = len(back) if current else -1
        return evicted


class PaneTabs(QWidget):
    changed = Signal()
    max_tabs = 12

    def __init__(self, settings, pane, fallback, start_directory=None, *, root_label=None):
        super().__init__()
        self.settings = settings
        self.root_label = root_label
        self.key = f'pane{pane}_tabs_v1'
        self.tabs, active = self.restore(fallback)
        if start_directory is not None:
            self.tabs[active].directory = Path(start_directory).absolute()
        self.bar = QTabBar()
        self.bar.setObjectName('folderTabs')
        self.bar.setElideMode(Qt.ElideMiddle)
        self.bar.setExpanding(False)
        self.bar.setUsesScrollButtons(True)
        self.bar.setDrawBase(False)
        for tab in self.tabs:
            self.bar.addTab(self.title(tab))
        self.bar.setCurrentIndex(active)
        self.german = False
        self.add_button = QToolButton()
        self.add_button.setText('+')
        self.add_button.setObjectName('addFolderTab')
        self.add_button.clicked.connect(self.open)
        row = QHBoxLayout(self)
        row.setContentsMargins(0, 0, 0, 0)
        row.setSpacing(5)
        row.addWidget(self.bar, 1)
        row.addWidget(self.add_button, 0, Qt.AlignVCenter)
        self.bar.currentChanged.connect(self.selection_changed)
        self.sync_controls()

    def restore(self, fallback):
        try:
            data = json.loads(self.settings.value(self.key, ''))
            if not isinstance(data['paths'], list):
                raise ValueError
            tabs = data['paths'][:self.max_tabs]
            active = data.get('active', 0)
        except (ValueError, TypeError, KeyError, AttributeError):
            return [FolderTab(fallback)], 0
        restored = []
        selected = 0
        for index, path in enumerate(tabs):
            if (isinstance(path, str) and len(path) <= 4096 and '\0' not in path and
                    Path(path).is_absolute()):
                if index == active:
                    selected = len(restored)
                restored.append(FolderTab(Path(path)))
        return (restored, selected) if restored else ([FolderTab(fallback)], 0)

    def current(self):
        return self.tabs[self.bar.currentIndex()]

    def title(self, tab):
        if not tab.archive and self.root_label:
            label = self.root_label(tab.directory)
            if label:
                return label
        label = Path(tab.prefix).name if tab.archive and tab.prefix else (tab.archive or tab.directory).name
        return label or str(tab.directory)

    @staticmethod
    def tooltip(tab):
        archive = tab.archive_view.origin if tab.archive_view else tab.archive
        return str(archive) + '!/' + tab.prefix if archive else str(tab.directory)

    def sync_controls(self):
        self.add_button.setEnabled(len(self.tabs) < self.max_tabs)
        for index, tab in enumerate(self.tabs):
            self.bar.setTabToolTip(index, self.tooltip(tab))
            button = self.bar.tabButton(index, QTabBar.RightSide)
            if len(self.tabs) > 1:
                if button is None:
                    button = QToolButton()
                    button.setObjectName('closeFolderTab')
                    button.setText('×')
                    button.setFixedSize(17, 17)
                    button.clicked.connect(lambda checked=False, tab=tab: self.close_tab(self.tabs.index(tab)))
                    self.bar.setTabButton(index, QTabBar.RightSide, button)
                title = 'Ordner-Tab schliessen' if self.german else 'Close folder tab'
                button.setAccessibleName(title)
                button.setToolTip(title)
            elif button:
                self.bar.setTabButton(index, QTabBar.RightSide, None)
                button.deleteLater()

    def retranslate(self, german):
        self.german = german
        self.bar.setAccessibleName('Ordner-Tabs' if german else 'Folder tabs')
        text = 'Neuer Ordner-Tab (Strg+T)' if german else 'New folder tab (Ctrl+T)'
        self.add_button.setAccessibleName(text)
        self.add_button.setToolTip(text)
        self.sync_controls()

    def persist(self):
        self.settings.setValue(self.key, json.dumps({'active': self.bar.currentIndex(),
                                                     'paths': [str(tab.directory) for tab in self.tabs]}))

    def selection_changed(self, index):
        if index >= 0:
            self.persist()
            self.changed.emit()

    def update_current(self):
        index = self.bar.currentIndex()
        tab = self.current()
        self.bar.setTabText(index, self.title(tab))
        self.bar.setTabToolTip(index, self.tooltip(tab))
        self.persist()

    def refresh_titles(self):
        for index, tab in enumerate(self.tabs):
            title = self.title(tab)
            if self.bar.tabText(index) != title:
                self.bar.setTabText(index, title)

    def open(self):
        if len(self.tabs) >= self.max_tabs:
            return
        index = self.bar.currentIndex() + 1
        tab = FolderTab(self.current().directory)
        self.tabs.insert(index, tab)
        self.bar.insertTab(index, self.title(tab))
        self.sync_controls()
        self.bar.setCurrentIndex(index)

    def close_current(self):
        self.close_tab(self.bar.currentIndex())

    def close_tab(self, index):
        if len(self.tabs) <= 1 or not 0 <= index < len(self.tabs):
            return
        old_index = self.bar.currentIndex()
        tab_changed = index == old_index
        del self.tabs[index]
        new_index = min(old_index - int(index < old_index), len(self.tabs) - 1)
        previous_block = self.bar.blockSignals(True)
        if button := self.bar.tabButton(index, QTabBar.RightSide):
            self.bar.setTabButton(index, QTabBar.RightSide, None)
            button.deleteLater()
        self.bar.removeTab(index)
        self.bar.setCurrentIndex(new_index)
        self.bar.blockSignals(previous_block)
        self.sync_controls()
        self.persist()
        if tab_changed:
            self.changed.emit()

    def advance(self, offset):
        self.bar.setCurrentIndex((self.bar.currentIndex() + offset) % len(self.tabs))
