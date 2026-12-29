"""Linux undo checkpoints with a real process exit, independent of Qt teardown."""
import hashlib
from pathlib import Path
import subprocess
import sys

import pytest

from opencommander import operations, resumable_copy
from opencommander.transfer_store import probe_conflicts


pytestmark = pytest.mark.skipif(sys.platform != 'linux', reason='Linux local replacement journal')


def identity(path):
    return path.stat().st_ino, hashlib.sha256(path.read_bytes()).hexdigest()


def interrupted_undo(engine, operation_id, checkpoint):
    # Exit without unwinding the engine's exception handlers or saving on close.
    child = """
import os
from pathlib import Path
import sys
sys.path.insert(0, sys.argv[1])
from opencommander import operations
engine = operations.FileEngine(Path(sys.argv[2]))
checkpoint = sys.argv[4]
rename = operations.rename_new

def stop(origin, destination, **kwargs):
    focus = destination.name == 'a.txt'
    if focus and checkpoint == 'before':
        os._exit(73)
    rename(origin, destination, **kwargs)
    if focus and (checkpoint == 'after' or destination.parent.name == checkpoint):
        os._exit(74)

operations.rename_new = stop
engine.undo(sys.argv[3])
"""
    result = subprocess.run([sys.executable, '-I', '-c', child, Path(operations.__file__).parents[1],
                             engine.state_dir, operation_id, checkpoint], timeout=30, check=False)
    assert result.returncode == (73 if checkpoint == 'before' else 74)


@pytest.mark.parametrize('kind,checkpoint', [
    ('copy', 'after'), ('copy', 'target'),
    ('move', 'before'), ('move', 'source'), ('move', 'target'),
])
def test_reopen_replacement_after_process_exit(tmp_path, kind, checkpoint):
    engine = operations.FileEngine(tmp_path / 'state')
    left, right = tmp_path / 'source', tmp_path / 'target'
    left.mkdir()
    right.mkdir()
    control = right / 'control.txt'
    control.write_bytes(b'unrelated')
    expected = {control: identity(control)}
    sources = []
    for name in (['a.txt'] if kind == 'copy' else ['a.txt', 'b.txt']):
        source, target = left / name, right / name
        source.write_text('current ' + name)
        target.write_text('previous ' + name)
        expected.update({source: identity(source), target: identity(target)})
        sources.append(source)
    conflicts = probe_conflicts(right, [p.name for p in sources])
    job = engine.transfers.create(sources, right, 'keep', move=kind == 'move',
                                  replacements={str(p): conflicts[p.name] for p in sources})
    operation = resumable_copy.transfer(engine, job['id'])
    operation_id = operation['id']
    current = identity(right / 'a.txt')
    interrupted_undo(engine, operation_id, checkpoint)

    resumed = operations.FileEngine(engine.state_dir)
    remaining, = resumed.undo_target(operation_id)['records']
    assert remaining['source'] == str(left / 'a.txt')
    if kind == 'copy':
        recovery = Path(remaining['local_replace_undo'])
        assert identity(recovery) == current
        conflict = right / 'a.txt'
    else:
        assert remaining['local_move_undo']
        for path in (left / 'b.txt', right / 'b.txt'):
            assert identity(path) == expected[path]
        conflict = left / 'a.txt'
        if checkpoint == 'before':
            assert identity(right / 'a.txt') == current
    restored = checkpoint == 'target' or checkpoint == 'source'
    assert conflict.exists() == restored
    held = tmp_path / 'held.txt'
    if restored:
        assert identity(conflict) == expected[conflict]
        conflict.rename(held)
    conflict.write_text('previous a.txt' if kind == 'copy' else 'current a.txt')
    independent = identity(conflict)
    assert independent[1] == expected[conflict][1] and independent[0] != expected[conflict][0]
    with pytest.raises(operations.UndoConflict) as error:
        resumed.undo(operation_id)
    assert error.value.key == ('undo_target_changed' if kind == 'copy' else 'undo_source_occupied')
    assert identity(conflict) == independent and identity(control) == expected[control]
    preserved = tmp_path / 'preserved.txt'
    conflict.rename(preserved)
    if restored:
        held.rename(conflict)
    operations.FileEngine(engine.state_dir).undo(operation_id)
    assert not operations.FileEngine(engine.state_dir).history
    assert identity(preserved) == independent
    assert {path: identity(path) for path in expected} == expected
    if kind == 'copy':
        assert identity(recovery) == current


def test_cancel_while_verifying_previous_version_then_reopen(tmp_path, monkeypatch):
    engine = operations.FileEngine(tmp_path / 'state')
    source = tmp_path / 'sample.bin'
    destination = tmp_path / 'target'
    destination.mkdir()
    target = destination / source.name
    control = destination / 'control.txt'
    control.write_bytes(b'control')
    source.write_bytes(b'current')
    target.write_bytes(b'p' * (8 * 1024**2))
    expected = {p: identity(p) for p in (source, target, control)}
    proof = probe_conflicts(destination, [source.name])[source.name]
    job = engine.transfers.create([source], destination, 'keep', replacements={str(source): proof})
    operation = resumable_copy.transfer(engine, job['id'])
    backup = Path(operation['records'][0]['backup'])
    visible = identity(target)
    assert visible[1] == expected[source][1] and identity(backup) == expected[target]
    fingerprint = operations.fingerprint
    read = []

    def stop_after_block(count, name):
        read.append(count)
        engine.cancel.set()

    def monitor(path, *args, **kwargs):
        if path == backup:
            kwargs['progress'] = stop_after_block
        return fingerprint(path, *args, **kwargs)

    with monkeypatch.context() as patch:
        patch.setattr(operations, 'fingerprint', monitor)
        with pytest.raises(operations.Cancelled):
            engine.undo(operation['id'])
    assert 0 < sum(read) < backup.stat().st_size
    assert identity(target) == visible and identity(backup) == expected[target]
    assert identity(control) == expected[control] and identity(source) == expected[source]
    assert not list(destination.glob('.OpenCommanderUndo-*'))
    resumed = operations.FileEngine(engine.state_dir)
    row = resumed.undo_target(operation['id'])
    assert row['undo_error']['key'] == 'undo_interrupted'
    resumed.undo(operation['id'])
    assert not operations.FileEngine(engine.state_dir).history
    assert {p: identity(p) for p in expected} == expected
