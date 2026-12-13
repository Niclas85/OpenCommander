"""Run the shared external cloud suite on Windows."""
import json
from pathlib import Path
from types import SimpleNamespace

import pytest
from opencommander import provider_mounts, windows_mounts

from test_external_cloud import *


@pytest.mark.parametrize('override', [False, True])
def test_external_mount_readback_flags_win_fsp_account_overrides(tmp_path, monkeypatch, override):
    root = tmp_path / 'cloud'
    config = tmp_path / 'client.conf'
    config.write_text('[remote]\ntype = dropbox\n')
    process = SimpleNamespace(environ=lambda: {'RCLONE_CONFIG_REMOTE_TOKEN': 'fixture'} if override else {})
    args = ['rclone.exe', 'mount', 'remote:Work', str(root), '--config', str(config), '--vfs-cache-mode', 'full']
    monkeypatch.setattr(windows_mounts, 'processes', lambda: [(process, args, 'remote:Work', root)])
    monkeypatch.setattr(windows_mounts, '_known_roots', set())
    monkeypatch.setattr(provider_mounts, '_roots', set())
    monkeypatch.setattr(Path, 'is_mount', lambda self: self == root)
    [profile] = windows_mounts.discover()
    assert profile['readback'] is not override
    assert 'TOKEN' not in json.dumps(profile)
