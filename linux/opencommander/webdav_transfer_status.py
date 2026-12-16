"""Read a specific failed WebDAV upload receipt without keeping server logs."""

from datetime import datetime
from hashlib import sha256
from http.client import HTTPConnection, HTTPException
import json
import os
from pathlib import Path
import re
import socket
import stat
import sys
import time


QUOTA_RECEIPT = re.compile(r'unchunked simple update failed: 507(?: Insufficient Storage)?(?:\n|$)')
MAX_RECEIPT_BYTES = 256 * 1024


def private_socket(state, identifier, *, create=False):
    runtime = os.environ.get('XDG_RUNTIME_DIR')
    if sys.platform != 'linux' or not runtime or not Path(runtime).is_absolute():
        return None
    runtime = Path(runtime)
    identity = sha256(os.fsencode(Path(state).absolute()) + b'\0' + identifier.encode()).hexdigest()[:20]
    directory = runtime / 'oc-webdav'
    endpoint = directory / identity
    if len(os.fsencode(endpoint)) >= 104:
        return None
    try:
        if not _private_directory(runtime):
            return None
        if create:
            directory.mkdir(mode=0o700, exist_ok=True)
        if _private_directory(directory):
            return endpoint
    except OSError:
        pass
    return None


def _private_directory(path):
    info = path.lstat()
    return stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and not info.st_mode & 0o077


class ReceiptConnection(HTTPConnection):
    def __init__(self, endpoint):
        super().__init__('localhost', timeout=1)
        self.endpoint = endpoint

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.settimeout(self.timeout)
        self.sock.connect(str(self.endpoint))


def receipts(endpoint):
    connection = ReceiptConnection(endpoint)
    try:
        connection.request('POST', '/core/transferred', body=b'{}',
                           headers={'Content-Type': 'application/json'})
        response = connection.getresponse()
        if response.status != 200:
            return []
        content = response.read(MAX_RECEIPT_BYTES + 1)
        if len(content) <= MAX_RECEIPT_BYTES:
            result = json.loads(content)
            if isinstance(result, dict) and isinstance(result.get('transferred'), list):
                return result['transferred']
    finally:
        connection.close()
    return []


def quota_receipt(records, relative, since, now):
    for record in reversed(records):
        if (not isinstance(record, dict) or record.get('name') != relative or
                record.get('what') != 'transferring'):
            continue
        try:
            start = datetime.fromisoformat(record['started_at']).timestamp()
            end = datetime.fromisoformat(record['completed_at']).timestamp()
        except (ValueError, TypeError, KeyError, OverflowError, OSError):
            continue
        if since <= start <= end <= now:
            error = record.get('error')
            return isinstance(error, str) and QUOTA_RECEIPT.match(error) is not None
    return False


def confirms_quota(state, path, since):
    from .server_connections import webdav_recovery_scope
    from .transfer_store import mount_identity

    if not webdav_recovery_scope(state, path):
        return False
    try:
        mount = mount_identity(path)
        if not mount or mount['filesystem'] != 'fuse.rclone':
            return False
        root = Path(mount['root'])
        endpoint = private_socket(state, root.name)
        if endpoint is None or not stat.S_ISSOCK(endpoint.lstat().st_mode):
            return False
        # The profile-specific socket and verified mount supply the identity.
        # The backend's dstFs is a display string and varies by provider.
        return quota_receipt(receipts(endpoint), path.relative_to(root).as_posix(), since, time.time())
    except (OSError, ValueError, HTTPException):
        return False
