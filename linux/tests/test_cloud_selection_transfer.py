import hashlib

import pytest

from opencommander import cloud_checksums, cloud_trash, resumable_copy
from opencommander.operations import Cancelled, FileEngine, SafetyError


@pytest.mark.parametrize('change', ['none', 'during_copy', 'while_paused'])
def test_cloud_folder_transfer_checks_nested_file_before_publication(tmp_path, monkeypatch, change):
    source = tmp_path / 'cloud' / 'Folder'
    child = source / 'Nested' / 'File.txt'
    child.parent.mkdir(parents=True)
    child.write_bytes(b'original')
    (source / 'Empty').mkdir()
    output = tmp_path / 'output'
    output.mkdir()
    previous = output / source.name
    previous.mkdir()
    (previous / 'Existing.txt').write_bytes(b'previous')
    root = dict(Name=source.name, Path=source.name, ID='id:root', Size=-1, IsDir=True)
    files = [
        dict(Name='Empty', Path='Empty', ID='id:empty', Size=-1, IsDir=True),
        dict(Name='Nested', Path='Nested', ID='id:nested', Size=-1, IsDir=True),
        dict(Name=child.name, Path='Nested/File.txt', ID='id:file', Size=8, IsDir=False,
             Hashes={'sha256': hashlib.sha256(b'original').hexdigest()}),
    ]
    version = dict(scope=dict(kind='dropbox'), relative=root['Name'], external=False,
                   stamp=list(cloud_trash.selection_stamp('config', root)))

    def rows(_scope, folder, _cancel, *, deadline=None, recursive=False):
        assert folder == (source.name if recursive else '')
        return files if recursive else [root]

    monkeypatch.setattr(cloud_trash, 'fresh_rows', rows)
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], output, 'replace', cloud_sources={str(source): version})

    def replace_nested_item():
        # The folder itself and the mounted bytes still look unchanged.
        files[-1] = dict(files[-1], ID='id:replacement')

    original_copy = engine.copy_file

    def interrupted_copy(path, target):
        original_copy(path, target)
        if path == source:
            if change == 'during_copy':
                replace_nested_item()
            elif change == 'while_paused':
                engine.pause.set()
                raise Cancelled('paused after last file')

    monkeypatch.setattr(engine, 'copy_file', interrupted_copy)
    if change == 'none':
        operation = resumable_copy.transfer(engine, job['id'])
        assert (previous / 'Nested' / child.name).read_bytes() == b'original'
        assert list((previous / 'Empty').iterdir()) == []
        assert not (previous / 'Existing.txt').exists()
        assert operation['records'][0]['backup']
        assert engine.transfers.get(job['id']) is None
        return
    if change == 'while_paused':
        with pytest.raises(Cancelled):
            resumable_copy.transfer(engine, job['id'])
        engine = FileEngine(engine.state_dir)
        assert engine.transfers.get(job['id'])['status'] == 'paused'
        assert engine.transfers.file(job['id'], 0, 'Nested/File.txt')['complete']
        assert engine.transfers.drive_tree(job['id'], 0)['stamps']['Nested/File.txt'][1] == 'id:file'
        replace_nested_item()

    with pytest.raises(SafetyError, match='Cloud selection changed'):
        resumable_copy.transfer(engine, job['id'])
    assert engine.transfers.get(job['id'])['status'] == 'blocked'
    assert (previous / 'Existing.txt').read_bytes() == b'previous'
    assert not (previous / 'Nested').exists()
    assert child.read_bytes() == b'original'


@pytest.mark.parametrize('kind,change,allowed', [
    ('onedrive', 'size_before_copy', True),
    ('onedrive', 'directory_size', True),
    ('onedrive', 'directory_identity', False),
    ('onedrive', 'directory_revision', False),
    ('onedrive', 'child_revision', False),
    ('dropbox', 'directory_size', False),
])
def test_cloud_folder_download_with_updated_provider_metadata(tmp_path, monkeypatch, kind, change, allowed):
    source = tmp_path / 'Source'
    nested = source / 'Nested'
    nested.mkdir(parents=True)
    (nested / 'File.txt').write_bytes(b'original')
    output = tmp_path / 'Output'
    output.mkdir()
    folder = dict(Name=source.name, Path=source.name, ID='root-id', Size=0, IsDir=True, ModTime='initial')
    rows = [
        dict(Name=nested.name, Path=nested.name, ID='nested-id', Size=0, IsDir=True, ModTime='initial'),
        dict(Name='File.txt', Path='Nested/File.txt', ID='file-id', Size=8, IsDir=False, ModTime='initial'),
    ]
    version = dict(scope=dict(kind=kind), relative=source.name, external=False,
                   stamp=list(cloud_trash.selection_stamp('config', folder)))
    if change == 'size_before_copy':
        folder['Size'] = 8
    monkeypatch.setattr(cloud_trash, 'fresh_rows',
                        lambda _scope, _parent, _cancel, **options: rows if options.get('recursive') else [folder])
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], output, 'keep', cloud_sources={str(source): version})
    copy = engine.copy_file

    def copy_then_update_provider(path, target):
        copy(path, target)
        if path != source:
            return
        folder['Size'] = 8
        rows[0]['Size'] = 8
        if change == 'directory_identity':
            folder['ID'] = 'replacement-id'
        if change == 'directory_revision':
            folder['ModTime'] = 'updated'
        if change == 'child_revision':
            rows[1]['ModTime'] = 'updated'

    monkeypatch.setattr(engine, 'copy_file', copy_then_update_provider)
    if allowed:
        operation = resumable_copy.transfer(engine, job['id'])
        assert (output / source.name / 'Nested' / 'File.txt').read_bytes() == b'original'
        assert operation['records'][0]['kind'] == 'copy'
        assert engine.transfers.get(job['id']) is None
    else:
        with pytest.raises(SafetyError, match='Cloud selection changed'):
            resumable_copy.transfer(engine, job['id'])
        assert engine.transfers.get(job['id'])['status'] == 'blocked'
        assert not (output / source.name).exists()
    assert (nested / 'File.txt').read_bytes() == b'original'


@pytest.mark.parametrize('kind,name,expected', [
    ('onedrive', 'QuickXorHash', '0000000000000000000000000100000000000000'),
    ('dropbox', 'DropboxHash', '1406e05881e299367766d313e26c05564ec91bf721d31726bd6e46e60689539a'),
    ('drive', 'MD5', '93b885adfe0da089cdf634904fd59f71'),
])
@pytest.mark.parametrize('resumed,bad_bytes', [(False, False), (False, True), (True, False), (True, True)])
def test_cloud_move_verifies_provider_hash_on_copy_and_legacy_resume(
    tmp_path, monkeypatch, kind, name, expected, resumed, bad_bytes
):
    original = b'\x01' if bad_bytes else b'\0'
    source = tmp_path / 'source.txt'
    source.write_bytes(original)
    output = tmp_path / 'output'
    output.mkdir()
    target = output / source.name
    target.write_bytes(b'prior destination')
    row = dict(Name=source.name, Path=source.name, ID='original', Size=1, IsDir=False, Hashes={name: expected})
    version = dict(scope=dict(kind=kind), relative=source.name, external=False,
                   stamp=list(cloud_trash.selection_stamp('config', row)))
    monkeypatch.setattr(cloud_trash, 'fresh_rows', lambda *_args, **_kwargs: [row])
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], output, 'replace', move=True, cloud_sources={str(source): version})

    if resumed:
        def pause_after_copy(phase, _name=''):
            if phase == 'publishing':
                engine.pause.set()
                raise Cancelled('pause before publication')

        with monkeypatch.context() as patch:
            patch.setattr(cloud_checksums, 'provider_checksum', lambda _stamp: (None, None))
            patch.setattr(engine, 'report_transfer', pause_after_copy)
            with pytest.raises(Cancelled):
                resumable_copy.transfer(engine, job['id'])
        engine = FileEngine(engine.state_dir)
        checkpoint = engine.transfers.file(job['id'], 0, '.')
        assert checkpoint['complete'] and 'provider_digest' not in checkpoint
        monkeypatch.setattr(resumable_copy, 'write_rest', lambda *_: pytest.fail('Existing staged file was rewritten'))

    if bad_bytes:
        with pytest.raises(SafetyError, match='Cloud selection changed'):
            resumable_copy.transfer(engine, job['id'])
        assert engine.transfers.get(job['id'])['status'] == 'blocked'
        assert target.read_bytes() == b'prior destination' and source.read_bytes() == original
    else:
        operation = resumable_copy.transfer(engine, job['id'])
        assert target.read_bytes() == original and not source.exists()
        assert operation['records'][0]['kind'] == 'move'
