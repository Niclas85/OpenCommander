from pathlib import Path
import io
import tarfile
import libarchive
import pytest
from opencommander.archives import open_archive, is_archive
from opencommander.filesystem import archive_listing
from opencommander.operations import FileEngine, checked_members, SafetyError
from opencommander.properties_ui import properties


@pytest.mark.parametrize('kind,filter,suffix,label', [
    ('ustar', None, '.tar', 'TAR'), ('ustar', 'gzip', '.tgz', 'TAR.GZ'),
    ('ustar', 'gzip', '.tar.gz', 'TAR.GZ'), ('ustar', 'bzip2', '.tar.bz2', 'TAR.BZ2'),
    ('ustar', 'xz', '.tar.xz', 'TAR.XZ'), ('ustar', 'zstd', '.tar.zst', 'TAR.ZST'),
    ('7zip', None, '.7z', '7Z'),
])
def test_native_archive_browse_preview_extract_and_undo(tmp_path, kind, filter, suffix, label):
    archive_path = tmp_path / ('fixture' + suffix)
    contents = b'archive fixture content'
    with libarchive.file_writer(str(archive_path), kind, filter) as writer:
        writer.add_file_from_memory('folder/hello.txt', len(contents), contents)
    assert is_archive(archive_path)
    root = archive_listing(archive_path)
    assert root[0].name == 'folder' and root[0].directory
    child = archive_listing(archive_path, 'folder/')[0]
    assert child.member == 'folder/hello.txt'
    directory_info = properties(root[0])
    file_info = properties(child)
    assert directory_info['archive_bytes'] == len(contents) and directory_info['archive_entries'] == 1
    assert file_info['archive_format'] == label and file_info['size'] == len(contents)
    assert file_info['compressed'] is None and file_info['readonly']
    with open_archive(archive_path) as archive:
        checked_members(archive)
        with archive.open(archive.getinfo(child.member)) as stream:
            assert stream.read() == contents
    destination = tmp_path / 'out'; destination.mkdir()
    engine = FileEngine(tmp_path / 'state')
    engine.extract_zip(archive_path, destination)
    assert (destination / 'folder/hello.txt').read_bytes() == contents
    engine.undo()
    assert not (destination / 'folder').exists()
    assert archive_path.exists()


def test_real_rar5_fixture_browse_and_extract(tmp_path):
    archive_path = Path(__file__).parent / 'fixtures/rar5-stored.rar'
    entries = archive_listing(archive_path)
    assert entries[0].name == 'helloworld.txt' and entries[0].size == 29
    assert properties(entries[0])['archive_format'] == 'RAR'
    assert properties(entries[0])['size'] == 29
    destination = tmp_path / 'out'; destination.mkdir()
    engine = FileEngine(tmp_path / 'state')
    engine.extract_zip(archive_path, destination)
    assert (destination / 'helloworld.txt').stat().st_size == 29
    engine.undo()
    assert not (destination / 'helloworld.txt').exists()


@pytest.mark.parametrize('attack', ['traversal', 'symlink', 'hardlink', 'special', 'duplicate'])
def test_tar_rejects_unsafe_members_before_publishing(tmp_path, attack):
    archive_path = tmp_path / 'unsafe.tgz'
    with tarfile.open(archive_path, 'w:gz') as archive:
        regular = tarfile.TarInfo('safe.txt'); regular.size=4
        archive.addfile(regular, io.BytesIO(b'safe'))
        bad = tarfile.TarInfo('../escape' if attack == 'traversal' else 'safe.txt' if attack == 'duplicate' else 'bad')
        if attack in ('symlink', 'hardlink'):
            bad.type = tarfile.SYMTYPE if attack == 'symlink' else tarfile.LNKTYPE
            bad.linkname = '../escape'
        elif attack == 'special':
            bad.type = tarfile.FIFOTYPE
        archive.addfile(bad)
    destination = tmp_path / 'out'; destination.mkdir()
    engine = FileEngine(tmp_path / 'state')
    with pytest.raises(SafetyError):
        engine.extract_zip(archive_path, destination)
    assert not list(destination.iterdir())
    assert not (tmp_path / 'escape').exists()
    assert not engine.history


def test_tar_dot_paths_and_selected_subdirectory(tmp_path):
    archive_path = tmp_path / 'fixture.tar'
    with tarfile.open(archive_path, 'w') as archive:
        for name in ('./', './folder'):
            directory = tarfile.TarInfo(name)
            directory.type = tarfile.DIRTYPE
            directory.mtime = 1700000000
            archive.addfile(directory)
        for name in ('./folder/chosen.txt', './other.txt'):
            entry = tarfile.TarInfo(name)
            entry.size = 1
            entry.mtime = 1700000010
            archive.addfile(entry, io.BytesIO(b'x'))
    folder, other = archive_listing(archive_path)
    assert [folder.name, other.name] == ['folder', 'other.txt']
    assert folder.modified == properties(folder)['modified'] == 1700000000
    assert other.modified == properties(other)['modified'] == 1700000010
    destination=tmp_path/'out';destination.mkdir()
    FileEngine(tmp_path/'state').extract_zip(archive_path,destination,['folder/'])
    assert (destination/'folder/chosen.txt').read_bytes()==b'x'
    assert not (destination/'other.txt').exists()


def test_archive_drag_export_selection_limit_and_cleanup(tmp_path, monkeypatch):
    import zipfile
    from opencommander import archives
    archive_path = tmp_path / 'fixture.zip'
    with zipfile.ZipFile(archive_path, 'w') as archive:
        archive.writestr('nested/folder/file.txt', b'123456')
        archive.writestr('nested/folder/extra.txt', b'234567')
        archive.writestr('unselected.txt', 'skip')
    before = archive_path.read_bytes()
    stamp = archives.archive_identity(archive_path)
    cache = tmp_path / 'cache'
    selection = archives.DraggedArchive(archive_path, ('nested/folder/',), stamp)
    monkeypatch.setattr(archives, 'DRAG_MEMBER_LIMIT', 10)
    with pytest.raises(SafetyError, match='Archive drag limit'):
        archives.prepare_drag_export(cache, selection, lambda: None)
    assert not list(cache.iterdir()) and archive_path.read_bytes() == before
    monkeypatch.setattr(archives, 'DRAG_MEMBER_LIMIT', 12)
    stage, paths = archives.prepare_drag_export(cache, selection, lambda: None)
    assert paths == (stage / 'folder',)
    assert (paths[0] / 'file.txt').read_bytes() == b'123456'
    assert (paths[0] / 'extra.txt').read_bytes() == b'234567'
    assert not (stage / 'unselected.txt').exists() and archive_path.read_bytes() == before


def test_archive_drag_rejects_duplicate_top_level_names_in_selection(tmp_path):
    import zipfile
    from opencommander import archives
    path = tmp_path / 'fixture.zip'
    with zipfile.ZipFile(path, 'w') as archive:
        archive.writestr('first/folder/one.txt', 'one')
        archive.writestr('second/folder/two.txt', 'two')
    stamp = archives.archive_identity(path)
    selection = archives.DraggedArchive(path, ('first/folder/', 'second/folder/'), stamp)
    cache = tmp_path / 'cache'
    with pytest.raises(SafetyError, match='duplicate name'):
        archives.prepare_drag_export(cache, selection, lambda: None)
    assert not list(cache.iterdir())
