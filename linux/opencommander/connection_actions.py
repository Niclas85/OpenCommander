"""Actions for the connection shown in a file pane."""
from pathlib import Path
import threading

from PySide6.QtCore import QStandardPaths, QUrl
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import QFileDialog

from . import cloud_targets, cloud_trash
from .operations import SafetyError
from .transfer_store import capture_drop, mount_identity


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
        add('connection_provider_site', lambda: QDesktopServices.openUrl(QUrl(address)))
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
