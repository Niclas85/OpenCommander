import Foundation

@MainActor enum GoogleRelocationQA {
    private static func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw NSError(domain: "Google queue wait expired", code: 1) }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    static func run() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-GoogleRelocation-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = CloudConnection(name: "Owned Google queue fixture", kind: "drive", remote: "fixture",
                                      configPath: "/private/tmp/unused-google-queue.conf")
        let before = GoogleNativeDocumentRevision(id: "owned_document", title: "Proof",
            mimeType: "application/vnd.google-apps.document", etag: "\"source\"", version: "5",
            parents: [.init(id: "source_parent")], labels: .init(trashed: false), modifiedDate: "2026-11-21T12:00:00Z")
        let after = GoogleNativeDocumentRevision(id: before.id, title: before.title,
            mimeType: before.mimeType, etag: before.etag, version: "6",
            parents: [.init(id: "target_parent")], labels: before.labels, modifiedDate: before.modifiedDate)
        var attempts = 0
        var withholdReply = false
        var committed = false
        var corruptRevision = false
        var undoWrites = 0
        let cloud = CloudFileClient(profile, transport: { _, _, operation, path, raw, _, complete in
            do {
                if operation == "list" {
                    let document: [String: Any] = ["Name": "Proof.docx", "Path": "Proof.docx",
                                                   "Size": -1, "IsDir": false, "ID": before.id]
                    let folders: [[String: Any]] = ["Source", "Target"].map { [
                        "Name": $0, "Path": $0, "Size": -1, "IsDir": true, "ID": $0.lowercased() + "_parent"
                    ] }
                    let items: [[String: Any]]
                    switch path {
                    case "": items = folders
                    case "Source": items = committed ? [] : [document]
                    case "Target": items = committed ? [document] : []
                    default: throw NSError(domain: "unknown fixture path " + path, code: 1)
                    }
                    complete(try JSONSerialization.data(withJSONObject: items), nil)
                    return
                }
                guard operation == "google-native-rename", let raw else {
                    throw NSError(domain: "Unexpected fixture request", code: 1)
                }
                let request = try JSONDecoder().decode(GoogleNativeDocumentRename.self, from: Data(raw.utf8))
                if request.observationOnly == true {
                    guard request.objectID == before.id,
                          path == (committed ? "Target/Proof.docx" : "Source/Proof.docx") else {
                        throw NSError(domain: "wrong observation", code: 1)
                    }
                    var observed = committed ? after : before
                    if corruptRevision { observed.modifiedDate = "2026-11-21T12:30:00Z" }
                    complete(try JSONEncoder().encode(observed), nil)
                    return
                }
                if path == "Target/Proof.docx", committed, request.expectedRevision == after,
                   request.folderMove?.destinationParentID == "source_parent" {
                    undoWrites += 1
                    committed = false
                    let restored = GoogleNativeDocumentRevision(id: before.id, title: before.title,
                        mimeType: before.mimeType, etag: "\"restored\"", version: "7",
                        parents: before.parents, labels: before.labels, modifiedDate: before.modifiedDate)
                    complete(try JSONEncoder().encode(restored), nil)
                    return
                }
                guard path == "Source/Proof.docx", !committed, request.expectedRevision == before,
                      request.folderMove?.destinationParentID == "target_parent" else {
                    throw NSError(domain: "Unbound fixture move", code: 1)
                }
                attempts += 1
                committed = true
                if withholdReply { throw URLError(.networkConnectionLost) }
                complete(try JSONEncoder().encode(after), nil)
            } catch { complete(nil, error as NSError) }
        }, cancel: { _ in }, configurationIdentity: { "queue-fixture" })
        let account = try await cloud.accountIdentity()
        let endpoint = cloud.clientID
        var metadata = GoogleNativeDocumentRename(configurationIdentity: "queue-fixture", objectID: before.id,
            destinationName: "Proof.docx", listingVersion: Data(repeating: 1, count: 32).base64EncodedString(),
            expectedRevision: before)
        metadata.folderMove = .init(sourceParentID: "source_parent", destinationParentID: "target_parent",
                                    destinationParentPath: "Target")
        let intent = CloudFileClient.GoogleNativeRelocationIntent(endpoint: endpoint, account: account,
            sourcePath: "Source/Proof.docx", sourceReference: "owned-logical-reference", request: metadata)
        var roots = CloudTransferCheckpoints.Roots()
        roots.crossMoves = root.appendingPathComponent("CrossMoves")
        func openAdapter() -> CloudTransferCheckpoints {
            CloudTransferCheckpoints(roots: roots, client: { id in
                guard id == endpoint else { throw NSError(domain: "Wrong fixture endpoint", code: 1) }
                return cloud
            }, reservation: { binding, path, writing in
                guard binding.account == account, writing, path == "/Source" || path == "/Target" else {
                    throw NSError(domain: "Wrong fixture reservation", code: 1)
                }
                let inSource = path == "/Source"
                return [.init(namespace: "owned_fixture", components: [inSource ? "Source" : "Target"], writing: true,
                              directoryProviderID: inSource ? "source_parent" : "target_parent")]
            })
        }
        let job = try PendingCrossCloudMove.prepareGoogleRelocation(intent, sourceLocation: "fixture:/Source/Proof.docx",
            destinationLocation: "fixture:/Target/Proof.docx", root: roots.crossMoves)
        let reopened = try PendingCrossCloudMove.pending(root: roots.crossMoves)
        precondition(attempts == 0 && reopened.count == 1 && reopened[0].id == job.id)
        let request = try await openAdapter().request(.crossMove(reopened[0]))
        precondition(request.checkpoint == job.id && request.remote.count == 2 &&
                     request.remote.allSatisfy(\.writing) && request.bindings.count == 1)
        let cancelledBeforeStart = try await openAdapter().reconcileCancellation(request)
        precondition(cancelledBeforeStart == nil && attempts == 0)
        let result = try await openAdapter().execute(request) { _ in }
        let replay = try await openAdapter().execute(request) { _ in }
        let reconciled = try await openAdapter().reconcileCancellation(request)
        precondition(result.operations.count == 1 && replay.operations.count == 1 &&
                     reconciled?.operations.count == 1 && attempts == 1)
        print("PASS native Google move persists intent and both folder claims before writes; reopen and cancellation reuse one acknowledged move")
        let uncertain = try PendingCrossCloudMove.prepareGoogleRelocation(intent, sourceLocation: "fixture:/Source/Proof.docx",
            destinationLocation: "fixture:/Target/Proof.docx", root: roots.crossMoves)
        let uncertainRequest = try await openAdapter().request(.crossMove(uncertain))
        committed = false
        withholdReply = true
        let queueRoot = root.appendingPathComponent("Queue")
        func openQueue(_ adapter: CloudTransferCheckpoints) throws -> CloudTransferQueue {
            try CloudTransferQueue(directory: queueRoot, reconcileCancellation: adapter.reconcileCancellation,
                                   validateBindings: adapter.validateBindings, execute: adapter.execute)
        }
        var initialQueue: CloudTransferQueue? = try openQueue(openAdapter())
        let queueID = try initialQueue!.enqueue(uncertainRequest)
        try await wait { initialQueue?.snapshot().first.map { $0.state == .failed || $0.state == .paused } == true }
        let premature = try initialQueue?.result(queueID)
        precondition(premature == nil && attempts == 2 && committed)
        initialQueue = nil
        corruptRevision = true
        do {
            _ = try await openAdapter().reconcileCancellation(uncertainRequest)
            fatalError("Unacknowledged move was treated as cancelled")
        } catch let error as NSError { precondition(error.domain == "OpenCommander.Cloud") }
        precondition(attempts == 2)
        print("PASS cold reconciliation refuses a changed Google revision after lost reply without another write")
        corruptRevision = false
        let adapter = openAdapter()
        let recoveredQueue: CloudTransferQueue
        do { recoveredQueue = try openQueue(adapter) }
        catch { throw NSError(domain: "Reopen Google queue: \(error)", code: 1) }
        precondition(recoveredQueue.snapshot().first?.id == queueID)
        do { try recoveredQueue.resume(queueID) }
        catch { throw NSError(domain: "Resume Google queue: \(error)", code: 1) }
        try await wait { recoveredQueue.snapshot().first?.state == .completed }
        precondition(attempts == 2)
        let historyRoot = root.appendingPathComponent("History")
        do {
            let history = try CommanderHistoryStore(directory: historyRoot)
            let commit: (UUID, [OperationType]) throws -> Void = { id, operations in
                _ = try history.acceptCloud(id: id, operations: operations)
            }
            try await adapter.commitCompleted(recoveredQueue, id: queueID, history: commit)
            try await adapter.commitCompleted(recoveredQueue, id: queueID, history: commit)
        } catch { throw NSError(domain: "Commit Google queue History: \(error)", code: 1) }
        let savedHistory = try CommanderHistoryStore(directory: historyRoot).snapshot()
        precondition(savedHistory.history.count == 1)
        print("PASS reopened Google queue reconciles the lost reply without another mutation and commits one durable History entry")
        guard case .cloud(let record) = savedHistory.history[0], let receipt = record.undo else {
            throw NSError(domain: "Missing reconstructed Undo", code: 1)
        }
        let saved = try JSONEncoder().encode(receipt)
        let reopenedUndo = try JSONDecoder().decode(CloudUndoPayload.self, from: saved)
        _ = try await PersistentOnlineUndo.undo(reopenedUndo, client: cloud)
        precondition(!committed && undoWrites == 1 && attempts == 2)
        print("PASS serialized Google move Undo restores the original ID to its pinned source folder")
        try await checkMixedFolder(root: root, destinationName: "Box")
        try await checkMixedFolder(root: root, destinationName: "Box (1)")
        try await checkMixedFolder(root: root, destinationName: "Box", replacing: true)
    }

    private static func checkMixedFolder(root: URL, destinationName: String, replacing: Bool = false) async throws {
        let profile = CloudConnection(name: "Owned Google directory fixture", kind: "drive", remote: "fixture",
                                      configPath: "/private/tmp/unused-google-folder-queue.conf")
        let identity = "directory-fixture", namespace = "gdrive:" + String(repeating: "a", count: 64)
        var location = "Source"
        var folderName = "Box"
        var folderPath: String { location + "/" + folderName }
        let hasConflict = replacing || destinationName != "Box"
        var existingName = "Box"
        var existingVersion = 1
        var version = 5
        var writes = 0
        var changedExport = false
        var loseNextRenameReply = false
        func backendItem(_ name: String, id: String, size: Int = -1, folder: Bool = false) -> [String: Any] {
            ["Name": name, "Path": name, "ID": id, "Size": size, "IsDir": folder]
        }
        func parentID(_ path: String) -> String { path == "Source" ? "source_parent" : "target_parent" }
        func revision(directory: Bool) -> GoogleNativeDocumentRevision {
            .init(id: directory ? "owned_box" : "owned_document", title: directory ? folderName : "Proof",
                  mimeType: directory ? GoogleNativeDocumentRevision.folderMIMEType : "application/vnd.google-apps.document",
                  etag: "\"stable\"", version: String(directory ? version : version + 10),
                  parents: [.init(id: directory ? parentID(location) : "owned_box")],
                  labels: .init(trashed: false), modifiedDate: "2026-11-21T12:00:00Z")
        }
        let cloud = CloudFileClient(profile, transport: { _, _, operation, path, raw, file, complete in
            do {
                let bytes: Data
                switch operation {
                case "list":
                    let entries: [[String: Any]]
                    switch path {
                    case "":
                        entries = ["Source","Target"].map { backendItem($0, id: parentID($0), folder: true) }
                    case "Source", "Target":
                        let moving = path == location ? [backendItem(folderName, id: "owned_box", folder: true)] : []
                        let existing = path == "Target" && hasConflict ? [backendItem(existingName, id: "existing_box", folder: true)] : []
                        entries = moving + existing
                    case folderPath:
                        entries = [backendItem("Proof.pdf", id: "owned_document"),
                                   backendItem("Plain.txt", id: "owned_binary", size: 1),
                                   backendItem("Empty", id: "empty_folder", folder: true)]
                    case folderPath + "/Empty":
                        entries = []
                    case "Target/" + existingName where replacing:
                        entries = []
                    default: throw CloudConnection.failure("cloud_invalid")
                    }
                    bytes = try JSONSerialization.data(withJSONObject: entries)
                case "storage-entry":
                    guard ["Source", "Target"].contains(path) else { throw CloudConnection.failure("cloud_invalid") }
                    let id = parentID(path)
                    bytes = try JSONEncoder().encode(CloudStorageRoot(configurationIdentity: identity, namespace: namespace,
                        components: [path], entryExists: true, entryProviderID: id, entryParentProviderID: "fixture_root",
                        entryIsDirectory: true, directoryProviderID: id))
                case "export", "download":
                    guard let file, path == (folderPath + (operation == "export" ? "/Proof.pdf" : "/Plain.txt")) else {
                        throw CloudConnection.failure("cloud_invalid")
                    }
                    try Data([operation == "export" && changedExport ? 2 : 1]).write(to: file, options: .withoutOverwriting)
                    bytes = Data()
                case "google-native-rename":
                    guard let raw else { throw CloudConnection.failure("cloud_invalid") }
                    let request = try JSONDecoder().decode(GoogleNativeDocumentRename.self, from: Data(raw.utf8))
                    try request.validate()
                    let directory = request.directory == true
                    if request.objectID == "existing_box", replacing, directory, path == "Target/" + existingName {
                        func displacedRevision() -> GoogleNativeDocumentRevision {
                            .init(id: "existing_box", title: existingName, mimeType: GoogleNativeDocumentRevision.folderMIMEType,
                                  etag: "\"existing\"", version: String(existingVersion),
                                  parents: [.init(id: "target_parent")], labels: .init(trashed: false),
                                  modifiedDate: "2026-11-21T12:00:00Z")
                        }
                        if request.observationOnly != true {
                            guard request.expectedRevision == displacedRevision(), request.folderMove == nil,
                                  request.destinationName != folderName || location != "Target" else {
                                throw CloudConnection.failure("cloud_changed")
                            }
                            existingName = request.destinationName
                            existingVersion += 1
                            writes += 1
                            if writes == 1 || loseNextRenameReply {
                                loseNextRenameReply = false
                                throw URLError(.networkConnectionLost)
                            }
                        }
                        complete(try JSONEncoder().encode(displacedRevision()), nil)
                        return
                    }
                    let current = revision(directory: directory)
                    guard request.objectID == current.id,
                          path == (directory ? folderPath : folderPath + "/Proof.pdf") else {
                        throw CloudConnection.failure("cloud_invalid")
                    }
                    if request.observationOnly == true {
                        bytes = try JSONEncoder().encode(current)
                    } else {
                        guard directory, request.expectedRevision == current else {
                            throw CloudConnection.failure("cloud_changed")
                        }
                        if let move = request.folderMove {
                            guard move.sourceParentID == parentID(location),
                                  move.destinationParentID == parentID(move.destinationParentPath),
                                  !replacing || move.destinationParentPath != "Target" || existingName != request.destinationName,
                                  request.destinationName == (location == "Source" ? destinationName : "Box") else {
                                throw CloudConnection.failure("cloud_changed")
                            }
                            location = move.destinationParentPath
                        } else {
                            let rename = (folderName, request.destinationName)
                            let recoveryPrefix = ".OpenCommander-Recovery-"
                            func recovery(_ name: String) -> Bool {
                                name.hasPrefix(recoveryPrefix) &&
                                    UUID(uuidString: String(name.dropFirst(recoveryPrefix.count))) != nil
                            }
                            let retirement = (folderName == "Box" && recovery(request.destinationName)) ||
                                (recovery(folderName) && request.destinationName == "Box")
                            guard !hasConflict, location == "Source",
                                  retirement || [("Box", "Renamed"), ("Renamed", "Box"), ("Box", "bOX"), ("bOX", "Box")].contains(where: { $0 == rename })
                            else { throw CloudConnection.failure("cloud_changed") }
                        }
                        folderName = request.destinationName
                        version += 1
                        writes += 1
                        if writes == 1 || loseNextRenameReply {
                            loseNextRenameReply = false
                            throw URLError(.networkConnectionLost)
                        }
                        bytes = try JSONEncoder().encode(revision(directory: true))
                    }
                default: throw CloudConnection.failure("cloud_invalid")
                }
                complete(bytes, nil)
            } catch { complete(nil, error as NSError) }
        }, cancel: { _ in }, configurationIdentity: { identity })
        var roots = CloudTransferCheckpoints.Roots()
        roots.crossMoves = root.appendingPathComponent(replacing ? "MixedDirectoryReplacement" :
            hasConflict ? "MixedDirectoryKeepBoth" : "MixedDirectory")
        func adapter() -> CloudTransferCheckpoints {
            .init(roots: roots, client: { _ in cloud }, reservation: { _, path, writing in
                guard let path, ["/Source","/Target"].contains(path) else { throw CloudConnection.failure("cloud_invalid") }
                let name = String(path.dropFirst())
                return [.init(namespace: namespace, components: [name], writing: writing, directoryProviderID: parentID(name))]
            })
        }
        let folder = try await cloud.restoreReference(nil, path: "/Source/Box")
        let intent = try await cloud.prepareGoogleNativeRelocation(folder, to: destinationName, parentPath: "/Target",
                                                                  expectedParentID: "target_parent")
        if replacing {
            func request() async throws -> CloudTransferQueue.Request {
                let previous = try await cloud.restoreReference(nil, path: "/Target/Box")
                let displacement = try await cloud.prepareGoogleDirectoryRecoveryDelete(previous)
                let job = try PendingCrossCloudMove.prepareGoogleRelocation(intent, displacing: displacement,
                    sourceLocation: "/Source/Box", destinationLocation: "/Target/Box", root: roots.crossMoves)
                return try await adapter().request(.crossMove(job))
            }
            let cancelled = try await request()
            let empty = try await adapter().reconcileCancellation(cancelled)
            precondition(empty == nil && writes == 0)
            do {
                _ = try await adapter().execute(cancelled) { _ in }
                fatalError("Displacement reported success despite lost reply")
            } catch is URLError { }
            precondition(writes == 1 && location == "Source" && existingName != "Box")
            let rolledBack = try await adapter().reconcileCancellation(cancelled)
            let confirmed = try await adapter().reconcileCancellation(cancelled)
            precondition(rolledBack == nil && confirmed == nil && writes == 2 && location == "Source" && existingName == "Box")
            print("PASS lost Google folder displacement reply rolls back on cold Cancel, exactly once")
            let resumed = try await request()
            loseNextRenameReply = true
            do {
                _ = try await adapter().execute(resumed) { _ in }
                fatalError("Expected interruption after displacing the old destination")
            } catch is URLError { }
            precondition(writes == 3 && location == "Source" && existingName != "Box")
            let result = try await adapter().execute(resumed) { _ in }
            let completed = try await adapter().reconcileCancellation(resumed)
            guard result.operations.count == 1, completed?.operations.count == 1,
                  case .cloud(let record) = result.operations[0], let receipt = record.undo,
                  receipt.googleDisplacedDirectory?.first?.current.providerID == "existing_box" else {
                throw CloudConnection.failure("cloud_invalid")
            }
            precondition(writes == 4 && location == "Target" && existingName != "Box")
            let undo = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(receipt))
            _ = try await PersistentOnlineUndo.undo(undo, client: cloud)
            _ = try await PersistentOnlineUndo.undo(undo, client: cloud)
            precondition(writes == 6 && location == "Source" && existingName == "Box")
            print("PASS lost Google folder displacement reply resumes with one receipt, and repeated Undo restores both IDs once")
            return
        }
        let job = try PendingCrossCloudMove.prepareGoogleRelocation(intent, sourceLocation: "/Source/Box",
                                                                      destinationLocation: "/Target/" + destinationName, root: roots.crossMoves)
        let request = try await adapter().request(.crossMove(job))
        do {
            _ = try await adapter().execute(request) { _ in }
            fatalError("Mixed folder reported success despite lost reply")
        } catch is URLError { }
        precondition(writes == 1 && location == "Target" && folderName == destinationName)
        changedExport = true
        do {
            _ = try await adapter().execute(request) { _ in }
            fatalError("Mixed folder accepted changed native export under the same metadata")
        } catch let failure as NSError { precondition(failure.domain == "OpenCommander.Cloud") }
        precondition(writes == 1)
        changedExport = false
        let result = try await adapter().execute(request) { _ in }
        guard result.operations.count == 1, case .cloud(let record) = result.operations[0], let undo = record.undo else {
            throw CloudConnection.failure("cloud_invalid")
        }
        precondition(undo.googleDirectorySignature?.count == 32 && writes == 1)
        _ = try await PersistentOnlineUndo.undo(undo, client: cloud)
        _ = try await PersistentOnlineUndo.undo(undo, client: cloud)
        precondition(writes == 2 && location == "Source" && folderName == "Box")
        let destination = try await cloud.restoreReference(nil, path: "/Target")
        let remaining = try await cloud.toolChildren(of: destination.id)
        precondition(remaining.map(\.providerID) == (hasConflict ? ["existing_box"] : []))
        if hasConflict {
            print("PASS mixed Google directory keep-both recovers a lost reply and preserves the existing destination across repeated Undo")
        } else {
            print("PASS mixed Google directory verifies export content, recovers numeric revision drift and never repeats Undo")
            for name in ["Renamed", "bOX"] {
                let original = try await cloud.restoreReference(nil, path: "/Source/Box")
                let before = writes
                let receipt = try await cloud.renameGoogleNativeDocument(original, to: name)
                let renamed = try await cloud.restoreReference(nil, path: "/Source/" + name)
                precondition(writes == before + 1 && folderName == name && renamed.providerID == original.providerID)
                precondition(receipt.originalParent == nil && receipt.googleDirectorySignature?.count == 32)
                let reopened = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(receipt))
                _ = try await PersistentOnlineUndo.undo(reopened, client: cloud)
                _ = try await PersistentOnlineUndo.undo(reopened, client: cloud)
                precondition(writes == before + 2 && folderName == "Box" && location == "Source")
            }
            print("PASS mixed Google directory rename and case-only rename preserve the original object and support repeated Undo")

            let original = try await cloud.restoreReference(nil, path: "/Source/Box")
            let before = writes
            let rename = try await cloud.prepareGoogleNativeRelocation(original, to: "bOX", parentPath: nil, expectedParentID: nil)
            let renameJob = try PendingCrossCloudMove.prepareGoogleRelocation(rename, sourceLocation: "/Source/Box",
                destinationLocation: "/Source/bOX", root: roots.crossMoves)
            let renameRequest = try await adapter().request(.crossMove(renameJob))
            precondition(renameRequest.remote.count == 1 && renameRequest.remote[0].writing &&
                         renameRequest.remote[0].directoryProviderID == "source_parent")
            let queueRoot = root.appendingPathComponent("DirectoryRenameQueue")
            func queue(_ coordinator: CloudTransferCheckpoints) throws -> CloudTransferQueue {
                try CloudTransferQueue(directory: queueRoot, reconcileCancellation: coordinator.reconcileCancellation,
                                       validateBindings: coordinator.validateBindings, execute: coordinator.execute)
            }
            loseNextRenameReply = true
            var firstQueue: CloudTransferQueue? = try queue(adapter())
            let queueID = try firstQueue!.enqueue(renameRequest)
            try await wait { firstQueue?.snapshot().first.map { $0.state == .failed || $0.state == .paused } == true }
            let premature = try firstQueue?.result(queueID)
            precondition(premature == nil && writes == before + 1 && folderName == "bOX")
            firstQueue = nil

            let reopenedAdapter = adapter()
            let recoveredQueue = try queue(reopenedAdapter)
            precondition(recoveredQueue.snapshot().first?.id == queueID)
            let cancelled = try await reopenedAdapter.reconcileCancellation(renameRequest)
            guard let cancelled, cancelled.operations.count == 1,
                  case .cloud(let cancelledRecord) = cancelled.operations[0], cancelledRecord.actionKey == "rename_button" else {
                throw CloudConnection.failure("cloud_invalid")
            }
            try recoveredQueue.resume(queueID)
            try await wait { recoveredQueue.snapshot().first?.state == .completed }
            precondition(writes == before + 1)
            let historyRoot = root.appendingPathComponent("DirectoryRenameHistory")
            do {
                let history = try CommanderHistoryStore(directory: historyRoot)
                let commit: (UUID, [OperationType]) throws -> Void = { id, operations in
                    _ = try history.acceptCloud(id: id, operations: operations)
                }
                try await reopenedAdapter.commitCompleted(recoveredQueue, id: queueID, history: commit)
                try await reopenedAdapter.commitCompleted(recoveredQueue, id: queueID, history: commit)
            }
            let records = try CommanderHistoryStore(directory: historyRoot).snapshot().history
            guard records.count == 1, case .cloud(let record) = records[0], record.actionKey == "rename_button",
                  let receipt = record.undo, receipt.current.providerID == original.providerID else {
                throw CloudConnection.failure("cloud_invalid")
            }
            _ = try await PersistentOnlineUndo.undo(receipt, client: cloud)
            _ = try await PersistentOnlineUndo.undo(receipt, client: cloud)
            precondition(writes == before + 2 && folderName == "Box" && location == "Source")
            print("PASS mixed Google directory rename reopens the same queue after a lost reply with one History receipt and repeatable Undo")

            let restored = try await cloud.restoreReference(nil, path: "/Source/Box")
            let beforeDelete = writes
            let deletion = try await cloud.prepareGoogleDirectoryRecoveryDelete(restored)
            let retainedName = deletion.request.destinationName
            let deleteJob = try PendingCrossCloudMove.prepareGoogleRelocation(deletion,
                sourceLocation: "/Source/Box", destinationLocation: "/Source/" + retainedName, root: roots.crossMoves)
            let deleteRequest = try await adapter().request(.crossMove(deleteJob))
            let notStarted = try await adapter().reconcileCancellation(deleteRequest)
            precondition(notStarted == nil && writes == beforeDelete && folderName == "Box")
            loseNextRenameReply = true
            var deleteProgress: [CloudTransferQueue.Progress] = []
            do {
                _ = try await adapter().execute(deleteRequest) { deleteProgress.append($0) }
                fatalError("Mixed folder deletion reported success despite lost reply")
            } catch is URLError {}
            precondition(deleteProgress.contains { $0.phase == .verifying } &&
                         !deleteProgress.contains { $0.phase == .reading },
                         "Provider readback during folder deletion appeared as a download")
            precondition(writes == beforeDelete + 1 && folderName == retainedName)
            let cancelledDeletion = try await adapter().reconcileCancellation(deleteRequest)
            guard let cancelledDeletion, cancelledDeletion.operations.count == 1,
                  case .cloud(let recoveredDelete) = cancelledDeletion.operations[0], recoveredDelete.actionKey == "delete" else {
                throw CloudConnection.failure("cloud_invalid")
            }
            let result = try await adapter().execute(deleteRequest) { _ in }
            let retained = try await cloud.restoreReference(nil, path: "/Source/" + retainedName)
            guard result.operations.count == 1, case .cloud(let deleteRecord) = result.operations[0],
                  deleteRecord.actionKey == "delete", let undo = deleteRecord.undo,
                  retained.providerID == restored.providerID, writes == beforeDelete + 1 else {
                throw CloudConnection.failure("cloud_invalid")
            }
            _ = try await PersistentOnlineUndo.undo(undo, client: cloud)
            _ = try await PersistentOnlineUndo.undo(undo, client: cloud)
            precondition(writes == beforeDelete + 2 && folderName == "Box" && location == "Source")
            print("PASS mixed Google directory deletion retains the original object and restores it through History after a lost reply")
        }
    }
}
