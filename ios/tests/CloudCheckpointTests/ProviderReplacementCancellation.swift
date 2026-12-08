import Foundation

/// Explicit Cancel is distinct from Pause: the reconciler must never complete
/// an unfinished upload or start retiring a source merely to produce a receipt.
@MainActor enum ProviderReplacementCancellationQA {
    static func run() async throws {
        for mode in ["copy-before-mutation", "move-before-mutation", "copy-backup", "move-backup", "copy-upload", "move-upload", "copy-published", "move-published", "move-retained", "copy-foreign-published", "move-foreign-published", "copy-foreign-backup", "move-foreign-backup"] {
            try await scenario(mode)
        }
    }
    private static func scenario(_ mode: String) async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-ProviderReplacementCancel-" + UUID().uuidString)
        let source = try Backend(root.appendingPathComponent("Source"), kind: "drive")
        let target = try Backend(root.appendingPathComponent("Target"), kind: "dropbox")
        let original = source.root.appendingPathComponent("Incoming"), destination = target.root.appendingPathComponent("Incoming")
        try fm.createDirectory(at: original.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
        try Data("source Grüße".utf8).write(to: original.appendingPathComponent("Nested/File.txt"))
        try fm.createDirectory(at: destination.appendingPathComponent("Previous/Empty"), withIntermediateDirectories: true)
        try Data("old target".utf8).write(to: destination.appendingPathComponent("Previous/Old.txt"))
        let content = try await RemoteContent.snapshotAsync(original), oldContent = try await RemoteContent.snapshotAsync(destination)
        let moving = mode.hasPrefix("move-"), retained = mode.hasSuffix("retained"), published = mode.hasSuffix("published")
        let early = mode.hasSuffix("before-mutation"), substituted = mode.contains("foreign-")
        let sourceClient = source.client(), targetClient = target.client()
        let item = try await sourceClient.children(of: nil).first { $0.name == "Incoming" }!
        let previous = try await targetClient.children(of: nil).first { $0.name == "Incoming" }!
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        let job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient, parent: nil,
            name: "Incoming", sourceLocation: "OwnedSource:/Incoming", destinationLocation: "OwnedTarget:/Incoming", replacing: previous,
            move: moving, root: roots.crossMoves)
        let factory = CommanderTransferClientFactory(clouds: { [source.profile, target.profile] }, remotes: { [] }, nativeID: { "" },
            cloudBrowser: { $0.id == source.profile.id ? source.client() : target.client() })
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let request = try await adapter.request(.crossMove(job))
        var queue: CloudTransferQueue? = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        if retained { source.held = true; source.heldOperation = "rename" }
        else if published {
            target.afterRename = {
                if fm.fileExists(atPath: destination.appendingPathComponent("Nested/File.txt").path) {
                    target.afterRename = nil; target.held = true; target.heldOperation = "rename"
                }
            }
        } else { target.held = true; target.heldOperation = early ? "list" : mode.hasSuffix("backup") ? "rename" : "upload" }
        let id = try queue!.enqueue(request)
        try await NativeTreeReplacementQA.wait { !source.callbacks.isEmpty || !target.callbacks.isEmpty || queue!.snapshot()[0].state == .failed }
        try NativeTreeReplacementQA.require(!source.callbacks.isEmpty || !target.callbacks.isEmpty, "Cancel fixture failed before selected boundary: " + mode)
        var substitutedPath: URL?
        let heldOriginal = root.appendingPathComponent("HeldOriginalChild")
        if substituted {
            if published { substitutedPath = destination.appendingPathComponent("Nested/File.txt") }
            else {
                let replacements = try PendingCloudReplacement.pending(root: PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("replacement"))
                guard replacements.count == 1 else { throw CloudConnection.failure("cloud_invalid") }
                substitutedPath = target.root.appendingPathComponent(replacements[0].recoveryName + "/Previous/Old.txt")
            }
            try fm.moveItem(at: substitutedPath!, to: heldOriginal); try fm.copyItem(at: heldOriginal, to: substitutedPath!)
        }
        let writes = source.mutations.count + target.mutations.count
        try queue!.control(id, .cancel)
        source.held = false; target.held = false
        try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
        source.held = false; target.held = false
        try NativeTreeReplacementQA.require(source.mutations.count + target.mutations.count == writes, "Cancel performed a provider mutation: " + mode)
        if early {
            let sourceAfter = try await RemoteContent.snapshotAsync(original), targetAfter = try await RemoteContent.snapshotAsync(destination)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .cancelled && (try queue!.result(id)) == nil &&
                sourceAfter == content && targetAfter == oldContent && writes == 0, "Cancel before mutation did not remain a no-op: " + mode)
            print("PASS provider replacement Cancel \(mode): original source/destination intact, no receipt and zero provider writes; own fixture \(root.path)")
            return
        }
        if substituted || (!published && !retained) {
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true &&
                queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget && (try queue!.result(id)) == nil,
                "Incomplete replacement lost cancellation recovery: " + mode)
            let replacements = try PendingCloudReplacement.pending(root: PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("replacement"))
            guard replacements.count == 1 else { throw CloudConnection.failure("cloud_invalid") }
            let backup = target.root.appendingPathComponent(replacements[0].recoveryName)
            let kept = try await RemoteContent.snapshotAsync(backup), sourceAfter = try await RemoteContent.snapshotAsync(original)
            try NativeTreeReplacementQA.require(kept == oldContent && sourceAfter == content, "Partial cancellation lost original data")
            if !substituted {
                let failure = queue!.snapshot()[0].failure
                try NativeTreeReplacementQA.require(failure?.providerKey == "remote_replace_recovery" && failure?.recoveryName == backup.lastPathComponent &&
                    failure?.message.contains(backup.lastPathComponent) == true, "Partial cancellation did not expose its bounded recovery name")
            }
            queue = nil
            let reads = source.listRequests + target.listRequests
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].cancellationRecoveryRequired == true && source.listRequests + target.listRequests == reads,
                "Reopen auto-ran incomplete cancellation")
            if let substitutedPath { try fm.removeItem(at: substitutedPath); try fm.moveItem(at: heldOriginal, to: substitutedPath) }
            try queue!.resume(id)
            try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        }
        try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Committed publication lost its verified receipt: " + mode)
        guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_undo_unavailable") }
        let completedMove = moving && (!published || retained)
        try NativeTreeReplacementQA.require(record.actionKey == (completedMove ? "move" : "copy") &&
            (undo.sourceRestore != nil) == completedMove && fm.fileExists(atPath: original.path) != completedMove,
            "Cancel reported a source move that never committed: " + mode)
        if published {
            try NativeTreeReplacementQA.require(source.mutations.count + target.mutations.count == writes,
                "Retry of a published replacement cancellation performed a mutation: " + mode)
        }
        var history: CommanderHistoryStore? = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        try await adapter.commitCompleted(queue!, id: id) { receipt, operations in _ = try history!.acceptCloud(id: receipt, operations: operations) }
        history = nil
        let reopened = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        guard case .cloud(let saved) = try reopened.snapshot().history.last, let savedUndo = saved.undo else { throw CloudConnection.failure("cloud_undo_unavailable") }
        _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client(), sourceClient: source.client())
        let sourceAfter = try await RemoteContent.snapshotAsync(original), targetAfter = try await RemoteContent.snapshotAsync(destination)
        try NativeTreeReplacementQA.require(sourceAfter == content && targetAfter == oldContent, "Cancellation recovery Undo lost originals: " + mode)
        print("PASS provider replacement Cancel \(mode): no mutation during reconciliation, truthful copy/move receipt or durable unresolved recovery, History reopen and exact Undo; own fixture \(root.path)")
    }
}
