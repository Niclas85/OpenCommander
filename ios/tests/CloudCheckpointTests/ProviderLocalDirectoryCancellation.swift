import Foundation
import Darwin

@MainActor enum ProviderLocalDirectoryCancellationQA {
    static func run() async throws {
        for mode in ["copy-before-mutation", "move-before-mutation", "copy-published", "move-published", "copy-backup-replace", "move-backup-replace", "copy-upload-replace", "move-upload-replace", "copy-published-replace", "move-published-replace", "move-retained", "move-retained-replace", "copy-foreign-published-replace", "move-foreign-backup-replace"] {
            try await scenario(mode)
        }
    }
    private static func scenario(_ mode: String) async throws {
        let fm = FileManager.default, moving = mode.hasPrefix("move"), replacing = mode.contains("replace"), published = mode.contains("published"), retained = mode.contains("retained"), early = mode.contains("before-mutation"), foreign = mode.contains("foreign")
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-ProviderLocalCancel-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let original = root.appendingPathComponent("Local/Incoming")
        try fm.createDirectory(at: original.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
        let leaf = original.appendingPathComponent("Nested/File.txt")
        try Data("local cancel Grüße".utf8).write(to: leaf)
        let interruptedUndo = mode == "move-retained"
        if interruptedUndo {
            let file = try FileHandle(forWritingTo: leaf)
            defer { try? file.close() }
            try file.seekToEnd()
            let block = Data(repeating: 43, count: 1024 * 1024)
            for _ in 0..<128 { try file.write(contentsOf: block) }
        }
        let content = try await RemoteContent.snapshotAsync(original)
        let target = try Backend(root.appendingPathComponent("Target"), kind: "dropbox"), destination = root.appendingPathComponent("Target/Incoming")
        if replacing {
            try fm.createDirectory(at: destination.appendingPathComponent("Previous/Empty"), withIntermediateDirectories: true)
            try Data("prior cloud target".utf8).write(to: destination.appendingPathComponent("Previous/Old.txt"))
        }
        let oldContent = replacing ? try await RemoteContent.snapshotAsync(destination) : nil
        let client = target.client()
        var roots = CloudTransferCheckpoints.Roots(); roots.uploads = root.appendingPathComponent("Uploads"); roots.replacements = root.appendingPathComponent("Replacements")
        let checkpoint: CloudTransferCheckpoints.Checkpoint
        let moveFolder: URL
        var backupName: String?
        if replacing {
            let old = try await client.children(of: nil).first { $0.name == "Incoming" }!
            let job = try await PendingCloudReplacement.prepare(original, sourceLocation: original.path, existing: old, client: client, parent: nil,
                moveOriginal: moving ? original : nil, moveDestination: moving ? "Owned:/Incoming" : nil, providerTreePublication: true, root: roots.replacements)
            checkpoint = .replacement(job); moveFolder = PendingCloudReplacement.folder(job, root: roots.replacements).appendingPathComponent("move"); backupName = job.recoveryName
        } else {
            let job = try await PendingCloudUpload.prepare(original, source: original.path, client: client, parent: nil, account: client.accountIdentity(),
                moveOriginal: moving ? original : nil, moveDestination: moving ? "Owned:/Incoming" : nil, providerTreePublication: true, root: roots.uploads)
            checkpoint = .upload(job); moveFolder = PendingCloudUpload.folder(job, root: roots.uploads).appendingPathComponent("move")
        }
        let factory = CommanderTransferClientFactory(clouds: { [target.profile] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { _ in target.client() })
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let request = try await adapter.request(checkpoint)
        var queue: CloudTransferQueue? = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        if retained {
            target.afterList = {
                if !fm.fileExists(atPath: original.path) {
                    target.afterList = nil; target.held = true; target.heldOperation = "list"
                }
            }
        } else if published {
            target.afterRename = {
                if fm.fileExists(atPath: destination.appendingPathComponent("Nested/File.txt").path) {
                    target.afterRename = nil; target.held = true; target.heldOperation = "rename"
                }
            }
        } else { target.held = true; target.heldOperation = early ? "list" : mode.contains("backup") ? "rename" : "upload" }
        let id = try queue!.enqueue(request)
        try await NativeTreeReplacementQA.wait { !target.callbacks.isEmpty || queue!.snapshot()[0].state == .failed }
        try NativeTreeReplacementQA.require(!target.callbacks.isEmpty, "Local cancellation failed before boundary: " + mode)
        if retained {
            let moves = try PendingLocalCloudMove.pending(root: moveFolder)
            try NativeTreeReplacementQA.require(moves.count == 1 && !fm.fileExists(atPath: original.path) && fm.fileExists(atPath: moves[0].recovery.path),
                "Cancel missed actual local source retention")
        }
        let held = root.appendingPathComponent("HeldOriginalChild")
        let changed: URL?
        if foreign {
            if published { changed = destination.appendingPathComponent("Nested/File.txt") }
            else { guard let backupName else { throw CloudConnection.failure("cloud_invalid") }; changed = target.root.appendingPathComponent(backupName + "/Previous/Old.txt") }
            try fm.moveItem(at: changed!, to: held); try fm.copyItem(at: held, to: changed!)
        } else { changed = nil }
        let writes = target.mutations.count
        try queue!.control(id, .cancel); target.held = false
        try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
        try NativeTreeReplacementQA.require(target.mutations.count == writes, "Local Cancel reconciliation wrote provider data")
        if early {
            let sourceAfter = try await RemoteContent.snapshotAsync(original), targetAfter = replacing ? try await RemoteContent.snapshotAsync(destination) : nil
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .cancelled && (try queue!.result(id)) == nil && sourceAfter == content && targetAfter == oldContent && writes == 0,
                "Before-mutation local Cancel changed originals or fabricated success")
            print("PASS local provider directory Cancel \(mode): unchanged originals, no receipt/remote writes; own fixture \(root.path)"); return
        }
        var resumedTransfer = false
        if foreign || (!published && !retained) {
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true &&
                queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget && (try queue!.result(id)) == nil,
                "Partial/foreign local replacement discarded recovery: " + mode)
            let sourceAfter = try await RemoteContent.snapshotAsync(original)
            guard let backupName else { throw CloudConnection.failure("cloud_invalid") }
            let oldAfter = try await RemoteContent.snapshotAsync(target.root.appendingPathComponent(backupName))
            try NativeTreeReplacementQA.require(sourceAfter == content && oldAfter == oldContent, "Partial cancellation lost original local/cloud tree")
            queue = nil; let reads = target.listRequests
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].cancellationRecoveryRequired == true && target.listRequests == reads, "Partial local Cancel auto-ran after reopen")
            if let changed { try fm.removeItem(at: changed); try fm.moveItem(at: held, to: changed) }
            resumedTransfer = true; try queue!.resume(id)
            try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        }
        try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Local committed publication lost receipt: " + mode)
        guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_undo_unavailable") }
        let committedMove = moving && (retained || resumedTransfer)
        try NativeTreeReplacementQA.require(record.actionKey == (committedMove ? "move" : "copy") && (undo.localSourceRestore != nil) == committedMove && fm.fileExists(atPath: original.path) != committedMove,
            "Local Cancel reported a source move that never committed")
        var history: CommanderHistoryStore? = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        try await adapter.commitCompleted(queue!, id: id) { receipt, operations in _ = try history!.acceptCloud(id: receipt, operations: operations) }
        history = nil
        let historyDirectory = root.appendingPathComponent("History")
        if interruptedUndo {
            do {
                let handoff = try CommanderPrivateStore(root.appendingPathComponent("UndoHandoff"))
                try handoff.write(JSONEncoder().encode(target.profile), name: "profile.json", maximum: 32 * 1024)
            }
            try await runUndoChild(root, phase: "cancel")
            try await runUndoChild(root, phase: "retry")
        } else {
            let savedUndo = try localDirectoryUndoReceipt(in: historyDirectory)
            _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client())
        }
        let sourceAfter = try await RemoteContent.snapshotAsync(original), targetAfter = replacing ? try await RemoteContent.snapshotAsync(destination) : nil
        try NativeTreeReplacementQA.require(sourceAfter == content && (replacing ? targetAfter == oldContent : !fm.fileExists(atPath: destination.path)), "Local Cancel recovery Undo lost original data")
        try fm.removeItem(at: root)
        print("PASS local provider directory Cancel \(mode): no provider writes during reconciliation, bound local retention or target-only copy, durable History and exact Undo; own fixture cleaned")
    }

    static func undoChild(_ root: URL, phase: String) async throws {
        let prefix = "OpenCommander-ProviderLocalCancel-"
        guard ["cancel", "retry"].contains(phase), root.deletingLastPathComponent().path == "/private/tmp",
              root.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(root.lastPathComponent.dropFirst(prefix.count))) != nil else {
            throw CloudConnection.failure("cloud_invalid")
        }
        let handoff = try CommanderPrivateStore(root.appendingPathComponent("UndoHandoff"))
        guard let data = try handoff.read("profile.json", maximum: 32 * 1024) else {
            throw CloudConnection.failure("cloud_invalid")
        }
        let profile = try JSONDecoder().decode(CloudConnection.self, from: data)
        let targetRoot = root.appendingPathComponent("Target")
        let original = root.appendingPathComponent("Local/Incoming")
        let destination = targetRoot.appendingPathComponent("Incoming")
        let savedUndo = try localDirectoryUndoReceipt(in: root.appendingPathComponent("History"))
        guard profile.kind == "dropbox", profile.remote == "test",
              profile.configPath == targetRoot.appendingPathComponent("NOT-A-REAL-CONFIG").path,
              savedUndo.endpoint == "cloud:" + profile.id,
              let local = savedUndo.localSourceRestore, local.original == original.path,
              URL(fileURLWithPath: local.recovery).deletingLastPathComponent().path == original.deletingLastPathComponent().path,
              URL(fileURLWithPath: local.recovery).lastPathComponent.hasPrefix(".OpenCommander-Moved-") else {
            throw CloudConnection.failure("cloud_invalid")
        }
        let target = try Backend(targetRoot, profile: profile)
        if phase == "retry" {
            _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client())
            print("PASS new process retried persistent local Undo from History on PID \(getpid())")
            return
        }
        let fm = FileManager.default
        let content = savedUndo.current.content
        let recovery = URL(fileURLWithPath: local.recovery)
        let parent = original.deletingLastPathComponent()
        let stagedNames = Set(try fm.contentsOfDirectory(atPath: parent.path))
        let beforeUndoWrites = target.mutations
        let attributes = try fm.attributesOfItem(atPath: recovery.appendingPathComponent("Nested/File.txt").path)
        guard let size = (attributes[.size] as? NSNumber)?.int64Value else { throw CloudConnection.failure("cloud_undo_unavailable") }
        let undo = Task { @MainActor in try await PersistentOnlineUndo.undo(savedUndo, client: target.client()) }
        let interruptedAt = await Task.detached {
            let until = ProcessInfo.processInfo.systemUptime + 20
            while ProcessInfo.processInfo.systemUptime < until && !undo.isCancelled {
                let names = (try? fm.contentsOfDirectory(atPath: parent.path)) ?? []
                for name in names where name.hasPrefix(".OpenCommanderTransfer-") && !stagedNames.contains(name) {
                    let file = parent.appendingPathComponent(name + "/payload/Nested/File.txt")
                    if let attrs = try? fm.attributesOfItem(atPath: file.path),
                       let written = (attrs[.size] as? NSNumber)?.int64Value, written >= 64 * 1024, written < size {
                        undo.cancel()
                        return written
                    }
                }
                try? await Task.sleep(nanoseconds: 500_000)
            }
            undo.cancel()
            return 0
        }.value
        do { _ = try await undo.value; throw CloudConnection.failure("cloud_undo_changed") }
        catch is CancellationError {}
        let namesAfterUndo = Set(try fm.contentsOfDirectory(atPath: parent.path))
        try NativeTreeReplacementQA.require(interruptedAt > 0 && !fm.fileExists(atPath: original.path) &&
            target.mutations == beforeUndoWrites && namesAfterUndo == stagedNames,
            "In-flight local Undo changed the destination or left partial output")
        let recoveryContent = try await RemoteContent.snapshotAsync(recovery)
        let destinationContent = try await RemoteContent.snapshotAsync(destination)
        try NativeTreeReplacementQA.require(recoveryContent == content && destinationContent == content,
            "In-flight local Undo changed verified recovery or the cloud copy")
        print("PASS interrupted local Undo after \(interruptedAt) of \(size) bytes: no public source, provider write or private fragment; both exact copies remain on PID \(getpid())")
    }

    private static func runUndoChild(_ root: URL, phase: String) async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--provider-local-undo-child", root.path, phase]
        try child.run()
        for _ in 0..<1200 {
            if !child.isRunning { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if child.isRunning {
            child.terminate()
            throw CloudConnection.failure("remote_network")
        }
        try NativeTreeReplacementQA.require(child.terminationReason == .exit && child.terminationStatus == 0,
                                            "Owned local Undo child failed: " + phase)
    }

    private static func localDirectoryUndoReceipt(in historyDirectory: URL) throws -> CloudUndoPayload {
        let reopened = try CommanderHistoryStore(directory: historyDirectory)
        guard case .cloud(let saved) = try reopened.snapshot().history.last, let undo = saved.undo else {
            throw CloudConnection.failure("cloud_undo_unavailable")
        }
        return undo
    }
}
