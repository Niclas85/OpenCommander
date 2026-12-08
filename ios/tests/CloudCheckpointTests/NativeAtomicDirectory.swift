import Foundation
import Darwin

@MainActor enum NativeAtomicDirectoryQA {
    private struct Context: Codable { let nativeID: String }
    static func child(_ root: URL, phase: String) async throws {
        let prefix = "OpenCommander-NativeAtomicDirectory-"
        guard root.deletingLastPathComponent().path == "/private/tmp", root.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(root.lastPathComponent.dropFirst(prefix.count))) != nil,
              ["backup", "source", "undo-source", "undo-old"].contains(phase) else { throw CloudConnection.failure("cloud_invalid") }
        let context: Context
        do {
            let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff"))
            guard let bytes = try store.read("context.json", maximum: 8192) else { throw CloudConnection.failure("cloud_invalid") }
            context = try JSONDecoder().decode(Context.self, from: bytes)
        }
        guard OneDriveClient.validClientID(context.nativeID) else { throw CloudConnection.failure("cloud_invalid") }
        let state = try GraphQueueState.reopen(root.appendingPathComponent("GraphState")); GraphQueueProtocol.state = state
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let client = OneDriveClient(clientID: context.nativeID, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        client.nativeUndoDirectory = root.appendingPathComponent("NativeUndo"); client.uploadSessionDirectory = root.appendingPathComponent("NativeUploads")
        let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { client.clientID }, nativeBrowser: { _ in client })
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        let saved = try PendingCrossCloudMove.pending(root: roots.crossMoves)
        guard saved.count == 1, saved[0].nativeAtomicMoveVersion == 1, saved[0].sourceID == "source", saved[0].replacing?.id == "old",
              saved[0].endpoint == client.clientID, saved[0].sourceEndpoint == client.clientID else { throw CloudConnection.failure("cloud_invalid") }
        if !phase.hasPrefix("undo-") {
            state.crashRename = phase == "backup" ? PendingNativeAtomicMove.backupName(saved[0]) : "Incoming"
            state.crashItemID = phase == "backup" ? "old" : "source"; state.crashPhase = "native-atomic-" + phase
        }
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        guard queue.snapshot().count == 1, queue.snapshot()[0].state == .paused else { throw CloudConnection.failure("cloud_invalid") }
        let id = queue.snapshot()[0].id; try queue.resume(id)
        try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue.snapshot()[0].state) }
        if phase.hasPrefix("undo-") {
            guard queue.snapshot()[0].state == .completed else { throw CloudConnection.failure("cloud_undo_changed") }
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
            try await adapter.commitCompleted(queue, id: id) { receipt, operations in _ = try history.acceptCloud(id: receipt, operations: operations) }
            guard case .cloud(let saved) = try history.snapshot().history.last, let undo = saved.undo else { throw CloudConnection.failure("cloud_invalid") }
            state.crashRename = "Incoming"; state.crashItemID = phase == "undo-source" ? "source" : "old"; state.crashPhase = "native-atomic-" + phase
            _ = try await PersistentOnlineUndo.undo(undo, client: client)
        }
        throw CloudConnection.failure("cloud_undo_changed")
    }

    static func run() async throws {
        for mode in ["move", "old-file", "pause-backup", "pause-source", "cancel-source", "cancel-backup", "cancel-source-child-edit", "cancel-backup-child-edit", "source-error-rollback", "foreign-source-root", "child-edit", "undo-source-lost-reply", "target-conflict", "process-backup", "process-source", "process-undo-source", "process-undo-old"] { _ = try await scenario(mode) }
        try await scaling()
    }
    static func scaling() async throws {
        let small = try await scenario("scale-100"), large = try await scenario("scale-200")
        try NativeTreeReplacementQA.require(small.downloads == 0 && large.downloads == 0 && large.requests <= small.requests + 10 && large.listed <= small.listed + 10,
            "Native metadata-only move walked/downloaded source children")
        print("PASS native atomic directory scaling 100/200: bounded metadata requests and no source/target payload downloads; controlled Graph only, not live throughput")
    }
    private static func scenario(_ mode: String) async throws -> (requests: Int, listed: Int, downloads: Int) {
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeAtomicDirectory-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let state = GraphQueueState(); GraphQueueProtocol.state = state
        state.nodes["d"] = .init(id: "d", name: "Destination", parent: "a")
        state.nodes["source"] = .init(id: "source", name: "Incoming", parent: "b")
        state.nodes["nested"] = .init(id: "nested", name: "Nested", parent: "source")
        state.nodes["empty"] = .init(id: "empty", name: "Empty", parent: "nested")
        state.nodes["file"] = .init(id: "file", name: "Grüße.txt", parent: "nested", data: Data("native identity survives".utf8))
        state.nodes["old"] = .init(id: "old", name: "Incoming", parent: "d")
        state.nodes["old-child"] = .init(id: "old-child", name: "Previous.txt", parent: "old", data: Data("old original native target".utf8))
        if mode.hasPrefix("scale-"), let count = Int(mode.dropFirst("scale-".count)) {
            for index in 0..<count {
                let id = "scale-\(index)"
                state.nodes[id] = .init(id: id, name: "File-\(index).txt", parent: "nested", data: Data("exact native scale bytes \(index)".utf8))
            }
        }
        if mode == "old-file" { state.nodes["old"]!.data = Data("original file replaced by directory".utf8); state.nodes.removeValue(forKey: "old-child") }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        client.nativeUndoDirectory = root.appendingPathComponent("NativeUndo"); client.uploadSessionDirectory = root.appendingPathComponent("NativeUploads")
        let source = try await client.metadata("source"), old = try await client.metadata("old")
        let originalOld = try await CommanderOnlineTools.contentSnapshot(client, item: old)
        var expected = try await CommanderOnlineTools.contentSnapshot(client, item: source)
        let before = state.lock.withLock { (state.graphRequests, state.listedEntries, state.downloadRequests) }
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        let job = try await PendingCrossCloudMove.prepare(source, source: client, target: client, parent: "d", name: "Incoming",
            sourceLocation: "OneDrive:/Projects/Reports/Incoming", destinationLocation: "OneDrive:/Projects/Destination/Incoming", replacing: old, root: roots.crossMoves)
        try NativeTreeReplacementQA.require(job.nativeAtomicMoveVersion == 1 && job.nativeTreePublication == nil, "Same-account move selected a copying protocol")
        let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { client.clientID }, nativeBrowser: { _ in client })
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        try NativeTreeReplacementQA.require(CloudTransferCheckpoints.queueRecoveryEligible(.crossMove(job), roots: roots, client: factory.client), "Native server move not durably eligible")
        let request = try await adapter.request(.crossMove(job))
        if mode == "child-edit" {
            state.nodes["file"]!.data = Data("later child data must travel with original container".utf8); state.nodes["file"]!.version += 1; state.nodes["source"]!.version += 1
            expected = try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata("source"))
        }
        let originalNodes = state.nodes
        if mode.contains("backup") || mode == "target-conflict" { state.heldRenameName = PendingNativeAtomicMove.backupName(job) }
        if mode == "pause-source" || mode.hasPrefix("cancel-source") { state.heldRenameName = "Incoming" }
        if mode == "source-error-rollback" { state.failRenameName = "Incoming"; state.failRenameCount = 1 }
        if mode == "foreign-source-root" {
            state.nodes["source"]!.name = "HeldOriginal"
            state.nodes["foreign"] = .init(id: "foreign", name: "Incoming", parent: "b")
        }
        var queue: CloudTransferQueue? = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        let id = try queue!.enqueue(request)
        let processUndo = mode.hasPrefix("process-undo-")
        if mode.hasPrefix("process-") {
            try queue!.control(id, .pause); try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }; queue = nil
            try NativeTreeReplacementQA.require(state.writes.isEmpty, "Atomic parent mutated before child")
            state.providerStore = try CommanderPrivateStore(root.appendingPathComponent("GraphState/provider")); try state.persist(); state.providerStore = nil
            do { try CommanderPrivateStore(root.appendingPathComponent("Handoff")).write(JSONEncoder().encode(Context(nativeID: client.clientID)), name: "context.json", maximum: 8192) }
            let phase = String(mode.dropFirst("process-".count))
            let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--native-atomic-directory-child", root.path, phase]
            try child.run()
            for _ in 0..<1200 { if !child.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
            if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit(); throw CloudConnection.failure("remote_network") }
            child.waitUntilExit()
            try NativeTreeReplacementQA.require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "Atomic child missed actual SIGKILL")
            let server = try GraphQueueState.reopen(root.appendingPathComponent("GraphState"))
            try NativeTreeReplacementQA.require(try server.providerStore!.read("native-atomic-" + phase + "-committed.txt", maximum: 100) == Data(("native-atomic-" + phase).utf8), "Atomic kill boundary marker missing")
            state.nodes = server.nodes; state.writes = server.writes; GraphQueueProtocol.state = state
            let reads = state.graphRequests, writes = state.writes.count
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].request == request && state.graphRequests == reads, "Atomic process reopen contacted provider or changed intent")
            if !processUndo {
                try queue!.resume(id); try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
                try NativeTreeReplacementQA.require(state.writes.count == writes + (phase == "backup" ? 1 : 0), "Atomic process recovery replayed committed mutation")
            }
        } else if mode.hasPrefix("pause-") || mode.hasPrefix("cancel-") || mode == "target-conflict" {
            try await NativeTreeReplacementQA.wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(state.countHeld() > 0, "Native atomic move missed interruption")
            let writes = state.writes.count, cancel = mode.hasPrefix("cancel-")
            try queue!.control(id, cancel ? .cancel : .pause)
            if mode.hasSuffix("child-edit") {
                // Change only our exact original child, after Cancel has been
                // durably accepted and before its asynchronous reconciler runs.
                // Metadata-only container moves must carry the latest child
                // data through recovery/Undo, rather than require frozen bytes.
                state.nodes["file"]!.data = Data("child edit after accepted Cancel must survive".utf8)
                state.nodes["file"]!.version += 1; state.nodes["source"]!.version += 1
                expected = try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata("source"))
            }
            try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
            state.heldRenameName = nil
            if cancel { try NativeTreeReplacementQA.require(state.writes.count == writes, "Atomic Cancel reconciliation wrote provider data") }
            if mode.hasPrefix("cancel-source") {
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Atomic committed source move lost receipt after Cancel")
            } else {
                if mode.hasPrefix("cancel-backup") {
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true && queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget && (try queue!.result(id)) == nil, "Partial atomic Cancel discarded old target recovery")
                }
                queue = nil; let reads = state.graphRequests
                queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                    reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
                try NativeTreeReplacementQA.require(state.graphRequests == reads && queue!.snapshot()[0].id == id && queue!.snapshot()[0].request == request, "Atomic reopen read provider or changed original intent")
                if mode == "target-conflict" {
                    state.nodes["foreign-target"] = .init(id: "foreign-target", name: "Incoming", parent: "d", data: Data("foreign untouched".utf8))
                    try queue!.resume(id); try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && state.nodes["source"]?.parent == "b" && state.nodes["foreign-target"]?.data == Data("foreign untouched".utf8) && state.writes.count == writes, "Atomic conflict overwrote or moved foreign/source data")
                    state.nodes.removeValue(forKey: "foreign-target")
                }
                try queue!.resume(id)
            }
        }
        try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        if mode == "source-error-rollback" || mode == "foreign-source-root" {
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && (try queue!.result(id)) == nil && state.nodes["source"]?.parent == "b" && state.nodes["old"]?.name == "Incoming" && state.nodes["old"]?.parent == "d", "Atomic failed move lost original source/previous destination")
            if mode == "foreign-source-root" { try NativeTreeReplacementQA.require(state.writes.isEmpty, "Atomic adopted same-name foreign source"); state.nodes = originalNodes }
            try queue!.resume(id); try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        }
        try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Atomic native move failed: " + String(describing: queue!.snapshot()[0].failure))
        let metrics = state.lock.withLock { (state.graphRequests - before.0, state.listedEntries - before.1, state.downloadRequests - before.2) }
        if mode.hasPrefix("scale-") { print("MEASURE native atomic directory \(mode) GraphRequests=\(metrics.0) listedEntries=\(metrics.1) downloads=\(metrics.2) ownFixture=\(root.path)") }
        guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_invalid") }
        try NativeTreeReplacementQA.require(record.actionKey == "move" && undo.kind == "nativeReplaceMove" && undo.current.id == "source" && undo.previous?.id == "old" && undo.sourceRestore == nil && undo.nativeAtomicMove != nil && (processUndo || (state.nodes["source"]?.parent == "d" && state.nodes["source"]?.name == "Incoming" && state.nodes["old"]?.name == PendingNativeAtomicMove.backupName(job))) && state.writes.allSatisfy { $0 == "rename" }, "Native move allocated IDs, copied/deleted data or lost original objects")
        if mode == "move" {
            var missing = undo; missing.nativeAtomicMove = nil
            var mixed = undo; mixed.sourceRestore = .init(endpoint: undo.endpoint, account: undo.account, recovery: undo.current, name: "Incoming", parent: "b", parentPath: nil)
            var wrongVersion = undo; wrongVersion.nativeAtomicMove?.version = 2
            for malformed in [missing, mixed, wrongVersion] {
                var refused = false; do { try malformed.validate() } catch { refused = true }
                try NativeTreeReplacementQA.require(refused, "Malformed native original-container capability accepted")
            }
        }
        let delivered = try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata("source"))
        try NativeTreeReplacementQA.require(delivered == expected && state.nodes["file"]?.parent == "nested" && state.nodes["nested"]?.parent == "source", "Native server move changed child IDs/data")
        do { let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History")); try await adapter.commitCompleted(queue!, id: id) { receipt, operations in _ = try history.acceptCloud(id: receipt, operations: operations) } }
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        try NativeTreeReplacementQA.require(try history.snapshot().history.count == 1, "Native atomic History lost/doubled receipt")
        guard case .cloud(let saved) = try history.snapshot().history.last, let savedUndo = saved.undo else { throw CloudConnection.failure("cloud_invalid") }
        if mode == "undo-source-lost-reply" {
            state.heldRenameName = "Incoming"
            let task = Task { @MainActor in try await PersistentOnlineUndo.undo(savedUndo, client: client.independentTransferClient()) }
            try await NativeTreeReplacementQA.wait { state.countHeld() > 0 }; task.cancel(); do { _ = try await task.value } catch { }
            state.heldRenameName = nil
        }
        _ = try await PersistentOnlineUndo.undo(savedUndo, client: client.independentTransferClient())
        let restored = try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata("source")), restoredOld = try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata("old"))
        try NativeTreeReplacementQA.require(state.nodes["source"]?.parent == "b" && state.nodes["source"]?.name == "Incoming" && state.nodes["old"]?.parent == "d" && state.nodes["old"]?.name == "Incoming" && restored == expected && restoredOld == originalOld, "Native atomic Undo lost original IDs/current contents")
        let writes = state.writes.count
        _ = try await PersistentOnlineUndo.undo(savedUndo, client: client.independentTransferClient())
        try NativeTreeReplacementQA.require(state.writes.count == writes, "Native atomic Undo replayed writes")
        print("PASS native atomic directory \(mode): original source/child/old target IDs, no copy/upload/delete, stable intent, durable History, server-side Undo; own fixture \(root.path)")
        return metrics
    }
}

@MainActor enum NativeRelocationQA {
    private struct Context: Codable { let nativeID: String }
    static func child(_ root: URL, phase: String) async throws {
        let prefix = "OpenCommander-NativeRelocation-"
        guard root.deletingLastPathComponent().path == "/private/tmp", root.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(root.lastPathComponent.dropFirst(prefix.count))) != nil,
              ["source", "undo"].contains(phase) else { throw CloudConnection.failure("cloud_invalid") }
        let context: Context
        do { let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff")); guard let data = try store.read("context.json", maximum: 8192) else { throw CloudConnection.failure("cloud_invalid") }; context = try JSONDecoder().decode(Context.self, from: data) }
        guard OneDriveClient.validClientID(context.nativeID) else { throw CloudConnection.failure("cloud_invalid") }
        let state = try GraphQueueState.reopen(root.appendingPathComponent("GraphState")); GraphQueueProtocol.state = state
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let client = OneDriveClient(clientID: context.nativeID, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        client.nativeUndoDirectory = root.appendingPathComponent("NativeUndo")
        let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { client.clientID }, nativeBrowser: { _ in client })
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        let saved = try PendingCrossCloudMove.pending(root: roots.crossMoves)
        guard saved.count == 1, [1, 2].contains(saved[0].nativeAtomicMoveVersion ?? 0),
              saved[0].singleFile == (saved[0].nativeAtomicMoveVersion == 2), saved[0].replacing == nil,
              saved[0].sourceID == "source", saved[0].endpoint == client.clientID, saved[0].sourceEndpoint == client.clientID else { throw CloudConnection.failure("cloud_invalid") }
        if phase == "source" { state.crashRename = saved[0].name; state.crashItemID = "source"; state.crashPhase = "native-relocation-source" }
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        guard queue.snapshot().count == 1, queue.snapshot()[0].state == .paused else { throw CloudConnection.failure("cloud_invalid") }
        let id = queue.snapshot()[0].id; try queue.resume(id)
        try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue.snapshot()[0].state) }
        if phase == "undo" {
            guard queue.snapshot()[0].state == .completed else { throw CloudConnection.failure("cloud_invalid") }
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
            try await adapter.commitCompleted(queue, id: id) { receipt, operations in _ = try history.acceptCloud(id: receipt, operations: operations) }
            guard case .cloud(let record) = try history.snapshot().history.last, let undo = record.undo else { throw CloudConnection.failure("cloud_invalid") }
            state.crashRename = "Incoming"; state.crashItemID = "source"; state.crashPhase = "native-relocation-undo"
            _ = try await PersistentOnlineUndo.undo(undo, client: client)
        }
        throw CloudConnection.failure("cloud_undo_changed")
    }
    static func run() async throws {
        for mode in ["move", "rename", "same-parent-rename", "root", "pause", "cancel", "early-cancel", "conflict", "target-id-response", "child-edit", "undo-source-conflict", "undo-lost-reply", "process-source", "process-undo"] { try await scenario(mode) }
    }
    static func runFiles() async throws {
        for mode in ["move", "replace-file", "replace-folder", "rename", "same-parent-rename", "root", "pause", "cancel", "early-cancel", "conflict", "target-id-response", "child-edit", "undo-source-conflict", "undo-lost-reply", "process-source", "process-undo"] { try await scenario("file-" + mode) }
    }
    static func legacyCaseUndo() async throws {
        for directory in [false, true] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeRelocation-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            state.nodes["legacy-source"] = .init(id: "legacy-source", name: "INCOMING", parent: "b", data: directory ? nil : Data("own original bytes".utf8))
            if directory { state.nodes["legacy-child"] = .init(id: "legacy-child", name: "Grüße.txt", parent: "legacy-source", data: Data("own child bytes".utf8)) }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            let current = try await client.metadata("legacy-source"), content = try await CommanderOnlineTools.contentSnapshot(client, item: current)
            let account = try await client.accountIdentity()
            let undo = try PersistentOnlineUndo.relocation(client, current: current, content: content, parent: "b", parentPath: client.persistentPath("b"), name: "Incoming", account: account)
            state.nodes["foreign-slot"] = .init(id: "foreign-slot", name: "Incoming", parent: "b", data: Data("foreign bytes untouched".utf8))
            var rejected = false
            do { _ = try await PersistentOnlineUndo.undo(undo, client: client) } catch { rejected = true }
            try NativeTreeReplacementQA.require(rejected && state.writes.isEmpty && state.nodes["foreign-slot"]?.data == Data("foreign bytes untouched".utf8), "Legacy case Undo accepted a different matching object")
            state.nodes.removeValue(forKey: "foreign-slot")
            _ = try await PersistentOnlineUndo.undo(undo, client: client)
            let restored = try await client.metadata("legacy-source"), after = try await CommanderOnlineTools.contentSnapshot(client, item: restored)
            try NativeTreeReplacementQA.require(restored.id == current.id && restored.name == "Incoming" && restored.parentReference?.id == "b" && after == content && state.writes == ["rename"], "Legacy case Undo lost identity/content or performed extra mutations")
            print("PASS legacy native case-only Undo directory=\(directory): foreign collision refused without writes, exact original object/content restored; own fixture \(root.path)")
        }
    }
    static func runCaseRenames() async throws {
        for prefix in ["", "file-"] {
            for mode in ["rename", "pause", "cancel", "early-cancel", "conflict", "target-id-response", "child-edit", "undo-source-conflict", "undo-lost-reply", "process-source", "process-undo"] {
                try await scenario(prefix + "case-" + mode)
            }
        }
        for prefix in ["root-", "file-root-"] {
            for mode in ["rename", "pause", "process-source", "process-undo"] {
                try await scenario(prefix + "case-" + mode)
            }
        }
    }
    static func offlineCancel() async throws {
        try await scenario("file-cancel-offline")
        try await scenario("file-pause-cancel-offline")
    }
    private static func scenario(_ suppliedMode: String) async throws {
        let isFile = suppliedMode.hasPrefix("file-")
        let fileMode = isFile ? String(suppliedMode.dropFirst(5)) : suppliedMode
        let rootCase = fileMode.hasPrefix("root-case-")
        let selected = rootCase ? String(fileMode.dropFirst(5)) : fileMode
        let originalParent = rootCase ? "home" : "b"
        let caseRename = selected.hasPrefix("case-")
        let mode = caseRename ? String(selected.dropFirst(5)) : selected
        let offlineCancel = mode == "cancel-offline" || mode == "pause-cancel-offline"
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeRelocation-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let state = GraphQueueState(); GraphQueueProtocol.state = state
        state.nodes["d"] = .init(id: "d", name: "Destination", parent: "a")
        state.nodes["source"] = .init(id: "source", name: "Incoming", parent: originalParent)
        state.nodes["child"] = .init(id: "child", name: "Grüße.txt", parent: "source", data: Data("original identity and bytes".utf8))
        if isFile { state.nodes["source"]!.data = Data(repeating: 0x6a, count: 256 * 1024); state.nodes.removeValue(forKey: "child") }
        if mode == "replace-file" { state.nodes["old"] = .init(id: "old", name: "Incoming", parent: "d", data: Data("previous file preserved".utf8)) }
        if mode == "replace-folder" {
            state.nodes["old"] = .init(id: "old", name: "Incoming", parent: "d")
            state.nodes["old-child"] = .init(id: "old-child", name: "Previous Grüße.txt", parent: "old", data: Data("previous folder child preserved".utf8))
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(),
            downloadFile: { try state.download($0, below: root) }, retrySleep: { seconds in
                if !offlineCancel { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            })
        client.nativeUndoDirectory = root.appendingPathComponent("NativeUndo")
        guard let source = try await client.children(of: originalParent).first(where: { $0.id == "source" }),
              source.isFolder == !isFile, isFile ? source.file != nil : source.file == nil else {
            throw CloudConnection.failure("cloud_invalid_listing")
        }
        let name = caseRename ? "INCOMING" : mode.contains("rename") ? "Renamed Grüße" : "Incoming"
        let destination: String? = rootCase ? nil : caseRename ? "b" : mode == "root" ? nil : mode == "same-parent-rename" ? "b" : "d"
        var expected = try await CommanderOnlineTools.contentSnapshot(client, item: source)
        let old: OneDriveItem?, oldContent: [String: String]?
        if state.nodes["old"] != nil { old = try await client.metadata("old"); oldContent = try await CommanderOnlineTools.contentSnapshot(client, item: old!) }
        else { old = nil; oldContent = nil }
        let moves = old == nil ? 1 : 2
        let beforePrepareDownloads = state.downloadRequests
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        let job = try await PendingCrossCloudMove.prepare(source, source: client, target: client, parent: destination, name: name,
            sourceLocation: "OneDrive:/Projects/Reports/Incoming", destinationLocation: "OneDrive:/Projects/Destination/" + name, replacing: old, root: roots.crossMoves)
        try NativeTreeReplacementQA.require(job.nativeAtomicMoveVersion == (isFile ? 2 : 1) && job.replacing?.id == old?.id && job.nativeTreePublication == nil, "Ordinary native move selected copying/foreground protocol")
        if isFile { try NativeTreeReplacementQA.require(state.downloadRequests == beforePrepareDownloads, "File relocation preparation downloaded payload") }
        let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { client.clientID }, nativeBrowser: { _ in client })
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        try NativeTreeReplacementQA.require(CloudTransferCheckpoints.queueRecoveryEligible(.crossMove(job), roots: roots, client: factory.client), "Ordinary native move not recoverable")
        let request = try await adapter.request(.crossMove(job))
        var queue: CloudTransferQueue? = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        if mode == "pause" || mode == "cancel" || offlineCancel { state.heldRenameName = name }
        if mode == "conflict" { state.nodes["foreign"] = .init(id: "foreign", name: name, parent: destination ?? "home", data: Data("foreign untouched".utf8)) }
        if mode == "target-id-response" {
            state.nodes["foreign-parent"] = .init(id: "foreign-parent", name: "Other", parent: "a")
            state.plainMetadataWrongIDFor = destination ?? "home"
        }
        if mode == "child-edit" {
            let edited = isFile ? "source" : "child"
            state.nodes[edited]!.data = Data("latest child edit moves with original container".utf8); state.nodes[edited]!.version += 1
            expected = try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata("source"))
        }
        let beforeQueueDownloads = state.downloadRequests
        let id = try queue!.enqueue(request)
        if mode == "early-cancel" {
            try queue!.control(id, .cancel)
            try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .cancelled || queue!.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .cancelled && queue!.snapshot()[0].canForget && state.writes.isEmpty && state.nodes["source"]?.parent == originalParent && (try queue!.result(id)) == nil, "Early relocation Cancel mutated source or fabricated success")
            queue = nil; let reads = state.graphRequests
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(state.graphRequests == reads && queue!.snapshot()[0].id == id && queue!.snapshot()[0].request == request && queue!.snapshot()[0].state == .cancelled, "Early Cancel reopened as active work")
            queue = nil
            var session: CommanderCloudTransferSession? = try CommanderCloudTransferSession(directory: root.appendingPathComponent("Queue"), checkpoints: adapter,
                history: { _, _ in throw CloudConnection.failure("cloud_invalid") })
            try session!.queue.forget(id)
            let offered = try PendingCrossCloudMove.pending(root: roots.crossMoves).filter { !session!.owns($0.id) }
            try NativeTreeReplacementQA.require(session!.queue.snapshot().isEmpty && session!.owns(job.id) && offered.isEmpty && state.writes.isEmpty,
                "Forgotten cancelled cloud intent reappeared as unowned recoverable checkpoint")
            let before = state.graphRequests
            var refused = false; do { _ = try await session!.admit(.crossMove(job)) } catch { refused = true }
            try NativeTreeReplacementQA.require(refused && state.graphRequests == before, "Forgotten intent reached provider during re-admission")
            session = nil
            let reopened = try CommanderCloudTransferSession(directory: root.appendingPathComponent("Queue"), checkpoints: adapter,
                history: { _, _ in throw CloudConnection.failure("cloud_invalid") })
            try NativeTreeReplacementQA.require(reopened.queue.snapshot().isEmpty && reopened.owns(job.id) && state.graphRequests == before && state.writes.isEmpty,
                "Forgotten cancelled ownership lost on actual session reopen")
            let marker = root.appendingPathComponent("Queue/RetiredCheckpoints").appendingPathComponent(job.id.uuidString + ".json")
            let originalMarker = try Data(contentsOf: marker)
            var malformed = try JSONSerialization.jsonObject(with: originalMarker) as! [String: Any]; malformed["version"] = 2
            try JSONSerialization.data(withJSONObject: malformed).write(to: marker, options: .atomic)
            try NativeTreeReplacementQA.require(reopened.owns(job.id) && reopened.queue.storeFailed && reopened.blocksForegroundMutation,
                "Malformed retirement released session ownership or foreground guard")
            refused = false; do { _ = try await reopened.admit(.crossMove(job)) } catch { refused = true }
            try NativeTreeReplacementQA.require(refused && state.graphRequests == before && state.writes.isEmpty, "Failed retirement session accessed provider")
            try originalMarker.write(to: marker, options: .atomic) // Restore only our deliberate fixture corruption.
            print("PASS native ordinary relocation \(suppliedMode): zero provider writes, no success/History, passive cancelled/forgotten session reopen, no re-offer/re-admission; own fixture \(root.path)")
            return
        }
        let processUndo = mode == "process-undo"
        if mode.hasPrefix("process-") {
            try queue!.control(id, .pause); try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }; queue = nil
            try NativeTreeReplacementQA.require(state.writes.isEmpty, "Relocation parent mutated before child")
            state.providerStore = try CommanderPrivateStore(root.appendingPathComponent("GraphState/provider")); try state.persist(); state.providerStore = nil
            do { try CommanderPrivateStore(root.appendingPathComponent("Handoff")).write(JSONEncoder().encode(Context(nativeID: client.clientID)), name: "context.json", maximum: 8192) }
            let phase = String(mode.dropFirst("process-".count))
            let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--native-relocation-child", root.path, phase]
            try child.run()
            for _ in 0..<1200 { if !child.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
            if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit(); throw CloudConnection.failure("remote_network") }
            child.waitUntilExit()
            try NativeTreeReplacementQA.require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "Relocation missed actual own SIGKILL")
            let server = try GraphQueueState.reopen(root.appendingPathComponent("GraphState"))
            try NativeTreeReplacementQA.require(try server.providerStore!.read("native-relocation-" + phase + "-committed.txt", maximum: 100) == Data(("native-relocation-" + phase).utf8), "Wrong relocation kill boundary")
            state.nodes = server.nodes; state.writes = server.writes; state.downloadRequests = server.downloadRequests; GraphQueueProtocol.state = state
            let reads = state.graphRequests, writes = state.writes.count
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(state.graphRequests == reads && queue!.snapshot()[0].id == id && queue!.snapshot()[0].request == request, "Process relocation cold reopen contacted provider/changed intent")
            if !processUndo { try queue!.resume(id); try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) } }
            try NativeTreeReplacementQA.require(state.writes.count == writes, "Process relocation recovery replayed committed move")
        }
        if mode == "pause" || mode == "cancel" || offlineCancel {
            try await NativeTreeReplacementQA.wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(state.countHeld() > 0, "Ordinary relocation missed committed/lost-reply boundary")
            let writes = state.writes.count
            if offlineCancel { state.lock.withLock { state.readsUnavailable = true } }
            let pauseFirst = mode == "pause" || mode == "pause-cancel-offline"
            try queue!.control(id, pauseFirst ? .pause : .cancel)
            try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
            if mode == "pause-cancel-offline" {
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .paused, "Committed response loss did not leave a paused job")
                try queue!.control(id, .cancel)
                try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
            }
            state.heldRenameName = nil
            try NativeTreeReplacementQA.require(state.writes.count == writes, "Ordinary relocation reconciliation repeated write")
            if mode == "pause" || offlineCancel {
                if offlineCancel {
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed &&
                        queue!.snapshot()[0].coldCancellationRecovery == true && !queue!.snapshot()[0].canForget,
                        "Graph outage discarded accepted Cancel")
                }
                queue = nil; let reads = state.graphRequests
                queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                    reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
                try NativeTreeReplacementQA.require(state.graphRequests == reads && queue!.snapshot()[0].id == id && queue!.snapshot()[0].request == request, "Relocation cold reopen contacted provider/changed intent")
                if offlineCancel {
                    try queue!.resume(id)
                    try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .failed }
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].coldCancellationRecovery == true &&
                        state.writes.count == writes, "Offline retry lost the marker or repeated Graph mutation")
                    state.lock.withLock { state.readsUnavailable = false }
                }
                try queue!.resume(id)
                if offlineCancel {
                    try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .completed }
                    try NativeTreeReplacementQA.require(state.writes.count == writes,
                        "Reconnected Cancel replayed a committed Graph move")
                }
            }
        }
        try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        if mode == "conflict" {
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && state.writes.isEmpty && state.nodes["source"]?.parent == originalParent && state.nodes["foreign"]?.data == Data("foreign untouched".utf8), "Ordinary relocation overwrote foreign destination")
            state.nodes.removeValue(forKey: "foreign"); try queue!.resume(id)
            try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        }
        if mode == "target-id-response" {
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && state.writes.isEmpty && state.nodes["source"]?.parent == originalParent && (try queue!.result(id)) == nil, "Unexpected target response ID redirected a native move")
            state.plainMetadataWrongIDFor = nil; try queue!.resume(id)
            try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        }
        try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Ordinary relocation failed: " + String(describing: queue!.snapshot()[0].failure))
        guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_invalid") }
        let expectedAction = (destination ?? "home") == originalParent && name != "Incoming" ? "rename_button" : "move"
        try NativeTreeReplacementQA.require(record.actionKey == expectedAction, "Same-parent rename lost its History action")
        if mode == "move" {
            var missing = undo; missing.nativeAtomicMove = nil
            var previous = undo; previous.previous = .init(id: "unexpected", name: "Unexpected", path: nil, parent: "d", parentPath: nil, content: ["": "directory"])
            var wrongKind = CloudUndoPayload(endpoint: undo.endpoint, account: undo.account, kind: "nativeReplaceMove",
                current: undo.current, originalName: undo.originalName, originalParent: undo.originalParent)
            wrongKind.nativeAtomicMove = undo.nativeAtomicMove
            var wrongVersion = undo; wrongVersion.nativeAtomicMove?.version = 99
            for payload in [missing, previous, wrongKind, wrongVersion] {
                var refused = false; do { try payload.validate() } catch { refused = true }
                try NativeTreeReplacementQA.require(refused, "Malformed ordinary native move capability accepted")
            }
        }
        try NativeTreeReplacementQA.require(undo.kind == (old == nil ? "nativeMove" : "nativeReplaceMove") && undo.current.id == "source" && undo.previous?.id == old?.id && undo.sourceRestore == nil && undo.nativeAtomicMove != nil &&
            (processUndo || (state.nodes["source"]?.parent == (destination ?? "home") && state.nodes["source"]?.name == name)) && (isFile ? state.nodes["child"] == nil : state.nodes["child"]?.parent == "source") && state.writes == Array(repeating: "rename", count: processUndo ? moves * 2 : moves), "Relocation copied/deleted/repeated mutation or lost original IDs")
        if isFile {
            let progress = queue!.snapshot()[0].progress
            try NativeTreeReplacementQA.require(undo.nativeAtomicMove?.version == 2 && undo.current.content == ["": "file"] && state.downloadRequests == beforeQueueDownloads &&
                progress.files == 1 && progress.fileTotal == 1 && progress.bytes == 0 && progress.total == nil,
                "Native file move copied bytes, lost typed proof or fabricated payload progress")
        }
        let actual = try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata("source"))
        try NativeTreeReplacementQA.require(actual == expected, "Relocation changed descendants")
        do { let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History")); try await adapter.commitCompleted(queue!, id: id) { receipt, operations in _ = try history.acceptCloud(id: receipt, operations: operations) } }
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        try NativeTreeReplacementQA.require(try history.snapshot().history.count == 1, "Relocation duplicated/lost History")
        guard case .cloud(let saved) = try history.snapshot().history.last, let savedUndo = saved.undo else { throw CloudConnection.failure("cloud_invalid") }
        let beforeUndoDownloads = state.downloadRequests
        if mode == "undo-source-conflict" {
            state.nodes["foreign-origin"] = .init(id: "foreign-origin", name: "Incoming", parent: originalParent, data: Data("foreign origin untouched".utf8))
            let writes = state.writes.count
            var refused = false; do { _ = try await PersistentOnlineUndo.undo(savedUndo, client: client.independentTransferClient()) } catch { refused = true }
            try NativeTreeReplacementQA.require(refused && state.writes.count == writes && state.nodes["source"]?.parent == (destination ?? "home") && state.nodes["foreign-origin"]?.data == Data("foreign origin untouched".utf8), "Undo overwrote/adopted foreign original slot")
            state.nodes.removeValue(forKey: "foreign-origin")
        }
        if mode == "undo-lost-reply" {
            state.heldRenameName = "Incoming"
            let task = Task { @MainActor in try await PersistentOnlineUndo.undo(savedUndo, client: client.independentTransferClient()) }
            try await NativeTreeReplacementQA.wait { state.countHeld() > 0 }; task.cancel(); do { _ = try await task.value } catch { }
            state.heldRenameName = nil
        }
        _ = try await PersistentOnlineUndo.undo(savedUndo, client: client.independentTransferClient())
        if isFile { try NativeTreeReplacementQA.require(state.downloadRequests == beforeUndoDownloads, "Metadata-only file Undo downloaded payload") }
        let restored = try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata("source"))
        try NativeTreeReplacementQA.require(state.nodes["source"]?.parent == originalParent && state.nodes["source"]?.name == "Incoming" && restored == expected && state.writes == Array(repeating: "rename", count: moves * 2), "Relocation Undo failed exact original objects/contents")
        if let oldContent {
            let restoredOld = try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata("old"))
            try NativeTreeReplacementQA.require(restoredOld == oldContent && state.nodes["old"]?.name == "Incoming" && state.nodes["old"]?.parent == "d", "File replacement Undo lost previous original container")
        }
        let beforeRepeatedUndoDownloads = state.downloadRequests
        _ = try await PersistentOnlineUndo.undo(savedUndo, client: client.independentTransferClient())
        try NativeTreeReplacementQA.require(state.writes == Array(repeating: "rename", count: moves * 2), "Relocation repeated Undo mutated provider")
        if isFile { try NativeTreeReplacementQA.require(state.downloadRequests == beforeRepeatedUndoDownloads, "Repeated metadata-only Undo downloaded payload") }
        print("PASS native ordinary relocation \(suppliedMode): original IDs, conditional server moves, immutable queue/reopen, History, original-ID Undo; own fixture \(root.path)")
    }
}
