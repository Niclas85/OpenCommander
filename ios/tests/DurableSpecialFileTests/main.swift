import Foundation
import Darwin
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let mode = CommandLine.arguments[2]
let source = root.appendingPathComponent("source")
let target = root.appendingPathComponent("target")
try Data("original content".utf8).write(to: source)
var fifo = source
var stage: URL?
if mode != "source" {
    stage = try DurableFileCopy.create(source: source, destination: target)
    if mode == "journal" { fifo = stage!.appendingPathComponent("journal.json") }
    if mode == "completed-target" {
        _ = try DurableFileCopy.resume(stage!)
        fifo = target
    }
}
try FileManager.default.moveItem(at: fifo, to: fifo.appendingPathExtension("retained"))
guard mkfifo(fifo.path, 0o600) == 0 else { fatalError("own fixture fifo") }
print("READY \(fifo.path)"); fflush(stdout)
do {
    if mode == "source" { _ = try DurableFileCopy.create(source: source, destination: target) }
    else if mode == "journal" { _ = try DurableFileCopy.inspect(stage!) }
    else { _ = try DurableFileCopy.resume(stage!) }
    fatalError("special file accepted")
} catch { print("REFUSED \((error as NSError).domain)") }
