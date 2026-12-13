import hashlib

import pytest

from opencommander import cloud_trash, resumable_copy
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
