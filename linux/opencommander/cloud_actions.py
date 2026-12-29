"""Provider actions for saved cloud mounts; never resolve remote paths on the GUI thread."""
from datetime import datetime
import os
import re
from pathlib import Path
import subprocess
import threading
import time
import unicodedata
from urllib.parse import urlsplit
from PySide6.QtCore import Qt, QUrl
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import QDialog, QMenu, QVBoxLayout, QHBoxLayout, QLabel, QLineEdit, QPushButton, QProgressBar, QApplication
from .external_cloud import root_for, config_for, remote_for
from .i18n import text
from .operations import Cancelled, SafetyError
from . import cloud_listing, cloud_trash, rclone_runtime

PROVIDER_HOME = {'drive': 'https://drive.google.com/drive/my-drive',
                 'onedrive': 'https://onedrive.live.com/', 'dropbox': 'https://www.dropbox.com/home',
                 'iclouddrive': 'https://www.icloud.com/iclouddrive/', 'pcloud': 'https://my.pcloud.com/'}
LINK_PROVIDERS = {'drive', 'onedrive', 'dropbox'}
LINK_HOSTS = {'drive': {'drive.google.com', 'docs.google.com'},
              'dropbox': {'dropbox.com', 'www.dropbox.com'},
              'onedrive': {'1drv.ms', 'onedrive.live.com'}}
LINK_MAY_REMAIN = ('Eine begonnene Freigabe kann beim Anbieter bestehen bleiben. Prüfe die Freigaben dort. / '
                   'A submitted share may remain. Check permissions on the provider website.')


class UnconfirmedShare(RuntimeError):
    pass


def cloud_target(main, entry):
    if entry.member or entry.link:
        return None
    path = Path(os.path.abspath(entry.path))
    for profile in main.online_profiles + getattr(main, 'external_cloud_profiles', []):
        if profile['kind'] not in PROVIDER_HOME:
            continue
        root = root_for(main, profile)
        try:
            relative = path.relative_to(root).as_posix()
        except ValueError:
            continue
        return dict(profile), '' if relative == '.' else relative
    return None


def trusted_link(value, kind):
    if any(char.isspace() or unicodedata.category(char) == 'Cc' or char == '\\' for char in value):
        return False
    try:
        url = urlsplit(value)
        host = url.hostname or ''
        if url.scheme != 'https' or url.netloc.lower() != host:
            return False
    except ValueError:
        return False
    if kind == 'onedrive' and host.endswith('.sharepoint.com'):
        tenant = host.removesuffix('.sharepoint.com')
        return bool(tenant) and all(char in 'abcdefghijklmnopqrstuvwxyz0123456789-' for char in tenant)
    return host in LINK_HOSTS[kind]


def has_share_version(stamp):
    if stamp is None:
        return False
    modified, hashes, version = stamp[4:]
    if (isinstance(version, str) and version.strip() or
            isinstance(hashes, dict) and any(isinstance(value, str) and value.strip() for value in hashes.values())):
        return True
    if not isinstance(modified, str) or not modified:
        return False
    try:
        timestamp = datetime.fromisoformat(modified.replace('Z', '+00:00'))
    except ValueError:
        return False
    return timestamp.tzinfo is not None and timestamp.year > 1


def share_rejection(diagnostic, language, *, kind=None):
    # Only a definitive final status can rule out an uncertain submission.
    # Ignore names in rclone's prefix and never display the provider response.
    lines = diagnostic.rstrip().splitlines()
    if not lines:
        return None
    if kind == 'onedrive':
        # rclone reports the Graph error code instead of its HTTP status.
        # Only match the code position, never text in the provider message.
        graph = re.fullmatch(rb'(?:\d{4}/\d\d/\d\d \d\d:\d\d:\d\d NOTICE:\s+)?'
                             rb'Failed to link: (accessDenied|activityLimitReached)(?:: .*)?', lines[-1])
        if graph:
            key = 'history_error_permission' if graph[1] == b'accessDenied' else 'icloud_error_limit'
            return text(language, key)
    status = re.search(rb'(?:^|:\s+)(HTTP(?:/[\d.]+)?\s+)?'
                       rb'(401(?: Unauthorized)?|429(?: Too Many Requests)?)$', lines[-1], re.I)
    if status and (status[1] or len(status[2]) > 3):
        if status[2].startswith(b'401'):
            return text(language, 'connection_needs_login') + '. ' + text(language, 'connection_repair')
        return text(language, 'icloud_error_limit')
    return None


def share_link(main, profile, relative, entry, cancel, timeout=30):
    if cancel.is_set():
        raise Cancelled('Abgebrochen / Cancelled')
    kind = profile['kind']
    if kind not in LINK_PROVIDERS:
        raise ValueError('Dieser Dienst unterstützt Linkfreigaben nur im Browser. / Share using the provider website.')
    cloud_trash.relative_path(relative)
    config = config_for(main, profile)
    remote = remote_for(profile, '')
    scope = cloud_trash.remote_scope(main, profile)
    digest = cloud_trash.configuration_digest(config, remote, kind)
    if (cloud_target(main, entry) != (profile, relative) or entry.path.name != entry.name or
            not has_share_version(entry.cloud_stamp) or entry.cloud_stamp[0] != digest or entry.cloud_stamp[2] != entry.directory):
        raise SafetyError(cloud_trash.CHANGED)
    binary = rclone_runtime.binary()
    if not binary:
        raise RuntimeError('Cloud-Backend fehlt / Cloud backend unavailable')
    base = [binary, '--config', str(config), '--ask-password=false', '--contimeout', '5s',
            '--timeout', '10s', '--retries', '1', '--low-level-retries', '1']
    if kind == 'drive':
        # rclone normally dereferences Drive shortcuts. Only the selected
        # object itself may be validated and submitted for sharing.
        base.append('--drive-skip-shortcuts')
    environment = cloud_trash.environment()
    parent = relative.rpartition('/')[0]
    deadline = time.monotonic() + timeout
    rows = cloud_listing.query(base + ['lsjson', '--no-mimetype'] + cloud_trash.listing_flags(kind) +
                               ['--', cloud_trash.scoped_remote(scope, parent)], cancel, deadline, environment=environment)
    key = unicodedata.normalize('NFC', entry.name).casefold()
    matches = [row for row in rows if isinstance(row.get('Name'), str) and
               unicodedata.normalize('NFC', row['Name']).casefold() == key]
    if (not cloud_trash.matching_selection(digest, entry, matches) or
            cloud_target(main, entry) != (profile, relative) or
            cloud_trash.configuration_digest(config, remote, kind) != digest):
        raise SafetyError(cloud_trash.CHANGED)
    command = base + ['link']
    if kind == 'onedrive':
        command += ['--onedrive-link-type', 'view', '--onedrive-link-scope', 'anonymous']
    command += ['--', cloud_trash.scoped_remote(scope, relative)]
    if cancel.is_set():
        raise Cancelled('Abgebrochen / Cancelled')
    if time.monotonic() >= deadline:
        raise TimeoutError('Auswahlprüfung hat zu lange gedauert. / Selection verification timed out.')
    with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, env=environment) as process:
        try:
            while True:
                if cancel.is_set():
                    raise UnconfirmedShare(LINK_MAY_REMAIN)
                if time.monotonic() >= deadline:
                    raise UnconfirmedShare('Zeitüberschreitung / Timed out\n' + LINK_MAY_REMAIN)
                try:
                    output, diagnostic = process.communicate(timeout=min(.1, max(.001, deadline - time.monotonic())))
                    break
                except subprocess.TimeoutExpired:
                    continue
            if cancel.is_set():
                raise UnconfirmedShare(LINK_MAY_REMAIN)
            if process.returncode:
                if process.returncode > 0 and not output.strip():
                    if rejection := share_rejection(diagnostic, main.language, kind=kind):
                        raise RuntimeError(rejection)
                raise UnconfirmedShare('Freigabe nicht bestätigt. Anmeldung und Freigaberechte beim Anbieter prüfen. / '
                                       'Share not confirmed. Check sign-in and sharing permissions.\n' + LINK_MAY_REMAIN)
            try:
                receipt = output.rstrip(b' \r\n').rsplit(b'\n', 1)[-1] if len(output) <= 8192 else b''
                link = receipt.strip(b' \r').decode('utf-8')
            except UnicodeDecodeError:
                link = ''
            if not trusted_link(link, kind):
                raise UnconfirmedShare('Kein gültiger HTTPS-Link des Anbieters. / No valid provider HTTPS link.\n' + LINK_MAY_REMAIN)
            return link
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()


class ShareDialog(QDialog):
    def __init__(self, main, profile, relative, entry):
        super().__init__(main)
        self.main, self.profile, self.relative, self.entry = main, profile, relative, entry
        self.cancel = threading.Event()
        self.closed = False
        self.pending = False
        self.setWindowTitle(text(main.language, 'share_title'))
        self.resize(620, 240)
        layout = QVBoxLayout(self)
        title = QLabel(f'{profile.get("name", profile.get("label", "Cloud"))} · {entry.name}')
        title.setTextFormat(Qt.PlainText)
        title.setWordWrap(True)
        layout.addWidget(title)
        self.message = QLabel(text(main.language, 'share_disclosure'))
        self.message.setWordWrap(True)
        self.message.setTextFormat(Qt.PlainText)
        layout.addWidget(self.message)
        self.progress = QProgressBar()
        self.progress.setRange(0, 0)
        self.progress.hide()
        layout.addWidget(self.progress)
        self.url = QLineEdit()
        self.url.setReadOnly(True)
        self.url.setPlaceholderText(text(main.language, 'share_link'))
        layout.addWidget(self.url)
        row = QHBoxLayout()
        self.create = QPushButton(text(main.language, 'share_create'))
        self.create.clicked.connect(self.start)
        row.addWidget(self.create)
        self.copy = QPushButton(text(main.language, 'share_copy'))
        self.copy.setEnabled(False)
        self.copy.clicked.connect(lambda: QApplication.clipboard().setText(self.url.text()))
        row.addWidget(self.copy)
        self.open = QPushButton(text(main.language, 'share_open'))
        self.open.setEnabled(False)
        self.open.clicked.connect(lambda: QDesktopServices.openUrl(QUrl(self.url.text())))
        row.addWidget(self.open)
        self.close_button = QPushButton(text(main.language, 'close'))
        self.close_button.clicked.connect(self.reject)
        row.addWidget(self.close_button)
        self.close_button.setDefault(True)
        for action in (self.create, self.copy, self.open):
            action.setAutoDefault(False)
        layout.addLayout(row)

    def start(self):
        from .ui import Task
        if self.closed or not self.create.isEnabled():
            return
        self.pending = True
        self.create.setEnabled(False)
        self.close_button.setText(text(self.main.language, 'cancel'))
        self.progress.show()
        self.message.setText('Freigabelink wird erstellt … / Creating share link …')
        task = Task(lambda: share_link(self.main, self.profile, self.relative, self.entry, self.cancel))

        def done(link, error):
            if self.closed or self.main.closing:
                return
            self.pending = False
            self.close_button.setText(text(self.main.language, 'close'))
            self.progress.hide()
            if self.cancel.is_set() and link:
                error = UnconfirmedShare(LINK_MAY_REMAIN)
            self.create.setEnabled(bool(error) and not self.cancel.is_set() and not isinstance(error, UnconfirmedShare))
            self.message.setText(str(error) if error else 'Freigabelink bereit. Jeder mit dem Link kann lesen. / Share link ready; anyone with the link can read.')
            if not error:
                self.url.setText(link)
                self.copy.setEnabled(True)
                self.open.setEnabled(True)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def done(self, result):
        self.cancel.set()
        if self.pending:
            self.message.setText('Freigabe wird abgebrochen … / Cancelling sharing …')
            return
        self.closed = True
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
    language = main.language
    provider_site = text(language, 'connection_provider_site')
    menu.addSeparator()
    submenu = QMenu('Online · ' + profile.get('name', profile.get('label', 'Cloud')), menu)
    menu.addMenu(submenu)
    supported = profile['kind'] in LINK_PROVIDERS
    single_item = len(entries) == 1 and bool(relative)
    # Keep path copying available even when the listing cannot verify the object and its version.
    if not supported or not single_item or has_share_version(entries[0].cloud_stamp):
        share = submenu.addAction(text(language, 'share_title') + ' …')
        share.setEnabled(supported and single_item and not main.closing)
        if not supported:
            share.setToolTip(provider_site)
        elif not single_item:
            share.setToolTip(text(language, 'cloud_share_selection'))
        share.triggered.connect(lambda: ShareDialog(main, profile, relative, entries[0]).exec())
    copy = submenu.addAction(text(language, 'cloud_copy_online_path'))
    copy.triggered.connect(lambda: QApplication.clipboard().setText('\n'.join('/' + target[1] for target in targets)))
    browser = submenu.addAction({
        'de': 'Freigaben im Cloud-Browser verwalten …',
        'en': 'Manage sharing on provider website …',
    }.get(language, provider_site))
    from .connection_actions import open_provider_site
    browser.triggered.connect(lambda: open_provider_site(main, PROVIDER_HOME[profile['kind']]))
