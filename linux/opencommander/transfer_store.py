"""Private, durable copy queue and per-file checkpoints (no credentials)."""
import json
import os
from pathlib import Path
import sqlite3
import stat
import threading
import time
import uuid
from contextlib import contextmanager


def allows_alternate_name(job):
    return job.get('conflict') == 'keep' and not any(
        job.get(key) for key in ('archive', 'extraction', 'cloud_target', 'external_unverified'))


def prepare_component_budget(job):
    if 'component_budget' not in job and allows_alternate_name(job):
        from .platform_support import local_component_budget

        directory = job['directory']
        mount = next((guard['mount'] for guard in job['guards'] if guard['path'] == directory), None)
        budget = local_component_budget(Path(directory), mount or {})
        job['component_budget'] = list(budget) if budget is not None else None
    return job.get('component_budget')


class TransferStore:
    def __init__(self, state_dir):
        self.path = Path(state_dir) / 'transfers.sqlite3'
        self.lock = threading.RLock()
        self.error = None
        self._initialize()

    def _initialize(self):
        try:
            # Create with private permissions before SQLite opens the file.
            fd = os.open(self.path, os.O_CREAT | os.O_RDWR, 0o600)
            os.close(fd)
            os.chmod(self.path, 0o600)
            with self.connection() as db:
                if db.execute('PRAGMA user_version').fetchone()[0] not in (0, 1, 2):
                    raise sqlite3.DatabaseError('Unsupported copy queue format')
                db.execute('CREATE TABLE IF NOT EXISTS jobs (id TEXT PRIMARY KEY, data TEXT NOT NULL)')
                db.execute('CREATE TABLE IF NOT EXISTS files (job TEXT, root INTEGER, path TEXT, data TEXT NOT NULL, PRIMARY KEY(job, root, path))')
                db.execute('CREATE TABLE IF NOT EXISTS drive_trees (job TEXT, root INTEGER, data TEXT NOT NULL, PRIMARY KEY(job, root))')
                db.execute('CREATE TABLE IF NOT EXISTS finished_cards (id TEXT PRIMARY KEY, data TEXT NOT NULL)')
                db.execute('CREATE TABLE IF NOT EXISTS smb_times (path TEXT PRIMARY KEY, data TEXT NOT NULL)')
                db.execute('PRAGMA user_version=2')
        except (OSError, sqlite3.Error) as error:
            self.error = str(error)

    def smb_times(self, path):
        with self.lock, self.connection() as db:
            row = db.execute('SELECT data FROM smb_times WHERE path=?', (str(path),)).fetchone()
            return json.loads(row[0]) if row else None

    def save_smb_times(self, rows):
        with self.lock, self.connection() as db:
            db.executemany('INSERT OR REPLACE INTO smb_times VALUES (?, ?)',
                           ((str(path), json.dumps(data)) for path, data in rows))

    def retry_initialization(self):
        with self.lock:
            if self.error is not None:
                self.error = None
                self._initialize()
            return self.error is None

    @contextmanager
    def connection(self):
        if self.error:
            raise RuntimeError('Kopierwarteschlange nicht lesbar / Copy queue unreadable: ' + self.error)
        db = sqlite3.connect(self.path, timeout=10)
        try:
            db.execute('PRAGMA synchronous=FULL')
            with db:
                yield db
        finally:
            db.close()

    def create(self, paths, directory, conflict, guards=None, profiles=None, legacy_staging=None, legacy_totals=None, move=False,
               drop=None, exports=None, drive_files=None, drive_folders=None, native_move=False, target_config=None,
               replacements=None, archive=None, extraction=None, identifier=None, cloud_sources=None,
               cloud_target=None, external_unverified=False, creation=None, cloud_duplicate=None, extra_ntfs_checks=False):
        if identifier is not None and (extraction is None or uuid.UUID(identifier).hex != identifier):
            raise ValueError('Invalid extracted archive job identifier')
        job = dict(id=identifier or uuid.uuid4().hex, created=time.time(), status='queued',
                   sources=[os.path.abspath(path) for path in paths],
                   directory=os.path.abspath(directory), conflict=conflict,
                   guards=guards or [], profiles=profiles or [], roots=None, move=bool(move))
        if extra_ntfs_checks and not move:
            job['extra_ntfs_checks'] = True
        if drop is not None:
            job['drop'] = drop
        if replacements:
            job['replacements'] = replacements
        if archive is not None:
            from .zip_upload import source_path
            job['archive'] = archive
            source = str(source_path(self.path.parent, job))
            job['sources'] = [source]
            if archive.get('replace') is not None:
                job['replacements'] = {source: archive['replace']}
        if extraction is not None:
            job['extraction'] = extraction
        if exports:
            job['exports'] = exports
        if drive_files:
            job['drive_files'] = drive_files
        if drive_folders:
            job['drive_folders'] = drive_folders
        if cloud_sources:
            job['cloud_sources'] = cloud_sources
        if cloud_target:
            job['cloud_target'] = cloud_target
        if cloud_duplicate is not None:
            if (cloud_duplicate not in ('de', 'en') or not cloud_target or conflict != 'keep' or
                    move or replacements or archive or extraction or creation or not job['sources'] or
                    any(Path(path).parent != Path(job['directory']) for path in job['sources'])):
                raise ValueError('Duplizieren benötigt denselben Online-Ordner. / Duplication requires the same online folder.')
            job['cloud_duplicate'] = cloud_duplicate
        if creation is not None:
            if not cloud_target or paths or move or archive is not None or extraction is not None or conflict != 'fail':
                raise ValueError('Online creation requires an exclusive cloud destination')
            from .cloud_targets import creation_source
            name, folder = creation
            job['new_folder' if folder else 'new_file'] = name
            job['sources'] = [str(creation_source(self.path.parent, job))]
        if external_unverified:
            job['external_unverified'] = True
        prepare_component_budget(job)
        if native_move:
            job['native_move'] = True
            job['target_config'] = target_config
        if legacy_staging is not None:
            stage = Path(os.path.abspath(legacy_staging))
            if len(job['sources']) != 1 or stage.parent != Path(job['directory']) or not stage.name.startswith('.OpenCommanderTransfer-'):
                raise ValueError('Invalid legacy staging path')
            job['legacy_staging'] = str(stage)
            if legacy_totals is not None:
                size, files = legacy_totals
                if type(size) is not int or type(files) is not int or size < 0 or files < 0:
                    raise ValueError('Invalid legacy copy totals')
                job['legacy_totals'] = [size, files]
        with self.lock, self.connection() as db:
            db.execute('INSERT INTO jobs VALUES (?, ?)', (job['id'], json.dumps(job)))
        return job

    def save(self, job):
        with self.lock, self.connection() as db:
            # A worker saving a previously loaded job must retain a cancel
            # request that arrived while it was writing or verifying data.
            db.execute("""
                INSERT INTO jobs VALUES (?, ?)
                ON CONFLICT(id) DO UPDATE SET data =
                    CASE WHEN json_extract(jobs.data, '$.cancel_pending')
                        THEN json_set(excluded.data, '$.cancel_pending', json('true'))
                        ELSE excluded.data END
                """, (job['id'], json.dumps(job)))

    def request_cancel(self, identifier):
        with self.lock, self.connection() as db:
            db.execute("UPDATE jobs SET data = json_set(data, '$.cancel_pending', json('true')) WHERE id = ?",
                       (identifier,))

    def record_read_only_trash(self, path):
        source = Path(os.path.abspath(path))
        job = dict(id=uuid.uuid4().hex, created=time.time(), status='blocked',
                   sources=[], directory=str(source.parent), conflict='fail',
                   blocked_trash=str(source), error='The file system is mounted read-only.',
                   last_error_key='history_error_read_only')
        self.save(job)
        return job

    def jobs(self):
        with self.lock, self.connection() as db:
            return sorted((json.loads(row[0]) for row in db.execute('SELECT data FROM jobs')), key=lambda row: row['created'])

    def get(self, identifier):
        with self.lock, self.connection() as db:
            row = db.execute('SELECT data FROM jobs WHERE id=?', (identifier,)).fetchone()
            return json.loads(row[0]) if row else None

    def matching(self, paths, directory, move=False, *, cloud_duplicate=False):
        """Reuse the durable job instead of queueing a copy behind itself."""
        sources = sorted(set(os.path.abspath(path) for path in paths))
        directory = os.path.abspath(directory)
        return next((job for job in self.jobs() if sorted(set(job['sources'])) == sources and
                     job['directory'] == directory and bool(job.get('move')) == bool(move) and
                     bool(job.get('cloud_duplicate')) == cloud_duplicate), None)

    def checkpoint(self, identifier, root, relative, data):
        with self.lock, self.connection() as db:
            db.execute('INSERT OR REPLACE INTO files VALUES (?, ?, ?, ?)',
                       (identifier, root, relative, json.dumps(data)))

    def file(self, identifier, root, relative):
        with self.lock, self.connection() as db:
            row = db.execute('SELECT data FROM files WHERE job=? AND root=? AND path=?',
                             (identifier, root, relative)).fetchone()
            return json.loads(row[0]) if row else None

    def file_checkpoints(self, identifier, root):
        with self.lock, self.connection() as db:
            return {path: json.loads(data) for path, data in db.execute(
                'SELECT path, data FROM files WHERE job=? AND root=?', (identifier, root))}

    def file_checkpoint_count(self, identifier, root):
        with self.lock, self.connection() as db:
            return db.execute('SELECT COUNT(*) FROM files WHERE job=? AND root=?', (identifier, root)).fetchone()[0]

    def save_drive_tree(self, identifier, root, tree):
        # Keep the existing table format for trees obtained from any cloud provider.
        with self.lock, self.connection() as db:
            db.execute('INSERT INTO drive_trees VALUES (?, ?, ?)', (identifier, root, json.dumps(tree)))

    def drive_tree(self, identifier, root):
        with self.lock, self.connection() as db:
            row = db.execute('SELECT data FROM drive_trees WHERE job=? AND root=?', (identifier, root)).fetchone()
            return json.loads(row[0]) if row else None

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

    def interrupted_download_progress(self, job):
        """Restore only locally journalled bytes and file counts after a process exit."""
        roots = job['roots']
        completed = self.completed_totals(job['id'])
        saved_bytes = saved_files = 0
        for index, root in enumerate(roots):
            size, files = (root['size'], root['files']) if root['status'] == 'done' else completed.get(index, (0, 0))
            saved_bytes += size
            saved_files += files
        total = sum(root['size'] for root in roots)
        files_total = sum(root['files'] for root in roots)
        if len(roots) == files_total == 1 and roots[0]['status'] != 'done':
            checkpoint = self.file(job['id'], 0, '.') or {}
            if checkpoint.get('download_sha256'):
                saved_bytes = total
            saved_files = 0  # A single file is counted after confirmed publication.
        return dict(phase='paused', name='', bytes_done=saved_bytes, bytes_total=total,
                    files_done=saved_files, files_total=files_total, download_destination=True)

    def delete(self, identifier):
        with self.lock, self.connection() as db:
            self.delete_job(db, identifier)

    @staticmethod
    def delete_job(db, identifier):
        db.execute('DELETE FROM drive_trees WHERE job=?', (identifier,))
        db.execute('DELETE FROM files WHERE job=?', (identifier,))
        return db.execute('DELETE FROM jobs WHERE id=?', (identifier,)).rowcount

    def finish(self, job, status, *, progress=None, elapsed=0, notice='', unverified_publication=False):
        # Keep only presentation data. Finished cards cannot be resumed and
        # their removal cannot affect a checkpoint or a History record.
        card = {key: job[key] for key in ('id', 'created', 'directory', 'move',
                                        'external_unverified', 'cloud_duplicate', 'new_folder',
                                        'new_file', 'last_error') if key in job}
        failure = (job.get('errors') or [{}])[-1]
        if (failure.get('key') in ('transfer_error_cloud_binding', 'transfer_error_onedrive_folder_unverified')
                and failure.get('message') == card.get('last_error')):
            card['last_error_key'] = failure['key']
        sources = job['sources']
        if archive := job.get('archive'):
            card['archive'] = {key: archive[key] for key in ('name', 'inputs')}
            sources = archive['inputs']
        elif extraction := job.get('extraction'):
            card['extraction'] = {'inputs': extraction['inputs']}
            sources = extraction['inputs']
        elif name := job.get('new_folder') or job.get('new_file'):
            sources = [str(Path(job['directory']) / name)]
        card.update(sources=sources, status=status, progress=progress or job.get('progress'),
                    elapsed=job.get('elapsed', 0) + elapsed, notice=notice)
        if unverified_publication:
            card['unverified_publication'] = True
        with self.lock, self.connection() as db:
            if self.delete_job(db, job['id']):
                db.execute('INSERT INTO finished_cards VALUES (?, ?)', (job['id'], json.dumps(card)))

    def finished_cards(self):
        with self.lock, self.connection() as db:
            return [json.loads(row[0]) for row in db.execute('SELECT data FROM finished_cards')]

    def finished_card(self, identifier):
        with self.lock, self.connection() as db:
            row = db.execute('SELECT data FROM finished_cards WHERE id=?', (identifier,)).fetchone()
            return json.loads(row[0]) if row else None

    def forget_cards(self, identifiers):
        with self.lock, self.connection() as db:
            db.executemany('DELETE FROM finished_cards WHERE id=?', ((identifier,) for identifier in identifiers))


def confined_mount_id(path, *, follow=True):
    """Use a non-recycled kernel mount ID when Snap denies the mount table."""
    import ctypes
    import errno

    # Linux struct statx is a 256-byte ABI. The mask is at offset 0 and the
    # mount ID is at offset 0x90. Keep the full size for kernel writes.
    class Statx(ctypes.Structure):
        _fields_ = [('mask', ctypes.c_uint32), ('before_mount', ctypes.c_uint8 * 140),
                    ('mount_id', ctypes.c_uint64), ('reserved', ctypes.c_uint8 * 104)]

    statx = ctypes.CDLL(None, use_errno=True).statx
    statx.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_uint,
                      ctypes.POINTER(Statx)]
    statx.restype = ctypes.c_int
    unique_mount = 0x4000  # STATX_MNT_ID_UNIQUE, Linux 6.8+
    flags = 0x4000 | 0x800  # AT_STATX_DONT_SYNC | AT_NO_AUTOMOUNT
    result = Statx()
    if not follow:
        flags |= 0x100  # AT_SYMLINK_NOFOLLOW
    if statx(-100, os.fsencode(path), flags, unique_mount, ctypes.byref(result)):
        number = ctypes.get_errno()
        raise OSError(number, os.strerror(number), path)
    if not result.mask & unique_mount:
        raise OSError(errno.ENOTSUP, 'Kernel does not provide unique mount identifiers', path)

    return result.mount_id


def confined_mount_identity(path):
    mount_id = confined_mount_id(path)
    # The counter resets on reboot. Include the boot ID in durable guards
    # and keep filesystem-specific optimizations disabled without metadata.
    boot = uuid.UUID(Path('/proc/sys/kernel/random/boot_id').read_text().strip())
    return dict(root='', filesystem='', device=f'statx:{boot}:{mount_id}')


def mount_identity(path):
    """Stable mount identity without touching a possibly stalled filesystem."""
    if os.name == 'nt':
        from .windows_native import mount_identity as windows_identity
        return windows_identity(path)
    from .filesystem import block_properties, linux_mounts, visible_mount
    path = os.path.abspath(path)
    try:
        candidates = [mount for mount in linux_mounts()
                      if mount.root == path or path.startswith(mount.root.rstrip('/') + '/')]
    except PermissionError:
        if os.environ.get('SNAP_NAME') != 'opencommander':
            raise
        return confined_mount_identity(path)
    if not candidates:
        return None
    root = max((mount.root for mount in candidates), key=len)
    mount = visible_mount([mount for mount in candidates if mount.root == root])
    if mount is None:
        raise OSError('Datenträger am Pfad nicht eindeutig. / Mount at this path is ambiguous: ' + root)
    result = dict(root=root, filesystem=mount.filesystem, device=mount.source)
    properties = block_properties(mount.source)
    filesystem_id = properties.get('ID_FS_UUID')
    partition_id = properties.get('ID_PART_ENTRY_UUID')
    if filesystem_id or partition_id:
        result['volume'] = dict(uuid=filesystem_id or '', partition=partition_id or '', subtree=mount.subtree)
    return result


def same_volume(expected, current):
    if not expected or not current:
        return expected == current
    if 'volume' in expected:
        return all(expected[key] == current.get(key) for key in ('root', 'filesystem', 'volume'))
    # Existing journals and Windows guards use the older mount fields.
    return expected == {key: value for key, value in current.items() if key != 'volume'}


def guards_for(paths):
    return [dict(path=os.path.abspath(path), mount=mount_identity(path)) for path in paths]


def drop_identity(path, *, directory):
    if not directory:
        if __package__:
            from .path_probe import file_stamp
        else:
            # The host GIO script loads its bundled sibling helpers directly.
            from path_probe import file_stamp
        return file_stamp(path.lstat())
    info = path.stat()
    kind = stat.S_IFMT(info.st_mode)
    if kind != stat.S_IFDIR:
        raise NotADirectoryError(str(path))
    return [info.st_dev, info.st_ino, kind]


def probe_conflicts(directory, names):
    """Read just the prospective destinations, including broken links."""
    directory = Path(directory)
    drop_identity(directory, directory=True)
    conflicts = {}
    for name in dict.fromkeys(names):
        if Path(name).name != name or name in ('.', '..'):
            raise ValueError('Invalid destination name')
        try:
            conflicts[name] = drop_identity(directory / name, directory=False)
        except FileNotFoundError:
            continue
    return conflicts


def capture_drop(paths, directory, *, selection=False, remote_target=False):
    """Bind local paths before a conflict dialog or queued wait."""
    from .filesystem import remote_location
    directory = Path(directory)
    local_target = None if remote_target or remote_location(directory) else drop_identity(directory, directory=True)
    sources = {str(path): drop_identity(path, directory=False)
               for path in map(Path, paths) if not remote_location(path)}
    binding = dict(directory=local_target, sources=sources)
    if selection:
        binding['selection'] = True
    return binding


def verify_drop(drop, directory, sources=(), *, guards=None):
    from .operations import SafetyError

    def unchanged(path, expected, *, directory):
        current = drop_identity(Path(path), directory=directory)
        if current == expected:
            return True
        # A remount can allocate a different device number for the same
        # volume. Only a recorded volume identity can justify ignoring it.
        if guards is None or current[1:] != expected[1:]:
            return False
        expected_mount = guards.get(os.path.abspath(path), {}).get('mount')
        return bool(expected_mount and 'volume' in expected_mount and same_volume(expected_mount, mount_identity(path)))

    try:
        target = drop['directory']
        if target is not None and not unchanged(directory, target, directory=True):
            raise OSError('drop directory changed')
        for path in sources:
            proof = drop['sources'].get(str(path))
            if proof is not None and not unchanged(path, proof, directory=False):
                raise OSError('drop source changed')
    except OSError as error:
        if drop.get('selection'):
            raise SafetyError('Quelle oder Ziel der Übertragung hat sich geändert. Wähle die Dateien erneut. / '
                              'The transfer source or destination has changed. Select the files again.') from error
        raise SafetyError('Quelle oder Ziel der Ziehaktion hat sich geändert. Erneut ziehen. / '
                          'The drag source or destination has changed. Drag the files again.') from error
