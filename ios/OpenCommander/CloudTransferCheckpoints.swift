#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import CryptoKit

extension CommanderTransferClientFactory {
    /// Canonical provider storage/root aliases. Unsupported providers deliberately
    /// refuse here until their real storage resolver is available. The host must
    /// not replace this with a profile UUID or a display-location namespace.
    func googleReservation(_ binding: CloudTransferQueue.Binding, path: String?, writing: Bool) async throws -> CloudTransferQueue.RemoteAccess {
        try await storageReservation(binding, path: path, writing: writing)
    }
    func storageReservation(_ binding: CloudTransferQueue.Binding, path: String?, writing: Bool) async throws -> CloudTransferQueue.RemoteAccess {
        let scopes = try await storageReservations(binding, path: path, writing: writing)
        guard scopes.count == 1, let first = scopes.first else { throw CloudConnection.failure("cloud_invalid") }
        return first
    }
    func storageReservations(_ binding: CloudTransferQueue.Binding, path: String?, writing: Bool) async throws -> [CloudTransferQueue.RemoteAccess] {
        let value = try client(binding.endpoint)
        let relative = path.map { $0.hasPrefix("/") ? String($0.dropFirst()) : $0 }
        guard relative.map(CloudConnection.validRelative) != false else { throw CloudConnection.failure("cloud_invalid") }
        let root: CloudStorageRoot
        let exactEntry: Bool
        if let cloud = value as? CloudFileClient {
            guard cloud.profile.kind != "iclouddrive" else { throw CloudConnection.failure("cloud_invalid") }
            // The bridge proof already brackets the provider lookup with fresh
            // configuration reads. Bind the expected account inside that check.
            if let relative, ["drive", "onedrive", "dropbox"].contains(cloud.profile.kind) {
                root = try await cloud.storageEntry(relative, expectedAccount: binding.account)
                exactEntry = true
            } else {
                root = try await cloud.storageRoot(expectedAccount: binding.account)
                exactEntry = false
            }
        } else if let microsoft = value as? OneDriveClient {
            guard try await microsoft.accountIdentity() == binding.account else { throw CloudConnection.failure("cloud_undo_account") }
            if let relative {
                root = try await microsoft.storageEntry(relative)
                exactEntry = true
            } else {
                root = try await microsoft.storageRoot()
                exactEntry = false
            }
            guard try await microsoft.accountIdentity() == binding.account else { throw CloudConnection.failure("cloud_undo_account") }
        } else { throw CloudConnection.failure("cloud_invalid") }
        if root.namespace.hasPrefix("gdrive:") || root.namespace.hasPrefix("onedrive:") || root.namespace.hasPrefix("dropbox:") {
            guard !exactEntry || relative?.isEmpty == true ? root.directoryProviderID != nil :
                (root.entryParentProviderID != nil && (root.entryIsDirectory != true || root.directoryProviderID != nil))
            else { throw CloudConnection.failure("cloud_invalid_listing") }
        }
        return try root.scopes(relative: exactEntry ? "" : relative).map {
            .init(namespace: $0.namespace, components: $0.components, writing: writing,
                  parentProviderID: root.entryParentProviderID, directoryProviderID: root.directoryProviderID)
        }
    }
}

/// Executes existing recovery journals without transferring their ownership to
/// the visible browser. Clients and reservation namespaces are supplied by the
/// host; neither a display path nor a profile UUID authorizes an operation.
@MainActor final class CloudTransferCheckpoints {
    struct Roots {
        var downloads = CloudDownloadPublication.directory
        var uploads = PendingCloudUpload.directory
        var replacements = PendingCloudReplacement.directory
        var crossMoves = PendingCrossCloudMove.directory
        var onlineMoves = PendingOnlineMove.directory
        var localMoves = PendingLocalCloudMove.directory
    }
    enum Checkpoint {
        case download(CloudDownloadPublication.Job)
        case upload(PendingCloudUpload.Job)
        case replacement(PendingCloudReplacement.Job)
        case crossMove(PendingCrossCloudMove.Job)
        case onlineMove(PendingOnlineMove.Job)
        case localMove(PendingLocalCloudMove.Job)
        var identifier: UUID {
            switch self {
            case .download(let job): return job.id
            case .upload(let job): return job.id
            case .replacement(let job): return job.id
            case .crossMove(let job): return job.id
            case .onlineMove(let job): return job.id
            case .localMove(let job): return job.id
            }
        }
    }
    typealias ClientFactory = @MainActor (String) throws -> any CommanderOnlineClient
    /// Must identify actual storage (including aliases/root prefixes), never
    /// only a saved location UUID. Nil path means reserve the storage root.
    typealias Reservation = @MainActor (CloudTransferQueue.Binding, String?, Bool) async throws -> [CloudTransferQueue.RemoteAccess]
    private let roots: Roots
    private let downloadCheckpoint: (@Sendable (String) -> Void)?
    private let downloadNASFault: (@Sendable (NASExclusiveCopy.Checkpoint) throws -> Void)?
    private let crossCheckpoint: (@MainActor (String) -> Void)?
    private let client: ClientFactory
    private let reservation: Reservation
    private var activeClients = Set<ObjectIdentifier>()
    init(roots: Roots = Roots(), client: @escaping ClientFactory, reservation: @escaping Reservation,
         downloadCheckpoint: (@Sendable (String) -> Void)? = nil, crossCheckpoint: (@MainActor (String) -> Void)? = nil,
         downloadNASFault: (@Sendable (NASExclusiveCopy.Checkpoint) throws -> Void)? = nil) {
        self.crossCheckpoint = crossCheckpoint
        self.roots = roots; self.client = client; self.reservation = reservation; self.downloadCheckpoint = downloadCheckpoint
        self.downloadNASFault = downloadNASFault
    }
    func validateBindings(_ bindings: [CloudTransferQueue.Binding]) async throws {
        for binding in bindings {
            try Task.checkCancellation()
            let value = try client(binding.endpoint)
            guard value.clientID == binding.endpoint, try await value.accountIdentity() == binding.account else { throw CloudConnection.failure("cloud_undo_account") }
        }
    }
    func request(_ checkpoint: Checkpoint) async throws -> CloudTransferQueue.Request {
        typealias Binding = CloudTransferQueue.Binding
        typealias Local = CloudTransferQueue.LocalAccess
        var kind: CloudTransferQueue.Kind, id: UUID, source: String, destination: String
        var bindings: [Binding] = [], remote: [CloudTransferQueue.RemoteAccess] = [], local: [Local] = []
        @MainActor @Sendable func resolveAccess(_ binding: Binding, _ path: String?, _ writing: Bool,
                           mutableLeaf: Bool = false) async throws -> [CloudTransferQueue.RemoteAccess] {
            var scopes = try await reservation(binding, path, writing)
            // A target's own ID may legitimately change when replacing it.
            // Its parent must stay bound. Parent-directory claims additionally
            // bind the directory itself, including configured cloud roots.
            if mutableLeaf && path != nil {
                for index in scopes.indices { scopes[index].directoryProviderID = nil }
            }
            return scopes
        }
        func access(_ endpoint: String, _ account: String, _ path: String?, _ writing: Bool, mutableLeaf: Bool = false) async throws {
            let binding = Binding(endpoint: endpoint, account: account)
            if !bindings.contains(binding) { bindings.append(binding) }
            remote.append(contentsOf: try await resolveAccess(binding, path, writing, mutableLeaf: mutableLeaf))
        }
        func localMove(_ original: String, access: CommanderLocalMoveAccess? = nil) throws {
            // Retention uses a deterministic sibling below the original parent.
            // Reserve that parent until the nested retention job is reconciled.
            local.append(try Local(URL(fileURLWithPath: original).deletingLastPathComponent(), writing: true))
            if let access {
                try access.validate(for: URL(fileURLWithPath: original))
                let physical = try Local(URL(fileURLWithPath: access.physical, isDirectory: true), writing: true)
                if !local.contains(physical) { local.append(physical) }
            }
        }
        func location(_ upload: PendingCloudUpload.Job) -> String {
            upload.endpoint + ":" + (upload.parentPath ?? upload.parent.map { "id:" + $0 } ?? "/") + "/" + upload.name
        }
        switch checkpoint {
        case .download(let job):
            kind = .download; id = job.id; source = job.source; destination = job.target.path
            if let storage = job.download.iCloudSource {
                try job.download.validateICloudSource()
                guard (try client(job.download.endpoint) as? CloudFileClient)?.profile.kind == "iclouddrive" else {
                    throw CloudConnection.failure("cloud_undo_account")
                }
                // The signed helper provided this exact read scope at admission.
                // Revalidate the source before reading/publishing bytes, without
                // making a completed local receipt depend on the cloud path.
                bindings.append(.init(endpoint: job.download.endpoint, account: job.download.account))
                remote.append(.init(namespace: storage.namespace, components: storage.components, writing: false,
                                    parentProviderID: storage.entryParentProviderID, directoryProviderID: storage.directoryProviderID))
            } else {
                let path = job.download.move == true ? job.download.itemPath.map { ($0 as NSString).deletingLastPathComponent } : job.download.itemPath
                try await access(job.download.endpoint, job.download.account, path, job.download.move == true)
                if job.download.move == true, let leaf = job.download.itemPath {
                    try await access(job.download.endpoint, job.download.account, leaf, true)
                }
            }
            local.append(try Local(job.target.deletingLastPathComponent(), writing: true))
        case .upload(let job):
            kind = .upload; id = job.id; source = job.source; destination = job.moveIntent?.destination ?? location(job)
            if let format = job.nativeTreePublication ?? job.providerTreePublication {
                guard format == 1, job.parentPath != nil else { throw CloudConnection.failure("cloud_undo_changed") }
                // The private publication root is a sibling of the final name.
                try await access(job.endpoint, job.account, job.parentPath, true)
            }
            let targetPath = job.parentPath.map { ($0 as NSString).appendingPathComponent(job.name) }
            try await access(job.endpoint, job.account, targetPath, true, mutableLeaf: true)
            local.append(try Local(PendingCloudUpload.folder(job, root: roots.uploads).appendingPathComponent("data"), writing: false))
            if let intent = job.moveIntent { try localMove(intent.original, access: intent.access) }
        case .replacement(let job):
            kind = .replacement; id = job.id; source = job.upload.source; destination = job.moveIntent?.destination ?? location(job.upload)
            try await access(job.upload.endpoint, job.upload.account, job.upload.parentPath, true)
            // Renaming the previous object touches its parent, but its leaf
            // must also be resolved: it may be a shortcut/export alias outside
            // that parent's authority even when the configured root is valid.
            if let parent = job.upload.parentPath {
                try await access(job.upload.endpoint, job.upload.account,
                    (parent as NSString).appendingPathComponent(job.upload.name), true, mutableLeaf: true)
            }
            local.append(try Local(PendingCloudReplacement.folder(job, root: roots.replacements), writing: false))
            if let intent = job.moveIntent { try localMove(intent.original, access: intent.access) }
        case .crossMove(let job):
            kind = job.copyOnly == true ? .crossCopy : .crossMove; id = job.id; source = job.sourceLocation; destination = job.destinationLocation
            let sourceParent = job.sourcePath.map { ($0 as NSString).deletingLastPathComponent }
            let targetBinding = Binding(endpoint: job.endpoint, account: job.account)
            if job.googleNativeRelocation != nil || job.relocationTarget != nil {
                let expected: (source: String, target: String, namespace: String?)
                if let relocation = job.googleNativeRelocation, PendingCrossCloudMove.googleRelocationEligible(job),
                   let source = relocation.request.expectedRevision?.parents.first?.id {
                    expected = (source, relocation.request.folderMove?.destinationParentID ?? source, nil)
                } else if PendingCrossCloudMove.providerRelocationEligible(job), let source = job.providerSource,
                          let target = job.relocationTarget?.directoryProviderID {
                    expected = (source.parentID, target, source.namespace)
                } else { throw CloudConnection.failure("cloud_undo_changed") }
                bindings.append(targetBinding)
                let sourceClaims = try await resolveAccess(targetBinding, sourceParent, true)
                let targetClaims = sourceParent == job.parentPath ? sourceClaims : try await resolveAccess(targetBinding, job.parentPath, true)
                guard sourceClaims.contains(where: { $0.directoryProviderID == expected.source &&
                          (expected.namespace == nil || $0.namespace == expected.namespace) }),
                      targetClaims.contains(where: { $0.directoryProviderID == expected.target &&
                          (expected.namespace == nil || $0.namespace == expected.namespace) }) else {
                    throw CloudConnection.failure("cloud_undo_changed")
                }
                remote = sourceClaims + targetClaims.filter { !sourceClaims.contains($0) }
                local.append(try Local(PendingCrossCloudMove.folder(job, root: roots.crossMoves), writing: false))
                break
            }
            @MainActor @Sendable func targetClaims() async throws -> [CloudTransferQueue.RemoteAccess] {
                var claims = try await resolveAccess(targetBinding, job.parentPath, true)
                if PendingNativeAtomicMove.isCaseRename(job), let storage = job.nativeSourceStorage {
                    // Case-only changes must keep the originally admitted
                    // leaf spelling. The parent is still freshly verified.
                    claims += try storage.scopes(relative: "").map {
                        .init(namespace: $0.namespace, components: $0.components, writing: true,
                              parentProviderID: storage.entryParentProviderID)
                    }
                } else if let parent = job.parentPath {
                    let path = (parent as NSString).appendingPathComponent(job.name)
                    claims += try await resolveAccess(targetBinding, path, true, mutableLeaf: true)
                }
                return claims
            }
            @MainActor @Sendable func independentTargetClaims() async throws -> [CloudTransferQueue.RemoteAccess]? {
                guard job.sourceEndpoint != job.endpoint else { return nil }
                return try await targetClaims()
            }
            // These lookups only read provider identity. Preserve the saved
            // source-first claim order and await both proofs before admitting
            // or mutating anything. Lookups on one endpoint stay sequential.
            async let independentTarget = independentTargetClaims()
            // A flat copy never mutates a sibling of its source. Its exact
            // read claim still blocks writes to the file or any ancestor.
            // Keep historical claims byte-compatible for old saved intents.
            let sourceLeafOnly = job.copyOnly == true && job.singleFile == true && job.copySourceLeafOnly == true && job.sourcePath != nil
            if job.nativeAtomicMoveVersion != nil {
                let binding = Binding(endpoint: job.sourceEndpoint, account: job.sourceAccount)
                if !bindings.contains(binding) { bindings.append(binding) }
                guard let native = try client(binding.endpoint) as? OneDriveClient else { throw CloudConnection.failure("cloud_undo_changed") }
                remote.append(contentsOf: try await PendingNativeAtomicMove.reservations(job, client: native))
                local.append(try Local(PendingCrossCloudMove.folder(job, root: roots.crossMoves), writing: false))
            } else if job.nativeMoveQueueVersion != nil || job.providerMoveQueueVersion != nil || job.nativeProviderMoveQueueVersion != nil || job.nativeNativeMoveQueueVersion != nil {
                let binding = Binding(endpoint: job.sourceEndpoint, account: job.sourceAccount)
                if !bindings.contains(binding) { bindings.append(binding) }
                remote.append(contentsOf: try await PendingCrossCloudMove.moveSourceReservations(job, source: client(binding.endpoint), root: roots.crossMoves))
                local.append(try Local(PendingCrossCloudMove.folder(job, root: roots.crossMoves), writing: false))
            } else if (job.nativeTreePublication == 1 || job.providerTreePublication == 1 || job.isGoogleNativeExport) && job.copyOnly == true ||
                        job.googleNativeMoveVersion == 1 {
                let movingGoogleSource = job.googleNativeMoveVersion == 1
                guard job.copyVersionFormat == 1, job.copySourceLeafOnly == true || movingGoogleSource,
                      let path = job.sourcePath, let storage = job.nativeSourceStorage, storage.directoryProviderID != nil else { throw CloudConnection.failure("cloud_undo_changed") }
                try storage.validate()
                let binding = Binding(endpoint: job.sourceEndpoint, account: job.sourceAccount)
                if !bindings.contains(binding) { bindings.append(binding) }
                let value = try client(binding.endpoint)
                guard value.clientID == binding.endpoint, try await value.accountIdentity() == binding.account else { throw CloudConnection.failure("cloud_undo_account") }
                let captured: [CloudTransferQueue.RemoteAccess] = try storage.scopes(relative: "").map {
                    .init(namespace: $0.namespace, components: $0.components, writing: movingGoogleSource,
                          parentProviderID: storage.entryParentProviderID, directoryProviderID: storage.directoryProviderID)
                }
                // A complete private copy no longer reads the source tree.
                // Keep its exact admitted read footprint and account binding;
                // never rediscover ownership from a changed/missing source.
                if try movingGoogleSource || !PendingCrossCloudMove.hasFrozenCopy(job, root: roots.crossMoves) {
                    let boundPath = job.isGoogleNativeExport ? (path as NSString).deletingLastPathComponent : path
                    guard try await reservation(binding, boundPath, movingGoogleSource) == captured else { throw CloudConnection.failure("cloud_undo_changed") }
                }
                remote.append(contentsOf: captured)
                local.append(try Local(PendingCrossCloudMove.folder(job, root: roots.crossMoves), writing: false))
            } else {
                if !sourceLeafOnly { try await access(job.sourceEndpoint, job.sourceAccount, sourceParent, job.copyOnly != true) }
                if let path = job.sourcePath { try await access(job.sourceEndpoint, job.sourceAccount, path, job.copyOnly != true) }
            }
            if !bindings.contains(targetBinding) { bindings.append(targetBinding) }
            if let claims = try await independentTarget {
                remote.append(contentsOf: claims)
            } else {
                remote.append(contentsOf: try await targetClaims())
            }
        case .onlineMove(let job):
            kind = .relocation; id = job.id; source = job.sourceLocation; destination = job.destinationLocation
            try await access(job.endpoint, job.account, job.source.parentPath, true)
            if let uploaded = job.uploaded { try await access(uploaded.endpoint, uploaded.account, uploaded.current.parentPath, true) }
            if let bytes = job.local {
                let record = try JSONDecoder().decode(FileUndoRecord.self, from: bytes)
                local.append(try Local(record.destination.deletingLastPathComponent(), writing: true))
            }
        case .localMove(let job):
            kind = .localMove; id = job.id; source = job.original; destination = job.destinationLocation
            try await access(job.uploaded.endpoint, job.uploaded.account, job.uploaded.current.parentPath, true)
            try localMove(job.original, access: job.access)
        }
        var result = CloudTransferQueue.Request(kind: kind, checkpoint: id, bindings: bindings,
            source: source, destination: destination, remote: remote, local: local)
        result.intent = try intentDigest(checkpoint)
        try result.validate(); return result
    }
    /// Route only recovery shapes whose browser producers already use durable
    /// queue authority. Old/recursive journals retain their existing recovery.
    static func queueRecoveryEligible(_ checkpoint: Checkpoint, roots: Roots = .init(), client: ClientFactory) -> Bool {
        func supported(_ endpoint: String) -> Bool {
            guard let value = try? client(endpoint), value.clientID == endpoint else { return false }
            return value is OneDriveClient || (value as? CloudFileClient).map { ["drive", "onedrive", "dropbox"].contains($0.profile.kind) } == true
        }
        func flatContent(_ content: [String: String]) -> Bool {
            guard content.count == 1, let value = content[""], value.hasPrefix("sha256:"),
                  let bytes = Data(base64Encoded: String(value.dropFirst(7))), bytes.count == 32 else { return false }
            return true
        }
        func regularUpload(_ job: PendingCloudUpload.Job, root: URL) -> Bool {
            guard job.parentPath != nil, supported(job.endpoint),
                  job.moveIntent == nil || job.moveIntent?.access != nil else { return false }
            if let format = job.nativeTreePublication {
                guard format == 1, (try? client(job.endpoint)) is OneDriveClient, job.content[""] == "directory" else { return false }
                let staged = PendingCloudUpload.folder(job, root: root).appendingPathComponent("data").appendingPathComponent(job.name)
                guard let values = try? staged.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
                return values.isDirectory == true && values.isSymbolicLink != true
            }
            if let format = job.providerTreePublication {
                guard format == 1, job.nativeTreePublication == nil, let value = try? client(job.endpoint),
                      CommanderProviderSourceIdentity.supported(value) != nil, job.content[""] == "directory" else { return false }
                let staged = PendingCloudUpload.folder(job, root: root).appendingPathComponent("data").appendingPathComponent(job.name)
                guard let values = try? staged.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
                return values.isDirectory == true && values.isSymbolicLink != true
            }
            guard flatContent(job.content) else { return false }
            let staged = PendingCloudUpload.folder(job, root: root).appendingPathComponent("data").appendingPathComponent(job.name)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: staged.path) else { return false }
            return attributes[.type] as? FileAttributeType == .typeRegular
        }
        switch checkpoint {
        case .upload(let job): return regularUpload(job, root: roots.uploads)
        case .replacement(let job):
            let root = PendingCloudReplacement.folder(job, root: roots.replacements).appendingPathComponent("upload")
            if job.upload.nativeTreePublication != nil {
                return job.upload.nativeTreePublication == 1 && job.originalNativeVersion != nil &&
                    regularUpload(job.upload, root: root) && (job.moveIntent == nil || job.moveIntent?.access != nil)
            }
            if job.upload.providerTreePublication != nil {
                return job.upload.providerTreePublication == 1 && job.upload.nativeTreePublication == nil &&
                    job.originalProviderTree?.version == 1 && job.originalProviderID == job.originalProviderTree?.id &&
                    regularUpload(job.upload, root: root) && (job.moveIntent == nil || job.moveIntent?.access != nil)
            }
            return flatContent(job.originalContent) && regularUpload(job.upload, root: root) &&
                (job.moveIntent == nil || job.moveIntent?.access != nil)
        case .crossMove(let job):
            if job.relocationTarget != nil {
                return PendingCrossCloudMove.providerRelocationEligible(job) &&
                    (try? client(job.endpoint) as? CloudFileClient)?.profile.kind == job.providerSource?.provider
            }
            if job.googleNativeRelocation != nil {
                return PendingCrossCloudMove.googleRelocationEligible(job) &&
                    (try? client(job.endpoint) as? CloudFileClient)?.profile.kind == "drive"
            }
            if job.nativeAtomicMoveVersion != nil { return PendingNativeAtomicMove.eligible(job) && (try? client(job.endpoint)) is OneDriveClient }
            if let version = job.nativeNativeMoveQueueVersion {
                guard version == 1, job.nativeProviderMoveQueueVersion == nil, job.nativeMoveQueueVersion == nil, job.providerMoveQueueVersion == nil,
                      job.nativeTreePublication == 1, job.providerTreePublication == nil, job.copyOnly != true, job.singleFile == false,
                      job.copyVersionFormat == nil, job.providerSource == nil, (try? client(job.sourceEndpoint)) is OneDriveClient,
                      (try? client(job.endpoint)) is OneDriveClient, let proof = job.nativeSource, proof.version == 1,
                      proof.versions == job.version, proof.versions[job.sourceID] != nil, OneDriveStorageResolver.validID(proof.drive),
                      job.sourcePath != nil, job.parentPath != nil, let storage = job.nativeSourceStorage,
                      storage.directoryProviderID == job.sourceID, let parent = job.nativeSourceParentStorage,
                      parent.directoryProviderID == storage.entryParentProviderID else { return false }
                do { try storage.validate(); try parent.validate() } catch { return false }
                return job.replacing.map { job.nativeReplacingVersion?[$0.id] == job.replacingTag } ?? (job.nativeReplacingVersion == nil)
            }
            if let version = job.nativeProviderMoveQueueVersion {
                guard version == 1, job.nativeMoveQueueVersion == nil, job.providerMoveQueueVersion == nil,
                      job.providerTreePublication == 1, job.nativeTreePublication == nil, job.copyOnly != true,
                      job.singleFile == false, job.copyVersionFormat == nil, job.providerSource == nil,
                      let proof = job.nativeSource, proof.version == 1, proof.versions == job.version,
                      proof.versions[job.sourceID] != nil, OneDriveStorageResolver.validID(proof.drive),
                      (try? client(job.sourceEndpoint)) is OneDriveClient, let target = try? client(job.endpoint),
                      CommanderProviderSourceIdentity.supported(target) != nil, job.sourcePath != nil, job.parentPath != nil,
                      let storage = job.nativeSourceStorage, storage.directoryProviderID == job.sourceID,
                      let parent = job.nativeSourceParentStorage, parent.directoryProviderID == storage.entryParentProviderID else { return false }
                do { try storage.validate(); try parent.validate() } catch { return false }
                return job.replacing.map { $0.providerID == job.providerReplacingProof?.id } ?? (job.providerReplacingProof == nil)
            }
            if let version = job.nativeMoveQueueVersion {
                guard version == 1, job.nativeTreePublication == 1, job.singleFile == false, job.copyOnly != true,
                      job.copyVersionFormat == nil, job.sourcePath != nil, job.parentPath != nil,
                      job.providerSource?.version == 1, (try? client(job.endpoint)) is OneDriveClient,
                      let source = try? client(job.sourceEndpoint), CommanderProviderSourceIdentity.supported(source) != nil,
                      let storage = job.nativeSourceStorage, storage.directoryProviderID != nil,
                      let parent = job.nativeSourceParentStorage, parent.directoryProviderID != nil else { return false }
                do { try storage.validate(); try parent.validate() } catch { return false }
                return job.replacing.map { job.nativeReplacingVersion?[$0.id] == job.replacingTag } ?? (job.nativeReplacingVersion == nil)
            }
            if let version = job.providerMoveQueueVersion {
                guard version == 1, job.providerTreePublication == 1, job.nativeTreePublication == nil,
                      job.nativeMoveQueueVersion == nil, job.copyOnly != true, job.singleFile == false,
                      job.copyVersionFormat == nil, job.sourcePath != nil, job.parentPath != nil,
                      job.providerSource?.version == 1, let target = try? client(job.endpoint),
                      CommanderProviderSourceIdentity.supported(target) != nil,
                      let source = try? client(job.sourceEndpoint), CommanderProviderSourceIdentity.supported(source) != nil,
                      let storage = job.nativeSourceStorage, storage.directoryProviderID != nil,
                      let parent = job.nativeSourceParentStorage, parent.directoryProviderID != nil else { return false }
                do { try storage.validate(); try parent.validate() } catch { return false }
                return job.replacing.map { $0.providerID == job.providerReplacingProof?.id } ?? (job.providerReplacingProof == nil)
            }
            if job.providerTreePublication != nil {
                guard job.providerTreePublication == 1, job.nativeTreePublication == nil, job.copyOnly == true,
                      job.singleFile == false, job.copyVersionFormat == 1, job.copySourceLeafOnly == true,
                      job.sourcePath != nil, job.parentPath != nil,
                      supported(job.sourceEndpoint), let target = try? client(job.endpoint),
                      CommanderProviderSourceIdentity.supported(target) != nil,
                      let storage = job.nativeSourceStorage, storage.directoryProviderID != nil else { return false }
                do { try storage.validate() } catch { return false }
                return job.replacing.map { $0.providerID == job.providerReplacingProof?.id } ?? (job.providerReplacingProof == nil)
            }
            if job.nativeTreePublication == 1 && job.copyOnly == true {
                guard job.singleFile == false, job.copyVersionFormat == 1, job.copySourceLeafOnly == true,
                      job.sourcePath != nil, job.parentPath != nil, supported(job.sourceEndpoint),
                      (try? client(job.endpoint)) is OneDriveClient, let storage = job.nativeSourceStorage,
                      storage.directoryProviderID != nil else { return false }
                do { try storage.validate() } catch { return false }
                return job.replacing.map { job.nativeReplacingVersion?[$0.id] == job.replacingTag } ?? (job.nativeReplacingVersion == nil)
            }
            if job.isGoogleNativeExport {
                guard (try? client(job.sourceEndpoint) as? CloudFileClient)?.profile.kind == "drive",
                      let storage = job.nativeSourceStorage, storage.directoryProviderID != nil else { return false }
                do { try storage.validate() } catch { return false }
                if job.googleNativeMoveVersion != nil {
                    guard job.googleNativeMoveVersion == 1, job.copyOnly != true,
                          job.googleNativeExportRevision?.parents.first?.id == storage.directoryProviderID else { return false }
                }
            }
            return job.singleFile == true && job.replacing.map({ flatContent($0.content) }) != false &&
                job.sourcePath != nil && job.parentPath != nil && supported(job.sourceEndpoint) && supported(job.endpoint)
        default: return false
        }
    }
    private func intentDigest(_ checkpoint: Checkpoint) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let bytes: Data
        switch checkpoint {
        case .download(let job): bytes = try encoder.encode(job)
        case .upload(let job): bytes = try encoder.encode(job)
        case .replacement(let job): bytes = try encoder.encode(job)
        case .crossMove(let job): bytes = try encoder.encode(job)
        case .onlineMove(let job): bytes = try encoder.encode(job)
        case .localMove(let job): bytes = try encoder.encode(job)
        }
        return Data(SHA256.hash(data: bytes))
    }
    /// Read one exact owned native-tree checkpoint on crash recovery. Never
    /// enumerate every other job, contact a provider or grant mutation authority.
    func recoverProgress(_ request: CloudTransferQueue.Request) throws -> CloudTransferQueue.Progress? {
        if request.kind == .download {
            guard let intent = request.intent, let job = try CloudDownloadPublication.load(request.checkpoint, root: roots.downloads) else { return nil }
            guard intent == (try intentDigest(.download(job))) else { throw CloudConnection.failure("cloud_undo_changed") }
            return try CloudDownloadPublication.recoverReadingProgress(job, root: roots.downloads)
        }
        if request.kind == .crossCopy || request.kind == .crossMove {
            let folder = roots.crossMoves.appendingPathComponent(request.checkpoint.uuidString)
            // Only new native-tree producers reserve this exact private cache.
            // Legacy flat-copy journals retain their original permission and
            // recovery semantics; do not open them through the strict reader.
            guard request.local.contains(where: { !$0.writing && $0.path == folder.standardizedFileURL.path }) else { return nil }
            guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
            let job: PendingCrossCloudMove.Job
            do {
                let store = try CommanderPrivateStore(folder)
                guard let data = try store.read("job.json", maximum: 32 * 1024 * 1024) else { return nil }
                job = try JSONDecoder().decode(PendingCrossCloudMove.Job.self, from: data)
            }
            guard job.nativeTreePublication != nil || job.providerTreePublication != nil else { return nil }
            guard job.id == request.checkpoint, job.nativeTreePublication == 1 || job.providerTreePublication == 1,
                  (request.kind == .crossCopy && job.copyOnly == true) ||
                    (request.kind == .crossMove && job.copyOnly != true && (job.nativeMoveQueueVersion == 1 || job.providerMoveQueueVersion == 1 || job.nativeProviderMoveQueueVersion == 1 || job.nativeNativeMoveQueueVersion == 1)),
                  request.intent == (try intentDigest(.crossMove(job))) else { throw CloudConnection.failure("cloud_undo_changed") }
            guard let value = try PendingCrossCloudMove.treeProgressSnapshot(job, root: roots.crossMoves) else { return nil }
            return .init(phase: .preparing, bytes: value.bytes, total: value.total, files: value.files, fileTotal: value.fileTotal)
        }
        if request.kind == .replacement {
            let folder = roots.replacements.appendingPathComponent(request.checkpoint.uuidString)
            guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
            let job: PendingCloudReplacement.Job
            do {
                let store = try CommanderPrivateStore(folder)
                guard let data = try store.read("job.json", maximum: 32 * 1024 * 1024) else { return nil }
                job = try JSONDecoder().decode(PendingCloudReplacement.Job.self, from: data)
            }
            guard job.upload.nativeTreePublication != nil || job.upload.providerTreePublication != nil else { return nil }
            guard job.id == request.checkpoint, job.upload.nativeTreePublication == 1 || job.upload.providerTreePublication == 1,
                  request.intent == (try intentDigest(.replacement(job))) else { throw CloudConnection.failure("cloud_undo_changed") }
            guard let value = try PendingCloudUpload.treeProgressSnapshot(job.upload, root: folder.appendingPathComponent("upload")) else { return nil }
            return .init(phase: .preparing, bytes: value.bytes, total: value.total, files: value.files, fileTotal: value.fileTotal)
        }
        guard request.kind == .upload else { return nil }
        let folder = roots.uploads.appendingPathComponent(request.checkpoint.uuidString)
        guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
        let job: PendingCloudUpload.Job
        do {
            let store = try CommanderPrivateStore(folder)
            guard let data = try store.read("job.json", maximum: 32 * 1024 * 1024) else { return nil }
            job = try JSONDecoder().decode(PendingCloudUpload.Job.self, from: data)
        }
        if job.nativeTreePublication == nil, job.providerTreePublication == nil {
            guard let size = try PendingCloudUpload.acknowledgedFileSize(job, root: roots.uploads) else { return nil }
            guard job.id == request.checkpoint,
                  request.intent == (try intentDigest(.upload(job))) else { throw CloudConnection.failure("cloud_undo_changed") }
            return .init(phase: .verifying, bytes: size, total: size, files: 0, fileTotal: 1)
        }
        guard job.id == request.checkpoint, job.nativeTreePublication == 1 || job.providerTreePublication == 1,
              request.intent == (try intentDigest(.upload(job))) else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let value = try PendingCloudUpload.treeProgressSnapshot(job, root: roots.uploads) else { return nil }
        return .init(phase: .preparing, bytes: value.bytes, total: value.total, files: value.files, fileTotal: value.fileTotal)
    }
    private func checkpoint(_ request: CloudTransferQueue.Request) throws -> Checkpoint {
        switch request.kind {
        case .upload:
            guard let job = try PendingCloudUpload.pending(root: roots.uploads).first(where: { $0.id == request.checkpoint }) else { throw CloudTransferQueue.Failure.missing }
            return .upload(job)
        case .replacement:
            guard let job = try PendingCloudReplacement.pending(root: roots.replacements).first(where: { $0.id == request.checkpoint }) else { throw CloudTransferQueue.Failure.missing }
            return .replacement(job)
        case .crossMove, .crossCopy:
            guard let job = try PendingCrossCloudMove.pending(root: roots.crossMoves).first(where: { $0.id == request.checkpoint }) else { throw CloudTransferQueue.Failure.missing }
            return .crossMove(job)
        case .relocation:
            guard let job = try PendingOnlineMove.pending(root: roots.onlineMoves).first(where: { $0.id == request.checkpoint }) else { throw CloudTransferQueue.Failure.missing }
            return .onlineMove(job)
        case .localMove:
            guard let job = try PendingLocalCloudMove.pending(root: roots.localMoves).first(where: { $0.id == request.checkpoint }) else { throw CloudTransferQueue.Failure.missing }
            return .localMove(job)
        case .download:
            guard let job = try CloudDownloadPublication.load(request.checkpoint, root: roots.downloads) else { throw CloudTransferQueue.Failure.missing }
            return .download(job)
        }
    }
    func selectedDownloads(_ items: [(item: OneDriveItem, path: String?)], endpoint: String, account: String,
                           canonicalDirectory: String, move: Bool, jobs: [CloudTransferQueue.Job]) throws -> [(UUID, PendingCloudDownload.Job)]? {
        let binding = CloudTransferQueue.Binding(endpoint: endpoint, account: account)
        let directory = URL(fileURLWithPath: canonicalDirectory, isDirectory: true)
        let address = try CloudTransferQueue.LocalAccess(directory, writing: true)
        let paths = Set([canonicalDirectory, address.path, address.physical])
        let candidates = jobs.filter { job in
            job.request.kind == .download && job.request.bindings == [binding] &&
                job.state != .completed && job.state != .cancelled &&
                job.request.local.contains { $0.writing && (paths.contains($0.path) || paths.contains($0.physical)) }
        }
        guard !items.isEmpty, !candidates.isEmpty else { return nil }
        let plans = try candidates.map { row in
            guard case .download(let plan) = try checkpoint(row.request), let intent = row.request.intent,
                  try intentDigest(.download(plan)) == intent else { throw CloudConnection.failure("cloud_undo_changed") }
            return (row, plan.download)
        }
        var result: [(UUID, PendingCloudDownload.Job)] = []
        for (item, path) in items {
            let matches = plans.filter { _, saved in
                saved.endpoint == endpoint && saved.account == account &&
                    saved.matchesSelection(item, path: path) &&
                    (saved.move == true) == move && saved.directory.utf8.elementsEqual(canonicalDirectory.utf8)
            }
            guard let match = matches.first else { return nil }
            guard matches.count == 1, match.0.requested != .cancel, match.0.cancellationRecoveryRequired != true,
                  match.0.coldCancellationRecovery != true else { throw CloudTransferQueue.Failure.busy }
            result.append((match.0.id, match.1))
        }
        return result
    }

    func selectedCrossTransfers(_ items: [OneDriveItem], candidates: [CloudTransferQueue.Job],
                                source: CloudTransferQueue.Binding, target: CloudTransferQueue.Binding,
                                sourceClient: any CommanderOnlineClient, parent: String?, parentPath: String?,
                                pathBackedTarget: Bool, move: Bool) throws -> [UUID]? {
        guard !candidates.isEmpty else { return nil }
        let saved = try PendingCrossCloudMove.pending(root: roots.crossMoves)
        let plans = try candidates.map { row in
            guard let plan = saved.first(where: { $0.id == row.request.checkpoint }),
                  row.request.intent == (try intentDigest(.crossMove(plan))) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            return (row.id, plan)
        }.filter { _, plan in
            guard plan.sourceEndpoint == source.endpoint, plan.sourceAccount == source.account,
                  plan.endpoint == target.endpoint, plan.account == target.account,
                  (plan.copyOnly != true) == move else { return false }
            let samePath = parentPath.map { plan.parentPath?.utf8.elementsEqual($0.utf8) == true } ?? (plan.parentPath == nil)
            guard samePath else { return false }
            if let relocation = plan.googleNativeRelocation {
                // A Google relocation encodes the destination parent inside its
                // API request. A rename or recovery deletion has no folder move.
                return relocation.request.folderMove != nil
            }
            let sameParent = pathBackedTarget && parentPath != nil || plan.parent == parent
            return sameParent && (!move || PendingCrossCloudMove.historyActionKey(plan) == "move")
        }
        var ids: [UUID] = []
        for item in items {
            let sourcePath = try sourceClient.persistentPath(item.id)
            let matches = plans.filter { _, plan in
                guard plan.sourceName.utf8.elementsEqual(item.name.utf8) else { return false }
                let providerID = plan.providerSource?.id ?? plan.googleNativeRelocation?.request.objectID ??
                    plan.googleNativeExportRevision?.id ?? plan.sourceSelectionProviderID
                if let providerID, let savedPath = plan.sourcePath {
                    return item.providerID == providerID && sourcePath?.utf8.elementsEqual(savedPath.utf8) == true
                }
                // Native item IDs are stable. Legacy path-backed jobs without
                // an object ID can still resume through their transfer card.
                return plan.sourceID == item.id
            }
            guard let match = matches.first else { return nil }
            guard matches.count == 1 else { throw CloudTransferQueue.Failure.busy }
            ids.append(match.0)
        }
        return ids.isEmpty ? nil : ids
    }

    func selectedUploads(_ urls: [URL], candidates: [CloudTransferQueue.Job], target: CloudTransferQueue.Binding,
                         parent: String?, parentPath: String?, pathBackedTarget: Bool, move: Bool)
        async throws -> [(id: UUID, url: URL, upload: PendingCloudUpload.Job, intent: PendingCloudUpload.MoveIntent?)]? {
        func matchesPath(_ path: String, _ url: URL) -> Bool {
            url.isFileURL && CommanderLocalMoveAccess.spelling(path).utf8
                .elementsEqual(CommanderLocalMoveAccess.spelling(url.path).utf8)
        }
        let plans = try candidates.filter { row in
            urls.contains { matchesPath(row.request.source, $0) }
        }.compactMap { row -> (CloudTransferQueue.Job, Checkpoint, PendingCloudUpload.Job, PendingCloudUpload.MoveIntent?)? in
            let saved = try checkpoint(row.request)
            guard row.request.intent == (try intentDigest(saved)) else { throw CloudConnection.failure("cloud_undo_changed") }
            let upload: PendingCloudUpload.Job, intent: PendingCloudUpload.MoveIntent?
            switch saved {
            case .upload(let job): upload = job; intent = job.moveIntent
            case .replacement(let job): upload = job.upload; intent = job.moveIntent
            default: return nil
            }
            let samePath = parentPath.map { upload.parentPath?.utf8.elementsEqual($0.utf8) == true } ?? (upload.parentPath == nil)
            // Cloud browser folder IDs are process-local. Only a saved
            // provider directory proof can replace the old browser ID.
            let hasParentProof = pathBackedTarget && parent != nil && upload.parent != nil && parentPath != nil &&
                row.request.remote.contains { $0.writing && $0.parentProviderID != nil }
            guard upload.endpoint == target.endpoint, upload.account == target.account,
                  (upload.parent == parent || hasParentProof), samePath, (intent != nil) == move,
                  upload.archiveExtraction == nil, upload.providerTreeOwner == nil,
                  upload.actionKey == nil || upload.actionKey == "copy" else { return nil }
            return (row, saved, upload, intent)
        }
        var matches: [(UUID, URL, PendingCloudUpload.Job, PendingCloudUpload.MoveIntent?)] = []
        for url in urls {
            let matching = plans.filter { _, _, upload, intent in
                matchesPath(upload.source, url) && intent.map { matchesPath($0.original, url) } != false
            }
            guard let (row, saved, upload, intent) = matching.first else { return nil }
            guard matching.count == 1 else { throw CloudTransferQueue.Failure.busy }
            if pathBackedTarget && parent != nil {
                // Re-resolve the saved claims before resuming. Recreating the
                // directory at the same path must leave the job paused.
                guard try await request(saved) == row.request else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            matches.append((row.id, url, upload, intent))
        }
        return matches
    }

    private func singleFileSize(_ checkpoint: Checkpoint) -> Int64? {
        let upload: PendingCloudUpload.Job, root: URL
        switch checkpoint {
        case .upload(let job): upload = job; root = roots.uploads
        case .replacement(let job):
            upload = job.upload
            root = PendingCloudReplacement.folder(job, root: roots.replacements).appendingPathComponent("upload", isDirectory: true)
        case .crossMove(let job):
            guard job.singleFile == true else { return nil }
            let container = PendingCrossCloudMove.folder(job, root: roots.crossMoves)
            let nested = container.appendingPathComponent("upload")
            if let jobs = try? PendingCloudUpload.pending(root: nested), jobs.count == 1 {
                upload = jobs[0]; root = nested
            } else {
                let replacements = container.appendingPathComponent("replacement")
                guard let jobs = try? PendingCloudReplacement.pending(root: replacements), jobs.count == 1 else { return nil }
                upload = jobs[0].upload
                root = PendingCloudReplacement.folder(jobs[0], root: replacements).appendingPathComponent("upload")
            }
        default: return nil
        }
        guard upload.content.count == 1, upload.content[""] != nil,
              let attributes = try? FileManager.default.attributesOfItem(atPath:
                PendingCloudUpload.folder(upload, root: root).appendingPathComponent("data").appendingPathComponent(upload.name).path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.int64Value >= 0 else { return nil }
        return size.int64Value
    }
    /// Called only after explicit Cancel in a fresh context. It resolves
    /// provider outcomes without writes and can clean up proven local partials.
    /// Unknown commitment keeps its journal and reservations recoverable.
    func reconcileCancellation(_ request: CloudTransferQueue.Request) async throws -> CloudTransferQueue.Result? {
        do {
            return try await readCancellationOutcome(request)
        } catch let error as OneDriveFailure {
            switch error {
            case .signInRequired, .temporarilyUnavailable, .listingConnection:
                throw CloudTransferQueue.CancellationReadUnavailable(underlying: error)
            default:
                throw error
            }
        }
    }
    private func preserveCancellation(_ job: PendingCrossCloudMove.Job, after error: Error) throws -> Never {
        if job.replacing != nil {
            // An unfinished replacement with a protected backup can be
            // resumed explicitly once it is known not to have published.
            if HistoryFailure(error).providerKey == "remote_replace_recovery" ||
                (try? PendingCrossCloudMove.replacementReachedPublication(job, root: roots.crossMoves)) == false {
                throw error
            }
        }
        // An ambiguous published target does not settle the cancellation.
        throw CloudTransferQueue.CancellationReadUnavailable(underlying: error)
    }
    private func readCancellationOutcome(_ request: CloudTransferQueue.Request) async throws -> CloudTransferQueue.Result? {
        let saved = try checkpoint(request)
        switch saved {
        case .download(let job):
            guard request.intent == (try intentDigest(saved)) else { throw CloudTransferQueue.Failure.invalid }
            try await CloudDownloadPublication.checkTargetMount(job, root: roots.downloads)
            do {
                return try await CloudDownloadPublication.reconcileCancellation(job, root: roots.downloads) { retirement in
                    let source = try client(job.download.endpoint)
                    let identity = ObjectIdentifier(source)
                    guard activeClients.insert(identity).inserted else { throw CloudTransferQueue.Failure.busy }
                    defer { activeClients.remove(identity) }
                    func authority() async throws {
                        guard try await self.request(saved) == request else { throw CloudConnection.failure("cloud_undo_changed") }
                    }
                    let result = try await PendingOnlineMove.reconcileDownloadRetirement(retirement,
                        client: source, validateAuthority: authority)
                    try await authority()
                    return result
                }
            } catch {
                try await CloudDownloadPublication.checkTargetMount(job, root: roots.downloads)
                throw error
            }
        case .upload(let job) where job.providerTreePublication == 1 || job.nativeTreePublication == 1:
            return try await reconcileTreeLocalCancellation(saved, request: request)
        case .replacement(let job) where job.upload.providerTreePublication == 1 || job.upload.nativeTreePublication == 1:
            return try await reconcileTreeLocalCancellation(saved, request: request)
        default: break
        }
        if case .crossMove(let job) = saved, job.googleNativeRelocation != nil || job.relocationTarget != nil {
            guard request.kind == .crossMove, request.intent == (try intentDigest(saved)),
                  let cloud = try client(job.endpoint) as? CloudFileClient else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            try await validateBindings(request.bindings)
            let identity = ObjectIdentifier(cloud)
            guard activeClients.insert(identity).inserted else { throw CloudTransferQueue.Failure.busy }
            defer { activeClients.remove(identity) }
            func authority() async throws { guard try await self.request(saved) == request else { throw CloudConnection.failure("cloud_undo_changed") } }
            let receipt: CloudUndoPayload?
            if job.relocationTarget != nil {
                receipt = try await PendingCrossCloudMove.runProviderRelocation(job, client: cloud, root: roots.crossMoves,
                                                                             allowMutation: false, authority: authority)
            } else {
                receipt = try await PendingCrossCloudMove.runGoogleRelocation(job, client: cloud, root: roots.crossMoves,
                                                                             allowMutation: false, authority: authority)
            }
            guard let undo = receipt else { return nil }
            let action = PendingCrossCloudMove.historyActionKey(job)
            var record = CloudOperationRecord(action: L10n.get(action), source: request.source, destination: request.destination, actionKey: action)
            record.identifier = request.checkpoint.uuidString; record.undo = undo
            return .init(operations: [.cloud(record: record)])
        }
        if case .crossMove(let job) = saved, job.nativeAtomicMoveVersion != nil {
            guard request.kind == .crossMove, request.intent == (try intentDigest(saved)) else { throw CloudConnection.failure("cloud_undo_changed") }
            try await validateBindings(request.bindings)
            guard let native = try client(job.endpoint) as? OneDriveClient else { throw CloudConnection.failure("cloud_undo_changed") }
            let identity = ObjectIdentifier(native)
            guard !activeClients.contains(identity) else { throw CloudTransferQueue.Failure.busy }
            activeClients.insert(identity); defer { activeClients.remove(identity) }
            func authority() async throws { guard try await self.request(saved) == request else { throw CloudConnection.failure("cloud_undo_changed") } }
            guard let undo = try await PendingNativeAtomicMove.run(job, client: native, root: roots.crossMoves, allowMutation: false, authority: authority) else { return nil }
            let action = PendingNativeAtomicMove.actionKey(job)
            var record = CloudOperationRecord(action: L10n.get(action), source: request.source, destination: request.destination, actionKey: action)
            record.identifier = request.checkpoint.uuidString; record.undo = undo
            return .init(operations: [.cloud(record: record)])
        }
        if case .crossMove(let job) = saved, job.singleFile == true,
           (job.replacing == nil && job.privateUploadName != nil || job.replacing?.content[""]?.hasPrefix("sha256:") == true) {
            guard request.kind == (job.copyOnly == true ? .crossCopy : .crossMove),
                  request.intent == (try intentDigest(saved)) else { throw CloudConnection.failure("cloud_undo_changed") }
            try await validateBindings(request.bindings)
            let source = try client(job.sourceEndpoint), target = try client(job.endpoint)
            let identities: Set<ObjectIdentifier> = [ObjectIdentifier(source), ObjectIdentifier(target)]
            guard activeClients.isDisjoint(with: identities) else { throw CloudTransferQueue.Failure.busy }
            activeClients.formUnion(identities); defer { activeClients.subtract(identities) }
            func authority() async throws {
                guard try await self.request(saved) == request else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            do {
                let moved = request.kind == .crossMove && job.googleNativeMoveVersion == nil ? try await PendingCrossCloudMove.reconcileRetainedMove(job,
                    source: source, target: target, root: roots.crossMoves, validateAuthority: authority) : nil
                let undo: CloudUndoPayload
                let action: String
                if let moved { undo = moved; action = "move" }
                else {
                    let copy = job.replacing == nil ? try await PendingCrossCloudMove.reconcilePublishedFile(job, target: target,
                        root: roots.crossMoves, validateAuthority: authority) : try await PendingCrossCloudMove.reconcileFileReplacementBeforeSource(
                            job, target: target, root: roots.crossMoves, validateAuthority: authority)
                    guard let copy else { return nil }
                    if job.googleNativeMoveVersion == 1,
                       let confirmed = try await PendingCrossCloudMove.googleMoveReceipt(job, uploaded: copy, source: source, target: target, root: roots.crossMoves,
                                                                                   mayMutate: false, validateAuthority: authority) {
                        undo = confirmed; action = "move"
                    } else {
                        undo = copy; action = "copy"
                    }
                }
                var record = CloudOperationRecord(action: L10n.get(action), source: request.source, destination: request.destination, actionKey: action)
                record.identifier = request.checkpoint.uuidString; record.undo = undo
                return .init(operations: [.cloud(record: record)])
            } catch where request.kind == .crossMove && (target is OneDriveClient || CommanderProviderSourceIdentity.supported(target) != nil) {
                try preserveCancellation(job, after: error)
            }
        }
        if request.kind == .crossCopy, case .crossMove(let job) = saved, job.providerTreePublication == 1 || job.nativeTreePublication == 1 {
            guard request.intent == (try intentDigest(saved)) else { throw CloudConnection.failure("cloud_undo_changed") }
            try await validateBindings(request.bindings)
            let target = try client(job.endpoint), identity = ObjectIdentifier(target)
            guard !activeClients.contains(identity) else { throw CloudTransferQueue.Failure.busy }
            activeClients.insert(identity); defer { activeClients.remove(identity) }
            func authority() async throws {
                guard try await self.request(saved) == request else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            let recovered: CloudUndoPayload?
            if let native = target as? OneDriveClient { recovered = try await PendingCrossCloudMove.reconcileNativeTargetCommit(job, target: native, root: roots.crossMoves, validateAuthority: authority) }
            else { recovered = try await PendingCrossCloudMove.reconcilePublishedCopy(job, target: target, root: roots.crossMoves, validateAuthority: authority) }
            guard let undo = recovered else { return nil }
            try await authority()
            var record = CloudOperationRecord(action: L10n.get("copy"), source: request.source, destination: request.destination, actionKey: "copy")
            record.identifier = request.checkpoint.uuidString; record.undo = undo
            return .init(operations: [.cloud(record: record)])
        }
        if request.kind == .crossMove, case .crossMove(let job) = saved,
           (job.providerTreePublication == 1 && (job.replacing != nil || job.providerMoveQueueVersion == 1 || job.nativeProviderMoveQueueVersion == 1)) ||
           (job.nativeTreePublication == 1 && (job.nativeMoveQueueVersion == 1 || job.nativeNativeMoveQueueVersion == 1)) {
            guard request.intent == (try intentDigest(saved)) else { throw CloudConnection.failure("cloud_undo_changed") }
            try await validateBindings(request.bindings)
            let source = try client(job.sourceEndpoint), target = try client(job.endpoint)
            let identities: Set<ObjectIdentifier> = [ObjectIdentifier(source), ObjectIdentifier(target)]
            guard activeClients.isDisjoint(with: identities) else { throw CloudTransferQueue.Failure.busy }
            activeClients.formUnion(identities); defer { activeClients.subtract(identities) }
            func authority() async throws { guard try await self.request(saved) == request else { throw CloudConnection.failure("cloud_undo_changed") } }
            do {
                let moved = try await PendingCrossCloudMove.reconcileRetainedMove(job, source: source, target: target,
                    root: roots.crossMoves, validateAuthority: authority)
                let undo: CloudUndoPayload
                let action: String
                if let moved { undo = moved; action = "move" }
                else {
                    let copied: CloudUndoPayload?
                    if let native = target as? OneDriveClient { copied = try await PendingCrossCloudMove.reconcileNativeTargetCommit(job, target: native, root: roots.crossMoves, validateAuthority: authority) }
                    else if job.replacing != nil { copied = try await PendingCrossCloudMove.reconcileReplacementBeforeSource(job, target: target, root: roots.crossMoves, validateAuthority: authority) }
                    else { copied = try await PendingCrossCloudMove.reconcilePublishedCopy(job, target: target, root: roots.crossMoves, validateAuthority: authority) }
                    guard let copied else { return nil }
                    undo = copied; action = "copy"
                }
                try await authority()
                var record = CloudOperationRecord(action: L10n.get(action), source: request.source, destination: request.destination, actionKey: action)
                record.identifier = request.checkpoint.uuidString; record.undo = undo
                return .init(operations: [.cloud(record: record)])
            } catch where job.providerMoveQueueVersion == 1 {
                try preserveCancellation(job, after: error)
            }
        }
        if request.kind != .crossMove { return try await reconcileLocalCancellation(saved, request: request) }
        guard case .crossMove(let job) = saved else { return nil }
        if job.nativeMoveQueueVersion != 1 && job.providerMoveQueueVersion != 1 && job.nativeProviderMoveQueueVersion != 1 && job.nativeNativeMoveQueueVersion != 1 {
            guard job.singleFile == true, job.copyOnly != true else { return nil }
            let source = try client(job.sourceEndpoint)
            guard source is OneDriveClient || CommanderProviderSourceIdentity.supported(source) != nil else { return nil }
        }
        let pending = try PendingOnlineMove.pending(root: PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("move"))
        guard !pending.isEmpty else { return nil }
        guard request.intent == (try intentDigest(saved)) else { throw CloudConnection.failure("cloud_undo_changed") }
        try await validateBindings(request.bindings)
        let source = try client(job.sourceEndpoint), target = try client(job.endpoint)
        let identities: Set<ObjectIdentifier> = [ObjectIdentifier(source), ObjectIdentifier(target)]
        guard activeClients.isDisjoint(with: identities) else { throw CloudTransferQueue.Failure.busy }
        activeClients.formUnion(identities); defer { activeClients.subtract(identities) }
        func authority() async throws {
            guard try await self.request(saved) == request else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        guard let undo = try await PendingCrossCloudMove.reconcileRetainedMove(job, source: source, target: target,
            root: roots.crossMoves, validateAuthority: authority) else { return nil }
        try await authority()
        var record = CloudOperationRecord(action: L10n.get("move"), source: request.source, destination: request.destination, actionKey: "move")
        record.identifier = request.checkpoint.uuidString; record.undo = undo
        return .init(operations: [.cloud(record: record)])
    }
    /// Typed directory upload/replacement cancellation. It may recover a
    /// verified target-only COPY or an already-retained local MOVE; it never
    /// uploads or starts retaining the local source during reconciliation.
    private func reconcileTreeLocalCancellation(_ saved: Checkpoint, request: CloudTransferQueue.Request) async throws -> CloudTransferQueue.Result? {
        let upload: PendingCloudUpload.Job, uploads: URL, moves: URL
        let replacement: PendingCloudReplacement.Job?, intent: PendingCloudUpload.MoveIntent?
        switch saved {
        case .upload(let job):
            upload = job; uploads = roots.uploads; intent = job.moveIntent; replacement = nil
            moves = PendingCloudUpload.folder(job, root: roots.uploads).appendingPathComponent("move")
        case .replacement(let job):
            upload = job.upload; intent = job.moveIntent; replacement = job
            uploads = PendingCloudReplacement.folder(job, root: roots.replacements).appendingPathComponent("upload")
            moves = PendingCloudReplacement.folder(job, root: roots.replacements).appendingPathComponent("move")
        default: throw CloudConnection.failure("cloud_undo_changed")
        }
        guard (upload.providerTreePublication == 1 && upload.nativeTreePublication == nil) || (upload.nativeTreePublication == 1 && upload.providerTreePublication == nil),
              request.intent == (try intentDigest(saved)) else { throw CloudConnection.failure("cloud_undo_changed") }
        try await validateBindings(request.bindings)
        let target = try client(upload.endpoint), identity = ObjectIdentifier(target)
        let cloud = CommanderProviderSourceIdentity.supported(target)
        guard (upload.nativeTreePublication == 1 ? target is OneDriveClient : cloud != nil), !activeClients.contains(identity) else { throw CloudTransferQueue.Failure.busy }
        activeClients.insert(identity); defer { activeClients.remove(identity) }
        func authority() async throws { guard try await self.request(saved) == request else { throw CloudConnection.failure("cloud_undo_changed") } }
        try await authority()
        var sourceScope: CommanderLocalMoveAccess.Lease?
        defer { sourceScope?.close() }
        if let intent {
            guard let access = intent.access else { throw CloudConnection.failure("cloud_move_source_reselect") }
            sourceScope = try access.open(for: URL(fileURLWithPath: intent.original))
        }
        let pending = try PendingLocalCloudMove.pending(root: moves)
        guard pending.count <= 1, intent != nil || pending.isEmpty else { throw CloudConnection.failure("cloud_undo_changed") }
        let undo: CloudUndoPayload, action: String
        if let move = pending.first {
            guard let intent, move.original == intent.original, move.access == intent.access,
                  move.fingerprint == intent.fingerprint, move.destinationLocation == intent.destination else { throw CloudConnection.failure("cloud_undo_changed") }
            let expected: CloudUndoPayload?
            if let replacement, let native = target as? OneDriveClient {
                expected = try await PendingCloudReplacement.reconcileNativeTargetCommit(replacement, client: native, root: roots.replacements, validateAuthority: authority)
            } else if let replacement { expected = try PendingCloudReplacement.providerCompletion(replacement, root: roots.replacements) }
            else { expected = try PendingCloudUpload.completionOwnership(upload, root: uploads) }
            guard expected == move.uploaded else { throw CloudConnection.failure("cloud_undo_changed") }
            if SafeFileOperations.exists(move.recovery) {
                undo = try await PendingLocalCloudMove.resume(move, client: target, allowRetention: false, validateDestination: authority)
                action = "move"
            } else {
                guard let owned = expected else { throw CloudConnection.failure("cloud_undo_changed") }
                try await PersistentOnlineUndo.verifyUploadedFolder(owned, client: target)
                let current = try await target.restoreReference(owned.current.id, path: owned.current.path)
                try await PersistentOnlineUndo.verifyPrevious(owned, client: target, current: current)
                undo = owned; action = "copy"
            }
        } else {
            let owned: CloudUndoPayload?
            if let native = target as? OneDriveClient {
                if let replacement { owned = try await PendingCloudReplacement.reconcileNativeTargetCommit(replacement, client: native, root: roots.replacements, validateAuthority: authority) }
                else { owned = try await PendingCloudUpload.reconcilePublishedNativeDirectory(upload, client: native, root: uploads, validate: authority) }
            } else if let replacement {
                owned = try await PendingCloudReplacement.reconcileTargetCommit(replacement, client: target, root: roots.replacements, validateAuthority: authority)
            } else if let cloud {
                owned = try await PendingCloudUpload.reconcilePublishedProviderDirectory(upload, client: cloud, root: uploads, validate: authority)
            } else { throw CloudConnection.failure("cloud_undo_changed") }
            guard let owned else { return nil }
            undo = owned; action = intent == nil ? upload.actionKey ?? "copy" : "copy"
        }
        try await authority()
        var record = CloudOperationRecord(action: L10n.get(action), source: request.source, destination: request.destination, actionKey: action)
        record.identifier = request.checkpoint.uuidString; record.undo = undo
        return .init(operations: [.cloud(record: record)])
    }
    private func reconcileLocalCancellation(_ saved: Checkpoint, request: CloudTransferQueue.Request) async throws -> CloudTransferQueue.Result? {
        let upload: PendingCloudUpload.Job, uploads: URL, moves: URL, intent: PendingCloudUpload.MoveIntent?
        let replacement: PendingCloudReplacement.Job?
        switch saved {
        case .upload(let job):
            upload = job; uploads = roots.uploads; intent = job.moveIntent; replacement = nil
            moves = PendingCloudUpload.folder(job, root: roots.uploads).appendingPathComponent("move")
        case .replacement(let job):
            upload = job.upload; intent = job.moveIntent; replacement = job
            uploads = PendingCloudReplacement.folder(job, root: roots.replacements).appendingPathComponent("upload")
            moves = PendingCloudReplacement.folder(job, root: roots.replacements).appendingPathComponent("move")
        default: return nil
        }
        let pending = try PendingLocalCloudMove.pending(root: moves)
        guard pending.count <= 1, intent != nil || pending.isEmpty else { throw CloudConnection.failure("cloud_undo_changed") }
        let singleFile = upload.content.count == 1 && upload.content[""]?.hasPrefix("sha256:") == true
        guard !pending.isEmpty || singleFile else { return nil }
        guard request.intent == (try intentDigest(saved)) else { throw CloudConnection.failure("cloud_undo_changed") }
        try await validateBindings(request.bindings)
        let target = try client(upload.endpoint), identity = ObjectIdentifier(target)
        let providerSupportsProof = CommanderProviderSourceIdentity.supported(target) != nil
        guard !activeClients.contains(identity) else { throw CloudTransferQueue.Failure.busy }
        activeClients.insert(identity); defer { activeClients.remove(identity) }
        func authority() async throws {
            guard try await self.request(saved) == request else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        func result(_ undo: CloudUndoPayload, action: String) -> CloudTransferQueue.Result {
            var record = CloudOperationRecord(action: L10n.get(action), source: request.source, destination: request.destination, actionKey: action)
            record.identifier = request.checkpoint.uuidString; record.undo = undo
            return .init(operations: [.cloud(record: record)])
        }
        func reconcileCopy() async throws -> CloudTransferQueue.Result? {
            guard singleFile, target is OneDriveClient || providerSupportsProof else { return nil }
            let undo: CloudUndoPayload?
            if let replacement {
                guard replacement.originalContent.count == 1,
                      replacement.originalContent[""]?.hasPrefix("sha256:") == true else { return nil }
                undo = try await PendingCloudReplacement.reconcileFileTargetCommit(
                    replacement, client: target, root: roots.replacements, validateAuthority: authority)
            } else {
                undo = try await PendingCloudUpload.reconcileFileCommit(
                    upload, client: target, root: uploads, validateAuthority: authority)
            }
            guard let undo else { return nil }
            return result(undo, action: intent == nil ? upload.actionKey ?? "copy" : "copy")
        }
        try await authority()
        guard let move = pending.first else { return try await reconcileCopy() }
        guard let intent, let access = intent.access,
              move.original == intent.original, move.fingerprint == intent.fingerprint, move.access == access,
              move.destinationLocation == intent.destination,
              move.uploaded.endpoint == upload.endpoint, move.uploaded.account == upload.account,
              let ownership = try PendingCloudUpload.completionOwnership(upload, root: uploads),
              move.uploaded.current == ownership.current,
              move.uploaded.kind == (replacement == nil ? "remove" : "replacement") else { throw CloudConnection.failure("cloud_undo_changed") }
        if let replacement {
            guard move.uploaded.previous?.content == replacement.originalContent else { throw CloudConnection.failure("cloud_undo_changed") }
            if let id = replacement.originalProviderID {
                guard move.uploaded.previous?.providerID == id else { throw CloudConnection.failure("cloud_undo_changed") }
            }
        }
        if let replacement {
            if target is OneDriveClient {
                guard move.uploaded.previous?.id == replacement.originalID else { throw CloudConnection.failure("cloud_undo_changed") }
            } else if providerSupportsProof {
                guard let originalID = replacement.originalProviderID,
                      move.uploaded.previous?.providerID == originalID else { throw CloudConnection.failure("cloud_undo_changed") }
            }
        }
        let original = URL(fileURLWithPath: intent.original), scope = try access.open(for: URL(fileURLWithPath: intent.original))
        defer { scope.close() }
        if !SafeFileOperations.exists(move.recovery) {
            guard try await CommanderLocalMoveAccess.fingerprint(original) == intent.fingerprint,
                  try await RemoteContent.snapshotAsync(original) == upload.content else { throw CloudConnection.failure("cloud_undo_changed") }
            return try await reconcileCopy()
        }
        let undo = try await PendingLocalCloudMove.resume(move, client: target, allowRetention: false, validateDestination: authority)
        try await authority()
        return result(undo, action: "move")
    }
    func execute(_ request: CloudTransferQueue.Request, progress: @escaping @MainActor (CloudTransferQueue.Progress) -> Void) async throws -> CloudTransferQueue.Result {
        let saved = try checkpoint(request)
        if case .download(let job) = saved {
            // A detached mount can change how Foundation resolves the
            // destination path. Check the saved mount before re-resolving it.
            guard request.intent == (try intentDigest(saved)) else { throw CloudTransferQueue.Failure.invalid }
            try await CloudDownloadPublication.checkTargetMount(job, root: roots.downloads)
        }
        guard try await self.request(saved) == request else { throw CloudConnection.failure("cloud_undo_changed") }
        try await validateBindings(request.bindings)
        var clients: [String: any CommanderOnlineClient] = [:]
        var identities = Set<ObjectIdentifier>()
        for binding in request.bindings {
            guard clients[binding.endpoint] == nil else { throw CloudConnection.failure("cloud_undo_account") }
            let value = try client(binding.endpoint)
            guard value.clientID == binding.endpoint, try await value.accountIdentity() == binding.account else { throw CloudConnection.failure("cloud_undo_account") }
            clients[binding.endpoint] = value; identities.insert(ObjectIdentifier(value))
        }
        guard activeClients.isDisjoint(with: identities) else { throw CloudTransferQueue.Failure.busy }
        activeClients.formUnion(identities)
        defer {
            activeClients.subtract(identities)
            for value in clients.values {
                if let value = value as? CloudFileClient { value.transferProgress = nil }
                if let value = value as? RemoteFileClient { value.transferProgress = nil }
                if let value = value as? OneDriveClient { value.transferProgress = nil }
            }
        }
        var singleSize = singleFileSize(saved)
        let crossSingle: Bool, metadataRelocation: Bool
        if case .crossMove(let job) = saved {
            crossSingle = job.singleFile == true
            metadataRelocation = job.nativeAtomicMoveVersion == 2 || job.googleNativeRelocation != nil ||
                job.relocationTarget != nil
        } else { crossSingle = false; metadataRelocation = false }
        let metadataFileRelocation = metadataRelocation && crossSingle
        let providerReadsVerifyContent = metadataRelocation || request.kind == .upload || request.kind == .replacement
        let acknowledgedSize: Int64?
        if case .upload(let job) = saved {
            acknowledgedSize = try PendingCloudUpload.acknowledgedFileSize(job, root: roots.uploads)
        } else { acknowledgedSize = nil }
        if let acknowledgedSize { singleSize = acknowledgedSize }
        var transferred = acknowledgedSize ?? 0
        var treeState: PendingCloudUpload.TreeProgress?
        var suppressProviderProgress = false
        func reportVerification() {
            let hasFileCount = singleSize != nil || metadataFileRelocation
            progress(.init(phase: .verifying, bytes: treeState?.bytes ?? transferred, total: treeState?.total ?? singleSize,
                files: treeState?.files ?? (hasFileCount ? 0 : nil), fileTotal: treeState?.fileTotal ?? (hasFileCount ? 1 : nil)))
        }
        func reportTree(_ value: PendingCloudUpload.TreeProgress) {
            treeState = value
            let phase: CloudTransferQueue.Progress.Phase
            switch value.phase {
            case .preparing: phase = .preparing
            case .uploading: phase = .uploading
            case .verifying: phase = .verifying
            case .publishing: phase = .publishing
            }
            progress(.init(phase: phase, bytes: value.bytes, total: value.total, files: value.files, fileTotal: value.fileTotal))
        }
        if case .upload(let job) = saved, let initial = try PendingCloudUpload.treeProgressSnapshot(job, root: roots.uploads) { reportTree(initial) }
        if case .replacement(let job) = saved, let initial = try PendingCloudUpload.treeProgressSnapshot(job.upload,
            root: PendingCloudReplacement.folder(job, root: roots.replacements).appendingPathComponent("upload")) { reportTree(initial) }
        if case .crossMove(let job) = saved, let initial = try PendingCrossCloudMove.treeProgressSnapshot(job, root: roots.crossMoves) { reportTree(initial) }
        for value in clients.values {
            let callback: (String, Int64, Int64) -> Void = { phase, bytes, total in
                // Once the destination is published, provider downloads
                // only verify the move. They must not change its UI phase.
                guard !suppressProviderProgress else { return }
                if acknowledgedSize != nil {
                    reportVerification()
                    return
                }
                let uploading = phase.lowercased().contains("upload")
                // A local upload or metadata relocation reads provider contents
                // only to verify them. Report the operation's confirmed progress.
                if providerReadsVerifyContent && !uploading {
                    reportVerification()
                    return
                }
                let verifying = phase.lowercased().contains("verify")
                // A frozen single-file cross move learns its actual staged
                // byte total from the upload, not a stale source-listing hint.
                if crossSingle && singleSize == nil && uploading && total >= 0 { singleSize = total }
                if let tree = treeState {
                    // Only the tree checkpoint can advance cumulative counts.
                    // The per-file callback still identifies an active upload.
                    progress(.init(phase: uploading ? .uploading : .verifying,
                        bytes: tree.bytes, total: tree.total, files: tree.files, fileTotal: tree.fileTotal))
                } else if let size = singleSize {
                    // Reading an old replacement or verifying the upload is
                    // not additional copied data. Only upload observations
                    // advance this single-file counter; completion still
                    // requires the executor's verified receipt.
                    if uploading { transferred = max(transferred, min(size, max(0, bytes))) }
                    progress(.init(phase: uploading ? .uploading : verifying ? .verifying : .reading,
                        bytes: transferred, total: size, files: 0, fileTotal: 1))
                } else {
                    // A tree's per-file callback is not its overall total.
                    progress(.init(phase: uploading ? .uploading : verifying ? .verifying : .reading,
                                   bytes: max(0, bytes), total: nil))
                }
            }
            if let value = value as? CloudFileClient { value.transferProgress = callback }
            if let value = value as? RemoteFileClient { value.transferProgress = callback }
            if let value = value as? OneDriveClient { value.transferProgress = callback }
        }
        func endpoint(_ key: String) throws -> any CommanderOnlineClient {
            guard let value = clients[key] else { throw CloudConnection.failure("cloud_undo_account") }; return value
        }
        // Flat cross-cloud moves already have a preparing card on first
        // start. On retry, preserve its saved progress until the executor
        // reports whether it is transferring data or verifying a published
        // destination. A staged local file alone proves neither.
        if acknowledgedSize != nil {
            reportVerification()
        } else if treeState == nil && request.kind != .download &&
                    !(request.kind == .crossMove && crossSingle && !metadataFileRelocation) {
            progress(.init(phase: .preparing, total: singleSize, files: singleSize == nil && !metadataFileRelocation ? nil : 0,
                           fileTotal: singleSize == nil && !metadataFileRelocation ? nil : 1))
        }
        try Task.checkCancellation()
        // Re-resolve the admitted provider directory at publication/retention
        // boundaries as well as at worker start. Equal destination bytes in a
        // substituted directory are not authority to remove a local source.
        func validateBeforeRetention() async throws {
            // Downloads already reported the exact local publication as retaining.
            if request.kind != .download { reportVerification() }
            // Before destructive source retention, Pause/Cancel must abort the
            // provider reads promptly and leave the visible source untouched.
            guard try await self.request(saved) == request else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        func validateCompletion() async throws {
            reportVerification()
            // After verified publication/retention, a late Cancel cannot discard
            // its receipt. Only this bounded final read ignores cancellation.
            try await Task { @MainActor in
                guard try await self.request(saved) == request else { throw CloudConnection.failure("cloud_undo_changed") }
            }.value
        }
        let undo: CloudUndoPayload?, key: String
        switch saved {
        case .download(let job):
            do {
                let operations = try await CloudDownloadPublication.resume(job, client: endpoint(job.download.endpoint),
                    root: roots.downloads, progress: { value in
                        if value.phase == .retaining { suppressProviderProgress = true }
                        progress(value)
                    }, checkpoint: downloadCheckpoint,
                    validateAuthority: validateBeforeRetention, nasFault: downloadNASFault)
                let completed = try CloudDownloadPublication.completedProgress(job, root: roots.downloads)
                progress(completed)
                return .init(operations: operations, completedProgress: completed)
            } catch {
                try await CloudDownloadPublication.checkTargetMount(job, root: roots.downloads)
                throw error
            }
        case .upload(let job):
            let value = try endpoint(job.endpoint)
            key = job.moveIntent == nil ? job.actionKey ?? "copy" : "move"
            if job.moveIntent == nil {
                undo = try await PendingCloudUpload.resume(job, client: value, root: roots.uploads,
                    validateAuthority: validateBeforeRetention, allowCopyWithoutUndo: key == "copy", treeProgress: reportTree)
            }
            else { undo = try await PendingCloudUpload.resumeMove(job, client: value, root: roots.uploads, validateDestination: validateBeforeRetention, treeProgress: reportTree) }
        case .replacement(let job):
            let value = try endpoint(job.upload.endpoint); key = job.moveIntent == nil ? "copy" : "move"
            if job.moveIntent != nil { undo = try await PendingCloudReplacement.resumeMove(job, client: value, root: roots.replacements, validateDestination: validateBeforeRetention, treeProgress: reportTree) }
            else {
                let result = try await PendingCloudReplacement.resume(job, client: value, root: roots.replacements, validateAuthority: validateBeforeRetention, treeProgress: reportTree)
                if job.upload.providerTreePublication == 1 {
                    guard let saved = try PendingCloudReplacement.providerCompletion(job, root: roots.replacements) else { throw CloudConnection.failure("cloud_undo_changed") }
                    undo = saved
                } else { undo = try PersistentOnlineUndo.replacement(value, record: result, account: job.upload.account) }
            }
        case .crossMove(let job):
            key = PendingCrossCloudMove.historyActionKey(job)
            undo = try await PendingCrossCloudMove.resume(job, source: endpoint(job.sourceEndpoint), target: endpoint(job.endpoint),
                root: roots.crossMoves, validateDestination: validateBeforeRetention, checkpoint: { point in
                    if point == "source-verifying" {
                        suppressProviderProgress = true
                        if crossSingle {
                            singleSize = singleSize ?? self.singleFileSize(saved)
                            transferred = singleSize ?? transferred
                        }
                        reportVerification()
                    }
                    self.crossCheckpoint?(point)
                }, treeProgress: reportTree)
        case .onlineMove(let job):
            key = "move"
            undo = try await PendingOnlineMove.resume(job, client: endpoint(job.endpoint), targetClient: job.uploaded.map { try endpoint($0.endpoint) }, validateAuthority: validateBeforeRetention)
        case .localMove(let job):
            key = "move"
            undo = try await PendingLocalCloudMove.resume(job, client: endpoint(job.uploaded.endpoint), validateDestination: validateBeforeRetention)
        }
        // Pending* journals retain recovery ownership if authority changed
        // during I/O. Do not publish a success receipt for another directory.
        // This is a boundary check, not an atomic provider-ID-targeted write.
        try await validateCompletion()
        if crossSingle { singleSize = singleSize ?? singleFileSize(saved) }
        var record = CloudOperationRecord(action: L10n.get(key), source: request.source, destination: request.destination, actionKey: key)
        record.identifier = request.checkpoint.uuidString; record.undo = undo
        if case .upload(let job) = saved, let archive = job.archiveRecord(undo: undo) { record = archive }
        progress(.init(phase: .verifying, bytes: treeState?.bytes ?? singleSize ?? 0, total: treeState?.total ?? singleSize,
                       files: treeState?.files ?? (singleSize == nil && !metadataFileRelocation ? nil : 1), fileTotal: treeState?.fileTotal ?? (singleSize == nil && !metadataFileRelocation ? nil : 1)))
        return .init(operations: [.cloud(record: record)])
    }
    /// The host commits history + queue completion ID atomically in its durable
    /// history store. Only after that succeeds may the provider journal go away.
    /// A failure/retry here must deduplicate the same stable queue ID in history.
    func commitCompleted(_ queue: CloudTransferQueue, id: UUID,
                         history: (UUID, [OperationType]) throws -> Void) async throws {
        guard let job = queue.snapshot().first(where: { $0.id == id }), job.state == .completed,
              let receipt = try queue.result(id) else { throw CloudTransferQueue.Failure.busy }
        let operations: [OperationType]
        if let failure = job.failure ?? job.previousFailure {
            let earlier = EarlierTransferFailure(failure: failure)
            operations = receipt.operations.map {
                switch $0 {
                case .cloud(var record):
                    record.earlierTransferFailure = earlier
                    return .cloud(record: record)
                case .copy(let records):
                    records.forEach { $0.earlierTransferFailure = earlier }
                    return .copy(files: records)
                default: return $0
                }
            }
        } else { operations = receipt.operations }
        try history(id, operations)
        // Missing after an earlier successful cleanup is idempotent. Malformed
        // journals are still errors and never silently deleted.
        let saved: Checkpoint
        do { saved = try checkpoint(job.request) }
        catch CloudTransferQueue.Failure.missing {
            try queue.acknowledgeHistory(id)
            return
        }
        // The authenticated, request-bound receipt already proves completed
        // provider work. Cleanup only removes this immutable local checkpoint;
        // it must work offline or after sign-out without re-querying provider
        // paths that may legitimately have changed since completion.
        guard let admitted = job.request.intent, try intentDigest(saved) == admitted else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        switch saved {
        case .download(let job): try CloudDownloadPublication.finish(job, root: roots.downloads)
        case .upload(let job): try PendingCloudUpload.finish(job, root: roots.uploads)
        case .replacement(let job): try PendingCloudReplacement.finish(job, root: roots.replacements)
        case .crossMove(let job): try PendingCrossCloudMove.finish(job, root: roots.crossMoves)
        case .onlineMove(let job): try PendingOnlineMove.finish(job, root: roots.onlineMoves)
        case .localMove(let job): try PendingLocalCloudMove.finish(job, root: roots.localMoves)
        }
        // The card must retain ownership until both durable History and
        // journal cleanup have succeeded. Otherwise Remove Completed could
        // orphan a journal that the legacy recovery UI might replay.
        try queue.acknowledgeHistory(id)
    }
}

/// Application-lifetime owner. Pane navigation never owns a worker or a
/// completion receipt, and reopening a pane cannot replay an admitted journal.
@MainActor final class CommanderCloudTransferSession {
    let queue: CloudTransferQueue
    private let checkpoints: CloudTransferCheckpoints
    private let history: (UUID, [OperationType]) throws -> Void
    private var completionTask: Task<Void, Never>?
    var changed: (([CloudTransferQueue.Job], Int, Bool) -> Void)?
    var completionFailed: ((Error) -> Void)?

    init(directory: URL, checkpoints: CloudTransferCheckpoints,
         coordinator: CommanderTransferCoordinator? = nil,
         peerConflict: @escaping (CloudTransferQueue.Request) -> Bool = { _ in false },
         history: @escaping (UUID, [OperationType]) throws -> Void) throws {
        self.checkpoints = checkpoints; self.history = history
        queue = try CloudTransferQueue(directory: directory, coordinator: coordinator, peerConflict: peerConflict,
            recoverProgress: checkpoints.recoverProgress, reconcileCancellation: checkpoints.reconcileCancellation,
            validateBindings: checkpoints.validateBindings, execute: checkpoints.execute)
        queue.changed = { [weak self] jobs, limit, failed in
            guard let self else { return }
            self.changed?(jobs, limit, failed)
            self.finalizeCompletions()
        }
    }
    func owns(_ checkpoint: UUID) -> Bool {
        queue.ownsCheckpoint(checkpoint)
    }
    var blocksForegroundMutation: Bool {
        queue.storeFailed || queue.snapshot().contains { job in
            job.state != .cancelled && !(job.state == .completed && job.historyCommitted == true)
        }
    }
    @discardableResult func admit(_ checkpoint: CloudTransferCheckpoints.Checkpoint, recovering: Bool = false) async throws -> UUID {
        guard !queue.isRetired(checkpoint.identifier) else { throw queue.storeFailed ? CloudTransferQueue.Failure.store : CloudTransferQueue.Failure.duplicate }
        let request = try await checkpoints.request(checkpoint)
        if let existing = queue.snapshot().first(where: { $0.request.checkpoint == request.checkpoint && $0.request.kind == request.kind }) {
            guard existing.request == request, existing.state != .cancelled else { throw CloudConnection.failure("cloud_undo_changed") }
            if [.paused, .failed].contains(existing.state) { try queue.resume(existing.id) }
            return existing.id
        }
        return try queue.enqueue(request, recovering: recovering)
    }
    /// Match the original selection before conflict handling. The persisted
    /// publication keeps its chosen name and any existing replacement proof.
    func continueDownloads(_ items: [OneDriveItem], client: any CommanderOnlineClient,
                           destination: URL, binding: FileDropDestination, move: Bool) async throws -> UUID? {
        guard !queue.storeFailed else { throw CloudTransferQueue.Failure.store }
        let snapshot = queue.snapshot()
        guard snapshot.contains(where: { $0.request.kind == .download && $0.state != .completed && $0.state != .cancelled }) else { return nil }
        let canonicalDirectory = try await Task.detached {
            guard binding.isCurrent, let path = realpath(destination.path, nil) else { throw CommanderArchiveFailure.destinationChanged }
            defer { free(path) }
            return String(cString: path)
        }.value
        try Task.checkCancellation()
        let account = try await client.accountIdentity()
        try Task.checkCancellation()
        let selection = try items.map { (item: $0, path: try client.persistentPath($0.id)) }
        guard let plans = try checkpoints.selectedDownloads(selection, endpoint: client.clientID, account: account,
            canonicalDirectory: canonicalDirectory, move: move, jobs: queue.snapshot()) else { return nil }
        try await Task.detached {
            for (_, plan) in plans {
                let original = try PendingCloudDownload.destination(plan)
                guard binding.isCurrent, binding.matchesDirectory(original) else { throw CommanderArchiveFailure.destinationChanged }
            }
        }.value
        return try continueSelection(plans.map { $0.0 })
    }

    func continueCrossTransfers(_ items: [OneDriveItem], source: CloudTransferQueue.Binding,
                                target: CloudTransferQueue.Binding, sourceClient: any CommanderOnlineClient,
                                client: any CommanderOnlineClient,
                                parent: String?, move: Bool) async throws -> UUID? {
        guard !queue.storeFailed else { throw CloudTransferQueue.Failure.store }
        guard sourceClient.clientID == source.endpoint, client.clientID == target.endpoint else {
            throw CloudConnection.failure("cloud_undo_account")
        }
        let kind: CloudTransferQueue.Kind = move ? .crossMove : .crossCopy
        func candidates() -> [CloudTransferQueue.Job] {
            queue.snapshot().filter { job in
                job.request.kind == kind && job.state != .completed && job.state != .cancelled &&
                    job.request.bindings.contains(source) && job.request.bindings.contains(target)
            }
        }
        guard !items.isEmpty, !candidates().isEmpty else { return nil }
        let parentPath = try await client.durablePath(parent)
        try Task.checkCancellation()
        guard let ids = try checkpoints.selectedCrossTransfers(items, candidates: candidates(),
            source: source, target: target, sourceClient: sourceClient, parent: parent, parentPath: parentPath,
            pathBackedTarget: client is CloudFileClient, move: move) else { return nil }
        return try continueSelection(ids)
    }

    func continueUploads(_ urls: [URL], target: CloudTransferQueue.Binding, client: any CommanderOnlineClient,
                         parent: String?, move: Bool, sourceIsCurrent: ((URL) -> Bool)? = nil) async throws -> UUID? {
        guard !queue.storeFailed else { throw CloudTransferQueue.Failure.store }
        guard client.clientID == target.endpoint else { throw CloudConnection.failure("cloud_undo_account") }
        func candidates() -> [CloudTransferQueue.Job] {
            queue.snapshot().filter {
                [.upload, .replacement].contains($0.request.kind) && $0.state != .completed && $0.state != .cancelled &&
                    $0.request.bindings == [target]
            }
        }
        guard !urls.isEmpty, !candidates().isEmpty else { return nil }
        let parentPath = try await client.durablePath(parent)
        try Task.checkCancellation()
        guard let matches = try await checkpoints.selectedUploads(urls, candidates: candidates(), target: target,
            parent: parent, parentPath: parentPath,
            pathBackedTarget: CommanderProviderSourceIdentity.supported(client) != nil, move: move) else { return nil }
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { for url in scoped { url.stopAccessingSecurityScopedResource() } }
        var identities: [(URL, SelectedFileIdentity)] = []
        for match in matches {
            let url = match.url
            guard sourceIsCurrent?(url) != false else { throw CloudConnection.failure("remote_changed") }
            let identity = try SelectedFileIdentity(at: url)
            if let intent = match.intent {
                guard let access = intent.access else { throw CloudConnection.failure("remote_changed") }
                let lease = try access.open(for: url)
                defer { lease.close() }
                guard try await CommanderLocalMoveAccess.fingerprint(url) == intent.fingerprint else {
                    throw CloudConnection.failure("remote_changed")
                }
            } else {
                guard try await RemoteContent.snapshotAsync(url) == match.upload.content else {
                    throw CloudConnection.failure("remote_changed")
                }
            }
            identities.append((url, identity))
        }
        guard identities.allSatisfy({ url, identity in identity.matches(url) && sourceIsCurrent?(url) != false }) else {
            throw CloudConnection.failure("remote_changed")
        }
        return try continueSelection(matches.map(\.id))
    }

    private func continueSelection(_ ids: [UUID]) throws -> UUID? {
        try Task.checkCancellation()
        guard !queue.storeFailed else { throw CloudTransferQueue.Failure.store }
        let current = Dictionary(uniqueKeysWithValues: queue.snapshot().map { ($0.id, $0) })
        let identifiers = Set(ids)
        for id in identifiers {
            guard let job = current[id], job.state != .cancelled, job.requested != .cancel,
                  job.cancellationRecoveryRequired != true, job.coldCancellationRecovery != true else { throw CloudTransferQueue.Failure.busy }
        }
        for id in identifiers {
            if let state = current[id]?.state, [.paused, .failed].contains(state) { try queue.resume(id) }
        }
        return ids.first
    }

    func refresh() {
        queue.reconsider()
        finalizeCompletions()
    }
    func finalizeCompletions() {
        guard !queue.storeFailed, completionTask == nil,
              queue.snapshot().contains(where: { $0.state == .completed && $0.historyCommitted != true }) else { return }
        completionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.completionTask = nil }
            var attempted = Set<UUID>()
            while !self.queue.storeFailed,
                  let job = self.queue.snapshot().first(where: { $0.state == .completed && $0.historyCommitted != true && !attempted.contains($0.id) }) {
                attempted.insert(job.id)
                do { try await self.checkpoints.commitCompleted(self.queue, id: job.id, history: self.history) }
                catch { self.completionFailed?(error) }
            }
        }
    }
}

// Queue reservations stay with the scheduler adapter; the online journal
// engines can still be built and tested independently of the queue.
extension PendingCrossCloudMove {
    /// Native revisions remain distinct from downloaded content hashes. Only
    /// the exact saved native root/drive/children may satisfy source retention.
    private static func nativeSourceMoveReservations(_ job: Job, source: any CommanderOnlineClient, root: URL) async throws -> [CloudTransferQueue.RemoteAccess] {
        guard (job.nativeProviderMoveQueueVersion == 1 && job.providerTreePublication == 1 && job.nativeTreePublication == nil && job.nativeNativeMoveQueueVersion == nil) ||
                (job.nativeNativeMoveQueueVersion == 1 && job.nativeTreePublication == 1 && job.providerTreePublication == nil && job.nativeProviderMoveQueueVersion == nil),
              job.nativeMoveQueueVersion == nil, job.providerMoveQueueVersion == nil, job.copyOnly != true,
              job.copyVersionFormat == nil, job.singleFile == false, job.providerSource == nil,
              let native = source as? OneDriveClient, let proof = job.nativeSource, proof.version == 1,
              proof.versions == job.version, let originalTag = job.version[job.sourceID],
              OneDriveStorageResolver.validID(proof.drive), let path = job.sourcePath,
              let storage = job.nativeSourceStorage, storage.directoryProviderID == job.sourceID,
              storage.entryProviderID == job.sourceID, let parent = job.nativeSourceParentStorage,
              parent.directoryProviderID == storage.entryParentProviderID,
              source.clientID == job.sourceEndpoint, try await source.accountIdentity() == job.sourceAccount else { throw CloudConnection.failure("cloud_undo_changed") }
        try storage.validate(); try parent.validate()
        let freshParent = try await native.storageEntry(String((path as NSString).deletingLastPathComponent.drop(while: { $0 == "/" })))
        var savedParent = parent, actualParent = freshParent
        savedParent.aliases = nil; actualParent.aliases = nil
        guard savedParent == actualParent else { throw CloudConnection.failure("cloud_undo_changed") }
        let aliases = Set(((parent.aliases ?? []) + (storage.aliases ?? [])).map(\.namespace))
        let admitted = aliases.union([parent.namespace, storage.namespace])
        guard Set((freshParent.aliases ?? []).map(\.namespace)).isSubset(of: admitted) else { throw CloudConnection.failure("cloud_undo_changed") }
        let moves = try PendingOnlineMove.pending(root: folder(job, root: root).appendingPathComponent("move"))
        guard moves.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        let item = try await native.metadata(job.sourceID)
        guard item.id == job.sourceID, item.isFolder, item.remoteItem == nil, item.root == nil, item.deleted == nil,
              item.parentReference?.driveId == proof.drive, item.parentReference?.id == storage.entryParentProviderID else { throw CloudConnection.failure("cloud_undo_changed") }
        var retained = false
        if let move = moves.first {
            guard move.endpoint == job.sourceEndpoint, move.account == job.sourceAccount, move.providerSource == nil,
                  move.nativeSource?.version == 1, move.nativeSource?.drive == proof.drive, move.nativeSource?.versions == job.version,
                  move.source.id == job.sourceID, move.tag == originalTag, move.source.path == path,
                  move.source.name == job.sourceName, move.source.parent == storage.entryParentProviderID,
                  move.source.content == (try nativeMoveContent(job, root: root)), move.local == nil,
                  move.sourceLocation == job.sourceLocation, move.destinationLocation == job.destinationLocation,
                  let uploaded = move.uploaded, uploaded.endpoint == job.endpoint, uploaded.account == job.account,
                  uploaded.current.content == move.source.content else { throw CloudConnection.failure("cloud_undo_changed") }
            if job.nativeNativeMoveQueueVersion == 1 { try validateNativeSourcePublication(job, uploaded: uploaded, root: root) }
            else { try validateProviderMovePublication(job, uploaded: uploaded, root: root) }
            if item.name == move.recoveryName {
                let versions = try await native.remoteSnapshot(item)
                guard versions[item.id] == item.eTag,
                      try CloudUndoPayload.FolderRetirement.childDigest(versions, root: item.id) == CloudUndoPayload.FolderRetirement.childDigest(job.version, root: job.sourceID),
                      try await CommanderOnlineTools.contentSnapshot(native, item: item) == move.source.content,
                      // A child can appear while the tree bytes are being
                      // read. Recheck raw IDs/revisions after that read;
                      // two snapshots taken before it cannot bind the proof.
                      try await native.remoteSnapshot(item) == versions else { throw CloudConnection.failure("cloud_undo_changed") }
                let retainedPath = try await native.durablePath(item.id)
                guard let retainedPath else { throw CloudConnection.failure("cloud_undo_changed") }
                let actual = try await native.storageEntry(String(retainedPath.drop(while: { $0 == "/" })))
                guard actual.namespace == storage.namespace, actual.entryProviderID == job.sourceID,
                      actual.entryParentProviderID == storage.entryParentProviderID,
                      actual.components.dropLast() == storage.components.dropLast(),
                      Set((actual.aliases ?? []).map(\.namespace)).isSubset(of: admitted) else { throw CloudConnection.failure("cloud_undo_changed") }
                retained = true
            }
        }
        if !retained {
            guard item.name == job.sourceName, item.eTag == originalTag,
                  try await native.remoteSnapshot(item) == job.version,
                  try await native.storageEntry(String(path.drop(while: { $0 == "/" }))) == storage else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        guard try await native.accountIdentity() == job.sourceAccount else { throw CloudConnection.failure("cloud_undo_account") }
        var scopes: [CloudTransferQueue.RemoteAccess] = [
            .init(namespace: parent.namespace, components: parent.components, writing: true,
                  parentProviderID: parent.entryParentProviderID, directoryProviderID: parent.directoryProviderID),
            .init(namespace: storage.namespace, components: Array(storage.components.dropLast()), writing: true,
                  directoryProviderID: storage.entryParentProviderID)
        ]
        scopes += try storage.scopes(relative: "").map { .init(namespace: $0.namespace, components: $0.components, writing: true,
            parentProviderID: storage.entryParentProviderID, directoryProviderID: storage.directoryProviderID) }
        scopes += aliases.sorted().map { .init(namespace: $0, components: [], writing: true) }
        return scopes.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
    /// The immutable write footprint survives only our own verified source
    /// retention. A missing source name or matching bytes is never a phase
    /// marker. Aliased storage namespaces are reserved conservatively while a
    /// directory move owns their objects; those locks grant no file ownership.
    static func moveSourceReservations(_ job: Job, source: any CommanderOnlineClient, root: URL = directory) async throws -> [CloudTransferQueue.RemoteAccess] {
        if job.nativeProviderMoveQueueVersion != nil || job.nativeNativeMoveQueueVersion != nil { return try await nativeSourceMoveReservations(job, source: source, root: root) }
        guard (job.nativeMoveQueueVersion == 1 && job.nativeTreePublication == 1 && job.providerMoveQueueVersion == nil) ||
                (job.providerMoveQueueVersion == 1 && job.providerTreePublication == 1 && job.nativeMoveQueueVersion == nil),
              job.copyOnly != true,
              job.copyVersionFormat == nil, job.singleFile == false, job.version[""] == "directory",
              let cloud = CommanderProviderSourceIdentity.supported(source), let proof = job.providerSource,
              let storage = job.nativeSourceStorage, let parent = job.nativeSourceParentStorage,
              storage.directoryProviderID != nil, parent.directoryProviderID != nil,
              let path = job.sourcePath, source.clientID == job.sourceEndpoint,
              try await source.accountIdentity() == job.sourceAccount else { throw CloudConnection.failure("cloud_undo_changed") }
        try storage.validate(); try parent.validate()
        guard proof.version == 1, proof.provider == cloud.profile.kind, proof.namespace == storage.namespace,
              proof.parentID == storage.entryParentProviderID, proof.entryID == storage.entryProviderID else { throw CloudConnection.failure("cloud_undo_changed") }
        let relativeParent = String((path as NSString).deletingLastPathComponent.drop(while: { $0 == "/" }))
        let freshParent = try await cloud.storageEntry(relativeParent)
        var canonicalParent = parent, canonicalFreshParent = freshParent
        canonicalParent.aliases = nil; canonicalFreshParent.aliases = nil
        guard canonicalParent == canonicalFreshParent else { throw CloudConnection.failure("cloud_undo_changed") }
        let aliases = Set(((parent.aliases ?? []) + (storage.aliases ?? [])).map(\.namespace))
        let admittedNamespaces = aliases.union([parent.namespace, storage.namespace])
        guard Set((freshParent.aliases ?? []).map(\.namespace)).isSubset(of: admittedNamespaces) else { throw CloudConnection.failure("cloud_undo_changed") }
        let saved = try PendingOnlineMove.pending(root: folder(job, root: root).appendingPathComponent("move"))
        guard saved.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        var retained = false
        if let move = saved.first {
            guard move.endpoint == job.sourceEndpoint, move.account == job.sourceAccount, move.nativeSource == nil,
                  move.providerSource == proof, move.tag == proof.rootVersion, move.source.path == job.sourcePath,
                  move.source.name == job.sourceName, move.source.content == job.version, move.local == nil,
                  move.sourceLocation == job.sourceLocation, move.destinationLocation == job.destinationLocation,
                  let uploaded = move.uploaded, uploaded.endpoint == job.endpoint, uploaded.account == job.account,
                  uploaded.current.content == job.version else { throw CloudConnection.failure("cloud_undo_changed") }
            try uploaded.validate()
            if job.providerMoveQueueVersion == 1 { try validateProviderMovePublication(job, uploaded: uploaded, root: root) }
            var parentID = move.source.parent
            if let id = parentID { parentID = try await source.restoreReference(id, path: move.source.parentPath).id }
            let listing = try await source.toolChildren(of: parentID)
            if let item = listing.first(where: { $0.name == move.recoveryName }) {
                _ = try await CommanderProviderSourceIdentity.verify(proof, item: item, client: cloud, originalVersion: false)
                let retainedPath = try await source.durablePath(item.id)
                guard let retainedPath else { throw CloudConnection.failure("cloud_undo_changed") }
                let actual = try await cloud.storageEntry(String(retainedPath.drop(while: { $0 == "/" })))
                guard actual.namespace == storage.namespace, actual.components.dropLast() == storage.components.dropLast(),
                      Set((actual.aliases ?? []).map(\.namespace)).isSubset(of: admittedNamespaces),
                      try await CommanderOnlineTools.contentSnapshot(source, item: item) == job.version else { throw CloudConnection.failure("cloud_undo_changed") }
                retained = true
            }
        }
        if !retained {
            guard try await cloud.storageEntry(String(path.drop(while: { $0 == "/" }))) == storage else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        guard try await source.accountIdentity() == job.sourceAccount else { throw CloudConnection.failure("cloud_undo_account") }
        var scopes: [CloudTransferQueue.RemoteAccess] = [
            .init(namespace: parent.namespace, components: parent.components, writing: true,
                  parentProviderID: parent.entryParentProviderID, directoryProviderID: parent.directoryProviderID),
            .init(namespace: storage.namespace, components: Array(storage.components.dropLast()), writing: true,
                  directoryProviderID: storage.entryParentProviderID)
        ]
        scopes += try storage.scopes(relative: "").map { .init(namespace: $0.namespace, components: $0.components, writing: true,
            parentProviderID: storage.entryParentProviderID, directoryProviderID: storage.directoryProviderID) }
        scopes += aliases.sorted().map { .init(namespace: $0, components: [], writing: true) }
        return scopes.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}
#endif
