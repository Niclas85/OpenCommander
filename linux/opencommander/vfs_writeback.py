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
