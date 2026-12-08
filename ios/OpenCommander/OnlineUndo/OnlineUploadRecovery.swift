#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import Darwin
import CryptoKit

/// Durable, non-destructive upload recovery. An ambiguous existing destination
/// is verified, never overwritten or made eligible for destructive Undo.
@MainActor enum PendingCloudUpload {
    private static var moving = Set<UUID>()
    struct TreeProgress {
        enum Phase { case preparing, uploading, verifying, publishing }
        let phase: Phase
        let bytes: Int64
        let total: Int64
        let files: Int
        let fileTotal: Int
    }
    private static func treeSizes(_ job: Job, staged: URL) throws -> (files: [String: Int64], total: Int64) {
        var files: [String: Int64] = [:], total: Int64 = 0
        for (path, kind) in job.content where kind != "directory" {
            guard !path.isEmpty, CloudConnection.validRelative(path) else { throw CloudConnection.failure("cloud_undo_changed") }
            let values = try staged.appendingPathComponent(path).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, size >= 0 else { throw CloudConnection.failure("cloud_undo_changed") }
            let addition = total.addingReportingOverflow(Int64(size))
            guard !addition.overflow else { throw CloudConnection.failure("cloud_limit") }
            total = addition.partialValue; files[path] = Int64(size)
        }
        return (files, total)
    }
    struct MoveIntent: Codable {
        let original: String
        let fingerprint: Data
        let destination: String
        var access: CommanderLocalMoveAccess? = nil
    }
    private static var active = Set<UUID>()
    private struct Receipt: Codable {
        let jobID: UUID
        let undo: CloudUndoPayload
        let version: [String: String]
    }
    private struct GraphFileCommit: Codable {
        static let name = "native-upload-confirmed.json"
        static let maximum = 8192
        let jobID: UUID
        let itemID: String
        let size: Int64
        let parent: String?
        let drive: String?
        let revision: String?
        let contentRevision: String?

        static func read(_ job: Job, store: CommanderPrivateStore) throws -> Self? {
            guard let data = try store.read(name, maximum: maximum) else { return nil }
            let commit = try JSONDecoder().decode(Self.self, from: data)
            guard commit.jobID == job.id, OneDriveStorageResolver.validID(commit.itemID), commit.size >= 0 else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            return commit
        }

        static func save(_ item: OneDriveItem, job: Job, store: CommanderPrivateStore) throws {
            guard OneDriveStorageResolver.validID(item.id), item.name == job.name,
                  let size = item.size, size >= 0, item.file != nil, !item.isFolder,
                  item.remoteItem == nil, item.deleted == nil else { throw CloudConnection.failure("cloud_undo_changed") }
            let commit = Self(jobID: job.id, itemID: item.id, size: size, parent: item.parentReference?.id,
                              drive: item.parentReference?.driveId, revision: item.eTag,
                              contentRevision: item.cTag.flatMap { $0.isEmpty ? nil : $0 })
            try store.write(JSONEncoder().encode(commit), name: name, maximum: maximum)
        }
    }

    private static func verifyGraphFileCommit(_ job: Job, commit: GraphFileCommit, listed: OneDriveItem,
                                              parent: String?, graph: OneDriveClient,
                                              store: CommanderPrivateStore,
                                              allowCopyWithoutUndo: Bool = false) async throws -> CloudUndoPayload? {
        guard listed.id == commit.itemID, listed.name == job.name else { throw CloudConnection.failure("cloud_undo_changed") }
        let parentItem = try await graph.metadata(parent)
        let current = try await graph.metadata(commit.itemID)
        guard parentItem.canReceiveDrop, parent.map({ $0 == parentItem.id }) ?? (parentItem.root != nil),
              let drive = parentItem.parentReference?.driveId, OneDriveStorageResolver.validID(drive),
              let revision = current.eTag, !revision.isEmpty,
              commit.parent.map({ $0 == parentItem.id }) != false,
              commit.drive.map({ $0 == drive }) != false else { throw CloudConnection.failure("cloud_undo_changed") }
        // Graph can advance the metadata eTag after closing the upload session.
        // The cTag pins the acknowledged content across that metadata update.
        let canUndo = commit.contentRevision.map { $0 == current.cTag } ?? (commit.revision == revision)
        guard canUndo || (allowCopyWithoutUndo && commit.contentRevision == nil) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        func matches(_ item: OneDriveItem) -> Bool {
            item.id == commit.itemID && item.name == job.name && item.size == commit.size && item.file != nil &&
            !item.isFolder && item.remoteItem == nil && item.deleted == nil && item.eTag == revision &&
            item.parentReference?.id == parentItem.id && item.parentReference?.driveId == drive && item.cTag == current.cTag
        }
        guard matches(current), try await CommanderOnlineTools.contentSnapshot(graph, item: current) == job.content else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let confirmed = try await graph.metadata(commit.itemID)
        guard matches(confirmed), try await graph.accountIdentity() == job.account else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        // A legacy cTag-less receipt can confirm a completed copy by bytes.
        // A later metadata version cannot authorize its removal or a move.
        guard canUndo else { return nil }
        let object = try PersistentOnlineUndo.object(graph, item: confirmed, content: job.content)
        let undo = CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "remove", current: object)
        try undo.validate()
        try store.write(JSONEncoder().encode(Receipt(jobID: job.id, undo: undo, version: [commit.itemID: revision])),
                        name: "receipt.json", maximum: 32 * 1024 * 1024)
        return undo
    }
    /// Read only the completed capability; cancellation recovery must never
    /// call ordinary resume, which could publish another provider object.
    static func completionOwnership(_ job: Job, root: URL) throws -> CloudUndoPayload? {
        let store = try CommanderPrivateStore(folder(job, root: root))
        guard let data = try store.read("receipt.json", maximum: 32 * 1024 * 1024) else { return nil }
        return try verifiedReceipt(job, data: data).undo
    }
    private static func verifiedReceipt(_ job: Job, data: Data) throws -> Receipt {
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        try receipt.undo.validate()
        guard receipt.jobID == job.id, receipt.undo.kind == "remove", receipt.undo.endpoint == job.endpoint,
              receipt.undo.account == job.account, receipt.undo.current.name == job.name,
              receipt.undo.current.content == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
        return receipt
    }
    /// Settle a cancelled single-file upload using its saved ownership evidence.
    /// Never publish a private upload or adopt an unacknowledged public file.
    static func reconcileFileCommit(_ job: Job, client: any CommanderOnlineClient, root: URL,
                                    validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        let provider = CommanderProviderSourceIdentity.supported(client)
        guard client is OneDriveClient || provider != nil, job.content.count == 1,
              job.content[""]?.hasPrefix("sha256:") == true, client.clientID == job.endpoint,
              try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
        var parent = job.parent
        if let id = parent { parent = try await client.restoreReference(id, path: job.parentPath).id }
        try await validateAuthority()
        let listing = try await client.toolChildren(of: parent)
        let matches = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.name) }
        guard matches.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        if let current = matches.first {
            guard let undo = try await reconcilePublishedFile(job, item: current, client: client, root: root) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            try await validateAuthority()
            return undo
        }
        guard try completionOwnership(job, root: root) == nil else { throw CloudConnection.failure("cloud_undo_changed") }
        if job.nativeFlatAttemptTracking == 1, client is OneDriveClient,
           try GraphFileCommit.read(job, store: CommanderPrivateStore(folder(job, root: root))) != nil {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        if let provider, let proof = try providerFileProof(job, store: CommanderPrivateStore(folder(job, root: root))) {
            let temporary = try await provider.restoreReference(nil, path: proof.temporaryPath)
            try CommanderProviderObjectID.verify(proof.providerID, item: temporary, client: provider)
            guard try await CommanderOnlineTools.contentSnapshot(provider, item: temporary) == job.content else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        try await validateAuthority()
        return nil
    }
    static func reconcilePublishedFile(_ job: Job, item: OneDriveItem, client: any CommanderOnlineClient,
                                       root: URL) async throws -> CloudUndoPayload? {
        guard !item.isFolder, item.name == job.name, job.content.count == 1,
              job.content[""]?.hasPrefix("sha256:") == true, client.clientID == job.endpoint,
              try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
        let store = try CommanderPrivateStore(folder(job, root: root))
        if let cloud = CommanderProviderSourceIdentity.supported(client), let proof = try providerFileProof(job, store: store) {
            return try await verifyPublishedProviderFile(job, item: item, proof: proof, cloud: cloud, store: store)
        }
        guard let graph = client as? OneDriveClient else { return nil }
        guard let data = try store.read("receipt.json", maximum: 32 * 1024 * 1024) else {
            guard job.nativeFlatAttemptTracking == 1, let commit = try GraphFileCommit.read(job, store: store) else { return nil }
            return try await verifyGraphFileCommit(job, commit: commit, listed: item, parent: job.parent,
                                                   graph: graph, store: store)
        }
        let receipt = try verifiedReceipt(job, data: data), undo = receipt.undo
        guard undo.current.id == item.id, undo.current.parent == item.parentReference?.id,
              try await client.remoteSnapshot(item) == receipt.version,
              try await CommanderOnlineTools.contentSnapshot(client, item: item) == job.content,
              try await client.remoteSnapshot(item) == receipt.version,
              try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
        return undo
    }
    static func reconcilePublishedProviderDirectory(_ job: Job, client: CloudFileClient, root: URL,
                                                    validate: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard job.providerTreePublication == 1, job.nativeTreePublication == nil,
              job.endpoint == client.clientID, try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
        if let saved = try completionOwnership(job, root: root) {
            try await validate(); try await PersistentOnlineUndo.verifyUploadedFolder(saved, client: client)
            try await validate(); return saved
        }
        let container = folder(job, root: root), store = try CommanderPrivateStore(container)
        var parent = job.parent
        if let id = parent { parent = try await client.restoreReference(id, path: job.parentPath).id }
        guard let undo = try await CommanderProviderTreePublication.reconcileCommitted(job,
            staged: container.appendingPathComponent("data").appendingPathComponent(job.name), parent: parent,
            client: client, store: store, validate: validate) else { return nil }
        let item = try await client.restoreReference(undo.current.id, path: undo.current.path)
        let version = try await client.remoteSnapshot(item)
        guard version == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
        try await PersistentOnlineUndo.verifyUploadedFolder(undo, client: client); try await validate()
        try store.write(JSONEncoder().encode(Receipt(jobID: job.id, undo: undo, version: version)), name: "receipt.json", maximum: 32 * 1024 * 1024)
        return undo
    }
    /// Recover only an already published native root. Every descendant is
    /// bound to the creation journal; no network mutation is permitted here.
    static func reconcilePublishedNativeDirectory(_ job: Job, client: OneDriveClient, root: URL,
                                                  validate: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard job.nativeTreePublication == 1, job.providerTreePublication == nil, job.content[""] == "directory",
              job.content.count <= 100_000, client.clientID == job.endpoint,
              try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
        let container = folder(job, root: root), store = try CommanderPrivateStore(container)
        let staged = container.appendingPathComponent("data").appendingPathComponent(job.name)
        try store.validateDirectory("data"); try store.validateDirectory("data/" + job.name)
        guard try await RemoteContent.snapshotAsync(staged) == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
        let parent = try await client.metadata(job.parent), accountRoot = try await client.metadata(nil)
        guard accountRoot.root != nil, accountRoot.remoteItem == nil, accountRoot.deleted == nil,
              job.account == client.clientID + ":" + accountRoot.id, parent.isFolder,
              parent.remoteItem == nil, parent.deleted == nil, let drive = accountRoot.parentReference?.driveId,
              parent.parentReference?.driveId == drive else { throw CloudConnection.failure("cloud_undo_changed") }
        try await validate()
        if let bytes = try store.read("receipt.json", maximum: 32 * 1024 * 1024) {
            let saved = try JSONDecoder().decode(Receipt.self, from: bytes); try saved.undo.validate()
            guard saved.jobID == job.id, saved.undo.kind == "remove", saved.undo.endpoint == job.endpoint,
                  saved.undo.account == job.account, saved.undo.current.name == job.name,
                  saved.undo.current.parent == parent.id, saved.undo.current.content == job.content,
                  saved.undo.current.folderRetirement != nil else { throw CloudConnection.failure("cloud_undo_changed") }
            let current = try await client.metadata(saved.undo.current.id)
            guard current.name == job.name, try await client.remoteSnapshot(current) == saved.version,
                  try await CommanderOnlineTools.contentSnapshot(client, item: current) == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
            try await PersistentOnlineUndo.verifyUploadedFolder(saved.undo, client: client)
            try await validate(); return saved.undo
        }
        guard let bytes = try store.read("tree.json", maximum: 64 * 1024) else { return nil }
        var header = try JSONDecoder().decode(TreeHeader.self, from: bytes)
        guard header.version == 1, header.job == job.id, header.account == job.account, header.parent == parent.id,
              header.drive == drive, header.root.map(OneDriveStorageResolver.validID) != false else { throw CloudConnection.failure("cloud_undo_changed") }
        guard header.phase != .copying else { return nil }
        guard let id = header.root else { throw CloudConnection.failure("cloud_undo_changed") }
        let item = try await client.metadata(id)
        guard item.id == id, item.isFolder, item.remoteItem == nil, item.deleted == nil, item.root == nil,
              item.parentReference?.id == parent.id, item.parentReference?.driveId == drive,
              item.name == job.name || item.name == ".OpenCommander-Tree-" + job.id.uuidString else { throw CloudConnection.failure("cloud_undo_changed") }
        let paths = job.content.keys.filter { !$0.isEmpty }.sorted {
            let a = $0.split(separator: "/").count, b = $1.split(separator: "/").count
            return a == b ? $0 < $1 : a < b
        }
        var nodes: [String: TreeNode] = [:], ids = Set([id]), comparison = Set<String>()
        for (index, path) in paths.enumerated() {
            guard CloudConnection.validRelative(path), path.split(separator: "/").count < 100,
                  path.split(separator: "/").allSatisfy({ OneDriveClient.validName(String($0)) }),
                  job.content[(path as NSString).deletingLastPathComponent] == "directory",
                  comparison.insert(OneDriveConflictNames.key(path)).inserted,
                  let bytes = try store.read("tree-node-\(index).json", maximum: 1024 * 1024) else { throw CloudConnection.failure("cloud_undo_changed") }
            let node = try JSONDecoder().decode(TreeNode.self, from: bytes)
            guard node.version == 1, node.job == job.id, node.path == path, node.phase == .complete,
                  let nodeID = node.id, OneDriveStorageResolver.validID(nodeID), ids.insert(nodeID).inserted else { throw CloudConnection.failure("cloud_undo_changed") }
            nodes[path] = node
        }
        let children = Dictionary(grouping: paths, by: { ($0 as NSString).deletingLastPathComponent })
        func visit(_ path: String, _ directory: OneDriveItem) async throws {
            let listing = try await client.children(of: directory.id), expected = children[path] ?? []
            guard listing.count == expected.count, Set(listing.map(\.id)).count == listing.count else { throw CloudConnection.failure("cloud_undo_changed") }
            for childPath in expected {
                guard let node = nodes[childPath], let child = listing.first(where: { $0.id == node.id }),
                      child.name == (childPath as NSString).lastPathComponent,
                      child.isFolder == (job.content[childPath] == "directory"), child.remoteItem == nil,
                      child.deleted == nil, child.root == nil, child.parentReference?.id == directory.id,
                      child.parentReference?.driveId == drive, let tag = child.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
                if child.isFolder { try await visit(childPath, child) }
                else { guard node.proof == [child.id: tag], try await client.remoteSnapshot(child) == node.proof else { throw CloudConnection.failure("cloud_undo_changed") } }
            }
        }
        try await visit("", item)
        let versions = try await client.remoteSnapshot(item)
        guard Set(versions.keys) == ids, versions[id] == item.eTag,
              try await CommanderOnlineTools.contentSnapshot(client, item: item) == job.content,
              try await client.remoteSnapshot(item) == versions, try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
        try await validate()
        if item.name != job.name { return nil } // Exact private root, no visible commitment.
        guard let tag = item.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
        var object = try PersistentOnlineUndo.object(client, item: item, content: job.content)
        object.folderRetirement = .init(nonce: job.id, rootVersion: tag, drive: drive,
            childVersionsSHA256: try CloudUndoPayload.FolderRetirement.childDigest(versions, root: id))
        let undo = CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "remove", current: object); try undo.validate()
        header.phase = .published; try store.write(JSONEncoder().encode(header), name: "tree.json", maximum: 64 * 1024)
        try store.write(JSONEncoder().encode(Receipt(jobID: job.id, undo: undo, version: versions)), name: "receipt.json", maximum: 32 * 1024 * 1024)
        return undo
    }
    private struct ProviderFilePublication: Codable {
        var version = 1
        let jobID: UUID
        let endpoint, account, name: String
        let parentPath: String?
        let temporaryPath, targetPath, providerID: String
        let content: [String: String]
        let parentStorage: CloudStorageRoot
    }
    private static func providerFileProof(_ job: Job, store: CommanderPrivateStore) throws -> ProviderFilePublication? {
        guard let data = try store.read("provider-file-publication-v1.json", maximum: 1024 * 1024) else { return nil }
        let proof = try JSONDecoder().decode(ProviderFilePublication.self, from: data)
        let temporaryName = (proof.temporaryPath as NSString).lastPathComponent
        let prefix = job.providerTreeOwner.map(CloudTreeUploadNames.temporaryPrefix) ?? ".opencommander-"
        guard proof.version == 1, proof.jobID == job.id, proof.endpoint == job.endpoint, proof.account == job.account,
              proof.name == job.name, proof.parentPath == job.parentPath, proof.content == job.content,
              proof.targetPath == ((job.parentPath ?? "/") as NSString).appendingPathComponent(job.name),
              (proof.temporaryPath as NSString).deletingLastPathComponent == (proof.targetPath as NSString).deletingLastPathComponent,
              CloudConnection.validRelative(String(proof.temporaryPath.drop(while: { $0 == "/" }))),
              CloudTreeUploadNames.matches(temporaryName, prefix: prefix),
              !proof.providerID.isEmpty, proof.providerID.utf8.count <= 8192 else { throw CloudConnection.failure("cloud_undo_changed") }
        try proof.parentStorage.validate()
        return proof
    }
    static func hasFilePublicationProof(_ job: Job, store: CommanderPrivateStore) throws -> Bool {
        if try providerFileProof(job, store: store) != nil { return true }
        guard let receipt = try store.read("receipt.json", maximum: 32 * 1024 * 1024) else { return false }
        _ = try verifiedReceipt(job, data: receipt)
        return true
    }
    // Display only: the recorded identity acknowledges upload of the private
    // object. Its current identity and contents still need provider verification.
    static func acknowledgedFileSize(_ job: Job, root: URL) throws -> Int64? {
        guard job.content.count == 1, job.content[""]?.hasPrefix("sha256:") == true else { return nil }
        let container = folder(job, root: root)
        let store = try CommanderPrivateStore(container)
        let graphCommit = job.nativeFlatAttemptTracking == 1 ? try GraphFileCommit.read(job, store: store) : nil
        guard try graphCommit != nil || providerFileProof(job, store: store) != nil else { return nil }
        guard !job.name.isEmpty, job.name != ".", job.name != "..",
              !job.name.contains("/"), !job.name.contains("\0") else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        try store.validateDirectory("data")
        let staged = container.appendingPathComponent("data").appendingPathComponent(job.name)
        let attributes = try FileManager.default.attributesOfItem(atPath: staged.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.int64Value >= 0,
              graphCommit.map({ $0.size == size.int64Value }) != false else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        return size.int64Value
    }
    private static func recordProviderFile(_ job: Job, staged: URL, item: OneDriveItem, targetPath: String, source: URL,
                                           cloud: CloudFileClient, store: CommanderPrivateStore,
                                           validateAuthority: () async throws -> Void) async throws {
        guard source.standardizedFileURL == staged.standardizedFileURL, !item.isFolder,
              let temporaryPath = try cloud.persistentPath(item.id), let providerID = try CommanderProviderObjectID.capture(item, client: cloud),
              targetPath == ((job.parentPath ?? "/") as NSString).appendingPathComponent(job.name),
              try await RemoteContent.snapshotAsync(staged) == job.content,
              try await cloud.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
        try await validateAuthority(); try Task.checkCancellation()
        let parentPath = (targetPath as NSString).deletingLastPathComponent
        let parentStorage = try await cloud.storageEntry(String(parentPath.drop(while: { $0 == "/" })))
        guard parentStorage.directoryProviderID != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        guard try providerFileProof(job, store: store) == nil else { throw CloudConnection.failure("cloud_undo_changed") }
        let proof = ProviderFilePublication(jobID: job.id, endpoint: job.endpoint, account: job.account, name: job.name,
            parentPath: job.parentPath, temporaryPath: temporaryPath, targetPath: targetPath, providerID: providerID,
            content: job.content, parentStorage: parentStorage)
        try store.write(JSONEncoder().encode(proof), name: "provider-file-publication-v1.json", maximum: 1024 * 1024)
        _ = try providerFileProof(job, store: store)
    }
    private static func finishProviderFile(_ job: Job, item: OneDriveItem, proof: ProviderFilePublication,
                                           cloud: CloudFileClient, store: CommanderPrivateStore) async throws -> CloudUndoPayload {
        // Publication has already committed. A late Cancel may stop further
        // transfers, but must not discard this result before its read-only
        // identity/content checks and durable local receipt finish. This task
        // never publishes another object or retires a source.
        try await Task { @MainActor in
            try await verifyPublishedProviderFile(job, item: item, proof: proof, cloud: cloud, store: store)
        }.value
    }
    private static func verifyPublishedProviderFile(_ job: Job, item: OneDriveItem, proof: ProviderFilePublication,
                                                    cloud: CloudFileClient, store: CommanderPrivateStore) async throws -> CloudUndoPayload {
        let parentPath = (proof.targetPath as NSString).deletingLastPathComponent
        guard try await cloud.accountIdentity() == job.account,
              try await cloud.storageEntry(String(parentPath.drop(while: { $0 == "/" }))) == proof.parentStorage else { throw CloudConnection.failure("cloud_undo_changed") }
        let current = try await cloud.metadata(item.id)
        guard !current.isFolder, current.name == job.name,
              try cloud.persistentPath(current.id) == proof.targetPath else { throw CloudConnection.failure("cloud_undo_changed") }
        let verified = try await verifyProviderFileReadback(current, providerID: proof.providerID, content: job.content,
                                                            account: job.account, client: cloud)
        let object = try PersistentOnlineUndo.object(cloud, item: verified, content: job.content)
        let undo = CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "remove", current: object)
        try undo.validate()
        try store.write(JSONEncoder().encode(Receipt(jobID: job.id, undo: undo, version: job.content)), name: "receipt.json", maximum: 32 * 1024 * 1024)
        return undo
    }
    private static func verifyProviderFileReadback(_ current: OneDriveItem, providerID: String?, content: [String: String],
                                                   account: String, client: CloudFileClient) async throws -> OneDriveItem {
        try CommanderProviderObjectID.verify(providerID, item: current, client: client)
        // Both receipt paths supply a fresh provider entry. Use it as the
        // pre-download version and retain the checks after download and hashing.
        let (verified, snapshot) = try await client.verifiedListedFileSnapshot(current)
        guard snapshot == content else { throw CloudConnection.failure("cloud_undo_changed") }
        let accepted = try await client.metadata(verified.id)
        try CommanderProviderObjectID.verify(providerID, item: accepted, client: client)
        guard !accepted.isFolder, accepted.name == verified.name, accepted.size == verified.size,
              accepted.eTag == verified.eTag, try await client.accountIdentity() == account else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        return accepted
    }
    struct Job: Codable {
        let id: UUID
        let endpoint: String
        let account: String
        let parent: String?
        let parentPath: String?
        let name: String
        let source: String
        let content: [String: String]
        var nativeTreePublication: Int? = nil
        var providerTreePublication: Int? = nil
        var nativeFlatAttemptTracking: Int? = nil
        var providerFlatPublication: Int? = nil
        var providerTreeOwner: UUID? = nil
        var actionKey: String?
        var moveIntent: MoveIntent?
        var archiveExtraction: ArchiveExtraction?

        func archiveRecord(undo: CloudUndoPayload?) -> CloudOperationRecord? {
            guard let archiveExtraction else { return nil }
            var record = CloudOperationRecord(action: "extract_archive", source: source,
                destination: archiveExtraction.destination, createdAt: archiveExtraction.createdAt, actionKey: "extract_archive")
            record.identifier = id.uuidString
            record.undo = undo
            record.archiveGroup = archiveExtraction.group
            return record
        }
    }
    struct ArchiveExtraction: Codable {
        let group: UUID
        let destination: String
        var createdAt = Date()
    }
    nonisolated static var directory: URL {
        CommanderCloudJournalLocation.directory("CloudUploads")
    }
    static func folder(_ job: Job, root: URL) -> URL { root.appendingPathComponent(job.id.uuidString, isDirectory: true) }
    static func pending(root: URL = directory) throws -> [Job] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).compactMap { url in
            guard UUID(uuidString: url.lastPathComponent) != nil else { return nil }
            let manifest = url.appendingPathComponent("job.json")
            guard FileManager.default.fileExists(atPath: manifest.path) else { return nil }
            let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf: manifest))
            guard job.id.uuidString == url.lastPathComponent, !job.name.isEmpty,
                  job.name != ".", job.name != "..", !job.name.contains("/"),
                  job.archiveExtraction == nil || (job.actionKey == "extract_archive" && job.moveIntent == nil),
                  job.actionKey.map({ ["copy", "zip", "extract_archive", "duplicate", "new_file"].contains($0) }) != false else { throw CloudConnection.failure("cloud_undo_changed") }
            return job
        }
    }
    static func prepare(_ staged: URL, source: String, client: any CommanderOnlineClient,
                        parent: String?, account: String, actionKey: String? = nil,
                        moveOriginal: URL? = nil, moveDestination: String? = nil,
                        moveAccess: CommanderLocalMoveAccess? = nil, moveFingerprint: Data? = nil,
                        nativeTreePublication: Bool = false, providerTreePublication: Bool = false,
                        providerTreeOwner: UUID? = nil, archiveExtraction: ArchiveExtraction? = nil,
                        root: URL = directory) async throws -> Job {
        guard moveOriginal != nil || (moveAccess == nil && moveFingerprint == nil) else { throw CloudConnection.failure("remote_changed") }
        guard archiveExtraction == nil || (actionKey == "extract_archive" && moveOriginal == nil) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let access = try moveOriginal.map { try moveAccess ?? CommanderLocalMoveAccess.capture($0) }
        var sourceScope: CommanderLocalMoveAccess.Lease?
        defer { sourceScope?.close() }
        var sourceFingerprint: Data?
        if let original = moveOriginal, let access {
            sourceScope = try access.open(for: original)
            if let expected = moveFingerprint {
                guard expected.count == 32 else { throw CloudConnection.failure("remote_changed") }
                sourceFingerprint = expected
            } else { sourceFingerprint = try await CommanderLocalMoveAccess.fingerprint(original) }
        }
        guard actionKey.map({ ["copy", "zip", "extract_archive", "duplicate", "new_file"].contains($0) }) != false else { throw CloudConnection.failure("cloud_undo_changed") }
        var job = Job(id: UUID(), endpoint: client.clientID, account: account, parent: parent,
                      parentPath: try await client.durablePath(parent), name: staged.lastPathComponent,
                      source: source, content: try await RemoteContent.snapshotAsync(staged), actionKey: actionKey)
        job.archiveExtraction = archiveExtraction
        if nativeTreePublication {
            guard client is OneDriveClient, job.content[""] == "directory" else { throw CloudConnection.failure("cloud_invalid") }
            job.nativeTreePublication = 1
        }
        if providerTreePublication {
            guard CommanderProviderSourceIdentity.supported(client) != nil, job.content[""] == "directory", !nativeTreePublication else { throw CloudConnection.failure("cloud_invalid") }
            job.providerTreePublication = 1
        }
        if job.content.count == 1, job.content[""]?.hasPrefix("sha256:") == true {
            if client is OneDriveClient { job.nativeFlatAttemptTracking = 1 }
            else if CommanderProviderSourceIdentity.supported(client) != nil { job.providerFlatPublication = 1 }
        }
        if let owner = providerTreeOwner {
            guard job.providerFlatPublication == 1, CloudTreeUploadNames.matches(job.name, prefix: CloudTreeUploadNames.leafPrefix(owner)) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            job.providerTreeOwner = owner
        }
        if let original = moveOriginal {
            guard original.isFileURL, original.path != "/", let destination = moveDestination,
                  try await RemoteContent.snapshotAsync(original) == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
            guard let fingerprint = sourceFingerprint,
                  try await CommanderLocalMoveAccess.fingerprint(original) == fingerprint else { throw CloudConnection.failure("remote_changed") }
            job.moveIntent = MoveIntent(original: original.path, fingerprint: fingerprint,
                destination: destination, access: access)
        }
        let container = folder(job, root: root)
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: container) } }
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: container.appendingPathComponent("data"), withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        let destination = container.appendingPathComponent("data").appendingPathComponent(job.name)
        try await FileOperationCancellation.copyAsync(staged, destination)
        guard try await RemoteContent.snapshotAsync(destination) == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
        try CommanderPrivateStore(container).write(try JSONEncoder().encode(job), name: "job.json", maximum: 32 * 1024 * 1024)
        published = true
#if DEBUG && targetEnvironment(macCatalyst)
        // Deterministic restart acceptance in the isolated UI app only. Never
        // enabled by production arguments, accounts or downloaded content.
        if CommanderRuntimeHooks.isMacUITestHost,
           let root = AppDelegate.macUITestRoot {
            let pause = root.appendingPathComponent("PauseCloudUploadAfterCheckpoint")
            if FileManager.default.fileExists(atPath: pause.path) {
                try Data(job.id.uuidString.utf8).write(to: root.appendingPathComponent("CloudCheckpointReady.txt"), options: .atomic)
                while FileManager.default.fileExists(atPath: pause.path) {
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }
#endif
        return job
    }
    static func resume(_ job: Job, client: any CommanderOnlineClient, root: URL = directory,
                       validateAuthority: @escaping () async throws -> Void = {},
                       allowCopyWithoutUndo: Bool = false,
                       treeProgress: @escaping (TreeProgress) -> Void = { _ in }) async throws -> CloudUndoPayload? {
        guard active.insert(job.id).inserted else { throw CloudConnection.failure("cloud_undo_changed") }
        defer { active.remove(job.id) }
        guard client.clientID == job.endpoint, try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_account") }
        let staged = folder(job, root: root).appendingPathComponent("data").appendingPathComponent(job.name)
        let graph = client as? OneDriveClient
        let previousRecoveryAccount = graph?.uploadRecoveryAccount
        graph?.uploadRecoveryAccount = job.account
        defer { graph?.uploadRecoveryAccount = previousRecoveryAccount }
        guard try await RemoteContent.snapshotAsync(staged) == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
        var parent = job.parent
        if let id = parent { parent = try await client.restoreReference(id, path: job.parentPath).id }
        let receiptURL = folder(job, root: root).appendingPathComponent("receipt.json")
        let provider = CommanderProviderSourceIdentity.supported(client)
        let providerStore: CommanderPrivateStore?
        if provider != nil, job.content.count == 1, job.content[""]?.hasPrefix("sha256:") == true {
            providerStore = try CommanderPrivateStore(folder(job, root: root))
        } else { providerStore = nil }
        if let format = job.providerFlatPublication {
            guard format == 1, providerStore != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        if let owner = job.providerTreeOwner {
            guard job.providerFlatPublication == 1, CloudTreeUploadNames.matches(job.name, prefix: CloudTreeUploadNames.leafPrefix(owner)) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        let treeStore: CommanderPrivateStore?
        if let format = job.nativeTreePublication {
            guard format == 1, client is OneDriveClient, job.content[""] == "directory" else { throw CloudConnection.failure("cloud_undo_changed") }
            treeStore = try CommanderPrivateStore(folder(job, root: root))
        } else if let format = job.providerTreePublication {
            guard format == 1, provider != nil, job.content[""] == "directory" else { throw CloudConnection.failure("cloud_undo_changed") }
            treeStore = try CommanderPrivateStore(folder(job, root: root))
        } else { treeStore = nil }
        let savedReceipt: Data?
        if let treeStore { savedReceipt = try treeStore.read("receipt.json", maximum: 32 * 1024 * 1024) }
        else { savedReceipt = try FileManager.default.fileExists(atPath: receiptURL.path) ? Data(contentsOf: receiptURL) : nil }
        if let treeStore, job.nativeTreePublication == 1 || job.providerTreePublication == 1 { treeProgress(try treeProgressSnapshot(job, staged: staged, store: treeStore)) }
        if let data = savedReceipt {
            guard data.count <= 32 * 1024 * 1024 else { throw CloudConnection.failure("cloud_undo_changed") }
            let receipt = try JSONDecoder().decode(Receipt.self, from: data)
            try receipt.undo.validate()
            guard receipt.jobID == job.id, receipt.undo.kind == "remove",
                  receipt.undo.endpoint == job.endpoint, receipt.undo.account == job.account,
                  receipt.undo.current.name == job.name, receipt.undo.current.content == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
            // Path-backed providers allocate session-local reference IDs. Restore
            // the persisted reference before comparing the current parent list.
            let restored = try await client.restoreReference(receipt.undo.current.id, path: receipt.undo.current.path)
            guard let current = try await client.children(of: parent).first(where: { $0.id == restored.id }),
                  current.name == job.name else { throw CloudConnection.failure("cloud_undo_changed") }
            if job.providerFlatPublication == 1, let provider {
                guard receipt.version == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
                _ = try await verifyProviderFileReadback(current, providerID: receipt.undo.current.providerID,
                                                        content: job.content, account: job.account, client: provider)
            } else {
                guard try await client.remoteSnapshot(current) == receipt.version,
                      try await CommanderOnlineTools.contentSnapshot(client, item: current) == job.content,
                      try await client.remoteSnapshot(current) == receipt.version,
                      try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
                try CommanderProviderObjectID.verify(receipt.undo.current.providerID, item: current, client: client)
            }
            try await PersistentOnlineUndo.verifyUploadedFolder(receipt.undo, client: client)
            return receipt.undo
        }
        if let treeStore, let native = client as? OneDriveClient {
            let published = try await publishNativeTree(job, staged: staged, parent: parent, client: native,
                store: treeStore, validateAuthority: validateAuthority, progress: treeProgress)
            // The publisher proved every owned ID/version and exact bytes.
            // Do not rediscover ownership by name or capture a new baseline
            // that could adopt an intervening same-byte foreign child.
            guard let tag = published.version[published.item.id],
                  tag == published.item.eTag, let drive = published.item.parentReference?.driveId else { throw CloudConnection.failure("cloud_undo_changed") }
            var object = try PersistentOnlineUndo.object(native, item: published.item, content: job.content)
            object.folderRetirement = .init(nonce: UUID(), rootVersion: tag, drive: drive,
                childVersionsSHA256: try CloudUndoPayload.FolderRetirement.childDigest(published.version, root: published.item.id))
            let undo = CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "remove", current: object)
            try undo.validate()
            try treeStore.write(JSONEncoder().encode(Receipt(jobID: job.id, undo: undo, version: published.version)),
                name: "receipt.json", maximum: 32 * 1024 * 1024)
            return undo
        }
        if let format = job.providerTreePublication {
            guard format == 1, job.nativeTreePublication == nil, let provider, let store = treeStore else { throw CloudConnection.failure("cloud_undo_changed") }
            let undo = try await CommanderProviderTreePublication.run(job, staged: staged, parent: parent, client: provider,
                store: store, root: folder(job, root: root), validate: validateAuthority, progress: treeProgress)
            try store.write(JSONEncoder().encode(Receipt(jobID: job.id, undo: undo, version: job.content)), name: "receipt.json", maximum: 32 * 1024 * 1024)
            return undo
        }
        if let provider, let providerStore, let proof = try providerFileProof(job, store: providerStore) {
            let parentPath = (proof.targetPath as NSString).deletingLastPathComponent
            guard try await provider.storageEntry(String(parentPath.drop(while: { $0 == "/" }))) == proof.parentStorage else { throw CloudConnection.failure("cloud_undo_changed") }
            if let published = try await client.children(of: parent).first(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.name) }) {
                return try await finishProviderFile(job, item: published, proof: proof, cloud: provider, store: providerStore)
            }
            let temporary = try await client.restoreReference(nil, path: proof.temporaryPath)
            try CommanderProviderObjectID.verify(proof.providerID, item: temporary, client: client)
            guard try await CommanderOnlineTools.contentSnapshot(client, item: temporary) == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
            try await validateAuthority(); try Task.checkCancellation()
            try await provider.publishOwnedUpload(temporary, parent: parent, name: job.name)
            let published = try await client.metadata(temporary.id)
            return try await finishProviderFile(job, item: published, proof: proof, cloud: provider, store: providerStore)
        }
        let attemptStore: CommanderPrivateStore?
        let attemptName = "native-upload-attempt"
        let attempt = Data(job.id.uuidString.utf8)
        let hadUploadAttempt: Bool
        if let format = job.nativeFlatAttemptTracking {
            guard format == 1, graph != nil, job.content.count == 1, job.content[""]?.hasPrefix("sha256:") == true else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            let store = try CommanderPrivateStore(folder(job, root: root))
            let saved = try store.read(attemptName, maximum: attempt.count)
            guard saved == nil || saved == attempt else { throw CloudConnection.failure("cloud_undo_changed") }
            attemptStore = store
            hadUploadAttempt = saved != nil
        } else {
            attemptStore = nil
            hadUploadAttempt = false
        }
        let saveGraphCommit: ((OneDriveItem) throws -> Void)? = attemptStore.map { store in
            { item in try GraphFileCommit.save(item, job: job, store: store) }
        }
        func recordUpload(committed: OneDriveItem? = nil) async throws -> CloudUndoPayload? {
            if let graph, let attemptStore {
                guard let commit = try GraphFileCommit.read(job, store: attemptStore) else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                let matches = try await graph.toolChildren(of: parent).filter {
                    OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.name)
                }
                guard matches.count == 1, let listed = matches.first else { throw CloudConnection.failure("cloud_undo_changed") }
                return try await verifyGraphFileCommit(job, commit: commit, listed: listed, parent: parent,
                                                       graph: graph, store: attemptStore, allowCopyWithoutUndo: allowCopyWithoutUndo)
            }
            if let committed {
                guard OneDriveStorageResolver.validID(committed.id), committed.name == job.name,
                      committed.file != nil, committed.remoteItem == nil, committed.deleted == nil else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
            }
            let undo = try await PersistentOnlineUndo.uploaded(client, parent: parent, name: job.name,
                content: job.content, account: job.account, expectedIdentity: committed?.id)
            let current = try await client.metadata(undo.current.id)
            if let committed {
                guard current.id == committed.id, current.name == committed.name,
                      current.parentReference?.id == undo.current.parent,
                      committed.eTag.map({ $0 == current.eTag }) != false,
                      (committed.parentReference?.id).map({ $0 == current.parentReference?.id }) != false,
                      (committed.parentReference?.driveId).map({ $0 == current.parentReference?.driveId }) != false else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
            }
            let version = try await client.remoteSnapshot(current)
            guard try await CommanderOnlineTools.contentSnapshot(client, item: current) == job.content,
                  try await client.remoteSnapshot(current) == version,
                  try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
            let receiptStore = try attemptStore ?? CommanderPrivateStore(folder(job, root: root))
            try receiptStore.write(
                JSONEncoder().encode(Receipt(jobID: job.id, undo: undo, version: version)), name: "receipt.json", maximum: 32 * 1024 * 1024)
            return undo
        }
        if let attemptStore, try GraphFileCommit.read(job, store: attemptStore) != nil {
            return try await recordUpload()
        }
        if let existing = try await client.children(of: parent).first(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.name) }) {
            // Direct providers save publication proof before exposing the final name.
            // Preserve ambiguous readback for older journals and native Graph attempts.
            guard job.actionKey != "new_file", job.providerFlatPublication == nil,
                  attemptStore == nil || hadUploadAttempt else { throw OneDriveFailure.nameConflict }
            let actual = try await CommanderOnlineTools.contentSnapshot(client, item: existing)
            if !existing.isFolder, existing.name == job.name, actual != job.content {
                if let graph {
                    if let committed = try await graph.resumePendingGraphUpload(staged, parent: parent, acknowledged: saveGraphCommit) {
                        // Only the final response for the retained Graph session
                        // identifies the owned object. A name and matching
                        // contents alone cannot make it eligible for Undo.
                        return try await recordUpload(committed: committed)
                    }
                } else if try await client.resumePendingUpload(staged, parent: parent) {
                    guard try await client.accountIdentity() == job.account,
                          let completed = try await client.children(of: parent).first(where: { $0.name == job.name }),
                          try await CommanderOnlineTools.contentSnapshot(client, item: completed) == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
                    return nil
                }
            }
            guard existing.name == job.name else { throw OneDriveFailure.nameConflict }
            // A session-created incomplete file can also live inside a partially
            // published folder. Reject extra paths and type changes first; a
            // mismatching file still requires its own saved session below.
            let compatibleTree = existing.isFolder && job.content[""] == "directory" && actual.allSatisfy { path, value in
                guard let expected = job.content[path] else { return false }
                return (value == "directory") == (expected == "directory")
            }
            guard actual.allSatisfy({ job.content[$0.key] == $0.value }) || compatibleTree else { throw OneDriveFailure.nameConflict }
            if actual != job.content {
                guard existing.isFolder, job.content[""] == "directory" else { throw OneDriveFailure.nameConflict }
                // Only resume an existing file through its account/path/source-
                // bound session. Ordinary existing files are never overwritten.
                func fill(_ local: URL, remote: OneDriveItem, depth: Int) async throws {
                    guard depth < 100, try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_account") }
                    let children = try await client.children(of: remote.id)
                    for child in try FileManager.default.contentsOfDirectory(at: local, includingPropertiesForKeys: nil) {
                        try Task.checkCancellation()
                        if let present = children.first(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(child.lastPathComponent) }) {
                            guard present.name == child.lastPathComponent else { throw OneDriveFailure.nameConflict }
                            if present.isFolder { try await fill(child, remote: present, depth: depth + 1) }
                            else {
                                let expected = try await RemoteContent.snapshotAsync(child)
                                if try await CommanderOnlineTools.contentSnapshot(client, item: present) != expected {
                                    guard try await client.resumePendingUpload(child, parent: remote.id),
                                          try await CommanderOnlineTools.contentSnapshot(client, item: present) == expected else { throw OneDriveFailure.nameConflict }
                                }
                            }
                        } else { try await client.uploadTree(child, parent: remote.id) }
                    }
                }
                try await fill(staged, remote: existing, depth: 0)
            }
            guard try await client.accountIdentity() == job.account,
                  try await CommanderOnlineTools.contentSnapshot(client, item: existing) == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
            return nil // Could predate this job; never claim ownership for Undo.
        }
        try Task.checkCancellation()
        let previousPublication = provider?.uploadPublication
        defer { provider?.uploadPublication = previousPublication }
        if let provider, let providerStore {
            guard previousPublication == nil else { throw CloudConnection.failure("transfer_paths_busy") }
            provider.uploadPublication = { stage, item, targetPath, source in
                switch stage {
                case .uploaded:
                    try await recordProviderFile(job, staged: staged, item: item, targetPath: targetPath, source: source,
                        cloud: provider, store: providerStore, validateAuthority: validateAuthority)
                case .verified:
                    guard let proof = try providerFileProof(job, store: providerStore), proof.targetPath == targetPath,
                          try provider.persistentPath(item.id) == proof.temporaryPath,
                          try await RemoteContent.snapshotAsync(source) == job.content,
                          try await provider.accountIdentity() == job.account else {
                        throw CloudConnection.failure("cloud_undo_changed")
                    }
                    try CommanderProviderObjectID.verify(proof.providerID, item: item, client: provider)
                    let parentPath = (targetPath as NSString).deletingLastPathComponent
                    guard try await provider.storageEntry(String(parentPath.drop(while: { $0 == "/" }))) == proof.parentStorage else {
                        throw CloudConnection.failure("cloud_undo_changed")
                    }
                    try await validateAuthority()
                    try Task.checkCancellation()
                }
            }
        }
        if !hadUploadAttempt {
            try attemptStore?.write(attempt, name: attemptName, maximum: attempt.count)
        }
        do {
            if let owner = job.providerTreeOwner, let provider {
                try await provider.uploadTreeLeaf(staged, parent: parent, tree: owner)
            } else if let graph, let saveGraphCommit {
                try await graph.uploadGraphFile(staged, parent: parent, acknowledged: saveGraphCommit)
            } else {
                try await client.uploadTree(staged, parent: parent)
            }
        } catch OneDriveFailure.nameConflict {
            // Graph rejected the write. Retry must not adopt the competing item
            // even when its bytes are identical to the source.
            try attemptStore?.removeMatching(attemptName, data: attempt, maximum: attempt.count)
            throw OneDriveFailure.nameConflict
        }
        if let provider, let providerStore {
            guard let proof = try providerFileProof(job, store: providerStore),
                  let current = try await client.children(of: parent).first(where: { $0.name == job.name }) else { throw CloudConnection.failure("cloud_undo_changed") }
            return try await finishProviderFile(job, item: current, proof: proof, cloud: provider, store: providerStore)
        }
        // Native flat uploads persist the acknowledged object before readback.
        // A lost final response still cannot establish ownership.
        return try await recordUpload()
    }
    /// Display-only checkpoint counters. Provider identity/content checks still
    /// determine completion; these values never authorize publication or Undo.
    static func treeProgressSnapshot(_ job: Job, root: URL) throws -> TreeProgress? {
        if let format = job.providerTreePublication {
            guard format == 1, job.nativeTreePublication == nil else { throw CloudConnection.failure("cloud_undo_changed") }
            return try CommanderProviderTreePublication.progress(job, staged: folder(job, root: root).appendingPathComponent("data").appendingPathComponent(job.name), store: CommanderPrivateStore(folder(job, root: root)))
        }
        guard job.nativeTreePublication != nil else { return nil }
        guard job.nativeTreePublication == 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        let store = try CommanderPrivateStore(folder(job, root: root))
        let staged = folder(job, root: root).appendingPathComponent("data").appendingPathComponent(job.name)
        return try treeProgressSnapshot(job, staged: staged, store: store)
    }
    private static func treeProgressSnapshot(_ job: Job, staged: URL, store: CommanderPrivateStore) throws -> TreeProgress {
        try store.validateDirectory("data"); try store.validateDirectory("data/" + staged.lastPathComponent)
        let sizes = try treeSizes(job, staged: staged)
        if let data = try store.read("receipt.json", maximum: 32 * 1024 * 1024) {
            let receipt = try JSONDecoder().decode(Receipt.self, from: data)
            guard receipt.jobID == job.id, receipt.undo.current.content == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
            return .init(phase: .verifying, bytes: sizes.total, total: sizes.total, files: sizes.files.count, fileTotal: sizes.files.count)
        }
        let paths = job.content.keys.filter { !$0.isEmpty }.sorted {
            let a = $0.split(separator: "/").count, b = $1.split(separator: "/").count
            return a == b ? $0 < $1 : a < b
        }
        var done: Int64 = 0, files = 0
        for (index, path) in paths.enumerated() {
            guard let data = try store.read("tree-node-\(index).json", maximum: 1024 * 1024) else { continue }
            let node = try JSONDecoder().decode(TreeNode.self, from: data)
            guard node.version == 1, node.job == job.id, node.path == path,
                  node.id.map(OneDriveStorageResolver.validID) != false,
                  node.id != nil || node.phase == .preparing else { throw CloudConnection.failure("cloud_undo_changed") }
            if node.phase == .complete, let size = sizes.files[path] { done += size; files += 1 }
            else { done += try treeHint(node, fileSizes: sizes.files) }
        }
        return .init(phase: .preparing, bytes: done, total: sizes.total, files: files, fileTotal: sizes.files.count)
    }
    private enum TreePhase: String, Codable { case copying, publishing, published }
    private struct TreeHeader: Codable {
        var version = 1
        let job: UUID
        let account: String
        let parent: String
        let drive: String
        var root: String?
        var phase: TreePhase = .copying
    }
    private enum NodePhase: String, Codable { case preparing, uploaded, publishing, complete }
    private struct TreeNode: Codable {
        var version = 1
        let job: UUID
        let path: String
        let nonce: UUID
        var id: String?
        var phase: NodePhase = .preparing
        var proof: [String: String]?
        var contentTag: String?
        var partialBytesHint: Int64?
        var privateName: String { ".OpenCommander-Entry-" + nonce.uuidString }
    }
    private static func treeHint(_ node: TreeNode, fileSizes: [String: Int64]) throws -> Int64 {
        guard let hint = node.partialBytesHint else { return 0 }
        guard node.phase != .complete, let size = fileSizes[node.path], hint >= 0, hint <= size else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        return hint
    }
    private struct TreePublication { let item: OneDriveItem; let version: [String: String] }
    /// Only explicit new native-tree intents use this format; legacy folder
    /// journals keep their old interpretation. No path-only root adoption.
    private static func publishNativeTree(_ job: Job, staged: URL, parent: String?, client: OneDriveClient,
        store: CommanderPrivateStore, validateAuthority: @escaping () async throws -> Void,
        progress: @escaping (TreeProgress) -> Void) async throws -> TreePublication {
        func fail() -> NSError { CloudConnection.failure("cloud_undo_changed") }
#if DEBUG && targetEnvironment(macCatalyst)
        func tracePublication(_ stage: String) {
            guard CommanderRuntimeHooks.isMacUITestHost,
                  AppDelegate.macUITestRoot != nil,
                  ProcessInfo.processInfo.arguments.contains("--mac-parity-native-tree-trace") else { return }
            NSLog("OpenCommander QA native tree publication: %@", stage)
        }
#endif
        guard job.content[""] == "directory", job.content.count <= 100_000 else { throw fail() }
        // Prove both local anchors before any provider mutation, including root creation.
        let payloads = staged.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("tree-payloads", isDirectory: true)
        let payloadStore = try CommanderPrivateStore(payloads)
        try store.validateDirectory("data")
        try store.validateDirectory("data/" + staged.lastPathComponent)
        defer { withExtendedLifetime(payloadStore) {} }
        var comparisonKeys = Set<String>()
        for (path, value) in job.content {
            guard path.isEmpty || (CloudConnection.validRelative(path) && path.split(separator: "/").count < 100 &&
                path.split(separator: "/").allSatisfy({ OneDriveClient.validName(String($0)) }) &&
                job.content[(path as NSString).deletingLastPathComponent] == "directory"),
                comparisonKeys.insert(OneDriveConflictNames.key(path)).inserted,
                value == "directory" || (value.hasPrefix("sha256:") && Data(base64Encoded: String(value.dropFirst(7)))?.count == 32) else { throw fail() }
        }
        let accountRoot = try await client.metadata(nil)
        let parentItem = try await client.metadata(parent)
        guard job.account == client.clientID + ":" + accountRoot.id, accountRoot.root != nil, accountRoot.isFolder,
              accountRoot.remoteItem == nil, accountRoot.deleted == nil, accountRoot.parentReference?.id == nil,
              let drive = accountRoot.parentReference?.driveId, parentItem.id == (parent ?? accountRoot.id), parentItem.isFolder,
              parentItem.remoteItem == nil, parentItem.deleted == nil,
              parentItem.parentReference?.driveId == drive else { throw fail() }
        var header: TreeHeader
        if let data = try store.read("tree.json", maximum: 64 * 1024) {
            header = try JSONDecoder().decode(TreeHeader.self, from: data)
            guard header.version == 1, header.job == job.id, header.account == job.account,
                  header.parent == parentItem.id, header.drive == drive,
                  header.root.map(OneDriveStorageResolver.validID) != false else { throw fail() }
        } else {
            header = TreeHeader(job: job.id, account: job.account, parent: parentItem.id, drive: drive)
            try store.write(JSONEncoder().encode(header), name: "tree.json", maximum: 64 * 1024)
        }
        let privateRoot = ".OpenCommander-Tree-" + job.id.uuidString
        let paths = job.content.keys.filter { !$0.isEmpty }.sorted {
            let a = $0.split(separator: "/").count, b = $1.split(separator: "/").count
            return a == b ? $0 < $1 : a < b
        }
        let indices = Dictionary(uniqueKeysWithValues: paths.enumerated().map { ($1, $0) })
        let childPaths = Dictionary(grouping: paths, by: { ($0 as NSString).deletingLastPathComponent })
        var nodes: [String: TreeNode] = [:]
        for path in paths {
            if let bytes = try store.read("tree-node-\(indices[path]!).json", maximum: 1024 * 1024) {
                let node = try JSONDecoder().decode(TreeNode.self, from: bytes)
                guard node.version == 1, node.job == job.id, node.path == path,
                      node.id.map(OneDriveStorageResolver.validID) != false,
                      node.id != nil || node.phase == .preparing else { throw fail() }
                nodes[path] = node
            }
        }
        let sizes = try treeSizes(job, staged: staged)
        var finished = Set(nodes.values.filter { $0.phase == .complete && sizes.files[$0.path] != nil }.map(\.path))
        var done = finished.reduce(Int64(0)) { $0 + sizes.files[$1]! }
        var hints: [String: Int64] = [:], hinted: Int64 = 0
        for node in nodes.values {
            let value = try treeHint(node, fileSizes: sizes.files)
            if value > 0 { hints[node.path] = value; hinted += value }
        }
        var currentSize: Int64 = 0, activePath: String?, progressFailure: Error?
        func report(_ phase: TreeProgress.Phase) {
            progress(.init(phase: phase, bytes: min(sizes.total, done + hinted), total: sizes.total,
                files: finished.count, fileTotal: sizes.files.count))
        }
        func save(_ value: TreeNode) throws {
            var node = value
            if node.phase == .complete { node.partialBytesHint = nil }
            else if (sizes.files[node.path] ?? 0) > 10 * 1024 * 1024 { node.partialBytesHint = hints[node.path] }
            try store.write(JSONEncoder().encode(node), name: "tree-node-\(indices[node.path]!).json", maximum: 1024 * 1024)
            nodes[node.path] = node
        }
        let previousProgress = client.transferProgress
        client.transferProgress = { phase, bytes, _ in
            if phase.lowercased().contains("upload"), let path = activePath {
                let value = min(currentSize, max(0, bytes)), old = hints[path] ?? 0
                hinted += value - old
                if value > 0 { hints[path] = value } else { hints.removeValue(forKey: path) }
                if currentSize > 10 * 1024 * 1024, let node = nodes[path] {
                    let persisted = node.partialBytesHint ?? 0
                    if value < persisted || value == currentSize || value - persisted >= 327_680 {
                        do { try save(node) } catch { if progressFailure == nil { progressFailure = error } }
                    }
                }
                report(.uploading)
            } else { report(.verifying) }
        }
        defer { client.transferProgress = previousProgress }
        report(.preparing)
        func mutationBoundary(_ path: String? = nil) async throws {
            if let progressFailure { throw progressFailure }
            try Task.checkCancellation(); try await validateAuthority()
            guard try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_account") }
            if header.root != nil {
                if let path { try await checkParent(path) }
                else { _ = try await rootItem() }
            }
        }
        let previousFragmentCheck = client.uploadFragmentCheck
        client.uploadFragmentCheck = {
            try await previousFragmentCheck?()
            if let progressFailure { throw progressFailure }
            guard let path = activePath, let node = nodes[path] else { throw fail() }
            try store.validateDirectory("data/" + staged.lastPathComponent)
            try payloadStore.validateRoot()
            _ = try payloadStore.linkFile("data/" + staged.lastPathComponent + "/" + path, from: store, name: node.privateName)
            try await mutationBoundary(path)
        }
        defer { client.uploadFragmentCheck = previousFragmentCheck }
        if header.root == nil {
            guard header.phase == .copying,
                  try await client.child(named: privateRoot, parent: header.parent, drive: drive) == nil else { throw fail() }
            try await mutationBoundary()
            let created = try await client.createOwnedFolder(privateRoot, parent: parent)
            header.root = created.id
            try store.write(JSONEncoder().encode(header), name: "tree.json", maximum: 64 * 1024)
        }
        func parentID(_ path: String) throws -> String {
            let relative = (path as NSString).deletingLastPathComponent
            guard let id = relative.isEmpty ? header.root : nodes[relative]?.id else { throw fail() }
            return id
        }
        func checked(_ item: OneDriveItem, id: String, parent: String, directory: Bool, names: [String]) throws {
            guard item.id == id, item.isFolder == directory, item.remoteItem == nil, item.deleted == nil,
                  item.root == nil, item.parentReference?.id == parent, item.parentReference?.driveId == drive,
                  names.contains(item.name) else { throw fail() }
        }
        func rootItem() async throws -> OneDriveItem {
            guard let id = header.root else { throw fail() }
            let item = try await client.metadata(id)
            let names = header.phase == .copying ? [privateRoot] : header.phase == .published ? [job.name] : [privateRoot, job.name]
            try checked(item, id: id, parent: header.parent, directory: true, names: names)
            return item
        }
        func nodeItem(_ node: TreeNode) async throws -> OneDriveItem {
            guard let id = node.id else { throw fail() }
            let name = (node.path as NSString).lastPathComponent
            let names = node.phase == .complete ? [name] : node.phase == .publishing ? [node.privateName, name] : [node.privateName]
            let item = try await client.metadata(id)
            try checked(item, id: id, parent: parentID(node.path), directory: job.content[node.path] == "directory", names: names)
            return item
        }
        func fileTag(_ node: TreeNode, _ item: OneDriveItem, recheckingLegacyContent: Bool = false) throws -> String {
            guard let proof = node.proof, proof.count == 1, let saved = proof[item.id], !saved.isEmpty,
                  let tag = item.eTag, !tag.isEmpty else { throw fail() }
            if let contentTag = node.contentTag {
                guard item.cTag == contentTag else { throw fail() }
            } else {
                guard saved == tag || recheckingLegacyContent else { throw fail() }
            }
            return tag
        }
        func checkParent(_ path: String) async throws {
            var ancestor = (path as NSString).deletingLastPathComponent
            while !ancestor.isEmpty {
                guard let node = nodes[ancestor], job.content[ancestor] == "directory" else { throw fail() }
                _ = try await nodeItem(node)
                ancestor = (ancestor as NSString).deletingLastPathComponent
            }
            _ = try await rootItem()
        }
        func verifyChildren(_ relative: String, id: String) async throws {
            let values = try await client.children(of: id)
            var names = Set<String>(), ids = Set<String>()
            var byID: [String: TreeNode] = [:], byNonce: [String: TreeNode] = [:]
            for path in childPaths[relative] ?? [] {
                guard let node = nodes[path] else { continue }
                if let id = node.id {
                    guard byID.updateValue(node, forKey: id) == nil else { throw fail() }
                } else { guard byNonce.updateValue(node, forKey: node.privateName) == nil else { throw fail() } }
            }
            for item in values {
                guard names.insert(OneDriveConflictNames.key(item.name)).inserted, ids.insert(item.id).inserted,
                      let expected = byID[item.id] ?? byNonce[item.name] else { throw fail() }
                let allowed = expected.phase == .complete ? [(expected.path as NSString).lastPathComponent] :
                    expected.phase == .publishing ? [expected.privateName, (expected.path as NSString).lastPathComponent] : [expected.privateName]
                // The children projection explicitly includes the actual
                // parent/drive and safety facets; later version/content proof
                // still revalidates every saved object before completion.
                try checked(item, id: item.id, parent: id, directory: job.content[expected.path] == "directory", names: allowed)
            }
        }
        _ = try await rootItem()
        if header.phase == .copying {
            // Prove saved siblings once before resuming any mutation, including
            // all complete file versions. New UUID children use fail-on-conflict
            // creation; the complete tree is proved again before publication.
            // Rewalking every accumulated sibling before every new file was
            // quadratic. Parent lineage is still checked at each write below.
            try await verifyChildren("", id: header.root!)
            for path in paths {
                guard let node = nodes[path], node.id != nil else { continue }
                let current = try await nodeItem(node)
                if job.content[path] == "directory" { try await verifyChildren(path, id: current.id) }
                else if node.phase == .complete {
                    _ = try fileTag(node, current)
                    guard try await CommanderOnlineTools.contentSnapshot(client, item: current) == ["": job.content[path]!] else { throw fail() }
                    _ = try fileTag(node, try await nodeItem(node))
                }
            }
            func cachedPayload(_ path: String, _ node: TreeNode) async throws -> URL {
                let upload = try payloadStore.linkFile("data/" + staged.lastPathComponent + "/" + path, from: store, name: node.privateName)
                guard try await RemoteContent.snapshotAsync(upload) == ["": job.content[path]!] else { throw fail() }
                return upload
            }
            func discardVerifiedSession(_ path: String, _ node: TreeNode, parent: String) async throws {
                guard (sizes.files[path] ?? 0) > 10 * 1024 * 1024 else { return }
                let upload = try await cachedPayload(path, node)
                let checkpoint = client.uploadRecoveryCheckpoint(upload, parent: parent, account: job.account)
                guard FileManager.default.fileExists(atPath: checkpoint.deletingLastPathComponent().path) else { return }
                let sessions = try CommanderPrivateStore(checkpoint.deletingLastPathComponent())
                guard let data = try sessions.read(checkpoint.lastPathComponent, maximum: 64 * 1024) else { return }
                try await client.verifyUploadRecovery(data, file: upload)
                try sessions.removeMatching(checkpoint.lastPathComponent, data: data, maximum: 64 * 1024)
            }
            for path in paths {
                try Task.checkCancellation()
                var node: TreeNode
                if let saved = nodes[path] { node = saved }
                else { node = TreeNode(job: job.id, path: path, nonce: UUID()); try save(node) }
                let remoteParent = try parentID(path)
                try await checkParent(path)
                let directory = job.content[path] == "directory"
                activePath = path; currentSize = finished.contains(path) ? 0 : sizes.files[path] ?? 0
                if node.id == nil {
                    if let current = try await client.child(named: node.privateName, parent: remoteParent, drive: drive) {
                        try checked(try await client.metadata(current.id), id: current.id, parent: remoteParent, directory: directory, names: [node.privateName])
                        if directory {
                            guard try await client.children(of: current.id).isEmpty else { throw fail() }
                        } else if try await CommanderOnlineTools.contentSnapshot(client, item: current) != ["": job.content[path]!] {
                            let upload = try await cachedPayload(path, node)
                            try await mutationBoundary(path)
                            guard try await client.resumePendingUpload(upload, parent: remoteParent) else { throw fail() }
                            guard let completed = try await client.child(named: node.privateName, parent: remoteParent, drive: drive) else { throw fail() }
                            try checked(try await client.metadata(completed.id), id: completed.id, parent: remoteParent, directory: false, names: [node.privateName])
                            guard try await CommanderOnlineTools.contentSnapshot(client, item: completed) == ["": job.content[path]!] else { throw fail() }
                            node.id = completed.id
                        }
                        // Only a saved nonce below this job's proved private root
                        // can reconcile a lost child response. Never adopt a final target.
                        if node.id == nil { node.id = current.id }
                    } else {
                        try await mutationBoundary(path)
                        if directory { node.id = try await client.createOwnedFolder(node.privateName, parent: remoteParent).id }
                        else {
                            let upload = try await cachedPayload(path, node)
                            try await client.upload(upload, parent: remoteParent)
                            if let progressFailure { throw progressFailure }
                            guard let created = try await client.child(named: node.privateName, parent: remoteParent, drive: drive) else { throw fail() }
                            node.id = created.id
                        }
                    }
                    node.phase = .uploaded; try save(node)
                }
                var current = try await nodeItem(node)
                if !directory {
                    let expected = ["": job.content[path]!]
                    let originalContentTag = current.cTag
                    let originalSize = current.size
                    let downloaded = try await client.downloadListedVersion(current)
                    defer { try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent()) }
                    guard try await RemoteContent.snapshotAsync(downloaded) == expected else { throw fail() }
                    try await discardVerifiedSession(path, node, parent: remoteParent)
                    if node.phase == .complete {
                        _ = try fileTag(node, try await nodeItem(node))
                    } else {
                        if node.phase != .publishing { node.phase = .publishing; try save(node) }
                        if current.name == node.privateName { try await mutationBoundary(path); try await client.rename(current, to: (path as NSString).lastPathComponent) }
                        current = try await nodeItem(node)
                        guard current.name == (path as NSString).lastPathComponent else { throw fail() }
                        // Graph's file cTag identifies the bytes across a metadata-only rename.
                        // Only reuse the pinned download for the same checked object and size.
                        let verified: OneDriveItem
                        if let originalContentTag, !originalContentTag.isEmpty,
                           let originalSize, current.size == originalSize, current.cTag == originalContentTag {
                            verified = current
                        } else {
                            guard try await CommanderOnlineTools.contentSnapshot(client, item: current) == expected else { throw fail() }
                            verified = try await nodeItem(node)
                            guard (current.cTag ?? current.eTag) == (current.cTag == nil ? verified.eTag : verified.cTag) else { throw fail() }
                        }
                        guard let tag = verified.eTag, !tag.isEmpty else { throw fail() }
                        node.phase = .complete
                        node.proof = [verified.id: tag]
                        node.contentTag = verified.cTag
                        try save(node)
                    }
                    if finished.insert(path).inserted { done += sizes.files[path]! }
                    hinted -= hints.removeValue(forKey: path) ?? 0
                    currentSize = 0; report(.verifying)
                }
            }
            for path in paths.reversed() where job.content[path] == "directory" {
                guard var node = nodes[path], let id = node.id else { throw fail() }
                try await verifyChildren(path, id: id)
                let current = try await nodeItem(node)
                if node.phase != .complete {
                    node.phase = .publishing; try save(node)
                    if current.name == node.privateName { try await mutationBoundary(path); try await client.rename(current, to: (path as NSString).lastPathComponent) }
                    let renamed = try await nodeItem(node)
                    guard renamed.name == (path as NSString).lastPathComponent else { throw fail() }
                    node.phase = .complete; try save(node)
                }
            }
            // Fresh and resumed jobs run the same whole-tree proof below,
            // before the private root can be published.
            header.phase = .publishing
            try store.write(JSONEncoder().encode(header), name: "tree.json", maximum: 64 * 1024)
        }
        // Publication recovery must recheck saved object IDs and versions too,
        // rather than accepting a same-name/same-byte replacement after restart.
#if DEBUG && targetEnvironment(macCatalyst)
        tracePublication("verify-saved-nodes")
#endif
        guard let rootID = header.root else { throw fail() }
        var ownedIDs = Set([rootID])
        var checkedFiles: [String: (tag: String, contentTag: String?)] = [:]
        for path in paths {
            guard let node = nodes[path], let id = node.id, node.phase == .complete,
                  ownedIDs.insert(id).inserted else { throw fail() }
            let current = try await nodeItem(node)
            if job.content[path] == "directory" { try await verifyChildren(path, id: current.id) }
            else {
                do {
                    // Older records have only an item revision. In the
                    // publishing phase the owned ID/parent/name are proved
                    // above, and the full staged hash manifest is read back
                    // below before any rename or receipt.
                    let tag = try fileTag(node, current, recheckingLegacyContent: header.phase == .publishing)
                    checkedFiles[current.id] = (tag, current.cTag)
                } catch {
#if DEBUG && targetEnvironment(macCatalyst)
                    tracePublication("saved-file-version-mismatch")
#endif
                    throw error
                }
            }
        }
#if DEBUG && targetEnvironment(macCatalyst)
        tracePublication("verify-root-and-content")
#endif
        try await verifyChildren("", id: rootID)
        var published = try await rootItem()
        guard try await RemoteContent.snapshotAsync(staged) == job.content,
              try await CommanderOnlineTools.contentSnapshot(client, item: published) == job.content else { throw fail() }
        let checkedVersions = try await client.remoteSnapshot(published)
        guard Set(checkedVersions.keys) == ownedIDs,
              checkedFiles.allSatisfy({ checkedVersions[$0.key] == $0.value.tag }) else { throw fail() }
        if published.name == privateRoot {
#if DEBUG && targetEnvironment(macCatalyst)
            tracePublication("rename-root")
#endif
            currentSize = 0; report(.publishing)
            try await mutationBoundary(); try await client.rename(published, to: job.name)
            published = try await rootItem()
        }
        guard published.name == job.name, try await client.accountIdentity() == job.account else { throw fail() }
        let version = try await client.remoteSnapshot(published)
#if DEBUG && targetEnvironment(macCatalyst)
        tracePublication("verify-published-versions")
#endif
        for path in paths {
            if job.content[path] != "directory" {
                guard let node = nodes[path], let id = node.id,
                      let tag = version[id], let checked = checkedFiles[id] else { throw fail() }
                if tag != checked.tag {
                    let current = try await nodeItem(node)
                    guard let contentTag = checked.contentTag, current.cTag == contentTag, current.eTag == tag else { throw fail() }
                }
            }
        }
        guard Set(version.keys) == ownedIDs, version[published.id] == published.eTag,
              try await CommanderOnlineTools.contentSnapshot(client, item: published) == job.content,
              try await client.remoteSnapshot(published) == version,
              try await client.accountIdentity() == job.account else { throw fail() }
        header.phase = .published
#if DEBUG && targetEnvironment(macCatalyst)
        tracePublication("published")
#endif
        try store.write(JSONEncoder().encode(header), name: "tree.json", maximum: 64 * 1024)
        finished = Set(sizes.files.keys); done = sizes.total; hints.removeAll(); hinted = 0; currentSize = 0; report(.verifying)
        return TreePublication(item: published, version: version)
    }
    /// The move intent exists before the first network write. Its retention
    /// journal stays inside the upload job until history publication finishes.
    /// Ambiguous remote success never authorizes removal of the original.
    static func resumeMove(_ job: Job, client: any CommanderOnlineClient, root: URL = directory,
                           validateDestination: @escaping () async throws -> Void = {},
                           treeProgress: @escaping (TreeProgress) -> Void = { _ in }) async throws -> CloudUndoPayload {
        guard moving.insert(job.id).inserted else { throw CloudConnection.failure("cloud_undo_changed") }
        defer { moving.remove(job.id) }
        guard let intent = job.moveIntent, intent.original.hasPrefix("/"), intent.original != "/",
              !intent.original.split(separator: "/").contains("..") else { throw CloudConnection.failure("cloud_undo_changed") }
        let retainedRoot = folder(job, root: root).appendingPathComponent("move", isDirectory: true)
        let existing = try PendingLocalCloudMove.pending(root: retainedRoot)
        guard existing.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        if let retained = existing.first {
            guard retained.original == intent.original, retained.fingerprint == intent.fingerprint,
                  intent.access == nil || retained.access == intent.access,
                  retained.uploaded.endpoint == job.endpoint, retained.uploaded.account == job.account,
                  retained.uploaded.current.content == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
            if job.providerTreePublication == 1 {
                guard try completionOwnership(job, root: root) == retained.uploaded else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            return try await PendingLocalCloudMove.resume(retained, client: client, validateDestination: validateDestination)
        }
        let original = URL(fileURLWithPath: intent.original)
        guard let access = intent.access else { throw CloudConnection.failure("cloud_move_source_reselect") }
        let sourceScope = try access.open(for: original)
        defer { sourceScope.close() }
        guard try await CommanderLocalMoveAccess.fingerprint(original) == intent.fingerprint else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let uploaded = try await resume(job, client: client, root: root, validateAuthority: validateDestination, treeProgress: treeProgress) else {
            // A matching destination without our receipt might belong to
            // someone else. Keep both and retain the checkpoint for inspection.
            throw CloudConnection.failure("cloud_undo_changed")
        }
        guard try await CommanderLocalMoveAccess.fingerprint(original) == intent.fingerprint else { throw CloudConnection.failure("cloud_undo_changed") }
        let retained = try await PendingLocalCloudMove.prepare(original, uploaded: uploaded,
            destinationLocation: intent.destination, access: access, root: retainedRoot)
        return try await PendingLocalCloudMove.resume(retained, client: client, validateDestination: validateDestination)
    }
    static func finish(_ job: Job, root: URL = directory) throws {
        try FileManager.default.removeItem(at: folder(job, root: root))
    }
}
#endif
