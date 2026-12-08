import Foundation
import Darwin

@MainActor enum NativeTreeReplacementQA {
    private struct Context: Codable { let clientID: String }
    static func child(_ root: URL) async throws {
        let prefix = "/private/tmp/OpenCommander-NativeTreeReplacement-"
        guard root.path.hasPrefix(prefix), UUID(uuidString: String(root.path.dropFirst(prefix.count))) != nil else { throw CloudConnection.failure("cloud_invalid") }
        let context: Context
        do {
            let store = try CommanderPrivateStore(root.appendingPathComponent("handoff"))
            guard let bytes = try store.read("intent.json", maximum: 4096) else { throw CloudConnection.failure("cloud_invalid") }
            context = try JSONDecoder().decode(Context.self, from: bytes)
        }
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history")), snapshot = try history.snapshot()
        guard snapshot.history.count == 1, case .cloud(let record) = snapshot.history[0], let undo = record.undo,
              OneDriveClient.validClientID(context.clientID), undo.endpoint == context.clientID,
              undo.kind == "replacement", undo.current.name == "Incoming", undo.previous?.id == "old",
              undo.current.folderRetirement != nil, undo.nativeReplacement != nil,
              record.source == root.appendingPathComponent("Incoming").path else { throw CloudConnection.failure("cloud_invalid") }
        let state = try GraphQueueState.reopen(root); GraphQueueProtocol.state = state
        state.failRenameName = "Incoming"; state.failRenameCount = 1; state.crashRename = "Incoming"; state.crashPhase = "rollback"
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let client = OneDriveClient(clientID: context.clientID, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        client.nativeUndoDirectory = root.appendingPathComponent("native-undo")
        _ = try await PersistentOnlineUndo.undo(undo, client: client)
        throw NSError(domain: "Child never reached expected committed rollback SIGKILL", code: 1)
    }
    static func require(_ value: @autoclosure () throws -> Bool, _ reason: String) throws {
        if try !value() { throw NSError(domain: reason, code: 1) }
    }
    static func wait(_ value: () -> Bool) async throws {
        for _ in 0..<3000 { if value() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        throw NSError(domain: "Native tree replacement timeout", code: 1)
    }
    static func run(only: [String]? = nil) async throws {
        for mode in only ?? ["copy", "move", "pause-upload", "old-file", "old-child-changed", "new-child-substituted", "lost-second-undo-reply", "undo-server-failure", "crash-after-rollback", "retirement-child-race", "cross-source-target-substituted", "cross-source-recovery-substituted", "cross-source-child-substituted", "cross-source-undo-child-substituted", "cross-source-undo-original-substituted", "cross-source-undo-version-changed"] {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeTreeReplacement-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = root.appendingPathComponent("Incoming")
            try fm.createDirectory(at: source.appendingPathComponent("Empty"), withIntermediateDirectories: true)
            let visibleBytes = Data("new visible Unicode Grüße".utf8), hiddenBytes = Data("new hidden".utf8)
            try visibleBytes.write(to: source.appendingPathComponent("New.txt"))
            try hiddenBytes.write(to: source.appendingPathComponent(".hidden.txt"))
            let incoming = try await RemoteContent.snapshotAsync(source), prior = Data("old destination".utf8)
            var state = GraphQueueState(); GraphQueueProtocol.state = state
            state.nodes["old"] = .init(id: "old", name: "Incoming", parent: "b")
            state.nodes["old-child"] = .init(id: "old-child", name: "Old.txt", parent: "old", data: prior)
            if mode == "old-file" { state.nodes["old"]!.data = prior; state.nodes.removeValue(forKey: "old-child") }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let id = UUID().uuidString
            let browser = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            browser.uploadSessionDirectory = root.appendingPathComponent("sessions")
            browser.nativeUndoDirectory = root.appendingPathComponent("native-undo")
            let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { id }, nativeBrowser: { _ in browser })
            var roots = CloudTransferCheckpoints.Roots(); roots.replacements = root.appendingPathComponent("replacements")
            let executor = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let previous = try await CommanderOnlineTools.contentSnapshot(browser, item: browser.metadata("old"))
            let moving = mode == "move"
            let job = try await PendingCloudReplacement.prepare(source, sourceLocation: source.path, existing: browser.metadata("old"), client: browser,
                parent: "b", moveOriginal: moving ? source : nil, moveDestination: moving ? "Owned:/Incoming" : nil,
                nativeTreePublication: true, root: roots.replacements)
            try require(CloudTransferCheckpoints.queueRecoveryEligible(.replacement(job), roots: roots, client: factory.client), "Typed directory replacement was not eligible for durable queue")
            if mode == "copy" {
                let encoded = try JSONEncoder().encode(job)
                var json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
                json.removeValue(forKey: "originalNativeVersion")
                let corrupt = try JSONDecoder().decode(PendingCloudReplacement.Job.self, from: JSONSerialization.data(withJSONObject: json))
                try require(!CloudTransferCheckpoints.queueRecoveryEligible(.replacement(corrupt), roots: roots, client: factory.client), "Missing old-tree proof selected automatic recovery")
                var refused = false
                do { _ = try await PendingCloudReplacement.resume(corrupt, client: browser, root: roots.replacements) } catch { refused = true }
                try require(refused && state.writes.isEmpty, "Direct recovery bypassed missing old-tree authority")
            }
            if mode == "pause-upload" { state.holdUploadNumber = 1 }
            let request = try await executor.request(.replacement(job)), queueRoot = root.appendingPathComponent("queue")
            var queue: CloudTransferQueue? = try .init(directory: queueRoot, recoverProgress: executor.recoverProgress, validateBindings: executor.validateBindings, execute: executor.execute)
            let queueID = try queue!.enqueue(request)
            if mode == "pause-upload" {
                try await wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
                try require(state.countHeld() > 0, "Tree replacement failed before pause")
                try queue!.control(queueID, .pause); try await wait { queue!.snapshot()[0].state == .paused }
                queue = nil; state.holdUploadNumber = nil
                queue = try .init(directory: queueRoot, recoverProgress: executor.recoverProgress, validateBindings: executor.validateBindings, execute: executor.execute)
                try require(queue!.snapshot()[0].state == .paused && queue!.snapshot()[0].id == queueID, "Tree replacement auto-started or changed job on reopen")
                try queue!.resume(queueID)
            }
            try await wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
            try require(queue!.snapshot()[0].state == .completed, "Typed directory replacement failed: " + String(describing: queue!.snapshot()[0].failure))
            let progress = queue!.snapshot()[0].progress, total = Int64(visibleBytes.count + hiddenBytes.count)
            try require(progress.bytes == total && progress.total == total && progress.files == 2 && progress.fileTotal == 2,
                "Nested directory replacement lost complete byte/file progress")
            guard case .cloud(let record) = try queue!.result(queueID)!.operations[0], let savedUndo = record.undo else { throw CloudConnection.failure("cloud_changed") }
            let undo = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(savedUndo))
            try require(undo.current.folderRetirement != nil && undo.nativeReplacement != nil && undo.previous?.id == "old", "Typed replacement lost either ownership proof")
            let actual = try await CommanderOnlineTools.contentSnapshot(browser, item: browser.metadata(undo.current.id))
            let retainedOld = try await CommanderOnlineTools.contentSnapshot(browser, item: browser.metadata("old"))
            try require(actual == incoming && retainedOld == previous && state.nodes["old"]?.name == job.recoveryName, "Replacement changed either set of bytes")
            try require(fm.fileExists(atPath: source.path) != moving, "Replacing directory move did not retain source after verified publication")
            var history: CommanderHistoryStore? = try .init(directory: root.appendingPathComponent("history"))
            try await executor.commitCompleted(queue!, id: queueID) { key, operations in _ = try history!.acceptCloud(id: key, operations: operations) }
            history = nil
            var reopenedHistory: CommanderHistoryStore? = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
            let savedHistory = try reopenedHistory!.snapshot(); reopenedHistory = nil
            guard case .cloud(let restoredRecord) = savedHistory.history.last, let restoredUndo = restoredRecord.undo else { throw CloudConnection.failure("cloud_changed") }
            try require(restoredUndo == undo && savedHistory.history.count == 1, "History reopen changed directory replacement proof")
            let independent = browser.independentTransferClient()
            if mode == "copy" {
                var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(restoredUndo)) as! [String: Any]
                var previous = json["previous"] as! [String: Any]; previous["id"] = "foreign-root"; json["previous"] = previous
                let corrupt = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONSerialization.data(withJSONObject: json))
                let count = state.writes.count; var refused = false
                do { _ = try await PersistentOnlineUndo.undo(corrupt, client: independent) } catch { refused = true }
                try require(refused && state.writes.count == count, "Changed History previous ID escaped its immutable proof")
            }
            if mode == "old-child-changed" || mode == "new-child-substituted" {
                var replaced: GraphQueueState.Node?
                if mode == "old-child-changed" { state.nodes["old-child"]!.version += 1 }
                else {
                    let node = state.nodes.values.first { $0.parent == undo.current.id && $0.data != nil }!
                    replaced = node; state.nodes[node.id]!.parent = "a"
                    state.nodes["foreign-child"] = .init(id: "foreign-child", name: node.name, parent: undo.current.id, data: node.data)
                }
                let writes = state.writes.count
                var refused = false
                do { _ = try await PersistentOnlineUndo.undo(restoredUndo, client: independent) } catch { refused = true }
                try require(refused && state.writes.count == writes && state.nodes["old-child"]?.data == prior, "Changed directory proof authorized Undo mutation")
                if mode == "old-child-changed" { state.nodes["old-child"]!.version -= 1 }
                else { state.nodes[replaced!.id] = replaced; state.nodes.removeValue(forKey: "foreign-child") }
            }
            if mode.hasPrefix("cross-source-") {
                // Exercise the shared online-source retention helper with a
                // typed native destination, independently of UI queue admission.
                state.nodes["cross-source"] = .init(id: "cross-source", name: "Source", parent: "a")
                for node in Array(state.nodes.values) where node.parent == undo.current.id {
                    var copy = node; copy.id = "source-" + node.id; copy.parent = "cross-source"
                    state.nodes[copy.id] = copy
                }
                let moveRoot = root.appendingPathComponent("online-source-move")
                let move = try await PendingOnlineMove.prepare(browser, item: browser.metadata("cross-source"), content: incoming,
                    uploaded: restoredUndo, sourceLocation: "Owned:/Source", destinationLocation: "Owned:/Incoming", root: moveRoot)
                if mode == "cross-source-recovery-substituted" {
                    var unproved = move; unproved.nativeSource = nil
                    let before = state.writes.count
                    var refused = false
                    do { _ = try await PendingOnlineMove.resume(unproved, client: browser.independentTransferClient(), targetClient: independent) } catch { refused = true }
                    try require(refused && state.writes.count == before, "Missing native source proof downgraded directory retention to name/content discovery")
                }
                let childParent = mode == "cross-source-child-substituted" ? "cross-source" : undo.current.id
                let child = state.nodes.values.first { $0.parent == childParent && $0.data != nil }!
                if mode == "cross-source-recovery-substituted" {
                    state.nodes["foreign-recovery-root"] = .init(id: "foreign-recovery-root", name: move.recoveryName, parent: "a")
                    for node in Array(state.nodes.values) where node.parent == "cross-source" {
                        var copy = node; copy.id = "foreign-recovery-" + node.id; copy.parent = "foreign-recovery-root"
                        state.nodes[copy.id] = copy
                    }
                } else {
                    state.nodes[child.id]!.parent = "a"
                    state.nodes["foreign-destination-child"] = .init(id: "foreign-destination-child", name: child.name, parent: childParent, data: child.data)
                }
                let count = state.writes.count
                var refused = false
                do { _ = try await PendingOnlineMove.resume(move, client: browser.independentTransferClient(), targetClient: independent) } catch { refused = true }
                try require(refused && state.writes.count == count && state.nodes["cross-source"]?.name == "Source",
                    "Same-byte substituted source/destination identity authorized online source retention: " + mode)
                if mode == "cross-source-recovery-substituted" {
                    for key in Array(state.nodes.keys) where key.hasPrefix("foreign-recovery-") { state.nodes.removeValue(forKey: key) }
                } else { state.nodes[child.id] = child; state.nodes.removeValue(forKey: "foreign-destination-child") }
                let reopened = try PendingOnlineMove.pending(root: moveRoot)
                try require(reopened.count == 1, "Online source intent was lost after refused destination")
                let retained = try await PendingOnlineMove.resume(reopened[0], client: browser.independentTransferClient(), targetClient: independent)
                try require(state.nodes["cross-source"]?.name == move.recoveryName && retained.current.folderRetirement != nil && retained.nativeReplacement != nil,
                    "Online source move lost the retained source or either destination proof")
                var sourceHistory: CommanderHistoryStore? = try .init(directory: root.appendingPathComponent("source-history"))
                _ = try sourceHistory!.acceptCloud(id: move.id, operations: [.cloud(record: .init(action: "Move", source: "Owned:/Source", destination: "Owned:/Incoming", undo: retained))])
                sourceHistory = nil
                let sourceSaved = try CommanderHistoryStore(directory: root.appendingPathComponent("source-history")).snapshot()
                guard case .cloud(let savedRecord) = sourceSaved.history[0], let sourceUndo = savedRecord.undo else { throw CloudConnection.failure("cloud_invalid") }
                try require(sourceUndo == retained && sourceUndo.sourceRestore?.recovery.sourceIdentity != nil, "Source Undo proof missing or changed after History reopen")
                if mode == "cross-source-undo-child-substituted" {
                    for damage in ["missing", "pointer", "format", "digest"] {
                        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sourceUndo)) as! [String: Any]
                        var restore = json["sourceRestore"] as! [String: Any]
                        var recovery = restore["recovery"] as! [String: Any]
                        var proof = recovery["sourceIdentity"] as! [String: Any]
                        switch damage {
                        case "missing": recovery.removeValue(forKey: "sourceIdentity")
                        case "pointer": recovery["id"] = "foreign-source-pointer"
                        case "format": proof["version"] = 2
                        default: proof["childVersionsSHA256"] = Data(repeating: 0, count: 32).base64EncodedString()
                        }
                        if damage != "missing" { recovery["sourceIdentity"] = proof }
                        restore["recovery"] = recovery; json["sourceRestore"] = restore
                        let before = state.writes.count
                        var refused = false
                        do {
                            let damaged = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONSerialization.data(withJSONObject: json))
                            _ = try await PersistentOnlineUndo.undo(damaged, client: browser.independentTransferClient(), sourceClient: browser.independentTransferClient())
                        } catch { refused = true }
                        try require(refused && state.writes.count == before, "Damaged source History proof authorized mutation: " + damage)
                    }
                }
                if mode.hasPrefix("cross-source-undo-") {
                    let savedNodes = state.nodes
                    if mode == "cross-source-undo-child-substituted" {
                        let node = state.nodes.values.first { $0.parent == "cross-source" && $0.data != nil }!
                        state.nodes[node.id]!.parent = "a"
                        state.nodes["foreign-undo-source-child"] = .init(id: "foreign-undo-source-child", name: node.name, parent: "cross-source", data: node.data)
                    } else if mode == "cross-source-undo-original-substituted" {
                        state.nodes["foreign-original-source"] = .init(id: "foreign-original-source", name: "Source", parent: "a")
                        for node in Array(state.nodes.values) where node.parent == "cross-source" {
                            var copy = node; copy.id = "foreign-original-" + node.id; copy.parent = "foreign-original-source"; state.nodes[copy.id] = copy
                        }
                    } else { state.nodes["cross-source"]!.version += 1 }
                    let before = state.writes.count
                    var refused = false
                    do { _ = try await PersistentOnlineUndo.undo(sourceUndo, client: browser.independentTransferClient(), sourceClient: browser.independentTransferClient()) } catch { refused = true }
                    try require(refused && state.writes.count == before && state.nodes["cross-source"]?.name == move.recoveryName,
                        "Changed source authority allowed source/target Undo mutation: " + mode)
                    state.nodes = savedNodes
                }
                _ = try await PersistentOnlineUndo.undo(sourceUndo, client: browser.independentTransferClient(), sourceClient: browser.independentTransferClient())
                let afterSourceUndo = state.writes.count
                _ = try await PersistentOnlineUndo.undo(sourceUndo, client: browser.independentTransferClient(), sourceClient: browser.independentTransferClient())
                try require(state.writes.count == afterSourceUndo, "Reopened source/target Undo repeated provider mutations")
                let restoredOnlineSource = try await CommanderOnlineTools.contentSnapshot(browser, item: browser.metadata("cross-source"))
                try require(state.nodes["cross-source"]?.name == "Source" && restoredOnlineSource == incoming,
                    "Two-sided online source Undo did not restore exact source bytes")
            } else if mode == "retirement-child-race" {
                state.addChildDuringRetirement = true
                var refused = false
                do { _ = try await PersistentOnlineUndo.undo(restoredUndo, client: independent) } catch { refused = true }
                try require(refused && state.nodes[undo.current.id]?.name == undo.current.name &&
                    state.nodes["late-undo-child"]?.data == Data("concurrent child must survive".utf8) &&
                    state.nodes["old"]?.name == job.recoveryName && !state.writes.contains("delete"),
                    "Retirement race lost concurrent data or failed to restore new folder name")
                let count = state.writes.count
                refused = false
                do { _ = try await PersistentOnlineUndo.undo(restoredUndo, client: browser.independentTransferClient()) } catch { refused = true }
                try require(refused && state.writes.count == count, "Retry accepted the still-modified retirement tree")
                // Model the external actor withdrawing only its own concurrent
                // child. The original saved descendant IDs/versions remain exact.
                state.nodes.removeValue(forKey: "late-undo-child")
                _ = try await PersistentOnlineUndo.undo(restoredUndo, client: browser.independentTransferClient())
            } else if mode == "crash-after-rollback" {
                do {
                    let store = try CommanderPrivateStore(root.appendingPathComponent("handoff"))
                    try store.write(JSONEncoder().encode(Context(clientID: id)), name: "intent.json", maximum: 4096)
                    state.providerStore = try CommanderPrivateStore(root.appendingPathComponent("provider"))
                    try state.persist(); state.providerStore = nil
                }
                let writes = state.writes.count
                let process = Process(); process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                process.arguments = ["--native-tree-replacement-child", root.path, "rollback"]
                try process.run()
                for _ in 0..<1200 { if !process.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit(); throw NSError(domain: "Replacement child timeout", code: 1) }
                process.waitUntilExit()
                try require(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL, "Replacement child did not reach exact rollback kill boundary")
                state = try GraphQueueState.reopen(root); GraphQueueProtocol.state = state
                try require(try state.providerStore!.read("rollback-committed.txt", maximum: 100) == Data("rollback".utf8), "Rollback marker not durable")
                try require(state.writes.count == writes + 2 && state.nodes[undo.current.id]?.name == undo.current.name && state.nodes["old"]?.name == job.recoveryName, "Rollback crash lost either side or repeated mutation")
                let folder = browser.nativeUndoDirectory!.appendingPathComponent(undo.current.folderRetirement!.nonce.uuidString)
                let savedRollback: Data
                do {
                    let store = try CommanderPrivateStore(folder)
                    savedRollback = try store.read("rollback-v1.json", maximum: 8192)!
                    var json = try JSONSerialization.jsonObject(with: savedRollback) as! [String: Any]
                    try require(json["returnedVersion"] == nil, "SIGKILL did not precede local rollback confirmation")
                    json["identity"] = Data(repeating: 0, count: 32).base64EncodedString()
                    try store.write(JSONSerialization.data(withJSONObject: json), name: "rollback-v1.json", maximum: 8192)
                }
                let beforeRefusal = state.writes.count
                var refused = false
                do { _ = try await PersistentOnlineUndo.undo(restoredUndo, client: browser.independentTransferClient()) } catch { refused = true }
                try require(refused && state.writes.count == beforeRefusal, "Substituted rollback identity granted mutation authority")
                do { try CommanderPrivateStore(folder).write(savedRollback, name: "rollback-v1.json", maximum: 8192) }
                _ = try await PersistentOnlineUndo.undo(restoredUndo, client: browser.independentTransferClient())
            } else if mode == "undo-server-failure" {
                state.failRenameName = undo.current.name; state.failRenameCount = 1
                var refused = false
                do { _ = try await PersistentOnlineUndo.undo(restoredUndo, client: independent) } catch { refused = true }
                try require(refused && state.nodes[undo.current.id]?.name == undo.current.name && state.nodes["old"]?.name == job.recoveryName,
                    "Failed second Undo rename did not roll back the exact new folder")
                print("MEASURE native replacement Undo500: own rollback retained new root, old backup and source; retry uses reopened History proof")
                _ = try await PersistentOnlineUndo.undo(restoredUndo, client: browser.independentTransferClient())
            } else if mode == "lost-second-undo-reply" {
                state.heldRenameName = undo.current.name
                let task = Task { try await PersistentOnlineUndo.undo(restoredUndo, client: independent) }
                try await wait { state.countHeld() > 0 }
                let concurrentWrites = state.writes.count
                var refused = false
                do { _ = try await PersistentOnlineUndo.undo(restoredUndo, client: browser.independentTransferClient()) } catch { refused = true }
                try require(refused && state.writes.count == concurrentWrites, "Concurrent duplicate Undo bypassed per-intent exclusion")
                task.cancel(); do { _ = try await task.value } catch { }
                state.heldRenameName = nil
                let count = state.writes.count
                _ = try await PersistentOnlineUndo.undo(restoredUndo, client: browser.independentTransferClient())
                try require(state.writes.count == count, "Lost two-sided Undo completion replayed a mutation")
            } else { _ = try await PersistentOnlineUndo.undo(restoredUndo, client: independent) }
            let old = try await CommanderOnlineTools.contentSnapshot(browser, item: browser.metadata("old"))
            let new = try await CommanderOnlineTools.contentSnapshot(browser, item: browser.metadata(undo.current.id))
            let restoredSource = try await RemoteContent.snapshotAsync(source)
            try require(old == previous && new == incoming && restoredSource == incoming && state.nodes["old"]?.name == "Incoming" && state.nodes[undo.current.id]?.name == undo.current.folderRetirement?.name && !state.writes.contains("delete"), "Two-sided directory Undo lost bytes, names or local source")
            let count = state.writes.count
            _ = try await PersistentOnlineUndo.undo(restoredUndo, client: browser.independentTransferClient())
            try require(state.writes.count == count, "Completed directory replacement Undo replayed mutations")
            print("PASS native typed tree replacement \(mode): actual SDK/factory/queue, exact old/new/source, durable History and two-sided idempotent Undo, no DELETE; own fixture \(root.path)")
        }
    }
}
