import Foundation
import Darwin

private struct Failure: Error { let text: String }
@MainActor private func check(_ value: @autoclosure () throws -> Bool, _ text: String) throws {
    if try !value() { throw Failure(text: text) }
}
@MainActor private func wait(_ predicate: () -> Bool) async throws {
    for _ in 0..<1000 { if predicate() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
    throw Failure(text: "timed out")
}
@MainActor private func rejects(_ action: () throws -> Void) throws {
    do { try action() } catch { return }; throw Failure(text: "expected refusal")
}
@main private struct Main {
    @MainActor static func main() async {
        setbuf(stdout, nil)
        DispatchQueue.global().asyncAfter(deadline: .now() + 45) { fputs("FAIL local completion timeout\n", stderr); exit(1) }
        if CommandLine.arguments.count == 3 {
            let mode = CommandLine.arguments[1]
            let stage = URL(fileURLWithPath: CommandLine.arguments[2])
            guard stage.path.hasPrefix("/private/tmp/OpenCommander-LocalCompletion-"),
                  ["--kill-before-claim", "--kill-after-publication"].contains(mode) else { exit(2) }
            let checkpoint: NASExclusiveCopy.Checkpoint = mode == "--kill-before-claim"
                ? .createdUnclaimedPrivateFile : .publishedPreparedFile
            do {
                _ = try NASExclusiveCopy.resume(stage, fault: {
                    if $0 == checkpoint { kill(getpid(), SIGKILL); _exit(98) }
                })
            } catch { fputs("FAIL child \(error)\n", stderr) }
            exit(2)
        }
        do { try await run() } catch { fputs("FAIL \(error)\n", stderr); exit(1) }
    }
    @MainActor static func run() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-LocalCompletion-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        print("LOCAL_COMPLETION_FIXTURE \(root.path)")
        let source = root.appendingPathComponent("Quelle Grüße.txt"), target = root.appendingPathComponent("Target.txt")
        let original = Data("immutable worker publication\n".utf8), changed = Data("external later edit\n".utf8)
        try original.write(to: source)
        var jobs: [DurableTransferQueue.Job] = [], errorKey: String?
        var queue: DurableTransferQueue? = .init(directory: root.appendingPathComponent("queue"))
        queue!.changed = { jobs = $0; errorKey = $2 }
        queue!.enqueue(source: source, destination: target)
        try await wait { jobs.first?.state == .completed }
        try check(errorKey == nil, "queue store error")
        let job = jobs[0], id = job.id
        let data = try JSONEncoder().encode(job)
        let saved = try JSONDecoder().decode(DurableTransferQueue.Job.self, from: data)
        guard let record = try DurableTransferQueue.completion(saved) else { throw Failure(text: "missing immutable completion") }
        try record.verifyUnchangedDestination()
        try check(!saved.canForget && saved.historyCommitted != true, "completed card forgotten before History")
        queue!.forgetCompleted(); queue!.refresh()
        try await wait { jobs.count == 1 && jobs[0].state == .completed }
        try check(try Data(contentsOf: target) == original, "cleanup changed output")
        try changed.write(to: target)
        guard let unchangedReceipt = try DurableTransferQueue.completion(jobs[0]) else { throw Failure(text: "lost receipt") }
        try rejects { try unchangedReceipt.verifyUnchangedDestination() }
        let historyPath = root.appendingPathComponent("history")
        var history: CommanderHistoryStore? = try .init(directory: historyPath)
        _ = try history!.acceptLocal(id: id, operation: .copy(files: [unchangedReceipt]))
        queue!.acknowledgeHistory(id)
        try await wait { jobs.first?.canForget == true }
        queue!.forgetCompleted(); try await wait { jobs.isEmpty }
        history = nil; queue = nil
        let reopened = try CommanderHistoryStore(directory: historyPath)
        let state = try reopened.snapshot()
        try check(state.transferIDs == [id] && state.history.count == 1, "History/ID lost after card removal/reopen")
        guard case .copy(let records) = state.history[0] else { throw Failure(text: "wrong receipt kind") }
        try rejects { try records[0].undo(move: false) }
        try check(try Data(contentsOf: target) == changed && Data(contentsOf: source) == original, "receipt adopted or removed external edit")
        print("PASS immutable worker receipt persists across card removal/History reopen; delayed History never adopts external edit; Undo refuses and preserves bytes")

        let linkSource = root.appendingNativePath("Link source", isDirectory: true)
        let linkDestination = root.appendingNativePath("Link copy", isDirectory: true)
        let composedTarget = "../Caf\u{00E9}.txt"
        let decomposedTarget = "../Cafe\u{0301}.txt"
        try fm.createDirectory(at: linkSource, withIntermediateDirectories: false)
        let originalLink = linkSource.appendingNativePath("Link")
        let differentlySpelledLink = root.appendingNativePath("Unrelated link")
        try check(symlink(composedTarget, originalLink.path) == 0 &&
                  symlink(decomposedTarget, differentlySpelledLink.path) == 0, "create test links")
        let rawLink = try NativeSymbolicLink(at: originalLink)
        try check(rawLink.target == Data(composedTarget.utf8), "raw link target changed")
        try check(try SafeFileOperations.snapshot(originalLink, rootName: "link", contentOnly: true) !=
                  SafeFileOperations.snapshot(differentlySpelledLink, rootName: "link", contentOnly: true),
                  "distinct target bytes must make different link fingerprints")
        try rejects { _ = try rawLink.create(at: differentlySpelledLink) }
        try check(try NativeSymbolicLink(at: differentlySpelledLink).target == Data(decomposedTarget.utf8),
                  "exclusive creation changed another dangling link")

        let linkQueue = DurableTransferQueue(directory: root.appendingNativePath("link-queue"))
        var linkJobs: [DurableTransferQueue.Job] = []
        linkQueue.changed = { jobs, _, _ in linkJobs = jobs }
        linkQueue.enqueue(source: linkSource, destination: linkDestination)
        try await wait { linkJobs.last?.state == .completed || linkJobs.last?.state == .failed }
        guard let linkJob = linkJobs.last, let linkReceipt = try DurableTransferQueue.completion(linkJob) else {
            throw Failure(text: "link tree copy missing receipt")
        }
        let copiedLink = linkDestination.appendingNativePath("Link")
        try check(try NativeSymbolicLink(at: copiedLink).target == rawLink.target, "tree copy changed opaque link target")
        try linkReceipt.undo(move: false)
        try check(!fm.fileExists(atPath: linkDestination.path) &&
                  NativeSymbolicLink(at: originalLink).target == rawLink.target &&
                  NativeSymbolicLink(at: differentlySpelledLink).target == Data(decomposedTarget.utf8),
                  "undo must retain unrelated link and original target bytes")
        print("PASS byte-exact dangling links in tree copy and Undo, distinct Unicode fingerprints and exclusive collision handling")

        let resumedLinkDestination = root.appendingNativePath("Resumed link tree", isDirectory: true)
        let resumeStage = try DurableTreeTransfer.create(source: linkSource, destination: resumedLinkDestination,
                                                        move: false, replace: false)
        func pauseAfterLinkCheckpoint(_ stage: URL) throws {
            let savedLink = stage.appendingNativePath("entries/1.json")
            do {
                let result = try DurableTreeTransfer.resume(stage, control: {
                    fm.fileExists(atPath: savedLink.path) ? .pause : .proceed
                })
                try check(result.state == .paused, "engine must pause after checkpoint")
            } catch DurableFileCopy.Failure.interrupted {
                // The queue converts this pause signal to a paused job.
            }
            try check(fm.fileExists(atPath: savedLink.path), "link checkpoint was not saved")
        }
        try pauseAfterLinkCheckpoint(resumeStage)
        try check(!fm.fileExists(atPath: resumedLinkDestination.path), "paused link must stay in its private tree")
        let resumedLinks = try DurableTreeTransfer.resume(resumeStage)
        try check(resumedLinks.state == .completed &&
                  NativeSymbolicLink(at: resumedLinkDestination.appendingNativePath("Link")).target == rawLink.target,
                  "resume must publish the original link bytes")

        let refusedDestination = root.appendingNativePath("Refused link tree", isDirectory: true)
        let refusedStage = try DurableTreeTransfer.create(source: linkSource, destination: refusedDestination,
                                                         move: false, replace: false)
        try pauseAfterLinkCheckpoint(refusedStage)
        let partialLink = refusedStage.appendingNativePath("payload/Link")
        try check(unlink(partialLink.path) == 0 && symlink(decomposedTarget, partialLink.path) == 0,
                  "replace private staged link with different equivalent Unicode bytes")
        try rejects { _ = try DurableTreeTransfer.resume(refusedStage) }
        try check(!fm.fileExists(atPath: refusedDestination.path) &&
                  NativeSymbolicLink(at: partialLink).target == Data(decomposedTarget.utf8),
                  "resume must refuse a substituted link without publishing or erasing it")
        print("PASS checkpointed link tree resumes exact bytes and refuses a replaced link with equivalent Unicode")

        let exclusiveLinkTarget = root.appendingNativePath("Exclusive link output", isDirectory: true)
        let exclusiveLinkStage = try NASExclusiveCopy.create(source: linkSource, target: exclusiveLinkTarget, journalParent: root)
        let exclusiveLink = exclusiveLinkTarget.appendingNativePath("Link")
        func interruptAfterLinkPublication(_ stage: URL, published: URL) throws {
            let signal = Failure(text: "link publication interruption")
            do {
                _ = try NASExclusiveCopy.resume(stage, fault: { checkpoint in
                    if checkpoint == .taggedUncheckpointedFile, (try? NativeSymbolicLink(at: published)) != nil {
                        throw signal
                    }
                })
                throw Failure(text: "link publication was not interrupted")
            } catch let failure as Failure where failure.text == signal.text {}
        }
        try interruptAfterLinkPublication(exclusiveLinkStage, published: exclusiveLink)
        let interruptedLink = try NativeSymbolicLink(at: exclusiveLink)
        try check(try NASExclusiveCopy.resume(exclusiveLinkStage) == .completed,
                  "exclusive link publication must resume")
        let publishedLink = try NativeSymbolicLink(at: exclusiveLink)
        try check(publishedLink.inode == interruptedLink.inode && publishedLink.target == rawLink.target,
                  "resume must retain the exact published link")
        let exclusiveLinkReceipt = try NASExclusiveCopy.verifiedUndo(exclusiveLinkStage)
        try exclusiveLinkReceipt.undo(move: false)
        try check(!fm.fileExists(atPath: exclusiveLinkTarget.path), "exclusive Undo retained published tree")

        let cancelledLinkTarget = root.appendingNativePath("Cancelled exclusive link output", isDirectory: true)
        let cancelledLinkStage = try NASExclusiveCopy.create(source: linkSource, target: cancelledLinkTarget, journalParent: root)
        try interruptAfterLinkPublication(cancelledLinkStage, published: cancelledLinkTarget.appendingNativePath("Link"))
        try check(try NASExclusiveCopy.resume(cancelledLinkStage, control: { .cancel }, discardCancelledPayload: true) == .cancelled,
                  "exclusive link removal must complete")
        try check(!fm.fileExists(atPath: cancelledLinkTarget.path) &&
                  NativeSymbolicLink(at: originalLink).target == rawLink.target &&
                  fm.contentsOfDirectory(atPath: cancelledLinkStage.path).allSatisfy { !$0.hasPrefix("symbolic-link-") },
                  "cancel left a link payload or changed the source")
        print("PASS exclusive link publication resumes after interruption, supports Undo and discards both owned names on cancel")

        let preparedSource = root.appendingPathComponent("prepared-source")
        try fm.createDirectory(at: preparedSource, withIntermediateDirectories: false)
        let preparedLeaf = preparedSource.appendingPathComponent("file.txt")
        try original.write(to: preparedLeaf)
        enum Stop: Error { case interruption }
        for checkpoint in [NASExclusiveCopy.Checkpoint.createdUnclaimedPrivateFile, .publishedPreparedFile] {
            let destination = root.appendingPathComponent("prepared-test-" + UUID().uuidString)
            let leaf = destination.appendingPathComponent("file.txt")
            let stage = try NASExclusiveCopy.create(source: preparedSource, target: destination, journalParent: root)
            let before = checkpoint == .createdUnclaimedPrivateFile
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = [before ? "--kill-before-claim" : "--kill-after-publication", stage.path]
            try child.run()
            child.waitUntilExit()
            try check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL,
                      "Prepared file checkpoint did not reach the expected SIGKILL")
            let prepared = stage.appendingPathComponent("prepared-file-1-0")
            var prior = stat(), privateInfo = stat()
            try check(lstat(prepared.path, &privateInfo) == 0, "Private prepared file did not survive the interruption")
            if before {
                try check(!fm.fileExists(atPath: leaf.path), "Unclaimed file was published")
                // An unproven name must never be used or overwritten on resume.
                try changed.write(to: prepared)
            } else {
                try check(lstat(leaf.path, &prior) == 0 && prior.st_ino == privateInfo.st_ino && prior.st_nlink == 2,
                          "Published name did not refer to the durable claim")
            }
            try check(try NASExclusiveCopy.resume(stage) == .completed, "Prepared file did not resume")
            var after = stat()
            try check(try lstat(leaf.path, &after) == 0 && after.st_nlink == 1 && Data(contentsOf: leaf) == original,
                      "Resumed prepared file has unexpected identity or bytes")
            if before {
                try check(try Data(contentsOf: prepared) == changed, "Unproven private file was modified")
            } else {
                try check(after.st_ino == prior.st_ino && !fm.fileExists(atPath: prepared.path),
                          "Resume replaced the published inode or leaked its private alias")
            }
            try NASExclusiveCopy.verifiedUndo(stage).undo(move: false)
            try check(try !fm.fileExists(atPath: destination.path) && Data(contentsOf: preparedLeaf) == original,
                      "Undo removed the source or kept the target")
        }
        print("PASS prepared file resume before claim and after publication preserves bytes, inode and Undo")

        let preparedCancel = root.appendingPathComponent("prepared-cancel")
        let cancelPreparedStage = try NASExclusiveCopy.create(source: preparedSource, target: preparedCancel, journalParent: root)
        do {
            _ = try NASExclusiveCopy.resume(cancelPreparedStage, fault: {
                if $0 == .publishedPreparedFile { throw Stop.interruption }
            })
            throw Failure(text: "Expected interruption before prepared cancellation")
        } catch Stop.interruption {}
        try check(try NASExclusiveCopy.resume(cancelPreparedStage, control: { .cancel }, discardCancelledPayload: true) == .cancelled &&
                  NASExclusiveCopy.summary(cancelPreparedStage).cancelledPayloadDiscarded &&
                  !fm.fileExists(atPath: preparedCancel.path) &&
                  !fm.fileExists(atPath: cancelPreparedStage.appendingPathComponent("prepared-file-1-0").path),
                  "Cancellation left prepared output behind")

        let preparedCollision = root.appendingPathComponent("prepared-collision")
        let occupied = preparedCollision.appendingPathComponent("file.txt")
        let collisionStage = try NASExclusiveCopy.create(source: preparedSource, target: preparedCollision, journalParent: root)
        do {
            _ = try NASExclusiveCopy.resume(collisionStage, fault: {
                if $0 == .beforePreparedPublication {
                    try changed.write(to: occupied, options: .withoutOverwriting)
                }
            })
            throw Failure(text: "Expected a no-replace collision")
        } catch NASExclusiveCopy.Failure.conflict {}
        try check(try NASExclusiveCopy.resume(collisionStage, control: { .cancel }, discardCancelledPayload: true) == .cancelled &&
                  !NASExclusiveCopy.summary(collisionStage).cancelledPayloadDiscarded &&
                  !fm.fileExists(atPath: collisionStage.appendingPathComponent("prepared-file-1-0").path),
                  "Cancellation did not preserve the winning directory or retire the private alias")
        try check(try Data(contentsOf: occupied) == changed && Data(contentsOf: preparedLeaf) == original,
                  "Concurrent target or source was overwritten")
        print("PASS prepared file cancellation removes both aliases and a concurrent target wins without replacement")

        let racedTarget = root.appendingPathComponent("Raced.txt")
        let race = DurableTransferQueue(directory: root.appendingPathComponent("race-queue"), completionCheckpoint: { _ in
            try changed.write(to: racedTarget)
        })
        var raced: [DurableTransferQueue.Job] = []
        race.changed = { snapshot, _, _ in raced = snapshot }
        race.enqueue(source: source, destination: racedTarget)
        try await wait { raced.first?.state == .failed }
        try check(raced[0].completionRecord == nil && raced[0].historyCommitted != true, "capture race invented completion proof")
        try check(try Data(contentsOf: racedTarget) == changed && Data(contentsOf: source) == original, "failed capture removed source/edited output")
        print("PASS actual post-publication/pre-capture edit rejects receipt; edited target and source retained; no completed History claim")

        let restartTarget = root.appendingPathComponent("Restart.txt"), restartStore = root.appendingPathComponent("restart-queue")
        var restart: DurableTransferQueue? = .init(directory: restartStore)
        var restarted: [DurableTransferQueue.Job] = []
        restart!.changed = { snapshot, _, _ in restarted = snapshot }
        restart!.enqueue(source: source, destination: restartTarget)
        try await wait { restarted.first?.state == .completed }
        let restartID = restarted[0].id
        restart = nil
        let index = restartStore.appendingPathComponent("copy-jobs-v1.json")
        var envelope = try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as! [String: Any]
        var entries = envelope["jobs"] as! [[String: Any]]
        entries[0]["state"] = "running"; entries[0].removeValue(forKey: "completionRecord"); entries[0].removeValue(forKey: "historyCommitted")
        envelope["jobs"] = entries; try JSONSerialization.data(withJSONObject: envelope).write(to: index)
        let recovery = DurableTransferQueue(directory: restartStore)
        restarted = []; recovery.changed = { snapshot, _, _ in restarted = snapshot }; recovery.refresh()
        try await wait { restarted.first?.state == .paused }
        recovery.control(restartID, .proceed)
        try await wait { restarted.first?.state == .completed }
        try check(try DurableTransferQueue.completion(restarted[0]) != nil && Data(contentsOf: restartTarget) == original, "engine proof not recoverable after queue publication gap")
        print("PASS engine proof survives simulated queue-index publication gap; reopen remains paused and explicit resume recovers exact completion receipt")
        let treeSource = root.appendingPathComponent("Tree source"), treeTarget = root.appendingPathComponent("Tree target")
        try fm.createDirectory(at: treeSource, withIntermediateDirectories: false)
        try fm.createDirectory(at: treeTarget, withIntermediateDirectories: false)
        try original.write(to: treeSource.appendingPathComponent("new.txt"))
        try changed.write(to: treeTarget.appendingPathComponent("old.txt"))
        let tree = DurableTransferQueue(directory: root.appendingPathComponent("tree-queue"))
        var treeJobs: [DurableTransferQueue.Job] = []
        tree.changed = { value, _, _ in treeJobs = value }
        tree.enqueue(source: treeSource, destination: treeTarget, move: true, replace: true)
        try await wait { treeJobs.first?.state == .completed }
        guard let moved = try DurableTransferQueue.completion(treeJobs[0]) else { throw Failure(text: "tree move missing receipt") }
        try check(moved.replacedBackup != nil && moved.quarantinedSource != nil && !treeJobs[0].canForget, "tree move receipt lost previous/source versions")
        let treeHistory = try CommanderHistoryStore(directory: root.appendingPathComponent("tree-history"))
        _ = try treeHistory.acceptLocal(id: treeJobs[0].id, operation: .move(files: [moved]))
        tree.acknowledgeHistory(treeJobs[0].id)
        try await wait { treeJobs[0].canForget }
        tree.forgetCompleted(); try await wait { treeJobs.isEmpty }
        try moved.undo(move: true)
        try check(try Data(contentsOf: treeSource.appendingPathComponent("new.txt")) == original, "move Undo did not restore original source")
        try check(try Data(contentsOf: treeTarget.appendingPathComponent("old.txt")) == changed && !fm.fileExists(atPath: treeTarget.appendingPathComponent("new.txt").path), "move replacement Undo did not restore previous destination")
        print("PASS tree Move+Replace immutable receipt binds target, original quarantine and previous destination; durable History/card removal and full Undo restore both sides")

        let raceTree = root.appendingPathComponent("Tree race target")
        let raceTreeQueue = DurableTransferQueue(directory: root.appendingPathComponent("tree-race-queue"), completionCheckpoint: { _ in
            try changed.write(to: raceTree.appendingPathComponent("new.txt"))
        })
        var treeRaceJobs: [DurableTransferQueue.Job] = []
        raceTreeQueue.changed = { value, _, _ in treeRaceJobs = value }
        raceTreeQueue.enqueue(source: treeSource, destination: raceTree)
        try await wait { treeRaceJobs.first?.state == .failed }
        try check(treeRaceJobs[0].completionRecord == nil && Data(contentsOf: raceTree.appendingPathComponent("new.txt")) == changed,
                  "changed published tree adopted as completed")
        try check(try Data(contentsOf: treeSource.appendingPathComponent("new.txt")) == original, "tree receipt failure changed source")
        print("PASS actual post-publication tree edit refuses immutable completion; changed destination and source retained")
        // Seed only the engine selector through a generated queue index so the
        // exact NAS engine can be checked on APFS without pretending it is SMB.
        for moving in [false, true] {
            let base = root.appendingPathComponent(moving ? "nas-move" : "nas-copy")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let src = base.appendingPathComponent("Source"), dst = base.appendingPathComponent("Destination")
            try fm.createDirectory(at: src, withIntermediateDirectories: false)
            try fm.createDirectory(at: dst, withIntermediateDirectories: false)
            try original.write(to: src.appendingPathComponent("new.txt"))
            try changed.write(to: dst.appendingPathComponent("old.txt"))
            let stage = try NASExclusiveCopy.create(source: src, target: dst, journalParent: base, replace: true, move: moving)
            let dir = base.appendingPathComponent("queue"); try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            var job = DurableTransferQueue.Job(source: src.path, destination: dst.path, move: moving, replace: true)
            job.staging = stage.path; job.engine = "nas-exclusive"; job.state = .paused
            let bytes = try JSONEncoder().encode(job)
            let entry = try JSONSerialization.jsonObject(with: bytes)
            try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 2, "jobs": [entry]]).write(to: dir.appendingPathComponent("copy-jobs-v1.json"))
            let q = DurableTransferQueue(directory: dir); var values: [DurableTransferQueue.Job] = []
            q.changed = { snapshot, _, _ in values = snapshot }; q.refresh()
            try await wait { values.first?.state == .paused }
            q.control(job.id, .proceed); try await wait { values.first?.state == .completed || values.first?.state == .failed }
            try check(values[0].state == .completed, "NAS receipt failed: \(values[0].errorMessage ?? "unknown")")
            guard let record = try DurableTransferQueue.completion(values[0]) else { throw Failure(text: "NAS receipt missing") }
            try check(!values[0].canForget && record.replacedBackup != nil && (record.quarantinedSource != nil) == moving, "NAS receipt lost recovery/History ownership")
            let h = try CommanderHistoryStore(directory: base.appendingPathComponent("history"))
            _ = try h.acceptLocal(id: job.id, operation: moving ? .move(files: [record]) : .copy(files: [record]))
            q.acknowledgeHistory(job.id); try await wait { values[0].canForget }
            q.forgetCompleted(); try await wait { values.isEmpty }
            let saved = try JSONDecoder().decode(FileUndoRecord.self, from: JSONEncoder().encode(record))
            try saved.undo(move: moving)
            try check(try Data(contentsOf: src.appendingPathComponent("new.txt")) == original && Data(contentsOf: dst.appendingPathComponent("old.txt")) == changed,
                      "NAS receipt Undo did not restore both original versions")
            print("PASS exclusive engine \(moving ? "Move+Replace" : "Copy+Replace") immutable receipt, persisted History and Undo on local fixture; not live SMB")
        }
        let plain = root.appendingPathComponent("nas-plain-copy")
        try fm.createDirectory(at: plain, withIntermediateDirectories: false)
        let plainSource = plain.appendingPathComponent("source.txt")
        let plainTarget = plain.appendingPathComponent("target.txt")
        try original.write(to: plainSource)
        let plainStage = try NASExclusiveCopy.create(source: plainSource, target: plainTarget, journalParent: plain)
        try check(try NASExclusiveCopy.resume(plainStage) == .completed, "Plain NAS copy did not publish")
        let plainReceipt = try NASExclusiveCopy.verifiedUndo(plainStage)
        let receiptData = try JSONEncoder().encode(plainReceipt)
        let fields = try JSONSerialization.jsonObject(with: receiptData) as? [String: Any]
        try check(fields?["snapshot"] == nil && fields?["exclusivePublication"] != nil,
                  "Plain NAS copy stored a redundant destination snapshot")
        let savedPlainReceipt = try JSONDecoder().decode(FileUndoRecord.self, from: receiptData)
        try savedPlainReceipt.verifyUnchangedDestination()
        var altered = original
        altered[altered.startIndex] ^= 1
        // Reproduce a byte discrepancy on an unchanged inode with the
        // original length and exact modification timestamp.
        var beforeEdit = stat()
        try check(lstat(plainTarget.path, &beforeEdit) == 0, "Plain NAS target stat failed")
        let handle = try FileHandle(forWritingTo: plainTarget)
        do {
            defer { try? handle.close() }
            try handle.write(contentsOf: altered)
            var dates = [beforeEdit.st_atimespec, beforeEdit.st_mtimespec]
            try check(futimens(handle.fileDescriptor, &dates) == 0, "Could not restore original fixture timestamps")
            try handle.synchronize()
        }
        var afterEdit = stat()
        try check(lstat(plainTarget.path, &afterEdit) == 0 &&
                  beforeEdit.st_ino == afterEdit.st_ino && beforeEdit.st_size == afterEdit.st_size &&
                  beforeEdit.st_mtimespec.tv_sec == afterEdit.st_mtimespec.tv_sec &&
                  beforeEdit.st_mtimespec.tv_nsec == afterEdit.st_mtimespec.tv_nsec,
                  "NAS corruption fixture changed identity, length or mtime")
        for operation in [
            { _ = try NASExclusiveCopy.verifiedUndo(plainStage) },
            { try savedPlainReceipt.undo(move: false) }
        ] {
            do {
                try operation()
                throw Failure(text: "Expected an integrity refusal for a single altered bit")
            } catch NASExclusiveCopy.Failure.changedTarget {}
        }
        try check(try Data(contentsOf: plainTarget) == altered && Data(contentsOf: plainSource) == original,
                  "Plain NAS receipt refusal did not preserve both files")
        print("PASS plain NAS receipt uses journal proof and refuses one-bit content changes with unchanged size, inode and mtime before receipt and Undo")
        for location in ["target", "previous"] {
            let base = root.appendingPathComponent("nas-metadata-" + location)
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let src = base.appendingPathComponent("source.txt"), dst = base.appendingPathComponent("target.txt")
            try original.write(to: src); try changed.write(to: dst)
            let stage = try NASExclusiveCopy.create(source: src, target: dst, journalParent: base, replace: true)
            try check(try NASExclusiveCopy.resume(stage) == .completed, "metadata fixture publication failed")
            let victim = location == "target" ? dst : stage.appendingPathComponent("previous")
            let mode = try fm.attributesOfItem(atPath: victim.path)[.posixPermissions] as! NSNumber
            try fm.setAttributes([.posixPermissions: mode.intValue ^ 0o100], ofItemAtPath: victim.path)
            try rejects { _ = try NASExclusiveCopy.verifiedUndo(stage) }
            try check(try Data(contentsOf: src) == original && Data(contentsOf: dst) == original && Data(contentsOf: stage.appendingPathComponent("previous")) == changed,
                      "metadata refusal changed original/target/backup bytes")
            print("PASS exclusive publication refuses metadata-only edit of \(location) before receipt capture; all versions retained")
        }
        let deleteSource = root.appendingPathComponent("Delete proof.txt")
        try original.write(to: deleteSource)
        let deletion = DurableTransferQueue(directory: root.appendingPathComponent("delete-queue"))
        var deletionJobs: [DurableTransferQueue.Job] = []
        deletion.changed = { snapshot, _, _ in deletionJobs = snapshot }
        var admittedDelete: UUID?, admissionCount = 0
        deletion.enqueueDeletion(source: deleteSource, toTrash: false) { id in admittedDelete = id; admissionCount += 1 }
        try await wait { deletionJobs.first?.state == .completed || deletionJobs.first?.state == .failed }
        try check(deletionJobs[0].state == .completed, "deletion did not complete")
        try await wait { admissionCount == 1 }
        try check(admittedDelete == deletionJobs[0].id, "deletion admission callback did not identify exact job")
        guard let deleted = try DurableTransferQueue.completion(deletionJobs[0]) else { throw Failure(text: "deletion receipt missing") }
        try check(!deletionJobs[0].canForget && !fm.fileExists(atPath: deleteSource.path), "deletion History guard missing")
        let dh = try CommanderHistoryStore(directory: root.appendingPathComponent("delete-history"))
        _ = try dh.acceptLocal(id: deletionJobs[0].id, operation: .delete(files: [deleted]))
        deletion.acknowledgeHistory(deletionJobs[0].id); try await wait { deletionJobs[0].canForget }
        deletion.forgetCompleted(); try await wait { deletionJobs.isEmpty }
        try deleted.undo(move: true)
        try check(try Data(contentsOf: deleteSource) == original, "deletion Undo did not restore exact source")
        print("PASS deletion content proof, immutable receipt, History acknowledgement/card removal and Undo restore exact file without using system Trash")

        let deleteRaceSource = root.appendingPathComponent("Delete race.txt")
        try original.write(to: deleteRaceSource)
        var changedRecovery: URL?
        let deleteRace = DurableTransferQueue(directory: root.appendingPathComponent("delete-race-queue"), completionCheckpoint: { job in
            let recovery = URL(fileURLWithPath: job.destination); changedRecovery = recovery
            try changed.write(to: recovery)
        })
        var deleteRaceJobs: [DurableTransferQueue.Job] = []
        deleteRace.changed = { snapshot, _, _ in deleteRaceJobs = snapshot }
        deleteRace.enqueueDeletion(source: deleteRaceSource, toTrash: false)
        try await wait { deleteRaceJobs.first?.state == .failed }
        try check(deleteRaceJobs[0].completionRecord == nil, "changed deletion recovery adopted as completion")
        guard let recovery = changedRecovery else { throw Failure(text: "deletion race did not reach publication") }
        try check(try Data(contentsOf: recovery) == changed, "deletion race erased changed recovery")
        print("PASS actual deletion recovery mutation before receipt capture refuses completion and preserves changed recovery")
        let legacyDirectory = root.appendingPathComponent("legacy-queue")
        try fm.createDirectory(at: legacyDirectory, withIntermediateDirectories: false)
        var legacy = DurableTransferQueue.Job(source: source.path, destination: target.path)
        legacy.state = .completed; legacy.engine = "file"
        let legacyEntry = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy))
        try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 2, "jobs": [legacyEntry]]).write(to: legacyDirectory.appendingPathComponent("copy-jobs-v1.json"))
        let legacyQueue = DurableTransferQueue(directory: legacyDirectory)
        var legacyJobs: [DurableTransferQueue.Job] = []
        legacyQueue.changed = { value, _, _ in legacyJobs = value }; legacyQueue.refresh()
        try await wait { legacyJobs.count == 1 }
        try check(!legacyJobs[0].canForget, "legacy completion removable before audit History")
        let audit = try DurableTransferQueue.historyOperation(legacyJobs[0])
        guard case .cloud(let legacyRecord) = audit else { throw Failure(text: "legacy completion fabricated file Undo") }
        try check(legacyRecord.undo == nil && legacyRecord.createdAt == legacy.created, "legacy audit nondeterministic or destructive")
        let legacyHistory = try CommanderHistoryStore(directory: root.appendingPathComponent("legacy-history"))
        _ = try legacyHistory.acceptLocal(id: legacy.id, operation: audit)
        _ = try legacyHistory.acceptLocal(id: legacy.id, operation: DurableTransferQueue.historyOperation(legacyJobs[0]))
        try check(try legacyHistory.snapshot().history.count == 1 && Data(contentsOf: target) == changed, "legacy retry duplicated History or touched current occupant")
        legacyQueue.acknowledgeHistory(legacy.id); try await wait { legacyJobs[0].canForget }
        legacyQueue.forgetCompleted(); try await wait { legacyJobs.isEmpty }
        print("PASS legacy completion creates stable non-destructive audit only; no fresh occupant adopted, durable dedup and History-before-card-removal apply")
        var batchResults: [Bool] = []
        let batch = CommanderDeletionBatch(count: 2) { batchResults.append($0) }
        var firstDelete = DurableTransferQueue.Job(source: "/synthetic/first", destination: "/synthetic/recovery-first")
        firstDelete.deleteToTrash = false; firstDelete.state = .completed
        var secondDelete = DurableTransferQueue.Job(source: "/synthetic/second", destination: "/synthetic/recovery-second")
        secondDelete.deleteToTrash = false; secondDelete.state = .running
        batch.admitted(firstDelete.id); batch.observe([firstDelete])
        try check(batchResults.isEmpty, "batch completed after admission or filesystem mutation alone")
        firstDelete.historyCommitted = true; batch.observe([firstDelete])
        try check(batchResults.isEmpty, "batch completed before all admissions")
        batch.admitted(secondDelete.id); batch.observe([firstDelete, secondDelete])
        try check(batchResults.isEmpty, "running second deletion treated as success")
        secondDelete.state = .completed; secondDelete.historyCommitted = true
        batch.observe([firstDelete, secondDelete]); batch.observe([firstDelete, secondDelete]); batch.admitted(nil)
        try check(batchResults == [true], "batch did not complete exactly once after both durable acknowledgements")
        print("PASS deletion UI completion waits for all admissions, real terminal jobs and durable History acknowledgements; exactly one success callback")
        for state: DurableTransferQueue.State in [.paused, .cancelled, .failed] {
            var results: [Bool] = []
            let failed = CommanderDeletionBatch(count: 1) { results.append($0) }
            var job = firstDelete; job.state = state; job.historyCommitted = nil
            failed.admitted(job.id); failed.observe([job]); failed.observe([firstDelete])
            try check(results == [false], "paused/cancelled/failed UI deletion was successful or completed twice")
        }
        var refusedResults: [Bool] = []
        let refused = CommanderDeletionBatch(count: 1) { refusedResults.append($0) }; refused.admitted(nil)
        try check(refusedResults == [false], "rejected admission left UI pending")
        print("PASS paused/cancelled/failed deletion and rejected admission each return exactly one failure, never a late success")
        print("PASS LOCAL_COMPLETION_TOTAL 20; own fixtures only; no provider/account/device used")
    }
}
