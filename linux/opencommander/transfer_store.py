"""Private, durable copy queue and per-file checkpoints (no credentials)."""
import errno
import json
import os
from pathlib import Path
import sqlite3
import stat
import threading
import time
import uuid
from contextlib import contextmanager

from .platform_support import native_path
from .provider_mounts import mount_namespace_path


READ_ONLY_RECOVERY_DATA = 'Transfer recovery data could not be saved because the profile is read-only.'


class TransferStorageFull(OSError):
    """The profile could not persist a transfer checkpoint or receipt."""


def is_full_storage(error):
    return (getattr(error, 'errno', None) == errno.ENOSPC
            or getattr(error, 'winerror', None) in (39, 112)
            or getattr(error, 'sqlite_errorcode', None) == sqlite3.SQLITE_FULL)


class TransferStore:
    def __init__(self, state_dir):
        self.path = native_path(Path(state_dir) / 'transfers.sqlite3')
        self.lock = threading.RLock()
        self.error = None
        self.reopen()

    def reopen(self):
        """Retry opening the existing queue without replacing its database."""
        with self.lock:
            try:
                # Create with private permissions before SQLite opens the file.
                fd = os.open(self.path, os.O_CREAT | os.O_RDWR, 0o600)
                os.close(fd)
                os.chmod(self.path, 0o600)
                with self._connection() as db:
                    if db.execute('PRAGMA user_version').fetchone()[0] not in (0, 1):
                        raise sqlite3.DatabaseError('Unsupported copy queue format')
                    db.execute('CREATE TABLE IF NOT EXISTS jobs (id TEXT PRIMARY KEY, data TEXT NOT NULL)')
                    db.execute('CREATE TABLE IF NOT EXISTS files (job TEXT, root INTEGER, path TEXT, data TEXT NOT NULL, PRIMARY KEY(job, root, path))')
                    db.execute('CREATE TABLE IF NOT EXISTS waiting_smb_trash (id TEXT PRIMARY KEY, data TEXT NOT NULL)')
                    if os.name == 'nt':
                        db.execute('CREATE TABLE IF NOT EXISTS blocked_private_trash (id TEXT PRIMARY KEY, data TEXT NOT NULL)')
                    db.execute('PRAGMA user_version=1')
            except (OSError, sqlite3.Error) as error:
                self.error = str(error)
            else:
                self.error = None
            return self.error

    def connection(self):
        if self.error:
            raise RuntimeError('Kopierwarteschlange nicht lesbar / Copy queue unreadable: ' + self.error)
        return self._connection()

    @contextmanager
    def _connection(self):
        db = sqlite3.connect(self.path, timeout=10)
        try:
            db.execute('PRAGMA synchronous=FULL')
            try:
                with db:
                    yield db
            except sqlite3.Error as error:
                if is_full_storage(error):
                    raise TransferStorageFull(errno.ENOSPC, 'Transfer queue storage is full') from error
                if getattr(error, 'sqlite_errorcode', 0) & 0xFF == sqlite3.SQLITE_READONLY:
                    raise PermissionError(READ_ONLY_RECOVERY_DATA) from error
                raise
        finally:
            db.close()

    def create(self, paths, directory, conflict, guards=None, profiles=None, legacy_staging=None,
               legacy_totals=None, move=False, *, archive=None, destination_before_conflict=None,
               drive_copy_selections=None, dropbox_source_selections=None, icloud_source_selections=None,
               drive_export=None, drive_rename=None, drive_rename_target=None, extra_ntfs_checks=False, early_folder_copy=False):
        job = dict(id=uuid.uuid4().hex, created=time.time(), status='queued',
                   sources=[str(mount_namespace_path(path)) for path in paths],
                   directory=str(mount_namespace_path(directory)), conflict=conflict,
                   guards=guards or [], profiles=profiles or [], roots=None, move=bool(move))
        if os.name == 'nt':
            identities = {}
            for guard in job['guards']:
                mount = guard.get('mount')
                path = guard['path']
                if path in job['sources'] and mount and mount['filesystem'].casefold() == 'ntfs':
                    identities[path] = source_identity(path)
            if identities:
                job['source_identities'] = identities
            target_mount = next((guard['mount'] for guard in job['guards']
                                 if Path(guard['path']) == Path(job['directory'])), None)
            if target_mount is None:
                target_mount = mount_identity(job['directory'])
            filesystem = (target_mount or {}).get('filesystem', '').casefold()
            if extra_ntfs_checks and filesystem == 'ntfs':
                job['extra_ntfs_checks'] = True
            if (early_folder_copy and filesystem in ('ntfs', 'exfat') and len(paths) == 1
                    and not move and conflict == 'keep' and not archive and not drive_export
                    and legacy_totals is None and not profiles):
                job['early_folder_copy'] = True
            if destination_before_conflict is not None:
                from .operations import SafetyError
                if directory_identity(job['directory']) != destination_before_conflict:
                    raise SafetyError('Der Zielordner wurde geändert. Kopiervorgang erneut starten / '
                                      f'The destination folder changed. Start the transfer again: {job["directory"]}')
                job['destination_identity'] = destination_before_conflict
            elif target_mount and target_mount['filesystem'].casefold() == 'ntfs':
                identity = directory_identity(job['directory'])
                if identity is not None:
                    job['destination_identity'] = identity
        if archive is not None:
            job['archive'] = archive
        if drive_export is not None:
            job['drive_export'] = drive_export
        if drive_rename is not None:
            job['drive_rename'] = drive_rename
            if drive_rename_target is not None:
                job['drive_rename_target'] = str(mount_namespace_path(drive_rename_target))
        if legacy_staging is not None:
            stage = mount_namespace_path(legacy_staging)
            if len(job['sources']) != 1 or stage.parent != Path(job['directory']) or not stage.name.startswith('.OpenCommanderTransfer-'):
                raise ValueError('Invalid legacy staging path')
            job['legacy_staging'] = str(stage)
            if legacy_totals is not None:
                size, files = legacy_totals
                if type(size) is not int or type(files) is not int or size < 0 or files < 0:
                    raise ValueError('Invalid legacy copy totals')
                job['legacy_totals'] = [size, files]
        if drive_copy_selections:
            job['drive_copy_selections'] = drive_copy_selections
        if dropbox_source_selections:
            job['dropbox_source_selections'] = dropbox_source_selections
        if icloud_source_selections:
            job['icloud_source_selections'] = icloud_source_selections
        self.save(job)
        return job

    def save(self, job):
        with self.lock, self.connection() as db:
            db.execute('INSERT OR REPLACE INTO jobs VALUES (?, ?)', (job['id'], json.dumps(job)))

    def pause_after_storage_failure(self, identifiers):
        """Persist the last durable version for explicit, manual resumption."""
        paused = []
        with self.lock, self.connection() as db:
            for identifier in identifiers:
                row = db.execute('SELECT data FROM jobs WHERE id=?', (identifier,)).fetchone()
                if row is None:
                    continue
                job = json.loads(row[0])
                if 'completion_receipt' not in job:
                    job.update(status='paused', error=None, manual_pause=True)
                    db.execute('UPDATE jobs SET data=? WHERE id=?', (json.dumps(job), identifier))
                paused.append(job)
        return paused

    def save_blocked_private_trash(self, source, error):
        source = Path(source)
        # Store failed attempts separately from executable transfers. Older versions
        # must never interpret a recorded deletion as a pending file copy or move.
        job = dict(id=uuid.uuid4().hex, created=time.time(), sources=[str(source)], directory=str(source.parent),
                   status='blocked', error=str(error), blocked_private_trash=True)
        with self.lock, self.connection() as db:
            db.execute('INSERT INTO blocked_private_trash VALUES (?, ?)', (job['id'], json.dumps(job)))
        return job

    def blocked_private_trash(self):
        with self.lock, self.connection() as db:
            rows = db.execute('SELECT data FROM blocked_private_trash ORDER BY rowid')
            return [json.loads(data) for data, in rows]

    def dismiss_blocked_private_trash(self, identifier):
        with self.lock, self.connection() as db:
            db.execute('DELETE FROM blocked_private_trash WHERE id=?', (identifier,))

    def save_waiting_smb_trash(self, paths):
        from .operations import SafetyError

        targets = guards_for(paths)
        for target in targets:
            if (target.get('mount') or {}).get('filesystem') != 'smb':
                raise SafetyError('Ursprüngliche SMB-Freigabe nicht verfügbar / Original SMB share unavailable')
            target['identity'] = source_identity(target['path'], track_changes=True)
        request = dict(id=uuid.uuid4().hex, targets=targets)
        with self.lock, self.connection() as db:
            db.execute('INSERT INTO waiting_smb_trash VALUES (?, ?)', (request['id'], json.dumps(request)))
        return request

    def waiting_smb_trash(self):
        with self.lock, self.connection() as db:
            return [json.loads(data) for data, in db.execute('SELECT data FROM waiting_smb_trash ORDER BY rowid')]

    def take_waiting_smb_trash(self, identifier):
        with self.lock, self.connection() as db:
            return db.execute('DELETE FROM waiting_smb_trash WHERE id=?', (identifier,)).rowcount == 1

    def claim_waiting_smb_trash(self, request):
        from .operations import Cancelled, SafetyError

        if not self.take_waiting_smb_trash(request['id']):
            raise Cancelled('Abgebrochen / Cancelled')
        for target in request['targets']:
            path = target['path']
            if mount_identity(path) != target['mount']:
                raise SafetyError('Ursprüngliche SMB-Freigabe nicht verfügbar / Original SMB share unavailable')
            try:
                identity = source_identity(path, track_changes=True)
            except OSError:
                identity = None
            if identity != target['identity']:
                raise SafetyError('Ausgewähltes SMB-Element wurde geändert / Selected SMB item changed: ' + path)

    def jobs(self):
        with self.lock, self.connection() as db:
            return sorted((json.loads(row[0]) for row in db.execute('SELECT data FROM jobs')), key=lambda row: row['created'])

    def get(self, identifier):
        with self.lock, self.connection() as db:
            row = db.execute('SELECT data FROM jobs WHERE id=?', (identifier,)).fetchone()
            return json.loads(row[0]) if row else None

    def matching(self, paths, directory, move=False):
        """Reuse the durable job instead of queueing a copy behind itself."""
        sources = sorted({str(mount_namespace_path(path)) for path in paths})
        directory = str(mount_namespace_path(directory))
        return next((job for job in self.jobs() if sorted(set(job['sources'])) == sources and
                     job['directory'] == directory and bool(job.get('move')) == bool(move)), None)

    def checkpoint(self, identifier, root, relative, data):
        with self.lock, self.connection() as db:
            db.execute('INSERT OR REPLACE INTO files VALUES (?, ?, ?, ?)',
                       (identifier, root, relative, json.dumps(data)))

    def file(self, identifier, root, relative):
        with self.lock, self.connection() as db:
            row = db.execute('SELECT data FROM files WHERE job=? AND root=? AND path=?',
                             (identifier, root, relative)).fetchone()
            return json.loads(row[0]) if row else None

    def checkpoints(self, identifier, root):
        with self.lock, self.connection() as db:
            return {path: json.loads(data) for path, data in db.execute(
                'SELECT path, data FROM files WHERE job=? AND root=?', (identifier, root))}

    def completed_totals(self, identifier):
        """Count durable checkpoints locally, without touching mounted files."""
        import stat
        totals = {}
        with self.lock, self.connection() as db:
            for root, raw in db.execute('SELECT root, data FROM files WHERE job=?', (identifier,)):
                data = json.loads(raw)
                mode, size, _ = data['source']
                if data.get('complete') and not stat.S_ISDIR(mode):
                    count = totals.setdefault(root, [0, 0])
                    count[0] += size if stat.S_ISREG(mode) else 0
                    count[1] += 1
        return totals

    def delete(self, identifier):
        with self.lock, self.connection() as db:
            db.execute('DELETE FROM files WHERE job=?', (identifier,))
            db.execute('DELETE FROM jobs WHERE id=?', (identifier,))


def mount_identity(path):
    """Stable mount identity without touching a possibly stalled filesystem."""
    if os.name == 'nt':
        from .windows_native import mount_identity as windows_identity
        return windows_identity(path)
    import re
    path = Path(os.path.abspath(path))
    result = None
    for line in Path('/proc/self/mountinfo').read_text().splitlines():
        before, after = line.split(' - ', 1)
        root = Path(re.sub(r'\\([0-7]{3})', lambda match: chr(int(match[1], 8)), before.split()[4]))
        if root == path or root in path.parents:
            if result is None or len(root.parts) > len(Path(result['root']).parts):
                fields = after.split()
                result = dict(root=str(root), filesystem=fields[0], device=fields[1])
    return result


def directory_identity(path):
    try:
        info = native_path(path).stat()
    except FileNotFoundError:
        return None
    if not stat.S_ISDIR(info.st_mode):
        return None
    return [info.st_dev, info.st_ino, info.st_birthtime_ns]


def source_identity(path, *, track_changes=False):
    info = native_path(path).lstat()
    identity = [info.st_dev, info.st_ino, info.st_birthtime_ns, stat.S_IFMT(info.st_mode)]
    if track_changes:
        identity.extend((info.st_size, info.st_mtime_ns))
    return identity


def guards_for(paths):
    return [dict(path=str(mount_namespace_path(path)), mount=mount_identity(path)) for path in paths]
