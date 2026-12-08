import Foundation
import Darwin

@main enum Test {
    enum Interrupted: Error { case retainedPrevious, retainedSource }

    @MainActor static func main() throws {
        let arguments = CommandLine.arguments
        precondition(arguments.count == 3)
        let root = URL(fileURLWithPath: arguments[2], isDirectory: true)
        precondition(root.deletingLastPathComponent().path == "/private/tmp" && root.lastPathComponent.hasPrefix("OpenCommander-NFS-Publication-"))
        let mount = root.appendingPathComponent("Mount")
        let mode = arguments[1]
        precondition(NASExclusiveCopy.isLoopbackNFS(mount) == !mode.hasPrefix("offline-"))
        let fm = FileManager.default
        let outbound = mode.contains("outbound")
        let singleFile = mode.contains("single-file")
        let localSource = root.appendingPathComponent("Source")
        let source = outbound ? mount.appendingPathComponent(singleFile ? "ORIGINAL" : "Outbound") : localSource
        let target = (outbound ? root : mount).appendingPathComponent("Output")
        let partial = singleFile ? target : target.appendingPathComponent("Z.bin")
        let partialSize = 2 * 1024 * 1024
        let expectedPartial = Int64(1024 * 1024 + (singleFile ? 0 : 18))
        let queueRoot = root.appendingPathComponent("Queue")
        func checkExternalUndoBlocked(_ undo: FileUndoRecord, move: Bool) throws {
            do {
                try undo.undo(move: move)
                fatalError("Undo accepted an external mount without an authoritative server version")
            } catch let failure as NSError where failure.domain == "OpenCommander.FileSafety" && failure.code == 3 {
                precondition(!undo.completed && HistoryFailure(failure).message == L10n.get("undo_external_sync_unverified"))
            }
        }
        func wait(_ until: () -> Bool) {
            let deadline = Date().addingTimeInterval(30)
            while !until() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
            precondition(until(), "Queue state not reached")
        }
        if mode == "portable-millisecond-dates" {
            try Data("Owned NFS timestamp fixture\n".utf8).write(to: target, options: .withoutOverwriting)
            let seconds = 1_600_000_012
            let fraction = 321_456_789
            func writeMarker(observedWholeSecond: Bool = false) throws {
                var fields: [String: Any] = ["modified": seconds, "modifiedNanos": fraction,
                                             "created": seconds - 1, "createdNanos": 987_654_321]
                if observedWholeSecond { fields["wholeSecondModification"] = true }
                let marker = try JSONSerialization.data(withJSONObject: fields)
                precondition(marker.withUnsafeBytes {
                    setxattr(target.path, "com.opencommander.precise-times-v1", $0.baseAddress, $0.count, 0, 0)
                } == 0)
            }
            func fingerprint(at nanoseconds: Int, second: Int? = nil) throws -> Data {
                let modification = second ?? seconds
                var times = [timespec(tv_sec: seconds, tv_nsec: 0), timespec(tv_sec: modification, tv_nsec: nanoseconds)]
                precondition(utimensat(AT_FDCWD, target.path, &times, 0) == 0)
                var observed = stat()
                precondition(lstat(target.path, &observed) == 0 && observed.st_birthtimespec.tv_sec == 0 &&
                             observed.st_mtimespec.tv_sec == modification && observed.st_mtimespec.tv_nsec == nanoseconds)
                return try NASExclusiveCopy.rootFingerprint(target)
            }
            try writeMarker()
            let exact = try fingerprint(at: fraction)
            let rounded = try fingerprint(at: 321_000_000)
            let changed = try fingerprint(at: 322_000_000)
            precondition(exact == rounded && exact != changed)
            print("PASS NFS accepts the recorded timestamp at millisecond precision and rejects a changed millisecond")
            let unconfirmed = try fingerprint(at: 0)
            try writeMarker(observedWholeSecond: true)
            let confirmed = try fingerprint(at: 0)
            let changedSecond = try fingerprint(at: 0, second: seconds + 1)
            let changedFraction = try fingerprint(at: 322_000_000)
            precondition(unconfirmed != exact && confirmed == exact && changedSecond != exact && changedFraction != exact)
            print("PASS NFS requires recorded whole-second rounding and still detects changed timestamps")
            return
        }
        if mode == "retained-file-cancel" {
            let source = localSource.appendingPathComponent("A.txt")
            let previous = Data("Original NFS replacement fixture\n".utf8)
            let initialProof = try NASExclusiveCopy.rootFingerprint(target)
            let original = try Data(contentsOf: target)
            precondition(original == previous)
            try fm.createDirectory(at: queueRoot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: queueRoot,
                                                     replace: true, privateLoopbackNFSJournal: true)
            do {
                _ = try NASExclusiveCopy.resume(stage, fault: { if $0 == .retainedPrevious { throw Interrupted.retainedPrevious } })
                fatalError("Missing interruption after retaining the original")
            } catch Interrupted.retainedPrevious {}
            let interrupted = try NASExclusiveCopy.inspect(stage)
            precondition(interrupted.state == .backingUp && interrupted.previousMetadataProof == initialProof &&
                         interrupted.backupReady != true && !fm.fileExists(atPath: target.path))
            let outcome = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
            let settled = try NASExclusiveCopy.inspect(stage)
            let restored = try Data(contentsOf: target)
            let backup = try Data(contentsOf: NASExclusiveCopy.replacementBackup(settled, stage: stage))
            precondition(outcome == .cancelled && settled.cancelCleanupDone == true && restored == previous && backup == previous)
            print("PASS cancelling a privately journalled NFS replacement after retention restores the exact previous file")
            return
        }
        var jobs: [DurableTransferQueue.Job] = []
        let reached = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        if ["writeback", "writeback-reopen", "offline-writeback-reopen", "writeback-detach-at-receipt"].contains(mode) {
            let detachAtReceipt = mode == "writeback-detach-at-receipt"
            let input = root.appendingPathComponent("Writeback.bin")
            let output = mount.appendingPathComponent(input.lastPathComponent)
            let backend = root.appendingPathComponent("Backend").appendingPathComponent(input.lastPathComponent)
            let queue = DurableTransferQueue(directory: queueRoot, receiptVerifiedCheckpoint: { _ in
                guard detachAtReceipt else { return }
                precondition(NASExclusiveCopy.isLoopbackNFS(mount))
                let child = Process()
                child.executableURL = URL(fileURLWithPath: "/sbin/umount")
                child.arguments = [mount.path]
                do { try child.run() } catch { fatalError("Could not detach the test mount: \(error)") }
                child.waitUntilExit()
                precondition(child.terminationStatus == 0 && !NASExclusiveCopy.isLoopbackNFS(mount))
                print("DETACHED before queue persisted the verified receipt", mount.path)
            })
            queue.changed = { jobs = $0; precondition($2 == nil) }
            if mode == "writeback" || detachAtReceipt {
                let bytes = try Data(contentsOf: localSource.appendingPathComponent("Z.bin")).prefix(32 * 1024)
                try bytes.write(to: input, options: .withoutOverwriting)
                queue.enqueue(source: input, destination: output)
            } else {
                queue.refresh()
            }
            wait { jobs.first?.state == .completed || jobs.first?.state == .failed }
            guard let job = jobs.first, job.state == .completed else { fatalError(jobs.first?.errorMessage ?? "Writeback job failed") }
            let synchronizationNotice = L10n.get("transfer_external_sync_unverified")
            let expectedNotice = job.timestampsNotPreserved == true
                ? L10n.get("transfer_timestamps_not_preserved") + "\n" + synchronizationNotice
                : synchronizationNotice
            let original = try Data(contentsOf: input)
            precondition(job.externalSynchronizationUnverified == true && job.completionNotice == expectedNotice,
                         "Completed writeback lost its unconfirmed synchronization warning")
            if detachAtReceipt {
                precondition(jobs.count == 1 && job.destination == output.path && !fm.fileExists(atPath: output.path))
                guard case .copy(let receipts) = try DurableTransferQueue.historyOperation(job), receipts.count == 1 else {
                    fatalError("The copy receipt was lost after detach")
                }
                print("PASS verified writeback receipt and warning survive a detach before queue completion")
                return
            }
            if mode == "offline-writeback-reopen" {
                let localControl = try Data(contentsOf: output)
                let remoteCopy = try Data(contentsOf: backend)
                precondition(localControl == original && remoteCopy == original)
                precondition(!SafeFileOperations.maySynchronizeExternally(output))
                precondition(jobs.count == 1 && job.destination == output.path)
                guard case .copy(let records) = try DurableTransferQueue.historyOperation(job),
                      records.count == 1, let record = records.first else {
                    fatalError("Missing persisted, verified copy receipt")
                }
                do {
                    try record.undo(move: false)
                    fatalError("Undo accepted a same-byte substitute at the disconnected mount path")
                } catch DurableFileCopy.Failure.targetVolumeChanged {
                    let remaining = try Data(contentsOf: output)
                    precondition(!record.completed && remaining == localControl)
                }
                print("PASS cold queue preserves its writeback warning and refuses Undo on a same-byte local substitute")
                return
            }
            guard let savedStage = job.staging else { fatalError("Missing persisted writeback journal") }
            let stage = URL(fileURLWithPath: savedStage)
            let journal = try NASExclusiveCopy.inspect(stage)
            let mountEntries = try fm.contentsOfDirectory(atPath: mount.path)
            precondition(stage.deletingLastPathComponent().path == queueRoot.path &&
                         journal.privateExFATJournalParent == queueRoot.path && journal.target == output.path &&
                         !mountEntries.contains { $0.contains(".OpenCommanderExclusive-") })
            let localCopy = try Data(contentsOf: output)
            precondition(localCopy == original)
            let remoteCopy = try? Data(contentsOf: backend)
            let historyRoot = root.appendingPathComponent("History", isDirectory: true)
            let history = try CommanderHistoryStore(directory: historyRoot)
            if mode == "writeback" {
                precondition(remoteCopy != original, "The backend was already current at the queue checkpoint")
                let operation = try DurableTransferQueue.historyOperation(job)
                _ = try history.acceptLocal(id: job.id, operation: operation)
                queue.acknowledgeHistory(job.id)
                wait { jobs.first?.historyCommitted == true }
                print("PASS the real NFS queue reports unconfirmed synchronization while only the cache has the full file")
            } else {
                precondition(remoteCopy == original)
                print("PASS a cold queue retains its unconfirmed-sync notice and independent backend bytes match")
                let saved = try history.snapshot()
                guard job.historyCommitted == true, saved.transferIDs == [job.id], saved.history.count == 1,
                      case .copy(let records) = saved.history[0], records.count == 1,
                      let receipt = records.first, receipt.source.path == input.path, receipt.destination.path == output.path else {
                    fatalError("The cold History store did not restore the original copy receipt")
                }
                try checkExternalUndoBlocked(receipt, move: false)
                let remaining = try [input, output, backend].map { try Data(contentsOf: $0) }
                precondition(remaining.allSatisfy { $0 == original })
                print("PASS Undo from the cold History receipt refuses the external mount and preserves all three copies")
            }
            return
        }
        let pause = mode.hasPrefix("pause")
        let replacing = mode.contains("replace")
        let moving = mode.contains("move")
        let previousProof = root.appendingPathComponent("PreviousProof")
        let sourceProof = root.appendingPathComponent("SourceProof")
        func seedPrevious() throws {
            let previous = root.appendingPathComponent("Previous")
            try fm.createDirectory(at: previous, withIntermediateDirectories: false)
            try Data("Retained prior version".utf8).write(to: previous.appendingPathComponent("Old.txt"))
            let seed = try NASExclusiveCopy.create(source: previous, target: target,
                                                  journalParent: target.deletingLastPathComponent())
            let state = try NASExclusiveCopy.resume(seed)
            precondition(state == .completed)
            try NASExclusiveCopy.rootFingerprint(target).write(to: previousProof, options: .withoutOverwriting)
        }
        func checkPreviousRestored() throws {
            let restored = try NASExclusiveCopy.rootFingerprint(target)
            let expected = try Data(contentsOf: previousProof)
            precondition(restored == expected)
        }
        func seedOutboundSource() throws {
            let input = singleFile ? localSource.appendingPathComponent("Z.bin") : localSource
            let seed = try NASExclusiveCopy.create(source: input, target: source, journalParent: mount)
            let state = try NASExclusiveCopy.resume(seed)
            precondition(state == .completed)
            try NASExclusiveCopy.rootFingerprint(source).write(to: sourceProof, options: .withoutOverwriting)
        }
        let interruptedStage = root.appendingPathComponent("InterruptedStage")
        if mode == "pause-outbound-retention" {
            try seedOutboundSource()
            let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: root, move: true)
            try Data(stage.path.utf8).write(to: interruptedStage, options: .withoutOverwriting)
            do {
                _ = try NASExclusiveCopy.resume(stage, fault: {
                    if $0 == .retainedSource { throw Interrupted.retainedSource }
                })
                fatalError("Missing NFS source retention checkpoint")
            } catch Interrupted.retainedSource {
                precondition(!fm.fileExists(atPath: source.path) && fm.fileExists(atPath: target.path))
                print("PASS outbound NFS move interrupted after retaining its source")
            }
            return
        }
        if mode == "outbound-retention-resume" || mode == "outbound-retention-tampered" ||
            mode == "outbound-remounted-retention-resume" {
            let stage = URL(fileURLWithPath: try String(contentsOf: interruptedStage, encoding: .utf8))
            if mode == "outbound-retention-tampered" {
                let journal = try NASExclusiveCopy.inspect(stage)
                let retained = mount.appendingPathComponent(".OpenCommanderMoved-" + journal.id)
                    .appendingPathComponent("original")
                let child = retained.appendingPathComponent("A.txt")
                try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: child.path)
                let altered = try NASExclusiveCopy.rootFingerprint(retained)
                let published = try NASExclusiveCopy.rootFingerprint(target)
                do {
                    _ = try NASExclusiveCopy.resume(stage)
                    fatalError("Modified retained source accepted")
                } catch NASExclusiveCopy.Failure.changedSource {
                    let after = try NASExclusiveCopy.rootFingerprint(retained)
                    let unchanged = try NASExclusiveCopy.rootFingerprint(target)
                    precondition(after == altered && unchanged == published && !fm.fileExists(atPath: source.path))
                    print("PASS changed retained NFS source is rejected while both versions stay intact")
                }
            } else {
                let state = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
                precondition(state == .completed)
                let undo = try NASExclusiveCopy.verifiedUndo(stage)
                let otherWriter = Data("New NFS source occupant".utf8)
                try otherWriter.write(to: source, options: .withoutOverwriting)
                let published = try NASExclusiveCopy.rootFingerprint(target)
                try checkExternalUndoBlocked(undo, move: true)
                let unchanged = try NASExclusiveCopy.rootFingerprint(target)
                let occupant = try Data(contentsOf: source)
                precondition(unchanged == published && occupant == otherWriter)
                print("PASS committed outbound NFS move survives interruption and late Cancel, and Undo preserves the occupied source")
            }
            return
        }
        if mode == "pause-backup" {
            try seedPrevious()
            let stage = try NASExclusiveCopy.create(source: source, target: target, journalParent: mount, replace: true)
            try Data(stage.path.utf8).write(to: interruptedStage, options: .withoutOverwriting)
            do {
                _ = try NASExclusiveCopy.resume(stage, fault: {
                    if $0 == .retainedPrevious { throw Interrupted.retainedPrevious }
                })
                fatalError("Missing NFS previous-version checkpoint")
            } catch Interrupted.retainedPrevious {
                precondition(!fm.fileExists(atPath: target.path))
                print("PASS NFS replacement interrupted after retaining the previous directory")
            }
            return
        }
        if mode == "backup-resume" || mode == "backup-tampered" {
            let stage = URL(fileURLWithPath: try String(contentsOf: interruptedStage, encoding: .utf8))
            if mode == "backup-tampered" {
                let previous = stage.appendingPathComponent("previous"), child = previous.appendingPathComponent("Old.txt")
                try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: child.path)
                let altered = try NASExclusiveCopy.rootFingerprint(previous)
                do {
                    _ = try NASExclusiveCopy.resume(stage)
                    fatalError("Modified previous directory accepted")
                } catch NASExclusiveCopy.Failure.changedTarget {
                    let after = try NASExclusiveCopy.rootFingerprint(previous)
                    precondition(after == altered && !fm.fileExists(atPath: target.path))
                    print("PASS NFS rejects changed child metadata before repairing the private backup timestamp")
                }
            } else {
                let state = try NASExclusiveCopy.resume(stage)
                precondition(state == .completed)
                let undo = try NASExclusiveCopy.verifiedUndo(stage)
                try undo.verifyRecovery()
                let published = try NASExclusiveCopy.rootFingerprint(target)
                try checkExternalUndoBlocked(undo, move: false)
                let unchanged = try NASExclusiveCopy.rootFingerprint(target)
                precondition(published == unchanged)
                print("PASS new process resumes interrupted NFS backup and leaves the published and retained versions intact")
            }
            return
        }
        var pausedCheckpoint = false
        let queue = DurableTransferQueue(directory: queueRoot, controlCheckpoint: pause ? { _ in
            var info = stat()
            guard !pausedCheckpoint, lstat(partial.path, &info) == 0, info.st_size > 0, info.st_size < partialSize else { return }
            pausedCheckpoint = true
            reached.signal()
            precondition(release.wait(timeout: .now() + 15) == .success)
        } : nil)
        queue.changed = { jobs = $0; precondition($2 == nil) }
        if pause {
            try fm.setAttributes([.posixPermissions: 0o640, .creationDate: Date(timeIntervalSince1970: 1_680_000_000.125),
                                  .modificationDate: Date(timeIntervalSince1970: 1_690_000_000.25)],
                                 ofItemAtPath: localSource.appendingPathComponent("A.txt").path)
            if outbound { try seedOutboundSource() }
            if replacing { try seedPrevious() }
            if moving && !outbound { try NASExclusiveCopy.rootFingerprint(source).write(to: sourceProof, options: .withoutOverwriting) }
            queue.enqueue(source: source, destination: target, move: moving, replace: replacing)
            var entered = false
            wait {
                if !entered { entered = reached.wait(timeout: .now()) == .success }
                return entered || jobs.first?.state == .failed
            }
            guard entered, let job = jobs.first else { fatalError(jobs.first?.errorMessage ?? "No partial checkpoint") }
            queue.control(job.id, .pause)
            wait { jobs.first?.requestedControl == "pause" }
            release.signal()
            wait { jobs.first?.state == .paused }
            precondition(jobs.first?.engine == "nas-exclusive" && jobs.first?.bytes == expectedPartial)
            if !outbound {
                guard let savedStage = jobs.first?.staging else { fatalError("No paused journal") }
                let stage = URL(fileURLWithPath: savedStage)
                let journal = try NASExclusiveCopy.inspect(stage)
                precondition(stage.deletingLastPathComponent().path == queueRoot.path &&
                             journal.privateExFATJournalParent == queueRoot.path &&
                             !fm.fileExists(atPath: mount.appendingPathComponent(stage.lastPathComponent).path))
                print("PASS paused NFS journal remains on private local storage")
            }
            print(singleFile ? "PASS loopback NFS single-file move pauses at one durable block" :
                "PASS loopback NFS queue pauses after one completed file and one partial block")
            return
        }
        queue.refresh()
        if mode == "append-refused-undo" {
            wait { jobs.count == 1 && jobs[0].state == .completed }
            guard let undo = try DurableTransferQueue.completion(jobs[0]), undo.hasUnpreservedDates else {
                fatalError("Cold reopen lost the verified publication and its observed dates")
            }
            try undo.verifyUnchangedDestination()
            try checkExternalUndoBlocked(undo, move: false)
            try undo.verifyUnchangedDestination()
            precondition(fm.fileExists(atPath: target.path) && fm.fileExists(atPath: source.path))
            print("PASS cold Undo leaves the owned output and source visible on the append-refusing backend")
            return
        }
        let initialState: DurableTransferQueue.State =
            mode == "append-refused-resume" ? .failed : .paused
        wait { jobs.count == 1 && jobs[0].state == initialState }
        let id = jobs[0].id
        if mode == "offline-probe" {
            queue.control(id, .proceed)
            wait { jobs[0].state == .failed || jobs[0].state == .completed ||
                (jobs[0].state == .paused && jobs[0].errorKey != nil) }
            precondition(jobs[0].state == .paused && jobs[0].errorKey == "transfer_nas_reconnect")
            precondition(jobs[0].nfsTargetMount == mount.path && jobs[0].staging != nil)
            let bareMount = try fm.contentsOfDirectory(atPath: mount.path)
            precondition(bareMount.isEmpty)
            print("PASS an offline NFS target stays paused with reconnect guidance and leaves the bare mount point empty")
            return
        }
        if mode == "offline-cancel-probe" {
            queue.control(id, .cancel)
            wait { jobs[0].state == .paused && jobs[0].cancellationPending && jobs[0].errorKey != nil }
            precondition(jobs[0].errorKey == "transfer_nas_reconnect" && jobs[0].nfsTargetMount == mount.path)
            let bareMount = try fm.contentsOfDirectory(atPath: mount.path)
            precondition(bareMount.isEmpty && jobs[0].statusKey == "transfer_cancel_recovery" && !jobs[0].canForget)
            print("PASS offline NFS Cancel records pending cleanup and leaves the bare mount point empty")
            return
        }
        let pendingCancel = mode.hasPrefix("remounted-after-offline-") && mode.hasSuffix("-cancel")
        if mode == "cancel" || mode == "replace-cancel" || mode == "remounted-cancel" || pendingCancel {
            let foreignDirectory = mount.appendingPathComponent("Other Writer")
            let foreignFile = foreignDirectory.appendingPathComponent("keep.txt")
            let foreignBytes = Data("Unrelated export contents".utf8)
            if pendingCancel {
                precondition(jobs[0].cancellationPending && jobs[0].statusKey == "transfer_cancel_recovery" && !jobs[0].canForget)
                try fm.createDirectory(at: foreignDirectory, withIntermediateDirectories: false)
                try foreignBytes.write(to: foreignFile, options: .withoutOverwriting)
            }
            if mode.contains("blocked-replace") {
                let blocker = target.appendingPathComponent("Unrelated in target.txt")
                try foreignBytes.write(to: blocker, options: .withoutOverwriting)
                let stage = URL(fileURLWithPath: jobs[0].staging!)
                let savedPrevious = NASExclusiveCopy.replacementBackup(try NASExclusiveCopy.inspect(stage), stage: stage)
                var cleanupStarted = false
                queue.changed = { updated, _, error in
                    jobs = updated
                    precondition(error == nil)
                    if let state = jobs.first?.state, state == .queued || state == .running { cleanupStarted = true }
                }
                queue.control(id, .proceed)
                wait { cleanupStarted && jobs[0].state == .paused && jobs[0].cancellationPending }
                let kept = try Data(contentsOf: blocker)
                let backup = try NASExclusiveCopy.rootFingerprint(savedPrevious)
                let expected = try Data(contentsOf: previousProof)
                precondition(kept == foreignBytes && backup == expected && !jobs[0].canForget)
                try fm.removeItem(at: blocker)
                print("PASS deferred replacement Cancel preserves foreign target content and the previous directory")
            }
            queue.control(id, pendingCancel ? .proceed : .cancel)
            wait { jobs[0].state == .cancelled || jobs[0].state == .failed }
            guard jobs[0].state == .cancelled else {
                fatalError(jobs[0].errorMessage ?? "NFS cancel retained visible target")
            }
            if replacing {
                try checkPreviousRestored()
                print("PASS NFS Cancel restores the exact previous directory")
            } else {
                precondition(!fm.fileExists(atPath: target.path))
                print(mode == "remounted-cancel" ? "PASS NFS Cancel after remount removes only owned partial output" :
                    "PASS NFS cold Cancel removes only owned partial output")
            }
            precondition(fm.fileExists(atPath: source.appendingPathComponent("A.txt").path))
            if pendingCancel {
                let unchanged = try Data(contentsOf: foreignFile)
                precondition(unchanged == foreignBytes && !jobs[0].cancellationPending && jobs[0].canForget)
                print("PASS cold retry reconciles offline NFS Cancel after remount and preserves unrelated files")
            }
            return
        }
        if mode.contains("foreign-export") {
            queue.control(id, .proceed)
            wait { jobs[0].state == .failed || jobs[0].state == .completed }
            let expected = outbound ? DurableFileCopy.Failure.sourceVolumeChanged : .targetVolumeChanged
            guard jobs[0].state == .failed, let failure = jobs[0].failure,
                  failure.domain == DurableFileCopy.Failure.errorDomain, failure.code == expected.rawValue else {
                fatalError(jobs[0].errorMessage ?? "Foreign export accepted a cloned journal")
            }
            let stage = URL(fileURLWithPath: jobs[0].staging!)
            do {
                _ = try NASExclusiveCopy.resume(stage, control: { .cancel }, discardCancelledPayload: true)
                fatalError("Cancel accepted the foreign export")
            } catch let failure as DurableFileCopy.Failure where failure == expected {}
            precondition(fm.fileExists(atPath: source.appendingPathComponent("A.txt").path))
            print("PASS foreign NFS export at the original endpoint refuses both Resume and Cancel of a cloned journal")
            return
        }
        let first = singleFile ? target : target.appendingPathComponent("A.txt")
        var before = stat()
        precondition(lstat(first.path, &before) == 0 && before.st_size == (singleFile ? expectedPartial : 18))
        let changedPrefix = mode == "append-refused-changed-prefix" ? try Data(contentsOf: partial) : nil
        let savedOffset = jobs[0].bytes
        var retryStarted = initialState != .failed
        queue.changed = { updated, _, error in
            jobs = updated
            precondition(error == nil)
            if let state = jobs.first?.state, state == .queued || state == .running { retryStarted = true }
        }
        queue.control(id, .proceed)
        wait { jobs[0].state == .completed || (retryStarted && jobs[0].state == .failed) }
        if let changedPrefix {
            let failure = jobs[0].failure
            guard jobs[0].state == .failed, failure?.domain == NASExclusiveCopy.Failure.errorDomain,
                  failure?.code == NASExclusiveCopy.Failure.changedTarget.rawValue,
                  jobs[0].bytes == savedOffset, jobs[0].historyCommitted != true else {
                fatalError(jobs[0].errorMessage ?? "Changed FTP partial was accepted")
            }
            let retained = try Data(contentsOf: partial)
            precondition(retained == changedPrefix)
            print("PASS cold Resume refuses an externally changed FTP partial without an invented completion")
            return
        }
        guard jobs[0].state == .completed, let undo = try DurableTransferQueue.completion(jobs[0]) else {
            fatalError(jobs[0].errorMessage ?? "No NFS Undo record")
        }
        var after = stat()
        precondition(lstat(first.path, &after) == 0 && before.st_ino == after.st_ino)
        if moving {
            precondition(!fm.fileExists(atPath: source.path))
            try undo.verifyRecovery()
            try undo.verifyUnchangedDestination()
            let verified = try NASExclusiveCopy.rootFingerprint(target)
            try checkExternalUndoBlocked(undo, move: true)
            let unchanged = try NASExclusiveCopy.rootFingerprint(target)
            precondition(unchanged == verified && !fm.fileExists(atPath: source.path))
            let direction = outbound ? "NFS to APFS" : "APFS to NFS"
            print("PASS \(direction) \(singleFile ? "file" : "directory") move resumes with exact content and blocked Undo keeps it intact")
            return
        }
        for name in ["A.txt", "Z.bin"] {
            let original = try Data(contentsOf: source.appendingPathComponent(name))
            let copy = try Data(contentsOf: target.appendingPathComponent(name))
            precondition(original == copy)
        }
        if replacing {
            if outbound {
                try undo.undo(move: false)
                try checkPreviousRestored()
            } else {
                try checkExternalUndoBlocked(undo, move: false)
                try undo.verifyUnchangedDestination()
                try undo.verifyRecovery()
            }
            print("PASS \(outbound ? "NFS to APFS replacement supports safe local Undo" : "NFS replacement and its retained version stay intact")")
            return
        }
        print("PASS cold queue resume preserves completed file identity and exact bytes")
        if mode == "append-refused-resume" {
            precondition(jobs[0].externalSynchronizationUnverified == true &&
                         jobs[0].timestampsNotPreserved == true && undo.hasUnpreservedDates)
            try undo.verifyUnchangedDestination()
            L10n.currentLanguage = "de"
            precondition(jobs[0].completionNotice?.contains("Zeitstempel") == true)
            L10n.currentLanguage = "en"
            precondition(jobs[0].completionNotice?.contains("timestamp") == true)
            print("PASS resumed queue saves a verified Undo receipt and reports unpreserved dates")
            return
        }
        let roundTrip = root.appendingPathComponent("RoundTrip")
        queue.enqueue(source: target, destination: roundTrip)
        wait { jobs.count == 2 && (jobs[1].state == .completed || jobs[1].state == .failed) }
        guard jobs[1].state == .completed, jobs[1].engine == "nas-exclusive",
              let roundTripUndo = try DurableTransferQueue.completion(jobs[1]) else {
            fatalError(jobs[1].errorMessage ?? "No APFS round-trip Undo")
        }
        let originalProof = try NASExclusiveCopy.rootFingerprint(source)
        let returnedProof = try NASExclusiveCopy.rootFingerprint(roundTrip)
        precondition(originalProof == returnedProof)
        try roundTripUndo.undo(move: false)
        try checkExternalUndoBlocked(undo, move: false)
        let preserved = try NASExclusiveCopy.rootFingerprint(source)
        precondition(fm.fileExists(atPath: target.path) && !fm.fileExists(atPath: roundTrip.path) && preserved == originalProof)
        print("PASS NFS to APFS round-trip preserves metadata, local Undo works and external Undo keeps the file intact")
        if mode == "remounted" || mode == "remounted-after-offline" {
            print("PASS same NFS export resumes after full detach and remount")
        }
    }
}
