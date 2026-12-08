import CoreGraphics

let requested = CGRect(x: -2000, y: 1400, width: 1366, height: 768)
for resolution in [CGSize(width: 1366, height: 768), CGSize(width: 1920, height: 1080)] {
    for scale in [CGFloat(1), 1.5, 2] {
        let visible = CGRect(x: -1200, y: 40,
                             width: resolution.width / scale,
                             height: resolution.height / scale - 40)
        let minimum = CommanderMainWindowGeometry.minimumSize(within: visible)
        let fitted = CommanderMainWindowGeometry.fittedFrame(requested, within: visible)
        precondition(visible.contains(fitted), "The restored window extends beyond \(visible): \(fitted)")
        precondition(fitted.width >= minimum.width && fitted.height >= minimum.height)
        print("PASS window fits \(Int(resolution.width))×\(Int(resolution.height)) at \(Int(scale * 100))% logical scale")
    }
}

let normal = CGRect(x: 0, y: 0, width: 1710, height: 1040)
let current = CGRect(x: 40, y: 55, width: 1200, height: 720)
precondition(CommanderMainWindowGeometry.fittedFrame(current, within: normal) == current)
let tiny = CGRect(x: 40, y: 55, width: 300, height: 200)
let expanded = CommanderMainWindowGeometry.fittedFrame(tiny, within: normal)
precondition(expanded.origin == tiny.origin && expanded.size == CGSize(width: 900, height: 600))
print("PASS normal display retains its 900×600 minimum and restores already visible windows unchanged")
