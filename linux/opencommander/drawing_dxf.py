"""Bounded ASCII DXF model space, projected to XY. No external references."""
import math
import numpy as np
from PySide6.QtCore import Qt, QPointF
from PySide6.QtGui import QPainterPath, QPen, QTransform, QPainter


def require(condition):
    if not condition:
        raise ValueError("DXF")


class Tags(list):
    def all(self, key):
        return [v for k, v in self if k == key]

    def get(self, key, default=None):
        return next((v for k, v in self if k == key), default)

    def f(self, key, default=None):
        n = float(self.get(key, default))
        require(math.isfinite(n) and abs(n) <= 1e12)
        return n

    def i(self, key, default=0):
        return int(self.get(key, default))

    def point(self, key=10):
        return complex(self.f(key), self.f(key+10))

    def split_at(self, code):
        positions = [i for i, (k, _) in enumerate(self) if k == code] + [len(self)]
        return [Tags(self[a:b]) for a, b in zip(positions, positions[1:])]


def arc(center, major, ratio, start, end, ccw=True):
    require(abs(major) > 0 and 0 < ratio <= 1)
    length = (end-start) % math.tau or math.tau
    angles = np.linspace(start, start+length, max(8, 4*math.ceil(length*24))+1)
    points = center + major*(np.cos(angles) + 1j*ratio*np.sin(angles))
    return points if ccw else points[::-1]


def spline(t, hatch=False):
    degree = t.i(94 if hatch else 71)
    xs, ys = t.all(10), t.all(20)
    count = len(xs)
    require(1 <= degree <= 16 and degree < count <= 4096 and count == len(ys))
    knots = np.array(t.all(40), float)
    w = np.array(t.all(42 if hatch else 41) or [1]*count, float)
    require(len(knots) == count+degree+1 and len(w) == count and (w > 0).all())
    require(t.i(95 if hatch else 72, len(knots)) == len(knots)
            and t.i(96 if hatch else 73, count) == count)
    ctrl = np.array([xs, ys, w], float).T
    ctrl[:, :2] *= w[:, None]
    require(np.isfinite(ctrl).all() and np.isfinite(knots).all() and (np.diff(knots) >= 0).all())
    spans = np.flatnonzero(np.diff(knots[degree:count+1]) > 0) + degree
    require(len(spans))
    # Evaluate homogeneous de Boor points independently on each non-empty knot interval.
    steps = max(6, min(128, 12000//len(spans)))
    i = np.repeat(spans, steps+1)
    u = knots[i]+(knots[i+1]-knots[i])*np.tile(np.linspace(0, 1, steps+1), len(spans))
    p = [ctrl[i-degree+j] for j in range(degree+1)]
    for level in range(1, degree+1):
        for j in range(degree, level-1, -1):
            lo = knots[i+j-degree]
            a = ((u-lo)/(knots[i+j-level+1]-lo))[:, None]
            p[j] = (1-a)*p[j-1]+a*p[j]
    x, y, z = p[-1].T
    return (x+1j*y)/z


def poly(vertices, closed):
    require(2 <= len(vertices) <= 100000)
    out = [vertices[0].point()]
    for a, b in zip(vertices, vertices[1:]+vertices[:int(closed)]):
        bulge = a.f(42, 0)
        x, y = a.point(), b.point()
        if bulge and x != y:
            center = (x+y)/2 + 1j*(y-x)*(1-bulge**2)/(4*bulge)
            out.extend(center+(x-center)*np.exp(1j*np.linspace(0, 4*math.atan(bulge), 65)[1:]))
        else:
            out.append(y)
        require(len(out) <= 400000)
    return out


def hatch_loops(t):
    loops = t.split_at(92)
    require(len(loops) == t.i(91) > 0)
    for loop in loops:
        if loop.i(92) & 2:
            vertices = loop.split_at(10)
            require(len(vertices) == loop.i(93))
            yield poly(vertices, loop.i(73) == 1)
        else:
            edges = loop.split_at(72)
            require(len(edges) == loop.i(93) > 0)
            points = []
            for e in edges:
                kind = e.i(72)
                if kind == 1:
                    points.extend([e.point(), e.point(11)])
                elif kind in (2, 3):
                    axis, ratio = (e.f(40), 1) if kind == 2 else (e.point(11), e.f(40))
                    points.extend(arc(e.point(), axis, ratio, math.radians(e.f(50)),
                                      math.radians(e.f(51)), bool(e.i(73))))
                elif kind == 4:
                    points.extend(spline(e, True))
                else:
                    raise ValueError('DXF hatch')
                require(len(points) < 500000)
            yield points


class Drawing:
    def __init__(self, data):
        require(len(data) <= 16*1024**2 and b'\0' not in data)
        lines = data.decode('utf-8-sig', 'replace').splitlines()
        require(len(lines) % 2 == 0 and len(lines) <= 1200000)
        groups = Tags((int(k), v.strip()) for k, v in zip(lines[::2], lines[1::2])).split_at(0)
        self.blocks, self.paths, self.remaining = {}, [], 500000
        section, entities, block = '', [], None
        for t in groups:
            kind = t.get(0)
            if kind == 'SECTION':
                section = t.get(2)
            elif kind == 'ENDSEC':
                section = ''
            elif section == 'BLOCKS':
                if kind == 'BLOCK':
                    block = []
                    self.blocks[t.get(2)] = (complex(t.f(10, 0), t.f(20, 0)), block)
                elif kind != 'ENDBLK' and block is not None:
                    block.append(t)
            elif section == 'ENTITIES' and not t.i(67):
                entities.append(t)
        self.expand(entities, lambda z: z, ())
        require(self.paths)
        self.bounds = self.paths[0][0].boundingRect()
        for path, _ in self.paths[1:]:
            self.bounds = self.bounds.united(path.boundingRect())

    def expand(self, entities, transform, stack):
        groups = iter(entities)
        for t in groups:
            self.remaining -= 1
            require(self.remaining > 0)
            kind = t.get(0)
            path = QPainterPath()

            def add(points, close=False):
                self.remaining -= len(points)
                require(self.remaining > 0 and len(points) >= 2)
                for i, z in enumerate(points):
                    p = transform(z)
                    require(abs(p) <= 1e14)
                    (path.lineTo if i else path.moveTo)(float(p.real), float(p.imag))
                if close:
                    path.closeSubpath()

            if kind == 'INSERT':
                name = t.get(2)
                require(name in self.blocks and name not in stack and len(stack) < 12)
                origin, children = self.blocks[name]
                cols, rows = t.i(70, 1), t.i(71, 1)
                require(0 < cols*rows <= 10000 and min(cols, rows) > 0 and children)
                rot = np.exp(1j*math.radians(t.f(50, 0)))
                sx, sy = t.f(41, 1), t.f(42, 1)
                for y in range(rows):
                    for x in range(cols):
                        offset = t.point()+rot*complex(x*t.f(44, 0), y*t.f(45, 0))

                        def instance(z):
                            z -= origin
                            return transform(offset+rot*complex(sx*z.real, sy*z.imag))

                        self.expand(children, instance, stack+(name,))
                continue
            if kind == 'LINE':
                add([t.point(), t.point(11)])
            elif kind in ('ARC', 'CIRCLE'):
                require(t.f(40) > 0)
                add(arc(t.point(), t.f(40), 1, math.radians(t.f(50, 0)), math.radians(t.f(51, 360))))
            elif kind == 'ELLIPSE':
                add(arc(t.point(), t.point(11), t.f(40), t.f(41, 0), t.f(42, math.tau)))
            elif kind == 'SPLINE':
                add(spline(t))
            elif kind == 'HATCH':
                for loop in hatch_loops(t):
                    add(loop, True)
            elif kind == 'LWPOLYLINE':
                add(poly(t.split_at(10), t.i(70) & 1))
            elif kind == 'POLYLINE':
                vertices = []
                for v in groups:
                    if v.get(0) == 'SEQEND':
                        break
                    require(v.get(0) == 'VERTEX')
                    vertices.append(v)
                else:
                    raise ValueError('DXF polyline')
                flags = t.i(70)
                if flags & 64:
                    pts = [v.point() for v in vertices if not v.i(71)]
                    for face in vertices:
                        ids = [face.i(k) for k in range(71, 75) if face.i(k)]
                        for a, b in zip(ids, ids[1:]+ids[:1]):
                            if a > 0:
                                add([pts[a-1], pts[abs(b)-1]])
                elif flags & 16:
                    m, n = t.i(71), t.i(72)
                    require(min(m, n) >= 2 and m*n == len(vertices))
                    pts = [v.point() for v in vertices]
                    for i in range(m):
                        add(pts[i*n:(i+1)*n], flags & 32)
                    for j in range(n):
                        add(pts[j::n], flags & 1)
                else:
                    add(poly(vertices, flags & 1))
            elif kind == '3DFACE':
                pts = [t.point(k) for k in (10, 11, 12)]
                pts.append(t.point(13) if t.get(13) else pts[-1])
                for i in range(4):
                    if not t.i(70) & (1 << i):
                        add([pts[i], pts[(i+1)%4]])
            else:
                raise ValueError('DXF '+str(kind))
            if not path.isEmpty():
                self.paths.append((path, kind == 'HATCH' and bool(t.i(70))))

    def paint(self, painter, world, scale):
        painter.setRenderHint(QPainter.Antialiasing)
        painter.setTransform(QTransform(scale, 0, 0, -scale, -world.left()*scale, world.bottom()*scale))
        painter.setPen(QPen(Qt.black, 1.45/scale))
        for path, fill in self.paths:
            painter.setBrush(Qt.black if fill else Qt.NoBrush)
            painter.drawPath(path)
