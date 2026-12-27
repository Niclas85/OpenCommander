import io
import json
import os
from pathlib import Path
import subprocess
import threading
import zipfile
from types import SimpleNamespace

import pytest
from opencommander import windows_native, windows_mounts


def test_mapped_smb_identity_uses_full_share_and_preserves_unc_format(monkeypatch):
    import win32file
    import win32wnet
    from pywintypes import error

    monkeypatch.setattr(win32file, 'GetDriveType', lambda root: 4)
    mapping = [r'\\nas\Test\subfolder']

    def resolve(drive):
        assert drive == 'Q:'
        if mapping[0] is None:
            raise error(2250, 'WNetGetConnection', 'No connection')
        return mapping[0]

    monkeypatch.setattr(win32wnet, 'WNetGetConnection', resolve)
    original = windows_native.mount_identity(r'Q:\leaf')
    assert original == dict(root='Q:\\', filesystem='smb', device=r'\\nas\test\subfolder')
    mapping[0] = r'\\NAS\TEST\SUBFOLDER'
    assert windows_native.mount_identity(r'Q:\leaf') == original
    mapping[0] = r'\\nas\Other\subfolder'
    assert windows_native.mount_identity(r'Q:\leaf') != original
    mapping[0] = None
    assert windows_native.mount_identity(r'Q:\leaf') is None
    assert windows_native.mount_identity(r'\\NAS\Test\leaf')['device'] == '\\\\nas\\test\\'


def test_old_mapped_smb_job_never_uses_unverified_letter(tmp_path, monkeypatch):
    from opencommander import resumable_copy
    from opencommander.transfer_store import guards_for

    source = tmp_path / 'source.txt'
    source.write_bytes(b'keep source')
    target = Path(r'Q:\target')
    expected = dict(root='Q:\\', filesystem='smb', device='q:\\')
    guards = guards_for([source]) + [dict(path=str(target), mount=expected)]
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], target, 'keep', guards)
    actual = resumable_copy.mount_identity

    def mount_identity(path):
        if Path(path) == target:
            return dict(root='Q:\\', filesystem='smb', device=r'\\nas\actual')
        return actual(path)

    monkeypatch.setattr(resumable_copy, 'mount_identity', mount_identity)
    monkeypatch.setattr(resumable_copy, 'validate_transfer_paths',
                        lambda *_: pytest.fail('Unverified SMB target was accessed'))
    with pytest.raises(SafetyError, match='Original SMB share was not recorded in this older job'):
        engine.transfer([source], target, job_id=job['id'])
    assert engine.transfers.get(job['id'])['status'] == 'blocked'
    assert source.read_bytes() == b'keep source'
    resumable_copy.discard(engine, job['id'])
    assert not engine.transfers.jobs()


def test_old_webdav_reservation_blocks_before_publication(tmp_path, monkeypatch):
    import hashlib
    from opencommander import resumable_copy
    from opencommander.transfer_store import guards_for

    source = tmp_path / 'source.txt'
    contents = b'keep source'
    source.write_bytes(contents)
    target = tmp_path / 'destination'
    target.mkdir()
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], target, 'keep', guards_for([source, target]))
    stage = target / '.OpenCommanderTransfer-legacy'
    stage.mkdir()
    reservation = stage / ('.OpenCommanderAllocate-' + hashlib.sha256(b'.').hexdigest())
    reservation.touch()
    job['roots'] = [dict(source=str(source), status='copying', size=len(contents), files=1,
                         staging=str(stage), target=str(target / source.name), smb_identity_tracked=True)]
    engine.transfers.save(job)
    monkeypatch.setattr(resumable_copy, 'native_webdav_stage', lambda path: Path(path) == stage)

    with pytest.raises(SafetyError, match='Cancel this transfer and retry the remaining items'):
        engine.transfer([source], target, job_id=job['id'])

    saved = engine.transfers.get(job['id'])
    assert saved['status'] == 'blocked' and saved['roots'][0]['status'] == 'copying'
    assert list(stage.iterdir()) == [reservation]
    assert reservation.read_bytes() == b''
    assert source.read_bytes() == contents
    assert not (target / source.name).exists()

    resumable_copy.discard(engine, job['id'])
    assert not engine.transfers.jobs() and not stage.exists()
    engine.transfer([source], target)
    assert (target / source.name).read_bytes() == contents


@pytest.mark.parametrize('mounted_account', ['original', 'different', None])
def test_resume_detects_reconnected_rclone_mount_before_next_scan(tmp_path, monkeypatch, mounted_account):
    from opencommander import resumable_copy
    from opencommander.transfer_store import guards_for

    source = tmp_path / 'file.txt'
    source.write_bytes(b'only the original mount receives these bytes')
    target = tmp_path / 'destination'
    target.mkdir()
    expected = dict(root=str(target), filesystem='fuse.rclone', device=str(target), cloud_binding='original')
    guards = guards_for([source]) + [dict(path=str(target), mount=expected)]
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], target, 'keep', guards)
    job.update(status='paused', manual_pause=True)
    engine.transfers.save(job)
    original_identity = resumable_copy.mount_identity
    observed_account = None
    registrations = []

    def identity(path):
        if Path(path) == target and observed_account is not None:
            return dict(expected, cloud_binding=observed_account)
        return original_identity(path)

    def register(paths):
        nonlocal observed_account
        registrations.append(paths)
        observed_account = mounted_account

    monkeypatch.setattr(resumable_copy, 'mount_identity', identity)
    monkeypatch.setattr(windows_mounts, 'register_mounts_for_paths', register)
    if mounted_account == 'original':
        engine.transfer([source], target, job_id=job['id'])
        assert (target / source.name).read_bytes() == source.read_bytes()
        assert not engine.transfers.jobs()
    else:
        message = 'Reconnect the online drive' if mounted_account is None else 'Drive missing or replaced'
        with pytest.raises(SafetyError, match=message):
            engine.transfer([source], target, job_id=job['id'])
        assert engine.transfers.get(job['id'])['status'] == 'blocked'
        assert not list(target.iterdir()) and not engine.history
    assert registrations == [[str(target)]]


def test_tools_rejects_ntfs_junction_even_with_matching_mount_process(tmp_path, monkeypatch):
    import _winapi
    from threading import Event
    from opencommander import commander_tools
    from opencommander.operations import SafetyError

    directory = tmp_path / 'directory'
    directory.mkdir()
    junction = tmp_path / 'mount'
    _winapi.CreateJunction(str(directory), str(junction))
    monkeypatch.setattr(windows_mounts, 'mounted_process', lambda root: (None, (), 'fixture:', junction))
    try:
        with pytest.raises(SafetyError, match='symbolic link'):
            commander_tools.scan(junction, False, Event())
    finally:
        junction.rmdir()
from opencommander.operations import FileEngine, SafetyError, checked_members, rename_new
from opencommander.platform_support import data_directory, helper_command, root_directory


@pytest.mark.parametrize('entry_point', ['OpenCommander.exe', 'helpers/OpenCommanderHelper.exe'])
def test_frozen_device_bridge_launches_the_packaged_helper(tmp_path, monkeypatch, entry_point):
    import sys

    monkeypatch.setattr(sys, 'frozen', True, raising=False)
    monkeypatch.setattr(sys, 'executable', str(tmp_path / entry_point))

    assert helper_command('device_bridge') == [str(tmp_path / 'helpers/OpenCommanderHelper.exe'), 'device_bridge']


def test_native_paths_and_drive_identity(tmp_path):
    assert data_directory().name == 'OpenCommander'
    assert root_directory().is_absolute()
    assert Path(tmp_path.anchor) in windows_native.drive_roots()
    identity = windows_native.mount_identity(tmp_path)
    assert identity['device'] and identity['filesystem']
    assert windows_native.remote_location(r'\\server\share\folder')
    assert not windows_native.remote_location(tmp_path)


@pytest.mark.parametrize('expected,match', [(b'good', True), (b'bad!', False)])
def test_delayed_rclone_upload_is_read_back_before_accepting_size(tmp_path, monkeypatch, expected, match):
    from hashlib import sha256
    from opencommander import provider_mounts, resumable_copy

    target = tmp_path / 'upload.bin'
    target.write_bytes(b'good')
    lstat = Path.lstat
    pending = iter((None, 2))

    def delayed_stat(path):
        if path == target:
            try:
                size = next(pending)
            except StopIteration:
                return lstat(path)
            if size is None:
                raise FileNotFoundError(path)
            return SimpleNamespace(st_size=size)
        return lstat(path)

    monkeypatch.setattr(Path, 'lstat', delayed_stat)
    monkeypatch.setattr(provider_mounts, 'managed', lambda path: path == target)
    monkeypatch.setattr(resumable_copy.time, 'sleep', lambda _: None)
    engine = FileEngine(tmp_path / 'state')
    expected_hash = sha256(expected).hexdigest()
    if match:
        assert resumable_copy.written_file_has_size(engine, target, len(expected), expected_hash, True)
    else:
        with pytest.raises(SafetyError, match='Staged upload checksum mismatch'):
            resumable_copy.written_file_has_size(engine, target, len(expected), expected_hash, True)


def test_staged_rclone_upload_waits_when_final_size_precedes_full_readback(tmp_path, monkeypatch):
    from hashlib import sha256
    from opencommander import resumable_copy

    expected = b'completed staging file'
    target = tmp_path / 'upload.bin'
    target.write_bytes(expected[:8])
    original_lstat = Path.lstat
    readings = []

    def published_size(path):
        if path == target:
            return SimpleNamespace(st_size=len(expected))
        return original_lstat(path)

    def publish_contents(delay):
        readings.append(delay)
        target.write_bytes(expected)

    monkeypatch.setattr(Path, 'lstat', published_size)
    monkeypatch.setattr(resumable_copy.time, 'sleep', publish_contents)
    engine = FileEngine(tmp_path / 'state')

    assert resumable_copy.wait_for_staged_upload(engine, target, len(expected), sha256(expected).hexdigest(), 0)
    assert readings == [0.25]


def test_disconnected_rclone_destination_preserves_the_saved_job(tmp_path, monkeypatch):
    from opencommander import resumable_copy

    directory = str(tmp_path / 'owned-mount')
    mount = {'root': directory, 'filesystem': 'fuse.rclone', 'device': directory}
    job = {'id': 'fixture', 'directory': directory, 'status': 'running', 'progress': {'bytes_done': 42},
           'guards': [{'path': directory, 'mount': mount}]}
    monkeypatch.setattr(resumable_copy, 'mount_identity', lambda _path: mount)
    assert not resumable_copy.pause_for_missing_rclone_destination(job)
    monkeypatch.setattr(resumable_copy, 'mount_identity', lambda _path: None)
    assert resumable_copy.pause_for_missing_rclone_destination(job)
    assert job['id'] == 'fixture' and job['progress'] == {'bytes_done': 42}
    assert job['status'] == 'paused' and job['manual_pause']
    assert job['waiting_for_rclone_destination'] and 'Reconnect the original destination' in job['error']


@pytest.mark.parametrize('change_published_file', [False, True])
def test_native_network_copy_proves_published_bytes_against_checkpoint(tmp_path, monkeypatch, change_published_file):
    from opencommander import resumable_copy

    source = tmp_path / 'source'
    source_file = source / 'nested' / 'data.bin'
    source_file.parent.mkdir(parents=True)
    source_file.write_bytes(b'original bytes')
    destination = tmp_path / 'destination'
    destination.mkdir()
    published_file = destination / source.name / 'nested' / 'data.bin'
    monkeypatch.setattr(resumable_copy, 'needs_native_network_readback',
                        lambda path: resumable_copy.native_path(destination) in resumable_copy.native_path(path).parents)
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], destination, 'keep')

    def change_before_record(progress):
        if progress['phase'] == 'verifying' and published_file.is_file():
            info = published_file.stat()
            published_file.write_bytes(b'modified bytes')
            os.utime(published_file, ns=(info.st_atime_ns, info.st_mtime_ns))

    if change_published_file:
        engine.metrics_report = change_before_record
        with pytest.raises(SafetyError, match=r'Published target does not match.*data\.bin'):
            engine.transfer([source], destination, job_id=job['id'])
        reopened = FileEngine(engine.state_dir)
        assert not reopened.history
        assert reopened.transfers.get(job['id'])['status'] == 'blocked'
        assert published_file.read_bytes() == b'modified bytes'
    else:
        engine.transfer([source], destination, job_id=job['id'])
        assert len(engine.history) == 1 and not engine.transfers.jobs()
        assert published_file.read_bytes() == b'original bytes'


@pytest.mark.parametrize('move', [False, True])
@pytest.mark.parametrize('replace_source', [False, True], ids=['missing', 'replaced'])
def test_ntfs_queued_transfer_rejects_missing_or_replaced_source_before_planning(tmp_path, move, replace_source):
    from opencommander.transfer_store import guards_for, mount_identity

    destination = tmp_path / 'destination'
    destination.mkdir()
    source = tmp_path / 'original.txt'
    original = tmp_path / 'shelved.txt'
    source.write_bytes(b'byte-identical fixture')
    info = source.stat()
    if mount_identity(source)['filesystem'].casefold() != 'ntfs':
        pytest.skip('This case requires native NTFS')
    state = tmp_path / 'state'
    engine = FileEngine(state)
    job = engine.transfers.create([source], destination, 'keep', guards_for([source, destination]), move=move)
    job.update(status='paused', manual_pause=True)
    engine.transfers.save(job)
    source.rename(original)
    if replace_source:
        source.write_bytes(original.read_bytes())
        os.utime(source, ns=(info.st_atime_ns, info.st_mtime_ns))
        assert source.stat().st_ino != info.st_ino
    reopened = FileEngine(state)
    reason = 'was replaced' if replace_source else 'is missing'
    with pytest.raises(SafetyError, match=f'Source file or folder {reason}'):
        reopened.transfer([source], destination, move=move, job_id=job['id'])
    assert list(destination.iterdir()) == [] and not reopened.history
    assert reopened.transfers.get(job['id'])['roots'] is None
    if replace_source:
        assert source.read_bytes() == original.read_bytes()
        source.rename(tmp_path / 'replacement.txt')
    original.rename(source)
    reopened.transfer([source], destination, move=move, job_id=job['id'])
    assert not reopened.transfers.jobs()
    assert (destination / source.name).read_bytes() == b'byte-identical fixture'
    assert source.exists() is not move
    FileEngine(state).undo()
    assert source.read_bytes() == b'byte-identical fixture' and not (destination / source.name).exists()


@pytest.mark.parametrize('provider', ['drive', 'dropbox'])
@pytest.mark.parametrize('variant', ['unchanged', 'volatile_directory', 'replaced_directory', 'volatile_file',
                                     'wrong_bytes', 'replaced_id', 'extra_member'])
def test_provider_publication_uses_one_payload_read_and_rechecks_provider_identity(tmp_path, monkeypatch, provider, variant):
    from hashlib import md5, sha256
    import stat
    from opencommander import operations, provider_mounts, windows_mounts, windows_native
    from opencommander.platform_support import native_path

    destination = tmp_path / 'published'
    (destination / 'Leer').mkdir(parents=True)
    data = b'Expected provider bytes'
    dropbox = provider == 'dropbox'
    if dropbox:
        data = data.ljust(4 * 1024 * 1024, b'X') + b'second block'

    def content_hash(payload):
        if dropbox:
            size = 4 * 1024 * 1024
            return sha256(b''.join(sha256(payload[index:index+size]).digest()
                                  for index in range(0, len(payload), size))).hexdigest()
        return md5(payload, usedforsecurity=False).hexdigest()
    published = destination / 'Grüße.txt'
    published.write_bytes(data)
    engine = FileEngine(tmp_path / 'state')
    operation = engine.begin('copy')
    monkeypatch.setattr(provider_mounts, 'managed', lambda path: path == destination)
    monkeypatch.setattr(windows_mounts, 'settle', lambda path: None)
    expected_snapshot = operations.fingerprint(destination, ignore_inode=True)
    files, requests = [], []
    original_open = Path.open

    def count_open(path, *args, **kwargs):
        if path == native_path(published) and args == ('rb',):
            files.append(path)
        return original_open(path, *args, **kwargs)

    def unexpected_extra_read(*_):
        pytest.fail('Provider publication started an additional uncached payload read')

    monkeypatch.setattr(Path, 'open', count_open)
    monkeypatch.setattr(windows_native, 'uncached_digest', unexpected_extra_read)

    class RefreshedStat:
        def __init__(self, original, offset):
            self.original = original
            self.st_ino = original.st_ino + offset
            self.st_size = original.st_size + offset
            self.st_mtime_ns = original.st_mtime_ns + (offset if dropbox else 0)

        def __getattr__(self, name):
            return getattr(self.original, name)

    original_lstat = Path.lstat
    unstable = native_path(published if variant == 'volatile_file' else destination / 'Leer')
    stat_reads = []

    def refreshed_stat(path):
        info = original_lstat(path)
        if path == unstable and variant in ('volatile_directory', 'replaced_directory', 'volatile_file'):
            stat_reads.append(path)
            return RefreshedStat(info, len(stat_reads) - 1)
        return info

    monkeypatch.setattr(Path, 'lstat', refreshed_stat)

    def inventory():
        requests.append(len(files))
        provider_content = b'Other provider bytes' if variant == 'wrong_bytes' else data
        tree = {
            '.': (('root-id', True, -1, ''), None),
            'Leer': (('empty-id', True, -1, ''), None),
            'Grüße.txt': (('file-id', False, len(data), ''), content_hash(provider_content)),
        }
        if variant == 'extra_member':
            tree['foreign.txt'] = (('foreign-id', False, 0, ''), content_hash(b''))
        if variant == 'replaced_id' and len(requests) == 2:
            tree['Grüße.txt'] = (('new-id', False, len(data), ''), tree['Grüße.txt'][1])
        if variant == 'replaced_directory' and len(requests) == 2:
            tree['Leer'] = (('new-dir-id', True, -1, ''), None)
        return 'provider-proof', tree

    def check_checkpoint(path, mode, proof):
        if stat.S_ISREG(mode):
            assert proof == sha256(data).hexdigest()

    def record():
        engine.record(operation, tmp_path / 'source', destination, 'copy', cancellable=True,
                      verify_entry=check_checkpoint, provider_inventory=inventory,
                      provider_checksum='dropbox' if dropbox else 'md5')

    if variant in ('unchanged', 'volatile_directory'):
        record()
        assert operation['records'][0]['snapshot'] == expected_snapshot
    else:
        message = 'File changed while verifying' if variant == 'volatile_file' else ('Dropbox' if dropbox else 'Google Drive')
        with pytest.raises(SafetyError, match=message):
            record()
        assert not operation['records']
    assert files == [native_path(published)]
    assert requests == ([0, 1] if variant in ('unchanged', 'replaced_id', 'replaced_directory', 'volatile_directory') else [0])


def test_native_network_proof_rechecks_contents_after_the_first_hash(tmp_path, monkeypatch):
    from opencommander import resumable_copy

    source = tmp_path / 'source'
    source.mkdir()
    name = 'Grüße.bin'
    original = b'a' * (1024 * 1024 + 19)
    (source / name).write_bytes(original)
    destination = tmp_path / 'destination'
    destination.mkdir()
    published = destination / source.name / name
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], destination, 'keep')
    monkeypatch.setattr(resumable_copy, 'needs_native_network_readback',
                        lambda path: resumable_copy.native_path(destination) in resumable_copy.native_path(path).parents)
    verifier = resumable_copy.published_copy_verifier

    def change_after_hash(owner, identifier, index, target, **options):
        verify = verifier(owner, identifier, index, target, **options)

        def entry(path, mode, proof):
            verify(path, mode, proof)
            if path.name == name:
                before = published.stat()
                with published.open('r+b') as stream:
                    stream.seek(-1, os.SEEK_END)
                    stream.write(b'b')
                os.utime(published, ns=(before.st_atime_ns, before.st_mtime_ns))
                after = published.stat()
                assert os.path.samestat(before, after)
                assert (before.st_size, before.st_mtime_ns) == (after.st_size, after.st_mtime_ns)
        return entry

    monkeypatch.setattr(resumable_copy, 'published_copy_verifier', change_after_hash)
    with pytest.raises(SafetyError, match='Published file changed during final verification'):
        engine.transfer([source], destination, job_id=job['id'])
    saved = FileEngine(engine.state_dir)
    assert not saved.history and saved.transfers.get(job['id'])['status'] == 'blocked'
    assert published.read_bytes() == original[:-1] + b'b'


def test_native_network_copy_pauses_after_final_directory_access(tmp_path, monkeypatch):
    from opencommander import resumable_copy
    from opencommander.operations import Cancelled

    source = tmp_path / 'source'
    source.mkdir()
    (source / 'file.txt').write_bytes(b'payload')
    destination = tmp_path / 'destination'
    destination.mkdir()
    published = destination / source.name
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], destination, 'keep')
    monkeypatch.setattr(resumable_copy, 'needs_native_network_readback', lambda path: path == published)
    list_directory = Path.iterdir
    active_checks = []
    paused_inside_listing = False

    def observe(metrics):
        if metrics.get('directory_check'):
            active_checks.append(metrics['directory_check'])

    def pause_at_final_listing(directory):
        nonlocal paused_inside_listing
        if directory == resumable_copy.native_path(published) and len(active_checks) == 2 and not paused_inside_listing:
            paused_inside_listing = True
            assert active_checks[-1]['path'] == Path(source.name)
            assert active_checks[-1]['started'] >= active_checks[0]['started']
            engine.pause.set()
            engine.cancel.set()
        return list_directory(directory)

    engine.metrics_report = observe
    with monkeypatch.context() as patch:
        patch.setattr(Path, 'iterdir', pause_at_final_listing)
        with pytest.raises(Cancelled):
            engine.transfer([source], destination, job_id=job['id'])
    assert paused_inside_listing
    reopened = FileEngine(engine.state_dir)
    saved = reopened.transfers.get(job['id'])
    assert saved['status'] == 'paused' and 'directory_check' not in saved['progress']
    assert not reopened.history
    reopened.transfer([source], destination, job_id=job['id'])
    assert len(reopened.history) == 1 and not reopened.transfers.jobs()
    assert (published / 'file.txt').read_bytes() == b'payload'


@pytest.mark.parametrize('subfolder', [False, True])
def test_native_network_proof_rechecks_late_directory_entries(tmp_path, monkeypatch, subfolder):
    import stat
    from opencommander import resumable_copy

    source = tmp_path / 'source'
    destination = tmp_path / 'destination'
    target = destination / source.name
    (source / 'z-Ordner').mkdir(parents=True)
    destination.mkdir()
    (source / 'a-Datei.bin').write_bytes(b'root contents')
    (source / 'z-Ordner' / 'Grüße.bin').write_bytes(b'nested contents')
    directory = target / 'z-Ordner' if subfolder else target
    late = directory / 'late.txt'
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], destination, 'keep')
    monkeypatch.setattr(resumable_copy, 'needs_native_network_readback',
                        lambda path: resumable_copy.native_path(destination) in resumable_copy.native_path(path).parents)
    original = resumable_copy.published_copy_verifier
    checked = []

    def inject(owner, identifier, index, output, **options):
        verify = original(owner, identifier, index, output, **options)

        def entry(path, mode, proof):
            verify(path, mode, proof)
            if stat.S_ISREG(mode):
                checked.append(path)
                if len(checked) == 2:
                    before = directory.stat()
                    late.write_bytes(b'late test content')
                    os.utime(directory, ns=(before.st_atime_ns, before.st_mtime_ns))
        return entry

    with monkeypatch.context() as patch:
        patch.setattr(resumable_copy, 'published_copy_verifier', inject)
        with pytest.raises(SafetyError, match='Published directory contents changed') as error:
            engine.transfer([source], destination, job_id=job['id'])
    assert directory.name in str(error.value)
    reopened = FileEngine(engine.state_dir)
    assert not reopened.history and reopened.transfers.get(job['id'])['status'] == 'blocked'
    assert late.read_bytes() == b'late test content'
    late.unlink()
    reopened.transfer([source], destination, job_id=job['id'])
    assert len(reopened.history) == 1
    assert sorted(p.relative_to(source).as_posix() for p in source.rglob('*')) == sorted(
        p.relative_to(target).as_posix() for p in target.rglob('*'))


@pytest.mark.parametrize('extra_kind', ['companion', 'changed', 'ordinary', 'truncated', 'unpaired'])
@pytest.mark.parametrize('restart', [False, True])
def test_smb_publication_recognizes_only_verified_appledouble_companions(tmp_path, monkeypatch, extra_kind, restart):
    import struct
    from opencommander import resumable_copy
    from opencommander.operations import Cancelled

    source = tmp_path / 'source'
    source.mkdir()
    (source / 'Grüße.txt').write_bytes(b'copied file')
    (source / '._ordinary.txt').write_bytes(b'explicit file with a dot-underscore name')
    destination = tmp_path / 'destination'
    destination.mkdir()
    target = destination / source.name
    companion = struct.pack('>II16xHIII', 0x00051607, 0x00020000, 1, 9, 38, 32) + bytes(32)
    extra = target / ('._missing.txt' if extra_kind == 'unpaired' else '._Grüße.txt')
    payload = {'ordinary': b'new user content', 'truncated': companion[:-1]}.get(extra_kind, companion)
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], destination, 'keep')
    monkeypatch.setattr(resumable_copy, 'needs_native_network_readback',
                        lambda path: resumable_copy.native_path(path) == resumable_copy.native_path(target))
    monkeypatch.setattr(resumable_copy, 'is_windows_smb_partial',
                        lambda path: resumable_copy.native_path(path) == resumable_copy.native_path(target))
    record = engine.record

    def publish_with_extra(*args, **kwargs):
        extra.write_bytes(payload)
        if restart:
            engine.manual_pause = True
            engine.pause.set()
            engine.cancel.set()
            engine.check_cancel()
        return record(*args, **kwargs)

    monkeypatch.setattr(engine, 'record', publish_with_extra)
    if restart:
        with pytest.raises(Cancelled):
            engine.transfer([source], destination, job_id=job['id'])
        engine = FileEngine(engine.state_dir)
        saved = engine.transfers.get(job['id'])
        assert saved['status'] == 'paused' and saved['roots'][0]['status'] == 'published'
    if extra_kind not in ('companion', 'changed'):
        with pytest.raises(SafetyError, match='Published target does not match|Partial folder changed'):
            engine.transfer([source], destination, job_id=job['id'])
        assert not FileEngine(engine.state_dir).history
        assert engine.transfers.get(job['id'])['status'] == 'blocked'
        assert extra.read_bytes() == payload
        return

    engine.transfer([source], destination, job_id=job['id'])
    reopened = FileEngine(engine.state_dir)
    assert len(reopened.history) == 1 and not reopened.transfers.jobs()
    assert (target / '._ordinary.txt').read_bytes() == (source / '._ordinary.txt').read_bytes()
    assert extra.read_bytes() == payload
    if extra_kind == 'changed':
        extra.write_bytes(payload[:-1] + b'x')
        with pytest.raises(SafetyError):
            reopened.undo()
        assert extra.read_bytes() == payload[:-1] + b'x'
        assert (target / 'Grüße.txt').read_bytes() == b'copied file'
        return
    reopened.undo()
    assert not target.exists() and (source / 'Grüße.txt').read_bytes() == b'copied file'
    assert next(destination.glob(f'.OpenCommanderUndo-*/{source.name}/{extra.name}')).read_bytes() == payload


def test_windows_smb_listing_and_size_distinguish_appledouble_and_ordinary_names(tmp_path, monkeypatch):
    import struct
    from opencommander import filesystem, resumable_copy, windows_native

    companion = struct.pack('>II16xHIII', 0x00051607, 0x00020000, 1, 9, 38, 32) + bytes(32)
    files = {'Grüße.txt': b'content', '._Grüße.txt': companion, '._unpaired': companion,
             'plain': b'plain', '._plain': b'ordinary content', 'other': b'content',
             '._other': companion[:-1]}
    for name, data in files.items():
        (tmp_path / name).write_bytes(data)

    all_bytes = sum(len(data) for data in files.values())
    assert {item.name for item in filesystem.listing(tmp_path, True)} == files.keys()
    assert windows_native.directory_size(tmp_path)['bytes'] == all_bytes
    monkeypatch.setattr(resumable_copy, 'is_windows_smb_partial', lambda directory: directory == tmp_path)
    assert {item.name for item in filesystem.listing(tmp_path, True)} == files.keys() - {'._Grüße.txt'}
    report = windows_native.directory_size(tmp_path)
    assert (report['files'], report['bytes'], report['complete']) == (len(files) - 1, all_bytes - len(companion), True)
    assert (tmp_path / '._Grüße.txt').read_bytes() == companion


@pytest.mark.parametrize('stable_file', [True, False])
def test_windows_smb_compare_refreshes_first_write_time_without_accepting_changes(tmp_path, monkeypatch,
                                                                                 stable_file):
    from threading import Event
    from opencommander import commander_tools, resumable_copy

    left = tmp_path / 'left'
    right = tmp_path / 'right'
    left.mkdir()
    right.mkdir()
    target = right / 'file.txt'
    for directory in (left, right):
        (directory / target.name).write_bytes(b'same contents')
    actual_identity = commander_tools.identity
    seen = 0

    def identity_with_provisional_time(path):
        nonlocal seen
        identity = actual_identity(path)
        if path != target:
            return identity
        seen += 1
        if seen == 1:
            return (*identity[:4], identity[4] - 1_000_000_000, identity[5])
        if seen > 2 and not stable_file:
            return (*identity[:4], identity[4] + 1_000_000_000, identity[5])
        return identity

    monkeypatch.setattr(commander_tools, 'identity', identity_with_provisional_time)
    monkeypatch.setattr(resumable_copy, 'is_windows_smb_partial', lambda path: path == target)
    rows, warnings = commander_tools.compare(left, right, False, Event())
    assert not warnings and len(rows) == 1 and seen >= 3
    assert rows[0][:2] == (target.name, 'equal' if stable_file else 'unreadable')


@pytest.mark.parametrize('boundary', ['copy_record', 'final_history'])
def test_locked_transfer_history_does_not_forget_the_published_copy(tmp_path, monkeypatch, boundary):
    import json
    import win32con
    import win32file

    source = tmp_path / 'source.txt'
    source.write_bytes(b'published payload')
    destination = tmp_path / 'destination'
    destination.mkdir()
    target = destination / source.name
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], destination, 'keep')
    method = 'record' if boundary == 'copy_record' else 'finish'
    original = getattr(engine, method)
    history = engine.state_dir / 'history.json'
    locked = None
    identity = None

    def hold_history(*args, **kwargs):
        nonlocal locked, identity
        if locked is None:
            identity = target.stat().st_ino
            locked = win32file.CreateFile(str(history), win32con.GENERIC_READ,
                                          win32con.FILE_SHARE_READ | win32con.FILE_SHARE_WRITE,
                                          None, win32con.OPEN_EXISTING, 0, None)
        return original(*args, **kwargs)

    try:
        with monkeypatch.context() as patch:
            patch.setattr(engine, method, hold_history)
            for _ in range(2):
                with pytest.raises(PermissionError):
                    engine.transfer([source], destination, job_id=job['id'])
                saved = engine.transfers.get(job['id'])
                assert saved and saved['status'] == 'blocked'
                assert target.stat().st_ino == identity and target.read_bytes() == source.read_bytes()
                records = json.loads(history.read_text())['history']
                assert sum(len(operation['records']) for operation in records) == (boundary == 'final_history')
    finally:
        if locked is not None:
            locked.Close()

    reopened = FileEngine(engine.state_dir)
    reopened.transfer([source], destination, job_id=job['id'])
    assert not reopened.transfers.jobs() and target.stat().st_ino == identity
    assert len(reopened.history) == 1 and len(reopened.history[0]['records']) == 1
    reopened.undo()
    assert source.read_bytes() == b'published payload' and not target.exists()


def test_local_directory_listing_preserves_windows_metadata(tmp_path):
    import _winapi
    import win32con
    import win32file
    from opencommander.filesystem import listing

    local = tmp_path / 'listing'
    local.mkdir()
    ordinary = local / 'Grüße 日本語.txt'
    ordinary.write_bytes(b'contents')
    os.utime(ordinary, (1700000000, 1700000001))
    hidden = local / 'dos-hidden.txt'
    hidden.touch()
    win32file.SetFileAttributes(str(hidden), win32con.FILE_ATTRIBUTE_HIDDEN)
    (local / '.dot-hidden').touch()
    folder = local / 'folder'
    folder.mkdir()
    junction = local / 'junction'
    _winapi.CreateJunction(str(folder), str(junction))
    try:
        rows = {entry.name: entry for entry in listing(local)}
        assert set(rows) == {ordinary.name, folder.name, junction.name}
        file = rows[ordinary.name]
        assert (file.path, file.size, file.modified, file.directory, file.link) == (
            ordinary, ordinary.stat().st_size, ordinary.stat().st_mtime, False, False)
        assert rows[folder.name].directory and not rows[folder.name].link
        assert rows[junction.name].directory and rows[junction.name].link
        assert {entry.name for entry in listing(local, hidden=True)} == set(rows) | {hidden.name, '.dot-hidden'}
        assert listing(folder) == []
        with pytest.raises(FileNotFoundError):
            listing(local / 'missing')
    finally:
        junction.rmdir()


@pytest.mark.parametrize(('result', 'launched'), [(0, True), (-2147023673, False), (-2147467259, None)])
def test_open_with_uses_native_picker_without_requesting_default_changes(monkeypatch, result, launched):
    import ctypes

    file = r'C:\Test Ordner\Bild ä.png'
    request = {'path': file, 'owner': 1024}

    def picker(parent, reference):
        assert parent == 1024
        info = ctypes.cast(reference, picker.argtypes[1]).contents
        assert (info.path, info.class_name, info.flags) == (file, None, 4)
        return result

    monkeypatch.setattr(ctypes.windll, 'shell32', SimpleNamespace(SHOpenWithDialog=picker))
    if launched is None:
        with pytest.raises(OSError, match='0x80004005'):
            windows_native.dispatch('open-with', request)
    else:
        assert windows_native.dispatch('open-with', request) == {'launched': launched}


def test_directory_size_skips_known_links_and_continues_after_a_missing_entry(tmp_path, monkeypatch):
    from contextlib import contextmanager

    target = tmp_path / 'fixture'
    target.mkdir()
    (target / 'own.txt').write_bytes(b'12345')
    missing = target / 'missing.txt'
    missing.touch()
    link_target = tmp_path / 'link-target'
    link_target.mkdir()
    (link_target / 'other.txt').write_bytes(b'not part of the folder')
    link = target / 'link'
    result = subprocess.run(['cmd.exe', '/c', 'mklink', '/J', str(link), str(link_target)],
                            capture_output=True, check=True)
    assert result.returncode == 0 and link.is_junction()
    scandir = os.scandir

    @contextmanager
    def list_with_removed_entry(path):
        with scandir(path) as stream:
            if Path(path) != target:
                yield stream
                return
            entries = {entry.name: entry for entry in stream}
            missing.unlink()
            missing_entry = SimpleNamespace(is_symlink=lambda: False, is_junction=lambda: False,
                                            stat=lambda **options: missing.stat(**options))
            yield iter((missing_entry, entries['link'], entries['own.txt']))

    try:
        with monkeypatch.context() as patch:
            patch.setattr(os, 'scandir', list_with_removed_entry)
            size = windows_native.directory_size(target)
        assert size == dict(bytes=5, files=1, directories=0, errors=1, complete=False)
    finally:
        link.rmdir()


@pytest.mark.parametrize('kind, expected', [('read-only', 19), ('writable', 5), ('unavailable', 5), ('provider', 5)])
def test_write_error_explains_only_a_confirmed_local_readonly_volume(tmp_path, monkeypatch, kind, expected):
    import win32api
    import win32con
    import win32file
    from opencommander import provider_mounts

    target = tmp_path / 'requested.bin'
    original = OSError(0, 'Fixture access denied', str(target), 5)
    assert isinstance(original, PermissionError)

    def volume_path(directory):
        if kind == 'provider':
            pytest.fail('Must not query the volume of a registered provider')
        if kind == 'unavailable':
            raise OSError('Volume metadata unavailable')
        assert Path(directory) == tmp_path
        return tmp_path.anchor

    flags = win32con.FILE_READ_ONLY_VOLUME if kind == 'read-only' else 0
    monkeypatch.setattr(win32file, 'GetVolumePathName', volume_path)
    monkeypatch.setattr(win32api, 'GetVolumeInformation', lambda _: ('fixture', 0, 255, flags, 'CDFS'))
    monkeypatch.setattr(provider_mounts, '_roots', {tmp_path} if kind == 'provider' else set())
    result = windows_native.explain_volume_write_error(target, original)
    assert result.winerror == expected
    assert result.filename == str(target)
    if expected == 5:
        assert result is original


def test_remote_trash_recognizes_extended_windows_recovery_paths(tmp_path, monkeypatch):
    from opencommander import provider_mounts
    from opencommander.platform_support import native_path
    mount = tmp_path / 'provider'
    mount.mkdir()
    monkeypatch.setattr(provider_mounts, '_roots', {mount})
    refreshed = []
    monkeypatch.setattr(windows_mounts, 'settle', lambda path: refreshed.append(path))
    target = mount / 'document.txt'
    target.write_bytes(b'recovery verification')
    engine = FileEngine(tmp_path / 'state')
    operation = engine.trash([target])
    record, = operation['records']
    recovery = Path(record['destination'])
    assert recovery == native_path(recovery)
    assert provider_mounts.rclone_mount(recovery) == (mount, str(mount))
    assert record['snapshot_version'] == 2 and record['snapshot']
    assert refreshed == [recovery]
    assert not target.exists()
    FileEngine(engine.state_dir).undo(operation['id'])
    assert target.read_bytes() == b'recovery verification'


@pytest.mark.parametrize('change', ['precision', 'bytes', 'second', 'mount'])
def test_webdav_undo_accepts_timestamp_precision_change_only(tmp_path, monkeypatch, change):
    from opencommander import provider_mounts

    mount = tmp_path / 'webdav'
    mount.mkdir()
    monkeypatch.setattr(provider_mounts, '_roots', {mount})
    monkeypatch.setattr(windows_mounts, 'settle', lambda _: False)
    monkeypatch.setattr(windows_mounts, 'webdav_mount', lambda _: mount)
    source = tmp_path / 'draft.txt'
    target = mount / source.name
    original = b'unchanged data'
    target.write_bytes(original)
    mtime = 1_700_000_000_000_000_000
    os.utime(target, ns=(mtime, mtime + 432_000_000))
    engine = FileEngine(tmp_path / 'profile')
    operation = engine.begin('move')
    engine.record(operation, source, target, 'move')
    assert operation['records'][0]['snapshot_version'] == 4

    if change == 'mount':
        monkeypatch.setattr(windows_mounts, 'webdav_mount', lambda _: tmp_path / 'other')
    if change == 'bytes':
        target.write_bytes(b'different data')
    later = mtime + 1_000_000_000 if change == 'second' else mtime
    os.utime(target, ns=(later, later))

    restarted = FileEngine(engine.state_dir)
    if change == 'precision':
        restarted.undo(operation['id'])
        assert source.read_bytes() == original
        assert not target.exists()
        assert not restarted.history
    else:
        with pytest.raises(SafetyError, match='Undo stopped'):
            restarted.undo(operation['id'])
        assert not source.exists()
        assert target.exists()
        assert restarted.history[0]['id'] == operation['id']


@pytest.mark.parametrize('change', [None, 'connection', 'content'])
def test_webdav_trash_undo_rechecks_bound_connection_and_contents(tmp_path, monkeypatch, change):
    from opencommander import provider_mounts

    mount = tmp_path / 'webdav'
    mount.mkdir()
    monkeypatch.setattr(provider_mounts, '_roots', {mount})
    monkeypatch.setattr(windows_mounts, 'settle', lambda _: False)
    monkeypatch.setattr(windows_mounts, 'webdav_mount', lambda _: mount)
    monkeypatch.setattr(windows_mounts, 'webdav_recovery_binding', lambda _: 'first')
    original = mount / 'test.txt'
    original.write_bytes(b'original')
    engine = FileEngine(tmp_path / 'profile')
    operation = engine.trash([original])
    record, = operation['records']
    assert record['snapshot_version'] == 10
    recovery = Path(record['destination'])
    if change == 'connection':
        monkeypatch.setattr(windows_mounts, 'webdav_recovery_binding', lambda _: 'different')
    elif change == 'content':
        timestamp = recovery.stat().st_mtime_ns
        recovery.write_bytes(b'modified')
        os.utime(recovery, ns=(timestamp, timestamp))

    restarted = FileEngine(engine.state_dir)
    if change:
        with pytest.raises(SafetyError, match='Undo stopped'):
            restarted.undo(operation['id'])
        assert not original.exists() and recovery.exists()
    else:
        restarted.undo(operation['id'])
        assert original.read_bytes() == b'original' and not recovery.exists()


@pytest.mark.parametrize('webdav', [False, True])
def test_writeback_warning_and_transfer_id_survive_restart_after_target_detaches(tmp_path, monkeypatch, webdav):
    from opencommander import provider_mounts
    from opencommander.history_ui import describe
    from opencommander.transfer_store import guards_for

    target = tmp_path / 'provider'
    target.mkdir()
    source = tmp_path / 'fixture.bin'
    source.write_bytes(b'provider verification')
    engine = FileEngine(tmp_path / 'state')
    roots = {target}
    monkeypatch.setattr(provider_mounts, '_roots', roots)
    if webdav:
        monkeypatch.setattr(windows_mounts, 'webdav_mount',
                            lambda path: target if target in roots and (path == target or target in path.parents) else None)
    monkeypatch.setattr(windows_mounts, 'writeback_cache_enabled', lambda path: path in roots)
    monkeypatch.setattr(windows_mounts, 'settle', lambda _: None)
    job = engine.transfers.create([source], target, 'keep', guards_for([source, target]))

    def report(phase, name=''):
        if phase == 'complete':
            roots.clear()

    monkeypatch.setattr(engine, 'report_transfer', report)
    completed = engine.transfer([source], target, job_id=job['id'])
    restarted = FileEngine(engine.state_dir)
    saved, = restarted.history
    assert completed['id'] == saved['id']
    assert saved['transfer_id'] == job['id'] and saved['provider_sync_unverified'] is True
    assert saved['records'][0]['snapshot_version'] == (4 if webdav else 2)
    assert 'Cloud-Sync unbestätigt' in describe(saved)
    assert 'Cloud sync unverified' in describe(saved, german=False)
    assert restarted.transfers.get(job['id']) is None
    with pytest.raises(SafetyError, match='provider mount is unavailable'):
        restarted.undo(saved['id'])
    failure = FileEngine(engine.state_dir).history[0]['undo_error']
    assert failure == {'code': 'provider_mount_unavailable', 'path': str(target / source.name)}
    assert 'ursprüngliche Online-Ort ist nicht verbunden' in describe(restarted.history[0])
    assert 'original online location is disconnected' in describe(restarted.history[0], german=False)
    assert (target / source.name).read_bytes() == source.read_bytes()

    roots.add(target)
    with pytest.raises(SafetyError, match='cloud sync cannot be verified independently'):
        restarted.undo(saved['id'])
    assert restarted.history[0]['undo_error']['code'] == 'cloud_sync_unverified'
    assert (target / source.name).read_bytes() == source.read_bytes()


@pytest.mark.parametrize('read_mode', ['copy', 'resume'])
@pytest.mark.parametrize('mount_kind', ['cloud', 'local', 'portable', 'local-cache'])
def test_invalid_argument_during_cloud_read_explains_retry(tmp_path, monkeypatch, mount_kind, read_mode):
    import errno
    import hashlib
    from opencommander import provider_mounts, resumable_copy

    mount = tmp_path / 'source'
    mount.mkdir()
    monkeypatch.setattr(provider_mounts, '_roots', set())
    monkeypatch.setattr(provider_mounts, '_portable_roots', set())
    if mount_kind != 'local':
        provider_mounts.register(mount, portable=mount_kind == 'portable')

    class FailedRead:
        def read(self, _):
            raise OSError(errno.EINVAL, 'Invalid argument')

    source = mount / 'file.bin'
    target = tmp_path / 'partial.bin'
    read_path = tmp_path / 'cached-download.bin' if mount_kind == 'local-cache' else source
    target.write_bytes(b'existing verified prefix')
    with pytest.raises(OSError) as caught:
        if read_mode == 'copy':
            fd = os.open(target, os.O_WRONLY | os.O_APPEND)
            resumable_copy.write_rest(FileEngine(tmp_path / 'profile'), FailedRead(), fd, source, target,
                                      hashlib.sha256(), read_path=read_path)
        else:
            resumable_copy.read_source_chunk(FailedRead(), 1024, resumable_copy.native_path(read_path))
    assert caught.value.errno == errno.EINVAL
    if mount_kind == 'cloud':
        assert 'Reading from the online drive failed' in str(caught.value)
        assert caught.value.filename == str(source)
    else:
        assert caught.value.strerror == 'Invalid argument'
    assert target.read_bytes() == b'existing verified prefix'


def test_profile_acl_migrates_metadata_without_touching_existing_subtrees(tmp_path):
    import win32api
    import win32con
    import win32security
    from PySide6.QtCore import QSettings

    state = tmp_path / 'profile'
    state.mkdir()
    engine = FileEngine(state)
    engine.save()
    sqlite_path = engine.transfers.path
    settings = QSettings(str(state / 'settings.ini'), QSettings.IniFormat)
    settings.setValue('fixture', 42)
    settings.sync()
    online_directory = state / 'online'
    online_directory.mkdir()
    config = online_directory / 'rclone.conf'
    original_config = b'[oc_fixture]\ntype = drive\ntoken = synthetic\n'
    config.write_bytes(original_config)
    metadata = (state / 'settings.ini', engine.history_file, sqlite_path, online_directory, config)
    existing_child = state / 'mounts'
    existing_child.mkdir()
    everyone = win32security.CreateWellKnownSid(win32security.WinWorldSid, None)
    system = win32security.CreateWellKnownSid(win32security.WinLocalSystemSid, None)
    token = win32security.OpenProcessToken(win32api.GetCurrentProcess(), win32con.TOKEN_QUERY)
    try:
        user = win32security.GetTokenInformation(token, win32security.TokenUser)[0]
    finally:
        token.Close()
    descriptor_flags = win32security.DACL_SECURITY_INFORMATION
    acl = win32security.ACL()
    acl.AddAccessAllowedAce(win32security.ACL_REVISION, win32con.GENERIC_ALL, user)
    acl.AddAccessAllowedAce(win32security.ACL_REVISION, win32con.GENERIC_READ, everyone)
    acl.AddAccessAllowedAceEx(win32security.ACL_REVISION, win32con.CONTAINER_INHERIT_ACE,
                              win32con.GENERIC_READ, everyone)
    for path in (state, *metadata):
        win32security.SetNamedSecurityInfo(str(path), win32security.SE_FILE_OBJECT,
                                           descriptor_flags, None, None, acl, None)

    def readers(path):
        descriptor = win32security.GetNamedSecurityInfo(str(path), win32security.SE_FILE_OBJECT, descriptor_flags)
        dacl = descriptor.GetSecurityDescriptorDacl()
        return {str(dacl.GetAce(index)[2]) for index in range(dacl.GetAceCount())}

    assert all(str(everyone) in readers(path) for path in (state, *metadata, existing_child))
    prior_child = readers(existing_child)
    windows_native.protect_profile_metadata(state)
    engine.save()
    settings.setValue('fixture', 43)
    settings.sync()
    store_job = engine.transfers.create([tmp_path / 'source'], tmp_path, 'keep')
    assert FileEngine(state).transfers.get(store_job['id']) == store_job
    assert QSettings(str(state / 'settings.ini'), QSettings.IniFormat).value('fixture', type=int) == 43
    with engine.transfers.connection() as database:
        database.execute('UPDATE jobs SET data = ? WHERE id = ?', ('{}', store_job['id']))
        journal = state / 'transfers.sqlite3-journal'
        assert journal.is_file()
        assert readers(journal) == {str(user), str(system)}
    for path in (state, *metadata):
        assert readers(path) == {str(user), str(system)}
    assert readers(existing_child) == prior_child
    assert config.read_bytes() == original_config



def test_mapped_network_location_disconnect_is_not_forced(monkeypatch):
    import pywintypes
    import win32wnet
    from winerror import ERROR_OPEN_FILES
    from opencommander import windows_native

    request = dict(id='R:\\', remote=r'\\fixture\share')
    calls = []
    monkeypatch.setattr(win32wnet, 'WNetGetConnection', lambda drive: r'\\fixture\other')

    def detach(identifier, flags, force):
        calls.append((identifier, flags, force))
        if len(calls) == 1:
            raise pywintypes.error(ERROR_OPEN_FILES, 'WNetCancelConnection2', '')

    monkeypatch.setattr(win32wnet, 'WNetCancelConnection2', detach)
    with pytest.raises(RuntimeError, match='different share'):
        windows_native.disconnect_network_location(request)
    assert not calls

    monkeypatch.setattr(win32wnet, 'WNetGetConnection', lambda drive: r'\\fixture\share')
    with pytest.raises(RuntimeError, match='Files on the share are still open'):
        windows_native.disconnect_network_location(request)
    assert calls == [('R:', 0, False)]
    windows_native.disconnect_network_location(request)
    assert calls == [('R:', 0, False)] * 2


@pytest.mark.parametrize('sequence', [(5, 21), (32, 1167), (None, 15)])
def test_safe_eject_waits_for_native_removal_status(monkeypatch, sequence):
    import pywintypes
    import win32api
    import win32com.client
    calls, states = [], iter(sequence)
    item = SimpleNamespace(InvokeVerb=lambda verb: calls.append(verb))
    shell = SimpleNamespace(Namespace=lambda namespace: SimpleNamespace(ParseName=lambda drive: item))
    monkeypatch.setattr(win32com.client, 'Dispatch', lambda name: shell)
    def volume(path):
        error = next(states)
        if error is not None:
            raise pywintypes.error(error, 'GetVolumeInformation', 'synthetic device transition')
        return ('test', 1, 255, 0, 'exFAT')
    monkeypatch.setattr(win32api, 'GetVolumeInformation', volume)
    monkeypatch.setattr(windows_native, 'locations', lambda: [])
    monkeypatch.setattr(windows_native.time, 'sleep', lambda _: None)
    assert windows_native.dispatch('eject', 'D:\\') == []
    assert calls == ['Eject']


def test_safe_eject_does_not_treat_access_denied_as_success_or_force_removal(monkeypatch):
    import pywintypes
    import win32api
    import win32com.client
    calls = []
    item = SimpleNamespace(InvokeVerb=lambda verb: calls.append(verb))
    shell = SimpleNamespace(Namespace=lambda namespace: SimpleNamespace(ParseName=lambda drive: item))
    monkeypatch.setattr(win32com.client, 'Dispatch', lambda name: shell)
    def denied(path):
        raise pywintypes.error(5, 'GetVolumeInformation', 'synthetic access denied')
    monkeypatch.setattr(win32api, 'GetVolumeInformation', denied)
    monkeypatch.setattr(windows_native.time, 'sleep', lambda _: None)
    with pytest.raises(OSError, match='Drive still connected'):
        windows_native.dispatch('eject', 'D:\\')
    assert calls == ['Eject']


def test_safe_eject_refuses_a_replaced_drive_at_the_same_letter(monkeypatch):
    import win32com.client

    calls = []
    item = SimpleNamespace(InvokeVerb=calls.append)
    shell = SimpleNamespace(Namespace=lambda _: SimpleNamespace(ParseName=lambda _: item))
    monkeypatch.setattr(win32com.client, 'Dispatch', lambda _: shell)
    monkeypatch.setattr(windows_native, 'drive_location', lambda _: {'kind': 'DVD', 'media_serial': 200})
    original = {'path': 'D:\\', 'kind': 'DVD', 'media_serial': 100}

    with pytest.raises(OSError, match='Drive changed. Select the drive again'):
        windows_native.dispatch('eject', original)
    assert calls == []


@pytest.mark.parametrize('kind', [2, 5])
def test_drive_list_omits_empty_removable_media(monkeypatch, kind):
    import pywintypes
    import win32api
    import win32file
    from opencommander import windows_devices
    root = Path('D:\\')
    monkeypatch.setattr(windows_native, 'drive_roots', lambda: [root])
    monkeypatch.setattr(win32file, 'GetDriveType', lambda value: kind)
    def no_media(value):
        raise pywintypes.error(21, 'GetVolumeInformation', 'no media')
    monkeypatch.setattr(win32api, 'GetVolumeInformation', no_media)
    monkeypatch.setattr(windows_devices, 'locations', lambda: [])
    assert not any(row.get('path') == str(root) for row in windows_native.locations())


def test_places_do_not_restore_safely_ejected_drive_from_logical_letters(window, monkeypatch):
    from opencommander import ui
    root = Path('D:\\')
    window.integration_locations = []
    window.local_cloud_places = []
    monkeypatch.setattr(ui, 'mounted_locations', lambda: pytest.fail('GUI must not enumerate raw drive letters'))
    window.update_places()
    assert root not in [path for _, path in window.known_locations]
    window.integration_locations = [dict(id=str(root), name='SanDisk (D:)', path=str(root), kind='USB', mounted=True)]
    window.update_places()
    assert [button.text() for button in window.place_buttons].count('SanDisk (D:)') == 1


def test_fixed_usb_place_opens_the_windows_removal_dialog(window, app, monkeypatch):
    import win32api
    from opencommander import integrations, ui
    from test_ui import wait

    system = Path(win32api.GetSystemDirectory())
    launches = []
    checks = []
    invoke = integrations.invoke

    def check(action='list', identifier='', cancel=None):
        if action == 'check-safe-removal':
            checks.append(identifier)
            return None
        return invoke(action, identifier, cancel)

    monkeypatch.setattr(integrations, 'invoke', check)

    def launch(program, args):
        launches.append((program, args))
        return True, 1

    monkeypatch.setattr(ui.QProcess, 'startDetached', launch)
    window.integration_locations = [
        dict(id='D:\\', name='Elements (D:)', path='D:\\', kind='USB', mounted=True, eject=False),
        dict(id='K:\\', name='Internal (K:)', path='K:\\', kind='Drive', mounted=True, eject=False),
    ]
    window.change_language('en')
    window.update_places()
    places = {button.text(): button for button in window.place_buttons}
    assert not hasattr(places['Internal (K:)'], 'disconnect_place')
    elements = places['Elements (D:)']
    assert elements.disconnect_title == 'Open Windows Safely Remove Hardware …'
    with monkeypatch.context() as reserved:
        card = SimpleNamespace(state='paused', reserved=[(Path('D:/fixture.txt'), None)])
        reserved.setitem(window.transfers.cards, 'paused-qa', card)
        elements.disconnect_place()
        assert not checks and not launches
        assert window.status.text() == 'An unfinished transfer uses this drive.'
    elements.disconnect_place()
    wait(app, lambda: not window.busy)
    assert len(checks) == 1 and checks[0]['reserved_drives'] == []
    assert launches == [(str(system / 'rundll32.exe'),
                         [str(system / 'shell32.dll') + ',Control_RunDLL', str(system / 'hotplug.dll')])]


def test_fixed_usb_safe_removal_precheck_refuses_another_reserved_partition(monkeypatch):
    import win32file

    monkeypatch.setattr(win32file, 'GetDriveType', lambda root: 3)
    monkeypatch.setattr(windows_native, 'storage_device_number', lambda root: (7, 2))
    selection = dict(path='D:\\', kind='USB', reserved_drives=['F:\\'])
    with pytest.raises(OSError, match='unfinished transfer uses a partition'):
        windows_native.dispatch('check-safe-removal', selection)


@pytest.mark.parametrize('kind', [2, 3])
def test_removable_place_keeps_saved_position_under_a_different_letter(window, monkeypatch, kind):
    import win32api
    import win32file
    from opencommander import windows_devices

    first = Path('E:/')
    second = Path('W:/')
    original_id = r'\\?\Volume{aaa}'
    replacement_id = r'\\?\Volume{bbb}'
    inventory = {}
    monkeypatch.setattr(windows_native, 'drive_roots', lambda: list(inventory))
    monkeypatch.setattr(win32file, 'GetDriveType', lambda root: kind)
    monkeypatch.setattr(windows_native, 'storage_bus_type', lambda root: 7)
    monkeypatch.setattr(win32file, 'GetVolumeNameForVolumeMountPoint', lambda root: inventory[Path(root)])
    monkeypatch.setattr(win32api, 'GetVolumeInformation', lambda root: ('Fixture', 1, 255, 0, 'exFAT'))
    monkeypatch.setattr(windows_devices, 'locations', lambda: [])

    def places(devices):
        inventory.clear()
        inventory.update(devices)
        window.integration_locations = [row for row in windows_native.locations() if Path(row['path']) in inventory]
        assert all(row['kind'] == 'USB' and row['eject'] == (kind == 2) for row in window.integration_locations)
        window.update_places()
        return [button.place_key for button in window.place_buttons]

    window.place_order = ['device:' + str(first), 'trash']
    stable_order = ['device:' + original_id.casefold(), 'trash']
    assert places({first: original_id})[:2] == stable_order
    assert places({})[0] == 'trash'
    assert places({first: replacement_id})[0] == 'trash'
    assert places({second: original_id, first: replacement_id})[:2] == stable_order
    assert json.loads(window.settings.value('place_order')) == stable_order


def test_media_defaults_use_bundled_codecs_and_preserve_explicit_overrides(monkeypatch):
    from opencommander.platform_support import initialize
    # The autouse fixture wraps Popen in a function to launch POSIX test scripts.
    # Test media initialization without trying to subclass that fixture function.
    monkeypatch.setattr(subprocess.Popen, '_opencommander', True, raising=False)
    names = ('QT_MEDIA_BACKEND', 'QT_FFMPEG_DECODING_HW_DEVICE_TYPES', 'QT_FFMPEG_ENCODING_HW_DEVICE_TYPES')
    for name in names:
        monkeypatch.delenv(name, raising=False)
    initialize()
    assert [os.environ[name] for name in names] == ['ffmpeg', ',', ',']
    for name, value in zip(names, ('windows', 'd3d11va', 'd3d11va')):
        monkeypatch.setenv(name, value)
    initialize()
    assert [os.environ[name] for name in names] == ['windows', 'd3d11va', 'd3d11va']


def test_unsupported_windows_smb_metadata_warns_but_real_io_errors_fail(tmp_path, monkeypatch):
    import ctypes
    import win32file
    from opencommander import windows_native

    source, destination = tmp_path / 'photo.jpg', tmp_path / 'nas'
    source.write_bytes(b'complete image fixture')
    destination.mkdir()
    monkeypatch.setattr(win32file, 'GetDriveType', lambda _: win32file.DRIVE_REMOTE)
    engine = FileEngine(tmp_path / 'state')

    def unsupported(*_):
        raise ctypes.WinError(50)

    monkeypatch.setattr(windows_native, 'set_times', unsupported)
    operation = engine.transfer([source], destination)
    assert (destination / source.name).read_bytes() == source.read_bytes()
    assert any('Some file attributes unsupported' in item for item in operation['warnings'])
    engine.undo(operation['id'])

    def io_failure(*_):
        raise ctypes.WinError(1117)

    monkeypatch.setattr(windows_native, 'set_times', io_failure)
    with pytest.raises(OSError) as caught:
        engine.transfer([source], destination)
    assert caught.value.winerror == 1117
    assert source.exists() and not (destination / source.name).exists()

    from opencommander.platform_support import native_path
    monkeypatch.setattr(win32file, 'GetDriveType', lambda _: win32file.DRIVE_FIXED)
    with pytest.raises(OSError) as local:
        engine.unsupported_provider_feature(ctypes.WinError(50), native_path(destination), 'optional')
    assert local.value.winerror == 50


@pytest.mark.parametrize('queued', [False, True])
@pytest.mark.parametrize('move', [False, True])
def test_windows_network_copy_blocks_corrupt_staging_before_replacing_destination(tmp_path, monkeypatch, queued, move):
    from opencommander.platform_support import native_path
    from opencommander.transfer_store import guards_for

    source, destination = tmp_path / 'source.bin', tmp_path / 'target'
    destination.mkdir()
    original = destination / source.name
    original.write_bytes(b'existing destination')
    payload = b'q' * (1024 * 1024)
    source.write_bytes(payload)
    monkeypatch.setattr(windows_native, 'lexical_remote_location',
                        lambda path: Path(path).is_relative_to(native_path(destination)))
    sync = os.fsync
    damaged = []

    def corrupt_staged_write(descriptor):
        if os.fstat(descriptor).st_size == len(payload):
            offset = os.lseek(descriptor, 0, os.SEEK_CUR)
            os.lseek(descriptor, 123, os.SEEK_SET)
            os.write(descriptor, b'!')
            os.lseek(descriptor, offset, os.SEEK_SET)
            damaged.append(True)
        return sync(descriptor)

    monkeypatch.setattr(os, 'fsync', corrupt_staged_write)
    engine = FileEngine(tmp_path / 'state')
    job_id = None
    if queued:
        job = engine.transfers.create([source], destination, 'replace',
                                      guards_for([source, destination]), move=move)
        job_id = job['id']
    with pytest.raises(SafetyError, match='Copy checksum mismatch'):
        engine.transfer([source], destination, move=move, conflict='replace', job_id=job_id)
    assert damaged == [True]
    assert source.read_bytes() == payload and original.read_bytes() == b'existing destination'
    assert not engine.history
    if queued:
        from opencommander.resumable_copy import discard
        assert engine.transfers.get(job_id)['status'] == 'blocked'
        discard(engine, job_id)
    assert list(destination.iterdir()) == [original]


@pytest.mark.parametrize('queued', [False, True])
@pytest.mark.parametrize('move', [False, True])
def test_windows_network_copy_rechecks_source_after_corrupt_read(tmp_path, monkeypatch, queued, move):
    from opencommander import resumable_copy
    from opencommander.platform_support import native_path
    from opencommander.transfer_store import guards_for

    source, damaged, destination = tmp_path / 'source.bin', tmp_path / 'damaged.bin', tmp_path / 'target'
    destination.mkdir()
    original = destination / source.name
    original.write_bytes(b'existing destination')
    payload = b'q' * (1024 * 1024)
    source.write_bytes(payload)
    damaged.write_bytes(payload[:123] + b'p' + payload[124:])
    source_path = native_path(source)
    target_path = native_path(destination)
    monkeypatch.setattr(windows_native, 'lexical_remote_location',
                        lambda path: Path(path) == source_path or Path(path).is_relative_to(target_path))
    opens = []

    if queued:
        open_regular = resumable_copy.open_regular

        def first_read(path, flags):
            if path == source_path and not opens:
                opens.append(path)
                return os.open(damaged, os.O_RDONLY | os.O_BINARY)
            return open_regular(path, flags)

        monkeypatch.setattr(resumable_copy, 'open_regular', first_read)
    else:
        open_path = Path.open

        def first_path_read(path, mode='r', *args, **kwargs):
            if path == source_path and mode == 'rb' and not opens:
                opens.append(path)
                return open_path(damaged, mode, *args, **kwargs)
            return open_path(path, mode, *args, **kwargs)

        monkeypatch.setattr(Path, 'open', first_path_read)

    engine = FileEngine(tmp_path / 'state')
    job_id = None
    if queued:
        job_id = engine.transfers.create([source], destination, 'replace',
                                         guards_for([source, destination]), move=move)['id']
    with pytest.raises(SafetyError, match='Source checksum mismatch on readback'):
        engine.transfer([source], destination, move=move, conflict='replace', job_id=job_id)
    assert opens == [source_path]
    assert source.read_bytes() == payload and original.read_bytes() == b'existing destination'
    assert not engine.history
    if queued:
        assert engine.transfers.get(job_id)['status'] == 'blocked'
        resumable_copy.discard(engine, job_id)
    assert list(destination.iterdir()) == [original]


def test_atomic_rename_does_not_replace_case_insensitive_destination(tmp_path):
    source, target = tmp_path / 'source', tmp_path / 'Target'
    source.write_bytes(b'new'); target.write_bytes(b'old')
    with pytest.raises(FileExistsError):
        rename_new(source, tmp_path / 'target')
    assert source.read_bytes() == b'new' and target.read_bytes() == b'old'


@pytest.mark.parametrize('method', ['new_file', 'mkdir'])
def test_create_and_undo_maximum_windows_name(tmp_path, method):
    from opencommander.platform_support import native_path

    directory = tmp_path / 'target'
    directory.mkdir()
    name = 'x' * 251 + '.txt'
    target = native_path(directory / name)
    assert len(name) == 255 and len(str(directory / name)) > 260
    engine = FileEngine(tmp_path / 'state')
    try:
        getattr(engine, method)(directory, name)
        assert target.is_dir() if method == 'mkdir' else target.is_file()
        with pytest.raises(FileExistsError):
            getattr(engine, method)(directory, name)
        with pytest.raises(OSError):
            getattr(engine, method)(directory, name + 'x')
        FileEngine(engine.state_dir).undo()
        assert not target.exists()
    finally:
        import shutil
        shutil.rmtree(native_path(directory))


@pytest.mark.parametrize('queued', [False, True])
def test_copy_and_undo_existing_maximum_windows_name(tmp_path, queued):
    import shutil
    from opencommander.operations import Cancelled
    from opencommander.platform_support import native_path
    from opencommander.transfer_store import guards_for

    origin, directory = tmp_path / 'source', tmp_path / 'target'
    origin.mkdir()
    directory.mkdir()
    source = origin / ('x' * 251 + '.txt')
    target = directory / source.name
    payload = bytes(range(256)) * 8192
    native_path(source).write_bytes(payload)
    engine = FileEngine(tmp_path / 'state')

    try:
        if queued:
            job = engine.transfers.create([source], directory, 'keep', guards_for([source, directory]))

            def pause(*_):
                engine.pause.set()
                engine.cancel.set()

            engine.progress = pause
            with pytest.raises(Cancelled):
                engine.transfer([source], directory, job_id=job['id'])
            assert engine.transfers.get(job['id'])['status'] == 'paused'
            assert not native_path(target).exists()
            engine = FileEngine(engine.state_dir)
            operation = engine.transfer([source], directory, job_id=job['id'])
            assert not engine.transfers.jobs()
        else:
            operation = engine.transfer([source], directory)
        assert native_path(target).read_bytes() == payload
        FileEngine(engine.state_dir).undo(operation['id'])
        assert not native_path(target).exists()
        assert native_path(source).read_bytes() == payload

        native_path(target).write_bytes(b'existing target')
        kept = engine.transfer([source], native_path(directory), conflict='keep')
        destination = Path(kept['records'][0]['destination'])
        assert len(destination.name) == 255 and destination.suffix == '.txt'
        assert destination.name != source.name and native_path(destination).read_bytes() == payload
        FileEngine(engine.state_dir).undo(kept['id'])
        assert not native_path(destination).exists()
        assert native_path(target).read_bytes() == b'existing target'
    finally:
        shutil.rmtree(native_path(origin))
        shutil.rmtree(native_path(directory))


@pytest.mark.parametrize('change', [
    'directory_precision', 'server_precision', 'bytes', 'endpoint', 'file_time',
    'file_second', 'directory_second', 'legacy_precision',
])
def test_ftp_undo_recognizes_server_timestamp_precision(tmp_path, monkeypatch, change):
    from opencommander import provider_mounts, windows_mounts

    mount = tmp_path / 'ftp'
    folder = mount / 'Docs'
    folder.mkdir(parents=True)
    file = folder / 'note.txt'
    file.write_bytes(b'original')
    second = 1_700_000_000_000_000_000
    file_initial = second + 800_000_000
    os.utime(file, ns=(file_initial, file_initial))
    os.utime(folder, ns=(second + 800_000_000, second + 800_000_000))
    monkeypatch.setattr(provider_mounts, '_roots', {mount})
    monkeypatch.setattr(windows_mounts, 'settle', lambda _: False)
    monkeypatch.setattr(windows_mounts, 'webdav_mount', lambda _: None)
    monkeypatch.setattr(windows_mounts, 'ftp_mount_identity', lambda _: 'original FTP endpoint')
    state = tmp_path / 'state'
    engine = FileEngine(state)
    operation = engine.begin('extract')
    engine.record(operation, folder, folder, 'copy')
    engine.finish(operation)
    record = operation['records'][0]
    assert record['snapshot_version'] == 6
    if change == 'legacy_precision':
        record['snapshot_version'] = 5
        del record['snapshot_ftp_seconds']
        engine.save()
    if change == 'bytes':
        file.write_bytes(b'modified')
    if change == 'endpoint':
        monkeypatch.setattr(windows_mounts, 'ftp_mount_identity', lambda _: 'other FTP endpoint')
    file_time = {
        'directory_precision': file_initial,
        'file_time': second + 100_000_000,
        'file_second': second + 1_000_000_000,
    }.get(change, second)
    directory_time = second + 1_000_000_000 if change == 'directory_second' else second
    os.utime(file, ns=(file_time, file_time))
    os.utime(folder, ns=(directory_time, directory_time))

    reopened = FileEngine(state)
    if change in ('directory_precision', 'server_precision'):
        reopened.undo(operation['id'])
        assert not folder.exists()
        recovered, = mount.glob('.OpenCommanderUndo-*/Docs/note.txt')
        assert recovered.read_bytes() == b'original'
    else:
        with pytest.raises(SafetyError, match='Undo stopped'):
            reopened.undo(operation['id'])
        assert file.read_bytes() == (b'modified' if change == 'bytes' else b'original')
        assert not list(mount.glob('.OpenCommanderUndo-*'))


@pytest.mark.parametrize('change', ['mount_metadata', 'file_time', 'bytes', 'endpoint', 'extra_item'])
def test_queued_ftp_archive_undo_after_win_fsp_remount(tmp_path, monkeypatch, change):
    from opencommander import provider_mounts, windows_mounts
    from opencommander.platform_support import native_path

    mount = tmp_path / 'ftp'
    folder = mount / 'Docs'
    folder.mkdir(parents=True)
    note = folder / 'note.txt'
    note.write_bytes(b'original')
    original_stat = note.stat()
    monkeypatch.setattr(provider_mounts, '_roots', {mount})
    monkeypatch.setattr(windows_mounts, 'settle', lambda _: False)
    monkeypatch.setattr(windows_mounts, 'webdav_mount', lambda _: None)
    monkeypatch.setattr(windows_mounts, 'ftp_mount_identity', lambda _: 'original FTP endpoint')
    engine = FileEngine(tmp_path / 'state')
    operation = engine.begin('extract')
    engine.record(operation, folder, folder, 'copy', ftp_reconnect=True)
    engine.finish(operation)
    assert operation['records'][0]['snapshot_version'] == 7

    if change == 'bytes':
        note.write_bytes(b'modified')
        os.utime(note, ns=(original_stat.st_atime_ns, original_stat.st_mtime_ns))
    if change == 'file_time':
        os.utime(note, ns=(original_stat.st_atime_ns, original_stat.st_mtime_ns + 2_000_000_000))
    if change == 'extra_item':
        (folder / 'new.txt').write_bytes(b'keep me')
    if change == 'endpoint':
        monkeypatch.setattr(windows_mounts, 'ftp_mount_identity', lambda _: 'other FTP endpoint')
    folder_stat = folder.stat()
    os.utime(folder, ns=(folder_stat.st_atime_ns, folder_stat.st_mtime_ns + 2_000_000_000))
    real_lstat = Path.lstat
    native_mount = native_path(mount)

    def remounted_lstat(path, *args, **kwargs):
        result = real_lstat(path, *args, **kwargs)
        if path.is_relative_to(native_mount):
            return SimpleNamespace(**{
                name: getattr(result, name) + 1 if name == 'st_dev' else getattr(result, name)
                for name in dir(result) if name.startswith('st_')
            })
        return result

    monkeypatch.setattr(Path, 'lstat', remounted_lstat)
    reopened = FileEngine(engine.state_dir)
    if change == 'mount_metadata':
        reopened.undo(operation['id'])
        assert not folder.exists()
        recovered, = mount.glob('.OpenCommanderUndo-*/Docs/note.txt')
        assert recovered.read_bytes() == b'original'
    else:
        with pytest.raises(SafetyError, match='Undo stopped'):
            reopened.undo(operation['id'])
        assert note.read_bytes() == (b'modified' if change == 'bytes' else b'original')
        if change == 'extra_item':
            assert (folder / 'new.txt').read_bytes() == b'keep me'
        assert not list(mount.glob('.OpenCommanderUndo-*'))


def test_ftp_archive_transfer_keeps_one_history_entry_after_resume(tmp_path, monkeypatch):
    from opencommander import windows_mounts

    destination = tmp_path / 'target'
    destination.mkdir()
    archive = tmp_path / 'input.zip'
    with zipfile.ZipFile(archive, 'w') as package:
        package.writestr('A/folder member.txt', b'first')
        package.writestr('B.txt', b'second')
    state = tmp_path / 'state'
    engine = FileEngine(state)
    monkeypatch.setattr(windows_mounts, 'ftp_mount_identity', lambda _: 'ftp fixture')
    job = engine.queue_ftp_archive(archive, destination, None, '', 'keep', lambda: None, 'ftp fixture', [])
    stage = Path(job['archive']['stage'])
    publish = engine.publish

    def interrupt_second(payload, target, replace=False):
        if target.name == 'B.txt':
            raise OSError('FTP fixture lost connection')
        return publish(payload, target, replace)

    monkeypatch.setattr(engine, 'publish', interrupt_second)
    with pytest.raises(OSError, match='lost connection'):
        engine.transfer([], destination, job_id=job['id'])
    original = engine.history[0]['id']
    assert not (destination / 'B.txt').exists()
    assert (destination / 'A/folder member.txt').read_bytes() == b'first'
    assert engine.transfers.get(job['id'])['status'] == 'blocked'
    assert stage.is_dir()

    fresh = FileEngine(state)
    fresh.transfer([], destination, job_id=job['id'])
    assert (destination / 'B.txt').read_bytes() == b'second'
    assert not stage.exists() and not fresh.transfers.jobs()
    assert [item['id'] for item in fresh.history] == [original]
    assert fresh.history[0]['label'] == 'extract'
    assert fresh.history[0]['inputs'] == [str(archive)]
    fresh.undo(original)
    assert not (destination / 'A').exists() and not (destination / 'B.txt').exists()


def test_ftp_archive_queue_reuses_only_the_same_cloud_source_version(tmp_path):
    destination = tmp_path / 'target'
    destination.mkdir()
    archive = tmp_path / 'input.zip'
    engine = FileEngine(tmp_path / 'state')

    def queue(version, content):
        with zipfile.ZipFile(archive, 'w') as package:
            package.writestr('entry.txt', content)
        return engine.queue_ftp_archive(archive, destination, None, '', 'keep', lambda: None,
                                        'ftp fixture', [], source_version=version)

    first = queue('first cloud version', b'old data')
    assert queue('first cloud version', b'old data')['id'] == first['id']
    second = queue('new cloud version', b'new data')
    assert second['id'] != first['id']
    assert queue('new cloud version', b'new data')['id'] == second['id']
    assert (Path(first['archive']['stage']) / 'entry.txt').read_bytes() == b'old data'
    assert (Path(second['archive']['stage']) / 'entry.txt').read_bytes() == b'new data'


def test_cancel_queued_ftp_archive_removes_only_its_local_staging(tmp_path, monkeypatch):
    from opencommander import windows_mounts
    from opencommander.resumable_copy import discard

    destination = tmp_path / 'target'
    destination.mkdir()
    control = destination / 'control.txt'
    control.write_bytes(b'existing file')
    archive = tmp_path / 'input.zip'
    with zipfile.ZipFile(archive, 'w') as package:
        package.writestr('entry.txt', b'archive data')
    engine = FileEngine(tmp_path / 'state')
    monkeypatch.setattr(windows_mounts, 'ftp_mount_identity', lambda _: 'ftp fixture')
    job = engine.queue_ftp_archive(archive, destination, None, '', 'keep', lambda: None, 'ftp fixture', [])
    stage = Path(job['archive']['stage'])
    assert (stage / 'entry.txt').read_bytes() == b'archive data'
    discard(engine, job['id'])
    assert not stage.exists() and not engine.transfers.jobs()
    assert control.read_bytes() == b'existing file' and archive.is_file()


def test_smb_batch_rename_refreshes_cached_directory_timestamp(tmp_path, monkeypatch):
    from opencommander import commander_tools as tools, windows_native

    folder = tmp_path / 'Folder'
    folder.mkdir()
    (folder / 'example.txt').write_bytes(b'fixture')
    real_identity = tools.identity
    requested = 0

    def cached_identity(path):
        nonlocal requested
        actual = real_identity(path)
        requested += 1
        if requested % 2 == 1:
            return (*actual[:4], actual[4] - 15_000_000, actual[5])
        return actual

    monkeypatch.setattr(windows_native, 'lexical_remote_location', lambda path: True)
    monkeypatch.setattr(tools, 'identity', cached_identity)
    plan = tools.rename_plan([folder], pattern='Renamed')
    tools.rename_batch(FileEngine(tmp_path / 'state'), plan)
    renamed = tmp_path / 'Renamed'
    assert not folder.exists()
    assert (renamed / 'example.txt').read_bytes() == b'fixture'

    stale = tools.rename_plan([renamed], pattern='Other')
    modified = renamed.stat().st_mtime_ns + 1_000_000_000
    os.utime(renamed, ns=(modified, modified))
    with pytest.raises(SafetyError, match='Preview is stale'):
        tools.rename_batch(FileEngine(tmp_path / 'state'), stale)
    assert (renamed / 'example.txt').read_bytes() == b'fixture'
    assert not (tmp_path / 'Other').exists()


def test_case_only_rename_undo_after_restart(tmp_path):
    original = tmp_path / 'Prüfung-Äz.txt'
    renamed = tmp_path / 'prüfung-äz.txt'
    neighbor = tmp_path / 'Neighbor.txt'
    original.write_bytes(b'own file')
    neighbor.write_bytes(b'independent')
    identity = original.stat()
    state = tmp_path / 'state'

    FileEngine(state).rename(original, renamed.name)
    assert renamed.name in {path.name for path in tmp_path.iterdir()}
    assert original.name not in {path.name for path in tmp_path.iterdir()}
    assert os.path.samestat(renamed.stat(), identity)

    FileEngine(state).undo()
    assert original.name in {path.name for path in tmp_path.iterdir()}
    assert renamed.name not in {path.name for path in tmp_path.iterdir()}
    assert os.path.samestat(original.stat(), identity)
    assert original.read_bytes() == b'own file'
    assert neighbor.read_bytes() == b'independent'


def test_rename_and_undo_maximum_windows_name(tmp_path):
    from opencommander.platform_support import native_path

    short = tmp_path / 'original.txt'
    long = tmp_path / ('x' * 251 + '.txt')
    payload = b'original file'
    short.write_bytes(payload)
    engine = FileEngine(tmp_path / 'state')
    try:
        engine.rename(short, long.name)
        assert not short.exists() and native_path(long).read_bytes() == payload
        FileEngine(engine.state_dir).undo()
        assert short.read_bytes() == payload and not native_path(long).exists()

        engine = FileEngine(engine.state_dir)
        engine.rename(short, long.name)
        engine.rename(long, short.name)
        FileEngine(engine.state_dir).undo()
        assert not short.exists() and native_path(long).read_bytes() == payload
    finally:
        native_path(long).unlink(missing_ok=True)


def test_history_and_queue_in_windows_profile_beyond_max_path(tmp_path):
    import shutil
    from opencommander.platform_support import native_path

    state_dir = tmp_path / ('profile-' + 'a' * 128) / ('state-' + 'b' * 128)
    assert len(str(state_dir)) > 260
    source = tmp_path / 'source.bin'
    source.write_bytes(b'persistent history and queue')
    target = tmp_path / 'target'
    target.mkdir()

    try:
        engine = FileEngine(state_dir)
        job = engine.transfers.create([source], target, 'keep')
        restarted = FileEngine(state_dir)
        assert restarted.transfers.get(job['id']) == job
        operation = restarted.transfer([source], target, job_id=job['id'])
        assert (target / source.name).read_bytes() == source.read_bytes()

        restored = FileEngine(state_dir)
        assert not restored.transfers.jobs()
        restored.undo(operation['id'])
        assert not (target / source.name).exists()
        assert source.read_bytes() == b'persistent history and queue'
    finally:
        state_path = native_path(state_dir)
        if state_path.is_dir():
            shutil.rmtree(state_path)


def test_undo_retains_copy_when_recovery_path_exceeds_max_path(tmp_path):
    from opencommander.platform_support import native_path
    name = 'file.bin'
    # A longer recovery path must cross MAX_PATH even when the test root varies.
    prefix = str(tmp_path / 'deep-' / name)
    destination = tmp_path / ('deep-' + 'x' * max(0, 250 - len(prefix)))
    native_path(destination).mkdir()
    source = tmp_path / name
    native_path(source).write_bytes(b'long path recovery')
    engine = FileEngine(tmp_path / 'state')
    copied = engine.transfer([source], destination)
    restarted = FileEngine(engine.state_dir)
    restarted.undo(copied['id'])
    assert not native_path(destination / name).exists()
    recovered = list(native_path(destination).glob('.OpenCommanderUndo-*/*'))
    assert len(recovered) == 1
    assert len(str(recovered[0]).removeprefix('\\\\?\\')) > 260
    assert recovered[0].read_bytes() == native_path(source).read_bytes()
    occupied = recovered[0].with_name('occupied.bin')
    occupied.write_bytes(b'keep')
    with pytest.raises(FileExistsError):
        rename_new(recovered[0], occupied)
    assert recovered[0].read_bytes() == b'long path recovery'
    assert occupied.read_bytes() == b'keep'


@pytest.mark.parametrize('name', ['C:/escape', 'file:stream', 'NUL', 'con.txt', 'COM1', 'dir./a', 'dir /a', r'a\b', '../escape'])
def test_archive_rejects_windows_aliases_and_escape_names(name):
    member = zipfile.ZipInfo('safe')
    member.filename = name  # Bypass Windows ZipInfo's separator normalization.
    with pytest.raises(SafetyError):
        checked_members(SimpleNamespace(infolist=lambda: [member]))


def test_archive_rejects_case_collisions():
    with pytest.raises(SafetyError):
        checked_members(SimpleNamespace(infolist=lambda: [zipfile.ZipInfo('A'), zipfile.ZipInfo('a')]))


@pytest.mark.parametrize('name', ['NUL', 'a:b', r'..\escape', 'name.', 'name ', 'C:\\escape'])
def test_mutation_names_cannot_escape_or_create_streams(tmp_path, name):
    engine = FileEngine(tmp_path / 'state')
    source = tmp_path / 'original'; source.write_bytes(b'original')
    with pytest.raises(SafetyError): engine.rename(source, name)
    with pytest.raises(SafetyError): engine.mkdir(tmp_path, name)
    assert source.read_bytes() == b'original'


def test_native_handles_preserve_binary_data_and_reject_directory(tmp_path):
    path = tmp_path / 'binary'; data = bytes(range(256)) * 50
    path.write_bytes(data)
    with os.fdopen(windows_native.open_regular(path, os.O_RDONLY), 'rb') as stream:
        assert stream.read() == data
    with pytest.raises((OSError, SafetyError)):
        windows_native.open_regular(tmp_path, os.O_RDONLY)
    with os.fdopen(windows_native.open_regular(path, os.O_WRONLY | os.O_APPEND), 'wb') as stream:
        stream.write(b'\r\n\x1a')
    assert path.read_bytes() == data + b'\r\n\x1a'


def test_bridge_scans_unicode_and_properties_without_gui(tmp_path):
    path = tmp_path / 'Grüße 日本語.txt'; path.write_bytes(b'content')
    rows = windows_native.invoke('scan', str(tmp_path))
    assert rows[0]['name'] == path.name
    props = windows_native.invoke('properties', str(path))
    assert props['size'] == 7 and props['created'] > 0
    result = windows_native.invoke('directory-size', str(tmp_path))
    assert result['complete'] and result['bytes'] == 7


def test_properties_separate_volume_write_protection_from_file_access(tmp_path, monkeypatch):
    import win32con
    import win32file

    path = tmp_path / 'protected.txt'
    path.write_bytes(b'fixture contents')
    expected = dict(filesystem='NTFS', readonly=False, read=True, write=True)
    assert windows_native.local_property_access(path, path.stat()) == expected

    original = win32file.GetFileAttributes(str(path))
    win32file.SetFileAttributes(str(path), original | win32con.FILE_ATTRIBUTE_READONLY)
    try:
        assert windows_native.local_property_access(path, path.stat()) == dict(expected, write=False)
    finally:
        win32file.SetFileAttributes(str(path), original)

    monkeypatch.setattr(windows_native, '_file_volume_information',
                        lambda handle: (win32con.FILE_READ_ONLY_VOLUME, 'NTFS'))
    assert windows_native.local_property_access(path, path.stat()) == dict(expected, readonly=True, write=False)
    assert path.read_bytes() == b'fixture contents'

    monkeypatch.setattr(windows_native, '_file_volume_information', lambda handle: (0, 'FUSE-rclone'))
    remote = windows_native.properties(path)
    assert remote['filesystem'] == 'FUSE-rclone' and remote['size'] == path.stat().st_size
    assert not {'readonly', 'read', 'write', 'filesystem_size', 'filesystem_free', 'owner'} & remote.keys()


@pytest.mark.parametrize('replace_during_scan', [False, True])
def test_directory_size_rejects_replaced_folder(tmp_path, monkeypatch, replace_during_scan):
    selected, other, moved = (tmp_path / name for name in ('selected', 'other', 'original'))
    selected.mkdir()
    other.mkdir()
    (selected / 'first.txt').write_bytes(b'original')
    (other / 'second.txt').write_bytes(b'replacement')
    identity = windows_native.properties(selected)['folder_identity']

    def replace():
        selected.rename(moved)
        other.rename(selected)

    if replace_during_scan:
        scan = os.scandir
        def scan_replaced(path):
            replace()
            return scan(path)
        with monkeypatch.context() as patch:
            patch.setattr(windows_native.os, 'scandir', scan_replaced)
            with pytest.raises(RuntimeError, match='folder was replaced'):
                windows_native.directory_size(selected, identity)
    else:
        replace()
        with pytest.raises(RuntimeError, match='folder was replaced'):
            windows_native.directory_size(selected, identity)

    assert (moved / 'first.txt').read_bytes() == b'original'
    assert (selected / 'second.txt').read_bytes() == b'replacement'
    assert windows_native.directory_size(selected)['bytes'] == len(b'replacement')


def test_rclone_folder_size_ignores_unstable_directory_ids_but_checks_the_volume(tmp_path, monkeypatch):
    import stat
    import win32api
    import win32file

    folder = tmp_path / 'fixture'
    folder.mkdir()
    (folder / 'payload').write_bytes(b'data')
    monkeypatch.setattr(win32file, 'GetVolumePathName', lambda path: folder.anchor)
    monkeypatch.setattr(win32api, 'GetVolumeInformation', lambda root: ('Fixture', 41, 255, 0, 'FUSE-rclone'))
    actual_stat = Path.lstat
    revision = 0

    def provider_stat(path, *args, **kwargs):
        nonlocal revision
        if path != folder:
            return actual_stat(path, *args, **kwargs)
        revision += 1
        return SimpleNamespace(st_mode=stat.S_IFDIR, st_dev=41, st_ino=100 + revision,
                               st_birthtime_ns=200, st_file_attributes=0)

    monkeypatch.setattr(Path, 'lstat', provider_stat)
    result = windows_native.directory_size(folder, [41, 200], report_identity=True)
    assert result['bytes'] == 4 and result['folder_identity'] == [41, 200] and revision >= 2
    assert result['folder_identity_limited'] is True
    for changed_identity in ([99, 200], [41, 201]):
        with pytest.raises(RuntimeError, match='folder was replaced'):
            windows_native.directory_size(folder, changed_identity)


def test_directory_size_marks_results_without_a_folder_id(tmp_path, monkeypatch):
    (tmp_path / 'payload').write_bytes(b'data')
    monkeypatch.setattr(windows_native, 'folder_identity', lambda path, info: None)

    result = windows_native.directory_size(tmp_path, report_identity=True)

    assert result['bytes'] == 4 and result['complete']
    assert result['folder_identity_limited'] is True
    assert 'folder_identity' not in result


def test_directory_size_preserves_denied_path_error(tmp_path, monkeypatch):
    original_lstat = Path.lstat

    def lstat(path, *args, **kwargs):
        if path == tmp_path:
            raise PermissionError('fixture access denied')
        return original_lstat(path, *args, **kwargs)

    monkeypatch.setattr(Path, 'lstat', lstat)

    with pytest.raises(PermissionError, match='fixture access denied'):
        windows_native.directory_size(tmp_path)


@pytest.mark.parametrize('replacement_is_directory', [False, True])
def test_directory_size_rechecks_path_without_an_initial_folder_id(tmp_path, monkeypatch, replacement_is_directory):
    folder = tmp_path / 'selected'
    folder.mkdir()
    (folder / 'payload').write_bytes(b'original')
    original_identity = windows_native.folder_identity
    original_scan = os.scandir
    swapped = False

    def identity(path, info):
        return original_identity(path, info) if swapped else None

    def scan(path):
        nonlocal swapped
        if path == folder and not swapped:
            folder.rename(tmp_path / 'original')
            if replacement_is_directory:
                folder.mkdir()
            else:
                folder.write_bytes(b'replacement file')
            swapped = True
        return original_scan(path)

    monkeypatch.setattr(windows_native, 'folder_identity', identity)
    monkeypatch.setattr(windows_native.os, 'scandir', scan)

    with pytest.raises(RuntimeError, match='folder was replaced'):
        windows_native.directory_size(folder, report_identity=True, language='en')
    assert (tmp_path / 'original' / 'payload').read_bytes() == b'original'


@pytest.mark.parametrize("exists, winerror", [(True, 2), (False, 2), (True, 3), (False, 3)])
def test_bridge_scan_distinguishes_empty_and_missing_windows_directories(tmp_path, monkeypatch, exists, winerror):
    directory = tmp_path / "provider-directory"
    if exists:
        directory.mkdir()

    def scandir(_path):
        raise OSError(0, "provider listing found no matches", str(directory), winerror)

    monkeypatch.setattr(os, "scandir", scandir)
    if exists and winerror == 2:
        assert windows_native.dispatch("scan", str(directory)) == []
    else:
        with pytest.raises(FileNotFoundError) as error:
            windows_native.dispatch("scan", str(directory))
        assert error.value.winerror == winerror


def test_bridge_preserves_winerror_for_a_failed_scan(tmp_path, monkeypatch):
    import sys
    from opencommander import platform_support

    bridge = tmp_path / 'scan-error.py'
    bridge.write_text(
        "from opencommander import windows_bridge, windows_native\n"
        "def fail(action, identifier):\n"
        "    assert action == 'scan'\n"
        "    raise OSError(0, 'fixture drive read failed', identifier, 1117)\n"
        "windows_native.dispatch = fail\n"
        "raise SystemExit(windows_bridge.main())\n",
        encoding='utf-8',
    )
    source = str(Path(windows_native.__file__).resolve().parents[1])
    monkeypatch.setenv('PYTHONPATH', os.pathsep.join((source, os.environ.get('PYTHONPATH', ''))))
    monkeypatch.setattr(platform_support, 'helper_command', lambda name: [sys.executable, str(bridge)])

    with pytest.raises(RuntimeError, match='fixture drive read failed') as error:
        windows_native.invoke('scan', str(tmp_path))
    assert error.value.winerror == 1117


def test_bridge_cancellation_does_not_wait_for_scan(tmp_path):
    cancel = threading.Event(); cancel.set()
    with pytest.raises(RuntimeError, match='Cancelled'):
        windows_native.invoke('scan', str(tmp_path), cancel)


@pytest.mark.parametrize(('action', 'running'), [('directory-size', True), ('list', True), ('list', False)])
def test_bridge_timeout_does_not_wait_for_inherited_pipes(monkeypatch, action, running):
    import subprocess

    closing = threading.Event()
    release = threading.Event()
    closed = threading.Event()
    times = iter((0, 16))

    class PendingBridge:
        killed = False

        def __enter__(self):
            return self

        def __exit__(self, *_):
            closing.set()
            release.wait(5)
            closed.set()

        def poll(self):
            return None if running else 0

        def kill(self):
            self.killed = True

    worker = PendingBridge()
    monkeypatch.setattr(windows_native.subprocess, 'Popen', lambda *args, **kwargs: worker)
    monkeypatch.setattr(windows_native, 'time', SimpleNamespace(monotonic=lambda: next(times)))
    try:
        with pytest.raises(subprocess.TimeoutExpired):
            windows_native.invoke(action, 'fixture')
        assert worker.killed is running
        assert closing.wait(1) and not closed.is_set()
    finally:
        release.set()
    assert closed.wait(1)


def test_windows_hidden_attribute(tmp_path):
    import win32api, win32con
    from opencommander.filesystem import listing
    path = tmp_path / 'hidden.txt'; path.write_bytes(b'hidden')
    win32api.SetFileAttributes(str(path), win32con.FILE_ATTRIBUTE_HIDDEN)
    assert listing(tmp_path) == []
    assert listing(tmp_path, hidden=True)[0].name == path.name


def test_exfat_undo_requires_same_volume_and_unchanged_content(tmp_path, monkeypatch):
    path = tmp_path / 'original.txt'
    path.write_bytes(b'original')
    identity = dict(root=path.anchor, filesystem='exFAT', device='fixture')
    monkeypatch.setattr(windows_native, 'mount_identity', lambda path: identity.copy())
    engine = FileEngine(tmp_path / 'state')
    engine.rename(path, 'renamed.txt')
    operation = engine.history[-1]
    renamed = path.with_name('renamed.txt')
    assert operation['records'][0]['snapshot_version'] == 3

    identity['device'] = 'different fixture'
    with pytest.raises(SafetyError, match='original exFAT volume'):
        engine.undo(operation['id'])
    assert renamed.read_bytes() == b'original'
    identity['device'] = 'fixture'
    original_times = renamed.stat()
    renamed.write_bytes(b'modified')
    os.utime(renamed, ns=(original_times.st_atime_ns, original_times.st_mtime_ns))
    with pytest.raises(SafetyError, match='file changed'):
        engine.undo(operation['id'])
    renamed.write_bytes(b'original')
    os.utime(renamed, ns=(original_times.st_atime_ns, original_times.st_mtime_ns))
    engine.undo(operation['id'])
    assert path.read_bytes() == b'original'


@pytest.mark.parametrize('when', ['before_undo', 'after_first_undo_read'])
def test_replacement_undo_rejects_changed_ntfs_backup(tmp_path, monkeypatch, when):
    from opencommander import operations

    source_dir, target_dir, state = (tmp_path / name for name in ('source', 'target', 'state'))
    source_dir.mkdir()
    target_dir.mkdir()
    source, target = source_dir / 'file.txt', target_dir / 'file.txt'
    source.write_bytes(b'new content')
    target.write_bytes(b'old content')
    old_id = target.stat().st_ino
    engine = FileEngine(state)
    engine.transfer([source], target_dir, conflict='replace')
    operation = engine.history[-1]
    record = operation['records'][0]
    backup = Path(record['backup'])
    control = target_dir / 'control.txt'
    control.write_bytes(b'untouched')
    original_times = backup.stat()

    def change_backup():
        backup.write_bytes(b'bad content')
        os.utime(backup, ns=(original_times.st_atime_ns, original_times.st_mtime_ns))

    with monkeypatch.context() as patch:
        if when == 'before_undo':
            change_backup()
        else:
            original_read = operations.undo_backup_proof

            def replace_after_read(path, check=None):
                digest = original_read(path, check)
                if path == backup:
                    change_backup()
                return digest

            patch.setattr(operations, 'undo_backup_proof', replace_after_read)
        with pytest.raises(SafetyError, match='backup changed'):
            engine.undo(operation['id'])
    assert target.read_bytes() == source.read_bytes() == b'new content'
    assert control.read_bytes() == b'untouched' and backup.read_bytes() == b'bad content'
    assert not record['reverted']
    reloaded = FileEngine(state)
    assert reloaded.history[0]['undo_error']['code'] == 'backup_changed'
    backup.write_bytes(b'old content')
    os.utime(backup, ns=(original_times.st_atime_ns, original_times.st_mtime_ns))
    reloaded.undo(operation['id'])
    assert target.read_bytes() == b'old content' and target.stat().st_ino == old_id
    assert source.read_bytes() == b'new content' and control.read_bytes() == b'untouched'
    assert not reloaded.history


@pytest.mark.parametrize('replace', [False, True])
def test_windows_move_first_undo_requires_original_source_directory(tmp_path, replace):
    source_dir, target_dir, state = (tmp_path / name for name in ('source', 'target', 'state'))
    source_dir.mkdir()
    target_dir.mkdir()
    src, dst = source_dir / 'file.txt', target_dir / 'file.txt'
    src.write_bytes(b'moved')
    if replace:
        dst.write_bytes(b'previous')
    engine = FileEngine(state)
    engine.transfer([src], target_dir, move=True, conflict='replace' if replace else 'keep')
    operation = engine.history[0]
    assert operation['records'][0]['move_source_directory']
    held = tmp_path / 'original directory'
    source_dir.rename(held)
    for substitute in (False, True):
        if substitute:
            source_dir.mkdir()
            control = source_dir / 'untouched.txt'
            control.write_bytes(b'control')
        reopened = FileEngine(state)
        with pytest.raises(SafetyError, match='original source location'):
            reopened.undo(operation['id'])
        assert reopened.history[0]['id'] == operation['id']
        assert not src.exists() and dst.read_bytes() == b'moved'
        if substitute:
            assert list(source_dir.iterdir()) == [control] and control.read_bytes() == b'control'
            control.unlink()
            source_dir.rmdir()
        else:
            assert not source_dir.exists()
    held.rename(source_dir)
    reopened = FileEngine(state)
    reopened.undo(operation['id'])
    assert src.read_bytes() == b'moved'
    if replace:
        assert dst.read_bytes() == b'previous'
    else:
        assert not dst.exists()
    assert not reopened.history


@pytest.mark.parametrize('side', ['source', 'target'])
def test_generic_move_undo_requires_original_directory_after_checkpoint(tmp_path, monkeypatch, side):
    from opencommander import operations
    from opencommander.history_ui import describe_undo_conflict
    from opencommander.operations import Cancelled

    state, source_dir, target_dir = (tmp_path / name for name in ('state', 'source', 'target'))
    for directory in (state, source_dir, target_dir):
        directory.mkdir()
    source, target = source_dir / 'file.txt', target_dir / 'file.txt'
    source.write_bytes(b'moved')
    target.write_bytes(b'previous')
    monkeypatch.setattr(FileEngine, '_same_ntfs_replacement', lambda *_: False)
    engine = FileEngine(state)
    engine.transfer([source], target_dir, move=True, conflict='replace')
    operation = engine.history[0]
    backup = Path(operation['records'][0]['backup'])
    rename = operations.rename_new

    def stop_before_backup(old, new):
        if old == backup and new == target:
            raise Cancelled()
        return rename(old, new)

    with monkeypatch.context() as checkpoint:
        checkpoint.setattr(operations, 'rename_new', stop_before_backup)
        with pytest.raises(Cancelled):
            engine.undo(operation['id'])
    assert source.read_bytes() == b'moved' and not target.exists()
    assert backup.read_bytes() == b'previous'
    waiting = FileEngine(state)
    record = waiting.history[0]['records'][0]
    assert record['reverted'] and all(record['undo_move_locations'])

    original = source_dir if side == 'source' else target_dir
    held = tmp_path / 'held'
    original.rename(held)
    for replacement in (False, True):
        if replacement:
            original.mkdir()
            control = original / 'untouched.txt'
            control.write_bytes(b'control')
        reopened = FileEngine(state)
        with pytest.raises(SafetyError, match=f'original {side if side == "source" else "destination"} location'):
            reopened.undo(operation['id'])
        assert reopened.history[0]['id'] == operation['id']
        outcome = FileEngine(state).history[0]['undo_error']
        assert ('Quelle' if side == 'source' else 'Ziel') in describe_undo_conflict(outcome)
        assert ('source' if side == 'source' else 'destination') in describe_undo_conflict(outcome, german=False)
        if replacement:
            assert list(original.iterdir()) == [control] and control.read_bytes() == b'control'
            control.unlink()
            original.rmdir()
        else:
            assert not original.exists()
    held.rename(original)
    reopened = FileEngine(state)
    reopened.undo(operation['id'])
    assert source.read_bytes() == b'moved' and target.read_bytes() == b'previous'
    assert not reopened.history


@pytest.mark.parametrize('additional_entry', [False, True])
def test_ntfs_replacement_undo_removes_only_empty_transfer_stage(tmp_path, additional_entry):
    source_dir, target_dir, state = (tmp_path / name for name in ('source', 'target', 'state'))
    source_dir.mkdir()
    target_dir.mkdir()
    source, target = source_dir / 'file.txt', target_dir / 'file.txt'
    source.write_bytes(b'new bytes')
    target.write_bytes(b'old bytes')
    original_id = target.stat().st_ino
    engine = FileEngine(state)
    engine.transfer([source], target_dir, conflict='replace')
    operation = engine.history[0]
    backup = Path(operation['records'][0]['backup'])
    stage = backup.parent
    control = stage / 'control.txt'
    if additional_entry:
        control.write_bytes(b'independent entry')

    reopened = FileEngine(state)
    reopened.undo(operation['id'])

    assert target.read_bytes() == b'old bytes' and target.stat().st_ino == original_id
    assert not backup.exists() and not reopened.history
    if additional_entry:
        assert list(stage.iterdir()) == [control]
        assert control.read_bytes() == b'independent entry'
    else:
        assert not stage.exists()


def test_replacement_undo_resume_preserves_a_byte_identical_foreign_target(tmp_path):
    source_dir, target_dir, state = (tmp_path / name for name in ('source','target','state'))
    source_dir.mkdir()
    target_dir.mkdir()
    source, target = source_dir / 'file.txt', target_dir / 'file.txt'
    source.write_bytes(b'new bytes')
    target.write_bytes(b'old bytes')
    original = target.stat().st_ino
    engine = FileEngine(state)
    engine.transfer([source], target_dir, conflict='replace')
    operation = engine.history[0]
    record = operation['records'][0]
    engine._undo_ntfs_replacement(record, target, Path(record['backup']))
    # Simulate a process stopped before removing the record from its history.
    parked = target_dir / 'retained original.txt'
    target.rename(parked)
    target.write_bytes(b'old bytes')
    foreign = target.stat().st_ino
    assert foreign != original
    started_again = FileEngine(state)
    with pytest.raises(SafetyError, match='destination path is occupied'):
        started_again.undo(operation['id'])
    assert target.stat().st_ino == foreign
    assert started_again.history[0]['undo_error']['code'] == 'target_occupied'
    target.rename(target_dir / 'independent file.txt')
    parked.rename(target)
    started_again.undo(operation['id'])
    assert target.stat().st_ino == original
    assert (target_dir / 'independent file.txt').stat().st_ino == foreign
    assert source.read_bytes() == b'new bytes' and not started_again.history


def _replacement_tree_fixture(tmp_path):
    source, target = (tmp_path / side / 'folder' for side in ('left', 'right'))
    for folder, value in ((source, b'new'), (target,b'old')):
        folder.mkdir(parents=True)
        (folder / 'entry').write_bytes(value)
    engine = FileEngine(tmp_path / 'state')
    engine.transfer([source], target.parent, conflict='replace')
    return source, target, engine, engine.history[0]


def test_replacement_tree_undo_cancel_discards_only_the_incomplete_copy(tmp_path, monkeypatch):
    from opencommander.operations import Cancelled

    source, target, engine, operation = _replacement_tree_fixture(tmp_path)
    backup = Path(operation['records'][0]['backup'])
    copy_file = engine.copy_file

    def cancel_after_child(source, destination, **kwargs):
        copy_file(source, destination, **kwargs)
        if source.name == 'entry':
            engine.cancel.set()

    with monkeypatch.context() as patch:
        patch.setattr(engine, 'copy_file', cancel_after_child)
        with pytest.raises(Cancelled):
            engine.undo(operation['id'])
    saved = FileEngine(engine.state_dir)
    assert saved.history[0]['undo_error']['code'] == 'cancelled'
    assert not list(target.parent.glob('.OpenCommanderUndo-*'))
    assert (target / 'entry').read_bytes() == b'new' and (backup / 'entry').read_bytes() == b'old'
    saved.undo(operation['id'])
    assert (target / 'entry').read_bytes() == b'old' and (source / 'entry').read_bytes() == b'new'
    assert not saved.history


@pytest.mark.parametrize('boundary', ['displacement', 'publication'])
def test_replacement_tree_undo_resume_identifies_original_published_tree(tmp_path, monkeypatch, boundary):
    from opencommander import operations
    import shutil

    source, target, engine, operation = _replacement_tree_fixture(tmp_path)
    rename = operations.rename_new

    def interrupted_rename(before, after):
        rename(before, after)
        if boundary == 'displacement' and before == target:
            raise SystemExit(71)
        if boundary == 'publication' and after == target:
            raise SystemExit(72)

    with monkeypatch.context() as patch:
        patch.setattr(operations, 'rename_new', interrupted_rename)
        with pytest.raises(SystemExit):
            engine.undo(operation['id'])
    original = target.with_name('original')
    if boundary == 'publication':
        target.rename(original)
        shutil.copytree(original,target)
    else:
        target.mkdir()
        (target/'entry').write_bytes(b'old')
    foreign_id = target.stat().st_ino
    started_again = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError, match='destination path is occupied'):
        started_again.undo(operation['id'])
    target.rename(target.with_name('independent'))
    if original.exists():
        original.rename(target)
    started_again.undo(operation['id'])
    assert (target/'entry').read_bytes()==b'old'
    assert target.with_name('independent').stat().st_ino == foreign_id
    assert (source/'entry').read_bytes()==b'new' and not started_again.history


@pytest.mark.parametrize('queued', [False, True])
def test_copy_preserves_native_attributes_and_times(tmp_path, queued):
    import win32api
    import win32con
    from opencommander.filesystem import listing

    source, destination = tmp_path / 'source', tmp_path / 'destination'
    source.mkdir()
    destination.mkdir()
    hidden_file = source / 'private.txt'
    hidden_directory = source / 'private-folder'
    visible_file = source / 'visible.txt'
    hidden_file.write_bytes(b'hidden file')
    hidden_directory.mkdir()
    (hidden_directory / 'child.txt').write_bytes(b'visible child')
    visible_file.write_bytes(b'visible file')
    for path in (hidden_file, hidden_directory):
        attributes = win32api.GetFileAttributes(str(path))
        attributes &= ~win32con.FILE_ATTRIBUTE_NORMAL
        win32api.SetFileAttributes(str(path), attributes | win32con.FILE_ATTRIBUTE_HIDDEN)
    win32api.SetFileAttributes(str(hidden_file),
                              win32con.FILE_ATTRIBUTE_HIDDEN | win32con.FILE_ATTRIBUTE_READONLY)
    modified = 1_700_000_000_123_456_700
    os.utime(hidden_directory, ns=(modified, modified))
    os.utime(visible_file, ns=(modified, modified))

    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], destination, 'keep') if queued else None
    operation = engine.transfer([source], destination, job_id=job['id'] if job else None)
    copied = destination / source.name
    assert not operation.get('warnings')
    assert [entry.name for entry in listing(copied)] == [visible_file.name]
    assert (copied / hidden_file.name).read_bytes() == hidden_file.read_bytes()
    assert (copied / hidden_directory.name / 'child.txt').read_bytes() == b'visible child'
    assert (copied / visible_file.name).read_bytes() == visible_file.read_bytes()
    assert (copied / visible_file.name).stat().st_mtime_ns == modified
    assert (copied / hidden_directory.name).stat().st_mtime_ns == modified
    assert win32api.GetFileAttributes(str(copied / hidden_file.name)) & win32con.FILE_ATTRIBUTE_READONLY
    engine.undo(operation['id'])
    assert not copied.exists()
    assert hidden_file.exists() and hidden_directory.exists()


def test_credentials_use_windows_vault_without_plaintext_file(tmp_path):
    import secrets
    secret = secrets.token_urlsafe(24) + 'ü'
    try:
        windows_native.keyring(tmp_path, 'test-only', 'store', secret)
        assert windows_native.keyring(tmp_path, 'test-only', 'lookup') == secret
        assert not list(tmp_path.iterdir())
    finally:
        windows_native.keyring(tmp_path, 'test-only', 'clear')
    assert windows_native.keyring(tmp_path, 'test-only', 'lookup') is None


def test_network_addresses_use_native_unc():
    assert windows_native.network_path('smb://nas/share/folder') == r'\\nas\share\folder'
    assert windows_native.network_path('davs://example.org:8443/data') == r'\\example.org@SSL@8443\DavWWWRoot\data'


def test_windows_native_webdav_path_failure_explains_webclient_and_online_locations(monkeypatch):
    import pywintypes
    import win32wnet
    from winerror import ERROR_BAD_NETPATH
    from opencommander import windows_native

    def connect(*args):
        raise pywintypes.error(ERROR_BAD_NETPATH, 'WNetAddConnection3', 'Network path unavailable')

    monkeypatch.setattr(win32wnet, 'WNetAddConnection3', connect)
    with pytest.raises(RuntimeError, match=r'WebClient.*Online locations.*53'):
        windows_native.dispatch('connect', 'davs://localhost:8443/test')
    with pytest.raises(pywintypes.error, match='Network path unavailable'):
        windows_native.dispatch('connect', 'smb://localhost/test')


@pytest.mark.parametrize('supports_streams', [False, True, None])
@pytest.mark.parametrize('route', ['unc', 'mapped-webdav', 'mapped-smb', 'mapping-changed'])
def test_native_webdav_stream_query_failure_requires_verified_volume_capabilities(monkeypatch, supports_streams, route):
    import ctypes
    from types import SimpleNamespace
    import pywintypes
    import win32api
    import win32con
    import win32wnet
    from winerror import ERROR_NO_SYSTEM_RESOURCES
    from opencommander import windows_native

    path = Path(r'\\localhost@8443\DavWWWRoot\QA.txt' if route == 'unc' else r'U:\QA.txt')
    lookup_count = 0

    def mapping(drive):
        nonlocal lookup_count
        assert route != 'unc' and drive == 'U:'
        lookup_count += 1
        if route == 'mapped-smb' or (route == 'mapping-changed' and lookup_count > 1):
            return r'\\localhost\qa'
        return r'\\localhost@8443\DavWWWRoot\QA'

    def unavailable(*args):
        ctypes.set_last_error(ERROR_NO_SYSTEM_RESOURCES)
        return ctypes.c_void_p(-1).value

    def other(*args):
        pytest.fail('No stream handle was opened')

    def volume(root):
        assert route != 'mapped-smb' and root == path.anchor
        if supports_streams is None:
            raise pywintypes.error(53, 'GetVolumeInformation', 'Unavailable')
        return ('QA', 0, 255, win32con.FILE_NAMED_STREAMS if supports_streams else 0, 'FAT')

    monkeypatch.setattr(ctypes, 'WinDLL', lambda *a, **k: SimpleNamespace(
        FindFirstStreamW=unavailable, FindNextStreamW=other, FindClose=other))
    monkeypatch.setattr(win32api, 'GetVolumeInformation', volume)
    monkeypatch.setattr(win32wnet, 'WNetGetConnection', mapping)
    if supports_streams is False and route in ('unc', 'mapped-webdav'):
        assert windows_native.named_stream_proof(path) == {}
    else:
        with pytest.raises(OSError) as caught:
            windows_native.named_stream_proof(path)
        assert caught.value.winerror == ERROR_NO_SYSTEM_RESOURCES


@pytest.mark.parametrize('share, smb', [
    (r'\\localhost@8443\DavWWWRoot', False),
    (r'\\localhost@8443\davwwwroot\QA', False),
    (r'\\localhost\qa', True),
    (r'\\localhost\qa\DavWWWRoot', True),
])
def test_mapped_subfolder_keeps_the_protocol_of_its_unc_root(monkeypatch, share, smb):
    import win32api
    from opencommander import operations, resumable_copy, windows_native

    path = Path(r'U:\QA.txt')
    monkeypatch.setattr(operations, 'windows_smb_share', lambda _: share.casefold())
    monkeypatch.setattr(windows_native, 'lexical_remote_location', lambda _: True)
    monkeypatch.setattr(resumable_copy, 'needs_native_network_readback', lambda _: True)
    monkeypatch.setattr(win32api, 'GetLongPathName', lambda _: r'U:\qA.TXT')
    monkeypatch.setattr(operations, 'exists', lambda _: False)
    assert resumable_copy.is_windows_smb_partial(path) is smb
    assert resumable_copy.native_webdav_stage(path) is not smb
    assert operations.replacement_path(path).name == ('qA.TXT' if smb else 'QA.txt')


def test_encrypted_openssh_key_remains_off_disk(tmp_path):
    from cryptography.hazmat.primitives.asymmetric import ed25519
    from cryptography.hazmat.primitives import serialization
    from opencommander.server_connections import credential_environment
    key = ed25519.Ed25519PrivateKey.generate()
    path = tmp_path / 'key'
    path.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.OpenSSH,
                                      serialization.BestAvailableEncryption(b'fixture-password')))
    original = path.read_bytes()
    main = SimpleNamespace(server_secrets={'fixture': 'fixture-password'})
    profile = dict(id='fixture', server_login=True, auth_mode='key', key_path=str(path), agent_key=True)
    env = credential_environment(main, profile)
    assert 'PRIVATE KEY' in env['RCLONE_CONFIG_FIXTURE_KEY_PEM']
    assert env['RCLONE_CONFIG_FIXTURE_KEY_USE_AGENT'] == 'false'
    assert path.read_bytes() == original and list(tmp_path.iterdir()) == [path]


@pytest.mark.parametrize('options', [
    [],
    ['--bwlimit', '64k'],
    ['--bwlimit=1M:64k'],
    ['--config', 'C:/qa/rclone.conf', '--bwlimit=1M:64k'],
    ['--bwlimit', '64k', '--'],
])
def test_external_mount_bandwidth_options_preceding_operands(options):
    from opencommander.windows_mounts import _mount_endpoints
    command = ['rclone.exe', 'mount', *options, 'fixture:QA Folder', 'C:/qa/Mount']
    assert _mount_endpoints(command) == ('fixture:QA Folder', 'C:/qa/Mount')


def test_external_mount_rejects_incomplete_bandwidth_option():
    from opencommander.windows_mounts import _mount_endpoints
    with pytest.raises(ValueError):
        _mount_endpoints(['rclone.exe', 'mount', '--bwlimit', '--'])


def test_external_mount_namespace_overrides_are_not_shared(tmp_path, monkeypatch):
    root = tmp_path / 'cloud'
    monkeypatch.setattr(windows_mounts, 'processes', lambda: [(None, ['rclone.exe', 'mount', 'remote:', str(root),
                         '--drive-shared-with-me'], 'remote:', root)])
    monkeypatch.setattr(Path, 'is_mount', lambda self: self == root)
    assert windows_mounts.discover() == []


@pytest.mark.parametrize('option, expected', [('full', True), ('writes', True), ('minimal', False), ('off', False)])
def test_windows_writeback_detection_uses_destination_mount_mode(tmp_path, monkeypatch, option, expected):
    from opencommander import provider_mounts

    root = tmp_path / 'cloud'
    monkeypatch.setattr(provider_mounts, '_roots', {root})
    monkeypatch.setattr(windows_mounts, 'processes', lambda: [(None, ['--vfs-cache-mode=' + option], 'remote:', root)])
    assert windows_mounts.writeback_cache_enabled(root / 'folder') is expected
    assert not windows_mounts.writeback_cache_enabled(tmp_path / 'unrelated')


def test_external_mount_config_requires_an_owned_local_regular_file(tmp_path, monkeypatch):
    import _winapi
    import win32security
    from opencommander import windows_native

    config = tmp_path / 'rclone.conf'
    config.write_text('[fixture]\ntype = dropbox\n', encoding='utf-8')
    root = tmp_path / 'cloud'
    monkeypatch.setattr(Path, 'is_mount', lambda path: path == root)

    def discover(*options):
        args = ['rclone.exe', 'mount', 'fixture:Photos', str(root), *options]
        monkeypatch.setattr(windows_mounts, 'processes', lambda: [(None, args, 'fixture:Photos', root)])
        return windows_mounts.discover()

    (profile,) = discover('--config', str(config))
    assert profile['kind'] == 'dropbox' and profile['remote_base'] == 'fixture:Photos'
    assert discover('--config') == []
    alias = tmp_path / 'alias'
    _winapi.CreateJunction(str(tmp_path), str(alias))
    try:
        with monkeypatch.context() as guard:
            guard.setattr(windows_native, 'open_regular', lambda *args: pytest.fail('Untrusted path was opened'))
            assert discover('--config', str(alias / config.name)) == []
            assert discover('--config', '//fixture.invalid/share/rclone.conf') == []
            assert discover('--config', config.name) == []
    finally:
        alias.rmdir()

    foreign = win32security.ConvertStringSidToSid('S-1-5-18')
    monkeypatch.setattr(win32security, 'GetSecurityInfo', lambda *args:
                         SimpleNamespace(GetSecurityDescriptorOwner=lambda: foreign))
    monkeypatch.setattr(windows_mounts.configparser.ConfigParser, 'read_string',
                        lambda *args: pytest.fail('Foreign metadata was parsed'))
    assert discover('--config=' + str(config)) == []


def test_shell_registration_is_per_user_and_quoted(monkeypatch):
    import winreg
    from opencommander import windows_shell
    writes = []
    class Key:
        def __init__(self, path): self.path = path
        def __enter__(self): return self
        def __exit__(self, *args): pass
    def create(hive, path):
        assert hive == winreg.HKEY_CURRENT_USER
        return Key(path)
    monkeypatch.setattr(winreg, 'CreateKey', create)
    monkeypatch.setattr(winreg, 'SetValueEx', lambda key, name, reserved, kind, value: writes.append((key.path, value)))
    windows_shell.register()
    assert all(value.endswith(' "%1"') for path, value in writes if path.endswith('command'))
    assert len(writes) == 4


def test_backend_directory_acl_is_private(tmp_path):
    import win32con
    import win32security
    from opencommander.online_ui import private_config

    state = tmp_path / 'state'
    config = private_config(state)
    config.write_bytes(b'[oc_fixture]\ntype = drive\ntoken = synthetic\n')
    flags = win32security.DACL_SECURITY_INFORMATION

    def acl(path):
        return win32security.GetNamedSecurityInfo(str(path), win32security.SE_FILE_OBJECT, flags).GetSecurityDescriptorDacl()

    original = acl(config)
    original.AddAccessAllowedAce(win32security.ACL_REVISION, win32con.GENERIC_READ,
                                 win32security.CreateWellKnownSid(win32security.WinWorldSid, None))
    win32security.SetNamedSecurityInfo(str(config), win32security.SE_FILE_OBJECT,
        flags | win32security.PROTECTED_DACL_SECURITY_INFORMATION, None, None, original, None)
    assert acl(config).GetAceCount() == 3
    assert private_config(state) == config
    for path in (config.parent, config):
        private = acl(path)
        assert private.GetAceCount() == 2
        assert all(win32security.ConvertSidToStringSid(private.GetAce(index)[2]) not in ('S-1-1-0', 'S-1-5-32-545')
                   for index in range(private.GetAceCount()))
    assert config.read_bytes().endswith(b'token = synthetic\n')


def test_junction_is_not_recursively_copied_and_trash_can_restore_it(tmp_path):
    import _winapi
    outside = tmp_path / 'outside'; outside.mkdir()
    file = outside / 'keep'; file.write_bytes(b'original')
    junction = tmp_path / 'junction'
    _winapi.CreateJunction(str(outside), str(junction))
    destination = tmp_path / 'destination'; destination.mkdir()
    engine = FileEngine(tmp_path / 'state')
    with pytest.raises(SafetyError): engine.transfer([junction], destination)
    assert file.read_bytes() == b'original' and not list(destination.iterdir())
    engine.trash([junction]); assert not junction.exists() and file.exists()
    engine.undo(); assert junction.is_junction() and file.read_bytes() == b'original'


@pytest.mark.parametrize("move", [False, True])
@pytest.mark.parametrize("queue_state", [None, "new", "prepared"])
def test_transfer_rejects_alias_of_source_folder_before_staging(tmp_path, move, queue_state):
    import _winapi
    from opencommander.operations import FileEngine, SafetyError
    from opencommander.transfer_store import guards_for

    parent = tmp_path / "source"
    parent.mkdir()
    source = parent / "ordinary.txt"
    source.write_bytes(b"untouched test source")
    directory = parent / "folder"
    directory.mkdir()
    (directory / "nested.txt").write_bytes(b"untouched nested file")
    alias = tmp_path / "same-folder-alias"
    _winapi.CreateJunction(str(parent), str(alias))
    engine = FileEngine(tmp_path / "state")
    paths = [source, directory]
    try:
        identifier = None
        if queue_state:
            job = engine.transfers.create(paths, alias, "replace", guards_for([*paths, alias]), move=move)
            identifier = job["id"]
            if queue_state == "prepared":
                job["roots"] = [dict(source=str(path), status="pending", size=0, files=1) for path in paths]
                engine.transfers.save(job)
        with pytest.raises(SafetyError, match="Source and destination are in the same folder"):
            engine.transfer(paths, alias, move, "replace", identifier)
        assert source.read_bytes() == b"untouched test source"
        assert (directory / "nested.txt").read_bytes() == b"untouched nested file"
        assert set(parent.iterdir()) == {directory, source}
        assert not engine.history
        if queue_state:
            assert engine.transfers.get(identifier)["status"] == "blocked"
    finally:
        alias.rmdir()


def test_resume_rejects_staging_directory_replaced_by_junction(tmp_path):
    import _winapi
    from opencommander.operations import Cancelled
    source = tmp_path / 'source'; source.mkdir()
    (source / 'large').write_bytes(b'x' * 2 * 1024**2)
    destination = tmp_path / 'destination'; destination.mkdir()
    outside = tmp_path / 'outside'; outside.mkdir()
    (outside / 'keep').write_bytes(b'untouched')
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], destination, 'keep')
    def pause(*args):
        engine.pause.set(); engine.cancel.set()
    engine.progress = pause
    with pytest.raises(Cancelled):
        engine.transfer([source], destination, job_id=job['id'])
    saved = engine.transfers.get(job['id'])
    payload = Path(saved['roots'][0]['staging']) / 'payload'
    payload.rename(payload.with_name('original-payload'))
    _winapi.CreateJunction(str(outside), str(payload))
    restarted = FileEngine(engine.state_dir)
    with pytest.raises(SafetyError):
        restarted.transfer([source], destination, job_id=job['id'])
    assert list(outside.iterdir()) == [outside / 'keep']
    assert (outside / 'keep').read_bytes() == b'untouched'
    assert not (destination / source.name).exists()


def test_native_clipboard_copy_and_cut(window, app):
    from PySide6.QtWidgets import QApplication
    from PySide6.QtCore import QMimeData, QUrl
    from test_ui import wait
    left, right = window.panes
    source = left.model.entries[0].path
    left.table.selectRow(0)
    window.copy_clipboard(True)
    mime = QApplication.clipboard().mimeData()
    assert bytes(mime.data('application/x-qt-windows-mime;value="Preferred DropEffect"')) == b'\x02\0\0\0'
    native = QMimeData(); native.setUrls([QUrl.fromLocalFile(str(source))])
    native.setData('application/x-qt-windows-mime;value="Preferred DropEffect"', b'\x02\0\0\0')
    QApplication.clipboard().setMimeData(native)
    window.activate(right); window.paste_clipboard()
    wait(app, lambda: not window.busy and (right.directory / source.name).exists())
    assert not source.exists()


from test_ui import app, window


def test_provider_containment_does_not_resolve_winfsp_volume(tmp_path, monkeypatch):
    from opencommander import provider_mounts
    from opencommander.platform_support import canonical_path
    root = tmp_path / 'mounted'; root.mkdir()
    monkeypatch.setattr(provider_mounts, '_roots', {root})
    original = Path.resolve
    def resolve(path, *args, **kwargs):
        if path == root or root in path.parents:
            raise OSError(1005, 'Windows does not support final path lookup on this volume')
        return original(path, *args, **kwargs)
    monkeypatch.setattr(Path, 'resolve', resolve)
    assert canonical_path(root / 'folder' / 'file') == root / 'folder' / 'file'
    source = tmp_path / 'source'; source.write_bytes(b'provider data')
    engine = FileEngine(tmp_path / 'state')
    engine.transfer([source], root)
    assert (root / source.name).read_bytes() == b'provider data'
    engine.undo(); assert not (root / source.name).exists()


@pytest.mark.parametrize(('error', 'message'), [
    (FileNotFoundError(2, 'missing WinFsp key'), 'Install WinFsp'),
    (PermissionError(5, 'WinFsp key cannot be read'), 'Could not read the WinFsp registration'),
])
def test_winfsp_preflight_reports_missing_and_unreadable_registration(tmp_path, monkeypatch, error, message):
    import winreg
    from opencommander import rclone_runtime

    for name in ('ProgramFiles(x86)', 'ProgramW6432', 'ProgramFiles'):
        monkeypatch.delenv(name, raising=False)

    def open_key(hive, name, *args):
        assert hive == winreg.HKEY_LOCAL_MACHINE and name == r'SOFTWARE\WinFsp'
        raise error

    monkeypatch.setattr(winreg, 'OpenKey', open_key)
    monkeypatch.setattr(windows_mounts, 'processes', lambda: [])
    monkeypatch.setattr(rclone_runtime, 'ensure_cloud_backend', lambda *_: pytest.fail('Backend started'))
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    with pytest.raises(RuntimeError, match=message):
        windows_mounts.mount_profile(main, {'id': 'oc_fixture', 'kind': 'webdav'}, threading.Event())
    assert not (tmp_path / 'state-online-mounts').exists()


def test_winfsp_mount_clears_temporary_control_credential_if_backend_cannot_start(tmp_path, monkeypatch):
    from opencommander import rclone_runtime, server_connections, winfsp

    events = []
    def keyring(root, purpose, action, value=None):
        assert root.parent == tmp_path / 'state-online-mounts' and purpose == 'mount-control'
        events.append(action)

    def unavailable(*args, **kwargs):
        raise PermissionError('fixture backend could not start')

    monkeypatch.setattr(winfsp, 'runtime', lambda: tmp_path / 'WinFsp/bin/winfsp-x64.dll')
    monkeypatch.setattr(windows_mounts, 'processes', lambda: [])
    monkeypatch.setattr(rclone_runtime, 'ensure_cloud_backend', lambda *_: str(tmp_path / 'rclone.exe'))
    monkeypatch.setattr(windows_native, 'keyring', keyring)
    monkeypatch.setattr(server_connections, 'credential_environment', lambda *_: {})
    monkeypatch.setattr(windows_mounts.subprocess, 'Popen', unavailable)
    main = SimpleNamespace(state_dir=tmp_path / 'state')
    with pytest.raises(PermissionError, match='fixture backend could not start'):
        windows_mounts.mount_profile(main, {'id': 'oc_fixture', 'kind': 'webdav'}, threading.Event())
    assert events == ['store', 'clear']
    assert not (tmp_path / 'state-online-mounts' / 'oc_fixture').exists()


@pytest.mark.parametrize('provider', ['onedrive', 'drive', 'dropbox'])
@pytest.mark.parametrize('outcome', ['expired', 'near-expiry', 'revoked', 'current', 'changed-snapshot'])
def test_oauth_cold_mount_renews_before_starting_the_daemon(tmp_path, monkeypatch, provider, outcome):
    from datetime import datetime, timedelta, timezone
    from opencommander import cloud_binding, cloud_listing, rclone_runtime, server_connections, winfsp
    from opencommander.online_ui import private_config

    main = SimpleNamespace(state_dir=tmp_path / 'state', cloud_listings=cloud_listing.CloudListings())
    profile = {'id': 'oc_fixture', 'kind': provider}
    remote = profile['id']
    config = private_config(main.state_dir)
    expiry = '2099-01-01T00:00:00Z' if outcome == 'current' else '2000-01-01T00:00:00Z'
    if outcome == 'near-expiry':
        now = datetime(2030, 1, 1, tzinfo=timezone.utc)

        class FixedClock(datetime):
            @classmethod
            def now(cls, tz=None):
                return now.astimezone(tz) if tz else now.replace(tzinfo=None)

        monkeypatch.setattr(cloud_listing, 'datetime', FixedClock)
        expiry = (now + timedelta(seconds=12)).isoformat()
    token = dict(access_token='old', refresh_token='original', expiry=expiry)
    saved = dict(type=provider, token=json.dumps(token))
    fresh = dict(saved, token=json.dumps(dict(token, access_token='fresh', refresh_token='rotated',
                                              expiry='2099-01-01T00:00:00Z')))
    control = dict(type='local', description='independent test location')
    server_connections.write_config(config, remote, saved)
    server_connections.write_config(config, 'oc_control', control)
    identity = cloud_binding.check(config, profile)
    events = []

    def query(command, cancel, deadline, **kwargs):
        events.append('renewal')
        staged = Path(command[2])
        assert staged != config and command[3] == 'about' and command[-1] == remote + ':'
        staged_config = dict(server_connections.read_config(staged)[remote])
        if outcome == 'near-expiry':
            # rclone can keep reusing the still-valid bearer unless the private
            # copy marks it expired before requesting metadata.
            if json.loads(staged_config['token'])['expiry'] != '1970-01-01T00:00:00Z':
                return {}
            assert staged_config == dict(saved, token=json.dumps(dict(token, expiry='1970-01-01T00:00:00Z')))
        else:
            assert staged_config == saved
        if outcome == 'revoked':
            raise cloud_listing.provider_error('invalid_grant')
        updated = dict(fresh, client_id='different client') if outcome == 'changed-snapshot' else fresh
        server_connections.write_config(staged, remote, updated)
        return {}

    def start_daemon(*args, **kwargs):
        events.append('daemon')
        assert dict(server_connections.read_config(config)[remote]) == (saved if outcome == 'current' else fresh)
        assert cloud_binding.check(config, profile) == identity
        raise PermissionError('fixture backend not launched')

    monkeypatch.setattr(winfsp, 'runtime', lambda: tmp_path / 'WinFsp/bin/winfsp-x64.dll')
    monkeypatch.setattr(windows_mounts, 'processes', lambda: [])
    monkeypatch.setattr(rclone_runtime, 'ensure_cloud_backend', lambda *_: str(tmp_path / 'rclone.exe'))
    monkeypatch.setattr(windows_native, 'keyring', lambda *args: None)
    monkeypatch.setattr(server_connections, 'credential_environment', lambda *_: {})
    monkeypatch.setattr(cloud_listing, 'query', query)
    monkeypatch.setattr(windows_mounts.subprocess, 'Popen', start_daemon)
    if outcome == 'revoked':
        with pytest.raises(cloud_listing.CloudAuthenticationError, match='Sign in again'):
            windows_mounts.mount_profile(main, profile, threading.Event())
        assert events == ['renewal']
        assert dict(server_connections.read_config(config)[remote]) == saved
    elif outcome == 'changed-snapshot':
        with pytest.raises(cloud_listing.CloudAccountCheckError):
            windows_mounts.mount_profile(main, profile, threading.Event())
        assert events == ['renewal']
        assert dict(server_connections.read_config(config)[remote]) == saved
    else:
        with pytest.raises(PermissionError, match='fixture backend not launched'):
            windows_mounts.mount_profile(main, profile, threading.Event())
        assert events == (['daemon'] if outcome == 'current' else ['renewal', 'daemon'])
    assert cloud_binding.check(config, profile) == identity
    assert dict(server_connections.read_config(config)['oc_control']) == control


def test_mount_control_credential_does_not_resolve_mount_leaf(tmp_path, monkeypatch):
    root = tmp_path / 'mount'
    original = Path.resolve
    def resolve(path, *args, **kwargs):
        if path == root:
            raise OSError(1005, 'final path lookup unsupported')
        return original(path, *args, **kwargs)
    monkeypatch.setattr(Path, 'resolve', resolve)
    try:
        windows_native.keyring(root, 'test-mount-control', 'store', 'fixture-only')
        assert windows_native.keyring(root, 'test-mount-control', 'lookup') == 'fixture-only'
    finally:
        windows_native.keyring(root, 'test-mount-control', 'clear')


@pytest.mark.parametrize('detaches', [True, False])
def test_unmount_retains_control_until_volume_probe_confirms_detachment(tmp_path, monkeypatch, detaches):
    from opencommander import provider_mounts

    root = tmp_path / 'mount'
    monkeypatch.setattr(provider_mounts, '_roots', {root})
    events = []

    def keyring(path, identifier, action):
        assert path == root and identifier == 'mount-control'
        events.append(action)
        if action == 'lookup':
            return json.dumps(dict(port=47321, password='test-only'))

    def quit_request(request, timeout):
        assert request.full_url == 'http://127.0.0.1:47321/core/quit'
        assert timeout == 10
        events.append('quit')
        return io.BytesIO()

    def is_mount(path):
        assert path == root
        events.append('probe')
        if not detaches or events.count('probe') == 1:
            raise OSError(0, 'Invalid volume name', str(root), 123)
        return False

    monkeypatch.setattr(windows_native, 'keyring', keyring)
    monkeypatch.setattr(windows_mounts.urllib.request, 'urlopen', quit_request)
    monkeypatch.setattr(Path, 'is_mount', is_mount)
    monkeypatch.setattr(windows_mounts.time, 'sleep', lambda _: None)
    if detaches:
        windows_mounts.unmount(root)
        assert events == ['lookup', 'quit', 'probe', 'probe', 'clear']
        assert root not in provider_mounts._roots
    else:
        with pytest.raises(RuntimeError, match='Mount is still connected'):
            windows_mounts.unmount(root)
        assert events == ['lookup', 'quit', *(['probe'] * 100)]
        assert root in provider_mounts._roots


def test_google_shared_choice_routes_to_visible_setup_without_empty_answer_loop(window, monkeypatch):
    window.online_locations(); dialog = window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    dialog.profile = dict(id='oc_fixture', kind='drive', name='Fixture'); dialog.cloud_auth = True
    dialog.question(dict(State='client_id_warning', Option=dict(Name='config_shared_client_id', DefaultStr='false',
        Examples=[dict(Value='true',Help='Yes'),dict(Value='false',Help='No')])))
    assert dialog.answer.findData('true') >= 0 and not dialog.answer.isEditable()
    assert 'Browser' in dialog.answer.itemText(dialog.answer.findData('true'))
    calls = []
    monkeypatch.setattr(dialog, 'work', lambda *args, **kwargs: calls.append(args))
    assert dialog.answer.currentData() == 'true'
    dialog.answer.setCurrentIndex(dialog.answer.findData('false'))
    dialog.next()
    assert dialog.state == '' and dialog.google_custom.isChecked()
    assert not dialog.auth_field_label.isVisible()
    assert dialog.google_client_id.isVisible() and dialog.google_client_secret.isVisible()
    dialog.next()
    assert not calls and 'Client-ID' in dialog.status.text()
    dialog.close()


def test_google_shared_browser_is_preselected_but_waits_for_confirmation(window, monkeypatch):
    from PySide6.QtWidgets import QApplication

    window.online_locations(); dialog=window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('drive'))
    dialog.profile=dict(id='oc_fixture',kind='drive',name='Fixture');dialog.cloud_auth=True
    dialog.question(dict(State='client_id_warning',Option=dict(Name='config_shared_client_id',DefaultStr='false')))
    calls = []
    monkeypatch.setattr(dialog, 'continue_auth', calls.append)
    assert dialog.answer.currentData() == 'true' and not calls
    dialog.resize(690, 460)
    dialog.show()
    QApplication.processEvents()
    help_label = dialog.auth_field_label
    assert help_label.isVisible() and 'rclone' in help_label.text()
    assert help_label.visibleRegion().boundingRect().height() >= help_label.heightForWidth(help_label.width())
    assert help_label.geometry().bottom() < dialog.answer.geometry().top()
    dialog.next()
    assert calls == ['true']
    dialog.close()


def test_real_windows_oauth_delivers_url_before_process_exits(tmp_path):
    from opencommander import online_ui
    import threading
    import socket
    with socket.socket() as probe:
        if probe.connect_ex(('127.0.0.1',53682))==0:
            pytest.skip('A live user sign-in currently owns the fixed OAuth port')
    config = online_ui.private_config(tmp_path / 'state')
    cancel = threading.Event()
    first = online_ui.command_json(config, ['config', 'create', 'oc_fixture', 'onedrive', '--non-interactive'], cancel)
    urls = []
    def browser(url):
        urls.append(url)
        cancel.set()
    with pytest.raises(RuntimeError, match='Cancelled'):
        online_ui.command_json(config, ['config', 'update', 'oc_fixture', '--continue', '--state', first['State'], '--non-interactive'],
                               cancel, result='true', timeout=10, browser_callback=browser)
    assert len(urls) == 1
    assert online_ui.oauth_browser_url(urls[0]) == urls[0]


def test_terminal_cloud_error_without_question_cannot_submit_empty_answer(window):
    window.online_locations();dialog=window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('dropbox'))
    dialog.profile=dict(id='oc_fixture',kind='dropbox',name='Fixture');dialog.cloud_auth=True
    dialog.state='*oauth-islocal,,,'
    dialog.question(dict(State='*oauth-error,,,',Error='Input not accepted: synthetic-private-provider-reply',Option=None))
    assert dialog.state=='' and dialog.provider.isEnabled()
    assert not dialog.answer.isVisible()
    assert 'Neue Anmeldung' in dialog.status.text()
    assert 'synthetic-private-provider-reply' not in dialog.status.text()
    dialog.close()


def test_restart_cloud_login_removes_stale_question_and_error(window):
    from PySide6.QtWidgets import QPushButton
    window.online_locations();dialog=window.online_dialog
    dialog.provider.setCurrentIndex(dialog.provider.findData('dropbox'))
    dialog.profile=dict(id='oc_fixture',kind='dropbox',name='Fixture');dialog.cloud_auth=True
    dialog.question(dict(State='*oauth-islocal,,,',Option=dict(Name='config_is_local',DefaultStr='true'),Error='retry'))
    dialog.status.setText('stale failure');dialog.answer.show()
    restart=next(button for button in dialog.findChildren(QPushButton) if button.text()=='Neue Anmeldung beginnen')
    restart.click()
    assert dialog.state=='' and dialog.profile is None
    assert not dialog.answer.isVisible() and not dialog.status.text()
    assert 'Dropbox' in dialog.next_button.text()
    dialog.close()


@pytest.mark.parametrize('prefix', ['\\\\?\\', '\\??\\'])
def test_remote_alias_never_reads_provider_links(tmp_path, monkeypatch, prefix):
    from opencommander import provider_mounts
    provider, alias = tmp_path / 'provider', tmp_path / 'alias'
    monkeypatch.setattr(provider_mounts, '_roots', {provider})
    original_link, original_read = Path.is_symlink, os.readlink
    def is_link(path):
        logical = provider_mounts.mount_namespace_path(path)
        assert logical != provider and provider not in logical.parents
        return logical == alias or original_link(path)
    def read_link(path):
        logical = provider_mounts.mount_namespace_path(path)
        assert logical != provider and provider not in logical.parents
        return prefix + str(provider) if logical == alias else original_read(path)
    monkeypatch.setattr(Path, 'is_symlink', is_link)
    monkeypatch.setattr(os, 'readlink', read_link)
    assert windows_native.remote_location(alias / 'folder/photo.jpg')
    assert not windows_native.remote_location(tmp_path / 'local')


@pytest.mark.parametrize('prefix', ['\\\\?\\', '\\??\\'])
def test_transfer_reservations_normalize_native_alias_targets(tmp_path, monkeypatch, prefix):
    from opencommander import filesystem
    from opencommander.transfers_ui import resources, conflicts
    from opencommander.provider_mounts import mount_namespace_path
    remote, alias = tmp_path / 'provider', tmp_path / 'alias'
    remote.mkdir()
    alias.mkdir()
    def is_remote(path):
        logical = mount_namespace_path(path)
        return logical == remote or remote in logical.parents
    monkeypatch.setattr(filesystem, 'remote_location', is_remote)
    monkeypatch.setattr(windows_native, 'lexical_remote_location', filesystem.remote_location)
    original_link = Path.is_symlink
    def local_link(path):
        assert not filesystem.remote_location(path), 'Scheduler must not stat provider paths'
        return mount_namespace_path(path) == alias or original_link(path)
    monkeypatch.setattr(Path, 'is_symlink', local_link)
    def read_alias(path):
        assert mount_namespace_path(path) == alias, 'Unexpected alias read'
        return prefix + str(remote)
    monkeypatch.setattr(os, 'readlink', read_alias)
    copy = dict(sources=[str(remote / 'source')], directory=str(tmp_path / 'destination'))
    move = dict(sources=[str(alias / 'source')], directory=str(tmp_path / 'other'), move=True)
    assert conflicts(resources(copy), resources(move))


@pytest.mark.parametrize('reader', ['S-1-1-0', 'S-1-5-5-100-101'])
def test_private_ssh_key_rejects_world_readable_ntfs_acl(tmp_path, reader):
    import win32security
    import ntsecuritycon
    from cryptography.hazmat.primitives.asymmetric import ed25519
    from cryptography.hazmat.primitives import serialization
    from opencommander import server_connections
    windows_native.protect_private_directory(tmp_path)
    path = tmp_path / 'private-key'
    path.write_bytes(ed25519.Ed25519PrivateKey.generate().private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.OpenSSH, serialization.NoEncryption()))
    assert windows_native.private_key_readers(path)
    descriptor = win32security.GetNamedSecurityInfo(str(path), win32security.SE_FILE_OBJECT,
                                                  win32security.DACL_SECURITY_INFORMATION)
    acl = descriptor.GetSecurityDescriptorDacl()
    acl.AddAccessAllowedAce(win32security.ACL_REVISION, ntsecuritycon.FILE_GENERIC_READ,
                           win32security.ConvertStringSidToSid(reader))
    win32security.SetNamedSecurityInfo(str(path), win32security.SE_FILE_OBJECT,
        win32security.DACL_SECURITY_INFORMATION | win32security.PROTECTED_DACL_SECURITY_INFORMATION,
        None, None, acl, None)
    assert not windows_native.private_key_readers(path)
    with pytest.raises(ValueError, match='NTFS'):
        server_connections.settings('sftp', 'localhost', 22, 'fixture', 'key', str(path))


@pytest.mark.parametrize('boundary', ['source', 'target'])
def test_grouped_ntfs_move_replacement_undo_resumes_after_rename(tmp_path, monkeypatch, boundary):
    import opencommander.operations as operations
    from opencommander.transfer_store import guards_for

    class Interrupted(BaseException):
        pass

    left, right, state = (tmp_path / name for name in ('left', 'right', 'state'))
    rows = {}
    original_targets = {}
    for name in ('a', 'b'):
        source, target = left / name, right / name
        for path, contents in ((source, b'new'), (target, b'old')):
            path.mkdir(parents=True)
            (path / 'entry').write_bytes(contents + name.encode())
        rows[name] = source, target
        original_targets[name] = target.stat().st_ino

    sources = [source for source, _ in rows.values()]
    engine = FileEngine(state)
    job = engine.transfers.create(sources, right, 'replace', guards_for([*sources, right]), move=True)
    engine.transfer(sources, right, move=True, conflict='replace', job_id=job['id'])
    identifier = engine.history[0]['id']
    source, target = rows['a']
    restored = source if boundary == 'source' else target
    real_rename = operations.rename_new

    def interrupt(before, after):
        real_rename(before, after)
        if operations.native_path(after) == operations.native_path(restored):
            raise Interrupted()

    with monkeypatch.context() as patch:
        patch.setattr(operations, 'rename_new', interrupt)
        with pytest.raises(Interrupted):
            engine.undo(identifier)

    restarted = FileEngine(state)
    assert len(restarted.history[0]['records']) == 1
    parked = left / 'original source while testing'
    source.rename(parked)
    source.mkdir()
    (source / 'entry').write_bytes(b'newa')
    independent = source.stat().st_ino
    with pytest.raises(SafetyError, match='original path is occupied'):
        restarted.undo(identifier)
    assert restarted.history[0]['undo_error']['code'] == 'source_occupied'
    foreign = left / 'independent directory'
    source.rename(foreign)
    parked.rename(source)
    restored_source = source.stat().st_ino
    restarted.undo(identifier)
    for name, (original_source, original_target) in rows.items():
        assert (original_source / 'entry').read_bytes() == b'new' + name.encode()
        assert (original_target / 'entry').read_bytes() == b'old' + name.encode()
        assert original_target.stat().st_ino == original_targets[name]
    assert source.stat().st_ino == restored_source
    assert foreign.stat().st_ino == independent
    assert (foreign / 'entry').read_bytes() == b'newa'
    assert not FileEngine(state).history


@pytest.mark.parametrize('conflict', ['keep', 'replace'])
def test_paused_ntfs_copy_rejects_replacement_destination(tmp_path, conflict):
    from opencommander.transfer_store import guards_for

    left, right, parked, state = (tmp_path / name for name in ('left', 'right', 'parked', 'state'))
    left.mkdir()
    right.mkdir()
    source, original = left / 'item.txt', right / 'item.txt'
    source.write_bytes(b'new item')
    original.write_bytes(b'original item')
    engine = FileEngine(state)
    job = engine.transfers.create([source], right, conflict, guards_for([source, right]))
    job.update(status='paused', manual_pause=True)
    engine.transfers.save(job)

    right.rename(parked)
    right.mkdir()
    original.write_bytes(b'foreign item')
    restart = FileEngine(state)
    with pytest.raises(SafetyError, match='Destination folder is missing or was replaced'):
        restart.transfer([source], right, job_id=job['id'])
    blocked = restart.transfers.get(job['id'])
    assert blocked['status'] == 'blocked' and blocked['roots'] is None
    assert list(right.iterdir()) == [original] and original.read_bytes() == b'foreign item'
    assert not restart.history

    right.rename(tmp_path / 'foreign')
    parked.rename(right)
    restart.transfer([source], right, job_id=job['id'])
    published = right / ('item (2).txt' if conflict == 'keep' else source.name)
    assert published.read_bytes() == source.read_bytes() == b'new item'
    if conflict == 'keep':
        assert original.read_bytes() == b'original item'
    assert not restart.transfers.jobs() and len(restart.history) == 1
    restart.undo()
    assert original.read_bytes() == b'original item'
    assert (tmp_path / 'foreign' / source.name).read_bytes() == b'foreign item'


@pytest.mark.parametrize('legacy_flag', [False, True])
def test_ntfs_copy_rechecks_destination_after_staging(tmp_path, monkeypatch, legacy_flag):
    from opencommander.resumable_copy import discard
    from opencommander.transfer_store import guards_for

    source, target, parked = (tmp_path / name for name in ('source.txt', 'target', 'parked'))
    target.mkdir()
    source.write_bytes(b'copy payload')
    engine = FileEngine(tmp_path / 'state')
    job = engine.transfers.create([source], target, 'replace', guards_for([source, target]))
    report = engine.report_transfer

    def replace_before_publication(phase, name=''):
        report(phase, name)
        if phase == 'publishing':
            target.rename(parked)
            target.mkdir()
            (target / source.name).write_bytes(b'independent target')

    with monkeypatch.context() as patch:
        patch.setattr(engine, 'report_transfer', replace_before_publication)
        with pytest.raises(SafetyError, match='Destination folder is missing or was replaced'):
            engine.transfer([source], target, job_id=job['id'])
    saved = engine.transfers.get(job['id'])
    root = saved['roots'][0]
    assert root['status'] == 'copying' and (parked / Path(root['staging']).name / 'payload').read_bytes() == b'copy payload'
    with pytest.raises(SafetyError, match='Destination folder is missing or was replaced'):
        discard(engine, job['id'])
    assert (target / source.name).read_bytes() == b'independent target'
    assert not engine.history
    blocked = engine.transfers.get(job['id'])
    assert 'discard_pending' not in blocked
    if legacy_flag:
        blocked['discard_pending'] = True
        engine.transfers.save(blocked)

    target.rename(tmp_path / 'foreign')
    parked.rename(target)
    engine.transfer([source], target, job_id=job['id'])
    assert (target / source.name).read_bytes() == b'copy payload'
    assert not engine.transfers.jobs() and len(engine.history) == 1


def test_named_stream_copy_resumes_and_undo_checks_metadata(tmp_path, monkeypatch):
    from opencommander.operations import Cancelled, UndoConflict

    source = tmp_path / 'source.txt'
    source.write_bytes(b'primary payload')
    target = tmp_path / 'target'
    target.mkdir()
    state = tmp_path / 'state'
    note = 'metadata'
    source_stream = Path(f'{source}:{note}:$DATA')
    payload = b'test stream' * 200
    source_stream.write_bytes(payload)
    Path(f'{source}:empty:$DATA').touch()
    engine = FileEngine(state)
    job = engine.transfers.create([source], target, 'keep')

    def pause_with_prefix(original, pending, expected, check):
        assert original.name == source.name and expected[note][0] == len(payload)
        Path(f'{pending}:{note}:$DATA').write_bytes(payload[:27])
        engine.pause.set()
        engine.cancel.set()
        check()

    with monkeypatch.context() as patch:
        patch.setattr(windows_native, 'copy_named_streams', pause_with_prefix)
        with pytest.raises(Cancelled):
            engine.transfer([source], target, job_id=job['id'])

    saved = engine.transfers.get(job['id'])
    partial = Path(saved['roots'][0]['staging']) / 'payload'
    partial_stream = Path(f'{partial}:{note}:$DATA')
    assert saved['status'] == 'paused' and partial_stream.read_bytes() == payload[:27]
    assert not (target / source.name).exists()
    restarted = FileEngine(state)
    partial_stream.write_bytes(b'x' + payload[1:27])
    with pytest.raises(SafetyError, match='Partial named stream changed'):
        restarted.transfer([source], target, job_id=job['id'])
    assert not (target / source.name).exists()
    partial_stream.write_bytes(payload[:27])
    restarted.transfer([source], target, job_id=job['id'])
    final = target / source.name
    final_stream = Path(f'{final}:{note}:$DATA')
    assert final.read_bytes() == source.read_bytes()
    assert final_stream.read_bytes() == payload and Path(f'{final}:empty:$DATA').read_bytes() == b''
    assert restarted.history[-1]['records'][0]['windows_streams']['.'][note][0] == len(payload)
    final_stream.write_bytes(b'x' + payload[1:])
    verifier = FileEngine(state)
    with pytest.raises(UndoConflict, match='Undo stopped'):
        verifier.undo()
    assert final.exists() and source_stream.read_bytes() == payload
    final_stream.write_bytes(payload)
    os.utime(final, ns=(source.stat().st_atime_ns, source.stat().st_mtime_ns))
    verifier.undo()
    assert not final.exists() and source_stream.read_bytes() == payload


@pytest.mark.parametrize('filesystem,failures,attempts', [('smb', 2, 3), ('smb', 3, 3), ('ntfs', 2, 1)])
def test_flush_retries_transient_failure_only_on_smb(tmp_path, monkeypatch, filesystem, failures, attempts):
    import errno
    from opencommander import resumable_copy

    engine = FileEngine(tmp_path / 'state')
    fixture = tmp_path / 'write.bin'
    observed = []
    original = os.fsync

    def flush(descriptor):
        observed.append(descriptor)
        if len(observed) <= failures:
            raise OSError(errno.EAGAIN, 'test retryable flush error', str(fixture), 1237)
        return original(descriptor)

    monkeypatch.setattr(resumable_copy, 'mount_identity', lambda path: {'filesystem': filesystem})
    with fixture.open('wb') as stream:
        stream.write(b'staged bytes')
        stream.flush()
        descriptor = stream.fileno()
        with monkeypatch.context() as patch:
            patch.setattr(os, 'fsync', flush)
            if attempts <= failures:
                with pytest.raises(OSError, match='test retryable flush error'):
                    resumable_copy.sync_copied_file(engine, descriptor, fixture)
            else:
                resumable_copy.sync_copied_file(engine, descriptor, fixture)
    assert observed == [descriptor] * attempts
    assert fixture.read_bytes() == b'staged bytes'


@pytest.mark.parametrize('rename_reply_lost', [False, True])
def test_retains_interrupted_dropbox_upload_by_identity(tmp_path, monkeypatch, rename_reply_lost):
    from opencommander import resumable_copy
    from opencommander.operations import FileEngine
    from opencommander.platform_support import native_path

    destination = tmp_path / 'destination'
    stage = destination / '.OpenCommanderTransfer-test'
    target = stage / 'payload' / 'file.bin'
    target.parent.mkdir(parents=True)
    target.write_bytes(b'uploaded')
    independent = destination / 'file.bin'
    independent.write_bytes(b'other transfer')
    engine = FileEngine(tmp_path / 'state')
    job = dict(id='job', directory=str(destination), roots=[dict(staging=str(stage), status='copying')],
               profiles=[dict(kind='dropbox')])
    receipt = dict(version=['private-id', False, 8], checksum='provider-checksum')
    saved = dict(dropbox_upload=dict(checksum=receipt['checksum']), complete=False)
    engine.transfers.checkpoint(job['id'], 0, 'file.bin', saved)
    assert resumable_copy.interrupted_dropbox_staging(engine.transfers, job)
    known = {native_path(target): receipt}
    rename = resumable_copy.rename_new

    def move(old, new):
        checkpoint = engine.transfers.file(job['id'], 0, 'file.bin')
        assert checkpoint['dropbox_retained_uploads'][0]['pending']
        assert checkpoint['dropbox_retained_uploads'][0]['name'] == new.name
        rename(old, new)
        known[new] = known.pop(old)
        if rename_reply_lost:
            raise OSError('reply lost after rename')

    monkeypatch.setattr(resumable_copy, 'rename_new', move)
    resumable_copy.retain_interrupted_dropbox_upload(
        engine, job, 0, 'file.bin', native_path(target), saved, known.get, receipt, 8,
    )
    retained, = engine.transfers.file(job['id'], 0, 'file.bin')['dropbox_retained_uploads']
    recovery = destination / retained['name']
    assert not retained['pending'] and known[native_path(recovery)] == receipt
    assert recovery.read_bytes() == b'uploaded'
    assert independent.read_bytes() == b'other transfer' and not target.exists()

    # A completed checkpoint cannot park another object on the next app launch.
    saved['complete'] = True
    engine.transfers.checkpoint(job['id'], 0, 'file.bin', saved)
    assert not resumable_copy.interrupted_dropbox_staging(engine.transfers, job)


def test_cloud_mkdir_retry_does_not_reuse_unconfirmed_name(tmp_path, monkeypatch):
    from opencommander import cloud_trash, resumable_copy
    from opencommander.operations import FileEngine, SafetyError
    from opencommander.platform_support import native_path

    destination = native_path(tmp_path / 'destination')
    destination.mkdir()
    staging = destination / '.OpenCommanderTransfer-test'
    staging.mkdir()
    target = staging / 'Leer'
    old_name = '.OpenCommanderMkdir-' + 'f' * 32
    lost = destination / old_name
    lost.mkdir()
    control = lost / 'unrelated.txt'
    control.write_bytes(b'must survive the retry')
    engine = FileEngine(tmp_path / 'state')
    job = dict(id='job', directory=str(destination), roots=[dict(status='copying')],
               profiles=[dict(kind='dropbox', root=str(destination))])
    saved = dict(cloud_mkdir=dict(name=old_name))
    engine.transfers.checkpoint(job['id'], 0, 'Leer', saved)
    assert resumable_copy.interrupted_cloud_mkdir(engine.transfers, job)
    monkeypatch.setattr(cloud_trash, '_drive_history_main', lambda worker: object())
    renamed = {}
    moves = []
    real_rename = resumable_copy.rename_new

    def provider_receipt(main, path, cancel, **kwargs):
        if path == lost or not path.exists():
            return None  # Old create is temporarily missing from the provider listing.
        return dict(identity='account', version=[renamed.get(path, path.name), True])

    def lose_move_reply(candidate, published):
        assert candidate != lost
        checkpoint = engine.transfers.file(job['id'], 0, 'Leer')['cloud_mkdir']
        assert checkpoint['receipt']['version'][0] == candidate.name
        real_rename(candidate, published)
        renamed[published] = candidate.name
        moves.append(candidate)
        raise OSError('reply lost after move')

    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt', provider_receipt)
    monkeypatch.setattr(resumable_copy, 'rename_new', lose_move_reply)
    resumable_copy.create_cloud_copy_directory(engine, job, 0, 'Leer', target, saved)
    assert saved['cloud_mkdir']['unconfirmed_dirs'] == [lost.name]
    assert saved['cloud_mkdir']['complete'] and target.is_dir() and len(moves) == 1
    assert control.read_bytes() == b'must survive the retry'
    assert not resumable_copy.interrupted_cloud_mkdir(engine.transfers, job)
    resumable_copy.create_cloud_copy_directory(engine, job, 0, 'Leer', target, saved)
    assert len(moves) == 1  # The existing confirmed folder keeps its ID.
    renamed[target] = 'unrelated-id'
    with pytest.raises(SafetyError, match='Inspect cloud staging folder'):
        resumable_copy.create_cloud_copy_directory(engine, job, 0, 'Leer', target, saved)
    assert len(moves) == 1 and control.is_file()


def test_legacy_cloud_mkdir_retry_preserves_only_unconfirmed_branch(tmp_path, monkeypatch):
    from opencommander import cloud_trash, resumable_copy
    from opencommander.operations import FileEngine
    from opencommander.platform_support import native_path

    destination = native_path(tmp_path / 'destination')
    staged = destination / '.OpenCommanderTransfer-test' / 'payload'
    old_child = staged / 'Leer'
    old_child.mkdir(parents=True)
    (old_child / 'control.txt').write_bytes(b'provider control')
    first = staged / 'A.bin'
    first.write_bytes(b'already confirmed')
    engine = FileEngine(tmp_path / 'state')
    job = dict(id='job', directory=str(destination), roots=[dict(status='copying')],
               profiles=[dict(kind='dropbox', root=str(destination))])
    first_checkpoint = dict(source=[first.stat().st_mode], complete=True, digest='committed-digest')
    old_checkpoint = dict(source=[old_child.stat().st_mode], complete=False, children=[])
    for name, checkpoint in (('A.bin', first_checkpoint), ('Leer', old_checkpoint)):
        engine.transfers.checkpoint(job['id'], 0, name, checkpoint)
    assert resumable_copy.interrupted_cloud_mkdir(engine.transfers, job)
    catalog = {'Leer': old_checkpoint, 'Leer/confirmed.bin': first_checkpoint}
    assert not resumable_copy.legacy_unconfirmed_cloud_directory('Leer', old_checkpoint, catalog)
    monkeypatch.setattr(cloud_trash, '_drive_history_main', lambda worker: object())
    known = {old_child: 'old-folder-id'}
    actual_rename = resumable_copy.rename_new
    moves = []

    def receipt(main, path, cancel, **kwargs):
        return dict(identity='account', version=[known.get(path, path.name), True]) if path.is_dir() else None

    def rename(source, target):
        previous = known.pop(source, source.name)
        actual_rename(source, target)
        known[target] = previous
        moves.append((source, target))
        raise OSError('confirmed provider move with lost reply')

    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt', receipt)
    monkeypatch.setattr(resumable_copy, 'rename_new', rename)
    resumable_copy.create_cloud_copy_directory(
        engine, job, 0, 'Leer', old_child, old_checkpoint, preserve_legacy=True,
    )
    saved = engine.transfers.file(job['id'], 0, 'Leer')['cloud_mkdir']
    retained = destination / saved['legacy_recovery']['name']
    assert known[retained] == 'old-folder-id' and (retained / 'control.txt').read_bytes() == b'provider control'
    assert known[old_child] != 'old-folder-id' and not list(old_child.iterdir())
    assert len(moves) == 2 and saved['unconfirmed_dirs'] == [retained.name]
    assert engine.transfers.file(job['id'], 0, 'A.bin') == first_checkpoint
    assert first.read_bytes() == b'already confirmed'
    assert not resumable_copy.interrupted_cloud_mkdir(engine.transfers, job)


def test_offline_cloud_cancellation_retains_cleanup_until_provider_is_verified(tmp_path, monkeypatch):
    from opencommander import cloud_binding, cloud_trash, external_cloud, provider_mounts, resumable_copy
    from opencommander.operations import FileEngine, SafetyError

    directory = tmp_path / 'destination'
    stage = directory / '.OpenCommanderTransfer-test'
    stage.mkdir(parents=True)
    (stage / 'payload').write_bytes(b'saved partial data')
    sentinel = directory / 'Sentinel.txt'
    sentinel.write_bytes(b'unrelated destination content')
    source = tmp_path / 'source.bin'
    source.write_bytes(b'untouched source')
    worker = FileEngine(tmp_path / 'state')
    profile = dict(kind='dropbox', id='oc_original', root=str(directory), remote_directory='')
    job = dict(id='job', directory=str(directory), profiles=[profile], guards=[],
               roots=[dict(status='copying', staging=str(stage))])
    worker.transfers.save(job)
    online = False
    account = profile
    monkeypatch.setattr(cloud_trash, '_drive_history_main', lambda engine: object())
    monkeypatch.setattr(external_cloud, 'profile_at_path', lambda *args: (account, stage.name))
    monkeypatch.setattr(cloud_binding, 'require_profile_generation', lambda *args, **kwargs: None)
    monkeypatch.setattr(resumable_copy, 'destination_mount_matches', lambda saved: True)
    monkeypatch.setattr(provider_mounts, 'rclone_mount', lambda path: (directory, str(directory)))

    def receipt(main, path, cancel, **kwargs):
        assert path == stage and not cancel.is_set()
        assert worker.transfers.get('job')['discard_pending'] == 'cloud-staging'
        if not online:
            raise RuntimeError('Provider temporarily disconnected')
        return dict(identity='original account', version=['stored-stage-id', True]) if path.exists() else None

    monkeypatch.setattr(cloud_trash, 'mounted_move_file_receipt', receipt)
    with pytest.raises(RuntimeError, match='Provider temporarily disconnected'):
        resumable_copy.discard(worker, 'job')
    saved = worker.transfers.get('job')
    assert saved['status'] == 'blocked' and resumable_copy.has_pending_discard(saved)
    assert stage.is_dir() and not worker.history

    online = True
    account = dict(profile, id='oc_replacement')
    with pytest.raises(SafetyError, match='Reconnect the original cloud destination'):
        resumable_copy.discard(worker, 'job')
    assert stage.is_dir() and resumable_copy.has_pending_discard(worker.transfers.get('job'))

    account = profile
    resumable_copy.discard(worker, 'job')
    assert worker.transfers.get('job') is None and not stage.exists() and not worker.history
    assert sentinel.read_bytes() == b'unrelated destination content'
    assert source.read_bytes() == b'untouched source'


def test_local_replace_and_undo_preserve_unicode_destination_spelling(tmp_path, monkeypatch):
    import win32api

    from opencommander.transfer_store import guards_for

    target = tmp_path / 'target'
    target.mkdir()
    original = target / 'Grüße 日本語.BIN'
    original.write_bytes(b'previous version')
    source = tmp_path / 'Grüße 日本語.bin'
    source.write_bytes(b'new version')
    assert (target / source.name).samefile(original)
    monkeypatch.setattr(win32api, 'GetLongPathName', lambda path: path)

    state = tmp_path / 'state'
    engine = FileEngine(state)
    job = engine.transfers.create([source], target, 'replace', guards_for([source, target]))
    engine.transfer([source], target, False, 'replace', job['id'])
    assert {path.name for path in target.iterdir() if path.is_file()} == {original.name}
    assert original.read_bytes() == b'new version'

    FileEngine(state).undo()
    assert {path.name for path in target.iterdir() if path.is_file()} == {original.name}
    assert original.read_bytes() == b'previous version'
    assert source.read_bytes() == b'new version'


@pytest.mark.parametrize('share', [r'\\wsl.localhost\qa', r'\\test-server\qa'])
def test_replacement_path_preserves_the_actual_smb_directory_entry(tmp_path, monkeypatch, share):
    import win32api

    from opencommander import operations, windows_native

    original = tmp_path / 'QA FALL.TXT'
    original.write_bytes(b'previous version')
    alias = tmp_path / 'QA Fall.txt'
    assert alias.samefile(original)
    monkeypatch.setattr(windows_native, 'lexical_remote_location', lambda path: True)
    monkeypatch.setattr(operations, 'windows_smb_share', lambda path: share)
    monkeypatch.setattr(win32api, 'GetLongPathName', lambda path: str(alias))

    assert operations.replacement_path(alias).name == original.name


def test_replacement_path_preserves_the_actual_webdav_directory_entry(tmp_path, monkeypatch):
    from opencommander import operations

    original = tmp_path / 'qa UPLOAD control.txt'
    original.write_bytes(b'previous version')
    alias = tmp_path / 'QA upload control.txt'
    assert alias.exists()
    monkeypatch.setattr(windows_native, 'lexical_remote_location', lambda _: True)
    monkeypatch.setattr(operations, 'windows_smb_share', lambda _: r'\\127.0.0.1@12345\DavWWWRoot\Scope')

    assert operations.replacement_path(alias).name == original.name
    assert operations.replacement_path(original).name == original.name
    missing = tmp_path / 'QA other.txt'
    assert operations.replacement_path(missing).name == missing.name
