#if targetEnvironment(macCatalyst) || os(macOS)
import Foundation
import CryptoKit
import Darwin

@MainActor final class RemotePasswordStore {
    static let shared = RemotePasswordStore()
    private let keychain: OneDriveTokenStore
    private var session: [String: String] = [:]

    init(keychain: OneDriveTokenStore = OneDriveKeychain()) { self.keychain = keychain }

    private struct SavedPassword: Codable {
        let scope: String
        let password: String
    }

    private func sessionKey(_ profile: RemoteConnection) -> String { profile.id + "\0" + profile.passwordScope }
    private func boundKey(_ profile: RemoteConnection) -> String { "remote-bound:" + profile.id }
    private func savedKey(_ profile: RemoteConnection) -> String {
        profile.rememberPassword == nil ? "remote:" + profile.id : boundKey(profile)
    }

    func password(for profile: RemoteConnection) throws -> String? {
        guard profile.usesPassword else { return nil }
        if let value = session[sessionKey(profile)] { return value }
        guard profile.rememberPassword != false else { return nil }
        do {
            guard let value = try keychain.read(clientID: savedKey(profile)) else { return nil }
            guard profile.rememberPassword == true else { return value }
            let saved = try JSONDecoder().decode(SavedPassword.self, from: Data(value.utf8))
            return saved.scope == profile.passwordScope ? saved.password : nil
        } catch {
            throw RemoteConnection.failure("remote_keychain_failed")
        }
    }

    func setSessionPassword(_ password: String, for profile: RemoteConnection) throws {
        try validate(password, for: profile)
        session[sessionKey(profile)] = password
    }

    func update(_ profile: inout RemoteConnection, previous: RemoteConnection?, password entered: String?, remember: Bool?) throws {
        guard profile.usesPassword else { return }
        let sameScope = previous?.passwordScope == profile.passwordScope
        let supplied = entered.flatMap { $0.isEmpty ? nil : $0 }
        if sameScope, supplied == nil, remember == nil {
            profile.rememberPassword = previous?.rememberPassword
            return
        }
        let persist = remember == true
        var value = supplied
        if value == nil, remember != nil, sameScope, let previous {
            value = try password(for: previous)
        }
        if let value { try validate(value, for: profile) }
        if remember == true, value == nil { throw RemoteConnection.failure("remote_password_enter") }
        do {
            if persist, let value {
                let data = try JSONEncoder().encode(SavedPassword(scope: profile.passwordScope, password: value))
                try keychain.write(String(decoding: data, as: UTF8.self), clientID: boundKey(profile))
                if let previous, previous.rememberPassword == nil {
                    do { try keychain.write(nil, clientID: savedKey(previous)) }
                    catch {
                        try? keychain.write(nil, clientID: boundKey(profile))
                        throw error
                    }
                }
            } else if let previous, previous.rememberPassword != false {
                try keychain.write(nil, clientID: savedKey(previous))
            }
        } catch {
            throw RemoteConnection.failure("remote_keychain_failed")
        }
        profile.rememberPassword = persist
        if let previous { session.removeValue(forKey: sessionKey(previous)) }
        session[sessionKey(profile)] = persist ? nil : value
    }

    func remove(_ profile: RemoteConnection) throws {
        if profile.usesPassword, profile.rememberPassword != false {
            do { try keychain.write(nil, clientID: savedKey(profile)) }
            catch { throw RemoteConnection.failure("remote_keychain_failed") }
        }
        session.removeValue(forKey: sessionKey(profile))
    }

    private func validate(_ password: String, for profile: RemoteConnection) throws {
        guard profile.usesPassword, !password.isEmpty, !password.contains("\0"),
              profile.scheme != "sftp" || (!password.contains("\n") && !password.contains("\r") && password.utf8.count <= 8192) else {
            throw RemoteConnection.failure("remote_invalid")
        }
    }
}

/// FTP/FTPS and OpenSSH SFTP share the existing embedded browser and transfer workflows.
@MainActor final class RemoteFileClient: CommanderOnlineClient {
    let profile: RemoteConnection
    var clientID: String { "remote:" + profile.id }
    private(set) var moveBackupLocation: String?
    var transferProgress: ((String, Int64, Int64) -> Void)?
    enum UploadPublicationStage { case uploaded, verified }
    typealias UploadPublication = @MainActor (UploadPublicationStage, OneDriveItem, String, URL) async throws -> Void
    var uploadPublication: UploadPublication?
    /// Peers must share logical aliases, including aliases retained by History.
    /// Index both directions so listing N entries does not scan/copy the entire
    /// registry N times. Keep aliases when relocating; only their paths change.
    private final class PathRegistry {
        var paths: [String: String] = [:]
        var identifiers: [String: String] = [:]
        func identifier(_ path: String) -> String {
            if let id = identifiers[path] {
                paths[id] = path // Preserve the provider's exact UTF-8 spelling.
                return id
            }
            let id = UUID().uuidString
            paths[id] = path; identifiers[path] = id
            return id
        }
        func relocate(_ source: String, _ target: String) {
            for (id, old) in paths where old == source || old.hasPrefix(source + "/") {
                paths[id] = target + String(old.dropFirst(source.count))
            }
            // A vanished old destination can still have a logical alias.
            // Preserve all forward aliases and choose one for future listings.
            identifiers.removeAll(keepingCapacity: true)
            for (id, path) in paths { identifiers[path] = id }
        }
    }
    private static var pathRegistries: [String: PathRegistry] = [:]
#if CLOUD_CHECKPOINT_TESTS
    static func resetPathRegistryForTest(profileID: String) {
        pathRegistries.removeValue(forKey: profileID)
    }
#endif
    private let registry: PathRegistry
    typealias Transport = (String, Data, String?, String, String, String?, URL?, @escaping (Data?, NSError?) -> Void) -> Void
    private let transport: Transport
    private let cancelTransport: (String) -> Void
    private let passwordProvider: (() throws -> String?)?
    private let nameValidator: (String) -> Bool
    private let pathValidator: (String) -> Bool
    private let describePath: (String) -> String
    private let allowsNativeExport: Bool
    private let usesRclone: Bool
    private let decodeDirectory: @Sendable (Data) throws -> [RemoteDirectoryItem]
    static let maximumNativeExportBytes: Int64 = 256 * 1024 * 1024
    func validFileName(_ name: String) -> Bool { nameValidator(name) }
    func accountIdentity() async throws -> String {
        try profile.validate()
        var account = profile; account.name = ""; account.rememberPassword = nil
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(account)
        return clientID + ":" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    func logicalPath(_ id: String?) throws -> String { try path(id) }
    func persistentPath(_ id: String?) throws -> String? { try path(id) }
    func restoreReference(_ id: String?, path: String?) async throws -> OneDriveItem {
        if let path {
            guard pathValidator(path), path.hasPrefix("/"), !path.contains("\0"), !path.split(separator: "/").contains("..") else { throw RemoteConnection.failure("remote_invalid") }
            return try await metadata(identifier(path))
        }
        return try await metadata(id)
    }
    init(_ profile: RemoteConnection, transport: Transport? = nil, cancel: ((String) -> Void)? = nil,
         password: (() throws -> String?)? = nil, validName: @escaping (String) -> Bool = RemoteConnection.validName,
         validPath: ((String) -> Bool)? = nil, describePath: ((String) -> String)? = nil,
         allowsNativeExport: Bool = false, usesRclone: Bool = false,
         decodeDirectory: @escaping @Sendable (Data) throws -> [RemoteDirectoryItem] = {
             try JSONDecoder().decode([RemoteDirectoryItem].self, from: $0)
         }) {
        self.profile = profile; passwordProvider = password
        if let existing = Self.pathRegistries[profile.id] { registry = existing }
        else {
            let created = PathRegistry()
            Self.pathRegistries[profile.id] = created; registry = created
        }
        self.allowsNativeExport = allowsNativeExport
        self.usesRclone = usesRclone
        self.decodeDirectory = decodeDirectory
        nameValidator = validName; pathValidator = validPath ?? profile.contains
        self.describePath = describePath ?? { profile.scheme + "://" + profile.host + ":\(profile.port)" + $0 }
#if targetEnvironment(macCatalyst)
        self.transport = transport ?? { id, connection, password, operation, path, destination, local, completion in
            guard let bridge = DesktopBridge.shared else { completion(nil, RemoteConnection.failure("remote_unavailable")); return }
            bridge.remoteOperation(id, connection: connection, password: password, operation: operation, path: path,
                                  destination: destination, localURL: local, completion: completion)
        }
        cancelTransport = cancel ?? { DesktopBridge.shared?.cancelRemoteOperation($0) }
#else
        self.transport = transport ?? { _, _, _, _, _, _, _, completion in completion(nil, RemoteConnection.failure("remote_unavailable")) }
        cancelTransport = cancel ?? { _ in }
#endif
        let rootID = "root:" + profile.id
        if let previous = registry.paths[rootID], previous != profile.root,
           registry.identifiers[previous] == rootID { registry.identifiers.removeValue(forKey: previous) }
        registry.paths[rootID] = profile.root
        registry.identifiers[profile.root] = rootID
    }
    private func path(_ id: String?) throws -> String {
        guard let value = id == nil ? profile.root : registry.paths[id!], pathValidator(value) else { throw RemoteConnection.failure("remote_invalid") }
        return value
    }
    private func identifier(_ path: String) -> String {
        registry.identifier(path)
    }
    private func childPath(_ parent: String, _ name: String) throws -> String {
        guard nameValidator(name) else { throw RemoteConnection.failure("remote_invalid") }
        return parent == "/" ? "/" + name : parent.trimmingCharacters(in: CharacterSet(charactersIn: "/")).withLeadingSlash + "/" + name
    }
    private func perform(_ operation: String, _ path: String, destination: String? = nil, local: URL? = nil) async throws -> Data {
        defer {
            if operation != "list" && !RcloneCommandPlan.downloadOperations.contains(operation) {
                NotificationCenter.default.post(name: OneDriveClient.listingChanged, object: clientID)
            }
        }
        try Task.checkCancellation(); try profile.validate()
        let data = try JSONEncoder().encode(profile), requestID = UUID().uuidString
        let password: String?
        if let passwordProvider { password = try passwordProvider() }
        else { password = try RemotePasswordStore.shared.password(for: profile) }
        let cancel = cancelTransport
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                transport(requestID, data, password, operation, path, destination, local) { reply, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: reply ?? Data()) }
                }
            }
        }, onCancel: { cancel(requestID) })
    }
    private func downloadedBytes(at destination: URL) -> Int64 {
        func regularSize(_ url: URL) -> Int64? {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_nlink == 1 else { return nil }
            return info.st_size
        }
        if let bytes = regularSize(destination) { return bytes }
        guard usesRclone else { return 0 }
        // rclone publishes the final filename atomically from its temporary
        // sibling. Measure only the regular partial for this owned download.
        let parent = destination.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        let candidates = names.filter { name in
            guard name.hasSuffix(".partial") else { return false }
            let prefix = name.dropLast(".partial".count)
            guard let dot = prefix.lastIndex(of: "."), dot != prefix.startIndex else { return false }
            let hash = prefix[prefix.index(after: dot)...].utf8
            return destination.lastPathComponent.hasPrefix(prefix[..<dot]) && hash.count == 8 &&
                hash.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        guard let candidate = candidates.first, candidates.count == 1 else { return 0 }
        return regularSize(parent.appendingPathComponent(candidate)) ?? 0
    }

    private func measuredDownload(_ path: String, local: URL, size: Int64, phase: String, operation: String = "download",
                                  limits: OnlinePreviewLimits? = nil, progress: ((Int64) -> Void)? = nil) async throws {
        func report(_ bytes: Int64) {
            if let progress { progress(bytes) }
            else { transferProgress?(phase, bytes, max(0, size)) }
        }
        if let limits {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in _ = try await self.perform(operation, path, local: local) }
                group.addTask { @MainActor in
                    var previous: Int64 = 0
                    var activity = ProcessInfo.processInfo.systemUptime
                    do {
                        while true {
                            try Task.checkCancellation()
                            let count = self.downloadedBytes(at: local)
                            try limits.validate(count)
                            if count != previous {
                                previous = count
                                activity = ProcessInfo.processInfo.systemUptime
                                if size > 0 { limits.reportProgress?(min(count, size - 1), size) }
                            }
                            if ProcessInfo.processInfo.systemUptime - activity > limits.stallTimeout {
                                throw OneDriveFailure.message(L10n.get("preview_timeout"))
                            }
                            if !limits.isThumbnail {
                                self.transferProgress?(phase, size < 0 ? count : min(count, max(0, size - 1)), max(0, size))
                            }
                            try await Task.sleep(nanoseconds: 100_000_000)
                        }
                    } catch {
                        // The transport may still own the partial file.
                        // Report the error now, then wait for cleanup safely.
                        if !Task.isCancelled { limits.reportFailure?(error) }
                        throw error
                    }
                }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
            return
        }
        report(0)
        let monitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let count = self.downloadedBytes(at: local)
                // 100% is reserved for the caller's completed integrity check.
                report(size < 0 ? count : min(count, max(0, size - 1)))
                do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            }
        }
        defer { monitor.cancel() }
        _ = try await perform(operation, path, local: local)
    }
    func children(of id: String?) async throws -> [OneDriveItem] {
        try await directoryItems(path(id))
    }
    private func directoryRows(_ parent: String) async throws -> [RemoteDirectoryItem] {
        let data = try await perform("list", parent)
        try Task.checkCancellation()
        let decode = decodeDirectory
        let worker = Task.detached(priority: .userInitiated) { try decode(data) }
        let rows = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        return rows
    }
    private func directoryItem(_ entry: RemoteDirectoryItem, parent: String) throws -> OneDriveItem {
        let itemPath = try childPath(parent, entry.name)
        // iCloud includes its validated server revision in the listing
        // fingerprint even when rclone cannot provide a content hash.
        return OneDriveItem(id: identifier(itemPath), name: entry.name, size: entry.size >= 0 ? entry.size : nil,
            folder: entry.directory ? .init(childCount: nil) : nil, lastModifiedDateTime: entry.modified,
            eTag: entry.version, parentReference: .init(id: identifier(parent)), providerID: entry.providerID,
            thumbnailVersionIsMetadataOnly: entry.hasContentHash != true && entry.providerRevision == nil,
            providerRevision: entry.providerRevision)
    }
    private func directoryItems(_ parent: String, rejectUnsafe: Bool = false) async throws -> [OneDriveItem] {
        let listing = try await directoryRows(parent)
        if rejectUnsafe && listing.contains(where: \.unsafe) { throw RemoteConnection.failure("remote_listing") }
        return try visibleDirectoryItems(listing, parent: parent)
    }
    private func visibleDirectoryItems(_ listing: [RemoteDirectoryItem], parent: String) throws -> [OneDriveItem] {
        return try listing.compactMap { $0.unsafe ? nil : try directoryItem($0, parent: parent) }
    }
    func displayChildren(at parent: String) async throws -> (items: [OneDriveItem], hidesNameCollisions: Bool) {
        let listing = try await directoryRows(parent)
        return (try visibleDirectoryItems(listing, parent: parent), listing.contains { $0.nameCollision == true })
    }
    func toolChildren(of id: String?) async throws -> [OneDriveItem] {
        try await directoryItems(path(id), rejectUnsafe: true)
    }
    func folderSizeChildren(of id: String) async throws -> [OneDriveItem?] {
        let parent = try path(id)
        return try await directoryRows(parent).map { $0.unsafe ? nil : try directoryItem($0, parent: parent) }
    }
    func metadata(_ id: String?) async throws -> OneDriveItem {
        let value = try path(id)
        if value == profile.root {
            return OneDriveItem(id: identifier(value), name: profile.name, size: nil, folder: .init(childCount: nil),
                lastModifiedDateTime: nil, eTag: "root", root: [:])
        }
        let parent = (value as NSString).deletingLastPathComponent
        // References are logical paths, not server-issued IDs. An externally
        // removed name can leave an old alias when another item is moved there.
        // Resolve the requested path, retaining its caller's reference, rather
        // than depending on nondeterministic Dictionary iteration order.
        guard let item = try await children(of: identifier(parent)).first(where: { $0.name == (value as NSString).lastPathComponent }),
              let id else { throw RemoteConnection.failure("remote_missing") }
        return OneDriveItem(id: id, name: item.name, size: item.size, folder: item.folder,
            lastModifiedDateTime: item.lastModifiedDateTime, eTag: item.eTag,
            parentReference: item.parentReference, providerID: item.providerID,
            thumbnailVersionIsMetadataOnly: item.thumbnailVersionIsMetadataOnly, providerRevision: item.providerRevision)
    }
    private func vacant(_ name: String, parent: String?) async throws {
        guard nameValidator(name) else { throw RemoteConnection.failure("remote_invalid") }
        try requireVacant(name, in: await directoryRows(path(parent)))
    }
    private func requireVacant(_ name: String, in listing: [RemoteDirectoryItem]) throws {
        guard !listing.contains(where: { $0.unsafe && $0.nameCollision != true }) else { throw RemoteConnection.failure("remote_listing") }
        guard !listing.contains(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(name) }) else { throw OneDriveFailure.nameConflict }
    }
    func createFolder(_ name: String, parent: String?) async throws {
        try await vacant(name, parent: parent)
        _ = try await perform("mkdir", childPath(path(parent), name))
    }
    func validateDestination(_ parent: String?, excluding itemID: String) async throws {
        let destination = try path(parent), source = try path(itemID)
        guard destination != source, !destination.hasPrefix(source + "/") else { throw RemoteConnection.failure("remote_cycle") }
    }
    func rename(_ item: OneDriveItem, to name: String) async throws {
        let parent = identifier((try path(item.id) as NSString).deletingLastPathComponent)
        try await move(item, parent: parent, name: name)
    }
    func move(_ item: OneDriveItem, parent: String?, name: String? = nil) async throws {
        let (source, target) = try await checkedMovePaths(item, parent: parent, name: name)
        _ = try await perform("rename", source, destination: target)
        registry.relocate(source, target)
    }
    private func checkedMovePaths(_ item: OneDriveItem, parent: String?, name: String?) async throws -> (String, String) {
        let source = try path(item.id), targetName = name ?? item.name
        try await validateDestination(parent, excluding: item.id)
        let destinationParent = try path(parent)
        let target = try childPath(destinationParent, targetName)
        if (source as NSString).deletingLastPathComponent == destinationParent {
            // One fresh listing proves both vacancy and the source revision for a same-folder rename.
            let listing = try await directoryRows(destinationParent)
            try requireVacant(targetName, in: listing)
            guard let current = listing.first(where: { !$0.unsafe && $0.name == (source as NSString).lastPathComponent }) else {
                throw RemoteConnection.failure("remote_missing")
            }
            guard current.version == item.eTag, current.providerID == item.providerID else {
                throw RemoteConnection.failure("remote_changed")
            }
        } else {
            try await vacant(targetName, parent: parent)
            let current = try await metadata(item.id)
            guard current.eTag == item.eTag, current.providerID == item.providerID else {
                throw RemoteConnection.failure("remote_changed")
            }
        }
        guard try path(item.id) == source, try path(parent) == destinationParent else { throw RemoteConnection.failure("remote_changed") }
        return (source, target)
    }
    func recycle(_ item: OneDriveItem) async throws {
        guard try await metadata(item.id).eTag == item.eTag else { throw RemoteConnection.failure("remote_changed") }
        // Nonempty directories are deliberately not removed recursively.
        _ = try await perform(item.isFolder ? "rmdir" : "delete", path(item.id))
    }
    func verifiedFileSnapshot(_ item: OneDriveItem) async throws -> (OneDriveItem, [String: String]) {
        // Use the same fresh metadata for the version proof and download.
        // A second pre-read lookup could silently adopt a different revision.
        let current = try await metadata(item.id)
        guard current.name == item.name, !current.isFolder, current.eTag == item.eTag,
              current.providerID == item.providerID else { throw RemoteConnection.failure("remote_changed") }
        return try await verifiedListedFileSnapshot(current)
    }
    /// The caller has just fetched this entry from the provider. The download
    /// still verifies the exact path, identity, version and size on completion.
    func verifiedListedFileSnapshot(_ current: OneDriveItem) async throws -> (OneDriveItem, [String: String]) {
        guard !current.isFolder else { throw RemoteConnection.failure("remote_changed") }
        guard current.size.map({ $0 >= 0 }) == true else { throw RemoteConnection.failure("remote_unknown_size") }
        let url = try await downloadListedFile(current)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        return (current, try await RemoteContent.snapshotAsync(url))
    }
    func remoteSnapshot(_ item: OneDriveItem) async throws -> [String: String] {
        if !item.isFolder { return try await verifiedFileSnapshot(item).1 }
        let url = try await (allowsNativeExport ? downloadOriginalDirectory(item) : downloadTree(item))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        return try await Task.detached { try RemoteContent.snapshot(url) }.value
    }
    private func downloadOriginalDirectory(_ item: OneDriveItem) async throws -> URL {
        // Exported office bytes are not the native Google object. They may be
        // copied or previewed. Bind mutation proofs to the preflight listing
        // so an export arriving during the download cannot become a proof.
        let root = try await metadata(item.id)
        guard root.isFolder, root.eTag == item.eTag, root.providerID == item.providerID else {
            throw RemoteConnection.failure("remote_changed")
        }
        var remaining: [String: String] = [:]
        func collect(_ entry: OneDriveItem, relative: String, depth: Int) async throws {
            try Task.checkCancellation()
            guard depth < 100, remaining.count < 99_999 else { throw RemoteConnection.failure("remote_limit") }
            guard let version = entry.eTag, remaining[relative] == nil else { throw RemoteConnection.failure("remote_changed") }
            guard entry.isFolder || entry.size.map({ $0 >= 0 }) == true else { throw RemoteConnection.failure("remote_unknown_size") }
            remaining[relative] = version
            if entry.isFolder {
                for child in try await toolChildren(of: entry.id) {
                    let path = relative.isEmpty ? child.name : relative + "/" + child.name
                    try await collect(child, relative: path, depth: depth + 1)
                }
            }
        }
        try await collect(root, relative: "", depth: 0)
        let url = try await downloadTree(root, verifyEntry: { entry, relative in
            guard let version = remaining.removeValue(forKey: relative), entry.eTag == version,
                  entry.isFolder || entry.size.map({ $0 >= 0 }) == true else { throw RemoteConnection.failure("remote_changed") }
        })
        do {
            guard remaining.isEmpty else { throw RemoteConnection.failure("remote_changed") }
            let latest = try await metadata(root.id)
            guard latest.isFolder, latest.eTag == root.eTag, latest.providerID == root.providerID else {
                throw RemoteConnection.failure("remote_changed")
            }
            return url
        } catch {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            throw error
        }
    }
    func recycleUnchanged(_ item: OneDriveItem, snapshot: [String: String]) async throws {
        try await recycleUnchanged(item, snapshot: snapshot, recoveryName: nil)
    }
    func recycleUnchanged(_ item: OneDriveItem, snapshot: [String: String], recoveryName: String?) async throws {
        _ = try await retainUnchanged(item, snapshot: snapshot, recoveryName: recoveryName)
    }
    func retainUnchanged(_ item: OneDriveItem, snapshot: [String: String], recoveryName: String?) async throws -> OneDriveItem {
        moveBackupLocation = nil
        guard !snapshot.isEmpty, try await remoteSnapshot(item) == snapshot else { throw RemoteConnection.failure("remote_changed") }
        let original = try path(item.id), parent = (original as NSString).deletingLastPathComponent
        let backup = try childPath(parent, recoveryName ?? ".OpenCommander-Recovery-" + UUID().uuidString)
        if let recoveryName {
            try Task.checkCancellation()
            let (source, target) = try await checkedMovePaths(item, parent: identifier(parent), name: recoveryName)
            guard source == original, target == backup else { throw RemoteConnection.failure("remote_changed") }
            do {
                _ = try await perform("rename", source, destination: target)
            } catch {
                let mutationError = error as NSError
                let prefix = ".OpenCommander-Recovery-"
                guard mutationError.domain == "OpenCommander.Remote",
                      ["remote_ssh_failed", "remote_ftp_failed"].contains(mutationError.localizedDescription),
                      recoveryName.hasPrefix(prefix), UUID(uuidString: String(recoveryName.dropFirst(prefix.count))) != nil else { throw error }
                // The server can apply a rename before losing its reply. Adopt
                // only the exact reserved object after fresh read-only proof.
                do {
                    let retained = try await recoveryCandidate(item, parent: parent, name: recoveryName)
                    guard try await remoteSnapshot(retained) == snapshot else { throw RemoteConnection.failure("remote_changed") }
                    _ = try await recoveryCandidate(item, parent: parent, name: recoveryName)
                    guard try path(item.id) == source else { throw RemoteConnection.failure("remote_changed") }
                } catch { throw mutationError }
            }
            registry.relocate(source, target)
        } else {
            _ = try await perform("rename", original, destination: backup)
            registry.relocate(original, backup)
        }
        do {
            let archived = try await metadata(item.id)
            guard recoveryName == nil || archived.providerID == item.providerID,
                  try await remoteSnapshot(archived) == snapshot else { throw RemoteConnection.failure("remote_changed") }
            try Task.checkCancellation()
            // The original name is gone and the server copy remains intact.
            moveBackupLocation = describePath(backup)
            return archived
        } catch {
            let verificationError = error
            // A cancelled verification must not cancel its own rollback. Prove
            // the retained object again before restoring it to a vacant name.
            let rollback = Task { @MainActor in
                let archived = try await self.metadata(item.id)
                guard try self.path(archived.id) == backup, archived.providerID == item.providerID,
                      try await self.remoteSnapshot(archived) == snapshot else {
                    throw RemoteConnection.failure("remote_changed")
                }
                try await self.move(archived, parent: self.identifier(parent), name: item.name)
            }
            do {
                try await rollback.value
            } catch { moveBackupLocation = describePath(backup) }
            throw verificationError
        }
    }
    private func recoveryCandidate(_ item: OneDriveItem, parent: String, name: String) async throws -> OneDriveItem {
        let rows = try await directoryRows(parent)
        try requireVacant(item.name, in: rows)
        let key = OneDriveConflictNames.key(name)
        let matches = rows.filter { OneDriveConflictNames.key($0.name) == key }
        guard matches.count == 1, let row = matches.first, !row.unsafe,
              row.name == name, row.directory == item.isFolder,
              row.version == item.eTag, row.providerID == item.providerID else { throw RemoteConnection.failure("remote_changed") }
        return try directoryItem(row, parent: parent)
    }
    func upload(_ url: URL, parent: String?) async throws {
        try await upload(url, parent: parent, temporaryPrefix: ".opencommander-")
    }
    func upload(_ url: URL, parent: String?, temporaryPrefix: String) async throws {
        try await vacant(url.lastPathComponent, parent: parent)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw RemoteConnection.failure("remote_unsupported_item")
        }
        let base = try path(parent), temporary = try childPath(base, temporaryPrefix + UUID().uuidString)
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size >= 0 else { throw RemoteConnection.failure("remote_changed") }
        let expectedSize = Int64(size)
        let destination = try childPath(base, url.lastPathComponent)
        transferProgress?("remote_upload_phase", 0, expectedSize)
        _ = try await perform("upload", temporary, local: url)
        let publicationItem: OneDriveItem?
        if let callback = uploadPublication {
            let item = try await metadata(identifier(temporary))
            guard item.providerID != nil, !item.isFolder, item.size == expectedSize else {
                throw RemoteConnection.failure("remote_changed")
            }
            // Record the identity of the acknowledged private upload before
            // rereading its bytes. A paused verifier can resume on this object.
            try await callback(.uploaded, item, destination, url)
            publicationItem = item
        } else { publicationItem = nil }
        transferProgress?("remote_upload_phase", expectedSize, expectedSize)
        // Read back before reporting success or allowing local source removal.
        let staging = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("OpenCommander-Verify-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        try await measuredDownload(temporary, local: staging, size: expectedSize, phase: "remote_verify_phase")
        let original = try await Task.detached { try Self.hash(url) }.value
        let uploaded = try await Task.detached { try Self.hash(staging) }.value
        guard original == uploaded else { throw RemoteConnection.failure("remote_changed") }
        transferProgress?("remote_verify_phase", expectedSize, expectedSize)
        if let item = publicationItem, let callback = uploadPublication {
            let fresh = try await metadata(item.id)
            guard item.providerID != nil, fresh.providerID == item.providerID, !fresh.isFolder,
                  fresh.name == item.name, fresh.size == expectedSize else { throw RemoteConnection.failure("remote_changed") }
            try await callback(.verified, fresh, destination, url)
        }
        try await vacant(url.lastPathComponent, parent: parent)
        try Task.checkCancellation()
        _ = try await perform("rename", temporary, destination: destination)
    }
    nonisolated private static func hash(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty { try Task.checkCancellation(); hash.update(data: data) }
        return Data(hash.finalize())
    }
    func uploadTree(_ url: URL, parent: String?) async throws {
        _ = try await Task.detached { try RemoteContent.snapshot(url) }.value
        func visit(_ url: URL, parent: String?, depth: Int) async throws {
            try Task.checkCancellation()
            guard depth < 100 else { throw RemoteConnection.failure("remote_limit") }
            if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try await createFolder(url.lastPathComponent, parent: parent)
                let folder = identifier(try childPath(path(parent), url.lastPathComponent))
                for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) { try await visit(child, parent: folder, depth: depth + 1) }
            } else { try await upload(url, parent: parent) }
        }
        try await visit(url, parent: parent, depth: 0)
    }
    func download(_ item: OneDriveItem) async throws -> URL {
        try await download(item, limits: nil)
    }
    func downloadListedVersion(_ item: OneDriveItem) async throws -> URL {
        try await download(item, limits: nil, requiresListedVersion: true)
    }
    func downloadPreview(_ item: OneDriveItem, limits: OnlinePreviewLimits) async throws -> URL {
        try limits.validate(item.size)
        return try await limits.run { try await self.download(item, limits: $0) }
    }
    private func download(_ item: OneDriveItem, limits: OnlinePreviewLimits?, requiresListedVersion: Bool = false) async throws -> URL {
        guard !item.isFolder, nameValidator(item.name) else { throw RemoteConnection.failure("remote_invalid") }
        let current = try await metadata(item.id)
        try limits?.validate(current.size)
        if (requiresListedVersion || limits?.requiresListedVersion == true), !current.matchesContentSelection(item) {
            throw RemoteConnection.failure("remote_changed")
        }
        if limits?.isThumbnail == true, current.thumbnailVersion != item.thumbnailVersion || current.size != item.size {
            throw RemoteConnection.failure("remote_changed")
        }
        guard current.name == item.name, !current.isFolder else { throw RemoteConnection.failure("remote_changed") }
        return try await downloadListedFile(current, limits: limits)
    }
    private func downloadListedFile(_ current: OneDriveItem, limits: OnlinePreviewLimits? = nil,
                                    progress: ((Int64, Bool) -> Void)? = nil) async throws -> URL {
        let exporting = current.size == nil && allowsNativeExport
        guard exporting || (current.size ?? -1) >= 0 else { throw RemoteConnection.failure("remote_unknown_size") }
        guard let version = current.eTag else { throw RemoteConnection.failure("remote_changed") }
        let sourcePath = try path(current.id)
        let knownSize = current.size ?? -1
        let container = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("OpenCommander-Remote-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: false)
        let file = container.appendingPathComponent(current.name)
        do {
            let meter: ((Int64) -> Void)? = progress.map { callback in { callback($0, false) } }
            let download = exporting ? "export" : "download"
            let operation = usesRclone && limits != nil ? "preview-" + download : download
            try await measuredDownload(sourcePath, local: file, size: knownSize, phase: "remote_download_phase",
                                       operation: operation, limits: limits, progress: meter)
            try Task.checkCancellation()
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
            try limits?.validate(size)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  exporting ? (size >= 0 && size <= Self.maximumNativeExportBytes) : size == knownSize,
                  try path(current.id) == sourcePath else { throw RemoteConnection.failure("remote_changed") }
            let after = try await metadata(current.id)
            guard try path(current.id) == sourcePath, after.eTag == version,
                  after.providerID == current.providerID, after.size == current.size,
                  after.name == current.name, !after.isFolder else { throw RemoteConnection.failure("remote_changed") }
            if let progress { progress(size, true) }
            else if limits?.isThumbnail != true { transferProgress?("remote_download_phase", size, size) }
            return file
        } catch { try? FileManager.default.removeItem(at: container); throw error }
    }
    func downloadTree(_ item: OneDriveItem) async throws -> URL {
        try await downloadTree(item, verifyEntry: nil)
    }
    func downloadTree(_ item: OneDriveItem, progress: ((Int64, Int) -> Void)? = nil,
                      checkpoint: (any CloudFolderDownloadStaging)? = nil,
                      verifyEntry: ((OneDriveItem, String) throws -> Void)?) async throws -> URL {
        if !item.isFolder { return try await download(item) }
        let container: URL?, root: URL
        if let checkpoint { container = nil; root = checkpoint.payload }
        else {
            let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("OpenCommander-Remote-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
            container = temporary; root = temporary.appendingPathComponent(item.name)
        }
        var count = 0
        var verifiedBytes: Int64 = 0
        var verifiedFiles = 0
        let reportFile: ((Int64, Bool) -> Void)? = progress.map { report in
            { bytes, verified in
                let cumulative = verifiedBytes + min(bytes, Int64.max - verifiedBytes)
                if verified {
                    verifiedBytes = cumulative
                    verifiedFiles += 1
                }
                report(cumulative, verifiedFiles)
            }
        }
        func visit(_ item: OneDriveItem, _ url: URL, _ relative: String, _ depth: Int) async throws {
            count += 1; try Task.checkCancellation()
            guard depth < 100, count < 100_000, nameValidator(item.name) else { throw RemoteConnection.failure("remote_limit") }
            try verifyEntry?(item, relative)
            if item.isFolder {
                if let checkpoint { try checkpoint.visitDirectory(url, path: relative) }
                else { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
                for child in try await directoryItems(path(item.id), rejectUnsafe: true) {
                    let path = relative.isEmpty ? child.name : relative + "/" + child.name
                    try await visit(child, url.appendingPathComponent(child.name), path, depth + 1)
                }
            } else {
                // The recursive listing already supplies the pre-read version.
                // Each file still needs its own fresh check after the download.
                if let checkpoint, let bytes = try await checkpoint.restoreFile(url, path: relative) {
                    reportFile?(bytes, true)
                    return
                }
                let meter: ((Int64, Bool) -> Void)? = checkpoint == nil ? reportFile : reportFile.map { callback in
                    { bytes, verified in if !verified { callback(bytes, false) } }
                }
                let source = try await downloadListedFile(item, progress: meter)
                defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
                if let checkpoint {
                    let bytes = try await checkpoint.retainFile(source, at: url, path: relative)
                    reportFile?(bytes, true)
                } else { try FileManager.default.moveItem(at: source, to: url) }
            }
        }
        do { try await visit(item, root, "", 0); return root }
        catch { if let container { try? FileManager.default.removeItem(at: container) }; throw error }
    }
    func hasSavedLogin() throws -> Bool { true }
    func beginLogin() async throws -> OneDriveDeviceCode { throw RemoteConnection.failure("remote_invalid") }
    func completeLogin(_ code: OneDriveDeviceCode) async throws { throw RemoteConnection.failure("remote_invalid") }
    func disconnect() throws { }
}
private extension String { var withLeadingSlash: String { "/" + self } }

/// Shared, bounded tools for OneDrive and direct server connections.
@MainActor enum CommanderOnlineTools {
    struct Replacement {
        let previous: OneDriveItem
        let replacement: OneDriveItem
        let parent: String?
        let name: String
        let previousContent: [String: String]
        let replacementContent: [String: String]
        var uploadedOwnership: CloudUndoPayload? = nil
        var nativePrevious: CloudUndoPayload.NativeReplacementProof? = nil
        var providerPrevious: CloudUndoPayload.ProviderReplacementProof? = nil
    }
    static func contentSnapshot(_ client: any CommanderOnlineClient, item: OneDriveItem) async throws -> [String: String] {
        let url = try await client.downloadTree(item)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        return try await RemoteContent.snapshotAsync(url)
    }
    /// Preserve the old object under a unique name, then create and read back
    /// the new object. Never issue an unconditional content overwrite. Graph's
    /// move uses If-Match and conflictBehavior=fail; other clients retain their
    /// own fresh-version and vacant-name checks.
    static func replace(_ client: any CommanderOnlineClient, existing: OneDriveItem,
                        with source: URL, parent: String?) async throws -> Replacement {
        guard source.lastPathComponent == existing.name, existing.eTag != nil,
              try await client.children(of: parent).contains(where: { $0.id == existing.id }),
              try await client.metadata(existing.id).eTag == existing.eTag else { throw RemoteConnection.failure("remote_changed") }
        let original = try await contentSnapshot(client, item: existing)
        let desired = try await RemoteContent.snapshotAsync(source)
        try Task.checkCancellation()
        let recoveryName = ".OpenCommander-Replaced-" + UUID().uuidString
        try await client.move(existing, parent: parent, name: recoveryName)
        do {
            let backup = try await client.metadata(existing.id)
            guard try await contentSnapshot(client, item: backup) == original else { throw RemoteConnection.failure("remote_changed") }
            try Task.checkCancellation()
            try await client.uploadTree(source, parent: parent)
            guard let result = try await client.children(of: parent).first(where: { $0.name == existing.name }),
                  try await contentSnapshot(client, item: result) == desired else { throw RemoteConnection.failure("remote_changed") }
            return Replacement(previous: backup, replacement: result, parent: parent, name: existing.name,
                previousContent: original, replacementContent: desired)
        } catch {
            let failure = error
            // Cancellation must not cancel the narrow rollback of our own
            // displaced object. An unexpected target is never removed.
            let restored = await Task { @MainActor in
                do {
                    guard !(try await client.children(of: parent)).contains(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(existing.name) }) else { return false }
                    let backup = try await client.metadata(existing.id)
                    guard try await contentSnapshot(client, item: backup) == original else { return false }
                    try await client.move(backup, parent: parent, name: existing.name)
                    return true
                } catch { return false }
            }.value
            if restored { throw failure }
            throw NSError(domain: "OpenCommander.Remote", code: 40, userInfo: [
                NSLocalizedDescriptionKey: "remote_replace_recovery", "recoveryName": recoveryName, NSUnderlyingErrorKey: failure])
        }
    }
    /// Undo swaps the verified old content back without deleting the new copy.
    /// Changed targets/backups or occupied original names refuse the swap.
    static func undoReplacement(_ client: any CommanderOnlineClient, record: Replacement) async throws -> OneDriveItem {
        let current = try await client.metadata(record.replacement.id)
        let previous = try await client.metadata(record.previous.id)
        guard current.name == record.name,
              try await contentSnapshot(client, item: current) == record.replacementContent,
              try await contentSnapshot(client, item: previous) == record.previousContent else { throw RemoteConnection.failure("remote_changed") }
        try Task.checkCancellation()
        let preservedName = ".OpenCommander-Undo-" + UUID().uuidString
        try await client.move(current, parent: record.parent, name: preservedName)
        do {
            try await client.move(previous, parent: record.parent, name: record.name)
            return try await client.metadata(current.id)
        } catch {
            let failure = error
            await Task { @MainActor in
                do {
                    guard !(try await client.children(of: record.parent)).contains(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(record.name) }) else { return }
                    let retained = try await client.metadata(current.id)
                    guard try await contentSnapshot(client, item: retained) == record.replacementContent else { return }
                    try await client.move(retained, parent: record.parent, name: record.name)
                } catch { }
            }.value
            throw failure
        }
    }
    struct Entry { let item: OneDriveItem; let ancestors: [OneDriveItem]; let path: String }
    struct Rename { let item: OneDriveItem; let name: String }
    static func verifiedFolderSize(
        _ client: any CommanderOnlineClient, selected: OneDriveItem, timeout: TimeInterval = 10,
        checkContext: () throws -> Void = {}
    ) async throws -> (item: OneDriveItem, report: BoundedFolderSize.Report) {
        let started = ProcessInfo.processInfo.systemUptime
        try checkContext()
        guard selected.canCalculateFolderSize else { throw RemoteConnection.failure("remote_changed") }
        do {
            let current = try await DirectoryReadDeadline.read(within: timeout) {
                try await client.metadata(selected.id)
            }
            try Task.checkCancellation()
            try checkContext()
            guard selected.matchesPropertiesEntry(current), current.canCalculateFolderSize else {
                throw RemoteConnection.failure("remote_changed")
            }
            // Like the local properties scan, leave time to verify that the
            // selected directory still owns its path before displaying totals.
            let deadline = started + timeout
            let scanDeadline = deadline - min(1, timeout / 10)
            let report = try await folderSize(client, root: current,
                timeout: scanDeadline - ProcessInfo.processInfo.systemUptime)
            try checkContext()
            let verified = try await DirectoryReadDeadline.read(within: deadline - ProcessInfo.processInfo.systemUptime) {
                try await client.metadata(current.id)
            }
            try Task.checkCancellation()
            try checkContext()
            guard current.matchesPropertiesEntry(verified), verified.canCalculateFolderSize else {
                throw RemoteConnection.failure("remote_changed")
            }
            return (verified, report)
        } catch DirectoryReadDeadline.elapsed {
            try Task.checkCancellation()
            try checkContext()
            var report = BoundedFolderSize.Report()
            report.limit = "folder_size_time_limit"
            return (selected, report)
        }
    }

    /// Properties scan only. No downloads or mutation; incomplete provider
    /// listings, unknown sizes and traversal bounds remain visible to the user.
    static func folderSize(_ client: any CommanderOnlineClient, root: OneDriveItem,
                           timeout: TimeInterval = 10, maximumEntries: Int = 100_000,
                           clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) async throws -> BoundedFolderSize.Report {
        var report = BoundedFolderSize.Report()
        guard root.canCalculateFolderSize else { report.errors = 1; return report }
        let started = clock()
        var pending: [(OneDriveItem, Int)] = [(root, 0)], seen: Set<String> = [root.id]
        while let (folder, depth) = pending.popLast() {
            try Task.checkCancellation()
            let remaining = timeout - (clock() - started)
            guard remaining.isFinite, remaining > 0 else { report.limit = "folder_size_time_limit"; break }
            guard depth < 100 else { report.limit = "folder_size_entry_limit"; continue }
            let children: [OneDriveItem?]
            do {
                children = try await DirectoryReadDeadline.read(within: remaining) {
                    try await client.folderSizeChildren(of: folder.id)
                }
            } catch DirectoryReadDeadline.elapsed {
                try Task.checkCancellation()
                report.limit = "folder_size_time_limit"
                break
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                report.errors += 1; continue
            }
            try Task.checkCancellation()
            guard clock() - started < timeout else { report.limit = "folder_size_time_limit"; break }
            for row in children {
                let batchBoundary = report.entries.isMultiple(of: 128)
                if batchBoundary { await Task.yield() }
                try Task.checkCancellation()
                if batchBoundary, clock() - started >= timeout {
                    report.limit = "folder_size_time_limit"
                    return report
                }
                guard report.entries < maximumEntries else { report.limit = "folder_size_entry_limit"; return report }
                report.entries += 1
                guard let item = row, item.deleted == nil else { report.errors += 1; continue }
                // Like a local symlink, a known online link is outside the scan.
                guard !item.isOnlineLink else { continue }
                guard seen.insert(item.id).inserted else { report.errors += 1; continue }
                if BoundedFolderSize.isRecoveryName(item.name, isDirectory: item.isFolder) { continue }
                if item.isFolder {
                    report.subfolders += 1
                    pending.append((item, depth + 1))
                } else {
                    report.files += 1
                    guard let bytes = item.size, bytes >= 0 else { report.errors += 1; continue }
                    let sum = report.bytes.addingReportingOverflow(bytes)
                    guard !sum.overflow else { report.limit = "folder_size_overflow"; return report }
                    report.bytes = sum.partialValue
                }
            }
        }
        return report
    }

    static func resolve(_ path: String, client: any CommanderOnlineClient) async throws -> [OneDriveItem] {
        guard path.hasPrefix("/"), !path.contains("\0"), !path.split(separator: "/").contains("..") else { throw RemoteConnection.failure("remote_invalid") }
        var result: [OneDriveItem] = []
        for name in path.split(separator: "/") {
            try Task.checkCancellation()
            guard result.count < 100, let item = try await client.children(of: result.last?.id).first(where: { $0.name == name && $0.isFolder }) else { throw RemoteConnection.failure("remote_missing") }
            result.append(item)
        }
        return result
    }
    static func scan(_ client: any CommanderOnlineClient, ancestors: [OneDriveItem], hidden: Bool, skipLinks: Bool = false,
                     progress: (Int) -> Void = { _ in }) async throws -> [Entry] {
        var entries: [Entry] = [], seen = Set<String>()
        func visit(_ parents: [OneDriveItem], relative: String, depth: Int) async throws {
            try Task.checkCancellation()
            guard depth < 100 else { throw RemoteConnection.failure("remote_limit") }
            let children = try await client.toolChildren(of: parents.last?.id)
            // A provider may acknowledge a request after cancellation. Empty
            // replies never enter the loop, so check the await boundary too.
            try Task.checkCancellation()
            for item in children {
                try Task.checkCancellation()
                if skipLinks && (item.isOnlineLink || item.deleted != nil) { continue }
                if !hidden && item.name.hasPrefix(".") { continue }
                guard entries.count < 100_000, seen.insert(item.id).inserted else { throw RemoteConnection.failure("remote_limit") }
                let path = relative.isEmpty ? item.name : relative + "/" + item.name
                entries.append(.init(item: item, ancestors: parents, path: path)); progress(entries.count)
                if item.isFolder { try await visit(parents + [item], relative: path, depth: depth + 1) }
            }
        }
        try await visit(ancestors, relative: "", depth: 0)
        try Task.checkCancellation()
        return entries
    }
    static func matches(_ name: String, query: String, caseSensitive: Bool) throws -> Bool {
        let query = query.precomposedStringWithCanonicalMapping
        let glob = query.contains("*") || query.contains("?")
        let pattern = NSRegularExpression.escapedPattern(for: query).replacingOccurrences(of: "\\*", with: ".*").replacingOccurrences(of: "\\?", with: ".")
        let regex = try NSRegularExpression(pattern: glob ? "^" + pattern + "$" : pattern, options: caseSensitive ? [] : .caseInsensitive)
        let name = name.precomposedStringWithCanonicalMapping
        return regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }
    static func content(_ client: any CommanderOnlineClient, ancestors: [OneDriveItem], hidden: Bool,
                        progress: (Int, Int) -> Void = { _, _ in }) async throws -> [String: String] {
        let entries = try await scan(client, ancestors: ancestors, hidden: hidden)
        var result: [String: String] = [:]
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            if entry.item.isFolder { result[entry.path] = "directory" }
            else {
                let url = try await client.download(entry.item)
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                result[entry.path] = try await RemoteContent.snapshotAsync(url)[""]!
            }
            progress(index + 1, entries.count)
        }
        let after = try await scan(client, ancestors: ancestors, hidden: hidden)
        try Task.checkCancellation()
        func versions(_ entries: [Entry]) -> [String: String] {
            Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0.item.id + "|" + ($0.item.eTag ?? "")) })
        }
        guard versions(entries) == versions(after) else { throw RemoteConnection.failure("remote_changed") }
        try Task.checkCancellation()
        return result
    }
    static func renamePlan(_ client: any CommanderOnlineClient, parent: String?, selected: [OneDriveItem], fields: [String]) async throws -> [Rename] {
        guard fields.count == 5, !selected.isEmpty, selected.count <= 10_000,
              let start = Int(fields[3]), start >= 0, start <= Int.max - selected.count,
              let digits = Int(fields[4]), (1...9).contains(digits) else { throw RemoteConnection.failure("remote_invalid") }
        let siblings = try await client.children(of: parent)
        let tokens = try NSRegularExpression(pattern: "\\[(N|E|C)\\]")
        var seen = Set<String>(), plan: [Rename] = []
        for (index, item) in selected.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }).enumerated() {
            try Task.checkCancellation()
            guard let current = siblings.first(where: { $0.id == item.id }), current.eTag != nil, current.name == item.name, current.eTag == item.eTag else { throw RemoteConnection.failure("remote_changed") }
            let url = URL(fileURLWithPath: item.name), ext = item.isFolder ? "" : url.pathExtension
            let stem = ext.isEmpty ? item.name : url.deletingPathExtension().lastPathComponent
            var name = fields[0]
            for match in tokens.matches(in: fields[0], range: NSRange(fields[0].startIndex..., in: fields[0])).reversed() {
                let token = (fields[0] as NSString).substring(with: match.range)
                let value = token == "[N]" ? stem : token == "[E]" ? (ext.isEmpty ? "" : "." + ext) : String(format: "%0*d", digits, start + index)
                name = (name as NSString).replacingCharacters(in: match.range, with: value)
            }
            if !fields[1].isEmpty { name = name.replacingOccurrences(of: fields[1], with: fields[2]) }
            guard client.validFileName(name), seen.insert(OneDriveConflictNames.key(name)).inserted,
                  !siblings.contains(where: { $0.id != item.id && OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(name) }),
                  name == item.name || OneDriveConflictNames.key(name) != OneDriveConflictNames.key(item.name) else { throw OneDriveFailure.nameConflict }
            plan.append(.init(item: current, name: name))
        }
        return plan
    }
    static func rename(_ client: any CommanderOnlineClient, plan: [Rename], didRename: (Rename) async -> Void) async throws -> Int {
        for row in plan {
            let current = try await client.metadata(row.item.id)
            guard current.name == row.item.name, current.eTag == row.item.eTag else { throw RemoteConnection.failure("remote_changed") }
        }
        var count = 0
        for row in plan where row.name != row.item.name {
            try Task.checkCancellation(); try await client.rename(row.item, to: row.name)
            count += 1; await didRename(row)
        }
        return count
    }
}
#endif
