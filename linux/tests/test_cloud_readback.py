from hashlib import sha256
from pathlib import Path
import sys
import unicodedata

import pytest

from opencommander import cloud_checksums, cloud_readback, cloud_trash, resumable_copy
from opencommander.operations import FileEngine, SafetyError
from opencommander.transfer_store import drop_identity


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
    algorithm = cloud_readback.TARGET_ALGORITHMS[kind]

    def rows(_scope, parent, _cancel, **_kwargs):
        assert parent == ''
        if not target.exists() or target.read_bytes() != payload:
            return [item]
        digest = cloud_checksums.new_digest(algorithm)
        digest.update(payload if confirmed else b'corrupt bytes!')
        return [dict(item, ID='published', Size=len(payload), Hashes={key: digest.hexdigest()})]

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
    operation = resumable_copy.transfer(resumed, job['id'])
    assert operation['records'][0]['kind'] == 'move'
    assert target.read_bytes() == payload and not source.exists()
    resumed.undo(operation['id'])
    assert source.read_bytes() == payload and target.read_bytes() == old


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
