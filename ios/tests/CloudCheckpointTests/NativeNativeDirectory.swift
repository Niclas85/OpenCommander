import Foundation
import Darwin

@MainActor enum NativeNativeDirectoryQA {
    private struct Context: Codable { let nativeID: String }
    static func child(_ root: URL) async throws {
        let prefix = "OpenCommander-NativeNativeDirectory-"
        guard root.deletingLastPathComponent().path == "/private/tmp", root.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(root.lastPathComponent.dropFirst(prefix.count))) != nil else { throw CloudConnection.failure("cloud_invalid") }
        let context: Context
        do {
            let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff"))
            guard let bytes = try store.read("context.json", maximum: 8192) else { throw CloudConnection.failure("cloud_invalid") }
            context = try JSONDecoder().decode(Context.self, from: bytes)
        }
        guard OneDriveClient.validClientID(context.nativeID) else { throw CloudConnection.failure("cloud_invalid") }
        let state = try GraphQueueState.reopen(root.appendingPathComponent("GraphState")); GraphQueueProtocol.state = state
        let session = makeSession(); defer { session.invalidateAndCancel() }
        let native = makeClient(context.nativeID, state: state, session: session, root: root)
        let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { native.clientID }, nativeBrowser: { _ in native })
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        let saved = try PendingCrossCloudMove.pending(root: roots.crossMoves)
        guard saved.count == 1, saved[0].sourceEndpoint == native.clientID, saved[0].endpoint == native.clientID,
              saved[0].singleFile == false, saved[0].copyOnly != true, saved[0].replacing?.id == "old" else { throw CloudConnection.failure("cloud_invalid") }
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: { request, progress in
                _ = try await adapter.execute(request, progress: progress)
                guard state.lock.withLock({ state.nodes["source-tree"]?.name.hasPrefix(".OpenCommander-Moved-") == true }) else { throw CloudConnection.failure("cloud_invalid") }
                try CommanderPrivateStore(root.appendingPathComponent("Handoff")).write(Data("verified-native-native-before-receipt".utf8), name: "killed.txt", maximum: 128)
                kill(getpid(), SIGKILL); throw CloudConnection.failure("cloud_invalid")
            })
        guard queue.snapshot().count == 1, queue.snapshot()[0].state == .paused else { throw CloudConnection.failure("cloud_invalid") }
        try queue.resume(queue.snapshot()[0].id)
        try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue.snapshot()[0].state) }
        throw CloudConnection.failure("cloud_undo_changed")
    }
    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        return URLSession(configuration: config)
    }
    private static func makeClient(_ id: String, state: GraphQueueState, session: URLSession, root: URL) -> OneDriveClient {
        let native = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        native.nativeUndoDirectory = root.appendingPathComponent("NativeUndo"); native.uploadSessionDirectory = root.appendingPathComponent("NativeUploads")
        return native
    }
    static func run() async throws {
        for mode in ["replace", "replace-pause", "replace-cancel-published", "replace-cancel-retained", "replace-source-substituted", "replace-process", "replace-source-substituted-after-retained", "replace-target-substituted", "replace-target-substituted-after-retained", "replace-completion-substituted", "replace-cancel-partial", "replace-ancestor-refused"] { try await scenario(mode) }
    }
    private static func scenario(_ mode: String) async throws {
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeNativeDirectory-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let state = GraphQueueState(); GraphQueueProtocol.state = state
        let bytes = Data("own native-native Grüße".utf8)
        state.lock.withLock {
            state.nodes["d"] = .init(id: "d", name: "Destination", parent: "a")
            state.nodes["source-tree"] = .init(id: "source-tree", name: "Incoming", parent: "b")
            state.nodes["nested"] = .init(id: "nested", name: "Nested", parent: "source-tree")
            state.nodes["empty"] = .init(id: "empty", name: "Empty", parent: "nested")
            state.nodes["file"] = .init(id: "file", name: "Grüße.txt", parent: "nested", data: bytes)
            state.nodes["hidden"] = .init(id: "hidden", name: ".hidden", parent: "source-tree", data: Data("hidden".utf8))
            state.nodes["old"] = .init(id: "old", name: "Incoming", parent: "d")
            state.nodes["old-child"] = .init(id: "old-child", name: "Previous.txt", parent: "old", data: Data("previous native target".utf8))
        }
        let session = makeSession(); defer { session.invalidateAndCancel() }
        let native = makeClient(UUID().uuidString, state: state, session: session, root: root)
        let source = try await native.metadata("source-tree"), previous = try await native.metadata("old")
        let content = try await CommanderOnlineTools.contentSnapshot(native, item: source), oldContent = try await CommanderOnlineTools.contentSnapshot(native, item: previous)
        let versions = try await native.remoteSnapshot(source)
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        if mode == "replace-ancestor-refused" {
            var refused = false
            do {
                _ = try await PendingCrossCloudMove.prepare(source, source: native, target: native, parent: "home", name: "Projects",
                    sourceLocation: "OneDrive:/Projects/Reports/Incoming", destinationLocation: "OneDrive:/Projects", replacing: native.metadata("a"), move: true, root: roots.crossMoves)
            } catch { refused = true }
            let unchanged = try await native.remoteSnapshot(source)
            try NativeTreeReplacementQA.require(refused && state.writes.isEmpty && unchanged == versions, "Native-to-native replaced an ancestor containing its source")
            print("PASS native-to-native directory ancestor refusal: original source/target unchanged, zero provider writes; own fixture \(root.path)")
            return
        }
        let job = try await PendingCrossCloudMove.prepare(source, source: native, target: native, parent: "d", name: "Incoming",
            sourceLocation: "OneDrive:/Projects/Reports/Incoming", destinationLocation: "OneDrive:/Projects/Destination/Incoming", replacing: previous, move: true, legacyNativeCopyProtocol: true, root: roots.crossMoves)
        let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { native.clientID }, nativeBrowser: { _ in native })
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        try NativeTreeReplacementQA.require(CloudTransferCheckpoints.queueRecoveryEligible(.crossMove(job), roots: roots, client: factory.client), "Native-to-native replacing directory move is not durably queue eligible")
        if mode.hasSuffix("source-substituted") {
            let original = state.nodes["file"]!
            state.lock.withLock { var clone = original; clone.id = "foreign-source-child"; state.nodes.removeValue(forKey: original.id); state.nodes[clone.id] = clone }
            var refused = false; do { _ = try await adapter.request(.crossMove(job)) } catch { refused = true }
            try NativeTreeReplacementQA.require(refused && state.writes.isEmpty, "Native-to-native source clone gained mutation authority")
            state.lock.withLock { state.nodes.removeValue(forKey: "foreign-source-child"); state.nodes[original.id] = original }
        }
        let request = try await adapter.request(.crossMove(job))
        var queue: CloudTransferQueue? = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        let cancelled = mode.contains("cancel"), partial = mode.hasSuffix("cancel-partial")
        let mutating = mode.contains("substituted") && mode != "replace-source-substituted"
        let retained = mode.hasSuffix("retained") || mode == "replace-completion-substituted"
        if mode.hasSuffix("pause") || partial { state.holdUploadNumber = 1 }
        if mode.hasSuffix("published") || (mutating && !retained) { state.heldRenameName = "Incoming" }
        if retained { state.holdSourceRetentionRename = true }
        let id = try queue!.enqueue(request)
        if mode.hasSuffix("process") {
            try queue!.control(id, .pause); try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }; queue = nil
            try NativeTreeReplacementQA.require(state.writes.isEmpty, "Native-to-native parent mutated before child")
            state.providerStore = try CommanderPrivateStore(root.appendingPathComponent("GraphState/provider")); try state.persist(); state.providerStore = nil
            do { try CommanderPrivateStore(root.appendingPathComponent("Handoff")).write(JSONEncoder().encode(Context(nativeID: native.clientID)), name: "context.json", maximum: 8192) }
            let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--native-native-directory-child", root.path]
            try child.run()
            for _ in 0..<1200 { if !child.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
            if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit(); throw CloudConnection.failure("remote_network") }
            child.waitUntilExit()
            try NativeTreeReplacementQA.require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "Native-to-native child missed owned SIGKILL")
            do { try NativeTreeReplacementQA.require(try CommanderPrivateStore(root.appendingPathComponent("Handoff")).read("killed.txt", maximum: 128) == Data("verified-native-native-before-receipt".utf8), "Native-to-native kill marker mismatch") }
            let server = try GraphQueueState.reopen(root.appendingPathComponent("GraphState"))
            state.lock.withLock { state.nodes = server.nodes; state.writes = server.writes }; GraphQueueProtocol.state = state
            let reads = state.graphRequests, writes = state.writes.count
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].request == request && queue!.snapshot()[0].state == .paused && state.graphRequests == reads, "Native-to-native cold reopen changed intent or read provider")
            try queue!.resume(id); try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
            try NativeTreeReplacementQA.require(state.writes.count == writes, "Native-to-native recovery repeated native writes")
        } else if mode.hasSuffix("pause") || cancelled || mutating {
            try await NativeTreeReplacementQA.wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(state.countHeld() > 0, "Native-to-native failed before held boundary")
            let writes = state.writes.count
            try queue!.control(id, cancelled ? .cancel : .pause)
            try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
            state.holdUploadNumber = nil; state.heldRenameName = nil; state.holdSourceRetentionRename = false
            if cancelled { try NativeTreeReplacementQA.require(state.writes.count == writes, "Native-to-native Cancel reconciliation mutated server") }
            if partial {
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true && queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget && (try queue!.result(id)) == nil && state.nodes["source-tree"]?.name == "Incoming", "Native-to-native partial Cancel lost original/recovery")
                queue = nil; let reads = state.graphRequests
                queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                    reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].request == request && state.graphRequests == reads && queue!.snapshot()[0].cancellationRecoveryRequired == true, "Native partial recovery auto-started or lost immutable intent")
                try queue!.resume(id)
            } else if !cancelled {
                let nodes = state.nodes
                var completionRoot: URL?, completionBytes: Data?
                if mutating {
                    if mode == "replace-completion-substituted" {
                        let replacements = try PendingCloudReplacement.pending(root: PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("replacement"))
                        guard replacements.count == 1 else { throw CloudConnection.failure("cloud_invalid") }
                        let folder = PendingCloudReplacement.folder(replacements[0], root: PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("replacement"))
                        let store = try CommanderPrivateStore(folder)
                        guard let bytes = try store.read("native-completion-v1.json", maximum: 32 * 1024 * 1024) else { throw CloudConnection.failure("cloud_invalid") }
                        var json = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
                        var current = json["current"] as! [String: Any]; current["id"] = "foreign-same-byte-root"; json["current"] = current
                        try store.write(JSONSerialization.data(withJSONObject: json), name: "native-completion-v1.json", maximum: 32 * 1024 * 1024)
                        completionRoot = folder; completionBytes = bytes
                    } else {
                        let original = mode.contains("source-substituted") ? state.nodes["file"]! : state.nodes.values.first { $0.data == bytes && !versions.keys.contains($0.id) }!
                        state.lock.withLock { var clone = original; clone.id = "foreign-same-byte-child"; state.nodes.removeValue(forKey: original.id); state.nodes[clone.id] = clone }
                    }
                }
                queue = nil; let reads = state.graphRequests
                queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                    reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].request == request && state.graphRequests == reads, "Native-to-native paused reopen started provider work")
                try queue!.resume(id)
                if mutating {
                    try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
                    let current = try await native.metadata("source-tree"), preserved = try await CommanderOnlineTools.contentSnapshot(native, item: current)
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && (try queue!.result(id)) == nil && state.writes.count == writes && preserved == content && (retained ? current.name.hasPrefix(".OpenCommander-Moved-") : current.name == "Incoming"), "Native-to-native substituted proof adopted, source lost or provider mutated")
                    state.lock.withLock { state.nodes = nodes }
                    if let completionRoot, let completionBytes { try CommanderPrivateStore(completionRoot).write(completionBytes, name: "native-completion-v1.json", maximum: 32 * 1024 * 1024) }
                    try queue!.resume(id); try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
                    if retained { try NativeTreeReplacementQA.require(state.writes.count == writes, "Already retained native-to-native recovery replayed source/target mutations") }
                }
            }
        }
        try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Native-to-native replacing directory failed: " + String(describing: queue!.snapshot()[0].failure))
        guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_invalid") }
        let committedMove = !cancelled || retained || partial
        try NativeTreeReplacementQA.require(record.actionKey == (committedMove ? "move" : "copy") && (undo.sourceRestore != nil) == committedMove && undo.nativeReplacement != nil && undo.current.folderRetirement != nil, "Native-to-native lost truthful source/target capabilities")
        let delivered = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata(undo.current.id))
        try NativeTreeReplacementQA.require(delivered == content && state.nodes["source-tree"]?.name == (committedMove ? undo.sourceRestore?.recovery.name : "Incoming"), "Native-to-native target bytes/source retention differ")
        do { let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History")); try await adapter.commitCompleted(queue!, id: id) { receipt, operations in _ = try history.acceptCloud(id: receipt, operations: operations) } }
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        try NativeTreeReplacementQA.require(try history.snapshot().history.count == 1, "Native-to-native duplicated durable History")
        guard case .cloud(let saved) = try history.snapshot().history.last, let savedUndo = saved.undo else { throw CloudConnection.failure("cloud_invalid") }
        _ = try await PersistentOnlineUndo.undo(savedUndo, client: native.independentTransferClient(), sourceClient: native.independentTransferClient())
        let restored = try await native.metadata("source-tree"), restoredContent = try await CommanderOnlineTools.contentSnapshot(native, item: restored)
        let restoredVersions = try await native.remoteSnapshot(restored), restoredOld = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata("old"))
        try NativeTreeReplacementQA.require(restored.name == "Incoming" && restored.parentReference?.id == "b" && restoredContent == content &&
            (try CloudUndoPayload.FolderRetirement.childDigest(restoredVersions, root: restored.id)) == (try CloudUndoPayload.FolderRetirement.childDigest(versions, root: source.id)) &&
            state.nodes["old"]?.name == "Incoming" && state.nodes["old"]?.parent == "d" && restoredOld == oldContent && !state.writes.contains("delete"), "Native-to-native Undo lost original native IDs/children/old destination")
        let writes = state.writes.count
        _ = try await PersistentOnlineUndo.undo(savedUndo, client: native.independentTransferClient(), sourceClient: native.independentTransferClient())
        try NativeTreeReplacementQA.require(state.writes.count == writes, "Native-to-native Undo replay repeated writes")
        print("PASS native-to-native directory \(mode): actual SDK/factory/queue, native source revisions, exact original/target identities, durable History and two-sided/repeated Undo; own fixture \(root.path)")
    }
}
