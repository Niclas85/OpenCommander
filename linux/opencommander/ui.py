from __future__ import annotations

from collections import Counter
from datetime import datetime, timezone
from functools import lru_cache
from math import ceil
from pathlib import Path, PurePosixPath
import json
import os
import shutil
import sqlite3
import stat
import sys
import tempfile
import time
import threading
import unicodedata
import weakref

from PySide6.QtCore import (Qt, Signal, QObject, QRunnable, QThreadPool, QAbstractTableModel,
    QModelIndex, QPersistentModelIndex, QSortFilterProxyModel, QUrl, QMimeData, QTimer, QDir, QFileSystemWatcher,
    QSettings, QStandardPaths, QSize, QPoint, QItemSelectionModel, QEvent)
from PySide6.QtGui import (QAction, QKeySequence, QDrag, QImageReader, QContextMenuEvent,
    QPixmap, QIcon, QColor, QPainter, QPen, QFontDatabase)
from PySide6.QtWidgets import (QApplication, QMainWindow, QWidget, QVBoxLayout, QHBoxLayout,
    QLabel, QPushButton, QLineEdit, QSplitter, QTreeView, QTableView, QFileSystemModel,
    QAbstractItemView, QHeaderView, QComboBox, QProgressBar, QToolButton, QMenu, QFileDialog, QSizePolicy,
    QInputDialog, QMessageBox, QDialog, QTextEdit, QScrollArea, QDockWidget, QStyle, QFrame, QCheckBox,
    QStyledItemDelegate)

from .filesystem import listing, archive_listing, mounted_locations, cloud_locations, remote_location, smb_mount_key, smb_tree_location, gvfs_ftp_location, Entry
from .archive_tree import ArchiveTree
from .cloud_tree import CloudFolderModel
from .archives import ARCHIVE_CHANGED, DRAG_EXPORT_LIFETIME, archive_snapshot, file_member, is_archive
from .linux_entry_sort import entry_sort_key
from .operations import (FileEngine, SafetyError, Cancelled, ConflictChanged, UndoConflict, PreviewSelectionChanged,
                         exists, checked_members, history_error_key)
from .i18n import interface_language, language_preference, text
from . import __version__
from .media import media_kind, ThumbnailCache, MediaViewer
from .controls import (ActionRow, LocationEdit, ModeToggle, OptionalMessage, connection_path_label,
                       desktop_window_size, size_desktop_dialog)
from .formatting import human_duration
from .location_preferences import (load_preferences, configured_locations, location_identity,
                                   smb_account, smb_location, smb_name, smb_mount)
from .pane_tabs import PaneTabs
from .file_clipboard import DriveClipboard, file_mime
from .places_ui import PlaceButton, load_order, merge_place_order, ordered_places, provider_icon
from shiboken6 import isValid


def human_size(value):
    for unit in ('B', 'KiB', 'MiB', 'GiB', 'TiB'):
        if value < 1024 or unit == 'TiB':
            return f'{value:.0f} {unit}' if unit == 'B' else f'{value:.1f} {unit}'
        value /= 1024


class TaskSignals(QObject):
    result = Signal(object, object)
    progress = Signal(int, str)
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
    def __init__(self, pane):
        super().__init__(pane)
        self.pane = pane
        self.entries = []
        self.sort_column = -1
        self.sort_order = Qt.AscendingOrder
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
        if self.pane.archive:
            if entry.member and entry.archive_stamp and not entry.error:
                flags |= Qt.ItemIsDragEnabled
            return flags
        if not entry.error:
            flags |= Qt.ItemIsDragEnabled
        if entry.directory:
            flags |= Qt.ItemIsDropEnabled
        return flags

    def supportedDragActions(self):
        return Qt.CopyAction

    def columnCount(self, parent=QModelIndex()):
        return 4

    def headerData(self, section, orientation, role=Qt.DisplayRole):
        if orientation == Qt.Horizontal and role == Qt.DisplayRole:
            return self.pane.main.tr_key(('name', 'size', 'type', 'date_column')[section])

    def data(self, index, role=Qt.ItemDataRole.DisplayRole):
        if not index.isValid():
            return None
        item = self.entries[index.row()]
        column = index.column()
        if role == Qt.ItemDataRole.DisplayRole and column == 0:
            return item.name
        if role == Qt.ItemDataRole.UserRole:
            if column == 0:
                return item.name.casefold()
            if column == 1:
                return item.size
            if column == 2:
                return '0' if item.directory else Path(item.name).suffix
            return item.modified
        if role == Qt.ItemDataRole.ForegroundRole and column == 0:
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
        if role == Qt.ItemDataRole.DecorationRole and column == 0:
            thumbnail = None if item.google_native else self.pane.main.thumbnails.get(item, self, index.row())
            if thumbnail is not None:
                return thumbnail
            return self.link_icon if item.link else self.folder_icon if item.directory else self.archive_icon if is_archive(item.name) else self.file_icon
        if role == Qt.ItemDataRole.TextAlignmentRole and column == 1:
            return int(Qt.AlignRight | Qt.AlignVCenter)
        if role == Qt.ItemDataRole.ToolTipRole:
            path = str(item.path) + (f'!/{item.member}' if item.member else '')
            if item.error:
                return path + '\n' + item.error
            return f'{self.data(index, Qt.ItemDataRole.DisplayRole)}\n{path}' if column in (2, 3) else path
        if role != Qt.ItemDataRole.DisplayRole:
            return None
        if item.error:
            return (item.name, '—', '⚠', '—')[column]
        key = (index.row(), column, self.pane.main.language)
        if key not in self.formatted:
            if column == 1:
                value = '—' if item.directory or item.google_native else human_size(item.size)
            elif column == 2:
                kind = self.pane.main.tr_key('link' if item.link else 'directory' if item.directory else 'file')
                if item.google_native:
                    value = 'Google-Dokument' if self.pane.main.language == 'de' else 'Google document'
                else:
                    value = kind if item.directory or item.link else (self.pane.main.tr_key('archive') + ' · ' + Path(item.name).suffix.removeprefix('.').upper()) if is_archive(item.name) else Path(item.name).suffix.removeprefix('.').upper() or kind
            else:
                try:
                    zone = timezone.utc if item.member and item.path.suffix.lower() == '.zip' else None
                    value = datetime.fromtimestamp(item.modified, zone).strftime('%d.%m.%Y %H:%M') if item.modified else '—'
                except (ValueError, OverflowError, OSError):
                    value = '—'
            self.formatted[key] = value
        return self.formatted[key]

    def sorted_rows(self, entries):
        descending = self.sort_order == Qt.DescendingOrder
        return sorted(range(len(entries)),
                      key=lambda row: entry_sort_key(entries[row], self.sort_column, descending),
                      reverse=descending)

    def replace(self, entries):
        if self.sort_column >= 0:
            entries = [entries[row] for row in self.sorted_rows(entries)]
        self.beginResetModel()
        self.entries = entries
        self.formatted.clear()
        self.endResetModel()

    def sort(self, column, order=Qt.AscendingOrder):
        if column < 0 or (column, order) == (self.sort_column, self.sort_order):
            return
        self.sort_column, self.sort_order = column, order
        rows = self.sorted_rows(self.entries)
        if rows == list(range(len(rows))):
            return
        self.layoutAboutToBeChanged.emit()
        indexes = self.persistentIndexList()
        new_rows = {old_row: new_row for new_row, old_row in enumerate(rows)}
        self.entries = [self.entries[row] for row in rows]
        self.formatted.clear()
        self.changePersistentIndexList(
            indexes, [self.index(new_rows[index.row()], index.column()) for index in indexes]
        )
        self.layoutChanged.emit()


class EntryFilter(QSortFilterProxyModel):
    """Filter the existing sort order without sorting restored rows again."""

    def sort(self, column, order=Qt.AscendingOrder):
        self.sourceModel().sort(column, order)


class FileRowDelegate(QStyledItemDelegate):
    def initStyleOption(self, option, index):
        super().initStyleOption(option, index)
        column = index.column()
        if column not in (2, 3):
            return
        width = max(0, option.rect.width() - 8)
        if option.fontMetrics.horizontalAdvance(option.text) <= width:
            return
        if column == 3:
            date = option.text.partition(' ')[0]
            if len(date) == 10 and option.fontMetrics.horizontalAdvance(date) > width:
                date = date[:-4] + date[-2:]
            option.text = date
        elif index.data(Qt.UserRole) == '0':
            option.text = 'DIR'

    def paint(self, painter, option, index):
        super().paint(painter, option, index)
        painter.save()
        painter.setPen(QColor('#40516b' if self.parent().pane.main.dark else '#c9d6e8'))
        painter.drawLine(option.rect.bottomLeft(), option.rect.bottomRight())
        painter.restore()


class FileTable(QTableView):
    MIN_NAME_WIDTH = 126
    DETAIL_WIDTHS = ((44, 72), (38, 58), (66, 112))

    def __init__(self, pane):
        super().__init__(pane)
        self.pane = pane
        self.setObjectName('paneFiles')
        self.manual_widths = {}
        self.fitting_columns = False
        self.file_drag = None
        self.drag_position = QPoint()
        self.drag_modifiers = Qt.NoModifier
        from .file_drag import NativeDropHover
        self.drop_hover = NativeDropHover(self)
        self.setSelectionBehavior(QAbstractItemView.SelectRows)
        self.setSelectionMode(QAbstractItemView.ExtendedSelection)
        self.setTabKeyNavigation(False)
        self.setDragEnabled(True)
        self.setAcceptDrops(True)
        self.setDropIndicatorShown(True)
        self.setDragDropMode(QAbstractItemView.DragDrop)
        self.setShowGrid(False)
        self.setWordWrap(False)
        self.setSortingEnabled(True)
        self.setHorizontalScrollMode(QAbstractItemView.ScrollPerPixel)
        self.verticalHeader().hide()
        self.verticalHeader().setDefaultSectionSize(34)
        self.setIconSize(QSize(58, 28))
        self.setItemDelegate(FileRowDelegate(self))
        self.setContextMenuPolicy(Qt.CustomContextMenu)
        self.customContextMenuRequested.connect(self.context_menu)

    def configure_columns(self):
        header = self.horizontalHeader()
        header.setSectionResizeMode(0, QHeaderView.Fixed)
        header.sectionResized.connect(self.remember_detail_width)
        self.viewport().installEventFilter(self)
        thumbnails = self.pane.main.thumbnails
        self.verticalScrollBar().valueChanged.connect(thumbnails.schedule_visibility_check)
        for change in ('layoutChanged', 'rowsInserted', 'rowsRemoved', 'modelReset'):
            getattr(self.model(), change).connect(thumbnails.schedule_visibility_check)
        self.fit_columns()

    def remember_detail_width(self, column, _old_width, width):
        if column and not self.fitting_columns:
            self.manual_widths[column] = width
            self.fit_columns()

    def fit_columns(self):
        if self.fitting_columns:
            return
        width = self.viewport().width()
        bounds = list(self.DETAIL_WIDTHS)
        for column, detail_width in self.manual_widths.items():
            bounds[column - 1] = (detail_width, detail_width)
        room = max(0, width - self.MIN_NAME_WIDTH - sum(low for low, _ in bounds))
        flexibility = sum(high - low for low, high in bounds)
        ratio = min(1, room / flexibility) if flexibility else 0
        details = [low + int((high - low) * ratio) for low, high in bounds]
        self.fitting_columns = True
        try:
            for column, detail_width in enumerate(details, start=1):
                self.setColumnWidth(column, detail_width)
            self.setColumnWidth(0, max(self.MIN_NAME_WIDTH, width - sum(details)))
        finally:
            self.fitting_columns = False

    def eventFilter(self, watched, event):
        if watched is self.viewport() and event.type() == QEvent.Resize:
            self.fit_columns()
            self.pane.main.thumbnails.schedule_visibility_check()
        return super().eventFilter(watched, event)

    def focusInEvent(self, event):
        self.pane.main.activate(self.pane)
        super().focusInEvent(event)
        if sys.platform == 'linux' and event.reason() != Qt.MouseFocusReason:
            # The outer scroll area may still be laying out the toolbar or closing the queue.
            QTimer.singleShot(0, self, self.reveal_focused_list)

    def reveal_focused_list(self):
        if not self.hasFocus():
            return
        scroll = self.pane.main.main_scroll
        viewport = scroll.viewport()
        top = self.mapTo(viewport, QPoint()).y()
        bar = scroll.verticalScrollBar()
        if top < 0:
            bar.setValue(bar.value() + top)
        elif top + self.height() > viewport.height():
            bar.setValue(bar.value() + top + min(self.height(), viewport.height()) - viewport.height())

    def focusNextPrevChild(self, forward):
        if forward and self.hasFocus():
            self.pane.main.switch_pane(self.pane)
            return True
        return super().focusNextPrevChild(forward)

    def startDrag(self, supported):
        entries = self.pane.selected()
        if self.file_drag or (self.pane.main.busy and not self.pane.main.operation_running) or not entries:
            return
        if any(entry.error for entry in entries):
            return
        if self.pane.archive and any(not entry.member or not entry.archive_stamp or entry.path != self.pane.archive
                                     for entry in entries):
            return
        thumbnails = self.pane.main.thumbnails
        icon = thumbnails.cache.get(thumbnails.key(entries[0], self.pane))
        if icon is None:
            icon = self.pane.model.folder_icon if entries[0].directory else self.pane.model.file_icon
        from .file_drag import FileDrag
        try:
            self.file_drag = FileDrag(self, entries, icon)
            self.file_drag.start_wayland_local()
        except SafetyError as error:
            self.pane.main.status.setText(str(error))

    def mouseMoveEvent(self, event):
        self.drag_position = event.globalPosition().toPoint()
        self.drag_modifiers = event.modifiers()
        super().mouseMoveEvent(event)

    def export_drag(self, paths, preview, cursor, blocked_cursor, move, *, archive=None, source_entries=None,
                    cloud_sources=None, source_stamps=None, staged_move=False, local_move=False):
        mime = QMimeData()
        mime.setUrls([QUrl.fromLocalFile(str(path)) for path in paths])
        portal = None
        if QApplication.platformName() == 'xcb' and paths:
            from .x11_drop import close_file_transfer, start_file_transfer
            portal = start_file_transfer(mime, paths)
        drag = QDrag(self)
        drag.setMimeData(mime)
        drag.setPixmap(preview)
        drag.setHotSpot(QPoint(-12, -12))
        drag.setDragCursor(cursor, Qt.CopyAction)
        drag.setDragCursor(cursor, Qt.MoveAction)
        drag.setDragCursor(blocked_cursor, Qt.IgnoreAction)
        state = dict(paths=tuple(paths), mime=mime, directory=None, move_default=move, move=False, binding=None,
                     staged_move=staged_move, source_pane=self.pane,
                     archive=archive, source_entries=source_entries, cloud_sources=cloud_sources,
                     source_stamps=source_stamps)
        self.pane.main.native_file_drag = state
        move_offered = staged_move or local_move
        result = Qt.IgnoreAction
        try:
            actions = Qt.CopyAction | Qt.MoveAction if move_offered else Qt.CopyAction
            result = drag.exec(actions, Qt.CopyAction)
        finally:
            # Qt releases the parented drag and its MIME data. X11 targets
            # can still request the file URLs after exec() returns.
            self.pane.main.native_file_drag = None
            if portal is not None:
                if result in (Qt.CopyAction, Qt.MoveAction) and state['directory'] is None:
                    QTimer.singleShot(DRAG_EXPORT_LIFETIME * 1000, lambda: close_file_transfer(portal))
                else:
                    close_file_transfer(portal)
        accepted = result == Qt.CopyAction or (move_offered and result == Qt.MoveAction)
        if accepted and state['directory'] is not None:
            if archive is not None:
                self.pane.main.drop_archive(archive, state['directory'], drop=state['binding'])
            else:
                original = tuple(entry.path for entry in source_entries) if source_entries is not None else paths
                self.pane.main.transfer(state['move'], original, state['directory'], drop=state['binding'],
                                        source_entries=source_entries, cloud_sources=cloud_sources)
            return False
        return accepted

    def dragEnterEvent(self, event):
        self.drop_hover.enter(event)

    def dragMoveEvent(self, event):
        self.drop_hover.move(event)

    def dropEvent(self, event):
        self.drop_hover.drop(event)

    def dragLeaveEvent(self, event):
        self.drop_hover.leave(event)

    def drop_target(self, point):
        if self.pane.archive or not self.viewport().rect().contains(point):
            return None
        index = self.indexAt(point)
        entry = self.pane.entry_at(index)
        if entry and (entry.error or (entry.directory and entry.link)):
            return None
        return self.directory_target(entry, index)

    def directory_target(self, entry=None, index=None):
        if self.pane.archive:
            return None
        directory, rect = self.pane.directory, self.viewport().rect()
        if entry and entry.directory:
            directory, rect = entry.path, self.visualRect(index).intersected(rect)
        from .cloud_targets import supports_readback
        from .cloud_trash import location

        profile = location(self.pane.main, directory)
        folder = None
        if supports_readback(profile):
            if not self.pane.remote or getattr(self.pane, 'listed_location', None) != self.pane.location():
                return None
            if entry and entry.directory and entry.cloud_stamp and entry.cloud_stamp[2] is True:
                folder = (profile['id'], entry.cloud_stamp[1])
            elif directory == self.pane.directory:
                folder = self.pane.tree.cloud_folder_identity(directory)
            if folder is None:
                return None
        return directory, rect, folder

    def keyPressEvent(self, event):
        if event.key() in (Qt.Key_Return, Qt.Key_Enter):
            self.pane.main.open_selected()
        elif event.key() == Qt.Key_Space and not event.modifiers():
            self.pane.main.preview_selected()
        elif event.key() == Qt.Key_Escape and not event.modifiers():
            if not self.pane.main.cancel_transfer_check():
                self.clearSelection()
        else:
            super().keyPressEvent(event)

    def context_menu(self, point):
        index = self.indexAt(point)
        if not index.isValid():
            self.pane.main.activate(self.pane)
            self.clearSelection()
            menu = QMenu(self)
            if not self.pane.archive:
                new = menu.addMenu(self.pane.main.tr_key('new_menu'))
                new.addAction(self.pane.main.actions['new_folder'])
                new.addAction(self.pane.main.actions['new_file'])
                self.add_clipboard_actions(menu, selected=False)
                menu.addSeparator()
            refresh = menu.addAction(self.pane.main.tr_key('refresh'))
            refresh.triggered.connect(lambda: self.pane.refresh(reload_previews=True))
            menu.addAction(self.pane.main.actions['hidden'])
            menu.exec(self.viewport().mapToGlobal(point))
            return
        if not self.selectionModel().isRowSelected(index.row()):
            self.clearSelection()
            self.selectRow(index.row())
        self.selectionModel().setCurrentIndex(index, QItemSelectionModel.NoUpdate)
        self.pane.main.activate(self.pane)
        menu = QMenu(self)
        self.add_selection_actions(menu)
        menu.exec(self.viewport().mapToGlobal(point))

    def add_clipboard_actions(self, menu, *, selected):
        if self.pane.archive:
            return
        main = self.pane.main

        def invoke(callback):
            main.activate(self.pane)
            callback()

        if selected:
            copy = menu.addAction(main.tr_key('clipboard_copy_files'))
            copy.triggered.connect(lambda: invoke(lambda: main.copy_clipboard(False)))
            cut = menu.addAction(main.tr_key('clipboard_cut_files'))
            cut.triggered.connect(lambda: invoke(lambda: main.copy_clipboard(True)))
        paste = menu.addAction(main.tr_key('clipboard_paste_files'))
        mime = QApplication.clipboard().mimeData()
        paste.setEnabled(bool(mime and (any(url.isLocalFile() for url in mime.urls()) or
                                       mime.hasFormat('x-special/gnome-copied-files') or
                                       main.drive_clipboard.match(mime))))
        paste.triggered.connect(lambda: invoke(main.paste_clipboard))

    def add_selection_actions(self, menu):
        for key in ('open', 'open_with', 'preview', 'copy', 'move', 'duplicate', 'rename', 'zip', 'extract', 'trash', 'info'):
            menu.addAction(self.pane.main.actions[key])
        self.add_clipboard_actions(menu, selected=True)
        from .cloud_actions import add_cloud_actions
        add_cloud_actions(menu, self.pane)


class FolderTree(QTreeView):
    commands = {
        (Qt.Key_O, Qt.ControlModifier): 'open',
        (Qt.Key_F2, Qt.NoModifier): 'rename',
        (Qt.Key_F5, Qt.NoModifier): 'copy',
        (Qt.Key_F6, Qt.NoModifier): 'move',
        (Qt.Key_Delete, Qt.NoModifier): 'trash',
        (Qt.Key_Delete, Qt.ControlModifier): 'trash',
        (Qt.Key_I, Qt.ControlModifier): 'info',
    }

    def __init__(self, pane):
        super().__init__(pane)
        self.pane = pane
        self.setHeaderHidden(True)
        self.setAcceptDrops(True)
        self.setDragDropMode(QAbstractItemView.DropOnly)
        self.setDropIndicatorShown(True)
        from .file_drag import NativeDropHover
        self.drop_hover = NativeDropHover(self, tree=True)

    def dragEnterEvent(self, event):
        self.drop_hover.enter(event)

    def dragMoveEvent(self, event):
        self.drop_hover.move(event)

    def dropEvent(self, event):
        self.drop_hover.drop(event)

    def dragLeaveEvent(self, event):
        self.drop_hover.leave(event)

    def folder_command(self, index, command):
        pane = self.pane
        main = pane.main
        path = pane.folder_tree_path(index)
        if path is None or main.closing:
            return
        if command == 'open':
            pane.open_tree_folder(index)
            return
        if (path == path.parent or (self.model() is pane.cloud_tree and path == pane.cloud_tree.root)
                or (main.busy and not main.operation_running)):
            return
        # Resolve a fresh entry in the parent listing before invoking the same
        # action as the file table. Never operate on the table's old selection.
        identity = self.cloud_folder_identity(path)
        pane.navigate(path.parent, select_name=path.name, tree_command=(path, command, identity))

    def contextMenuEvent(self, event):
        keyboard = event.reason() == QContextMenuEvent.Keyboard
        index = self.currentIndex() if keyboard else self.indexAt(event.pos())
        path = self.pane.folder_tree_path(index)
        if path is None:
            return
        self.setCurrentIndex(index)
        main = self.pane.main
        main.activate(self.pane)
        menu = QMenu(self)
        commands = {}
        immutable_root = path == path.parent or (self.model() is self.pane.cloud_tree and path == self.pane.cloud_tree.root)
        for command in ('open', 'copy', 'move', 'rename', 'trash', 'info'):
            if immutable_root and command != 'open':
                break
            action = main.actions[command]
            item = menu.addAction(action.icon(), action.text())
            item.setEnabled(command == 'open' or not main.busy or main.operation_running)
            commands[item] = command
        point = self.visualRect(index).center() if keyboard else event.pos()
        target = QPersistentModelIndex(index)
        identity = self.cloud_folder_identity(path)

        def run(chosen):
            current = QModelIndex(target)
            if (chosen in commands and self.pane.folder_tree_path(current) == path
                    and self.cloud_folder_identity(path) == identity):
                self.folder_command(current, commands[chosen])

        menu.triggered.connect(run)
        menu.aboutToHide.connect(menu.deleteLater)
        menu.popup(self.viewport().mapToGlobal(point))

    def event(self, event):
        if event.type() in (QEvent.ShortcutOverride, QEvent.KeyPress):
            command = self.commands.get((event.key(), event.modifiers()))
            if sys.platform == 'linux' and (event.key(), event.modifiers()) == (Qt.Key_Delete, Qt.ShiftModifier):
                command = 'permanent'
            if command:
                event.accept()
                if event.type() == QEvent.KeyPress and not event.isAutoRepeat():
                    self.folder_command(self.currentIndex(), command)
                return True
        return super().event(event)

    def keyPressEvent(self, event):
        if self.model() is self.pane.cloud_tree and event.key() in (Qt.Key_Return, Qt.Key_Enter):
            self.pane.open_tree_folder(self.currentIndex())
            event.accept()
        else:
            super().keyPressEvent(event)

    def cloud_folder_identity(self, directory):
        if self.model() is self.pane.cloud_tree:
            return self.pane.cloud_tree.folder_identity(directory)
        return None

    def drop_target(self, point):
        if self.pane.archive:
            return None
        index = self.indexAt(point)
        if not self.viewport().rect().contains(point) or not index.isValid():
            return None
        if self.model() is self.pane.cloud_tree:
            if not self.pane.remote:
                return None
            path = self.pane.cloud_tree.path(index)
            from .cloud_targets import supports_readback
            folder = self.cloud_folder_identity(path) if path else None
            if path and supports_readback(self.pane.cloud_tree.profile) and not folder:
                return None
            return (path, self.visualRect(index).intersected(self.viewport().rect()), folder) if path else None
        model = self.pane.tree_model
        if not model.isDir(index) or model.fileInfo(index).isSymLink():
            return None
        return Path(model.filePath(index)), self.visualRect(index).intersected(self.viewport().rect()), None


class Pane(QFrame):
    def __init__(self, main, number, directory, start_directory=None, *, default_downloads=False):
        super().__init__()
        self.main, self.number = main, number
        self.directory, self.archive, self.prefix = Path(directory), None, ''
        self.archive_view = None
        self.archive_open = None
        self.archive_stamp = None
        self.navigation, self.nav_index = [], -1
        self.generation = 0
        self.default_downloads = default_downloads
        self.load_cancel = threading.Event()
        self.remote = False
        self.smb_thumbnail_mount = None
        self.smb_thumbnail_retries = set()
        self.setObjectName('pane')
        self.setProperty('side', str(number))
        layout = QVBoxLayout(self)
        layout.setContentsMargins(6, 6, 6, 6)
        layout.setSpacing(5)
        title_row = QHBoxLayout()
        self.title = QLabel()
        self.title.setTextFormat(Qt.PlainText)
        self.title.setObjectName('paneTitle')
        self.title.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Preferred)
        title_row.addWidget(self.title, 1)
        self.selected_label = QLabel()
        self.selected_label.setObjectName('muted')
        title_row.addWidget(self.selected_label)
        layout.addLayout(title_row)
        self.tabs = PaneTabs(main.settings, number, self.directory, start_directory,
                             root_label=main.connection_root_label)
        layout.addWidget(self.tabs)
        navigation = QHBoxLayout()
        self.back_button = QPushButton('‹')
        self.forward_button = QPushButton('›')
        self.up_button = QPushButton('↑')
        self.back_button.setObjectName('paneBack')
        self.forward_button.setObjectName('paneForward')
        for button, callback in [(self.back_button, lambda: self.travel(-1)),
                                 (self.forward_button, lambda: self.travel(1)),
                                 (self.up_button, self.up)]:
            button.setFixedSize(32, 32)
            button.clicked.connect(callback)
            navigation.addWidget(button)
        self.path_edit = LocationEdit()
        self.path_edit.setLayoutDirection(Qt.LeftToRight)
        self.path_edit.returnPressed.connect(self.navigate_text)
        self.path_edit.textEdited.connect(self.cancel_path_check)
        navigation.addWidget(self.path_edit, 1)
        from .connection_actions import populate
        self.connection_actions = QToolButton()
        self.connection_actions.setObjectName('paneConnectionActions')
        self.connection_actions.setPopupMode(QToolButton.InstantPopup)
        self.connection_actions.setFocusPolicy(Qt.StrongFocus)
        self.connection_menu = QMenu(self.connection_actions)
        self.connection_menu.aboutToShow.connect(lambda: populate(self.connection_menu, self))
        self.connection_actions.setMenu(self.connection_menu)
        self.connection_actions.hide()
        navigation.addWidget(self.connection_actions)
        self.path_check = None
        self.stop_path_check = QToolButton()
        self.stop_path_check.setText('✕')
        self.stop_path_check.setFocusPolicy(Qt.StrongFocus)
        self.stop_path_check.clicked.connect(self.abort_path_check)
        self.stop_path_check.hide()
        navigation.addWidget(self.stop_path_check)
        cancel_path_action = QAction(self.path_edit)
        cancel_path_action.setShortcut(QKeySequence('Esc'))
        cancel_path_action.setShortcutContext(Qt.WidgetShortcut)
        cancel_path_action.triggered.connect(self.abort_path_check)
        self.path_edit.addAction(cancel_path_action)
        layout.addLayout(navigation)
        splitter = QSplitter(Qt.Horizontal)
        splitter.setHandleWidth(6)
        self.tree_model = QFileSystemModel(self)
        # The system's generic directory icon avoids per-folder icon probes
        # while displaying network shares and sleeping disks in the tree.
        self.tree_model.setOption(QFileSystemModel.DontUseCustomDirectoryIcons)
        self.tree_model.setFilter(QDir.AllDirs | QDir.NoDotAndDotDot | (QDir.Hidden if main.hidden else QDir.Filter(0)))
        self.tree_model.setRootPath('' if os.name == 'nt' else '/')
        self.tree = FolderTree(self)
        # The Qt tree keeps its filename indentation and horizontal scroll origin in filesystem order.
        self.tree.setLayoutDirection(Qt.LeftToRight)
        self.tree.setMinimumSize(66, 58)
        self.cloud_tree = CloudFolderModel(self, self.tree)
        self.use_local_tree()
        self.tree.clicked.connect(self.open_tree_folder)
        self.tree.activated.connect(self.open_tree_folder)
        self.tree.expanded.connect(self.cloud_tree.load_branch)
        self.tree.collapsed.connect(self.cloud_tree.cancel_branch)
        self.tree_model.directoryLoaded.connect(self.tree_directory_loaded)
        self.tree.setTextElideMode(Qt.ElideNone)
        self.tree.header().setStretchLastSection(False)
        tree_area = QFrame()
        tree_area.setObjectName('paneSection')
        tree_layout = QVBoxLayout(tree_area)
        tree_layout.setContentsMargins(2, 2, 2, 2)
        tree_layout.setSpacing(2)
        self.tree_heading = QLabel()
        self.tree_heading.setObjectName('paneSectionHeading')
        tree_layout.addWidget(self.tree_heading)
        tree_layout.addWidget(self.tree)
        self.archive_tree = ArchiveTree(self)
        self.archive_tree.setLayoutDirection(Qt.LeftToRight)
        tree_layout.addWidget(self.archive_tree)
        splitter.addWidget(tree_area)
        right = QFrame()
        right.setObjectName('paneSection')
        right.setMinimumWidth(151)
        right_layout = QVBoxLayout(right)
        right_layout.setContentsMargins(2, 2, 2, 2)
        right_layout.setSpacing(4)
        self.files_heading = QLabel()
        self.files_heading.setObjectName('paneSectionHeading')
        right_layout.addWidget(self.files_heading)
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
        self.proxy = EntryFilter(self)
        self.proxy.setSourceModel(self.model)
        self.proxy.setFilterCaseSensitivity(Qt.CaseInsensitive)
        self.proxy.setFilterKeyColumn(0)
        self.filter.textChanged.connect(self.proxy.setFilterFixedString)
        self.filter.textChanged.connect(lambda _: self.selection_changed())
        self.table = FileTable(self)
        self.table.setMinimumSize(130, 69)
        self.table.setModel(self.proxy)
        self.table.configure_columns()
        self.table.sortByColumn(0, Qt.AscendingOrder)
        self.table.doubleClicked.connect(lambda index: self.open_entry(self.entry_at(index)))
        self.table.selectionModel().selectionChanged.connect(self.selection_changed)
        right_layout.addWidget(self.table)
        self.message = OptionalMessage()
        self.message.setObjectName('muted')
        right_layout.addWidget(self.message)
        self.thumbnail_status = OptionalMessage()
        self.thumbnail_status.setObjectName('muted')
        right_layout.addWidget(self.thumbnail_status)
        loading_row = QHBoxLayout()
        self.loading_bar = QProgressBar()
        self.loading_bar.setRange(0, 0)
        self.loading_bar.hide()
        self.stop_loading = QPushButton('✕')
        self.stop_loading.clicked.connect(self.cancel_loading)
        self.stop_loading.hide()
        self.retry_loading = QPushButton()
        self.retry_loading.clicked.connect(lambda: self.refresh(reconnect=True))
        self.retry_loading.hide()
        self.repair_loading = QPushButton()
        self.repair_loading.clicked.connect(self.manage_saved_connection)
        self.repair_loading.hide()
        loading_row.addWidget(self.loading_bar)
        loading_row.addWidget(self.stop_loading)
        loading_row.addWidget(self.retry_loading)
        loading_row.addWidget(self.repair_loading)
        right_layout.addLayout(loading_row)
        splitter.addWidget(right)
        splitter.setChildrenCollapsible(False)
        splitter.setStretchFactor(0, 1)
        splitter.setStretchFactor(1, 1)
        self.tree_splitter = splitter
        default_sizes = [196, 504]
        saved_sizes = main.settings.value(f'pane{number}_tree_sizes')
        if isinstance(saved_sizes, list) and len(saved_sizes) == 2:
            try:
                default_sizes = [max(145, int(saved_sizes[0])), max(220, int(saved_sizes[1]))]
            except (ValueError, TypeError):
                pass
        splitter.setSizes(default_sizes)
        splitter.splitterMoved.connect(lambda *_: main.settings.setValue(f'pane{number}_tree_sizes', splitter.sizes()))
        layout.addWidget(splitter, 1)
        self.watcher = QFileSystemWatcher(self)
        self.refresh_timer = QTimer(self)
        self.refresh_timer.setSingleShot(True)
        self.refresh_timer.setInterval(250)
        self.refresh_timer.timeout.connect(lambda: self.refresh() if not self.main.busy else None)
        self.watcher.directoryChanged.connect(lambda _: self.refresh_timer.start())
        if sys.platform == 'linux':
            self.setAcceptDrops(True)
        self.tabs.changed.connect(self.show_current_tab)
        self.show_current_tab()
        QApplication.instance().installEventFilter(self)

    def eventFilter(self, watched, event):
        # Native Wayland drags can reach the path editor before the pane.
        if (event.type() in (QEvent.DragEnter, QEvent.DragMove, QEvent.Drop, QEvent.DragLeave)
                and isinstance(watched, QWidget) and (watched is self or self.isAncestorOf(watched))
                and watched not in (self.table.viewport(), self.tree.viewport())):
            native = getattr(self.main, 'native_file_drag', None)
            if (native and native.get('source_pane') not in (None, self) and sys.platform == 'linux'):
                hover = self.table.drop_hover
                if event.type() == QEvent.DragLeave:
                    hover.leave(event)
                elif event.mimeData() is not native['mime'] or event.modifiers() & Qt.AltModifier:
                    hover.clear()
                    event.ignore()
                else:
                    handler = {QEvent.DragEnter: hover.enter, QEvent.DragMove: hover.move, QEvent.Drop: hover.drop}
                    handler[event.type()](event)
                return True
        # Include labels, empty margins, headers, scrollbars and later-created
        # children; focus in an editor must keep its normal editing behaviour.
        if (event.type() in (QEvent.MouseButtonPress, QEvent.MouseButtonDblClick, QEvent.FocusIn)
                and isinstance(watched, QWidget)
                and (watched is self or self.isAncestorOf(watched))
                and self in self.main.panes):
            if self.main.active is not self:
                self.main.activate(self)
            if event.type() != QEvent.FocusIn and watched.focusPolicy() == Qt.NoFocus:
                target = watched
                while target is not None and target is not self and target.focusPolicy() == Qt.NoFocus:
                    target = target.parentWidget()
                if target is None or target is self:
                    target = self.table
                target.setFocus(Qt.MouseFocusReason)
        return super().eventFilter(watched, event)

    def location(self):
        return (self.directory, self.archive, self.prefix)

    def location_text(self):
        archive = self.archive_view.origin if self.archive_view else self.archive
        return str(archive) + '!/' + self.prefix if archive else str(self.directory)

    def show_current_tab(self):
        tab = self.tabs.current()
        self.restoring_parent = None
        profile = self.main.saved_online_location(tab.directory)
        if sys.platform == 'linux' and profile and profile['kind'] == 'onedrive' and not tab.archive:
            from .external_cloud import root_for
            if tab.directory != root_for(self.main, profile):
                self.restoring_parent = tab.directory.parent
                self.model.replace([])
        self.navigation, self.nav_index = tab.navigation, tab.nav_index
        self.navigate(*tab.location(), remember=not self.navigation)
        self.table.horizontalScrollBar().setValue(0)
        self.table.verticalScrollBar().setValue(0)

    def leave_detached_mounts(self, contains):
        if self.path_check is not None and contains(self.path_check_directory):
            self.cancel_path_check()
        active_evicted = False
        for tab in self.tabs.tabs:
            evicted = tab.leave_detached_mounts(contains, Path.home())
            if tab is self.tabs.current():
                active_evicted = evicted
                self.nav_index = tab.nav_index
        self.tabs.refresh_titles()
        self.tabs.sync_controls()
        self.tabs.persist()
        if active_evicted:
            self.navigate(*self.tabs.current().location(), remember=False, activate=False, reconnect=False)
        else:
            self.update_navigation(self.main.connection_location(self.directory))
        return active_evicted

    def navigate(self, directory, archive=None, prefix='', remember=True, *, activate=True, reconnect=True,
                 select_name=None, history_index=None, view=None, prefetched=None, search_hit=None, tree_command=None):
        self.cancel_path_check()
        self.cancel_archive_open()
        directory = Path(os.path.abspath(directory))
        previous_directory, previous_archive, previous_prefix = self.location()
        previous_origin = self.archive_view.origin if self.archive_view else previous_archive
        tab = self.tabs.current()
        if archive:
            if view is None and tab.archive_view and archive in (tab.archive_view.path, tab.archive_view.origin):
                view = tab.archive_view
            if view is None:
                from .cloud_trash import location
                profile = location(self.main, archive)
                if profile is not None:
                    self.open_cloud_archive(archive, profile, prefix=prefix, remember=remember, activate=activate,
                                            history_index=history_index)
                    return
            else:
                archive = view.path
        self.archive_view = tab.archive_view = view
        if history_index is not None:
            self.nav_index = history_index
        self.return_selection = select_name
        self.return_search_hit = search_hit
        if select_name is None:
            if archive == previous_archive and archive and previous_prefix:
                old = PurePosixPath(previous_prefix.rstrip('/'))
                if old.parent == PurePosixPath(prefix or '.'):
                    self.return_selection = old.name
            elif previous_origin and not archive and directory == previous_origin.parent:
                self.return_selection = previous_origin.name
            elif not archive and not previous_archive and previous_directory != directory and previous_directory.parent == directory:
                self.return_selection = previous_directory.name
        if directory != tab.directory or archive:
            self.restoring_parent = None
        self.directory, self.archive, self.prefix = directory, archive, prefix
        if archive:
            self.archive_tree.prepare(archive)
        self.tree.setVisible(archive is None)
        self.archive_tree.setVisible(archive is not None)
        if remember:
            destination = (directory, view.origin if view else archive, prefix)
            if self.nav_index < 0 or self.navigation[self.nav_index] != destination:
                del self.navigation[self.nav_index + 1:]
                self.navigation.append(destination)
                self.nav_index = len(self.navigation) - 1
        tab.directory, tab.archive, tab.prefix = self.location()
        tab.nav_index = self.nav_index
        self.tabs.update_current()
        self.path_edit.set_path(self.location_text())
        self.main.activate(self if activate else self.main.active or self)
        self.filter.clear()
        if self.watcher.directories():
            self.watcher.removePaths(self.watcher.directories())
        self.remote = view is None and remote_location(directory)
        if not self.remote and view is None:
            self.watcher.addPath(str(directory))
        self.main.settings.setValue(f'pane{self.number}', str(directory))
        self.sync_tree()
        # Navigation may reconnect a missing mount, but entering a different
        # folder is not an explicit request to discard its cached thumbnails.
        self.refresh(reconnect=reconnect, prefetched=prefetched,
                     tree_command=tree_command,
                     reload_previews=reconnect and (directory == previous_directory or not self.remote))

    def set_loading_action_visible(self, button, visible):
        # Hiding the focused button lets Qt advance to the opposite pane.
        # Keep keyboard and subsequent folder handoffs in the current pane.
        if not visible and button.hasFocus() and self.main.active is self:
            self.table.setFocus(Qt.OtherFocusReason)
        button.setVisible(visible)

    def cancel_archive_open(self):
        if self.archive_open is not None:
            self.archive_open.set()
            self.archive_open = None
            self.loading_bar.setRange(0, 0)
            self.loading_bar.hide()
            self.set_loading_action_visible(self.stop_loading, False)

    def open_cloud_archive(self, path, profile, *, entry=None, prefix='', remember=True, activate=True,
                           history_index=None):
        from .archive_download import open_view
        from .cloud_trash import CHANGED
        from .online_ui import list_cloud

        self.cancel_archive_open()
        cancel = self.archive_open = threading.Event()
        self.load_cancel.set()
        self.generation += 1
        engine = self.main.engine.fork()
        engine.cancel = cancel
        hidden = self.main.hidden
        self.loading_bar.setRange(0, 0)
        self.loading_bar.show()
        self.stop_loading.show()
        self.set_loading_action_visible(self.retry_loading, False)
        self.set_loading_action_visible(self.repair_loading, False)
        self.message.setText(self.main.tr_key('loading') + ' · ' + path.name)

        def work():
            selected = entry
            if selected is None:
                rows = list_cloud(self.main, profile, path.parent, cancel)
                matches = [candidate for candidate in rows if candidate.name == path.name]
                if len(matches) != 1:
                    raise SafetyError(CHANGED)
                selected = matches[0]
                if selected.directory and not prefix:
                    return None, None
            view = open_view(self.main, profile, selected, engine)
            try:
                rows = archive_listing(view.path, prefix, hidden=hidden, cancel=cancel, expected=view.stamp)
                engine.check_cancel()
                return view, rows
            except Exception:
                view.cache.cleanup()
                raise

        def progress(metrics):
            if self.archive_open is cancel and metrics['bytes_total']:
                self.loading_bar.setRange(0, 100)
                self.loading_bar.setValue(min(99, metrics['bytes_done'] * 100 // metrics['bytes_total']))

        def ready(value, error):
            if self.archive_open is not cancel or self.main.closing:
                if value and value[0]:
                    value[0].cache.cleanup()
                return
            self.archive_open = None
            self.loading_bar.setRange(0, 0)
            self.loading_bar.hide()
            self.set_loading_action_visible(self.stop_loading, False)
            if error is not None:
                self.message.setText(str(error))
                return
            view, rows = value
            if view is None:
                self.navigate(path, remember=remember, activate=activate, history_index=history_index)
            else:
                self.navigate(path.parent, view.path, prefix, remember=remember, activate=activate,
                              history_index=history_index, view=view,
                              prefetched=rows if hidden == self.main.hidden else None)

        task = Task(work)
        engine.metrics_report = task.signals.metrics.emit
        task.signals.metrics.connect(progress, Qt.QueuedConnection)
        task.signals.result.connect(ready, Qt.QueuedConnection)
        self.main.start_background(task)

    def tree_directory_loaded(self, *_):
        if any(pane.table.file_drag or pane.tree.drop_hover.point is not None for pane in self.main.panes):
            return  # Loading a hovered folder must not scroll the tree away.
        self.sync_tree()

    def use_local_tree(self):
        if self.tree.model() is self.tree_model:
            return
        self.tree.drop_hover.clear()
        self.tree.setModel(self.tree_model)
        self.tree.setRootIndex(self.tree_model.index('' if os.name == 'nt' else '/'))
        self.tree.header().setSectionResizeMode(0, QHeaderView.ResizeToContents)
        for column in range(1, 4):
            self.tree.hideColumn(column)

    def folder_tree_path(self, index):
        if not index.isValid() or index.model() is not self.tree.model():
            return None
        if self.tree.model() is self.cloud_tree:
            return self.cloud_tree.path(index)
        value = self.tree_model.filePath(index)
        return Path(value) if value else None

    def open_tree_folder(self, index):
        path = self.folder_tree_path(index)
        if path and path != self.directory:
            self.navigate(path)

    def sync_cloud_tree(self):
        from .cloud_trash import location
        from .external_cloud import root_for

        profile = None if self.archive else location(self.main, self.directory)
        if profile is not None:
            self.cloud_tree.open(profile, root_for(self.main, profile))
        elif not self.archive and self.remote and (share := smb_tree_location(self.directory)):
            key, root = share
            label = next((row['name'] for row in self.main.integration_locations if row.get('path') == str(root)),
                         root.name)
            self.cloud_tree.open_share(key, root, label)
        else:
            self.use_local_tree()
            self.cloud_tree.leave()
            return False
        if self.tree.model() is not self.cloud_tree:
            self.tree.drop_hover.clear()
            self.tree.setModel(self.cloud_tree)
            self.tree.header().setSectionResizeMode(0, QHeaderView.ResizeToContents)
        target = self.restoring_parent or self.directory
        if self.cloud_tree.path(self.tree.currentIndex()) != target:
            self.cloud_tree.reveal(target)
        return True

    def sync_tree(self):
        if getattr(self.main, "closing", False) or self.sync_cloud_tree() or self.archive or self.remote:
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
        from .desktop import check_typed_path, typed_location
        from .cloud_trash import location

        if self.main.closing:
            return
        self.cancel_path_check()
        self.cancel_archive_open()
        self.main.activate(self)
        value = self.path_edit.text()
        self.path_edit.setText(self.location_text())
        try:
            path, archive, prefix = typed_location(value)
        except ValueError:
            self.main.status.setText(self.main.tr_key('path_invalid'))
            return

        # A previous cloud mount may finish in the background. Its old request
        # must no longer navigate this pane once the user has typed a new path.
        for destinations in getattr(self.main, 'online_destinations', {}).values():
            destinations.pop(self, None)
        if archive is not None and location(self.main, archive):
            self.navigate(archive.parent, archive, prefix)
            return
        cancel = self.path_check = threading.Event()
        self.path_check_directory = archive.parent if archive is not None else path
        self.stop_path_check.show()
        self.main.status.setText(self.main.tr_key('path_checking'))
        task = Task(lambda: check_typed_path(path, archive, cancel))

        def checked(result, error):
            if self.path_check is not cancel or self.main.closing:
                return
            self.cancel_path_check()
            active = self.main.active is self
            if error is not None:
                result = 'unavailable'
            if result == 'directory':
                self.navigate(path, activate=active)
            elif result == 'archive' and archive is not None:
                self.navigate(archive.parent, archive, prefix, activate=active)
            elif result == 'missing':
                directory = archive.parent if archive is not None else path
                if self.main.saved_online_location(directory) and not remote_location(directory):
                    self.navigate(directory, archive, prefix, activate=active)
                elif active:
                    self.main.status.setText(self.main.tr_key('path_missing'))
            elif active:
                self.main.status.setText(self.main.tr_key('path_' + result))

        task.signals.result.connect(checked, Qt.QueuedConnection)
        self.main.start_background(task)

    def cancel_path_check(self, *_):
        if self.path_check is None:
            return
        self.path_check.set()
        self.path_check = None
        self.path_check_directory = None
        self.stop_path_check.hide()
        if self.main.active is self and self.main.status.text() == self.main.tr_key('path_checking'):
            self.main.status.setText(self.main.tr_key('ready'))

    def abort_path_check(self):
        if self.path_check is None:
            return
        self.cancel_path_check()
        if self.main.active is self:
            self.main.status.setText(self.main.tr_key('path_cancelled'))

    def travel(self, delta):
        index = self.nav_index + delta
        if 0 <= index < len(self.navigation):
            self.navigate(*self.navigation[index], remember=False, history_index=index)

    def parent_folder(self, connection):
        parent = self.directory.parent
        if parent == self.directory or (connection and self.directory == connection[1]):
            return None
        return parent

    def update_navigation(self, connection):
        self.back_button.setEnabled(self.nav_index > 0)
        self.forward_button.setEnabled(self.nav_index + 1 < len(self.navigation))
        self.up_button.setEnabled(self.archive is not None or self.parent_folder(connection) is not None)
        self.connection_actions.setVisible(bool(connection and self.archive is None))
        item = self.archive_view.origin if self.archive_view else self.archive or self.directory
        label = connection_path_label(item, connection)
        if label and self.archive:
            label += '!/' + self.prefix
        self.path_edit.set_location_label(label)

    def up(self):
        if self.archive and self.prefix:
            prefix = str(PurePosixPath(self.prefix.rstrip('/')).parent)
            self.navigate(self.directory, self.archive, '' if prefix == '.' else prefix + '/')
        elif self.archive:
            self.navigate(self.directory if self.archive_view else self.archive.parent)
        elif parent := self.parent_folder(self.main.connection_location(self.directory)):
            self.navigate(parent)

    def cancel_loading(self):
        self.cancel_archive_open()
        self.load_cancel.set()
        self.generation += 1
        self.loading_bar.hide()
        self.set_loading_action_visible(self.stop_loading, False)
        self.retry_loading.show()
        self.set_loading_action_visible(self.repair_loading, False)
        self.message.setText(self.main.tr_key('tools_cancelled'))

    def manage_saved_connection(self):
        profile = self.main.saved_online_location(self.directory)
        if profile:
            self.main.edit_online_profile(profile)

    def show_connection_error(self, message, *, repair=False):
        self.loading_bar.hide()
        self.set_loading_action_visible(self.stop_loading, False)
        self.retry_loading.show()
        self.set_loading_action_visible(self.repair_loading, repair)
        self.message.setText(message)

    def expire_cloud_rows(self):
        expiry = getattr(self, 'cloud_rows_expire_at', None)
        if (expiry is not None and getattr(self, 'listed_location', None) == self.location()
                and time.monotonic() >= expiry):
            self.model.replace([])
            if self.tree.model() is self.cloud_tree:
                self.cloud_tree.set_folders(self.directory, ())
            self.listed_location = None
            self.cloud_rows_expire_at = None
            return True
        return False

    def refresh(self, automatic=False, *, reconnect=False, prefetched=None, reload_previews=None, retry_at=None,
                tree_command=None):
        if getattr(self.main, "closing", False) or self.archive_open is not None:
            return
        if not automatic:
            self.cloud_retry_count = 0
            self.smb_thumbnail_retries.clear()
        self.expire_cloud_rows()
        self.sync_cloud_tree()
        self.main.thumbnails.cancel_for_pane(self)
        self.load_cancel.set()
        self.load_cancel = threading.Event()
        cancel = self.load_cancel
        previous_generation = self.generation
        self.generation += 1
        generation = self.generation
        directory, archive, prefix = self.location()
        self.smb_thumbnail_mount = smb_mount_key(directory) if self.remote and archive is None else None
        view = self.archive_view
        hit = self.return_search_hit
        self.message.setText(self.main.tr_key('loading'))
        if getattr(self, 'listed_location', None) != self.location():
            self.model.replace([])
        self.loading_bar.show()
        self.stop_loading.show()
        self.set_loading_action_visible(self.retry_loading, False)
        self.set_loading_action_visible(self.repair_loading, False)
        saved_profile = None if view else self.main.saved_online_location(directory)
        if reload_previews is None:
            reload_previews = reconnect
        if archive is None and reload_previews:
            ftp_profile = saved_profile and saved_profile['kind'] in ('ftp', 'ftps', 'sftp')
            if ftp_profile or (self.remote and gvfs_ftp_location(directory)):
                # A server may preserve size and modification time on replace.
                # A requested reload must discard thumbnails of that listing.
                self.main.thumbnails.reload_directory(directory)
        if saved_profile:
            self.remote = remote_location(directory)
            if not self.remote:
                self.model.replace([])
                destinations = getattr(self.main, 'online_destinations', {})
                pending = destinations.get(saved_profile['id'], {}).get(self)
                is_reopening = pending and pending[0] == previous_generation and pending[2]
                if reconnect or is_reopening:
                    def remount():
                        if not self.main.closing and generation == self.generation:
                            self.main.open_online_profile(saved_profile, pane=self, saved_path=directory)
                    QTimer.singleShot(0, self, remount)
                else:
                    self.show_connection_error(self.main.tr_key('saved_location_disconnected'))
                return
        hidden = self.main.hidden
        profile = None
        if self.remote and not archive:
            from .cloud_config import CLOUD_KINDS
            from .external_cloud import root_for
            profile = next((dict(row) for row in self.main.online_profiles + self.main.external_cloud_profiles
                            if row['kind'] in CLOUD_KINDS and
                            (directory == root_for(self.main, row) or
                             root_for(self.main, row) in directory.parents)), None)
        started = time.monotonic()
        timer = QTimer(self)
        timer.setInterval(250)
        def waiting():
            if generation != self.generation:
                timer.stop()
                return
            elapsed = time.monotonic() - started
            self.message.setText(f'{self.main.tr_key("loading")} · {human_duration(elapsed, self.main.language)} · {"Cloud" if profile else "Netzwerk / Network"}')
            if elapsed >= (32 if profile else 17):
                self.cancel_loading()
                self.message.setText('Verbindung antwortet nicht rechtzeitig. Erneut laden oder anderen Ordner öffnen. / Connection timed out; retry or open another folder.')
                timer.stop()
        if self.remote:
            timer.timeout.connect(waiting)
            timer.start()
        remote = self.remote
        parent = self.restoring_parent
        confirmed = None

        def work():
            nonlocal confirmed
            if cancel.is_set():
                return []
            if prefetched is not None and (not profile or profile['kind'] not in ('pcloud', 'iclouddrive')):
                return prefetched
            if view is not None:
                return archive_listing(view.path, prefix, hidden=hidden, cancel=cancel, expected=view.stamp)
            if profile:
                from .online_ui import list_cloud
                from .cloud_listing import CloudRows
                options = {'retry_at': retry_at} if retry_at is not None else {}
                if parent is not None:
                    from .cloud_listing import CloudError
                    folders = list_cloud(self.main, profile, parent, cancel, **options)
                    if getattr(folders, 'warning', ''):
                        error = CloudError('Aktuelle Ordnerbestätigung ausstehend. / Waiting for current folder listing.', True)
                        error.retry_at = folders.retry_at
                        raise error
                    matches = [item for item in folders if item.name == directory.name]
                    if len(matches) != 1 or not matches[0].directory or matches[0].link:
                        raise CloudError('Gespeicherter Ordner fehlt. Pfad prüfen. / Saved folder missing. Check path.')
                    confirmed = folders
                    options = {}
                rows = prefetched if prefetched is not None else list_cloud(self.main, profile, directory, cancel, **options)
                entries = [entry for entry in rows if hidden or not entry.name.startswith('.')]
                if profile['kind'] == 'pcloud':
                    from .pcloud_batch_rename import thumbnail_revisions
                    entries = thumbnail_revisions(self.main, profile, directory, entries, cancel)
                elif profile['kind'] == 'iclouddrive':
                    from .icloud_batch_rename import capture_versions
                    entries = capture_versions(self.main, profile, directory, entries, cancel)
                return CloudRows(entries,
                                 getattr(rows, 'warning', ''), retry_at=getattr(rows, 'retry_at', None),
                                 expires_at=getattr(rows, 'expires_at', None))
            if archive:
                return archive_listing(archive, prefix, hidden=hidden, cancel=cancel)
            rows = listing(directory, hidden, cancel=cancel)
            if isinstance(hit, Entry):
                from .commander_tools import capture_search_stamp
                entry = next((entry for entry in rows if entry.path == hit.path), None)
                if entry and hit.folder_stamp and entry.directory and not (entry.link or entry.error):
                    from .filesystem import folder_version
                    entry.folder_stamp = folder_version(entry.path)
                elif entry and hit.file_stamp and not (entry.file_stamp or entry.directory or entry.link or entry.error):
                    capture_search_stamp(entry, cancel, remote=remote)
            return rows
        task = Task(work)
        def done(entries, error):
            nonlocal view
            # The result connection can outlive its worker. Existing entries
            # and in-flight operations own the snapshot after listing finishes.
            snapshot, view = view, None
            timer.stop()
            timer.deleteLater()
            if generation != self.generation:
                return
            self.loading_bar.hide()
            self.set_loading_action_visible(self.stop_loading, False)
            # An XDG default can name a directory that was never created.
            # Use the first asynchronous listing instead of probing on the UI thread.
            if (self.default_downloads and generation == 1 and not remote and not archive
                    and isinstance(error, (FileNotFoundError, NotADirectoryError)) and directory != Path.home()):
                self.navigation[self.nav_index] = (Path.home(), None, '')
                self.navigate(Path.home(), remember=False, activate=False, reconnect=False)
                return
            if confirmed is not None:
                self.restoring_parent = None
                if self.tree.model() is self.cloud_tree:
                    self.cloud_tree.set_folders(parent, confirmed)
                    self.cloud_tree.reveal(directory)
            warning = getattr(entries, 'warning', '')
            if error:
                self.expire_cloud_rows()
            expiry = getattr(entries, 'expires_at', None)
            listing_retry_at = getattr(entries, 'retry_at', None)
            expired_message = self.main.tr_key('cloud_list_expired')
            if warning and expiry is not None and time.monotonic() >= expiry:
                entries = []
                warning = expired_message
            retryable = bool(getattr(error, 'retryable', False) or warning)
            self.set_loading_action_visible(self.retry_loading, bool(error or warning))
            self.set_loading_action_visible(self.repair_loading, bool(getattr(error, 'authentication', False) and saved_profile))
            preserved = bool(error and retryable and getattr(self, 'listed_location', None) == self.location())
            same_location = not hit and getattr(self, 'listed_location', None) == self.location()
            selected = {(str(entry.path), entry.member) for entry in self.selected()} if same_location else set()
            current = self.entry_at(self.table.currentIndex()) if same_location else None
            current_key = (str(current.path), current.member) if current else None
            if not preserved:
                if snapshot is not None and entries:
                    for entry in entries:
                        entry.archive_view = snapshot
                self.model.replace(entries or [])
            self.archive_stamp = getattr(entries, 'stamp', None)
            if archive:
                if error or self.archive_stamp is None:
                    self.archive_tree.clear()
                else:
                    self.archive_tree.reveal(archive, entries, prefix, hidden)
            elif self.tree.model() is self.cloud_tree:
                if getattr(error, 'authentication', False):
                    self.cloud_tree.invalidate_listing()
                    self.listed_location = None
                    self.cloud_rows_expire_at = None
                elif not error:
                    self.cloud_tree.set_folders(directory, entries if entries is not None else ())
            changed_hit = False
            if not error:
                self.listed_location = (directory, archive, prefix)
                self.cloud_rows_expire_at = expiry
                rows_to_restore = enumerate(self.model.entries) if selected or current_key is not None else ()
                for row, entry in rows_to_restore:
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
                if name and not (hit and warning):
                    matches = [(row, entry) for row, entry in enumerate(self.model.entries) if entry.name == name]
                    if hit:
                        from .cloud_tools import CloudEntry, matches_hit
                        entry = matches[0][1] if len(matches) == 1 else None
                        if isinstance(hit, CloudEntry):
                            changed_hit = entry is None or not matches_hit(self.main, entry, hit)
                        else:
                            changed_hit = (entry is None or entry.path != hit.path or
                                           (entry.folder_stamp, entry.file_stamp) != (hit.folder_stamp, hit.file_stamp))
                    if matches and not changed_hit:
                        index = self.proxy.mapFromSource(self.model.index(matches[0][0], 0))
                        if index.isValid():
                            self.table.selectionModel().setCurrentIndex(
                                index, QItemSelectionModel.ClearAndSelect | QItemSelectionModel.Rows)
                            self.table.scrollTo(index)
                    self.return_selection = None
                    self.return_search_hit = None
            message = str(error) if error else warning or (self.main.tr_key('empty') if not entries else '')
            if changed_hit:
                if isinstance(hit, CloudEntry):
                    from .cloud_trash import CHANGED
                    message = CHANGED
                else:
                    message = self.main.tr_key('tools_search_folder_changed' if hit.directory else 'tools_search_file_changed')
                if self.main.active is self:
                    self.main.status.setText(message)
            if preserved and self.model.entries:
                message = self.main.tr_key('cloud_list_previous') + ' · ' + message
            self.message.setText(message)
            self.selection_changed()
            if tree_command and not (error or warning or cancel.is_set()):
                self.run_tree_command(*tree_command)
            if profile and retryable and self.cloud_retry_count < 3 and not cancel.is_set():
                self.cloud_retry_count += 1
                shared_deadline = getattr(error, 'retry_at', None) if error else listing_retry_at
                deadline = shared_deadline if shared_deadline is not None else time.monotonic() + self.cloud_retry_count * 10

                def update_retry_countdown():
                    nonlocal message
                    if generation != self.generation or cancel.is_set() or self.main.closing:
                        return
                    if self.expire_cloud_rows():
                        message = expired_message
                    remaining = deadline - time.monotonic()
                    if remaining <= 0:
                        self.refresh(automatic=True, retry_at=shared_deadline)
                        return
                    seconds = ceil(remaining)
                    retry = self.main.tr_key('cloud_list_retry').format(seconds=seconds)
                    self.message.setText(message + ' · ' + retry)
                    next_tick = remaining - (seconds - 1)
                    QTimer.singleShot(max(1, ceil(next_tick * 1000)), self, update_retry_countdown)

                update_retry_countdown()
            elif profile and retryable and (warning or preserved):
                # The retry budget can run out before the cached listing expires.
                def expire_after_retries():
                    if generation != self.generation or cancel.is_set() or self.main.closing:
                        return
                    expires = getattr(self, 'cloud_rows_expire_at', None)
                    if expires is None or self.listed_location != self.location():
                        return
                    if self.expire_cloud_rows():
                        self.message.setText(self.main.tr_key('cloud_list_expired'))
                        return
                    remaining = expires - time.monotonic()
                    QTimer.singleShot(max(1, ceil(remaining * 1000)), self, expire_after_retries)

                expire_after_retries()
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def run_tree_command(self, path, command, identity):
        main = self.main
        if main.active is not self or main.closing or (main.busy and not main.operation_running):
            return
        if self.tree.model() is self.cloud_tree:
            from .cloud_targets import key
            name = key(path.name)
            matches = [entry for entry in self.model.entries if key(entry.name) == name]
        else:
            matches = [entry for entry in self.model.entries if entry.path == path]
        selected = self.selected()
        entry = matches[0] if len(matches) == 1 else None
        current_connection = main.connection_location(path) if identity else None
        if (entry is None or entry.path != path or selected != [entry] or not entry.directory or entry.error
                or (identity and (not current_connection or not entry.cloud_stamp
                                  or (current_connection[0]['id'], entry.cloud_stamp[1]) != identity))):
            main.status.setText(main.tr_key('tree_folder_changed'))
            return
        self.table.setFocus(Qt.OtherFocusReason)
        if command == 'permanent':
            main.trash_selected(immediate=True)
        else:
            main.actions[command].trigger()

    def retry_smb_thumbnail(self, path, generation):
        if generation != self.generation or path in self.smb_thumbnail_retries:
            return
        # Some servers continue returning the same stale metadata on re-list.
        # Give this entry one automatic retry before requiring a fresh user action.
        self.smb_thumbnail_retries.add(path)
        self.refresh(automatic=True)

    def entry_at(self, index):
        if not index.isValid():
            return None
        return self.model.entries[self.proxy.mapToSource(index).row()]

    def selected(self):
        return [self.entry_at(index) for index in self.table.selectionModel().selectedRows()]

    def selection_changed(self, *args):
        selected = self.selected()
        filtered = bool(self.filter.text())
        total, shown = self.model.rowCount(), self.proxy.rowCount()
        self.filter_hint.setVisible(filtered)
        self.clear_filter.setVisible(filtered)
        self.filter_hint.setText(self.main.tr_key('filter_count').format(shown=shown, total=total) if shown else
                                 self.main.tr_key('filter_no_matches'))
        selection_count = self.main.tr_key('selected_count').format(count=len(selected))
        self.selected_label.setText(f'{selection_count}  ·  {shown} {self.main.tr_key("items")}')
        if self.main.active is self:
            self.main.update_context_actions()

    def open_entry(self, entry):
        if not entry:
            return
        self.cancel_archive_open()
        self.main.activate(self)
        if entry.error:
            self.message.setText(entry.error)
            return
        if entry.member:
            if entry.directory:
                self.navigate(self.directory, self.archive, entry.member)
            else:
                self.main.open_entry(entry)
        elif entry.directory:
            self.navigate(entry.path)
        elif not entry.google_native and is_archive(entry.path):
            from .cloud_trash import location
            profile = location(self.main, entry.path)
            if profile is not None:
                self.open_cloud_archive(entry.path, profile, entry=entry)
            else:
                self.navigate(entry.path.parent, entry.path)
        else:
            self.main.open_entry(entry)

    def retranslate(self):
        rtl = self.main.language == 'ar'
        self.back_button.setText('›' if rtl else '‹')
        self.forward_button.setText('‹' if rtl else '›')
        self.path_edit.setAccessibleName(self.main.tr_key('path_label'))
        self.connection_actions.setText(self.main.tr_key('connection_actions'))
        self.connection_actions.setAccessibleName(self.main.tr_key('connection_actions'))
        for button, key, shortcut in [(self.back_button, 'path_back', 'Alt+Left'),
                                      (self.forward_button, 'path_forward', 'Alt+Right'),
                                      (self.up_button, 'path_up', 'Alt+Up')]:
            label = self.main.tr_key(key)
            button.setAccessibleName(label)
            button.setToolTip(f'{label} ({QKeySequence(shortcut).toString(QKeySequence.NativeText)})')
        self.stop_loading.setAccessibleName(self.main.tr_key('cancel_loading'))
        self.stop_loading.setToolTip(self.main.tr_key('cancel_loading'))
        self.retry_loading.setText(self.main.tr_key('media_retry'))
        self.repair_loading.setText(self.main.tr_key('manage_saved_connection'))
        self.stop_path_check.setAccessibleName(self.main.tr_key('path_cancel'))
        self.stop_path_check.setToolTip(self.main.tr_key('path_cancel'))
        self.tree_heading.setText(self.main.tr_key('tree'))
        self.archive_tree.setAccessibleName(self.main.tr_key('archive_folders'))
        self.files_heading.setText(self.main.tr_key('files'))
        self.filter.setPlaceholderText(self.main.tr_key('filter'))
        de = self.main.language == 'de'
        self.tabs.retranslate(self.main.language)
        if self.main.language in ('de', 'en'):
            self.filter.setAccessibleName('Dateien im aktuellen Ordner filtern' if de else 'Filter files in this folder')
            self.filter.setToolTip('Filtert nur diese Liste. Strg+F sucht auch in Unterordnern. Esc löscht den Filter.' if de else
                                   'Filters this list only. Ctrl+F also searches subfolders. Esc clears the filter.')
        else:
            self.filter.setAccessibleName(self.main.tr_key('filter'))
            self.filter.setToolTip(self.main.tr_key('filter'))
        self.clear_filter.setText(self.main.tr_key('clear_filter'))
        self.model.headerDataChanged.emit(Qt.Horizontal, 0, 3)
        self.selection_changed()


def needs_scrollable_prompt(parent, message, names=()):
    if sys.platform != 'linux':
        return False
    screen = parent.screen().availableGeometry()
    # Reserve room for window decorations, the question icon and fixed buttons.
    width = max(160, min(480, screen.width() - 160))
    height = screen.height() - 170 - (200 if len(names) > 6 else 0)
    metrics = parent.fontMetrics()
    if any(metrics.horizontalAdvance(name) > width for name in names):
        return True
    bounds = metrics.boundingRect(0, 0, width, screen.height(), Qt.TextWordWrap, message)
    return bounds.width() > width or bounds.height() > height


def confirm_scrollable_removal(parent, title, message, cancel_label):
    from PySide6.QtWidgets import QDialogButtonBox, QPlainTextEdit

    dialog = QDialog(parent)
    dialog.setWindowTitle(title)
    dialog.setObjectName('ScrollableRemoval')
    size_desktop_dialog(dialog, 620, 450)
    layout = QVBoxLayout(dialog)
    body = QPlainTextEdit(dialog)
    body.setReadOnly(True)
    body.setTextInteractionFlags(Qt.TextSelectableByMouse | Qt.TextSelectableByKeyboard)
    body.setTabChangesFocus(True)
    body.setPlainText(message)
    layout.addWidget(body)
    buttons = QDialogButtonBox(QDialogButtonBox.Yes | QDialogButtonBox.Cancel)
    confirm = buttons.button(QDialogButtonBox.Yes)
    confirm.setText(title)
    confirm.setAutoDefault(False)
    cancel = buttons.button(QDialogButtonBox.Cancel)
    cancel.setText(cancel_label)
    cancel.setAutoDefault(False)
    cancel.setDefault(True)
    buttons.accepted.connect(dialog.accept)
    buttons.rejected.connect(dialog.reject)
    layout.addWidget(buttons)
    cancel.setFocus()
    try:
        return dialog.exec() == QDialog.Accepted
    finally:
        dialog.deleteLater()


class TransferConflictDialog(QMessageBox):
    def keyPressEvent(self, event):
        # A Wayland move drop can open this dialog with Shift still active.
        if event.key() == Qt.Key_Escape and event.modifiers() == Qt.ShiftModifier:
            self.escapeButton().click()
            return
        super().keyPressEvent(event)


class MainWindow(QMainWindow):
    operation_finished = Signal(object)

    def __init__(self, state_dir, left=None, right=None):
        super().__init__()
        self.state_dir = Path(state_dir)
        self.engine = FileEngine(self.state_dir)
        self.drive_clipboard = DriveClipboard(self)
        self.settings = QSettings(str(self.state_dir / 'settings.ini'), QSettings.IniFormat)
        self.location_preferences = load_preferences(self.settings.value('locations', '[]'))
        self.opening_network_location = False
        self.failed_network_locations = set()
        self.place_order = load_order(self.settings.value('place_order', '[]'))
        try:
            profiles = json.loads(self.settings.value('online_profiles', '[]'))
            self.online_profiles = [row for row in profiles if isinstance(row, dict) and isinstance(row.get('id'), str) and row['id'].startswith('oc_') and row['id'][3:].isalnum() and isinstance(row.get('name'), str)] if isinstance(profiles, list) else []
        except (TypeError, ValueError):
            self.online_profiles = []
        self.external_cloud_profiles = []
        saved_language = self.settings.value('language', '', type=str)
        self.language_preference = language_preference(saved_language)
        self.language = interface_language(self.language_preference)
        self.dark = self.settings.value('dark', True, type=bool)
        self.hidden = self.settings.value('hidden', False, type=bool)
        self.busy = False
        self.operation_running = False
        self.operation_queue = []
        self.pending_transfer_checks = set()
        self.cancellable_transfer_checks = {}
        self.integration_revision = 0
        self.disconnecting_device = False
        self.active_transfer_id = None
        self.transfers_paused = False
        self.cancel_requested = False
        self.closing = False
        self.active = None
        self.detached_cloud_sessions = {}
        self.panes = []
        self.tasks = set()
        self.document_reads = set()
        self.pool = QThreadPool(self)
        self.pool.setMaxThreadCount(4)
        self.operation_pool = QThreadPool(self)
        self.operation_pool.setMaxThreadCount(1)
        self.thumbnails = ThumbnailCache(self)
        from .platform_support import PLATFORM_NAME, WINDOWS
        self.setWindowTitle(f'OpenCommander · {PLATFORM_NAME} {__version__}')
        self.resize(1440, 880)
        self.setMinimumSize(560, 320)
        icon = Path(__file__).resolve().parent / 'assets' / 'opencommander.png'
        self.setWindowIcon(QIcon(str(icon)))
        central = QWidget()
        central.setObjectName('scrollBody')
        layout = QVBoxLayout(central)
        layout.setContentsMargins(9, 6, 9, 6)
        layout.setSpacing(5)
        self.main_scroll = QScrollArea()
        self.main_scroll.setObjectName('mainScroll')
        self.main_scroll.setWidgetResizable(True)
        self.main_scroll.setWidget(central)
        self.setCentralWidget(self.main_scroll)
        top_bar = QFrame()
        top_bar.setObjectName('topBar')
        top_layout = QVBoxLayout(top_bar)
        top_layout.setContentsMargins(9, 6, 9, 6)
        top_layout.setSpacing(6)
        layout.addWidget(top_bar)
        header = QHBoxLayout()
        brand = QLabel('OpenCommander')
        brand.setObjectName('brand')
        header.addWidget(brand)
        header_actions = ActionRow(align_right=True)
        header.addLayout(header_actions, 1)
        self.mode = ModeToggle()
        header_actions.addWidget(self.mode)
        self.help_button = QToolButton()
        header_actions.addWidget(self.help_button)
        self.location_settings_button = QPushButton()
        self.location_settings_button.clicked.connect(self.location_settings)
        header_actions.addWidget(self.location_settings_button)
        self.transfer_button = QPushButton()
        self.transfer_button.clicked.connect(self.toggle_transfer_panel)
        header_actions.addWidget(self.transfer_button)
        self.connections_button = QPushButton()
        self.connections_button.clicked.connect(self.connections)
        header_actions.addWidget(self.connections_button)
        settings_action = QAction(self)
        settings_action.setShortcut(QKeySequence('Ctrl+,'))
        settings_action.triggered.connect(self.location_settings)
        self.addAction(settings_action)
        top_layout.addLayout(header)
        self.actions = {}
        callbacks = {
            'copy': (lambda: self.transfer(False), 'F5'), 'move': (lambda: self.transfer(True), 'F6'),
            'rename': (self.rename_selected, 'F2'), 'trash': (self.trash_selected, 'Delete'),
            'duplicate': (self.duplicate_selected, 'Ctrl+D'),
            'zip': (self.zip_selected, ''), 'extract': (self.extract_selected, ''),
            'undo': (self.undo, 'Ctrl+Z'), 'new_folder': (self.new_folder, 'Ctrl+Shift+N'),
            'new_file': (self.new_file, 'Ctrl+Alt+N'),
            'open_with': (self.open_with_selected, ''),
            'open': (self.open_selected, 'Ctrl+O'), 'preview': (self.preview_selected, 'Ctrl+Y'),
            'refresh': (lambda: self.refresh_all(reconnect=True), 'Ctrl+R'), 'hidden': (self.toggle_hidden, ('Ctrl+H', 'Ctrl+Shift+.')),
            'folder': (self.choose_folder, 'Ctrl+Shift+O'), 'history': (self.toggle_history, ''),
            'search': (lambda: self.show_tools('search'), 'Ctrl+F'),
            'compare': (lambda: self.show_tools('compare'), 'Ctrl+Alt+C'),
            'drawing_title': (self.show_drawing_compare, 'Ctrl+Alt+D'),
            'multi_rename': (lambda: self.show_tools('rename'), 'Ctrl+Shift+M'),
            'help': (self.help, 'F1'), 'info': (self.info, 'Ctrl+I'),
        }
        for key, (callback, shortcut) in callbacks.items():
            action = QAction(self)
            if isinstance(shortcut, tuple):
                action.setShortcuts([QKeySequence(sequence) for sequence in shortcut])
            elif shortcut:
                action.setShortcut(QKeySequence(shortcut))
            action.triggered.connect(callback)
            self.actions[key] = action
            self.addAction(action)
        self.actions['hidden'].setCheckable(True)
        self.actions['hidden'].setChecked(self.hidden)
        self.help_button.setDefaultAction(self.actions['help'])
        self.help_button.setFocusPolicy(Qt.StrongFocus)
        self.toolbar = QWidget()
        self.toolbar.setObjectName('actionToolbar')
        toolbar_row = ActionRow()
        self.toolbar.setLayout(toolbar_row)
        for key in ('rename', 'new_folder', 'trash', 'zip', 'extract', 'preview', 'undo', 'history', 'search'):
            if key == 'new_folder':
                button = QPushButton('Neu' if self.language == 'de' else 'New')
                new_menu = QMenu(button)
                new_menu.addAction(self.actions['new_folder'])
                new_menu.addAction(self.actions['new_file'])
                button.setMenu(new_menu)
                self.new_menu_button = button
            else:
                button = QToolButton()
                button.setDefaultAction(self.actions[key])
                button.setFocusPolicy(Qt.StrongFocus)
                if key == 'extract':
                    action = self.actions[key]
                    action.changed.connect(lambda button=button: button.setVisible(self.actions['extract'].isVisible()))
            button.setProperty('actionKind', key)
            toolbar_row.addWidget(button)
        tools_button = QPushButton('Werkzeuge' if self.language == 'de' else 'Tools')
        tools_menu = QMenu(tools_button)
        tools_menu.addAction(self.actions['compare'])
        tools_menu.addAction(self.actions['drawing_title'])
        tools_menu.addAction(self.actions['multi_rename'])
        tools_button.setMenu(tools_menu)
        tools_button.setProperty('actionKind', 'tools')
        toolbar_row.addWidget(tools_button)
        self.tools_button = tools_button
        self.hidden_checkbox = QCheckBox()
        self.hidden_checkbox.setChecked(self.hidden)
        self.hidden_checkbox.clicked.connect(self.toggle_hidden)
        toolbar_row.addWidget(self.hidden_checkbox)
        top_layout.addWidget(self.toolbar)
        places_strip = QFrame()
        places_strip.setObjectName('placesStrip')
        places_row = QHBoxLayout(places_strip)
        places_row.setContentsMargins(7, 2, 5, 2)
        places_row.setSpacing(5)
        self.places_label = QLabel()
        self.places_label.setObjectName('placesHeading')
        places_row.addWidget(self.places_label)
        self.places = QHBoxLayout()
        self.places.setContentsMargins(3, 3, 3, 3)
        self.places.setSpacing(6)
        places_widget = QWidget()
        places_widget.setObjectName('places')
        places_widget.setLayout(self.places)
        self.places_scroll = QScrollArea()
        self.places_scroll.setObjectName('placesScroll')
        self.places_scroll.setWidgetResizable(True)
        self.places_scroll.setVerticalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.places_scroll.setWidget(places_widget)
        self.places_scroll.setFixedHeight(52)
        places_row.addWidget(self.places_scroll, 1)
        self.places_manage = QPushButton('+')
        self.places_manage.setFixedWidth(32)
        self.places_manage.clicked.connect(self.location_settings)
        places_row.addWidget(self.places_manage, 0, Qt.AlignVCenter)
        layout.addWidget(places_strip)
        self.integration_locations = []
        self.known_mounts = []
        self.integration_scanning = False
        self.integration_timer = QTimer(self)
        self.integration_timer.timeout.connect(self.scan_integrations)
        self.integration_timer.start(5000)
        QTimer.singleShot(0, self.scan_integrations)
        split = QSplitter(Qt.Horizontal)
        split.setHandleWidth(7)
        downloads = Path(QStandardPaths.writableLocation(QStandardPaths.DownloadLocation))
        from .platform_support import root_directory
        use_downloads = (sys.platform == 'linux' and right is None and downloads.is_absolute()
                         and not self.settings.contains('pane2') and not self.settings.contains('pane2_tabs_v1'))
        defaults = [left or self.settings.value('pane1', str(root_directory())),
                    right or self.settings.value('pane2', str(downloads if downloads.is_absolute() else Path.home()))]
        for index, (path, start_directory) in enumerate(zip(defaults, (left, right)), 1):
            pane = Pane(self, index, Path(path), start_directory, default_downloads=index == 2 and use_downloads)
            self.panes.append(pane)
            split.addWidget(pane)
        split.setSizes([700, 700])
        self.content_splitter = QSplitter(Qt.Vertical)
        self.content_splitter.setObjectName('fileTransferSplitter')
        self.content_splitter.setHandleWidth(8)
        self.content_splitter.setChildrenCollapsible(False)
        self.content_splitter.addWidget(split)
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
        self.status.setObjectName('muted')
        self.status.setTextFormat(Qt.PlainText)
        self.status.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Preferred)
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
        self.cancel_check_button = QPushButton()
        self.cancel_check_button.clicked.connect(self.cancel_transfer_check)
        self.cancel_check_button.hide()
        footer.addWidget(self.cancel_check_button)
        self.retry_transfer_storage_button = QPushButton()
        self.retry_transfer_storage_button.clicked.connect(self.retry_transfer_storage)
        self.retry_transfer_storage_button.setVisible(self.engine.transfers.error is not None)
        footer.addWidget(self.retry_transfer_storage_button)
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
        footer.addWidget(self.progress)
        footer.addWidget(self.cancel_button)
        layout.addLayout(footer)
        from .transfers_ui import TransferOverview
        self.transfers = TransferOverview(self)
        transfer_layout.insertWidget(0, self.transfers)
        self.history_dock = QDockWidget(self)
        from .history_ui import HistoryPanel
        self.history_panel = HistoryPanel(self)
        self.history_dock.setFeatures(QDockWidget.DockWidgetClosable)
        self.history_dock.setMinimumWidth(380)
        self.history_dock.setMinimumHeight(196)
        self.history_dock.visibilityChanged.connect(self.history_visibility_changed)
        self.history_dock.setWidget(self.history_panel)
        self.addDockWidget(Qt.BottomDockWidgetArea, self.history_dock)
        self.history_dock.hide()
        # File-list shortcuts must not intercept text editing keys.
        self.actions['duplicate'].setShortcutContext(Qt.WidgetShortcut)
        for pane in self.panes:
            pane.table.addAction(self.actions['duplicate'])
            if sys.platform == 'linux':
                erase = QAction(pane.table)
                erase.setShortcut(QKeySequence('Shift+Delete'))
                erase.setShortcutContext(Qt.WidgetShortcut)
                erase.triggered.connect(lambda: self.trash_selected(immediate=True))
                pane.table.addAction(erase)
            for sequence, callback in [('Ctrl+C', lambda: self.copy_clipboard(False)),
                ('Ctrl+X', lambda: self.copy_clipboard(True)), ('Ctrl+V', self.paste_clipboard),
                ('Ctrl+A', pane.table.selectAll), ('Ctrl+Delete', self.actions['trash'].trigger),
                ('Ctrl+Down', self.actions['open'].trigger), ('Ctrl+Up', pane.up)]:
                action = QAction(pane.table)
                action.setShortcut(QKeySequence(sequence))
                action.setShortcutContext(Qt.WidgetShortcut)
                action.triggered.connect(callback)
                pane.table.addAction(action)
        for sequence, callback in [('Ctrl+L', self.focus_path), ('Ctrl+Shift+G', self.focus_path),
             ('Ctrl+K', self.connect_to_server), ('Ctrl+Shift+T', self.transfers.focus_panel),
             ('Alt+Up', lambda: self.active.up()),
             ('Alt+Left', lambda: self.active.travel(-1)), ('Alt+Right', lambda: self.active.travel(1)),
             ('Ctrl+[', lambda: self.active.travel(-1)), ('Ctrl+]', lambda: self.active.travel(1)),
             ('Ctrl+T', lambda: self.active.tabs.open()), ('Ctrl+W', lambda: self.active.tabs.close_current()),
             ('Ctrl+Shift+Tab', lambda: self.active.tabs.advance(-1)), ('Ctrl+Tab', lambda: self.active.tabs.advance(1)),
             ('Ctrl+Shift+[', lambda: self.active.tabs.advance(-1)), ('Ctrl+Shift+]', lambda: self.active.tabs.advance(1)),
             ('Ctrl+Shift+C', self.open_computer_root),
             ('Ctrl+Shift+H', lambda: self.active.navigate(Path.home())),
             ('Ctrl+Shift+D', lambda: self.open_standard_folder(QStandardPaths.DesktopLocation)),
             ('Ctrl+Alt+O', lambda: self.open_standard_folder(QStandardPaths.DocumentsLocation)),
             ('Ctrl+Alt+L', lambda: self.open_standard_folder(QStandardPaths.DownloadLocation))]:
            action = QAction(self)
            action.setShortcut(QKeySequence(sequence))
            action.triggered.connect(callback)
            self.addAction(action)
        self.retranslate()
        self.apply_theme()
        self.activate(self.panes[0])
        if sys.platform == 'linux':
            self.active.table.setFocus(Qt.OtherFocusReason)
        self.status.setText(self.tr_key('ready'))
        saved_geometry = self.settings.value('geometry')
        if saved_geometry is not None:
            self.restoreGeometry(saved_geometry)
        if not WINDOWS and not (self.isMaximized() or self.isFullScreen()):
            self.resize(desktop_window_size(self.screen(), self.width(), self.height()))
        self.reload_history()
        self.history_dock.setVisible(self.settings.value('history_visible', False, type=bool))
        if self.engine.load_error:
            self.status.setText(self.engine.load_error)
        if self.engine.transfers.error:
            self.status.setText(self.engine.transfers.error)
        else:
            QTimer.singleShot(0, lambda: self.resume_saved_transfers(automatic=True))

    def tr_key(self, key):
        return text(self.language, key)

    def connection_location(self, directory):
        from .external_cloud import root_for
        roots = ((profile, root_for(self, profile)) for profile in (*self.online_profiles, *self.external_cloud_profiles))
        return max(((profile, root) for profile, root in roots if directory.is_relative_to(root)),
                   key=lambda connection: len(connection[1].parts), default=None)

    def connection_root_label(self, directory):
        connection = self.connection_location(directory)
        if connection and directory == connection[1]:
            return connection[0]['name']
        return None

    def activate(self, pane):
        from .integrations import ntfs_mount_message

        self.active = pane
        for p in self.panes:
            is_active = p is pane
            if p.property('activePane') != is_active:
                p.setProperty('activePane', is_active)
                p.style().unpolish(p)
                p.style().polish(p)
            accent = ('#6caaff' if p.number == 1 else '#60c69d') if self.dark else ('#1e66c1' if p.number == 1 else '#1f8a5b')
            active = '  •  ' + self.tr_key('active') if p == pane else ''
            connection = self.connection_location(p.directory)
            device = max((row for row in self.integration_locations if row.get('path') and
                          p.directory.is_relative_to(row['path'])), key=lambda row: len(row['path']), default=None)
            name = connection[0]['name'] if connection else device['name'] if device else ''
            mode = ntfs_mount_message(device, self.language) if device and not connection else ''
            place = '  ·  ' + name if name else ''
            on_left = (p.number == 1) != (self.layoutDirection() == Qt.RightToLeft)
            p.title.setText(self.tr_key('left' if on_left else 'right') + place + active + ('  ·  ' + mode if mode else ''))
            p.title.setToolTip(p.title.text() if mode else '')
            p.title.setStyleSheet(f'color: {accent}; font-weight: 700; letter-spacing: 1px;')
            p.update_navigation(connection)
        self.update_context_actions()

    def switch_pane(self, pane):
        other = self.panes[1] if pane is self.panes[0] else self.panes[0]
        other.table.setFocus(Qt.TabFocusReason)

    def update_context_actions(self):
        if not self.active or not hasattr(self.active, 'table'):
            return
        selected = self.active.selected()
        from .cloud_trash import location
        archive = bool(self.active.archive) or (bool(selected) and
            (len(selected) == 1 or location(self, self.active.directory) is not None) and
            any(not entry.directory and is_archive(entry.path) for entry in selected))
        self.actions['extract'].setVisible(archive)
        self.actions['extract'].setEnabled(archive and not self.closing)
        writable = not self.active.archive and not self.closing
        for key in ('move', 'rename', 'trash', 'zip', 'new_folder', 'new_file'):
            self.actions[key].setEnabled(writable)
        self.new_menu_button.setEnabled(writable)
        self.actions['duplicate'].setEnabled(bool(selected) and writable)

    def start_background(self, task):
        self.tasks.add(task)
        reference = weakref.ref(task)

        def finished(*_):
            completed = reference()
            if completed is not None:
                self.tasks.discard(completed)
                completed.work = None

        task.signals.result.connect(finished, Qt.QueuedConnection)
        self.pool.start(task)

    def cancel_transfer_check(self):
        if not self.cancellable_transfer_checks:
            return False
        request, stop = self.cancellable_transfer_checks.popitem()
        stop.set()
        self.pending_transfer_checks.discard(request)
        self.cancel_check_button.setVisible(bool(self.cancellable_transfer_checks))
        self.status.setText(self.tr_key('path_cancelled'))
        return True

    def cancel_operations(self):
        if not self.closing and not self.disconnecting_device:
            self.transfers.cancel_all()

    def save_transfer_panel_height(self, *_):
        if self.transfer_area.isVisible() and self.transfers.toggle.isChecked():
            self.settings.setValue('transfer_panel_height', self.content_splitter.sizes()[1])

    def toggle_transfer_panel(self):
        if self.transfers.isVisible() and self.transfers.toggle.isChecked():
            self.transfers.leave_panel()
        else:
            self.transfers.focus_panel()

    def resize_transfer_panel(self, expanded=True):
        if not hasattr(self, 'transfers') or self.transfer_area.isHidden():
            return
        header = self.transfers.toggle.sizeHint().height() + 8
        if expanded:
            header += self.transfers.filters.sizeHint().height() + 6
            if not self.transfers.pages.isHidden():
                header += self.transfers.pages.sizeHint().height() + 6
            default = min(220, header + sum(card.sizeHint().height() + 3 for card in self.transfers.visible_cards[:3]))
            saved = self.settings.value('transfer_panel_height', default, type=int)
            height = max(header + 40, saved)
        else:
            height = header
        total = max(300, self.content_splitter.height())
        height = max(header, min(height, total - 180))
        self.content_splitter.setSizes([total - height, height])

    def pause_transfers(self):
        if not self.closing:
            self.transfers.pause_all()

    def transfer_mount_profiles(self, guards):
        from .online_ui import mount_path

        profiles = []
        for profile in self.online_profiles:
            root = mount_path(self.state_dir, profile['id'])
            matching = [guard for guard in guards if Path(guard['path']).is_relative_to(root)]
            if matching:
                profiles.append(dict(id=profile['id'], kind=profile['kind'], root=str(root),
                                     remote_directory=profile.get('remote_directory', '')))
                for guard in matching:
                    guard['profile'] = profile['id']
                    if not remote_location(root):
                        guard['mount'] = None
        return profiles

    def run_copy_job(self, identifier, engine=None):
        engine = engine or self.engine
        job = engine.transfers.get(identifier)
        if not job or job.get('blocked_trash'):
            return
        try:
            engine.check_cancel()
            from . import cloud_read, cloud_targets
            from .online_ui import mount_profile, mount_path
            from .transfer_store import mount_identity
            archive = job.get('archive')
            extraction = job.get('extraction')
            preparing = archive is not None and 'proof' not in archive
            profiles = job['profiles'] + (archive['profiles'] if preparing else [])
            guards = job['guards'] + (archive['guards'] if preparing else [])
            if target := job.get('cloud_target'):
                cloud_targets.check_binding(self, job['directory'], target)
            for path, version in job.get('cloud_sources', {}).items():
                cloud_read.check_binding(self, path, version)
            if preparing:
                for path, version in archive.get('cloud_sources', {}).items():
                    cloud_read.check_binding(self, path, version)
            if extraction is not None and 'artifacts' not in extraction:
                profiles += extraction['profiles']
                guards += extraction['guards']
                for request in extraction['archives']:
                    if version := request.get('version'):
                        cloud_read.check_binding(self, request['path'], version)
            for required in {row['id']: row for row in profiles}.values():
                profile = next((dict(row) for row in self.online_profiles if row['id'] == required['id']), None)
                if profile is None or profile['kind'] != required['kind'] or profile.get('remote_directory', '') != required['remote_directory']:
                    raise SafetyError('Gespeicherte Online-Verbindung wurde geändert / Saved connection changed')
                root = mount_path(self.state_dir, profile['id'])
                if str(root) != required['root']:
                    raise SafetyError('Online-Mountpfad geändert / Cloud mount path changed')
                mount_profile(self, profile, engine.cancel)
                for guard in guards:
                    if guard.get('profile') == profile['id'] and guard['mount'] is None:
                        identity = mount_identity(guard['path'])
                        if identity is None or identity['root'] != str(root) or identity['filesystem'] != 'fuse.rclone':
                            raise SafetyError('Online-Laufwerk fehlt / Cloud mount missing')
                        guard['mount'] = identity
            engine.transfers.save(job)
        except Exception as error:
            if engine.cancel.is_set():
                if engine.pause.is_set():
                    job.update(status='paused', error=None)
                    engine.transfers.save(job)
                else:
                    from .resumable_copy import discard
                    discard(engine, identifier)
                raise Cancelled('Cancelled') from error
            from .cloud_trash import CloudConnectionChanged
            if isinstance(error, CloudConnectionChanged):
                from .resumable_copy import block_transfer
                # Older preflight failures were stored only on the job.
                previous = job.get('error') or job.get('last_error')
                errors = job.setdefault('errors', [])
                if previous and (not errors or errors[-1]['message'] != previous):
                    errors.append({'message': previous})
                block_transfer(job, error)
            else:
                job.update(status='blocked', error=str(error))
            engine.transfers.save(job)
            raise
        return engine.transfer(tuple(Path(p) for p in job['sources']), Path(job['directory']), job.get('move', False), job['conflict'], identifier)

    def resume_saved_transfers(self, automatic=False):
        self.transfers.restore(automatic)

    def retry_transfer_storage(self):
        if self.closing:
            return
        if not self.engine.transfers.retry_initialization():
            self.status.setText(self.engine.transfers.error)
            return
        self.retry_transfer_storage_button.hide()
        self.status.setText(self.engine.load_error or self.tr_key('ready'))
        self.resume_saved_transfers(automatic=True)

    def update_queue_label(self):
        self.transfers.render()

    def run_readonly(self, callback, after, *, failed=None):
        task = Task(callback)
        def done(value, error):
            if error:
                self.status.setText(str(error))
                if failed:
                    failed(error)
            elif not self.closing:
                after(value)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task)

    def run_operation(self, callback, after=None, transfer_id=None):
        from .transfers_ui import CopyEstimate, TRANSFER_PHASES

        if self.closing:
            return False
        if transfer_id:
            self.transfers.submit(transfer_id, after)
            return True
        reserved_action = hasattr(callback, 'reserved')
        allowed = self.transfers.can_run_file_action(callback) if reserved_action else not self.busy
        if (self.busy and not self.operation_running) or not allowed:
            if self.operation_running or (reserved_action and not self.busy):
                self.operation_queue.append((callback, after, None))
                self.update_queue_label()
                waiting_for_path = reserved_action and not allowed and not self.transfers.generic_running
                state = self.tr_key('transfer_state_waiting' if waiting_for_path else 'transfer_state_queued')
                label = getattr(callback, 'label', '')
                self.status.setText(f'{label} · {state}' if label else state)
                return True
            return False
        engine = getattr(callback, 'engine', self.engine)
        self.transfers.generic_engine = engine
        self.busy = self.operation_running = True
        self.transfers.generic_running = True
        self.history_panel.disable_undo()
        engine.cancel.clear()
        engine.pause.clear()
        self.status.setText(self.tr_key('working'))
        self.progress.setRange(0, 0)
        self.progress.show()
        self.cancel_button.show()
        self.actions['undo'].setEnabled(False)
        self.update_queue_label()
        task = Task(callback)
        started = time.monotonic()
        latest = [None]
        estimate = CopyEstimate()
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
            label = self.tr_key(TRANSFER_PHASES.get(phase, 'working'))
            clock = human_duration(elapsed, self.language)
            if phase in ('planning', 'extracting_archive', 'exporting'):
                self.progress.setRange(0, 0)
                amount = f' · {human_size(count)}' if phase != 'planning' else ''
                details = f'{label}{amount} · {clock} · {value["name"]}'
            else:
                self.progress.setRange(0, 100)
                self.progress.setValue(percent)
                rate = max(0, count - value.get('bytes_resumed', 0)) / max(elapsed, 0.001)
                remaining = estimate.remaining(value, elapsed, rate)
                eta = f' · {self.tr_key("transfer_remaining")} {human_duration(remaining, self.language)}' if remaining is not None else ''
                files = self.tr_key('transfer_files')
                duration = self.tr_key('transfer_time')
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
                task.signals.progress.emit(count // 1024, name)
        engine.progress = progress
        def show_progress(kib, name):
            if not engine.cancel.is_set():
                self.status.setText(f'{self.tr_key("working")}  {human_size(kib * 1024)}  ·  {name}')
        task.signals.progress.connect(show_progress, Qt.QueuedConnection)
        def done(value, error):
            self.busy = False
            self.operation_running = False
            self.active_transfer_id = None
            self.transfers.generic_running = False
            self.transfers.sync_busy()
            timer.stop()
            timer.deleteLater()
            engine.metrics_report = lambda _: None
            if latest[0] is not None:
                if isinstance(error, Cancelled):
                    latest[0]['phase'] = 'paused' if engine.pause.is_set() else 'cancelled'
                show_metrics()
                if error and not isinstance(error, Cancelled):
                    self.transfer_details.setText(self.transfer_details.text() + '\n' + str(error))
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
                if hasattr(self, 'cloud_listings'):
                    self.cloud_listings.invalidate()
                self.refresh_all()
            if isinstance(error, UndoConflict):
                self.status.setText(self.tr_key(error.key) + ' ' + error.path)
            elif isinstance(error, Cancelled):
                self.status.setText(self.tr_key('transfer_state_paused' if engine.pause.is_set() else 'transfer_state_cancelled'))
            elif key := history_error_key(error):
                self.status.setText(self.tr_key(key))
            else:
                self.status.setText(str(error) if error else self.tr_key('done'))
            try:
                if not error and after and not self.closing:
                    after(value)
            finally:
                if getattr(callback, 'finished', None):
                    callback.finished(value, error)
            self.operation_finished.emit(error)
            self.transfers.pump()
            self.update_queue_label()
            if not self.busy and not self.operation_queue:
                self.cancel_requested = False
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.tasks.add(task)
        task.signals.result.connect(lambda *_: self.tasks.discard(task), Qt.QueuedConnection)
        self.operation_pool.start(task)
        return True

    def transfer_conflict_choice(self, name, directory, can_replace, *, details=None):
        dialog = TransferConflictDialog(self)
        german = self.language == 'de'
        dialog.setWindowTitle('Name bereits vorhanden' if german else 'Name already exists')
        dialog.setTextFormat(Qt.PlainText)
        location = str(directory)
        if details is not None:
            location = dialog.fontMetrics().elidedText(location, Qt.ElideMiddle, 420)
            dialog.setDetailedText(str(directory) + '\n\n' + details)
        dialog.setText(name + '\n' + location)
        keep = dialog.addButton(self.tr_key('keep'), QMessageBox.AcceptRole)
        replace = dialog.addButton(self.tr_key('replace'), QMessageBox.DestructiveRole) if can_replace else None
        skip = dialog.addButton('Überspringen' if german else 'Skip', QMessageBox.ActionRole)
        cancel = dialog.addButton(self.tr_key('cancel'), QMessageBox.RejectRole)
        dialog.setDefaultButton(keep)
        dialog.setEscapeButton(cancel)
        dialog.exec()
        chosen = dialog.clickedButton()
        dialog.deleteLater()
        if chosen is None:
            return None
        return {keep: 'keep', replace: 'replace', skip: 'skip'}.get(chosen)

    def transfer(self, move=False, paths=None, directory=None, after=None, *, drop=None, source_entries=None,
                 cloud_sources=None, duplicate=False, on_result=None):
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
        entries = source_entries if source_entries is not None else pane.selected() if paths is None else ()
        paths = paths if paths is not None else [entry.path for entry in entries]
        if not paths:
            self.status.setText(self.tr_key('no_selection'))
            return
        paths = tuple(Path(path) for path in paths)
        if source_entries is not None and tuple(entry.path for entry in source_entries) != paths:
            self.status.setText('Die Ziehauswahl hat sich geändert. / The drag selection changed.')
            return
        if not entries:
            selected_paths = set(paths)
            entries = tuple({entry.path: entry for source_pane in self.panes for entry in source_pane.model.entries
                             if entry.path in selected_paths}.values())
        from . import cloud_read, cloud_targets, cloud_trash, dropbox_exports, google_documents
        try:
            if cloud_sources is None:
                cloud_sources = cloud_read.transfer_versions(self, entries)
            else:
                for path, version in cloud_sources.items():
                    cloud_read.check_binding(self, path, version)
        except SafetyError as error:
            self.status.setText(str(error))
            return
        provider_exports = {path for path, version in cloud_sources.items()
                            if dropbox_exports.is_export(version['scope'], version['stamp'])}
        if move and provider_exports:
            self.status.setText(dropbox_exports.COPY_REQUIRED)
            return
        drive_entries = [entries[index] for index in google_documents.desktop_export_indices(self, entries)] if move else []
        native_move = bool(drive_entries)
        target_config = None
        target_profile = cloud_trash.location(self, directory)
        verified_target = target_profile if cloud_targets.supports_readback(target_profile) else None
        cloud_folder = (drop or {}).get('cloud_folder')
        if cloud_folder and (not verified_target or verified_target['id'] != cloud_folder[0]):
            self.status.setText(cloud_trash.CHANGED)
            return
        cloud_duplicate = ('de' if self.language == 'de' else 'en') if duplicate and verified_target else None
        external_unverified = bool(target_profile and target_profile.get('external') and
                                   target_profile.get('readback') is False)
        if move and external_unverified:
            self.status.setText(cloud_targets.UNVERIFIED)
            return
        if move:
            if target_profile and target_profile['kind'] == 'drive':
                matching_drive = [item for item in drive_entries if cloud_trash.location(self, item.path) == target_profile]
                if len(matching_drive) == len(paths):
                    return self.relocate_google_entries(
                        matching_drive, [directory / item.name for item in matching_drive],
                        'move', drop=drop, after=after, on_result=on_result)
                if matching_drive:
                    self.status.setText('Wähle Google-Dokumente und Drive-Ordner für dieses Verschieben separat aus. / '
                                        'Select Google documents and Drive folders separately for this move.')
                    return
        if native_move:
            from .external_cloud import config_for, remote_for
            if target_profile:
                if target_profile.get('external'):
                    self.status.setText('Zum Verschieben den in OpenCommander verbundenen Cloud-Ort öffnen. / '
                                        'Move into an online location connected by OpenCommander.')
                    return
                try:
                    config = config_for(self, target_profile)
                    remote = remote_for(target_profile, '')
                    kind = target_profile['kind']
                    target_config = dict(config=str(config), remote=remote, kind=kind,
                                         digest=cloud_trash.configuration_digest(config, remote, kind))
                except SafetyError as error:
                    self.status.setText(str(error))
                    return
        from .transfer_store import capture_drop, guards_for, probe_conflicts, verify_drop

        def queue_transfer(identifier):
            if on_result is None:
                self.run_operation(None, after, transfer_id=identifier)
            elif self.closing:
                return False
            else:
                self.transfers.submit(identifier, after, on_result=on_result)
            return True

        try:
            if drop is not None:
                verify_drop(drop, directory, paths)
            existing = self.engine.transfers.matching(paths, directory, move, cloud_duplicate=cloud_duplicate is not None)
        except Exception as error:
            self.status.setText(str(error))
            return
        if existing:
            if not cloud_targets.matches_folder(existing.get('cloud_target'), cloud_folder):
                self.status.setText(cloud_trash.CHANGED)
                return
            if cloud_sources and cloud_sources != existing.get('cloud_sources'):
                self.status.setText(cloud_trash.CHANGED)
                return
            if native_move and not existing.get('native_move'):
                self.status.setText('Brich den alten Auftrag ab und starte die Verschiebung erneut, damit das Drive-Original '
                                    'gesichert wird. / Cancel the older job and start the move again to retain the Drive original.')
                return
            self.transfers_paused = False
            if not queue_transfer(existing['id']):
                return
            self.transfers.focus_panel(existing['id'])
            self.status.setText('Vorhandener Kopier-/Verschiebeauftrag ausgewählt; gespeicherten Stand fortsetzen.' if self.language == 'de' else
                                'Existing transfer selected; continuing saved progress.')
            return True
        try:
            exports, drive_files, drive_folders = {}, {}, {}
            if not move or native_move:
                for entry in entries:
                    if str(entry.path) in cloud_sources:
                        continue
                    selection = google_documents.definition(self, entry, directory=entry.directory)
                    if selection is not None and entry.directory:
                        drive_folders[str(entry.path)] = selection
                    elif selection is not None:
                        (exports if entry.google_native else drive_files)[str(entry.path)] = selection
        except SafetyError as error:
            self.status.setText(str(error))
            return
        mounted_target = remote_location(directory)
        cloud_drop = drop is not None and bool(cloud_sources)
        online_target = bool(verified_target or mounted_target)
        if drop is None:
            try:
                checked_paths = (path for path in paths if str(path) not in exports and str(path) not in cloud_sources)
                drop = capture_drop(checked_paths, directory, selection=True, remote_target=bool(verified_target))
            except OSError as error:
                self.status.setText(str(error))
                return
        try:
            guards = guards_for(tuple(path for path in paths if str(path) not in exports and str(path) not in provider_exports) +
                                (directory,))
        except OSError as error:
            self.status.setText(str(error))
            return

        def schedule(conflicts, cloud_target=None, provider_conflicts=None):
            if self.closing or (self.busy and not self.operation_running):
                return
            if not cloud_targets.matches_folder(cloud_target, cloud_folder):
                self.status.setText(cloud_trash.CHANGED)
                return
            provider_conflicts = provider_conflicts or {}
            collisions = [(path, conflicts.get(path.name)) for path in paths
                          if (path.name in conflicts or path.name in provider_conflicts) and path != directory / path.name]
            keys = [(unicodedata.normalize('NFC', path.name).casefold(), tuple(proof[:3]) if proof else ())
                    for path, proof in collisions]
            group_choice = None
            if not online_target and len(collisions) > 1 and len(keys) == len(set(keys)):
                summary = self.tr_key('transfer_conflicts_count').format(count=len(collisions))
                details = '\n'.join(path.name.replace('\n', '↵').replace('\r', '↵') for path, _ in collisions)
                group_choice = self.transfer_conflict_choice(summary, directory, True, details=details)
                if group_choice is None:
                    self.status.setText(self.tr_key('transfer_cancelled'))
                    return

            replacements, approved_names, skipped = {}, set(), set()
            for (path, proof), key in zip(collisions, keys):
                provider_proof = provider_conflicts.get(path.name)
                can_replace = not external_unverified and key not in approved_names and (
                    cloud_target is None or cloud_targets.can_replace(proof, provider_proof))
                choice = group_choice or self.transfer_conflict_choice(path.name, directory, can_replace)
                if choice is None:
                    self.status.setText(self.tr_key('transfer_cancelled'))
                    return
                if choice == 'skip':
                    skipped.add(path)
                elif choice == 'replace':
                    if not can_replace:
                        self.status.setText(cloud_trash.CHANGED)
                        return
                    replacements[str(path)] = proof
                    approved_names.add(key)
                    if cloud_target is not None:
                        cloud_target['replacements'][str(path)] = provider_proof
            sources = [path for path in paths if path not in skipped]
            if not sources:
                self.status.setText('Auswahl übersprungen.' if self.language == 'de' else 'Selection skipped.')
                return
            if drop is not None:
                try:
                    verify_drop(drop, directory, sources)
                except SafetyError as error:
                    self.status.setText(str(error))
                    return
            retained_sources = set(map(str, sources))
            if (cloud_target and cloud_target['scope']['kind'] == 'onedrive'
                    and not cloud_target['scope'].get('external_config') and not move and not cloud_duplicate):
                # A fresh name is exclusive unless the user chose how to
                # handle an existing collision in this plan.
                occupied = {cloud_targets.key(path.name) for path, _ in collisions}
                queued = Counter(cloud_targets.key(path.name) for path in sources)
                cloud_target['exclusive_sources'] = [
                    str(path) for path in sources if cloud_targets.key(path.name) not in occupied
                    and queued[cloud_targets.key(path.name)] == 1
                ]
            retained_guards = [guard for guard in guards if guard['path'] in retained_sources or guard['path'] == str(directory)]
            profiles = self.transfer_mount_profiles(retained_guards)
            try:
                queue_exports = {path: value for path, value in exports.items() if path in retained_sources}
                queue_folders = {path: value for path, value in drive_folders.items() if path in retained_sources}
                job = self.engine.transfers.create(sources, directory, 'keep', retained_guards, profiles, move=move, drop=drop,
                    exports=queue_exports, drive_files={path: value for path, value in drive_files.items() if path in retained_sources},
                    drive_folders=queue_folders, native_move=native_move and bool(queue_exports or queue_folders),
                    target_config=target_config, replacements=replacements,
                    extra_ntfs_checks=self.transfers.ntfs_checks.isChecked(),
                    cloud_sources={path: value for path, value in cloud_sources.items() if path in retained_sources},
                    cloud_target=cloud_target, external_unverified=external_unverified, cloud_duplicate=cloud_duplicate)
            except Exception as error:
                self.status.setText(str(error))
                return
            return queue_transfer(job['id'])

        names = [path.name for path in paths if path != directory / path.name]
        if not names and not verified_target:
            return schedule({})
        # A cloud drop may wait on local storage too. Use the same cancellable
        # check as online destinations so a second drop can supersede it.
        if not online_target and not cloud_drop:
            try:
                conflicts = probe_conflicts(directory, names)
            except OSError as error:
                self.status.setText(str(error))
                return
            return schedule(conflicts)
        from .integrations import invoke
        request = frozenset(paths), directory, move, bool(cloud_duplicate), cloud_folder
        if request in self.pending_transfer_checks:
            return
        self.pending_transfer_checks.add(request)
        stop = threading.Event()
        if on_result is None:
            self.cancellable_transfer_checks[request] = stop
            self.cancel_check_button.show()
        self.status.setText(self.tr_key('checking_destination_names'))
        def probe():
            if not online_target:
                return probe_conflicts(directory, names), None, {}
            binding, provider = (cloud_targets.conflicts(self, verified_target, directory, names, stop)
                                 if verified_target else (None, {}))
            local = invoke('transfer-conflicts', dict(directory=str(directory), names=names)) if mounted_target else {}
            return local, binding, provider

        task = Task(probe)

        def checked(conflicts, error):
            # A late reply must not schedule work or clear a newer identical request.
            if stop.is_set():
                return
            self.cancellable_transfer_checks.pop(request, None)
            self.cancel_check_button.setVisible(bool(self.cancellable_transfer_checks))
            scheduled = False
            try:
                if not self.closing:
                    if error:
                        self.status.setText(str(error))
                    else:
                        scheduled = schedule(*conflicts)
            finally:
                self.pending_transfer_checks.discard(request)
                if on_result is not None and not scheduled:
                    on_result(None)

        task.signals.result.connect(checked, Qt.QueuedConnection)
        self.start_background(task)
        return True

    def file_drop_offer(self, event, *, explain=False):
        if self.closing or (self.busy and not self.operation_running):
            return None
        from .file_drag import native_offer, staged_wayland_move
        native = getattr(self, 'native_file_drag', None)
        move_default = native['move_default'] if native is not None else self.mode.currentData() == 'move'
        offer = native_offer(event, move_default, archive=native is not None and native['archive'] is not None)
        if offer and staged_wayland_move(event, native):
            return offer[0], True
        if offer is None and explain:
            self.status.setText(self.tr_key('drop_unsupported_offer'))
        return offer

    def drop_files(self, paths, move, directory, *, source_entries=None, cloud_sources=None, cloud_folder=None,
                   source_stamps=None, on_result=None):
        from .cloud_targets import supports_readback
        from .cloud_trash import location
        from .transfer_store import capture_drop
        native = getattr(self, 'native_file_drag', None)
        reentry = native is not None and tuple(paths) == native['paths']
        if reentry:
            source_entries = native['source_entries']
            cloud_sources = native['cloud_sources']
            source_stamps = native.get('source_stamps')
        if reentry and native['archive']:
            bound_paths = ()
        elif source_entries is not None:
            bound_paths = (entry.path for entry in source_entries
                           if not entry.google_native and str(entry.path) not in (cloud_sources or {}))
        else:
            bound_paths = paths
        try:
            binding = capture_drop(bound_paths if source_stamps is None else (), directory,
                                   remote_target=supports_readback(location(self, directory)))
        except OSError:
            self.status.setText('Quelle oder Ziel der Ziehaktion ist nicht verfügbar. / Drag source or destination unavailable.')
            if on_result is not None:
                on_result(None)
            return
        if source_stamps is not None:
            binding['sources'] = source_stamps
        if cloud_folder is not None:
            binding['cloud_folder'] = cloud_folder
        if reentry:
            native['directory'] = directory
            native['move'] = move
            native['binding'] = binding
            return  # A native outbound drag re-entered; commit after exec ends.
        if on_result is None:
            self.transfer(move, paths, directory, drop=binding, source_entries=source_entries, cloud_sources=cloud_sources)
        else:
            # Let the Wayland callback return before any conflict prompt or
            # queued operation. The source and target are already bound.
            def schedule_drop():
                scheduled = False
                try:
                    scheduled = self.transfer(move, paths, directory, drop=binding, source_entries=source_entries,
                                              cloud_sources=cloud_sources, on_result=on_result)
                finally:
                    if not scheduled:
                        on_result(None)

            QTimer.singleShot(0, self, schedule_drop)

    def drop_archive(self, selection, directory, *, drop=None, cloud_folder=None):
        if cloud_folder is not None:
            drop = dict(drop or dict(directory=None, sources={}), cloud_folder=cloud_folder)
        self.prepare_extraction(selection.path, directory, selection.members, expected=selection.stamp,
                                flatten=True, binding=drop, view=selection.view)

    def copy_clipboard(self, move):
        from . import cloud_read
        from .google_documents import desktop_export_indices

        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        entries = self.active.selected()
        indices = desktop_export_indices(self, entries)
        try:
            cloud_sources = cloud_read.transfer_versions(self, entries)
        except SafetyError as error:
            self.status.setText(str(error))
            return
        if indices or cloud_sources:
            self.drive_clipboard.write(entries, move, indices, cloud_sources)
            return
        paths = [entry.path for entry in entries]
        if not paths:
            return
        QApplication.clipboard().setMimeData(file_mime(paths, move))
        self.status.setText(self.tr_key('cut' if move else 'clipboard'))

    def paste_clipboard(self):
        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        clipboard = QApplication.clipboard()
        mime = clipboard.mimeData()
        if mime is None:
            return
        offer = self.drive_clipboard.match(mime)
        if offer is not None:
            def finished(_):
                if offer.move and self.drive_clipboard.match(clipboard.mimeData()) is offer:
                    clipboard.clear()
            paths = tuple(entry.path for entry in offer.entries)
            self.transfer(offer.move, paths, self.active.directory, finished, source_entries=offer.entries,
                          cloud_sources=offer.cloud_sources)
            return
        gnome = bytes(mime.data('x-special/gnome-copied-files'))
        urls = mime.urls()
        if not urls and gnome:
            urls = [QUrl(line) for line in gnome.decode().splitlines()[1:]]
        if not urls or any(not url.isLocalFile() for url in urls):
            return
        move = gnome.startswith(b'cut\n') or bytes(mime.data('application/x-kde-cutselection')) == b'1'
        if os.name == 'nt':
            effect = bytes(mime.data('application/x-qt-windows-mime;value="Preferred DropEffect"'))
            move = move or (len(effect) == 4 and int.from_bytes(effect, 'little') == 2)
        paths, directory = [Path(url.toLocalFile()) for url in urls], self.active.directory
        before = [u.toString() for u in urls]
        def finished(_):
            current = QApplication.clipboard().mimeData()
            if move and current and [u.toString() for u in current.urls()] == before:
                QApplication.clipboard().clear()
        self.transfer(move, paths, directory, finished)

    def selected_one(self):
        selected = self.active.selected()
        if len(selected) != 1:
            self.status.setText(self.tr_key('no_selection'))
            return None
        return selected[0]

    def rename_selected(self):
        from . import cloud_rename, cloud_tools, cloud_trash, pcloud_batch_rename, webdav_rename
        from .google_documents import desktop_export_indices

        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        entry = self.selected_one()
        if entry is None:
            return
        if not entry.directory and pcloud_batch_rename.is_pcloud_path(self, entry.path):
            webdav = webdav_rename.profile_for(self, entry.path)
            if webdav is not None and not entry.link:
                self.rename_webdav_file(entry, dict(webdav))
            else:
                self.status.setText(pcloud_batch_rename.FILES_UNSUPPORTED)
            return
        profile = cloud_tools.profile_for(self, entry.path)
        profile = dict(profile) if profile else None
        backend = cloud_rename.backend_for(profile['kind'], entry=entry) if profile else None
        if not backend and not desktop_export_indices(self, [entry]):
            self.rename_filesystem_entry(entry)
            return
        extension = ''
        if backend and entry.cloud_stamp:
            from .dropbox_exports import FORMATS, is_export
            if is_export(profile, entry.cloud_stamp) and entry.path.suffix.removeprefix('.') in FORMATS:
                extension = entry.path.suffix
        name, accepted = QInputDialog.getText(self, self.tr_key('rename'), self.tr_key('name_prompt'),
                                             text=entry.name.removesuffix(extension))
        if extension and name:
            name += extension
        if not accepted or name == entry.name:
            return
        try:
            if '/' in cloud_trash.relative_path(name):
                raise SafetyError(cloud_trash.CHANGED)
        except SafetyError:
            self.status.setText('Ungültiger Dateiname. / Invalid filename.')
            return
        target = entry.path.with_name(name)
        if backend:
            self.rename_cloud_entry(entry, target, profile, backend)
        else:
            self.relocate_google_entries([entry], [target], 'rename')

    def rename_filesystem_entry(self, entry):
        from .path_probe import file_stamp
        from .platform_support import native_path, validate_component
        from .transfer_store import mount_identity, same_volume

        pane = self.active
        location = pane.location()
        source = entry.path
        listed = entry.file_stamp or entry.folder_stamp
        changed = 'Quelle wurde geändert. Eintrag erneut auswählen. / Source changed. Select the entry again.'

        def observe():
            mount = mount_identity(source.parent)
            stamp = file_stamp(native_path(source).lstat())
            if listed and tuple(stamp) != tuple(listed):
                raise SafetyError(changed)
            return mount, stamp

        def ready(proof):
            if self.active is not pane or pane.location() != location or pane.selected() != [entry]:
                return
            name, accepted = QInputDialog.getText(self, self.tr_key('rename'), self.tr_key('name_prompt'), text=entry.name)
            if not accepted or name == entry.name:
                return
            try:
                if not name or name in ('.', '..') or '/' in name or '\0' in name:
                    raise ValueError
                validate_component(name)
                target = source.with_name(name)
            except (ValueError, SafetyError):
                self.status.setText('Ungültiger Dateiname. / Invalid filename.')
                return
            engine = self.engine.fork()

            def action():
                mount, stamp = proof
                if (not same_volume(mount, mount_identity(source.parent)) or
                        file_stamp(native_path(source).lstat()) != stamp):
                    raise SafetyError(changed)
                return engine.rename(source, name)

            action.reserved = self.rename_reservations([source, target])
            action.engine = engine
            action.label = self.tr_key('rename') + ' · ' + entry.name
            self.run_operation(action)

        self.run_readonly(observe, ready)

    def rename_webdav_file(self, entry, profile):
        from . import cloud_trash, webdav_rename
        from .platform_support import validate_component

        pane = self.active
        location = pane.location()
        engine = self.engine.fork()

        def observe():
            session = webdav_rename.Session(self, profile, engine.check_cancel)
            return webdav_rename.observe(session, profile, entry)

        def ready(proof):
            if self.active is not pane or pane.location() != location or pane.selected() != [entry]:
                return
            name, accepted = QInputDialog.getText(self, self.tr_key('rename'), self.tr_key('name_prompt'), text=entry.name)
            if not accepted or name == entry.name:
                return
            try:
                validate_component(name)
                if '/' in cloud_trash.relative_path(name):
                    raise ValueError
                target = entry.path.with_name(name)
            except (ValueError, SafetyError):
                self.status.setText('Ungültiger Dateiname. / Invalid filename.')
                return
            plan = webdav_rename.Plan((webdav_rename.Row(entry.path, target, proof),))

            def action():
                return webdav_rename.apply(self, engine, plan, label='rename')

            action.reserved = self.rename_reservations([entry.path, target], profile)
            action.engine = engine
            action.label = self.tr_key('rename') + ' · ' + entry.name
            action.finished = lambda _value, _error: self.refresh_webdav_rename(entry.path.parent)
            self.run_operation(action)

        self.run_readonly(observe, ready)

    def refresh_webdav_rename(self, directory):
        def refresh():
            for pane in self.panes:
                if pane.location() == (directory, None, ''):
                    pane.refresh(automatic=True)

        # The direct MOVE bypasses rclone's five-second directory cache.
        QTimer.singleShot(5500, self, refresh)

    def rename_cloud_entry(self, entry, target, profile, backend):
        from . import cloud_tools, cloud_trash

        engine = self.engine.fork()

        def action():
            if cloud_tools.profile_for(self, entry.path) != profile:
                raise SafetyError(cloud_trash.CHANGED)
            # Match the whole old name as a literal so the new name may
            # itself contain Commander pattern syntax such as "[C]".
            rule = ('[N][E]', entry.name, target.name)
            plan = backend.preview(self, profile, [entry], rule, engine.cancel, lambda *_: None)
            backend.apply(self, engine, plan, label='rename')

        action.reserved = self.rename_reservations([entry.path, target], profile)
        action.engine = engine
        action.label = self.tr_key('rename') + ' · ' + entry.name
        self.run_operation(action)

    def rename_reservations(self, paths, profile=None):
        from . import cloud_trash
        from .external_cloud import root_for
        from .transfers_ui import reservation_path

        paths = list(dict.fromkeys(paths))
        # The rename changes a directory entry, including when that entry is
        # a link. Resolve its parent once per folder and keep the entry name.
        parents = {parent: reservation_path(parent) for parent in {path.parent for path in paths}}
        locations = paths + [parents[path.parent] / path.name for path in paths]
        if profile:
            kind = profile['kind']
            if kind == 'webdav':
                kind = 'pcloud'
            aliases = [root_for(self, alias) for alias in (*self.online_profiles, *self.external_cloud_profiles)
                       if alias['kind'] == kind and alias != profile]
            aliases.extend(cloud_trash.alias_roots(self, kind))
            locations.extend(aliases)
            locations.extend(reservation_path(alias) for alias in aliases)
        return [(path, True) for path in dict.fromkeys(locations)]

    def relocate_google_entries(self, entries, targets, label, *, drop=None, after=None, on_result=None):
        from . import cloud_trash, google_documents, google_relocation
        from .transfer_store import verify_drop

        planned = []
        try:
            for entry, target in zip(entries, targets):
                profile = cloud_trash.location(self, entry.path)
                if not profile or cloud_trash.location(self, target.parent) != profile:
                    raise SafetyError(google_documents.MOVE_REQUIRES_ORIGINAL)
                if entry.path != target:
                    selection = google_documents.definition(self, entry, directory=entry.directory)
                    relative = google_documents.mounted_relative(self, profile, target)
                    planned.append((selection, entry.path, target, relative))
        except SafetyError as error:
            self.status.setText(str(error))
            return
        if not planned:
            return

        cloud_folder = (drop or {}).get('cloud_folder')

        def action():
            if drop is not None:
                verify_drop(drop, targets[0].parent, (entry.path for entry in entries))
            if cloud_folder:
                profile = cloud_trash.location(self, targets[0].parent)
                if not profile or profile['id'] != cloud_folder[0]:
                    raise SafetyError(cloud_trash.CHANGED)
            records = []
            for selection, source, target, relative in planned:
                self.engine.check_cancel()
                operation = google_relocation.relocate(
                    self.engine, selection, source, target, relative, label,
                    keep_both=label == 'move', expected_parent=cloud_folder[1] if cloud_folder else None)
                if on_result is not None:
                    records.extend(operation['records'])
            if on_result is not None:
                return {'records': records}

        if on_result is not None:
            action.finished = lambda value, error: on_result(None if error else value)
        return self.run_operation(action, after)

    def new_folder(self):
        self.create_entry(folder=True)

    def new_file(self):
        self.create_entry(folder=False)

    def create_entry(self, *, folder):
        from .cloud_trash import location

        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        directory = self.active.directory
        profile = location(self, directory)
        profile = dict(profile) if profile is not None else None
        title = 'new_folder' if folder else 'new_file'
        default_name = '' if folder else self.tr_key('new_file_default')
        name, accepted = QInputDialog.getText(self, self.tr_key(title), self.tr_key('name_prompt'), text=default_name)
        if accepted:
            if profile is not None:
                self.queue_cloud_creation(directory, profile, name, folder=folder)
            else:
                create = self.engine.mkdir if folder else self.engine.new_file
                self.run_operation(lambda: create(directory, name))

    def queue_cloud_creation(self, directory, profile, name, *, folder):
        from . import cloud_targets, cloud_trash
        from .platform_support import validate_component
        from .transfer_store import guards_for

        try:
            validate_component(name)
            if '/' in cloud_trash.relative_path(name):
                raise SafetyError(cloud_trash.CHANGED)
        except SafetyError:
            self.status.setText('Ungültiger Dateiname. / Invalid filename.')
            return
        if not cloud_targets.supports_readback(profile):
            self.status.setText(cloud_targets.UNVERIFIED)
            return
        request = ('create', directory, cloud_targets.key(name))
        if request in self.pending_transfer_checks:
            return
        self.pending_transfer_checks.add(request)
        self.status.setText(self.tr_key('checking_destination_name'))

        def check():
            binding, collisions = cloud_targets.conflicts(self, profile, directory, [name], threading.Event())
            if collisions:
                raise ConflictChanged(cloud_targets.NAME_OCCUPIED)
            guards = guards_for((directory,))
            return binding, guards, self.transfer_mount_profiles(guards)

        def ready(result, error):
            self.pending_transfer_checks.discard(request)
            if self.closing:
                return
            try:
                if error:
                    raise error
                binding, guards, profiles = result
                if cloud_trash.location(self, directory) != profile:
                    raise SafetyError(cloud_trash.CHANGED)
                for job in self.engine.transfers.jobs():
                    existing_name = cloud_targets.creation_name(job)
                    if existing_name and job['directory'] == str(directory) and cloud_targets.key(existing_name) == request[2]:
                        self.transfers.focus_panel(job['id'])
                        return
                job = self.engine.transfers.create([], directory, 'fail', guards, profiles,
                                                   cloud_target=binding, creation=(name, folder))
            except Exception as failure:
                self.status.setText(str(failure))
                self.operation_finished.emit(failure)
            else:
                self.run_operation(None, transfer_id=job['id'])

        task = Task(check)
        task.signals.result.connect(ready, Qt.QueuedConnection)
        self.start_background(task)

    def confirm_removal(self, entries, parent=None):
        from .cloud_trash import PROVIDER_NAMES, alias_roots, location, needs_provider_trash, place_name, restoration_hint
        provider = any(needs_provider_trash(self, entry) for entry in entries)
        profiles = [location(self, entry.path) for entry in entries] if provider else []
        if provider and sys.platform == 'linux':
            profile = profiles[0]
            if (not profile or any(other != profile for other in profiles)
                    or (profile.get('external') and not (profile.get('readback') and profile.get('trash_writable')))):
                from .connection_actions import offer_online_trash
                offer_online_trash(self, entries, parent)
                return False
        elif provider:
            aliases = tuple(alias_roots(self, 'pcloud', include_unknown=False))
            if any(any(entry.path.is_relative_to(root) for root in aliases)
                   and not location(self, entry.path) for entry in entries):
                QMessageBox.information(parent or self, PROVIDER_NAMES['pcloud'], self.tr_key('provider_trash_use_online'))
                return False
        title, prompt = ('provider_trash', 'confirm_provider_trash') if provider else ('trash', 'confirm_trash')
        text = self.tr_key(prompt)
        if sys.platform == 'linux' and not provider:
            from .provider_mounts import managed
            private = any(remote_location(e.path.parent) or managed(e.path.parent) for e in entries)
            text = self.tr_key('private_trash' if private else 'bin_system') + ' · ' + self.tr_key('provider_trash') + '?'
        if provider:
            kind = (profiles[0] or {}).get('kind')
            if kind in PROVIDER_NAMES and all(row and row.get('kind') == kind for row in profiles):
                place = place_name(profiles[0]) if all(row == profiles[0] for row in profiles) else ''
                text += '\n' + restoration_hint(self.tr_key, kind, place)
            names = [entry.name for entry in entries]
            summary = '\n'.join(names[:6])
            if len(names) > 6:
                summary += f'\n… (+{len(names) - 6})'
            if needs_scrollable_prompt(parent or self, text + '\n\n' + summary, names):
                return confirm_scrollable_removal(parent or self, self.tr_key(title),
                                                  text + '\n\n' + '\n'.join(names), self.tr_key('cancel'))
            box = QMessageBox(QMessageBox.Question, self.tr_key(title), text,
                              QMessageBox.Yes | QMessageBox.Cancel, parent or self)
            box.setTextFormat(Qt.PlainText)
            box.setInformativeText(summary)
            if len(names) > 6:
                box.setDetailedText('\n'.join(names))
            box.button(QMessageBox.Yes).setText(self.tr_key(title))
            box.button(QMessageBox.Cancel).setText(self.tr_key('cancel'))
            box.setDefaultButton(QMessageBox.Cancel)
            box.setEscapeButton(QMessageBox.Cancel)
            return box.exec() == QMessageBox.Yes
        if len(entries) == 1:
            text += '\n' + str(entries[0].path)
        if needs_scrollable_prompt(parent or self, text):
            return confirm_scrollable_removal(parent or self, self.tr_key(title), text, self.tr_key('cancel'))
        return QMessageBox.question(parent or self, self.tr_key(title), text,
                                    QMessageBox.Yes | QMessageBox.No, QMessageBox.No) == QMessageBox.Yes

    def run_trash(self, items, finished=None, *, expected=None, approved=None):
        from . import cloud_trash
        from .external_cloud import root_for
        from .transfers_ui import resources
        entries = [item if isinstance(item, Entry) else Entry(Path(item).name, Path(item), False) for item in items]
        paths = [entry.path for entry in entries]
        if not paths:
            return
        profiles = [cloud_trash.location(self, path) for path in paths]
        profile = dict(profiles[0]) if all(profiles) and all(row == profiles[0] for row in profiles) else None
        if not profile and any(cloud_trash.needs_provider_trash(self, entry) for entry in entries):
            error = SafetyError(self.tr_key('provider_trash_use_online'))
            self.status.setText(str(error))
            if finished:
                finished(None, error)
            return
        engine = self.engine.fork()
        acknowledged = set()
        def action():
            if profile:
                try:
                    if any(cloud_trash.location(self, path) != profile for path in paths):
                        raise SafetyError(cloud_trash.CHANGED)
                    return cloud_trash.execute(self, profile, entries, engine, acknowledged=acknowledged.add)
                except SafetyError as error:
                    if finished is not None and str(error) == cloud_trash.CHANGED:
                        raise PreviewSelectionChanged(self.tr_key('preview_remove_changed')) from None
                    raise
            if any(cloud_trash.needs_provider_trash(self, entry) for entry in entries):
                raise SafetyError(self.tr_key('provider_trash_use_online'))
            try:
                if expected is not None:
                    from .desktop import read_only_helper

                    for path in paths:
                        if not gvfs_ftp_location(path):
                            continue
                        stamp = expected.get(Path(os.path.abspath(path)))
                        if stamp is None:
                            raise PreviewSelectionChanged(str(path))
                        try:
                            version = read_only_helper('gvfs_ftp_media', dict(action='list-version', source=str(path)),
                                                       engine.cancel, timeout=8)['version']
                        except (OSError, TimeoutError):
                            raise PreviewSelectionChanged(str(path)) from None
                        if (version is None or version['size'] != stamp[3] or
                                version['modified'] is not None and version['modified'] != stamp[4] // 10**9):
                            raise PreviewSelectionChanged(str(path))
                if sys.platform == 'linux':
                    from .linux_trash_ui import contains_online_location
                    if contains_online_location(self, paths):
                        raise SafetyError(self.tr_key('provider_trash_use_online'))
                    return engine.trash(paths, expected=expected, desktop=True, approved=approved)
                return engine.trash(paths) if expected is None else engine.trash(paths, expected=expected)
            except PreviewSelectionChanged:
                raise PreviewSelectionChanged(self.tr_key('preview_remove_changed')) from None
        action.engine = engine
        reserved = [pair for path in paths for pair in resources(dict(sources=[str(path)], directory=str(path.parent), move=True))]
        if profile:
            # A second mount can refer to the same cloud account under another
            # path. Reserve known aliases of this provider conservatively.
            reserved += [(root_for(self, alias), True)
                         for alias in (*self.online_profiles, *self.external_cloud_profiles)
                         if alias['kind'] == profile['kind'] and alias != profile]
            reserved += [(root, True) for root in cloud_trash.alias_roots(self, profile['kind'])]
        action.reserved = list(dict.fromkeys(reserved))
        subject = paths[0].name if len(paths) == 1 else f'{len(paths)} {self.tr_key("items")}'
        action.label = self.tr_key('provider_trash' if profile else 'trash') + ' · ' + subject
        def completed(operation, error):
            # Keep a replacement that arrived at the same path during the operation.
            removed_paths = acknowledged
            if not profile and operation:
                removed_paths = {Path(record['source']) for record in operation['records']}
            if removed_paths and not self.closing:
                stamps = {entry.path: entry.cloud_stamp for entry in entries}
                for pane in self.panes:
                    remaining = [entry for entry in pane.model.entries if entry.path not in removed_paths or
                                 (profile and entry.cloud_stamp != stamps.get(entry.path))]
                    if len(remaining) != len(pane.model.entries):
                        pane.model.replace(remaining)
                        pane.selection_changed()
            if (finished is None and profile is None and len(paths) == 1 and
                    history_error_key(error) == 'history_error_read_only' and
                    not remote_location(paths[0])):
                try:
                    job = self.engine.transfers.record_read_only_trash(paths[0])
                except (RuntimeError, sqlite3.Error) as storage_error:
                    self.status.setText(f'{self.tr_key("history_error_read_only")} {storage_error}')
                else:
                    self.transfers.add(job)
                    self.transfers.render()
            if finished:
                finished(operation, error)
        action.finished = completed
        self.run_operation(action)

    def trash_selected(self, *, immediate=False):
        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        entries = self.active.selected()
        if not entries:
            self.status.setText(self.tr_key('no_selection'))
            return
        if sys.platform == 'linux':
            from .cloud_trash import needs_provider_trash
            if not any(needs_provider_trash(self, entry) for entry in entries):
                from .linux_trash_ui import choose
                choose(self, entries, immediate)
                return
            if immediate:
                self.status.setText(self.tr_key('provider_trash_use_online'))
                return
        if self.confirm_removal(entries):
            self.run_trash(entries)

    def zip_selected(self):
        if self.closing or (self.busy and not self.operation_running) or self.active.archive:
            return
        entries = self.active.selected()
        if not entries:
            self.status.setText(self.tr_key('no_selection'))
            return
        directory = self.active.directory
        first = entries[0]
        stem = (first.name if first.directory else Path(first.name).stem) if len(entries) == 1 else directory.name
        preferred = directory / ((stem or 'Archive') + '.zip')
        name, _ = QFileDialog.getSaveFileName(self, self.tr_key('zip_save'), str(preferred), 'ZIP (*.zip)',
                                             options=QFileDialog.DontConfirmOverwrite)
        if not name or self.closing:
            return
        target = Path(os.path.abspath(name if name.lower().endswith('.zip') else name + '.zip'))
        self.prepare_zip(entries, target)

    def prepare_zip(self, entries, target):
        from . import cloud_read, cloud_trash, google_documents, zip_upload
        from .platform_support import validate_component
        from .transfer_store import drop_identity, guards_for, verify_drop
        from .transfers_ui import reservation_path

        paths = [Path(os.path.abspath(entry.path)) for entry in entries]
        online = cloud_trash.location(self, target.parent)
        if online is not None and online.get('external'):
            online = None

        def check():
            validate_component(target.name)
            binding = dict(directory=drop_identity(target.parent, directory=True), sources={}, selection=True)
            drive, cloud_sources = {}, {}
            for index, (path, entry) in enumerate(zip(paths, entries)):
                selection = google_documents.definition(self, entry, directory=entry.directory)
                if selection is not None:
                    drive[index] = selection
                elif profile := cloud_trash.location(self, path):
                    cloud_sources[str(path)] = cloud_read.listed_version(self, profile, entry, directory=entry.directory)
                else:
                    binding['sources'][str(path)] = list(entry.file_stamp) if entry.file_stamp else drop_identity(path, directory=False)
            try:
                destination_stamp = drop_identity(target, directory=False)
            except FileNotFoundError:
                destination_stamp = None
            archive = None
            if online is not None:
                guard = guards_for((target.parent,))[0]
                guard['profile'] = online['id']
                source_guards = guards_for(binding['sources'])
                profiles = self.transfer_mount_profiles(source_guards)
                scope = zip_upload.target_scope(self, online, target,
                                                bool(destination_stamp and destination_stamp[2] == stat.S_IFREG),
                                                threading.Event())
                archive = dict(name=target.name, inputs=list(map(str, paths)),
                               directories=[entry.directory for entry in entries], drive=drive, cloud_sources=cloud_sources,
                               binding=dict(binding, directory=None), guards=source_guards,
                               profiles=profiles, scope=scope, target_guard=guard)
            resources = [(path, False) for path in paths] + [(target, True)]
            reserved = resources + [(reservation_path(path), write) for path, write in resources]
            return binding, destination_stamp, reserved, drive, cloud_sources, archive

        def checked(value, error):
            if self.closing:
                return
            if error:
                self.status.setText(str(error))
                return
            binding, destination_stamp, reserved, drive, cloud_sources, archive = value
            conflict = 'fail'
            if destination_stamp is not None:
                conflict = self.transfer_conflict_choice(target.name, target.parent, destination_stamp[2] == stat.S_IFREG)
                if conflict not in ('replace', 'keep'):
                    return
            if archive is not None:
                try:
                    if conflict != 'keep' and target in paths:
                        raise SafetyError('ZIP-Ziel muss sich von der Auswahl unterscheiden. / Select a different ZIP destination.')
                    guards = [archive.pop('target_guard')]
                    if conflict == 'replace':
                        archive['replace'] = destination_stamp
                    else:
                        archive['scope'].pop('replacement', None)
                    job = self.engine.transfers.create([], target.parent, conflict, guards,
                                                       self.transfer_mount_profiles(guards), archive=archive)
                except Exception as error:
                    self.status.setText(str(error))
                else:
                    self.run_operation(None, transfer_id=job['id'])
                return
            engine = self.engine.fork()

            def action():
                options = dict(binding=binding, conflict=conflict,
                               destination_stamp=destination_stamp if conflict == 'replace' else None)
                if not (drive or cloud_sources):
                    return engine.make_zip(paths, target, **options)
                verify_drop(binding, target.parent, paths)
                engine.progress(0, self.tr_key('zip_cloud_inputs'))
                with tempfile.TemporaryDirectory(prefix='opencommander-zip-inputs-') as cache:
                    for path, version in cloud_sources.items():
                        cloud_read.check_binding(self, path, version)
                    materialized = zip_upload.materialize_inputs(cache, entries, drive, cloud_sources, engine)
                    return engine.make_zip(materialized, target, original_sources=paths, **options)
            action.engine = engine
            action.reserved = reserved
            action.label = self.tr_key('zip') + ' · ' + target.name
            self.run_operation(action)

        task = Task(check)
        task.signals.result.connect(checked, Qt.QueuedConnection)
        self.start_background(task)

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
        expected = None
        archive = pane.archive
        if archive:
            selected = pane.selected()
            expected = pane.archive_stamp
            if (expected is None or pane.listed_location != pane.location() or
                    any(entry.archive_stamp != expected for entry in selected)):
                self.status.setText(ARCHIVE_CHANGED)
                return
            members = [entry.member for entry in selected] if selected else ([pane.prefix] if pane.prefix else None)
        else:
            from .cloud_trash import location
            selected = pane.selected()
            online = location(self, pane.directory)
            if online is not None:
                entries = [entry for entry in selected if not entry.directory and is_archive(entry.path)]
                if entries:
                    self.prepare_online_extraction(entries, online, directory)
                return
            if len(selected) != 1 or selected[0].directory or not is_archive(selected[0].path):
                return
            entry = selected[0]
            archive = entry.path
            if entry.file_stamp:
                expected = entry.file_stamp[:2] + entry.file_stamp[3:]
        self.prepare_extraction(archive, directory, members, expected=expected, view=pane.archive_view)

    def prepare_online_extraction(self, entries, profile, directory):
        from .archive_download import extract, listed_version
        from .cloud_trash import location
        from .transfer_store import drop_identity
        from .transfers_ui import reservation_path

        target_profile = location(self, directory)
        if target_profile is not None and not target_profile.get('external'):
            def requests():
                for entry in entries:
                    try:
                        version = listed_version(self, profile, entry)
                    except SafetyError as error:
                        yield dict(path=str(entry.path), error=str(error))
                    else:
                        yield dict(path=str(entry.path), version=version)

            self.prepare_extraction_upload(requests, directory, target_profile)
            return
        resources = [(entry.path, False) for entry in entries] + [(directory, True)]

        def check():
            binding = dict(directory=drop_identity(directory, directory=True), sources={}, selection=True)
            return binding, resources + [(reservation_path(path), write) for path, write in resources]

        def ready(value, error):
            if self.closing:
                return
            if error:
                self.status.setText(str(error))
                self.operation_finished.emit(error)
                return
            binding, reserved = value
            engine = self.engine.fork()

            def action():
                return extract(self, profile, entries, directory, binding, engine)

            action.engine = engine
            action.reserved = reserved
            action.label = self.tr_key('extract') + ' · ' + ', '.join(entry.name for entry in entries)
            self.run_operation(action)

        task = Task(check)
        task.signals.result.connect(ready, Qt.QueuedConnection)
        self.start_background(task)

    def prepare_extraction(self, archive, directory, members, *, expected=None, flatten=False, binding=None, view=None):
        from .archives import archive_identity
        from .cloud_trash import CHANGED, directory_scope, location
        from .cloud_targets import matches_folder
        from .transfer_store import drop_identity
        from .transfers_ui import reservation_path

        def checked_stamp():
            stamp = archive_identity(archive)
            if expected is not None and stamp != expected:
                raise SafetyError(ARCHIVE_CHANGED)
            return stamp

        target_profile = location(self, directory)
        cloud_folder = (binding or {}).get('cloud_folder')
        if cloud_folder and (target_profile is None or target_profile['id'] != cloud_folder[0]):
            self.status.setText(CHANGED)
            return
        if target_profile is not None and not target_profile.get('external'):
            def requests():
                return [dict(path=str(archive), members=members, expected=checked_stamp(), flatten=flatten)]

            self.prepare_extraction_upload(requests, directory, target_profile, binding=binding, view=view)
            return

        def check():
            stamp = checked_stamp()
            target = binding if binding and binding.get('directory') is not None else dict(
                directory=drop_identity(directory, directory=True), sources={}, selection=True)
            resources = [(archive, False), (directory, True)]
            reserved = resources + [(reservation_path(path), write) for path, write in resources]
            return stamp, target, reserved

        def checked(value, error):
            if self.closing:
                return
            if error:
                self.status.setText(str(error))
                self.operation_finished.emit(error)
                return
            stamp, target, reserved = value
            engine = self.engine.fork()
            def action():
                if cloud_folder:
                    profile = location(self, directory)
                    if not profile or profile['id'] != cloud_folder[0]:
                        raise SafetyError(CHANGED)
                    scope = directory_scope(self, profile, directory, engine.cancel)
                    if not matches_folder(dict(profile=profile['id'], scope=scope), cloud_folder):
                        raise SafetyError(CHANGED)
                return engine.extract_zip(archive, directory, members, flatten=flatten, expected=stamp, drop=target,
                                          original=view.origin if view else None)
            action.engine = engine
            action.reserved = reserved
            action.label = self.tr_key('extract') + ' · ' + archive.name
            self.run_operation(action)

        task = Task(check)
        task.signals.result.connect(checked, Qt.QueuedConnection)
        self.start_background(task)

    def prepare_extraction_upload(self, requests, directory, profile, *, binding=None, view=None):
        from . import cloud_targets, cloud_trash, extract_upload
        from .transfer_store import drop_identity, guards_for, verify_drop

        def check():
            if binding is not None:
                verify_drop(binding, directory)
            directory_stamp = drop_identity(directory, directory=True)
            archives = list(requests())
            source_guards = [] if view else guards_for(
                row['path'] for row in archives if 'version' not in row and 'error' not in row)
            source_profiles = self.transfer_mount_profiles(source_guards)
            guards = guards_for((directory,))
            profiles = self.transfer_mount_profiles(guards)
            scope = cloud_trash.directory_scope(self, profile, directory, threading.Event())
            if not cloud_targets.matches_folder(dict(profile=profile['id'], scope=scope), (binding or {}).get('cloud_folder')):
                raise SafetyError(cloud_trash.CHANGED)
            if (cloud_trash.location(self, directory) != profile or not profiles or
                    drop_identity(directory, directory=True) != directory_stamp):
                raise SafetyError(cloud_trash.CHANGED)
            identifier = None
            if view:
                identifier, snapshot, stamp = extract_upload.capture_input(self.engine, view)
                archives[0].update(path=str(view.origin), snapshot=str(snapshot), expected=stamp)
            return (guards, profiles, dict(inputs=[row['path'] for row in archives], archives=archives,
                                           guards=source_guards, profiles=source_profiles, scope=scope), identifier)

        def ready(value, error):
            identifier = value[3] if value is not None else None
            if self.closing:
                if identifier:
                    extract_upload.clean(self.engine, dict(id=identifier, extraction={}))
                return
            if not error:
                guards, profiles, extraction, identifier = value
                try:
                    job = self.engine.transfers.create([], directory, 'keep', guards, profiles,
                                                       extraction=extraction, identifier=identifier)
                except Exception as failure:
                    error = failure
                    if identifier:
                        extract_upload.clean(self.engine, dict(id=identifier, extraction=extraction))
                else:
                    self.run_operation(None, transfer_id=job['id'])
            if error:
                self.status.setText(str(error))
                self.operation_finished.emit(error)

        task = Task(check)
        task.signals.result.connect(ready, Qt.QueuedConnection)
        self.start_background(task)

    def undo(self, operation_id=None):
        if self.busy:
            return
        if isinstance(operation_id, bool):
            operation_id = None
        if self.engine.history:
            operation = self.engine.undo_target(operation_id)
            if operation and operation['label'] == 'provider_trash' and self.engine.can_undo_provider_trash(operation):
                def restore_provider_objects():
                    records = list(operation['records'])
                    try:
                        self.engine.undo(operation['id'])
                    finally:
                        if listings := getattr(self, 'cloud_listings', None):
                            for record in records:
                                if record not in operation['records']:
                                    listings.note_provider_restore(Path(record['source']))
                self.run_operation(restore_provider_objects)
                return
            webdav_records = [
                record for record in operation['records']
                if 'webdav_rename' in record or (record.get('snapshot_version') == 3 and record['kind'] == 'move')
            ] if operation else []
            if not webdav_records:
                self.run_operation(lambda: self.engine.undo(operation_id))
                return
            from .webdav_rename import profile_for
            from .transfers_ui import conflicts, resources

            engine = self.engine.fork()
            paths = [Path(record[key]) for record in webdav_records for key in ('source', 'destination')]

            def action():
                if any(conflicts(action.reserved, resources(job)) for job in engine.transfers.jobs()):
                    raise SafetyError('Kopierauftrag zuerst fortsetzen oder abbrechen / Resume or cancel the copy job before undo')
                return engine.undo(operation['id'], webdav_main=self)

            action.reserved = self.rename_reservations(paths, profile_for(self, paths[0]))
            action.engine = engine
            action.label = self.tr_key('undo') + ' · ' + paths[0].name
            action.finished = lambda _value, _error: self.refresh_webdav_rename(paths[0].parent)
            self.run_operation(action)
        else:
            self.status.setText(self.tr_key('no_history'))

    def history_visibility_changed(self, visible):
        self.actions['history'].setText(self.tr_key('history') + (' −' if visible else ' +'))
        if visible:
            if self.history_panel.dirty:
                self.reload_history()
            else:
                self.history_panel.load_visible()

    def reload_history(self):
        self.actions['undo'].setEnabled(self.engine.can_undo and not self.busy)
        if self.history_dock.isVisible():
            self.history_panel.reload()
        else:
            self.history_panel.dirty = True

    def toggle_history(self):
        self.history_dock.setVisible(not self.history_dock.isVisible())
        self.settings.setValue('history_visible', self.history_dock.isVisible())

    def choose_folder(self):
        path = QFileDialog.getExistingDirectory(self, self.tr_key('folder'), str(self.active.directory))
        if path:
            self.active.navigate(Path(path))

    def open_computer_root(self):
        from .platform_support import root_directory
        self.active.navigate(root_directory())

    def open_standard_folder(self, location):
        path = QStandardPaths.writableLocation(location)
        if path:
            self.active.navigate(Path(path))

    def focus_path(self):
        self.active.path_edit.setFocus()
        self.active.path_edit.selectAll()

    def duplicate_selected(self):
        if not self.active.archive:
            self.transfer(directory=self.active.directory, duplicate=True)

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
        from .desktop_open import request_open
        request_open(self, entry, choose=True)

    def materialize(self, entry, *, cache=None, cancel=None, prefix=None, report=lambda *_: None, profile=None):
        from . import cloud_read, cloud_trash
        from .google_documents import definition, export
        profile = profile or cloud_read.profile_for(self, entry)
        selection = definition(self, entry) if profile is None else None
        if not entry.member and selection is None and profile is None:
            if entry.cloud_stamp:
                raise SafetyError(cloud_trash.CHANGED)
            return entry.path
        cancel = cancel or threading.Event()

        def check():
            if cancel.is_set():
                raise Cancelled('Abgebrochen / Cancelled')

        check()
        from .platform_support import validate_component
        validate_component(entry.name)
        if cache is None:
            cache = self.state_dir / 'previews'
            cache.mkdir(exist_ok=True, mode=0o700)
        directory = Path(tempfile.mkdtemp(dir=cache))
        target = directory / entry.name
        try:
            if profile is not None:
                return cloud_read.preview(self, profile, entry, target, cancel, report, prefix=prefix,
                                          timeout=30 if prefix is not None else 900)
            if selection is not None:
                export(selection, target, cancel, check)
                return target
            with archive_snapshot(entry.path, entry.archive_stamp) as (archive, _):
                info = file_member(checked_members(archive), entry.member)
                if entry.name != PurePosixPath(info.filename).name:
                    raise SafetyError('Archiveintrag hat sich geändert. Ansicht neu laden. / Archive member changed. Reload the folder.')
                limit = 128 * 1024**2
                if info.file_size > limit:
                    raise SafetyError('Archiv-Vorschau ist auf 128 MiB begrenzt. / Archive preview limit: 128 MiB.')
                with archive.open(info) as inp, target.open('xb') as out:
                    total = 0
                    for block in iter(lambda: inp.read(1024 * 1024), b''):
                        if cancel.is_set():
                            raise Cancelled('Abgebrochen / Cancelled')
                        total += len(block)
                        if total > min(info.file_size, limit):
                            raise SafetyError('Archive preview size limit exceeded')
                        out.write(block)
                    if total != info.file_size:
                        raise SafetyError('Archive size mismatch')
            if cancel.is_set():
                raise Cancelled('Abgebrochen / Cancelled')
            return target
        except Exception:
            shutil.rmtree(directory, ignore_errors=True)
            raise

    def open_entry(self, entry):
        if self.closing:
            return
        if not entry.google_native and media_kind(entry.name):
            self.open_media(entry)
            return
        from .desktop_open import request_open
        request_open(self, entry)

    def open_media(self, entry):
        pane = self.active
        entries = [pane.entry_at(pane.proxy.index(row, 0)) for row in range(pane.proxy.rowCount())]
        entries = [item for item in entries if not item.directory and not item.google_native and media_kind(item.name)]
        if entry not in entries:
            entries = [entry]
        if getattr(self, 'preview_dialog', None) is not None and isValid(self.preview_dialog):
            self.preview_dialog.close()
        self.preview_dialog = MediaViewer(self, entries, entries.index(entry))
        self.preview_dialog.show()

    @staticmethod
    def is_image(path):
        formats = {bytes(value).decode('ascii').lower() for value in QImageReader.supportedImageFormats()}
        return Path(path).suffix.lower().lstrip('.') in formats | {'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'tif', 'tiff', 'svg', 'heic', 'avif'}

    def preview_selected(self):
        entry = self.selected_one()
        if not entry or self.closing:
            return
        if entry.directory or (not entry.member and not entry.google_native and is_archive(entry.path)):
            self.info()
            return
        pdf = Path(entry.name).suffix.lower() == '.pdf'
        if not pdf and not entry.google_native and media_kind(entry.name):
            self.open_media(entry)
        else:
            self.show_preview(entry, pdf=pdf)

    def show_preview(self, entry, *, pdf=False):
        from . import cloud_read
        from .cloud_trash import preview_trash_key
        from .desktop import preview_source_stamp, read_only_helper
        from .path_probe import TEXT_LIMIT
        from .platform_support import native_path

        if getattr(self, 'preview_dialog', None) is not None and isValid(self.preview_dialog):
            self.preview_dialog.close()
        dialog = QDialog(self)
        dialog.setLayoutDirection(self.layoutDirection())
        dialog.setAttribute(Qt.WA_DeleteOnClose)
        dialog.setWindowTitle(entry.name)
        size_desktop_dialog(dialog, 850, 650)
        layout = QVBoxLayout(dialog)
        content_layout = QVBoxLayout()
        layout.addLayout(content_layout, 1)
        profile = cloud_read.profile_for(self, entry)
        text_partial = bool(profile is not None and not pdf and entry.cloud_stamp and entry.cloud_stamp[3] > TEXT_LIMIT + 1)
        progress = None
        if pdf:
            status = QLabel(self.tr_key('loading'))
            status.setAlignment(Qt.AlignCenter)
            status.setWordWrap(True)
            progress = QProgressBar()
            progress.setRange(0, 0)
            progress.setAccessibleName(self.tr_key('loading'))
            content_layout.addWidget(status, 1)
            content_layout.addWidget(progress)
        else:
            area = QTextEdit()
            area.setReadOnly(True)
            area.setFont(QFontDatabase.systemFont(QFontDatabase.FixedFont))
            area.setPlainText(self.tr_key('loading'))
            content_layout.addWidget(area)
            if profile is not None:
                progress = QProgressBar()
                progress.setRange(0, 0)
                progress.setAccessibleName(self.tr_key('loading'))
                content_layout.addWidget(progress)
        action_status = QLabel()
        action_status.setTextFormat(Qt.PlainText)
        action_status.setWordWrap(True)
        action_status.hide()
        layout.addWidget(action_status)
        button = QPushButton(self.tr_key('open_external'))
        button.setAutoDefault(False)
        button.setEnabled(False)
        cancel = threading.Event()
        path = None
        panel = None
        keep_copy = False
        opening = False
        closed = False
        pending_removal = False
        proof = None
        delete = None
        trash_key = preview_trash_key(self, entry) if not entry.member else None

        def report(count, total):
            label = human_size(count)
            if total > 0:
                label += f' / {human_size(total)}'
            task.signals.progress.emit(min(99, count * 100 // total) if total > 0 else -1, label)

        def prepare():
            prepared = self.materialize(entry, cancel=cancel, prefix=TEXT_LIMIT + 1 if profile is not None and not pdf else None,
                                        report=report, profile=profile)
            remote = prepared == entry.path and remote_location(prepared)
            file_proof = None
            if pdf and not entry.member and trash_key == 'trash':
                file_proof = preview_source_stamp(entry.path, cancel, remote=remote)
            if pdf and remote:
                from .media import download_online
                from .platform_support import validate_component
                validate_component(entry.name)
                cache = self.state_dir / 'previews'
                cache.mkdir(exist_ok=True, mode=0o700)
                directory = Path(tempfile.mkdtemp(dir=cache))
                try:
                    prepared = download_online(entry, directory / entry.name, cancel, report)
                except Exception:
                    shutil.rmtree(directory, ignore_errors=True)
                    raise
            try:
                if pdf:
                    if not stat.S_ISREG(prepared.stat().st_mode):
                        return prepared, self.tr_key('pdf_cannot_read'), None
                    return prepared, None, file_proof
                result = read_only_helper('path_probe', dict(action='text-preview', path=str(native_path(prepared))),
                                          cancel, timeout=30)
                file_proof = result.get('proof') if prepared == entry.path and trash_key == 'trash' else None
                return prepared, self.format_text_preview(result), file_proof
            except TimeoutError:
                return prepared, self.tr_key('preview_read_timeout'), None
            except OSError as error:
                return prepared, str(error), None

        def release_copy():
            if path is not None and path != entry.path and closed and not opening and not keep_copy:
                shutil.rmtree(path.parent, ignore_errors=True)

        def done(value, error):
            nonlocal path, panel, proof
            if value:
                path, content, proof = value
            if closed:
                release_copy()
                return
            if progress is not None:
                progress.hide()
            button.setEnabled(path is not None)
            if delete is not None:
                delete.setEnabled(not error and bool(proof or entry.cloud_stamp))
                if not delete.isEnabled():
                    delete.setToolTip(self.tr_key('preview_remove_unverified'))
            if not pdf:
                area.setPlainText(str(error) if error else content)
                return
            if error or content:
                status.setText(str(error) if error else content)
                return
            try:
                from .pdf_preview import PdfPreview
            except ImportError:
                status.setText(self.tr_key('pdf_cannot_read'))
                return
            panel = PdfPreview(path, self.tr_key)
            status.hide()
            content_layout.addWidget(panel, 1)
            panel.load()

        def opened(retain_copy, removal_was_enabled):
            nonlocal keep_copy, opening
            opening = False
            keep_copy |= retain_copy and not text_partial
            if not closed and isValid(button):
                button.setEnabled(True)
                if delete is not None:
                    delete.setEnabled(removal_was_enabled)
            release_copy()
        def open_external():
            nonlocal opening
            if self.closing or opening or pending_removal or path is None:
                return
            from .desktop_open import request_open
            opening = True
            removal_was_enabled = delete is not None and delete.isEnabled()
            button.setEnabled(False)
            if delete is not None:
                delete.setEnabled(False)
            request_open(self, entry, path=None if text_partial else path, parent=dialog,
                         finished=lambda retain: opened(retain, removal_was_enabled))
        button.clicked.connect(open_external)
        def preview_closed():
            nonlocal closed
            closed = True
            cancel.set()
            if panel is not None:
                panel.release()
            release_copy()
        dialog.finished.connect(preview_closed)
        actions = ActionRow(align_right=True)
        actions.addWidget(button)
        if trash_key is not None:
            delete = QPushButton(self.tr_key(trash_key))
            delete.setObjectName('documentPreviewTrash')
            delete.setAutoDefault(False)
            delete.setEnabled(False)

            def removed(value, error):
                nonlocal pending_removal, proof
                pending_removal = False
                if closed or not isValid(dialog):
                    return
                if not error:
                    dialog.close()
                    return
                if isinstance(error, PreviewSelectionChanged):
                    proof = None
                    delete.setEnabled(False)
                else:
                    delete.setEnabled(bool(proof or entry.cloud_stamp))
                button.setEnabled(path is not None)
                action_status.setText(str(error))

            def remove():
                nonlocal pending_removal
                if self.closing or opening or pending_removal or (self.busy and not self.operation_running):
                    return
                if not self.confirm_removal([entry], dialog):
                    return
                pending_removal = True
                delete.setEnabled(False)
                button.setEnabled(False)
                action_status.setText(self.tr_key('preview_remove_pending'))
                action_status.show()
                expected = {Path(os.path.abspath(entry.path)): proof} if proof else None
                self.run_trash([entry], removed, expected=expected)

            delete.clicked.connect(remove)
            actions.addWidget(delete)
        close = QPushButton(self.tr_key('close'))
        close.setAutoDefault(False)
        close.clicked.connect(dialog.close)
        actions.addWidget(close)
        layout.addLayout(actions)
        self.preview_dialog = dialog
        dialog.show()
        task = Task(prepare)
        if progress is not None:
            def downloading(percent, label):
                if not closed:
                    progress.setRange(0, 100 if percent >= 0 else 0)
                    progress.setValue(max(0, percent))
                    progress.setFormat(label)

            task.signals.progress.connect(downloading, Qt.QueuedConnection)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task)

    def format_text_preview(self, result):
        if result['state'] == 'changed':
            return self.tr_key('preview_file_changed')
        if result['state'] == 'unavailable':
            return self.tr_key('preview_read_failed')
        if result['state'] != 'text':
            return self.tr_key('preview_text_unsupported')
        suffix = '\n\n' + self.tr_key('preview_text_truncated') if result['truncated'] else ''
        return result['content'] + suffix

    def info(self):
        entry = self.selected_one()
        if entry:
            from .properties_ui import PropertiesDialog
            self.properties_dialog = PropertiesDialog(self, entry)
            self.properties_dialog.show()

    def help(self):
        from .help_ui import HelpDialog
        dialog = getattr(self, 'help_dialog', None)
        if dialog is None or not isValid(dialog):
            dialog = self.help_dialog = HelpDialog(self)
        dialog.retranslate()
        dialog.show()
        dialog.raise_()
        dialog.activateWindow()

    def refresh_all(self, *, reconnect=False):
        for pane in self.panes:
            pane.refresh(reconnect=reconnect)

    def toggle_hidden(self):
        self.hidden = not self.hidden
        self.hidden_checkbox.setChecked(self.hidden)
        self.settings.setValue('hidden', self.hidden)
        self.actions['hidden'].setChecked(self.hidden)
        for pane in self.panes:
            pane.tree_model.setFilter(QDir.AllDirs | QDir.NoDotAndDotDot | (QDir.Hidden if self.hidden else QDir.Filter(0)))
        self.refresh_all()

    def change_language(self, language):
        previous_language = self.language
        self.language_preference = language_preference(language)
        self.language = interface_language(self.language_preference)
        self.settings.setValue('language', self.language_preference)
        self.settings.sync()
        for key in ('ready', 'checking_destination_name', 'checking_destination_names', 'path_checking', 'path_cancelled'):
            if self.status.text() == text(previous_language, key):
                self.status.setText(self.tr_key(key))
                break
        for pane in self.panes:
            if pane.message.text() == text(previous_language, 'empty'):
                pane.message.setText(self.tr_key('empty'))
        self.retranslate()

    def retranslate(self):
        direction = Qt.RightToLeft if self.language == 'ar' else Qt.LeftToRight
        if self.layoutDirection() != direction:
            self.setLayoutDirection(direction)
            file_splitter = self.content_splitter.widget(0)
            file_splitter.setSizes(file_splitter.sizes())
        for button, key in ((self.location_settings_button, 'location_settings'), (self.transfer_button, 'transfers'),
                            (self.connections_button, 'connections'), (self.places_label, 'places_bar'),
                            (self.tools_button, 'tools'), (self.new_menu_button, 'new_menu')):
            button.setText(self.tr_key(key))
        manage_places = self.tr_key('manage_places')
        self.places_manage.setAccessibleName(manage_places)
        self.places_manage.setToolTip(manage_places)
        for key, action in self.actions.items():
            label = self.tr_key(key)
            if key == 'trash':
                label = {'de': 'Löschen', 'en': 'Delete'}.get(self.language, label)
            action.setText(label)
            action.setToolTip(label + (f' ({action.shortcut().toString()})' if not action.shortcut().isEmpty() else ''))
        self.actions['history'].setText(self.tr_key('history') + (' −' if self.history_dock.isVisible() else ' +'))
        self.mode.set_labels(self.tr_key('copy'), self.tr_key('move'))
        self.hidden_checkbox.setText(self.tr_key('hidden'))
        self.mode.setToolTip(self.tr_key('mode_tooltip'))
        self.cancel_button.setText(self.tr_key('cancel'))
        self.cancel_check_button.setText(self.tr_key('path_cancel'))
        self.pause_button.setText(self.tr_key('pause'))
        self.resume_button.setText(self.tr_key('resume'))
        self.retry_transfer_storage_button.setText(self.tr_key('retry_transfer_storage'))
        self.update_queue_label()
        self.history_dock.setWindowTitle(self.tr_key('history'))
        for pane in self.panes:
            pane.retranslate()
        self.activate(self.active or self.panes[0])
        self.update_places()
        self.reload_history()
        if dialog := getattr(self, 'connections_dialog', None):
            dialog.retranslate()
        if (help_dialog := getattr(self, 'help_dialog', None)) and isValid(help_dialog):
            help_dialog.retranslate()
        if dialog := getattr(self, 'online_dialog', None):
            dialog.retranslate_server_fields()

    def scan_integrations(self):
        if self.integration_scanning or self.closing or self.disconnecting_device:
            return
        from .integrations import invoke
        self.integration_scanning = True
        revision = self.integration_revision
        from .external_cloud import discover
        def scan():
            external = discover()
            try:
                locations = invoke()
            except Exception:
                locations = None  # A broken GVFS service must not hide rclone cloud actions.
            mounts = [] if os.name == 'nt' else mounted_locations()
            return locations, cloud_locations(), external, mounts
        task = Task(scan)
        self.tasks.add(task)
        def done(value, error):
            self.tasks.discard(task)
            self.integration_scanning = False
            if not error and revision == self.integration_revision:
                locations, clouds, external, mounts = value
                if locations is None:
                    locations = self.integration_locations
                from .online_ui import mount_path
                saved_roots = {str(mount_path(self.state_dir, row['id'])) for row in self.online_profiles}
                external = [row for row in external if row['mount_root'] not in saved_roots]
                external_changed = external != self.external_cloud_profiles
                if (external_changed or locations != self.integration_locations or
                        clouds != getattr(self, 'local_cloud_places', {}) or mounts != self.known_mounts):
                    self.accept_device_locations(locations)
                    self.local_cloud_places = clouds
                    self.external_cloud_profiles = external
                    self.update_places(mounts=mounts)
                    dialog = getattr(self, 'connections_dialog', None)
                    if dialog is not None and dialog.isVisible():
                        dialog.render()
                    if external_changed:
                        for pane in self.panes:
                            if pane.remote and not pane.archive:
                                pane.refresh()
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.pool.start(task)

    def accept_device_locations(self, locations):
        from .transfers_ui import reservation_path

        def stamps(rows):
            return {(row['path'], row['id'], row.get('volume_id'), row.get('drive_id'))
                    for row in rows if row.get('mounted') and row.get('path')}

        departed = {Path(path) for path, *_ in stamps(self.integration_locations) - stamps(locations)}
        self.integration_locations = locations
        if not departed or self.closing:
            return
        roots = departed | set(map(reservation_path, departed))

        @lru_cache(maxsize=None)
        def contains(path):
            if any(path.is_relative_to(root) for root in roots):
                return True
            resolved = reservation_path(path)
            return any(resolved.is_relative_to(root) for root in roots)

        for pane in self.panes:
            if pane.leave_detached_mounts(contains) and pane is self.active and not self.disconnecting_device:
                self.status.setText('Datenträger getrennt.' if self.language == 'de' else 'Drive disconnected.')

    def save_online_profiles(self):
        self.settings.setValue('online_profiles', json.dumps(self.online_profiles, ensure_ascii=False))
        self.settings.sync()
        self.update_places()
        dialog = getattr(self, 'connections_dialog', None)
        if dialog is not None and dialog.isVisible():
            dialog.check_saved_clouds()

    def online_locations(self):
        if self.closing:
            return
        from .online_ui import OnlineDialog
        if not hasattr(self, 'online_dialog'):
            self.online_dialog = OnlineDialog(self)
        self.online_dialog.retranslate_server_fields()
        self.online_dialog.show()
        self.online_dialog.raise_()

    def connection_opened(self, path, pane=None):
        (pane or self.active).navigate(path, reconnect=False)
        self.update_places()
        # Both setup dialogs can be modeless siblings. Hide them only after
        # a successful connection, including when a saved place opens directly.
        for name in ('online_dialog', 'connections_dialog'):
            dialog = getattr(self, name, None)
            if dialog is not None:
                timer = getattr(dialog, 'timer', None)
                if timer is not None:
                    timer.stop()
                dialog.hide()

    def show_drawing_compare(self):
        if self.closing:
            return
        existing = getattr(self, 'drawing_dialog', None)
        if existing is not None and isValid(existing) and existing.isVisible():
            existing.raise_()
            existing.activateWindow()
            return
        from .drawing_compare import FORMATS
        from .drawing_dialog import DrawingDialog

        def selected(pane):
            if pane.archive:
                return []
            entries = [pane.entry_at(index) for index in
                       sorted(pane.table.selectionModel().selectedRows(), key=lambda index: index.row())]
            return [entry.path for entry in entries if not entry.directory and not entry.member
                    and not entry.google_native and entry.path.suffix.lower() in FORMATS]

        active = selected(self.active)
        left, right = map(selected, self.panes)
        if len(active) == 2:
            paths = active
        else:
            paths = [choices[0] if len(choices) == 1 else None for choices in (left, right)]
        self.drawing_dialog = DrawingDialog(self, paths)
        self.drawing_dialog.show()

    def show_tools(self, mode):
        if self.closing:
            return
        dialog = getattr(self, 'tools_dialog', None)
        if dialog is not None and isValid(dialog) and dialog.isVisible():
            dialog.raise_()
            return
        if any(pane.archive for pane in (self.panes if mode == 'compare' else [self.active])):
            self.status.setText('Werkzeuge unterstützen keine ZIP-Inhalte / Tools do not support ZIP contents')
            return
        if mode == 'rename' and not self.active.selected():
            self.status.setText(self.tr_key('no_selection'))
            return
        from .tools_ui import ToolsDialog
        self.tools_dialog = ToolsDialog(self, mode)
        self.tools_dialog.show()

    def location_settings(self, selected_path=None):
        if self.closing:
            return
        existing = getattr(self, 'location_settings_dialog', None)
        if existing is not None and isValid(existing) and existing.isVisible():
            if selected_path:
                existing.select_path(selected_path)
            existing.raise_()
            existing.activateWindow()
            return
        from .location_settings import LocationSettingsDialog
        self.location_settings_dialog = LocationSettingsDialog(self, getattr(self, 'known_locations', []))
        if selected_path:
            self.location_settings_dialog.select_path(selected_path)
        self.location_settings_dialog.show()
        self.location_settings_dialog.raise_()
        self.location_settings_dialog.activateWindow()

    def manage_trash(self):
        from .linux_trash_ui import TrashPanel
        if not hasattr(self, 'trash_panel'):
            self.trash_panel = TrashPanel(self)
        self.trash_panel.reload()
        self.trash_panel.open()

    def show_trash(self):
        if self.history_panel.recovery.isChecked():
            self.history_panel.reload()
        else:
            self.history_panel.recovery.setChecked(True)
        self.history_dock.show()
        self.history_dock.raise_()
        self.settings.setValue('history_visible', True)
        self.history_panel.recovery.setFocus(Qt.ShortcutFocusReason)

    def connections(self):
        from .connections_ui import ConnectionsDialog
        if not hasattr(self, 'connections_dialog'):
            self.connections_dialog = ConnectionsDialog(self)
        self.connections_dialog.timer.start(5000)
        self.connections_dialog.show()
        self.connections_dialog.raise_()
        self.connections_dialog.activateWindow()
        self.connections_dialog.refresh()

    def connect_to_server(self):
        self.connections()
        self.connections_dialog.focus_server_address()

    def save_location_preferences(self, rows, *, source=None):
        self.location_preferences = load_preferences(json.dumps(rows, ensure_ascii=False))
        self.settings.setValue('locations', json.dumps(self.location_preferences, ensure_ascii=False))
        self.settings.sync()
        self.update_places()
        dialog = getattr(self, 'connections_dialog', None)
        if dialog is not None and dialog.isVisible():
            dialog.render()
        self.reload_location_settings(source=source)

    def reload_location_settings(self, *, source=None):
        dialog = getattr(self, 'location_settings_dialog', None)
        if dialog is not None and dialog is not source and isValid(dialog) and dialog.isVisible():
            dialog.reload_locations(self.known_locations)

    def saved_smb_locations(self):
        if os.name == 'nt':
            return []
        return [row for row in self.location_preferences if row['path'].startswith('smb://')]

    def remember_smb(self, uri, *, account=None):
        uri = smb_location(uri)
        if uri is None:
            return
        identity = location_identity(uri)
        account = smb_account(uri, account)
        for index, row in enumerate(self.location_preferences):
            if location_identity(row['path']) == identity:
                if account and account != row.get('smb_account'):
                    rows = list(self.location_preferences)
                    rows[index] = dict(row, smb_account=account)
                    self.save_location_preferences(rows)
                return
        saved = dict(path=uri, name=smb_name(uri), enabled=True, custom=True)
        if account:
            saved['smb_account'] = account
        self.save_location_preferences([*self.location_preferences, saved])

    def open_saved_smb(self, uri):
        from .integrations import is_smb_server
        if is_smb_server(uri):
            self.connections()
            self.connections_dialog.request_smb_server(uri)
        else:
            self.open_gvfs_location(uri)

    def open_gvfs_location(self, uri, *, remember=False, finished=None, credentials=None):
        from .integrations import SmbDialogClosed, invoke, smb_login_uri
        if self.closing or self.opening_network_location or self.disconnecting_device:
            return False
        saved_uri = smb_location(uri)
        key = location_identity(saved_uri)
        mount_uri = uri
        if key and credentials is None:
            existing = next((row for row in self.saved_smb_locations() if location_identity(row['path']) == key), None)
            if existing and (account := existing.get('smb_account')):
                mount_uri = smb_login_uri(uri, **account)
        self.opening_network_location = True
        pane = self.active
        revision = pane.generation
        self.status.setText('Verbinden …' if self.language == 'de' else 'Connecting …')

        def complete(result, error):
            self.opening_network_location = False
            if self.closing:
                if finished:
                    finished('')
                return
            path = result.get('path') if not error else None
            if not error:
                self.integration_revision += 1
                self.accept_device_locations(result['mounts'])
            if key:
                if path:
                    self.failed_network_locations.discard(key)
                else:
                    self.failed_network_locations.add(key)
            if isinstance(error, SmbDialogClosed):
                message = ('SMB-Freigabe nicht verbunden. Öffne die Freigabe erneut und melde dich an.'
                           if self.language == 'de' else
                           'SMB share not connected. Reopen the share and sign in.')
            elif error:
                message = ('Netzlaufwerk konnte nicht verbunden werden. ' if self.language == 'de' else
                           'Could not connect the network location. ') + str(error)
            elif not path:
                message = ('Kein Dateipfad für die Freigabe verfügbar. Prüfe, ob gvfs-fuse eingerichtet ist.'
                           if self.language == 'de' else
                           'The share has no local path. Check that gvfs-fuse is installed and running.')
            else:
                if remember and saved_uri:
                    # An already mounted share does not confirm newly supplied credentials.
                    account = None if result.get('existing_smb_login') else credentials
                    self.remember_smb(saved_uri, account=account)
                message = 'Netzlaufwerk verbunden.' if self.language == 'de' else 'Network location connected.'
                if result.get('existing_smb_login'):
                    message = ('Netzlaufwerk geöffnet. Der Desktop verwendet eine vorhandene SMB-Anmeldung.'
                               if self.language == 'de' else
                               'Network location opened with an existing desktop SMB login.')
            self.status.setText(message)
            dialog = getattr(self, 'connections_dialog', None)
            if dialog is not None and dialog.isVisible():
                dialog.render()
            if path and self.active is pane and pane.generation == revision:
                self.connection_opened(Path(path), pane)
            else:
                self.update_places()
            if finished:
                finished(message)

        task = Task(lambda: invoke('connect-location', mount_uri) if credentials is None else
                    invoke('connect-location', uri, credentials=credentials))
        task.signals.result.connect(complete, Qt.QueuedConnection)
        self.start_background(task)
        return True

    def update_places(self, *, mounts=None):
        from . import cloud_trash

        if getattr(self, 'place_drag_active', False):
            self.places_update_pending = True
            return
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
        saved_smb = self.saved_smb_locations()
        claimed_paths = {row['path'] for saved in saved_smb
                         if (row := smb_mount(saved, self.integration_locations, root_only=True))}
        locations += [(item['name'], Path(item['path'])) for item in self.integration_locations
                      if item['path'] and item['path'] not in claimed_paths]
        # Windows' helper already supplies labeled, available drives. Raw logical
        # drive letters can remain after safe USB removal and must not reappear
        # here as an empty folder button. Keep all volume probes off the GUI thread.
        if mounts is None:
            mounts = [] if os.name == 'nt' else mounted_locations()
        self.known_mounts = mounts
        sync_places = getattr(self, 'local_cloud_places', {})
        locations += [(path.name, path) for path in [*mounts, *sync_places]
                      if str(path) not in claimed_paths]
        from .online_ui import mount_path
        from .provider_mounts import register
        if os.name == 'nt':
            from .windows_devices import paths as device_paths
            for device in self.integration_locations:
                if device.get('kind') == 'MTP' and device.get('mounted') and device.get('path'):
                    root = Path(device['path'])
                    if root == device_paths(device['id'])[0] and (root.is_mount() or root.is_junction()):
                        register(root, portable=True)
        online_mounts = [(row['name'], mount_path(self.state_dir, row['id'])) for row in self.online_profiles]
        for _, path in online_mounts:
            if remote_location(path):
                register(path)
        locations += online_mounts
        from .places_ui import external_place_name, local_provider_kind
        locations += [(external_place_name(row, self.language), Path(row['mount_root']))
                      for row in self.external_cloud_profiles]
        trash = PlaceButton(self, self.tr_key('place_trash'), 'trash')
        trash.setObjectName('place')
        trash.setIcon(self.style().standardIcon(QStyle.SP_TrashIcon))
        trash.clicked.connect(self.manage_trash if sys.platform == 'linux' else self.show_trash)
        rows = [dict(key='trash', button=trash)]
        locations_changed = locations != getattr(self, 'known_locations', None)
        self.known_locations = locations
        locations = configured_locations(locations, self.location_preferences)
        seen = set()
        for name, path in locations:
            if path.startswith('smb://'):
                if os.name != 'nt':
                    button = PlaceButton(self, name, path)
                    button.setToolTip(path)
                    button.setObjectName('place')
                    button.setIcon(self.style().standardIcon(QStyle.SP_DriveNetIcon))
                    button.clicked.connect(lambda checked=False, uri=path: self.open_saved_smb(uri))
                    button.edit_place = lambda uri=path: self.location_settings(uri)
                    rows.append(dict(key=path, button=button))
                continue
            path = Path(path)
            if path in seen:
                continue
            seen.add(path)
            button = PlaceButton(self, name, self.place_key(path))
            button.setToolTip(str(path))
            button.setObjectName('place')
            profile = next((row for row in self.online_profiles if mount_path(self.state_dir, row['id']) == path), None)
            device = next((row for row in self.integration_locations if row.get('path') == str(path)), None)
            if device:
                from .integrations import ntfs_mount_message
                if mount_message := ntfs_mount_message(device, self.language):
                    button.setToolTip(f'{path}\n{mount_message}')
            from .external_cloud import root_for
            icon_profile = profile or next((row for row in self.external_cloud_profiles if root_for(self, row) == path), None)
            if icon_profile:
                button.setIcon(provider_icon(icon_profile.get('kind')))
                if icon_profile.get('kind') in cloud_trash.PROVIDER_NAMES:
                    button.cloud_profile = dict(icon_profile)
            elif path in sync_places and (provider := local_provider_kind(path, sync_places)):
                button.setIcon(provider_icon(provider))
            else:
                standard = QStyle.SP_DriveHDIcon if device else QStyle.SP_DirHomeIcon if path == Path.home() else QStyle.SP_DirIcon
                fallback = self.style().standardIcon(standard)
                button.setIcon(QIcon.fromTheme('phone-apple-iphone', fallback)
                               if device and device.get('kind') == 'Apple mobile device' else fallback)
            if profile:
                button.clicked.connect(lambda checked=False, profile=profile: self.open_online_profile(profile))
            elif device and 'ntfs_readonly' in device:
                button.clicked.connect(lambda checked=False, device=device: self.open_device(device))
            else:
                button.clicked.connect(lambda checked=False, path=path: self.active.navigate(path))
            button.edit_place = lambda profile=profile: self.edit_online_profile(profile) if profile else self.location_settings()
            if device and (device.get('eject') or device.get('unmount')):
                button.remove_device = dict(device)
            rows.append(dict(key=button.place_key, button=button, device=device))
        for device in self.integration_locations:
            apple = device.get('kind') == 'Apple mobile device'
            if device.get('path') or (device.get('mounted') and not apple):
                continue
            button = PlaceButton(self, device['name'], 'device:' + device['id'])
            fallback = self.style().standardIcon(QStyle.SP_DriveHDIcon)
            button.setIcon(QIcon.fromTheme('phone-apple-iphone', fallback) if apple else fallback)
            button.setObjectName('unmountedDevice')
            if apple:
                from .integrations import iphone_access_hint
                button.setToolTip(iphone_access_hint(device, self.language) or
                                  ('Zum Öffnen das iPhone entsperren' if self.language == 'de' else 'Unlock the iPhone to open it'))
            else:
                button.setToolTip('Datenträger einbinden und öffnen' if self.language == 'de' else 'Mount and open drive')
            button.clicked.connect(lambda checked=False, device=dict(device): self.open_device(device))
            if device.get('eject') or device.get('unmount'):
                button.remove_device = dict(device)
            button.setEnabled(device['id'] not in getattr(self, 'opening_devices', set()))
            rows.append(dict(key=button.place_key, button=button, device=device))
        # Disambiguate only visible collisions. Keep original labels, ordering
        # keys and actions intact when a namesake is mounted or removed.
        counts = Counter(row['button'].text() for row in rows)
        for row in rows:
            button = row['button']
            device = row.get('device')
            if device and counts[button.text()] > 1 and (node := device.get('block_device')):
                suffix = f'USB {node}' if device.get('kind') == 'USB' else node
                button.setText(f'{button.text()} ({suffix})')
        self.place_buttons = [row['button'] for row in ordered_places(rows, self.place_order)]
        for button in self.place_buttons:
            hint = 'Zum Umsortieren ziehen; Rechtsklick für Optionen.' if self.language == 'de' else 'Drag to reorder; right-click for options.'
            button.setToolTip((button.toolTip() + '\n' + hint).strip())
            button.setContextMenuPolicy(Qt.CustomContextMenu)
            button.customContextMenuRequested.connect(lambda point, button=button: self.place_menu(button, point))
            self.places.addWidget(button)
        self.places.addStretch()
        if locations_changed:
            self.reload_location_settings()
        if self.active and self.panes:
            for pane in self.panes:
                pane.tabs.refresh_titles()
                pane.sync_cloud_tree()
            self.activate(self.active)

    def place_key(self, path):
        from .online_ui import mount_path
        if str(path).startswith('smb://'):
            return str(path)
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
        self.places.removeWidget(moving)
        self.places.insertWidget(buttons.index(moving), moving)
        self.save_place_order([button.place_key for button in buttons])

    def save_place_order(self, keys, *, source=None):
        saved = self.place_order
        if source is not None:
            saved = merge_place_order(saved, [button.place_key for button in self.place_buttons])
        self.place_order = merge_place_order(saved, keys)
        self.settings.setValue('place_order', json.dumps(self.place_order))
        self.settings.sync()
        self.reload_location_settings(source=source)

    def place_menu(self, button, point):
        menu = QMenu(button)
        index = self.place_buttons.index(button)
        step = -1 if self.layoutDirection() == Qt.LeftToRight else 1
        for title, offset in [(self.tr_key('place_move_left'), step), (self.tr_key('place_move_right'), -step)]:
            action = menu.addAction(title)
            action.setEnabled(0 <= index + offset < len(self.place_buttons))
            action.triggered.connect(lambda checked=False, offset=offset: self.reorder_place(
                button.place_key, self.place_buttons[index + offset].place_key, offset < 0))
        if hasattr(button, 'cloud_profile'):
            from .properties_ui import CloudPlaceDialog
            profile = button.cloud_profile
            menu.addAction(self.tr_key('info'), lambda: CloudPlaceDialog(self, profile).show())
        if hasattr(button, 'edit_place'):
            menu.addSeparator()
            menu.addAction(self.tr_key('place_edit'), button.edit_place)
        if hasattr(button, 'remove_device'):
            device = button.remove_device
            caption = self.tr_key('device_safe_eject' if device.get('eject') else 'connection_disconnect')
            menu.addAction(caption, lambda: self.disconnect_device(device))
        menu.exec(button.mapToGlobal(point))

    def open_device(self, device, finished=None):
        from subprocess import TimeoutExpired
        from .integrations import invoke, iphone_access_hint, ntfs_mount_message

        if self.closing or self.disconnecting_device:
            return False
        apple = device.get('kind') == 'Apple mobile device'
        de = self.language == 'de'

        def status(message):
            self.status.setText(message)
            if finished:
                finished(message)

        if hint := iphone_access_hint(device, self.language):
            status(hint)
            if device['id'] == 'iphone:setup':
                self.scan_integrations()
            return False
        if device.get('mounted') and device.get('path'):
            self.connection_opened(Path(device['path']))
            if mount_message := ntfs_mount_message(device, self.language):
                status(mount_message)
            return False
        pending = getattr(self, 'opening_devices', set())
        self.opening_devices = pending
        if device['id'] in pending:
            return False
        pending.add(device['id'])
        pane = self.active
        generation = pane.generation
        self.status.setText(('Einbinden: ' if de else 'Mounting: ') + device['name'])
        self.update_places()
        task = Task(lambda: invoke('mount', device['id']))
        def done(locations, error):
            pending.discard(device['id'])
            if self.closing:
                return
            if isinstance(error, TimeoutExpired):
                status('Zeitüberschreitung beim Einbinden. Prüfe das Laufwerk und mögliche Systemabfragen.'
                       if de else 'Mount timed out. Check the drive and any system prompts.')
                self.scan_integrations()
            elif error:
                hint = ('Entsperre das iPhone und bestätige „Vertrauen“. ' if de else
                        'Unlock the iPhone and tap Trust. ') if apple else ''
                status(hint + str(error))
            else:
                self.integration_revision += 1
                self.accept_device_locations(locations)
                mounted = next((row for row in locations if row.get('mounted') and row.get('path') and
                                (row.get('volume_id') == device['id'] or row['id'] == device['id'])), None)
                if mounted:
                    if pane is self.active and pane.generation == generation:
                        self.connection_opened(Path(mounted['path']), pane)
                    message = ('Bereit: ' if de else 'Ready: ') + mounted['name']
                    if mount_message := ntfs_mount_message(mounted, self.language):
                        message += ' · ' + mount_message
                    status(message)
                elif apple:
                    status('Kein lokaler iPhone-Pfad verfügbar. Prüfe gvfs-fuse und verbinde das iPhone erneut.' if de else
                           'No local iPhone path available. Check gvfs-fuse and reconnect the iPhone.')
                else:
                    status('Kein Dateipfad verfügbar. Datenträger erneut auswählen. / No file path available; select the drive again.')
            self.update_places()
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task)
        return True

    def disconnect_device(self, selected, *, parent=None, finished=None):
        from .integrations import invoke
        from .transfers_ui import reservation_path, resources

        key = selected.get('mount_id') or selected['id']

        def report(message):
            self.status.setText(message)
            if finished:
                finished(message)

        def prepare():
            if (self.closing or self.busy or self.disconnecting_device or self.opening_network_location
                    or getattr(self, 'opening_devices', set())):
                report(self.tr_key('connection_operation_busy'))
                return None
            device = next((row for row in self.integration_locations if row['id'] == key), None)
            unmounted_eject = (device and not device.get('mounted') and device.get('eject') and
                               device.get('physical_removal') and device.get('drive_id') and os.name != 'nt')
            if (not device or not (device.get('mounted') or unmounted_eject) or
                    device.get('mounted') != selected.get('mounted') or device.get('path') != selected.get('path') or
                    any(field in selected and device.get(field) != selected[field]
                        for field in ('volume_id', 'drive_id', 'physical_removal')) or
                    not (device.get('eject') or device.get('unmount'))):
                report(self.tr_key('connection_changed'))
                return None
            mounts = [device]
            if device.get('physical_removal') and device.get('drive_id'):
                mounts = [row for row in self.integration_locations if row.get('mounted') and
                          row.get('drive_id') == device['drive_id']]
            paths = {Path(row['path']) for row in mounts if row.get('path')}
            if paths:
                targets = paths | set(map(reservation_path, paths))
                try:
                    jobs = self.engine.transfers.jobs()
                except Exception:
                    report(self.tr_key('device_transfer_check_failed'))
                    return None
                if any(root == path or root in path.parents or path in root.parents
                       for job in jobs for path, _ in resources(job) for root in targets):
                    report(self.tr_key('connection_transfer_in_use'))
                    return None
            return device, mounts

        plan = prepare()
        if plan is None:
            return False
        if parent is not None:
            title = self.tr_key('device_safe_eject' if plan[0].get('eject') else 'connection_disconnect')
            if QMessageBox.question(parent, title, selected['name']) != QMessageBox.Yes:
                return False
            plan = prepare()
            if plan is None:
                return False
        device, mounts = plan
        self.disconnecting_device = self.busy = True
        self.integration_revision += 1
        action = 'eject' if device['eject'] else 'unmount'
        affected_ids = {row['id'] for row in mounts}
        drive_id = device.get('drive_id') if device.get('physical_removal') else None
        request = key if os.name == 'nt' else dict(mount_id=key,
            drive_id=device.get('drive_id'), physical_removal=bool(device.get('physical_removal')),
            mounts=[(row['id'], row.get('volume_id'), row.get('path')) for row in mounts])
        if not device['mounted']:
            request.update(mount_id=None, unmounted_volume_id=key)
        self.status.setText(self.tr_key('connection_disconnecting'))
        self.progress.setRange(0, 0)
        self.progress.show()
        self.cancel_button.hide()
        task = Task(lambda: invoke(action, request))

        def done(locations, error):
            self.integration_revision += 1
            if not error:
                self.accept_device_locations(locations)
                self.update_places()
                dialog = getattr(self, 'connections_dialog', None)
                if dialog is not None and dialog.isVisible():
                    dialog.render()
            self.disconnecting_device = self.busy = False
            self.progress.hide()
            remaining = [] if error else [
                row for row in locations
                if (row.get('mounted') and row['id'] in affected_ids)
                or (drive_id and row.get('drive_id') == drive_id)
            ]
            if error:
                report(str(error))
            elif remaining:
                mounted_names = dict.fromkeys(row['name'] for row in remaining if row.get('mounted') and row.get('name'))
                message = self.tr_key('device_disconnect_unconfirmed')
                if mounted_names:
                    message += '\n' + '\n'.join(mounted_names)
                report(message)
            else:
                report(self.tr_key('device_disconnected'))
            if error or remaining:
                self.scan_integrations()
            self.transfers.pump()

        task.signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task)
        return True

    def edit_online_profile(self, profile, *, reconnect=False):
        if self.closing:
            return
        self.online_locations()
        dialog = self.online_dialog
        if dialog.pending or dialog.pending_keyring or dialog.pending_drive_check:
            return
        dialog.reload(select_id=profile['id'])
        if (dialog.saved.currentData() or {}).get('id') == profile['id']:
            dialog.edit_saved()
            if reconnect:
                dialog.reconnect_saved()

    def saved_online_location(self, directory):
        from .online_ui import mount_path
        return next((profile for profile in self.online_profiles
                     if directory.is_relative_to(mount_path(self.state_dir, profile['id']))), None)

    def open_online_profile(self, profile, *, pane=None, saved_path=None):
        if self.closing:
            return
        from .online_ui import FuseUnavailable, mount_profile, mount_path
        pane = pane or self.active
        identifier = profile['id']
        if identifier == getattr(self, 'disconnecting_online', None):
            self.status.setText(self.tr_key('connection_disconnecting'))
            return
        self.__dict__.setdefault('server_secrets', {})
        path = mount_path(self.state_dir, identifier)
        relative = saved_path.relative_to(path) if saved_path is not None else Path()
        restored = saved_path is not None
        def opened(root, target_pane, child, from_tab):
            if from_tab:
                if remote_location(root):
                    target_pane.navigate(root / child, target_pane.archive, target_pane.prefix,
                                         remember=False, activate=False, reconnect=False,
                                         select_name=getattr(target_pane, 'return_selection', None),
                                         search_hit=getattr(target_pane, 'return_search_hit', None))
                else:
                    target_pane.show_connection_error(self.tr_key('saved_location_disconnected'))
            else:
                self.connection_opened(root, target_pane)
        if remote_location(path):
            opened(path, pane, relative, restored)
            return
        pending = self.__dict__.setdefault('opening_online', {})
        destinations = self.__dict__.setdefault('online_destinations', {})
        request = pane.generation, relative, restored
        if identifier in pending:
            destinations[identifier][pane] = request
            return
        if (profile.get('server_login') and profile.get('secret_required', profile.get('auth_mode') == 'password')
                and not profile.get('remember_secret') and identifier not in self.server_secrets):
            token = profile.get('kind') == 'webdav' and profile.get('auth_mode') == 'token'
            if restored:
                pane.show_connection_error(self.tr_key('saved_location_credentials'), repair=token)
                return
            if token or (os.name != 'nt' and profile.get('kind') in ('sftp', 'ftp', 'ftps', 'webdav')):
                # Let legacy session-only logins use the same keyring option as new ones.
                self.edit_online_profile(profile)
                return
            secret, accepted = QInputDialog.getText(self, profile['name'],
                'Passwort / Passphrase' if self.language == 'de' else 'Password / Passphrase', QLineEdit.Password)
            if not accepted:
                return
            if not secret or any(c in secret for c in '\r\n\x00'):
                self.status.setText('Passwort/Passphrase erforderlich / Password or passphrase required')
                return
            self.server_secrets[identifier] = secret
        cancel = threading.Event()
        pending[identifier] = cancel
        destinations[identifier] = {pane: request}
        self.status.setText(('Verbinden: ' if self.language == 'de' else 'Connecting: ') + profile['name'])
        task = Task(lambda: mount_profile(self, dict(profile), cancel))
        def done(path, error):
            pending.pop(identifier, None)
            requested = [(target, child, from_tab) for target, (generation, child, from_tab) in
                         destinations.pop(identifier).items() if target.generation == generation]
            if self.closing or not requested:
                return
            if error:
                if isinstance(error, FuseUnavailable):
                    self.status.setText(str(error))
                    for target, _, from_tab in requested:
                        if from_tab:
                            target.show_connection_error(str(error), repair=False)
                    if any(not from_tab for _, _, from_tab in requested):
                        from .online_ui import show_fuse_setup
                        expected = dict(profile)
                        def retry():
                            current = next((row for row in self.online_profiles if row['id'] == identifier), None)
                            if current == expected:
                                for target, child, from_tab in requested:
                                    saved = mount_path(self.state_dir, identifier) / child if from_tab else None
                                    self.open_online_profile(current, pane=target, saved_path=saved)
                        show_fuse_setup(self, self, error, retry)
                    return
                self.status.setText(str(error) + ' · Rechtsklick auf Ort → Bearbeiten / Right-click location → Edit')
                from .cloud_config import CloudSetupError
                needs_repair = isinstance(error, CloudSetupError) or getattr(error, 'authentication', False)
                for target, _, from_tab in requested:
                    if from_tab:
                        target.show_connection_error(str(error), repair=needs_repair)
                if (isinstance(error, CloudSetupError) or (profile.get('kind') == 'webdav' and needs_repair)) and any(
                        not from_tab for _, _, from_tab in requested):
                    self.edit_online_profile(profile, reconnect=True)
            else:
                for target, child, from_tab in requested:
                    opened(path, target, child, from_tab)
                self.status.setText(('Verbunden: ' if self.language == 'de' else 'Connected: ') + profile['name'])
                self.update_places()
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.start_background(task)

    def toggle_theme(self):
        self.dark = not self.dark
        self.settings.setValue('dark', self.dark)
        self.apply_theme()
        self.activate(self.active)
        dialog = getattr(self, 'location_settings_dialog', None)
        if dialog is not None and isValid(dialog):
            dialog.theme_checkbox.blockSignals(True)
            dialog.theme_checkbox.setChecked(self.dark)
            dialog.theme_checkbox.blockSignals(False)

    def apply_theme(self):
        bg, panel, inset, fg, muted, border, selection = (
            ('#171e2d', '#242e40', '#1c2638', '#e8eef9', '#afbed3', '#40516b', '#334f76') if self.dark else
            ('#eaf0fa', '#ffffff', '#f0f4fc', '#202c43', '#53647c', '#c9d6e8', '#dceaff'))
        blue, green, gold, red = (
            ('#88baff', '#79dcb9', '#f1c36d', '#ff919c') if self.dark else
            ('#185bb5', '#147454', '#885400', '#b42338'))
        check_icon = (Path(__file__).parent / 'assets/check.svg').as_posix()
        self.setStyleSheet(f'''
            QMainWindow, QDialog, QWidget#places, QWidget#onlineBody, QWidget#scrollBody, QScrollArea {{ background: {bg}; border: none; }}
            QWidget {{ color: {fg}; font-family: "DejaVu Sans"; font-size: 12px; }}
            QFrame#pane {{ background: {panel}; border: 1px solid {border}; border-radius: 10px; }}
            QFrame#pane[side="1"] {{ border-top: 3px solid {blue}; }}
            QFrame#pane[side="2"] {{ border-top: 3px solid {green}; }}
            QFrame#pane[side="1"][activePane="true"] {{ border: 2px solid {blue}; border-top: 3px solid {blue}; }}
            QFrame#pane[side="2"][activePane="true"] {{ border: 2px solid {green}; border-top: 3px solid {green}; }}
            QFrame#paneSection, QFrame#placesStrip, QFrame#topBar {{ background: {panel}; border: 1px solid {border}; border-radius: 8px; }}
            QScrollArea#placesScroll, QWidget#places {{ background: {panel}; }}
            QLabel#paneSectionHeading {{ background: {inset}; color: {blue}; font-weight: 700; padding: 4px 6px; }}
            QFrame#pane[side="2"] QLabel#paneSectionHeading {{ color: {green}; }}
            QLabel#placesHeading {{ color: {muted}; font-weight: 700; }}
            QTextBrowser#offlineHandbook {{ background: {panel}; border: 1px solid {border}; border-radius: 6px; padding: 8px; }}
            QTabBar#folderTabs::tab {{ padding: 5px 8px; margin-right: 4px; border: 1px solid {border}; border-radius: 4px; background: {inset}; }}
            QTabBar#folderTabs::tab:selected {{ background: {selection}; font-weight: 650; }}
            QToolButton#addFolderTab {{ padding: 4px 8px; }}
            QToolButton#paneConnectionActions {{ color: {blue}; padding: 4px 6px; }}
            QToolButton#closeFolderTab {{ padding: 0; border: none; background: transparent; color: {muted}; font-size: 14px; }}
            QToolButton#closeFolderTab:hover {{ color: {red}; background: {inset}; }}
            QWidget#historyCard {{ background: {inset}; border: 1px solid {border}; border-radius: 8px; }}
            QWidget#historyCard[keyboardSelected="true"] {{ border: 2px solid {blue}; }}
            QWidget#transferOverview, QWidget#transferBody, QWidget#transferItems, QScrollArea#transferScroll {{ background: {bg}; border: none; }}
            QLabel {{ background: transparent; }}
            QLabel#historyHeading {{ font-weight: 650; }}
            QLabel#historyWarning {{ color: {gold}; }}
            QLabel#transferTitle {{ font-weight: 600; }}
            QLabel#transferTitle[transferState="complete"] {{ color: {green}; }}
            QLabel#transferTitle[transferState="unconfirmed"],
            QLabel#transferTitle[transferState="paused"], QLabel#transferTitle[transferState="pausing"] {{ color: {gold}; }}
            QLabel#transferTitle[transferState="blocked"] {{ color: {red}; }}
            QLabel#brand {{ color: {fg}; font-size: 19px; font-weight: 700; }}
            QLabel#muted {{ color: {muted}; font-size: 11px; }}
            QLineEdit, QComboBox, QSpinBox {{ background: {inset}; border: 1px solid {border}; padding: 7px; border-radius: 5px; selection-background-color: {selection}; selection-color: {fg}; }}
            QDialog#CommanderSearch, QDialog#CommanderSearch QWidget#scrollBody, QDialog#CommanderSearch QScrollArea,
            QDialog#CommanderSearch QListView {{ background: {'#1c1c1e' if self.dark else '#ffffff'}; }}
            QDialog#CommanderSearch QLineEdit {{ background: {'#050505' if self.dark else '#f4f4f6'}; }}
            QDialog#CommanderSearch QPushButton, QCheckBox#CommanderSearchMatchCase {{
                color: {blue}; background: transparent; border-color: transparent;
            }}
            QDialog#CommanderSearch QPushButton:hover, QDialog#CommanderSearch QPushButton:focus {{
                color: {fg}; background: {selection}; border-color: {blue};
            }}
            QDialog#CommanderSearch QPushButton:disabled {{ color: {muted}; }}
            QSpinBox QLineEdit {{ background: transparent; border: none; padding: 0; }}
            QPushButton, QToolButton {{ background: {panel}; border: 1px solid {border}; border-radius: 5px; padding: 7px 10px; }}
            QPushButton:hover, QToolButton:hover, QToolButton:checked {{ background: {selection}; }}
            QFrame#topBar QPushButton, QFrame#topBar QToolButton {{ padding: 5px 8px; }}
            QDialog#EntryProperties QPushButton:focus {{ border: 2px solid {blue}; padding: 6px 9px; }}
            QFrame#topBar QPushButton:focus, QFrame#topBar QToolButton:focus {{ border: 1px dashed {blue}; }}
            QPushButton:disabled, QToolButton:disabled {{ color: {muted}; }}
            QToolButton#transferSegment {{ padding: 4px 8px; background: {inset}; }}
            QToolButton#transferSegment:hover {{ background: {selection}; }}
            QToolButton#transferSegment:checked {{ background: {selection}; border-color: {blue}; }}
            QPushButton[actionKind="new_folder"], QPushButton[actionKind="tools"] {{ background: {'#173f2a' if self.dark else '#e9f8ef'}; color: {green}; border-color: {green}; }}
            QToolButton[actionKind="rename"], QToolButton[actionKind="preview"], QToolButton[actionKind="search"] {{ background: {'#1f344d' if self.dark else '#e8f1ff'}; color: {blue}; border-color: {blue}; }}
            QToolButton[actionKind="trash"] {{ background: {'#51231f' if self.dark else '#ffe4e0'}; color: {red}; border-color: {red}; }}
            QToolButton[actionKind="zip"], QToolButton[actionKind="extract"], QToolButton[actionKind="undo"] {{ background: {'#4b3514' if self.dark else '#fff4d8'}; color: {gold}; border-color: {gold}; }}
            QToolButton[actionKind="history"] {{ background: {inset}; }}
            QWidget#actionToolbar QToolButton:hover, QWidget#actionToolbar QPushButton:hover {{ background: {selection}; }}
            QWidget#actionToolbar QToolButton:disabled, QWidget#actionToolbar QPushButton:disabled {{ color: {muted}; border-color: {border}; }}
            QPushButton#paneBack, QPushButton#paneForward {{ color: {blue}; background: transparent; border-color: transparent; font-size: 20px; padding: 0; }}
            QPushButton#paneBack:hover:enabled, QPushButton#paneForward:hover:enabled {{ background: {selection}; }}
            QPushButton#paneBack:focus, QPushButton#paneForward:focus {{ border-color: {blue}; }}
            QPushButton#paneBack:disabled, QPushButton#paneForward:disabled {{ color: {muted}; }}
            QPushButton#place, QPushButton#unmountedDevice {{ background: {inset}; color: {blue}; padding: 3px 8px; }}
            QCheckBox {{ spacing: 7px; padding: 4px; }}
            QCheckBox::indicator, QTableWidget#locationOrderTable::indicator {{ width: 18px; height: 18px; border: 1px solid {border}; border-radius: 4px; background: {inset}; }}
            QCheckBox::indicator:checked, QTableWidget#locationOrderTable::indicator:checked {{ background: {green}; border: 2px solid {green}; image: url("{check_icon}"); }}
            QCheckBox#modeSwitch::indicator {{ width: 42px; height: 22px; border-radius: 11px; background: {blue}; }}
            QCheckBox#modeSwitch::indicator:checked {{ background: {green}; }}
            QTreeView, QTableView, QListView, QTextEdit {{ background: {panel}; alternate-background-color: {inset}; border: none; selection-background-color: {selection}; selection-color: {fg}; }}
            QTreeView::item {{ height: 29px; }}
            QHeaderView::section {{ background: {inset}; color: {muted}; border: none; padding: 8px 5px; font-size: 11px; }}
            QTableView#paneFiles QHeaderView::section {{ background: {panel}; color: {blue}; padding: 5px 4px; }}
            QSplitter::handle {{ background: {bg}; width: 8px; }}
            QScrollBar:vertical {{ background: {inset}; width: 13px; }}
            QScrollBar:horizontal {{ background: {inset}; height: 13px; }}
            QScrollBar::handle {{ background: {border}; border-radius: 5px; }}
            QScrollBar::handle:hover, QScrollBar::handle:pressed {{ background: {muted}; }}
            QScrollBar::handle:vertical {{ min-height: 24px; }}
            QScrollBar::handle:horizontal {{ min-width: 24px; }}
            QScrollBar::sub-line, QScrollBar::add-line {{ width: 0; height: 0; }}
            QScrollBar::sub-page, QScrollBar::add-page {{ background: transparent; }}
            QProgressBar {{ background: {inset}; border: 1px solid {border}; border-radius: 4px; height: 8px; }}
            QProgressBar::chunk {{ background: #6caaff; }}
            QMenu, QComboBox QAbstractItemView {{ background: {panel}; color: {fg}; }}
            QMenu::item:selected {{ background: {selection}; }}
            QMenu::item:disabled {{ color: {muted}; }}
        ''')

    def cloud_session_profiles(self):
        # A request already in flight can rotate the token after the user
        # removes a shortcut. Keep only its vault identity until process exit.
        profiles = self.detached_cloud_sessions.copy()
        profiles.update((p['id'], dict(p)) for p in self.online_profiles if p.get('cloud_keyring'))
        return tuple(profiles.values())

    def save_cloud_sessions_on_exit(self, profiles):
        from . import cloud_vault
        self.cloud_exit_pending = True
        task = Task(lambda: cloud_vault.flush(self.state_dir, profiles))

        def resume(allow_close):
            self.cloud_exit_pending = False
            self.cloud_exit_handled = allow_close
            QTimer.singleShot(0, self.close)

        def saved(_, error):
            if not error:
                resume(True)
                return
            box = QMessageBox(QMessageBox.Warning, 'OpenCommander', self.tr_key('cloud_exit_failed'),
                              QMessageBox.NoButton, self)
            box.setObjectName('cloudSaveOnExit')
            box.setAttribute(Qt.WA_DeleteOnClose)
            retry = box.addButton(self.tr_key('retry_transfer_storage'), QMessageBox.AcceptRole)
            leave = box.addButton(self.tr_key('quit_without_cloud_save'), QMessageBox.DestructiveRole)
            box.setDefaultButton(retry)
            box.finished.connect(lambda _: resume(box.clickedButton() == leave))
            box.open()

        task.signals.result.connect(saved, Qt.QueuedConnection)
        self.start_background(task)

    def closeEvent(self, event):
        if getattr(self, 'cloud_exit_pending', False):
            event.ignore()
            return
        wizard = getattr(self, 'online_dialog', None)
        if getattr(wizard, 'pending_drive_check', False) and not wizard.pending:
            wizard.reject()
        if getattr(wizard, 'pending_keyring', False):
            event.ignore()
            wizard.show()
            wizard.raise_()
            wizard.activateWindow()
            return
        if self.busy and self.cancel_requested:
            self.status.setText('Abbruch wird abgeschlossen … / Finishing cancellation …')
            QTimer.singleShot(100, self.close)
            event.ignore()
            return
        if self.busy and self.active_transfer_id:
            self.closing = True
            self.transfers_paused = True
            self.transfers.pause_all()
            self.status.setText('Kopierstand wird gespeichert … / Saving copy progress …')
            QTimer.singleShot(100, self.close)
            event.ignore()
            return
        if self.busy or self.opening_network_location or getattr(self, 'opening_devices', set()) or (hasattr(self, 'connections_dialog') and self.connections_dialog.pending) or (hasattr(self, 'online_dialog') and self.online_dialog.pending):
            self.status.setText(self.tr_key('quit_busy'))
            event.ignore()
            return
        self.closing = True
        self.drive_clipboard.release()
        for cancel in tuple(self.document_reads):
            cancel.set()
        for cancel in getattr(self, 'opening_online', {}).values():
            cancel.set()
        self.integration_timer.stop()
        for pane in self.panes:
            pane.refresh_timer.stop()
            if pane.watcher.directories():
                pane.watcher.removePaths(pane.watcher.directories())
        if hasattr(self, 'connections_dialog'):
            self.connections_dialog.timer.stop()
            self.connections_dialog.stop_checks()
        # Listing workers must finish before their signal receivers are destroyed.
        if getattr(self, 'preview_dialog', None) is not None and isValid(self.preview_dialog):
            self.preview_dialog.close()
        self.thumbnails.cancel_for_pane()
        self.history_panel.cancel_previews()
        for pane in self.panes:
            pane.load_cancel.set()
            pane.cloud_tree.leave()
            pane.cancel_path_check()
            pane.cancel_archive_open()
        dialog = getattr(self, 'tools_dialog', None)
        if dialog is not None and isValid(dialog):
            dialog.cancel.set()
        if (self.tasks or self.pool.activeThreadCount() or self.operation_pool.activeThreadCount() or
                self.transfers.pool.activeThreadCount() or self.thumbnails.has_running_tasks() or
                self.history_panel.preview_pool.activeThreadCount()):
            self.status.setText('Hintergrundzugriffe werden beendet … / Finishing background requests …')
            QTimer.singleShot(100, self.close)
            event.ignore()
            return
        if not getattr(self, 'checked_failed_pcloud_mounts', False):
            self.checked_failed_pcloud_mounts = True
            profiles = tuple(profile for profile in self.online_profiles if profile['kind'] == 'pcloud')
            if profiles:
                from .online_ui import release_failed_pcloud_upload_mounts
                self.start_background(Task(lambda: release_failed_pcloud_upload_mounts(
                    self.state_dir, profiles, self.engine.transfers.jobs())))
                QTimer.singleShot(100, self.close)
                event.ignore()
                return
        if getattr(self, 'use_cloud_keyring', False) and not getattr(self, 'cloud_exit_handled', False):
            profiles = self.cloud_session_profiles()
            if profiles:
                event.ignore()
                self.save_cloud_sessions_on_exit(profiles)
                return
        self.transfers.timer.stop()
        for pane in self.panes:
            if pane.archive_view:
                pane.model.replace([])
                pane.archive_view = None
            for tab in pane.tabs.tabs:
                if tab.archive_view:
                    tab.archive_view.cache.cleanup()
                tab.archive_view = None
        self.settings.setValue('geometry', self.saveGeometry())
        self.settings.sync()
        event.accept()
