"""File clipboard offers for host file managers and versioned cloud selections."""
from dataclasses import dataclass, field
import os
from pathlib import Path
import shutil
from threading import Event
from uuid import uuid4

from PySide6.QtCore import QObject, QMimeData, QTimer, Qt, QUrl
from PySide6.QtWidgets import QApplication

from . import cloud_exports, dropbox_exports, google_documents
from .archives import DRAG_EXPORT_LIFETIME
from .operations import Cancelled, SafetyError


DRIVE_OFFER = 'application/x-opencommander-drive-selection'


def file_mime(paths, move):
    mime = QMimeData()
    urls = [QUrl.fromLocalFile(str(path)) for path in paths]
    mime.setUrls(urls)
    verb = 'cut' if move else 'copy'
    mime.setData('x-special/gnome-copied-files',
                 (verb + '\n' + '\n'.join(url.toString(QUrl.FullyEncoded) for url in urls)).encode())
    mime.setData('application/x-kde-cutselection', b'1' if move else b'0')
    if os.name == 'nt':
        mime.setData('application/x-qt-windows-mime;value="Preferred DropEffect"',
                     (2 if move else 1).to_bytes(4, 'little'))
    return mime


@dataclass
class DriveOffer:
    entries: tuple
    move: bool
    cloud_sources: dict
    token: bytes = field(default_factory=lambda: uuid4().bytes)
    cancel: Event = field(default_factory=Event)
    export_directory: Path | None = None


class DriveClipboard(QObject):
    def __init__(self, window):
        super().__init__(window)
        self.window = window
        self.clipboard = QApplication.clipboard()
        self.offer = None
        self.clipboard.dataChanged.connect(self.selection_changed)

    def match(self, mime):
        offer = self.offer
        if offer is not None and mime is not None and bytes(mime.data(DRIVE_OFFER)) == offer.token:
            return offer
        return None

    def selection_changed(self):
        if self.offer is not None and self.match(self.clipboard.mimeData()) is None:
            self.release()

    def release(self):
        offer, self.offer = self.offer, None
        if offer is None:
            return
        offer.cancel.set()
        if offer.export_directory is not None and not self.window.closing:
            directory = offer.export_directory
            QTimer.singleShot(DRAG_EXPORT_LIFETIME * 1000, self, lambda: self.remove(directory))

    def remove(self, directory):
        from .ui import Task

        self.window.start_background(Task(lambda: shutil.rmtree(directory, ignore_errors=True)))

    def write(self, entries, move, indices, cloud_sources):
        from .ui import Task

        window = self.window
        has_dropbox_export = any(dropbox_exports.is_export(version['scope'], version['stamp'])
                                 for version in cloud_sources.values())
        if move and has_dropbox_export:
            window.status.setText(dropbox_exports.COPY_REQUIRED)
            return
        try:
            selections = google_documents.desktop_selections(window, entries, indices)
        except SafetyError as error:
            window.status.setText(str(error))
            return
        self.release()
        offer = self.offer = DriveOffer(tuple(entries), move, cloud_sources)
        materialize = bool(indices or has_dropbox_export)
        mime = QMimeData() if materialize else file_mime([entry.path for entry in entries], move)
        mime.setData(DRIVE_OFFER, offer.token)
        self.clipboard.setMimeData(mime)
        if not materialize:
            window.status.setText(window.tr_key('cut' if move else 'clipboard'))
            return
        if move:
            window.status.setText('In OpenCommander zum Verschieben ausgewählt.' if window.language == 'de' else
                                  'Ready to move within OpenCommander.')
            return

        def check():
            if offer.cancel.is_set():
                raise Cancelled('Cancelled')

        def done(result, error):
            if window.closing or self.match(self.clipboard.mimeData()) is not offer:
                if result is not None:
                    self.remove(result[0])
                return
            if error:
                window.status.setText(str(error))
                return
            offer.export_directory, paths = result
            mime = file_mime(paths, False)
            mime.setData(DRIVE_OFFER, offer.token)
            self.clipboard.setMimeData(mime)
            if not window.busy:
                window.status.setText(window.tr_key('clipboard'))

        cache = window.state_dir / 'drive-clipboard-exports'
        def prepare():
            if has_dropbox_export:
                return cloud_exports.prepare_desktop_exports(cache, offer.entries, selections, cloud_sources, offer.cancel, check)
            return google_documents.prepare_desktop_exports(cache, offer.entries, selections, offer.cancel, check)

        task = Task(prepare)
        task.signals.result.connect(done, Qt.QueuedConnection)
        window.status.setText('Cloud-Exporte für die Zwischenablage werden vorbereitet …' if window.language == 'de' else
                              'Preparing cloud exports for the clipboard …')
        window.start_background(task)
