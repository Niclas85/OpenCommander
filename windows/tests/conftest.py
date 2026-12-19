import os
from pathlib import Path
import sys
import pytest

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / 'linux'))
sys.path.insert(0, str(REPO / 'linux/tests'))
os.environ.setdefault('QT_QPA_PLATFORM', 'offscreen')
os.environ['LANG'] = 'de_CH.UTF-8'  # Shared dialogue assertions use German labels.
import opencommander
os.environ['PATH'] = str(REPO / 'windows/build/runtime') + os.pathsep + os.environ.get('PATH', '')


@pytest.fixture(autouse=True)
def isolated_windows_tests(monkeypatch, tmp_path):
    # Shared Linux UI tests must never change real Windows shell associations.
    from opencommander import windows_shell
    monkeypatch.setattr(windows_shell, 'ask_default', lambda window: None)
    # The shared suites create small Python backends with POSIX shebangs.
    # Windows cannot execute those directly; preserve their argv through Python.
    import subprocess
    original_popen = subprocess.Popen
    def launch_fixture(command, *args, **kwargs):
        if isinstance(command, (list, tuple)) and command:
            executable = Path(command[0])
            if executable.is_absolute() and executable.is_relative_to(tmp_path):
                try:
                    with executable.open('rb') as stream:
                        python_fixture = stream.read(64).startswith(b'#!/usr/bin/python3')
                except OSError:
                    python_fixture = False
                if python_fixture:
                    command = [sys.executable, str(executable), *command[1:]]
        return original_popen(command, *args, **kwargs)
    monkeypatch.setattr(subprocess, 'Popen', launch_fixture)
    symlink = os.symlink
    def create_link(*args, **kwargs):
        try:
            return symlink(*args, **kwargs)
        except OSError as error:
            if getattr(error, 'winerror', None) == 1314:
                pytest.skip('Windows Developer Mode or symlink privilege required')
            raise
    monkeypatch.setattr(os, 'symlink', create_link)


# These assertions exercise Linux host services or POSIX-only fixture behavior.
# Windows equivalents live in test_windows.py; the original tests still run on Linux.
LINUX_ONLY = {
    'test_keyring_payload_not_in_command': 'Linux Secret Service subprocess; native Windows credentials tested separately',
    'test_gvfs_provider_detection_limits_rename_to_same_share': 'GVFS share namespaces are Linux-only; Windows uses UNC namespaces',
}


def pytest_collection_modifyitems(items):
    for item in items:
        reason = LINUX_ONLY.get(item.name.split('[')[0])
        if reason:
            item.add_marker(pytest.mark.skip(reason=reason))
