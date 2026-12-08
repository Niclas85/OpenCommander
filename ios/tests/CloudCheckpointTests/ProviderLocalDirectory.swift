import Foundation

@MainActor enum ProviderLocalDirectoryQA {
    static func repeatSelectedUpload() async throws {
        let fm = FileManager.default
        for (nested, move) in [(false, false), (false, true), (true, false), (true, true)] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-RepeatUpload-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: root) }
            let backend = try Backend(root.appendingPathComponent("Target"), kind: "dropbox")
            let local = root.appendingPathComponent("Local")
            try fm.createDirectory(at: local, withIntermediateDirectories: false)
            let targetDirectory = nested ? backend.root.appendingPathComponent("Folder") : backend.root
            let otherDirectory = backend.root.appendingPathComponent("Other folder")
            if nested {
                try fm.createDirectory(at: targetDirectory, withIntermediateDirectories: false)
                try fm.createDirectory(at: otherDirectory, withIntermediateDirectories: false)
            }
            let name = "Incoming", chosen = move ? name : "Incoming (2)"
            let original = local.appendingPathComponent(name)
            let previous = targetDirectory.appendingPathComponent(name)
            let destination = targetDirectory.appendingPathComponent(chosen)
            let payload = Data("Exact selected upload".utf8), old = Data("Previous cloud target".utf8)
            if move {
                try fm.createDirectory(at: original.appendingPathComponent("Empty"), withIntermediateDirectories: true)
                try payload.write(to: original.appendingPathComponent("Prüfung.txt"))
                try fm.createDirectory(at: previous, withIntermediateDirectories: false)
                try old.write(to: previous.appendingPathComponent("Old.txt"))
            } else {
                try payload.write(to: original)
                try old.write(to: previous)
            }
            let content = try await RemoteContent.snapshotAsync(original), previousContent = try await RemoteContent.snapshotAsync(previous)
            let originalClient = backend.client()
            func folderID(_ client: CloudFileClient, name: String) async throws -> String {
                guard let folder = try await client.children(of: nil).first(where: { $0.isFolder && $0.name == name }) else {
                    throw CloudConnection.failure("cloud_invalid")
                }
                return folder.id
            }
            let originalParent = nested ? try await folderID(originalClient, name: "Folder") : nil
            let target = CloudTransferQueue.Binding(endpoint: originalClient.clientID, account: try await originalClient.accountIdentity())
            var roots = CloudTransferCheckpoints.Roots()
            roots.uploads = root.appendingPathComponent("Uploads"); roots.replacements = root.appendingPathComponent("Replacements")
            let plan: CloudTransferCheckpoints.Checkpoint
            if move {
                guard let existing = try await originalClient.children(of: originalParent).first else { throw CloudConnection.failure("cloud_invalid") }
                plan = .replacement(try await PendingCloudReplacement.prepare(original, sourceLocation: original.path, existing: existing,
                    client: originalClient, parent: originalParent, moveOriginal: original,
                    moveDestination: nested ? "Owned:/Folder/Incoming" : "Owned:/Incoming",
                    providerTreePublication: true, root: roots.replacements))
            } else {
                let staged = root.appendingPathComponent(chosen)
                try fm.copyItem(at: original, to: staged)
                plan = .upload(try await PendingCloudUpload.prepare(staged, source: original.path, client: originalClient,
                    parent: originalParent, account: target.account, root: roots.uploads))
            }
            let factory = CommanderTransferClientFactory(clouds: { [backend.profile] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { _ in backend.client() })
            let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
            var blocked = true
            func open() throws -> CommanderCloudTransferSession {
                try .init(directory: root.appendingPathComponent("Queue"), checkpoints: adapter, peerConflict: { _ in blocked }) {
                    id, operations in _ = try history.acceptCloud(id: id, operations: operations)
                }
            }
            var first: CommanderCloudTransferSession? = try open()
            let id = try await first!.admit(plan)
            try first!.queue.control(id, .pause)
            first = nil
            let resumed = try open()
            RemoteFileClient.resetPathRegistryForTest(profileID: backend.profile.id)
            let client = backend.client()
            let parent = nested ? try await folderID(client, name: "Folder") : nil
            if nested {
                try NativeTreeReplacementQA.require(parent != originalParent, "Reopened browser reused the temporary folder ID")
                let otherParent = try await folderID(client, name: "Other folder")
                let wrongFolder = try await resumed.continueUploads([original], target: target, client: client, parent: otherParent, move: move)
                try NativeTreeReplacementQA.require(wrongFolder == nil, "A different folder matched the paused upload")
                let parked = backend.root.appendingPathComponent("Parked directory")
                try fm.moveItem(at: targetDirectory, to: parked)
                try fm.copyItem(at: parked, to: targetDirectory)
                let replacementParent = try await folderID(client, name: "Folder")
                var refused = false
                do {
                    _ = try await resumed.continueUploads([original], target: target, client: client, parent: replacementParent, move: move)
                } catch { refused = true }
                try NativeTreeReplacementQA.require(refused && resumed.queue.snapshot().first?.state == .paused && backend.mutations.isEmpty,
                    "The replacement target directory resumed a paused upload")
                try fm.removeItem(at: targetDirectory)
                try fm.moveItem(at: parked, to: targetDirectory)
            }
            let other = local.appendingPathComponent("Separate")
            try payload.write(to: other)
            let different = try await resumed.continueUploads([other], target: target, client: client, parent: parent, move: move)
            let mixed = try await resumed.continueUploads([original, other], target: target, client: client, parent: parent, move: move)
            let wrongMode = try await resumed.continueUploads([original], target: target, client: client, parent: parent, move: !move)
            let wrongAccount = try await resumed.continueUploads([original], target: .init(endpoint: target.endpoint, account: "other-account"),
                client: client, parent: parent, move: move)
            try NativeTreeReplacementQA.require([different, mixed, wrongMode, wrongAccount].allSatisfy { $0 == nil } &&
                resumed.queue.snapshot().first?.state == .paused, "Another local selection, mode or account resumed the paused upload")
            let held = root.appendingPathComponent("HeldOriginal")
            try fm.moveItem(at: original, to: held)
            if move { try fm.copyItem(at: held, to: original) }
            else { try Data("Different local bytes".utf8).write(to: original) }
            var refused = false
            do { _ = try await resumed.continueUploads([original], target: target, client: client, parent: parent, move: move) }
            catch { refused = true }
            try NativeTreeReplacementQA.require(refused && resumed.queue.snapshot().first?.state == .paused && backend.mutations.isEmpty,
                "Changed bytes or a byte-identical replacement of the move source resumed the paused upload")
            try fm.removeItem(at: original); try fm.moveItem(at: held, to: original)
            let alias = URL(fileURLWithPath: String(original.path.dropFirst("/private".count)))
            let again = try await resumed.continueUploads([alias], target: target, client: client, parent: parent, move: move)
            let repeated = try await resumed.continueUploads([original], target: target, client: client, parent: parent, move: move)
            try NativeTreeReplacementQA.require(again == id && repeated == id && resumed.queue.snapshot().count == 1 && backend.mutations.isEmpty,
                "Repeating the same upload did not keep the existing queue identity")
            blocked = false; resumed.refresh()
            try await NativeTreeReplacementQA.wait {
                resumed.queue.snapshot()[0].state == .failed || resumed.queue.snapshot()[0].historyCommitted == true
            }
            let job = resumed.queue.snapshot()[0]
            let actual = try await RemoteContent.snapshotAsync(destination)
            try NativeTreeReplacementQA.require(job.id == id && job.state == .completed && job.historyCommitted == true &&
                actual == content && fm.fileExists(atPath: original.path) != move, "Resumed upload lost its chosen target or bytes")
            let records = try history.snapshot().history
            guard records.count == 1, case .cloud(let record) = records[0], let undo = record.undo else {
                throw CloudConnection.failure("cloud_undo_unavailable")
            }
            _ = try await PersistentOnlineUndo.undo(undo, client: backend.client())
            let restored = try await RemoteContent.snapshotAsync(original), restoredTarget = try await RemoteContent.snapshotAsync(previous)
            try NativeTreeReplacementQA.require(restored == content && restoredTarget == previousContent &&
                (move || !fm.fileExists(atPath: destination.path)), "Undo did not restore the local source and prior cloud target")
            print("PASS repeated local upload to \(nested ? "nested folder with fresh browser ID" : "root") \(move ? "folder move/replacement" : "file copy/keep both"): original ID, changed source refused, exact bytes and Undo")
        }
    }
    static func run() async throws {
        try await repeatSelectedUpload()
        try await uploadIdentityProof()
        for mode in ["copy", "move", "copy-replace", "move-replace", "copy-pause-upload", "move-pause-upload", "copy-pause-backup-replace", "move-pause-upload-replace", "move-source-substituted", "move-target-substituted", "move-target-substituted-after-retain", "copy-keep-both", "move-keep-both"] {
            try await scenario(mode)
        }
    }
    static func replay() async throws {
        for mode in ["copy-replay", "move-replay", "copy-replay-foreign-child", "copy-replay-foreign-root", "copy-replay-foreign-account", "copy-replay-foreign-namespace"] { try await scenario(mode) }
    }
    private static func uploadIdentityProof() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("OpenCommander-UploadIdentity-" + UUID().uuidString)
        let backend = try Backend(root)
        defer { try? fm.removeItem(at: root) }
        let tree = root.appendingPathComponent("Owned")
        try fm.createDirectory(at: tree, withIntermediateDirectories: false)
        let leaf = tree.appendingPathComponent("Prüfung.txt")
        try Data("exact test contents\n".utf8).write(to: leaf)
        let client = backend.client()
        guard let folder = try await client.toolChildren(of: nil).first, let folderID = folder.providerID,
              let item = try await client.toolChildren(of: folder.id).first, let itemID = item.providerID else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let content = try await RemoteContent.snapshotAsync(tree)
        let unrelated = root.appendingPathComponent("Unrelated")
        try fm.moveItem(at: leaf, to: unrelated)
        try fm.copyItem(at: unrelated, to: leaf)
        let ids = ["": folderID, item.name: itemID]
        var rejected = false
        do {
            _ = try await CommanderProviderSourceIdentity.capture(folder, client: client, upload: (ids, content))
        } catch { rejected = true }
        try NativeTreeReplacementQA.require(rejected && backend.downloadRequests == 0 && backend.mutations.isEmpty,
            "An upload proof accepted a different provider object with the same bytes")
        try fm.removeItem(at: leaf)
        try fm.moveItem(at: unrelated, to: leaf)
        _ = try await CommanderProviderSourceIdentity.capture(folder, client: client, upload: (ids, content))
        try NativeTreeReplacementQA.require(backend.downloadRequests == 1 && backend.mutations.isEmpty,
            "The original provider object was not proved with one readback")
        print("PASS provider upload proof rejects a byte-identical foreign object before download and reads the original once")
    }
    private static func scenario(_ mode: String) async throws {
        let fm = FileManager.default, moving = mode.hasPrefix("move"), replacing = mode.contains("replace"), keepingBoth = mode.contains("keep-both")
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-ProviderLocalDirectory-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let original = root.appendingPathComponent("Local/Incoming")
        try fm.createDirectory(at: original.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
        try Data("local Grüße".utf8).write(to: original.appendingPathComponent("Nested/Grüße.txt"))
        try Data("hidden".utf8).write(to: original.appendingPathComponent(".hidden"))
        let content = try await RemoteContent.snapshotAsync(original)
        let target = try Backend(root.appendingPathComponent("Target"), kind: replacing ? "dropbox" : "drive")
        let destination = target.root.appendingPathComponent(keepingBoth ? "Incoming (2)" : "Incoming")
        let oldDestination = target.root.appendingPathComponent("Incoming")
        if replacing || keepingBoth {
            try fm.createDirectory(at: oldDestination.appendingPathComponent("Previous/Empty"), withIntermediateDirectories: true)
            try Data("old target".utf8).write(to: oldDestination.appendingPathComponent("Previous/Old.txt"))
        }
        let priorContent = replacing || keepingBoth ? try await RemoteContent.snapshotAsync(oldDestination) : nil
        let staged: URL
        if keepingBoth {
            staged = root.appendingPathComponent("Staged/Incoming (2)")
            try fm.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: original, to: staged)
        } else { staged = original }
        let client = target.client()
        var roots = CloudTransferCheckpoints.Roots(); roots.uploads = root.appendingPathComponent("Uploads"); roots.replacements = root.appendingPathComponent("Replacements")
        let checkpoint: CloudTransferCheckpoints.Checkpoint
        if replacing {
            let old = try await client.children(of: nil).first { $0.name == "Incoming" }!
            checkpoint = .replacement(try await PendingCloudReplacement.prepare(staged, sourceLocation: original.path, existing: old, client: client,
                parent: nil, moveOriginal: moving ? original : nil, moveDestination: moving ? "Owned:/Incoming" : nil,
                providerTreePublication: true, root: roots.replacements))
        } else {
            checkpoint = .upload(try await PendingCloudUpload.prepare(staged, source: original.path, client: client, parent: nil,
                account: client.accountIdentity(), moveOriginal: moving ? original : nil, moveDestination: moving ? "Owned:/Incoming" : nil,
                providerTreePublication: true, root: roots.uploads))
        }
        let factory = CommanderTransferClientFactory(clouds: { [target.profile] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { _ in target.client() })
        guard CloudTransferCheckpoints.queueRecoveryEligible(checkpoint, roots: roots, client: factory.client) else {
            let intact = try await RemoteContent.snapshotAsync(original)
            try NativeTreeReplacementQA.require(intact == content && target.mutations.isEmpty, "Rejected local directory preparation changed data")
            print("PARITY_GAP local known-provider directory \(mode) is not admitted to resumable queue; own fixture \(root.path)")
            throw CloudConnection.failure("cloud_invalid")
        }
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        var queue: CloudTransferQueue? = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        if mode.contains("pause-upload") { target.held = true; target.heldOperation = "upload" }
        if mode.contains("pause-backup") { target.held = true; target.heldOperation = "rename" }
        let heldOriginal = root.appendingPathComponent("HeldOriginal")
        if mode == "move-source-substituted" { try fm.moveItem(at: original, to: heldOriginal); try fm.copyItem(at: heldOriginal, to: original) }
        var substitutedChild: URL?
        if mode == "move-target-substituted" {
            target.afterRename = {
                let child = destination.appendingPathComponent("Nested/Grüße.txt")
                if fm.fileExists(atPath: child.path) {
                    target.afterRename = nil; substitutedChild = child
                    try fm.moveItem(at: child, to: heldOriginal); try fm.copyItem(at: heldOriginal, to: child)
                }
            }
        }
        if mode == "move-target-substituted-after-retain" {
            target.afterList = {
                let child = destination.appendingPathComponent("Nested/Grüße.txt")
                if !fm.fileExists(atPath: original.path) && fm.fileExists(atPath: child.path) {
                    target.afterList = nil; substitutedChild = child
                    try fm.moveItem(at: child, to: heldOriginal); try fm.copyItem(at: heldOriginal, to: child)
                }
            }
        }
        let id = try queue!.enqueue(await adapter.request(checkpoint))
        if mode.contains("pause-") {
            try await NativeTreeReplacementQA.wait { !target.callbacks.isEmpty || queue!.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(!target.callbacks.isEmpty, "Local directory failed before selected pause")
            if mode.contains("pause-upload") {
                let progress = queue!.snapshot()[0].progress
                try NativeTreeReplacementQA.require(progress.phase == .uploading && progress.files == 0 && progress.fileTotal == 2 &&
                    progress.bytes == 0 && progress.total != nil,
                    "Held per-file upload must report uploading without advancing verified tree totals: " + mode)
            }
            try queue!.control(id, .pause); try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }
            target.held = false; queue = nil
            let writes = target.mutations.count, reads = target.listRequests
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].state == .paused &&
                target.mutations.count == writes && target.listRequests == reads && queue!.snapshot()[0].progress.total != nil,
                "Local tree reopen lost progress/paused identity or auto-started provider IO")
            try queue!.resume(id)
        }
        try await NativeTreeReplacementQA.wait { [.completed, .failed, .cancelled].contains(queue!.snapshot()[0].state) }
        if mode.contains("substituted") {
            let preserved: URL
            if mode == "move-target-substituted-after-retain" {
                guard case .upload(let upload) = checkpoint else { throw CloudConnection.failure("cloud_invalid") }
                let pending = try PendingLocalCloudMove.pending(root: PendingCloudUpload.folder(upload, root: roots.uploads).appendingPathComponent("move"))
                guard pending.count == 1, !fm.fileExists(atPath: original.path) else { throw CloudConnection.failure("cloud_invalid") }
                preserved = pending[0].recovery
            } else { preserved = original }
            let intact = try await RemoteContent.snapshotAsync(preserved)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && intact == content && (try queue!.result(id)) == nil,
                "Substituted source/target lost local source or fabricated success")
            if mode == "move-source-substituted" {
                try NativeTreeReplacementQA.require(target.mutations.isEmpty, "Changed local source started provider writes")
                try fm.removeItem(at: original); try fm.moveItem(at: heldOriginal, to: original)
            } else {
                guard let substitutedChild else { throw CloudConnection.failure("cloud_invalid") }
                try fm.removeItem(at: substitutedChild); try fm.moveItem(at: heldOriginal, to: substitutedChild)
            }
            try queue!.resume(id); try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        }
        try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Queued local directory did not complete: " + mode + " / " + String(describing: queue!.snapshot()[0].failure))
        guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_undo_unavailable") }
        let delivered = try await RemoteContent.snapshotAsync(destination)
        try NativeTreeReplacementQA.require(delivered == content && fm.fileExists(atPath: original.path) != moving &&
            undo.current.providerDirectoryIdentity != nil && (undo.localSourceRestore != nil) == moving,
            "Local directory transfer did not carry complete data and typed ownership")
        var history: CommanderHistoryStore? = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        try await adapter.commitCompleted(queue!, id: id) { receipt, operations in _ = try history!.acceptCloud(id: receipt, operations: operations) }
        history = nil
        let reopened = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        guard case .cloud(let saved) = try reopened.snapshot().history.last, let savedUndo = saved.undo else { throw CloudConnection.failure("cloud_undo_unavailable") }
        _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client())
        let restored = try await RemoteContent.snapshotAsync(original), oldTarget = replacing ? try await RemoteContent.snapshotAsync(destination) : nil
        try NativeTreeReplacementQA.require(restored == content && (replacing ? oldTarget == priorContent : !fm.fileExists(atPath: destination.path)),
            "Local source/destination Undo failed: " + mode)
        if mode.contains("replay") {
            if mode.contains("foreign") {
                guard let nonce = savedUndo.current.providerRetirement else { throw CloudConnection.failure("cloud_invalid") }
                let retired = target.root.appendingPathComponent(".OpenCommander-Undo-" + nonce.uuidString)
                let changed = mode.hasSuffix("child") ? retired.appendingPathComponent("Nested/Grüße.txt") : retired
                let held = root.appendingPathComponent("HeldUndoOriginal")
                let originalAccount = target.account, originalNamespace = target.storageNamespaceSeed
                if mode.hasSuffix("child") || mode.hasSuffix("root") {
                    try fm.moveItem(at: changed, to: held); try fm.copyItem(at: held, to: changed)
                } else if mode.hasSuffix("account") { target.account = "foreign-account" }
                else { target.storageNamespaceSeed = "foreign-namespace" }
                let writes = target.mutations.count
                var rejected = false
                do { _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client()) } catch { rejected = true }
                try NativeTreeReplacementQA.require(rejected && target.mutations.count == writes, "Foreign retired directory admitted by saved Undo nonce")
                if mode.hasSuffix("child") || mode.hasSuffix("root") {
                    try fm.removeItem(at: changed); try fm.moveItem(at: held, to: changed)
                }
                target.account = originalAccount; target.storageNamespaceSeed = originalNamespace
                let unchanged = try await RemoteContent.snapshotAsync(retired)
                try NativeTreeReplacementQA.require(unchanged == content, "Rejected replay changed retired data")
            }
            let writes = target.mutations.count
            _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client())
            try NativeTreeReplacementQA.require(target.mutations.count == writes, "Repeated generic directory Undo performed additional provider writes")
        }
        if keepingBoth {
            let kept = try await RemoteContent.snapshotAsync(oldDestination)
            try NativeTreeReplacementQA.require(kept == priorContent, "Keep Both modified the unrelated prior destination")
        }
        print("PASS local provider directory \(mode): aggregate progress, passive reopen, immutable local/source and provider-child proof, durable History and exact Undo; own fixture \(root.path)")
    }
}
