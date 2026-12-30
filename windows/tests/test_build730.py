"""Build 730 Windows parity: private staging, readback and pane targeting."""
from hashlib import sha256

import pytest
from PySide6.QtCore import Qt

from opencommander import resumable_copy as copy
from opencommander.file_drag import open_pane_drop
from opencommander.operations import FileEngine, SafetyError
from opencommander.transfer_store import guards_for


def test_pane_target_matrix():
    left, right = object(), object()
    for flags in (Qt.NoModifier, Qt.ControlModifier, Qt.AltModifier):
        assert open_pane_drop(left, right, flags)
        assert not open_pane_drop(left, right, flags | Qt.ShiftModifier)
        assert not open_pane_drop(None, right, flags)
        assert not open_pane_drop(left, left, flags)


def prepare(tmp_path):
    source, dest = tmp_path / 'tree', tmp_path / 'dest'
    dest.mkdir()
    (source / 'nested').mkdir(parents=True)
    (source / 'a.txt').write_bytes(b'first')
    (source / 'nested' / 'b.txt').write_bytes(b'second')
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], dest, 'keep', guards_for([source, dest]),
                                  extra_ntfs_checks=True, early_folder_copy=True)
    return engine, source, dest, job['id']


def test_early_native_tree(tmp_path, monkeypatch):
    engine, source, dest, key = prepare(tmp_path)
    events = []
    engine.metrics_report = events.append
    monkeypatch.setattr(engine, 'plan_transfer', lambda _: pytest.fail('premature inventory'))
    engine.transfer([], dest, job_id=key)
    assert any(e.get('counting_during_copy') and e['bytes_done'] for e in events)
    assert any(e['phase'] == 'readback' for e in events)
    assert any(e['bytes_total'] == 11 and e['files_total'] == 2 for e in events)
    for path in source.rglob('*.txt'):
        target = dest / path.relative_to(tmp_path)
        assert sha256(path.read_bytes()).digest() == sha256(target.read_bytes()).digest()


def test_extra_ntfs_blocks_bad_digest(tmp_path, monkeypatch):
    engine, source, dest, key = prepare(tmp_path)
    monkeypatch.setattr(copy, 'digest_file', lambda *a, **k: '0' * 64)
    with pytest.raises(SafetyError, match='checksum mismatch'):
        engine.transfer([], dest, job_id=key)
    assert not (dest / source.name).exists()
    assert engine.transfers.get(key)['extra_ntfs_checks']


def test_restart_after_early_copy(tmp_path):
    engine, source, dest, key = prepare(tmp_path)

    def interrupt(event):
        if event['files_done'] == 1:
            engine.pause.set()
            engine.cancel.set()

    engine.metrics_report = interrupt
    with pytest.raises(copy.Cancelled):
        engine.transfer([], dest, job_id=key)
    assert not (dest / source.name).exists()
    restored = FileEngine(tmp_path / 'state')
    events = []
    restored.metrics_report = events.append
    restored.transfer([], dest, job_id=key)
    assert any(e['phase'] == 'resuming' and e['resume_files_total'] == 1 for e in events)
    assert (dest / 'tree/nested/b.txt').read_bytes() == b'second'
    assert (dest / 'tree/a.txt').read_bytes() == b'first'


@pytest.mark.parametrize('changed', ['source', 'target', None])
def test_exfat_complete_checkpoint(tmp_path, monkeypatch, changed):
    import os
    from pathlib import Path
    from opencommander import transfer_store

    source = tmp_path / 'removable'
    target = tmp_path / 'ntfs'
    source.mkdir()
    target.mkdir()
    original = source / 'qa.txt'
    original.write_bytes(b'first')
    real_mount = copy.mount_identity

    def mount(path):
        actual = real_mount(path)
        return dict(actual, filesystem='exFAT') if Path(path) == source else actual

    monkeypatch.setattr(transfer_store, 'mount_identity', mount)
    monkeypatch.setattr(copy, 'mount_identity', mount)
    engine = FileEngine(tmp_path / 'state')
    key = engine.transfers.create([source], target, 'keep', guards_for([source, target]),
                                  early_folder_copy=True)['id']

    def interrupt(event):
        if event['files_done'] == 1:
            engine.pause.set()
            engine.cancel.set()

    engine.metrics_report = interrupt
    with pytest.raises(copy.Cancelled):
        engine.transfer([], target, job_id=key)
    restored = FileEngine(tmp_path / 'state')
    if changed == 'source':
        before = original.stat()
        original.write_bytes(b'other')
        os.utime(original, ns=(before.st_atime_ns, before.st_mtime_ns))
    if changed == 'target':
        publish = restored.publish

        def change_after_publish(stage, dest, *args):
            backup = publish(stage, dest, *args)
            (dest / original.name).write_bytes(b'other')
            return backup

        monkeypatch.setattr(restored, 'publish', change_after_publish)
    if changed:
        with pytest.raises(SafetyError):
            restored.transfer([], target, job_id=key)
        assert restored.transfers.get(key)['status'] == 'blocked'
    else:
        restored.transfer([], target, job_id=key)
        assert (target / 'removable/qa.txt').read_bytes() == b'first'


def test_preserve_legal_windows_names(tmp_path):
    engine, source, dest, key = prepare(tmp_path)
    names = ('._Bild', 'a%3F', 'a%253F', 'Grüsse.txt')
    for name in names:
        (source / name).write_bytes(name.encode())
    engine.transfer([], dest, job_id=key)
    for name in names:
        assert (dest / source.name / name).read_bytes() == name.encode()


@pytest.mark.parametrize('move,conflict', [(True, 'keep'), (False, 'replace')])
def test_move_and_replace_keep_inventory(tmp_path, move, conflict):
    source, dest = tmp_path / 'source', tmp_path / 'dest'
    source.mkdir()
    dest.mkdir()
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], dest, conflict, guards_for([source, dest]),
                                  move=move, early_folder_copy=True)
    assert not job.get('early_folder_copy')
    assert not job.get('extra_ntfs_checks')
