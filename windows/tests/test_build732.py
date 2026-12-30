"""Live NTFS checks, scoped to disposable pytest files and their exact Shell receipts."""
from pathlib import Path
import pytest

from opencommander.operations import FileEngine, SafetyError, UndoConflict
from opencommander.windows_recycle import Plan, inspect_tree, local_identity, process, guard


def plan(paths, mode):
    return Plan(tuple(paths), [local_identity(p) for p in paths], mode, [inspect_tree(p) for p in paths])


def setup_pair(root):
    a, b = root / 'Ä-732.txt', root / 'Ordner'
    a.write_bytes(b'Hello 732')
    b.mkdir()
    (b / 'B.txt').write_bytes(b'732')
    (b / 'leer').touch()
    return a, b


@pytest.mark.parametrize('mode', ['recycle', 'private'])
def test_restore_after_restart(tmp_path, mode):
    a, b = setup_pair(tmp_path)
    engine = FileEngine(tmp_path / 'profile')
    plan([a, b], mode).apply(engine)
    assert not a.exists() and not b.exists()
    engine = FileEngine(engine.state_dir)
    rows = [(op['id'], r['source'], r['destination']) for op in engine.history for r in op['records']]
    assert len(rows) == 2
    a.write_bytes(b'foreign')
    with pytest.raises((UndoConflict, SafetyError)):
        process(engine, rows[:1], False)
    assert a.read_bytes() == b'foreign'
    a.unlink()
    process(engine, rows[:1], False)
    assert a.read_bytes() == b'Hello 732' and not b.exists()
    engine.undo()
    assert (b / 'B.txt').read_bytes() == b'732' and (b / 'leer').exists()
    assert not engine.history


@pytest.mark.parametrize('mode', ['recycle', 'private'])
def test_empty_shown_only(tmp_path, mode):
    a, b = setup_pair(tmp_path)
    engine = FileEngine(tmp_path / 'profile')
    plan([a, b], mode).apply(engine)
    rows = [(op['id'], r['source'], r['destination']) for op in engine.history for r in op['records']]
    assert len(rows) == 2
    process(engine, rows, True)
    assert not engine.history and not any(Path(row[2]).exists() for row in rows)


def test_permanent(tmp_path):
    a, b = setup_pair(tmp_path)
    engine = FileEngine(tmp_path / 'profile')
    job = plan([a, b], 'permanent')
    assert a.is_file() and b.is_dir()
    job.apply(engine)
    assert not a.exists() and not b.exists() and not engine.history
    assert not list(tmp_path.glob('.OpenCommander*'))


def test_stale(tmp_path):
    a, b = setup_pair(tmp_path)
    engine = FileEngine(tmp_path / 'profile')
    job = plan([b], 'permanent')
    (b / 'B.txt').write_bytes(b'replaced')
    with pytest.raises(SafetyError):
        job.apply(engine)
    assert (b / 'B.txt').exists()


@pytest.mark.parametrize('name', ['.OpenCommanderTrash-123', '.OpenCommanderUndo-123', '$Recycle.Bin'])
def test_reject_reserved(tmp_path, name):
    with pytest.raises(SafetyError):
        guard(tmp_path / name / 'data')


def test_cleanup_guards(tmp_path):
    from opencommander.windows_recycle import empty_helpers, cleanup
    a, b = setup_pair(tmp_path)
    engine = FileEngine(tmp_path / 'profile')
    plan([a, b], 'private').apply(engine)
    assert not empty_helpers(engine)
    rows = [(op['id'], r['source'], r['destination']) for op in engine.history for r in op['records']]
    process(engine, rows, False)
    empty = empty_helpers(engine)
    assert len(empty) == 2
    reserved = Path(empty[0]['path'])
    (reserved / 'protected.txt').write_bytes(b'keep')
    unknown = tmp_path / ('.OpenCommanderTrash-' + 'a' * 32)
    unknown.mkdir()
    assert cleanup(engine, empty) == 1
    assert unknown.is_dir() and (reserved / 'protected.txt').read_bytes() == b'keep'
    assert not empty_helpers(engine)


def test_reject_non_recycling_callback():
    from concurrent.futures import ThreadPoolExecutor
    def check():
        from opencommander.windows_recycle_shell import Receipt
        from win32com.server.exception import COMException
        with pytest.raises(COMException):
            Receipt().PreDeleteItem(0, None)
    with ThreadPoolExecutor(max_workers=1) as pool:
        pool.submit(check).result()


def test_no_permanent_in_sync_tree(tmp_path, monkeypatch):
    from opencommander import windows_recycle
    _, folder = setup_pair(tmp_path)
    monkeypatch.setattr(windows_recycle, 'registered_sync_item', lambda item: item.name == 'B.txt')
    with pytest.raises(SafetyError):
        plan([folder], 'permanent')
    assert (folder / 'B.txt').exists()


def test_restore_rejects_changed_bin_item(tmp_path):
    engine = FileEngine(tmp_path / 'state')
    a, _ = setup_pair(tmp_path)
    plan([a], 'recycle').apply(engine)
    record = engine.history[-1]['records'][0]
    expected = record['metadata']
    record['metadata'] = 'invalid'
    with pytest.raises(SafetyError):
        engine.undo()
    assert not a.exists()
    record['metadata'] = expected
    engine.undo()
    assert a.read_bytes() == b'Hello 732'

@pytest.mark.parametrize('stop', [False, True])
def test_saved_mount_read_only_sharing_violation(tmp_path, monkeypatch, stop):
    import threading
    from types import SimpleNamespace
    from opencommander import online_ui, windows_mounts
    main = SimpleNamespace(state_dir=tmp_path)
    profile = {'id': 'oc_732', 'kind': 'ftp'}
    path = online_ui.private_config(tmp_path)
    path.write_bytes(b'[oc_732]\ntype = ftp\n')
    monkeypatch.setattr(online_ui, 'private_config', lambda *_: pytest.fail('write open'))
    monkeypatch.setattr(windows_mounts, 'mount_profile', lambda *_: 'ready')
    cancel = threading.Event()
    read = online_ui.server.read_config
    calls = []

    def locked(file, *, strict):
        assert strict and file == path
        calls.append(file)
        if len(calls) == 1:
            if stop:
                cancel.set()
            raise PermissionError(13, 'sharing violation', str(path), 32)
        return read(file, strict=True)

    monkeypatch.setattr(online_ui.server, 'read_config', locked)
    if stop:
        with pytest.raises(RuntimeError, match='Cancelled'):
            online_ui._mount_profile(main, profile, cancel)
        assert len(calls) == 1
    else:
        assert online_ui._mount_profile(main, profile, cancel) == 'ready'
        assert len(calls) == 2
    assert path.read_bytes() == b'[oc_732]\ntype = ftp\n'

def test_unicode_long_copy_metadata_and_undo(tmp_path):
    import hashlib
    import os
    engine = FileEngine(tmp_path / 'profile')
    directory = tmp_path / 'source' / ('Grüsse-' * 19) / ('Ä-' * 58)
    directory.mkdir(parents=True)
    src = directory / 'Prüfung-東京.txt'
    assert len(str(src)) > 260
    src.write_bytes(b'732 unicode')
    os.utime(src, (1680000000, 1680000000))
    dest = tmp_path / 'dest'
    dest.mkdir()
    engine.transfer([src], dest)
    copy = dest / src.name
    assert hashlib.sha256(copy.read_bytes()).digest() == hashlib.sha256(src.read_bytes()).digest()
    assert copy.stat().st_mtime_ns == src.stat().st_mtime_ns
    engine.undo()
    assert not copy.exists() and src.read_bytes() == b'732 unicode'

def test_many_files_resume_and_hash(tmp_path):
    from hashlib import sha256
    from opencommander.operations import Cancelled
    from opencommander.transfer_store import guards_for
    state, source, dest = [tmp_path / n for n in ('profile', 'Reise', 'Album')]
    source.mkdir()
    dest.mkdir()
    for i in range(64):
        (source / f'Bär-{i:02}.txt').write_bytes(bytes([i]) * 1024)
    engine = FileEngine(state)
    job = engine.transfers.create([source], dest, 'keep', guards_for([source, dest]),
                                  extra_ntfs_checks=True, early_folder_copy=True)
    events = []

    def interrupt(event):
        events.append(event)
        if event['files_done'] >= 8:
            engine.pause.set()
            engine.cancel.set()

    engine.metrics_report = interrupt
    with pytest.raises(Cancelled):
        engine.transfer([], dest, job_id=job['id'])
    assert any(e.get('counting_during_copy') and e['bytes_done'] for e in events)
    assert not (dest / source.name).exists()
    resumed = FileEngine(state)
    resumed.metrics_report = events.append
    resumed.transfer([], dest, job_id=job['id'])
    assert any(e['phase'] == 'resuming' for e in events)
    assert any(e['files_total'] == 64 and e['bytes_total'] == 65536 for e in events)

    def hashes(directory):
        return {p.name: sha256(p.read_bytes()).hexdigest() for p in directory.iterdir()}

    assert hashes(source) == hashes(dest / source.name)
    resumed.undo()
    assert not (dest / source.name).exists() and len(hashes(source)) == 64
