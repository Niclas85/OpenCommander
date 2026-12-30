"""In-window file dragging: preview first, transfer only on mouse release."""
from pathlib import Path
from os import utime
import shutil
import sys
import threading
import time
from PySide6.QtCore import QObject, QEvent, Qt, QTimer, QPoint, QRect, QModelIndex, QPersistentModelIndex
from PySide6.QtGui import QCursor
from PySide6.QtWidgets import QApplication, QLabel, QRubberBand
from .drag_visuals import file_preview, object_cursor
from .archives import DraggedArchive, DRAG_EXPORT_LIFETIME, prepare_drag_export
from .operations import Cancelled, SafetyError


def transfer_action(modifiers, move_default, *, archive=False):
    copy = bool(modifiers & Qt.ControlModifier)
    move = bool(modifiers & Qt.ShiftModifier)
    if copy and move:
        return Qt.IgnoreAction  # Ctrl+Shift requests a link on desktop file managers.
    if archive:
        return Qt.CopyAction
    return Qt.MoveAction if move or (move_default and not copy) else Qt.CopyAction


def native_offer(event, move_default, *, archive=False):
    # An asynchronous OpenCommander transfer owns any source removal. A
    # native Move acknowledgement could make an external sender delete first.
    if not event.possibleActions() & Qt.CopyAction:
        return None
    action = transfer_action(event.modifiers(), move_default, archive=archive)
    urls = event.mimeData().urls()
    if action == Qt.IgnoreAction or event.proposedAction() == Qt.LinkAction or not urls:
        return None
    paths = []
    for url in urls:
        if not url.isValid() or not url.isLocalFile():
            return None
        path = Path(url.toLocalFile())
        if not path.is_absolute():
            return None
        paths.append(path)
    return paths, action == Qt.MoveAction


def staged_wayland_move(event, native):
    return bool(native and native.get('staged_move') and event.mimeData() is native['mime']
                and event.possibleActions() & Qt.MoveAction
                and event.mimeData().property('openCommanderWaylandOfferAction') == Qt.MoveAction.value)


def changed_cloud_folder(previous, current):
    return bool(previous and previous[0] == current[0] and previous[1] != current[1])


def valid_local_drag_target(entries, directory):
    return (not all(entry.path.parent == directory for entry in entries)
            and not any(entry.directory and (directory == entry.path or entry.path in directory.parents)
                        for entry in entries))


def targets_open_directory(source, destination, modifiers):
    # Shift already means Move on Linux. Alt selects the row without changing the action.
    return (sys.platform == 'linux' and source is not None and source is not destination
            and not modifiers & Qt.AltModifier)


class NativeDropHover(QObject):
    """Draw the native drop destination without changing the tree selection."""
    def __init__(self, view, *, tree=False):
        super().__init__(view)
        self.view, self.tree = view, tree
        self.open_directory = False
        self.point = None
        self.destination = None
        self.index = QPersistentModelIndex()
        self.marker = QRubberBand(QRubberBand.Rectangle, view.viewport())
        self.marker.setAttribute(Qt.WA_TransparentForMouseEvents)
        self.expand = QTimer(self)
        self.expand.setSingleShot(True)
        self.expand.setInterval(650)
        self.expand.timeout.connect(self.expand_folder)
        self.scroll = QTimer(self)
        self.scroll.setInterval(60)
        self.scroll.timeout.connect(self.scroll_view)

    def offer(self, event, *, explain=False):
        pane = self.view.pane
        native = getattr(pane.main, 'native_file_drag', None)
        self.open_directory = bool(native and event.mimeData() is native['mime'] and
                                   targets_open_directory(native.get('source_pane'), pane, event.modifiers()))
        if not self.tree and pane.archive:
            return None
        return pane.main.file_drop_offer(event, explain=explain)

    def enter(self, event):
        if self.offer(event, explain=True) is None:
            self.clear()
            event.ignore()
            return
        self.update(event.position().toPoint())
        event.setDropAction(Qt.CopyAction)
        event.accept()

    def move(self, event):
        if self.offer(event) is None:
            self.clear()
            event.ignore()
        elif self.update(event.position().toPoint()):
            event.setDropAction(Qt.CopyAction)
            event.accept()
        else:
            event.ignore()

    def drop(self, event):
        previous = self.destination
        self.clear()
        offer = self.offer(event, explain=True)
        target = self.target_at(event.position().toPoint())
        if offer is None or target is None:
            event.ignore()
            return
        paths, move = offer
        directory, _, folder = target
        pane = self.view.pane
        if changed_cloud_folder(previous, (directory, folder)):
            from .cloud_trash import CHANGED
            pane.main.status.setText(CHANGED)
            event.ignore()
            return
        options = {'cloud_folder': folder} if folder is not None else {}
        receipt = event.mimeData().property('openCommanderWaylandDropReceipt')
        if isinstance(receipt, QObject) and event.possibleActions() & Qt.MoveAction:
            # The Wayland integration keeps the native offer pending while
            # the ordinary transfer verifies and journals the moved files.
            receipt.setProperty('openCommanderWaylandDropDeferred', True)
            expected_sources = {str(path) for path in paths}

            def complete(operation):
                records = operation.get('records', []) if operation else []
                moved = {record['source'] for record in records
                         if record['kind'] == 'move' and
                         (record.get('snapshot') or (record.get('drive_relocation') or {}).get('after'))}
                try:
                    receipt.setProperty('openCommanderWaylandDropResult', moved == expected_sources)
                except RuntimeError:
                    pass  # Closing the receiving window also destroys the Wayland offer.

            options['on_result'] = complete
            event.setDropAction(Qt.MoveAction)
            move = True
        elif staged_wayland_move(event, getattr(pane.main, 'native_file_drag', None)):
            event.setDropAction(Qt.MoveAction)
        else:
            event.setDropAction(Qt.CopyAction)
        event.accept()
        pane.main.activate(pane)
        pane.main.drop_files(paths, move, directory, **options)

    def leave(self, event):
        self.clear()
        event.accept()

    def target_at(self, point):
        if self.open_directory:
            target = self.view.pane.table.directory_target()
            if target:
                target = target[0], self.view.viewport().rect(), target[2]
        else:
            target = self.view.drop_target(point)
        native = getattr(self.view.pane.main, 'native_file_drag', None)
        if (target and native and native.get('source_stamps') and native['source_entries']
                and len(native['source_stamps']) == len(native['source_entries'])
                and not valid_local_drag_target(native['source_entries'], target[0])):
            return None
        return target

    def update(self, point):
        self.point = point
        if self.open_directory:
            self.scroll.stop()
        elif not self.scroll.isActive():
            self.scroll.start()
        target = self.target_at(point)
        if target is None:
            self.destination = None
        elif self.destination is None or self.destination[0] != target[0]:
            self.destination = target[0], target[2]
        if target is None:
            self.marker.hide()
        else:
            self.marker.setGeometry(target[1])
            self.marker.show()
            self.marker.raise_()
        if self.tree:
            hovered = QPersistentModelIndex(self.view.indexAt(point)) if target is not None and not self.open_directory else QPersistentModelIndex()
            if hovered != self.index:
                self.index = hovered
                if hovered.isValid():
                    self.expand.start()
                else:
                    self.expand.stop()
        return target is not None

    def expand_folder(self):
        if self.point is not None and self.index.isValid():
            self.view.expand(QModelIndex(self.index))
            self.update(self.point)

    def scroll_view(self):
        if self.point is None or not self.view.isVisible():
            self.clear()
            return
        y = self.point.y()
        amount = -1 if y < 24 else 1 if y > self.view.viewport().height() - 24 else 0
        if amount:
            bar = self.view.verticalScrollBar()
            previous = bar.value()
            bar.setValue(previous + amount * max(1, bar.singleStep()))
            if bar.value() != previous:
                self.update(self.point)

    def clear(self):
        self.point = None
        self.destination = None
        self.index = QPersistentModelIndex()
        self.scroll.stop()
        self.expand.stop()
        self.marker.hide()


class FileDrag(QObject):
    def __init__(self, table, entries, icon):
        from . import cloud_read, cloud_trash, google_documents
        from .filesystem import remote_location
        from .transfer_store import drop_identity

        main = table.pane.main
        archive = (DraggedArchive(entries[0].path, tuple(entry.member for entry in entries),
                                  entries[0].archive_stamp, entries[0].archive_view)
                   if entries[0].member else None)
        cloud_sources = {} if archive else cloud_read.transfer_versions(main, entries)
        source_stamps = {}
        if not archive:
            try:
                for entry in entries:
                    if not cloud_trash.location(main, entry.path) and not remote_location(entry.path):
                        source_stamps[str(entry.path)] = (list(entry.file_stamp) if entry.file_stamp else
                                                          drop_identity(entry.path, directory=False))
            except OSError:
                raise SafetyError('Quelle der Ziehaktion ist nicht verfügbar. / Drag source unavailable.') from None
        super().__init__(table)
        self.table, self.main = table, main
        self.entries = tuple(entries)
        self.paths = tuple(entry.path for entry in entries)
        self.archive = archive
        self.drive_exports = google_documents.desktop_export_indices(self.main, self.entries)
        self.cloud_sources = cloud_sources
        self.source_stamps = source_stamps
        self.export_cancel = threading.Event()
        self.export_pending = False
        self.prepared = None
        self.move_default = self.main.mode.currentData() == 'move'
        self.modifiers = table.drag_modifiers
        ratio = max(1.0, table.devicePixelRatioF())
        self.previews = {mode: file_preview(icon, entries[0].name, mode, len(entries), self.main.language, ratio)
                         for mode in ('copy', 'move', 'blocked')}
        self.cursors = {mode: QCursor(object_cursor(icon, mode, len(entries), ratio), 0, 0)
                        for mode in self.previews}
        self.preview_mode = None
        self.target = None
        self.position = table.drag_position
        self.finished = False
        self.hover_tree = None
        self.hover_index = QPersistentModelIndex()
        self.root = self.main.centralWidget()
        self.ghost = QLabel(self.root)
        self.ghost.setObjectName('fileDragPreview')
        self.ghost.setAttribute(Qt.WA_TransparentForMouseEvents)
        self.ghost.resize(self.previews['copy'].deviceIndependentSize().toSize())
        self.marker = QRubberBand(QRubberBand.Rectangle, self.root)
        self.marker.setAttribute(Qt.WA_TransparentForMouseEvents)
        QApplication.setOverrideCursor(self.cursors['blocked'])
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

    def start_wayland_local(self):
        if (QApplication.platformName().startswith('wayland') and len(self.source_stamps) == len(self.paths)
                and not (self.archive or self.drive_exports or self.cloud_sources)):
            # Start the compositor drag while Qt still holds the initiating
            # pointer serial. A later keyboard modifier must not replace it.
            self.export_native()

    def target_at(self, position):
        if self.main.closing or (self.main.busy and not self.main.operation_running):
            return None
        for pane in self.main.panes:
            if targets_open_directory(self.table.pane, pane, self.modifiers):
                if not pane.isVisible() or not pane.rect().contains(pane.mapFromGlobal(position)):
                    continue
                target = pane.table.directory_target()
                if target is None or (not self.archive and not valid_local_drag_target(self.entries, target[0])):
                    return None
                return pane, pane.table, QModelIndex(), *target
            for view in (pane.tree, pane.table):
                viewport = view.viewport()
                point = viewport.mapFromGlobal(position)
                if not viewport.isVisible() or not viewport.rect().contains(point):
                    continue
                index = view.indexAt(point)
                target = view.drop_target(point)
                if target is None:
                    return None
                directory, rect, folder = target
                # No remote stat/resolve on pointer movement. Entries/model are
                # already loaded; reject self/descendant/no-op targets lexically.
                if not self.archive and not valid_local_drag_target(self.entries, directory):
                    return None
                return pane, view, index, directory, rect, folder
        return None

    def update_position(self, position, modifiers=None):
        if self.finished:
            return
        self.position = position
        if modifiers is not None:
            self.modifiers = modifiers
        action = transfer_action(self.modifiers, self.move_default, archive=self.archive is not None)
        target = self.target_at(position) if action != Qt.IgnoreAction else None
        if target and self.target and target[1] is self.target[1] and target[3] == self.target[3]:
            target = (*target[:5], self.target[5])
        self.target = target
        mode = ('move' if action == Qt.MoveAction else 'copy') if self.target else 'blocked'
        if mode != self.preview_mode:
            self.preview_mode = mode
            self.ghost.setPixmap(self.previews[mode])
            QApplication.changeOverrideCursor(self.cursors[mode])
        point = self.root.mapFromGlobal(position) + QPoint(14, 14)
        point.setX(max(0, min(point.x(), self.root.width() - self.ghost.width())))
        point.setY(max(0, min(point.y(), self.root.height() - self.ghost.height())))
        self.ghost.move(point)
        self.ghost.show()
        self.ghost.raise_()
        if self.target:
            pane, view, index, directory, rect, _ = self.target
            self.marker.setGeometry(QRect(view.viewport().mapTo(self.root, rect.topLeft()), rect.size()))
            self.marker.show()
            self.marker.raise_()
            if view is pane.tree and (view is not self.hover_tree or QPersistentModelIndex(index) != self.hover_index):
                self.hover_tree, self.hover_index = view, QPersistentModelIndex(index)
                self.expand_timer.start()
            elif view is not pane.tree:
                self.clear_hover()
        else:
            self.marker.hide()
            self.clear_hover()

    def clear_hover(self):
        self.expand_timer.stop()
        self.hover_tree, self.hover_index = None, QPersistentModelIndex()

    def expand_hovered(self):
        if not self.finished and self.hover_tree and self.hover_index.isValid():
            self.hover_tree.expand(QModelIndex(self.hover_index))
            self.update_position(self.position)

    def scroll_hovered(self):
        if self.finished or not self.target:
            return
        if targets_open_directory(self.table.pane, self.target[0], self.modifiers):
            return
        view = self.target[1]
        y = view.viewport().mapFromGlobal(self.position).y()
        delta = -1 if y < 24 else 1 if y > view.viewport().height() - 24 else 0
        if delta:
            bar = view.verticalScrollBar()
            bar.setValue(bar.value() + delta * max(1, bar.singleStep()))
            self.update_position(self.position)

    def eventFilter(self, watched, event):
        if self.finished:
            return False
        kind = event.type()
        if kind == QEvent.KeyPress and event.key() == Qt.Key_Escape:
            self.cancel()
            return True
        if kind in (QEvent.KeyPress, QEvent.KeyRelease) and event.key() in (Qt.Key_Control, Qt.Key_Shift, Qt.Key_Alt):
            flag = {Qt.Key_Control: Qt.ControlModifier, Qt.Key_Shift: Qt.ShiftModifier, Qt.Key_Alt: Qt.AltModifier}[event.key()]
            modifiers = event.modifiers() | flag if kind == QEvent.KeyPress else event.modifiers() & ~flag
            self.update_position(self.position, modifiers)
            return True
        if kind in (QEvent.Hide, QEvent.Close, QEvent.WindowDeactivate) and watched is self.main:
            self.cancel()
            return False
        if kind == QEvent.MouseMove:
            if not event.buttons() & Qt.LeftButton:
                self.cancel()  # Lost release/focus never means an implicit drop.
            elif not self.main.rect().contains(self.main.mapFromGlobal(event.globalPosition().toPoint())):
                self.position = event.globalPosition().toPoint()
                self.modifiers = event.modifiers()
                self.export_native()
            else:
                self.update_position(event.globalPosition().toPoint(), event.modifiers())
            return True
        if kind == QEvent.MouseButtonRelease and event.button() == Qt.LeftButton:
            self.release(event.globalPosition().toPoint(), event.modifiers())
            return True
        return False

    def cleanup(self):
        if self.finished:
            return
        self.finished = True
        self.export_cancel.set()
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
        if self.prepared is not None:
            self.remove_export(self.prepared[0])
            self.prepared = None
        self.deleteLater()

    def cancel(self):
        if not self.finished and self.export_pending:
            self.main.status.setText(self.main.tr_key('transfer_cancelled'))
        self.cleanup()

    def release(self, position, modifiers):
        self.modifiers = modifiers
        action = transfer_action(modifiers, self.move_default, archive=self.archive is not None)
        target = self.target_at(position) if action != Qt.IgnoreAction else None
        if target is None:
            self.cancel()
            return
        previous = (self.target[3], self.target[5]) if self.target else None
        self.cleanup()
        pane, _, _, directory, _, folder = target
        if changed_cloud_folder(previous, (directory, folder)):
            from .cloud_trash import CHANGED
            self.main.status.setText(CHANGED)
            return
        self.main.activate(pane)
        options = {'cloud_folder': folder} if folder is not None else {}
        if self.archive:
            self.main.drop_archive(self.archive, directory, **options)
        else:
            self.main.drop_files(self.paths, action == Qt.MoveAction, directory, source_entries=self.entries,
                                 cloud_sources=self.cloud_sources, source_stamps=self.source_stamps, **options)

    def export_native(self):
        if transfer_action(self.modifiers, self.move_default, archive=self.archive is not None) == Qt.IgnoreAction:
            self.cancel()
            return
        from .transfer_store import verify_drop
        try:
            verify_drop(dict(directory=None, sources=self.source_stamps), self.table.pane.directory, self.paths)
        except SafetyError as error:
            self.main.status.setText(str(error))
            self.cancel()
            return
        if (self.archive or self.drive_exports or self.cloud_sources) and self.prepared is None:
            self.prepare_export()
            return
        cache, paths = self.prepared if self.prepared is not None else (None, self.paths)
        self.prepared = None
        self.cleanup()
        platform = QApplication.platformName()
        staged_move = cache is not None and self.archive is None and bool(self.cloud_sources) and platform == 'wayland'
        # Some destinations choose Move whenever it is offered. Advertise it
        # only when the user held Shift before the native local drag started.
        local_desktop = platform == 'xcb' or platform.startswith('wayland')
        local_move = (cache is None and local_desktop and not self.table.pane.remote
                      and bool(self.modifiers & Qt.ShiftModifier))
        external = self.table.export_drag(paths, self.previews['copy'], self.cursors['copy'].pixmap(),
                                          self.cursors['blocked'].pixmap(), self.move_default, archive=self.archive,
                                          source_entries=self.entries, cloud_sources=self.cloud_sources,
                                          source_stamps=self.source_stamps, staged_move=staged_move, local_move=local_move)
        if cache is not None:
            if external:
                try:
                    utime(cache, None)
                except OSError:
                    pass
                if self.drive_exports or self.cloud_sources:
                    de, en = 'Online-Dateien zum Kopieren angeboten.', 'Online files offered for copy.'
                else:
                    de, en = 'Archivdateien zum Kopieren angeboten.', 'Archive files offered for copy.'
                self.main.status.setText(de if self.main.language == 'de' else en)
            self.remove_export(cache, delay=DRAG_EXPORT_LIFETIME * 1000 if external else 0)

    def remove_export(self, directory, delay=0):
        from .ui import Task
        main = self.main
        def remove():
            main.start_background(Task(lambda: shutil.rmtree(directory, ignore_errors=True)))
        if delay:
            QTimer.singleShot(delay, main, remove)
        else:
            remove()

    def prepare_export(self):
        if self.export_pending:
            return
        from .ui import Task, human_size

        last_update = 0

        def report(total, name):
            nonlocal last_update
            now = time.monotonic()
            if total and not self.export_cancel.is_set() and now - last_update >= .25:
                last_update = now
                task.signals.metrics.emit((total, name))

        def check():
            if self.export_cancel.is_set():
                raise Cancelled('Cancelled')

        if self.archive:
            cache = self.main.state_dir / 'archive-exports'

            def work():
                total = 0

                def extracted(size, name):
                    nonlocal total
                    total += size
                    report(total, name)

                return prepare_drag_export(cache, self.archive, check, report=extracted)

            caption = self.main.tr_key('drag_prepare_archive')
        else:
            from . import cloud_exports, cloud_read, google_documents
            cache = self.main.state_dir / 'drive-drag-exports'
            try:
                selections = google_documents.desktop_selections(self.main, self.entries, self.drive_exports)
            except SafetyError as error:
                self.main.status.setText(str(error))
                self.cancel()
                return

            def work():
                for path, version in self.cloud_sources.items():
                    cloud_read.check_binding(self.main, path, version)
                output, paths = cloud_exports.prepare_desktop_exports(
                    cache, self.entries, selections, self.cloud_sources, self.export_cancel, check,
                    report=lambda total, _files, name: report(total, name))
                try:
                    for path, version in self.cloud_sources.items():
                        cloud_read.check_binding(self.main, path, version)
                except SafetyError:
                    shutil.rmtree(output, ignore_errors=True)
                    raise
                return output, paths

            caption = self.main.tr_key('drag_prepare_cloud')
        self.export_pending = True
        hint = self.main.tr_key('drag_keep_holding')
        self.main.status.setText(f'{caption} · {hint}')

        def update_progress(progress):
            if self.export_pending and not self.finished:
                total, name = progress
                self.main.status.setText(f'{caption} · {human_size(total)} · {name} · {hint}')

        def done(result, error):
            self.export_pending = False
            if self.finished:
                if result is not None:
                    self.remove_export(result[0])
                return
            if error:
                self.main.status.setText(str(error))
                self.cancel()
                return
            self.prepared = result
            if not QApplication.mouseButtons() & Qt.LeftButton:
                self.main.status.setText(self.main.tr_key('transfer_cancelled'))
                self.cancel()
                return
            if not self.main.rect().contains(self.main.mapFromGlobal(self.position)):
                self.export_native()

        task = Task(work)
        task.signals.metrics.connect(update_progress, Qt.QueuedConnection)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)
