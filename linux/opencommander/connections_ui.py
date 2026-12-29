from concurrent.futures import ThreadPoolExecutor, as_completed
import configparser
from functools import partial
from pathlib import Path
import os
import subprocess
import threading
import time
from urllib.parse import unquote, urlsplit
from PySide6.QtCore import Qt, QEvent, QSize, QTimer
from PySide6.QtGui import QAction, QKeySequence
from PySide6.QtWidgets import (QDialog, QVBoxLayout, QHBoxLayout, QLabel, QListWidget,
                              QListWidgetItem, QPushButton, QLineEdit, QProgressBar,
                              QComboBox, QMenu, QCheckBox, QFileDialog, QMessageBox, QFormLayout, QWidget,
                              QScrollArea, QSizePolicy, QStyle,
                              QStyledItemDelegate)
from . import cloud_listing, integrations, rclone_runtime, server_connections
from .controls import ActionRow, size_desktop_dialog
from .cloud_config import CLOUD_KINDS, CloudSetupError, validate
from .cloud_trash import configuration_digest, environment, relative_path
from .filesystem import remote_location
from .location_preferences import location_identity, smb_location, smb_mount
from .online_ui import PROVIDERS, mount_path, retry_access, supports_renewal
from .operations import SafetyError
from .places_ui import local_provider_kind, provider_icon


GROUP_ROLE = Qt.UserRole + 1
GROUPS = ('setup', 'online', 'synced', 'devices', 'volumes', 'unmounted', 'servers')


def connection_group(location):
    profile = location.get('profile') or {}
    identifier = location['id'].lower()
    kind = location['kind'].casefold()
    if location.get('setup_kind'):
        return 'setup'
    if profile:
        return 'online' if profile['kind'] in CLOUD_KINDS else 'servers'
    if (kind in ('apple mobile device', 'mtp') or identifier.startswith(('afc:', 'mtp:', 'iphone:', 'gphoto2:'))):
        return 'devices'
    if (location.get('smb_uri') or identifier.startswith(('smb:', 'sftp:', 'ftp:', 'ftps:', 'dav:', 'davs:', 'nfs:', 'afp:'))
            or kind == 'smb'):
        return 'servers'
    if (location.get('sync_provider') or identifier.startswith(('google-drive:', 'onedrive:', 'dropbox:', 'icloud:', 'pcloud:'))
            or kind in ('cloud', 'network / cloud')):
        return 'synced'
    return 'volumes' if location['mounted'] else 'unmounted'


def check_cloud(config, profile, cancel, main=None):
    # Even read-only metadata requests may rotate credentials. Serialise
    # with the account's properties and token renewal, never other accounts.
    if main is None:
        return _check_cloud_metadata(config, profile, cancel)
    lock = main.__dict__.setdefault('cloud_renewal_locks', {}).setdefault(profile['id'], threading.Lock())
    deadline = time.monotonic() + 8
    while not lock.acquire(timeout=.05):
        if cancel.is_set() or time.monotonic() >= deadline:
            return 'unavailable'
    try:
        cache = getattr(main, 'cloud_listings', None)
        scope = str(config), profile['id']
        observed = cache.current_binding(scope) if cache is not None else None
        result = _check_cloud_metadata(config, profile, cancel)
        if result == 'repair' and observed is not None and not cancel.is_set():
            cache.reject_binding(scope, observed)
        return result
    finally:
        lock.release()


def _check_cloud_metadata(config, profile, cancel):
    try:
        validate(config, profile['id'], expected_kind=profile['kind'])
        root = profile.get('remote_directory', '').strip('/')
        remote = profile['id'] + ':' + (relative_path(root) if root else '')
    except (CloudSetupError, SafetyError):
        return 'repair'
    except (OSError, configparser.Error, UnicodeError):
        # Config parser errors can contain credential text.
        return 'unavailable'
    binary = rclone_runtime.binary()
    if not binary or cancel.is_set():
        return 'unavailable'
    # A root stat can be synthetic. Probe account metadata at the root
    # and only the selected directory itself for a configured subfolder.
    if not root and profile['kind'] == 'iclouddrive':
        from . import icloud_batch_rename as icloud
        from .cloud_trash import configuration_section
        try:
            section = configuration_section(config, remote, 'iclouddrive')
            icloud.validate_account(icloud.cookies(section.get('cookies')))
        except icloud.SessionRejected:
            return 'unavailable' if cancel.is_set() else 'repair'
        except (SafetyError, OSError):
            return 'unavailable'
        return 'unavailable' if cancel.is_set() else 'active'
    probe = ['lsjson', '--stat', '--no-mimetype', '--no-modtime'] if root else ['about', '--json']
    command = [binary, '--config', str(config), '--ask-password=false', *probe,
               '--contimeout', '4s', '--timeout', '6s',
               '--retries', '1', '--low-level-retries', '1', '--', remote]
    env = environment()
    options = {}
    if supports_renewal(profile):
        account = profile['id'] + ':'
        try:
            digest = configuration_digest(config, account, profile['kind'])
        except SafetyError:
            return 'unavailable'

        def recover_access(cancel, deadline, rejection):
            return retry_access(config, profile, account, digest, command, cancel, deadline, env,
                                rejection, single_item=True)

        options['recover_access'] = recover_access
    try:
        row = cloud_listing.query(command, cancel, time.monotonic() + 8, environment=env,
                                  kind=profile['kind'], single_item=True, **options)
        if root and row.get('IsDir') is not True:
            return 'unavailable'
    except cloud_listing.CloudError as error:
        return 'repair' if error.authentication else 'unavailable'
    except (OSError, RuntimeError):
        return 'unavailable'
    return 'active'


class ConnectionRows(QStyledItemDelegate):
    def initStyleOption(self, option, index):
        super().initStyleOption(option, index)
        if index.data(Qt.UserRole) is None:
            # A section is skipped by keyboard navigation and stays readable.
            option.state |= QStyle.State_Enabled


class ConnectionsDialog(QDialog):
    def __init__(self, main):
        super().__init__(main)
        self.main = main
        self.pending = False
        self.cloud_states = {}
        self.check_cancel = None
        self.queued_smb_server = None
        self.rendered = None
        size_desktop_dialog(self, 660, 580)
        layout = QVBoxLayout(self)
        header = ActionRow()
        self.new_connection = QPushButton()
        self.new_connection.setObjectName('addConnection')
        menu = QMenu(self.new_connection)
        for label, kind in PROVIDERS:
            menu.addAction(label, partial(self.start_new, kind))
        menu.addSeparator()
        self.server_action = menu.addAction('', self.focus_server_address)
        self.accounts_action = None
        if os.name != 'nt':
            menu.addSeparator()
            self.accounts_action = menu.addAction('', self.accounts)
        self.new_connection.setMenu(menu)
        header.addWidget(self.new_connection)
        self.refresh_button = QPushButton()
        self.refresh_button.clicked.connect(self.refresh)
        header.addWidget(self.refresh_button)
        self.done_button = QPushButton()
        self.done_button.clicked.connect(self.close)
        header.addWidget(self.done_button)
        layout.addLayout(header)
        self.provider_filter = None
        self.search = QLineEdit()
        layout.addWidget(self.search)
        self.items = QListWidget()
        self.items.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.items.setIconSize(QSize(22, 22))
        self.items.setItemDelegate(ConnectionRows(self.items))
        self.items.setSpacing(5)
        layout.addWidget(self.items, 1)
        self.items.itemDoubleClicked.connect(lambda _: self.open_selected())
        self.search.textChanged.connect(self.filter_connections)
        self.search.installEventFilter(self)
        self.items.installEventFilter(self)
        self.connection_actions = QWidget()
        row = ActionRow()
        self.connection_actions.setLayout(row)
        self.open_button = QPushButton()
        self.open_button.clicked.connect(self.open_selected)
        self.repair_button = QPushButton()
        self.repair_button.clicked.connect(self.repair_selected)
        self.disconnect_button = QPushButton()
        self.disconnect_button.clicked.connect(self.disconnect)
        self.edit_button = QPushButton(self.t('Ort bearbeiten …', 'Edit location …'))
        self.edit_button.clicked.connect(self.edit_selected)
        self.remove_button = QPushButton()
        self.remove_button.clicked.connect(self.remove_selected)
        self.remove_button.hide()
        for button in (self.open_button, self.repair_button, self.disconnect_button, self.edit_button, self.remove_button):
            row.addWidget(button)
        self.items.currentItemChanged.connect(self.update_actions)
        layout.addWidget(self.connection_actions)
        self.server_toggle = QPushButton()
        self.server_toggle.setCheckable(True)
        layout.addWidget(self.server_toggle, alignment=Qt.AlignLeft)
        self.server_scroll = QScrollArea()
        self.server_scroll.setWidgetResizable(True)
        self.server_scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.server_scroll.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Preferred)
        server_form = QWidget()
        server_form.setObjectName('scrollBody')
        server_layout = QVBoxLayout(server_form)
        server_layout.setContentsMargins(0, 0, 0, 0)
        self.server_scroll.setWidget(server_form)
        layout.addWidget(self.server_scroll, 1)
        server_row = QHBoxLayout()
        self.protocol = QComboBox()
        self.protocol.addItem('SMB', 'smb')
        self.protocol.addItem('WebDAV (HTTPS)', 'davs')
        if os.name != 'nt':
            self.protocol.addItem('SFTP', 'sftp')
            self.protocol.addItem('SCP', 'scp')
            self.protocol.addItem('FTP', 'ftp')
            self.protocol.addItem('FTPS (TLS)', 'ftps')
            self.protocol.addItem('NFS', 'nfs')
            self.protocol.addItem('AFP', 'afp')
        server_row.addWidget(self.protocol)
        self.address = QLineEdit()
        self.address.setLayoutDirection(Qt.LeftToRight)
        self.address.returnPressed.connect(self.connect_network)
        server_row.addWidget(self.address, 1)
        self.shares = QComboBox()
        self.shares.setAccessibleName(self.t('SMB-Freigabe', 'SMB share'))
        self.shares.setSizeAdjustPolicy(QComboBox.AdjustToMinimumContentsLengthWithIcon)
        self.shares.setMinimumContentsLength(16)
        self.shares.hide()
        server_row.addWidget(self.shares)
        server_layout.addLayout(server_row)
        self.server_actions = QWidget()
        server_actions = ActionRow(align_right=True)
        self.server_actions.setLayout(server_actions)
        self.system_webdav = QPushButton()
        self.system_webdav.clicked.connect(lambda: self.connect_network(system_webdav=True))
        server_actions.addWidget(self.system_webdav)
        self.connect_button = QPushButton()
        self.connect_button.clicked.connect(self.connect_network)
        server_actions.addWidget(self.connect_button)
        self.scp_upload_button = QPushButton()
        self.scp_upload_button.clicked.connect(lambda: self.transfer_scp(upload=True))
        server_actions.addWidget(self.scp_upload_button)
        layout.addWidget(self.server_actions)
        self.server_actions.hide()
        self.remember = QCheckBox(self.t('SMB-Freigabe unter Orte speichern', 'Save the SMB share in Locations'))
        self.remember.setChecked(True)
        server_layout.addWidget(self.remember)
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
        login_form.addRow(QLabel(), self.smb_user)
        login_form.addRow(self.t('Arbeitsgruppe oder Domäne (optional)', 'Workgroup or domain (optional)'), self.smb_domain)
        login_form.addRow(QLabel(), self.smb_password)
        self.smb_store_secret.setChecked(os.name != 'nt')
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
        self.server_scroll.hide()
        self.server_toggle.toggled.connect(self.set_server_form_visible)
        self.status = QLabel()
        self.status.setWordWrap(True)
        self.status.setTextFormat(Qt.PlainText)
        layout.addWidget(self.status)
        for sequence, callback in [('Ctrl+F', self.focus_search), ('Ctrl+K', self.focus_server_address),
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
        self.retranslate()
        self.work(integrations.invoke, self.populate)

    def t(self, de, en):
        return de if self.main.language == 'de' else en

    def retranslate(self):
        tr = self.main.tr_key
        self.setLayoutDirection(self.main.layoutDirection())
        self.setWindowTitle(tr('connection_title'))
        if self.accounts_action is not None:
            self.accounts_action.setText(tr('connection_linux_accounts'))
        for control, key in ((self.new_connection, 'connection_add'), (self.refresh_button, 'refresh'),
                             (self.done_button, 'settings_close'), (self.server_action, 'connection_server'),
                             (self.repair_button, 'connection_repair'), (self.disconnect_button, 'connection_eject'),
                             (self.system_webdav, 'connection_system_webdav'),
                             (self.scp_upload_button, 'connection_upload_files')):
            control.setText(tr(key))
        self.update_server_toggle()
        self.search.setPlaceholderText(tr('connection_filter') + ' …')
        self.search.setAccessibleName(tr('connection_filter'))
        self.items.setAccessibleName(tr('connection_title'))
        self.address.setAccessibleName(tr('connection_address'))
        self.protocol.setAccessibleName(tr('connection_protocol'))
        for field, key in ((self.smb_user, 'connection_user'), (self.smb_password, 'connection_password')):
            self.smb_fields.layout().labelForField(field).setText(tr(key))
        self.update_connect_button(self.current_server_uri())
        self.render()

    def keyPressEvent(self, event):
        if (event.key() == Qt.Key_Escape and self.server_toggle.isChecked() and self.focusWidget() and
                self.server_scroll.isAncestorOf(self.focusWidget())):
            self.server_toggle.setChecked(False)
            self.server_toggle.setFocus()
            event.accept()
            return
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
        self.server_toggle.setChecked(True)
        self.address.setFocus()
        self.address.selectAll()
        self.server_scroll.ensureWidgetVisible(self.address, 0, 4)

    def set_server_form_visible(self, visible):
        for widget in (self.search, self.items, self.connection_actions):
            widget.setVisible(not visible)
        self.server_scroll.setVisible(visible)
        self.server_actions.setVisible(visible)
        self.update_server_toggle()
        if visible:
            self.address.setFocus()
        else:
            self.smb_password.clear()

    def update_server_toggle(self):
        self.server_toggle.setText(self.main.tr_key('connection_back' if self.server_toggle.isChecked() else 'connection_server'))

    def focus_search(self):
        self.server_toggle.setChecked(False)
        self.search.setFocus()

    def focus_cloud_provider(self, kind):
        self.focus_search()
        label = next((name for name, provider in PROVIDERS if provider == kind), '')
        self.search.setText(label)
        # Names are user-editable. A matching name alone cannot identify the provider.
        self.provider_filter = kind if label else None
        self.filter_connections()
        self.search.selectAll()

    def leave_search(self):
        self.search.clear()
        self.items.setFocus()

    def group_title(self, group):
        return self.main.tr_key('connection_add' if group == 'setup' else 'connection_group_' + group)

    def filter_connections(self, query=None):
        if query is not None:
            self.provider_filter = None
        terms = self.search.text().casefold().split()
        first = None
        sections, matching_groups = [], set()
        for index in range(self.items.count()):
            item = self.items.item(index)
            group = item.data(GROUP_ROLE)
            if item.data(Qt.UserRole) is None:
                sections.append(item)
                continue
            value = (item.text() + ' ' + self.group_title(group)).casefold()
            if self.provider_filter:
                row = item.data(Qt.UserRole)
                provider = row.get('setup_kind') or (row.get('profile') or {}).get('kind')
                item.setHidden(provider != self.provider_filter)
            else:
                item.setHidden(not all(term in value for term in terms))
            if not item.isHidden():
                matching_groups.add(group)
                if first is None:
                    first = item
        for section in sections:
            section.setHidden(section.data(GROUP_ROLE) not in matching_groups)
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
        # A manual retry supersedes any probe started before connectivity returned.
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
        # A background scan started before this result may still be running.
        self.main.integration_revision += 1
        if self.main.integration_locations != locations:
            self.main.accept_device_locations(locations)
            self.main.update_places()
        self.render()

    def check_saved_clouds(self, *, retry_id=None):
        self.stop_checks()
        profiles = [dict(profile) for profile in self.main.online_profiles if profile.get('kind') in CLOUD_KINDS
                    and (retry_id is None or profile['id'] == retry_id)]
        if retry_id is None:
            self.cloud_states = {}
        self.cloud_states.update({profile['id']: 'checking' for profile in profiles})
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
            try:
                source = config
                if profile.get('cloud_keyring'):
                    from .cloud_vault import restore
                    source = restore(self.main.state_dir, profile)
                return check_cloud(source, profile, cancel, self.main)
            except (OSError, RuntimeError, ValueError, configparser.Error):
                # A local read failure does not revoke this or any other login.
                return 'unavailable'

        def scan():
            with ThreadPoolExecutor(max_workers=3) as pool:
                jobs = {pool.submit(check, profile): profile for profile in profiles}
                for job in as_completed(jobs):
                    if cancel.is_set():
                        break
                    task.signals.metrics.emit((jobs[job], job.result()))

        def received(result):
            profile, state = result
            if self.check_cancel is cancel and profile in self.main.online_profiles:
                self.cloud_states[profile['id']] = state
                self.render()

        def done(_value, _error):
            if self.check_cancel is cancel:
                self.check_cancel = None
                for profile in profiles:
                    if self.cloud_states.get(profile['id']) == 'checking':
                        self.cloud_states[profile['id']] = 'unavailable'
                self.render()
                self.update_actions()

        task = Task(scan)
        task.signals.metrics.connect(received, Qt.QueuedConnection)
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
        saved_kinds = {profile['kind'] for profile in self.main.online_profiles}
        locations = [dict(id='setup:' + kind, name=names[kind], kind=names[kind], path='', mounted=False,
                          eject=False, unmount=False, setup_kind=kind, state='setup')
                     for kind in names if kind in CLOUD_KINDS and kind not in saved_kinds] + locations
        tr = self.main.tr_key
        listed_paths = native_paths | saved_roots
        places = getattr(self.main, 'local_cloud_places', ())
        for path in places:
            if str(path) not in listed_paths:
                locations.append(dict(id=path.as_uri(), name=path.name, kind=tr('connection_cloud_folder'),
                                      path=str(path), mounted=True, unmount=False, eject=False, state='local',
                                      sync_provider=local_provider_kind(path, places) or 'cloud'))
                listed_paths.add(str(path))
        rendered = (locations, self.cloud_states.copy(), self.main.language)
        if self.rendered == rendered:
            return
        self.rendered = rendered
        states = {'checking': tr('connection_checking'), 'active': tr('connection_active'),
                  'repair': tr('connection_needs_login'), 'unavailable': tr('connection_unavailable'),
                  'local': tr('connection_available_locally'),
                  'setup': f'{tr("connection_setup")} · {tr("connection_connect")}',
                  'mounted': tr('connection_mounted'), 'disconnected': tr('connection_offline')}
        previous = self.selected()
        self.items.clear()
        grouped = {group: [] for group in GROUPS}
        for location in locations:
            grouped[connection_group(location)].append(location)
        for group, rows in grouped.items():
            if not rows:
                continue
            section = QListWidgetItem(self.group_title(group))
            section.setFlags(Qt.NoItemFlags)
            section.setSizeHint(QSize(1, 23))
            font = section.font()
            font.setBold(True)
            section.setFont(font)
            section.setData(GROUP_ROLE, group)
            self.items.addItem(section)
            for location in rows:
                state = self.cloud_states.get(location['id']) if location.get('profile') and not location.get('external') else None
                state = state or location.get('state') or ('mounted' if location['mounted'] and location['path'] else
                                  'unavailable' if location['mounted'] else 'disconnected')
                suffix = states[state]
                if mount_message := integrations.ntfs_mount_message(location, self.main.language):
                    suffix += ' · ' + mount_message
                detail = location.get('smb_uri') or location['path']
                if detail:
                    # Isolate the displayed path so an RTL status cannot move its leading slash.
                    if self.layoutDirection() == Qt.RightToLeft:
                        detail = f'\u2066{detail}\u2069'
                    suffix += ' · ' + detail
                name, kind = location['name'], location['kind']
                title = f'{name}   [{kind}]' if kind and name.casefold() != kind.casefold() else name
                profile = location.get('profile') or {}
                provider = profile.get('kind') or location.get('sync_provider') or location.get('setup_kind')
                if not provider and group == 'synced':
                    provider = local_provider_kind(name)
                icon = provider_icon(provider)
                if icon.isNull():
                    standard = {'servers': QStyle.SP_DriveNetIcon, 'devices': QStyle.SP_ComputerIcon,
                                'synced': QStyle.SP_DirIcon}.get(group, QStyle.SP_DriveHDIcon)
                    icon = self.style().standardIcon(standard)
                item = QListWidgetItem(icon, title + '\n' + suffix)
                item.setToolTip(item.text())
                item.setData(Qt.UserRole, location)
                item.setData(GROUP_ROLE, group)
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
        hint = integrations.iphone_access_hint(selected, self.main.language)
        self.open_button.setToolTip(hint)
        if hint:
            action = 'help'
        elif selected.get('setup_kind'):
            action = 'connection_connect'
        elif selected and not (selected.get('mounted') or selected.get('profile') or selected.get('smb_uri')):
            action = 'connection_mount'
        else:
            action = 'connection_open'
        self.open_button.setText(self.main.tr_key(action))
        profile = selected.get('profile') or {}
        status = self.cloud_states.get(profile.get('id'))
        retry = status == 'unavailable'
        self.repair_button.setText(self.main.tr_key('connection_retry' if retry else 'connection_repair'))
        self.repair_button.setEnabled(bool(profile) and not selected.get('external') and
                                      status != 'checking' and not (retry and self.check_cancel is not None))
        self.disconnect_button.setEnabled(bool(selected.get('eject') or selected.get('unmount')))
        action = ('device_safe_eject' if selected.get('eject') else
                  'connection_disconnect' if selected.get('unmount') else 'connection_eject')
        self.disconnect_button.setText(self.main.tr_key(action))
        smb = self.selected_smb_uri(selected)
        managed = bool(profile) and not selected.get('external')
        self.remove_button.setText(self.main.tr_key('settings_remove_shortcut'))
        self.remove_button.setVisible(managed)
        self.remove_button.setEnabled(managed and not selected.get('mounted'))
        self.remove_button.setToolTip(self.main.tr_key('connection_disconnect') if selected.get('mounted') else
                                      self.main.tr_key('shortcut_retained'))
        self.edit_button.setEnabled(bool(smb) or managed)
        self.edit_button.setText(self.t('Ort speichern …', 'Save location …') if smb and not selected.get('smb_uri')
                                 else self.main.tr_key('place_edit'))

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
        if selected.get('profile') and not selected.get('external'):
            self.main.edit_online_profile(selected['profile'])
            return
        if uri := self.selected_smb_uri(selected):
            if not selected.get('smb_uri'):
                self.main.remember_smb(uri)
            self.main.location_settings(uri)

    def remove_selected(self):
        from .online_ui import remove_shortcut
        selected = self.selected() or {}
        if self.pending or selected.get('external') or selected.get('mounted') or not selected.get('profile'):
            return
        remove_shortcut(self, selected['profile'])

    def start_new(self, kind):
        if self.main.closing:
            return
        self.main.online_locations()
        dialog = self.main.online_dialog
        if not dialog.pending and not dialog.pending_keyring and not dialog.pending_drive_check:
            dialog.start_new(kind)
            if kind in CLOUD_KINDS:
                dialog.name.clear()
                dialog.next()

    def repair_selected(self):
        selected = self.selected()
        if not selected or not selected.get('profile') or selected.get('external') or self.pending:
            return
        identifier = selected['profile']['id']
        if self.cloud_states.get(identifier) == 'unavailable':
            if self.check_cancel is None:
                self.check_saved_clouds(retry_id=identifier)
            return
        if self.cloud_states.get(identifier) != 'checking':
            self.main.edit_online_profile(selected['profile'], reconnect=True)

    def open_selected(self):
        selected = self.selected()
        if not selected or self.pending:
            return
        if kind := selected.get('setup_kind'):
            self.start_new(kind)
        elif uri := selected.get('smb_uri'):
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
        uri = self.current_server_uri()
        address = urlsplit(uri)
        self.system_webdav.setVisible(os.name != 'nt' and address.scheme in ('dav', 'davs'))
        smb = os.name != 'nt' and address.scheme == 'smb'
        endpoint = (address.hostname, address.port or 445) if smb else None
        if endpoint != self.smb_endpoint or not self.smb_login.isChecked():
            self.smb_password.clear()
        self.smb_endpoint = endpoint
        self.smb_login.setVisible(smb)
        self.smb_fields.setVisible(smb and self.smb_login.isChecked())
        self.remember.setVisible(os.name != 'nt' and bool(uri and smb_location(uri)))
        self.update_connect_button(uri)

    def current_server_uri(self):
        try:
            return integrations.network_address(self.address.text(), self.protocol.currentData())
        except ValueError:
            return ''

    def update_connect_button(self, uri):
        scheme = urlsplit(uri).scheme or self.protocol.currentData()
        native = os.name != 'nt'
        self.scp_upload_button.setVisible(native and scheme == 'scp')
        self.address.setPlaceholderText('scp://user@host/folder/file.txt' if scheme == 'scp'
                                        else self.main.tr_key('connection_address_hint'))
        label = (self.t('Freigabe verbinden', 'Connect share') if self.shares.count() else
                 self.t('Freigaben durchsuchen', 'Browse shares') if native and uri and integrations.is_smb_server(uri) else
                 self.main.tr_key('connection_connect') + ' …' if native and scheme in ('dav', 'davs') else
                 self.t('FTPS-Anmeldung …', 'FTPS sign-in …') if scheme == 'ftps' else
                 self.main.tr_key('copy') + ' …' if scheme == 'scp' else
                 self.t('Serveranmeldung …', 'Server sign-in …') if scheme in ('sftp', 'ftp') else
                 self.main.tr_key('connection_network_connect'))
        self.connect_button.setText(label)

    def smb_account_changed(self):
        self.smb_password.clear()
        self.network_form_changed()

    def open_webdav_setup(self, uri):
        address = urlsplit(uri)
        if address.username is not None:
            self.status.setText(self.main.tr_key('connection_webdav_invalid'))
            self.address.setFocus()
            return
        self.main.online_locations()
        dialog = self.main.online_dialog
        if not dialog.pending and not dialog.pending_keyring and not dialog.pending_drive_check:
            dialog.start_new('webdav')
            url = address._replace(scheme='https' if address.scheme == 'davs' else 'http').geturl()
            dialog.server_form.host.setText(url)
            dialog.activateWindow()
            dialog.server_form.user.setFocus()

    def open_server_setup(self, uri):
        address = urlsplit(uri)
        host, user, path = address.hostname, unquote(address.username or ''), unquote(address.path)
        if address.query or address.fragment or any(ord(char) < 32 or ord(char) == 127 for char in user + path):
            self.status.setText(self.t('Ungültiges Zeichen in der Adresse.', 'Invalid character in the address.'))
            return
        self.main.online_locations()
        dialog = self.main.online_dialog
        if not dialog.pending and not dialog.pending_keyring and not dialog.pending_drive_check:
            dialog.start_new(address.scheme)
            form = dialog.server_form
            form.host.setText(host)
            form.port.setValue(address.port or server_connections.DEFAULT_PORTS[address.scheme])
            form.directory.setText(path)
            form.user.setText(user)
            (form.secret if user else form.user).setFocus()

    def network_request(self):
        return (self.protocol.currentData(), self.address.text(), self.smb_login.isChecked(),
                self.smb_user.text().strip(), self.smb_domain.text().strip())

    def request_smb_server(self, uri):
        self.focus_server_address()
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

    def connect_network(self, *, system_webdav=False):
        if self.pending or self.main.closing:
            return
        if os.name != 'nt' and self.protocol.currentData() == 'scp':
            self.transfer_scp()
            return
        try:
            uri = integrations.network_address(self.address.text(), self.protocol.currentData())
        except ValueError as error:
            self.status.setText(str(error))
            return
        scheme = urlsplit(uri).scheme
        if os.name != 'nt' and scheme in ('dav', 'davs') and not system_webdav:
            self.open_webdav_setup(uri)
            return
        if scheme in server_connections.DEFAULT_PORTS:
            self.open_server_setup(uri)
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

    def transfer_scp(self, *, upload=False):
        from . import scp_transfer
        from .transfers_ui import reservation_path

        if self.pending or self.main.closing:
            return
        try:
            endpoint = scp_transfer.parse_address(self.address.text())
        except ValueError as error:
            self.status.setText(str(error))
            return
        start = str(self.main.active.directory)
        label = self.main.tr_key
        if upload:
            filename, _ = QFileDialog.getOpenFileName(self, label('connection_upload_files'), start)
            if not filename:
                return
            message = label('scp_confirm_upload').format(destination=endpoint.uri)
            if QMessageBox.question(self, label('connection_upload_files'), message,
                                    QMessageBox.Yes | QMessageBox.No, QMessageBox.No) != QMessageBox.Yes:
                return
            path = Path(filename)
            engine = self.main.engine.fork()
            action = partial(scp_transfer.upload, engine, path, endpoint)
        else:
            directory = QFileDialog.getExistingDirectory(self, label('copy'), start)
            if not directory:
                return
            path = Path(directory)
            engine = self.main.engine.fork()
            action = partial(scp_transfer.download, engine, endpoint, path)

        def done(_result, error):
            self.pending = False
            self.progress.hide()
            self.status.setText(self.main.status.text() if error else self.main.tr_key('done'))

        action.engine = engine
        action.reserved = [(path, not upload), (reservation_path(path), not upload)]
        action.label = endpoint.path.name
        action.finished = done
        self.pending = True
        self.progress.show()
        self.status.setText(self.main.tr_key('working'))
        if not self.main.run_operation(action):
            done(None, None)
            self.status.setText(self.main.tr_key('connection_operation_busy'))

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
            self.update_connect_button(server)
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
        def done(message):
            self.pending = False
            self.progress.hide()
            self.status.setText(message)
            self.open_queued_smb_server()
        if selected.get('profile') and not selected.get('external'):
            from .online_ui import disconnect_profile
            started = disconnect_profile(self.main, selected['profile'], parent=self, finished=done)
        else:
            started = self.main.disconnect_device(selected, parent=self, finished=done)
        if started:
            self.pending = True
            self.progress.show()
            self.status.setText(self.main.tr_key('connection_disconnecting'))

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
        self.server_toggle.setChecked(False)
        self.smb_password.clear()
        self.stop_checks()
        self.queued_smb_server = None
        self.timer.stop()
        super().hideEvent(event)
