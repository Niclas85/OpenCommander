"""Offline page rasterisation and change analysis. No GUI or external helpers."""
import math
from pathlib import Path
import re
import xml.etree.ElementTree as ET
from types import SimpleNamespace

import cv2
import numpy as np
from PySide6.QtCore import QRectF, QSize, Qt
from PySide6.QtGui import QImage, QImageReader, QPainter
from PySide6.QtPdf import QPdfDocument
from PySide6.QtSvg import QSvgRenderer

from .drawing_dxf import Drawing

LIMIT = 16*1024**2


def svg(data):
    # Parse exactly one UTF-8 representation, reject active content before Qt sees it.
    xml = data.decode('utf-8-sig')
    if re.search(r'<!DOCTYPE|<!ENTITY|<\?xml-stylesheet|\x00', xml, re.I):
        raise ValueError('SVG')
    root = ET.fromstring(xml)
    allowed = set('svg g defs path circle ellipse rect line polyline polygon title desc text tspan '
                  'linearGradient radialGradient stop clipPath'.split())
    if root.tag not in ('svg', '{http://www.w3.org/2000/svg}svg'):
        raise ValueError('SVG')
    for node in root.iter():
        if node.tag.split('}')[-1] not in allowed:
            raise ValueError('SVG')
        for k, v in node.attrib.items():
            key = k.split('}')[-1].lower()
            if (key.startswith('on') or key in ('href', 'src', 'base') or
                    re.search(r'@|\\|/\*|url\s*\((?!#[\w.-]+\))', v, re.I)):
                raise ValueError('SVG')
    renderer = QSvgRenderer()
    if re.search(r'<\?xml[^>]*encoding=[^>]*', xml, re.I) and not re.search(
            r'''<\?xml[^>]*encoding=['"]utf-8['"]''', xml, re.I):
        raise ValueError('SVG')
    if not renderer.load(xml.encode('utf-8')) or renderer.animated():
        raise ValueError('SVG')
    return renderer


class Page:
    def __init__(self, name, page):
        path = Path(name)
        from .filesystem import remote_location
        if remote_location(path):
            raise ValueError('Local files only')
        ext = path.suffix.lower()
        self.count, self.unit, self.size = 1, 'pixels', (0, 0)
        self.dxf = self.pdf = self.svg = self.image = None
        if getattr(path.stat(), 'st_file_attributes', 0) & 0x441000:
            raise ValueError('Offline')
        if ext == '.pdf':
            self.pdf = QPdfDocument(None)
            if self.pdf.load(str(path)) != QPdfDocument.Error.None_:
                raise ValueError('PDF')
            self.count = self.pdf.pageCount()
            self.unit = 'pt'
            self.index = page-1
            if page <= self.count:
                self.size = self.pdf.pagePointSize(self.index).toTuple()
        elif ext in ('.svg', '.dxf'):
            with path.open('rb') as f:
                data = f.read(LIMIT+1)
            if len(data) > LIMIT:
                raise ValueError('16 MiB')
            if ext == '.dxf':
                self.dxf = Drawing(data)
                self.unit = 'cad'
            else:
                self.svg = svg(data)
                self.size = self.svg.defaultSize().toTuple()
                self.unit = 'svg'
        elif ext in ('.png', '.jpg', '.jpeg', '.tiff', '.tif'):
            reader = QImageReader(str(path), ext[1:].encode())
            reader.setAutoTransform(True)
            if ext in ('.tiff', '.tif'):
                self.count = reader.imageCount()
            if page <= self.count:
                if page > 1 and not reader.jumpToImage(page-1):
                    raise ValueError('TIFF')
                self.image = reader.read()
                self.size = self.image.size().toTuple()
        else:
            raise ValueError('PDF')
        if page > self.count:
            self.size = (0, 0)
        elif not self.dxf and min(self.size) <= 0:
            raise ValueError('Format')

    def render(self, width, height, scale, world):
        canvas = QImage(width, height, QImage.Format_RGB32)
        canvas.fill(Qt.white)
        if min(self.size) > 0:
            size = QSize(*(max(1, round(n*scale)) for n in self.size))
            rect = QRectF(0, 0, size.width(), size.height())
            with QPainter(canvas) as painter:
                painter.setRenderHint(QPainter.SmoothPixmapTransform)
                if self.dxf:
                    self.dxf.paint(painter, world, scale)
                elif self.svg:
                    self.svg.render(painter, rect)
                else:
                    im = self.pdf.render(self.index, size) if self.pdf else self.image
                    if im.isNull():
                        raise ValueError('PDF')
                    painter.drawImage(rect, im)
        return cv2.cvtColor(np.frombuffer(canvas.constBits(), np.uint8).reshape(height, width, 4),
                            cv2.COLOR_BGRA2RGB)


def image(array):
    h, w, _ = array.shape
    return QImage(array.data, w, h, array.strides[0], QImage.Format_RGB888).copy()


def components(gray):
    mask = (gray < 160).astype(np.uint8)
    n, labels = cv2.connectedComponents(mask)
    if n > 1025:
        return []
    n, labels, stats, centers = cv2.connectedComponentsWithStats(mask)
    if n > 1025:
        return []
    result = []
    for k, (x, y, w, h, area) in enumerate(stats[1:], 1):
        if area >= 16 and min(w, h) >= 2:
            patch = (labels[y:y+h, x:x+w] == k).astype(np.float32)
            result.append((np.array([x+w/2, y+h/2]), int(w), int(h), cv2.resize(patch, (24, 24), interpolation=cv2.INTER_AREA)))
    return result


def movements(a, b):
    first, second = components(a), components(b)
    candidates = []
    for i, (_, w, h, sample) in enumerate(first):
        for j, (_, u, v, other) in enumerate(second):
            if abs(w-u) <= 1 and abs(h-v) <= 1 and cv2.norm(sample, other, cv2.NORM_L1) < 40:
                candidates.append((i, j))
                if len(candidates) > 4096:
                    return []
    from collections import Counter
    old, new = Counter(i for i, _ in candidates), Counter(j for _, j in candidates)
    moves = []
    for i, j in candidates:
        if old[i] == new[j] == 1:
            x, y = first[i][0]
            dx, dy = np.rint(second[j][0]-first[i][0]).astype(int)
            if max(abs(dx), abs(dy)) >= 2:
                moves.append((round(x), round(y), int(dx), int(dy)))
    return moves


def compare(old, new, page=1, tolerance=24, align=False, limit=2048):
    if page < 1 or not 1 <= limit <= 2048:
        raise ValueError('Page')
    pair = [Page(path, page) for path in (old, new)]
    counts = [p.count for p in pair]
    if page > max(counts):
        raise ValueError('Page')
    world = None
    for p in pair:
        if p.dxf and page == 1:
            world = p.dxf.bounds if world is None else world.united(p.dxf.bounds)
    if world is not None:
        margin = max(world.width(), world.height())*.05
        if margin < 1e-10:
            raise ValueError('DXF')
        world = world.adjusted(-margin, -margin, margin, margin)
        for p in pair:
            if p.dxf:
                p.size = world.size().toTuple()
    extent = max(max(p.size) for p in pair)
    scales = [limit/(max(p.size) if pair[0].unit != pair[1].unit and min(p.size) else extent) for p in pair]
    w, h = [min(limit, math.ceil(max(p.size[i]*s for p, s in zip(pair, scales)))) for i in (0, 1)]
    a, b = [p.render(w, h, s, world) for p, s in zip(pair, scales)]
    dx = dy = 0
    if align and page <= min(counts):
        gray = [cv2.cvtColor(im, cv2.COLOR_RGB2GRAY).astype(np.float32)-255 for im in (b, a)]
        shift, score = cv2.phaseCorrelate(*gray)
        if score > .15 and abs(shift[0]) < w/4 and abs(shift[1]) < h/4:
            dx, dy = map(round, shift)
            a, b = [cv2.copyMakeBorder(im, max(0, y), max(0, -y), max(0, x), max(0, -x),
                                       cv2.BORDER_CONSTANT, value=(255, 255, 255))
                    for im, x, y in [(a, -dx, -dy), (b, dx, dy)]]
    changed = cv2.absdiff(a, b).max(axis=2) > tolerance
    out = cv2.addWeighted(a, .29, b, .29, 107)
    delta = b.sum(axis=2, dtype=np.int16)-a.sum(axis=2, dtype=np.int16)
    out[changed & (delta > 0)] = (220, 34, 64)
    out[changed & (delta < 0)] = (0, 160, 86)
    out[changed & (delta == 0)] = (114, 61, 220)
    moves = []
    if changed.any() and page <= min(counts):
        moves = movements(*(cv2.cvtColor(im, cv2.COLOR_RGB2GRAY) for im in (a, b)))
        for x, y, u, v in moves:
            cv2.arrowedLine(out, (x, y), (x+u, y+v), (20, 108, 244), max(1, limit//600),
                            cv2.LINE_AA, tipLength=min(.4, limit/50/math.hypot(u, v)))
    tile = max(8, limit//80)
    mask = np.maximum.reduceat(np.maximum.reduceat(changed, np.arange(0, len(changed), tile), axis=0),
                               np.arange(0, changed.shape[1], tile), axis=1)
    stats = cv2.connectedComponentsWithStats(mask.astype(np.uint8))[2]
    return SimpleNamespace(old=image(a), new=image(b), overlay=image(out), pages=counts,
                           changed=int(changed.sum()), moves=moves, shift=(dx, dy),
                           regions=[QRectF(*(int(n)*tile for n in r[:4])) for r in stats[1:]])
