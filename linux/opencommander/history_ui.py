"""Readable recovery history, with an explicit undo button for each operation."""
from datetime import datetime
import os
from pathlib import Path
from PySide6.QtCore import Qt, QSize, QUrl
from PySide6.QtGui import QDesktopServices, QPixmap
from PySide6.QtWidgets import QWidget, QVBoxLayout, QHBoxLayout, QGridLayout, QLabel, QPushButton, QTextEdit, QDialog, QMenu, QSizePolicy
from shiboken6 import isValid
from .cloud_binding import describe_transfer_failure
from .controls import ElidedLabel
from .media import media_kind, thumbnail


def describe_undo_conflict(details, german=True):
    if not isinstance(details, dict):
        return ''
    messages = {
        'destination_changed': ('Rückgängig gestoppt. Die Zieldatei wurde geändert oder konnte nicht geprüft werden.',
                                'Undo stopped. The destination changed or could not be verified.'),
        'cloud_sync_unverified': ('Rückgängig gestoppt. Die Cloud-Synchronisierung kann nicht unabhängig geprüft werden.',
                                  'Undo stopped. Cloud sync cannot be verified independently.'),
        'provider_mount_unavailable': ('Rückgängig gestoppt. Der ursprüngliche Online-Ort ist nicht verbunden. Verbinde ihn erneut.',
                                       'Undo stopped. The original online location is disconnected. Reconnect it.'),
        'cloud_account_changed': ('Rückgängig gestoppt. Der Vorgang gehört zum bisherigen Cloud-Konto.',
                                  'Undo stopped. This operation belongs to the previous cloud account.'),
        'source_occupied': ('Rückgängig gestoppt. Der ursprüngliche Pfad ist belegt.',
                            'Undo stopped. The original path is occupied.'),
        'backup_changed': ('Rückgängig gestoppt. Die Sicherungsdatei wurde geändert oder konnte nicht geprüft werden.',
                            'Undo stopped. The backup file changed or could not be verified.'),
        'source_location_unavailable': ('Rückgängig gestoppt. Die ursprüngliche Quelle ist nicht verfügbar.',
                                        'Undo stopped. The original source location is unavailable.'),
        'destination_location_unavailable': ('Rückgängig gestoppt. Das ursprüngliche Ziel ist nicht verfügbar.',
                                             'Undo stopped. The original destination location is unavailable.'),
        'target_occupied': ('Rückgängig gestoppt. Der Zielpfad ist belegt.',
                            'Undo stopped. The destination path is occupied.'),
        'cancelled': ('Rückgängig abgebrochen. Der Vorgang kann erneut gestartet werden.',
                      'Undo cancelled. You can retry the operation.'),
    }
    code, path = details.get('code'), details.get('path')
    text = messages.get(code) if isinstance(code, str) else None
    if not text:
        return ''
    return text[0 if german else 1] + ('\n' + path if isinstance(path, str) else '')


def failed_upload_history(jobs):
    from .cloud_listing import _CLOUD_ACCESS_DENIED, _CLOUD_STORAGE_FULL

    for job in jobs:
        failure = job.get('last_error')
        if job['status'] != 'blocked' or failure not in (_CLOUD_STORAGE_FULL, _CLOUD_ACCESS_DENIED):
            continue
        records = [
            {'source': root['source'], 'destination': root['target'], 'kind': 'copy'}
            for root in job.get('roots') or () if root['status'] == 'copying'
        ]
        if records:
            yield {'id': 'upload-failed-' + job['id'], 'label': 'move' if job['move'] else 'copy',
                   'time': job['created'], 'records': records, 'error': failure, 'upload_failed': True}


def describe(operation, german=True):
    lines = []
    if operation.get('inputs'):
        lines.append(('Ausgangsdateien:' if german else 'Input files:'))
        lines.extend(operation['inputs'])
        lines.append('')
    for number, record in enumerate(operation['records'], 1):
        source, destination = record['source'], record['destination']
        lines.append(f'{number}. {Path(source).name}')
        if source == destination:
            lines.append(('Pfad: ' if german else 'Path: ') + destination)
        else:
            lines.append(('Quelle: ' if german else 'Source: ') + source)
            lines.append(('Ziel: ' if german else 'Destination: ') + destination)
        if record.get('kind') == 'provider_trash':
            lines.append('Beim Anbieter wiederherstellen.' if german else 'Restore using the provider trash.')
        if record.get('backup') and not operation.get('undone'):
            lines.append(('Ersetzte Datei gesichert: ' if german else 'Replaced file retained: ') + record['backup'])
        if record.get('reverted') and not operation.get('undone'):
            lines.append('Rücknahme teilweise ausgeführt; Wiederherstellung noch offen.' if german
                         else 'Partially undone; restoration still pending.')
        lines.append('')
    if operation.get('error'):
        lines.append(('Fehler: ' if german else 'Error: ') +
                     describe_transfer_failure(operation['error'], german=german))
    if undo_error := describe_undo_conflict(operation.get('undo_error'), german):
        lines.append(undo_error)
    if operation.get('provider_sync_unverified'):
        lines.append('Cloud-Sync unbestätigt. Prüfe die Datei beim Cloud-Anbieter.' if german else
                     'Cloud sync unverified. Check the file with the cloud provider.')
    for failure in operation.get('transfer_errors', []):
        message = describe_transfer_failure(failure['message'], german=german)
        lines.append(('Früherer Übertragungsfehler: ' if german else 'Earlier transfer error: ') + message)
    for warning in operation.get('warnings', []):
        lines.append(('Hinweis: ' if german else 'Note: ') + warning)
    return '\n'.join(lines).strip()


class HistoryCard(QWidget):
    def __init__(self, main, operation):
        super().__init__()
        self.setObjectName("historyCard")
        self.setAttribute(Qt.WA_StyledBackground)
        de = main.language == 'de'
        layout = QVBoxLayout(self)
        layout.setContentsMargins(10, 10, 10, 10)
        header = QHBoxLayout()
        self.thumbnail_label = QLabel()
        self.thumbnail_label.setFixedSize(76, 54)
        self.thumbnail_label.setAlignment(Qt.AlignCenter)
        self.thumbnail_label.setText('↶')
        header.addWidget(self.thumbnail_label)
        title = QLabel((('Mehrfach umbenennen' if de else 'Multi-rename') if operation['label'] == 'multi_rename' else main.tr_key(operation['label'])) + '\n' +
                       datetime.fromtimestamp(operation['time']).strftime('%d.%m.%Y · %H:%M:%S'))
        title.setWordWrap(True)
        header.addWidget(title, 1)
        records = operation['records']
        if operation['label'] == 'provider_trash':
            self.add_provider_recovery(header, records, de)
        layout.addLayout(header)
        partial = operation.get('error') or any(r.get('reverted') for r in records)
        status = ('Teilweise abgeschlossen / Rücknahme offen' if de else 'Partial completion / undo pending') if partial else ('Gespeichert · Rücknahme wird geprüft' if de else 'Saved · undo requires verification')
        undo_error = operation.get('undo_error')
        conflict_message = describe_undo_conflict(undo_error, de)
        if conflict_message:
            if undo_error['code'] == 'cancelled':
                status = 'Rückgängig abgebrochen' if de else 'Undo cancelled'
            elif undo_error['code'] == 'provider_mount_unavailable':
                status = ('Rückgängig gestoppt · Online-Ort erneut verbinden' if de else
                          'Undo stopped · Reconnect online location')
            elif os.name == 'nt':
                status = conflict_message.partition('\n')[0]
            else:
                status = 'Rückgängig gestoppt' if de else 'Undo stopped'
        if operation['label'] == 'provider_trash':
            status = ('Teilweise abgeschlossen' if de else 'Partially completed') if partial else ('Beim Anbieter wiederherstellen' if de else 'Restore using the provider trash')
        if operation.get('provider_sync_unverified'):
            status += ' · Cloud-Sync unbestätigt' if de else ' · Cloud sync unverified'
        if operation.get('undo_unavailable'):
            status = main.tr_key('undo_unavailable')
        if operation.get('retained_copy'):
            status = 'Kopie aufbewahrt' if de else 'Copy retained'
        if operation.get('upload_failed'):
            status = 'Upload gestoppt' if de else 'Upload stopped'
        if operation.get('paused'):
            status = 'Pausiert · Abschlussprüfung ausstehend' if de else 'Paused · final verification pending'
        if operation.get('undone'):
            status = 'Rückgängig gemacht' if de else 'Undone'
        state = QLabel(f'{len(records)} ' + (('Eintrag' if len(records) == 1 else 'Einträge') if de else ('entry' if len(records) == 1 else 'entries')) + ' · ' + status)
        state.setObjectName('historyStatus')
        state.setTextFormat(Qt.PlainText)
        state.setWordWrap(True)
        layout.addWidget(state)
        if operation.get('upload_failed'):
            message = QLabel(describe_transfer_failure(operation['error'], german=de))
            message.setWordWrap(True)
            layout.addWidget(message)
        self.details = QTextEdit()
        self.details.setReadOnly(True)
        self.details.setPlainText(describe(operation, de))
        self.details.setMinimumHeight(90)
        self.details.setMaximumHeight(160)
        self.details.hide()
        labels = ('Quelle:', 'Ziel:') if de else ('Source:', 'Destination:')
        paths = (records[0]['source'], records[0]['destination']) if records else ()
        route = tuple(zip(labels, paths))
        if os.name == 'nt' and route:
            path_layout = QGridLayout()
            path_layout.setVerticalSpacing(2)
            path_layout.setColumnStretch(1, 1)
            for index, (prefix, path) in enumerate(route):
                line = ElidedLabel(path)
                line.elide_mode = Qt.ElideLeft
                line.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Fixed)
                line.setAccessibleName(f'{prefix} {path}')
                line.setToolTip(path)
                path_layout.addWidget(QLabel(prefix), index, 0)
                path_layout.addWidget(line, index, 1)
            layout.addLayout(path_layout)
        else:
            summary = QLabel('\n'.join(f'{prefix} {path}' for prefix, path in route))
            summary.setWordWrap(True)
            summary.setMaximumHeight(58)
            summary.setToolTip(self.details.toPlainText())
            layout.addWidget(summary)
        self.undo_button = QPushButton(main.tr_key('undo'))
        self.undo_button.setToolTip(('Diesen Vorgang rückgängig machen: ' if de else 'Undo this operation: ') + main.tr_key(operation['label']))
        undoable = operation['label'] != 'provider_trash' and not any(
            operation.get(key) for key in ('undone', 'undo_unavailable', 'paused', 'retained_copy', 'upload_failed'))
        self.undo_button.setEnabled(not main.busy and undoable)
        self.undo_button.setVisible(undoable)
        self.undo_button.clicked.connect(lambda: main.undo(operation['id']))
        buttons = QHBoxLayout()
        self.info_button = QPushButton('Info')
        self.info_button.clicked.connect(self.show_info)
        buttons.addWidget(self.info_button)
        buttons.addWidget(self.undo_button)
        layout.addLayout(buttons)
        self.preview_requested = False
        self.main, self.operation = main, operation

    def add_provider_recovery(self, layout, records, german):
        from .cloud_actions import WEBSITES
        from .cloud_trash import PROVIDERS

        names = {record['destination'] for record in records
                 if record.get('kind') == 'provider_trash' and isinstance(record.get('destination'), str)}
        urls = dict(WEBSITES, **({'onedrive': 'https://onedrive.live.com/recycle',
                                  'iclouddrive': 'https://www.icloud.com/iclouddrive/#/recently_deleted'}
                                 if os.name == 'nt' else {}), drive='https://drive.google.com/drive/trash',
                    dropbox='https://www.dropbox.com/deleted_files', pcloud='https://my.pcloud.com/#page=trash')
        targets = [(name, urls[kind]) for kind, name in PROVIDERS.items() if name in names]
        if not targets:
            return
        button = QPushButton('Wiederherstellung öffnen' if german else 'Open recovery')
        button.setObjectName('providerRecovery')
        button.setToolTip('Den Anbieter im Browser öffnen' if german else 'Open the provider website in your browser')
        if len(targets) == 1:
            url = targets[0][1]
            button.clicked.connect(lambda: QDesktopServices.openUrl(QUrl(url)))
        else:
            menu = QMenu(button)
            for name, url in targets:
                menu.addAction(name, lambda url=url: QDesktopServices.openUrl(QUrl(url)))
            button.setMenu(menu)
        layout.addWidget(button)

    def show_info(self):
        self.info_dialog = QDialog(self.main)
        self.info_dialog.setAttribute(Qt.WA_DeleteOnClose)
        self.info_dialog.setWindowTitle(self.main.tr_key('history'))
        self.info_dialog.resize(760, 450)
        layout = QVBoxLayout(self.info_dialog)
        details = QTextEdit()
        details.setReadOnly(True)
        details.setPlainText(describe(self.operation, self.main.language == 'de'))
        layout.addWidget(details)
        self.info_dialog.show()

    def request_preview(self):
        if self.preview_requested or self.operation['label'] == 'provider_trash':
            return
        self.preview_requested = True
        record = next((r for r in self.operation['records']
                       if media_kind(r['source']) in ('image', 'video')), None)
        from .filesystem import remote_location
        if not record or remote_location(record['destination']) or remote_location(record['source']):
            return
        from .ui import Task
        def work():
            for path in (record['destination'], record['source']):
                try:
                    image = thumbnail(Path(path), media_kind(record['source']))
                    if not image.isNull():
                        return image
                except Exception:
                    continue
            return None
        task = Task(work)
        def done(image, error):
            if isValid(self.thumbnail_label) and not error and image is not None:
                self.thumbnail_label.setPixmap(QPixmap.fromImage(image).scaled(QSize(76, 54), Qt.KeepAspectRatio, Qt.SmoothTransformation))
        task.signals.result.connect(done, Qt.QueuedConnection)
        self.main.start_background(task, pool=self.main.thumbnails.pool)
