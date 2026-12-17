from datetime import datetime, timezone
import errno
import os

import pytest

from opencommander.webdav_transfer_status import private_socket, write_receipt_errno


def timestamp(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).isoformat()


@pytest.mark.parametrize(('changes', 'expected'), [
    ({}, getattr(errno, 'EDQUOT', None)),
    ({'started_at': timestamp(98)}, None),
    ({'completed_at': timestamp(103)}, None),
    ({'name': 'unrelated/payload'}, None),
    ({'dstFs': 'WebDAV root'}, getattr(errno, 'EDQUOT', None)),
    ({'what': 'checking'}, None),
    ({'error': 'unchunked simple update failed: 403 Forbidden'}, errno.EACCES),
    ({'error': 'unchunked simple update failed: 403 Forbidden\n507 Insufficient Storage'}, errno.EACCES),
    ({'error': 'unchunked simple update failed: 507 Insufficient Storage\nresponse body'}, getattr(errno, 'EDQUOT', None)),
    ({'error': 'unchunked simple update failed: 500 Internal Server Error'}, None),
    ({'error': None}, None),
])
def test_write_receipt_only_classifies_current_staging_upload(changes, expected):
    record = dict(name='staging/payload', dstFs='qa:', what='transferring',
                  started_at=timestamp(100), completed_at=timestamp(101),
                  error='unchunked simple update failed: 507 Insufficient Storage')
    record.update(changes)
    assert write_receipt_errno([record], 'staging/payload', 99, 102) == expected


@pytest.mark.skipif(os.name == 'nt', reason='Unix socket permissions')
def test_private_socket_requires_private_runtime_directory(tmp_path, monkeypatch):
    tmp_path.chmod(0o755)
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(tmp_path))
    assert private_socket(tmp_path / 'state', 'qa', create=True) is None
    assert not (tmp_path / 'oc-webdav').exists()
