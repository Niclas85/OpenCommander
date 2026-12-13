import os
from pathlib import Path
import subprocess
import sys
import time
import pytest
from opencommander.desktop import folder_argument, socket_name, host_environment


def test_file_url_and_space_path(tmp_path):
    path = tmp_path / 'Meine Bilder'
    assert folder_argument(path.as_uri()) == path
    assert folder_argument(str(path)) == path
    with pytest.raises(ValueError):
        folder_argument('smb://server/share')
    assert socket_name(tmp_path) != socket_name(tmp_path / 'other')


def test_file_url_checks_authority_and_preserves_encoded_folder_name(tmp_path):
    path = tmp_path / 'Bücher #2026 – 100% & Foto'
    uri = path.as_uri()
    local_authority = uri.replace('file:///', 'file://localhost/', 1)
    assert folder_argument(local_authority) == path
    assert folder_argument('FILE:' + uri[5:]) == path
    for invalid in (uri + '?query', uri + '#fragment', 'file:relative', uri + '%ZZ', uri + '%00'):
        with pytest.raises(ValueError):
            folder_argument(invalid)
    if os.name != 'nt':
        with pytest.raises(ValueError):
            folder_argument(uri.replace('file:///', 'file://remote/', 1))


def test_path_probe_distinguishes_literal_folders_archive_members_and_denied_access(tmp_path, monkeypatch):
    from opencommander.desktop import typed_location
    from opencommander import path_probe

    special = tmp_path / 'Ordner.zip!' / 'Unterordner'
    special.mkdir(parents=True)
    path, archive, prefix = typed_location(str(tmp_path / 'Ordner.zip') + '!/' + special.name)
    assert path == special and archive == tmp_path / 'Ordner.zip' and prefix == 'Unterordner/'
    assert path_probe.inspect(str(path), str(archive)) == 'directory'
    archive.write_bytes(b'Fixture for type classification')
    missing = special.parent / 'Fehlt'
    assert path_probe.inspect(str(missing), str(archive)) == 'archive'
    with pytest.raises(ValueError):
        typed_location(str(archive) + '!/../a')
    with pytest.raises(ValueError):
        typed_location(archive.as_uri() + '%00')

    def denied(*args):
        raise PermissionError
    monkeypatch.setattr(path_probe.os, 'scandir', denied)
    assert path_probe.inspect(str(special)) == 'denied'


def test_read_only_helper_renews_idle_timeout_when_file_read_progresses(tmp_path, monkeypatch):
    from threading import Event
    from opencommander import desktop, platform_support

    heartbeat = tmp_path / 'progress'
    heartbeat.touch()
    worker = '''import json, os, sys, time
path = json.load(sys.stdin)['heartbeat']
for _ in range(5):
    time.sleep(.28)
    os.utime(path, None)
print(json.dumps('complete'))
'''
    monkeypatch.setattr(platform_support, 'helper_command', lambda _: [sys.executable, '-c', worker])
    assert desktop.read_only_helper('fixture', {'heartbeat': str(heartbeat)}, Event(), timeout=1.0,
                                    heartbeat=heartbeat) == 'complete'


@pytest.mark.parametrize('gap', ['starting', 'closing'])
def test_existing_instance_accepts_one_folder_after_transition(tmp_path, gap):
    folder = tmp_path / 'Bücher # 10%'
    folder.mkdir()
    parent_code = """\
import sys
from pathlib import Path
from PySide6.QtCore import QCoreApplication, QLockFile, QObject, QTimer
from opencommander.desktop import listen, socket_name

base = Path(sys.argv[1])
gap = sys.argv[2]
app = QCoreApplication([])
lock = QLockFile(str(base / 'instance.lock'))
assert lock.tryLock(0)

class Window(QObject):
    closing = gap == 'closing'
    def navigate(self, folder):
        with (base / 'navigation').open('a', encoding='utf-8') as output:
            output.write(str(folder) + '\\n')
    def isMinimized(self): return False
    def show(self): pass
    def raise_(self): pass
    def activateWindow(self): pass

window = Window()
window.active = window
server = listen(window, socket_name(base)) if window.closing else None
(base / 'ready').touch()

def proceed():
    global server
    if (base / 'retried').exists():
        timer.stop()
        window.closing = False
        if server is None:
            server = listen(window, socket_name(base))

timer = QTimer()
timer.timeout.connect(proceed)
timer.start(10)
QTimer.singleShot(10000, app.quit)
sys.exit(app.exec())
"""
    client_code = """\
import sys
from pathlib import Path
from PySide6.QtCore import QCoreApplication, QLockFile
from opencommander import desktop

app = QCoreApplication([])
base = Path(sys.argv[1])
original_forward = desktop.forward
def observe(name, folder):
    result = original_forward(name, folder)
    if result is None:
        (base / 'retried').touch()
    return result

desktop.forward = observe
lock = QLockFile(str(base / 'instance.lock'))
result = desktop.claim_instance(lock, desktop.socket_name(base), desktop.folder_argument(sys.argv[2]))
assert result == 'forwarded', result
"""
    env = dict(os.environ, PYTHONPATH=str(Path(__file__).resolve().parents[1]))
    if sys.platform == 'linux':
        long_tmp = tmp_path / ('temporary-' + 'x' * 105)
        long_tmp.mkdir()
        env['TMPDIR'] = str(long_tmp)
    with subprocess.Popen([sys.executable, '-c', parent_code, str(tmp_path), gap], env=env) as primary:
        try:
            deadline = time.monotonic() + 5
            while not (tmp_path / 'ready').is_file():
                assert primary.poll() is None and time.monotonic() < deadline
                time.sleep(.02)
            result = subprocess.run([sys.executable, '-c', client_code, str(tmp_path), folder.as_uri()],
                                    env=env, capture_output=True, text=True, timeout=9)
            assert result.returncode == 0, result.stderr
            assert (tmp_path / 'retried').is_file()
            assert (tmp_path / 'navigation').read_text(encoding='utf-8').splitlines() == [str(folder)]
        finally:
            primary.terminate()
            primary.wait(timeout=5)


def test_external_environment(monkeypatch):
    monkeypatch.setenv('LD_LIBRARY_PATH', '/bundle')
    monkeypatch.setenv('LD_LIBRARY_PATH_ORIG', '/system')
    monkeypatch.setenv('QT_PLUGIN_PATH', '/bundle/plugins')
    env = host_environment()
    assert env['LD_LIBRARY_PATH'] == '/system'
    assert 'QT_PLUGIN_PATH' not in env
