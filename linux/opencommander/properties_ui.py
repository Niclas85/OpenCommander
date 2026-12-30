"""Refresh properties asynchronously; never present directory inode size as content size."""
from datetime import datetime, timezone
from pathlib import Path
import re
import stat
import sys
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
from . import cloud_listing, cloud_targets, cloud_trash, dropbox_exports
from .archives import (ARCHIVE_CHANGED, ARCHIVE_MEMBER_MISSING, archive_format, archive_snapshot, file_member,
                       member_path, member_timestamp)
from .controls import connection_path_label, size_desktop_dialog
from .external_cloud import remote_for, root_for
from .i18n import text
from .desktop import read_only_helper
from .integrations import invoke
from .operations import Cancelled, SafetyError, checked_members, history_error_key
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


def local_volume_properties(path, identity, result):
    """Read the mount of the selected inode, independently of its file permissions."""
    from .filesystem import block_properties, linux_mounts, remote_filesystem, remote_location
    from .provider_mounts import managed

    if sys.platform != 'linux' or not identity or managed(path) or remote_location(path):
        return
    try:
        fd = os.open(path, os.O_PATH | os.O_NOFOLLOW)
        try:
            info = os.fstat(fd)
            if (info.st_dev, info.st_ino, stat.S_IFMT(info.st_mode)) != tuple(identity):
                return
            fields = Path(f'/proc/self/fdinfo/{fd}').read_text().splitlines()
            mount_id = next((line.split(':', 1)[1].strip() for line in fields if line.startswith('mnt_id:')), None)
            mount = next((m for m in linux_mounts() if m.mount_id == mount_id), None)
            if not mount or remote_filesystem(mount.filesystem):
                return
            filesystem = mount.filesystem
            if filesystem == 'fuseblk':
                filesystem = block_properties(mount.source).get('ID_FS_TYPE') or result.get('filesystem') or filesystem
            result['filesystem'] = filesystem
            if mount.readonly:
                result['readonly'] = True
            volume = os.fstatvfs(fd)
            result['readonly'] = bool(result.get('readonly') or volume.f_flag & os.ST_RDONLY)
            unit = volume.f_frsize or volume.f_bsize
            if unit and volume.f_blocks:
                result['filesystem_size'] = unit * volume.f_blocks
                result['filesystem_free'] = unit * volume.f_bavail
        finally:
            os.close(fd)
    except OSError:
        pass  # Confined apps may lack mount metadata. Keep confirmed GIO fields.


def properties(entry):
    if entry.member:
        return archive_properties(entry)
    try:
        data = invoke('properties', str(entry.path))
        identity = data.pop('_native_identity', None)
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
        identity = (info.st_dev, info.st_ino, stat.S_IFMT(info.st_mode)) if not stat.S_ISLNK(info.st_mode) else None
        data = dict(name=entry.name, path=str(entry.path), uri=entry.path.absolute().as_uri(),
                    directory=stat.S_ISDIR(info.st_mode), type='directory' if stat.S_ISDIR(info.st_mode) else 'file',
                    size=info.st_size, modified=info.st_mtime, accessed=info.st_atime,
                    created=getattr(info, 'st_birthtime', None), owner=owner, group=group,
                    mode=info.st_mode, read=os.access(entry.path, os.R_OK, follow_symlinks=False),
                    write=os.access(entry.path, os.W_OK, follow_symlinks=False),
                    link=os.readlink(entry.path) if stat.S_ISLNK(info.st_mode) else None)
        # Access checks and link targets come from separate path lookups.
        # Keep the original stat fields if the entry changed or disappeared.
        try:
            current = entry.path.lstat()
            same = (os.path.samestat(info, current) and info.st_mode == current.st_mode
                    and info.st_ctime_ns == current.st_ctime_ns)
        except OSError:
            same = False
        if not same:
            data.update(read=None, write=None, link=None)
            identity = None
    if identity:
        local_volume_properties(entry.path, identity, data)
        if data.get('readonly'):
            data['write'] = False
    return data


def format_properties(data, de=True, folder_size=None, *, language=None):
    from .ui import human_size

    if language:
        de = language == 'de'
    localized = language not in (None, '', 'de', 'en')

    def label(key, german, english):
        if localized:
            return text(language, key)
        return german if de else english

    unknown = (label('properties_provider_unknown', 'Nicht vom Anbieter gemeldet', 'Not reported by provider')
               if data.get('provider') else
               label('properties_unknown', 'Nicht vom Dateisystem gemeldet', 'Not reported by filesystem'))

    def value(key):
        result = data.get(key)
        if result is None or result == '':
            return unknown
        if isinstance(result, bool):
            return label('properties_yes', 'Ja', 'Yes') if result else label('properties_no', 'Nein', 'No')
        return str(result)

    def date(key):
        result = data.get(key)
        if result is None or (result == 0 and not data.get('provider')):
            return unknown
        try:
            zone = timezone.utc if data.get('archive_format') == 'ZIP' else None
            return datetime.fromtimestamp(result, zone).strftime('%d.%m.%Y %H:%M:%S')
        except (OverflowError, OSError, ValueError):
            return unknown

    def size(key):
        result = data.get(key)
        unit = 'B' if localized else 'Bytes'
        return unknown if result is None else f'{human_size(result)} ({result:,} {unit})'

    def format_rows(rows):
        return '\n\n'.join(f'{label(*labels)}: {detail}' for labels, detail in rows)

    folder = bool(data.get('directory'))
    kind = label('directory', 'Ordner', 'Folder') if folder else label('file', 'Datei', 'File')
    size_description = (folder_size or label('properties_folder_uncalculated',
                     'Ordnerinhalt nicht rekursiv berechnet', 'Folder contents not recursively calculated')) if folder else size('size')
    name_field = (('name', 'Name', 'Name'), value('name'))
    path_field = (('path_label', 'Pfad', 'Path'), value('path'))
    size_field = (('size', 'Größe', 'Size'), size_description)
    created_field = (('properties_created', 'Erstellt', 'Created'), date('created'))
    modified_field = (('properties_modified', 'Geändert', 'Modified'), date('modified'))
    if data.get('provider'):
        if data.get('content_type'):
            kind += ' · ' + data['content_type']
        return format_rows([
            name_field, (('type', 'Typ', 'Type'), kind), path_field, size_field, created_field, modified_field,
            (('properties_provider', 'Anbieter', 'Provider'), value('provider')),
            (('properties_permissions', 'Berechtigungen', 'Permissions'), unknown),
        ])
    if archive_kind := data.get('archive_format'):
        rows = [name_field, path_field, (('properties_archive_format', 'Archivformat', 'Archive format'), archive_kind),
                (('type', 'Typ', 'Type'), kind), modified_field,
                (('properties_archive_readonly', 'Schreibgeschützt', 'Read-only'), value('readonly'))]
        if folder:
            rows += [(('archive_folders', 'Inhalt im Archiv', 'Archive contents'), size('archive_bytes')),
                     (('properties_archive_entries', 'Einträge', 'Entries'), value('archive_entries'))]
        else:
            rows.append(size_field)
            if data.get('compressed') is not None:
                rows.append((('properties_compressed', 'Komprimiert', 'Compressed'), size('compressed')))
        note = label('properties_zip_timestamp_note', 'ZIP-Zeitstempel enthalten keine Zeitzone.',
                     'ZIP timestamps do not specify a time zone.')
        return format_rows(rows) + ('\n\n' + note if archive_kind == 'ZIP' else '')
    file_type = value('type')
    if localized:
        known_types = {'regular': 'file', 'file': 'file', 'directory': 'directory', 'symbolic-link': 'link'}
        if key := known_types.get(file_type):
            file_type = text(language, key)
    rows = [name_field, path_field, (('properties_uri', 'Adresse', 'Address'), value('uri')),
            (('type', 'Typ', 'Type'), file_type),
            (('properties_content_type', 'Dateiformat', 'Content type'), value('content_type')),
            size_field, modified_field, created_field,
            (('properties_accessed', 'Letzter Zugriff', 'Accessed'), date('accessed')),
            (('properties_owner', 'Eigentümer', 'Owner'), value('owner')),
            (('properties_group', 'Gruppe', 'Group'), value('group')),
            (('properties_readable', 'Lesen erlaubt', 'Read permitted'), value('read')),
            (('properties_writable', 'Schreiben erlaubt', 'Write permitted'), value('write')),
            (('properties_filesystem', 'Dateisystem', 'Filesystem'), value('filesystem')),
            (('properties_readonly', 'Schreibgeschützt', 'Read-only filesystem'), value('readonly')),
            (('properties_available', 'Freier Speicher', 'Free space'), size('filesystem_free')),
            (('properties_capacity', 'Gesamter Speicher', 'Total space'), size('filesystem_size'))]
    if data.get('mode') is not None:
        rows.append((('properties_posix_mode', 'POSIX-Rechte (Provider-Angabe)', 'POSIX mode (provider reported)'),
                     stat.filemode(data['mode'])))
    if data.get('link'):
        rows.append((('properties_link_target', 'Linkziel', 'Link target'), data['link']))
    note = label('properties_provider_note',
                 'NAS-/Cloud-Rechte und Zeitstempel stammen vom jeweiligen Provider; POSIX-Rechte können synthetisch sein. '
                 'Nicht gemeldete Werte werden nicht als 0 oder „Nein“ ausgegeben.',
                 'NAS/cloud permissions and timestamps are provider reported; POSIX modes may be synthetic. '
                 'Missing values are not shown as zero or No.')
    return format_rows(rows) + '\n\n' + note


def cloud_selection(main, profile, entry):
    root = root_for(main, profile)
    scope = cloud_trash.remote_scope(main, profile)
    config = Path(scope['config'])
    remote = remote_for(profile, '')
    relative = cloud_trash.relative_path(entry.path.relative_to(root).as_posix())
    section = cloud_trash.configuration_section(config, remote, profile['kind'])
    if (entry.link or not entry.cloud_stamp or relative.rsplit('/', 1)[-1] != entry.name
            or cloud_trash.location(main, entry.path) != profile or entry.cloud_stamp[2] is not entry.directory
            or cloud_trash.section_digest(remote, section) != entry.cloud_stamp[0]):
        raise SafetyError(cloud_trash.CHANGED)
    digest = cloud_trash.section_digest(remote, section, stable_access_token=True)
    return scope, relative, digest


def check_cloud_selection(main, profile, entry, scope, digest, cancel):
    if cancel.is_set():
        raise Cancelled('Abgebrochen / Cancelled')
    if (cloud_trash.location(main, entry.path) != profile or cloud_trash.remote_scope(main, profile) != scope or
            cloud_trash.configuration_digest(Path(scope['config']), remote_for(profile, ''), profile['kind'],
                                             stable_access_token=True) != digest):
        raise SafetyError(cloud_trash.CHANGED)


def verified_cloud_item(entry, rows):
    name = unicodedata.normalize('NFC', entry.name).casefold()
    matches = [row for row in rows if isinstance(row.get('Name'), str) and
               unicodedata.normalize('NFC', row['Name']).casefold() == name]
    if len(matches) != 1:
        raise SafetyError(cloud_trash.CHANGED)
    item = matches[0]
    if (item['Name'] != entry.name or item.get('Path') != entry.name or item.get('ID') != entry.cloud_stamp[1]
            or item.get('IsDir') is not entry.directory or item.get('IsLink') is True or item.get('Deleted') is True):
        raise SafetyError(cloud_trash.CHANGED)
    return item


def cloud_properties(main, profile, entry, selection, cancel):
    scope, relative, digest = selection
    deadline = time.monotonic() + 15
    rows = None
    if not entry.directory and not dropbox_exports.is_export(scope, entry.cloud_stamp):
        command = cloud_trash.provider_command(scope) + [
            'lsjson', '--stat', '--metadata', '--default-time', '0001-01-01T00:00:00Z',
            '--', cloud_trash.scoped_remote(scope, relative)]
        try:
            item = cloud_listing.query(command, cancel, deadline, environment=cloud_trash.environment(), single_item=True)
            if item.get('ID') and item.get('Name'):
                rows = [item]
        except cloud_listing.CloudError as error:
            if error.authentication or error.retryable:
                raise
    if rows is None:
        check_cloud_selection(main, profile, entry, scope, digest, cancel)
        rows = cloud_trash.fresh_rows(scope, relative.rpartition('/')[0], cancel, deadline=deadline, properties=True)
    item = verified_cloud_item(entry, rows)
    if (profile['kind'] == 'drive' and not entry.directory and
            entry.google_native != (item.get('Size') == -1)):
        raise SafetyError(cloud_trash.CHANGED)
    check_cloud_selection(main, profile, entry, scope, digest, cancel)
    metadata = item.get('Metadata') or {}
    created = metadata.get('btime') if isinstance(metadata, dict) else None
    raw_size = item.get('Size')
    content_type = item.get('MimeType')
    mime = content_type.partition(';')[0].strip() if isinstance(content_type, str) else ''

    def timestamp(value):
        if not isinstance(value, str):
            return None
        try:
            parsed = datetime.fromisoformat(value.replace('Z', '+00:00'))
            return parsed.timestamp() if parsed.tzinfo is not None and parsed.year > 1 else None
        except (ValueError, OverflowError, OSError):
            return None

    return dict(name=entry.name, directory=entry.directory,
                path=connection_path_label(entry.path, (profile, root_for(main, profile))),
                provider=cloud_trash.PROVIDER_NAMES[profile['kind']],
                size=raw_size if type(raw_size) is int and 0 <= raw_size < 2**63 else None,
                content_type=mime if len(mime) <= 255 and re.fullmatch(r'[\w!#$&^.+-]+/[\w!#$&^.+-]+', mime, re.ASCII) else None,
                modified=timestamp(item.get('ModTime')), created=timestamp(created))


def cloud_folder_size(main, profile, entry, cancel, *, selection=None, timeout=10, maximum=100_000):
    scope, relative, digest = selection or cloud_selection(main, profile, entry)
    if not entry.directory:
        raise SafetyError(cloud_trash.CHANGED)
    check_cloud_selection(main, profile, entry, scope, digest, cancel)
    flags = ['--drive-skip-shortcuts'] if profile['kind'] == 'drive' else []
    base = cloud_trash.provider_command(scope) + ['lsjson', '--no-mimetype', *flags,
                                                 *cloud_trash.listing_flags(profile['kind'])]
    environment = cloud_trash.environment()

    def check():
        if cancel.is_set():
            raise Cancelled('Abgebrochen / Cancelled')

    def query(folder, deadline):
        check()
        return cloud_listing.query(base + ['--', cloud_trash.scoped_remote(scope, folder)],
                                   cancel, deadline, environment=environment)

    def verify_root(deadline):
        verified_cloud_item(entry, query(relative.rpartition('/')[0], deadline))
        check_cloud_selection(main, profile, entry, scope, digest, cancel)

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
            if child.get('Deleted') is True:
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


def format_folder_size(report, de=True, *, language=None):
    from .ui import human_size

    if language:
        de = language == 'de'
    if language and language not in ('de', 'en'):
        size = human_size(report['bytes'])
        if report['bytes'] >= 1024:
            size += f" ({report['bytes']} B)"
        counts = (f"{text(language, 'files')}: {report['files']} · "
                  f"{text(language, 'folder_size_subfolders')}: {report['directories']}")
        if not report['complete']:
            reason = {'time': 'time_limit', 'entries': 'entry_limit', 'depth': 'depth_limit',
                      'overflow': 'overflow', '': 'read_errors'}[report['limit']]
            size = text(language, 'folder_size_partial').format(
                size=size, entries=report['entries'], errors=report['errors'],
                cause=text(language, 'folder_size_' + reason))
        return size + '\n' + counts

    status = {
        'time': ('Zeitgrenze erreicht', 'Time limit reached'),
        'entries': ('Eintragsgrenze erreicht', 'Entry limit reached'),
        'depth': ('Ordnertiefe erreicht', 'Folder depth limit reached'),
        'overflow': ('Grössenlimit erreicht', 'Size limit reached'),
        '': ('Lesefehler oder unbekannte Dateigrössen', 'Read errors or unknown file sizes'),
    }
    size = f"{human_size(report['bytes'])} ({report['bytes']:,} Bytes)"
    file_count, folder_count = report['files'], report['directories']
    file_label = ('Datei' if file_count == 1 else 'Dateien') if de else ('file' if file_count == 1 else 'files')
    folder_label = 'Unterordner' if de else ('subfolder' if folder_count == 1 else 'subfolders')
    files = f'{file_count} {file_label} · {folder_count} {folder_label}'
    if report['complete']:
        return size + '\n' + files
    cause = status[report['limit']][0 if de else 1]
    entries, errors = report['entries'], report['errors']
    if de:
        entry_label = 'geprüfter Eintrag' if entries == 1 else 'geprüfte Einträge'
        error_label = 'Lesefehler'
    else:
        entry_label = 'entry checked' if entries == 1 else 'entries checked'
        error_label = 'read error' if errors == 1 else 'read errors'
    details = f'{entries} {entry_label} · {errors} {error_label}'
    return ('Teilresultat: ' if de else 'Partial result: ') + size + f'\n{files}\n{cause} · {details}'


CLOUD_QUOTA_FIELDS = ('total', 'used', 'free')


def quota_fields(values):
    result = {}
    for key in (*CLOUD_QUOTA_FIELDS, 'remaining'):
        value = values.get(key)
        if type(value) is int and 0 <= value < 2**63:
            result.setdefault('free' if key == 'remaining' else key, value)
    return result


def cloud_place_properties(main, profile, cancel):
    """Read account metadata only. A provider can omit individual quota fields."""
    scope = cloud_trash.remote_scope(main, profile)
    kind = scope['kind']
    remote = scope['remote'].partition(':')[0] + ':'
    config = Path(scope['config'])
    deadline = time.monotonic() + 20
    lock = main.__dict__.setdefault('cloud_renewal_locks', {}).setdefault(profile['id'], threading.Lock())
    while not lock.acquire(timeout=.1):
        if cancel.is_set() or time.monotonic() >= deadline:
            raise Cancelled()
    try:
        def identity():
            return cloud_trash.configuration_digest(config, remote, kind, stable_access_token=True)

        before = identity()
        command = cloud_trash.provider_command(scope)

        def request(*args):
            return cloud_listing.query([*command, *args, '--json', '--', remote], cancel, deadline,
                                       environment=cloud_trash.environment(), single_item=True, kind=kind)

        quota_checked = False
        try:
            quota = quota_fields(request('about'))
            quota_checked = True
        except cloud_listing.CloudError as error:
            if error.authentication:
                raise
            quota = {}
        from .cloud_account import _account_name, icloud_storage, provider_account
        try:
            account = _account_name(request('config', 'userinfo'))
        except cloud_listing.CloudError as error:
            if error.authentication:
                raise
            account = ''
        apple_quota = kind == 'iclouddrive' and len(quota) < len(CLOUD_QUOTA_FIELDS)
        if (not account or apple_quota) and not cancel.is_set() and time.monotonic() < deadline:
            section = cloud_trash.configuration_section(config, remote, kind)
            if cloud_trash.section_digest(remote, section, stable_access_token=True) != before:
                raise cloud_listing.connection_changed()
            if apple_quota:
                usage = quota_fields(icloud_storage(section, max(.1, min(6, deadline - time.monotonic()))))
                if len(usage) == len(CLOUD_QUOTA_FIELDS):
                    quota = usage
                elif all(quota[key] == usage[key] for key in quota.keys() & usage.keys()):
                    # Keep usable fields when the fallback is partial. Do not
                    # combine snapshots that disagree on an overlapping field.
                    quota.update(usage)
            if not account and not cancel.is_set() and time.monotonic() < deadline:
                from .icloud_batch_rename import SessionRejected
                try:
                    account = provider_account(kind, section, max(.1, min(6, deadline - time.monotonic())))
                except SessionRejected:
                    raise cloud_listing.CloudError('iCloud session rejected', authentication=True) from None
                except (OSError, SafetyError):
                    pass
        if not quota_checked and not quota and not account:
            raise cloud_listing.CloudError('No account information available')
        if identity() != before:
            raise cloud_listing.connection_changed()
        return account, quota
    finally:
        lock.release()


class CloudPlaceDialog(QDialog):
    def __init__(self, main, profile):
        from .ui import Task
        super().__init__(main)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.setWindowTitle(main.tr_key('info') + ' · ' + profile['name'])
        size_desktop_dialog(self, 510, 340)
        layout = QVBoxLayout(self)
        self.details = QTextEdit()
        self.details.setReadOnly(True)
        layout.addWidget(self.details)
        close = QPushButton(main.tr_key('close'))
        close.clicked.connect(self.close)
        layout.addWidget(close)
        self.main = main
        self.profile = dict(profile)
        self.cancel = threading.Event()
        self.finished.connect(lambda _, cancel=self.cancel: cancel.set())
        self.render('connection_checking')
        task = Task(lambda: cloud_place_properties(main, self.profile, self.cancel))
        task.signals.result.connect(self.loaded, Qt.QueuedConnection)
        main.start_background(task)

    def loaded(self, result, error):
        if self.cancel.is_set():
            return
        if self.profile not in self.main.online_profiles + self.main.external_cloud_profiles:
            self.details.setPlainText(self.main.tr_key('cloud_properties_location_changed'))
        elif error:
            self.render('connection_needs_login' if getattr(error, 'authentication', False)
                        else 'connection_unavailable')
        else:
            self.render('connection_active', *result)

    def render(self, status, account='', quota=None):
        from .ui import human_size
        label = self.main.tr_key
        unknown = label('properties_provider_unknown')
        rows = [('properties_provider', cloud_trash.PROVIDER_NAMES[self.profile['kind']]),
                ('cloud_account', account or unknown), ('cloud_status', label(status))]
        values = quota_fields(quota or {})
        for key in CLOUD_QUOTA_FIELDS:
            rows.append(('cloud_' + key, human_size(values[key]) if key in values else unknown))
        self.details.setPlainText('\n\n'.join(f'{label(key)}  {value}' for key, value in rows))


def properties_error(error, language):
    # Helper exceptions can contain private diagnostics. Only pass through
    # classified provider notices and known selection-change messages.
    if isinstance(error, cloud_listing.ProviderNotice):
        return str(error)
    if isinstance(error, SafetyError) and str(error) in (
            ARCHIVE_CHANGED, ARCHIVE_MEMBER_MISSING, FOLDER_CHANGED, cloud_trash.CHANGED):
        return str(error)
    if isinstance(error, cloud_listing.CloudError) and error.authentication:
        return text(language, 'connection_needs_login') + ' · ' + text(language, 'connection_reconnect')
    if isinstance(error, PermissionError):
        return text(language, 'history_error_permission')
    if isinstance(error, TimeoutError):
        return text(language, 'file_info_timeout')
    key = history_error_key(error)
    if key in ('history_error_permission', 'history_error_quota', 'history_error_space',
               'history_error_missing', 'history_error_cancelled'):
        return text(language, key)
    return text(language, 'properties_read_failed')


class PropertiesDialog(QDialog):
    def __init__(self, main, entry):
        super().__init__(main)
        self.setAttribute(Qt.WA_DeleteOnClose)
        self.setObjectName('EntryProperties')
        self.setWindowTitle(main.tr_key('info') + ' · ' + entry.name)
        self.setLayoutDirection(main.layoutDirection())
        size_desktop_dialog(self, 680, 720)
        layout = QVBoxLayout(self)
        self.details = QTextEdit()
        self.details.setReadOnly(True)
        self.details.setPlainText(main.tr_key('loading'))
        layout.addWidget(self.details)
        self.main, self.entry = main, entry
        self.language = main.language
        self.de = self.language == 'de'
        self.closed = False
        self.scan = None
        self.identity = None
        self.data = None
        self.load_cancel = threading.Event()
        self.calculate = None
        profile = cloud_trash.location(main, entry.path) if not entry.member else None
        self.profile = dict(profile) if cloud_targets.supports_readback(profile) else None
        self.pane = main.active if self.profile else None
        self.origin = (self.pane.tabs.current(), self.pane.location()) if self.pane else None
        if entry.directory and not entry.member and not entry.link:
            if self.language in ('de', 'en'):
                self.calculation_title = 'Ordnergröße berechnen' if self.de else 'Calculate folder size'
            else:
                self.calculation_title = main.tr_key('calculate_folder_size')
            self.calculate = QPushButton(self.calculation_title)
            self.calculate.setEnabled(False)
            self.calculate.clicked.connect(self.calculate_folder_size)
            layout.addWidget(self.calculate)
            self.cancel_scan = QPushButton(text(self.language, 'cancel'))
            self.cancel_scan.clicked.connect(self.cancel_folder_size)
            self.cancel_scan.hide()
            layout.addWidget(self.cancel_scan)
        close = QPushButton(main.tr_key('close'))
        close.clicked.connect(self.close)
        layout.addWidget(close)
        from .ui import Task
        def load():
            if self.profile:
                identity = cloud_selection(main, self.profile, entry)
                return cloud_properties(main, self.profile, entry, identity, self.load_cancel), identity
            if entry.cloud_stamp and profile is None and not entry.member:
                raise SafetyError(cloud_trash.CHANGED)
            identity = None
            if self.calculate is not None:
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
            if not self.origin_is_current():
                self.details.setPlainText(self.main.tr_key('cloud_properties_location_changed'))
                return
            if error:
                message = properties_error(error, self.language)
                if message != cloud_trash.CHANGED:
                    label = entry.name if entry.member else str(entry.path)
                    if self.profile:
                        label = connection_path_label(entry.path, (self.profile, root_for(main, self.profile))) or entry.name
                    elif entry.cloud_stamp:
                        label = entry.name
                    message = f"{main.tr_key('info')} · {label}\n{message}"
                self.details.setPlainText(message)
                return
            self.data, self.identity = value
            self.details.setPlainText(format_properties(self.data, self.de, language=self.language))
            if self.calculate is not None:
                self.calculate.setEnabled(bool(self.data.get('directory') and (self.entry.cloud_stamp if self.profile else self.identity)))
        task.signals.result.connect(done, Qt.QueuedConnection)
        main.start_background(task)

    def folder_probe(self, action, cancel, *, timeout):
        request = dict(action=action, path=str(native_path(self.entry.path)), identity=self.identity)
        return read_only_helper('path_probe', request, cancel, timeout=timeout)

    def origin_is_current(self):
        return self.origin is None or (self.pane.tabs.current(), self.pane.location()) == self.origin

    def cancel_folder_size(self):
        if self.scan is not None:
            self.scan.set()
            self.cancel_scan.setEnabled(False)

    def calculate_folder_size(self):
        from .ui import Task
        if self.scan is not None:
            return
        if not self.origin_is_current():
            self.details.setPlainText(self.main.tr_key('cloud_properties_location_changed'))
            self.calculate.setEnabled(False)
            return
        cancel = self.scan = threading.Event()
        progress = text(self.language, 'folder_size_progress')
        self.details.setPlainText(format_properties(self.data, self.de, progress, language=self.language))
        # Repeated Enter must not activate Cancel or Close while the query runs.
        if self.calculate.hasFocus():
            self.details.setFocus(Qt.OtherFocusReason)
        self.calculate.setEnabled(False)
        self.cancel_scan.setEnabled(True)
        self.cancel_scan.show()

        def measure():
            if self.profile:
                return cloud_folder_size(self.main, self.profile, self.entry, cancel, selection=self.identity)
            result = self.folder_probe('folder-size', cancel, timeout=10)
            if result is None:
                raise SafetyError(FOLDER_CHANGED)
            return result

        def counted(value, error):
            if self.closed or not isValid(self.details):
                return
            self.scan = None
            restore_focus = self.details.hasFocus() or self.cancel_scan.hasFocus()
            self.cancel_scan.hide()
            self.calculate.setEnabled(True)
            if restore_focus:
                self.calculate.setFocus(Qt.OtherFocusReason)
            if not self.origin_is_current():
                self.details.setPlainText(self.main.tr_key('cloud_properties_location_changed'))
                self.calculate.setEnabled(False)
                return
            localized = self.language not in ('de', 'en')
            if localized and cancel.is_set():
                message = text(self.language, 'history_error_cancelled')
            elif localized and isinstance(error, TimeoutError):
                message = text(self.language, 'file_info_timeout')
            elif localized and isinstance(error, SafetyError) and str(error) in (FOLDER_CHANGED, cloud_trash.CHANGED):
                message = text(self.language, 'properties_folder_entry_changed')
            elif cancel.is_set():
                message = 'Berechnung abgebrochen.' if self.de else 'Calculation cancelled.'
            elif isinstance(error, TimeoutError):
                message = 'Zeitgrenze erreicht. Der Ordner antwortet nicht rechtzeitig.' if self.de else 'Time limit reached. The folder did not respond in time.'
            else:
                message = (properties_error(error, self.language) if error else
                           format_folder_size(value, language=self.language))
            self.details.setPlainText(format_properties(self.data, self.de, message, language=self.language))

        task = Task(measure)
        task.signals.result.connect(counted, Qt.QueuedConnection)
        self.main.start_background(task)

    def done(self, result):
        self.closed = True
        self.load_cancel.set()
        if self.scan is not None:
            self.scan.set()
        super().done(result)
