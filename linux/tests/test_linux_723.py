"""Linux-only regressions against the macOS 723 acceptance criteria."""
from datetime import datetime, timezone
import errno
import json
import os
from pathlib import Path
import stat
import sys
import threading

import pytest

from opencommander import cloud_listing, filesystem, media_fetch, operations, resumable_copy
from opencommander.i18n import text
from opencommander.operations import FileEngine, Cancelled, SafetyError
from opencommander.transfer_store import probe_conflicts
from opencommander.webdav_transfer_status import write_receipt_errno


pytestmark = pytest.mark.skipif(sys.platform != 'linux', reason='Ubuntu transfer and filesystem semantics')


def test_auth02_dropbox_rejection_evicts_siblings_only(monkeypatch):
    cache = cloud_listing.CloudListings()
    _, generation = cache.binding('dropbox', lambda: 'qa')
    other = threading.Event()
    cancel = threading.Event()
    result = [{'Name': 'invalid_access_token', 'ID': 'fixture'}]

    def query(*args, **kwargs):
        if isinstance(result, Exception):
            raise result
        return result

    def read(path, scope=generation):
        return cache.read(path, [], cancel, timeout=1, retired=scope, kind='dropbox')

    monkeypatch.setattr(cloud_listing, 'query', query)
    for scope in (generation, other):
        for key in ('root', 'child'):
            assert read(key, scope)[0]['ID'] == 'fixture'
    result = cloud_listing.provider_error('Dropbox API: invalid_access_token secret-fixture', kind='dropbox')
    with pytest.raises(cloud_listing.CloudError) as exc:
        read('root')
    assert exc.value.authentication and 'secret-fixture' not in str(exc.value)
    result = cloud_listing.provider_error('503 Service Unavailable', kind='dropbox')
    with pytest.raises(cloud_listing.CloudError) as exc:
        read('child')
    assert not exc.value.authentication and read('child', other).warning
    assert not cloud_listing.provider_error('ERROR : invalid_access_token: Failed to list /invalid_access_token: '
                                            '403 Forbidden', kind='dropbox').authentication
    _, new_generation = cache.binding('dropbox', lambda: 'renewed')
    result = [{'Name': 'invalid_access_token', 'ID': 'fixture'}]
    for key in ('root', 'child'):
        rows = read(key, new_generation)
        assert rows[0]['ID'] == 'fixture' and not rows.warning


@pytest.mark.parametrize('detail, key', [
    ('HTTP 413: {"error":{"code":"QUOTA_EXCEEDED","details":"private"}}', 'history_error_quota'),
    ('HTTP 413 Payload Too Large {"details":"private QUOTA_EXCEEDED"}', 'transfer_error_upload_size'),
    ('HTTP/2 429 Too Many Requests {"reason":"private"}', 'transfer_error_upload_limit'),
])
def test_xp155_staging_receipt_to_localized_job(detail, key):
    record = dict(name='stage/payload', what='transferring', error=detail,
                  started_at=datetime.fromtimestamp(51, timezone.utc).isoformat(),
                  completed_at=datetime.fromtimestamp(52, timezone.utc).isoformat())
    assert write_receipt_errno([record], 'stage/payload', 53, 60, icloud=True) is None
    assert write_receipt_errno([record], 'other', 50, 60, icloud=True) is None
    code = write_receipt_errno([record], 'stage/payload', 50, 60, icloud=True)
    job = {}
    resumable_copy.block_transfer(job, resumable_copy.UploadError(code, os.strerror(code)))
    assert job['errors'][0]['key'] == key and job['status'] == 'blocked'
    assert 'private' not in json.dumps(job)
    assert text('de', key) != text('en', key) and key not in text('de', key)


def test_xp085_directory_index_without_metadata_probes(tmp_path, monkeypatch):
    for n in range(200):
        (tmp_path / str(n)).write_bytes(bytes([n]))
    expected = {p.name: p.stat().st_ino for p in tmp_path.iterdir()}
    original = filesystem.identified_entry_stat
    calls = []

    def counted(item):
        calls.append(item.name)
        return original(item)

    monkeypatch.setattr(filesystem, 'identified_entry_stat', counted)
    assert filesystem.directory_index(tmp_path) == expected and not calls
    rows = filesystem.listing(tmp_path)
    assert sorted(calls) == sorted(expected)
    assert {row.name: row.file_stamp[1] for row in rows} == expected
    assert all(row.size == 1 and row.modified == row.path.stat().st_mtime for row in rows)


def test_thumb03_reject_nonregular_metadata_before_open(tmp_path, monkeypatch):
    # Supply the probe response only. No links or special files are created.
    original = tmp_path / 'frame.png'
    original.write_bytes(b'fixture')
    expected = media_fetch.preview_file_stamp(original)
    different_type = expected.copy()
    different_type[2] = stat.S_IFLNK
    monkeypatch.setattr(media_fetch, 'preview_file_stamp', lambda path: different_type)
    monkeypatch.setattr(media_fetch, 'open', lambda *a: pytest.fail('opened'), raising=False)
    with pytest.raises(media_fetch.MediaVersionChanged):
        media_fetch.fetch(original, tmp_path / 'temp', 2**25, pytest.fail, expected=expected)
    assert not (tmp_path / 'temp').exists()


@pytest.fixture
def paths(tmp_path):
    source = tmp_path / 'Item'
    source.write_bytes(b'new')
    directory = tmp_path / 'destination'
    directory.mkdir()
    return FileEngine(tmp_path / 'state'), source, directory / source.name


def test_history04_stop_during_eight_mib_backup_verification(paths, monkeypatch):
    engine, source, target = paths
    target.write_bytes(b'B' * (8 * 1024**2))
    old = target.stat().st_ino
    proof = probe_conflicts(target.parent, [source.name])[source.name]
    job = engine.transfers.create([source], target.parent, 'keep', replacements={str(source): proof})
    op = resumable_copy.transfer(engine, job['id'])
    backup = Path(op['records'][0]['backup'])
    snapshot = operations.recorded_snapshot

    def controlled(record, path, check):
        if path != backup:
            return snapshot(record, path, check)
        calls = []

        def stop():
            calls.append(1)
            if len(calls) == 3:
                raise Cancelled()
        return snapshot(record, path, stop)

    with monkeypatch.context() as patch:
        patch.setattr(operations, 'recorded_snapshot', controlled)
        with pytest.raises(Cancelled):
            engine.undo(op['id'])
    assert target.read_bytes() == b'new' and backup.stat().st_ino == old
    fresh = FileEngine(engine.state_dir)
    fresh.undo(op['id'])
    assert target.read_bytes() == b'B' * (8 * 1024**2) and target.stat().st_ino == old
    assert source.read_bytes() == b'new' and not fresh.history


def test_xp087_other_mount_at_same_location_cannot_resume(paths, monkeypatch):
    engine, source, target = paths
    mount = dict(filesystem='fuse.rclone', root=str(target.parent), device='qa:')
    guards = [dict(path=str(target.parent), mount=mount)]
    job = engine.transfers.create([source], target.parent, 'keep', guards=guards, external_unverified=True)
    monkeypatch.setattr(resumable_copy, 'mount_identity', lambda _: dict(mount, device='different:'))
    fresh = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError):
        resumable_copy.transfer(fresh, job['id'])
    assert source.read_bytes() == b'new' and not target.exists()
    assert fresh.transfers.get(job['id'])['status'] == 'blocked' and not fresh.transfers.finished_cards()


def test_xp145_private_staging_receipt_refused(paths, monkeypatch):
    engine, source, target = paths
    store = engine.transfers
    job = store.create([source], target.parent, 'keep', external_unverified=True)
    save = store.save
    denied = []

    def refuse_first_ownership_receipt(row):
        if not denied and row['roots'] and row['roots'][0].get('staging'):
            denied.append(row['id'])
            raise PermissionError(errno.EPERM, 'Cannot record staging ownership')
        save(row)

    monkeypatch.setattr(store, 'save', refuse_first_ownership_receipt)
    with pytest.raises(PermissionError):
        resumable_copy.transfer(engine, job['id'])
    assert denied == [job['id']] and not target.exists() and source.read_bytes() == b'new'
    assert not store.finished_cards() and not engine.history and store.get(job['id'])['status'] == 'blocked'


def test_xp136_completed_root_history_retry_twice(paths, monkeypatch):
    engine, source, target = paths
    job = engine.transfers.create([source], target.parent, 'keep')
    original = engine.save
    receipts = []

    def fail():
        saved = engine.transfers.get(job['id'])
        if saved and saved['roots'] and saved['roots'][0]['status'] == 'done':
            receipts.append(target.stat().st_ino)
            raise OSError(errno.ENOSPC, 'History full')
        original()

    monkeypatch.setattr(engine, 'save', fail)
    with pytest.raises(OSError):
        resumable_copy.transfer(engine, job['id'])
    assert receipts and not engine.transfers.finished_cards()
    reopened = FileEngine(engine.state_dir)
    monkeypatch.setattr(reopened, 'copy_file', lambda *a: pytest.fail('repeated publication'))
    for _ in range(2):
        resumable_copy.transfer(reopened, job['id'])
    [card] = reopened.transfers.finished_cards()
    assert card['id'] == job['id'] and len(FileEngine(engine.state_dir).history) == 1
    assert target.stat().st_ino == receipts[0] and target.read_bytes() == source.read_bytes()


@pytest.mark.parametrize('checkpoint', ['source', 'destination'])
def test_history06_queued_move_original_ids_across_process_exit(tmp_path, checkpoint):
    engine = FileEngine(tmp_path / 'state')
    left, right = tmp_path / 'left', tmp_path / 'right'
    left.mkdir()
    right.mkdir()
    names = ['first', 'second']
    originals = {}
    for name in names:
        for directory in (left, right):
            item = directory / name
            item.write_bytes((directory.name + name).encode())
            originals[item] = (item.stat().st_ino, item.read_bytes())
    sources = [left / n for n in names]
    proofs = probe_conflicts(right, names)
    job = engine.transfers.create(sources, right, 'keep', move=True,
                                  replacements={str(p): proofs[p.name] for p in sources})
    operation = resumable_copy.transfer(engine, job['id'])
    endpoint = (left if checkpoint == 'source' else right) / names[0]
    rename = operations.rename_new

    def interrupt(source, destination, **kwargs):
        rename(source, destination, **kwargs)
        if destination == endpoint:
            os._exit(20)

    pid = os.fork()
    if pid == 0:
        try:
            operations.rename_new = interrupt
            engine.undo(operation['id'])
        finally:
            os._exit(21)
    assert os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]) == 20
    reopened = FileEngine(engine.state_dir)
    assert len(reopened.undo_target(operation['id'])['records']) == 1
    original = left / names[0]
    original.rename(left / 'saved')
    original.write_bytes(b'independent')
    with pytest.raises(operations.UndoConflict) as conflict:
        reopened.undo(operation['id'])
    assert conflict.value.key == 'undo_source_occupied'
    original.rename(left / 'control')
    (left / 'saved').rename(original)
    reopened.undo(operation['id'])
    assert not reopened.history and (left / 'control').read_bytes() == b'independent'
    for item, proof in originals.items():
        assert (item.stat().st_ino, item.read_bytes()) == proof


def test_xp087_finished_card_after_external_drive_disconnected(paths):
    engine, source, target = paths
    job = engine.transfers.create([source], target.parent, 'keep', external_unverified=True)
    operation = resumable_copy.transfer(engine, job['id'])
    previous = target.stat()
    external = target.parent.with_name('uploaded')
    target.parent.rename(external)
    target.parent.mkdir()
    target.write_bytes(source.read_bytes())
    os.utime(target, ns=(previous.st_atime_ns, previous.st_mtime_ns))
    reopened = FileEngine(engine.state_dir)
    [card] = reopened.transfers.finished_cards()
    assert card['id'] == job['id'] and card['status'] == 'complete' and card['external_unverified']
    with pytest.raises(SafetyError, match='Cannot undo'):
        reopened.undo(operation['id'])
    assert target.read_bytes() == (external / target.name).read_bytes() == source.read_bytes()
    assert len(reopened.history) == 1


@pytest.mark.parametrize('escaped', [True, False])
def test_xp155_apple_runtime_body_encoding(escaped):
    from opencommander.webdav_transfer_status import icloud_upload_errno
    data = json.dumps(dict(error_code='QUOTA_EXCEEDED', uuid='SYNTHETIC_PRIVATE_DETAIL', retryAfter=335,
                           reason='Quota exceeded'), indent=2)
    encoded = json.dumps(data) if escaped else '"' + data + '"'
    detail = 'Failed to copy: HTTP error 413 (413 Request Entity Too Large) returned body: ' + encoded
    assert icloud_upload_errno(detail) == errno.EDQUOT
    quota = cloud_listing.provider_error(detail, kind='iclouddrive')
    assert not quota.retryable and 'Speicherplatz' in str(quota) and 'SYNTHETIC' not in str(quota)
    limit = cloud_listing.provider_error('HTTP error 429 returned body: ' + encoded, kind='iclouddrive')
    assert limit.retryable and 'SYNTHETIC' not in str(limit)
    assert not cloud_listing.provider_error('HTTP error 413', kind='iclouddrive').retryable


@pytest.mark.parametrize('exchange', [True, False], ids=['native', 'unsupported'])
def test_history06_local_publication_is_independent_until_commit(paths, monkeypatch, exchange):
    engine, source, target = paths
    target.write_bytes(b'previous')
    original, previous = source.stat().st_ino, target.stat().st_ino
    proof = probe_conflicts(target.parent, [source.name])[source.name]
    job = engine.transfers.create([source], target.parent, 'keep', move=True,
                                  replacements={str(source): proof})
    published = []
    publish = engine.publish

    def observe(payload, destination, *args, **kwargs):
        backup = publish(payload, destination, *args, **kwargs)
        assert source.read_bytes() == destination.read_bytes() == b'new'
        assert source.stat().st_nlink == destination.stat().st_nlink == 1
        assert not source.samefile(destination)
        published.append(destination)
        return backup

    monkeypatch.setattr(engine, 'publish', observe)
    if not exchange:
        monkeypatch.setattr(operations, 'exchange_local_files', lambda *_: False)
    operation = resumable_copy.transfer(engine, job['id'])
    assert published == [target] and not source.exists()
    assert (target.stat().st_ino == original) is exchange and target.read_bytes() == b'new'
    reopened = FileEngine(engine.state_dir)
    reopened.undo(operation['id'])
    assert source.read_bytes() == b'new'
    if exchange:
        assert source.stat().st_ino == original
    assert target.stat().st_ino == previous and target.read_bytes() == b'previous'


def test_history06_pause_before_original_inode_is_published(paths, monkeypatch):
    engine, source, target = paths
    target.write_bytes(b'old')
    before = source.stat().st_ino
    proof = probe_conflicts(target.parent, [source.name])[source.name]
    job = engine.transfers.create([source], target.parent, 'keep', move=True, replacements={str(source): proof})
    with monkeypatch.context() as patch:
        def stop(*args):
            engine.pause.set()
            raise Cancelled()
        patch.setattr(resumable_copy, 'digest_file', stop)
        with pytest.raises(Cancelled):
            resumable_copy.transfer(engine, job['id'])
    assert source.read_bytes() == b'new' and target.read_bytes() == b'old'
    fresh = FileEngine(engine.state_dir)
    op = resumable_copy.transfer(fresh, job['id'])
    assert target.stat().st_ino == before and not source.exists()
    fresh.undo(op['id'])
    assert source.stat().st_ino == before and target.read_bytes() == b'old'


def test_xp145_history_suggests_direct_connection():
    job = dict(id='qa', created=1, sources=['Item'], directory='remote')
    resumable_copy.block_transfer(job, resumable_copy.StagingOwnershipError(errno.EPERM, 'receipt'))
    assert job['errors'][0]['key'] == 'transfer_error_external_stage'
    assert 'direkten Online-Ort' in text('de', job['errors'][0]['key'])
