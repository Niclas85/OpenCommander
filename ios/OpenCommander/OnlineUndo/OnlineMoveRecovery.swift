#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import Darwin
import CryptoKit

/// Same-account native moves operate on the selected containers themselves.
/// Children are never copied/deleted; their IDs, links and current contents
/// travel with the server-side container move, including concurrent child edits.
@MainActor enum PendingNativeAtomicMove {
    private enum Phase: String, Codable { case ready, retaining, retained, moving, completed, rollingBack, rolledBack }
    private struct State: Codable {
        var version = 1
        let job: UUID
        var phase: Phase = .ready
    }
    private struct Receipt: Codable { let job: UUID; let undo: CloudUndoPayload }
    private struct UndoState: Codable { let identity: Data; var sourceReturning = false; var previousReturning = false }
    private static func fail() -> NSError { CloudConnection.failure("cloud_undo_changed") }
    static func backupName(_ job: PendingCrossCloudMove.Job) -> String { ".OpenCommander-Replaced-" + job.id.uuidString }
    private static func recovery(_ job: PendingCrossCloudMove.Job) -> NSError {
        NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "remote_replace_recovery", HistoryFailure.recoveryNameUserInfoKey: backupName(job)])
    }
    static func eligible(_ job: PendingCrossCloudMove.Job) -> Bool {
        let file = job.nativeAtomicMoveVersion == 2
        guard (job.nativeAtomicMoveVersion == 1 && job.singleFile == false) || (file && job.singleFile == true), job.copyOnly != true,
              job.copyVersionFormat == nil, job.copySourceLeafOnly == nil, job.providerSource == nil, job.nativeSource == nil, job.nativeReplacingVersion == nil,
              job.endpoint == job.sourceEndpoint, job.account == job.sourceAccount,
              job.nativeTreePublication == nil, job.providerTreePublication == nil,
              job.nativeMoveQueueVersion == nil, job.providerMoveQueueVersion == nil,
              job.nativeProviderMoveQueueVersion == nil, job.nativeNativeMoveQueueVersion == nil,
              let drive = job.nativeAtomicDrive, OneDriveStorageResolver.validID(drive),
              job.replacing.map({ $0.id != job.sourceID && $0.name == job.name && OneDriveStorageResolver.validID($0.id) }) != false,
              job.sourcePath != nil, job.parentPath != nil,
              let storage = job.nativeSourceStorage,
              file ? (storage.entryProviderID == job.sourceID && storage.entryIsDirectory == false && storage.directoryProviderID == nil) : storage.directoryProviderID == job.sourceID,
              let parent = job.nativeSourceParentStorage, parent.directoryProviderID == storage.entryParentProviderID,
              OneDriveStorageResolver.validID(job.sourceID) else { return false }
        do { try storage.validate(); try parent.validate() } catch { return false }
        return true
    }
    static func reservations(_ job: PendingCrossCloudMove.Job, client: OneDriveClient) async throws -> [CloudTransferQueue.RemoteAccess] {
        guard eligible(job), client.clientID == job.endpoint, try await client.accountIdentity() == job.account,
              let parent = job.nativeSourceParentStorage, let storage = job.nativeSourceStorage,
              let path = job.sourcePath else { throw fail() }
        let actual = try await client.storageEntry(String((path as NSString).deletingLastPathComponent.drop(while: { $0 == "/" })))
        guard actual == parent else { throw fail() }
        var scopes = try parent.scopes(relative: "").map { CloudTransferQueue.RemoteAccess(namespace: $0.namespace, components: $0.components, writing: true,
            parentProviderID: parent.entryParentProviderID, directoryProviderID: parent.directoryProviderID) }
        scopes += try storage.scopes(relative: "").map { .init(namespace: $0.namespace, components: $0.components, writing: true,
            parentProviderID: storage.entryParentProviderID, directoryProviderID: storage.directoryProviderID) }
        let aliases = Set(((parent.aliases ?? []) + (storage.aliases ?? [])).map(\.namespace))
        scopes += aliases.sorted().map { .init(namespace: $0, components: [], writing: true) }
        return scopes.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
    private static func checked(_ id: String, folder: Bool, drive: String, client: OneDriveClient) async throws -> OneDriveItem {
        let item = try await client.metadata(id)
        guard item.id == id, item.isFolder == folder, (folder ? item.file == nil : item.file != nil), item.remoteItem == nil, item.deleted == nil, item.root == nil,
              item.parentReference?.driveId == drive, item.eTag?.isEmpty == false else { throw fail() }
        return item
    }
    private static func vacant(_ parent: String, _ name: String, excluding originalID: String? = nil, client: OneDriveClient) async throws {
        guard !(try await client.children(of: parent)).contains(where: { $0.id != originalID && OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(name) }) else { throw fail() }
    }
    static func actionKey(_ job: PendingCrossCloudMove.Job) -> String {
        guard eligible(job), job.replacing == nil, job.name != job.sourceName,
              let original = job.nativeSourceParentStorage?.directoryProviderID else { return "move" }
        let prefix = job.endpoint + ":"
        let parent = job.parent ?? (job.account.hasPrefix(prefix) ? String(job.account.dropFirst(prefix.count)) : "")
        return parent == original ? "rename_button" : "move"
    }
    static func isCaseRename(_ job: PendingCrossCloudMove.Job) -> Bool {
        actionKey(job) == "rename_button" && OneDriveConflictNames.key(job.name) == OneDriveConflictNames.key(job.sourceName)
    }
    private static func target(_ job: PendingCrossCloudMove.Job, drive: String, client: OneDriveClient) async throws -> OneDriveItem {
        // Native accountIdentity is clientID + ':' + the actual root ID. A
        // root destination may be represented by nil in historical intents.
        let prefix = client.clientID + ":"
        guard job.account.hasPrefix(prefix) else { throw fail() }
        let expected = job.parent ?? String(job.account.dropFirst(prefix.count))
        let item = try await client.metadata(job.parent)
        guard item.id == expected, item.isFolder, item.remoteItem == nil, item.deleted == nil,
              item.parentReference?.driveId == drive, job.parent != nil || item.root != nil else { throw fail() }
        return item
    }
    static func run(_ job: PendingCrossCloudMove.Job, client: OneDriveClient, root: URL,
                    allowMutation: Bool, authority: () async throws -> Void) async throws -> CloudUndoPayload? {
        if job.replacing == nil { return try await runRelocation(job, client: client, root: root, allowMutation: allowMutation, authority: authority) }
        guard eligible(job), let previous = job.replacing, let drive = job.nativeAtomicDrive,
              let sourceParent = job.nativeSourceParentStorage?.directoryProviderID,
              client.clientID == job.endpoint, try await client.accountIdentity() == job.account else { throw fail() }
        let parent = try await target(job, drive: drive, client: client)
        let store = try CommanderPrivateStore(PendingCrossCloudMove.folder(job, root: root))
        var state: State
        if let bytes = try store.read("atomic-native-state-v1.json", maximum: 64 * 1024) {
            state = try JSONDecoder().decode(State.self, from: bytes)
            guard state.version == 1, state.job == job.id else { throw fail() }
        } else { state = State(job: job.id) }
        func save(_ phase: Phase) throws { state.phase = phase; try store.write(JSONEncoder().encode(state), name: "atomic-native-state-v1.json", maximum: 64 * 1024) }
        func pair() async throws -> (OneDriveItem, OneDriveItem) {
            let source = try await checked(job.sourceID, folder: job.singleFile != true, drive: drive, client: client)
            let old = try await checked(previous.id, folder: previous.content[""] == "directory", drive: drive, client: client)
            guard (source.parentReference?.id == sourceParent && source.name == job.sourceName) ||
                    (source.parentReference?.id == parent.id && source.name == job.name),
                  old.parentReference?.id == parent.id,
                  old.name == job.name || old.name == backupName(job) else { throw fail() }
            return (source, old)
        }
        func completed(_ source: OneDriveItem, _ old: OneDriveItem) throws -> CloudUndoPayload {
            guard [.moving, .completed].contains(state.phase), source.parentReference?.id == parent.id,
                  source.name == job.name, old.name == backupName(job) else { throw fail() }
            var payload = CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "nativeReplaceMove",
                current: .init(id: source.id, name: job.name, path: nil, parent: parent.id, parentPath: nil, content: ["": job.singleFile == true ? "file" : "directory"]),
                previous: .init(id: old.id, name: backupName(job), path: nil, parent: parent.id, parentPath: nil, content: previous.content),
                originalName: job.sourceName, originalParent: sourceParent)
            payload.nativeAtomicMove = .init(nonce: job.id, drive: drive)
            if job.singleFile == true { payload.nativeAtomicMove?.version = 2; payload.nativeAtomicMove?.isDirectory = false }
            try payload.validate()
            if let bytes = try store.read("atomic-native-receipt-v1.json", maximum: 16 * 1024 * 1024) {
                let saved = try JSONDecoder().decode(Receipt.self, from: bytes)
                guard saved.job == job.id, saved.undo == payload else { throw fail() }
            } else { try store.write(JSONEncoder().encode(Receipt(job: job.id, undo: payload)), name: "atomic-native-receipt-v1.json", maximum: 16 * 1024 * 1024) }
            try save(.completed); return payload
        }
        try await authority()
        var (source, old) = try await pair()
        if source.parentReference?.id == parent.id && source.name == job.name {
            let payload = try completed(source, old); try await authority(); return payload
        }
        if old.name == job.name {
            guard [.ready, .retaining, .rollingBack, .rolledBack].contains(state.phase) else { throw fail() }
            if !allowMutation { return nil }
            try await vacant(parent.id, backupName(job), client: client)
            try save(.retaining); try await authority(); try Task.checkCancellation()
            try await client.move(old, parent: parent.id, name: backupName(job))
            (source, old) = try await pair()
        }
        guard source.parentReference?.id == sourceParent, source.name == job.sourceName, old.name == backupName(job),
              [.retaining, .retained, .moving, .rollingBack].contains(state.phase) else { throw fail() }
        if !allowMutation { throw recovery(job) }
        if state.phase == .rollingBack {
            try await vacant(parent.id, job.name, client: client); try await authority(); try Task.checkCancellation()
            try await client.move(old, parent: parent.id, name: job.name); try save(.rolledBack)
            throw recovery(job) // A subsequent explicit Resume starts a new attempt.
        }
        try save(.retained)
        do {
            // The pair/vacancy reads do not mutate anything. Revalidate the
            // complete admitted footprint once, immediately before the
            // conditional source move below, instead of resolving it twice
            // with only these read-only observations between the checks.
            try Task.checkCancellation()
            (source, old) = try await pair()
            guard source.parentReference?.id == sourceParent, source.name == job.sourceName, old.name == backupName(job) else { throw fail() }
            try await vacant(parent.id, job.name, client: client)
            try save(.moving); try await authority(); try Task.checkCancellation()
            // Fresh If-Match plus conflict=fail. No data upload/copy/delete.
            try await client.move(source, parent: parent.id, name: job.name)
            (source, old) = try await pair()
            let payload = try completed(source, old); try await authority(); return payload
        } catch {
            let original = error
            let ns = error as NSError
            if Task.isCancelled || error is CancellationError || (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled) { throw original }
            // Never replay a failed source move. Read the exact selected IDs.
            if let observed = try? await pair(), observed.0.parentReference?.id == parent.id, observed.0.name == job.name {
                let payload = try completed(observed.0, observed.1); try await authority(); return payload
            }
            if let observed = try? await pair(), observed.0.parentReference?.id == sourceParent,
               observed.0.name == job.sourceName, observed.1.name == backupName(job) {
                do {
                    try await vacant(parent.id, job.name, client: client); try save(.rollingBack)
                    try await authority(); try Task.checkCancellation()
                    try await client.move(observed.1, parent: parent.id, name: job.name)
                    let restored = try await pair()
                    guard restored.0.parentReference?.id == sourceParent, restored.1.name == job.name else { throw fail() }
                    try save(.rolledBack)
                } catch { throw recovery(job) }
            }
            throw original
        }
    }
    private static func runRelocation(_ job: PendingCrossCloudMove.Job, client: OneDriveClient, root: URL,
                                      allowMutation: Bool, authority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard eligible(job), job.replacing == nil, let drive = job.nativeAtomicDrive,
              let originalParent = job.nativeSourceParentStorage?.directoryProviderID,
              client.clientID == job.endpoint, try await client.accountIdentity() == job.account else { throw fail() }
        let parent = try await target(job, drive: drive, client: client)
        guard parent.id != originalParent || job.name != job.sourceName else { throw fail() }
        let store = try CommanderPrivateStore(PendingCrossCloudMove.folder(job, root: root))
        var state: State
        if let bytes = try store.read("atomic-native-state-v1.json", maximum: 64 * 1024) {
            state = try JSONDecoder().decode(State.self, from: bytes)
            guard state.version == 1, state.job == job.id, [.ready, .moving, .completed].contains(state.phase) else { throw fail() }
        } else { state = State(job: job.id) }
        func save(_ phase: Phase) throws { state.phase = phase; try store.write(JSONEncoder().encode(state), name: "atomic-native-state-v1.json", maximum: 64 * 1024) }
        func observed() async throws -> OneDriveItem {
            let item = try await checked(job.sourceID, folder: job.singleFile != true, drive: drive, client: client)
            guard (item.parentReference?.id == originalParent && item.name == job.sourceName) ||
                    (item.parentReference?.id == parent.id && item.name == job.name) else { throw fail() }
            return item
        }
        func finish(_ item: OneDriveItem) throws -> CloudUndoPayload {
            guard [.moving, .completed].contains(state.phase), item.parentReference?.id == parent.id, item.name == job.name else { throw fail() }
            var payload = CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "nativeMove",
                current: .init(id: item.id, name: job.name, path: nil, parent: parent.id, parentPath: nil, content: ["": job.singleFile == true ? "file" : "directory"]),
                originalName: job.sourceName, originalParent: originalParent)
            payload.nativeAtomicMove = .init(nonce: job.id, drive: drive)
            if job.singleFile == true { payload.nativeAtomicMove?.version = 2; payload.nativeAtomicMove?.isDirectory = false }
            try payload.validate()
            if let bytes = try store.read("atomic-native-receipt-v1.json", maximum: 16 * 1024 * 1024) {
                let saved = try JSONDecoder().decode(Receipt.self, from: bytes)
                guard saved.job == job.id, saved.undo == payload else { throw fail() }
            } else { try store.write(JSONEncoder().encode(Receipt(job: job.id, undo: payload)), name: "atomic-native-receipt-v1.json", maximum: 16 * 1024 * 1024) }
            try save(.completed); return payload
        }
        try await authority()
        let item = try await observed()
        if item.parentReference?.id == parent.id && item.name == job.name {
            let result = try finish(item); try await authority(); return result
        }
        guard state.phase != .completed else { throw fail() }
        if !allowMutation { return nil } // No selected-object mutation committed.
        let caseRename = parent.id == originalParent && job.name != job.sourceName &&
            OneDriveConflictNames.key(job.name) == OneDriveConflictNames.key(job.sourceName)
        try await vacant(parent.id, job.name, excluding: caseRename ? item.id : nil, client: client)
        try save(.moving); try await authority(); try Task.checkCancellation()
        do { try await client.move(item, parent: parent.id, name: job.name) }
        catch {
            let original = error
            if Task.isCancelled || error is CancellationError { throw original }
            // A lost success response is an observation, never a second move.
            guard let moved = try? await observed(), moved.parentReference?.id == parent.id, moved.name == job.name else { throw original }
            let result = try finish(moved); try await authority(); return result
        }
        let result = try await finish(observed()); try await authority(); return result
    }
    private static func undoRelocation(_ payload: CloudUndoPayload, client: OneDriveClient) async throws -> String? {
        guard payload.kind == "nativeMove", let proof = payload.nativeAtomicMove,
              let originalParent = payload.originalParent, let originalName = payload.originalName,
              let parent = payload.current.parent, client.clientID == payload.endpoint,
              try await client.accountIdentity() == payload.account else { throw fail() }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let identity = Data(SHA256.hash(data: try encoder.encode(payload)))
        let store = try CommanderPrivateStore((client.nativeUndoDirectory ?? CommanderCloudJournalLocation.directory("NativeUndo")).appendingPathComponent("AtomicMoves").appendingPathComponent(proof.nonce.uuidString))
        var state: UndoState
        if let bytes = try store.read("undo-v1.json", maximum: 64 * 1024) {
            state = try JSONDecoder().decode(UndoState.self, from: bytes); guard state.identity == identity else { throw fail() }
        } else { state = UndoState(identity: identity) }
        let item = try await checked(payload.current.id, folder: payload.current.content[""] == "directory", drive: proof.drive, client: client)
        if item.parentReference?.id == originalParent && item.name == originalName { return nil }
        guard item.parentReference?.id == parent, item.name == payload.current.name else { throw fail() }
        let caseRename = parent == originalParent && originalName != payload.current.name &&
            OneDriveConflictNames.key(originalName) == OneDriveConflictNames.key(payload.current.name)
        try await vacant(originalParent, originalName, excluding: caseRename ? item.id : nil, client: client)
        state.sourceReturning = true; try store.write(JSONEncoder().encode(state), name: "undo-v1.json", maximum: 64 * 1024)
        try Task.checkCancellation(); try await client.move(item, parent: originalParent, name: originalName)
        let restored = try await checked(payload.current.id, folder: payload.current.content[""] == "directory", drive: proof.drive, client: client)
        guard restored.parentReference?.id == originalParent, restored.name == originalName,
              try await client.accountIdentity() == payload.account else { throw fail() }
        return nil
    }
    static func undo(_ payload: CloudUndoPayload, client: OneDriveClient) async throws -> String? {
        try payload.validate()
        if payload.kind == "nativeMove" { return try await undoRelocation(payload, client: client) }
        guard payload.kind == "nativeReplaceMove", let proof = payload.nativeAtomicMove, let previous = payload.previous,
              let originalParent = payload.originalParent, let originalName = payload.originalName,
              let parent = payload.current.parent, client.clientID == payload.endpoint,
              try await client.accountIdentity() == payload.account else { throw fail() }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let identity = Data(SHA256.hash(data: try encoder.encode(payload)))
        let store = try CommanderPrivateStore((client.nativeUndoDirectory ?? CommanderCloudJournalLocation.directory("NativeUndo")).appendingPathComponent("AtomicMoves").appendingPathComponent(proof.nonce.uuidString))
        var state: UndoState
        if let bytes = try store.read("undo-v1.json", maximum: 64 * 1024) {
            state = try JSONDecoder().decode(UndoState.self, from: bytes); guard state.identity == identity else { throw fail() }
        } else { state = UndoState(identity: identity) }
        func save() throws { try store.write(JSONEncoder().encode(state), name: "undo-v1.json", maximum: 64 * 1024) }
        func pair() async throws -> (OneDriveItem, OneDriveItem) {
            let source = try await checked(payload.current.id, folder: payload.current.content[""] == "directory", drive: proof.drive, client: client)
            let old = try await checked(previous.id, folder: previous.content[""] == "directory", drive: proof.drive, client: client)
            guard (source.parentReference?.id == parent && source.name == payload.current.name) ||
                    (source.parentReference?.id == originalParent && source.name == originalName),
                  old.parentReference?.id == parent, old.name == previous.name || old.name == payload.current.name,
                  try await client.accountIdentity() == payload.account else { throw fail() }
            return (source, old)
        }
        var (source, old) = try await pair()
        if source.parentReference?.id == originalParent && source.name == originalName && old.name == payload.current.name { return nil }
        if source.parentReference?.id == parent && source.name == payload.current.name {
            guard old.name == previous.name else { throw fail() }
            try await vacant(originalParent, originalName, client: client)
            state.sourceReturning = true; try save(); try Task.checkCancellation()
            try await client.move(source, parent: originalParent, name: originalName)
            (source, old) = try await pair()
        }
        guard source.parentReference?.id == originalParent, source.name == originalName, old.name == previous.name else { throw fail() }
        try await vacant(parent, payload.current.name, client: client)
        state.previousReturning = true; try save(); try Task.checkCancellation()
        try await client.move(old, parent: parent, name: payload.current.name)
        let restored = try await pair()
        guard restored.0.parentReference?.id == originalParent, restored.0.name == originalName,
              restored.1.name == payload.current.name else { throw fail() }
        return nil
    }
}

@MainActor enum PendingOnlineMove {
    struct NativeSource: Codable {
        var version = 1
        let drive: String
        let versions: [String: String]
    }
    struct Job: Codable {
        let id: UUID
        let endpoint: String
        let account: String
        let source: CloudUndoPayload.Object
        let tag: String
        let uploaded: CloudUndoPayload?
        let local: Data?
        let sourceLocation: String
        let destinationLocation: String
        var nativeSource: NativeSource? = nil
        var providerSource: CloudUndoPayload.ProviderSourceProof? = nil
        var recoveryName: String { ".OpenCommander-Moved-" + id.uuidString }
    }
    private static var active = Set<UUID>()
    nonisolated static var directory: URL {
        CommanderCloudJournalLocation.directory("CloudMoves")
    }
    static func pending(root: URL = directory) throws -> [Job] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).compactMap { entry in
            guard UUID(uuidString: entry.deletingPathExtension().lastPathComponent) != nil, entry.pathExtension == "json" else { return nil }
            let data = try Data(contentsOf: entry)
            guard data.count <= 32 * 1024 * 1024 else { throw CloudConnection.failure("cloud_undo_changed") }
            let job = try JSONDecoder().decode(Job.self, from: data)
            guard entry.lastPathComponent == job.id.uuidString + ".json", (job.uploaded != nil) != (job.local != nil) else { throw CloudConnection.failure("cloud_undo_changed") }
            return job
        }
    }
    static func prepare(_ client: any CommanderOnlineClient, item: OneDriveItem, content: [String: String],
                        uploaded: CloudUndoPayload? = nil, local: FileUndoRecord? = nil,
                        sourceLocation: String, destinationLocation: String, root: URL = directory,
                        expectedProviderSource: CloudUndoPayload.ProviderSourceProof? = nil) async throws -> Job {
        let account = try await client.accountIdentity()
        guard (uploaded != nil) != (local != nil), let tag = item.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
        let current: OneDriveItem
        let freshContent: [String: String]
        if !item.isFolder, let cloud = CommanderProviderSourceIdentity.supported(client) {
            (current, freshContent) = try await cloud.verifiedFileSnapshot(item)
        } else {
            current = try await client.metadata(item.id)
            guard current.name == item.name, current.eTag == tag,
                  current.providerID == item.providerID else { throw CloudConnection.failure("cloud_undo_changed") }
            freshContent = try await CommanderOnlineTools.contentSnapshot(client, item: item)
        }
        guard freshContent == content else { throw CloudConnection.failure("cloud_undo_changed") }
        if let uploaded { try uploaded.validate(); guard ["remove", "replacement"].contains(uploaded.kind), uploaded.current.content == content else { throw CloudConnection.failure("cloud_undo_changed") } }
        var nativeSource: NativeSource?
        var providerSource: CloudUndoPayload.ProviderSourceProof?
        if let native = client as? OneDriveClient {
            guard current.remoteItem == nil, current.deleted == nil, current.root == nil,
                  let drive = current.parentReference?.driveId, !drive.isEmpty else { throw CloudConnection.failure("cloud_undo_changed") }
            let versions = try await native.remoteSnapshot(current)
            guard versions[current.id] == tag, try await native.metadata(current.id).eTag == tag else { throw CloudConnection.failure("cloud_undo_changed") }
            nativeSource = NativeSource(drive: drive, versions: versions)
        } else if let cloud = CommanderProviderSourceIdentity.supported(client) {
            providerSource = try await CommanderProviderSourceIdentity.capture(item, client: cloud)
            guard expectedProviderSource == nil || expectedProviderSource == providerSource else { throw CloudConnection.failure("cloud_undo_changed") }
            _ = try await CommanderProviderSourceIdentity.verify(providerSource!, item: current, client: cloud, originalVersion: true)
        }
        guard expectedProviderSource == nil || providerSource != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        guard try await client.accountIdentity() == account else { throw CloudConnection.failure("cloud_undo_account") }
        var job = Job(id: UUID(), endpoint: client.clientID, account: account,
            source: .init(id: current.id, name: current.name, path: try await client.durablePath(current.id),
                parent: current.parentReference?.id, parentPath: try await client.durablePath(current.parentReference?.id), content: content), tag: tag,
            uploaded: uploaded, local: try local.map { try JSONEncoder().encode($0) },
            sourceLocation: sourceLocation, destinationLocation: destinationLocation)
        job.nativeSource = nativeSource
        job.providerSource = providerSource
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try CommanderPrivateStore(root).write(JSONEncoder().encode(job), name: job.id.uuidString + ".json", maximum: 32 * 1024 * 1024)
        return job
    }
    static func resume(_ job: Job, client: any CommanderOnlineClient,
                       targetClient: (any CommanderOnlineClient)? = nil,
                       allowRetirement: Bool = true,
                       validateAuthority: () async throws -> Void = {}) async throws -> CloudUndoPayload {
        guard let result = try await recover(job, client: client, targetClient: targetClient,
            allowRetirement: allowRetirement, acceptOriginal: false, validateAuthority: validateAuthority) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        return result
    }
    static func reconcileDownloadRetirement(_ job: Job, client: any CommanderOnlineClient,
                                            validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard job.local != nil, job.uploaded == nil else { throw CloudConnection.failure("cloud_undo_changed") }
        return try await recover(job, client: client, targetClient: nil, allowRetirement: false,
            acceptOriginal: true, validateAuthority: validateAuthority)
    }
    private static func recover(_ job: Job, client: any CommanderOnlineClient,
                                targetClient: (any CommanderOnlineClient)?, allowRetirement: Bool, acceptOriginal: Bool,
                                validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard active.insert(job.id).inserted else { throw CloudConnection.failure("cloud_undo_changed") }
        defer { active.remove(job.id) }
        guard client.clientID == job.endpoint, try await client.accountIdentity() == job.account,
              (job.uploaded != nil) != (job.local != nil) else { throw CloudConnection.failure("cloud_undo_account") }
        let local = try job.local.map { try JSONDecoder().decode(FileUndoRecord.self, from: $0) }
        func verifyNativeSource(_ item: OneDriveItem, original: Bool) async throws -> CloudUndoPayload.ProviderSourceProof? {
            if let cloud = CommanderProviderSourceIdentity.supported(client) {
                guard job.nativeSource == nil else { throw CloudConnection.failure("cloud_undo_changed") }
                guard let proof = job.providerSource else {
                    guard !item.isFolder else { throw CloudConnection.failure("cloud_undo_changed") }
                    return nil // Legacy regular-file move; no new authority inferred.
                }
                return try await CommanderProviderSourceIdentity.verify(proof, item: item, client: cloud, originalVersion: original)
            }
            guard let native = client as? OneDriveClient else {
                guard job.nativeSource == nil, job.providerSource == nil else { throw CloudConnection.failure("cloud_undo_changed") }
                return nil
            }
            guard job.providerSource == nil else { throw CloudConnection.failure("cloud_undo_changed") }
            // Native IDs survive a rename. A same-name/same-byte recovery root
            // is never a substitute for the source saved in the move intent.
            guard item.id == job.source.id, item.remoteItem == nil, item.deleted == nil, item.root == nil,
                  item.isFolder == (job.source.content[""] == "directory"),
                  !item.isFolder || job.nativeSource != nil else { throw CloudConnection.failure("cloud_undo_changed") }
            if let proof = job.nativeSource {
                guard proof.version == 1, !proof.drive.isEmpty, proof.drive.utf8.count <= 4096,
                      proof.versions.count <= 100_000, proof.versions[job.source.id] == job.tag,
                      item.parentReference?.driveId == proof.drive else { throw CloudConnection.failure("cloud_undo_changed") }
                let versions = try await native.remoteSnapshot(item)
                guard versions[item.id] == item.eTag,
                      original ? versions == proof.versions :
                        (try CloudUndoPayload.FolderRetirement.childDigest(versions, root: item.id)) ==
                        (try CloudUndoPayload.FolderRetirement.childDigest(proof.versions, root: job.source.id)),
                      try await native.remoteSnapshot(item) == versions else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            return nil
        }
        func snapshotOfFreshEntry(_ item: OneDriveItem, client: any CommanderOnlineClient) async throws -> [String: String] {
            if let cloud = CommanderProviderSourceIdentity.supported(client), !item.isFolder,
               item.size != nil, item.providerID != nil, item.eTag != nil, cloud.validFileName(item.name) {
                // The point lookup already supplies the pre-download identity and revision.
                // The verified download still checks both against a fresh read on completion.
                return try await cloud.verifiedListedFileSnapshot(item).1
            }
            return try await CommanderOnlineTools.contentSnapshot(client, item: item)
        }
        func verifyDestination() async throws {
            if let uploaded = job.uploaded {
                try uploaded.validate()
                let target = try targetClient ?? PersistentOnlineUndo.client(uploaded.endpoint)
                guard ["remove", "replacement"].contains(uploaded.kind), uploaded.current.content == job.source.content,
                      target.clientID == uploaded.endpoint, try await target.accountIdentity() == uploaded.account else { throw CloudConnection.failure("cloud_undo_account") }
                let current = try await target.restoreReference(uploaded.current.id, path: uploaded.current.path)
                try await PersistentOnlineUndo.verifyPrevious(uploaded, client: target, current: current)
                // A matching download cannot establish that a native tree still
                // contains our published objects. Bind the saved descendant IDs
                // and versions before retaining a source and before completion.
                try await PersistentOnlineUndo.verifyUploadedFolder(uploaded, client: target)
                guard current.name == uploaded.current.name,
                      try await snapshotOfFreshEntry(current, client: target) == job.source.content else { throw CloudConnection.failure("cloud_undo_changed") }
            } else if let local {
                guard local.replacedBackup == nil || local.hasVerifiedRecoveryProof else { throw CloudConnection.failure("cloud_undo_changed") }
                try await Task.detached { try local.verifyUnchangedDestination(); try local.verifyRecovery() }.value
                guard try await RemoteContent.snapshotAsync(local.destination) == job.source.content else { throw CloudConnection.failure("cloud_undo_changed") }
            } else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        var parent = job.source.parent
        // Older intents created from Graph listing rows can omit parentReference.
        // Resolve only by the saved stable item ID, with name/version/content
        // guards; never guess root or search by name across the user's drive.
        if parent == nil, client is OneDriveClient {
            let current = try await client.metadata(job.source.id)
            guard (current.name == job.source.name && current.eTag == job.tag) || current.name == job.recoveryName,
                  try await CommanderOnlineTools.contentSnapshot(client, item: current) == job.source.content else { throw CloudConnection.failure("cloud_undo_changed") }
            guard let resolved = current.parentReference?.id else { throw CloudConnection.failure("cloud_undo_changed") }
            parent = resolved
        }
        if let id = parent { parent = try await client.restoreReference(id, path: job.source.parentPath).id }
        let listing = try await client.children(of: parent)
        var retained = listing.first { $0.name == job.recoveryName }
        if retained == nil {
            guard allowRetirement || acceptOriginal else { throw CloudConnection.failure("cloud_undo_changed") }
            guard !listing.contains(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.recoveryName) }) else { throw CloudConnection.failure("cloud_undo_changed") }
            // A new retirement requires a verified destination. When the
            // rename already happened, the common final proof below checks
            // the destination before producing a receipt without any write.
            if local == nil { try await verifyDestination() }
            let current = try await client.restoreReference(job.source.id, path: job.source.path)
            guard current.name == job.source.name, current.eTag == job.tag, current.parentReference?.id == parent,
                  try await snapshotOfFreshEntry(current, client: client) == job.source.content,
                  try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
            _ = try await verifyNativeSource(current, original: true)
            try await validateAuthority()
            // Recheck local publication after the provider lookups and
            // authority callback, before moving the original cloud object.
            if local != nil { try await verifyDestination() }
            try Task.checkCancellation()
            if !allowRetirement { return nil }
            try await client.move(current, parent: parent, name: job.recoveryName)
            retained = try await client.children(of: parent).first { $0.name == job.recoveryName }
        }
        guard let retained, try await client.accountIdentity() == job.account,
              try await CommanderOnlineTools.contentSnapshot(client, item: retained) == job.source.content else { throw CloudConnection.failure("cloud_undo_changed") }
        _ = try await verifyNativeSource(retained, original: false)
        try await pauseMoveAcceptance(job.id)
        if local == nil { try await verifyDestination() }
        let acceptedSource = try await client.metadata(retained.id)
        guard acceptedSource.name == job.recoveryName, acceptedSource.parentReference?.id == parent,
              try await snapshotOfFreshEntry(acceptedSource, client: client) == job.source.content else { throw CloudConnection.failure("cloud_undo_changed") }
        let acceptedProviderProof = try await verifyNativeSource(acceptedSource, original: false)
        if local != nil { try await verifyDestination() }
        var recoveryObject = try PersistentOnlineUndo.object(client, item: acceptedSource, content: job.source.content)
        if let native = job.nativeSource {
            guard let tag = acceptedSource.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
            recoveryObject.sourceIdentity = .init(id: acceptedSource.id, rootVersion: tag, drive: native.drive,
                childVersionsSHA256: try CloudUndoPayload.FolderRetirement.childDigest(native.versions, root: job.source.id))
        } else {
            recoveryObject.providerSourceIdentity = acceptedProviderProof
        }
        // The queue performs its final authority read after this verified
        // helper returns. Do not duplicate that complete provider traversal.
        let restore = CloudUndoPayload.SourceRestore(endpoint: job.endpoint, account: job.account,
            recovery: recoveryObject,
            name: job.source.name, parent: parent, parentPath: job.source.parentPath)
        if let uploaded = job.uploaded { return try PersistentOnlineUndo.crossMove(uploaded, source: restore) }
        guard let local else { throw CloudConnection.failure("cloud_undo_changed") }
        return try PersistentOnlineUndo.downloadMove(restore, local: local)
    }
    static func finish(_ job: Job, root: URL = directory) throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent(job.id.uuidString + ".json"))
    }
}

/// Local-to-online moves retain the local original under a deterministic sibling
/// name. A same-volume rename is recoverable even if the app dies before History
/// is saved; it never requires deleting the user's original bytes.
@MainActor enum PendingLocalCloudMove {
    struct Job: Codable {
        let id: UUID
        let uploaded: CloudUndoPayload
        let original: String
        let fingerprint: Data
        let parentDevice: UInt64
        let parentInode: UInt64
        let destinationLocation: String
        var access: CommanderLocalMoveAccess? = nil
        var recovery: URL {
            let parent = access.map { URL(fileURLWithPath: $0.physical, isDirectory: true) } ?? URL(fileURLWithPath: original).deletingLastPathComponent()
            return parent.appendingPathComponent(".OpenCommander-Moved-" + id.uuidString)
        }
    }
    private static var active = Set<UUID>()
    nonisolated static var directory: URL {
        CommanderCloudJournalLocation.directory("LocalCloudMoves")
    }
    static func pending(root: URL = directory) throws -> [Job] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).compactMap { entry in
            guard UUID(uuidString: entry.deletingPathExtension().lastPathComponent) != nil, entry.pathExtension == "json" else { return nil }
            let data = try Data(contentsOf: entry)
            guard data.count <= 32 * 1024 * 1024 else { throw CloudConnection.failure("cloud_undo_changed") }
            let job = try JSONDecoder().decode(Job.self, from: data)
            guard entry.lastPathComponent == job.id.uuidString + ".json" else { throw CloudConnection.failure("cloud_undo_changed") }
            try job.uploaded.validate()
            return job
        }
    }
    static func prepare(_ original: URL, uploaded: CloudUndoPayload, destinationLocation: String,
                        access: CommanderLocalMoveAccess? = nil, root: URL = directory) async throws -> Job {
        let access = try access ?? CommanderLocalMoveAccess.capture(original)
        let scope = try access.open(for: original)
        defer { scope.close() }
        try uploaded.validate()
        guard ["remove", "replacement"].contains(uploaded.kind), original.isFileURL, original.path != "/",
              try await RemoteContent.snapshotAsync(original) == uploaded.current.content else { throw CloudConnection.failure("cloud_undo_changed") }
        let attributes = try FileManager.default.attributesOfItem(atPath: original.deletingLastPathComponent().path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              let device = attributes[.systemNumber] as? NSNumber, let inode = attributes[.systemFileNumber] as? NSNumber else { throw CloudConnection.failure("cloud_undo_changed") }
        guard access.device == device.uint64Value, access.inode == inode.uint64Value else { throw CloudConnection.failure("remote_changed") }
        let fingerprint = try await CommanderLocalMoveAccess.fingerprint(original)
        let job = Job(id: UUID(), uploaded: uploaded, original: original.path, fingerprint: fingerprint,
            parentDevice: device.uint64Value, parentInode: inode.uint64Value, destinationLocation: destinationLocation, access: access)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try CommanderPrivateStore(root).write(try JSONEncoder().encode(job), name: job.id.uuidString + ".json", maximum: 32 * 1024 * 1024)
        return job
    }
    static func resume(_ job: Job, client: any CommanderOnlineClient,
                       allowRetention: Bool = true,
                       validateDestination: () async throws -> Void = {}) async throws -> CloudUndoPayload {
        guard active.insert(job.id).inserted else { throw CloudConnection.failure("cloud_undo_changed") }
        defer { active.remove(job.id) }
        try job.uploaded.validate()
        guard ["remove", "replacement"].contains(job.uploaded.kind), job.original.hasPrefix("/"), job.original != "/",
              job.original.utf8.count <= 8192, !job.original.contains("\0"),
              !job.original.split(separator: "/").contains(".."), client.clientID == job.uploaded.endpoint,
              try await client.accountIdentity() == job.uploaded.account else { throw CloudConnection.failure("cloud_undo_account") }
        let original = URL(fileURLWithPath: job.original), parent = original.deletingLastPathComponent()
        let restoredScope = try job.access?.open(for: original)
        defer { restoredScope?.close() }
        let scope = parent.startAccessingSecurityScopedResource()
        defer { if scope { parent.stopAccessingSecurityScopedResource() } }
        let attributes = try FileManager.default.attributesOfItem(atPath: parent.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.systemNumber] as? NSNumber)?.uint64Value == job.parentDevice,
              (attributes[.systemFileNumber] as? NSNumber)?.uint64Value == job.parentInode else { throw CloudConnection.failure("cloud_undo_changed") }
        let current = try await client.restoreReference(job.uploaded.current.id, path: job.uploaded.current.path)
        try await PersistentOnlineUndo.verifyPrevious(job.uploaded, client: client, current: current)
        guard current.name == job.uploaded.current.name else { throw CloudConnection.failure("cloud_undo_changed") }
        if job.uploaded.current.folderRetirement == nil {
            guard try await CommanderOnlineTools.contentSnapshot(client, item: current) == job.uploaded.current.content else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        if !SafeFileOperations.exists(job.recovery) {
            guard allowRetention else { throw CloudConnection.failure("cloud_undo_changed") }
            let fingerprint = try await CommanderLocalMoveAccess.fingerprint(original)
            guard fingerprint == job.fingerprint, try await RemoteContent.snapshotAsync(original) == job.uploaded.current.content,
                  try await client.accountIdentity() == job.uploaded.account else { throw CloudConnection.failure("cloud_undo_changed") }
            // Content equality alone cannot authorize retaining the source:
            // a different provider directory may now occupy the same path.
            try await validateDestination()
            try await PersistentOnlineUndo.verifyUploadedFolder(job.uploaded, client: client)
            try Task.checkCancellation()
            try await CommanderLocalMoveAccess.retain(original, at: job.recovery, fingerprint: job.fingerprint,
                parentDevice: job.parentDevice, parentInode: job.parentInode)
        }
        let retainedFingerprint = try await CommanderLocalMoveAccess.fingerprint(job.recovery, rootName: original.lastPathComponent)
        try await PersistentOnlineUndo.verifyPrevious(job.uploaded, client: client, current: current)
        try await pauseMoveAcceptance(job.id)
        guard retainedFingerprint == job.fingerprint, !SafeFileOperations.exists(original),
              try await client.accountIdentity() == job.uploaded.account else { throw CloudConnection.failure("cloud_undo_changed") }
        if job.uploaded.current.folderRetirement != nil || job.uploaded.current.providerDirectoryIdentity != nil {
            try await PersistentOnlineUndo.verifyUploadedFolder(job.uploaded, client: client)
        } else {
            guard try await CommanderOnlineTools.contentSnapshot(client, item: current) == job.uploaded.current.content else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        // Completion authority belongs to the queue after local proof/fsync.
        return try await PersistentOnlineUndo.localMove(job.uploaded, original: original, recovery: job.recovery, access: job.access)
    }
    static func finish(_ job: Job, root: URL = directory) throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent(job.id.uuidString + ".json"))
    }
}
#endif
