from pathlib import Path, PureWindowsPath
import os
from urllib.parse import urlsplit
from PySide6.QtCore import Qt, QTimer
from PySide6.QtWidgets import (QDialog, QHBoxLayout, QLabel, QListWidget,
                              QListWidgetItem, QPushButton, QLineEdit, QMessageBox, QProgressBar,
                              QGroupBox, QVBoxLayout)
from . import integrations
from .controls import scrollable_dialog_layout
from .places_ui import drive_icon, provider_icon
from .provider_mounts import mount_namespace_path


class ConnectionsDialog(QDialog):
    def __init__(self, main):
        super().__init__(main)
        self.main = main
        self.pending = False
        self.setWindowTitle(self.t('Verbindungen', 'Connections'))
        self.resize(780, 480)
        layout = scrollable_dialog_layout(self)
        layout.addWidget(QLabel(self.t('USB, Laufwerke, Netzwerk und Cloud', 'USB, drives, network and cloud')))
        self.items = QListWidget()
        self.items.setSpacing(5)
        layout.addWidget(self.items)
        self.items.itemDoubleClicked.connect(lambda _: self.open_selected())
        row = QHBoxLayout()
        for de, en, callback in [('Öffnen / Einbinden', 'Open / Mount', self.open_selected),
                                 ('Trennen / Auswerfen', 'Disconnect / Eject', self.disconnect),
                                 ('Aktualisieren', 'Refresh', self.refresh)]:
            button = QPushButton(self.t(de, en))
            button.clicked.connect(callback)
            row.addWidget(button)
        layout.addLayout(row)
        self.address = QLineEdit()
        self.address.setPlaceholderText(
            '192.0.2.10  /  nas/Share  /  smb://nas/Share  /  davs://server/pfad' if os.name == 'nt' else
            'smb://server/freigabe   •   sftp://server   •   davs://server/pfad')
        layout.addWidget(self.address)
        connect = QPushButton(self.t('Netzlaufwerk verbinden', 'Connect network location'))
        connect.clicked.connect(self.connect_network)
        layout.addWidget(connect)
        server_button = QPushButton(self.t('Server verbinden · SFTP, FTP, FTPS oder WebDAV …',
                                          'Connect to server · SFTP, FTP, FTPS or WebDAV …'))
        def server_login():
            self.main.online_locations()
            dialog = self.main.online_dialog
            if not dialog.pending:
                dialog.reset_login()
                dialog.name.clear()
                dialog.server_form.identifier = None
                dialog.server_form.existing_secret = False
                dialog.server_form.secret.clear()
                dialog.server_form.secret.setPlaceholderText('')
                dialog.provider.setCurrentIndex(dialog.provider.findData('sftp'))
                dialog.provider_changed()
        server_button.clicked.connect(server_login)
        layout.addWidget(server_button)
        if os.name == 'nt':
            from .windows_ext import LinuxVolumes
            from .windows_native_ext import NativeExtDialog, executable
            if executable().is_file():
                native = QPushButton(self.t('Linux-Laufwerke · ext2, ext3, ext4 (nativ) …',
                                            'Linux drives · ext2, ext3, ext4 (native) …'))
                native.setObjectName('nativeExt')
                def show_native():
                    if not hasattr(self.main, 'native_ext'):
                        self.main.native_ext = NativeExtDialog(self.main, self.t)
                    self.main.native_ext.show()
                    self.main.native_ext.raise_()
                native.clicked.connect(show_native)
                layout.addWidget(native)
            linux = QPushButton(self.t('Linux-Laufwerke · WSL …',
                                       'Linux drives · WSL …'))
            linux.setObjectName('linuxVolumes')
            def show_linux():
                dialog = LinuxVolumes(self)
                dialog.setAttribute(Qt.WA_DeleteOnClose)
                dialog.open()
            linux.clicked.connect(show_linux)
            layout.addWidget(linux)
        accounts = QPushButton(self.t('Cloud-Konto hinzufügen …', 'Add cloud account …'))
        accounts.clicked.connect(self.accounts)
        self.icloud_setup_button = None
        if os.name == 'nt':
            online = QGroupBox(self.t('Online-Konten', 'Online accounts'))
            online_layout = QVBoxLayout(online)
            online_layout.addWidget(accounts)
            onedrive_options = QHBoxLayout()
            for use_rclone, title, name in (
                (False, self.t('OneDrive online · Microsoft-Gerätecode', 'OneDrive online · Microsoft device code'), 'openOneDriveDevice'),
                (True, 'OneDrive (rclone)', 'openOneDriveRclone'),
            ):
                button = QPushButton(provider_icon('onedrive'), title)
                button.setObjectName(name)
                button.clicked.connect(lambda _checked=False, rclone=use_rclone: self.open_onedrive_setup(rclone))
                onedrive_options.addWidget(button)
            online_layout.addLayout(onedrive_options)
            self.icloud_setup_button = QPushButton(provider_icon('iclouddrive'), '')
            self.icloud_setup_button.setObjectName('openICloudSetup')
            self.icloud_setup_button.clicked.connect(self.open_icloud_setup)
            online_layout.addWidget(self.icloud_setup_button)
            layout.addWidget(online)
        else:
            layout.addWidget(accounts)
        note = QLabel(self.t('Cloud-Anmeldung erfolgt in den Linux-Online-Konten. Datei-Zugriff dort aktivieren.\n'
                            'Vorhandene GVFS- und rclone-Mounts erscheinen automatisch.\n'
                            'Weitere Cloud-Dienste und gespeicherte Server: über „Online-Orte“ verbinden.',
                            'Sign in through Linux Online Accounts and enable file access there.\n'
                            'Existing GVFS and rclone mounts appear automatically.\n'
                            'More cloud services and saved servers: connect through “Online locations”.'))
        note.setWordWrap(True)
        if os.name == 'nt':
            note.setText(self.t('Windows-Laufwerke und SMB/WebDAV-Freigaben. Cloud und Server über Online-Orte verbinden. Cloud-Dateilisten sind auch ohne WinFsp verfügbar.',
                                'Windows drives and SMB/WebDAV shares. Connect cloud and servers through Online locations. Cloud listings are available without WinFsp.'))
        layout.addWidget(note)
        self.status = QLabel()
        self.status.setWordWrap(True)
        layout.addWidget(self.status)
        self.progress = QProgressBar()
        self.progress.setRange(0, 0)
        self.progress.hide()
        layout.addWidget(self.progress)
        self.timer = QTimer(self)
        self.timer.timeout.connect(lambda: self.refresh(quiet=os.name == 'nt'))
        self.timer.start(5000)
        self.refresh()

    def t(self, de, en):
        return de if self.main.language == 'de' else en

    def work(self, callback, after=None, *, quiet=False):
        if self.pending:
            return
        from .ui import Task
        self.pending = True
        if not quiet:
            self.progress.show()
            self.status.setText(self.t('Bitte warten …', 'Please wait …'))
        task = Task(callback)
        def done(value, error):
            self.pending = False
            if not quiet:
                self.progress.hide()
                self.status.setText(str(error) if error else '')
            if not error and after:
                after(value)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def refresh(self, *, quiet=False):
        if self.icloud_setup_button is not None:
            configured = any(item['kind'] == 'iclouddrive' for item in self.main.online_profiles)
            action = (self.t('Weiteres Konto verbinden', 'Connect another account') if configured else
                      self.t('Momentan nicht verbunden · Verbinden', 'Not connected · Connect'))
            self.icloud_setup_button.setText('iCloud Drive online · ' + action)
        self.work(integrations.invoke, self.populate, quiet=quiet)

    def populate(self, locations):
        previous = self.selected()
        self.items.clear()
        for location in locations:
            suffix = location['path'] or self.t('nicht eingebunden', 'not mounted')
            kind = location['kind']
            label = kind
            if os.name == 'nt':
                if kind == 'Network':
                    label = self.t('Netzwerk · Verbunden', 'Network · Connected')
                elif kind == 'Drive':
                    label = self.t('Laufwerk', 'Drive')
            item = QListWidgetItem(f"{location['name']}   [{label}]\n{suffix}")
            if os.name == 'nt':
                item.setIcon(drive_icon(self.style(), kind))
            item.setData(Qt.UserRole, location)
            self.items.addItem(item)
            if previous and previous['id'] == location['id']:
                self.items.setCurrentItem(item)
        self.main.set_integration_locations(locations)
        self.main.update_places()

    def selected(self):
        item = self.items.currentItem()
        return item.data(Qt.UserRole) if item else None

    def open_selected(self):
        selected = self.selected()
        if not selected or self.pending:
            return
        if selected['mounted']:
            if selected['path']:
                self.main.connection_opened(Path(selected['path']))
            else:
                self.status.setText(self.t('Lokaler GVFS-Pfad fehlt. Bitte gvfs-fuse installieren und erneut anmelden.',
                                          'No local GVFS path. Install gvfs-fuse and sign in again.'))
        elif os.name == 'nt':
            pane = self.main.active
            generation = pane.generation

            def open_mounted(locations):
                if self.main.closing:
                    return
                self.populate(locations)
                mounted = next((location for location in locations
                                if location['mounted'] and location['path']
                                and selected['id'] in (location['id'], location.get('volume_id'))), None)
                if mounted is None:
                    self.status.setText(self.t('Kein Dateipfad verfügbar. Datenträger erneut auswählen.',
                                               'No file path available. Select the drive again.'))
                elif pane.generation == generation:
                    self.main.connection_opened(Path(mounted['path']), pane)

            self.work(lambda: integrations.invoke('mount', selected['id']), open_mounted)
        else:
            self.work(lambda: integrations.invoke('mount', selected['id']), self.populate)

    def connect_network(self):
        address = self.address.text().strip()
        scheme, separator, _ = address.partition('://')
        if os.name == 'nt' and separator and scheme.lower() in ('nfs', 'afp'):
            protocol = scheme.upper()
            self.status.setText(self.t(
                f'{protocol}-Freigabe mit einem passenden Windows-Client einbinden und dann unter „Orte“ öffnen.',
                f'Mount the {protocol} share with a compatible Windows client, then open it from Locations.'))
            return
        try:
            uri = integrations.validate_uri(address, allow_bare_smb=os.name == 'nt')
        except ValueError as error:
            self.status.setText(str(error))
            return
        scheme = urlsplit(uri).scheme
        if os.name == 'nt' and scheme in ('smb', 'dav', 'davs'):
            from .windows_native import network_path
            try:
                path = PureWindowsPath(network_path(uri))
            except ValueError as error:
                self.status.setText(str(error))
                return
            if scheme == 'smb':
                if not path.drive or len(path.drive.lstrip('\\').split('\\')) < 2:
                    self.work(lambda: os.startfile(str(path), 'explore'))
                    return
                share = PureWindowsPath(path.anchor)
                existing = next((row for row in self.main.integration_locations if row['kind'] == 'Network'
                                 and PureWindowsPath(row.get('remote', row['path'])) == share), None)
                if existing:
                    root = PureWindowsPath(existing['path'])
                    self.main.connection_opened(Path(root.joinpath(*path.parts[1:])))
                    return

            def connected(locations):
                self.populate(locations)
                self.main.connection_opened(Path(path))

            self.work(lambda: integrations.invoke('connect', uri), connected)
        else:
            self.work(lambda: integrations.invoke('connect', uri), self.populate)

    def disconnect(self):
        selected = self.selected()
        if not selected or self.pending:
            return
        if os.name == 'nt' and (selected.get('eject') or
                                (selected.get('kind') in ('Network', 'MTP') and selected.get('unmount'))):
            self.main.disconnect_windows_place(selected, self)
            return
        if self.main.busy:
            self.status.setText(self.t('Zuerst laufenden Dateivorgang abschließen.', 'Wait for the current file operation.'))
            return
        if not (selected['eject'] or selected['unmount']):
            return
        if QMessageBox.question(self, self.windowTitle(), self.t('Verbindung trennen: ', 'Disconnect: ') + selected['name']) != QMessageBox.Yes:
            return
        # Release directory watches before asking the desktop to unmount safely.
        if selected['path']:
            root = mount_namespace_path(selected['path'])
            for pane in self.main.panes:
                if mount_namespace_path(pane.directory).is_relative_to(root):
                    pane.navigate(Path.home())
        self.main.busy = True
        def action():
            return integrations.invoke('eject' if selected['eject'] else 'unmount', selected['id'])
        # Busy must be cleared for both success and failure.
        from .ui import Task
        task = Task(action)
        self.pending = True
        self.progress.show()
        def done(value, error):
            self.main.busy = False
            self.pending = False
            self.progress.hide()
            self.status.setText(str(error) if error else '')
            if not error:
                self.populate(value)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def open_icloud_setup(self):
        dialog = getattr(self.main, 'online_dialog', None)
        in_progress = dialog is not None and (dialog.pending or (dialog.isVisible() and dialog.state))
        self.main.online_locations(icloud_setup=True)
        if in_progress:
            return
        dialog = self.main.online_dialog
        dialog.reset_login()
        dialog.provider.setCurrentIndex(dialog.provider.findData('iclouddrive'))

    def open_onedrive_setup(self, use_rclone):
        self.main.online_locations()
        dialog = self.main.online_dialog
        if not (dialog.pending or dialog.state or dialog.login_ready):
            dialog.setup_onedrive(use_rclone=use_rclone)

    def accounts(self):
        if os.name == 'nt':
            self.main.online_locations(new_connection=True)
            return
        try:
            integrations.open_accounts()
        except OSError as error:
            self.status.setText(str(error))

    def closeEvent(self, event):
        if self.pending:
            event.ignore()
        else:
            self.timer.stop()
            super().closeEvent(event)

    def reject(self):
        if not self.pending:
            self.timer.stop()
            super().reject()
