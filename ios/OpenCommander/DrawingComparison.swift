import Foundation
import CoreGraphics
import ImageIO
import Vision

/// One page at a time. Never rasterize at the untrusted dimensions of the input.
enum DrawingComparison {
    enum Failure: Error { case unreadable, locked, render, dxf, svg }
    struct Result {
        let original, revision, overlay: CGImage
        let pages: [Int]
        let sizes: [CGSize]
        let offset: CGPoint
        let changed: Int
        let moves: [DrawingMotion.Move]
        let regions: [CGRect]
        let page: Int
    }

    private struct Page {
        let count: Int
        var size: CGSize
        var world = CGRect.zero
        var drawing: DrawingDXF?
        var unit = "pixels"
        let pdf: CGPDFPage?
        let bitmap: CGImage?

        init(_ url: URL, number: Int, limit: Int) throws {
            guard url.isFileURL, (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
                throw Failure.unreadable
            }
            let ext = url.pathExtension.lowercased()
            if ext == "dxf" || ext == "svg" {
                count = 1
                pdf = nil
                unit = ext
                size = .zero
                guard number == 1 else { bitmap = nil; return }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let cap = 16 * 1024 * 1024
                guard let data = try file.read(upToCount: cap + 1), data.count <= cap else { throw Failure.unreadable }
                if ext == "dxf" {
                    drawing = try DrawingDXF(data)
                    bitmap = nil
                    return
                }
                #if targetEnvironment(macCatalyst)
                bitmap = DesktopBridge.shared?.renderDrawingSVG(data, limit: limit)
                #elseif os(macOS)
                bitmap = DrawingSVG.render(data, limit: limit)
                #else
                bitmap = nil
                #endif
                guard let bitmap else { throw Failure.svg }
                size = CGSize(width: bitmap.width, height: bitmap.height)
            } else if ext == "pdf" {
                unit = "points"
                guard let document = CGPDFDocument(url as CFURL) else { throw Failure.unreadable }
                guard document.isUnlocked else { throw Failure.locked }
                count = document.numberOfPages
                guard count > 0 else { throw Failure.unreadable }
                bitmap = nil
                pdf = document.page(at: number)
                if number > count { size = .zero; return }
                guard let pdf else { throw Failure.render }
                let box = pdf.getBoxRect(.cropBox)
                size = pdf.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
            } else {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw Failure.unreadable }
                count = (CGImageSourceGetType(source) as String?) == "public.tiff" ? CGImageSourceGetCount(source) : 1
                pdf = nil
                if number > count { size = .zero; bitmap = nil; return }
                guard let props = CGImageSourceCopyPropertiesAtIndex(source, number-1, nil) as? [CFString: Any],
                      let w = props[kCGImagePropertyPixelWidth] as? Int,
                      let h = props[kCGImagePropertyPixelHeight] as? Int else { throw Failure.unreadable }
                let rotated = (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
                size = CGSize(width: rotated ? h : w, height: rotated ? w : h)
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: limit]
                bitmap = CGImageSourceCreateThumbnailAtIndex(source, number-1, options as CFDictionary)
                guard bitmap != nil else { throw Failure.render }
            }
            guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1,
                  size.width <= 1e7, size.height <= 1e7 else { throw Failure.render }
        }

        func canvas(_ width: Int, _ height: Int) throws -> CGContext {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                    CGBitmapInfo.byteOrder32Big.rawValue) else { throw Failure.render }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            return ctx
        }

        func render(width: Int, height: Int, scale: CGFloat) throws -> CGContext {
            let ctx = try canvas(width, height)
            if let drawing {
                try drawing.render(ctx, world: world, scale: scale)
                return ctx
            }
            let rect = CGRect(x: 0, y: CGFloat(height) - size.height * scale,
                              width: size.width * scale, height: size.height * scale)
            if let pdf {
                ctx.clip(to: rect)
                // PDF fitting alone can leave small sheets at their native point size.
                // Scale the coordinate system explicitly, including rotated pages.
                ctx.translateBy(x: rect.minX, y: rect.minY)
                ctx.scaleBy(x: scale, y: scale)
                ctx.concatenate(pdf.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                        rotate: 0, preserveAspectRatio: true))
                ctx.drawPDFPage(pdf)
            } else if let bitmap {
                ctx.interpolationQuality = .high
                ctx.draw(bitmap, in: rect)
            }
            return ctx
        }
    }

    static func compare(_ old: URL, _ new: URL, page: Int, tolerance: Int, align: Bool,
                        limit: Int = 2048) throws -> Result {
        guard page >= 1, (64...4096).contains(limit) else { throw Failure.render }
        var a = try Page(old, number: page, limit: limit)
        try Task.checkCancellation()
        var b = try Page(new, number: page, limit: limit)
        if a.drawing != nil || b.drawing != nil {
            let extent = (a.drawing?.bounds ?? .null).union(b.drawing?.bounds ?? .null)
            let margin = max(extent.width,extent.height) * 0.05
            guard margin.isFinite, margin > 1e-10 else { throw Failure.dxf }
            let world = extent.insetBy(dx: -margin,dy: -margin)
            if a.drawing != nil { a.world = world; a.size = world.size }
            if b.drawing != nil { b.world = world; b.size = world.size }
        }
        let w = max(a.size.width, b.size.width), h = max(a.size.height, b.size.height)
        guard max(w, h) > 0 else { throw Failure.render }
        // Compare at a common scale within each unit system (points or pixels).
        let mixed = a.unit != b.unit && page <= min(a.count, b.count)
        let scale = CGFloat(limit) / max(w, h)
        let sa = mixed ? CGFloat(limit) / max(a.size.width, a.size.height) : scale
        let sb = mixed ? CGFloat(limit) / max(b.size.width, b.size.height) : scale
        var width = min(limit, Int(ceil(max(a.size.width * sa, b.size.width * sb))))
        var height = min(limit, Int(ceil(max(a.size.height * sa, b.size.height * sb))))
        var left = try a.render(width: width, height: height, scale: sa)
        try Task.checkCancellation()
        var right = try b.render(width: width, height: height, scale: sb)
        guard let first = left.makeImage(), let second = right.makeImage() else { throw Failure.render }
        var dx = 0, dy = 0
        if align && page <= min(a.count, b.count) {
            let request = VNTranslationalImageRegistrationRequest(targetedCGImage: first)
            try VNImageRequestHandler(cgImage: second).perform([request])
            guard let shift = request.results?.first?.alignmentTransform,
                  abs(shift.tx) < CGFloat(width) / 4, abs(shift.ty) < CGFloat(height) / 4 else {
                throw Failure.render
            }
            // Vision measures the revision relative to the original in bottom-left coordinates.
            dx = -Int(shift.tx.rounded())
            dy = Int(shift.ty.rounded())
        }
        // Include the whole translated sheet. Cropping to the original rectangle
        // could silently discard new lines in the margin of the revision.
        if dx != 0 || dy != 0 {
            width += abs(dx)
            height += abs(dy)
            left = try a.canvas(width, height)
            right = try b.canvas(width, height)
            left.draw(first, in: CGRect(x: max(-dx,0), y: max(dy,0), width: first.width, height: first.height))
            right.draw(second, in: CGRect(x: max(dx,0), y: max(-dy,0), width: second.width, height: second.height))
        }
        guard let alignedLeft = left.makeImage(), let alignedRight = right.makeImage() else { throw Failure.render }
        var moves = page <= min(a.count,b.count) ? try DrawingMotion.detect(left,right) : []
        guard let p = left.data?.assumingMemoryBound(to: UInt8.self),
              let q = right.data?.assumingMemoryBound(to: UInt8.self) else { throw Failure.render }
        let tile = max(8, limit / 80)
        let columns = (width + tile - 1) / tile
        var hits = Set<Int>()
        var changed = 0
        for y in 0..<height {
            try Task.checkCancellation()
            for x in 0..<width {
                let i = (y * width + x) * 4
                let r = Int(p[i]), g = Int(p[i+1]), b = Int(p[i+2])
                let rr = Int(q[i]), gg = Int(q[i+1]), bb = Int(q[i+2])
                if max(abs(r-rr), abs(g-gg), abs(b-bb)) > tolerance {
                    changed += 1
                    hits.insert((y / tile) * columns + x / tile)
                    if r+g+b < rr+gg+bb {
                        p[i] = 220; p[i+1] = 34; p[i+2] = 64
                    } else if r+g+b > rr+gg+bb {
                        p[i] = 0; p[i+1] = 148; p[i+2] = 99
                    } else {
                        p[i] = 114; p[i+1] = 61; p[i+2] = 220
                    }
                } else {
                    let gray = UInt8(125 + (r+g+b)*130/765)
                    p[i] = gray; p[i+1] = gray; p[i+2] = gray
                }
            }
        }
        if changed == 0 { moves.removeAll() }
        DrawingMotion.annotate(moves, on: left)
        guard let overlay = left.makeImage() else { throw Failure.render }
        var regions = [CGRect]()
        while let start = hits.popFirst() {
            var pending = [start], box = CGRect.null
            while let index = pending.popLast() {
                let x = index % columns, y = index / columns
                box = box.union(CGRect(x: x * tile, y: y * tile, width: tile, height: tile))
                for row in (y-1)...(y+1) {
                    for col in max(0,x-1)...min(columns-1,x+1) {
                        if let next = hits.remove(row * columns + col) { pending.append(next) }
                    }
                }
            }
            regions.append(box.intersection(CGRect(x: 0, y: 0, width: width, height: height)))
        }
        regions.sort { $0.minY == $1.minY ? $0.minX < $1.minX : $0.minY < $1.minY }
        return Result(original: alignedLeft, revision: alignedRight, overlay: overlay, pages: [a.count,b.count],
                      sizes: [a.size,b.size], offset: CGPoint(x: dx,y: dy), changed: changed,
                      moves: moves, regions: regions, page: page)
    }
}
