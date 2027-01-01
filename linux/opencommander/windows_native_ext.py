"""Optional standalone WinFsp driver. This module does not start a Linux distribution."""
import ctypes
import json
import os
from pathlib import Path
import subprocess
import sys
import uuid

from PySide6.QtCore import QProcess, Qt, QTimer
from PySide6.QtWidgets import (QCheckBox, QComboBox, QDialog, QFileDialog, QLabel,
                               QMessageBox, QPushButton, QVBoxLayout)


def executable():
    if getattr(sys, 'frozen', False):
        return Path(sys.executable).parent / 'tools' / 'OpenCommanderExt.exe'
    return Path(__file__).resolve().parents[2] / 'windows/build/extnative/OpenCommanderExt.exe'


def partitions():
    # Fixed query only. No drive letters, boot/system volumes or offline partitions.
    script = r"""
    $ErrorActionPreference='Stop'
    $items=Get-Partition | Where-Object {
        $_.GptType -eq '{0fc63daf-8483-4772-8e79-3d69d8477de4}' -and
        !$_.IsSystem -and !$_.IsBoot -and !$_.IsOffline -and
        !$_.DriveLetter -and !($_.AccessPaths | Where-Object {$_ -match '^[A-Za-z]:'})
    } | Select-Object DiskNumber,PartitionNumber,Guid,Size,IsReadOnly
    ConvertTo-Json -InputObject @($items) -Compress
    """
    result = subprocess.run([str(Path(os.environ['SystemRoot']) / 'System32/WindowsPowerShell/v1.0/powershell.exe'),
                             '-NoProfile', '-NonInteractive', '-Command', script], timeout=20, check=True,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, creationflags=subprocess.CREATE_NO_WINDOW)
    return [(f"{int(row['DiskNumber'])}:{int(row['PartitionNumber'])}", '{'+str(uuid.UUID(row['Guid']))+'}',
             int(row['Size']), bool(row['IsReadOnly'])) for row in json.loads(result.stdout)]


def free_drive():
    mask = ctypes.windll.kernel32.GetLogicalDrives()
    return next((c+':' for c in 'RSTUVWXYQPONMLKJIHGFED' if mask and not mask & (1 << (ord(c)-65))), None)


def launch_volume(owner, mode, source, drive, guid):
    # ShellExecute can wait for UAC. Never block Qt's event loop on it.
    import pythoncom
    pythoncom.CoInitializeEx(pythoncom.COINIT_APARTMENTTHREADED)
    try:
        shell = ctypes.WinDLL('shell32').ShellExecuteW
        shell.argtypes = [ctypes.c_void_p, ctypes.c_wchar_p, ctypes.c_wchar_p, ctypes.c_wchar_p,
                          ctypes.c_wchar_p, ctypes.c_int]
        shell.restype = ctypes.c_void_p
        args = subprocess.list2cmdline([mode, 'volume', source, drive, guid])
        result = shell(owner, 'runas', str(executable()), args, str(executable().parent), 1)
        return (result or 0) > 32
    finally:
        pythoncom.CoUninitialize()


class NativeExtDialog(QDialog):
    def __init__(self, main, translate):
        super().__init__(main)
        self.main = main
        t = self.t = translate
        self.setWindowTitle(t('Linux-Laufwerke · Windows', 'Linux drives · Windows'))
        self.resize(540, 320)
        self.process = QProcess(self)
        self.process.readyReadStandardOutput.connect(self.output)
        self.process.finished.connect(self.driver_exited)
        self.process.errorOccurred.connect(self.error)
        self.launching = None
        self.drive = None
        self.ready = False
        self.retry = 0
        self.scanning = False
        layout = QVBoxLayout(self)
        note = QLabel(t('Direkt mit WinFsp · ext2, ext3, ext4. Nur eigene, vertrauenswürdige Datenträger verwenden. '
                        'Linux muss vollständig heruntergefahren sein. Vor dem Schreiben eine aktuelle Sicherung anlegen.',
                        'Direct access via WinFsp · ext2, ext3, ext4. Use trusted media only. Shut Linux down fully. '
                        'Keep a current backup before writing.'))
        note.setWordWrap(True)
        layout.addWidget(note)
        credit = QLabel('<a href="https://github.com/winfsp/winfsp">WinFsp - Windows File System Proxy</a>, '
                        'Copyright (C) Bill Zissimopoulos')
        credit.setOpenExternalLinks(True)
        credit.setWordWrap(True)
        layout.addWidget(credit)
        self.sources = QComboBox()
        layout.addWidget(self.sources)
        self.scan = QPushButton(t('Linux-Partitionen suchen', 'Scan Linux partitions'))
        self.scan.clicked.connect(self.discover)
        layout.addWidget(self.scan)
        self.pick = QPushButton(t('Dateisystemabbild auswählen …', 'Select file system image …'))
        self.pick.clicked.connect(self.choose)
        layout.addWidget(self.pick)
        self.write = QCheckBox(t('Schreiben erlauben (experimentell)', 'Allow writes (experimental)'))
        self.sources.currentIndexChanged.connect(self.changed)
        layout.addWidget(self.write)
        self.start = QPushButton(t('Einbinden', 'Mount'))
        self.start.clicked.connect(self.mount)
        layout.addWidget(self.start)
        self.stop = QPushButton(t('Abbild sicher aushängen', 'Safely unmount image'))
        self.stop.clicked.connect(self.unmount)
        layout.addWidget(self.stop)
        self.status = QLabel()
        self.status.setWordWrap(True)
        self.status.setTextFormat(Qt.PlainText)
        layout.addWidget(self.status)
        self.changed()

    def changed(self):
        self.write.setChecked(False)
        self.controls()

    def controls(self):
        row = self.sources.currentData()
        idle = not self.drive and not self.scanning and not self.launching
        for item in self.scan, self.pick, self.sources:
            item.setEnabled(idle)
        self.start.setEnabled(bool(idle and row))
        self.write.setEnabled(bool(idle and row and not row[3]))
        self.stop.setEnabled(self.ready and not self.retry)

    def discover(self):
        from .ui import Task
        self.scanning = True
        self.sources.clear()
        self.sources.setToolTip('')
        self.controls()
        self.status.setText(self.t('Suche läuft …', 'Scanning …'))
        task = Task(partitions)
        task.signals.result.connect(self.found, Qt.QueuedConnection)
        self.main.start_background(task)

    def found(self, rows, error):
        t = self.t
        self.scanning = False
        for key, guid, size, ro in rows or []:
            self.sources.addItem(f'Linux GPT {key} · {size / 2**30:.1f} GiB', (key, guid, size, ro))
        self.controls()
        self.status.setText(t('Suche fehlgeschlagen.', 'Scan failed.') if error else
                            t('Keine freie Linux-GPT-Partition gefunden.', 'No available Linux GPT partition found.')
                            if not rows else t('Datenträger:Partition · Das Dateisystem wird beim Einbinden geprüft. '
                                               'Windows fragt vor dem Gerätezugriff nach Administratorrechten.',
                                               'Disk:partition · The file system is checked at mount time. '
                                               'Windows asks for administrator rights before device access.'))

    def choose(self):
        path, _ = QFileDialog.getOpenFileName(self, self.windowTitle(), '', 'ext (*.img)')
        if path:
            self.sources.clear()
            self.sources.addItem(Path(path).name, (str(Path(path)), None, 0, False))
            self.sources.setToolTip(path)
            self.status.clear()

    def mount(self):
        t = self.t
        if self.drive or self.scanning or self.launching or not self.sources.currentData():
            return
        source, guid, _, ro = self.sources.currentData()
        drive = free_drive()
        if not drive or not executable().is_file():
            self.status.setText(t('Treiber fehlt oder kein Laufwerksbuchstabe frei.',
                                  'Driver missing or no available drive letter.'))
            return
        rw = not ro and self.write.isChecked()
        if rw and QMessageBox.warning(self, self.windowTitle(),
                t('Schreibzugriff kann Daten verändern. Sicherung vorhanden und Linux heruntergefahren?',
                  'Writing can change data. Is your backup current and Linux shut down?') + '\n' + source,
                QMessageBox.Yes | QMessageBox.No, QMessageBox.No) != QMessageBox.Yes:
            return
        mode = 'rw' if rw else 'ro'
        if guid:
            # Only the separate partition host elevates. It validates the GPT ID and
            # owns the consent, status and unmount dialogs independently of Qt.
            from .ui import Task
            owner = int(self.winId())
            self.launching = drive
            self.changed()
            self.status.setText(t('Warte auf Windows-Bestätigung …', 'Waiting for Windows approval …'))
            task = Task(lambda: launch_volume(owner, mode, source, drive, guid))
            task.signals.result.connect(self.launch_result, Qt.QueuedConnection)
            self.main.start_background(task)
            return
        self.drive = drive
        self.controls()
        self.status.setText(t('Abbild wird geprüft …', 'Checking image …'))
        self.process.start(str(executable()), [mode, 'image', source, drive])

    def launch_result(self, accepted, error):
        drive, self.launching = self.launching, None
        t = self.t
        self.status.setText((t('Treiber gestartet. Nach Bestätigung unter Verbindungen öffnen. '
                               'Zum Aushängen das Treiberfenster verwenden.',
                               'Driver started. After confirmation, open in Connections. '
                               'Use the driver window to unmount.') + ' ' + drive)
                            if accepted else t('Start abgebrochen.', 'Launch cancelled.'))
        self.changed()

    def output(self):
        while self.process.canReadLine():
            message = bytes(self.process.readLine()).strip()
            if message == b'READY':
                self.ready = True
                self.status.setText(self.drive + self.t(' eingebunden', ' mounted'))
                self.controls()
                self.hide()
                self.main.connection_opened(Path(self.drive + '\\'))
            elif message == b'BUSY':
                if self.retry < 12:
                    self.retry += 1
                    QTimer.singleShot(250, self.request_stop)
                else:
                    self.retry = 0
                    self.status.setText(self.t('Laufwerk belegt. Dateien und Ordner schliessen.',
                                               'Drive busy. Close files and folders.'))
                    self.controls()

    def unmount(self):
        if self.main.busy or any(p.directory.drive.upper() == self.drive for p in self.main.panes):
            self.status.setText(self.t('Aufträge abschliessen und in beiden Bereichen das Laufwerk verlassen.',
                                       'Finish transfers and leave the drive in both panes.'))
            return
        self.retry = 1
        self.controls()
        self.request_stop()

    def request_stop(self):
        if self.ready and self.retry:
            self.process.write(b'stop\n')

    def error(self, error):
        if error == QProcess.FailedToStart:
            self.driver_exited(1)

    def driver_exited(self, code, *args):
        t = self.t
        self.drive = None
        self.ready = False
        self.retry = 0
        self.changed()
        messages = {
            0: t('Abbild ausgehängt.', 'Image unmounted.'),
            3: t('Laufwerksbuchstabe belegt.', 'Drive letter in use.'),
            4: t('Abbild belegt oder nicht zugänglich.', 'Image in use or inaccessible.'),
            6: t('Kein unterstütztes, sauber ausgehängtes ext-Dateisystem.', 'Unsupported or unclean ext file system.'),
            7: t('WinFsp fehlt oder konnte nicht geladen werden.', 'WinFsp missing or unavailable.'),
            9: t('Schreibfehler. Dateisystem unter Linux prüfen.', 'Write failure. Check the file system in Linux.'),
        }
        self.status.setText(messages.get(code, t('Treiberfehler', 'Driver failure') + f' ({code})'))
        if code:
            self.show()
        self.main.scan_integrations()
