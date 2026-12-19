"""Refresh properties asynchronously; never present directory inode size as content size."""
from datetime import datetime
from math import floor
import mimetypes
from pathlib import Path
import stat
import os
from subprocess import TimeoutExpired
if os.name != 'nt':
    import pwd
    import grp
import zipfile
from threading import Event
from time import monotonic
from PySide6.QtCore import QDateTime, Qt, QTimer
from PySide6.QtWidgets import QDialog, QVBoxLayout, QTextEdit, QPushButton
from shiboken6 import isValid
from .cloud_listing import CloudRequestTimeout
from .integrations import invoke

CLOUD_SIZE_TIMEOUT = 8
DIRECT_METADATA_PROVIDERS = {'drive', 'dropbox', 'onedrive'}
FILE_TYPE_DE = {
    'file': 'Datei',
    'regular': 'Datei',
    'directory': 'Ordner',
    'symbolic-link': 'Symbolischer Link',
    'special': 'Spezialdatei',
    'shortcut': 'Verknüpfung',
    'mountable': 'Einhängbarer Datenträger',
    'ZIP file': 'ZIP-Datei',
    'ZIP directory': 'ZIP-Ordner',
}


def directory_size(main, path, cancel, expected_identity=None):
    if os.name == 'nt':
        from .external_cloud import config_for, profile_at_path, remote_for
        location = profile_at_path(main, path, {'drive'})
        if location:
            from .cloud_listing import cloud_directory_size
            from .rclone_runtime import binary
            profile, relative = location
            executable = binary()
            if not executable:
                raise RuntimeError('Cloud-Backend fehlt / Cloud backend unavailable')
            return cloud_directory_size(executable, config_for(main, profile), remote_for(profile, relative),
                                        cancel, provider_kind='drive')
        target = {'path': str(path), 'folder_identity': expected_identity, 'language': main.language}
        return invoke('directory-size', target, cancel)
    return invoke('directory-size', str(path))


def properties(entry):
    if entry.member:
        with zipfile.ZipFile(entry.path) as archive:
            if entry.directory:
                members = [i for i in archive.infolist() if i.filename.startswith(entry.member)]
                return dict(name=entry.name, path=str(entry.path) + '!/' + entry.member,
                            type='ZIP directory', directory=True, archive_bytes=sum(i.file_size for i in members if not i.is_dir()),
                            archive_entries=len(members))
            info = archive.getinfo(entry.member)
            return dict(name=entry.name, path=str(entry.path) + '!/' + entry.member,
                        type='ZIP file', directory=False, size=info.file_size,
                        compressed=info.compress_size, archive_modified=str(info.date_time))
    try:
        return invoke('properties', str(entry.path))
    except (RuntimeError, FileNotFoundError):
        if os.name == 'nt':
            from .windows_native import properties as windows_properties
            return windows_properties(str(entry.path))
        from .filesystem import remote_location
        if remote_location(entry.path):
            raise
        info = entry.path.lstat()
        try:
            owner = pwd.getpwuid(info.st_uid).pw_name
        except KeyError:
            owner = str(info.st_uid)
        try:
            group = grp.getgrgid(info.st_gid).gr_name
        except KeyError:
            group = str(info.st_gid)
        return dict(name=entry.name, path=str(entry.path), uri=entry.path.absolute().as_uri(),
                    directory=stat.S_ISDIR(info.st_mode), type='directory' if stat.S_ISDIR(info.st_mode) else 'file',
                    size=info.st_size, modified=info.st_mtime, accessed=info.st_atime,
                    created=getattr(info, 'st_birthtime', None), owner=owner, group=group,
                    mode=info.st_mode, read=os.access(entry.path, os.R_OK, follow_symlinks=False),
                    write=os.access(entry.path, os.W_OK, follow_symlinks=False),
                    link=os.readlink(entry.path) if stat.S_ISLNK(info.st_mode) else None)


def _cloud_property_profile(main, entry):
    if os.name == 'nt' and not entry.member:
        from .external_cloud import KINDS, profile_at_path
        location = profile_at_path(main, entry.path, KINDS)
        if location:
            return location[0]
    return None


def _direct_metadata(entry, profile):
    return (profile is not None and profile['kind'] in DIRECT_METADATA_PROVIDERS
            and not profile.get('external') and entry.provider_id and not entry.link)


def display_properties(main, entry, cancel):
    profile = _cloud_property_profile(main, entry)
    if not _direct_metadata(entry, profile):
        data = properties(entry)
        if profile is not None:
            # A Windows owner SID on WinFsp identifies the local mount, not the cloud item.
            data.pop('owner', None)
        return data
    from .cloud_trash import read_selected_metadata, select
    row = read_selected_metadata(main, select(main, entry), cancel)
    try:
        modified = datetime.fromisoformat(row.get('ModTime', '').replace('Z', '+00:00')).timestamp()
    except (ValueError, OverflowError, OSError, AttributeError):
        modified = None
    size = row.get('Size')
    metadata = row.get('Metadata')
    mime_type = metadata.get('content-type') if isinstance(metadata, dict) else None
    if not isinstance(mime_type, str) or '/' not in mime_type or not mime_type.isprintable():
        mime_type = mimetypes.guess_type(entry.name)[0]
    return dict(name=entry.name, path=str(entry.path), type='directory' if entry.directory else 'file',
                directory=entry.directory, modified=modified,
                size=size if type(size) is int and size >= 0 else None,
                content_type=None if entry.directory else mime_type, provider_metadata=True)


def _direct_cloud_directory(main, entry):
    return entry.directory and _direct_metadata(entry, _cloud_property_profile(main, entry))


def selected_directory_size(main, entry, cancel, expected_identity, *, deadline=None, progress=None):
    if deadline is not None or _direct_cloud_directory(main, entry):
        from .cloud_trash import read_selected_directory_size, select
        return read_selected_directory_size(main, select(main, entry), cancel, deadline=deadline, progress=progress)
    return directory_size(main, entry.path, cancel, expected_identity)


def format_properties(data, de=True):
    from .ui import human_size
    if data.get('provider_metadata'):
        unknown = 'Nicht vom Anbieter gemeldet' if de else 'Not reported by provider'
    else:
        unknown = 'Nicht vom Dateisystem gemeldet' if de else 'Not reported by filesystem'
    def value(key):
        result = data.get(key)
        if result is None or result == '':
            return unknown
        if isinstance(result, bool):
            return ('Ja' if de else 'Yes') if result else ('Nein' if de else 'No')
        return str(result)
    def date(key):
        result = data.get(key)
        if result is None or result == 0:
            return unknown
        try:
            if os.name == 'nt' and result < 0:
                # The Windows C runtime rejects negative Unix timestamps.
                local = QDateTime.fromSecsSinceEpoch(floor(result))
                if local.isValid() and 1 <= local.date().year() <= 9999:
                    return local.toString('dd.MM.yyyy HH:mm:ss')
                return unknown
            return datetime.fromtimestamp(result).strftime('%d.%m.%Y %H:%M:%S')
        except (OverflowError, OSError, ValueError):
            return unknown
    def size(key):
        result = data.get(key)
        return unknown if result is None else f'{human_size(result)} ({result:,} Bytes)'
    file_type = value('type')
    rows = [(('Name', 'Name'), value('name')), (('Pfad', 'Path'), value('path')),
            (('Adresse', 'Address'), value('uri')), (('Typ', 'Type'), FILE_TYPE_DE.get(file_type, file_type) if de else file_type),
            (('Dateiformat', 'Content type'), value('content_type')),
            (('Größe', 'Size'), ('Ordnerinhalt nicht rekursiv berechnet' if de else 'Folder contents not recursively calculated') if data.get('directory') else size('size')),
            (('Geändert', 'Modified'), date('modified')), (('Erstellt', 'Created'), date('created')),
            (('Letzter Zugriff', 'Accessed'), date('accessed')),
            (('Eigentümer', 'Owner'), value('owner')), (('Gruppe', 'Group'), value('group')),
            (('Lesen erlaubt', 'Read permitted'), value('read')), (('Schreiben erlaubt', 'Write permitted'), value('write')),
            (('Dateisystem', 'Filesystem'), value('filesystem')), (('Schreibgeschützt', 'Read-only filesystem'), value('readonly')),
            (('Freier Speicher', 'Free space'), size('filesystem_free')),
            (('Gesamter Speicher', 'Total space'), size('filesystem_size'))]
    if data.get('mode') is not None:
        rows.append((('POSIX-Rechte (Provider-Angabe)', 'POSIX mode (provider reported)'), stat.filemode(data['mode'])))
    if data.get('link'):
        rows.append((('Linkziel', 'Link target'), data['link']))
    if 'archive_bytes' in data:
        rows.append((('Inhalt im ZIP', 'ZIP contents'), size('archive_bytes')))
    if 'compressed' in data:
        rows.append((('Komprimiert', 'Compressed'), size('compressed')))
    if 'archive_modified' in data:
        rows.append((('ZIP-Zeitstempel', 'ZIP timestamp'), data['archive_modified']))
    note = ('NAS-/Cloud-Rechte und Zeitstempel stammen vom jeweiligen Provider; POSIX-Rechte können synthetisch sein. Nicht gemeldete Werte werden nicht als 0 oder „Nein“ ausgegeben.' if de else
            'NAS/cloud permissions and timestamps are provider reported; POSIX modes may be synthetic. Missing values are not shown as zero or No.')
    return '\n\n'.join(f'{labels[0 if de else 1]}: {text}' for labels, text in rows) + '\n\n' + note


class PropertiesDialog(QDialog):
    def __init__(self, main, entry):
        super().__init__(main)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.setWindowTitle(main.tr_key('info') + ' · ' + entry.name)
        self.resize(680, 720)
        layout = QVBoxLayout(self)
        self.details = QTextEdit()
        self.details.setReadOnly(True)
        self.details.setTabChangesFocus(True)
        metadata_text = 'Laden …' if main.language == 'de' else 'Loading …'
        size_text = ''
        metadata_pending = True
        metadata_cancel = Event()
        self.finished.connect(metadata_cancel.set)
        opened_identity = None
        pending_count = None

        def update_details(show_size=False):
            scrollbar = self.details.verticalScrollBar()
            position = scrollbar.value()
            follow_size = show_size or (bool(size_text) and position == scrollbar.maximum())
            self.details.setPlainText(f'{metadata_text}\n\n{size_text}' if size_text else metadata_text)
            scrollbar.setValue(scrollbar.maximum() if follow_size else position)

        update_details()
        layout.addWidget(self.details)
        if entry.directory and not entry.member and not entry.link:
            calculate = QPushButton('Ordnergröße berechnen' if main.language == 'de' else 'Calculate folder size')
            calculate.setDefault(True)
            layout.addWidget(calculate)
            cloud_directory = _direct_cloud_directory(main, entry)
            timer = QTimer(self)
            timer.setSingleShot(True)
            timer.setTimerType(Qt.PreciseTimer)
            attempt = None

            def stop_size():
                nonlocal attempt
                if attempt is not None:
                    attempt['cancel'].set()
                    attempt = None
                timer.stop()

            self.finished.connect(stop_size)

            def counted(value, error):
                nonlocal size_text, pending_count
                if not isValid(self.details):
                    return
                observed_identity = value.get('folder_identity') if value else None
                if observed_identity is not None and metadata_pending:
                    pending_count = value
                    return
                calculate.setEnabled(True)
                de = main.language == 'de'
                if isinstance(error, (TimeoutExpired, CloudRequestTimeout)):
                    size_text = ('Zeitüberschreitung bei der Ordnergrößenberechnung. Größe unbekannt. Verbindung prüfen und erneut versuchen.'
                                 if de else 'Folder size calculation timed out. Size unknown. Check the connection and try again.')
                elif error:
                    size_text = str(error)
                elif observed_identity is not None and observed_identity != opened_identity:
                    size_text = ('Ordneridentität stimmt nicht überein. Eigenschaften erneut öffnen.' if de else
                                 'The folder identity no longer matches. Reopen its properties.')
                else:
                    from .ui import human_size
                    if value.get('timed_out'):
                        status = ('Teilresultat (Zeitgrenze erreicht, erneut versuchen)' if de else
                                  'Partial result (time limit reached, try again)')
                    elif value['complete']:
                        status = 'Vollständig' if de else 'Complete'
                    else:
                        status = 'Unvollständig (Grenze oder Zugriffsfehler)' if de else 'Incomplete (limit or access error)'
                    size_text = (f"{status}: {human_size(value['bytes'])} ({value['bytes']} Bytes)\n"
                                 f"{value['files']} {'Dateien' if de else 'files'}, {value['directories']} {'Ordner' if de else 'folders'}, "
                                 f"{value['errors']} {'Zugriffsfehler' if de else 'access errors'}")
                    if value.get('folder_identity_limited'):
                        size_text += ('\nDie Größe gilt für den aktuellen Pfad. Diese Einbindung meldet keine eindeutige Ordnerkennung.'
                                      if de else '\nThe size is for the current path. This mount does not report a stable folder ID.')
                update_details(show_size=True)

            def timed_out():
                if attempt is None:
                    return
                snapshot = attempt['progress']
                stop_size()
                if snapshot is None:
                    counted(None, CloudRequestTimeout('Folder size calculation timed out'))
                else:
                    counted(dict(snapshot, complete=False, timed_out=True), None)

            timer.timeout.connect(timed_out)

            def calculate_size():
                nonlocal size_text, attempt
                from .ui import Task
                # Keep a repeated Enter from reaching Close when Calculate becomes disabled.
                if calculate.hasFocus():
                    self.details.setFocus(Qt.OtherFocusReason)
                calculate.setEnabled(False)
                size_text = 'Ordnergröße wird berechnet …' if main.language == 'de' else 'Calculating folder size …'
                update_details(show_size=True)
                expected = opened_identity
                current = attempt = {'cancel': Event(), 'progress': None}

                def take_snapshot(value):
                    current['progress'] = value

                def measure():
                    if cloud_directory:
                        return selected_directory_size(main, entry, current['cancel'], expected,
                                                       deadline=deadline, progress=take_snapshot)
                    return selected_directory_size(main, entry, current['cancel'], expected)

                def finished(value, error):
                    if attempt is current:
                        stop_size()
                        counted(value, error)

                deadline = monotonic() + CLOUD_SIZE_TIMEOUT
                if cloud_directory:
                    timer.start(round(CLOUD_SIZE_TIMEOUT * 1000))
                task = Task(measure)
                task.signals.result.connect(finished, Qt.QueuedConnection)
                main.start_background(task)
            calculate.clicked.connect(calculate_size)
        close = QPushButton('Schließen' if main.language == 'de' else 'Close')
        close.clicked.connect(self.close)
        layout.addWidget(close)
        from .ui import Task
        task = Task(lambda: display_properties(main, entry, metadata_cancel))
        def done(value, error):
            nonlocal metadata_text, metadata_pending, opened_identity, pending_count
            if not metadata_cancel.is_set() and isValid(self.details):
                metadata_pending = False
                opened_identity = value.get('folder_identity') if value else None
                metadata_text = str(error) if error else format_properties(value, main.language == 'de')
                update_details()
                if pending_count is not None:
                    result, pending_count = pending_count, None
                    counted(result, None)
        task.signals.result.connect(done, Qt.QueuedConnection)
        main.start_background(task)
