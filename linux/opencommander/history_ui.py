"""Readable recovery history, with an explicit undo button for each operation."""
from datetime import datetime
from pathlib import Path
import stat
import threading
from PySide6.QtCore import QEvent, Qt, QSize, QThreadPool, QTimer, QUrl
from PySide6.QtGui import QPixmap, QDesktopServices
from PySide6.QtWidgets import (QWidget, QVBoxLayout, QHBoxLayout, QLabel, QPushButton, QTextEdit,
                               QDialog, QDialogButtonBox, QListWidget, QListWidgetItem, QSizePolicy)
from shiboken6 import isValid
from .media import THUMBNAIL_LIMIT, media_kind, thumbnail
from .cloud_trash import WEBSITES, alias_roots
from .path_probe import link_stat
from .controls import ActionRow, connection_path_label, size_desktop_dialog
from .i18n import text


PAGE_SIZE = 50
CARD_HEIGHT = 126


def timestamp(operation, german):
    value = operation.get('time')
    return '—' if value is None else datetime.fromtimestamp(value).strftime(
        '%d.%m.%Y · %H:%M:%S' if german else '%Y-%m-%d · %H:%M:%S')


def diagnostic_lines(operation, german):
    undo = operation.get('undo_error')
    if undo:
        if undo.get('key'):
            label = text('de' if german else 'en', undo['key'])
            yield label + ('\n' + undo['path'] if undo.get('path') else '')
        else:
            yield ('Rückgängig gestoppt. ' if german else 'Undo stopped. ') + undo['message']
    if operation.get('error'):
        yield ('Fehler: ' if german else 'Error: ') + operation['error']
    for failure in operation.get('archive_failures', []):
        yield failure
    for failure in operation.get('transfer_errors', []):
        yield ('Früherer Übertragungsfehler: ' if german else 'Earlier transfer error: ') + failure['message']
    for warning in operation.get('warnings', []):
        yield ('Hinweis: ' if german else 'Note: ') + warning


def describe(operation, german=True, *, path_label=str):
    lines = []
    if operation.get('inputs'):
        lines.append(('Ausgangsdateien:' if german else 'Input files:'))
        lines.extend(map(path_label, operation['inputs']))
        lines.append('')
    for number, record in enumerate(operation['records'], 1):
        source, destination = record['source'], record['destination']
        lines.append(f'{number}. {Path(source).name}')
        if source == destination:
            lines.append(('Pfad: ' if german else 'Path: ') + path_label(destination))
        else:
            lines.append(('Quelle: ' if german else 'Source: ') + path_label(source))
            lines.append(('Ziel: ' if german else 'Destination: ') + path_label(destination))
        if record.get('backup'):
            lines.append(('Ersetzte Datei gesichert: ' if german else 'Replaced file retained: ') + path_label(record['backup']))
        if record.get('drive_source_restored'):
            lines.append('Google-Original wiederhergestellt.' if german else 'Original Google document restored.')
        elif record.get('drive_source'):
            proof = record['drive_source']
            if proof.get('after'):
                title = 'Google-Original gesichert: ' if german else 'Original Google document retained: '
            else:
                title = 'Google-Quellsicherung prüfen: ' if german else 'Check Google source retention: '
            lines.append(title + proof['target_relative'])
        if record.get('rename_pending'):
            lines.append('Umbenennen unterbrochen. Rückgängig prüft den Dateizustand.' if german else
                         'Rename interrupted. Undo checks the file state.')
            if record.get('rename_stage'):
                lines.append(('Möglicher Zwischenpfad: ' if german else 'Possible intermediate path: ') +
                             path_label(record['rename_stage']))
        if record.get('reverted'):
            lines.append('Rücknahme teilweise ausgeführt; Wiederherstellung noch offen.' if german
                         else 'Partially undone; restoration still pending.')
        lines.append('')
    lines.extend(diagnostic_lines(operation, german))
    return '\n'.join(lines).strip()


class HistoryCard(QWidget):
    def __init__(self, main, operation, *, preview=True):
        super().__init__()
        self.setObjectName("historyCard")
        self.setAttribute(Qt.WA_StyledBackground)
        self.main, self.operation = main, operation
        de = main.language == 'de'
        records = operation['records']
        provider_trash = operation['label'] == 'provider_trash'
        private_trash = operation['label'] == 'trash'
        self.title = main.tr_key(operation['label'])
        if private_trash:
            self.title = 'OpenCommander-Papierkorb' if de else 'OpenCommander trash'
        elif operation['label'] == 'multi_rename':
            self.title = 'Mehrfach umbenennen' if de else 'Multi-rename'
        layout = QHBoxLayout(self)
        layout.setContentsMargins(10, 8, 10, 8)
        layout.setSpacing(10)
        self.thumbnail_label = QLabel()
        self.thumbnail_label.setFixedSize(76 if preview else 30, 54)
        self.thumbnail_label.setAlignment(Qt.AlignCenter)
        self.thumbnail_label.setText('↶')
        layout.addWidget(self.thumbnail_label)

        body = QVBoxLayout()
        body.setSpacing(2)
        heading = QLabel(self.title)
        heading.setObjectName('historyHeading')
        when = QLabel(timestamp(operation, de))
        when.setObjectName('historyTime')
        head = QHBoxLayout()
        head.addWidget(heading, 1)
        head.addWidget(when)
        body.addLayout(head)
        partial = operation.get('error') or any(r.get('reverted') or r.get('rename_pending') for r in records)
        status = ('Teilweise abgeschlossen / Rücknahme offen' if de else 'Partial completion / undo pending') if partial else ('Gespeichert · Rücknahme wird geprüft' if de else 'Saved · undo requires verification')
        if operation.get('archive_failures') and not records:
            status = 'Entpacken fehlgeschlagen' if de else 'Extraction failed'
        if provider_trash:
            status = ('Teilweise im Anbieter-Papierkorb' if de else 'Partially moved to provider trash') if partial else (
                'Im Anbieter-Papierkorb' if de else 'In provider trash')
        state = QLabel(f'{len(records)} ' + (('Eintrag' if len(records) == 1 else 'Einträge') if de else ('entry' if len(records) == 1 else 'entries')) + ' · ' + status)
        body.addWidget(state)
        summary = QLabel(self.path_label(records[0]['source']) + '\n→ ' +
                         self.path_label(records[0]['destination']) if records else '')
        summary.setObjectName('historyRoute')
        summary.setWordWrap(True)
        summary.setMaximumHeight(34)
        body.addWidget(summary)
        notice = next(diagnostic_lines(operation, de), '')
        warning = QLabel(notice.partition('\n')[0])
        warning.setObjectName('historyWarning')
        warning.setVisible(bool(warning.text()))
        body.addWidget(warning)
        for label in (heading, state, summary, warning):
            label.setTextFormat(Qt.PlainText)
            label.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Preferred)
            label.setToolTip(label.text())
        layout.addLayout(body, 1)

        self.undo_button = QPushButton(main.tr_key('undo'))
        self.undo_button.setToolTip(('Diesen Vorgang rückgängig machen: ' if de else 'Undo this operation: ') + self.title)
        self.undo_button.setEnabled(bool(records) and not main.busy and not main.closing)
        self.undo_button.clicked.connect(lambda: main.undo(operation['id']))
        buttons = QVBoxLayout()
        buttons.addStretch()
        self.info_button = QPushButton('Info')
        self.info_button.setAccessibleName('Details zum Vorgang' if de else 'Operation details')
        self.info_button.clicked.connect(self.show_info)
        buttons.addWidget(self.info_button)
        if provider_trash:
            self.undo_button.hide()
            address = WEBSITES.get(operation.get('provider'))
            if address:
                browser = QPushButton(main.tr_key('restore_provider_trash'))
                browser.clicked.connect(lambda: QDesktopServices.openUrl(QUrl(address)))
                buttons.addWidget(browser)
        else:
            buttons.addWidget(self.undo_button)
        buttons.addStretch()
        layout.addLayout(buttons)
        self.preview_requested = not preview
        self.preview_cancel = None

    def path_label(self, value):
        path = Path(value)
        if path.is_absolute():
            return connection_path_label(path, self.main.connection_location(path)) or value
        return value

    def show_info(self):
        self.info_dialog = QDialog(self.main)
        self.info_dialog.setAttribute(Qt.WA_DeleteOnClose)
        self.info_dialog.setWindowTitle(self.title)
        size_desktop_dialog(self.info_dialog, 760, 450)
        layout = QVBoxLayout(self.info_dialog)
        details = QTextEdit()
        details.setReadOnly(True)
        de = self.main.language == 'de'
        details.setPlainText(timestamp(self.operation, de) + '\n\n' + describe(self.operation, de, path_label=self.path_label))
        layout.addWidget(details)
        buttons = QDialogButtonBox(QDialogButtonBox.Close)
        buttons.rejected.connect(self.info_dialog.reject)
        layout.addWidget(buttons)
        self.info_dialog.open()

    def request_preview(self, panel):
        if self.preview_requested or panel.preview_running or self.operation['label'] == 'provider_trash':
            return
        self.preview_requested = True
        record = next((r for r in self.operation['records']
                       if media_kind(r['source']) in ('image', 'video')), None)
        from .filesystem import remote_location
        if not record:
            return
        kind = media_kind(record['source'])
        cloud_roots = tuple(alias_roots(self.main))
        cancel = self.preview_cancel = threading.Event()
        from .ui import Task

        def work():
            for path in map(Path, (record['destination'], record['source'])):
                if cancel.is_set():
                    return None
                if remote_location(path) or any(path.is_relative_to(root) for root in cloud_roots):
                    continue
                try:
                    info = path.lstat()
                    if (not stat.S_ISREG(info.st_mode) or link_stat(info) or
                            getattr(info, 'st_file_attributes', 0) & getattr(stat, 'FILE_ATTRIBUTE_OFFLINE', 0) or
                            not 0 <= info.st_size <= THUMBNAIL_LIMIT):
                        continue
                    image = thumbnail(path, kind, cancel=cancel)
                    if not image.isNull():
                        return image
                except Exception:
                    continue
            return None
        task = Task(work)
        panel.preview_running = True
        self.main.tasks.add(task)
        def done(image, error):
            self.preview_cancel = None
            panel.preview_running = False
            self.main.tasks.discard(task)
            if cancel.is_set():
                self.preview_requested = False
            elif isValid(self.thumbnail_label) and not error and image is not None:
                self.thumbnail_label.setPixmap(QPixmap.fromImage(image).scaled(QSize(76, 54), Qt.KeepAspectRatio, Qt.SmoothTransformation))
            if not self.main.closing and isValid(panel):
                QTimer.singleShot(0, panel, panel.load_visible)
        task.signals.result.connect(done, Qt.QueuedConnection)
        panel.preview_pool.start(task)


class HistoryPanel(QWidget):
    """Paged history with live widgets only for rows in the viewport."""

    def __init__(self, main):
        super().__init__()
        self.main = main
        self.dirty = True
        self.page = 0
        self.cards = {}
        self.operations = {}
        self.rebuilding = False
        self.preview_pool = QThreadPool(self)
        self.preview_pool.setMaxThreadCount(1)
        self.preview_running = False

        layout = QVBoxLayout(self)
        layout.setContentsMargins(6, 3, 6, 4)
        layout.setSpacing(4)
        header = ActionRow()
        self.recovery = QPushButton()
        self.recovery.setObjectName('historyRecoveryFilter')
        self.recovery.setCheckable(True)
        self.recovery.toggled.connect(lambda: self.open_page(0))
        header.addWidget(self.recovery)
        self.pagination = QWidget()
        page_layout = QHBoxLayout(self.pagination)
        page_layout.setContentsMargins(0, 0, 0, 0)
        page_layout.setSpacing(4)
        self.first = QPushButton()
        self.newer = QPushButton()
        self.page_label = QLabel()
        self.older = QPushButton()
        self.last = QPushButton()
        self.first.clicked.connect(lambda: self.open_page(0))
        self.newer.clicked.connect(lambda: self.open_page(self.page - 1))
        self.older.clicked.connect(lambda: self.open_page(self.page + 1))
        self.last.clicked.connect(lambda: self.open_page(self.last_page))
        for control in (self.first, self.newer, self.page_label, self.older, self.last):
            page_layout.addWidget(control)
        header.addWidget(self.pagination)
        layout.addLayout(header)
        self.hint = QLabel()
        self.hint.setWordWrap(True)
        layout.addWidget(self.hint)
        self.empty = QLabel()
        self.empty.setAlignment(Qt.AlignCenter)
        self.empty.setWordWrap(True)
        layout.addWidget(self.empty)
        self.list = QListWidget()
        self.list.setObjectName('historyList')
        self.list.setUniformItemSizes(True)
        self.list.setVerticalScrollMode(QListWidget.ScrollPerPixel)
        self.list.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.list.setSpacing(3)
        self.list.viewport().installEventFilter(self)
        self.list.verticalScrollBar().valueChanged.connect(self.load_visible)
        layout.addWidget(self.list, 1)

    def open_page(self, index):
        self.page = index
        self.reload(keep_position=False)

    def reload(self, *, keep_position=True):
        self.dirty = False
        recovery_only = self.recovery.isChecked()
        engine = self.main.engine
        with engine.history_lock:
            matching = [op for op in reversed(engine.history) if not recovery_only or
                        (op['label'] == 'trash' and op.get('records'))]
            total = len(matching)
            self.last_page = max(0, (total - 1) // PAGE_SIZE)
            self.page = max(0, min(self.page, self.last_page))
            start = self.page * PAGE_SIZE
            # Capture the page without copying the potentially large undo proofs.
            self.operations = {op['id']: dict(op, records=[record.copy() for record in op['records']])
                               for op in matching[start:start + PAGE_SIZE]}

        de = self.main.language == 'de'
        self.recovery.setText(self.main.tr_key('history') if recovery_only else
                              ('OpenCommander-Papierkorb' if de else 'OpenCommander trash'))
        self.recovery.setAccessibleName('Zur Historie wechseln' if recovery_only and de else
                                        'Show history' if recovery_only else self.recovery.text())
        self.hint.setText('Stelle entfernte Dateien mit „Rückgängig“ wieder her. Das ursprüngliche Laufwerk muss verbunden sein.' if de else
                          'Use Undo to restore removed files. The original drive must be connected.')
        self.hint.setVisible(recovery_only)
        self.empty.setText(('Keine Dateien im OpenCommander-Papierkorb' if recovery_only else 'Keine Vorgänge in der Historie') if de else
                           ('OpenCommander trash is empty' if recovery_only else 'No operations in history'))
        self.empty.setVisible(not total)
        self.list.setVisible(bool(total))
        self.list.setAccessibleName(self.hint.text() if recovery_only else self.main.tr_key('history'))
        self.first.setText('Erste' if de else 'First')
        self.newer.setText('Neuere' if de else 'Newer')
        self.older.setText('Ältere' if de else 'Older')
        self.last.setText('Letzte' if de else 'Last')
        self.first.setEnabled(self.page > 0)
        self.newer.setEnabled(self.page > 0)
        self.older.setEnabled(self.page < self.last_page)
        self.last.setEnabled(self.page < self.last_page)
        self.page_label.setText(f'{self.page + 1} / {self.last_page + 1} · {total}')
        self.pagination.setVisible(self.last_page > 0)

        scrollbar = self.list.verticalScrollBar()
        position = scrollbar.value() if keep_position else 0
        self.rebuilding = True
        try:
            self.cancel_previews()
            self.cards.clear()
            self.list.clear()
            for identifier in self.operations:
                item = QListWidgetItem()
                item.setData(Qt.UserRole, identifier)
                item.setSizeHint(QSize(1, CARD_HEIGHT))
                self.list.addItem(item)
            self.list.doItemsLayout()
            scrollbar.setValue(position)
        finally:
            self.rebuilding = False
        QTimer.singleShot(0, self, self.load_visible)

    def event(self, event):
        # A Delete meant for a history row must never reach the file pane.
        if event.type() in (QEvent.ShortcutOverride, QEvent.KeyPress) and event.key() == Qt.Key_Delete:
            event.accept()
            return True
        return super().event(event)

    def eventFilter(self, watched, event):
        if watched is self.list.viewport():
            if event.type() in (QEvent.Resize, QEvent.Show):
                QTimer.singleShot(0, self, self.load_visible)
            elif event.type() == QEvent.Hide:
                self.cancel_previews()
        return super().eventFilter(watched, event)

    def load_visible(self, *_):
        if self.main.closing or self.rebuilding or not self.list.isVisible():
            return
        viewport = self.list.viewport().rect()
        count = self.list.count()
        low, high = 0, count
        while low < high:
            middle = (low + high) // 2
            if self.list.visualItemRect(self.list.item(middle)).bottom() < viewport.top():
                low = middle + 1
            else:
                high = middle
        visible = set()
        for row in range(low, count):
            item = self.list.item(row)
            rect = self.list.visualItemRect(item)
            if rect.top() > viewport.bottom():
                break
            if rect.intersects(viewport):
                visible.add(row)
                if row not in self.cards:
                    operation = self.operations[item.data(Qt.UserRole)]
                    card = HistoryCard(self.main, operation, preview=not self.recovery.isChecked())
                    self.list.setItemWidget(item, card)
                    self.cards[row] = card
                self.cards[row].request_preview(self)
        for row in self.cards.keys() - visible:
            cancel = self.cards[row].preview_cancel
            if cancel is not None:
                cancel.set()
            self.list.removeItemWidget(self.list.item(row))
            self.cards.pop(row)

    def cancel_previews(self):
        for card in self.cards.values():
            if card.preview_cancel is not None:
                card.preview_cancel.set()

    def disable_undo(self):
        for card in self.cards.values():
            card.undo_button.setEnabled(False)
