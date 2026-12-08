import Foundation
import Darwin

@MainActor enum ProviderDirectoryProcessQA {
    private struct Context: Codable { let source: CloudConnection; let target: CloudConnection; let mode: String }
    private static let changedTargets = [
        "move-altered-target", "move-replace-altered-target", "move-replace-altered-backup-target", "move-replace-missing-target",
        "move-file-altered-target", "move-file-missing-target", "move-file-replace-altered-target",
        "move-file-replace-altered-backup-target", "move-file-replace-missing-target",
    ]
    private static let modes = ["move-target", "move-source", "copy-replace-backup", "copy-replace-target", "move-replace-source", "copy-replace-completed", "copy-replace-undo", "move-replace-undo", "move-cancel-copy", "move-reverse-cancel-copy", "move-replace-cancel-copy", "local-move-target", "local-move-source", "local-copy-replace-backup", "local-copy-replace-target", "local-move-replace-source", "local-copy-replace-completed", "local-copy-undo", "local-move-undo", "local-copy-replace-undo", "local-move-replace-undo", "local-move-cancel-copy", "local-move-replace-cancel-copy"] + changedTargets
    static func run(localOnly: Bool = false) async throws { for mode in modes where !localOnly || mode.hasPrefix("local-") { try await scenario(mode) } }
    static func runCrossCancellation() async throws {
        for mode in modes where mode.hasPrefix("move-") && mode.hasSuffix("cancel-copy") { try await scenario(mode) }
        for mode in changedTargets { try await scenario(mode) }
    }
    static func child(_ root: URL) async throws {
        let prefix = "OpenCommander-ProviderDirectoryProcess-"
        guard root.deletingLastPathComponent().path == "/private/tmp", root.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(root.lastPathComponent.dropFirst(prefix.count))) != nil else { throw CloudConnection.failure("cloud_invalid") }
        let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff"))
        guard let data = try store.read("context.json", maximum: 32 * 1024) else { throw CloudConnection.failure("cloud_invalid") }
        let context = try JSONDecoder().decode(Context.self, from: data)
        guard modes.contains(context.mode) else { throw CloudConnection.failure("cloud_invalid") }
        let source = try Backend(root.appendingPathComponent("Source"), profile: context.source), target = try Backend(root.appendingPathComponent("Target"), profile: context.target)
        let factory = CommanderTransferClientFactory(clouds: { [source.profile, target.profile] }, remotes: { [] }, nativeID: { "" },
            cloudBrowser: { $0.id == source.profile.id ? source.client() : target.client() })
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross"); roots.uploads = root.appendingPathComponent("Uploads"); roots.replacements = root.appendingPathComponent("Replacements")
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        func die(_ boundary: String) throws {
            try store.write(Data(boundary.utf8), name: "killed.json", maximum: 128)
            kill(getpid(), SIGKILL)
        }
        var queue: CloudTransferQueue?
        target.afterRename = {
            let names = try FileManager.default.contentsOfDirectory(atPath: target.root.path)
            if context.mode.hasSuffix("backup"), names.contains(where: { $0.hasPrefix(".OpenCommander-Replaced-") }) { try die("backup-renamed") }
            if context.mode.hasSuffix("undo"), names.contains(where: { $0.hasPrefix(".OpenCommander-Undo-") }) { try die("undo-target-retired") }
            let publishedPath = context.mode.hasPrefix("move-file-") ? "Owned.txt" : "Incoming/Nested/Grüße.txt"
            if FileManager.default.fileExists(atPath: target.root.appendingPathComponent(publishedPath).path) {
                if context.mode.hasSuffix("target") { try die("target-published") }
                if context.mode.hasSuffix("cancel-copy"), let queue, let id = queue.snapshot().first?.id {
                    target.afterRename = nil; try queue.control(id, .cancel)
                }
            }
        }
        if context.mode.hasPrefix("local-"), context.mode.hasSuffix("source") {
            target.afterList = {
                if !FileManager.default.fileExists(atPath: source.root.appendingPathComponent("Incoming").path) { try die("source-retained") }
            }
        }
        source.afterRename = {
            if context.mode.hasSuffix("source"), !FileManager.default.fileExists(atPath: source.root.appendingPathComponent("Incoming").path) { try die("source-retained") }
        }
        queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: { request in
                let result = try await adapter.reconcileCancellation(request)
                if context.mode.hasSuffix("cancel-copy"), let result,
                   case .cloud(let record) = result.operations.first, record.actionKey == "copy", record.undo?.sourceRestore == nil, record.undo?.localSourceRestore == nil {
                    try die("cancel-copy-before-receipt")
                }
                return result
            }, validateBindings: adapter.validateBindings, execute: { request, progress in
                let result = try await adapter.execute(request, progress: progress)
                if context.mode.hasSuffix("completed") { try die("execution-before-receipt") }
                return result
            })
        guard let id = queue!.snapshot().first?.id else { throw CloudConnection.failure("cloud_invalid") }
        try queue!.resume(id)
        if context.mode.hasSuffix("undo") {
            try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
            guard queue!.snapshot()[0].state == .completed else { throw CloudConnection.failure("cloud_undo_changed") }
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
            try await adapter.commitCompleted(queue!, id: id) { receipt, operations in _ = try history.acceptCloud(id: receipt, operations: operations) }
            guard case .cloud(let record) = try history.snapshot().history.last, let undo = record.undo else { throw CloudConnection.failure("cloud_undo_changed") }
            _ = try await PersistentOnlineUndo.undo(undo, client: target.client(), sourceClient: source.client())
            throw CloudConnection.failure("cloud_undo_changed") // The selected rename must kill this own child.
        }
        for _ in 0..<1200 {
            let state = queue!.snapshot()[0].state
            if [.failed, .completed, .cancelled].contains(state) {
                print("Unexpected terminal state before child checkpoint: \(state.rawValue)")
                throw CloudConnection.failure("cloud_undo_changed")
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw CloudConnection.failure("remote_network")
    }
    private static func scenario(_ mode: String) async throws {
        let changedTarget = changedTargets.contains(mode)
        let fm = FileManager.default, moving = mode.hasPrefix("move-") || mode.hasPrefix("local-move-"), replacing = mode.contains("replace"), undoInProgress = mode.hasSuffix("undo"), cancelledCopy = mode.hasSuffix("cancel-copy") || changedTarget
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-ProviderDirectoryProcess-" + UUID().uuidString)
        let reversed = mode.contains("-reverse-")
        let source = try Backend(root.appendingPathComponent("Source"), kind: reversed ? "dropbox" : "drive")
        let target = try Backend(root.appendingPathComponent("Target"), kind: reversed ? "drive" : "dropbox")
        let singleFile = mode.hasPrefix("move-file-"), name = singleFile ? "Owned.txt" : "Incoming"
        let original = source.root.appendingPathComponent(name), destination = target.root.appendingPathComponent(name)
        if singleFile {
            try Data("own cold process file".utf8).write(to: original)
        } else {
            try fm.createDirectory(at: original.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
            try Data("own cold process Grüße".utf8).write(to: original.appendingPathComponent("Nested/Grüße.txt"))
            try Data("hidden".utf8).write(to: original.appendingPathComponent(".hidden"))
        }
        let content = try await RemoteContent.snapshotAsync(original)
        if replacing {
            if singleFile { try Data("previous target file".utf8).write(to: destination) }
            else {
                try fm.createDirectory(at: destination.appendingPathComponent("Old/Empty"), withIntermediateDirectories: true)
                try Data("previous target".utf8).write(to: destination.appendingPathComponent("Old/Previous.txt"))
            }
        }
        let previousContent = replacing ? try await RemoteContent.snapshotAsync(destination) : nil
        let sourceClient = source.client(), targetClient = target.client()
        let item = try await sourceClient.children(of: nil).first { $0.name == name }!
        let previous = replacing ? try await targetClient.children(of: nil).first { $0.name == name } : nil
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross"); roots.uploads = root.appendingPathComponent("Uploads"); roots.replacements = root.appendingPathComponent("Replacements")
        let checkpoint: CloudTransferCheckpoints.Checkpoint
        if mode.hasPrefix("local-") {
            if let previous {
                checkpoint = .replacement(try await PendingCloudReplacement.prepare(original, sourceLocation: original.path, existing: previous, client: targetClient,
                    parent: nil, moveOriginal: moving ? original : nil, moveDestination: moving ? "OwnedTarget:/Incoming" : nil,
                    providerTreePublication: true, root: roots.replacements))
            } else {
                checkpoint = .upload(try await PendingCloudUpload.prepare(original, source: original.path, client: targetClient, parent: nil,
                    account: targetClient.accountIdentity(), moveOriginal: moving ? original : nil, moveDestination: moving ? "OwnedTarget:/Incoming" : nil,
                    providerTreePublication: true, root: roots.uploads))
            }
        } else {
            checkpoint = .crossMove(try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient, parent: nil, name: name,
                sourceLocation: "OwnedSource:/" + name, destinationLocation: "OwnedTarget:/" + name, replacing: previous, move: moving, root: roots.crossMoves))
        }
        let factory = CommanderTransferClientFactory(clouds: { [source.profile, target.profile] }, remotes: { [] }, nativeID: { "" },
            cloudBrowser: { $0.id == source.profile.id ? source.client() : target.client() })
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let request = try await adapter.request(checkpoint)
        var queue: CloudTransferQueue? = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        let id = try queue!.enqueue(request); try queue!.control(id, .pause)
        try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }; queue = nil
        try NativeTreeReplacementQA.require(source.mutations.isEmpty && target.mutations.isEmpty, "Parent mutated fixture before child process")
        do {
            let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff"))
            try store.write(JSONEncoder().encode(Context(source: source.profile, target: target.profile, mode: mode)), name: "context.json", maximum: 32 * 1024)
        }
        print("PROVIDER_PROCESS_CASE \(mode) \(root.path)")
        let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--provider-directory-process-child", root.path]
        try child.run()
        for _ in 0..<1200 { if !child.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
        if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit(); throw CloudConnection.failure("remote_network") }
        child.waitUntilExit()
        try NativeTreeReplacementQA.require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "Child missed actual SIGKILL boundary: " + mode)
        let expected = mode.hasSuffix("backup") ? "backup-renamed" : undoInProgress ? "undo-target-retired" : mode.hasSuffix("target") ? "target-published" : mode.hasSuffix("source") ? "source-retained" : cancelledCopy ? "cancel-copy-before-receipt" : "execution-before-receipt"
        do {
            let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff"))
            try NativeTreeReplacementQA.require(try store.read("killed.json", maximum: 128) == Data(expected.utf8), "Wrong persisted process-death boundary")
        }
        let reads = source.listRequests + target.listRequests
        queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].request == request &&
            source.listRequests + target.listRequests == reads && source.mutations.isEmpty && target.mutations.isEmpty,
            "Cold reopen changed intent, read provider data or started mutations")
        var keptCancel = true
        if !undoInProgress {
            try NativeTreeReplacementQA.require([.paused, .failed].contains(queue!.snapshot()[0].state), "Process death lost resumable original card")
            if changedTarget {
                let substituted: URL
                let preservedContent: [String: String]
                if mode.contains("-altered-backup-"), case .crossMove(let job) = checkpoint,
                   let previousContent {
                    let replacementRoot = PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("replacement")
                    let replacements = try PendingCloudReplacement.pending(root: replacementRoot)
                    try NativeTreeReplacementQA.require(replacements.count == 1, "Published replacement had no backup journal")
                    substituted = target.root.appendingPathComponent(replacements[0].recoveryName)
                    preservedContent = previousContent
                } else {
                    substituted = destination
                    preservedContent = content
                }
                let targetMissing = mode.contains("-missing-")
                let held = root.appendingPathComponent("HeldTargetObject")
                try fm.moveItem(at: substituted, to: held)
                if !targetMissing {
                    try fm.copyItem(at: held, to: substituted)
                    let originalID = try fm.attributesOfItem(atPath: held.path)[.systemFileNumber] as? NSNumber
                    let foreignID = try fm.attributesOfItem(atPath: substituted.path)[.systemFileNumber] as? NSNumber
                    try NativeTreeReplacementQA.require(originalID != nil && foreignID != nil && originalID != foreignID, "Replacement did not have its own identity")
                }
                try queue!.control(id, .cancel)
                try await NativeTreeReplacementQA.wait { [.failed, .completed, .cancelled].contains(queue!.snapshot()[0].state) }
                let rejected = queue!.snapshot()[0]
                keptCancel = rejected.coldCancellationRecovery == true
                let targetUnchanged = targetMissing ? !fm.fileExists(atPath: substituted.path) : (try await RemoteContent.snapshotAsync(substituted)) == preservedContent
                try NativeTreeReplacementQA.require(rejected.state == .failed && rejected.cancellationRecoveryRequired == true &&
                    rejected.holdsReservation && !rejected.canForget && queue!.result(id) == nil &&
                    targetUnchanged && source.mutations.isEmpty && target.mutations.isEmpty,
                    "Changed destination was accepted or modified during cancellation")
                queue = nil
                let reads = source.listRequests + target.listRequests
                queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                    reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
                try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id &&
                    queue!.snapshot()[0].holdsReservation && source.listRequests + target.listRequests == reads,
                    "Reopen lost the unresolved cancellation or automatically contacted providers")
                if !targetMissing { try fm.removeItem(at: substituted) }
                try fm.moveItem(at: held, to: substituted)
            }
            try queue!.resume(id)
            try await NativeTreeReplacementQA.wait { [.completed, .failed, .cancelled].contains(queue!.snapshot()[0].state) }
        }
        try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Process recovery did not complete: " + mode + " / " + String(describing: queue!.snapshot()[0].failure))
        guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_undo_unavailable") }
        if changedTarget {
            print("Changed-target Cancel retained = \(keptCancel), restored action = \(record.actionKey ?? "?"), source visible = \(fm.fileExists(atPath: original.path))")
            try NativeTreeReplacementQA.require(keptCancel && record.actionKey == "copy" && fm.fileExists(atPath: original.path),
                "Retry after restoring the target resumed the cancelled source move")
        }
        try NativeTreeReplacementQA.require(record.actionKey == (moving && !cancelledCopy ? "move" : "copy") &&
            (mode.hasPrefix("local-") ? undo.localSourceRestore != nil : undo.sourceRestore != nil) == (moving && !cancelledCopy), "Cold restart converted cancelled copy commitment into a source move")
        if cancelledCopy || mode.hasSuffix("source") || mode.hasSuffix("completed") {
            try NativeTreeReplacementQA.require(source.mutations.isEmpty && target.mutations.isEmpty, "Already committed transfer recovery replayed provider writes")
        }
        if cancelledCopy {
            let stillOriginal = try await RemoteContent.snapshotAsync(original)
            let published = try await RemoteContent.snapshotAsync(destination)
            try NativeTreeReplacementQA.require(stillOriginal == content && published == content,
                "Cancellation lost the source or published copy before Undo")
        }
        var history: CommanderHistoryStore? = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        try await adapter.commitCompleted(queue!, id: id) { receipt, operations in _ = try history!.acceptCloud(id: receipt, operations: operations) }
        history = nil
        let reopened = try CommanderHistoryStore(directory: root.appendingPathComponent("History"))
        try NativeTreeReplacementQA.require(try reopened.snapshot().history.count == 1, "Cold process recovery duplicated durable History")
        guard case .cloud(let saved) = try reopened.snapshot().history.last, let savedUndo = saved.undo else { throw CloudConnection.failure("cloud_undo_unavailable") }
        _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client(), sourceClient: source.client())
        let restored = try await RemoteContent.snapshotAsync(original)
        let targetRestored = replacing ? try await RemoteContent.snapshotAsync(destination) : nil
        try NativeTreeReplacementQA.require(restored == content && (replacing ? targetRestored == previousContent : !fm.fileExists(atPath: destination.path)), "Cold-process Undo lost original source or old target")
        if replacing || savedUndo.current.providerRetirement != nil {
            let writes = source.mutations.count + target.mutations.count
            _ = try await PersistentOnlineUndo.undo(savedUndo, client: target.client(), sourceClient: source.client())
            try NativeTreeReplacementQA.require(source.mutations.count + target.mutations.count == writes, "Cold-process replacement Undo repeated writes")
        }
        print("PASS provider process death \(mode): own real SIGKILL, passive cold reopen, stable original queue, truthful receipt, one durable History and exact Undo; own fixture \(root.path)")
    }
}
