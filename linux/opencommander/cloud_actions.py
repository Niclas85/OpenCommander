"""Provider actions for saved cloud mounts; never resolve remote paths on the GUI thread."""
from pathlib import Path
from http.client import HTTPException
import json
import os
import re
import subprocess
import threading
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
from PySide6.QtCore import Qt, QUrl
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import QDialog, QVBoxLayout, QHBoxLayout, QLabel, QLineEdit, QPushButton, QProgressBar, QApplication, QMessageBox
from .desktop import host_environment
from .cloud_listing import provider_messages
from .external_cloud import profile_at_path, config_for, remote_for
from .onedrive_recycle import _same_drive_id
from . import rclone_runtime

WEBSITES = {'drive': 'https://drive.google.com/drive/my-drive',
            'onedrive': 'https://onedrive.live.com/', 'dropbox': 'https://www.dropbox.com/home',
            'iclouddrive': 'https://www.icloud.com/iclouddrive/', 'pcloud': 'https://my.pcloud.com/'}
LINK_PROVIDERS = {'drive', 'onedrive', 'dropbox'}
_GOOGLE = 'https://www.googleapis.com/drive/v3/files/'
_GRAPH = 'https://graph.microsoft.com/v1.0/drives/'
_DROPBOX = 'https://api.dropboxapi.com/2/sharing/'
_UNVERIFIED_SHARE = ('Online-Element oder Verbindung nicht sicher zugeordnet. Ordner neu laden oder Freigaben beim Dienst verwalten. / '
                     'Could not verify this item or account. Reload the folder or manage sharing on the provider website.')


class ShareOutcomeUnknown(RuntimeError):
    """The command was sent, but no reliable creation result is available."""

    def __init__(self, german, english):
        super().__init__(f'{german} Beim Anbieter kann bereits ein Link aktiv sein. Freigaben dort prüfen. / '
                         f'{english} A link may already be active at the provider. Check sharing there.')


class _NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, request, fp, code, message, headers, url):
        return None


class _ExistingDropboxLink(RuntimeError):
    pass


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


def _provider_share_request(url, token, cancel, *, body=None, headers=None, writing=False, existing_link=False):
    if cancel.is_set():
        raise RuntimeError('Abgebrochen / Cancelled')
    request_headers = {'Authorization': 'Bearer ' + token, 'Cache-Control': 'no-cache', **(headers or {})}
    if body is not None:
        data = json.dumps(body).encode('utf-8')
        request_headers['Content-Type'] = 'application/json'
    else:
        data = None
    request = Request(url, data=data, headers=request_headers)
    try:
        with build_opener(_NoRedirect).open(request, timeout=10) as response:
            payload = response.read(1_048_577)
        if len(payload) <= 1_048_576:
            value = json.loads(payload)
            if isinstance(value, dict):
                return value
    except HTTPError as error:
        with error:
            status = error.code
            if status == 409 and existing_link:
                try:
                    conflict = json.loads(error.read(65_536)).get('error')
                except (ValueError, AttributeError, OSError):
                    conflict = None
                if isinstance(conflict, dict):
                    tag = conflict.get('.tag')
                    if tag == 'shared_link_already_exists':
                        raise _ExistingDropboxLink() from None
                    settings_error = conflict.get('settings_error')
                    if (tag == 'access_denied' or (tag == 'settings_error' and isinstance(settings_error, dict)
                                                  and settings_error.get('.tag') == 'not_authorized')):
                        raise share_command_error('access denied') from None
        if status in (401, 403, 429):
            raise share_command_error(f'HTTP {status}') from None
        if status in (404, 412) or not writing:
            raise RuntimeError(_UNVERIFIED_SHARE) from None
    except (URLError, ValueError, OSError, HTTPException):
        pass
    if writing:
        raise ShareOutcomeUnknown('Der Anbieter hat die Freigabe nicht bestätigt.',
                                  'The provider did not confirm the share.') from None
    raise RuntimeError(_UNVERIFIED_SHARE)


def _trusted_link(value, kind):
    if not isinstance(value, str) or len(value) > 8192 or any(c.isspace() or ord(c) < 32 or ord(c) == 127 for c in value):
        return None
    try:
        url = urlsplit(value)
        if url.scheme != 'https' or not url.hostname or url.username is not None or url.port is not None:
            return None
    except ValueError:
        return None
    host = url.hostname
    if kind == 'dropbox':
        allowed = host in ('dropbox.com', 'www.dropbox.com')
    else:
        allowed = host in ('1drv.ms', 'onedrive.live.com') or host.endswith('.sharepoint.com')
    return value if allowed else None


def _google_share(item, directory, token, cancel):
    if not re.fullmatch(r'[A-Za-z0-9_-]{1,256}', item):
        raise RuntimeError(_UNVERIFIED_SHARE)
    path = _GOOGLE + item
    info = _provider_share_request(path + '?' + urlencode(
        {'supportsAllDrives': 'true', 'fields': 'id,mimeType,trashed,resourceKey'}), token, cancel)
    mime, key = info.get('mimeType'), info.get('resourceKey')
    if (info.get('id') != item or info.get('trashed') is not False or not isinstance(mime, str)
            or mime == 'application/vnd.google-apps.shortcut'
            or (mime == 'application/vnd.google-apps.folder') != directory
            or key is not None and (not isinstance(key, str) or not re.fullmatch(r'[A-Za-z0-9_-]{1,256}', key))):
        raise RuntimeError(_UNVERIFIED_SHARE)
    receipt = _provider_share_request(path + '/permissions?' + urlencode(
        {'supportsAllDrives': 'true', 'fields': 'id,type,role,allowFileDiscovery'}), token, cancel,
        body={'type': 'anyone', 'role': 'reader', 'allowFileDiscovery': False},
        headers={'X-Goog-Drive-Resource-Keys': item + '/' + key} if key else None, writing=True)
    if (isinstance(receipt.get('id'), str) and receipt['id'] and receipt.get('type') == 'anyone'
            and receipt.get('role') == 'reader' and receipt.get('allowFileDiscovery') is False):
        arguments = {'id': item}
        if key:
            arguments['resourcekey'] = key
        return 'https://drive.google.com/open?' + urlencode(arguments)


def _onedrive_share(section, item, directory, token, cancel):
    drive = section.get('drive_id', '')
    if '#' in item:
        owner, _, item = item.partition('#')
        if not _same_drive_id(drive, owner):
            raise RuntimeError(_UNVERIFIED_SHARE)
    if not all(re.fullmatch(r'[A-Za-z0-9._!~-]{1,1024}', value) for value in (drive, item)):
        raise RuntimeError(_UNVERIFIED_SHARE)
    path = _GRAPH + quote(drive, safe='') + '/items/' + quote(item, safe='')
    info = _provider_share_request(path + '?' + urlencode(
        {'$select': 'id,folder,file,parentReference,remoteItem,root,deleted'}), token, cancel)
    parent = info.get('parentReference')
    if (info.get('id') != item or not isinstance(info.get('folder' if directory else 'file'), dict)
            or any(info.get(key) is not None for key in ('remoteItem', 'root', 'deleted'))
            or not isinstance(parent, dict) or not _same_drive_id(drive, parent.get('driveId'))):
        raise RuntimeError(_UNVERIFIED_SHARE)
    receipt = _provider_share_request(path + '/createLink', token, cancel,
        body={'type': 'view', 'scope': 'anonymous', 'retainInheritedPermissions': True}, writing=True)
    link = receipt.get('link')
    if (isinstance(link, dict) and link.get('type') == 'view' and link.get('scope') == 'anonymous'
            and receipt.get('hasPassword') is not True):
        return _trusted_link(link.get('webUrl'), 'onedrive')


def _dropbox_share(section, item, directory, token, cancel):
    if not re.fullmatch(r'id:[A-Za-z0-9_-]{1,512}', item):
        raise RuntimeError(_UNVERIFIED_SHARE)
    namespace = section.get('root_namespace', '')
    if namespace and not re.fullmatch(r'[0-9]{1,32}', namespace):
        raise RuntimeError(_UNVERIFIED_SHARE)
    headers = {'Dropbox-API-Path-Root': json.dumps({'.tag': 'namespace_id', 'namespace_id': namespace})} if namespace else None

    def confirmed_link(row):
        if not isinstance(row, dict) or row.get('id') != item or row.get('.tag') != ('folder' if directory else 'file'):
            return None
        permissions = row.get('link_permissions')
        if not isinstance(permissions, dict) or permissions.get('require_password') is True:
            return None
        audience = permissions.get('effective_audience') or permissions.get('resolved_visibility')
        access = permissions.get('link_access_level')
        if audience == {'.tag': 'public'} and access == {'.tag': 'viewer'}:
            return _trusted_link(row.get('url'), 'dropbox')
        return None

    try:
        receipt = _provider_share_request(_DROPBOX + 'create_shared_link_with_settings', token, cancel,
            body={'path': item, 'settings': {'audience': 'public', 'access': 'viewer'}},
            headers=headers, writing=True, existing_link=True)
        return confirmed_link(receipt)
    except _ExistingDropboxLink:
        existing = _provider_share_request(_DROPBOX + 'list_shared_links', token, cancel,
            body={'path': item, 'direct_only': True}, headers=headers)
        rows = existing.get('links')
        if existing.get('has_more') is False and isinstance(rows, list):
            links = [link for row in rows if (link := confirmed_link(row))]
            if len(links) == 1:
                return links[0]


def share_selected(main, selection, cancel):
    from .cloud_trash import read_verified_profile

    section = read_verified_profile(main, selection, cancel)
    kind = selection.profile['kind']
    if (any(section.get(key) for key in ('impersonate', 'service_account_file', 'service_account_credentials',
                                         'tenant_url', 'endpoint'))
            or section.get('client_credentials', 'false').casefold() not in ('false', '0', '')
            or kind == 'onedrive' and section.get('region', 'global') != 'global'):
        raise RuntimeError(_UNVERIFIED_SHARE)
    try:
        token = json.loads(section['token'])['access_token']
        if not isinstance(token, str) or not re.fullmatch(r'[!-~]{1,16384}', token):
            raise ValueError()
    except (KeyError, ValueError, TypeError):
        raise share_command_error('HTTP 401') from None
    item, directory = selection.version[:2]
    if kind == 'drive':
        link = _google_share(item, directory, token, cancel)
    elif kind == 'onedrive':
        link = _onedrive_share(section, item, directory, token, cancel)
    elif kind == 'dropbox':
        link = _dropbox_share(section, item, directory, token, cancel)
    else:
        raise RuntimeError(_UNVERIFIED_SHARE)
    if not link:
        raise ShareOutcomeUnknown('Der Dienst hat keinen gültigen öffentlichen Leselink bestätigt.',
                                  'The provider did not confirm a valid public read-only link.')
    return link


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


def _share_ui_error(error, german):
    message, separator, english = str(error).partition(' / ')
    return message if german or not separator else english


class ShareDialog(QDialog):
    def __init__(self, main, profile, relative, entry, *, selection=None):
        super().__init__(main)
        self.main, self.profile, self.relative = main, profile, relative
        self.selection = selection
        self.cancel = threading.Event()
        self.closed = False
        self.german = main.language == 'de'
        de = self.german
        self.setWindowTitle('Teilen mit Link' if de else 'Share with link')
        self.resize(620, 240)
        layout = QVBoxLayout(self)
        title = QLabel(f'{profile.get("name", profile.get("label", "Cloud"))} · {entry.name}')
        title.setTextFormat(Qt.PlainText)
        title.setWordWrap(True)
        layout.addWidget(title)
        subject = ('diesen Ordner und seinen Inhalt' if entry.directory else 'diese Datei') if de else (
            'this folder and its contents' if entry.directory else 'this file')
        self.message = QLabel(
            f'Jede Person mit dem Link kann {subject} lesen. OpenCommander setzt kein Ablaufdatum. '
            'Freigaben lassen sich auf der Website des Anbieters verwalten.' if de else
            f'Anyone with the link can read {subject}. OpenCommander does not set an expiry date. '
            'Manage sharing on the provider website.')
        self.message.setWordWrap(True)
        self.message.setTextFormat(Qt.PlainText)
        layout.addWidget(self.message)
        self.progress = QProgressBar()
        self.progress.setRange(0, 0)
        self.progress.hide()
        layout.addWidget(self.progress)
        self.url = QLineEdit()
        self.url.setReadOnly(True)
        self.url.setPlaceholderText('Freigabelink' if de else 'Share link')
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
        self.close_button = QPushButton('Abbrechen' if de else 'Cancel')
        self.close_button.clicked.connect(self.reject)
        row.addWidget(self.close_button)
        layout.addLayout(row)

    def start(self):
        from .ui import Task
        if self.closed or not self.create.isEnabled():
            return
        self.create.setEnabled(False)
        self.progress.show()
        self.message.setText('Freigabelink wird erstellt. Beim Abbrechen kann eine bereits angelegte Freigabe bestehen bleiben.'
                             if self.german else
                             'Creating share link. Cancelling may leave a share that the provider has already created.')
        task = Task(lambda: share_selected(self.main, self.selection, self.cancel) if self.selection else
                    share_link(self.main, self.profile, self.relative, self.cancel))
        def done(link, error):
            if self.closed or self.main.closing:
                return
            self.progress.hide()
            self.close_button.setText('Schließen' if self.german else 'Close')
            self.create.setEnabled(bool(error) and not isinstance(error, ShareOutcomeUnknown))
            self.message.setText(_share_ui_error(error, self.german) if error else
                                 ('Freigabelink bereit. Jede Person mit dem Link hat Lesezugriff.' if self.german else
                                  'Share link ready. Anyone with the link has read access.'))
            if not error:
                self.url.setText(link)
                self.copy.setEnabled(True)
                self.open.setEnabled(True)
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task)

    def done(self, result):
        interrupted = (result == QDialog.Rejected and not self.closed
                       and not self.progress.isHidden() and not self.main.closing)
        self.closed = True
        self.cancel.set()
        super().done(result)
        if not interrupted or self.main.closing:
            return
        title = 'Freigabe abgebrochen' if self.german else 'Sharing cancelled'
        message = ('Der Link kann beim Anbieter weiterhin aktiv sein. Prüfe die Freigaben auf der Website '
                   'des Anbieters und widerrufe den Link bei Bedarf.' if self.german else
                   'The link may still be active at the provider. Check sharing on the provider website '
                   'and revoke the link if needed.')
        self.main.status.setText(
            'Freigabe abgebrochen. Bereits erstellte Links beim Anbieter prüfen und bei Bedarf widerrufen.'
            if self.german else
            'Sharing cancelled. Check the provider and revoke any link it has already created if needed.')
        if os.name == 'nt':
            notice = QMessageBox(QMessageBox.Warning, title, message, QMessageBox.Ok, self.main)
            notice.setObjectName('cloudShareCancellationNotice')
            notice.setTextFormat(Qt.PlainText)
            notice.setAttribute(Qt.WA_DeleteOnClose)
            notice.open()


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
    pinned = True
    if os.name == 'nt':
        from .cloud_trash import has_provider_identity
        pinned = not profile.get('external') and has_provider_identity(entries[0])
        if supported and not profile.get('external'):
            share.setVisible(len(entries) == 1 and (not relative or pinned))
    share.setEnabled(supported and pinned and len(entries) == 1 and bool(relative) and not main.closing)
    if not supported:
        share.setToolTip('Freigaben auf der Website des Anbieters verwalten.' if de else 'Manage sharing on the provider website.')
    elif len(entries) != 1:
        share.setToolTip('Eine Datei oder einen Ordner auswählen.' if de else 'Select one file or folder.')
    elif not pinned:
        share.setToolTip(_share_ui_error(_UNVERIFIED_SHARE, de))

    def share_selection():
        if os.name == 'nt':
            from .cloud_trash import select
            from .operations import SafetyError
            try:
                selection = select(main, entries[0])
            except SafetyError as error:
                main.status.setText(_share_ui_error(error, de))
                return
        else:
            selection = None
        ShareDialog(main, profile, relative, entries[0], selection=selection).exec()

    share.triggered.connect(share_selection)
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
