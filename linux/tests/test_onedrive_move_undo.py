import errno
from hashlib import sha256

import pytest

from opencommander import onedrive_move_undo as undo
from opencommander.operations import FileEngine, SafetyError, recorded_snapshot


@pytest.mark.parametrize('readback_matches', [True, False])
def test_undo_checks_published_item_after_eio(tmp_path, monkeypatch, readback_matches):
    engine = FileEngine(tmp_path / 'state')
    root = undo.mount_path(engine.state_dir, 'cloud')
    root.mkdir(parents=True)
    source = root / 'original.txt'
    target = tmp_path / 'original (2).txt'
    content = b'Synthetic local move content'
    target.write_bytes(content)
    record = dict(source=str(source), destination=str(target))
    record['snapshot'] = recorded_snapshot(record, target)
    scope = dict(config=str(engine.state_dir / 'online' / 'rclone.conf'),
                 kind='onedrive', remote='cloud:', folder='')
    record['onedrive_return'] = dict(scope=scope, profile='cloud', relative=source.name,
                                    settings='frozen settings')
    monkeypatch.setattr(undo, 'settings_digest', lambda _: 'frozen settings')
    monkeypatch.setattr(undo.cloud_trash, 'verify_directory', lambda *_: None)
    monkeypatch.setattr(undo, 'mount_identity', lambda _: dict(root=str(root), filesystem='fuse.rclone', device='cloud:'))

    def stamp(scope, folder, name, cancel, *, allow_missing):
        path = root / name
        if path.exists():
            return [str(path.stat().st_ino), False, path.stat().st_size]

    def rename_then_error(stage, destination):
        stage.rename(destination)
        raise OSError(errno.EIO, 'simulated provider acknowledgement error')

    def readback(engine, scope, relative):
        if relative == source.name and not readback_matches:
            return sha256(b'different bytes').hexdigest()
        return sha256((root / relative).read_bytes()).hexdigest()

    monkeypatch.setattr(undo.cloud_trash, 'fresh_stamp', stamp)
    monkeypatch.setattr(undo.cloud_readback, 'server_sha256', readback)
    monkeypatch.setattr(undo, 'rename_new', rename_then_error)
    if readback_matches:
        undo.restore(engine, record, source, target)
        assert not target.exists()
    else:
        with pytest.raises(SafetyError, match='Local copy retained'):
            undo.restore(engine, record, source, target)
        assert target.read_bytes() == content
    assert source.read_bytes() == content
