"""Simple server form shared by new and saved connections."""
import configparser
from pathlib import Path
from PySide6.QtWidgets import (QWidget, QLabel, QFormLayout, QHBoxLayout, QLineEdit,
                              QComboBox, QSpinBox, QCheckBox, QPushButton, QFileDialog)
from . import server_connections as server
from .platform_support import WINDOWS


class ServerForm(QWidget):
    def __init__(self, owner):
        super().__init__(owner)
        self.owner = owner
        self.identifier = None
        self.existing_secret = False
        self.loaded_mode = None
        self.profile_kind = None
        de = owner.de
        form = QFormLayout(self)
        form.setVerticalSpacing(8)
        self.host = QLineEdit()
        self.host.setPlaceholderText('nas.example.org')
        form.addRow('Server', self.host)
        self.port = QSpinBox()
        self.port.setRange(1, 65535)
        form.addRow(QLabel(), self.port)
        self.user = QLineEdit()
        form.addRow(QLabel(), self.user)
        self.mode = QComboBox()
        self.mode.addItem('', 'password')
        form.addRow(QLabel(), self.mode)
        self.key_row = QWidget()
        row = QHBoxLayout(self.key_row)
        row.setContentsMargins(0, 0, 0, 0)
        self.key = QLineEdit()
        row.addWidget(self.key)
        self.key_browse = QPushButton()
        self.key_browse.clicked.connect(self.browse)
        row.addWidget(self.key_browse)
        form.addRow('SSH-Key', self.key_row)
        self.ca_row = QWidget()
        ca_layout = QHBoxLayout(self.ca_row)
        ca_layout.setContentsMargins(0, 0, 0, 0)
        self.ca_certificate = QLineEdit()
        ca_layout.addWidget(self.ca_certificate)
        self.choose_ca = QPushButton()
        self.choose_ca.clicked.connect(self.browse_ca)
        ca_layout.addWidget(self.choose_ca)
        form.addRow(QLabel(), self.ca_row)
        self.directory = QLineEdit()
        self.directory.setPlaceholderText('Leer = Benutzerordner; z. B. /volume1/Daten' if de else
                                          'Empty = home directory; e.g. /data')
        form.addRow(QLabel(), self.directory)
        self.secret = QLineEdit()
        self.secret.setEchoMode(QLineEdit.Password)
        form.addRow(QLabel(), self.secret)
        self.remember = QCheckBox()
        self.remember.setChecked(not WINDOWS)
        form.addRow(self.remember)
        self.desktop_login = QCheckBox()
        self.desktop_login.hide()
        form.addRow(self.desktop_login)
        self.desktop_login.toggled.connect(self.desktop_changed)
        for field in (self.host, self.port, self.user, self.mode, self.key, self.ca_certificate, self.secret, self.directory):
            field.setMinimumHeight(34)
        for field in (self.host, self.user, self.key, self.ca_certificate, self.directory):
            field.textChanged.connect(self.clear_endpoint_credentials)
        self.port.valueChanged.connect(self.clear_endpoint_credentials)
        self.mode.currentIndexChanged.connect(self.authentication_changed)
        self.retranslate()
        self.authentication_changed()

    def retranslate(self):
        de = self.owner.de
        tr = self.owner.main.tr_key
        self.auth_options = dict(password=tr('connection_password'), token=tr('server_token'),
                                 key='Private SSH-Schlüsseldatei' if de else 'Private SSH key file',
                                 agent='SSH-Agent (bereits geladene Schlüssel)' if de else 'SSH agent (loaded keys)')
        for field, key in ((self.user, 'connection_user'), (self.mode, 'server_authentication'),
                           (self.ca_row, 'server_ca'), (self.port, 'server_port'), (self.directory, 'server_start_folder')):
            self.layout().labelForField(field).setText(tr(key))
        for index in range(self.mode.count()):
            self.mode.setItemText(index, self.auth_options[self.mode.itemData(index)])
        self.key_browse.setText(tr('server_choose_key'))
        self.choose_ca.setText(tr('server_choose_ca'))
        self.ca_certificate.setAccessibleName(tr('server_ca'))
        if self.secret.placeholderText():
            self.secret.setPlaceholderText(tr('server_saved_secret'))
        self.update_authentication_labels()

    def browse(self):
        path, _ = QFileDialog.getOpenFileName(self, 'Private SSH key', str(Path.home() / '.ssh'))
        if path:
            self.key.setText(path)

    def browse_ca(self):
        title = 'Vertrauenswürdiges CA-Zertifikat auswählen' if self.owner.de else 'Select trusted CA certificate'
        path, _ = QFileDialog.getOpenFileName(self, title, str(Path.home()), 'PEM (*.pem *.crt *.cer)')
        if path:
            self.ca_certificate.setText(path)

    def authentication_changed(self):
        mode = self.mode.currentData()
        self.clear_endpoint_credentials()
        uses_tls = self.profile_kind in ('ftps', 'webdav')
        self.ca_row.setVisible(uses_tls)
        self.layout().labelForField(self.ca_row).setVisible(uses_tls)
        self.key_row.setVisible(mode == 'key')
        self.layout().labelForField(self.key_row).setVisible(mode == 'key')
        self.secret.setEnabled(mode != 'agent')
        if not WINDOWS and not self.remember.isEnabled() and mode != 'agent':
            self.remember.setChecked(True)
        self.remember.setEnabled(mode != 'agent')
        self.user.setEnabled(mode != 'token')
        self.update_authentication_labels()
        if mode == 'agent':
            self.secret.clear()
            self.remember.setChecked(False)

    def update_authentication_labels(self):
        de = self.owner.de
        mode = self.mode.currentData()
        if self.profile_kind == 'webdav' or (not WINDOWS and self.profile_kind in ('ftp', 'ftps')):
            secret_label = self.auth_options['token' if mode == 'token' else 'password']
            storage_label = self.owner.main.tr_key('server_keyring_credentials')
        else:
            secret_label = 'Passwort / Key-Passphrase' if de else 'Password / key passphrase'
            if WINDOWS:
                storage_label = ('Passwort/Passphrase in Windows-Anmeldeinformationen speichern' if de else
                                 'Save password/passphrase in Windows Credential Manager')
            else:
                storage_label = ('Passwort/Passphrase im Linux-Schlüsselbund speichern' if de else
                                 'Save password/passphrase in Linux keyring')
        self.layout().labelForField(self.secret).setText(secret_label)
        self.secret.setAccessibleName(secret_label)
        self.remember.setText(storage_label)
        self.desktop_login.setText('Gespeicherte pCloud-Anmeldung aus GNOME verwenden' if de else
                                   'Use existing GNOME login for pCloud')

    def desktop_changed(self, checked):
        self.secret.clear()
        enabled = not checked and self.mode.currentData() != 'agent'
        self.secret.setEnabled(enabled)
        self.remember.setEnabled(enabled)

    def refresh_desktop_login(self):
        self.desktop_login.setChecked(False)
        supported = False
        if self.profile_kind == 'webdav' and not WINDOWS and not self.ca_certificate.text():
            try:
                _, extra = self.values('webdav')
                supported = server.desktop_webdav_supported(dict(kind='webdav', **extra))
            except (ValueError, OSError):
                pass
        self.desktop_login.setVisible(supported)

    def clear_endpoint_credentials(self):
        self.refresh_desktop_login()
        if self.profile_kind in server.SERVER_KINDS:
            self.secret.clear()
            self.secret.setPlaceholderText('')
            if WINDOWS:
                self.remember.setChecked(False)

    def protocol_changed(self, kind):
        if self.profile_kind is not None and self.profile_kind != kind:
            self.identifier = None
            self.existing_secret = False
            self.secret.clear()
            self.secret.setPlaceholderText('')
            self.ca_certificate.clear()
        self.profile_kind = kind
        webdav = kind == 'webdav'
        options = ('password', 'key', 'agent') if kind == 'sftp' else ('password', 'token') if webdav else ('password',)
        previous = self.mode.currentData()
        self.mode.blockSignals(True)
        self.mode.clear()
        for mode in options:
            self.mode.addItem(self.auth_options[mode], mode)
        self.mode.setCurrentIndex(max(0, self.mode.findData(previous)))
        self.mode.blockSignals(False)
        self.mode.setEnabled(len(options) > 1)
        self.host.setPlaceholderText('https://nas.example.org/dav/' if webdav else 'nas.example.org')
        self.layout().labelForField(self.host).setText('HTTPS' if webdav else 'Server')
        for field in (self.port, self.directory):
            field.setVisible(not webdav)
            self.layout().labelForField(field).setVisible(not webdav)
        self.port.setValue(server.DEFAULT_PORTS.get(kind, 21))
        self.authentication_changed()

    def reset(self):
        self.identifier = None
        self.existing_secret = False
        self.loaded_mode = None
        for field in (self.host, self.user, self.key, self.ca_certificate, self.directory, self.secret):
            field.clear()
        self.secret.setPlaceholderText('')
        self.remember.setChecked(not WINDOWS and self.mode.currentData() != 'agent')

    def load(self, profile):
        parser = configparser.ConfigParser(interpolation=None)
        try:
            parser.read(self.owner.config, encoding='utf-8')
            section = parser[profile['id']]
            port = section.getint('port', server.DEFAULT_PORTS.get(profile['kind'], 21))
        except (KeyError, ValueError, configparser.Error, OSError):
            self.reset()
            return False
        self.identifier = profile['id']
        self.host.setText(section.get('url', '') if profile['kind'] == 'webdav' else section.get('host', ''))
        self.port.setValue(port)
        self.user.setText(section.get('user', ''))
        mode = profile.get('auth_mode', 'key' if section.get('key_file') else
                           'agent' if section.getboolean('key_use_agent', False) else 'password')
        self.mode.setCurrentIndex(self.mode.findData(mode))
        self.loaded_mode = mode
        self.key.setText(profile.get('key_path', section.get('key_file', '')))
        self.ca_certificate.setText(profile.get('tls_ca_path', ''))
        self.directory.setText(profile.get('remote_directory', ''))
        self.secret.clear()
        self.refresh_desktop_login()
        if not self.desktop_login.isHidden():
            self.desktop_login.setChecked(bool(profile.get('desktop_webdav')))
        self.existing_secret = bool(profile.get('remember_secret')) and not profile.get('desktop_webdav')
        self.secret.setPlaceholderText(self.owner.main.tr_key('server_saved_secret') if self.existing_secret else '')
        self.remember.setChecked(self.existing_secret or (not WINDOWS and mode != 'agent'))
        return True

    def values(self, kind):
        return server.settings(kind, self.host.text(), self.port.value(), self.user.text(),
                               self.mode.currentData(), self.key.text(), self.directory.text(), self.ca_certificate.text())
