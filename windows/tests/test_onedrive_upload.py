"""Guard against restarting or claiming an unconfirmed OneDrive upload."""
import io
from pathlib import Path
from threading import Event
from types import SimpleNamespace

import pytest

from opencommander import onedrive_upload as upload
from opencommander.operations import Cancelled, SafetyError, UndoConflict

ENTROPY = b'isolated Windows upload test'
DESTINATION = ('Drive42', 'Folder42', 'payload', 'private-fixture-token')
ADDRESS = 'https://fixture.up.1drv.com/session?capability=private-fixture-capability'


def session_state(monkeypatch, size=7):
    monkeypatch.setattr(upload, 'FRAGMENT', 3)
    monkeypatch.setattr(upload, '_request', lambda *args, **kwargs: {'uploadUrl': ADDRESS})
    return {}, io.BytesIO(b'1234567'[:size])


def test_resumed_fragments_reconcile_with_the_server_after_a_missing_reply(monkeypatch):
    state, stream = session_state(monkeypatch)
    replies = iter([(202, {'nextExpectedRanges': ['3-']}), TimeoutError('lost reply')])
    observed = []

    def call(address, method, **kwargs):
        assert address == ADDRESS and 'authorization' not in (kwargs.get('headers') or {})
        observed.append((method, (kwargs.get('headers') or {}).get('Content-Range')))
        response = next(replies)
        if isinstance(response, Exception):
            raise response
        return response

    monkeypatch.setattr(upload, '_upload_request', call)
    with pytest.raises(TimeoutError):
        upload.run_upload(stream, 7, DESTINATION, ENTROPY, state, lambda: None, lambda: None, lambda _: None)
    assert state['offset'] == 3 and state['attempted'] == 6
    assert ADDRESS not in str(state)
    completed = {'id':'Item42', 'name':'payload', 'size':7, 'file':{},
                 'parentReference':{'id':'Folder42','driveId':'Drive42'}}
    replies = iter([(200, {'nextExpectedRanges': ['6-6']}), (201, completed)])
    assert upload.run_upload(io.BytesIO(b'1234567'), 7, DESTINATION, ENTROPY, state,
                             lambda: None, lambda: None, lambda _: None) == 'Item42'
    assert observed == [('PUT', 'bytes 0-2/7'), ('PUT', 'bytes 3-5/7'),
                        ('GET', None), ('PUT', 'bytes 6-6/7')]
    assert state['item'] == 'Item42' and 'url' not in state


@pytest.mark.parametrize('final_variant', ['expired', 'lost completion', 'wrong folder'])
def test_ambiguous_or_expired_upload_cannot_acquire_a_receipt_or_start_another(monkeypatch, final_variant):
    state, stream = session_state(monkeypatch, 3)
    if final_variant == 'wrong folder':
        reply = (201, {'id':'Foreign', 'name':'payload', 'size':3, 'file':{},
                       'parentReference':{'id':'OtherFolder', 'driveId':'Drive42'}})
    else:
        reply = (404, {})

    calls = []

    def call(address, method, **kwargs):
        calls.append(method)
        if final_variant == 'lost completion' and method == 'PUT':
            raise TimeoutError('final reply lost')
        return reply

    monkeypatch.setattr(upload, '_upload_request', call)
    if final_variant == 'expired':
        def pause_before_send(offset):
            raise Cancelled('Paused')
        with pytest.raises(Cancelled):
            upload.run_upload(stream, 3, DESTINATION, ENTROPY, state, lambda: None, lambda: None, pause_before_send)
    elif final_variant == 'lost completion':
        with pytest.raises(TimeoutError):
            upload.run_upload(stream, 3, DESTINATION, ENTROPY, state, lambda: None, lambda: None, lambda _: None)
    else:
        with pytest.raises(SafetyError, match='did not confirm completion'):
            upload.run_upload(stream, 3, DESTINATION, ENTROPY, state, lambda: None, lambda: None, lambda _: None)
    monkeypatch.setattr(upload, '_request', lambda *args, **kwargs: pytest.fail('New session requested'))
    reply = (404, {})
    with pytest.raises(SafetyError, match='expired' if final_variant == 'expired' else 'did not confirm completion'):
        upload.run_upload(stream, 3, DESTINATION, ENTROPY, state, lambda: None, lambda: None, lambda _: None)
    assert calls == (['GET'] if final_variant == 'expired' else ['PUT','GET'])
    assert 'item' not in state


def test_undo_does_not_delete_a_different_provider_item_with_the_same_version_and_size(monkeypatch):
    profile = {'id':'oc_fixture', 'kind':'onedrive', 'remote_directory':''}
    expected = ['Drive42', 'OwnID', '"etag1"', '"ctag1"', 7]
    record = {'onedrive_copy': {'profile':profile, 'version':expected}}
    engine = SimpleNamespace(cancel=Event(), check_cancel=lambda: None,
                             save=lambda: pytest.fail('Unexpected undo intent'))
    monkeypatch.setattr('opencommander.cloud_trash._drive_history_main', lambda _: object())
    monkeypatch.setattr('opencommander.external_cloud.profile_at_path', lambda *_: (profile, 'payload'))
    monkeypatch.setattr('opencommander.external_cloud.config_for', lambda *_: Path('private.conf'))
    monkeypatch.setattr('opencommander.cloud_binding.require_profile_generation', lambda *args, **kwargs: None)
    monkeypatch.setattr('opencommander.onedrive_recycle.file_version',
                        lambda *_: ['Drive42', 'ForeignID', *expected[2:]])
    monkeypatch.setattr('opencommander.onedrive_recycle.recycle', lambda *_: pytest.fail('Unowned item selected'))
    with pytest.raises(UndoConflict, match='published OneDrive item changed'):
        upload.undo_copy(engine, record, Path('payload'))


def test_upload_context_accepts_the_native_windows_io_path(tmp_path, monkeypatch):
    from opencommander.platform_support import native_path
    from opencommander.resumable_copy import onedrive_upload_target

    root = tmp_path / 'mount'
    target = root / 'folder' / 'payload'
    profile = {'id': 'oc_fixture', 'kind': 'onedrive'}
    job = {'conflict': 'keep', 'profiles': [dict(profile, root=str(root))]}
    config = tmp_path / 'profile.conf'
    monkeypatch.setattr('opencommander.cloud_trash._drive_history_main', lambda _: object())
    monkeypatch.setattr('opencommander.external_cloud.profile_at_path',
                        lambda main, path, kinds: (profile, 'folder/payload') if path == target else None)
    monkeypatch.setattr('opencommander.external_cloud.config_for', lambda *_: config)
    monkeypatch.setattr('opencommander.cloud_trash._read_section', lambda *_: {})
    assert onedrive_upload_target(None, job, native_path(target)) == (
        config, 'oc_fixture', 'folder/payload')


@pytest.mark.parametrize('reconciled', [None, 6])
def test_saved_upload_progress_survives_provider_error(tmp_path, monkeypatch, reconciled):
    from hashlib import sha256
    from opencommander import resumable_copy

    source = tmp_path / 'fixture'
    source.write_bytes(b'test-data')
    profile = {'id': 'oc_fixture', 'kind': 'onedrive'}
    job = {'id': 'test-job', 'profiles': [profile], 'roots': [{'staging': str(tmp_path)}]}
    saved = {'onedrive_transfer': {'digest': sha256(source.read_bytes()).hexdigest(),
                                  'change_time': 123, 'session': {'offset': 3}}}
    observed = []
    engine = SimpleNamespace(bytes_done=10, check_cancel=lambda: None, transfer_metrics={'bytes_resumed': 0},
                             transfers=SimpleNamespace(checkpoint=lambda *_: None))
    engine.report_transfer = lambda *_: observed.append(engine.bytes_done)
    monkeypatch.setattr(resumable_copy, 'onedrive_upload_target',
                        lambda *_: (tmp_path / 'private.conf', profile['id'], 'folder/payload'))
    monkeypatch.setattr(resumable_copy, 'check_source_identity', lambda *_: None)
    monkeypatch.setattr('opencommander.cloud_trash._drive_history_main', lambda _: object())
    monkeypatch.setattr('opencommander.cloud_binding.require_profile_generation', lambda *args, **kwargs: None)
    monkeypatch.setattr('opencommander.external_cloud.profile_at_path', lambda *_: (profile, 'folder/payload'))
    monkeypatch.setattr('opencommander.windows_native.file_change_time', lambda _: 123)

    def provider_error():
        raise SafetyError('Fixture provider rejected request')

    def upload_folder(*_):
        if reconciled is None:
            provider_error()
        return DESTINATION

    def interrupted_upload(*arguments):
        arguments[-1](reconciled)
        provider_error()

    monkeypatch.setattr(upload, 'folder_for', upload_folder)
    monkeypatch.setattr(upload, 'run_upload', interrupted_upload)
    with pytest.raises(SafetyError, match='Fixture provider rejected request'):
        resumable_copy.upload_onedrive_file(engine, job, 0, source, tmp_path / 'payload',
                                          resumable_copy.signature(source.stat()), saved)
    assert observed == ([13] if reconciled is None else [13, 16])
    assert engine.transfer_metrics['bytes_resumed'] == (reconciled or 3)

@pytest.mark.parametrize('fresh_contents', [b'test-data', b'tampered!'])
def test_onedrive_version_checks_bytes_without_requiring_win_fsp_inode(tmp_path, monkeypatch, fresh_contents):
    import hashlib
    import os
    from opencommander import operations, windows_native

    target = tmp_path / 'upload'
    content = b'test-data'
    target.write_bytes(content)
    original = target.lstat()
    version = ['Drive42', 'Item17', '"etag"', '"ctag"', len(content)]
    native_target = operations.native_path(target)
    real_lstat = Path.lstat
    calls = 0

    def refreshed_stat(path, *args, **kwargs):
        nonlocal calls
        if path != native_target:
            return real_lstat(path, *args, **kwargs)
        calls += 1
        return SimpleNamespace(st_mode=original.st_mode, st_size=original.st_size,
                               st_dev=original.st_dev, st_ino=original.st_ino + calls,
                               st_mtime_ns=original.st_mtime_ns + calls)

    def fresh_digest(path, initial, check, *, provider_identity=False):
        assert path == native_target
        assert provider_identity
        return hashlib.sha256(fresh_contents).hexdigest()

    def verify_entry(path, mode, checksum):
        assert path == native_target and checksum == hashlib.sha256(content).hexdigest()

    monkeypatch.setattr(type(target), 'lstat', refreshed_stat)
    monkeypatch.setattr(windows_native, 'uncached_digest', fresh_digest)
    options = dict(ignore_inode=True, verify_entry=verify_entry, verification_identities={})
    with pytest.raises(SafetyError, match='File changed while verifying'):
        operations.fingerprint(target, **options)
    options['verification_identities'].clear()
    if fresh_contents == content:
        first = operations.fingerprint(target, onedrive_version=version, **options)
        assert first == operations.fingerprint(target, onedrive_version=version, **options)
        assert first != operations.fingerprint(target, onedrive_version=[version[0], 'OtherID', *version[2:]], **options)
    else:
        assert os.name == 'nt'
        with pytest.raises(SafetyError, match='Published file changed during final verification'):
            operations.fingerprint(target, onedrive_version=version, **options)


def test_onedrive_tree_verification_accepts_refreshed_directory_stat(tmp_path, monkeypatch):
    import stat
    from opencommander import operations

    root = tmp_path / 'published'
    directory = root / 'Nested'
    directory.mkdir(parents=True)
    native_directory = operations.native_path(directory)
    original = directory.lstat()
    real_lstat = Path.lstat
    reads = 0

    def refreshed_stat(path, *args, **kwargs):
        nonlocal reads
        if path != native_directory:
            return real_lstat(path, *args, **kwargs)
        reads += 1
        return SimpleNamespace(st_dev=original.st_dev, st_mode=original.st_mode,
                               st_ino=original.st_ino + reads, st_size=original.st_size + reads,
                               st_mtime_ns=original.st_mtime_ns + reads)

    checked = {}

    def verify_entry(path, mode, contents):
        assert stat.S_ISDIR(mode)
        checked[path.name] = contents

    monkeypatch.setattr(type(directory), 'lstat', refreshed_stat)
    with pytest.raises(SafetyError, match='File changed while verifying'):
        operations.fingerprint(root, ignore_inode=True, verify_entry=verify_entry)
    tree = {'.': (True, None, 'Folder1', 'Parent', None),
            'Nested': (True, None, 'Folder2', 'Folder1', None)}
    assert operations.fingerprint(root, ignore_inode=True, verify_entry=verify_entry, onedrive_tree=tree)
    assert checked == {'Nested': [], 'published': ['Nested']}
    with pytest.raises(SafetyError, match='OneDrive destination tree changed'):
        operations.fingerprint(root, verify_entry=verify_entry, onedrive_tree={'.': tree['.']})
