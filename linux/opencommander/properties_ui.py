"""Refresh properties asynchronously; never present directory inode size as content size."""
from datetime import datetime, timezone
import stat
import os
if os.name != 'nt':
    import pwd
    import grp
from PySide6.QtCore import Qt
from PySide6.QtWidgets import QDialog, QVBoxLayout, QTextEdit, QPushButton
from shiboken6 import isValid
from .archives import (ARCHIVE_MEMBER_MISSING, archive_format, archive_snapshot, file_member,
                       member_path, member_timestamp)
from .controls import size_desktop_dialog
from .integrations import invoke
from .operations import SafetyError, checked_members


def archive_properties(entry):
    data = dict(name=entry.name, path=f'{entry.path}!/{entry.member}', directory=entry.directory,
                archive_format=archive_format(entry.path), readonly=True, write=False)
    with archive_snapshot(entry.path, entry.archive_stamp) as (archive, _):
        entries = checked_members(archive)
        if entry.directory:
            prefix = entry.member.rstrip('/') + '/'
            contents = []
            directory = None
            for item in entries:
                name = member_path(item)
                if name == prefix:
                    directory = item
                elif name.startswith(prefix):
                    contents.append(item)
            if not contents and directory is None:
                raise SafetyError(ARCHIVE_MEMBER_MISSING)
            data.update(archive_bytes=sum(item.file_size for item in contents if not item.is_dir()),
                        archive_entries=len(contents), modified=member_timestamp(directory) if directory else None)
        else:
            item = file_member(entries, entry.member)
            data.update(size=item.file_size, compressed=getattr(item, 'compress_size', None),
                        modified=member_timestamp(item))
    return data


def properties(entry):
    if entry.member:
        return archive_properties(entry)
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


def format_properties(data, de=True):
    from .ui import human_size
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
            zone = timezone.utc if data.get('archive_format') == 'ZIP' else None
            return datetime.fromtimestamp(result, zone).strftime('%d.%m.%Y %H:%M:%S')
        except (OverflowError, OSError, ValueError):
            return unknown
    def size(key):
        result = data.get(key)
        return unknown if result is None else f'{human_size(result)} ({result:,} Bytes)'
    def format_rows(rows):
        return '\n\n'.join(f'{labels[0 if de else 1]}: {text}' for labels, text in rows)
    if archive_kind := data.get('archive_format'):
        rows = [(('Name', 'Name'), value('name')), (('Pfad', 'Path'), value('path')),
                (('Archivformat', 'Archive format'), archive_kind),
                (('Typ', 'Type'), ('Ordner' if de else 'Folder') if data['directory'] else ('Datei' if de else 'File')),
                (('Geändert', 'Modified'), date('modified')),
                (('Schreibgeschützt', 'Read-only'), value('readonly'))]
        if data['directory']:
            rows += [(('Inhalt im Archiv', 'Archive contents'), size('archive_bytes')),
                     (('Einträge', 'Entries'), value('archive_entries'))]
        else:
            rows.append((('Größe', 'Size'), size('size')))
            if data.get('compressed') is not None:
                rows.append((('Komprimiert', 'Compressed'), size('compressed')))
        note = ('\n\nZIP-Zeitstempel enthalten keine Zeitzone.' if de else '\n\nZIP timestamps do not specify a time zone.')
        return format_rows(rows) + (note if archive_kind == 'ZIP' else '')
    rows = [(('Name', 'Name'), value('name')), (('Pfad', 'Path'), value('path')),
            (('Adresse', 'Address'), value('uri')), (('Typ', 'Type'), value('type')),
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
    note = ('NAS-/Cloud-Rechte und Zeitstempel stammen vom jeweiligen Provider; POSIX-Rechte können synthetisch sein. Nicht gemeldete Werte werden nicht als 0 oder „Nein“ ausgegeben.' if de else
            'NAS/cloud permissions and timestamps are provider reported; POSIX modes may be synthetic. Missing values are not shown as zero or No.')
    return format_rows(rows) + '\n\n' + note


class PropertiesDialog(QDialog):
    def __init__(self, main, entry):
        super().__init__(main)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.setWindowTitle(main.tr_key('info') + ' · ' + entry.name)
        size_desktop_dialog(self, 680, 720)
        layout = QVBoxLayout(self)
        self.details = QTextEdit()
        self.details.setReadOnly(True)
        self.details.setPlainText('Laden …' if main.language == 'de' else 'Loading …')
        layout.addWidget(self.details)
        if entry.directory and not entry.member and not entry.link:
            calculate = QPushButton('Ordnergröße berechnen' if main.language == 'de' else 'Calculate folder size')
            layout.addWidget(calculate)
            def calculate_size():
                from .ui import Task
                calculate.setEnabled(False)
                task = Task(lambda: invoke('directory-size', str(entry.path)))
                def counted(value, error):
                    if not isValid(self.details):
                        return
                    calculate.setEnabled(True)
                    if error:
                        self.details.append('')
                        self.details.insertPlainText(str(error))
                        return
                    from .ui import human_size
                    de = main.language == 'de'
                    status = ('Vollständig' if de else 'Complete') if value['complete'] else ('Unvollständig (Grenze oder Zugriffsfehler)' if de else 'Incomplete (limit or access error)')
                    self.details.append(f"\n{status}: {human_size(value['bytes'])} ({value['bytes']} Bytes)\n"
                                        f"{value['files']} {'Dateien' if de else 'files'}, {value['directories']} {'Ordner' if de else 'folders'}, "
                                        f"{value['errors']} {'Zugriffsfehler' if de else 'access errors'}")
                task.signals.result.connect(counted)
                main.start_background(task)
            calculate.clicked.connect(calculate_size)
        close = QPushButton('Schließen' if main.language == 'de' else 'Close')
        close.clicked.connect(self.close)
        layout.addWidget(close)
        from .ui import Task
        task = Task(lambda: properties(entry))
        def done(value, error):
            if isValid(self.details):
                self.details.setPlainText(str(error) if error else format_properties(value, main.language == 'de'))
        task.signals.result.connect(done)
        main.start_background(task)
