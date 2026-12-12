"""Export selected Google Workspace files by provider ID, outside the VFS."""
import hashlib
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import time
import unicodedata

from . import cloud_listing, cloud_trash, rclone_runtime
from .external_cloud import config_for, remote_for, root_for
from .operations import SafetyError
from .platform_support import is_link


LIMIT = 10 * 1024**2
EXPORT_FAILED = 'Google-Dokument konnte nicht exportiert werden. / Could not export the Google document.'
MOVE_REQUIRES_ORIGINAL = ('Google-Dokumente können hier als Datei kopiert werden. Verschiebe das Original in Google Drive. / '
                          'Copy Google documents as files here. Move the original in Google Drive.')


def definition(main, entry):
    profile = cloud_trash.location(main, entry.path)
    stamp = entry.cloud_stamp
    if (not entry.google_native or not profile or profile['kind'] != 'drive' or not stamp or
            stamp[2] is not False or stamp[3] != -1 or not re.fullmatch(r'[A-Za-z0-9_-]{1,256}', stamp[1])):
        raise SafetyError(cloud_trash.CHANGED)
    relative = cloud_trash.relative_path(entry.path.relative_to(root_for(main, profile)).as_posix())
    if relative.rsplit('/', 1)[-1] != entry.name:
        raise SafetyError(cloud_trash.CHANGED)
    return dict(config=str(config_for(main, profile)), remote=remote_for(profile, ''), relative=relative, stamp=list(stamp))


def snapshot(path):
    if is_link(path) or not stat.S_ISREG(path.lstat().st_mode):
        raise SafetyError(EXPORT_FAILED)
    with path.open('rb') as stream:
        data = stream.read(LIMIT + 1)
    if not 0 < len(data) <= LIMIT:
        raise SafetyError(EXPORT_FAILED)
    return dict(size=len(data), sha256=hashlib.sha256(data).hexdigest())


def export(selection, target, cancel, check):
    """Fetch into private staging and verify the selected Drive row before and after."""
    config = Path(selection['config'])
    remote = selection['remote']
    stamp = tuple(selection['stamp'])
    identifier = stamp[1]
    if stamp[2] is not False or stamp[3] != -1 or not re.fullmatch(r'[A-Za-z0-9_-]{1,256}', identifier):
        raise SafetyError(cloud_trash.CHANGED)
    parent, _, name = cloud_trash.relative_path(selection['relative']).rpartition('/')
    folder = remote + parent if remote.endswith(':') else remote.rstrip('/') + ('/' + parent if parent else '')
    binary = rclone_runtime.binary()
    if not binary:
        raise SafetyError('Cloud-Backend fehlt. / Cloud backend unavailable.')
    env = cloud_trash.environment()
    base = [binary, '--config', str(config), '--ask-password=false', '--drive-skip-gdocs=false',
            '--drive-show-all-gdocs=false', '--contimeout', '5s', '--timeout', '10s',
            '--retries', '1', '--low-level-retries', '1']
    name_key = unicodedata.normalize('NFC', name).casefold()

    def verify():
        check()
        digest = cloud_trash.configuration_digest(config, remote, 'drive')
        if digest != stamp[0]:
            raise SafetyError(cloud_trash.CHANGED)
        try:
            rows = cloud_listing.query(base + ['lsjson', '--no-mimetype', '--hash', '--', folder], cancel,
                                       time.monotonic() + 20, environment=env)
        except RuntimeError:
            check()  # Translate the query's cancellation to the queue's cancellation result.
            raise
        candidates = [row for row in rows if isinstance(row.get('Name'), str) and
                      unicodedata.normalize('NFC', row['Name']).casefold() == name_key]
        if (len(candidates) != 1 or candidates[0]['Name'] != name or
                cloud_trash.selection_stamp(digest, candidates[0]) != stamp or
                cloud_trash.configuration_digest(config, remote, 'drive') != digest):
            raise SafetyError(cloud_trash.CHANGED)

    with tempfile.TemporaryDirectory(prefix='download-', dir=target.parent) as workspace:
        staged = Path(workspace) / 'payload'
        verify()
        command = base + ['--max-transfer', f'{LIMIT}B', 'backend', 'copyid', '--', remote, identifier, str(staged)]
        with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, env=env) as process:
            try:
                deadline = time.monotonic() + 45
                while process.poll() is None:
                    check()
                    if time.monotonic() >= deadline:
                        raise SafetyError(EXPORT_FAILED)
                    try:
                        process.wait(timeout=.1)
                    except subprocess.TimeoutExpired:
                        continue
                if process.returncode or not staged.exists():
                    raise SafetyError(EXPORT_FAILED)
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait()
        proof = snapshot(staged)
        verify()
        check()
        with staged.open('rb+') as stream:
            os.fsync(stream.fileno())
        os.replace(staged, target)
        return proof


def job_directory(engine, job):
    identifier = job['id']
    if not re.fullmatch(r'[a-f0-9]{32}', identifier):
        raise SafetyError('Invalid Google export job')
    base = engine.state_dir / 'google-exports'
    directory = base / identifier
    if is_link(base) or is_link(directory):
        raise SafetyError('Google export cache changed')
    return directory


def job_source(engine, job, index, source):
    selected = job['exports'].get(str(source))
    if selected is None:
        return source, None
    directory = job_directory(engine, job)
    directory.mkdir(parents=True, mode=0o700, exist_ok=True)
    target = directory / str(index)
    prepared = job.setdefault('prepared_exports', {})
    proof = prepared.get(str(index))
    if proof is None:
        proof = export(selected, target, engine.cancel, engine.check_cancel)
        prepared[str(index)] = proof
        engine.transfers.save(job)
    elif not target.is_file() or snapshot(target) != proof:
        raise SafetyError('Zwischenstand des Google-Exports geändert. / Saved Google export changed.')
    return target, proof['size']


def clean_job(engine, job):
    if job.get('exports'):
        shutil.rmtree(job_directory(engine, job), ignore_errors=True)
