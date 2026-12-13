"""Simple server form shared by new and saved connections."""
import configparser
from pathlib import Path
from PySide6.QtWidgets import (QWidget, QFormLayout, QHBoxLayout, QLineEdit,
                              QComboBox, QSpinBox, QCheckBox, QPushButton, QFileDialog)
from . import server_connections as server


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
        form.addRow('Port', self.port)
        self.user = QLineEdit()
        form.addRow('Benutzer' if de else 'User', self.user)
        self.mode = QComboBox()
        self.auth_options = dict(password='Passwort' if de else 'Password',
                                 key='Private SSH-Schlüsseldatei' if de else 'Private SSH key file',
                                 agent='SSH-Agent (bereits geladene Schlüssel)' if de else 'SSH agent (loaded keys)',
                                 token='Zugriffstoken' if de else 'Access token')
        self.mode.addItem(self.auth_options['password'], 'password')
        form.addRow('Anmeldung' if de else 'Authentication', self.mode)
        self.key_row = QWidget()
        row = QHBoxLayout(self.key_row)
        row.setContentsMargins(0, 0, 0, 0)
        self.key = QLineEdit()
        row.addWidget(self.key)
        browse = QPushButton('Auswählen …' if de else 'Browse …')
        browse.clicked.connect(self.browse)
        row.addWidget(browse)
        form.addRow('SSH-Key', self.key_row)
        self.ca_row = QWidget()
        ca_layout = QHBoxLayout(self.ca_row)
        ca_layout.setContentsMargins(0, 0, 0, 0)
        self.ca_certificate = QLineEdit()
        self.ca_certificate.setPlaceholderText('System-Zertifikate verwenden' if de else 'Use system certificates')
        ca_layout.addWidget(self.ca_certificate)
        choose_ca = QPushButton('Auswählen …' if de else 'Browse …')
        choose_ca.clicked.connect(self.browse_ca)
        ca_layout.addWidget(choose_ca)
        form.addRow('CA-Zertifikat (PEM)' if de else 'CA certificate (PEM)', self.ca_row)
        self.directory = QLineEdit()
        self.directory.setPlaceholderText('Leer = Benutzerordner; z. B. /volume1/Daten' if de else
                                          'Empty = home directory; e.g. /data')
        form.addRow('Startordner' if de else 'Initial folder', self.directory)
        self.secret = QLineEdit()
        self.secret.setEchoMode(QLineEdit.Password)
        self.secret_label = 'Passwort / Key-Passphrase' if de else 'Password / key passphrase'
        form.addRow(self.secret_label, self.secret)
        self.storage_label = 'Passwort/Passphrase im Linux-Schlüsselbund speichern' if de else 'Save password/passphrase in Linux keyring'
        from .platform_support import WINDOWS
        if WINDOWS:
            self.storage_label = ('Passwort/Passphrase in Windows-Anmeldeinformationen speichern' if de else
                                  'Save password/passphrase in Windows Credential Manager')
        self.remember = QCheckBox(self.storage_label)
        form.addRow(self.remember)
        for field in (self.host, self.port, self.user, self.mode, self.key, self.ca_certificate, self.secret, self.directory):
            field.setMinimumHeight(34)
        for field in (self.host, self.user, self.ca_certificate, self.directory):
            field.textChanged.connect(self.clear_endpoint_credentials)
        self.port.valueChanged.connect(self.clear_endpoint_credentials)
        self.mode.currentIndexChanged.connect(self.authentication_changed)
        self.authentication_changed()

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
        self.remember.setEnabled(mode != 'agent')
        self.user.setEnabled(mode != 'token')
        self.layout().labelForField(self.secret).setText(
            self.auth_options['token'] if mode == 'token' else
            self.auth_options['password'] if self.profile_kind == 'webdav' else self.secret_label)
        self.remember.setText(
            ('Anmeldedaten im Schlüsselbund speichern' if self.owner.de else 'Save credentials in keyring')
            if self.profile_kind == 'webdav' else self.storage_label)
        if mode == 'agent':
            self.secret.clear()
            self.remember.setChecked(False)

    def clear_endpoint_credentials(self):
        if self.profile_kind in ('webdav', 'ftps'):
            self.secret.clear()
            self.secret.setPlaceholderText('')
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
        self.remember.setChecked(False)

    def load(self, profile):
        parser = configparser.ConfigParser(interpolation=None)
        parser.read(self.owner.config)
        section = parser[profile['id']]
        self.identifier = profile['id']
        self.host.setText(section.get('url', '') if profile['kind'] == 'webdav' else section.get('host', ''))
        self.port.setValue(section.getint('port', server.DEFAULT_PORTS.get(profile['kind'], 21)))
        self.user.setText(section.get('user', ''))
        mode = profile.get('auth_mode', 'key' if section.get('key_file') else
                           'agent' if section.getboolean('key_use_agent', False) else 'password')
        self.mode.setCurrentIndex(self.mode.findData(mode))
        self.loaded_mode = mode
        self.key.setText(profile.get('key_path', section.get('key_file', '')))
        self.ca_certificate.setText(profile.get('tls_ca_path', ''))
        self.directory.setText(profile.get('remote_directory', ''))
        self.secret.clear()
        self.existing_secret = bool(profile.get('remember_secret'))
        self.secret.setPlaceholderText('Leer = gespeicherte Anmeldung verwenden' if self.existing_secret else '')
        self.remember.setChecked(self.existing_secret)

    def values(self, kind):
        return server.settings(kind, self.host.text(), self.port.value(), self.user.text(),
                               self.mode.currentData(), self.key.text(), self.directory.text(), self.ca_certificate.text())
