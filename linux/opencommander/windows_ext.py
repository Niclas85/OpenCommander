"""User-selected ext volumes exposed by WSL. Never attach a raw disk."""
from dataclasses import dataclass
import os
from pathlib import Path
import re
import subprocess

from PySide6.QtCore import Qt
from PySide6.QtGui import QDesktopServices
from PySide6.QtCore import QUrl
from PySide6.QtWidgets import QComboBox, QDialog, QDialogButtonBox, QLabel, QListWidget, QPushButton, QVBoxLayout


@dataclass(frozen=True)
class Volume:
    distro: str
    mount_id: str
    device: str
    target: str
    filesystem: str
    readonly: bool

    @property
    def path(self):
        return Path(r'\\wsl.localhost' + '\\' + self.distro + self.target.replace('/', '\\'))


def valid_name(name):
    return bool(re.fullmatch(r'[\w][\w .-]*', name)) and not name.endswith((' ', '.'))


def command(*args):
    exe = Path(os.environ['SystemRoot']) / 'System32' / 'wsl.exe'
    return subprocess.run([str(exe), *args], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, creationflags=subprocess.CREATE_NO_WINDOW,
                          timeout=15, check=True).stdout


def distributions():
    data = command('--list', '--quiet')
    names = data.decode('utf-16-le' if b'\0' in data else 'utf-8').lstrip('\ufeff').splitlines()
    return [name for name in names if valid_name(name) and not name.startswith('docker-desktop')]


def parse_mounts(distro, text):
    if not valid_name(distro):
        raise ValueError('Invalid distribution')
    result = []
    for line in text.splitlines():
        fields, _, details = line.partition(' - ')
        left, right = fields.split(), details.split()
        if len(left) < 6 or len(right) < 3 or right[0] not in ('ext2', 'ext3', 'ext4'):
            continue
        target = left[4].replace(r'\040', ' ')
        if left[3] != '/' or not target.startswith('/') or target.startswith('/mnt/wslg/'):
            continue
        if target != '/' and any(part in ('', '.', '..') or part.endswith((' ', '.'))
                                 or re.search(r'[\\:*?"<>|]', part) or not part.isprintable()
                                 for part in target[1:].split('/')):
            continue
        flags = [left[5].split(','), right[2].split(',')]
        readonly = any('ro' in options or 'rw' not in options for options in flags)
        result.append(Volume(distro, left[0], left[2], target, right[0], readonly))
    return sorted(result, key=lambda item: (item.target == '/', item.target))


def volumes(distro):
    if not valid_name(distro):
        raise ValueError('Invalid distribution')
    data = command('--distribution', distro, '--exec', '/bin/cat', '/proc/self/mountinfo')
    return parse_mounts(distro, data.decode('utf-8', errors='surrogateescape'))


class LinuxVolumes(QDialog):
    def __init__(self, parent):
        super().__init__(parent)
        self.main = parent.main
        t = self.t = parent.t
        self.setWindowTitle(t('Linux-Laufwerke · WSL', 'Linux drives · WSL'))
        self.resize(620, 410)
        layout = QVBoxLayout(self)
        def note(de, en):
            label = QLabel(t(de, en))
            label.setWordWrap(True)
            layout.addWidget(label)
            return label
        note('Wähle eine Distribution. „Suchen“ startet sie bei Bedarf und zeigt eingebundene ext2-, ext3- und ext4-Dateisysteme.',
             'Choose a distribution. Scan starts it if necessary and lists mounted ext2, ext3 and ext4 file systems.')
        self.combo = QComboBox()
        layout.addWidget(self.combo)
        self.scan = QPushButton(t('Laufwerke suchen', 'Scan drives'))
        layout.addWidget(self.scan)
        self.items = QListWidget()
        layout.addWidget(self.items)
        self.status = note('', '')
        self.status.setTextFormat(Qt.PlainText)
        note('Schreiben erfordert Linux-Dateirechte. Die Windows-Systemplatte lässt sich nicht über WSL einbinden. '
             'Bereits unter Windows eingebundene Laufwerke findest du unter „Verbindungen“.',
             'Writing requires Linux file permissions. WSL cannot attach the Windows system disk. '
             'Drives already mounted in Windows appear in Connections.')
        help_button = QPushButton(t('Microsoft-Anleitung zum Einbinden', 'Microsoft mounting guide'))
        help_button.clicked.connect(lambda: QDesktopServices.openUrl(QUrl(
            'https://learn.microsoft.com/windows/wsl/wsl2-mount-disk')))
        layout.addWidget(help_button)
        buttons = QDialogButtonBox()
        self.choose = buttons.addButton(t('Öffnen', 'Open'), QDialogButtonBox.AcceptRole)
        buttons.addButton(t('Schliessen', 'Close'), QDialogButtonBox.RejectRole)
        layout.addWidget(buttons)
        self.rows = []
        self.combo.currentIndexChanged.connect(self.clear)
        self.items.currentRowChanged.connect(lambda row: self.choose.setEnabled(row >= 0))
        self.scan.clicked.connect(self.refresh)
        self.items.itemDoubleClicked.connect(lambda _: self.open_volume())
        buttons.accepted.connect(self.open_volume)
        buttons.rejected.connect(self.reject)
        self.run(distributions, self.populate)

    def clear(self):
        self.rows = []
        self.items.clear()
        self.choose.setEnabled(False)
        self.status.clear()

    def run(self, callback, done):
        from .ui import Task
        self.busy = True
        for widget in (self.combo, self.scan, self.items, self.choose):
            widget.setEnabled(False)
        self.status.setText(self.t('Suche läuft …', 'Scanning …'))
        self.task = Task(callback)
        self.after = done
        self.task.signals.result.connect(self.finished_work, Qt.QueuedConnection)
        self.main.start_background(self.task)

    def finished_work(self, result, error):
        self.busy = False
        if not self.isVisible():
            return
        self.combo.setEnabled(True)
        self.items.setEnabled(True)
        self.scan.setEnabled(True)
        self.status.clear()
        if error:
            self.clear()
            self.status.setText(self.t('WSL nicht erreichbar. Installation und Distribution prüfen.',
                                       'WSL unavailable. Check installation and distribution.'))
        else:
            self.after(result)

    def populate(self, names):
        self.combo.clear()
        self.combo.addItems(names)
        if not names:
            self.status.setText(self.t('Keine WSL-Distribution gefunden.', 'No WSL distribution found.'))

    def refresh(self):
        self.clear()
        name = self.combo.currentText()
        if name:
            self.run(lambda: volumes(name), self.show_volumes)
        else:
            self.run(distributions, self.populate)

    def show_volumes(self, rows):
        self.rows = rows
        for v in rows:
            access = self.t('Schreibgeschützt', 'Read-only') if v.readonly else self.t(
                'Lesen und Schreiben', 'Read and write')
            target = v.target if v.target != '/' else self.t('/ (Distribution)', '/ (distribution)')
            self.items.addItem(f'{v.filesystem}   ·   {target}   ·   {access}')
        if rows:
            self.items.setCurrentRow(0)
        else:
            self.status.setText(self.t('Kein ext-Dateisystem eingebunden.', 'No ext file system mounted.'))

    def open_volume(self):
        row = self.items.currentRow()
        if self.busy or row < 0:
            return
        selected = self.rows[row]
        def check():
            return selected in volumes(selected.distro) and selected.path.is_dir()
        def opened(ok):
            if not ok:
                self.clear()
                self.status.setText(self.t('Laufwerk geändert oder nicht erreichbar. Erneut suchen.',
                                           'Drive changed or unavailable. Scan again.'))
                return
            self.accept()
            self.main.connection_opened(selected.path)
        self.run(check, opened)
