import os
import sys
from pathlib import Path
import subprocess
import threading
from types import SimpleNamespace

import pytest

from opencommander import online_ui

pytestmark = pytest.mark.skipif(os.name == 'nt', reason='Linux FUSE mount error path')
SSH_REJECTION = b'ssh: handshake failed: ssh: unable to authenticate, attempted methods [none password]'


@pytest.mark.parametrize(('mode', 'stderr', 'notice'), [
    ('password', SSH_REJECTION, 'SFTP sign-in rejected'),
    ('agent', SSH_REJECTION.replace(b'password', b'publickey'), 'SFTP key authentication rejected'),
    ('agent', b'ssh: handshake failed: knownhosts: key mismatch', 'Mount failed'),
    ('password', b'ssh: handshake failed: knownhosts: key mismatch', 'Mount failed'),
    ('password', b'sftp: Permission denied while listing a folder', 'Mount failed'),
    ('password', b'connection timed out', 'Mount failed'),
    ('password', b'fusermount3: mount failed: Operation not permitted', 'Linux blocked'),
    ('password', b'fuse: device not found, try modprobe fuse first', 'Missing /dev/fuse'),
    ('agent', b'failed to open /dev/fuse: Permission denied', 'Linux blocked'),
])
def test_linux_sftp_mount_reports_authentication_rejection_separately(
        tmp_path, monkeypatch, mode, stderr, notice):
    main = SimpleNamespace(state_dir=tmp_path)
    profile = {'id': 'oc_fixture', 'kind': 'sftp', 'auth_mode': mode}
    config = tmp_path / 'rclone.conf'
    config.write_text(f'[oc_fixture]\nhost = fixture.invalid\nknown_hosts_file = {Path.home() / ".ssh/known_hosts"}\n')
    monkeypatch.setattr(online_ui, 'private_config', lambda _: config)
    monkeypatch.setattr(online_ui, 'remote_location', lambda _: None)
    monkeypatch.setattr(online_ui.shutil, 'which', lambda _: '/fixture/fusermount3')
    monkeypatch.setattr(online_ui.rclone_runtime, 'binary', lambda: '/fixture/rclone')
    monkeypatch.setattr(online_ui.server, 'credential_environment', lambda *_: {})
    sentinel = b' PRIVATE_FIXTURE_DETAILS'
    monkeypatch.setattr(online_ui.subprocess, 'run',
                        lambda *args, **kwargs: subprocess.CompletedProcess(args[0], 1, b'', stderr + sentinel))

    with pytest.raises(RuntimeError, match=notice) as error:
        online_ui.mount_profile(main, profile, threading.Event())

    assert sentinel.decode().strip() not in str(error.value)
    assert stderr.decode() not in str(error.value)


def test_missing_helper_leaves_saved_login_untouched(tmp_path, monkeypatch):
    config = online_ui.private_config(tmp_path)
    config.write_text('[oc_test]\ntype = alias\n')
    monkeypatch.setattr(online_ui, 'remote_location', lambda _: False)
    monkeypatch.setattr(online_ui.shutil, 'which', lambda _: None)
    with pytest.raises(online_ui.FuseUnavailable, match='Installiere.*fuse3'):
        online_ui.mount_profile(SimpleNamespace(state_dir=tmp_path, language='de'),
                                dict(id='oc_test', kind='alias'), threading.Event())
    assert config.read_text() == '[oc_test]\ntype = alias\n'


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux process mount permissions')
@pytest.mark.parametrize('device, status, extra, expected', [
    (False, '', b'', 'fuse_device'),
    (True, 'NoNewPrivs: 1\nCapPrm: 0000000000000000', b'', 'fuse_denied'),
    (True, 'NoNewPrivs: 0\nCapPrm: 0000000000000000', b'', None),
    (True, 'NoNewPrivs: 1\nCapPrm: 0000000000200000', b'', None),
    (True, 'NoNewPrivs: 1', b'', None),
    (True, None, b'', None),
    (True, 'NoNewPrivs: 1\nCapPrm: 0', SSH_REJECTION + b'\n', None),
])
def test_opaque_daemon_failure_requires_specific_fuse_evidence(tmp_path, monkeypatch, device, status, extra, expected):
    from opencommander.i18n import text

    proc = tmp_path / 'status'
    if status is not None:
        proc.write_text(status)
    monkeypatch.setattr(online_ui, 'FUSE_DEVICE', Path('/dev/null') if device else tmp_path / 'missing')
    monkeypatch.setattr(online_ui, 'PROCESS_STATUS', proc)
    error = (extra + b'ERROR : Daemon timed out. Failed to terminate daemon pid 1: os: process already finished\n'
             b'CRITICAL: Fatal error: daemon exited with error code 1\n')
    if expected:
        with pytest.raises(online_ui.FuseUnavailable) as caught:
            online_ui.check_fuse_failure(error, 'fr')
        assert str(caught.value) == text('fr', expected)
    else:
        assert online_ui.check_fuse_failure(error, 'fr') is None
