"""Bind Google Drive operations to a selected provider file and its type."""
import hashlib
import json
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
from .platform_support import is_link, validate_component


LIMIT = 10 * 1024**2
TREE_LIMIT = 100_000
DESKTOP_EXPORT_LIMIT = 1024**3
EXPORT_FAILED = 'Google-Dokument konnte nicht exportiert werden. / Could not export the Google document.'
DESKTOP_LIMIT = ('Die Google-Auswahl ist für den Desktop-Export zu gross. Kopiere sie in OpenCommander. / '
                 'This Google selection is too large for a desktop export. Copy it in OpenCommander.')
MOVE_REQUIRES_ORIGINAL = ('Google-Dokumente können hier als Datei kopiert werden. Verschiebe das Original in Google Drive. / '
                          'Copy Google documents as files here. Move the original in Google Drive.')


def definition(main, entry, *, directory=False):
    profile = cloud_trash.location(main, entry.path)
    if not profile or profile['kind'] != 'drive' or entry.directory != directory or entry.link or entry.member:
        if entry.google_native:
            raise SafetyError(cloud_trash.CHANGED)
        return None
    stamp = entry.cloud_stamp
    require_type(stamp, native=entry.google_native, directory=directory)
    relative = cloud_trash.relative_path(entry.path.relative_to(root_for(main, profile)).as_posix())
    if relative.rsplit('/', 1)[-1] != entry.name:
        raise SafetyError(cloud_trash.CHANGED)
    return dict(config=str(config_for(main, profile)), remote=remote_for(profile, ''), relative=relative, stamp=list(stamp))


def desktop_export_indices(main, entries):
    indices = []
    for index, entry in enumerate(entries):
        if entry.google_native:
            indices.append(index)
        elif entry.directory and not entry.link and not entry.member:
            profile = cloud_trash.location(main, entry.path)
            if profile and profile['kind'] == 'drive':
                indices.append(index)
    return indices


def desktop_selections(main, entries, indices):
    selections = {}
    for index in indices:
        entry = entries[index]
        selection = definition(main, entry, directory=entry.directory)
        if selection is None:
            raise SafetyError(cloud_trash.CHANGED)
        selections[index] = selection
    return selections


def require_type(stamp, *, native, directory=False):
    if (not stamp or stamp[2] is not directory or type(stamp[3]) is not int or
            (not directory and not (stamp[3] == -1 if native else 0 <= stamp[3] < 2**63 - 1)) or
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


def list_rows(selection, relative, cancel, check, *, recursive=False):
    config = Path(selection['config'])
    remote = selection['remote']
    stamp = tuple(selection['stamp'])
    folder = remote + relative if remote.endswith(':') else remote.rstrip('/') + ('/' + relative if relative else '')
    check()
    digest = cloud_trash.configuration_digest(config, remote, 'drive')
    if digest != stamp[0]:
        raise SafetyError(cloud_trash.CHANGED)
    flags = ['--recursive', '--max-depth', '101'] if recursive else []
    try:
        rows = cloud_listing.query(command(config) + ['--drive-skip-gdocs=false', 'lsjson', '--no-mimetype',
                                   '--hash'] + flags + ['--', folder], cancel,
                                   time.monotonic() + (90 if recursive else 20),
                                   environment=cloud_trash.environment())
    except RuntimeError:
        check()  # Translate the query's cancellation to the queue's cancellation result.
        raise
    if cloud_trash.configuration_digest(config, remote, 'drive') != digest:
        raise SafetyError(cloud_trash.CHANGED)
    return rows


def verify(selection, cancel, check):
    stamp = tuple(selection['stamp'])
    parent, _, name = cloud_trash.relative_path(selection['relative']).rpartition('/')
    name_key = unicodedata.normalize('NFC', name).casefold()
    rows = list_rows(selection, parent, cancel, check)
    candidates = [row for row in rows if isinstance(row.get('Name'), str) and
                  unicodedata.normalize('NFC', row['Name']).casefold() == name_key]
    if (len(candidates) != 1 or candidates[0]['Name'] != name or
            cloud_trash.selection_stamp(stamp[0], candidates[0]) != stamp):
        raise SafetyError(cloud_trash.CHANGED)


def read_tree(selection, cancel, check):
    """Return the provider's complete, unambiguous directory tree, including exports."""
    require_type(selection['stamp'], native=False, directory=True)
    verify(selection, cancel, check)
    relative = cloud_trash.relative_path(selection['relative'])
    rows = list_rows(selection, relative, cancel, check, recursive=True)
    if len(rows) > TREE_LIMIT:
        raise SafetyError('Google-Ordner überschreitet 100.000 Einträge. / Google folder exceeds 100,000 entries.')
    stamps = {'.': list(selection['stamp'])}
    names = set()
    ids = {selection['stamp'][1]}
    for row in rows:
        check()
        path = row.get('Path')
        if not isinstance(path, str):
            raise SafetyError(cloud_trash.CHANGED)
        parts = cloud_trash.relative_path(path).split('/')
        name = parts[-1]
        key = unicodedata.normalize('NFC', path).casefold()
        if key in names or row.get('Name') != name or len(parts) >= 100:
            raise SafetyError(cloud_trash.CHANGED)
        validate_component(name)
        stamp = cloud_trash.selection_stamp(selection['stamp'][0], dict(row, Path=name))
        require_type(stamp, native=row.get('Size') == -1, directory=row.get('IsDir'))
        if stamp[1] in ids:
            raise SafetyError(cloud_trash.CHANGED)
        ids.add(stamp[1])
        names.add(key)
        stamps[path] = list(stamp)
    children = {path: [] for path, stamp in stamps.items() if stamp[2]}
    for path in sorted(stamps.keys() - {'.'}):
        parent, _, name = path.rpartition('/')
        if (parent or '.') not in children:
            raise SafetyError(cloud_trash.CHANGED)
        children[parent or '.'].append(name)
    verify(selection, cancel, check)
    return {'stamps': stamps, 'children': children}


def verify_tree(selection, expected, cancel, check):
    if read_tree(selection, cancel, check) != expected:
        raise SafetyError(cloud_trash.CHANGED)


def descendant_digest(tree):
    """Fingerprint Drive descendants independently of a root rename or a token refresh."""
    stamps = tree['stamps']
    proof = [(path, stamps[path][1:]) for path in sorted(stamps.keys() - {'.'})]
    return hashlib.sha256(json.dumps(proof, sort_keys=True, ensure_ascii=True).encode()).hexdigest()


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


def prepare_desktop_exports(cache, entries, selections, cancel, check, *, maximum_bytes=None,
                            limit_error=DESKTOP_LIMIT, progress=None):
    """Materialize complete Drive items as ordinary files in selection order."""
    from .archives import new_export_directory

    output = new_export_directory(cache)
    paths = []
    maximum_bytes = DESKTOP_EXPORT_LIMIT if maximum_bytes is None else maximum_bytes
    remaining = maximum_bytes

    def export_file(selection, target):
        nonlocal remaining
        if selection['stamp'][3] > remaining or (selection['stamp'][3] == -1 and not remaining):
            raise SafetyError(limit_error)
        remaining -= export(selection, target, cancel, check)['size']
        if remaining < 0:
            raise SafetyError(limit_error)
        if progress:
            progress(maximum_bytes - remaining, target.name)

    try:
        for index, entry in enumerate(entries):
            check()
            selection = selections.get(index)
            if selection is None:
                paths.append(entry.path)
                continue
            if '/' in cloud_trash.relative_path(entry.name):
                raise SafetyError(cloud_trash.CHANGED)
            validate_component(entry.name)
            parent = output / str(index)
            parent.mkdir()
            target = parent / entry.name
            if entry.directory:
                tree = read_tree(selection, cancel, check)
                if sum(max(stamp[3], 0) for stamp in tree['stamps'].values() if not stamp[2]) > remaining:
                    raise SafetyError(limit_error)
                target.mkdir()
                for relative in sorted(tree['stamps'].keys() - {'.'}):
                    check()
                    stamp = tree['stamps'][relative]
                    destination = target / relative
                    if stamp[2]:
                        destination.mkdir()
                    else:
                        child = dict(selection, relative=cloud_trash.relative_path(selection['relative'] + '/' + relative),
                                     stamp=stamp)
                        export_file(child, destination)
                verify_tree(selection, tree, cancel, check)
            else:
                export_file(selection, target)
            paths.append(target)
        check()
        return output, tuple(paths)
    except Exception:
        shutil.rmtree(output, ignore_errors=True)
        raise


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
    return prepare_source(engine, job, str(index), selected)


def tree_export_key(index, relative):
    return hashlib.sha256(f'{index}/{relative}'.encode()).hexdigest()


def prepare_source(engine, job, key, selection):
    directory = job_directory(engine, job)
    directory.mkdir(parents=True, mode=0o700, exist_ok=True)
    target = directory / key
    prepared = job.setdefault('prepared_exports', {})
    if key not in prepared:
        prepared[key] = proof = export(selection, target, engine.cancel, engine.check_cancel)
        engine.transfers.save(job)
        return target, proof['size']
    target, proof = prepared_source(engine, job, key)
    return target, proof['size']


def prepared_source(engine, job, key):
    proof = job.get('prepared_exports', {}).get(key)
    target = job_directory(engine, job) / key
    if not proof or not target.is_file() or snapshot(target, check=engine.check_cancel) != proof:
        raise SafetyError('Zwischenstand des Google-Exports geändert. / Saved Google export changed.')
    return target, proof


def plan_folder(engine, job, index, selection):
    tree = read_tree(selection, engine.cancel, engine.check_cancel)
    saved = engine.transfers.drive_tree(job['id'], index)
    if saved is None:
        engine.transfers.save_drive_tree(job['id'], index, tree)
    elif saved != tree:
        raise SafetyError(cloud_trash.CHANGED)
    size = files = 0
    for relative, stamp in tree['stamps'].items():
        if stamp[2]:
            continue
        files += 1
        if stamp[3] >= 0:
            size += stamp[3]
        else:
            engine.report_transfer('planning', relative)
            child = dict(selection, relative=cloud_trash.relative_path(selection['relative'] + '/' + relative), stamp=stamp)
            _, exported = prepare_source(engine, job, tree_export_key(index, relative), child)
            size += exported
    return size, files


def clean_job(engine, job):
    if job.get('exports') or job.get('drive_folders'):
        shutil.rmtree(job_directory(engine, job), ignore_errors=True)
