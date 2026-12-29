from hashlib import sha256
import os
from pathlib import Path
import stat
import sys
import unicodedata

import pytest

from opencommander import cloud_checksums, cloud_readback, cloud_trash, resumable_copy
from opencommander.operations import ConflictChanged, FileEngine, SafetyError, UndoConflict
from opencommander.transfer_store import drop_identity


@pytest.mark.parametrize('start,parent', [('QA', ''), ('Private/Nested QA', 'Private')])
def test_verify_pcloud_start_folder_binds_provider_identity(tmp_path, monkeypatch, start, parent):
    from threading import Event
    from types import SimpleNamespace
    from opencommander import online_ui

    profile = dict(id='pcloud_fixture', kind='pcloud', remote_directory=start)
    main = SimpleNamespace(state_dir=tmp_path)
    root = online_ui.mount_path(tmp_path, profile['id'])
    folder_id = 'd123'
    name = start.rsplit('/', 1)[-1]

    def rows(scope, relative, _cancel, **_):
        assert scope['remote'] == 'pcloud_fixture:'
        assert relative == parent
        return [dict(Name=name, Path=name, ID=folder_id, IsDir=True, Size=0)]

    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    cancel = Event()
    scope = cloud_trash.directory_scope(main, profile, root, cancel)
    assert scope['remote'] == f'pcloud_fixture:{start}'
    assert scope['folder'] == '' and scope['folder_id'] == folder_id
    cloud_trash.verify_directory(scope, cancel)
    folder_id = 'd456'
    with pytest.raises(SafetyError, match='changed'):
        cloud_trash.verify_directory(scope, cancel)

    # A scope written before this change cannot infer the previous ID.
    legacy = dict(scope)
    del legacy['folder_id']
    cloud_trash.verify_directory(legacy, cancel)


@pytest.mark.parametrize('case', ('verified', 'changed_id', 'different_provider_bytes', 'wrong_mount'))
def test_pcloud_undo_can_use_a_verified_publication_without_a_local_snapshot(tmp_path, monkeypatch, case):
    from opencommander import online_ui, provider_mounts, transfer_store

    engine = FileEngine(tmp_path / 'state')
    remote = 'oc_pcloud_fixture:QA'
    root = online_ui.mount_path(engine.state_dir, 'oc_pcloud_fixture')
    root.mkdir(parents=True)
    target = root / 'example.txt'
    payload = b'Verified file contents'
    target.write_bytes(payload)
    mount = dict(root=str(root), filesystem='fuse.rclone', device=remote)
    if case == 'wrong_mount':
        mount['device'] = 'oc_other:QA'
    monkeypatch.setattr(provider_mounts, 'managed', lambda path: path == target)
    monkeypatch.setattr(transfer_store, 'mount_identity', lambda _path: mount)
    scope = dict(kind='pcloud', remote=remote, config=str(engine.state_dir / 'online/rclone.conf'), folder='')
    stamp = ['', 'original-id', False, len(payload), '', {}, '']
    stamps = {'.': stamp}
    seen = {'.': list(stamp)}
    if case == 'changed_id':
        seen['.'][1] = 'new-id'
    monkeypatch.setattr(cloud_readback, 'published_tree', lambda *_args: (target.name, seen))
    digest = sha256(payload).hexdigest()
    observed = sha256(b'Other bytes').hexdigest() if case == 'different_provider_bytes' else digest
    monkeypatch.setattr(cloud_readback, 'server_sha256', lambda *_args: observed)
    operation = engine.begin('extract')
    engine.record(operation, target, target, 'copy', cloud_publication=dict(scope=scope, stamps=None))
    record, = operation['records']
    record['snapshot'] = None
    cloud_readback.remember_publication(engine, record, scope, stamps, sha256=digest)
    if case == 'verified':
        engine.undo(operation['id'])
        recovered, = root.glob('.OpenCommanderUndo-*/example.txt')
        assert recovered.read_bytes() == payload and not target.exists()
    else:
        with pytest.raises(UndoConflict):
            engine.undo(operation['id'])
        assert target.read_bytes() == payload


@pytest.mark.parametrize('case', ('stale_once', 'local_change', 'provider_change'))
@pytest.mark.parametrize('operation_label', ('copy', 'move'))
def test_onedrive_folder_undo_rechecks_the_mount_after_verifying_the_provider(
        tmp_path, monkeypatch, case, operation_label):
    from opencommander import google_relocation, operations, provider_mounts

    engine = FileEngine(tmp_path / 'state')
    target = tmp_path / 'mount' / 'Copied folder'
    target.mkdir(parents=True)
    (target / 'Empty').mkdir()
    payload = target / 'file.txt'
    payload.write_bytes(b'Expected file')
    monkeypatch.setattr(provider_mounts, 'managed', lambda path: path == target)
    operation = engine.begin(operation_label)
    scope = dict(kind='onedrive', remote='fixture:QA', folder='')
    stamps = {'.': ['', 'folder-id', True, 0, '', {}, ''],
              'Empty': ['', 'empty-id', True, 0, '', {}, ''],
              'file.txt': ['', 'file-id', False, payload.stat().st_size, '', {}, '']}
    engine.record(operation, target, target, 'copy', cloud_publication=dict(scope=scope, stamps=stamps))
    record, = operation['records']
    assert record['snapshot_version'] == 2 and record['snapshot']
    restored_sources = []
    if operation_label == 'move':
        record['native_folder_verified'] = True
        record['drive_source'] = {'expected': 'Google source receipt'}
        monkeypatch.setattr(google_relocation, 'restore_proof',
                            lambda _engine, proof, *, frozen: restored_sources.append((proof, frozen)))

    if case == 'local_change':
        payload.write_bytes(b'Edited file')
    observed_stamps = dict(stamps)
    if case == 'provider_change':
        observed_stamps['file.txt'] = ['', 'different-id', False, payload.stat().st_size, '', {}, '']
    snapshots, provider_checks = [], []
    actual_snapshot = operations.recorded_snapshot

    def read_snapshot(record, path, check=None, *, state=None):
        snapshots.append(path)
        if len(snapshots) == 1 and case != 'local_change':
            return 'stale fingerprint'
        return actual_snapshot(record, path, check, state=state)

    def read_tree(_engine, _scope, path):
        provider_checks.append(path)
        return target.name, observed_stamps

    monkeypatch.setattr(operations, 'recorded_snapshot', read_snapshot)
    monkeypatch.setattr(cloud_readback, 'published_tree', read_tree)
    if case == 'stale_once':
        engine.undo(operation['id'])
        recovered, = target.parent.glob('.OpenCommanderUndo-*/Copied folder')
        assert (recovered / payload.name).read_bytes() == b'Expected file'
        assert (recovered / 'Empty').is_dir() and not target.exists()
        if operation_label == 'copy':
            assert snapshots == provider_checks == [target, target]
            assert not restored_sources
        else:
            assert snapshots == provider_checks == [target, target, target]
            assert restored_sources == [(record['drive_source'], target)]
    else:
        with pytest.raises(UndoConflict) as error:
            engine.undo(operation['id'])
        assert error.value.key == 'undo_target_changed'
        assert target.is_dir() and engine.history == [operation]
        assert payload.read_bytes() == (b'Edited file' if case == 'local_change' else b'Expected file')
        assert provider_checks == [target]
        assert snapshots == ([target, target] if case == 'local_change' else [target])
        assert not restored_sources


@pytest.mark.parametrize('case', ('mount_metadata', 'local_change', 'missing_hash', 'provider_change',
                                  'extra_directory', 'other_mount'))
def test_drive_folder_undo_verifies_provider_identity_and_mounted_bytes(tmp_path, monkeypatch, case):
    from opencommander import online_ui, provider_mounts, transfer_store

    engine = FileEngine(tmp_path / 'state')
    root = online_ui.mount_path(engine.state_dir, 'fixture')
    target = root / 'Copied folder'
    target.mkdir(parents=True)
    (target / 'Empty').mkdir()
    payload = target / 'file.txt'
    original = b'Expected file'
    payload.write_bytes(original)
    monkeypatch.setattr(provider_mounts, 'managed', lambda path: path == target)
    remote = 'fixture:QA'
    device = 'other:QA' if case == 'other_mount' else remote
    monkeypatch.setattr(transfer_store, 'mount_identity',
                        lambda path: dict(root=str(root), filesystem='fuse.rclone', device=device))
    operation = engine.begin('copy')
    scope = dict(kind='drive', remote=remote, folder='', config=str(engine.state_dir / 'online' / 'rclone.conf'))
    hashes = {} if case == 'missing_hash' else {'sha256': sha256(original).hexdigest()}
    stamps = {'.': ['', 'folder-id', True, 0, '', {}, ''],
              'Empty': ['', 'empty-id', True, 0, '', {}, ''],
              'file.txt': ['', 'file-id', False, len(original), '', hashes, '']}
    engine.record(operation, target, target, 'copy', cloud_publication=dict(scope=scope, stamps=stamps))
    seen = target.stat()
    os.utime(target, ns=(seen.st_atime_ns, seen.st_mtime_ns + 5_000_000_000))
    if case == 'local_change':
        payload.write_bytes(b'Adjusted file')
    if case == 'extra_directory':
        (target / 'Extra').mkdir()
    observed = dict(stamps)
    if case == 'provider_change':
        observed['Empty'] = ['', 'other-id', True, 0, '', {}, '']
    monkeypatch.setattr(cloud_readback, 'published_tree', lambda *_: (target.name, observed))

    if case == 'mount_metadata':
        engine.undo(operation['id'])
        recovered, = root.glob('.OpenCommanderUndo-*/Copied folder')
        assert (recovered / 'file.txt').read_bytes() == original
        assert (recovered / 'Empty').is_dir() and not target.exists()
    else:
        with pytest.raises(UndoConflict) as error:
            engine.undo(operation['id'])
        assert error.value.key == 'undo_target_changed'
        assert engine.history == [operation] and target.is_dir()
        assert payload.read_bytes() == (b'Adjusted file' if case == 'local_change' else original)
        assert not list(root.glob('.OpenCommanderUndo-*'))


@pytest.mark.parametrize('changed', ['directory_size', 'file_size', 'directory_id', 'directory_time', 'missing_child'])
def test_onedrive_publication_ignores_only_directory_size(tmp_path, monkeypatch, changed):
    engine = FileEngine(tmp_path / 'state')
    target = tmp_path / 'Copied folder'
    scope = dict(kind='onedrive')
    saved = {
        '.': ['', 'root-id', True, 20, 'initial-time', {}, ''],
        'Nested': ['', 'folder-id', True, 20, 'initial-time', {}, ''],
        'Nested/file.txt': ['', 'file-id', False, 20, 'initial-time', {}, ''],
    }
    observed = {path: stamp.copy() for path, stamp in saved.items()}
    if changed == 'directory_size':
        observed['.'][3] = -1
        observed['Nested'][3] = 0
    elif changed == 'file_size':
        observed['Nested/file.txt'][3] = 19
    elif changed == 'directory_id':
        observed['Nested'][1] = 'other-id'
    elif changed == 'directory_time':
        observed['Nested'][4] = 'later-time'
    else:
        del observed['Nested/file.txt']

    proof = dict(scope=scope, stamps=saved)
    record = dict(cloud_publication=proof)
    monkeypatch.setattr(cloud_readback, 'published_tree', lambda *_args: (target.name, observed))
    if changed == 'directory_size':
        cloud_readback.verify_undo_target(engine, target, proof)
        cloud_readback.remember_publication(engine, record, scope, observed)
        assert record['cloud_publication']['stamps']==observed
    else:
        with pytest.raises(UndoConflict, match='file changed or cannot be verified'):
            cloud_readback.verify_undo_target(engine, target, proof)
        with pytest.raises(SafetyError, match='Could not verify'):
            cloud_readback.remember_publication(engine, record, scope, observed)
        assert record['cloud_publication']==proof


@pytest.mark.parametrize('kind', ['iclouddrive', 'pcloud'])
def test_cloud_hash_readback_normalizes_icloud_names_only(monkeypatch, kind):
    filename = 'Prüfung.txt'
    digest = sha256(b'fixture bytes').hexdigest()
    reported = unicodedata.normalize('NFD', filename)
    scope = dict(kind=kind, remote='fixture:', folder='')
    monkeypatch.setattr(cloud_trash, 'provider_command',
                        lambda _scope: [sys.executable, '-c', f'print({digest + "  " + reported!r})'])
    if kind == 'iclouddrive':
        assert cloud_readback.read_sha256(scope, filename, lambda: None, error='Mismatch') == digest
    else:
        with pytest.raises(SafetyError, match='Mismatch'):
            cloud_readback.read_sha256(scope, filename, lambda: None, error='Mismatch')


@pytest.mark.parametrize('kind,key', [('dropbox', 'DropboxHash'), ('drive', 'MD5')])
def test_confirmed_cloud_copy_card_survives_late_cancel(tmp_path, monkeypatch, kind, key):
    source = tmp_path / 'receipt.txt'
    source.write_bytes(b'new contents')
    output = tmp_path / 'mount'
    output.mkdir()
    target = output / source.name
    target.write_bytes(b'old contents')
    scope = dict(kind=kind, remote='fixture:', folder='')
    prior = dict(Name=target.name, Path=target.name, ID='prior', IsDir=False, Size=target.stat().st_size)
    proof = list(cloud_trash.selection_stamp('', prior)[1:])
    binding = dict(scope=scope, replacements={str(source): proof})
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], output, 'keep', cloud_target=binding,
                                  replacements={str(source): drop_identity(target, directory=False)})

    def rows(_scope, parent, _cancel, **kwargs):
        if not target.exists() or target.read_bytes() != source.read_bytes():
            return [prior]
        digest = cloud_checksums.new_digest(cloud_readback.TARGET_ALGORITHMS[kind])
        digest.update(target.read_bytes())
        return [dict(prior, ID='published', Hashes={key: digest.hexdigest()})]

    def interrupt(*args, **kwargs):
        raise SystemExit('card not yet saved')

    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    monkeypatch.setattr(engine.transfers, 'finish', interrupt)
    with pytest.raises(SystemExit, match='card not yet saved'):
        resumable_copy.transfer(engine, job['id'])
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    saved['progress'] = dict(saved['completion']['progress'], files_done=0, phase='copying')
    reopened.transfers.save(saved)
    operation, = reopened.history
    record, = operation['records']
    backup = Path(record['backup'])
    def identities():
        return [(p.stat().st_ino, p.stat().st_ctime_ns, sha256(p.read_bytes()).digest())
                for p in (source, target, backup)]
    before = identities()
    assert backup.read_bytes() == b'old contents' and target.read_bytes() == source.read_bytes()
    monkeypatch.setattr(cloud_trash, 'fresh_rows', lambda *a, **kw: pytest.fail('unexpected provider request'))
    resumable_copy.discard(reopened, job['id'])
    final = FileEngine(engine.state_dir)
    card, = final.transfers.finished_cards()
    assert card['status'] == 'complete' and card['progress']['files_done'] == card['progress']['files_total'] == 1
    assert identities() == before and final.history == [operation] and not final.transfers.jobs()
    saved['roots'][0]['size'] = None
    assert resumable_copy.committed_progress(saved, operation)['bytes_unknown']
    record['cloud_publication']['stamps'] = None
    assert resumable_copy.committed_progress(saved, operation) is None


@pytest.mark.parametrize('kind,key', [('onedrive', 'QuickXorHash'), ('dropbox', 'DropboxHash'), ('drive', 'MD5')])
def test_cloud_move_keeps_source_and_backup_until_provider_confirms_publication(tmp_path, monkeypatch, kind, key):
    source = tmp_path / 'file.txt'
    payload, old = b'original bytes', b'older contents'
    source.write_bytes(payload)
    output = tmp_path / 'mount'
    output.mkdir()
    target = output / source.name
    target.write_bytes(old)
    item = dict(Name=target.name, Path=target.name, ID='prior', IsDir=False, Size=len(old))
    scope = dict(kind=kind, remote='fixture:', folder='')
    proof = list(cloud_trash.selection_stamp('', item)[1:])
    binding = dict(scope=scope, replacements={str(source): proof})
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], output, 'keep', move=True, cloud_target=binding,
                                  replacements={str(source): drop_identity(target, directory=False)})
    confirmed = False
    published_id = 'published'
    algorithm = cloud_readback.TARGET_ALGORITHMS[kind]

    def rows(_scope, parent, _cancel, **_kwargs):
        assert parent == ''
        if not target.exists() or target.read_bytes() != payload:
            return [item]
        digest = cloud_checksums.new_digest(algorithm)
        digest.update(payload if confirmed else b'corrupt bytes!')
        return [dict(item, ID=published_id, Size=len(payload), Hashes={key: digest.hexdigest()})]

    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    monkeypatch.setattr(cloud_readback, 'server_sha256', lambda *_: pytest.fail('Provider already supplies a checksum'))
    with pytest.raises(SafetyError, match='Could not verify'):
        resumable_copy.transfer(engine, job['id'])
    saved = engine.transfers.get(job['id'])
    root, = saved['roots']
    assert saved['status'] == 'blocked' and root['status'] == 'published'
    assert source.read_bytes() == target.read_bytes() == payload
    assert Path(root['backup']).read_bytes() == old
    assert engine.history[-1]['records'][0]['kind'] == 'copy'
    assert algorithm in engine.transfers.file(job['id'], 0, '.')['target_hashes']

    resumed = FileEngine(engine.state_dir)
    monkeypatch.setattr(resumed, 'publish', lambda *_a, **_k: pytest.fail('Published bytes were uploaded again'))
    monkeypatch.setattr(resumable_copy, 'write_rest', lambda *_a: pytest.fail('Published bytes were rewritten'))
    confirmed = True
    report = resumed.report_transfer
    def replace_during_cleanup(phase, name=''):
        nonlocal published_id
        report(phase, name)
        if phase == 'cleanup':
            published_id = 'replacement-during-cleanup'
    monkeypatch.setattr(resumed, 'report_transfer', replace_during_cleanup)
    with pytest.raises(SafetyError, match='Could not verify'):
        resumable_copy.transfer(resumed, job['id'])
    saved = resumed.transfers.get(job['id'])
    [root] = saved['roots']
    assert saved['status'] == 'blocked' and root['status'] == 'cleanup'
    retained_source = Path(root['source_backup'])
    assert retained_source.read_bytes() == target.read_bytes() == payload
    restarted = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError, match='Could not verify'):
        resumable_copy.transfer(restarted, job['id'])
    assert retained_source.read_bytes() == payload and Path(root['backup']).read_bytes() == old
    published_id = 'published'
    monkeypatch.setattr(resumed, 'report_transfer', report)
    operation = resumable_copy.transfer(resumed, job['id'])
    assert operation['records'][0]['kind'] == 'move'
    assert target.read_bytes() == payload and not source.exists()
    published_id = 'replacement-with-identical-content'
    restarted = FileEngine(engine.state_dir)
    with pytest.raises(UndoConflict, match='file changed or cannot be verified'):
        restarted.undo(operation['id'])
    assert not source.exists() and target.read_bytes() == payload
    assert Path(operation['records'][0]['backup']).read_bytes() == old
    published_id = 'published'
    restarted.undo(operation['id'])
    assert source.read_bytes() == payload and target.read_bytes() == old


@pytest.mark.parametrize('change', ['none', 'during-move'])
@pytest.mark.parametrize('folder_move', [False, True], ids=['file', 'folder'])
def test_same_cloud_move_confirms_the_original_object_and_saves_undo_proof(tmp_path, monkeypatch, change, folder_move):
    source = tmp_path / ('Quelle' if folder_move else 'Quelle.txt')
    payload = b'same mount move content'
    if folder_move:
        source.mkdir()
    def content_path(root):
        return root / 'Teil.txt' if folder_move else root
    content_path(source).write_bytes(payload)
    directory = tmp_path / 'Destination'
    directory.mkdir()
    target = directory / source.name
    profile_scope = dict(kind='onedrive', remote='fixture:')
    scope = dict(profile_scope, folder=directory.name, folder_id='parent')
    item = dict(Name=source.name, Path=source.name, ID='object-id', IsDir=folder_move, Size=-1 if folder_move else len(payload))
    child = dict(Name='Teil.txt', Path='Teil.txt', ID='child-id', IsDir=False, Size=len(payload))
    folder = dict(Name=directory.name, Path=directory.name, ID='parent', IsDir=True, Size=-1)
    version = dict(scope=profile_scope, relative=source.name, external=False, profile='fixture',
                   stamp=list(cloud_trash.selection_stamp('identity', item)))
    observed = child if folder_move else item
    observed_id = 'new-id' if change == 'during-move' else observed['ID']

    def rows(_scope, parent, _cancel, **_kwargs):
        if not parent:
            return [folder, item] if source.exists() else [folder]
        if folder_move and parent == source.name:
            return [child]
        if folder_move and parent == f'{directory.name}/{source.name}':
            return [dict(child, ID=observed_id)]
        assert parent == directory.name
        return [dict(item, ID=item['ID'] if folder_move else observed_id,
                     ModTime='2026-12-13T12:00:00Z')] if target.exists() else []

    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    monkeypatch.setattr(resumable_copy, 'same_mount', lambda *_: True)
    engine = FileEngine(tmp_path / 'state')
    monkeypatch.setattr(engine, 'copy_file', lambda *_: pytest.fail('Expected a same-mount rename'))
    job = engine.transfers.create([source], directory, 'keep', move=True,
                                  cloud_sources={str(source): version}, cloud_target=dict(scope=scope, profile='fixture'))
    if change == 'during-move':
        with pytest.raises(SafetyError, match='Could not verify'):
            resumable_copy.transfer(engine, job['id'])
        [root] = engine.transfers.get(job['id'])['roots']
        assert root['status'] == 'renamed'
        assert content_path(target).read_bytes() == payload and not source.exists()
        [operation] = engine.history
        assert operation['records'][0]['cloud_publication']['stamps'] is None
        observed_id = observed['ID']
    operation = resumable_copy.transfer(engine, job['id'])
    assert content_path(target).read_bytes() == payload and not source.exists()
    [record] = operation['records']
    assert record['cloud_publication']['stamps']['.'][1] == item['ID']

    observed_id = 'replacement-after-move'
    restarted = FileEngine(engine.state_dir)
    with pytest.raises(UndoConflict):
        restarted.undo(operation['id'])
    assert content_path(target).read_bytes() == payload and not source.exists()
    observed_id = observed['ID']
    restarted.undo(operation['id'])
    assert content_path(source).read_bytes() == payload and not target.exists()


@pytest.mark.parametrize('change', ['none', 'extra', 'missing', 'changed_during_hash'])
def test_cloud_folder_readback_checks_all_paths_and_hashes(tmp_path, monkeypatch, change):
    source = tmp_path / 'Folder'
    source.mkdir()
    contents = b'test bytes'
    (source / 'a.txt').write_bytes(contents)
    (source / 'Empty').mkdir()
    output = tmp_path / 'mount'
    output.mkdir()
    target = output / 'Folder'
    scope = dict(kind='pcloud', remote='fixture:', folder='')
    root = dict(Name='Folder', Path='Folder', ID='published', IsDir=True, Size=-1)
    rows_after = [dict(Name='a.txt', Path='a.txt', ID='file', IsDir=False, Size=len(contents)),
                  dict(Name='Empty', Path='Empty', ID='empty', IsDir=True, Size=-1)]
    if change == 'extra':
        rows_after.append(dict(rows_after[0], Name='Extra.txt', Path='Extra.txt', ID='extra'))
    elif change == 'missing':
        rows_after.pop()
    counts = []

    def rows(_scope, parent, _cancel, *, recursive=False, **_kwargs):
        if parent == '':
            return [root] if target.exists() else []
        assert parent == 'Folder' and recursive
        return list(rows_after)

    def readback(_engine, actual, path):
        assert actual == scope and path == 'Folder/a.txt'
        counts.append(path)
        if change == 'changed_during_hash':
            rows_after[0] = dict(rows_after[0], ID='replacement')
        return sha256(contents).hexdigest()

    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    monkeypatch.setattr(cloud_readback, 'server_sha256', readback)
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], output, 'keep', move=True, cloud_target=dict(scope=scope))
    if change == 'none':
        result = resumable_copy.transfer(engine, job['id'])
        assert result['records'][0]['kind'] == 'move'
        assert not source.exists() and (target / 'Empty').is_dir()
    else:
        with pytest.raises(SafetyError, match='Could not verify'):
            resumable_copy.transfer(engine, job['id'])
        assert engine.transfers.get(job['id'])['status'] == 'blocked'
        assert (source / 'a.txt').read_bytes() == contents
    assert (target / 'a.txt').read_bytes() == contents
    assert counts == (['Folder/a.txt'] if change in ('none', 'changed_during_hash') else [])


def test_onedrive_conditional_move_reports_provider_name_conflict(monkeypatch):
    import json
    from types import SimpleNamespace

    from opencommander import onedrive_batch_rename as graph

    def send(method, path, *, body, headers):
        assert method == 'PATCH'
        assert path == '/v1.0/drives/drive/items/staged'
        assert headers['If-Match'] == '"staged-version"'
        assert json.loads(body) == {
            'name': 'Upload.txt',
            'parentReference': {'driveId': 'drive', 'id': 'target-folder'},
        }

    def connection(host, *, timeout):
        assert host == graph.HOSTS['global'] and timeout > 0
        return SimpleNamespace(request=send, getresponse=lambda: SimpleNamespace(status=409), close=lambda: None)

    monkeypatch.setattr(graph.http.client, 'HTTPSConnection', connection)
    with pytest.raises(graph.NameOccupied, match='name is already in use'):
        graph.request(graph.HOSTS['global'], 'synthetic-token', 'drives/drive/items/staged',
                      name='Upload.txt', etag='"staged-version"', parent=['drive', 'target-folder'])


def test_onedrive_readback_requires_the_staged_item_id_even_when_bytes_match(tmp_path, monkeypatch):
    engine = FileEngine(tmp_path / 'state')
    engine.transfer_metrics = {}
    target = tmp_path / 'Upload.txt'
    payload = b'Identical test bytes'
    digest = sha256(payload).hexdigest()
    job = dict(id='upload', roots=[{}])
    stamp = ['', 'other-item', False, len(payload), '', {'sha256': digest}, '']
    checkpoint = dict(source=[stat.S_IFREG, len(payload), 0], complete=True, digest=digest)
    monkeypatch.setattr(engine.transfers, 'file_checkpoints', lambda *_: {'.': checkpoint})
    monkeypatch.setattr(cloud_readback, 'published_tree', lambda *args, **kwargs: (target.name, {'.': stamp}))

    with pytest.raises(ConflictChanged, match='name is already in use'):
        cloud_readback.verify(engine, job, 0, target, {'kind': 'onedrive'}, expected_item_id='staged-item')
    assert not engine.transfer_metrics['provider_files_checked']
    stamp[1] = 'staged-item'
    assert cloud_readback.verify(engine, job, 0, target, {'kind': 'onedrive'}, expected_item_id='staged-item') == {'.': stamp}


@pytest.mark.parametrize('creation', ['new_file', 'new_folder'])
@pytest.mark.parametrize('listing', ['delayed', 'missing', 'changed'])
def test_managed_cloud_creation_waits_for_delayed_listing(tmp_path, monkeypatch, creation, listing):
    import stat

    engine = FileEngine(tmp_path / 'state')
    engine.transfer_metrics = {}
    directory = creation == 'new_folder'
    target = tmp_path / 'New object'
    job = {'id': 'creation', creation: target.name, 'roots': []}
    scope = dict(kind='drive')
    empty = sha256(b'').hexdigest()
    checkpoint = dict(source=[stat.S_IFDIR if directory else stat.S_IFREG, 0, 0],
                      complete=True, digest=empty)
    stamp = ['', 'published-id', directory, 0, '', {'sha256': empty}, '']
    monkeypatch.setattr(engine.transfers, 'file_checkpoints', lambda *_: {'.': checkpoint})
    monkeypatch.setattr(engine.cancel, 'wait', lambda _: False)
    lookups = []

    def published_tree(_engine, _scope, _target, *, allow_missing):
        assert allow_missing
        lookups.append(target)
        if listing == 'changed':
            return target.name, {'.': ['', 'wrong-type', not directory, 0, '', {}, '']}
        return target.name, {'.': stamp} if listing == 'delayed' and len(lookups) == 4 else {}

    monkeypatch.setattr(cloud_readback, 'published_tree', published_tree)
    if listing == 'delayed':
        assert cloud_readback.verify(engine, job, 0, target, scope) == {'.': stamp}
        assert len(lookups) == 4
    else:
        expected = cloud_readback.WAITING if listing == 'missing' else cloud_readback.UNCONFIRMED
        with pytest.raises(SafetyError) as error:
            cloud_readback.verify(engine, job, 0, target, scope)
        assert str(error.value) == expected
        assert len(lookups) == (5 if listing == 'missing' else 1)


@pytest.mark.parametrize('listing', ['delayed', 'missing_child', 'extra_child', 'changed_root', 'changed_child'])
def test_managed_onedrive_folder_waits_for_its_complete_listing(tmp_path, monkeypatch, listing):
    engine = FileEngine(tmp_path / 'state')
    engine.transfer_metrics = {}
    destination = tmp_path / 'Transferred folder'
    payload = b'published bytes'
    digest = sha256(payload).hexdigest()
    checkpoints = {
        '.': dict(source=[stat.S_IFDIR, 0, 0], complete=True),
        'Empty': dict(source=[stat.S_IFDIR, 0, 0], complete=True),
        'file.txt': dict(source=[stat.S_IFREG, len(payload), 0], complete=True, digest=digest),
    }
    complete = {
        '.': ['', 'folder-id', True, 0, '', {}, ''],
        'Empty': ['', 'empty-id', True, 0, '', {}, ''],
        'file.txt': ['', 'file-id', False, len(payload), '', {'sha256': digest}, ''],
    }
    partial = {path: stamp for path, stamp in complete.items() if path != 'Empty'}
    if listing == 'extra_child':
        partial['Unrelated'] = ['', 'unrelated-id', True, 0, '', {}, '']
    if listing == 'changed_root':
        partial['.'] = ['', 'previous-root-id', True, 0, '', {}, '']
    if listing == 'changed_child':
        partial['file.txt'] = ['', 'previous-file-id', False, len(payload), '', {'sha256': digest}, '']
    calls = []

    def published_tree(_engine, _scope, _target, *, allow_missing):
        assert allow_missing
        calls.append(destination)
        return destination.name, partial if len(calls) == 1 or listing == 'missing_child' else complete

    monkeypatch.setattr(engine.transfers, 'file_checkpoints', lambda *_: checkpoints)
    monkeypatch.setattr(engine.cancel, 'wait', lambda _: False)
    monkeypatch.setattr(cloud_readback, 'published_tree', published_tree)
    monkeypatch.setattr(cloud_readback, 'server_sha256', lambda *_: pytest.fail('Expected a provider checksum'))
    job = dict(id='publication', roots=[])
    scope = dict(kind='onedrive')
    if listing == 'delayed':
        assert cloud_readback.verify(engine, job, 0, destination, scope) == complete
        assert len(calls) == 2
        assert engine.transfer_metrics['provider_bytes_checked'] == len(payload)
    else:
        with pytest.raises(SafetyError, match='Could not verify'):
            cloud_readback.verify(engine, job, 0, destination, scope)
        assert len(calls) == {'missing_child': 3, 'extra_child': 1, 'changed_root': 2, 'changed_child': 2}[listing]
        assert engine.transfer_metrics['provider_bytes_checked'] == 0


def test_cloud_move_checks_source_again_after_network_readback(tmp_path, monkeypatch):
    source = tmp_path / 'file.txt'
    original = b'original bytes'
    source.write_bytes(original)
    output = tmp_path / 'mount'
    output.mkdir()
    target = output / source.name
    scope = dict(kind='pcloud', remote='fixture:', folder='')
    stamp = dict(Name=target.name, Path=target.name, ID='published', IsDir=False, Size=len(original))
    monkeypatch.setattr(cloud_trash, 'fresh_rows', lambda *_args, **_kwargs: [stamp] if target.exists() else [])

    def readback(*_args):
        source.write_bytes(b'edited during provider verification')
        return sha256(original).hexdigest()

    monkeypatch.setattr(cloud_readback, 'server_sha256', readback)
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], output, 'keep', move=True, cloud_target=dict(scope=scope))
    with pytest.raises(SafetyError, match='Changed source retained'):
        resumable_copy.transfer(engine, job['id'])
    assert source.read_bytes() == b'edited during provider verification'
    assert target.read_bytes() == original
    assert not list(tmp_path.glob('.OpenCommanderMove-*'))


@pytest.mark.skipif(not sys.platform.startswith('linux'), reason='Linux managed cloud mounts')
@pytest.mark.parametrize('start,end', [('drive', 'dropbox'), ('dropbox', 'drive')])
@pytest.mark.parametrize('stop', ['cleanup', 'done', 'normal'])
def test_cross_cloud_replacement_recovery(tmp_path, monkeypatch, start, end, stop):
    roots = {kind: tmp_path / kind for kind in (start, end)}
    for path in roots.values():
        path.mkdir()
    source, target = (roots[k] / 'test.txt' for k in (start, end))
    source.write_bytes(b'new file')
    target.write_bytes(b'previous file')
    originals = [p.stat().st_ino for p in (source, target)]
    scopes = {kind: dict(kind=kind, remote=kind + ':') for kind in roots}

    changed_id = None

    def rows(scope, parent, _cancel, **kw):
        kind = scope['kind']
        directory = roots[kind] / parent
        if not directory.exists():
            return []
        result = []
        for p in directory.iterdir():
            item = dict(Name=p.name, Path=p.name, ID=str(p.stat().st_ino), Size=p.stat().st_size, IsDir=p.is_dir())
            if p == changed_id:
                item['ID'] = 'different-provider-object'
            if p.is_file():
                digest = cloud_checksums.new_digest(cloud_readback.TARGET_ALGORITHMS[kind])
                digest.update(p.read_bytes())
                item['Hashes'] = {'MD5' if kind == 'drive' else 'DropboxHash': digest.hexdigest()}
            result.append(item)
        return result

    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    monkeypatch.setattr(resumable_copy, 'same_mount', lambda *_: False)
    version = dict(scope=scopes[start], external=False, relative=source.name, profile=start,
                   stamp=list(cloud_trash.selection_stamp('identity', rows(scopes[start], '', None)[0])))
    binding = dict(scope=dict(scopes[end], folder=''), profile=end,
                   replacements={str(source): cloud_trash.fresh_stamp(scopes[end], '', target.name, None)})
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], target.parent, 'keep', move=True, cloud_target=binding,
                                  cloud_sources={str(source): version},
                                  replacements={str(source): drop_identity(target, directory=False)})
    save = engine.transfers.save

    def interrupt(state):
        save(state)
        if state.get('roots') and state['roots'][0]['status'] == stop:
            raise SystemExit('interrupted')

    if stop == 'normal':
        resumable_copy.transfer(engine, job['id'])
    else:
        monkeypatch.setattr(engine.transfers, 'save', interrupt)
        with pytest.raises(SystemExit, match='interrupted'):
            resumable_copy.transfer(engine, job['id'])
    reopened = FileEngine(engine.state_dir)
    op, = reopened.history
    record, = op['records']
    backups = [Path(record['source_backup']), Path(record['backup'])]
    assert [p.stat().st_ino for p in backups] == originals

    def contents():
        return [(p.stat().st_ino, p.stat().st_ctime_ns, p.read_bytes()) for p in [target, *backups]]
    before = contents()
    if stop != 'normal':
        for changed_id in [target, *backups]:
            with pytest.raises(SafetyError):
                resumable_copy.discard(reopened, job['id'])
            assert contents() == before and not source.exists()
            reopened = FileEngine(engine.state_dir)
        changed_id = None
        resumable_copy.discard(reopened, job['id'])
    final = FileEngine(engine.state_dir)
    assert before == contents() and not source.exists()
    card, = final.transfers.finished_cards()
    assert card['status'] == 'complete'
    assert card['progress']['files_done'] == card['progress']['files_total'] == 1
    from opencommander import cross_cloud_move
    rename = cross_cloud_move.rename_new
    interrupt_at = ['cleanup', 'done', 'normal'].index(stop)
    calls = []

    def after_rename(origin, destination):
        rename(origin, destination)
        calls.append(origin)
        if len(calls) == interrupt_at + 1:
            raise SystemExit('interrupted undo')

    monkeypatch.setattr(cross_cloud_move, 'rename_new', after_rename)
    with pytest.raises(SystemExit, match='interrupted undo'):
        final.undo(op['id'])
    FileEngine(engine.state_dir).undo(op['id'])
    assert len(calls) == 3
    assert [p.stat().st_ino for p in (source, target)] == originals
    assert source.read_bytes() == b'new file' and target.read_bytes() == b'previous file'
    assert not FileEngine(engine.state_dir).history
