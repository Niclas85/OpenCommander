"""Durable intents for same-directory renames and proof-checked recovery."""
import os
from pathlib import Path
import re
import stat
import sys
import unicodedata
import uuid

from .operations import SafetyError, exists, fingerprint
from .provider_mounts import managed, provider_mount
from .transfer_store import mount_identity


def identity(path):
    info = Path(path).lstat()
    return info.st_dev, info.st_ino, info.st_mode, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def same_name_family(source, target):
    return (source.parent == target.parent and
            unicodedata.normalize('NFC', source.name).casefold() ==
            unicodedata.normalize('NFC', target.name).casefold())


def case_alias(source, target):
    if source.name == target.name or not same_name_family(source, target):
        return False
    first, second = source.lstat(), target.lstat()
    if first.st_dev != second.st_dev or stat.S_IFMT(first.st_mode) != stat.S_IFMT(second.st_mode):
        return False
    if os.name == 'posix' and first.st_ino and first.st_ino == second.st_ino:
        from .filesystem import directory_index
        names = directory_index(source.parent)
        if names.get(source.name) not in (None, 0, first.st_ino):
            return False
    else:
        names = os.listdir(source.parent)
    if source.name not in names or target.name in names:
        return False
    if first.st_ino and first.st_ino == second.st_ino:
        return True
    # GVFS may give two spellings of a single SMB name different FUSE inodes.
    # Require one exact directory entry in this name family before staging.
    from .filesystem import smb_mount_key
    return (provider_mount(source) is not None and smb_mount_key(source.parent) is not None
            and not any(name != source.name and same_name_family(source, source.with_name(name)) for name in names))


def destination_available(source, target):
    return not exists(target) or case_alias(source, target)


def volume(parent):
    if sys.platform not in ('linux', 'win32'):
        return None
    mount = mount_identity(parent)
    if mount is None:
        raise SafetyError(f'Laufwerk nicht verfügbar / Volume unavailable: {parent}')
    return mount


def prepare(engine, operation, source, target, expected):
    if not source.is_absolute() or source.parent != target.parent:
        raise SafetyError('Umbenennen benötigt denselben Ordner / Rename requires the same directory')
    mount = volume(source.parent)
    provider = provider_mount(source)
    ignore_inode = bool(provider or managed(source))
    proof = fingerprint(source, engine.check_cancel, ignore_inode=ignore_inode, root_name=target.name)
    if identity(source) != expected or volume(source.parent) != mount:
        raise SafetyError(f'Quelle geändert / Source changed: {source}')
    stage = source.with_name(f'.OpenCommanderRename-{uuid.uuid4().hex}') if same_name_family(source, target) else None
    record = dict(source=str(source), destination=str(target), kind='move', backup=None, reverted=False,
                  snapshot=proof, snapshot_version=2 if ignore_inode else 1,
                  rename_intent=True, rename_pending=True, rename_stage=str(stage) if stage else None,
                  rename_mount=mount)
    with engine.history_lock:
        operation['records'].append(record)
        try:
            engine.save()
        except Exception:
            operation['records'].pop()
            raise
    return stage, record


def move_entry(source, target, stage, move, check):
    if check:
        check()
    if stage is not None and exists(target):
        if not case_alias(source, target):
            raise FileExistsError(str(target))
        move(source, stage)
        source = stage
    if check:
        check()
    move(source, target)


def verified(record, path, check):
    return fingerprint(path, check, ignore_inode=record['snapshot_version'] == 2,
                       root_name=Path(record['destination']).name) == record['snapshot']


def commit(engine, record, destination):
    if (volume(destination.parent) != record['rename_mount'] or
            (record['rename_stage'] and destination.name not in os.listdir(destination.parent)) or
            not verified(record, destination, engine.check_cancel)):
        raise SafetyError(f'Ziel nach Umbenennen nicht verifizierbar / Cannot verify renamed destination: {destination}')
    with engine.history_lock:
        record['rename_pending'] = False
        engine.save()


def restore(engine, operation, record, move, check=None):
    source, target = Path(record['source']), Path(record['destination'])
    stage = Path(record['rename_stage']) if record.get('rename_stage') else None
    if (not source.is_absolute() or source.parent != target.parent or source.name == target.name or
            (stage is not None and (stage.parent != source.parent or
                                    stage.name in (source.name, target.name) or
                                    not re.fullmatch(r'\.OpenCommanderRename-[a-f0-9]{32}', stage.name))) or
            record.get('kind') != 'move' or record.get('backup') or
            record.get('snapshot_version') not in (1, 2) or not record.get('snapshot')):
        raise SafetyError('Ungültiger Umbenennen-Beleg / Invalid rename recovery record')
    engine.protect_state([source, target])
    if volume(source.parent) != record['rename_mount']:
        raise SafetyError(f'Laufwerk fehlt oder wurde ersetzt / Drive missing or replaced: {source.parent}')
    if record['snapshot_version'] == 2 and not (managed(source) or provider_mount(source)):
        raise SafetyError(f'Online-Laufwerk nicht verbunden / Online drive unavailable: {source.parent}')

    stage_exists = stage is not None and exists(stage)
    if stage is not None:
        # On case-insensitive mounts both URLs can look present. Only the
        # actual spelling distinguishes the original name from its new name.
        names = os.listdir(source.parent)
        original, renamed = source.name in names, target.name in names
    else:
        original, renamed = exists(source), exists(target)

    if original:
        if stage_exists or not verified(record, source, check) or (renamed and not record['rename_pending']):
            raise SafetyError(f'Rücknahme gestoppt: ursprünglicher Name belegt / Undo stopped: original name occupied: {source}')
    else:
        if stage_exists and renamed:
            raise SafetyError(f'Rücknahme gestoppt: mehrdeutiger Zustand / Undo stopped: ambiguous state: {target}')
        current = stage if stage_exists else target
        if (not stage_exists and not renamed) or not verified(record, current, check):
            raise SafetyError(f'Rücknahme gestoppt: Datei fehlt oder wurde geändert / Undo stopped: file missing or changed: {current}')
        if not record['rename_pending']:
            with engine.history_lock:
                record['rename_pending'] = True
                engine.save()
        move_entry(current, source, stage if current != stage else None, move, check)
        if ((stage is not None and source.name not in os.listdir(source.parent)) or
                not verified(record, source, check)):
            raise SafetyError(f'Ursprünglicher Name nicht verifizierbar / Cannot verify original name: {source}')

    with engine.history_lock:
        operation['records'].remove(record)
        engine.save()
