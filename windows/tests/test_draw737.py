"""Port of the 46 drawing comparisons from macos-v1.3-build737."""
import json
from pathlib import Path
import pytest
from PIL import Image
from PySide6.QtCore import QRectF, QSizeF
from PySide6.QtGui import QImage, QPainter, QPdfWriter, QPageSize, QPageLayout, QPen, QColor
from PySide6.QtCore import QMarginsF, Qt
from test_ui import app, window, wait
import os
from opencommander.drawing_compare import compare, Drawing


def pdf(path, revised=False, shift=False):
    doc = QPdfWriter(str(path))
    doc.setResolution(72)
    doc.setPageSize(QPageSize(QSizeF(640, 480), QPageSize.Point))
    doc.setPageMargins(QMarginsF(), QPageLayout.Point)
    with QPainter(doc) as p:
        for i in range(1+int(revised)):
            if i:
                doc.newPage()
            if shift:
                p.translate(12, -8)
            p.setPen(QPen(QColor('#333333'), 3))
            p.drawRect(24, 24, 592, 432)
            p.drawRect(70, 88, 300, 280)
            p.drawEllipse(100, 210, 120, 120)
            p.drawRect(370, 216, 180, 152)
            p.fillRect(450 if revised else 120, 138, 80, 12, Qt.black)
    return path


def run(a, b, page=1, **kw):
    return compare(a, b, page, limit=640, **kw)


def svg(path, body):
    path.write_text('<svg xmlns="http://www.w3.org/2000/svg" width="640" height="480">'+body+'</svg>')
    return path


def rect(x, y, w=50):
    return f'<rect x="{x}" y="{y}" width="{w}" height="30" fill="black"/>'


def dxf(body):
    if not body.startswith('0 SECTION'):
        body = '0 SECTION 2 ENTITIES '+body+' 0 ENDSEC 0 EOF'
    return ('\r\n'.join(body.split())+'\r\n').encode()


def cad(path, body):
    path.write_bytes(dxf(body))
    return path


def draw(body):
    d = Drawing(dxf(body))
    im = QImage(200, 200, QImage.Format_RGB32)
    im.fill(Qt.white)
    with QPainter(im) as p:
        d.paint(p, QRectF(0, 0, 200, 200), 1)
    return lambda x, y: im.pixelColor(x, 199-y).red() < 220


D = json.loads(Path(__file__).with_name('drawing737.json').read_text())


@pytest.mark.parametrize('case', ['same', 'scale', 'changes', 'sources', 'marks', 'missing', 'mixed', 'align',
                                  'page', 'colour', 'fine', 'normal', 'broken', 'motion', 'arrow'])
def test_document(app, tmp_path, case):
    a = pdf(tmp_path/'A.pdf')
    b = pdf(tmp_path/'B.pdf', True)
    r = run(a, b)
    if case == 'same':
        assert run(a, a).changed == 0
    elif case == 'scale':
        assert compare(a, b, limit=1280).changed == 7680
    elif case == 'changes':
        assert len(r.regions) == 2 and r.changed == 1920
    elif case == 'sources':
        assert r.old.pixelColor(140,145) == Qt.black and r.new.pixelColor(140,145) == Qt.white
    elif case == 'marks':
        assert r.overlay.pixelColor(140,145).red() > 200 and r.overlay.pixelColor(460,145).green() > 120
    elif case == 'missing':
        extra = run(a,b,2)
        assert extra.pages == [1,2] and extra.changed and extra.old.pixelColor(140,145) == Qt.white
    elif case == 'mixed':
        assert r.old.save(str(tmp_path/'a.png'))
        assert run(tmp_path/'a.png', a).changed == 0
    elif case == 'align':
        c = pdf(tmp_path/'C.pdf', shift=True)
        assert run(a,c,align=True).changed < run(a,c).changed/10
    elif case == 'page':
        with pytest.raises(ValueError):
            run(a,b,3)
    elif case == 'broken':
        a.write_bytes(b'broken')
        with pytest.raises(ValueError):
            run(a,b)
    elif case == 'motion':
        assert [m[2:] for m in r.moves] == [(330,0)]
    elif case == 'arrow':
        c = r.overlay.pixelColor(300,144)
        assert c.blue() > c.red()
    else:
        a,b = tmp_path/'red.png',tmp_path/'other.png'
        Image.new('RGB',(64,64),'red').save(a)
        Image.new('RGB',(64,64),'lime' if case=='colour' else '#f50000').save(b)
        r = run(a,b,tolerance=0 if case=='fine' else 24)
        if case == 'colour':
            assert r.changed == 640**2 and r.overlay.pixelColor(20,20).blue() == 220
        else:
            assert bool(r.changed) == (case=='fine')


@pytest.mark.parametrize('ext,mode', [('jpg','same'),('jpg','move'),('tiff','same'),('tiff','move'),
                                      ('tiff','second'),('png','same'),('png','move')])
def test_raster(app,tmp_path,ext,mode):
    r = run(pdf(tmp_path/'A.pdf'),pdf(tmp_path/'B.pdf',True))
    a,b = tmp_path/('a.'+ext),tmp_path/('b.'+ext)
    for path, im in [(a,r.old),(b,r.new)]:
        if ext=='tiff':
            Image.fromqimage(im).save(path,save_all=True,append_images=[Image.fromqimage(r.old)])
        else:
            assert im.save(str(path))
    if mode=='move':
        assert run(a,b).moves[0][2] == 330
    else:
        assert run(a,a if mode=='same' else b,2 if mode=='second' else 1).changed == 0


@pytest.mark.parametrize('mode',['pair','edited','duplicate','external'])
def test_svg(app,tmp_path,mode):
    a = svg(tmp_path/'a.svg',rect(30,30)+rect(200,260,90))
    b = svg(tmp_path/'b.svg',dict(pair=rect(90,90)+rect(160,160,90), edited=rect(100,30,70),
              duplicate=rect(100,30)+rect(300,30), external='<image href="https://example.invalid/i.png"/>')[mode])
    if mode=='external':
        with pytest.raises(ValueError):
            run(a,b)
    else:
        assert [m[2:] for m in run(a,b).moves] == ([(60,60),(-40,-100)] if mode=='pair' else [])


@pytest.mark.parametrize('mode',['same','shift','unsupported'])
def test_dxf(app,tmp_path,mode):
    a,b = [cad(tmp_path/f'{x}.dxf',D['line']+f'0 CIRCLE 10 {x} 20 25 40 10') for x in (20,70)]
    if mode=='same':
        assert run(a,a).changed == 0
    elif mode=='shift':
        assert [m[2] for m in run(a,b).moves] == [291]
    else:
        with pytest.raises((TypeError,ValueError)):
            run(a,cad(b,'0 SPLINE'))


@pytest.mark.parametrize('case',['bounds','arc','rational','quadratic','solid','outline','array',
    'weights','nan','hatch','solid3d','face','grid','polyface','moved','curved','elliptical'])
def test_complex(app,tmp_path,case):
    e,s,g = D['ellipse'],D['spline'],D['grid']
    bad = dict(weights=s+' 41 -1 41 1 41 1',nan=e+' 41 0 42 nan',hatch='0 HATCH 91 1 92 0 93 1 72 9',solid3d='0 3DSOLID')
    if case in bad:
        with pytest.raises(ValueError):
            draw(bad[case])
    elif case=='bounds':
        assert Drawing(dxf(e)).bounds == QRectF(70,40,60,120)
    elif case=='array':
        ink=draw(D['block'])
        assert all(ink(x+5,y) and ink(x,y+10) for x in (70,100) for y in (20,60,100))
    elif case=='moved':
        a=cad(tmp_path/'a.dxf',D['line']+e)
        b=cad(tmp_path/'b.dxf',D['line']+e.replace('10 100','10 150'))
        assert run(a,b).moves[0][2]==162
    else:
        body, yes, no = dict(
            arc=(e+' 41 0 42 1.5707963267948966',[(78,142)],[(121,142)]),
            rational=(s+' 41 1 41 0.7071067811865476 41 1',[(70,70)],[(75,75)]),
            quadratic=(s,[(75,75)],[(70,70)]),
            solid=(D['hatch'],[(30,30)],[(100,100),(2,2)]),
            outline=(D['hatch'].replace('70 1 91','70 0 91'),[(130,100),(10,60)],[(30,30)]),
            face=('0 3DFACE '+D['corners']+' 70 1',[(70,120)],[(70,70),(70,20)]),
            grid=('0 POLYLINE 70 16 71 2 72 2 '+g+' 0 SEQEND',[(70,20),(70,120),(120,70)],[(70,70)]),
            polyface=('0 POLYLINE 70 64 '+g+' 0 VERTEX 70 128 71 1 72 -3 73 4 74 2 0 SEQEND',[(70,20)],[(120,70),(70,70)]),
            curved=(D['curvedLoop'],[(100,90)],[(100,110),(25,90)]),
            elliptical=(D['ellipticalLoop'],[(100,150)],[(150,100)]))[case]
        ink=draw(body)
        assert all(ink(*p) for p in yes) and not any(ink(*p) for p in no)




def test_dialog(window, app, tmp_path, monkeypatch):
    from PySide6.QtWidgets import QFileDialog, QMessageBox
    from PySide6.QtPdf import QPdfDocument
    window.draw_action.trigger()
    d = window.tools_dialog
    errors = []
    monkeypatch.setattr(QMessageBox, 'warning', lambda *args: errors.append(args[-1]))
    try:
        d.paths = [pdf(tmp_path/'Alt.pdf'), pdf(tmp_path/'Neu.pdf', True)]
        d.refresh()
        wait(app, lambda: d.running is None, 60)
        assert d.result and d.result.regions, d.status.text()
        for i in range(5):
            d.mode.setCurrentIndex(i)
            app.processEvents()
            assert d.slider.isVisible() == (i == 1)
            d.slider.setValue(34)
        d.jump(1)
        assert d.region == 0
        output = tmp_path/'Bericht.pdf'
        monkeypatch.setattr(QFileDialog, 'getSaveFileName', lambda *_: (str(output), ''))
        d.save()
        assert not errors
        check = QPdfDocument(d)
        assert check.load(str(output)) == QPdfDocument.Error.None_
        assert check.pageCount() == 1
        from PySide6.QtCore import QSize
        page = check.render(0, QSize(840, 594))
        assert not page.isNull()
        paper = QImage(page.size(), QImage.Format_RGB32)
        paper.fill(Qt.white)
        with QPainter(paper) as painter:
            painter.drawImage(0, 0, page)
        page = paper
        if os.environ.get('OC_DRAW_PROOF'):
            assert page.save(str(Path(os.environ['OC_DRAW_PROOF'])/'report.png'))
            assert d.grab().save(str(Path(os.environ['OC_DRAW_PROOF'])/'detail.png'))
        pixels = page.convertToFormat(QImage.Format_RGB888)
        import numpy as np
        rgb = np.frombuffer(pixels.constBits(), np.uint8).reshape(594, 840, 3)
        r, g, b = rgb.astype(int).transpose(2, 0, 1)
        assert (r-g > 80).any() and (g-r > 80).any()
        assert (r[:48] < 100).any() and (r[516:550] < 100).sum() > 50
        check.close()
        d.turn(1)
        wait(app, lambda: d.running is None, 60)
        assert d.page == 2 and not d.next.isEnabled() and d.result.pages[0] == 1
        d.swap()
        wait(app, lambda: d.running is None, 60)
        assert d.result.pages[0] == 2
    finally:
        d.close()


def test_video_737(window, app, tmp_path):
    import cv2
    import numpy as np
    from PySide6.QtCore import QPoint
    from PySide6.QtTest import QTest
    from PySide6.QtMultimedia import QMediaPlayer
    from opencommander.media import thumbnail, MediaViewer
    from opencommander.filesystem import Entry
    entries = []
    for name in ('Grün', 'Blau'):
        path = tmp_path/(name+'.avi')
        writer = cv2.VideoWriter(str(path), cv2.VideoWriter_fourcc(*'MJPG'), 10, (320, 180))
        assert writer.isOpened()
        for i in range(80):
            frame = np.full((180, 320, 3), (i*2, i*3, i), np.uint8)
            cv2.putText(frame, f'QA 737 / {i}', (32, 94), cv2.FONT_HERSHEY_SIMPLEX, 1, (255,255,255), 2)
            writer.write(frame)
        writer.release()
        if not entries:
            with path.open('ab') as out:
                out.truncate(33*1024**2)
        assert not thumbnail(path, 'video').isNull()
        entries.append(Entry(path.name, path, False, path.stat().st_size))
    v = MediaViewer(window, entries, 0)
    v.show()
    try:
        wait(app, lambda: v.player.duration() > 0 and v.seek.isEnabled())
        v.player.pause()
        bar = v.seek
        center = QPoint(bar.width()//2, bar.height()//2)
        QTest.mouseClick(bar, Qt.LeftButton, pos=center)
        wait(app, lambda: abs(v.player.position()-4000) < 250)
        assert v.player.playbackState() == QMediaPlayer.PausedState
        if os.environ.get('OC_DRAW_PROOF'):
            wait(app, lambda: v.video.videoSink().videoFrame().isValid())
            frame = v.video.videoSink().videoFrame().toImage()
            assert not frame.isNull()
            assert frame.save(str(Path(os.environ['OC_DRAW_PROOF'])/'frame.png'))
            assert v.grab().save(str(Path(os.environ['OC_DRAW_PROOF'])/'player.png'))
        v.player.play()
        QTest.mousePress(bar, Qt.LeftButton, pos=center)
        QTest.mouseMove(bar, QPoint(center.x()//2, center.y()))
        QTest.mouseRelease(bar, Qt.LeftButton, pos=QPoint(center.x()//2, center.y()))
        assert abs(v.player.position()-2000) < 400
        assert v.player.playbackState() == QMediaPlayer.PlayingState
        v.step(1)
        assert v.player.position() < 200 and bar.value() == 0
    finally:
        v.close()


def test_transfer_error_restart(window, app):
    src, dst = window.panes
    job = window.engine.transfers.create([src.directory/'Grüße.txt'], dst.directory/'absent', 'keep')
    identifier = job['id']
    window.transfers.restore(automatic=True)
    wait(app, lambda: not window.busy)
    card = window.transfers.cards[identifier]
    assert card.error and window.status.text() == card.title.text()
    window.status.setText('QA')
    window.transfers.cards.pop(identifier)
    window.transfers.restore(automatic=True)
    app.processEvents()
    assert window.status.text() == 'QA'
    assert window.transfers.cards[identifier].error == card.error
    assert identifier not in window.transfers.active


@pytest.mark.parametrize('extension', ['svg', 'dxf'])
def test_size_guard(tmp_path, extension):
    p = tmp_path/('QA.'+extension)
    with p.open('wb') as f:
        f.truncate(16*1024**2+1)
    with pytest.raises(ValueError, match='16 MiB'):
        run(p, p)


def test_no_cloud_frame(tmp_path, monkeypatch):
    from opencommander.media import thumbnail
    from types import SimpleNamespace
    import cv2
    path = tmp_path/'offline.avi'
    monkeypatch.setattr(Path, 'lstat', lambda self: SimpleNamespace(st_file_attributes=0x400000))
    monkeypatch.setattr(cv2, 'VideoCapture', lambda *_: pytest.fail('Placeholder was opened'))
    assert thumbnail(path, 'video').isNull()


def test_long_path_737(app, tmp_path):
    folder = tmp_path/('Ü'*100)/('文'*100)/('ä'*88)
    folder.mkdir(parents=True)
    a = pdf(folder/'Alt.pdf')
    b = pdf(folder/'Neu.pdf', True)
    assert len(str(a)) > 260 and run(a,b).changed == 1920


def test_orientation_and_coarse(app, tmp_path):
    a = tmp_path/'old.jpeg'
    b = tmp_path/'new.jpg'
    im = Image.new('RGB', (32,64), '#eeeeee')
    exif = im.getexif()
    exif[274] = 6
    im.save(a, exif=exif)
    Image.new('RGB', (64,32), '#cccccc').save(b)
    r = run(a, b, tolerance=72)
    assert r.old.width() == 640 and r.old.height() == 320
    assert not r.changed and run(a,b).changed
