import hashlib
import os
from pathlib import Path
import subprocess
import sys
from threading import Event
from types import SimpleNamespace

import pytest

from opencommander import cloud_trash, google_documents as docs, resumable_copy
from opencommander.operations import Cancelled, FileEngine, SafetyError


@pytest.fixture
def drive_export(tmp_path, monkeypatch):
    config = tmp_path / 'rclone.conf'
    config.write_text('[oc_drive]\ntype = drive\n')
    row = dict(Name='Notes.docx', Path='Notes.docx', ID='native_object', IsDir=False, Size=-1,
               ModTime='2026-12-12T10:20:00Z', Hashes={})
    digest = cloud_trash.configuration_digest(config, 'oc_drive:', 'drive')
    definition = dict(config=str(config), remote='oc_drive:', relative='Test/Notes.docx',
                      stamp=list(cloud_trash.selection_stamp(digest, row)))
    calls, rows = [], [row]
    content = b'exported bytes from the selected Google document'

    def query(command, cancel, deadline, *, environment):
        assert command[-1] == 'oc_drive:Test'
        assert '--hash' in command
        return rows[:]

    class Process:
        def __init__(self, command, **kwargs):
            calls.append(command)
            selected = rows[0]
            assert command[-5:-1] == ['copyid', '--', 'oc_drive:', selected['ID']]
            assert ('--drive-skip-gdocs=false' if selected['Size'] == -1 else '--drive-skip-gdocs=true') in command
            assert '--' in command and 'moveid' not in command
            Path(command[-1]).write_bytes(content)
            self.returncode = 0

        def __enter__(self):
            return self

        def __exit__(self, *_):
            return False

        def poll(self):
            return self.returncode

    monkeypatch.setattr(docs.rclone_runtime, 'binary', lambda: 'rclone-fixture')
    monkeypatch.setattr(docs.cloud_listing, 'query', query)
    monkeypatch.setattr(docs, 'subprocess', SimpleNamespace(Popen=Process, DEVNULL=subprocess.DEVNULL))
    return definition, rows, calls, content


def binary_object(drive_export):
    definition, rows, _, content = drive_export
    native = rows[0]
    binary = dict(native, ID='ordinary_docx', Size=len(content),
                  Hashes={'md5': hashlib.md5(content, usedforsecurity=False).hexdigest()})
    rows[:] = [binary]
    return dict(definition, stamp=cloud_trash.selection_stamp(definition['stamp'][0], binary)), native


def test_drive_binary_download_disables_native_export(drive_export, tmp_path):
    selection, native = binary_object(drive_export)
    _, rows, calls, content = drive_export
    target = tmp_path / 'ordinary.docx'
    docs.export(selection, target, Event(), lambda: None)
    assert target.read_bytes() == content and len(calls) == 1
    rows[:] = [native]
    with pytest.raises(SafetyError, match='Cloud selection changed'):
        docs.export(selection, target, Event(), lambda: None)
    assert target.read_bytes() == content and len(calls) == 1


@pytest.mark.parametrize('change', [None, 'before', 'after', 'bytes'])
def test_queued_drive_binary_copy_revalidates_object_and_bytes(drive_export, tmp_path, monkeypatch, change):
    selection, native = binary_object(drive_export)
    _, rows, calls, content = drive_export
    source = tmp_path / 'Notes.docx'
    source_bytes = b'?' * len(content) if change == 'bytes' else content
    source.write_bytes(source_bytes)
    output = tmp_path / 'output'
    output.mkdir()
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], output, 'keep', drive_files={str(source): selection})
    if change == 'before':
        rows[:] = [native]
    elif change == 'after':
        query = docs.cloud_listing.query
        count = 0
        def switch(*args, **kwargs):
            nonlocal count
            count += 1
            if count == 2:
                rows[:] = [native]
            return query(*args, **kwargs)
        monkeypatch.setattr(docs.cloud_listing, 'query', switch)
    target = output / source.name
    if change is None:
        operation = resumable_copy.transfer(engine, job['id'])
        assert target.read_bytes() == content and operation['records'][0]['destination'] == str(target)
    else:
        with pytest.raises(SafetyError, match='Cloud selection changed'):
            resumable_copy.transfer(engine, job['id'])
        assert not target.exists() and not engine.history
        assert engine.transfers.get(job['id'])['status'] == 'blocked'
    assert not calls and source.read_bytes() == source_bytes


@pytest.mark.parametrize('change', ['binary', 'duplicate', 'after'])
def test_export_rejects_conflicting_or_changed_provider_row(drive_export, tmp_path, monkeypatch, change):
    definition, rows, calls, _ = drive_export
    original = rows[0]
    binary = dict(original, ID='ordinary_docx', Size=42)
    if change == 'binary':
        rows[:] = [binary]
    elif change == 'duplicate':
        rows.append(binary)
    else:
        original_query = docs.cloud_listing.query
        def query(*args, **kwargs):
            if calls:
                rows[:] = [dict(original, ModTime='2026-12-12T10:21:00Z')]
            return original_query(*args, **kwargs)
        monkeypatch.setattr(docs.cloud_listing, 'query', query)
    target = tmp_path / 'published.docx'
    with pytest.raises(SafetyError, match='Cloud selection changed'):
        docs.export(definition, target, Event(), lambda: None)
    assert not target.exists() and not list(tmp_path.glob('download-*'))
    assert len(calls) == (1 if change == 'after' else 0)


def test_queued_export_resumes_with_identical_bytes_and_supports_undo(drive_export, tmp_path, monkeypatch):
    definition, rows, calls, content = drive_export
    source = tmp_path / 'mount' / 'Test' / 'Notes.docx'
    source.parent.mkdir(parents=True)
    source.write_bytes(b'')  # rclone VFS can show a native document as a zero-byte file.
    directory = tmp_path / 'output'
    directory.mkdir()
    old = directory / source.name
    old.write_bytes(b'ordinary file with same name')
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], directory, 'keep', exports={str(source): definition})

    def pause(*_):
        engine.pause.set()
        raise Cancelled('test paused after export')

    with monkeypatch.context() as patch:
        patch.setattr(engine, 'copy_file', pause)
        with pytest.raises(Cancelled):
            resumable_copy.transfer(engine, job['id'])
    assert not (directory / 'Notes (2).docx').exists() and len(calls) == 1
    assert engine.transfers.get(job['id'])['status'] == 'paused'
    # A completed export is an immutable copy. Resuming must never fetch a
    # newer provider revision and mix its bytes with the paused operation.
    rows[0] = dict(rows[0], ModTime='2026-12-12T10:25:00Z')
    resume = '''import sys
from opencommander import google_documents, resumable_copy
from opencommander.operations import FileEngine

def unexpected_export(*_):
    raise AssertionError('Resume should reuse the sealed export')

google_documents.export = unexpected_export
resumable_copy.transfer(FileEngine(sys.argv[1]), sys.argv[2])
'''
    env = dict(os.environ, PYTHONPATH=str(Path(__file__).resolve().parents[1]))
    child = subprocess.run([sys.executable, '-c', resume, str(engine.state_dir), job['id']],
                           capture_output=True, text=True, env=env, timeout=10)
    assert child.returncode == 0, child.stderr
    restarted = FileEngine(engine.state_dir)
    [operation] = restarted.history
    target = directory / 'Notes (2).docx'
    assert target.read_bytes() == content and len(calls) == 1
    assert source.read_bytes() == b'' and old.read_bytes() == b'ordinary file with same name'
    assert restarted.transfers.get(job['id']) is None
    assert not docs.job_directory(restarted, job).exists()
    assert operation['records'][0]['source'] == str(source)
    FileEngine(engine.state_dir).undo(operation['id'])
    assert not target.exists() and source.read_bytes() == b''


def test_native_move_cannot_enter_the_generic_copy_and_remove_path(drive_export, tmp_path):
    definition, _, calls, _ = drive_export
    source = tmp_path / 'Notes.docx'
    source.write_bytes(b'independent native VFS view')
    output = tmp_path / 'output'
    output.mkdir()
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], output, 'keep', move=True, exports={str(source): definition})
    with pytest.raises(SafetyError, match='Move the original in Google Drive'):
        resumable_copy.transfer(engine, job['id'])
    assert not calls and source.read_bytes() == b'independent native VFS view'
    assert not list(output.iterdir()) and not engine.history


def test_cancelled_export_removes_the_job_without_publishing(drive_export, tmp_path, monkeypatch):
    definition, _, calls, _ = drive_export
    source = tmp_path / 'Notes.docx'
    output = tmp_path / 'output'
    output.mkdir()
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], output, 'keep', exports={str(source): definition})

    def query(*args, **kwargs):
        engine.cancel.set()
        raise RuntimeError('Abgebrochen / Cancelled')

    monkeypatch.setattr(docs.cloud_listing, 'query', query)
    with pytest.raises(Cancelled):
        resumable_copy.transfer(engine, job['id'])
    assert not calls and not list(output.iterdir()) and not engine.history
    assert engine.transfers.get(job['id']) is None
    assert not docs.job_directory(engine, job).exists()
