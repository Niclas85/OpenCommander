from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime
from math import ceil
from pathlib import Path, PurePosixPath
from weakref import ref
import json
import os
import shutil
import tempfile
import time
import threading
import zipfile

from PySide6.QtCore import (Qt, Signal, QObject, QRunnable, QThreadPool, QAbstractTableModel,
    QModelIndex, QSortFilterProxyModel, QUrl, QMimeData, QTimer, QDir, QFileSystemWatcher,
    QSettings, QStandardPaths, QSize, QPoint, QItemSelectionModel, QEvent, QSignalBlocker, QProcess)
from PySide6.QtGui import (QAction, QKeySequence, QDrag, QDesktopServices, QImageReader,
    QPixmap, QIcon, QColor, QPainter, QPen, QStandardItem, QStandardItemModel, QContextMenuEvent)
from PySide6.QtWidgets import (QApplication, QMainWindow, QWidget, QVBoxLayout, QHBoxLayout, QBoxLayout,
    QLabel, QPushButton, QLineEdit, QSplitter, QTreeView, QTableView, QFileSystemModel,
    QAbstractItemView, QHeaderView, QComboBox, QProgressBar, QToolBar, QMenu, QFileDialog,
    QInputDialog, QMessageBox, QDialog, QPlainTextEdit, QScrollArea, QDockWidget, QListWidget,
    QListWidgetItem, QStyle, QFrame, QCheckBox, QSizePolicy, QTabBar, QAbstractButton)

from .filesystem import listing, archive_listing, mounted_locations, cloud_locations, remote_location, Entry
from .archives import is_archive, open_archive
from .operations import FileEngine, SafetyError, Cancelled, UndoConflict, exists, unique_path, checked_members, unpack_archive
from .i18n import text
from . import __version__
from .media import media_kind, ThumbnailCache, MediaViewer
from .controls import ModeToggle, PathEdit, fit_dialog_to_work_area, fit_to_work_area
from .formatting import human_duration
from .location_preferences import load_preferences, configured_locations
from .places_ui import PlaceButton, load_order, ordered_places, provider_icon
from shiboken6 import isValid


def human_size(value):
    for unit in ('B', 'KiB', 'MiB', 'GiB', 'TiB'):
        if value < 1024 or unit == 'TiB':
            return f'{value:.0f} {unit}' if unit == 'B' else f'{value:.1f} {unit}'
        value /= 1024


class TaskSignals(QObject):
    result = Signal(object, object)
    progress = Signal(int, str)
    early_failure = Signal(str)
    metrics = Signal(object)


class Task(QRunnable):
    def __init__(self, work):
        super().__init__()
        self.work = work
        self.signals = TaskSignals()

    def run(self):
        try:
            value = self.work()
        except Exception as error:
            self.signals.result.emit(None, error)
        else:
            self.signals.result.emit(value, None)


class EntryModel(QAbstractTableModel):
    supported_roles = frozenset((
        Qt.DisplayRole, Qt.DecorationRole, Qt.ToolTipRole,
        Qt.TextAlignmentRole, Qt.ForegroundRole, Qt.UserRole,
    ))

    def __init__(self, pane):
        super().__init__(pane)
        self.pane = pane
        self.entries = []
        self.order = (0, Qt.AscendingOrder)
        self.formatted = {}
        style = QApplication.style()
        self.folder_icon = QIcon(style.standardIcon(QStyle.SP_DirIcon).pixmap(24, 24))
        self.file_icon = QIcon(style.standardIcon(QStyle.SP_FileIcon).pixmap(24, 24))
        self.link_icon = QIcon(style.standardIcon(QStyle.SP_FileLinkIcon).pixmap(24, 24))
        archive_pixmap = QPixmap(24, 24)
        archive_pixmap.fill(Qt.transparent)
        painter = QPainter(archive_pixmap)
        painter.setPen(QPen(QColor('#775018'), 1))
        painter.setBrush(QColor('#e9b55c'))
        painter.drawRoundedRect(3, 3, 18, 18, 3, 3)
        for y in range(5, 20, 3):
            painter.fillRect(10 if y % 2 else 12, y, 3, 2, QColor('#775018'))
        painter.end()
        self.archive_icon = QIcon.fromTheme('package-x-generic', QIcon(archive_pixmap))

    def rowCount(self, parent=QModelIndex()):
        return 0 if parent.isValid() else len(self.entries)

    def flags(self, index):
        flags = super().flags(index)
        if not index.isValid():
            return flags if self.pane.archive else flags | Qt.ItemIsDropEnabled
        entry = self.entries[index.row()]
        if not entry.error:
            flags |= Qt.ItemIsDragEnabled
        if entry.directory and not self.pane.archive:
            flags |= Qt.ItemIsDropEnabled
        return flags

    def supportedDragActions(self):
        return Qt.CopyAction

    def columnCount(self, parent=QModelIndex()):
        return 4

    def headerData(self, section, orientation, role=Qt.DisplayRole):
        if orientation == Qt.Horizontal and role == Qt.DisplayRole:
            return self.pane.main.tr_key(('name', 'size', 'type', 'modified')[section])

    @staticmethod
    def type_sort_value(entry):
        return '0' if entry.directory else Path(entry.name).suffix

    def data(self, index, role=Qt.DisplayRole):
        if role not in self.supported_roles or not index.isValid():
            return None
        item = self.entries[index.row()]
        column = index.column()
        if role == Qt.DisplayRole and column == 0:
            return item.name
        if role == Qt.UserRole:
            if column == 0:
                return item.name.casefold()
            if column == 1:
                return item.size
            if column == 2:
                return self.type_sort_value(item)
            return item.modified
        if role == Qt.ForegroundRole and column == 0:
            dark = self.pane.main.dark
            if item.error:
                return QColor('#ff919c' if dark else '#b42338')
            if item.directory:
                return QColor('#88baff' if dark else '#185bb5')
            suffix = Path(item.name).suffix.lower()
            if is_archive(item.name):
                return QColor('#f1c36d' if dark else '#885400')
            if suffix in ('.png', '.jpg', '.jpeg', '.svg', '.mp4', '.mp3', '.webp'):
                return QColor('#cfadff' if dark else '#753bb0')
        if role == Qt.DecorationRole and column == 0:
            thumbnail = self.pane.main.thumbnails.get(item, self, index.row())
            if thumbnail is not None:
                return thumbnail
            return self.link_icon if item.link else self.folder_icon if item.directory else self.archive_icon if is_archive(item.name) else self.file_icon
        if role == Qt.TextAlignmentRole and column == 1:
            return int(Qt.AlignRight | Qt.AlignVCenter)
        if role == Qt.ToolTipRole:
            tooltip = str(item.path) + (f'!/{item.member}' if item.member else '')
            if item.error:
                return tooltip + '\n' + item.error
            if (os.name == 'nt' and column == 0 and not (item.directory or item.member or self.pane.remote)
                    and media_kind(item.name) == 'video' and not shutil.which('ffmpeg')):
                return tooltip + '\n' + self.pane.main.tr_key('video_thumbnail_requires_ffmpeg')
            return tooltip
        if role != Qt.DisplayRole:
            return None
        if item.error:
            return (item.name, '—', '⚠', '—')[column]
        key = (index.row(), column, self.pane.main.language)
        if key not in self.formatted:
            if column == 1:
                value = '—' if item.directory else human_size(item.size)
            elif column == 2:
                kind = self.pane.main.tr_key('link' if item.link else 'directory' if item.directory else 'file')
                value = kind if item.directory or item.link else (self.pane.main.tr_key('archive') + ' · ' + Path(item.name).suffix.removeprefix('.').upper()) if is_archive(item.name) else Path(item.name).suffix.removeprefix('.').upper() or kind
            else:
                try:
                    value = datetime.fromtimestamp(item.modified).strftime('%d.%m.%Y %H:%M') if item.modified else '—'
                except (ValueError, OverflowError, OSError):
                    value = '—'
            self.formatted[key] = value
        return self.formatted[key]

    def replace(self, entries):
        self.beginResetModel()
        self.entries = [entries[row] for row in self.sorted_rows(entries)]
        self.formatted.clear()
        self.endResetModel()

    def sorted_rows(self, entries):
        column, order = self.order
        descending = order == Qt.DescendingOrder
        # Calculate each key once. Encoding strings preserves QString's
        # UTF-16 ordering, including supplementary Unicode characters.
        keys = (lambda entry: entry.name.casefold().encode('utf-16-be', 'surrogatepass'),
                lambda entry: entry.size,
                lambda entry: self.type_sort_value(entry).encode('utf-16-be', 'surrogatepass'),
                lambda entry: entry.modified)
        key = keys[column]
        return sorted(range(len(entries)), key=lambda row: (entries[row].directory == descending, key(entries[row])),
                      reverse=descending)

    def sort(self, column, order=Qt.AscendingOrder):
        if column not in range(4) or self.order == (column, order):
            return
        self.order = (column, order)
        rows = self.sorted_rows(self.entries)
        self.layoutAboutToBeChanged.emit()
        old = self.persistentIndexList()
        positions = {old_row: new_row for new_row, old_row in enumerate(rows)} if old else {}
        self.entries = [self.entries[row] for row in rows]
        self.formatted.clear()
        self.changePersistentIndexList(old, [self.index(positions[index.row()], index.column()) for index in old])
        self.layoutChanged.emit()


class EntryProxy(QSortFilterProxyModel):
    def sort(self, column, order=Qt.AscendingOrder):
        # Keep filtering in Qt. Sort the full source list once in Python to
        # avoid a Python/Qt callback on every comparison or filter reset.
        model = self.sourceModel()
        if model is not None:
            model.sort(column, order)


class FilePaneSplitter(QSplitter):
    def __init__(self):
        super().__init__(Qt.Horizontal)
        self.splitterMoved.connect(self.updateGeometry)

    def minimumSizeHint(self):
        size = super().minimumSizeHint()
        # QSplitter's regular size hint does not account for labels wrapping
        # to multiple lines inside a child at its actual width.
        for index in range(self.count()):
            panel = self.widget(index)
            layout = panel.layout()
            if layout is not None and layout.hasHeightForWidth():
                size.setHeight(max(size.height(), layout.minimumHeightForWidth(panel.width())))
        return size

    def resizeEvent(self, event):
        super().resizeEvent(event)
        if event.size().width() != event.oldSize().width():
            self.updateGeometry()


class FileTable(QTableView):
    def __init__(self, pane):
        super().__init__(pane)
        self.pane = pane
        self.file_drag = None
        self.drag_position = QPoint()
        self.setSelectionBehavior(QAbstractItemView.SelectRows)
        self.setTabKeyNavigation(False)
        self.setSelectionMode(QAbstractItemView.ExtendedSelection)
        self.setDragEnabled(True)
        self.setAcceptDrops(True)
        self.setDropIndicatorShown(True)
        self.setDragDropMode(QAbstractItemView.DragDrop)
        self.setAlternatingRowColors(True)
        self.setShowGrid(False)
        self.setSortingEnabled(True)
        self.setHorizontalScrollMode(QAbstractItemView.ScrollPerPixel)
        if os.name == 'nt':
            self.setVerticalScrollMode(QAbstractItemView.ScrollPerPixel)
        self.verticalHeader().hide()
        self.verticalHeader().setDefaultSectionSize(52)
        self.setIconSize(QSize(72, 44))
        if os.name == 'nt':
            self.setContextMenuPolicy(Qt.DefaultContextMenu)
        else:
            self.setContextMenuPolicy(Qt.CustomContextMenu)
            self.customContextMenuRequested.connect(self.context_menu)

    def scrollContentsBy(self, dx, dy):
        super().scrollContentsBy(dx, dy)
        if dy:
            self.cancel_hidden_thumbnails()

    def cancel_hidden_thumbnails(self):
        if os.name != 'nt' or not self.pane.remote:
            return
        cache = self.pane.main.thumbnails
        if not cache.remote_jobs:
            return
        first = self.rowAt(0)
        last = self.rowAt(self.viewport().height() - 1)
        proxy = self.pane.proxy
        if last < 0:
            last = proxy.rowCount() - 1
        visible = (cache.key(self.pane.entry_at(proxy.index(row, 0)))
                   for row in range(first, last + 1)) if first >= 0 else ()
        cache.cancel_remote(self.pane, keep=set(visible))

    def minimumSizeHint(self):
        size = super().minimumSizeHint()
        if os.name == 'nt':
            row_height = self.verticalHeader().defaultSectionSize()
            controls_height = (self.horizontalHeader().sizeHint().height()
                               + self.horizontalScrollBar().sizeHint().height()
                               + 2 * self.frameWidth())
            size.setHeight(max(size.height(), row_height + controls_height))
        return size

    def updateGeometries(self):
        super().updateGeometries()
        if os.name == 'nt':
            # Wrapped pane messages can exhaust the layout's height budget.
            # Keep the complete row in the table and let the outer pane scroll.
            self.setMinimumHeight(self.minimumSizeHint().height())

    def resizeEvent(self, event):
        super().resizeEvent(event)
        if (os.name == 'nt' and self.pane.main.active is self.pane
                and event.size().height() < event.oldSize().height()):
            QTimer.singleShot(0, self, self.reveal_active_row)
        header = self.horizontalHeader()
        if header.count() != 4:
            return
        available = self.viewport().width()
        name_space = self.iconSize().width() + self.fontMetrics().horizontalAdvance('Project overview') + 18
        budget = max(0, available - name_space)
        for column, width in ((1, 84), (2, 64), (3, 122)):
            fits = budget >= width
            header.setSectionHidden(column, not fits)
            if fits:
                header.resizeSection(column, width)
                budget -= width

    def focusInEvent(self, event):
        self.pane.main.activate(self.pane)
        super().focusInEvent(event)
        if os.name == 'nt' and event.reason() in (Qt.TabFocusReason, Qt.BacktabFocusReason, Qt.ShortcutFocusReason):
            QTimer.singleShot(0, self, self.reveal_current_row)

    def reveal_current_row(self):
        if self.hasFocus():
            self.reveal_row(self.currentIndex())

    def reveal_active_row(self):
        if self.pane.main.active is self.pane and not self.pane.main.closing:
            self.reveal_row(self.currentIndex())

    def reveal_row(self, index, hint=QAbstractItemView.EnsureVisible):
        if not index.isValid():
            return
        self.scrollTo(index, hint)
        row = self.visualRect(index)
        parent = self.parentWidget()
        while parent is not None:
            if isinstance(parent, QScrollArea):
                # Scrolling the table alone cannot reveal a row clipped by the
                # file pane or the outer workspace in a short Windows window.
                viewport = parent.viewport()
                top = self.viewport().mapTo(viewport, row.topLeft()).y()
                bottom = top + row.height()
                bar = parent.verticalScrollBar()
                if top < 0:
                    bar.setValue(bar.value() + top)
                elif bottom > viewport.height():
                    bar.setValue(bar.value() + min(top, bottom - viewport.height()))
            parent = parent.parentWidget()

    def startDrag(self, supported):
        entries = self.pane.selected()
        if self.file_drag or (self.pane.main.busy and not self.pane.main.operation_running) or not entries:
            return
        ratio = max(1.0, self.devicePixelRatioF())
        preview = QPixmap(round(300 * ratio), round(64 * ratio))
        preview.setDevicePixelRatio(ratio)
        preview.fill(Qt.transparent)
        painter = QPainter(preview)
        painter.setRenderHint(QPainter.Antialiasing)
        painter.setPen(QPen(QColor('#88baff'), 1))
        painter.setBrush(QColor('#242e40'))
        painter.drawRoundedRect(0, 0, 299, 63, 10, 10)
        thumbnails = self.pane.main.thumbnails
        icon = thumbnails.cache.get(thumbnails.key(entries[0]))
        if icon is None:
            icon = self.pane.model.folder_icon if entries[0].directory else self.pane.model.file_icon
        painter.drawPixmap(10, 10, icon.pixmap(42, 42))
        painter.setPen(QColor('#e8eef9'))
        font = painter.font()
        font.setBold(True)
        painter.setFont(font)
        painter.drawText(62, 25, painter.fontMetrics().elidedText(entries[0].name, Qt.ElideMiddle, 225))
        font.setBold(False)
        painter.setFont(font)
        mode = not self.pane.archive and self.pane.main.mode.currentData() == 'move'
        label = ('Verschieben' if mode else 'Kopieren') if self.pane.main.language == 'de' else ('Move' if mode else 'Copy')
        painter.drawText(62, 47, f'{label} · {len(entries)}')
        painter.end()
        from .file_drag import FileDrag
        self.file_drag = FileDrag(self, entries, preview, icon)

    def mouseMoveEvent(self, event):
        self.drag_position = event.globalPosition().toPoint()
        super().mouseMoveEvent(event)

    def export_drag(self, paths, preview, cursor, blocked_cursor, move, *, reenter=None,
                    preserve_names=False, explorer_may_trim=False, virtual_export=None):
        drag = None
        state = dict(paths=tuple(paths), directory=None, pane=self.pane)
        if virtual_export is not None:
            state['archive_token'] = virtual_export.token
        else:
            mime = QMimeData()
            mime.setUrls([QUrl.fromLocalFile(str(path)) for path in paths])
            if preserve_names:
                names = '\0'.join(path.name for path in paths) + '\0\0'
                mime.setData('application/x-qt-windows-mime;value="FileNameMapW"', names.encode('utf-16-le'))
            drag = QDrag(self)
            drag.setMimeData(mime)
            drag.setPixmap(preview)
            drag.setHotSpot(QPoint(-12, -12))
            drag.setDragCursor(cursor, Qt.CopyAction)
            drag.setDragCursor(cursor, Qt.MoveAction)
            drag.setDragCursor(blocked_cursor, Qt.IgnoreAction)
        main = self.pane.main
        main.native_file_drag = state
        handoff_message = main.tr_key('windows_drag_handoff') if os.name == 'nt' else None
        name_warning = main.tr_key('windows_archive_drag_name_warning') if handoff_message and explorer_may_trim else ''
        if name_warning:
            handoff_message = name_warning
        previous_status = main.status.text()
        accepted = False
        if handoff_message:
            main.status.setText(handoff_message)
            main.status.repaint()
        try:
            if virtual_export is not None:
                accepted = virtual_export.drag(lambda: main.closing)
            else:
                accepted = drag.exec(Qt.CopyAction) == Qt.CopyAction
        finally:
            main.native_file_drag = None
            if handoff_message and main.status.text() == handoff_message:
                accepted_elsewhere = accepted and state['directory'] is None
                main.status.setText(name_warning if accepted_elsewhere and name_warning else previous_status)
            if drag is not None:
                drag.deleteLater()
        if accepted and state['directory'] is not None:
            if reenter:
                reenter(state['directory'])
            else:
                self.pane.main.transfer(move, paths, state['directory'])
            return False
        return accepted

    def dragEnterEvent(self, event):
        if self.pane.archive or (self.pane.main.busy and not self.pane.main.operation_running):
            self.pane.main.clear_file_drop(self)
            event.ignore()
        else:
            self.pane.main.preview_file_drop(self, event)

    def dragMoveEvent(self, event):
        self.dragEnterEvent(event)

    def dragLeaveEvent(self, event):
        self.pane.main.clear_file_drop(self)
        super().dragLeaveEvent(event)

    def dropEvent(self, event):
        if self.pane.archive or (self.pane.main.busy and not self.pane.main.operation_running):
            self.pane.main.clear_file_drop(self)
            event.ignore()
            return
        entry = self.pane.entry_at(self.indexAt(event.position().toPoint()))
        directory = entry.path if entry and entry.directory else self.pane.directory
        self.pane.main.finish_file_drop(self, event, directory)

    def moveCursor(self, action, modifiers):
        if os.name == 'nt' and action in (QAbstractItemView.MoveHome, QAbstractItemView.MoveEnd):
            model = self.model()
            if model is not None and self.isColumnHidden(model.columnCount() - 1):
                # Compact Windows tables hide metadata columns. Keep the
                # cursor in the visible name column at either end of the list.
                row = 0 if action == QAbstractItemView.MoveHome else model.rowCount() - 1
                return model.index(row, 0)
        return super().moveCursor(action, modifiers)

    def keyPressEvent(self, event):
        if event.key() in (Qt.Key_Return, Qt.Key_Enter):
            self.pane.main.open_selected()
        elif event.key() == Qt.Key_Space and not event.modifiers():
            self.pane.main.preview_selected()
        else:
            previous = self.currentIndex()
            super().keyPressEvent(event)
            if os.name == 'nt' and self.hasFocus() and (self.currentIndex() != previous or event.key() in (
                    Qt.Key_Up, Qt.Key_Down, Qt.Key_PageUp, Qt.Key_PageDown, Qt.Key_Home, Qt.Key_End)):
                # Reveal after the selection and nested pane layouts settle.
                QTimer.singleShot(0, self, self.reveal_current_row)

    def contextMenuEvent(self, event):
        if os.name != 'nt':
            super().contextMenuEvent(event)
            return
        if event.reason() != QContextMenuEvent.Keyboard:
            self.context_menu(event.pos())
        else:
            selection = self.selectionModel()
            index = self.currentIndex().siblingAtColumn(0)
            if not index.isValid() or not selection.isRowSelected(index.row()):
                index = next(iter(selection.selectedRows()), index)
            self.reveal_row(index)
            area = self.viewport().rect()
            visible = self.visualRect(index).intersected(area)
            self.context_menu(visible.center() if not visible.isEmpty() else area.center(), index=index)
        event.accept()

    def context_menu(self, point, *, index=None):
        menu = QMenu(self)
        if index is None:
            index = self.indexAt(point)
        if not index.isValid():
            self.pane.main.activate(self.pane)
            self.clearSelection()
            if not self.pane.archive:
                new = menu.addMenu('Neu' if self.pane.main.language == 'de' else 'New')
                new.addAction(self.pane.main.actions['new_folder'])
                new.addAction(self.pane.main.actions['new_file'])
                paste = menu.addAction('Einfügen' if self.pane.main.language == 'de' else 'Paste')
                mime = QApplication.clipboard().mimeData()
                paste.setEnabled(bool(mime and (mime.hasUrls() or mime.hasFormat('x-special/gnome-copied-files'))))
                paste.triggered.connect(self.pane.main.paste_clipboard)
                menu.addSeparator()
            refresh = menu.addAction(self.pane.main.tr_key('refresh'))
            refresh.triggered.connect(self.pane.refresh)
            menu.addAction(self.pane.main.actions['hidden'])
        else:
            if not self.selectionModel().isRowSelected(index.row()):
                self.clearSelection()
                self.selectRow(index.row())
            self.selectionModel().setCurrentIndex(index, QItemSelectionModel.NoUpdate)
            self.pane.main.activate(self.pane)
            for key in ('open', 'open_with', 'preview'):
                menu.addAction(self.pane.main.actions[key])
            clipboard_commands = os.name == 'nt' and not self.pane.archive
            if clipboard_commands:
                menu.addSeparator()
                for action in self.clipboard_menu_actions.values():
                    menu.addAction(action)
                menu.addSeparator()
            for key in ('copy', 'move', 'rename', 'zip', 'extract', 'trash', 'info'):
                action = self.pane.main.actions[key]
                if clipboard_commands and key in ('copy', 'move'):
                    label = self.pane.main.tr_key(f'{key}_other_pane')
                    item = menu.addAction(action.icon(), f'{label}\t{action.shortcut().toString()}', action.trigger)
                    item.setEnabled(action.isEnabled())
                    item.setVisible(action.isVisible())
                else:
                    menu.addAction(action)
            from .cloud_actions import add_cloud_actions
            add_cloud_actions(menu, self.pane)
        try:
            menu.exec(self.viewport().mapToGlobal(point))
        finally:
            menu.deleteLater()


class WindowsFolderModel(QFileSystemModel):
    def __init__(self, parent):
        super().__init__(parent)
        self.drive_names = {}
        self.drive_icon = QApplication.style().standardIcon(QStyle.SP_DriveHDIcon)

    def hasChildren(self, parent=QModelIndex()):
        # QTreeView also asks for expansion hints via UI Automation, even
        # on collapsed, disconnected drive roots. All rows are directories.
        return not parent.isValid() or parent.column() == 0

    def flags(self, index):
        # The read-only tree contains only directories. Qt's implementation
        # calls QFileInfo.isDir() even for accessibility selection queries,
        # causing synchronous GetFileAttributesExW on disconnected drives.
        if not index.isValid():
            return Qt.NoItemFlags
        return Qt.ItemIsEnabled | Qt.ItemIsSelectable | Qt.ItemIsDragEnabled

    def drive_path(self, index):
        # QFileSystemModel.filePath may consult a sleeping or disconnected
        # volume. A Windows drive node already holds its name (e.g. "Z:").
        return self.fileName(index).replace('\\', '/').rstrip('/') + '/'

    def set_drive_names(self, names):
        previous = self.drive_names
        if names == previous:
            return
        self.drive_names = names
        for row in range(self.rowCount()):
            index = self.index(row, 0)
            path = self.drive_path(index).casefold()
            if previous.get(path) != names.get(path):
                self.dataChanged.emit(index, index, [Qt.DisplayRole, Qt.AccessibleTextRole])

    def data(self, index, role=Qt.DisplayRole):
        # Do not ask QFileInfo for type, date, size or an icon on a drive
        # root. Drive labels arrive via the asynchronous location scanner.
        if not index.isValid():
            return None
        if not index.parent().isValid():
            if index.column() != 0:
                return None
            if role in (Qt.DisplayRole, Qt.AccessibleTextRole):
                path = self.drive_path(index)
                return self.drive_names.get(path.casefold(), path)
            if role == Qt.DecorationRole:
                return self.drive_icon
            if role not in (QFileSystemModel.FilePathRole, QFileSystemModel.FileNameRole):
                return None
        return super().data(index, role)


class FolderTree(QTreeView):
    def __init__(self, pane):
        super().__init__(pane)
        self.pane = pane
        self.setHeaderHidden(True)
        self.setHorizontalScrollMode(QAbstractItemView.ScrollPerPixel)
        if os.name == 'nt':
            self.setIndentation(16)
            self.header().setResizeContentsPrecision(0)
            self.visible_width_timer = QTimer(self)
            self.visible_width_timer.setSingleShot(True)
            self.visible_width_timer.timeout.connect(lambda: self.resizeColumnToContents(0))
            self.verticalScrollBar().valueChanged.connect(lambda: self.visible_width_timer.start(0))
        self.setAcceptDrops(True)
        self.setDragDropMode(QAbstractItemView.DropOnly)
        self.setDropIndicatorShown(True)

    def editable_folder(self, path):
        remote = self.pane.remote_tree
        return (path.is_absolute() and path != path.parent
                and (remote is None or remote.root in path.parents))

    def folder_command(self, path, command):
        pane = self.pane
        main = pane.main
        if path is None or main.closing or main.busy:
            return
        if command == 'open':
            pane.navigate(path)
            return
        if not self.editable_folder(path):
            return
        # Resolve the folder through the regular parent listing. This preserves
        # cloud object identities, policy checks and the standard confirmation.
        pane.navigate(path.parent, tree_request_action=(path, command))

    def contextMenuEvent(self, event):
        if os.name != 'nt':
            return super().contextMenuEvent(event)
        keyboard = event.reason() == QContextMenuEvent.Keyboard
        index = self.currentIndex() if keyboard else self.indexAt(event.pos())
        path = self.pane.folder_tree_path(index)
        if path is None:
            return
        self.setCurrentIndex(index)
        main = self.pane.main
        main.activate(self.pane)
        menu = QMenu(self)
        try:
            commands = {}
            for key in ('open', 'copy', 'move', 'rename', 'trash', 'info'):
                if key != 'open' and not self.editable_folder(path):
                    break
                action = main.actions[key]
                label = main.tr_key(key + '_other_pane') if key in ('copy', 'move') else action.text()
                item = menu.addAction(action.icon(), label)
                item.setEnabled(not main.busy)
                commands[item] = key
            point = self.visualRect(index).center() if keyboard else event.pos()
            chosen = menu.exec(self.viewport().mapToGlobal(point))
            if chosen in commands:
                self.folder_command(path, commands[chosen])
        finally:
            menu.deleteLater()

    def event(self, event):
        if os.name == 'nt' and event.type() in (QEvent.ShortcutOverride, QEvent.KeyPress):
            command = {(Qt.Key_Delete, Qt.NoModifier): 'trash',
                       (Qt.Key_Delete, Qt.ShiftModifier): 'permanent',
                       (Qt.Key_F2, Qt.NoModifier): 'rename',
                       (Qt.Key_F5, Qt.NoModifier): 'copy',
                       (Qt.Key_F6, Qt.NoModifier): 'move',
                       (Qt.Key_I, Qt.ControlModifier): 'info'}.get((event.key(), event.modifiers()))
            if command:
                event.accept()
                if event.type() == QEvent.KeyPress and not event.isAutoRepeat():
                    self.folder_command(self.pane.folder_tree_path(self.currentIndex()), command)
                return True
        return super().event(event)

    def resizeEvent(self, event):
        if os.name == 'nt':
            # Reduce indentation in a narrow pane so the selected name can
            # appear without hiding the first letters in shallower rows.
            indentation = 12 if event.size().width() < 220 else 16
            if self.indentation() != indentation:
                self.setIndentation(indentation)
        super().resizeEvent(event)

    def scrollTo(self, index, hint=QAbstractItemView.EnsureVisible):
        super().scrollTo(index, hint)
        if os.name == 'nt' and self.visible_width_timer.isActive():
            self.visible_width_timer.stop()
            self.resizeColumnToContents(0)
        rect = self.visualRect(index)
        if rect.isValid():
            # Reveal the start of the label without scrolling to the end of
            # the entire column, which can hide labels in shallower rows.
            label_width = self.fontMetrics().horizontalAdvance('MMMM')
            last_start = max(0, self.viewport().width() - label_width)
            offset = min(rect.left(), 0) + max(0, rect.left() - last_start)
            horizontal = self.horizontalScrollBar()
            if offset:
                horizontal.setValue(horizontal.value() + offset)

    def dragEnterEvent(self, event):
        if self.pane.main.busy and not self.pane.main.operation_running:
            self.pane.main.clear_file_drop(self)
            event.ignore()
        else:
            self.pane.main.preview_file_drop(self, event)

    def dragMoveEvent(self, event):
        index = self.indexAt(event.position().toPoint())
        if self.pane.main.open_pane_reentry(self, event):
            self.dragEnterEvent(event)
        elif self.pane.folder_tree_path(index) is not None:
            self.setCurrentIndex(index)
            self.dragEnterEvent(event)
        else:
            self.pane.main.clear_file_drop(self)
            event.ignore()

    def dragLeaveEvent(self, event):
        self.pane.main.clear_file_drop(self)
        super().dragLeaveEvent(event)

    def dropEvent(self, event):
        index = self.indexAt(event.position().toPoint())
        directory = (self.pane.directory if self.pane.main.open_pane_reentry(self, event)
                     else self.pane.folder_tree_path(index))
        if directory is None or (self.pane.main.busy and not self.pane.main.operation_running):
            self.pane.main.clear_file_drop(self)
            event.ignore()
            return
        self.pane.main.finish_file_drop(self, event, directory)


class HistoryDock(QDockWidget):
    def __init__(self, parent):
        super().__init__(parent)
        self.language = 'en'
        self.screen_connection = None
        self.work_area_connection = None
        self.topLevelChanged.connect(self.watch_window)
        self.visibilityChanged.connect(self.watch_window)
        # Qt resets these names when it updates the native dock controls.
        self.topLevelChanged.connect(self.translate_title_controls, Qt.QueuedConnection)
        self.visibilityChanged.connect(self.translate_title_controls, Qt.QueuedConnection)

    def translate_title_controls(self):
        labels = (
            ('Historie abtrennen', 'Historie schliessen') if self.language == 'de' else
            ('Detach history', 'Close history')
        )
        for name, label in zip(('qt_dockwidget_floatbutton', 'qt_dockwidget_closebutton'), labels):
            button = self.findChild(QAbstractButton, name)
            if button is not None:
                button.setAccessibleName(label)
                button.setToolTip(label)

    def watch_window(self):
        if self.screen_connection is not None:
            QObject.disconnect(self.screen_connection)
            self.screen_connection = None
        handle = self.windowHandle() if self.isFloating() and self.isVisible() else None
        if handle is not None:
            self.screen_connection = handle.screenChanged.connect(self.watch_screen)
        self.watch_screen(handle.screen() if handle is not None else None)

    def watch_screen(self, screen):
        if self.work_area_connection is not None:
            QObject.disconnect(self.work_area_connection)
            self.work_area_connection = None
        if screen is not None:
            self.work_area_connection = screen.availableGeometryChanged.connect(self.fit_to_screen)
            QTimer.singleShot(0, self, self.fit_to_screen)

    def fit_to_screen(self):
        if self.isFloating() and self.isVisible() and not self.isMinimized():
            fit_to_work_area(self)


class RemoteFolderModel(QStandardItemModel):
    path_role = Qt.UserRole + 1
    loaded_role = Qt.UserRole + 2

    def __init__(self, pane, profile, root):
        super().__init__(pane)
        self.profile, self.root = dict(profile) if profile else None, root
        self.folders = {}
        self.folder_icon = pane.style().standardIcon(QStyle.SP_DirIcon)
        if profile:
            label = profile['name']
            icon = provider_icon(profile['kind'])
        else:
            from .provider_mounts import mount_namespace_path
            mount = mount_namespace_path(root)
            label = mount.name or mount.drive
            icon = pane.style().standardIcon(QStyle.SP_DriveNetIcon)
        self.appendRow(self.folder(root, label, icon))

    def update_display_name(self, profile):
        if self.profile and self.profile != profile and dict(self.profile, name=profile['name']) == profile:
            self.profile = dict(profile)
            self.folders[self.root].setText(profile['name'])

    def folder(self, path, label, icon=None):
        item = QStandardItem(icon if icon and not icon.isNull() else self.folder_icon, label)
        item.setEditable(False)
        item.setData(str(path), self.path_role)
        placeholder = QStandardItem()
        placeholder.setEnabled(False)
        item.appendRow(placeholder)
        self.folders[path] = item
        return item

    def ensure_path(self, path):
        current = self.root
        for component in path.relative_to(current).parts:
            child = current / component
            if child not in self.folders:
                parent = self.folders[current]
                if parent.rowCount() == 1 and parent.child(0).data(self.path_role) is None:
                    parent.removeRow(0)
                parent.appendRow(self.folder(child, component))
            current = child
        return self.folders[current]

    def populate(self, path, entries):
        current = self.ensure_path(path)
        names = {path / entry.name: entry.name for entry in entries
                 if entry.directory and not any(char in entry.name for char in ('\\', ':'))
                 and Path(entry.name).parts == (entry.name,)}
        for row in range(current.rowCount() - 1, -1, -1):
            value = current.child(row).data(self.path_role)
            if value is None or Path(value) not in names:
                if value is not None:
                    removed = Path(value)
                    for descendant in tuple(self.folders):
                        if descendant.is_relative_to(removed):
                            del self.folders[descendant]
                current.removeRow(row)
        for child, label in sorted(names.items(), key=lambda pair: pair[1].casefold()):
            if child not in self.folders:
                current.appendRow(self.folder(child, label))
        current.setData(True, self.loaded_role)
        return current.index()


@dataclass
class PaneTab:
    location: tuple
    navigation: list
    navigation_index: int


class Pane(QFrame):
    activation_events = (QEvent.MouseButtonPress, QEvent.MouseButtonDblClick, QEvent.FocusIn)
    MAX_TABS = 32

    def __init__(self, main, number, directory, *, online_restore=None):
        super().__init__()
        self.main, self.number = main, number
        self.directory, self.archive, self.prefix = Path(directory), None, ''
        self.navigation, self.nav_index = [], -1
        self.generation = 0
        self.thumbnail_relist_attempted = set()
        self.load_cancel = threading.Event()
        self.cloud_fallback_timer = QTimer(self)
        self.cloud_fallback_timer.setSingleShot(True)
        self.cloud_fallback_timer.setTimerType(Qt.PreciseTimer)
        self.cloud_fallback_timer.timeout.connect(self.expire_cloud_fallback)
        self.cloud_fallback_message = ''
        self.cloud_fallback_expired_message = ''
        self.cloud_archive_selections = {}
        self.opening_cloud_archive = False
        self.remote = False
        self.setObjectName('pane')
        self.setProperty('side', str(number))
        layout = QVBoxLayout(self)
        layout.setContentsMargins(8, 6, 8, 5)
        layout.setSpacing(4)
        title_row = QHBoxLayout()
        self.title = QLabel()
        self.title.setTextFormat(Qt.PlainText)
        self.title.setObjectName('paneTitle')
        self.title.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Fixed)
        title_row.addWidget(self.title, 1)
        self.selected_label = QLabel()
        self.selected_label.setObjectName('muted')
        title_row.addWidget(self.selected_label)
        layout.addLayout(title_row)
        if os.name == 'nt':
            tabs_row = QHBoxLayout()
            tabs_row.setSpacing(4)
            self.tab_bar = QTabBar()
            self.tab_bar.setObjectName('paneTabs')
            self.tab_bar.setElideMode(Qt.ElideMiddle)
            self.tab_bar.setExpanding(False)
            self.tab_bar.setUsesScrollButtons(True)
            self.tab_bar.setDocumentMode(True)
            self.tab_bar.setDrawBase(False)
            tabs_row.addWidget(self.tab_bar, 1)
            self.add_tab_button = QPushButton('+')
            self.add_tab_button.setFixedWidth(28)
            self.add_tab_button.clicked.connect(self.new_tab)
            tabs_row.addWidget(self.add_tab_button)
            layout.addLayout(tabs_row)
        navigation = QHBoxLayout()
        for label, hint, callback in [('‹', 'Alt+Left', lambda: self.travel(-1)),
                                      ('›', 'Alt+Right', lambda: self.travel(1)),
                                      ('↑', 'Alt+Up', self.up)]:
            button = QPushButton(label)
            button.setFixedWidth(32)
            button.setToolTip(hint)
            button.clicked.connect(callback)
            navigation.addWidget(button)
        self.path_edit = PathEdit() if os.name == 'nt' else QLineEdit()
        self.path_edit.setAccessibleName(f'Path {number}')
        self.path_edit.returnPressed.connect(self.navigate_text)
        navigation.addWidget(self.path_edit, 1)
        layout.addLayout(navigation)
        splitter = FilePaneSplitter() if os.name == 'nt' else QSplitter(Qt.Horizontal)
        if os.name == 'nt':
            splitter.setObjectName('filePaneSplitter')
            splitter.setHandleWidth(8)
        self.tree_model = WindowsFolderModel(self) if os.name == 'nt' else QFileSystemModel(self)
        self.tree_model.setFilter(QDir.AllDirs | QDir.NoDotAndDotDot | (QDir.Hidden if main.hidden else QDir.Filter(0)))
        self.tree_model.setRootPath('' if os.name == 'nt' else '/')
        self.tree = FolderTree(self)
        self.tree.setObjectName('folderTree')
        self.tree.setModel(self.tree_model)
        self.tree.setRootIndex(self.tree_model.index('' if os.name == 'nt' else '/'))
        for column in range(1, 4):
            self.tree.hideColumn(column)
        self.remote_tree = None
        self.remote_tree_cancel = {}
        self.tree.clicked.connect(self.open_tree_folder)
        self.tree.activated.connect(self.activate_remote_tree_folder)
        self.tree.expanded.connect(self.expand_remote_tree)
        self.tree_model.directoryLoaded.connect(self.tree_directory_loaded)
        self.tree.setMinimumWidth(110)
        self.tree.setTextElideMode(Qt.ElideNone)
        self.tree.header().setSectionResizeMode(0, QHeaderView.ResizeToContents)
        self.tree.header().setStretchLastSection(False)
        if os.name == 'nt':
            tree_panel = QWidget()
            tree_panel.setObjectName('treePanel')
            tree_layout = QVBoxLayout(tree_panel)
            tree_layout.setContentsMargins(5, 4, 3, 3)
            tree_layout.setSpacing(2)
            self.tree_label = QLabel()
            self.tree_label.setObjectName('paneSectionLabel')
            tree_layout.addWidget(self.tree_label)
            tree_layout.addWidget(self.tree, 1)
            splitter.addWidget(tree_panel)
        else:
            splitter.addWidget(self.tree)
        right = QWidget()
        right.setMinimumWidth(170)
        right_layout = QVBoxLayout(right)
        right_layout.setContentsMargins(0, 0, 0, 0)
        right_layout.setSpacing(3)
        if os.name == 'nt':
            self.files_label = QLabel()
            self.files_label.setObjectName('paneSectionLabel')
            right_layout.addWidget(self.files_label)
        self.filter = QLineEdit()
        self.filter.setClearButtonEnabled(True)
        right_layout.addWidget(self.filter)
        filter_row = QHBoxLayout()
        self.filter_hint = QLabel()
        self.filter_hint.setTextFormat(Qt.PlainText)
        self.filter_hint.setWordWrap(True)
        self.filter_hint.setObjectName('muted')
        self.clear_filter = QPushButton()
        self.clear_filter.clicked.connect(self.filter.clear)
        filter_row.addWidget(self.filter_hint, 1)
        filter_row.addWidget(self.clear_filter)
        right_layout.addLayout(filter_row)
        clear_action = QAction(self.filter)
        clear_action.setShortcut(QKeySequence('Esc'))
        clear_action.setShortcutContext(Qt.WidgetShortcut)
        clear_action.triggered.connect(self.filter.clear)
        self.filter.addAction(clear_action)
        self.model = EntryModel(self)
        self.proxy = EntryProxy(self)
        self.proxy.setSourceModel(self.model)
        self.proxy.setSortRole(Qt.UserRole)
        self.proxy.setFilterCaseSensitivity(Qt.CaseInsensitive)
        self.proxy.setFilterKeyColumn(0)
        self.filter.textChanged.connect(self.proxy.setFilterFixedString)
        self.filter.textChanged.connect(lambda _: self.selection_changed())
        self.table = FileTable(self)
        self.table.setModel(self.proxy)
        if os.name == 'nt':
            self.filter.textChanged.connect(self.table.cancel_hidden_thumbnails)
        self.table.horizontalHeader().setMinimumSectionSize(56)
        self.table.horizontalHeader().setSectionResizeMode(0, QHeaderView.Stretch)
        self.table.sortByColumn(0, Qt.AscendingOrder)
        self.table.doubleClicked.connect(lambda index: self.open_entry(self.entry_at(index)))
        self.table.selectionModel().selectionChanged.connect(self.selection_changed)
        if os.name != 'nt':
            right_layout.addWidget(self.table)
        self.message = QLabel()
        self.message.setWordWrap(True)
        self.message.setObjectName('muted')
        if os.name == 'nt':
            self.message.hide()
        right_layout.addWidget(self.message)
        self.thumbnail_status = QLabel()
        self.thumbnail_status.setObjectName('muted')
        self.thumbnail_status.setWordWrap(True)
        self.thumbnail_status.setTextFormat(Qt.PlainText)
        if os.name != 'nt':
            right_layout.addWidget(self.thumbnail_status)
        loading_row = QHBoxLayout()
        self.loading_bar = QProgressBar()
        self.loading_bar.setRange(0, 0)
        self.loading_bar.hide()
        self.stop_loading = QPushButton('✕')
        self.stop_loading.setToolTip('Laden abbrechen / Cancel loading')
        self.stop_loading.clicked.connect(self.cancel_loading)
        self.stop_loading.hide()
        self.retry_loading = QPushButton('Erneut laden / Retry')
        self.repair_profile = None
        self.reconfirm_profile = None
        self.retry_loading.clicked.connect(self.retry_or_repair)
        self.retry_loading.hide()
        loading_row.addWidget(self.loading_bar)
        loading_row.addWidget(self.stop_loading)
        loading_row.addWidget(self.retry_loading)
        right_layout.addLayout(loading_row)
        if os.name == 'nt':
            right_layout.addWidget(self.table, 1)
            right_layout.addWidget(self.thumbnail_status)
        splitter.addWidget(right)
        splitter.setStretchFactor(1, 1)
        self.tree_splitter = splitter
        windows_split = os.name == 'nt'
        sizes = [180, 460] if windows_split else [280, 350]
        minimums = [tree_panel.minimumSizeHint().width(), right.minimumWidth()] if windows_split else [150, 240]
        saved_sizes = main.settings.value(f'pane{number}_tree_sizes')
        if isinstance(saved_sizes, list) and len(saved_sizes) == 2:
            try:
                sizes = [max(minimum, int(size)) for size, minimum in zip(saved_sizes, minimums)]
            except (ValueError, TypeError):
                pass
        splitter.setSizes(sizes)
        splitter.splitterMoved.connect(lambda *_: main.settings.setValue(f'pane{number}_tree_sizes', splitter.sizes()))
        layout.addWidget(splitter, 1)
        self.watcher = QFileSystemWatcher(self)
        self.refresh_timer = QTimer(self)
        self.refresh_timer.setSingleShot(True)
        self.refresh_timer.setInterval(250)
        self.refresh_timer.timeout.connect(lambda: self.refresh() if not self.main.busy else None)
        self.watcher.directoryChanged.connect(lambda _: self.refresh_timer.start())
        self.navigate(self.directory, online_restore=online_restore)
        if os.name == 'nt':
            self.restore_tabs(online_restore is not None)
        QApplication.instance().installEventFilter(self)

    def eventFilter(self, watched, event):
        # Include labels, empty margins, headers, scrollbars and later-created
        # children; focus in an editor must keep its normal editing behaviour.
        kind = event.type()
        if kind not in self.activation_events:
            return False
        if (isinstance(watched, QWidget)
                and (watched is self or self.isAncestorOf(watched))
                and self in self.main.panes):
            if self.main.active is not self:
                self.main.activate(self)
            if kind != QEvent.FocusIn and watched.focusPolicy() == Qt.NoFocus:
                target = watched
                while target is not None and target is not self and target.focusPolicy() == Qt.NoFocus:
                    target = target.parentWidget()
                if target is None or target is self:
                    target = self.table
                target.setFocus(Qt.MouseFocusReason)
        return super().eventFilter(watched, event)

    def restore_tabs(self, has_saved_online_view):
        try:
            data = json.loads(self.main.settings.value(f'pane{self.number}_tabs', '{}'))
            directories = data['directories']
            index = data['selected']
            if not 0 <= index < len(directories) <= self.MAX_TABS:
                raise ValueError()
            if not all(isinstance(value, str) and Path(value).is_absolute() for value in directories):
                raise ValueError()
        except (KeyError, ValueError, TypeError):
            directories, index = [str(self.directory)], 0
        if not has_saved_online_view:
            directories[index] = str(self.directory)
        self.tab_sessions = [
            PaneTab((Path(directory), None, ''), [(Path(directory), None, '')], 0) for directory in directories
        ]
        self.tab_index = index
        for tab in self.tab_sessions:
            self.tab_bar.addTab(self.tab_title(tab.location))
        self.tab_bar.setCurrentIndex(index)
        self.tab_bar.setTabsClosable(len(self.tab_sessions) > 1)
        self.update_active_tab()
        self.tab_bar.currentChanged.connect(self.switch_tab)
        self.tab_bar.tabCloseRequested.connect(self.close_tab)
        self.save_tabs()

    def tab_title(self, location, online_location=None):
        directory, archive, _ = location
        label = (archive or directory).name or str(directory)
        if not archive and online_location and not online_location[1]:
            label = online_location[0]['name']
        return label.replace('&', '&&')

    def update_active_tab_title(self, online_location):
        title = self.tab_title(self.location(), online_location)
        if self.tab_bar.tabText(self.tab_index) != title:
            self.tab_bar.setTabText(self.tab_index, title)

    def update_active_tab(self):
        from .external_cloud import profile_at_path

        self.tab_bar.setEnabled(not self.remote)
        self.add_tab_button.setEnabled(not self.remote and len(self.tab_sessions) < self.MAX_TABS)
        self.update_active_tab_title(profile_at_path(self.main, self.directory) if self.remote else None)
        self.tab_bar.setTabToolTip(self.tab_index, self.path_edit.text())

    def save_tabs(self):
        data = {'directories': [str(tab.location[0]) for tab in self.tab_sessions], 'selected': self.tab_index}
        self.main.settings.setValue(f'pane{self.number}_tabs', json.dumps(data, ensure_ascii=False))

    def new_tab(self):
        if self.remote or len(self.tab_sessions) >= self.MAX_TABS:
            return
        location = self.location()
        self.tab_sessions.append(PaneTab(location, [location], 0))
        index = self.tab_bar.addTab(self.tab_title(location))
        self.tab_bar.setTabsClosable(True)
        self.tab_bar.setCurrentIndex(index)

    def switch_tab(self, index):
        if index < 0 or self.remote:
            return
        tab = self.tab_sessions[index]
        self.tab_index = index
        self.navigation = tab.navigation
        self.nav_index = tab.navigation_index
        self.navigate(*tab.location, remember=False)

    def close_tab(self, index=None):
        if self.remote or len(self.tab_sessions) <= 1:
            return
        current = self.tab_index
        if index is None:
            index = current
        self.tab_sessions.pop(index)
        next_tab = min(current, len(self.tab_sessions) - 1) if index == current else current - int(index < current)
        with QSignalBlocker(self.tab_bar):
            self.tab_bar.removeTab(index)
            self.tab_bar.setCurrentIndex(next_tab)
            self.tab_bar.setTabsClosable(len(self.tab_sessions) > 1)
        if index == current:
            self.switch_tab(next_tab)
        else:
            self.tab_index = next_tab
            self.save_tabs()
        self.add_tab_button.setEnabled(True)

    def location(self):
        return (self.directory, self.archive, self.prefix)

    def navigate(self, directory, archive=None, prefix='', remember=True, *, archive_rows=None,
                 online_restore=None, confirm_saved_parent=False, tree_request_action=None):
        self.main.activate(self)
        self.opening_cloud_archive = False
        self.online_restore = online_restore
        self.confirm_saved_parent = confirm_saved_parent
        directory = Path(os.path.abspath(directory))
        previous_directory, previous_archive, previous_prefix = self.location()
        self.return_selection = None
        if archive == previous_archive and archive and previous_prefix:
            old = PurePosixPath(previous_prefix.rstrip('/'))
            if old.parent == PurePosixPath(prefix or '.'):
                self.return_selection = old.name
        elif previous_archive and not archive and directory == previous_archive.parent:
            self.return_selection = previous_archive.name
        elif not archive and not previous_archive and previous_directory != directory and previous_directory.parent == directory:
            self.return_selection = previous_directory.name
        self.directory, self.archive, self.prefix = directory, archive, prefix
        self.main.activate(self)
        if remember:
            del self.navigation[self.nav_index + 1:]
            if not self.navigation or self.navigation[-1] != self.location():
                self.navigation.append(self.location())
            self.nav_index = len(self.navigation) - 1
        self.path_edit.setText(str(archive) + '!/' + prefix if archive else str(directory))
        self.filter.clear()
        if self.watcher.directories():
            self.watcher.removePaths(self.watcher.directories())
        self.remote = online_restore is not None or remote_location(directory)
        self.prepare_remote_tree()
        if hasattr(self, 'tab_sessions'):
            self.update_active_tab()
            if not self.remote:
                self.tab_sessions[self.tab_index] = PaneTab(self.location(), self.navigation, self.nav_index)
                self.save_tabs()
        if not self.remote:
            self.watcher.addPath(str(directory))
        self.main.settings.setValue(f'pane{self.number}', str(directory))
        self.sync_tree()
        if online_restore is not None:
            self.show_online_restore_loading()
        else:
            self.refresh(archive_rows=archive_rows, tree_request_action=tree_request_action)

    def show_listing_message(self, message):
        self.message.setText(message)
        if os.name == 'nt':
            self.message.setVisible(bool(message))

    def show_online_restore_loading(self):
        self.retry_loading.hide()
        self.loading_bar.show()
        self.show_listing_message(self.main.tr_key('loading'))

    def show_online_restore_error(self, error):
        self.loading_bar.hide()
        self.repair_profile = None
        self.reconfirm_profile = None
        if self.online_restore is not None and getattr(error, 'reconfirm_binding', False):
            self.reconfirm_profile = self.online_restore[0]
            self.retry_loading.setText('Kontobindung bestätigen …' if self.main.language == 'de' else 'Confirm account binding …')
            self.main.update_online_listing_status(self.reconfirm_profile, state='online_binding_required')
        elif self.online_restore is not None and getattr(error, 'repair_login', False):
            self.repair_profile = self.online_restore[0]
            self.retry_loading.setText('Verbindung reparieren …' if self.main.language == 'de' else 'Repair connection …')
            self.main.update_online_listing_status(self.repair_profile, state='online_sign_in_required')
        else:
            self.retry_loading.setText('Erneut laden / Retry')
        self.retry_loading.show()
        self.show_listing_message(str(error))

    def tree_directory_loaded(self, *_):
        if any(getattr(pane.table, 'file_drag', None) for pane in self.main.panes):
            return  # Loading a hovered folder must not scroll the tree away.
        self.sync_tree()

    def folder_tree_path(self, index):
        if not index.isValid():
            return None
        if self.remote_tree is not None:
            path = index.data(RemoteFolderModel.path_role)
            return Path(path) if path else None
        if os.name == 'nt' and not index.parent().isValid():
            return Path(self.tree_model.drive_path(index))
        return Path(self.tree_model.filePath(index)) if os.name == 'nt' or self.tree_model.isDir(index) else None

    def open_tree_folder(self, index):
        path = self.folder_tree_path(index)
        if path is not None:
            self.navigate(path)

    def activate_remote_tree_folder(self, index):
        if self.remote_tree is not None and self.folder_tree_path(index) != self.directory:
            self.open_tree_folder(index)

    def prepare_remote_tree(self, *, reset=False):
        profile = root = None
        if os.name == 'nt' and self.remote and not self.archive:
            from .external_cloud import KINDS, profile_at_path, root_for
            from .provider_mounts import mount_namespace_path, mounted_provider_roots, rclone_mount
            from .server_connections import SERVER_KINDS
            from .windows_native import lexical_remote_location
            location = profile_at_path(self.main, self.directory, KINDS.union(SERVER_KINDS))
            if location is not None:
                profile = location[0]
                root = root_for(self.main, profile)
            elif (mount := rclone_mount(self.directory)) and mount[0] in mounted_provider_roots():
                root = mount[0]
            else:
                # Keep the UNC alias or drive letter. Never resolve a network path in Qt.
                anchor = Path(self.directory.anchor)
                drive = mount_namespace_path(anchor).drive
                unc = drive.startswith('\\\\') and not drive.startswith(('\\\\?\\', '\\\\.\\'))
                if unc or (len(drive) == 2 and drive.endswith(':') and lexical_remote_location(anchor)):
                    root = anchor
        if root is not None:
            if reset or self.remote_tree is None or (self.remote_tree.root, self.remote_tree.profile) != (root, profile):
                old = self.remote_tree
                self.cancel_remote_tree()
                self.remote_tree = RemoteFolderModel(self, profile, root)
                self.tree.setModel(self.remote_tree)
                if old is not None:
                    old.deleteLater()
            self.tree.setCurrentIndex(QModelIndex())
        elif self.remote_tree is not None:
            old = self.remote_tree
            self.cancel_remote_tree()
            self.remote_tree = None
            self.tree.setModel(self.tree_model)
            self.tree.setRootIndex(self.tree_model.index(''))
            for column in range(1, 4):
                self.tree.hideColumn(column)
            old.deleteLater()

    def cancel_remote_tree(self):
        for cancel in self.remote_tree_cancel.values():
            cancel.set()
        self.remote_tree_cancel.clear()

    def select_remote_tree_folder(self, directory, entries, parent_entries):
        model = self.remote_tree
        with QSignalBlocker(self.tree):
            if parent_entries is not None:
                model.populate(directory.parent, parent_entries)
            index = model.populate(directory, entries)
            self.tree.expand(index)
            parent = index.parent()
            while parent.isValid():
                self.tree.expand(parent)
                parent = parent.parent()
            self.tree.setCurrentIndex(index)
            self.tree.scrollTo(index)

    def expand_remote_tree(self, index):
        model = self.remote_tree
        if model is None or index.data(RemoteFolderModel.loaded_role):
            return
        directory = self.folder_tree_path(index)
        if directory is None or directory in self.remote_tree_cancel or self.main.closing:
            return
        from .online_ui import list_cloud
        from .cloud_listing import CloudAccountCheckError, CloudAuthenticationError
        from .server_connections import SERVER_KINDS
        cancel = threading.Event()
        self.remote_tree_cancel[directory] = cancel
        hidden = self.main.hidden

        def read_folders():
            if model.profile is None or model.profile['kind'] in SERVER_KINDS:
                return listing(directory, hidden, cancel=cancel)
            return list_cloud(self.main, model.profile, directory, cancel)

        task = Task(read_folders)

        def done(rows, error):
            if self.remote_tree is not model or cancel.is_set():
                return
            self.remote_tree_cancel.pop(directory, None)
            item = model.folders.get(directory)
            if item is None:
                return
            warning = getattr(rows, 'warning', '')
            if isinstance(error, (CloudAccountCheckError, CloudAuthenticationError)):
                self.prepare_remote_tree(reset=True)
                return
            if error or warning:
                item.setToolTip(str(error) if error else warning)
                return
            item.setToolTip('')
            visible = [row for row in rows if self.main.hidden or not row.name.startswith('.')]
            with QSignalBlocker(self.tree):
                model.populate(directory, visible)

        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def sync_tree(self):
        if self.remote or getattr(self.main, "closing", False):
            return
        index = self.tree_model.index(str(self.directory))
        if index.isValid():
            parent = index.parent()
            while parent.isValid():
                self.tree.expand(parent)
                parent = parent.parent()
            self.tree.setCurrentIndex(index)
            self.tree.scrollTo(index)

    def navigate_text(self):
        value = os.path.expanduser(self.path_edit.text())
        marker = value.find('!/')
        if marker >= 0 and is_archive(value[:marker]):
            archive = Path(value[:marker])
            prefix = value[marker + 2:]
            self.navigate(archive.parent, archive, prefix.rstrip('/') + '/' if prefix else '')
        else:
            self.navigate(Path(value))

    def travel(self, delta):
        index = self.nav_index + delta
        if 0 <= index < len(self.navigation):
            self.nav_index = index
            self.navigate(*self.navigation[index], remember=False)

    def up(self):
        if self.archive and self.prefix:
            prefix = str(PurePosixPath(self.prefix.rstrip('/')).parent)
            self.navigate(self.directory, self.archive, '' if prefix == '.' else prefix + '/')
        elif self.archive:
            self.navigate(self.archive.parent)
        else:
            self.navigate(self.directory.parent)

    def retry_or_repair(self):
        if self.reconfirm_profile is not None:
            profile = self.reconfirm_profile
            if self.online_restore is not None:
                self.main.confirm_cloud_binding(profile, on_confirm=lambda: self.main.retry_online_restore(profile))
            else:
                self.main.confirm_cloud_binding(profile)
        elif self.repair_profile is not None:
            self.main.edit_online_profile(self.repair_profile)
        else:
            self.refresh()

    def cancel_loading(self):
        self.repair_profile = None
        self.reconfirm_profile = None
        self.retry_loading.setText('Erneut laden / Retry')
        self.opening_cloud_archive = False
        self.load_cancel.set()
        self.generation += 1
        self.loading_bar.hide()
        self.stop_loading.hide()
        self.retry_loading.show()
        self.show_listing_message('Abgebrochen / Cancelled')

    def expire_cloud_fallback(self):
        self.listed_location = None
        self.model.replace([])
        if self.remote_tree is not None:
            self.prepare_remote_tree(reset=True)
        self.selection_changed()
        if self.message.text() == self.cloud_fallback_message:
            self.show_listing_message(self.cloud_fallback_expired_message)

    def refresh(self, automatic=False, *, archive_rows=None, tree_request_action=None):
        # A provider discovery refresh must not cancel a user-initiated archive check.
        if getattr(self.main, "closing", False) or self.opening_cloud_archive:
            return
        if self.online_restore is not None:
            if not automatic:
                self.main.retry_online_restore(self.online_restore[0])
            return
        if not automatic:
            self.cloud_retry_count = 0
            self.thumbnail_relist_attempted.clear()
        self.main.thumbnails.cancel_remote(self)
        self.load_cancel.set()
        self.load_cancel = threading.Event()
        cancel = self.load_cancel
        self.generation += 1
        generation = self.generation
        directory, archive, prefix = self.location()
        tree_request = self.remote_tree_cancel.pop(directory, None)
        if tree_request is not None:
            tree_request.set()
        archive_selection = self.cloud_archive_selections.get(archive)
        self.message.setToolTip('')
        self.show_listing_message(self.main.tr_key('loading'))
        if self.confirm_saved_parent or getattr(self, 'listed_location', None) != self.location():
            self.cloud_fallback_timer.stop()
            self.model.replace([])
        self.loading_bar.show()
        self.stop_loading.show()
        self.repair_profile = None
        self.reconfirm_profile = None
        self.retry_loading.setText('Erneut laden / Retry')
        self.retry_loading.hide()
        hidden = self.main.hidden
        local_thumbnails = os.name == 'nt' and not self.remote
        windows_network = os.name == 'nt' and self.remote
        profile = None
        if self.remote and not archive:
            from .external_cloud import KINDS, profile_at_path
            location = profile_at_path(self.main, directory, KINDS)
            if location is not None:
                profile = dict(location[0])
        from .cloud_listing import CloudAccountCheckError, CloudAuthenticationError, CloudError, LISTING_TIMEOUT
        from .cloud_config import CLOUD_PROVIDERS
        guarded = os.name == 'nt' and profile and profile['kind'] in CLOUD_PROVIDERS and not profile.get('external')
        confirm_parent = bool(self.confirm_saved_parent and guarded and profile['kind'] == 'onedrive')
        awaiting_parent = ('Gespeicherter OneDrive-Ordner wartet auf Bestätigung.' if self.main.language == 'de' else
                           'Waiting to verify the saved OneDrive folder.')
        # The bound listing has separate deadlines for the two account checks and the provider read.
        timeout = 3 * LISTING_TIMEOUT + 2 if guarded else LISTING_TIMEOUT + 2 if profile else 17
        if confirm_parent:
            timeout *= 2
        started = time.monotonic()
        timer = QTimer(self)
        timer.setInterval(250)
        def waiting():
            if generation != self.generation:
                timer.stop()
                return
            elapsed = time.monotonic() - started
            self.show_listing_message(f'{self.main.tr_key("loading")} · {human_duration(elapsed, self.main.language)} · {"Cloud" if profile else "Netzwerk / Network"}')
            if elapsed >= timeout:
                self.cancel_loading()
                self.show_listing_message('Verbindung antwortet nicht rechtzeitig. Erneut laden oder anderen Ordner öffnen. / Connection timed out; retry or open another folder.')
                timer.stop()
        if self.remote:
            timer.timeout.connect(waiting)
            timer.start()
        confirmed_parent_entries = None

        def work():
            nonlocal confirmed_parent_entries
            if cancel.is_set():
                return []
            if profile:
                from .online_ui import list_cloud
                from .cloud_listing import CloudRows
                if confirm_parent:
                    siblings = list_cloud(self.main, profile, directory.parent, cancel)
                    if getattr(siblings, 'warning', ''):
                        # A cached list may be shown in an open pane, but never validates a saved path.
                        return CloudRows([], awaiting_parent, retry_at=getattr(siblings, 'retry_at', None))
                    if not any(entry.directory and Path(entry.name) == Path(directory.name) for entry in siblings):
                        raise CloudError('Gespeicherter OneDrive-Ordner nicht gefunden. / Saved OneDrive folder not found.')
                    confirmed_parent_entries = [entry for entry in siblings if hidden or not entry.name.startswith('.')]
                rows = list_cloud(self.main, profile, directory, cancel)
                if confirm_parent and getattr(rows, 'warning', ''):
                    return CloudRows([], awaiting_parent, retry_at=getattr(rows, 'retry_at', None))
                return CloudRows([entry for entry in rows if hidden or not entry.name.startswith('.')],
                                 getattr(rows, 'warning', ''), expires_at=getattr(rows, 'expires_at', None),
                                 retry_at=getattr(rows, 'retry_at', None))
            if archive:
                if archive_rows is not None:
                    return archive_rows
                return self.read_archive(archive, prefix, archive_selection, cancel)
            rows = listing(directory, hidden, cancel=cancel)
            if local_thumbnails and not cancel.is_set():
                from .windows_native import lexical_remote_location, thumbnail_versions
                media = {entry.name: entry for entry in rows if not entry.directory and not entry.error
                         and media_kind(entry.name) in ('image', 'video')}
                if media and not lexical_remote_location(directory):
                    try:
                        versions = thumbnail_versions(directory, media, cancel)
                    except OSError:
                        versions = {}
                    # Drivers without file-version metadata still get fresh icons after F5.
                    listing_version = ('listing', time.monotonic_ns())
                    for name, entry in media.items():
                        entry.thumbnail_version = versions.get(name, listing_version)
            elif windows_network and rows and not cancel.is_set():
                from .operations import windows_smb_share
                from .windows_native import thumbnail_versions
                share = windows_smb_share(directory)
                if share:
                    # A drive mapped to a subdirectory and the UNC root share the same lane.
                    share = Path(share).drive.casefold()
                    listing_version = ('smb-listing', time.monotonic_ns())
                    images = {entry.name: entry for entry in rows if not (entry.directory or entry.error)
                              and media_kind(entry.name) == 'image'}
                    try:
                        versions = thumbnail_versions(directory, images, cancel, smb=True) if images else {}
                    except OSError:
                        versions = {}
                    for name, entry in images.items():
                        entry.thumbnail_share = share
                        entry.thumbnail_version = listing_version
                        entry.thumbnail_snapshot = versions.get(name, ())
            return rows
        task = Task(work)
        def done(entries, error):
            timer.stop()
            timer.deleteLater()
            if generation != self.generation:
                return
            self.cloud_fallback_timer.stop()
            self.loading_bar.hide()
            self.stop_loading.hide()
            warning = getattr(entries, 'warning', '')
            retryable = bool(getattr(error, 'retryable', False) or warning)
            if profile and getattr(error, 'reconfirm_binding', False):
                self.reconfirm_profile = profile
                self.retry_loading.setText('Kontobindung bestätigen …' if self.main.language == 'de' else 'Confirm account binding …')
                self.main.update_online_listing_status(profile, state='online_binding_required')
            elif profile and not profile.get('external') and getattr(error, 'repair_login', False):
                self.repair_profile = profile
                self.retry_loading.setText('Verbindung reparieren …' if self.main.language == 'de' else 'Repair connection …')
                self.main.update_online_listing_status(profile, state='online_sign_in_required')
            elif profile and not error and not warning:
                self.confirm_saved_parent = False
                self.main.update_online_listing_status(profile, state='online_connected')
            self.retry_loading.setVisible(bool(error or warning))
            same_location = getattr(self, 'listed_location', None) == self.location()
            selected = {(str(entry.path), entry.member) for entry in self.selected()} if same_location else set()
            current = self.entry_at(self.table.currentIndex()) if same_location else None
            current_key = (str(current.path), current.member) if current else None
            self.model.replace(entries or [])
            if self.remote_tree is not None:
                if isinstance(error, (CloudAccountCheckError, CloudAuthenticationError)):
                    self.prepare_remote_tree(reset=True)
                elif not error and not warning:
                    self.select_remote_tree_folder(directory, entries, confirmed_parent_entries)
            if not error and not (confirm_parent and warning):
                self.listed_location = (directory, archive, prefix)
                for row, entry in enumerate(self.model.entries):
                    key = (str(entry.path), entry.member)
                    if key not in selected and key != current_key:
                        continue
                    index = self.proxy.mapFromSource(self.model.index(row, 0))
                    if not index.isValid():
                        continue
                    if key in selected:
                        self.table.selectionModel().select(index, QItemSelectionModel.Select | QItemSelectionModel.Rows)
                    if key == current_key:
                        self.table.selectionModel().setCurrentIndex(index, QItemSelectionModel.NoUpdate)
                name = getattr(self, 'return_selection', None)
                if name:
                    for row, entry in enumerate(self.model.entries):
                        if entry.name == name:
                            index = self.proxy.mapFromSource(self.model.index(row, 0))
                            if index.isValid():
                                selection = self.table.selectionModel()
                                selection.setCurrentIndex(index, QItemSelectionModel.NoUpdate)
                                selection.select(index, QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
                                self.table.scrollTo(index)
                                if os.name == 'nt':
                                    def reveal_return_row(index=index):
                                        if (not self.main.closing and self.main.active is self
                                                and generation == self.generation and self.table.currentIndex() == index):
                                            self.table.reveal_row(index, QAbstractItemView.PositionAtTop)
                                    QTimer.singleShot(0, self.table, reveal_return_row)
                            break
                    self.return_selection = None
            message = str(error) if error else warning or (self.main.tr_key('empty') if not entries else '')
            if isinstance(error, CloudAuthenticationError):
                message = self.main.tr_key('online_authentication_error')
            if os.name == 'nt' and error and not profile and archive is None:
                code = getattr(error, 'winerror', None)
                german = self.main.language == 'de'
                if code == 1005:
                    message = ('Windows erkennt das Dateisystem dieses Laufwerks nicht.' if german else
                               'Windows does not recognize this drive’s file system.')
                    self.message.setToolTip(str(error))
                elif code in (21, 1112, 1117, 1167):
                    message = ('Laufwerk nicht lesbar. Prüfe die Verbindung und lade erneut.' if german else
                               'Cannot read the drive. Check its connection, then retry.')
                    self.message.setToolTip(str(error))
                elif not self.remote:
                    if isinstance(error, NotADirectoryError) or code == 267:
                        message = ('Dieser Pfad führt zu keinem Ordner.' if german else
                                   'This path does not point to a folder.')
                    elif isinstance(error, FileNotFoundError) or code in (2, 3):
                        message = ('Ordner nicht gefunden. Prüfe den Pfad.' if german else
                                   'Folder not found. Check the path.')
            retry_status = ''
            self.selection_changed()
            if profile and retryable and self.cloud_retry_count < 3 and not cancel.is_set():
                self.cloud_retry_count += 1
                retry_at = getattr(entries, 'retry_at', None)
                delay = self.cloud_retry_count * 10 if retry_at is None else max(0, retry_at - time.monotonic())
                retry_status = f' · Erneuter Versuch in {ceil(delay)} s / Retrying'

                def retry():
                    if generation == self.generation and not cancel.is_set() and not self.main.closing:
                        self.refresh(automatic=True)

                if retry_at is None:
                    QTimer.singleShot(delay * 1000, self, retry)
                else:
                    # A coarse Qt timer can fire before the provider allows a new request.
                    retry_timer = QTimer(self)
                    retry_timer.setSingleShot(True)
                    retry_timer.setTimerType(Qt.PreciseTimer)
                    retry_timer.timeout.connect(retry)
                    retry_timer.timeout.connect(retry_timer.deleteLater)
                    retry_timer.start(ceil(delay * 1000))
            self.show_listing_message(message + retry_status)
            expires_at = getattr(entries, 'expires_at', None)
            if expires_at is not None:
                self.cloud_fallback_message = self.message.text()
                expired = ('Gespeicherte Dateiliste abgelaufen.' if self.main.language == 'de'
                           else 'Cached listing expired.')
                self.cloud_fallback_expired_message = expired + retry_status
                remaining = expires_at - time.monotonic()
                if remaining <= 0:
                    self.expire_cloud_fallback()
                else:
                    self.cloud_fallback_timer.start(int(remaining * 1000) + 1)
            if tree_request_action and not error and not warning and not self.main.closing:
                path, command = tree_request_action
                if self.main.active is not self or generation != self.generation or self.main.busy:
                    return
                matches = [i for i, e in enumerate(self.model.entries)
                           if e.directory and str(e.path) == str(path)]
                if len(matches) == 1:
                    index = self.proxy.mapFromSource(self.model.index(matches[0], 0))
                    if index.isValid():
                        self.table.selectionModel().setCurrentIndex(
                            index, QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
                        self.table.setFocus()
                        self.table.scrollTo(index)
                        action = self.main.permanent_action if command == 'permanent' else self.main.actions[command]
                        if action.isEnabled() and [str(e.path) for e in self.selected()] == [str(path)]:
                            action.trigger()
                            return
                self.main.status.setText('Ordner nicht verfügbar.' if self.main.language == 'de'
                                         else 'Folder unavailable.')
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def entry_at(self, index):
        if not index.isValid():
            return None
        return self.model.entries[self.proxy.mapToSource(index).row()]

    def selected(self):
        return [self.entry_at(index) for index in self.table.selectionModel().selectedRows()]

    def selection_changed(self, *args):
        selected = self.selected()
        filtered = bool(self.filter.text())
        de = self.main.language == 'de'
        total, shown = self.model.rowCount(), self.proxy.rowCount()
        self.filter_hint.setVisible(filtered)
        self.clear_filter.setVisible(filtered)
        self.filter_hint.setText((f'{shown} von {total} Einträgen · Filter aktiv' if de else
                                  f'{shown} of {total} entries · Filter active') if shown else
                                 ('Keine Treffer für diesen Filter.' if de else 'No matches for this filter.'))
        summary = (f'{len(selected)} {self.main.tr_key("selected")}  ·  '
                   f'{shown} {self.main.tr_key("item" if shown == 1 else "items")}')
        if os.name == 'nt':
            tooltip = summary
            if selected:
                entries = selected
            elif shown != total:
                entries = [self.entry_at(self.proxy.index(row, 0)) for row in range(shown)]
            else:
                entries = self.model.entries
            sizes = [entry.size for entry in entries
                     if not (entry.directory or entry.link or entry.error) and entry.size >= 0
                     and not (len(entry.provider_version or ()) == 5
                              and str(entry.provider_version[4]).startswith('application/vnd.google-apps.'))]
            summary = f'{len(selected)}/{shown}'
            if sizes:
                size = human_size(sum(sizes))
                if len(sizes) != len(entries):
                    size = f'≥ {size}'
                tooltip += '\n' + self.main.tr_key('pane_file_size_summary').format(size=size)
                summary += f'  ·  {size}'
            self.selected_label.setToolTip(tooltip)
        self.selected_label.setText(summary)
        if self.main.active is self:
            self.main.update_context_actions()

    def open_entry(self, entry):
        if not entry:
            return
        self.main.activate(self)
        if entry.error:
            self.show_listing_message(entry.error)
            return
        if entry.member:
            if entry.directory:
                self.navigate(self.directory, self.archive, entry.member)
            else:
                self.main.open_entry(entry)
        elif entry.directory:
            self.navigate(entry.path)
        elif is_archive(entry.path):
            try:
                selected_archive = self.main.cloud_read_selection(entry)
            except SafetyError as error:
                self.show_listing_message(str(error))
                self.main.status.setText(str(error))
                return
            if selected_archive is None:
                self.navigate(entry.path.parent, entry.path)
            else:
                self.open_cloud_archive(entry.path, selected_archive)
        else:
            self.main.open_entry(entry)

    def read_archive(self, path, prefix, selection, cancel):
        if selection is None:
            return archive_listing(path, prefix)
        from .cloud_trash import verify_read_selection
        verify_read_selection(self.main, selection, cancel)
        rows = archive_listing(path, prefix)
        verify_read_selection(self.main, selection, cancel)
        return rows

    def open_cloud_archive(self, path, selection):
        self.opening_cloud_archive = True
        self.load_cancel.set()
        self.load_cancel = threading.Event()
        self.generation += 1
        generation = self.generation
        cancel = self.load_cancel
        self.show_listing_message(self.main.tr_key('loading'))
        self.loading_bar.show()
        self.stop_loading.show()
        task = Task(lambda: self.read_archive(path, '', selection, cancel))

        def done(rows, error):
            if generation != self.generation or cancel.is_set() or self.main.closing:
                return
            self.opening_cloud_archive = False
            self.loading_bar.hide()
            self.stop_loading.hide()
            if error:
                self.show_listing_message(str(error))
                self.main.status.setText(str(error))
                return
            self.cloud_archive_selections[path] = selection
            self.navigate(path.parent, path, archive_rows=rows)

        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def retranslate(self):
        if os.name == 'nt':
            self.tree_label.setText(self.main.tr_key('tree'))
            self.files_label.setText(self.main.tr_key('files'))
            label = 'Neuer Ordner-Tab (Strg+T)' if self.main.language == 'de' else 'New folder tab (Ctrl+T)'
            self.add_tab_button.setAccessibleName(label)
            self.add_tab_button.setToolTip(label)
        self.filter.setPlaceholderText(self.main.tr_key('filter'))
        de = self.main.language == 'de'
        self.filter.setAccessibleName('Dateien im aktuellen Ordner filtern' if de else 'Filter files in this folder')
        self.filter.setToolTip('Filtert nur diese Liste. Strg+F sucht auch in Unterordnern. Esc löscht den Filter.' if de else
                               'Filters this list only. Ctrl+F also searches subfolders. Esc clears the filter.')
        self.clear_filter.setText('Filter löschen' if de else 'Clear filter')
        self.model.headerDataChanged.emit(Qt.Horizontal, 0, 3)
        self.selection_changed()


TEXT_PREVIEW_LIMIT = 2 * 1024**2


class MainWindow(QMainWindow):
    operation_finished = Signal(object)

    def __init__(self, state_dir, left=None, right=None):
        super().__init__()
        self.work_area_connection = None
        self.state_dir = Path(state_dir)
        self.engine = FileEngine(self.state_dir)
        self.settings = QSettings(str(self.state_dir / 'settings.ini'), QSettings.IniFormat)
        self.location_preferences = load_preferences(self.settings.value('locations', '[]'))
        self.place_order = load_order(self.settings.value('place_order', '[]'))
        try:
            raw_profiles = self.settings.value('online_profiles', '[]')
            if os.name == 'nt':
                from .external_cloud import read_windows_profiles

                self.online_profiles, _ = read_windows_profiles(
                    raw_profiles, self.settings.value('online_profile_scope_version', 0))
            else:
                profiles = json.loads(raw_profiles)
                self.online_profiles = [row for row in profiles if isinstance(row, dict) and isinstance(row.get('id'), str) and row['id'].startswith('oc_') and row['id'][3:].isalnum() and isinstance(row.get('name'), str)] if isinstance(profiles, list) else []
        except (TypeError, ValueError):
            self.online_profiles = []
        self.external_cloud_profiles = []
        self.cloud_binding_dialog_open = False
        self.declined_cloud_bindings = {}
        from PySide6.QtCore import QLocale
        locale = os.environ.get('LANG', QLocale.system().name() if os.name == 'nt' else 'en')
        self.language = str(self.settings.value('language', 'de' if locale.startswith('de') else 'en'))
        self.dark = self.settings.value('dark', True, type=bool)
        self.hidden = self.settings.value('hidden', False, type=bool)
        self.busy = False
        self.operation_running = False
        self.operation_queue = []
        self.clipboard_revision = 0
        QApplication.clipboard().dataChanged.connect(self.clipboard_changed)
        self.smb_trash_preparations = set()
        self.active_transfer_id = None
        self.transfers_paused = False
        self.cancel_requested = False
        self.closing = False
        self.active = None
        self.panes = []
        self.tasks = set()
        self.pool = QThreadPool(self)
        self.pool.setMaxThreadCount(4)
        self.operation_pool = QThreadPool(self)
        self.operation_pool.setMaxThreadCount(1)
        self.thumbnails = ThumbnailCache(self)
        from .platform_support import PLATFORM_NAME
        self.setWindowTitle(f'OpenCommander · {PLATFORM_NAME} {__version__}')
        self.resize(1440, 880)
        icon = Path(__file__).resolve().parent / 'assets' / 'opencommander.png'
        self.setWindowIcon(QIcon(str(icon)))
        self.workspace = QWidget()
        layout = QVBoxLayout(self.workspace)
        layout.setContentsMargins(10, 8, 10, 6)
        layout.setSpacing(5)
        if os.name == 'nt':
            self.workspace.setObjectName('commanderWorkspace')
            workspace_scroll = QScrollArea()
            workspace_scroll.setWidgetResizable(True)
            workspace_scroll.setWidget(self.workspace)
            self.setCentralWidget(workspace_scroll)
        else:
            self.setCentralWidget(self.workspace)
        self.chrome = QFrame()
        self.chrome.setObjectName('commanderHeader')
        chrome_layout = QVBoxLayout(self.chrome)
        chrome_layout.setContentsMargins(8, 6, 8, 6)
        chrome_layout.setSpacing(4)
        layout.addWidget(self.chrome)
        self.header_layout = QBoxLayout(QBoxLayout.LeftToRight)
        branding = QHBoxLayout()
        preferences = QHBoxLayout()
        self.brand_label = QLabel('OpenCommander')
        self.brand_label.setObjectName('brand')
        branding.addWidget(self.brand_label)
        label = QLabel(PLATFORM_NAME.upper() + ' ' + __version__)
        label.setObjectName('badge')
        label.setMinimumWidth(1)
        self.version_badge = label
        branding.addWidget(label)
        branding.addStretch()
        self.mode_label = QLabel()
        self.mode_label.setMinimumWidth(1)
        preferences.addWidget(self.mode_label)
        self.mode = ModeToggle()
        preferences.addWidget(self.mode)
        self.theme_button = QCheckBox()
        self.theme_button.setChecked(self.dark)
        self.theme_button.clicked.connect(self.toggle_theme)
        self.theme_button.setObjectName("darkModeCheckbox")
        preferences.addWidget(self.theme_button)
        self.header_help_button = QPushButton()
        self.header_help_button.clicked.connect(self.help)
        self.location_settings_button = QPushButton()
        self.location_settings_button.clicked.connect(self.location_settings)
        self.transfer_button = QPushButton()
        self.transfer_button.clicked.connect(self.show_transfers)
        self.connections_button = QPushButton()
        self.connections_button.clicked.connect(self.connections)
        if os.name == 'nt':
            preferences.addWidget(self.header_help_button)
        preferences.addWidget(self.location_settings_button)
        for button in (self.transfer_button, self.connections_button):
            if os.name == 'nt':
                preferences.addWidget(button)
            else:
                button.hide()
        if os.name != 'nt':
            self.header_help_button.hide()
        settings_action = QAction(self)
        settings_action.setShortcut(QKeySequence('Ctrl+,'))
        settings_action.triggered.connect(self.location_settings)
        self.addAction(settings_action)
        self.header_layout.addLayout(branding, 1)
        self.header_layout.addLayout(preferences)
        chrome_layout.addLayout(self.header_layout)
        self.actions = {}
        callbacks = {
            'copy': (lambda: self.transfer(False), 'F5'), 'move': (lambda: self.transfer(True), 'F6'),
            'rename': (self.rename_selected, 'F2'), 'trash': (self.trash_selected, 'Delete'),
            'zip': (self.zip_selected, ''), 'extract': (self.extract_selected, ''),
            'undo': (self.undo, 'Ctrl+Z'), 'new_folder': (self.new_folder, 'Ctrl+Shift+N'),
            'new_file': (self.new_file, 'Ctrl+Alt+N'),
            'open_with': (self.open_with_selected, ''),
            'open': (self.open_selected, 'Ctrl+O'), 'preview': (self.preview_selected, 'Ctrl+Y'),
            'refresh': (self.refresh_all, 'Ctrl+R'), 'hidden': (self.toggle_hidden, 'Ctrl+H'),
            'folder': (self.choose_folder, 'Ctrl+Shift+O'), 'history': (self.toggle_history, ''),
            'search': (lambda: self.show_tools('search'), 'Ctrl+F'),
            'compare': (lambda: self.show_tools('compare'), 'Ctrl+Alt+C'),
            'multi_rename': (lambda: self.show_tools('rename'), 'Ctrl+Shift+M'),
            'help': (self.help, 'F1'), 'info': (self.info, 'Ctrl+I'),
        }
        self.toolbar = QToolBar()
        self.toolbar.setToolButtonStyle(Qt.ToolButtonTextOnly)
        for key, (callback, shortcut) in callbacks.items():
            action = QAction(self)
            if shortcut:
                action.setShortcut(QKeySequence(shortcut))
            action.triggered.connect(callback)
            self.actions[key] = action
            self.addAction(action)
        if os.name == 'nt':
            self.permanent_action = QAction(self)
            self.permanent_action.setShortcut(QKeySequence('Shift+Delete'))
            self.permanent_action.triggered.connect(lambda: self.trash_selected(permanent=True))
            self.addAction(self.permanent_action)
        self.actions['hidden'].setCheckable(True)
        self.actions['hidden'].setChecked(self.hidden)
        tools_button = QPushButton('Werkzeuge' if self.language == 'de' else 'Tools')
        tools_menu = QMenu(tools_button)
        if os.name == 'nt':
            self.draw_action = tools_menu.addAction('', lambda: self.show_tools('drawing'))
            self.draw_action.setShortcut('Ctrl+Alt+D')
            self.addAction(self.draw_action)
        tools_menu.addAction(self.actions['compare'])
        tools_menu.addAction(self.actions['multi_rename'])
        if os.name == 'nt':
            tools_menu.addSeparator()
            self.tool_transfers = tools_menu.addAction('', self.show_transfers)
            self.tool_connections = tools_menu.addAction('', self.connections)
            tools_menu.addAction(self.actions['help'])
        tools_button.setMenu(tools_menu)
        tools_button.setProperty('actionKind', 'tools')
        self.tools_button = tools_button
        toolbar_order = ('rename', 'new_folder', 'trash', 'zip', 'extract', 'preview', 'undo', 'history', 'search') if os.name == 'nt' else (
            'search', 'rename', 'new_folder', 'trash', 'zip', 'extract', 'preview', 'undo', 'history', 'help')
        if os.name != 'nt':
            self.toolbar.addWidget(tools_button)
        for key in toolbar_order:
            if key == 'new_folder':
                button = QPushButton('Neu' if self.language == 'de' else 'New')
                new_menu = QMenu(button)
                new_menu.addAction(self.actions['new_folder'])
                new_menu.addAction(self.actions['new_file'])
                button.setMenu(new_menu)
                button.setProperty('actionKind', 'new_folder')
                self.toolbar.addWidget(button)
                self.new_menu_button = button
                continue
            self.toolbar.addAction(self.actions[key])
            button = self.toolbar.widgetForAction(self.actions[key])
            button.setProperty('actionKind', key)
            button.setFocusPolicy(Qt.StrongFocus)
        if os.name == 'nt':
            self.toolbar.addWidget(tools_button)
        self.toolbar.addAction(self.actions['hidden'])
        self.toolbar.widgetForAction(self.actions['hidden']).setFocusPolicy(Qt.StrongFocus)
        # Keep custom toolbar widgets reachable without imposing their combined
        # minimum width on the main window.
        self.toolbar.setSizePolicy(QSizePolicy.Fixed, QSizePolicy.Fixed)
        self.toolbar_scroll = QScrollArea()
        self.toolbar_scroll.setObjectName('toolbarScroll')
        self.toolbar_scroll.setWidgetResizable(True)
        self.toolbar_scroll.setVerticalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.toolbar_scroll.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Fixed)
        self.toolbar_scroll.setWidget(self.toolbar)
        if os.name == 'nt':
            self.toolbar_scroll.horizontalScrollBar().rangeChanged.connect(
                lambda: self.reveal_focused_strip_item(self.toolbar_scroll))
        chrome_layout.addWidget(self.toolbar_scroll)
        self.places = QHBoxLayout()
        places_widget = QWidget()
        places_widget.setObjectName('places')
        places_widget.setLayout(self.places)
        places_scroll = QScrollArea()
        places_scroll.setWidgetResizable(True)
        places_scroll.setWidget(places_widget)
        places_scroll.setObjectName('locationsScroll')
        places_scroll.setVerticalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        if os.name == 'nt':
            places_scroll.horizontalScrollBar().rangeChanged.connect(
                lambda: self.reveal_focused_strip_item(places_scroll))
        scrollbar_height = places_scroll.horizontalScrollBar().sizeHint().height()
        places_scroll.setFixedHeight(49 + scrollbar_height)
        self.locations_strip = QFrame()
        self.locations_strip.setObjectName('locationsStrip')
        locations_layout = QHBoxLayout(self.locations_strip)
        locations_layout.setContentsMargins(8, 2, 5, 2)
        locations_layout.setSpacing(5)
        self.locations_label = QLabel()
        self.locations_label.setObjectName('locationsLabel')
        locations_layout.addWidget(self.locations_label)
        locations_layout.addWidget(places_scroll, 1)
        self.locations_label.setVisible(os.name == 'nt')
        layout.addWidget(self.locations_strip)
        self.integration_locations = []
        self.integration_revision = 0
        self.integration_scanning = False
        self.integration_scan_cancel = threading.Event()
        self.integration_timer = QTimer(self)
        self.integration_timer.timeout.connect(self.scan_integrations)
        self.integration_timer.start(5000)
        QTimer.singleShot(0, self.scan_integrations)
        split = QSplitter(Qt.Horizontal)
        if os.name == 'nt':
            split.setObjectName('commanderPanes')
            split.setHandleWidth(8)
        downloads = Path(QStandardPaths.writableLocation(QStandardPaths.DownloadLocation))
        from .platform_support import root_directory
        local_defaults = (root_directory(), downloads or Path.home())
        defaults = [left or self.settings.value('pane1', str(local_defaults[0])),
                    right or self.settings.value('pane2', str(local_defaults[1]))]
        from .external_cloud import profile_at_path
        if os.name == 'nt':
            from .windows_mounts import register_mounts_for_paths
            register_mounts_for_paths(defaults)
        online_profiles = {}
        for index, path in enumerate(defaults, 1):
            path = Path(path)
            # The provider registry is not populated at startup. Avoid asking
            # QFileSystemModel or QImageReader to probe a restored WinFsp path.
            online = profile_at_path(self, path) if os.name == 'nt' else None
            pane = Pane(self, index, path, online_restore=online)
            self.panes.append(pane)
            split.addWidget(pane)
            if online:
                profile, _ = online
                online_profiles[profile['id']] = profile
        for profile in online_profiles.values():
            QTimer.singleShot(0, lambda profile=profile: self.retry_online_restore(profile))
        split.setSizes([700, 700])
        self.content_splitter = QSplitter(Qt.Vertical)
        self.content_splitter.setObjectName('fileTransferSplitter')
        self.content_splitter.setHandleWidth(8)
        self.content_splitter.setChildrenCollapsible(False)
        file_scroll = QScrollArea()
        file_scroll.setWidgetResizable(True)
        file_scroll.setWidget(split)
        if os.name == 'nt':
            # Leave enough room to scroll a complete file row into view when the
            # transfer pane and the docked history are open in a short window.
            row_height = self.panes[0].table.verticalHeader().defaultSectionSize()
            file_scroll.setMinimumHeight(row_height + row_height // 2)
        self.content_splitter.addWidget(file_scroll)
        self.transfer_area = QWidget()
        transfer_layout = QVBoxLayout(self.transfer_area)
        transfer_layout.setContentsMargins(0, 0, 0, 0)
        self.content_splitter.addWidget(self.transfer_area)
        self.content_splitter.setStretchFactor(0, 1)
        self.content_splitter.setStretchFactor(1, 0)
        self.content_splitter.splitterMoved.connect(self.save_transfer_panel_height)
        self.transfer_area.hide()
        layout.addWidget(self.content_splitter, 1)
        self.status = QLabel()
        self.status_online_id = None
        self.status.setObjectName('muted')
        self.status.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Fixed)
        self.status.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.transfer_details = QLabel()
        self.transfer_details.setObjectName('transferDetails')
        self.transfer_details.setWordWrap(True)
        self.transfer_details.setTextFormat(Qt.PlainText)
        self.transfer_details.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.transfer_details.hide()
        transfer_layout.addWidget(self.transfer_details)
        self.progress = QProgressBar()
        self.progress.setFixedWidth(160)
        self.progress.hide()
        self.cancel_button = QPushButton()
        self.cancel_button.clicked.connect(self.cancel_operations)
        self.cancel_button.hide()
        footer = QHBoxLayout()
        footer.addWidget(self.status, 1)
        self.queue_label = QLabel()
        self.queue_label.setObjectName("operationQueue")
        footer.addWidget(self.queue_label)
        self.pause_button = QPushButton()
        self.pause_button.clicked.connect(self.pause_transfers)
        self.pause_button.hide()
        footer.addWidget(self.pause_button)
        self.resume_button = QPushButton()
        self.resume_button.clicked.connect(self.resume_saved_transfers)
        self.resume_button.hide()
        footer.addWidget(self.resume_button)
        self.transfer_retry_button = QPushButton()
        self.transfer_retry_button.clicked.connect(self.retry_transfer_storage)
        self.transfer_retry_button.hide()
        footer.addWidget(self.transfer_retry_button)
        footer.addWidget(self.progress)
        footer.addWidget(self.cancel_button)
        layout.addLayout(footer)
        from .transfers_ui import TransferOverview
        self.transfers = TransferOverview(self)
        transfer_layout.insertWidget(0, self.transfers)
        self.history_dock = HistoryDock(self) if os.name == 'nt' else QDockWidget(self)
        self.history_dock.setObjectName('HistoryDock')
        self.history_list = QListWidget()
        self.history_cards = {}
        self.history_operations = {}
        self.history_list.viewport().installEventFilter(self)
        self.history_list.setHorizontalScrollMode(QAbstractItemView.ScrollPerPixel)
        self.history_list.setVerticalScrollMode(QAbstractItemView.ScrollPerPixel)
        self.history_list.itemActivated.connect(self.open_history_item_details)
        self.history_list.setSpacing(8)
        self.history_list.setFlow(QListWidget.LeftToRight)
        self.history_list.setWrapping(False)
        self.history_list.horizontalScrollBar().valueChanged.connect(self.load_history_previews)
        self.history_dock.setMinimumWidth(380)
        self.history_dock.setMinimumHeight(120)
        self.history_list.verticalScrollBar().valueChanged.connect(self.load_history_previews)
        self.history_dock.visibilityChanged.connect(self.history_visibility_changed)
        history_content = QWidget(self.history_dock)
        history_layout = QVBoxLayout(history_content)
        history_layout.setContentsMargins(0, 0, 0, 0)
        self.history_reattach_button = QPushButton(history_content)
        self.history_reattach_button.clicked.connect(lambda: self.history_dock.setFloating(False))
        self.history_reattach_button.hide()
        self.history_dock.topLevelChanged.connect(self.history_reattach_button.setVisible)
        history_layout.addWidget(self.history_reattach_button)
        history_layout.addWidget(self.history_list)
        # The same window shortcut also applies when the dock is its own window.
        history_content.addAction(self.actions['undo'])
        self.history_dock.setWidget(history_content)
        self.addDockWidget(Qt.BottomDockWidgetArea, self.history_dock)
        self.history_dock.hide()
        # Clipboard shortcuts belong to file lists. Text edits retain their normal shortcuts.
        for pane in self.panes:
            if os.name == 'nt':
                pane.table.clipboard_menu_actions = {}
            for label, sequence, callback in [('copy', 'Ctrl+C', lambda: self.copy_clipboard(False)),
                ('cut', 'Ctrl+X', lambda: self.copy_clipboard(True)), (None, 'Ctrl+V', self.paste_clipboard),
                (None, 'Ctrl+A', pane.table.selectAll)]:
                action = QAction(pane.table)
                action.setShortcut(QKeySequence(sequence))
                action.setShortcutContext(Qt.WidgetShortcut)
                action.triggered.connect(callback)
                pane.table.addAction(action)
                if os.name == 'nt' and label:
                    pane.table.clipboard_menu_actions[label] = action
        for sequence, callback in [('Ctrl+L', self.focus_path), ('Alt+Up', lambda: self.active.up()),
             ('Alt+Left', lambda: self.active.travel(-1)), ('Alt+Right', lambda: self.active.travel(1))]:
            action = QAction(self)
            action.setShortcut(QKeySequence(sequence))
            action.triggered.connect(callback)
            self.addAction(action)
        if os.name == 'nt':
            for sequence, callback in [('Ctrl+T', lambda: self.active.new_tab()),
                                       ('Ctrl+W', lambda: self.active.close_tab()),
                                       ('Ctrl+Shift+T', self.show_transfers)]:
                action = QAction(self)
                action.setShortcut(QKeySequence(sequence))
                action.triggered.connect(callback)
                self.addAction(action)
        self.retranslate()
        self.apply_theme()
        self.activate(self.panes[0])
        self.status.setText(self.tr_key('ready'))
        saved_geometry = self.settings.value('geometry')
        if saved_geometry is not None:
            self.restoreGeometry(saved_geometry)
        if os.name == 'nt':
            history_state = self.settings.value('history_dock_state')
            if history_state is not None:
                self.restoreState(history_state)
        self.reload_history()
        self.history_dock.setVisible(self.settings.value('history_visible', False, type=bool))
        startup_errors = []
        if self.engine.load_error:
            label = 'Verlauf konnte nicht gelesen werden' if self.language == 'de' else 'History could not be read'
            startup_errors.append(f'{label} ({self.engine.load_error})')
        if self.engine.transfers.error:
            startup_errors.append(self.transfer_storage_message())
        if startup_errors:
            startup_errors.append('Bei anhaltendem Fehler betroffene Daten aus einer intakten Sicherung wiederherstellen.'
                                  if self.language == 'de' else 'If the error persists, restore the affected data from a valid backup.')
            self.status.setText('\n'.join(startup_errors))
        if not self.engine.transfers.error:
            QTimer.singleShot(0, lambda: self.resume_saved_transfers(automatic=True))
        if os.name == 'nt' and not self.engine.load_error and self.engine.pending_provider_trash:
            pending = tuple(self.engine.pending_provider_trash)
            QTimer.singleShot(0, lambda: self.reconcile_drive_trash(pending))

    def reconcile_drive_trash(self, pending):
        if self.closing:
            return
        from .cloud_trash import reconcile_saved_drive_trash
        engine = self.engine.fork()
        def finished(count):
            if count:
                self.reload_history()
                self.cloud_listings.invalidate()
                self.refresh_all()
        self.run_readonly(lambda: reconcile_saved_drive_trash(self, engine, pending), finished)

    def tr_key(self, key):
        return text(self.language, key)

    def showEvent(self, event):
        super().showEvent(event)
        if os.name == 'nt' and self.work_area_connection is None:
            self.windowHandle().screenChanged.connect(self.watch_work_area)
            self.watch_work_area(self.screen())
        else:
            self.fit_window_to_screen()

    def watch_work_area(self, screen):
        if self.work_area_connection is not None:
            QObject.disconnect(self.work_area_connection)
            self.work_area_connection = None
        if screen is not None:
            self.work_area_connection = screen.availableGeometryChanged.connect(self.work_area_changed)
            self.work_area_changed()

    def work_area_changed(self):
        self.fit_window_to_screen()
        # Windows applies the new layout's native minimum size on the event loop.
        QTimer.singleShot(0, self, self.fit_window_to_screen)

    def fit_window_to_screen(self):
        if not self.isVisible() or self.isMinimized():
            return
        self.update_header_layout(min(self.width(), self.screen().availableGeometry().width()))
        self.workspace.layout().activate()
        self.layout().activate()
        fit_to_work_area(self)

    def resizeEvent(self, event):
        super().resizeEvent(event)
        if hasattr(self, 'location_settings_button'):
            self.update_header_layout(event.size().width())

    def update_header_layout(self, width):
        compact = width < (1040 if os.name == 'nt' else 900)
        short = compact and self.screen().availableGeometry().height() < 420
        self.header_layout.setDirection(QBoxLayout.TopToBottom if compact and not short else QBoxLayout.LeftToRight)
        self.brand_label.setVisible(not short)
        self.version_badge.setVisible(not compact)
        self.mode_label.setVisible(not compact)
        if short:
            label = 'Einstellungen' if self.language == 'de' else 'Settings'
        else:
            label = self.location_settings_button.accessibleName()
        self.location_settings_button.setText(label)
        if os.name == 'nt':
            for control in (self.header_help_button, self.transfer_button, self.connections_button):
                control.setVisible(not short)
                control.setMaximumWidth(110 if compact else 167)
        needs_scroll = self.toolbar.sizeHint().width() > width - 36
        bar = self.toolbar_scroll.horizontalScrollBar()
        self.toolbar_scroll.setFixedHeight(self.toolbar.sizeHint().height() + (bar.sizeHint().height() if needs_scroll else 0))

    def reveal_focused_strip_item(self, scroll):
        focused = self.focusWidget()
        if focused is not None and scroll.widget().isAncestorOf(focused):
            scroll.ensureWidgetVisible(focused, 0, 0)

    def show_transfers(self):
        self.transfers.toggle.setChecked(True)
        if os.name == 'nt':
            self.transfers.focus_first_card()
        else:
            self.transfers.toggle.setFocus(Qt.ShortcutFocusReason)

    def activate(self, pane):
        self.active = pane
        for p in self.panes:
            accent = ('#6caaff' if p.number == 1 else '#60c69d') if self.dark else ('#1e66c1' if p.number == 1 else '#1f8a5b')
            active = '  •  ' + self.tr_key('active') if p == pane else ''
            from .external_cloud import profile_at_path
            location = profile_at_path(self, p.directory)
            device = next((row for row in self.integration_locations if row.get('path') and
                           (p.directory == Path(row['path']) or Path(row['path']) in p.directory.parents)), None)
            name = location[0]['name'] if location else device['name'] if device else ''
            if os.name == 'nt' and not location:
                from .provider_mounts import mount_namespace_path, mounted_provider_roots, rclone_mount
                mount = rclone_mount(p.directory)
                if mount and mount[0] in mounted_provider_roots():
                    root = mount[0]
                    device = next((row for row in self.integration_locations if row.get('path')
                                   and mount_namespace_path(row['path']) == root), None)
                    name = device['name'] if device else root.name or root.drive
            place = '  ·  ' + name if name else ''
            p.title.setText(self.tr_key('left' if p.number == 1 else 'right') + place + active)
            p.title.setToolTip(p.title.text())
            p.title.setStyleSheet(f'color: {accent}; font-weight: 700; letter-spacing: 1px;')
            if p.remote and hasattr(p, 'tab_sessions'):
                p.update_active_tab_title(location)
                if location and p.remote_tree is not None:
                    p.remote_tree.update_display_name(location[0])
        self.update_context_actions()

    def update_context_actions(self):
        if not self.active or not hasattr(self.active, 'table'):
            return
        selected = self.active.selected()
        archive = bool(self.active.archive) or (len(selected) == 1 and not selected[0].directory
                   and is_archive(selected[0].path))
        self.actions['extract'].setVisible(archive)
        self.actions['extract'].setEnabled(archive and not self.closing)

    def start_background(self, task, *, pool=None):
        self.tasks.add(task)
        # The sender must not retain the task through its own result callback.
        task_ref = ref(task)
        task.signals.result.connect(lambda *_: self.tasks.discard(task_ref()))
        (self.pool if pool is None else pool).start(task)

    def cancel_operations(self):
        if not self.closing:
            for pending in self.smb_trash_preparations:
                pending.set()
            self.transfers.cancel_all()

    def save_transfer_panel_height(self, *_):
        if self.transfer_area.isVisible() and self.transfers.toggle.isChecked():
            self.settings.setValue('transfer_panel_height', self.content_splitter.sizes()[1])

    def resize_transfer_panel(self, expanded=True):
        if not hasattr(self, 'transfers') or self.transfer_area.isHidden():
            return
        header = self.transfers.toggle.sizeHint().height() + 8
        if expanded:
            filter_height = self.transfers.status_filter.sizeHint().height() + self.transfers.body.layout().spacing()
            default = min(220, header + filter_height +
                          sum(card.sizeHint().height() + 3 for card in list(self.transfers.cards.values())[:3]))
            height = self.settings.value('transfer_panel_height', max(header + 40, default), type=int)
        else:
            height = header
        total = self.content_splitter.height()
        file_height = 100
        if os.name == 'nt' and not self.settings.contains('transfer_panel_height'):
            file_height = self.content_splitter.widget(0).widget().minimumSizeHint().height()
        height = max(header, min(height, total // 2, total - file_height))
        self.content_splitter.setSizes([total - height, height])

    def pause_transfers(self):
        if not self.closing:
            self.transfers.pause_all()

    def run_copy_job(self, identifier, engine=None):
        engine = engine or self.engine
        job = engine.transfers.get(identifier)
        if job is None:
            return
        if 'completion_receipt' in job:
            from .resumable_copy import finalize_saved_cloud_receipt

            engine.check_cancel()
            return finalize_saved_cloud_receipt(engine, job)
        try:
            engine.check_cancel()
            from .cloud_binding import require_profile_generation
            from .online_ui import mount_profile, mount_path
            from .resumable_copy import check_destination_identity
            from .transfer_store import mount_identity
            check_destination_identity(job)
            for required in job['profiles']:
                profile = next((dict(row) for row in self.online_profiles if row['id'] == required['id']), None)
                if profile is None or profile['kind'] != required['kind'] or profile.get('remote_directory', '') != required['remote_directory']:
                    raise SafetyError('Gespeicherte Online-Verbindung wurde geändert / Saved connection changed')
                root = mount_path(self.state_dir, profile['id'])
                if str(root) != required['root']:
                    raise SafetyError('Online-Mountpfad geändert / Cloud mount path changed')
                require_profile_generation(self, profile, required, for_transfer=True)
                mount_profile(self, profile, engine.cancel)
                for guard in job['guards']:
                    if guard.get('profile') == profile['id'] and guard['mount'] is None:
                        identity = mount_identity(guard['path'])
                        if identity is None or identity['root'] != str(root) or identity['filesystem'] != 'fuse.rclone':
                            raise SafetyError('Online-Laufwerk fehlt / Cloud mount missing')
                        guard['mount'] = identity
            from .icloud_transfer import prepare_copy as prepare_icloud_copy

            engine.icloud_source_validator = prepare_icloud_copy(self, job, engine.cancel) if os.name == 'nt' else None
            dropbox_folders = {}
            if dropbox_sources := job.get('dropbox_source_selections'):
                from .cloud_trash import dropbox_folder_fingerprint, selection_from_record, verify_read_selection

                saved = job.get('dropbox_folder_fingerprints', {})
                roots = job['roots']
                pending = job['sources'] if roots is None else (
                    row['source'] for row in roots if row['status'] in ('pending', 'copying', 'publishing'))
                for path in pending:
                    if path not in dropbox_sources:
                        continue
                    selection = selection_from_record(dropbox_sources[path])
                    if not job.get('move') and selection.version[1] is True:
                        fingerprint = dropbox_folder_fingerprint(self, selection, engine.cancel)
                        if saved.get(path, fingerprint) != fingerprint:
                            raise SafetyError('Dropbox-Quellordner geändert / Dropbox source folder changed')
                        saved[path] = fingerprint
                        dropbox_folders[path] = (selection, fingerprint)
                    else:
                        verify_read_selection(self, selection, engine.cancel)
                if dropbox_folders:
                    job['dropbox_folder_fingerprints'] = saved
            engine.drive_copy_validator = None
            engine.drive_destination_inventory = None
            if os.name == 'nt' and not job.get('move'):
                drive_target = next((required for required in job['profiles']
                                     if required['kind'] == 'drive'
                                     and Path(job['directory']).is_relative_to(Path(required['root']))), None)
                if drive_target is not None:
                    from .cloud_trash import drive_copy_inventory
                    from .external_cloud import profile_at_path

                    def verify_drive_destination(path):
                        matched = profile_at_path(self, path, {'drive'})
                        if matched and matched[0]['id'] == drive_target['id']:
                            require_profile_generation(self, matched[0], drive_target, for_transfer=True)
                            inventory = drive_copy_inventory(self, path, engine.cancel)
                            if inventory is not None:
                                return inventory
                        raise SafetyError('Google-Drive-Ziel konnte nicht bestätigt werden / Could not verify Google Drive destination')

                    engine.drive_destination_inventory = verify_drive_destination
            if job.get('drive_rename'):
                from .cloud_trash import rename_native_drive, replace_drive_folder, selection_from_record
                from .resumable_copy import destination_mount_matches
                selection = selection_from_record(job['drive_rename'])
                if (not destination_mount_matches(job) or job['sources'] != [str(selection.path)]
                        or not job.get('move') or job['conflict'] not in ('keep', 'replace')
                        or job['conflict'] == 'replace' and not selection.version[1]):
                    raise SafetyError('Gespeicherter Google-Auftrag wurde geändert / Saved Google transfer changed')
                directory = Path(job['directory'])
                if selection.version[1] and directory.is_relative_to(selection.path):
                    raise SafetyError('Ein Ordner kann nicht in sich selbst verschoben werden. / A folder cannot be moved into itself.')
                same_directory = selection.path.parent == directory
                if not job.get('drive_rename_target'):
                    if same_directory:
                        engine.transfers.delete(identifier)
                        return
                    job['drive_rename_target'] = str(directory / selection.name if job['conflict'] == 'replace'
                                                     else unique_path(directory, selection.name))
                destination = Path(job['drive_rename_target'])
                if destination.parent != directory:
                    raise SafetyError('Gespeichertes Google-Ziel wurde geändert / Saved Google target changed')
                job['operation'] = identifier
                engine.transfers.save(job)
                if job['conflict'] == 'replace':
                    operation = replace_drive_folder(engine, self, job, selection, destination)
                else:
                    operation = rename_native_drive(engine, self, selection, destination,
                                                    label='rename' if same_directory else 'move', job_id=identifier)
                engine.transfers.delete(identifier)
                return operation
            if job.get('drive_export'):
                from .cloud_trash import prepare_drive_export, prepare_drive_export_move
                engine.drive_copy_validator = prepare_drive_export(self, engine, job)
                if job['drive_export'].get('native_move'):
                    verify_source = prepare_drive_export_move(self, engine, job)
                    verify_payload = engine.drive_copy_validator
                    if verify_payload is not None:
                        def verify_move(source, payload):
                            verify_payload(source, payload)
                            verify_source()
                        engine.drive_copy_validator = verify_move
                    engine.drive_export_main = self
            elif os.name == 'nt' and any(row['kind'] == 'drive' for row in job['profiles']):
                from .cloud_trash import drive_copy_inventory, verify_drive_copy_payload
                from .provider_mounts import mount_namespace_path
                saved = job.get('drive_copy_fingerprints', {})
                selections = job.get('drive_copy_selections', {})
                roots = job['roots']
                states = {'pending', 'copying', 'publishing'}
                if job.get('move'):
                    states.add('published')  # A published export cannot authorize removal of a native original.
                pending = job['sources'] if roots is None else (
                    root['source'] for root in roots if root['status'] in states)
                snapshots = {}
                for source in pending:
                    path = mount_namespace_path(source)
                    version = selections.get(str(path))
                    proof = drive_copy_inventory(self, path, engine.cancel, selected_version=version)
                    if proof is None:
                        if str(path) in saved:
                            raise SafetyError('Google-Drive-Quelle geändert / Google Drive source changed')
                        continue
                    fingerprint, inventory = proof
                    if saved.get(str(path), fingerprint) != fingerprint:
                        raise SafetyError('Google-Drive-Quelle geändert / Google Drive source changed')
                    saved[str(path)] = fingerprint
                    snapshots[path] = inventory
                job['drive_copy_fingerprints'] = saved

                def verify_drive_copy(source, payload):
                    path = mount_namespace_path(source)
                    if path not in snapshots:
                        return
                    verify_drive_copy_payload(payload, snapshots[path], engine.check_cancel)
                    latest = drive_copy_inventory(self, path, engine.cancel, selected_version=selections.get(str(path)))
                    if latest is None or latest[0] != saved[str(path)]:
                        raise SafetyError('Google-Drive-Quelle geändert / Google Drive source changed')

                engine.drive_copy_validator = verify_drive_copy
            if dropbox_folders:
                verify_existing = engine.drive_copy_validator

                def verify_copy_sources(source, payload):
                    if verify_existing is not None:
                        verify_existing(source, payload)
                    if bound := dropbox_folders.get(str(source)):
                        selection, saved_fingerprint = bound
                        if dropbox_folder_fingerprint(self, selection, engine.cancel) != saved_fingerprint:
                            raise SafetyError('Dropbox-Quellordner geändert / Dropbox source folder changed')

                engine.drive_copy_validator = verify_copy_sources
            engine.transfers.save(job)
        except Exception as error:
            from .resumable_copy import pause_for_missing_smb_destination

            if engine.cancel.is_set():
                if engine.pause.is_set():
                    if not pause_for_missing_smb_destination(job, error):
                        job.pop('waiting_for_smb_destination', None)
                        job.update(status='paused', error=None, manual_pause=engine.manual_pause)
                    engine.transfers.save(job)
                else:
                    from .resumable_copy import discard
                    discard(engine, identifier)
                raise Cancelled('Cancelled') from error
            message = str(error)
            previous = job.get('error')
            failures = list(job.get('errors', []))
            if previous and previous != message:
                job['last_error'] = previous
                if not failures or failures[-1]['message'] != previous:
                    failures.append(dict(time=None, message=previous))
            if not failures or failures[-1]['message'] != message:
                failures.append(dict(time=time.time(), message=message))
            if not pause_for_missing_smb_destination(job, error):
                job.pop('waiting_for_smb_destination', None)
                job.update(status='blocked', error=message)
            job['errors'] = failures[-20:]
            engine.transfers.save(job)
            raise
        directory = Path(job['directory'])
        return engine.transfer(tuple(Path(p) for p in job['sources']), directory, job.get('move', False), job['conflict'], identifier)

    def resume_saved_transfers(self, automatic=False):
        self.transfers.restore(automatic)
        if automatic and os.name == 'nt' and not (self.closing or self.engine.transfers.error or self.engine.load_error):
            queued = {getattr(callback, 'smb_trash_id', None) for callback, _, _ in self.operation_queue}
            for request in self.engine.transfers.waiting_smb_trash():
                if request['id'] not in queued:
                    self.run_trash([item['path'] for item in request['targets']], waiting_smb=request)

    def update_queue_label(self):
        self.transfers.render()

    def transfer_storage_message(self):
        if self.transfers.storage_blocked:
            return ('Nicht genug Speicherplatz im Profil. Speicher freigeben und Speichern erneut versuchen.'
                    if self.language == 'de' else
                    'The profile is out of space. Free space and retry saving.')
        if self.language == 'de':
            return ('Kopierwarteschlange konnte nicht gelesen werden.\n'
                    'Prüfe den freien Speicherplatz, den Zugriff auf das Profil und die Übertragungen vor dem nächsten Versuch.')
        return ('Transfer queue could not be read.\n'
                'Check free disk space, profile access and your transfers before retrying.')

    def retry_transfer_storage(self):
        if self.closing or not self.transfer_retry_button.isEnabled():
            return
        waiting = set(self.transfers.storage_blocked)
        if waiting:
            from sqlite3 import Error as SQLiteError

            self.transfer_retry_button.setEnabled(False)

            def retry():
                try:
                    return self.engine.transfers.pause_after_storage_failure(waiting)
                except (OSError, SQLiteError, RuntimeError):
                    return None

            def saved(jobs):
                self.transfer_retry_button.setEnabled(True)
                if jobs is None:
                    self.status.setText(self.transfer_storage_message())
                    return
                self.transfers.storage_blocked.difference_update(waiting)
                ready = []
                for job in jobs:
                    card = self.transfers.add(job)
                    card.job = job
                    card.state, card.error = 'paused', ''
                    if 'completion_receipt' in job:
                        ready.append(job['id'])
                self.status.setText('Gespeichert. Zum Weiterarbeiten Fortsetzen wählen.' if self.language == 'de'
                                    else 'Saved. Choose Resume to continue.')
                for identifier in ready:
                    self.transfers.submit(identifier)
                self.transfers.render()

            self.run_readonly(retry, saved)
            return
        if not self.engine.transfers.error:
            return
        self.transfer_retry_button.setEnabled(False)

        def finished(error):
            self.transfer_retry_button.setEnabled(True)
            if error:
                self.status.setText(self.transfer_storage_message())
            else:
                self.status.setText('Kopierwarteschlange wieder verfügbar' if self.language == 'de' else
                                    'Transfer queue available again')
                self.resume_saved_transfers(automatic=True)
                if self.transfers.storage_blocked:
                    self.retry_transfer_storage()
            self.transfers.render()

        self.run_readonly(self.engine.transfers.reopen, finished)

    def run_readonly(self, callback, after):
        task = Task(callback)
        def done(value, error):
            if error:
                self.status.setText(str(error))
            elif not self.closing:
                after(value)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task)

    def run_operation(self, callback, after=None, transfer_id=None):
        if self.closing:
            return
        if transfer_id:
            self.transfers.submit(transfer_id, after)
            return
        reserved_action = hasattr(callback, 'reserved')
        allowed = self.transfers.can_run_file_action(callback) if reserved_action else not self.busy
        if (self.busy and not self.operation_running) or not allowed:
            if self.operation_running or (reserved_action and not self.busy) or getattr(callback, 'smb_trash_id', None):
                self.operation_queue.append((callback, after, None))
                self.update_queue_label()
                self.status.setText(getattr(callback, 'label', 'Dateivorgang / File operation') + ' · Wartet auf laufenden Vorgang / Waiting for current operation')
            return
        engine = getattr(callback, 'engine', self.engine)
        self.transfers.generic_engine = engine
        self.busy = self.operation_running = True
        self.transfers.generic_running = True
        if hasattr(callback, 'transfer_predecessors'):
            self.transfers.parallel_file_action = callback
        for card in self.history_cards.values():
            if card:
                card.undo_button.setEnabled(False)
        engine.cancel.clear()
        engine.pause.clear()
        self.status.setText(self.tr_key('working'))
        self.progress.setRange(0, 0)
        self.progress.show()
        self.cancel_button.show()
        self.actions['undo'].setEnabled(False)
        self.update_queue_label()
        task = Task(callback)
        signals = task.signals
        started = time.monotonic()
        latest = [None]
        timer = QTimer(self)
        timer.setInterval(250)
        def show_metrics():
            value = latest[0]
            if value is None:
                return
            elapsed = time.monotonic() - started
            total, count = value['bytes_total'], value['bytes_done']
            phase = value['phase']
            percent = 100 if phase == 'complete' else min(99, int(count * 100 / total)) if total else min(99, int(value['files_done'] * 100 / value['files_total'])) if value['files_total'] else 0
            phases = {'planning': ('Dateien und Größe ermitteln', 'Counting files and size'),
                      'copying': ('Kopieren', 'Copying'), 'moving': ('Verschieben', 'Moving'),
                      'flushing': ('Schreiben abschließen', 'Finishing writes'),
                      'uploading': ('Schreiben abschließen / Upload', 'Finishing writes / upload'),
                      'verifying': ('Prüfen und abschließen', 'Verifying and finalizing'),
                      'publishing': ('Zielordner übernehmen', 'Publishing destination'),
                      'resuming': ('Gespeicherten Stand prüfen · kein erneutes Kopieren', 'Checking saved progress · not copying again'),
                      'checking_partial': ('Angefangene Datei prüfen', 'Checking partial file'),
                      'cleanup': ('Quelle bereinigen', 'Cleaning up source'),
                      'paused': ('Pausiert – gespeichert', 'Paused – saved'),
                      'cancelled': ('Abgebrochen', 'Cancelled'), 'complete': ('Abgeschlossen', 'Completed')}
            label = phases[phase][0 if self.language == 'de' else 1]
            clock = human_duration(elapsed, self.language)
            if phase == 'planning':
                self.progress.setRange(0, 0)
                details = f'{label} · {clock} · {value["name"]}'
            else:
                self.progress.setRange(0, 100)
                self.progress.setValue(percent)
                rate = max(0, count - value.get('bytes_resumed', 0)) / max(elapsed, 0.001)
                remaining = (total - count) / rate if rate and total > count else None
                eta = (' · Rest ca. ' if self.language == 'de' else ' · Remaining ~') + human_duration(remaining, self.language) if remaining is not None else ''
                files = 'Dateien' if self.language == 'de' else 'files'
                duration = 'Zeit' if self.language == 'de' else 'Time'
                details = (f'{label} · {percent}% · {human_size(count)} / {human_size(total)} · '
                           f'{value["files_done"]} / {value["files_total"]} {files} · {duration} {clock} · {human_size(rate)}/s{eta}\n'
                           f'{value["name"]}')
            self.transfer_details.setText(details)
            self.transfer_details.show()
            if self.transfer_area.isHidden():
                self.transfer_area.show()
                self.resize_transfer_panel(True)
        def report_metrics(value):
            latest[0] = value  # Coalesce immutable snapshots without queued GUI signals.
        self.transfer_details.hide()
        engine.metrics_report = report_metrics
        timer.timeout.connect(show_metrics)
        timer.start()
        last_progress = [0.0]
        def progress(count, name):
            now = time.monotonic()
            if now - last_progress[0] >= 0.1:
                last_progress[0] = now
                signals.progress.emit(count // 1024, name)
        engine.progress = progress
        def show_progress(kib, name):
            if not engine.cancel.is_set():
                self.status.setText(f'{self.tr_key("working")}  {human_size(kib * 1024)}  ·  {name}')
        signals.progress.connect(show_progress, Qt.QueuedConnection)
        def done(value, error):
            self.busy = False
            self.operation_running = False
            self.active_transfer_id = None
            from .platform_support import write_protection_message
            error_text = str(error) if error else ''
            protection = write_protection_message(error_text, german=self.language == 'de')
            if protection:
                error_text = protection + '.'
            if isinstance(error, UndoConflict):
                from .history_ui import describe_undo_conflict
                error_text = describe_undo_conflict(error.details, self.language == 'de')
            self.transfers.generic_running = False
            self.transfers.parallel_file_action = None
            self.transfers.sync_busy()
            timer.stop()
            timer.deleteLater()
            engine.metrics_report = lambda _: None
            if latest[0] is not None:
                if isinstance(error, Cancelled):
                    latest[0]['phase'] = 'paused' if engine.pause.is_set() else 'cancelled'
                show_metrics()
                if error and not isinstance(error, Cancelled):
                    self.transfer_details.setText(self.transfer_details.text() + '\n' + error_text)
                elif isinstance(value, dict) and value.get('warnings'):
                    self.transfer_details.setText(self.transfer_details.text() + '\n' + '\n'.join(value['warnings']))
            engine.progress = lambda *_: None
            self.progress.hide()
            self.cancel_button.hide()
            for action in self.actions.values():
                action.setEnabled(True)
            self.update_context_actions()
            if not self.closing:
                self.reload_history()
                if getattr(callback, 'refresh_after_operation', True):
                    if hasattr(self, 'cloud_listings'):
                        self.cloud_listings.invalidate()
                    self.refresh_all()
            self.status.setText(('Pausiert – Zwischenstand gespeichert / Paused – progress saved' if engine.pause.is_set() else
                                 'Abgebrochen / Cancelled') if isinstance(error, Cancelled) else error_text if error else self.tr_key('done'))
            if not error and after and not self.closing:
                after(value)
            if getattr(callback, 'finished', None):
                callback.finished(value, error)
            self.operation_finished.emit(error)
            self.transfers.pump()
            self.update_queue_label()
            if not self.busy and not self.operation_queue:
                self.cancel_requested = False
        signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task, pool=self.operation_pool)

    def conflict_mode(self, collisions, move=None):
        if not collisions:
            return 'keep'
        dialog = QMessageBox(self)
        dialog.setWindowTitle(self.tr_key('move' if move else 'copy'))
        can_skip = os.name == 'nt' and move is not None
        if can_skip:
            dialog.setTextFormat(Qt.PlainText)
            dialog.setText('Einige Namen sind am Ziel bereits vorhanden.' if self.language == 'de'
                           else 'Some names already exist in the destination.')
        else:
            dialog.setText(self.tr_key('conflict'))
        dialog.setInformativeText('\n'.join(collisions[:10]) +
                                  (f'\n… (+{len(collisions) - 10})' if len(collisions) > 10 else ''))
        keep = dialog.addButton(self.tr_key('keep'), QMessageBox.AcceptRole)
        if can_skip:
            skip = dialog.addButton('Überspringen' if self.language == 'de' else 'Skip', QMessageBox.ActionRole)
        replace = dialog.addButton(self.tr_key('replace'), QMessageBox.DestructiveRole)
        dialog.addButton(self.tr_key('cancel'), QMessageBox.RejectRole)
        dialog.exec()
        if can_skip and dialog.clickedButton() == skip:
            return 'skip'
        return 'keep' if dialog.clickedButton() == keep else 'replace' if dialog.clickedButton() == replace else None

    def transfer(self, move=False, paths=None, directory=None, after=None, *, conflict=None,
                 drive_export=None, drive_rename=None):
        if self.closing or (self.busy and not self.operation_running):
            return
        pane = self.active
        target_pane = self.panes[1] if pane == self.panes[0] else self.panes[0]
        if directory is None and target_pane.archive:
            self.status.setText(self.tr_key('zip_readonly'))
            return
        directory = Path(directory or target_pane.directory)
        if paths is None and pane.archive:
            if move:
                self.status.setText(self.tr_key('zip_readonly'))
                return
            self.extract_selected(directory)
            return
        paths = paths if paths is not None else [entry.path for entry in pane.selected()]
        if not paths:
            self.status.setText(self.tr_key('no_selection'))
            return
        paths = tuple(Path(path) for path in paths)
        try:
            if os.name == 'nt' and len(paths) == 1 and conflict is None:
                from .cloud_trash import dropbox_move_profile, drive_native_same_profile, native_google_document, select
                from .external_cloud import profile_at_path
                entry = next((row for row in pane.model.entries if row.path == paths[0]), None)
                if entry is not None and move and entry.directory:
                    location = profile_at_path(self, directory, {'drive'})
                    source = profile_at_path(self, entry.path, {'drive'})
                    if source and location and source[0] == location[0] and not source[0].get('external'):
                        drive_rename = select(self, entry)
                elif entry is not None and native_google_document(entry):
                    selection = self.cloud_read_selection(entry)
                    if move and selection and drive_native_same_profile(self, selection, directory):
                        drive_rename = selection
                    elif move and selection and not dropbox_move_profile(self, directory):
                        raise SafetyError('Google-Dokument mit F5 als DOCX exportieren oder nach Dropbox verschieben. / '
                                          'Use F5 to export the Google document as DOCX or move it to Dropbox.')
                    else:
                        drive_export = selection
            if drive_export:
                from .provider_mounts import mount_namespace_path
                target = str(mount_namespace_path(directory))
                existing = next((job for job in self.engine.transfers.jobs()
                                 if job['directory'] == target and job.get('drive_export')
                                 and job['drive_export']['selection']['path'] == str(drive_export.path)
                                 and job['drive_export']['selection']['identity'] == drive_export.identity
                                 and job['drive_export']['selection']['version'] == list(drive_export.version)
                                 and bool(job['drive_export'].get('native_move')) == bool(move)), None)
            else:
                existing = self.engine.transfers.matching(paths, directory, move)
                if drive_rename and existing and not existing.get('drive_rename'):
                    raise SafetyError('Früheren Verschiebeauftrag zuerst prüfen. / Inspect the earlier move job first.')
        except Exception as error:
            self.status.setText(str(error))
            return
        if existing:
            self.transfers_paused = False
            self.run_operation(None, after, transfer_id=existing['id'])
            self.transfers.toggle.setChecked(True)
            card = self.transfers.cards[existing['id']]
            self.transfers.scroll.ensureWidgetVisible(card)
            self.status.setText(card.title.text())
            return
        def skip_existing(collisions):
            remaining = tuple(p for p in paths if p.name not in collisions)
            count = len(paths) - len(remaining)
            self.status.setText(f'{count} übersprungen' if self.language == 'de' else f'{count} skipped')
            return remaining

        if conflict is None and remote_location(directory):
            def scan_conflicts():
                names = {directory / entry.name for entry in listing(directory, hidden=True)}
                return [p.name for p in paths if p != directory / p.name and directory / p.name in names]

            def checked(collisions, error):
                if self.closing:
                    return
                if error:
                    self.status.setText(str(error))
                    return
                mode = self.conflict_mode(collisions, move)
                pending = skip_existing(collisions) if mode == 'skip' else paths
                if mode and pending:
                    self.transfer(move, pending, directory, after, conflict='keep' if mode == 'skip' else mode,
                                  drive_export=drive_export, drive_rename=drive_rename)

            task = Task(scan_conflicts)
            task.signals.result.connect(checked)
            self.start_background(task)
            return
        from .transfer_store import directory_identity, guards_for, mount_identity
        destination_before_conflict = None
        if os.name == 'nt' and conflict is None:
            try:
                target_mount = mount_identity(directory)
                if target_mount and target_mount['filesystem'].casefold() == 'ntfs':
                    destination_before_conflict = directory_identity(directory)
                    if destination_before_conflict is None:
                        raise NotADirectoryError(str(directory))
            except OSError as error:
                self.status.setText(str(error))
                return
        mode = conflict
        if not mode:
            collisions = [p.name for p in paths if p != directory / p.name and exists(directory / p.name)]
            mode = self.conflict_mode(collisions, move)
            if mode == 'skip':
                paths = skip_existing(collisions)
                if not paths:
                    return
                # A name created after the dialog must never be overwritten.
                mode = 'keep'
        if mode:
            from .cloud_trash import selection_record
            from .online_ui import mount_path
            if drive_rename and mode != 'keep' and not drive_rename.version[1]:
                self.status.setText('Für dieses Google-Objekt bitte »Beide behalten« wählen oder einen freien Zielnamen verwenden. / '
                                    'Choose Keep both or use a free destination name for this Google item.')
                return
            export_record = stage = None
            endpoints = paths + (directory,)
            if drive_export:
                from .cloud_trash import drive_export_record, dropbox_move_profile
                de = self.language == 'de'
                title = 'Google-Dokument als DOCX exportieren' if de else 'Export Google document as DOCX'
                message = ('Eine DOCX-Kopie am Ziel speichern?' if de else 'Save a DOCX copy at the destination?')
                if move:
                    message = ('Als DOCX nach Dropbox verschieben und das native Original für Rückgängig aufbewahren?'
                               if de else 'Move to Dropbox as DOCX and retain the native original for Undo?')
                if QMessageBox.question(self, title, f'{message}\n{drive_export.name}',
                                        QMessageBox.Yes | QMessageBox.No, QMessageBox.No) != QMessageBox.Yes:
                    return
                try:
                    destination_binding = dropbox_move_profile(self, directory) if move else None
                    if move and destination_binding is None:
                        raise SafetyError('Dropbox-Verbindung wurde geändert / Dropbox connection changed')
                    stage, export_record = drive_export_record(self.engine, drive_export)
                    if destination_binding is not None:
                        export_record['native_move'] = destination_binding
                except (OSError, SafetyError) as error:
                    self.status.setText(str(error))
                    return
                paths = (stage / drive_export.name,)
                endpoints = (stage, directory)
            guards = guards_for(endpoints)
            profiles = []
            for profile in self.online_profiles:
                root = mount_path(self.state_dir, profile['id'])
                matching = [guard for guard in guards if Path(guard['path']) == root or root in Path(guard['path']).parents]
                if matching:
                    from .cloud_config import CLOUD_PROVIDERS

                    requirement = dict(id=profile['id'], kind=profile['kind'], root=str(root),
                                       remote_directory=profile.get('remote_directory', ''))
                    if os.name == 'nt' and profile['kind'] in CLOUD_PROVIDERS:
                        from .cloud_binding import profile_generation
                        from .external_cloud import config_for

                        try:
                            generation = profile_generation(config_for(self, profile), profile)
                        except (OSError, ValueError, RuntimeError) as error:
                            if stage is not None:
                                stage.rmdir()
                            self.status.setText(str(error))
                            return
                        if generation is not None:
                            requirement['cloud_binding'] = generation
                    profiles.append(requirement)
                    for guard in matching:
                        guard['profile'] = profile['id']
                        if not remote_location(root):
                            guard['mount'] = None
            try:
                drive_selections = {}
                if os.name == 'nt' and not drive_rename and any(profile['kind'] == 'drive' for profile in profiles):
                    from .provider_mounts import mount_namespace_path
                    chosen = set(paths)
                    drive_selections = {str(mount_namespace_path(entry.path)): entry.provider_version
                                        for entry in pane.model.entries
                                        if entry.path in chosen and entry.provider_version}
                dropbox_sources = {}
                icloud_sources = {}
                source_kinds = {'dropbox'} if move else {'dropbox', 'iclouddrive'}
                if os.name == 'nt' and any(profile['kind'] in source_kinds for profile in profiles):
                    from .cloud_trash import has_provider_identity, select
                    from .external_cloud import profile_at_path
                    from .provider_mounts import mount_namespace_path

                    requested = {mount_namespace_path(path) for path in paths}
                    for source_pane in (pane, target_pane):
                        for entry in source_pane.model.entries:
                            path = mount_namespace_path(entry.path)
                            if path not in requested or not has_provider_identity(entry):
                                continue
                            location = profile_at_path(self, entry.path, source_kinds)
                            if location and not location[0].get('external'):
                                if location[0]['kind'] == 'dropbox' and str(path) not in dropbox_sources:
                                    dropbox_sources[str(path)] = selection_record(select(self, entry))
                                elif location[0]['kind'] == 'iclouddrive':
                                    icloud_sources.setdefault(str(path), entry.provider_version)
                job = self.engine.transfers.create(paths, directory, mode, guards, profiles, move=move and not export_record,
                                                   destination_before_conflict=destination_before_conflict,
                                                   extra_ntfs_checks=self.settings.value('extra_ntfs_checks', False, type=bool),
                                                   early_folder_copy=True,
                                                   drive_copy_selections=drive_selections,
                                                   dropbox_source_selections=dropbox_sources,
                                                   icloud_source_selections=icloud_sources,
                                                   drive_export=export_record,
                                                   drive_rename=selection_record(drive_rename) if drive_rename else None)
            except Exception as error:
                if stage is not None:
                    stage.rmdir()
                self.status.setText(str(error))
                return
            self.run_operation(None, after, transfer_id=job['id'])

    def archive_destination_guard(self, directory):
        from .platform_support import canonical_path

        def directory_id():
            info = directory.stat()
            return info.st_dev, info.st_ino, canonical_path(directory)

        original = directory_id()
        state = canonical_path(self.state_dir)
        if original[2] == state or state in original[2].parents:
            raise SafetyError('The recovery profile cannot be a destination')

        def check_target():
            try:
                same = directory_id() == original
            except OSError:
                same = False
            if not same:
                raise SafetyError('Der Zielordner wurde geändert. / The destination folder changed.')

        return check_target

    def drop_archive(self, archive, entries, prefix, directory):
        def identity(path):
            info = path.stat()
            return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns

        try:
            check_target = self.archive_destination_guard(directory)
            archive_id = identity(archive)
            collisions = [entry.name for entry in entries if exists(directory / entry.name)]
        except (OSError, SafetyError) as error:
            self.status.setText(str(error))
            return

        mode = self.conflict_mode(collisions)
        if not mode:
            return
        def check_archive():
            if identity(archive) != archive_id:
                raise SafetyError('Das Archiv wurde geändert. / The archive changed.')

        versions = [pane.cloud_archive_selections[archive] for pane in self.panes
                    if archive in pane.cloud_archive_selections]
        cloud_selection = versions[0] if versions else None
        if any(version != cloud_selection for version in versions):
            self.status.setText('Online-Archiv wurde geändert. Neu öffnen. / Cloud archive changed. Reopen it.')
            return
        self.run_archive_extraction(archive, directory, [entry.member for entry in entries],
                                    prefix=prefix, conflict=mode, check_target=check_target,
                                    check_archive=check_archive, cloud_selection=cloud_selection)

    def is_direct_cloud_file(self, entry):
        if os.name != 'nt' or entry.member or entry.directory:
            return False
        from .external_cloud import KINDS, profile_at_path
        matched = profile_at_path(self, entry.path, KINDS)
        return bool(matched and matched[0]['kind'] in KINDS and not matched[0].get('external'))

    def cloud_read_selection(self, entry):
        if self.is_direct_cloud_file(entry):
            from .cloud_trash import select
            return select(self, entry)
        return None

    def run_archive_extraction(self, archive, directory, members, *, check_target,
                               prefix='', conflict='keep', check_archive=lambda: None, cloud_selection=None):
        from .online_ui import mount_path

        profiles = []
        if os.name == 'nt':
            for profile in self.online_profiles:
                if profile['kind'] not in ('ftp', 'ftps'):
                    continue
                root = mount_path(self.state_dir, profile['id'])
                if directory == root or root in directory.parents:
                    profiles.append(dict(id=profile['id'], kind=profile['kind'], root=str(root),
                                         remote_directory=profile.get('remote_directory', '')))

        def extract():
            check_archive()

            def check_source():
                if cloud_selection is not None:
                    from .cloud_trash import verify_read_selection
                    verify_read_selection(self, cloud_selection, self.engine.cancel)

            if profiles:
                from .windows_mounts import ftp_mount_identity
                connection = ftp_mount_identity(directory)
                if connection is None:
                    raise SafetyError('FTP-Verbindung zum Entpacken erneut öffnen / Reopen the FTP connection to extract')
                source_version = None
                if cloud_selection is not None:
                    from hashlib import sha256
                    version = [cloud_selection.identity, cloud_selection.version]
                    source_version = sha256(json.dumps(version).encode()).hexdigest()
                return self.engine.queue_ftp_archive(archive, directory, members, prefix, conflict,
                                                     check_target, connection, profiles,
                                                     check_source=check_source, source_version=source_version)
            self.engine.extract_zip(archive, directory, members, prefix=prefix,
                                    conflict=conflict, check_target=check_target, check_source=check_source)

        def ready(job):
            if job is not None:
                self.transfers.submit(job['id'])

        self.run_operation(extract, ready)

    def report_unsupported_drop(self):
        self.status.setText('Dieses Element kann nicht abgelegt werden. Ziehe Dateien oder Ordner aus einem Dateimanager.'
                            if self.language == 'de' else
                            'This item cannot be dropped. Drag files or folders from a file manager.')

    def file_drop_urls(self, event):
        mime = event.mimeData()
        if mime.hasUrls():
            return mime.urls()
        native = getattr(self, 'native_file_drag', None)
        if native and native.get('archive_token'):
            from .windows_archive_drag import INTERNAL_MIME
            if bytes(mime.data(INTERNAL_MIME)).rstrip(b'\0') == native['archive_token']:
                return [QUrl.fromLocalFile(str(path)) for path in native['paths']]
        return []

    def file_drop_move(self, event, urls):
        if not urls:
            self.report_unsupported_drop()
            return None
        if os.name == 'nt':
            modifiers = event.modifiers()
            shortcut = Qt.ControlModifier | Qt.ShiftModifier
            if (event.proposedAction() == Qt.LinkAction or modifiers & Qt.AltModifier
                    or modifiers & shortcut == shortcut):
                self.status.setText('Verknüpfungen lassen sich hier nicht ablegen.' if self.language == 'de' else
                                    'Shortcuts cannot be dropped here.')
                return None
            # The app acknowledges Copy because it owns any subsequent Move.
            if not event.possibleActions() & Qt.CopyAction:
                self.report_unsupported_drop()
                return None
            if modifiers & shortcut:
                return bool(modifiers & Qt.ShiftModifier)
        return self.mode.currentData() == 'move'

    def open_pane_reentry(self, view, event):
        from .file_drag import open_pane_drop
        native = getattr(self, 'native_file_drag', None)
        return bool(native and not view.pane.archive
                    and open_pane_drop(native.get('pane'), view.pane, event.modifiers())
                    and tuple(Path(u.toLocalFile()) for u in self.file_drop_urls(event)) == native['paths'])

    def preview_file_drop(self, view, event):
        urls = self.file_drop_urls(event)
        move = self.file_drop_move(event, urls)
        if os.name == 'nt':
            hover = getattr(view, 'windows_drop_hover', None)
            if move is None or self.open_pane_reentry(view, event):
                if hover is not None:
                    hover.stop()
            else:
                if hover is None:
                    from .file_drag import ExplorerDropHover
                    hover = view.windows_drop_hover = ExplorerDropHover(view)
                hover.update(event.position().toPoint())
            view.windows_drop_preview = (urls, move)
        if move is None:
            event.ignore()
        elif os.name == 'nt':
            event.setDropAction(Qt.MoveAction if move and event.possibleActions() & Qt.MoveAction else Qt.CopyAction)
            event.accept()
        else:
            event.acceptProposedAction()

    def clear_file_drop(self, view):
        view.windows_drop_preview = None
        hover = getattr(view, 'windows_drop_hover', None)
        if hover is not None:
            hover.stop()

    def finish_file_drop(self, view, event, directory):
        urls = self.file_drop_urls(event)
        move = self.file_drop_move(event, urls)
        preview = getattr(view, 'windows_drop_preview', None)
        self.clear_file_drop(view)
        if os.name == 'nt':
            # Explorer can deliver Drop with older modifier flags than DragOver.
            if move is not None and preview is not None and preview[0] == urls:
                move = preview[1]
        if self.open_pane_reentry(view, event):
            directory = view.pane.directory
        if move is None or not self.drop_urls(urls, directory, move=move):
            event.ignore()
            return
        event.setDropAction(Qt.CopyAction)
        event.accept()

    def drop_urls(self, urls, directory, *, move):
        paths = [Path(url.toLocalFile()) for url in urls]
        if not urls or any(not url.isLocalFile() or not path.is_absolute() for url, path in zip(urls, paths)):
            self.report_unsupported_drop()
            return False
        native = getattr(self, 'native_file_drag', None)
        if native is not None and tuple(paths) == native['paths']:
            native['directory'] = directory
        else:
            self.transfer(move, paths, directory)
        return True

    def copy_clipboard(self, move):
        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        paths = [entry.path for entry in self.active.selected()]
        if not paths:
            return
        mime = QMimeData()
        urls = [QUrl.fromLocalFile(str(path)) for path in paths]
        mime.setUrls(urls)
        mime.setData('x-special/gnome-copied-files',
                     (('cut' if move else 'copy') + '\n' + '\n'.join(url.toString(QUrl.FullyEncoded) for url in urls)).encode())
        mime.setData('application/x-kde-cutselection', b'1' if move else b'0')
        if os.name == 'nt':
            mime.setData('application/x-qt-windows-mime;value="Preferred DropEffect"',
                         (2 if move else 1).to_bytes(4, 'little'))
        QApplication.clipboard().setMimeData(mime)
        self.status.setText(self.tr_key('cut' if move else 'clipboard'))

    def clipboard_changed(self):
        self.clipboard_revision += 1

    def paste_clipboard(self):
        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        clipboard = QApplication.clipboard()
        revision = self.clipboard_revision
        mime = clipboard.mimeData()
        if mime is None:
            return
        gnome = bytes(mime.data('x-special/gnome-copied-files'))
        urls = mime.urls()
        invalid_source = ('Die Zwischenablage enthält eine nicht unterstützte Dateiadresse. / '
                          'The clipboard contains an unsupported file address.')
        if not urls and gnome:
            try:
                urls = [QUrl(line) for line in gnome.decode().splitlines()[1:]]
            except UnicodeDecodeError:
                self.status.setText(invalid_source)
                return
        if not urls:
            return
        paths = [Path(url.toLocalFile()) for url in urls]
        if any(not url.isLocalFile() or not path.is_absolute() for url, path in zip(urls, paths)):
            self.status.setText(invalid_source)
            return
        move = gnome.startswith(b'cut\n') or bytes(mime.data('application/x-kde-cutselection')) == b'1'
        if os.name == 'nt':
            effect = bytes(mime.data('application/x-qt-windows-mime;value="Preferred DropEffect"'))
            move = move or (len(effect) == 4 and int.from_bytes(effect, 'little') == 2)
        directory = self.active.directory
        before = [u.toString() for u in urls]
        def finished(_):
            if move and self.clipboard_revision == revision:
                current = clipboard.mimeData()
                if current and [u.toString() for u in current.urls()] == before:
                    clipboard.clear()
        self.transfer(move, paths, directory, finished)

    def selected_one(self):
        selected = self.active.selected()
        if len(selected) != 1:
            self.status.setText(self.tr_key('no_selection'))
            return None
        return selected[0]

    def rename_selected(self):
        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        entry = self.selected_one()
        if entry:
            name, accepted = QInputDialog.getText(self, self.tr_key('rename'), self.tr_key('name_prompt'), text=entry.name)
            if accepted and name != entry.name:
                from .cloud_trash import native_google_document, rename_native_drive, select
                from .external_cloud import profile_at_path
                try:
                    if os.name == 'nt' and entry.directory:
                        matched = profile_at_path(self, entry.path, {'drive'})
                        if matched and not matched[0].get('external'):
                            self.queue_drive_folder_rename(select(self, entry), entry.path.with_name(name))
                            return
                    selection = self.cloud_read_selection(entry) if os.name == 'nt' and native_google_document(entry) else None
                    destination = entry.path.with_name(name) if selection else None
                except (ValueError, SafetyError, OSError) as error:
                    self.status.setText(str(error))
                    return
                if selection and native_google_document(entry):
                    def provider_write():
                        rename_document.refresh_after_operation = True

                    def rename_document():
                        return rename_native_drive(self.engine, self, selection, destination, on_write=provider_write)

                    rename_document.refresh_after_operation = False
                    self.run_operation(rename_document)
                else:
                    self.run_operation(lambda: self.engine.rename(entry.path, name))

    def queue_drive_folder_rename(self, selection, destination):
        from .cloud_trash import selection_record
        from .online_ui import mount_path
        from .platform_support import validate_component
        from .transfer_store import guards_for

        validate_component(destination.name)
        profile = selection.profile
        root = mount_path(self.state_dir, profile['id'])
        connection = dict(id=profile['id'], kind='drive', root=str(root),
                          remote_directory=profile.get('remote_directory', ''))
        saved = selection_record(selection)
        job = next((row for row in self.engine.transfers.jobs()
                    if row.get('drive_rename') == saved and row.get('drive_rename_target') == str(destination)), None)
        if job is None:
            guards = guards_for((selection.path, destination.parent))
            for guard in guards:
                guard['profile'] = profile['id']
            job = self.engine.transfers.create((selection.path,), destination.parent, 'keep', guards, [connection],
                                               move=True, drive_rename=saved, drive_rename_target=destination)
        self.run_operation(None, transfer_id=job['id'])

    def new_folder(self):
        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        directory = self.active.directory
        name, accepted = QInputDialog.getText(self, self.tr_key('new_folder'), self.tr_key('name_prompt'))
        if accepted:
            from .external_cloud import profile_at_path
            match = profile_at_path(self, directory, {'onedrive'}) if os.name == 'nt' else None
            direct_onedrive = match is not None and not match[0].get('external')

            def report_created(operation):
                if operation and operation.get('undo_unavailable'):
                    self.status.setText(self.tr_key('folder_created_without_undo').format(name=name))

            self.run_operation(lambda: self.engine.mkdir(directory, name, direct_onedrive=direct_onedrive),
                               after=report_created)

    def new_file(self):
        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        directory = self.active.directory
        name, accepted = QInputDialog.getText(self, self.tr_key('new_file'), self.tr_key('name_prompt'),
                                             text=self.tr_key('new_file_default'))
        if accepted:
            self.run_operation(lambda: self.engine.new_file(directory, name))

    def prepare_waiting_smb_trash(self, paths):
        store = self.engine.transfers
        cancelled = threading.Event()
        self.smb_trash_preparations.add(cancelled)
        task = Task(lambda: None if cancelled.is_set() else store.save_waiting_smb_trash(paths))

        def prepared(request, error):
            self.smb_trash_preparations.discard(cancelled)
            if cancelled.is_set() and request:
                store.take_waiting_smb_trash(request['id'])
            elif not self.closing and error:
                self.status.setText(str(error))
            elif not self.closing and request:
                self.run_trash(paths, waiting_smb=request)

        task.signals.result.connect(prepared, Qt.QueuedConnection)
        self.start_background(task)

    def run_trash(self, paths, finished=None, *, selections=None, waiting_smb=None):
        from .transfers_ui import resources
        from .cloud_trash import move_to_trash, provider_for, unavailable_message
        paths = [Path(path) for path in paths]
        if self.closing or not paths:
            return
        if os.name == 'nt' and waiting_smb is None and selections is None:
            from .windows_trash_ui import check_location
            local = check_location(self, self, lambda _: not any(provider_for(self, p) for p in paths))
            if not local:
                if local is False:
                    self.status.setText(unavailable_message())
                return
        # Recheck the provider in the worker immediately before changing files.
        plan = None
        if os.name == 'nt':
            from .windows_recycle import Plan
            if isinstance(selections, Plan):
                plan, selections = selections, None
                if tuple(paths) != plan.paths:
                    return
        pcloud_trash = os.name == 'nt' and selections and any(selection.profile['kind'] == 'pcloud' for selection, _ in selections)
        if pcloud_trash and self.engine.transfers.error:
            message = ('Kopierwarteschlange nicht lesbar. pCloud-Papierkorb bleibt gesperrt.' if self.language == 'de' else
                       'Transfer queue unreadable. pCloud trash remains unavailable.')
            self.status.setText(message)
            if finished:
                finished(None, SafetyError(message))
            return
        engine = self.engine.fork()
        def action():
            if selections is not None:
                return move_to_trash(self, engine, selections)
            if waiting_smb is not None:
                engine.transfers.claim_waiting_smb_trash(waiting_smb)
            if os.name == 'nt' and any(provider_for(self, path) for path in paths):
                raise SafetyError(unavailable_message())
            try:
                if plan is not None:
                    return plan.apply(engine)
                return engine.trash(paths)
            except OSError as error:
                source = getattr(error, 'blocked_trash_source', None)
                if source is not None and waiting_smb is None:
                    action.blocked_trash = engine.transfers.save_blocked_private_trash(source, error)
                raise
        action.engine = engine
        action.reserved = list(dict.fromkeys(pair for path in paths for pair in resources(
            dict(sources=[str(path)], directory=str(path.parent), move=True))))
        if pcloud_trash:
            from .windows_mounts import pcloud_trash_mounts
            action.reserved.extend((root, True) for root in pcloud_trash_mounts(self))
            action.transfer_predecessors = frozenset(self.transfers.cards)
        action.label = ('Entfernen' if self.language == 'de' else 'Remove') + f' · {len(paths)} ' + ('Elemente' if self.language == 'de' else 'items')
        def trash_finished(value, error):
            if hasattr(action, 'blocked_trash') and not self.closing:
                self.transfers.add(action.blocked_trash)
                self.show_transfers()
            if finished:
                finished(value, error)

        action.finished = trash_finished
        if waiting_smb is not None:
            action.smb_trash_id = waiting_smb['id']
            action.finished = lambda _, __: engine.transfers.take_waiting_smb_trash(action.smb_trash_id)
        elif (os.name == 'nt' and selections is None and finished is None
              and not (self.busy and not self.operation_running)
              and not self.transfers.can_run_file_action(action)):
            from .operations import windows_smb_share

            if all(windows_smb_share(path) for path in paths):
                self.prepare_waiting_smb_trash(paths)
                return
        def removed(operation):
            # Only hide entries acknowledged by a completed recovery operation.
            removed_paths = {record['source'] for record in operation['records']}
            for pane in self.panes:
                entries = [entry for entry in pane.model.entries if str(entry.path) not in removed_paths]
                if len(entries) != len(pane.model.entries):
                    pane.model.replace(entries)
                    pane.selection_changed()
        self.run_operation(action, removed)

    def file_confirmation_names(self, paths, *, full=False):
        count = len(paths)
        lead = ''
        if count > 1:
            lead = f'{count} ausgewählt' if self.language == 'de' else f'{count} selected'
        examples = []
        for path in paths if full else paths[:3]:
            name = ''.join(' ' if not char.isprintable() else char for char in path.name)
            examples.append(name if full or len(name) <= 48 else f'{name[:32]}…{name[-15:]}')
        remaining = count - len(examples)
        if remaining:
            examples.append(f'… (+{remaining})')
        return '\n'.join(filter(None, [lead, *examples]))

    def trash_confirmation(self, paths):
        return self.tr_key('confirm_trash') + '\n' + self.file_confirmation_names(paths)

    def confirm_removal(self, entries, owner, *, permanent=False):
        from .cloud_trash import PROVIDERS, requires_trash_version, unavailable_message
        paths = [entry.path for entry in entries]
        providers, selections = [], None
        if os.name == 'nt':
            from .windows_trash_ui import classify
            checked = classify(self, owner, tuple(entries), permanent)
            if not checked:
                return None
            providers, selections = checked
        title, message = self.tr_key('trash'), self.trash_confirmation(paths)
        if any(providers):
            if permanent:
                QMessageBox.information(owner, title, unavailable_message())
                return None
            title = self.tr_key('provider_trash_confirmation')
            destinations = ', '.join(dict.fromkeys(PROVIDERS[kind] for kind in providers))
            names = self.file_confirmation_names(paths)
            message = self.tr_key('provider_trash_restore').format(provider=destinations) + '\n' + names
            dialog = QMessageBox(QMessageBox.Question, title, message, QMessageBox.NoButton, owner)
            dialog.setTextFormat(Qt.PlainText)
            full_names = self.file_confirmation_names(paths, full=True)
            if full_names != names:
                dialog.setDetailedText(full_names)
            confirm = dialog.addButton(title, QMessageBox.AcceptRole)
            cancel = dialog.addButton(self.tr_key('cancel'), QMessageBox.RejectRole)
            dialog.setDefaultButton(cancel)
            dialog.setEscapeButton(cancel)
            stopped = threading.Event()
            prepared = not any(requires_trash_version(kind, entry.directory)
                               for kind, entry in zip(providers, entries))
            if not prepared:
                from .cloud_trash import prepare_trash_confirmation

                confirm.setEnabled(False)
                dialog.setInformativeText(self.tr_key('provider_trash_check'))
                task = Task(lambda: prepare_trash_confirmation(self, selections, stopped))

                def ready(value, error):
                    nonlocal prepared, selections
                    if stopped.is_set() or self.closing:
                        return
                    if error:
                        dialog.setInformativeText(str(error))
                    else:
                        selections = value
                        prepared = True
                        dialog.setInformativeText('')
                        confirm.setEnabled(True)

                task.signals.result.connect(ready)
                self.start_background(task)
            try:
                dialog.exec()
            finally:
                stopped.set()
            return (paths, selections) if prepared and dialog.clickedButton() is confirm else None
        if os.name == 'nt':
            from .windows_trash_ui import choose
            return choose(self, owner, paths, permanent)
        answer = QMessageBox.question(owner, title, message, QMessageBox.Yes | QMessageBox.No, QMessageBox.No)
        return (paths, selections) if answer == QMessageBox.Yes else None

    def trash_selected(self, checked=False, *, permanent=False):
        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        if permanent and isinstance(QApplication.focusWidget(), QLineEdit):
            return
        entries = self.active.selected()
        if not entries:
            self.status.setText(self.tr_key('no_selection'))
            return
        confirmed = (self.confirm_removal(entries, self, permanent=True) if permanent
                     else self.confirm_removal(entries, self))
        if confirmed:
            paths, selections = confirmed
            if os.name == 'nt' and (self.closing or set(paths) != {item.path for item in self.active.selected()}):
                self.status.setText('Auswahl geändert. Nichts gelöscht.' if self.language == 'de' else
                                    'Selection changed. Nothing deleted.')
                return
            self.run_trash(paths, selections=selections)

    def zip_selected(self):
        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        paths = [entry.path for entry in self.active.selected()]
        if not paths:
            return
        directory = self.active.directory
        name, accepted = QInputDialog.getText(self, self.tr_key('zip'), self.tr_key('zip_name'), text='Archive.zip')
        if accepted and name and Path(name).name == name and name not in ('.', '..'):
            self.run_operation(lambda: self.engine.make_zip(paths, unique_path(directory,
                name if name.lower().endswith('.zip') else name + '.zip')))

    def extract_selected(self, directory=None):
        if self.closing or (self.busy and not self.operation_running):
            return
        # QAction.triggered supplies a bool when connected directly.
        if isinstance(directory, bool):
            directory = None
        pane = self.active
        other = self.panes[1] if pane == self.panes[0] else self.panes[0]
        if directory is None and other.archive:
            self.status.setText(self.tr_key('zip_readonly'))
            return
        directory = Path(directory or other.directory)
        members = None
        archive = pane.archive
        cloud_selection = pane.cloud_archive_selections.get(archive)
        if archive:
            selected = pane.selected()
            members = [entry.member for entry in selected] if selected else ([pane.prefix] if pane.prefix else None)
        else:
            entry = self.selected_one()
            if not entry or not is_archive(entry.path):
                return
            archive = entry.path
            try:
                cloud_selection = self.cloud_read_selection(entry)
            except SafetyError as error:
                self.status.setText(str(error))
                return
        try:
            check_target = self.archive_destination_guard(directory)
        except (OSError, SafetyError) as error:
            self.status.setText(str(error))
            return
        self.run_archive_extraction(archive, directory, members, check_target=check_target,
                                    cloud_selection=cloud_selection)

    def undo(self, operation_id=None):
        if self.busy:
            return
        if isinstance(operation_id, bool):
            operation_id = None
        if operation_id or self.engine.latest_undoable():
            self.run_operation(lambda: self.engine.undo(operation_id))
        else:
            self.status.setText(self.tr_key('no_history'))

    def history_visibility_changed(self, visible):
        if visible:
            if getattr(self, 'history_dirty', False):
                self.reload_history()
            else:
                self.load_history_previews()

    def reload_history(self):
        self.actions['undo'].setEnabled(self.engine.latest_undoable() is not None and not self.busy)
        if not self.history_dock.isVisible():
            self.history_dirty = True
            return
        self.history_dirty = False
        position = self.history_list.horizontalScrollBar().value()
        self.history_list.clear()
        self.history_cards.clear()
        operations = list(self.engine.history)
        if os.name == 'nt' and not self.engine.transfers.error:
            from .history_ui import failed_upload_history

            operations.extend(failed_upload_history(self.engine.transfers.jobs()))
            operations.sort(key=lambda operation: operation['time'])
        self.history_operations = {operation['id']: operation for operation in operations}
        for operation in reversed(operations):
            item = QListWidgetItem()
            item.setData(Qt.UserRole, operation['id'])
            item.setSizeHint(QSize(350, 220))
            self.history_list.addItem(item)
        self.actions['undo'].setEnabled(self.engine.latest_undoable() is not None and not self.busy)
        self.history_list.horizontalScrollBar().setValue(position)
        QTimer.singleShot(0, self.load_history_previews)

    def open_history_item_details(self, item):
        self.load_history_previews()
        if card := self.history_list.itemWidget(item):
            card.show_info()

    def eventFilter(self, watched, event):
        if hasattr(self, 'history_list'):
            viewport = self.history_list.viewport()
            if watched is viewport and event.type() in (QEvent.Resize, QEvent.Show):
                QTimer.singleShot(0, self.load_history_previews)
            elif event.type() == QEvent.FocusIn and isinstance(watched, QPushButton) and viewport.isAncestorOf(watched):
                bounds = watched.rect().translated(watched.mapTo(viewport, QPoint()))
                for start, end, extent, scrollbar in (
                        (bounds.left(), bounds.right(), viewport.width(), self.history_list.horizontalScrollBar()),
                        (bounds.top(), bounds.bottom(), viewport.height(), self.history_list.verticalScrollBar())):
                    if start < 0 or end >= extent:
                        scrollbar.setValue(scrollbar.value() + (start if start < 0 else end - extent + 1))
        return super().eventFilter(watched, event)

    def load_history_previews(self, *args):
        if not self.history_dock.isVisible():
            return
        from .history_ui import HistoryCard
        visible = self.history_list.viewport().rect()
        count = self.history_list.count()
        # Fixed-size horizontal cards: binary-search the first visible item.
        # Scroll cost depends on visible cards, rather than the full history.
        low, high = 0, count
        while low < high:
            middle = (low + high) // 2
            rect = self.history_list.visualItemRect(self.history_list.item(middle))
            if rect.right() < visible.left():
                low = middle + 1
            else:
                high = middle
        rows = set()
        for row in range(low, count):
            item = self.history_list.item(row)
            rect = self.history_list.visualItemRect(item)
            if rect.left() > visible.right():
                break
            if visible.intersects(rect):
                rows.add(row)
                if row not in self.history_cards:
                    operation = self.history_operations.get(item.data(Qt.UserRole))
                    if operation is None:
                        continue
                    card = HistoryCard(self, operation)
                    for button in card.findChildren(QPushButton):
                        button.installEventFilter(self)
                    self.history_list.setItemWidget(item, card)
                    self.history_cards[row] = card
                self.history_cards[row].request_preview()
        for row in self.history_cards.keys() - rows:
            self.history_list.removeItemWidget(self.history_list.item(row))
            self.history_cards.pop(row)

    def toggle_history(self):
        self.history_dock.setVisible(not self.history_dock.isVisible())
        self.settings.setValue('history_visible', self.history_dock.isVisible())

    def choose_folder(self):
        path = QFileDialog.getExistingDirectory(self, self.tr_key('folder'), str(self.active.directory))
        if path:
            self.active.navigate(Path(path))

    def focus_path(self):
        self.active.path_edit.setFocus()
        self.active.path_edit.selectAll()

    def open_selected(self):
        entry = self.selected_one()
        if entry:
            self.active.open_entry(entry)

    def open_with_selected(self):
        entry = self.selected_one()
        if not entry or self.closing:
            return
        if entry.member and entry.directory:
            self.status.setText(self.tr_key('zip_readonly'))
            return
        de = self.language == 'de'
        from .integrations import invoke
        owner = int(self.winId()) if os.name == 'nt' else None

        def choose(path, *, saved=False):
            def done(result):
                if not result['launched']:
                    self.status.setText('Abgebrochen' if de else 'Cancelled')
                elif saved:
                    self.status.setText('Lokale Kopie geöffnet' if de else 'Opened local copy')
                elif entry.member:
                    self.status.setText(self.tr_key('archive_copy'))

            self.run_readonly(lambda: invoke('open-with', {'path': str(path), 'owner': owner}
                                             if owner else str(path)), done)

        try:
            selection = self.cloud_read_selection(entry)
        except SafetyError as error:
            self.status.setText(str(error))
            return
        if selection is not None:
            self.save_copy_for_opening(entry, lambda path: choose(path, saved=True), selection=selection)
            return
        if owner and not entry.member and not entry.directory and is_archive(entry.path):
            from .external_cloud import profile_at_path
            if profile_at_path(self, entry.path, ('ftp', 'ftps')):
                self.save_copy_for_opening(entry, lambda path: choose(path, saved=True))
                return
        if entry.member:
            self.run_readonly(lambda: self.materialize(entry), choose)
        else:
            choose(entry.path)

    def save_copy_for_opening(self, entry, opened, *, selection=None):
        de = self.language == 'de'
        downloads = QStandardPaths.writableLocation(QStandardPaths.DownloadLocation)
        default = Path(downloads or Path.home()) / entry.name
        from .cloud_trash import native_google_document
        if selection is not None and native_google_document(entry):
            title = 'Google-Dokument als DOCX exportieren' if de else 'Export Google document as DOCX'
        elif selection is not None:
            title = 'Dateikopie speichern' if de else 'Save file copy'
        else:
            title = 'Archivkopie speichern' if de else 'Save archive copy'
        filename, _ = QFileDialog.getSaveFileName(
            self, title, str(default), options=QFileDialog.Option.DontConfirmOverwrite)
        if not filename:
            self.status.setText('Abgebrochen' if de else 'Cancelled')
            return
        target = Path(filename)
        if remote_location(target.parent):
            self.status.setText('Lokalen Speicherort auswählen' if de else 'Choose a local destination')
            return

        def copy():
            engine = self.engine.fork()
            if selection is not None:
                from .cloud_trash import verify_read_selection
                from .transfer_store import directory_identity
                before = directory_identity(target.parent)

                def verify():
                    verify_read_selection(self, selection, engine.cancel)
                    if before is None or directory_identity(target.parent) != before:
                        raise SafetyError('Lokaler Zielordner wurde geändert / Local destination folder changed')

                engine.protect_state([target])
                verify()
            else:
                from .windows_mounts import ftp_mount_identity
                if not ftp_mount_identity(entry.path):
                    raise SafetyError('FTP-Verbindung erneut öffnen' if de else 'Reopen the FTP connection')
                verify = None
            try:
                engine.copy_to(entry.path, target, before_publish=verify)
            except FileExistsError as error:
                raise SafetyError('Neuen Dateinamen auswählen' if de else 'Choose a new file name') from error
            return target

        self.status.setText('Lokale Kopie wird vorbereitet …' if de else 'Preparing local copy …')
        self.run_readonly(copy, opened)

    def materialize(self, entry, *, directory=None):
        if not entry.member:
            return entry.path
        if directory is None:
            cache = self.state_dir / 'previews'
            cache.mkdir(exist_ok=True, mode=0o700)
            directory = Path(tempfile.mkdtemp(dir=cache))
        target = directory / entry.name
        try:
            with open_archive(entry.path) as archive:
                checked_members(archive)
                info = archive.getinfo(entry.member)
                if info.file_size > 128 * 1024**2:
                    raise SafetyError('ZIP preview limit: 128 MiB')
                with archive.open(info) as inp, target.open('xb') as out:
                    total = 0
                    for block in iter(lambda: inp.read(1024 * 1024), b''):
                        total += len(block)
                        if total > min(info.file_size, 128 * 1024**2):
                            raise SafetyError('Archive preview size limit exceeded')
                        out.write(block)
                    if total != info.file_size:
                        raise SafetyError('Archive size mismatch')
            return target
        except Exception:
            shutil.rmtree(directory, ignore_errors=True)
            raise

    def open_entry(self, entry):
        if self.closing:
            return

        def opened(path, *, saved=False):
            if not QDesktopServices.openUrl(QUrl.fromLocalFile(str(path))):
                self.status.setText(self.tr_key('error') + ': ' + str(path))
            elif saved:
                self.status.setText('Lokale Kopie geöffnet' if self.language == 'de' else 'Opened local copy')
            elif entry.member:
                self.status.setText(self.tr_key('archive_copy'))

        try:
            selection = self.cloud_read_selection(entry)
        except SafetyError as error:
            self.status.setText(str(error))
            return
        if selection is not None:
            self.save_copy_for_opening(entry, lambda path: opened(path, saved=True), selection=selection)
        elif media_kind(entry.name):
            self.open_media(entry)
        else:
            self.run_readonly(lambda: self.materialize(entry), opened)

    def open_media(self, entry):
        pane = self.active
        entries = [pane.entry_at(pane.proxy.index(row, 0)) for row in range(pane.proxy.rowCount())]
        entries = [item for item in entries if not item.directory and media_kind(item.name)]
        if entry not in entries:
            entries = [entry]
        if getattr(self, 'preview_dialog', None) is not None and isValid(self.preview_dialog):
            self.preview_dialog.close()
        self.preview_dialog = MediaViewer(self, entries, entries.index(entry))
        self.preview_dialog.show()
        fit_dialog_to_work_area(self.preview_dialog)

    @staticmethod
    def is_image(path):
        formats = {bytes(value).decode('ascii').lower() for value in QImageReader.supportedImageFormats()}
        return Path(path).suffix.lower().lstrip('.') in formats | {'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'tif', 'tiff', 'svg', 'heic', 'avif'}

    def preview_selected(self):
        entry = self.selected_one()
        if not entry or entry.directory or self.closing:
            return
        if media_kind(entry.name):
            self.open_media(entry)
        elif self.is_direct_cloud_file(entry) and entry.size > TEXT_PREVIEW_LIMIT:
            self.show_preview(entry.path, entry, message=self.tr_key('cloud_preview_large'))
        else:
            self.run_readonly(lambda: self.materialize(entry), lambda path: self.show_preview(path, entry))

    def show_preview(self, path, entry=None, *, message=None):
        dialog = QDialog(self)
        dialog.setAttribute(Qt.WA_DeleteOnClose)
        dialog.setWindowTitle(path.name)
        dialog.resize(850, 650)
        layout = QVBoxLayout(dialog)
        area = QPlainTextEdit()
        area.setReadOnly(True)
        area.setPlainText(message if message is not None else self.tr_key('loading'))
        layout.addWidget(area)
        if message is None:
            task = Task(lambda: self.read_text_preview(path))

            def done(content, error):
                if not isValid(area):
                    return
                text = str(error) if error else content
                # Wrapping very long lines can block Qt's GUI layout. Keep their text intact.
                if any(len(line) > 4096 for line in text.split('\n')):
                    area.setLineWrapMode(QPlainTextEdit.NoWrap)
                area.setPlainText(text)

            task.signals.result.connect(done)
            self.start_background(task)
        button = QPushButton(self.tr_key('open_external'))
        if entry and self.is_direct_cloud_file(entry):
            button.clicked.connect(lambda: self.open_entry(entry))
        else:
            button.clicked.connect(lambda: QDesktopServices.openUrl(QUrl.fromLocalFile(str(path))))
        layout.addWidget(button)
        if entry and not entry.member:
            delete = QPushButton('In Papierkorb' if self.language == 'de' else 'Move to trash')
            def remove():
                if self.closing or (self.busy and not self.operation_running):
                    return
                confirmed = self.confirm_removal([entry], dialog)
                if confirmed:
                    paths, selections = confirmed
                    self.run_trash(paths, lambda value, error: dialog.close() if not error and isValid(dialog) else None,
                                   selections=selections)
            delete.clicked.connect(remove)
            layout.addWidget(delete)
        self.preview_dialog = dialog
        dialog.show()
        fit_dialog_to_work_area(dialog)

    def read_text_preview(self, path):
        from codecs import getincrementaldecoder
        from .platform_support import native_path

        limit = TEXT_PREVIEW_LIMIT
        try:
            # At most three bytes can follow the cutoff in one UTF-8 character.
            if remote_location(path):
                from .media import read_online_prefix
                content = read_online_prefix(path, limit + 3)
            else:
                with native_path(path).open('rb') as stream:
                    content = stream.read(limit + 3)
            truncated = len(content) > limit
            prefix = content[:limit]
            if b'\0' in prefix:
                return self.tr_key('preview_binary')
            decoder = getincrementaldecoder('utf-8')()
            text = decoder.decode(prefix, final=not truncated)
            pending, _ = decoder.getstate()
            if pending:
                lead = pending[0]
                width = 4 if lead >= 0xF0 else 3 if lead >= 0xE0 else 2
                decoder.decode(content[limit:limit + width - len(pending)], final=True)
        except UnicodeError:
            return self.tr_key('preview_binary')
        except TimeoutError:
            return self.tr_key('preview_timeout')
        except OSError:
            return self.tr_key('open_external')
        return text + ('\n\n' + self.tr_key('preview_large') if truncated else '')

    def info(self):
        entry = self.selected_one()
        if entry:
            from .properties_ui import PropertiesDialog
            self.properties_dialog = PropertiesDialog(self, entry)
            self.properties_dialog.show()
            fit_dialog_to_work_area(self.properties_dialog)

    def help(self):
        from .help_ui import HelpDialog
        dialog = getattr(self, 'help_dialog', None)
        if dialog is None or not isValid(dialog):
            dialog = self.help_dialog = HelpDialog(self)
        dialog.retranslate()
        dialog.show()
        fit_dialog_to_work_area(dialog)
        dialog.raise_()
        dialog.activateWindow()

    def refresh_all(self):
        for pane in self.panes:
            pane.refresh()

    def toggle_hidden(self):
        self.hidden = not self.hidden
        self.settings.setValue('hidden', self.hidden)
        self.actions['hidden'].setChecked(self.hidden)
        for pane in self.panes:
            pane.tree_model.setFilter(QDir.AllDirs | QDir.NoDotAndDotDot | (QDir.Hidden if self.hidden else QDir.Filter(0)))
        self.refresh_all()

    def change_language(self, language):
        self.language = language
        self.settings.setValue('language', self.language)
        self.retranslate()

    def retranslate(self):
        settings_label = 'Einstellungen / Orte' if self.language == 'de' else 'Settings / Locations'
        self.location_settings_button.setAccessibleName(settings_label)
        self.location_settings_button.setToolTip(settings_label)
        de = self.language == 'de'
        self.header_help_button.setText(self.tr_key('help'))
        self.transfer_button.setText('Übertragungen' if de else 'Transfers')
        self.connections_button.setText('Verbindungen' if de else 'Connections')
        if os.name == 'nt':
            self.tool_transfers.setText(self.transfer_button.text())
            self.transfer_button.setToolTip(('Übertragungen' if de else 'Transfers') + ' (Ctrl+Shift+T)')
            self.tool_connections.setText(self.connections_button.text())
        self.locations_label.setText('Orte' if de else 'Locations')
        self.update_header_layout(self.width())
        if os.name == 'nt':
            self.draw_action.setText('DrawCompare · Zeichnungen und Dokumente vergleichen' if de else
                                     'DrawCompare · Compare drawings and documents')
        self.tools_button.setText('Werkzeuge' if self.language == 'de' else 'Tools')
        self.new_menu_button.setText('Neu' if self.language == 'de' else 'New')
        for key, action in self.actions.items():
            text = self.tr_key(key)
            action.setText(text)
            action.setToolTip(text + (f' ({action.shortcut().toString()})' if not action.shortcut().isEmpty() else ''))
        for key, de, en in [('search', 'Suchen', 'Search'), ('compare', 'Ordner vergleichen', 'Compare folders'), ('multi_rename', 'Mehrfach umbenennen', 'Multi-rename')]:
            self.actions[key].setText(de if self.language == 'de' else en)
        self.actions['open_with'].setText('Öffnen mit …' if self.language == 'de' else 'Open with …')
        self.update_header_layout(self.width())
        self.mode.set_labels(self.tr_key('copy'), self.tr_key('move'))
        self.mode_label.setText('Beim Ziehen:' if self.language == 'de' else 'When dragging:')
        self.mode.setToolTip('Gilt für Drag & Drop. F5 kopiert, F6 verschiebt unabhängig davon.' if self.language == 'de' else
                             'Used for drag and drop. F5 always copies and F6 always moves.')
        self.theme_button.setText(self.tr_key('dark'))
        self.theme_button.setChecked(self.dark)
        self.cancel_button.setText(self.tr_key('cancel'))
        self.pause_button.setText('Pause' if self.language == 'de' else 'Pause')
        self.resume_button.setText('Fortsetzen' if self.language == 'de' else 'Resume')
        self.update_queue_label()
        self.history_dock.setWindowTitle(self.tr_key('history'))
        if os.name == 'nt':
            self.history_dock.language = self.language
            self.history_dock.translate_title_controls()
        self.history_reattach_button.setText('Historie wieder andocken' if self.language == 'de' else 'Dock history again')
        for pane in self.panes:
            if os.name == 'nt':
                for key, action in pane.table.clipboard_menu_actions.items():
                    action.setText(self.tr_key(key))
            pane.retranslate()
        self.activate(self.active or self.panes[0])
        self.update_places()
        self.reload_history()
        self.transfers.render()

    def extend_pcloud_trash_reservations(self):
        actions = [action for action, _, _ in self.operation_queue
                   if hasattr(action, 'transfer_predecessors')]
        running = self.transfers.parallel_file_action
        if running is not None:
            actions.append(running)
        if not actions:
            return
        from .windows_mounts import pcloud_trash_mounts

        # Keep earlier claims until the action ends, even if a mount disappears.
        mounts = {(root, True) for root in pcloud_trash_mounts(self)}
        for action in actions:
            action.reserved.extend(mounts.difference(action.reserved))

    def set_integration_locations(self, locations):
        self.integration_revision += 1
        self.integration_locations = locations

    def scan_integrations(self):
        if self.integration_scanning or self.closing:
            return
        from .integrations import invoke
        self.integration_scanning = True
        revision = self.integration_revision
        from .external_cloud import discover
        watched_targets = []
        if os.name == 'nt':
            removable = {row['path'] for row in self.integration_locations
                         if row.get('mounted') and row.get('kind') in ('USB', 'DVD')}
            for identifier, card in self.transfers.active.items():
                if card.state != 'running':
                    continue
                for guard in card.job.get('guards', ()):
                    mount = guard.get('mount')
                    if guard['path'] == card.job['directory'] and mount and (
                            mount['filesystem'] == 'fuse.rclone' or mount['root'] in removable):
                        watched_targets.append((identifier, card.task, guard['path']))

        def scan():
            from .transfer_store import mount_identity

            disconnected = [(identifier, worker) for identifier, worker, path in watched_targets
                            if mount_identity(path) is None]
            external = discover()
            try:
                locations = invoke(cancel=self.integration_scan_cancel) if os.name == 'nt' else invoke()
            except Exception:
                locations = None  # A broken GVFS service must not hide rclone cloud actions.
            if self.integration_scan_cancel.is_set():
                raise RuntimeError('Abgebrochen / Cancelled')
            return locations, cloud_locations(with_providers=os.name == 'nt'), external, disconnected
        task = Task(scan)
        def done(value, error):
            self.integration_scanning = False
            if not error:
                locations, clouds, external, disconnected = value
                for identifier, worker in disconnected:
                    card = self.transfers.active.get(identifier)
                    if card and card.task is worker and card.state == 'running':
                        card.destination_disconnected = True
                        self.transfers.pause_one(identifier)
                # A connection or device action may already have published fresher locations.
                if locations is None or revision != self.integration_revision:
                    locations = self.integration_locations
                from .online_ui import mount_path
                if os.name == 'nt':
                    # A surviving mount with unavailable saved metadata is still app-owned.
                    namespace = mount_path(self.state_dir, '')
                    external = [row for row in external if not Path(row['mount_root']).is_relative_to(namespace)]
                else:
                    saved_roots = {str(mount_path(self.state_dir, row['id'])) for row in self.online_profiles}
                    external = [row for row in external if row['mount_root'] not in saved_roots]
                external_changed = external != self.external_cloud_profiles
                cloud_providers_changed = False
                if os.name == 'nt':
                    cloud_providers_changed = clouds != getattr(self, 'local_cloud_providers', None)
                    self.local_cloud_providers = clouds
                    clouds = list(clouds)
                if (external_changed or locations != self.integration_locations
                        or clouds != getattr(self, 'local_cloud_places', []) or cloud_providers_changed):
                    if os.name == 'nt':
                        from .provider_mounts import mount_namespace_path
                        from .windows_native import same_removable_media

                        available = {row['path']: row for row in locations if row.get('mounted') and row.get('path')}
                        removed = set()
                        for previous in self.integration_locations:
                            path = previous.get('path')
                            if not path or not previous.get('mounted') or previous.get('kind') not in ('USB', 'DVD'):
                                continue
                            current = available.get(path)
                            if not same_removable_media(previous, current):
                                removed.add(mount_namespace_path(path))
                    self.integration_locations = locations
                    self.local_cloud_places = clouds
                    self.external_cloud_profiles = external
                    self.update_places()
                    if os.name == 'nt' and removed and self.leave_removed_paths(removed):
                        self.status.setText('Datenträger entfernt.' if self.language == 'de' else 'Drive removed.')
                if os.name == 'nt':
                    self.extend_pcloud_trash_reservations()
                    from .provider_mounts import managed
                for pane in self.panes:
                    newly_managed = os.name == 'nt' and not pane.remote and managed(pane.directory)
                    if newly_managed:
                        pane.remote = True
                        watched = pane.watcher.directories()
                        if watched:
                            pane.watcher.removePaths(watched)
                        if self.active:
                            self.activate(self.active)
                    if newly_managed or (external_changed and pane.remote and not pane.archive):
                        pane.prepare_remote_tree()
                        pane.refresh()
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task)

    def online_profiles_value(self, profiles):
        if os.name == 'nt':
            from .external_cloud import encode_windows_profiles

            return encode_windows_profiles(profiles, self.settings.value('online_profiles', '[]'),
                                           self.settings.value('online_profile_scope_version', 0))
        return json.dumps(profiles, ensure_ascii=False)

    def save_online_profiles(self, profiles=None):
        profiles = self.online_profiles if profiles is None else profiles
        value = self.online_profiles_value(profiles)
        self.settings.setValue('online_profiles', value)
        if os.name == 'nt':
            self.settings.setValue('online_profile_scope_version', 1)
        self.settings.sync()
        self.online_profiles = profiles
        self.update_places()

    def reload_cloud_listings(self):
        from .external_cloud import KINDS, profile_at_path

        previous = self.__dict__.pop('cloud_listings', None)
        if previous is not None:
            previous.retire()
        for pane in self.panes:
            if pane.remote and not pane.archive and profile_at_path(self, pane.directory, KINDS):
                pane.listed_location = None
                pane.refresh()

    def online_locations(self, *, icloud_setup=False, new_connection=False):
        if self.closing:
            return
        from .online_ui import OnlineDialog
        if not hasattr(self, 'online_dialog'):
            self.online_dialog = OnlineDialog(self)
        if os.name == 'nt' and not (self.online_dialog.pending or
                                   self.online_dialog.isVisible() and self.online_dialog.state):
            self.online_dialog.set_icloud_setup(icloud_setup)
            if new_connection:
                self.online_dialog.reset_login()
                self.online_dialog.name.clear()
                self.online_dialog.form_scroll.verticalScrollBar().setValue(0)
        self.online_dialog.show()
        fit_dialog_to_work_area(self.online_dialog)
        self.online_dialog.raise_()

    def show_online_connected(self, profile):
        self.status_online_id = profile['id']
        self.status.setText(self.tr_key('online_connected').format(name=profile['name']))

    def update_online_listing_status(self, profile, *, state):
        if profile['id'] != self.status_online_id:
            return
        states = ('online_connected', 'online_sign_in_required', 'online_binding_required')
        name = profile['name']
        if self.status.text() not in (text(language, key).format(name=name)
                                     for language in ('de', 'en') for key in states):
            return
        if state == 'online_connected' and any(
                pending and pending['id'] == profile['id'] for pane in self.panes
                for pending in (pane.repair_profile, pane.reconfirm_profile)):
            return
        self.status.setText(self.tr_key(state).format(name=name))

    def connection_opened(self, path, pane=None):
        (pane or self.active).navigate(path)
        self.update_places()
        self.reconcile_server_trash(path)
        # Both setup dialogs can be modeless siblings. Hide them only after
        # a successful connection, including when a saved place opens directly.
        for name in ('online_dialog', 'connections_dialog'):
            dialog = getattr(self, name, None)
            if dialog is not None:
                timer = getattr(dialog, 'timer', None)
                if timer is not None:
                    timer.stop()
                dialog.hide()

    def leave_removed_paths(self, roots):
        from .provider_mounts import mount_namespace_path

        def removed(path):
            path = mount_namespace_path(path)
            return any(path.is_relative_to(root) for root in roots)

        active = self.active
        affected = False
        for pane in self.panes:
            if not removed(pane.directory):
                continue
            previous = Path.home()
            for path, archive, _ in reversed(pane.navigation[:pane.nav_index + 1]):
                if archive or removed(path) or remote_location(path):
                    continue
                try:
                    if path.is_dir():
                        previous = path
                        break
                except OSError:
                    continue
            pane.navigate(previous)
            affected = True
        if affected:
            self.activate(active)
        return affected

    def windows_eject_reservations(self, root, status):
        from .provider_mounts import mount_namespace_path

        reserved = {mount_namespace_path(path) for card in self.transfers.cards.values()
                    if card.state not in ('complete', 'cancelled') for path, _ in card.reserved}
        if any(path.is_relative_to(root) for path in reserved):
            status.setText('Ein offener Auftrag verwendet diesen Datenträger.' if self.language == 'de' else
                           'An unfinished transfer uses this drive.')
            return None
        return sorted({path.anchor for path in reserved if len(path.drive) == 2})

    def show_windows_safe_removal(self, location):
        import win32api
        from .integrations import invoke
        from .provider_mounts import mount_namespace_path

        de = self.language == 'de'
        if self.closing or self.busy:
            self.status.setText('Zuerst laufenden Dateivorgang abschließen.' if de else
                                'Wait for the current file operation.')
            return
        reserved = self.windows_eject_reservations(mount_namespace_path(location['path']), self.status)
        if reserved is None:
            return
        request = dict(location, reserved_drives=reserved)
        task = Task(lambda: invoke('check-safe-removal', request))
        self.busy = True

        def checked(_, error):
            self.busy = False
            if self.closing:
                return
            if error:
                self.status.setText(str(error))
                return
            directory = Path(win32api.GetSystemDirectory())
            started, _ = QProcess.startDetached(
                str(directory / 'rundll32.exe'),
                [str(directory / 'shell32.dll') + ',Control_RunDLL', str(directory / 'hotplug.dll')])
            if not started:
                self.status.setText('Windows-Auswurfdialog konnte nicht geöffnet werden.' if de else
                                    'Could not open Windows Safely Remove Hardware.')

        task.signals.result.connect(checked, Qt.QueuedConnection)
        self.start_background(task)

    def disconnect_windows_place(self, location, dialog=None):
        from .integrations import invoke
        from .provider_mounts import mount_namespace_path

        de = self.language == 'de'
        eject = bool(location.get('eject'))
        portable_device = location.get('kind') == 'MTP'
        if eject:
            title = 'Datenträger auswerfen' if de else 'Eject drive'
            prompt = 'Datenträger auswerfen: ' if de else 'Eject drive: '
            pending = 'Datenträger wird ausgeworfen …' if de else 'Ejecting drive …'
            finished = 'Datenträger ausgeworfen.' if de else 'Drive ejected.'
        elif portable_device:
            title = 'Tragbares Gerät trennen' if de else 'Disconnect portable device'
            prompt = 'Gerät trennen: ' if de else 'Disconnect: '
            pending = 'Gerät wird getrennt …' if de else 'Disconnecting portable device …'
            finished = 'Tragbares Gerät getrennt.' if de else 'Portable device disconnected.'
        else:
            title = 'Netzlaufwerk trennen' if de else 'Disconnect network location'
            prompt = 'Verbindung trennen: ' if de else 'Disconnect: '
            pending = 'Verbindung wird getrennt …' if de else 'Disconnecting network location …'
            finished = 'Netzlaufwerk getrennt.' if de else 'Network location disconnected.'
        status = dialog.status if dialog else self.status
        if self.closing or self.busy or (dialog and dialog.pending):
            status.setText('Zuerst laufenden Dateivorgang abschließen.' if de else 'Wait for the current file operation.')
            return
        if not location['path'] or QMessageBox.question(dialog or self, title, prompt + location['name']) != QMessageBox.Yes:
            return
        if self.closing or self.busy or (dialog and dialog.pending):
            status.setText('Zuerst laufenden Dateivorgang abschließen.' if de else 'Wait for the current file operation.')
            return

        root = mount_namespace_path(location['path'])
        if eject or portable_device:
            reserved_drives = self.windows_eject_reservations(root, status)
            if reserved_drives is None:
                return
        released = {}
        for pane in self.panes:
            if mount_namespace_path(pane.directory).is_relative_to(root):
                watched = pane.watcher.directories()
                if watched:
                    pane.watcher.removePaths(watched)
                    released[pane] = (pane.directory, watched)

        self.busy = True
        if dialog:
            dialog.pending = True
            dialog.progress.show()
        status.setText(pending)
        if eject:
            request = dict(location, reserved_drives=reserved_drives)
            task = Task(lambda: invoke('eject', request))
        elif portable_device:
            task = Task(lambda: invoke('unmount', location['id']))
        else:
            request = dict(id=location['id'], remote=location.get('remote') or location['path'])
            task = Task(lambda: invoke('disconnect-network', request))

        def done(locations, error):
            self.busy = False
            if dialog:
                dialog.pending = False
                dialog.progress.hide()
            if error:
                for pane, (directory, paths) in released.items():
                    if pane.directory == directory and not pane.remote:
                        pane.watcher.addPaths(paths)
                status.setText(str(error))
                return

            self.leave_removed_paths({root})
            if dialog:
                dialog.populate(locations)
            else:
                self.set_integration_locations(locations)
                self.update_places()
            status.setText(finished)

        task.signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task)

    def reconcile_server_trash(self, root):
        if os.name != 'nt' or not any(
                record.get('server_trash_pending') and record['server_trash']['root'] == str(root)
                for operation in self.engine.history for record in operation['records']):
            return
        engine = self.engine.fork()

        def finished(count):
            if count:
                self.reload_history()
                self.refresh_all()

        self.run_readonly(lambda: engine.reconcile_server_trash(root), finished)

    def show_tools(self, mode):
        if self.closing:
            return
        if any(pane.archive for pane in (self.panes if mode == 'compare' else [self.active])):
            self.status.setText('Werkzeuge sind in Archiven nicht verfügbar / Tools are unavailable inside archives')
            return
        if mode == 'drawing':
            from .drawing_ui import DrawingDialog
            self.tools_dialog = DrawingDialog(self)
            self.tools_dialog.show()
            fit_dialog_to_work_area(self.tools_dialog)
            return
        from .tools_ui import ToolsDialog
        self.tools_dialog = ToolsDialog(self, mode)
        self.tools_dialog.show()
        fit_dialog_to_work_area(self.tools_dialog)

    def location_settings(self):
        if self.closing:
            return
        existing = getattr(self, 'location_settings_dialog', None)
        if existing is not None and isValid(existing) and existing.isVisible():
            existing.raise_()
            existing.activateWindow()
            return
        from .location_settings import LocationSettingsDialog
        self.location_settings_dialog = LocationSettingsDialog(self, getattr(self, 'known_locations', []))
        self.location_settings_dialog.show()
        fit_dialog_to_work_area(self.location_settings_dialog)
        self.location_settings_dialog.raise_()
        self.location_settings_dialog.activateWindow()

    def show_trash(self):
        if os.name == 'nt':
            from .windows_trash_ui import TrashDialog
        else:
            from .trash_ui import TrashDialog
        if not hasattr(self, 'trash_dialog'):
            self.trash_dialog = TrashDialog(self)
        self.trash_dialog.refresh()
        self.trash_dialog.show()
        self.trash_dialog.raise_()

    def connections(self):
        from .connections_ui import ConnectionsDialog
        if not hasattr(self, 'connections_dialog'):
            self.connections_dialog = ConnectionsDialog(self)
        self.connections_dialog.timer.start(5000)
        self.connections_dialog.show()
        fit_dialog_to_work_area(self.connections_dialog)
        self.connections_dialog.raise_()
        self.connections_dialog.refresh()

    def update_places(self):
        if os.name == 'nt':
            drive_names = {
                row['path'].replace('\\', '/').casefold():
                    (f"{self.tr_key('local_disk')} ({Path(row['path']).drive})"
                     if row['name'] == row['path'] else row['name'])
                for row in self.integration_locations
                if row.get('kind') == 'Drive' and row.get('path')
            }
            for pane in self.panes:
                pane.tree_model.set_drive_names(drive_names)
        if getattr(self, 'place_drag_active', False):
            self.places_update_pending = True
            return
        focused = QApplication.focusWidget()
        focused_key = focused.place_key if focused in getattr(self, 'place_buttons', ()) else None
        while self.places.count():
            item = self.places.takeAt(0)
            if item.widget():
                item.widget().hide()
                item.widget().deleteLater()
        from .platform_support import root_directory
        locations = [(self.tr_key('root'), root_directory()), (self.tr_key('home'), Path.home())]
        downloads = Path(QStandardPaths.writableLocation(QStandardPaths.DownloadLocation))
        if downloads.is_absolute():
            locations.append((self.tr_key('downloads'), downloads))
        locations += [(item['name'], Path(item['path'])) for item in self.integration_locations if item['path']]
        # Windows' helper already supplies labeled, available drives. Raw logical
        # drive letters can remain after safe USB removal and must not reappear
        # here as an empty folder button. Keep all volume probes off the GUI thread.
        mounts = [] if os.name == 'nt' else mounted_locations()
        locations += [(path.name, path) for path in mounts + getattr(self, 'local_cloud_places', [])]
        from .online_ui import mount_path
        from .provider_mounts import register
        portable_paths = {}
        if os.name == 'nt':
            from .windows_devices import paths as device_paths
            portable_paths = {row['id']: device_paths(row['id'])[0] for row in self.integration_locations
                              if row.get('kind') == 'MTP'}
            removable_keys = {'device:' + row['id']: 'device:' + row['volume_id'] for row in self.integration_locations
                              if row.get('kind') == 'USB' and row.get('volume_id')}
            if removable_keys and any(key in removable_keys for key in self.place_order):
                self.place_order = list(dict.fromkeys(removable_keys.get(key, key) for key in self.place_order))
                self.settings.setValue('place_order', json.dumps(self.place_order))
                self.settings.sync()
            for device in self.integration_locations:
                if device.get('kind') == 'MTP' and device.get('mounted') and device.get('path'):
                    root = Path(device['path'])
                    if root == portable_paths[device['id']] and (root.is_mount() or root.is_junction()):
                        register(root, portable=True)
        online_mounts = [(row['name'], mount_path(self.state_dir, row['id'])) for row in self.online_profiles]
        for _, path in online_mounts:
            if remote_location(path):
                register(path)
        locations += online_mounts
        from .places_ui import drive_icon, external_place_name, local_provider_kind
        locations += [(external_place_name(row, self.language), Path(row['mount_root']))
                      for row in self.external_cloud_profiles]
        trash = PlaceButton(self, 'Papierkorb' if self.language == 'de' else 'Trash', 'trash')
        trash.setIcon(self.style().standardIcon(QStyle.SP_TrashIcon))
        trash.clicked.connect(self.show_trash)
        rows = [dict(key='trash', button=trash)]
        self.known_locations = locations + [
            (device['name'], portable_paths[device['id']]) for device in self.integration_locations
            if device['id'] in portable_paths and not device.get('path')
        ]
        locations = [(name, Path(path)) for name, path in configured_locations(locations, self.location_preferences)]
        seen = set()
        for name, path in locations:
            if path in seen:
                continue
            seen.add(path)
            button = PlaceButton(self, name, self.place_key(path))
            button.setToolTip(str(path))
            button.setObjectName('place')
            profile = next((row for row in self.online_profiles if mount_path(self.state_dir, row['id']) == path), None)
            from .external_cloud import root_for
            icon_profile = profile or next((row for row in self.external_cloud_profiles if root_for(self, row) == path), None)
            sync_kind = (getattr(self, 'local_cloud_providers', {}).get(path) or local_provider_kind(path)
                         if path in getattr(self, 'local_cloud_places', ()) else None)
            device = next((row for row in self.integration_locations if row.get('path') == str(path)), None)
            if os.name == 'nt' and device:
                eject = device.get('eject')
                disconnect = device.get('kind') in ('Network', 'MTP') and device.get('unmount')
                if eject or disconnect:
                    if eject:
                        button.disconnect_title = 'Datenträger auswerfen' if self.language == 'de' else 'Eject drive'
                    elif device['kind'] == 'MTP':
                        button.disconnect_title = 'Tragbares Gerät trennen' if self.language == 'de' else 'Disconnect portable device'
                    else:
                        button.disconnect_title = 'Netzlaufwerk trennen' if self.language == 'de' else 'Disconnect network location'
                    button.disconnect_place = lambda device=dict(device): self.disconnect_windows_place(device)
                elif device.get('kind') == 'USB':
                    button.disconnect_title = ('Windows-Auswurfdialog öffnen …' if self.language == 'de' else
                                               'Open Windows Safely Remove Hardware …')
                    button.disconnect_place = lambda device=dict(device): self.show_windows_safe_removal(device)
            if icon_profile:
                button.setIcon(provider_icon(icon_profile.get('kind')))
                if os.name == 'nt':
                    from .cloud_config import CLOUD_PROVIDERS
                    if icon_profile['kind'] in CLOUD_PROVIDERS:
                        button.cloud_profile = dict(icon_profile)
            elif sync_kind:
                button.setIcon(provider_icon(sync_kind))
            elif os.name == 'nt' and device:
                button.setIcon(drive_icon(self.style(), device['kind']))
            else:
                standard = QStyle.SP_DriveHDIcon if device else QStyle.SP_DirHomeIcon if path == Path.home() else QStyle.SP_DirIcon
                button.setIcon(self.style().standardIcon(standard))
            if profile:
                button.clicked.connect(lambda checked=False, profile=profile: self.open_online_profile(profile))
            elif os.name == 'nt' and device and device.get('kind') in ('USB', 'DVD'):
                button.clicked.connect(lambda checked=False, device=dict(device): self.open_removable_place(device))
            else:
                button.clicked.connect(lambda checked=False, path=path: self.active.navigate(path))
            button.edit_place = lambda profile=profile: self.edit_online_profile(profile) if profile else self.location_settings()
            rows.append(dict(key=button.place_key, button=button))
        preferences_by_path = {Path(row['path']): row for row in self.location_preferences}
        for device in self.integration_locations:
            if device.get('mounted') or device.get('path'):
                continue
            portable_path = portable_paths.get(device['id'])
            preference = preferences_by_path.get(portable_path)
            if preference and not preference['enabled']:
                continue
            name = preference['name'] if preference else device['name']
            button = PlaceButton(self, name, 'device:' + device['id'])
            if portable_path is not None:
                button.edit_place = self.location_settings
            button.setIcon(drive_icon(self.style(), device['kind']) if os.name == 'nt' else
                           self.style().standardIcon(QStyle.SP_DriveHDIcon))
            button.setObjectName('unmountedDevice')
            button.setToolTip('Datenträger einbinden und öffnen' if self.language == 'de' else 'Mount and open drive')
            button.clicked.connect(lambda checked=False, device=dict(device): self.open_device(device))
            button.setEnabled(device['id'] not in getattr(self, 'opening_devices', set()))
            rows.append(dict(key=button.place_key, button=button))
        self.place_buttons = [row['button'] for row in ordered_places(rows, self.place_order)]
        for button in self.place_buttons:
            hint = 'Zum Umsortieren ziehen; Rechtsklick für Optionen.' if self.language == 'de' else 'Drag to reorder; right-click for options.'
            button.setToolTip((button.toolTip() + '\n' + hint).strip())
            button.setContextMenuPolicy(Qt.CustomContextMenu)
            button.customContextMenuRequested.connect(lambda point, button=button: self.place_menu(button, point))
            self.places.addWidget(button)
        self.places.addStretch()
        if self.active and self.panes:
            self.activate(self.active)
        if focused_key is not None:
            target = next((button for button in self.place_buttons if button.place_key == focused_key and button.isEnabled()), None)
            if target is not None:
                target.show()
                target.setFocus(Qt.OtherFocusReason)
            elif self.active is not None:
                self.active.table.setFocus(Qt.OtherFocusReason)

    def place_key(self, path):
        from .online_ui import mount_path
        path = Path(path)
        profile = next((row for row in self.online_profiles if mount_path(self.state_dir, row['id']) == path), None)
        if profile:
            return 'online:' + profile['id']
        device = next((row for row in self.integration_locations if row.get('path') == str(path)), None)
        if device:
            return 'device:' + (device.get('volume_id') or device['id'])
        return 'path:' + str(path)

    def reorder_place(self, source, target, before=True):
        buttons = self.place_buttons
        moving = next((button for button in buttons if button.place_key == source), None)
        anchor = next((button for button in buttons if button.place_key == target), None)
        if moving is None or anchor is None or moving is anchor:
            return
        buttons.remove(moving)
        buttons.insert(buttons.index(anchor) + (0 if before else 1), moving)
        # Keep unavailable/hidden places in their saved slots, so reconnecting does
        # not reset their order. Newly discovered places join at the end.
        visible = [button.place_key for button in buttons]
        remaining = iter(visible)
        order = [next(remaining) if key in visible else key for key in self.place_order]
        order.extend(remaining)
        self.place_order = order
        self.settings.setValue('place_order', json.dumps(order))
        self.settings.sync()
        self.places.removeWidget(moving)
        self.places.insertWidget(buttons.index(moving), moving)

    def place_menu(self, button, point):
        menu = QMenu(button)
        index = self.place_buttons.index(button)
        for title, offset in [('Nach links' if self.language == 'de' else 'Move left', -1),
                              ('Nach rechts' if self.language == 'de' else 'Move right', 1)]:
            action = menu.addAction(title)
            action.setEnabled(0 <= index + offset < len(self.place_buttons))
            action.triggered.connect(lambda checked=False, offset=offset: self.reorder_place(
                button.place_key, self.place_buttons[index + offset].place_key, offset < 0))
        if hasattr(button, 'edit_place'):
            menu.addSeparator()
            menu.addAction('Bearbeiten …' if self.language == 'de' else 'Edit …', button.edit_place)
        profile = getattr(button, 'cloud_profile', None)
        if profile:
            menu.addSeparator()
            menu.addAction(self.tr_key('info'), lambda: self.show_cloud_properties(profile))
            menu.addAction(self.tr_key('cloud_direct'), lambda: self.open_direct_cloud(profile))
        if hasattr(button, 'disconnect_place'):
            menu.addAction(button.disconnect_title, button.disconnect_place)
        menu.exec(button.mapToGlobal(point))

    def show_cloud_properties(self, profile):
        from .cloud_connection_ui import CloudPropertiesDialog
        dialog = CloudPropertiesDialog(self, profile)
        dialog.show()
        return dialog

    def open_direct_cloud(self, profile, relative=''):
        from .cloud_connection_ui import DirectCloudDialog
        dialog = DirectCloudDialog(self, profile, relative)
        dialog.show()
        return dialog

    def offer_winfsp_setup(self, profile, error, retry):
        from .cloud_config import CLOUD_PROVIDERS
        from .cloud_connection_ui import show_winfsp_setup
        direct = (lambda: self.open_direct_cloud(profile)) if profile['kind'] in CLOUD_PROVIDERS else None
        return show_winfsp_setup(self, error, retry, direct=direct)

    def open_removable_place(self, device):
        from .integrations import invoke
        from .windows_native import same_removable_media

        pane = self.active
        generation = pane.generation
        request = object()
        pane.removable_open_request = request
        task = Task(lambda: invoke('drive-location', device['path']))

        def done(current, error):
            if self.closing or pane.removable_open_request is not request:
                return
            if error or not same_removable_media(device, current, require_identity=True):
                self.status.setText('Datenträger hat sich geändert. Datenträger erneut auswählen.'
                                    if self.language == 'de' else 'Drive changed. Select the drive again.')
                self.scan_integrations()
                return
            if pane.generation != generation:
                return
            active = self.active
            pane.navigate(Path(current['path']))
            if active is not pane:
                self.activate(active)

        task.signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task)

    def open_device(self, device):
        if self.closing:
            return
        if device.get('mounted') and device.get('path'):
            self.active.navigate(Path(device['path']))
            return
        from .integrations import invoke
        pending = getattr(self, 'opening_devices', set())
        self.opening_devices = pending
        if device['id'] in pending:
            return
        pending.add(device['id'])
        pane = self.active
        generation = pane.generation
        self.status.setText(('Datenträger einbinden: ' if self.language == 'de' else 'Mounting drive: ') + device['name'])
        self.update_places()
        task = Task(lambda: invoke('mount', device['id']))
        def done(locations, error):
            pending.discard(device['id'])
            if self.closing:
                return
            if error:
                self.status.setText(str(error))
            else:
                self.set_integration_locations(locations)
                mounted = next((row for row in locations if row.get('mounted') and row.get('path') and
                                (row.get('volume_id') == device['id'] or row['id'] == device['id'])), None)
                if mounted:
                    if pane.generation == generation:
                        pane.navigate(Path(mounted['path']))
                    self.status.setText(('Datenträger bereit: ' if self.language == 'de' else 'Drive ready: ') + mounted['name'])
                else:
                    self.status.setText('Kein Dateipfad verfügbar. Datenträger erneut auswählen. / No file path available; select the drive again.')
            self.update_places()
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task)

    def edit_online_profile(self, profile):
        if self.closing:
            return
        self.online_locations()
        dialog = self.online_dialog
        if dialog.pending:
            return
        index = next((i for i in range(dialog.saved.count()) if dialog.saved.itemData(i)['id'] == profile['id']), -1)
        if index >= 0:
            dialog.saved.setCurrentIndex(index)
            dialog.edit_saved()

    def confirm_cloud_binding(self, profile, *, on_confirm=None, automatic=False):
        from .cloud_binding import CloudBindingChanged, confirm, preview
        from .external_cloud import config_for, profile_at_path
        from .online_ui import mount_path, profile_mount_lock
        from .windows_mounts import detach_for_cloud_binding

        if self.closing or self.busy or self.cloud_binding_dialog_open or profile not in self.online_profiles:
            return
        de = self.language == 'de'
        config = config_for(self, profile)
        try:
            pending = preview(config, profile)
        except (OSError, ValueError, RuntimeError):
            self.status.setText('Kontobindung konnte nicht gelesen werden. / Could not read the account binding.')
            return
        title = 'Kontobindung bestätigen' if de else 'Confirm account binding'
        details = ('Wenn diese Konfiguration zum gewünschten Konto gehört, bestätige die neue Bindung. '
                   'Frühere Übertragungen und Rückgängig-Aktionen bleiben dem bisherigen Konto zugeordnet.'
                   if de else 'Confirm the new binding only if this configuration belongs to the account you intend to use. '
                   'Earlier transfers and Undo remain associated with the original account.')
        identifier = profile['id']
        if automatic and self.declined_cloud_bindings.get(identifier) == pending[1]:
            return
        self.cloud_binding_dialog_open = True
        try:
            prompt = QMessageBox(QMessageBox.Question, title, profile['name'] + '\n\n' + details,
                                 QMessageBox.Yes | QMessageBox.No, self)
            prompt.button(QMessageBox.Yes).setText('&Ja' if de else '&Yes')
            prompt.button(QMessageBox.No).setText('&Nein' if de else '&No')
            prompt.setDefaultButton(QMessageBox.No)
            prompt.setEscapeButton(QMessageBox.No)
            answer = prompt.exec()
        finally:
            self.cloud_binding_dialog_open = False
        if answer != QMessageBox.Yes:
            self.declined_cloud_bindings[identifier] = pending[1]
            return
        self.declined_cloud_bindings.pop(identifier, None)
        if self.closing or self.busy or profile not in self.online_profiles:
            return
        views = []
        for pane in self.panes:
            location = profile_at_path(self, pane.directory)
            if location and location[0] == profile:
                views.append((pane, pane.generation, location[1]))
        root = mount_path(self.state_dir, profile['id'])

        def apply():
            with profile_mount_lock(self, profile):
                if preview(config, profile) != pending:
                    raise CloudBindingChanged()
                detached = detach_for_cloud_binding(root, config, profile)
                confirm(config, profile, pending)
                return detached

        def done(detached, error):
            self.busy = False
            if self.closing:
                return
            if error:
                self.status.setText(str(error))
                return
            self.status.setText('Kontobindung bestätigt' if de else 'Account binding confirmed')
            if on_confirm:
                on_confirm()
            elif detached and views:
                self.open_online_profile(profile, restored_views=views)
            else:
                for pane, generation, _ in views:
                    if pane.generation == generation:
                        pane.refresh()

        self.busy = True
        task = Task(apply)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task)

    def retry_online_restore(self, profile):
        views = [(pane, pane.generation, pane.online_restore[1]) for pane in self.panes
                 if pane.online_restore is not None and pane.online_restore[0] == profile]
        if views:
            self.open_online_profile(profile, restored_views=views)

    def open_online_profile(self, profile, *, restored_views=(), repair=False):
        if self.closing:
            return
        from .online_ui import mount_profile, mount_path
        if not hasattr(self, 'server_secrets'):
            self.server_secrets = {}
        path = mount_path(self.state_dir, profile['id'])
        if not restored_views:
            from .provider_mounts import managed
            if (managed(path) if os.name == 'nt' else remote_location(path)):
                if repair:
                    self.reload_cloud_listings()
                self.connection_opened(path)
                return
        pending = getattr(self, 'opening_online', {})
        self.opening_online = pending
        if profile['id'] in pending:
            return
        if (not restored_views and profile.get('server_login')
                and profile.get('secret_required', profile.get('auth_mode') == 'password')
                and not profile.get('remember_secret') and profile['id'] not in self.server_secrets):
            secret, accepted = QInputDialog.getText(self, profile['name'],
                'Passwort / Passphrase' if self.language == 'de' else 'Password / Passphrase', QLineEdit.Password)
            if not accepted:
                return
            if not secret or any(c in secret for c in '\r\n\x00'):
                self.status.setText('Passwort/Passphrase erforderlich / Password or passphrase required')
                return
            self.server_secrets[profile['id']] = secret
        cancel = threading.Event()
        pending[profile['id']] = cancel
        pane = self.active
        generation = pane.generation
        self.status.setText(('Verbinden: ' if self.language == 'de' else 'Connecting: ') + profile['name'])
        for view, saved_generation, _ in restored_views:
            if view.online_restore is not None and view.generation == saved_generation:
                view.show_online_restore_loading()
        task = Task(lambda: mount_profile(self, dict(profile), cancel))
        def done(path, error):
            pending.pop(profile['id'], None)
            if self.closing:
                return
            if error:
                self.status.setText(str(error) + ' · Rechtsklick auf Ort → Bearbeiten / Right-click location → Edit')
                for view, saved_generation, _ in restored_views:
                    if view.online_restore is not None and view.generation == saved_generation:
                        view.show_online_restore_error(error)
                from .cloud_config import CloudSetupError
                from .winfsp import WinFspUnavailable
                if isinstance(error, WinFspUnavailable):
                    if not restored_views:
                        self.offer_winfsp_setup(profile, error, lambda: self.open_online_profile(profile))
                elif getattr(error, 'reconfirm_binding', False):
                    self.confirm_cloud_binding(
                        profile, automatic=bool(restored_views),
                        on_confirm=lambda: self.open_online_profile(profile, restored_views=restored_views))
                elif isinstance(error, CloudSetupError) and not restored_views:
                    self.online_locations()
                    dialog = self.online_dialog
                    if not dialog.pending:
                        dialog.reload()
                        index = next((i for i in range(dialog.saved.count()) if dialog.saved.itemData(i)['id'] == profile['id']), -1)
                        if index >= 0:
                            dialog.saved.setCurrentIndex(index)
                            dialog.edit_saved()
            else:
                if restored_views:
                    active = self.active
                    parent_views = {Path(relative).parent for view, generation, relative in restored_views
                                    if relative and view.generation == generation}
                    for view, saved_generation, relative in restored_views:
                        if view.generation == saved_generation:
                            saved_folder = Path(relative)
                            confirm_parent = (os.name == 'nt' and profile['kind'] == 'onedrive'
                                              and len(saved_folder.parts) > 1 and saved_folder not in parent_views)
                            view.navigate(path / saved_folder, confirm_saved_parent=confirm_parent)
                    if active is not self.active:
                        self.activate(active)
                    self.reconcile_server_trash(path)
                elif pane.generation == generation:
                    self.connection_opened(path, pane)
                self.show_online_connected(profile)
                self.update_places()
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task)

    def toggle_theme(self):
        self.dark = not self.dark
        self.settings.setValue('dark', self.dark)
        self.apply_theme()
        self.activate(self.active)
        self.theme_button.setText(self.tr_key('dark'))
        self.theme_button.setChecked(self.dark)
        dialog = getattr(self, 'location_settings_dialog', None)
        if dialog is not None and isValid(dialog):
            dialog.theme_checkbox.blockSignals(True)
            dialog.theme_checkbox.setChecked(self.dark)
            dialog.theme_checkbox.blockSignals(False)

    def apply_theme(self):
        if QApplication.platformName() == 'windows':
            hints = QApplication.styleHints()
            if hints.accessibility().contrastPreference() == Qt.ContrastPreference.HighContrast:
                hints.unsetColorScheme()
            else:
                hints.setColorScheme(Qt.ColorScheme.Dark if self.dark else Qt.ColorScheme.Light)
        bg, panel, inset, fg, muted, border, selection = (
            ('#171e2d', '#242e40', '#1c2638', '#e8eef9', '#afbed3', '#40516b', '#334f76') if self.dark else
            ('#eaf0fa', '#ffffff', '#f0f4fc', '#202c43', '#53647c', '#c9d6e8', '#dceaff'))
        blue, green, purple, gold, red = (
            ('#88baff', '#79dcb9', '#cfadff', '#f1c36d', '#ff919c') if self.dark else
            ('#185bb5', '#147454', '#753bb0', '#885400', '#b42338'))
        check_icon = (Path(__file__).parent / 'assets/check.svg').as_posix()
        windows_style = ''
        if os.name == 'nt':
            windows_style = f'''
                QScrollBar::add-line:vertical, QScrollBar::sub-line:vertical {{ height: 0; }}
                QScrollBar::add-page:vertical, QScrollBar::sub-page:vertical {{ background: transparent; }}
                QTableCornerButton::section {{ background: {inset}; border: none; }}
                QDockWidget#HistoryDock::title {{
                    background: {panel};
                    color: {fg};
                    border-top: 1px solid {border};
                    padding-left: 8px;
                }}
                QDockWidget#HistoryDock::close-button, QDockWidget#HistoryDock::float-button {{
                    background: #eaf0fa;
                    border: 1px solid #c9d6e8;
                    border-radius: 3px;
                }}
                QDockWidget#HistoryDock::close-button:hover, QDockWidget#HistoryDock::float-button:hover {{
                    background: #dceaff;
                    border-color: #185bb5;
                }}
            '''
        self.setStyleSheet(f'''
            QMainWindow, QDialog, QWidget#places, QWidget#onlineBody, QScrollArea {{ background: {bg}; border: none; }}
            QWidget#scrollableDialogContent, QWidget#commanderWorkspace {{ background: {bg}; }}
            QSplitter#commanderPanes {{ background: {bg}; }}
            QWidget {{ color: {fg}; font-family: "DejaVu Sans"; font-size: 12px; }}
            QFrame#commanderHeader, QFrame#locationsStrip {{ background: {panel}; border: 1px solid {border}; border-radius: 8px; }}
            QTabBar#paneTabs::tab {{ background: {inset}; color: {fg}; border: 1px solid {border};
                                    border-radius: 5px; padding: 4px 8px; margin-right: 3px; }}
            QTabBar#paneTabs::tab:selected {{ background: {selection}; border-color: {blue}; }}
            QLabel#locationsLabel, QLabel#paneSectionLabel {{ color: {blue}; font-weight: 650; padding: 2px 3px; }}
            QFrame#pane[side="2"] QLabel#paneSectionLabel {{ color: {green}; }}
            QWidget#treePanel, QTreeView#folderTree {{ background: {inset}; border-radius: 5px; }}
            QFrame#pane {{ background: {panel}; border: 1px solid {border}; border-radius: 10px; }}
            QFrame#pane[side="1"] {{ border-top: 3px solid {blue}; }}
            QFrame#pane[side="2"] {{ border-top: 3px solid {green}; }}
            QWidget#historyCard {{ background: {inset}; border: 1px solid {border}; border-radius: 8px; }}
            QWidget#transferOverview, QWidget#transferBody, QWidget#transferItems, QScrollArea#transferScroll {{ background: {bg}; border: none; }}
            {f'QWidget#transferOverview QFrame#historyCard {{ border-width: 2px; }} QWidget#transferOverview QFrame#historyCard:focus {{ border-color: {blue}; }}' if os.name == 'nt' else ''}
            QLabel {{ background: transparent; }}
            QLabel#transferTitle {{ font-weight: 600; }}
            QLabel#transferTitle[transferState="complete"] {{ color: {green}; }}
            QLabel#transferTitle[transferState="paused"], QLabel#transferTitle[transferState="pausing"],
            QLabel#transferTitle[transferState="sync-unverified"] {{ color: {gold}; }}
            QLabel#transferTitle[transferState="blocked"] {{ color: {red}; }}
            QLabel#brand {{ color: {blue}; font-size: 25px; font-weight: 700; }}
            QLabel#badge {{ color: #6caaff; background: {inset}; padding: 5px 9px; border-radius: 4px; font-size: 10px; font-weight: 700; }}
            QLabel#muted {{ color: {muted}; font-size: 11px; }}
            QLineEdit, QComboBox, QSpinBox {{ background: {inset}; border: 1px solid {border}; padding: 7px; border-radius: 5px; selection-background-color: {selection}; }}
            QLineEdit#searchQuery {{ selection-color: {fg}; }}
            QSpinBox QLineEdit {{ background: transparent; border: none; padding: 0; }}
            QPushButton, QToolButton {{ background: {panel}; border: 1px solid {border}; border-radius: 5px; padding: 7px 10px; }}
            QPushButton:hover, QToolButton:hover, QToolButton:checked {{ background: {selection}; }}
            QPushButton:disabled, QToolButton:disabled {{ color: {muted}; }}
            QToolButton[actionKind="copy"], QToolButton[actionKind="preview"] {{ color: {blue}; border-bottom: 2px solid {blue}; }}
            QToolButton[actionKind="move"], QToolButton[actionKind="new_folder"] {{ color: {green}; border-bottom: 2px solid {green}; }}
            QToolButton[actionKind="zip"], QToolButton[actionKind="extract"] {{ color: {purple}; border-bottom: 2px solid {purple}; }}
            QToolButton[actionKind="rename"], QToolButton[actionKind="undo"] {{ color: {gold}; border-bottom: 2px solid {gold}; }}
            QToolButton[actionKind="trash"] {{ color: {red}; border-bottom: 2px solid {red}; }}
            QToolButton[actionKind="new_folder"], QPushButton[actionKind="new_folder"], QPushButton[actionKind="tools"] {{ background: {'#173f2a' if self.dark else '#e9f8ef'}; color: {green}; }}
            QToolButton[actionKind="search"] {{ background: {'#1f344d' if self.dark else '#e8f1ff'}; color: {blue}; }}
            QToolButton[actionKind="rename"], QToolButton[actionKind="preview"] {{ background: {'#1f344d' if self.dark else '#e8f1ff'}; color: {blue}; }}
            QToolButton[actionKind="trash"] {{ background: {'#51231f' if self.dark else '#ffe4e0'}; color: {red}; }}
            QToolButton[actionKind="zip"], QToolButton[actionKind="extract"] {{ background: {'#4b3514' if self.dark else '#fff4d8'}; color: {gold}; }}
            QToolButton:disabled {{ color: {muted}; border-bottom: 1px solid {border}; }}
            QPushButton#place {{ background: {inset}; color: {blue}; padding: 5px 10px; }}
            QCheckBox {{ spacing: 7px; padding: 4px; }}
            QCheckBox::indicator {{ width: 18px; height: 18px; border: 1px solid {border}; border-radius: 4px; background: {inset}; }}
            QCheckBox::indicator:checked {{ background: {green}; border: 2px solid {green}; image: url("{check_icon}"); }}
            QCheckBox#modeSwitch::indicator {{ width: 42px; height: 22px; border-radius: 11px; background: {blue}; }}
            QCheckBox#modeSwitch::indicator:checked {{ background: {green}; }}
            QToolBar {{ background: transparent; border: none; spacing: 6px; }}
            QTreeView, QTableView, QListWidget, QTextEdit, QPlainTextEdit {{ background: {panel}; alternate-background-color: {inset}; border: none; selection-background-color: {selection}; selection-color: {fg}; }}
            QTreeView::item {{ height: 29px; }}
            QHeaderView::section {{ background: {inset}; color: {muted}; border: none; padding: 8px 5px; font-size: 11px; }}
            QSplitter::handle {{ background: {bg}; width: 8px; }}
            QSplitter#filePaneSplitter::handle {{ background: {border}; border: 2px solid {panel}; }}
            QSplitter#filePaneSplitter::handle:hover {{ background: {blue}; }}
            QScrollBar:vertical {{ background: {inset}; width: 10px; }}
            QScrollBar::handle:vertical {{ background: {border}; min-height: 24px; border-radius: 4px; }}
            QScrollBar:horizontal {{ background: {inset}; height: 12px; margin: 1px 0; border-radius: 5px; }}
            QScrollBar::handle:horizontal {{ background: {border}; min-width: 34px; border-radius: 4px; }}
            QScrollBar::add-line:horizontal, QScrollBar::sub-line:horizontal {{ width: 0; }}
            QScrollBar::add-page:horizontal, QScrollBar::sub-page:horizontal {{ background: transparent; }}
            QProgressBar {{ background: {inset}; border: 1px solid {border}; border-radius: 4px; height: 8px; }}
            QProgressBar::chunk {{ background: #6caaff; }}
            QMenu, QComboBox QAbstractItemView {{ background: {panel}; color: {fg}; }}
            QMenu::item:selected {{ background: {selection}; }}
            QPushButton:focus, QToolButton:focus, QLineEdit:focus, QComboBox:focus, QSpinBox:focus {{ border-color: {blue}; }}
            QCheckBox::indicator:focus {{ border-color: {blue}; }}
            QTreeView:focus, QTableView:focus, QListWidget:focus, QTextEdit:focus, QPlainTextEdit:focus {{ border: 1px solid {blue}; }}
            {windows_style}
        ''')

    def closeEvent(self, event):
        if self.busy and self.cancel_requested:
            self.status.setText('Abbruch wird abgeschlossen … / Finishing cancellation …')
            QTimer.singleShot(100, self.close)
            event.ignore()
            return
        if self.busy and self.active_transfer_id:
            self.closing = True
            self.integration_scan_cancel.set()
            self.transfers_paused = True
            # Windows waits for Resume when the main window was closed during a transfer.
            self.transfers.pause_all(manual=os.name == 'nt')
            self.status.setText('Kopierstand wird gespeichert … / Saving copy progress …')
            QTimer.singleShot(100, self.close)
            event.ignore()
            return
        if self.busy or getattr(self, 'opening_devices', set()) or (hasattr(self, 'connections_dialog') and self.connections_dialog.pending) or (hasattr(self, 'online_dialog') and self.online_dialog.pending):
            self.status.setText(self.tr_key('quit_busy'))
            event.ignore()
            return
        if os.name == 'nt' and getattr(getattr(self, 'native_ext', None), 'drive', None):
            self.native_ext.status.setText('Bitte zuerst das Abbild aushängen.' if self.language == 'de'
                                           else 'Please unmount the image before quitting.')
            self.native_ext.show()
            self.native_ext.raise_()
            event.ignore()
            return
        self.closing = True
        self.integration_scan_cancel.set()
        for cancel in getattr(self, 'opening_online', {}).values():
            cancel.set()
        listings = getattr(self, 'cloud_listings', None)
        if listings:
            listings.retire()
        self.integration_timer.stop()
        for pane in self.panes:
            pane.refresh_timer.stop()
            if pane.watcher.directories():
                pane.watcher.removePaths(pane.watcher.directories())
        if hasattr(self, 'connections_dialog'):
            self.connections_dialog.timer.stop()
        if hasattr(self, 'online_dialog'):
            self.online_dialog.discard_login()
        # Listing workers must finish before their signal receivers are destroyed.
        if getattr(self, 'preview_dialog', None) is not None and isValid(self.preview_dialog):
            self.preview_dialog.close()
        self.thumbnails.cancel_remote()
        for pane in self.panes:
            pane.load_cancel.set()
            pane.cancel_remote_tree()
        if hasattr(self, 'tools_dialog'):
            self.tools_dialog.cancel.set()
        if (self.tasks or self.pool.activeThreadCount() or self.operation_pool.activeThreadCount()
                or self.transfers.pool.activeThreadCount() or self.thumbnails.pool.activeThreadCount()
                or self.thumbnails.remote_pool.activeThreadCount()
                or (listings and listings.renewals_pending())):
            self.status.setText('Hintergrundzugriffe werden beendet … / Finishing background requests …')
            QTimer.singleShot(100, self.close)
            event.ignore()
            return
        self.transfers.timer.stop()
        for pane in self.panes:
            QApplication.instance().removeEventFilter(pane)
        self.settings.setValue('geometry', self.saveGeometry())
        if os.name == 'nt':
            self.settings.setValue('history_dock_state', self.saveState())
            # Closing the dock's own window also changes the user's preference.
            self.settings.setValue('history_visible', not self.history_dock.isHidden())
        self.settings.sync()
        event.accept()
