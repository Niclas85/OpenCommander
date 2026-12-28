"""Check a new scratch directory on a dedicated CI filesystem image."""
import hashlib
from pathlib import Path
import sys
import tempfile

from opencommander import commander_tools
from opencommander.operations import FileEngine, SafetyError
from opencommander.transfer_store import mount_identity


def check(directory, kind):
    identity = mount_identity(directory)
    assert directory.is_mount() and identity['root'] == str(directory)
    assert identity['filesystem'] in ({'fuseblk', 'ntfs3', 'fuse.ntfs-3g'} if kind == 'ntfs' else {'exfat'})
    with tempfile.TemporaryDirectory(dir=directory) as scratch, tempfile.TemporaryDirectory() as profile:
        folder = Path(scratch)
        engine = FileEngine(Path(profile))
        sources = [folder / f'Grüsse-{i:02}.txt' for i in range(20)]
        for i, path in enumerate(sources):
            path.write_bytes(bytes([i]) * 8192)
        def snapshot():
            return {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in folder.iterdir()}
        expected = snapshot()
        for pattern in ('CON.txt', 'Ungültig?[C]', 'Kollision.txt'):
            try:
                commander_tools.rename_plan(sources, pattern)
            except SafetyError:
                assert snapshot() == expected
            else:
                raise AssertionError('invalid batch accepted')
        plan = commander_tools.rename_plan(sources, 'Test-[C]-[N][E]')
        commander_tools.rename_batch(engine, plan)
        assert snapshot() == {row.destination.name: expected[row.source.name] for row in plan}
        FileEngine(Path(profile)).undo()
        assert snapshot() == expected
        print(kind, identity['filesystem'], '20 files, 3 refused batches, rename and undo with SHA-256 passed')


if __name__ == '__main__':
    check(Path(sys.argv[1]).resolve(strict=True), sys.argv[2])
