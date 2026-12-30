"""Linux trash receipts and explicit removal of verified selections."""
from datetime import datetime
import hashlib
import os
import re
from pathlib import Path
import stat
from urllib.parse import quote_from_bytes
import uuid

from .filesystem import linux_mounts, remote_location
from .operations import SafetyError, UndoConflict, exists, recorded_snapshot, rename_new
from .path_probe import file_stamp
from .platform_support import publication_identity
from .transfer_store import confined_mount_id, mount_identity, same_volume


def snap_trash():
    return os.environ.get('SNAP_NAME') == 'opencommander' and bool(os.environ.get('SNAP_USER_COMMON'))


def data_trash():
    if snap_trash():
        # The host trash is hidden by confinement. Retain entries across refreshes.
        return Path(os.environ['SNAP_USER_COMMON']) / 'Trash'
    data = Path(os.getenv('XDG_DATA_HOME', ''))
    return (data if data.is_absolute() else Path.home() / '.local/share') / 'Trash'


def protected(path):
    names = {'.trash', '.trashes', '$recycle.bin', 'system volume information', '.spotlight-v100', '.fseventsd'}
    return (path.is_relative_to(data_trash()) or any(
        part.casefold() in names or part.casefold().startswith(('.opencommander', '._.opencommander', '.trash-'))
        for part in path.parts))


def volume_key(paths):
    mounts = [mount_identity(path.parent) for path in paths]
    if not mounts or not mounts[0] or not all(same_volume(mounts[0], row) for row in mounts):
        return None
    mount = mounts[0]
    identity = mount.get('volume', {}).get('uuid') or mount.get('volume', {}).get('partition')
    if not identity and mount['root'] == '/':
        identity = 'system-root'
    if identity:
        # Duplicate filesystem UUIDs occur on cloned volumes. Use a partition ID as well.
        identity += '/' + mount.get('volume', {}).get('partition', '')
        return 'delete_method/' + hashlib.sha256(identity.encode()).hexdigest()


def inspect_selection(paths, check, *, recovery=False):
    """Bind the confirmation to a fixed tree, excluding mount boundaries and recovery data."""
    try:
        mounts = {Path(row.root) for row in linux_mounts()}
    except PermissionError:
        if os.environ.get('SNAP_NAME') != 'opencommander':
            raise
        # A device number alone cannot detect a nested bind mount.
        mounts = None
    total, proof = 0, {}
    for root in paths:
        if not root.is_absolute() or not root.name or '..' in root.parts or root.parent.resolve() != root.parent:
            raise UndoConflict('undo_target_changed', root)
        parent = root.parent.stat()
        if mounts is None:
            parent_mount = confined_mount_id(root.parent, follow=False)
        if not recovery and (protected(root) or root in data_trash().parents or root == Path.home()
                             or root in Path.home().parents):
            raise UndoConflict('undo_target_changed', root)
        pending = [root]
        entries = {}
        while pending:
            check()
            path = pending.pop()
            info = path.lstat()
            crosses_mount = (path in mounts if mounts is not None else
                             confined_mount_id(path, follow=False) != parent_mount)
            if (crosses_mount or info.st_dev != parent.st_dev or
                    (path != root and protected(path.relative_to(root)))):
                raise UndoConflict('undo_target_changed', path)
            if stat.S_ISDIR(info.st_mode):
                pending.extend(path.iterdir())
            elif stat.S_ISREG(info.st_mode) or stat.S_ISLNK(info.st_mode):
                total += info.st_size
            else:
                raise UndoConflict('undo_target_changed', path)
            entries[path] = file_stamp(info)
        proof[root] = ((parent.st_dev, parent.st_ino), entries)
    return total, proof


def remove_verified(root, proof, check):
    """Only unlink names in the approved selection. Never traverse a replacement link."""
    parent, entries = proof
    flags = os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY
    children = {}
    for path in entries:
        children.setdefault(path.parent, []).append(path)

    def remove(fd, path):
        check()
        expected = entries[path]
        actual = os.stat(path.name, dir_fd=fd, follow_symlinks=False)
        if file_stamp(actual) != expected:
            raise UndoConflict('undo_target_changed', path)
        if stat.S_ISDIR(actual.st_mode):
            child = os.open(path.name, flags, dir_fd=fd)
            try:
                if file_stamp(os.fstat(child)) != expected:
                    raise UndoConflict('undo_target_changed', path)
                for item in children.get(path, ()):
                    remove(child, item)
            finally:
                os.close(child)
            now = os.stat(path.name, dir_fd=fd, follow_symlinks=False)
            if not os.path.samestat(actual, now):
                raise UndoConflict('undo_target_changed', path)
            os.rmdir(path.name, dir_fd=fd)
        else:
            os.unlink(path.name, dir_fd=fd)

    fd = os.open(root.parent, flags)
    try:
        info = os.fstat(fd)
        if (info.st_dev, info.st_ino) != parent:
            raise UndoConflict('undo_target_changed', root)
        remove(fd, root)
    finally:
        os.close(fd)


def private_dir(path):
    path.mkdir(mode=0o700, exist_ok=True)
    info = path.lstat()
    # Some removable volumes synthesize mode bits for the mounting user.
    synthetic = (mount_identity(path) or {}).get('filesystem') in ('exfat', 'vfat', 'ntfs3', 'fuseblk')
    if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid()
            or (info.st_mode & 0o022 and not synthetic) or path.resolve() != path):
        raise PermissionError(13, os.strerror(13), str(path))


def trash_root(source, *, create=False):
    home = data_trash()
    mount = mount_identity(source.parent)
    if not mount or remote_location(source.parent) or source == Path(mount['root']):
        raise UndoConflict('undo_target_changed', source)
    # statx needs an existing path and supplies no usable volume root.
    if snap_trash():
        if mount_identity(home.parent) != mount or (exists(home) and mount_identity(home) != mount):
            raise UndoConflict('undo_target_changed', source)
        return home, source
    if mount_identity(home) == mount:
        if create:
            home.parent.mkdir(parents=True, exist_ok=True)
        return home, source
    if not mount['root']:
        raise UndoConflict('undo_target_changed', source)
    top = Path(mount['root'])
    shared = top / '.Trash'
    try:
        mode = shared.lstat().st_mode
    except FileNotFoundError:
        mode = 0
    if stat.S_ISDIR(mode) and mode & stat.S_ISVTX:
        root = shared / str(os.getuid())
    else:
        root = top / f'.Trash-{os.getuid()}'
    return root, source.relative_to(top)


def snap_locations(root, source):
    # Snap creates a fresh mount namespace at launch. Check mount boundaries
    # within this process, then bind the receipt to persistent directory IDs.
    directories = (source.parent, root, root / 'files', root / 'info')
    identities = [publication_identity(path) for path in directories]
    if (not all(identities) or len({confined_mount_id(path, follow=False)
                                    for path in directories}) != 1):
        raise UndoConflict('undo_target_changed', source)
    return identities


def put(source):
    root, original = trash_root(source, create=True)
    if source == root or source in root.parents or protected(source):
        raise UndoConflict('undo_target_changed', source)
    for directory in (root, root / 'files', root / 'info'):
        private_dir(directory)
    mount = mount_identity(root)
    if snap_trash():
        mount = dict(snap_locations=snap_locations(root, source))
    date = datetime.now().isoformat(timespec='seconds')
    data = f'[Trash Info]\nPath={quote_from_bytes(os.fsencode(original))}\nDeletionDate={date}\n'.encode()
    name = source.name if len(os.fsencode(source.name)) <= 240 else uuid.uuid4().hex
    while True:
        target = root / 'files' / name
        info = root / 'info' / (name + '.trashinfo')
        try:
            fd = os.open(info, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            name = uuid.uuid4().hex
            continue
        try:
            with os.fdopen(fd, 'wb') as stream:
                stream.write(data)
                stream.flush()
                os.fsync(stream.fileno())
            if exists(target):
                info.unlink()
                name = uuid.uuid4().hex
                continue
            rename_new(source, target, allow_provider_fallback=False)
        except Exception:
            info.unlink(missing_ok=True)
            raise
        return target, dict(info=str(info), data=data.decode(), mount=mount)


def legacy_snap_restore(record, source, target, root, info):
    """Recognize revision 7 only for restore after a verified local snapshot."""
    saved = record['system_trash']['mount']
    if (not snap_trash() or set(saved) != {'root', 'filesystem', 'device'}
            or saved['root'] != '' or saved['filesystem'] != ''
            or not re.fullmatch(r'statx:[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}:[1-9][0-9]*',
                                str(saved['device']))
            or record.get('snapshot_version', 1) != 1 or not record.get('snapshot')
            or not source.is_absolute() or '..' in source.parts or protected(source)
            or source.parent.resolve() != source.parent or exists(source)):
        return False

    # The old mount ID belongs to a previous namespace. Require the original
    # private receipt and reject directories created after that receipt.
    stamp = publication_identity(info)
    if not stamp or info.lstat().st_uid != os.getuid():
        return False
    locations = snap_locations(root, source)
    if any(device != stamp[0] or created > stamp[2] for device, _, created in locations):
        return False
    if any(confined_mount_id(path, follow=False) != confined_mount_id(root, follow=False)
           for path in (info, target)):
        return False
    data = record['system_trash']['data']
    prefix = f'[Trash Info]\nPath={quote_from_bytes(os.fsencode(source))}\nDeletionDate='
    return data.startswith(prefix) and bool(re.fullmatch(
        r'[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\n', data[len(prefix):]))


def verify_receipt(record, *, verified_restore=False):
    source, target = Path(record['source']), Path(record['destination'])
    receipt = record['system_trash']
    root, _ = trash_root(source)
    info = root / 'info' / (target.name + '.trashinfo')
    saved = receipt['mount']
    if 'snap_locations' in saved:
        matches = snap_trash() and saved['snap_locations'] == snap_locations(root, source)
    elif verified_restore and snap_trash():
        matches = legacy_snap_restore(record, source, target, root, info)
    else:
        matches = same_volume(saved, mount_identity(root))
    if (target.parent != root / 'files' or str(info) != receipt['info']
            or not matches
            or info.resolve() != info or target.parent.resolve() != target.parent
            or not stat.S_ISREG(info.lstat().st_mode) or info.read_bytes() != receipt['data'].encode()):
        raise UndoConflict('undo_target_changed', target)
    return info


def purge(engine, operation, record):
    if operation['label'] != 'trash' or record not in operation['records'] or record.get('reverted'):
        raise SafetyError('Papierkorb geändert / Trash changed')
    target, source = Path(record['destination']), Path(record['source'])
    info = None
    if record.get('system_trash'):
        info = verify_receipt(record)
    elif (target.parent.parent != source.parent or not target.parent.name.startswith('.OpenCommanderTrash-')
          or target.name != source.name or target.parent.resolve() != target.parent):
        raise UndoConflict('undo_target_changed', target)
    _, proof = inspect_selection([target], engine.check_cancel, recovery=True)
    if not record.get('snapshot') or recorded_snapshot(record, target, engine.check_cancel,
                                                       state=engine.state_dir) != record['snapshot']:
        raise UndoConflict('undo_target_changed', target)
    remove_verified(target, proof[target], engine.check_cancel)
    if info:
        info.unlink()
    with engine.history_lock:
        if not info and record.get('trash_container'):
            engine.empty_helpers[str(target.parent)] = record['trash_container']
        operation['records'].remove(record)
        if not operation['records']:
            engine.history.remove(operation)
        engine.save()


def clean_helpers(engine, candidates):
    for name, identity in candidates.items():
        path = Path(name)
        if (not path.name.startswith('.OpenCommanderTrash-') or path.resolve() != path
                or engine.empty_helpers.get(name) != identity or not identity):
            continue
        if any(Path(r['destination']).parent == path for op in engine.history for r in op['records']
               if r.get('destination')):
            continue
        if exists(path):
            if publication_identity(path) != identity or not path.is_dir() or any(path.iterdir()):
                continue
            path.rmdir()
        del engine.empty_helpers[name]
        engine.save()
