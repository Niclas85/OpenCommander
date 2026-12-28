"""Private REG-NTFS-01 fixture. Interrupt one copy at its first progress boundary."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys


MIB = 1024 ** 2


def interrupt(profile, source, target):
    from opencommander.operations import FileEngine
    from opencommander.transfer_store import guards_for
    engine = FileEngine(profile)
    job = engine.transfers.create([source], target, 'keep', guards_for([source, target]))

    def stop(written, name):
        assert name == source.name and written == MIB
        os._exit(73)  # Only this test subprocess exits. No Python cleanup or saved pause.

    engine.progress = stop
    engine.transfer([source], target, False, 'keep', job['id'])
    raise AssertionError('missing first copy block')


def prepare(profile, source, target):
    from opencommander.operations import FileEngine
    assert not profile.exists() and target.is_dir() and not (target / source.name).exists()
    profile.mkdir()
    (profile / 'settings.ini').write_text('[General]\ndefault_manager_prompted=true\nlanguage=en\n')
    with source.open('xb') as output:
        for index in range(6):
            output.write(bytes([index]) * MIB)
    result = subprocess.run([sys.executable, __file__, 'interrupt', profile, source, target], timeout=30)
    assert result.returncode == 73
    job, = FileEngine(profile).transfers.jobs()
    payload = Path(job['roots'][0]['staging']) / 'payload'
    assert payload.stat().st_size == MIB and payload.read_bytes() == bytes(MIB)
    assert not (target / source.name).exists()
    proof = dict(id=job['id'], digest=hashlib.sha256(source.read_bytes()).hexdigest())
    (profile / 'qa-proof.json').write_text(json.dumps(proof))
    print('interrupted 1/6 MiB', proof, flush=True)


def finish(profile, source, target, program):
    from contextlib import ExitStack
    from desktop_acceptance import key, saved_transfers
    from desktop_drag import command, start, until
    from volume_actions import application, digest, expect
    proof = json.loads((profile / 'qa-proof.json').read_text())
    job, = saved_transfers(profile)
    assert job['id'] == proof['id'] and digest(source) == proof['digest']
    destination = target / source.name
    assert not destination.exists()
    with ExitStack() as stack:
        start(stack, ['openbox'], dict(os.environ), profile / 'wm.log')
        until('Openbox', lambda: '_NET_SUPPORTING_WM_CHECK(WINDOW)' in
              command('xprop', '-root', '_NET_SUPPORTING_WM_CHECK', check=False))
        with application(program, profile, source.parent, target):
            until('restart completes original transfer', lambda: saved_transfers(profile, finished=True))
            card, = saved_transfers(profile, finished=True)
            assert card['status'] == 'complete' and card['id'] == proof['id']
            assert card['progress']['bytes_resumed'] == MIB
            assert not saved_transfers(profile)
            assert digest(destination) == digest(source) == proof['digest']
            expect(profile, 'copy')
            key('ctrl+z')
            expect(profile)
            assert not destination.exists() and digest(source) == proof['digest']
            print('same job resumed from 1 MiB, 6 MiB verified and undone', proof, flush=True)


if __name__ == '__main__':
    action = {'prepare': prepare, 'interrupt': interrupt, 'finish': finish}[sys.argv[1]]
    action(*(Path(arg).absolute() for arg in sys.argv[2:]))
