"""Confirmation and recovery views for Linux. Web bins are always separate."""
from pathlib import Path
import threading

from PySide6.QtCore import Qt, QUrl
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import (QAbstractItemView, QCheckBox, QDialog, QDialogButtonBox, QHeaderView,
                               QLabel, QMenu, QPlainTextEdit, QPushButton, QRadioButton,
                               QTreeWidget, QTreeWidgetItem, QVBoxLayout)

from . import cloud_trash, linux_trash
from .controls import ActionRow, size_desktop_dialog
from .filesystem import remote_location
from .formatting import local_timestamp
from .operations import Cancelled, UndoConflict, history_error_key
from .provider_mounts import managed


def contains_online_location(main, paths):
    from .external_cloud import root_for
    roots = list(cloud_trash.alias_roots(main))
    roots.extend(root_for(main, profile) for profile in (*main.online_profiles, *main.external_cloud_profiles)
                 if profile['kind'] in cloud_trash.WEBSITES)
    return any(path == root or path in root.parents for path in paths for root in roots)


def confirm(main, parent, title, paths):
    from .ui import confirm_scrollable_removal
    body = main.tr_key('bin_warning') + '\n\n' + '\n'.join(map(str, paths))
    return confirm_scrollable_removal(parent, title, body, main.tr_key('cancel'))


def choose(main, entries, immediate=False):
    from .ui import Task, human_size
    tr = main.tr_key
    paths = [entry.path for entry in entries]
    if contains_online_location(main, paths):
        main.status.setText(tr('provider_trash_use_online'))
        return
    private = any(remote_location(p.parent) or managed(p.parent) for p in paths)
    dialog = QDialog(main)
    dialog.setObjectName('DeleteChoice')
    dialog.setWindowTitle(tr('bin_delete') if immediate else tr('trash'))
    size_desktop_dialog(dialog, 540, 365)
    layout = QVBoxLayout(dialog)
    summary = QLabel(tr('working'))
    summary.setTextFormat(Qt.PlainText)
    summary.setWordWrap(True)
    layout.addWidget(summary)
    names = QPlainTextEdit()
    names.setReadOnly(True)
    names.setTabChangesFocus(True)
    names.setPlainText('\n'.join(map(str, paths)))
    layout.addWidget(names)
    trash = QRadioButton(tr('private_trash') if private or linux_trash.snap_trash() else tr('bin_system'))
    permanent = QRadioButton(tr('bin_delete'))
    permanent.setObjectName('PermanentChoice')
    layout.addWidget(trash)
    layout.addWidget(permanent)
    warning = QLabel(tr('bin_warning'))
    warning.setWordWrap(True)
    layout.addWidget(warning)
    permanent.toggled.connect(warning.setVisible)
    key = linux_trash.volume_key(paths) if not private else None
    remember = QCheckBox(tr('bin_remember'))
    remember.setObjectName('RememberChoice')
    remember.setVisible(bool(key) and not immediate)
    layout.addWidget(remember)
    buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
    layout.addWidget(buttons)
    accept = buttons.button(QDialogButtonBox.Ok)
    accept.setAutoDefault(False)
    accept.setEnabled(False)
    cancel = buttons.button(QDialogButtonBox.Cancel)
    cancel.setDefault(True)
    cancel.setText(tr('cancel'))
    cancel.setFocus()
    buttons.rejected.connect(dialog.reject)
    buttons.accepted.connect(dialog.accept)

    def update():
        accept.setText(tr('bin_delete') if permanent.isChecked() else tr('provider_trash'))
        warning.setVisible(permanent.isChecked())

    permanent.toggled.connect(update)
    trash.setVisible(not immediate)
    preferred = bool(key and main.settings.value(key) == 'permanent')
    (permanent if immediate or preferred else trash).setChecked(True)
    update()
    stop = threading.Event()
    approved = {}

    def check():
        if stop.is_set():
            raise Cancelled()

    def measure():
        main.engine.protect_state(paths)
        size, proof = linux_trash.inspect_selection(paths, check)
        for entry in entries:
            stamp = entry.folder_stamp if entry.directory else entry.file_stamp
            if stamp and tuple(proof[entry.path][1][entry.path]) != tuple(stamp):
                raise UndoConflict('undo_target_changed', entry.path)
        return size, proof

    def measured(value, error):
        if stop.is_set():
            return
        if error:
            label = history_error_key(error) or getattr(error, 'key', '')
            summary.setText(tr(label) if label else str(error))
            return
        size, proof = value
        summary.setText(f'{len(paths)} {tr("items")} · {human_size(size)}')
        approved.update(proof)
        accept.setEnabled(True)

    task = Task(measure)
    task.signals.result.connect(measured, Qt.QueuedConnection)
    main.start_background(task)
    try:
        if dialog.exec() != QDialog.Accepted or not approved:
            return
        erase = permanent.isChecked()
        if erase and not immediate and not confirm(main, main, tr('bin_delete'), paths):
            return
        if key and not immediate and remember.isChecked():
            main.settings.setValue(key, 'permanent' if erase else 'trash')
        if not erase:
            main.run_trash(entries, approved=approved)
            return

        def remove():
            engine = main.engine
            engine.protect_state(paths)
            if contains_online_location(main, paths) or any(
                    cloud_trash.needs_provider_trash(main, entry) for entry in entries):
                raise UndoConflict('undo_target_changed', paths[0])
            if linux_trash.inspect_selection(paths, engine.check_cancel)[1] != approved:
                raise UndoConflict('undo_target_changed', paths[0])
            for path in paths:
                linux_trash.remove_verified(path, approved[path], engine.check_cancel)

        from .transfers_ui import resources
        remove.reserved = [pair for path in paths for pair in resources(
            dict(sources=[str(path)], directory=str(path.parent), move=True))]
        remove.label = tr('bin_delete')
        if not main.transfers.can_run_file_action(remove):
            main.status.setText(tr('cloud_open_reserved'))
            return
        main.run_operation(remove)
    finally:
        stop.set()
        dialog.deleteLater()


class TrashPanel(QDialog):
    def __init__(self, main):
        super().__init__(main)
        self.main = main
        self.setObjectName('TrashPanel')
        tr = main.tr_key
        self.setWindowTitle(tr('place_trash'))
        size_desktop_dialog(self, 865, 505)
        layout = QVBoxLayout(self)
        links = ActionRow()
        layout.addLayout(links)
        system = QPushButton(tr('bin_system') + ' ↗')
        system.clicked.connect(self.open_system)
        links.addWidget(system)
        sites = QPushButton(tr('restore_provider_trash'))
        menu = QMenu(sites)
        from .connection_actions import open_provider_site
        for kind, url in cloud_trash.WEBSITES.items():
            menu.addAction(cloud_trash.PROVIDER_NAMES[kind], lambda checked=False, u=url: open_provider_site(main, u))
        sites.setMenu(menu)
        links.addWidget(sites)
        self.summary = QLabel()
        self.summary.setTextFormat(Qt.PlainText)
        self.summary.setWordWrap(True)
        layout.addWidget(self.summary)
        self.tree = QTreeWidget()
        self.tree.setRootIsDecorated(False)
        self.tree.setAlternatingRowColors(True)
        self.tree.setSelectionMode(QAbstractItemView.ExtendedSelection)
        self.tree.setHeaderLabels([tr('bin_path'), tr('bin_date'), tr('size'), tr('place_trash')])
        self.tree.header().setStretchLastSection(False)
        self.tree.header().setSectionResizeMode(0, QHeaderView.Stretch)
        for column in (1, 2, 3):
            self.tree.header().setSectionResizeMode(column, QHeaderView.ResizeToContents)
        layout.addWidget(self.tree)
        buttons = ActionRow()
        layout.addLayout(buttons)
        for key in ('bin_restore', 'bin_delete', 'bin_empty', 'bin_clean', 'close'):
            button = QPushButton(tr(key))
            button.setObjectName(key)
            button.setAutoDefault(False)
            button.clicked.connect(lambda checked=False, k=key: self.perform(k))
            buttons.addWidget(button)
        self.tree.itemSelectionChanged.connect(self.update_buttons)
        self.reload()

    def open_system(self):
        if not QDesktopServices.openUrl(QUrl('trash:///')):
            self.summary.setText(self.main.tr_key('bin_open_error'))

    def update_buttons(self):
        for key in ('bin_restore', 'bin_delete'):
            self.findChild(QPushButton, key).setEnabled(bool(self.tree.selectedItems()) and not self.main.busy)
        self.findChild(QPushButton, 'bin_empty').setEnabled(bool(self.rows) and not self.main.busy)
        self.findChild(QPushButton, 'bin_clean').setEnabled(bool(self.helpers) and not self.main.busy)

    def reload(self):
        from .ui import human_size
        tr = self.main.tr_key
        self.rows = []
        self.helpers = dict(self.main.engine.empty_helpers)
        self.tree.clear()
        sizes = []
        for op in reversed(self.main.engine.history):
            if op['label'] != 'trash':
                continue
            for record in op['records']:
                if record.get('reverted') or record['kind'] != 'move':
                    continue
                size = record.get('trash_size')
                label = tr('bin_system' if record.get('system_trash') and not linux_trash.snap_trash() else 'private_trash')
                row = QTreeWidgetItem([record['source'], local_timestamp(op['time'], self.main.language),
                                       human_size(size) if size is not None else '—', label])
                row.setToolTip(0, record['source'])
                row.setData(0, Qt.UserRole, len(self.rows))
                self.tree.addTopLevelItem(row)
                self.rows.append((op, record))
                sizes.append(size)
        total = human_size(sum(sizes)) if None not in sizes else '—'
        self.summary.setText(f'OpenCommander · {len(sizes)} {tr("items")} · {total}')
        self.update_buttons()

    def perform(self, key):
        if key == 'close':
            self.close()
            return
        if self.main.busy:
            return
        engine = self.main.engine
        rows = self.rows if key == 'bin_empty' else [self.rows[r.data(0, Qt.UserRole)] for r in self.tree.selectedItems()]
        helpers = self.helpers
        paths = list(helpers) if key == 'bin_clean' else [r['source'] for _, r in rows]
        if not paths:
            return
        if key != 'bin_restore' and not confirm(self.main, self, self.main.tr_key(key), paths):
            return

        from .transfers_ui import conflicts, resources
        reserved = [(Path(r[field]), True) for _, r in rows for field in ('source', 'destination')]
        busy_message = self.main.tr_key('cloud_open_reserved')

        def work():
            if any(conflicts(reserved, resources(job)) for job in engine.transfers.jobs()):
                from .operations import SafetyError
                raise SafetyError(busy_message)
            if key == 'bin_clean':
                linux_trash.clean_helpers(engine, helpers)
                return
            for op, record in rows:
                engine.check_cancel()
                if op not in engine.history or record not in op['records']:
                    raise UndoConflict('undo_target_changed', record['source'])
                if key == 'bin_restore':
                    engine.undo(op['id'], webdav_main=self.main, only=record)
                else:
                    linux_trash.purge(engine, op, record)

        def completed(value, error):
            for parent in {Path(r['source']).parent for _, r in rows if r.get('webdav_mount')}:
                self.main.refresh_webdav_rename(parent)
            self.reload()
            if error:
                self.summary.setText(self.main.status.text())

        work.finished = completed
        if self.main.run_operation(work):
            self.update_buttons()
