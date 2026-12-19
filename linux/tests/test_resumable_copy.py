import errno
from pathlib import Path
import os
import stat

import pytest

from opencommander.operations import FileEngine, Cancelled, SafetyError
from opencommander.resumable_copy import discard
from opencommander.transfer_store import guards_for


@pytest.fixture
def fixture(tmp_path):
    source, target = tmp_path / 'source', tmp_path / 'target'
    source.mkdir()
    target.mkdir()
    return FileEngine(tmp_path / 'state'), source, target


def run(engine, job):
    return engine.transfer(job['sources'], job['directory'], False, job['conflict'], job['id'])


@pytest.mark.skipif(os.name != 'nt', reason='Windows SMB publication verification')
@pytest.mark.parametrize('failure', ['transient-miss', 'cache-expiry', 'persistent-miss', 'missing-child',
                                     'changed-entry', 'changed-share'])
def test_copy_receipt_retries_only_a_missing_published_smb_root(fixture, monkeypatch, failure):
    import hashlib

    from opencommander import operations
    from opencommander.platform_support import native_path

    engine, source, target = fixture
    original = source / 'file'
    published = target / original.name
    contents = b'Published SMB payload'
    original.write_bytes(contents)
    published.write_bytes(contents)
    expected = hashlib.sha256(contents).hexdigest()
    receipt = engine.begin('copy')
    fingerprint = operations.fingerprint
    attempts = []
    checked_shares = []

    def check_shares():
        checked_shares.append(True)
        if failure == 'changed-share':
            raise SafetyError('Share replaced')

    def verify_entry(_path, mode, digest):
        assert stat.S_ISREG(mode) and digest == expected

    def temporarily_missing(path, *args, **kwargs):
        attempts.append(path)
        if (len(attempts) == 1 or failure == 'persistent-miss'
                or (failure == 'cache-expiry' and len(attempts) <= 12)):
            if failure == 'changed-entry':
                fingerprint(path, *args, **kwargs)
                path.rename(path.with_suffix('.displaced'))
                path.write_bytes(contents)
            missing = path / 'child' if failure == 'missing-child' else path
            raise FileNotFoundError(2, 'missing final name', str(native_path(missing)))
        return fingerprint(path, *args, **kwargs)

    monkeypatch.setattr(operations, 'fingerprint', temporarily_missing)
    monkeypatch.setattr(operations.time, 'sleep', lambda _delay: None)
    options = dict(verify_entry=verify_entry, smb_publication_guard=check_shares, cancellable=True)
    if failure in ('transient-miss', 'cache-expiry'):
        engine.record(receipt, original, published, 'copy', **options)
        assert len(receipt['records']) == 1 and receipt['records'][0]['snapshot']
        misses = 12 if failure == 'cache-expiry' else 1
        assert len(attempts) == misses + 1 and len(checked_shares) == misses
    else:
        expected_exception = FileNotFoundError if failure in ('persistent-miss', 'missing-child') else SafetyError
        with pytest.raises(expected_exception):
            engine.record(receipt, original, published, 'copy', **options)
        assert not receipt['records']
        if failure == 'missing-child':
            assert len(attempts) == 1 and not checked_shares
        elif failure == 'changed-share':
            assert len(attempts) == 1
        elif failure == 'persistent-miss':
            assert len(attempts) == len(checked_shares) + 1
    assert published.read_bytes() == contents == original.read_bytes()


@pytest.mark.skipif(os.name != 'nt', reason='Windows mapped SMB destinations')
@pytest.mark.parametrize('connection', ['missing', 'original', 'different'])
def test_interrupted_smb_copy_only_pauses_for_the_missing_original_mapping(monkeypatch, connection):
    from opencommander import resumable_copy

    directory = r'Y:\Testordner'
    original = dict(root='Y:\\', filesystem='smb', device='original-share')
    observed = {'missing': None, 'original': original, 'different': dict(original, device='other-share')}
    monkeypatch.setattr(resumable_copy, 'mount_identity', lambda path: observed[connection])
    job = dict(directory=directory, guards=[dict(path=directory, mount=original)], status='running')

    paused = resumable_copy.pause_for_missing_smb_destination(job, OSError(9, 'Bad file descriptor'))
    assert paused is (connection == 'missing')
    if paused:
        assert job['status'] == 'paused' and job['manual_pause'] and job['waiting_for_smb_destination']
        assert 'Reconnect the original SMB share' in job['error']
    else:
        assert job['status'] == 'running' and 'waiting_for_smb_destination' not in job


@pytest.mark.skipif(os.name != 'nt', reason='Windows mapped SMB destinations')
def test_cancel_waiting_smb_replacement_keeps_cleanup_pending_until_reconnect(fixture, monkeypatch):
    from opencommander import resumable_copy

    engine, source, target = fixture
    file = source / 'replace.bin'
    file.write_bytes(b'new bytes')
    original = target / file.name
    original.write_bytes(b'original bytes')
    job = engine.transfers.create([file], target, 'replace', guards_for([file, target]))
    recorded = next(guard for guard in job['guards'] if guard['path'] == str(target))
    mount = {'root': 'Y:\\', 'filesystem': 'smb', 'device': 'original-share'}
    recorded['mount'] = mount
    stage = target / ('.OpenCommanderTransfer-' + job['id'])
    stage.mkdir()
    (stage / 'payload').write_bytes(file.read_bytes())
    job.update(roots=[dict(source=str(file), target=str(original), staging=str(stage), status='copying')],
               status='paused', manual_pause=True, waiting_for_smb_destination=True)
    engine.transfers.save(job)
    monkeypatch.setattr(resumable_copy, 'mount_identity', lambda _: None)

    with pytest.raises(SafetyError, match='Reconnect destination to discard partial copy'):
        discard(engine, job['id'])
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    assert saved['status'] == 'blocked' and saved['discard_pending'] == 'mount'
    assert not saved.get('waiting_for_smb_destination')
    assert (stage / 'payload').read_bytes() == b'new bytes'
    assert original.read_bytes() == b'original bytes'

    monkeypatch.setattr(resumable_copy, 'mount_identity', lambda _: mount)
    discard(reopened, job['id'])
    assert reopened.transfers.get(job['id']) is None
    assert not stage.exists()
    assert not reopened.history
    assert file.read_bytes() == b'new bytes' and original.read_bytes() == b'original bytes'


@pytest.mark.skipif(os.name != 'nt', reason='Native Windows WebDAV redirector errors')
@pytest.mark.parametrize('winerror', [53, 5])
def test_webdav_discard_records_cleanup_only_when_the_network_path_is_unavailable(fixture, monkeypatch, winerror):
    from opencommander import resumable_copy

    engine, source, target = fixture
    file = source / 'partial.bin'
    file.write_bytes(b'test source')
    unrelated = target / 'unrelated.txt'
    unrelated.write_bytes(b'test control')
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    stage = target / ('.OpenCommanderTransfer-' + job['id'])
    stage.mkdir()
    (stage / 'payload').write_bytes(b'partial')
    job.update(roots=[dict(source=str(file), target=str(target / file.name), staging=str(stage), status='copying')],
               status='blocked')
    engine.transfers.save(job)
    exists = resumable_copy.exists

    def test_stage(path):
        if path == stage:
            raise OSError(0, 'Synthetic Windows network check', str(path), winerror)
        return exists(path)

    with monkeypatch.context() as offline:
        offline.setattr(resumable_copy, 'native_webdav_stage', lambda path: path == target)
        offline.setattr(resumable_copy, 'exists', test_stage)
        expected = SafetyError if winerror == 53 else PermissionError
        with pytest.raises(expected):
            discard(engine, job['id'])
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    assert saved['status'] == 'blocked'
    assert saved.get('discard_pending') == ('mount' if winerror == 53 else None)
    assert (stage / 'payload').read_bytes() == b'partial'
    if winerror == 53:
        assert 'Reconnect destination to discard partial copy' in saved['error']
        discard(reopened, job['id'])
        assert reopened.transfers.get(job['id']) is None and not stage.exists()
        assert not (target / file.name).exists() and not reopened.history
    assert unrelated.read_bytes() == b'test control' and file.read_bytes() == b'test source'


@pytest.mark.skipif(os.name != 'nt', reason='Windows SMB file identities')
@pytest.mark.parametrize('change', ['unchanged', 'replacement-file', 'different-share'])
def test_waiting_smb_trash_is_restored_and_claimed_once(fixture, monkeypatch, change):
    from opencommander import transfer_store

    engine, left, _ = fixture
    path = left / 'Auswahl.txt'
    path.write_bytes(b'first')
    mount = dict(root='Y:\\', filesystem='smb', device='original-share')
    monkeypatch.setattr(transfer_store, 'mount_identity', lambda path: mount)
    request = engine.transfers.save_waiting_smb_trash([path])

    reopened = FileEngine(engine.state_dir)
    restored, = reopened.transfers.waiting_smb_trash()
    assert restored == request
    if change == 'replacement-file':
        old = path.stat()
        replacement = left / 'Ersatz.txt'
        replacement.write_bytes(b'other')
        os.utime(replacement, ns=(old.st_atime_ns, old.st_mtime_ns))
        replacement.replace(path)
        with pytest.raises(SafetyError, match='Selected SMB item changed'):
            reopened.transfers.claim_waiting_smb_trash(restored)
        assert path.read_bytes() == b'other'
    elif change == 'different-share':
        mount = dict(mount, device='different-share')
        with pytest.raises(SafetyError, match='Original SMB share unavailable'):
            reopened.transfers.claim_waiting_smb_trash(restored)
        assert path.read_bytes() == b'first'
    else:
        reopened.transfers.claim_waiting_smb_trash(restored)
        assert path.read_bytes() == b'first'
    assert not reopened.transfers.waiting_smb_trash()
    with pytest.raises(Cancelled):
        reopened.transfers.claim_waiting_smb_trash(restored)


@pytest.mark.parametrize('has_directories,expected_files', [(False, 0), (True, 1)])
def test_staged_download_counts_a_file_only_after_publication_if_it_is_the_single_selection(
        has_directories, expected_files):
    from types import SimpleNamespace
    from opencommander.resumable_copy import save_download_progress

    metrics = dict(bytes_total=32768, files_total=1, bytes_done=32768, files_done=1,
                   resume_bytes_total=0, resume_bytes_checked=0, resume_files_total=0,
                   resume_files_checked=0, has_directories=has_directories,
                   provider_directory=has_directories)
    results = []
    engine = SimpleNamespace(transfer_metrics=metrics, transfers=SimpleNamespace(save=results.append))
    job = {'windows_download_progress': {}}
    save_download_progress(engine, job)
    receipt = results[0]['windows_download_progress']
    assert receipt['bytes_done'] == 32768
    assert receipt['files_done'] == expected_files
    assert receipt['has_directories'] is has_directories


def test_smb_normalized_names_require_unambiguous_entries():
    from opencommander.resumable_copy import smb_matching_names

    composed = 'Grüße.bin'
    decomposed = 'Gru\u0308ße.bin'
    assert smb_matching_names([composed, 'Second'], [decomposed, 'Second']) == {
        composed: decomposed, 'Second': 'Second',
    }
    assert smb_matching_names([composed, decomposed], [composed, 'Second']) is None
    assert smb_matching_names([composed, 'Second'], [composed, decomposed]) is None
    assert smb_matching_names([composed], ['grüße.bin']) is None


def test_smb_undo_restores_nested_original_spellings_before_publishing(tmp_path):
    from opencommander.resumable_copy import restore_smb_spelling

    directory = tmp_path / 'Gru\u0308n'
    directory.mkdir()
    (directory / 'Gru\u0308ße.bin').write_bytes(b'original data')
    restore_smb_spelling(tmp_path, {'Gru\u0308n/Gru\u0308ße.bin': 'Grüße.bin', 'Gru\u0308n': 'Grün'}, lambda: None)
    assert {child.name for child in tmp_path.iterdir()} == {'Grün'}
    restored = tmp_path / 'Grün'
    assert {child.name for child in restored.iterdir()} == {'Grüße.bin'}
    assert (restored / 'Grüße.bin').read_bytes() == b'original data'


@pytest.mark.skipif(os.name != 'nt', reason='Windows WebClient staging behavior')
@pytest.mark.parametrize('real_payload', [False, True])
def test_completed_webdav_stage_cleanup_distinguishes_a_stale_listing(fixture, monkeypatch, real_payload):
    import ctypes
    from opencommander import resumable_copy

    _, _, target = fixture
    stage = target / '.OpenCommanderTransfer-fixture'
    stage.mkdir()
    payload = stage / 'payload'
    if real_payload:
        payload.write_bytes(b'recovery data')
    root = {'staging': str(stage)}
    job = {'directory': str(target)}
    rmdir = Path.rmdir
    iterdir = Path.iterdir
    monkeypatch.setattr(resumable_copy, 'native_webdav_stage', lambda path: True)

    def remove(path):
        if path.name == stage.name:
            raise ctypes.WinError(145)
        return rmdir(path)

    def contents(path):
        if path.name == stage.name:
            return iter((path / 'payload',))
        return iterdir(path)

    monkeypatch.setattr(Path, 'rmdir', remove)
    monkeypatch.setattr(Path, 'iterdir', contents)
    if real_payload:
        with pytest.raises(OSError) as caught:
            resumable_copy.cleanup_completed_stage(job, root)
        assert caught.value.winerror == 145
        assert payload.read_bytes() == b'recovery data'
    else:
        resumable_copy.cleanup_completed_stage(job, root)
        assert not list(target.iterdir())


@pytest.mark.skipif(os.name != 'nt', reason='Windows WebClient staging behavior')
def test_completed_webdav_cleanup_resumes_after_staging_rename(fixture, monkeypatch):
    from opencommander import resumable_copy

    _, _, target = fixture
    stage = target / '.OpenCommanderTransfer-fixture'
    renamed = stage.with_name(stage.name + '-cleanup')
    renamed.mkdir()
    monkeypatch.setattr(resumable_copy, 'native_webdav_stage', lambda path: True)

    resumable_copy.cleanup_completed_stage({'directory': str(target)}, {'staging': str(stage)})

    assert not list(target.iterdir())


@pytest.mark.skipif(os.name != 'nt', reason='Windows provider target verification')
def test_published_cloud_copy_waits_for_verifiable_undo_record(fixture, monkeypatch):
    from opencommander import provider_mounts, windows_mounts

    engine, source, target = fixture
    original = source / 'test.bin'
    original.write_bytes(b'completed cloud payload')
    published = target / original.name
    profile = {'id': 'oc_fixture', 'kind': 'drive', 'root': str(target)}
    job = engine.transfers.create([original], target, 'keep', guards_for([original, target]), [profile])
    monkeypatch.setattr(provider_mounts, 'managed', lambda path: path == published)
    monkeypatch.setattr(windows_mounts, 'webdav_mount', lambda path: None)
    monkeypatch.setattr(windows_mounts, 'ftp_mount_identity', lambda path: None)
    settle_attempts = []

    def settle(path):
        assert path == published
        settle_attempts.append(path)
        if len(settle_attempts) == 1:
            raise OSError('Provider control temporarily unavailable')

    monkeypatch.setattr(windows_mounts, 'settle', settle)
    with pytest.raises(SafetyError, match='Cannot verify the destination yet'):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    assert saved['status'] == 'blocked' and saved['roots'][0]['status'] == 'published'
    assert published.read_bytes() == original.read_bytes()
    assert not any(operation['records'] for operation in engine.history)

    operation = run(engine, saved)
    assert not engine.transfers.jobs()
    assert len(operation['records']) == 1 and operation['records'][0]['snapshot']
    assert [p for p in target.iterdir() if p.is_file()] == [published]
    engine.undo()
    assert not published.exists()
    assert original.read_bytes() == b'completed cloud payload'


def test_staging_permission_error_blocks_transfer_without_retrying(fixture, monkeypatch):
    engine, source, target = fixture
    file = source / 'test.bin'
    file.write_bytes(b'original data')
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    mkdir = os.mkdir
    attempts = []

    def denied(path, mode, *args, **kwargs):
        if Path(path).name.startswith('.OpenCommanderTransfer-'):
            attempts.append(path)
            if len(attempts) == 1:
                raise PermissionError(errno.EACCES, 'Permission denied', path)
        return mkdir(path, mode, *args, **kwargs)

    monkeypatch.setattr(os, 'mkdir', denied)
    with pytest.raises(PermissionError):
        run(engine, job)
    assert len(attempts) == 1
    saved = engine.transfers.get(job['id'])
    assert saved['status'] == 'blocked'
    assert attempts[0].as_posix() in saved['error']
    assert not list(target.iterdir()) and not engine.history

    run(engine, saved)
    assert (target / file.name).read_bytes() == file.read_bytes() == b'original data'
    assert not engine.transfers.jobs()



@pytest.mark.skipif(os.name != 'nt', reason='Windows read-only directory attribute')
def test_published_copy_cleans_read_only_staging_directory(fixture, monkeypatch):
    engine, source, target = fixture
    file = source / 'test.bin'
    file.write_bytes(b'payload')
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    publish = engine.publish
    stages = []

    def mark_read_only(payload, destination, replace=False):
        result = publish(payload, destination, replace)
        stage = payload.parent
        stage.chmod(stat.S_IREAD)
        assert stage.stat().st_file_attributes & stat.FILE_ATTRIBUTE_READONLY
        stages.append(stage)
        return result

    monkeypatch.setattr(engine, 'publish', mark_read_only)
    operation = run(engine, job)
    assert len(stages) == 1 and not stages[0].exists()
    assert (target / file.name).read_bytes() == b'payload'
    assert not engine.transfers.jobs()
    engine.undo(operation['id'])
    assert file.read_bytes() == b'payload' and not (target / file.name).exists()



@pytest.mark.skipif(os.name != 'nt', reason='Windows read-only directory attribute')
def test_read_only_stage_cleanup_never_removes_unexpected_descendants(tmp_path):
    from opencommander.windows_native import remove_readonly_empty_directory

    stage = tmp_path / '.OpenCommanderTransfer-fixture'
    stage.mkdir()
    unexpected = stage / 'unrelated.bin'
    unexpected.write_bytes(b'existing data')
    stage.chmod(stat.S_IREAD)
    try:
        with pytest.raises(OSError):
            remove_readonly_empty_directory(stage)
        assert unexpected.read_bytes() == b'existing data'
        assert stage.stat().st_file_attributes & stat.FILE_ATTRIBUTE_READONLY
    finally:
        stage.chmod(stat.S_IWRITE)


def test_resume_retries_completed_staging_cleanup_without_copying_again(fixture, monkeypatch):
    engine, source, target = fixture
    file = source / 'test.bin'
    file.write_bytes(b'payload')
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    rmdir = Path.rmdir

    def denied(path):
        if path.name.startswith('.OpenCommanderTransfer-'):
            raise PermissionError(errno.EACCES, 'fixture staging cleanup denied')
        return rmdir(path)

    with monkeypatch.context() as patch:
        patch.setattr(Path, 'rmdir', denied)
        with pytest.raises(PermissionError):
            run(engine, job)
    saved = engine.transfers.get(job['id'])
    stage = Path(saved['roots'][0]['staging'])
    assert saved['status'] == 'blocked' and saved['roots'][0]['status'] == 'done' and stage.is_dir()
    output = target / file.name
    original_inode = output.stat().st_ino
    resumed = FileEngine(engine.state_dir)
    run(resumed, saved)
    assert not stage.exists() and not resumed.transfers.jobs()
    assert output.stat().st_ino == original_inode and output.read_bytes() == b'payload'


def test_rejected_publication_resumes_complete_staging_without_recopy(fixture,monkeypatch):
    import errno
    engine,source,target=fixture
    folder=source/'project';folder.mkdir();(folder/'large.zip').write_bytes(b'a'*3*1024**2)
    job=engine.transfers.create([folder],target,'keep',guards_for([folder,target]))
    def reject(*args):raise OSError(errno.EINVAL,'unsupported no-replace rename')
    monkeypatch.setattr(engine,'publish',reject)
    with pytest.raises(OSError):run(engine,job)
    saved=engine.transfers.get(job['id'])
    assert saved['roots'][0]['status']=='publishing'
    stage=Path(saved['roots'][0]['staging'])
    inode=(stage/'payload/large.zip').stat().st_ino
    resumed=FileEngine(engine.state_dir)
    reports=[];writes=[]
    resumed.metrics_report=lambda value:reports.append(dict(value))
    resumed.progress=lambda *args:writes.append(args)
    run(resumed,saved)
    assert not writes and not resumed.transfers.jobs()
    assert (target/'project/large.zip').stat().st_ino==inode
    assert (target/'project/large.zip').read_bytes()==b'a'*3*1024**2
    assert folder.is_dir() and not stage.exists()
    assert any(r['phase']=='publishing' for r in reports)
    assert max(r.get('verify_bytes_checked',0) for r in reports)==3*1024**2
    assert reports[-1]['phase']=='complete' and reports[-1]['bytes_done']==3*1024**2


def pause_after_block(engine, name=None):
    def progress(count, current):
        if name is None or current == name:
            engine.pause.set()
            engine.cancel.set()
    engine.progress = progress



@pytest.mark.skipif(os.name != 'nt', reason='Windows WinFsp copy checkpoints')
@pytest.mark.parametrize('mutation', ['timestamp_only', 'new_child', 'file_contents', 'local_timestamp', 'same_signature_file'])
def test_managed_windows_folder_resume_rechecks_children_and_file_checkpoints(fixture, monkeypatch, mutation):
    from opencommander import provider_mounts

    engine, source, target = fixture
    root = source / 'folder'
    root.mkdir()
    file = root / 'a.bin'
    payload = b'abc' * 1024**2
    file.write_bytes(payload)
    completed = root / '0-complete.txt'
    completed.write_bytes(b'initial')
    (root / 'b.txt').write_bytes(b'other file')
    job = engine.transfers.create([root], target, 'keep', guards_for([root, target]))
    if mutation != 'local_timestamp':
        monkeypatch.setattr(provider_mounts, 'managed', lambda path: True)
    pause_after_block(engine, file.name)
    with pytest.raises(Cancelled):
        run(engine, job)
    original_stat = root.stat()
    if mutation == 'new_child':
        (root / 'unexpected.txt').write_bytes(b'must not publish')
    if mutation == 'file_contents':
        file.write_bytes(b'Z' + payload[1:])
        metadata = file.stat()
        os.utime(file, ns=(metadata.st_atime_ns, metadata.st_mtime_ns + 5_000_000_000))
    if mutation == 'same_signature_file':
        metadata = completed.stat()
        completed.write_bytes(b'changed')
        os.utime(completed, ns=(metadata.st_atime_ns, metadata.st_mtime_ns))
    os.utime(root, ns=(original_stat.st_atime_ns, original_stat.st_mtime_ns + 5_000_000_000))
    resumed = FileEngine(engine.state_dir)
    if mutation == 'timestamp_only':
        run(resumed, job)
        assert (target/root.name/file.name).read_bytes() == payload
        assert (target/root.name/'b.txt').read_bytes() == b'other file'
        assert not resumed.transfers.jobs()
    else:
        with pytest.raises(SafetyError, match='Source (folder changed|changed since pause)|Changed source retained'):
            run(resumed, job)
        assert not (target/root.name).exists()
        assert resumed.transfers.get(job['id'])['status'] == 'blocked'


def test_partial_file_survives_restart_and_resumes_bytes(fixture):
    engine, source, target = fixture
    file = source / 'large.bin'
    file.write_bytes(b'a' * 1024**2 + b'b' * 1024**2 + b'c' * 1024**2)
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    assert saved['status'] == 'paused'
    payload = Path(saved['roots'][0]['staging']) / 'payload'
    assert payload.stat().st_size == 1024**2
    inode = payload.stat().st_ino
    assert not (target / file.name).exists()
    resumed = FileEngine(engine.state_dir)
    counts = []
    resumed.progress = lambda count, name: counts.append(count)
    operation = run(resumed, saved)
    destination = target / file.name
    assert counts[0] == 2 * 1024**2
    assert destination.stat().st_ino == inode
    assert destination.read_bytes() == file.read_bytes()
    assert not resumed.transfers.jobs()
    assert not list(target.glob('.OpenCommanderTransfer-*'))
    resumed.undo(operation['id'])
    assert not destination.exists() and file.exists()


def test_completed_files_in_folder_are_verified_not_recopied(fixture, monkeypatch):
    engine, source, target = fixture
    folder = source / 'journey'
    folder.mkdir()
    (folder / 'a.jpg').write_bytes(b'a' * 1024)
    (folder / 'b.jpg').write_bytes(b'b' * 2 * 1024**2)
    (folder / 'empty').mkdir()
    os.symlink('a.jpg', folder / 'link')
    job = engine.transfers.create([folder], target, 'keep')
    pause_after_block(engine, 'b.jpg')
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    payload = Path(saved['roots'][0]['staging']) / 'payload'
    inode = (payload / 'a.jpg').stat().st_ino
    resumed = FileEngine(engine.state_dir)
    metadata = []
    original = resumed.copy_metadata
    monkeypatch.setattr(resumed, 'copy_metadata', lambda src, dst: (metadata.append(src.name), original(src, dst)))
    run(resumed, saved)
    destination = target / folder.name
    assert (destination / 'a.jpg').stat().st_ino == inode
    assert 'a.jpg' not in metadata
    assert (destination / 'b.jpg').read_bytes() == (folder / 'b.jpg').read_bytes()
    assert (destination / 'empty').is_dir()
    assert os.readlink(destination / 'link') == 'a.jpg'


def test_explicit_cancel_discards_partial_and_queued_jobs(fixture):
    engine, source, target = fixture
    file = source / 'large.bin'
    file.write_bytes(b'a' * 2 * 1024**2)
    job = engine.transfers.create([file], target, 'keep')
    engine.progress = lambda *_: engine.cancel.set()
    with pytest.raises(Cancelled):
        run(engine, job)
    assert not engine.transfers.jobs()
    assert not list(target.iterdir())
    assert file.exists()
    queued = engine.transfers.create([file], target, 'keep')
    discard(engine, queued['id'])
    assert not engine.transfers.jobs()


@pytest.mark.parametrize('change', [
    'source', 'partial', 'mount',
    pytest.param('source-same-mtime', marks=pytest.mark.skipif(os.name != 'nt', reason='NTFS change time')),
])
def test_resume_stops_if_source_partial_or_mount_changed(fixture, monkeypatch, change):
    engine, source, target = fixture
    file = source / 'large.bin'
    file.write_bytes(b'a' * 2 * 1024**2)
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    payload = Path(saved['roots'][0]['staging']) / 'payload'
    if change == 'source':
        file.write_bytes(b'changed')
    elif change == 'source-same-mtime':
        original = file.stat()
        with file.open('r+b') as stream:
            stream.seek(payload.stat().st_size + 10)
            stream.write(b'x')
        os.utime(file, ns=(original.st_atime_ns, original.st_mtime_ns))
        assert file.stat().st_size == original.st_size
        assert file.stat().st_mtime_ns == original.st_mtime_ns
    elif change == 'partial':
        payload.write_bytes(b'wrong data')
    else:
        import opencommander.resumable_copy as copies
        monkeypatch.setattr(copies, 'mount_identity', lambda path: None)
    resumed = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError):
        run(resumed, saved)
    blocked = FileEngine(engine.state_dir).transfers.get(job['id'])
    assert blocked['status'] == 'blocked'
    assert payload.exists() and not (target / file.name).exists()
    if change in ('source', 'source-same-mtime'):
        assert 'Source changed since pause' in blocked['error']
        assert saved['progress']['bytes_done'] == 1024**2
        assert blocked['progress'] == saved['progress']
        assert payload.read_bytes() == b'a' * 1024**2
    elif change == 'partial':
        assert blocked['progress']['bytes_done'] == 0


def test_pause_between_roots_preserves_one_history_and_no_duplicates(fixture):
    engine, source, target = fixture
    a, b = source / 'a', source / 'b'
    a.write_bytes(b'a')
    b.write_bytes(b'b' * 2 * 1024**2)
    job = engine.transfers.create([a, b], target, 'keep')
    pause_after_block(engine, 'b')
    with pytest.raises(Cancelled):
        run(engine, job)
    assert (target / 'a').read_bytes() == b'a'
    first_inode = (target / 'a').stat().st_ino
    with pytest.raises(SafetyError, match='Resume or cancel'):
        engine.undo()
    resumed = FileEngine(engine.state_dir)
    run(resumed, resumed.transfers.get(job['id']))
    assert (target / 'a').stat().st_ino == first_inode
    assert len(resumed.history) == 1
    assert len(resumed.history[0]['records']) == 2
    assert 'paused' not in resumed.history[0] and 'error' not in resumed.history[0]
    resumed.undo()
    assert not (target / 'a').exists() and not (target / 'b').exists()


def test_manual_pause_is_saved_if_source_read_fails_while_pausing(fixture, monkeypatch):
    from opencommander import resumable_copy

    engine, source, target = fixture
    file = source / 'copy.bin'
    first_block = b'a' * 1024**2
    file.write_bytes(first_block + b'b' * 1024**2)
    job = engine.transfers.create([file], target, 'keep')
    original = resumable_copy.read_source_chunk

    def read(stream, size, path):
        if stream.tell():
            engine.manual_pause = True
            engine.pause.set()
            engine.cancel.set()
            raise OSError(errno.EIO, 'Online source stopped responding')
        return original(stream, size, path)

    with monkeypatch.context() as patch:
        patch.setattr(resumable_copy, 'read_source_chunk', read)
        with pytest.raises(Cancelled):
            run(engine, job)
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    assert saved['status'] == 'paused' and saved['manual_pause']
    assert not (target / file.name).exists()
    assert (Path(saved['roots'][0]['staging']) / 'payload').read_bytes() == first_block
    run(reopened, saved)
    assert (target / file.name).read_bytes() == file.read_bytes()
    assert len(reopened.history) == 1


def test_pause_during_published_history_check_keeps_destination(fixture, monkeypatch):
    engine, source, target = fixture
    file = source / 'a'
    file.write_bytes(b'a')
    job = engine.transfers.create([file], target, 'keep')
    original = engine.record
    def pause(*args, **kwargs):
        engine.pause.set()
        engine.cancel.set()
        return original(*args, **kwargs)
    monkeypatch.setattr(engine, 'record', pause)
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    assert saved['roots'][0]['status'] == 'published'
    assert (target / 'a').read_bytes() == b'a'
    resumed = FileEngine(engine.state_dir)
    run(resumed, saved)
    assert len(resumed.history[0]['records']) == 1
    assert not (target / 'a (2)').exists()


def test_replacement_pause_keeps_original_and_undo_backup(fixture):
    engine, source, target = fixture
    file = source / 'a'
    file.write_bytes(b'a' * 2 * 1024**2)
    (target / 'a').write_bytes(b'original')
    job = engine.transfers.create([file], target, 'replace')
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    assert (target / 'a').read_bytes() == b'original'
    resumed = FileEngine(engine.state_dir)
    run(resumed, resumed.transfers.get(job['id']))
    assert (target / 'a').read_bytes() == file.read_bytes()
    resumed.undo()
    assert (target / 'a').read_bytes() == b'original'


@pytest.mark.skipif(os.name != 'nt', reason='Recovers a Windows cloud download on a local volume')
@pytest.mark.parametrize('case', ['before-receipt', 'after-receipt', 'changed-target', 'move-before-source-recovery'])
def test_cancel_published_windows_cloud_download(fixture, case):
    from hashlib import sha256
    from opencommander.resumable_copy import signature

    engine, left, right = fixture
    source, target = left / 'file.txt', right / 'file.txt'
    stage = right / '.OpenCommanderTransfer-test'
    stage.mkdir()
    backup = stage / 'previous'
    content, previous = b'published bytes', b'previous bytes'
    source.write_bytes(content)
    target.write_bytes(content)
    backup.write_bytes(previous)
    moved = case == 'move-before-source-recovery'
    job = engine.transfers.create([source], right, 'replace', guards_for([source, right]),
                                  profiles=[dict(kind='dropbox', root=str(left))], move=moved)
    job.update(status='paused',
               roots=[dict(status='published', source=str(source), target=str(target),
                           staging=str(stage), backup=str(backup), size=len(content), files=1)])
    if case in ('after-receipt', 'move-before-source-recovery'):
        operation = engine.begin('move' if moved else 'copy')
        engine.record(operation, source, target, 'copy', backup)
        job['operation'] = operation['id']
    engine.transfers.save(job)
    engine.transfers.checkpoint(job['id'], 0, '.', {
        'source': signature(source.stat()), 'complete': True,
        'digest': sha256(content).hexdigest(),
    })

    reopened = FileEngine(engine.state_dir)
    if case == 'changed-target':
        target.write_bytes(b'foreign bytes')
        with pytest.raises(SafetyError, match='Published target does not match the copy'):
            discard(reopened, job['id'])
        blocked = reopened.transfers.get(job['id'])
        assert blocked['status'] == 'blocked' and blocked['discard_pending'] == 'local-cloud-publication'
        assert target.read_bytes() == b'foreign bytes' and backup.read_bytes() == previous
        assert not any(operation['records'] for operation in reopened.history)
    else:
        assert discard(reopened, job['id']) == {'retained_copy': True}
        assert not reopened.transfers.jobs()
        restarted = FileEngine(engine.state_dir)
        receipt, = restarted.history
        assert receipt['label'] == 'copy' and receipt['records'][0]['snapshot'] and not receipt.get('paused')
        restarted.undo()
        assert target.read_bytes() == previous and not restarted.history
    assert source.read_bytes() == content


@pytest.mark.skipif(os.name != 'nt', reason='Windows cloud move to a local volume')
@pytest.mark.parametrize('case', ['source-present', 'source-recovered', 'changed-source', 'interrupted-finalization'])
def test_cancel_windows_cloud_move_with_source_recovery_intent(fixture, monkeypatch, case):
    from opencommander import cloud_trash, resumable_copy

    engine, left, right = fixture
    source, target = left / 'file.txt', right / 'file.txt'
    stage = right / '.OpenCommanderTransfer-test'
    stage.mkdir()
    backup = stage / 'previous'
    cloud_backup = left / '.OpenCommanderMove-test' / source.name
    content, previous = b'published bytes', b'previous bytes'
    source.write_bytes(content)
    target.write_bytes(content)
    backup.write_bytes(previous)
    profile = dict(kind='dropbox', root=str(left))
    operation = engine.begin('move')
    engine.record(operation, source, target, 'copy', backup)
    record, = operation['records']
    receipt = {'identity': 'test-account', 'version': ['original-id'], 'checksum': 'source-digest'}
    record['provider_local_replace'] = dict(profile=profile, receipt=receipt)
    engine.save()
    job = engine.transfers.create([source], right, 'replace', guards_for([source, right]),
                                  profiles=[profile], move=True)
    job.update(status='running', operation=operation['id'],
               roots=[dict(status='source-moving', source=str(source), target=str(target),
                           staging=str(stage), backup=str(backup), size=len(content), files=1,
                           source_backup=str(cloud_backup))])
    engine.transfers.save(job)
    assert resumable_copy.interrupted_local_cloud_move(job)

    recovered = case == 'source-recovered'
    if recovered:
        cloud_backup.parent.mkdir()
        source.rename(cloud_backup)
        actual = {cloud_backup: receipt}
    elif case == 'changed-source':
        actual = {source: dict(receipt, version=['different-id'])}
    else:
        actual = {source: receipt}
    monkeypatch.setattr(resumable_copy, 'mount_completed_provider_move', lambda engine, profiles: object())
    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt',
                        lambda main, path, cancel, *, identity: actual.get(path))

    reopened = FileEngine(engine.state_dir)
    if case == 'changed-source':
        with pytest.raises(SafetyError, match='Cannot verify the original cloud file'):
            discard(reopened, job['id'])
        assert reopened.transfers.get(job['id'])['status'] == 'blocked'
        assert reopened.history[0]['paused']
        assert target.read_bytes() == content and backup.read_bytes() == previous
        return
    if case == 'interrupted-finalization':
        with monkeypatch.context() as first_attempt:
            def unavailable(identifier):
                raise OSError('Interrupted after writing the copy receipt')
            first_attempt.setattr(reopened.transfers, 'delete', unavailable)
            with pytest.raises(OSError, match='after writing the copy receipt'):
                discard(reopened, job['id'])
        reopened = FileEngine(engine.state_dir)
    assert discard(reopened, job['id']) == {'recovered_provider_move': True, 'retained_copy': not recovered}
    assert not reopened.transfers.jobs()
    response, = FileEngine(engine.state_dir).history
    row, = response['records']
    assert response['label'] == row['kind'] == ('move' if recovered else 'copy')
    assert not response.get('paused') and row.get('source_backup') == (str(cloud_backup) if recovered else None)
    assert ('provider_local_replace' in row) == recovered
    assert target.read_bytes() == content and backup.read_bytes() == previous


@pytest.mark.skipif(os.name != 'nt', reason='Windows case-insensitive path lookup')
@pytest.mark.parametrize('queued', [False, True])
def test_replace_and_undo_keep_the_existing_windows_name(fixture, queued):
    engine, source, target = fixture
    new = source / 'Été-OC.txt'
    previous = target / 'ÉTÉ-OC.TXT'
    new.write_bytes(b'replacement')
    previous.write_bytes(b'original')
    assert (target / new.name).samefile(previous)

    if queued:
        run(engine, engine.transfers.create([new], target, 'replace'))
    else:
        engine.transfer([new], target, conflict='replace')

    assert [path.name for path in target.iterdir() if path.is_file()] == [previous.name]
    assert previous.read_bytes() == b'replacement'
    FileEngine(engine.state_dir).undo()
    assert [path.name for path in target.iterdir() if path.is_file()] == [previous.name]
    assert previous.read_bytes() == b'original'
    assert new.read_bytes() == b'replacement'


@pytest.mark.parametrize('payload', [b'', b'Dropbox contents'])
@pytest.mark.parametrize('failure', [None, 'HTTP error 507: Insufficient Storage', 'HTTP error 403: Forbidden'])
def test_dropbox_upload_passes_original_time_to_rclone(fixture, monkeypatch, tmp_path, payload, failure):
    from io import BytesIO
    import subprocess
    import sys

    from opencommander import rclone_runtime
    from opencommander.resumable_copy import send_dropbox_upload

    engine, source, _ = fixture
    real_popen = subprocess.Popen
    expected = tmp_path / 'received'
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'rclone')

    def consume(command, **kwargs):
        assert command[:5] == ['rclone', '--config', str(tmp_path / 'test.conf'), 'copyurl', '--no-clobber']
        url, remote = command[-2:]
        assert url.startswith('http://127.0.0.1:') and remote == 'dropbox:private/payload'
        child = (
            'import pathlib, sys, urllib.request; '
            'response = urllib.request.urlopen(sys.argv[1]); '
            'assert response.headers["Last-Modified"] == "Thu, 08 Oct 2026 11:12:13 GMT"; '
            'pathlib.Path(sys.argv[2]).write_bytes(response.read()); '
            'assert sys.argv[3] == "success" or sys.stderr.write(sys.argv[3] + ": private payload"); '
            'raise SystemExit(sys.argv[3] != "success")'
        )
        return real_popen([sys.executable, '-c', child, url, str(expected), failure or 'success'], **kwargs)

    monkeypatch.setattr(subprocess, 'Popen', consume)
    result = send_dropbox_upload(engine, BytesIO(payload), source / 'sample.bin', 1791457933,
                                 len(payload), 'dropbox:private/payload', tmp_path / 'test.conf')
    if failure:
        assert ('Cloud storage is full' if '507' in failure else 'Cloud access denied') in str(result)
        assert 'private payload' not in str(result)
    else:
        assert result is None
    assert expected.read_bytes() == payload
    assert engine.bytes_done == len(payload)


@pytest.mark.skipif(os.name != 'nt', reason='Windows direct Dropbox destination')
@pytest.mark.parametrize('cancel_transfer', [False, True])
def test_saved_dropbox_target_checks_directory_before_resuming_or_discarding(fixture, monkeypatch, cancel_transfer):
    from opencommander import cloud_trash, external_cloud

    engine, source, target = fixture
    file = source / 'sample.bin'
    file.write_bytes(b'o' * 2 * 1024**2)
    profile = {'id': 'oc_dropboxFixture', 'kind': 'dropbox', 'root': str(target.parent), 'remote_directory': ''}
    folder = ['id:original']
    monkeypatch.setattr(cloud_trash, '_drive_history_main', lambda engine: object())
    monkeypatch.setattr(external_cloud, 'profile_at_path', lambda main, path, kinds: (profile, target.name))

    def receipt(main, path, cancel, *, directory):
        assert path == target and directory
        assert not cancel.is_set()
        return {'identity': 'account', 'version': [folder[0], True]}

    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt', receipt)
    job = engine.transfers.create([file], target, 'keep', profiles=[profile])
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)

    restarted = FileEngine(engine.state_dir)
    saved = restarted.transfers.get(job['id'])
    assert saved['dropbox_destination_receipt']['version'] == ['id:original', True]
    stage = Path(saved['roots'][0]['staging']) / 'payload'
    partial = stage.read_bytes()
    folder[0] = 'id:replacement'
    with pytest.raises(SafetyError, match='Dropbox destination folder changed'):
        run(restarted, saved)
    with pytest.raises(SafetyError, match='Dropbox destination folder changed'):
        discard(restarted, job['id'])
    assert restarted.transfers.get(job['id'])['status'] == 'blocked'
    assert not restarted.history and stage.read_bytes() == partial
    assert not (target / file.name).exists()

    folder[0] = 'id:original'
    if cancel_transfer:
        restarted.cancel.set()
        with pytest.raises(Cancelled):
            run(restarted, restarted.transfers.get(job['id']))
        assert not stage.exists()
        assert not (target / file.name).exists()
    else:
        run(restarted, restarted.transfers.get(job['id']))
        assert (target / file.name).read_bytes() == file.read_bytes()
    assert not restarted.transfers.jobs()


def test_checkpoint_store_private_and_corruption_is_preserved(fixture):
    engine, source, target = fixture
    path = engine.transfers.path
    if os.name == 'nt':
        import win32api
        import win32con
        import win32security
        from opencommander.windows_native import protect_profile_metadata

        protect_profile_metadata(engine.state_dir)
        token = win32security.OpenProcessToken(win32api.GetCurrentProcess(), win32con.TOKEN_QUERY)
        try:
            user = win32security.GetTokenInformation(token, win32security.TokenUser)[0]
        finally:
            token.Close()
        system = win32security.CreateWellKnownSid(win32security.WinLocalSystemSid, None)
        descriptor = win32security.GetNamedSecurityInfo(
            str(path), win32security.SE_FILE_OBJECT, win32security.DACL_SECURITY_INFORMATION)
        acl = descriptor.GetSecurityDescriptorDacl()
        readers = {str(acl.GetAce(index)[2]) for index in range(acl.GetAceCount())}
        assert readers == {str(user), str(system)}
    else:
        assert stat.S_IMODE(path.stat().st_mode) == 0o600
    path.write_bytes(b'not a database')
    restarted = FileEngine(engine.state_dir)
    assert restarted.transfers.error
    assert path.read_bytes() == b'not a database'


def test_copy_continues_in_fresh_python_process(fixture):
    import subprocess
    import sys
    engine, source, target = fixture
    file = source / 'large.bin'
    file.write_bytes(b'a' * 2 * 1024**2)
    job = engine.transfers.create([file], target, 'keep')
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    code = '''import sys
from opencommander.operations import FileEngine
engine = FileEngine(sys.argv[1])
job = engine.transfers.get(sys.argv[2])
engine.transfer(job['sources'], job['directory'], False, job['conflict'], job['id'])
assert not engine.transfers.jobs()
assert len(engine.history[0]['records']) == 1
'''
    env = dict(os.environ, PYTHONPATH=str(Path(__file__).resolve().parents[1]))
    result = subprocess.run([sys.executable, '-c', code, str(engine.state_dir), job['id']],
                            capture_output=True, text=True, env=env, timeout=10)
    assert result.returncode == 0, result.stderr
    assert (target / file.name).read_bytes() == file.read_bytes()


def test_ambiguous_crash_during_publish_stops_without_duplicate_or_deletion(fixture, monkeypatch):
    engine, source, target = fixture
    file = source / 'a'
    file.write_bytes(b'a')
    job = engine.transfers.create([file], target, 'keep')
    original = engine.publish
    def crash(*args, **kwargs):
        original(*args, **kwargs)
        raise KeyboardInterrupt('simulated process termination')
    monkeypatch.setattr(engine, 'publish', crash)
    with pytest.raises(KeyboardInterrupt):
        run(engine, job)
    restarted = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError, match='Inspect interrupted publication'):
        run(restarted, restarted.transfers.get(job['id']))
    assert restarted.transfers.get(job['id'])['status'] == 'blocked'
    with pytest.raises(SafetyError, match='Inspect interrupted publication'):
        discard(restarted, job['id'])
    assert (target / file.name).read_bytes() == b'a'
    assert not (target / 'a (2)').exists()


@pytest.mark.parametrize('conflict', ['keep', 'replace'])
def test_cancel_paused_copy_when_destination_disconnected_retains_checkpoint(fixture, monkeypatch, conflict):
    from opencommander import resumable_copy as copies

    engine, source, target = fixture
    file = source / 'large.bin'
    file.write_bytes(b'a' * 2 * 1024**2)
    destination = target / file.name
    if conflict == 'replace':
        destination.write_bytes(b'original target')
    job = engine.transfers.create([file], target, conflict, guards_for([file, target]))
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    stage = Path(saved['roots'][0]['staging'])
    with monkeypatch.context() as patch:
        patch.setattr(copies, 'mount_identity', lambda path: None)
        with pytest.raises(SafetyError, match='Reconnect destination'):
            discard(engine, job['id'])
        assert engine.transfers.get(job['id'])['status'] == 'blocked'
        assert stage.exists()

    restarted = FileEngine(engine.state_dir)
    pending = restarted.transfers.get(job['id'])
    with pytest.raises(Cancelled):
        run(restarted, pending)
    assert restarted.transfers.get(job['id']) is None
    assert not stage.exists()
    assert not restarted.history
    if conflict == 'replace':
        assert destination.read_bytes() == b'original target'
    else:
        assert not destination.exists()


@pytest.mark.skipif(os.name != 'nt', reason='Windows SMB partial identity')
@pytest.mark.parametrize('tamper', ['valid-prefix', 'replacement', 'changed-byte'])
def test_windows_smb_shortened_staging_preserves_verified_identity(fixture, monkeypatch, tamper):
    from opencommander import resumable_copy as copies

    engine, source, target = fixture
    monkeypatch.setattr(copies, 'is_windows_smb_partial', lambda _: True, raising=False)
    payload = source / 'file.bin'
    data = b'abcd' * (768 * 1024)
    payload.write_bytes(data)
    job = engine.transfers.create([payload], target, 'keep', guards_for([payload, target]))
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    partial = Path(saved['roots'][0]['staging']) / 'payload'
    original_inode = partial.stat().st_ino
    prefix_size = 512 * 1024
    if tamper == 'replacement':
        partial.rename(source / 'moved-original')
        partial.write_bytes(data[:prefix_size])
    else:
        with partial.open('r+b') as stream:
            stream.truncate(prefix_size)
            if tamper == 'changed-byte':
                stream.write(b'X')
    previous = partial.read_bytes()
    started = FileEngine(engine.state_dir)
    if tamper != 'valid-prefix':
        with pytest.raises(SafetyError, match='Partial data mismatch|SMB partial file was replaced'):
            run(started, saved)
        assert partial.read_bytes() == previous and not (target / payload.name).exists()
        return

    report = started.report_transfer

    def pause_after_verification(phase, name=''):
        report(phase, name)
        if phase == 'checking_partial' and started.bytes_done == prefix_size:
            started.pause.set()
            started.manual_pause = True
            raise Cancelled('pause after correcting the progress')

    started.report_transfer = pause_after_verification
    with pytest.raises(Cancelled, match='after correcting the progress'):
        run(started, saved)
    saved = started.transfers.get(job['id'])
    assert saved['progress']['bytes_done'] == prefix_size
    assert partial.stat().st_ino == original_inode and partial.read_bytes() == previous
    reopened = FileEngine(engine.state_dir)
    run(reopened, saved)
    published = target / payload.name
    assert published.stat().st_ino == original_inode and published.read_bytes() == data
    assert len(reopened.history) == 1


@pytest.mark.skipif(os.name != 'nt', reason='Windows SMB checkpoint ownership')
@pytest.mark.parametrize('remove_identity', [True, False])
def test_windows_smb_checks_completed_file_identity_before_writing_next_file(fixture, monkeypatch, remove_identity):
    from opencommander import resumable_copy as copies

    engine, source, target = fixture
    monkeypatch.setattr(copies, 'is_windows_smb_partial', lambda _: True)
    a = source / 'Étage' / '01 Grüße.txt'
    b = a.with_name('02 other.txt')
    a.parent.mkdir()
    a.write_bytes(b'first payload')
    b.write_bytes(b'second payload')
    job = engine.transfers.create([a.parent], target, 'keep', guards_for([a.parent, target]))
    previous_report = engine.report_transfer

    def pause_after_first(phase, name=''):
        previous_report(phase, name)
        if phase == 'copying' and name == a.name and engine.transfer_metrics['files_done'] == 1:
            engine.pause.set()
            engine.manual_pause = True
            raise Cancelled('checkpointed first file')

    engine.report_transfer = pause_after_first
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    partial = Path(saved['roots'][0]['staging']) / 'payload' / a.name
    checkpoint = engine.transfers.file(job['id'], 0, a.name)
    assert checkpoint['complete'] and checkpoint['smb_partial_identity']
    if remove_identity:
        del checkpoint['smb_partial_identity']
        engine.transfers.checkpoint(job['id'], 0, a.name, checkpoint)
    else:
        partial.rename(source / 'moved-original.txt')
        partial.write_bytes(a.read_bytes())

    restarted = FileEngine(engine.state_dir)
    reason = 'SMB partial file has no recorded identity' if remove_identity else 'SMB partial file was replaced'
    with pytest.raises(SafetyError, match=reason) as caught:
        run(restarted, saved)
    assert a.name in str(caught.value)
    blocked = restarted.transfers.get(job['id'])
    assert blocked['smb_unverified_saved_bytes'] == len(a.read_bytes())
    with pytest.raises(SafetyError, match=reason):
        run(FileEngine(engine.state_dir), blocked)
    assert restarted.transfers.get(job['id'])['smb_unverified_saved_bytes'] == len(a.read_bytes())
    assert not partial.with_name(b.name).exists()
    assert partial.read_bytes() == a.read_bytes()
    assert not (target / a.parent.name).exists()
    assert not restarted.history


@pytest.mark.skipif(os.name != 'nt', reason='Windows SMB atomic file allocation')
@pytest.mark.parametrize('interruption', ['before-rename', 'after-rename', 'replacement'])
def test_windows_smb_allocation_survives_interruption(fixture, monkeypatch, interruption):
    from opencommander import resumable_copy as copies

    engine, source, target = fixture
    monkeypatch.setattr(copies, 'is_windows_smb_partial', lambda _: True)
    folder = source / 'tree'
    folder.mkdir()
    for name in ('a.txt', 'b.txt', 'c.txt'):
        (folder / name).write_bytes(name.encode() * 8)
    job = engine.transfers.create([folder], target, 'keep', guards_for([folder, target]))
    rename = copies.rename_new

    def interrupted_rename(old, new):
        if new.name == 'c.txt':
            if interruption != 'before-rename':
                rename(old, new)
            raise RuntimeError('interrupted around the empty file rename')
        return rename(old, new)

    with monkeypatch.context() as patch:
        patch.setattr(copies, 'rename_new', interrupted_rename)
        with pytest.raises(RuntimeError, match='around the empty file rename'):
            run(engine, job)

    saved = engine.transfers.get(job['id'])
    stage = Path(saved['roots'][0]['staging'])
    partial = stage / 'payload' / 'c.txt'
    expected = engine.transfers.file(job['id'], 0, 'c.txt')['smb_partial_identity']
    assert partial.exists() is (interruption != 'before-rename')
    completed = {p.name: p.stat().st_ino for p in (stage / 'payload').iterdir() if p.name != 'c.txt'}
    assert set(completed) == {'a.txt', 'b.txt'}
    if interruption == 'replacement':
        partial.rename(source / 'original-empty.txt')
        partial.write_bytes(b'')
        with pytest.raises(SafetyError, match='SMB partial file was replaced'):
            run(FileEngine(engine.state_dir), saved)
        assert partial.stat().st_size == 0
        assert not (target / folder.name).exists()
        return

    reopened = FileEngine(engine.state_dir)
    run(reopened, saved)
    published = target / folder.name
    assert (published / 'c.txt').stat().st_ino == expected[1]
    assert {p.name: p.stat().st_ino for p in published.iterdir() if p.name != 'c.txt'} == completed
    assert {p.name: p.read_bytes() for p in published.iterdir()} == {p.name: p.read_bytes() for p in folder.iterdir()}
    assert len(reopened.history) == 1
    assert not stage.exists()


def test_changed_completed_staged_file_is_not_published(fixture):
    engine, source, target = fixture
    folder = source / 'folder'
    folder.mkdir()
    (folder / 'a').write_bytes(b'a')
    (folder / 'b').write_bytes(b'b' * 2 * 1024**2)
    job = engine.transfers.create([folder], target, 'keep')
    pause_after_block(engine, 'b')
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    (Path(saved['roots'][0]['staging']) / 'payload/a').write_bytes(b'x')
    restarted = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError, match='Partial copy changed'):
        run(restarted, saved)
    assert not (target / folder.name).exists()


def test_legacy_stage_reuses_full_and_partial_files_without_rewriting_full_file(fixture, monkeypatch):
    import opencommander.resumable_copy as copies
    engine, source, target = fixture
    folder = source / 'Weltreise'
    folder.mkdir()
    (folder / 'a').write_bytes(b'complete')
    (folder / 'b').write_bytes(b'b' * 2 * 1024**2)
    (folder / 'c').write_bytes(b'missing')
    stage = target / '.OpenCommanderTransfer-legacy'
    payload = stage / 'payload'
    payload.mkdir(parents=True)
    (payload / 'a').write_bytes(b'complete')
    (payload / 'b').write_bytes(b'b' * 1024**2)
    inode = (payload / 'a').stat().st_ino
    original = copies.open_regular
    def forbid_rewrite(path, flags):
        assert path != payload / 'a' or not flags & (os.O_WRONLY | os.O_RDWR)
        return original(path, flags)
    monkeypatch.setattr(copies, 'open_regular', forbid_rewrite)
    monkeypatch.setattr(engine, 'plan_transfer', lambda paths: pytest.fail('Backend totals should avoid a full FUSE scan'))
    size = sum(file.stat().st_size for file in folder.iterdir())
    job = engine.transfers.create([folder], target, 'keep', legacy_staging=stage, legacy_totals=(size, 3))
    run(engine, job)
    destination = target / folder.name
    assert (destination / 'a').stat().st_ino == inode
    assert all((destination / file.name).read_bytes() == file.read_bytes() for file in folder.iterdir())
    assert not stage.exists() and not engine.transfers.jobs()
    engine.undo()
    assert not destination.exists()


def test_legacy_data_mismatch_remains_unmodified_and_unpublished(fixture):
    engine, source, target = fixture
    folder = source / 'Weltreise'
    folder.mkdir()
    (folder / 'a').write_bytes(b'source')
    stage = target / '.OpenCommanderTransfer-legacy'
    payload = stage / 'payload'
    payload.mkdir(parents=True)
    (payload / 'a').write_bytes(b'wrong!')
    job = engine.transfers.create([folder], target, 'keep', legacy_staging=stage)
    with pytest.raises(SafetyError, match='Partial data mismatch'):
        run(engine, job)
    assert (payload / 'a').read_bytes() == b'wrong!'
    assert not (target / folder.name).exists()
    assert engine.transfers.get(job['id'])['status'] == 'blocked'


@pytest.mark.parametrize('condition', ['previous', 'symlink'])
def test_legacy_unknown_original_or_symlink_requires_inspection(fixture, condition):
    engine, source, target = fixture
    folder = source / 'Weltreise'
    folder.mkdir()
    (folder / 'a').write_bytes(b'a')
    stage = target / '.OpenCommanderTransfer-legacy'
    stage.mkdir()
    if condition == 'previous':
        (stage / 'payload').mkdir()
        (stage / 'previous').write_bytes(b'original')
    else:
        os.symlink(folder, stage / 'payload')
    job = engine.transfers.create([folder], target, 'keep', legacy_staging=stage)
    with pytest.raises(SafetyError, match='requires inspection'):
        run(engine, job)
    assert (folder / 'a').read_bytes() == b'a'
    assert not (target / folder.name).exists()
    if condition == 'previous':
        assert (stage / 'previous').read_bytes() == b'original'


def test_legacy_staging_must_be_on_exact_target_volume(fixture):
    engine, source, target = fixture
    file = source / 'a'
    file.write_bytes(b'a')
    with pytest.raises(ValueError, match='Invalid legacy'):
        engine.transfers.create([file], target, 'keep', legacy_staging=source / '.OpenCommanderTransfer-invalid')
    assert not engine.transfers.jobs()


def test_resumable_native_move_and_undo(fixture):
    engine, source, target = fixture
    file = source / 'move.bin'
    file.write_bytes(b'original')
    inode = file.stat().st_ino
    job = engine.transfers.create([file], target, 'keep', move=True)
    operation = run(engine, job)
    assert not file.exists() and (target / file.name).stat().st_ino == inode
    assert operation['label'] == 'move' and operation['records'][0]['kind'] == 'move'
    assert not engine.transfers.jobs()
    engine.undo(operation['id'])
    assert file.read_bytes() == b'original' and not (target / file.name).exists()


def force_cross_device(monkeypatch, source):
    import errno
    import opencommander.resumable_copy as copies
    rename = copies.rename_new
    def cross_device(src, dst):
        if Path(src) == source and not Path(dst).parent.name.startswith('.OpenCommanderMove-'):
            raise OSError(errno.EXDEV, 'cross device')
        return rename(src, dst)
    monkeypatch.setattr(copies, 'rename_new', cross_device)


def test_cross_device_move_pause_restart_and_undo(fixture, monkeypatch):
    engine, source, target = fixture
    file = source / 'move.bin'
    file.write_bytes(b'a' * 3 * 1024**2)
    force_cross_device(monkeypatch, file)
    job = engine.transfers.create([file], target, 'keep', move=True)
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    assert file.exists() and not (target / file.name).exists()
    resumed = FileEngine(engine.state_dir)
    operation = run(resumed, job)
    assert not file.exists() and (target / file.name).read_bytes() == b'a' * 3 * 1024**2
    assert not list(source.glob('.OpenCommanderMove-*'))
    resumed.undo(operation['id'])
    assert file.read_bytes() == b'a' * 3 * 1024**2


def test_move_source_changed_after_copy_is_retained(fixture, monkeypatch):
    engine, source, target = fixture
    file = source / 'move.bin'
    file.write_bytes(b'original')
    force_cross_device(monkeypatch, file)
    record = engine.record
    def changing_record(*args, **kwargs):
        record(*args, **kwargs)
        file.write_bytes(b'changed')
    monkeypatch.setattr(engine, 'record', changing_record)
    job = engine.transfers.create([file], target, 'keep', move=True)
    with pytest.raises(SafetyError, match='Changed source retained'):
        run(engine, job)
    assert file.read_bytes() == b'changed'
    assert (target / file.name).read_bytes() == b'original'
    assert engine.transfers.get(job['id'])['status'] == 'blocked'


@pytest.mark.skipif(os.name != 'nt', reason='Windows WebDAV cleanup retry')
@pytest.mark.parametrize('outcome', ['recover', 'destination-changed', 'unexpected-item', 'still-unavailable'])
def test_resumed_webdav_move_retries_only_its_verified_source_cleanup(fixture, monkeypatch, outcome):
    from opencommander import resumable_copy

    engine, source, target = fixture
    file = source / 'move.bin'
    file.write_bytes(b'original')
    force_cross_device(monkeypatch, file)
    job = engine.transfers.create([file], target, 'keep', move=True)
    original_remove = resumable_copy.remove_move_backup
    with monkeypatch.context() as disconnected:
        def lose_connection(*_args):
            raise OSError(0, 'Test connection unavailable', None, 53)

        disconnected.setattr(resumable_copy, 'remove_move_backup', lose_connection)
        with pytest.raises(OSError):
            run(engine, job)

    saved = engine.transfers.get(job['id'])
    backup = Path(saved['roots'][0]['source_backup'])
    destination = target / file.name
    assert saved['roots'][0]['status'] == 'cleanup'
    assert backup.read_bytes() == destination.read_bytes() == b'original'
    if outcome == 'unexpected-item':
        (backup.parent / 'independent.txt').write_bytes(b'preserve')
    exists = resumable_copy.exists
    observing_backup = False
    attempts = []

    def cached_view(path):
        if path == backup and not observing_backup:
            return False
        return exists(path)

    def refresh_after_delay(delay):
        nonlocal observing_backup
        attempts.append(delay)
        observing_backup = outcome != 'still-unavailable'
        if outcome == 'destination-changed':
            destination.write_bytes(b'independent change')

    resumed = FileEngine(engine.state_dir)
    monkeypatch.setattr(resumable_copy, 'exists', cached_view)
    monkeypatch.setattr(resumable_copy, 'native_webdav_stage', lambda path: path == backup)
    monkeypatch.setattr(resumed.cancel, 'wait', refresh_after_delay)
    assert resumable_copy.remove_move_backup is original_remove

    if outcome == 'recover':
        operation = run(resumed, job)
        assert attempts and operation['label'] == 'move'
        assert not backup.parent.exists() and not resumed.transfers.jobs()
        assert not file.exists() and destination.read_bytes() == b'original'
    else:
        message = {'destination-changed': 'Changed target', 'unexpected-item': 'WinError 145',
                   'still-unavailable': 'Source cleanup is still pending'}[outcome]
        with pytest.raises((OSError, SafetyError), match=message):
            run(resumed, job)
        assert backup.read_bytes() == b'original'
        assert resumed.transfers.get(job['id'])['roots'][0]['status'] == 'cleanup'
        if outcome == 'unexpected-item':
            assert not attempts and (backup.parent / 'independent.txt').read_bytes() == b'preserve'


@pytest.mark.parametrize('changed', [False, True])
def test_provider_move_cleanup_honors_versioned_content_proof(fixture, monkeypatch, changed):
    from opencommander import provider_mounts
    engine, source, target = fixture
    file = source / 'provider-move.bin'
    file.write_bytes(b'original')
    monkeypatch.setattr(provider_mounts, '_roots', {target})
    force_cross_device(monkeypatch, file)
    record = engine.record
    def capture_then_change(*args, **kwargs):
        record(*args, **kwargs)
        if changed:
            destination = target / file.name
            original = destination.stat()
            destination.write_bytes(b'modified')
            os.utime(destination, ns=(original.st_atime_ns, original.st_mtime_ns))
    monkeypatch.setattr(engine, 'record', capture_then_change)
    job = engine.transfers.create([file], target, 'keep', move=True)
    if changed:
        with pytest.raises(SafetyError, match='Changed target'):
            run(engine, job)
        saved = engine.transfers.get(job['id'])
        assert Path(saved['roots'][0]['source_backup']).read_bytes() == b'original'
        assert (target / file.name).read_bytes() == b'modified'
        assert saved['status'] == 'blocked'
    else:
        operation = run(engine, job)
        assert operation['records'][0]['snapshot_version'] == 2
        assert not file.exists() and (target / file.name).read_bytes() == b'original'
        assert not engine.transfers.jobs()
        FileEngine(engine.state_dir).undo(operation['id'])
        assert file.read_bytes() == b'original'


@pytest.mark.parametrize('changed', [False, True])
def test_published_move_retries_missing_history_proof(fixture, monkeypatch, changed):
    from opencommander import operations, provider_mounts

    engine, source, target = fixture
    file = source / 'retry.bin'
    file.write_bytes(b'original')
    destination = target / file.name
    destination.write_bytes(b'old target')
    monkeypatch.setattr(provider_mounts, '_roots', {target})
    if os.name == 'nt':
        from opencommander import windows_mounts

        def unavailable(_):
            raise TimeoutError('mount control unavailable')

        monkeypatch.setattr(windows_mounts, 'settle', unavailable)
    job = engine.transfers.create([file], target, 'replace', move=True)
    with monkeypatch.context() as temporary:
        temporary.setattr(operations, 'safe_snapshot', lambda *args, **kwargs: None)
        with pytest.raises(SafetyError, match='Unverifiable target'):
            run(engine, job)
    assert file.read_bytes() == b'original'
    assert destination.read_bytes() == b'original'
    operation_id = engine.history[0]['id']
    assert engine.history[0]['records'][0]['snapshot'] is None
    if changed:
        destination.write_bytes(b'modified')
    resumed = FileEngine(engine.state_dir)
    if changed:
        with pytest.raises(SafetyError):
            run(resumed, job)
        assert file.read_bytes() == b'original' and destination.read_bytes() == b'modified'
        return
    operation = run(resumed, job)
    assert operation['id'] == operation_id and len(operation['records']) == 1
    assert not file.exists() and not resumed.transfers.jobs()
    resumed.undo(operation_id)
    assert file.read_bytes() == b'original' and destination.read_bytes() == b'old target'


@pytest.mark.skipif(os.name != 'nt', reason='WinFsp recovery directory cache')
def test_move_cleanup_refreshes_provider_source_backup(fixture, monkeypatch):
    from opencommander import operations, provider_mounts, resumable_copy, windows_mounts

    engine, left, right = fixture
    source = left / 'original.bin'
    target = right / source.name
    backup = left / '.OpenCommanderMove-fixture' / source.name
    backup.parent.mkdir()
    target.write_bytes(b'original')
    backup.write_bytes(b'original')
    root = dict(source=str(source), target=str(target), source_backup=str(backup), status='cleanup', files=1)
    snapshot = resumable_copy.safe_snapshot
    record = dict(kind='move', destination=str(target), snapshot=snapshot(target))
    refreshed = set()

    def fingerprint_after_refresh(path, *args, **kwargs):
        if path == backup and path not in refreshed:
            return None
        return snapshot(path, *args, **kwargs)

    monkeypatch.setattr(provider_mounts, '_roots', {left})
    monkeypatch.setattr(windows_mounts, 'settle', refreshed.add)
    monkeypatch.setattr(operations, 'safe_snapshot', fingerprint_after_refresh)
    monkeypatch.setattr(resumable_copy, 'safe_snapshot', fingerprint_after_refresh)
    resumable_copy.finish_move(engine, {'roots': [root], 'conflict': 'keep'}, 0, root, {'records': [record]})

    assert refreshed == {backup}
    assert record['preserved_source_snapshot'] == snapshot(backup, ignore_inode=True)
    assert backup.read_bytes() == target.read_bytes() == b'original'
    assert not source.exists()


@pytest.mark.skipif(os.name != 'nt', reason='Windows Dropbox mount recovery')
@pytest.mark.parametrize('replace', [False, True])
@pytest.mark.parametrize('substitute', [None, 'different-id', 'different-checksum'])
def test_dropbox_move_binds_recovery_to_original_object(fixture, monkeypatch, replace, substitute):
    from hashlib import sha256
    from opencommander import cloud_trash, provider_mounts, resumable_copy, windows_mounts

    engine, left, right = fixture
    source, target = left / 'file.bin', right / 'file.bin'
    content = b'original Dropbox file'
    source.write_bytes(content)
    target.write_bytes(content)
    previous = right / '.OpenCommanderTransfer-proof' / 'previous'
    if replace:
        previous.parent.mkdir()
        previous.write_bytes(b'older Google Drive file')
    profiles = [{'kind': 'dropbox', 'root': str(left)}, {'kind': 'drive', 'root': str(right)}]
    conflict = 'replace' if replace else 'keep'
    job = engine.transfers.create([source], right, conflict, move=True, profiles=profiles)
    engine.transfers.checkpoint(job['id'], 0, '.', {
        'complete': True, 'source': resumable_copy.signature(source.stat()), 'digest': sha256(content).hexdigest(),
    })
    expected = dict(identity='dropbox-account', version=['dropbox-original', False], checksum='same-checksum')
    published = dict(identity='drive-account', version=['published', False], checksum='published-checksum')
    displaced = dict(identity='drive-account', version=['displaced', False], checksum='previous-checksum')
    root = dict(source=str(source), target=str(target), status='published', files=1,
                provider_publication=dict(target=published, previous=displaced if replace else None))
    operation = engine.begin('move')
    operation['records'].append(dict(kind='copy', source=str(source), destination=str(target),
                                     snapshot=resumable_copy.safe_snapshot(target),
                                     backup=str(previous) if replace else None, reverted=False))
    job.update(roots=[root], operation=operation['id'])
    engine.transfers.save(job)
    monkeypatch.setattr(provider_mounts, '_roots', {left, right})
    monkeypatch.setattr(windows_mounts, 'settle', lambda path: True)
    monkeypatch.setattr(cloud_trash, '_drive_history_main', lambda engine: object())
    wrong = substitute

    def provider_receipt(main, path, cancel, *, identity=None, directory=False):
        if path == target:
            return published
        if path == previous:
            return displaced
        if path.exists() and path.is_relative_to(left):
            assert identity in (None, expected['identity'])
            if path.parent.name.startswith('.OpenCommanderMove-'):
                if wrong == 'different-id':
                    return dict(expected, version=['identical-content-substitute', False])
                if wrong == 'different-checksum':
                    return dict(expected, checksum='changed-content')
            return expected
        return None

    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt', provider_receipt)
    monkeypatch.setattr(resumable_copy, 'safe_snapshot',
                        lambda *args, **kwargs: pytest.fail('Recovery must use its bound provider receipt'))
    if substitute:
        with pytest.raises(SafetyError, match='Dropbox recovery changed'):
            resumable_copy.finish_move(engine, job, 0, root, operation)
        assert not source.exists() and target.read_bytes() == content
        wrong = False
        engine = FileEngine(engine.state_dir)
        job = engine.transfers.get(job['id'])
        root, = job['roots']
        operation, = engine.history
    resumable_copy.finish_move(engine, job, 0, root, operation)
    record, = operation['records']
    backup = Path(record['source_backup'])
    assert record['provider_source_receipt'] == expected
    assert backup.read_bytes() == content and not source.exists()
    engine.transfers.delete(job['id'])
    wrong = substitute or 'different-id'
    with pytest.raises(SafetyError, match='source recovery changed'):
        FileEngine(engine.state_dir).undo(operation['id'])
    assert backup.read_bytes() == content and target.read_bytes() == content and not source.exists()
    wrong = False
    FileEngine(engine.state_dir).undo(operation['id'])
    assert source.read_bytes() == content
    if replace:
        assert target.read_bytes() == b'older Google Drive file'
    else:
        assert not target.exists()


@pytest.mark.parametrize('conflict', ['keep', 'replace'])
def test_provider_source_identity_survives_persistent_undo(fixture, monkeypatch, conflict):
    from opencommander import provider_mounts
    engine, source, target = fixture
    file = source / 'original.bin'
    file.write_bytes(b'provider original')
    inode = file.stat().st_ino
    (target / file.name).write_bytes(b'old target')
    monkeypatch.setattr(provider_mounts, '_roots', {source, target})
    force_cross_device(monkeypatch, file)
    job = engine.transfers.create([file], target, conflict, move=True)
    operation = run(engine, job)
    record = operation['records'][0]
    assert not file.exists()
    assert Path(record['source_backup']).stat().st_ino == inode
    assert not engine.transfers.jobs()
    FileEngine(engine.state_dir).undo(operation['id'])
    assert file.stat().st_ino == inode and file.read_bytes() == b'provider original'
    assert (target / file.name).read_bytes() == b'old target'


@pytest.mark.parametrize('after_restore', [False, True])
def test_provider_preserved_undo_resumes_after_target_is_parked(fixture, monkeypatch, after_restore):
    from opencommander import provider_mounts, operations
    engine, source, target = fixture
    file = source / 'original.bin'
    file.write_bytes(b'original')
    inode = file.stat().st_ino
    monkeypatch.setattr(provider_mounts, '_roots', {source, target})
    force_cross_device(monkeypatch, file)
    job = engine.transfers.create([file], target, 'keep', move=True)
    operation = run(engine, job)
    rename = operations.rename_new
    def interrupt_restore(origin, destination):
        if Path(destination) == file:
            if after_restore:
                rename(origin, destination)
            raise OSError('simulated interrupted undo')
        return rename(origin, destination)
    monkeypatch.setattr(operations, 'rename_new', interrupt_restore)
    with pytest.raises(OSError, match='interrupted undo'):
        engine.undo(operation['id'])
    assert file.exists() == after_restore and not (target / file.name).exists()
    monkeypatch.setattr(operations, 'rename_new', rename)
    FileEngine(engine.state_dir).undo(operation['id'])
    assert file.stat().st_ino == inode and file.read_bytes() == b'original'


def test_provider_preserved_source_rejects_changed_backup(fixture, monkeypatch):
    from opencommander import provider_mounts
    engine, source, target = fixture
    file = source / 'original.bin'
    file.write_bytes(b'original')
    monkeypatch.setattr(provider_mounts, '_roots', {source, target})
    force_cross_device(monkeypatch, file)
    job = engine.transfers.create([file], target, 'keep', move=True)
    operation = run(engine, job)
    backup = Path(operation['records'][0]['source_backup'])
    backup.write_bytes(b'changed')
    with pytest.raises(SafetyError, match='source recovery changed'):
        FileEngine(engine.state_dir).undo(operation['id'])
    assert not file.exists() and (target / file.name).read_bytes() == b'original'


@pytest.mark.parametrize('case', ['known-size', 'unknown-size', 'changed-backup', 'occupied-source'])
def test_discard_confirms_already_executed_provider_move(fixture, monkeypatch, case):
    from opencommander import cloud_trash, online_ui, resumable_copy

    engine, left, right = fixture
    source, target = left / 'file', right / 'file'
    source_backup = left / '.OpenCommanderMove-proof' / 'file'
    backup = right / '.OpenCommanderTransfer-proof' / 'previous'
    job = engine.transfers.create([source], right, 'replace', move=True)
    operation = engine.begin('move')
    operation['paused'] = True
    operation['error'] = 'interrupted'
    identity = {'source_backup': 'source-id', 'destination': 'target-id', 'backup': 'previous-id'}
    receipt = {key: {'identity': key, 'version': [item, False], 'checksum': item}
               for key, item in identity.items()}
    record = dict(kind='move', source=str(source), destination=str(target), backup=str(backup),
                  source_backup=str(source_backup), snapshot='target-snapshot',
                  preserved_source_snapshot='source-snapshot', provider_move_receipt=receipt, reverted=False)
    operation['records'].append(record)
    engine.save()
    paths = {source_backup: receipt['source_backup'], target: receipt['destination'], backup: receipt['backup']}
    if case == 'changed-backup':
        paths[backup] = dict(receipt['backup'], version=['replacement-id', False])
    elif case == 'occupied-source':
        paths[source] = receipt['source_backup']
    job.update(status='paused', manual_pause=True, operation=operation['id'],
               roots=[dict(status='cleanup', source=str(source), target=str(target),
                           source_backup=str(source_backup), backup=str(backup))],
               progress=dict(files_done=0, files_total=1, bytes_total=12 if case == 'known-size' else 0))
    engine.transfers.save(job)
    monkeypatch.setattr(cloud_trash, '_drive_history_main', lambda engine: object())
    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt',
                        lambda main, path, cancel, *, identity=None: paths.get(path))
    monkeypatch.setattr(online_ui, 'mount_profile', lambda *args: pytest.fail('No profile mounts requested'))
    metrics = []
    engine.metrics_report = metrics.append
    if case in ('changed-backup', 'occupied-source'):
        with pytest.raises(SafetyError, match='item changed|Original path is occupied'):
            resumable_copy.discard(engine, job['id'])
        blocked = engine.transfers.get(job['id'])
        assert blocked['status'] == 'blocked' and resumable_copy.has_pending_discard(blocked)
        assert operation['paused'] and operation['error'] == 'interrupted' and not metrics
        return

    assert resumable_copy.discard(engine, job['id']) == {'recovered_provider_move': True}
    assert not engine.transfers.jobs()
    persisted, = type(engine)(engine.state_dir).history
    assert persisted['id'] == operation['id'] and persisted['label'] == 'move' and persisted['records'] == [record]
    assert 'paused' not in persisted and 'error' not in persisted
    result, = metrics
    assert result['files_done'] == result['files_total'] == 1
    assert result['unknown_size'] == (case == 'unknown-size')
    assert result['bytes_done'] == result['bytes_total'] == job['progress']['bytes_total']


@pytest.mark.parametrize('interference', ['none', 'object-replaced', 'content-changed'])
def test_cancelled_published_cloud_folder_keeps_its_copy_intent(fixture, monkeypatch, interference):
    from hashlib import sha256
    from opencommander import cloud_trash, resumable_copy

    engine, left, right = fixture
    source, target = left / 'tree', right / 'tree'
    source.mkdir()
    target.mkdir()
    payload = b'a confirmed file'
    (source / 'proof').write_bytes(payload)
    (target / 'proof').write_bytes(payload)
    job = engine.transfers.create([source], right, 'keep', move=True)
    transfer = engine.begin('move')
    expected = {'identity': 'account', 'version': ['original-folder-id', True]}
    actual = dict(expected)
    job.update(operation=transfer['id'], roots=[dict(
        status='published', source=str(source), target=str(target), size=len(payload), files=1,
        staging=str(right / '.OpenCommanderTransfer-proof'), provider_publication={'target': expected, 'previous': None})])
    engine.transfers.save(job)
    engine.transfers.checkpoint(job['id'], 0, '.', {'complete': True, 'source': [stat.S_IFDIR, 0, 0], 'children': ['proof']})
    engine.transfers.checkpoint(job['id'], 0, 'proof', {'complete': True, 'source': [stat.S_IFREG, len(payload), 0],
                                                        'digest': sha256(payload).hexdigest()})
    monkeypatch.setattr(resumable_copy, 'mount_completed_provider_move', lambda *args: object())
    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt', lambda *args, **kwargs: actual)

    if interference == 'object-replaced':
        actual['version'] = ['different-folder-id', True]
    elif interference == 'content-changed':
        (target / 'proof').write_bytes(b'changed')

    if interference != 'none':
        with pytest.raises(SafetyError, match='Published cloud folder changed|Published target does not match'):
            discard(engine, job['id'])
        saved = type(engine)(engine.state_dir).transfers.get(job['id'])
        assert saved['status'] == 'blocked' and saved['discard_pending'] == 'provider-folder-publication'
        assert (source / 'proof').read_bytes() == payload
        assert not type(engine)(engine.state_dir).history
        actual.update(expected)
        (target / 'proof').write_bytes(payload)
        engine = type(engine)(engine.state_dir)
        result = resumable_copy.transfer(engine, job['id'])
    else:
        result = discard(engine, job['id'])

    assert result['retained_copy'] and not engine.transfers.jobs()
    operation, = type(engine)(engine.state_dir).history
    record, = operation['records']
    assert operation['id'] == transfer['id'] and operation['label'] == record['kind'] == 'copy'
    assert (source / 'proof').read_bytes() == (target / 'proof').read_bytes() == payload
    assert record['snapshot'] == resumable_copy.recorded_snapshot(record, target)


@pytest.mark.parametrize('restart_before_receipt', [False, True])
def test_published_cloud_replace_checks_previous_folder_identity(fixture, monkeypatch, restart_before_receipt):
    from hashlib import sha256
    from opencommander import cloud_trash, resumable_copy

    engine, left, right = fixture
    source, target = left / 'tree', right / 'tree'
    stage = right / '.OpenCommanderTransfer-proof'
    backup = stage / 'previous'
    for path in (source, target, backup):
        path.mkdir(parents=True)
    content = b'published payload'
    for path in (source, target):
        (path / 'new').write_bytes(content)
    previous = b'original target payload'
    (backup / 'old').write_bytes(previous)
    job = engine.transfers.create([source], right, 'replace', move=True)
    target_proof = {'identity': 'account', 'version': ['target-id', True]}
    old_proof = {'identity': 'account', 'version': ['previous-id', True]}
    job.update(roots=[dict(status='published', source=str(source), target=str(target),
                           staging=str(stage), provider_publication={'target': target_proof, 'previous': old_proof},
                           size=len(content), files=1)])
    engine.transfers.save(job)
    engine.transfers.checkpoint(job['id'], 0, '.', {
        'source': resumable_copy.signature(source.stat()), 'complete': True, 'children': ['new'],
    })
    engine.transfers.checkpoint(job['id'], 0, 'new', {
        'source': resumable_copy.signature((source / 'new').stat()), 'complete': True,
        'digest': sha256(content).hexdigest(),
    })
    receipts = {target: target_proof, backup: {'identity': 'account', 'version': ['substitute-id', True]}}
    monkeypatch.setattr(cloud_trash, '_drive_history_main', lambda *args: object())
    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt',
                        lambda main, path, *args, **kwargs: receipts.get(path))

    with pytest.raises(SafetyError, match='Published cloud folder changed'):
        discard(engine, job['id'])
    assert engine.transfers.get(job['id'])['discard_pending'] == 'provider-folder-publication'
    assert not engine.history and (backup / 'old').read_bytes() == previous
    assert (source / 'new').read_bytes() == (target / 'new').read_bytes() == content

    receipts[backup] = old_proof
    restarted = FileEngine(engine.state_dir)
    assert resumable_copy.transfer(restarted, job['id'])['retained_copy']
    operation, = restarted.history
    assert operation['label'] == 'copy'
    if restart_before_receipt:
        save = restarted._save

        def interrupt_receipt_write():
            if operation.get('undone'):
                raise OSError('simulated interruption while storing the undo receipt')
            save()

        monkeypatch.setattr(restarted, '_save', interrupt_receipt_write)
        with pytest.raises(OSError, match='undo receipt'):
            restarted.undo()
        restarted = FileEngine(engine.state_dir)
        pending, = restarted.history
        assert pending['id'] == operation['id'] and not pending['records']
        assert (target / 'old').read_bytes() == previous
    restarted.undo()
    assert (target / 'old').read_bytes() == previous
    assert (source / 'new').read_bytes() == content
    reopened = FileEngine(engine.state_dir)
    undone, = reopened.history
    assert undone['id'] == operation['id'] and undone['undone']
    assert undone['records'] == [dict(source=str(source), destination=str(target), kind='copy')]
    assert reopened.latest_undoable() is None
    reopened.undo(operation['id'])
    assert (target / 'old').read_bytes() == previous


@pytest.mark.skipif(os.name != 'nt', reason='Windows direct cloud queue')
def test_legacy_published_cloud_move_keeps_ambiguous_job_on_cancel(fixture):
    engine, left, right = fixture
    source, target = left / 'test.bin', right / 'test.bin'
    source.write_bytes(b'source')
    target.write_bytes(b'published')
    job = engine.transfers.create([source], right, 'keep', move=True,
                                  profiles=[{'kind': 'drive'}, {'kind': 'dropbox'}])
    stage = right / '.OpenCommanderTransfer-legacy'
    stage.mkdir()
    job['roots'] = [dict(status='published', source=str(source), target=str(target), staging=str(stage))]
    engine.transfers.save(job)

    with pytest.raises(SafetyError, match='Cloud move receipt unavailable'):
        discard(engine, job['id'])
    saved, = engine.transfers.jobs()
    assert saved['id'] == job['id'] and saved['discard_pending'] == 'provider-folder-publication'
    assert saved['status'] == 'blocked'
    assert not engine.history and stage.is_dir()
    assert source.read_bytes() == b'source' and target.read_bytes() == b'published'


@pytest.mark.parametrize('interference', ['missing-file', 'substituted-file', 'changed-backup'])
def test_cancelled_published_cloud_file_requires_original_receipts(fixture, monkeypatch, interference):
    from hashlib import sha256
    from opencommander import cloud_trash, resumable_copy

    engine, left, right = fixture
    source, target = left / 'file', right / 'file'
    stage = right / '.OpenCommanderTransfer-proof'
    backup = stage / 'previous'
    stage.mkdir()
    content, previous = b'published payload', b'original destination'
    source.write_bytes(content)
    target.write_bytes(content)
    backup.write_bytes(previous)
    job = engine.transfers.create([source], right, 'replace', move=True)
    target_proof = {'identity': 'account', 'version': ['file-id', False], 'checksum': 'source-proof'}
    old_proof = {'identity': 'account', 'version': ['backup-id', False], 'checksum': 'backup-proof'}
    job.update(roots=[dict(status='published', source=str(source), target=str(target),
                           backup=str(backup), staging=str(stage), size=len(content), files=1,
                           provider_publication={'target': target_proof, 'previous': old_proof})])
    engine.transfers.save(job)
    engine.transfers.checkpoint(job['id'], 0, '.', {
        'source': resumable_copy.signature(source.stat()), 'complete': True,
        'digest': sha256(content).hexdigest(),
    })
    receipts = {target: target_proof, backup: old_proof}
    if interference == 'missing-file':
        target.unlink()
        receipts.pop(target)
    elif interference == 'substituted-file':
        receipts[target] = dict(target_proof, version=['other-file-id', False])
    else:
        backup.write_bytes(b'changed backup')
        receipts[backup] = dict(old_proof, checksum='changed-proof')
    monkeypatch.setattr(cloud_trash, '_drive_history_main', lambda *args: object())
    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt',
                        lambda main, path, *args, **kwargs: receipts.get(path))

    with pytest.raises(SafetyError, match='Published cloud file changed'):
        discard(engine, job['id'])
    assert engine.transfers.get(job['id'])['discard_pending'] == 'provider-folder-publication'
    assert not engine.history and source.read_bytes() == content
    if interference == 'missing-file':
        assert not target.exists()
    if interference == 'changed-backup':
        assert backup.read_bytes() == b'changed backup'

    target.write_bytes(content)
    backup.write_bytes(previous)
    receipts.update({target: target_proof, backup: old_proof})
    restarted = FileEngine(engine.state_dir)
    assert resumable_copy.transfer(restarted, job['id'])['retained_copy']
    operation, = restarted.history
    assert operation['label'] == 'copy'
    restarted.undo()
    assert target.read_bytes() == previous and source.read_bytes() == content


def test_cloud_replace_can_resume_after_cancel_stops_before_publication(fixture, monkeypatch):
    from hashlib import sha256
    from opencommander import cloud_trash, resumable_copy

    engine, left, right = fixture
    source, target = left / 'tree', right / 'tree'
    stage = right / '.OpenCommanderTransfer-proof'
    staged, backup = stage / 'payload', stage / 'previous'
    for path in (source, staged, backup):
        path.mkdir(parents=True)
    content = b'new data'
    (source / 'new').write_bytes(content)
    (staged / 'new').write_bytes(content)
    (backup / 'old').write_bytes(b'previous data')
    job = engine.transfers.create([source], right, 'replace', move=True)
    target_proof = {'identity': 'account', 'version': ['staged-id', True]}
    old_proof = {'identity': 'account', 'version': ['previous-id', True]}
    proof = {'target': target_proof, 'previous': old_proof}
    job.update(roots=[dict(status='publishing', source=str(source), target=str(target),
                           staging=str(stage), provider_publication=proof)])
    engine.transfers.save(job)
    engine.transfers.checkpoint(job['id'], 0, '.', {
        'source': resumable_copy.signature(source.stat()), 'complete': True, 'children': ['new'],
    })
    engine.transfers.checkpoint(job['id'], 0, 'new', {
        'source': resumable_copy.signature((source / 'new').stat()), 'complete': True,
        'digest': sha256(content).hexdigest(),
    })
    receipts = {staged: target_proof, backup: old_proof}
    monkeypatch.setattr(cloud_trash, '_drive_history_main', lambda *args: object())
    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt',
                        lambda main, path, *args, **kwargs: receipts.get(path))

    with pytest.raises(SafetyError, match='Previous version backed up'):
        discard(engine, job['id'])
    blocked = engine.transfers.get(job['id'])
    assert blocked['status'] == 'blocked' and not resumable_copy.has_pending_discard(blocked)
    assert not engine.history and not target.exists()

    receipts[backup] = {'identity': 'account', 'version': ['unrelated-id', True]}
    assert not resumable_copy.resume_unfinished_cloud_replacement(engine, blocked, proof)
    assert not target.exists()
    receipts[backup] = old_proof

    assert resumable_copy.resume_unfinished_cloud_replacement(engine, blocked, proof)
    saved, = engine.transfers.jobs()
    assert saved['roots'][0]['status'] == 'published'
    assert saved['roots'][0]['backup'] == str(backup)
    assert not staged.exists()
    assert (target / 'new').read_bytes() == (source / 'new').read_bytes() == content
    assert (backup / 'old').read_bytes() == b'previous data'


def test_move_pause_during_source_cleanup_resumes_remaining_files(fixture, monkeypatch):
    import opencommander.resumable_copy as copies
    engine, source, target = fixture
    folder = source / 'folder'
    folder.mkdir()
    (folder / 'a').write_bytes(b'a')
    (folder / 'b').write_bytes(b'b')
    force_cross_device(monkeypatch, folder)
    remove = copies.remove_move_backup
    removed = []
    def pause_cleanup(current, job, index, path, origin):
        result = remove(current, job, index, path, origin)
        if path.name == 'a':
            removed.append(path.name)
            current.pause.set()
            current.cancel.set()
        return result
    monkeypatch.setattr(copies, 'remove_move_backup', pause_cleanup)
    job = engine.transfers.create([folder], target, 'keep', move=True)
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    assert saved['status'] == 'paused' and saved['roots'][0]['status'] == 'cleanup'
    backup = Path(saved['roots'][0]['source_backup'])
    assert (backup / 'b').read_bytes() == b'b'
    assert (target / 'folder' / 'a').read_bytes() == b'a'
    monkeypatch.setattr(copies, 'remove_move_backup', remove)
    resumed = FileEngine(engine.state_dir)
    operation = run(resumed, saved)
    assert not backup.parent.exists() and not resumed.transfers.jobs()
    resumed.undo(operation['id'])
    assert (folder / 'a').read_bytes() == b'a' and (folder / 'b').read_bytes() == b'b'


def test_independent_engines_serialize_shared_history(fixture):
    import concurrent.futures
    engine, source, target = fixture
    forks = [engine.fork() for _ in range(3)]
    files = []
    for index in range(4):
        file = source / str(index)
        file.write_bytes(bytes([index]) * 1024**2)
        files.append(file)
    jobs = [engine.transfers.create([file], target, 'keep') for file in files]
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(lambda pair: run(*pair), zip([engine]+forks, jobs)))
    restored = FileEngine(engine.state_dir)
    assert len(restored.history) == 4 and not restored.transfers.jobs()
    assert {operation['id'] for operation in restored.history} == {operation['id'] for operation in results}
    assert all((target / file.name).read_bytes() == file.read_bytes() for file in files)
    assert len({id(worker.cancel) for worker in [engine]+forks}) == 4


def test_rclone_resume_restarts_only_verified_partial_file(fixture, monkeypatch):
    from opencommander import provider_mounts
    engine, source, target = fixture
    folder = source / 'folder'
    folder.mkdir()
    (folder / 'a.txt').write_bytes(b'complete')
    (folder / 'b.bin').write_bytes(b'b' * 2 * 1024**2)
    job = engine.transfers.create([folder], target, 'keep')
    pause_after_block(engine, 'b.bin')
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    payload = Path(saved['roots'][0]['staging']) / 'payload'
    partial = payload / 'b.bin'
    assert (payload / 'a.txt').read_bytes() == b'complete'
    completed_identity = (payload / 'a.txt').stat().st_ino
    assert partial.stat().st_size == 1024**2
    monkeypatch.setattr(provider_mounts, 'rclone_mount', lambda path: (target, 'fixture'))
    partial.write_bytes(b'c' * 1024**2)
    with pytest.raises(SafetyError, match='Partial data mismatch'):
        run(FileEngine(engine.state_dir), saved)
    assert partial.read_bytes() == b'c' * 1024**2
    partial.write_bytes(b'b' * 1024**2)
    original_open = os.open
    writes = []
    write_mode = os.O_TRUNC | os.O_CREAT | os.O_EXCL

    def opening(path, flags, *args, **kwargs):
        if provider_mounts.mount_namespace_path(path).parent == payload and flags & os.O_WRONLY:
            writes.append((Path(path).name, flags & write_mode))
        return original_open(path, flags, *args, **kwargs)
    monkeypatch.setattr(os, 'open', opening)
    resumed = FileEngine(engine.state_dir)
    operation = run(resumed, saved)
    expected_mode = os.O_CREAT | os.O_EXCL if os.name == 'nt' else os.O_TRUNC
    assert writes == [('b.bin', expected_mode)]
    assert (target / 'folder' / 'a.txt').read_bytes() == b'complete'
    assert (target / 'folder' / 'a.txt').stat().st_ino == completed_identity
    assert (target / 'folder' / 'b.bin').read_bytes() == (folder / 'b.bin').read_bytes()
    assert any('Partial file restarted' in value for value in operation['warnings'])


@pytest.mark.skipif(os.name != 'nt', reason='Windows rclone staging behavior')
@pytest.mark.parametrize('damaged_upload', [False, True])
def test_windows_rclone_recreates_and_checks_verified_partial_before_publication(fixture, monkeypatch, damaged_upload):
    from opencommander import provider_mounts, resumable_copy, windows_mounts
    engine, source, target = fixture
    file = source / 'partial.bin'
    content = b'a' * 1024**2 + b'b' * 1024**2
    file.write_bytes(content)
    job = engine.transfers.create([file], target, 'keep')
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    payload = Path(saved['roots'][0]['staging']) / 'payload'
    previous_identity = payload.stat().st_ino
    monkeypatch.setattr(provider_mounts, 'rclone_mount', lambda path: (target, 'fixture'))
    original_open, original_unlink = resumable_copy.open_regular, Path.unlink
    verification_fd = None
    removed_verified_partial = False

    def opening(path, flags):
        nonlocal verification_fd
        fd = original_open(path, flags)
        if flags == os.O_RDONLY and provider_mounts.mount_namespace_path(path) == payload:
            verification_fd = fd
        return fd

    def unlink(path, *args, **kwargs):
        nonlocal removed_verified_partial
        if not removed_verified_partial and provider_mounts.mount_namespace_path(path) == payload:
            # WinFsp can replace the inode once the verification handle closes.
            assert verification_fd is not None
            assert os.fstat(verification_fd).st_ino == previous_identity
            removed_verified_partial = True
        return original_unlink(path, *args, **kwargs)

    monkeypatch.setattr(resumable_copy, 'open_regular', opening)
    monkeypatch.setattr(Path, 'unlink', unlink)

    def settle(path):
        if provider_mounts.mount_namespace_path(path) != payload:
            return
        assert path.read_bytes() == content
        assert path.stat().st_ino != previous_identity
        if damaged_upload:
            path.write_bytes(b'x' + content[1:])

    monkeypatch.setattr(windows_mounts, 'settle', settle)
    resumed = FileEngine(engine.state_dir)
    if damaged_upload:
        with pytest.raises(SafetyError, match='Restarted cloud staging'):
            run(resumed, saved)
        assert resumed.transfers.get(job['id'])['status'] == 'blocked'
        assert not (target / file.name).exists() and file.read_bytes() == content
    else:
        operation = run(resumed, saved)
        assert (target / file.name).read_bytes() == content
        assert any('Partial file restarted' in item for item in operation['warnings'])
    assert removed_verified_partial


@pytest.mark.parametrize('external_change', [False, True])
def test_portable_resume_refreshes_metadata_before_verifying_partial(fixture, monkeypatch, external_change):
    from opencommander import provider_mounts, windows_devices, resumable_copy
    engine, source, target = fixture
    item = source / 'paused.bin'
    item.write_bytes(b'p' * 2 * 1024**2)
    job = engine.transfers.create([item], target, 'keep')
    pause_after_block(engine, item.name)
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    partial = Path(saved['roots'][0]['staging']) / 'payload'
    prefix = partial.read_bytes()
    refreshed, descriptors = [], set()
    def refresh(path):
        if provider_mounts.mount_namespace_path(path) != partial:
            return  # The completed publication also refreshes its recovery proof.
        info = partial.stat()
        os.utime(partial, ns=(info.st_atime_ns, info.st_mtime_ns + 5_000_000_000))
        refreshed.append(path)
    monkeypatch.setattr(provider_mounts, 'portable', lambda path: target)
    monkeypatch.setattr(provider_mounts, 'rclone_mount', lambda path: (target, 'device'))
    monkeypatch.setattr(windows_devices, 'settle', refresh)
    original_open, original_fstat = resumable_copy.open_regular, os.fstat
    def opening(path, flags):
        fd = original_open(path, flags)
        if provider_mounts.mount_namespace_path(path) == partial and flags == os.O_RDONLY:
            assert refreshed, 'Refresh the device cache before opening the verification handle'
            descriptors.add(fd)
        return fd
    def fstat(fd):
        info = original_fstat(fd)
        if fd in descriptors:
            descriptors.remove(fd)
            if external_change:
                os.utime(partial, ns=(info.st_atime_ns, info.st_mtime_ns + 1_000_000_000))
        return info
    monkeypatch.setattr(resumable_copy, 'open_regular', opening)
    monkeypatch.setattr(os, 'fstat', fstat)
    if external_change:
        with pytest.raises(SafetyError, match='Partial copy changed'):
            run(FileEngine(engine.state_dir), saved)
        assert partial.read_bytes() == prefix
        assert not (target / item.name).exists()
    else:
        run(FileEngine(engine.state_dir), saved)
        assert (target / item.name).read_bytes() == item.read_bytes()


def test_error_resume_preserves_completed_progress_and_never_rewrites_finished_files(fixture, monkeypatch):
    import errno
    engine, source, target = fixture
    folder = source / 'journey'
    folder.mkdir()
    (folder / 'a.bin').write_bytes(b'a' * 2 * 1024**2)
    (folder / 'b.bin').write_bytes(b'b' * 2 * 1024**2)
    job = engine.transfers.create([folder], target, 'keep')
    original_open = os.open
    def fail_second(path, flags, *args, **kwargs):
        if Path(path).name == 'b.bin' and flags & os.O_WRONLY:
            raise OSError(errno.EIO, 'simulated provider write failure')
        return original_open(path, flags, *args, **kwargs)
    monkeypatch.setattr(os, 'open', fail_second)
    with pytest.raises(OSError, match='simulated provider'):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    assert saved['status'] == 'blocked'
    assert 'simulated provider' in saved['last_error']
    assert saved['progress']['bytes_done'] == 2 * 1024**2
    writes = []
    events = []
    from opencommander import resumable_copy
    original_digest = resumable_copy.digest_file
    def digest(*args, **kwargs):
        events.append(('verify', Path(args[1]).name))
        return original_digest(*args, **kwargs)
    monkeypatch.setattr(resumable_copy, 'digest_file', digest)
    def observe(path, flags, *args, **kwargs):
        if flags & os.O_WRONLY:
            writes.append(Path(path).name)
            events.append(('write', Path(path).name))
        return original_open(path, flags, *args, **kwargs)
    monkeypatch.setattr(os, 'open', observe)
    resumed = FileEngine(engine.state_dir)
    metrics = []
    resumed.metrics_report = metrics.append
    operation = run(resumed, saved)
    assert 'a.bin' not in writes and writes.count('b.bin') == 1
    assert events.index(('write', 'b.bin')) < events.index(('verify', 'a.bin'))
    assert metrics[0]['bytes_done'] == 2 * 1024**2
    assert metrics[0]['files_done'] == 1
    assert metrics[0]['bytes_resumed'] == 2 * 1024**2
    checking = [m for m in metrics if m['phase'] == 'resuming']
    assert any(m['resume_bytes_checked'] == 1024**2 for m in checking)
    assert any(m['resume_files_checked'] == 1 for m in checking)
    assert all(m['bytes_done'] >= 2 * 1024**2 for m in metrics)
    assert metrics[-1]['bytes_done'] == metrics[-1]['bytes_total'] == 4 * 1024**2
    assert metrics[-1]['files_done'] == metrics[-1]['files_total'] == 2
    assert len(operation['transfer_errors']) == 1
    assert 'simulated provider' in operation['transfer_errors'][0]['message']
    assert all((target / 'journey' / p.name).read_bytes() == p.read_bytes() for p in folder.iterdir())


def test_pause_during_resume_verification_keeps_saved_baseline(fixture):
    engine, source, target = fixture
    folder = source / 'journey'
    folder.mkdir()
    (folder / 'a.bin').write_bytes(b'a' * 3 * 1024**2)
    (folder / 'b.bin').write_bytes(b'b' * 2 * 1024**2)
    job = engine.transfers.create([folder], target, 'keep')
    pause_after_block(engine, 'b.bin')
    with pytest.raises(Cancelled):
        run(engine, job)
    resumed = FileEngine(engine.state_dir)
    def pause_check(value):
        if value.get('resume_bytes_checked', 0) >= 1024**2:
            resumed.pause.set()
            resumed.cancel.set()
    resumed.metrics_report = pause_check
    with pytest.raises(Cancelled):
        run(resumed, resumed.transfers.get(job['id']))
    saved = resumed.transfers.get(job['id'])
    assert saved['status'] == 'paused'
    assert saved['progress']['bytes_done'] == 5 * 1024**2
    assert saved['progress']['files_done'] == 2
    assert saved['progress']['resume_bytes_checked'] == 1024**2
    final = FileEngine(engine.state_dir)
    values = []
    final.metrics_report = values.append
    run(final, saved)
    assert values[0]['bytes_done'] == 5 * 1024**2
    assert values[-1]['bytes_done'] == 5 * 1024**2


def test_completed_checkpoint_tampering_is_still_detected(fixture):
    engine, source, target = fixture
    folder = source / 'journey'
    folder.mkdir()
    (folder / 'a.bin').write_bytes(b'a' * 1024)
    (folder / 'b.bin').write_bytes(b'b' * 2 * 1024**2)
    job = engine.transfers.create([folder], target, 'keep')
    pause_after_block(engine, 'b.bin')
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    finished = Path(saved['roots'][0]['staging']) / 'payload/a.bin'
    before = finished.stat()
    finished.write_bytes(b'x' * before.st_size)
    os.utime(finished, ns=(before.st_atime_ns, before.st_mtime_ns))
    with pytest.raises(SafetyError, match='Partial copy changed'):
        run(FileEngine(engine.state_dir), saved)
    assert not (target / 'journey').exists()


@pytest.mark.parametrize('kind', [
    'local', 'local_replaced', 'online',
    pytest.param('smb_source_missing', marks=pytest.mark.skipif(os.name != 'nt', reason='Windows SMB mapping')),
    pytest.param('smb_source_replaced', marks=pytest.mark.skipif(os.name != 'nt', reason='Windows SMB mapping')),
])
def test_unavailable_mount_does_not_erase_saved_progress(fixture, monkeypatch, kind):
    import opencommander.resumable_copy as copies
    engine, source, target = fixture
    file = source / 'a.bin'
    file.write_bytes(b'a' * 2 * 1024**2)
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    before = saved['progress'].copy()
    if kind == 'online':
        saved['guards'][0]['mount']={'root':str(source),'filesystem':'fuse.rclone','device':'fixture:'}
        engine.transfers.save(saved)
    if kind.startswith('smb_source'):
        saved['guards'][0]['mount'] = {'root': 'Y:\\', 'filesystem': 'smb', 'device': 'test-share'}
        engine.transfers.save(saved)
    mount = saved['guards'][0]['mount']
    replacement = dict(mount, device='replacement-volume') if kind.endswith('_replaced') else None
    monkeypatch.setattr(copies, 'mount_identity', lambda path: replacement if Path(path) == file else saved['guards'][1]['mount'])
    resumed = FileEngine(engine.state_dir)
    if kind == 'online':
        message = 'Reconnect the online drive'
    elif kind == 'smb_source_missing':
        message = 'SMB source unavailable'
    elif kind == 'smb_source_replaced':
        message = 'A different SMB source is connected'
    elif os.name == 'nt':
        message = 'A different drive is connected' if replacement else 'Drive missing or unavailable'
    else:
        message = 'Drive missing or replaced'
    with pytest.raises(SafetyError, match=message):
        run(resumed, saved)
    failed = resumed.transfers.get(job['id'])
    assert failed['progress'] == before
    assert failed['status'] == 'blocked'
    assert message in failed['last_error']


@pytest.mark.parametrize('proof', ['matching', 'different', 'unavailable'])
def test_saved_file_eio_uses_only_matching_remote_digest_without_rewriting(fixture, monkeypatch, proof):
    import errno
    import hashlib
    from opencommander import resumable_copy, cloud_verify
    engine, source, target = fixture
    file = target / 'saved.jpg'
    payload = b'previously completed bytes'
    file.write_bytes(payload)
    expected = hashlib.sha256(payload).hexdigest()
    engine.transfer_metrics = {'resume_bytes_checked': 10}
    def broken(*args, **kwargs):
        engine.transfer_metrics['resume_bytes_checked'] += 3
        raise OSError(errno.EIO, 'simulated FUSE read error')
    monkeypatch.setattr(resumable_copy, 'digest_file', broken)
    monkeypatch.setattr(cloud_verify, 'server_digest', lambda *a: expected if proof == 'matching' else '0' * 64 if proof == 'different' else None)
    if proof == 'matching':
        resumable_copy.verify_saved_file(engine, file, len(payload), expected)
        assert engine.transfer_metrics['resume_bytes_checked'] == 10 + len(payload)
        assert engine.transfer_metrics['verification_source'] == 'provider'
    else:
        with pytest.raises(SafetyError if proof == 'different' else OSError):
            resumable_copy.verify_saved_file(engine, file, len(payload), expected)
    assert file.read_bytes() == payload


def test_saved_file_permission_error_never_uses_remote_fallback(fixture, monkeypatch):
    import errno
    from opencommander import resumable_copy, cloud_verify
    engine, source, target = fixture
    file = target / 'saved.jpg';file.write_bytes(b'fixture')
    engine.transfer_metrics = {'resume_bytes_checked': 0}
    monkeypatch.setattr(resumable_copy, 'digest_file', lambda *a, **k: (_ for _ in ()).throw(OSError(errno.EACCES, 'permission denied')))
    calls = []
    monkeypatch.setattr(cloud_verify, 'server_digest', lambda *a: calls.append(a))
    with pytest.raises(OSError):
        resumable_copy.verify_saved_file(engine, file, 7, '0' * 64)
    assert not calls
