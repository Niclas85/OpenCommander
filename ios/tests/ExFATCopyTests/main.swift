import Darwin
import Foundation

let arguments = CommandLine.arguments
precondition(arguments.count == 3 && ["prepare", "wrong-volume", "resume"].contains(arguments[2]))
let root = URL(fileURLWithPath: arguments[1], isDirectory: true)
precondition(root.deletingLastPathComponent().path == "/private/tmp")
precondition(root.lastPathComponent.hasPrefix("OpenCommander-ExFATCopy-"))
let volume = root.appendingPathComponent("mount", isDirectory: true)
let peer = root.appendingPathComponent("peer", isDirectory: true)
var filesystem = statfs()
precondition(statfs(volume.path, &filesystem) == 0)
let type = withUnsafeBytes(of: &filesystem.f_fstypename) {
    String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
}
precondition(type == "exfat")
precondition(NASExclusiveCopy.isExFAT(peer))
let primaryID = try VolumeIdentity.token(at: volume)
let peerID = try VolumeIdentity.token(at: peer)
precondition(primaryID != nil && peerID != nil && primaryID != peerID)
let source = root.appendingPathComponent("Source")
let target = volume.appendingPathComponent("Grüße 日本語.txt")
let stagePath = root.appendingPathComponent("stage")
let fm = FileManager.default
let cancelledTarget = volume.appendingPathComponent("Cancel.bin")
let cancelledStagePath = root.appendingPathComponent("cancel-stage")
let coldMoveSource = root.appendingPathComponent("Cold Move Source.bin")
let coldMoveTarget = volume.appendingPathComponent("Cold Move Target.bin")
let coldMoveStagePath = root.appendingPathComponent("cold-move-stage")
let outboundSource = volume.appendingPathComponent("Outbound Grüße.bin")
let outboundTarget = root.appendingPathComponent("Outbound Target.bin")
let outboundStagePath = root.appendingPathComponent("outbound-stage")
let peerSource = volume.appendingPathComponent("Peer Source.bin")
let peerTarget = peer.appendingPathComponent("Peer Target.bin")
let peerStagePath = root.appendingPathComponent("peer-stage")
let reverseSource = peer.appendingPathComponent("Reverse Source.bin")
let reverseTarget = root.appendingPathComponent("Reverse Target.bin")
let reverseStagePath = root.appendingPathComponent("reverse-stage")
let replacementTarget = peer.appendingPathComponent("Replacement.bin")
let replacementStagePath = root.appendingPathComponent("replacement-stage")
let outboundReplaceTarget = root.appendingPathComponent("Outbound Replacement.bin")
let outboundCancelTarget = root.appendingPathComponent("Outbound Cancel Replacement.bin")
let outboundReplaceStagePath = root.appendingPathComponent("outbound-replace-stage")
let outboundCancelStagePath = root.appendingPathComponent("outbound-cancel-stage")
let outboundCancelProofPath = root.appendingPathComponent("outbound-cancel-proof")
let outboundReplacementSource = volume.appendingPathComponent("Outbound Replacement Source.bin")
let previousBytes = Data("Previous target contents".utf8)
let replacementBirthProof = root.appendingPathComponent("replacement-birth.json")
enum InterruptedMove: Error { case retained }
enum InterruptedReplacement: Error { case retained }

func matchesReplacementBirth(at target: URL, observed: timespec, seconds: Int, fraction: Int) throws -> Bool {
    guard observed.tv_sec == seconds else { return false }
    if observed.tv_nsec == fraction { return true }
    guard observed.tv_nsec == 0 else { return false }
    // FSKit can show whole seconds on the live handle even though the image
    // contains the exFAT creation increment. Require the exact saved value.
    let name = "com.opencommander.precise-times-v1"
    let size = getxattr(target.path, name, nil, 0, 0, XATTR_NOFOLLOW)
    guard (1...256).contains(size) else { return false }
    var data = Data(count: size)
    let count = data.withUnsafeMutableBytes {
        getxattr(target.path, name, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
    }
    guard count == size else { return false }
    let dates = try JSONDecoder().decode([String:Int].self, from: data)
    return dates["created"] == seconds && dates["createdNanos"] == fraction
}

func pauseCopy(_ stage: URL) throws {
    var copied: Int64 = 0
    let result = try NASExclusiveCopy.resume(stage, control: { copied == 0 ? .proceed : .pause },
                                              progress: { copied = $0 })
    precondition(result == .paused && copied == 1024 * 1024)
}

if arguments[2] == "prepare" {
    for change in ["none", "source", "target"] {
        let dir = volume.appendingPathComponent("Resume-" + change)
        let dest = root.appendingPathComponent("Checked-" + change)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        let data = Data(repeating: 9, count: 8192)
        for name in ["a", "b"] { try data.write(to: dir.appendingPathComponent(name)) }
        let stage = try NASExclusiveCopy.create(source: dir, target: dest, journalParent: root, privateExFATJournal: true)
        var stop = false
        let paused = try NASExclusiveCopy.resume(stage, control: { stop ? .pause : .proceed },
            fileProgress: { done, total in stop = done == total && total == 2 })
        precondition(paused == .paused)
        let saved = try NASExclusiveCopy.inspect(stage)
        precondition(saved.localLabelCandidate && saved.entries.allSatisfy { $0.complete })
        if change == "source" { try Data(repeating: 3, count: data.count).write(to: dir.appendingPathComponent("a")) }
        var altered = false
        do {
            let result = try NASExclusiveCopy.resume(stage, fault: { event in
                if change == "target", !altered, event == .verifiedExistingBytes {
                    let file = try FileHandle(forWritingTo: dest.appendingPathComponent(saved.entries[1].path))
                    try file.write(contentsOf: Data([5]))
                    try file.close()
                    altered = true
                }
            })
            precondition(change == "none" && result == .completed)
            for name in ["a", "b"] {
                let copied = try Data(contentsOf: dest.appendingPathComponent(name))
                precondition(copied == data)
            }
        } catch NASExclusiveCopy.Failure.changedSource where change == "source" {
        } catch NASExclusiveCopy.Failure.changedTarget where change == "target" && altered {
        }
        print("PASS exFAT completed leaves resumed with change:", change)
    }
    do {
        let folder = root.appendingPathComponent("Early source")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        for n in 0..<8 {
            try Data(repeating: UInt8(n), count: 32768).write(to: folder.appendingPathComponent("Grüsse-\(n)"))
        }
        for mode in ["copy", "pause", "collision"] {
            let out = volume.appendingPathComponent("Early " + mode)
            let early = NASExclusiveCopy.EarlyExFAT()
            var count = 0, beforePlan = false
            let start = ProcessInfo.processInfo.systemUptime
            let stage = try NASExclusiveCopy.create(source: folder, target: out, journalParent: root,
                privateExFATJournal: true, earlyProgress: { bytes in
                    if count == 0 && bytes > 0 {
                        beforePlan = true
                        print("exFAT first bytes ms", Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
                    }
                }, earlyExFAT: early, planningProgress: { count = $0 })
            precondition(beforePlan && count == 8 && !fm.fileExists(atPath: out.path))
            if mode == "collision" {
                try Data([9]).write(to: out, options: .withoutOverwriting)
                do { _ = try NASExclusiveCopy.resume(stage, earlyExFAT: early); fatalError("collision") } catch {}
                let original = try Data(contentsOf: out)
                precondition(original == Data([9]))
            } else {
                var result = try NASExclusiveCopy.resume(stage, earlyExFAT: early, control: { mode == "pause" ? .pause : .proceed })
                if mode == "pause" {
                    precondition(result == .paused)
                    early.discard()
                    result = try NASExclusiveCopy.resume(stage)
                }
                precondition(result == .completed)
                for name in try fm.contentsOfDirectory(atPath: folder.path) {
                    let matches = fm.contentsEqual(atPath: folder.appendingPathComponent(name).path, andPath: out.appendingPathComponent(name).path)
                    precondition(matches)
                }
            }
            early.discard()
            let remaining = try fm.contentsOfDirectory(atPath: volume.path)
            precondition(!remaining.contains { $0.hasPrefix(".OpenCommander-Prefix-") })
            print("PASS exFAT early", mode)
            try fm.removeItem(at: out)
        }
    }
    try Data(repeating: 0x45, count: 3 * 1024 * 1024).write(to: source, options: .withoutOverwriting)
    try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: source.path)
    let changedTarget = volume.appendingPathComponent("Replacement Claim.bin")
    try previousBytes.write(to: changedTarget, options: .withoutOverwriting)
    let rejected = try NASExclusiveCopy.create(source: source, target: changedTarget, journalParent: root,
                                               replace: true, privateExFATJournal: true)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                         ofItemAtPath: changedTarget.path)
    let changedProof = try NASExclusiveCopy.rootFingerprint(changedTarget)
    do {
        _ = try NASExclusiveCopy.resume(rejected)
        fatalError("Replacement accepted a changed target version")
    } catch NASExclusiveCopy.Failure.changedTarget {}
    precondition(getxattr(changedTarget.path, "com.opencommander.replace-lock", nil, 0, 0, XATTR_NOFOLLOW) < 0 &&
                 errno == ENOATTR, "Rejected replacement kept its fresh claim")
    let cancelled = try NASExclusiveCopy.resume(rejected, control: { .cancel }, discardCancelledPayload: true)
    let cancelledJournal = try NASExclusiveCopy.inspect(rejected)
    precondition(cancelled == .cancelled && cancelledJournal.cancelCleanupDone == true &&
                 cancelledJournal.backupReady != true && cancelledJournal.entries.allSatisfy { !$0.owned },
                 "Rejecting an unclaimed replacement must allow cancellation without touching the destination")
    let preservedProof = try NASExclusiveCopy.rootFingerprint(changedTarget)
    precondition(preservedProof == changedProof)
    let foreignClaim = Data(UUID().uuidString.utf8)
    let claimName = "com.opencommander.replace-lock"
    let attributed = foreignClaim.withUnsafeBytes {
        setxattr(changedTarget.path, claimName, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW | XATTR_CREATE)
    }
    precondition(attributed == 0)
    let competing = try NASExclusiveCopy.create(source: source, target: changedTarget, journalParent: root,
                                                 replace: true, privateExFATJournal: true)
    do {
        _ = try NASExclusiveCopy.resume(competing)
        fatalError("Replacement overwrote another job's claim")
    } catch NASExclusiveCopy.Failure.conflict {}
    let cancelledCompeting = try NASExclusiveCopy.resume(competing, control: { .cancel }, discardCancelledPayload: true)
    var readback = [UInt8](repeating: 0, count: foreignClaim.count)
    precondition(cancelledCompeting == .cancelled &&
                 getxattr(changedTarget.path, claimName, &readback, readback.count, 0, XATTR_NOFOLLOW) == foreignClaim.count &&
                 Data(readback) == foreignClaim, "Cancelling the competing job changed a foreign claim")
    precondition(removexattr(changedTarget.path, claimName, XATTR_NOFOLLOW) == 0)
    var previousStat = stat()
    precondition(lstat(changedTarget.path, &previousStat) == 0)
    let retried = try NASExclusiveCopy.create(source: source, target: changedTarget, journalParent: root,
                                              replace: true, privateExFATJournal: true)
    let retriedOutcome = try NASExclusiveCopy.resume(retried)
    precondition(retriedOutcome == .completed)
    try NASExclusiveCopy.verifiedUndo(retried).undo(move: false)
    let restoredBytes = try Data(contentsOf: changedTarget)
    var restoredStat = stat()
    precondition(lstat(changedTarget.path, &restoredStat) == 0)
    let creationMatches = try matchesReplacementBirth(at: changedTarget, observed: restoredStat.st_birthtimespec,
        seconds: previousStat.st_birthtimespec.tv_sec, fraction: previousStat.st_birthtimespec.tv_nsec)
    precondition(restoredBytes == previousBytes &&
                 restoredStat.st_mtimespec.tv_sec == previousStat.st_mtimespec.tv_sec &&
                 restoredStat.st_mtimespec.tv_nsec == previousStat.st_mtimespec.tv_nsec &&
                 creationMatches &&
                 restoredStat.st_mode == previousStat.st_mode && restoredStat.st_flags == previousStat.st_flags,
                 """
                 exFAT replacement Undo did not restore the visible metadata
                 Bytes equal: \(restoredBytes == previousBytes)
                 Modified: \(previousStat.st_mtimespec) → \(restoredStat.st_mtimespec)
                 Created: \(previousStat.st_birthtimespec) → \(restoredStat.st_birthtimespec)
                 Mode: \(previousStat.st_mode) → \(restoredStat.st_mode)
                 Flags: \(previousStat.st_flags) → \(restoredStat.st_flags)
                 """)
    try JSONEncoder().encode([previousStat.st_birthtimespec.tv_sec, previousStat.st_birthtimespec.tv_nsec])
        .write(to: replacementBirthProof, options: .withoutOverwriting)
    print("PASS rejected replacement releases its own claim; cancellation keeps edited metadata and a new replacement can be undone")
    let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root, privateExFATJournal: true)
    try Data(stage.path.utf8).write(to: stagePath, options: .withoutOverwriting)
    try pauseCopy(stage)
    let cancel = try NASExclusiveCopy.create(source: source, target: cancelledTarget, journalParent: root, privateExFATJournal: true)
    try Data(cancel.path.utf8).write(to: cancelledStagePath, options: .withoutOverwriting)
    try pauseCopy(cancel)
    print("PASS exFAT copy paused after one durable block")
    try fm.copyItem(at: source, to: coldMoveSource)
    let coldMove = try NASExclusiveCopy.create(source: coldMoveSource, target: coldMoveTarget, journalParent: root,
                                               move: true, privateExFATJournal: true)
    try Data(coldMove.path.utf8).write(to: coldMoveStagePath, options: .withoutOverwriting)
    do {
        _ = try NASExclusiveCopy.resume(coldMove, fault: {
            if $0 == .retainedSource { throw InterruptedMove.retained }
        })
        fatalError("Move did not reach the source-retention checkpoint")
    } catch InterruptedMove.retained {
        precondition(!fm.fileExists(atPath: coldMoveSource.path))
        print("PASS exFAT move interrupted after durable source retention")
    }
    try Data(contentsOf: source).write(to: outboundSource, options: .withoutOverwriting)
    let outbound = try NASExclusiveCopy.create(source: outboundSource, target: outboundTarget, journalParent: root,
                                               move: true, privateExFATJournal: true)
    do {
        let base = try NASExclusiveCopy.inspect(outbound)
        precondition(!base.localLabelCandidate) // a move must stay strict
        var entry = base.entries[0]
        let labels = ["com.apple.provenance": Data(repeating: 2, count: 11),
                      "com.apple.macl": Data(repeating: 3, count: 72)]
        let original = entry.metadata
        entry.recordLocalLabels(labels)
        precondition(entry.targetMACL == nil && entry.targetProvenance == nil)
        entry.owned = true
        entry.complete = true
        entry.recordLocalLabels(labels.merging(["user.unrelated": Data([1])]) { x, _ in x })
        precondition(entry.metadata == original)
        precondition(entry.targetMetadata?.attributes == original?.attributes.merging(labels) { x, _ in x })
        entry.metadataApplied = true
        let published = entry.targetMetadata
        entry.recordLocalLabels(["com.apple.macl": Data([4])])
        precondition(entry.targetMetadata == published)
        print("PASS local APFS labels pinned for verification only, no unrelated attributes or changed labels accepted")
    }
    try Data(outbound.path.utf8).write(to: outboundStagePath, options: .withoutOverwriting)
    do {
        _ = try NASExclusiveCopy.resume(outbound, fault: {
            if $0 == .retainedSource { throw InterruptedMove.retained }
        })
        fatalError("Outbound move did not reach the source-retention checkpoint")
    } catch InterruptedMove.retained {
        precondition(!fm.fileExists(atPath: outboundSource.path))
        print("PASS exFAT source retained before interrupted outbound move")
    }
    try Data(contentsOf: source).write(to: peerSource, options: .withoutOverwriting)
    let peerStage = try NASExclusiveCopy.create(source: peerSource, target: peerTarget, journalParent: root,
                                                move: true, privateExFATJournal: true)
    try Data(peerStage.path.utf8).write(to: peerStagePath, options: .withoutOverwriting)
    try pauseCopy(peerStage)
    print("PASS move between distinct exFAT volumes pauses with its source intact")
    try Data(contentsOf: source).write(to: reverseSource, options: .withoutOverwriting)
    let reverseStage = try NASExclusiveCopy.create(source: reverseSource, target: reverseTarget, journalParent: root,
                                                   privateExFATJournal: true)
    try Data(reverseStage.path.utf8).write(to: reverseStagePath, options: .withoutOverwriting)
    try pauseCopy(reverseStage)
    try previousBytes.write(to: replacementTarget, options: .withoutOverwriting)
    let replacement = try NASExclusiveCopy.create(source: source, target: replacementTarget, journalParent: root,
                                                    replace: true, privateExFATJournal: true)
    try Data(replacement.path.utf8).write(to: replacementStagePath, options: .withoutOverwriting)
    do {
        _ = try NASExclusiveCopy.resume(replacement, fault: {
            if $0 == .retainedPrevious { throw InterruptedReplacement.retained }
        })
        fatalError("Did not reach exFAT replacement retention")
    } catch InterruptedReplacement.retained {
        precondition(!fm.fileExists(atPath: replacementTarget.path))
        print("PASS exFAT replacement interrupted after retaining its old target")
    }
    let seedReplacement = try NASExclusiveCopy.create(source: source, target: outboundReplacementSource,
                                                       journalParent: root, privateExFATJournal: true)
    let seedResult = try NASExclusiveCopy.resume(seedReplacement)
    precondition(seedResult == .completed)
    for (destination, stageFile) in [(outboundReplaceTarget, outboundReplaceStagePath),
                                     (outboundCancelTarget, outboundCancelStagePath)] {
        try previousBytes.write(to: destination, options: .withoutOverwriting)
        if destination == outboundCancelTarget {
            try NASExclusiveCopy.rootFingerprint(destination).write(to: outboundCancelProofPath)
        }
        let stage = try NASExclusiveCopy.create(source: outboundReplacementSource, target: destination, journalParent: root,
                                                replace: true, privateExFATJournal: true)
        try Data(stage.path.utf8).write(to: stageFile, options: .withoutOverwriting)
        try pauseCopy(stage)
    }
} else if arguments[2] == "wrong-volume" {
    let peerStage = URL(fileURLWithPath: try String(contentsOf: peerStagePath, encoding: .utf8))
    let journal = try NASExclusiveCopy.inspect(peerStage)
    precondition(journal.targetVolume != peerID)
    let foreign = Data("Different exFAT volume".utf8)
    try foreign.write(to: peerTarget, options: .withoutOverwriting)
    let initial = try fm.contentsOfDirectory(atPath: peer.path).sorted()
    for control in [NASExclusiveCopy.Control.proceed, .cancel] {
        do {
            _ = try NASExclusiveCopy.resume(peerStage, control: { control }, discardCancelledPayload: true)
            fatalError("Wrong exFAT volume accepted")
        } catch DurableFileCopy.Failure.targetVolumeChanged {}
    }
    let final = try fm.contentsOfDirectory(atPath: peer.path).sorted()
    let unchanged = try Data(contentsOf: peerTarget)
    let saved = try NASExclusiveCopy.inspect(peerStage)
    precondition(final == initial && unchanged == foreign && saved.state == .paused &&
                 fm.fileExists(atPath: peerSource.path))
    print("PASS a different exFAT target at the same path refuses Resume and Cancel without changes")

    let reverseStage = URL(fileURLWithPath: try String(contentsOf: reverseStagePath, encoding: .utf8))
    let partial = try Data(contentsOf: reverseTarget)
    try Data(contentsOf: source).write(to: reverseSource, options: .withoutOverwriting)
    do {
        _ = try NASExclusiveCopy.resume(reverseStage)
        fatalError("Wrong exFAT source with identical bytes accepted")
    } catch DurableFileCopy.Failure.sourceVolumeChanged {}
    let remaining = try Data(contentsOf: reverseTarget)
    let reverseJournal = try NASExclusiveCopy.inspect(reverseStage)
    precondition(partial == remaining && reverseJournal.state == .paused)
    print("PASS a byte-identical source on a different exFAT volume gets the source-volume failure")
} else {
    let expectedBirth = try JSONDecoder().decode([Int].self, from: Data(contentsOf: replacementBirthProof))
    let restoredReplacement = volume.appendingPathComponent("Replacement Claim.bin")
    var restoredInfo = stat()
    precondition(expectedBirth.count == 2 && lstat(restoredReplacement.path, &restoredInfo) == 0)
    let restoredBirth = try matchesReplacementBirth(at: restoredReplacement, observed: restoredInfo.st_birthtimespec,
        seconds: expectedBirth[0], fraction: expectedBirth[1])
    precondition(restoredBirth)
    print("PASS exFAT replacement Undo retains its exact creation time after reopening the volume")
    let stage = URL(fileURLWithPath: try String(contentsOf: stagePath, encoding: .utf8))
    let result = try NASExclusiveCopy.resume(stage)
    let original = try Data(contentsOf: source)
    let copied = try Data(contentsOf: target)
    precondition(result == .completed && copied == original)
    let reverseStage = URL(fileURLWithPath: try String(contentsOf: reverseStagePath, encoding: .utf8))
    let reverseResult = try NASExclusiveCopy.resume(reverseStage)
    let reverseBytes = try Data(contentsOf: reverseTarget)
    precondition(reverseResult == .completed && reverseBytes == original)
    print("PASS the same copy resumes when the original exFAT source returns")
    let outboundReplacementStage = URL(fileURLWithPath: try String(contentsOf: outboundReplaceStagePath, encoding: .utf8))
    let resumedOutboundReplacement = try NASExclusiveCopy.resume(outboundReplacementStage)
    let resumedOutboundBytes = try Data(contentsOf: outboundReplaceTarget)
    precondition(resumedOutboundReplacement == .completed && resumedOutboundBytes == original)
    print("PASS exFAT to APFS replacement resumes after the source remount in a new process")

    let outboundCancellationStage = URL(fileURLWithPath: try String(contentsOf: outboundCancelStagePath, encoding: .utf8))
    let cancelledOutbound = try NASExclusiveCopy.resume(outboundCancellationStage, control: { .cancel },
                                                       discardCancelledPayload: true)
    let restoredOutboundProof = try NASExclusiveCopy.rootFingerprint(outboundCancelTarget)
    let originalOutboundProof = try Data(contentsOf: outboundCancelProofPath)
    let outboundCancellation = try NASExclusiveCopy.summary(outboundCancellationStage)
    precondition(cancelledOutbound == .cancelled && outboundCancellation.cancelledPayloadDiscarded &&
                 restoredOutboundProof == originalOutboundProof)
    print("PASS exFAT to APFS replacement cancellation restores the original contents and metadata")
    let restored = root.appendingPathComponent("Restored")
    let restoreStage = try NASExclusiveCopy.create(source: target, target: restored, journalParent: root)
    let restoreResult = try NASExclusiveCopy.resume(restoreStage)
    let restoredFingerprint = try NASExclusiveCopy.rootFingerprint(restored)
    let sourceFingerprint = try NASExclusiveCopy.rootFingerprint(source)
    precondition(restoreResult == .completed && restoredFingerprint == sourceFingerprint)
    print("PASS exFAT remount and new process: exact content, portable mode and timestamps")

    let cancel = URL(fileURLWithPath: try String(contentsOf: cancelledStagePath, encoding: .utf8))
    let partial = try Data(contentsOf: cancelledTarget)
    enum InterruptedCancellation: Error { case retired }
    do {
        _ = try NASExclusiveCopy.resume(cancel, control: { .cancel }, fault: {
            if $0 == .cancelRetiredOutput { throw InterruptedCancellation.retired }
        }, discardCancelledPayload: true)
        fatalError("Cancellation did not reach the retirement checkpoint")
    } catch InterruptedCancellation.retired {}
    let stopped = try NASExclusiveCopy.resume(cancel, control: { .cancel }, discardCancelledPayload: true)
    let stoppedSummary = try NASExclusiveCopy.summary(cancel)
    let stoppedJournal = try NASExclusiveCopy.inspect(cancel)
    let retained = volume.appendingPathComponent(".OpenCommanderUndo-" + stoppedJournal.id)
        .appendingPathComponent("cancelled-output")
    let retainedBytes = try Data(contentsOf: retained)
    precondition(stopped == .cancelled && stoppedSummary.cancelledPayloadDiscarded &&
                 !fm.fileExists(atPath: cancelledTarget.path) && retainedBytes == partial)
    print("PASS exFAT Cancel after remount and interrupted retirement preserves the owned partial in recovery")

    let foreignTarget = volume.appendingPathComponent("Foreign.bin")
    let foreignStage = try NASExclusiveCopy.create(source: source, target: foreignTarget, journalParent: root, privateExFATJournal: true)
    try pauseCopy(foreignStage)
    let foreignBytes = Data("Unrelated file".utf8)
    try fm.moveItem(at: foreignTarget, to: volume.appendingPathComponent("Former partial.bin"))
    try foreignBytes.write(to: foreignTarget, options: .withoutOverwriting)
    do {
        _ = try NASExclusiveCopy.resume(foreignStage, control: { .cancel }, discardCancelledPayload: true)
        fatalError("Cancellation accepted a replacement file")
    } catch NASExclusiveCopy.Failure.changedTarget {
        let unchanged = try Data(contentsOf: foreignTarget)
        precondition(unchanged == foreignBytes)
        print("PASS exFAT Cancel preserves a foreign replacement")
    }

    let alias = volume.appendingPathComponent("GRÜßE 日本語.TXT")
    do {
        _ = try NASExclusiveCopy.create(source: source, target: alias, journalParent: root)
        fatalError("Case collision accepted")
    } catch NASExclusiveCopy.Failure.conflict {
        let existing = try Data(contentsOf: target)
        precondition(existing == original)
        print("PASS exFAT case-insensitive name conflict preserves the existing file")
    }

    let lateTarget = volume.appendingPathComponent("Late.txt")
    let lateStage = try NASExclusiveCopy.create(source: source, target: lateTarget, journalParent: root)
    let lateAlias = volume.appendingPathComponent("LATE.TXT")
    let otherContents = Data("Other writer".utf8)
    try otherContents.write(to: lateAlias, options: .withoutOverwriting)
    do {
        _ = try NASExclusiveCopy.resume(lateStage)
        fatalError("Late case collision accepted")
    } catch NASExclusiveCopy.Failure.conflict {
        let existing = try Data(contentsOf: lateAlias)
        precondition(existing == otherContents)
        print("PASS exFAT collision after planning preserves the other writer's bytes")
    }

    let directory = root.appendingPathComponent("Folder", isDirectory: true)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    let name = "Caf\u{00e9} %25.txt"
    let child = "Gr\u{00fc}\u{00df}e"
    let sourceChild = directory.path + "/" + child
    precondition(mkdir(sourceChild, 0o700) == 0)
    let unicodeSeed = directory.appendingPathComponent("seed")
    try Data().write(to: unicodeSeed, options: .withoutOverwriting)
    precondition(rename(unicodeSeed.path, sourceChild + "/" + name) == 0)
    let tree = volume.appendingPathComponent("Folder", isDirectory: true)
    let treeStage = try NASExclusiveCopy.create(source: directory, target: tree, journalParent: root, privateExFATJournal: true)
    let treeResult = try NASExclusiveCopy.resume(treeStage)
    let targetChild = tree.path + "/" + child
    let directories = try fm.contentsOfDirectory(atPath: tree.path)
    guard directories.count == 1, directories[0] == child else {
        fatalError("exFAT copy changed the Unicode directory name")
    }
    let leaves = try fm.contentsOfDirectory(atPath: targetChild)
    guard leaves.count == 1, leaves[0] == name else {
        fatalError("exFAT copy changed the Unicode file name")
    }
    let member = try Data(contentsOf: URL.nativeFileURL(targetChild + "/" + name))
    precondition(treeResult == .completed && member.isEmpty)
    print("PASS exFAT nested Unicode directory and empty file preserve spelling and contents")

    let longTree = root.appendingPathComponent("Long members", isDirectory: true)
    try fm.createDirectory(at: longTree, withIntermediateDirectories: false)
    let longChild = longTree.appendingPathComponent(String(repeating: "b", count: 250) + ".txt")
    let shortChild = longTree.appendingPathComponent("A.txt")
    try foreignBytes.write(to: shortChild, options: .withoutOverwriting)
    try otherContents.write(to: longChild, options: .withoutOverwriting)
    let untouchedTarget = volume.appendingPathComponent("Untouched folder", isDirectory: true)
    try fm.createDirectory(at: untouchedTarget, withIntermediateDirectories: false)
    let previousChild = untouchedTarget.appendingPathComponent("Previous.txt")
    try foreignBytes.write(to: previousChild, options: .withoutOverwriting)
    let beforeRejection = try NASExclusiveCopy.rootFingerprint(volume)
    let privateEntries = try Set(fm.contentsOfDirectory(atPath: root.path))
    for (destination, replace) in [(volume.appendingPathComponent("New folder"), false), (untouchedTarget, true)] {
        do {
            _ = try NASExclusiveCopy.create(source: longTree, target: destination, journalParent: root,
                                            replace: replace, privateExFATJournal: true)
            fatalError("Oversized exFAT member passed planning")
        } catch NASExclusiveCopy.Failure.exFATNameTooLong {
            let afterRejection = try NASExclusiveCopy.rootFingerprint(volume)
            let currentPrivateEntries = try Set(fm.contentsOfDirectory(atPath: root.path))
            let sourceBytes = try Data(contentsOf: longChild)
            precondition(afterRejection == beforeRejection && currentPrivateEntries == privateEntries &&
                         sourceBytes == otherContents)
        }
    }
    print("PASS exFAT rejects an unrepresentable nested name before creating a partial tree or retaining an existing target")

    // Older versions could persist this plan. Build its on-disk representation
    // without running the old engine or weakening the current admission check.
    let legacyTarget = volume.appendingPathComponent("Legacy long members", isDirectory: true)
    let supportedChild = longTree.appendingPathComponent(String(repeating: "b", count: 249) + ".txt")
    try fm.moveItem(at: longChild, to: supportedChild)
    let legacyStage = try NASExclusiveCopy.create(source: longTree, target: legacyTarget, journalParent: root,
                                                  privateExFATJournal: true)
    try fm.moveItem(at: supportedChild, to: longChild)
    let legacyFile = legacyStage.appendingPathComponent("exclusive.json")
    var legacyPlan = try JSONSerialization.jsonObject(with: Data(contentsOf: legacyFile)) as! [String: Any]
    var legacyEntries = legacyPlan["entries"] as! [[String: Any]]
    let renamedIndex = legacyEntries.firstIndex { ($0["path"] as? String) == supportedChild.lastPathComponent }!
    legacyEntries[renamedIndex]["path"] = longChild.lastPathComponent
    legacyPlan["entries"] = legacyEntries
    try JSONSerialization.data(withJSONObject: legacyPlan).write(to: legacyFile, options: .atomic)
    do {
        _ = try NASExclusiveCopy.resume(legacyStage)
        fatalError("An older oversized exFAT plan resumed")
    } catch NASExclusiveCopy.Failure.exFATNameTooLong {
        precondition(!fm.fileExists(atPath: legacyTarget.path))
    }
    let cancellation = try NASExclusiveCopy.resume(legacyStage, control: { .cancel }, discardCancelledPayload: true)
    let legacySource = try Data(contentsOf: longChild)
    precondition(cancellation == .cancelled && !fm.fileExists(atPath: legacyTarget.path) && legacySource == otherContents)
    print("PASS exFAT refuses to resume an older oversized plan and permits cancellation")

    let otherParent = root.appendingPathComponent("Other journal parent", isDirectory: true)
    try fm.createDirectory(at: otherParent, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let copiedJournal = otherParent.appendingPathComponent(stage.lastPathComponent, isDirectory: true)
    try fm.copyItem(at: stage, to: copiedJournal)
    do {
        _ = try NASExclusiveCopy.verifiedUndo(copiedJournal)
        fatalError("Copied journal authorized Undo")
    } catch NASExclusiveCopy.Failure.invalidJournal {
        let existing = try Data(contentsOf: target)
        precondition(existing == original)
        print("PASS a journal copied into another private folder cannot authorize exFAT Undo")
    }

    let record = try NASExclusiveCopy.verifiedUndo(stage)
    let serialized = try JSONEncoder().encode(record)
    let restoredRecord = try JSONDecoder().decode(FileUndoRecord.self, from: serialized)
    try restoredRecord.undo(move: false)
    let untouchedSource = try Data(contentsOf: source)
    precondition(restoredRecord.completed && !fm.fileExists(atPath: target.path) && untouchedSource == original)
    print("PASS exFAT Undo with a serialized receipt and private APFS journal preserves the source")

    let conflictReceipt = try NASExclusiveCopy.verifiedUndo(treeStage)
    let foreignChild = tree.appendingPathComponent("Other writer")
    try Data([0x42]).write(to: foreignChild, options: .withoutOverwriting)
    do {
        try conflictReceipt.undo(move: false)
        fatalError("Undo accepted a changed folder")
    } catch NASExclusiveCopy.Failure.changedTarget {
        precondition(fm.fileExists(atPath: foreignChild.path))
        print("PASS exFAT Undo refuses a changed folder")
    }

    let queueDirectory = root.appendingPathComponent("Queue", isDirectory: true)
    let queue = DurableTransferQueue(directory: queueDirectory)
    var job: DurableTransferQueue.Job?
    queue.changed = { jobs, _, error in
        precondition(error == nil)
        job = jobs.first
    }
    queue.enqueue(source: source, destination: foreignTarget)
    let deadline = Date().addingTimeInterval(20)
    while job?.state != .completed, job?.state != .failed, Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let job, job.state == .completed, let stagePath = job.staging else {
        fatalError("exFAT queue failed: \(job?.errorMessage ?? "no terminal status")")
    }
    let resultURL = URL(fileURLWithPath: job.destination)
    let resultBytes = try Data(contentsOf: resultURL)
    let unchanged = try Data(contentsOf: foreignTarget)
    let saved = try NASExclusiveCopy.inspect(URL(fileURLWithPath: stagePath))
    precondition(saved.privateExFATJournalParent == queueDirectory.path && resultURL != foreignTarget &&
                 resultBytes == original && unchanged == foreignBytes)
    guard let queuedUndo = try DurableTransferQueue.completion(job) else { fatalError("Missing queue Undo receipt") }
    print("PASS exFAT queue selects the private journal, keeps both names, and records Undo")

    let longPayload = Data("Long-name copy".utf8)
    for (character, count, shortenedCount, hasConflict) in [("a", 251, 245, true), ("📁", 125, 122, true),
                                                               ("z", 251, 245, false)] {
        let longName = String(repeating: character, count: count) + ".txt"
        let longSource = root.appendingPathComponent(longName)
        let longTarget = volume.appendingPathComponent(longName)
        try longPayload.write(to: longSource, options: .withoutOverwriting)
        if hasConflict { try foreignBytes.write(to: longTarget, options: .withoutOverwriting) }
        var longNameJob: DurableTransferQueue.Job?
        queue.changed = { jobs, _, error in
            precondition(error == nil)
            longNameJob = jobs.first { $0.source == longSource.path }
        }
        queue.enqueue(source: longSource, destination: longTarget)
        let longNameDeadline = Date().addingTimeInterval(20)
        while longNameJob?.state != .completed, longNameJob?.state != .failed, Date() < longNameDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        guard let longNameJob, longNameJob.state == .completed else {
            fatalError("exFAT long-name copy failed: \(longNameJob?.errorMessage ?? "missing status")")
        }
        let longResult = URL(fileURLWithPath: longNameJob.destination)
        let longResultBytes = try Data(contentsOf: longResult)
        precondition(longResult.lastPathComponent == String(repeating: character, count: shortenedCount) + " (2).txt" &&
                     longResultBytes == longPayload)
        if hasConflict {
            let longTargetBytes = try Data(contentsOf: longTarget)
            precondition(longTargetBytes == foreignBytes)
        } else { precondition(!fm.fileExists(atPath: longTarget.path)) }
    }
    print("PASS exFAT Keep Both shortens a maximum-length name and preserves both files")

    let roundTripTarget = root.appendingPathComponent("Queue Round Trip.txt")
    var roundTripJob: DurableTransferQueue.Job?
    queue.changed = { jobs, _, error in
        precondition(error == nil)
        roundTripJob = jobs.first { $0.destination == roundTripTarget.path }
    }
    queue.enqueue(source: resultURL, destination: roundTripTarget)
    let roundTripDeadline = Date().addingTimeInterval(20)
    while roundTripJob?.state != .completed, roundTripJob?.state != .failed, Date() < roundTripDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let roundTripJob, roundTripJob.state == .completed else {
        fatalError("Queued exFAT to APFS copy failed: \(roundTripJob?.errorMessage ?? "no completion")")
    }
    let roundTripFingerprint = try NASExclusiveCopy.rootFingerprint(roundTripTarget)
    guard roundTripFingerprint == sourceFingerprint else {
        fatalError("Queued exFAT to APFS copy lost the source metadata")
    }
    guard let roundTripUndo = try DurableTransferQueue.completion(roundTripJob) else {
        fatalError("Missing exFAT to APFS copy Undo receipt")
    }
    try roundTripUndo.undo(move: false)
    precondition(!fm.fileExists(atPath: roundTripTarget.path) && fm.fileExists(atPath: resultURL.path))
    print("PASS queued exFAT to APFS copy restores portable metadata and supports Undo")

    let outboundReplacement = root.appendingPathComponent("Queue Round Trip Replacement.txt")
    try previousBytes.write(to: outboundReplacement, options: .withoutOverwriting)
    let previousFingerprint = try NASExclusiveCopy.rootFingerprint(outboundReplacement)
    let exFATFingerprint = try NASExclusiveCopy.rootFingerprint(resultURL)
    var outboundReplacementJob: DurableTransferQueue.Job?
    queue.changed = { jobs, _, error in
        precondition(error == nil)
        outboundReplacementJob = jobs.first { $0.destination == outboundReplacement.path }
    }
    queue.enqueue(source: resultURL, destination: outboundReplacement, replace: true)
    let outboundReplacementDeadline = Date().addingTimeInterval(20)
    while outboundReplacementJob?.state != .completed, outboundReplacementJob?.state != .failed,
          Date() < outboundReplacementDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let outboundReplacementJob, outboundReplacementJob.state == .completed,
          let replacementReceipt = try DurableTransferQueue.completion(outboundReplacementJob) else {
        fatalError("Queued exFAT to APFS replacement failed: \(outboundReplacementJob?.errorMessage ?? "no completion")")
    }
    let replacementFingerprint = try NASExclusiveCopy.rootFingerprint(outboundReplacement)
    precondition(replacementFingerprint == sourceFingerprint, "Replacement lost the exFAT source metadata")
    try replacementReceipt.undo(move: false)
    let restoredPreviousFingerprint = try NASExclusiveCopy.rootFingerprint(outboundReplacement)
    let unchangedExFATFingerprint = try NASExclusiveCopy.rootFingerprint(resultURL)
    precondition(restoredPreviousFingerprint == previousFingerprint, "Undo changed the previous APFS target")
    precondition(unchangedExFATFingerprint == exFATFingerprint, "Undo changed the exFAT source")
    print("PASS queued exFAT to APFS replacement preserves source metadata and Undo restores the prior target")
    try queuedUndo.undo(move: false)
    precondition(!fm.fileExists(atPath: resultURL.path) && fm.fileExists(atPath: foreignTarget.path))

    let outboundMoveTarget = root.appendingPathComponent("Outbound Move Replacement.bin")
    try previousBytes.write(to: outboundMoveTarget, options: .withoutOverwriting)
    let outboundMoveSourceProof = try NASExclusiveCopy.rootFingerprint(outboundReplacementSource)
    let outboundMoveTargetProof = try NASExclusiveCopy.rootFingerprint(outboundMoveTarget)
    var outboundMoveJob: DurableTransferQueue.Job?
    queue.changed = { jobs, _, error in
        precondition(error == nil)
        outboundMoveJob = jobs.first { $0.destination == outboundMoveTarget.path }
    }
    queue.enqueue(source: outboundReplacementSource, destination: outboundMoveTarget, move: true, replace: true)
    let outboundMoveDeadline = Date().addingTimeInterval(20)
    while outboundMoveJob?.state != .completed, outboundMoveJob?.state != .failed, Date() < outboundMoveDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let outboundMoveJob, outboundMoveJob.state == .completed,
          let outboundMoveUndo = try DurableTransferQueue.completion(outboundMoveJob) else {
        fatalError("Queued exFAT to APFS move with replacement failed: \(outboundMoveJob?.errorMessage ?? "no completion")")
    }
    precondition(!fm.fileExists(atPath: outboundReplacementSource.path))
    let movedProof = try NASExclusiveCopy.rootFingerprint(outboundMoveTarget)
    precondition(movedProof == sourceFingerprint)
    try outboundMoveUndo.undo(move: true)
    let restoredMoveSourceProof = try NASExclusiveCopy.rootFingerprint(outboundReplacementSource)
    let restoredMoveTargetProof = try NASExclusiveCopy.rootFingerprint(outboundMoveTarget)
    precondition(restoredMoveSourceProof == outboundMoveSourceProof && restoredMoveTargetProof == outboundMoveTargetProof)
    print("PASS queued exFAT to APFS move with replacement and Undo restore both entries and their metadata")

    let cancelQueueDirectory = root.appendingPathComponent("Cancel Queue", isDirectory: true)
    try fm.createDirectory(at: cancelQueueDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let queueTarget = volume.appendingPathComponent("Queue Cancel.bin")
    let queueStage = try NASExclusiveCopy.create(source: source, target: queueTarget, journalParent: cancelQueueDirectory,
                                                  privateExFATJournal: true)
    try pauseCopy(queueStage)
    var seed = DurableTransferQueue.Job(source: source.path, destination: queueTarget.path)
    seed.staging = queueStage.path
    seed.engine = "nas-exclusive"
    seed.state = .paused
    seed.bytes = 1024 * 1024
    seed.total = Int64(original.count)
    let seedObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(seed))
    let queueState = try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 2, "jobs": [seedObject]])
    try queueState.write(to: cancelQueueDirectory.appendingPathComponent("copy-jobs-v1.json"))
    let cancelQueue = DurableTransferQueue(directory: cancelQueueDirectory)
    var cancelled: DurableTransferQueue.Job?
    cancelQueue.changed = { jobs, _, error in
        precondition(error == nil)
        cancelled = jobs.first
    }
    cancelQueue.control(seed.id, .cancel)
    let cancelDeadline = Date().addingTimeInterval(20)
    while cancelled?.state != .cancelled, Date() < cancelDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let cancelled, cancelled.state == .cancelled, let recoveryPath = cancelled.recoveryPath else {
        fatalError("exFAT queue did not record the cancellation recovery path")
    }
    precondition(cancelled.statusKey == "transfer_cancelled" && cancelled.canForget &&
                 cancelled.routeDescription.contains(recoveryPath) && fm.fileExists(atPath: recoveryPath) &&
                 !fm.fileExists(atPath: queueTarget.path))
    print("PASS exFAT queue cancellation displays the retained recovery path")

    let cancelFolder = root.appendingPathComponent("Cancel Folder", isDirectory: true)
    try fm.createDirectory(at: cancelFolder, withIntermediateDirectories: false)
    try original.write(to: cancelFolder.appendingPathComponent("Grüße.bin"), options: .withoutOverwriting)
    let folderTarget = volume.appendingPathComponent("Cancelled Folder", isDirectory: true)
    let folderStage = try NASExclusiveCopy.create(source: cancelFolder, target: folderTarget, journalParent: root,
                                                   privateExFATJournal: true)
    try pauseCopy(folderStage)
    let folderStopped = try NASExclusiveCopy.resume(folderStage, control: { .cancel }, discardCancelledPayload: true)
    let folderSummary = try NASExclusiveCopy.summary(folderStage)
    precondition(folderStopped == .cancelled && folderSummary.cancelledPayloadDiscarded &&
                 !fm.fileExists(atPath: folderTarget.path) && fm.fileExists(atPath: cancelFolder.path))
    print("PASS exFAT folder cancellation retains the partial and leaves the source tree intact")

    let moveStage = URL(fileURLWithPath: try String(contentsOf: coldMoveStagePath, encoding: .utf8))
    let moveResult = try NASExclusiveCopy.resume(moveStage)
    let movedBytes = try Data(contentsOf: coldMoveTarget)
    precondition(moveResult == .completed && movedBytes == original && !fm.fileExists(atPath: coldMoveSource.path))
    let moveUndo = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(NASExclusiveCopy.verifiedUndo(moveStage)))
    try moveUndo.undo(move: true)
    let restoredMoveSource = try Data(contentsOf: coldMoveSource)
    precondition(restoredMoveSource == original && !fm.fileExists(atPath: coldMoveTarget.path))
    print("PASS APFS to exFAT move reconciles after remount in a new process and Undo restores the exact source")

    let changedSource = root.appendingPathComponent("Changed Move Source.bin")
    let changedTarget = volume.appendingPathComponent("Changed Move Target.bin")
    try original.write(to: changedSource, options: .withoutOverwriting)
    let changedStage = try NASExclusiveCopy.create(source: changedSource, target: changedTarget, journalParent: root,
                                                    move: true, privateExFATJournal: true)
    do {
        _ = try NASExclusiveCopy.resume(changedStage, fault: {
            if $0 == .willRetainSource { try foreignBytes.write(to: changedSource, options: .atomic) }
        })
        fatalError("Move accepted changed source bytes")
    } catch NASExclusiveCopy.Failure.changedSource {
        let changed = try Data(contentsOf: changedSource)
        let published = try Data(contentsOf: changedTarget)
        precondition(changed == foreignBytes && published == original)
        print("PASS exFAT move retains a source changed before retirement")
    }

    let cancelMoveSource = root.appendingPathComponent("Cancelled Move Source.bin")
    let cancelMoveTarget = volume.appendingPathComponent("Cancelled Move Target.bin")
    try original.write(to: cancelMoveSource, options: .withoutOverwriting)
    let cancelMoveStage = try NASExclusiveCopy.create(source: cancelMoveSource, target: cancelMoveTarget, journalParent: root,
                                                       move: true, privateExFATJournal: true)
    var shouldCancelMove = false
    let cancelledMove = try NASExclusiveCopy.resume(cancelMoveStage, control: { shouldCancelMove ? .cancel : .proceed },
        fault: { if $0 == .willRetainSource { shouldCancelMove = true } }, discardCancelledPayload: true)
    let cancelMoveSummary = try NASExclusiveCopy.summary(cancelMoveStage)
    let keptSource = try Data(contentsOf: cancelMoveSource)
    precondition(cancelledMove == .cancelled && cancelMoveSummary.cancelledPayloadDiscarded &&
                 keptSource == original && !fm.fileExists(atPath: cancelMoveTarget.path))
    print("PASS exFAT move cancellation at source retention leaves the original source intact")

    let queuedMoveSource = root.appendingPathComponent("Queued Move Source", isDirectory: true)
    try fm.createDirectory(at: queuedMoveSource, withIntermediateDirectories: false)
    try original.write(to: queuedMoveSource.appendingPathComponent("Member.bin"), options: .withoutOverwriting)
    let queuedMoveTarget = volume.appendingPathComponent("Queued Move Target", isDirectory: true)
    let moveQueue = DurableTransferQueue(directory: root.appendingPathComponent("Move Queue", isDirectory: true))
    var movedJob: DurableTransferQueue.Job?
    moveQueue.changed = { jobs, _, error in
        precondition(error == nil)
        movedJob = jobs.first
    }
    moveQueue.enqueue(source: queuedMoveSource, destination: queuedMoveTarget, move: true)
    let moveDeadline = Date().addingTimeInterval(20)
    while movedJob?.state != .completed, movedJob?.state != .failed, Date() < moveDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let movedJob, movedJob.state == .completed, let folderUndo = try DurableTransferQueue.completion(movedJob) else {
        fatalError("exFAT queued folder move failed: \(movedJob?.errorMessage ?? "no completion")")
    }
    let movedMember = try Data(contentsOf: queuedMoveTarget.appendingPathComponent("Member.bin"))
    precondition(movedMember == original && !fm.fileExists(atPath: queuedMoveSource.path))
    try folderUndo.undo(move: true)
    let restoredMember = try Data(contentsOf: queuedMoveSource.appendingPathComponent("Member.bin"))
    precondition(restoredMember == original && !fm.fileExists(atPath: queuedMoveTarget.path))
    print("PASS exFAT queue moves and undoes an APFS folder with exact member bytes")

    let outbound = URL(fileURLWithPath: try String(contentsOf: outboundStagePath, encoding: .utf8))
    let outboundResult = try NASExclusiveCopy.resume(outbound)
    let outboundBytes = try Data(contentsOf: outboundTarget)
    precondition(outboundResult == .completed && outboundBytes == original && !fm.fileExists(atPath: outboundSource.path))
    let outboundUndo = try JSONDecoder().decode(FileUndoRecord.self,
        from: JSONEncoder().encode(NASExclusiveCopy.verifiedUndo(outbound)))
    try foreignBytes.write(to: outboundSource, options: .withoutOverwriting)
    do {
        try outboundUndo.undo(move: true)
        fatalError("Undo overwrote a new source occupant")
    } catch NASExclusiveCopy.Failure.conflict {
        let occupant = try Data(contentsOf: outboundSource)
        let unchanged = try Data(contentsOf: outboundTarget)
        precondition(occupant == foreignBytes && unchanged == original)
        print("PASS outbound exFAT Undo preserves a new source occupant and the moved copy")
    }
    try fm.moveItem(at: outboundSource, to: volume.appendingPathComponent("New Occupant.bin"))
    try outboundUndo.undo(move: true)
    let restoredOutbound = try Data(contentsOf: outboundSource)
    precondition(restoredOutbound == original && !fm.fileExists(atPath: outboundTarget.path))
    print("PASS exFAT to APFS move reconciles after remount and Undo restores the original bytes")

    let outboundFolder = volume.appendingPathComponent("Outbound Folder", isDirectory: true)
    try fm.createDirectory(at: outboundFolder, withIntermediateDirectories: false)
    try original.write(to: outboundFolder.appendingPathComponent("Grüße.bin"), options: .withoutOverwriting)
    let outboundFolderTarget = root.appendingPathComponent("Outbound Folder Target", isDirectory: true)
    let outboundQueue = DurableTransferQueue(directory: root.appendingPathComponent("Outbound Queue", isDirectory: true))
    var outboundJob: DurableTransferQueue.Job?
    outboundQueue.changed = { jobs, _, error in
        precondition(error == nil)
        outboundJob = jobs.first
    }
    outboundQueue.enqueue(source: outboundFolder, destination: outboundFolderTarget, move: true)
    let outboundDeadline = Date().addingTimeInterval(20)
    while outboundJob?.state != .completed, outboundJob?.state != .failed, Date() < outboundDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let outboundJob, outboundJob.state == .completed,
          let outboundFolderUndo = try DurableTransferQueue.completion(outboundJob) else {
        fatalError("Outbound queued folder move failed: \(outboundJob?.errorMessage ?? "no completion")")
    }
    let outboundMember = try Data(contentsOf: outboundFolderTarget.appendingPathComponent("Grüße.bin"))
    precondition(outboundMember == original && !fm.fileExists(atPath: outboundFolder.path))
    try outboundFolderUndo.undo(move: true)
    let restoredOutboundMember = try Data(contentsOf: outboundFolder.appendingPathComponent("Grüße.bin"))
    precondition(restoredOutboundMember == original && !fm.fileExists(atPath: outboundFolderTarget.path))
    print("PASS exFAT queue moves and undoes an outbound folder with exact Unicode member bytes")

    let peerStage = URL(fileURLWithPath: try String(contentsOf: peerStagePath, encoding: .utf8))
    let peerMoved = try NASExclusiveCopy.resume(peerStage)
    let peerBytes = try Data(contentsOf: peerTarget)
    precondition(peerMoved == .completed && peerBytes == original && !fm.fileExists(atPath: peerSource.path))
    let peerUndo = try JSONDecoder().decode(FileUndoRecord.self,
        from: JSONEncoder().encode(NASExclusiveCopy.verifiedUndo(peerStage)))
    try peerUndo.undo(move: true)
    let restoredPeer = try Data(contentsOf: peerSource)
    precondition(restoredPeer == original && !fm.fileExists(atPath: peerTarget.path))
    print("PASS move between exFAT volumes resumes after both remount and Undo restores the source")

    let pairFolder = volume.appendingPathComponent("Pair Folder", isDirectory: true)
    let pairFolderTarget = peer.appendingPathComponent("Pair Folder", isDirectory: true)
    try fm.createDirectory(at: pairFolder, withIntermediateDirectories: false)
    try original.write(to: pairFolder.appendingPathComponent("日本語.bin"), options: .withoutOverwriting)
    var pairJob: DurableTransferQueue.Job?
    outboundQueue.changed = { jobs, _, error in
        precondition(error == nil)
        pairJob = jobs.first { $0.source == pairFolder.path }
    }
    outboundQueue.enqueue(source: pairFolder, destination: pairFolderTarget, move: true)
    let pairDeadline = Date().addingTimeInterval(20)
    while pairJob?.state != .completed, pairJob?.state != .failed, Date() < pairDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let pairJob, pairJob.state == .completed, let pairUndo = try DurableTransferQueue.completion(pairJob) else {
        fatalError("Queued move between exFAT volumes failed: \(pairJob?.errorMessage ?? "no completion")")
    }
    let pairMember = try Data(contentsOf: pairFolderTarget.appendingPathComponent("日本語.bin"))
    precondition(pairMember == original && !fm.fileExists(atPath: pairFolder.path))
    try pairUndo.undo(move: true)
    let restoredPairMember = try Data(contentsOf: pairFolder.appendingPathComponent("日本語.bin"))
    precondition(restoredPairMember == original && !fm.fileExists(atPath: pairFolderTarget.path))
    print("PASS queue moves a Unicode folder between exFAT volumes and Undo restores it")

    let replacement = URL(fileURLWithPath: try String(contentsOf: replacementStagePath, encoding: .utf8))
    let replaced = try NASExclusiveCopy.resume(replacement)
    let replacementBytes = try Data(contentsOf: replacementTarget)
    precondition(replaced == .completed && replacementBytes == original)
    let replacementUndo = try JSONDecoder().decode(FileUndoRecord.self,
        from: JSONEncoder().encode(NASExclusiveCopy.verifiedUndo(replacement)))
    try replacementUndo.undo(move: false)
    let restoredPrevious = try Data(contentsOf: replacementTarget)
    precondition(restoredPrevious == previousBytes)
    print("PASS exFAT replacement resumes after remount and Undo restores the prior bytes")

    let cancelReplacement = try NASExclusiveCopy.create(source: source, target: replacementTarget, journalParent: root,
                                                          replace: true, privateExFATJournal: true)
    try pauseCopy(cancelReplacement)
    let stoppedReplacement = try NASExclusiveCopy.resume(cancelReplacement, control: { .cancel },
                                                           discardCancelledPayload: true)
    let cancelledReplacement = try NASExclusiveCopy.summary(cancelReplacement)
    let afterCancel = try Data(contentsOf: replacementTarget)
    precondition(stoppedReplacement == .cancelled && cancelledReplacement.cancelledPayloadDiscarded &&
                 afterCancel == previousBytes)
    print("PASS exFAT Cancel restores the previous target after a partially written replacement")

    let alteredBackupTarget = peer.appendingPathComponent("Altered Backup.bin")
    try previousBytes.write(to: alteredBackupTarget, options: .withoutOverwriting)
    let alteredBackupStage = try NASExclusiveCopy.create(source: source, target: alteredBackupTarget, journalParent: root,
                                                         replace: true, privateExFATJournal: true)
    try pauseCopy(alteredBackupStage)
    let partialReplacement = try Data(contentsOf: alteredBackupTarget)
    guard let alteredBackup = try NASExclusiveCopy.summary(alteredBackupStage).backup else {
        fatalError("Missing original target backup")
    }
    try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                         ofItemAtPath: alteredBackup.path)
    do {
        _ = try NASExclusiveCopy.resume(alteredBackupStage, control: { .cancel }, discardCancelledPayload: true)
        fatalError("Cancellation accepted a changed timestamp on its replacement backup")
    } catch NASExclusiveCopy.Failure.previousReplacementMetadataChanged {
        let intactPartial = try Data(contentsOf: alteredBackupTarget)
        let intactBackup = try Data(contentsOf: alteredBackup)
        precondition(intactPartial == partialReplacement && intactBackup == previousBytes)
        print("PASS exFAT Cancel reports altered backup metadata and preserves both versions")
    }
    try foreignBytes.write(to: alteredBackup)
    do {
        _ = try NASExclusiveCopy.resume(alteredBackupStage, control: { .cancel }, discardCancelledPayload: true)
        fatalError("Cancellation accepted a changed original target backup")
    } catch NASExclusiveCopy.Failure.changedTarget {
        let intactPartial = try Data(contentsOf: alteredBackupTarget)
        let intactBackup = try Data(contentsOf: alteredBackup)
        precondition(intactPartial == partialReplacement && intactBackup == foreignBytes)
        print("PASS exFAT Cancel refuses an altered replacement backup and keeps both versions")
    }

    let replaceMoveSource = volume.appendingPathComponent("Replace Move Source.bin")
    let replaceMoveTarget = peer.appendingPathComponent("Replace Move Target.bin")
    try original.write(to: replaceMoveSource, options: .withoutOverwriting)
    try previousBytes.write(to: replaceMoveTarget, options: .withoutOverwriting)
    var replaceJob: DurableTransferQueue.Job?
    outboundQueue.changed = { jobs, _, error in
        precondition(error == nil)
        replaceJob = jobs.first { $0.source == replaceMoveSource.path }
    }
    outboundQueue.enqueue(source: replaceMoveSource, destination: replaceMoveTarget, move: true, replace: true)
    let replaceDeadline = Date().addingTimeInterval(20)
    while replaceJob?.state != .completed, replaceJob?.state != .failed, Date() < replaceDeadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    guard let replaceJob, replaceJob.state == .completed, let replaceUndo = try DurableTransferQueue.completion(replaceJob) else {
        fatalError("Queued exFAT move with replacement failed: \(replaceJob?.errorMessage ?? "no completion")")
    }
    let replacedMoveBytes = try Data(contentsOf: replaceMoveTarget)
    precondition(replacedMoveBytes == original && !fm.fileExists(atPath: replaceMoveSource.path))
    try replaceUndo.undo(move: true)
    let restoredMoveBytes = try Data(contentsOf: replaceMoveSource)
    let restoredTargetBytes = try Data(contentsOf: replaceMoveTarget)
    precondition(restoredMoveBytes == original && restoredTargetBytes == previousBytes)
    print("PASS exFAT queue move with replacement and Undo restore both previous entries")
}
