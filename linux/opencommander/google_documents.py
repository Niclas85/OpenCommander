"""Bind Google Drive operations to a selected provider file and its type."""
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
    if not profile or profile['kind'] != 'drive' or entry.directory or entry.link or entry.member:
        if entry.google_native:
            raise SafetyError(cloud_trash.CHANGED)
        return None
    stamp = entry.cloud_stamp
    require_type(stamp, native=entry.google_native)
    relative = cloud_trash.relative_path(entry.path.relative_to(root_for(main, profile)).as_posix())
    if relative.rsplit('/', 1)[-1] != entry.name:
        raise SafetyError(cloud_trash.CHANGED)
    return dict(config=str(config_for(main, profile)), remote=remote_for(profile, ''), relative=relative, stamp=list(stamp))


def require_type(stamp, *, native):
    if (not stamp or stamp[2] is not False or type(stamp[3]) is not int or
            not (stamp[3] == -1 if native else 0 <= stamp[3] < 2**63 - 1) or
            not re.fullmatch(r'[A-Za-z0-9_-]{1,256}', stamp[1])):
        raise SafetyError(cloud_trash.CHANGED)


def provider_checksum(stamp):
    hashes = stamp[5]
    for algorithm, length in (('sha256', 64), ('sha1', 40), ('md5', 32)):
        value = hashes.get(algorithm) if isinstance(hashes, dict) else None
        if isinstance(value, str) and re.fullmatch(r'[a-fA-F0-9]{' + str(length) + '}', value):
            return algorithm, value.lower()
    return None, None


def snapshot(path, *, limit=LIMIT, minimum=1, algorithm='sha256', check=None):
    if is_link(path) or not stat.S_ISREG(path.lstat().st_mode):
        raise SafetyError(EXPORT_FAILED)
    digest = hashlib.new(algorithm, usedforsecurity=(algorithm == 'sha256'))
    size = 0
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(min(1024**2, limit - size + 1)), b''):
            if check is not None:
                check()
            size += len(block)
            if size > limit:
                raise SafetyError(EXPORT_FAILED)
            digest.update(block)
    if size < minimum:
        raise SafetyError(EXPORT_FAILED)
    return {'size': size, algorithm: digest.hexdigest()}


def command(config):
    binary = rclone_runtime.binary()
    if not binary:
        raise SafetyError('Cloud-Backend fehlt. / Cloud backend unavailable.')
    return [binary, '--config', str(config), '--ask-password=false', '--drive-show-all-gdocs=false',
            '--contimeout', '5s', '--timeout', '10s', '--retries', '1', '--low-level-retries', '1']


def verify(selection, cancel, check):
    config = Path(selection['config'])
    remote = selection['remote']
    stamp = tuple(selection['stamp'])
    parent, _, name = cloud_trash.relative_path(selection['relative']).rpartition('/')
    folder = remote + parent if remote.endswith(':') else remote.rstrip('/') + ('/' + parent if parent else '')
    name_key = unicodedata.normalize('NFC', name).casefold()
    check()
    digest = cloud_trash.configuration_digest(config, remote, 'drive')
    if digest != stamp[0]:
        raise SafetyError(cloud_trash.CHANGED)
    try:
        rows = cloud_listing.query(command(config) + ['--drive-skip-gdocs=false', 'lsjson', '--no-mimetype',
                                   '--hash', '--', folder], cancel, time.monotonic() + 20,
                                   environment=cloud_trash.environment())
    except RuntimeError:
        check()  # Translate the query's cancellation to the queue's cancellation result.
        raise
    candidates = [row for row in rows if isinstance(row.get('Name'), str) and
                  unicodedata.normalize('NFC', row['Name']).casefold() == name_key]
    if (len(candidates) != 1 or candidates[0]['Name'] != name or
            cloud_trash.selection_stamp(digest, candidates[0]) != stamp or
            cloud_trash.configuration_digest(config, remote, 'drive') != digest):
        raise SafetyError(cloud_trash.CHANGED)


def export(selection, target, cancel, check):
    """Download by Drive ID into private staging, with export enabled only for Workspace files."""
    stamp = selection['stamp']
    native = stamp[3] == -1
    require_type(stamp, native=native)
    limit = LIMIT if native else stamp[3]
    with tempfile.TemporaryDirectory(prefix='download-', dir=target.parent) as workspace:
        staged = Path(workspace) / 'payload'
        verify(selection, cancel, check)
        args = command(selection['config']) + ['--drive-skip-gdocs=' + ('false' if native else 'true'),
                '--max-transfer', f'{limit + 1}B', 'backend', 'copyid', '--', selection['remote'], stamp[1], str(staged)]
        with subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, env=cloud_trash.environment()) as process:
            try:
                deadline = time.monotonic() + 45
                while process.poll() is None:
                    check()
                    if native and time.monotonic() >= deadline:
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
        algorithm, expected = provider_checksum(stamp) if not native else (None, None)
        proof = snapshot(staged, limit=limit, minimum=1 if native else limit,
                         algorithm=algorithm or 'sha256', check=check)
        if expected is not None and proof[algorithm] != expected:
            raise SafetyError(cloud_trash.CHANGED)
        verify(selection, cancel, check)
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
