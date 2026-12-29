"""Read a specific failed WebDAV or iCloud upload receipt without keeping server logs."""

import configparser
from datetime import datetime
import errno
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


WRITE_RECEIPT = re.compile(r'unchunked simple update failed: (403(?: Forbidden)?|507(?: Insufficient Storage)?)(?:\n|$)')
WRITE_ERRORS = {'403': errno.EACCES}
if hasattr(errno, 'EDQUOT'):
    WRITE_ERRORS['507'] = errno.EDQUOT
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


def forget_onedrive_directory(state, directory, remote):
    from .online_ui import mount_path
    from .transfer_store import mount_identity

    identifier = remote.partition(':')[0]
    root = mount_path(state, identifier)
    expected = dict(root=str(root), filesystem='fuse.rclone', device=remote)
    if not directory.is_relative_to(root) or mount_identity(directory) != expected:
        return
    endpoint = private_socket(state, identifier)
    if endpoint is None:
        return
    try:
        if not stat.S_ISSOCK(endpoint.lstat().st_mode):
            return
        relative = directory.relative_to(root).as_posix()
        connection = ReceiptConnection(endpoint)
        try:
            connection.request('POST', '/vfs/forget',
                               body=json.dumps({} if relative == '.' else {'dir': relative}),
                               headers={'Content-Type': 'application/json'})
            connection.getresponse().read(MAX_RECEIPT_BYTES)
        finally:
            connection.close()
    except (OSError, HTTPException):
        pass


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


def icloud_upload_errno(error):
    """Recognise only an upload status and an explicit provider error code."""
    status = re.search(r'(?i)(?:^|:\s*|\bHTTP(?:/[\d.]+)?(?: error| status)?[: ]+)(413|429)\b', error)
    if not status:
        return None
    if status[1] == '429':
        return errno.EAGAIN
    body = error.find('{', status.end())
    if body >= 0:
        try:
            decoder = json.JSONDecoder()
            try:
                data, _ = decoder.raw_decode(error[body:])
            except ValueError:
                # rclone can wrap the complete Apple JSON body as a quoted string.
                if error[body - 1] != '"':
                    raise
                unquoted, _ = decoder.raw_decode(error[body - 1:])
                data = json.loads(unquoted)
        except (ValueError, RecursionError):
            data = None
        if isinstance(data, dict):
            for obj in (data, data.get('error')):
                if isinstance(obj, dict) and any(obj.get(k) == 'QUOTA_EXCEEDED'
                                                 for k in ('code', 'error_code', 'errorCode', 'serverErrorCode', 'reason')):
                    return getattr(errno, 'EDQUOT', errno.ENOSPC)
    return errno.EFBIG


def icloud_mount(state, root, device):
    from .online_ui import mount_path

    if (root != mount_path(state, root.name) or not re.fullmatch(r'oc_[a-zA-Z0-9_]+', root.name)
            or not device.startswith(root.name + ':')):
        return False
    config = configparser.RawConfigParser()
    try:
        with (Path(state) / 'online' / 'rclone.conf').open(encoding='utf-8') as stream:
            config.read_file(stream)
        return config.get(root.name, 'type', fallback='') == 'iclouddrive'
    except (OSError, ValueError, configparser.Error):
        return False


def write_receipt_errno(records, relative, since, now, *, icloud=False):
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
            if icloud:
                return icloud_upload_errno(error) if isinstance(error, str) else None
            match = WRITE_RECEIPT.match(error) if isinstance(error, str) else None
            return WRITE_ERRORS.get(match[1][:3]) if match else None
    return None


def confirmed_write_errno(state, path, since):
    from .server_connections import webdav_recovery_scope
    from .transfer_store import mount_identity

    try:
        mount = mount_identity(path)
        if not mount or mount['filesystem'] != 'fuse.rclone':
            return None
        root = Path(mount['root'])
        icloud = icloud_mount(state, root, mount.get('device', ''))
        if not icloud and not webdav_recovery_scope(state, path):
            return None
        endpoint = private_socket(state, root.name)
        if endpoint is None or not stat.S_ISSOCK(endpoint.lstat().st_mode):
            return None
        # The profile-specific socket and verified mount supply the identity.
        # The backend's dstFs is a display string and varies by provider.
        return write_receipt_errno(receipts(endpoint), path.relative_to(root).as_posix(), since, time.time(), icloud=icloud)
    except (OSError, ValueError, HTTPException):
        return None
