import AppKit

/// Render static, self-contained SVG in the native macOS renderer, without a web view.
enum DrawingSVG {
    static func render(_ data: Data, limit: Int) -> CGImage? {
        guard (64...4096).contains(limit), data.count <= 16*1024*1024,
              let source = String(data: data, encoding: .utf8), !source.contains("\0"),
              source.range(of: "<svg", options: .caseInsensitive) != nil,
              source.range(of: #"(?i)<!ENTITY|<!DOCTYPE|<script|<foreignObject|<image\b|@import|(?:href|src)\s*=\s*["']\s*(?!#)|url\(\s*["']?(?!#|["'])"#,
                           options: .regularExpression) == nil,
              let image = NSImage(data: data), image.size.width >= 1, image.size.height >= 1,
              image.size.width <= 1e7, image.size.height <= 1e7 else { return nil }
        let scale = CGFloat(limit) / max(image.size.width, image.size.height)
        let width = max(1, Int((image.size.width * scale).rounded()))
        let height = max(1, Int((image.size.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: CGRect(x: 0,y: 0,width: width,height: height), from: .zero, operation: .copy, fraction: 1)
        return ctx.makeImage()
    }
}
