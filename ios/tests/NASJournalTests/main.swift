import Foundation
import CryptoKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

let fm = FileManager.default
func require(_ condition: Bool, _ reason: String) throws {
    guard condition else { throw NSError(domain: reason, code: 1) }
}
func digest(_ path: URL) throws -> Data {
    let file = try FileHandle(forReadingFrom: path); defer { try? file.close() }
    var hash = SHA256()
    while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
    return Data(hash.finalize())
}
func runChild(_ mode: String, stage: URL) throws {
    let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = [mode, stage.path]
    try child.run()
    let limit = Date().addingTimeInterval(30)
    while child.isRunning && Date() < limit { Thread.sleep(forTimeInterval: 0.01) }
    if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit(); throw NSError(domain: "Owned journal child hung", code: 1) }
    child.waitUntilExit()
    if mode == "--crash-owned" || mode == "--crash-tagged-file" {
        try require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "Requested SIGKILL boundary not reached")
    } else { try require(child.terminationReason == .exit && child.terminationStatus == 0, "Cold child resume failed") }
}
func ownStage(_ path: String) throws -> URL {
    let stage = URL(fileURLWithPath: path)
    try require(stage.path.hasPrefix("/private/tmp/OpenCommander-NASJournal-"), "Not an own journal fixture")
    return stage
}
if CommandLine.arguments.count == 3 {
    do {
        let stage = try ownStage(CommandLine.arguments[2])
        if CommandLine.arguments[1] == "--write-limit-owned" {
            signal(SIGXFSZ, SIG_IGN)
            var limit = rlimit(rlim_cur: 1024, rlim_max: 1024)
            try require(setrlimit(RLIMIT_FSIZE, &limit) == 0, "Owned child file-size limit failed")
            let fd = open(stage.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            try require(fd >= 0, "Owned limited-write target failed")
            defer { close(fd) }
            var error: Error?
            do {
                try Data(repeating: 73, count: 4096).withUnsafeBytes {
                    try NASExclusiveCopy.writeAll(fd, bytes: $0, offset: 0)
                }
            } catch let failure { error = failure }
            let failure = error as NSError?
            try require(failure?.domain == NSPOSIXErrorDomain && failure?.code == Int(EFBIG), "Partial write lost actual EFBIG")
            try require(!NASExclusiveCopy.isConnectionFailure(error!), "File-size limit misclassified as network failure")
            try require(try Data(contentsOf: stage) == Data(repeating: 73, count: 1024), "Partial write has unexpected bytes")
            exit(0)
        }
        if CommandLine.arguments[1] == "--crash-owned" {
            _ = try NASExclusiveCopy.resume(stage, fault: { if $0 == .wroteUncheckpointedBytes { kill(getpid(), SIGKILL); _exit(99) } })
            exit(98)
        }
        if CommandLine.arguments[1] == "--crash-tagged-file" {
            _ = try NASExclusiveCopy.resume(stage, fault: { if $0 == .taggedUncheckpointedFile { kill(getpid(), SIGKILL); _exit(99) } })
            exit(98)
        }
        if CommandLine.arguments[1] == "--finish-cancel-owned" {
            let state = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
            try require(state == .cancelled && (try NASExclusiveCopy.summary(stage)).cancelledPayloadDiscarded,
                        "Cold cancellation did not finish safely")
            exit(0)
        }
        if CommandLine.arguments[1] == "--refuse-owned" {
            var refused = false
            do { _ = try NASExclusiveCopy.resume(stage) } catch { refused = true }
            try require(refused, "Unsafe checkpoint accepted")
            exit(0)
        }
        if ["--fifo-final-scan", "--fifo-cold-resume"].contains(CommandLine.arguments[1]) {
            let target = stage.deletingLastPathComponent().appendingPathComponent("fifo-target.bin")
            let displaced = target.deletingLastPathComponent().appendingPathComponent("fifo-displaced.bin")
            var replaced = false
            do {
                _ = try NASExclusiveCopy.resume(stage, fileProgress: { done, total in
                    if CommandLine.arguments[1] == "--fifo-final-scan", done == 1, total == 1 {
                        replaced = rename(target.path, displaced.path) == 0 && mkfifo(target.path, 0o600) == 0
                    }
                })
                throw NSError(domain: "FIFO unexpectedly accepted", code: 1)
            } catch NASExclusiveCopy.Failure.changedTarget {
                var info = stat()
                try require(lstat(target.path, &info) == 0 && info.st_mode & S_IFMT == S_IFIFO, "Other writer's FIFO was removed")
                try require(CommandLine.arguments[1] == "--fifo-cold-resume" || replaced, "FIFO substitution failed")
            }
            exit(0)
        }
        try require(CommandLine.arguments[1] == "--resume-owned", "Unknown child mode")
        try require(try NASExclusiveCopy.resume(stage) == .completed, "Child did not complete")
        print("PASS own new-process NAS journal resume")
        exit(0)
    } catch { fputs("FAIL child \(error)\n", stderr); exit(1) }
}
let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NASJournal-" + UUID().uuidString)
do {
    func dates(modified: Int, nanos: Int, created: Int = 0) -> NASExclusiveCopy.TargetDates {
        NASExclusiveCopy.TargetDates(.init(attributes: [:], modified: modified, modifiedNanos: nanos,
                                         created: created, createdNanos: 0, mode: 0o644, flags: 0, network: false))
    }
    let requested = dates(modified: 100, nanos: 25_400_611, created: 90)
    let beforeUpdate = dates(modified: 101, nanos: 920_000_000)
    try require(dates(modified: 100, nanos: 25_000_000).matchesNFSFallback(before: beforeUpdate, requested: requested) &&
                dates(modified: 100, nanos: 0).matchesNFSFallback(before: beforeUpdate, requested: requested),
                "Cloud-backed NFS rejected the requested date truncated to milliseconds or seconds")
    try require(!dates(modified: 100, nanos: 26_000_000).matchesNFSFallback(before: beforeUpdate, requested: requested) &&
                !dates(modified: 102, nanos: 25_000_000).matchesNFSFallback(before: beforeUpdate, requested: requested) &&
                !dates(modified: 100, nanos: 25_000_000, created: 91).matchesNFSFallback(before: beforeUpdate, requested: requested),
                "NFS fallback accepted an unrelated date change")
    let coarse = dates(modified: 101, nanos: 0)
    try require(coarse.matchesNFSFallback(before: coarse, requested: requested), "Unchanged coarse NFS dates were rejected")
    try require(beforeUpdate.matchesNFSFallback(before: beforeUpdate, requested: requested),
                "An NFS export with no birth time retained its exact fractional timestamp after SETATTR")
    try require(!dates(modified: 101, nanos: 920_000_001).matchesNFSFallback(before: beforeUpdate, requested: requested),
                "NFS fallback accepted a change to the original fractional timestamp")
    print("PASS NFS timestamp fallback accepts exact unchanged times or requested rounding and rejects unrelated date changes")

    try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    do {
        let folder = root.appendingPathComponent("Verified replacement backup", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let backup = folder.appendingPathComponent("Previous.txt")
        let target = folder.appendingPathComponent("Restored.txt")
        let contents = Data("exact recovery bytes".utf8)
        try contents.write(to: backup)
        let originalTime = Date(timeIntervalSince1970: 1_700_000_000)
        try fm.setAttributes([.modificationDate: originalTime], ofItemAtPath: backup.path)
        let fingerprint = try NASExclusiveCopy.rootFingerprint(backup)
        try fm.setAttributes([.modificationDate: originalTime.addingTimeInterval(60)], ofItemAtPath: backup.path)
        do {
            _ = try NASExclusiveCopy.create(source: backup, target: target, journalParent: folder,
                                            verifiedSourceFingerprint: fingerprint)
            throw CocoaError(.fileWriteUnknown)
        } catch NASExclusiveCopy.Failure.changedSource {}
        try require(fm.contentsOfDirectory(atPath: folder.path) == ["Previous.txt"], "Changed backup metadata must fail before reserving any name")
        try fm.setAttributes([.modificationDate: originalTime], ofItemAtPath: backup.path)
        let stage = try NASExclusiveCopy.create(source: backup, target: target, journalParent: folder,
                                                verifiedSourceFingerprint: fingerprint)
        try require(NASExclusiveCopy.entryFingerprint(NASExclusiveCopy.inspect(stage).entries) == fingerprint, "Restore plan must retain the exact verified source fingerprint")
        try require(NASExclusiveCopy.resume(stage) == .completed && Data(contentsOf: target) == contents, "Corrected metadata must allow exact restoration")
        print("PASS verified restoration fingerprint refuses changed metadata with identical bytes")
    }
    print("NAS_JOURNAL_FIXTURE " + root.path); fflush(stdout)
    do {
        let source = root.appendingPathComponent("partial-progress-source", isDirectory: true)
        let target = root.appendingPathComponent("partial-progress-target", isDirectory: true)
        let names = ["A.txt", "B.txt", "C.txt"]
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        for name in names { try Data(name.utf8).write(to: source.appendingPathComponent(name)) }
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        var pause = false
        try require(try NASExclusiveCopy.resume(stage, control: { pause ? .pause : .proceed },
            fileProgress: { done, _ in if done == 2 { pause = true } }) == .paused, "Could not pause between saved and new files")
        let saved = try NASExclusiveCopy.inspect(stage).entries.filter { !$0.directory && $0.complete }
        try require(saved.count == 2, "Partial tree fixture has the wrong saved inventory")
        var counts: [Int64] = []
        var resetToLeaf = false
        var beganCopy = false
        var writes = 0
        let result = try NASExclusiveCopy.resume(stage, fault: { checkpoint in
            if checkpoint == .wroteUncheckpointedBytes { writes += 1 }
        }, activity: { value in
            if value.phase == .copying { beganCopy = true }
            if beganCopy { return }
            if value.phase == .verifying && value.countsEntries && value.total == 2 { counts.append(value.done) }
            if value.phase == .checkingPartial { resetToLeaf = true }
        })
        try require(result == .completed && writes == 1, "Resuming should write only the unfinished file")
        try require(counts == [0, 1, 2] && !resetToLeaf, "Partial-tree resume must count completed-file rechecks across files")
        for name in names {
            try require(try digest(target.appendingPathComponent(name)) == digest(source.appendingPathComponent(name)),
                        "Partial-tree resume changed \(name)")
        }
        print("PASS NAS partial-tree resume reports cumulative saved-file rechecks before writing only the unfinished file")
    }
    let planningSource = root.appendingPathComponent("PlanningSource.bin")
    let planningTarget = root.appendingPathComponent("PlanningTarget.bin")
    let planningBytes = Data(repeating: 41, count: 8 * 1024 * 1024)
    try planningBytes.write(to: planningSource)
    let initialNames = Set(try fm.contentsOfDirectory(atPath: root.path))
    var checkpoints = 0
    do {
        _ = try NASExclusiveCopy.create(source: planningSource, target: planningTarget, journalParent: root, check: {
            checkpoints += 1
            if checkpoints == 7 { throw DurableFileCopy.Failure.interrupted }
        })
        throw NSError(domain: "Planning ignored pause", code: 1)
    } catch DurableFileCopy.Failure.interrupted {}
    try require(Set(try fm.contentsOfDirectory(atPath: root.path)) == initialNames &&
                Data(contentsOf: planningSource) == planningBytes, "Planning interruption changed the fixture")
    let planned = try NASExclusiveCopy.create(source: planningSource, target: planningTarget, journalParent: root)
    try require(try NASExclusiveCopy.resume(planned) == .completed &&
                Data(contentsOf: planningTarget) == planningBytes, "Explicit restart of planning did not publish exact bytes")
    print("PASS pause inside SMB-engine source hashing leaves no journal or target; explicit retry copies exact bytes")
    do {
        let source = root.appendingPathComponent("WideAttributeSource.bin")
        let target = root.appendingPathComponent("WideAttributeTarget.bin")
        let bytes = Data("Extended attribute names fixture".utf8)
        try bytes.write(to: source)
        let names = (0..<18).map { "com.opencommander.test." + String(repeating: "a", count: 56) + String($0) }
        for (index, name) in names.enumerated() {
            try require(setxattr(source.path, name, [UInt8(index)], 1, 0, XATTR_CREATE) == 0,
                        "Could not seed extended attribute")
        }
        try require(listxattr(source.path, nil, 0, XATTR_NOFOLLOW) > 1024, "Expected the bounded name-list retry")
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        try require(try NASExclusiveCopy.resume(stage) == .completed, "Could not publish the extended-attribute fixture")
        try require(try Data(contentsOf: target) == bytes, "Wide extended-attribute list copy changed the payload")
        for (index, name) in names.enumerated() {
            var actual: UInt8 = 0
            try require(getxattr(target.path, name, &actual, 1, 0, XATTR_NOFOLLOW) == 1 && actual == UInt8(index),
                        "Bounded name-list retry lost an extended attribute")
        }
        print("PASS bounded large extended-attribute name-list retry preserves every attribute and payload byte")
    }
    let webp = Data(base64Encoded: "UklGRh4AAABXRUJQVlA4TBEAAAAvAUAAAAdQqKoUr/+BiOh/AAA=")!
    guard let imageSource = CGImageSourceCreateWithData(webp as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else { throw CocoaError(.fileReadCorruptFile) }
    let jpeg = NSMutableData()
    guard let encoder = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(encoder, image, nil)
    try require(CGImageDestinationFinalize(encoder), "Could not encode own JPEG fixture")
    let imageInput = root.appendingPathComponent("Bildquelle"), imageOutput = root.appendingPathComponent("Bildziel")
    try fm.createDirectory(at: imageInput, withIntermediateDirectories: false)
    let imageNames = ["Grüße.jpg", "日本語.webp"]
    try (jpeg as Data).write(to: imageInput.appendingPathComponent(imageNames[0]))
    try webp.write(to: imageInput.appendingPathComponent(imageNames[1]))
    let imageJob = try NASExclusiveCopy.create(source: imageInput, target: imageOutput, journalParent: root)
    try require(try NASExclusiveCopy.resume(imageJob) == .completed, "Image copy did not complete")
    for name in imageNames {
        let source = imageInput.appendingPathComponent(name), target = imageOutput.appendingPathComponent(name)
        try require(try digest(source) == digest(target), "Image digest mismatch")
        let decoded = CGImageSourceCreateWithURL(target as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        try require(decoded?.width == 2 && decoded?.height == 2, "Published image could not be decoded")
    }
    print("PASS exclusive Unicode JPEG/WebP publication preserves bytes and both images decode")
    for (replace, moving) in [(false, false), (true, false), (false, true), (true, true)] {
        let source = root.appendingPathComponent("UndoCancelSource-\(replace)-\(moving).bin")
        let target = root.appendingPathComponent("UndoCancelTarget-\(replace)-\(moving).bin")
        let bytes = Data(repeating: 117, count: 8 * 1024 * 1024)
        let previous = Data(repeating: 99, count: 8 * 1024 * 1024)
        try bytes.write(to: source)
        if replace { try previous.write(to: target) }
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root, replace: replace, move: moving)
        try require(try NASExclusiveCopy.resume(stage) == .completed, "Undo cancellation fixture did not publish")
        let undo = try NASExclusiveCopy.verifiedUndo(stage)
        let retainedSource = undo.quarantinedSource ?? source
        try require(fm.fileExists(atPath: source.path) != moving, "Move did not retain its source privately")
        let journalBefore = try Data(contentsOf: stage.appendingPathComponent("exclusive.json"))
        let progressBefore = try Data(contentsOf: stage.appendingPathComponent("exclusive-progress-v1.bin"))
        var completeCheckCount = 0
        try undo.verifyUnchangedDestination(checkCancellation: { completeCheckCount += 1 })
        // A late moving check exercises the retained original, after the
        // published target and optional previous destination were verified.
        let boundaries = [2, 4, 8] + (moving ? [completeCheckCount - 8] : [])
        try require(!moving || completeCheckCount >= 24, "Retained move verification lacked blockwise checks")
        for boundary in boundaries {
            var calls = 0, cancelled = false
            do {
                try undo.verifyUnchangedDestination(checkCancellation: {
                    calls += 1
                    if calls == boundary { throw CocoaError(.userCancelled) }
                })
            } catch {
                let value = error as NSError
                try require(value.domain == NSCocoaErrorDomain && value.code == NSUserCancelledError,
                            "Undo publication verification changed the cancellation error")
                cancelled = true
            }
            try require(cancelled && calls == boundary,
                        "Undo publication verification did not forward repeated cancellation checks")
            try require(try digest(retainedSource) == Data(SHA256.hash(data: bytes)) && digest(target) == digest(retainedSource),
                        "Cancelled ownership verification changed source or target")
            try require(fm.fileExists(atPath: source.path) != moving, "Cancelled move verification republished its source")
            try require(try Data(contentsOf: stage.appendingPathComponent("exclusive.json")) == journalBefore &&
                        Data(contentsOf: stage.appendingPathComponent("exclusive-progress-v1.bin")) == progressBefore,
                        "Read-only cancellation changed the durable publication")
            try undo.verifyUnchangedDestination()
        }
        if replace {
            var calls = 0, cancelled = false
            do {
                _ = try NASExclusiveCopy.rootFingerprint(stage.appendingPathComponent("previous"), checkCancellation: {
                    calls += 1
                    if calls == 4 { throw CocoaError(.userCancelled) }
                })
            } catch {
                let value = error as NSError
                try require(value.domain == NSCocoaErrorDomain && value.code == NSUserCancelledError,
                            "Retained-version fingerprint changed cancellation error")
                cancelled = true
            }
            try require(cancelled && calls == 4 && (try digest(stage.appendingPathComponent("previous"))) == Data(SHA256.hash(data: previous)),
                        "Retained-version fingerprint ignored cancellation or changed backup")
            try undo.verifyRecovery()
        }
        let reopened = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(undo))
        try reopened.undo(move: moving)
        let targetRestored = replace ? (try digest(target)) == Data(SHA256.hash(data: previous)) : !fm.fileExists(atPath: target.path)
        try require(targetRestored && (try digest(source)) == Data(SHA256.hash(data: bytes)),
                    "Reopened Undo could not safely retry after cancelled ownership checks")
        print("PASS exclusive publication Undo cancellation checkpoints preserve bytes/journal and permit reopened retry, replace=\(replace), moving=\(moving)")
    }
    if CommandLine.arguments.contains("--publication-undo-cancel-only") { exit(0) }
    // Exercise the same pread path used by resume with actual descriptors,
    // rather than injecting a thrown network error at a checkpoint.
    let readSource = root.appendingPathComponent("ReadSource.bin"), readTarget = root.appendingPathComponent("ReadTarget.bin")
    let readBytes = Data((0..<8192).map { UInt8($0 % 251) })
    try readBytes.write(to: readSource); try readBytes.write(to: readTarget)
    let readFD = open(readSource.path, O_RDONLY), targetFD = open(readTarget.path, O_RDWR)
    try require(readFD >= 0 && targetFD >= 0, "Read fixtures could not be opened")
    defer { close(readFD); close(targetFD) }
    var left = [UInt8](repeating: 0, count: 4096), right = left
    func verifyRead(source: Int32 = readFD, target: Int32 = targetFD, offset: off_t = 0, count: Int = 4096) throws {
        try NASExclusiveCopy.verifyExistingBlock(source: source, target: target, sourceBuffer: &left, targetBuffer: &right, count: count, offset: offset)
    }
    func expectReadError(_ domain: String, _ code: Int, _ body: () throws -> Void) throws {
        do { try body(); throw NSError(domain: "Expected read refusal", code: -1) }
        catch { let value = error as NSError; try require(value.domain == domain && value.code == code, "Wrong read error: \(value)") }
    }
    try verifyRead(offset: 4096)
    left[1] = 1; right[1] = 2
    try verifyRead(count: 0)
    try verifyRead(offset: 8191, count: 1)
    var lastByte: UInt8 = readBytes[8191] ^ 1
    try require(pwrite(targetFD, &lastByte, 1, 8191) == 1, "Could not alter final byte of read fixture")
    try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedTarget.rawValue) {
        try verifyRead(offset: 8191, count: 1)
    }
    print("PASS short block ignores stale buffer bytes and rejects a mismatch in the last byte")
    let closedSource = dup(readFD); try require(closedSource >= 0, "dup source failed"); close(closedSource)
    try expectReadError(NSPOSIXErrorDomain, Int(EBADF)) { try verifyRead(source: closedSource) }
    let closedTarget = dup(targetFD); try require(closedTarget >= 0, "dup target failed"); close(closedTarget)
    try expectReadError(NSPOSIXErrorDomain, Int(EBADF)) { try verifyRead(target: closedTarget) }
    try expectReadError(NSPOSIXErrorDomain, Int(EBADF)) { _ = try NASExclusiveCopy.owner(closedTarget) }
    try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedTarget.rawValue) {
        _ = try NASExclusiveCopy.owner(targetFD)
    }
    var changed: UInt8 = 255
    try require(pwrite(targetFD, &changed, 1, 0) == 1, "Could not alter owned read fixture")
    try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedTarget.rawValue) { try verifyRead() }
    try require(ftruncate(targetFD, 100) == 0, "Could not truncate owned target fixture")
    try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedTarget.rawValue) { try verifyRead() }
    try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedSource.rawValue) { try verifyRead(offset: 8192) }
    try require(try Data(contentsOf: readSource) == readBytes, "Read verification changed its source")
    print("PASS actual pread errors retain EBADF for either descriptor; changed bytes and source/target EOF remain distinct refusals")
    print("PASS failed ownership-marker syscall retains EBADF; a missing marker is an integrity refusal")
    fflush(stdout)
    try expectReadError(NSPOSIXErrorDomain, Int(EBADF)) {
        try readBytes.withUnsafeBytes { try NASExclusiveCopy.writeAll(readFD, bytes: $0, offset: 0) }
    }
    try expectReadError(NSPOSIXErrorDomain, Int(EBADF)) { try NASExclusiveCopy.synchronize(closedTarget) }
    for unavailable in [ENOTSUP, EOPNOTSUPP, ENOSYS] {
        try NASExclusiveCopy.synchronize(readFD, refreshingReadCache: true) { _ in errno = unavailable; return -1 }
        try expectReadError(NSPOSIXErrorDomain, Int(unavailable)) {
            try NASExclusiveCopy.synchronize(targetFD) { _ in errno = unavailable; return -1 }
        }
    }
    for error in [EIO, ENOTCONN, EBADF] {
        try expectReadError(NSPOSIXErrorDomain, Int(error)) {
            try NASExclusiveCopy.synchronize(readFD, refreshingReadCache: true) { _ in errno = error; return -1 }
        }
    }
    var flushAttempts = 0
    try expectReadError(NSPOSIXErrorDomain, Int(EAGAIN)) {
        try NASExclusiveCopy.synchronize(targetFD) { _ in
            flushAttempts += 1
            errno = EAGAIN
            return -1
        }
    }
    try require(flushAttempts == 1, "Retry for a temporary SMB flush must not apply to a local descriptor")
    print("PASS unsupported SMB read cache flush is optional; write flush and real read errors still fail")
    for code: POSIXErrorCode in [.ENXIO, .ENODEV] {
        let error = POSIXError(code)
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                              userInfo: [NSUnderlyingErrorKey: error])
        try require(NASExclusiveCopy.isConnectionFailure(error) && NASExclusiveCopy.isConnectionFailure(wrapped),
                    "Removed SMB device must keep its reconnect classification")
    }
    for code: POSIXErrorCode in [.ENOENT, .EACCES] {
        try require(!NASExclusiveCopy.isConnectionFailure(POSIXError(code)),
                    "Missing files or denied permissions are not proof of disconnection")
    }
    print("PASS removed SMB device errors request reconnect; missing files and permission failures stay distinct")
    try expectReadError(NSPOSIXErrorDomain, Int(EBADF)) {
        try NASExclusiveCopy.writeMetadata { fchmod(closedTarget, 0o600) }
    }
    for code in [EIO, ENOTCONN, EACCES, ENOSPC] {
        try expectReadError(NSPOSIXErrorDomain, Int(code)) {
            try NASExclusiveCopy.writeMetadata { errno = code; return -1 }
        }
    }
    for code in [ENOTSUP, EOPNOTSUPP, ENOSYS] {
        try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.unsupported.rawValue) {
            try NASExclusiveCopy.writeMetadata { errno = code; return -1 }
        }
    }
    var metadataAttempts = 0
    try NASExclusiveCopy.writeMetadata {
        metadataAttempts += 1
        if metadataAttempts == 1 { errno = EINTR; return -1 }
        return fchmod(targetFD, 0o600)
    }
    try require(metadataAttempts == 2, "Interrupted metadata write did not retry")
    print("PASS metadata writes retry EINTR and distinguish network, disk, permission and unsupported failures")
    try readBytes.withUnsafeBytes { try NASExclusiveCopy.writeAll(targetFD, bytes: $0, offset: 0) }
    try NASExclusiveCopy.synchronize(targetFD)
    try require(try Data(contentsOf: readTarget) == readBytes, "Checked write/flush changed bytes")
    try runChild("--write-limit-owned", stage: root.appendingPathComponent("LimitedWrite.bin"))
    try require(try Data(contentsOf: readSource) == readBytes, "Write failure altered source fixture")
    print("PASS real readonly-write/closed-flush EBADF and partial-write EFBIG retain system errors; checked writes/flush preserve exact bytes")
    fflush(stdout)
    let changedDestination = root.appendingPathComponent("ChangedDuringWrite.bin")
    let changedStage = try NASExclusiveCopy.create(source: readSource, target: changedDestination, journalParent: root)
    try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedTarget.rawValue) {
        _ = try NASExclusiveCopy.resume(changedStage, fault: { event in
            if event == .wroteUncheckpointedBytes {
                let writer = try FileHandle(forWritingTo: changedDestination)
                defer { try? writer.close() }
                try writer.seek(toOffset: 4096)
                try writer.write(contentsOf: Data([255]))
                try writer.synchronize()
            }
        })
    }
    try require(try NASExclusiveCopy.inspect(changedStage).state != .completed, "Changed target was marked completed")
    try require(try Data(contentsOf: readSource) == readBytes, "Changed target altered the original source")
    print("PASS final verification identifies changed destination and leaves the source and unfinished journal intact")
    fflush(stdout)
    let transientSource = root.appendingPathComponent("TransientSource.bin")
    let transientTarget = root.appendingPathComponent("TransientTarget.bin")
    let originalByte = Data([21])
    let changedByte = Data([23])
    try originalByte.write(to: transientSource)
    let transientStage = try NASExclusiveCopy.create(source: transientSource, target: transientTarget, journalParent: root)
    let sourceWriter = try FileHandle(forWritingTo: transientSource)
    defer { try? sourceWriter.close() }
    var mutationError: Error?
    try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedSource.rawValue) {
        _ = try NASExclusiveCopy.resume(transientStage, fault: { event in
            if event == .wroteUncheckpointedBytes {
                try sourceWriter.seek(toOffset: 0)
                try sourceWriter.write(contentsOf: originalByte)
                try sourceWriter.synchronize()
            }
        }, activity: { event in
            if event.phase == .copying {
                do {
                    try sourceWriter.seek(toOffset: 0)
                    try sourceWriter.write(contentsOf: changedByte)
                    try sourceWriter.synchronize()
                } catch { mutationError = error }
            }
        })
    }
    if let mutationError { throw mutationError }
    try require(try NASExclusiveCopy.inspect(transientStage).state != .completed &&
                Data(contentsOf: transientSource) == originalByte && Data(contentsOf: transientTarget) == changedByte,
                "Transient source read lost the original or published a successful receipt")
    print("PASS NAS detects mismatched input read for the write even after the source returns to its original bytes")
    let wrongTarget = root.appendingPathComponent("WrongVolume.bin")
    let wrongStage = try NASExclusiveCopy.create(source: readSource, target: wrongTarget, journalParent: root)
    var wrongJournal = try NASExclusiveCopy.inspect(wrongStage)
    wrongJournal.targetVolume = "smb:wrong-volume"
    let wrongJournalURL = wrongStage.appendingPathComponent("exclusive.json")
    let wrongBytes = try JSONEncoder().encode(wrongJournal)
    try wrongBytes.write(to: wrongJournalURL)
    let wrongEntries = try Set(fm.contentsOfDirectory(atPath: wrongStage.path))
    try expectReadError(DurableFileCopy.Failure.errorDomain, DurableFileCopy.Failure.targetVolumeChanged.rawValue) {
        _ = try NASExclusiveCopy.resume(wrongStage, control: { .cancel })
    }
    try require(try Set(fm.contentsOfDirectory(atPath: wrongStage.path)) == wrongEntries &&
                !wrongEntries.contains("lock") && !wrongEntries.contains("exclusive-progress-v1.bin") &&
                Data(contentsOf: wrongJournalURL) == wrongBytes && !SafeFileOperations.exists(wrongTarget),
                "Wrong NAS target received a lock, progress, journal write or output")
    print("PASS NAS Cancel reconciliation refuses wrong target volume before any stage writes")
    fflush(stdout)
    for displaced in [false, true] {
        let source = root.appendingPathComponent("CancelBeforeReplacementSource-\(displaced)")
        let target = root.appendingPathComponent("CancelBeforeReplacementTarget-\(displaced)")
        let previous = Data("previous file still authoritative".utf8)
        try Data("replacement source".utf8).write(to: source)
        try previous.write(to: target)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root, replace: true)
        if displaced {
            do {
                _ = try NASExclusiveCopy.resume(stage, fault: { if $0 == .retainedPrevious { throw POSIXError(.ENOTCONN) } })
                throw NSError(domain: "Backup checkpoint missing", code: 1)
            } catch let error as POSIXError { try require(error.code == .ENOTCONN, "Wrong backup fault") }
            try require(!fm.fileExists(atPath: target.path), "Previous target was not displaced")
        } else {
            let token = Data((try NASExclusiveCopy.inspect(stage)).id.utf8)
            try require(token.withUnsafeBytes {
                setxattr(target.path, "com.opencommander.replace-lock", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
            } == 0, "Could not seed interrupted claim on owned fixture")
        }
        let cancelled = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
        try require(cancelled == .cancelled && Data(contentsOf: target) == previous &&
                    NASExclusiveCopy.summary(stage).cancelledPayloadDiscarded,
                    "Cancel did not preserve or restore previous target")
        try require(getxattr(target.path, "com.opencommander.replace-lock", nil, 0, 0, XATTR_NOFOLLOW) == -1 &&
                    errno == ENOATTR, "Old replacement claim stayed at the public target")
        print("PASS NAS replacement Cancel preserves previous target \(displaced ? "after lost displacement reply" : "before displacement")")
        fflush(stdout)
    }
    do {
        let source = root.appendingPathComponent("CancelReplacementTreeSource", isDirectory: true)
        let target = root.appendingPathComponent("CancelReplacementTreeTarget", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        let replacement = Data(repeating: 17, count: 1024 * 1024 + 37)
        let previous = Data(repeating: 65, count: 1024 * 1024 + 59)
        try replacement.write(to: source.appendingPathComponent("New.bin"))
        try previous.write(to: target.appendingPathComponent("Old.bin"))
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root, replace: true)
        var copied: Int64 = 0
        let paused = try NASExclusiveCopy.resume(stage, control: { copied == 0 ? .proceed : .pause }, progress: { copied = $0 })
        try require(paused == .paused && copied == 1024 * 1024, "Expected visible replacing partial")
        let foreign = target.appendingPathComponent("Foreign.txt")
        let foreignBytes = Data("unrelated data in published name".utf8)
        try foreignBytes.write(to: foreign)
        try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.conflict.rawValue) {
            _ = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
        }
        let backup = stage.appendingPathComponent("previous/Old.bin")
        try require(try Data(contentsOf: foreign) == foreignBytes && Data(contentsOf: backup) == previous,
                    "Blocked restore changed foreign data or backup")
        try fm.removeItem(at: foreign)
        do {
            _ = try NASExclusiveCopy.resume(stage, control: { .cancel }, fault: {
                if $0 == .wroteUncheckpointedBytes { throw POSIXError(.ENOTCONN) }
            }, discardCancelledPayload: true)
            throw NSError(domain: "Restore payload checkpoint missing", code: 1)
        } catch let error as POSIXError { try require(error.code == .ENOTCONN, "Wrong restore write fault") }
        let before = try NASExclusiveCopy.inspect(stage)
        try require(before.cancelRestore != nil && before.cancelCleanupDone != true,
                    "Incomplete restore lost its durable child identity")
        do {
            _ = try NASExclusiveCopy.resume(stage, control: { .cancel }, fault: {
                if $0 == .cancelRestoredPrevious { throw POSIXError(.ENOTCONN) }
            }, discardCancelledPayload: true)
            throw NSError(domain: "Restore acknowledgement checkpoint missing", code: 1)
        } catch let error as POSIXError { try require(error.code == .ENOTCONN, "Wrong restore acknowledgement fault") }
        try runChild("--finish-cancel-owned", stage: stage)
        try require(try NASExclusiveCopy.inspect(stage).cancelRestore == before.cancelRestore &&
                    Set(fm.contentsOfDirectory(atPath: target.path)) == Set(["Old.bin"]) &&
                    Data(contentsOf: target.appendingPathComponent("Old.bin")) == previous &&
                    Data(contentsOf: backup) == previous && Data(contentsOf: source.appendingPathComponent("New.bin")) == replacement,
                    "Replacement rollback altered previous data or source")
        print("PASS NAS replacement Cancel preserves foreign sibling, resumes same restore child after two interruptions, and returns previous tree")
        fflush(stdout)
    }
    do {
        let source = root.appendingPathComponent("ModifiedBackupSource")
        let target = root.appendingPathComponent("ModifiedBackupTarget")
        let replacement = Data(repeating: 19, count: 1024 * 1024 + 11)
        try replacement.write(to: source)
        try Data("original backup".utf8).write(to: target)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root, replace: true)
        var copied: Int64 = 0
        _ = try NASExclusiveCopy.resume(stage, control: { copied == 0 ? .proceed : .pause }, progress: { copied = $0 })
        let backup = stage.appendingPathComponent("previous")
        let altered = Data("externally changed backup".utf8)
        try altered.write(to: backup)
        try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedTarget.rawValue) {
            _ = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
        }
        try require(try Data(contentsOf: target) == replacement.prefix(1024 * 1024) &&
                    Data(contentsOf: backup) == altered && Data(contentsOf: source) == replacement,
                    "Failed previous-version proof changed the visible partial or backup")
        print("PASS NAS replacement Cancel refuses altered backup before removing visible partial")
        fflush(stdout)
    }
    do {
        let source = root.appendingPathComponent("VisibleCancelSource.bin")
        let target = root.appendingPathComponent("VisibleCancelTarget.bin")
        let sourceBytes = Data(repeating: 42, count: 1024 * 1024 + 33)
        try sourceBytes.write(to: source)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        var bytes: Int64 = 0
        let paused = try NASExclusiveCopy.resume(stage, control: { bytes == 0 ? .proceed : .pause },
                                                 progress: { bytes = $0 })
        try require(paused == .paused && bytes == 1024 * 1024, "Expected publicly visible partial")
        let owned = root.appendingPathComponent("TemporarilyRetainedOwned.bin")
        try fm.moveItem(at: target, to: owned)
        let foreignBytes = Data("unrelated public occupant".utf8)
        try foreignBytes.write(to: target)
        try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedTarget.rawValue) {
            _ = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
        }
        try require(try Data(contentsOf: target) == foreignBytes, "Cancelled a foreign public file")
        try fm.removeItem(at: target)
        try fm.moveItem(at: owned, to: target)
        do {
            _ = try NASExclusiveCopy.resume(stage, control: { .cancel }, fault: {
                if $0 == .cancelRetiredOutput { throw POSIXError(.ENOTCONN) }
            }, discardCancelledPayload: true)
            throw NSError(domain: "Cancel retirement checkpoint not reached", code: 1)
        } catch let error as POSIXError { try require(error.code == .ENOTCONN, "Unexpected retirement fault") }
        let retired = stage.appendingPathComponent("cancelled-output")
        try require(try Data(contentsOf: retired) == sourceBytes.prefix(1024 * 1024) &&
                    !fm.fileExists(atPath: target.path), "Retired owned partial was lost after interruption")
        try foreignBytes.write(to: target)
        try runChild("--finish-cancel-owned", stage: stage)
        try require(!fm.fileExists(atPath: retired.path) && (try Data(contentsOf: target)) == foreignBytes &&
                    (try Data(contentsOf: source)) == sourceBytes, "Cold cleanup removed unrelated data")
        let repeated = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
        try require(repeated == .cancelled && (try NASExclusiveCopy.summary(stage)).bytes == 0,
                    "Replayed cleanup fabricated new data")
        print("PASS NAS visible-file Cancel refuses replacement, cold-retries private retirement and preserves new public occupant")
        fflush(stdout)
    }
    do {
        let source = root.appendingPathComponent("VisibleCancelTree", isDirectory: true)
        let target = root.appendingPathComponent("VisibleCancelTreeTarget", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        let first = Data("fully copied owned leaf".utf8)
        let last = Data(repeating: 53, count: 1024 * 1024 + 17)
        try first.write(to: source.appendingPathComponent("A.txt"))
        try last.write(to: source.appendingPathComponent("Z.bin"))
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        var bytes: Int64 = 0
        let paused = try NASExclusiveCopy.resume(stage, control: { bytes > 1024 * 1024 ? .pause : .proceed },
                                                 progress: { bytes = $0 })
        try require(paused == .paused && bytes == 1024 * 1024 + Int64(first.count), "Expected two private proofs for visible leaves")
        let foreign = target.appendingPathComponent("Foreign", isDirectory: true)
        try fm.createDirectory(at: foreign, withIntermediateDirectories: false)
        let foreignBytes = Data("must stay public".utf8)
        try foreignBytes.write(to: foreign.appendingPathComponent("Keep.txt"))
        var retired = 0
        do {
            _ = try NASExclusiveCopy.resume(stage, control: { .cancel }, fault: {
                if $0 == .cancelRetiredOutput {
                    retired += 1
                    if retired == 2 { throw POSIXError(.ENOTCONN) }
                }
            }, discardCancelledPayload: true)
            throw NSError(domain: "Tree interruption checkpoint not reached", code: 1)
        } catch let error as POSIXError { try require(error.code == .ENOTCONN, "Unexpected tree retirement fault") }
        let replacement = target.appendingPathComponent("Z.bin")
        try foreignBytes.write(to: replacement)
        let stopped = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
        try require(stopped == .cancelled && !(try NASExclusiveCopy.summary(stage)).cancelledPayloadDiscarded &&
                    Set(try fm.contentsOfDirectory(atPath: target.path)) == Set(["Foreign", "Z.bin"]) &&
                    (try Data(contentsOf: replacement)) == foreignBytes &&
                    (try Data(contentsOf: foreign.appendingPathComponent("Keep.txt"))) == foreignBytes &&
                    (try Data(contentsOf: source.appendingPathComponent("A.txt"))) == first &&
                    (try Data(contentsOf: source.appendingPathComponent("Z.bin"))) == last,
                    "Tree cleanup modified foreign entries, source or remaining public directory")
        let repeated = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
        try require(repeated == .cancelled && (try Data(contentsOf: replacement)) == foreignBytes,
                    "Tree cleanup replay touched a new public occupant")
        print("PASS NAS visible-tree Cancel retries between leaves, removes owned partial and completed files, retains foreign directory and reused name")
        let emptyAfter = root.appendingPathComponent("FullyOwnedTreeTarget", isDirectory: true)
        let ownedStage = try NASExclusiveCopy.create(source: source, target: emptyAfter, journalParent: root)
        bytes = 0
        _ = try NASExclusiveCopy.resume(ownedStage, control: { bytes > 1024 * 1024 ? .pause : .proceed },
                                       progress: { bytes = $0 })
        let clean = try NASExclusiveCopy.resume(ownedStage, control: { .cancel }, discardCancelledPayload: true)
        try require(clean == .cancelled && (try NASExclusiveCopy.summary(ownedStage)).cancelledPayloadDiscarded &&
                    !fm.fileExists(atPath: emptyAfter.path), "Empty owned tree was not cleaned")
        print("PASS NAS visible-tree Cancel removes now-empty owned directories without recursive deletion")
        fflush(stdout)
    }
    let source = root.appendingPathComponent("Source"), target = root.appendingPathComponent("Target")
    try fm.createDirectory(at: source, withIntermediateDirectories: false)
    let bytes = Data((0..<(8 * 1024 * 1024 + 17)).map { UInt8($0 % 251) })
    try bytes.write(to: source.appendingPathComponent(".Payload.bin"))
    for index in 0..<1000 { try Data().write(to: source.appendingPathComponent(String(format: "Small-%04d.txt", index))) }
    var planningCounts: [Int] = []
    let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root,
                                           planningProgress: { planningCounts.append($0) })
    try require(planningCounts == Array(1...1001) && !fm.fileExists(atPath: target.path),
                "NAS planning did not report each prepared file without publishing the target")
    let inventory = stage.appendingPathComponent("exclusive.json"), before = try digest(inventory)
    var copied: Int64 = 0
    try require(try NASExclusiveCopy.resume(stage, control: { copied >= 1024 * 1024 ? .pause : .proceed }, progress: { copied = $0 }) == .paused, "Pause not acknowledged")
    try require(try digest(inventory) == before, "Progress rewrites the complete inventory instead of a bounded durable delta")
    let log = stage.appendingPathComponent("exclusive-progress-v1.bin")
    let length = try log.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    try require(length > 0 && length < 8192, "One-chunk checkpoint is not bounded independently of the thousand-entry inventory")
    print("PASS thousand-entry NAS progress keeps immutable inventory; first chunk log \(length) bytes")
    let handle = try FileHandle(forWritingTo: log); try handle.seekToEnd(); try handle.write(contentsOf: Data([0x32, 0])); try handle.synchronize(); try handle.close()
    let tornLength = try log.resourceValues(forKeys: [.fileSizeKey]).fileSize
    try require(try NASExclusiveCopy.inspect(stage).state == .paused, "A torn final record discarded the preceding durable pause")
    try require(try log.resourceValues(forKeys: [.fileSizeKey]).fileSize == tornLength, "Read-only journal inspection repaired its storage")
    try runChild("--resume-owned", stage: stage)
    try require(try digest(inventory) == before, "Cold resume rewrote immutable inventory")
    try require(try digest(target.appendingPathComponent(".Payload.bin")) == digest(source.appendingPathComponent(".Payload.bin")), "Cold prefix validation lost exact bytes")
    try require(try fm.contentsOfDirectory(atPath: target.path).count == 1001, "Cold tree resume lost entries")
    print("PASS torn delta tail is passive on inspection; locked cold resume recovers exact source/tree without inventory rewrites")

    do {
        let source = root.appendingPathComponent("SingleBlockSource.bin")
        let target = root.appendingPathComponent("SingleBlockTarget.bin")
        let expected = Data(bytes.prefix(4097))
        try expected.write(to: source)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        var observedOffset: Int64?
        let outcome = try NASExclusiveCopy.resume(stage, fault: { event in
            if event == .readDestinationBlock { observedOffset = try NASExclusiveCopy.summary(stage).bytes }
        })
        try require(outcome == .completed && observedOffset == 0 &&
                    NASExclusiveCopy.summary(stage).bytes == expected.count && Data(contentsOf: target) == expected,
                    "Last block was checkpointed before verification or completion lost its offset")
        let retry = root.appendingPathComponent("SingleBlockRetry.bin")
        let retryStage = try NASExclusiveCopy.create(source: source, target: retry, journalParent: root)
        try expectReadError(NSPOSIXErrorDomain, Int(ENOTCONN)) {
            _ = try NASExclusiveCopy.resume(retryStage, fault: { event in
                if event == .readDestinationBlock { throw POSIXError(.ENOTCONN) }
            })
        }
        let interrupted = try NASExclusiveCopy.inspect(retryStage)
        try require(interrupted.entries[0].offset == expected.count && !interrupted.entries[0].complete,
                    "Verification failure lost the synced final offset or recorded premature completion")
        try runChild("--resume-owned", stage: retryStage)
        try require(try Data(contentsOf: retry) == expected, "Cold verification retry changed the final bytes")
        print("PASS final block and verification share one durable record on success; failure preserves retryable offset")

        let enlarged = root.appendingPathComponent("SingleBlockEnlarged.bin")
        let enlargedStage = try NASExclusiveCopy.create(source: source, target: enlarged, journalParent: root)
        var extended = false
        var reportedPath: String?
        do {
            _ = try NASExclusiveCopy.resume(enlargedStage, fault: { event in
                guard event == .readDestinationBlock, !extended else { return }
                let handle = try FileHandle(forWritingTo: enlarged)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: Data([0x42]))
                try handle.synchronize()
                extended = true
            }, targetReadbackFailure: { reportedPath = $0 })
            throw NSError(domain: "Accepted the expected prefix of an enlarged target", code: 1)
        } catch NASExclusiveCopy.Failure.changedTarget {}
        try require(extended && reportedPath == "" && !(try NASExclusiveCopy.inspect(enlargedStage)).entries[0].complete &&
                    Data(contentsOf: enlarged) == expected + Data([0x42]) && Data(contentsOf: source) == expected,
                    "Bounded verification failed to reject or preserve an extended target")
        print("PASS bounded target readback rejects growth after the final expected block, without overwriting it")
    }

    do {
        let source = root.appendingPathComponent("TaggedCreationSource.txt")
        let destination = root.appendingPathComponent("TaggedCreationTarget.txt")
        let saved = root.appendingPathComponent("TaggedCreationOriginal.txt")
        let content = Data("exact crash-window recovery\n".utf8)
        try content.write(to: source, options: .withoutOverwriting)
        let stage = try NASExclusiveCopy.create(source: source, target: destination, journalParent: root)
        try runChild("--crash-tagged-file", stage: stage)
        let initial = try NASExclusiveCopy.inspect(stage)
        try require(!initial.entries[0].owned && initial.entries[0].offset == 0 &&
                    Data(contentsOf: destination).isEmpty, "The killed process missed the uncheckpointed creation window")

        // A different inode at exactly the same path cannot borrow the proof,
        // even when its bytes are empty and the whole marker was copied.
        let marker = "com.opencommander.exclusive-copy"
        var buffer = [UInt8](repeating: 0, count: 128)
        let size = getxattr(destination.path, marker, &buffer, buffer.count, 0, XATTR_NOFOLLOW)
        try require(size > 0, "The original target lost its ownership marker")
        try fm.moveItem(at: destination, to: saved)
        try Data().write(to: destination, options: .withoutOverwriting)
        try require(setxattr(destination.path, marker, buffer, size, 0, XATTR_NOFOLLOW) == 0,
                    "Could not seed the owned copied-marker counterexample")
        do {
            _ = try NASExclusiveCopy.resume(stage)
            throw NSError(domain: "A substituted file borrowed the creation proof", code: 1)
        } catch NASExclusiveCopy.Failure.conflict { }
        try require(try Data(contentsOf: destination).isEmpty && !NASExclusiveCopy.inspect(stage).entries[0].owned,
                    "Refusing the replacement changed the file or its checkpoint")
        try fm.removeItem(at: destination)
        try fm.moveItem(at: saved, to: destination)
        try runChild("--resume-owned", stage: stage)
        try require(try Data(contentsOf: destination) == content && Data(contentsOf: source) == content,
                    "Resuming the original tagged file failed to preserve exact bytes")
        _ = try NASExclusiveCopy.verifiedUndo(stage)
        print("PASS actual SIGKILL after file creation proof; copied marker refusal and exact cold resume")
    }

    for mode in ["crash", "crash-final", "legacy", "corrupt", "changed-base", "symlink-log", "fifo-log", "fifo-base"] {
        let file = root.appendingPathComponent(mode + ".bin"), destination = root.appendingPathComponent(mode + "-target.bin")
        try (mode == "crash-final" ? Data(bytes.prefix(1024 * 1024)) : bytes).write(to: file)
        let job = try NASExclusiveCopy.create(source: file, target: destination, journalParent: root)
        if mode.hasPrefix("crash") {
            try runChild("--crash-owned", stage: job); try runChild("--resume-owned", stage: job)
            try require(try digest(destination) == digest(file), "SIGKILL prefix recovery changed bytes")
            let completed = try NASExclusiveCopy.inspect(job)
            try require(completed.entries.allSatisfy { $0.complete && $0.offset == $0.size }, "Uncheckpointed final block did not advance durable completion offset")
            _ = try NASExclusiveCopy.verifiedUndo(job)
            print("PASS actual SIGKILL \(mode) after flushed target bytes before checkpoint, exact cold prefix and verified completion/Undo record")
        } else {
            var done: Int64 = 0
            _ = try NASExclusiveCopy.resume(job, control: { done > 0 ? .pause : .proceed }, progress: { done = $0 })
            let delta = job.appendingPathComponent("exclusive-progress-v1.bin")
            if mode == "legacy" {
                let legacy = try NASExclusiveCopy.inspect(job)
                try JSONEncoder().encode(legacy).write(to: job.appendingPathComponent("exclusive.json"), options: .atomic)
                // Our synthetic checkpoint is now exactly the prior version2
                // full-journal shape. Only its own redundant test log is removed.
                try fm.removeItem(at: delta)
                try runChild("--resume-owned", stage: job)
                try require(try digest(destination) == digest(file), "Legacy checkpoint migration changed bytes")
                print("PASS legacy version2 paused full-inventory checkpoint migrates and resumes exact original target")
            } else {
                if mode.hasPrefix("fifo-") {
                    let file = mode == "fifo-log" ? delta : job.appendingPathComponent("exclusive.json")
                    try fm.moveItem(at: file, to: root.appendingPathComponent("Own-Saved-" + mode))
                    try require(mkfifo(file.path, 0o600) == 0, "Could not create own FIFO fixture")
                } else if mode == "changed-base" {
                    let inventory = job.appendingPathComponent("exclusive.json")
                    var data = try Data(contentsOf: inventory); data.append(32); try data.write(to: inventory)
                } else if mode == "symlink-log" {
                    let saved = root.appendingPathComponent("Own-Saved-Progress.bin")
                    try fm.moveItem(at: delta, to: saved)
                    try fm.createSymbolicLink(atPath: delta.path, withDestinationPath: saved.path)
                } else {
                    var data = try Data(contentsOf: delta); data[data.count - 1] ^= 1; try data.write(to: delta)
                }
                let targetBefore = try digest(destination)
                var refused = false
                if mode.hasPrefix("fifo-") { try runChild("--refuse-owned", stage: job); refused = true }
                else { do { _ = try NASExclusiveCopy.resume(job) } catch { refused = true } }
                try require(refused && (try digest(destination)) == targetBefore, "Corrupt committed delta was accepted or target mutated")
                print("PASS \(mode) journal refuses without changing target or source")
            }
        }
    }
    do {
        let source = root.appendingPathComponent("LinkedResumeSource.bin")
        let target = root.appendingPathComponent("LinkedResumeTarget.bin")
        let alias = root.appendingPathComponent("LinkedResumeAlias.bin")
        let bytes = Data(repeating: 0x52, count: 3 * 1024 * 1024)
        try bytes.write(to: source, options: .withoutOverwriting)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        var written: Int64 = 0
        let paused = try NASExclusiveCopy.resume(stage, control: { written == 0 ? .proceed : .pause },
                                                 progress: { written = $0 })
        try require(paused == .paused && written > 0 && written < bytes.count, "Expected a partial target")
        try fm.linkItem(at: target, to: alias)
        do {
            _ = try NASExclusiveCopy.resume(stage)
            throw NSError(domain: "Resume wrote through a second name for the partial target", code: 1)
        } catch NASExclusiveCopy.Failure.changedTarget { }
        try require(try Data(contentsOf: alias) == bytes.prefix(Int(written)) &&
                    Data(contentsOf: target) == Data(contentsOf: alias),
                    "Resume changed bytes visible through an external alias")
        try fm.removeItem(at: alias)
        do {
            _ = try NASExclusiveCopy.resume(stage, fault: { event in
                if event == .verifiedExistingBytes { try fm.linkItem(at: target, to: alias) }
            })
            throw NSError(domain: "Resume appended after a second name appeared during prefix verification", code: 1)
        } catch NASExclusiveCopy.Failure.changedTarget { }
        try require(try Data(contentsOf: alias) == bytes.prefix(Int(written)) &&
                    Data(contentsOf: target) == Data(contentsOf: alias),
                    "Resume appended to a target linked after it was opened")
        try fm.removeItem(at: alias)
        try require(try NASExclusiveCopy.resume(stage) == .completed &&
                    Data(contentsOf: target) == bytes && Data(contentsOf: source) == bytes,
                    "The same job could not resume after removal of the alias")
        print("PASS NAS Resume refuses a hard-linked partial target and safely retries after unlink")
    }
    do {
        let source = root.appendingPathComponent("CompletedPrefixSource", isDirectory: true)
        let target = root.appendingPathComponent("CompletedPrefixTarget", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        for index in 0..<40 {
            try Data([UInt8(index)]).write(to: source.appendingPathComponent(String(format: "%02d.txt", index)))
        }
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        var filesDone = 0
        let paused = try NASExclusiveCopy.resume(stage, control: { filesDone >= 30 ? .pause : .proceed },
                                                 fileProgress: { done, _ in filesDone = done })
        try require(paused == .paused && filesDone == 30, "Expected a durably completed prefix of 30 files")
        let journal = stage.appendingPathComponent("exclusive-progress-v1.bin")
        let oldSize = try Data(contentsOf: journal).count
        var verified = 0, separateSourceReads = 0
        let pausedAgain = try NASExclusiveCopy.resume(stage, control: { verified >= 30 ? .pause : .proceed }, fault: {
            if $0 == .readDestinationBlock { verified += 1 }
            if $0 == .readSourceBlock { separateSourceReads += 1 }
        })
        let extra = try Data(contentsOf: journal).dropFirst(oldSize)
        try require(pausedAgain == .paused && verified == 30 && extra.count > 36,
                    "Resume did not reverify the completed prefix with responsive Pause")
        let payloadSize = extra.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        try require(extra.count == payloadSize + 36, "Revalidating completed leaves must append only the pause checkpoint")
        try require(separateSourceReads == 0, "Completed leaves repeated the source preflight used before writing")
        let sourceLeaf = source.appendingPathComponent("00.txt")
        let targetLeaf = target.appendingPathComponent("00.txt")
        // Model a bit flip in a completed destination while keeping its
        // original ownership marker and inode, as in the SMB endurance test.
        do {
            let targetFD = open(targetLeaf.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            try require(targetFD >= 0, "Could not open owned completed target")
            defer { close(targetFD) }
            var altered: UInt8 = 2
            try require(pwrite(targetFD, &altered, 1, 0) == 1 && fsync(targetFD) == 0,
                        "Could not alter the owned completed target")
            do {
                _ = try NASExclusiveCopy.resume(stage)
                throw NSError(domain: "Resume accepted an altered completed target", code: 1)
            } catch NASExclusiveCopy.Failure.changedTarget { }
            try require(try Data(contentsOf: sourceLeaf) == Data([0]) && Data(contentsOf: targetLeaf) == Data([altered]),
                        "Stopped resume changed the original or the altered copy")
            var restored: UInt8 = 0
            try require(pwrite(targetFD, &restored, 1, 0) == 1 && fsync(targetFD) == 0,
                        "Could not restore the exact test byte")
            var restoredLeafVerified = false
            let restoredState = try NASExclusiveCopy.resume(stage, control: { restoredLeafVerified ? .pause : .proceed },
                                                            fault: { event in
                if event == .readDestinationBlock { restoredLeafVerified = true }
            })
            try require(restoredState == .paused && restoredLeafVerified,
                        "Original journal did not accept and reverify the restored target")
            print("PASS completed NAS target bit flip is refused and its restored bytes can resume")
        }
        var originalMetadata = stat()
        try require(stat(sourceLeaf.path, &originalMetadata) == 0, "Could not read the test source timestamps")
        let substituted = Data([255])
        try substituted.write(to: sourceLeaf)
        try substituted.write(to: targetLeaf)
        do {
            _ = try NASExclusiveCopy.resume(stage)
            throw NSError(domain: "Resume accepted identical changes to both completed files", code: 1)
        } catch NASExclusiveCopy.Failure.changedSource { }
        try require(try Data(contentsOf: sourceLeaf) == substituted && Data(contentsOf: targetLeaf) == substituted,
                    "Resume changed a completed leaf whose original digest failed")
        try Data([0]).write(to: sourceLeaf)
        try Data([0]).write(to: targetLeaf)
        let times = [originalMetadata.st_atimespec, originalMetadata.st_mtimespec]
        try require(utimensat(AT_FDCWD, sourceLeaf.path, times, 0) == 0, "Could not restore the test source timestamps")
        try runChild("--resume-owned", stage: stage)
        for index in 0..<40 {
            let name = String(format: "%02d.txt", index)
            try require(try Data(contentsOf: target.appendingPathComponent(name)) == Data([UInt8(index)]),
                        "Resuming the tree changed final bytes")
        }
        print("PASS NAS resume verifies completed leaves without rewriting their durable checkpoints")
        print("PASS completed NAS leaves omit write preflight and still reject matching source and target changes")
    }
    for cancel in [false, true] {
        let source = root.appendingPathComponent(cancel ? "prefix-cancel-source.bin" : "prefix-pause-source.bin")
        let target = root.appendingPathComponent(cancel ? "prefix-cancel-target.bin" : "prefix-pause-target.bin")
        try bytes.write(to: source)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        var copied: Int64 = 0
        _ = try NASExclusiveCopy.resume(stage, control: { copied >= 3 * 1024 * 1024 ? .pause : .proceed }, progress: { copied = $0 })
        let before = try digest(target)
        var checked = 0, checks: [DurableFileCopy.Activity] = []
        let state = try NASExclusiveCopy.resume(stage, control: { checked > 0 ? (cancel ? .cancel : .pause) : .proceed }, fault: { event in
            if event == .verifiedExistingBytes { checked += 1 }
        }, activity: { checks.append($0) })
        try require(state == (cancel ? .cancelled : .paused) && checked == 1, "Prefix verification ignored requested control until every existing block was read")
        try require(try digest(target) == before && digest(source) == Data(SHA256.hash(data: bytes)), "Prefix control changed existing target/source bytes")
        let phases = checks.filter { $0.phase == .checkingPartial }
        try require(phases.first?.total == 3 * 1024 * 1024 && phases.last?.done == 1024 * 1024, "Prefix phase lost truthful checked/total bytes")
        if !cancel { try runChild("--resume-owned", stage: stage); try require(try digest(target) == digest(source), "Resumed prefix changed final bytes") }
        print("PASS existing NAS prefix \(cancel ? "Cancel" : "Pause") after first verified block, truthful checked progress, no target mutation")
    }
    for destinationCheck in [false, true] {
        for cancel in [false, true] {
            let name = "hash-" + (destinationCheck ? "target" : "source") + (cancel ? "-cancel" : "-pause")
            let source = root.appendingPathComponent(name + ".bin"), target = root.appendingPathComponent(name + "-target.bin")
            try bytes.write(to: source)
            let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
            var blocks = 0, checks: [DurableFileCopy.Activity] = []
            let result = try NASExclusiveCopy.resume(stage, control: { blocks > 0 ? (cancel ? .cancel : .pause) : .proceed }, fault: { event in
                if event == (destinationCheck ? .readDestinationBlock : .readSourceBlock) { blocks += 1 }
            }, activity: { checks.append($0) })
            try require(result == (cancel ? .cancelled : .paused) && blocks == 1, "Hash verification ignored requested control")
            let plannedVerificationBytes = Int64(bytes.count) * (destinationCheck ? 3 : 1)
            try require(checks.last?.phase == .verifying && checks.last?.done == 1024 * 1024 &&
                        checks.last?.total == plannedVerificationBytes, "Hash phase lost truthful read/total counters")
            try require(try digest(source) == Data(SHA256.hash(data: bytes)), "Hash control changed source")
            if destinationCheck { try require(try digest(target) == digest(source), "Target hash control changed copied data") }
            else { try require(!fm.fileExists(atPath: target.path), "Source hash cancellation created a public target") }
            if !cancel { try runChild("--resume-owned", stage: stage); try require(try digest(target) == digest(source), "Hash resume lost exact data") }
            print("PASS NAS \(name) after one read block, truthful checking phase, exact data and explicit resume")
        }
    }
    let finalScanSource = root.appendingPathComponent("final-scan-source", isDirectory: true)
    let finalScanTarget = root.appendingPathComponent("final-scan-target", isDirectory: true)
    let renamedTarget = root.appendingPathComponent("final-scan-displaced", isDirectory: true)
    try fm.createDirectory(at: finalScanSource, withIntermediateDirectories: false)
    try bytes.write(to: finalScanSource.appendingPathComponent("file.bin"))
    try Data([42]).write(to: finalScanSource.appendingPathComponent("second.bin"))
    let finalScanStage = try NASExclusiveCopy.create(source: finalScanSource, target: finalScanTarget, journalParent: root)
    var pauseBeforeScan = false
    let pausedBeforeScan = try NASExclusiveCopy.resume(finalScanStage, control: {
        pauseBeforeScan ? .pause : .proceed
    }, fileProgress: { done, total in
        if done == 2 && total == 2 {
            pauseBeforeScan = rename(finalScanTarget.path, renamedTarget.path) == 0
        }
    })
    try require(pausedBeforeScan == .paused && pauseBeforeScan, "Final inventory scan accessed the target after Pause")
    try fm.moveItem(at: renamedTarget, to: finalScanTarget)
    let finalScanBytes = Int64(bytes.count) + 1
    var restoredTreeProgress: [Int64] = []
    var inventoryProgress: [Int64] = []
    var metadataProgress: [Int64] = []
    let finalScanOutcome = try NASExclusiveCopy.resume(finalScanStage, activity: { value in
        if value.phase == .verifying && value.countsEntries && value.total == 2 { restoredTreeProgress.append(value.done) }
        if value.phase == .verifying && value.total == finalScanBytes { inventoryProgress.append(value.done) }
        if value.phase == .verifying && value.countsEntries && value.total == 3 { metadataProgress.append(value.done) }
    })
    try require(finalScanOutcome == .completed &&
                (try Data(contentsOf: finalScanTarget.appendingPathComponent("second.bin"))) == Data([42]) &&
                (try digest(finalScanTarget.appendingPathComponent("file.bin"))) == digest(finalScanSource.appendingPathComponent("file.bin")),
                "Paused final inventory did not resume exactly")
    try require(inventoryProgress.first == 0 && inventoryProgress.last == finalScanBytes &&
                inventoryProgress == inventoryProgress.sorted() && inventoryProgress.count > 2,
                "Final inventory must report cumulative verified bytes across files")
    print("PASS NAS Pause before final inventory avoids target access and resumes exact data")
    try require(restoredTreeProgress == [0, 1, 2], "Resumed tree must report each previously copied file once")
    print("PASS NAS resume of a fully copied tree reports cumulative rechecked files")
    try require(metadataProgress == [0, 1, 2, 3], "Metadata progress must count entries after each durable verification")
    print("PASS NAS distinguishes cumulative byte verification and durable metadata entry progress")
    var receiptProgress: [Int64] = []
    var receiptDirectoryChecks: [DurableFileCopy.Activity] = []
    _ = try NASExclusiveCopy.verifiedUndo(finalScanStage, activity: { value in
        if value.phase == .verifying && value.checksReceipt && value.countsEntries && value.total == 3 {
            if value.directoryCheck != nil {
                receiptDirectoryChecks.append(value)
            } else {
                receiptProgress.append(value.done)
            }
        }
    })
    try require(receiptProgress == [0, 1, 2, 3], "Undo receipt verification must report each independently verified entry")
    try require(receiptDirectoryChecks.count == 1 && receiptDirectoryChecks[0].done == 2 &&
                receiptDirectoryChecks[0].directoryCheck == .init(side: .destination, relativePath: ""),
                "Undo receipt must report the root directory after verifying both file entries")
    print("PASS NAS final Undo receipt reports independent entry verification progress")
    let fifoSource = root.appendingPathComponent("fifo-source.bin")
    let fifoTarget = root.appendingPathComponent("fifo-target.bin")
    let fifoDisplaced = root.appendingPathComponent("fifo-displaced.bin")
    try Data([71, 23]).write(to: fifoSource)
    let fifoStage = try NASExclusiveCopy.create(source: fifoSource, target: fifoTarget, journalParent: root, move: true)
    try runChild("--fifo-final-scan", stage: fifoStage)
    try runChild("--fifo-cold-resume", stage: fifoStage)
    try require(try Data(contentsOf: fifoSource) == Data([71, 23]) && Data(contentsOf: fifoDisplaced) == Data([71, 23]),
                "FIFO refusal changed the source or its copied bytes")
    try fm.removeItem(at: fifoTarget)
    try fm.moveItem(at: fifoDisplaced, to: fifoTarget)
    try runChild("--resume-owned", stage: fifoStage)
    try NASExclusiveCopy.verifiedUndo(fifoStage).undo(move: true)
    try require(try Data(contentsOf: fifoSource) == Data([71, 23]) && !fm.fileExists(atPath: fifoTarget.path),
                "Recovered move or Undo changed the original bytes")
    print("PASS NAS rejects FIFO substitutions during final scan and cold resume, then safely resumes and undoes the move")
    for late in [false, true] {
        let source = root.appendingPathComponent(late ? "move-late.bin" : "move-before.bin")
        let target = root.appendingPathComponent(late ? "move-late-target.bin" : "move-before-target.bin")
        try Data("Own move boundary bytes".utf8).write(to: source)
        let expected = try digest(source)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root, move: true)
        var cancel = false
        let outcome = try NASExclusiveCopy.resume(stage, control: { cancel ? .cancel : .proceed }, fault: { event in
            if event == (late ? .retainedSource : .willRetainSource) { cancel = true }
        })
        try require(try digest(target) == expected, "Move boundary lost copied target")
        if late {
            try require(outcome == .completed && !fm.fileExists(atPath: source.path), "Post-retention Cancel hid a committed move")
            let undo = try NASExclusiveCopy.verifiedUndo(stage)
            try undo.undo(move: true)
            try require(try digest(source) == expected, "Committed late-cancel Undo did not restore original source")
        } else {
            try require(outcome == .cancelled && (try digest(source)) == expected, "Pre-retention Cancel still moved original source")
        }
        print("PASS NAS move Cancel \(late ? "after committed retention: truthful completion and exact Undo" : "before retention: original source preserved")")
    }
    for (cancel, replace) in [(false, false), (true, false), (true, true)] {
        let name = replace ? "replace-cancel" : (cancel ? "cancel" : "pause")
        let source = root.appendingPathComponent("move-phase-\(name)-source.bin")
        let target = root.appendingPathComponent("move-phase-\(name)-target.bin")
        let bytes = Data("Own move phase boundary".utf8)
        let previous = Data("Own previous destination".utf8)
        try bytes.write(to: source)
        if replace { try previous.write(to: target) }
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root, replace: replace, move: true)
        var stop = false
        let outcome = try NASExclusiveCopy.resume(stage, control: {
            stop ? (cancel ? .cancel : .pause) : .proceed
        }, activity: { value in
            if value.phase == .moving { stop = true }
        }, discardCancelledPayload: true)
        try require(stop && outcome == (cancel ? .cancelled : .paused),
                    "NAS move ignored \(name) requested by moving activity before source retention")
        try require(try Data(contentsOf: source) == bytes, "Move phase stop removed the original")
        if replace {
            try require(try Data(contentsOf: target) == previous, "Move phase cancel did not restore the replaced target")
        } else if cancel {
            try require(!fm.fileExists(atPath: target.path), "Move phase cancel left a visible target")
        } else {
            try runChild("--resume-owned", stage: stage)
            let undo = try NASExclusiveCopy.verifiedUndo(stage)
            try undo.undo(move: true)
            try require(try Data(contentsOf: source) == bytes, "Cold move resume and Undo changed source bytes")
        }
        print("PASS NAS move phase \(name) preserves the source before retention")
    }
    do {
        let source = root.appendingPathComponent("late-move-integrity-source.bin")
        let target = root.appendingPathComponent("late-move-integrity-target.bin")
        let original = Data(repeating: 0xbb, count: 4096)
        var changed = original
        changed[601] ^= 2
        try original.write(to: source)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root, move: true)
        try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedTarget.rawValue) {
            _ = try NASExclusiveCopy.resume(stage, fault: { checkpoint in
                if checkpoint == .willRetainSource {
                    let fd = open(target.path, O_WRONLY | O_NOFOLLOW)
                    try require(fd >= 0, "Could not open the published test target")
                    defer { close(fd) }
                    try changed.withUnsafeBytes { try NASExclusiveCopy.writeAll(fd, bytes: $0, offset: 0) }
                    try NASExclusiveCopy.synchronize(fd)
                }
            })
        }
        try require(try Data(contentsOf: source) == original && Data(contentsOf: target) == changed,
                    "Late target corruption retired the source or rewrote the target")
        try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedTarget.rawValue) {
            _ = try NASExclusiveCopy.resume(stage)
        }
        print("PASS NAS move refuses a late target bit flip before source retirement and again after reopening")
    }
    do {
        let source = root.appendingPathComponent("readback-items")
        let target = root.appendingPathComponent("readback-output")
        try fm.createDirectory(at: source.appendingPathComponent("Nested"), withIntermediateDirectories: true)
        let data = Data(repeating: 81, count: 4096)
        try data.write(to: source.appendingPathComponent("Nested/Proof.bin"))
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        let leaf = target.appendingPathComponent("Nested/Proof.bin")
        var failurePath: String?
        try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedTarget.rawValue) {
            _ = try NASExclusiveCopy.resume(stage, fault: { checkpoint in
                if checkpoint == .wroteUncheckpointedBytes {
                    let fd = open(leaf.path, O_WRONLY | O_NOFOLLOW)
                    try require(fd >= 0, "Could not open owned test leaf")
                    defer { close(fd) }
                    var corrupt: UInt8 = 0
                    try require(pwrite(fd, &corrupt, 1, 1230) == 1, "Could not change the owned byte")
                    try NASExclusiveCopy.synchronize(fd)
                }
            }, targetReadbackFailure: { failurePath = $0 })
        }
        try require(failurePath == "Nested/Proof.bin", "Initial readback did not name the failed leaf")
        failurePath = nil
        try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedTarget.rawValue) {
            _ = try NASExclusiveCopy.resume(stage, targetReadbackFailure: { failurePath = $0 })
        }
        try require(failurePath == "Nested/Proof.bin", "Retry did not name the failed leaf")
        try require(try Data(contentsOf: source.appendingPathComponent("Nested/Proof.bin")) == data &&
                    Data(contentsOf: leaf)[1230] == 0, "Failure or retry overwrote source or corrupt target")
        print("PASS NAS target readback names the exact nested leaf on initial failure and retry")
        failurePath = nil
        try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedTarget.rawValue) {
            _ = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true,
                                            targetReadbackFailure: { failurePath = $0 })
        }
        try require(try failurePath == "Nested/Proof.bin" && NASExclusiveCopy.inspect(stage).state == .cancelled &&
                    !NASExclusiveCopy.summary(stage).cancelledPayloadDiscarded,
                    "Cancel did not name the changed leaf or correctly record the incomplete cleanup")
        let recovered = root.appendingPathComponent("readback-fresh-output")
        let freshStage = try NASExclusiveCopy.create(source: source, target: recovered, journalParent: root)
        try require(try NASExclusiveCopy.resume(freshStage) == .completed, "Fresh transfer did not complete")
        try require(try Data(contentsOf: recovered.appendingPathComponent("Nested/Proof.bin")) == data &&
                    Data(contentsOf: source.appendingPathComponent("Nested/Proof.bin")) == data &&
                    Data(contentsOf: leaf)[1230] == 0,
                    "Fresh transfer changed the source or previous target, or copied incorrect bytes")
        print("PASS NAS cancellation reports the changed leaf, preserves both files and allows a byte-exact fresh copy")
    }
    do {
        let source = root.appendingPathComponent("published-pair-source.bin")
        let target = root.appendingPathComponent("published-pair-target.bin")
        let original = Data(repeating: 0x51, count: 4096)
        try original.write(to: source, options: .withoutOverwriting)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        var stop = false
        try require(try NASExclusiveCopy.resume(stage, control: { stop ? .pause : .proceed },
            fileProgress: { done, _ in stop = done == 1 }) == .paused, "Did not pause after completing the file")
        try require(try NASExclusiveCopy.inspect(stage).entries[0].complete, "Paused file has no complete checkpoint")
        var changed = original
        changed[1230] ^= 0x02
        try changed.write(to: source)
        var failedTarget: String?
        try expectReadError(NASExclusiveCopy.Failure.errorDomain, NASExclusiveCopy.Failure.changedSource.rawValue) {
            _ = try NASExclusiveCopy.resume(stage, targetReadbackFailure: { failedTarget = $0 })
        }
        try require(failedTarget == nil, "A changed source was attributed to the target")
        try require(try Data(contentsOf: target) == original && Data(contentsOf: source) == changed &&
            NASExclusiveCopy.inspect(stage).state != .completed, "Readback changed either file or reported completion")
        print("PASS NAS completed-leaf resume distinguishes changed source from an exact target")
    }
    for editTarget in [false, true] {
        let source = root.appendingPathComponent("late-attributes-\(editTarget)-source.bin")
        let target = root.appendingPathComponent("late-attributes-\(editTarget)-target.bin")
        let original = Data("Owned move with attributes\n".utf8)
        try original.write(to: source)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root, move: true)
        let edited = editTarget ? target : source
        let expected = editTarget ? NASExclusiveCopy.Failure.changedTarget : .changedSource
        try expectReadError(NASExclusiveCopy.Failure.errorDomain, expected.rawValue) {
            _ = try NASExclusiveCopy.resume(stage, fault: { checkpoint in
                if checkpoint == .willRetainSource {
                    try require(setxattr(edited.path, "com.opencommander.test-late-edit", [UInt8(42)], 1, 0, XATTR_CREATE) == 0,
                                "Could not change an owned test attribute")
                }
            })
        }
        var value: UInt8 = 0
        try require(try Data(contentsOf: source) == original && Data(contentsOf: target) == original &&
                    getxattr(edited.path, "com.opencommander.test-late-edit", &value, 1, 0, 0) == 1 && value == 42,
                    "Late metadata edit lost a file or its new attribute")
        try require(try NASExclusiveCopy.inspect(stage).state != .completed, "Late attribute edit produced a completed journal")
        print("PASS NAS move rejects a late \(editTarget ? "target" : "source") attribute edit before source retirement")
    }
    for cancel in [false, true] {
        let source = root.appendingPathComponent(cancel ? "metadata-cancel.bin" : "metadata-pause.bin")
        let target = root.appendingPathComponent(cancel ? "metadata-cancel-target.bin" : "metadata-pause-target.bin")
        try Data("Own metadata control bytes".utf8).write(to: source)
        let expected = try digest(source)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        var stop = false
        let outcome = try NASExclusiveCopy.resume(stage, control: { stop ? (cancel ? .cancel : .pause) : .proceed }, activity: { value in
            if value.phase == .verifying && value.countsEntries && value.done == 0 { stop = true }
        })
        try require(outcome == (cancel ? .cancelled : .paused) && stop, "Metadata control became a thrown failure or false completion")
        try require(try digest(source) == expected && digest(target) == expected, "Metadata control lost exact source/target bytes")
        if !cancel { try runChild("--resume-owned", stage: stage) }
        print("PASS NAS metadata \(cancel ? "Cancel" : "Pause") is durable without false completion or source loss")
    }
    do {
        let source = root.appendingPathComponent("publication-identity-source.bin")
        let target = root.appendingPathComponent("publication-identity-target.bin")
        let replacement = root.appendingPathComponent("publication-identity-foreign.bin")
        let displaced = root.appendingPathComponent("publication-identity-displaced.bin")
        let original = Data(repeating: 31, count: 16)
        let foreign = Data(repeating: 62, count: original.count)
        try original.write(to: source)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        try require(try NASExclusiveCopy.resume(stage) == .completed, "Could not prepare owned publication")
        let plan = try NASExclusiveCopy.planFingerprint(stage)
        try NASExclusiveCopy.verifyPublicationOwnership(stage, target: target, plan: plan, previousFingerprint: nil, moving: false)

        var expected = stat()
        try require(lstat(target.path, &expected) == 0 && copyfile(target.path, replacement.path, nil, copyfile_flags_t(COPYFILE_ALL)) == 0,
                    "Could not mirror owned test metadata onto a different inode")
        try foreign.write(to: replacement)
        var requested = attrlist()
        requested.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        requested.commonattr = UInt32(ATTR_CMN_CRTIME | ATTR_CMN_MODTIME)
        var dates = [expected.st_birthtimespec, expected.st_mtimespec]
        try require(dates.withUnsafeMutableBytes { setattrlist(replacement.path, &requested, $0.baseAddress, $0.count, 0) } == 0,
                    "Could not mirror test timestamps")
        var checkpoints = 0
        do {
            try NASExclusiveCopy.verifyPublicationOwnership(stage, target: target, plan: plan, previousFingerprint: nil, moving: false,
                                                             checkCancellation: {
                checkpoints += 1
                // The short file has been hashed and the metadata read is about to open the public path.
                if checkpoints == 6 {
                    try fm.moveItem(at: target, to: displaced)
                    try fm.moveItem(at: replacement, to: target)
                }
            })
            throw NSError(domain: "Accepted a replacement inode after hashing the original publication", code: 1)
        } catch NASExclusiveCopy.Failure.changedTarget {}
        try require(checkpoints >= 6 && (try Data(contentsOf: target)) == foreign &&
                    (try Data(contentsOf: displaced)) == original && (try Data(contentsOf: source)) == original,
                    "Refusal modified the original or foreign test data")
        print("PASS NAS publication ownership rejects a same-metadata inode substituted after content verification")
    }
    do {
        let source = root.appendingPathComponent("publication-byte-race-source.bin")
        let target = root.appendingPathComponent("publication-byte-race-target.bin")
        let original = Data(repeating: 31, count: 512)
        var changed = original
        changed[23] ^= 1
        try original.write(to: source)
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        try require(try NASExclusiveCopy.resume(stage) == .completed, "Could not prepare the publication race fixture")
        let plan = try NASExclusiveCopy.planFingerprint(stage)
        var before = stat()
        try require(lstat(target.path, &before) == 0, "Could not identify the owned target")
        var checkpoints = 0
        var mutated = false
        do {
            try NASExclusiveCopy.verifyPublicationOwnership(stage, target: target, plan: plan, previousFingerprint: nil,
                moving: false, checkCancellation: {
                    checkpoints += 1
                    // Hashing finished. Edit the same inode while the verifier is about to read attributes.
                    guard checkpoints == 6 else { return }
                    let fd = open(target.path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
                    try require(fd >= 0, "Could not open the owned target for the single test write")
                    defer { close(fd) }
                    let written = changed.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
                    try require(written == changed.count, "Could not modify the owned target")
                    var dates = [before.st_atimespec, before.st_mtimespec]
                    try require(dates.withUnsafeMutableBufferPointer { futimens(fd, $0.baseAddress) } == 0,
                                "Could not retain creation and modification timestamps")
                    mutated = true
                })
            throw NSError(domain: "Publication verification accepted same-inode bytes changed after hashing", code: 1)
        } catch NASExclusiveCopy.Failure.changedTarget {}
        var after = stat()
        try require(mutated && lstat(target.path, &after) == 0 && after.st_ino == before.st_ino &&
                    after.st_size == before.st_size && after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec &&
                    after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec, "The test did not preserve size, inode and mtime")
        try require(Data(contentsOf: target) == changed && Data(contentsOf: source) == original,
                    "Refusal changed the verified source or independently modified test target")
        print("PASS NAS publication verification refuses same-inode edits after hashing, including with restored mtime")
    }
    for nested in [false, true] {
        let source = root.appendingPathComponent("publication-late-entry-\(nested)-source")
        let target = root.appendingPathComponent("publication-late-entry-\(nested)-target")
        try fm.createDirectory(at: source.appendingPathComponent("Nested"), withIntermediateDirectories: true)
        let bytes = Data("Owned directory receipt fixture\n".utf8)
        for path in ["Root.bin", "Nested/Proof.bin"] { try bytes.write(to: source.appendingPathComponent(path)) }
        let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root)
        try require(try NASExclusiveCopy.resume(stage) == .completed, "Could not prepare the directory receipt fixture")
        let plan = try NASExclusiveCopy.planFingerprint(stage)
        let directory = nested ? target.appendingPathComponent("Nested") : target
        let extra = directory.appendingPathComponent("Extra.bin")
        var original = stat()
        try require(lstat(directory.path, &original) == 0, "Could not read the test directory timestamp")
        func restoreDirectoryTimes() throws {
            let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            try require(fd >= 0, "Could not open the owned test directory")
            defer { close(fd) }
            var dates = [original.st_atimespec, original.st_mtimespec]
            try require(dates.withUnsafeMutableBufferPointer { futimens(fd, $0.baseAddress) } == 0,
                        "Could not restore the owned test directory timestamp")
        }
        var checked: Int64 = 0
        var inserted = false
        do {
            try NASExclusiveCopy.verifyPublicationOwnership(stage, target: target, plan: plan, previousFingerprint: nil,
                moving: false, checkCancellation: {
                    guard checked == 2, !inserted else { return }
                    try bytes.write(to: extra, options: .withoutOverwriting)
                    try restoreDirectoryTimes()
                    inserted = true
                }, progress: { done, _, _ in checked = done })
            throw NSError(domain: "Receipt accepted a late unexpected directory entry", code: 1)
        } catch NASExclusiveCopy.Failure.changedTarget {}
        try require(inserted && Data(contentsOf: extra) == bytes &&
                    Data(contentsOf: target.appendingPathComponent("Root.bin")) == bytes &&
                    Data(contentsOf: target.appendingPathComponent("Nested/Proof.bin")) == bytes &&
                    Data(contentsOf: source.appendingPathComponent("Nested/Proof.bin")) == bytes,
                    "Verification changed the unexpected entry or the copied data")
        try fm.removeItem(at: extra)
        try restoreDirectoryTimes()
        let receipt = try NASExclusiveCopy.verifiedUndo(stage)
        try require(receipt.destination.path == target.path, "Unchanged retry did not return an Undo receipt")
        print("PASS NAS publication checks the \(nested ? "nested directory" : "root directory") after file verification and refuses a late extra entry with restored mtime")
    }
    try fm.removeItem(at: root)
    print("PASS NAS immutable inventory/durable delta and crash compatibility suite")
} catch { fputs("FAIL NAS journal \(error); own fixture \(root.path)\n", stderr); exit(1) }
