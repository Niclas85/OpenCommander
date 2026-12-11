"""The same Qt interaction tests for both desktop platforms."""
from test_ui import *


def test_windows_drop_rejects_destination_replaced_during_conflict(window, app, monkeypatch):
    from PySide6.QtCore import QMimeData, QPointF, QUrl, Qt
    from PySide6.QtGui import QDropEvent

    left, right = window.panes
    source = left.directory / 'Grüße.txt'
    target = right.directory
    previous = target.with_name('original-drop-target')
    (target / source.name).write_bytes(b'keep this existing file')

    def confirm(collisions, move=False):
        assert collisions == [source.name]
        target.rename(previous)
        target.mkdir()
        (target / 'marker.txt').write_bytes(b'keep replacement marker')
        return 'replace'

    monkeypatch.setattr(window, 'conflict_mode', confirm)
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(str(source))])
    event = QDropEvent(QPointF(20, 260), Qt.CopyAction, mime, Qt.LeftButton, Qt.NoModifier)
    right.table.dropEvent(event)
    assert event.isAccepted()
    assert 'The destination folder changed' in window.status.text()
    assert not window.engine.transfers.jobs() and not window.engine.history
    assert (previous / source.name).read_bytes() == b'keep this existing file'
    assert [item.name for item in target.iterdir()] == ['marker.txt']


@pytest.mark.parametrize('changed_before_provider', [False, True])
def test_windows_checks_cloud_transfer_destination_on_both_sides_of_provider_access(window, monkeypatch,
                                                                                 changed_before_provider):
    from opencommander import online_ui
    from opencommander.operations import SafetyError
    from opencommander.transfer_store import guards_for

    profile = dict(id='qa-drop', kind='dropbox')
    root = online_ui.mount_path(window.state_dir, profile['id'])
    root.mkdir(parents=True, exist_ok=True)
    source = root / 'data.txt'
    source.write_bytes(b'isolated provider data')
    target = window.panes[1].directory
    previous = target.with_name('cloud-original-target')
    window.online_profiles = [profile]
    job = window.engine.transfers.create([source], target, 'keep', guards_for([source, target]),
                                         [dict(**profile, root=str(root), remote_directory='')])
    calls = []

    def swap_target():
        target.rename(previous)
        target.mkdir()
        (target / 'marker.txt').write_bytes(b'untouched marker')

    def connect_provider(*args):
        calls.append('provider')
        swap_target()

    monkeypatch.setattr(online_ui, 'mount_profile', connect_provider)
    if changed_before_provider:
        swap_target()
    with pytest.raises(SafetyError, match='Destination folder is missing or was replaced'):
        window.run_copy_job(job['id'])
    assert calls == ([] if changed_before_provider else ['provider'])
    assert not window.engine.history and window.engine.transfers.get(job['id'])['status'] == 'blocked'
    assert source.read_bytes() == b'isolated provider data'
    assert [item.name for item in target.iterdir()] == ['marker.txt']


def test_windows_folder_transfer_estimate_requires_agreeing_file_and_byte_progress(window, monkeypatch):
    from types import SimpleNamespace
    from opencommander import transfers_ui

    now = [100.0]
    monkeypatch.setattr(transfers_ui, 'time', SimpleNamespace(monotonic=lambda: now[0]))
    source, target = (pane.directory for pane in window.panes)
    job = window.engine.transfers.create([source / 'tree'], target, 'keep')
    card = window.transfers.add(job)
    card.state = 'running'
    card.started = 99.5
    progress = dict(phase='copying', name='tree', has_directories=True, bytes_done=2048,
                    bytes_total=8192, files_done=2, files_total=8)
    card.metrics = progress
    assert 'Restzeit unbekannt' in card.render()

    now[0] += 1
    assert 'Rest ca.' in card.render()
    card.metrics = dict(progress, bytes_done=6144)
    details = card.render()
    assert 'Restzeit unbekannt' in details and 'KiB/s' in details

    card.metrics = dict(progress, bytes_done=4096, files_done=4, bytes_resumed=3072, files_resumed=3)
    assert 'Restzeit unbekannt' in card.render()
    card.metrics = dict(progress, bytes_done=5120, files_done=5, bytes_resumed=3072, files_resumed=3)
    assert 'Rest ca.' in card.render()
    now[0] += 6
    assert 'Restzeit unbekannt' in card.render()

    card.metrics = dict(progress, phase='verifying', bytes_done=8192, files_done=8, verify_bytes_checked=8192)
    assert 'Rest ca.' not in card.render()
    assert card.progress.value() == 99
    card.state = 'complete'
    assert 'Rest ca.' not in card.render()
    assert card.progress.value() == 100
    window.engine.transfers.delete(job['id'])
