"""File loading and pixel comparison for the shared Qt desktop application."""
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path
import re
import math
import xml.etree.ElementTree as ET

import numpy as np
from PySide6.QtCore import QByteArray, QRectF, QSize, Qt
from PySide6.QtGui import QImage, QImageReader, QPainter
from PySide6.QtPdf import QPdfDocument
from PySide6.QtSvg import QSvgRenderer

CAP = 2048
TEXT_LIMIT = 16 * 1024 * 1024
FORMATS = {'.pdf', '.tif', '.tiff', '.jpg', '.jpeg', '.png', '.svg', '.dxf'}
RGB = QImage.Format_RGB888


@dataclass
class Page:
    image: QImage | None
    count: int
    notices: tuple[str, ...] = ()


@dataclass
class Comparison:
    old: QImage
    new: QImage
    difference: QImage
    regions: list[tuple]
    moves: list[tuple]
    offset: tuple[int, int]
    pages: tuple[int, int]
    notices: tuple[str, ...]


def size_for(width, height, cap):
    if not (0 < width < 1e12 and 0 < height < 1e12):
        raise ValueError('Invalid page dimensions')
    ratio = cap / max(width, height)
    return QSize(max(1, round(width * ratio)), max(1, round(height * ratio)))


def blank(size):
    image = QImage(size, RGB)
    if image.isNull():
        raise ValueError('Insufficient image memory')
    image.fill(Qt.white)
    return image


def on_white(image):
    if image.isNull():
        raise ValueError('Unable to render the page')
    result = blank(image.size())
    painter = QPainter(result)
    painter.drawImage(0, 0, image)
    painter.end()
    return result


def safe_svg(data):
    if re.search(rb'<!\s*(?:DOCTYPE|ENTITY)|<\?\s*xml-stylesheet', data, re.I) or b'\x00' in data:
        raise ValueError('SVG must be static UTF-8 without external resources')
    try:
        root = ET.fromstring(data)
    except ET.ParseError as error:
        raise ValueError('Invalid SVG') from error
    if root.tag.rsplit('}', 1)[-1] != 'svg':
        raise ValueError('Invalid SVG root')
    for element in root.iter():
        tag = element.tag.rsplit('}', 1)[-1].lower()
        if tag in {'script', 'foreignobject', 'style', 'image', 'audio', 'video', 'iframe', 'set', 'discard'} or tag.startswith('animate'):
            raise ValueError('SVG scripts, stylesheets, embedded media and animation are unsupported')
        for name, value in element.attrib.items():
            attribute = name.rsplit('}', 1)[-1].lower()
            if (attribute.startswith('on') or attribute in {'base', 'src'} or
                    (attribute == 'href' and not re.fullmatch(r'#[\w.:-]+', value.strip())) or
                    re.search(r'[@\\]|url\s*\((?!\s*[\'"]?#[\w.:-]+[\'"]?\s*\))', value, re.I)):
                raise ValueError('SVG external resources are unsupported')


def read_page(filename, index, cap):
    suffix = Path(filename).suffix.lower()
    if suffix == '.pdf':
        document = QPdfDocument()
        try:
            error = document.load(str(filename))
            if error != QPdfDocument.Error.None_ or document.pageCount() < 1:
                raise ValueError(f'Unable to open PDF: {error.name}')
            count = document.pageCount()
            if index >= count:
                return Page(None, count)
            points = document.pagePointSize(index)
            return Page(on_white(document.render(index, size_for(points.width(), points.height(), cap))), count)
        finally:
            document.close()
    if suffix == '.svg':
        if index:
            return Page(None, 1)
        data = read_text_drawing(filename)
        safe_svg(data)
        renderer = QSvgRenderer(QByteArray(data))
        if not renderer.isValid():
            raise ValueError('Unable to render SVG')
        dimensions = renderer.defaultSize()
        image = blank(size_for(dimensions.width(), dimensions.height(), cap))
        painter = QPainter(image)
        painter.setRenderHint(QPainter.Antialiasing)
        renderer.render(painter, QRectF(image.rect()))
        painter.end()
        return Page(image, 1)
    if suffix not in FORMATS or suffix == '.dxf':
        raise ValueError('Unsupported format. Export as PDF for comparison.')
    reader = QImageReader(str(filename))
    reader.setAutoTransform(True)
    count = reader.imageCount()
    if count < 1:
        raise ValueError(reader.errorString())
    if index >= count:
        return Page(None, count)
    if index and not reader.jumpToImage(index):
        raise ValueError(reader.errorString())
    dimensions = reader.size()
    target = size_for(dimensions.width(), dimensions.height(), cap)
    reader.setScaledSize(target)
    image = reader.read()
    if not image.isNull() and max(image.width(), image.height()) != cap:
        image = image.scaled(cap, cap, Qt.KeepAspectRatio, Qt.SmoothTransformation)
    return Page(on_white(image), count)


def read_text_drawing(filename):
    with open(filename, 'rb') as stream:
        data = stream.read(TEXT_LIMIT + 1)
    if len(data) > TEXT_LIMIT:
        raise ValueError('SVG and DXF are limited to 16 MiB. Export as PDF for comparison.')
    return data


def read_pair(old, new, index, cap):
    from .drawing_dxf import read_dxf

    inputs = (old, new)
    geometries = [read_dxf(read_text_drawing(filename))
                  if not index and Path(filename).suffix.lower() == '.dxf' else None
                  for filename in inputs]
    bounds = None
    for geometry in geometries:
        if geometry is None:
            continue
        item = geometry.bounds()
        if bounds is None:
            bounds = item
        else:
            left, top = min(bounds.left(), item.left()), min(bounds.top(), item.top())
            bounds.setCoords(left, top, max(bounds.right(), item.right()), max(bounds.bottom(), item.bottom()))
    if bounds is not None:
        margin = 0.05 * max(bounds.width(), bounds.height())
        if margin <= 1e-10:
            raise ValueError('DXF has no measurable geometry')
        bounds.adjust(-margin, -margin, margin, margin)
    pages = []
    for filename, geometry in zip(inputs, geometries):
        if Path(filename).suffix.lower() != '.dxf':
            pages.append(read_page(filename, index, cap))
        elif index:
            pages.append(Page(None, 1))
        else:
            longest = max(bounds.width(), bounds.height(), 1e-8)
            image = blank(size_for(max(bounds.width(), longest / 64), max(bounds.height(), longest / 64), cap))
            geometry.paint(image, bounds)
            pages.append(Page(image, 1, tuple(sorted(geometry.unsupported))))
    return pages


def pixels(image):
    return np.frombuffer(image.constBits(), np.uint8).reshape(image.height(), image.bytesPerLine())[
        :, :image.width() * 3].reshape(image.height(), image.width(), 3)


def qimage(array):
    height, width, _ = array.shape
    data = np.ascontiguousarray(array)
    return QImage(data, width, height, data.strides[0], RGB).copy()


def alignment(old, new):
    a, b = np.any(old < 224, axis=2), np.any(new < 224, axis=2)
    if min(a.sum(), b.sum()) < 12:
        return 0, 0
    height, width = a.shape
    step = max(1, (max(height, width) + 383) // 384)
    padding = ((0, (-height) % step), (0, (-width) % step))
    small = [np.pad(mask, padding).reshape(-1, step, (width + step - 1) // step, step).sum(axis=(1, 3))
             for mask in (a, b)]
    h, w = small[0].shape
    shape = (2 * h, 2 * w)
    spectrum = [np.fft.rfft2(mask, s=shape, axes=(0, 1)) for mask in small]
    corr = np.fft.irfft2(spectrum[0] * spectrum[1].conj(), s=shape, axes=(0, 1))
    y, x = np.unravel_index(corr.argmax(), corr.shape)
    estimate = ((x if x < w else x - 2 * w) * step, (y if y < h else y - 2 * h) * step)
    if abs(estimate[0]) > width // 4 or abs(estimate[1]) > height // 4:
        return 0, 0
    original = np.count_nonzero(a ^ b)
    minimum, offset = original, (0, 0)
    total_ink = a.sum() + b.sum()
    for dy in range(estimate[1] - step, estimate[1] + step + 1):
        for dx in range(estimate[0] - step, estimate[0] + step + 1):
            if abs(dx) > width // 4 or abs(dy) > height // 4:
                continue
            x0, x1 = max(0, dx), min(width, width + dx)
            y0, y1 = max(0, dy), min(height, height + dy)
            aa, bb = a[y0:y1, x0:x1], b[y0-dy:y1-dy, x0-dx:x1-dx]
            # Account for ink moved out of the frame as well.
            score = total_ink - 2 * np.count_nonzero(aa & bb)
            if score < minimum:
                minimum, offset = score, (dx, dy)
    return offset if minimum <= original * 0.55 else (0, 0)


def components(mask, limit=32_000):
    parents, spans, previous = [], [], []

    def root(index):
        while parents[index] != index:
            parents[index] = parents[parents[index]]
            index = parents[index]
        return index

    for y, row in enumerate(mask):
        ends = np.flatnonzero(np.diff(row, prepend=False, append=False))
        current, cursor = [], 0
        for start, end in zip(ends[::2], ends[1::2]):
            index = len(parents)
            if index >= limit:
                return []
            parents.append(index)
            spans.append((int(start), y, int(end), index))
            current.append(spans[-1])
            while cursor < len(previous) and previous[cursor][2] < start:
                cursor += 1
            neighbor = cursor
            while neighbor < len(previous) and previous[neighbor][0] <= end:
                parents[root(previous[neighbor][3])] = root(index)
                neighbor += 1
        previous = current
    groups = defaultdict(list)
    for x, y, right, index in spans:
        groups[root(index)].append((x, y, right))
    return groups.values()


def boxes(mask):
    result = []
    for component in components(mask):
        x = min(row[0] for row in component)
        right = max(row[2] for row in component)
        top, bottom = component[0][1], component[-1][1] + 1
        result.append(((x, top, right - x, bottom - top), component))
    return result


def displacement(old, new):
    return tuple(math.floor(new[index] - old[index] + (new[index+2]-old[index+2])/2 + 0.5)
                 for index in (0, 1))


def motion(old, new):
    # Subpixel DXF positions can rasterize one pixel apart in size.
    # Compare the complete shapes with a one-pixel edge allowance and
    # accept only reciprocal, unique matches, including stationary shapes.
    drawings = []
    for image in (old, new):
        mask = np.any(image < 192, axis=2)
        candidates = []
        for box, runs in boxes(mask):
            x, y, width, height = box
            area = sum(right-left for left, _, right in runs)
            if 6 <= area and width <= 512 and height <= 512:
                shape = np.zeros((height + 3, width + 3), dtype=bool)
                for left, row, right in runs:
                    shape[row-y+1, left-x+1:right-x+1] = True
                candidates.append((box, shape, area))
            if len(candidates) > 1024:
                return []
        drawings.append(candidates)
    right_by_size = defaultdict(list)
    for index, (box, _, _) in enumerate(drawings[1]):
        right_by_size[box[2:]].append(index)

    def resembles(first, second):
        if abs(first[2] - second[2]) > max(4, max(first[2], second[2]) * 0.10):
            return False
        left, right = first[1], second[1]
        height, width = max(left.shape[0], right.shape[0]), max(left.shape[1], right.shape[1])
        left, right = (np.pad(shape, ((0, height-shape.shape[0]), (0, width-shape.shape[1])))
                       for shape in (left, right))
        if np.array_equal(left, right):
            return True
        if max(first[2], second[2]) < 30:
            return False
        for shape, other in ((left, right), (right, left)):
            allowed = np.logical_or.reduce([np.roll(other, (dy, dx), axis=(0, 1))
                                            for dx in (-1, 0, 1) for dy in (-1, 0, 1)])
            if np.count_nonzero(shape & ~allowed) > max(2, shape.sum() * 0.025):
                return False
        return True

    opposite = defaultdict(list)
    matches = defaultdict(list)
    comparisons = 0
    for index, first in enumerate(drawings[0]):
        width, height = first[0][2:]
        for x_delta in (-1, 0, 1):
            for y_delta in (-1, 0, 1):
                for candidate in right_by_size.get((width+x_delta, height+y_delta), ()):
                    comparisons += 1
                    if comparisons > 8192:
                        return []
                    if resembles(first, drawings[1][candidate]):
                        matches[index].append(candidate)
                        opposite[candidate].append(index)
    moves = []
    for index, candidates in matches.items():
        if len(candidates) == 1 and len(opposite[candidates[0]]) == 1:
            a, b = drawings[0][index][0], drawings[1][candidates[0]][0]
            if a[:2] != b[:2]:
                moves.append((a, b))
    return moves[:100]


def compare(old, new, index=0, tolerance=24, align=False, cap=CAP):
    if tolerance not in (0, 24, 72) or not 0 < cap <= CAP or index < 0:
        raise ValueError('Invalid comparison options')
    pages = read_pair(old, new, index, cap)
    images = [page.image for page in pages if page.image is not None]
    if not images:
        raise ValueError('Page does not exist')
    size = QSize(max(image.width() for image in images), max(image.height() for image in images))
    canvases = []
    for page in pages:
        image = blank(size)
        if page.image is not None:
            painter = QPainter(image)
            painter.drawImage(0, 0, page.image)
            painter.end()
        canvases.append(pixels(image).copy())
    a, b = canvases
    offset = alignment(a, b) if align and len(images) == 2 else (0, 0)
    if offset != (0, 0):
        height, width = a.shape[:2]
        shape = (height+abs(offset[1]), width+abs(offset[0]), 3)
        corrected = []
        for image, (dx, dy) in zip((a, b), ((max(0, -offset[0]), max(0, -offset[1])),
                                           (max(0, offset[0]), max(0, offset[1])))):
            canvas = np.full(shape, 255, dtype=np.uint8)
            canvas[dy:dy+height, dx:dx+width] = image
            corrected.append(canvas)
        a, b = corrected
    delta = b.astype(np.int16) - a
    changed = np.any(np.abs(delta) > tolerance, axis=2)
    brightness = delta.sum(axis=2)
    gray = 125 + a.sum(axis=2).astype(np.uint32) * 130 // 765
    result = np.repeat(gray.astype(np.uint8)[:, :, None], 3, axis=2)
    result[changed & (brightness > 0)] = (220, 34, 64)
    result[changed & (brightness < 0)] = (0, 148, 99)
    result[changed & (brightness == 0)] = (114, 61, 220)
    # Group close pixels on an 8 px grid for navigating dense edge differences.
    height, width = changed.shape
    small = np.pad(changed, ((0, (-height) % 8), (0, (-width) % 8))).reshape(
        (height + 7) // 8, 8, (width + 7) // 8, 8).any(axis=(1, 3))
    regions = [(x*8, y*8, min(w*8, width-x*8), min(h*8, height-y*8))
               for (x, y, w, h), _ in boxes(small)]
    return Comparison(qimage(a), qimage(b), qimage(result), regions,
                      motion(a, b) if len(images) == 2 else [], offset,
                      tuple(page.count for page in pages), tuple(sorted({item for page in pages for item in page.notices})))
