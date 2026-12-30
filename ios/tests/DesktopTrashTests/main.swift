import Foundation
import Darwin
setbuf(stdout,nil)
let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
let external = CommandLine.arguments.last == "--trash"
precondition(external ? (root.path.hasPrefix("/private/tmp/OpenCommander-ExFATCopy-") ||
    root.path.hasPrefix("/private/tmp/OpenCommander-NTFS-Queue-")) : root.path.hasPrefix("/private/tmp/oc-trash."))
let target = external ? root.appendingPathComponent("mount") : root
if external {
    let mountID = try DesktopTrash.Identity.read(target), localID = try DesktopTrash.Identity.read(root)
    precondition(mountID.device != localID.device)
}
let fm = FileManager.default
let data = Data("OpenCommander test".utf8)
func reject(_ body: () throws -> Void) {
    do { try body(); fatalError("Expected refusal") } catch {}
}
let folder = root.appendingPathComponent("Grüsse")
let leaf = folder.appendingPathComponent("Datei.txt")
try fm.createDirectory(at: folder, withIntermediateDirectories: false)
try data.write(to: leaf)
let selected = try DesktopTrash.Selection(folder)
precondition(selected.bytes == data.count)
try Data("changed".utf8).write(to: leaf)
reject { try selected.remove() }
print("PASS changed child protected")
let hidden = folder.appendingPathComponent(".OpenCommanderUndo-" + UUID().uuidString)
try data.write(to: hidden)
reject { _ = try DesktopTrash.Selection(folder) }
try fm.removeItem(at:hidden)
print("PASS nested recovery data protected")
let outside = root.appendingPathComponent("outside")
try data.write(to:outside)
try fm.createSymbolicLink(at:folder.appendingPathComponent("link"),withDestinationURL:outside)
try DesktopTrash.Selection(folder).remove()
let intact = try Data(contentsOf:outside)
precondition(!fm.fileExists(atPath:folder.path) && intact == data)
print("PASS permanent folder removal leaves link target untouched")
try DesktopTrash.Selection(outside).remove()
let leftovers = try fm.contentsOfDirectory(atPath:root.path)
precondition(!leftovers.contains { $0.hasPrefix(".OpenCommander") })
print("PASS direct deletion without recovery copies")
let queue = DurableTransferQueue(directory:root.appendingPathComponent("queue"))
var jobs: [DurableTransferQueue.Job] = []
queue.changed = { list,_,_ in jobs = list }
for (system, purge) in [(false,false),(true,false),(false,true),(true,true)] {
    let source = target.appendingPathComponent("OpenCommander-Trash-Test-" + UUID().uuidString + ".txt")
    try data.write(to:source)
    queue.enqueueDeletion(source:source,toTrash:system,batchID:UUID(),centralized:true)
    let until = Date().addingTimeInterval(20)
    while !jobs.contains(where: { $0.source == source.path && [.completed,.failed].contains($0.state) }) && Date() < until {
        RunLoop.current.run(until:Date().addingTimeInterval(0.01))
    }
    guard let job = jobs.first(where: { $0.source == source.path }),job.state == .completed,
          let record = try DurableTransferQueue.completion(job) else {
        print("FAIL",jobs.last?.errorMessage ?? "queue"); exit(1)
    }
    precondition(job.staging?.contains("/.OpenCommanderTrash-") == true && !fm.fileExists(atPath:source.path))
    try DesktopTrash.validate(record)
    let storedID = try DesktopTrash.Identity.read(record.destination)
    let displayedSize = try DesktopTrash.measure(record.destination, device: storedID.device, protect: false, allocated: false)
    precondition(displayedSize == Int64(data.count), "Display logical size, not allocated blocks")
    var saved = job
    saved.historyCommitted = true
    if !system {
        let eligible = try DurableTransferQueue.emptyTrashStage(saved, remove:false)
        precondition(!eligible)
    }
    if purge {
        let selection = try DesktopTrash.Selection(record.destination, recovery:true)
        try selection.remove()
        try record.markTrashPurged()
        precondition(record.completed && !fm.fileExists(atPath:source.path) && !fm.fileExists(atPath:record.destination.path))
    } else {
        try record.undo(move:true)
        let restored = try Data(contentsOf:source)
        precondition(restored == data)
    }
    let stage = URL(fileURLWithPath:job.staging!)
    precondition(stage.lastPathComponent == ".OpenCommanderUndo-" + job.id.uuidString)
    let remaining = try fm.contentsOfDirectory(atPath:stage.appendingPathComponent("items").path)
    precondition(remaining.isEmpty)
    let thirdParty = stage.appendingPathComponent("unknown")
    try data.write(to:thirdParty)
    let refuseUnknown = try DurableTransferQueue.emptyTrashStage(saved, remove:true)
    precondition(!refuseUnknown && fm.fileExists(atPath:thirdParty.path))
    try fm.removeItem(at:thirdParty)
    let eligible = try DurableTransferQueue.emptyTrashStage(saved, remove:false)
    precondition(eligible && fm.fileExists(atPath:stage.path))
    let removed = try DurableTransferQueue.emptyTrashStage(saved, remove:true)
    precondition(removed && !fm.fileExists(atPath:stage.path))
    print("PASS trash",purge ? "purge" : "restore",system ? "macOS" : "private","and explicit cleanup")
}
