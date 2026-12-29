"""Actions for the connection shown in a file pane."""
from pathlib import Path
import threading

from PySide6.QtCore import QStandardPaths, QUrl, Qt
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import (QApplication, QDialog, QDialogButtonBox, QFileDialog, QLabel,
                               QLineEdit, QVBoxLayout)

from . import cloud_targets, cloud_trash
from .operations import SafetyError
from .transfer_store import capture_drop, mount_identity


def show_provider_address(main, address):
    """Keep the public address available when the desktop has no browser handler."""
    dialog = QDialog(main)
    dialog.setObjectName('providerAddress')
    dialog.setAttribute(Qt.WA_DeleteOnClose)
    dialog.setWindowTitle(main.tr_key('connection_provider_site'))
    layout = QVBoxLayout(dialog)
    notice = QLabel(main.tr_key('provider_browser_failed'))
    notice.setWordWrap(True)
    layout.addWidget(notice)
    field = QLineEdit(address)
    field.setReadOnly(True)
    field.setLayoutDirection(Qt.LeftToRight)
    field.setAccessibleName(dialog.windowTitle())
    layout.addWidget(field)
    buttons = QDialogButtonBox(QDialogButtonBox.Close)
    close = buttons.button(QDialogButtonBox.Close)
    close.setText(main.tr_key('close'))
    close.setDefault(True)
    buttons.rejected.connect(dialog.reject)
    copy = buttons.addButton(main.tr_key('share_copy'), QDialogButtonBox.ActionRole)
    copy.setAutoDefault(False)
    copy.clicked.connect(lambda: QApplication.clipboard().setText(address))
    layout.addWidget(buttons)
    dialog.resize(min(520, main.screen().availableGeometry().width() - 24), dialog.sizeHint().height())
    dialog.open()
    field.selectAll()


def open_provider_site(main, address):
    if not QDesktopServices.openUrl(QUrl(address)):
        show_provider_address(main, address)


def populate(menu, pane):
    from .cloud_actions import PROVIDER_HOME
    from .online_ui import disconnect_profile

    main = pane.main
    menu.clear()
    directory, archive, _ = pane.location()
    connection = main.connection_location(directory)
    if not connection or archive or main.closing:
        return
    profile, root = connection
    tab = pane.tabs.current()
    main.activate(pane)

    def current():
        return (not main.closing and pane.tabs.current() is tab and pane.location() == (directory, None, '')
                and main.connection_location(directory) == (profile, root))

    def add(key, callback, *, enabled=True):
        def invoke():
            if current():
                main.activate(pane)
                callback()
        action = menu.addAction(main.tr_key(key))
        action.setObjectName(key)
        action.setEnabled(enabled)
        action.triggered.connect(invoke)
        return action

    writable = (pane.remote and getattr(pane, 'listed_location', None) == pane.location()
                and pane.retry_loading.isHidden() and pane.stop_loading.isHidden()
                and not (main.busy and not main.operation_running))
    cloud = profile['kind'] in cloud_trash.WEBSITES
    add('refresh' if pane.remote else 'connection_reconnect', lambda: pane.refresh(reconnect=True))
    if not profile.get('external'):
        add('connection_repair', lambda: main.edit_online_profile(profile, reconnect=True))
    if address := PROVIDER_HOME.get(profile['kind']):
        add('connection_provider_site', lambda: open_provider_site(main, address))
    menu.addSeparator()
    add('path_up', pane.up, enabled=pane.parent_folder(connection) is not None)
    add('new_folder', main.new_folder, enabled=writable)
    if not cloud or cloud_targets.supports_readback(profile):
        add('connection_upload_files', lambda: upload(pane, profile, directory, current, folder=False), enabled=writable)
        add('connection_upload_folder', lambda: upload(pane, profile, directory, current, folder=True), enabled=writable)
    if pane.selected():
        pane.table.add_selection_actions(menu.addMenu(main.tr_key('connection_selection')))
    if pane.remote and not profile.get('external'):
        menu.addSeparator()
        add('connection_disconnect', lambda: disconnect_profile(main, profile, parent=main), enabled=not main.busy)


def upload(pane, profile, directory, current, *, folder):
    main = pane.main
    cloud = cloud_targets.supports_readback(cloud_trash.location(main, directory))
    known_folder = pane.tree.cloud_folder_identity(directory) if cloud else None

    def target_identity():
        if cloud:
            scope = cloud_trash.directory_scope(main, profile, directory, threading.Event())
            folder_identity = profile['id'], scope.get('folder_id')
            if known_folder is not None and folder_identity != known_folder:
                raise SafetyError(cloud_trash.CHANGED)
            return scope, folder_identity
        mount = mount_identity(directory)
        if not mount:
            raise SafetyError(main.tr_key('connection_changed'))
        return mount, None

    def choose(target):
        if not current():
            return
        title = main.tr_key('connection_upload_folder' if folder else 'connection_upload_files').rstrip(' …')
        start = QStandardPaths.writableLocation(QStandardPaths.HomeLocation)
        if folder:
            directory_name = QFileDialog.getExistingDirectory(main, title, start)
            names = [directory_name] if directory_name else []
        else:
            names, _ = QFileDialog.getOpenFileNames(main, title, start)
        if not current():
            return
        if not names:
            main.status.setText(main.tr_key('transfer_cancelled'))
            return
        paths = tuple(Path(name) for name in names)

        def checked_target():
            if target_identity() != target:
                raise SafetyError(cloud_trash.CHANGED)
            binding = capture_drop(paths, directory, selection=True, remote_target=True)
            if target[1] is not None:
                binding['cloud_folder'] = target[1]
            return binding

        def accepted(binding):
            if current():
                main.activate(pane)
                main.transfer(False, paths, directory, drop=binding)

        main.run_readonly(checked_target, accepted)

    main.status.setText(main.tr_key('path_checking'))
    main.run_readonly(target_identity, choose)


def offer_online_trash(main, entries, parent=None):
    """Navigate only. A folder name is never authority to delete an online object."""
    from PySide6.QtWidgets import QMessageBox
    from .cloud_actions import PROVIDER_HOME
    from .transfers_ui import reservation_path

    def providers(entry):
        profile = cloud_trash.location(main, entry.path)
        if profile:
            return {profile['kind']}
        if kind := cloud_trash.gvfs_provider_kind(entry.path):
            return {kind}
        paths = (entry.path, reservation_path(entry.path.parent) / entry.path.name)
        return {kind for kind in PROVIDER_HOME
                for root in cloud_trash.alias_roots(main, kind, include_unknown=False)
                if any(path.is_relative_to(root) for path in paths)}

    candidates = [providers(entry) for entry in entries]
    kind = next(iter(candidates[0])) if all(len(c) == 1 and c == candidates[0] for c in candidates) else None
    title = cloud_trash.PROVIDER_NAMES.get(kind, main.tr_key('provider_trash'))
    box = QMessageBox(QMessageBox.Information, title, main.tr_key('provider_trash_use_online'),
                      QMessageBox.Cancel, parent or main)
    box.setTextFormat(Qt.PlainText)
    box.setInformativeText(main.tr_key('sync_trash_reselect'))
    cancel = box.button(QMessageBox.Cancel)
    cancel.setText(main.tr_key('cancel'))
    box.setDefaultButton(cancel)
    box.setEscapeButton(cancel)
    profiles = [p for p in main.online_profiles if p['kind'] == kind]
    label = main.tr_key('sync_open_online' if len(profiles) == 1 else 'sync_open_connections')
    online = box.addButton(label, QMessageBox.ActionRole)
    web = box.addButton(main.tr_key('restore_provider_trash'), QMessageBox.ActionRole) if kind else None
    box.exec()
    if main.closing:
        return
    if box.clickedButton() is online:
        if len(profiles) == 1 and profiles[0] in main.online_profiles:
            main.open_online_profile(profiles[0])
        else:
            main.connections()
            dialog = getattr(main, 'connections_dialog', None)
            if dialog is not None:
                dialog.focus_cloud_provider(kind)
    elif web and box.clickedButton() is web:
        open_provider_site(main, PROVIDER_HOME[kind])
