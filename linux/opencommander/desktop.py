"""Opt-in default file manager and local forwarding to the running window."""
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import time

from PySide6.QtCore import QLockFile, QSettings, QStandardPaths, Qt, QUrl
from PySide6.QtNetwork import QLocalServer, QLocalSocket
from PySide6.QtWidgets import QDialog, QLabel, QMessageBox, QPushButton, QVBoxLayout
from .platform_support import host_environment


DESKTOP_ID = 'opencommander.desktop'
DIRECTORY_TYPE = 'inode/directory'
PREVIOUS_HANDLER = 'previous_directory_handler'


def folder_argument(value):
    if not isinstance(value, str) or not value or '\0' in value:
        raise ValueError('Invalid folder path.')
    if value.lower().startswith('file:'):
        url = QUrl(value, QUrl.StrictMode)
        if (not url.isValid() or not url.isLocalFile() or url.hasQuery() or url.hasFragment() or
                url.userInfo() or url.port() != -1 or (os.name != 'nt' and url.host() not in ('', 'localhost'))):
            raise ValueError('Only local folder URLs are supported.')
        if url.host().lower() == 'localhost':
            url.setHost('')
        value = url.toLocalFile()
        if not os.path.isabs(value) or '\0' in value:
            raise ValueError('Folder URLs must use an absolute path.')
    elif not os.path.isabs(value) and '://' in value:
        raise ValueError('Use Connections for network addresses.')
    return Path(os.path.abspath(os.path.expanduser(value)))


def absolute_location_argument(value):
    expanded = os.path.expanduser(value)
    if not expanded.lower().startswith('file:') and not os.path.isabs(expanded):
        raise ValueError('An absolute path is required.')
    return folder_argument(expanded)


def typed_location(value):
    """Parse a folder, archive or virtual archive directory without touching the disk."""
    from .archives import is_archive

    path = absolute_location_argument(value)
    outer, marker, member = value.partition('!/')
    if marker:
        archive = folder_argument(outer)
        if is_archive(archive):
            prefix = PurePosixPath(member)
            if prefix.is_absolute() or '..' in prefix.parts or '\\' in member:
                raise ValueError('Invalid archive path.')
            return path, archive, str(prefix) + '/' if prefix.parts else ''
    return path, path if is_archive(path) else None, ''


def check_typed_path(path, archive, cancel, *, timeout=15):
    from .operations import Cancelled

    request = {'path': str(path), 'archive': str(archive) if archive is not None else None}
    try:
        result = read_only_helper('path_probe', request, cancel, timeout=timeout)
    except Cancelled:
        return 'cancelled'
    except TimeoutError:
        return 'timeout'
    except OSError:
        return 'unavailable'
    return result if result in ('directory', 'archive', 'not_folder', 'missing', 'denied', 'unavailable') else 'unavailable'


def read_only_helper(name, data, cancel, *, timeout, heartbeat=None):
    from .operations import Cancelled
    from .platform_support import helper_command

    if cancel.is_set():
        raise Cancelled('Abgebrochen / Cancelled')
    request = json.dumps(data)
    command = helper_command(name)
    deadline = time.monotonic() + timeout
    progress = heartbeat.stat().st_mtime_ns if heartbeat is not None else None
    process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                               text=True, encoding='utf-8', env=host_environment())
    try:
        while not cancel.is_set():
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError('Dateizugriff antwortet nicht rechtzeitig. / File access timed out.')
            try:
                output, _ = process.communicate(request, timeout=min(0.1, remaining))
            except subprocess.TimeoutExpired:
                request = None
                if heartbeat is not None:
                    current = heartbeat.stat().st_mtime_ns
                    if current != progress:
                        progress = current
                        deadline = time.monotonic() + timeout
                continue
            if cancel.is_set():
                break
            if process.returncode != 0:
                raise OSError('Dateizugriff fehlgeschlagen. / File access failed.')
            try:
                return json.loads(output)
            except ValueError as error:
                raise OSError('Ungültige Antwort beim Dateizugriff. / Invalid file access response.') from error
        raise Cancelled('Abgebrochen / Cancelled')
    finally:
        stop_read_helper(process)


def stop_read_helper(process):
    if process.poll() is None:
        process.kill()
        try:
            process.wait(timeout=0.25)
        except subprocess.TimeoutExpired:
            # A disconnected filesystem can hold a killed process in the
            # kernel. Let Popen reap it once the filesystem returns.
            return
    process.stdin.close()
    process.stdout.close()


def preview_source_stamp(path, cancel, *, remote):
    from .path_probe import preview_file_stamp
    from .platform_support import native_path

    path = native_path(path)
    if not remote:
        return preview_file_stamp(path)
    try:
        return read_only_helper('path_probe', dict(action='file-identity', path=str(path)), cancel, timeout=4)
    except OSError:
        return None


def socket_name(state):
    name = 'opencommander-' + hashlib.sha256(os.fsencode(state.resolve())).hexdigest()[:24]
    if sys.platform != 'linux':
        return name
    # Relative Qt socket names use TMPDIR, which may be too deep for AF_UNIX.
    if os.environ.get('XDG_RUNTIME_DIR'):
        runtime = QStandardPaths.writableLocation(QStandardPaths.RuntimeLocation)
        path = os.path.join(runtime, name)
        if os.path.isabs(path) and len(os.fsencode(path)) < 108:
            return path
    return f'/tmp/{os.getuid()}-{name}'


def forward(name, folder):
    """Return None only when it is safe to retry without opening a folder twice."""
    client = QLocalSocket()
    client.connectToServer(name)
    try:
        if not client.waitForConnected(150):
            return None
        client.write(json.dumps({'folder': str(folder) if folder else None}).encode() + b'\n')
        client.flush()
        deadline = time.monotonic() + 3
        response = bytearray()
        while remaining := max(0, int((deadline - time.monotonic()) * 1000)):
            if client.bytesAvailable() or client.waitForReadyRead(remaining):
                response.extend(bytes(client.readAll()))
                if b'\n' in response:
                    if response == b'RETRY\n':
                        return None
                    return response == b'OK\n'
            else:
                break
        return False
    finally:
        client.abort()


def claim_instance(lock, name, folder, *, wait_seconds=5):
    """Distinguish startup and shutdown gaps from a refused folder request."""
    deadline = time.monotonic() + wait_seconds
    while True:
        if lock.tryLock(0):
            return 'primary'
        if lock.error() != QLockFile.LockFailedError:
            return 'failed'
        received = forward(name, folder)
        if received is not None:
            return 'forwarded' if received else 'failed'
        if time.monotonic() >= deadline:
            return 'failed'
        time.sleep(.05)


def listen(window, name):
    QLocalServer.removeServer(name)  # Caller already holds the profile lock.
    server = QLocalServer(window)
    server.setSocketOptions(QLocalServer.UserAccessOption)
    def connected():
        while server.hasPendingConnections():
            client = server.nextPendingConnection()
            buffer = bytearray()
            def read(client=client, buffer=buffer):
                buffer.extend(bytes(client.readAll()))
                if len(buffer) > 65536:
                    client.disconnectFromServer()
                    return
                if b'\n' not in buffer:
                    return
                try:
                    request = json.loads(buffer.split(b'\n')[0])
                    if window.closing:
                        client.write(b'RETRY\n')
                        client.disconnectFromServer()
                        return
                    folder = request.get('folder')
                    if folder is not None:
                        window.active.navigate(folder_argument(folder))
                    if window.isMinimized():
                        window.setWindowState(window.windowState() & ~Qt.WindowMinimized)
                    window.show()
                    window.raise_()
                    window.activateWindow()
                    client.write(b'OK\n')
                    client.flush()
                except (OSError, ValueError, TypeError, AttributeError):
                    client.write(b'ERROR\n')
                client.disconnectFromServer()
            client.readyRead.connect(read)
            client.disconnected.connect(client.deleteLater)
            if client.bytesAvailable():
                read()
    server.newConnection.connect(connected)
    if not server.listen(name):
        raise RuntimeError(server.errorString())
    return server


def directory_handler():
    # GIO uses the desktop association lookup, including valid quoted launchers.
    query = ['/usr/bin/python3', '-c',
             'from gi.repository import Gio; '
             'app = Gio.AppInfo.get_default_for_type("inode/directory", False); '
             'print(app.get_id() if app and app.get_id() else "")']
    options = dict(check=True, timeout=7, env=host_environment(), capture_output=True, text=True)
    try:
        result = subprocess.run(query, **options)
    except (OSError, subprocess.SubprocessError):
        result = subprocess.run(['xdg-mime', 'query', 'default', DIRECTORY_TYPE], **options)
    return result.stdout.strip()


def valid_desktop_id(value):
    return isinstance(value, str) and re.fullmatch(r'[A-Za-z0-9_][A-Za-z0-9_.-]*\.desktop', value) is not None


def manager_task(window, work, finished):
    from .ui import Task

    task = Task(work)
    task.signals.result.connect(finished, Qt.QueuedConnection)
    window.start_background(task)


def change_directory_handler(window, *, restore=False, finished):
    if window.closing or getattr(window, 'default_manager_pending', False):
        return False
    settings = window.settings
    de = window.language == 'de'
    desired = settings.value(PREVIOUS_HANDLER, '') if restore else DESKTOP_ID
    if restore and (not valid_desktop_id(desired) or desired == DESKTOP_ID):
        return False
    window.default_manager_pending = True

    def complete(value, error):
        window.default_manager_pending = False
        if not error:
            settings.setValue('default_manager_prompted', True)
            if restore:
                settings.remove(PREVIOUS_HANDLER)
            settings.sync()
        if not window.closing:
            finished(value, error)

    def choose(current, error):
        if window.closing:
            window.default_manager_pending = False
            return
        if error:
            complete(current, error)
            return
        if restore and current != DESKTOP_ID:
            complete(current, RuntimeError('Die Standardzuordnung wurde ausserhalb der App geändert.' if de else
                                           'The default was changed outside OpenCommander.'))
            return
        if current == desired:
            complete(current, None)
            return
        if not restore:
            settings.setValue(PREVIOUS_HANDLER, current if valid_desktop_id(current) else '')
            settings.sync()
            if settings.status() != QSettings.NoError:
                complete(current, RuntimeError('Der vorherige Standard konnte nicht gespeichert werden.' if de else
                                               'The previous default could not be saved.'))
                return

        def apply():
            if directory_handler() != current:
                raise RuntimeError('Die Standardzuordnung hat sich inzwischen geändert.' if de else
                                   'The default folder application has since changed.')
            subprocess.run(['xdg-mime', 'default', desired, DIRECTORY_TYPE], check=True, timeout=7,
                           env=host_environment(), capture_output=True)
            if directory_handler() != desired:
                raise RuntimeError('Der Desktop hat die Zuordnung nicht übernommen.' if de else
                                   'The desktop did not apply the folder association.')
            return desired

        manager_task(window, apply, complete)

    def inspect():
        if not restore:
            data = Path(os.environ.get('XDG_DATA_HOME', ''))
            if not data.is_absolute():
                data = Path.home() / '.local/share'
            if not (data / 'applications' / DESKTOP_ID).is_file():
                raise RuntimeError('Bitte zuerst install-local.sh im Anwendungspaket ausführen.' if de else
                                   'Run install-local.sh in the application package first.')
        return directory_handler()

    manager_task(window, inspect, choose)
    return True


class DefaultManagerDialog(QDialog):
    def __init__(self, window):
        super().__init__(window)
        self.window = window
        self.query_pending = False
        self.current = None
        layout = QVBoxLayout(self)
        self.status = QLabel()
        self.status.setTextFormat(Qt.PlainText)
        self.status.setWordWrap(True)
        layout.addWidget(self.status)
        self.message = QLabel()
        self.message.setTextFormat(Qt.PlainText)
        self.message.setWordWrap(True)
        layout.addWidget(self.message)
        self.enable = QPushButton()
        self.restore = QPushButton()
        self.close_button = QPushButton()
        for button in (self.enable, self.restore, self.close_button):
            layout.addWidget(button)
        self.enable.clicked.connect(lambda: self.change(False))
        self.restore.clicked.connect(lambda: self.change(True))
        self.close_button.clicked.connect(self.close)
        self.resize(445, 200)

    def update_status(self):
        de = self.window.language == 'de'
        self.setWindowTitle('Standard-Dateimanager' if de else 'Default file manager')
        self.enable.setText('OpenCommander als Standard verwenden' if de else 'Make OpenCommander the default')
        self.restore.setText('Vorherigen Standard wiederherstellen' if de else 'Restore previous default')
        self.close_button.setText('Schliessen' if de else 'Close')
        busy = self.query_pending or getattr(self.window, 'default_manager_pending', False)
        active = self.current == DESKTOP_ID
        previous = self.window.settings.value(PREVIOUS_HANDLER, '')
        self.enable.setEnabled(not busy and not active)
        self.restore.setEnabled(not busy and active and valid_desktop_id(previous) and previous != DESKTOP_ID)
        if busy:
            status = 'Ordnerzuordnung wird geprüft …' if de else 'Checking folder association …'
        elif active:
            status = 'OpenCommander öffnet Ordner standardmässig.' if de else 'OpenCommander is the default for folders.'
        elif self.current:
            status = ('Aktueller Standard ist ' if de else 'The current default is ') + self.current
        elif self.current == '':
            status = 'Kein Standard für Ordner gesetzt.' if de else 'No default is set for folders.'
        else:
            status = 'Standard für Ordner konnte nicht ermittelt werden.' if de else 'Could not check the default for folders.'
        self.status.setText(status)

    def refresh(self):
        if self.window.closing:
            return
        if self.query_pending or getattr(self.window, 'default_manager_pending', False):
            self.update_status()
            return
        self.query_pending = True
        self.update_status()

        def done(value, error):
            self.query_pending = False
            self.current = value
            self.message.setText(str(error) if error else '')
            self.update_status()

        manager_task(self.window, directory_handler, done)

    def change(self, restore):
        def done(value, error):
            self.current = value
            self.message.setText(str(error) if error else '')
            self.update_status()
        if change_directory_handler(self.window, restore=restore, finished=done):
            self.message.clear()
            self.update_status()


def show_default_manager(window):
    if window.closing:
        return
    if not hasattr(window, 'default_manager_dialog'):
        window.default_manager_dialog = DefaultManagerDialog(window)
    dialog = window.default_manager_dialog
    dialog.refresh()
    dialog.show()
    dialog.raise_()


def ask_default(window):
    if os.name == 'nt':
        from .windows_shell import ask_default as windows_default
        return windows_default(window)
    settings = window.settings
    if (settings.value('default_manager_prompted', False, type=bool) or
            getattr(window, 'default_manager_pending', False) or window.closing):
        return
    de = window.language == 'de'
    title = 'Standard-Dateimanager' if de else 'Default file manager'
    question = ('OpenCommander als Standard-Dateimanager verwenden?\n\nOrdner werden dann mit OpenCommander geöffnet.'
                if de else 'Use OpenCommander as the default file manager?\n\nFolders will open in OpenCommander.')
    answer = QMessageBox.question(window, title, question,
                                  QMessageBox.Yes | QMessageBox.No, QMessageBox.No)
    if answer == QMessageBox.Yes:
        def done(_, error):
            if error:
                QMessageBox.warning(window, title, str(error))
            if hasattr(window, 'default_manager_dialog'):
                window.default_manager_dialog.refresh()
        change_directory_handler(window, finished=done)
    else:
        settings.setValue('default_manager_prompted', True)
        settings.sync()
