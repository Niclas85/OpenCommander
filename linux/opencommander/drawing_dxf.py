"""Render the XY projection of exchange geometry in a shared coordinate frame."""
from dataclasses import dataclass
import io
import math

import ezdxf
from ezdxf import path
from ezdxf.math import Matrix44
from PySide6.QtCore import QPointF, Qt
from PySide6.QtGui import QBrush, QPainter, QPainterPath, QPen, QColor


@dataclass
class Shape:
    path: QPainterPath
    filled: bool = False


class DrawingGeometry:
    def __init__(self):
        self.shapes = []
        self.remaining = 300_000
        self.unsupported = set()

    def charge(self, amount=1):
        self.remaining -= amount
        if self.remaining < 0:
            raise ValueError('DXF geometry exceeds the rendering limit')

    def point(self, point, matrix):
        point = matrix.transform(point)
        if not all(math.isfinite(value) and abs(value) < 1e12 for value in (point.x, point.y)):
            raise ValueError('Invalid DXF coordinates')
        return QPointF(point.x, -point.y)

    def append(self, target, source, matrix):
        target.moveTo(self.point(source.start, matrix))
        for command in source.commands():
            self.charge()
            end = self.point(command.end, matrix)
            match type(command).__name__:
                case 'MoveTo':
                    target.moveTo(end)
                case 'LineTo':
                    target.lineTo(end)
                case 'Curve3To':
                    target.quadTo(self.point(command.ctrl, matrix), end)
                case 'Curve4To':
                    target.cubicTo(self.point(command.ctrl1, matrix), self.point(command.ctrl2, matrix), end)

    def edges(self, vertices, hidden, matrix):
        target = QPainterPath()
        for index, vertex in enumerate(vertices):
            self.charge()
            if not hidden & (1 << index):
                target.moveTo(self.point(vertex, matrix))
                target.lineTo(self.point(vertices[(index + 1) % len(vertices)], matrix))
        self.shapes.append(Shape(target))

    def entities(self, entities, matrix, ancestry=()):
        for entity in entities:
            self.charge()
            kind = entity.dxftype()
            if kind == 'INSERT':
                name = entity.dxf.name.casefold()
                block = entity.block()
                if block is None or name in ancestry or len(ancestry) >= 24:
                    raise ValueError('Invalid or recursive DXF block')
                self.charge(entity.mcount)
                for insert in entity.multi_insert() if entity.mcount > 1 else (entity,):
                    self.entities(block, insert.matrix44() @ matrix, (*ancestry, name))
            elif kind == '3DFACE':
                vertices = [entity.dxf.get(f'vtx{index}') for index in range(4)]
                self.edges(vertices, entity.dxf.invisible_edges, matrix)
            elif kind == 'POLYLINE' and entity.is_polygon_mesh:
                rows, columns = entity.dxf.m_count, entity.dxf.n_count
                if rows < 2 or columns < 2 or rows * columns != len(entity.vertices):
                    raise ValueError('Invalid DXF polygon mesh')
                self.charge(rows * columns)
                vertices = [vertex.dxf.location for vertex in entity.vertices]
                for row in range(rows):
                    for col in range(columns):
                        index = row * columns + col
                        for neighbor in (
                            row * columns + (col + 1) % columns
                            if col + 1 < columns or entity.dxf.flags & 32 else None,
                            ((row + 1) % rows) * columns + col
                            if row + 1 < rows or entity.dxf.flags & 1 else None,
                        ):
                            if neighbor is not None:
                                self.edges([vertices[index], vertices[neighbor]], 2, matrix)
            elif kind == 'POLYLINE' and entity.is_poly_face_mesh:
                vertices, faces = entity.cast().indexed_faces()
                for face in faces:
                    record = face.face_record
                    indices = [record.dxf.get(f'vtx{index}', 0) for index in range(4)]
                    indices = [index for index in indices if index]
                    if len(indices) < 3 or any(abs(index) > len(vertices) for index in indices):
                        raise ValueError('Invalid DXF polyface indices')
                    hidden = sum(1 << index for index, vertex in enumerate(indices) if vertex < 0)
                    self.edges([vertices[abs(index) - 1].dxf.location for index in indices], hidden, matrix)
            elif kind in {'HATCH', 'MPOLYGON'}:
                target = QPainterPath()
                target.setFillRule(Qt.OddEvenFill)
                for boundary in path.from_hatch(entity):
                    self.append(target, boundary, matrix)
                    target.closeSubpath()
                self.shapes.append(Shape(target, bool(entity.dxf.get('solid_fill', 1))))
            elif kind == 'SPLINE':
                degree = entity.dxf.degree
                if not 1 <= degree <= 16:
                    raise ValueError('Unsupported DXF spline degree')
                if not len(entity.control_points) or not len(entity.knots):
                    raise ValueError('DXF spline requires control points and knots')
                if any(not math.isfinite(value) or value <= 0 for value in entity.weights):
                    raise ValueError('Invalid DXF spline weights')
                if any(not math.isfinite(value) for value in entity.knots):
                    raise ValueError('Invalid DXF spline knots')
                spline = entity.construction_tool()
                segments = min(4096, max(48, spline.count * 12))
                self.charge(spline.count * degree + segments)
                target = QPainterPath()
                for index, vertex in enumerate(spline.approximate(segments)):
                    point = self.point(vertex, matrix)
                    if index:
                        target.lineTo(point)
                    else:
                        target.moveTo(point)
                self.shapes.append(Shape(target))
            elif kind in {'LINE', 'CIRCLE', 'ARC', 'ELLIPSE', 'LWPOLYLINE', 'POLYLINE', 'SOLID', 'TRACE'}:
                target = QPainterPath()
                if kind == 'ELLIPSE' and not all(math.isfinite(value) for value in
                                                  (entity.dxf.start_param, entity.dxf.end_param)):
                    raise ValueError('Invalid DXF ellipse angles')
                source = path.make_path(entity)
                self.append(target, source, matrix)
                self.shapes.append(Shape(target, kind in {'SOLID', 'TRACE'}))
            else:
                self.unsupported.add(kind)

    def bounds(self):
        bounds = None
        for shape in self.shapes:
            if shape.path.elementCount() > 1:
                item = shape.path.boundingRect()
                if bounds is None:
                    bounds = item
                else:
                    left, top = min(bounds.left(), item.left()), min(bounds.top(), item.top())
                    bounds.setCoords(left, top, max(bounds.right(), item.right()), max(bounds.bottom(), item.bottom()))
        return bounds

    def paint(self, image, bounds, margin=0):
        scale = min((image.width() - margin) / max(bounds.width(), 1e-9),
                    (image.height() - margin) / max(bounds.height(), 1e-9))
        painter = QPainter(image)
        painter.setRenderHint(QPainter.Antialiasing)
        painter.translate(image.width() / 2, image.height() / 2)
        painter.scale(scale, scale)
        painter.translate(-bounds.center())
        pen = QPen(QColor('black'), 1.25)
        pen.setCosmetic(True)
        painter.setPen(pen)
        for shape in self.shapes:
            painter.setBrush(QBrush(Qt.black) if shape.filled else QBrush())
            painter.drawPath(shape.path)
        painter.end()


def read_dxf(data):
    if data.startswith(b'AutoCAD Binary DXF') or b'\0' in data:
        raise ValueError('Only ASCII DXF is supported. Export as PDF for comparison.')
    try:
        document = ezdxf.read(io.StringIO(data.decode('utf-8-sig', errors='replace')))
        geometry = DrawingGeometry()
        geometry.entities(document.modelspace(), Matrix44())
    except (ezdxf.DXFError, ValueError, ArithmeticError, IndexError, AttributeError, TypeError) as error:
        raise ValueError(f'Unable to render DXF: {error}') from error
    if geometry.bounds() is None:
        raise ValueError('DXF has no supported XY geometry. Export as PDF for comparison.')
    return geometry
