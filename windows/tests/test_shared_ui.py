"""The same Qt interaction tests for both desktop platforms."""
from test_ui import *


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
