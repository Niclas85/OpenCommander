from pathlib import Path
import time, tempfile, json, statistics, sys
from PySide6.QtWidgets import QApplication
from PySide6.QtCore import QTimer
from opencommander import windows_shell, integrations
from opencommander.ui import MainWindow, WindowsFolderModel
from opencommander import __version__
windows_shell.ask_default=lambda *args: None
integrations.invoke=lambda *args,**kwargs: []
MainWindow.scan_integrations=lambda self: None
app=QApplication([])
def wait_until(done):
    start=time.monotonic()
    while not done():
        app.processEvents()
        time.sleep(.002)
        if time.monotonic()-start>15:
            raise TimeoutError()
with tempfile.TemporaryDirectory() as temp:
    root=Path(temp)
    folders=[root/('QA-%02d'%n) for n in range(12)]
    for n,path in enumerate(folders):
        path.mkdir()
        (path/f'{n}.txt').write_bytes(b'QA')
    w=MainWindow(root/'state',folders[0],folders[1])
    w.show()
    p=w.panes[0]
    wait_until(lambda: p.proxy.rowCount()==1)
    times=[]
    start=time.monotonic()
    for i in range(1,49):
        n=i%len(folders)
        t=time.perf_counter()
        p.navigate(folders[n])
        wait_until(lambda: len(p.model.entries)==1 and p.model.entries[0].name==f'{n}.txt')
        times.append(round((time.perf_counter()-t)*1000,2))
    print(json.dumps(dict(version=__version__, switches=len(times),median_ms=statistics.median(times),max_ms=max(times),times_ms=times)),flush=True)
    w.close()
    wait_until(lambda: not w.isVisible())
    w.deleteLater()
    app.processEvents()
