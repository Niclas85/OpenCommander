"""A lazy folder tree backed by the same remote listings as the file pane."""
from collections import Counter
from pathlib import Path
import threading
import unicodedata

from PySide6.QtCore import QModelIndex, QSignalBlocker, Qt
from PySide6.QtGui import QStandardItem, QStandardItemModel
from PySide6.QtWidgets import QStyle


class CloudFolderModel(QStandardItemModel):
    path_role = Qt.UserRole
    identity_role = Qt.UserRole + 1

    def __init__(self, pane, view):
        super().__init__(view)
        self.pane, self.view = pane, view
        self.connection = None
        self.profile = None
        self.root = None
        self.items = {}
        self.pending = {}
        self.loaded = set()
        self.icon = view.style().standardIcon(QStyle.SP_DirIcon)

    def open(self, profile, root):
        self.open_connection((profile['id'], profile['kind']), root, profile['name'])
        self.profile = dict(profile)

    def open_share(self, key, root, name):
        self.open_connection(('smb', key), root, name)
        self.profile = None

    def open_connection(self, identity, root, name):
        connection = identity, root, self.pane.main.hidden
        if connection != self.connection:
            self.leave()
            self.connection = connection
            self.root = root
            self.appendRow(self.new_item(root, name))
        self.items[root].setText(name)

    def leave(self):
        for cancel in self.pending.values():
            cancel.set()
        self.pending.clear()
        if self.connection:
            self.connection = None
            self.profile = None
            self.root = None
            self.items.clear()
            self.loaded.clear()
            self.clear()

    def invalidate_listing(self):
        """Keep the current path visible without retaining stale folder identities."""
        root = self.items[self.root]
        self.cancel_branch(root.index())
        for row in range(root.rowCount()):
            self.forget(root.child(row))
        root.removeRows(0, root.rowCount())
        self.loaded.clear()
        with QSignalBlocker(self.view):
            self.reveal(self.pane.directory)

    def new_item(self, path, name, identity=None):
        item = QStandardItem(self.icon, name)
        item.setEditable(False)
        item.setData(str(path), self.path_role)
        item.setData(identity, self.identity_role)
        self.items[path] = item
        return item

    def path(self, index):
        value = index.data(self.path_role) if index.isValid() and index.model() is self else None
        return Path(value) if value else None

    def folder_identity(self, path):
        from .cloud_targets import supports_readback

        if not supports_readback(self.profile):
            return None
        item = self.items.get(path)
        identity = item.data(self.identity_role) if item is not None else None
        return (self.profile['id'], identity) if identity or path == self.root else None

    def hasChildren(self, parent=QModelIndex()):
        path = self.path(parent)
        return super().hasChildren(parent) or path is not None and path not in self.loaded

    def reveal(self, directory):
        current = self.root
        item = self.items[current]
        for part in directory.relative_to(current).parts:
            current /= part
            if current not in self.items:
                item.appendRow(self.new_item(current, part))
                item.sortChildren(0)
            self.view.expand(item.index())
            item = self.items[current]
        index = item.index()
        self.view.expand(index)
        self.view.setCurrentIndex(index)
        self.view.scrollTo(index)

    def forget(self, item):
        pending = [item]
        while pending:
            node = pending.pop()
            path = Path(node.data(self.path_role))
            self.cancel_branch(node.index())
            self.loaded.discard(path)
            self.items.pop(path)
            pending.extend(node.child(row) for row in range(node.rowCount()))

    def set_folders(self, directory, entries):
        if directory not in self.items or getattr(entries, 'warning', ''):
            return
        parent = self.items[directory]
        self.cancel_branch(parent.index())
        def key(name):
            return unicodedata.normalize('NFC', name).casefold()
        counts = Counter(key(entry.name) for entry in entries)
        folders = {entry.path: entry for entry in entries if entry.directory and not entry.link
                   and entry.path.name == entry.name and entry.path.parent == directory
                   and counts[key(entry.name)] == 1 and (self.pane.main.hidden or not entry.name.startswith('.'))}
        # Preserve the current navigation path if a sibling listing is refreshed
        # before the selected pane gets its own provider response.
        active = self.pane.directory
        for row in range(parent.rowCount() - 1, -1, -1):
            child = parent.child(row)
            path = Path(child.data(self.path_role))
            entry = folders.get(path)
            identity = entry.cloud_stamp[1] if entry and entry.cloud_stamp else None
            previous = child.data(self.identity_role)
            if ((entry is None and not active.is_relative_to(path)) or
                    (previous and identity and previous != identity)):
                self.forget(child)
                parent.removeRow(row)
        for path, entry in folders.items():
            identity = entry.cloud_stamp[1] if entry.cloud_stamp else None
            if path not in self.items:
                parent.appendRow(self.new_item(path, entry.name, identity))
            elif identity is not None:
                self.items[path].setData(identity, self.identity_role)
        parent.sortChildren(0)
        self.loaded.add(directory)
        self.dataChanged.emit(parent.index(), parent.index())
        if active not in self.items and self.view.drop_hover.point is None:
            self.reveal(active)

    def cancel_branch(self, index):
        if cancel := self.pending.pop(self.path(index), None):
            cancel.set()

    def load_branch(self, index):
        directory = self.path(index)
        # A restored tab loads its parent before fetching the child. Reuse
        # that result instead of starting another request on tree expansion.
        if directory == self.pane.restoring_parent:
            return
        if (directory is None or directory == self.pane.directory or directory in self.pending
                or not self.pane.remote or self.pane.main.closing or self.view.model() is not self):
            return
        from .filesystem import listing
        from .online_ui import list_cloud
        from .ui import Task

        cancel = self.pending[directory] = threading.Event()
        profile = self.profile
        hidden = self.pane.main.hidden

        def work():
            if profile is None:
                return listing(directory, hidden, cancel)
            return list_cloud(self.pane.main, profile, directory, cancel)

        task = Task(work)

        def ready(rows, error):
            if self.pending.get(directory) is not cancel:
                return
            self.pending.pop(directory)
            if self.pane.main.closing or self.pane.archive or self.view.model() is not self:
                return
            if error or getattr(rows, 'warning', ''):
                self.pane.main.status.setText(str(error) if error else rows.warning)
            else:
                self.set_folders(directory, rows)

        task.signals.result.connect(ready, Qt.QueuedConnection)
        self.pane.main.start_background(task)
