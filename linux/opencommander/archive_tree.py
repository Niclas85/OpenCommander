"""Show the directory index from the same archive snapshot as the file list."""
from pathlib import PurePosixPath

from PySide6.QtCore import QAbstractItemModel, QModelIndex, Qt
from PySide6.QtWidgets import QHeaderView, QStyle, QTreeView


class ArchiveTreeModel(QAbstractItemModel):
    def __init__(self, view):
        super().__init__(view)
        self.folders = ()
        self.folder_icon = view.style().standardIcon(QStyle.SP_DirIcon)

    def replace(self, folders):
        self.beginResetModel()
        self.folders = folders
        self.endResetModel()

    def index(self, row, column, parent=QModelIndex()):
        if column != 0 or row < 0 or not self.folders:
            return QModelIndex()
        if not parent.isValid():
            return self.createIndex(0, 0, 0) if row == 0 else QModelIndex()
        ordered = self.folders[parent.internalId()].ordered
        return self.createIndex(row, 0, ordered[row]) if row < len(ordered) else QModelIndex()

    def parent(self, index):
        if not index.isValid():
            return QModelIndex()
        identifier = self.folders[index.internalId()].parent
        return QModelIndex() if identifier < 0 else self.createIndex(self.folders[identifier].row, 0, identifier)

    def rowCount(self, parent=QModelIndex()):
        if parent.isValid():
            return len(self.folders[parent.internalId()].ordered)
        return int(bool(self.folders))

    def columnCount(self, parent=QModelIndex()):
        return 1

    def data(self, index, role=Qt.DisplayRole):
        if not index.isValid():
            return None
        if role == Qt.DisplayRole:
            return self.folders[index.internalId()].name
        if role == Qt.DecorationRole:
            return self.folder_icon
        if role == Qt.ToolTipRole:
            return self.prefix(index) or self.folders[0].name
        return None

    def prefix(self, index):
        parts = []
        identifier = index.internalId()
        while identifier:
            node = self.folders[identifier]
            parts.append(node.name)
            identifier = node.parent
        return '/'.join(reversed(parts)) + '/' if parts else ''

    def index_for_prefix(self, prefix):
        if not self.folders:
            return QModelIndex()
        identifier = 0
        for name in PurePosixPath(prefix).parts:
            child = self.folders[identifier].children.get(name)
            if child is None:
                return QModelIndex()
            identifier = child
        return self.createIndex(self.folders[identifier].row, 0, identifier)


class ArchiveTree(QTreeView):
    def __init__(self, pane):
        super().__init__(pane)
        self.pane = pane
        self.snapshot = None
        self.setObjectName('archiveTree')
        self.setHeaderHidden(True)
        self.setUniformRowHeights(True)
        self.setTextElideMode(Qt.ElideNone)
        self.setMinimumSize(66, 58)
        self.setModel(ArchiveTreeModel(self))
        self.header().setSectionResizeMode(0, QHeaderView.ResizeToContents)
        self.header().setStretchLastSection(False)
        self.clicked.connect(self.open_folder)
        self.activated.connect(self.open_folder)
        self.hide()

    def prepare(self, archive):
        if self.snapshot is not None and self.snapshot[0] != archive:
            self.clear()

    def clear(self):
        self.snapshot = None
        self.model().replace(())

    def reveal(self, archive, rows, prefix, hidden):
        snapshot = archive, rows.stamp, hidden
        model = self.model()
        if self.snapshot != snapshot:
            self.snapshot = snapshot
            model.replace(rows.folders)
            self.expand(model.index(0, 0))
        index = model.index_for_prefix(prefix)
        if not index.isValid():
            self.setCurrentIndex(QModelIndex())
            return
        ancestor = index.parent()
        while ancestor.isValid():
            self.expand(ancestor)
            ancestor = ancestor.parent()
        self.setCurrentIndex(index)
        self.scrollTo(index)

    def open_folder(self, index):
        if not index.isValid() or self.snapshot is None or self.pane.archive != self.snapshot[0]:
            return
        prefix = self.model().prefix(index)
        if prefix != self.pane.prefix:
            self.pane.navigate(self.pane.directory, self.pane.archive, prefix)

    def keyPressEvent(self, event):
        if event.key() in (Qt.Key_Return, Qt.Key_Enter):
            self.open_folder(self.currentIndex())
            event.accept()
        else:
            super().keyPressEvent(event)
