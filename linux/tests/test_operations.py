from dataclasses import asdict, replace
import errno
import os
from pathlib import Path
import shutil
import stat
import sys
import zipfile
from types import SimpleNamespace

import pytest
from opencommander import operations as ops
from opencommander.operations import FileEngine, SafetyError, CleanupError, Cancelled
from opencommander.filesystem import Entry, archive_listing, folder_version, listing


@pytest.fixture
def fixture(tmp_path):
    left, right = tmp_path / 'left', tmp_path / 'right'
    left.mkdir()
    right.mkdir()
    return FileEngine(tmp_path / 'state'), left, right


def write(path, value='fixture content'):
    path.write_text(value)
    return path


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux private trash')
@pytest.mark.parametrize('other', [False, True])
def test_private_trash_undo_removes_only_proven_empty_container(fixture, other):
    engine, left, _ = fixture
    path = write(left / 'QA.txt')
    row, = engine.trash([path])['records']
    folder = Path(row['destination']).parent
    if other:
        control = write(folder / 'Control.txt', 'keep')
    reopened = FileEngine(engine.state_dir)
    reopened.undo()
    assert path.read_text() == 'fixture content' and not reopened.history
    if other:
        assert control.read_text() == 'keep'
    elif row.get('trash_container'):
        assert not folder.exists()
    else:
        assert folder.is_dir() and not list(folder.iterdir())


@pytest.mark.parametrize('conflict',[False,True])
def test_ntfs_unsupported_no_replace_uses_guarded_rename_without_overwrite(fixture,monkeypatch,conflict):
    from opencommander import transfer_store
    engine,left,right=fixture
    source=left/'folder';source.mkdir();(source/'data').write_text('original')
    target=left/'renamed'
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


@pytest.mark.skipif(not sys.platform.startswith('linux'), reason='Linux rclone managed mount')
@pytest.mark.parametrize(('kind', 'change'), [
    (kind, change)
    for kind in ('onedrive', 'iclouddrive')
    for change in ('settled-timestamp', 'different-provider-id', 'new-child', 'different-mount')
] + [('iclouddrive', 'missing-revision'), ('iclouddrive', 'changed-revision')])
def test_undo_empty_cloud_creation_checks_provider_after_mount_timestamp_changes(fixture, monkeypatch, change, kind):
    from opencommander import cloud_readback, provider_mounts, transfer_store
    from opencommander.online_ui import mount_path

    engine, _, _ = fixture
    identifier = 'oc_' + 'a' * 32
    root = mount_path(engine.state_dir, identifier)
    root.mkdir(parents=True)
    target = root / 'New folder'
    target.mkdir()
    sibling = root / 'Unrelated folder'
    sibling.mkdir()
    scope = dict(kind=kind, remote=identifier + ':', folder='',
                 config=str(engine.state_dir / 'online' / 'rclone.conf'))
    revision = 'revision-1' if kind == 'iclouddrive' and change != 'missing-revision' else ''
    proof = dict(scope=scope, stamps={'.': ['', 'original-id', True, 0, 'provider-time', {}, revision]})
    mount = dict(root=str(root), filesystem='fuse.rclone', device=scope['remote'])
    monkeypatch.setattr(provider_mounts, '_roots', {root})
    monkeypatch.setattr(transfer_store, 'mount_identity', lambda _path: mount.copy())
    observed_provider_stamp = proof['stamps']['.'].copy()
    queries = []

    def published_tree(_engine, current_scope, path):
        assert current_scope == scope and path == target
        queries.append(path)
        return target.name, {'.': observed_provider_stamp.copy()}

    monkeypatch.setattr(cloud_readback, 'published_tree', published_tree)
    operation = engine.begin('mkdir')
    engine.record(operation, target, target, 'copy', cloud_creation=proof)
    engine.finish(operation)
    [record] = operation['records']
    assert record['snapshot_version'] == 2 and record['snapshot']
    before = target.stat()
    os.utime(target, ns=(before.st_atime_ns, before.st_mtime_ns + 10**9))
    assert ops.recorded_snapshot(record, target) != record['snapshot']

    if change == 'different-provider-id':
        observed_provider_stamp[1] = 'different-id'
    elif change == 'changed-revision':
        observed_provider_stamp[-1] = 'revision-2'
    elif change == 'new-child':
        write(target / 'ordinary file added later.txt')
    elif change == 'different-mount':
        mount['device'] = 'different:'

    reopened = FileEngine(engine.state_dir)
    if change == 'settled-timestamp':
        reopened.undo(operation['id'])
        assert not target.exists() and sibling.is_dir()
        [restored] = root.glob('.OpenCommanderUndo-*/New folder')
        assert restored.is_dir() and not list(restored.iterdir())
        assert not reopened.history and len(queries) == 2
    else:
        with pytest.raises(SafetyError):
            reopened.undo(operation['id'])
        assert reopened.history[0]['id'] == operation['id']
        assert target.is_dir() and sibling.is_dir() and not list(root.glob('.OpenCommanderUndo-*'))
        if change == 'new-child':
            assert (target / 'ordinary file added later.txt').read_text() == 'fixture content'


@pytest.mark.skipif(not sys.platform.startswith('linux'), reason='Linux managed WebDAV folder receipt')
@pytest.mark.parametrize('change', ['root-timestamp', 'child-timestamp', 'content', 'new-root', 'different-mount'])
def test_webdav_duplicate_undo_keeps_the_folder_and_its_descendants_bound(fixture, monkeypatch, change):
    from opencommander import provider_mounts, resumable_copy, transfer_store
    from opencommander.online_ui import mount_path, private_config
    from opencommander.server_connections import webdav_device, webdav_settings, write_config

    engine, _, _ = fixture
    identifier = 'oc_' + 'a' * 32
    section, _ = webdav_settings('https://nas.example.org/dav/', 'fixture', 'password')
    write_config(private_config(engine.state_dir), identifier, section)
    root = mount_path(engine.state_dir, identifier)
    root.mkdir(parents=True)
    scope = dict(root=str(root), device=webdav_device(identifier, section), filesystem='fuse.rclone')

    def fixture_mount(path):
        return scope.copy() if Path(path).is_relative_to(root) else None

    monkeypatch.setattr(transfer_store, 'mount_identity', fixture_mount)
    monkeypatch.setattr(resumable_copy, 'mount_identity', fixture_mount)
    monkeypatch.setattr(provider_mounts, '_roots', {root})
    original = root / 'Folder with spaces'
    child = original / 'Child'
    child.mkdir(parents=True)
    (child / 'sample.txt').write_bytes(b'original synthetic bytes')
    (root / 'unrelated.txt').write_bytes(b'unrelated fixture')
    job = engine.transfers.create([original], root, 'keep', transfer_store.guards_for([original, root]))
    engine.transfer([original], root, job_id=job['id'])
    [record] = engine.history[-1]['records']
    target = Path(record['destination'])
    assert target == root / 'Folder with spaces (2)'
    assert record['snapshot_version'] == 4

    if change in ('root-timestamp', 'child-timestamp'):
        folder = target if change == 'root-timestamp' else target / 'Child'
        info = folder.stat()
        os.utime(folder, ns=(info.st_atime_ns, info.st_mtime_ns + 400_000_000))
    elif change == 'content':
        (target / 'Child/sample.txt').write_bytes(b'saved an ordinary new revision')
    elif change == 'new-root':
        old = target.rename(root / 'Previous duplicate')
        shutil.copytree(old, target)
    elif change == 'different-mount':
        scope['device'] = webdav_device(identifier, dict(section, user='other'))

    copied = (target / 'Child/sample.txt').read_bytes()
    restarted = FileEngine(engine.state_dir)
    if change == 'root-timestamp':
        restarted.undo()
        assert not target.exists() and not restarted.history
        [recovery] = root.glob('.OpenCommanderUndo-*')
        assert (recovery / target.name / 'Child/sample.txt').read_bytes() == copied
    else:
        with pytest.raises(SafetyError):
            restarted.undo()
        assert (target / 'Child/sample.txt').read_bytes() == copied
    assert (child / 'sample.txt').read_bytes() == b'original synthetic bytes'
    assert (root / 'unrelated.txt').read_bytes() == b'unrelated fixture'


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


@pytest.mark.parametrize('durable', [False, True])
def test_numbered_copy_keeps_a_dotted_folder_name_whole(fixture, durable):
    engine, left, _ = fixture
    basename = 'QA Report [2026].v1'
    for ending in ('', ' (2)', ' (3)'):
        folder = left / (basename + ending)
        folder.mkdir()
        (folder / 'Sample.txt').write_text(ending or 'original')
    source = left / basename
    if durable:
        job = engine.transfers.create([source], left, 'keep')
        engine.transfer([source], left, job_id=job['id'])
    else:
        engine.transfer([source], left)
    copied = left / (basename + ' (4)')
    assert (copied / 'Sample.txt').read_text() == 'original'
    assert not (left / 'QA Report [2026] (2).v1').exists()
    engine.undo()
    assert not copied.exists()
    assert {folder.name: (folder / 'Sample.txt').read_text() for folder in left.iterdir()
            if not folder.name.startswith('.')} == {
                basename: 'original', basename + ' (2)': ' (2)', basename + ' (3)': ' (3)',
            }


@pytest.mark.parametrize(('budget', 'expected'), [((19, True), 5), ((19, False), 2)])
def test_keep_both_suffix_preserves_unicode_and_extension(tmp_path, budget, expected):
    stem = '🗂' * 6
    name = stem + '.GIF'
    existing = tmp_path / name
    existing.write_bytes(b'original')
    candidate = ops.unique_path(tmp_path, name, component_budget=budget)
    assert candidate.name == '🗂' * expected + ' (2).GIF'
    candidate.write_bytes(b'other copy')
    assert ops.unique_path(tmp_path, name, component_budget=budget).name == '🗂' * expected + ' (3).GIF'
    assert existing.read_bytes() == b'original' and candidate.read_bytes() == b'other copy'


@pytest.mark.parametrize('filesystem', ['exfat', 'ntfs3'])
def test_linux_unicode_volumes_use_the_utf16_component_budget(tmp_path, monkeypatch, filesystem):
    from opencommander import filesystem as mounts, platform_support

    monkeypatch.setattr(platform_support, 'WINDOWS', False)
    monkeypatch.setattr(mounts, 'remote_location', lambda *_: False)
    assert platform_support.local_component_budget(tmp_path, {'filesystem': filesystem}) == (255, True)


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
    with pytest.raises(SafetyError):
        engine.undo()
    assert source.read_text() == 'new file'
    assert (right / 'a').read_text() == 'fixture content'


def test_same_size_edit_even_with_original_mtime_stops_undo(fixture):
    engine, left, right = fixture
    source = write(left / 'a', 'one')
    engine.transfer([source], right)
    target = right / 'a'
    original = target.stat()
    write(target, 'two')
    os.utime(target, ns=(original.st_atime_ns, original.st_mtime_ns))
    with pytest.raises(SafetyError):
        engine.undo()
    assert target.read_text() == 'two'


@pytest.mark.parametrize('offline', [True, False])
def test_undo_reports_provider_outage_when_mount_cannot_verify_copy(fixture, monkeypatch, offline):
    from opencommander import cloud_readback
    from opencommander.cloud_listing import CloudError

    engine, left, right = fixture
    source = write(left / 'cloud copy.txt')
    engine.transfer([source], right)
    target = right / source.name
    record = engine.history[0]['records'][0]
    record['cloud_publication'] = {'scope': {}, 'stamps': {'.': ['fixture']}}
    engine.save()

    def provider_metadata(_engine, scope, path, stamps):
        assert path == target
        assert scope == {}
        assert stamps == {'.': ['fixture']}
        if offline:
            raise CloudError('Temporary cloud connection error', retryable=True)

    monkeypatch.setattr(ops, 'recorded_snapshot', lambda *args, **kwargs: None)
    monkeypatch.setattr(cloud_readback, 'confirm_metadata', provider_metadata)
    expected = 'Temporary cloud connection error' if offline else 'file changed or cannot be verified'
    with pytest.raises(SafetyError, match=expected):
        engine.undo()

    assert source.read_bytes() == target.read_bytes()
    assert not list(right.glob('.OpenCommanderUndo-*'))
    saved = FileEngine(engine.state_dir).history[0]
    assert expected in saved['undo_error']['message']
    assert not saved['records'][0]['reverted']


@pytest.mark.parametrize('change', ['inode', 'content', 'metadata', 'mount'])
def test_provider_undo_after_directory_cache_refresh(fixture, monkeypatch, change):
    from opencommander import provider_mounts
    engine, left, right = fixture
    monkeypatch.setattr(provider_mounts, '_roots', {right})
    source = write(left / 'existing.txt', 'one')
    engine.transfer([source], right)
    target = right / source.name
    original = target.stat()
    real_lstat = Path.lstat
    def refreshed_inode(path, *args, **kwargs):
        info = real_lstat(path, *args, **kwargs)
        if path == target:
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


@pytest.mark.parametrize('change', ['remount', 'different-config', 'different-mount', 'modified-file', 'cross-device'])
@pytest.mark.skipif(os.name == 'nt', reason='Tests a Linux rclone/FUSE recovery receipt')
def test_webdav_trash_undo_requires_the_same_connection_and_contents(fixture, monkeypatch, change):
    from opencommander import provider_mounts, transfer_store
    from opencommander.online_ui import mount_path, private_config

    engine, left, _ = fixture
    identifier = 'oc_' + 'a' * 32
    root = mount_path(engine.state_dir, identifier)
    root.mkdir(parents=True)
    config = private_config(engine.state_dir)
    settings = 'type = webdav\nurl = https://nas.example.org/dav/\nuser = tester\nvendor = other\nauth_redirect = false\n'
    config.write_text(f'[{identifier}]\n{settings}')
    mount = dict(root=str(root), filesystem='fuse.rclone', device=identifier + ':')
    monkeypatch.setattr(transfer_store, 'mount_identity', lambda path: dict(mount))
    monkeypatch.setattr(provider_mounts, '_roots', {root})
    source = write(root / 'Ablage.txt', 'one')
    [record] = engine.trash([source])['records']
    assert record['snapshot_version'] == 3
    recovery = Path(record['destination'])
    assert recovery.read_text() == 'one' and not source.exists()

    real_lstat = Path.lstat
    def remounted_stat(path, *args, **kwargs):
        info = real_lstat(path, *args, **kwargs)
        if path == recovery:
            values = {name: getattr(info, name) for name in dir(info) if name.startswith('st_')}
            values.update(st_dev=info.st_dev + 1, st_ino=info.st_ino + 1)
            return SimpleNamespace(**values)
        return info
    monkeypatch.setattr(Path, 'lstat', remounted_stat)
    if change == 'different-config':
        config.write_text(f'[{identifier}]\n{settings}'.replace('user = tester', 'user = other'))
    elif change == 'different-mount':
        mount['device'] = 'oc_other:'
    elif change == 'modified-file':
        original = recovery.stat()
        recovery.write_text('two')
        os.utime(recovery, ns=(original.st_atime_ns, original.st_mtime_ns))

    restarted = FileEngine(engine.state_dir)
    if change == 'remount':
        restarted.undo()
        assert source.read_text() == 'one' and not recovery.exists() and not restarted.history
    elif change == 'cross-device':
        def detached(*_, allow_provider_fallback):
            assert not allow_provider_fallback
            raise OSError(errno.EXDEV, 'Mount changed before restoring')
        monkeypatch.setattr(ops, 'rename_new', detached)
        monkeypatch.setattr(restarted, 'copy_to', lambda *_: pytest.fail('Unexpected copy-based restore'))
        with pytest.raises(OSError, match='Mount changed before restoring'):
            restarted.undo()
        assert recovery.read_text() == 'one' and not source.exists()
    else:
        with pytest.raises(ops.UndoConflict, match='file changed or cannot be verified'):
            restarted.undo()
        assert recovery.read_text() == ('two' if change == 'modified-file' else 'one')
        assert not source.exists() and restarted.history[-1]['records']
    assert not list(left.iterdir())


@pytest.mark.skipif(not sys.platform.startswith('linux'), reason='Linux managed WebDAV recovery')
@pytest.mark.parametrize('condition', ['free', 'occupied', 'changed-recovery', 'server-refused'])
def test_managed_webdav_restore_uses_verified_server_move(fixture, monkeypatch, condition):
    import hashlib
    from opencommander import transfer_store, webdav_recovery
    from opencommander.online_ui import mount_path, private_config
    from opencommander.server_connections import webdav_device, webdav_settings, write_config

    engine, _, _ = fixture
    identifier = 'oc_' + 'a' * 32
    root = mount_path(engine.state_dir, identifier)
    root.mkdir(parents=True)
    config = private_config(engine.state_dir)
    section, settings = webdav_settings('https://nas.example.org/dav/', 'fixture', 'password')
    write_config(config, identifier, section)
    profile = dict(settings, kind='webdav', id=identifier)
    mount = dict(root=str(root), filesystem='fuse.rclone', device=webdav_device(identifier, section))
    monkeypatch.setattr(transfer_store, 'mount_identity', lambda path: mount if Path(path).is_relative_to(root) else None)
    source = write(root / 'Original.txt', 'original bytes')
    [record] = engine.trash([source])['records']
    recovery = Path(record['destination'])
    keeper = write(root / 'Unrelated.txt', 'unrelated synthetic file')
    if condition == 'occupied':
        source.write_text('new document')
    elif condition == 'changed-recovery':
        recovery.write_text('edited recovery')
    before = recovery.read_bytes()
    moves = []

    class FixtureSession:
        def __init__(self, main, saved, check):
            assert saved == profile

        def present(self, path):
            return path.exists()

        def version(self, path):
            return ['"current"', path.stat().st_size, ''] if path.is_file() else None

        def require_move(self, path):
            assert path == recovery

        def sha256(self, path, version):
            return hashlib.sha256(path.read_bytes()).hexdigest()

        def move(self, old, new, version):
            assert (old, new) == (recovery, source)
            moves.append((old, new))
            if condition == 'server-refused':
                raise ops.ConflictChanged('server refused MOVE')
            assert not new.exists()
            old.rename(new)

    monkeypatch.setattr(webdav_recovery, 'Session', FixtureSession)
    restarted = FileEngine(engine.state_dir)
    main = SimpleNamespace(state_dir=engine.state_dir, online_profiles=[profile])
    if condition == 'free':
        restarted.undo(webdav_main=main)
        assert source.read_bytes() == before and not recovery.exists()
        assert not restarted.history and len(moves) == 1
    else:
        with pytest.raises(ops.UndoConflict):
            restarted.undo(webdav_main=main)
        assert recovery.read_bytes() == before and restarted.history[-1]['records']
        assert len(moves) == int(condition == 'server-refused')
        if condition == 'occupied':
            assert source.read_text() == 'new document'
        else:
            assert not source.exists()
    assert keeper.read_text() == 'unrelated synthetic file'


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
    real_lstat = Path.lstat
    def refreshed_inode(path, *args, **kwargs):
        info = real_lstat(path, *args, **kwargs)
        if path == target:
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


def test_zip_inside_selected_folder_includes_only_the_input_snapshot(fixture):
    engine, left, _ = fixture
    folder = left / 'Projekt'
    folder.mkdir()
    (folder / 'leer').mkdir()
    source = write(folder / 'Grüße.txt', 'content with Unicode €')
    target = folder / 'Selected.zip'
    assert engine.make_zip([folder], target) == target
    with zipfile.ZipFile(target) as archive:
        assert set(archive.namelist()) == {'Projekt/', 'Projekt/Grüße.txt', 'Projekt/leer/'}
        assert archive.read('Projekt/Grüße.txt') == source.read_bytes()
    engine.undo()
    assert not target.exists() and source.read_text() == 'content with Unicode €'


def test_zip_replace_binds_destination_and_restores_previous_archive(fixture):
    from opencommander.transfer_store import drop_identity
    engine, left, right = fixture
    source = write(left / 'new.txt', 'new revision')
    target = right / 'archive.zip'
    with zipfile.ZipFile(target, 'w') as archive:
        archive.writestr('old.txt', 'old revision')
    previous = target.read_bytes()
    approved = drop_identity(target, directory=False)
    engine.make_zip([source], target, conflict='replace', destination_stamp=approved)
    with zipfile.ZipFile(target) as archive:
        assert archive.read('new.txt') == source.read_bytes()
    engine.undo()
    assert target.read_bytes() == previous and not engine.history

    staging_before = set(right.glob('.OpenCommanderTransfer-*'))
    replacement = write(right / 'replacement.zip', 'different file')
    replacement.replace(target)
    with pytest.raises(ops.ConflictChanged):
        engine.make_zip([source], target, conflict='replace', destination_stamp=approved)
    assert target.read_text() == 'different file' and not engine.history
    assert set(right.glob('.OpenCommanderTransfer-*')) == staging_before


def test_zip_refuses_source_replacement_after_planning(fixture, monkeypatch):
    from opencommander import archives
    engine, left, right = fixture
    source = write(left / 'original.txt', 'old image')
    target = right / 'archive.zip'
    write_zip = archives.write_zip
    def replace(archive, entry, check, progress):
        original = source.stat()
        replacement = write(left / 'replacement.txt', 'new image')
        os.utime(replacement, ns=(original.st_atime_ns, original.st_mtime_ns))
        replacement.replace(source)
        write_zip(archive, entry, check, progress)
    monkeypatch.setattr(archives, 'write_zip', replace)
    with pytest.raises(SafetyError, match='ZIP source changed'):
        engine.make_zip([source], target)
    assert source.read_text() == 'new image' and not target.exists() and not engine.history
    assert not list(right.glob('.OpenCommanderTransfer-*'))


@pytest.mark.parametrize('reason', ['limit', 'cancel'])
def test_zip_never_publishes_partial_output(fixture, monkeypatch, reason):
    from opencommander import archives
    engine, left, right = fixture
    source = write(left / 'sample.txt', 'six123')
    target = right / 'archive.zip'
    if reason == 'limit':
        monkeypatch.setattr(archives, 'ARCHIVE_MAX_BYTES', 5)
        error = ops.SafetyError
    else:
        engine.progress = lambda *_: engine.cancel.set()
        error = ops.Cancelled
    with pytest.raises(error):
        engine.make_zip([source], target)
    assert source.read_text() == 'six123' and not list(right.iterdir()) and not engine.history


@pytest.mark.parametrize('name', ['../escape', '/absolute', 'a/../../escape', 'a\\b'])
def test_zip_slip_is_rejected(fixture, name):
    engine, left, right = fixture
    archive = left / 'unsafe.zip'
    with zipfile.ZipFile(archive, 'w') as out:
        out.writestr(name, 'unsafe')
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


def test_provider_unsupported_fsync_and_mode_keep_bytes_timestamps_and_undo(fixture, monkeypatch):
    from opencommander import provider_mounts
    engine, left, right = fixture
    monkeypatch.setattr(provider_mounts, '_roots', {right})
    folder = left / '01_Anreise'
    folder.mkdir()
    source = write(folder / '20241104_164044.jpg', 'exact fixture bytes')
    os.utime(source, ns=(1700000000000000000, 1700000000000000000))
    real_sync, real_chmod = os.fsync, os.chmod
    def fsync(fd):
        path = Path(os.readlink(f'/proc/self/fd/{fd}'))
        if right in path.parents:
            raise OSError(errno.EOPNOTSUPP, 'fixture unsupported fsync', str(path))
        return real_sync(fd)
    def chmod(path, mode, **kwargs):
        if right == Path(path) or right in Path(path).parents:
            raise OSError(errno.EOPNOTSUPP, 'fixture unsupported chmod', str(path))
        return real_chmod(path, mode, **kwargs)
    monkeypatch.setattr(os, 'fsync', fsync)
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
    from opencommander import provider_mounts
    engine, left, right = fixture
    monkeypatch.setattr(provider_mounts, '_roots', {right} if provider else set())
    monkeypatch.setattr(provider_mounts, 'provider_mount', lambda _: None)
    source = write(left / 'original.jpg')
    original = os.fsync
    def fsync(fd):
        path = Path(os.readlink(f'/proc/self/fd/{fd}'))
        if right in path.parents:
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


def test_missing_nofollow_chmod_api_does_not_fail_after_writing(fixture, monkeypatch):
    engine, left, right = fixture
    source = write(left / 'file.webp', 'complete image fixture')
    os.utime(source, ns=(1700000000000000000, 1700000000000000000))
    def copystat(*args, **kwargs):
        raise NotImplementedError('chmod: follow_symlinks unavailable on this platform')
    original = os.chmod
    def chmod(path, mode, **kwargs):
        if kwargs.get('follow_symlinks') is False:
            raise NotImplementedError('chmod: follow_symlinks unavailable on this platform')
        return original(path, mode, **kwargs)
    monkeypatch.setattr(ops.shutil, 'copystat', copystat)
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


def test_local_listing_retains_path_values_and_metadata(tmp_path):
    source = write(tmp_path / 'Grüße.txt')
    entry = listing(tmp_path)[0]
    checked = listing(tmp_path, folder_proof=folder_version(tmp_path))[0]

    assert isinstance(entry.path, Path)
    assert entry.path == checked.path == source
    assert entry.file_stamp == checked.file_stamp
    assert entry == Entry(entry.name, source, False, entry.size, entry.modified)
    assert replace(entry, size=0).path == source
    assert asdict(entry)['path'] == source


def test_local_listing_stops_when_cancelled(tmp_path, monkeypatch):
    import threading
    from types import SimpleNamespace
    from opencommander import filesystem
    cancel = threading.Event()
    seen = []
    class Stream:
        def __enter__(self): return self
        def __exit__(self, *args): pass
        def __iter__(self):
            for number in range(10000):
                seen.append(number)
                if number == 5:
                    cancel.set()
                yield SimpleNamespace(name='.hidden')
    monkeypatch.setattr(filesystem, 'remote_location', lambda _: False)
    monkeypatch.setattr(filesystem.os, 'scandir', lambda _: Stream())
    assert filesystem.listing(tmp_path, cancel=cancel) == []
    assert len(seen) == 6


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux local replacement undo')
@pytest.mark.parametrize('crash_after', [1, 2])
def test_local_copy_undo_can_resume_either_rename(fixture, monkeypatch, crash_after):
    from opencommander import operations

    engine, left, right = fixture
    source = write(left / 'name.txt', 'New version')
    target = write(right / source.name, 'Original version')
    control = write(right / 'control.txt', 'Independent file')
    operation = engine.begin('copy')
    backup = engine.copy_to(source, target, replace=True)
    engine.record(operation, source, target, 'copy', backup, verify_backup=True)
    engine.finish(operation)
    rename = operations.rename_new
    renames = 0

    class StopProcess(BaseException):
        pass

    def interrupt(origin, destination, **options):
        nonlocal renames
        rename(origin, destination, **options)
        renames += 1
        if renames == crash_after:
            raise StopProcess()

    with monkeypatch.context() as patch:
        patch.setattr(operations, 'rename_new', interrupt)
        with pytest.raises(StopProcess):
            engine.undo(operation['id'])
    resumed = FileEngine(engine.state_dir)
    record = resumed.undo_target(operation['id'])['records'][0]
    recovery = Path(record['local_replace_undo'])
    assert recovery.read_text() == 'New version'
    previous = right / 'Preserved original'
    if crash_after == 2:
        target.rename(previous)
    write(target, 'Original version')  # Same bytes, different file.
    with pytest.raises(operations.UndoConflict):
        resumed.undo(operation['id'])
    assert target.read_text() == 'Original version'
    independent = right / 'Preserved independent file'
    target.rename(independent)
    if crash_after == 2:
        previous.rename(target)
    FileEngine(engine.state_dir).undo(operation['id'])
    assert FileEngine(engine.state_dir).history == []
    assert target.read_text() == independent.read_text() == 'Original version'
    assert recovery.read_text() == source.read_text() == 'New version'
    assert control.read_text() == 'Independent file'


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux local move replacement')
@pytest.mark.parametrize('checkpoint', ['source', 'destination'])
def test_local_move_replacement_resumes_one_remaining_group_entry(fixture, monkeypatch, checkpoint):
    from opencommander import operations

    engine, left, right = fixture
    operation = engine.begin('move')
    identities = {}
    for name in ('a.txt', 'b.txt'):
        source = write(left / name, f'New {name}')
        target = write(right / name, f'Old {name}')
        old_target_inode = target.stat().st_ino
        backup = engine.move_to(source, target, replace=True)
        identities[name] = (target.stat().st_ino, old_target_inode)
        engine.record(operation, source, target, 'move', backup, verify_backup=True)
    engine.finish(operation)
    original_rename = operations.rename_new
    endpoint = (left if checkpoint == 'source' else right) / 'a.txt'

    class StopProcess(BaseException):
        pass

    def interrupt(source, destination, **options):
        original_rename(source, destination, **options)
        if destination == endpoint:
            raise StopProcess()

    with monkeypatch.context() as patch:
        patch.setattr(operations, 'rename_new', interrupt)
        with pytest.raises(StopProcess):
            engine.undo(operation['id'])

    resumed = FileEngine(engine.state_dir)
    row = resumed.undo_target(operation['id'])
    assert [Path(record['source']).name for record in row['records']] == ['a.txt']
    source = left / 'a.txt'
    original = left / 'temporary original.txt'
    source.rename(original)
    foreign = write(source, original.read_text())
    foreign_inode = foreign.stat().st_ino
    with pytest.raises(operations.UndoConflict) as error:
        resumed.undo(operation['id'])
    assert error.value.key == 'undo_source_occupied'
    independent = left / 'independent.txt'
    foreign.rename(independent)
    original.rename(source)
    FileEngine(engine.state_dir).undo(operation['id'])
    assert FileEngine(engine.state_dir).history == []
    for name in identities:
        assert ((left / name).stat().st_ino, (right / name).stat().st_ino) == identities[name]
        assert (left / name).read_text() == f'New {name}'
        assert (right / name).read_text() == f'Old {name}'
    assert independent.stat().st_ino == foreign_inode
    assert independent.read_text() == 'New a.txt'
