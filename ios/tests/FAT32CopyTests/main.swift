import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let mount = root.appendingPathComponent("mount")
let source = root.appendingPathComponent("input")
let dest = mount.appendingPathComponent("Kopie ü.txt")
let data = Data(repeating: 0x75, count: 2 * 1024 * 1024 + 17)
try data.write(to: source, options: .withoutOverwriting)
precondition(NASExclusiveCopy.usesPrivateExFATJournal(from: root, to: mount, move: false))
let stage = try NASExclusiveCopy.create(source: source, target: dest, journalParent: root, privateExFATJournal: true)
var transferred: Int64 = 0
let pause = try NASExclusiveCopy.resume(stage, control: { transferred > 0 ? .pause : .proceed },
                                        progress: { transferred = $0 })
precondition(pause == .paused && transferred > 0 && transferred < data.count)
let state = try NASExclusiveCopy.resume(stage)
let result = try Data(contentsOf: dest)
precondition(state == .completed && result == data)
print("PASS FAT32 exclusive copy, pause, resume and byte comparison")
do {
    _ = try NASExclusiveCopy.create(source: source, target: dest, journalParent: root, privateExFATJournal: true)
    fatalError("accepted existing FAT32 destination")
} catch NASExclusiveCopy.Failure.conflict {}
let unchanged = try Data(contentsOf: dest)
precondition(unchanged == data)
print("PASS FAT32 conflict preserves destination")
let folder = root.appendingPathComponent("source-folder")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
try data.write(to: folder.appendingPathComponent("test.txt"))
let target = mount.appendingPathComponent("folder")
let tree = try NASExclusiveCopy.create(source: folder, target: target, journalParent: root, privateExFATJournal: true)
let copied = try NASExclusiveCopy.resume(tree)
let child = try Data(contentsOf: target.appendingPathComponent("test.txt"))
precondition(copied == .completed && child == data)
print("PASS FAT32 directory and child readback")
