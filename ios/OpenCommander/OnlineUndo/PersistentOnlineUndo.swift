#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import Darwin
import CryptoKit

@MainActor enum PersistentOnlineUndo {
    private static func verifyProviderObject(_ object: CloudUndoPayload.Object, item: OneDriveItem,
                                             client: any CommanderOnlineClient) throws {
        if client is OneDriveClient {
            guard item.id == object.id, object.providerID == nil, object.providerSourceIdentity == nil else { throw CloudConnection.failure("cloud_undo_changed") }
            // Native IDs survive relocation. The owned object at another
            // parent is not proof that the admitted destination still holds
            // our result, even when its bytes have not changed.
            if let parent = object.parent {
                guard item.parentReference?.id == parent else { throw CloudConnection.failure("cloud_undo_changed") }
            }
            return
        }
        try CommanderProviderObjectID.verify(object.providerID ?? object.providerSourceIdentity?.id, item: item, client: client)
    }
    /// The recovery root is the saved source, not a same-name tree. Its own
    /// restore rename may change the root tag, never descendant identities.
    private static func verifyRetainedSource(_ object: CloudUndoPayload.Object, item: OneDriveItem,
                                              originalName: String, client: any CommanderOnlineClient) async throws {
        if let cloud = CommanderProviderSourceIdentity.supported(client) {
            try verifyProviderObject(object, item: item, client: client)
            guard object.sourceIdentity == nil, item.name == object.name || item.name == originalName,
                  item.isFolder == (object.content[""] == "directory") else { throw CloudConnection.failure("cloud_undo_changed") }
            guard let proof = object.providerSourceIdentity else {
                guard !item.isFolder else { throw CloudConnection.failure("cloud_undo_changed") }
                return
            }
            _ = try await CommanderProviderSourceIdentity.verify(proof, item: item, client: cloud, originalVersion: item.name != originalName)
            return
        }
        guard object.providerSourceIdentity == nil else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let native = client as? OneDriveClient else {
            guard object.sourceIdentity == nil else { throw CloudConnection.failure("cloud_undo_changed") }
            return
        }
        guard item.id == object.id, item.name == object.name || item.name == originalName,
              item.parentReference?.id == object.parent, item.remoteItem == nil, item.deleted == nil, item.root == nil,
              item.isFolder == (object.content[""] == "directory"),
              !item.isFolder || object.sourceIdentity != nil else { throw CloudConnection.failure("cloud_undo_changed") }
        guard let proof = object.sourceIdentity else { return } // Legacy flat native source.
        guard item.id == proof.id, item.parentReference?.driveId == proof.drive,
              let tag = item.eTag, item.name == originalName || tag == proof.rootVersion else { throw CloudConnection.failure("cloud_undo_changed") }
        let versions = try await native.remoteSnapshot(item)
        guard versions[item.id] == tag,
              try CloudUndoPayload.FolderRetirement.childDigest(versions, root: item.id) == proof.childVersionsSHA256,
              try await CommanderOnlineTools.contentSnapshot(native, item: item) == object.content,
              try await native.remoteSnapshot(item) == versions else { throw CloudConnection.failure("cloud_undo_changed") }
    }
    private static var nativeUndos = Set<UUID>()
    private struct NativeRollback: Codable, Equatable {
        var version = 1
        let identity: Data
        let retiredVersion: String
        var returnedVersion: String?
    }
    private struct NativeUndoIdentity: Encodable {
        let endpoint, account: String
        let current: CloudUndoPayload.Object
        let previous: CloudUndoPayload.Object?
        let replacement: CloudUndoPayload.NativeReplacementProof?
    }
    private static func nativeUndoIdentity(_ payload: CloudUndoPayload) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(NativeUndoIdentity(endpoint: payload.endpoint, account: payload.account,
            current: payload.current, previous: payload.previous, replacement: payload.nativeReplacement))))
    }
    private static func rollbackFolder(_ payload: CloudUndoPayload, client: OneDriveClient) throws -> URL {
        guard let proof = payload.current.folderRetirement else { throw CloudConnection.failure("cloud_undo_changed") }
        return (client.nativeUndoDirectory ?? CommanderCloudJournalLocation.directory("NativeUndo"))
            .appendingPathComponent(proof.nonce.uuidString, isDirectory: true)
    }
    private static func rollbackRecord(_ payload: CloudUndoPayload, client: OneDriveClient) throws -> NativeRollback? {
        let folder = try rollbackFolder(payload, client: client)
        guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
        let store = try CommanderPrivateStore(folder)
        guard let data = try store.read("rollback-v1.json", maximum: 8192) else { return nil }
        let record = try JSONDecoder().decode(NativeRollback.self, from: data)
        guard record.version == 1, record.identity == (try nativeUndoIdentity(payload)),
              !record.retiredVersion.isEmpty, record.retiredVersion.utf8.count <= 4096,
              record.returnedVersion.map({ !$0.isEmpty && $0.utf8.count <= 4096 }) != false else { throw CloudConnection.failure("cloud_undo_changed") }
        return record
    }
    private static func saveRollback(_ record: NativeRollback, payload: CloudUndoPayload, client: OneDriveClient,
                                     expected: NativeRollback? = nil) throws {
        let store = try CommanderPrivateStore(rollbackFolder(payload, client: client))
        if let data = try store.read("rollback-v1.json", maximum: 8192) {
            let old = try JSONDecoder().decode(NativeRollback.self, from: data)
            guard old.version == 1, old.identity == record.identity, expected.map({ $0 == old }) != false else { throw CloudConnection.failure("cloud_undo_changed") }
        } else if expected != nil { throw CloudConnection.failure("cloud_undo_changed") }
        try store.write(JSONEncoder().encode(record), name: "rollback-v1.json", maximum: 8192)
    }
    /// Resolve both actual provider IDs in their saved physical parent. Names
    /// and content alone cannot authorize either half of a replacement Undo.
    private static func providerReplacementObjects(_ payload: CloudUndoPayload, client: any CommanderOnlineClient) async throws -> (OneDriveItem, OneDriveItem) {
        try payload.validate()
        guard let proof = payload.providerReplacement, let previous = payload.previous,
              let targetProof = payload.current.providerDirectoryIdentity,
              let cloud = CommanderProviderSourceIdentity.supported(client), client.clientID == payload.endpoint,
              try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_changed") }
        var parent = payload.current.parent
        if let id = parent { parent = try await client.restoreReference(id, path: payload.current.parentPath).id }
        let listing = try await client.toolChildren(of: parent)
        let targets = listing.filter { $0.providerID == targetProof.id }
        let originals = listing.filter { $0.providerID == proof.previous.id }
        guard targets.count == 1, originals.count == 1, let target = targets.first, let old = originals.first,
              [payload.current.name, proof.retiredName].contains(target.name),
              [previous.name, payload.current.name].contains(old.name),
              old.name != payload.current.name || target.name == proof.retiredName,
              target.name != payload.current.name || old.name == previous.name,
              try await CommanderOnlineTools.contentSnapshot(client, item: target) == payload.current.content,
              try await CommanderOnlineTools.contentSnapshot(client, item: old) == previous.content else { throw CloudConnection.failure("cloud_undo_changed") }
        _ = try await CommanderProviderSourceIdentity.verify(targetProof, item: target, client: cloud, originalVersion: target.name == payload.current.name)
        _ = try await CommanderProviderSourceIdentity.verify(proof.previous, item: old, client: cloud, originalVersion: old.name == previous.name)
        guard try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_account") }
        return (target, old)
    }
    private static func undoProviderReplacement(_ payload: CloudUndoPayload, client: any CommanderOnlineClient) async throws -> String {
        guard let proof = payload.providerReplacement, let previous = payload.previous,
              let cloud = CommanderProviderSourceIdentity.supported(client) else { throw CloudConnection.failure("cloud_undo_changed") }
        var (target, old) = try await providerReplacementObjects(payload, client: client)
        if old.name == payload.current.name { return proof.retiredName }
        if target.name == payload.current.name {
            // This is the exact newly uploaded tree; retain it under a saved
            // nonce. A lost reply is reconciled by provider ID on the next retry.
            try Task.checkCancellation()
            try await cloud.publishOwnedUpload(target, parent: target.parentReference?.id, name: proof.retiredName)
        }
        (target, old) = try await providerReplacementObjects(payload, client: client)
        guard target.name == proof.retiredName, old.name == previous.name else { throw CloudConnection.failure("cloud_undo_changed") }
        try Task.checkCancellation()
        try await client.move(old, parent: old.parentReference?.id, name: payload.current.name)
        let (retained, restored) = try await providerReplacementObjects(payload, client: client)
        guard retained.name == proof.retiredName, restored.name == payload.current.name else { throw CloudConnection.failure("cloud_undo_changed") }
        return proof.retiredName
    }
    static func verifyPrevious(_ payload: CloudUndoPayload, client: any CommanderOnlineClient, current: OneDriveItem) async throws {
        try verifyProviderObject(payload.current, item: current, client: client)
        guard let proof = payload.previous else { return }
        if payload.providerReplacement != nil { _ = try await providerReplacementObjects(payload, client: client); return }
        if payload.nativeReplacement != nil {
            guard let native = client as? OneDriveClient else { throw CloudConnection.failure("cloud_undo_changed") }
            _ = try await nativePrevious(payload, client: native)
            return
        }
        let previous = try await client.restoreReference(proof.id, path: proof.path)
        try verifyProviderObject(proof, item: previous, client: client)
        guard previous.name == proof.name, previous.parentReference?.id == current.parentReference?.id,
              try await CommanderOnlineTools.contentSnapshot(client, item: previous) == proof.content,
              try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_changed") }
    }
    /// Direct cloud deletion retains a verified object, so restore it through
    /// the same persistent relocation protocol as rename (including restart).
    static func cloudRecoveryDelete(_ client: CloudFileClient, item: OneDriveItem) async throws -> CloudUndoPayload {
        if client.profile.kind == "drive", item.isFolder {
            return try await client.recycleGoogleNativeDirectory(item)
        }
        if client.isGoogleNativeDocument(item) {
            return try await client.recycleGoogleNativeDocument(item)
        }
        let account = try await client.accountIdentity()
        let content = try await CommanderOnlineTools.contentSnapshot(client, item: item)
        let original = try await client.metadata(item.id)
        guard original.eTag == item.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
        let parent = original.parentReference?.id, parentPath = try client.persistentPath(parent)
        try await client.recycle(item)
        let retained = try await client.metadata(item.id)
        guard try await client.accountIdentity() == account,
              try await CommanderOnlineTools.contentSnapshot(client, item: retained) == content else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        return try relocation(client, current: retained, content: content,
                              parent: parent, parentPath: parentPath, name: item.name, account: account)
    }
    static func remoteRecoveryDelete(_ client: RemoteFileClient, item: OneDriveItem) async throws -> CloudUndoPayload {
        let account = try await client.accountIdentity()
        let original = try await client.metadata(item.id)
        guard original.eTag != nil, original.eTag == item.eTag,
              original.name == item.name, original.providerID == item.providerID else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let parent = original.parentReference?.id
        let parentPath = try client.persistentPath(parent)
        let content = try await client.remoteSnapshot(original)
        guard try await client.accountIdentity() == account else { throw CloudConnection.failure("cloud_undo_account") }
        let retained = try await client.retainUnchanged(original, snapshot: content,
                                                        recoveryName: ".OpenCommander-Recovery-" + UUID().uuidString)
        return try relocation(client, current: retained, content: content,
                              parent: parent, parentPath: parentPath, name: original.name, account: account)
    }
    static func object(_ client: any CommanderOnlineClient, item: OneDriveItem, content: [String: String]) throws -> CloudUndoPayload.Object {
        var object = CloudUndoPayload.Object(id: item.id, name: item.name, path: try client.persistentPath(item.id), parent: item.parentReference?.id,
              parentPath: try client.persistentPath(item.parentReference?.id), content: content)
        object.providerID = try CommanderProviderObjectID.capture(item, client: client)
        return object
    }
    static func relocation(_ client: any CommanderOnlineClient, current: OneDriveItem, content: [String: String],
                           parent: String?, parentPath: String?, name: String, account: String,
                           providerProof: CloudUndoPayload.ProviderSourceProof? = nil,
                           providerOriginalParentID: String? = nil) throws -> CloudUndoPayload {
        var entry = try object(client, item: current, content: content)
        entry.providerSourceIdentity = providerProof
        var payload = CloudUndoPayload(endpoint: client.clientID, account: account, kind: "relocate", current: entry,
            originalName: name, originalParent: parent, originalParentPath: parentPath)
        payload.providerRelocationOriginalParentID = providerOriginalParentID
        try payload.validate(); return payload
    }
    static func replacement(_ client: any CommanderOnlineClient, record: CommanderOnlineTools.Replacement, account: String) throws -> CloudUndoPayload {
        if let owned = record.uploadedOwnership, let proof = record.providerPrevious {
            guard CommanderProviderSourceIdentity.supported(client) != nil, owned.endpoint == client.clientID,
                  owned.account == account, owned.current.providerID == record.replacement.providerID,
                  owned.current.content == record.replacementContent, owned.current.providerDirectoryIdentity != nil else { throw CloudConnection.failure("cloud_undo_changed") }
            var payload = CloudUndoPayload(endpoint: owned.endpoint, account: account, kind: "replacement", current: owned.current,
                previous: try object(client, item: record.previous, content: record.previousContent))
            payload.providerReplacement = proof; payload.retainedUploadPaths = owned.retainedUploadPaths
            try payload.validate(); return payload
        }
        guard record.providerPrevious == nil else { throw CloudConnection.failure("cloud_undo_changed") }
        if let owned = record.uploadedOwnership {
            guard client is OneDriveClient, owned.endpoint == client.clientID, owned.account == account,
                  owned.current.id == record.replacement.id, owned.current.content == record.replacementContent,
                  owned.current.folderRetirement != nil, let proof = record.nativePrevious else { throw CloudConnection.failure("cloud_undo_changed") }
            var payload = CloudUndoPayload(endpoint: owned.endpoint, account: account, kind: "replacement", current: owned.current,
                previous: try object(client, item: record.previous, content: record.previousContent))
            payload.nativeReplacement = proof
            try payload.validate(); return payload
        }
        guard record.nativePrevious == nil else { throw CloudConnection.failure("cloud_undo_changed") }
        let payload = CloudUndoPayload(endpoint: client.clientID, account: account, kind: "replacement",
            current: try object(client, item: record.replacement, content: record.replacementContent),
            previous: try object(client, item: record.previous, content: record.previousContent))
        try payload.validate(); return payload
    }
    static func client(_ endpoint: String) throws -> any CommanderOnlineClient {
        if endpoint.hasPrefix("cloud:"), let profile = CloudConnection.load().first(where: { "cloud:" + $0.id == endpoint }) { return CloudFileClient.browserClient(profile) }
        if endpoint.hasPrefix("remote:"), let profile = RemoteConnection.load().first(where: { "remote:" + $0.id == endpoint }) { return RemoteFileClient(profile) }
        if OneDriveClient.validClientID(endpoint) { return OneDriveClient.browserClient(clientID: endpoint) }
        throw CloudConnection.failure("cloud_undo_account")
    }
    static func publicationIdentity(_ client: any CommanderOnlineClient, item: OneDriveItem) throws -> String? {
        if try client.persistentPath(item.id) == nil { return item.id }
        return item.providerID.flatMap { $0.isEmpty ? nil : $0 }
    }
    static func uploaded(_ client: any CommanderOnlineClient, parent: String?, name: String, content: [String: String],
                         account: String, expectedIdentity: String? = nil) async throws -> CloudUndoPayload {
        guard try await client.accountIdentity() == account,
            let item = try await client.children(of: parent).first(where: { $0.name == name }),
            try expectedIdentity == nil || publicationIdentity(client, item: item) == expectedIdentity,
            try await CommanderOnlineTools.contentSnapshot(client, item: item) == content else { throw CloudConnection.failure("cloud_undo_changed") }
        // Generic name/content discovery cannot prove exclusive ownership of
        // native descendants. Only the typed publisher's saved ID/version map
        // may create a native folder-retirement capability.
        let payload = CloudUndoPayload(endpoint: client.clientID, account: account, kind: "remove", current: try object(client, item: item, content: content))
        try payload.validate(); return payload
    }
    static func createNativeFolder(_ name: String, parent: String?, client: OneDriveClient,
                                   account: String) async throws -> CloudUndoPayload? {
        let created = try await client.createUserFolder(name, parent: parent, account: account)
        // Graph has confirmed creation. A failed read-back affects Undo only.
        guard let parentID = created.parentReference?.id, let drive = created.parentReference?.driveId else { return nil }
        func matchesCreatedFolder(_ item: OneDriveItem) -> Bool {
            item.isFolder && item.root == nil && item.deleted == nil && item.remoteItem == nil &&
                item.id == created.id && item.name == name &&
                item.parentReference?.id == parentID && item.parentReference?.driveId == drive
        }
        do {
            let current = try await client.metadata(created.id)
            guard matchesCreatedFolder(current), let tag = current.eTag, !tag.isEmpty,
                  try await client.toolChildren(of: created.id).isEmpty else { return nil }
            let confirmed = try await client.metadata(created.id)
            guard matchesCreatedFolder(confirmed), confirmed.eTag == tag,
                  try await client.accountIdentity() == account else { return nil }
            try Task.checkCancellation()
            var entry = try object(client, item: confirmed, content: ["": "directory"])
            entry.folderRetirement = .init(nonce: UUID(), rootVersion: tag, drive: drive,
                childVersionsSHA256: try CloudUndoPayload.FolderRetirement.childDigest([confirmed.id: tag], root: confirmed.id))
            let payload = CloudUndoPayload(endpoint: client.clientID, account: account, kind: "remove", current: entry)
            try payload.validate()
            return payload
        } catch {
            return nil
        }
    }
    static func verifyUploadedFolder(_ payload: CloudUndoPayload, client: any CommanderOnlineClient) async throws {
        if let proof = payload.current.providerDirectoryIdentity {
            try payload.validate()
            guard client.clientID == payload.endpoint, try await client.accountIdentity() == payload.account,
                  let cloud = CommanderProviderSourceIdentity.supported(client) else { throw CloudConnection.failure("cloud_undo_changed") }
            let item = try await client.restoreReference(payload.current.id, path: payload.current.path)
            guard item.name == payload.current.name,
                  try await CommanderOnlineTools.contentSnapshot(client, item: item) == payload.current.content else { throw CloudConnection.failure("cloud_undo_changed") }
            _ = try await CommanderProviderSourceIdentity.verify(proof, item: item, client: cloud, originalVersion: true)
            return
        }
        guard payload.current.folderRetirement != nil else { return }
        try payload.validate()
        guard client.clientID == payload.endpoint, let native = client as? OneDriveClient else { throw CloudConnection.failure("cloud_undo_changed") }
        let current = try await verifyNativeFolderRetirement(payload, client: native)
        guard current.name == payload.current.name else { throw CloudConnection.failure("cloud_undo_changed") }
    }
    /// Keep the actual native folder and every descendant recoverable. A root
    /// eTag cannot authorize deleting a recursively changing tree.
    private static func verifyNativeFolderRetirement(_ payload: CloudUndoPayload, client: OneDriveClient) async throws -> OneDriveItem {
        guard let proof = payload.current.folderRetirement else { throw CloudConnection.failure("cloud_undo_changed") }
        let current = try await client.metadata(payload.current.id)
        guard current.id == payload.current.id, current.isFolder,
              current.remoteItem == nil, current.deleted == nil, current.root == nil,
              current.parentReference?.id == payload.current.parent,
              current.parentReference?.driveId == proof.drive,
              current.name == payload.current.name || current.name == proof.name,
              let tag = current.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
        let rollback = current.name == payload.current.name && tag != proof.rootVersion ? try rollbackRecord(payload, client: client) : nil
        guard current.name == proof.name || tag == proof.rootVersion ||
                rollback.map({ $0.returnedVersion == nil || $0.returnedVersion == tag }) == true else { throw CloudConnection.failure("cloud_undo_changed") }
        let versions = try await client.remoteSnapshot(current)
        guard versions[current.id] == tag,
              try CloudUndoPayload.FolderRetirement.childDigest(versions, root: current.id) == proof.childVersionsSHA256,
              try await CommanderOnlineTools.contentSnapshot(client, item: current) == payload.current.content,
              try await client.remoteSnapshot(current) == versions,
              try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_changed") }
        if let rollback, rollback.returnedVersion == nil {
            var confirmed = rollback; confirmed.returnedVersion = tag
            try saveRollback(confirmed, payload: payload, client: client, expected: rollback)
        }
        return current
    }
    /// Non-replacing generic folders retain the same publisher-proven object
    /// under a saved nonce. Resolve by provider ID, including after a fresh
    /// process has allocated different path-backed logical references.
    private static func providerRetirementObject(_ payload: CloudUndoPayload, client: any CommanderOnlineClient) async throws -> OneDriveItem {
        try payload.validate()
        guard payload.providerReplacement == nil, let nonce = payload.current.providerRetirement,
              let proof = payload.current.providerDirectoryIdentity, let cloud = CommanderProviderSourceIdentity.supported(client),
              client.clientID == payload.endpoint, try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_changed") }
        var parent = payload.current.parent
        if let id = parent { parent = try await client.restoreReference(id, path: payload.current.parentPath).id }
        let matches = try await client.toolChildren(of: parent).filter { $0.providerID == proof.id }
        let name = ".OpenCommander-Undo-" + nonce.uuidString
        guard matches.count == 1, let current = matches.first, [payload.current.name, name].contains(current.name),
              try await CommanderOnlineTools.contentSnapshot(client, item: current) == payload.current.content else { throw CloudConnection.failure("cloud_undo_changed") }
        _ = try await CommanderProviderSourceIdentity.verify(proof, item: current, client: cloud, originalVersion: current.name == payload.current.name)
        guard try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_account") }
        return current
    }
    private static func retireProviderDirectory(_ payload: CloudUndoPayload, client: any CommanderOnlineClient) async throws -> String {
        guard let nonce = payload.current.providerRetirement, let cloud = CommanderProviderSourceIdentity.supported(client) else { throw CloudConnection.failure("cloud_undo_changed") }
        let name = ".OpenCommander-Undo-" + nonce.uuidString
        let current = try await providerRetirementObject(payload, client: client)
        if current.name == name { return name }
        try Task.checkCancellation()
        try await cloud.publishOwnedUpload(current, parent: current.parentReference?.id, name: name)
        do {
            guard try await providerRetirementObject(payload, client: client).name == name else { throw CloudConnection.failure("cloud_undo_changed") }
            return name
        } catch {
            // No DELETE or recursive cleanup. If the owned root remains there
            // after a concurrent child edit, expose only its generated nonce.
            if let entries = try? await cloud.toolChildren(of: current.parentReference?.id),
               entries.contains(where: { $0.name == name && $0.providerID == payload.current.providerID }),
               (try? await cloud.accountIdentity()) == payload.account {
                throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed",
                    HistoryFailure.recoveryNameUserInfoKey: name])
            }
            throw error
        }
    }
    private static func retireNativeFolder(_ payload: CloudUndoPayload, client: OneDriveClient) async throws -> String {
        let current = try await verifyNativeFolderRetirement(payload, client: client)
        guard let proof = payload.current.folderRetirement else { throw CloudConnection.failure("cloud_undo_changed") }
        if current.name == proof.name { return proof.name } // Lost completion response: reads only.
        try await client.rename(current, to: proof.name) // Conditional eTag and conflict=fail.
        do {
            let retired = try await verifyNativeFolderRetirement(payload, client: client)
            guard retired.name == proof.name else { throw CloudConnection.failure("cloud_undo_changed") }
            return proof.name
        } catch {
            // A concurrent child edit is never deleted. Attempt a conditional,
            // non-overwriting rollback of this same folder; retain it if the
            // original name was occupied or the folder moved elsewhere.
            if let latest = try? await client.metadata(current.id),
               latest.name == proof.name, latest.isFolder, latest.eTag != nil,
               latest.remoteItem == nil, latest.deleted == nil,
               latest.parentReference?.id == payload.current.parent,
               latest.parentReference?.driveId == proof.drive {
                // Even a refused retirement changes our root version when we
                // restore its name. Persist that own rollback before sending it;
                // a later retry must still verify every saved descendant, but
                // must not reject solely because of our conditional rename.
                do {
                    guard let tag = latest.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
                    let record = NativeRollback(identity: try nativeUndoIdentity(payload), retiredVersion: tag)
                    try saveRollback(record, payload: payload, client: client)
                    try await client.rename(latest, to: payload.current.name)
                    _ = try? await verifyNativeFolderRetirement(payload, client: client)
                } catch { }
                // Report the nonce only after a fresh read confirms rollback
                // left this same folder there. A lost rollback reply may mean
                // its original name is already restored instead.
                if let retained = try? await client.metadata(current.id),
                   retained.name == proof.name, retained.isFolder,
                   retained.remoteItem == nil, retained.deleted == nil,
                   retained.parentReference?.id == payload.current.parent,
                   retained.parentReference?.driveId == proof.drive {
                    throw NSError(domain: "OpenCommander.Cloud", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed",
                                   HistoryFailure.recoveryNameUserInfoKey: proof.name])
                }
            }
            throw error
        }
    }
    private static func nativePrevious(_ payload: CloudUndoPayload, client: OneDriveClient) async throws -> OneDriveItem {
        guard let object = payload.previous, let proof = payload.nativeReplacement else { throw CloudConnection.failure("cloud_undo_changed") }
        let current = try await client.metadata(object.id)
        guard current.id == object.id, current.id == proof.id, current.parentReference?.id == object.parent,
              current.parentReference?.driveId == proof.drive, current.remoteItem == nil, current.deleted == nil, current.root == nil,
              current.isFolder == (object.content[""] == "directory"),
              current.name == object.name || current.name == payload.current.name,
              let tag = current.eTag, current.name == payload.current.name || tag == proof.rootVersion else { throw CloudConnection.failure("cloud_undo_changed") }
        let versions = try await client.remoteSnapshot(current)
        guard versions[current.id] == tag,
              try CloudUndoPayload.FolderRetirement.childDigest(versions, root: current.id) == proof.childVersionsSHA256,
              try await CommanderOnlineTools.contentSnapshot(client, item: current) == object.content,
              try await client.remoteSnapshot(current) == versions,
              try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_changed") }
        return current
    }
    /// Both halves have saved IDs and immutable descendant proofs. The new
    /// tree's persisted nonce makes lost Undo replies reconcilable without DELETE.
    private static func undoNativeReplacement(_ payload: CloudUndoPayload, client: OneDriveClient) async throws -> String {
        guard let previous = payload.previous, payload.nativeReplacement != nil,
              let retirement = payload.current.folderRetirement else { throw CloudConnection.failure("cloud_undo_changed") }
        let old = try await nativePrevious(payload, client: client)
        let current = try await verifyNativeFolderRetirement(payload, client: client)
        if old.name == payload.current.name {
            guard current.name == retirement.name else { throw CloudConnection.failure("cloud_undo_changed") }
            return retirement.name // Both saved IDs restored: only read on retry.
        }
        guard old.name == previous.name else { throw CloudConnection.failure("cloud_undo_changed") }
        _ = try await retireNativeFolder(payload, client: client)
        do {
            let checked = try await nativePrevious(payload, client: client)
            guard checked.name == previous.name else { throw CloudConnection.failure("cloud_undo_changed") }
            try Task.checkCancellation()
            try await client.rename(checked, to: payload.current.name)
            let restored = try await nativePrevious(payload, client: client)
            guard restored.name == payload.current.name,
                  try await verifyNativeFolderRetirement(payload, client: client).name == retirement.name else { throw CloudConnection.failure("cloud_undo_changed") }
            return retirement.name
        } catch {
            let failure = error
            // A lost old-name reply may already have completed both halves.
            if let restored = try? await nativePrevious(payload, client: client), restored.name == payload.current.name,
               let retained = try? await verifyNativeFolderRetirement(payload, client: client), retained.name == retirement.name { return retirement.name }
            await Task { @MainActor in
                // Roll back only our same verified tree into a vacant name.
                if let retained = try? await verifyNativeFolderRetirement(payload, client: client), retained.name == retirement.name,
                   let entries = try? await client.children(of: payload.current.parent),
                   !entries.contains(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(payload.current.name) }) {
                    do {
                        guard let tag = retained.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
                        let record = NativeRollback(identity: try nativeUndoIdentity(payload), retiredVersion: tag)
                        try saveRollback(record, payload: payload, client: client)
                        try await client.rename(retained, to: payload.current.name)
                        _ = try await verifyNativeFolderRetirement(payload, client: client)
                    } catch { }
                }
            }.value
            if let retained = try? await client.metadata(payload.current.id), retained.name == retirement.name,
               retained.parentReference?.id == payload.current.parent, retained.parentReference?.driveId == retirement.drive {
                throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed", HistoryFailure.recoveryNameUserInfoKey: retirement.name])
            }
            throw failure
        }
    }
    /// Retain a verifiable source object instead of sending it to a provider's
    /// opaque recycle bin. This allows cross-account Undo after app restart.
    static func retainMoveSource(_ client: any CommanderOnlineClient, item: OneDriveItem,
                                 content: [String: String], account: String) async throws -> CloudUndoPayload.SourceRestore {
        guard try await client.accountIdentity() == account,
              try await CommanderOnlineTools.contentSnapshot(client, item: item) == content else { throw CloudConnection.failure("cloud_undo_changed") }
        let current = try await client.metadata(item.id)
        guard current.eTag == item.eTag else { throw CloudConnection.failure("cloud_undo_changed") }
        let parent = current.parentReference?.id, parentPath = try client.persistentPath(parent)
        let recoveryName = ".OpenCommander-Moved-" + UUID().uuidString
        try await client.move(current, parent: parent, name: recoveryName)
        let recovery = try await client.metadata(item.id)
        guard try await client.accountIdentity() == account,
              try await CommanderOnlineTools.contentSnapshot(client, item: recovery) == content else { throw CloudConnection.failure("cloud_undo_changed") }
        return .init(endpoint: client.clientID, account: account, recovery: try object(client, item: recovery, content: content),
            name: item.name, parent: parent, parentPath: parentPath)
    }
    static func crossMove(_ uploaded: CloudUndoPayload, source: CloudUndoPayload.SourceRestore) throws -> CloudUndoPayload {
        guard ["remove", "replacement"].contains(uploaded.kind) else { throw CloudConnection.failure("cloud_undo_changed") }
        var payload = CloudUndoPayload(endpoint: uploaded.endpoint, account: uploaded.account, kind: "crossMove",
            current: uploaded.current, previous: uploaded.previous, nativeReplacement: uploaded.nativeReplacement, sourceRestore: source)
        payload.retainedUploadPaths = uploaded.retainedUploadPaths
        payload.providerReplacement = uploaded.providerReplacement
        try payload.validate(); return payload
    }
    static func localMove(_ uploaded: CloudUndoPayload, original: URL, recovery: URL, access: CommanderLocalMoveAccess? = nil) async throws -> CloudUndoPayload {
        let access = try access ?? CommanderLocalMoveAccess.capture(original)
        let scope = try access.open(for: original)
        defer { scope.close() }
        guard ["remove", "replacement"].contains(uploaded.kind), try await RemoteContent.snapshotAsync(recovery) == uploaded.current.content else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let parent = try FileManager.default.attributesOfItem(atPath: original.deletingLastPathComponent().path)
        guard parent[.type] as? FileAttributeType == .typeDirectory,
              let device = parent[.systemNumber] as? NSNumber, let inode = parent[.systemFileNumber] as? NSNumber else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        var payload = CloudUndoPayload(endpoint: uploaded.endpoint, account: uploaded.account, kind: "localMove", current: uploaded.current)
        payload.previous = uploaded.previous
        payload.nativeReplacement = uploaded.nativeReplacement
        payload.providerReplacement = uploaded.providerReplacement
        payload.retainedUploadPaths = uploaded.retainedUploadPaths
        guard access.device == device.uint64Value, access.inode == inode.uint64Value else { throw CloudConnection.failure("remote_changed") }
        payload.localSourceRestore = .init(original: original.path, recovery: recovery.path, parentDevice: device.uint64Value, parentInode: inode.uint64Value, access: access)
        // Also flush when reopening an already-retained source: a previous
        // attempt may have stopped after rename but before directory fsync.
        try await CommanderLocalMoveAccess.flushRetentionParent(original, recovery: recovery, device: device.uint64Value, inode: inode.uint64Value)
        try payload.validate(); return payload
    }
    static func downloadMove(_ source: CloudUndoPayload.SourceRestore, local: FileUndoRecord) throws -> CloudUndoPayload {
        var payload = CloudUndoPayload(endpoint: source.endpoint, account: source.account, kind: "downloadMove", current: source.recovery,
            originalName: source.name, originalParent: source.parent, originalParentPath: source.parentPath)
        payload.localCopyUndo = try JSONEncoder().encode(local)
        try payload.validate(); return payload
    }
    /// Reconcile process loss after both originals were restored but before
    /// History saved success. This path only reads; it never adopts ownership
    /// for another destructive operation based on matching content.
    private static func replacementAlreadyUndone(_ payload: CloudUndoPayload, client: any CommanderOnlineClient,
                                                  sourceClient: (any CommanderOnlineClient)?) async throws -> Bool {
        guard payload.nativeReplacement == nil, payload.providerReplacement == nil, let previous = payload.previous else { return false }
        let plainFile = payload.kind == "replacement" && payload.sourceRestore == nil && payload.localSourceRestore == nil &&
            payload.current.content.count == 1 && payload.current.content[""]?.hasPrefix("sha256:") == true &&
            previous.content.count == 1 && previous.content[""]?.hasPrefix("sha256:") == true
        guard ["localMove", "crossMove"].contains(payload.kind) || plainFile else { return false }
        var parent = payload.current.parent
        if let id = parent { parent = try await client.restoreReference(id, path: payload.current.parentPath).id }
        guard let restoredTarget = try await client.children(of: parent).first(where: { $0.name == payload.current.name }) else { return false }
        // Identical old/new bytes are a normal replacement. Only the saved
        // previous object proves a completed Undo. If this is still the new
        // object (or a foreign occupant), continue through the ordinary Undo's
        // independent current/backup identity and content checks instead.
        do { try verifyProviderObject(previous, item: restoredTarget, client: client) }
        catch { return false }
        guard try await CommanderOnlineTools.contentSnapshot(client, item: restoredTarget) == previous.content else { return false }
        if plainFile {
            guard try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_account") }
            return true // Exact previous object is restored; no ownership for another mutation is inferred.
        }
        if payload.kind == "localMove", let local = payload.localSourceRestore {
            let original = URL(fileURLWithPath: local.original)
            let attributes = try FileManager.default.attributesOfItem(atPath: original.deletingLastPathComponent().path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  (attributes[.systemNumber] as? NSNumber)?.uint64Value == local.parentDevice,
                  (attributes[.systemFileNumber] as? NSNumber)?.uint64Value == local.parentInode,
                  SafeFileOperations.exists(original), try await RemoteContent.snapshotAsync(original) == payload.current.content else { return false }
        } else if let source = payload.sourceRestore {
            let origin = try sourceClient ?? Self.client(source.endpoint)
            guard origin.clientID == source.endpoint, try await origin.accountIdentity() == source.account else { throw CloudConnection.failure("cloud_undo_account") }
            var sourceParent = source.parent
            if let id = sourceParent { sourceParent = try await origin.restoreReference(id, path: source.parentPath).id }
            guard let restoredSource = try await origin.children(of: sourceParent).first(where: { $0.name == source.name }),
                  try await CommanderOnlineTools.contentSnapshot(origin, item: restoredSource) == source.recovery.content else { return false }
            try await verifyRetainedSource(source.recovery, item: restoredSource, originalName: source.name, client: origin)
            guard try await origin.accountIdentity() == source.account else { throw CloudConnection.failure("cloud_undo_account") }
        } else { return false }
        guard try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_account") }
        return true
    }
    private static func verifiedProviderFileReplacement(_ payload: CloudUndoPayload, previous: CloudUndoPayload.Object,
                                                    client: CloudFileClient, retiredName: String) async throws
        -> (parent: String, replacement: OneDriveItem, original: OneDriveItem) {
        let failure = CloudConnection.failure("cloud_undo_changed")
        let current = payload.current
        guard let currentID = current.providerID, let previousID = previous.providerID, currentID != previousID,
              let path = current.path, let previousPath = previous.path,
              path.hasPrefix("/"), previousPath.hasPrefix("/"),
              (path as NSString).lastPathComponent == current.name,
              (previousPath as NSString).lastPathComponent == previous.name,
              OneDriveConflictNames.key(current.name) != OneDriveConflictNames.key(previous.name) else { throw failure }
        let parentPath = (path as NSString).deletingLastPathComponent
        guard (previousPath as NSString).deletingLastPathComponent == parentPath,
              current.parentPath == nil || current.parentPath == parentPath,
              previous.parentPath == nil || previous.parentPath == parentPath else { throw failure }
        let parent = try await client.restoreReference(current.parent, path: parentPath)
        guard parent.isFolder || parent.root != nil else { throw failure }
        let retiredPrefix = ".OpenCommander-Undo-"
        guard try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_account") }
        let listing = try await client.toolChildren(of: parent.id)
        let replacements = listing.filter { $0.providerID == currentID }
        let originals = listing.filter { $0.providerID == previousID }
        guard replacements.count == 1, originals.count == 1,
              let replacement = replacements.first, let original = originals.first,
              !replacement.isFolder, !original.isFolder else { throw failure }

        func count(at name: String) -> Int {
            let key = OneDriveConflictNames.key(name)
            return listing.filter { OneDriveConflictNames.key($0.name) == key }.count
        }
        guard count(at: replacement.name) == 1, count(at: original.name) == 1 else { throw failure }
        if replacement.name == current.name {
            guard original.name == previous.name, count(at: retiredName) == 0 else { throw failure }
        } else {
            // Older releases generated a random retirement name before
            // moving this same object. Its saved provider ID and content
            // still have to match in the recorded parent.
            guard replacement.name.hasPrefix(retiredPrefix),
                  UUID(uuidString: String(replacement.name.dropFirst(retiredPrefix.count))) != nil,
                  original.name == previous.name || original.name == current.name,
                  count(at: current.name) == (original.name == current.name ? 1 : 0) else { throw failure }
        }
        guard try await CommanderOnlineTools.contentSnapshot(client, item: replacement) == current.content,
              try await CommanderOnlineTools.contentSnapshot(client, item: original) == previous.content else { throw failure }
        try Task.checkCancellation()
        return (parent.id, replacement, original)
    }
    private static func undoProviderFileReplacement(_ payload: CloudUndoPayload, previous: CloudUndoPayload.Object,
                                                    client: CloudFileClient, retiredName: String) async throws -> String {
        let failure = CloudConnection.failure("cloud_undo_changed")
        func verify() async throws -> (parent: String, replacement: OneDriveItem, original: OneDriveItem) {
            try await verifiedProviderFileReplacement(payload, previous: previous, client: client, retiredName: retiredName)
        }
        var pair = try await verify()
        if pair.replacement.name == payload.current.name {
            // The deterministic name lets the same receipt find this object
            // if cancellation or a lost transport reply follows the rename.
            try await client.publishOwnedUpload(pair.replacement, parent: pair.parent, name: retiredName)
            pair = try await verify()
            guard pair.replacement.name == retiredName else { throw failure }
        }
        if pair.original.name == previous.name {
            let savedName = pair.replacement.name
            try await client.publishOwnedUpload(pair.original, parent: pair.parent, name: payload.current.name)
            pair = try await verify()
            guard pair.replacement.name == savedName else { throw failure }
        }
        guard pair.original.name == payload.current.name else { throw failure }
        return pair.replacement.name
    }
    private static func retireProviderFile(_ payload: CloudUndoPayload, client: CloudFileClient, nonce: UUID,
                                           restoreSource: (() async throws -> Void)? = nil) async throws -> String {
        let proof = payload.current
        let failure = CloudConnection.failure("cloud_undo_changed")
        guard let path = proof.path, path.hasPrefix("/"), (path as NSString).lastPathComponent == proof.name else { throw failure }
        let parentPath = (path as NSString).deletingLastPathComponent
        guard proof.parentPath == nil || proof.parentPath == parentPath else { throw failure }
        let parent = try await client.restoreReference(proof.parent, path: parentPath)
        guard parent.isFolder || parent.root != nil else { throw failure }
        let name = ".OpenCommander-Undo-" + nonce.uuidString
        let originalKey = OneDriveConflictNames.key(proof.name)
        let recoveryKey = OneDriveConflictNames.key(name)
        let candidates = try await client.toolChildren(of: parent.id).filter {
            let key = OneDriveConflictNames.key($0.name)
            return key == originalKey || key == recoveryKey
        }
        guard candidates.count == 1, let item = candidates.first, !item.isFolder,
              item.name == proof.name || item.name == name else { throw failure }
        try verifyProviderObject(proof, item: item, client: client)
        try Task.checkCancellation()
        if let restoreSource {
            guard try await client.accountIdentity() == payload.account,
                  try await client.remoteSnapshot(item) == proof.content else { throw failure }
            try await restoreSource()
        }
        if item.name == name {
            // A prior process may have committed the rename without marking
            // History complete. Reconcile only the owned object and bytes.
            guard try await client.remoteSnapshot(item) == proof.content else { throw failure }
            guard try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_account") }
            try Task.checkCancellation()
            return name
        }
        guard try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_account") }
        try await client.recycleUnchanged(item, snapshot: proof.content, recoveryName: name)
        return client.moveBackupLocation ?? name
    }
    /// Every restart resolves fresh references and verifies account/content
    /// before displacement. No mutation is replayed after an ambiguous failure.
    static func undo(_ payload: CloudUndoPayload, client: any CommanderOnlineClient,
                     sourceClient: (any CommanderOnlineClient)? = nil,
                     persistDownloadUndo: (@MainActor (CloudUndoPayload) throws -> Void)? = nil) async throws -> String? {
        try payload.validate()
        if payload.kind == "googleNativeRename" {
            guard let cloud = client as? CloudFileClient else { throw CloudConnection.failure("cloud_undo_changed") }
            try await cloud.undoGoogleNativeRename(payload)
            return nil
        }
        let fileClient: CloudFileClient?
        let fileNonce: UUID?
        let replacedFile = ["replacement", "localMove", "crossMove"].contains(payload.kind) && payload.providerReplacement == nil
            && payload.previous?.providerID != nil && payload.previous?.content.count == 1
            && payload.previous?.content[""]?.hasPrefix("sha256:") == true
        let googleFileMove = payload.kind == "crossMove" && payload.previous == nil && payload.sourceRestore?.googleNativeUndo != nil
        if payload.kind == "remove" || replacedFile || googleFileMove, payload.current.providerID != nil, payload.current.content.count == 1,
           payload.current.content[""]?.hasPrefix("sha256:") == true, let cloud = CommanderProviderSourceIdentity.supported(client) {
            fileClient = cloud
            let digest = try nativeUndoIdentity(payload)
            fileNonce = digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        } else {
            fileClient = nil
            fileNonce = nil
        }
        let nonce = payload.nativeAtomicMove?.nonce ?? payload.providerReplacement?.nonce ?? payload.current.providerRetirement ?? payload.current.folderRetirement?.nonce ?? fileNonce
        if let nonce { guard nativeUndos.insert(nonce).inserted else { throw CloudConnection.failure("cloud_undo_changed") } }
        defer { if let nonce { nativeUndos.remove(nonce) } }
        var sourceScope: CommanderLocalMoveAccess.Lease?
        let sourceParentURL = payload.localSourceRestore.map { URL(fileURLWithPath: $0.original).deletingLastPathComponent() }
        if let local = payload.localSourceRestore, let access = local.access {
            sourceScope = try access.open(for: URL(fileURLWithPath: local.original))
        }
        let legacyScope = sourceScope == nil && sourceParentURL?.startAccessingSecurityScopedResource() == true
        defer { sourceScope?.close(); if legacyScope { sourceParentURL?.stopAccessingSecurityScopedResource() } }
        guard client.clientID == payload.endpoint, try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_account") }
        if payload.kind == "remove", let fileClient, let fileNonce {
            return try await retireProviderFile(payload, client: fileClient, nonce: fileNonce)
        }
        if googleFileMove, let fileClient, let fileNonce, let source = payload.sourceRestore, let data = source.googleNativeUndo {
            guard let google = (try sourceClient ?? Self.client(source.endpoint)) as? CloudFileClient else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            let receipt = try JSONDecoder().decode(CloudUndoPayload.self, from: data)
            return try await retireProviderFile(payload, client: fileClient, nonce: fileNonce) {
                try await google.undoGoogleNativeRename(receipt, checkRestoredSource: true)
            }
        }
        let replacementClient = replacedFile ? fileClient : nil
        let replacementName = fileNonce.map { ".OpenCommander-Undo-" + $0.uuidString }
        let flatTarget: OneDriveItem?
        if let replacementClient, let previous = payload.previous, let replacementName {
            if payload.kind == "replacement" {
                return try await undoProviderFileReplacement(payload, previous: previous, client: replacementClient, retiredName: replacementName)
            }
            flatTarget = try await verifiedProviderFileReplacement(payload, previous: previous, client: replacementClient,
                                                                    retiredName: replacementName).replacement
        } else {
            flatTarget = nil
        }
        if payload.kind == "nativeReplaceMove" || payload.kind == "nativeMove" {
            guard let native = client as? OneDriveClient else { throw CloudConnection.failure("cloud_undo_changed") }
            return try await PendingNativeAtomicMove.undo(payload, client: native)
        }
        if flatTarget == nil, try await replacementAlreadyUndone(payload, client: client, sourceClient: sourceClient) { return nil }
        if payload.kind == "downloadMove", let data = payload.localCopyUndo, let originalName = payload.originalName {
            let local = try JSONDecoder().decode(FileUndoRecord.self, from: data)
            let continuing = local.hasLocalReplacementUndoCheckpoint
            try await Task.detached {
                if !continuing { try local.verifyUnchangedDestination() }
                try local.verifyRecovery()
            }.value
            // Preflight the local copy before restoring the remote name. The
            // saved local checkpoint can already have displaced that copy.
            if !continuing, try await RemoteContent.snapshotAsync(local.destination) != payload.current.content {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            var parent = payload.originalParent
            if let id = parent { parent = try await client.restoreReference(id, path: payload.originalParentPath).id }
            if let restored = try await client.children(of: parent).first(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(originalName) }) {
                // Direct cloud providers issue new logical path IDs after
                // relaunch. Their saved provider identity is verified below.
                guard (CommanderProviderSourceIdentity.supported(client) != nil || restored.id == payload.current.id),
                      restored.name == originalName,
                      try await CommanderOnlineTools.contentSnapshot(client, item: restored) == payload.current.content else { throw CloudConnection.failure("cloud_undo_changed") }
                try await verifyRetainedSource(payload.current, item: restored, originalName: originalName, client: client)
            } else {
                // A local checkpoint is created only after the original
                // remote object has been verified at its restored location.
                guard !continuing else { throw CloudConnection.failure("cloud_undo_changed") }
                let recovery = try await client.restoreReference(payload.current.id, path: payload.current.path)
                guard recovery.name == payload.current.name,
                      try await CommanderOnlineTools.contentSnapshot(client, item: recovery) == payload.current.content else { throw CloudConnection.failure("cloud_undo_changed") }
                try await verifyRetainedSource(payload.current, item: recovery, originalName: originalName, client: client)
                try await client.move(recovery, parent: parent, name: originalName)
            }
            guard try await client.accountIdentity() == payload.account,
                  let restored = try await client.children(of: parent).first(where: { $0.name == originalName }),
                  try await CommanderOnlineTools.contentSnapshot(client, item: restored) == payload.current.content else { throw CloudConnection.failure("cloud_undo_changed") }
            try await verifyRetainedSource(payload.current, item: restored, originalName: originalName, client: client)
            let worker = Task.detached {
                let persist: (() throws -> Void)?
                if let persistDownloadUndo {
                    persist = {
                        var checkpoint = payload
                        checkpoint.localCopyUndo = try JSONEncoder().encode(local)
                        try DispatchQueue.main.sync { try persistDownloadUndo(checkpoint) }
                    }
                } else { persist = nil }
                try local.undo(move: false, checkCancellation: { try Task.checkCancellation() }, persistReplacementUndo: persist)
            }
            try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            return nil
        }
        let current: OneDriveItem
        if let flatTarget { current = flatTarget }
        else if payload.providerReplacement != nil { current = try await providerReplacementObjects(payload, client: client).0 }
        else if payload.current.providerRetirement != nil { current = try await providerRetirementObject(payload, client: client) }
        else { current = try await client.restoreReference(payload.current.id, path: payload.current.path) }
        try verifyProviderObject(payload.current, item: current, client: client)
        if payload.current.providerDirectoryIdentity != nil && payload.providerReplacement == nil && payload.current.providerRetirement == nil { try await verifyUploadedFolder(payload, client: client) }
        let retiredName = payload.providerReplacement?.retiredName ?? payload.current.providerRetirement.map { ".OpenCommander-Undo-" + $0.uuidString } ?? payload.current.folderRetirement?.name
        guard flatTarget != nil || current.name == payload.current.name || current.name == retiredName else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let nativeFileRemoval = payload.kind == "remove" && client is OneDriveClient && !current.isFolder
        if nativeFileRemoval {
            guard current.id == payload.current.id, current.parentReference?.id == payload.current.parent,
                  current.file != nil, current.remoteItem == nil, current.deleted == nil else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        if payload.current.folderRetirement != nil {
            guard let native = client as? OneDriveClient else { throw CloudConnection.failure("cloud_undo_changed") }
            // Moves must preflight the remote tree before restoring a source.
            // A pure copy Undo has no preceding source mutation; its retirement
            // helper performs this proof without downloading the tree twice.
            if payload.kind != "remove" { _ = try await verifyNativeFolderRetirement(payload, client: native) }
        } else if flatTarget == nil && !nativeFileRemoval {
            // A native file removal verifies the full contents below, inside
            // the revision check and immediately before the conditional delete.
            guard try await CommanderOnlineTools.contentSnapshot(client, item: current) == payload.current.content else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        try Task.checkCancellation()
        if let parent = payload.current.parent { _ = try await client.restoreReference(parent, path: payload.current.parentPath) }
        if payload.kind == "localMove", let local = payload.localSourceRestore {
            if flatTarget == nil { try await verifyPrevious(payload, client: client, current: current) }
            let original = URL(fileURLWithPath: local.original), recovery = URL(fileURLWithPath: local.recovery)
            let attributes = try FileManager.default.attributesOfItem(atPath: original.deletingLastPathComponent().path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                  (attributes[.systemNumber] as? NSNumber)?.uint64Value == local.parentDevice,
                  (attributes[.systemFileNumber] as? NSNumber)?.uint64Value == local.parentInode else { throw CloudConnection.failure("cloud_undo_changed") }
            let content = payload.current.content
            if SafeFileOperations.exists(original) {
                guard try await RemoteContent.snapshotAsync(original) == content else { throw CloudConnection.failure("cloud_undo_changed") }
            } else {
                guard try await RemoteContent.snapshotAsync(recovery) == content else { throw CloudConnection.failure("cloud_undo_changed") }
                let cancellation = FileOperationCancellation()
                let worker = Task.detached {
                    _ = try SafeFileOperations.copyReplacing(source: recovery, destination: original, replace: false,
                        copy: { source, staged in
                            try Task.checkCancellation()
                            try cancellation.copy(source, staged)
                            guard try RemoteContent.snapshot(staged) == content else { throw CloudConnection.failure("cloud_undo_changed") }
                        }, publish: { staged, target in
                            try Task.checkCancellation()
                            try FileManager.default.moveItem(at: staged, to: target)
                        })
                }
                do {
                    try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: {
                        cancellation.cancel()
                        worker.cancel()
                    })
                } catch {
                    try Task.checkCancellation()
                    throw error
                }
            }
            // Restore and verify the source before retiring the cloud copy.
            // The recovery object remains available even after a successful Undo.
            guard try await RemoteContent.snapshotAsync(original) == content,
                  try await client.accountIdentity() == payload.account,
                  try await CommanderOnlineTools.contentSnapshot(client, item: current) == content else { throw CloudConnection.failure("cloud_undo_changed") }
            if payload.current.providerRetirement != nil && payload.providerReplacement == nil { _ = try await providerRetirementObject(payload, client: client) }
            else if payload.current.providerDirectoryIdentity != nil && payload.providerReplacement == nil { try await verifyUploadedFolder(payload, client: client) }
            if let previous = payload.previous {
                if let replacementClient, let replacementName {
                    _ = try await undoProviderFileReplacement(payload, previous: previous, client: replacementClient, retiredName: replacementName)
                    return local.recovery
                }
                if payload.providerReplacement != nil { _ = try await undoProviderReplacement(payload, client: client); return local.recovery }
                if let native = client as? OneDriveClient, payload.nativeReplacement != nil {
                    _ = try await undoNativeReplacement(payload, client: native)
                    return local.recovery
                }
                let retained = try await client.restoreReference(previous.id, path: previous.path)
                _ = try await CommanderOnlineTools.undoReplacement(client, record: .init(previous: retained, replacement: current,
                    parent: current.parentReference?.id, name: current.name, previousContent: previous.content, replacementContent: content))
            } else {
                if let native = client as? OneDriveClient, payload.current.folderRetirement != nil {
                    _ = try await retireNativeFolder(payload, client: native)
                } else if payload.current.providerRetirement != nil {
                    _ = try await retireProviderDirectory(payload, client: client)
                } else {
                    let proof = try await client.remoteSnapshot(current)
                    try await client.recycleUnchanged(current, snapshot: proof)
                }
            }
            return local.recovery
        }
        if payload.kind == "crossMove" {
            if flatTarget == nil { try await verifyPrevious(payload, client: client, current: current) }
            guard let source = payload.sourceRestore else { throw CloudConnection.failure("cloud_undo_changed") }
            let origin = try sourceClient ?? Self.client(source.endpoint)
            guard origin.clientID == source.endpoint, try await origin.accountIdentity() == source.account else { throw CloudConnection.failure("cloud_undo_account") }
            if let data = source.googleNativeUndo {
                guard let google = origin as? CloudFileClient else { throw CloudConnection.failure("cloud_undo_changed") }
                let undo = try JSONDecoder().decode(CloudUndoPayload.self, from: data)
                try await google.undoGoogleNativeRename(undo, checkRestoredSource: true)
            } else {
                var parent = source.parent
                if let id = parent { parent = try await origin.restoreReference(id, path: source.parentPath).id }
                // A prior attempt may have restored the source and then failed while
                // retiring the destination. The common readback below verifies that
                // source whether it was already present or just restored.
                if let restored = try await origin.children(of: parent).first(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(source.name) }) {
                    guard restored.name == source.name else { throw CloudConnection.failure("cloud_undo_changed") }
                } else {
                    let recovery = try await origin.restoreReference(source.recovery.id, path: source.recovery.path)
                    guard recovery.name == source.recovery.name,
                          try await CommanderOnlineTools.contentSnapshot(origin, item: recovery) == source.recovery.content else { throw CloudConnection.failure("cloud_undo_changed") }
                    try await verifyRetainedSource(source.recovery, item: recovery, originalName: source.name, client: origin)
                    try await origin.move(recovery, parent: parent, name: source.name)
                }
                // Path-backed transports create fresh logical IDs after restart.
                // Resolve the restored name in the already validated parent; the
                // native verifier below still requires its immutable saved ID.
                guard let restoredSource = try await origin.children(of: parent).first(where: { $0.name == source.name }),
                      try await CommanderOnlineTools.contentSnapshot(origin, item: restoredSource) == source.recovery.content else { throw CloudConnection.failure("cloud_undo_changed") }
                try await verifyRetainedSource(source.recovery, item: restoredSource, originalName: source.name, client: origin)
            }
            guard try await origin.accountIdentity() == source.account,
                  try await client.accountIdentity() == payload.account,
                  try await CommanderOnlineTools.contentSnapshot(client, item: current) == payload.current.content else { throw CloudConnection.failure("cloud_undo_changed") }
            if let previous = payload.previous {
                if let replacementClient, let replacementName {
                    return try await undoProviderFileReplacement(payload, previous: previous, client: replacementClient, retiredName: replacementName)
                }
                if payload.providerReplacement != nil { return try await undoProviderReplacement(payload, client: client) }
                if let native = client as? OneDriveClient, payload.nativeReplacement != nil {
                    return try await undoNativeReplacement(payload, client: native)
                }
                let retained = try await client.restoreReference(previous.id, path: previous.path)
                _ = try await CommanderOnlineTools.undoReplacement(client, record: .init(previous: retained, replacement: current,
                    parent: current.parentReference?.id, name: current.name, previousContent: previous.content, replacementContent: payload.current.content))
            } else {
                if let native = client as? OneDriveClient, payload.current.folderRetirement != nil {
                    return try await retireNativeFolder(payload, client: native)
                } else if payload.current.providerRetirement != nil {
                    return try await retireProviderDirectory(payload, client: client)
                } else {
                    let proof = try await client.remoteSnapshot(current)
                    try await client.recycleUnchanged(current, snapshot: proof)
                }
            }
            return client.moveBackupLocation
        }
        if payload.kind == "replacement" {
            if payload.providerReplacement != nil { return try await undoProviderReplacement(payload, client: client) }
            if let native = client as? OneDriveClient, payload.nativeReplacement != nil {
                return try await undoNativeReplacement(payload, client: native)
            }
            guard let proof = payload.previous else { throw CloudConnection.failure("cloud_undo_changed") }
            let previous = try await client.restoreReference(proof.id, path: proof.path)
            try verifyProviderObject(proof, item: previous, client: client)
            guard previous.name == proof.name, previous.parentReference?.id == current.parentReference?.id,
                try await CommanderOnlineTools.contentSnapshot(client, item: previous) == proof.content,
                try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_changed") }
            let retained = try await CommanderOnlineTools.undoReplacement(client, record: .init(previous: previous, replacement: current,
                parent: current.parentReference?.id, name: current.name, previousContent: proof.content, replacementContent: payload.current.content))
            return retained.name
        }
        guard try await client.accountIdentity() == payload.account else { throw CloudConnection.failure("cloud_undo_account") }
        if payload.kind == "remove" {
            if payload.current.providerRetirement != nil { return try await retireProviderDirectory(payload, client: client) }
            if let native = client as? OneDriveClient, payload.current.folderRetirement != nil {
                return try await retireNativeFolder(payload, client: native)
            }
            let snapshot = try await client.remoteSnapshot(current)
            guard try await CommanderOnlineTools.contentSnapshot(client, item: current) == payload.current.content else { throw CloudConnection.failure("cloud_undo_changed") }
            try await verifyUploadedFolder(payload, client: client)
            try await client.recycleUnchanged(current, snapshot: snapshot)
            return client.moveBackupLocation
        }
        guard let name = payload.originalName else { throw CloudConnection.failure("cloud_undo_changed") }
        var parent = payload.originalParent
        if let id = parent { parent = try await client.restoreReference(id, path: payload.originalParentPath).id }
        let nativeCaseRename: Bool
        if payload.kind == "relocate", client is OneDriveClient, current.name != name,
           OneDriveConflictNames.key(current.name) == OneDriveConflictNames.key(name) {
            let destination = try await client.metadata(parent)
            nativeCaseRename = destination.id == current.parentReference?.id
        } else { nativeCaseRename = false }
        guard !(try await client.children(of: parent)).contains(where: {
            OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(name) &&
                !(nativeCaseRename && $0.id == current.id)
        }) else { throw OneDriveFailure.nameConflict }
        if let originalParentID = payload.relocationOriginalParentID {
            guard let provider = client as? CloudFileClient, provider.supportsProviderRelocation,
                  let proof = payload.current.providerSourceIdentity, proof.provider == provider.profile.kind,
                  let path = payload.originalParentPath else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            _ = try await CommanderProviderSourceIdentity.verify(proof, item: current, client: provider, originalVersion: true)
            let parentProof = try await (path == "/" ? provider.storageRoot(expectedAccount: payload.account) :
                provider.storageEntry(String(path.dropFirst()), expectedAccount: payload.account))
            guard parentProof.namespace == proof.namespace, parentProof.directoryProviderID == originalParentID else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            try await provider.moveRecoverably(current, parent: parent, name: name, checkpoint: nil,
                                               expectedContent: payload.current.content)
            let restored = try await provider.metadata(current.id)
            let observed = try await CommanderProviderSourceIdentity.capture(restored, client: provider, stable: true)
            guard observed.id == proof.id, observed.namespace == proof.namespace,
                  observed.parentID == originalParentID, observed.childVersionsSHA256 == proof.childVersionsSHA256 else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            return provider.moveBackupLocation
        }
        try await client.move(current, parent: parent, name: name)
        guard try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata(current.id)) == payload.current.content else { throw CloudConnection.failure("cloud_undo_changed") }
        return (client as? CloudFileClient)?.moveBackupLocation
    }
}
#endif
