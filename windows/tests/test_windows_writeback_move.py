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
