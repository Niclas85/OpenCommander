"""Linux ports of the Build 737 synthetic drawing checks."""
import struct

import pytest
from PySide6.QtCore import QRect, QRectF
from PySide6.QtGui import QColor, QImage, QPageLayout, QPageSize, QPainter, QPdfWriter
from PySide6.QtWidgets import QApplication

from opencommander.drawing_compare import blank, compare, displacement, read_text_drawing
from opencommander.drawing_dialog import annotate, write_report
from opencommander.drawing_dxf import read_dxf


@pytest.fixture(scope='module', autouse=True)
def application():
    return QApplication.instance() or QApplication([])


def svg(root, name, content):
    file = root / (name + '.svg')
    file.write_text(f'<svg xmlns="http://www.w3.org/2000/svg" width="640" height="480">{content}</svg>')
    return file


def rect(x, y, width=50):
    return f'<rect x="{x}" y="{y}" width="{width}" height="30"/>'


def bitmap(file, color):
    image = QImage(64, 64, QImage.Format_RGB32)
    image.fill(QColor(color))
    assert image.save(str(file))
    return file


def pdf(file, revised=False, shift=(0, 0)):
    writer = QPdfWriter(str(file))
    writer.setResolution(72)
    from PySide6.QtCore import QMarginsF, QSizeF
    writer.setPageLayout(QPageLayout(QPageSize(QSizeF(640, 480), QPageSize.Point),
                                     QPageLayout.Portrait, QMarginsF(), QPageLayout.Point))
    painter = QPainter(writer)
    for page in range(2 if revised else 1):
        if page:
            writer.newPage()
        painter.save()
        painter.translate(*shift)
        painter.setPen(QColor('#333333'))
        for rectangle in (QRect(24, 24, 592, 432), QRect(70, 112, 300, 280), QRect(370, 112, 180, 152)):
            painter.drawRect(rectangle)
        painter.drawEllipse(QRect(100, 150, 120, 120))
        painter.fillRect(QRect(450 if revised else 120, 135, 80, 12), QColor('black'))
        painter.restore()
    painter.end()
    del writer
    return file


def dx(old, new, **kw):
    return compare(old, new, cap=640, **kw)


def motion(result):
    return [displacement(a, b) for a, b in result.moves]


@pytest.fixture
def pdfs(tmp_path):
    return pdf(tmp_path/'old.pdf'), pdf(tmp_path/'new.pdf', revised=True)


def test_identical_pdf(pdfs):
    assert not dx(pdfs[0], pdfs[0]).regions


def test_pdf_scales_to_raster(pdfs):
    low = dx(*pdfs)
    high = compare(*pdfs, cap=1280)
    assert low.old.width() == 640 and high.old.width() == 1280
    assert high.old.pixelColor(280, 290) == QColor('black')


def test_pdf_two_changes(pdfs):
    assert len(dx(*pdfs).regions) == 2


def test_unmodified_pdf_sources(pdfs):
    delta = dx(*pdfs)
    assert delta.old.pixelColor(140, 145) == QColor('black')
    assert delta.new.pixelColor(140, 145) == QColor('white')


def test_pdf_removed_and_added_marks(pdfs):
    image = dx(*pdfs).difference
    assert image.pixelColor(140, 145).red() > 200
    assert image.pixelColor(460, 145).green() > 120


def test_missing_pdf_page(pdfs):
    result = dx(*pdfs, index=1)
    assert result.pages == (1, 2) and result.regions
    assert result.old.pixelColor(460, 145) == QColor('white')


def test_png_and_pdf(tmp_path, pdfs):
    image = dx(*pdfs).old
    filename = tmp_path/'drawing.png'
    assert image.save(str(filename))
    assert not dx(filename, pdfs[0]).regions


def test_translation_registration(tmp_path, pdfs):
    shifted = pdf(tmp_path/'shifted.pdf', shift=(12, 8))
    assert dx(pdfs[0], shifted).regions
    corrected = dx(pdfs[0], shifted, align=True)
    assert corrected.offset == (-12, -8) and not corrected.regions


def test_invalid_page(pdfs):
    with pytest.raises(ValueError, match='Page'):
        dx(*pdfs, index=2)


@pytest.mark.parametrize(('color', 'tolerance', 'changed'), [('#00ff00', 24, True), ('#f50000', 0, True),
                                                           ('#f50000', 24, False)])
def test_color_channels(tmp_path, color, tolerance, changed):
    first = bitmap(tmp_path/'red.png', '#ff0000')
    second = bitmap(tmp_path/'green.png', color)
    result = dx(first, second, tolerance=tolerance)
    assert bool(result.regions) == changed
    if color == '#00ff00':
        pixel = result.difference.pixelColor(20, 20)
        assert pixel.blue() > pixel.red() > pixel.green()


def test_unreadable_bitmap(tmp_path, pdfs):
    filename = tmp_path/'broken.png'
    filename.write_text('broken')
    with pytest.raises(ValueError):
        dx(pdfs[0], filename)


def test_pdf_component_moved(pdfs):
    assert motion(dx(*pdfs)) == [(330, 0)]


def test_blue_arrow(pdfs):
    result = dx(*pdfs)
    painter = QPainter(result.difference)
    annotate(painter, result.moves)
    painter.end()
    pixel = result.difference.pixelColor(300, 141)
    assert pixel.blue() > pixel.red()


def tiff(file, images):
    # Baseline uncompressed RGB strip with one image per IFD.
    width, height = images[0].width(), images[0].height()
    length = width * height * 3
    tags = 10
    ifd_size = 2 + tags*12 + 4
    first_strip = 8 + len(images) * (ifd_size + 6)
    with file.open('wb') as stream:
        stream.write(struct.pack('<2sHI', b'II', 42, 8))
        for index in range(len(images)):
            base = 8 + index * (ifd_size + 6)
            stream.write(struct.pack('<H', tags))
            entries = ((256, 4, 1, width), (257, 4, 1, height), (258, 3, 3, base+ifd_size),
                       (259, 3, 1, 1), (262, 3, 1, 2), (273, 4, 1, first_strip+index*length),
                       (277, 3, 1, 3), (278, 4, 1, height), (279, 4, 1, length), (284, 3, 1, 1))
            for tag in entries:
                stream.write(struct.pack('<HHII', *tag))
            stream.write(struct.pack('<IHHH', base+ifd_size+6 if index+1 < len(images) else 0, 8, 8, 8))
        for image in images:
            for row in range(height):
                stream.write(image.constBits()[row*image.bytesPerLine():row*image.bytesPerLine()+width*3])
    return file


@pytest.mark.parametrize('ext', ['jpg', 'tiff', 'png'])
@pytest.mark.parametrize('revised', [False, True], ids=['identical', 'moved'])
def test_raster_comparison(tmp_path, pdfs, ext, revised):
    delta = dx(*pdfs)
    first, second = [tmp_path/f'{name}.{ext}' for name in ('a', 'b')]
    if ext == 'tiff':
        tiff(first, [delta.old, delta.old])
        tiff(second, [delta.new, delta.old])
    else:
        assert delta.old.save(str(first), quality=98) and delta.new.save(str(second), quality=98)
    assert motion(dx(first, second)) == [(330, 0)] if revised else not dx(first, first).regions


def test_tiff_second_page(tmp_path, pdfs):
    delta = dx(*pdfs)
    first = tiff(tmp_path/'a.tiff', [delta.old, delta.old])
    second = tiff(tmp_path/'b.tiff', [delta.new, delta.old])
    result = dx(first, second, index=1)
    assert result.pages == (2, 2) and not result.regions


@pytest.mark.parametrize(('content', 'expected'), [
    (rect(90, 90)+rect(160, 160, 90), [(60, 60), (-40, -100)]),
    (rect(100, 30, 70), []),
    (rect(100, 30)+rect(300, 30), []),
], ids=['independent-moves', 'resized', 'ambiguous'])
def test_svg_motion(tmp_path, content, expected):
    original = svg(tmp_path, 'a', rect(30, 30)+rect(200, 260, 90))
    assert motion(dx(original, svg(tmp_path, 'b', content))) == expected


def test_external_svg_blocked(tmp_path):
    external = svg(tmp_path, 'a', '<image href="https://example.invalid/image.png"/>')
    with pytest.raises(ValueError, match='SVG'):
        dx(external, external)


def ascii_dxf(body):
    for kind, name in (('SPLINE', 'AcDbSpline'), ('HATCH', 'AcDbHatch')):
        body = body.replace(f'0 {kind}', f'0 {kind} 100 AcDbEntity 8 0 100 {name}')
    return ('0 SECTION 2 HEADER 9 $ACADVER 1 AC1015 0 ENDSEC 0 SECTION 2 ENTITIES ' + body + ' 0 ENDSEC 0 EOF').replace(' ', '\n').encode() + b'\n'


def dxf(tmp_path, name, body):
    target = tmp_path / (name + '.dxf')
    target.write_bytes(ascii_dxf(body))
    return target


LINE = '0 LINE 10 0 20 0 11 100 21 0 '
ELLIPSE = '0 ELLIPSE 10 100 20 100 11 0 21 60 40 0.5'
SPLINE = ('0 SPLINE 70 4 71 2 72 6 73 3 40 0 40 0 40 0 40 1 40 1 40 1 '
          '10 100 20 0 10 100 20 100 10 0 20 100')
HATCH = ('0 HATCH 70 1 91 2 92 3 72 0 73 1 93 4 10 10 20 10 10 190 20 10 '
         '10 190 20 190 10 10 20 190 97 0 92 0 93 1 72 2 10 100 20 100 40 30 50 0 51 360 73 1 97 0')
GRID = '0 VERTEX 10 20 20 20 0 VERTEX 10 20 20 120 0 VERTEX 10 120 20 20 0 VERTEX 10 120 20 120'


@pytest.fixture
def cad(tmp_path):
    return (dxf(tmp_path, 'old', LINE+'0 CIRCLE 10 20 20 25 40 10'),
            dxf(tmp_path, 'new', LINE+'0 CIRCLE 10 70 20 25 40 10'))


def test_dxf_identical(cad):
    assert not dx(cad[0], cad[0]).regions


def test_dxf_shared_scale(cad):
    assert motion(dx(*cad)) == [(291, 0)]


def test_dxf_unsupported(tmp_path, cad):
    with pytest.raises(ValueError):
        dx(cad[0], dxf(tmp_path, 'broken', '0 SPLINE'))


def draw(body=None, *, data=None):
    geometry = read_dxf(data if data is not None else ascii_dxf(body))
    image = blank(blank_size())
    geometry.paint(image, QRectF(0, -200, 200, 200), margin=0)
    return image


def blank_size():
    from PySide6.QtCore import QSize
    return QSize(200, 200)


def ink(image, x, y):
    return image.pixelColor(x, 199-y).red() < 220


def test_rotated_ellipse_extents():
    assert read_dxf(ascii_dxf(ELLIPSE)).bounds() == QRectF(70, -160, 60, 120)


def test_ellipse_arc_quadrant():
    image = draw(ELLIPSE+' 41 0 42 1.5707963267948966')
    assert ink(image, 78, 142) and not ink(image, 121, 142)


@pytest.mark.parametrize(('weights', 'yes', 'no'), [
    (' 41 1 41 0.7071067811865476 41 1', 70, 75), ('', 75, 70),
], ids=['rational-quarter-circle', 'unweighted-quadratic'])
def test_spline(weights, yes, no):
    image = draw(SPLINE + weights)
    assert any(ink(image, x, y) for x, y in ((yes, yes), (yes, yes-1), (yes-1, yes)))
    assert not ink(image, no, no)


@pytest.mark.parametrize('solid', [True, False], ids=['solid-hole', 'pattern-loop'])
def test_hatch(solid):
    image = draw(HATCH if solid else HATCH.replace('70 1 91', '70 0 91'))
    assert ink(image, 30, 30) is solid and not ink(image, 100, 100)
    if not solid:
        assert ink(image, 130, 100) and ink(image, 10, 60)


def test_rotated_block_raster():
    data = ('0 SECTION 2 BLOCKS 0 BLOCK 2 RING 10 0 20 0 0 CIRCLE 10 0 20 0 40 5 0 ENDBLK '
            '0 ENDSEC 0 SECTION 2 ENTITIES 0 INSERT 2 RING 10 100 20 20 41 2 42 1 50 90 '
            '70 3 71 2 44 40 45 30 0 ENDSEC 0 EOF').replace(' ', '\n').encode()+b'\n'
    image = draw(data=data)
    assert all(ink(image, x+5, y) and ink(image, x, y+10) for x in (70, 100) for y in (20, 60, 100))


@pytest.mark.parametrize('body', [SPLINE+' 41 -1 41 1 41 1', ELLIPSE+' 41 0 42 nan',
                                  '0 HATCH 91 1 92 0 93 1 72 9', '0 3DSOLID'],
                         ids=['negative-weight', 'nonfinite-angle', 'hatch-edge', 'solid'])
def test_reject_bad_geometry(body):
    with pytest.raises(ValueError):
        read_dxf(ascii_dxf(body))


def test_hidden_3dface_edge():
    image = draw('0 3DFACE 10 20 20 20 11 120 21 20 12 120 22 120 13 20 23 120 70 1')
    assert not ink(image, 70, 70) and not ink(image, 70, 20) and ink(image, 70, 120)


def test_polygon_mesh():
    image = draw('0 POLYLINE 70 16 71 2 72 2 '+GRID+' 0 SEQEND')
    assert ink(image, 70, 20) and ink(image, 70, 120) and ink(image, 120, 70) and not ink(image, 70, 70)


def test_polyface_hidden_edge():
    vertices = GRID.replace('0 VERTEX', '0 VERTEX 70 192')
    image = draw('0 POLYLINE 70 64 '+vertices+' 0 VERTEX 70 128 71 1 72 -3 73 4 74 2 0 SEQEND')
    assert ink(image, 70, 20) and not ink(image, 120, 70) and not ink(image, 70, 70)


def test_moved_ellipse(tmp_path):
    a = dxf(tmp_path, 'a', LINE+ELLIPSE)
    b = dxf(tmp_path, 'b', LINE+ELLIPSE.replace('10 100', '10 150'))
    assert motion(dx(a, b)) == [(162, 0)]


def test_spline_hatch_edge():
    image = draw('0 HATCH 70 1 91 1 92 1 93 2 72 4 94 2 73 0 74 0 95 6 96 3 40 0 40 0 40 0 40 1 40 1 40 1 '
                 '10 20 20 20 10 100 20 180 10 180 20 20 97 0 72 1 10 180 20 20 11 20 21 20 97 0')
    assert ink(image, 100, 90) and not ink(image, 100, 110) and not ink(image, 25, 90)


def test_elliptical_clockwise_hatch():
    image = draw('0 HATCH 70 1 91 1 92 1 93 1 72 3 10 100 20 100 11 0 21 60 40 0.5 50 0 51 360 73 0 97 0')
    assert ink(image, 100, 150) and not ink(image, 150, 100)


def test_pdf_report_roundtrip(tmp_path, pdfs):
    from opencommander.drawing_compare import read_page
    filename = tmp_path/'report.pdf'
    write_report(filename, dx(*pdfs), 'DrawCompare', 1, ['old.pdf', 'new.pdf'], 'Comparison')
    page = read_page(filename, 0, 640)
    assert page.count == 1 and not page.image.isNull()


def test_text_limit(tmp_path):
    filename = tmp_path/'large.svg'
    with filename.open('wb') as stream:
        stream.truncate(16*1024*1024+1)
    with pytest.raises(ValueError, match='16 MiB'):
        read_text_drawing(filename)
