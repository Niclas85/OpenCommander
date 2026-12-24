"""Wait for rclone to commit staged FUSE writes before renaming their paths."""
import json
import os
import stat
import time

from . import cloud_verify
from .operations import SafetyError


PENDING = ('Der rclone-Schreibcache lädt die vorbereiteten Dateien noch hoch. Fortsetzen, sobald der Upload beendet ist. / '
           'The rclone write cache is still uploading the staged files. Resume after the upload finishes.')


def settled(metadata, cache_file, size):
    try:
        with metadata.open('rb') as stream:
            record = json.loads(stream.read(65537))
    except FileNotFoundError:
        # rclone can evict a clean entry and its data together.
        return not os.path.lexists(cache_file)
    except (OSError, ValueError):
        return False
    return isinstance(record, dict) and record.get('Dirty') is False and record.get('Size') == size


def wait_for_publication(engine, payload, checkpoints, *, timeout=900):
    paths = cloud_verify.cache_paths(payload)
    if paths is None:
        return
    metadata, cache = paths
    pending = [(metadata / relative, cache / relative, row['source'][1])
               for relative, row in checkpoints().items() if stat.S_ISREG(row['source'][0])]
    deadline = time.monotonic() + timeout
    while pending:
        engine.check_cancel()
        pending = [(metadata, cached, size) for metadata, cached, size in pending
                   if not settled(metadata, cached, size)]
        if not pending:
            return
        if time.monotonic() >= deadline:
            raise SafetyError(PENDING)
        engine.report_transfer('upload', payload.name)
        engine.cancel.wait(.15)


def require_uploaded(profile, entries, check):
    """Verify a Linux sync mount without opening or hydrating any cloud item."""
    from pathlib import Path
    from . import external_cloud
    from .cloud_trash import TREE_LIMIT

    unavailable = ('Der Sync-Ordner ist nicht eindeutig prüfbar. Bitte den Online-Ort verwenden. / '
                   'Cannot verify this sync folder. Use the online location.')
    pending = ('Upload ausstehend oder nicht bestätigt. Die Auswahl bleibt im Sync-Ordner. / '
               'Pending or unconfirmed upload. The selection stays in the sync folder.')
    root = Path(profile['mount_root'])
    if not profile.get('readback') or not profile.get('trash_writable'):
        raise SafetyError(unavailable)
    if [p for p in external_cloud.discover() if p['mount_root'] == str(root)] != [profile]:
        raise SafetyError(unavailable)
    if profile['kind'] not in ('onedrive', 'dropbox'):
        return
    paths = cloud_verify.cache_paths(root, profile['remote_base'], sync=True)
    if paths is None:
        raise SafetyError(unavailable)
    meta, data = paths

    def info(path):
        try:
            return path.lstat()
        except FileNotFoundError:
            return None

    # Traverse the union. A staged file may exist only in the data cache,
    # or only in metadata after a failed upload. Neither is proof of success.
    remaining = TREE_LIMIT
    try:
        for entry in entries:
            relative = entry.path.relative_to(root)
            stack = [(relative, entry.directory)]
            while stack:
                check()
                remaining -= 1
                path, directory = stack.pop()
                if remaining < 0 or len(path.parts) > 100:
                    raise SafetyError(unavailable)
                m, d = meta / path, data / path
                a, b = info(m), info(d)
                if not a and not b:
                    continue  # An uncached placeholder with an independent server stamp.
                if directory is None:
                    directory = stat.S_ISDIR((a or b).st_mode)
                if directory:
                    names = set()
                    for folder, status in ((m, a), (d, b)):
                        if status:
                            if not stat.S_ISDIR(status.st_mode):
                                raise SafetyError(pending)
                            with os.scandir(folder) as children:
                                for child in children:
                                    check()
                                    names.add(child.name)
                                    if len(names) + len(stack) > remaining:
                                        raise SafetyError(unavailable)
                    stack.extend((path / name, None) for name in names)
                elif (not a or not b or not stat.S_ISREG(a.st_mode) or not stat.S_ISREG(b.st_mode)
                      or not settled(m, d, b.st_size)
                      or (path == relative and b.st_size != entry.cloud_stamp[3])):
                    raise SafetyError(pending)
    except (ValueError, OSError):
        raise SafetyError(unavailable) from None
