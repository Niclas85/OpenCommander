"""Provider actions for saved cloud mounts; never resolve remote paths on the GUI thread."""
from pathlib import Path
import os
import re
import subprocess
import threading
import time
from urllib.parse import urlsplit
from PySide6.QtCore import Qt, QUrl
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import QDialog, QVBoxLayout, QHBoxLayout, QLabel, QLineEdit, QPushButton, QProgressBar, QApplication, QMessageBox
from .desktop import host_environment
from .cloud_listing import provider_messages
from .external_cloud import profile_at_path, config_for, remote_for
from . import rclone_runtime

WEBSITES = {'drive': 'https://drive.google.com/drive/my-drive',
            'onedrive': 'https://onedrive.live.com/', 'dropbox': 'https://www.dropbox.com/home',
            'iclouddrive': 'https://www.icloud.com/iclouddrive/', 'pcloud': 'https://my.pcloud.com/'}
LINK_PROVIDERS = {'drive', 'onedrive', 'dropbox'}


class ShareOutcomeUnknown(RuntimeError):
    """The command was sent, but no reliable creation result is available."""

    def __init__(self, german, english):
        super().__init__(f'{german} Beim Anbieter kann bereits ein Link aktiv sein. Freigaben dort prüfen. / '
                         f'{english} A link may already be active at the provider. Check sharing there.')


_SHARE_STATUS = re.compile(
    r'(?:^|\b(?:http(?:\s+(?:error|status(?:\s+code)?))?|status(?:\s+code)?|googleapi:\s*error)\s*:?\s*)'
    r'(401|403|429)(?=$|[\s:,])', re.MULTILINE)


def share_command_error(stderr):
    diagnostic = provider_messages(stderr)
    statuses = set(_SHARE_STATUS.findall(diagnostic))
    if '429' in statuses or any(reason in diagnostic for reason in (
            'ratelimitexceeded', 'rate_limit_exceeded', 'too many requests')):
        return RuntimeError('Der Cloud-Dienst begrenzt Anfragen. Bitte warten und später erneut versuchen. / '
                            'The provider rate limit was reached. Wait before trying again.')
    if '401' in statuses or any(reason in diagnostic for reason in (
            'invalid_grant', 'expired_access_token', 'invalidauthenticationtoken', 'invalid_access_token')):
        return RuntimeError('Cloud-Anmeldung fehlt oder ist abgelaufen. Bitte erneut anmelden. / '
                            'Cloud authorization is missing or expired. Sign in again.')
    if '403' in statuses or any(reason in diagnostic for reason in (
            'sharingdisabled', 'domainpolicy', 'shared_link_access_denied', 'accessdenied', 'access denied')):
        return RuntimeError('Der Anbieter verweigert öffentliche Freigaben. Kontorichtlinie und Berechtigungen prüfen. / '
                            'The provider denied public sharing. Check account policy and permissions.')
    return ShareOutcomeUnknown('Der Freigabeversuch wurde nicht bestätigt.',
                               'The sharing attempt was not confirmed.')


def cloud_target(main, entry):
    if entry.member or entry.link:
        return None
    target = profile_at_path(main, entry.path, WEBSITES)
    if target is None:
        return None
    profile, relative = target
    return dict(profile), relative


def share_link(main, profile, relative, cancel, timeout=30):
    if profile['kind'] not in LINK_PROVIDERS:
        raise ValueError('Dieser Dienst unterstützt Linkfreigaben nur im Browser. / Share using the provider website.')
    # Keep the target within the saved remote, including when called outside the menu.
    if not relative or relative.startswith('/') or '..' in Path(relative).parts or '\x00' in relative:
        raise ValueError('Ungültiger Cloud-Pfad / Invalid cloud path')
    binary = rclone_runtime.binary()
    if not binary:
        raise RuntimeError('Cloud-Backend fehlt / Cloud backend unavailable')
    command = [binary, '--config', str(config_for(main, profile)), 'link',
               remote_for(profile, relative), '--contimeout', '5s', '--timeout', '10s',
               '--retries', '1', '--low-level-retries', '1']
    if profile['kind'] == 'onedrive':
        command += ['--onedrive-link-type', 'view', '--onedrive-link-scope', 'anonymous']
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    environment = dict(host_environment(), RCLONE_USE_JSON_LOG='true')
    with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True, encoding='utf-8', errors='replace', env=environment) as process:
        deadline = time.monotonic() + timeout
        try:
            while True:
                if cancel.is_set():
                    raise ShareOutcomeUnknown('Abgebrochen.', 'Cancelled.')
                if time.monotonic() >= deadline:
                    raise ShareOutcomeUnknown('Zeitüberschreitung.', 'Timed out.')
                try:
                    output, stderr = process.communicate(timeout=.1)
                    break
                except subprocess.TimeoutExpired:
                    continue
            if process.returncode:
                raise share_command_error(stderr)
            link = output.strip().splitlines()[-1] if output.strip() else ''
            try:
                parsed = urlsplit(link)
                valid = parsed.scheme == 'https' and parsed.hostname and not (parsed.username or parsed.password)
            except ValueError:
                valid = False
            if not valid or any(c.isspace() or ord(c) < 32 or ord(c) == 127 for c in link):
                raise ShareOutcomeUnknown('Der Dienst hat keinen gültigen HTTPS-Link bestätigt.',
                                          'The provider did not confirm a valid HTTPS link.')
            return link
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()


class ShareDialog(QDialog):
    def __init__(self, main, profile, relative, entry):
        super().__init__(main)
        self.main, self.profile, self.relative = main, profile, relative
        self.cancel = threading.Event()
        self.closed = False
        self.setWindowTitle('Teilen mit Link' if main.language == 'de' else 'Share with link')
        self.resize(620, 240)
        de = main.language == 'de'
        layout = QVBoxLayout(self)
        title = QLabel(f'{profile.get("name", profile.get("label", "Cloud"))} · {entry.name}')
        title.setTextFormat(Qt.PlainText)
        layout.addWidget(title)
        self.message = QLabel('„Link erstellen“ erstellt oder verwendet eine Freigabe. Jeder mit dem Link kann lesen; bei Ordnern auch deren Inhalt. Kein automatisches Ablaufdatum. Rechte lassen sich auf der Website des Dienstes verwalten.' if de else
                             'Create link creates or retrieves a share. Anyone with the link can read the file or folder contents. No automatic expiry. Manage permissions on the provider website.')
        self.message.setWordWrap(True)
        self.message.setTextFormat(Qt.PlainText)
        layout.addWidget(self.message)
        self.progress = QProgressBar()
        self.progress.setRange(0, 0)
        self.progress.hide()
        layout.addWidget(self.progress)
        self.url = QLineEdit()
        self.url.setReadOnly(True)
        self.url.setPlaceholderText('Freigabelink / Share link')
        layout.addWidget(self.url)
        row = QHBoxLayout()
        self.create = QPushButton('Link erstellen' if de else 'Create link')
        self.create.clicked.connect(self.start)
        row.addWidget(self.create)
        self.copy = QPushButton('Link kopieren' if de else 'Copy link')
        self.copy.setEnabled(False)
        self.copy.clicked.connect(lambda: QApplication.clipboard().setText(self.url.text()))
        row.addWidget(self.copy)
        self.open = QPushButton('Link öffnen' if de else 'Open link')
        self.open.setEnabled(False)
        self.open.clicked.connect(lambda: QDesktopServices.openUrl(QUrl(self.url.text())))
        row.addWidget(self.open)
        close = QPushButton('Schließen / Abbrechen' if de else 'Close / Cancel')
        close.clicked.connect(self.reject)
        row.addWidget(close)
        layout.addLayout(row)

    def start(self):
        from .ui import Task
        if self.closed or not self.create.isEnabled():
            return
        self.create.setEnabled(False)
        self.progress.show()
        self.message.setText('Freigabelink wird erstellt. Beim Abbrechen kann eine bereits angelegte Freigabe bestehen bleiben.'
                             if self.main.language == 'de' else
                             'Creating share link. Cancelling may leave a share that the provider has already created.')
        task = Task(lambda: share_link(self.main, self.profile, self.relative, self.cancel))
        def done(link, error):
            if self.closed or self.main.closing:
                return
            self.progress.hide()
            self.create.setEnabled(bool(error) and not isinstance(error, ShareOutcomeUnknown))
            self.message.setText(str(error) if error else 'Freigabelink bereit. Jeder mit dem Link kann lesen. / Share link ready; anyone with the link can read.')
            if not error:
                self.url.setText(link)
                self.copy.setEnabled(True)
                self.open.setEnabled(True)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def done(self, result):
        if not self.closed and not self.progress.isHidden() and not self.main.closing:
            self.main.status.setText(
                'Freigabe abgebrochen. Bereits erstellte Links beim Anbieter prüfen und bei Bedarf widerrufen.'
                if self.main.language == 'de' else
                'Sharing cancelled. Check the provider and revoke any link it has already created if needed.')
        self.closed = True
        self.cancel.set()
        super().done(result)


def add_cloud_actions(menu, pane):
    if pane.archive:
        return
    entries = pane.selected()
    targets = [cloud_target(pane.main, entry) for entry in entries]
    if not targets or not all(targets):
        return
    profile, relative = targets[0]
    if any(target[0]['id'] != profile['id'] for target in targets):
        return
    main = pane.main
    de = main.language == 'de'
    menu.addSeparator()
    submenu = menu.addMenu('Online · ' + profile.get('name', profile.get('label', 'Cloud')))
    share = submenu.addAction('Teilen mit Link …' if de else 'Share with link …')
    supported = profile['kind'] in LINK_PROVIDERS
    share.setEnabled(supported and len(entries) == 1 and bool(relative) and not main.closing)
    if not supported:
        share.setToolTip('Für diesen Dienst Freigaben im Browser verwalten. / Manage sharing on the provider website.')
    elif len(entries) != 1:
        share.setToolTip('Eine Datei oder einen Ordner auswählen. / Select one file or folder.')
    share.triggered.connect(lambda: ShareDialog(main, profile, relative, entries[0]).exec())
    if os.name == 'nt' and not profile.get('external'):
        recycle = submenu.addAction('In den Online-Papierkorb legen …' if de else 'Move to online trash …')
        recycle.setEnabled(bool(relative) and all(entry.provider_id for entry in entries) and not main.closing)

        def recycle_selection():
            confirmed = main.confirm_removal(entries, main)
            if confirmed:
                paths, selections = confirmed
                main.run_trash(paths, selections=selections)

        recycle.triggered.connect(recycle_selection)
    copy = submenu.addAction('Online-Pfad kopieren' if de else 'Copy online path')
    copy.triggered.connect(lambda: QApplication.clipboard().setText('\n'.join('/' + target[1] for target in targets)))
    browser = submenu.addAction('Freigaben im Cloud-Browser verwalten …' if de else 'Manage sharing on provider website …')
    browser.triggered.connect(lambda: QDesktopServices.openUrl(QUrl(WEBSITES[profile['kind']])))
