#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import Darwin
import CryptoKit

/// Native acceptance journals must never share the installed app's recovery
/// directory, even when the unsigned development clone is not sandboxed.
enum CommanderCloudJournalLocation {
    nonisolated static func directory(_ name: String) -> URL {
        if let profile = CommanderProfile.alternate {
            return profile.directory.appendingPathComponent("CloudJournals/" + name, isDirectory: true)
        }
#if DEBUG && targetEnvironment(macCatalyst)
        if CommanderRuntimeHooks.isMacUITestHost {
            guard let root = CommanderRuntimeHooks.resolveMacUITestRoot(requirePanes: true) else {
                preconditionFailure("Native cloud acceptance requires a valid fixture root")
            }
            return root.appendingPathComponent("CloudJournals/" + name, isDirectory: true)
        }
#endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenCommander/" + name, isDirectory: true)
    }
}

/// Independent batch entries never replay a failed mutation. Report its exact
/// item, then attempt the next entry; cancellation stops the entire batch.
@MainActor enum OnlineBatch {
    static func run<Item>(_ items: [Item], operation: (Item) async throws -> Void,
                          failed: (Item, Error) -> Void) async throws -> Int {
        var failures = 0
        for item in items {
            try Task.checkCancellation()
            do { try await operation(item) }
            catch {
                let ns = error as NSError
                if error is CancellationError || Task.isCancelled ||
                    (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled) ||
                    (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError) {
                    throw CancellationError()
                }
                failures += 1
                failed(item, error)
            }
        }
        return failures
    }
}

@MainActor func pauseMoveAcceptance(_ id: UUID) async throws {
#if DEBUG && targetEnvironment(macCatalyst)
    guard CommanderRuntimeHooks.isMacUITestHost,
          let root = AppDelegate.macUITestRoot else { return }
    let flag = root.appendingPathComponent("PauseCloudMoveAfterRetention")
    if FileManager.default.fileExists(atPath: flag.path) {
        let ready = root.appendingPathComponent("CloudMoveRetentionReady.txt")
        try Data(id.uuidString.utf8).write(to: ready, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ready.path)
        while FileManager.default.fileExists(atPath: flag.path) { try await Task.sleep(nanoseconds: 250_000_000) }
    }
#endif
}

/// Restartable non-destructive downloads. A completed private payload is reused
/// only after both its bytes and the remote version have been checked again.
/// Incomplete network downloads restart; no unverified byte offset is adopted.
extension CommanderOnlineClient {
    /// Journals need immutable canonical paths for native-ID providers too.
    /// Their executors keep using stable IDs; paths bind queue authority only.
    @MainActor func durablePath(_ id: String?) async throws -> String? {
        if let path = try persistentPath(id) { return path }
        if let native = self as? OneDriveClient { return try await native.canonicalPath(id) }
        return nil
    }
}

/// Read-only coherence proof. Provider IDs/revisions may describe an exported
/// representation; this capability must never authorize source retirement.
@MainActor enum CommanderReadOnlySnapshot {
    private struct Entry: Encodable {
        let name: String
        let folder: Bool
        let size: Int64?
        let revision: String
        let providerID: String?
    }
    static func entryVersion(_ item: OneDriveItem, revision: String, providerID: String?) throws -> String {
        try entryVersion(item, revision: revision, providerID: providerID, size: item.size)
    }
    private static func entryVersion(_ item: OneDriveItem, revision: String, providerID: String?, size: Int64?) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let entry = Entry(name: item.name, folder: item.isFolder, size: size, revision: revision, providerID: providerID)
        return "copy-metadata-v1:" + Data(SHA256.hash(data: try encoder.encode(entry))).base64EncodedString()
    }
    static func matchesUncalculatedNativeDirectorySize(_ expected: String, item: OneDriveItem, revision: String) throws -> Bool {
        guard item.isFolder, item.size.map({ $0 >= 0 }) != false else { return false }
        // Graph can report zero or omit the aggregate size of a new folder
        // even when its children already have versions. Match only a proof
        // that recorded such a value for the same ID, name, type and eTag.
        return try entryVersion(item, revision: revision, providerID: item.id, size: 0) == expected ||
            entryVersion(item, revision: revision, providerID: item.id, size: nil) == expected
    }
    static func capture(_ item: OneDriveItem, client: any CommanderOnlineClient,
                        matchingNativeVersions: [String: String]? = nil,
                        matchingNativeCopy: [String: String]? = nil,
                        verifyEntry: ((OneDriveItem, String) throws -> Void)? = nil) async throws -> [String: String] {
        let native = client is OneDriveClient
        guard native || (matchingNativeVersions == nil && matchingNativeCopy == nil) else { throw CloudConnection.failure("cloud_undo_changed") }
        var result: [String: String] = [:]
        var nativeVersions = matchingNativeVersions
        func visit(_ item: OneDriveItem, path: String, depth: Int) async throws {
            try Task.checkCancellation()
            guard depth < 100, result.count < 100_000, path.utf8.count <= 8192, result[path] == nil else { throw CloudConnection.failure("cloud_undo_changed") }
            // Fresh strict directory listings already carry child revisions.
            // Re-listing the same parent for every child makes wide cloud
            // folders quadratic. Recheck the whole map around the download.
            let current = depth == 0 || item.eTag == nil ? try await client.metadata(item.id) : item
            guard !native || current.id == item.id,
                  current.name == item.name, current.isFolder == item.isFolder, client.validFileName(current.name),
                  let tag = current.eTag, !tag.isEmpty, tag.utf8.count <= 8192,
                  current.providerID.map({ $0.utf8.count <= 8192 }) != false else { throw CloudConnection.failure("cloud_undo_changed") }
            if nativeVersions != nil {
                guard nativeVersions?.removeValue(forKey: current.id) == tag else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            try verifyEntry?(current, path)
            let identity = native ? current.id : current.providerID
            let version = try entryVersion(current, revision: tag, providerID: identity)
            if let expected = matchingNativeCopy?[path], version != expected,
               try matchesUncalculatedNativeDirectorySize(expected, item: current, revision: tag) {
                result[path] = expected
            } else {
                result[path] = version
            }
            if current.isFolder {
                let children = try await client.toolChildren(of: current.id)
                var names = Set<String>()
                for child in children {
                    guard names.insert(OneDriveConflictNames.key(child.name)).inserted else { throw CloudConnection.failure("cloud_undo_changed") }
                    try await visit(child, path: path.isEmpty ? child.name : path + "/" + child.name, depth: depth + 1)
                }
            }
            if depth == 0 { guard try await client.metadata(current.id).eTag == tag else { throw CloudConnection.failure("cloud_undo_changed") } }
        }
        try await visit(item, path: "", depth: 0)
        guard nativeVersions?.isEmpty != false else { throw CloudConnection.failure("cloud_undo_changed") }
        return result
    }
}

/// Original-object identity for path-backed cloud clients. Exported bytes do
/// not confer this authority: every entry needs its actual provider ID and a
/// known original size. Root tags may change on our rename; descendant IDs and
/// revisions, storage namespace and actual parent must survive it unchanged.
@MainActor enum CommanderProviderSourceIdentity {
    private struct Entry: Encodable {
        let id: String
        let revision: String
        let folder: Bool
        let size: Int64?
    }
    static func supported(_ client: any CommanderOnlineClient) -> CloudFileClient? {
        guard let cloud = client as? CloudFileClient, ["drive", "onedrive", "dropbox"].contains(cloud.profile.kind) else { return nil }
        return cloud
    }
    static func capture(_ item: OneDriveItem, client: CloudFileClient, stable: Bool = false,
                        upload: (ids: [String: String], content: [String: String])? = nil) async throws -> CloudUndoPayload.ProviderSourceProof {
        let current = try await client.metadata(item.id)
        guard current.name == item.name, current.eTag == item.eTag, current.providerID == item.providerID,
              let rootID = current.providerID, !rootID.isEmpty, rootID.utf8.count <= 8192,
              let rootTag = current.eTag, !rootTag.isEmpty, rootTag.utf8.count <= 8192,
              let path = try await client.durablePath(current.id) else { throw CloudConnection.failure("cloud_undo_changed") }
        let relative = String(path.drop(while: { $0 == "/" }))
        let storage = try await client.storageEntry(relative)
        guard storage.entryExists == true, let parentID = storage.entryParentProviderID, let entryID = storage.entryProviderID,
              storage.entryIsDirectory == current.isFolder else { throw CloudConnection.failure("cloud_undo_changed") }
        var children: [String: String] = [:], ids = Set<String>()
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        func visit(_ entry: OneDriveItem, path: String, depth: Int) async throws {
            try Task.checkCancellation()
            guard depth < 100, ids.count < 100_000, path.utf8.count <= 8192,
                  let id = entry.providerID, !id.isEmpty, id.utf8.count <= 8192, ids.insert(id).inserted,
                  upload.map({ $0.ids[path] == id }) != false,
                  let tag = entry.eTag, !tag.isEmpty, tag.utf8.count <= 8192,
                  entry.isFolder || entry.size.map({ $0 >= 0 }) == true,
                  entry.remoteItem == nil, entry.deleted == nil, entry.root == nil else { throw CloudConnection.failure("cloud_undo_changed") }
            if !path.isEmpty {
                children[path] = Data(SHA256.hash(data: try encoder.encode(Entry(id: id, revision: tag, folder: entry.isFolder, size: entry.size)))).base64EncodedString()
            }
            if entry.isFolder {
                var names = Set<String>()
                for child in try await client.toolChildren(of: entry.id) {
                    guard client.validFileName(child.name), names.insert(OneDriveConflictNames.key(child.name)).inserted else { throw CloudConnection.failure("cloud_undo_changed") }
                    try await visit(child, path: path.isEmpty ? child.name : path + "/" + child.name, depth: depth + 1)
                }
            }
        }
        try await visit(current, path: "", depth: 0)
        if let upload {
            guard ids.count == upload.ids.count,
                  try await CommanderOnlineTools.contentSnapshot(client, item: current) == upload.content else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        if (stable || upload != nil) && current.isFolder {
            // Two independent descendant views share one fresh namespace
            // bracket. Re-resolving the entire provider ancestry four times
            // adds network round trips without extending the child-ID proof.
            let first = children, midpoint = try await client.metadata(current.id)
            guard midpoint.providerID == rootID, midpoint.eTag == rootTag, midpoint.name == current.name else { throw CloudConnection.failure("cloud_undo_changed") }
            children = [:]; ids = []
            try await visit(midpoint, path: "", depth: 0)
            guard children == first else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        let after = try await client.metadata(current.id)
        guard after.providerID == rootID, after.eTag == rootTag,
              try await client.storageEntry(relative) == storage else { throw CloudConnection.failure("cloud_undo_changed") }
        return .init(provider: client.profile.kind, id: rootID, rootVersion: rootTag, namespace: storage.namespace,
            parentID: parentID, entryID: entryID, childVersionsSHA256: Data(SHA256.hash(data: try encoder.encode(children))))
    }
    static func verify(_ expected: CloudUndoPayload.ProviderSourceProof, item: OneDriveItem, client: CloudFileClient,
                       originalVersion: Bool) async throws -> CloudUndoPayload.ProviderSourceProof {
        let actual = try await capture(item, client: client, stable: true)
        guard expected.version == 1, actual.provider == expected.provider, actual.id == expected.id,
              actual.namespace == expected.namespace, actual.parentID == expected.parentID, actual.entryID == expected.entryID,
              actual.childVersionsSHA256 == expected.childVersionsSHA256,
              !originalVersion || actual.rootVersion == expected.rootVersion else { throw CloudConnection.failure("cloud_undo_changed") }
        return actual
    }
}

/// This proves only a particular provider root object, never ownership of all
/// descendants. Native folder publication keeps its separate created-ID proof.
@MainActor enum CommanderProviderObjectID {
    static func capture(_ item: OneDriveItem, client: any CommanderOnlineClient) throws -> String? {
        guard CommanderProviderSourceIdentity.supported(client) != nil else { return nil }
        guard let id = item.providerID, !id.isEmpty, id.utf8.count <= 8192, !id.contains("\0") else { throw CloudConnection.failure("cloud_undo_unavailable") }
        return id
    }
    static func verify(_ expected: String?, item: OneDriveItem, client: any CommanderOnlineClient) throws {
        guard CommanderProviderSourceIdentity.supported(client) != nil else {
            guard expected == nil else { throw CloudConnection.failure("cloud_undo_changed") }; return
        }
        guard let expected, !expected.isEmpty else { throw CloudConnection.failure("cloud_undo_unavailable") }
        guard try capture(item, client: client) == expected else { throw CloudConnection.failure("cloud_undo_changed") }
    }
}

/// Known path-provider directory publication. Every descendant has a saved
/// created ID; matching names/bytes alone never grant recursive Undo authority.
@MainActor enum CommanderProviderTreePublication {
    private struct State: Codable {
        var version = 1
        let job: UUID
        let endpoint, account, name: String
        let content: [String: String]
        let parent: CloudStorageRoot
        var ids: [String: String] = [:]
        var files: [String: PendingCloudUpload.Job] = [:]
        // Preserve inline and folder-based checkpoints. New jobs stage leaves
        // under unique sibling names without creating a helper directory.
        var leafLayout: Int? = nil
        var fileStagingID: String? = nil
        var proof: CloudUndoPayload.ProviderSourceProof?
        // Persist attempted names before mkdir. An object found without an
        // acknowledged ID stays outside the tree and is never adopted.
        var directoryAttempts: [String: UUID]? = nil
        var retainedLegacyRoot: Bool? = nil
        var migratedDirectoryIDs: [String: String]? = nil
        var validLeafLayout: Bool {
            leafLayout.map { [2, 3].contains($0) } != false && (leafLayout == 2 || fileStagingID == nil)
        }
        var validDirectoryAttempts: Bool {
            guard let attempts = directoryAttempts else { return retainedLegacyRoot != true && migratedDirectoryIDs == nil }
            if let prior = migratedDirectoryIDs {
                guard retainedLegacyRoot == true, prior[""] != nil, Set(prior.values).count == prior.count,
                      prior.keys.allSatisfy({ content[$0] == "directory" }) else { return false }
            }
            return [2, 3].contains(leafLayout ?? 0) && (attempts.isEmpty ? ids.isEmpty || migratedDirectoryIDs != nil : attempts[""] != nil) &&
                Set(attempts.values).count == attempts.count &&
                attempts.keys.allSatisfy { content[$0] == "directory" } &&
                ids.keys.allSatisfy { content[$0] != "directory" || attempts[$0] != nil }
        }
        func directoryName(_ path: String) -> String? {
            directoryAttempts?[path].map { CloudTreeUploadNames.directoryPrefix(job) + $0.uuidString }
        }
        var rootName: String { directoryName("") ?? CloudTreeUploadNames.legacyRootName(job) }
    }
    private static func retainedPaths(_ state: State, parentPath: String, listing: [OneDriveItem],
                                      client: CloudFileClient) async throws -> [String]? {
        var retained: [String] = []
        if state.leafLayout != nil {
            // A matching name is a recovery hint only. It grants no authority
            // to adopt or delete a file whose upload never acknowledged an ID.
            retained = listing.filter { entry in
                if entry.name == CloudTreeUploadNames.legacyRootName(state.job) { return state.retainedLegacyRoot == true }
                if CloudTreeUploadNames.matches(entry.name, prefix: CloudTreeUploadNames.directoryPrefix(state.job)) {
                    return state.directoryAttempts != nil
                }
                return !entry.isFolder && CloudTreeUploadNames.isArtifact(entry.name, tree: state.job)
            }.map { (parentPath as NSString).appendingPathComponent($0.name) }
        }
        if let stagingID = state.fileStagingID {
            let helpers = listing.filter { $0.name == CloudTreeUploadNames.legacyDirectoryPrefix + state.job.uuidString }
            guard helpers.count == 1, let helper = helpers.first, helper.isFolder else { throw CloudConnection.failure("cloud_undo_changed") }
            try CommanderProviderObjectID.verify(stagingID, item: helper, client: client)
            if try await !client.toolChildren(of: helper.id).isEmpty {
                guard let path = try await client.durablePath(helper.id) else { throw CloudConnection.failure("cloud_undo_changed") }
                retained.append(path)
            }
        }
        return retained.isEmpty ? nil : Array(retained.sorted().prefix(32))
    }
    static func progress(_ job: PendingCloudUpload.Job, staged: URL, store: CommanderPrivateStore) throws -> PendingCloudUpload.TreeProgress {
        let paths = job.content.filter { $0.value != "directory" }.keys
        var sizes: [String: Int64] = [:]
        for path in paths {
            guard CloudConnection.validRelative(path) else { throw CloudConnection.failure("cloud_undo_changed") }
            let attrs = try FileManager.default.attributesOfItem(atPath: staged.appendingPathComponent(path).path)
            guard attrs[.type] as? FileAttributeType == .typeRegular, let bytes = attrs[.size] as? NSNumber else { throw CloudConnection.failure("cloud_undo_changed") }
            sizes[path] = bytes.int64Value
        }
        var ids: [String: String] = [:]
        if let bytes = try store.read("provider-tree-publication-v1.json", maximum: 32 * 1024 * 1024) {
            let state = try JSONDecoder().decode(State.self, from: bytes)
            guard state.version == 1, state.job == job.id, state.content == job.content, state.endpoint == job.endpoint,
                  state.account == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
            ids = state.ids
        }
        let done = sizes.filter { ids[$0.key] != nil }
        return .init(phase: .preparing, bytes: done.values.reduce(0, +), total: sizes.values.reduce(0, +), files: done.count, fileTotal: sizes.count)
    }
    /// The producer saves this proof before sending the final rename.
    /// It can establish that publication may have happened, even if the reply was lost.
    static func hasFinalRenameProof(_ job: PendingCloudUpload.Job, store: CommanderPrivateStore) throws -> Bool {
        guard let data = try store.read("provider-tree-publication-v1.json", maximum: 32 * 1024 * 1024) else { return false }
        let state = try JSONDecoder().decode(State.self, from: data)
        guard state.version == 1, state.job == job.id, state.endpoint == job.endpoint, state.account == job.account,
              state.name == job.name, state.content == job.content, state.validLeafLayout,
              state.validDirectoryAttempts else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let proof = state.proof else { return false }
        guard state.ids[""] == proof.id, Set(state.ids.keys) == Set(job.content.keys),
              Set(state.ids.values).count == state.ids.count else { throw CloudConnection.failure("cloud_undo_changed") }
        return true
    }
    /// Read-only recovery of a final rename whose reply/receipt was lost.
    /// The created-ID proof was fsynced before that rename. Never call run()
    /// here: Cancel must not upload or publish an unfinished directory.
    static func reconcileCommitted(_ job: PendingCloudUpload.Job, staged: URL, parent: String?, client: CloudFileClient,
                                   store: CommanderPrivateStore, validate: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard job.providerTreePublication == 1, job.nativeTreePublication == nil, job.content[""] == "directory",
              job.endpoint == client.clientID, let parentPath = job.parentPath,
              try await client.accountIdentity() == job.account,
              try await RemoteContent.snapshotAsync(staged) == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let data = try store.read("provider-tree-publication-v1.json", maximum: 32 * 1024 * 1024) else { return nil }
        let state = try JSONDecoder().decode(State.self, from: data)
        guard state.version == 1, state.job == job.id, state.endpoint == job.endpoint, state.account == job.account,
              state.name == job.name, state.content == job.content,
              state.parent == (try await client.storageEntry(String(parentPath.drop(while: { $0 == "/" })))),
              state.validLeafLayout, state.validDirectoryAttempts else { throw CloudConnection.failure("cloud_undo_changed") }
        try await validate()
        let listing = try await client.toolChildren(of: parent)
        let finals = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.name) }
        guard finals.count <= 1, finals.first.map({ $0.name == job.name }) != false else { throw CloudConnection.failure("cloud_undo_changed") }
        let temporary = state.rootName
        guard let final = finals.first else {
            guard let proof = state.proof else { return nil }
            // Once a rename could have committed, an empty listing alone
            // cannot prove an unfinished upload. Confirm the exact private tree.
            let privateItems = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(temporary) }
            guard privateItems.count == 1, let item = privateItems.first, item.name == temporary,
                  state.ids[""] == proof.id else { throw CloudConnection.failure("cloud_undo_changed") }
            _ = try await CommanderProviderSourceIdentity.verify(proof, item: item, client: client, originalVersion: true)
            try await validate()
            return nil
        }
        guard !listing.contains(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(temporary) }),
              let proof = state.proof, state.ids[""] == proof.id, final.providerID == proof.id,
              Set(state.ids.keys) == Set(job.content.keys), Set(state.ids.values).count == state.ids.count else { throw CloudConnection.failure("cloud_undo_changed") }
        let actual = try await CommanderProviderSourceIdentity.verify(proof, item: final, client: client, originalVersion: false)
        guard try await CommanderOnlineTools.contentSnapshot(client, item: final) == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
        _ = try await CommanderProviderSourceIdentity.verify(actual, item: final, client: client, originalVersion: true)
        var object = try PersistentOnlineUndo.object(client, item: final, content: job.content)
        object.providerDirectoryIdentity = actual
        object.providerRetirement = job.id
        var undo = CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "remove", current: object)
        undo.retainedUploadPaths = try await retainedPaths(state, parentPath: parentPath, listing: listing, client: client)
        try undo.validate(); try await validate()
        return undo
    }
    static func run(_ job: PendingCloudUpload.Job, staged: URL, parent: String?, client: CloudFileClient,
                    store: CommanderPrivateStore, root: URL, validate: @escaping () async throws -> Void,
                    progress: @escaping (PendingCloudUpload.TreeProgress) -> Void) async throws -> CloudUndoPayload {
        guard job.providerTreePublication == 1, job.content[""] == "directory", job.content.count < 100_000,
              let parentPath = job.parentPath else { throw CloudConnection.failure("cloud_undo_changed") }
        let file = "provider-tree-publication-v1.json"
        let parentStorage = try await client.storageEntry(String(parentPath.drop(while: { $0 == "/" })))
        guard parentStorage.directoryProviderID != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        var state: State
        if let data = try store.read(file, maximum: 32 * 1024 * 1024) { state = try JSONDecoder().decode(State.self, from: data) }
        else {
            state = State(job: job.id, endpoint: job.endpoint, account: job.account, name: job.name, content: job.content,
                parent: parentStorage, leafLayout: 3, directoryAttempts: [:])
            try store.write(JSONEncoder().encode(state), name: file, maximum: 32 * 1024 * 1024)
        }
        guard state.version == 1, state.job == job.id, state.endpoint == job.endpoint, state.account == job.account,
              state.name == job.name, state.content == job.content, state.parent == parentStorage,
              state.validLeafLayout, state.validDirectoryAttempts,
              Set(state.ids.keys).isSubset(of: Set(job.content.keys)),
              Set(state.files.keys).isSubset(of: Set(job.content.filter { $0.value != "directory" }.keys)) else { throw CloudConnection.failure("cloud_undo_changed") }
        func save() throws { try store.write(JSONEncoder().encode(state), name: file, maximum: 32 * 1024 * 1024) }
        func authority() async throws {
            try Task.checkCancellation(); try await validate()
            guard try await client.accountIdentity() == job.account,
                  try await client.storageEntry(String(parentPath.drop(while: { $0 == "/" }))) == state.parent else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        func match(_ name: String, in listing: [OneDriveItem]) throws -> OneDriveItem? {
            let matching = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(name) }
            guard matching.count <= 1, matching.first.map({ $0.name == name }) != false else { throw CloudConnection.failure("cloud_undo_changed") }
            return matching.first
        }
        func find(_ name: String, parent: String?) async throws -> OneDriveItem? {
            try match(name, in: await client.toolChildren(of: parent))
        }
        func migratedFile(_ path: String) async throws -> OneDriveItem? {
            guard let previous = state.migratedDirectoryIDs, let rootID = previous[""],
                  var directory = try await find(CloudTreeUploadNames.legacyRootName(job.id), parent: parent),
                  directory.isFolder else { return nil }
            try CommanderProviderObjectID.verify(rootID, item: directory, client: client)
            let segments = path.split(separator: "/").map(String.init)
            guard let name = segments.last else { throw CloudConnection.failure("cloud_undo_changed") }
            var relative = ""
            for segment in segments.dropLast() {
                relative = relative.isEmpty ? segment : relative + "/" + segment
                guard let id = previous[relative],
                      let child = try await find(segment, parent: directory.id), child.isFolder else { return nil }
                try CommanderProviderObjectID.verify(id, item: child, client: client)
                directory = child
            }
            return try await find(name, parent: directory.id)
        }
        func createDirectory(_ path: String, name: String, parent: String?) async throws -> OneDriveItem {
            try await authority()
            try await client.createFolder(name, parent: parent)
            guard let created = try await find(name, parent: parent), created.isFolder,
                  try await client.toolChildren(of: created.id).isEmpty,
                  let id = try CommanderProviderObjectID.capture(created, client: client) else { throw CloudConnection.failure("cloud_undo_changed") }
            state.ids[path] = id; try save()
            return created
        }
        func nextDirectoryName(_ path: String) throws -> String {
            guard state.directoryAttempts != nil else { throw CloudConnection.failure("cloud_undo_changed") }
            state.directoryAttempts?[path] = UUID(); try save()
            guard let name = state.directoryName(path) else { throw CloudConnection.failure("cloud_undo_changed") }
            return name
        }
        let initialListing = try await client.toolChildren(of: parent)
        let existingFinal = try match(job.name, in: initialListing)
        if state.directoryAttempts == nil, state.proof == nil, state.leafLayout != nil,
           let rootID = state.ids[""], job.content.contains(where: { $0.value == "directory" && state.ids[$0.key] == nil }) {
            guard existingFinal == nil, let previous = try match(state.rootName, in: initialListing), previous.isFolder else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            try CommanderProviderObjectID.verify(rootID, item: previous, client: client)
            // Older journals did not persist a name before mkdir. A delayed
            // provider listing may omit a directory that was already created.
            state.migratedDirectoryIDs = state.ids.filter { job.content[$0.key] == "directory" }
            state.ids = state.ids.filter { job.content[$0.key] != "directory" }
            state.directoryAttempts = [:]
            state.retainedLegacyRoot = true
        }
        var current: OneDriveItem
        if let id = state.ids[""] {
            let privateItem = try match(state.rootName, in: initialListing)
            guard privateItem == nil || existingFinal == nil,
                  let found = privateItem ?? existingFinal else { throw CloudConnection.failure("cloud_undo_changed") }
            try CommanderProviderObjectID.verify(id, item: found, client: client); current = found
            guard found.isFolder, found.name == state.rootName || state.proof != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        } else {
            guard existingFinal == nil else { throw OneDriveFailure.nameConflict }
            if state.directoryAttempts == nil {
                guard state.ids.isEmpty, state.files.isEmpty, state.proof == nil, state.fileStagingID == nil else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                state.leafLayout = 3
                state.directoryAttempts = [:]
                state.retainedLegacyRoot = true
            }
            // A prior attempt may still appear after a temporarily stale list.
            // Never send another mkdir to a name without an acknowledged ID.
            let name = try nextDirectoryName("")
            current = try await createDirectory("", name: name, parent: parent)
        }
        let temporary = state.rootName
        let sizes = try job.content.filter { $0.value != "directory" }.keys.reduce(into: [String: Int64]()) { result, path in
            guard CloudConnection.validRelative(path) else { throw CloudConnection.failure("cloud_undo_changed") }
            let attrs = try FileManager.default.attributesOfItem(atPath: staged.appendingPathComponent(path).path)
            guard attrs[.type] as? FileAttributeType == .typeRegular, let bytes = attrs[.size] as? NSNumber else { throw CloudConnection.failure("cloud_undo_changed") }
            result[path] = bytes.int64Value
        }
        let total = sizes.values.reduce(Int64(0), +)
        let savedFiles = sizes.filter { state.ids[$0.key] != nil }
        var finishedBytes = savedFiles.values.reduce(Int64(0), +)
        var finishedFiles = savedFiles.count
        func report(_ phase: PendingCloudUpload.TreeProgress.Phase) {
            progress(.init(phase: phase, bytes: finishedBytes, total: total, files: finishedFiles, fileTotal: sizes.count))
        }
        func recordFile(_ id: String, path: String) throws {
            let saved = state.ids.updateValue(id, forKey: path)
            try save()
            if saved == nil, let size = sizes[path] {
                finishedBytes += size
                finishedFiles += 1
            }
        }
        report(.preparing)
        if state.proof == nil {
            guard current.name == temporary else { throw CloudConnection.failure("cloud_undo_changed") }
            var fileStaging: OneDriveItem?
            if state.leafLayout == 2, !sizes.isEmpty {
                let name = CloudTreeUploadNames.legacyDirectoryPrefix + job.id.uuidString
                if let id = state.fileStagingID {
                    guard let item = try await find(name, parent: parent), item.isFolder else { throw CloudConnection.failure("cloud_undo_changed") }
                    try CommanderProviderObjectID.verify(id, item: item, client: client); fileStaging = item
                } else {
                    guard try await find(name, parent: parent) == nil else { throw CloudConnection.failure("cloud_undo_changed") }
                    try await authority(); try await client.createFolder(name, parent: parent)
                    guard let item = try await find(name, parent: parent), item.isFolder,
                          try await client.toolChildren(of: item.id).isEmpty,
                          let id = try CommanderProviderObjectID.capture(item, client: client) else { throw CloudConnection.failure("cloud_undo_changed") }
                    state.fileStagingID = id; try save(); fileStaging = item
                }
            }
            var directories = ["": current]
            for path in job.content.keys.filter({ !$0.isEmpty }).sorted(by: { ($0.split(separator: "/").count, $0) < ($1.split(separator: "/").count, $1) }) {
                guard CloudConnection.validRelative(path), path.split(separator: "/").count < 100,
                      let parentItem = directories[(path as NSString).deletingLastPathComponent] else { throw CloudConnection.failure("cloud_undo_changed") }
                try await authority()
                let name = (path as NSString).lastPathComponent
                if job.content[path] == "directory" {
                    let item: OneDriveItem
                    if state.directoryAttempts != nil {
                        let destination = try await find(name, parent: parentItem.id)
                        if let destination {
                            guard destination.isFolder, let id = state.ids[path], let privateName = state.directoryName(path),
                                  try await find(privateName, parent: parent) == nil else { throw CloudConnection.failure("cloud_undo_changed") }
                            try CommanderProviderObjectID.verify(id, item: destination, client: client)
                            item = destination
                        } else {
                            let stage: OneDriveItem
                            if let id = state.ids[path] {
                                guard let privateName = state.directoryName(path),
                                      let existingStage = try await find(privateName, parent: parent),
                                      existingStage.isFolder else { throw CloudConnection.failure("cloud_undo_changed") }
                                try CommanderProviderObjectID.verify(id, item: existingStage, client: client)
                                guard try await client.toolChildren(of: existingStage.id).isEmpty else {
                                    throw CloudConnection.failure("cloud_undo_changed")
                                }
                                stage = existingStage
                            } else {
                                let privateName = try nextDirectoryName(path)
                                stage = try await createDirectory(path, name: privateName, parent: parent)
                            }
                            try await authority()
                            try await client.publishOwnedUpload(stage, parent: parentItem.id, name: name)
                            guard let found = try await find(name, parent: parentItem.id), found.isFolder,
                                  let id = state.ids[path] else { throw CloudConnection.failure("cloud_undo_changed") }
                            try CommanderProviderObjectID.verify(id, item: found, client: client)
                            item = found
                        }
                    } else if let id = state.ids[path] {
                        guard let found = try await find(name, parent: parentItem.id), found.isFolder else { throw CloudConnection.failure("cloud_undo_changed") }
                        try CommanderProviderObjectID.verify(id, item: found, client: client); item = found
                    } else {
                        guard try await find(name, parent: parentItem.id) == nil else { throw CloudConnection.failure("cloud_undo_changed") }
                        item = try await createDirectory(path, name: name, parent: parentItem.id)
                    }
                    directories[path] = item
                } else if state.leafLayout != nil {
                    let owner = state.leafLayout == 3 ? job.id : nil
                    let leafPrefix = owner.map(CloudTreeUploadNames.leafPrefix) ?? "leaf-"
                    let leafParent: String?
                    if state.leafLayout == 2 {
                        guard let fileStaging, let stagingID = state.fileStagingID else { throw CloudConnection.failure("cloud_undo_changed") }
                        try CommanderProviderObjectID.verify(stagingID, item: try await client.metadata(fileStaging.id), client: client)
                        leafParent = fileStaging.id
                    } else { leafParent = parent }
                    let filesRoot = root.appendingPathComponent("provider-tree-files")
                    let child: PendingCloudUpload.Job
                    if let saved = state.files[path] { child = saved }
                    else {
                        let inputRoot = root.appendingPathComponent("provider-tree-input")
                        _ = try CommanderPrivateStore(inputRoot)
                        let input = inputRoot.appendingPathComponent(leafPrefix + UUID().uuidString)
                        defer { try? FileManager.default.removeItem(at: input) }
                        try await FileOperationCancellation.copyAsync(staged.appendingPathComponent(path), input)
                        child = try await PendingCloudUpload.prepare(input, source: job.source, client: client,
                            parent: leafParent, account: job.account, providerTreeOwner: owner, root: filesRoot)
                        state.files[path] = child; try save()
                    }
                    guard child.endpoint == job.endpoint, child.account == job.account,
                          child.providerTreeOwner == owner, child.parentPath == (try await client.durablePath(leafParent)),
                          CloudTreeUploadNames.matches(child.name, prefix: leafPrefix),
                          child.content == ["": job.content[path]!] else { throw CloudConnection.failure("cloud_undo_changed") }
                    let id: String
                    if let savedID = state.ids[path] {
                        guard let owned = try PendingCloudUpload.completionOwnership(child, root: filesRoot),
                              owned.current.providerID == savedID else { throw CloudConnection.failure("cloud_undo_changed") }
                        id = savedID
                    } else {
                        guard let owned = try await PendingCloudUpload.resume(child, client: client, root: filesRoot, validateAuthority: validate),
                              let ownedID = owned.current.providerID else { throw CloudConnection.failure("cloud_undo_changed") }
                        id = ownedID; try recordFile(id, path: path)
                    }
                    let stagedFile = try await find(child.name, parent: leafParent)
                    if let destination = try await find(name, parent: parentItem.id) {
                        guard stagedFile == nil, !destination.isFolder,
                              try await CommanderOnlineTools.contentSnapshot(client, item: destination) == child.content else { throw CloudConnection.failure("cloud_undo_changed") }
                        try CommanderProviderObjectID.verify(id, item: destination, client: client)
                    } else {
                        let moving: OneDriveItem?
                        if let stagedFile { moving = stagedFile }
                        else { moving = try await migratedFile(path) }
                        guard let moving, !moving.isFolder else { throw CloudConnection.failure("cloud_undo_changed") }
                        try CommanderProviderObjectID.verify(id, item: moving, client: client)
                        guard try await CommanderOnlineTools.contentSnapshot(client, item: moving) == child.content else {
                            throw CloudConnection.failure("cloud_undo_changed")
                        }
                        try await authority()
                        try await client.publishOwnedUpload(moving, parent: parentItem.id, name: name)
                        guard let destination = try await find(name, parent: parentItem.id), !destination.isFolder,
                              try await CommanderOnlineTools.contentSnapshot(client, item: destination) == child.content else { throw CloudConnection.failure("cloud_undo_changed") }
                        try CommanderProviderObjectID.verify(id, item: destination, client: client)
                    }
                    report(.uploading)
                } else {
                    let filesRoot = root.appendingPathComponent("provider-tree-files")
                    let child: PendingCloudUpload.Job
                    if let saved = state.files[path] { child = saved }
                    else {
                        child = try await PendingCloudUpload.prepare(staged.appendingPathComponent(path), source: job.source, client: client,
                            parent: parentItem.id, account: job.account, root: filesRoot)
                        state.files[path] = child; try save()
                    }
                    guard child.endpoint == job.endpoint, child.account == job.account, child.name == name,
                          child.parentPath == (try await client.durablePath(parentItem.id)),
                          child.content == ["": job.content[path]!] else { throw CloudConnection.failure("cloud_undo_changed") }
                    guard let owned = try await PendingCloudUpload.resume(child, client: client, root: filesRoot, validateAuthority: validate),
                          let id = owned.current.providerID else { throw CloudConnection.failure("cloud_undo_changed") }
                    guard state.ids[path].map({ $0 == id }) != false else { throw CloudConnection.failure("cloud_undo_changed") }
                    try recordFile(id, path: path); report(.uploading)
                }
            }
            // The private root's listing version can change while its children
            // are created. Bind the fresh root and the saved IDs on both sides
            // of the content readback, within the identity capture itself.
            report(.verifying)
            guard Set(state.ids.keys) == Set(job.content.keys) else { throw CloudConnection.failure("cloud_undo_changed") }
            let captured = try await CommanderProviderSourceIdentity.capture(try await client.metadata(current.id), client: client,
                upload: (state.ids, job.content))
            state.proof = captured; try save()
        }
        guard let proof = state.proof else { throw CloudConnection.failure("cloud_undo_changed") }
        _ = try await CommanderProviderSourceIdentity.verify(proof, item: try await client.metadata(current.id), client: client, originalVersion: current.name == temporary)
        if current.name == temporary {
            guard try await find(job.name, parent: parent) == nil else { throw OneDriveFailure.nameConflict }
            try await authority(); report(.publishing)
            try await client.publishOwnedUpload(current, parent: parent, name: job.name)
        }
        let finalListing = try await client.toolChildren(of: parent)
        guard let published = try match(job.name, in: finalListing) else { throw CloudConnection.failure("cloud_undo_changed") }
        let finalProof = try await CommanderProviderSourceIdentity.verify(proof, item: published, client: client, originalVersion: false)
        var object = try PersistentOnlineUndo.object(client, item: published, content: job.content)
        object.providerDirectoryIdentity = finalProof
        object.providerRetirement = job.id
        var undo = CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "remove", current: object)
        undo.retainedUploadPaths = try await retainedPaths(state, parentPath: parentPath, listing: finalListing, client: client)
        // The same final, version-checked readback verifies the tree and
        // supplies the receipt. A changed tree must not get a new baseline.
        guard try await client.remoteSnapshot(published) == job.content else { throw CloudConnection.failure("cloud_undo_changed") }
        try undo.validate(); return undo
    }
}
#endif
