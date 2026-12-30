"""In-window file dragging: preview first, transfer only on mouse release."""
import os
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory
import time
from zipfile import BadZipFile
from .operations import SafetyError, make_private_directory, unpack_archive
from .platform_support import is_link, native_path
from PySide6.QtCore import QObject, QEvent, Qt, QTimer, QPoint, QRect, QModelIndex, QPersistentModelIndex
from PySide6.QtGui import QCursor
from PySide6.QtWidgets import QApplication, QLabel, QRubberBand
from .drag_visuals import object_cursor


ARCHIVE_EXPORT_MAX_AGE = 24 * 60 * 60
ARCHIVE_EXPORT_PREFIX = 'export-'


def prune_archive_exports(state_dir):
    directory = native_path(state_dir / 'archive-drag-exports')
    if not directory.is_dir() or is_link(directory):
        return
    cutoff = time.time() - ARCHIVE_EXPORT_MAX_AGE
    for staged in directory.iterdir():
        suffix = staged.name.removeprefix(ARCHIVE_EXPORT_PREFIX)
        if suffix == staged.name or len(suffix) != 32 or any(char not in '0123456789abcdef' for char in suffix):
            continue
        try:
            if not is_link(staged) and staged.is_dir() and staged.stat().st_mtime < cutoff:
                shutil.rmtree(staged)
        except OSError:
            # A recipient may still have a file open. Try again later.
            continue


def clipped_viewport(viewport, root):
    rect = viewport.rect()
    ancestor = viewport.parentWidget()
    while ancestor is not None:
        origin = viewport.mapFrom(ancestor, QPoint())
        rect = rect.intersected(ancestor.rect().translated(origin))
        if ancestor is root or rect.isEmpty():
            break
        ancestor = ancestor.parentWidget()
    return rect


class ExplorerDropHover(QObject):
    """Scroll or expand the accepted drop view without starting an operation."""

    def __init__(self, view):
        super().__init__(view)
        self.view = view
        self.tree = view if view is view.pane.tree else None
        self.global_position = QPoint()
        self.branch = QPersistentModelIndex()
        self.expand_at = 0
        self.timer = QTimer(self)
        self.timer.setInterval(60)
        self.timer.timeout.connect(self.tick)

    def update(self, point):
        self.global_position = self.view.viewport().mapToGlobal(point)
        if not self.timer.isActive():
            self.timer.start()
        self.update_branch(point, time.monotonic())

    def stop(self):
        self.timer.stop()
        self.branch = QPersistentModelIndex()

    def update_branch(self, point, now):
        if self.tree is None:
            return False
        index = self.tree.indexAt(point)
        if index != self.branch:
            self.branch = QPersistentModelIndex(index)
            self.expand_at = now + .65
        if (not index.isValid() or self.tree.isExpanded(index)
                or not self.tree.model().hasChildren(index)):
            return False
        if now < self.expand_at:
            return True
        self.tree.expand(index)
        return False

    def tick(self):
        main = self.view.pane.main
        viewport = self.view.viewport()
        visible = clipped_viewport(viewport, main.centralWidget())
        # The pane can move while Windows supplies no new drag event.
        point = viewport.mapFromGlobal(self.global_position)
        if (main.closing or (main.busy and not main.operation_running)
                or not viewport.isVisible() or not visible.contains(point)):
            self.stop()
            return
        if self.update_branch(point, time.monotonic()):
            return
        y = point.y()
        edge = min(24, visible.height() // 3)
        delta = -1 if y < visible.top() + edge else 1 if y > visible.bottom() - edge else 0
        if delta:
            bar = self.view.verticalScrollBar()
            bar.setValue(bar.value() + delta * max(1, bar.singleStep()))


def open_pane_drop(source, destination, modifiers):
    return (os.name == 'nt' and source is not None and source is not destination
            and not modifiers & Qt.ShiftModifier)


class FileDrag(QObject):
    def __init__(self, table, entries, preview, icon):
        super().__init__(table)
        self.table, self.main = table, table.pane.main
        self.entries = tuple(entries)
        self.paths = tuple(entry.path for entry in entries)
        self.archive = table.pane.archive
        self.prefix = table.pane.prefix if self.archive else ''
        self.move_files = not self.archive and self.main.mode.currentData() == 'move'
        self.preview = preview
        self.target = None
        self.modifiers = QApplication.keyboardModifiers()
        self.position = table.drag_position
        self.finished = False
        self.hover_tree = None
        self.hover_index = QModelIndex()
        self.root = self.main.centralWidget()
        self.ghost = QLabel(self.root)
        self.ghost.setObjectName('fileDragPreview')
        self.ghost.setAttribute(Qt.WA_TransparentForMouseEvents)
        self.ghost.setPixmap(preview)
        self.ghost.resize(preview.deviceIndependentSize().toSize())
        self.marker = QRubberBand(QRubberBand.Rectangle, self.root)
        self.marker.setAttribute(Qt.WA_TransparentForMouseEvents)
        self.cursor = QCursor(object_cursor(icon, 'move' if self.move_files else 'copy',
                                           len(entries), table.devicePixelRatioF()), 0, 0)
        self.blocked_cursor = QCursor(object_cursor(icon, 'blocked', len(entries), table.devicePixelRatioF()), 0, 0)
        QApplication.setOverrideCursor(self.cursor)
        QApplication.instance().installEventFilter(self)
        self.expand_timer = QTimer(self)
        self.expand_timer.setSingleShot(True)
        self.expand_timer.setInterval(650)
        self.expand_timer.timeout.connect(self.expand_hovered)
        self.scroll_timer = QTimer(self)
        self.scroll_timer.setInterval(60)
        self.scroll_timer.timeout.connect(self.scroll_hovered)
        self.scroll_timer.start()
        self.update_position(self.position)

    def clipped_viewport(self, viewport):
        return clipped_viewport(viewport, self.root)

    def target_at(self, position):
        if self.main.closing or (self.main.busy and not self.main.operation_running):
            return None
        for pane in self.main.panes:
            for view in (pane.tree, pane.table):
                viewport = view.viewport()
                point = viewport.mapFromGlobal(position)
                if not viewport.isVisible():
                    continue
                visible = self.clipped_viewport(viewport)
                if not visible.contains(point):
                    continue
                index = view.indexAt(point)
                if open_pane_drop(self.table.pane, pane, self.modifiers):
                    if pane.archive:
                        return None
                    directory, rect, index = pane.directory, visible, QModelIndex()
                elif view is pane.tree:
                    if not index.isValid() or not pane.tree_model.isDir(index):
                        return None
                    directory = Path(pane.tree_model.filePath(index))
                    rect = view.visualRect(index).intersected(visible)
                else:
                    if pane.archive:
                        return None
                    entry = pane.entry_at(index)
                    directory = entry.path if entry and entry.directory else pane.directory
                    rect = view.visualRect(index).intersected(visible) if entry and entry.directory else visible
                # No remote stat/resolve on pointer movement. Entries/model are
                # already loaded; reject self/descendant/no-op targets lexically.
                if not self.archive and all(path.parent == directory for path in self.paths):
                    return None
                if any(entry.directory and (directory == entry.path or entry.path in directory.parents)
                       for entry in self.entries):
                    return None
                return pane, view, index, directory, rect
        return None

    def update_position(self, position):
        if self.finished:
            return
        self.position = position
        self.target = self.target_at(position)
        point = self.root.mapFromGlobal(position) + QPoint(14, 14)
        point.setX(max(0, min(point.x(), self.root.width() - self.ghost.width())))
        point.setY(max(0, min(point.y(), self.root.height() - self.ghost.height())))
        self.ghost.move(point)
        self.ghost.show()
        self.ghost.raise_()
        QApplication.changeOverrideCursor(self.cursor if self.target else self.blocked_cursor)
        if self.target:
            pane, view, index, directory, rect = self.target
            self.marker.setGeometry(QRect(view.viewport().mapTo(self.root, rect.topLeft()), rect.size()))
            self.marker.show()
            self.marker.raise_()
            if view is pane.tree and index.isValid() and (view is not self.hover_tree or index != self.hover_index):
                self.hover_tree, self.hover_index = view, index
                self.expand_timer.start()
            elif view is not pane.tree or not index.isValid():
                self.clear_hover()
        else:
            self.marker.hide()
            self.clear_hover()

    def clear_hover(self):
        self.expand_timer.stop()
        self.hover_tree, self.hover_index = None, QModelIndex()

    def expand_hovered(self):
        if not self.finished and self.hover_tree and self.hover_index.isValid():
            self.hover_tree.expand(self.hover_index)
            self.update_position(self.position)

    def scroll_hovered(self):
        if self.finished or not self.target:
            return
        view = self.target[1]
        if view is self.hover_tree and self.expand_timer.isActive() and not view.isExpanded(self.hover_index):
            return
        y = view.viewport().mapFromGlobal(self.position).y()
        delta = -1 if y < 24 else 1 if y > view.viewport().height() - 24 else 0
        if delta:
            bar = view.verticalScrollBar()
            previous = bar.value()
            bar.setValue(previous + delta * max(1, bar.singleStep()))
            if bar.value() != previous:
                self.update_position(self.position)

    def eventFilter(self, watched, event):
        if self.finished:
            return False
        kind = event.type()
        if kind == QEvent.KeyPress and event.key() == Qt.Key_Escape:
            self.cancel()
            return True
        if kind in (QEvent.Hide, QEvent.Close, QEvent.WindowDeactivate) and watched is self.main:
            self.cancel()
            return False
        if os.name == 'nt' and kind in (QEvent.KeyPress, QEvent.KeyRelease) and event.key() == Qt.Key_Shift:
            self.modifiers = Qt.ShiftModifier if kind == QEvent.KeyPress else Qt.NoModifier
            self.update_position(self.position)
            return True
        if kind == QEvent.MouseMove:
            self.modifiers = event.modifiers()
            if not event.buttons() & Qt.LeftButton:
                self.cancel()  # Lost release/focus never means an implicit drop.
            elif not self.main.rect().contains(self.main.mapFromGlobal(event.globalPosition().toPoint())):
                self.export_native()
            else:
                self.update_position(event.globalPosition().toPoint())
            return True
        if kind == QEvent.MouseButtonRelease and event.button() == Qt.LeftButton:
            self.modifiers = event.modifiers()
            self.release(event.globalPosition().toPoint())
            return True
        return False

    def cleanup(self):
        if self.finished:
            return
        self.finished = True
        QApplication.instance().removeEventFilter(self)
        self.expand_timer.stop()
        self.scroll_timer.stop()
        self.ghost.hide()
        self.marker.hide()
        self.ghost.deleteLater()
        self.marker.deleteLater()
        QApplication.restoreOverrideCursor()
        self.table.file_drag = None
        self.table.setState(self.table.State.NoState)
        self.deleteLater()

    def cancel(self):
        self.cleanup()

    def release(self, position):
        target = self.target_at(position)
        highlighted = self.target
        self.cleanup()
        if highlighted is None:
            return
        if target is None or target[0] is not highlighted[0] or target[3] != highlighted[3]:
            self.main.status.setText('Ziel beim Ziehen geändert. Ziehe die Auswahl erneut.' if self.main.language == 'de' else
                                     'Drop target changed. Drag the selection again.')
            return
        pane, _, _, directory, _ = target
        self.main.activate(pane)
        if self.archive:
            self.main.drop_archive(self.archive, self.entries, self.prefix, directory)
        else:
            self.main.transfer(self.move_files, self.paths, directory)

    def export_native(self):
        # Preserve the established local-URL offer to other applications.
        self.cleanup()
        if not self.archive:
            self.table.export_drag(self.paths, self.preview, self.cursor.pixmap(),
                                   self.blocked_cursor.pixmap(), self.move_files)
            return
        def offer(root):
            unpack_archive(self.archive, root, [entry.member for entry in self.entries], self.prefix)
            paths = [root / entry.name for entry in self.entries]
            preserve_names = os.name == 'nt' and any(path.name.startswith(' ') for path in paths)
            staged = native_path(root)
            explorer_may_trim = os.name == 'nt' and any(
                name.startswith(' ') for directory, directories, files in os.walk(staged)
                if Path(directory) != staged
                for name in (*directories, *files))
            virtual_export = None
            if explorer_may_trim:
                from .windows_archive_drag import ArchiveData, ArchiveVirtualNameTooLong
                try:
                    virtual_export = ArchiveData.from_staging(root)
                except ArchiveVirtualNameTooLong:
                    raise SafetyError(self.main.tr_key('windows_archive_drag_descriptor_limit')) from None
            return self.table.export_drag(paths, self.preview, self.cursor.pixmap(),
                                          self.blocked_cursor.pixmap(), False, preserve_names=preserve_names,
                                          explorer_may_trim=explorer_may_trim and virtual_export is None,
                                          virtual_export=virtual_export,
                                          reenter=lambda directory: self.main.drop_archive(
                                              self.archive, self.entries, self.prefix, directory))

        try:
            if os.name != 'nt':
                with TemporaryDirectory(prefix='OpenCommander-Archive-') as temporary:
                    offer(Path(temporary))
                return
            cache = self.main.state_dir / 'archive-drag-exports'
            cache.mkdir(mode=0o700, exist_ok=True)
            if is_link(cache):
                raise SafetyError(f'Archive export cache points outside the profile: {cache}')
            prune_archive_exports(self.main.state_dir)
            root = make_private_directory(cache, ARCHIVE_EXPORT_PREFIX)
            accepted = False
            try:
                accepted = offer(root)
                if accepted:
                    # The receiving application can use the offered paths after the drag returns.
                    os.utime(native_path(root), None)
            finally:
                if not accepted:
                    shutil.rmtree(native_path(root), ignore_errors=True)
        except (OSError, SafetyError, BadZipFile, RuntimeError) as error:
            self.main.status.setText(str(error))
