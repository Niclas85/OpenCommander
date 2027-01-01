import Foundation
import CoreGraphics

// The caller provides only private, staged input files. No user-defined output path.
let args = CommandLine.arguments
guard args.count == 7, let page = Int(args[3]), let threshold = Int(args[4]),
      [0,24,72].contains(threshold), page > 0 else { exit(2) }
func box(_ rect: CGRect) -> [CGFloat] { [rect.minX,rect.minY,rect.width,rect.height] }
do {
    let result = try DrawingComparison.compare(URL(fileURLWithPath: args[1]), URL(fileURLWithPath: args[2]),
        page: page, tolerance: threshold, align: args[5] == "1")
    let width = result.overlay.width, height = result.overlay.height
    if args[6] == "pdf" {
        var bounds = CGRect(x: 0, y: 0, width: width, height: height)
        guard let ctx = CGContext(URL(fileURLWithPath: "diff.pdf") as CFURL, mediaBox: &bounds, nil) else { exit(3) }
        ctx.beginPDFPage(nil)
        ctx.draw(result.overlay, in: bounds)
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setStrokeColor(red: 0, green: 0.3, blue: 0.95, alpha: 1)
        ctx.setLineWidth(2)
        for move in result.moves {
            let end = CGPoint(x: move.to.midX, y: move.to.midY)
            ctx.move(to: CGPoint(x: move.from.midX, y: move.from.midY))
            ctx.addLine(to: end)
            let angle = atan2(CGFloat(move.dy),CGFloat(move.dx))
            for turn in [-0.45,0.45] {
                ctx.move(to: end)
                ctx.addLine(to: CGPoint(x: end.x - 12*cos(angle+turn),y: end.y - 12*sin(angle+turn)))
            }
            ctx.strokePath()
        }
        ctx.endPDFPage()
        ctx.closePDF()
    }
    let output: [String:Any] = [
        "page":page, "pages":result.pages, "missingPage":result.pages.map { page > $0 },
        "width":width, "height":height, "offset":[result.offset.x,result.offset.y],
        "changedPixels":result.changed, "regionCount":result.regions.count,
        "regions":result.regions.prefix(100).map(box),
        "moveCount":result.moves.count, "moves":result.moves.prefix(100).map { move -> [String:Any] in
            ["from":box(move.from),"to":box(move.to),"dx":move.dx,"dy":move.dy]
        }
    ]
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: output))
} catch { exit(1) }
