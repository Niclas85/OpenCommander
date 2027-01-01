from pathlib import Path
import pytest
from PySide6.QtWidgets import QPushButton
from test_ui import app, window, wait, window_without_integration_scan
from opencommander import windows_ext as ext


@pytest.mark.parametrize('kind', ['ext2', 'ext3', 'ext4'])
@pytest.mark.parametrize('flags,readonly', [('ro rw', True), ('rw ro', True), ('rw rw', False)])
def test_mountinfo(kind, flags, readonly):
    vfs, fs = flags.split()
    rows = ext.parse_mounts('QA', f'5 2 8:3 / /mnt/wsl/Disk\\040A {vfs},relatime shared:2 - {kind} /dev/sdb1 {fs},nosuid')
    assert len(rows) == 1
    assert rows[0].path == Path(r'\\wsl.localhost\QA\mnt\wsl\Disk A')
    assert rows[0].readonly is readonly


def test_ignore_non_ext_and_aliases():
    assert not ext.parse_mounts('QA', '''1 2 3 / /mnt/c rw - 9p C: rw
2 3 4 / /mnt/wslg/distro ro - ext4 /dev/sda ro
3 4 5 / /mnt/../other rw - ext4 /dev/sda rw
4 5 6 /sub /alias rw - ext4 /dev/sda rw''')
    with pytest.raises(ValueError):
        ext.parse_mounts('../QA', '')


@pytest.mark.parametrize('lang,changed', [('de', True), ('en', False)])
def test_dialog(window_without_integration_scan, app, monkeypatch, tmp_path, lang, changed):
    window = window_without_integration_scan
    monkeypatch.setattr('opencommander.integrations.invoke', lambda: [])
    window.change_language(lang)
    monkeypatch.setattr(ext, 'distributions', lambda: ['QA'])
    rows = ext.parse_mounts('QA', '1 2 8:1 / / rw - ext4 /dev/sda rw')
    monkeypatch.setattr(ext, 'volumes', lambda _: list(rows))
    monkeypatch.setattr(ext.Volume, 'path', property(lambda _: tmp_path))
    calls = []
    monkeypatch.setattr(window, 'connection_opened', calls.append)
    window.activate(window.panes[1])
    window.connections()
    parent = window.connections_dialog
    parent.findChild(QPushButton, 'linuxVolumes').click()
    dialog = parent.findChild(ext.LinuxVolumes)
    wait(app, lambda: not dialog.busy)
    assert dialog.combo.currentText() == 'QA'
    dialog.scan.click()
    wait(app, lambda: not dialog.busy)
    assert dialog.choose.isEnabled()
    assert ('Lesen und Schreiben' if lang == 'de' else 'Read and write') in dialog.items.item(0).text()
    if changed:
        rows.clear()
    dialog.choose.click()
    wait(app, lambda: bool(calls) or (changed and not dialog.busy))
    assert calls == ([] if changed else [tmp_path])
    if changed:
        assert not dialog.choose.isEnabled()
        dialog.reject()
    parent.close()


def test_live_ext4_gui_copy(window_without_integration_scan, app):
    """Opt in with an existing isolated WSL2 distribution, never a physical disk."""
    window = window_without_integration_scan
    import hashlib
    import os
    import uuid

    distro = os.environ.get('OPENCOMMANDER_TEST_WSL_DISTRO')
    if not distro:
        pytest.skip('Set OPENCOMMANDER_TEST_WSL_DISTRO for the live WSL test')
    assert distro in ext.distributions()
    window.activate(window.panes[1])
    window.connections()
    parent = window.connections_dialog
    parent.findChild(QPushButton, 'linuxVolumes').click()
    dialog = parent.findChild(ext.LinuxVolumes)
    wait(app, lambda: not dialog.busy)
    dialog.combo.setCurrentText(distro)
    assert dialog.combo.currentText() == distro
    dialog.scan.click()
    wait(app, lambda: not dialog.busy)
    index, root = next((i, v) for i, v in enumerate(dialog.rows)
                       if v.target == '/' and v.filesystem == 'ext4' and not v.readonly)
    dialog.items.setCurrentRow(index)
    pane = window.active
    dialog.choose.click()
    wait(app, lambda: pane.directory == root.path)
    name = 'oc-qa-' + uuid.uuid4().hex
    linux = '/var/tmp/' + name
    assert ext.command('-d', distro, '--exec', '/usr/bin/findmnt', '-rn', '-o', 'FSTYPE',
                       '-T', '/var/tmp').strip() == b'ext4'
    ext.command('-d', distro, '--exec', '/bin/mkdir', '-m', '700', linux)
    target = root.path / 'var' / 'tmp' / name
    source = next(p for p in window.panes if p != pane)
    original = source.directory / 'Grüße.txt'
    expected = hashlib.sha256(original.read_bytes()).hexdigest()
    try:
        marker = target / 'ready.txt'
        marker.write_bytes(b'ready')
        pane.navigate(target)
        from PySide6.QtTest import QSignalSpy
        wait(app, lambda: not pane.loading_bar.isVisible(), timeout=30)
        assert pane.directory == target
        assert any(e.path == marker for e in pane.model.entries), (pane.message.text(), len(pane.model.entries))
        row = next(i for i, e in enumerate(source.model.entries) if e.path == original)
        window.activate(source)
        source.table.selectRow(source.proxy.mapFromSource(source.model.index(row, 0)).row())
        result = QSignalSpy(window.operation_finished)
        window.actions['copy'].trigger()
        wait(app, lambda: result.count() == 1, timeout=40)
        assert result.at(0)[0] is None
        assert (target / original.name).is_file()
        observed = ext.command('-d', distro, '--exec', '/usr/bin/sha256sum', linux + '/' + original.name)
        assert observed.split()[0].decode() == expected
        window.engine.rename(target / original.name, 'Kopie.txt')
        window.engine.transfer([target / 'Kopie.txt'], source.directory)
        assert (source.directory / 'Kopie.txt').read_bytes() == original.read_bytes()
        print('ext4 GUI copy and roundtrip SHA256', expected)
    finally:
        for filename in [original.name, 'Kopie.txt', 'ready.txt']:
            (target / filename).unlink(missing_ok=True)
        target.rmdir()
