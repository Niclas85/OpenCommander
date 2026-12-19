import json
from types import SimpleNamespace

import pytest

from opencommander import windows_mounts
from opencommander.operations import FileEngine, SafetyError


@pytest.mark.parametrize('queued', [False, True])
def test_move_leaves_both_originals_when_destination_uses_writeback_cache(tmp_path, monkeypatch, queued):
    from opencommander.transfer_store import guards_for

    target = tmp_path / 'provider'
    target.mkdir()
    source = tmp_path / 'fixture.bin'
    source.write_bytes(b'local original')
    existing = target / source.name
    existing.write_bytes(b'provider original')
    engine = FileEngine(tmp_path / 'state')
    monkeypatch.setattr(windows_mounts, 'writeback_cache_enabled', lambda path: path == target)
    job = engine.transfers.create([source], target, 'replace', guards_for([source, target]), move=True) if queued else None
    job_id = job['id'] if queued else None

    with pytest.raises(SafetyError, match='Source data retained'):
        engine.transfer([source], target, move=True, conflict='replace', job_id=job_id)

    assert source.read_bytes() == b'local original'
    assert existing.read_bytes() == b'provider original'
    assert list(target.iterdir()) == [existing]
    assert not engine.history
    if queued:
        saved = FileEngine(engine.state_dir).transfers.get(job_id)
        assert saved['status'] == 'blocked' and saved['roots'] is None

    monkeypatch.setattr(windows_mounts, 'writeback_cache_enabled', lambda _: False)
    engine.transfer([source], target, move=True, conflict='replace', job_id=job_id)
    assert not source.exists()
    assert existing.read_bytes() == b'local original'
    assert engine.history[-1]['records'][0]['kind'] == 'move'


def test_cache_wait_requires_clean_matching_metadata_for_each_staged_file(tmp_path, monkeypatch):
    mount = tmp_path / 'mount'
    payload = mount / '.OpenCommanderTransfer-test' / 'payload'
    payload.mkdir(parents=True)
    first = payload / 'first.txt'
    second = payload / 'second.txt'
    first.write_bytes(b'abc')
    second.write_bytes(b'defg')
    cache = tmp_path / 'cache'
    process = SimpleNamespace(is_running=lambda: True)
    monkeypatch.setattr(windows_mounts, 'mounted_process', lambda _: (
        process, ['--vfs-cache-mode', 'writes', '--cache-dir', str(cache)], 'fixture:/folder', mount))

    def paths(file):
        parts = ('fixture', 'folder', file.relative_to(mount))
        return cache.joinpath('vfsMeta', *parts), cache.joinpath('vfs', *parts)

    for file in (first, second):
        metadata, content = paths(file)
        metadata.parent.mkdir(parents=True, exist_ok=True)
        content.parent.mkdir(parents=True, exist_ok=True)
        content.write_bytes(file.read_bytes())
    paths(first)[0].write_text(json.dumps({'Dirty': True, 'Size': 3}))
    paths(second)[0].write_text(json.dumps({'Dirty': False, 'Size': 99}))
    observed = []

    def upload(_):
        observed.append(True)
        assert len(observed) <= 2
        if len(observed) == 1:
            paths(first)[0].write_text(json.dumps({'Dirty': False, 'Size': 3}))
        else:
            paths(second)[0].write_text(json.dumps({'Dirty': False, 'Size': 4}))

    monkeypatch.setattr(windows_mounts.time, 'sleep', upload)
    windows_mounts.wait_for_writeback(payload, lambda: None)
    assert len(observed) == 2


def test_cached_copy_failure_retains_stage_and_can_resume(tmp_path, monkeypatch):
    from opencommander.transfer_store import guards_for

    target = tmp_path / 'provider'
    target.mkdir()
    source = tmp_path / 'fixture.txt'
    source.write_bytes(b'cached copy')
    engine = FileEngine(tmp_path / 'profile')
    monkeypatch.setattr(windows_mounts, 'writeback_cache_enabled', lambda _: True)

    def not_confirmed(path, _):
        raise SafetyError('Staged rclone upload not confirmed: ' + str(path))

    monkeypatch.setattr(windows_mounts, 'wait_for_writeback', not_confirmed)
    jobs = engine.transfers
    job = jobs.create([source], target, 'keep', guards_for([source, target]))
    with pytest.raises(SafetyError, match='not confirmed'):
        engine.transfer([source], target, job_id=job['id'])
    saved = jobs.get(job['id'])
    root, = saved['roots']
    assert saved['status'] == 'blocked' and root['status'] == 'copying'
    assert source.read_bytes() == b'cached copy'
    assert (target / root['staging'] / 'payload').read_bytes() == b'cached copy'
    assert not (target / source.name).exists() and not engine.history

    monkeypatch.setattr(windows_mounts, 'wait_for_writeback', lambda _, check: check())
    result = FileEngine(engine.state_dir).transfer([source], target, job_id=job['id'])
    assert (target / source.name).read_bytes() == source.read_bytes()
    assert jobs.get(job['id']) is None
    assert result['provider_sync_unverified'] is True


@pytest.mark.parametrize('resume', ['success', 'changed_source', 'changed_cache', 'cancel'])
def test_onedrive_target_write_reuses_verified_download(tmp_path, monkeypatch, resume):
    from pathlib import Path

    from opencommander import cloud_trash, external_cloud, onedrive_recycle, rclone_runtime, resumable_copy
    from opencommander.operations import Cancelled
    from opencommander.transfer_store import guards_for

    online = tmp_path / 'onedrive'
    source = online / 'folder'
    target = tmp_path / 'target'
    source.mkdir(parents=True)
    target.mkdir()
    small = source / '01-small.bin'
    large = source / '02-large.bin'
    small.write_bytes(b'small control')
    original = b'x' * (3 * 1024**2)
    large.write_bytes(original)
    profile = dict(kind='onedrive', id='fixture', root=str(online), remote_directory='Fixture')
    engine = FileEngine(tmp_path / 'profile')
    revision = ['drive', 'item', '"etag-1"', '"ctag-1"', len(original)]
    downloads = []

    monkeypatch.setattr(cloud_trash, '_drive_history_main', lambda _: object())
    monkeypatch.setattr(external_cloud, 'profile_at_path', lambda *_: (profile, 'folder/02-large.bin'))
    monkeypatch.setattr(external_cloud, 'config_for', lambda *_: tmp_path / 'isolated.conf')
    monkeypatch.setattr(rclone_runtime, 'binary', lambda: 'fixture-rclone')
    monkeypatch.setattr(onedrive_recycle, 'file_version', lambda *_: list(revision))

    def download(_, binary, config, remote, path, size, name):
        downloads.append((binary, remote, name))
        assert (remote, size, name) == ('fixture:Fixture/folder/02-large.bin', len(original), large.name)
        path.write_bytes(original)

    monkeypatch.setattr(resumable_copy, 'fetch_onedrive_cache', download)
    job = engine.transfers.create([source], target, 'keep', guards_for([target]), [profile])

    def pause(_, name):
        if name == large.name:
            engine.pause.set()
            engine.cancel.set()

    engine.progress = pause
    with pytest.raises(Cancelled):
        engine.transfer([source], target, job_id=job['id'])
    saved = engine.transfers.get(job['id'])
    cache, = list(Path(engine.state_dir).glob('.OpenCommanderDownload-*/*.bin'))
    assert cache.read_bytes() == original
    assert saved['status'] == 'paused' and saved['progress']['files_done'] == 1
    assert saved['progress']['bytes_done'] == len(small.read_bytes()) + 1024**2
    assert not (target / source.name).exists() and not engine.history

    restarted = FileEngine(engine.state_dir)
    if resume == 'success':
        restarted.transfer([source], target, job_id=job['id'])
        assert (target / source.name / small.name).read_bytes() == small.read_bytes()
        assert (target / source.name / large.name).read_bytes() == original
        assert not restarted.transfers.jobs() and len(restarted.history) == 1
        assert not cache.exists() and not cache.parent.exists()
    elif resume == 'cancel':
        resumable_copy.discard(restarted, job['id'])
        assert not restarted.transfers.jobs() and not cache.exists() and not cache.parent.exists()
        assert small.exists() and large.exists() and not (target / source.name).exists()
    else:
        if resume == 'changed_source':
            revision[2:4] = ['"etag-2"', '"ctag-2"']
        else:
            with cache.open('r+b') as content:
                content.write(b'bad cached bytes')
        with pytest.raises(SafetyError, match='Source changed since pause|OneDrive download cache changed'):
            restarted.transfer([source], target, job_id=job['id'])
        assert restarted.transfers.get(job['id'])['status'] == 'blocked'
        assert cache.exists() and not (target / source.name).exists() and not restarted.history
    assert downloads == [('fixture-rclone', 'fixture:Fixture/folder/02-large.bin', large.name)]
