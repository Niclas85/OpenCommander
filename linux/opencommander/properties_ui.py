"""Refresh properties asynchronously; never present directory inode size as content size."""
from datetime import datetime, timezone
import stat
import os
import threading
import time
import unicodedata
if os.name != 'nt':
    import pwd
    import grp
from PySide6.QtCore import Qt
from PySide6.QtWidgets import QDialog, QVBoxLayout, QTextEdit, QPushButton
from shiboken6 import isValid
from .archives import (ARCHIVE_MEMBER_MISSING, archive_format, archive_snapshot, file_member,
                       member_path, member_timestamp)
from .controls import size_desktop_dialog
from .desktop import read_only_helper
from .integrations import invoke
from .operations import Cancelled, SafetyError, checked_members
from .path_probe import FOLDER_CHANGED, FolderReport, RECOVERY_DIRECTORY
from .platform_support import native_path


def archive_properties(entry):
    origin = entry.archive_view.origin if entry.archive_view else entry.path
    data = dict(name=entry.name, path=f'{origin}!/{entry.member}', directory=entry.directory,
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


def format_properties(data, de=True, folder_size=None):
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
    if data.get('directory'):
        size_description = folder_size or ('Ordnerinhalt nicht rekursiv berechnet' if de else 'Folder contents not recursively calculated')
    else:
        size_description = size('size')
    rows = [(('Name', 'Name'), value('name')), (('Pfad', 'Path'), value('path')),
            (('Adresse', 'Address'), value('uri')), (('Typ', 'Type'), value('type')),
            (('Dateiformat', 'Content type'), value('content_type')),
            (('Größe', 'Size'), size_description),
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


def cloud_folder_size(main, profile, entry, cancel, *, timeout=10, maximum=100_000):
    from . import cloud_listing, cloud_trash, rclone_runtime
    from .external_cloud import config_for, remote_for, root_for

    kind = profile['kind']
    config = config_for(main, profile)
    remote = remote_for(profile, '')
    digest = cloud_trash.configuration_digest(config, remote, kind)
    if not entry.cloud_stamp or entry.cloud_stamp[0] != digest or not entry.cloud_stamp[2]:
        raise SafetyError(cloud_trash.CHANGED)
    relative = cloud_trash.relative_path(entry.path.relative_to(root_for(main, profile)).as_posix())
    binary = rclone_runtime.binary()
    if not binary:
        raise RuntimeError('Cloud-Backend fehlt. / Cloud backend unavailable.')
    base = [binary, '--config', str(config), '--ask-password=false', 'lsjson', '--no-mimetype',
            '--contimeout', '5s', '--timeout', '10s', '--retries', '1', '--low-level-retries', '1']
    if kind == 'drive':
        base += ['--drive-skip-shortcuts']
    environment = cloud_trash.environment()

    def check():
        if cancel.is_set():
            raise Cancelled('Abgebrochen / Cancelled')

    def query(folder, deadline):
        check()
        return cloud_listing.query(base + cloud_trash.listing_flags(kind) + ['--', remote_for(profile, folder)],
                                   cancel, deadline, environment=environment)

    def verify_root(deadline):
        name = unicodedata.normalize('NFC', entry.name).casefold()
        rows = query(relative.rpartition('/')[0], deadline)
        matches = [row for row in rows if isinstance(row.get('Name'), str) and
                   unicodedata.normalize('NFC', row['Name']).casefold() == name]
        if (not cloud_trash.matching_selection(digest, entry, matches) or
                cloud_trash.location(main, entry.path) != profile or
                cloud_trash.configuration_digest(config, remote, kind) != digest):
            raise SafetyError(cloud_trash.CHANGED)

    deadline = time.monotonic() + timeout
    scan_deadline = deadline - min(1, timeout / 10)
    verify_root(scan_deadline)
    report = FolderReport()
    pending = [(relative, 0)]
    seen = {entry.cloud_stamp[1]}
    while pending and report.within(scan_deadline, maximum):
        folder, depth = pending.pop()
        if depth >= 100:
            report.limit = 'depth'
            break
        try:
            children = query(folder, scan_deadline)
        except cloud_listing.CloudError:
            check()
            if time.monotonic() >= scan_deadline:
                report.limit = 'time'
                break
            report.errors += 1
            continue
        for child in children:
            check()
            if not report.within(scan_deadline, maximum):
                break
            report.entries += 1
            name = child.get('Name')
            identifier = child.get('ID')
            directory = child.get('IsDir')
            if (not isinstance(name, str) or name != child.get('Path') or '/' in name or
                    not isinstance(identifier, str) or not identifier or type(directory) is not bool):
                report.errors += 1
                continue
            try:
                cloud_trash.relative_path(name)
            except SafetyError:
                report.errors += 1
                continue
            if directory and RECOVERY_DIRECTORY.fullmatch(name):
                continue
            if child.get('IsLink') is True:
                continue
            if identifier in seen:
                report.errors += 1
                continue
            seen.add(identifier)
            if directory:
                report.directories += 1
                pending.append((folder + '/' + name, depth + 1))
            else:
                report.add_file(child.get('Size'))
    verify_root(deadline)
    check()
    return report.result()


def format_folder_size(report, de):
    from .ui import human_size
    status = {
        'time': ('Zeitgrenze erreicht', 'Time limit reached'),
        'entries': ('Eintragsgrenze erreicht', 'Entry limit reached'),
        'depth': ('Ordnertiefe erreicht', 'Folder depth limit reached'),
        'overflow': ('Grössenlimit erreicht', 'Size limit reached'),
        '': ('Lesefehler oder unbekannte Dateigrössen', 'Read errors or unknown file sizes'),
    }
    size = f"{human_size(report['bytes'])} ({report['bytes']:,} Bytes)"
    files = f"{report['files']} Dateien · {report['directories']} Unterordner" if de else f"{report['files']} files · {report['directories']} subfolders"
    if report['complete']:
        return size + '\n' + files
    cause = status[report['limit']][0 if de else 1]
    details = (f"{report['entries']} geprüfte Einträge · {report['errors']} Lesefehler" if de else
               f"{report['entries']} entries checked · {report['errors']} read errors")
    return ('Teilresultat: ' if de else 'Partial result: ') + size + f'\n{files}\n{cause} · {details}'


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
        self.main, self.entry = main, entry
        self.de = main.language == 'de'
        self.closed = False
        self.scan = None
        self.identity = None
        self.data = None
        self.load_cancel = threading.Event()
        self.calculate = None
        from . import cloud_trash
        self.profile = cloud_trash.location(main, entry.path) if entry.directory and not entry.member and not entry.link else None
        if entry.directory and not entry.member and not entry.link:
            self.calculation_title = 'Ordnergröße berechnen' if self.de else 'Calculate folder size'
            self.calculate = QPushButton(self.calculation_title)
            self.calculate.setEnabled(False)
            self.calculate.clicked.connect(self.calculate_folder_size)
            layout.addWidget(self.calculate)
        close = QPushButton('Schließen' if main.language == 'de' else 'Close')
        close.clicked.connect(self.close)
        layout.addWidget(close)
        from .ui import Task
        def load():
            identity = None
            if self.calculate is not None and not self.profile:
                try:
                    identity = self.folder_probe('folder-identity', self.load_cancel, timeout=4)
                except (OSError, Cancelled):
                    pass
            if self.load_cancel.is_set():
                raise Cancelled('Abgebrochen / Cancelled')
            return properties(entry), identity

        task = Task(load)
        def done(value, error):
            if self.closed or not isValid(self.details):
                return
            if error:
                self.details.setPlainText(str(error))
                return
            self.data, self.identity = value
            self.details.setPlainText(format_properties(self.data, self.de))
            if self.calculate is not None:
                self.calculate.setEnabled(bool(self.data.get('directory') and (self.entry.cloud_stamp if self.profile else self.identity)))
        task.signals.result.connect(done, Qt.QueuedConnection)
        main.start_background(task)

    def folder_probe(self, action, cancel, *, timeout):
        request = dict(action=action, path=str(native_path(self.entry.path)), identity=self.identity)
        return read_only_helper('path_probe', request, cancel, timeout=timeout)

    def calculate_folder_size(self):
        from .ui import Task
        if self.scan is not None:
            self.scan.set()
            self.calculate.setEnabled(False)
            return
        cancel = self.scan = threading.Event()
        progress = 'Ordnergröße wird berechnet …' if self.de else 'Calculating folder size …'
        self.details.setPlainText(format_properties(self.data, self.de, progress))
        self.calculate.setText('Abbrechen' if self.de else 'Cancel')

        def measure():
            if self.profile:
                return cloud_folder_size(self.main, self.profile, self.entry, cancel)
            result = self.folder_probe('folder-size', cancel, timeout=10)
            if result is None:
                raise SafetyError(FOLDER_CHANGED)
            return result

        def counted(value, error):
            if self.closed or not isValid(self.details):
                return
            self.scan = None
            self.calculate.setText(self.calculation_title)
            self.calculate.setEnabled(True)
            if cancel.is_set():
                message = 'Berechnung abgebrochen.' if self.de else 'Calculation cancelled.'
            elif isinstance(error, TimeoutError):
                message = 'Zeitgrenze erreicht. Der Ordner antwortet nicht rechtzeitig.' if self.de else 'Time limit reached. The folder did not respond in time.'
            else:
                message = str(error) if error else format_folder_size(value, self.de)
            self.details.setPlainText(format_properties(self.data, self.de, message))

        task = Task(measure)
        task.signals.result.connect(counted, Qt.QueuedConnection)
        self.main.start_background(task)

    def done(self, result):
        self.closed = True
        self.load_cancel.set()
        if self.scan is not None:
            self.scan.set()
        super().done(result)
