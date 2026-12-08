import Foundation

@MainActor enum ProviderRelocationQA {
    private struct Failure: Error { let reason: String }

    static func run() async throws {
        try await run(directory: false)
        try await run(directory: true)
        try await run(directory: true, automaticReadbackRetry: true)
        try await run(directory: true, interruptBackup: true)
        try await run(directory: false, provider: "drive")
        try await run(directory: true, provider: "drive")
        try await run(directory: false, legacyDropbox: true)
    }

    private static func run(directory: Bool, provider: String = "dropbox", interruptBackup: Bool = false,
                            legacyDropbox: Bool = false, automaticReadbackRetry: Bool = false) async throws {
        let providerName = provider == "drive" ? "Google Drive" : "Dropbox"
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-ProviderRelocation-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let backend = try Backend(root.appendingPathComponent("Provider"), kind: provider)
        backend.consistentFolderIDs = true
        let source = backend.root.appendingPathComponent("Source")
        let target = backend.root.appendingPathComponent("Target")
        for folder in [source,target] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
        let original = source.appendingPathComponent(directory ? "Tree" : "File.txt")
        let final = target.appendingPathComponent(original.lastPathComponent)
        let bytes = Data("Owned provider relocation fixture".utf8)
        if directory {
            try fm.createDirectory(at: original.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
            try bytes.write(to: original.appendingPathComponent("Nested/File.txt"))
        } else { try bytes.write(to: original) }
        let initial = try await RemoteContent.snapshotAsync(original)
        let client = backend.client()
        let origin = try await client.restoreReference(nil, path: "/Source")
        let destination = try await client.restoreReference(nil, path: "/Target")
        guard let item = try await client.toolChildren(of: origin.id).first, let objectID = item.providerID else {
            throw Failure(reason: "missing owned provider object")
        }
        let factory = CommanderTransferClientFactory(clouds: { [backend.profile] }, remotes: { [] },
            nativeID: { "" }, cloudBrowser: { _ in client })
        var roots = CloudTransferCheckpoints.Roots()
        roots.crossMoves = root.appendingPathComponent("Journal")
        func adapter() -> CloudTransferCheckpoints {
            CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        }
        func queue(_ owner: CloudTransferCheckpoints) throws -> CloudTransferQueue {
            try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), reconcileCancellation: owner.reconcileCancellation,
                                   validateBindings: owner.validateBindings, execute: owner.execute)
        }
        let readsBeforePreparation = backend.storageEntryRequests
        var job = try await PendingCrossCloudMove.prepareProviderRelocation(item, client: client, parent: destination.id,
            name: item.name, sourceLocation: "fixture:/Source/" + item.name,
            destinationLocation: "fixture:/Target/" + item.name, root: roots.crossMoves)
        precondition(backend.storageEntryRequests - readsBeforePreparation == 4,
                     "Provider preparation performed duplicate storage identity passes")
        if legacyDropbox {
            job.dropboxRelocationTarget = job.providerRelocationTarget
            job.providerRelocationTarget = nil
            let store = try CommanderPrivateStore(PendingCrossCloudMove.folder(job, root: roots.crossMoves))
            try store.write(JSONEncoder().encode(job), name: "job.json", maximum: 32 * 1024 * 1024)
        }
        let request = try await adapter().request(.crossMove(job))
        precondition(backend.mutations.isEmpty && request.remote.count == 2)
        var partialBackup: URL?
        var destinationReads = 0
        let destinationFile = "Target/" + final.lastPathComponent + (directory ? "/Nested/File.txt" : "")
        do {
            let first = try queue(adapter())
            if automaticReadbackRetry {
                backend.afterDownload = { path in
                    guard path == destinationFile else { return }
                    destinationReads += 1
                    if destinationReads == 1 { throw CloudConnection.failure("cloud_timeout") }
                }
            } else if interruptBackup {
                backend.afterCopy = { copy in
                    partialBackup = copy
                    try fm.removeItem(at: copy.appendingPathComponent("Nested/File.txt"))
                    throw URLError(.networkConnectionLost)
                }
            } else {
                backend.afterRename = {
                    if provider == "drive", directory { backend.modifiedDates[final.path] = "2026-11-21T12:34:56Z" }
                    throw URLError(.networkConnectionLost)
                }
            }
            _ = try first.enqueue(request)
            if automaticReadbackRetry {
                try await NativeTreeReplacementQA.wait { first.snapshot().first?.state == .completed }
            } else {
                try await NativeTreeReplacementQA.wait { first.snapshot().first.map { $0.state == .paused || $0.state == .failed } == true }
            }
            precondition(fm.fileExists(atPath: original.path) == interruptBackup &&
                         fm.fileExists(atPath: final.path) != interruptBackup)
        }
        backend.afterRename = nil
        backend.afterCopy = nil
        let mutations = backend.mutations
        let owner = adapter(), recovered = try queue(owner)
        guard let id = recovered.snapshot().first?.id else { throw Failure(reason: "lost same queue job") }
        if let partialBackup {
            let foreign = partialBackup.appendingPathComponent("Foreign.txt")
            try bytes.write(to: foreign)
            try recovered.resume(id)
            try await NativeTreeReplacementQA.wait { recovered.snapshot().first?.state == .failed }
            let unchanged = try Data(contentsOf: foreign)
            precondition(unchanged == bytes && backend.mutations == mutations && fm.fileExists(atPath: original.path))
            try fm.removeItem(at: foreign)
        }
        if automaticReadbackRetry {
            precondition(destinationReads == 2 && recovered.snapshot().first?.state == .completed,
                         "Provider move must recover a timed-out readback without a worker restart")
            print("PASS \(providerName) verifies a committed directory move after a readback timeout without repeating the move")
        } else {
            backend.afterDownload = { path in
                if path == destinationFile { destinationReads += 1 }
            }
            try recovered.resume(id)
            try await NativeTreeReplacementQA.wait { recovered.snapshot().first?.state == .completed }
            precondition(destinationReads == 1, "Provider relocation must read back the destination once")
        }
        backend.afterDownload = nil
        let delivered = try await RemoteContent.snapshotAsync(final)
        precondition(delivered == initial)
        if interruptBackup {
            precondition(mutations.count == 1 && backend.mutations.count == 3 && backend.mutations.prefix(2).allSatisfy { $0 == mutations[0] })
            print("PASS \(providerName) resumes the same partial recovery copy, rejects a foreign entry and moves only after full verification")
        } else {
            precondition(mutations == backend.mutations && mutations.count == 2)
        }
        let historyRoot = root.appendingPathComponent("History")
        do {
            let history = try CommanderHistoryStore(directory: historyRoot)
            try await owner.commitCompleted(recovered, id: id) { id, rows in _ = try history.acceptCloud(id: id, operations: rows) }
        }
        let saved = try CommanderHistoryStore(directory: historyRoot).snapshot()
        guard saved.history.count == 1, case .cloud(let record) = saved.history[0], var undo = record.undo else {
            throw Failure(reason: "missing unique persisted Undo")
        }
        if legacyDropbox {
            precondition(undo.providerRelocationOriginalParentID != nil)
            undo.dropboxRelocationOriginalParentID = undo.providerRelocationOriginalParentID
            undo.providerRelocationOriginalParentID = nil
            undo = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(undo))
        }
        func refuseChangedUndo() async throws {
            let before = backend.mutations
            do {
                _ = try await PersistentOnlineUndo.undo(undo, client: backend.client())
            } catch {
                precondition(before == backend.mutations)
                return
            }
            throw Failure(reason: "Provider Undo accepted substituted content or paths")
        }
        if directory {
            let nested = final.appendingPathComponent("Nested/File.txt")
            let held = root.appendingPathComponent("HeldChild")
            try fm.moveItem(at: nested, to: held)
            try fm.copyItem(at: held, to: nested)
            try await refuseChangedUndo()
            try fm.removeItem(at: nested)
            try fm.moveItem(at: held, to: nested)
            print("PASS \(providerName) directory Undo refuses a nested byte-identical replacement with a different ID")
        }
        let originalParent = root.appendingPathComponent("HeldParent")
        try fm.moveItem(at: source, to: originalParent)
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        try await refuseChangedUndo()
        try fm.removeItem(at: source)
        try fm.moveItem(at: originalParent, to: source)
        print("PASS \(providerName) Undo refuses a substituted source folder without provider writes")
        _ = try await PersistentOnlineUndo.undo(undo, client: backend.client())
        let restored = try await client.toolChildren(of: origin.id).first(where: { $0.name == original.lastPathComponent })
        let restoredBytes = try await RemoteContent.snapshotAsync(original)
        precondition(restored?.providerID == objectID && restoredBytes == initial && !fm.fileExists(atPath: final.path))
        print("PASS \(providerName) same-account \(directory ? "tree" : "file") move reopens after lost reply with one History row and exact original-ID Undo")
        if legacyDropbox { print("PASS legacy Dropbox job and Undo field names still recover the original object") }
    }
}
