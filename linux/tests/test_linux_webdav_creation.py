import sys

import pytest

from opencommander import operations
from opencommander.online_ui import mount_path
from opencommander.operations import FileEngine, UndoConflict


pytestmark = pytest.mark.skipif(not sys.platform.startswith('linux'), reason='Linux WebDAV mount layout')


@pytest.mark.parametrize('folder', [False, True])
@pytest.mark.parametrize('backend', ['webdav', None])
def test_undo_leaves_managed_creation_without_server_proof_in_place(tmp_path, monkeypatch, folder, backend):
    state = tmp_path / 'state'
    engine = FileEngine(state)
    root = mount_path(state, 'server')
    root.mkdir(parents=True)
    if backend:
        config = state / 'online' / 'rclone.conf'
        config.parent.mkdir()
        config.write_text(f'[server]\ntype = {backend}\n')

    create = engine.mkdir if folder else engine.new_file
    create(root, 'test')
    target = root / 'test'
    content = target / 'child.txt' if folder else target
    content.write_bytes(b'synthetic current content')

    def fail_if_used(*args, **kwargs):
        pytest.fail('WebDAV creation Undo consulted the mount snapshot')

    monkeypatch.setattr(operations, 'recorded_snapshot', fail_if_used)

    # The persisted history must still be guarded when the app reconnects.
    engine = FileEngine(state)
    with pytest.raises(UndoConflict, match='cannot be verified'):
        engine.undo()

    assert content.read_bytes() == b'synthetic current content'
    assert list(root.iterdir()) == [target]
    record, = engine.history[-1]['records']
    assert not record['reverted']
    assert engine.history[-1]['undo_error']['key'] == 'undo_target_changed'
