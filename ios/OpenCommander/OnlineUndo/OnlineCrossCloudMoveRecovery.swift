#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import Darwin
import CryptoKit

/// Persist the source-retention phase of a cross-provider/download move before
/// changing the source name. The verified destination is rechecked on every
/// retry; an ambiguous rename is reconciled, never blindly replayed.
/// Durable cross-provider intent, published before the first download. Nested
/// journals remain private until History has accepted the completed move.
@MainActor enum PendingCrossCloudMove {
    struct Job: Codable {
        let id: UUID
        let sourceEndpoint: String
        let sourceAccount: String
        let sourceID: String
        let sourcePath: String?
        let sourceName: String
        let version: [String: String]
        let endpoint: String
        let account: String
        let parent: String?
        let parentPath: String?
        let name: String
        let sourceLocation: String
        let destinationLocation: String
        var privateUploadName: String?
        var replacing: CloudUndoPayload.Object? = nil
        var replacingTag: String? = nil
        var singleFile: Bool? = nil
        var copyOnly: Bool? = nil
        var copySourceLeafOnly: Bool? = nil
        var copyVersionFormat: Int? = nil
        var nativeTreePublication: Int? = nil
        var providerTreePublication: Int? = nil
        var nativeReplacingVersion: [String: String]? = nil
        var providerReplacingProof: CloudUndoPayload.ProviderSourceProof? = nil
        var nativeSourceStorage: CloudStorageRoot? = nil
        var providerSource: CloudUndoPayload.ProviderSourceProof? = nil
        var sourceSelectionProviderID: String? = nil
        var nativeMoveQueueVersion: Int? = nil
        var providerMoveQueueVersion: Int? = nil
        var nativeProviderMoveQueueVersion: Int? = nil
        var nativeNativeMoveQueueVersion: Int? = nil
        var nativeAtomicMoveVersion: Int? = nil
        var nativeAtomicDrive: String? = nil
        var nativeSource: PendingOnlineMove.NativeSource? = nil
        var nativeSourceParentStorage: CloudStorageRoot? = nil
        var googleNativeExportRevision: GoogleNativeDocumentRevision? = nil
        var googleNativeMoveVersion: Int? = nil
        var googleNativeRelocation: CloudFileClient.GoogleNativeRelocationIntent? = nil
        var googleDirectoryDisplacement: CloudFileClient.GoogleNativeRelocationIntent? = nil
        var dropboxRelocationTarget: CloudStorageRoot? = nil
        var providerRelocationTarget: CloudStorageRoot? = nil
        var relocationTarget: CloudStorageRoot? { providerRelocationTarget ?? dropboxRelocationTarget }
        var isGoogleNativeExport: Bool { singleFile == true && copyVersionFormat == 1 && (copyOnly == true || googleNativeMoveVersion == 1) }
    }
    private struct Publication: Codable {
        let jobID: UUID
        let identity: String?
        let content: [String: String]
    }
    private struct NativePublication: Codable {
        var version = 1
        let jobID: UUID
        let uploadID: UUID
        let owned: CloudUndoPayload
        var completed: CloudUndoPayload?
    }

    /// Recover an acknowledged or lost-reply file publication without doing
    /// any upload, rename, or source retirement during cancellation.
    static func reconcilePublishedFile(_ job: Job, target: any CommanderOnlineClient, root: URL,
                                       validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard job.singleFile == true, job.replacing == nil, job.nativeTreePublication == nil,
              job.providerTreePublication == nil, job.privateUploadName == ".OpenCommander-Cross-" + job.id.uuidString,
              target.clientID == job.endpoint, try await target.accountIdentity() == job.account else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let container = folder(job, root: root), store = try CommanderPrivateStore(container)
        guard let data = try store.read("publication.json", maximum: 32 * 1024 * 1024, allowingLegacyReadPermissions: true) else { return nil }
        let proof = try JSONDecoder().decode(Publication.self, from: data)
        let uploadsRoot = container.appendingPathComponent("upload")
        let uploads = try PendingCloudUpload.pending(root: uploadsRoot)
        guard proof.jobID == job.id, let identity = proof.identity, !identity.isEmpty,
              proof.content.count == 1, proof.content[""]?.hasPrefix("sha256:") == true,
              uploads.count == 1, let upload = uploads.first, upload.name == job.privateUploadName,
              upload.endpoint == job.endpoint, upload.account == job.account, upload.parentPath == job.parentPath,
              job.parentPath != nil || upload.parent == job.parent, upload.content == proof.content,
              try await RemoteContent.snapshotAsync(PendingCloudUpload.folder(upload, root: uploadsRoot)
                .appendingPathComponent("data").appendingPathComponent(upload.name)) == proof.content else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        if CommanderProviderSourceIdentity.supported(target) != nil {
            guard let receipt = try PendingCloudUpload.completionOwnership(upload, root: uploadsRoot),
                  receipt.current.providerID == identity,
                  receipt.current.path == ((upload.parentPath ?? "/") as NSString).appendingPathComponent(upload.name) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        let downloadsRoot = container.appendingPathComponent("download")
        let downloads = try PendingCloudDownload.pending(root: downloadsRoot)
        guard downloads.count == 1, let download = downloads.first, download.endpoint == job.sourceEndpoint,
              download.account == job.sourceAccount, download.name == job.sourceName, download.itemPath == job.sourcePath,
              download.version == job.version, download.copyVersionFormat == job.copyVersionFormat,
              download.directory == container.appendingPathComponent("stage").path, download.content == proof.content else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        try await validateAuthority()
        var parent = job.parent
        if let id = parent { parent = try await target.restoreReference(id, path: job.parentPath).id }
        let listing = try await target.toolChildren(of: parent)
        let privateItems = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(upload.name) }
        if let staged = privateItems.first {
            guard privateItems.count == 1, staged.name == upload.name, !staged.isFolder,
                  try PersistentOnlineUndo.publicationIdentity(target, item: staged) == identity,
                  try await CommanderOnlineTools.contentSnapshot(target, item: staged) == proof.content else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            try await validateAuthority(); return nil
        }
        let matches = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.name) }
        guard matches.count == 1, let final = matches.first, final.name == job.name, !final.isFolder else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let receipt = try await PersistentOnlineUndo.uploaded(target, parent: parent, name: job.name,
            content: proof.content, account: job.account, expectedIdentity: identity)
        try await validateAuthority(); return receipt
    }
    private static var active = Set<UUID>()
    nonisolated static var directory: URL {
        PendingCloudUpload.directory.deletingLastPathComponent().appendingPathComponent("CrossCloudMoves", isDirectory: true)
    }
    private static func googleExportParent(_ path: String, client: CloudFileClient, account: String) async throws -> CloudStorageRoot {
        guard path.hasPrefix("/"), CloudConnection.validRelative(String(path.dropFirst())) else {
            throw CloudConnection.failure("cloud_invalid")
        }
        let relative = String((path as NSString).deletingLastPathComponent.drop(while: { $0 == "/" }))
        let storage = try await (relative.isEmpty ? client.storageRoot(expectedAccount: account) :
            client.storageEntry(relative, expectedAccount: account))
        guard storage.directoryProviderID != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        return storage
    }
    static func folder(_ job: Job, root: URL) -> URL { root.appendingPathComponent(job.id.uuidString, isDirectory: true) }
    static func prepareProviderRelocation(_ item: OneDriveItem, client: CloudFileClient, parent: String?, name: String,
                                         sourceLocation: String, destinationLocation: String,
                                         root: URL = directory) async throws -> Job {
        guard client.supportsProviderRelocation, OneDriveClient.validName(name),
              let source = try client.persistentPath(item.id), let target = try client.persistentPath(parent) else {
            throw CloudConnection.failure("cloud_invalid")
        }
        try await client.validateDestination(parent, excluding: item.id)
        let sourceParent = (source as NSString).deletingLastPathComponent
        guard sourceParent != target else { throw CloudConnection.failure("cloud_invalid") }
        let account = try await client.accountIdentity()
        let content = try await CommanderOnlineTools.contentSnapshot(client, item: item)
        let original = try await CommanderProviderSourceIdentity.capture(item, client: client, stable: true)
        let destination = try await relocationFolderProof(target, client: client, account: account)
        let origin = try await relocationFolderProof(sourceParent, client: client, account: account)
        var job = Job(id: UUID(), sourceEndpoint: client.clientID, sourceAccount: account, sourceID: item.id,
            sourcePath: source, sourceName: item.name, version: content, endpoint: client.clientID,
            account: account, parent: parent, parentPath: target, name: name,
            sourceLocation: sourceLocation, destinationLocation: destinationLocation)
        job.providerSource = original
        job.nativeSourceParentStorage = origin
        job.providerRelocationTarget = destination
        job.singleFile = !item.isFolder
        guard providerRelocationEligible(job), try await client.accountIdentity() == account else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        try persist(job, root: root)
        return job
    }
    static func providerRelocationEligible(_ job: Job) -> Bool {
        guard let source = job.providerSource, let origin = job.nativeSourceParentStorage,
              let destination = job.relocationTarget, let path = job.sourcePath, let parent = job.parentPath,
              path.hasPrefix("/"), parent.hasPrefix("/"), CloudConnection.validRelative(String(path.dropFirst())),
              CloudConnection.validRelative(String(parent.dropFirst())), (path as NSString).lastPathComponent == job.sourceName,
              (path as NSString).deletingLastPathComponent != parent,
              job.sourceEndpoint == job.endpoint, job.sourceAccount == job.account,
              job.copyOnly != true, job.replacing == nil, job.nativeAtomicMoveVersion == nil, job.googleNativeRelocation == nil,
              source.version == 1, ["drive", "dropbox"].contains(source.provider),
              job.dropboxRelocationTarget == nil || (job.providerRelocationTarget == nil && source.provider == "dropbox"),
              source.namespace == origin.namespace,
              source.namespace == destination.namespace, origin.directoryProviderID == source.parentID,
              let targetID = destination.directoryProviderID, targetID != source.parentID,
              job.singleFile.map({ $0 ? job.version[""]?.hasPrefix("sha256:") == true : job.version[""] == "directory" }) == true else {
            return false
        }
        return (try? origin.validate()) != nil && (try? destination.validate()) != nil
    }
    private static func relocationFolderProof(_ path: String, client: CloudFileClient, account: String) async throws -> CloudStorageRoot {
        let relative = String(path.dropFirst())
        if relative.isEmpty { return try await client.storageRoot(expectedAccount: account) }
        return try await client.storageEntry(relative, expectedAccount: account)
    }
    static func runProviderRelocation(_ job: Job, client: CloudFileClient, root: URL, allowMutation: Bool,
                                     authority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard providerRelocationEligible(job), let original = job.providerSource,
              let sourcePath = job.sourcePath, let targetPath = job.parentPath, let destination = job.relocationTarget,
              client.supportsProviderRelocation, client.profile.kind == original.provider, client.clientID == job.endpoint,
              try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
        let sourceParent = (sourcePath as NSString).deletingLastPathComponent
        let sourceReference = sourceParent == "/" ? nil : try await client.restoreReference(nil, path: sourceParent).id
        let targetReference = targetPath == "/" ? nil : try await client.restoreReference(nil, path: targetPath).id
        func child(_ name: String, in parent: String?) async throws -> OneDriveItem? {
            let matches = try await client.toolChildren(of: parent).filter {
                OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(name)
            }
            guard matches.count <= 1, matches.first.map({ $0.name == name }) != false else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            return matches.first
        }
        func verifyPublishedLocation() async throws -> (OneDriveItem, CloudUndoPayload.ProviderSourceProof) {
            guard let moved = try await child(job.name, in: targetReference),
                  moved.providerID == original.id else { throw CloudConnection.failure("cloud_undo_changed") }
            let observed = try await CommanderProviderSourceIdentity.capture(moved, client: client, stable: true)
            guard observed.namespace == original.namespace, observed.entryID == original.entryID,
                  observed.parentID == destination.directoryProviderID,
                  observed.childVersionsSHA256 == original.childVersionsSHA256 else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            return (moved, observed)
        }
        let store = try CommanderPrivateStore(folder(job, root: root))
        let marker = Data(job.id.uuidString.utf8)
        let markerName = job.dropboxRelocationTarget == nil ? "provider-relocation-started" : "dropbox-relocation-started"
        let started = try store.read(markerName, maximum: 36)
        guard started == nil || started == marker else { throw CloudConnection.failure("cloud_undo_changed") }
        if !allowMutation && started == nil { return nil }
        func receipt(_ moved: OneDriveItem, _ observed: CloudUndoPayload.ProviderSourceProof) async throws -> CloudUndoPayload {
            try await authority()
            return try PersistentOnlineUndo.relocation(client, current: moved, content: job.version, parent: sourceReference,
                parentPath: sourceParent, name: job.sourceName, account: job.account,
                providerProof: observed, providerOriginalParentID: original.parentID)
        }
        func recoverPublished() async throws -> CloudUndoPayload {
            try Task.checkCancellation()
            let (moved, observed) = try await verifyPublishedLocation()
            guard try await CommanderOnlineTools.contentSnapshot(client, item: moved) == job.version else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            return try await receipt(moved, observed)
        }
        try await authority()
        let old = try await child(job.sourceName, in: sourceReference)
        if let old {
            _ = try await CommanderProviderSourceIdentity.verify(original, item: old, client: client, originalVersion: true)
            guard allowMutation else { return nil }
            guard try await child(job.name, in: targetReference) == nil else { throw CloudConnection.failure("history_error_exists") }
            try await authority()
            try Task.checkCancellation()
            try store.write(marker, name: markerName, maximum: 36)
            do {
                let (moved, observed) = try await client.moveRecoverably(old, parent: targetReference, name: job.name,
                    checkpoint: job.id, expectedContent: job.version) { published in
                    guard try await child(job.sourceName, in: sourceReference) == nil else { throw CloudConnection.failure("cloud_undo_changed") }
                    let (verified, proof) = try await verifyPublishedLocation()
                    guard verified.providerID == published.providerID, verified.eTag == published.eTag else {
                        throw CloudConnection.failure("cloud_undo_changed")
                    }
                    return (verified, proof)
                }
                return try await receipt(moved, observed)
            } catch {
                let failure = HistoryFailure(error)
                guard failure.providerKey == "cloud_timeout" || (error as? URLError)?.code == .timedOut else { throw error }
                // A timeout can happen after the provider has moved the item.
                // Check once using only reads and never issue a second move.
                try Task.checkCancellation()
                try await authority()
                guard try await child(job.sourceName, in: sourceReference) == nil else { throw error }
                return try await recoverPublished()
            }
        }
        // After a lost reply or restart, read the destination in this process.
        guard started != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        return try await recoverPublished()
    }
    private static func persist(_ job: Job, root: URL) throws {
        let container = folder(job, root: root)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try CommanderPrivateStore(container).write(JSONEncoder().encode(job), name: "job.json", maximum: 32 * 1024 * 1024)
    }
    static func prepareGoogleRelocation(_ intent: CloudFileClient.GoogleNativeRelocationIntent,
                                        displacing previous: CloudFileClient.GoogleNativeRelocationIntent? = nil,
                                        sourceLocation: String, destinationLocation: String,
                                        root: URL = directory) throws -> Job {
        let request = intent.request
        var job = Job(id: UUID(), sourceEndpoint: intent.endpoint, sourceAccount: intent.account,
            sourceID: intent.sourceReference, sourcePath: "/" + intent.sourcePath,
            sourceName: (intent.sourcePath as NSString).lastPathComponent, version: [:],
            endpoint: intent.endpoint, account: intent.account, parent: nil,
            parentPath: "/" + intent.destinationParentPath, name: request.destinationName,
            sourceLocation: sourceLocation, destinationLocation: destinationLocation)
        job.singleFile = !intent.isDirectory
        job.googleNativeRelocation = intent
        job.googleDirectoryDisplacement = previous
        guard googleRelocationEligible(job) else { throw CloudConnection.failure("cloud_invalid") }
        try persist(job, root: root)
        return job
    }
    static func googleRelocationEligible(_ job: Job) -> Bool {
        guard let intent = job.googleNativeRelocation, let revision = intent.request.expectedRevision,
              intent.validRecoveryDeletion,
              intent.request.folderMove != nil || intent.isDirectory,
              (try? intent.request.validate()) != nil, intent.request.observationOnly != true,
              intent.isDirectory ? intent.directorySignature?.count == 32 : intent.directorySignature == nil,
              intent.request.folderMove.map({ $0.sourceParentID == revision.parents.first?.id &&
                  $0.destinationParentPath != (intent.sourcePath as NSString).deletingLastPathComponent }) != false,
              intent.request.listingVersion != nil, CloudConnection.validRelative(intent.sourcePath),
              job.singleFile == !intent.isDirectory, job.copyOnly != true, job.replacing == nil,
              job.nativeAtomicMoveVersion == nil, job.copyVersionFormat == nil, job.version.isEmpty,
              job.endpoint == intent.endpoint, job.sourceEndpoint == intent.endpoint,
              job.account == intent.account, job.sourceAccount == intent.account,
              job.sourceID == intent.sourceReference, job.sourcePath == "/" + intent.sourcePath,
              job.sourceName == (intent.sourcePath as NSString).lastPathComponent,
              job.parentPath == "/" + intent.destinationParentPath, job.name == intent.request.destinationName else { return false }
        if let previous = job.googleDirectoryDisplacement {
            guard let move = intent.request.folderMove, intent.isDirectory, intent.directoryRecoveryDeletion != true,
                  previous.isDirectory, previous.directoryRecoveryDeletion == true, previous.validRecoveryDeletion,
                  previous.request.folderMove == nil, previous.request.observationOnly != true,
                  previous.request.configurationIdentity == intent.request.configurationIdentity,
                  previous.endpoint == intent.endpoint, previous.account == intent.account,
                  previous.request.objectID != intent.request.objectID, previous.directorySignature?.count == 32,
                  previous.request.listingVersion != nil, previous.request.expectedRevision?.parents.map(\.id) == [move.destinationParentID],
                  previous.request.expectedRevision?.title == job.name,
                  previous.sourcePath == [intent.destinationParentPath, job.name].filter({ !$0.isEmpty }).joined(separator: "/"),
                  (try? previous.request.validate()) != nil else { return false }
        }
        return true
    }
    static func historyActionKey(_ job: Job) -> String {
        if job.copyOnly == true { return "copy" }
        if job.nativeAtomicMoveVersion != nil { return PendingNativeAtomicMove.actionKey(job) }
        if let intent = job.googleNativeRelocation, intent.isDirectory, intent.request.folderMove == nil {
            return intent.directoryRecoveryDeletion == true ? "delete" : "rename_button"
        }
        return "move"
    }
    static func runGoogleRelocation(_ job: Job, client: CloudFileClient, root: URL,
                                    allowMutation: Bool, authority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard googleRelocationEligible(job), let intent = job.googleNativeRelocation, client.profile.kind == "drive",
              client.clientID == job.endpoint, try await client.accountIdentity() == job.account else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let store = try CommanderPrivateStore(folder(job, root: root))
        try await authority()
        let marker = Data(job.id.uuidString.utf8)
        let backup: CloudUndoPayload?
        if let previous = job.googleDirectoryDisplacement {
            backup = try await runGoogleRelocationStep(previous, client: client, store: store, marker: marker,
                name: "google-displacement", allowMutation: allowMutation, authority: authority)
            guard let backup else { return nil }
            if allowMutation {
                guard try store.read("google-displacement-rollback", maximum: 36) == nil else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                _ = try await client.googleDirectoryBackupIsRestored(backup, allowRestored: false)
            }
        } else { backup = nil }
        var undo = try await runGoogleRelocationStep(intent, client: client, store: store, marker: marker,
            name: "google-relocation", allowMutation: allowMutation, authority: authority)
        if let backup {
            if undo != nil {
                _ = try await client.googleDirectoryBackupIsRestored(backup, allowRestored: false)
                undo?.googleDisplacedDirectory = [backup]
                try undo?.validate()
            } else if !allowMutation {
                // Cancel before source publication restores only the displaced
                // target. The rollback marker prevents resuming that intent.
                try await authority()
                try store.write(marker, name: "google-displacement-rollback", maximum: 36)
                try await client.undoGoogleNativeRename(backup)
            }
        }
        return undo
    }
    private static func runGoogleRelocationStep(_ intent: CloudFileClient.GoogleNativeRelocationIntent,
                                                client: CloudFileClient, store: CommanderPrivateStore, marker: Data,
                                                name: String, allowMutation: Bool,
                                                authority: () async throws -> Void) async throws -> CloudUndoPayload? {
        let receipt = name + "-receipt.json"
        let startedName = name + "-started"
        if let bytes = try store.read(receipt, maximum: 65536) {
            let undo = try JSONDecoder().decode(CloudUndoPayload.self, from: bytes)
            try undo.validate()
            let location = (("/" + intent.destinationParentPath) as NSString).appendingPathComponent(intent.request.destinationName)
            guard undo.kind == "googleNativeRename", undo.endpoint == intent.endpoint, undo.account == intent.account,
                  undo.current.path == location, undo.current.providerID == intent.request.objectID,
                  undo.googleDirectorySignature == intent.directorySignature, undo.googleDisplacedDirectory == nil,
                  undo.originalParent == intent.request.folderMove?.sourceParentID,
                  undo.originalName == (intent.sourcePath as NSString).lastPathComponent else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            return undo
        }
        if let started = try store.read(startedName, maximum: 36) {
            guard started == marker else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            let recovered = try await client.reconcileGoogleNativeRelocation(intent)
            try await authority()
            if let recovered {
                try store.write(JSONEncoder().encode(recovered), name: receipt, maximum: 65536)
                return recovered
            }
        }
        guard allowMutation else { return nil }
        try Task.checkCancellation()
        try await authority()
        try store.write(marker, name: startedName, maximum: 36)
        let undo = try await client.executeGoogleNativeRelocation(intent)
        try store.write(JSONEncoder().encode(undo), name: receipt, maximum: 65536)
        return undo
    }
    static func pending(root: URL = directory) throws -> [Job] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).compactMap { url in
            guard UUID(uuidString: url.lastPathComponent) != nil else { return nil }
            let manifest = url.appendingPathComponent("job.json")
            guard FileManager.default.fileExists(atPath: manifest.path) else { return nil }
            let data = try Data(contentsOf: manifest)
            guard data.count <= 32 * 1024 * 1024 else { throw CloudConnection.failure("cloud_undo_changed") }
            let job = try JSONDecoder().decode(Job.self, from: data)
            guard job.id.uuidString == url.lastPathComponent, OneDriveClient.validName(job.name),
                  OneDriveClient.validName(job.sourceName) else { throw CloudConnection.failure("cloud_undo_changed") }
            return job
        }
    }
    /// Local phase marker only. This never grants data ownership: resume still
    /// verifies all frozen bytes before any provider mutation. Queue authority
    /// can keep its original read-only source scopes after this phase.
    static func hasFrozenCopy(_ job: Job, root: URL = directory) throws -> Bool {
        guard job.copyVersionFormat == 1, job.isGoogleNativeExport ||
                (job.copyOnly == true && (job.nativeTreePublication == 1 || job.providerTreePublication == 1)) else { return false }
        let container = folder(job, root: root), saved = try PendingCloudDownload.pending(root: container.appendingPathComponent("download"))
        guard saved.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let download = saved.first else { return false }
        guard download.endpoint == job.sourceEndpoint, download.account == job.sourceAccount,
              download.version == job.version, download.itemPath == job.sourcePath, download.name == job.sourceName,
              download.directory == container.appendingPathComponent("stage").path,
              download.copyVersionFormat == 1, download.move != true else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let content = download.content else { return false }
        if job.isGoogleNativeExport {
            guard content.count == 1, let value = content[""], value.hasPrefix("sha256:"),
                  Data(base64Encoded: String(value.dropFirst(7)))?.count == 32 else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        } else {
            guard content[""] == "directory" else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        return true
    }
    static func reconcileRetainedMove(_ job: Job, source: any CommanderOnlineClient, target: any CommanderOnlineClient,
                                      root: URL = directory, validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard job.nativeMoveQueueVersion == 1 || job.providerMoveQueueVersion == 1 || job.nativeProviderMoveQueueVersion == 1 || job.nativeNativeMoveQueueVersion == 1 || job.singleFile == true,
              job.copyOnly != true else { throw CloudConnection.failure("cloud_undo_changed") }
        let saved = try PendingOnlineMove.pending(root: folder(job, root: root).appendingPathComponent("move"))
        guard saved.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let move = saved.first else { return nil } // No source-retirement intent was ever started.
        let cloud = CommanderProviderSourceIdentity.supported(source)
        if cloud != nil {
            guard let proof = job.providerSource, move.providerSource == proof, move.nativeSource == nil,
                  move.source.content == job.version, move.tag == proof.rootVersion else { throw CloudConnection.failure("cloud_undo_changed") }
        } else {
            // A native source's original revision map is distinct from the
            // downloaded SHA256 manifest. Bind both without converting one
            // into the other's ownership authority.
            guard source is OneDriveClient, job.singleFile == true || job.nativeProviderMoveQueueVersion == 1 || job.nativeNativeMoveQueueVersion == 1, job.providerSource == nil,
                  move.providerSource == nil, let native = move.nativeSource,
                  native.versions == job.version, native.versions[job.sourceID] == move.tag,
                  move.source.id == job.sourceID,
                  (job.nativeProviderMoveQueueVersion == 1 || job.nativeNativeMoveQueueVersion == 1) ? (native.drive == job.nativeSource?.drive && move.source.content[""] == "directory") :
                    (move.source.content.count == 1 && move.source.content[""]?.hasPrefix("sha256:") == true) else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        let targetParentMatches: Bool
        if target is OneDriveClient {
            // Native capabilities intentionally persist immutable parent IDs,
            // not path-backed references. Resolve nil as the native root ID.
            let parent = try await target.metadata(job.parent)
            targetParentMatches = move.uploaded?.current.parent == parent.id
        } else { targetParentMatches = move.uploaded?.current.parentPath == job.parentPath }
        guard move.source.path == job.sourcePath, move.source.name == job.sourceName,
              move.endpoint == job.sourceEndpoint, move.account == job.sourceAccount,
              move.local == nil, move.sourceLocation == job.sourceLocation,
              move.uploaded?.endpoint == job.endpoint, move.uploaded?.account == job.account,
              move.uploaded?.current.name == job.name, targetParentMatches,
              move.uploaded?.current.content == move.source.content,
              move.destinationLocation == job.destinationLocation else { throw CloudConnection.failure("cloud_undo_changed") }
        if job.nativeNativeMoveQueueVersion == 1 {
            guard let uploaded = move.uploaded else { throw CloudConnection.failure("cloud_undo_changed") }
            try validateNativeSourcePublication(job, uploaded: uploaded, root: root)
        }
        if job.providerMoveQueueVersion == 1 || job.nativeProviderMoveQueueVersion == 1 {
            guard let uploaded = move.uploaded else { throw CloudConnection.failure("cloud_undo_changed") }
            try validateProviderMovePublication(job, uploaded: uploaded, root: root)
        }
        try await validateAuthority()
        var parent = move.source.parent
        if let id = parent { parent = try await source.restoreReference(id, path: move.source.parentPath).id }
        let listing = try await source.toolChildren(of: parent)
        if !listing.contains(where: { $0.name == move.recoveryName }) {
            guard let original = listing.first(where: { $0.name == job.sourceName }) else { throw CloudConnection.failure("cloud_undo_changed") }
            if let cloud, let proof = job.providerSource {
                _ = try await CommanderProviderSourceIdentity.verify(proof, item: original, client: cloud, originalVersion: true)
            } else {
                guard original.id == job.sourceID, original.eTag == move.tag, original.isFolder == (job.nativeProviderMoveQueueVersion == 1 || job.nativeNativeMoveQueueVersion == 1),
                      original.parentReference?.driveId == move.nativeSource?.drive,
                      try await source.remoteSnapshot(original) == job.version,
                      try await CommanderOnlineTools.contentSnapshot(source, item: original) == move.source.content else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            return nil // Cancel before commitment leaves the visible source alone.
        }
        // A disappeared retention root must not cause a fresh source move.
        return try await PendingOnlineMove.resume(move, client: source, targetClient: target,
            allowRetirement: false, validateAuthority: validateAuthority)
    }
    static func treeProgressSnapshot(_ job: Job, root: URL = directory) throws -> PendingCloudUpload.TreeProgress? {
        guard job.nativeTreePublication == 1 || job.providerTreePublication == 1 else { return nil }
        let container = folder(job, root: root)
        let upload: PendingCloudUpload.Job, uploads: URL
        if job.replacing != nil {
            let replacements = try PendingCloudReplacement.pending(root: container.appendingPathComponent("replacement"))
            guard replacements.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
            guard let saved = replacements.first else { return nil }
            guard saved.originalContent == job.replacing?.content, saved.originalNativeVersion == job.nativeReplacingVersion else { throw CloudConnection.failure("cloud_undo_changed") }
            upload = saved.upload; uploads = PendingCloudReplacement.folder(saved, root: container.appendingPathComponent("replacement")).appendingPathComponent("upload")
        } else {
            uploads = container.appendingPathComponent("upload")
            let saved = try PendingCloudUpload.pending(root: uploads)
            guard saved.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
            guard let first = saved.first else { return nil }; upload = first
        }
        guard upload.endpoint == job.endpoint, upload.account == job.account,
              upload.nativeTreePublication == job.nativeTreePublication, upload.providerTreePublication == job.providerTreePublication,
              upload.name == (job.replacing == nil ? job.privateUploadName : job.name), upload.parentPath == job.parentPath,
              upload.moveIntent == nil else { throw CloudConnection.failure("cloud_undo_changed") }
        return try PendingCloudUpload.treeProgressSnapshot(upload, root: uploads)
    }
    static func prepare(_ item: OneDriveItem, source: any CommanderOnlineClient,
                        target: any CommanderOnlineClient, parent: String?, name: String,
                        sourceLocation: String, destinationLocation: String, replacing: OneDriveItem? = nil,
                        move: Bool = true, legacyNativeCopyProtocol: Bool = false, root: URL = directory) async throws -> Job {
        guard OneDriveClient.validName(name) else { throw CloudConnection.failure("cloud_undo_changed") }
        let sourceAccount = try await source.accountIdentity(), targetAccount = try await target.accountIdentity()
        let current = try await source.metadata(item.id)
        guard current.name == item.name, current.isFolder == item.isFolder else { throw CloudConnection.failure("cloud_undo_changed") }
        if move, CommanderProviderSourceIdentity.supported(source) != nil {
            guard current.providerID == item.providerID else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        if move, current.isFolder, let replacing, replacing.isFolder,
           current.eTag == item.eTag, source.clientID == target.clientID, sourceAccount == targetAccount,
           let drive = source as? CloudFileClient, drive.profile.kind == "drive",
           let targetDrive = target as? CloudFileClient,
           let sourcePath = try drive.persistentPath(current.id), let targetPath = try targetDrive.persistentPath(parent),
           (sourcePath as NSString).deletingLastPathComponent != targetPath {
            try await target.validateDestination(parent, excluding: current.id)
            let sourceIntent = try await drive.prepareGoogleNativeRelocation(item, to: name,
                parentPath: targetPath, expectedParentID: nil)
            let previous = try await targetDrive.prepareGoogleDirectoryRecoveryDelete(replacing)
            return try prepareGoogleRelocation(sourceIntent, displacing: previous, sourceLocation: sourceLocation,
                                               destinationLocation: destinationLocation, root: root)
        }
        let atomic: Bool
        if !legacyNativeCopyProtocol, move, (current.isFolder ? current.file == nil : current.file != nil), source is OneDriveClient, target is OneDriveClient,
           source.clientID == target.clientID, sourceAccount == targetAccount,
           current.remoteItem == nil, current.deleted == nil, current.root == nil,
           let drive = current.parentReference?.driveId {
            atomic = try await target.metadata(parent).parentReference?.driveId == drive
        } else { atomic = false }
        let id = UUID()
        let privateName = ".OpenCommander-Cross-" + id.uuidString
        guard !(try await target.children(of: parent)).contains(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(privateName) }) else { throw CloudConnection.failure("cloud_undo_changed") }
        let providerTree = current.isFolder && CommanderProviderSourceIdentity.supported(target) != nil &&
            (!move || CommanderProviderSourceIdentity.supported(source) != nil || source is OneDriveClient)
        let readOnlyTreeCopy = !move && current.isFolder && (target is OneDriveClient || providerTree)
        let exportSource = (source as? CloudFileClient)?.isGoogleNativeDocument(current) == true
        if exportSource {
            guard current.providerID == item.providerID, current.eTag == item.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
            if move {
                guard source.clientID != target.clientID, target is OneDriveClient || CommanderProviderSourceIdentity.supported(target) != nil else {
                    throw CloudConnection.failure("cloud_invalid")
                }
            }
        }
        let version: [String: String]
        if atomic {
            guard let tag = current.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
            version = [current.id: tag]
        } else if readOnlyTreeCopy || exportSource { version = try await CommanderReadOnlySnapshot.capture(item, client: source) }
        else { version = try await source.remoteSnapshot(item) }
        if exportSource {
            guard let tag = current.eTag,
                  try version == ["": CommanderReadOnlySnapshot.entryVersion(current, revision: tag, providerID: current.providerID)] else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        var job = Job(id: id, sourceEndpoint: source.clientID, sourceAccount: sourceAccount,
            sourceID: item.id, sourcePath: try await source.durablePath(item.id), sourceName: item.name,
            version: version, endpoint: target.clientID, account: targetAccount,
            parent: parent, parentPath: try await target.durablePath(parent), name: name,
            sourceLocation: sourceLocation, destinationLocation: destinationLocation, privateUploadName: privateName)
        job.singleFile = !current.isFolder
        if let providerID = current.providerID, !providerID.isEmpty, providerID == item.providerID {
            job.sourceSelectionProviderID = providerID
        }
        if move, !exportSource, let cloud = CommanderProviderSourceIdentity.supported(source) {
            // Save original object IDs before downloading or publishing. A
            // late same-byte substitute must not become the source to retain.
            job.providerSource = try await CommanderProviderSourceIdentity.capture(current, client: cloud)
        }
        if atomic {
            job.nativeAtomicMoveVersion = current.isFolder ? 1 : 2; job.nativeAtomicDrive = current.parentReference?.driveId
        }
        if !atomic, move, current.isFolder, providerTree || target is OneDriveClient, let native = source as? OneDriveClient {
            guard current.remoteItem == nil, current.deleted == nil, current.root == nil,
                  let drive = current.parentReference?.driveId, OneDriveStorageResolver.validID(drive),
                  version[current.id] == current.eTag, try await native.remoteSnapshot(current) == version else { throw CloudConnection.failure("cloud_undo_changed") }
            job.nativeSource = .init(drive: drive, versions: version)
            if target is OneDriveClient { job.nativeNativeMoveQueueVersion = 1 }
            else { job.nativeProviderMoveQueueVersion = 1 }
        }
        if (current.isFolder && (target is OneDriveClient || providerTree)) || atomic {
            if current.isFolder {
                if target is OneDriveClient { job.nativeTreePublication = 1 }
                else { job.providerTreePublication = 1 }
            }
            // Resolve aliases in actual provider namespaces before publishing
            // into a folder that could itself be part of the source tree.
            guard let sourcePath = job.sourcePath, let parentPath = job.parentPath else { throw CloudConnection.failure("cloud_invalid") }
            let sourceRelative = String(sourcePath.drop(while: { $0 == "/" }))
            let targetRelative = String((parentPath as NSString).appendingPathComponent(name).drop(while: { $0 == "/" }))
            let sourceStorage: CloudStorageRoot?
            if let native = source as? OneDriveClient { sourceStorage = try await native.storageEntry(sourceRelative) }
            else if let cloud = source as? CloudFileClient, ["drive", "onedrive", "dropbox"].contains(cloud.profile.kind) {
                sourceStorage = try await cloud.storageEntry(sourceRelative)
            } else { sourceStorage = nil }
            job.nativeSourceStorage = sourceStorage
            if move, job.providerSource != nil, let cloud = CommanderProviderSourceIdentity.supported(source), sourceStorage != nil {
                let parentRelative = String((sourcePath as NSString).deletingLastPathComponent.drop(while: { $0 == "/" }))
                job.nativeSourceParentStorage = try await cloud.storageEntry(parentRelative)
                if target is OneDriveClient { job.nativeMoveQueueVersion = 1 }
                else { job.providerMoveQueueVersion = 1 }
            }
            if job.nativeProviderMoveQueueVersion == 1 || job.nativeNativeMoveQueueVersion == 1 || atomic, let native = source as? OneDriveClient {
                let relative = String((sourcePath as NSString).deletingLastPathComponent.drop(while: { $0 == "/" }))
                job.nativeSourceParentStorage = try await native.storageEntry(relative)
            }
            if let sourceStorage {
                let targetStorage: CloudStorageRoot
                if let native = target as? OneDriveClient { targetStorage = try await native.storageEntry(targetRelative) }
                else if let cloud = CommanderProviderSourceIdentity.supported(target) { targetStorage = try await cloud.storageEntry(targetRelative) }
                else { throw CloudConnection.failure("cloud_invalid") }
                let sameObjectCaseRename = atomic && replacing == nil && current.name != name &&
                    OneDriveConflictNames.key(current.name) == OneDriveConflictNames.key(name) &&
                    sourceStorage.entryProviderID == current.id && targetStorage.entryProviderID == current.id &&
                    sourceStorage.entryParentProviderID != nil &&
                    sourceStorage.entryParentProviderID == targetStorage.entryParentProviderID
                for from in try sourceStorage.scopes(relative: "") {
                    for to in try targetStorage.scopes(relative: "") where from.namespace == to.namespace {
                        let ancestor = from.components.map(OneDriveConflictNames.key), child = to.components.map(OneDriveConflictNames.key)
                        guard !child.starts(with: ancestor) || (sameObjectCaseRename && child == ancestor) else { throw CloudConnection.failure("cloud_invalid") }
                        if replacing != nil { guard !ancestor.starts(with: child) else { throw CloudConnection.failure("cloud_invalid") } }
                    }
                }
            }
        }
        if !move {
            guard !current.isFolder || readOnlyTreeCopy else { throw CloudConnection.failure("cloud_invalid") }
            job.copyOnly = true; job.copySourceLeafOnly = !current.isFolder || readOnlyTreeCopy
            job.copyVersionFormat = readOnlyTreeCopy || exportSource ? 1 : nil
        }
        if exportSource {
            guard let cloud = source as? CloudFileClient, let path = job.sourcePath else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            let parent = try await googleExportParent(path, client: cloud, account: sourceAccount)
            let revision = try await cloud.observeGoogleNativeDocument(current)
            guard revision.parents.first?.id == parent.directoryProviderID else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            job.nativeSourceStorage = parent
            job.googleNativeExportRevision = revision
            job.copyVersionFormat = 1
            if move { job.googleNativeMoveVersion = 1 }
        }
        let same = job.sourceEndpoint == job.endpoint && job.sourceAccount == job.account
        guard !same || !move || replacing != nil || atomic else { throw CloudConnection.failure("cloud_undo_changed") }
        if same { try await target.validateDestination(parent, excluding: item.id) }
        if let replacing {
            guard replacing.name == name, let tag = replacing.eTag,
                  !same || replacing.id != item.id,
                  try await target.metadata(replacing.id).eTag == tag,
                  try await target.children(of: parent).contains(where: { $0.id == replacing.id }) else { throw CloudConnection.failure("cloud_undo_changed") }
            if job.nativeTreePublication == 1 && !atomic {
                let versions = try await target.remoteSnapshot(replacing)
                guard versions[replacing.id] == tag else { throw CloudConnection.failure("cloud_undo_changed") }
                job.nativeReplacingVersion = versions
            }
            if job.providerTreePublication == 1, let cloud = CommanderProviderSourceIdentity.supported(target) {
                job.providerReplacingProof = try await CommanderProviderSourceIdentity.capture(replacing, client: cloud, stable: true)
            }
            let content: [String: String]
            if atomic && replacing.isFolder { content = ["": "directory"] }
            else if atomic && !current.isFolder {
                guard replacing.file != nil else { throw CloudConnection.failure("cloud_undo_changed") }
                content = ["": "file"]
            } else { content = try await CommanderOnlineTools.contentSnapshot(target, item: replacing) }
            if let versions = job.nativeReplacingVersion {
                guard try await target.remoteSnapshot(replacing) == versions else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            job.replacing = try PersistentOnlineUndo.object(target, item: replacing, content: content)
            job.replacingTag = tag
        }
        if atomic { job.nativeTreePublication = nil; job.nativeNativeMoveQueueVersion = nil; job.nativeSource = nil }
        let container = folder(job, root: root)
        guard try await source.accountIdentity() == job.sourceAccount, try await target.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_account") }
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try CommanderPrivateStore(container).write(JSONEncoder().encode(job), name: "job.json", maximum: 32 * 1024 * 1024)
        return job
    }
    static func resume(_ job: Job, source: any CommanderOnlineClient, target: any CommanderOnlineClient,
                       root: URL = directory, validateDestination: @escaping () async throws -> Void = {},
                       checkpoint: (@MainActor (String) -> Void)? = nil,
                       treeProgress: @escaping (PendingCloudUpload.TreeProgress) -> Void = { _ in }) async throws -> CloudUndoPayload {
        guard active.insert(job.id).inserted else { throw CloudConnection.failure("cloud_undo_changed") }
        defer { active.remove(job.id) }
        guard source.clientID == job.sourceEndpoint, target.clientID == job.endpoint,
              try await source.accountIdentity() == job.sourceAccount,
              try await target.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_account") }
        if job.googleNativeRelocation != nil {
            guard let google = target as? CloudFileClient,
                  let undo = try await runGoogleRelocation(job, client: google, root: root,
                                                           allowMutation: true, authority: validateDestination) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            return undo
        }
        if job.relocationTarget != nil {
            guard let provider = target as? CloudFileClient,
                  let undo = try await runProviderRelocation(job, client: provider, root: root, allowMutation: true,
                                                           authority: validateDestination) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            return undo
        }
        if job.nativeAtomicMoveVersion != nil {
            guard let native = target as? OneDriveClient, source.clientID == target.clientID,
                  let result = try await PendingNativeAtomicMove.run(job, client: native, root: root, allowMutation: true, authority: validateDestination) else { throw CloudConnection.failure("cloud_undo_changed") }
            return result
        }
        if let format = job.nativeTreePublication {
            guard format == 1, job.singleFile == false, target is OneDriveClient,
                  job.privateUploadName == ".OpenCommander-Cross-" + job.id.uuidString else { throw CloudConnection.failure("cloud_undo_changed") }
            if let previous = job.replacing {
                guard let versions = job.nativeReplacingVersion, versions[previous.id] == job.replacingTag else { throw CloudConnection.failure("cloud_undo_changed") }
            } else { guard job.nativeReplacingVersion == nil else { throw CloudConnection.failure("cloud_undo_changed") } }
        } else {
            guard job.nativeReplacingVersion == nil else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        if let format = job.providerTreePublication {
            guard format == 1, job.singleFile == false, job.nativeTreePublication == nil,
                  job.copyOnly == true || job.providerMoveQueueVersion == 1 || job.nativeProviderMoveQueueVersion == 1,
                  CommanderProviderSourceIdentity.supported(target) != nil,
                  (job.replacing == nil) == (job.providerReplacingProof == nil) else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        if let format = job.copyVersionFormat {
            let tree = job.singleFile == false && (job.nativeTreePublication == 1 || job.providerTreePublication == 1)
            let export = job.isGoogleNativeExport && (source as? CloudFileClient)?.profile.kind == "drive" &&
                job.nativeSourceStorage?.directoryProviderID != nil && job.sourcePath != nil
            guard format == 1, export || (job.copyOnly == true && tree) else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        if job.googleNativeMoveVersion != nil {
            guard job.googleNativeMoveVersion == 1, job.isGoogleNativeExport, job.copyOnly != true,
                  job.googleNativeExportRevision != nil, job.sourceEndpoint != job.endpoint,
                  job.providerSource == nil else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        if let revision = job.googleNativeExportRevision {
            guard job.isGoogleNativeExport, !revision.labels.trashed,
                  revision.parents.first?.id == job.nativeSourceStorage?.directoryProviderID,
                  job.sourceName.hasPrefix(revision.title + ".") else { throw CloudConnection.failure("cloud_undo_changed") }
            try revision.validate(id: revision.id)
        }
        if let format = job.nativeMoveQueueVersion {
            guard format == 1, job.copyOnly != true, job.singleFile == false, job.nativeTreePublication == 1,
                  job.copyVersionFormat == nil, job.providerSource != nil, job.nativeSourceParentStorage != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        if let format = job.providerMoveQueueVersion {
            guard format == 1, job.nativeMoveQueueVersion == nil, job.copyOnly != true, job.singleFile == false,
                  job.providerTreePublication == 1, job.nativeTreePublication == nil,
                  job.copyVersionFormat == nil, job.providerSource != nil, job.nativeSourceParentStorage != nil,
                  CommanderProviderSourceIdentity.supported(source) != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        if let format = job.nativeNativeMoveQueueVersion {
            guard format == 1, job.nativeMoveQueueVersion == nil, job.providerMoveQueueVersion == nil, job.nativeProviderMoveQueueVersion == nil,
                  job.nativeTreePublication == 1, job.providerTreePublication == nil, job.copyOnly != true,
                  job.copyVersionFormat == nil, job.singleFile == false, job.providerSource == nil,
                  source is OneDriveClient, target is OneDriveClient, let proof = job.nativeSource,
                  proof.version == 1, proof.versions == job.version, proof.versions[job.sourceID] != nil,
                  OneDriveStorageResolver.validID(proof.drive), job.nativeSourceParentStorage != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        if let format = job.nativeProviderMoveQueueVersion {
            guard format == 1, job.nativeMoveQueueVersion == nil, job.providerMoveQueueVersion == nil,
                  job.providerTreePublication == 1, job.nativeTreePublication == nil, job.copyOnly != true,
                  job.copyVersionFormat == nil, job.singleFile == false, job.providerSource == nil,
                  source is OneDriveClient, let proof = job.nativeSource, proof.version == 1,
                  proof.versions == job.version, proof.versions[job.sourceID] != nil,
                  OneDriveStorageResolver.validID(proof.drive), job.nativeSourceParentStorage != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        } else if job.nativeNativeMoveQueueVersion == nil { guard job.nativeSource == nil else { throw CloudConnection.failure("cloud_undo_changed") } }
        let container = folder(job, root: root)
        let movesRoot = container.appendingPathComponent("move"), uploadsRoot = container.appendingPathComponent("upload")
        let moves = try PendingOnlineMove.pending(root: movesRoot)
        guard moves.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        if let move = moves.first {
            guard job.copyOnly != true, move.endpoint == job.sourceEndpoint, move.account == job.sourceAccount,
                  move.source.name == job.sourceName, move.uploaded?.endpoint == job.endpoint,
                  move.uploaded?.account == job.account, move.destinationLocation == job.destinationLocation,
                  job.sourcePath.map({ move.source.path == $0 }) ?? (move.source.id == job.sourceID),
                  job.providerSource == nil ? (job.singleFile == true || CommanderProviderSourceIdentity.supported(source) == nil) : move.providerSource == job.providerSource else { throw CloudConnection.failure("cloud_undo_changed") }
            if job.nativeNativeMoveQueueVersion == 1 {
                guard let uploaded = move.uploaded else { throw CloudConnection.failure("cloud_undo_changed") }
                try validateNativeSourcePublication(job, uploaded: uploaded, root: root)
            }
            if job.providerMoveQueueVersion == 1 || job.nativeProviderMoveQueueVersion == 1 {
                guard let uploaded = move.uploaded else { throw CloudConnection.failure("cloud_undo_changed") }
                try validateProviderMovePublication(job, uploaded: uploaded, root: root)
            }
            if job.nativeProviderMoveQueueVersion == 1 || job.nativeNativeMoveQueueVersion == 1 {
                guard let native = move.nativeSource, native.versions == job.version, native.drive == job.nativeSource?.drive,
                      move.source.id == job.sourceID, move.source.content == (try nativeMoveContent(job, root: root)),
                      move.providerSource == nil else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            checkpoint?("source-verifying")
            try Task.checkCancellation()
            let retainedUndo = try await PendingOnlineMove.resume(move, client: source, targetClient: target, validateAuthority: validateDestination)
            checkpoint?("source-retained"); return retainedUndo
        }
        if job.copyOnly == true || job.googleNativeMoveVersion == 1 {
            guard moves.isEmpty, job.singleFile == true || job.copyVersionFormat == 1,
                  job.privateUploadName == ".OpenCommander-Cross-" + job.id.uuidString else { throw CloudConnection.failure("cloud_undo_changed") }
            // Once the source download is frozen, subsequent source edits must
            // not erase ownership of an already published historical copy.
            func frozenPayload(expected: [String: String]? = nil) async throws -> URL? {
                let downloadsRoot = container.appendingPathComponent("download")
                let downloads = try PendingCloudDownload.pending(root: downloadsRoot)
                guard downloads.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
                guard let saved = downloads.first else { return nil }
                guard saved.endpoint == job.sourceEndpoint, saved.account == job.sourceAccount,
                      saved.version == job.version, saved.name == job.sourceName,
                      saved.copyVersionFormat == job.copyVersionFormat,
                      saved.directory == container.appendingPathComponent("stage").path,
                      saved.itemPath == job.sourcePath else { throw CloudConnection.failure("cloud_undo_changed") }
                guard let content = saved.content else { return nil }
                guard expected == nil || expected == content else { throw CloudConnection.failure("cloud_undo_changed") }
                let payload = PendingCloudDownload.folder(saved, root: downloadsRoot).appendingPathComponent("payload")
                guard try await RemoteContent.snapshotAsync(payload) == content else { throw CloudConnection.failure("cloud_undo_changed") }
                return payload
            }
            var parent = job.parent
            if let id = parent { parent = try await target.restoreReference(id, path: job.parentPath).id }
            else if job.nativeTreePublication == 1 { parent = try await target.metadata(nil).id }
            if job.replacing != nil {
                let replacements = try PendingCloudReplacement.pending(root: container.appendingPathComponent("replacement"))
                guard replacements.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
                if let saved = replacements.first {
                    guard try await frozenPayload(expected: saved.upload.content) != nil else { throw CloudConnection.failure("cloud_undo_changed") }
                    return try await resumeReplacement(job, item: nil, source: source, target: target, parent: parent, root: root,
                        validateDestination: validateDestination, checkpoint: checkpoint, treeProgress: treeProgress)
                }
            } else {
                let uploads = try PendingCloudUpload.pending(root: uploadsRoot)
                guard uploads.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
                if let saved = uploads.first {
                    guard saved.endpoint == job.endpoint, saved.account == job.account, saved.name == job.privateUploadName,
                          saved.parentPath == job.parentPath else { throw CloudConnection.failure("cloud_undo_changed") }
                    guard try await frozenPayload(expected: saved.content) != nil else { throw CloudConnection.failure("cloud_undo_changed") }
                    let receipt = try await publish(job, upload: saved, target: target, parent: parent, root: root, validateAuthority: validateDestination, treeProgress: treeProgress)
                    return try await finishGoogleOrCopy(job, uploaded: receipt, source: source, target: target, root: root, validateAuthority: validateDestination, checkpoint: checkpoint)
                }
            }
            if let payload = try await frozenPayload() {
                if job.replacing != nil {
                    return try await resumeReplacement(job, item: nil, source: source, target: target, parent: parent, root: root,
                        validateDestination: validateDestination, frozenPayload: payload, checkpoint: checkpoint, treeProgress: treeProgress)
                }
                let stage = container.appendingPathComponent("stage")
                _ = try CommanderPrivateStore(stage)
                let named = stage.appendingPathComponent(job.privateUploadName!)
                if FileManager.default.fileExists(atPath: named.path) { try FileManager.default.removeItem(at: named) }
                try await FileOperationCancellation.copyAsync(payload, named)
                if job.googleNativeMoveVersion == 1 {
                    try await verifyGoogleExportSource(job, source: source, frozen: payload)
                }
                let upload = try await PendingCloudUpload.prepare(named, source: job.sourceLocation, client: target,
                    parent: parent, account: job.account, nativeTreePublication: job.nativeTreePublication == 1, providerTreePublication: job.providerTreePublication == 1, root: uploadsRoot)
                let receipt = try await publish(job, upload: upload, target: target, parent: parent, root: root, validateAuthority: validateDestination, treeProgress: treeProgress)
                return try await finishGoogleOrCopy(job, uploaded: receipt, source: source, target: target, root: root, validateAuthority: validateDestination, checkpoint: checkpoint)
            }
        }
        let item = try await source.restoreReference(job.sourceID, path: job.sourcePath)
        if job.isGoogleNativeExport {
            try await verifyGoogleExportSource(job, source: source, item: item)
        }
        if job.copyOnly != true, job.googleNativeMoveVersion == nil, let cloud = CommanderProviderSourceIdentity.supported(source) {
            if let proof = job.providerSource {
                _ = try await CommanderProviderSourceIdentity.verify(proof, item: item, client: cloud, originalVersion: true)
            } else { guard !item.isFolder else { throw CloudConnection.failure("cloud_undo_changed") } }
        } else { guard job.providerSource == nil else { throw CloudConnection.failure("cloud_undo_changed") } }
        let sourceVersion: [String: String]
        if job.copyVersionFormat == 1 { sourceVersion = try await CommanderReadOnlySnapshot.capture(item, client: source) }
        else { sourceVersion = try await source.remoteSnapshot(item) }
        guard item.name == job.sourceName, sourceVersion == job.version else { throw CloudConnection.failure("cloud_undo_changed") }
        var parent = job.parent
        if let id = parent { parent = try await target.restoreReference(id, path: job.parentPath).id }
            else if job.nativeTreePublication == 1 { parent = try await target.metadata(nil).id }
        if job.replacing != nil { return try await resumeReplacement(job, item: item, source: source, target: target, parent: parent, root: root, validateDestination: validateDestination, checkpoint: checkpoint, treeProgress: treeProgress) }
        let uploadName = job.privateUploadName ?? job.name
        guard job.privateUploadName == nil || uploadName == ".OpenCommander-Cross-" + job.id.uuidString else { throw CloudConnection.failure("cloud_undo_changed") }
        let uploads = try PendingCloudUpload.pending(root: uploadsRoot)
        guard uploads.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        let upload: PendingCloudUpload.Job
        if let existing = uploads.first {
            guard existing.endpoint == job.endpoint, existing.account == job.account, existing.name == uploadName,
                  existing.parentPath == job.parentPath,
                  job.parentPath != nil || existing.parent == job.parent else { throw CloudConnection.failure("cloud_undo_changed") }
            upload = existing
        } else {
            let stage = container.appendingPathComponent("stage", isDirectory: true)
            _ = try CommanderPrivateStore(stage)
            let downloadsRoot = container.appendingPathComponent("download")
            let downloads = try PendingCloudDownload.pending(root: downloadsRoot)
            guard downloads.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
            let download: PendingCloudDownload.Job
            if let existing = downloads.first { download = existing }
            else { download = try await PendingCloudDownload.prepare(item, client: source, destination: stage, root: downloadsRoot, readOnlyCopy: job.copyVersionFormat == 1) }
            guard download.endpoint == job.sourceEndpoint, download.account == job.sourceAccount,
                  download.version == job.version, download.directory == stage.path,
                  download.copyVersionFormat == job.copyVersionFormat else { throw CloudConnection.failure("cloud_undo_changed") }
            let payload = try await PendingCloudDownload.resume(download, client: source, root: downloadsRoot)
            checkpoint?("download-frozen"); await Task.yield(); try Task.checkCancellation()
            let named = stage.appendingPathComponent(uploadName)
            // Only discard our private uncommitted staging, never a remote item.
            if FileManager.default.fileExists(atPath: named.path) { try FileManager.default.removeItem(at: named) }
            try await FileOperationCancellation.copyAsync(payload, named)
            if job.googleNativeMoveVersion == 1 {
                try await verifyGoogleExportSource(job, source: source, frozen: payload)
            }
            upload = try await PendingCloudUpload.prepare(named, source: job.sourceLocation, client: target,
                parent: parent, account: job.account, nativeTreePublication: job.nativeTreePublication == 1, providerTreePublication: job.providerTreePublication == 1, root: uploadsRoot)
        }
        let receipt: CloudUndoPayload
        if job.privateUploadName != nil {
            receipt = try await publish(job, upload: upload, target: target, parent: parent, root: root, validateAuthority: validateDestination, treeProgress: treeProgress)
        } else {
            // Legacy final-name uploads have no private nonce: never infer ownership.
            guard let verified = try await PendingCloudUpload.resume(upload, client: target, root: uploadsRoot) else { throw CloudConnection.failure("cloud_undo_changed") }
            receipt = verified
        }
        if job.copyOnly == true || job.googleNativeMoveVersion == 1 {
            return try await finishGoogleOrCopy(job, uploaded: receipt, source: source, target: target, root: root, validateAuthority: validateDestination, checkpoint: checkpoint)
        }
        checkpoint?("source-verifying")
        try await validateSourceBeforeRetention(job, item: item, source: source, stagedContent: upload.content)
        let move = try await PendingOnlineMove.prepare(source, item: item, content: upload.content, uploaded: receipt,
            sourceLocation: job.sourceLocation, destinationLocation: job.destinationLocation, root: movesRoot, expectedProviderSource: job.providerSource)
        let retainedUndo = try await PendingOnlineMove.resume(move, client: source, targetClient: target, validateAuthority: validateDestination)
        checkpoint?("source-retained"); return retainedUndo
    }
    private static func resumeReplacement(_ job: Job, item: OneDriveItem?, source: any CommanderOnlineClient,
                                          target: any CommanderOnlineClient, parent: String?, root: URL,
                                          validateDestination: @escaping () async throws -> Void, frozenPayload: URL? = nil,
                                          checkpoint: (@MainActor (String) -> Void)? = nil,
                                          treeProgress: @escaping (PendingCloudUpload.TreeProgress) -> Void = { _ in }) async throws -> CloudUndoPayload {
        guard let proof = job.replacing, let tag = job.replacingTag else { throw CloudConnection.failure("cloud_undo_changed") }
        let container = folder(job, root: root), replacementsRoot = container.appendingPathComponent("replacement")
        let jobs = try PendingCloudReplacement.pending(root: replacementsRoot)
        guard jobs.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        let replacement: PendingCloudReplacement.Job
        if let saved = jobs.first {
            guard saved.upload.endpoint == job.endpoint, saved.upload.account == job.account,
                  saved.upload.name == job.name, saved.originalContent == proof.content,
                  saved.originalPath == proof.path, saved.originalTag == tag, saved.originalProviderID == proof.providerID,
                  saved.upload.parentPath == job.parentPath,
                  job.parentPath != nil || saved.upload.parent == job.parent,
                  saved.upload.nativeTreePublication == job.nativeTreePublication,
                  saved.upload.providerTreePublication == job.providerTreePublication, saved.originalProviderTree == job.providerReplacingProof,
                  job.nativeTreePublication != 1 || saved.originalNativeVersion == job.nativeReplacingVersion,
                  saved.moveIntent == nil else { throw CloudConnection.failure("cloud_undo_changed") }
            replacement = saved
        } else {
            let existing = try await target.restoreReference(proof.id, path: proof.path)
            try CommanderProviderObjectID.verify(proof.providerID, item: existing, client: target)
            guard existing.name == proof.name, existing.eTag == tag,
                  try await CommanderOnlineTools.contentSnapshot(target, item: existing) == proof.content else { throw CloudConnection.failure("cloud_undo_changed") }
            if let versions = job.nativeReplacingVersion {
                guard try await target.remoteSnapshot(existing) == versions else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            let stage = container.appendingPathComponent("stage", isDirectory: true)
            _ = try CommanderPrivateStore(stage)
            let payload: URL
            if let frozenPayload { payload = frozenPayload }
            else {
                guard let item else { throw CloudConnection.failure("cloud_undo_changed") }
                let downloadsRoot = container.appendingPathComponent("download")
                let downloads = try PendingCloudDownload.pending(root: downloadsRoot)
                guard downloads.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
                let download: PendingCloudDownload.Job
                if let saved = downloads.first { download = saved }
                else { download = try await PendingCloudDownload.prepare(item, client: source, destination: stage, root: downloadsRoot, readOnlyCopy: job.copyVersionFormat == 1) }
                guard download.endpoint == job.sourceEndpoint, download.account == job.sourceAccount,
                      download.version == job.version, download.directory == stage.path,
                      download.copyVersionFormat == job.copyVersionFormat else { throw CloudConnection.failure("cloud_undo_changed") }
                payload = try await PendingCloudDownload.resume(download, client: source, root: downloadsRoot)
                checkpoint?("download-frozen"); await Task.yield(); try Task.checkCancellation()
            }
            let named = stage.appendingPathComponent(job.name)
            if FileManager.default.fileExists(atPath: named.path) { try FileManager.default.removeItem(at: named) }
            try await FileOperationCancellation.copyAsync(payload, named)
            if job.googleNativeMoveVersion == 1 {
                try await verifyGoogleExportSource(job, source: source, frozen: payload)
            }
            replacement = try await PendingCloudReplacement.prepare(named, sourceLocation: job.sourceLocation,
                existing: existing, client: target, parent: parent, nativeTreePublication: job.nativeTreePublication == 1,
                providerTreePublication: job.providerTreePublication == 1, expectedProviderOriginal: job.providerReplacingProof, root: replacementsRoot)
            guard job.nativeTreePublication != 1 || replacement.originalNativeVersion == job.nativeReplacingVersion else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        let result = try await PendingCloudReplacement.resume(replacement, client: target, root: replacementsRoot, validateAuthority: validateDestination, treeProgress: treeProgress)
        let replacementUndo: CloudUndoPayload
        if job.providerTreePublication == 1 {
            guard let saved = try PendingCloudReplacement.providerCompletion(replacement, root: replacementsRoot) else { throw CloudConnection.failure("cloud_undo_changed") }
            replacementUndo = saved
        } else { replacementUndo = try PersistentOnlineUndo.replacement(target, record: result, account: job.account) }
        if job.copyOnly == true || job.googleNativeMoveVersion == 1 {
            return try await finishGoogleOrCopy(job, uploaded: replacementUndo, source: source, target: target, root: root, validateAuthority: validateDestination, checkpoint: checkpoint)
        }
        guard let item else { throw CloudConnection.failure("cloud_undo_changed") }
        checkpoint?("source-verifying")
        try await validateSourceBeforeRetention(job, item: item, source: source, stagedContent: replacement.upload.content)
        let undo = replacementUndo
        let move = try await PendingOnlineMove.prepare(source, item: item, content: replacement.upload.content, uploaded: undo,
            sourceLocation: job.sourceLocation, destinationLocation: job.destinationLocation, root: container.appendingPathComponent("move"), expectedProviderSource: job.providerSource)
        let retainedUndo = try await PendingOnlineMove.resume(move, client: source, targetClient: target, validateAuthority: validateDestination)
        checkpoint?("source-retained"); return retainedUndo
    }
    @discardableResult
    private static func verifyGoogleExportSource(_ job: Job, source: any CommanderOnlineClient,
                                                 item: OneDriveItem? = nil, frozen: URL? = nil) async throws -> GoogleNativeDocumentRevision? {
        let failure = CloudConnection.failure("cloud_undo_changed")
        guard let google = source as? CloudFileClient, let path = job.sourcePath,
              let captured = job.nativeSourceStorage,
              try await googleExportParent(path, client: google, account: job.sourceAccount) == captured else { throw failure }
        let current: OneDriveItem
        if let item { current = item }
        else { current = try await source.restoreReference(job.sourceID, path: path) }
        guard google.isGoogleNativeDocument(current) else { throw failure }
        guard let original = job.googleNativeExportRevision else { return nil }
        guard current.providerID == original.id else { throw failure }
        let observed = try await google.observeGoogleNativeDocument(current)
        if original.matchesServerRevision(observed) { return observed }
        guard job.googleNativeMoveVersion == 1, original.sameExportMetadata(as: observed) else { throw failure }
        // Before freezing, the original listing and native file metadata still
        // bind the author's selection. A frozen export additionally needs a
        // byte-level comparison before we can act on a newer server version.
        guard let frozen else { return observed }
        try await verifyGoogleExportBytes(google, item: current, frozen: frozen)
        let confirmed = try await google.observeGoogleNativeDocument(current)
        guard original.sameExportMetadata(as: confirmed), try await google.accountIdentity() == job.sourceAccount else { throw failure }
        return confirmed
    }
    private static func verifyGoogleExportBytes(_ google: CloudFileClient, item: OneDriveItem, frozen: URL) async throws {
        let failure = CloudConnection.failure("cloud_undo_changed")
        let fresh = try await google.download(item)
        let temporary = fresh.deletingLastPathComponent()
        let prefix = "OpenCommander-Remote-"
        guard temporary.deletingLastPathComponent().path == FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path,
              temporary.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(temporary.lastPathComponent.dropFirst(prefix.count))) != nil else { throw failure }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let exportExtension = (item.name as NSString).pathExtension.lowercased()
        if ["docx", "xlsx", "pptx", "odt", "ods", "odp", "odg"].contains(exportExtension) {
            let worker = Task.detached { () throws -> Bool in
                let limit: UInt64 = 256 * 1024 * 1024
                let old = try CommanderNativeArchive.zipContentProof(frozen, maximumBytes: limit, checkCancellation: Task.checkCancellation)
                let new = try CommanderNativeArchive.zipContentProof(fresh, maximumBytes: limit, checkCancellation: Task.checkCancellation)
                return old == new
            }
            guard try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() }) else { throw failure }
        } else {
            guard try await RemoteContent.snapshotAsync(frozen) == RemoteContent.snapshotAsync(fresh) else { throw failure }
        }
    }
    private static func finishGoogleOrCopy(_ job: Job, uploaded: CloudUndoPayload, source: any CommanderOnlineClient,
                                           target: any CommanderOnlineClient, root: URL,
                                           validateAuthority: () async throws -> Void,
                                           checkpoint: ((String) -> Void)?) async throws -> CloudUndoPayload {
        if job.copyOnly == true {
            checkpoint?("copy-published")
            return uploaded
        }
        checkpoint?("source-verifying")
        try Task.checkCancellation()
        guard let result = try await googleMoveReceipt(job, uploaded: uploaded, source: source, target: target, root: root,
                                                      mayMutate: true, validateAuthority: validateAuthority) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        checkpoint?("source-retained")
        return result
    }
    static func googleMoveReceipt(_ job: Job, uploaded: CloudUndoPayload, source: any CommanderOnlineClient,
                                           target: any CommanderOnlineClient, root: URL,
                                  mayMutate: Bool, validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        let failure = CloudConnection.failure("cloud_undo_changed")
        guard job.googleNativeMoveVersion == 1, job.isGoogleNativeExport, job.copyOnly != true,
              let google = source as? CloudFileClient, google.clientID == job.sourceEndpoint,
              let original = job.googleNativeExportRevision, let path = job.sourcePath,
              uploaded.endpoint == job.endpoint, uploaded.account == job.account, uploaded.current.name == job.name else { throw failure }
        func intent(_ revision: GoogleNativeDocumentRevision) -> CloudFileClient.GoogleNativeRetention {
            .init(nonce: job.id, account: job.sourceAccount, path: path, original: revision)
        }
        func verifiedFrozenExport() async throws -> URL {
            let downloadsRoot = folder(job, root: root).appendingPathComponent("download")
            let downloads = try PendingCloudDownload.pending(root: downloadsRoot)
            guard try hasFrozenCopy(job, root: root), downloads.count == 1, let saved = downloads.first,
                  saved.content == uploaded.current.content else { throw failure }
            let frozen = PendingCloudDownload.folder(saved, root: downloadsRoot).appendingPathComponent("payload")
            guard try await RemoteContent.snapshotAsync(frozen) == uploaded.current.content else { throw failure }
            return frozen
        }
        var retention = try await google.retainGoogleNativeDocument(intent(original), mayMutate: false)
        guard retention != nil || mayMutate else { return nil }
        let frozen = try await verifiedFrozenExport()
        if retention == nil {
            for attempt in 0..<2 {
                guard let verified = try await verifyGoogleExportSource(job, source: source, frozen: frozen),
                      try await target.accountIdentity() == uploaded.account else { throw failure }
                let published = try await target.restoreReference(uploaded.current.id, path: uploaded.current.path)
                guard published.name == uploaded.current.name,
                      try await CommanderOnlineTools.contentSnapshot(target, item: published) == uploaded.current.content else { throw failure }
                try await PersistentOnlineUndo.verifyPrevious(uploaded, client: target, current: published)
                try await validateAuthority()
                do {
                    retention = try await google.retainGoogleNativeDocument(intent(verified))
                    break
                } catch let error as NSError where attempt == 0 && error.domain == "OpenCommander.Cloud" &&
                            error.localizedDescription == "cloud_changed" {
                    // A version can advance while verifying the target. Check
                    // the nonce first, then reprove both sides before one retry.
                    if let recovered = try await google.retainGoogleNativeDocument(intent(original), mayMutate: false) {
                        retention = recovered
                        break
                    }
                }
            }
        }
        guard var retained = retention, let retainedPath = retained.current.path,
              let revisionData = retained.googleNativeDocumentRevision else { throw failure }
        // The retained ID and new name alone cannot prove which revision was
        // moved. Another editor may have changed its contents after the rename.
        let expected = try GoogleNativeDocumentRevision.decode(revisionData, id: original.id)
        let item = try await google.restoreReference(retained.current.id, path: retainedPath)
        guard google.isGoogleNativeDocument(item), item.providerID == original.id, item.name == retained.current.name else { throw failure }
        try await verifyGoogleExportBytes(google, item: item, frozen: frozen)
        let confirmed = try await google.observeGoogleNativeDocument(item)
        guard expected.matchesServerRevision(confirmed) || expected.sameExportMetadata(as: confirmed),
              try await google.accountIdentity() == job.sourceAccount else { throw failure }
        retained.googleNativeDocumentRevision = try JSONEncoder().encode(confirmed)
        try await validateAuthority()
        var restore = CloudUndoPayload.SourceRestore(endpoint: retained.endpoint, account: retained.account, recovery: retained.current,
            name: job.sourceName, parent: nil, parentPath: (path as NSString).deletingLastPathComponent)
        restore.googleNativeUndo = try JSONEncoder().encode(retained)
        return try PersistentOnlineUndo.crossMove(uploaded, source: restore)
    }
    private static func validateSourceBeforeRetention(_ job: Job, item: OneDriveItem, source: any CommanderOnlineClient,
                                                      stagedContent: [String: String]) async throws {
        try Task.checkCancellation()
        let version: [String: String]
        if job.singleFile == true, !item.isFolder, CommanderProviderSourceIdentity.supported(source) != nil {
            // For regular path-provider files the queued version is already a
            // byte manifest. PendingOnlineMove.prepare reads the source against
            // this staged manifest, so a separate byte read here is redundant.
            version = stagedContent
        } else {
            version = try await source.remoteSnapshot(item)
        }
        guard version == job.version, try await source.accountIdentity() == job.sourceAccount else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
    }
    /// Keep the typed upload capability through the outer private-to-visible
    /// rename. The inner upload receipt deliberately still names the private
    /// object; a durable outer intent bridges that rename and any lost reply.
    private static func publishNativeDirectory(_ job: Job, upload: PendingCloudUpload.Job, parent: String?, root: URL,
                                               client: OneDriveClient, validateAuthority: @escaping () async throws -> Void,
                                               treeProgress: @escaping (PendingCloudUpload.TreeProgress) -> Void) async throws -> CloudUndoPayload {
        guard job.nativeTreePublication == 1, upload.nativeTreePublication == 1,
              job.privateUploadName == upload.name, upload.name == ".OpenCommander-Cross-" + job.id.uuidString,
              upload.endpoint == job.endpoint, upload.account == job.account, upload.content[""] == "directory" else { throw CloudConnection.failure("cloud_undo_changed") }
        let container = folder(job, root: root), store = try CommanderPrivateStore(container)
        guard !FileManager.default.fileExists(atPath: container.appendingPathComponent("publication.json").path) else { throw CloudConnection.failure("cloud_undo_changed") }
        let filename = "native-publication-v1.json"
        var publication: NativePublication
        if let bytes = try store.read(filename, maximum: 32 * 1024 * 1024) {
            publication = try JSONDecoder().decode(NativePublication.self, from: bytes)
        } else {
            guard let owned = try await PendingCloudUpload.resume(upload, client: client, root: container.appendingPathComponent("upload"),
                validateAuthority: validateAuthority, treeProgress: treeProgress) else { throw CloudConnection.failure("cloud_undo_changed") }
            publication = NativePublication(jobID: job.id, uploadID: upload.id, owned: owned)
            try owned.validate()
            try store.write(JSONEncoder().encode(publication), name: filename, maximum: 32 * 1024 * 1024)
        }
        let owned = publication.owned
        try owned.validate()
        guard publication.version == 1, publication.jobID == job.id, publication.uploadID == upload.id,
              owned.endpoint == job.endpoint, owned.account == job.account, owned.kind == "remove",
              owned == CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "remove", current: owned.current),
              owned.current.name == upload.name, owned.current.parent == parent, owned.current.content == upload.content,
              let proof = owned.current.folderRetirement else { throw CloudConnection.failure("cloud_undo_changed") }
        func checked() async throws -> OneDriveItem {
            let item = try await client.metadata(owned.current.id)
            guard item.id == owned.current.id, item.isFolder, item.remoteItem == nil, item.deleted == nil, item.root == nil,
                  item.parentReference?.id == parent, item.parentReference?.driveId == proof.drive,
                  item.name == upload.name || item.name == job.name, let tag = item.eTag,
                  item.name != upload.name || tag == proof.rootVersion else { throw CloudConnection.failure("cloud_undo_changed") }
            if let done = publication.completed {
                guard item.name == job.name, done.current.folderRetirement?.rootVersion == tag else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            let versions = try await client.remoteSnapshot(item)
            guard versions[item.id] == tag,
                  try CloudUndoPayload.FolderRetirement.childDigest(versions, root: item.id) == proof.childVersionsSHA256,
                  try await CommanderOnlineTools.contentSnapshot(client, item: item) == owned.current.content,
                  try await client.remoteSnapshot(item) == versions,
                  try await client.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
            return item
        }
        var item = try await checked()
        if item.name == upload.name {
            guard !(try await client.children(of: parent)).contains(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.name) }) else { throw OneDriveFailure.nameConflict }
            try await validateAuthority(); try Task.checkCancellation()
            try await client.rename(item, to: job.name)
            item = try await checked()
        }
        guard item.name == job.name, let tag = item.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
        var object = CloudUndoPayload.Object(id: owned.current.id, name: job.name, path: owned.current.path,
            parent: owned.current.parent, parentPath: owned.current.parentPath, content: owned.current.content)
        object.folderRetirement = .init(nonce: proof.nonce, rootVersion: tag, drive: proof.drive, childVersionsSHA256: proof.childVersionsSHA256)
        let completed = CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "remove", current: object)
        try completed.validate()
        if let saved = publication.completed {
            guard saved == completed else { throw CloudConnection.failure("cloud_undo_changed") }
        } else {
            publication.completed = completed
            try store.write(JSONEncoder().encode(publication), name: filename, maximum: 32 * 1024 * 1024)
        }
        return completed
    }
    /// Read-only target commitment, including lost final rename responses.
    /// A completed native copy never re-reads or changes its frozen source.
    static func reconcileNativeTargetCommit(_ job: Job, target: OneDriveClient, root: URL = directory,
                                            validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard job.nativeTreePublication == 1, job.providerTreePublication == nil, job.singleFile == false,
              job.copyOnly == true || job.nativeMoveQueueVersion == 1 || job.nativeNativeMoveQueueVersion == 1,
              target.clientID == job.endpoint, try await target.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
        let container = folder(job, root: root), downloadsRoot = container.appendingPathComponent("download")
        let downloads = try PendingCloudDownload.pending(root: downloadsRoot)
        guard downloads.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let download = downloads.first, let content = download.content else {
            if let previous = job.replacing {
                let current = try await target.metadata(previous.id)
                guard current.name == job.name, current.eTag == job.replacingTag,
                      try await target.remoteSnapshot(current) == job.nativeReplacingVersion,
                      try await CommanderOnlineTools.contentSnapshot(target, item: current) == previous.content else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            try await validateAuthority(); return nil
        }
        guard download.endpoint == job.sourceEndpoint, download.account == job.sourceAccount, download.itemPath == job.sourcePath,
              download.version == job.version, download.name == job.sourceName, download.copyVersionFormat == job.copyVersionFormat,
              download.directory == container.appendingPathComponent("stage").path, content[""] == "directory",
              job.copyOnly == true ? (try hasFrozenCopy(job, root: root)) :
                (job.nativeNativeMoveQueueVersion == 1 ? content == (try nativeMoveContent(job, root: root)) : content == job.version),
              try await RemoteContent.snapshotAsync(PendingCloudDownload.folder(download, root: downloadsRoot).appendingPathComponent("payload")) == content else { throw CloudConnection.failure("cloud_undo_changed") }
        try await validateAuthority()
        if let previous = job.replacing {
            let replacementsRoot = container.appendingPathComponent("replacement")
            let replacements = try PendingCloudReplacement.pending(root: replacementsRoot)
            guard replacements.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
            guard let replacement = replacements.first else {
                let current = try await target.metadata(previous.id)
                guard current.name == job.name, current.eTag == job.replacingTag,
                      try await target.remoteSnapshot(current) == job.nativeReplacingVersion,
                      try await CommanderOnlineTools.contentSnapshot(target, item: current) == previous.content else { throw CloudConnection.failure("cloud_undo_changed") }
                try await validateAuthority(); return nil
            }
            guard replacement.originalID == previous.id, replacement.originalPath == previous.path,
                  replacement.originalContent == previous.content, replacement.originalTag == job.replacingTag,
                  replacement.originalNativeVersion == job.nativeReplacingVersion,
                  replacement.upload.nativeTreePublication == 1, replacement.upload.providerTreePublication == nil,
                  replacement.upload.endpoint == job.endpoint, replacement.upload.account == job.account,
                  replacement.upload.parentPath == job.parentPath, replacement.upload.name == job.name,
                  replacement.upload.content == content, replacement.moveIntent == nil else { throw CloudConnection.failure("cloud_undo_changed") }
            return try await PendingCloudReplacement.reconcileNativeTargetCommit(replacement, client: target, root: replacementsRoot,
                validateAuthority: validateAuthority)
        }
        let store = try CommanderPrivateStore(container)
        guard let bytes = try store.read("native-publication-v1.json", maximum: 32 * 1024 * 1024) else { return nil }
        var publication = try JSONDecoder().decode(NativePublication.self, from: bytes)
        let uploadsRoot = container.appendingPathComponent("upload"), uploads = try PendingCloudUpload.pending(root: uploadsRoot)
        guard uploads.count == 1, let upload = uploads.first, publication.version == 1, publication.jobID == job.id,
              publication.uploadID == upload.id, upload.nativeTreePublication == 1, upload.providerTreePublication == nil,
              upload.endpoint == job.endpoint, upload.account == job.account, upload.content == content,
              upload.parentPath == job.parentPath, upload.name == job.privateUploadName,
              upload.name == ".OpenCommander-Cross-" + job.id.uuidString,
              let ownership = try PendingCloudUpload.completionOwnership(upload, root: uploadsRoot), ownership == publication.owned,
              try await RemoteContent.snapshotAsync(PendingCloudUpload.folder(upload, root: uploadsRoot).appendingPathComponent("data").appendingPathComponent(upload.name)) == content else { throw CloudConnection.failure("cloud_undo_changed") }
        let owned = publication.owned; try owned.validate()
        let parent = try await target.metadata(job.parent)
        guard owned.kind == "remove", owned.endpoint == job.endpoint, owned.account == job.account,
              owned == CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "remove", current: owned.current),
              owned.current.name == upload.name, owned.current.parent == parent.id, owned.current.content == content,
              let proof = owned.current.folderRetirement else { throw CloudConnection.failure("cloud_undo_changed") }
        let item = try await target.metadata(owned.current.id)
        guard item.id == owned.current.id, item.isFolder, item.remoteItem == nil, item.deleted == nil, item.root == nil,
              item.parentReference?.id == parent.id, item.parentReference?.driveId == proof.drive,
              item.name == upload.name || item.name == job.name, let tag = item.eTag,
              item.name != upload.name || tag == proof.rootVersion else { throw CloudConnection.failure("cloud_undo_changed") }
        let versions = try await target.remoteSnapshot(item)
        guard versions[item.id] == tag,
              try CloudUndoPayload.FolderRetirement.childDigest(versions, root: item.id) == proof.childVersionsSHA256,
              try await CommanderOnlineTools.contentSnapshot(target, item: item) == content,
              try await target.remoteSnapshot(item) == versions, try await target.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
        try await validateAuthority()
        if item.name == upload.name { guard publication.completed == nil else { throw CloudConnection.failure("cloud_undo_changed") }; return nil }
        var object = CloudUndoPayload.Object(id: owned.current.id, name: job.name, path: owned.current.path,
            parent: owned.current.parent, parentPath: owned.current.parentPath, content: content)
        object.folderRetirement = .init(nonce: proof.nonce, rootVersion: tag, drive: proof.drive, childVersionsSHA256: proof.childVersionsSHA256)
        let completed = CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "remove", current: object); try completed.validate()
        if let saved = publication.completed { guard saved == completed else { throw CloudConnection.failure("cloud_undo_changed") } }
        else { publication.completed = completed; try store.write(JSONEncoder().encode(publication), name: "native-publication-v1.json", maximum: 32 * 1024 * 1024) }
        return completed
    }
    static func replacementReachedPublication(_ job: Job, root: URL) throws -> Bool {
        let isTree = job.providerTreePublication == 1
        guard isTree || job.singleFile == true, let previous = job.replacing else { return false }
        let replacementsRoot = folder(job, root: root).appendingPathComponent("replacement")
        let replacements = try PendingCloudReplacement.pending(root: replacementsRoot)
        guard replacements.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let replacement = replacements.first else { return false }
        let upload = replacement.upload
        guard upload.endpoint == job.endpoint, upload.account == job.account, upload.name == job.name,
              upload.parentPath == job.parentPath, upload.providerTreePublication == job.providerTreePublication,
              upload.nativeTreePublication == nil, replacement.originalProviderID == previous.providerID,
              replacement.originalProviderTree == job.providerReplacingProof else { throw CloudConnection.failure("cloud_undo_changed") }
        let uploadsRoot = PendingCloudReplacement.folder(replacement, root: replacementsRoot).appendingPathComponent("upload")
        let container = PendingCloudUpload.folder(upload, root: uploadsRoot)
        guard SafeFileOperations.exists(container) else { return false }
        let store = try CommanderPrivateStore(container)
        if isTree { return try CommanderProviderTreePublication.hasFinalRenameProof(upload, store: store) }
        return try PendingCloudUpload.hasFilePublicationProof(upload, store: store)
    }
    /// Stop before source retirement. A committed destination is a verified
    /// COPY, not a completed move. An incomplete replacement retains its old
    /// target and queue reservations for explicit user Resume, with no mutation
    /// during cancellation reconciliation.
    static func reconcileReplacementBeforeSource(_ job: Job, target: any CommanderOnlineClient, root: URL = directory,
                                                validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard job.providerTreePublication == 1, job.nativeTreePublication == nil, job.singleFile == false,
              job.copyOnly == true || job.providerMoveQueueVersion == 1 || job.nativeProviderMoveQueueVersion == 1,
              let previous = job.replacing, let originalProof = job.providerReplacingProof,
              previous.providerID == originalProof.id, let cloud = CommanderProviderSourceIdentity.supported(target),
              target.clientID == job.endpoint, try await target.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
        let container = folder(job, root: root), replacementsRoot = container.appendingPathComponent("replacement")
        let jobs = try PendingCloudReplacement.pending(root: replacementsRoot)
        guard jobs.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        func originalIntact() async throws {
            let current = try await target.restoreReference(previous.id, path: previous.path)
            guard current.name == job.name, try await CommanderOnlineTools.contentSnapshot(target, item: current) == previous.content else { throw CloudConnection.failure("cloud_undo_changed") }
            _ = try await CommanderProviderSourceIdentity.verify(originalProof, item: current, client: cloud, originalVersion: true)
            try await validateAuthority()
        }
        try await validateAuthority()
        guard let replacement = jobs.first else { try await originalIntact(); return nil }
        guard replacement.originalProviderTree == originalProof, replacement.originalProviderID == previous.providerID,
              replacement.originalPath == previous.path, replacement.originalTag == job.replacingTag,
              replacement.originalContent == previous.content, replacement.upload.providerTreePublication == 1,
              replacement.upload.nativeTreePublication == nil, replacement.upload.name == job.name,
              replacement.upload.endpoint == job.endpoint, replacement.upload.account == job.account,
              replacement.upload.parentPath == job.parentPath, replacement.moveIntent == nil else { throw CloudConnection.failure("cloud_undo_changed") }
        let downloadsRoot = container.appendingPathComponent("download")
        let downloads = try PendingCloudDownload.pending(root: downloadsRoot)
        guard downloads.count == 1, let download = downloads.first, download.endpoint == job.sourceEndpoint,
              download.account == job.sourceAccount, download.itemPath == job.sourcePath, download.version == job.version,
              download.copyVersionFormat == job.copyVersionFormat, download.content == replacement.upload.content,
              download.directory == container.appendingPathComponent("stage").path,
              try await RemoteContent.snapshotAsync(PendingCloudDownload.folder(download, root: downloadsRoot).appendingPathComponent("payload")) == replacement.upload.content,
              job.copyOnly == true || job.nativeProviderMoveQueueVersion == 1 || replacement.upload.content == job.version else { throw CloudConnection.failure("cloud_undo_changed") }
        return try await PendingCloudReplacement.reconcileTargetCommit(replacement, client: target,
            root: replacementsRoot, validateAuthority: validateAuthority)
    }
    static func reconcileFileReplacementBeforeSource(_ job: Job, target: any CommanderOnlineClient, root: URL,
                                                    validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard job.singleFile == true, let previous = job.replacing, let originalTag = job.replacingTag,
              job.endpoint == target.clientID, try await target.accountIdentity() == job.account else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let container = folder(job, root: root), replacementsRoot = container.appendingPathComponent("replacement")
        let replacements = try PendingCloudReplacement.pending(root: replacementsRoot)
        guard replacements.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let replacement = replacements.first else { return nil }
        let downloadsRoot = container.appendingPathComponent("download")
        let downloads = try PendingCloudDownload.pending(root: downloadsRoot)
        // Native Graph IDs persist across launches. Path-backed clients
        // reissue logical references, so their saved provider ID and path
        // bind the original across the two independently saved plans.
        let sameOriginal = target is OneDriveClient ? replacement.originalID == previous.id :
            previous.path != nil && previous.providerID != nil
        guard sameOriginal, replacement.originalPath == previous.path,
              replacement.originalProviderID == previous.providerID, replacement.originalTag == originalTag,
              replacement.originalContent == previous.content, replacement.moveIntent == nil,
              replacement.upload.name == job.name, replacement.upload.endpoint == job.endpoint,
              replacement.upload.account == job.account, replacement.upload.parentPath == job.parentPath,
              replacement.upload.nativeTreePublication == nil, replacement.upload.providerTreePublication == nil,
              job.parentPath != nil || replacement.upload.parent == job.parent,
              downloads.count == 1, let download = downloads.first, download.endpoint == job.sourceEndpoint,
              download.account == job.sourceAccount, download.name == job.sourceName, download.itemPath == job.sourcePath,
              download.version == job.version, download.copyVersionFormat == job.copyVersionFormat,
              download.directory == container.appendingPathComponent("stage").path,
              download.content == replacement.upload.content else { throw CloudConnection.failure("cloud_undo_changed") }
        return try await PendingCloudReplacement.reconcileFileTargetCommit(replacement, client: target,
            root: replacementsRoot, validateAuthority: validateAuthority)
    }
    /// An owned final directory may have committed immediately before Cancel.
    /// This path only reads provider data and fsyncs a local completion; it must
    /// never call upload/resume/publish or retire anything on either provider.
    static func reconcilePublishedCopy(_ job: Job, target: any CommanderOnlineClient, root: URL = directory,
                                       validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        let providerMove = job.providerMoveQueueVersion == 1, nativeSourceMove = job.nativeProviderMoveQueueVersion == 1
        let typedMove = providerMove || nativeSourceMove
        if job.providerTreePublication == 1, job.replacing != nil {
            guard job.copyOnly == true || typedMove else { throw CloudConnection.failure("cloud_undo_changed") }
            return try await reconcileReplacementBeforeSource(job, target: target, root: root, validateAuthority: validateAuthority)
        }
        guard typedMove ? (job.copyOnly != true && !(providerMove && nativeSourceMove)) : job.copyOnly == true,
              !providerMove || job.providerSource != nil, job.providerTreePublication == 1, job.nativeTreePublication == nil,
              job.singleFile == false, job.replacing == nil,
              typedMove ? job.copyVersionFormat == nil : job.copyVersionFormat == 1,
              job.privateUploadName == ".OpenCommander-Cross-" + job.id.uuidString,
              let cloud = CommanderProviderSourceIdentity.supported(target), target.clientID == job.endpoint,
              try await target.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
        let container = folder(job, root: root), store = try CommanderPrivateStore(container)
        guard let bytes = try store.read("provider-publication-v1.json", maximum: 32 * 1024 * 1024) else { return nil }
        var publication = try JSONDecoder().decode(NativePublication.self, from: bytes)
        let uploads = try PendingCloudUpload.pending(root: container.appendingPathComponent("upload"))
        guard uploads.count == 1, let upload = uploads.first,
              publication.version == 1, publication.jobID == job.id, publication.uploadID == upload.id,
              upload.providerTreePublication == 1, upload.nativeTreePublication == nil,
              upload.name == job.privateUploadName, upload.parentPath == job.parentPath,
              upload.endpoint == job.endpoint, upload.account == job.account,
              let ownership = try PendingCloudUpload.completionOwnership(upload, root: container.appendingPathComponent("upload")),
              ownership == publication.owned else { throw CloudConnection.failure("cloud_undo_changed") }
        if providerMove {
            guard upload.content == job.version else { throw CloudConnection.failure("cloud_undo_changed") }
        } else if nativeSourceMove {
            guard upload.content == (try nativeMoveContent(job, root: root)) else { throw CloudConnection.failure("cloud_undo_changed") }
        } else {
            guard try hasFrozenCopy(job, root: root) else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        let downloadsRoot = container.appendingPathComponent("download")
        let downloads = try PendingCloudDownload.pending(root: downloadsRoot)
        guard downloads.count == 1, let download = downloads.first, download.endpoint == job.sourceEndpoint,
              download.account == job.sourceAccount, download.name == job.sourceName,
              job.sourcePath.map({ download.itemPath == $0 }) ?? (download.itemID == job.sourceID),
              download.directory == container.appendingPathComponent("stage").path,
              download.version == job.version, download.copyVersionFormat == job.copyVersionFormat, download.move != true,
              download.content == upload.content,
              try await RemoteContent.snapshotAsync(PendingCloudDownload.folder(download, root: downloadsRoot).appendingPathComponent("payload")) == upload.content else { throw CloudConnection.failure("cloud_undo_changed") }
        let owned = publication.owned; try owned.validate()
        guard owned.kind == "remove", owned.endpoint == job.endpoint, owned.account == job.account,
              owned.current.name == upload.name, owned.current.parentPath == job.parentPath,
              owned.current.content == upload.content, let proof = owned.current.providerDirectoryIdentity,
              try await RemoteContent.snapshotAsync(PendingCloudUpload.folder(upload, root: container.appendingPathComponent("upload")).appendingPathComponent("data").appendingPathComponent(upload.name)) == upload.content else { throw CloudConnection.failure("cloud_undo_changed") }
        try await validateAuthority()
        if let completed = publication.completed {
            try validateProviderCopyCompletion(completed, owned: owned, job: job)
            try await PersistentOnlineUndo.verifyUploadedFolder(completed, client: target)
            try await validateAuthority(); return completed
        }
        var parent = job.parent
        if let id = parent { parent = try await target.restoreReference(id, path: job.parentPath).id }
        let listing = try await target.toolChildren(of: parent)
        let privateItems = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(upload.name) }
        if !privateItems.isEmpty {
            guard privateItems.count == 1, privateItems[0].name == upload.name else { throw CloudConnection.failure("cloud_undo_changed") }
            // Still our exact private tree: the visible publication did not
            // commit. Preserve it and permit ordinary cancellation.
            try await PersistentOnlineUndo.verifyUploadedFolder(owned, client: target)
            try await validateAuthority(); return nil
        }
        let matches = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.name) }
        guard matches.count == 1, let final = matches.first, final.name == job.name, final.isFolder else { throw CloudConnection.failure("cloud_undo_changed") }
        let finalProof = try await CommanderProviderSourceIdentity.verify(proof, item: final, client: cloud, originalVersion: false)
        guard try await CommanderOnlineTools.contentSnapshot(target, item: final) == upload.content else { throw CloudConnection.failure("cloud_undo_changed") }
        _ = try await CommanderProviderSourceIdentity.verify(finalProof, item: final, client: cloud, originalVersion: true)
        var object = try PersistentOnlineUndo.object(target, item: final, content: upload.content)
        object.providerDirectoryIdentity = finalProof
        object.providerRetirement = owned.current.providerRetirement
        var completed = CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "remove", current: object)
        completed.retainedUploadPaths = owned.retainedUploadPaths
        try validateProviderCopyCompletion(completed, owned: owned, job: job)
        try await validateAuthority()
        publication.completed = completed
        try store.write(JSONEncoder().encode(publication), name: "provider-publication-v1.json", maximum: 32 * 1024 * 1024)
        return completed
    }
    /// Bind a resumable move's target capability to the completed, locally
    /// journaled publication, rather than accepting a matching name or bytes.
    static func nativeMoveContent(_ job: Job, root: URL = directory) throws -> [String: String] {
        guard job.nativeProviderMoveQueueVersion == 1 || job.nativeNativeMoveQueueVersion == 1, job.nativeSource?.versions == job.version,
              job.nativeSource?.versions[job.sourceID] != nil, job.singleFile == false, job.copyOnly != true else { throw CloudConnection.failure("cloud_undo_changed") }
        let container = folder(job, root: root), downloads = try PendingCloudDownload.pending(root: container.appendingPathComponent("download"))
        guard downloads.count == 1, let download = downloads.first, download.endpoint == job.sourceEndpoint,
              download.account == job.sourceAccount, download.itemID == job.sourceID, download.itemPath == job.sourcePath,
              download.version == job.version, download.name == job.sourceName, download.copyVersionFormat == nil,
              download.move != true, download.directory == container.appendingPathComponent("stage").path,
              let content = download.content, content[""] == "directory" else { throw CloudConnection.failure("cloud_undo_changed") }
        return content
    }
    static func validateNativeSourcePublication(_ job: Job, uploaded: CloudUndoPayload, root: URL = directory) throws {
        guard job.nativeNativeMoveQueueVersion == 1, job.nativeTreePublication == 1, job.providerTreePublication == nil,
              job.nativeMoveQueueVersion == nil, job.providerMoveQueueVersion == nil, job.nativeProviderMoveQueueVersion == nil,
              job.copyOnly != true else { throw CloudConnection.failure("cloud_undo_changed") }
        let content = try nativeMoveContent(job, root: root), container = folder(job, root: root)
        if let previous = job.replacing {
            let replacementsRoot = container.appendingPathComponent("replacement"), replacements = try PendingCloudReplacement.pending(root: replacementsRoot)
            guard replacements.count == 1, let replacement = replacements.first,
                  replacement.upload.endpoint == job.endpoint, replacement.upload.account == job.account,
                  replacement.upload.parentPath == job.parentPath, replacement.upload.name == job.name,
                  replacement.upload.content == content, replacement.upload.nativeTreePublication == 1,
                  replacement.upload.providerTreePublication == nil, replacement.moveIntent == nil,
                  replacement.originalID == previous.id, replacement.originalPath == previous.path,
                  replacement.originalTag == job.replacingTag, replacement.originalContent == previous.content,
                  replacement.originalNativeVersion == job.nativeReplacingVersion,
                  try PendingCloudReplacement.nativeCompletion(replacement, root: replacementsRoot) == uploaded else { throw CloudConnection.failure("cloud_undo_changed") }
            return
        }
        let store = try CommanderPrivateStore(container)
        guard let bytes = try store.read("native-publication-v1.json", maximum: 32 * 1024 * 1024) else { throw CloudConnection.failure("cloud_undo_changed") }
        let publication = try JSONDecoder().decode(NativePublication.self, from: bytes)
        let uploadsRoot = container.appendingPathComponent("upload"), uploads = try PendingCloudUpload.pending(root: uploadsRoot)
        guard uploads.count == 1, let upload = uploads.first, publication.version == 1, publication.jobID == job.id,
              publication.uploadID == upload.id, publication.completed == uploaded,
              upload.nativeTreePublication == 1, upload.providerTreePublication == nil,
              upload.endpoint == job.endpoint, upload.account == job.account, upload.parentPath == job.parentPath,
              upload.name == job.privateUploadName, upload.name == ".OpenCommander-Cross-" + job.id.uuidString,
              upload.content == content, try PendingCloudUpload.completionOwnership(upload, root: uploadsRoot) == publication.owned else { throw CloudConnection.failure("cloud_undo_changed") }
        let owned = publication.owned; try owned.validate(); try uploaded.validate()
        guard owned.kind == "remove", uploaded.kind == "remove", owned.endpoint == uploaded.endpoint,
              uploaded.endpoint == job.endpoint, owned.account == uploaded.account, uploaded.account == job.account,
              uploaded.current.id == owned.current.id, uploaded.current.parent == owned.current.parent,
              uploaded.current.name == job.name, uploaded.current.content == content, owned.current.content == content,
              let before = owned.current.folderRetirement, let after = uploaded.current.folderRetirement,
              after.nonce == before.nonce, after.drive == before.drive,
              after.childVersionsSHA256 == before.childVersionsSHA256 else { throw CloudConnection.failure("cloud_undo_changed") }
    }
    static func validateProviderMovePublication(_ job: Job, uploaded: CloudUndoPayload, root: URL = directory) throws {
        guard job.providerMoveQueueVersion == 1 || job.nativeProviderMoveQueueVersion == 1, job.providerTreePublication == 1,
              job.nativeTreePublication == nil, job.copyOnly != true else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let content = job.nativeProviderMoveQueueVersion == 1 ? try nativeMoveContent(job, root: root) : job.version
        let container = folder(job, root: root), store = try CommanderPrivateStore(container)
        if let previous = job.replacing {
            let replacementsRoot = container.appendingPathComponent("replacement")
            let replacements = try PendingCloudReplacement.pending(root: replacementsRoot)
            guard replacements.count == 1, let replacement = replacements.first,
                  replacement.upload.endpoint == job.endpoint, replacement.upload.account == job.account,
                  replacement.upload.parentPath == job.parentPath, replacement.upload.name == job.name,
                  replacement.upload.content == content, replacement.originalProviderTree == job.providerReplacingProof,
                  replacement.originalProviderID == previous.providerID, replacement.originalContent == previous.content,
                  try PendingCloudReplacement.providerCompletion(replacement, root: replacementsRoot) == uploaded else { throw CloudConnection.failure("cloud_undo_changed") }
            return
        }
        guard let bytes = try store.read("provider-publication-v1.json", maximum: 32 * 1024 * 1024) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let publication = try JSONDecoder().decode(NativePublication.self, from: bytes)
        let uploadsRoot = container.appendingPathComponent("upload")
        let uploads = try PendingCloudUpload.pending(root: uploadsRoot)
        guard uploads.count == 1, let upload = uploads.first,
              publication.version == 1, publication.jobID == job.id, publication.uploadID == upload.id,
              publication.completed == uploaded, upload.providerTreePublication == 1, upload.nativeTreePublication == nil,
              upload.name == job.privateUploadName, upload.parentPath == job.parentPath,
              upload.endpoint == job.endpoint, upload.account == job.account,
              upload.content == content, uploaded.current.content == content,
              try PendingCloudUpload.completionOwnership(upload, root: uploadsRoot) == publication.owned else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        try validateProviderCopyCompletion(uploaded, owned: publication.owned, job: job)
    }
    private static func validateProviderCopyCompletion(_ completed: CloudUndoPayload, owned: CloudUndoPayload, job: Job) throws {
        try completed.validate(); try owned.validate()
        guard completed.kind == "remove", completed.endpoint == job.endpoint, completed.account == job.account,
              completed.current.name == job.name, completed.current.parentPath == job.parentPath,
              completed.current.path == ((job.parentPath ?? "/") as NSString).appendingPathComponent(job.name),
              completed.current.content == owned.current.content, completed.current.providerID == owned.current.providerID,
              completed.retainedUploadPaths == owned.retainedUploadPaths, completed.current.providerRetirement == owned.current.providerRetirement,
              let old = owned.current.providerDirectoryIdentity, let proof = completed.current.providerDirectoryIdentity,
              proof.id == old.id, proof.provider == old.provider, proof.namespace == old.namespace,
              proof.parentID == old.parentID, proof.entryID == old.entryID,
              proof.childVersionsSHA256 == old.childVersionsSHA256 else { throw CloudConnection.failure("cloud_undo_changed") }
    }
    private static func publish(_ job: Job, upload: PendingCloudUpload.Job, target: any CommanderOnlineClient,
                                parent: String?, root: URL, validateAuthority: @escaping () async throws -> Void = {},
                                treeProgress: @escaping (PendingCloudUpload.TreeProgress) -> Void = { _ in }) async throws -> CloudUndoPayload {
        if job.nativeTreePublication != nil || upload.nativeTreePublication != nil {
            guard job.nativeTreePublication == 1, upload.nativeTreePublication == 1, let native = target as? OneDriveClient else { throw CloudConnection.failure("cloud_undo_changed") }
            return try await publishNativeDirectory(job, upload: upload, parent: parent, root: root, client: native, validateAuthority: validateAuthority, treeProgress: treeProgress)
        }
        if job.providerTreePublication != nil || upload.providerTreePublication != nil {
            guard job.providerTreePublication == 1, upload.providerTreePublication == 1,
                  job.privateUploadName == upload.name, upload.endpoint == job.endpoint, upload.account == job.account,
                  let cloud = CommanderProviderSourceIdentity.supported(target) else { throw CloudConnection.failure("cloud_undo_changed") }
            let container = folder(job, root: root), store = try CommanderPrivateStore(container), file = "provider-publication-v1.json"
            var publication: NativePublication
            if let data = try store.read(file, maximum: 32 * 1024 * 1024) { publication = try JSONDecoder().decode(NativePublication.self, from: data) }
            else {
                guard let owned = try await PendingCloudUpload.resume(upload, client: target, root: container.appendingPathComponent("upload"),
                    validateAuthority: validateAuthority, treeProgress: treeProgress) else { throw CloudConnection.failure("cloud_undo_changed") }
                publication = NativePublication(jobID: job.id, uploadID: upload.id, owned: owned)
                try store.write(JSONEncoder().encode(publication), name: file, maximum: 32 * 1024 * 1024)
            }
            let owned = publication.owned; try owned.validate()
            guard publication.version == 1, publication.jobID == job.id, publication.uploadID == upload.id,
                  owned.endpoint == job.endpoint, owned.account == job.account, owned.kind == "remove",
                  owned.current.name == upload.name, owned.current.parentPath == upload.parentPath,
                  owned.current.content == upload.content, let proof = owned.current.providerDirectoryIdentity else { throw CloudConnection.failure("cloud_undo_changed") }
            if let completed = publication.completed {
                try validateProviderCopyCompletion(completed, owned: owned, job: job)
                try await PersistentOnlineUndo.verifyUploadedFolder(completed, client: target)
                return completed // Saved path-backed references survive a new process.
            }
            var listing = try await target.toolChildren(of: parent)
            let matches = listing.filter { $0.name == upload.name || OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.name) }
            guard matches.count == 1, var item = matches.first,
                  item.name == upload.name || item.name == job.name else { throw CloudConnection.failure("cloud_undo_changed") }
            _ = try await CommanderProviderSourceIdentity.verify(proof, item: item, client: cloud, originalVersion: item.name == upload.name)
            if item.name == upload.name {
                try await validateAuthority(); try Task.checkCancellation()
                try await cloud.publishOwnedUpload(item, parent: parent, name: job.name)
                listing = try await target.toolChildren(of: parent)
                guard let final = listing.first(where: { $0.name == job.name }), !listing.contains(where: { $0.name == upload.name }) else { throw CloudConnection.failure("cloud_undo_changed") }
                item = final
            }
            let finalProof = try await CommanderProviderSourceIdentity.verify(proof, item: item, client: cloud, originalVersion: false)
            guard try await CommanderOnlineTools.contentSnapshot(target, item: item) == upload.content else { throw CloudConnection.failure("cloud_undo_changed") }
            var object = try PersistentOnlineUndo.object(target, item: item, content: upload.content)
            object.providerDirectoryIdentity = finalProof
            object.providerRetirement = owned.current.providerRetirement
            var completed = CloudUndoPayload(endpoint: job.endpoint, account: job.account, kind: "remove", current: object)
            completed.retainedUploadPaths = owned.retainedUploadPaths
            try completed.validate()
            if let saved = publication.completed { guard saved == completed else { throw CloudConnection.failure("cloud_undo_changed") } }
            else { publication.completed = completed; try store.write(JSONEncoder().encode(publication), name: file, maximum: 32 * 1024 * 1024) }
            return completed
        }
        let container = folder(job, root: root), proofURL = container.appendingPathComponent("publication.json")
        let fileStore = job.singleFile == true ? try CommanderPrivateStore(container) : nil
        let savedProof: Data?
        if let fileStore {
            savedProof = try fileStore.read("publication.json", maximum: 32 * 1024 * 1024, allowingLegacyReadPermissions: true)
        } else {
            savedProof = FileManager.default.fileExists(atPath: proofURL.path) ? try Data(contentsOf: proofURL) : nil
        }
        let proof: Publication
        if let savedProof {
            proof = try JSONDecoder().decode(Publication.self, from: savedProof)
            guard proof.jobID == job.id, proof.content == upload.content else { throw CloudConnection.failure("cloud_undo_changed") }
        } else {
            // A random, preflight-vacant per-job name is an operation-owned
            // namespace. Matching bytes in the user-visible final name are not.
            let owned = try await PendingCloudUpload.resume(upload, client: target, root: container.appendingPathComponent("upload"))
            let identity: String?
            if job.singleFile == true, CommanderProviderSourceIdentity.supported(target) != nil {
                // The verified upload receipt binds the private name to the
                // created object. Do not adopt a fresh name-based baseline.
                let privatePath = ((upload.parentPath ?? "/") as NSString).appendingPathComponent(upload.name)
                guard let owned, owned.kind == "remove", owned.endpoint == job.endpoint, owned.account == job.account,
                      owned.current.name == upload.name, owned.current.path == privatePath,
                      owned.current.content == upload.content, let providerID = owned.current.providerID else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                identity = providerID
            } else {
                guard let staged = try await target.children(of: parent).first(where: { $0.name == upload.name }),
                      try await CommanderOnlineTools.contentSnapshot(target, item: staged) == upload.content else { throw CloudConnection.failure("cloud_undo_changed") }
                identity = try PersistentOnlineUndo.publicationIdentity(target, item: staged)
            }
            proof = Publication(jobID: job.id, identity: identity, content: upload.content)
            let data = try JSONEncoder().encode(proof)
            if let fileStore { try fileStore.write(data, name: "publication.json", maximum: 32 * 1024 * 1024) }
            else { try data.write(to: proofURL, options: .atomic) }
        }
        let listing = try await target.children(of: parent)
        if let final = listing.first(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.name) }) {
            guard final.name == job.name, let expected = proof.identity,
                  try PersistentOnlineUndo.publicationIdentity(target, item: final) == expected,
                  !listing.contains(where: { $0.name == upload.name }) else { throw OneDriveFailure.nameConflict }
        } else {
            guard let staged = listing.first(where: { $0.name == upload.name }),
                  try proof.identity == nil || PersistentOnlineUndo.publicationIdentity(target, item: staged) == proof.identity,
                  try await CommanderOnlineTools.contentSnapshot(target, item: staged) == proof.content,
                  try await target.accountIdentity() == job.account else { throw CloudConnection.failure("cloud_undo_changed") }
            try await validateAuthority(); try Task.checkCancellation()
            if job.singleFile == true, proof.identity != nil, let provider = CommanderProviderSourceIdentity.supported(target) {
                // The temporary upload is already owned and byte-verified.
                // Its publication needs the same exclusive rename as a typed
                // directory, without the extra backup used for user files.
                try await provider.publishOwnedUpload(staged, parent: parent, name: job.name)
            } else {
                try await target.move(staged, parent: parent, name: job.name)
            }
        }
        return try await PersistentOnlineUndo.uploaded(target, parent: parent, name: job.name, content: proof.content,
            account: job.account, expectedIdentity: proof.identity)
    }
    static func finish(_ job: Job, root: URL = directory) throws {
        try FileManager.default.removeItem(at: folder(job, root: root))
    }
}
#endif
