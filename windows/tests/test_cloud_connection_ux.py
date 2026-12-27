import sys
from types import SimpleNamespace
from contextlib import nullcontext
import threading

import pytest
from opencommander import cloud_capacity, windows_mounts


@pytest.mark.parametrize('views,expected', [([True], True), ([False, True], True), ([False, False], False)])
def test_registry(monkeypatch, views, expected):
    seen = []
    def read(hive, name, _, mask):
        seen.append(mask)
        if not views[len(seen)-1]:
            raise FileNotFoundError()
        return nullcontext()
    monkeypatch.setitem(sys.modules, 'winreg', SimpleNamespace(HKEY_LOCAL_MACHINE=0, KEY_READ=4,
        KEY_WOW64_32KEY=1, KEY_WOW64_64KEY=2, OpenKey=read))
    assert windows_mounts.winfsp_installed() == expected
    assert seen == [5, 6][:len(views)]


def test_provider_capacity(monkeypatch, tmp_path):
    from opencommander import cloud_listing, rclone_runtime
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'rclone')
    def query(cmd, cancel, deadline, **options):
        assert 'about' in cmd and '--json' in cmd and cmd[-1] == 'oc_test:'
        assert options['result_type'] is dict
        return {'free': 0, 'total': 5000000000}
    monkeypatch.setattr(cloud_listing, 'query', query)
    for kind in cloud_capacity.PROVIDERS:
        values = cloud_capacity.capacity(SimpleNamespace(), dict(kind=kind, id='oc_test',
            external=True, config_path=str(tmp_path/'rclone.conf')), threading.Event())
        assert cloud_capacity.format_capacity(values, True) == 'Verfügbar: 0 B\nBelegt: Nicht verfügbar\nGesamt: 5 GB'
    assert cloud_capacity.format_capacity(dict(free=-1, used=True, total='123'), False).count('Unavailable') == 3


def test_new_dropbox_first(tmp_path):
    from PySide6.QtWidgets import QApplication, QWidget
    from opencommander.online_ui import OnlineDialog
    app = QApplication.instance() or QApplication([])
    main = QWidget()
    main.state_dir = tmp_path
    main.language = 'de'
    main.online_profiles = [dict(id='oc_saved', name='Demo', kind='dropbox')]
    dialog = OnlineDialog(main)
    dialog.provider.setCurrentIndex(dialog.provider.findData('dropbox'))
    assert 'Dropbox' in dialog.next_button.text()
    assert 'Neue Verbindung' in dialog.setup_heading.text()
    assert 0 <= dialog.form_layout.indexOf(dialog.provider) < dialog.form_layout.indexOf(dialog.saved_controls)
    assert not dialog.name.text() and dialog.saved.currentText() == 'Demo'
    dialog.set_icloud_setup(True)
    assert dialog.saved_controls.isHidden()
    dialog.set_icloud_setup(False)
    assert not dialog.saved_controls.isHidden()
    dialog.deleteLater()
    app.processEvents()


def test_winfsp_denied_is_not_missing(monkeypatch):
    def denied(*args):
        raise PermissionError()
    monkeypatch.setitem(sys.modules, 'winreg', SimpleNamespace(HKEY_LOCAL_MACHINE=0, KEY_READ=4,
        KEY_WOW64_32KEY=1, KEY_WOW64_64KEY=2, OpenKey=denied))
    with pytest.raises(RuntimeError, match='Could not read'):
        windows_mounts.winfsp_installed()


def test_winfsp_download_and_recheck(monkeypatch):
    from PySide6.QtWidgets import QApplication, QMessageBox
    from PySide6.QtGui import QDesktopServices
    app = QApplication.instance() or QApplication([])
    answers = iter([False, True])
    monkeypatch.setattr(windows_mounts, 'winfsp_installed', lambda: next(answers))
    opened = []
    monkeypatch.setattr(QDesktopServices, 'openUrl', lambda url: opened.append(url.toString()))
    def choose(box):
        text = 'Erneut prüfen' if opened else 'Download öffnen'
        return next(b for b in box.buttons() if b.text() == text)
    monkeypatch.setattr(QMessageBox, 'exec', lambda box: None)
    monkeypatch.setattr(QMessageBox, 'clickedButton', choose)
    assert windows_mounts.require_winfsp(None, True)
    assert opened == ['https://winfsp.dev/rel/']
