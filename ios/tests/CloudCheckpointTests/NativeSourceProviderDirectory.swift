import Foundation
import Darwin

@MainActor enum NativeSourceProviderDirectoryQA {
    private struct Context: Codable { let profile: CloudConnection; let nativeID: String }
    static func child(_ root: URL) async throws {
        let prefix = "OpenCommander-NativeSourceProvider-"
        guard root.deletingLastPathComponent().path == "/private/tmp", root.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(root.lastPathComponent.dropFirst(prefix.count))) != nil else { throw CloudConnection.failure("cloud_invalid") }
        let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff"))
        guard let bytes = try store.read("context.json", maximum: 8192) else { throw CloudConnection.failure("cloud_invalid") }
        let context = try JSONDecoder().decode(Context.self, from: bytes)
        guard ["drive", "dropbox"].contains(context.profile.kind), context.profile.remote == "test", context.profile.root.isEmpty,
              context.profile.configPath == root.appendingPathComponent("Target/NOT-A-REAL-CONFIG").path,
              OneDriveClient.validClientID(context.nativeID) else { throw CloudConnection.failure("cloud_invalid") }
        let state = try GraphQueueState.reopen(root.appendingPathComponent("GraphState")); GraphQueueProtocol.state = state
        let target = try Backend(root.appendingPathComponent("Target"), profile: context.profile)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let native = OneDriveClient(clientID: context.nativeID, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        native.nativeUndoDirectory = root.appendingPathComponent("NativeUndo")
        let factory = CommanderTransferClientFactory(clouds: { [target.profile] }, remotes: { [] }, nativeID: { native.clientID }, cloudBrowser: { _ in target.client() }, nativeBrowser: { _ in native })
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        let jobs = try PendingCrossCloudMove.pending(root: roots.crossMoves)
        guard jobs.count == 1, jobs[0].nativeProviderMoveQueueVersion == 1, jobs[0].sourceEndpoint == native.clientID,
              jobs[0].endpoint == target.endpoint else { throw CloudConnection.failure("cloud_invalid") }
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: { request, progress in
                _ = try await adapter.execute(request, progress: progress)
                guard state.lock.withLock({ state.nodes["source-tree"]?.name.hasPrefix(".OpenCommander-Moved-") == true }) else { throw CloudConnection.failure("cloud_invalid") }
                try store.write(Data("completed-before-queue-receipt".utf8), name: "killed.txt", maximum: 128)
                kill(getpid(), SIGKILL)
                throw CloudConnection.failure("cloud_invalid")
            })
        guard queue.snapshot().count == 1, queue.snapshot()[0].state == .paused else { throw CloudConnection.failure("cloud_invalid") }
        try queue.resume(queue.snapshot()[0].id)
        try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue.snapshot()[0].state) }
        throw CloudConnection.failure("cloud_undo_changed")
    }
    static func run() async throws {
        for mode in ["move", "move-replace", "move-pause", "move-replace-pause", "move-source-substituted", "move-source-substituted-after-publication", "move-cancel-published", "move-replace-cancel-published", "move-cancel-retained", "move-replace-cancel-retained", "move-process", "move-replace-process", "move-retained-read-race"] { try await scenario(mode) }
    }
    static func retainedReadRace() async throws { try await scenario("move-retained-read-race") }
    static func scaling() async throws {
        for count in [20, 40] { try await scenario("move-scale-" + String(count), extraFiles: count) }
    }
    private static func scenario(_ mode: String, extraFiles: Int = 0) async throws {
        let fm = FileManager.default, replacing = mode.contains("replace")
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeSourceProvider-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let state = GraphQueueState(); GraphQueueProtocol.state = state
        state.lock.withLock {
            state.nodes["source-tree"] = .init(id: "source-tree", name: "Incoming", parent: "b")
            state.nodes["nested"] = .init(id: "nested", name: "Nested", parent: "source-tree")
            state.nodes["empty"] = .init(id: "empty", name: "Empty", parent: "nested")
            state.nodes["file"] = .init(id: "file", name: "Grüße.txt", parent: "nested", data: Data("own native source tree".utf8))
            state.nodes["hidden"] = .init(id: "hidden", name: ".hidden", parent: "source-tree", data: Data("hidden".utf8))
        }
        for index in 0..<extraFiles {
            let id = "scale-file-" + String(index)
            state.nodes[id] = .init(id: id, name: "Measure-" + String(index) + ".txt", parent: "nested", data: Data(("own scale payload " + String(index)).utf8))
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let native = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        native.nativeUndoDirectory = root.appendingPathComponent("NativeUndo")
        let target = try Backend(root.appendingPathComponent("Target"), kind: replacing ? "dropbox" : "drive")
        let destination = target.root.appendingPathComponent("Incoming")
        if replacing {
            try fm.createDirectory(at: destination.appendingPathComponent("Previous/Empty"), withIntermediateDirectories: true)
            try Data("prior provider target".utf8).write(to: destination.appendingPathComponent("Previous/Old.txt"))
        }
        let oldContent = replacing ? try await RemoteContent.snapshotAsync(destination) : nil
        let targetClient = target.client(), source = try await native.metadata("source-tree")
        let content = try await CommanderOnlineTools.contentSnapshot(native, item: source)
        let sourceVersions = try await native.remoteSnapshot(source)
        let previous = replacing ? try await targetClient.children(of: nil).first { $0.name == "Incoming" } : nil
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        let job = try await PendingCrossCloudMove.prepare(source, source: native, target: targetClient, parent: nil, name: "Incoming",
            sourceLocation: "OneDrive:/Projects/Reports/Incoming", destinationLocation: "Provider:/Incoming", replacing: previous, move: true, root: roots.crossMoves)
        let factory = CommanderTransferClientFactory(clouds: { [target.profile] }, remotes: { [] }, nativeID: { native.clientID }, cloudBrowser: { _ in target.client() }, nativeBrowser: { _ in native })
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        try NativeTreeReplacementQA.require(CloudTransferCheckpoints.queueRecoveryEligible(.crossMove(job), roots: roots, client: factory.client), "Native-source provider directory is not durably queue eligible")
        let savedNodes = state.lock.withLock { state.nodes }
        func substituteSourceChild() {
            state.lock.withLock {
                var clone = state.nodes.removeValue(forKey: "file")!; clone.id = "foreign-same-byte-child"
                state.nodes[clone.id] = clone
            }
        }
        if mode == "move-source-substituted" {
            substituteSourceChild()
            var rejected = false
            do { _ = try await adapter.request(.crossMove(job)) } catch { rejected = true }
            try NativeTreeReplacementQA.require(rejected && target.mutations.isEmpty && state.lock.withLock { state.writes.isEmpty }, "Native source substitution admitted initial destructive request")
            state.lock.withLock { state.nodes = savedNodes }
        }
        let request = try await adapter.request(.crossMove(job))
        var queue: CloudTransferQueue? = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        let cancelled = mode.contains("cancel"), retainedCancel = mode.contains("cancel-retained")
        if mode.contains("pause") { target.held = true }
        if mode.hasSuffix("after-publication") || mode.contains("cancel-published") {
            target.afterRename = {
                if fm.fileExists(atPath: destination.appendingPathComponent("Nested/Grüße.txt").path) {
                    target.afterRename = nil
                    if cancelled { target.held = true; target.heldOperation = "rename" }
                    else { substituteSourceChild() }
                }
            }
        }
        if retainedCancel { state.lock.withLock { state.holdSourceRetentionRename = true } }
        let start = Date()
        let startReads = state.graphRequests, startDownloads = state.downloadRequests
        let id = try queue!.enqueue(request)
        if mode.hasSuffix("process") {
            try queue!.control(id, .pause); try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }; queue = nil
            state.providerStore = try CommanderPrivateStore(root.appendingPathComponent("GraphState/provider")); try state.persist(); state.providerStore = nil
            do {
                let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff"))
                try store.write(JSONEncoder().encode(Context(profile: target.profile, nativeID: native.clientID)), name: "context.json", maximum: 8192)
            }
            let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--native-source-provider-child", root.path]
            try child.run()
            for _ in 0..<1200 { if !child.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
            if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit(); throw CloudConnection.failure("remote_network") }
            child.waitUntilExit()
            try NativeTreeReplacementQA.require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "Native source child missed actual kill boundary")
            do {
                let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff"))
                try NativeTreeReplacementQA.require(try store.read("killed.txt", maximum: 128) == Data("completed-before-queue-receipt".utf8), "Wrong native process-death boundary")
            }
            let reopenedState = try GraphQueueState.reopen(root.appendingPathComponent("GraphState"))
            state.lock.withLock { state.nodes = reopenedState.nodes; state.writes = reopenedState.writes }
            GraphQueueProtocol.state = state
            let reads = state.lock.withLock { state.graphRequests }, providerReads = target.listRequests
            let writes = state.lock.withLock { state.writes.count }, providerWrites = target.mutations.count
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].request == request && queue!.snapshot()[0].state == .paused && state.lock.withLock { state.graphRequests } == reads && target.listRequests == providerReads, "Native process cold reopen started work or changed original intent")
            try queue!.resume(id); try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
            try NativeTreeReplacementQA.require(state.lock.withLock { state.writes.count } == writes && target.mutations.count == providerWrites, "Native completed process recovery replayed provider writes")
        }
        if mode.contains("pause") {
            try await NativeTreeReplacementQA.wait { !target.callbacks.isEmpty || queue!.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(!target.callbacks.isEmpty, "Native source failed before provider upload pause")
            try queue!.control(id, .pause); try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }; queue = nil; target.held = false
            let graphReads = state.lock.withLock { state.graphRequests }, providerReads = target.listRequests
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].request == request && state.lock.withLock { state.graphRequests } == graphReads && target.listRequests == providerReads,
                "Native source tree cold reopen changed intent or contacted provider")
            try queue!.resume(id)
        }
        if cancelled {
            try await NativeTreeReplacementQA.wait { retainedCancel ? state.countHeld() > 0 : !target.callbacks.isEmpty }
            let graphWrites = state.lock.withLock { state.writes.count }, providerWrites = target.mutations.count
            try queue!.control(id, .cancel); target.held = false; state.lock.withLock { state.holdSourceRetentionRename = false }
            try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
            try NativeTreeReplacementQA.require(state.lock.withLock { state.writes.count } == graphWrites && target.mutations.count == providerWrites, "Native-source Cancel reconciliation performed provider writes")
        }
        try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        if mode.hasSuffix("after-publication") {
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && (try queue!.result(id)) == nil && state.lock.withLock { state.nodes["source-tree"]?.name == "Incoming" }, "Changed native child was retained or reported success")
            state.lock.withLock { state.nodes = savedNodes }; try queue!.resume(id)
            try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        }
        try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Native-source tree failed: " + String(describing: queue!.snapshot()[0].failure))
        guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_undo_unavailable") }
        if extraFiles > 0 {
            print("MEASURE native-source-provider transfer extraFiles=\(extraFiles) GraphRequests=\(state.graphRequests - startReads) downloads=\(state.downloadRequests - startDownloads) elapsedSeconds=\(Date().timeIntervalSince(start)) ownFixture=\(root.path)")
        }
        if mode == "move-retained-read-race" {
            let graphWrites = state.writes.count, providerWrites = target.mutations.count
            var injected = false
            state.afterDownload = {
                state.afterDownload = nil
                state.lock.withLock {
                    state.nodes["foreign-during-retained-proof"] = .init(id: "foreign-during-retained-proof", name: "External empty folder", parent: "source-tree")
                }
                injected = true
            }
            var rejected = false
            do { _ = try await adapter.request(.crossMove(job)) } catch { rejected = true }
            state.afterDownload = nil
            try NativeTreeReplacementQA.require(injected && rejected && state.nodes["foreign-during-retained-proof"]?.parent == "source-tree" &&
                state.writes.count == graphWrites && target.mutations.count == providerWrites,
                "Retained native source authority accepted a new foreign child inserted during content verification")
            state.nodes.removeValue(forKey: "foreign-during-retained-proof") // Only our controlled synthetic fixture injection.
        }
        let delivered = try await RemoteContent.snapshotAsync(destination)
        let committedMove = !cancelled || retainedCancel
        try NativeTreeReplacementQA.require(delivered == content && record.actionKey == (committedMove ? "move" : "copy") && (undo.sourceRestore != nil) == committedMove && state.lock.withLock { committedMove ? state.nodes["source-tree"]?.name.hasPrefix(".OpenCommander-Moved-") == true : state.nodes["source-tree"]?.name == "Incoming" }, "Native-source move/cancel lost truthful data/retention")
        var history: CommanderHistoryStore? = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        try await adapter.commitCompleted(queue!, id: id) { receipt, operations in _ = try history!.acceptCloud(id: receipt, operations: operations) }; history = nil
        let reopened = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        try NativeTreeReplacementQA.require(try reopened.snapshot().history.count == 1, "Native-source recovery duplicated durable History")
        guard case .cloud(let saved) = try reopened.snapshot().history.last, let savedUndo = saved.undo else { throw CloudConnection.failure("cloud_undo_unavailable") }
        let undoReads = state.graphRequests, undoDownloads = state.downloadRequests, undoStart = Date()
        _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client(), sourceClient: native)
        if extraFiles > 0 {
            print("MEASURE native-source-provider undo extraFiles=\(extraFiles) GraphRequests=\(state.graphRequests - undoReads) downloads=\(state.downloadRequests - undoDownloads) elapsedSeconds=\(Date().timeIntervalSince(undoStart)) ownFixture=\(root.path)")
        }
        let restored = try await native.metadata("source-tree"), after = try await CommanderOnlineTools.contentSnapshot(native, item: restored)
        let versions = try await native.remoteSnapshot(restored)
        let targetAfter = replacing ? try await RemoteContent.snapshotAsync(destination) : nil
        try NativeTreeReplacementQA.require(restored.name == "Incoming" && after == content &&
            (try CloudUndoPayload.FolderRetirement.childDigest(versions, root: restored.id)) == (try CloudUndoPayload.FolderRetirement.childDigest(sourceVersions, root: source.id)) &&
            (replacing ? targetAfter == oldContent : !fm.fileExists(atPath: destination.path)), "Native/provider two-sided Undo lost original identities/content")
        print("PASS native source provider directory \(mode): native revisions, original queue identity, exact target bytes, durable History and two-sided Undo; own fixture \(root.path)")
    }
}
