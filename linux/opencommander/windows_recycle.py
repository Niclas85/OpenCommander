"""Windows Shell recycling. Never retry a failed recycle as a plain delete."""
from dataclasses import dataclass
import hashlib
import re
import stat

from .operations import remove_tree, recorded_snapshot
from .transfer_store import source_identity
from .windows_native import lexical_remote_location, mount_identity, registered_sync_item

import os
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor

import win32file

from .operations import SafetyError


def _shell_operation(path, mode, source):
    from .windows_recycle_shell import execute as shell_execute
    return shell_execute(path, mode, source)


def execute(path, mode, source=None):
    # Qt pool threads and WPD workers may already have a different COM apartment.
    with ThreadPoolExecutor(max_workers=1, thread_name_prefix='recycle-sta') as worker:
        return worker.submit(_shell_operation, path, mode, source).result()


CHANGED = 'Auswahl oder Datenträger geändert / Selection or volume changed'
PROTECTED = 'Geschützter Ort oder Verknüpfung / Protected location or link'
HELPER = re.compile(r'\.OpenCommanderTrash-[a-f0-9]{32}')


def guard(path):
    if not path.is_absolute() or not path.name or '..' in path.parts or any(
            part.casefold().startswith(('.opencommander', '$recycle.bin', 'system volume information'))
            for part in path.parts[1:]):
        raise SafetyError(f'{PROTECTED}: {path}')
    if any(':' in part for part in path.parts[1:]):
        raise SafetyError(PROTECTED)


def volume(path):
    info = mount_identity(path)
    if not info or info['filesystem'].lower() not in ('ntfs', 'exfat', 'fat32', 'refs', 'fat'):
        raise SafetyError('Kein sicherer lokaler Datenträger / Unverified local volume')
    return win32file.GetVolumeNameForVolumeMountPoint(path.anchor) + ':' + info['device']


def plain(path):
    if path.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT or registered_sync_item(path):
        raise SafetyError(f'{PROTECTED}: {path}')


def inspect_tree(path, cancel=lambda: None, *, in_bin=False):
    """Read metadata only, refuse nested cloud roots, recovery folders and junctions."""
    digest = hashlib.sha256()
    total = 0
    todo = [path]
    while todo:
        item = todo.pop()
        cancel()
        if not in_bin:
            guard(item)
        plain(item)
        info = source_identity(item, track_changes=True)
        digest.update(repr((str(item.relative_to(path)), info)).encode('utf8', 'surrogatepass'))
        if stat.S_ISDIR(info[3]):
            todo.extend(sorted(item.iterdir(), key=lambda child: child.name))
        else:
            total += info[4]
    return total, digest.hexdigest()


def local_identity(path):
    guard(path)
    if lexical_remote_location(path):
        raise SafetyError(PROTECTED)
    for parent in path.parents:
        plain(parent)
    plain(path)
    return volume(path), source_identity(path, track_changes=True)


@dataclass
class Plan:
    paths: tuple
    identities: list
    mode: str
    trees: list

    def apply(self, engine):
        engine.protect_state(self.paths)
        if engine.load_error or engine.transfers.error:
            raise SafetyError('Speicherstatus nicht prüfbar / Recovery or queue state unavailable')
        if self.mode not in ('private', 'recycle', 'permanent'):
            raise SafetyError(PROTECTED)
        result = {'records': []}
        operation = engine.begin('trash') if self.mode == 'recycle' else None
        try:
            for path, expected, tree in zip(self.paths, self.identities, self.trees, strict=True):
                engine.check_cancel()
                if (local_identity(path) != expected or inspect_tree(path, engine.check_cancel) != tree
                        or local_identity(path) != expected):
                    raise SafetyError(f'{CHANGED}: {path}')
                if self.mode == 'permanent':
                    remove_tree(path)
                elif self.mode == 'private':
                    saved = engine.trash([path])
                    remember_helper(engine, saved['records'][0]['destination'])
                    with engine.history_lock:
                        saved['records'][0]['logical_size'] = tree[0]
                        engine.save()
                else:
                    if win32file.GetDriveType(path.anchor) != 3:
                        raise SafetyError(CHANGED)
                    target = execute(path, 'recycle')
                    record = dict(source=str(path), destination=str(target), kind='move',
                                  windows_bin=True, volume=expected[0], logical_size=tree[0],
                                  identity=source_identity(target, track_changes=True),
                                  metadata=inspect_tree(target, in_bin=True)[1])
                    with engine.history_lock:
                        operation['records'].append(record)
                        engine.save()
                result['records'].append({'source': str(path)})
        finally:
            if operation is not None:
                engine.finish(operation)
        return result


def verify_bin(record):
    path = Path(record['destination'])
    source = Path(record['source'])
    guard(source)
    if not path.is_absolute() or lexical_remote_location(path):
        raise SafetyError(PROTECTED)
    for parent in path.parents:
        plain(parent)
    if (not record.get('windows_bin') or path.anchor != source.anchor or len(path.parts) != 4
            or path.parts[1].lower() != '$recycle.bin' or not path.name.startswith('$R')
            or volume(path) != record['volume'] or source_identity(path, track_changes=True) != record['identity']
            or inspect_tree(path, in_bin=True)[1] != record['metadata']):
        raise SafetyError(CHANGED)
    return path


def restore_bin(record):
    source = Path(record['source'])
    target = verify_bin(record)
    for parent in source.parents:
        plain(parent)
    execute(target, 'restore', source)


def private_target(engine, record):
    source, target = Path(record['source']), Path(record['destination'])
    # Normalize Win32 extended paths before checking the sibling relationship.
    from .provider_mounts import mount_namespace_path
    target, source = map(mount_namespace_path, (target, source))
    guard(source)
    if (not HELPER.fullmatch(target.parent.name) or target.parent.parent != source.parent
            or target.name != source.name or record.get('server_trash_pending')
            or record.get('kind') != 'move' or not record.get('snapshot')):
        raise SafetyError(PROTECTED)
    if record.get('server_trash'):
        engine._server_trash_paths(record)
    for p in (target, *target.parents):
        plain(p)
    if recorded_snapshot(record, Path(record['destination']), engine.check_cancel) != record['snapshot']:
        raise SafetyError(CHANGED)
    return target


def process(engine, rows, purge):
    for op_id, source, destination in rows:
        engine.check_cancel()
        op = next((o for o in engine.history if o['id'] == op_id and o['label'] == 'trash'), None)
        if not op or op.get('undone') or op.get('undo_unavailable'):
            raise SafetyError(CHANGED)
        record = next((r for r in op['records'] if (r['source'], r['destination']) == (source, destination)
                       and not r.get('reverted')), None)
        if not record:
            raise SafetyError(CHANGED)
        engine.protect_state([source, destination])
        if purge:
            if record.get('windows_bin'):
                execute(verify_bin(record), 'purge')
            else:
                remove_tree(private_target(engine, record))
            with engine.history_lock:
                op['records'].remove(record)
                if not op['records']:
                    engine.history.remove(op)
                engine.save()
        else:
            engine.undo(op_id, only=record)



def remember_helper(engine, target):
    """Capture identity before restore. No directory discovery or wildcard removal."""
    from .provider_mounts import mount_namespace_path
    import json
    folder = mount_namespace_path(target).parent
    if not HELPER.fullmatch(folder.name) or lexical_remote_location(folder):
        return
    try:
        plain(folder)
        row = dict(path=str(folder), identity=source_identity(folder), volume=volume(folder))
        with engine.history_lock, (engine.state_dir / 'trash-folders.jsonl').open('a', encoding='utf8') as stream:
            stream.write(json.dumps(row) + '\n')
    except (OSError, SafetyError, win32file.error):
        # An unavailable housekeeping receipt must not prevent recovery.
        return


def empty_helpers(engine):
    import json
    log = engine.state_dir / 'trash-folders.jsonl'
    if not log.exists():
        return []
    with engine.history_lock:
        contents = log.read_text(encoding='utf8').splitlines()
        active = {Path(r['destination']).parent.name for op in engine.history for r in op['records']
                  if op['label'] == 'trash'}
    candidates = {}
    for line in contents:
        try:
            record = json.loads(line)
            path = Path(record['path'])
            if (not HELPER.fullmatch(path.name) or path.name in active or not path.is_absolute()
                    or lexical_remote_location(path) or not path.is_dir()):
                continue
            for parent in (path, *path.parents):
                plain(parent)
            if (record['volume'] == volume(path) and record['identity'] == source_identity(path)
                    and not any(path.iterdir())):
                candidates[path] = record
        except (ValueError, KeyError, TypeError, OSError, SafetyError, win32file.error):
            continue
    return list(candidates.values())


def cleanup(engine, confirmed):
    eligible = empty_helpers(engine)
    count = 0
    for row in confirmed:
        if row in eligible:
            path = Path(row['path'])
            if source_identity(path) == row['identity']:
                path.rmdir()  # Always nonrecursive, the OS refuses any new contents.
                count += 1
    return count
