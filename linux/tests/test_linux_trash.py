import errno
import os
from pathlib import Path
import sys
from urllib.parse import unquote

import pytest

from opencommander import linux_trash as trash
from opencommander.operations import FileEngine, SafetyError

pytestmark = pytest.mark.skipif(sys.platform != 'linux', reason='Linux desktop trash')


@pytest.fixture
def local(tmp_path, monkeypatch):
    monkeypatch.setenv('XDG_DATA_HOME', str(tmp_path / 'data'))
    folder = tmp_path / 'test'
    folder.mkdir()
    return FileEngine(tmp_path / 'state'), folder


def test_receipts_collision_restart_partial_restore(local):
    engine, folder = local
    a = folder / 'é #.txt'
    b = folder / 'Ordner'
    a.write_bytes(b'123')
    b.mkdir()
    (b / 'child').write_bytes(b'12345')
    op = engine.trash([a, b], desktop=True)
    first, second = op['records']
    assert [first['trash_size'], second['trash_size']] == [3, 5]
    info = Path(first['system_trash']['info'])
    assert unquote(info.read_text().splitlines()[1]) == 'Path=' + str(a)
    assert info.read_text().splitlines()[2].startswith('DeletionDate=')
    a.write_bytes(b'other')
    newer = engine.trash([a], desktop=True)
    assert newer['records'][0]['destination'] != first['destination']
    engine = FileEngine(engine.state_dir)
    op = engine.history[0]
    engine._undo_operation(op, only=op['records'][1])
    assert (b / 'child').read_bytes() == b'12345' and not a.exists()
    assert len(op['records']) == 1
    engine.undo(op['id'])
    assert a.read_bytes() == b'123' and not info.exists()
    newer = engine.history[0]
    trash.purge(engine, newer, newer['records'][0])
    assert not engine.history and a.read_bytes() == b'123'


def test_occupied_name_never_overwritten(local):
    engine, folder = local
    path = folder / 'a'
    path.write_bytes(b'old')
    op = engine.trash([path], desktop=True)
    path.write_bytes(b'new')
    with pytest.raises(SafetyError):
        engine.undo()
    assert path.read_bytes() == b'new'
    assert Path(op['records'][0]['destination']).read_bytes() == b'old'
    path.rename(folder / 'control')
    engine.undo()
    assert path.read_bytes() == b'old'


def test_permanent_tree_and_unselected_control(local):
    engine, folder = local
    tree = folder / 'tree'
    tree.mkdir()
    control = folder / 'keep'
    control.write_bytes(b'keep')
    (tree / 'item').write_bytes(b'abc')
    size, proofs = trash.inspect_selection([tree], engine.check_cancel)
    assert size == 3
    trash.remove_verified(tree, proofs[tree], engine.check_cancel)
    assert not tree.exists() and control.read_bytes() == b'keep'
    assert not engine.history and not trash.data_trash().exists()


def test_cleanup_only_empty_known_container(local):
    engine, folder = local
    path = folder / 'one'
    path.write_bytes(b'one')
    op = engine.trash([path])
    record = op['records'][0]
    helper = Path(record['destination']).parent
    unexpected = helper / 'control'
    unexpected.write_bytes(b'preserve')
    engine.undo()
    assert engine.empty_helpers
    engine = FileEngine(engine.state_dir)
    trash.clean_helpers(engine, engine.empty_helpers.copy())
    assert unexpected.read_bytes() == b'preserve'
    unexpected.rename(folder / 'control')
    trash.clean_helpers(engine, engine.empty_helpers.copy())
    assert not helper.exists() and not engine.empty_helpers


def test_no_permanent_fallback(local, monkeypatch):
    engine, folder = local
    source = folder / 'keep'
    source.write_bytes(b'keep')
    def denied(*args, **kwargs):
        raise PermissionError(errno.EACCES, 'denied')
    monkeypatch.setattr(trash, 'rename_new', denied)
    with pytest.raises(PermissionError):
        engine.trash([source], desktop=True)
    assert source.read_bytes() == b'keep'
    assert not list((trash.data_trash() / 'info').iterdir())


@pytest.mark.parametrize('kind', ['ntfs3', 'vfat', 'exfat'])
def test_local_volume_io_message(kind):
    from opencommander.resumable_copy import transfer_error_key
    job = {'guards': [dict(mount=dict(filesystem=kind, root='/qa'))]}
    assert transfer_error_key(job, OSError(errno.EIO, 'test', '/qa/item')) == 'transfer_error_disk_io'


def test_portable_names_and_budget():
    from opencommander.linux_portable_names import portable_names
    names = ['a?', 'a%3F', 'Text"', 'Ende.', '._Bild', 'CON.txt', 'case', 'Case', '?' * 110]
    mapping = portable_names(names)
    assert [mapping[n] for n in names[:6]] == ['a%3F', 'a%253F', 'Text%22', 'Ende%2E', '%2E_Bild', '%43ON.txt']
    assert len({mapping.get(n, n).casefold() for n in names}) == len(names)
    assert len(mapping[names[-1]]) <= 255


@pytest.mark.parametrize('fs', ['ntfs3', 'vfat', 'exfat'])
def test_portable_copy_resume(local, monkeypatch, fs):
    from opencommander import resumable_copy, early_copy
    from opencommander.operations import Cancelled
    engine, source = local
    target = source.parent / 'dest'
    target.mkdir()
    original = resumable_copy.mount_identity

    def mount(path):
        return dict(root=str(target), filesystem=fs, device='qa') if Path(path) == target else original(path)

    monkeypatch.setattr(resumable_copy, 'mount_identity', mount)
    monkeypatch.setattr(early_copy, 'mount_identity', mount)
    child = source / 'sub? '
    child.mkdir()
    (child / 'a?').write_bytes(b'a' * 2097183)
    (child / 'a%3F').write_bytes(b'other')
    (target / source.name).mkdir()
    guards = [dict(path=str(path), mount=mount(path)) for path in (source, target)]
    job = engine.transfers.create([source], target, 'keep', guards, extra_ntfs_checks=True)

    def pause(*args):
        engine.pause.set()
        engine.cancel.set()

    engine.progress = pause
    with pytest.raises(Cancelled):
        engine.transfer([source], target, job_id=job['id'])
    engine = FileEngine(engine.state_dir)
    engine.transfer([source], target, job_id=job['id'])
    dest = target / (source.name + ' (2)') / 'sub%3F%20'
    assert (dest / 'a%3F').read_bytes() == (child / 'a?').read_bytes()
    assert (dest / 'a%253F').read_bytes() == b'other'
    assert not list((target / source.name).iterdir())


def test_snap_trash_without_mount_table(local, monkeypatch, tmp_path):
    from opencommander import filesystem

    def denied():
        raise PermissionError('mountinfo')

    engine, folder = local
    common = tmp_path / 'common'
    common.mkdir()
    monkeypatch.setenv('SNAP_USER_COMMON', str(common))
    monkeypatch.setenv('SNAP_NAME', 'opencommander')
    monkeypatch.setattr(filesystem, 'linux_mounts', denied)
    monkeypatch.setattr(trash, 'linux_mounts', denied)
    source = folder / 'item'
    source.write_bytes(b'732')
    try:
        _, proof = trash.inspect_selection([source], engine.check_cancel)
    except OSError as error:
        if error.errno == errno.ENOTSUP:
            pytest.skip('kernel lacks STATX_MNT_ID_UNIQUE')
        raise
    op = engine.trash([source], desktop=True, approved=proof)
    assert not source.exists()
    assert (common / 'Trash/files/item').read_bytes() == b'732'
    info = common / 'Trash/info/item.trashinfo'
    assert info.exists()
    monkeypatch.setenv('XDG_DATA_HOME', str(tmp_path / 'next-revision'))
    FileEngine(engine.state_dir).undo(op['id'])
    assert source.read_bytes() == b'732' and not info.exists()
    monkeypatch.delenv('SNAP_NAME')
    with pytest.raises(PermissionError):
        trash.inspect_selection([source], engine.check_cancel)


def test_snap_trash_stops_at_mount_boundary(local, monkeypatch):
    engine, folder = local
    child = folder / 'item'
    child.write_bytes(b'untouched')

    def denied():
        raise PermissionError('mountinfo')

    def mount_id(path, *, follow):
        assert not follow
        return 2 if path == child else 1

    monkeypatch.setenv('SNAP_NAME', 'opencommander')
    monkeypatch.setattr(trash, 'linux_mounts', denied)
    monkeypatch.setattr(trash, 'confined_mount_id', mount_id)
    with pytest.raises(trash.UndoConflict):
        trash.inspect_selection([folder], engine.check_cancel)
    assert child.read_bytes() == b'untouched'


def test_snap_trash_across_mount_namespaces(local, monkeypatch, tmp_path):
    from opencommander import filesystem, transfer_store

    engine, folder = local
    common = tmp_path / 'common'
    common.mkdir()
    monkeypatch.setenv('SNAP_USER_COMMON', str(common))
    monkeypatch.setenv('SNAP_NAME', 'opencommander')

    def denied():
        raise PermissionError('mountinfo')

    monkeypatch.setattr(filesystem, 'linux_mounts', denied)
    monkeypatch.setattr(trash, 'linux_mounts', denied)
    namespace = 11
    for module in (trash, transfer_store):
        monkeypatch.setattr(module, 'confined_mount_id', lambda path, **kw: namespace)
    item = folder / 'file'
    item.write_bytes(b'restart')
    op = engine.trash([item], desktop=True)
    namespace = 22
    engine = FileEngine(engine.state_dir)
    identity = trash.publication_identity
    with monkeypatch.context() as patch:
        patch.setattr(trash, 'publication_identity',
                      lambda path: [1, 2, 3] if path == folder else identity(path))
        with pytest.raises(trash.UndoConflict):
            trash.verify_receipt(op['records'][0])
    assert not item.exists()
    engine.undo(op['id'])
    assert item.read_bytes() == b'restart'


def test_snap_revision7_restore_only(local, monkeypatch, tmp_path):
    engine, folder = local
    common = tmp_path / 'common'
    common.mkdir()
    monkeypatch.setenv('SNAP_NAME', 'opencommander')
    monkeypatch.setenv('SNAP_USER_COMMON', str(common))
    monkeypatch.setattr(trash, 'confined_mount_id', lambda path, **kw: 22)
    source = folder / 'déjà #7'
    source.mkdir()
    (source / 'nested').write_bytes(b'original')
    op = engine.trash([source], desktop=True)
    record = op['records'][0]
    record['system_trash']['mount'] = dict(root='', filesystem='',
        device='statx:abcde012-1234-4321-8123-123456789abc:11')
    engine.save()
    engine = FileEngine(engine.state_dir)
    op = engine.history[0]
    record = op['records'][0]
    with pytest.raises(trash.UndoConflict):
        trash.purge(engine, op, record)
    source.mkdir()
    with pytest.raises(trash.UndoConflict):
        engine.undo(op['id'])
    source.rmdir()
    engine.undo(op['id'])
    assert (source / 'nested').read_bytes() == b'original'
    assert not Path(record['system_trash']['info']).exists()


@pytest.mark.parametrize('case', ['changed', 'receipt', 'directory', 'unknown_format'])
def test_snap_revision7_refuses_unverified_restore(local, monkeypatch, tmp_path, case):
    engine, folder = local
    common = tmp_path / 'common'
    common.mkdir()
    monkeypatch.setenv('SNAP_NAME', 'opencommander')
    monkeypatch.setenv('SNAP_USER_COMMON', str(common))
    monkeypatch.setattr(trash, 'confined_mount_id', lambda path, **kw: 22)
    source = folder / 'test'
    source.write_bytes(b'original')
    op = engine.trash([source], desktop=True)
    record = op['records'][0]
    receipt = record['system_trash']
    receipt['mount'] = dict(root='', filesystem='', device='statx:abcde012-1234-4321-8123-123456789abc:11')
    target = Path(record['destination'])
    if case == 'changed':
        target.write_bytes(b'modified')
    elif case == 'receipt':
        Path(receipt['info']).write_text('incomplete')
    elif case == 'directory':
        identity = trash.publication_identity
        monkeypatch.setattr(trash, 'publication_identity',
                            lambda path: [1, 2, 3] if path == folder else identity(path))
    else:
        receipt['mount']['device'] = 'unknown'
    with pytest.raises(trash.UndoConflict):
        engine.undo(op['id'])
    assert not source.exists() and target.exists() and Path(receipt['info']).exists()
