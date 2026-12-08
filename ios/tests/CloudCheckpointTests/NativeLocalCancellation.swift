import Foundation

@MainActor enum NativeLocalCancelQA {
    static func run() async throws {
        let fm = FileManager.default
        for tree in [false, true] {
        for replacing in [false, true] {
        for mode in ["upload", "retained", "foreign-retained", "foreign-target", "published", "copy-published", "copy-upload", "foreign-published", "copy-foreign-published"] where tree || (!mode.hasPrefix("copy-") && mode != "foreign-published") {
            let moving = !mode.hasPrefix("copy-"), published = mode.contains("published"), early = mode == "upload" || mode == "copy-upload"
            let retained = !published && !early, partial = tree && replacing && early
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeLocalCancel-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let name = tree ? "Owned" : "Owned.txt", original = root.appendingPathComponent(tree ? "Owned" : "Owned.txt")
            let bytes = Data("local native-target Grüße".utf8), oldBytes = Data("original native destination".utf8)
            if tree {
                try fm.createDirectory(at: original.appendingPathComponent("Empty"), withIntermediateDirectories: true)
                try bytes.write(to: original.appendingPathComponent("Grüße.txt"))
                try Data("hidden".utf8).write(to: original.appendingPathComponent(".hidden"))
            } else { try bytes.write(to: original) }
            let content = try await RemoteContent.snapshotAsync(original)
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            if replacing {
                state.nodes["old"] = .init(id: "old", name: name, parent: "b", data: tree ? nil : oldBytes)
                if tree { state.nodes["old-child"] = .init(id: "old-child", name: "Old.txt", parent: "old", data: oldBytes) }
            }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            client.nativeUndoDirectory = root.appendingPathComponent("NativeUndo")
            let oldContent = replacing ? try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata("old")) : nil
            var roots = CloudTransferCheckpoints.Roots(); roots.uploads = root.appendingPathComponent("Uploads"); roots.replacements = root.appendingPathComponent("Replacements")
            let checkpoint: CloudTransferCheckpoints.Checkpoint, moves: URL, uploadFolder: URL
            if replacing {
                let job = try await PendingCloudReplacement.prepare(original, sourceLocation: original.path, existing: client.metadata("old"), client: client,
                    parent: "b", moveOriginal: moving ? original : nil, moveDestination: moving ? "OwnedNative:/" + name : nil, nativeTreePublication: tree, root: roots.replacements)
                checkpoint = .replacement(job); moves = PendingCloudReplacement.folder(job, root: roots.replacements).appendingPathComponent("move")
                uploadFolder = PendingCloudUpload.folder(job.upload, root: moves.deletingLastPathComponent().appendingPathComponent("upload"))
            } else {
                let job = try await PendingCloudUpload.prepare(original, source: original.path, client: client, parent: "b", account: client.accountIdentity(),
                    moveOriginal: moving ? original : nil, moveDestination: moving ? "OwnedNative:/" + name : nil, nativeTreePublication: tree, root: roots.uploads)
                checkpoint = .upload(job); uploadFolder = PendingCloudUpload.folder(job, root: roots.uploads)
                moves = uploadFolder.appendingPathComponent("move")
            }
            let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { client.clientID }, nativeBrowser: { _ in client })
            let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let request = try await adapter.request(checkpoint)
            state.holdUpload = early; state.holdReadsAfterLocalRetention = retained ? root : nil
            state.heldRenameName = tree && published ? name : nil
            state.holdReadsAfterUploadReceipt = !tree && published ? uploadFolder.appendingPathComponent("receipt.json") : nil
            var queue: CloudTransferQueue? = try .init(directory: root.appendingPathComponent("Queue"), reconcileCancellation: adapter.reconcileCancellation,
                validateBindings: adapter.validateBindings, execute: adapter.execute)
            let id = try queue!.enqueue(request)
            try await NativeTreeReplacementQA.wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state != .failed, "Native local-source Cancel failed before boundary: " + String(describing: queue!.snapshot()[0].failure))
            let move = try PendingLocalCloudMove.pending(root: moves).first
            if retained { try NativeTreeReplacementQA.require(move != nil && !SafeFileOperations.exists(original), "Native local-source Cancel missed retention") }
            if !tree && published {
                try NativeTreeReplacementQA.require(fm.fileExists(atPath: uploadFolder.appendingPathComponent("receipt.json").path) &&
                    Data(contentsOf: original) == bytes, "Native flat-file Cancel missed verified publication before source retention")
            }
            let nodes = state.lock.withLock { state.nodes }, held = root.appendingPathComponent("HeldOriginal")
            if mode == "foreign-retained" { try fm.moveItem(at: move!.recovery, to: held); try fm.copyItem(at: held, to: move!.recovery) }
            if mode == "foreign-target" {
                let owned = move!.uploaded.current.id
                state.lock.withLock {
                    state.nodes[owned]!.parent = "a"; state.nodes[owned]!.version += 1
                    var foreign = nodes[owned]!; foreign.id = "foreign-root"; state.nodes[foreign.id] = foreign
                    if tree {
                        for node in nodes.values where node.parent == owned {
                            var child = node; child.id = "foreign-" + node.id; child.parent = foreign.id; state.nodes[child.id] = child
                        }
                    }
                }
            }
            if mode.contains("foreign-published") {
                state.lock.withLock {
                    let originalChild = state.nodes.values.first { $0.data == bytes }!
                    var clone = originalChild; clone.id = "foreign-same-byte-child"
                    state.nodes.removeValue(forKey: originalChild.id); state.nodes[clone.id] = clone
                }
            }
            let writes = state.writes.count
            state.lock.withLock {
                state.holdUpload = false; state.holdReadsAfterLocalRetention = nil
                state.heldRenameName = nil; state.holdReadsAfterUploadReceipt = nil
            }
            try queue!.control(id, .cancel)
            try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
            try NativeTreeReplacementQA.require(state.writes.count == writes, "Native local-source Cancel reconciliation wrote to provider")
            if early && !tree {
                let snapshot = queue!.snapshot()[0], backup = state.lock.withLock { state.nodes["old"] }
                let visible = state.lock.withLock { state.nodes.values.first { $0.name == name && $0.parent == "b" } }
                let actual = try await RemoteContent.snapshotAsync(original)
                try NativeTreeReplacementQA.require(snapshot.state == .failed && snapshot.cancellationRecoveryRequired == true &&
                    snapshot.holdsReservation && !snapshot.canForget && (try queue!.result(id)) == nil &&
                    visible?.data == bytes && actual == content &&
                    (!replacing || (backup?.name.hasPrefix(".OpenCommander-Replaced-") == true && backup?.data == oldBytes)),
                    "Unacknowledged native upload Cancel lost recovery authority or fabricated completion")
            } else if early && !partial {
                let actual = try await RemoteContent.snapshotAsync(original)
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .cancelled && (try queue!.result(id)) == nil && actual == content,
                    "Early native local-source Cancel changed source or fabricated success")
            } else {
                if mode.contains("foreign-") || partial {
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true &&
                        queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget && (try queue!.result(id)) == nil,
                        "Native local-source Cancel accepted foreign source/target or discarded recovery: " + mode)
                    queue = nil; let reads = state.graphRequests
                    queue = try .init(directory: root.appendingPathComponent("Queue"), reconcileCancellation: adapter.reconcileCancellation,
                        validateBindings: adapter.validateBindings, execute: adapter.execute)
                    try NativeTreeReplacementQA.require(state.graphRequests == reads && queue!.snapshot()[0].cancellationRecoveryRequired == true,
                        "Native local-source recovery lost marker or auto-contacted provider")
                    if mode == "foreign-retained" { try fm.removeItem(at: move!.recovery); try fm.moveItem(at: held, to: move!.recovery) }
                    if mode == "foreign-target" || mode.contains("foreign-published") { state.lock.withLock { state.nodes = nodes } }
                    try queue!.resume(id)
                    try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
                }
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed && (partial || state.writes.count == writes),
                    "Native local-source Cancel lost completion or repeated transfer")
                guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_invalid") }
                let committedMove = moving && (retained || partial || mode == "foreign-published")
                try NativeTreeReplacementQA.require(record.actionKey == (committedMove ? "move" : "copy") && (undo.localSourceRestore != nil) == committedMove && SafeFileOperations.exists(original) != committedMove, "Native local Cancel fabricated source retention")
                do {
                    let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
                    try await adapter.commitCompleted(queue!, id: id) { receipt, operations in _ = try history.acceptCloud(id: receipt, operations: operations) }
                }
                let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
                try NativeTreeReplacementQA.require(try history.snapshot().history.count == 1, "Native local Cancel lost/doubled History")
                guard case .cloud(let saved) = try history.snapshot().history.last, let savedUndo = saved.undo else { throw CloudConnection.failure("cloud_invalid") }
                _ = try await PersistentOnlineUndo.undo(savedUndo, client: client.independentTransferClient())
                let restored = try await RemoteContent.snapshotAsync(original)
                try NativeTreeReplacementQA.require(restored == content, "Native local-source Undo lost complete original")
                let listing = try await client.children(of: "b")
                if replacing {
                    guard let old = listing.first(where: { $0.name == name }) else { throw CloudConnection.failure("cloud_undo_changed") }
                    let restoredOld = try await CommanderOnlineTools.contentSnapshot(client, item: old)
                    try NativeTreeReplacementQA.require(old.id == "old" && restoredOld == oldContent, "Native local-source Undo lost exact previous destination")
                } else { try NativeTreeReplacementQA.require(!listing.contains { $0.name == name }, "Native local-source Undo left published target") }
            }
            print("PASS native local-source Cancel \(mode): tree=\(tree), replacing=\(replacing), actual SDK/factory/queue, exact local/native proof and two-sided Undo; own fixture \(root.path)")
        }
        }
        }
    }
}
