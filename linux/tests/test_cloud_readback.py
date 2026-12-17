from hashlib import sha256
from pathlib import Path
import sys
import unicodedata

import pytest

from opencommander import cloud_checksums, cloud_readback, cloud_trash, resumable_copy
from opencommander.operations import FileEngine, SafetyError, UndoConflict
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
