import Foundation
import CoreGraphics
import CoreText

/// ASCII DXF model space. Both versions share the same world-to-pixel transform.
struct DrawingDXF {
    private typealias Pair = (code: Int, value: String)
    private struct Entity {
        let name: String
        var fields: [Pair] = []
        func string(_ code: Int) -> String? { fields.first { $0.code == code }?.value }
        func number(_ code: Int, _ fallback: CGFloat? = nil) throws -> CGFloat {
            if let s = string(code) { return try DrawingDXF.number(s) }
            guard let fallback else { throw DrawingComparison.Failure.dxf }
            return fallback
        }
        func point(_ code: Int = 10) throws -> CGPoint {
            try CGPoint(x: number(code), y: number(code + 10))
        }
    }
    private static func number(_ string: String) throws -> CGFloat {
        guard let value = Double(string), abs(value) < 1e12 else { throw DrawingComparison.Failure.dxf }
        return CGFloat(value)
    }
    private var paths: [(CGPath,CGPathDrawingMode)] = []
    private(set) var bounds = CGRect.null
    private var budget = 300_000
    private var blocks: [String: (CGPoint,[Entity])] = [:]

    init(_ data: Data) throws {
        guard let text = String(data: data,encoding: .utf8) ?? String(data: data,encoding: .windowsCP1252),
              !text.contains("\0") else { throw DrawingComparison.Failure.dxf }
        var entities = [Entity](), model = [Entity]()
        var iterator = text.split(omittingEmptySubsequences: false,whereSeparator: { $0.isNewline }).makeIterator()
        var count = 0
        while let raw = iterator.next() {
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty && iterator.next() == nil { break }
            guard let code = Int(key), let val = iterator.next(), count < 600_000 else { throw DrawingComparison.Failure.dxf }
            count += 1
            if count % 2048 == 0 { try Task.checkCancellation() }
            let value = val.trimmingCharacters(in: .whitespacesAndNewlines)
            if code == 0 { entities.append(Entity(name: value.uppercased())) }
            else if !entities.isEmpty { entities[entities.count-1].fields.append((code,value)) }
        }
        var section = "", block = ""
        guard entities.last?.name == "EOF" else { throw DrawingComparison.Failure.dxf }
        for e in entities {
            if e.name == "SECTION" { section = e.string(2) ?? ""; continue }
            if e.name == "ENDSEC" { section = ""; continue }
            if section == "ENTITIES" { model.append(e) }
            if section == "BLOCKS" {
                if e.name == "BLOCK" {
                    guard let key = e.string(2) else { throw DrawingComparison.Failure.dxf }
                    block = key.uppercased()
                    blocks[block] = (try e.point(),[])
                } else if e.name == "ENDBLK" { block = "" }
                else { blocks[block]?.1.append(e) }
            }
        }
        try append(model, transform: .identity, depth: 0)
        blocks.removeAll()
        guard !bounds.isNull, bounds.width.isFinite, bounds.height.isFinite else { throw DrawingComparison.Failure.dxf }
    }

    private static func polyline(_ points: [(CGPoint,CGFloat)], closed: Bool, into path: CGMutablePath) throws {
        var vertices = points
        guard vertices.count > 1 else { throw DrawingComparison.Failure.dxf }
        if closed { vertices.append(vertices[0]) }
        path.move(to: vertices[0].0)
        for i in 1..<vertices.count {
            let (a,bulge) = vertices[i-1], b = vertices[i].0
            if abs(bulge) < 1e-8 { path.addLine(to: b); continue }
            let k = (1-bulge*bulge)/(4*bulge)
            let center = CGPoint(x: (a.x+b.x)/2-(b.y-a.y)*k,y: (a.y+b.y)/2+(b.x-a.x)*k)
            let start = atan2(a.y-center.y,a.x-center.x)
            path.addArc(center: center,radius: hypot(a.y-center.y,a.x-center.x),startAngle: start,
                        endAngle: start+4*atan(bulge),clockwise: bulge < 0)
        }
    }

    private static func ellipse(_ e: Entity, into path: CGMutablePath, hatch: Bool = false) throws {
        let center = try e.point(), axis = try e.point(11), ratio = try e.number(40)
        guard hypot(axis.x,axis.y) > 0, ratio > 0, ratio <= 1 else { throw DrawingComparison.Failure.dxf }
        // ELLIPSE stores parameters in radians. Hatch edges use geometric angles in degrees.
        func parameter(_ degrees: CGFloat) -> CGFloat {
            let angle = degrees * .pi/180
            return atan2(sin(angle),ratio*cos(angle))
        }
        let start = try hatch ? parameter(e.number(50)) : e.number(41,0)
        let end = try hatch ? parameter(e.number(51)) : e.number(42,2 * .pi)
        let clockwise = try hatch && e.number(73,1) == 0
        let basis = CGAffineTransform(a: axis.x,b: axis.y,c: -axis.y*ratio,d: axis.x*ratio,tx: center.x,ty: center.y)
        let curve = CGMutablePath()
        var sweep = (end-start).truncatingRemainder(dividingBy: 2 * .pi)
        if sweep <= 1e-12 { sweep += 2 * .pi }
        curve.addRelativeArc(center: .zero,radius: 1,startAngle: clockwise ? start+sweep : start,
                             delta: clockwise ? -sweep : sweep)
        path.addPath(curve,transform: basis)
    }

    /// Evaluate a polynomial or rational B-spline in homogeneous coordinates.
    /// Sample each non-empty knot interval independently so sharp corners survive.
    private mutating func spline(_ e: Entity, into path: CGMutablePath) throws {
        func values(_ code: Int) throws -> [CGFloat] {
            try e.fields.filter { $0.code == code }.map { try Self.number($0.value) }
        }
        let degree = try Int(e.number(71))
        let knots = try values(40), xs = try values(10), ys = try values(20), weights = try values(41)
        let n = xs.count
        guard (1...16).contains(degree), n > degree, ys.count == n,
              knots.count == n+degree+1, knots[degree] < knots[n],
              zip(knots,knots.dropFirst()).allSatisfy({ $0 <= $1 }),
              weights.isEmpty || (weights.count == n && weights.allSatisfy({ $0 > 0 })),
              try e.number(72,CGFloat(knots.count)) == CGFloat(knots.count),
              try e.number(73,CGFloat(n)) == CGFloat(n) else { throw DrawingComparison.Failure.dxf }
        let controls = xs.indices.map { i -> (CGFloat,CGFloat,CGFloat) in
            let w = weights.isEmpty ? 1 : weights[i]
            return (xs[i]*w,ys[i]*w,w)
        }
        var lastSpan: Int?
        for span in degree..<n where knots[span+1] > knots[span] {
            try Task.checkCancellation()
            let steps = degree == 1 ? 1 : max(12,min(128,8192/n))
            budget -= (steps+1)*degree
            guard budget >= 0 else { throw DrawingComparison.Failure.dxf }
            for j in 0...steps {
                let u = j == steps ? knots[span+1] : knots[span]+(knots[span+1]-knots[span])*CGFloat(j)/CGFloat(steps)
                var work = Array(controls[(span-degree)...span])
                for r in 1...degree {
                    for k in stride(from: degree,through: r,by: -1) {
                        let i = span-degree+k
                        let t = (u-knots[i])/(knots[i+degree-r+1]-knots[i])
                        let a = work[k-1], b = work[k]
                        work[k] = ((1-t)*a.0+t*b.0,(1-t)*a.1+t*b.1,(1-t)*a.2+t*b.2)
                    }
                }
                let v = work[degree]
                let pt = CGPoint(x:v.0/v.2,y:v.1/v.2)
                guard pt.x.isFinite, pt.y.isFinite else { throw DrawingComparison.Failure.dxf }
                if j == 0 && span-(lastSpan ?? -1) > degree { path.move(to:pt) }
                else { path.addLine(to:pt) }
            }
            lastSpan = span
        }
        if try Int(e.number(70,0)) & 1 != 0 { path.closeSubpath() }
    }

    /// Boundary records use the same group codes for different fields depending
    /// on the edge type. Consume them in order, stopping before pattern data.
    private mutating func hatch(_ e: Entity, into path: CGMutablePath) throws {
        let failure = DrawingComparison.Failure.dxf
        guard var i = e.fields.firstIndex(where: { $0.code == 91 }) else { throw failure }
        func next(_ code: Int) -> Bool { i < e.fields.count && e.fields[i].code == code }
        func read(_ code: Int) throws -> CGFloat {
            guard next(code) else { throw failure }
            i += 1
            return try Self.number(e.fields[i-1].value)
        }
        func count(_ code: Int) throws -> Int {
            let v = try read(code)
            guard v >= 0, v <= CGFloat(e.fields.count), v.rounded() == v else { throw failure }
            return Int(v)
        }
        func point(_ code: Int) throws -> CGPoint {
            try CGPoint(x: read(code), y: read(code+10))
        }
        let loops = try count(91)
        guard loops > 0 else { throw failure }
        for _ in 0..<loops {
            try Task.checkCancellation()
            let flags = try Int(read(92))
            if flags & 2 != 0 {
                if next(72) { _ = try read(72) }
                guard try read(73) == 1 else { throw failure }
                var vertices = [(CGPoint,CGFloat)]()
                for _ in 0..<(try count(93)) {
                    let p = try point(10)
                    vertices.append((p,try next(42) ? read(42) : 0))
                }
                try Self.polyline(vertices,closed:true,into:path)
            } else {
                let edges = try count(93)
                guard edges > 0 else { throw failure }
                for j in 0..<edges {
                    let edge = CGMutablePath()
                    switch try read(72) {
                    case 1:
                        edge.move(to:try point(10))
                        edge.addLine(to:try point(11))
                    case 2,3:
                        let circular = try Self.number(e.fields[i-1].value) == 2
                        var arc = Entity(name:"ELLIPSE")
                        for code in circular ? [10,20,40,50,51,73] : [10,20,11,21,40,50,51,73] {
                            let value = try read(code)
                            if circular && code == 40 {
                                guard value > 0 else { throw failure }
                                arc.fields += [(11,String(describing:value)),(21,"0"),(40,"1")]
                            } else { arc.fields.append(e.fields[i-1]) }
                        }
                        try Self.ellipse(arc,into:edge,hatch:true)
                    case 4:
                        var curve = Entity(name:"SPLINE")
                        curve.fields.append((71,String(try count(94))))
                        _ = try read(73)
                        _ = try read(74)
                        let nk = try count(95), np = try count(96)
                        for _ in 0..<nk { _ = try read(40); curve.fields.append(e.fields[i-1]) }
                        for _ in 0..<np {
                            _ = try point(10)
                            curve.fields += e.fields[(i-2)..<i]
                            if next(42) { _ = try read(42); curve.fields.append((41,e.fields[i-1].value)) }
                        }
                        if next(97) {
                            let before = i
                            let nf = try count(97)
                            if next(11) || next(12) || next(13) || nf == 0 && (next(97) || next(72)) {
                                for _ in 0..<nf { _ = try point(11) }
                                if next(12) { _ = try point(12) }
                                if next(13) { _ = try point(13) }
                            } else { i = before }
                        }
                        try spline(curve,into:edge)
                    default: throw failure
                    }
                    // Join the edges into one subpath before applying the even-odd fill.
                    edge.applyWithBlock { item in
                        let p = item.pointee.points
                        switch item.pointee.type {
                        case .moveToPoint: if j == 0 { path.move(to:p[0]) } else { path.addLine(to:p[0]) }
                        case .addLineToPoint: path.addLine(to:p[0])
                        case .addQuadCurveToPoint: path.addQuadCurve(to:p[1],control:p[0])
                        case .addCurveToPoint: path.addCurve(to:p[2],control1:p[0],control2:p[1])
                        case .closeSubpath: path.closeSubpath()
                        @unknown default: break
                        }
                    }
                }
                path.closeSubpath()
            }
            if next(97) {
                let sources = try count(97)
                for _ in 0..<sources {
                    guard next(330) else { throw failure }
                    i += 1
                }
            }
        }
    }

    /// Orthographic XY projection. Negative vertex indices hide the outgoing edge.
    private static func face(_ points: [CGPoint], hidden: Int, into path: CGMutablePath) throws {
        guard (3...4).contains(points.count) else { throw DrawingComparison.Failure.dxf }
        for k in points.indices where hidden & (1 << k) == 0 {
            path.move(to:points[k])
            path.addLine(to:points[(k+1) % points.count])
        }
    }

    private static func mesh(_ e: Entity, vertices: ArraySlice<Entity>, into path: CGMutablePath) throws {
        let flags = try Int(e.number(70))
        var points = [CGPoint]()
        if flags & 64 != 0 {
            var faces = 0
            for vertex in vertices {
                if vertex.string(71) == nil {
                    points.append(try vertex.point())
                    continue
                }
                var polygon = [CGPoint](), hidden = 0
                for code in 71...74 {
                    let index = try Int(vertex.number(code,0))
                    if index == 0 { break }
                    guard abs(index) <= points.count else { throw DrawingComparison.Failure.dxf }
                    if index < 0 { hidden |= 1 << polygon.count }
                    polygon.append(points[abs(index)-1])
                }
                try face(polygon,hidden:hidden,into:path)
                faces += 1
            }
            guard faces > 0 else { throw DrawingComparison.Failure.dxf }
        } else {
            let m = try Int(e.number(71)), n = try Int(e.number(72))
            guard m > 1, n > 1, m <= vertices.count/n, m*n == vertices.count else {
                throw DrawingComparison.Failure.dxf
            }
            points = try vertices.map { try $0.point() }
            for i in 0..<m {
                for j in 0..<n {
                    let p = points[i*n+j]
                    if i+1 < m || flags & 1 != 0 {
                        path.move(to:p)
                        path.addLine(to:points[((i+1)%m)*n+j])
                    }
                    if j+1 < n || flags & 32 != 0 {
                        path.move(to:p)
                        path.addLine(to:points[i*n+(j+1)%n])
                    }
                }
            }
        }
    }

    private mutating func append(_ list: [Entity], transform: CGAffineTransform, depth: Int) throws {
        guard depth <= 12 else { throw DrawingComparison.Failure.dxf }
        var index = 0
        while index < list.count {
            try Task.checkCancellation()
            let e = list[index]
            index += 1
            budget -= e.fields.count + 1
            guard budget >= 0 else { throw DrawingComparison.Failure.dxf }
            if e.string(67) == "1" || e.string(60) == "1" { continue }
            guard try e.number(230,1) == 1 else { throw DrawingComparison.Failure.dxf }
            let path = CGMutablePath()
            var fill = false
            switch e.name {
            case "LINE":
                path.move(to: try e.point())
                path.addLine(to: try e.point(11))
            case "CIRCLE", "ARC":
                let center = try e.point(), radius = try e.number(40)
                guard radius > 0 else { throw DrawingComparison.Failure.dxf }
                if e.name == "CIRCLE" {
                    path.addEllipse(in: CGRect(x: center.x-radius,y: center.y-radius,width: radius*2,height: radius*2))
                } else {
                    path.addArc(center: center,radius: radius,startAngle: try e.number(50) * .pi/180,
                                endAngle: try e.number(51) * .pi/180,clockwise: false)
                }
            case "LWPOLYLINE", "POLYLINE":
                var vertices = [(CGPoint,CGFloat)]()
                if e.name == "POLYLINE" {
                    let first = index
                    while index < list.count, list[index].name == "VERTEX" {
                        budget -= list[index].fields.count+1
                        guard budget >= 0 else { throw DrawingComparison.Failure.dxf }
                        index += 1
                    }
                    guard index < list.count, list[index].name == "SEQEND" else { throw DrawingComparison.Failure.dxf }
                    let records = list[first..<index]
                    index += 1
                    if try Int(e.number(70,0)) & (16 | 64) != 0 {
                        try Self.mesh(e,vertices:records,into:path)
                        break
                    }
                    vertices = try records.map { (try $0.point(),try $0.number(42,0)) }
                } else {
                    var x: CGFloat?
                    for field in e.fields {
                        switch field.code {
                        case 10: x = try Self.number(field.value)
                        case 20:
                            guard let value = x else { throw DrawingComparison.Failure.dxf }
                            vertices.append((CGPoint(x: value,y: try Self.number(field.value)),0))
                            x = nil
                        case 42 where !vertices.isEmpty: vertices[vertices.count-1].1 = try Self.number(field.value)
                        default: break
                        }
                    }
                    guard try e.number(90,CGFloat(vertices.count)) == CGFloat(vertices.count) else { throw DrawingComparison.Failure.dxf }
                }
                try Self.polyline(vertices,closed: Int(e.number(70,0)) & 1 != 0,into: path)
            case "HATCH":
                try hatch(e,into:path)
                fill = try e.number(70,0) == 1
            case "ELLIPSE":
                try Self.ellipse(e,into: path)
            case "SPLINE":
                try spline(e,into: path)
            case "INSERT", "DIMENSION":
                guard let block = blocks[e.string(2)?.uppercased() ?? ""] else { throw DrawingComparison.Failure.dxf }
                if e.name == "DIMENSION" {
                    try append(block.1, transform: transform, depth: depth+1)
                    continue
                }
                let columns = try Int(e.number(70,1)), rows = try Int(e.number(71,1))
                guard columns > 0, rows > 0, columns <= budget/rows else { throw DrawingComparison.Failure.dxf }
                budget -= rows*columns
                let origin = try e.point(), dx = try e.number(44,0), dy = try e.number(45,0)
                let basis = try transform.translatedBy(x: origin.x,y: origin.y).rotated(by: e.number(50,0) * .pi/180)
                let sx = try e.number(41,1), sy = try e.number(42,1)
                for row in 0..<rows {
                    for col in 0..<columns {
                        let child = basis.translatedBy(x: CGFloat(col)*dx,y: CGFloat(row)*dy)
                            .scaledBy(x:sx,y:sy).translatedBy(x: -block.0.x,y: -block.0.y)
                        try append(block.1, transform: child, depth: depth+1)
                    }
                }
                continue
            case "TEXT","MTEXT","ATTRIB":
                let text = e.fields.filter { $0.code == 1 || $0.code == 3 }.map(\.value).joined()
                let height = try e.number(40)
                guard text.count <= 4096, height > 0 else { throw DrawingComparison.Failure.dxf }
                budget -= text.utf8.count
                let origin = try e.point()
                let font = CTFontCreateWithName("Helvetica" as CFString, 100, nil)
                let factor = height / CTFontGetCapHeight(font)
                let base = try CGAffineTransform(translationX: origin.x,y: origin.y).rotated(by: e.number(50,0) * .pi/180)
                    .scaledBy(x: factor,y: factor)
                for (lineIndex, line) in text.components(separatedBy: "\\P").enumerated() {
                    let string = NSAttributedString(string: line,attributes: [NSAttributedString.Key(kCTFontAttributeName as String):font])
                    for run in CTLineGetGlyphRuns(CTLineCreateWithAttributedString(string)) as! [CTRun] {
                        let attrs = CTRunGetAttributes(run) as NSDictionary
                        let face = attrs[kCTFontAttributeName] as! CTFont
                        for i in 0..<CTRunGetGlyphCount(run) {
                            var glyph = CGGlyph(), pt = CGPoint.zero
                            CTRunGetGlyphs(run,CFRange(location:i,length:1),&glyph)
                            CTRunGetPositions(run,CFRange(location:i,length:1),&pt)
                            if let outline = CTFontCreatePathForGlyph(face,glyph,nil) {
                                path.addPath(outline,transform: base.translatedBy(x: pt.x,y: pt.y-CGFloat(lineIndex)*125))
                            }
                        }
                    }
                }
                fill = true
            case "POINT":
                let p = try e.point()
                path.addEllipse(in: CGRect(x:p.x-0.1,y:p.y-0.1,width:0.2,height:0.2))
            case "3DFACE":
                let third = try e.point(12)
                let fourth = try e.string(13) == nil ? third : e.point(13)
                try Self.face([e.point(),e.point(11),third,fourth],hidden:Int(e.number(70,0)),into:path)
            case "SOLID","TRACE":
                path.move(to: try e.point())
                for i in [11,13,12] { path.addLine(to: try e.point(i)) }
                path.closeSubpath()
                fill = true
            case "SEQEND","ATTDEF": continue
            default: throw DrawingComparison.Failure.dxf
            }
            var t = transform
            guard let placed = path.copy(using: &t) else { throw DrawingComparison.Failure.dxf }
            if placed.isEmpty { continue }
            let box = placed.boundingBoxOfPath
            guard [box.minX,box.minY,box.maxX,box.maxY].allSatisfy({ abs($0) < 1e12 }) else { throw DrawingComparison.Failure.dxf }
            paths.append((placed,fill ? (e.name == "HATCH" ? .eoFill : .fill) : .stroke))
            bounds = bounds.union(box)
        }
    }

    func render(_ ctx: CGContext, world: CGRect, scale: CGFloat) throws {
        ctx.setStrokeColor(gray: 0,alpha: 1)
        ctx.setFillColor(gray: 0,alpha: 1)
        ctx.scaleBy(x: scale,y: scale)
        ctx.translateBy(x: -world.minX,y: -world.minY)
        ctx.setLineWidth(1.6/scale)
        for (path,mode) in paths {
            try Task.checkCancellation()
            ctx.addPath(path)
            ctx.drawPath(using: mode)
        }
    }
}
