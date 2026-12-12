from concurrent.futures import ThreadPoolExecutor
import configparser
from functools import partial
from pathlib import Path
import os
import subprocess
import threading
import time
from urllib.parse import urlsplit
from PySide6.QtCore import Qt, QEvent, QTimer
from PySide6.QtGui import QAction, QKeySequence
from PySide6.QtWidgets import (QDialog, QVBoxLayout, QHBoxLayout, QLabel, QListWidget,
                              QListWidgetItem, QPushButton, QLineEdit, QMessageBox, QProgressBar,
                              QComboBox, QMenu, QCheckBox, QFormLayout, QWidget, QScrollArea, QSizePolicy)
from . import cloud_listing, integrations, rclone_runtime
from .controls import ActionRow, size_desktop_dialog
from .cloud_config import CLOUD_KINDS, CloudSetupError, validate
from .cloud_trash import environment
from .filesystem import remote_location
from .location_preferences import location_identity, smb_location, smb_mount
from .online_ui import PROVIDERS, mount_path
from .places_ui import provider_icon


def check_cloud(config, profile, cancel):
    try:
        validate(config, profile['id'], expected_kind=profile['kind'])
    except CloudSetupError:
        return 'repair'
    except (OSError, configparser.Error, UnicodeError):
        # Config parser errors can contain credential text.
        return 'unavailable'
    binary = rclone_runtime.binary()
    if not binary or cancel.is_set():
        return 'unavailable'
    command = [binary, '--config', str(config), '--ask-password=false', 'lsjson',
               '--no-mimetype', '--no-modtime', '--contimeout', '4s', '--timeout', '6s',
               '--retries', '1', '--low-level-retries', '1', '--', profile['id'] + ':']
    try:
        cloud_listing.query(command, cancel, time.monotonic() + 8, environment=environment())
    except cloud_listing.CloudError as error:
        return 'repair' if error.authentication else 'unavailable'
    except (OSError, RuntimeError):
        return 'unavailable'
    return 'active'


class ConnectionsDialog(QDialog):
    def __init__(self, main):
        super().__init__(main)
        self.main = main
        self.pending = False
        self.cloud_states = {}
        self.check_cancel = None
        self.queued_smb_server = None
        self.rendered = None
        self.setWindowTitle(self.t('Verbindungen', 'Connections'))
        size_desktop_dialog(self, 780, 480)
        layout = QVBoxLayout(self)
        header = QHBoxLayout()
        header.addWidget(QLabel(self.t('USB, Laufwerke, Netzwerk und Cloud', 'USB, drives, network and cloud')), 1)
        new_connection = QPushButton(self.t('Neue Verbindung', 'New connection'))
        new_connection.setObjectName('addConnection')
        menu = QMenu(new_connection)
        for label, kind in PROVIDERS:
            menu.addAction(label, partial(self.start_new, kind))
        if os.name != 'nt':
            menu.addSeparator()
            menu.addAction(self.t('Linux-Online-Konten öffnen', 'Open Linux Online Accounts'), self.accounts)
        new_connection.setMenu(menu)
        header.addWidget(new_connection)
        layout.addLayout(header)
        self.search = QLineEdit()
        self.search.setPlaceholderText(self.t('Verbindungen filtern …', 'Filter connections …'))
        self.search.setAccessibleName(self.t('Verbindungen filtern', 'Filter connections'))
        layout.addWidget(self.search)
        self.items = QListWidget()
        self.items.setSpacing(5)
        layout.addWidget(self.items, 1)
        self.items.itemDoubleClicked.connect(lambda _: self.open_selected())
        self.search.textChanged.connect(self.filter_connections)
        self.search.installEventFilter(self)
        self.items.installEventFilter(self)
        row = ActionRow()
        self.open_button = QPushButton(self.t('Öffnen / Einbinden', 'Open / Mount'))
        self.open_button.clicked.connect(self.open_selected)
        self.repair_button = QPushButton(self.t('Erneut anmelden …', 'Sign in again …'))
        self.repair_button.clicked.connect(self.repair_selected)
        self.disconnect_button = QPushButton(self.t('Trennen / Auswerfen', 'Disconnect / Eject'))
        self.disconnect_button.clicked.connect(self.disconnect)
        self.edit_button = QPushButton(self.t('Ort bearbeiten …', 'Edit location …'))
        self.edit_button.clicked.connect(self.edit_selected)
        refresh_button = QPushButton(self.t('Aktualisieren', 'Refresh'))
        refresh_button.clicked.connect(self.refresh)
        for button in (self.open_button, self.repair_button, self.disconnect_button, self.edit_button, refresh_button):
            row.addWidget(button)
        self.items.currentItemChanged.connect(self.update_actions)
        layout.addLayout(row)
        self.server_scroll = QScrollArea()
        self.server_scroll.setWidgetResizable(True)
        self.server_scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.server_scroll.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Preferred)
        server_form = QWidget()
        server_form.setObjectName('scrollBody')
        server_layout = QVBoxLayout(server_form)
        server_layout.setContentsMargins(0, 0, 0, 0)
        self.server_scroll.setWidget(server_form)
        layout.addWidget(self.server_scroll)
        server_row = QHBoxLayout()
        self.protocol = QComboBox()
        self.protocol.setAccessibleName(self.t('Protokoll', 'Protocol'))
        self.protocol.addItem('SMB', 'smb')
        self.protocol.addItem('WebDAV (HTTPS)', 'davs')
        if os.name != 'nt':
            self.protocol.addItem('SFTP', 'sftp')
            self.protocol.addItem('FTP', 'ftp')
        server_row.addWidget(self.protocol)
        self.address = QLineEdit()
        self.address.setAccessibleName(self.t('Serveradresse', 'Server address'))
        self.address.setPlaceholderText(self.t('IP-Adresse, Domain oder vollständige URL',
                                               'IP address, domain or full URL'))
        self.address.returnPressed.connect(self.connect_network)
        server_row.addWidget(self.address, 1)
        self.shares = QComboBox()
        self.shares.setAccessibleName(self.t('SMB-Freigabe', 'SMB share'))
        self.shares.setSizeAdjustPolicy(QComboBox.AdjustToMinimumContentsLengthWithIcon)
        self.shares.setMinimumContentsLength(16)
        self.shares.hide()
        server_row.addWidget(self.shares)
        server_layout.addLayout(server_row)
        self.connect_button = QPushButton()
        self.connect_button.clicked.connect(self.connect_network)
        server_layout.addWidget(self.connect_button)
        self.remember = QCheckBox(self.t('SMB-Freigabe unter Orte speichern', 'Save the SMB share in Locations'))
        self.remember.setChecked(True)
        server_layout.addWidget(self.remember)
        self.webdav_login = QPushButton(self.t('WebDAV-Anmeldung in OpenCommander …', 'WebDAV sign-in in OpenCommander …'))
        self.webdav_login.clicked.connect(self.open_webdav_setup)
        server_layout.addWidget(self.webdav_login)
        self.smb_login = QCheckBox(self.t('Zugangsdaten in OpenCommander eingeben', 'Enter credentials in OpenCommander'))
        server_layout.addWidget(self.smb_login)
        self.smb_fields = QWidget()
        login_form = QFormLayout(self.smb_fields)
        login_form.setContentsMargins(0, 0, 0, 0)
        self.smb_user = QLineEdit()
        self.smb_domain = QLineEdit()
        self.smb_password = QLineEdit()
        self.smb_password.setEchoMode(QLineEdit.Password)
        self.smb_store_secret = QCheckBox(self.t('Passwort im Desktop-Schlüsselbund speichern',
                                                'Save password in the desktop keyring'))
        login_form.addRow(self.t('Benutzername', 'Username'), self.smb_user)
        login_form.addRow(self.t('Arbeitsgruppe oder Domäne (optional)', 'Workgroup or domain (optional)'), self.smb_domain)
        login_form.addRow(self.t('Passwort', 'Password'), self.smb_password)
        login_form.addRow(self.smb_store_secret)
        server_layout.addWidget(self.smb_fields)
        server_layout.addStretch()
        self.smb_endpoint = None
        self.smb_login.toggled.connect(self.network_form_changed)
        self.smb_user.textChanged.connect(self.smb_account_changed)
        self.smb_domain.textChanged.connect(self.smb_account_changed)
        self.smb_password.returnPressed.connect(self.connect_network)
        self.address.textChanged.connect(self.network_form_changed)
        self.protocol.currentIndexChanged.connect(self.network_form_changed)
        self.network_form_changed()
        self.status = QLabel()
        self.status.setWordWrap(True)
        self.status.setTextFormat(Qt.PlainText)
        layout.addWidget(self.status)
        for sequence, callback in [('Ctrl+F', self.search.setFocus), ('Ctrl+K', self.focus_server_address),
                                   ('Ctrl+R', self.refresh)]:
            action = QAction(self)
            action.setShortcut(QKeySequence(sequence))
            action.triggered.connect(callback)
            self.addAction(action)
        leave_search = QAction(self.search)
        leave_search.setShortcut(QKeySequence('Esc'))
        leave_search.setShortcutContext(Qt.WidgetShortcut)
        leave_search.triggered.connect(self.leave_search)
        self.search.addAction(leave_search)
        self.progress = QProgressBar()
        self.progress.setRange(0, 0)
        self.progress.hide()
        layout.addWidget(self.progress)
        self.timer = QTimer(self)
        self.timer.timeout.connect(self.refresh_devices)
        self.timer.start(5000)
        self.render()
        self.work(integrations.invoke, self.populate)

    def t(self, de, en):
        return de if self.main.language == 'de' else en

    def keyPressEvent(self, event):
        if event.key() in (Qt.Key_Return, Qt.Key_Enter) and self.focusWidget() in (self.address, self.smb_password):
            event.accept()
            return
        super().keyPressEvent(event)

    def eventFilter(self, watched, event):
        if event.type() == QEvent.KeyPress and event.key() in (Qt.Key_Return, Qt.Key_Enter):
            if watched is self.search:
                self.items.setFocus()
                return True
            if watched is self.items:
                self.open_selected()
                return True
        return super().eventFilter(watched, event)

    def focus_server_address(self):
        self.address.setFocus()
        self.address.selectAll()
        self.server_scroll.ensureWidgetVisible(self.address, 0, 4)

    def leave_search(self):
        self.search.clear()
        self.items.setFocus()

    def filter_connections(self):
        terms = self.search.text().casefold().split()
        first = None
        for index in range(self.items.count()):
            item = self.items.item(index)
            value = item.text().casefold()
            item.setHidden(not all(term in value for term in terms))
            if first is None and not item.isHidden():
                first = item
        if self.selected() is None:
            self.items.setCurrentItem(first)
        self.update_actions()

    def work(self, callback, after=None, *, quiet=False):
        if self.pending:
            return
        from .ui import Task
        self.pending = True
        if not quiet:
            self.progress.show()
            self.status.setText(self.t('Bitte warten …', 'Please wait …'))
        task = Task(callback)
        self.main.tasks.add(task)
        def done(value, error):
            self.main.tasks.discard(task)
            self.pending = False
            self.progress.hide()
            if not quiet:
                if isinstance(error, subprocess.TimeoutExpired):
                    self.status.setText(self.t('Zeitüberschreitung beim Verbindungsdienst. Bitte erneut versuchen.',
                                               'The connection service timed out. Please try again.'))
                else:
                    self.status.setText(str(error) if error else '')
            if not error and after:
                after(value)
            self.open_queued_smb_server()
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.pool.start(task)

    def refresh(self):
        self.refresh_devices(quiet=False)
        if self.check_cancel is None:
            self.check_saved_clouds()

    def refresh_devices(self, quiet=True):
        if self.main.disconnecting_device:
            return
        revision = self.main.integration_revision
        def apply(locations):
            if revision == self.main.integration_revision:
                self.populate(locations)
        self.work(integrations.invoke, apply, quiet=quiet)

    def populate(self, locations):
        if self.main.integration_locations != locations:
            self.main.integration_locations = locations
            self.main.update_places()
        self.render()

    def check_saved_clouds(self):
        self.stop_checks()
        profiles = [dict(profile) for profile in self.main.online_profiles if profile.get('kind') in CLOUD_KINDS]
        self.cloud_states = {profile['id']: 'checking' for profile in profiles}
        self.render()
        if not profiles:
            return
        from .ui import Task
        cancel = threading.Event()
        self.check_cancel = cancel
        config = Path(self.main.state_dir) / 'online' / 'rclone.conf'

        def check(profile):
            if cancel.is_set():
                return 'unavailable'
            return check_cloud(config, profile, cancel)

        def scan():
            with ThreadPoolExecutor(max_workers=3) as pool:
                return {profile['id']: state for profile, state in zip(profiles, pool.map(check, profiles))}

        def done(value, error):
            if self.check_cancel is cancel:
                self.check_cancel = None
                self.cloud_states = value if not error else dict.fromkeys(self.cloud_states, 'unavailable')
                self.render()

        task = Task(scan)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def stop_checks(self):
        if self.check_cancel is not None:
            self.check_cancel.set()
            self.check_cancel = None

    def render(self):
        from .external_cloud import root_for
        names = {kind: label for label, kind in PROVIDERS}
        native_paths = {row.get('path') for row in self.main.integration_locations}
        saved_roots = set()
        managed = []
        for profile in self.main.online_profiles + self.main.external_cloud_profiles:
            root = root_for(self.main, profile)
            external = bool(profile.get('external'))
            if external and str(root) in native_paths:
                continue  # Keep the desktop's mount/unmount actions.
            saved_roots.add(str(root))
            mounted = external or remote_location(root)
            kind = profile.get('kind', '')
            managed.append(dict(id=profile['id'], name=profile['name'], kind=names.get(kind, kind),
                                path=str(root) if mounted else '', mounted=mounted,
                                profile=dict(profile), external=external, eject=False,
                                unmount=mounted and not external))
        for saved in self.main.saved_smb_locations():
            uri = saved['path']
            mount = smb_mount(saved, self.main.integration_locations, root_only=True)
            matched = mount or smb_mount(saved, self.main.integration_locations)
            state = ('mounted' if matched else 'unavailable' if location_identity(uri) in self.main.failed_network_locations
                     else 'disconnected')
            if mount:
                saved_roots.add(mount['path'])
            managed.append(dict(name=saved['name'], id=uri, kind='SMB', path=mount['path'] if mount else '',
                                mounted=bool(matched), eject=False, unmount=bool(mount and mount['unmount']),
                                smb_uri=uri, mount_id=mount['id'] if mount else None, state=state))
        locations = [row for row in self.main.integration_locations if row.get('path') not in saved_roots]
        locations = managed + locations
        rendered = (locations, self.cloud_states.copy())
        if self.rendered == rendered:
            return
        self.rendered = rendered
        states = {'checking': ('Wird geprüft …', 'Checking …'), 'active': ('Aktiv', 'Active'),
                  'repair': ('Anmeldung erforderlich', 'Sign-in required'),
                  'unavailable': ('Nicht erreichbar', 'Unavailable'),
                  'mounted': ('Eingebunden', 'Mounted'), 'disconnected': ('Getrennt', 'Disconnected')}
        previous = self.selected()
        self.items.clear()
        for location in locations:
            state = self.cloud_states.get(location['id']) if location.get('profile') and not location.get('external') else None
            state = state or location.get('state') or ('mounted' if location['mounted'] and location['path'] else
                              'unavailable' if location['mounted'] else 'disconnected')
            suffix = self.t(*states[state])
            if mount_message := integrations.ntfs_mount_message(location, self.main.language):
                suffix += ' · ' + mount_message
            detail = location.get('smb_uri') or location['path']
            if detail:
                suffix += ' · ' + detail
            name = location['name']
            kind = location['kind']
            title = f'{name}   [{kind}]' if kind and name.casefold() != kind.casefold() else name
            profile = location.get('profile') or {}
            item = QListWidgetItem(provider_icon(profile.get('kind')), title + '\n' + suffix)
            item.setToolTip(item.text())
            item.setData(Qt.UserRole, location)
            self.items.addItem(item)
            if previous and previous['id'] == location['id']:
                self.items.setCurrentItem(item)
        self.filter_connections()

    def selected(self):
        item = self.items.currentItem()
        return item.data(Qt.UserRole) if item and not item.isHidden() else None

    def update_actions(self):
        selected = self.selected() or {}
        self.open_button.setEnabled(bool(selected))
        self.repair_button.setEnabled(bool(selected.get('profile')) and not selected.get('external'))
        self.disconnect_button.setEnabled(bool(selected.get('eject') or selected.get('unmount')))
        smb = self.selected_smb_uri(selected)
        self.edit_button.setEnabled(bool(smb))
        self.edit_button.setText(self.t('Ort speichern …', 'Save location …') if smb and not selected.get('smb_uri')
                                 else self.t('Ort bearbeiten …', 'Edit location …'))

    @staticmethod
    def selected_smb_uri(selected):
        identifier = selected.get('id', '')
        if selected.get('smb_uri'):
            return selected['smb_uri']
        if identifier.lower().startswith('smb://') and selected.get('mounted'):
            return smb_location(identifier)
        return None

    def edit_selected(self):
        selected = self.selected() or {}
        if uri := self.selected_smb_uri(selected):
            if not selected.get('smb_uri'):
                self.main.remember_smb(uri)
            self.main.location_settings(uri)

    def start_new(self, kind):
        if self.main.closing:
            return
        self.main.online_locations()
        dialog = self.main.online_dialog
        if not dialog.pending:
            dialog.start_new(kind)
            if kind in CLOUD_KINDS:
                dialog.name.clear()
                dialog.next()

    def selected_setup(self, selected):
        if self.main.closing:
            return None
        self.main.online_locations()
        dialog = self.main.online_dialog
        if dialog.pending:
            return None
        dialog.reload(select_id=selected['id'])
        if (dialog.saved.currentData() or {}).get('id') == selected['id']:
            return dialog
        return None

    def repair_selected(self):
        selected = self.selected()
        if not selected or not selected.get('profile') or selected.get('external') or self.pending:
            return
        dialog = self.selected_setup(selected)
        if dialog:
            dialog.edit_saved()
            dialog.reconnect_saved()

    def open_selected(self):
        selected = self.selected()
        if not selected or self.pending:
            return
        if uri := selected.get('smb_uri'):
            if integrations.is_smb_server(uri):
                self.main.open_saved_smb(uri)
            else:
                self.connect_location(uri)
        elif selected.get('profile') and not selected.get('external'):
            self.main.open_online_profile(selected['profile'])
        else:
            if selected['mounted'] and not selected['path'] and selected.get('kind') != 'Apple mobile device':
                self.status.setText(self.t('Lokaler GVFS-Pfad fehlt. Bitte gvfs-fuse installieren und erneut anmelden.',
                                          'No local GVFS path. Install gvfs-fuse and sign in again.'))
                return

            def done(message):
                self.pending = False
                self.progress.hide()
                self.status.setText(message)
                self.render()
                self.open_queued_smb_server()

            if self.main.open_device(selected, done):
                self.pending = True
                self.progress.show()
                self.status.setText(self.t('Wird eingebunden …', 'Mounting …'))

    def network_form_changed(self):
        self.shares.clear()
        self.shares.hide()
        try:
            uri = integrations.network_address(self.address.text(), self.protocol.currentData())
        except ValueError:
            uri = ''
        address = urlsplit(uri)
        self.webdav_login.setVisible(os.name != 'nt' and address.scheme in ('dav', 'davs'))
        smb = os.name != 'nt' and address.scheme == 'smb'
        endpoint = (address.hostname, address.port or 445) if smb else None
        if endpoint != self.smb_endpoint or not self.smb_login.isChecked():
            self.smb_password.clear()
            self.smb_store_secret.setChecked(False)
        self.smb_endpoint = endpoint
        self.smb_login.setVisible(smb)
        self.smb_fields.setVisible(smb and self.smb_login.isChecked())
        browse = os.name != 'nt' and uri and integrations.is_smb_server(uri)
        self.remember.setVisible(os.name != 'nt' and bool(uri and smb_location(uri)))
        self.connect_button.setText(self.t('Freigaben durchsuchen', 'Browse shares') if browse else
                                    self.t('Netzlaufwerk verbinden', 'Connect network location'))

    def smb_account_changed(self):
        self.smb_password.clear()
        self.smb_store_secret.setChecked(False)
        self.network_form_changed()

    def open_webdav_setup(self):
        if self.pending or self.main.closing:
            return
        self.main.online_locations()
        dialog = self.main.online_dialog
        if not dialog.pending:
            dialog.start_new('webdav')
            dialog.server_form.host.setText(self.address.text().strip())
            dialog.activateWindow()
            dialog.server_form.user.setFocus()

    def network_request(self):
        return (self.protocol.currentData(), self.address.text(), self.smb_login.isChecked(),
                self.smb_user.text().strip(), self.smb_domain.text().strip())

    def request_smb_server(self, uri):
        self.protocol.setCurrentIndex(self.protocol.findData('smb'))
        self.address.setText(uri)
        self.network_form_changed()
        self.queued_smb_server = uri
        self.open_queued_smb_server()

    def open_queued_smb_server(self):
        if self.queued_smb_server and not self.pending:
            uri, self.queued_smb_server = self.queued_smb_server, None
            if self.isVisible() and self.protocol.currentData() == 'smb' and self.address.text() == uri:
                self.connect_network()

    def connect_network(self):
        if self.pending:
            return
        try:
            uri = integrations.network_address(self.address.text(), self.protocol.currentData())
        except ValueError as error:
            self.status.setText(str(error))
            return
        if os.name != 'nt':
            share = self.shares.currentData()
            credentials = None
            if self.smb_fields.isVisible():
                user, domain = self.smb_user.text().strip(), self.smb_domain.text().strip()
                try:
                    integrations.smb_login_uri(share or uri, user, domain)
                except ValueError as error:
                    self.status.setText(str(error))
                    return
                password = self.smb_password.text()
                if not password:
                    self.status.setText(self.t('Gib das SMB-Passwort ein.', 'Enter the SMB password.'))
                    self.smb_password.setFocus()
                    return
                credentials = dict(username=user, domain=domain, password=password,
                                   remember=self.smb_store_secret.isChecked())
            if integrations.is_smb_server(uri) and not share:
                request = self.network_request()
                self.work(lambda: integrations.invoke('browse-shares', uri) if credentials is None else
                          integrations.invoke('browse-shares', uri, credentials=credentials),
                          lambda rows: self.show_shares(uri, request, rows))
                return
            self.connect_location(share or uri, remember=self.remember.isVisible() and self.remember.isChecked(),
                                  credentials=credentials)
        else:
            self.work(lambda: integrations.invoke('connect', uri), self.populate)

    def show_shares(self, server, request, names):
        if self.network_request() != request:
            return
        for name in names:
            try:
                uri = integrations.smb_share_address(server, name)
            except ValueError:
                continue
            self.shares.addItem(name, uri)
        if self.shares.count():
            self.shares.show()
            self.connect_button.setText(self.t('Freigabe verbinden', 'Connect share'))
            self.status.setText(self.t('Freigabe auswählen und verbinden.', 'Select a share to connect.'))
            self.shares.setFocus()
        else:
            self.status.setText(self.t('Keine Freigabe gefunden. Du kannst die Freigabe zusätzlich zur Serveradresse eingeben.',
                                       'No shares found. Enter the share name with the server address if you know it.'))

    def connect_location(self, uri, *, remember=False, credentials=None):
        def done(message):
            self.pending = False
            self.progress.hide()
            self.status.setText(message)
            self.open_queued_smb_server()
        if self.main.open_gvfs_location(uri, remember=remember, finished=done, credentials=credentials):
            self.pending = True
            self.progress.show()
            self.status.setText(self.t('Bitte warten …', 'Please wait …'))
        else:
            self.status.setText(self.t('Eine Verbindung wird bereits aufgebaut.',
                                       'Another connection is already being opened.'))

    def disconnect(self):
        selected = self.selected()
        if not selected or self.pending:
            return
        if not (selected['eject'] or selected['unmount']):
            return
        if selected.get('profile'):
            if self.main.busy:
                self.status.setText(self.t('Zuerst laufenden Dateivorgang abschließen.', 'Wait for the current file operation.'))
                return
            if QMessageBox.question(self, self.windowTitle(), self.t('Verbindung trennen: ', 'Disconnect: ') + selected['name']) != QMessageBox.Yes:
                return
            dialog = self.selected_setup(selected)
            if dialog:
                dialog.disconnect_saved()
            return
        def done(message):
            self.pending = False
            self.progress.hide()
            self.status.setText(message)
            self.open_queued_smb_server()
        if self.main.disconnect_device(selected, parent=self, finished=done):
            self.pending = True
            self.progress.show()
            self.status.setText(self.t('Verbindung wird getrennt …', 'Disconnecting …'))

    def accounts(self):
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

    def hideEvent(self, event):
        self.smb_password.clear()
        self.stop_checks()
        self.queued_smb_server = None
        self.timer.stop()
        super().hideEvent(event)
