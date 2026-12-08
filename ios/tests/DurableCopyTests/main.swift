import Foundation
var boot = Data(repeating: 0, count: 512)
boot.replaceSubrange(3..<11, with: Data("NTFS    ".utf8))
boot[12] = 2; boot[13] = 8; boot[42] = 2; boot[72] = 17; boot[510] = 0x55; boot[511] = 0xaa
let bootIdentity = VolumeIdentity.ntfsBootToken(boot)
precondition(bootIdentity == "ntfs:0000000000000011:512:131072")
var differentBoot = boot; differentBoot[72] = 18
precondition(VolumeIdentity.ntfsBootToken(differentBoot) != bootIdentity)
var invalidBoot = boot; invalidBoot[13] = 3
precondition(VolumeIdentity.ntfsBootToken(invalidBoot) == nil)
precondition(VolumeIdentity.ntfsBootToken(Data(repeating: 0, count: 512)) == nil)
let offsetData = Data(repeating: 0, count: 128) + boot
precondition(VolumeIdentity.ntfsBootToken(offsetData[128..<640]) == bootIdentity)
print("PASS stable NTFS serial/geometry identity, changed-volume and malformed-header refusal, offset data slices")
import Darwin

func require(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}
func rejected(_ action: () throws -> Void, _ message: String) {
    do { try action(); fatalError(message) } catch {}
}
let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
    .appendingPathComponent("OpenCommander-DurableTests-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: root) }
let source = root.appendingPathComponent("source.bin")
let bytes = Data((0..<131072).map { UInt8($0 % 251) })
try bytes.write(to: source)
let destination = root.appendingPathComponent("target.bin")
let stage = try DurableFileCopy.create(source: source, destination: destination)
var checkpoint: Int64 = 0
var initialPhases: [DurableFileCopy.WorkPhase] = []
let paused = try DurableFileCopy.resume(stage, blockSize: 4096,
    control: { checkpoint >= 16384 ? .pause : .proceed },
    progress: { checkpoint = $0; require($1 == Int64(bytes.count), "wrong total") },
    activity: { initialPhases.append($0.phase) })
require(paused.state == .paused && paused.bytes == 16384, "pause boundary")
require(initialPhases.contains(.copying) && !initialPhases.contains(.checkingPartial),
    "a fresh local copy reported saved prefix verification")
require(!FileManager.default.fileExists(atPath: destination.path), "partial destination published")
let checkpointJournal = try DurableFileCopy.inspect(stage)
require(checkpointJournal.offset == paused.bytes, "checkpoint not durable")
var verification: [DurableFileCopy.Activity] = []
var resumedOffsets: [Int64] = []
let resumed = try DurableFileCopy.resume(stage, blockSize: 4096,
    progress: { bytes, _ in resumedOffsets.append(bytes) }, activity: { verification.append($0) })
require(resumed.state == .completed, "resume failed")
let resumedData = try Data(contentsOf: destination)
require(resumedData == bytes, "resume content mismatch")
require(resumedOffsets.first == paused.bytes && resumedOffsets.allSatisfy { $0 >= paused.bytes }, "resume resets copied byte count")
let partialChecks = verification.filter { $0.phase == .checkingPartial }
require(partialChecks.first?.done == 0 && partialChecks.last?.done == paused.bytes,
    "partial verification must have its own zero-to-checkpoint counter")
require(partialChecks.allSatisfy { $0.total == paused.bytes }, "verification counted uncopied source bytes")
require(verification.contains { $0.phase == .copying } && verification.contains { $0.phase == .publishing }, "copy/publication phases absent")
print("PASS resumed copied bytes stay stable; independent checked-byte progress, copy and publication phases")
let again = try DurableFileCopy.resume(stage)
require(again.state == .completed, "completed inspection failed")
try Data("altered published target".utf8).write(to: destination)
rejected({ _ = try DurableFileCopy.resume(stage) }, "changed completed destination accepted")
print("PASS pause, persisted checkpoint, explicit resume and complete byte equality")

if geteuid() != 0 {
    let blockedSource = root.appendingPathComponent("permission-source.bin")
    let blockedTarget = root.appendingPathComponent("permission-target.bin")
    try bytes.write(to: blockedSource)
    let blockedStage = try DurableFileCopy.create(source: blockedSource, destination: blockedTarget)
    require(chmod(blockedSource.path, 0) == 0, "could not remove source read permission")
    defer { _ = chmod(blockedSource.path, 0o600) }

    func requireAccessDenied(_ action: () throws -> Void) {
        do {
            try action()
            fatalError("unreadable source was accepted")
        } catch {
            let failure = HistoryFailure(error)
            require(failure.domain == NSPOSIXErrorDomain && failure.code == Int(EACCES),
                    "expected access denial, got \(failure.domain) \(failure.code)")
            require(failure.message == L10n.get("history_error_permission"), "missing localized access denial")
        }
    }

    requireAccessDenied { _ = try DurableFileCopy.create(source: blockedSource, destination: blockedTarget) }
    requireAccessDenied { _ = try DurableFileCopy.resume(blockedStage) }
    require(!FileManager.default.fileExists(atPath: blockedTarget.path), "denied copy published a destination")
    require(chmod(blockedSource.path, 0o600) == 0, "could not restore source read permission")
    let retried = try DurableFileCopy.resume(blockedStage)
    let retriedBytes = try Data(contentsOf: blockedTarget)
    require(retried.state == .completed && retriedBytes == bytes, "retry did not preserve the original copy")
    print("PASS access denial preserved for new copy and resume; same stage succeeds after restoring permission")
}

let corruptTarget = root.appendingPathComponent("corrupt-target")
let corruptStage = try DurableFileCopy.create(source: source, destination: corruptTarget)
var offset: Int64 = 0
_ = try DurableFileCopy.resume(corruptStage, blockSize: 4096,
    control: { offset > 0 ? .pause : .proceed }, progress: { copied, _ in offset = copied })
let handle = try FileHandle(forWritingTo: corruptStage.appendingPathComponent("payload"))
try handle.write(contentsOf: Data([255])); try handle.close()
rejected({ _ = try DurableFileCopy.resume(corruptStage) }, "corrupt prefix accepted")
require(!FileManager.default.fileExists(atPath: corruptTarget.path), "corruption published")
print("PASS altered partial prefix refused without destination mutation")

let cloudFolder = root.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
try FileManager.default.createDirectory(at: cloudFolder, withIntermediateDirectories: true)
let cloudSource = cloudFolder.appendingPathComponent("icloud-source")
try bytes.write(to: cloudSource)
func roundModificationTime(_ file: URL) {
    var info = stat()
    require(lstat(file.path, &info) == 0, "fixture metadata unavailable")
    var rounded = info.st_mtimespec
    rounded.tv_nsec += rounded.tv_nsec <= 999_999_984 ? 15 : -15
    let result = [info.st_atimespec, rounded].withUnsafeBufferPointer {
        utimensat(AT_FDCWD, file.path, $0.baseAddress, AT_SYMLINK_NOFOLLOW)
    }
    require(result == 0, "could not change fixture timestamp")
}
let cloudTarget = root.appendingPathComponent("icloud-target")
let cloudStage = try DurableFileCopy.create(source: cloudSource, destination: cloudTarget)
var reread: Int64 = 0
let cloudResult = try DurableFileCopy.resume(cloudStage, blockSize: 4096,
    progress: { done, total in if done == total { roundModificationTime(cloudSource) } },
    activity: { if $0.phase == .verifying { reread = $0.done } }, sourceHome: root)
let cloudBytes = try Data(contentsOf: cloudTarget)
require(cloudResult.state == .completed && reread == Int64(bytes.count) && cloudBytes == bytes,
        "iCloud time normalization must verify the complete payload")

let recoveryTarget = root.appendingPathComponent("icloud-cold-target")
let recoveryStage = try DurableFileCopy.create(source: cloudSource, destination: recoveryTarget)
var fullCheckpoint: Int64 = 0
let awaitingPublication = try DurableFileCopy.resume(recoveryStage, blockSize: 4096,
    control: { fullCheckpoint == Int64(bytes.count) ? .pause : .proceed },
    progress: { done, _ in fullCheckpoint = done }, sourceHome: root)
require(awaitingPublication.state == .paused && fullCheckpoint == Int64(bytes.count), "cloud complete checkpoint")
roundModificationTime(cloudSource)
let recoveryPayload = recoveryStage.appendingPathComponent("payload")
let patch = try FileHandle(forWritingTo: recoveryPayload)
try patch.write(contentsOf: Data([bytes[0] ^ 1]))
try patch.close()
do {
    _ = try DurableFileCopy.resume(recoveryStage, sourceHome: root)
    fatalError("accepted changed iCloud bytes with a rounded timestamp")
} catch DurableFileCopy.Failure.changedPartial {}
require(!FileManager.default.fileExists(atPath: recoveryTarget.path), "changed cloud checkpoint published")
try bytes.write(to: recoveryPayload)
let recoveredCloud = try DurableFileCopy.resume(recoveryStage, sourceHome: root)
let recoveredCloudBytes = try Data(contentsOf: recoveryTarget)
require(recoveredCloud.state == .completed && recoveredCloudBytes == bytes, "cannot retry exact iCloud full checkpoint")
print("PASS iCloud rounded timestamps require a stable full byte match for live and cold completion")

let googleFolder = root.appendingPathComponent("Library/CloudStorage/GoogleDrive-test")
try FileManager.default.createDirectory(at: googleFolder, withIntermediateDirectories: true)
let googleSource = googleFolder.appendingPathComponent("google-source")
let googleTarget = root.appendingPathComponent("google-target")
try bytes.write(to: googleSource)
let googleStage = try DurableFileCopy.create(source: googleSource, destination: googleTarget, sourceHome: root)
var googleOffset: Int64 = 0
_ = try DurableFileCopy.resume(googleStage, blockSize: 4096,
    control: { googleOffset > 0 ? .pause : .proceed },
    progress: { done, _ in googleOffset = done }, sourceHome: root)
let googleCheckpoint = try DurableFileCopy.inspect(googleStage)
require(googleCheckpoint.offset == 4096 && googleCheckpoint.sourceContentProof?.count == 32, "provider checkpoint did not bind the full source")
roundModificationTime(googleSource)
var roundedSource = stat()
require(lstat(googleSource.path, &roundedSource) == 0, "read rounded identity")
func editGoogleByte(_ value: UInt8) throws {
    let editor = try FileHandle(forWritingTo: googleSource)
    defer { try? editor.close() }
    try editor.seek(toOffset: 50_000)
    try editor.write(contentsOf: Data([value]))
    let result = [roundedSource.st_atimespec, roundedSource.st_mtimespec].withUnsafeBufferPointer {
        utimensat(AT_FDCWD, googleSource.path, $0.baseAddress, AT_SYMLINK_NOFOLLOW)
    }
    require(result == 0, "could not preserve the rounded source modification time")
}
try editGoogleByte(bytes[50_000] ^ 1)
do {
    _ = try DurableFileCopy.resume(googleStage, sourceHome: root)
    fatalError("accepted a changed source beyond the saved provider prefix")
} catch DurableFileCopy.Failure.changedSource {}
let googleUnchangedPrefix = try Data(contentsOf: googleStage.appendingPathComponent("payload"))
require(googleUnchangedPrefix == bytes.prefix(4096) && !FileManager.default.fileExists(atPath: googleTarget.path),
        "changed provider source appended or published")
try editGoogleByte(bytes[50_000])
let googleResult = try DurableFileCopy.resume(googleStage, sourceHome: root)
let googleBytes = try Data(contentsOf: googleTarget)
require(googleResult.state == .completed && googleBytes == bytes, "cannot retry an unchanged, rounded provider source")
print("PASS provider full-source proof resumes a rounded partial and rejects edits beyond its saved prefix")

let existing = root.appendingPathComponent("existing")
let old = Data("old destination".utf8); try old.write(to: existing)
let existingStage = try DurableFileCopy.create(source: source, destination: existing)
rejected({ _ = try DurableFileCopy.resume(existingStage) }, "existing destination overwritten")
let existingData = try Data(contentsOf: existing)
require(existingData == old, "old destination changed")
print("PASS atomic publication refuses collisions and preserves existing destination")

let cancelledTarget = root.appendingPathComponent("cancelled")
let cancelledStage = try DurableFileCopy.create(source: source, destination: cancelledTarget)
let cancelled = try DurableFileCopy.resume(cancelledStage, control: { .cancel })
require(cancelled.state == .cancelled, "cancel state")
rejected({ _ = try DurableFileCopy.resume(cancelledStage) }, "cancelled job resumed")
require(!FileManager.default.fileExists(atPath: cancelledTarget.path), "cancel destination exists")
print("PASS cancellation retains private recovery and refuses implicit restart")

let changedStage = try DurableFileCopy.create(source: source, destination: root.appendingPathComponent("changed"))
try Data("changed source".utf8).write(to: source)
rejected({ _ = try DurableFileCopy.resume(changedStage) }, "changed source accepted")
let alias = root.appendingPathComponent("alias")
try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
rejected({ _ = try DurableFileCopy.create(source: source, destination: alias.appendingPathComponent("unsafe")) }, "directory alias accepted")
try Data("not a journal".utf8).write(to: changedStage.appendingPathComponent("journal.json"))
rejected({ _ = try DurableFileCopy.inspect(changedStage) }, "invalid journal accepted")
print("PASS changed source, alias destination and corrupt journal safely rejected")

let lockedStage = try DurableFileCopy.create(source: source, destination: root.appendingPathComponent("locked"))
var testedLock = false
_ = try DurableFileCopy.resume(lockedStage, blockSize: 4, progress: { _, _ in
    if !testedLock {
        testedLock = true
        do {
            _ = try DurableFileCopy.resume(lockedStage)
            fatalError("concurrent worker accepted")
        } catch DurableFileCopy.Failure.interrupted {
            // Ordinary contention must not be treated as a mount limitation.
        } catch {
            fatalError("unexpected concurrent worker error: \(error)")
        }
    }
})
require(testedLock, "worker lock not tested")
print("PASS one worker per staging journal, including concurrent resume refusal")

var interruptedPublication = try DurableFileCopy.inspect(lockedStage)
interruptedPublication.state = .publishing
try JSONEncoder().encode(interruptedPublication).write(to: lockedStage.appendingPathComponent("journal.json"))
let reconciled = try DurableFileCopy.resume(lockedStage)
require(reconciled.state == .completed, "exclusive publication recovery failed")
var uncertain = try DurableFileCopy.inspect(stage)
uncertain.state = .publishing
try JSONEncoder().encode(uncertain).write(to: stage.appendingPathComponent("journal.json"))
rejected({ _ = try DurableFileCopy.resume(stage) }, "changed published target accepted as recovered success")
print("PASS explicit recovery across publication window validates identity; changed target refused")

let volumeStage = try DurableFileCopy.create(source: source, destination: root.appendingPathComponent("volume-check"))
var wrongVolume = try DurableFileCopy.inspect(volumeStage)
wrongVolume.targetVolume = "different-volume"
try JSONEncoder().encode(wrongVolume).write(to: volumeStage.appendingPathComponent("journal.json"))
let wrongVolumeEntries = try Set(FileManager.default.contentsOfDirectory(atPath: volumeStage.path))
do {
    _ = try DurableFileCopy.resume(volumeStage)
    fatalError("wrong target volume accepted")
} catch DurableFileCopy.Failure.targetVolumeChanged {}
let refusedVolumeEntries = try Set(FileManager.default.contentsOfDirectory(atPath: volumeStage.path))
require(refusedVolumeEntries == wrongVolumeEntries && !refusedVolumeEntries.contains("worker.lock"),
        "Wrong target volume received a lock or recovery data")
print("PASS stored target volume UUID prevents all stage writes on a different mounted volume")

let sourceVolumeTarget = root.appendingPathComponent("source-volume-check")
let sourceVolumeStage = try DurableFileCopy.create(source: source, destination: sourceVolumeTarget)
let sourceVolumeJournal = sourceVolumeStage.appendingPathComponent("journal.json")
var wrongSourceVolume = try DurableFileCopy.inspect(sourceVolumeStage)
wrongSourceVolume.sourceVolume = "different-source-volume"
let beforeSourceVolume = try JSONEncoder().encode(wrongSourceVolume)
try beforeSourceVolume.write(to: sourceVolumeJournal)
do {
    _ = try DurableFileCopy.resume(sourceVolumeStage)
    fatalError("wrong source volume accepted")
} catch DurableFileCopy.Failure.sourceVolumeChanged {
    let saved = HistoryFailure(DurableFileCopy.Failure.sourceVolumeChanged)
    require(saved.code == 8 && saved.message == L10n.get("transfer_source_volume_changed"),
            "Persisted source volume refusal lost its specific reason")
}
let afterSourceVolume = try Data(contentsOf: sourceVolumeJournal)
require(afterSourceVolume == beforeSourceVolume &&
        !FileManager.default.fileExists(atPath: sourceVolumeTarget.path),
        "Wrong source volume changed the journal or published a destination")
print("PASS wrong source volume reports its specific reason and preserves the journal")

if let originalSourceVolume = try VolumeIdentity.token(at: source) {
    let heldSource = root.appendingPathComponent("held-source.bin")
    try FileManager.default.moveItem(at: source, to: heldSource)
    defer { try? FileManager.default.moveItem(at: heldSource, to: source) }
    do {
        _ = try DurableFileCopy.resume(sourceVolumeStage)
        fatalError("wrong source volume accepted with the selected file absent")
    } catch DurableFileCopy.Failure.sourceVolumeChanged {}
    let refusedJournal = try Data(contentsOf: sourceVolumeJournal)
    require(refusedJournal == beforeSourceVolume, "Missing file on the wrong source volume changed the journal")
    wrongSourceVolume.sourceVolume = originalSourceVolume
    try JSONEncoder().encode(wrongSourceVolume).write(to: sourceVolumeJournal)
    do {
        _ = try DurableFileCopy.resume(sourceVolumeStage)
        fatalError("missing file on the original source volume accepted")
    } catch DurableFileCopy.Failure.changedSource {}
    require(!FileManager.default.fileExists(atPath: sourceVolumeTarget.path), "Missing source published a destination")
    print("PASS missing source file distinguishes the original volume from a replacement")
}
