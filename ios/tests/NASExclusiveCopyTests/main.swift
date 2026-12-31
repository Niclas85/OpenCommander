import Foundation
import Darwin

let fm = FileManager.default
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--smb-roundtrip" {
    let share = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    guard NASExclusiveCopy.isSMB(share), share.lastPathComponent.hasPrefix("OpenCommander-LiveQA-"),
          try fm.contentsOfDirectory(atPath: share.path).isEmpty else { fatalError("Expected empty SMB fixture") }
    let local = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent("OpenCommander-NASExclusive-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: local, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let source = local.appendingPathComponent("Test.txt")
    let remote = share.appendingPathComponent("Test.txt")
    let returned = local.appendingPathComponent("Return.txt")
    let data = Data("SMB round trip".utf8)
    try data.write(to: source, options: .withoutOverwriting)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1700000000.25)], ofItemAtPath: source.path)
    for (from, to) in [(source, remote), (remote, returned)] {
        let privateCopy = NASExclusiveCopy.usesPrivateExFATJournal(from: from.deletingLastPathComponent(),
            to: to.deletingLastPathComponent(), move: false)
        precondition(privateCopy == (to == remote))
        let stage = try NASExclusiveCopy.create(source: from, target: to, journalParent: local,
            privateExFATJournal: privateCopy)
        guard try NASExclusiveCopy.resume(stage) == .completed, try Data(contentsOf: to) == data,
              try Data(contentsOf: from) == data else { fatalError("SMB transfer incomplete") }
    }
    for key in [FileAttributeKey.modificationDate, .creationDate] {
        let dates = try [source, returned].map { try fm.attributesOfItem(atPath: $0.path)[key] as? Date }
        precondition(dates[0] != nil && dates[0] == dates[1])
    }
    print("PASS SMB upload, download, content and dates")
    exit(0)
}
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--prepare-disconnect" {
    let mount = URL(fileURLWithPath: CommandLine.arguments[2])
    guard mount.path.hasPrefix("/private/tmp/OpenCommander-NASMount."), NASExclusiveCopy.isSMB(mount) else { fatalError("Not an isolated test mount") }
    let fixture = mount.appendingPathComponent("OpenCommander-LiveQA-Disconnect-" + UUID().uuidString)
    try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
    let source = URL(fileURLWithPath: "/private/tmp/OpenCommander-NetworkSource-" + UUID().uuidString)
    try Data(repeating: 47, count: 8 * 1024 * 1024).write(to: source, options: .withoutOverwriting)
    let journals = URL(fileURLWithPath: "/private/tmp/OpenCommander-NASExclusive-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: journals, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let stage = try NASExclusiveCopy.create(source: source, target: fixture.appendingPathComponent("payload.bin"), journalParent: journals)
    do { _ = try NASExclusiveCopy.resume(stage, fault: { if $0 == .wroteUncheckpointedBytes { throw POSIXError(.ENOTCONN) } }); exit(2) }
    catch { guard NASExclusiveCopy.isConnectionFailure(error) else { throw error } }
    print("DISCONNECT_STAGE \(stage.path)")
    print("DISCONNECT_SOURCE \(source.path)")
    print("DISCONNECT_TARGET \(fixture.appendingPathComponent("payload.bin").path)")
    exit(0)
}
if CommandLine.arguments.count == 3, ["--crash-owned", "--crash-move-owned"].contains(CommandLine.arguments[1]) {
    let stage = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let parent = stage.resolvingSymlinksInPath().deletingLastPathComponent()
    guard parent.deletingLastPathComponent() == URL(fileURLWithPath: "/private/tmp", isDirectory: true).resolvingSymlinksInPath(),
          parent.lastPathComponent.hasPrefix("OpenCommander-NASExclusive-"),
          stage.lastPathComponent.hasPrefix(".OpenCommanderExclusive-") else { fatalError("Not an isolated test journal") }
    let checkpoint: NASExclusiveCopy.Checkpoint = CommandLine.arguments[1] == "--crash-move-owned" ? .retainedSource : .wroteUncheckpointedBytes
    _ = try NASExclusiveCopy.resume(stage, fault: {
        if $0 == checkpoint { kill(getpid(), SIGKILL); _exit(99) }
    })
    exit(98)
}
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--resume" {
    let stage = URL(fileURLWithPath: CommandLine.arguments[2])
    guard stage.lastPathComponent.hasPrefix(".OpenCommanderExclusive-") else { fatalError("Not a test journal") }
    do { guard try NASExclusiveCopy.resume(stage) == .completed else { exit(2) } }
    catch { print("REFUSED resume: \(error)"); exit(1) }
    print("PASS new-process resume")
    exit(0)
}
guard (2...3).contains(CommandLine.arguments.count) else { fatalError("Pass empty, own fixture directory and optional NTFS source fixture") }
let targetRoot = URL(fileURLWithPath: CommandLine.arguments[1])
let targetMount = targetRoot.deletingLastPathComponent()
let isolatedSMB = targetMount.deletingLastPathComponent().path == "/private/tmp" &&
    ["OpenCommander-NASMount.", "OpenCommander-SMBReconnect-r2158."].contains {
        targetMount.lastPathComponent.hasPrefix($0)
    } && NASExclusiveCopy.smbMountRoot(at: targetRoot) == targetMount.path
guard targetRoot.lastPathComponent.hasPrefix("OpenCommander-LiveQA-"),
      targetRoot.path.hasPrefix("/Volumes/") || isolatedSMB,
      (try fm.attributesOfItem(atPath: targetRoot.path)[.type] as? FileAttributeType) == .typeDirectory,
      try fm.contentsOfDirectory(atPath: targetRoot.path).isEmpty else { fatalError("Unsafe fixture") }
let local = URL(fileURLWithPath: "/private/tmp/OpenCommander-NASExclusive-" + UUID().uuidString, isDirectory: true)
try fm.createDirectory(at: local, withIntermediateDirectories: false)
let sourceParent = CommandLine.arguments.count == 3 ? URL(fileURLWithPath: CommandLine.arguments[2]) : local
if sourceParent != local {
    let isolatedRoot = sourceParent.deletingLastPathComponent().deletingLastPathComponent()
    let isolatedImage = try (isolatedRoot.path.hasPrefix("/private/tmp/OpenCommander-NTFSSMB-") ||
                             isolatedRoot.path.hasPrefix("/tmp/OpenCommander-NTFSSMB-")) &&
        (try VolumeIdentity.token(at: sourceParent))?.hasPrefix("ntfs:") == true
    guard sourceParent.path.hasPrefix("/Volumes/") || isolatedImage,
          sourceParent.lastPathComponent.hasPrefix("OpenCommander-LiveQA-"),
          try fm.contentsOfDirectory(atPath: sourceParent.path).isEmpty else { fatalError("Unsafe source fixture") }
}
let source = sourceParent.appendingPathComponent("Source")
try fm.createDirectory(at: source.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
let bytes = Data((0..<(3 * 1024 * 1024 + 17)).map { UInt8($0 % 251) })
try bytes.write(to: source.appendingPathComponent("Grüsse 日本語.bin"))
try Data("hidden".utf8).write(to: source.appendingPathComponent("Nested/.hidden"))
var failures = 0
func check(_ name: String, _ body: () throws -> Void) {
    do { try body(); print("PASS " + name) } catch { failures += 1; print("FAIL \(name): \(error)") }
    fflush(stdout)
}
func require(_ condition: Bool) throws { if !condition { throw CocoaError(.fileReadCorruptFile) } }

check("SMB deletion Undo binds the restore plan and resumed journal to the verified History contents") {
    let fixture = targetRoot.appendingPathComponent("Restore inventory", isDirectory: true)
    try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: fixture) }
    let original = fixture.appendingPathComponent("Original", isDirectory: true)
    let id = UUID()
    let items = fixture.appendingPathComponent(".OpenCommanderUndo-" + id.uuidString, isDirectory: true)
        .appendingPathComponent("items", isDirectory: true)
    let recovery = items.appendingPathComponent("Original", isDirectory: true)
    let payload = recovery.appendingPathComponent("Prüfung.txt")
    let expected = Data("sealed contents".utf8)
    let changed = Data("sealed contentX".utf8)
    try require(expected.count == changed.count)
    try fm.createDirectory(at: recovery.appendingPathComponent("Empty"), withIntermediateDirectories: true,
                           attributes: [.posixPermissions: 0o700])
    try expected.write(to: payload)
    let first = FileUndoRecord(source: original, destination: recovery, replacedBackup: nil,
                               deletionBatchID: id, deletionToSystemTrash: false)
    var inventory: [String: Data] = [:]
    try first.verifyUnchangedDestination(verifiedEntry: { inventory[$0] = $1 })
    try require(inventory.count == 3 && inventory[""] == Data() && inventory["Empty"] == Data())
    try changed.write(to: payload)
    do {
        _ = try NASExclusiveCopy.create(source: recovery, target: original, journalParent: items,
                                        verifiedSourceInventory: inventory)
        throw CocoaError(.fileWriteUnknown)
    } catch NASExclusiveCopy.Failure.changedSource {}
    try require(!fm.fileExists(atPath: original.path) && fm.contentsOfDirectory(atPath: items.path) == ["Original"])

    // An older version could persist a plan from a different read than the
    // History proof. Reopen such a journal while the retained source is exact.
    let oldStage = try NASExclusiveCopy.create(source: recovery, target: original, journalParent: items)
    try expected.write(to: payload)
    let record = FileUndoRecord(source: original, destination: recovery, replacedBackup: nil,
                                deletionBatchID: id, deletionToSystemTrash: false)
    let data = try JSONEncoder().encode(record)
    var saved = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    saved["nasMoveRestoreStage"] = oldStage.path
    let obsolete = try JSONDecoder().decode(FileUndoRecord.self, from: JSONSerialization.data(withJSONObject: saved))
    do {
        try obsolete.undo(move: true)
        throw CocoaError(.fileWriteUnknown)
    } catch NASExclusiveCopy.Failure.changedSource {}
    try require(!obsolete.completed && !fm.fileExists(atPath: original.path) && Data(contentsOf: payload) == expected)
    try require(!fm.fileExists(atPath: oldStage.appendingPathComponent("exclusive-progress-v1.bin").path))

    try record.undo(move: true)
    try require(record.completed && Data(contentsOf: original.appendingPathComponent("Prüfung.txt")) == expected &&
                fm.contentsOfDirectory(atPath: original.appendingPathComponent("Empty").path).isEmpty &&
                Data(contentsOf: payload) == expected)
}

check("SMB deletion Undo repairs only an unwritten legacy digest and reopens the same staged restoration") {
    let fixture = targetRoot.appendingPathComponent("Restore partial inventory", isDirectory: true)
    try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: fixture) }
    let id = UUID()
    let original = fixture.appendingPathComponent("Original", isDirectory: true)
    let items = fixture.appendingPathComponent(".OpenCommanderUndo-" + id.uuidString, isDirectory: true)
        .appendingPathComponent("items", isDirectory: true)
    let recovery = items.appendingPathComponent("Original", isDirectory: true)
    try fm.createDirectory(at: recovery, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let previous = Data("previously restored contents".utf8)
    let expected = Data("sealed contents".utf8)
    let changed = Data("sealed contentX".utf8)
    let remaining = recovery.appendingPathComponent("Z.txt")
    let firstTarget = original.appendingPathComponent("A.txt")
    let nextTarget = original.appendingPathComponent("Z.txt")
    try previous.write(to: recovery.appendingPathComponent("A.txt"))
    try changed.write(to: remaining)
    let stage = try NASExclusiveCopy.create(source: recovery, target: original, journalParent: items)
    var shouldPause = false
    try require(NASExclusiveCopy.resume(stage, control: { shouldPause ? .pause : .proceed }, fileProgress: { done, _ in
        shouldPause = done == 1
    }) == .paused)
    let progressLog = stage.appendingPathComponent("exclusive-progress-v1.bin")
    let base = try Data(contentsOf: stage.appendingPathComponent("exclusive.json"))
    let prefix = try Data(contentsOf: progressLog)
    let targetInode = try fm.attributesOfItem(atPath: firstTarget.path)[.systemFileNumber] as? NSNumber
    try require(targetInode != nil && Data(contentsOf: firstTarget) == previous && !fm.fileExists(atPath: nextTarget.path))

    try expected.write(to: remaining)
    let record = FileUndoRecord(source: original, destination: recovery, replacedBackup: nil,
                                deletionBatchID: id, deletionToSystemTrash: false)
    var saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
    saved["nasMoveRestoreStage"] = stage.path
    let savedHistory = try JSONSerialization.data(withJSONObject: saved)
    func reopen() throws -> FileUndoRecord { try JSONDecoder().decode(FileUndoRecord.self, from: savedHistory) }
    var proof: [String: Data] = [:]
    try record.verifyUnchangedDestination(verifiedEntry: { proof[$0] = $1 })

    let sentinel = Data("unrelated target".utf8)
    try sentinel.write(to: nextTarget, options: .withoutOverwriting)
    do {
        try reopen().undo(move: true)
        throw CocoaError(.fileWriteUnknown)
    } catch NASExclusiveCopy.Failure.changedTarget {}
    try require(Data(contentsOf: nextTarget) == sentinel && Data(contentsOf: progressLog) == prefix)
    try fm.removeItem(at: nextTarget)

    // Interrupt after the durable repair but before any new payload is written.
    do {
        _ = try NASExclusiveCopy.resume(stage, fault: { checkpoint in
            if checkpoint == .verifiedExistingBytes { throw CocoaError(.userCancelled) }
        }, privateSMBDeletion: (recovery, original, proof))
        throw CocoaError(.fileWriteUnknown)
    } catch let error as CocoaError where error.code == .userCancelled {}
    let repaired = try Data(contentsOf: progressLog)
    try require(repaired.count > prefix.count && repaired.starts(with: prefix) && !fm.fileExists(atPath: nextTarget.path))
    let decoded = try NASExclusiveCopy.inspect(stage)
    try require(decoded.entries.last?.path == "Z.txt" && decoded.entries.last?.digest == proof["Z.txt"] && decoded.entries.last?.owned == false)
    do {
        _ = try NASExclusiveCopy.resume(stage)
        throw CocoaError(.fileWriteUnknown)
    } catch NASExclusiveCopy.Failure.invalidJournal {}
    try require(Data(contentsOf: progressLog) == repaired)

    try Data(repeating: 0, count: previous.count).write(to: firstTarget)
    do {
        try reopen().undo(move: true)
        throw CocoaError(.fileWriteUnknown)
    } catch NASExclusiveCopy.Failure.changedTarget {}
    try require(!fm.fileExists(atPath: nextTarget.path) && Data(contentsOf: progressLog) == repaired)
    try previous.write(to: firstTarget)

    let resumed = try reopen()
    try resumed.undo(move: true)
    try require(resumed.completed && Data(contentsOf: nextTarget) == expected && Data(contentsOf: remaining) == expected &&
                Data(contentsOf: firstTarget) == previous && Data(contentsOf: stage.appendingPathComponent("exclusive.json")) == base)
    try require(fm.attributesOfItem(atPath: firstTarget.path)[.systemFileNumber] as? NSNumber == targetInode)
}

check("SMB planning refuses a selected source directory replaced with identical contents before staging") {
    let selected = local.appendingPathComponent("Selected source", isDirectory: true)
    let renamed = local.appendingPathComponent("Renamed original", isDirectory: true)
    let preservedCopy = local.appendingPathComponent("Substitute", isDirectory: true)
    let target = targetRoot.appendingPathComponent("Selected source", isDirectory: true)
    let contents = Data("exact bytes in both directories".utf8)
    try fm.createDirectory(at: selected, withIntermediateDirectories: false)
    try contents.write(to: selected.appendingPathComponent("payload.txt"))
    var info = stat()
    try require(lstat(selected.path, &info) == 0)
    let identity = SelectedFileIdentity(info)
    var exchanged = false
    var swapFailure: Error?
    do {
        _ = try NASExclusiveCopy.create(source: selected, target: target, journalParent: targetRoot,
                                       selectedSource: identity, planningProgress: { _ in
            do {
                try fm.moveItem(at: selected, to: renamed)
                try fm.copyItem(at: renamed, to: selected)
                exchanged = true
            } catch { swapFailure = error }
        })
        throw CocoaError(.fileWriteUnknown)
    } catch is SelectedFileIdentity.Mismatch {}
    if let swapFailure { throw swapFailure }
    try require(exchanged && !fm.fileExists(atPath: target.path))
    try require(fm.contentsOfDirectory(atPath: targetRoot.path).isEmpty)
    try require(Data(contentsOf: selected.appendingPathComponent("payload.txt")) == contents)
    try require(Data(contentsOf: renamed.appendingPathComponent("payload.txt")) == contents)
    try fm.moveItem(at: selected, to: preservedCopy)
    try fm.moveItem(at: renamed, to: selected)
    let staged = try NASExclusiveCopy.create(source: selected, target: target, journalParent: targetRoot,
                                             selectedSource: identity)
    try require(NASExclusiveCopy.resume(staged) == .completed)
    try require(Data(contentsOf: target.appendingPathComponent("payload.txt")) == contents)
    try fm.removeItem(at: target)
    try fm.removeItem(at: staged)
}
func runOwnedWorker(_ mode: String, stage: URL) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = [mode, stage.path]
    try process.run()
    let deadline = DispatchTime.now() + 45
    while process.isRunning, DispatchTime.now() < deadline { Thread.sleep(forTimeInterval: 0.02) }
    if process.isRunning {
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
        throw CocoaError(.fileReadUnknown)
    }
    process.waitUntilExit()
    return process
}
if NASExclusiveCopy.isSMB(targetRoot) {
    check("SMB flush retries transient contention on the same descriptor and surfaces persistent errors") {
        let target = targetRoot.appendingPathComponent("Transient Flush.bin")
        let descriptor = open(target.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        try require(descriptor >= 0)
        defer { close(descriptor) }
        try bytes.withUnsafeBytes { try NASExclusiveCopy.writeAll(descriptor, bytes: $0, offset: 0) }
        var calls = 0
        try NASExclusiveCopy.synchronize(descriptor) { fd in
            calls += 1
            if calls <= 2 { errno = EAGAIN; return -1 }
            return Darwin.fsync(fd)
        }
        try require(calls == 3 && Data(contentsOf: target) == bytes)
        calls = 0
        do {
            try NASExclusiveCopy.synchronize(descriptor) { _ in
                calls += 1
                errno = EAGAIN
                return -1
            }
            throw CocoaError(.fileWriteUnknown)
        } catch let error as POSIXError where error.code == .EAGAIN {
            try require(calls == 5)
        }
    }
}
check("single-file data verification counts all three reads without restarting Details") {
    let input = source.appendingPathComponent("Grüsse 日本語.bin")
    let target = targetRoot.appendingPathComponent("Verification Progress.bin")
    let stage = try NASExclusiveCopy.create(source: input, target: target, journalParent: local)
    let size = Int64(bytes.count)
    var copied = false
    var readings: [DurableFileCopy.Activity] = []
    let result = try NASExclusiveCopy.resume(stage, progress: { copied = $0 == size }, activity: { value in
        if copied && value.phase == .verifying && !value.countsEntries && !value.checksReceipt {
            readings.append(value)
        }
    })
    try require(result == .completed)
    try require(readings.first?.done == 0 && readings.last?.done == size * 3)
    try require(readings.allSatisfy { $0.total == size * 3 })
    try require(zip(readings, readings.dropFirst()).allSatisfy { $0.0.done <= $0.1.done })
    try require(Data(contentsOf: target) == bytes)
}
check("exclusive tree with Unicode, hidden file and empty directory") {
    let target = targetRoot.appendingPathComponent("Tree")
    let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: local)
    var initialPhases: [DurableFileCopy.WorkPhase] = []
    try require(NASExclusiveCopy.resume(stage, activity: { initialPhases.append($0.phase) }) == .completed)
    try require(initialPhases.contains(.copying) && !initialPhases.contains(.checkingPartial))
    try require(Data(contentsOf: target.appendingPathComponent("Grüsse 日本語.bin")) == bytes)
    try require(NASExclusiveCopy.resume(stage) == .completed)
}
check("target directory verification refuses unexpected and missing children without changing either tree") {
    let target = targetRoot.appendingPathComponent("Directory readback")
    let extra = target.appendingPathComponent("Independent.txt")
    let unrelated = Data("Independent child".utf8)
    let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: targetRoot)
    var added = false
    do {
        _ = try NASExclusiveCopy.resume(stage, fault: { checkpoint in
            if checkpoint == .readDestinationBlock, !added {
                try unrelated.write(to: extra, options: .withoutOverwriting)
                added = true
            }
        })
        fatalError("Unexpected child accepted during final target verification")
    } catch NASExclusiveCopy.Failure.changedTarget {}
    try require(added && Data(contentsOf: extra) == unrelated)
    let file = "Grüsse 日本語.bin"
    try require(Data(contentsOf: source.appendingPathComponent(file)) == bytes)
    try require(NASExclusiveCopy.inspect(stage).state != .completed)
    try fm.removeItem(at: extra)
    try require(NASExclusiveCopy.resume(stage) == .completed)
    _ = try NASExclusiveCopy.verifiedUndo(stage)

    let detached = targetRoot.appendingPathComponent("Detached empty directory")
    try fm.moveItem(at: target.appendingPathComponent("Nested/Empty"), to: detached)
    do {
        _ = try NASExclusiveCopy.verifiedUndo(stage)
        fatalError("Completion proof accepted a missing empty directory")
    } catch NASExclusiveCopy.Failure.changedTarget {}
    try require(fm.fileExists(atPath: detached.path))
    try require(Data(contentsOf: target.appendingPathComponent(file)) == bytes)
    try require(Data(contentsOf: source.appendingPathComponent(file)) == bytes)
}
check("saved-prefix activity is reserved for existing bytes") {
    let input = source.appendingPathComponent("Grüsse 日本語.bin")
    let target = targetRoot.appendingPathComponent("PrefixActivity.bin")
    let stage = try NASExclusiveCopy.create(source: input, target: target, journalParent: local)
    var copied: Int64 = 0
    var checks: [DurableFileCopy.Activity] = []
    func record(_ activity: DurableFileCopy.Activity) {
        if activity.phase == .checkingPartial { checks.append(activity) }
    }
    try require(NASExclusiveCopy.resume(stage, control: { copied > 0 ? .pause : .proceed },
                                       progress: { copied = $0 }, activity: record) == .paused)
    try require(copied > 0 && checks.isEmpty)
    try require(NASExclusiveCopy.resume(stage, activity: record) == .completed)
    try require(checks.first?.done == 0 && checks.last?.done == copied)
    try require(checks.allSatisfy { $0.total == copied })
    try require(Data(contentsOf: target) == bytes)
}
if NASExclusiveCopy.isSMB(targetRoot) {
    check("SMB planning binding is recorded before scanning and the same binding can retry") {
        let target = targetRoot.appendingPathComponent("PlanningBinding.bin")
        let input = source.appendingPathComponent("Grüsse 日本語.bin")
        var binding: NASExclusiveCopy.PlanningVolumes?
        do {
            _ = try NASExclusiveCopy.create(source: input, target: target, journalParent: local,
                bindPlanningVolumes: { binding = $0; throw DurableFileCopy.Failure.interrupted },
                planningProgress: { _ in fatalError("Planning began before the binding could be committed") })
            fatalError("Expected a stopped planning attempt")
        } catch DurableFileCopy.Failure.interrupted {}
        guard let binding else { throw CocoaError(.fileReadCorruptFile) }
        try require(binding.target?.hasPrefix("smb:") == true && !fm.fileExists(atPath: target.path))
        let stage = try NASExclusiveCopy.create(source: input, target: target, journalParent: local,
                                               expectedPlanningVolumes: binding)
        try require(try NASExclusiveCopy.resume(stage) == .completed)
        try require(Data(contentsOf: target) == bytes)
    }
}
check("pause then explicit resume verifies existing prefix") {
    let target = targetRoot.appendingPathComponent("Paused.bin")
    let stage = try NASExclusiveCopy.create(source: source.appendingPathComponent("Grüsse 日本語.bin"), target: target, journalParent: local)
    var copied: Int64 = 0
    try require(NASExclusiveCopy.resume(stage, control: { copied > 0 ? .pause : .proceed }, progress: { copied = $0 }) == .paused)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    process.arguments = ["--resume", stage.path]
    try process.run(); process.waitUntilExit()
    try require(process.terminationStatus == 0)
    try require(Data(contentsOf: target) == bytes)
}
check("changed partial refused without repairing another writer's data") {
    let target = targetRoot.appendingPathComponent("Changed.bin")
    let stage = try NASExclusiveCopy.create(source: source.appendingPathComponent("Grüsse 日本語.bin"), target: target, journalParent: local)
    var copied: Int64 = 0
    _ = try NASExclusiveCopy.resume(stage, control: { copied > 0 ? .pause : .proceed }, progress: { copied = $0 })
    let fd = open(target.path, O_WRONLY); guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    var byte: UInt8 = 99; _ = pwrite(fd, &byte, 1, 0); close(fd)
    var refused = false
    do { _ = try NASExclusiveCopy.resume(stage) } catch { refused = true }
    try require(refused && Data(contentsOf: target).first == 99)
}
check("two jobs racing the same name: exactly one wins, source intact") {
    for i in 0..<20 {
        let destination = targetRoot.appendingPathComponent("Race-\(i).bin")
        let a = try NASExclusiveCopy.create(source: source.appendingPathComponent("Nested/.hidden"), target: destination, journalParent: local)
        let b = try NASExclusiveCopy.create(source: source.appendingPathComponent("Nested/.hidden"), target: destination, journalParent: local)
        let results = Results(), group = DispatchGroup()
        for stage in [a,b] {
            group.enter(); DispatchQueue.global().async {
                if (try? NASExclusiveCopy.resume(stage)) == .completed { results.increment() }
                group.leave()
            }
        }
        group.wait(); try require(results.count == 1)
        try require(Data(contentsOf: destination) == Data("hidden".utf8))
    }
}
check("NAS replacement retains previous tree in private recovery") {
    let replacement = sourceParent.appendingPathComponent("Replacement")
    try fm.createDirectory(at: replacement, withIntermediateDirectories: false)
    try Data("new version".utf8).write(to: replacement.appendingPathComponent("New.txt"))
    let target = targetRoot.appendingPathComponent("Tree")
    let stage = try NASExclusiveCopy.create(source: replacement, target: target, journalParent: targetRoot, replace: true)
    try require(NASExclusiveCopy.resume(stage) == .completed)
    try require(Data(contentsOf: target.appendingPathComponent("New.txt")) == Data("new version".utf8))
    try require(Data(contentsOf: stage.appendingPathComponent("previous/Grüsse 日本語.bin")) == bytes)
    try require(NASExclusiveCopy.resume(stage) == .completed)
}
if sourceParent != local {
    check("NAS to NTFS production tree copy and overwrite with retained previous version") {
        let from = targetRoot.appendingPathComponent("Tree"), to = sourceParent.appendingPathComponent("Returned")
        let queue = DurableTransferQueue(directory: local.appendingPathComponent("NAS-to-NTFS-Queue"))
        func copy(_ source: URL, replace: Bool) throws -> FileUndoRecord {
            var terminal: DurableTransferQueue.Job?
            var storeError: String?
            queue.changed = { jobs, _, error in
                storeError = error
                terminal = jobs.first { $0.source == source.path && [.completed, .failed, .cancelled].contains($0.state) }
            }
            defer { queue.changed = nil }
            queue.enqueue(source: source, destination: to, replace: replace, selectedSource: try SelectedFileIdentity(at: source))
            let deadline = DispatchTime.now() + 30
            while terminal == nil, storeError == nil, DispatchTime.now() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            }
            if let storeError {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSDebugDescriptionErrorKey: storeError])
            }
            guard let terminal, terminal.state == .completed, terminal.engine == "nas-exclusive",
                  let receipt = try DurableTransferQueue.completion(terminal) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSDebugDescriptionErrorKey: terminal?.errorMessage ?? "No verified NAS queue receipt"])
            }
            return receipt
        }
        _ = try copy(from, replace: false)
        try require(Data(contentsOf: to.appendingPathComponent("New.txt")) == Data("new version".utf8))
        let replacement = targetRoot.appendingPathComponent("NTFS-Tree-Replacement")
        try fm.createDirectory(at: replacement, withIntermediateDirectories: false)
        let replacementBytes = Data("distinct NAS replacement".utf8)
        try replacementBytes.write(to: replacement.appendingPathComponent("New.txt"), options: .withoutOverwriting)
        let undo = try copy(replacement, replace: true)
        guard let backup = undo.replacedBackup else { throw CocoaError(.fileReadCorruptFile) }
        try require(Data(contentsOf: backup.appendingPathComponent("New.txt")) == Data("new version".utf8))
        try require(Data(contentsOf: to.appendingPathComponent("New.txt")) == replacementBytes)
        try undo.undo(move: false)
        try require(undo.completed)
        try require(Data(contentsOf: to.appendingPathComponent("New.txt")) == Data("new version".utf8))
        try require(Data(contentsOf: replacement.appendingPathComponent("New.txt")) == replacementBytes)
    }
}
check("NAS overwrite undo restores old bytes and retains backup") {
    let target = targetRoot.appendingPathComponent("Undo.bin")
    let original = source.appendingPathComponent("Grüsse 日本語.bin")
    let first = try NASExclusiveCopy.create(source: original, target: target, journalParent: targetRoot)
    try require(NASExclusiveCopy.resume(first) == .completed)
    let replacement = source.appendingPathComponent("Nested/.hidden")
    let second = try NASExclusiveCopy.create(source: replacement, target: target, journalParent: targetRoot, replace: true)
    try require(NASExclusiveCopy.resume(second) == .completed)
    let backup = try NASExclusiveCopy.summary(second).backup!
    let undo = FileUndoRecord(source: replacement, destination: target, replacedBackup: backup)
    try undo.undo(move: false)
    try require(undo.completed && Data(contentsOf: target) == bytes && Data(contentsOf: backup) == bytes)
}
check("cancel preserves source and incomplete target without reporting completion") {
    let target = targetRoot.appendingPathComponent("Cancelled.bin")
    let stage = try NASExclusiveCopy.create(source: source.appendingPathComponent("Grüsse 日本語.bin"), target: target, journalParent: targetRoot)
    var copied: Int64 = 0
    try require(NASExclusiveCopy.resume(stage, control: { copied > 0 ? .cancel : .proceed }, progress: { copied = $0 }) == .cancelled)
    try require(NASExclusiveCopy.resume(stage) == .cancelled)
    try require(Data(contentsOf: target).count < bytes.count)
    try require(Data(contentsOf: source.appendingPathComponent("Grüsse 日本語.bin")) == bytes)
}
check("lost write acknowledgement resumes uncheckpointed bytes in a fresh process") {
    let target = targetRoot.appendingPathComponent("NetworkInterrupted.bin")
    let stage = try NASExclusiveCopy.create(source: source.appendingPathComponent("Grüsse 日本語.bin"), target: target, journalParent: targetRoot)
    var interrupted = false
    do { _ = try NASExclusiveCopy.resume(stage, fault: { if $0 == .wroteUncheckpointedBytes { throw POSIXError(.ENOTCONN) } }) }
    catch { interrupted = true }
    try require(interrupted && Data(contentsOf: target).count > 0 && NASExclusiveCopy.summary(stage).bytes == 0)
    let process = Process(); process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); process.arguments = ["--resume", stage.path]
    try process.run(); process.waitUntilExit(); try require(process.terminationStatus == 0)
    try require(Data(contentsOf: target) == bytes)
}
if NASExclusiveCopy.isSMB(targetRoot) {
    check("SMB rejects a lost ownership marker with a distinct error and exact nested path") {
        let target = targetRoot.appendingPathComponent("Lost Ownership", isDirectory: true)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: targetRoot)
        var files = 0
        let state = try NASExclusiveCopy.resume(stage, control: { files == 0 ? .proceed : .pause },
                                                fileProgress: { done, _ in files = done })
        try require(state == .paused && files == 1)
        let saved = try NASExclusiveCopy.inspect(stage)
        guard let entry = saved.entries.first(where: { $0.complete && !$0.directory }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let leaf = target.appendingPathComponent(entry.path)
        let before = try Data(contentsOf: leaf)
        try require(removexattr(leaf.path, "com.opencommander.exclusive-copy", XATTR_NOFOLLOW) == 0)
        var failurePath: String?
        do {
            _ = try NASExclusiveCopy.resume(stage, targetReadbackFailure: { failurePath = $0 })
            throw CocoaError(.fileReadCorruptFile)
        } catch NASExclusiveCopy.Failure.targetOwnershipLost { }
        try require(failurePath == entry.path && Data(contentsOf: leaf) == before &&
                    Data(contentsOf: source.appendingPathComponent(entry.path)) == before &&
                    NASExclusiveCopy.inspect(stage).state == .paused)
    }

    check("SMB resumes an authenticated partial after loss of its checkpointed suffix") {
        let origin = source.appendingPathComponent("Grüsse 日本語.bin")
        let checkpoint: Int64 = 2 * 1024 * 1024
        let remainingBytes = 704 * 1024
        for name in ["Owned", "Changed", "Substituted", "Completed"] {
            let target = targetRoot.appendingPathComponent("Shortened-\(name).bin")
            let stage = try NASExclusiveCopy.create(source: origin, target: target, journalParent: targetRoot)
            var copied: Int64 = 0
            let complete = name == "Completed"
            let previous = try NASExclusiveCopy.resume(stage, control: {
                !complete && copied >= checkpoint ? .pause : .proceed
            }, progress: { copied = $0 })
            try require(previous == (complete ? .completed : .paused))
            let saved = try NASExclusiveCopy.inspect(stage).entries[0]
            try require(saved.offset == (complete ? Int64(bytes.count) : checkpoint))
            let fd = open(target.path, O_RDWR | O_NOFOLLOW)
            try require(fd >= 0)
            defer { close(fd) }
            try require(ftruncate(fd, off_t(remainingBytes)) == 0)
            if name == "Changed" {
                var changed: UInt8 = bytes[601] ^ 2
                try require(pwrite(fd, &changed, 1, 601) == 1)
            }
            try NASExclusiveCopy.synchronize(fd)
            if name == "Substituted" {
                let marker = "com.opencommander.exclusive-copy"
                var value = [UInt8](repeating: 0, count: 128)
                let read = fgetxattr(fd, marker, &value, value.count, 0, 0)
                try require(read > 0)
                try fm.moveItem(at: target, to: targetRoot.appendingPathComponent("Own retagging original.bin"))
                try bytes.prefix(remainingBytes).write(to: target, options: .withoutOverwriting)
                try require(setxattr(target.path, marker, value, read, 0, XATTR_NOFOLLOW) == 0)
            }
            let actual = try Data(contentsOf: target)
            if name == "Owned" {
                var verifiedWatermark: Int64?
                let paused = try NASExclusiveCopy.resume(stage, control: {
                    verifiedWatermark == nil ? .proceed : .pause
                }, progress: { verifiedWatermark = $0 })
                try require(paused == .paused && verifiedWatermark == Int64(remainingBytes))
                try require(NASExclusiveCopy.summary(stage).bytes == Int64(remainingBytes) && Data(contentsOf: target) == actual)
                let child = try runOwnedWorker("--resume", stage: stage)
                try require(child.terminationStatus == 0 && Data(contentsOf: target) == bytes)
                _ = try NASExclusiveCopy.verifiedUndo(stage)
            } else {
                do {
                    _ = try NASExclusiveCopy.resume(stage)
                    throw CocoaError(.fileReadCorruptFile)
                } catch NASExclusiveCopy.Failure.changedTarget { }
                try require(NASExclusiveCopy.summary(stage).bytes == saved.offset && Data(contentsOf: target) == actual)
            }
            try require(Data(contentsOf: origin) == bytes)
        }
    }

    check("SMB cancellation after retirement rejects changed bytes and preserves a reused public name") {
        let origin = source.appendingPathComponent("Grüsse 日本語.bin")
        let target = targetRoot.appendingPathComponent("RetiredCancel.bin")
        let stage = try NASExclusiveCopy.create(source: origin, target: target, journalParent: targetRoot)
        var copied: Int64 = 0
        try require(NASExclusiveCopy.resume(stage, control: { copied == 0 ? .proceed : .pause },
                                            progress: { copied = $0 }) == .paused)
        try require(copied > 0 && copied < bytes.count)
        do {
            _ = try NASExclusiveCopy.resume(stage, control: { .cancel }, fault: {
                if $0 == .cancelRetiredOutput { throw POSIXError(.ENOTCONN) }
            }, discardCancelledPayload: true)
            throw CocoaError(.fileReadCorruptFile)
        } catch let error as POSIXError where error.code == .ENOTCONN {}

        let retired = stage.appendingPathComponent("cancelled-output")
        let prefix = try Data(contentsOf: retired)
        try require(prefix == bytes.prefix(Int(copied)) && !fm.fileExists(atPath: target.path))
        let foreign = Data("Unrelated public file".utf8)
        try foreign.write(to: target, options: .withoutOverwriting)
        let handle = try FileHandle(forUpdating: retired)
        defer { try? handle.close() }
        let changed = Data([prefix[0] ^ 1]); try handle.write(contentsOf: changed); try handle.synchronize()
        do {
            _ = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
            throw CocoaError(.fileReadCorruptFile)
        } catch NASExclusiveCopy.Failure.changedTarget {}
        try require(Data(contentsOf: target) == foreign && Data(contentsOf: retired).first == changed.first)

        try handle.seek(toOffset: 0); try handle.write(contentsOf: prefix.prefix(1)); try handle.synchronize(); try handle.close()
        try require(NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true) == .cancelled)
        try require(NASExclusiveCopy.summary(stage).cancelledPayloadDiscarded && !fm.fileExists(atPath: retired.path))
        try require(Data(contentsOf: target) == foreign && Data(contentsOf: origin) == bytes)
    }
    check("real SMB SIGKILL leaves readable checkpoint and cold resume restores exact bytes") {
        let origin = source.appendingPathComponent("Grüsse 日本語.bin")
        let target = targetRoot.appendingPathComponent("ProcessInterrupted.bin")
        let stage = try NASExclusiveCopy.create(source: origin, target: target, journalParent: local)
        let crashed = try runOwnedWorker("--crash-owned", stage: stage)
        try require(crashed.terminationReason == .uncaughtSignal && crashed.terminationStatus == SIGKILL)
        let partial = try Data(contentsOf: target)
        try require(!partial.isEmpty && partial.count < bytes.count && partial == bytes.prefix(partial.count))
        let journal = try NASExclusiveCopy.inspect(stage)
        try require(journal.state != .completed && journal.entries.allSatisfy { !$0.complete })
        try require(NASExclusiveCopy.summary(stage).bytes == 0 && Data(contentsOf: origin) == bytes)
        let resumed = try runOwnedWorker("--resume", stage: stage)
        try require(resumed.terminationReason == .exit && resumed.terminationStatus == 0)
        try require(NASExclusiveCopy.inspect(stage).state == .completed && NASExclusiveCopy.summary(stage).bytes == Int64(bytes.count))
        try require(Data(contentsOf: target) == bytes && Data(contentsOf: origin) == bytes)
    }
    check("APFS-to-SMB move cleanup survives SIGKILL and refuses a recreated source") {
        let origin = local.appendingPathComponent("CleanupOrigin.bin")
        let target = targetRoot.appendingPathComponent("CleanupTarget.bin")
        try bytes.write(to: origin, options: .withoutOverwriting)
        let stage = try NASExclusiveCopy.create(source: origin, target: target, journalParent: local, move: true)
        let crashed = try runOwnedWorker("--crash-move-owned", stage: stage)
        try require(crashed.terminationReason == .uncaughtSignal && crashed.terminationStatus == SIGKILL)
        try require(NASExclusiveCopy.inspect(stage).state == .moving && !fm.fileExists(atPath: origin.path))
        try require(Data(contentsOf: target) == bytes)

        let replacement = Data("New file at original path".utf8)
        try replacement.write(to: origin, options: .withoutOverwriting)
        let refused = try runOwnedWorker("--resume", stage: stage)
        try require(refused.terminationReason == .exit && refused.terminationStatus == 1)
        try require(NASExclusiveCopy.inspect(stage).state == .moving && Data(contentsOf: origin) == replacement && Data(contentsOf: target) == bytes)

        let saved = local.appendingPathComponent("RecreatedSource.bin")
        try fm.moveItem(at: origin, to: saved)
        let resumed = try runOwnedWorker("--resume", stage: stage)
        try require(resumed.terminationReason == .exit && resumed.terminationStatus == 0)
        guard let retained = try NASExclusiveCopy.summary(stage).quarantine else { throw CocoaError(.fileNoSuchFile) }
        try require(!fm.fileExists(atPath: origin.path) && Data(contentsOf: retained) == bytes)
        let undo = FileUndoRecord(source: origin, destination: target, replacedBackup: nil, quarantinedSource: retained)
        try undo.undo(move: true)
        try require(undo.completed && !fm.fileExists(atPath: target.path) && Data(contentsOf: origin) == bytes && Data(contentsOf: saved) == replacement)
    }
    check("APFS-to-SMB nested Unicode and hidden file move and Undo preserve the original tree") {
        let origin = local.appendingPathComponent("Unicode source")
        let target = targetRoot.appendingPathComponent("Unicode move")
        let relative = "Nested/Grüße.bin"
        let payload = Data("Unicode move test".utf8)
        try fm.createDirectory(at: origin.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
        try payload.write(to: origin.appendingPathComponent(relative), options: .withoutOverwriting)
        let hidden = origin.appendingPathComponent("Nested/.hidden")
        try payload.write(to: hidden, options: .withoutOverwriting)
        try require(chflags(hidden.path, UInt32(UF_HIDDEN)) == 0)
        let stage = try NASExclusiveCopy.create(source: origin, target: target, journalParent: targetRoot, move: true)
        try require(NASExclusiveCopy.resume(stage) == .completed)
        try require(!fm.fileExists(atPath: origin.path) && Data(contentsOf: target.appendingPathComponent(relative)) == payload)
        try require(Data(contentsOf: target.appendingPathComponent("Nested/.hidden")) == payload)
        let applied = try NASExclusiveCopy.verifiedUndo(stage)
        try applied.undo(move: true)
        try require(applied.completed && !fm.fileExists(atPath: target.path))
        try require(Data(contentsOf: origin.appendingPathComponent(relative)) == payload)
        try require(fm.contentsOfDirectory(atPath: origin.appendingPathComponent("Nested/Empty").path).isEmpty)
        var restored = stat()
        try require(lstat(hidden.path, &restored) == 0 && restored.st_flags & UInt32(UF_HIDDEN) != 0)
        try require(Data(contentsOf: hidden) == payload)
    }
}
check("lost replacement acknowledgement retains backup and safely reconciles") {
    let target = targetRoot.appendingPathComponent("NetworkReplace.bin")
    try Data("old bytes".utf8).write(to: target)
    let stage = try NASExclusiveCopy.create(source: source.appendingPathComponent("Grüsse 日本語.bin"), target: target, journalParent: targetRoot, replace: true)
    var interrupted = false
    do { _ = try NASExclusiveCopy.resume(stage, fault: { if $0 == .retainedPrevious { throw POSIXError(.ENOTCONN) } }) } catch { interrupted = true }
    try require(interrupted && Data(contentsOf: stage.appendingPathComponent("previous")) == Data("old bytes".utf8))
    try require(NASExclusiveCopy.resume(stage) == .completed && Data(contentsOf: target) == bytes)
}
check("move source acknowledgement loss, replay and undo on NAS") {
    let origin = targetRoot.appendingPathComponent("MoveOrigin"), target = targetRoot.appendingPathComponent("Moved")
    try fm.createDirectory(at: origin, withIntermediateDirectories: false)
    try bytes.write(to: origin.appendingPathComponent("payload.bin"))
    let stage = try NASExclusiveCopy.create(source: origin, target: target, journalParent: targetRoot, move: true)
    var interrupted = false
    do { _ = try NASExclusiveCopy.resume(stage, fault: { if $0 == .retainedSource { throw POSIXError(.ENOTCONN) } }) }
    catch { guard NASExclusiveCopy.isConnectionFailure(error) else { throw error }; interrupted = true }
    try require(interrupted && !fm.fileExists(atPath: origin.path))
    try require(NASExclusiveCopy.resume(stage) == .completed)
    try require(NASExclusiveCopy.resume(stage) == .completed)
    let retained = try NASExclusiveCopy.summary(stage).quarantine!
    try require(Data(contentsOf: retained.appendingPathComponent("payload.bin")) == bytes)
    let undo = FileUndoRecord(source: origin, destination: target, replacedBackup: nil, quarantinedSource: retained)
    try undo.undo(move: true)
    try require(undo.completed && Data(contentsOf: origin.appendingPathComponent("payload.bin")) == bytes && !fm.fileExists(atPath: target.path))
}
for (label, error, permitsCompletion) in [("unsupported", ENOTSUP, true), ("permission denied", EACCES, false)] {
    check("SMB copy date write \(label): verified bytes and explicit outcome") {
        let origin = local.appendingPathComponent("Date-fixture-\(error).bin")
        let target = targetRoot.appendingPathComponent("Date-fixture-\(error).bin")
        try bytes.write(to: origin)
        let oldDate = Date(timeIntervalSince1970: 1_600_000_000)
        try fm.setAttributes([.creationDate: oldDate, .modificationDate: oldDate], ofItemAtPath: origin.path)
        let stage = try NASExclusiveCopy.create(source: origin, target: target, journalParent: targetRoot)
        var injected = false
        do {
            let outcome = try NASExclusiveCopy.resume(stage, fault: { point in
                if point == .writingTargetDates {
                    injected = true
                    errno = error
                    try NASExclusiveCopy.writeMetadata { -1 }
                }
            }, allowUnpreservedDates: true)
            try require(permitsCompletion && injected && outcome == .completed && Data(contentsOf: target) == bytes)
            let undo = try NASExclusiveCopy.verifiedCopyUndo(stage, previousFingerprint: nil, displaySource: "Synthetic:/Date")
            let reopened = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(undo))
            try require(reopened.hasUnpreservedDates && Data(contentsOf: origin) == bytes)
            try reopened.undo(move: false)
            try require(!fm.fileExists(atPath: target.path) && Data(contentsOf: origin) == bytes)
        } catch let failure as POSIXError where !permitsCompletion && failure.code == .EACCES {
            try require(injected && NASExclusiveCopy.inspect(stage).state != .completed && Data(contentsOf: origin) == bytes)
        }
    }
}
check("SMB unsupported payload flush survives pause and verified Undo; EIO and move still fail") {
    for (suffix, error, moving) in [("copy", POSIXErrorCode.ENOTSUP, false), ("error", .EIO, false), ("move", .ENOTSUP, true)] {
        let origin = local.appendingPathComponent("Flush-\(suffix).bin")
        let target = targetRoot.appendingPathComponent(origin.lastPathComponent)
        try bytes.write(to: origin)
        let stage = try NASExclusiveCopy.create(source: origin, target: target, journalParent: targetRoot, move: moving)
        var checkpoint = false
        do {
            let outcome = try NASExclusiveCopy.resume(stage, control: { checkpoint ? .pause : .proceed }, fault: { point in
                if point == .flushingTargetPayload { throw POSIXError(error) }
                if point == .wroteUncheckpointedBytes { checkpoint = true }
            })
            try require(suffix == "copy" && outcome == .paused && checkpoint)
            try require(NASExclusiveCopy.inspect(stage).payloadFlushUnconfirmed == true)
            try require(NASExclusiveCopy.resume(stage) == .completed && Data(contentsOf: target) == bytes)
            let receipt = try NASExclusiveCopy.verifiedUndo(stage)
            let reopened = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(receipt))
            try require(reopened.hasUnconfirmedPayloadFlush)
            try reopened.undo(move: false)
            try require(!fm.fileExists(atPath: target.path) && Data(contentsOf: origin) == bytes)
        } catch let failure as POSIXError where suffix != "copy" && failure.code == error {
            try require(!checkpoint && NASExclusiveCopy.inspect(stage).state != .completed && Data(contentsOf: origin) == bytes)
        }
    }
}
check("SMB unsupported flush readback names the corrupt leaf and keeps both files") {
    let origin = local.appendingPathComponent("FlushReadback")
    let target = targetRoot.appendingPathComponent("FlushReadback")
    let relativeLeaf = "Nested/Proof.bin"
    try fm.createDirectory(at: origin.appendingPathComponent("Nested"), withIntermediateDirectories: true)
    let original = Data(repeating: 81, count: 4096)
    let sourceLeaf = origin.appendingPathComponent(relativeLeaf)
    let targetLeaf = target.appendingPathComponent(relativeLeaf)
    try original.write(to: sourceLeaf)
    let stage = try NASExclusiveCopy.create(source: origin, target: target, journalParent: targetRoot)
    var failurePath: String?
    do {
        _ = try NASExclusiveCopy.resume(stage, fault: { point in
            guard point == .flushingTargetPayload else { return }
            let fd = open(targetLeaf.path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
            try require(fd >= 0)
            defer { close(fd) }
            var changed: UInt8 = 4
            try require(pwrite(fd, &changed, 1, 1230) == 1)
            try NASExclusiveCopy.synchronize(fd)
            throw POSIXError(.ENOTSUP)
        }, targetReadbackFailure: { failurePath = $0 })
        throw CocoaError(.fileReadCorruptFile)
    } catch NASExclusiveCopy.Failure.changedTarget {
        try require(failurePath == relativeLeaf && NASExclusiveCopy.inspect(stage).state != .completed)
        var damaged = original
        damaged[1230] = 4
        try require(Data(contentsOf: sourceLeaf) == original && Data(contentsOf: targetLeaf) == damaged)
    }
}
check("SMB corrupt large block fails before its first progress checkpoint despite successful flush") {
    let origin = source.appendingPathComponent("Grüsse 日本語.bin")
    let target = targetRoot.appendingPathComponent("ConfirmedFlushReadback.bin")
    let stage = try NASExclusiveCopy.create(source: origin, target: target, journalParent: targetRoot)
    var failurePath: String?
    var checkpointed = false
    do {
        _ = try NASExclusiveCopy.resume(stage, fault: { event in
            if event == .wroteUncheckpointedBytes { checkpointed = true }
            guard event == .flushingTargetPayload else { return }
            let fd = open(target.path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
            try require(fd >= 0)
            defer { close(fd) }
            try require(fcntl(fd, F_NOCACHE, 1) == 0)
            var changed = bytes[1230] ^ 0x04
            try require(pwrite(fd, &changed, 1, 1230) == 1)
            try NASExclusiveCopy.synchronize(fd)
        }, targetReadbackFailure: { failurePath = $0 })
        throw CocoaError(.fileReadCorruptFile)
    } catch NASExclusiveCopy.Failure.changedTarget {
        let journal = try NASExclusiveCopy.inspect(stage)
        var expected = Data(bytes.prefix(1024 * 1024))
        expected[1230] ^= 0x04
        try require(failurePath == "" && !checkpointed && journal.state != .completed)
        try require(journal.entries[0].offset == 0 && Data(contentsOf: origin) == bytes)
        try require(Data(contentsOf: target) == expected)
    }
}
check("Finder tags, FinderInfo, resource fork, variable-size attributes and dates survive NAS roundtrip") {
    let origin = local.appendingPathComponent("Attributed.txt"), target = targetRoot.appendingPathComponent("Attributed.txt"), returned = local.appendingPathComponent("Attributed-returned.txt")
    try Data("attributed data".utf8).write(to: origin)
    try require(chmod(origin.path, 0o751) == 0)
    let tags = try PropertyListSerialization.data(fromPropertyList: ["OpenCommander Test\n6"], format: .binary, options: 0)
    var finder = Data(repeating: 0, count: 32); finder.replaceSubrange(0..<4, with: Data("TEXT".utf8))
    let attributes = [
        "com.apple.metadata:_kMDItemUserTags": tags,
        "com.apple.FinderInfo": finder,
        "com.apple.ResourceFork": Data((0..<3089).map { UInt8($0 % 251) }),
        "com.opencommander.test-user-attribute": Data("kept".utf8),
        "com.opencommander.test-boundary-attribute": Data((0..<1024).map { UInt8($0 % 251) }),
        "com.opencommander.test-large-attribute": Data((0..<8193).map { UInt8($0 % 251) })
    ]
    for (name, data) in attributes {
        try require(data.withUnsafeBytes { setxattr(origin.path, name, $0.baseAddress, $0.count, 0, 0) } == 0)
    }
    let date = Date(timeIntervalSince1970: 1_600_000_000)
    try fm.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: origin.path)
    let outward = try NASExclusiveCopy.create(source: origin, target: target, journalParent: targetRoot)
    try require(NASExclusiveCopy.resume(outward) == .completed)
    let inward = try NASExclusiveCopy.create(source: target, target: returned, journalParent: local)
    try require(NASExclusiveCopy.resume(inward) == .completed)
    for (name, expected) in attributes {
        var actual = Data(count: expected.count)
        try require(actual.withUnsafeMutableBytes { getxattr(returned.path, name, $0.baseAddress, $0.count, 0, 0) } == expected.count)
        try require(actual == expected)
    }
    let info = try fm.attributesOfItem(atPath: returned.path)
    try require(abs((info[.modificationDate] as! Date).timeIntervalSince(date)) < 1)
    try require(abs((info[.creationDate] as! Date).timeIntervalSince(date)) < 1)
    try require((info[.posixPermissions] as! NSNumber).uint16Value == 0o751)
}
if isolatedSMB {
    check("malformed SMB portable mode refuses a move before target creation") {
        let origin = targetRoot.appendingPathComponent("Invalid portable mode.txt")
        let destination = local.appendingPathComponent("Invalid portable mode moved.txt")
        let bytes = Data("owned metadata test".utf8)
        try bytes.write(to: origin, options: .withoutOverwriting)
        let attribute = "com.opencommander.posix-mode-v1"
        let invalid = Data("00751".utf8)
        try require(invalid.withUnsafeBytes { setxattr(origin.path, attribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) } == 0)
        do {
            _ = try NASExclusiveCopy.create(source: origin, target: destination, journalParent: local, move: true)
            throw CocoaError(.fileWriteUnknown)
        } catch NASExclusiveCopy.Failure.unsupported {}
        try require(Data(contentsOf: origin) == bytes && !fm.fileExists(atPath: destination.path))
        var retained = Data(count: invalid.count)
        let count = retained.withUnsafeMutableBytes { getxattr(origin.path, attribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
        try require(count == invalid.count && retained == invalid)
    }
}
if sourceParent != local {
    check("NTFS to NAS move and NAS to NTFS move preserve recoverable source") {
        let origin = sourceParent.appendingPathComponent("PhysicalMove.bin"), onNAS = targetRoot.appendingPathComponent("PhysicalMove.bin"), back = sourceParent.appendingPathComponent("PhysicalMovedBack.bin")
        try bytes.write(to: origin)
        let tag = Data("physical roundtrip attribute".utf8)
        try require(tag.withUnsafeBytes { setxattr(origin.path, "com.opencommander.test-user-attribute", $0.baseAddress, $0.count, 0, 0) } == 0)
        let outward = try NASExclusiveCopy.create(source: origin, target: onNAS, journalParent: targetRoot, move: true)
        try require(NASExclusiveCopy.resume(outward) == .completed && !fm.fileExists(atPath: origin.path))
        let inward = try NASExclusiveCopy.create(source: onNAS, target: back, journalParent: sourceParent, move: true)
        try require(NASExclusiveCopy.resume(inward) == .completed && !fm.fileExists(atPath: onNAS.path))
        try require(Data(contentsOf: back) == bytes)
        var returnedTag = Data(count: tag.count)
        try require(returnedTag.withUnsafeMutableBytes { getxattr(back.path, "com.opencommander.test-user-attribute", $0.baseAddress, $0.count, 0, 0) } == tag.count && returnedTag == tag)
        try require(Data(contentsOf: NASExclusiveCopy.summary(outward).quarantine!) == bytes)
        try require(Data(contentsOf: NASExclusiveCopy.summary(inward).quarantine!) == bytes)
    }
}
check("hidden flag survives a NAS roundtrip independently of ACL support") {
    let origin = local.appendingPathComponent("Hidden-only.txt"), target = targetRoot.appendingPathComponent("Hidden-only.txt")
    let returned = local.appendingPathComponent("Hidden-returned.txt")
    try Data("hidden metadata".utf8).write(to: origin)
    try require(chflags(origin.path, UInt32(UF_HIDDEN)) == 0)
    let outward = try NASExclusiveCopy.create(source: origin, target: target, journalParent: targetRoot)
    try require(NASExclusiveCopy.resume(outward) == .completed)
    let inward = try NASExclusiveCopy.create(source: target, target: returned, journalParent: local)
    try require(NASExclusiveCopy.resume(inward) == .completed)
    var info = stat()
    try require(lstat(returned.path, &info) == 0 && info.st_flags & UInt32(UF_HIDDEN) != 0)
    try require(Data(contentsOf: returned) == Data(contentsOf: origin))
}
check("changed source attributes prevent a move without removing source") {
    let origin = local.appendingPathComponent("ChangedMetadata.txt"), target = targetRoot.appendingPathComponent("ChangedMetadata.txt")
    try Data("source retained".utf8).write(to: origin)
    let stage = try NASExclusiveCopy.create(source: origin, target: target, journalParent: targetRoot, move: true)
    let changed = Data("external edit".utf8)
    try require(changed.withUnsafeBytes { setxattr(origin.path, "com.opencommander.test-user-attribute", $0.baseAddress, $0.count, 0, 0) } == 0)
    do { _ = try NASExclusiveCopy.resume(stage); throw CocoaError(.fileWriteUnknown) }
    catch NASExclusiveCopy.Failure.changedSource { }
    try require(Data(contentsOf: origin) == Data("source retained".utf8))
}
check("hidden flag and explicit ACL are preserved or safely refused before moving source") {
    let origin = local.appendingPathComponent("ACL-hidden.txt"), target = targetRoot.appendingPathComponent("ACL-hidden.txt")
    try Data("special metadata".utf8).write(to: origin)
    let process = Process(); process.executableURL = URL(fileURLWithPath: "/bin/chmod")
    process.arguments = ["+a", "user:\(NSUserName()) allow read", origin.path]
    try process.run(); process.waitUntilExit(); try require(process.terminationStatus == 0)
    try require(chflags(origin.path, UInt32(UF_HIDDEN)) == 0)
    let stage = try NASExclusiveCopy.create(source: origin, target: target, journalParent: targetRoot, move: true)
    do {
        try require(NASExclusiveCopy.resume(stage) == .completed)
        try require(!fm.fileExists(atPath: origin.path))
        print("ACL_HIDDEN_NATIVE_PRESERVED")
    } catch NASExclusiveCopy.Failure.unsupported {
        try require(Data(contentsOf: origin) == Data("special metadata".utf8))
        print("ACL_HIDDEN_SERVER_UNSUPPORTED_SOURCE_RETAINED")
    }
}
print("FIXTURE \(targetRoot.path) JOURNALS \(local.path)")
exit(failures == 0 ? 0 : 1)
final class Results: @unchecked Sendable {
    private let lock = NSLock(); private var value = 0
    func increment() { lock.lock(); defer { lock.unlock() }; value += 1 }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}
