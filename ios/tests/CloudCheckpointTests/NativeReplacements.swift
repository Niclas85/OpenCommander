import Foundation

/// Identity boundaries for replacement recovery, using the actual native SDK.
/// All credentials, HTTPS responses and files are isolated test fixtures.
@MainActor enum NativeReplacementQA {
    static func crossFileCancellation() async throws {
        let fm = FileManager.default
        for mode in ["backup-only", "unacknowledged-upload", "committed", "foreign", "hidden", "foreign-without-replacement"] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeReplacement-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = try Backend(root.appendingPathComponent("Source"))
            let name = "Proof.txt", incoming = Data("owned new cloud content".utf8), prior = Data("owned old OneDrive content".utf8)
            let original = source.root.appendingPathComponent(name)
            try incoming.write(to: original)
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            let replacing = mode != "foreign-without-replacement"
            let changesListing = ["foreign", "hidden", "foreign-without-replacement"].contains(mode)
            if replacing { state.nodes["original"] = .init(id: "original", name: name, parent: "b", data: prior) }
            let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
            let target = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            target.nativeUndoDirectory = root.appendingPathComponent("NativeUndo")
            let sourceClient = source.client()
            guard let item = try await sourceClient.children(of: nil).first else { throw CloudConnection.failure("cloud_changed") }
            var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
            let job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: target, parent: "b", name: name,
                sourceLocation: "OwnedSource:/" + name, destinationLocation: "OwnedTarget:/Reports/" + name,
                replacing: replacing ? target.metadata("original") : nil, root: roots.crossMoves)
            let factory = CommanderTransferClientFactory(clouds: { [source.profile] }, remotes: { [] }, nativeID: { target.clientID },
                cloudBrowser: { _ in source.client() }, nativeBrowser: { _ in target })
            var queue: CloudTransferQueue?, id: UUID?, cancelError: Error?, writesAtCancel: [String]?
            var publishedID: String?
            let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations, crossCheckpoint: { point in
                guard point == "source-verifying", writesAtCancel == nil, let queue, let id else { return }
                if changesListing {
                    publishedID = state.lock.withLock {
                        guard let owned = state.nodes.values.first(where: { $0.name == name && $0.parent == "b" }) else { return nil }
                        state.nodes[owned.id]!.name = "Owned elsewhere.txt"
                        if mode != "hidden" {
                            state.nodes["foreign"] = .init(id: "foreign", name: name, parent: "b", data: incoming)
                        }
                        return owned.id
                    }
                }
                writesAtCancel = state.lock.withLock { state.writes }
                do { try queue.control(id, .cancel) } catch { cancelError = error }
            })
            let request = try await adapter.request(.crossMove(job))
            if mode == "backup-only" {
                state.lock.withLock { state.holdReplacementBackupRename = true }
            } else if mode == "unacknowledged-upload" { state.lock.withLock { state.holdUpload = true } }
            func openQueue() throws -> CloudTransferQueue {
                try .init(directory: root.appendingPathComponent("Queue"), reconcileCancellation: adapter.reconcileCancellation,
                    validateBindings: adapter.validateBindings, execute: adapter.execute)
            }
            queue = try openQueue()
            defer { queue = nil }
            let jobID = try queue!.enqueue(request); id = jobID
            if mode == "backup-only" || mode == "unacknowledged-upload" {
                try await NativeTreeReplacementQA.wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
                try NativeTreeReplacementQA.require(state.countHeld() > 0, "Native target never reached the intended cancellation boundary")
                writesAtCancel = state.lock.withLock { state.writes }
                try queue!.control(jobID, .cancel)
            }
            try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
            try NativeTreeReplacementQA.require(cancelError == nil && writesAtCancel == state.lock.withLock { state.writes } &&
                source.mutations.isEmpty && Data(contentsOf: original) == incoming,
                "Native target cancellation repeated a write or changed the original source")
            if mode == "committed" {
                guard queue!.snapshot()[0].state == .completed, case .cloud(let record) = try queue!.result(jobID)?.operations.first,
                      record.actionKey == "copy", let undo = record.undo, undo.kind == "replacement", undo.previous?.id == "original" else {
                    throw NSError(domain: "Missing OneDrive target recovery receipt", code: 1)
                }
                do {
                    let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
                    try await adapter.commitCompleted(queue!, id: jobID) { id, operations in
                        _ = try history.acceptCloud(id: id, operations: operations)
                    }
                }
                let reopened = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
                guard case .cloud(let saved) = try reopened.snapshot().history.first, let persisted = saved.undo, persisted == undo else {
                    throw CloudConnection.failure("cloud_changed")
                }
                _ = try await PersistentOnlineUndo.undo(persisted, client: target)
                try NativeTreeReplacementQA.require(state.nodes["original"]?.name == name && state.nodes["original"]?.data == prior &&
                    Data(contentsOf: original) == incoming, "OneDrive Undo did not restore the exact old target")
            } else if changesListing {
                guard let publishedID else { throw CloudConnection.failure("cloud_changed") }
                let failed = queue!.snapshot()[0]
                try NativeTreeReplacementQA.require(failed.state == .failed && failed.holdsReservation && !failed.canForget &&
                    (try queue!.result(jobID)) == nil && (mode == "hidden" || state.nodes["foreign"]?.data == incoming),
                    "Unverified OneDrive listing was treated as a completed transfer")
                let writes = state.lock.withLock { state.writes }
                queue = nil
                queue = try openQueue()
                let pendingCancellation = queue!.snapshot()[0].coldCancellationRecovery == true
                // Restore the original provider response for the acknowledged ID and revision.
                state.lock.withLock {
                    state.nodes["foreign"] = nil
                    state.nodes[publishedID]!.name = name
                }
                try queue!.resume(jobID)
                try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
                let result = try queue!.result(jobID)
                let action = result?.operations.compactMap { operation -> String? in
                    guard case .cloud(let record) = operation else { return nil }
                    return record.actionKey
                }.first
                let sourceVisible = fm.fileExists(atPath: original.path)
                try NativeTreeReplacementQA.require(pendingCancellation && action == "copy" && sourceVisible && source.mutations.isEmpty &&
                    state.lock.withLock { state.writes } == writes,
                    "OneDrive \(mode) reopened Cancel: cancellation saved=\(pendingCancellation), action=\(action ?? "none"), source visible=\(sourceVisible)")
                guard case .cloud(let record) = result?.operations.first, let undo = record.undo,
                      undo.current.id == publishedID, undo.kind == (replacing ? "replacement" : "remove") else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                try await adapter.commitCompleted(queue!, id: jobID) { id, operations in
                    let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
                    _ = try history.acceptCloud(id: id, operations: operations)
                }
                let reopened = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
                guard case .cloud(let saved) = try reopened.snapshot().history.first, saved.undo == undo else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                _ = try await PersistentOnlineUndo.undo(undo, client: target)
                if replacing {
                    try NativeTreeReplacementQA.require(state.nodes["original"]?.name == name && state.nodes["original"]?.data == prior &&
                        state.nodes[publishedID]?.name.hasPrefix(".OpenCommander-Undo-") == true && state.nodes[publishedID]?.data == incoming,
                        "Undo did not restore the original OneDrive file and preserve the replacement under its recovery name")
                } else {
                    try NativeTreeReplacementQA.require(!state.nodes.values.contains { $0.name == name && $0.parent == "b" },
                        "Undo did not restore the empty OneDrive target")
                }
                try NativeTreeReplacementQA.require(Data(contentsOf: original) == incoming, "Undo changed the source content")
                print("PASS OneDrive \(mode) reopened Cancel verified the public destination and exact Undo recovery")
            } else {
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].holdsReservation &&
                    !queue!.snapshot()[0].canForget && (try queue!.result(jobID)) == nil &&
                    state.nodes["original"]?.name.hasPrefix(".OpenCommander-Replaced-") == true && state.nodes["original"]?.data == prior,
                    "Unverified OneDrive target lost its backup, reservation, or was treated as committed")
                if mode == "unacknowledged-upload" {
                    let writes = state.lock.withLock { state.writes }
                    try queue!.resume(jobID)
                    try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && (try queue!.result(jobID)) == nil &&
                        state.lock.withLock { state.writes } == writes && source.mutations.isEmpty && state.nodes["original"]?.data == prior,
                        "Explicit retry adopted an unproved OneDrive file or changed either provider")
                }
            }
            print("PASS OneDrive target file Cancel \(mode): exact source and backup, no repeated remote write, proof-gated History and Undo; own fixture \(root.path)")
        }
    }
    static func run() async throws {
        try await FlatMoveRetirementQA.run()
        var failures: [String] = []
        for mode in ["valid-backup", "identical-incoming", "identical-foreign-target", "legacy-valid-backup", "foreign-same-byte-backup", "folder-valid-backup", "folder-foreign-same-byte-child", "authority-changed-before-upload", "version-changed-after-proof"] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeReplacement-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            let prior = Data("owned previous destination".utf8)
            let incoming = mode.hasPrefix("identical-") ? prior : Data("owned incoming replacement".utf8)
            state.nodes["original"] = .init(id: "original", name: "Proof.txt", parent: "b", data: prior)
            let folder = mode.hasPrefix("folder-")
            if folder {
                state.nodes["original"]!.data = nil
                state.nodes["original-child"] = .init(id: "original-child", name: "Old.txt", parent: "original", data: prior)
            }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            let source = root.appendingPathComponent("Proof.txt"); try incoming.write(to: source)
            let journals = root.appendingPathComponent("replacements")
            let job = try await PendingCloudReplacement.prepare(source, sourceLocation: source.path,
                existing: client.metadata("original"), client: client, parent: "b", root: journals)
            // Reconstruct the exact lost-reply/restart boundary after the old
            // destination was renamed. No fresh name/content may replace its ID.
            state.lock.withLock {
                state.nodes["original"]!.name = job.recoveryName; state.nodes["original"]!.version += 1
                if mode == "foreign-same-byte-backup" {
                    state.nodes["original"]!.name = "Original retained elsewhere.txt"
                    state.nodes["foreign"] = .init(id: "foreign", name: job.recoveryName, parent: "b", data: prior)
                }
                if mode == "folder-foreign-same-byte-child" {
                    state.nodes["original-child"]!.parent = "a"
                    state.nodes["foreign-child"] = .init(id: "foreign-child", name: "Old.txt", parent: "original", data: prior)
                }
            }
            if mode == "legacy-valid-backup" {
                let store = try CommanderPrivateStore(PendingCloudReplacement.folder(job, root: journals))
                var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as! [String: Any]
                json.removeValue(forKey: "originalNativeVersion")
                try store.write(JSONSerialization.data(withJSONObject: json), name: "job.json", maximum: 32 * 1024 * 1024)
            }
            let reopened = try PendingCloudReplacement.pending(root: journals)
            guard reopened.count == 1, reopened[0].id == job.id else { throw CloudConnection.failure("cloud_changed") }
            var result: CommanderOnlineTools.Replacement?
            let valid = ["valid-backup", "identical-incoming", "identical-foreign-target", "legacy-valid-backup", "folder-valid-backup"].contains(mode)
            if mode == "version-changed-after-proof" {
                do {
                    _ = try await PendingCloudReplacement.resume(reopened[0], client: client, root: journals, validateAuthority: { throw CloudConnection.failure("cloud_changed") })
                    throw NSError(domain: "Authority boundary ignored", code: 1)
                } catch { }
                let proof = PendingCloudReplacement.folder(job, root: journals).appendingPathComponent("native-backup-v1.json")
                guard FileManager.default.fileExists(atPath: proof.path), state.writes.isEmpty else { throw CloudConnection.failure("cloud_changed") }
                state.nodes["original"]!.version += 1
            }
            do {
                result = try await PendingCloudReplacement.resume(reopened[0], client: client, root: journals, validateAuthority: {
                    if mode == "authority-changed-before-upload" { throw CloudConnection.failure("cloud_changed") }
                })
            } catch { if valid { throw error } }
            guard try Data(contentsOf: source) == incoming else { throw CloudConnection.failure("cloud_changed") }
            if valid {
                guard let result, result.previous.id == "original", result.previousContent == job.originalContent,
                      state.nodes[result.replacement.id]?.data == incoming else { throw CloudConnection.failure("cloud_changed") }
                let account = try await client.accountIdentity()
                let undo = try PersistentOnlineUndo.replacement(client, record: result, account: account)
                if mode == "identical-foreign-target" {
                    state.nodes[result.replacement.id]!.name = "Owned result elsewhere.txt"
                    state.nodes["foreign-target"] = .init(id: "foreign-target", name: "Proof.txt", parent: "b", data: prior)
                    let writes = state.writes.count
                    var refused = false
                    do { _ = try await PersistentOnlineUndo.undo(undo, client: client) } catch { refused = true }
                    guard refused, state.writes.count == writes,
                          state.nodes["foreign-target"]?.data == prior,
                          state.nodes["original"]?.name == job.recoveryName else { throw CloudConnection.failure("cloud_changed") }
                    state.nodes.removeValue(forKey: "foreign-target")
                    state.nodes[result.replacement.id]!.name = "Proof.txt"
                }
                _ = try await PersistentOnlineUndo.undo(undo, client: client)
                let restored = try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata("original"))
                guard state.nodes["original"]?.name == "Proof.txt", restored == job.originalContent else { throw CloudConnection.failure("cloud_changed") }
                if mode == "identical-incoming" {
                    let writes = state.writes.count
                    _ = try await PersistentOnlineUndo.undo(undo, client: client)
                    guard state.writes.count == writes else { throw CloudConnection.failure("cloud_changed") }
                }
                print("PASS native replacement \(mode): reopens same exact backup ID, replaces exact bytes and restores original through Undo; own fixture \(root.path)")
            } else {
                let retained = folder ? state.nodes["original-child"]?.data : state.nodes["original"]?.data
                let foreign = mode == "foreign-same-byte-backup" ? state.nodes["foreign"]?.data : mode == "folder-foreign-same-byte-child" ? state.nodes["foreign-child"]?.data : prior
                let refused = result == nil && state.writes.isEmpty && foreign == prior && retained == prior
                if !refused { failures.append(mode); print("MEASURE native replacement foreignBackupAdopted=\(result?.previous.id == "foreign") providerWrites=\(state.writes.count)") }
                else { print("PASS native replacement \(mode): refuses before mutation; source, original, foreign data and saved job retained; own fixture \(root.path)") }
            }
        }
        guard failures.isEmpty else { throw NSError(domain: "Foreign backup acquired replacement ownership: " + failures.joined(separator: ","), code: 1) }
    }
}
