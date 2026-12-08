import Foundation
import Darwin

private enum MemoryLimit: Error { case exceeded }
private let arguments = CommandLine.arguments
private let prefix = "/private/tmp/OpenCommander-TreeMemory-"
guard arguments.count == 3, ["--baseline", "--fixed"].contains(arguments[1]),
      arguments[2].hasPrefix(prefix), UUID(uuidString: String(arguments[2].dropFirst(prefix.count))) != nil,
      let physical = realpath(arguments[2], nil) else { fatalError("Owned physical UUID fixture required") }
private let root = URL(fileURLWithPath: String(cString: physical)); free(physical)
guard root.path == arguments[2] else { fatalError("Symlink fixture refused") }
private let fm = FileManager.default
private let source = root.appendingPathComponent("Source")
private let target = root.appendingPathComponent(arguments[1] == "--baseline" ? "Baseline" : "Fixed")
private let files = 12_000
private let payload = Data(repeating: 0x5a, count: 16384)
// Fixture construction is outside the measured worker pool.
try autoreleasepool {
    if !fm.fileExists(atPath: source.path) {
        guard try fm.contentsOfDirectory(atPath: root.path).isEmpty else { fatalError("Nonempty new fixture refused") }
        let available = try root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
        guard available >= 2 * 1024 * 1024 * 1024 else { fatalError("At least2GiB required; no test files created") }
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        for group in 0..<12 {
            let folder = source.appendingPathComponent("Grüsse-\(group)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            for item in 0..<1000 {
                try payload.write(to: folder.appendingPathComponent("File-\(item).bin"), options: .withoutOverwriting)
            }
        }
        try Data("12000 owned files,16384 bytes each\n".utf8).write(to: root.appendingPathComponent("SourceReady.txt"), options: .withoutOverwriting)
    }
}
guard fm.fileExists(atPath: root.appendingPathComponent("SourceReady.txt").path),
      !fm.fileExists(atPath: target.path) else { fatalError("Existing target or missing source proof") }
private var peak: UInt64 = 0
private var exceeded = false
private let ceiling: UInt64 = 512 * 1024 * 1024
private func sample() throws {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    guard status == KERN_SUCCESS else { fatalError("Memory measurement unavailable") }
    peak = max(peak, info.phys_footprint)
    if peak > ceiling { exceeded = true; throw MemoryLimit.exceeded }
}
private let started = Date()
private var outcome: DurableTreeTransfer.Result?
private var counts: (Int, Int) = (0, 0)
do {
    // Models a complete GCD worker item: temporary objects otherwise accumulate
    // inside this outer pool until the entire transaction returns.
    try autoreleasepool {
        let stage = try DurableTreeTransfer.create(source: source, destination: target,
            move: false, replace: false, check: sample)
        outcome = try DurableTreeTransfer.resume(stage, control: {
            do { try sample(); return .proceed } catch { return .pause }
        }, progress: { _, _ in try? sample() }, fileProgress: { counts = ($0, $1) })
    }
} catch MemoryLimit.exceeded {
    guard arguments[1] == "--baseline" else { throw MemoryLimit.exceeded }
}
print("MEASURED peakMiB=\(peak / 1024 / 1024) elapsed=\(Date().timeIntervalSince(started)) files=\(counts.0)/\(counts.1)")
if arguments[1] == "--baseline" {
    guard exceeded else { fatalError("Old baseline did not reproduce bounded memory failure; do not count as fixed evidence") }
    guard !fm.fileExists(atPath: target.path) else { fatalError("Memory-stopped baseline published a partial tree") }
    print("PASS old-source memory regression reproduced with512MiB ceiling; owned partial stage retained, original preserved")
} else {
    guard !exceeded, outcome?.state == .completed, counts.0 == files, counts.1 == files,
          outcome?.bytes == Int64(files * payload.count) else { fatalError("Fixed tree did not complete within bounded memory") }
    let original = try SafeFileOperations.snapshot(source, rootName: "owned-memory-fixture", contentOnly: true, checkCancellation: sample)
    let copied = try SafeFileOperations.snapshot(target, rootName: "owned-memory-fixture", contentOnly: true, checkCancellation: sample)
    guard original == copied else { fatalError("Full source/destination content proof differs") }
    print("PASS all12000 Unicode-path files copied and full recursive exact-content proof matches; memory below512MiB")
}
print("RETAINED_OWNED_FIXTURE \(root.path)")
