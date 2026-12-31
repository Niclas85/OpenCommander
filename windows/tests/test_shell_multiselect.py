"""Exercise the Explorer shell format without changing the Windows clipboard."""
from hashlib import sha256
from pathlib import Path
from struct import unpack_from

import pythoncom
from win32com.shell import shell
from PySide6.QtCore import QMimeData, QPointF, Qt, QUrl
from PySide6.QtGui import QDropEvent
from test_ui import app, wait, window


def test_shell_multiselect_into_other_pane(window, app, tmp_path):
    source = tmp_path / 'Shell-Quelle'
    source.mkdir()
    files = {'Alpen Ä.txt': b'OC732-A', '東京.txt': b'OC732-B'}
    for name, content in files.items():
        (source / name).write_bytes(content)
    (source / 'Kontrolle.txt').write_bytes(b'control')
    expected = {k: sha256(v).hexdigest() for k, v in files.items()}

    pidl, _ = shell.SHILCreateFromPath(str(source), 0)
    folder = shell.SHGetDesktopFolder().BindToObject(pidl, None, shell.IID_IShellFolder)
    children = [folder.ParseDisplayName(0, None, name)[1] for name in files]
    _, data = folder.GetUIObjectOf(0, children, pythoncom.IID_IDataObject, 0)
    medium = data.GetData((15, None, pythoncom.DVASPECT_CONTENT, -1, pythoncom.TYMED_HGLOBAL))
    # DROPFILES header followed by the double-NUL-terminated CF_HDROP list.
    offset, _, _, _, wide = unpack_from('<IiiII', medium.data)
    assert wide
    paths = medium.data[offset:].decode('utf-16-le').rstrip(chr(0)).split(chr(0))
    assert sorted(map(Path, paths)) == sorted(source / name for name in files)

    left, right = window.panes
    before = set(right.directory.iterdir())
    assert window.active is left
    mime = QMimeData()
    mime.setUrls([QUrl.fromLocalFile(path) for path in paths])
    event = QDropEvent(QPointF(20, 250), Qt.CopyAction, mime, Qt.LeftButton, Qt.ControlModifier)
    right.table.dropEvent(event)
    wait(app, lambda: not window.busy)
    assert event.isAccepted()
    assert len(window.engine.history) == 1
    assert [p for p in window.panes if window.tr_key('active') in p.title.text()] == [window.active]
    added = set(right.directory.iterdir()) - before
    assert {p.name: sha256(p.read_bytes()).hexdigest() for p in added} == expected
    assert {k: sha256((source / k).read_bytes()).hexdigest() for k in files} == expected
    assert (source / 'Kontrolle.txt').read_bytes() == b'control'
    window.actions['undo'].trigger()
    wait(app, lambda: not window.busy)
    assert not any(p.exists() for p in added)
    assert before <= set(right.directory.iterdir())
    assert {k: sha256((source / k).read_bytes()).hexdigest() for k in files} == expected
