"""REG-NTFS-03/04 on an isolated X11 desktop and a disposable QA image."""
from contextlib import ExitStack, contextmanager
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile

from desktop_acceptance import (click, control, key, manifest, saved_transfers,
                                submit_name, verify_copy_undo, visible_file)
from desktop_drag import command, place, start, until, window


READ_ONLY = 'The file system is mounted read-only.'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def history(profile):
    path = profile / 'history.json'
    return json.loads(path.read_text())['history'] if path.exists() else []


def expect(profile, *labels):
    until('history ' + repr(labels), lambda: [op['label'] for op in history(profile)] == list(labels))


@contextmanager
def application(program, profile, left, right):
    profile.mkdir(exist_ok=True)
    settings = profile / 'settings.ini'
    if not settings.exists():
        settings.write_text('[General]\ndefault_manager_prompted=true\nlanguage=en\n')
    env = dict(os.environ, QT_QPA_PLATFORM='xcb', QT_LINUX_ACCESSIBILITY_ALWAYS_ON='1', LANG='C.UTF-8')
    with ExitStack() as stack:
        start(stack, [program, '--state-dir', profile, '--left', left, '--right', right],
              env, profile / 'app.log')
        identifier = until('OpenCommander', lambda: window(r'^OpenCommander'))
        place(identifier, 8, 34, 1420, 842)
        yield
        key('alt+F4')
        until('regular close', lambda: not window(r'^OpenCommander') and not (profile / 'session.lock').exists())


def trash(name, side):
    click(visible_file(name, side)[1])
    key('Delete')
    until('remove confirmation', lambda: window('^Remove$'))
    click(control('Yes')[1])
    until('confirmation closed', lambda: not window('^Remove$'))


def copy_and_undo(program, profile, source, target, name, *, mutate):
    before = manifest(target)
    original, copied = source / name, target / name
    assert not copied.exists()
    expected = digest(original)
    with application(program, profile, source, target):
        click(visible_file(name)[1])
        key('F5')
        until('copy completed', lambda: copied.is_file() and not saved_transfers(profile))
        expect(profile, 'copy')
        after = manifest(target)
        assert after == {**before, name: expected}
        print('copy', name, expected, flush=True)
        if mutate:
            renamed = target / 'Renamed.txt'
            assert not renamed.exists()
            click(visible_file(name, 'right')[1])
            key('F2')
            submit_name('Rename', renamed.name)
            expect(profile, 'copy', 'rename')
            assert manifest(target) == {**before, renamed.name: expected}
            key('ctrl+z')
            expect(profile, 'copy')
            assert manifest(target) == after
            trash(name, 'right')
            expect(profile, 'copy', 'trash')
            record = history(profile)[-1]['records'][0]
            backup = Path(record['destination'])
            assert backup.parent.parent == target and backup.parent.name.startswith('.OpenCommanderTrash-')
            assert not copied.exists() and digest(backup) == expected
            key('ctrl+z')
            expect(profile, 'copy')
            assert digest(copied) == expected and not backup.exists()
            if backup.parent.exists():
                assert not record.get('trash_container') and not list(backup.parent.iterdir())
                # Without a durable directory ID the app must leave this empty container alone.
                before[backup.parent.name] = after[backup.parent.name] = 'directory'
                print('empty private container retained without durable identity', flush=True)
            print('rename and private trash each undone with matching SHA-256', flush=True)
        key('ctrl+z')
        expect(profile)
        verify_copy_undo(target, before, after)
        assert digest(original) == expected
        print('copy undone, source unchanged and history empty', flush=True)


def reject_writes(program, folder, local, root):
    profile = root / 'denied'
    before = manifest(folder)
    with application(program, profile, local, folder):
        click(visible_file('Reference.txt', 'right')[1])
        key('F2')
        submit_name('Rename', 'Denied.txt')
        control(READ_ONLY)
        assert manifest(folder) == before and not history(profile)
        click(visible_file('Action.txt')[1])
        key('F5')
        until('blocked copy', lambda: any(j['status'] == 'blocked' for j in saved_transfers(profile)))
        control('Action.txt · ' + READ_ONLY, contains=True)
        assert not saved_transfers(profile, finished=True) and not history(profile)
        assert manifest(folder) == before
        print('rename and copy refused with explicit read-only indication', flush=True)
        click(control('Cancel')[1])
        until('dismissed copy', lambda: not saved_transfers(profile))
    profile = root / 'trash'
    for restart in (False, True):
        with application(program, profile, folder, local):
            if not restart:
                trash('Reference.txt', 'left')
            control('Reference.txt · ' + READ_ONLY, contains=True)
            job, = saved_transfers(profile)
            assert job['blocked_trash'] == str(folder / 'Reference.txt')
            if restart:
                assert job['id'] == identifier
                click(control('Cancel')[1])
                until('dismissed trash', lambda: not saved_transfers(profile))
            else:
                identifier = job['id']
            assert not history(profile) and not saved_transfers(profile, finished=True)
            assert manifest(folder) == before
    print('blocked trash', identifier, 'restored after restart and dismissed, history empty', flush=True)


def check(program, folder, readonly):
    assert folder.name == 'QA' and folder.parent.is_mount()
    reference = folder / 'Reference.txt'
    assert reference.read_bytes() == b'OpenCommander QA volume\n'
    initial = digest(reference)
    assert bool(os.statvfs(folder).f_flag & os.ST_RDONLY) == readonly
    with tempfile.TemporaryDirectory() as tmp, ExitStack() as stack:
        root = Path(tmp)
        local = root / 'local'
        local.mkdir()
        (local / 'Action.txt').write_bytes(b'QA independent transfer\n')
        start(stack, ['openbox'], dict(os.environ), root / 'wm.log')
        until('Openbox', lambda: '_NET_SUPPORTING_WM_CHECK(WINDOW)' in
              command('xprop', '-root', '_NET_SUPPORTING_WM_CHECK', check=False))
        if readonly:
            copy_and_undo(program, root / 'read', folder, local, reference.name, mutate=False)
            reject_writes(program, folder, local, root)
        else:
            copy_and_undo(program, root / 'write', local, folder, 'Action.txt', mutate=True)
    assert digest(reference) == initial
    print('reference intact', initial, flush=True)


if __name__ == '__main__':
    assert sys.argv[3] in ('ro', 'rw')
    check(Path(sys.argv[1]).resolve(strict=True), Path(sys.argv[2]).resolve(strict=True), sys.argv[3] == 'ro')
