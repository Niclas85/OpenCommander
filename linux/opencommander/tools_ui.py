"""Asynchronous search, comparison and preview-first batch rename dialogs."""
import sqlite3
import threading
import time
from pathlib import Path
from PySide6.QtCore import QAbstractListModel, Qt, QEvent, QRect, QSize
from PySide6.QtGui import QFontMetrics, QPalette
from PySide6.QtWidgets import (QDialog, QVBoxLayout, QHBoxLayout, QGridLayout, QLineEdit, QLabel,
    QPushButton, QCheckBox, QListView, QProgressBar, QSpinBox, QTextEdit, QStyledItemDelegate,
    QStyleOption, QStyleOptionViewItem, QStyle, QScrollArea, QSizePolicy, QWidget)
from . import commander_tools as tools
from . import cloud_rename, cloud_tools, cloud_trash, pcloud_batch_rename, webdav_rename
from .controls import ActionRow, size_desktop_dialog
from .external_cloud import root_for
from .filesystem import FolderListingChanged
from .operations import Cancelled, SafetyError


RESULT_DETAIL = Qt.UserRole + 1


class ToolResultDelegate(QStyledItemDelegate):
    """Draw the path on its own line, including in compact Qt themes."""
    def sizeHint(self, option, index):
        return QSize(0, 2 * option.fontMetrics.height() + 14)

    def paint(self, painter, option, index):
        option = QStyleOptionViewItem(option)
        self.initStyleOption(option, index)
        title = str(index.data(Qt.DisplayRole) or '').replace('\n', '␊')
        detail = str(index.data(RESULT_DETAIL) or '').replace('\n', '␊')
        option.text = ''
        option.widget.style().drawControl(QStyle.CE_ItemViewItem, option, painter, option.widget)
        rect = option.rect.adjusted(8, 6, -8, -6)
        rtl = option.direction == Qt.RightToLeft
        if index.data(Qt.UserRole):
            indicator = QStyleOption()
            indicator.initFrom(option.widget)
            trailing = rect.adjusted(rect.width() - 12, 0, 0, 0)
            indicator.rect = QStyle.visualRect(option.direction, rect, trailing)
            arrow = QStyle.PE_IndicatorArrowLeft if rtl else QStyle.PE_IndicatorArrowRight
            option.widget.style().drawPrimitive(arrow, indicator, painter, option.widget)
            if rtl:
                rect.adjust(18, 0, 0, 0)
            else:
                rect.adjust(0, 0, -18, 0)
        metrics = QFontMetrics(option.font)
        selected = bool(option.state & QStyle.State_Selected)
        foreground = option.palette.color(QPalette.HighlightedText if selected else QPalette.Text)
        painter.save()
        painter.setClipRect(rect)
        painter.setFont(option.font)
        painter.setPen(foreground)
        line = QRect(rect.left(), rect.top(), rect.width(), metrics.height())
        title_alignment = Qt.AlignRight if rtl else Qt.AlignLeft
        painter.drawText(line, title_alignment | Qt.AlignVCenter | Qt.TextSingleLine,
                         metrics.elidedText(title, Qt.ElideLeft if rtl else Qt.ElideRight, rect.width()))
        if not selected:
            foreground.setAlpha(195)
            painter.setPen(foreground)
        line.translate(0, metrics.height() + 2)
        painter.drawText(line, Qt.AlignLeft | Qt.AlignVCenter | Qt.TextSingleLine | Qt.TextForceLeftToRight,
                         metrics.elidedText(detail, Qt.ElideMiddle, rect.width()))
        painter.restore()


class ToolResults(QAbstractListModel):
    def __init__(self, parent, mode, states, rename_path=None):
        super().__init__(parent)
        self.mode, self.states = mode, states
        self.rename_path = rename_path
        self.rows = ()

    def replace(self, rows=()):
        self.beginResetModel()
        self.rows = rows
        self.endResetModel()

    def rowCount(self, parent=None):
        return 0 if parent is not None and parent.isValid() else len(self.rows)

    def data(self, index, role=Qt.DisplayRole):
        if not index.isValid() or index.row() >= len(self.rows) or role not in (
                Qt.DisplayRole, Qt.AccessibleDescriptionRole, Qt.AccessibleTextRole, Qt.ToolTipRole, Qt.UserRole, RESULT_DETAIL):
            return None
        row = self.rows[index.row()]
        if self.mode == 'search':
            title = row.name
            detail = row.display_path if isinstance(row, cloud_tools.CloudEntry) else str(row.path)
        elif self.mode == 'compare':
            name, state, error = row
            title, detail = self.states[state], name + (' · ' + error if error else '')
        else:
            title, detail = f'{row.source.name} → {row.destination.name}', self.rename_path or str(row.source.parent)
        if role == Qt.DisplayRole:
            return title
        if role == Qt.AccessibleTextRole:
            return title + '\n' + detail
        if role == Qt.UserRole:
            return str(row.path) if self.mode == 'search' else None
        if role == RESULT_DETAIL and self.mode == 'search':
            if isinstance(row, cloud_tools.CloudEntry):
                return row.display_path.removesuffix(row.name)
            return str(row.path.parent)
        return detail


class ToolsDialog(QDialog):
    def __init__(self, main, mode):
        super().__init__(main)
        self.main, self.mode = main, mode
        self.pane = main.active
        self.result_origin = self.pane.tabs.current(), self.pane.location()
        self.roots = tuple(pane.directory for pane in main.panes)
        self.hidden = main.hidden
        self.cancel = threading.Event()
        self.pending = False
        self.plan = None
        self.entries = self.pane.selected() if mode == 'rename' else []
        self.rename_profile = cloud_tools.profile_for(main, self.pane.directory) if mode == 'rename' else None
        self.rename_backend = cloud_rename.backend_for(self.rename_profile['kind']) if self.rename_profile else None
        if self.entries and not self.rename_backend and any(not entry.directory for entry in self.entries):
            self.rename_profile = webdav_rename.profile_for(main, self.pane.directory)
            if self.rename_profile:
                self.rename_backend = webdav_rename
        self.de = main.language == 'de'
        tr = main.tr_key
        title = tr('tools_title_' + mode)
        self.setWindowTitle(title)
        if mode == 'search':
            self.setObjectName('CommanderSearch')
        self.setLayoutDirection(main.layoutDirection())
        self.setWindowModality(Qt.WindowModal)
        self.setAttribute(Qt.WA_DeleteOnClose)
        size_desktop_dialog(self, 940, 720)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(20, 20, 20, 20)
        layout.setSpacing(12)
        heading = QLabel(title)
        heading.setStyleSheet('font-size: 19px; font-weight: 600;')
        layout.addWidget(heading)
        self.form_scroll = QScrollArea()
        self.form_scroll.setWidgetResizable(True)
        self.form_scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.form_scroll.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Preferred)
        form_widget = QWidget()
        form_widget.setObjectName('scrollBody')
        self.form_scroll.setWidget(form_widget)
        form = QVBoxLayout(form_widget)
        form.setContentsMargins(0, 0, 0, 0)
        layout.addWidget(self.form_scroll)
        self.fields = []
        fields = QGridLayout()
        fields.setHorizontalSpacing(12)
        fields.setVerticalSpacing(8)
        fields.setColumnMinimumWidth(0, 210 if mode == 'search' else 160)
        fields.setColumnStretch(1, 1)

        def field(row, label, widget):
            caption = QLabel(label)
            caption.setBuddy(widget)
            caption.setWordWrap(True)
            fields.addWidget(caption, row, 0)
            fields.addWidget(widget, row, 1)
            self.fields.append(widget)

        if mode == 'search':
            self.note(form, tr('tools_help_search'))
            self.search_profile = cloud_tools.profile_for(main, self.pane.directory)
            path = str(self.pane.directory)
            if self.search_profile:
                path = cloud_tools.display_path(main, self.search_profile, self.pane.directory)
            self.path = QLineEdit(path)
            self.path.setObjectName('CommanderSearchPath')
            self.path.setLayoutDirection(Qt.LeftToRight)
            self.path.setCursorPosition(0)
            self.path.setClearButtonEnabled(True)
            self.query = QLineEdit('*')
            self.query.setObjectName('CommanderSearchPattern')
            self.query.setClearButtonEnabled(True)
            field(0, tr('tools_search_path'), self.path)
            field(1, tr('tools_name_pattern'), self.query)
            form.addLayout(fields)
            self.sensitive = QCheckBox(tr('tools_match_case'))
            self.sensitive.setObjectName('CommanderSearchMatchCase')
            self.fields.append(self.sensitive)
            form.addWidget(self.sensitive)
            self.path.textChanged.connect(self.invalidate)
            self.query.textChanged.connect(self.invalidate)
            self.sensitive.toggled.connect(self.invalidate)
        elif mode == 'compare':
            paths = [cloud_tools.display_path(main, profile, path) if (profile := cloud_tools.profile_for(main, path)) else str(path)
                     for path in self.roots]
            pair = '\n↔ '.join(paths)
            self.note(form, pair, selectable=True)
            self.note(form, tr('tools_help_compare'))
        else:
            self.note(form, tr('tools_help_rename'))
            if self.rename_backend:
                self.note(form, self.t('Bei Abbruch bleiben bereits ausgeführte Umbenennungen in der Historie erhalten.',
                                       'After cancellation, completed renames remain in History.'))
            self.pattern = QLineEdit('[N][E]')
            self.pattern.setLayoutDirection(Qt.LeftToRight)
            self.find = QLineEdit()
            self.replacement = QLineEdit()
            self.start = QSpinBox()
            self.start.setRange(0, 2147480000)
            self.start.setValue(1)
            self.digits = QSpinBox()
            self.digits.setRange(1, 9)
            self.digits.setValue(3)
            field(0, tr('tools_rename_pattern'), self.pattern)
            field(1, tr('tools_find'), self.find)
            field(2, tr('tools_replace_with'), self.replacement)
            field(3, tr('tools_counter_start'), self.start)
            field(4, tr('tools_counter_digits'), self.digits)
            form.addLayout(fields)
            for widget in (self.pattern, self.find, self.replacement):
                widget.textChanged.connect(self.invalidate)
            for widget in (self.start, self.digits):
                widget.valueChanged.connect(self.invalidate)
        form.addStretch()
        self.items = QListView()
        self.items.setUniformItemSizes(True)
        self.items.setLayoutMode(QListView.Batched)
        self.items.setBatchSize(256)
        self.items.setVerticalScrollMode(QListView.ScrollPerPixel)
        self.items.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.items.setItemDelegate(ToolResultDelegate(self.items))
        states = {state: tr(key) for state, key in (('equal', 'tools_equal'), ('different', 'tools_different'),
                  ('content_matches', 'tools_content_matches'),
                  ('left', 'tools_left_only'), ('right', 'tools_right_only'), ('unreadable', 'tools_unreadable'))}
        rename_path = cloud_tools.display_path(main, self.rename_profile, self.pane.directory) if self.rename_backend else None
        self.results = ToolResults(self.items, mode, states, rename_path)
        self.items.setModel(self.results)
        if mode == 'search':
            self.items.clicked.connect(self.open_result)
            self.items.installEventFilter(self)
        if mode == 'search':
            row = QGridLayout()
            row.setColumnStretch(0, 1)
            row.setColumnStretch(2, 1)
            row.setHorizontalSpacing(20)
        else:
            row = ActionRow()
        self.run_button = QPushButton(tr('preview' if mode == 'rename' else 'tools_start'))
        self.run_button.setDefault(True)
        self.run_button.clicked.connect(self.run)
        self.run_button.setObjectName('CommanderToolRun')
        if mode == 'search':
            row.addWidget(self.run_button, 0, 1)
        else:
            row.addWidget(self.run_button)
        self.apply_button = QPushButton(tr('tools_apply'))
        self.apply_button.setAutoDefault(False)
        self.apply_button.setVisible(mode == 'rename')
        self.apply_button.setEnabled(False)
        self.apply_button.clicked.connect(self.apply)
        if mode != 'search':
            row.addWidget(self.apply_button)
        else:
            self.apply_button.setParent(self)
            self.apply_button.hide()
        self.cancel_button = QPushButton(self.close_caption())
        self.cancel_button.setObjectName('CommanderToolClose')
        self.cancel_button.setAutoDefault(False)
        self.cancel_button.clicked.connect(self.reject)
        if mode == 'search':
            row.addWidget(self.cancel_button, 0, 2, Qt.AlignTrailing)
        else:
            row.addWidget(self.cancel_button)
        layout.addLayout(row)
        self.progress = QProgressBar()
        self.progress.setRange(0, 0)
        self.progress.hide()
        layout.addWidget(self.progress)
        self.status = QLabel()
        self.status.setTextFormat(Qt.PlainText)
        self.status.setWordWrap(True)
        status_row = QHBoxLayout()
        status_row.addWidget(self.status, 1)
        self.warning_button = QPushButton(tr('tools_warnings'))
        self.warning_button.setAutoDefault(False)
        self.warning_button.setCheckable(True)
        self.warning_button.hide()
        self.warnings = QTextEdit()
        self.warnings.setReadOnly(True)
        self.warnings.setMaximumHeight(92)
        self.warnings.setAccessibleName(self.warning_button.text())
        self.warnings.hide()
        self.warning_button.toggled.connect(self.warnings.setVisible)
        status_row.addWidget(self.warning_button)
        layout.addLayout(status_row)
        layout.addWidget(self.warnings)
        layout.addWidget(self.items, 1)
        if mode == 'search':
            self.query.setFocus()
            self.query.selectAll()

    def t(self, de, en):
        return de if self.de else en

    def eventFilter(self, watched, event):
        if (watched is self.items and event.type() == QEvent.KeyPress and
                event.key() in (Qt.Key_Return, Qt.Key_Enter) and self.items.currentIndex().isValid()):
            self.open_result(self.items.currentIndex())
            return True
        return super().eventFilter(watched, event)

    def note(self, layout, caption, *, selectable=False):
        label = QLabel(caption)
        label.setTextFormat(Qt.PlainText)
        label.setWordWrap(True)
        if selectable:
            label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        layout.addWidget(label)

    def invalidate(self, *args):
        self.plan = None
        if hasattr(self, 'apply_button'):
            self.apply_button.setEnabled(False)
            self.results.replace()
            self.status.clear()
            self.warning_button.setChecked(False)
            self.warning_button.hide()
            self.warnings.clear()

    def search(self, value, query, hidden, sensitive, cancel, report):
        prefix = self.search_profile['name'] + ':/' if self.search_profile else ''
        if prefix and value.startswith(prefix):
            relative = value[len(prefix):].rstrip('/')
            root = root_for(self.main, self.search_profile)
            directory = root / cloud_trash.relative_path(relative) if relative else root
            profile = cloud_tools.profile_for(self.main, directory)
            if profile is None or profile['id'] != self.search_profile['id']:
                raise SafetyError(cloud_trash.CHANGED)
        else:
            directory = tools.search_directory(value)
            profile = cloud_tools.profile_for(self.main, directory)
        if profile is not None:
            return cloud_tools.search(self.main, profile, directory, query, hidden, sensitive, cancel, report)
        return tools.search(directory, query, hidden, sensitive, cancel, report)

    def close_caption(self):
        if self.mode == 'search':
            return self.main.tr_key('cancel') + ' / ' + self.main.tr_key('close')
        return self.main.tr_key('close')

    def set_working(self, working):
        self.pending = working
        self.run_button.setEnabled(not working)
        for field in self.fields:
            field.setEnabled(not working)
        self.cancel_button.setText(self.main.tr_key('cancel') if working else self.close_caption())
        self.cancel_button.setEnabled(True)
        self.progress.setVisible(working)

    def run(self):
        if self.pending:
            return
        from .ui import Task
        self.invalidate()
        if self.mode == 'rename' and not self.rename_backend and any(
                not entry.directory and pcloud_batch_rename.is_pcloud_path(self.main, entry.path) for entry in self.entries):
            self.status.setText(pcloud_batch_rename.FILES_UNSUPPORTED)
            return
        if self.mode == 'search' and not self.query.text():
            self.status.setText(self.main.tr_key('tools_missing_query'))
            return
        self.cancel = threading.Event()
        self.set_working(True)
        self.status.setText(self.main.tr_key('working'))
        hidden, cancel = self.hidden, self.cancel
        if self.mode == 'search':
            root = self.path.text()
            query, sensitive = self.query.text(), self.sensitive.isChecked()
            work = lambda: self.search(root, query, hidden, sensitive, cancel, report)
        elif self.mode == 'compare':
            left, right = self.roots
            if cloud_tools.profile_for(self.main, left) or cloud_tools.profile_for(self.main, right):
                work = lambda: cloud_tools.compare(self.main, left, right, hidden, cancel, report)
            else:
                work = lambda: tools.compare(left, right, hidden, cancel, report)
        else:
            rule = self.pattern.text(), self.find.text(), self.replacement.text(), self.start.value(), self.digits.value()
            if self.rename_backend:
                work = lambda: self.rename_backend.preview(self.main, self.rename_profile, self.entries, rule, cancel, report)
            else:
                work = lambda: tools.rename_plan([entry.path for entry in self.entries], *rule, cancel=cancel)
        task = Task(work)
        last_report = [0.0]
        def report(count, name):
            now = time.monotonic()
            if now - last_report[0] >= 0.1:
                last_report[0] = now
                task.signals.progress.emit(count, name)
        def report_progress(count, name):
            if self.pending and not cancel.is_set():
                self.status.setText(f'{count} · {name}')
        task.signals.progress.connect(report_progress, Qt.QueuedConnection)

        def done(value, error):
            tr = self.main.tr_key
            self.set_working(False)
            if cancel.is_set():
                self.status.setText(tr('tools_cancelled'))
                return
            if isinstance(error, FolderListingChanged):
                self.status.setText(f'{tr("tools_changed_folder")} · {error.path}')
                return
            if error:
                self.status.setText(str(error))
                return
            if self.mode == 'rename':
                self.plan = value
                rows = value.rows if self.rename_backend else value
                self.results.replace(rows)
                # Editing while a preview runs invalidates its result.
                current = self.pattern.text(), self.find.text(), self.replacement.text(), self.start.value(), self.digits.value()
                self.apply_button.setEnabled(bool(rows) and current == rule)
                if current != rule:
                    self.plan = None
                self.status.setText(self.t('Vorschau prüfen, dann anwenden.', 'Review the preview, then apply.') if rows else
                                    self.t('Keine Namen ändern sich.', 'No names would change.'))
            else:
                rows, warnings = value
                if self.mode == 'search' and (self.path.text(), self.query.text(), self.sensitive.isChecked()) != (root, query, sensitive):
                    self.status.setText(self.t('Suchkriterien geändert. Starte die Suche erneut.', 'Search criteria changed. Start the search again.'))
                    return
                self.results.replace(rows)
                self.status.setText(f'{tr("tools_results")} · {len(rows)}' +
                                    (f' · {tr("tools_incomplete")} ({len(warnings)})' if warnings else ''))
                if warnings:
                    messages = warnings[:5]
                    if len(warnings) > len(messages):
                        more = len(warnings) - len(messages)
                        messages = [*messages, self.t(f'{more} weitere Hinweise', f'{more} more warnings')]
                    self.warnings.setPlainText('\n'.join(messages))
                    self.warning_button.show()
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def open_result(self, index):
        path = index.data(Qt.UserRole)
        if not path or self.pending or not self.can_reveal_result():
            return
        row = self.results.rows[index.row()]
        if isinstance(row, cloud_tools.CloudEntry) and row.stamp[1]:
            self.open_cloud_folder(row)
            return
        result = Path(path)
        hit = row if isinstance(row, cloud_tools.CloudEntry) or row.file_stamp or row.folder_stamp else None
        self.reveal_result(result.parent, result.name, select_name=result.name, search_hit=hit)

    def can_reveal_result(self):
        if self.main.closing:
            return False
        if self.result_origin != (self.pane.tabs.current(), self.pane.location()):
            self.status.setText(self.t('Der Dateibereich hat sich geändert. Öffne die Suche erneut.',
                                       'The file pane changed. Reopen the search.'))
            return False
        return True

    def reveal_result(self, directory, name, **options):
        self.accept()
        self.pane.navigate(directory, **options)
        self.pane.table.setFocus(Qt.ShortcutFocusReason)
        self.main.status.setText(name)

    def open_cloud_folder(self, row):
        from .ui import Task

        cancel = self.cancel = threading.Event()
        self.set_working(True)
        self.status.setText(self.t('Online-Ordner wird geprüft …', 'Checking online folder …'))
        task = Task(lambda: cloud_tools.folder_hit_listing(self.main, row, self.hidden, cancel))

        def opened(rows, error):
            self.set_working(False)
            if cancel.is_set():
                self.status.setText(self.main.tr_key('tools_cancelled'))
            elif error:
                self.status.setText(str(error))
            elif self.can_reveal_result():
                self.reveal_result(row.path, row.name, reconnect=False, prefetched=rows)

        task.signals.result.connect(opened, Qt.QueuedConnection)
        self.main.start_background(task)

    def apply(self):
        if not self.plan or self.pending or self.main.closing or not self.apply_button.isEnabled():
            return
        from .transfers_ui import conflicts, resources

        plan = self.plan
        rows = plan.rows if self.rename_backend else plan
        engine = self.main.engine.fork()

        def action():
            if self.rename_backend:
                self.rename_backend.apply(self.main, engine, plan)
            else:
                tools.rename_batch(engine, plan)

        paths = [path for row in rows if row.source.name != row.destination.name for path in (row.source, row.destination)]
        action.reserved = self.main.rename_reservations(paths, self.rename_profile if self.rename_backend else None)
        action.engine = engine
        occupied = self.t('Ein laufender oder gespeicherter Auftrag verwendet diese Pfade.',
                          'An active or saved transfer uses these paths.')
        if ((self.main.busy and not self.main.operation_running) or
                not self.main.transfers.can_run_file_action(action)):
            self.status.setText(occupied)
            return
        try:
            saved = engine.transfers.jobs()
        except (OSError, RuntimeError, ValueError, sqlite3.Error):
            self.status.setText(self.t('Gespeicherte Übertragungen konnten nicht geprüft werden.',
                                       'Could not check saved transfers.'))
            return
        if any(job['id'] not in self.main.transfers.cards and conflicts(action.reserved, resources(job)) for job in saved):
            self.status.setText(occupied)
            return

        with engine.history_lock:
            previous = {row['id'] for row in engine.history if row['label'] == 'multi_rename'}

        def finished(_value, error):
            if self.rename_backend is webdav_rename:
                self.main.refresh_webdav_rename(rows[0].source.parent)
            with engine.history_lock:
                count = sum(len(row['records']) for row in engine.history
                            if row['label'] == 'multi_rename' and row['id'] not in previous)
            self.set_working(False)
            if error:
                message = self.main.tr_key('tools_cancelled') if isinstance(error, Cancelled) else str(error)
                if count == 1:
                    message += '\n' + self.t('Ein Schritt in der Historie. Dort kannst du Rückgängig versuchen.',
                                              'One step in History. You can try to undo it there.')
                elif count:
                    message += '\n' + self.t(f'{count} Schritte in der Historie. Dort kannst du Rückgängig versuchen.',
                                              f'{count} steps in History. You can try to undo them there.')
            else:
                message = self.t(f'{count} umbenannt. Rückgängig über die Historie.',
                                 f'{count} renamed. Undo through History.')
            self.status.setText(message)

        action.finished = finished
        self.invalidate()
        self.cancel = engine.cancel
        self.set_working(True)
        self.status.setText(self.t('Wird umbenannt …', 'Renaming …'))
        self.main.run_operation(action)

    def closeEvent(self, event):
        if self.pending:
            self.reject()
            event.ignore()
        else:
            super().closeEvent(event)

    def reject(self):
        if self.pending:
            self.cancel.set()
            self.cancel_button.setEnabled(False)
            self.status.setText(self.main.tr_key('tools_cancelling'))
        else:
            super().reject()
