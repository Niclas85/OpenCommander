import CoreGraphics
import Foundation

/// Conservative translation matches for isolated ink components. Repeated symbols
/// are ambiguous, so never pair them by nearest distance alone.
enum DrawingMotion {
    struct Move {
        let from, to: CGRect
        var dx: Int { Int((to.midX-from.midX).rounded()) }
        var dy: Int { Int((to.midY-from.midY).rounded()) }
    }
    private struct Shape {
        let box: CGRect
        let samples: [Int]
        let ink: Int
        let color: [Int]
        func matches(_ other: Shape) -> Bool {
            guard abs(box.width-other.box.width) <= 2, abs(box.height-other.box.height) <= 2,
                  abs(ink-other.ink) <= max(4,ink/10),
                  zip(color,other.color).allSatisfy({ abs($0-$1) <= 22 }) else { return false }
            var distance = 0
            for i in samples.indices {
                distance += abs(samples[i]-other.samples[i])
                if distance > ink/5 { return false }
            }
            return true
        }
    }

    private static func shapes(_ context: CGContext) throws -> [Shape] {
        let width = context.width, height = context.height
        guard let p = context.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        var mask = [UInt8](repeating: 0,count: width*height)
        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let i = y*width+x, j = i*4
                if min(p[j],p[j+1],p[j+2]) < 190 { mask[i] = 1 }
            }
        }
        var result = [Shape]()
        var pixels = [Int]()
        for i in mask.indices where mask[i] != 0 {
            try Task.checkCancellation()
            pixels.removeAll(keepingCapacity: true)
            pixels.append(i)
            mask[i] = 0
            var cursor = 0, x0 = width, y0 = height, x1 = 0, y1 = 0
            while cursor < pixels.count {
                if cursor % 8192 == 0 { try Task.checkCancellation() }
                let x = pixels[cursor] % width, y = pixels[cursor] / width
                cursor += 1
                x0 = min(x0,x); x1 = max(x1,x); y0 = min(y0,y); y1 = max(y1,y)
                for row in max(0,y-1)...min(height-1,y+1) {
                    for j in (row*width+max(0,x-1))...(row*width+min(width-1,x+1)) where mask[j] != 0 {
                        mask[j] = 0
                        pixels.append(j)
                    }
                }
            }
            let w = x1-x0+1, h = y1-y0+1
            guard pixels.count >= 20, max(w,h) >= 10, pixels.count < mask.count/3 else { continue }
            // Never truncate a candidate set and accidentally pair duplicates.
            if result.count >= 1024 { return [] }
            var signature = [Int](repeating: 0,count: 16*16)
            var color = [0,0,0]
            for j in pixels {
                signature[((j/width-y0)*16/h)*16+(j%width-x0)*16/w] += 1
                for c in 0..<3 { color[c] += Int(p[j*4+c]) }
            }
            result.append(Shape(box: CGRect(x:x0,y:y0,width:w,height:h),samples: signature,
                                ink: pixels.count,color: color.map { $0/pixels.count }))
        }
        return result
    }

    static func detect(_ old: CGContext, _ new: CGContext) throws -> [Move] {
        let a = try shapes(old)
        guard !a.isEmpty else { return [] }
        let b = try shapes(new)
        var moves = [Move]()
        for shape in a {
            try Task.checkCancellation()
            let candidates = b.filter { shape.matches($0) }
            guard candidates.count == 1, let target = candidates.first,
                  a.filter({ $0.matches(target) }).count == 1 else { continue }
            let move = Move(from: shape.box,to: target.box)
            if max(abs(move.dx),abs(move.dy)) >= 3 { moves.append(move) }
        }
        return moves
    }

    static func annotate(_ moves: [Move], on ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.concatenate(ctx.ctm.inverted())
        ctx.resetClip()
        ctx.translateBy(x: 0,y: CGFloat(ctx.height))
        ctx.scaleBy(x: 1,y: -1)
        let unit = max(1,CGFloat(max(ctx.width,ctx.height))/900)
        ctx.setStrokeColor(red: 0.05,green: 0.34,blue: 0.95,alpha: 0.95)
        ctx.setLineWidth(1.8*unit)
        ctx.setLineCap(.round)
        for move in moves {
            let a = CGPoint(x: move.from.midX,y: move.from.midY), b = CGPoint(x: move.to.midX,y: move.to.midY)
            let angle = atan2(b.y-a.y,b.x-a.x)
            let length = min(10*unit,hypot(b.x-a.x,b.y-a.y)*0.45)
            ctx.move(to: a); ctx.addLine(to: b)
            for theta in [angle-0.48,angle+0.48] {
                ctx.move(to: b)
                ctx.addLine(to: CGPoint(x: b.x-length*cos(theta),y: b.y-length*sin(theta)))
            }
            ctx.strokePath()
        }
    }
}
