"""Readable recovery history, with an explicit undo button for each operation."""
from pathlib import Path
import stat
import threading
from PySide6.QtCore import QEvent, Qt, QSize, QThreadPool, QTimer
from PySide6.QtGui import QPixmap
from PySide6.QtWidgets import (QWidget, QVBoxLayout, QHBoxLayout, QLabel, QPushButton, QTextEdit,
                               QDialog, QDialogButtonBox, QListWidget, QListWidgetItem, QSizePolicy)
from shiboken6 import isValid
from .media import THUMBNAIL_LIMIT, media_kind, thumbnail
from .cloud_targets import UNVERIFIED
from .cloud_trash import PROVIDER_NAMES, WEBSITES, alias_roots, restoration_hint
from .path_probe import link_stat
from .controls import ActionRow, connection_path_label, size_desktop_dialog
from .formatting import local_timestamp
from .i18n import text, transfer_error_text


PAGE_SIZE = 50
CARD_HEIGHT = 126


def timestamp(operation, language):
    return local_timestamp(operation.get('time'), language)


def blocked_transfers(cards):
    # Project the queue into the view only. A failed copy has no undo record.
    for card in cards:
        job = card.job
        if card.state != 'blocked' or not job.get('errors') or any(
                job.get(k) for k in ('archive', 'extraction', 'blocked_trash', 'new_file', 'new_folder', 'cloud_duplicate')):
            continue
        failure = job['errors'][-1]
        if failure.get('key') not in ('history_error_permission', 'history_error_quota', 'transfer_error_external_stage',
                                      'transfer_error_upload_limit', 'transfer_error_upload_size'):
            continue
        root = next((r for r in job.get('roots') or () if r.get('status') not in ('done', 'skipped')), None)
        # Permission checks may fail before a collision-free name is chosen.
        # Show the requested directory until the job has an actual target.
        if root:
            source = root['source']
            destination = root.get('target') or job['directory']
        elif not job.get('roots') and len(job.get('sources', ())) == 1:
            source, destination = job['sources'][0], job['directory']
        else:
            continue
        yield dict(id='blocked:' + job['id'], label='move' if job.get('move') else 'copy',
                   time=failure.get('time', job['created']), records=[], blocked_key=failure['key'],
                   blocked_route=dict(source=source, destination=destination))


def display_records(operation):
    return [operation['blocked_route']] if 'blocked_route' in operation else operation['records']


def diagnostic_lines(operation, language):
    if key := operation.get('blocked_key'):
        yield text(language, key)
    german = language == 'de'
    undo = operation.get('undo_error')
    if undo:
        if undo.get('key'):
            label = text(language, undo['key'])
            detail = undo.get('path') or (undo['message'] if undo['key'].startswith('history_error_') else '')
            yield label + ('\n' + detail if detail else '')
        else:
            yield text(language, 'history_undo_stopped') + ' ' + undo['message']
    error = text(language, 'history_error_label')
    if operation.get('error'):
        key = operation.get('error_key')
        yield f'{text(language, key)}\n{operation["error"]}' if key else f'{error}: {operation["error"]}'
    for failure in operation.get('archive_failures', []):
        yield failure
    for failure in operation.get('transfer_errors', []):
        previous = ('Früherer Übertragungsfehler' if german else 'Earlier transfer error' if language == 'en'
                    else text(language, 'transfer_previous_error').rstrip(': '))
        key = failure.get('key')
        yield f'{previous}: {transfer_error_text(language, key, failure["message"])}'
    for warning in operation.get('warnings', []):
        if warning == UNVERIFIED:
            yield text(language, 'transfer_state_unconfirmed') + '\n' + warning
        else:
            yield ('Hinweis: ' if german else 'Note: ') + warning


def describe(operation, language='de', *, path_label=str):
    if isinstance(language, bool):
        language = 'de' if language else 'en'
    german = language == 'de'
    def label(key):
        return text(language, key)

    lines = []
    if operation.get('inputs'):
        inputs = 'Ausgangsdateien' if german else 'Input files' if language == 'en' else label('history_source')
        lines.append(inputs + ':')
        lines.extend(map(path_label, operation['inputs']))
        lines.append('')
    if operation.get('label') == 'provider_trash' and operation.get('records') and operation.get('trash_unconfirmed'):
        lines.append(label('history_provider_trash'))
    for number, record in enumerate(display_records(operation), 1):
        source, destination = record['source'], record['destination']
        lines.append(f'{number}. {Path(source).name}')
        if source == destination:
            lines.append(label('settings_path') + ': ' + path_label(destination))
        else:
            lines.append(label('history_source') + ': ' + path_label(source))
            lines.append(label('history_destination') + ': ' + path_label(destination))
        if record.get('backup'):
            lines.append(label('history_backup') + ': ' + path_label(record['backup']))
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
            lines.append(label('history_rename_pending'))
            if record.get('rename_stage'):
                lines.append(('Möglicher Zwischenpfad: ' if german else 'Possible intermediate path: ') +
                             path_label(record['rename_stage']))
        if record.get('reverted'):
            lines.append('Rücknahme teilweise ausgeführt; Wiederherstellung noch offen.' if german
                         else 'Partially undone; restoration still pending.')
        lines.append('')
    if operation.get('label') == 'provider_trash':
        if operation.get('trash_unconfirmed'):
            lines.append(label('history_trash_unconfirmed'))
            lines.extend('• ' + name for name in operation['trash_unconfirmed'])
        if operation.get('provider') in PROVIDER_NAMES:
            lines.append(restoration_hint(label, operation['provider'], operation.get('trash_place')))
    lines.extend(diagnostic_lines(operation, language))
    return '\n'.join(lines).strip()


def operation_title(main, operation):
    label = operation['label']
    if label == 'scp_upload':
        return 'SCP · ' + main.tr_key('connection_upload_files').rstrip('…')
    if label == 'provider_trash' and (provider := PROVIDER_NAMES.get(operation.get('provider'))):
        title = main.tr_key('provider_trash_title').format(provider=provider)
        place = operation.get('trash_place')
        return f'{title} · {place}' if place and place != provider else title
    if label == 'trash' and any(r.get('system_trash') for r in operation['records']):
        return main.tr_key('place_trash')
    return main.tr_key('private_trash' if label == 'trash' else label)


def first_item_hint(operation):
    records = display_records(operation)
    return ' · ' + Path(records[0]['source']).name if records else ''


class HistoryCard(QWidget):
    def __init__(self, main, operation, *, preview=True):
        super().__init__()
        self.setObjectName("historyCard")
        self.setAttribute(Qt.WA_StyledBackground)
        self.main, self.operation = main, operation
        tr = main.tr_key
        records = display_records(operation)
        provider_trash = operation['label'] == 'provider_trash'
        self.title = operation_title(main, operation)
        layout = QHBoxLayout(self)
        layout.setContentsMargins(10, 8, 10, 8)
        layout.setSpacing(10)
        self.thumbnail_label = QLabel()
        self.thumbnail_label.setFixedSize(76 if preview else 30, 54)
        self.thumbnail_label.setAlignment(Qt.AlignCenter)
        self.thumbnail_label.setText('!' if operation.get('blocked_key') else '↶')
        layout.addWidget(self.thumbnail_label)

        body = QVBoxLayout()
        body.setSpacing(2)
        heading = QLabel(self.title)
        heading.setObjectName('historyHeading')
        when = QLabel(timestamp(operation, main.language))
        when.setObjectName('historyTime')
        head = QHBoxLayout()
        head.addWidget(heading, 1)
        head.addWidget(when)
        body.addLayout(head)
        from .google_relocation import confirm_folder_rename, pending_folder_rename
        pending_drive = pending_folder_rename(operation)
        partial = pending_drive or operation.get('error') or any(r.get('reverted') or r.get('rename_pending') for r in records)
        status = tr('history_partial' if partial else 'history_saved')
        if operation.get('archive_failures') and not records:
            status = tr('history_archive_failed')
        pending = operation.get('trash_unconfirmed', [])
        if provider_trash:
            status = tr('history_partial_trash' if partial or pending else 'history_provider_trash')
            if pending and not records:
                status = tr('history_trash_unconfirmed')
        entries = {'de': ('Eintrag', 'Einträge'), 'en': ('entry', 'entries')}.get(main.language)
        entry_label = entries[len(records) != 1] if entries else tr('items')
        count = f'{len(records)}/{len(records) + len(pending)}' if pending else f'{len(records)} {entry_label}'
        state = QLabel(tr('transfer_state_blocked') if operation.get('blocked_key') else f'{count} · {status}')
        body.addWidget(state)
        route = pending[0] if pending else ''
        if records:
            route = self.path_label(records[0]['source']) + '\n→ ' + self.path_label(records[0]['destination'])
        summary = QLabel(route)
        summary.setObjectName('historyRoute')
        summary.setWordWrap(True)
        summary.setMaximumHeight(34)
        body.addWidget(summary)
        notice = next(diagnostic_lines(operation, main.language), '')
        warning = QLabel(notice.partition('\n')[0])
        warning.setObjectName('historyWarning')
        warning.setVisible(bool(warning.text()))
        body.addWidget(warning)
        for label in (heading, state, summary, warning):
            label.setTextFormat(Qt.PlainText)
            label.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Preferred)
            label.setToolTip(label.text())
        layout.addLayout(body, 1)

        self.undo_button = QPushButton(tr('undo'))
        undo_label = tr('history_undo_title').format(title=self.title)
        item_hint = first_item_hint(operation)
        self.undo_button.setToolTip(undo_label)
        self.undo_button.setAccessibleName(undo_label + item_hint)
        self.undo_button.setEnabled(bool(operation['records']) and not main.busy and not main.closing)
        self.undo_button.clicked.connect(lambda: main.undo(operation['id']))
        buttons = QVBoxLayout()
        buttons.addStretch()
        self.info_button = QPushButton(tr('history_info'))
        self.info_button.setAccessibleName(tr('history_details') + item_hint)
        self.info_button.clicked.connect(self.show_info)
        buttons.addWidget(self.info_button)
        if operation.get('blocked_key') or operation['label'] == 'scp_upload':
            self.undo_button.hide()
        elif provider_trash:
            self.undo_button.setVisible(main.engine.can_undo_provider_trash(operation))
            kind = operation.get('provider')
            address = WEBSITES.get(kind)
            if address:
                from .connection_actions import open_provider_site
                browser = QPushButton(main.tr_key('restore_provider_trash'))
                hint = restoration_hint(tr, kind, operation.get('trash_place'))
                browser.setToolTip(hint)
                browser.setAccessibleDescription(hint)
                browser.clicked.connect(lambda: open_provider_site(main, address))
                buttons.addWidget(browser)
        else:
            if pending_drive:
                resume = QPushButton(tr('resume'))
                resume.setAccessibleName(tr('resume') + item_hint)
                resume.setEnabled(not main.busy and not main.closing)
                resume.clicked.connect(lambda: main.run_operation(
                    lambda: confirm_folder_rename(main.engine, operation['id'])))
                buttons.addWidget(resume)
            buttons.addWidget(self.undo_button)
        buttons.addStretch()
        layout.addLayout(buttons)
        self.preview_requested = not preview
        self.preview_cancel = None

    def path_label(self, value):
        path = Path(value)
        if path.is_absolute():
            if self.operation['label'] == 'provider_trash':
                name, root = self.operation.get('trash_place'), self.operation.get('trash_root')
                if name and root and path.is_relative_to(root):
                    return connection_path_label(path, ({'name': name}, Path(root)))
            return connection_path_label(path, self.main.connection_location(path)) or value
        return value

    def show_info(self):
        self.info_dialog = QDialog(self.main)
        self.info_dialog.setAttribute(Qt.WA_DeleteOnClose)
        self.info_dialog.setLayoutDirection(self.main.layoutDirection())
        self.info_dialog.setWindowTitle(self.title)
        size_desktop_dialog(self.info_dialog, 760, 450)
        layout = QVBoxLayout(self.info_dialog)
        details = QTextEdit()
        details.setReadOnly(True)
        language = self.main.language
        details.setPlainText(timestamp(self.operation, language) + '\n\n' +
                             describe(self.operation, language, path_label=self.path_label))
        layout.addWidget(details)
        buttons = QDialogButtonBox(QDialogButtonBox.Close)
        buttons.button(QDialogButtonBox.Close).setText(self.main.tr_key('close'))
        buttons.rejected.connect(self.info_dialog.reject)
        layout.addWidget(buttons)
        self.info_dialog.open()

    def request_preview(self, panel):
        if self.preview_requested or panel.preview_running or self.operation['label'] in ('provider_trash', 'scp_upload'):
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
        blocked = [] if recovery_only else list(blocked_transfers(self.main.transfers.cards.values()))
        with engine.history_lock:
            matching = [op for op in reversed(engine.history) if not recovery_only or
                        (op['label'] == 'trash' and op.get('records'))]
            if blocked:
                matching.extend(blocked)
                matching.sort(key=lambda op: op.get('time') or 0, reverse=True)
            total = len(matching)
            self.last_page = max(0, (total - 1) // PAGE_SIZE)
            self.page = max(0, min(self.page, self.last_page))
            start = self.page * PAGE_SIZE
            # Capture the page without copying the potentially large undo proofs.
            self.operations = {op['id']: dict(op, records=[record.copy() for record in op['records']])
                               for op in matching[start:start + PAGE_SIZE]}

        tr = self.main.tr_key
        self.recovery.setText(tr('history' if recovery_only else 'private_trash'))
        self.recovery.setAccessibleName(tr('history_show') if recovery_only else self.recovery.text())
        self.hint.setText(tr('history_recovery_hint'))
        self.hint.setVisible(recovery_only)
        self.empty.setText(tr('history_trash_empty' if recovery_only else 'history_empty'))
        self.empty.setVisible(not total)
        self.list.setVisible(bool(total))
        self.list.setAccessibleName(self.hint.text() if recovery_only else self.main.tr_key('history'))
        self.first.setText(tr('history_first'))
        self.newer.setText(tr('history_newer'))
        self.older.setText(tr('history_older'))
        self.last.setText(tr('history_last'))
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
            for identifier, operation in self.operations.items():
                item = QListWidgetItem()
                item.setData(Qt.UserRole, identifier)
                item.setData(Qt.AccessibleTextRole, operation_title(self.main, operation) + first_item_hint(operation))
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
