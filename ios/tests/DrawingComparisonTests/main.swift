import Foundation
import CoreGraphics
import ImageIO

let root = URL(fileURLWithPath: CommandLine.arguments[1])
func pdf(_ name: String, revised: Bool, shift: CGPoint = .zero) -> URL {
    let url = root.appendingPathComponent(name + ".pdf")
    var box = CGRect(x: 0, y: 0, width: 640, height: 480)
    let doc = CGContext(url as CFURL, mediaBox: &box, nil)!
    for _ in 1...(revised ? 2 : 1) {
        doc.beginPDFPage(nil)
        doc.translateBy(x: shift.x, y: shift.y)
        doc.setStrokeColor(gray: 0.2, alpha: 1)
        doc.setLineWidth(3)
        doc.stroke(CGRect(x: 24,y: 24,width: 592,height: 432))
        doc.stroke(CGRect(x: 70,y: 112,width: 300,height: 280))
        doc.strokeEllipse(in: CGRect(x: 100,y: 150,width: 120,height: 120))
        doc.stroke(CGRect(x: 370,y: 112,width: 180,height: 152))
        doc.setFillColor(gray: 0, alpha: 1)
        doc.fill(CGRect(x: revised ? 450 : 120,y: 330,width: 80,height: 12))
        doc.endPDFPage()
    }
    doc.closePDF()
    return url
}
let old = pdf("A", revised: false), new = pdf("B", revised: true)
let shifted = pdf("C", revised: false, shift: CGPoint(x: 12,y: 8))
func compare(_ a: URL, _ b: URL, _ page: Int = 1, _ align: Bool = false, tolerance: Int = 8) throws -> DrawingComparison.Result {
    try DrawingComparison.compare(a,b,page: page,tolerance: tolerance,align: align,limit: 640)
}
func check(_ ok: Bool, _ message: String) {
    guard ok else { print("FAIL",message); exit(1) }
    print("PASS",message)
}
check(try compare(old,old).changed == 0,"identical PDF")
let enlarged = try DrawingComparison.compare(old,new,page: 1,tolerance: 8,align: false,limit: 1280)
check(enlarged.changed == 4 * 1920, "PDF scales to fill comparison raster")
let delta = try compare(old,new)
check(delta.regions.count == 2 && delta.changed == 1920,"two changes")
func rgb(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
    let data = image.dataProvider!.data!; defer { withExtendedLifetime(data) {} }
    let p = CFDataGetBytePtr(data)! + y*image.bytesPerRow + x*4
    return [p[0],p[1],p[2]]
}
check(rgb(delta.original,140,145) == [0,0,0] && rgb(delta.revision,140,145) == [255,255,255],"unmodified sources")
check(rgb(delta.overlay,140,145)[0] > 200 && rgb(delta.overlay,460,145)[1] > 120,"removed and added marks")
let extra = try compare(old,new,2)
check(extra.pages == [1,2] && extra.sizes[0] == .zero && extra.changed > 0,"missing page")
let png = root.appendingPathComponent("drawing.png")
let destination = CGImageDestinationCreateWithURL(png as CFURL,"public.png" as CFString,1,nil)!
CGImageDestinationAddImage(destination,delta.original,nil)
precondition(CGImageDestinationFinalize(destination))
check(try compare(png,old).changed == 0,"PNG and PDF")
let raw = try compare(old,shifted)
let aligned = try compare(old,shifted,1,true)
print("Alignment",aligned.offset,raw.changed,aligned.changed)
check(raw.changed > 0 && aligned.changed < raw.changed / 10,"translation registration")
do {
    _ = try compare(old,new,3)
    fatalError("page outside both documents")
} catch { print("PASS invalid page") }

func colour(_ name: String, _ r: CGFloat, _ g: CGFloat) -> URL {
    let url = root.appendingPathComponent(name + ".png")
    let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: r, green: g, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0,y: 0,width: 64,height: 64))
    let output = CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil)!
    CGImageDestinationAddImage(output,context.makeImage()!,nil)
    precondition(CGImageDestinationFinalize(output))
    return url
}
let red = colour("red",1,0), green = colour("green",0,1), dim = colour("dim",0.96,0)
let recoloured = try compare(red,green)
check(recoloured.changed == 640 * 640 && rgb(recoloured.overlay,20,20)[2] == 220,"colour-only change")
check(try compare(red,dim,tolerance: 0).changed > 0,"strict comparison")
check(try compare(red,dim,tolerance: 24).changed == 0,"tolerance")
let invalid = root.appendingPathComponent("invalid.png")
try Data("broken".utf8).write(to: invalid)
do {
    _ = try compare(old,invalid)
    fatalError("invalid bitmap accepted")
} catch { print("PASS unreadable file") }

check(delta.moves.count == 1 && delta.moves.first?.dx == 330 && delta.moves.first?.dy == 0,"PDF component moved right")
check(rgb(delta.overlay,300,144)[2] > rgb(delta.overlay,300,144)[0],"blue arrow")
for (ext,type) in [("jpg","public.jpeg"),("tiff","public.tiff"),("png","public.png")] {
    func save(_ name: String, _ primary: CGImage) -> URL {
        let url = root.appendingPathComponent(name+"."+ext)
        let dest = CGImageDestinationCreateWithURL(url as CFURL,type as CFString,ext == "tiff" ? 2 : 1,nil)!
        CGImageDestinationAddImage(dest,primary,nil)
        if ext == "tiff" { CGImageDestinationAddImage(dest,delta.original,nil) }
        precondition(CGImageDestinationFinalize(dest))
        return url
    }
    let a = save("First",delta.original), b = save("Second",delta.revision)
    check(try compare(a,a).changed == 0,ext+" identical")
    check(try compare(a,b).moves.first?.dx == 330,ext+" moved")
    if ext == "tiff" { check(try compare(a,b,2).changed == 0,"TIFF second page") }
}
func write(_ name: String,_ text: String) throws -> URL {
    let url = root.appendingPathComponent(name)
    try Data(text.utf8).write(to:url)
    return url
}
func svg(_ name: String,_ content: String) throws -> URL {
    try write(name+".svg","<svg xmlns='http://www.w3.org/2000/svg' width='640' height='480' viewBox='0 0 640 480'>"+content+"</svg>")
}
func rect(_ x:Int,_ y:Int,_ w:Int=50)->String {
    "<rect x='\(x)' y='\(y)' width='\(w)' height='30' fill='black'/>"
}
let sa = try svg("First",rect(30,30)+rect(200,260,90))
let sb = try svg("Second",rect(90,90)+rect(160,160,90))
let pair = try compare(sa,sb)
check(pair.moves.map(\.dx) == [60,-40] && pair.moves.map(\.dy) == [60,-100],"two independent SVG moves")
check(try compare(sa,svg("Edited",rect(100,30,70))).moves.isEmpty,"resized element")
check(try compare(sa,svg("Duplicate",rect(100,30)+rect(300,30))).moves.isEmpty,"ambiguous repeats")
do {
    _ = try compare(sa,svg("External","<image href='https://example.invalid/img.png'/>"))
    fatalError("external SVG accepted")
} catch DrawingComparison.Failure.svg { print("PASS external SVG blocked") }
func dxf(_ name:String,_ body:String) throws -> URL {
    try write(name+".dxf",("0 SECTION 2 ENTITIES "+body+" 0 ENDSEC 0 EOF ").replacingOccurrences(of:" ",with:"\r\n"))
}
let line = "0 LINE 10 0 20 0 11 100 21 0 "
let da = try dxf("First",line+"0 CIRCLE 10 20 20 25 40 10")
let db = try dxf("Second",line+"0 CIRCLE 10 70 20 25 40 10")
check(try compare(da,da).changed == 0,"DXF identical")
let cad = try compare(da,db)
print("DXF",cad.changed,cad.moves.map(\.dx))
check(cad.moves.count == 1 && cad.moves[0].dx == 291,"DXF shared scale")
do {
    _ = try compare(da,dxf("Unsupported","0 SPLINE"))
    fatalError("ignored invalid geometry")
} catch DrawingComparison.Failure.dxf { print("PASS unsupported geometry") }

func geometry(_ name: String, _ body: String) throws -> DrawingDXF {
    try DrawingDXF(Data(contentsOf:dxf(name,body)))
}
func rendered(_ drawing: DrawingDXF) throws -> CGImage {
    let ctx = CGContext(data:nil,width:200,height:200,bitsPerComponent:8,bytesPerRow:800,
                        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(gray:1,alpha:1)
    let box = CGRect(x:0,y:0,width:200,height:200)
    ctx.fill(box)
    try drawing.render(ctx,world:box,scale:1)
    return ctx.makeImage()!
}
func ink(_ image:CGImage,_ x:Int,_ y:Int) -> Bool { rgb(image,x,199-y)[0] < 220 }
let ellipse = "0 ELLIPSE 10 100 20 100 11 0 21 60 40 0.5"
let whole = try geometry("Ellipse",ellipse)
check(whole.bounds == CGRect(x:70,y:40,width:60,height:120),"rotated ellipse extents")
let arc = try rendered(geometry("Arc",ellipse+" 41 0 42 1.5707963267948966"))
check(ink(arc,78,142) && !ink(arc,121,142),"ellipse arc quadrant")
let spline = "0 SPLINE 70 4 71 2 72 6 73 3 40 0 40 0 40 0 40 1 40 1 40 1 10 100 20 0 10 100 20 100 10 0 20 100"
let rational = spline+" 41 1 41 0.7071067811865476 41 1"
let quarter = try rendered(geometry("NURBS",rational))
check(ink(quarter,70,70) && !ink(quarter,75,75),"rational NURBS quarter circle")
let quadratic = try rendered(geometry("Bezier",spline))
check(ink(quadratic,75,75) && !ink(quadratic,70,70),"unweighted quadratic midpoint")
let hatch = "0 HATCH 70 1 91 2 92 3 72 0 73 1 93 4 10 10 20 10 10 190 20 10 10 190 20 190 10 10 20 190 97 0 92 0 93 1 72 2 10 100 20 100 40 30 50 0 51 360 73 1 97 0"
let ring = try rendered(geometry("Solid",hatch))
check(ink(ring,30,30) && !ink(ring,100,100) && !ink(ring,2,2),"solid hatch with circular hole")
let outline = try rendered(geometry("Pattern",hatch.replacingOccurrences(of:"70 1 91",with:"70 0 91")))
check(!ink(outline,30,30) && ink(outline,130,100) && ink(outline,10,60),"pattern boundary and inner loop")
let block = "0 SECTION 2 BLOCKS 0 BLOCK 2 RING 10 0 20 0 0 CIRCLE 10 0 20 0 40 5 0 ENDBLK 0 ENDSEC 0 SECTION 2 ENTITIES 0 INSERT 2 RING 10 100 20 20 41 2 42 1 50 90 70 3 71 2 44 40 45 30 0 ENDSEC 0 EOF"
let arrayURL = try write("Array.dxf",block.replacingOccurrences(of:" ",with:"\n"))
let arrayImage = try rendered(DrawingDXF(Data(contentsOf:arrayURL)))
check([70,100].allSatisfy { x in [20,60,100].allSatisfy { y in ink(arrayImage,x+5,y) && ink(arrayImage,x,y+10) } },"rotated block array with unscaled spacing")
for bad in [spline+" 41 -1 41 1 41 1",ellipse+" 41 0 42 nan","0 HATCH 91 1 92 0 93 1 72 9","0 3DSOLID"] {
    do { _ = try geometry("Rejected",bad); fatalError("invalid geometry") }
    catch DrawingComparison.Failure.dxf { print("PASS rejected",bad.split(separator:" ")[1]) }
}
let corners = "10 20 20 20 11 120 21 20 12 120 22 120 13 20 23 120"
let face = try rendered(geometry("Face","0 3DFACE "+corners+" 70 1"))
check(!ink(face,70,70) && !ink(face,70,20) && ink(face,70,120),"3DFACE vertex order and hidden edge")
let grid = "0 VERTEX 10 20 20 20 0 VERTEX 10 20 20 120 0 VERTEX 10 120 20 20 0 VERTEX 10 120 20 120"
let net = try rendered(geometry("Mesh","0 POLYLINE 70 16 71 2 72 2 "+grid+" 0 SEQEND"))
check(ink(net,70,20) && ink(net,70,120) && ink(net,120,70) && !ink(net,70,70),"polygon mesh without diagonal")
let indexed = try rendered(geometry("Polyface","0 POLYLINE 70 64 "+grid+" 0 VERTEX 70 128 71 1 72 -3 73 4 74 2 0 SEQEND"))
check(ink(indexed,70,20) && !ink(indexed,120,70) && !ink(indexed,70,70),"indexed polyface with hidden edge")
let movingA = try dxf("ComplexA",line+ellipse)
let movingB = try dxf("ComplexB",line+ellipse.replacingOccurrences(of:"10 100",with:"10 150"))
let complexDelta = try compare(movingA,movingB)
check(complexDelta.changed > 0 && complexDelta.moves.first?.dx == 162,"moved ellipse recognition")
let curvedLoop = "0 HATCH 70 1 91 1 92 1 93 2 72 4 94 2 73 0 74 0 95 6 96 3 40 0 40 0 40 0 40 1 40 1 40 1 10 20 20 20 10 100 20 180 10 180 20 20 97 0 72 1 10 180 20 20 11 20 21 20 97 0"
let curved = try rendered(geometry("SplineHatch",curvedLoop))
check(ink(curved,100,90) && !ink(curved,100,110) && !ink(curved,25,90),"spline hatch edge joined to line")
let ellipticalLoop = "0 HATCH 70 1 91 1 92 1 93 1 72 3 10 100 20 100 11 0 21 60 40 0.5 50 0 51 360 73 0 97 0"
let elliptical = try rendered(geometry("EllipseHatch",ellipticalLoop))
check(ink(elliptical,100,150) && !ink(elliptical,150,100),"clockwise elliptical hatch")
