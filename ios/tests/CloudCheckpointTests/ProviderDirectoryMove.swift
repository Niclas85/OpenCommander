import Foundation

/// Full queued move contract for an ordinary directory between direct providers.
/// Kept focused until its producer/retirement/Undo protocol is implemented.
@MainActor enum ProviderDirectoryMoveQA {
    static func run() async throws {
        for mode in ["move", "reverse-move", "pause-upload", "pause-source-retention", "foreign-target-undo", "cancel-retained", "cancel-foreign-retained"] {
            try await run(mode)
        }
    }
    static func replacement() async throws {
        for mode in ["copy-replace", "move-replace", "copy-pause-upload-replace", "move-pause-upload-replace", "copy-pause-backup-replace", "move-pause-source-retention-replace", "copy-foreign-target-replace", "move-foreign-previous-replace", "copy-undo-lost-reply-replace", "move-undo-lost-reply-replace"] { try await run(mode) }
        try await overlappingReplacement()
    }
    private static func overlappingReplacement() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-ProviderReplacementOverlap-" + UUID().uuidString)
        let source = try Backend(root.appendingPathComponent("Provider"), kind: "drive")
        try fm.createDirectory(at: source.root.appendingPathComponent("Incoming/Nested/Empty"), withIntermediateDirectories: true)
        try Data("preserve ancestor and source".utf8).write(to: source.root.appendingPathComponent("Incoming/Nested/File.txt"))
        let content = try await RemoteContent.snapshotAsync(source.root)
        for moving in [false, true] {
            let client = source.client()
            let parent = try await client.children(of: nil).first { $0.name == "Incoming" }!
            let child = try await client.children(of: parent.id).first { $0.name == "Nested" }!
            var rejected = false
            do { _ = try await PendingCrossCloudMove.prepare(child, source: client, target: client, parent: nil, name: parent.name,
                sourceLocation: "Owned:/Incoming/Nested", destinationLocation: "Owned:/Incoming", replacing: parent,
                move: moving, root: root.appendingPathComponent("Cross")) } catch { rejected = true }
            let after = try await RemoteContent.snapshotAsync(source.root)
            try NativeTreeReplacementQA.require(rejected && source.mutations.isEmpty && after == content,
                "Replacing an ancestor admitted a transfer or mutated source/destination")
        }
        print("PASS queued provider replacement refuses source/target ancestor overlap for copy and move before provider writes; own fixture \(root.path)")
    }
    private static func run(_ mode: String) async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-ProviderDirectoryMove-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let source = try Backend(root.appendingPathComponent("Source"), kind: mode == "reverse-move" ? "dropbox" : "drive")
        let target = try Backend(root.appendingPathComponent("Target"), kind: mode == "reverse-move" ? "drive" : "dropbox")
        let original = source.root.appendingPathComponent("Incoming")
        try fm.createDirectory(at: original.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
        try Data("queued move Grüße".utf8).write(to: original.appendingPathComponent("Nested/Grüße.txt"))
        try Data("hidden".utf8).write(to: original.appendingPathComponent(".hidden"))
        let content = try await RemoteContent.snapshotAsync(original)
        let replacing = mode.hasSuffix("-replace")
        let oldTarget = target.root.appendingPathComponent("Incoming")
        if replacing {
            try fm.createDirectory(at: oldTarget.appendingPathComponent("Previous/Empty"), withIntermediateDirectories: true)
            try Data("previous target".utf8).write(to: oldTarget.appendingPathComponent("Previous/Old.txt"))
        }
        let previousContent = replacing ? try await RemoteContent.snapshotAsync(oldTarget) : nil
        let sourceClient = source.client(), targetClient = target.client()
        let item = try await sourceClient.children(of: nil).first { $0.name == "Incoming" }!
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        let previous = replacing ? try await targetClient.children(of: nil).first { $0.name == "Incoming" } : nil
        let moving = !mode.hasPrefix("copy-")
        let job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient, parent: nil,
            name: item.name, sourceLocation: "OwnedSource:/Incoming", destinationLocation: "OwnedTarget:/Incoming", replacing: previous, move: moving, root: roots.crossMoves)
        let factory = CommanderTransferClientFactory(clouds: { [source.profile, target.profile] }, remotes: { [] }, nativeID: { "" },
            cloudBrowser: { $0.id == source.profile.id ? source.client() : target.client() })
        guard CloudTransferCheckpoints.queueRecoveryEligible(.crossMove(job), roots: roots, client: factory.client) else {
            let preserved = try await RemoteContent.snapshotAsync(original)
            try NativeTreeReplacementQA.require(preserved == content && source.mutations.isEmpty && target.mutations.isEmpty,
                "Directory move admission changed provider data")
            print("PARITY_GAP ordinary known-provider directory move is not admitted/recoverable through the common queue; source/target unchanged; own fixture \(root.path)")
            throw CloudConnection.failure("cloud_invalid")
        }
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        var queue: CloudTransferQueue? = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        if mode.contains("pause-upload") { target.held = true; target.heldOperation = "upload" }
        if mode.contains("pause-backup") { target.held = true; target.heldOperation = "rename" }
        if mode.contains("pause-source-retention") || mode.hasPrefix("cancel-") { source.held = true; source.heldOperation = "rename" }
        let id = try queue!.enqueue(await adapter.request(.crossMove(job)))
        if mode.contains("pause-") {
            let held = mode.contains("pause-upload") || mode.contains("pause-backup") ? target : source
            try await NativeTreeReplacementQA.wait { !held.callbacks.isEmpty || queue!.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(!held.callbacks.isEmpty, "Directory move failed before pause boundary")
            try queue!.control(id, .pause)
            try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }
            held.held = false
            queue = nil
            let writes = source.mutations.count + target.mutations.count
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].state == .paused &&
                source.mutations.count + target.mutations.count == writes, "Reopen lost paused move or restarted provider writes")
            try queue!.resume(id)
        }
        if mode.hasPrefix("cancel-") {
            try await NativeTreeReplacementQA.wait { !source.callbacks.isEmpty || queue!.snapshot()[0].state == .failed }
            let moves = try PendingOnlineMove.pending(root: PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("move"))
            try NativeTreeReplacementQA.require(!source.callbacks.isEmpty && moves.count == 1 && !fm.fileExists(atPath: original.path),
                "Directory cancellation missed committed source-retention boundary")
            let retained = source.root.appendingPathComponent(moves[0].recoveryName)
            let held = root.appendingPathComponent("HeldRetainedSource")
            if mode == "cancel-foreign-retained" { try fm.moveItem(at: retained, to: held); try fm.copyItem(at: held, to: retained) }
            let writes = source.mutations.count + target.mutations.count
            try queue!.control(id, .cancel)
            try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
            source.held = false
            try NativeTreeReplacementQA.require(source.mutations.count + target.mutations.count == writes,
                "Directory cancel reconciliation mutated a provider")
            if mode == "cancel-foreign-retained" {
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true &&
                    queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget && (try queue!.result(id)) == nil,
                    "Foreign retained directory discarded unresolved recovery")
                queue = nil
                let reads = source.listRequests + target.listRequests
                queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                    reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].cancellationRecoveryRequired == true && source.listRequests + target.listRequests == reads,
                    "Reopen lost unresolved directory recovery or contacted provider")
                try fm.removeItem(at: retained); try fm.moveItem(at: held, to: retained)
                try queue!.resume(id)
                try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
            }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed && source.mutations.count + target.mutations.count == writes,
                "Late directory Cancel discarded completion or repeated mutation")
        }
        try await NativeTreeReplacementQA.wait { [.completed, .failed, .cancelled].contains(queue!.snapshot()[0].state) }
        try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Queued directory move did not complete")
        guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_undo_unavailable") }
        let delivered = try await RemoteContent.snapshotAsync(target.root.appendingPathComponent("Incoming"))
        if moving {
            guard let recovery = undo.sourceRestore?.recovery else { throw CloudConnection.failure("cloud_undo_unavailable") }
            let retained = try await RemoteContent.snapshotAsync(source.root.appendingPathComponent(recovery.name))
            try NativeTreeReplacementQA.require(!fm.fileExists(atPath: original.path) && delivered == content && retained == content,
                "Move failed to retain exact source and publish complete target")
        } else {
            let preserved = try await RemoteContent.snapshotAsync(original)
            try NativeTreeReplacementQA.require(preserved == content && delivered == content, "Replacement copy changed original source")
        }
        var history: CommanderHistoryStore? = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        try await adapter.commitCompleted(queue!, id: id) { receipt, operations in _ = try history!.acceptCloud(id: receipt, operations: operations) }
        history = nil
        let reopened = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        guard case .cloud(let saved) = try reopened.snapshot().history.last, let savedUndo = saved.undo else { throw CloudConnection.failure("cloud_undo_unavailable") }
        if mode.contains("foreign-target") {
            let child = target.root.appendingPathComponent("Incoming/Nested/Grüße.txt")
            let held = root.appendingPathComponent("HeldOriginalChild")
            try fm.moveItem(at: child, to: held); try fm.copyItem(at: held, to: child)
            let writes = source.mutations.count + target.mutations.count
            var rejected = false
            do { _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client(), sourceClient: source.client()) }
            catch { rejected = true }
            try NativeTreeReplacementQA.require(rejected && source.mutations.count + target.mutations.count == writes &&
                (fm.fileExists(atPath: original.path) != moving), "Foreign target child permitted destructive two-sided Undo")
            try fm.removeItem(at: child); try fm.moveItem(at: held, to: child)
        }
        if mode.contains("foreign-previous") {
            guard let previous = savedUndo.previous else { throw CloudConnection.failure("cloud_undo_unavailable") }
            let child = target.root.appendingPathComponent(previous.name + "/Previous/Old.txt"), held = root.appendingPathComponent("HeldPreviousChild")
            try fm.moveItem(at: child, to: held); try fm.copyItem(at: held, to: child)
            let writes = source.mutations.count + target.mutations.count
            var rejected = false
            do { _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client(), sourceClient: source.client()) } catch { rejected = true }
            try NativeTreeReplacementQA.require(rejected && source.mutations.count + target.mutations.count == writes &&
                (fm.fileExists(atPath: original.path) != moving), "Foreign previous child permitted source restoration or destructive replacement Undo")
            try fm.removeItem(at: child); try fm.moveItem(at: held, to: child)
        }
        if mode.contains("undo-lost-reply") {
            target.held = true; target.heldOperation = "rename"
            let task = Task { @MainActor in try await PersistentOnlineUndo.undo(savedUndo, client: target.client(), sourceClient: source.client()) }
            try await NativeTreeReplacementQA.wait { !target.callbacks.isEmpty || task.isCancelled }
            try NativeTreeReplacementQA.require(!target.callbacks.isEmpty, "Undo missed committed target-retirement rename")
            task.cancel()
            var failed = false
            do { _ = try await task.value } catch { failed = true }
            target.held = false
            guard let name = savedUndo.providerReplacement?.retiredName else { throw CloudConnection.failure("cloud_undo_changed") }
            try NativeTreeReplacementQA.require(failed && fm.fileExists(atPath: target.root.appendingPathComponent(name).path),
                "Lost Undo reply did not preserve exact uploaded target under persisted nonce")
        }
        _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client(), sourceClient: source.client())
        if replacing {
            let writes = source.mutations.count + target.mutations.count
            _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client(), sourceClient: source.client())
            try NativeTreeReplacementQA.require(source.mutations.count + target.mutations.count == writes, "Replacement Undo replay repeated provider writes")
        }
        let restored = try await RemoteContent.snapshotAsync(original)
        let targetRestored = replacing ? try await RemoteContent.snapshotAsync(oldTarget) : nil
        try NativeTreeReplacementQA.require(restored == content && (replacing ? targetRestored == previousContent : !fm.fileExists(atPath: oldTarget.path)),
            "Directory transfer Undo lost source or failed to restore original destination")
        print("PASS queued provider directory transfer [\(mode)]: hidden/Unicode/empty tree, original source retained, durable History reopen and two-sided Undo; own fixture \(root.path)")
    }
}
