#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import Darwin
import CryptoKit

/// Replacement intent is durable before the old object is displaced. Recovery
/// accepts only the recorded old version or its unique verified recovery name.
/// Uploads use the same non-overwriting, restartable journal as ordinary copies.
@MainActor enum PendingCloudReplacement {
    struct Job: Codable {
        let id: UUID
        let upload: PendingCloudUpload.Job
        let originalID: String
        let originalPath: String?
        let originalTag: String
        let originalContent: [String: String]
        var originalNativeVersion: [String: String]? = nil
        var originalProviderID: String? = nil
        var originalProviderTree: CloudUndoPayload.ProviderSourceProof? = nil
        var moveIntent: PendingCloudUpload.MoveIntent? = nil
        var recoveryName: String { ".OpenCommander-Replaced-" + id.uuidString }
    }
    private static var active = Set<UUID>()
    nonisolated static var directory: URL {
        CommanderCloudJournalLocation.directory("CloudReplacements")
    }
    static func folder(_ job: Job, root: URL) -> URL { root.appendingPathComponent(job.id.uuidString, isDirectory: true) }
    static func pending(root: URL = directory) throws -> [Job] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).compactMap { entry in
            guard UUID(uuidString: entry.lastPathComponent) != nil else { return nil }
            let manifest = entry.appendingPathComponent("job.json")
            guard FileManager.default.fileExists(atPath: manifest.path) else { return nil }
            let data = try Data(contentsOf: manifest)
            guard data.count <= 32 * 1024 * 1024 else { throw CloudConnection.failure("cloud_undo_changed") }
            let job = try JSONDecoder().decode(Job.self, from: data)
            guard job.id.uuidString == entry.lastPathComponent, OneDriveClient.validName(job.upload.name) else { throw CloudConnection.failure("cloud_undo_changed") }
            return job
        }
    }
    static func prepare(_ source: URL, sourceLocation: String, existing: OneDriveItem,
                        client: any CommanderOnlineClient, parent: String?, moveOriginal: URL? = nil,
                        moveDestination: String? = nil, moveAccess: CommanderLocalMoveAccess? = nil,
                        moveFingerprint: Data? = nil, nativeTreePublication: Bool = false, providerTreePublication: Bool = false,
                        expectedProviderOriginal: CloudUndoPayload.ProviderSourceProof? = nil, root: URL = directory) async throws -> Job {
        guard moveOriginal != nil || (moveAccess == nil && moveFingerprint == nil) else { throw CloudConnection.failure("remote_changed") }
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
        let account = try await client.accountIdentity()
        guard source.lastPathComponent == existing.name, let tag = existing.eTag,
              try await client.metadata(existing.id).eTag == tag,
              try await client.children(of: parent).contains(where: { $0.id == existing.id }) else { throw CloudConnection.failure("cloud_undo_changed") }
        let originalProviderID = try CommanderProviderObjectID.capture(existing, client: client)
        try CommanderProviderObjectID.verify(originalProviderID, item: try await client.metadata(existing.id), client: client)
        let providerOriginal: CloudUndoPayload.ProviderSourceProof?
        if providerTreePublication {
            guard !nativeTreePublication, let cloud = CommanderProviderSourceIdentity.supported(client) else { throw CloudConnection.failure("cloud_undo_changed") }
            providerOriginal = try await CommanderProviderSourceIdentity.capture(existing, client: cloud, stable: true)
            guard expectedProviderOriginal == nil || expectedProviderOriginal == providerOriginal else { throw CloudConnection.failure("cloud_undo_changed") }
        } else { guard expectedProviderOriginal == nil else { throw CloudConnection.failure("cloud_undo_changed") }; providerOriginal = nil }
        let nativeVersion = client is OneDriveClient ? try await client.remoteSnapshot(existing) : nil
        let original = try await CommanderOnlineTools.contentSnapshot(client, item: existing)
        if let nativeVersion {
            guard nativeVersion[existing.id] == tag, try await client.remoteSnapshot(existing) == nativeVersion else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        let id = UUID(), container = root.appendingPathComponent(".preparing-" + UUID().uuidString)
        // Publish under its final UUID directory only after every component exists.
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: container) } }
        let upload = try await PendingCloudUpload.prepare(source, source: sourceLocation, client: client, parent: parent,
            account: account, nativeTreePublication: nativeTreePublication, providerTreePublication: providerTreePublication, root: container.appendingPathComponent("upload"))
        var job = Job(id: id, upload: upload, originalID: existing.id, originalPath: try client.persistentPath(existing.id),
                      originalTag: tag, originalContent: original)
        job.originalNativeVersion = nativeVersion
        job.originalProviderID = originalProviderID
        job.originalProviderTree = providerOriginal
        if let moveOriginal {
            guard let moveDestination, moveOriginal.isFileURL, moveOriginal.path != "/",
                  try await RemoteContent.snapshotAsync(moveOriginal) == upload.content else { throw CloudConnection.failure("cloud_undo_changed") }
            let fingerprint = try await CommanderLocalMoveAccess.fingerprint(moveOriginal)
            guard fingerprint == sourceFingerprint else { throw CloudConnection.failure("remote_changed") }
            job.moveIntent = .init(original: moveOriginal.path, fingerprint: fingerprint, destination: moveDestination,
                access: access)
        }
        try CommanderPrivateStore(container).write(try JSONEncoder().encode(job), name: "job.json", maximum: 32 * 1024 * 1024)
        try FileManager.default.moveItem(at: container, to: folder(job, root: root))
        published = true
        return job
    }
    private struct NativeBackupProof: Codable, Equatable {
        let job: UUID
        let id, parent, drive: String
        let versions: [String: String]
    }
    private static func nativeBackup(_ job: Job, item: OneDriveItem, parent: String?, client: OneDriveClient) async throws -> NativeBackupProof {
        let actualParent = try await client.metadata(parent), current = try await client.metadata(item.id)
        guard current.id == job.originalID, current.name == job.recoveryName,
              current.parentReference?.id == actualParent.id,
              let drive = current.parentReference?.driveId, drive == actualParent.parentReference?.driveId,
              actualParent.isFolder, actualParent.remoteItem == nil, actualParent.deleted == nil,
              current.remoteItem == nil, current.deleted == nil, current.root == nil,
              current.isFolder == (job.originalContent[""] == "directory"), let tag = current.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
        let versions = try await client.remoteSnapshot(current)
        guard versions[current.id] == tag else { throw CloudConnection.failure("cloud_undo_changed") }
        if let baseline = job.originalNativeVersion {
            guard baseline.count <= 100_000, baseline[job.originalID] == job.originalTag,
                  try CloudUndoPayload.FolderRetirement.childDigest(baseline, root: job.originalID) == CloudUndoPayload.FolderRetirement.childDigest(versions, root: job.originalID) else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        guard try await CommanderOnlineTools.contentSnapshot(client, item: current) == job.originalContent,
              try await client.remoteSnapshot(current) == versions,
              try await client.accountIdentity() == job.upload.account else { throw CloudConnection.failure("cloud_undo_changed") }
        return .init(job: job.id, id: current.id, parent: actualParent.id, drive: drive, versions: versions)
    }
    static func resume(_ job: Job, client: any CommanderOnlineClient, root: URL = directory,
                       validateAuthority: @escaping () async throws -> Void = {},
                       treeProgress: @escaping (PendingCloudUpload.TreeProgress) -> Void = { _ in }) async throws -> CommanderOnlineTools.Replacement {
        guard active.insert(job.id).inserted else { throw CloudConnection.failure("cloud_undo_changed") }
        defer { active.remove(job.id) }
        if let format = job.upload.nativeTreePublication {
            guard format == 1, client is OneDriveClient, let baseline = job.originalNativeVersion,
                  baseline[job.originalID] == job.originalTag else { throw CloudConnection.failure("cloud_undo_changed") }
        }
        if let format = job.upload.providerTreePublication {
            guard format == 1, job.upload.nativeTreePublication == nil, job.originalProviderTree != nil,
                  CommanderProviderSourceIdentity.supported(client) != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        } else { guard job.originalProviderTree == nil else { throw CloudConnection.failure("cloud_undo_changed") } }
        guard client.clientID == job.upload.endpoint, try await client.accountIdentity() == job.upload.account else { throw CloudConnection.failure("cloud_undo_account") }
        var parent = job.upload.parent
        if let id = parent { parent = try await client.restoreReference(id, path: job.upload.parentPath).id }
        let listing = try await client.children(of: parent)
        var backup = listing.first { $0.name == job.recoveryName }
        if backup == nil {
            let original = try await client.restoreReference(job.originalID, path: job.originalPath)
            try CommanderProviderObjectID.verify(job.originalProviderID, item: original, client: client)
            guard original.name == job.upload.name, original.eTag == job.originalTag,
                  try await CommanderOnlineTools.contentSnapshot(client, item: original) == job.originalContent,
                  !listing.contains(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.recoveryName) }) else { throw CloudConnection.failure("cloud_undo_changed") }
            if let nativeVersion = job.originalNativeVersion {
                guard client is OneDriveClient, try await client.remoteSnapshot(original) == nativeVersion else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            if let proof = job.originalProviderTree, let cloud = CommanderProviderSourceIdentity.supported(client) {
                _ = try await CommanderProviderSourceIdentity.verify(proof, item: original, client: cloud, originalVersion: true)
            }
            try Task.checkCancellation()
            try await validateAuthority()
            try await client.move(original, parent: parent, name: job.recoveryName)
            backup = try await client.children(of: parent).first { $0.name == job.recoveryName }
        }
        guard let backup, try await CommanderOnlineTools.contentSnapshot(client, item: backup) == job.originalContent else { throw CloudConnection.failure("cloud_undo_changed") }
        try CommanderProviderObjectID.verify(job.originalProviderID, item: backup, client: client)
        let providerBackup: CloudUndoPayload.ProviderSourceProof?
        if let proof = job.originalProviderTree, let cloud = CommanderProviderSourceIdentity.supported(client) {
            providerBackup = try await CommanderProviderSourceIdentity.verify(proof, item: backup, client: cloud, originalVersion: false)
        } else { providerBackup = nil }
        let nativeStore: CommanderPrivateStore?, nativeProof: NativeBackupProof?
        if let native = client as? OneDriveClient {
            let proof = try await nativeBackup(job, item: backup, parent: parent, client: native)
            let store = try CommanderPrivateStore(folder(job, root: root))
            if let data = try store.read("native-backup-v1.json", maximum: 32 * 1024 * 1024) {
                guard try JSONDecoder().decode(NativeBackupProof.self, from: data) == proof else { throw CloudConnection.failure("cloud_undo_changed") }
            } else { try store.write(JSONEncoder().encode(proof), name: "native-backup-v1.json", maximum: 32 * 1024 * 1024) }
            nativeStore = store; nativeProof = proof
        } else { nativeStore = nil; nativeProof = nil }
#if DEBUG && targetEnvironment(macCatalyst)
        if CommanderRuntimeHooks.isMacUITestHost, let fixture = AppDelegate.macUITestRoot {
            let pause = fixture.appendingPathComponent("PauseCloudReplacementAfterBackup")
            if FileManager.default.fileExists(atPath: pause.path) {
                try Data(job.id.uuidString.utf8).write(to: fixture.appendingPathComponent("CloudReplacementReady.txt"), options: .atomic)
                while FileManager.default.fileExists(atPath: pause.path) { try await Task.sleep(nanoseconds: 250_000_000) }
            }
        }
#endif
        try await validateAuthority()
        let ownership = try await PendingCloudUpload.resume(job.upload, client: client, root: folder(job, root: root).appendingPathComponent("upload"), validateAuthority: validateAuthority, treeProgress: treeProgress)
        guard try await client.accountIdentity() == job.upload.account,
              let replacement = try await client.children(of: parent).first(where: { $0.name == job.upload.name }),
              try await CommanderOnlineTools.contentSnapshot(client, item: replacement) == job.upload.content,
              try await CommanderOnlineTools.contentSnapshot(client, item: backup) == job.originalContent else { throw CloudConnection.failure("cloud_undo_changed") }
        if let native = client as? OneDriveClient, let nativeProof {
            try nativeStore?.validateRoot()
            guard try await nativeBackup(job, item: backup, parent: parent, client: native) == nativeProof else { throw CloudConnection.failure("cloud_undo_changed") }
            if job.upload.content.count == 1, job.upload.content[""]?.hasPrefix("sha256:") == true {
                // Matching bytes at the final name can belong to a different
                // upload. Never turn an ambiguous retry into a destructive
                // replacement Undo without a receipt for this exact object.
                guard let ownership, ownership.current.id == replacement.id,
                      ownership.current.id != backup.id else { throw CloudConnection.failure("cloud_undo_changed") }
            }
        }
        if CommanderProviderSourceIdentity.supported(client) != nil {
            guard let ownership else { throw CloudConnection.failure("cloud_undo_changed") }
            try CommanderProviderObjectID.verify(ownership.current.providerID, item: try await client.metadata(replacement.id), client: client)
            try CommanderProviderObjectID.verify(job.originalProviderID, item: try await client.metadata(backup.id), client: client)
        }
        var result = CommanderOnlineTools.Replacement(previous: backup, replacement: replacement, parent: parent, name: job.upload.name,
                     previousContent: job.originalContent, replacementContent: job.upload.content)
        if job.upload.nativeTreePublication != nil {
            guard job.upload.nativeTreePublication == 1, let ownership, ownership.current.id == replacement.id,
                  ownership.current.folderRetirement != nil, let proof = nativeProof,
                  let tag = proof.versions[backup.id] else { throw CloudConnection.failure("cloud_undo_changed") }
            result.uploadedOwnership = ownership
            result.nativePrevious = .init(id: backup.id, rootVersion: tag, drive: proof.drive,
                childVersionsSHA256: try CloudUndoPayload.FolderRetirement.childDigest(proof.versions, root: backup.id))
            guard let nativeStore else { throw CloudConnection.failure("cloud_undo_changed") }
            let payload = try PersistentOnlineUndo.replacement(client, record: result, account: job.upload.account)
            if let bytes = try nativeStore.read("native-completion-v1.json", maximum: 32 * 1024 * 1024) {
                let saved = try JSONDecoder().decode(CloudUndoPayload.self, from: bytes); try saved.validate()
                guard saved == payload else { throw CloudConnection.failure("cloud_undo_changed") }
            } else { try nativeStore.write(JSONEncoder().encode(payload), name: "native-completion-v1.json", maximum: 32 * 1024 * 1024) }
        }
        if job.upload.providerTreePublication == 1 {
            guard let ownership, ownership.current.providerDirectoryIdentity != nil, let providerBackup,
                  let cloud = CommanderProviderSourceIdentity.supported(client) else { throw CloudConnection.failure("cloud_undo_changed") }
            _ = try await CommanderProviderSourceIdentity.verify(providerBackup, item: backup, client: cloud, originalVersion: true)
            try await PersistentOnlineUndo.verifyUploadedFolder(ownership, client: client)
            result.uploadedOwnership = ownership
            result.providerPrevious = .init(previous: providerBackup, nonce: job.id)
            let payload = try PersistentOnlineUndo.replacement(client, record: result, account: job.upload.account)
            let store = try CommanderPrivateStore(folder(job, root: root))
            if let data = try store.read("provider-completion-v1.json", maximum: 32 * 1024 * 1024) {
                let saved = try JSONDecoder().decode(CloudUndoPayload.self, from: data)
                try saved.validate()
                guard saved.current == payload.current, saved.providerReplacement == payload.providerReplacement,
                      saved.previous?.providerID == payload.previous?.providerID, saved.previous?.content == job.originalContent else { throw CloudConnection.failure("cloud_undo_changed") }
            } else { try store.write(JSONEncoder().encode(payload), name: "provider-completion-v1.json", maximum: 32 * 1024 * 1024) }
        }
        return result
    }
    /// Pure local bridge between the native replacement journal and a later
    /// source-retention intent. This never learns a new server ownership proof.
    static func nativeCompletion(_ job: Job, root: URL) throws -> CloudUndoPayload? {
        guard job.upload.nativeTreePublication == 1, job.upload.providerTreePublication == nil,
              let original = job.originalNativeVersion, original[job.originalID] == job.originalTag else { throw CloudConnection.failure("cloud_undo_changed") }
        let store = try CommanderPrivateStore(folder(job, root: root))
        guard let bytes = try store.read("native-completion-v1.json", maximum: 32 * 1024 * 1024) else { return nil }
        let payload = try JSONDecoder().decode(CloudUndoPayload.self, from: bytes); try payload.validate()
        guard let proofBytes = try store.read("native-backup-v1.json", maximum: 32 * 1024 * 1024),
              let owned = try PendingCloudUpload.completionOwnership(job.upload, root: folder(job, root: root).appendingPathComponent("upload")) else { throw CloudConnection.failure("cloud_undo_changed") }
        let backup = try JSONDecoder().decode(NativeBackupProof.self, from: proofBytes)
        guard backup.job == job.id, backup.id == job.originalID, backup.parent == owned.current.parent,
              backup.versions[job.originalID] == payload.nativeReplacement?.rootVersion,
              backup.drive == payload.nativeReplacement?.drive,
              try CloudUndoPayload.FolderRetirement.childDigest(backup.versions, root: job.originalID) == CloudUndoPayload.FolderRetirement.childDigest(original, root: job.originalID),
              payload.nativeReplacement?.childVersionsSHA256 == (try CloudUndoPayload.FolderRetirement.childDigest(backup.versions, root: job.originalID)),
              payload.kind == "replacement", payload.endpoint == job.upload.endpoint, payload.account == job.upload.account,
              payload.current == owned.current, payload.nativeReplacement?.id == job.originalID,
              payload.previous?.id == job.originalID, payload.previous?.parent == backup.parent,
              payload.previous?.name == job.recoveryName, payload.previous?.content == job.originalContent,
              payload.previous?.path == nil, payload.previous?.parentPath == nil, payload.previous?.providerID == nil else { throw CloudConnection.failure("cloud_undo_changed") }
        return payload
    }
    static func reconcileNativeTargetCommit(_ job: Job, client: OneDriveClient, root: URL,
                                            validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard job.upload.nativeTreePublication == 1, job.upload.providerTreePublication == nil,
              let original = job.originalNativeVersion, original[job.originalID] == job.originalTag,
              client.clientID == job.upload.endpoint, try await client.accountIdentity() == job.upload.account else { throw CloudConnection.failure("cloud_undo_changed") }
        let parent = try await client.metadata(job.upload.parent)
        try await validateAuthority()
        let listing = try await client.children(of: parent.id)
        let backups = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.recoveryName) }
        guard backups.count <= 1, backups.first.map({ $0.name == job.recoveryName }) != false else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let backup = backups.first else {
            let current = try await client.metadata(job.originalID)
            guard current.name == job.upload.name, current.parentReference?.id == parent.id,
                  current.eTag == job.originalTag, try await client.remoteSnapshot(current) == original,
                  try await CommanderOnlineTools.contentSnapshot(client, item: current) == job.originalContent else { throw CloudConnection.failure("cloud_undo_changed") }
            try await validateAuthority(); return nil
        }
        let proof = try await nativeBackup(job, item: backup, parent: parent.id, client: client)
        do {
        let store = try CommanderPrivateStore(folder(job, root: root))
        if let bytes = try store.read("native-backup-v1.json", maximum: 32 * 1024 * 1024) {
            guard try JSONDecoder().decode(NativeBackupProof.self, from: bytes) == proof else { throw CloudConnection.failure("cloud_undo_changed") }
        } else { try store.write(JSONEncoder().encode(proof), name: "native-backup-v1.json", maximum: 32 * 1024 * 1024) }
        }
        guard let owned = try await PendingCloudUpload.reconcilePublishedNativeDirectory(job.upload, client: client,
            root: folder(job, root: root).appendingPathComponent("upload"), validate: validateAuthority) else {
            throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "remote_replace_recovery", HistoryFailure.recoveryNameUserInfoKey: backup.name])
        }
        guard try await nativeBackup(job, item: backup, parent: parent.id, client: client) == proof,
              let tag = proof.versions[backup.id] else { throw CloudConnection.failure("cloud_undo_changed") }
        var record = CommanderOnlineTools.Replacement(previous: backup, replacement: try await client.metadata(owned.current.id),
            parent: parent.id, name: job.upload.name, previousContent: job.originalContent, replacementContent: job.upload.content)
        record.uploadedOwnership = owned
        record.nativePrevious = .init(id: backup.id, rootVersion: tag, drive: proof.drive,
            childVersionsSHA256: try CloudUndoPayload.FolderRetirement.childDigest(proof.versions, root: backup.id))
        let payload = try PersistentOnlineUndo.replacement(client, record: record, account: job.upload.account)
        try await PersistentOnlineUndo.verifyUploadedFolder(payload, client: client)
        try await PersistentOnlineUndo.verifyPrevious(payload, client: client, current: client.metadata(owned.current.id))
        do {
            let store = try CommanderPrivateStore(folder(job, root: root))
            if let bytes = try store.read("native-completion-v1.json", maximum: 32 * 1024 * 1024) {
                guard try JSONDecoder().decode(CloudUndoPayload.self, from: bytes) == payload else { throw CloudConnection.failure("cloud_undo_changed") }
            } else { try store.write(JSONEncoder().encode(payload), name: "native-completion-v1.json", maximum: 32 * 1024 * 1024) }
        }
        try await validateAuthority(); return payload
    }
    /// Read-only replacement commitment recovery, shared by local uploads
    /// and cross-provider copies. Never invoke resume or displace an original.
    static func reconcileTargetCommit(_ job: Job, client: any CommanderOnlineClient, root: URL = directory,
                                      validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard job.upload.providerTreePublication == 1, job.upload.nativeTreePublication == nil,
              let original = job.originalProviderTree, job.originalProviderID == original.id,
              let cloud = CommanderProviderSourceIdentity.supported(client), client.clientID == job.upload.endpoint,
              try await client.accountIdentity() == job.upload.account else { throw CloudConnection.failure("cloud_undo_changed") }
        var parent = job.upload.parent
        if let id = parent { parent = try await client.restoreReference(id, path: job.upload.parentPath).id }
        try await validateAuthority()
        let listing = try await client.toolChildren(of: parent)
        let backups = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.recoveryName) }
        guard backups.count <= 1, backups.first.map({ $0.name == job.recoveryName }) != false else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let backup = backups.first else {
            let untouched = try await client.restoreReference(job.originalID, path: job.originalPath)
            guard untouched.name == job.upload.name, untouched.eTag == job.originalTag,
                  try await CommanderOnlineTools.contentSnapshot(client, item: untouched) == job.originalContent else { throw CloudConnection.failure("cloud_undo_changed") }
            _ = try await CommanderProviderSourceIdentity.verify(original, item: untouched, client: cloud, originalVersion: true)
            try await validateAuthority(); return nil
        }
        let retained = try await CommanderProviderSourceIdentity.verify(original, item: backup, client: cloud, originalVersion: false)
        guard try await CommanderOnlineTools.contentSnapshot(client, item: backup) == job.originalContent else { throw CloudConnection.failure("cloud_undo_changed") }
        _ = try await CommanderProviderSourceIdentity.verify(retained, item: backup, client: cloud, originalVersion: true)
        let container = folder(job, root: root)
        guard let owned = try await PendingCloudUpload.reconcilePublishedProviderDirectory(job.upload, client: cloud,
            root: container.appendingPathComponent("upload"), validate: validateAuthority) else {
            throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "remote_replace_recovery",
                HistoryFailure.recoveryNameUserInfoKey: backup.name])
        }
        let payload: CloudUndoPayload
        if let saved = try providerCompletion(job, root: root) { payload = saved }
        else {
            var record = CommanderOnlineTools.Replacement(previous: backup,
                replacement: try await client.restoreReference(owned.current.id, path: owned.current.path),
                parent: parent, name: job.upload.name, previousContent: job.originalContent, replacementContent: job.upload.content)
            record.uploadedOwnership = owned; record.providerPrevious = .init(previous: retained, nonce: job.id)
            payload = try PersistentOnlineUndo.replacement(client, record: record, account: job.upload.account)
            let store = try CommanderPrivateStore(container)
            try store.write(JSONEncoder().encode(payload), name: "provider-completion-v1.json", maximum: 32 * 1024 * 1024)
        }
        let current = try await client.restoreReference(payload.current.id, path: payload.current.path)
        try await PersistentOnlineUndo.verifyUploadedFolder(payload, client: client)
        try await PersistentOnlineUndo.verifyPrevious(payload, client: client, current: current)
        try await validateAuthority(); return payload
    }
    static func reconcileFileTargetCommit(_ job: Job, client: any CommanderOnlineClient, root: URL,
                                          validateAuthority: () async throws -> Void) async throws -> CloudUndoPayload? {
        guard client is OneDriveClient || CommanderProviderSourceIdentity.supported(client) != nil,
              job.originalContent.count == 1, job.originalContent[""]?.hasPrefix("sha256:") == true,
              client.clientID == job.upload.endpoint, try await client.accountIdentity() == job.upload.account else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        var parent = job.upload.parent
        if let id = parent { parent = try await client.restoreReference(id, path: job.upload.parentPath).id }
        try await validateAuthority()
        let listing = try await client.toolChildren(of: parent)
        let backups = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.recoveryName) }
        guard backups.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let backup = backups.first else {
            let original = try await client.restoreReference(job.originalID, path: job.originalPath)
            try CommanderProviderObjectID.verify(job.originalProviderID, item: original, client: client)
            guard (client is OneDriveClient ? original.id == job.originalID : true), original.name == job.upload.name,
                  original.eTag == job.originalTag,
                  try await CommanderOnlineTools.contentSnapshot(client, item: original) == job.originalContent else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            try await validateAuthority(); return nil
        }
        guard backup.name == job.recoveryName, !backup.isFolder else { throw CloudConnection.failure("cloud_undo_changed") }
        if let native = client as? OneDriveClient {
            _ = try await nativeBackup(job, item: backup, parent: parent, client: native)
        } else {
            guard job.originalProviderID != nil,
                  try await CommanderOnlineTools.contentSnapshot(client, item: backup) == job.originalContent else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            try CommanderProviderObjectID.verify(job.originalProviderID, item: backup, client: client)
        }
        let matches = listing.filter { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(job.upload.name) }
        let uploadsRoot = folder(job, root: root).appendingPathComponent("upload")
        guard matches.count <= 1, matches.first.map({ $0.name == job.upload.name }) != false else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let owned: CloudUndoPayload
        let current: OneDriveItem
        if let published = matches.first {
            guard let proof = try await PendingCloudUpload.reconcilePublishedFile(job.upload, item: published, client: client, root: uploadsRoot) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            owned = proof
            current = published
        } else if matches.isEmpty, CommanderProviderSourceIdentity.supported(client) != nil,
                  let proof = try await PendingCloudUpload.reconcileFileCommit(job.upload, client: client, root: uploadsRoot,
                                                                               validateAuthority: validateAuthority) {
            // A missing final name can be transient. Reconcile the exact
            // private file or the original published object before proceeding.
            owned = proof
            current = try await client.restoreReference(proof.current.id, path: proof.current.path)
        } else {
            // Graph acknowledged this publication. An empty listing does not
            // place the replacement back before publication.
            if client is OneDriveClient, try PendingCloudUpload.completionOwnership(job.upload, root: uploadsRoot) != nil {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            throw NSError(domain: "OpenCommander.Cloud", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "remote_replace_recovery", HistoryFailure.recoveryNameUserInfoKey: backup.name])
        }
        let record = CommanderOnlineTools.Replacement(previous: backup, replacement: current, parent: parent, name: job.upload.name,
            previousContent: job.originalContent, replacementContent: owned.current.content)
        let receipt = try PersistentOnlineUndo.replacement(client, record: record, account: job.upload.account)
        guard receipt.current == owned.current else { throw CloudConnection.failure("cloud_undo_changed") }
        try await PersistentOnlineUndo.verifyPrevious(receipt, client: client, current: current)
        try await validateAuthority(); return receipt
    }
    static func providerCompletion(_ job: Job, root: URL = directory) throws -> CloudUndoPayload? {
        guard job.upload.providerTreePublication == 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        let store = try CommanderPrivateStore(folder(job, root: root))
        guard let data = try store.read("provider-completion-v1.json", maximum: 32 * 1024 * 1024) else { return nil }
        let payload = try JSONDecoder().decode(CloudUndoPayload.self, from: data)
        try payload.validate()
        guard let owned = try PendingCloudUpload.completionOwnership(job.upload, root: folder(job, root: root).appendingPathComponent("upload")),
              payload.kind == "replacement", payload.current == owned.current, payload.retainedUploadPaths == owned.retainedUploadPaths,
              payload.endpoint == job.upload.endpoint, payload.account == job.upload.account,
              payload.providerReplacement?.nonce == job.id, payload.previous?.content == job.originalContent,
              payload.previous?.providerID == job.originalProviderID, let original = job.originalProviderTree,
              let retained = payload.providerReplacement?.previous,
              retained.id == original.id, retained.provider == original.provider, retained.namespace == original.namespace,
              retained.parentID == original.parentID, retained.entryID == original.entryID,
              retained.childVersionsSHA256 == original.childVersionsSHA256 else { throw CloudConnection.failure("cloud_undo_changed") }
        return payload
    }
    static func resumeMove(_ job: Job, client: any CommanderOnlineClient, root: URL = directory,
                           validateDestination: @escaping () async throws -> Void = {},
                           treeProgress: @escaping (PendingCloudUpload.TreeProgress) -> Void = { _ in }) async throws -> CloudUndoPayload {
        guard let intent = job.moveIntent, client.clientID == job.upload.endpoint,
              try await client.accountIdentity() == job.upload.account else { throw CloudConnection.failure("cloud_undo_account") }
        let moveRoot = folder(job, root: root).appendingPathComponent("move")
        let pending = try PendingLocalCloudMove.pending(root: moveRoot)
        guard pending.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        if let move = pending.first {
            guard move.original == intent.original, move.fingerprint == intent.fingerprint,
                  intent.access == nil || move.access == intent.access,
                  move.uploaded.endpoint == job.upload.endpoint, move.uploaded.account == job.upload.account,
                  move.uploaded.kind == "replacement", move.uploaded.current.content == job.upload.content,
                  move.uploaded.previous?.content == job.originalContent,
                  move.destinationLocation == intent.destination else { throw CloudConnection.failure("cloud_undo_changed") }
            if job.upload.providerTreePublication == 1 {
                guard try providerCompletion(job, root: root) == move.uploaded else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            return try await PendingLocalCloudMove.resume(move, client: client, validateDestination: validateDestination)
        }
        let original = URL(fileURLWithPath: intent.original)
        guard let access = intent.access else { throw CloudConnection.failure("cloud_move_source_reselect") }
        let sourceScope = try access.open(for: original)
        defer { sourceScope.close() }
        guard try await CommanderLocalMoveAccess.fingerprint(original) == intent.fingerprint else { throw CloudConnection.failure("cloud_undo_changed") }
        let result = try await resume(job, client: client, root: root, validateAuthority: validateDestination, treeProgress: treeProgress)
        guard try await CommanderLocalMoveAccess.fingerprint(original) == intent.fingerprint else { throw CloudConnection.failure("cloud_undo_changed") }
        let undo: CloudUndoPayload
        if job.upload.providerTreePublication == 1 {
            guard let saved = try providerCompletion(job, root: root) else { throw CloudConnection.failure("cloud_undo_changed") }
            undo = saved
        } else { undo = try PersistentOnlineUndo.replacement(client, record: result, account: job.upload.account) }
        let move = try await PendingLocalCloudMove.prepare(original, uploaded: undo, destinationLocation: intent.destination, access: access, root: moveRoot)
        return try await PendingLocalCloudMove.resume(move, client: client, validateDestination: validateDestination)
    }
    static func finish(_ job: Job, root: URL = directory) throws {
        try FileManager.default.removeItem(at: folder(job, root: root))
    }
}
#endif
