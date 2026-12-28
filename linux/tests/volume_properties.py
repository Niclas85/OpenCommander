"""REG-NTFS-02. Inspect synthetic permission fixtures on a private X11 desktop."""
from contextlib import ExitStack
import hashlib
import os
from pathlib import Path
import sys
import tempfile

import pyatspi
from desktop_acceptance import click, key, visible_file
from desktop_drag import command, nodes, place, start, until, window


def details(name):
    for application in pyatspi.Registry.getDesktop(0):
        if application and 'opencommander' in application.name.lower():
            for frame in application:
                if name not in (frame.name or ''):
                    continue
                for node in nodes(frame):
                    if node.getRole() == pyatspi.ROLE_TEXT:
                        value = node.queryText().getText(0, -1)
                        if 'Read-only filesystem:' in value:
                            return value


def inspect(program, folder, readonly):
    expected = hashlib.sha256(b'OpenCommander QA volume\n').hexdigest()
    samples = [folder / 'Reference.txt', folder / 'Restricted.txt']
    assert all(hashlib.sha256(path.read_bytes()).hexdigest() == expected for path in samples)
    assert bool(os.statvfs(folder).f_flag & os.ST_RDONLY) == readonly
    with tempfile.TemporaryDirectory() as tmp, ExitStack() as stack:
        root = Path(tmp)
        profile = root / 'profile'
        profile.mkdir()
        (profile / 'settings.ini').write_text('[General]\ndefault_manager_prompted=true\nlanguage=en\n')
        env = dict(os.environ, QT_QPA_PLATFORM='xcb', QT_LINUX_ACCESSIBILITY_ALWAYS_ON='1', LANG='C.UTF-8')
        start(stack, ['openbox'], env, root / 'wm.log')
        until('Openbox', lambda: '_NET_SUPPORTING_WM_CHECK(WINDOW)' in
              command('xprop', '-root', '_NET_SUPPORTING_WM_CHECK', check=False))
        start(stack, [program, '--state-dir', profile, '--left', folder, '--right', root],
              env, root / 'app.log')
        identifier = until('OpenCommander', lambda: window(r'^OpenCommander'))
        place(identifier, 8, 34, 1420, 842)
        for path in samples:
            writable = not readonly and path.name == 'Reference.txt'
            assert os.access(path, os.W_OK) == writable
            click(visible_file(path.name)[1])
            key('ctrl+i')
            report = until('volume properties', lambda: details(path.name))
            for label, flag in [('Read permitted', True), ('Write permitted', writable),
                                ('Read-only filesystem', readonly)]:
                assert f'{label}: {"Yes" if flag else "No"}' in report.splitlines(), label
            print(path.name, 'volume readonly', readonly, 'write permitted', writable, expected, flush=True)
            key('Escape')
            until('dialog closed', lambda: not window(r'^.* · ' + path.name + '$'))
        key('alt+F4')
        until('application closed', lambda: not window(r'^OpenCommander'))
    assert all(hashlib.sha256(path.read_bytes()).hexdigest() == expected for path in samples)


if __name__ == '__main__':
    assert sys.argv[3] in ('ro', 'rw')
    inspect(Path(sys.argv[1]).resolve(strict=True), Path(sys.argv[2]).resolve(strict=True), sys.argv[3] == 'ro')
