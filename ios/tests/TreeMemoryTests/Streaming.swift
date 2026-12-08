import Foundation
import Darwin

/// Verifies actual512MiB streaming reads without allocating512MiB of test data.
@main private struct StreamingMemoryAcceptance {
    static func main() throws {
        let prefix = "/private/tmp/OpenCommander-TreeMemory-"
        guard CommandLine.arguments.count == 2 else { fatalError("Owned UUID root required") }
        let argument = CommandLine.arguments[1]
        guard argument.hasPrefix(prefix), UUID(uuidString: String(argument.dropFirst(prefix.count))) != nil,
              let resolved = realpath(argument, nil) else { fatalError("Owned physical root required") }
        defer { free(resolved) }
        guard String(cString: resolved) == argument else { fatalError("Symlink fixture refused") }
        let file = URL(fileURLWithPath: argument).appendingPathComponent("Streaming512MiB.bin")
        let size: Int64 = 512 * 1024 * 1024
        let fd = open(file.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.EEXIST) }
        defer { close(fd) }
        let marker = Data("Owned512MiB streaming proof Grüße 日本語\n".utf8)
        guard ftruncate(fd, off_t(size)) == 0 else { throw POSIXError(.EIO) }
        try marker.withUnsafeBytes { data in
            guard pwrite(fd, data.baseAddress!, data.count, 0) == data.count,
                  pwrite(fd, data.baseAddress!, data.count, off_t(size - Int64(data.count))) == data.count else { throw POSIXError(.EIO) }
        }
        guard fsync(fd) == 0 else { throw POSIXError(.EIO) }
        var peak: UInt64 = 0
        func measure() throws {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            guard status == KERN_SUCCESS else { fatalError("Memory measurement unavailable") }
            peak = max(peak, info.phys_footprint)
            guard peak < 192 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        }
        var calls = 0
        var read: Int64 = 0
        let first = try autoreleasepool {
            try SafeFileOperations.snapshot(file, rootName: "owned-streaming-proof", contentOnly: true,
                progress: { value in calls += 1; read = value }, checkCancellation: measure)
        }
        guard calls >= 8192, read == size else { fatalError("Full512MiB stream was not read") }
        let second = try autoreleasepool {
            try SafeFileOperations.snapshot(file, rootName: "owned-streaming-proof", contentOnly: true, checkCancellation: measure)
        }
        guard first == second else { fatalError("Repeated streaming content proof changed") }
        print("PASS two full512MiB streaming snapshots,8192+ read checkpoints, unchanged content proof; peakMiB=\(peak / 1024 / 1024), below192MiB")
        print("RETAINED_OWNED_SPARSE_FILE \(file.path)")
    }
}
