import Foundation
import Darwin
import CryptoKit

@MainActor enum NativeCrossDirectoryQA {
    private struct Context: Codable { let profile: CloudConnection; let nativeID: String }
    static func moveQueueChild(_ root: URL) async throws {
        let prefix = "/private/tmp/OpenCommander-NativeQueuedMove-"
        guard root.path.hasPrefix(prefix), UUID(uuidString: String(root.path.dropFirst(prefix.count))) != nil,
              let physical = realpath(root.path, nil) else { throw CloudConnection.failure("cloud_invalid") }
        defer { free(physical) }
        guard String(cString: physical) == root.path else { throw CloudConnection.failure("cloud_invalid") }
        let context: Context
        do {
            let store = try CommanderPrivateStore(root.appendingPathComponent("handoff"))
            guard let data = try store.read("context.json", maximum: 8192) else { throw CloudConnection.failure("cloud_invalid") }
            context = try JSONDecoder().decode(Context.self, from: data)
        }
        guard context.profile.kind == "dropbox", context.profile.remote == "test", context.profile.root.isEmpty,
              context.profile.configPath == root.appendingPathComponent("Provider/NOT-A-REAL-CONFIG").path,
              UUID(uuidString: context.profile.id) != nil, OneDriveClient.validClientID(context.nativeID) else { throw CloudConnection.failure("cloud_invalid") }
        let backend = try Backend(root.appendingPathComponent("Provider"), profile: context.profile), source = backend.client()
        let state = try GraphQueueState.reopen(root.appendingPathComponent("GraphState")); GraphQueueProtocol.state = state
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let native = OneDriveClient(clientID: context.nativeID, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        native.nativeUndoDirectory = root.appendingPathComponent("native-undo")
        let factory = CommanderTransferClientFactory(clouds: { [backend.profile] }, remotes: { [] }, nativeID: { native.clientID }, cloudBrowser: { _ in source }, nativeBrowser: { _ in native })
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("cross")
        let executor = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let saved = try PendingCrossCloudMove.pending(root: roots.crossMoves)
        guard saved.count == 1, saved[0].nativeMoveQueueVersion == 1, saved[0].copyOnly != true,
              saved[0].sourceEndpoint == backend.endpoint, saved[0].endpoint == native.clientID else { throw CloudConnection.failure("cloud_invalid") }
        backend.afterRename = {
            guard !FileManager.default.fileExists(atPath: backend.root.appendingPathComponent("Incoming").path),
                  backend.mutations.count == 2, backend.mutations[0].hasPrefix("copy:Incoming->.OpenCommander-Recovery-"),
                  backend.mutations[1].hasPrefix("rename:Incoming->.OpenCommander-Moved-") else { throw CloudConnection.failure("cloud_invalid") }
            try CommanderPrivateStore(root.appendingPathComponent("handoff")).write(JSONEncoder().encode(backend.mutations), name: "source-retention-committed.json", maximum: 8192)
            print("EXPECTED_KILL own queued move child after committed source retention, before callback"); fflush(stdout)
            guard kill(getpid(), SIGKILL) == 0 else { throw POSIXError(.EIO) }
            while true { pause() }
        }
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress, validateBindings: executor.validateBindings, execute: executor.execute)
        guard queue.snapshot().count == 1, queue.snapshot()[0].state == .paused,
              queue.snapshot()[0].request.checkpoint == saved[0].id else { throw CloudConnection.failure("cloud_invalid") }
        try queue.resume(queue.snapshot()[0].id)
        try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue.snapshot()[0].state) }
        throw NSError(domain: "Queued move child missed source retention kill: " + String(describing: queue.snapshot()[0].failure), code: 1)
    }
    static func queueChild(_ root: URL, replacing: Bool, cancelling: Bool = false) async throws {
        let prefix = "/private/tmp/OpenCommander-NativeQueuedCopy-"
        guard root.path.hasPrefix(prefix), UUID(uuidString: String(root.path.dropFirst(prefix.count))) != nil,
              let physical = realpath(root.path, nil) else { throw CloudConnection.failure("cloud_invalid") }
        defer { free(physical) }
        guard String(cString: physical) == root.path else { throw CloudConnection.failure("cloud_invalid") }
        let context: Context
        do {
            let store = try CommanderPrivateStore(root.appendingPathComponent("handoff"))
            guard let data = try store.read("context.json", maximum: 8192) else { throw CloudConnection.failure("cloud_invalid") }
            context = try JSONDecoder().decode(Context.self, from: data)
        }
        guard context.profile.kind == "drive", context.profile.remote == "test", context.profile.root.isEmpty,
              context.profile.configPath == root.appendingPathComponent("Provider/NOT-A-REAL-CONFIG").path,
              UUID(uuidString: context.profile.id) != nil, OneDriveClient.validClientID(context.nativeID) else { throw CloudConnection.failure("cloud_invalid") }
        let backend = try Backend(root.appendingPathComponent("Provider"), profile: context.profile), source = backend.client()
        let state = try GraphQueueState.reopen(root.appendingPathComponent("GraphState")); GraphQueueProtocol.state = state
        if cancelling { state.heldRenameName = "Incoming" }
        else { state.crashRename = "Incoming"; state.crashPhase = "queued-copy-publication" }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let native = OneDriveClient(clientID: context.nativeID, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        native.nativeUndoDirectory = root.appendingPathComponent("native-undo")
        let factory = CommanderTransferClientFactory(clouds: { [backend.profile] }, remotes: { [] }, nativeID: { native.clientID }, cloudBrowser: { _ in source }, nativeBrowser: { _ in native })
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("cross")
        let executor = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let saved = try PendingCrossCloudMove.pending(root: roots.crossMoves)
        guard saved.count == 1, saved[0].copyOnly == true, saved[0].copyVersionFormat == 1,
              saved[0].sourceEndpoint == backend.endpoint, saved[0].endpoint == native.clientID,
              (saved[0].replacing != nil) == replacing else { throw CloudConnection.failure("cloud_invalid") }
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress,
            reconcileCancellation: { request in
                let result = try await executor.reconcileCancellation(request)
                if cancelling, let result, case .cloud(let record) = result.operations.first, record.actionKey == "copy", record.undo?.sourceRestore == nil,
                   record.undo?.current.folderRetirement != nil {
                    try CommanderPrivateStore(root.appendingPathComponent("handoff")).write(Data("native-copy-cancel-before-receipt".utf8), name: "queued-copy-cancel-before-receipt.txt", maximum: 100)
                    kill(getpid(), SIGKILL)
                }
                return result
            }, validateBindings: executor.validateBindings, execute: executor.execute)
        guard queue.snapshot().count == 1, queue.snapshot()[0].state == .paused,
              queue.snapshot()[0].request.checkpoint == saved[0].id else { throw CloudConnection.failure("cloud_invalid") }
        let id = queue.snapshot()[0].id
        let cancelTask: Task<Void, Error>? = cancelling ? Task { @MainActor in
            try await NativeTreeReplacementQA.wait { state.countHeld() > 0 }
            try queue.control(id, .cancel)
        } : nil
        defer { cancelTask?.cancel() }
        try queue.resume(id)
        try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue.snapshot()[0].state) }
        throw NSError(domain: "Queued copy child did not reach committed publication kill: " + String(describing: queue.snapshot()[0].failure), code: 1)
    }
    static func child(_ root: URL) async throws {
        let prefix = "/private/tmp/OpenCommander-NativeCrossReplacement-"
        guard root.path.hasPrefix(prefix), UUID(uuidString: String(root.path.dropFirst(prefix.count))) != nil,
              let physical = realpath(root.path, nil) else { throw CloudConnection.failure("cloud_invalid") }
        defer { free(physical) }
        // Foundation can spell /private/tmp as /tmp; use the physical POSIX
        // path for this test-only root authority check, as the engine does.
        guard String(cString: physical) == root.path else { throw CloudConnection.failure("cloud_invalid") }
        let context: Context
        do {
            let store = try CommanderPrivateStore(root.appendingPathComponent("handoff"))
            guard let bytes = try store.read("context.json", maximum: 8192) else { throw CloudConnection.failure("cloud_invalid") }
            context = try JSONDecoder().decode(Context.self, from: bytes)
        }
        guard context.profile.kind == "drive", context.profile.remote == "test", context.profile.root.isEmpty,
              context.profile.configPath == root.appendingPathComponent("Provider/NOT-A-REAL-CONFIG").path,
              UUID(uuidString: context.profile.id) != nil, OneDriveClient.validClientID(context.nativeID) else { throw CloudConnection.failure("cloud_invalid") }
        let backend = try Backend(root.appendingPathComponent("Provider"), profile: context.profile)
        let state = try GraphQueueState.reopen(root.appendingPathComponent("GraphState")); GraphQueueProtocol.state = state
        state.crashRename = "Incoming"; state.crashPhase = "cross-publication"
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let native = OneDriveClient(clientID: context.nativeID, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        native.nativeUndoDirectory = root.appendingPathComponent("native-undo")
        let jobs = root.appendingPathComponent("cross"), saved = try PendingCrossCloudMove.pending(root: jobs)
        guard saved.count == 1, saved[0].endpoint == context.nativeID, saved[0].sourceEndpoint == backend.endpoint,
              saved[0].name == "Incoming", saved[0].replacing?.id == "old", saved[0].nativeTreePublication == 1,
              saved[0].nativeReplacingVersion != nil else { throw CloudConnection.failure("cloud_invalid") }
        _ = try await PendingCrossCloudMove.resume(saved[0], source: backend.client(), target: native, root: jobs)
        throw NSError(domain: "Cross-directory child did not reach committed publication kill", code: 1)
    }
    static func run() async throws {
        for mode in ["move", "lost-publication-reply", "publication-child-substituted", "alias-cycle"] {
            let fm = FileManager.default
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeCrossDirectory-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let backend = try Backend(root.appendingPathComponent("Provider"), kind: "dropbox")
            let sourceURL = backend.root.appendingPathComponent("Incoming")
            try fm.createDirectory(at: sourceURL.appendingPathComponent("Empty"), withIntermediateDirectories: true)
            try Data("cross directory Grüße".utf8).write(to: sourceURL.appendingPathComponent("File.txt"))
            try Data("hidden".utf8).write(to: sourceURL.appendingPathComponent(".hidden"))
            let content = try await RemoteContent.snapshotAsync(sourceURL)
            let source = backend.client(), sourceItem = try await source.children(of: nil).first { $0.name == "Incoming" }!
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let native = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            native.nativeUndoDirectory = root.appendingPathComponent("native-undo")
            let jobs = root.appendingPathComponent("cross")
            if mode == "alias-cycle" {
                let storage = try await native.storageEntry("")
                backend.storageAliases = [.init(namespace: storage.namespace, components: ["pRoJeCtS"], relative: ["Incoming"])]
                var refused = false
                do {
                    _ = try await PendingCrossCloudMove.prepare(sourceItem, source: source, target: native, parent: "b", name: "Incoming",
                        sourceLocation: "OwnedSource:/Incoming", destinationLocation: "OwnedTarget:/Incoming", root: jobs)
                } catch { refused = true }
                try NativeTreeReplacementQA.require(refused && state.writes.isEmpty && backend.mutations.isEmpty && !fm.fileExists(atPath: jobs.path),
                    "Aliased source ancestor allowed a native cross-directory cycle")
                print("PASS native cross-directory alias-cycle: resolved provider namespaces and folded ancestor scopes refuse before source/target mutation or durable job creation; own fixture \(root.path)")
                continue
            }
            let job = try await PendingCrossCloudMove.prepare(sourceItem, source: source, target: native, parent: "b", name: "Incoming",
                sourceLocation: "OwnedSource:/Incoming", destinationLocation: "OwnedTarget:/Incoming", root: jobs)
            if mode != "move" {
                state.heldRenameName = "Incoming"
                let task = Task { try await PendingCrossCloudMove.resume(job, source: source, target: native, root: jobs) }
                try await NativeTreeReplacementQA.wait { state.countHeld() > 0 || task.isCancelled }
                task.cancel(); do { _ = try await task.value } catch { }
                state.heldRenameName = nil
                try NativeTreeReplacementQA.require(fm.fileExists(atPath: sourceURL.path), "Lost publication reply retained source before confirmed destination")
                if mode == "publication-child-substituted" {
                    let saved: Data
                    do {
                        let store = try CommanderPrivateStore(PendingCrossCloudMove.folder(job, root: jobs))
                        saved = try store.read("native-publication-v1.json", maximum: 32 * 1024 * 1024)!
                        var json = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
                        json["jobID"] = UUID().uuidString
                        try store.write(JSONSerialization.data(withJSONObject: json), name: "native-publication-v1.json", maximum: 32 * 1024 * 1024)
                    }
                    let before = state.writes.count, sourceBefore = backend.mutations.count
                    var corruptRefused = false
                    do { _ = try await PendingCrossCloudMove.resume(job, source: backend.client(), target: native.independentTransferClient(), root: jobs) } catch { corruptRefused = true }
                    try NativeTreeReplacementQA.require(corruptRefused && state.writes.count == before && backend.mutations.count == sourceBefore, "Changed publication job binding authorized mutation")
                    do { try CommanderPrivateStore(PendingCrossCloudMove.folder(job, root: jobs)).write(saved, name: "native-publication-v1.json", maximum: 32 * 1024 * 1024) }
                    var missing = job; missing.nativeTreePublication = nil
                    var missingRefused = false
                    do { _ = try await PendingCrossCloudMove.resume(missing, source: backend.client(), target: native.independentTransferClient(), root: jobs) } catch { missingRefused = true }
                    try NativeTreeReplacementQA.require(missingRefused && state.writes.count == before && backend.mutations.count == sourceBefore, "Missing outer native format downgraded a typed upload")
                    let tree = state.nodes.values.first { $0.name == "Incoming" && $0.parent == "b" }!
                    let child = state.nodes.values.first { $0.parent == tree.id && $0.data != nil }!
                    state.nodes[child.id]!.parent = "a"
                    state.nodes["foreign-published-child"] = .init(id: "foreign-published-child", name: child.name, parent: tree.id, data: child.data)
                    let writes = state.writes.count, sourceWrites = backend.mutations.count
                    var refused = false
                    do { _ = try await PendingCrossCloudMove.resume(job, source: backend.client(), target: native.independentTransferClient(), root: jobs) } catch { refused = true }
                    try NativeTreeReplacementQA.require(refused && state.writes.count == writes && backend.mutations.count == sourceWrites && fm.fileExists(atPath: sourceURL.path),
                        "Foreign same-byte published child acquired source retention authority")
                    state.nodes[child.id] = child; state.nodes.removeValue(forKey: "foreign-published-child")
                }
            }
            let reopened = try PendingCrossCloudMove.pending(root: jobs)
            try NativeTreeReplacementQA.require(reopened.count == 1, "Cross-directory journal missing on reopen")
            let undo = try await PendingCrossCloudMove.resume(reopened[0], source: backend.client(), target: native.independentTransferClient(), root: jobs)
            try NativeTreeReplacementQA.require(undo.current.folderRetirement != nil && undo.kind == "crossMove" && !fm.fileExists(atPath: sourceURL.path),
                "Cross-directory move did not preserve typed ownership and retain source")
            let targetContent = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata(undo.current.id))
            try NativeTreeReplacementQA.require(targetContent == content && !state.writes.contains("delete"), "Cross-directory publication changed bytes or deleted native data")
            _ = try await PersistentOnlineUndo.undo(undo, client: native.independentTransferClient(), sourceClient: backend.client())
            let restoredContent = try await RemoteContent.snapshotAsync(sourceURL)
            let retainedContent = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata(undo.current.id))
            try NativeTreeReplacementQA.require(restoredContent == content && retainedContent == content && state.nodes[undo.current.id]?.name == undo.current.folderRetirement?.name,
                "Cross-directory Undo lost either complete tree")
            print("PASS native cross-directory \(mode): actual source client/native SDK, saved publication ID/proof, reopened intent, exact hidden/Unicode/empty tree and recoverable Undo; own fixture \(root.path)")
        }
        try await runReplacing()
        try await runCopies()
        try await runQueuedCopies()
        try await runQueuedMoves()
    }
    static func runQueuedMoves(only: Set<String>? = nil) async throws {
        for mode in ["move", "replace", "pause-upload", "lost-retention-reply", "retained-child-substituted", "retained-root-substituted", "retained-namespace-changed", "retained-parent-substituted", "retained-account-changed", "retained-aliases", "move-process-kill", "replace-process-kill", "cancel-retention", "cancel-upload", "cancel-retained-child", "cancel-published", "replace-cancel-published", "replace-cancel-upload"] where only?.contains(mode) != false {
            let fm = FileManager.default, root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeQueuedMove-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let backend = try Backend(root.appendingPathComponent("Provider"), kind: "dropbox")
            let aliasNamespace = "dropbox:" + SHA256.hash(data: Data("owned queued move alias".utf8)).map { String(format: "%02x", $0) }.joined()
            if mode == "retained-aliases" { backend.storageAliases = [.init(namespace: aliasNamespace, components: ["Shared", "Incoming"], relative: ["Incoming"])] }
            let original = backend.root.appendingPathComponent("Incoming")
            try fm.createDirectory(at: original.appendingPathComponent("Empty"), withIntermediateDirectories: true)
            let bytes = Data("queued move Grüße".utf8), hidden = Data("hidden source".utf8)
            try bytes.write(to: original.appendingPathComponent("File.txt")); try hidden.write(to: original.appendingPathComponent(".hidden"))
            let content = try await RemoteContent.snapshotAsync(original), source = backend.client()
            let item = try await source.children(of: nil).first { $0.name == "Incoming" }!
            var state = GraphQueueState(); GraphQueueProtocol.state = state
            if mode.contains("replace") {
                state.nodes["old"] = .init(id: "old", name: "Incoming", parent: "b")
                state.nodes["old-child"] = .init(id: "old-child", name: "Old.txt", parent: "old", data: Data("prior destination".utf8))
            }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let native = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            native.nativeUndoDirectory = root.appendingPathComponent("native-undo")
            let factory = CommanderTransferClientFactory(clouds: { [backend.profile] }, remotes: { [] }, nativeID: { native.clientID }, cloudBrowser: { _ in source }, nativeBrowser: { _ in native })
            var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("cross")
            let executor = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let old = mode.contains("replace") ? try await native.metadata("old") : nil
            var job = try await PendingCrossCloudMove.prepare(item, source: source, target: native, parent: "b", name: "Incoming",
                sourceLocation: "OwnedSource:/Incoming", destinationLocation: "OwnedTarget:/Incoming", replacing: old, root: roots.crossMoves)
            try NativeTreeReplacementQA.require(CloudTransferCheckpoints.queueRecoveryEligible(.crossMove(job), roots: roots, client: factory.client), "Native directory move lacks durable queue admission")
            var request = try await executor.request(.crossMove(job))
            if mode == "move" {
                for missingProof in [true, false] {
                    var invalid = job
                    if missingProof { invalid.providerSource = nil } else { invalid.nativeSourceParentStorage = nil }
                    try NativeTreeReplacementQA.require(!CloudTransferCheckpoints.queueRecoveryEligible(.crossMove(invalid), roots: roots, client: factory.client), "Incomplete move proof selected recovery")
                    var refused = false
                    do { _ = try await executor.request(.crossMove(invalid)) } catch { refused = true }
                    try NativeTreeReplacementQA.require(refused && state.writes.isEmpty && backend.mutations.isEmpty, "Incomplete move proof granted source authority")
                }
            }
            if mode == "retained-aliases" {
                let other = CloudTransferQueue.Request(kind: .crossCopy, checkpoint: UUID(), bindings: request.bindings, source: "OwnedAlias:/Shared/Other", destination: "OwnedOther:/", remote: [.init(namespace: aliasNamespace, components: ["Shared", "Other"], writing: false)], local: [])
                try NativeTreeReplacementQA.require(request.conflicts(other), "Directory move failed to reserve aliased provider namespace")
            }
            if mode == "pause-upload" || mode == "cancel-upload" || mode == "replace-cancel-upload" { state.holdUploadNumber = 1 }
            if mode.hasSuffix("cancel-published") { state.heldRenameName = "Incoming" }
            let retentionPause = mode == "lost-retention-reply" || mode.hasPrefix("retained-") || mode == "cancel-retention" || mode == "cancel-retained-child"
            if retentionPause { backend.held = true; backend.heldOperation = "rename" }
            var queue: CloudTransferQueue? = try .init(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress, reconcileCancellation: executor.reconcileCancellation, validateBindings: executor.validateBindings, execute: executor.execute)
            var id = try queue!.enqueue(request)
            if mode.hasSuffix("cancel-published") || mode == "replace-cancel-upload" {
                try await NativeTreeReplacementQA.wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
                try NativeTreeReplacementQA.require(state.countHeld() > 0, "Native move target Cancel missed publication/upload boundary")
                let writes = state.writes.count, sourceWrites = backend.mutations.count
                try queue!.control(id, .cancel); try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
                try NativeTreeReplacementQA.require(state.writes.count == writes && backend.mutations.count == sourceWrites && fm.fileExists(atPath: original.path), "Native move target Cancel changed original source or provider")
                state.heldRenameName = nil; state.holdUploadNumber = nil
                if mode == "replace-cancel-upload" {
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true && queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget && (try queue!.result(id)) == nil, "Incomplete replacing move lost native backup recovery")
                    try queue!.resume(id)
                } else { try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Committed native move target lost target-only copy receipt") }
            } else if mode.contains("process-kill") {
                try queue!.control(id, .pause); try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }
                queue = nil
                try NativeTreeReplacementQA.require(state.writes.isEmpty && backend.mutations.isEmpty, "Parent queue mutated provider before child launch")
                do {
                    try fm.createDirectory(at: root.appendingPathComponent("GraphState"), withIntermediateDirectories: false)
                    state.providerStore = try CommanderPrivateStore(root.appendingPathComponent("GraphState/provider"))
                    try state.persist(); state.providerStore = nil
                    try CommanderPrivateStore(root.appendingPathComponent("handoff")).write(JSONEncoder().encode(Context(profile: backend.profile, nativeID: native.clientID)), name: "context.json", maximum: 8192)
                }
                let process = Process(); process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); process.arguments = ["--native-move-queue-child", root.path, "retention"]
                try process.run()
                for _ in 0..<1200 { if !process.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit(); throw NSError(domain: "Queued move child timed out", code: 1) }
                process.waitUntilExit()
                try NativeTreeReplacementQA.require(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL, "Queued move child missed actual source-retention kill")
                state = try GraphQueueState.reopen(root.appendingPathComponent("GraphState")); GraphQueueProtocol.state = state
                do {
                    let store = try CommanderPrivateStore(root.appendingPathComponent("handoff"))
                    guard let data = try store.read("source-retention-committed.json", maximum: 8192) else { throw CloudConnection.failure("cloud_invalid") }
                    backend.mutations = try JSONDecoder().decode([String].self, from: data)
                }
                let saved = try PendingOnlineMove.pending(root: PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("move"))
                try NativeTreeReplacementQA.require(saved.count == 1 && backend.mutations.count == 2 && backend.mutations[0].hasPrefix("copy:Incoming->.OpenCommander-Recovery-") && backend.mutations[1] == "rename:Incoming->" + saved[0].recoveryName && !fm.fileExists(atPath: original.path), "Actual queued move kill lost source intent or committed retention")
                let moveFile = PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("move/" + saved[0].id.uuidString + ".json")
                try NativeTreeReplacementQA.require((try fm.attributesOfItem(atPath: moveFile.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600, "Source retention intent is not private")
                let resumed = try await executor.request(.crossMove(job))
                try NativeTreeReplacementQA.require(resumed == request, "Actual source-retention kill changed immutable authority")
                let reads = state.graphRequests, sourceReads = backend.listRequests, writes = state.writes.count
                queue = try .init(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress, reconcileCancellation: executor.reconcileCancellation, validateBindings: executor.validateBindings, execute: executor.execute)
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].state == .paused && state.graphRequests == reads && backend.listRequests == sourceReads, "Actual killed move auto-started or contacted provider while reopening")
                try queue!.resume(id)
                try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed && state.writes.count == writes && backend.mutations.count == 2, "Actual killed move repeated publication/retention or failed")
            } else if mode == "cancel-upload" {
                try await NativeTreeReplacementQA.wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
                try NativeTreeReplacementQA.require(state.countHeld() > 0, "Early Cancel missed upload")
                let writes = state.writes.count
                try queue!.control(id, .cancel)
                try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state != .running }
                let untouched = try await RemoteContent.snapshotAsync(original)
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .cancelled && queue!.snapshot()[0].canForget &&
                    queue!.snapshot()[0].cancellationRecoveryRequired != true && untouched == content && backend.mutations.isEmpty && state.writes.count == writes &&
                    (try queue!.result(id)) == nil, "Early Cancel continued source retirement/publication or fabricated receipt")
                let cancelledID = id
                try queue!.forget(id); queue = nil; state.holdUploadNumber = nil
                let pending = try PendingCrossCloudMove.pending(root: roots.crossMoves)
                try NativeTreeReplacementQA.require(pending.count == 1 && pending[0].id == job.id, "Removing cancelled card discarded owned provider recovery journal")
                queue = try .init(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress, reconcileCancellation: executor.reconcileCancellation, validateBindings: executor.validateBindings, execute: executor.execute)
                try NativeTreeReplacementQA.require(queue!.snapshot().isEmpty, "Cancelled card removal did not persist")
                let retiredCheckpoint = job.id
                var replayRefused = false; do { _ = try queue!.enqueue(request) } catch { replayRefused = true }
                try NativeTreeReplacementQA.require(replayRefused && queue!.ownsCheckpoint(retiredCheckpoint), "Removed Cancel was re-admitted as its old intent")
                // A new explicit transfer starts from a fresh source snapshot
                // and nonce; it must not revive the cancelled/frozen intent.
                job = try await PendingCrossCloudMove.prepare(source.metadata(item.id), source: source, target: native,
                    parent: "b", name: "Incoming", sourceLocation: "OwnedSource:/Incoming", destinationLocation: "OwnedTarget:/Incoming", root: roots.crossMoves)
                request = try await executor.request(.crossMove(job))
                try NativeTreeReplacementQA.require(job.id != retiredCheckpoint && queue!.ownsCheckpoint(retiredCheckpoint), "New explicit transfer lost cancelled ownership or reused old intent")
                id = try queue!.enqueue(request)
                try NativeTreeReplacementQA.require(id != cancelledID, "New explicit transfer reused removed card identity")
            } else if mode == "cancel-retention" || mode == "cancel-retained-child" {
                try await NativeTreeReplacementQA.wait { !backend.callbacks.isEmpty || queue!.snapshot()[0].state == .failed }
                try NativeTreeReplacementQA.require(!backend.callbacks.isEmpty && !fm.fileExists(atPath: original.path), "Cancel test missed committed source retention")
                let held = root.appendingPathComponent("HeldOriginalRetainedChild")
                var retainedChild: URL?
                if mode == "cancel-retained-child" {
                    let saved = try PendingOnlineMove.pending(root: PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("move"))
                    try NativeTreeReplacementQA.require(saved.count == 1, "Cancel child test lost source intent")
                    let child = backend.root.appendingPathComponent(saved[0].recoveryName + "/File.txt")
                    retainedChild = child; try fm.moveItem(at: child, to: held); try fm.copyItem(at: held, to: child)
                }
                let writes = state.writes.count, sourceWrites = backend.mutations.count
                try queue!.control(id, .cancel)
                try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
                backend.held = false
                if let child = retainedChild {
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true &&
                        queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget &&
                        state.writes.count == writes && backend.mutations.count == sourceWrites && (try queue!.result(id)) == nil,
                        "Ambiguous cancelled source lost recovery authority or mutated provider")
                    var refused = false
                    do { try queue!.control(id, .cancel) } catch { refused = true }
                    try NativeTreeReplacementQA.require(refused && queue!.snapshot()[0].state == .failed, "Repeated Cancel discarded unresolved source recovery")
                    queue = nil
                    let reads = state.graphRequests, sourceReads = backend.listRequests
                    queue = try .init(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress, reconcileCancellation: executor.reconcileCancellation, validateBindings: executor.validateBindings, execute: executor.execute)
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].cancellationRecoveryRequired == true && queue!.snapshot()[0].holdsReservation &&
                        state.graphRequests == reads && backend.listRequests == sourceReads, "Unknown Cancel recovery lost reservation or auto-read provider after reopen")
                    try fm.removeItem(at: child); try fm.moveItem(at: held, to: child)
                    try queue!.resume(id)
                } else {
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed && state.writes.count == writes && backend.mutations.count == sourceWrites,
                        "Cancelled already-retained move discarded completion/Undo or repeated mutation")
                }
            } else if mode == "pause-upload" || retentionPause {
                try await NativeTreeReplacementQA.wait { state.countHeld() > 0 || !backend.callbacks.isEmpty || queue!.snapshot()[0].state == .failed }
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state != .failed, "Queued move failed before owned interruption: " + String(describing: queue!.snapshot()[0].failure))
                try queue!.control(id, .pause); try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }
                queue = nil; state.holdUploadNumber = nil; backend.held = false
                if retentionPause { try NativeTreeReplacementQA.require(!fm.fileExists(atPath: original.path), "Retention was not committed before lost callback") }
                if mode.hasPrefix("retained-") && mode != "retained-aliases" {
                    let saved = try PendingOnlineMove.pending(root: PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("move"))
                    try NativeTreeReplacementQA.require(saved.count == 1, "Lost retention has no saved source intent")
                    let retained = backend.root.appendingPathComponent(saved[0].recoveryName)
                    let replaced = mode.contains("parent") ? backend.root : mode.contains("child") ? retained.appendingPathComponent("File.txt") : retained
                    let held = mode.contains("parent") ? root.appendingPathComponent("HeldProviderOriginal") : backend.root.appendingPathComponent("HeldRetainedOriginal")
                    let oldNamespace = backend.storageNamespaceSeed
                    let oldAccount = backend.account
                    if mode.contains("namespace") { backend.storageNamespaceSeed = "foreign namespace" }
                    else if mode.contains("account") { backend.account = "foreign account" }
                    else { try fm.moveItem(at: replaced, to: held); try fm.copyItem(at: held, to: replaced) }
                    let writes = state.writes.count, sourceWrites = backend.mutations.count
                    var refused = false
                    do { _ = try await executor.request(.crossMove(job)) } catch { refused = true }
                    try NativeTreeReplacementQA.require(refused && state.writes.count == writes && backend.mutations.count == sourceWrites,
                        "Retained source substitution changed queue authority without refusal: " + mode)
                    if mode.contains("namespace") { backend.storageNamespaceSeed = oldNamespace }
                    else if mode.contains("account") { backend.account = oldAccount }
                    else { try fm.removeItem(at: replaced); try fm.moveItem(at: held, to: replaced) }
                }
                let resumedRequest = try await executor.request(.crossMove(job))
                try NativeTreeReplacementQA.require(resumedRequest == request, "Legitimate source retention changed immutable move reservation")
                let reads = state.graphRequests, sourceReads = backend.listRequests
                queue = try .init(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress, reconcileCancellation: executor.reconcileCancellation, validateBindings: executor.validateBindings, execute: executor.execute)
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .paused && queue!.snapshot()[0].id == id && state.graphRequests == reads && backend.listRequests == sourceReads,
                    "Queued move reopen auto-started, changed ID or read a provider")
                try queue!.resume(id)
            }
            try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Queued directory move failed: " + String(describing: queue!.snapshot()[0].failure))
            guard case .cloud(let record) = try queue!.result(id)!.operations[0], let undo = record.undo else { throw CloudConnection.failure("cloud_invalid") }
            let progress = queue!.snapshot()[0].progress
            if mode.hasSuffix("cancel-published") {
                try NativeTreeReplacementQA.require(record.actionKey == "copy" && undo.sourceRestore == nil && fm.fileExists(atPath: original.path) && backend.mutations.isEmpty, "Native target-only Cancel fabricated source move")
            } else {
                try NativeTreeReplacementQA.require(record.actionKey == "move" && undo.kind == "crossMove" && undo.sourceRestore?.recovery.providerSourceIdentity != nil && !fm.fileExists(atPath: original.path) && backend.mutations.filter { $0.hasPrefix("rename:") }.count == 1, "Queued move lost identity or repeated retention")
            }
            try NativeTreeReplacementQA.require(progress.bytes == Int64(bytes.count + hidden.count) && progress.total == progress.bytes && progress.files == 2 && progress.fileTotal == 2, "Queued move/cancel lost aggregate progress")
            let published = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata(undo.current.id))
            try NativeTreeReplacementQA.require(published == content, "Queued move target differs")
            do {
                let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
                try await executor.commitCompleted(queue!, id: id) { key, operations in _ = try history.acceptCloud(id: key, operations: operations) }
            }
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history")).snapshot()
            guard case .cloud(let saved) = history.history[0], let savedUndo = saved.undo else { throw CloudConnection.failure("cloud_invalid") }
            try NativeTreeReplacementQA.require(savedUndo == undo && queue!.snapshot()[0].historyCommitted == true, "Move History lost source identity or cleanup acknowledgment")
            _ = try await PersistentOnlineUndo.undo(savedUndo, client: native.independentTransferClient(), sourceClient: backend.client())
            let restored = try await RemoteContent.snapshotAsync(original)
            try NativeTreeReplacementQA.require(restored == content && !state.writes.contains("delete"), "Queued directory move Undo lost source")
            let retainedNew = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata(undo.current.id))
            try NativeTreeReplacementQA.require(retainedNew == content, "Queued directory move Undo lost complete new target")
            if mode.contains("replace") {
                let restoredOld = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata("old"))
                try NativeTreeReplacementQA.require(restoredOld == ["": "directory", "Old.txt": "sha256:" + Data(SHA256.hash(data: Data("prior destination".utf8))).base64EncodedString()] && state.nodes["old"]?.name == "Incoming", "Queued replacing move Undo lost old target")
            }
            let writes = state.writes.count, sourceWrites = backend.mutations.count
            _ = try await PersistentOnlineUndo.undo(savedUndo, client: native.independentTransferClient(), sourceClient: backend.client())
            try NativeTreeReplacementQA.require(state.writes.count == writes && backend.mutations.count == sourceWrites, "Queued move Undo replayed mutation")
            print("PASS native directory queue \(mode): original/retained source identity, stable immutable reservations, pause/reopen, aggregate progress, History cleanup and two-sided Undo; own fixture \(root.path)")
        }
    }
    static func runQueuedCopies(only: Set<String>? = nil) async throws {
        for mode in ["queue-copy", "queue-replace", "queue-pause", "queue-frozen-source-removed", "queue-frozen-source-changed", "queue-export", "queue-process-kill", "queue-replace-process-kill", "queue-cancel-published", "queue-replace-cancel-published", "queue-replace-cancel-partial", "queue-cancel-foreign-child", "queue-replace-cancel-foreign-child", "queue-cancel-source-removed", "queue-cancel-process-kill", "queue-replace-cancel-process-kill"] where only?.contains(mode) != false {
            let fm = FileManager.default, root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeQueuedCopy-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let backend = try Backend(root.appendingPathComponent("Provider"), kind: "drive")
            let sourceURL = backend.root.appendingPathComponent("Incoming"), sourceFile = sourceURL.appendingPathComponent("Document.docx")
            try fm.createDirectory(at: sourceURL.appendingPathComponent("Empty"), withIntermediateDirectories: true)
            let bytes = Data("queued copy Grüße".utf8), hidden = Data("hidden".utf8)
            try bytes.write(to: sourceFile); try hidden.write(to: sourceURL.appendingPathComponent(".hidden"))
            if mode == "queue-export" { backend.exportNames.insert("Document.docx") }
            let content = try await RemoteContent.snapshotAsync(sourceURL), source = backend.client()
            let item = try await source.children(of: nil).first { $0.name == "Incoming" }!
            var state = GraphQueueState(); GraphQueueProtocol.state = state
            if mode.contains("replace") {
                state.nodes["old"] = .init(id: "old", name: "Incoming", parent: "b")
                state.nodes["old-child"] = .init(id: "old-child", name: "Old.txt", parent: "old", data: Data("prior target".utf8))
            }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let native = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            native.nativeUndoDirectory = root.appendingPathComponent("native-undo")
            let factory = CommanderTransferClientFactory(clouds: { [backend.profile] }, remotes: { [] }, nativeID: { native.clientID }, cloudBrowser: { _ in source }, nativeBrowser: { _ in native })
            var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("cross")
            let executor = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let old = mode.contains("replace") ? try await native.metadata("old") : nil
            let job = try await PendingCrossCloudMove.prepare(item, source: source, target: native, parent: "b", name: "Incoming",
                sourceLocation: "OwnedSource:/Incoming", destinationLocation: "OwnedTarget:/Incoming", replacing: old, move: false, root: roots.crossMoves)
            try NativeTreeReplacementQA.require(CloudTransferCheckpoints.queueRecoveryEligible(.crossMove(job), roots: roots, client: factory.client), "Native directory copy is not eligible for durable queue")
            if mode == "queue-copy" {
                var missing = job; missing.nativeSourceStorage = nil
                try NativeTreeReplacementQA.require(!CloudTransferCheckpoints.queueRecoveryEligible(.crossMove(missing), roots: roots, client: factory.client), "Missing source storage proof selected queue recovery")
                var refused = false
                do { _ = try await executor.request(.crossMove(missing)) } catch { refused = true }
                try NativeTreeReplacementQA.require(refused && state.writes.isEmpty && backend.mutations.isEmpty, "Missing source storage proof granted queue authority")
                let heldSource = backend.root.appendingPathComponent("HeldOriginal")
                try fm.moveItem(at: sourceURL, to: heldSource)
                try fm.copyItem(at: heldSource, to: sourceURL)
                refused = false
                do { _ = try await executor.request(.crossMove(job)) } catch { refused = true }
                try NativeTreeReplacementQA.require(refused && state.writes.isEmpty && backend.mutations.isEmpty,
                    "Source replacement before frozen download inherited old queue authority")
                try fm.removeItem(at: sourceURL); try fm.moveItem(at: heldSource, to: sourceURL)
                let file = try await source.children(of: item.id).first { $0.name == "Document.docx" }!
                let legacy = try await PendingCrossCloudMove.prepare(file, source: source, target: native, parent: "b", name: "Legacy.txt",
                    sourceLocation: "OwnedSource:/Incoming/Document.docx", destinationLocation: "OwnedTarget:/Legacy.txt", move: false, root: roots.crossMoves)
                try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: PendingCrossCloudMove.folder(legacy, root: roots.crossMoves).appendingPathComponent("job.json").path)
                let oldRequest = try await executor.request(.crossMove(legacy)), oldHint = try executor.recoverProgress(oldRequest)
                try NativeTreeReplacementQA.require(oldHint == nil, "Legacy flat-copy permissions were rejected by native tree progress recovery")
            }
            let request = try await executor.request(.crossMove(job))
            let pausing = mode == "queue-pause" || mode.contains("frozen-source")
            let cancelling = mode.contains("cancel")
            if pausing || mode.hasSuffix("cancel-partial") { state.holdUploadNumber = 1 }
            if cancelling && !mode.hasSuffix("cancel-partial") { state.heldRenameName = "Incoming" }
            var queue: CloudTransferQueue? = try .init(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress, reconcileCancellation: executor.reconcileCancellation, validateBindings: executor.validateBindings, execute: executor.execute)
            let id = try queue!.enqueue(request)
            if cancelling && !mode.contains("process-kill") {
                try await NativeTreeReplacementQA.wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
                try NativeTreeReplacementQA.require(state.countHeld() > 0, "Native target Cancel missed held publication")
                let savedNodes = state.nodes
                if mode.contains("foreign-child") {
                    guard let original = state.nodes.values.first(where: { $0.data == bytes }) else { throw CloudConnection.failure("cloud_invalid") }
                    var clone = original; clone.id = "foreign-same-byte-child"; state.nodes.removeValue(forKey: original.id); state.nodes[clone.id] = clone
                }
                if mode.hasSuffix("source-removed") { try fm.removeItem(at: sourceURL) }
                let writes = state.writes.count, sourceWrites = backend.mutations.count
                try queue!.control(id, .cancel)
                try await NativeTreeReplacementQA.wait { ![.running, .queued].contains(queue!.snapshot()[0].state) }
                try NativeTreeReplacementQA.require(state.writes.count == writes && backend.mutations.count == sourceWrites, "Native target Cancel reconciliation mutated provider")
                state.heldRenameName = nil; state.holdUploadNumber = nil
                if mode.contains("foreign-child") || mode.hasSuffix("cancel-partial") {
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true && queue!.snapshot()[0].holdsReservation && !queue!.snapshot()[0].canForget && (try queue!.result(id)) == nil, "Foreign/partial native target lost recovery ownership")
                    if mode.contains("foreign-child") { state.nodes = savedNodes }
                    queue = nil; let reads = state.graphRequests, sourceReads = backend.listRequests
                    queue = try .init(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress, reconcileCancellation: executor.reconcileCancellation, validateBindings: executor.validateBindings, execute: executor.execute)
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].cancellationRecoveryRequired == true && state.graphRequests == reads && backend.listRequests == sourceReads, "Failed native Cancel lost marker or started provider reads on reopen")
                    try queue!.resume(id)
                } else {
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed && (try queue!.result(id)) != nil, "Native target published copy lost receipt after Cancel")
                }
            } else if mode.contains("process-kill") {
                try queue!.control(id, .pause); try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }
                queue = nil
                try NativeTreeReplacementQA.require(state.writes.isEmpty && backend.mutations.isEmpty, "Parent queue performed provider mutation before child launch")
                do {
                    try fm.createDirectory(at: root.appendingPathComponent("GraphState"), withIntermediateDirectories: false)
                    state.providerStore = try CommanderPrivateStore(root.appendingPathComponent("GraphState/provider"))
                    try state.persist(); state.providerStore = nil
                    try CommanderPrivateStore(root.appendingPathComponent("handoff")).write(JSONEncoder().encode(Context(profile: backend.profile, nativeID: native.clientID)), name: "context.json", maximum: 8192)
                }
                let process = Process(); process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                process.arguments = ["--native-directory-queue-child", root.path, (cancelling ? "cancel-" : "") + (mode.contains("replace") ? "replace" : "copy")]
                try process.run()
                for _ in 0..<1200 { if !process.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit(); throw NSError(domain: "Queued copy child timed out", code: 1) }
                process.waitUntilExit()
                try NativeTreeReplacementQA.require(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL, "Queued copy child missed actual kill boundary")
                state = try GraphQueueState.reopen(root.appendingPathComponent("GraphState")); GraphQueueProtocol.state = state
                if cancelling {
                    let store = try CommanderPrivateStore(root.appendingPathComponent("handoff"))
                    try NativeTreeReplacementQA.require(try store.read("queued-copy-cancel-before-receipt.txt", maximum: 100) == Data("native-copy-cancel-before-receipt".utf8), "Native Cancel child missed receipt boundary")
                } else {
                    try NativeTreeReplacementQA.require(try state.providerStore!.read("queued-copy-publication-committed.txt", maximum: 100) == Data("queued-copy-publication".utf8), "Queued copy death marker missing")
                }
                try NativeTreeReplacementQA.require(state.nodes.values.filter { $0.parent == "b" && $0.name == "Incoming" }.count == 1 && fm.fileExists(atPath: sourceURL.path), "Publication death lost visible new tree or modified source")
                if mode.contains("replace") { try Data("later source after child death".utf8).write(to: sourceFile) }
                else { try fm.removeItem(at: sourceURL) }
                let reads = state.graphRequests, sourceReads = backend.listRequests
                queue = try .init(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress,
                    reconcileCancellation: executor.reconcileCancellation, validateBindings: executor.validateBindings, execute: { request, progress in
                        guard !cancelling else { throw NSError(domain: "Cold native Cancel used ordinary executor", code: 1) }
                        return try await executor.execute(request, progress: progress)
                    })
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].state == .paused && state.graphRequests == reads && backend.listRequests == sourceReads,
                    "Actual child recovery auto-started, changed queue ID or contacted provider")
                if cancelling { try NativeTreeReplacementQA.require(queue!.snapshot()[0].coldCancellationRecovery == true && !queue!.snapshot()[0].canForget, "Cold native Cancel lost persistent reconciliation marker") }
                let writes = state.writes.count
                try queue!.resume(id)
                try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed && state.writes.count == writes, "Actual child recovery repeated publication or failed after frozen source change")
            } else if pausing {
                try await NativeTreeReplacementQA.wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
                try NativeTreeReplacementQA.require(state.countHeld() > 0, "Queued directory copy failed before upload pause")
                try queue!.control(id, .pause); try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }
                queue = nil; state.holdUploadNumber = nil
                if mode.contains("removed") { try fm.removeItem(at: sourceURL) }
                if mode.contains("changed") { try Data("later revision stays".utf8).write(to: sourceFile) }
                if mode.contains("changed") {
                    let account = backend.account, writes = state.writes.count
                    backend.account = "changed-account"
                    var refused = false
                    do { _ = try await executor.request(.crossMove(job)) } catch { refused = true }
                    try NativeTreeReplacementQA.require(refused && state.writes.count == writes, "Frozen source weakened account binding")
                    backend.account = account
                }
                let resumedRequest = try await executor.request(.crossMove(job))
                try NativeTreeReplacementQA.require(resumedRequest == request, "Frozen source change altered immutable queue authority")
                if mode == "queue-pause" {
                    // Simulate an unclean queue index with an older display
                    // hint; this is local recovery coverage, not a process kill.
                    let store = try CommanderPrivateStore(root.appendingPathComponent("queue"))
                    let bytes = try store.read("queue-v1.json", maximum: 4 * 1024 * 1024)!
                    var json = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
                    var jobs = json["jobs"] as! [[String: Any]]
                    jobs[0]["state"] = "running"; jobs[0].removeValue(forKey: "requested")
                    jobs[0]["progress"] = ["phase": "preparing", "bytes": 0]
                    json["jobs"] = jobs
                    try store.write(JSONSerialization.data(withJSONObject: json), name: "queue-v1.json", maximum: 4 * 1024 * 1024)
                }
                let graphReads = state.graphRequests, sourceReads = backend.listRequests
                queue = try .init(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress, validateBindings: executor.validateBindings, execute: executor.execute)
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .paused && queue!.snapshot()[0].id == id, "Queue reopen auto-started or changed directory copy")
                if mode == "queue-pause" {
                    try NativeTreeReplacementQA.require(queue!.snapshot()[0].progress.total == Int64(bytes.count + hidden.count) && queue!.snapshot()[0].progress.fileTotal == 2 && state.graphRequests == graphReads && backend.listRequests == sourceReads,
                        "Cross-directory crash display recovery lost totals or contacted provider")
                }
                try queue!.resume(id)
            }
            try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Queued native directory copy failed: " + String(describing: queue!.snapshot()[0].failure))
            let progress = queue!.snapshot()[0].progress, total = Int64(bytes.count + hidden.count)
            try NativeTreeReplacementQA.require(progress.bytes == total && progress.total == total && progress.files == 2 && progress.fileTotal == 2, "Queued directory copy lost overall byte/file progress")
            guard case .cloud(let record) = try queue!.result(id)!.operations[0], let undo = record.undo else { throw CloudConnection.failure("cloud_invalid") }
            let actual = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata(undo.current.id))
            try NativeTreeReplacementQA.require(actual == content && undo.sourceRestore == nil && backend.mutations.isEmpty, "Queued directory copy changed source or historical bytes")
            let currentSource = fm.fileExists(atPath: sourceURL.path) ? try await RemoteContent.snapshotAsync(sourceURL) : nil
            do {
                let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
                try await executor.commitCompleted(queue!, id: id) { key, operations in _ = try history.acceptCloud(id: key, operations: operations) }
            }
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history")).snapshot()
            guard case .cloud(let saved) = history.history[0], let savedUndo = saved.undo else { throw CloudConnection.failure("cloud_invalid") }
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].historyCommitted == true && savedUndo == undo, "Queued directory completion lost History/cleanup acknowledgment")
            _ = try await PersistentOnlineUndo.undo(savedUndo, client: native.independentTransferClient())
            let afterSource = fm.fileExists(atPath: sourceURL.path) ? try await RemoteContent.snapshotAsync(sourceURL) : nil
            try NativeTreeReplacementQA.require(afterSource == currentSource && backend.mutations.isEmpty && !state.writes.contains("delete"), "Queued copy Undo changed source or deleted native folder")
            print("PASS native directory \(mode): actual factory/application queue, immutable source scopes after freeze, pause/reopen, overall byte/file totals, History commit/cleanup and typed Undo; own fixture \(root.path)")
        }
    }
    static func runCopies() async throws {
        for mode in ["copy", "copy-root", "copy-replace", "copy-freeze-source-removed", "copy-replace-freeze-source-changed", "copy-google-export", "copy-google-export-changed"] {
            let fm = FileManager.default, root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeCrossCopy-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let backend = try Backend(root.appendingPathComponent("Provider"), kind: "drive")
            let sourceURL = backend.root.appendingPathComponent("Incoming"), sourceFile = sourceURL.appendingPathComponent("Document.docx")
            try fm.createDirectory(at: sourceURL.appendingPathComponent("Empty"), withIntermediateDirectories: true)
            let bytes = Data("generated export/copy Grüße".utf8)
            try bytes.write(to: sourceFile); try Data("hidden".utf8).write(to: sourceURL.appendingPathComponent(".hidden"))
            let original = try await RemoteContent.snapshotAsync(sourceURL)
            if mode.contains("google-export") { backend.exportNames.insert("Document.docx") }
            let source = backend.client(), item = try await source.children(of: nil).first { $0.name == "Incoming" }!
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            let replacing = mode.contains("replace")
            if replacing {
                state.nodes["old"] = .init(id: "old", name: "Incoming", parent: "b")
                state.nodes["old-child"] = .init(id: "old-child", name: "Old.txt", parent: "old", data: Data("prior target".utf8))
            }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let native = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            native.nativeUndoDirectory = root.appendingPathComponent("native-undo")
            let prior = replacing ? try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata("old")) : nil
            let old = replacing ? try await native.metadata("old") : nil, jobs = root.appendingPathComponent("cross")
            let parent: String? = mode == "copy-root" ? nil : "b"
            let job = try await PendingCrossCloudMove.prepare(item, source: source, target: native, parent: parent, name: "Incoming",
                sourceLocation: "OwnedSource:/Incoming", destinationLocation: "OwnedTarget:/Incoming", replacing: old, move: false, root: jobs)
            if mode == "copy" {
                for damage in ["move", "missing-format", "unknown-format"] {
                    var changed = job
                    if damage == "move" { changed.copyOnly = false }
                    else { changed.copyVersionFormat = damage == "missing-format" ? nil : 99 }
                    var refused = false
                    do { _ = try await PendingCrossCloudMove.resume(changed, source: backend.client(), target: native.independentTransferClient(), root: jobs) } catch { refused = true }
                    try NativeTreeReplacementQA.require(refused && state.writes.isEmpty && backend.mutations.isEmpty,
                        "Read-only copy capability changed role/format without refusal: " + damage)
                }
            }
            if mode.contains("freeze-source") {
                var frozen = false
                let task = Task { try await PendingCrossCloudMove.resume(job, source: source, target: native, root: jobs, checkpoint: { phase in
                    if phase == "download-frozen" { frozen = true; withUnsafeCurrentTask { $0?.cancel() } }
                }) }
                do { _ = try await task.value } catch { }
                try NativeTreeReplacementQA.require(frozen && state.writes.isEmpty && backend.mutations.isEmpty, "Copy did not stop after complete private download before provider mutation")
                if mode.contains("removed") { try fm.removeItem(at: sourceURL) }
                else { try Data("later source revision must remain".utf8).write(to: sourceFile) }
            }
            if mode == "copy-google-export-changed" {
                backend.afterExport = { try Data("changed while exporting".utf8).write(to: sourceFile) }
                var refused = false
                do { _ = try await PendingCrossCloudMove.resume(job, source: source, target: native, root: jobs) } catch { refused = true }
                try NativeTreeReplacementQA.require(refused && state.writes.isEmpty && backend.mutations.isEmpty, "Changing native export was published or mutated original")
                backend.afterExport = nil; try bytes.write(to: sourceFile)
            }
            let currentSource = fm.fileExists(atPath: sourceURL.path) ? try await RemoteContent.snapshotAsync(sourceURL) : nil
            let reopened = try PendingCrossCloudMove.pending(root: jobs)
            try NativeTreeReplacementQA.require(reopened.count == 1, "Directory copy intent lost on reopen")
            let undo = try await PendingCrossCloudMove.resume(reopened[0], source: backend.client(), target: native.independentTransferClient(), root: jobs)
            let published = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata(undo.current.id))
            if mode == "copy-root" {
                let rootID = try await native.metadata(nil).id
                try NativeTreeReplacementQA.require(undo.current.parent == rootID, "Copy to drive root lost actual native parent identity")
            }
            try NativeTreeReplacementQA.require(published == original && undo.current.folderRetirement != nil && undo.sourceRestore == nil && backend.mutations.isEmpty && !state.writes.contains("delete"), "Directory copy lost historical bytes, typed ownership or read-only source semantics")
            try NativeTreeReplacementQA.require(undo.kind == (replacing ? "replacement" : "remove") && (!replacing || undo.nativeReplacement != nil), "Directory copy lost replacing/new operation role")
            if mode.contains("google-export") { try NativeTreeReplacementQA.require(backend.exports > 0, "Native document copy did not use export-aware source download") }
            if mode == "copy-google-export" {
                let downloads = PendingCrossCloudMove.folder(job, root: jobs).appendingPathComponent("download")
                let saved = try PendingCloudDownload.pending(root: downloads)
                try NativeTreeReplacementQA.require(saved.count == 1 && saved[0].copyVersionFormat == 1, "Export copy download lost read-only role")
                var promoted = saved[0]; promoted.move = true
                let exports = backend.exports, writes = state.writes.count
                var refused = false
                do { _ = try await PendingCloudDownload.completeMove(promoted, client: backend.client(), sourceLocation: "OwnedSource:/Incoming", root: downloads) } catch { refused = true }
                try NativeTreeReplacementQA.require(refused && exports == backend.exports && state.writes.count == writes && backend.mutations.isEmpty,
                    "Export copy snapshot was promoted into source retirement authority")
            }
            do {
                let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
                _ = try history.acceptCloud(id: job.id, operations: [.cloud(record: .init(action: "Copy", source: "OwnedSource:/Incoming", destination: "OwnedTarget:/Incoming", undo: undo))])
            }
            try PendingCrossCloudMove.finish(job, root: jobs)
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history")).snapshot()
            guard case .cloud(let record) = history.history[0], let saved = record.undo else { throw CloudConnection.failure("cloud_invalid") }
            _ = try await PersistentOnlineUndo.undo(saved, client: native.independentTransferClient())
            let after = fm.fileExists(atPath: sourceURL.path) ? try await RemoteContent.snapshotAsync(sourceURL) : nil
            let retained = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata(undo.current.id))
            try NativeTreeReplacementQA.require(after == currentSource && retained == original && backend.mutations.isEmpty, "Directory copy Undo changed source or lost historical tree")
            if let prior {
                let restored = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata("old"))
                try NativeTreeReplacementQA.require(restored == prior && state.nodes["old"]?.name == "Incoming", "Directory replacing copy Undo lost old target")
            }
            print("PASS native cross-directory \(mode): read-only frozen source/export, original copy bytes after source edits/removal, independent intent/History and typed Undo after job cleanup; own fixture \(root.path)")
        }
        try await copySnapshotScaling()
    }
    static func copySnapshotScaling() async throws {
        for count in [100, 200] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-CopySnapshot-" + UUID().uuidString)
            let backend = try Backend(root.appendingPathComponent("Provider"), kind: "drive")
            let folder = backend.root.appendingPathComponent("Wide")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for index in 0..<count { try Data("entry \(index)".utf8).write(to: folder.appendingPathComponent("Entry-\(index).txt")) }
            let source = backend.client(), item = try await source.children(of: nil).first { $0.name == "Wide" }!
            let before = backend.listRequests
            let version = try await CommanderReadOnlySnapshot.capture(item, client: source)
            let requests = backend.listRequests - before
            try NativeTreeReplacementQA.require(version.count == count + 1 && version.values.allSatisfy { $0.hasPrefix("copy-metadata-v1:") } && requests <= 4,
                "Read-only snapshot omitted children or re-listed every sibling parent")
            print("PASS read-only cloud copy snapshot \(count) files: complete provider revision map with \(requests) listing requests, bounded wide-folder reads; own fixture \(root.path)")
        }
    }
    static func runReplacing(only: [String]? = nil) async throws {
        for mode in only ?? ["replace", "replace-lost-reply", "old-child-substituted", "replace-old-file", "replace-process-kill", "source-selection-root-substituted", "source-resume-child-substituted", "source-resume-root-substituted", "source-undo-child-substituted", "source-undo-root-substituted"] {
            let fm = FileManager.default, root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeCrossReplacement-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let backend = try Backend(root.appendingPathComponent("Provider"), kind: "drive")
            let sourceURL = backend.root.appendingPathComponent("Incoming")
            try fm.createDirectory(at: sourceURL.appendingPathComponent("Empty"), withIntermediateDirectories: true)
            try Data("new replacement Grüße".utf8).write(to: sourceURL.appendingPathComponent("File.txt"))
            try Data("hidden".utf8).write(to: sourceURL.appendingPathComponent(".hidden"))
            let content = try await RemoteContent.snapshotAsync(sourceURL)
            let source = backend.client(), item = try await source.children(of: nil).first { $0.name == "Incoming" }!
            var state = GraphQueueState(); GraphQueueProtocol.state = state
            state.nodes["old"] = .init(id: "old", name: "Incoming", parent: "b")
            state.nodes["old-child"] = .init(id: "old-child", name: "Old.txt", parent: "old", data: Data("prior destination".utf8))
            if mode == "replace-old-file" { state.nodes["old"]!.data = Data("old regular file".utf8); state.nodes.removeValue(forKey: "old-child") }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let native = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            native.nativeUndoDirectory = root.appendingPathComponent("native-undo")
            let prior = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata("old")), jobs = root.appendingPathComponent("cross")
            if mode == "source-selection-root-substituted" {
                let held = backend.root.appendingPathComponent("HeldSelectedOriginal")
                try fm.moveItem(at: sourceURL, to: held); try fm.copyItem(at: held, to: sourceURL)
                var refused = false
                do {
                    _ = try await PendingCrossCloudMove.prepare(item, source: source, target: native, parent: "b", name: "Incoming",
                        sourceLocation: "OwnedSource:/Incoming", destinationLocation: "OwnedTarget:/Incoming", replacing: native.metadata("old"), root: jobs)
                } catch { refused = true }
                try NativeTreeReplacementQA.require(refused && state.writes.isEmpty && backend.mutations.isEmpty,
                    "Stale selected root adopted a byte-identical foreign source before intent creation")
                try fm.removeItem(at: sourceURL); try fm.moveItem(at: held, to: sourceURL)
            }
            let job = try await PendingCrossCloudMove.prepare(item, source: source, target: native, parent: "b", name: "Incoming",
                sourceLocation: "OwnedSource:/Incoming", destinationLocation: "OwnedTarget:/Incoming", replacing: native.metadata("old"), root: jobs)
            if mode.hasPrefix("source-resume-") {
                let replaced = mode.contains("child") ? sourceURL.appendingPathComponent("File.txt") : sourceURL
                let held = backend.root.appendingPathComponent("HeldOriginalBeforeResume")
                try fm.moveItem(at: replaced, to: held); try fm.copyItem(at: held, to: replaced)
                var refused = false
                do { _ = try await PendingCrossCloudMove.resume(job, source: backend.client(), target: native.independentTransferClient(), root: jobs) } catch { refused = true }
                try NativeTreeReplacementQA.require(refused && state.writes.isEmpty && backend.mutations.isEmpty,
                    "Byte-identical foreign original source authorized cross move: " + mode)
                try fm.removeItem(at: replaced); try fm.moveItem(at: held, to: replaced)
            }
            if mode == "replace" {
                var missing = job; missing.nativeReplacingVersion = nil
                let writes = state.writes.count, sourceWrites = backend.mutations.count
                var refused = false
                do { _ = try await PendingCrossCloudMove.resume(missing, source: backend.client(), target: native.independentTransferClient(), root: jobs) } catch { refused = true }
                try NativeTreeReplacementQA.require(refused && state.writes.count == writes && backend.mutations.count == sourceWrites,
                    "Missing outer old-tree version proof allowed replacement")
            }
            if mode == "old-child-substituted" {
                let old = state.nodes["old-child"]!
                state.nodes["old-child"]!.parent = "a"
                state.nodes["foreign-old-child"] = .init(id: "foreign-old-child", name: old.name, parent: "old", data: old.data)
                let writes = state.writes.count, sourceWrites = backend.mutations.count
                var refused = false
                do { _ = try await PendingCrossCloudMove.resume(job, source: backend.client(), target: native.independentTransferClient(), root: jobs) } catch { refused = true }
                try NativeTreeReplacementQA.require(refused && state.writes.count == writes && backend.mutations.count == sourceWrites && fm.fileExists(atPath: sourceURL.path),
                    "Changed original destination child identity authorized cross-directory replacement")
                state.nodes["old-child"] = old; state.nodes.removeValue(forKey: "foreign-old-child")
            }
            if mode == "replace-process-kill" {
                do {
                    try fm.createDirectory(at: root.appendingPathComponent("GraphState"), withIntermediateDirectories: false)
                    state.providerStore = try CommanderPrivateStore(root.appendingPathComponent("GraphState/provider"))
                    try state.persist(); state.providerStore = nil
                    try CommanderPrivateStore(root.appendingPathComponent("handoff")).write(
                        JSONEncoder().encode(Context(profile: backend.profile, nativeID: native.clientID)), name: "context.json", maximum: 8192)
                }
                let process = Process(); process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
                process.arguments = ["--native-cross-directory-child", root.path, "replacement"]
                try process.run()
                for _ in 0..<1200 { if !process.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit(); throw NSError(domain: "Cross-directory child timed out", code: 1) }
                process.waitUntilExit()
                try NativeTreeReplacementQA.require(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL, "Cross-directory child did not die at expected boundary")
                state = try GraphQueueState.reopen(root.appendingPathComponent("GraphState")); GraphQueueProtocol.state = state
                try NativeTreeReplacementQA.require(try state.providerStore!.read("cross-publication-committed.txt", maximum: 100) == Data("cross-publication".utf8) && fm.fileExists(atPath: sourceURL.path),
                    "Cross-directory death marker missing or source already retained")
                try NativeTreeReplacementQA.require(state.nodes.values.filter { $0.parent == "b" && $0.name == "Incoming" }.count == 1 && state.nodes["old"]?.name != "Incoming", "Committed cross replacement missing its visible root or old backup")
            } else if mode == "replace-lost-reply" {
                state.heldRenameName = "Incoming"
                let task = Task { try await PendingCrossCloudMove.resume(job, source: source, target: native, root: jobs) }
                try await NativeTreeReplacementQA.wait { state.countHeld() > 0 }
                task.cancel(); do { _ = try await task.value } catch { }
                state.heldRenameName = nil
                try NativeTreeReplacementQA.require(fm.fileExists(atPath: sourceURL.path), "Replacing publication retained source before verified result")
                var changed = job; changed.nativeReplacingVersion = ["old": job.replacingTag!]
                let writes = state.writes.count, sourceWrites = backend.mutations.count
                var refused = false
                do { _ = try await PendingCrossCloudMove.resume(changed, source: backend.client(), target: native.independentTransferClient(), root: jobs) } catch { refused = true }
                try NativeTreeReplacementQA.require(refused && state.writes.count == writes && backend.mutations.count == sourceWrites,
                    "Cached native replacement accepted a changed outer old-tree version map")
            }
            let reopened = try PendingCrossCloudMove.pending(root: jobs)
            try NativeTreeReplacementQA.require(reopened.count == 1, "Replacing cross-directory intent missing")
            let undo = try await PendingCrossCloudMove.resume(reopened[0], source: backend.client(), target: native.independentTransferClient(), root: jobs)
            try NativeTreeReplacementQA.require(undo.kind == "crossMove" && undo.current.folderRetirement != nil && undo.nativeReplacement != nil && undo.previous?.id == "old" && !fm.fileExists(atPath: sourceURL.path),
                "Replacing cross-directory move lost either typed destination capability")
            let published = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata(undo.current.id))
            let backup = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata("old"))
            try NativeTreeReplacementQA.require(published == content && backup == prior, "Replacing cross-directory move changed old or new bytes")
            do {
                let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
                _ = try history.acceptCloud(id: job.id, operations: [.cloud(record: .init(action: "Move", source: "OwnedSource:/Incoming", destination: "OwnedTarget:/Incoming", undo: undo))])
            }
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history")).snapshot()
            guard case .cloud(let record) = history.history[0], let saved = record.undo else { throw CloudConnection.failure("cloud_invalid") }
            try NativeTreeReplacementQA.require(saved == undo, "Replacing cross-directory History changed ownership")
            if mode.hasPrefix("source-undo-") {
                guard let recovery = saved.sourceRestore?.recovery.path else { throw CloudConnection.failure("cloud_invalid") }
                let retained = backend.root.appendingPathComponent(String(recovery.drop(while: { $0 == "/" })))
                let replaced = mode.contains("child") ? retained.appendingPathComponent("File.txt") : retained
                let held = backend.root.appendingPathComponent("HeldOriginalForIdentityTest")
                try fm.moveItem(at: replaced, to: held); try fm.copyItem(at: held, to: replaced)
                let writes = state.writes.count, sourceWrites = backend.mutations.count
                var refused = false
                do { _ = try await PersistentOnlineUndo.undo(saved, client: native.independentTransferClient(), sourceClient: backend.client()) } catch { refused = true }
                try NativeTreeReplacementQA.require(refused && state.writes.count == writes && backend.mutations.count == sourceWrites,
                    "Byte-identical foreign path-backed source identity authorized Undo: " + mode)
                try fm.removeItem(at: replaced); try fm.moveItem(at: held, to: replaced)
            }
            _ = try await PersistentOnlineUndo.undo(saved, client: native.independentTransferClient(), sourceClient: backend.client())
            let restoredSource = try await RemoteContent.snapshotAsync(sourceURL)
            let restoredOld = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata("old"))
            let retainedNew = try await CommanderOnlineTools.contentSnapshot(native, item: native.metadata(undo.current.id))
            try NativeTreeReplacementQA.require(restoredSource == content && restoredOld == prior && retainedNew == content && state.nodes["old"]?.name == "Incoming" && !state.writes.contains("delete"), "Replacing cross-directory Undo lost source/old/new data")
            let writes = state.writes.count, sourceWrites = backend.mutations.count
            _ = try await PersistentOnlineUndo.undo(saved, client: native.independentTransferClient(), sourceClient: backend.client())
            try NativeTreeReplacementQA.require(state.writes.count == writes && backend.mutations.count == sourceWrites, "Repeated replacing cross-directory Undo mutated provider")
            print("PASS native cross-directory \(mode): original ID/version map, independent intent/History reopen, exact source/old/new trees, two-sided replay-safe Undo without native DELETE; own fixture \(root.path)")
        }
    }
}
