"""Bounded reads of listed cloud objects into private local files."""
from pathlib import Path
import subprocess
import time

from . import cloud_checksums, cloud_trash, dropbox_exports, google_documents
from .external_cloud import remote_for, root_for
from .operations import Cancelled, SafetyError


DOWNLOAD_FAILED = 'Online-Datei konnte nicht geladen werden. / Could not download the online file.'
DOWNLOAD_TIMEOUT = 'Zeitüberschreitung beim Laden der Online-Datei. / Online file download timed out.'
PREVIEW_LIMIT = 2 * 1024**3


def profile_for(main, entry):
    if not entry.member and not entry.directory and not entry.google_native:
        return cloud_trash.location(main, entry.path)
    return None


def listed_version(main, profile, entry, *, directory=False):
    stamp = entry.cloud_stamp
    scope = cloud_trash.remote_scope(main, profile)
    if (entry.directory != directory or entry.link or entry.member or entry.google_native or not stamp or
            stamp[2] is not directory or type(stamp[3]) is not int or
            (not directory and stamp[3] < 0 and not dropbox_exports.is_export(scope, stamp))):
        raise SafetyError(cloud_trash.CHANGED)
    identity_remote = remote_for(profile, '')
    if cloud_trash.configuration_digest(Path(scope['config']), identity_remote, scope['kind']) != stamp[0]:
        raise SafetyError(cloud_trash.CHANGED)
    relative = cloud_trash.relative_path(entry.path.relative_to(root_for(main, profile)).as_posix())
    if relative.rsplit('/', 1)[-1] != entry.name:
        raise SafetyError(cloud_trash.CHANGED)
    return dict(scope=scope, identity_remote=identity_remote, relative=relative, stamp=list(stamp),
                profile=profile['id'], external=bool(profile.get('external')))


def transfer_versions(main, entries):
    versions = {}
    for entry in entries:
        profile = cloud_trash.location(main, entry.path)
        if profile and (profile['kind'] != 'drive' or not (entry.google_native or entry.directory)):
            versions[str(entry.path)] = listed_version(main, profile, entry, directory=entry.directory)
    return versions


def check_binding(main, path, version):
    profile = cloud_trash.location(main, path)
    if (profile is None or profile['id'] != version['profile'] or
            cloud_trash.remote_scope(main, profile) != version['scope']):
        raise SafetyError(cloud_trash.CHANGED)


def verify_version(version, cancel, *, deadline=None):
    scope, stamp, relative = version['scope'], version['stamp'], version['relative']
    parent, _, name = relative.rpartition('/')
    if cloud_trash.fresh_stamp(scope, parent, name, cancel, deadline=deadline) != stamp[1:]:
        raise SafetyError(cloud_trash.CHANGED)
    if version['external']:
        digest = cloud_trash.configuration_digest(Path(scope['config']), version['identity_remote'], scope['kind'])
        if digest != stamp[0]:
            raise SafetyError(cloud_trash.CHANGED)


def read_transfer_tree(version, cancel, check):
    verify_version(version, cancel)
    rows = cloud_trash.fresh_rows(version['scope'], version['relative'], cancel, recursive=True)
    if len(rows) > cloud_trash.TREE_LIMIT:
        raise SafetyError('Online-Ordner überschreitet 100.000 Einträge. / Online folder exceeds 100,000 entries.')

    def validate(stamp):
        if not stamp[2] and stamp[3] < 0 and not dropbox_exports.is_export(version['scope'], stamp):
            raise SafetyError(cloud_trash.CHANGED)

    tree = cloud_trash.selection_tree(version['stamp'], rows, check, validate_stamp=validate)
    verify_version(version, cancel)
    return tree


def verify_transfer(version, tree, cancel, check):
    if tree is None:
        verify_version(version, cancel)
    elif read_transfer_tree(version, cancel, check) != tree:
        raise SafetyError(cloud_trash.CHANGED)


def export_versions(version, tree):
    if version['scope']['kind'] != 'dropbox':
        return {}
    stamps = tree['stamps'] if tree is not None else {'.': version['stamp']}
    return {relative: dict(version, stamp=stamp, relative=version['relative'] + '/' + relative if relative != '.'
                          else version['relative']) for relative, stamp in stamps.items()
            if dropbox_exports.is_export(version['scope'], stamp)}


def download(version, target, cancel, report=lambda *_: None, *, prefix=None, timeout=900, idle_timeout=30,
             still_selected=lambda: True, error=DOWNLOAD_FAILED, export_limit=PREVIEW_LIMIT, decode=None):
    scope, stamp, relative = version['scope'], version['stamp'], version['relative']
    deadline = time.monotonic() + timeout

    def check():
        if cancel.is_set():
            raise Cancelled('Cancelled')
        if time.monotonic() >= deadline:
            raise TimeoutError(DOWNLOAD_TIMEOUT)

    def check_version():
        check()
        if not still_selected():
            raise SafetyError(cloud_trash.CHANGED)
        verify_version(version, cancel, deadline=deadline)
        check()

    check_version()
    if dropbox_exports.is_export(scope, stamp):
        dropbox_exports.download(version, target, limit=export_limit, check=check, report=report, confirm=check_version)
        if decode is None:
            return target
        result = decode(target)
        check_version()
        return result
    size = stamp[3] if prefix is None else min(stamp[3], prefix)
    full = size == stamp[3]
    flags = ['--drive-skip-gdocs=true'] if scope['kind'] == 'drive' else []
    args = cloud_trash.provider_command(scope) + [
        *flags, 'cat', '--count', str(size + int(full)), '--', cloud_trash.scoped_remote(scope, relative)]
    report(0, size)
    previous = 0
    idle_deadline = time.monotonic() + idle_timeout
    with target.open('xb') as output, subprocess.Popen(
            args, stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.DEVNULL,
            env=cloud_trash.environment()) as process:
        try:
            while process.poll() is None:
                check()
                current = target.stat().st_size
                if current > size:
                    raise SafetyError(cloud_trash.CHANGED)
                if current > previous:
                    previous = current
                    idle_deadline = time.monotonic() + idle_timeout
                    report(current, size)
                if time.monotonic() >= idle_deadline:
                    raise TimeoutError(DOWNLOAD_TIMEOUT)
                try:
                    process.wait(timeout=.1)
                except subprocess.TimeoutExpired:
                    continue
            if process.returncode:
                raise SafetyError(error)
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
    check()
    if target.stat().st_size != size:
        raise SafetyError(cloud_trash.CHANGED)
    if full:
        algorithm, expected = cloud_checksums.provider_checksum(stamp)
        if expected is not None:
            proof = google_documents.snapshot(target, limit=size, minimum=size, algorithm=algorithm,
                                              check=check, error=error)
            if proof[algorithm] != expected:
                raise SafetyError(cloud_trash.CHANGED)
    # A preview is only current once both the download and decoding are done.
    result = target if decode is None else decode(target)
    check_version()
    report(size, size)
    return result


def preview(main, profile, entry, target, cancel, report=lambda *_: None, *, limit=PREVIEW_LIMIT,
            prefix=None, timeout=900, idle_timeout=30, decode=None):
    version = listed_version(main, profile, entry)
    if prefix is None and version['stamp'][3] > limit:
        raise SafetyError(f'Online-Vorschau zu gross / Online preview too large ({limit // 1024**2} MiB)')
    return download(version, Path(target), cancel, report, prefix=prefix, timeout=timeout, idle_timeout=idle_timeout,
                    still_selected=lambda: cloud_trash.location(main, entry.path) == profile, export_limit=limit,
                    decode=decode)
