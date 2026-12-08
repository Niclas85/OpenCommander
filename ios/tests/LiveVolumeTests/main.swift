import Foundation
import Darwin

// Explicit opt-in live-volume test. Only a newly created empty fixture directory
// may be supplied. Never format, remount, repair, or enumerate user directories.
let fm = FileManager.default
guard CommandLine.arguments.count == 2 else { fatalError("Pass an empty OpenCommander-LiveQA-* directory") }
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
guard root.path.hasPrefix("/Volumes/"), root.lastPathComponent.hasPrefix("OpenCommander-LiveQA-"),
      root.resolvingSymlinksInPath().path == root.path,
      try fm.contentsOfDirectory(atPath: root.path).isEmpty else { fatalError("Not an empty explicit live fixture") }
let local = URL(fileURLWithPath: "/private/tmp/OpenCommander-LiveQA-" + UUID().uuidString, isDirectory: true)
try fm.createDirectory(at: local, withIntermediateDirectories: false)
let bytes = Data((0..<(3 * 1024 * 1024 + 137)).map { UInt8($0 % 251) })
let source = local.appendingPathComponent("Grüsse 日本語.bin")
try bytes.write(to: source, options: .withoutOverwriting)
var failures = 0
func check(_ name: String, _ body: () throws -> Void) {
    do { try body(); print("PASS " + name) }
    catch { failures += 1; print("FAIL \(name): \(error)") }
    fflush(stdout)
}
func require(_ valid: Bool) throws { if !valid { throw CocoaError(.fileReadCorruptFile) } }
check("Foundation write/read, rename, overwrite, return copy") {
    let first = root.appendingPathComponent("Grüsse 日本語.bin")
    let renamed = root.appendingPathComponent("Renamed.bin")
    try fm.copyItem(at: source, to: first)
    try require(Data(contentsOf: first) == bytes)
    try fm.moveItem(at: first, to: renamed)
    let replacement = Data("OpenCommander synthetic replacement\n".utf8)
    try replacement.write(to: renamed)
    let returned = local.appendingPathComponent("Returned.bin")
    try fm.copyItem(at: renamed, to: returned)
    try require(Data(contentsOf: returned) == replacement)
}
check("Production durable copy pause/resume and byte-exact return") {
    let target = root.appendingPathComponent("Durable.bin")
    let stage = try DurableFileCopy.create(source: source, destination: target)
    var transferred: Int64 = 0
    let paused = try DurableFileCopy.resume(stage, control: { transferred > 0 ? .pause : .proceed },
        progress: { done, _ in transferred = done })
    try require(paused.state == .paused && !fm.fileExists(atPath: target.path))
    try require(DurableFileCopy.inspect(stage).state == .paused)
    try require(DurableFileCopy.resume(stage).state == .completed)
    try require(Data(contentsOf: target) == bytes)
    let returned = local.appendingPathComponent("Durable-return.bin")
    let reverse = try DurableFileCopy.create(source: target, destination: returned)
    try require(DurableFileCopy.resume(reverse).state == .completed)
    try require(Data(contentsOf: returned) == bytes)
}
check("Production tree copy, empty directory, hidden file and size") {
    let tree = local.appendingPathComponent("Tree")
    try fm.createDirectory(at: tree.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
    try Data("hidden".utf8).write(to: tree.appendingPathComponent("Nested/.hidden"))
    let target = root.appendingPathComponent("Tree")
    let stage = try DurableTreeTransfer.create(source: tree, destination: target, move: false, replace: false)
    try require(DurableTreeTransfer.resume(stage).state == .completed)
    try require(Data(contentsOf: target.appendingPathComponent("Nested/.hidden")) == Data("hidden".utf8))
    try require(fm.fileExists(atPath: target.appendingPathComponent("Nested/Empty").path))
    let report = BoundedFolderSize.report(at: target)
    try require(report.complete && report.bytes == 6)
}
var filesystem = statfs()
if statfs(root.path, &filesystem) == 0, NativeDirectoryContents.isSMB(filesystem) {
#if OPENCOMMANDER_NAS
    check("SMB typed Unicode path binds to the existing writable directory") {
        let name = "Ordnergrösse"
        let actual = root.appendingNativePath(name.decomposedStringWithCanonicalMapping, isDirectory: true)
        let typed = root.appendingNativePath(name, isDirectory: true)
        try fm.createDirectory(at: actual, withIntermediateDirectories: false)
        try require(NativeDirectoryContents.localBrowserChildren(of: root)?.contains {
            $0.path.utf8.elementsEqual(actual.path.utf8)
        } == true)
        let typedAlreadyResolves = FileDropDestination(typed) != nil
        let resolved = NativeDirectoryContents.browserPath(typed)
        let expected = typedAlreadyResolves ? typed : actual
        try require(resolved.path.utf8.elementsEqual(expected.path.utf8))
        try require(FileDropDestination(resolved)?.isCurrent == true)
        let absent = root.appendingNativePath("Fehlender Ordnergrösse", isDirectory: true)
        try require(NativeDirectoryContents.browserPath(absent).path.utf8.elementsEqual(absent.path.utf8))
        let output = resolved.appendingNativePath("Unicode-proof.bin")
        let stage = try NASExclusiveCopy.create(source: source, target: output, journalParent: resolved,
                                                requiredSMBEndpoints: (false, true))
        try require(NASExclusiveCopy.resume(stage) == .completed)
        try require(Data(contentsOf: output) == bytes)
        print("SMB Unicode fallback exercised: \(!typedAlreadyResolves)")
    }
#endif

    check("SMB listing and folder size distinguish ordinary dot-underscore files from companions") {
        let folder = root.appendingPathComponent("SizeEntries", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let entries = ["Pair": "pair", "._Pair": "ordinary sibling", "._Standalone": "ordinary standalone", "Metadata": "data"]
        for (name, contents) in entries {
            try Data(contents.utf8).write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
        }
        // AppleDouble header and one 32-byte Finder Info entry.
        var companion = Data([0, 5, 22, 7, 0, 2, 0, 0])
        companion.append(Data(repeating: 0, count: 16))
        companion.append(contentsOf: [0, 1, 0, 0, 0, 9, 0, 0, 0, 38, 0, 0, 0, 32])
        companion.append(Data(repeating: 0, count: 32))
        try companion.write(to: folder.appendingPathComponent("._Metadata"), options: .withoutOverwriting)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("Link"), withDestinationURL: root)

        let visible = try NativeDirectoryContents.localBrowserChildren(of: folder)
        try require(Set(visible?.map(\.lastPathComponent) ?? []) == Set(entries.keys).union(["Link"]))

        let report = BoundedFolderSize.report(at: folder)
        let expected = entries.values.reduce(0) { $0 + $1.utf8.count }
        try require(report.complete && report.bytes == Int64(expected) && report.files == entries.count && report.subfolders == 0)
    }
}
print("RETAINED_LIVE_FIXTURE \(root.path)")
// Diagnostic for the rejected Foundation fallback, not the product publisher.
// A failure here must never be treated as permission to install that fallback.
check("Foundation fallback rejects pre-existing file/directory collisions") {
    for directory in [false, true] {
        let prefix = directory ? "directory" : "file"
        let a = root.appendingPathComponent(prefix + "-collision-source")
        let b = root.appendingPathComponent(prefix + "-collision-target")
        if directory {
            try fm.createDirectory(at: a, withIntermediateDirectories: false)
            try fm.createDirectory(at: b, withIntermediateDirectories: false)
        } else {
            try Data("source".utf8).write(to: a)
            try Data("sentinel".utf8).write(to: b)
        }
        var refused = false
        do { try FileManager().moveItem(at: a, to: b) } catch { refused = true }
        try require(refused && fm.fileExists(atPath: a.path))
        if !directory { try require(Data(contentsOf: b) == Data("sentinel".utf8)) }
    }
}
check("Foundation fallback concurrent-publication safety gate") {
    for i in 0..<30 {
        let a = root.appendingPathComponent("race-\(i)-a"), b = root.appendingPathComponent("race-\(i)-b")
        let target = root.appendingPathComponent("race-\(i)-target")
        try Data("a".utf8).write(to: a); try Data("b".utf8).write(to: b)
        let group = DispatchGroup(), lock = NSLock()
        var successes = 0
        for source in [a, b] {
            group.enter()
            DispatchQueue.global().async {
                if (try? FileManager().moveItem(at: source, to: target)) != nil {
                    lock.lock(); successes += 1; lock.unlock()
                }
                group.leave()
            }
        }
        group.wait()
        print("RACE \(i) successes=\(successes) a=\(fm.fileExists(atPath: a.path)) b=\(fm.fileExists(atPath: b.path))")
        try require(successes == 1)
        let value = try Data(contentsOf: target)
        try require(value == Data("a".utf8) ? fm.fileExists(atPath: b.path) : fm.fileExists(atPath: a.path))
    }
}
print("RETAINED_LOCAL_FIXTURE \(local.path)")
exit(failures == 0 ? 0 : 1)
