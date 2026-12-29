"""Confirm published cloud objects independently of a filesystem mount."""
import re
import stat
import subprocess
import time
import unicodedata

from . import cloud_vault, cloud_checksums, cloud_trash
from .cloud_listing import CloudError, provider_error
from .operations import Cancelled, ConflictChanged, SafetyError, UndoConflict


UNCONFIRMED = ('Cloud-Zieldaten konnten nicht bestätigt werden. / '
               'Could not verify the published cloud data.')
WAITING = ('Online-Zieldaten fehlen beim Anbieter. Upload abwarten und fortsetzen. / '
           'Destination data has not reached the provider. Wait for upload and resume.')
TARGET_ALGORITHMS = {'drive': 'md5', 'onedrive': 'quickxor', 'dropbox': 'dropbox'}


def target_scope(job):
    for key in ('cloud_target', 'archive', 'extraction'):
        if request := job.get(key):
            return request['scope']
    return None


def server_sha256(engine, scope, relative):
    return read_sha256(scope, relative, engine.check_cancel, error=UNCONFIRMED)


def read_sha256(scope, relative, check, *, error):
    flags = ['--drive-skip-gdocs=true'] if scope['kind'] == 'drive' else []
    command = cloud_trash.provider_command(scope) + [
        *flags, 'hashsum', 'sha256', '--download', '--max-depth', '1', '--',
        cloud_trash.scoped_remote(scope, relative)]
    deadline = time.monotonic() + 900
    check()
    with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True, encoding='utf-8',
                          env=cloud_trash.environment()) as process:
        try:
            while True:
                check()
                if time.monotonic() >= deadline:
                    raise TimeoutError(error)
                try:
                    output, stderr = process.communicate(timeout=.1)
                    break
                except subprocess.TimeoutExpired:
                    continue
            if process.returncode:
                raise provider_error(stderr)
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()
    match = re.fullmatch(r'([a-fA-F0-9]{64})  ([^\r\n]+)\r?\n?', output)
    if match is None:
        raise SafetyError(error)
    reported, expected = match[2], relative.rsplit('/', 1)[-1]
    if scope['kind'] == 'iclouddrive':
        reported, expected = (unicodedata.normalize('NFC', name) for name in (reported, expected))
    if reported != expected:
        raise SafetyError(error)
    check()
    return match[1].lower()


def published_tree(engine, scope, target, *, allow_missing=False):
    cloud_trash.verify_directory(scope, engine.cancel)
    parent = scope['folder']
    relative = '/'.join(filter(None, (parent, cloud_trash.relative_path(target.name))))
    stamp = cloud_trash.fresh_stamp(scope, parent, target.name, engine.cancel, allow_missing=allow_missing)
    cloud_trash.verify_scope_config(scope)
    if stamp is None:
        return relative, {}
    stamp = ['', *stamp]
    if not stamp[2]:
        return relative, {'.': stamp}
    rows = cloud_trash.fresh_rows(scope, relative, engine.cancel, recursive=True)
    cloud_trash.verify_scope_config(scope)
    if len(rows) > cloud_trash.TREE_LIMIT:
        raise SafetyError(UNCONFIRMED)
    tree = cloud_trash.selection_tree(stamp, rows, engine.check_cancel, validate_stamp=lambda _stamp: None)
    return relative, tree['stamps']


def same_publication_stamps(scope, previous, current):
    return cloud_trash.same_tree_stamps(scope['kind'], previous, current)


def confirm_metadata(engine, scope, target, stamps):
    if not same_publication_stamps(scope, stamps, published_tree(engine, scope, target)[1]):
        raise SafetyError(UNCONFIRMED)


def remember_publication(engine, record, scope, stamps, *, sha256=None):
    proof = dict(scope=scope, stamps=stamps)
    if sha256 is not None:
        proof['sha256'] = sha256
    with engine.history_lock:
        previous = record.get('cloud_publication')
        if previous and (previous['scope'] != scope or
                         (previous['stamps'] is not None
                          and not same_publication_stamps(scope, previous['stamps'], stamps)) or
                         'sha256' in previous and previous['sha256'] != sha256):
            raise SafetyError(UNCONFIRMED)
        if previous != proof:
            record['cloud_publication'] = proof
            engine.save()


def verify_relocated(engine, scope, target, version, source_tree):
    before = source_tree['stamps'] if source_tree is not None else {'.': version['stamp']}
    _, stamps = published_tree(engine, scope, target)
    if stamps.keys() != before.keys():
        raise SafetyError(UNCONFIRMED)
    for path, original in before.items():
        current = stamps[path]
        if current[1:3] != original[1:3] or (
                not original[2] and (current[3] != original[3] or current[5] != original[5])):
            raise SafetyError(UNCONFIRMED)
    return stamps


def verify_undo_target(engine, target, proof):
    if not proof.get('stamps'):
        raise UndoConflict('undo_target_changed', target)
    try:
        confirm_metadata(engine, proof['scope'], target, proof['stamps'])
    except Cancelled:
        raise
    except SafetyError:
        raise UndoConflict('undo_target_changed', target) from None
    except CloudError as error:
        raise SafetyError(str(error)) from None


def verify_managed_pcloud_undo_file(engine, target, proof):
    from pathlib import Path
    from .online_ui import mount_path
    from .resumable_copy import destination_stamp, digest_file
    from .transfer_store import mount_identity

    scope = proof['scope']
    remote = scope['remote']
    root = mount_path(engine.state_dir, remote.partition(':')[0])
    mount = mount_identity(target)
    if (scope['kind'] != 'pcloud' or scope.get('external_config') or
            not cloud_vault.matches(Path(engine.state_dir), remote, scope['config']) or
            target.parent != root / scope['folder'] or not mount or
            (mount['root'], mount['filesystem'], mount['device']) != (str(root), 'fuse.rclone', remote)):
        raise UndoConflict('undo_target_changed', target)
    verify_undo_target(engine, target, proof)
    relative = '/'.join(filter(None, (scope['folder'], target.name)))
    before = destination_stamp(target.lstat())
    expected = proof['sha256']
    if (server_sha256(engine, scope, relative) != expected or
            digest_file(engine, target) != expected):
        raise UndoConflict('undo_target_changed', target)
    verify_undo_target(engine, target, proof)
    if mount_identity(target) != mount or destination_stamp(target.lstat()) != before:
        raise UndoConflict('undo_target_changed', target)


def verify_managed_empty_folder_creation(engine, target, proof):
    """Recheck an empty created directory when its FUSE attributes have settled."""
    from pathlib import Path
    from .cloud_targets import verify_empty_creation
    from .online_ui import mount_path
    from .resumable_copy import destination_stamp
    from .transfer_store import mount_identity

    scope = proof['scope']
    remote = scope['remote']
    root = mount_path(engine.state_dir, remote.partition(':')[0])
    mount = mount_identity(target)
    stamps = proof['stamps']
    if (scope['kind'] not in ('onedrive', 'iclouddrive') or scope.get('external_config') or
            not cloud_vault.matches(Path(engine.state_dir), remote, scope['config']) or
            target.parent != root / scope['folder'] or not mount or
            (mount['root'], mount['filesystem'], mount['device']) != (str(root), 'fuse.rclone', remote) or
            set(stamps) != {'.'} or not stamps['.'][2]):
        raise UndoConflict('undo_target_changed', target)
    if scope['kind'] == 'iclouddrive':
        revision = stamps['.'][-1]
        if not isinstance(revision, str) or not revision.strip():
            raise UndoConflict('undo_target_changed', target)
    try:
        before = destination_stamp(target.lstat())
        verify_undo_target(engine, target, proof)
        verify_empty_creation(target, folder=True)
        verify_undo_target(engine, target, proof)
        if mount_identity(target) != mount or destination_stamp(target.lstat()) != before:
            raise UndoConflict('undo_target_changed', target)
    except OSError:
        raise UndoConflict('undo_target_changed', target) from None


def verify_managed_drive_folder(engine, target, proof):
    from pathlib import Path
    from .online_ui import mount_path
    from .resumable_copy import destination_stamp, digest_file
    from .transfer_store import mount_identity

    scope = proof['scope']
    remote = scope['remote']
    root = mount_path(engine.state_dir, remote.partition(':')[0])
    mount = mount_identity(target)
    if (scope['kind'] != 'drive' or scope.get('external_config') or
            not cloud_vault.matches(Path(engine.state_dir), remote, scope['config']) or
            target.parent != root / scope['folder'] or not mount or
            (mount['root'], mount['filesystem'], mount['device']) != (str(root), 'fuse.rclone', remote)):
        raise UndoConflict('undo_target_changed', target)

    # When the mount fingerprint disagrees, require the original provider
    # tree as well as the exact mounted paths, object types and file bytes.
    verify_undo_target(engine, target, proof)
    remaining = dict(proof['stamps'])

    def verify_node(path):
        engine.check_cancel()
        saved = remaining.pop(path.relative_to(target).as_posix(), None)
        info = path.lstat()
        if not saved:
            raise UndoConflict('undo_target_changed', target)
        if saved[2] and stat.S_ISDIR(info.st_mode):
            for child in path.iterdir():
                verify_node(child)
        else:
            checksum = cloud_checksums.checksum_value(saved[5], 'sha256')
            if (saved[2] or not stat.S_ISREG(info.st_mode) or info.st_size != saved[3] or
                    not checksum or digest_file(engine, path) != checksum):
                raise UndoConflict('undo_target_changed', target)
        if destination_stamp(path.lstat()) != destination_stamp(info):
            raise UndoConflict('undo_target_changed', target)

    try:
        before = destination_stamp(target.lstat())
        verify_node(target)
        if remaining:
            raise UndoConflict('undo_target_changed', target)
        verify_undo_target(engine, target, proof)
        if mount_identity(target) != mount or destination_stamp(target.lstat()) != before:
            raise UndoConflict('undo_target_changed', target)
    except OSError:
        raise UndoConflict('undo_target_changed', target) from None


def verify(engine, job, index, target, scope, *, expected_item_id=None):
    checkpoints = engine.transfers.file_checkpoints(job['id'], index)
    if not checkpoints:
        raise SafetyError(UNCONFIRMED)
    verified_roots = [root for root in job['roots'][:index] if root['status'] == 'done']
    engine.transfer_metrics['provider_bytes_checked'] = sum(root['size'] for root in verified_roots)
    engine.transfer_metrics['provider_files_checked'] = sum(root.get('files', 0) for root in verified_roots)
    engine.report_transfer('verifying_provider', target.name)
    external = bool(scope.get('external_config'))
    # A managed mount can publish a new object before the provider's list
    # includes it. Give creations a bounded readback window as well.
    creation = bool(job.get('new_file') or job.get('new_folder'))
    # OneDrive can list the published folder before all its children.
    managed_onedrive_tree = not external and scope['kind'] == 'onedrive' and len(checkpoints) > 1
    observed_ids = {}
    if external:
        delays = (0, .2, .6, 1.2, 2, 3, 4)
    elif creation:
        delays = (0, .2, .6, 1.2, 1)
    else:
        delays = (0, .2, .6)
    for delay in delays:
        if delay:
            engine.cancel.wait(delay)
            engine.check_cancel()
        relative, stamps = published_tree(engine, scope, target, allow_missing=True)
        if managed_onedrive_tree:
            for path, stamp in stamps.items():
                if observed_ids.setdefault(path, stamp[1]) != stamp[1]:
                    raise SafetyError(UNCONFIRMED)
        if stamps.keys() == checkpoints.keys():
            break
        if stamps.keys() - checkpoints.keys() or (stamps and not external and not managed_onedrive_tree):
            raise SafetyError(UNCONFIRMED)
    else:
        raise SafetyError(WAITING if external or creation else UNCONFIRMED)
    if expected_item_id is not None and stamps['.'][1] != expected_item_id:
        from .cloud_targets import NAME_OCCUPIED
        raise ConflictChanged(NAME_OCCUPIED)
    downloaded = False
    for path, checkpoint in checkpoints.items():
        engine.check_cancel()
        stamp = stamps[path]
        mode, size, _ = checkpoint['source']
        if not checkpoint.get('complete') or stamp[2] != stat.S_ISDIR(mode):
            raise SafetyError(UNCONFIRMED)
        if stamp[2]:
            continue
        if not stat.S_ISREG(mode) or size != stamp[3]:
            raise SafetyError(UNCONFIRMED)
        expected = {'sha256': checkpoint['digest'], **checkpoint.get('target_hashes', {})}
        for algorithm, checksum in expected.items():
            if observed := cloud_checksums.checksum_value(stamp[5], algorithm):
                if observed != checksum:
                    raise SafetyError(UNCONFIRMED)
                break
        else:
            file = relative if path == '.' else relative + '/' + path
            if server_sha256(engine, scope, file) != expected['sha256']:
                raise SafetyError(UNCONFIRMED)
            downloaded = True
        engine.transfer_metrics['provider_bytes_checked'] += size
        engine.transfer_metrics['provider_files_checked'] += 1
        engine.report_transfer('verifying_provider', target.name if path == '.' else path)
    if downloaded:
        confirm_metadata(engine, scope, target, stamps)
    return stamps
