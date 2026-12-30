"""Concurrent durable transfers; controls never wait for provider I/O."""
import os
import sqlite3
import time
from pathlib import Path
from collections import Counter

from PySide6.QtCore import Qt, QEvent, QThreadPool, QTimer
from PySide6.QtGui import QKeySequence, QShortcut
from PySide6.QtWidgets import (QApplication, QWidget, QVBoxLayout, QHBoxLayout, QLabel, QPushButton,
                              QToolButton, QScrollArea, QProgressBar, QButtonGroup, QFrame, QSizePolicy, QComboBox)
from .operations import Cancelled
from .platform_support import has_webdav_unc_root, write_protection_message
from .resumable_copy import (cloud_transfer, completed_provider_move, has_pending_discard, interrupted_cloud_mkdir,
                             interrupted_cloud_publication, interrupted_dropbox_staging, interrupted_local_cloud_move,
                             interrupted_onedrive_progress)
from .transfer_store import TransferStorageFull
from .controls import ElidedLabel
from .formatting import human_duration

COPY_RATE_IDLE_SECONDS = 5.0
TRANSFER_PAGE_SIZE = 50
TRANSFER_FILTERS = (
    ('Alle', 'All', ()),
    ('Aktiv', 'Active', ('queued', 'waiting', 'running', 'pausing', 'cancelling')),
    ('Pausiert', 'Paused', ('paused',)),
    ('Fehler', 'Failed', ('blocked',)),
    ('Abgeschlossen', 'Completed', ('complete', 'cancelled')),
)


def resources(job):
    if job.get('blocked_private_trash'):
        return []
    # Lexical paths plus local symlink aliases. Never resolve inside a provider.
    from .filesystem import remote_location
    def normalized(value):
        path = Path(os.path.abspath(value))
        if os.name == 'nt':
            from .platform_support import canonical_path
            return canonical_path(path)
        prefix = Path(path.anchor)
        parts = path.parts[1:]
        for index, part in enumerate(parts):
            prefix = prefix / part
            if remote_location(prefix):
                return prefix.joinpath(*parts[index+1:])
            if prefix.is_symlink():
                link = prefix.readlink()
                prefix = Path(os.path.abspath(link if link.is_absolute() else prefix.parent / link))
                if remote_location(prefix):
                    return prefix.joinpath(*parts[index+1:])
        return prefix
    sources = [(Path(os.path.abspath(p)), bool(job.get('move'))) for p in job['sources']]
    export = job.get('drive_export')
    if export and export.get('native_move'):
        from .cloud_trash import drive_export_backup
        native = Path(export['selection']['path'])
        sources.extend(((native, True), (drive_export_backup(native, job['id']), True)))
    elif export and not export.get('sha256'):
        sources.append((Path(export['selection']['path']), False))
    targets = [Path(job['directory']) / Path(p).name for p in job['sources']]
    targets += [Path(root['target']) for root in job.get('roots') or [] if root.get('target')]
    if job.get('drive_rename_target'):
        targets.append(Path(job['drive_rename_target']))
    if job.get('drive_rename') and job.get('conflict') == 'replace':
        targets.append(Path(job['directory']) / ('.OpenCommanderDriveReplace-' + job['id']))
    paths = sources + [(p, True) for p in targets]
    return paths + [(normalized(p), write) for p, write in paths]


def conflicts(left, right):
    import re
    def family(path):
        # Keep-both may choose "photo (2).jpg" in the worker. Reserve that
        # filename family too, without statting a destination in the GUI.
        return Path(*(re.sub(r'(?: \([0-9]+\))+(?=\.[^.]+$|$)', '', part) for part in path.parts))
    left = left + [(family(path), write) for path, write in left]
    right = right + [(family(path), write) for path, write in right]
    return any((aw or bw) and (a == b or a in b.parents or b in a.parents)
               for a, aw in left for b, bw in right)


def native_webdav_destination(job):
    if os.name != 'nt':
        return False
    path = Path(job['directory'])
    if has_webdav_unc_root(path):
        return True
    # Use the recorded UNC target even after the drive letter has been disconnected.
    mount = next((guard['mount'] for guard in job.get('guards', ()) if Path(guard['path']) == path), None)
    return bool(mount and mount['filesystem'] == 'smb' and has_webdav_unc_root(mount['device']))


class TransferCard(QFrame):
    def __init__(self, manager, job):
        super().__init__()
        self.manager, self.job = manager, job
        self.setObjectName('historyCard')
        if os.name == 'nt':
            self.setFocusPolicy(Qt.TabFocus)
        self.state = job['status'] if job['status'] != 'running' else 'paused'
        self.metrics = job.get('progress')
        self.started = None
        self.pause_requested_at = None
        self.destination_disconnected = False
        self.previous_elapsed = job.get('elapsed', 0)
        self.rate_sample_bytes = 0
        self.rate_sample_time = None
        self.write_rate = 0
        self.error = job.get('error') or ''
        self.provider_sync_unverified = bool(job.get('provider_sync_unverified'))
        self.blocked_by = ()
        self.reserved = [] if self.state == 'complete' else resources(job)
        self.task = self.engine = None
        self.pending_metrics = None
        layout = QVBoxLayout(self)
        layout.setContentsMargins(8, 3, 8, 3)
        layout.setSpacing(4)
        top = QHBoxLayout()
        self.title = ElidedLabel()
        self.title.setObjectName('transferTitle')
        self.title.setTextFormat(Qt.PlainText)
        self.title.setWordWrap(False)
        top.addWidget(self.title, 1)
        self.progress = QProgressBar()
        self.progress.setTextVisible(False)
        self.progress.setFixedWidth(90)
        top.addWidget(self.progress, 0, Qt.AlignVCenter)
        self.minimize = QToolButton()
        self.minimize.setCheckable(True)
        self.minimize.setToolButtonStyle(Qt.ToolButtonIconOnly)
        top.addWidget(self.minimize)
        self.pause = QPushButton()
        self.resume = QPushButton()
        self.cancel = QPushButton()
        for button in (self.pause, self.resume, self.cancel):
            top.addWidget(button)
        self.pause.clicked.connect(lambda: manager.pause_one(job['id']))
        self.resume.clicked.connect(lambda: manager.resume_one(job['id']))
        self.cancel.clicked.connect(lambda: manager.cancel_one(job['id']))
        layout.addLayout(top)
        self.directory_check = QLabel()
        self.directory_check.setTextFormat(Qt.PlainText)
        self.directory_check.setWordWrap(True)
        layout.addWidget(self.directory_check)
        if job.get('archive'):
            inputs = job['archive']['request']['source']
        elif job.get('drive_export'):
            inputs = job['drive_export']['selection']['path']
        else:
            inputs = ', '.join(job['sources'])
        self.route = QLabel(inputs if job.get('blocked_private_trash') else inputs + ' → ' + job['directory'])
        self.route.setTextFormat(Qt.PlainText)
        self.route.setWordWrap(True)
        self.route.setToolTip(self.route.text())
        layout.addWidget(self.route)
        self.details = QLabel()
        self.details.setTextFormat(Qt.PlainText)
        self.details.setWordWrap(True)
        self.details.setTextInteractionFlags(Qt.TextSelectableByMouse)
        layout.addWidget(self.details)
        # Long cloud paths must wrap within the viewport, rather than forcing
        # the whole card (including its controls) beyond the visible width.
        for label in (self.title, self.directory_check, self.route, self.details):
            policy = label.sizePolicy()
            policy.setHorizontalPolicy(QSizePolicy.Ignored)
            label.setSizePolicy(policy)
            label.setMinimumWidth(0)
        self.copy_details = QPushButton()
        self.copy_details.clicked.connect(self.copy_report)
        layout.addWidget(self.copy_details, 0, Qt.AlignLeft)
        self.minimize.setChecked(manager.window.settings.value(
            'transfer_minimized/' + job['id'], True, type=bool))
        self.minimize.toggled.connect(self.set_minimized)
        self.set_minimized(self.minimize.isChecked(), save=False)
        self.render()

    def focusInEvent(self, event):
        super().focusInEvent(event)
        if os.name == 'nt':
            QTimer.singleShot(0, self, self.reveal_focused_header)

    def reveal_focused_header(self):
        if self.hasFocus() and self.isVisible():
            scroll = self.manager.scroll
            scrollbar = scroll.verticalScrollBar()
            top = self.y()
            header_height = self.minimize.geometry().bottom() + 4
            if top < scrollbar.value() or top + header_height > scrollbar.value() + scroll.viewport().height():
                scrollbar.setValue(top)

    def keyPressEvent(self, event):
        if os.name == 'nt' and event.key() in (Qt.Key_Space, Qt.Key_Return, Qt.Key_Enter) and not event.modifiers():
            self.minimize.click()
            event.accept()
            return
        super().keyPressEvent(event)

    def set_minimized(self, minimized, save=True):
        self.route.setVisible(not minimized)
        self.details.setVisible(not minimized)
        self.copy_details.setVisible(not minimized)
        self.minimize.setArrowType(Qt.DownArrow if minimized else Qt.UpArrow)
        if save:
            self.manager.window.settings.setValue('transfer_minimized/' + self.job['id'], minimized)
        self.render()
        if save:
            self.manager.render()
            if os.name == 'nt' and self.hasFocus():
                QTimer.singleShot(0, self, self.reveal_focused_header)

    def sample_write_rate(self, copied, now, copying):
        if not copying:
            self.rate_sample_time = None
            self.write_rate = 0
            return 0
        previous = self.rate_sample_time
        if previous is None or copied < self.rate_sample_bytes or now - previous >= COPY_RATE_IDLE_SECONDS:
            self.rate_sample_bytes = copied
            self.rate_sample_time = now
            self.write_rate = 0
        elif copied > self.rate_sample_bytes and now > previous:
            self.write_rate = (copied - self.rate_sample_bytes) / (now - previous)
            self.rate_sample_bytes = copied
            self.rate_sample_time = now
        return self.write_rate

    def render(self):
        from .ui import human_size
        if self.pending_metrics and self.pending_metrics[0] is not None:
            self.metrics = self.pending_metrics[0]
        language = self.manager.window.language
        now = time.monotonic()
        run_elapsed = now - self.started if self.started is not None else 0
        directory_check = (self.metrics or {}).get('directory_check') if self.state in ('running', 'pausing', 'cancelling') else None
        directory_wait = int(max(0, now - directory_check['started'])) if directory_check else None
        # Settled cards need no repeated text/layout work. Active elapsed time
        # only changes once per second; fresh metrics still render at 250 ms.
        discard_pending = has_pending_discard(self.job)
        verification_pending = self.job.get('discard_pending') in (
            'provider-folder-publication', 'provider-move-receipt', 'smb-cloud-publication', 'local-cloud-publication')
        waiting_for_rclone = self.state == 'paused' and self.job.get('waiting_for_rclone_destination')
        waiting_for_destination = self.state == 'paused' and (
            self.job.get('waiting_for_smb_destination') or waiting_for_rclone)
        unverified_saved_bytes = self.job.get('smb_unverified_saved_bytes', 0) if self.state == 'blocked' else 0
        render_key = (language, self.manager.window.closing, self.state, self.destination_disconnected,
                      self.error, self.blocked_by, self.provider_sync_unverified,
                      discard_pending, verification_pending, waiting_for_destination, waiting_for_rclone, unverified_saved_bytes,
                      self.minimize.isChecked(), self.metrics, self.previous_elapsed,
                      int(run_elapsed) if self.started is not None else None, directory_wait)
        if getattr(self, '_render_key', None) == render_key:
            return self.details.text()
        self._render_key = render_key
        de = language == 'de'
        directory_text = ''
        if directory_check:
            label = 'Zielordner wird geprüft' if de else 'Checking destination folder'
            waiting = 'Wartezeit' if de else 'Waiting'
            directory_text = f'{label} · {directory_check["path"]} · {waiting} {human_duration(directory_wait, language)}'
        self.directory_check.setText(directory_text)
        self.directory_check.setVisible(bool(directory_text))
        self.copy_details.setText('Details kopieren' if de else 'Copy details')
        self.copy_details.setToolTip('Status und Fehler in die Zwischenablage kopieren. Enthält Quell- und Zielpfade.' if de else
                                    'Copy status and error to the clipboard. Includes source and destination paths.')
        states = {
            'queued': ('Wartend', 'Queued'), 'waiting': ('Wartet auf freien Quell-/Zielpfad', 'Waiting for source/destination'),
            'running': ('Läuft', 'Running'), 'pausing': ('Pause angefordert · warte auf Dateizugriff', 'Pause requested · waiting for file access'),
            'paused': ('Pausiert – gespeichert', 'Paused – saved'),
            'cancelling': ('Abbruch angefordert · warte auf Dateizugriff / Bereinigung', 'Cancel requested · waiting for file access / cleanup'),
            'cancelled': ('Abgebrochen', 'Cancelled'), 'blocked': ('Angehalten – Fehler · Details unten', 'Stopped – error · details below'),
            'complete': ('Abgeschlossen', 'Completed')}
        moving = self.job.get('move') or (self.job.get('drive_export') or {}).get('native_move')
        kind = ('Verschieben' if moving else 'Kopieren') if de else ('Move' if moving else 'Copy')
        name = ', '.join(Path(p).name for p in self.job['sources'])
        state = states[self.state][0 if de else 1]
        if self.destination_disconnected:
            if self.state == 'pausing':
                state = ('Ziel getrennt · warte auf Dateizugriff' if de else
                         'Destination disconnected · waiting for file access')
            elif self.state == 'paused':
                state = ('Pausiert – gespeichert · Ziel erneut verbinden' if de else
                         'Paused – saved · reconnect the destination')
        minimized = self.minimize.isChecked()
        if self.job.get('blocked_private_trash'):
            kind = 'Löschen' if de else 'Delete'
        elif self.job.get('archive'):
            name = Path(self.job['archive']['request']['source']).name
            kind = 'Entpacken' if de else 'Extract'
        elif self.job.get('drive_rename_target') and Path(self.job['sources'][0]).parent == Path(self.job['directory']):
            kind = 'Umbenennen' if de else 'Rename'
            name = f'{name} → {Path(self.job["drive_rename_target"]).name}'
        elif minimized and len(self.job['sources']) > 1:
            name = Path(self.job['sources'][0]).name + f' · {len(self.job["sources"])} ' + ('Elemente' if de else 'items')
        protection = write_protection_message(self.error, german=de)
        if minimized and self.state == 'blocked':
            state = protection or ('Angehalten – Fehler · Details öffnen' if de else 'Stopped – error · open details')
        if discard_pending and self.state == 'blocked':
            if verification_pending:
                state = 'Abbruch ausstehend · Prüfung erforderlich' if de else 'Cancellation pending · verification required'
            else:
                state = 'Abbruch ausstehend · Bereinigung nötig' if de else 'Cancellation pending · cleanup required'
        if waiting_for_destination:
            if discard_pending:
                state = ('Abbruchprüfung ausstehend · Ziellaufwerk erneut verbinden' if de else
                         'Cancellation verification pending · reconnect destination drive')
            else:
                state = 'Pausiert · Ziellaufwerk erneut verbinden' if de else 'Paused · reconnect destination drive'
        waiting_for_upload = self.state == 'running' and (self.metrics or {}).get('phase') == 'waiting_writeback'
        sync_warning = waiting_for_upload or (self.state == 'complete' and self.provider_sync_unverified)
        style_state = 'sync-unverified' if sync_warning else self.state
        if self.title.property('transferState') != style_state:
            self.title.setProperty('transferState', style_state)
            self.title.style().unpolish(self.title)
            self.title.style().polish(self.title)
        self.title.setText(f'{kind} · {name} · {state}')
        self.minimize.setText(('Details' if minimized else 'Minimieren') if de else ('Details' if minimized else 'Minimize'))
        self.minimize.setToolTip(('Details anzeigen' if minimized else 'Kompakt anzeigen – Auftrag läuft weiter') if de else
                                ('Show details' if minimized else 'Show compact view – transfer keeps running'))
        self.minimize.setAccessibleName(self.minimize.toolTip())
        self.pause.setText('Pause')
        self.pause.setToolTip('Stoppt vor dem nächsten Datenblock. Laufender Netzwerkzugriff und Upload-Abschluss müssen noch enden.' if de else
                              'Stops before the next data block. Pending network access and upload finalization must finish first.')
        if verification_pending:
            self.resume.setText('Prüfung fortsetzen' if de else 'Continue verification')
        elif discard_pending:
            self.resume.setText('Bereinigung fortsetzen' if de else 'Continue cleanup')
        else:
            self.resume.setText('Fortsetzen' if de else 'Resume')
        self.cancel.setText('Abbrechen' if de else 'Cancel')
        self.pause.setVisible(self.state in ('running', 'pausing'))
        self.pause.setEnabled(self.state == 'running' and not self.manager.window.closing)
        self.resume.setVisible(self.state in ('paused', 'blocked') and not self.job.get('blocked_private_trash'))
        storage_blocked = self.job['id'] in self.manager.storage_blocked
        self.resume.setEnabled(not self.manager.window.closing and not storage_blocked)
        self.cancel.setVisible(not discard_pending and self.state not in ('complete', 'cancelled'))
        self.cancel.setEnabled(self.state != 'cancelling' and not self.manager.window.closing and not storage_blocked)
        value = self.metrics
        details = state
        # Windows can acknowledge writes before WebClient or WinFsp has
        # stored them at the destination.
        unconfirmed = (value and self.state != 'complete' and value['phase'] != 'planning'
                       and (waiting_for_rclone or native_webdav_destination(self.job)))
        active = self.state in ('running', 'pausing', 'cancelling')
        self.progress.setVisible(not unconfirmed or active)
        if unconfirmed:
            if waiting_for_rclone:
                unknown = 'Zielfortschritt nicht bestätigt' if de else 'Target progress unverified'
            else:
                unknown = 'Serverfortschritt unbekannt' if de else 'Server progress unknown'
            handed = 'An Windows übergeben' if de else 'Handed to Windows'
            elapsed = human_duration(self.previous_elapsed + run_elapsed, language)
            timing = f'{"Zeit insgesamt (aktiv)" if de else "Total active time"} {elapsed}'
            total = '—' if value.get('unknown_size') else human_size(value['bytes_total'])
            details = f'{state} · {unknown}\n{handed}: {human_size(value["bytes_done"])} / {total}\n{timing}\n{value["name"]}'
            if value['phase'] == 'readback':
                checked = human_size(min(value['readback_bytes_checked'], value['readback_bytes_total']))
                check_total = human_size(value['readback_bytes_total'])
                details += f'\n{"Erneut gelesen" if de else "Read back"}: {checked} / {check_total}'
            if minimized:
                self.title.setText(f'{kind} · {name} · {state} · {unknown}')
            if active:
                self.progress.setRange(0, 0)
        elif value:
            count, total = value['bytes_done'], value['bytes_total']
            phase = 'complete' if self.state == 'complete' else value['phase']
            percent = 100 if self.state == 'complete' else min(99, int(count * 100 / total)) if total else min(99, int(value['files_done'] * 100 / value['files_total'])) if value['files_total'] else 0
            by_files = value.get('provider_directory') and value['files_total'] and self.state != 'complete'
            if by_files:
                percent = min(percent, value['files_done'] * 100 // value['files_total'])
            elapsed = self.previous_elapsed + run_elapsed
            self.progress.setRange(0, 0 if phase == 'planning' and self.state == 'running' else 100)
            self.progress.setValue(percent)
            phases = {'planning': ('Dateien und Größe ermitteln', 'Counting files and size'),
                      'resuming': ('Gespeicherten Stand prüfen · kein erneutes Kopieren', 'Checking saved progress · not copying again'),
                      'checking_partial': ('Angefangene Datei prüfen', 'Checking partial file'),
                      'downloading_onedrive': ('OneDrive-Download', 'Downloading from OneDrive'),
                      'readback': ('Kopierdaten erneut lesen', 'Reading back copied data'),
                      'verifying': ('Prüfen und abschließen', 'Verifying and finalizing'),
                      'publishing': ('Zielordner übernehmen', 'Publishing destination'),
                      'flushing': ('Schreiben abschließen', 'Finishing writes'),
                      'uploading': ('Schreiben abschließen / Upload', 'Finishing writes / upload'),
                      'waiting_writeback': ('Warte auf Cloud-Upload', 'Waiting for cloud upload'),
                      'cleanup': ('Quelle bereinigen', 'Cleaning up source')}
            phase_label = phases.get(phase, (kind, kind))[0 if de else 1]
            label = state if self.state in ('paused', 'blocked', 'cancelled', 'complete') else phase_label
            phase_status = state if label == state else f'{state} · {label}'
            size = ('Größe unbekannt' if de else 'Size unknown') if value.get('unknown_size') else (
                f'{human_size(count)} / {human_size(total)}')
            if minimized:
                self.title.setText(f'{kind} · {name} · {state} · {percent}% · {size}')
            copied = max(0, count - value.get('bytes_resumed', 0))
            measuring_rate = self.state == 'running' and phase == 'copying'
            if os.name == 'nt':
                rate = self.sample_write_rate(copied, now, measuring_rate)
            else:
                rate = copied / max(run_elapsed, .001) if self.started is not None else getattr(self, 'last_rate', 0) if self.state == 'complete' else 0
                if measuring_rate and copied != self.rate_sample_bytes:
                    self.rate_sample_bytes = copied
                    self.rate_sample_time = now
                if measuring_rate and (self.rate_sample_time is None or now - self.rate_sample_time >= COPY_RATE_IDLE_SECONDS):
                    rate = 0
            remaining = (total-count) / rate if measuring_rate and rate and total > count else None
            if os.name == 'nt' and remaining is not None and value.get('has_directories'):
                files_copied = value['files_done'] - value.get('files_resumed', 0)
                files_left = value['files_total'] - value['files_done']
                if run_elapsed < 1 or files_copied < 2 or files_left <= 0:
                    remaining = None
                else:
                    by_files = files_left * run_elapsed / files_copied
                    if max(remaining, by_files) > 2 * min(remaining, by_files):
                        remaining = None
            clock = lambda seconds: human_duration(seconds, language)
            eta = ''
            if measuring_rate:
                eta = (f' · {"Rest ca." if de else "Remaining ~"} {clock(remaining)}' if remaining is not None else
                       ' · Restzeit unbekannt' if de else ' · Remaining time unknown')
            speed = f'{human_size(rate)}/s' if rate or not measuring_rate else '—'
            timing = f'{"Zeit insgesamt (aktiv)" if de else "Total active time"} {clock(elapsed)}'
            if measuring_rate or os.name != 'nt':
                timing += f' · {speed}{eta}'
            details = (f'{label} · {percent}% · {size} · '
                           f'{value["files_done"]} / {value["files_total"]} {"Dateien" if de else "files"}\n'
                           f'{timing}\n{value["name"]}')
            if value.get('counting_during_copy') and self.state != 'complete':
                if self.state == 'running':
                    self.progress.setRange(0, 0)
                copied = 'Bereits kopiert' if de else 'Already copied'
                files = 'Dateien' if de else 'files'
                details = (f'{label} · {copied}: {human_size(count)} · {value["files_done"]} {files}\n'
                           f'{timing}\n{value["name"]}')
                if minimized:
                    self.title.setText(f'{kind} · {name} · {phase_status} · {human_size(count)}')
            elif phase == 'planning':
                if minimized:
                    self.title.setText(f'{kind} · {name} · {phase_status}')
                unknown = 'Gesamtgröße und Dateianzahl noch unbekannt' if de else 'Total size and file count still unknown'
                details = f'{label} · {clock(elapsed)}\n{unknown}\n{value["name"]}'
            elif phase == 'downloading_onedrive':
                details += (f'\n{"Heruntergeladen" if de else "Downloaded"}: '
                            f'{human_size(value.get("download_bytes", 0))} / {human_size(value.get("download_total", 0))}')
            elif phase == 'readback':
                checked = min(value['readback_bytes_checked'], value['readback_bytes_total'])
                check_total = value['readback_bytes_total']
                details += f'\n{phase_label}: {human_size(checked)} / {human_size(check_total)}'
            elif phase == 'verifying':
                checked = min(total, value.get('verify_bytes_checked', 0))
                check_percent = min(100 if self.state == 'complete' else 99, int(checked * 100 / total)) if total else 0
                files_text = ''
                if by_files:
                    checked_files = min(value['files_total'], value.get('verify_files_checked', 0))
                    file_percent = min(99, checked_files * 100 // value['files_total'])
                    check_percent = min(check_percent, file_percent) if total else file_percent
                    files_text = f' · {checked_files} / {value["files_total"]} {"Dateien geprüft" if de else "files verified"}'
                self.progress.setValue(check_percent)
                copied_label = 'Kopiert' if de else 'Copied'
                checked_label = 'Geprüft' if de else 'Checked'
                details = (f'{label} · {check_percent}%\n'
                           f'{copied_label}: {size}\n'
                           f'{checked_label}: {human_size(checked)} / {human_size(total)}{files_text}\n'
                           f'{value["name"]}')
                if minimized:
                    self.title.setText(f'{kind} · {name} · {phase_status} {check_percent}%')
            elif phase == 'checking_partial' and value.get('partial_bytes_total'):
                checked = human_size(value['partial_bytes_checked'])
                check_total = human_size(value['partial_bytes_total'])
                details += f'\n{"Geprüfter Zwischenstand" if de else "Checked partial data"}: {checked} / {check_total}'
            elif phase == 'publishing' and self.state == 'running':
                if self.state == 'running':
                    self.progress.setRange(0, 0)
                if minimized:
                    self.title.setText(f'{kind} · {name} · {phase_status}')
            if phase == 'resuming' and value.get('resume_files_total'):
                checked = value.get('resume_bytes_checked', 0)
                check_total = value.get('resume_bytes_total', 0)
                checked_files = value.get('resume_files_checked', 0)
                total_files = value['resume_files_total']
                file_percent = min(100, checked_files * 100 // total_files)
                # Reading the last byte still leaves the digest comparison pending.
                limit = 99 if checked_files < total_files else 100
                check_percent = min(limit, checked * 100 // check_total) if check_total else file_percent
                if by_files:
                    check_percent = min(check_percent, 99, file_percent)
                self.progress.setValue(check_percent)
                checking = 'Prüfung' if de else 'Verification'
                copied = 'Bereits kopiert' if de else 'Already copied'
                details = (f'{label} · {checking} {check_percent}%\n'
                           f'{copied}: {human_size(count)} / {human_size(total)} · '
                           f'{value["files_done"]} / {value["files_total"]} {"Dateien" if de else "files"}\n'
                           f'{"Zeit insgesamt (aktiv)" if de else "Total active time"} {clock(elapsed)}\n{value["name"]}')
                if minimized:
                    self.title.setText(f'{kind} · {name} · {state} · {checking} {check_percent}% · {human_size(count)} {copied.lower()}')
                details += (f'\n{"Geprüft" if de else "Checked"}: '
                            f'{value.get("resume_files_checked", 0)} / {value["resume_files_total"]} '
                            f'{"gespeicherte Dateien" if de else "saved files"} · '
                            f'{human_size(value.get("resume_bytes_checked", 0))} / '
                            f'{human_size(value.get("resume_bytes_total", 0))}')
                if value.get('verification_source') == 'provider':
                    details += ('\nDirekte Cloud-Prüfsumme bestätigt' if de else '\nDirect cloud checksum verified')
        else:
            self.progress.setRange(0, 0 if self.state == 'running' else 100)
            self.progress.setValue(100 if self.state == 'complete' else 0)
        if self.state == 'pausing' and self.pause_requested_at is not None:
            waiting = human_duration(time.monotonic() - self.pause_requested_at, language)
            details += (f'\nPause wird vorbereitet · Wartezeit {waiting}\n'
                        'Es werden keine weiteren Datenblöcke gestartet. Der laufende Dateizugriff bzw. Upload-Abschluss muss enden. '
                        'Erst „Pausiert – gespeichert“ bestätigt den gesicherten Stand. Andere Bereiche bleiben bedienbar.' if de else
                        f'\nPreparing pause · Waiting {waiting}\n'
                        'No further data blocks will start. Pending file access or upload finalization must finish. '
                        'Only “Paused – saved” confirms the saved state. Other areas remain available.')
        from .cloud_binding import describe_transfer_failure
        if self.error:
            error = describe_transfer_failure(self.error, german=de, can_resume=self.resume.isEnabled() and self.state == 'blocked')
            if protection and not minimized:
                error = f'{protection}.\n{error}'
            if missing := self.job.get('smb_identity_missing_path'):
                from .resumable_copy import smb_identity_missing_message
                error = smb_identity_missing_message(missing, de)
            details += '\n' + error
        if unverified_saved_bytes:
            saved_size = human_size(unverified_saved_bytes)
            details += (f'\nZuletzt gespeichert: {saved_size} · noch nicht erneut bestätigt' if de else
                        f'\nLast saved: {saved_size} · not yet reverified')
        previous_error = self.job.get('last_error')
        if previous_error and previous_error != self.error:
            details += ('\n' + ('Letzter Fehler vor Fortsetzung: ' if de else 'Last error before resume: ')
                        + describe_transfer_failure(previous_error, german=de))
        if self.state == 'waiting' and self.blocked_by:
            blockers = ', '.join(self.blocked_by)
            details += ('\nWartet auf: ' if de else '\nWaiting for: ') + blockers
            details += ('\nDiesen früheren Auftrag fortsetzen oder seinen Zwischenstand mit Abbrechen entfernen.' if de else
                        '\nResume the earlier job or cancel it to discard its partial staging.')
            if minimized:
                self.title.setText(f'{kind} · {name} · {state} · {blockers}')
        if waiting_for_upload:
            status = 'Warte auf Cloud-Upload' if de else 'Waiting for cloud upload'
            self.title.setText(f'{status} · {name}')
        if self.state == 'complete' and self.provider_sync_unverified:
            state = 'Cloud-Sync unbestätigt' if de else 'Cloud sync unverified'
            self.title.setText(f'{state} · {name}')
            details = (('Am eingebundenen Laufwerk abgeschlossen. Prüfe die Datei beim Cloud-Anbieter.' if de else
                        'Completed on the mounted drive. Check the file with the cloud provider.') + '\n' + details)
        self.details.setText(details)
        if os.name == 'nt':
            self.setAccessibleName(self.title.text())
            self.minimize.setAccessibleName(
                ('Details anzeigen' if de else 'Show details') if minimized else
                ('Details ausblenden' if de else 'Hide details'))
        self.title.setToolTip('\n'.join(part for part in (self.route.text(), directory_text, details) if part))
        self.progress.setToolTip(details)
        return details

    def copy_report(self):
        from . import __version__
        details = self.render()
        from .platform_support import PLATFORM_NAME
        QApplication.clipboard().setText(f'OpenCommander {PLATFORM_NAME} {__version__}\n'
            '\n'.join(part for part in (f'ID: {self.job["id"]}', self.title.text(), self.route.text(),
                                         self.directory_check.text(), details) if part))
        self.manager.window.status.setText('Details kopiert (mit Dateipfaden).' if self.manager.window.language == 'de' else
                                           'Details copied (including file paths).')


class TransferOverview(QWidget):
    def __init__(self, window):
        super().__init__(window)
        self.setObjectName('transferOverview')
        self.setAttribute(Qt.WA_StyledBackground, True)
        self.window = window
        if not window.settings.value('transfer_compact_layout_v1', False, type=bool):
            # Replace the old expanded-card default once; later user choices persist.
            for key in window.settings.allKeys():
                if key.startswith('transfer_minimized/'):
                    window.settings.setValue(key, True)
            window.settings.setValue('transfer_expanded', True)
            window.settings.setValue('transfer_compact_layout_v1', True)
        self.cards = {}
        self.active = {}
        self.storage_blocked = set()
        self.generic_running = False
        self.parallel_file_action = None
        self.page_index = 0
        self.pool = QThreadPool(self)
        self.pool.setMaxThreadCount(4)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        self.toggle = QToolButton()
        self.toggle.setToolButtonStyle(Qt.ToolButtonTextBesideIcon)
        self.toggle.setCheckable(True)
        self.toggle.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Fixed)
        self.toggle.setMinimumWidth(72)
        self.toggle.installEventFilter(self)
        header = QHBoxLayout()
        header.addWidget(self.toggle, 1)
        self.body = QWidget()
        self.body.setObjectName('transferBody')
        self.body.setAttribute(Qt.WA_StyledBackground, True)
        body = QVBoxLayout(self.body)
        body.setContentsMargins(0, 0, 0, 0)
        self.status_filter = QComboBox()
        for _, label, _ in TRANSFER_FILTERS:
            self.status_filter.addItem(label)
        body.addWidget(self.status_filter, 0, Qt.AlignLeft)
        self.status_filter.currentIndexChanged.connect(self.change_filter)
        self.parallel_label = QLabel()
        header.addWidget(self.parallel_label)
        self.parallel = QButtonGroup(self)
        self.parallel.setExclusive(True)
        choices = QHBoxLayout()
        choices.setSpacing(2)
        for value in range(1, 5):
            button = QToolButton()
            button.setText(str(value))
            button.setCheckable(True)
            self.parallel.addButton(button, value)
            choices.addWidget(button)
        saved_limit = window.settings.value('transfer_parallel', 2, type=int)
        self.parallel.button(max(1, min(4, saved_limit))).setChecked(True)
        header.addLayout(choices)
        if os.name == 'nt':
            self.ntfs_checks = QToolButton()
            self.ntfs_checks.setObjectName('TransferNTFSChecks')
            self.ntfs_checks.setText('NTFS ✓')
            self.ntfs_checks.setCheckable(True)
            self.ntfs_checks.setChecked(window.settings.value('extra_ntfs_checks', False, type=bool))
            self.ntfs_checks.toggled.connect(lambda enabled: window.settings.setValue('extra_ntfs_checks', enabled))
            header.addWidget(self.ntfs_checks)
        self.previous_page = QToolButton()
        self.previous_page.setArrowType(Qt.LeftArrow)
        self.previous_page.clicked.connect(lambda: self.change_page(-1))
        self.page_label = QLabel()
        self.next_page = QToolButton()
        self.next_page.setArrowType(Qt.RightArrow)
        self.next_page.clicked.connect(lambda: self.change_page(1))
        for widget in (self.previous_page, self.page_label, self.next_page):
            widget.hide()
            header.addWidget(widget)
        self.clear_button = QPushButton()
        self.clear_button.clicked.connect(self.clear_completed)
        header.addWidget(self.clear_button)
        layout.addLayout(header)
        self.scroll = QScrollArea()
        self.scroll.setObjectName('transferScroll')
        self.scroll.setWidgetResizable(True)
        self.scroll.setMinimumHeight(38)
        self.scroll.setFrameShape(QFrame.NoFrame)
        self.scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.items = QWidget()
        self.items.setObjectName('transferItems')
        self.rows = QVBoxLayout(self.items)
        self.rows.setContentsMargins(0, 0, 0, 0)
        self.rows.setSpacing(3)
        if os.name == 'nt':
            self.empty_filter_message = QLabel()
            self.empty_filter_message.setObjectName('muted')
            self.empty_filter_message.setContentsMargins(8, 4, 8, 4)
            self.empty_filter_message.setWordWrap(True)
            self.empty_filter_message.hide()
            self.rows.addWidget(self.empty_filter_message)
        self.rows.addStretch()
        self.scroll.setWidget(self.items)
        body.addWidget(self.scroll)
        layout.addWidget(self.body)
        if os.name == 'nt':
            self.close_shortcut = QShortcut(QKeySequence(Qt.Key_Escape), self)
            self.close_shortcut.setContext(Qt.WidgetWithChildrenShortcut)
            self.close_shortcut.activated.connect(self.collapse_and_return_focus)
        self.toggle.toggled.connect(self.set_expanded)
        self.toggle.setChecked(window.settings.value('transfer_expanded', True, type=bool))
        self.set_expanded(self.toggle.isChecked(), save=False)
        self.parallel.idClicked.connect(self.set_parallel_limit)
        self.timer = QTimer(self)
        self.timer.setInterval(250)
        self.timer.timeout.connect(self.render)

    def eventFilter(self, watched, event):
        if watched is self.toggle and event.type() == QEvent.Resize:
            self.update_summary_text()
        return super().eventFilter(watched, event)

    def update_summary_text(self):
        summary = self.toggle.accessibleName()
        if summary:
            self.toggle.setText(self.toggle.fontMetrics().elidedText(
                summary, Qt.ElideRight, max(20, self.toggle.width() - 34)))

    def focus_first_card(self):
        for card in reversed(self.cards.values()):
            if card.isVisible():
                card.setFocus(Qt.ShortcutFocusReason)
                return
        self.toggle.setFocus(Qt.ShortcutFocusReason)

    def collapse_and_return_focus(self):
        self.toggle.setChecked(False)
        self.window.active.table.setFocus(Qt.ShortcutFocusReason)
        QTimer.singleShot(0, self, lambda: self.window.resize_transfer_panel(self.toggle.isChecked()))

    def set_expanded(self, expanded, save=True):
        if os.name == 'nt':
            self.close_shortcut.setEnabled(expanded)
        self.body.setVisible(expanded and bool(self.cards))
        self.toggle.setArrowType(Qt.DownArrow if expanded else Qt.RightArrow)
        if save:
            self.window.settings.setValue('transfer_expanded', expanded)
        if hasattr(self, 'timer'):
            self.render()
        if save and hasattr(self.window, 'transfers'):
            self.window.resize_transfer_panel(expanded and bool(self.cards))

    def set_parallel_limit(self, value):
        self.parallel.button(value).setChecked(True)
        self.window.settings.setValue('transfer_parallel', value)
        self.pump()

    def add(self, job):
        if job['id'] not in self.cards:
            card = TransferCard(self, job)
            self.cards[job['id']] = card
            self.rows.insertWidget(0, card)
            if os.name == 'nt':
                QWidget.setTabOrder(self.status_filter, card)
            if len(self.cards) > 1 and not self.window.settings.contains('transfer_expanded'):
                self.toggle.setChecked(True)
        self.show()
        return self.cards[job['id']]

    def submit(self, identifier, after=None):
        job = self.window.engine.transfers.get(identifier)
        if not job or identifier in self.active:
            return
        card = self.add(job)
        card.job = job
        if job.get('error'):
            card.job['last_error'] = job['error']
        card.after = after
        card.state, card.error = 'queued', ''
        if identifier not in {row[2] for row in self.window.operation_queue}:
            self.window.operation_queue.append((None, after, identifier))
        self.pump()

    def sync_busy(self):
        w = self.window
        if w.busy and not w.operation_running and not self.active and not self.generic_running:
            return  # A drive-disconnect worker owns the existing busy state.
        w.busy = bool(self.active) or self.generic_running
        w.operation_running = w.busy
        w.active_transfer_id = next(iter(self.active), None)
        w.actions['undo'].setEnabled(w.engine.latest_undoable() is not None and not w.busy)
        for card in w.history_cards.values():
            if w.busy:
                card.undo_button.setEnabled(False)

    def can_run_file_action(self, callback):
        reserved = getattr(callback, 'reserved', None)
        if reserved is None or self.generic_running:
            return False
        # Saved/paused predecessors retain their sources and destinations.
        predecessors = getattr(callback, 'transfer_predecessors', None)
        return not any(conflicts(reserved, card.reserved) for identifier, card in self.cards.items()
                       if card.state not in ('complete', 'cancelled')
                       and (predecessors is None or identifier in predecessors or identifier in self.active))

    def pump(self):
        w = self.window
        if (w.closing or self.storage_blocked or (self.generic_running and self.parallel_file_action is None)
                or (w.busy and not w.operation_running)):
            self.sync_busy()
            self.render()
            return
        file_actions = [self.parallel_file_action] if self.parallel_file_action else []
        for callback, after, identifier in list(w.operation_queue):
            if identifier is None:
                parallel = hasattr(callback, 'transfer_predecessors')
                if not self.generic_running and (self.can_run_file_action(callback) if hasattr(callback, 'reserved')
                                                 else not self.active and not w.transfers_paused):
                    w.operation_queue.remove((callback, after, identifier))
                    w.run_operation(callback, after)
                if not parallel:
                    break
                file_actions.append(callback)
                continue
            if w.transfers_paused:
                continue
            if len(self.active) >= self.parallel.checkedId():
                break
            card = self.cards[identifier]
            prior = [c for c in self.cards.values() if c is not card and c.state not in ('complete', 'cancelled')
                     and (c.job['created'] < card.job['created'] or c.job['id'] in self.active)]
            blockers = [c for c in prior if conflicts(card.reserved, c.reserved)]
            card.blocked_by = tuple(', '.join(Path(p).name for p in c.job['sources']) + ' [' + c.job['id'][:8] + ']' for c in blockers)
            card.blocked_by += tuple(action.label for action in file_actions
                                     if identifier not in action.transfer_predecessors and conflicts(card.reserved, action.reserved))
            if card.blocked_by:
                card.state = 'waiting'
                continue
            w.operation_queue.remove((callback, after, identifier))
            self.start(card)
        self.sync_busy()
        self.render()

    def start(self, card, discard=False):
        from .ui import Task
        discard = discard or has_pending_discard(card.job)
        w = self.window
        engine = w.engine if not any(c.engine is w.engine for c in self.active.values()) and not self.generic_running else w.engine.fork()
        engine.cancel.clear()
        engine.pause.clear()
        engine.manual_pause = False
        engine.progress = lambda *_: None
        card.engine = engine
        card.state = 'cancelling' if discard else 'running'
        card.started = time.monotonic()
        card.rate_sample_bytes = 0
        card.rate_sample_time = None
        card.write_rate = 0
        card.pause_requested_at = None
        card.destination_disconnected = False
        card.previous_elapsed = card.job.get('elapsed', 0)
        # Keep saved progress while mount checks or worker startup are pending.
        if card.metrics:
            card.metrics = dict(card.metrics, bytes_resumed=card.metrics['bytes_done'],
                                files_resumed=card.metrics['files_done'],
                                phase=card.metrics['phase'] if discard else 'resuming')
        identifier = card.job['id']
        self.active[identifier] = card
        w.status.setText(w.tr_key('working'))
        def work():
            if discard:
                from .resumable_copy import discard as remove
                return remove(engine, identifier)
            return w.run_copy_job(identifier, engine)
        task = Task(work)
        card.task = task
        pending = [None]
        card.pending_metrics = pending
        def report(value):
            # Replace one immutable snapshot; only the GUI timer touches widgets.
            # Even a blocked syscall leaves the last completed block visible.
            pending[0] = value
        engine.metrics_report = report
        task.signals.result.connect(lambda value, error: self.done(card, value, error), Qt.QueuedConnection)
        self.pool.start(task)
        self.sync_busy()

    def done(self, card, value, error):
        w = self.window
        identifier = card.job['id']
        saved = w.engine.transfers.get(identifier)
        if card.pending_metrics and card.pending_metrics[0] is not None:
            card.metrics = card.pending_metrics[0]
        card.pending_metrics = None
        duration = time.monotonic() - card.started
        card.last_rate = max(0, card.metrics['bytes_done'] - card.metrics.get('bytes_resumed', 0)) / max(duration, .001) if card.metrics else 0
        card.previous_elapsed += duration
        card.started = None
        recovered = isinstance(value, dict) and (value.get('recovered_provider_move') or value.get('retained_copy'))
        if recovered and value.get('retained_copy'):
            card.job = dict(card.job, move=False)
        if saved:
            card.state = saved['status']
        elif not recovered and (isinstance(error, Cancelled) or card.state == 'cancelling'):
            card.state = 'cancelled'
        else:
            card.state = 'complete'
        card.provider_sync_unverified = bool(isinstance(value, dict) and value.get('provider_sync_unverified'))
        if saved:
            card.job = saved
            card.reserved = resources(saved)
            card.error = saved.get('error') or ''
            card.metrics = saved.get('progress') or card.metrics
        else:
            w.settings.remove('transfer_minimized/' + identifier)
            card.error = str(error) if error and not isinstance(error, Cancelled) else '\n'.join(value.get('warnings', [])) if isinstance(value, dict) else ''
        if isinstance(error, TransferStorageFull) and saved:
            self.storage_blocked.add(identifier)
            card.state = 'paused'
            card.error = w.transfer_storage_message()
        card.engine.metrics_report = lambda _: None
        card.engine.progress = lambda *_: None
        self.active.pop(identifier, None)
        card.engine = card.task = None
        self.sync_busy()
        details = card.render()
        if not self.active:
            w.transfer_details.setText(card.title.text() if card.minimize.isChecked() else details)
            w.transfer_details.show()
            w.progress.hide()
        w.status.setText(card.title.text())
        if not w.closing:
            w.reload_history()
            if hasattr(w, 'cloud_listings'):
                w.cloud_listings.invalidate()
            w.refresh_all()
        if not error and getattr(card, 'after', None) and not w.closing:
            card.after(value)
        w.operation_finished.emit(error)
        self.pump()
        if not w.busy and not w.operation_queue:
            w.cancel_requested = False

    def pause_one(self, identifier, *, manual=True):
        card = self.cards[identifier]
        if identifier in self.active and card.state == 'running':
            card.state = 'pausing'
            card.pause_requested_at = time.monotonic()
            card.engine.manual_pause = manual
            card.engine.pause.set()
            card.engine.cancel.set()
        elif identifier not in self.active and card.state in ('queued', 'waiting'):
            self.window.operation_queue[:] = [row for row in self.window.operation_queue if row[2] != identifier]
            card.state = 'paused'
            card.job.update(status='paused', manual_pause=manual)
            self.window.engine.transfers.save(card.job)
        self.render()

    def pause_all(self, *, manual=True):
        self.window.transfers_paused = True
        for identifier in self.cards:
            self.pause_one(identifier, manual=manual)
        self.render()

    def resume_one(self, identifier):
        if (self.window.closing or self.storage_blocked or identifier in self.active
                or self.cards[identifier].job.get('blocked_private_trash')):
            return
        self.window.transfers_paused = False
        self.submit(identifier, getattr(self.cards[identifier], 'after', None))

    def unverified_receipts(self):
        return {operation['transfer_id']: operation for operation in self.window.engine.history
                if operation.get('transfer_id') and operation.get('provider_sync_unverified')
                and operation['records'] and not any(operation.get(key) for key in ('paused', 'error', 'undone'))}

    def restore_unverified_cards(self, queued_ids):
        settings = self.window.settings
        receipts = self.unverified_receipts()
        dismissed = set(settings.value('dismissed_sync_cards', [], type=list))
        for identifier, operation in receipts.items():
            if identifier in dismissed or identifier in queued_ids or identifier in self.cards:
                continue
            records = operation['records']
            self.add(dict(id=identifier, status='complete', provider_sync_unverified=True,
                          sources=list(dict.fromkeys(row['source'] for row in records)),
                          directory=str(Path(records[0]['destination']).parent)))
        if dismissed - receipts.keys():
            settings.setValue('dismissed_sync_cards', sorted(dismissed & receipts.keys()))

    def restore(self, automatic=False):
        w = self.window
        if w.closing or w.engine.transfers.error or self.storage_blocked:
            return
        w.transfers_paused = False
        jobs = w.engine.transfers.jobs()
        if os.name == 'nt':
            for job in w.engine.transfers.blocked_private_trash():
                self.add(job)
        if automatic and not w.engine.load_error:
            self.restore_unverified_cards({job['id'] for job in jobs})
        for job in jobs:
            if automatic and 'completion_receipt' in job and job['id'] not in self.active:
                self.storage_blocked.add(job['id'])
                card = self.add(job)
                card.state = 'paused'
                card.error = ('Abschlussbeleg wartet auf Speicherung.' if w.language == 'de' else
                              'The completion receipt is waiting to be saved.')
                continue
            if automatic and job['status'] == 'running':
                progress = (job.get('windows_download_progress')
                            or interrupted_onedrive_progress(w.engine.transfers, job))
                if progress is not None:
                    job['progress'] = progress
                cloud_completion = cloud_transfer(job) and any(
                    root['status'] in ('published', 'done') for root in (job.get('roots') or ()))
                if (progress is not None or cloud_completion or 'windows_download_progress' in job
                        or interrupted_cloud_mkdir(w.engine.transfers, job)
                        or interrupted_dropbox_staging(w.engine.transfers, job)
                        or interrupted_local_cloud_move(job)
                        or completed_provider_move(w.engine, job) or interrupted_cloud_publication(job)):
                    job.update(status='paused', manual_pause=True)
                    w.engine.transfers.save(job)
            self.add(job)
            wait_for_resume = job['status'] == 'blocked' or job.get('manual_pause', False)
            if job['id'] not in self.active and (not automatic or not wait_for_resume):
                self.submit(job['id'])
        self.pump()

    def cancel_one(self, identifier):
        if self.window.closing or identifier in self.storage_blocked:
            return
        card = self.cards[identifier]
        if card.job.get('blocked_private_trash'):
            try:
                self.window.engine.transfers.dismiss_blocked_private_trash(identifier)
            except (OSError, sqlite3.Error) as error:
                self.window.status.setText(str(error))
                return
            card.state, card.error = 'cancelled', ''
        elif identifier in self.active:
            card.engine.pause.clear()
            card.engine.cancel.set()
            card.state = 'cancelling'
        elif card.state not in ('complete', 'cancelled'):
            self.window.operation_queue[:] = [row for row in self.window.operation_queue if row[2] != identifier]
            self.start(card, discard=True)
        self.render()

    def cancel_all(self):
        w = self.window
        queued = list(w.operation_queue)
        w.operation_queue.clear()
        for callback, _, identifier in queued:
            if identifier is None and getattr(callback, 'finished', None):
                callback.finished(None, Cancelled('Abgebrochen / Cancelled'))
        w.transfers_paused = False
        w.cancel_requested = True
        if self.generic_running:
            self.generic_engine.pause.clear()
            self.generic_engine.cancel.set()
        if not w.engine.transfers.error:
            for job in w.engine.transfers.jobs():
                self.add(job)
        for identifier, card in self.cards.items():
            if card.state not in ('complete', 'cancelled'):
                self.cancel_one(identifier)
        self.sync_busy()
        self.render()

    def change_filter(self, _):
        self.page_index = 0
        self.scroll.verticalScrollBar().setValue(0)
        self.render()

    def change_page(self, direction):
        self.page_index += direction
        self.scroll.verticalScrollBar().setValue(0)
        self.render()

    def clear_completed(self):
        settings = self.window.settings
        dismissed = set(settings.value('dismissed_sync_cards', [], type=list))
        dismissed.update(identifier for identifier, card in self.cards.items()
                         if card.state == 'complete' and card.provider_sync_unverified)
        if dismissed:
            settings.setValue('dismissed_sync_cards', sorted(dismissed & self.unverified_receipts().keys()))
        for identifier, card in list(self.cards.items()):
            if card.state in ('complete', 'cancelled'):
                self.rows.removeWidget(card)
                card.deleteLater()
                self.cards.pop(identifier)
                self.window.settings.remove('transfer_minimized/' + identifier)
        if os.name == 'nt':
            self.page_index = 0
            self.scroll.verticalScrollBar().setValue(0)
        self.render()

    def render(self):
        w = self.window
        de = w.language == 'de'
        counts = Counter(card.state for card in self.cards.values())
        active = len(self.active)
        queued = len(w.operation_queue)
        paused = counts['paused'] + counts['blocked']
        parts = []
        if active:
            parts.append(f'{active} {"aktiv" if de else "active"}')
        if queued:
            parts.append(f'{queued} {"wartend" if de else "queued"}')
        if paused:
            parts.append(f'{paused} {"gespeichert" if de else "saved"}')
        if counts['blocked']:
            parts.append(f'{counts["blocked"]} {"Fehler" if de else "errors"}')
        summary = ('Übertragungen' if de else 'Transfers') + ' · ' + (' · '.join(parts) or f'{counts["complete"]} {"abgeschlossen" if de else "completed"}')
        self.toggle.setAccessibleName(summary)
        self.toggle.setToolTip(summary)
        self.update_summary_text()
        limit = self.parallel.checkedId()
        if os.name == 'nt':
            label = ('Neue NTFS-Kopien zusätzlich mit SHA-256 nachlesen' if de else
                     'Read back new NTFS copies and verify SHA-256')
            self.ntfs_checks.setToolTip(label)
            self.ntfs_checks.setAccessibleName(label)
        self.parallel_label.setText(f'Parallel: {active}/{limit}')
        self.body.setVisible(self.toggle.isChecked() and bool(self.cards))
        for button in self.parallel.buttons():
            label = (f'Maximal {button.text()} gleichzeitige Übertragungen' if de else
                     f'Maximum {button.text()} parallel transfers')
            button.setAccessibleName(label)
            button.setToolTip(label)
        self.status_filter.setAccessibleName('Auftragsstatus filtern' if de else 'Filter transfer status')
        for index, (german, english, states) in enumerate(TRANSFER_FILTERS):
            amount = sum(counts[state] for state in states) if states else len(self.cards)
            self.status_filter.setItemText(index, f'{german if de else english} · {amount}')
        chosen = TRANSFER_FILTERS[self.status_filter.currentIndex()][2]
        cards = [card for card in reversed(self.cards.values()) if not chosen or card.state in chosen]
        if os.name == 'nt':
            self.empty_filter_message.setText('Keine Übertragungen mit diesem Status.' if de else
                                              'No transfers with this status.')
            self.empty_filter_message.setVisible(bool(self.cards) and not cards)
        pages = max(1, (len(cards) + TRANSFER_PAGE_SIZE - 1) // TRANSFER_PAGE_SIZE)
        self.page_index = max(0, min(self.page_index, pages - 1))
        start = self.page_index * TRANSFER_PAGE_SIZE
        page = set(cards[start:start + TRANSFER_PAGE_SIZE])
        paginated = self.toggle.isChecked() and pages > 1
        for control in (self.previous_page, self.page_label, self.next_page):
            control.setVisible(paginated)
        if paginated:
            self.page_label.setText(f'{self.page_index + 1}/{pages}')
            self.previous_page.setAccessibleName('Vorherige Seite' if de else 'Previous page')
            self.next_page.setAccessibleName('Nächste Seite' if de else 'Next page')
            self.previous_page.setEnabled(self.page_index > 0)
            self.next_page.setEnabled(self.page_index < pages - 1)
        for card in self.cards.values():
            card.setVisible(card in page)
        self.clear_button.setText('Alle abgeschlossenen entfernen' if de else 'Remove all completed')
        self.clear_button.setVisible(self.toggle.isChecked() and bool(counts['complete'] or counts['cancelled']))
        w.queue_label.setToolTip('\n'.join(getattr(row[0], 'label', 'Dateivorgang / File operation') for row in w.operation_queue if row[2] is None))
        w.queue_label.setText(' · '.join(parts[1:] if active else parts) or (f'{len(w.operation_queue)} wartend' if w.operation_queue else ''))
        w.pause_button.setVisible(bool(active) and not w.closing)
        w.pause_button.setText('Alle pausieren' if de else 'Pause all')
        w.pause_button.setEnabled(any(card.state == 'running' for card in self.active.values()))
        w.resume_button.setVisible(bool(paused or w.transfers_paused) and not w.closing)
        w.resume_button.setText('Alle fortsetzen' if de else 'Resume all')
        w.resume_button.setEnabled(not self.storage_blocked)
        w.transfer_retry_button.setText('Speichern erneut versuchen' if de else 'Retry saving')
        retry_storage = bool(w.engine.transfers.error or self.storage_blocked)
        storage_message = w.transfer_storage_message() if retry_storage else ''
        w.transfer_retry_button.setToolTip(storage_message)
        w.transfer_retry_button.setAccessibleDescription(storage_message)
        w.transfer_retry_button.setVisible(retry_storage and not w.closing)
        w.cancel_button.setVisible(w.busy or bool(paused or queued))
        w.cancel_button.setEnabled(not self.storage_blocked)
        uploading = False
        for card in self.cards.values():
            details = card.render()
            uploading |= card.job['id'] in self.active and (card.metrics or {}).get('phase') == 'waiting_writeback'
            if active == 1 and card.job['id'] in self.active and not self.generic_running:
                w.transfer_details.setText(card.title.text() + ('' if card.minimize.isChecked() else '\n' + details))
                w.transfer_details.show()
                w.progress.setRange(card.progress.minimum(), card.progress.maximum())
                w.progress.setValue(card.progress.value())
                w.progress.show()
        if uploading and not self.generic_running:
            w.status.setText('Cloud-Sync unbestätigt · warte auf Upload' if de else
                             'Cloud sync unverified · waiting for upload')
        if active and not self.timer.isActive():
            self.timer.start()
        elif not active:
            self.timer.stop()
        if active > 1 and not self.generic_running:
            w.transfer_details.setText(self.toggle.text())
            w.transfer_details.show()
            w.progress.hide()
        # Expanded cards already contain progress and details. Keep the legacy
        # summary only when the overview is collapsed (or for generic actions).
        if self.cards and not self.generic_running:
            w.transfer_details.hide()
            w.progress.hide()
        if hasattr(w, 'transfer_area'):
            was_hidden = w.transfer_area.isHidden()
            w.transfer_area.show()
            expanded = self.toggle.isChecked() and bool(self.cards)
            geometry_key = (expanded, tuple((card.minimize.isChecked(), not card.directory_check.isHidden())
                                            for card in self.cards.values()))
            previous = getattr(self, '_geometry_key', (None,))
            if was_hidden or expanded != previous[0] or (geometry_key != previous and not w.settings.contains('transfer_panel_height')):
                w.resize_transfer_panel(expanded)
            self._geometry_key = geometry_key
