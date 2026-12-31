import errno
from pathlib import Path
import os
import stat
import sys
from types import SimpleNamespace
from zipfile import ZipFile

import pytest

from opencommander.operations import FileEngine, Cancelled, ConflictChanged, SafetyError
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


@pytest.mark.parametrize(('number', 'location', 'expected'), [
    (errno.EIO, 'online', 'transfer_error_remote_io'),
    (errno.EIO, None, 'transfer_error_remote_io'),
    (errno.EIO, 'local', None),
    (errno.ETIMEDOUT, 'online', 'transfer_error_connection'),
    (errno.ENOSPC, 'online', 'history_error_space'),
    (errno.EACCES, 'online', 'history_error_permission'),
])
def test_transfer_error_keeps_confirmed_causes_and_explains_remote_io(tmp_path, number, location, expected):
    from opencommander.resumable_copy import transfer_error_key

    root = tmp_path / 'online'
    job = {'guards': [{'path': str(root), 'mount': {'root': str(root), 'filesystem': 'fuse.rclone'}}]}
    error = OSError(number, 'synthetic copy failure', str(tmp_path / location / 'file.txt') if location else None)
    assert transfer_error_key(job, error) == expected


@pytest.mark.parametrize(('job', 'sizes', 'waits', 'valid'), [
    ({'archive': {'scope': {'kind': 'pcloud'}}}, [0, 0, 42], [.2, .4], True),
    ({'archive': {'scope': {'kind': 'pcloud'}}}, [0] * 6, [.2, .4, .8, 1.2, 2.4], False),
    ({'archive': {'scope': {'kind': 'pcloud', 'external_config': True}}}, [0], [], False),
    ({}, [0], [], False),
])
def test_only_managed_pcloud_zip_waits_for_matching_staging_size(fixture, monkeypatch, job, sizes, waits, valid):
    from opencommander.resumable_copy import verify_staging_size

    engine, _, _ = fixture
    observed_waits = []
    monkeypatch.setattr(engine.cancel, 'wait', observed_waits.append)
    samples = iter(sizes)
    staging = SimpleNamespace(lstat=lambda: SimpleNamespace(st_size=next(samples)))

    if valid:
        verify_staging_size(engine, job, staging, 42)
    else:
        with pytest.raises(SafetyError, match='Staged copy size does not match'):
            verify_staging_size(engine, job, staging, 42)
    assert observed_waits == waits


def test_pcloud_zip_staging_size_wait_is_cancelable(fixture, monkeypatch):
    from opencommander.resumable_copy import verify_staging_size

    engine, _, _ = fixture
    monkeypatch.setattr(engine.cancel, 'wait', lambda delay: engine.cancel.set())
    staging = SimpleNamespace(lstat=lambda: SimpleNamespace(st_size=0))
    with pytest.raises(Cancelled):
        verify_staging_size(engine, {'archive': {'scope': {'kind': 'pcloud'}}}, staging, 42)


@pytest.mark.parametrize('stale_size_persists', [False, True])
def test_pcloud_zip_staging_size_controls_durable_publication(fixture, monkeypatch, stale_size_persists):
    from opencommander import resumable_copy

    engine, source, destination = fixture
    prepared = source / 'prepared.zip'
    with ZipFile(prepared, 'w') as archive:
        archive.writestr('document.txt', 'prepared archive contents')
    payload = prepared.read_bytes()
    published = destination / prepared.name
    control = destination / 'control.txt'
    control.write_bytes(b'unchanged')
    job = engine.transfers.create([prepared], destination, 'keep')
    original_copy = engine.copy_file
    original_write = resumable_copy.write_rest
    original_lstat = Path.lstat
    stage = None
    stale_reports_left = 6 if stale_size_persists else 2

    def copy_as_prepared_archive(path, target):
        # Inject the upload's provider classification at the copy stage. The real
        # journal, staging bytes and publication all use the local test filesystem.
        active_job, _, _ = engine.resuming_copy
        active_job['archive'] = {'scope': {'kind': 'pcloud'}}
        try:
            return original_copy(path, target)
        finally:
            active_job.pop('archive')

    def remember_closed_stage(engine, inp, fd, name, target, digests):
        nonlocal stage
        original_write(engine, inp, fd, name, target, digests)
        stage = target
        assert stage.read_bytes() == payload

    def report_stale_size(path):
        nonlocal stale_reports_left
        info = original_lstat(path)
        if path != stage or not stale_reports_left:
            return info
        stale_reports_left -= 1
        values = list(info)
        values[stat.ST_SIZE] = 0
        return os.stat_result(values)

    with monkeypatch.context() as simulate:
        simulate.setattr(engine, 'copy_file', copy_as_prepared_archive)
        simulate.setattr(resumable_copy, 'write_rest', remember_closed_stage)
        simulate.setattr(Path, 'lstat', report_stale_size)
        simulate.setattr(engine.cancel, 'wait', lambda _: None)
        if stale_size_persists:
            with pytest.raises(SafetyError, match='Staged copy size does not match'):
                run(engine, job)
            assert not published.exists() and not engine.history
            assert stage.read_bytes() == payload
        else:
            run(engine, job)
        assert stale_reports_left == 0

    if stale_size_persists:
        engine = FileEngine(engine.state_dir)
        saved = engine.transfers.get(job['id'])
        assert saved['status'] == 'blocked'
        run(engine, saved)
    assert not engine.transfers.jobs()
    assert published.read_bytes() == payload
    assert len(engine.history) == 1
    engine.undo()
    assert not published.exists()
    assert prepared.read_bytes() == payload and control.read_bytes() == b'unchanged'


def test_durable_transfer_retains_typed_failure_after_successful_resume(fixture, monkeypatch):
    import errno

    engine, source, target = fixture
    first, second = source / 'first.txt', source / 'second.txt'
    for path in (first, second):
        path.write_text(path.name)
    job = engine.transfers.create([first, second], target, 'keep')
    original_copy = engine.copy_file

    def copy(path, destination):
        if path == second:
            raise OSError(errno.ENOSPC, 'fixture no space', str(destination))
        return original_copy(path, destination)

    monkeypatch.setattr(engine, 'copy_file', copy)
    with pytest.raises(OSError, match='fixture no space'):
        run(engine, job)
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    failure, = saved['errors']
    assert failure['key'] == 'history_error_space' and 'fixture no space' in failure['message']
    assert saved['status'] == 'blocked' and not (target / second.name).exists()
    first_id = (target / first.name).stat().st_ino
    result = run(reopened, saved)
    assert result['transfer_errors'] == [failure]
    assert len(result['records']) == 2 and not reopened.transfers.jobs()
    assert (target / first.name).stat().st_ino == first_id
    assert (target / second.name).read_bytes() == second.read_bytes()


def test_cancel_after_history_commit_finishes_card_once(fixture, monkeypatch):
    engine, source, target = fixture
    original = source / 'receipt.txt'
    original.write_bytes(b'published once')
    copied = target / original.name
    job = engine.transfers.create([original], target, 'keep')
    def interrupt(*args, **kwargs):
        raise SystemExit('closed before card commit')
    monkeypatch.setattr(engine.transfers, 'finish', interrupt)
    with pytest.raises(SystemExit, match='before card'):
        run(engine, job)
    identity = copied.stat()
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    assert saved['roots'][0]['status'] == 'done'
    assert not reopened.transfers.finished_cards()
    discard(reopened, job['id'])
    restored = FileEngine(engine.state_dir)
    card, = restored.transfers.finished_cards()
    assert card['status'] == 'complete'
    assert card['progress']['files_done'] == card['progress']['files_total'] == 1
    assert card['progress']['bytes_done'] == card['progress']['bytes_total'] == len(original.read_bytes())
    assert not restored.transfers.jobs()
    assert len(restored.history) == 1 and len(restored.history[0]['records']) == 1
    assert copied.stat().st_ino == identity.st_ino and copied.stat().st_ctime_ns == identity.st_ctime_ns
    assert copied.read_bytes() == original.read_bytes()
    restored.undo()
    assert not copied.exists() and original.read_bytes() == b'published once'


def test_finished_card_write_failure_leaves_recoverable_job_without_a_duplicate(fixture):
    from sqlite3 import IntegrityError

    engine, source, target = fixture
    original = source / 'receipt.txt'
    original.write_bytes(b'published once')
    copied = target / original.name
    store = engine.transfers
    job = store.create([original], target, 'keep')
    with store.connection() as db:
        db.execute("""CREATE TRIGGER refuse_finished BEFORE INSERT ON finished_cards
                      BEGIN SELECT RAISE(ABORT, 'test finished card write failure'); END""")
    with pytest.raises(IntegrityError, match='test finished card write failure'):
        run(engine, job)
    assert store.finished_cards() == []
    saved = store.get(job['id'])
    assert saved['status'] == 'blocked' and saved['roots'][0]['status'] == 'done'
    assert store.completed_totals(job['id']) == {0: [len(original.read_bytes()), 1]}
    assert copied.read_bytes() == original.read_bytes()

    with store.connection() as db:
        db.execute('DROP TRIGGER refuse_finished')
    reopened = FileEngine(engine.state_dir)
    run(reopened, saved)
    [card] = reopened.transfers.finished_cards()
    assert card['status'] == 'complete' and card['id'] == job['id']
    assert card['progress']['bytes_done'] == len(original.read_bytes())
    assert 'roots' not in card and 'guards' not in card
    assert not reopened.transfers.completed_totals(job['id']) and not reopened.transfers.jobs()
    assert list(target.iterdir()) == [copied] and len(reopened.history) == 1
    assert reopened.history[0]['records'][0]['destination'] == str(copied)
    reopened.transfers.forget_cards([job['id']])
    reopened.undo()
    assert not copied.exists() and original.read_bytes() == b'published once'


@pytest.mark.parametrize('changed', ['source', 'destination'])
def test_drop_job_rejects_replaced_endpoint_before_first_mutation(fixture, changed):
    from opencommander.transfer_store import capture_drop
    engine, source, target = fixture
    file = source / 'Proof.txt'
    file.write_text('original data')
    job = engine.transfers.create([file], target, 'replace', move=True, drop=capture_drop([file], target))
    if changed == 'source':
        file.rename(file.with_suffix('.original'))
        file.write_text('unrelated data')
    else:
        target.rename(target.with_name('previous-target'))
        target.mkdir()
        (target / file.name).write_text('unrelated data')
    reopened = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError, match='drag source or destination has changed'):
        run(reopened, job)
    assert reopened.transfers.get(job['id'])['status'] == 'blocked'
    assert not reopened.history and file.exists()
    if changed == 'destination':
        assert file.read_text() == 'original data'
        assert (target / file.name).read_text() == 'unrelated data'
    else:
        assert file.with_suffix('.original').read_text() == 'original data'
        assert file.read_text() == 'unrelated data'
        assert not list(target.iterdir())


def test_selection_binding_is_checked_again_before_publishing(fixture):
    from opencommander.transfer_store import capture_drop

    engine, source, target = fixture
    file = source / 'Proof.txt'
    file.write_bytes(b'selected bytes')
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]),
                                  drop=capture_drop([file], target, selection=True))
    moved_target = target.with_name('selected-target')
    original_report = engine.report_transfer

    def replace_folder(phase, *args):
        if phase == 'publishing':
            target.rename(moved_target)
            target.mkdir()
            (target / 'unrelated.txt').write_bytes(b'other folder')
        return original_report(phase, *args)

    engine.report_transfer = replace_folder
    with pytest.raises(SafetyError, match='transfer source or destination has changed'):
        run(engine, job)
    assert file.read_bytes() == b'selected bytes'
    assert {path.name: path.read_bytes() for path in target.iterdir()} == {'unrelated.txt': b'other folder'}
    saved = engine.transfers.get(job['id'])
    stage = moved_target / Path(saved['roots'][0]['staging']).name
    assert saved['status'] == 'blocked' and (stage / 'payload').read_bytes() == file.read_bytes()
    assert not engine.history


@pytest.mark.parametrize('changed_at', ['before_publish', 'during_backup'])
def test_replacement_preserves_a_destination_changed_after_approval(fixture, monkeypatch, changed_at):
    from opencommander import operations
    from opencommander.transfer_store import probe_conflicts

    engine, source, target = fixture
    file = source / 'Proof.txt'
    file.write_bytes(b'new upload')
    existing = target / file.name
    existing.write_bytes(b'approved file')
    proof = probe_conflicts(target, [file.name])[file.name]
    job = engine.transfers.create([file], target, 'keep', move=True, replacements={str(file): proof})
    original = operations.rename_new

    def change_target():
        existing.rename(source / 'Original.txt')
        existing.write_bytes(b'unrelated data')

    if changed_at == 'before_publish':
        change_target()
    else:
        def switch_during_backup(origin, destination):
            if origin == existing and destination.name == 'previous':
                change_target()
            original(origin, destination)
        monkeypatch.setattr(operations, 'rename_new', switch_during_backup)
    reopened = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError, match='Conflict destination changed'):
        run(reopened, job)
    saved = reopened.transfers.get(job['id'])
    assert saved['status'] == 'blocked' and saved['roots'][0]['status'] == 'copying'
    assert existing.read_bytes() == b'unrelated data' and file.read_bytes() == b'new upload'
    assert (source / 'Original.txt').read_bytes() == b'approved file' and not reopened.history
    discard(reopened, job['id'])
    assert not reopened.transfers.jobs() and list(target.iterdir()) == [existing]


def test_replacement_undo_validates_backup_before_touching_destination(fixture):
    from opencommander.transfer_store import probe_conflicts

    engine, source, target = fixture
    file = source / 'Proof.txt'
    file.write_bytes(b'replacement content')
    existing = target / file.name
    existing.write_bytes(b'previous content')
    proof = probe_conflicts(target, [file.name])[file.name]
    job = engine.transfers.create([file], target, 'keep', replacements={str(file): proof})
    operation = run(engine, job)
    [record] = operation['records']
    Path(record['backup']).write_bytes(b'modified backup content')
    with pytest.raises(SafetyError, match='replaced file changed'):
        FileEngine(engine.state_dir).undo()
    assert existing.read_bytes() == b'replacement content'
    assert Path(record['backup']).read_bytes() == b'modified backup content'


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


@pytest.mark.parametrize('interrupted', [False, True])
def test_keep_both_late_conflict_preserves_staging_and_undo(fixture, monkeypatch, interrupted):
    engine, source, target = fixture
    file = source / 'Bericht.txt'
    file.write_bytes(b'selected source')
    occupied = target / file.name
    occupied.write_bytes(b'already present')
    late = target / 'Bericht (2).txt'
    final = target / 'Bericht (3).txt'
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    publish = engine.publish
    staged_inodes = []
    expected_attempts = [late, final]
    writes = []
    engine.progress = lambda *args: writes.append(args)

    def conflict(payload, destination, replace=False, **options):
        assert destination == expected_attempts.pop(0) and not replace
        staged_inodes.append(payload.stat().st_ino)
        if destination == late:
            late.write_bytes(b'other application')
            if interrupted:
                raise KeyboardInterrupt('stop before recording the conflicting target')
        return publish(payload, destination, replace, **options)

    monkeypatch.setattr(engine, 'publish', conflict)
    if interrupted:
        with pytest.raises(KeyboardInterrupt):
            run(engine, job)
        assert engine.transfers.get(job['id'])['roots'][0]['status'] == 'publishing'
        engine = FileEngine(engine.state_dir)
        engine.progress = lambda *args: pytest.fail('A retry must reuse the complete copy')
    operation = run(engine, job)
    assert expected_attempts == ([final] if interrupted else [])
    assert len(writes) == 1
    assert set(staged_inodes) == {final.stat().st_ino}
    assert [record['destination'] for record in operation['records']] == [str(final)]
    assert final.read_bytes() == file.read_bytes() == b'selected source'
    assert not engine.transfers.jobs() and not list(target.glob('.OpenCommanderTransfer-*'))
    engine.undo(operation['id'])
    assert not final.exists()
    assert {path.name: path.read_bytes() for path in target.iterdir() if path.is_file()} == {
        occupied.name: b'already present', late.name: b'other application'}


def test_repeated_late_conflicts_leave_copy_ready_to_resume(fixture, monkeypatch):
    from opencommander.resumable_copy import LOCAL_NAME_ATTEMPTS

    engine, source, target = fixture
    file = source / 'Prüfung.txt'
    file.write_bytes(b'selected source')
    job = engine.transfers.create([file], target, 'keep')
    publish = engine.publish
    claims = []

    def claim_before_publish(payload, destination, replace=False, **options):
        with destination.open('xb') as contender:
            contender.write(b'other application')
        claims.append(destination)
        return publish(payload, destination, replace, **options)

    monkeypatch.setattr(engine, 'publish', claim_before_publish)
    with pytest.raises(ConflictChanged, match='name is already in use'):
        run(engine, job)
    assert len(set(claims)) == LOCAL_NAME_ATTEMPTS and not engine.history
    saved = engine.transfers.get(job['id'])
    assert saved['roots'][0]['status'] == 'copying'
    retry = FileEngine(engine.state_dir)
    retry.progress = lambda *args: pytest.fail('The saved copy must be reused')
    operation = run(retry, saved)
    [record] = operation['records']
    assert Path(record['destination']).read_bytes() == file.read_bytes() == b'selected source'
    assert all(contender.read_bytes() == b'other application' for contender in claims)


@pytest.mark.parametrize('legacy', [False, True])
def test_keep_both_at_component_limit_preserves_extension_and_originals(fixture, monkeypatch, legacy):
    from opencommander import platform_support
    from opencommander.platform_support import native_path

    engine, source, target = fixture
    limit = 255
    if os.name == 'nt':
        # Keep the fixture below the interpreter's MAX_PATH setting. The
        # packaged app declares longPathAware separately.
        limit = 64
        monkeypatch.setattr(platform_support, 'local_component_budget', lambda *_: (limit, True))
    name = 'a' * (limit - len('.txt')) + '.txt'
    file = source / name
    existing = target / name
    native_path(file).write_bytes(b'source content')
    native_path(existing).write_bytes(b'original destination')
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    if legacy:
        job.pop('component_budget')
        engine.transfers.save(job)
        engine = FileEngine(engine.state_dir)

    operation = run(engine, job)
    [record] = operation['records']
    copy = Path(record['destination'])
    assert copy.name == 'a' * (limit - len(' (2).txt')) + ' (2).txt'
    assert native_path(copy).read_bytes() == native_path(file).read_bytes() == b'source content'
    assert native_path(existing).read_bytes() == b'original destination'
    engine.undo(operation['id'])
    assert not native_path(copy).exists()
    assert native_path(existing).read_bytes() == b'original destination'


def test_same_volume_move_keeps_the_late_conflict_and_is_undoable(fixture, monkeypatch):
    from opencommander import resumable_copy

    engine, source, target = fixture
    folder = source / 'Fotos'
    folder.mkdir()
    (folder / 'Test.txt').write_bytes(b'move this')
    job = engine.transfers.create([folder], target, 'keep', guards_for([folder, target]), move=True)
    existing = target / folder.name
    rename = resumable_copy.rename_new

    def claim_before_rename(origin, destination):
        if origin == folder and destination == existing:
            existing.mkdir()
            (existing / 'Fremd.txt').write_bytes(b'other application')
        return rename(origin, destination)

    monkeypatch.setattr(resumable_copy, 'rename_new', claim_before_rename)
    operation = run(engine, job)
    moved = target / 'Fotos (2)'
    assert not folder.exists() and (moved / 'Test.txt').read_bytes() == b'move this'
    engine.undo(operation['id'])
    assert not moved.exists() and (folder / 'Test.txt').read_bytes() == b'move this'
    assert (existing / 'Fremd.txt').read_bytes() == b'other application'


def pause_after_block(engine, name=None):
    def progress(count, current):
        if name is None or current == name:
            engine.pause.set()
            engine.cancel.set()
    engine.progress = progress


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux online download staging')
@pytest.mark.parametrize('cancel', [False, True], ids=['resume', 'cancel'])
def test_cloud_download_reopens_staged_bytes_after_pause(fixture, monkeypatch, cancel):
    from opencommander import cloud_read, cloud_trash, resumable_copy

    engine, source, target = fixture
    item = source / 'download.bin'
    contents = b'A' * 1024**2 + b'B' * 1024**2
    item.write_bytes(contents)
    provider = dict(Name=item.name, Path=item.name, ID='qa-download', IsDir=False, Size=len(contents))
    version = dict(scope={'kind': 'onedrive'}, external=False, relative=item.name,
                   stamp=list(cloud_trash.selection_stamp('synthetic', provider)))
    job = engine.transfers.create([item], target, 'keep', cloud_sources={str(item): version})
    monkeypatch.setattr(cloud_read, 'verify_transfer', lambda *args: None)
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    assert not (target / item.name).exists()
    assert not any(row.get('records') for row in engine.history)
    directory = resumable_copy.download_directory(engine, job)
    cached, = directory.iterdir()
    assert cached.read_bytes() == contents

    opened = resumable_copy.open_regular

    def track_read(path, flags):
        assert path != item, 'resume reopened the provider content'
        return opened(path, flags)

    monkeypatch.setattr(resumable_copy, 'open_regular', track_read)
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    assert saved['status'] == 'paused'
    if cancel:
        discard(reopened, job['id'])
        assert not (target / item.name).exists()
    else:
        run(reopened, saved)
        assert (target / item.name).read_bytes() == contents
        assert len(reopened.history) == 1
    assert item.read_bytes() == contents
    assert not directory.exists()


@pytest.fixture
def ntfs_mount(fixture, monkeypatch):
    """Simulate Linux replacing or renumbering a mounted NTFS partition."""
    if os.name == 'nt':
        pytest.skip('Linux mount table and udev fixture')
    _, _, target = fixture
    disk = dict(uuid='4A12087CDC09B4FE', partition='part-fixture', name='sdb1', mounted=True)
    real_read, real_stat = Path.read_text, Path.stat

    def read(path, *args, **kwargs):
        if path == Path('/proc/self/mountinfo'):
            contents = '1 0 8:0 / / rw - ext4 /dev/fixture-root rw\n'
            if disk['mounted']:
                contents += f'2 1 0:50 / {target} rw - fuseblk /dev/{disk["name"]} rw\n'
            return contents
        if path == Path('/run/udev/data/b8:1'):
            return f'E:ID_FS_UUID={disk["uuid"]}\nE:ID_PART_ENTRY_UUID={disk["partition"]}\n'
        return real_read(path, *args, **kwargs)

    def stat_device(path, *args, **kwargs):
        if path == Path('/dev') / disk['name']:
            return SimpleNamespace(st_mode=stat.S_IFBLK, st_rdev=os.makedev(8, 1))
        return real_stat(path, *args, **kwargs)

    monkeypatch.setattr(Path, 'read_text', read)
    monkeypatch.setattr(Path, 'stat', stat_device)
    return disk


def test_resume_and_discard_protect_replacement_ntfs_volume(fixture, ntfs_mount, monkeypatch):
    from opencommander import transfer_store

    engine, source, target = fixture
    file = source / 'saved.bin'
    file.write_bytes(b'a' * 1024**2 + b'b' * 1024**2)
    binding = transfer_store.capture_drop([file], target, selection=True)
    identity = transfer_store.drop_identity
    def remounted(path, *, directory):
        result = identity(path, directory=directory)
        if path == target and ntfs_mount['name'] == 'sdz1':
            result[0] += 1
        return result
    monkeypatch.setattr(transfer_store, 'drop_identity', remounted)
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]), drop=binding)
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    paused = engine.transfers.get(job['id'])
    stage_name = Path(paused['roots'][0]['staging']).name

    recorded_disk = dict(ntfs_mount)
    previous = target.rename(target.with_name('original-volume'))
    target.mkdir()
    existing = target / file.name
    existing.write_bytes(b'existing file on replacement disk')
    fake_stage = target / stage_name
    fake_stage.mkdir()
    (fake_stage / 'payload').write_bytes(b'unrelated contents')
    # Both the mountpoint and the /dev/sdb1 name are reused.
    ntfs_mount.update(uuid='FA2AA0089D162433', partition='other-partition')
    resumed = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError, match='Drive missing or replaced'):
        run(resumed, job)
    with pytest.raises(SafetyError, match='Reconnect destination'):
        discard(resumed, job['id'])
    assert resumed.transfers.get(job['id'])['status'] == 'blocked'
    assert existing.read_bytes() == b'existing file on replacement disk'
    assert (fake_stage / 'payload').read_bytes() == b'unrelated contents'
    assert (previous / stage_name / 'payload').read_bytes() == b'a' * 1024**2

    replacement = target.rename(target.with_name('replacement-volume'))
    previous.rename(target)
    ntfs_mount.update(recorded_disk, name='sdz1')
    run(resumed, job)
    assert (target / file.name).read_bytes() == file.read_bytes()
    assert list(target.iterdir()) == [target / file.name]
    assert (replacement / file.name).read_bytes() == b'existing file on replacement disk'
    assert not resumed.transfers.jobs()


def test_ntfs_removed_after_copy_stops_before_publication(fixture, ntfs_mount):
    engine, source, target = fixture
    file = source / 'proof.txt'
    file.write_bytes(b'publish only on the selected disk')
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    original_report = engine.report_transfer

    def disconnected(phase, *args):
        if phase == 'publishing':
            ntfs_mount['mounted'] = False
        return original_report(phase, *args)

    engine.report_transfer = disconnected
    with pytest.raises(SafetyError, match='Drive missing or replaced'):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    assert saved['status'] == 'blocked'
    assert saved['roots'][0]['status'] == 'copying'
    assert not (target / file.name).exists()
    assert (Path(saved['roots'][0]['staging']) / 'payload').read_bytes() == file.read_bytes()


def test_ntfs_removed_during_move_keeps_source_recovery(fixture, ntfs_mount, monkeypatch):
    import errno
    from opencommander import resumable_copy

    engine, source, target = fixture
    file = source / 'proof.txt'
    original_bytes = b'recoverable original'
    file.write_bytes(original_bytes)
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]), move=True)
    original_report = engine.report_transfer
    original_rename = resumable_copy.rename_new

    def rename(origin, destination):
        if origin == file and destination == target / file.name:
            raise OSError(errno.EXDEV, 'separate source and target disks')
        return original_rename(origin, destination)

    def disconnected(phase, *args):
        if phase == 'cleanup':
            ntfs_mount['mounted'] = False
        return original_report(phase, *args)

    monkeypatch.setattr(resumable_copy, 'rename_new', rename)
    engine.report_transfer = disconnected
    with pytest.raises(SafetyError, match='Drive missing or replaced'):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    root = saved['roots'][0]
    backup = Path(root['source_backup'])
    assert saved['status'] == 'blocked' and root['status'] == 'cleanup'
    assert backup.read_bytes() == (target / file.name).read_bytes() == original_bytes

    ntfs_mount['mounted'] = True
    resumed = FileEngine(engine.state_dir)
    run(resumed, job)
    assert not backup.exists()
    resumed.undo()
    assert file.read_bytes() == original_bytes
    assert not (target / file.name).exists()


def test_legacy_mount_guard_remains_readable_with_new_volume_metadata(fixture, ntfs_mount):
    from opencommander.transfer_store import mount_identity, same_volume

    _, _, target = fixture
    current = mount_identity(target)
    legacy = {key: current[key] for key in ('root', 'filesystem', 'device')}
    assert 'volume' in current and same_volume(legacy, current)
    assert not same_volume(current, legacy)
    ntfs_mount['name'] = 'sdz1'
    assert not same_volume(legacy, mount_identity(target))
    assert same_volume(current, mount_identity(target))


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


def test_discard_paused_copy_after_reconnecting_same_webdav_profile(fixture, monkeypatch):
    from opencommander import resumable_copy, server_connections, transfer_store

    engine, source, target = fixture
    original = source / 'copy.bin'
    original.write_bytes(b'a' * 2 * 1024**2)
    control = target / 'keep.txt'
    control.write_bytes(b'unrelated synthetic destination file')
    identifier = 'oc_' + 'a' * 32
    section, _ = server_connections.webdav_settings('https://nas.example.org/folder/', 'qa', 'password')
    expected_device = server_connections.webdav_device(identifier, section)
    current = dict(root=str(target), filesystem='fuse.rclone', device=expected_device)

    def mount_identity(path):
        return (current.copy() or None) if Path(path) == target else None

    monkeypatch.setattr(transfer_store, 'mount_identity', mount_identity)
    monkeypatch.setattr(resumable_copy, 'mount_identity', mount_identity)
    job = engine.transfers.create([original], target, 'keep', guards_for([original, target]))
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    stage = Path(saved['roots'][0]['staging'])
    partial = (stage / 'payload').read_bytes()
    assert 0 < len(partial) < original.stat().st_size

    expected = current.copy()
    current.clear()
    reopened = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError, match='Reconnect destination'):
        discard(reopened, job['id'])
    assert reopened.transfers.get(job['id'])['status'] == 'blocked'
    assert (stage / 'payload').read_bytes() == partial

    current.update(expected, device=server_connections.webdav_device(identifier, dict(section, user='other')))
    with pytest.raises(SafetyError, match='Reconnect destination'):
        discard(reopened, job['id'])
    assert (stage / 'payload').read_bytes() == partial

    current.update(expected)
    discard(reopened, job['id'])
    assert not reopened.transfers.jobs()
    assert [card['status'] for card in reopened.transfers.finished_cards()] == ['cancelled']
    assert list(target.iterdir()) == [control]
    assert control.read_bytes() == b'unrelated synthetic destination file'
    assert original.read_bytes() == b'a' * 2 * 1024**2


@pytest.mark.parametrize('change', ['source', 'partial', 'mount'])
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
    elif change == 'partial':
        payload.write_bytes(b'wrong data')
    else:
        import opencommander.resumable_copy as copies
        monkeypatch.setattr(copies, 'mount_identity', lambda path: None)
    resumed = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError):
        run(resumed, saved)
    assert resumed.transfers.get(job['id'])['status'] == 'blocked'
    assert payload.exists() and not (target / file.name).exists()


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


@pytest.mark.parametrize('change', ['none', 'root_removed', 'child_removed', 'directory_time'])
def test_published_copy_resumes_without_recreating_or_repairing_target(fixture, monkeypatch, change):
    import shutil

    engine, source, directory = fixture
    folder = source / 'Photos'
    folder.mkdir()
    (folder / 'Empty').mkdir()
    (folder / 'Proof.txt').write_bytes(b'only this data')
    job = engine.transfers.create([folder], directory, 'keep', guards_for([folder, directory]))

    def pause_history(*args, **kwargs):
        engine.pause.set()
        raise Cancelled()

    monkeypatch.setattr(engine, 'record', pause_history)
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    assert saved['roots'][0]['status'] == 'published'
    target = directory / folder.name
    child = target / 'Empty'
    if change == 'root_removed':
        shutil.rmtree(target)
    elif change == 'child_removed':
        child.rmdir()
    elif change == 'directory_time':
        before = child.stat()
        os.utime(child, ns=(before.st_atime_ns, before.st_mtime_ns - 60_000_000_000))
    def target_state():
        return (target.exists(), child.exists(), child.stat().st_mtime_ns if child.exists() else None,
                (target / 'Proof.txt').read_bytes() if target.exists() else None)

    before = target_state()
    resumed = FileEngine(engine.state_dir)

    def fail_write(*args, **kwargs):
        pytest.fail('Recovery must not write to an already published destination')

    monkeypatch.setattr(resumed, 'copy_metadata', fail_write)
    monkeypatch.setattr(resumed, 'publish', fail_write)
    if change == 'none':
        operation = run(resumed, saved)
        assert not resumed.transfers.jobs() and len(operation['records']) == 1
    else:
        with pytest.raises(SafetyError, match='Published copy changed'):
            run(resumed, saved)
        assert resumed.transfers.get(job['id'])['status'] == 'blocked'
        assert not resumed.history
    assert target_state() == before
    assert (folder / 'Proof.txt').read_bytes() == b'only this data'
    if change == 'none':
        resumed.undo(operation['id'])
        assert not target.exists()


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


def test_checkpoint_store_private_and_corruption_is_preserved(fixture):
    engine, source, target = fixture
    path = engine.transfers.path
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


def interrupt_after_publication(engine, job, phase='new'):
    import subprocess
    import sys

    code = '''import os
import sys
from opencommander.operations import FileEngine
from opencommander import operations
engine = FileEngine(sys.argv[1])
job = engine.transfers.get(sys.argv[2])
phase = sys.argv[3]
publish = engine.publish
rename = operations.rename_new
save = engine.transfers.save
def exit_after_rename(*args, **kwargs):
    publish(*args, **kwargs)
    os._exit(53)
def exit_after_backup(source, destination):
    rename(source, destination)
    if destination.name == 'previous':
        os._exit(53)
def exit_after_approval(job):
    save(job)
    for root in job.get('roots', []):
        if root['status'] == 'publishing' and (root.get('publication_receipt') or {}).get('previous'):
            os._exit(53)
if phase == 'approved':
    engine.transfers.save = exit_after_approval
elif phase == 'previous':
    operations.rename_new = exit_after_backup
else:
    engine.publish = exit_after_rename
engine.transfer(job['sources'], job['directory'], False, job['conflict'], job['id'])
'''
    env = dict(os.environ, PYTHONPATH=str(Path(__file__).resolve().parents[1]))
    result = subprocess.run([sys.executable, '-c', code, str(engine.state_dir), job['id'], phase],
                            capture_output=True, text=True, env=env, timeout=10)
    assert result.returncode == 53, result.stderr


@pytest.mark.parametrize('changed', [None, 'replacement', 'contents'])
def test_local_copy_recovers_after_process_exits_between_rename_and_checkpoint(fixture, monkeypatch, changed):
    import shutil
    from opencommander import resumable_copy

    engine, source, target = fixture
    file = source / 'Prüfung.txt'
    file.write_bytes(b'first version')
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    interrupt_after_publication(engine, job)
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    [root] = saved['roots']
    stage = Path(root['staging'])
    final = target / file.name
    assert root['status'] == 'publishing'
    assert final.read_bytes() == b'first version'
    assert (stage / resumable_copy.PUBLICATION_LINK).samefile(final)
    assert not (stage / 'payload').exists()
    original_inode = final.stat().st_ino
    if changed == 'replacement':
        final.unlink()
        shutil.copy2(stage / resumable_copy.PUBLICATION_LINK, final)
    elif changed == 'contents':
        original = final.stat()
        final.write_bytes(b'other version')
        os.utime(final, ns=(original.st_atime_ns, original.st_mtime_ns))
    file.write_bytes(b'source edited after publication')

    def reject_republish(*args, **kwargs):
        pytest.fail('Recovery must not publish the same file again')

    monkeypatch.setattr(reopened, 'publish', reject_republish)
    if changed:
        with pytest.raises(SafetyError, match='(Inspect interrupted publication|Published copy changed)'):
            run(reopened, saved)
        assert reopened.transfers.get(job['id'])['status'] == 'blocked'
        assert not reopened.history
        assert stage.is_dir()
        assert final.read_bytes() == (b'other version' if changed == 'contents' else b'first version')
    else:
        operation = run(reopened, saved)
        assert len(operation['records']) == 1
        assert final.stat().st_ino == original_inode
        assert final.read_bytes() == b'first version'
        assert not stage.exists() and not reopened.transfers.jobs()
        reopened.undo(operation['id'])
        assert not final.exists()
    assert not (target / 'Prüfung (2).txt').exists()
    assert file.read_bytes() == b'source edited after publication'


@pytest.mark.parametrize('changed', [None, 'empty', 'replacement', 'contents', 'missing',
                                     'new_creation_time', 'undo_new_creation_time'])
def test_folder_copy_recovers_after_process_exits_between_rename_and_checkpoint(fixture, monkeypatch, changed):
    import shutil
    from opencommander import operations, resumable_copy

    engine, source, target = fixture
    if resumable_copy.publication_identity(target) is None:
        pytest.skip('This filesystem does not report directory creation time')
    folder = source / 'Prüfung'
    folder.mkdir()
    file = folder / 'Unterordner' / 'Proof.txt'
    if changed != 'empty':
        file.parent.mkdir()
        file.write_bytes(b'first version')
    job = engine.transfers.create([folder], target, 'keep', guards_for([folder, target]))
    interrupt_after_publication(engine, job)
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    [root] = saved['roots']
    stage = Path(root['staging'])
    final = target / folder.name
    copied = final / file.relative_to(folder)
    assert root['status'] == 'publishing' and list(stage.iterdir()) == []
    original = root['publication_receipt']['identity']
    assert resumable_copy.publication_identity(final) == original
    if changed == 'replacement':
        final.rename(final.with_name('original-copy'))
        shutil.copytree(final.with_name('original-copy'), final)
    elif changed == 'contents':
        stamp = copied.stat()
        copied.write_bytes(b'other version')
        os.utime(copied, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
    elif changed == 'missing':
        final.rename(final.with_name('original-copy'))
    elif changed == 'new_creation_time':
        # Simulate the same device and recycled inode with a later creation time.
        monkeypatch.setattr(resumable_copy, 'publication_identity', lambda _path: [*original[:2], original[2] + 1])
    if file.exists():
        file.write_bytes(b'source edited')

    def reject_republish(*_args, **_kwargs):
        pytest.fail('Recovery must not create or publish another folder')

    monkeypatch.setattr(reopened, 'publish', reject_republish)
    if changed in (None, 'empty', 'undo_new_creation_time'):
        operation = run(reopened, saved)
        assert len(reopened.history) == len(operation['records']) == 1
        assert operation['records'][0]['publication_identity'] == original
        assert not stage.exists() and not reopened.transfers.jobs()
        if changed == 'empty':
            assert list(final.iterdir()) == []
        else:
            assert copied.read_bytes() == b'first version'
        if changed == 'undo_new_creation_time':
            monkeypatch.setattr(operations, 'publication_identity', lambda _path: [*original[:2], original[2] + 1])
            with pytest.raises(operations.UndoConflict) as conflict:
                reopened.undo(operation['id'])
            assert conflict.value.key == 'undo_target_changed'
            assert copied.read_bytes() == b'first version'
        else:
            reopened.undo(operation['id'])
            assert not final.exists()
    else:
        with pytest.raises(SafetyError, match='(Inspect interrupted publication|Published copy changed)'):
            run(reopened, saved)
        assert reopened.transfers.get(job['id'])['status'] == 'blocked'
        assert not reopened.history and stage.is_dir()
        if changed == 'missing':
            assert not final.exists()
        else:
            assert copied.read_bytes() == (b'other version' if changed == 'contents' else b'first version')
    assert folder.exists() and not (target / 'Prüfung (2)').exists()
    if changed != 'empty':
        assert file.read_bytes() == b'source edited'


@pytest.mark.parametrize('phase, folder, move, changed', [
    ('approved', False, False, None),
    ('previous', False, False, None),
    ('new', False, False, None),
    ('previous', True, False, None),
    ('new', True, True, None),
    ('approved', False, False, 'original'),
    ('previous', False, False, 'backup'),
    ('previous', True, False, 'staged'),
    ('previous', False, True, 'occupied'),
    ('new', False, True, 'new'),
    ('approved', False, False, 'cancel'),
    ('previous', False, True, 'cancel'),
    ('new', True, True, 'cancel'),
    ('previous', False, True, 'cancel_occupied'),
])
def test_resume_confirmed_local_replacement(fixture, phase, folder, move, changed):
    from opencommander import resumable_copy
    from opencommander.transfer_store import probe_conflicts

    engine, source, target = fixture
    if resumable_copy.publication_identity(target) is None:
        pytest.skip('This filesystem does not report creation time')
    origin, destination = source / 'Prüfung', target / 'Prüfung'

    def content(path):
        return path / 'Notiz.txt' if folder else path

    for path, data in ((origin, b'new bytes'), (destination, b'old bytes')):
        if folder:
            path.mkdir()
        content(path).write_bytes(data)
    job = engine.transfers.create([origin], target, 'keep', guards_for([origin, target]),
                                  move=move, replacements={str(origin): probe_conflicts(target, [origin.name])[origin.name]})
    interrupt_after_publication(engine, job, phase)
    restarted = FileEngine(engine.state_dir)
    saved = restarted.transfers.get(job['id'])
    [root] = saved['roots']
    stage = Path(root['staging'])
    previous, staged = stage / 'previous', stage / 'payload'
    assert root['status'] == 'publishing' and root['publication_receipt']['previous']
    assert previous.exists() == (phase != 'approved')
    assert staged.exists() == (phase != 'new')
    assert destination.exists() == (phase != 'previous')
    if changed == 'cancel':
        discard(restarted, job['id'])
        assert not restarted.transfers.jobs()
        assert content(origin).read_bytes() == b'new bytes'
        if phase == 'new':
            [operation] = restarted.history
            assert operation['records'][0]['kind'] == 'copy'
            assert content(previous).read_bytes() == b'old bytes'
            assert content(destination).read_bytes() == b'new bytes'
            restarted.undo(operation['id'])
        else:
            assert not restarted.history
        assert content(destination).read_bytes() == b'old bytes'
        assert not stage.exists()
        return
    if changed in ('occupied', 'cancel_occupied'):
        content(destination).write_bytes(b'3rd bytes')
    elif changed:
        changed_file = content({'original': destination, 'backup': previous, 'staged': staged, 'new': destination}[changed])
        stamp = changed_file.stat()
        changed_file.write_bytes(b'3rd bytes')
        os.utime(changed_file, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))

    if changed:
        with pytest.raises(SafetyError, match='(Inspect interrupted replacement|Published copy changed)'):
            if changed == 'cancel_occupied':
                discard(restarted, job['id'])
            else:
                run(restarted, saved)
        assert restarted.transfers.get(job['id'])['status'] == 'blocked'
        assert not restarted.history and stage.is_dir()
        assert content(origin).read_bytes() == b'new bytes'
        if changed != 'original':
            assert content(previous).read_bytes() == (b'3rd bytes' if changed == 'backup' else b'old bytes')
        if changed in ('occupied', 'cancel_occupied', 'new', 'original'):
            assert content(destination).read_bytes() == b'3rd bytes'
        else:
            assert not destination.exists()
    else:
        operation = run(restarted, saved)
        [record] = operation['records']
        assert len(restarted.history) == 1 and not restarted.transfers.jobs()
        assert record['backup_snapshot'] == root['publication_receipt']['previous']
        assert content(previous).read_bytes() == b'old bytes'
        assert content(destination).read_bytes() == b'new bytes'
        assert origin.exists() == (not move)
        restarted.undo(operation['id'])
        assert content(origin).read_bytes() == b'new bytes'
        assert content(destination).read_bytes() == b'old bytes'
        assert not stage.exists()
    assert not (target / 'Prüfung (2)').exists()


def test_ambiguous_crash_during_publish_stops_without_duplicate_or_deletion(fixture, monkeypatch):
    from opencommander import resumable_copy

    monkeypatch.setattr(resumable_copy, 'publication_identity', lambda _path: None)
    engine, source, target = fixture
    folder = source / 'a'
    folder.mkdir()
    file = folder / 'proof.txt'
    file.write_bytes(b'a')
    job = engine.transfers.create([folder], target, 'keep')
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
    assert (target / folder.name / file.name).read_bytes() == b'a'
    assert not (target / 'a (2)').exists()


def test_cancel_paused_copy_when_destination_disconnected_retains_checkpoint(fixture, monkeypatch):
    engine, source, target = fixture
    file = source / 'large.bin'
    file.write_bytes(b'a' * 2 * 1024**2)
    sentinel = target / 'keep.txt'
    sentinel.write_text('independent destination file')
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    import opencommander.resumable_copy as copies
    stale = engine.transfers.get(job['id'])
    stage = Path(stale['roots'][0]['staging'])
    with monkeypatch.context() as disconnected:
        disconnected.setattr(copies, 'mount_identity', lambda path: None)
        with pytest.raises(SafetyError, match='Reconnect destination'):
            discard(engine, job['id'])
        assert engine.transfers.get(job['id'])['status'] == 'blocked' and stage.is_dir()

    # A worker still holding the pre-cancel snapshot cannot clear the intent.
    engine.transfers.save(stale)
    reopened = FileEngine(engine.state_dir)
    pending = reopened.transfers.get(job['id'])
    assert pending['cancel_pending'] is True
    run(reopened, pending)
    assert reopened.transfers.finished_card(job['id'])['status'] == 'cancelled'
    assert not stage.exists() and not (target / file.name).exists()
    assert sentinel.read_text() == 'independent destination file'
    assert file.read_bytes() == b'a' * 2 * 1024**2 and not reopened.history


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux cloud download recovery')
@pytest.mark.parametrize('cancel', [False, True], ids=['resume', 'cancel'])
def test_published_cloud_copy_waits_for_original_destination(fixture, monkeypatch, cancel):
    from opencommander import cloud_read, cloud_trash, resumable_copy

    engine, source, target = fixture
    file = source / 'online.txt'
    file.write_bytes(b'Synthetic download')
    item = dict(Name=file.name, Path=file.name, ID='test-id', IsDir=False, Size=file.stat().st_size)
    version = dict(scope={'kind': 'onedrive'}, external=False, relative=file.name,
                   stamp=list(cloud_trash.selection_stamp('synthetic', item)))
    guards = guards_for([file, target])
    mounted = dict(root=str(target), filesystem='fuse.rclone', device='test:share')
    guards[1]['mount'] = mounted
    mount_identity = resumable_copy.mount_identity
    connected = True

    def destination_identity(path):
        if Path(path) != target:
            return mount_identity(path)
        return mounted if connected else mount_identity(path)

    monkeypatch.setattr(resumable_copy, 'mount_identity', destination_identity)
    monkeypatch.setattr(cloud_read, 'verify_transfer', lambda *args: None)
    job = engine.transfers.create([file], target, 'keep', guards=guards, cloud_sources={str(file): version})
    with monkeypatch.context() as interrupt:
        def stop_before_history(*args, **kwargs):
            raise SystemExit
        interrupt.setattr(engine, 'record', stop_before_history)
        with pytest.raises(SystemExit):
            run(engine, job)
    assert (target / file.name).read_bytes() == file.read_bytes()
    assert not any(row.get('records') for row in engine.history)

    connected = False
    reopened = FileEngine(engine.state_dir)
    with pytest.raises(resumable_copy.DownloadDestinationOffline):
        if cancel:
            discard(reopened, job['id'])
        else:
            run(reopened, job)
    saved = reopened.transfers.get(job['id'])
    assert saved['status'] == 'paused' and saved['waiting_destination']
    assert saved.get('cancel_pending', False) == cancel
    assert not any(row.get('records') for row in reopened.history)

    connected = True
    run(reopened, job)
    assert reopened.transfers.finished_card(job['id'])['status'] == 'complete'
    assert len(reopened.history) == 1 and len(reopened.history[0]['records']) == 1
    assert (target / file.name).read_bytes() == file.read_bytes()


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


@pytest.mark.parametrize('number', [errno.EACCES, errno.ENOSPC])
def test_private_recovery_storage_failure_is_saved_and_can_resume(fixture, monkeypatch, number):
    from opencommander.i18n import transfer_error_text

    engine, source, destination = fixture
    original = source / 'synthetic.txt'
    original.write_bytes(b'synthetic recovery data')
    job = engine.transfers.create([original], destination, 'keep')
    open_path = Path.open

    def fail_recovery_file(path, *args, **kwargs):
        if path.parent == engine.state_dir and path.name.startswith('.history-'):
            raise OSError(number, 'synthetic private details', path)
        return open_path(path, *args, **kwargs)

    with monkeypatch.context() as blocked:
        blocked.setattr(Path, 'open', fail_recovery_file)
        with pytest.raises((OSError, SafetyError)):
            run(engine, job)

    recovered = FileEngine(engine.state_dir)
    saved = recovered.transfers.get(job['id'])
    assert saved['status'] == 'blocked' and not (destination / original.name).exists()
    failure = saved['errors'][-1]
    assert failure['key'] == 'transfer_error_recovery_storage'
    assert 'synthetic private details' not in failure['message']
    for language, words in [('en', ('free space', 'write access', 'transfer')),
                            ('de', ('Speicherplatz', 'Schreibzugriff', 'Übertragung'))]:
        message = transfer_error_text(language, failure['key'], failure['message'])
        assert all(word in message for word in words)
    run(recovered, saved)
    assert (destination / original.name).read_bytes() == original.read_bytes()
    assert recovered.transfers.finished_cards()[0]['id'] == job['id']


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


@pytest.mark.parametrize('replacement', [None, 'before onward move', 'after first undo'])
def test_cross_device_move_round_trip_recovers_original_identity(fixture, monkeypatch, replacement):
    import opencommander.operations as operations

    engine, source, transit = fixture
    destination = source.parent / 'destination'
    destination.mkdir()
    original = source / 'Grüße Ω.txt'
    original.write_bytes(b'original')
    intermediate = transit / original.name
    final = destination / original.name
    force_cross_device(monkeypatch, original)
    force_cross_device(monkeypatch, intermediate)

    def replace_with_equal_bytes(path):
        new_file = path.with_name('replacement')
        new_file.write_bytes(path.read_bytes())
        new_file.replace(path)

    first = run(engine, engine.transfers.create([original], transit, 'keep', move=True))
    if replacement == 'before onward move':
        replace_with_equal_bytes(intermediate)
    # Keep the moved inode allocated while the reverse copy creates a new one.
    with intermediate.open('rb') as old:
        second = run(engine, engine.transfers.create([intermediate], destination, 'keep', move=True))
        assert final.read_bytes() == b'original'
        assert not intermediate.exists() and not original.exists()

        rename = operations.rename_new

        def restoring_across_devices(src, dst, **kwargs):
            if Path(src) in (final, intermediate):
                raise OSError(errno.EXDEV, 'cross device')
            return rename(src, dst, **kwargs)

        monkeypatch.setattr(operations, 'rename_new', restoring_across_devices)
        reopened = FileEngine(engine.state_dir)
        reopened.undo(second['id'])
        assert intermediate.stat().st_ino != os.fstat(old.fileno()).st_ino
    assert intermediate.read_bytes() == b'original'
    assert not final.exists() and not original.exists()
    if replacement == 'after first undo':
        replace_with_equal_bytes(intermediate)
    reopened = FileEngine(engine.state_dir)
    if replacement:
        with pytest.raises(operations.UndoConflict) as error:
            reopened.undo(first['id'])
        assert error.value.key == 'undo_target_changed'
        assert intermediate.read_bytes() == b'original' and not original.exists()
    else:
        reopened.undo(first['id'])
        assert original.read_bytes() == b'original'
        assert not intermediate.exists() and not final.exists()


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


@pytest.mark.parametrize('case', ['verified', 'changed-provider', 'unstable-mount'])
def test_drive_folder_move_cleanup_requires_matching_provider_and_stable_mounted_bytes(fixture, monkeypatch, case):
    import opencommander.resumable_copy as copies
    from opencommander.operations import UndoConflict

    engine, source, target = fixture
    folder = source / 'folder'
    folder.mkdir()
    (folder / 'payload').write_bytes(b'QA data')
    job = engine.transfers.create([folder], target, 'keep', move=True)
    destination = target / folder.name
    destination.mkdir()
    (destination / 'payload').write_bytes(b'QA data')
    backup = source / '.OpenCommanderMove-qa' / folder.name
    backup.parent.mkdir()
    folder.rename(backup)
    root = dict(source=str(folder), target=str(destination), status='cleanup', source_backup=str(backup))
    job['roots'] = [root]
    engine.transfers.checkpoint(job['id'], 0, '.', dict(complete=True, children=['payload']))
    engine.transfers.checkpoint(job['id'], 0, 'payload', dict(
        complete=True, source=copies.signature((backup/'payload').stat()),
        digest=copies.digest_file(engine, backup/'payload')))
    scope = {'kind': 'drive'}
    proof = {'scope': scope, 'stamps': {'.': ('', 'folder-id', True)}}
    record = dict(destination=str(destination), snapshot='before metadata refresh',
                  snapshot_version=2, cloud_publication=proof, source_backup=str(backup))
    snapshots = iter(('settled', 'changed again' if case == 'unstable-mount' else 'settled'))
    monkeypatch.setattr(copies, 'recorded_snapshot', lambda *_args: next(snapshots))
    confirmed = []

    def verify_folder(_engine, path, saved_proof):
        assert path == destination and saved_proof == proof
        confirmed.append(path)
        if case == 'changed-provider':
            raise UndoConflict('undo_target_changed', path)

    monkeypatch.setattr(copies.cloud_readback, 'verify_managed_drive_folder', verify_folder)
    monkeypatch.setattr(copies.cloud_readback, 'confirm_metadata', lambda *_args: None)
    if case == 'verified':
        copies.finish_move(engine, job, 0, root, {'records': [record]}, [], scope)
        assert not backup.exists() and 'source_backup' not in record
        assert record['snapshot'] == 'settled'
    else:
        with pytest.raises(SafetyError, match='source backup retained'):
            copies.finish_move(engine, job, 0, root, {'records': [record]}, [], scope)
        assert (backup/'payload').read_bytes() == b'QA data'
        assert record['snapshot'] == 'before metadata refresh'
    assert confirmed == [destination]
    assert (destination/'payload').read_bytes() == b'QA data'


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


@pytest.mark.parametrize('second_stamp', ['same', 'missing', 'replaced'])
def test_pcloud_move_cleanup_revalidates_after_mount_reports_missing(fixture, monkeypatch, second_stamp):
    from opencommander import cloud_trash
    from opencommander import resumable_copy as copies

    engine, source, _ = fixture
    container = source / '.OpenCommanderMove-test'
    container.mkdir()
    initial = ['original-folder-id', True]
    later = {'same': initial, 'missing': None, 'replaced': ['new-folder-id', True]}[second_stamp]
    stamps = iter([initial, later])
    monkeypatch.setattr(cloud_trash, 'configuration_digest', lambda *_: 'config-proof')
    monkeypatch.setattr(engine.cancel, 'wait', lambda _delay: False)
    reads = []
    def fresh_stamp(scope, relative, name, cancel, *, allow_missing):
        assert relative == 'nested' and name == container.name and allow_missing
        reads.append(cancel)
        return next(stamps)

    monkeypatch.setattr(cloud_trash, 'fresh_stamp', fresh_stamp)
    remove = Path.rmdir
    calls = []
    def initially_missing(path):
        if path != container:
            return remove(path)
        calls.append(path)
        if len(calls) == 1:
            if second_stamp == 'missing':
                remove(path)
            raise FileNotFoundError(path)
        return remove(path)

    monkeypatch.setattr(Path, 'rmdir', initially_missing)
    version = dict(scope={'config': str(source / 'qa.conf'), 'kind': 'pcloud'},
                   relative='nested/source.bin', stamp=['config-proof'], identity_remote='test:', external=False)
    if second_stamp == 'replaced':
        with pytest.raises(SafetyError, match='Cloud selection changed'):
            copies.remove_move_container(engine, container, [], version)
        assert len(calls) == 1 and container.is_dir()
    else:
        copies.remove_move_container(engine, container, [], version)
        assert len(calls) == (1 if second_stamp == 'missing' else 2)
        assert not container.exists()
    assert reads == [engine.cancel, engine.cancel]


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


@pytest.mark.parametrize(('webdav', 'occupied'), [(True, False), (True, True), (False, False)])
def test_resume_recreates_rejected_webdav_stage_exclusively(fixture, monkeypatch, webdav, occupied):
    from opencommander import resumable_copy, server_connections

    engine, source, target = fixture
    original = source / 'document.txt'
    original.write_bytes(b'Generated copy payload')
    job = engine.transfers.create([original], target, 'keep')

    def reject_write(engine, inp, fd, name, path, digests):
        os.close(fd)
        raise OSError(errno.EIO, 'server rejected the copy', str(path))

    with monkeypatch.context() as reject:
        reject.setattr(resumable_copy, 'write_rest', reject_write)
        with pytest.raises(OSError, match='server rejected the copy'):
            run(engine, job)
    saved = engine.transfers.get(job['id'])
    staged = Path(saved['roots'][0]['staging']) / 'payload'
    if occupied:
        staged.write_bytes(b'Existing staging content')
    else:
        staged.unlink()
    open_regular = resumable_copy.open_regular
    exists = resumable_copy.exists

    def unreadable(path, flags):
        if path == staged and flags == os.O_RDONLY:
            raise OSError(errno.EIO, 'staging entry could not be opened', str(path))
        return open_regular(path, flags)

    monkeypatch.setattr(resumable_copy, 'open_regular', unreadable)
    monkeypatch.setattr(resumable_copy, 'exists', lambda path: path == staged or exists(path))
    monkeypatch.setattr(server_connections, 'webdav_recovery_scope',
                        lambda state, path: 'verified-mount' if webdav and path == staged else None)

    if webdav and not occupied:
        run(engine, saved)
        assert engine.transfers.get(job['id']) is None
        assert (target / original.name).read_bytes() == original.read_bytes()
    else:
        with pytest.raises(OSError) as raised:
            run(engine, saved)
        assert raised.value.errno == (errno.EEXIST if occupied else errno.EIO)
        assert not (target / original.name).exists()
        if occupied:
            assert staged.read_bytes() == b'Existing staging content'
    assert original.read_bytes() == b'Generated copy payload'


@pytest.mark.parametrize('destination', ('cloud_target', 'archive', 'extraction'))
@pytest.mark.parametrize('scenario', ('missing', 'occupied', 'external', 'wrong_mount', 'wrong_profile'))
def test_dropbox_stage_recovery_checks_provider_before_exclusive_creation(tmp_path, monkeypatch,
                                                                         scenario, destination):
    import threading
    from opencommander import cloud_targets, cloud_trash, online_ui, provider_mounts

    state = tmp_path / 'state'
    profile = 'oc_dropbox_fixture'
    root = online_ui.mount_path(state, profile)
    config = online_ui.private_config(state)
    config.write_text(f'[{profile}]\ntype = dropbox\n')
    directory = root / 'Work'
    stage = directory / '.OpenCommanderTransfer-private'
    target = stage / 'payload'
    scope = dict(config=str(config), kind='dropbox', remote=profile + ':QA', folder='Work')
    if scenario == 'external':
        scope['external_config'] = 'external'
    mounted = tmp_path if scenario == 'wrong_mount' else root
    monkeypatch.setattr(provider_mounts, 'rclone_mount', lambda path: (mounted, 'fixture'))
    verified = []
    probes = []
    monkeypatch.setattr(cloud_trash, 'verify_directory', lambda scope, cancel: verified.append(scope))

    def lookup(scope, parent, name, cancel, *, allow_missing):
        probes.append((parent, name, allow_missing))
        return ['existing-object'] if scenario == 'occupied' else None

    monkeypatch.setattr(cloud_trash, 'fresh_stamp', lookup)
    recorded_profile = 'oc_other' if scenario == 'wrong_profile' else profile
    job = dict(directory=str(directory), guards=[dict(path=str(directory), profile=recorded_profile)])
    job[destination] = dict(scope=scope)
    if destination == 'cloud_target':
        job[destination]['profile'] = recorded_profile
    result = cloud_targets.missing_dropbox_stage_file(
        state, job, stage, target, threading.Event())
    assert result is (scenario == 'missing')
    if scenario in ('missing', 'occupied'):
        assert verified == [scope]
        assert probes == [('Work/.OpenCommanderTransfer-private', 'payload', True)]
    else:
        assert not verified and not probes


@pytest.mark.parametrize('mode', ['once', 'persistent', 'disconnected', 'pause', 'local', 'full'])
def test_resume_closed_rclone_writer(fixture, monkeypatch, mode):
    from opencommander import provider_mounts, resumable_copy

    engine, source, target = fixture
    item = source / 'upload.bin'
    content = b'a' * 1024**2 + b'b' * 1024**2 + b'final'
    item.write_bytes(content)
    job = engine.transfers.create([item], target, 'keep')
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    saved = engine.transfers.get(job['id'])
    partial = Path(saved['roots'][0]['staging']) / 'payload'
    assert partial.read_bytes() == content[:1024**2]
    mounted = mode != 'local'

    def mount(path):
        if mounted and target in path.parents:
            return target, 'test-rclone'

    monkeypatch.setattr(provider_mounts, 'rclone_mount', mount)
    original = resumable_copy.write_rest
    attempts = []
    resumed = FileEngine(engine.state_dir)

    def write(worker, inp, fd, name, path, digests):
        nonlocal mounted
        attempts.append(inp.tell())
        if mode == 'once' and len(attempts) == 2:
            return original(worker, inp, fd, name, path, digests)
        with os.fdopen(fd, 'wb') as out:
            block = inp.read(-1 if mode == 'full' else 32768)
            out.write(block)
            worker.bytes_done += len(block)
        if mode == 'disconnected':
            mounted = False
        if mode == 'pause':
            worker.pause.set()
            worker.cancel.set()
        raise OSError(errno.EBADF, 'closed write handle')

    monkeypatch.setattr(resumable_copy, 'write_rest', write)
    if mode == 'once':
        run(resumed, saved)
        assert attempts == [0, 0]
        assert (target / item.name).read_bytes() == content
        assert resumed.bytes_done == len(content)
        assert len(resumed.history) == 1
    else:
        with pytest.raises(Cancelled if mode == 'pause' else OSError):
            run(resumed, saved)
        assert len(attempts) == (2 if mode == 'persistent' else 1)
        assert not (target / item.name).exists()
        assert not any(op['records'] for op in resumed.history)
        result = resumed.transfers.get(job['id'])
        assert result['status'] == ('paused' if mode == 'pause' else 'blocked')
        if mode in ('persistent', 'disconnected', 'full'):
            assert result['errors'][-1]['key'] == 'transfer_writer_closed'
        if mode == 'full':
            assert partial.read_bytes() == content
    assert item.read_bytes() == content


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
    assert partial.stat().st_size == 1024**2
    monkeypatch.setattr(provider_mounts, 'rclone_mount', lambda path: (target, 'fixture'))
    partial.write_bytes(b'c' * 1024**2)
    with pytest.raises(SafetyError, match='Partial data mismatch'):
        run(FileEngine(engine.state_dir), saved)
    assert partial.read_bytes() == b'c' * 1024**2
    partial.write_bytes(b'b' * 1024**2)
    original_open = os.open
    writes = []
    def opening(path, flags, *args, **kwargs):
        if Path(path).parent == payload and flags & os.O_WRONLY:
            writes.append((Path(path).name, bool(flags & os.O_TRUNC)))
        return original_open(path, flags, *args, **kwargs)
    monkeypatch.setattr(os, 'open', opening)
    resumed = FileEngine(engine.state_dir)
    operation = run(resumed, saved)
    assert writes == [('b.bin', True)]
    assert (target / 'folder' / 'a.txt').read_bytes() == b'complete'
    assert (target / 'folder' / 'b.bin').read_bytes() == (folder / 'b.bin').read_bytes()
    assert any('Partial file restarted' in value for value in operation['warnings'])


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
        if Path(path) != partial:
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
        if Path(path) == partial and flags == os.O_RDONLY:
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


def test_manual_pause_after_reconnect_retires_old_guidance(fixture):
    engine, source, target = fixture
    file = source / 'copy.bin'
    file.write_bytes(b'a' * 3 * 1024**2)
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))

    def disconnect(*_):
        raise OSError(errno.ECONNRESET, 'synthetic SMB disconnect')

    engine.progress = disconnect
    with pytest.raises(OSError, match='synthetic SMB disconnect'):
        run(engine, job)
    failed = engine.transfers.get(job['id'])
    assert failed['errors'][-1]['key'] == 'transfer_error_connection'

    waiting = FileEngine(engine.state_dir)
    waiting.pause.set()
    waiting.cancel.set()
    with pytest.raises(Cancelled):
        run(waiting, failed)
    paused = waiting.transfers.get(job['id'])
    assert paused['last_error'] == failed['last_error']

    reopened = FileEngine(engine.state_dir)
    pause_after_block(reopened)
    with pytest.raises(Cancelled):
        run(reopened, paused)
    saved = reopened.transfers.get(job['id'])
    assert saved['status'] == 'paused'
    assert saved['progress']['bytes_done'] > paused['progress']['bytes_done']
    assert not saved.get('last_error')
    assert saved['errors'] == failed['errors']

    run(FileEngine(engine.state_dir), saved)
    assert (target / file.name).read_bytes() == file.read_bytes()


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


@pytest.mark.parametrize('kind', ['local', 'online'])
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
    monkeypatch.setattr(copies, 'mount_identity', lambda _: None)
    resumed = FileEngine(engine.state_dir)
    message = 'Reconnect the online drive'
    if kind == 'local':
        mount = saved['guards'][0]['mount'] or {}
        known = mount.get('volume', {}).get('uuid') and mount.get('root')
        reason = 'disconnected' if known else 'missing or replaced'
        message = f'Source drive {reason}. Reconnect the original source drive'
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


@pytest.mark.skipif(os.name != 'posix' or os.geteuid() == 0, reason='requires ordinary POSIX user permissions')
@pytest.mark.parametrize('prepared', [False, True])
def test_unreadable_regular_source_recovers_with_original_access(fixture, prepared):
    engine, source, target = fixture
    item = source / 'Read permission.bin'
    item.write_bytes(b'QA' * (2 ** 21 + 1))
    item.chmod(0o600)
    job = engine.transfers.create([item], target, 'fail')
    if prepared:
        pause_after_block(engine)
        with pytest.raises(Cancelled):
            run(engine, job)
        assert engine.transfers.get(job['id'])['status'] == 'paused'
        engine = FileEngine(source.parent / 'state')
    item.chmod(0o200)
    try:
        with pytest.raises(PermissionError):
            run(engine, job)
        assert not (target / item.name).exists()
        assert engine.transfers.get(job['id'])['errors'][0]['key'] == 'history_error_permission'
    finally:
        item.chmod(0o600)
    run(engine, job)
    assert (target / item.name).read_bytes() == item.read_bytes()
    assert len(engine.history) == 1


@pytest.fixture
def icloud_account(fixture, monkeypatch):
    from opencommander import icloud_batch_rename as icloud

    _, source, _ = fixture
    config = source / 'test.conf'
    config.write_text('[test]\ntype = iclouddrive\napple_id = test@example.invalid\n'
                      'cookies = X-APPLE-WEBAUTH-TOKEN=synthetic-session\n')
    account = SimpleNamespace(identity='12345678', config=config, session='synthetic-session')

    def validate(host, path, cookie, data=None):
        assert (host, path, data) == (icloud.SETUP, icloud.VALIDATE, None)
        assert cookie == 'X-APPLE-WEBAUTH-TOKEN=' + account.session
        return dict(dsInfo={'dsid': account.identity},
                    webservices={'drivews': {'url': 'https://p99-drivews.icloud.com'}})

    monkeypatch.setattr(icloud, 'request', validate)
    return account


@pytest.mark.parametrize('folder', [False, True], ids=['file', 'nested-file'])
@pytest.mark.parametrize('revision', [None, ' ', 42, 'version-1'])
def test_icloud_resume_requires_a_saved_file_revision(fixture, monkeypatch, icloud_account, folder, revision):
    from opencommander import cloud_trash

    engine, source, target = fixture
    config = icloud_account.config
    digest = cloud_trash.configuration_digest(config, 'test:', 'iclouddrive')
    origin = source / ('Folder' if folder else 'item.txt')
    if folder:
        origin.mkdir()
    file = origin / 'item.txt' if folder else origin
    file.write_text('fixture')
    data = dict(Name=file.name, Path=file.name, ID='FILE::fixture::item', Size=7, IsDir=False)
    if revision is not None:
        data['Metadata'] = {'icloud-etag': revision}
    root = dict(Name=origin.name, Path=origin.name, ID='FOLDER::fixture::dir#v1',
                Size=-1, IsDir=True) if folder else data
    version = dict(scope=dict(config=str(config), kind='iclouddrive', remote='test:'),
                   identity_remote='test:', external=False, relative=origin.name,
                   stamp=list(cloud_trash.selection_stamp(digest, root)))
    monkeypatch.setattr(cloud_trash, 'fresh_rows',
                        lambda scope, parent, cancel, **kw: [data if parent else root])
    job = engine.transfers.create([origin], target, 'keep', cloud_sources={str(origin): version})

    def interrupt(*args):
        raise OSError('interrupted download')

    monkeypatch.setattr(engine, 'copy_file', interrupt)
    with pytest.raises(OSError, match='interrupted download'):
        run(engine, job)
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    assert saved['roots'][0]['status'] == 'copying'
    if revision == 'version-1':
        run(reopened, saved)
        assert (target / file.relative_to(source)).read_text() == 'fixture'
    else:
        with pytest.raises(SafetyError, match='iCloud'):
            run(reopened, saved)
        assert not (target / origin.name).exists()
        assert reopened.transfers.get(job['id'])['status'] == 'blocked'
    assert file.read_text() == 'fixture'


@pytest.mark.parametrize('folder', [False, True], ids=['file', 'nested-file'])
@pytest.mark.parametrize('change', ['unchanged', 'before-resume', 'during-copy'])
def test_icloud_resume_checks_native_revision_missing_from_rclone(fixture, monkeypatch, icloud_account, folder, change):
    from opencommander import cloud_read, cloud_trash, icloud_batch_rename as icloud

    engine, source, target = fixture
    origin = source / ('Folder' if folder else 'item.txt')
    if folder:
        origin.mkdir()
    file = origin / 'item.txt' if folder else origin
    file.write_bytes(b'fixture')
    file_id = 'FILE::fixture::item'
    folder_id = 'FOLDER::fixture::directory'
    item = dict(Name=file.name, Path=file.name, ID=file_id, Size=7, IsDir=False)
    selected = dict(Name=origin.name, Path=origin.name, ID=folder_id+'#root-rev',
                    Size=-1, IsDir=True) if folder else item
    monkeypatch.setattr(cloud_trash, 'fresh_rows',
                        lambda _scope, parent, _cancel, **kwargs: [item if parent else selected])
    cfg = Path(icloud_account.config)
    scope = dict(config=str(cfg), kind='iclouddrive', remote='test:')
    section = cloud_trash.configuration_section(cfg, 'test:', 'iclouddrive')
    digest = cloud_trash.section_digest('test:', section)
    version = dict(scope=scope, identity_remote='test:', external=False, relative=origin.name,
                   stamp=list(cloud_trash.selection_stamp(digest, selected)),
                   icloud_binding=cloud_read._icloud_binding('test:', section))
    native_revision = 'original'
    authenticate = icloud.request

    def request(host, path, cookie, data=None):
        if path != icloud.FOLDERS:
            return authenticate(host, path, cookie, data)
        parent = folder_id if folder else icloud.ROOT
        assert data[0]['drivewsid'] == parent
        return [dict(drivewsid=parent, items=[dict(drivewsid=file_id, parentId=parent, type='FILE',
                                                  name='item', extension='txt', size=7, etag=native_revision)])]

    monkeypatch.setattr(icloud, 'request', request)
    job = engine.transfers.create([origin], target, 'keep', cloud_sources={str(origin): version})

    def interrupt(*_):
        raise OSError('interrupted download')

    monkeypatch.setattr(engine, 'copy_file', interrupt)
    with pytest.raises(OSError, match='interrupted download'):
        run(engine, job)
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    assert saved['roots'][0]['icloud_native_revision_proof']
    assert not (target / origin.name).exists()
    if change == 'before-resume':
        native_revision = 'changed'
    elif change == 'during-copy':
        copy_file = reopened.copy_file

        def change_after_read(*args):
            nonlocal native_revision
            copy_file(*args)
            native_revision = 'changed'

        monkeypatch.setattr(reopened, 'copy_file', change_after_read)

    if change == 'unchanged':
        run(reopened, saved)
        assert (target / file.relative_to(source)).read_bytes() == b'fixture'
    else:
        with pytest.raises(SafetyError, match='Cloud selection changed'):
            run(reopened, saved)
        assert not (target / origin.name).exists()
        assert reopened.transfers.get(job['id'])['status'] == 'blocked'


@pytest.mark.parametrize('identity, revision, allowed', [
    ('FOLDER::fixture::empty', '', False),
    ('FOLDER::fixture::empty#', '', False),
    ('FOLDER::fixture::empty#rev', '', True),
    ('FOLDER::fixture::empty', 'rev', True),
])
def test_icloud_resume_checks_empty_subfolder_revision(identity, revision, allowed):
    from opencommander.cloud_read import require_resume_revisions

    version = dict(scope={'kind': 'iclouddrive'}, external=False)
    tree = {'stamps': {'.': ['config', 'root#rev', True, -1, '', {}, ''],
                       'Empty': ['config', identity, True, -1, '', {}, revision]}}
    if allowed:
        require_resume_revisions(version, tree)
    else:
        with pytest.raises(SafetyError, match='Missing iCloud revision'):
            require_resume_revisions(version, tree)


@pytest.mark.parametrize('start_folder', [False, True])
@pytest.mark.parametrize('change', ['parent', 'revision', 'legacy', 'after-copy',
                                    'account', 'legacy-account', 'account-after-copy'])
def test_icloud_download_keeps_original_parent(fixture, monkeypatch, icloud_account, start_folder, change):
    from opencommander import cloud_trash

    engine, source, target = fixture
    config = icloud_account.config
    digest = cloud_trash.configuration_digest(config, 'test:', 'iclouddrive')
    folder = source / 'Parent'
    folder.mkdir()
    file = folder / 'item.txt'
    file.write_bytes(b'fixture')
    row = dict(Name=file.name, Path=file.name, ID='FILE::fixture::item', Size=7, IsDir=False,
               Metadata={'icloud-etag': 'v1'})
    parent = dict(Name=folder.name, Path=folder.name, ID='FOLDER::fixture::original#v1', Size=-1, IsDir=True)
    scope = dict(config=str(config), kind='iclouddrive', remote='test:Parent' if start_folder else 'test:')
    version = dict(scope=scope, identity_remote='test:', external=False,
                   relative=file.name if start_folder else 'Parent/item.txt',
                   stamp=list(cloud_trash.selection_stamp(digest, row)))

    def listing(scope, directory, cancel, **kwargs):
        remote = cloud_trash.scoped_remote(scope, directory)
        assert remote in ('test:', 'test:Parent')
        return [row.copy() if remote == 'test:Parent' else parent.copy()]

    monkeypatch.setattr(cloud_trash, 'fresh_rows', listing)
    job = engine.transfers.create([file], target, 'keep', cloud_sources={str(file): version})

    def interrupt(*args):
        raise OSError('download stopped')

    monkeypatch.setattr(engine, 'copy_file', interrupt)
    with pytest.raises(OSError, match='download stopped'):
        run(engine, job)
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    assert saved['roots'][0]['status'] == 'copying'
    assert 'synthetic-session' not in str(saved) and icloud_account.identity not in str(saved)
    if change == 'account':
        icloud_account.identity = '87654321'
    elif change in ('legacy', 'legacy-account'):
        key = 'icloud_parent_id' if change == 'legacy' else 'icloud_account'
        saved['roots'][0].pop(key, None)
        reopened.transfers.save(saved)
    elif change == 'parent':
        parent['ID'] = 'FOLDER::fixture::second#v1'
    elif change == 'revision':
        parent['ID'] = 'FOLDER::fixture::original#v2'
    reads = []
    copy = reopened.copy_file

    def download(*args):
        reads.append(True)
        copy(*args)
        if change == 'account-after-copy':
            icloud_account.identity = '87654321'
        if change == 'after-copy':
            parent['ID'] = 'FOLDER::fixture::second#v1'

    monkeypatch.setattr(reopened, 'copy_file', download)
    if change == 'revision':
        run(reopened, saved)
        assert (target / file.name).read_bytes() == b'fixture'
    else:
        with pytest.raises(SafetyError):
            run(reopened, saved)
        assert not (target / file.name).exists()
        assert bool(reads) == (change in ('after-copy', 'account-after-copy'))
        assert reopened.transfers.get(job['id'])['status'] == 'blocked'
    assert file.read_bytes() == b'fixture'


@pytest.mark.parametrize('session', ['renewed', 'no-initial-session', 'no-provider-id'])
def test_icloud_account_proof_at_drive_root(icloud_account, session):
    from threading import Event
    from opencommander import cloud_read, cloud_trash

    config = icloud_account.config
    initial = config.read_text()
    if session == 'no-initial-session':
        config.write_text(initial.partition('cookies =')[0])
    section = cloud_trash.configuration_section(config, 'test:', 'iclouddrive')
    version = dict(scope=dict(config=str(config), kind='iclouddrive', remote='test:'),
                   relative='file.txt', external=False, identity_remote='test:',
                   icloud_binding=cloud_read._icloud_binding('test:', section))
    root = dict(status='pending')

    def verify(publishing=False):
        cloud_read.verify_download_identity(version, root, Event(), lambda: None, publishing=publishing)

    verify()
    root['status'] = 'copying'
    if session == 'no-initial-session':
        verify(publishing=True)
        assert 'icloud_account' not in root
        config.write_text(initial)
        with pytest.raises(SafetyError, match='Missing iCloud account proof'):
            verify()
    elif session == 'no-provider-id':
        icloud_account.identity = None
        with pytest.raises(SafetyError):
            verify()
    else:
        proof = root['icloud_account']
        icloud_account.session = 'renewed-session'
        config.write_text(initial.replace('synthetic-session', icloud_account.session))
        verify()
        verify(publishing=True)
        assert root['icloud_account'] == proof


@pytest.mark.parametrize('variant', ['unique', 'duplicate', 'case', 'file', 'strict', 'other-provider', 'nested'])
def test_icloud_start_folder_spelling(monkeypatch, variant):
    from opencommander import cloud_trash

    saved = 'Gru\u0308ße'
    scope = dict(kind='pcloud' if variant == 'other-provider' else 'iclouddrive',
                 remote='test:' + saved, folder=saved if variant == 'nested' else '')
    name = 'grüße' if variant == 'case' else 'Grüße'
    row = dict(Name=name, Path=name, IsDir=variant != 'file', ID='FOLDER::qa::one#v1', Size=-1)
    rows = [row]
    if variant == 'duplicate':
        rows.append(dict(row, Name=saved, Path=saved, ID='FOLDER::qa::two#v1'))
    monkeypatch.setattr(cloud_trash, 'fresh_rows', lambda *args, **kwargs: rows)

    def lookup():
        return cloud_trash.directory_stamp(scope, None, download=variant != 'strict')

    if variant == 'unique':
        assert lookup()[:2] == [row['ID'], True]
    else:
        with pytest.raises(cloud_trash.SafetyError):
            lookup()


@pytest.mark.parametrize('observed, expected', [
    (None, 'Source drive disconnected'),
    (dict(root='/', volume=dict(uuid='system')), 'Source drive disconnected'),
    (dict(root='/media/test', volume=dict(uuid='second')), 'Different source drive connected'),
    (dict(root='/media/test'), 'Source drive missing or replaced'),
    (dict(root='/media/test', volume=dict(uuid='')), 'Source drive missing or replaced'),
])
def test_source_drive_message_requires_confirmed_volume_identity(monkeypatch, observed, expected):
    from opencommander import resumable_copy
    saved = dict(root='/media/test', filesystem='exfat', volume=dict(uuid='first'))
    path = '/media/test/document.bin'
    monkeypatch.setattr(resumable_copy, 'mount_identity', lambda _: observed)
    with pytest.raises(SafetyError, match=expected) as error:
        resumable_copy.verify_mounts([dict(path=path, mount=saved)], sources=[path])
    assert 'Reconnect the original source drive' in str(error.value)
    assert path in str(error.value)


@pytest.mark.parametrize('observed, expected', [
    (None, 'Destination drive disconnected'),
    (dict(root='/', volume=dict(uuid='system')), 'Destination drive disconnected'),
    (dict(root='/media/test', volume=dict(uuid='second')), 'Different destination drive connected'),
    (dict(root='/media/test'), 'Drive missing or replaced'),
])
def test_exfat_destination_message_requires_confirmed_volume_identity(monkeypatch, observed, expected):
    from opencommander import resumable_copy

    path = '/media/test/destination'
    mount = dict(root='/media/test', filesystem='exfat', volume=dict(uuid='first'))
    monkeypatch.setattr(resumable_copy, 'mount_identity', lambda _: observed)
    with pytest.raises(SafetyError, match=expected) as error:
        resumable_copy.verify_mounts([dict(path=path, mount=mount)])
    assert path in str(error.value)
    if observed is None or 'volume' in observed:
        assert 'Reconnect the original destination drive' in str(error.value)


def test_snap_copy_when_mount_table_is_denied(fixture, monkeypatch):
    from opencommander import filesystem, transfer_store

    engine, source, target = fixture
    file = source / 'file.txt'
    file.write_bytes(b'Snap confinement copy')

    def denied():
        raise PermissionError('mount table denied')

    monkeypatch.setattr(filesystem, 'linux_mounts', denied)
    monkeypatch.setenv('SNAP_NAME', 'opencommander')
    try:
        identity = transfer_store.mount_identity(file)
    except OSError as error:
        if error.errno == errno.ENOTSUP:
            pytest.skip('kernel lacks STATX_MNT_ID_UNIQUE')
        raise
    assert identity['device'].startswith('statx:')
    assert transfer_store.same_volume(identity, transfer_store.mount_identity(target))
    job = engine.transfers.create([file], target, 'keep', guards_for([file, target]))
    assert engine.transfer([file], target, job_id=job['id'])
    assert (target / file.name).read_bytes() == file.read_bytes()

    monkeypatch.delenv('SNAP_NAME')
    with pytest.raises(PermissionError):
        transfer_store.mount_identity(file)


@pytest.mark.skipif(not hasattr(os, 'O_TMPFILE'), reason='Linux anonymous staging')
@pytest.mark.parametrize('source_filesystem', ['ext4', 'ntfs3', 'fuseblk'])
def test_first_large_file_stages_while_other_folder_is_still_counted(fixture, monkeypatch, source_filesystem):
    from opencommander import filesystem, resumable_copy

    engine, first, target = fixture
    second = first.parent / 'second'
    second.mkdir()
    physical_mount = resumable_copy.local_copy_mount

    def mount_for(path):
        if path in (first, second):
            return dict(filesystem=source_filesystem, device='/dev/qa')
        return physical_mount(path)

    monkeypatch.setattr(resumable_copy, 'local_copy_mount', mount_for)
    monkeypatch.setattr(filesystem, 'block_properties', lambda _device: {'ID_FS_TYPE': 'ntfs'})
    large = first / 'large.bin'
    large.write_bytes(b'QA' * 524288)
    small = second / 'small.txt'
    small.write_bytes(b'control')
    job = engine.transfers.create([first, second], target, 'keep', guards_for([first, second, target]))
    seen = []
    def observe(metrics):
        if metrics['phase'] != 'planning':
            return
        if metrics['name'] == large.name:
            assert engine.early_copy and large in engine.early_copy.pending
            result = engine.early_copy.pending[large].result(timeout=3)
            if result is None:
                pytest.skip('filesystem lacks anonymous staging')
            staged = os.fstat(result[0].fileno())
            assert staged.st_nlink == 0 and not list(target.iterdir())
            assert metrics['scanned_files'] == 1 and metrics['bytes_done'] == 0
            seen.append(staged.st_ino)
        if metrics['name'] == small.name:
            assert metrics['scanned_files'] == 2
            assert metrics['scanned_bytes'] == 1048583
            assert metrics['staged_bytes'] == 1048576
            assert not list(target.iterdir())
            seen.append('second')
    engine.metrics_report = observe
    run(engine, job)
    copied = target / first.name / large.name
    assert seen == [copied.stat().st_ino, 'second']
    assert copied.read_bytes() == large.read_bytes()
    assert (target / second.name / small.name).read_bytes() == small.read_bytes()


def test_inventory_source_rejects_remote_and_unidentified_fuseblk(fixture, monkeypatch):
    from opencommander import filesystem, resumable_copy

    _, source, _ = fixture
    for kind in ('fuse.rclone', 'fuseblk'):
        monkeypatch.setattr(resumable_copy, 'local_copy_mount',
                            lambda path: dict(filesystem=kind, device='/dev/qa'))
        monkeypatch.setattr(filesystem, 'block_properties', lambda _device: {'ID_FS_TYPE': 'exfat'})
        assert not resumable_copy.supports_inventory_source(source)


@pytest.mark.skipif(not hasattr(os, 'O_TMPFILE'), reason='Linux anonymous staging')
@pytest.mark.parametrize('action', ['finish', 'cancel', 'change', 'unsupported'])
def test_inventory_overlaps_anonymous_copy(fixture, monkeypatch, action):
    engine, source, target = fixture
    for index in range(40):
        (source / f'item-{index}').write_bytes(bytes([index]) * 2048)
    job = engine.transfers.create([source], target, 'keep', guards_for([source, target]))
    seen = {}
    if action == 'unsupported':
        real_open = os.open
        def limited(path, flags, *args, **kwargs):
            if flags & os.O_TMPFILE == os.O_TMPFILE:
                raise OSError(errno.EOPNOTSUPP, 'anonymous files unavailable')
            return real_open(path, flags, *args, **kwargs)
        monkeypatch.setattr(os, 'open', limited)

    def observe(metrics):
        if seen or metrics['phase'] != 'planning' or not engine.early_copy or not engine.early_copy.pending:
            return
        path, future = next(iter(engine.early_copy.pending.items()))
        seen['source'] = path
        assert len(engine.early_copy.pending) == 1 and not list(target.iterdir())
        result = future.result(timeout=3)
        if action == 'unsupported':
            assert result is None
            return
        if not result:
            pytest.skip('filesystem lacks anonymous staging')
        stream, _, _ = result
        seen['stream'] = stream
        info = os.fstat(stream.fileno())
        assert info.st_nlink == 0 and info.st_size == 2048
        seen['inode'] = info.st_ino
        if action == 'cancel':
            engine.cancel.set()
        if action == 'change':
            path.write_bytes(b'new content')
    engine.metrics_report = observe
    if action == 'cancel':
        with pytest.raises(Cancelled):
            run(engine, job)
        assert not list(target.iterdir())
    else:
        run(engine, job)
        output = target / source.name
        assert {p.name: p.read_bytes() for p in output.iterdir()} == {p.name: p.read_bytes() for p in source.iterdir()}
        if action == 'finish':
            assert (output / seen['source'].name).stat().st_ino == seen['inode']
    assert seen and engine.early_copy is None
    if action != 'unsupported':
        assert seen['stream'].closed


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux NTFS inventory staging')
@pytest.mark.parametrize('action,filesystem_type', [
    ('finish', 'ntfs3'), ('pause', 'ntfs3'), ('discard', 'ntfs3'), ('change', 'ntfs3'),
    ('finish', 'fuseblk'),
])
def test_ntfs_inventory_uses_journaled_prefix(fixture, monkeypatch, action, filesystem_type):
    from opencommander import early_copy, filesystem, operations, resumable_copy

    engine, source, target = fixture
    first = source / 'large.bin'
    first.write_bytes(b'A' * 1048593)
    (source / 'small.txt').write_bytes(b'control')
    mounted = dict(root=str(target), filesystem=filesystem_type, device='qa')
    real_identity = resumable_copy.mount_identity
    real_rename = operations.rename_new
    exclusive_renames = []

    def target_mount(path):
        return mounted if path == target else real_identity(path)

    def rename(source, destination, *, allow_provider_fallback=True):
        if not allow_provider_fallback and filesystem_type == 'fuseblk':
            exclusive_renames.append(source)
            raise OSError(errno.EINVAL, 'NTFS-FUSE does not support exclusive rename')
        return real_rename(source, destination, allow_provider_fallback=allow_provider_fallback)

    monkeypatch.setattr(resumable_copy, 'mount_identity', target_mount)
    monkeypatch.setattr(early_copy, 'mount_identity', target_mount)
    monkeypatch.setattr(filesystem, 'block_properties', lambda _device: {'ID_FS_TYPE': 'ntfs'})
    monkeypatch.setattr(operations, 'rename_new', rename)
    job = engine.transfers.create([source], target, 'keep')
    seen = []

    def observe(metrics):
        if seen or metrics['phase'] != 'planning' or first not in engine.early_copy.pending:
            return
        output, _, name = engine.early_copy.pending[first].result(timeout=3)
        record = engine.transfers.get(job['id'])['inventory_stage']
        stage = target / record['name']
        prefix = stage / name
        assert prefix.stat().st_ino == os.fstat(output.fileno()).st_ino
        assert prefix.stat().st_size == 1048576
        assert list(target.iterdir()) == [stage]
        seen.append(prefix.stat().st_ino)
        if action in ('pause', 'discard'):
            engine.pause.set()
            engine.cancel.set()
        elif action == 'change':
            first.write_bytes(b'B' * 1048593)

    engine.metrics_report = observe
    if action in ('finish', 'change'):
        run(engine, job)
        assert seen and ((target / source.name / first.name).stat().st_ino == seen[0]) == (action == 'finish')
    else:
        with pytest.raises(Cancelled):
            run(engine, job)
        engine = FileEngine(engine.state_dir)
        assert seen and engine.transfers.get(job['id'])['status'] == 'paused'
        if action == 'discard':
            resumable_copy.discard(engine, job['id'])
            assert not list(target.iterdir()) and not engine.transfers.jobs()
            return
        run(engine, job)
    assert list(target.iterdir()) == [target / source.name]
    assert (target / source.name / first.name).read_bytes() == first.read_bytes()
    assert (target / source.name / 'small.txt').read_bytes() == b'control'
    assert not engine.transfers.jobs()
    assert len(exclusive_renames) == (1 if filesystem_type == 'fuseblk' else 0)


@pytest.mark.parametrize('number', [errno.EOPNOTSUPP, errno.EIO, errno.ENOSPC, errno.EACCES])
def test_queued_provider_sync_result_survives_reopen(fixture, monkeypatch, number):
    """FILE-12: distinguish missing provider durability support from a failed write."""
    from opencommander import provider_mounts

    engine, source, target = fixture
    monkeypatch.setattr(provider_mounts, '_roots', {target})
    original = source / 'Grüße 東京.webp'
    original.write_bytes(b'synthetic provider payload')
    control = target / original.name
    control.write_bytes(b'existing content')
    job = engine.transfers.create([original], target, 'keep')
    sync = os.fsync

    def provider_sync(fd):
        if target in Path(os.readlink(f'/proc/self/fd/{fd}')).parents:
            raise OSError(number, 'fixture provider sync')
        return sync(fd)

    monkeypatch.setattr(os, 'fsync', provider_sync)
    if number == errno.EOPNOTSUPP:
        operation = run(engine, job)
        reopened = FileEngine(engine.state_dir)
        card = reopened.transfers.finished_card(job['id'])
        assert card['status'] == 'complete'
        assert 'Server durability not confirmed' in card['notice']
        assert reopened.history[-1]['warnings'] == operation['warnings']
        assert (target / 'Grüße 東京 (2).webp').read_bytes() == original.read_bytes()
        reopened.undo()
    else:
        with pytest.raises(OSError) as error:
            run(engine, job)
        assert error.value.errno == number
        reopened = FileEngine(engine.state_dir)
        assert reopened.transfers.get(job['id'])['status'] == 'blocked'
        assert not reopened.transfers.finished_cards() and not reopened.history
        assert not (target / 'Grüße 東京 (2).webp').exists()
    assert control.read_bytes() == b'existing content'
    assert original.read_bytes() == b'synthetic provider payload'


@pytest.mark.skipif(not hasattr(os, 'O_TMPFILE'), reason='Linux anonymous staging')
def test_exfat_first_small_file_staged_before_inventory_finishes(fixture, monkeypatch):
    from opencommander import resumable_copy
    engine, source, target = fixture
    mount = resumable_copy.local_copy_mount
    monkeypatch.setattr(resumable_copy, 'local_copy_mount',
                        lambda path: dict(filesystem='exfat') if path == source else mount(path))
    for name in ('a', 'b'):
        (source / name).write_bytes(name.encode())
    job = engine.transfers.create([source], target, 'keep', guards_for([source, target]))
    seen = []

    def observe(metrics):
        if metrics['phase'] == 'planning' and metrics['scanned_files'] == 1 and not seen:
            path, future = next(iter(engine.early_copy.pending.items()))
            result = future.result(timeout=3)
            if result is None:
                pytest.skip('filesystem lacks anonymous staging')
            assert not list(target.iterdir())
            seen.append((path.name, os.fstat(result[0].fileno()).st_ino))

    engine.metrics_report = observe
    run(engine, job)
    name, inode = seen[0]
    assert (target / source.name / name).stat().st_ino == inode
    for path in source.iterdir():
        assert (target / source.name / path.name).read_bytes() == path.read_bytes()


@pytest.mark.parametrize('changed', [False, True])
def test_exfat_resume_rechecks_completed_source_and_target(fixture, monkeypatch, changed):
    from opencommander import resumable_copy
    engine, source, target = fixture
    first = source / 'a'
    first.write_bytes(b'One')
    (source / 'b').write_bytes(b'b' * 2097152)
    actual = resumable_copy.mount_identity

    def mount(path):
        current = actual(path)
        return dict(current, filesystem='exfat') if Path(path) == source else current

    monkeypatch.setattr(resumable_copy, 'mount_identity', mount)
    guards = [dict(path=str(path), mount=mount(path)) for path in (source, target)]
    job = engine.transfers.create([source], target, 'keep', guards)
    pause_after_block(engine, 'b')
    with pytest.raises(Cancelled):
        run(engine, job)
    resumed = FileEngine(engine.state_dir)
    saved = resumed.transfers.get(job['id'])
    assert resumed.transfers.file(job['id'], 0, 'a')['complete']
    phases = []
    resumed.metrics_report = lambda metrics: phases.append(metrics['phase'])
    if changed:
        stamp = first.stat()
        first.write_bytes(b'Two')
        os.utime(first, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        with pytest.raises(SafetyError, match='Source content changed'):
            run(resumed, saved)
        assert not (target / source.name).exists()
    else:
        run(resumed, saved)
        assert phases[0] == 'resuming' and 'planning' not in phases
        for item in source.iterdir():
            assert item.read_bytes() == (target / source.name / item.name).read_bytes()


@pytest.mark.parametrize('enabled', [False, True])
def test_ntfs_optional_readback_saved_per_job(fixture, monkeypatch, enabled):
    from opencommander import early_copy, resumable_copy
    engine, source, target = fixture
    (source / 'test.txt').write_bytes(b'NTFS')
    mount = resumable_copy.mount_identity

    def mounted(path):
        return dict(root=str(target), filesystem='ntfs3', device='qa') if Path(path) == target else mount(path)

    monkeypatch.setattr(resumable_copy, 'mount_identity', mounted)
    monkeypatch.setattr(early_copy, 'mount_identity', mounted)
    guards = [dict(path=str(path), mount=mounted(path)) for path in (source, target)]
    job = engine.transfers.create([source], target, 'keep', guards, extra_ntfs_checks=enabled)
    reads = []
    digest = resumable_copy.digest_file

    def observe(engine, path, *args, **kwargs):
        if target in path.parents:
            reads.append(path.name)
        return digest(engine, path, *args, **kwargs)

    monkeypatch.setattr(resumable_copy, 'digest_file', observe)
    run(FileEngine(engine.state_dir), job)
    assert reads == (['test.txt'] if enabled else [])
    assert (target / source.name / 'test.txt').read_bytes() == b'NTFS'


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux SMB metadata contract')
@pytest.mark.parametrize('changed', [None, 'contents', 'timestamp', 'replaced'])
def test_smb_roundtrip_restores_only_verified_precise_time(fixture, tmp_path, monkeypatch, changed):
    from hashlib import sha256
    from opencommander import filesystem

    engine, source, share = fixture
    back = tmp_path / 'back'
    back.mkdir()
    file = source / 'Test.txt'
    content = b'OpenCommander SMB roundtrip QA'
    file.write_bytes(content)
    exact = 1_738_555_506_123_456_789
    rounded = exact // 1_000_000_000 * 1_000_000_000
    os.utime(file, ns=(exact, exact))
    original_utime = os.utime

    def round_share(path, *, ns, **kwargs):
        if Path(path).is_relative_to(share):
            ns = tuple(value // 1_000_000_000 * 1_000_000_000 for value in ns)
        original_utime(path, ns=ns, **kwargs)

    monkeypatch.setattr(os, 'utime', round_share)
    monkeypatch.setattr(filesystem, 'smb_mount_key', lambda path: ('smb',) if Path(path).is_relative_to(share) else None)
    job = engine.transfers.create([file], share, 'keep', guards_for([file, share]))
    run(engine, job)
    remote = share / file.name
    assert remote.stat().st_mtime_ns == rounded
    assert engine.transfers.smb_times(remote)['times'][1] == exact
    assert stat.S_IMODE(engine.transfers.path.stat().st_mode) == 0o600
    if changed == 'contents':
        remote.write_bytes(b'X' * len(content))
        original_utime(remote, ns=(rounded, rounded))
    elif changed == 'timestamp':
        original_utime(remote, ns=(rounded+1, rounded+1))
    elif changed == 'replaced':
        alternate = share / 'replacement'
        alternate.write_bytes(content)
        original_utime(alternate, ns=(rounded, rounded))
        alternate.replace(remote)
    current = remote.stat().st_mtime_ns
    restarted = FileEngine(engine.state_dir)
    run(restarted, restarted.transfers.create([remote], back, 'keep', guards_for([remote, back])))
    returned = back / remote.name
    assert sha256(returned.read_bytes()).digest() == sha256(remote.read_bytes()).digest()
    assert returned.stat().st_mtime_ns == (current if changed else exact)


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux SMB staging contract')
def test_smb_resume_refuses_another_staging_directory_at_the_same_path(fixture, monkeypatch):
    from opencommander import filesystem

    engine, source, share = fixture
    file = source / 'Test.txt'
    file.write_bytes(b'a' * (2 * 1024 * 1024))
    monkeypatch.setattr(filesystem, 'smb_mount_key', lambda path: ('smb',) if Path(path).is_relative_to(share) else None)
    job = engine.transfers.create([file], share, 'keep', guards_for([file, share]))
    pause_after_block(engine)
    with pytest.raises(Cancelled):
        run(engine, job)
    stage = Path(engine.transfers.get(job['id'])['roots'][0]['staging'])
    previous = stage.rename(stage.with_name('previous'))
    stage.mkdir()
    (stage / 'payload').write_bytes((previous / 'payload').read_bytes())
    restarted = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError, match='SMB staging ownership changed'):
        run(restarted, job)
    assert (stage / 'payload').is_file()
    assert not (share / file.name).exists()
