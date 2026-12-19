import errno
import os
from pathlib import Path
import stat
import zipfile
from types import SimpleNamespace

import pytest
from opencommander import operations as ops
from opencommander.operations import FileEngine, SafetyError, CleanupError, Cancelled
from opencommander.filesystem import listing, archive_listing
from opencommander.platform_support import native_path


@pytest.fixture
def fixture(tmp_path):
    left, right = tmp_path / 'left', tmp_path / 'right'
    left.mkdir()
    right.mkdir()
    return FileEngine(tmp_path / 'state'), left, right


def write(path, value='fixture content'):
    path.write_text(value)
    return path


@pytest.mark.skipif(os.name != 'nt', reason='Requires a Windows file sharing handle')
@pytest.mark.parametrize('release_on_retry', [True, False], ids=['transient', 'persistent'])
def test_history_save_with_native_windows_reader(fixture, monkeypatch, release_on_retry):
    import win32con
    import win32file
    from opencommander import windows_native

    engine, left, right = fixture
    source = write(left / 'first.txt')
    engine.transfer([source], right, conflict='keep')
    original = engine.history_file.read_bytes()
    engine.history.clear()
    handle = win32file.CreateFile(
        str(engine.history_file), win32con.GENERIC_READ,
        win32con.FILE_SHARE_READ | win32con.FILE_SHARE_WRITE, None,
        win32con.OPEN_EXISTING, win32con.FILE_ATTRIBUTE_NORMAL, None,
    )
    delays = []

    def pause_before_retry(delay):
        delays.append(delay)
        assert engine.history_file.read_bytes() == original
        if release_on_retry:
            handle.Close()

    monkeypatch.setattr(windows_native.time, 'sleep', pause_before_retry)
    try:
        if release_on_retry:
            engine.save()
            assert len(delays) == 1
            assert FileEngine(engine.state_dir).history == []
        else:
            with pytest.raises(PermissionError):
                engine.save()
            assert 0 < sum(delays) < 1
            assert engine.history_file.read_bytes() == original
    finally:
        if not release_on_retry or not delays:
            handle.Close()
    assert not list(engine.state_dir.glob('.history-*'))


@pytest.mark.parametrize('replace_backup', [False, True])
def test_chained_move_undo_requires_and_restores_the_original_source(fixture, monkeypatch, replace_backup):
    engine, left, right = fixture
    source = write(left / 'fixture.txt')
    identity = ops.safe_snapshot(source)
    previous = engine.begin('move')
    previous['records'].append(dict(kind='move', destination=str(source), snapshot=identity))
    current = engine.begin('move')
    monkeypatch.setattr(ops, 'windows_move_source_location', lambda path: {'share': 'fixture'})
    proof = engine.chained_move_source_proof(current, source)
    assert proof['snapshot'] == identity

    folder = left / '.OpenCommanderMove-fixture'
    folder.mkdir()
    backup = folder / source.name
    source.rename(backup)
    if replace_backup:
        backup.rename(folder / 'original')
        write(backup)
    target = write(right / source.name)
    record = dict(source_backup=str(backup), snapshot=ops.safe_snapshot(target), chained_move_source=proof)
    if replace_backup:
        with pytest.raises(ops.UndoConflict, match='source recovery changed'):
            engine.undo_preserved_source(record, source, target)
        assert not source.exists() and target.exists() and backup.exists()
    else:
        engine.undo_preserved_source(record, source, target)
        assert ops.safe_snapshot(source) == identity and not target.exists()
        assert not backup.exists()


def test_provider_folder_settles_without_restarting_verification_progress(fixture, monkeypatch):
    from opencommander import provider_mounts

    engine, left, right = fixture
    destination = right / 'folder'
    destination.mkdir()
    (destination / 'large').write_bytes(b'x' * 128)
    (destination / 'small').write_bytes(b'y')
    monkeypatch.setattr(provider_mounts, 'managed', lambda path: path == destination)
    original = ops.fingerprint
    reads = []

    def count_reads(path, *args, **kwargs):
        reads.append(path)
        return original(path, *args, **kwargs)

    monkeypatch.setattr(ops, 'fingerprint', count_reads)
    engine.transfer_metrics = {'provider_directory': True, 'verify_files_checked': 0}
    checked = []
    engine.metrics_report = lambda metrics: checked.append(metrics['verify_files_checked'])
    operation = engine.begin('copy')
    engine.record(operation, left / destination.name, destination, 'copy', cancellable=True)

    assert reads == [destination, destination]
    assert checked == [0, 1, 1, 2]
    assert engine.transfer_metrics['verify_bytes_checked'] == 129
    assert operation['records'][0]['snapshot']


@pytest.mark.parametrize('conflict',[False,True])
def test_ntfs_unsupported_no_replace_uses_guarded_rename_without_overwrite(fixture,monkeypatch,conflict):
    from opencommander import transfer_store
    engine,left,right=fixture
    source=left/'folder';source.mkdir();(source/'data').write_text('original')
    target=left/'renamed'
    if os.name == 'nt' and conflict:
        from desktop_test_support import directory_alias

        referent = left / 'temporary referent'
        referent.mkdir()
        with directory_alias(target, referent):
            referent.rmdir()
            with pytest.raises(FileExistsError):
                ops.rename_new(source, target)
            assert target.is_junction() and not referent.exists()
            assert (source / 'data').read_text() == 'original'
        return
    if conflict:target.symlink_to(left/'missing')
    class Rename:
        def __call__(self,*args):
            ops.ctypes.set_errno(errno.EINVAL);return -1
    class Lib:renameat2=Rename()
    monkeypatch.setattr(ops.ctypes,'CDLL',lambda *a,**kw:Lib())
    monkeypatch.setattr(transfer_store,'mount_identity',lambda p:dict(root=str(left),filesystem='fuseblk',device='fixture'))
    if conflict:
        with pytest.raises(FileExistsError):ops.rename_new(source,target)
        assert source.is_dir() and target.is_symlink()
    else:
        ops.rename_new(source,target)
        assert not source.exists() and (target/'data').read_text()=='original'


def test_new_text_file_does_not_truncate_existing_files_and_can_be_undone(fixture):
    engine,left,right=fixture
    engine.new_file(left,'Notizen.txt')
    assert (left/'Notizen.txt').read_bytes()==b''
    with pytest.raises(FileExistsError):engine.new_file(left,'Notizen.txt')
    engine.undo()
    assert not (left/'Notizen.txt').exists()
    (left/'Notizen.txt').write_text('keep')
    with pytest.raises(FileExistsError):engine.new_file(left,'Notizen.txt')
    assert (left/'Notizen.txt').read_text()=='keep'


def test_copy_unicode_and_persistent_undo(fixture):
    engine, left, right = fixture
    source = write(left / 'Grüße 日本語.txt')
    engine.transfer([source], right)
    target = right / source.name
    assert target.read_bytes() == source.read_bytes()
    restarted = FileEngine(engine.state_dir)
    restarted.undo()
    assert not target.exists()
    assert source.exists()
    assert any(p.read_bytes() == source.read_bytes() for p in right.glob('.OpenCommanderUndo-*/*'))
    assert not restarted.history


@pytest.mark.skipif(os.name != 'nt', reason='Windows published network verification')
@pytest.mark.parametrize('change', ['timestamp', 'replace', 'bytes', 'repeated-timestamp'])
def test_published_verification_retries_only_a_settling_write_time(fixture, monkeypatch, change):
    import hashlib

    engine, left, right = fixture
    source = write(left / 'Photo.txt', 'original')
    target = write(right / source.name, 'original')
    expected = hashlib.sha256(source.read_bytes()).hexdigest()
    operation = engine.begin('copy')
    real_fingerprint = ops.fingerprint
    calls = []
    verified = []

    def fingerprint(*args, **kwargs):
        calls.append(None)
        if len(calls) == 2:
            if change == 'replace':
                replacement = write(right / 'Replacement.txt', 'original')
                replacement.replace(target)
            elif change == 'bytes':
                target.write_bytes(b'changed!')
        return real_fingerprint(*args, **kwargs)

    def check_content(path, mode, checksum):
        assert stat.S_ISREG(mode)
        if checksum != expected:
            raise SafetyError('Published bytes differ from the checkpoint')
        verified.append(checksum)
        if len(verified) == 1 or change == 'repeated-timestamp':
            before = target.stat()
            os.utime(target, ns=(before.st_atime_ns, before.st_mtime_ns + 2 * 10**9))

    monkeypatch.setattr(ops, 'fingerprint', fingerprint)
    if change == 'timestamp':
        engine.record(operation, source, target, 'copy', verify_entry=check_content)
        assert len(verified) == 2 and len(operation['records']) == 1
        assert operation['records'][0]['snapshot'] == real_fingerprint(target)
    else:
        with pytest.raises(SafetyError):
            engine.record(operation, source, target, 'copy', verify_entry=check_content)
        assert not operation['records']
    assert len(calls) == 2


def test_replacement_undo_restores_exact_old_inode(fixture):
    engine, left, right = fixture
    source = write(left / 'a', 'new')
    target = write(right / 'a', 'old')
    inode = target.stat().st_ino
    engine.transfer([source], right, conflict='replace')
    assert target.read_text() == 'new'
    engine.undo()
    assert target.read_text() == 'old'
    assert target.stat().st_ino == inode


def test_keep_both(fixture):
    engine, left, right = fixture
    source = write(left / 'a.txt', 'new')
    write(right / 'a.txt', 'old')
    engine.transfer([source], right)
    assert (right / 'a.txt').read_text() == 'old'
    assert (right / 'a (2).txt').read_text() == 'new'

@pytest.mark.skipif(os.name != 'nt', reason='Windows NTFS replacement recovery')
def test_cloud_download_replacement_undo_requires_original_provider_id_and_recovers_final_rename(fixture, monkeypatch):
    from contextlib import contextmanager
    from opencommander import cloud_trash, provider_mounts, resumable_copy, windows_native

    engine, left, right = fixture
    source = left / 'file.txt'
    cloud_backup = left / '.OpenCommanderMove-qa' / source.name
    cloud_backup.parent.mkdir()
    write(cloud_backup, 'downloaded bytes')
    target = write(right / source.name, 'downloaded bytes')
    backup = write(right / 'old.txt', 'old local bytes')
    operation = engine.begin('move')
    engine.record(operation, source, target, 'copy', backup)
    original_id = 'original-provider-file'
    object_ids = {cloud_backup: original_id}
    receipt = dict(identity='account', version=[original_id, False], checksum='fixture')
    record, = operation['records']
    record.update(kind='move', source_backup=str(cloud_backup),
                  provider_local_replace={'profile': {'id': 'test-cloud'}, 'receipt': receipt})
    engine.finish(operation)

    def observe(main, path, cancel, *, identity):
        assert identity == receipt['identity']
        return dict(receipt, version=[object_ids[path], False]) if path in object_ids else None

    rename = ops.rename_new
    def rename_then_interrupt(old_path, new_path):
        rename(old_path, new_path)
        if old_path == cloud_backup:
            object_ids[new_path] = object_ids.pop(old_path)
            raise InterruptedError('after provider rename')

    snapshot = ops.safe_snapshot

    def without_readable_cloud_mount(path, *args, **kwargs):
        if path in (cloud_backup, source):
            return None
        return snapshot(path, *args, **kwargs)

    monkeypatch.setattr(ops, 'safe_snapshot', without_readable_cloud_mount)
    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt', observe)
    monkeypatch.setattr(resumable_copy, 'mount_completed_provider_move', lambda *args: object())
    monkeypatch.setattr(provider_mounts, 'managed', lambda path: path == source)
    monkeypatch.setattr(ops, 'rename_new', rename_then_interrupt)

    # Resume cleanup after publication. The provider lists the recovery object
    # even though reading its bytes through the mount now fails.
    root = dict(source=str(source), target=str(target), source_backup=str(cloud_backup), status='cleanup')
    resumable_copy.finish_move(engine, {'roots': [root]}, 0, root, operation)
    assert object_ids[cloud_backup] == original_id
    assert target.read_text() == 'downloaded bytes'

    with pytest.raises(InterruptedError, match='after provider rename'):
        engine.undo(operation['id'])
    assert source.read_text() == 'downloaded bytes' and not target.exists()
    assert backup.read_text() == 'old local bytes'

    object_ids[source] = 'same-bytes-different-provider-id'
    engine = FileEngine(engine.state_dir)
    with pytest.raises(ops.UndoConflict, match='original cloud object changed'):
        engine.undo(operation['id'])
    assert not target.exists() and backup.read_text() == 'old local bytes'
    object_ids[source] = original_id

    locked_undo_backup = windows_native.locked_undo_backup
    @contextmanager
    def interrupt_after_final_local_rename(path, check):
        with locked_undo_backup(path, check) as (proof, restore):
            def interrupt(new_path):
                restore(new_path)
                raise InterruptedError('after local rename')
            yield proof, interrupt

    monkeypatch.setattr(windows_native, 'locked_undo_backup', interrupt_after_final_local_rename)
    with pytest.raises(InterruptedError, match='after local rename'):
        engine.undo(operation['id'])
    assert target.read_text() == 'old local bytes' and not backup.exists()

    engine = FileEngine(engine.state_dir)
    engine.undo(operation['id'])
    assert not engine.history
    assert source.read_text() == 'downloaded bytes' and object_ids[source] == original_id
    assert target.read_text() == 'old local bytes'



def test_undo_retains_cloud_copy_in_history_once_without_blocking_older_undo(fixture, monkeypatch):
    engine, left, right = fixture
    older = engine.begin('copy')
    engine.record(older, left / 'previous', write(right / 'previous'), 'copy')
    engine.finish(older)

    move = engine.begin('move')
    source, target = left / 'file', right / 'file'
    recovery = right / '.OpenCommanderUndo-test' / 'file'
    routes = [dict(source=str(source), destination=str(target), kind='move')]
    move['provider_move_profiles'] = [{'kind': 'dropbox'}, {'kind': 'drive'}]
    move['undo_history_records'] = routes
    move['records'] = [dict(routes[0], provider_move_receipt={'backup': {}}, reverted=True, recovery=str(recovery))]
    engine.finish(move)

    # Start with a persisted checkpoint after the provider renames, before the history commit.
    reopened = FileEngine(engine.state_dir)
    monkeypatch.setattr(reopened, '_undo_records', lambda operation: None)
    save = reopened._save

    def save_failed():
        raise OSError('history write failed')

    monkeypatch.setattr(reopened, '_save', save_failed)
    with pytest.raises(OSError, match='history write failed'):
        reopened.undo(move['id'])
    assert len(reopened.history) == 2
    assert not reopened.history[-1].get('undone')
    assert reopened.history[-1]['records'][0]['recovery'] == str(recovery)

    monkeypatch.setattr(reopened, '_save', save)
    reopened.undo(move['id'])
    result = FileEngine(engine.state_dir)
    _, completed, retained = result.history
    assert completed['undone'] and completed['records'] == routes
    assert retained['label'] == 'copy' and retained['retained_copy']
    assert retained['records'] == [dict(source=str(source), destination=str(recovery), kind='copy')]
    assert result.latest_undoable()['id'] == older['id']

    result.undo(move['id'])
    result.undo(retained['id'])
    assert FileEngine(engine.state_dir).history == result.history


@pytest.mark.parametrize('before_final_save', [True, False])
def test_regular_cloud_move_keeps_recovered_copy_after_consuming_undo_record(fixture, monkeypatch, before_final_save):
    from opencommander import cloud_trash, provider_mounts, resumable_copy

    engine, left, right = fixture
    source = left / 'file'
    source_backup = left / '.OpenCommanderMove-test' / source.name
    source_backup.parent.mkdir()
    write(source_backup, 'new bytes')
    target = write(right / source.name, 'new bytes')
    backup = write(right / 'previous', 'old bytes')
    receipt = {'identity': 'test-target-account'}
    monkeypatch.setattr(provider_mounts, 'managed', lambda path: path == source)
    monkeypatch.setattr(cloud_trash, '_drive_history_main', lambda engine: object())

    def previous_version(main, path, cancel, *, identity):
        return receipt if path.read_text() == 'old bytes' and identity == receipt['identity'] else None

    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt', previous_version)
    move = engine.begin('move')
    engine.record(move, source, target, 'move', backup)
    move['records'][0].update(
        source_backup=str(source_backup), provider_move_receipt={'backup': receipt},
        preserved_source_snapshot=ops.safe_snapshot(source_backup, ignore_inode=True),
    )
    resumable_copy.remember_cloud_history_routes(move)
    engine.finish(move)
    save = engine._save

    def fail_final_write():
        if move.get('undone') or (before_final_save and not move['records']):
            raise OSError('history write failed')
        save()

    monkeypatch.setattr(engine, '_save', fail_final_write)
    with pytest.raises(OSError, match='history write failed'):
        engine.undo(move['id'])
    assert source.read_text() == 'new bytes' and target.read_text() == 'old bytes'
    reopened = FileEngine(engine.state_dir)
    completed, = reopened.history
    if before_final_save:
        assert len(completed['records']) == 1 and completed['records'][0]['reverted']
        assert 'undo_retained_copies' not in completed
    else:
        assert not completed['records'] and len(completed['undo_retained_copies']) == 1
    reopened.undo(move['id'])
    archived, retained = FileEngine(engine.state_dir).history
    assert archived['undone'] and retained['retained_copy']
    restored, = retained['records']
    assert Path(restored['destination']).read_text() == 'new bytes'
    assert 'undo_retained_copies' not in archived


def test_move_and_undo(fixture):
    engine, left, right = fixture
    source = write(left / 'a')
    engine.transfer([source], right, move=True)
    assert not source.exists()
    engine.undo()
    assert source.read_text() == 'fixture content'
    assert not (right / 'a').exists()


def test_move_undo_conflict_retains_both(fixture):
    engine, left, right = fixture
    source = write(left / 'a')
    engine.transfer([source], right, move=True)
    write(source, 'new file')
    with pytest.raises(SafetyError, match='original path is occupied'):
        engine.undo()
    assert source.read_text() == 'new file'
    assert (right / 'a').read_text() == 'fixture content'
    recovered = FileEngine(engine.state_dir)
    assert recovered.history[-1]['undo_error'] == {'code': 'source_occupied', 'path': str(source)}
    occupant = left / 'occupant'
    source.rename(occupant)
    recovered.undo()
    assert source.read_text() == 'fixture content'
    assert occupant.read_text() == 'new file' and not recovered.history


def test_same_size_edit_even_with_original_mtime_stops_undo(fixture):
    engine, left, right = fixture
    source = write(left / 'a', 'one')
    engine.transfer([source], right)
    target = right / 'a'
    original = target.stat()
    write(target, 'two')
    os.utime(target, ns=(original.st_atime_ns, original.st_mtime_ns))
    with pytest.raises(SafetyError, match='file changed'):
        engine.undo()
    assert target.read_text() == 'two'
    recovered = FileEngine(engine.state_dir)
    assert recovered.history[-1]['undo_error'] == {'code': 'destination_changed', 'path': str(target)}
    write(target, 'one')
    os.utime(target, ns=(original.st_atime_ns, original.st_mtime_ns))
    recovered.undo()
    assert source.read_text() == 'one' and not target.exists() and not recovered.history


@pytest.mark.parametrize('change', ['inode', 'content', 'metadata', 'mount'])
def test_provider_undo_after_directory_cache_refresh(fixture, monkeypatch, change):
    from opencommander import provider_mounts
    engine, left, right = fixture
    monkeypatch.setattr(provider_mounts, '_roots', {right})
    source = write(left / 'existing.txt', 'one')
    engine.transfer([source], right)
    target = right / source.name
    original = target.stat()
    io_target = native_path(target)
    real_lstat = Path.lstat
    def refreshed_inode(path, *args, **kwargs):
        info = real_lstat(path, *args, **kwargs)
        if path == io_target:
            values = {name: getattr(info, name) for name in dir(info) if name.startswith('st_')}
            values['st_ino'] += 1000
            return SimpleNamespace(**values)
        return info
    monkeypatch.setattr(Path, 'lstat', refreshed_inode)
    if change == 'content':
        target.write_text('two')
        os.utime(target, ns=(original.st_atime_ns, original.st_mtime_ns))
    elif change == 'metadata':
        os.utime(target, ns=(original.st_atime_ns, original.st_mtime_ns + 10**9))
    elif change == 'mount':
        provider_mounts._roots.clear()
    restarted = FileEngine(engine.state_dir)
    if change == 'inode':
        restarted.undo()
        assert not target.exists()
        assert source.read_text() == 'one'
        assert any(p.read_text() == 'one' for p in right.glob('.OpenCommanderUndo-*/*'))
    else:
        with pytest.raises(SafetyError):
            restarted.undo()
        assert target.read_text() == ('two' if change == 'content' else 'one')


def test_legacy_provider_snapshot_keeps_original_identity_guard(fixture, monkeypatch):
    from opencommander import provider_mounts
    engine, left, right = fixture
    monkeypatch.setattr(provider_mounts, '_roots', {right})
    source = write(left / 'legacy.txt')
    engine.transfer([source], right)
    target = right / source.name
    record = engine.history[-1]['records'][0]
    record.pop('snapshot_version')
    record['snapshot'] = ops.fingerprint(target)
    engine.save()
    io_target = native_path(target)
    real_lstat = Path.lstat
    def refreshed_inode(path, *args, **kwargs):
        info = real_lstat(path, *args, **kwargs)
        if path == io_target:
            values = {name: getattr(info, name) for name in dir(info) if name.startswith('st_')}
            values['st_ino'] += 1000
            return SimpleNamespace(**values)
        return info
    monkeypatch.setattr(Path, 'lstat', refreshed_inode)
    with pytest.raises(SafetyError):
        FileEngine(engine.state_dir).undo()
    assert target.read_bytes() == source.read_bytes()


def test_new_folder_child_stops_undo(fixture):
    engine, left, right = fixture
    engine.mkdir(right, 'new')
    write(right / 'new' / 'later.txt')
    with pytest.raises(SafetyError):
        engine.undo()
    assert (right / 'new' / 'later.txt').exists()


def test_undo_retry_after_partially_completed_batch(fixture):
    engine, left, right = fixture
    a, b = write(left / 'a'), write(left / 'b')
    engine.transfer([a, b], right)
    target = right / 'a'
    snapshot = target.stat()
    write(target, 'edited')
    with pytest.raises(SafetyError):
        engine.undo()
    assert not (right / 'b').exists()
    assert len(engine.history[-1]['records']) == 1
    write(target, 'fixture content')
    os.utime(target, ns=(snapshot.st_atime_ns, snapshot.st_mtime_ns))
    FileEngine(engine.state_dir).undo()
    assert not target.exists()


@pytest.mark.skipif(os.name != 'nt', reason='Windows atomic SMB trash undo')
@pytest.mark.parametrize('interruption', ['occupied', 'restored_changed', 'clean_restart', 'recovery_changed', 'wrong_share', 'legacy_acknowledged'])
def test_windows_smb_trash_undo_checks_all_records_before_writing(fixture, monkeypatch, interruption):
    engine, source, _ = fixture
    a = write(source / 'a.txt', 'restore me')
    b = source / 'b'
    b.mkdir()
    (b / 'empty').mkdir()
    payload = write(b / 'Grüße.txt', 'original data')
    monkeypatch.setattr(ops, 'windows_smb_share', lambda _: 'isolated-test-share', raising=False)
    operation = engine.trash([a, b])
    identifier = operation['id']
    records = {Path(record['source']).name: record for record in operation['records']}
    saved_a = Path(records[a.name]['destination'])
    saved_b = Path(records[b.name]['destination'])
    if interruption == 'occupied':
        write(a, 'independent blocker')
        with pytest.raises(ops.UndoConflict, match='original path is occupied'):
            engine.undo(identifier)
        assert a.read_text() == 'independent blocker'
        assert not b.exists() and saved_a.exists() and saved_b.exists()
        a.unlink()
    elif interruption == 'recovery_changed':
        recovery_file = saved_b / payload.name
        original_times = recovery_file.stat()
        write(recovery_file, 'different dat')
        os.utime(recovery_file, ns=(original_times.st_atime_ns, original_times.st_mtime_ns))
        with pytest.raises(ops.UndoConflict, match='changed or cannot be verified'):
            engine.undo(identifier)
        assert not a.exists() and not b.exists()
        assert saved_a.exists() and saved_b.exists()
        write(recovery_file, 'original data')
        os.utime(recovery_file, ns=(original_times.st_atime_ns, original_times.st_mtime_ns))
    elif interruption == 'legacy_acknowledged':
        ops.rename_new(saved_b, b)
        records[b.name]['reverted'] = True
        engine.save()
    else:
        rename = ops.rename_new

        def interruption_after_rename(old, new):
            rename(old, new)
            raise RuntimeError('lost the acknowledgement after rename')
        with monkeypatch.context() as patch:
            patch.setattr(ops, 'rename_new', interruption_after_rename)
            with pytest.raises(RuntimeError, match='lost the acknowledgement'):
                engine.undo(identifier)
        assert b.exists() and not saved_b.exists()
        assert not a.exists() and saved_a.exists()
        if interruption == 'wrong_share':
            with monkeypatch.context() as patch:
                patch.setattr(ops, 'windows_smb_share', lambda _: 'different-test-share')
                with pytest.raises(ops.UndoConflict, match='original SMB share'):
                    FileEngine(engine.state_dir).undo(identifier)
            assert not a.exists() and saved_a.exists()
        if interruption == 'restored_changed':
            original_times = payload.stat()
            write(payload, 'different dat')
            os.utime(payload, ns=(original_times.st_atime_ns, original_times.st_mtime_ns))
            with pytest.raises(ops.UndoConflict, match='changed or cannot be verified'):
                FileEngine(engine.state_dir).undo(identifier)
            assert not a.exists() and saved_a.exists()
            write(payload, 'original data')
            os.utime(payload, ns=(original_times.st_atime_ns, original_times.st_mtime_ns))
    reopened = FileEngine(engine.state_dir)
    reopened.undo(identifier)
    assert not reopened.history
    assert a.read_text() == 'restore me' and payload.read_text() == 'original data'
    assert (b / 'empty').is_dir()


def test_copy_failure_never_displaces_target(fixture, monkeypatch):
    engine, left, right = fixture
    source = write(left / 'a', 'new')
    target = write(right / 'a', 'old')
    def fail(source, target):
        write(target, 'partial')
        raise OSError('injected disk full')
    monkeypatch.setattr(engine, 'copy_file', fail)
    with pytest.raises(OSError):
        engine.transfer([source], right, conflict='replace')
    assert target.read_text() == 'old'
    assert source.read_text() == 'new'
    assert not engine.history


def test_cross_volume_partial_source_delete_retains_complete_target(fixture, monkeypatch):
    engine, left, right = fixture
    source = left / 'folder'
    source.mkdir()
    write(source / 'a', 'one')
    write(source / 'b', 'two')
    real_rename = ops.rename_new
    def rename(from_path, target):
        if from_path == source:
            raise OSError(errno.EXDEV, 'injected cross-volume rename')
        real_rename(from_path, target)
    def partial_delete(path):
        (path / 'a').unlink()
        raise OSError('injected permission error')
    monkeypatch.setattr(ops, 'rename_new', rename)
    monkeypatch.setattr(ops, 'remove_tree', partial_delete)
    with pytest.raises(CleanupError):
        engine.transfer([source], right, move=True)
    assert (right / 'folder' / 'a').read_text() == 'one'
    assert (right / 'folder' / 'b').read_text() == 'two'
    assert (source / 'b').exists()


def test_atomic_publication_preserves_racing_writer(fixture, monkeypatch):
    engine, left, right = fixture
    source = write(left / 'a', 'source')
    real_copy = engine.copy_file
    def copy(source, target):
        real_copy(source, target)
        write(right / 'a', 'racing writer')
    monkeypatch.setattr(engine, 'copy_file', copy)
    with pytest.raises(FileExistsError):
        engine.transfer([source], right)
    assert (right / 'a').read_text() == 'racing writer'
    assert source.read_text() == 'source'


def test_symlinks_are_preserved_not_traversed(fixture):
    engine, left, right = fixture
    outside = write(left.parent / 'outside', 'private')
    link = left / 'link'
    link.symlink_to(outside)
    engine.transfer([link], right)
    assert (right / 'link').is_symlink()
    engine.undo()
    assert outside.read_text() == 'private'


def test_dangling_symlink_is_a_conflict(fixture):
    engine, left, right = fixture
    source = write(left / 'a')
    (right / 'a').symlink_to(right / 'missing')
    with pytest.raises(FileExistsError):
        ops.rename_new(source, right / 'a')
    assert source.exists()
    assert (right / 'a').is_symlink()


def test_nested_target_and_selected_descendants(fixture):
    engine, left, right = fixture
    folder = left / 'folder'
    folder.mkdir()
    child = write(folder / 'a')
    with pytest.raises(SafetyError):
        engine.transfer([folder], folder)
    engine.transfer([folder, child], right)
    assert len(engine.history[-1]['records']) == 1


@pytest.mark.parametrize('empty', [True, False])
def test_empty_or_invalid_zip_never_creates_target_staging(fixture, monkeypatch, empty):
    engine, source, destination = fixture
    archive = source / 'test.zip'
    if empty:
        with zipfile.ZipFile(archive, 'w'):
            pass
        error = SafetyError
        message = 'Archive contains no entries'
    else:
        archive.write_bytes(b'not a ZIP archive')
        error = zipfile.BadZipFile
        message = 'File is not a zip file'

    def unexpected_staging(*args, **kwargs):
        pytest.fail('Invalid or empty ZIP must not change the target directory')

    monkeypatch.setattr(ops, 'make_private_directory', unexpected_staging)
    with pytest.raises(error, match=message):
        engine.extract_zip(archive, destination)
    assert not list(destination.iterdir())
    assert not engine.history


def test_extract_can_replace_its_source_archive_after_reading(fixture):
    engine, _, destination = fixture
    archive = destination / 'self.zip'
    with zipfile.ZipFile(archive, 'w') as package:
        package.writestr(archive.name, b'extracted content')
    original = archive.read_bytes()

    engine.extract_zip(archive, destination, conflict='replace')
    assert archive.read_bytes() == b'extracted content'
    FileEngine(engine.state_dir).undo()
    assert archive.read_bytes() == original


def test_rename_new_folder_and_recoverable_remove(fixture):
    engine, left, right = fixture
    engine.mkdir(left, 'new')
    engine.rename(left / 'new', 'renamed')
    engine.trash([left / 'renamed'])
    assert not (left / 'renamed').exists()
    engine.undo()
    engine.undo()
    engine.undo()
    assert not (left / 'new').exists()


def test_zip_roundtrip_and_undo(fixture):
    engine, left, right = fixture
    folder = left / '資料'
    folder.mkdir()
    write(folder / 'Grüße.txt', 'hello')
    (folder / 'empty').mkdir()
    archive = left / 'test.zip'
    engine.make_zip([folder], archive)
    assert archive_listing(archive)[0].name == '資料'
    engine.extract_zip(archive, right)
    assert (right / '資料' / 'Grüße.txt').read_text() == 'hello'
    assert (right / '資料' / 'empty').is_dir()
    engine.undo()
    assert not (right / '資料').exists()


@pytest.mark.parametrize('name', ['../escape', '/absolute', 'a/../../escape', 'a\\b', 'embed\0ded'])
def test_zip_slip_is_rejected(fixture, name):
    engine, left, right = fixture
    archive = left / 'unsafe.zip'
    member = zipfile.ZipInfo('placeholder')
    # Preserve raw spelling. ZipInfo normalizes backslashes in its constructor on Windows.
    member.filename = name
    with zipfile.ZipFile(archive, 'w') as out:
        out.writestr(member, 'unsafe')
    with zipfile.ZipFile(archive) as source:
        assert source.infolist()[0].orig_filename == name
    with pytest.raises(SafetyError):
        engine.extract_zip(archive, right)
    assert list(right.iterdir()) == []


def test_zip_symlink_rejected(fixture):
    engine, left, right = fixture
    archive = left / 'link.zip'
    with zipfile.ZipFile(archive, 'w') as out:
        info = zipfile.ZipInfo('link')
        info.external_attr = (stat.S_IFLNK | 0o777) << 16
        out.writestr(info, '/etc')
    with pytest.raises(SafetyError):
        engine.extract_zip(archive, right)


def test_cancel_leaves_no_partial_copy(fixture):
    engine, left, right = fixture
    source = write(left / 'a')
    engine.cancel.set()
    with pytest.raises(Cancelled):
        engine.transfer([source], right)
    assert source.exists()
    assert list(right.iterdir()) == []


def test_unreadable_history_is_retained(fixture):
    engine, left, right = fixture
    engine.history_file.write_text('broken history')
    reopened = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError):
        reopened.transfer([write(left / 'a')], right)
    assert engine.history_file.read_text() == 'broken history'


def test_hidden_files_filter_and_missing_directory(fixture):
    _, left, right = fixture
    write(left / '.hidden')
    write(left / 'visible')
    assert [entry.name for entry in listing(left)] == ['visible']
    assert len(listing(left, hidden=True)) == 2
    with pytest.raises(FileNotFoundError):
        listing(right / 'missing')


def test_active_recovery_profile_cannot_be_removed(fixture):
    engine, left, right = fixture
    with pytest.raises(SafetyError):
        engine.trash([engine.state_dir])
    with pytest.raises(SafetyError):
        engine.rename(engine.state_dir, 'moved-state')
    assert engine.state_dir.is_dir()


def test_transfer_reports_nested_file_and_byte_totals(tmp_path):
    from opencommander.operations import FileEngine
    source = tmp_path / 'source'; source.mkdir()
    (source / 'empty').write_bytes(b'')
    child = source / 'sub'; child.mkdir()
    (child / 'data').write_bytes(b'hello')
    (child / 'link').symlink_to('data')
    target = tmp_path / 'target'; target.mkdir()
    engine = FileEngine(tmp_path / 'state')
    reports = []
    engine.metrics_report = reports.append
    engine.transfer([source], target)
    assert reports[0]['phase'] == 'planning'
    assert reports[-1]['phase'] == 'complete'
    assert reports[-1]['files_total'] == reports[-1]['files_done'] == 3
    assert reports[-1]['bytes_total'] == reports[-1]['bytes_done'] == 5
    assert any(row['phase'] == 'verifying' for row in reports)


def test_fast_move_reports_files_without_copying(tmp_path):
    from opencommander.operations import FileEngine
    source = tmp_path / 'source'; source.write_bytes(b'hello')
    target = tmp_path / 'target'; target.mkdir()
    engine = FileEngine(tmp_path / 'state')
    reports = []
    engine.metrics_report = reports.append
    engine.transfer([source], target, move=True)
    assert reports[-1]['files_done'] == reports[-1]['files_total'] == 1
    assert reports[-1]['bytes_done'] == reports[-1]['bytes_total'] == 5
    assert not source.exists()


def file_descriptor_path(fd):
    if os.name == 'nt':
        import msvcrt
        import win32file
        return Path(win32file.GetFinalPathNameByHandle(msvcrt.get_osfhandle(fd), 0))
    return Path(os.readlink(f'/proc/self/fd/{fd}'))


def configure_sync_fixture_provider(monkeypatch, directory, provider):
    from opencommander import provider_mounts
    if os.name == 'nt':
        from opencommander import windows_native
        # Use a real NTFS file handle, with the destination classified as a
        # provider so the injected error exercises Windows' fallback policy.
        original = windows_native.lexical_remote_location
        root = native_path(directory)
        monkeypatch.setattr(windows_native, 'lexical_remote_location',
                            lambda path: (provider and native_path(path).is_relative_to(root)) or original(path))
    else:
        monkeypatch.setattr(provider_mounts, '_roots', {directory} if provider else set())
        monkeypatch.setattr(provider_mounts, 'provider_mount', lambda _: None)


def test_provider_unsupported_fsync_and_mode_keep_bytes_timestamps_and_undo(fixture, monkeypatch):
    engine, left, right = fixture
    configure_sync_fixture_provider(monkeypatch, right, True)
    folder = left / '01_Anreise'
    folder.mkdir()
    source = write(folder / '20241104_164044.jpg', 'exact fixture bytes')
    os.utime(source, ns=(1700000000000000000, 1700000000000000000))
    real_sync, real_chmod = os.fsync, os.chmod
    root = native_path(right)

    def unsupported(path, message):
        if os.name == 'nt':
            return OSError(0, message, str(path), 50)  # ERROR_NOT_SUPPORTED
        return OSError(errno.EOPNOTSUPP, message, str(path))

    def fsync(fd):
        path = file_descriptor_path(fd)
        if root in path.parents:
            raise unsupported(path, 'fixture unsupported fsync')
        return real_sync(fd)

    def chmod(path, mode, **kwargs):
        if native_path(path).is_relative_to(root):
            raise unsupported(path, 'fixture unsupported chmod')
        return real_chmod(path, mode, **kwargs)

    monkeypatch.setattr(os, 'fsync', fsync)
    if os.name == 'nt':
        from opencommander import windows_native
        real_set_attributes = windows_native.set_copy_attributes

        def set_attributes(path, attributes):
            if native_path(path).is_relative_to(root):
                raise unsupported(path, 'fixture unsupported Windows file attributes')
            return real_set_attributes(path, attributes)

        monkeypatch.setattr(windows_native, 'set_copy_attributes', set_attributes)
    else:
        monkeypatch.setattr(os, 'chmod', chmod)
    operation = engine.transfer([folder], right)
    target = right / folder.name / source.name
    assert target.read_bytes() == source.read_bytes()
    assert target.stat().st_mtime_ns == source.stat().st_mtime_ns
    assert len(operation['warnings']) == 2
    assert not list(right.glob('.OpenCommanderTransfer-*'))
    assert FileEngine(engine.state_dir).history[-1]['warnings'] == operation['warnings']
    engine.undo()
    assert not (right / folder.name).exists()
    assert source.exists()


@pytest.mark.parametrize('number,provider', [(errno.EIO, True), (errno.ENOSPC, True),
                                             (errno.EACCES, True), (errno.EOPNOTSUPP, False)])
def test_real_sync_errors_and_local_unsupported_sync_fail_safely(fixture, monkeypatch, number, provider):
    engine, left, right = fixture
    configure_sync_fixture_provider(monkeypatch, right, provider)
    source = write(left / 'original.jpg')
    original = os.fsync
    root = native_path(right)

    def fsync(fd):
        path = file_descriptor_path(fd)
        if root in path.parents:
            raise OSError(number, 'fixture failure', str(path))
        return original(fd)

    monkeypatch.setattr(os, 'fsync', fsync)
    with pytest.raises(OSError) as error:
        engine.transfer([source], right)
    assert error.value.errno == number
    assert source.read_text() == 'fixture content'
    assert not (right / source.name).exists()
    assert not list(right.glob('.OpenCommanderTransfer-*'))
    assert not engine.history


def test_missing_nofollow_metadata_api_does_not_fail_after_writing(fixture, monkeypatch):
    engine, left, right = fixture
    source = write(left / 'file.webp', 'complete image fixture')
    os.utime(source, ns=(1700000000000000000, 1700000000000000000))

    def unavailable(*args, **kwargs):
        raise NotImplementedError('no-follow file attributes unavailable on this platform')

    if os.name == 'nt':
        from opencommander import windows_native
        monkeypatch.setattr(windows_native, 'set_copy_attributes', unavailable)
    else:
        real_chmod = os.chmod

        def chmod(path, mode, **kwargs):
            if kwargs.get('follow_symlinks') is False:
                unavailable()
            return real_chmod(path, mode, **kwargs)

        monkeypatch.setattr(ops.shutil, 'copystat', unavailable)
        monkeypatch.setattr(os, 'chmod', chmod)
    operation = engine.transfer([source], right)
    target = right / source.name
    assert target.read_bytes() == source.read_bytes()
    assert target.stat().st_mtime_ns == source.stat().st_mtime_ns
    assert operation['warnings']
    assert len(operation['records']) == 1
    engine.undo()
    assert source.exists() and not target.exists()


def test_undo_cancel_during_verification_retains_both_files(fixture, monkeypatch):
    engine, left, right = fixture
    source = left / 'large.bin'
    source.write_bytes(b'x' * 3 * 1024**2)
    operation = engine.transfer([source], right)
    check = engine.check_cancel
    checks = 0
    def cancel_inside_hash():
        nonlocal checks
        checks += 1
        if checks == 3:
            engine.cancel.set()
        check()
    monkeypatch.setattr(engine, 'check_cancel', cancel_inside_hash)
    with pytest.raises(Cancelled):
        engine.undo(operation['id'])
    assert (right / source.name).read_bytes() == source.read_bytes()
    assert not operation['records'][0]['reverted']
    engine.cancel.clear()
    monkeypatch.setattr(engine, 'check_cancel', check)
    engine.undo(operation['id'])
    assert not (right / source.name).exists()


def test_local_listing_stops_when_cancelled(tmp_path, monkeypatch):
    from opencommander import filesystem

    class CancelDuringListing:
        checks = 0

        def is_set(self):
            self.checks += 1
            return self.checks >= 6

    for number in range(16):
        (tmp_path / str(number)).touch()
    cancel = CancelDuringListing()
    monkeypatch.setattr(filesystem, 'remote_location', lambda _: False)
    assert filesystem.listing(tmp_path, cancel=cancel) == []
    assert cancel.checks == 6
