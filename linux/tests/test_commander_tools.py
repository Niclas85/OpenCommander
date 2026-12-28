import os
import subprocess
import sys
import threading
from pathlib import Path
import pytest
from opencommander import commander_tools as tools
from opencommander.operations import FileEngine, SafetyError, Cancelled


def darwin_exclusive_rename(source, target):
    """Use the Darwin equivalent only when running the suite on its development host."""
    import ctypes
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    if rename(os.fsencode(source), os.fsencode(target), 0x4):  # RENAME_EXCL, SDK sys/stdio.h
        number = ctypes.get_errno()
        raise OSError(number, os.strerror(number), str(target))


@pytest.fixture
def native_rename(monkeypatch):
    if sys.platform == 'darwin':
        from opencommander import operations
        monkeypatch.setattr(operations, 'rename_new', darwin_exclusive_rename)
        monkeypatch.setattr(tools, 'rename_new', darwin_exclusive_rename)


def test_search_unicode_case_hidden_links_and_limit(tmp_path):
    (tmp_path / 'Grüße.TXT').write_text('a')
    (tmp_path / '.hidden').write_text('b')
    (tmp_path / 'folder').mkdir()
    (tmp_path / 'folder/sub.txt').write_text('c')
    (tmp_path / 'link').symlink_to(tmp_path / 'folder', target_is_directory=True)
    cancel = threading.Event()
    entries, warnings = tools.search(tmp_path, '*.txt', False, False, cancel)
    assert sorted(entry.name for entry in entries) == ['Grüße.TXT', 'sub.txt']
    assert not warnings
    assert [entry.name for entry in tools.search(tmp_path, '*.txt', False, True, cancel)[0]] == ['sub.txt']
    assert not tools.search(tmp_path, 'hidden', False, False, cancel)[0]
    assert len(tools.search(tmp_path, 'hidden', True, False, cancel)[0]) == 1
    assert len(tools.scan(tmp_path, False, cancel)[0]) == 4
    with pytest.raises(SafetyError, match='Limit'):
        tools.scan(tmp_path, False, cancel, limit=1)
    cancel.set()
    with pytest.raises(Cancelled):
        tools.search(tmp_path, '', True, False, cancel)


def test_search_directory_rejects_relative():
    with pytest.raises(SafetyError):
        tools.search_directory('relative')
    assert tools.search_directory('~/') == Path.home()


def test_search_does_not_read_a_subfolder_replaced_by_a_symbolic_link(tmp_path):
    from opencommander.filesystem import FolderListingChanged

    root = tmp_path / 'source'
    child = root / 'reports'
    outside = tmp_path / 'elsewhere'
    child.mkdir(parents=True)
    outside.mkdir()
    (outside / 'external.txt').write_bytes(b'outside the search root')
    visited = []

    def progress(_count, path):
        visited.append(path)
        if path == str(child):
            child.rename(tmp_path / 'original')
            child.symlink_to(outside, target_is_directory=True)

    with pytest.raises(FolderListingChanged) as changed:
        tools.search(root, '*.txt', False, False, threading.Event(), progress)
    assert changed.value.path == child
    assert visited == [str(root), str(child)]


def test_compare_discards_results_when_an_empty_folder_was_replaced(tmp_path, monkeypatch):
    from opencommander.filesystem import FolderListingChanged

    left, right = tmp_path / 'left', tmp_path / 'right'
    left.mkdir()
    right.mkdir()
    scan = tools.scan

    def with_replacement(root, *args):
        result = scan(root, *args)
        if root == right:
            left.rename(tmp_path / 'original')
            left.mkdir()
        return result

    monkeypatch.setattr(tools, 'scan', with_replacement)
    with pytest.raises(FolderListingChanged) as changed:
        tools.compare(left, right, False, threading.Event())
    assert changed.value.path == left


def test_comparison_checks_content_not_just_size(tmp_path):
    left, right = tmp_path / 'a', tmp_path / 'b'
    left.mkdir(); right.mkdir()
    for root in (left, right):
        (root / 'same').write_text('same')
    (left / 'different').write_text('aaa')
    (right / 'different').write_text('bbb')
    (left / 'only').write_text('l')
    rows, warnings = tools.compare(left, right, False, threading.Event())
    assert {name: state for name, state, _ in rows} == {'different': 'different', 'only': 'left', 'same': 'equal'}
    assert not warnings


@pytest.mark.skipif(not sys.platform.startswith('linux'), reason='Linux mounted folder comparison')
@pytest.mark.parametrize('changed', [False, True], ids=['no-stable-folder-id', 'folder-change-observed'])
def test_mounted_comparison_does_not_confirm_unverified_folder_equality(tmp_path, monkeypatch, changed):
    from opencommander.filesystem import FolderListingChanged

    online, local = tmp_path / 'online', tmp_path / 'local'
    for directory in (online, local):
        directory.mkdir()
        (directory / 'empty').mkdir()
        (directory / 'same.txt').write_bytes(b'identical file bytes')
    (online / 'different.txt').write_bytes(b'online version')
    (local / 'different.txt').write_bytes(b'latest version')
    real_scan = tools.scan
    visits = 0

    def scan(root, *args):
        nonlocal visits
        entries, warnings = real_scan(root, *args)
        if root == online:
            visits += 1
            entries['empty'].mounted_folder_stamp = (1, 20 + visits if changed else 20)
        return entries, warnings

    monkeypatch.setattr(tools, 'remote_location', lambda path: path.is_relative_to(online))
    monkeypatch.setattr(tools, 'scan', scan)
    if changed:
        with pytest.raises(FolderListingChanged) as error:
            tools.compare(online, local, False, threading.Event())
        assert error.value.path == online / 'empty'
    else:
        rows, warnings = tools.compare(online, local, False, threading.Event())
        assert {name: state for name, state, _ in rows} == {
            'different.txt': 'different', 'same.txt': 'content_matches'}
        assert len(warnings) == 1 and 'Mounted folder identity unverified' in warnings[0]
    assert visits == 2
    assert (online / 'same.txt').read_bytes() == (local / 'same.txt').read_bytes() == b'identical file bytes'


def test_online_comparison_checksum_matches_local_bytes_through_the_helper(tmp_path, monkeypatch):
    import hashlib

    source = tmp_path / 'Vergleich 日本語.bin'
    source.write_bytes(b'checksum fixture' * 64)
    monkeypatch.setattr(tools, 'remote_location', lambda path: path == source)
    assert tools.digest(source, threading.Event()) == hashlib.sha256(source.read_bytes()).digest()
    assert list(tmp_path.iterdir()) == [source]


def test_comparison_uses_current_size_after_directory_listing(tmp_path, monkeypatch):
    left, right = tmp_path / 'left', tmp_path / 'right'
    left.mkdir()
    right.mkdir()
    (left / 'file.txt').write_text('same contents')
    other = right / 'file.txt'
    other.write_text('short')
    original = tools.scan

    def scan(root, *args):
        result = original(root, *args)
        if root == right:
            other.write_text('same contents')
        return result

    monkeypatch.setattr(tools, 'scan', scan)
    rows, warnings = tools.compare(left, right, False, threading.Event())
    assert rows == [('file.txt', 'equal', '')]
    assert not warnings


def test_rename_preview_execution_persistence_and_undo(tmp_path, native_rename):
    a, b = tmp_path / 'A.txt', tmp_path / 'B.txt'
    a.write_text('a'); b.write_text('b')
    plan = tools.rename_plan([b, a], 'Foto-[C]-[N][E]', start=4, digits=2)
    assert [row.destination.name for row in plan] == ['Foto-04-A.txt', 'Foto-05-B.txt']
    engine = FileEngine(tmp_path / 'state')
    tools.rename_batch(engine, plan)
    assert not a.exists() and plan[0].destination.read_text() == 'a'
    reloaded = FileEngine(tmp_path / 'state')
    reloaded.undo()
    assert a.read_text() == 'a' and b.read_text() == 'b'


@pytest.mark.parametrize('pattern', ['../escape', '.', 'same.txt', '[N]/bad', '[N]:bad', 'x' * 256])
def test_rename_refuses_invalid_duplicate_destinations(tmp_path, pattern):
    paths = [tmp_path / name for name in ('a.txt', 'b.txt')]
    for path in paths:
        path.write_text('original')
    with pytest.raises(SafetyError):
        tools.rename_plan(paths, pattern)
    assert all(path.read_text() == 'original' for path in paths)


def test_stale_rename_preview_and_collision(tmp_path):
    path = tmp_path / 'a.txt'
    path.write_text('original')
    plan = tools.rename_plan([path], 'new[E]')
    path.write_text('changed')
    engine = FileEngine(tmp_path / 'state')
    with pytest.raises(SafetyError, match='stale'):
        tools.rename_batch(engine, plan)
    assert path.read_text() == 'changed' and not engine.history
    (tmp_path / 'new.txt').write_text('occupied')
    with pytest.raises(SafetyError, match='occupied'):
        tools.rename_plan([path], 'new[E]')


def test_batch_failure_rolls_back_completed_changes(tmp_path, monkeypatch, native_rename):
    paths = [tmp_path / name for name in ('a.txt', 'b.txt')]
    for path in paths:
        path.write_text(path.name)
    plan = tools.rename_plan(paths, 'new-[C][E]')
    engine = FileEngine(tmp_path / 'state')
    real = tools.rename_new
    def fail(source, target):
        if source == paths[1]:
            raise OSError('simulated failure')
        real(source, target)
    monkeypatch.setattr(tools, 'rename_new', fail)
    with pytest.raises(OSError):
        tools.rename_batch(engine, plan)
    assert all(path.read_text() == path.name for path in paths)
    assert not engine.history


@pytest.mark.parametrize('directory', [False, True])
def test_batch_case_only_rename_and_undo_preserve_exact_names(tmp_path, native_rename, directory):
    old_name, new_name = ('Reports', 'reports') if directory else ('Report.TXT', 'report.txt')
    original = tmp_path / old_name
    if directory:
        original.mkdir()
        (original / 'Child.txt').write_text('original bytes')
    else:
        original.write_text('original bytes')
    engine = FileEngine(tmp_path / 'state')
    plan = tools.rename_plan([original], find=old_name, replacement=new_name)
    tools.rename_batch(engine, plan)
    renamed = tmp_path / new_name
    assert {new_name, 'state'} == {path.name for path in tmp_path.iterdir()}
    assert (renamed / 'Child.txt' if directory else renamed).read_text() == 'original bytes'
    assert engine.history[-1]['records'][0]['rename_pending'] is False
    FileEngine(engine.state_dir).undo()
    assert {old_name, 'state'} == {path.name for path in tmp_path.iterdir()}
    assert (original / 'Child.txt' if directory else original).read_text() == 'original bytes'
    assert FileEngine(engine.state_dir).history == []


def test_case_only_rename_rejects_distinct_hard_link(tmp_path):
    original, alias = tmp_path / 'Report.txt', tmp_path / 'report.txt'
    original.write_text('shared bytes')
    if alias.exists():
        pytest.skip('Test directory cannot store distinct names differing only by case')
    os.link(original, alias)
    with pytest.raises(SafetyError, match='occupied'):
        tools.rename_plan([original], 'report.txt')
    assert {'Report.txt', 'report.txt'} == {path.name for path in tmp_path.iterdir()}


@pytest.mark.parametrize('occupied', [False, True])
def test_gvfs_smb_case_alias_uses_exact_directory_entries(tmp_path, monkeypatch, occupied):
    from opencommander import filesystem, rename_history

    source, target = tmp_path / 'Prüfung-Äz.txt', tmp_path / 'prüfung-äz.txt'
    source.write_bytes(b'original')
    if occupied:
        target.write_bytes(b'independent')
    elif target.exists():
        pytest.skip('The source fixture needs a case-sensitive local directory')
    other = tmp_path / 'local-stat-fixture'
    other.write_bytes(b'stat fixture')
    real_lstat = Path.lstat

    def alias_lstat(path, *args, **kwargs):
        if path == target and not occupied:
            return real_lstat(other)
        return real_lstat(path, *args, **kwargs)

    monkeypatch.setattr(Path, 'lstat', alias_lstat)
    monkeypatch.setattr(rename_history, 'provider_mount', lambda path: (tmp_path, 'private-gvfs'))
    monkeypatch.setattr(filesystem, 'smb_mount_key', lambda path: ('private-gvfs', tmp_path))
    assert rename_history.case_alias(source, target) is not occupied


@pytest.mark.parametrize('point', ['before', 'staged', 'stage-conflict', 'renamed', 'changed', 'undo-staged'])
def test_batch_rename_process_interruption_retains_verified_recovery(tmp_path, native_rename, point):
    original = tmp_path / 'Report.txt'
    original.write_text('original bytes')
    source = Path(tools.__file__).resolve().parents[1]
    script = """
import os, runpy, sys
from pathlib import Path
from opencommander import commander_tools as tools, operations
from opencommander.operations import FileEngine

test_path, filename, point = sys.argv[1:]
original = Path(filename)
engine = FileEngine(original.parent / 'state')
real_move = tools.rename_new
if sys.platform == 'darwin':
    real_move = runpy.run_path(test_path)['darwin_exclusive_rename']

def stop(source, destination):
    if point != 'before':
        if point in ('staged', 'stage-conflict', 'undo-staged'):
            destination = Path(engine.history[-1]['records'][-1]['rename_stage'])
        real_move(source, destination)
    os._exit(73)

plan = tools.rename_plan([original], 'report.txt' if point in ('staged', 'stage-conflict', 'undo-staged') else 'Published.txt')
if point == 'undo-staged':
    tools.rename_new = real_move
    tools.rename_batch(engine, plan)
    operations.rename_new = stop
    engine.undo()
else:
    tools.rename_new = stop
    tools.rename_batch(engine, plan)
"""
    result = subprocess.run([sys.executable, '-c', script, str(Path(__file__).resolve()), str(original), point],
                            env=dict(os.environ, PYTHONPATH=str(source)), capture_output=True, text=True, timeout=15)
    assert result.returncode == 73, result.stderr
    reopened = FileEngine(tmp_path / 'state')
    record = reopened.history[-1]['records'][0]
    assert record['rename_pending']
    if point == 'stage-conflict':
        target, stage = Path(record['destination']), Path(record['rename_stage'])
        target.write_text('foreign destination')
        with pytest.raises(SafetyError, match='ambiguous state'):
            reopened.undo()
        assert target.read_text() == 'foreign destination'
        assert stage.read_text() == 'original bytes'
        assert FileEngine(reopened.state_dir).history
        return
    if point == 'changed':
        target = Path(record['destination'])
        target.write_text('external edit')
        with pytest.raises(SafetyError, match='file missing or changed'):
            reopened.undo()
        assert target.read_text() == 'external edit'
        assert not original.exists() and FileEngine(reopened.state_dir).history
        return
    if point in ('staged', 'undo-staged'):
        assert Path(record['rename_stage']).read_text() == 'original bytes'
        assert not original.exists()
    if point == 'renamed':
        assert Path(record['destination']).read_text() == 'original bytes'
    reopened.undo()
    assert {'Report.txt', 'state'} == {path.name for path in tmp_path.iterdir()}
    assert original.read_text() == 'original bytes'
    assert not FileEngine(reopened.state_dir).history


@pytest.mark.skipif(__import__('sys').platform != 'linux', reason='Linux volume rules')
@pytest.mark.parametrize('fs', ['ntfs3', 'fuse.ntfs-3g', 'exfat'])
def test_linux_volume_names_checked_before_batch_and_single_operations(tmp_path, monkeypatch, fs):
    from opencommander import transfer_store
    engine = FileEngine(tmp_path / 'state')
    sources = [tmp_path / 'one.txt', tmp_path / 'two.txt']
    for item in sources:
        item.write_text(item.name)
    identity = {'root': str(tmp_path), 'filesystem': 'ext4', 'device': 'fixture'}
    monkeypatch.setattr(transfer_store, 'mount_identity', lambda _: identity)
    plan = tools.rename_plan(sources, 'bad?[C][E]')
    identity['filesystem'] = fs
    with pytest.raises(SafetyError):
        tools.rename_batch(engine, plan)
    for bad in ('CON.txt', 'AUX', 'Bad*name', 'test.', 'test ', 'x|y', '😀' * 128):
        for operation in (engine.mkdir, engine.new_file, engine.rename):
            with pytest.raises(SafetyError):
                operation(sources[0] if operation == engine.rename else tmp_path, bad)
        with pytest.raises(SafetyError):
            tools.rename_plan(sources[:1], bad)
    valid = '冬' * 251 + '.txt'
    assert tools.rename_plan(sources[:1], valid, available=lambda *_: True)[0].destination.name == valid
    assert [item.read_text() for item in sources] == ['one.txt', 'two.txt']
    assert not engine.history
