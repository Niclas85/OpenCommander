"""Precise round-trip times in the private transfer profile, never in the share."""
import hashlib
import sqlite3
from contextlib import closing
from types import SimpleNamespace


def receipt_key(share, info, digest):
    # A rename within one share does not invalidate the file ID. Letter and
    # UNC paths must resolve to the same share. Reject unstable IDs.
    if not share or not info.st_ino or not info.st_birthtime_ns:
        return None
    identity = (share.casefold(), info.st_ino, info.st_birthtime_ns, info.st_size,
                info.st_mtime_ns, digest)
    return hashlib.sha256(repr(identity).encode('utf-8')).hexdigest()


def apply(engine, source, target, info, digest):
    from .operations import windows_smb_share
    from .resumable_copy import is_windows_smb_partial
    from .windows_native import set_times
    from .platform_support import native_path

    try:
        upload = is_windows_smb_partial(target)
        if upload == is_windows_smb_partial(source):
            return
        remote = target if upload else source
        share = windows_smb_share(remote)
        observed = remote.lstat()
        key = receipt_key(share, observed, digest)
        if not key or observed.st_size != info.st_size:
            return
        path = native_path(engine.state_dir / 'smb-times.sqlite3')
        if not upload and not path.exists():
            return
        with closing(sqlite3.connect(path, timeout=2)) as db, db:
            db.execute('CREATE TABLE IF NOT EXISTS times (proof TEXT PRIMARY KEY, birth INTEGER, modified INTEGER)')
            if upload:
                db.execute('INSERT OR REPLACE INTO times VALUES(?,?,?)',
                           (key, info.st_birthtime_ns, info.st_mtime_ns))
                db.execute('DELETE FROM times WHERE rowid <= (SELECT max(rowid) FROM times)-50000')
            else:
                row = db.execute('SELECT birth, modified FROM times WHERE proof=?', (key,)).fetchone()
                if row and receipt_key(windows_smb_share(source), source.lstat(), digest) == key:
                    set_times(target, SimpleNamespace(st_atime_ns=info.st_atime_ns, st_mtime_ns=row[1]),
                              creation_ns=row[0])
    except (OSError, sqlite3.Error, OverflowError):
        engine.compatibility_warnings.add('SMB: Zeitstempel nur teilweise übernommen / Partial timestamp support')
