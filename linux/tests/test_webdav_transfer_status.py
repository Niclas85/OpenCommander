from datetime import datetime, timezone
import os

import pytest

from opencommander.webdav_transfer_status import private_socket, quota_receipt


def timestamp(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).isoformat()


@pytest.mark.parametrize(('changes', 'expected'), [
    ({}, True),
    ({'started_at': timestamp(98)}, False),
    ({'completed_at': timestamp(103)}, False),
    ({'name': 'unrelated/payload'}, False),
    ({'dstFs': 'other:'}, False),
    ({'what': 'checking'}, False),
    ({'error': 'unchunked simple update failed: 403 Forbidden\n507 Insufficient Storage'}, False),
    ({'error': 'unchunked simple update failed: 507 Insufficient Storage\nresponse body'}, True),
    ({'error': None}, False),
])
def test_quota_receipt_only_classifies_current_staging_upload(changes, expected):
    record = dict(name='staging/payload', dstFs='qa:', what='transferring',
                  started_at=timestamp(100), completed_at=timestamp(101),
                  error='unchunked simple update failed: 507 Insufficient Storage')
    record.update(changes)
    assert quota_receipt([record], 'staging/payload', 'qa:', 99, 102) is expected


@pytest.mark.skipif(os.name == 'nt', reason='Unix socket permissions')
def test_private_socket_requires_private_runtime_directory(tmp_path, monkeypatch):
    tmp_path.chmod(0o755)
    monkeypatch.setenv('XDG_RUNTIME_DIR', str(tmp_path))
    assert private_socket(tmp_path / 'state', 'qa', create=True) is None
    assert not (tmp_path / 'oc-webdav').exists()
