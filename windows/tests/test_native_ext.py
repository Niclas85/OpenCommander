"""Native WinFsp end-to-end test with an explicitly supplied disposable ext fixture."""
import gzip
import hashlib
import os
from pathlib import Path

import pytest
from PySide6.QtWidgets import QFileDialog, QMessageBox, QPushButton
from PySide6.QtTest import QSignalSpy
from test_ui import app, wait, window, window_without_integration_scan
from opencommander import windows_native_ext as native


@pytest.mark.skipif(not os.getenv('OC_EXT_FIXTURES') or not Path(os.getenv('OC_EXT_DRIVER', native.executable())).is_file(),
                    reason='Native driver and synthetic ext fixture required')
def test_native_ext_app(window_without_integration_scan, app, tmp_path, monkeypatch):
    if os.getenv('OC_EXT_DRIVER'):
        monkeypatch.setattr(native, 'executable', lambda: Path(os.environ['OC_EXT_DRIVER']))
    main = window_without_integration_scan
    image = tmp_path / 'test.img'
    data = gzip.decompress((Path(os.environ['OC_EXT_FIXTURES']) / 'ext4.gz').read_bytes())
    image.write_bytes(data)
    left, right = main.panes
    old = right.directory
    main.activate(right)
    monkeypatch.setattr('opencommander.integrations.invoke', lambda *a, **kw: [])
    main.connections()
    main.connections_dialog.findChild(QPushButton, 'nativeExt').click()
    dialog = main.native_ext
    monkeypatch.setattr(QFileDialog, 'getOpenFileName', lambda *a: (str(image), ''))
    dialog.pick.click()
    assert not dialog.write.isChecked()
    dialog.write.setChecked(True)
    monkeypatch.setattr(QMessageBox, 'warning', lambda *a: QMessageBox.No)
    dialog.start.click()
    assert dialog.drive is None and image.read_bytes() == data
    monkeypatch.setattr(QMessageBox, 'warning', lambda *a: QMessageBox.Yes)
    dialog.start.click()
    try:
        wait(app, lambda: dialog.ready or not dialog.drive)
        assert dialog.ready, dialog.status.text()
        wait(app, lambda: right.directory.drive == dialog.drive and any(
            e.name == 'lost+found' for e in right.model.entries))
        main.activate(left)
        left.table.selectRow(0)
        done = QSignalSpy(main.operation_finished)
        main.actions['copy'].trigger()
        wait(app, lambda: done.count() > 0)
        assert done.at(0)[0] is None
        copied = right.directory / 'Grüße.txt'
        assert copied.read_bytes() == (left.directory / copied.name).read_bytes()
        print('native Qt copy SHA256', hashlib.sha256(copied.read_bytes()).hexdigest())
        assert not main.close()
        assert dialog.isVisible()
        dialog.stop.click()
        assert dialog.ready and dialog.retry == 0
    finally:
        right.navigate(old)
        wait(app, lambda: not main.busy and right.directory == old)
        dialog.stop.click()
        wait(app, lambda: not dialog.drive or not dialog.retry, timeout=25)
        if dialog.drive:
            message = (dialog.status.text(), bytes(dialog.process.readAllStandardError())[:350],
                       right.watcher.directories())
            print('unmount failure', message, dialog.process.state(),flush=True)
            dialog.process.closeWriteChannel()
            wait(app, lambda: not dialog.drive)
            pytest.fail(str(message))
        assert dialog.process.exitCode() == 0
    assert image.read_bytes() != data
    image.unlink()


@pytest.mark.parametrize('accepted', [False, True])
def test_partition_approval_responsive(window_without_integration_scan, app, monkeypatch, tmp_path, accepted):
    from threading import Event
    from PySide6.QtCore import QTimer

    dialog = native.NativeExtDialog(window_without_integration_scan, lambda de, en: en)
    dialog.sources.addItem('QA', ('12:1', 'synthetic', 16 << 20, False))
    monkeypatch.setattr(native, 'executable', lambda: Path(__file__))
    monkeypatch.setattr(native, 'free_drive', lambda: 'R:')
    pending, release, tick = Event(), Event(), Event()

    def wait_for_consent(owner, mode, source, drive, guid):
        assert (mode, source, drive, guid) == ('ro', '12:1', 'R:', 'synthetic')
        pending.set()
        assert release.wait(4)
        return accepted

    monkeypatch.setattr(native, 'launch_volume', wait_for_consent)
    try:
        dialog.start.click()
        QTimer.singleShot(1, tick.set)
        wait(app, lambda: pending.is_set() and tick.is_set(), timeout=2)
        assert not dialog.start.isEnabled() and not dialog.scan.isEnabled()
        assert dialog.launching == 'R:'
    finally:
        release.set()
    wait(app, lambda: dialog.launching is None)
    assert dialog.start.isEnabled()
    assert ('started' if accepted else 'cancelled') in dialog.status.text()
