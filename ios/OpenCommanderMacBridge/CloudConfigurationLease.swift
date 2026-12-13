#if os(macOS)
import Foundation
import CryptoKit
import Darwin

/// Credential-free decision and bounded retry only. A fresh token does not
/// need an extra rclone process before the metadata API proves its account.
enum CloudStorageAccessTokenPolicy {
    static let statusKey = "OpenCommanderMetadataHTTPStatus"
    static func needsRefresh(_ data: Data, at now: Date = Date()) -> Bool {
        struct Token: Decodable { let access_token: String; let expiry: String?; let token_type: String? }
        guard data.count <= 64 * 1024, let token = try? JSONDecoder().decode(Token.self, from: data),
              !token.access_token.isEmpty, token.access_token.utf8.count <= 16384,
              token.access_token.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }),
              token.token_type.map({ $0.lowercased() == "bearer" }) != false,
              let text = token.expiry, text.utf8.count <= 128 else { return true }
        let format = ISO8601DateFormatter(); format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var expiry = format.date(from: text)
        if expiry == nil { format.formatOptions = [.withInternetDateTime]; expiry = format.date(from: text) }
        guard let expiry else { return true }
        return expiry.timeIntervalSince(now) <= 60
    }
    static func resolve<T>(refreshInitially: Bool, refresh: () throws -> Void, read: () throws -> T) throws -> T {
        if refreshInitially { try refresh(); return try read() }
        do { return try read() }
        catch {
            guard (error as NSError).userInfo[statusKey] as? Int == 401 else { throw error }
            try refresh()
            return try read() // Never loop on a rejected/refused credential.
        }
    }
}

/// A child uses a private snapshot, not the mutable user config. Only token
/// rotation from that child can advance the persistent account pin. External
/// config changes refuse before a mutation; no bearer/refresh token enters pins.
final class CloudConfigurationLease {
    private struct Pin: Codable {
        var version = 1
        let anchor: String
        var digest: String
        var pending: String?
    }
    private let lock: Int32
    private let original: CloudConnection
    private let source: Data
    private let sourceHash: String
    private let sections: [String: [String: String]]
    private let directory: URL
    private let pinURL: URL
    private var pin: Pin
    let profile: CloudConnection
    var identity: String { pin.anchor + ":" + Self.digest(Data(original.root.utf8)) }

    private static func existingPinData(_ url: URL) throws -> Data? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return try read(url.path, limit: 4096) }
        guard errno == ENOENT else { throw CloudConnection.failure("cloud_config_private") }
        return nil
    }

    static func permitsNewDownloadDestination(_ url: URL) -> Bool {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.contains("\0") else { return false }
        var info = stat()
        return lstat(url.path, &info) != 0 && errno == ENOENT &&
            CloudConfigurationValidator.hasPhysicalSpelling(url.deletingLastPathComponent())
    }

    private static var defaultPinDirectory: URL {
        let base = CommanderProfile.alternate?.directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/OpenCommander")
        return base.appendingPathComponent("CloudPins", isDirectory: true)
    }

    private static func acquireLock(_ profile: CloudConnection, in root: URL, check: () throws -> Void) throws -> Int32 {
        try check()
        try privateDirectory(root)
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw CloudConnection.failure("cloud_config_private") }
        defer { close(directory) }
        // Each remote has its own pin, but rclone publishes the entire config.
        let name = "config-" + digest(Data(profile.configPath.utf8)) + ".lock"
        let flags = O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        var lock: Int32 = -1
        for _ in 0..<8 {
            try check()
            lock = openat(directory, name, flags)
            if lock >= 0 { break }
            let lookupError = errno
            if lookupError == EINTR { continue }
            guard lookupError == ENOENT else { break }
            // On concurrent first use a peer may win creation, or Darwin
            // may return ENOENT during the creation race. Reopen the winner.
            lock = openat(directory, name, flags | O_CREAT | O_EXCL, 0o600)
            let creationError = errno
            if lock >= 0 || ![EEXIST, ENOENT, EINTR].contains(creationError) { break }
        }
        guard lock >= 0 else { throw CloudConnection.failure("cloud_config_private") }
        do {
            var original = stat(), named = stat(), openedRoot = stat(), namedRoot = stat()
            guard fstat(lock, &original) == 0, original.st_mode & S_IFMT == S_IFREG,
                  original.st_uid == geteuid(), original.st_mode & 0o077 == 0, original.st_nlink == 1 else {
                throw CloudConnection.failure("cloud_config_private")
            }
            while flock(lock, LOCK_EX | LOCK_NB) != 0 {
                let code = errno
                try check()
                if code == EINTR { continue }
                guard code == EWOULDBLOCK || code == EAGAIN else { throw CloudConnection.failure("cloud_config_private") }
                Thread.sleep(forTimeInterval: 0.05)
            }
            try check()
            guard fstat(directory, &openedRoot) == 0, lstat(root.path, &namedRoot) == 0,
                  openedRoot.st_dev == namedRoot.st_dev, openedRoot.st_ino == namedRoot.st_ino,
                  namedRoot.st_uid == geteuid(), namedRoot.st_mode & 0o077 == 0,
                  fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                  original.st_dev == named.st_dev, original.st_ino == named.st_ino,
                  named.st_uid == geteuid(), named.st_mode & 0o077 == 0, named.st_nlink == 1 else {
                throw CloudConnection.failure("cloud_config_private")
            }
            return lock
        } catch {
            close(lock)
            throw error
        }
    }

    private static func withBindingState<T>(_ profile: CloudConnection, root directory: URL,
        _ body: (URL, String, Data, [String: [String: String]], Data?, Pin?) throws -> T) throws -> T {
        try profile.validate()
        let data = try read(profile.configPath, limit: 1024 * 1024)
        try CloudConfigurationValidator.validate(data, profile: profile)
        let key = digest(Data((profile.configPath + "\0" + profile.remote + "\0" + profile.kind).utf8))
        guard CloudConfigurationValidator.hasPhysicalSpelling(directory) else { throw CloudConnection.failure("cloud_config_private") }
        var directoryInfo = stat()
        if lstat(directory.path, &directoryInfo) == 0 {
            guard directoryInfo.st_mode & S_IFMT == S_IFDIR, directoryInfo.st_uid == geteuid(),
                  directoryInfo.st_mode & 0o077 == 0 else { throw CloudConnection.failure("cloud_config_private") }
        } else if errno != ENOENT { throw CloudConnection.failure("cloud_config_private") }
        let pinURL = directory.appendingPathComponent(key + ".json")
        let oldData = try existingPinData(pinURL)
        var oldPin: Pin?
        if let stored = oldData {
            oldPin = try JSONDecoder().decode(Pin.self, from: stored)
            guard let oldPin, oldPin.version == 1, UUID(uuidString: oldPin.anchor) != nil,
                  oldPin.digest.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil,
                  oldPin.pending.map({ $0.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil }) != false
            else { throw CloudConnection.failure("cloud_config_changed") }
        }
        return try body(pinURL, key, data, parse(data), oldData, oldPin)
    }

    /// No source/configuration/pin writes. A subsequent confirmation may use
    /// this snapshot only if neither config nor previous binding has changed.
    static func previewRebind(_ profile: CloudConnection, root: URL? = nil) throws -> Data {
        // Confirmation revalidates both snapshots under the writer's lock.
        try withBindingState(profile, root: root ?? defaultPinDirectory) { _, key, data, _, previous, _ in
            try JSONEncoder().encode(CloudBindingPreview(binding: key, configuration: digest(data), previousPin: previous.map(digest)))
        }
    }

    /// Call only after an explicit user confirmation. A changed config starts
    /// a NEW account anchor; old jobs/Undo must never silently adopt this user.
    /// The prior credential-free pin is retained; credentials are not replaced.
    @discardableResult static func confirmRebind(_ profile: CloudConnection, preview: Data, root: URL? = nil) throws -> String {
        guard preview.count <= 4096 else { throw CloudConnection.failure("cloud_invalid") }
        let expected = try JSONDecoder().decode(CloudBindingPreview.self, from: preview)
        try profile.validate()
        let root = root ?? defaultPinDirectory
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        let lock = try acquireLock(profile, in: root) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CloudConnection.failure("cloud_config_changed") }
        }
        defer { close(lock) }
        return try withBindingState(profile, root: root) { url, key, data, sections, previous, old in
            guard expected.version == 1, expected.binding == key,
                  expected.configuration == digest(data), expected.previousPin == previous.map(digest) else {
                throw CloudConnection.failure("cloud_config_changed")
            }
            let accountHash = try selectedDigest(sections[profile.remote] ?? [:])
            guard try read(profile.configPath, limit: 1024 * 1024) == data,
                  try existingPinData(url) == previous else { throw CloudConnection.failure("cloud_config_changed") }
            if var old, old.digest == accountHash || old.pending == accountHash {
                // Explicit confirmation can close either verified side of an
                // interrupted rotation without changing its account anchor.
                if old.pending != nil {
                    old.digest = accountHash; old.pending = nil
                    try atomic(try JSONEncoder().encode(old), at: url)
                }
                return old.anchor + ":" + digest(Data(profile.root.utf8))
            }
            if let previous {
                try atomic(previous, at: url.deletingLastPathComponent().appendingPathComponent(key + "-retired-" + UUID().uuidString + ".json"))
            }
            let replacement = Pin(anchor: UUID().uuidString, digest: accountHash)
            try atomic(try JSONEncoder().encode(replacement), at: url)
            return replacement.anchor + ":" + digest(Data(profile.root.utf8))
        }
    }

    static func readIdentity(_ profile: CloudConnection, root: URL? = nil, timeout: TimeInterval = 30,
                             check: () throws -> Void = {}) throws -> String {
        guard timeout.isFinite, timeout > 0 else { throw CloudConnection.failure("cloud_invalid") }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        func checkRead() throws {
            try check()
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                throw CloudProviderErrors.temporary("cloud_timeout")
            }
        }
        let lease = try CloudConfigurationLease(profile, root: root, check: checkRead)
        try checkRead()
        return lease.identity
    }

    init(_ original: CloudConnection, root: URL? = nil, check: () throws -> Void = {}) throws {
        try original.validate()
        let key = Self.digest(Data((original.configPath + "\0" + original.remote + "\0" + original.kind).utf8))
        let root = root ?? Self.defaultPinDirectory
        let lock = try Self.acquireLock(original, in: root, check: check)
        var initialized = false
        defer { if !initialized { close(lock) } }
        let source = try Self.read(original.configPath, limit: 1024 * 1024)
        try CloudConfigurationValidator.validate(source, profile: original)
        let sections = try Self.parse(source), selected = sections[original.remote] ?? [:]
        let accountHash = try Self.selectedDigest(selected)
        let pinURL = root.appendingPathComponent(key + ".json")
        var pin: Pin
        if let stored = try Self.existingPinData(pinURL) {
            pin = try JSONDecoder().decode(Pin.self, from: stored)
            guard pin.version == 1, UUID(uuidString: pin.anchor) != nil, pin.digest.count == 64,
                pin.pending.map({ $0.count == 64 }) != false else { throw CloudConnection.failure("cloud_config_changed") }
            if let pending = pin.pending {
                // Interrupted own rotation: both proven generations retain the
                // same account anchor. Any third generation is refused.
                guard accountHash == pending || accountHash == pin.digest else { throw CloudConnection.failure("cloud_config_changed") }
                pin.digest = accountHash; pin.pending = nil
                try Self.atomic(try JSONEncoder().encode(pin), at: pinURL)
            }
            guard pin.digest == accountHash else { throw CloudConnection.failure("cloud_config_changed") }
        } else {
            pin = Pin(anchor: UUID().uuidString, digest: accountHash)
            try Self.atomic(try JSONEncoder().encode(pin), at: pinURL)
        }
        let directory = root.appendingPathComponent("lease-" + UUID().uuidString, isDirectory: true)
        try Self.privateDirectory(directory)
        var profile = original; profile.configPath = directory.appendingPathComponent("rclone.conf").path
        do { try Self.atomic(source, at: URL(fileURLWithPath: profile.configPath)) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
        self.lock = lock; self.original = original; self.source = source; self.sourceHash = Self.digest(source)
        self.sections = sections; self.pinURL = pinURL; self.pin = pin; self.directory = directory; self.profile = profile
        initialized = true
    }
    deinit { try? FileManager.default.removeItem(at: directory); close(lock) }
    /// Run before any backend probe. In particular Dropbox shared_folders can
    /// mount a share while constructing a backend; this resolver must not do so.
    func validateStorageConfiguration() throws {
        try checkSource()
        guard let section = sections[original.remote] else { throw CloudConnection.failure("cloud_invalid") }
        switch original.kind {
        case "drive": try GoogleDriveStorageResolver.validateConfiguration(section, root: original.root)
        case "onedrive": try OneDriveStorageResolver.validateConfiguration(section, root: original.root)
        case "dropbox": try DropboxStorageResolver.validateConfiguration(section, root: original.root)
        default: throw CloudConnection.failure("cloud_invalid")
        }
    }
    func storageTokenNeedsRefresh(at now: Date = Date()) throws -> Bool {
        try checkSource()
        let snapshot = try Self.read(profile.configPath, limit: 1024 * 1024)
        try CloudConfigurationValidator.validate(snapshot, profile: original)
        let current = try Self.parse(snapshot)
        var before = sections, after = current
        before[original.remote]?.removeValue(forKey: "token"); after[original.remote]?.removeValue(forKey: "token")
        guard before == after, let text = current[original.remote]?["token"], let data = text.data(using: .utf8) else { throw CloudConnection.failure("cloud_invalid") }
        return CloudStorageAccessTokenPolicy.needsRefresh(data, at: now)
    }
    var hasRenewableOAuthCredential: Bool {
        guard ["drive", "dropbox", "onedrive"].contains(original.kind) else { return false }
        return Self.hasRefreshToken(sections[original.remote]?["token"])
    }

    private static func hasRefreshToken(_ value: String?) -> Bool {
        guard let value, let token = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
              let refresh = token["refresh_token"] as? String else { return false }
        return !refresh.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Retry a read once with an expired access token in the private snapshot.
    /// rclone refreshes it using the saved grant before contacting the file API.
    func retryRejectedRead<T>(check: () throws -> Void, read: () throws -> T) throws -> T {
        do { return try read() }
        catch {
            guard hasRenewableOAuthCredential, CloudProviderErrors.rejectedAccessToken(error) else { throw error }
            try check()
            try checkSource()
            let snapshot = URL(fileURLWithPath: profile.configPath)
            let before = try Self.read(snapshot.path, limit: 1024 * 1024)
            let section = try CloudConfigurationValidator.selectedSection(before, profile: original)
            // If rclone already changed the token in this request, keep that
            // result and let the next request start with the new credential.
            guard let token = section["token"], token == sections[original.remote]?["token"],
                  let text = String(data: before, encoding: .utf8),
                  var fields = try JSONSerialization.jsonObject(with: Data(token.utf8)) as? [String: Any] else { throw error }
            fields["expiry"] = "1970-01-02T00:00:00Z"
            let expired = String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
            var inRemote = false
            var tokenLine: Range<String.Index>?
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byLines) { line, range, _, stop in
                let line = line?.trimmingCharacters(in: .whitespaces) ?? ""
                if line.hasPrefix("["), line.hasSuffix("]") {
                    inRemote = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces) == self.original.remote
                } else if inRemote, let separator = line.firstIndex(of: "="),
                          line[..<separator].trimmingCharacters(in: .whitespaces) == "token" {
                    tokenLine = range
                    stop = true
                }
            }
            guard let tokenLine else { throw error }
            var forced = text
            forced.replaceSubrange(tokenLine, with: "token = " + expired)
            let forcedBytes = Data(forced.utf8)
            try Self.atomic(forcedBytes, at: snapshot)
            let result = Result { try read() }
            // The artificial expiry must never be published as a real rotation.
            if try Self.read(snapshot.path, limit: 1024 * 1024) == forcedBytes {
                try Self.atomic(before, at: snapshot)
            }
            return try result.get()
        }
    }

    /// Token stays inside the native bridge. Only a credential-free provider
    /// root is returned; this never refreshes or writes an OAuth credential.
    func googleStorageRoot(get: (String, String, [URLQueryItem]) throws -> Data,
                           check: () throws -> Void = {}) throws -> CloudStorageRoot {
        guard original.kind == "drive" else { throw CloudConnection.failure("cloud_invalid") }
        return try storageRoot(get: get, check: check)
    }
    func storageRoot(entryPath: String? = nil, get: (String, String, [URLQueryItem]) throws -> Data,
                     readDropbox: ((String, String, Data, String?) throws -> Data)? = nil,
                     check: () throws -> Void = {}, resolvedDropboxNamespace: (String) -> Void = { _ in }) throws -> CloudStorageRoot {
        try check()
        let (section, token) = try storageCredentials()
        let result: CloudStorageRoot
        if original.kind == "drive" {
            guard entryPath.map({ CloudConnection.validRelative($0) && $0.utf8.count <= 4096 }) != false else { throw CloudConnection.failure("cloud_invalid") }
            let root = [original.root, entryPath ?? ""].filter { !$0.isEmpty }.joined(separator: "/")
            result = try GoogleDriveStorageResolver.resolve(configurationIdentity: identity, section: section, root: root, terminalEntry: entryPath?.isEmpty == false,
                get: { resource, query in try get(token, resource, query) }, check: { try check(); try self.checkSource() })
        } else if original.kind == "onedrive" {
            guard entryPath.map({ CloudConnection.validRelative($0) && $0.utf8.count <= 4096 }) != false else { throw CloudConnection.failure("cloud_invalid") }
            let root = [original.root, entryPath ?? ""].filter { !$0.isEmpty }.joined(separator: "/")
            result = try OneDriveStorageResolver.resolve(configurationIdentity: identity, section: section, root: root, terminalEntry: entryPath?.isEmpty == false,
                get: { resource, query in try get(token, resource, query) }, check: { try check(); try self.checkSource() })
        } else {
            guard entryPath.map({ CloudConnection.validRelative($0) && $0.utf8.count <= 4096 }) != false,
                  let readDropbox else { throw CloudConnection.failure("cloud_invalid") }
            let root = [original.root, entryPath ?? ""].filter { !$0.isEmpty }.joined(separator: "/")
            if entryPath?.isEmpty == false {
                result = try DropboxStorageResolver.resolveEntry(configurationIdentity: identity, section: section, root: root,
                    read: { resource, body, namespace in try readDropbox(token, resource, body, namespace) },
                    check: { try check(); try self.checkSource() }, resolvedNamespace: resolvedDropboxNamespace)
            } else {
                result = try DropboxStorageResolver.resolve(configurationIdentity: identity, section: section, root: root,
                    read: { resource, body, namespace in try readDropbox(token, resource, body, namespace) }, check: { try check(); try self.checkSource() })
            }
        }
        try check(); try checkSource(); return result
    }

    private func storageCredentials() throws -> ([String: String], String) {
        try checkSource()
        let snapshot = try Self.read(profile.configPath, limit: 1024 * 1024)
        try CloudConfigurationValidator.validate(snapshot, profile: original)
        let current = try Self.parse(snapshot)
        var before = sections, after = current
        before[original.remote]?.removeValue(forKey: "token"); after[original.remote]?.removeValue(forKey: "token")
        guard before == after, ["drive", "onedrive", "dropbox"].contains(original.kind), let section = current[original.remote],
              let text = section["token"], text.utf8.count <= 64 * 1024,
              let bytes = text.data(using: .utf8) else { throw CloudConnection.failure("cloud_invalid") }
        struct Token: Decodable { let access_token: String; var token_type: String? = nil }
        guard let token = try? JSONDecoder().decode(Token.self, from: bytes),
              !token.access_token.isEmpty, token.access_token.utf8.count <= 16384,
              token.access_token.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }),
              token.token_type.map({ $0.lowercased() == "bearer" }) != false else {
            throw CloudConnection.failure("cloud_invalid")
        }
        return (section, token.access_token)
    }

    func renameGoogleNativeDocument(path: String, request: GoogleNativeDocumentRename,
                                    http: GoogleDriveMetadataHTTP, listing: (String) throws -> Data,
                                    check: () throws -> Void) throws -> GoogleNativeDocumentRevision {
        try request.validate()
        guard original.kind == "drive", request.configurationIdentity == identity,
              !path.isEmpty, path.utf8.count <= 4096, CloudConnection.validRelative(path) else {
            throw CloudConnection.failure("cloud_config_changed")
        }
        try validateStorageConfiguration()
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        guard request.observationOnly != true || request.destinationName == name else {
            throw CloudConnection.failure("cloud_invalid")
        }
        let directory = request.directory == true
        if directory, let move = request.folderMove {
            let sourceKey = OneDriveStorageResolver.nameKey(path)
            let destinationKey = OneDriveStorageResolver.nameKey(move.destinationParentPath)
            guard destinationKey != sourceKey, !destinationKey.hasPrefix(sourceKey + "/") else {
                throw CloudConnection.failure("cloud_invalid")
            }
        }
        let (_, token) = try storageCredentials()
        let document = try http.googleNativeDocument(token: token, id: request.objectID, directory: directory, check: check)
        func resolveParent(_ location: String) throws -> CloudStorageRoot {
            try storageRoot(entryPath: location, get: { token, resource, query in
                try http.get(token: token, resource: resource, query: query, check: check)
            }, check: check)
        }
        let parentProof = try resolveParent(parent)
        guard !document.labels.trashed, parentProof.directoryProviderID == document.parents.first?.id,
              request.expectedRevision.map({ $0.matchesServerRevision(document) }) != false,
              directory ? name == document.title : name.hasPrefix(document.title + ".") else {
            throw CloudConnection.failure("cloud_changed")
        }
        if let move = request.folderMove {
            let destinationProof = try resolveParent(move.destinationParentPath)
            guard parentProof.directoryProviderID == move.sourceParentID,
                  destinationProof.directoryProviderID == move.destinationParentID,
                  destinationProof.namespace == parentProof.namespace else { throw CloudConnection.failure("cloud_changed") }
        }
        var title = request.destinationName
        if !directory {
            let extensionName = String(name.dropFirst(document.title.count))
            guard (2...16).contains(extensionName.utf8.count), extensionName.dropFirst().utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
            }), title.hasSuffix(extensionName) else { throw CloudConnection.failure("cloud_invalid") }
            title.removeLast(extensionName.count)
        }
        guard CloudConnection.validName(title) else { throw CloudConnection.failure("cloud_invalid") }
        func checkedListing(_ location: String) throws -> [RcloneListingItem] {
            let data = try listing(location)
            guard data.count <= 32 * 1024 * 1024 else { throw CloudConnection.failure("cloud_limit") }
            let entries = try JSONDecoder().decode([RcloneListingItem].self, from: data)
            guard entries.count <= 100_000 else { throw CloudConnection.failure("cloud_limit") }
            for entry in entries {
                try entry.validate()
                guard entry.Path == entry.Name else { throw CloudConnection.failure("cloud_invalid_listing") }
            }
            return entries
        }
        let entries = try checkedListing(parent)
        let matching = entries.filter { OneDriveStorageResolver.nameKey($0.Name) == OneDriveStorageResolver.nameKey(name) }
        guard matching.count == 1, let source = matching.first, source.Name == name, source.ID == document.id,
              source.IsDir == directory, directory || source.Size == -1,
              try request.listingVersion.map({ $0 == (try source.listingVersion()) }) != false else {
            throw CloudConnection.failure("cloud_changed")
        }
        if request.observationOnly == true {
            // The alias listing and the native revision must describe the
            // same current object, even if the read-only checks took time.
            let confirmedParent = try resolveParent(parent)
            try check(); try checkSource()
            let confirmed = try http.googleNativeDocument(token: token, id: document.id, directory: directory, check: check)
            guard confirmedParent == parentProof,
                  confirmed == document || (!directory && confirmed.sameExportMetadata(as: document)) else {
                throw CloudConnection.failure("cloud_changed")
            }
            return confirmed
        }
        let destination = try request.folderMove.map { try checkedListing($0.destinationParentPath) } ?? entries
        guard !destination.contains(where: { candidate in
            (request.folderMove != nil || candidate.Name != name) &&
                OneDriveStorageResolver.nameKey(candidate.Name) == OneDriveStorageResolver.nameKey(request.destinationName)
        }) else {
            throw CloudConnection.failure("history_error_exists")
        }
        if let move = request.folderMove {
            guard try resolveParent(move.destinationParentPath).directoryProviderID == move.destinationParentID else {
                throw CloudConnection.failure("cloud_changed")
            }
        }
        try check(); try checkSource()
        // A parent-only change can advance Drive's revision without changing the
        // ETag. Recheck the exact revision after resolving both directory paths.
        let confirmed = try http.googleNativeDocument(token: token, id: document.id, directory: directory, check: check)
        guard confirmed == document else { throw CloudConnection.failure("cloud_changed") }
        try check(); try checkSource()
        return try http.renameGoogleNativeDocument(token: token, revision: confirmed, title: title, directory: directory,
            destinationParent: request.folderMove?.destinationParentID, check: check)
    }
    func checkSource() throws {
        guard Self.digest(try Self.read(original.configPath, limit: 1024 * 1024)) == sourceHash else {
            throw CloudConnection.failure("cloud_config_changed")
        }
    }
    func validateShare(path: String, confirmedIdentity: String?) throws {
        guard confirmedIdentity == identity else { throw CloudConnection.failure("cloud_config_changed") }
        try checkSource()
        guard CloudConnection.validRelative(path), !path.isEmpty, path.utf8.count <= 4096,
              !path.lowercased().hasSuffix(".rclonelink") else { throw CloudConnection.failure("cloud_invalid") }
    }
    func createShare(path: String, target: CloudShareTarget, http: CloudStorageMetadataHTTP,
                     check: @escaping () throws -> Void, didLaunch: () -> Void) throws -> URL {
        try validateShare(path: path, confirmedIdentity: target.configurationIdentity)
        var dropboxNamespace: String?
        let proof = try storageRoot(entryPath: path, get: { token, resource, query in
            try http.get(token: token, resource: resource, query: query, check: check)
        }, readDropbox: { token, resource, body, namespace in
            try http.readDropbox(token: token, resource: resource, body: body, namespace: namespace, check: check)
        }, check: check, resolvedDropboxNamespace: { dropboxNamespace = $0 })
        guard proof.entryExists == true, proof.entryProviderID == target.objectID,
              proof.entryIsDirectory == target.isDirectory else {
            throw CloudConnection.failure("cloud_changed")
        }
        let (section, token) = try storageCredentials()
        func checkLease() throws { try check(); try checkSource() }
        switch original.kind {
        case "drive":
            return try http.createGoogleDriveShare(token: token, target: target, check: checkLease, didLaunch: didLaunch)
        case "onedrive":
            guard let drive = section["drive_id"],
                  try OneDriveStorageResolver.makeRoot(configurationIdentity: identity, driveID: drive, components: []).namespace == proof.namespace else {
                throw CloudConnection.failure("cloud_changed")
            }
            return try http.createOneDriveShare(token: token, drive: drive, id: target.objectID, check: checkLease, didLaunch: didLaunch)
        case "dropbox":
            guard let dropboxNamespace else { throw CloudConnection.failure("cloud_changed") }
            return try http.createDropboxShare(token: token, target: target, namespace: dropboxNamespace, check: checkLease, didLaunch: didLaunch)
        default:
            throw CloudConnection.failure("cloud_invalid")
        }
    }
    /// Refresh is never an unconditional replacement of the user's config.
    /// The two-generation pin closes the crash window across its two files.
    func commit(checkpoint: (String) throws -> Void = { _ in }) throws {
        try checkSource()
        let updated = try Self.read(profile.configPath, limit: 1024 * 1024)
        try CloudConfigurationValidator.validate(updated, profile: original)
        let updatedSections = try Self.parse(updated)
        if hasRenewableOAuthCredential, !Self.hasRefreshToken(updatedSections[original.remote]?["token"]) {
            throw CloudProviderErrors.temporary("cloud_temporarily_unavailable")
        }
        var before = sections, after = updatedSections
        let mutable: Set<String> = original.kind == "iclouddrive" ? ["cookies", "trust_token"] : ["token"]
        for key in mutable { before[original.remote]?.removeValue(forKey: key); after[original.remote]?.removeValue(forKey: key) }
        guard before == after else { throw CloudConnection.failure("cloud_config_changed") }
        let digest = try Self.selectedDigest(updatedSections[original.remote] ?? [:])
        if digest == pin.digest { return } // Ignore harmless formatting changes.
        pin.pending = digest
        try Self.atomic(try JSONEncoder().encode(pin), at: pinURL)
        try checkpoint("pending")
        try checkSource()
        try Self.atomic(updated, at: URL(fileURLWithPath: original.configPath))
        try checkpoint("published")
        pin.digest = digest; pin.pending = nil
        try Self.atomic(try JSONEncoder().encode(pin), at: pinURL)
    }
    private static func selectedDigest(_ section: [String: String]) throws -> String {
        digest(try JSONSerialization.data(withJSONObject: section, options: [.sortedKeys]))
    }
    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func privateDirectory(_ url: URL) throws {
        guard CloudConfigurationValidator.hasPhysicalSpelling(url) else { throw CloudConnection.failure("cloud_config_private") }
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        // Separate cloud connections can initialize the shared pin directory at
        // the same time. Set its private mode at creation, before any peer sees it.
        if mkdir(url.path, 0o700) != 0, errno != EEXIST {
            throw CloudConnection.failure("cloud_config_private")
        }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
            CloudConfigurationValidator.hasPhysicalSpelling(url) else { throw CloudConnection.failure("cloud_config_private") }
    }
    private static func read(_ path: String, limit: Int) throws -> Data {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CloudConnection.failure("cloud_config_private") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true); defer { try? handle.close() }
        var initial = stat(), final = stat()
        guard fstat(fd, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG, initial.st_uid == geteuid(),
            initial.st_mode & 0o077 == 0, initial.st_nlink == 1, initial.st_size > 0, initial.st_size <= limit else { throw CloudConnection.failure("cloud_config_private") }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count == initial.st_size, fstat(fd, &final) == 0,
            initial.st_ino == final.st_ino, initial.st_dev == final.st_dev, initial.st_size == final.st_size,
            initial.st_mtimespec.tv_sec == final.st_mtimespec.tv_sec, initial.st_mtimespec.tv_nsec == final.st_mtimespec.tv_nsec,
            initial.st_ctimespec.tv_sec == final.st_ctimespec.tv_sec, initial.st_ctimespec.tv_nsec == final.st_ctimespec.tv_nsec else { throw CloudConnection.failure("cloud_config_changed") }
        return data
    }
    private static func parse(_ data: Data) throws -> [String: [String: String]] {
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else { throw CloudConnection.failure("cloud_config_unreadable") }
        var result: [String: [String: String]] = [:], current: String?
        for raw in text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}")).split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, result[name] == nil, result.count < 1000 else { throw CloudConnection.failure("cloud_config_unreadable") }
                result[name] = [:]; current = name
            } else {
                guard let current, let split = line.firstIndex(of: "=") else { throw CloudConnection.failure("cloud_config_unreadable") }
                let key = String(line[..<split]).trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty, result[current]?[key] == nil else { throw CloudConnection.failure("cloud_config_unreadable") }
                result[current]?[key] = String(line[line.index(after: split)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return result
    }
    private static func atomic(_ data: Data, at target: URL) throws {
        let parent = target.deletingLastPathComponent()
        guard CloudConfigurationValidator.hasPhysicalSpelling(parent) else { throw CloudConnection.failure("cloud_config_private") }
        let temporary = parent.appendingPathComponent(".pin-" + UUID().uuidString)
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CloudConnection.failure("cloud_config_private") }
        defer { close(fd); try? FileManager.default.removeItem(at: temporary) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw CloudConnection.failure("cloud_config_private") }; offset += count
            }
        }
        guard fsync(fd) == 0, rename(temporary.path, target.path) == 0 else { throw CloudConnection.failure("cloud_config_private") }
        let directory = open(parent.path, O_RDONLY | O_NOFOLLOW); guard directory >= 0 else { throw CloudConnection.failure("cloud_config_private") }
        defer { close(directory) }
        guard fsync(directory) == 0 else { throw CloudConnection.failure("cloud_config_private") }
    }
}

/// Synchronous only on the bridge's utility worker, never the UI/main actor.
/// Credentials are sent solely to the selected provider's fixed HTTPS API, with no redirects,
/// cookies, disk cache, automatic mutation retry or provider-response logging.
final class CloudStorageMetadataHTTP: NSObject, URLSessionTaskDelegate {
    enum Provider { case google, oneDrive, dropbox }
    private let provider: Provider
    private enum DropboxShareConflict: Error { case existingLink }
    init(provider: Provider = .google) { self.provider = provider; super.init() }
#if REMOTE_TRANSPORT_TESTS
    var testProtocolClasses: [AnyClass]?
#endif
    static func validGraphResource(_ resource: String) -> Bool { OneDriveStorageResolver.validGraphResource(resource) }
    private final class ResponseBox: @unchecked Sendable {
        private let lock = NSLock()
        private var response: (Data?, URLResponse?, Error?)?
        func set(_ value: (Data?, URLResponse?, Error?)) { lock.lock(); defer { lock.unlock() }; response = value }
        func get() -> (Data?, URLResponse?, Error?)? { lock.lock(); defer { lock.unlock() }; return response }
    }
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCache = nil; config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15; config.timeoutIntervalForResource = 30
#if REMOTE_TRANSPORT_TESTS
        config.protocolClasses = testProtocolClasses
#endif
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()
    func close() { session.invalidateAndCancel() }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    func get(token: String, resource: String, query: [URLQueryItem], check: () throws -> Void) throws -> Data {
        let validResource: Bool, validQuery: Bool, base: String
        switch provider {
        case .google:
            validResource = resource == "files" || resource.range(of: #"^(files|drives)/[A-Za-z0-9_-]{1,256}$"#, options: .regularExpression) != nil
            validQuery = query.count <= 8 && query.allSatisfy({ ["q", "fields", "pageSize", "supportsAllDrives", "includeItemsFromAllDrives", "corpora", "driveId"].contains($0.name) && ($0.value?.utf8.count ?? 0) <= 16384 })
            base = "https://www.googleapis.com/drive/v3/"
        case .oneDrive:
            validResource = Self.validGraphResource(resource)
            validQuery = query.count == 1 && query[0].name == "$select" && (query[0].value?.utf8.count ?? 0) <= 512
            base = "https://graph.microsoft.com/v1.0/"
        case .dropbox:
            throw CloudConnection.failure("cloud_invalid") // Dropbox metadata RPC is POST-only.
        }
        guard validResource, validQuery, !token.isEmpty, token.utf8.count <= 16384,
              token.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else { throw CloudConnection.failure("cloud_invalid") }
        try check()
        var address = URLComponents(string: base + resource)!
        address.queryItems = query
        guard let url = address.url else { throw CloudConnection.failure("cloud_invalid") }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"; request.httpShouldHandleCookies = false
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return try perform(request, check: check)
    }

    func createGoogleDriveShare(token: String, target: CloudShareTarget,
                                check: () throws -> Void, didLaunch: () -> Void) throws -> URL {
        guard provider == .google, GoogleDriveStorageResolver.validID(target.objectID) else {
            throw CloudConnection.failure("cloud_invalid")
        }
        struct File: Decodable {
            let id: String, mimeType: String, trashed: Bool
            let resourceKey: String?
        }
        let metadata = try get(token: token, resource: "files/" + target.objectID,
            query: [.init(name: "supportsAllDrives", value: "true"),
                    .init(name: "fields", value: "id,mimeType,trashed,resourceKey")], check: check)
        let file = try JSONDecoder().decode(File.self, from: metadata)
        guard file.id == target.objectID, !file.trashed, file.mimeType != "application/vnd.google-apps.shortcut",
              (file.mimeType == "application/vnd.google-apps.folder") == target.isDirectory,
              file.resourceKey.map(GoogleDriveStorageResolver.validID) != false else {
            throw CloudConnection.failure("cloud_changed")
        }
        var link = URLComponents(string: "https://drive.google.com/open")!
        link.queryItems = [.init(name: "id", value: file.id)]
        if let key = file.resourceKey { link.queryItems?.append(.init(name: "resourcekey", value: key)) }
        guard let url = link.url else { throw CloudConnection.failure("cloud_invalid") }

        struct Permission: Codable {
            var id: String? = nil
            let type: String, role: String, allowFileDiscovery: Bool
        }
        var address = URLComponents(string: "https://www.googleapis.com/drive/v3/files/" + file.id + "/permissions")!
        address.queryItems = [.init(name: "supportsAllDrives", value: "true"),
                              .init(name: "fields", value: "id,type,role,allowFileDiscovery")]
        guard let endpoint = address.url else { throw CloudConnection.failure("cloud_invalid") }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"; request.httpShouldHandleCookies = false
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key = file.resourceKey {
            request.setValue(file.id + "/" + key, forHTTPHeaderField: "X-Goog-Drive-Resource-Keys")
        }
        request.httpBody = try JSONEncoder().encode(Permission(type: "anyone", role: "reader", allowFileDiscovery: false))
        let receipt = try perform(request, check: check, didLaunch: didLaunch)
        guard let granted = try? JSONDecoder().decode(Permission.self, from: receipt),
              granted.id?.isEmpty == false, granted.type == "anyone", granted.role == "reader",
              !granted.allowFileDiscovery else { throw CloudConnection.failure("cloud_request_failed") }
        return url
    }

    func createOneDriveShare(token: String, drive: String, id: String,
                             check: () throws -> Void, didLaunch: () -> Void) throws -> URL {
        guard provider == .oneDrive, OneDriveStorageResolver.validID(drive), OneDriveStorageResolver.validID(id),
              Self.validToken(token) else { throw CloudConnection.failure("cloud_invalid") }
        let root = "https://graph.microsoft.com/v1.0/drives/" + OneDriveStorageResolver.component(drive)
        let address = root + "/items/" + OneDriveStorageResolver.component(id) + "/createLink"
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = "POST"; request.httpShouldHandleCookies = false
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try OneDrivePublicShare.body()
        let receipt = try perform(request, check: check, didLaunch: didLaunch)
        guard let url = OneDrivePublicShare.url(receipt) else { throw CloudConnection.failure("cloud_request_failed") }
        return url
    }

    func createDropboxShare(token: String, target: CloudShareTarget, namespace: String,
                             check: () throws -> Void, didLaunch: () -> Void) throws -> URL {
        guard provider == .dropbox, target.objectID.hasPrefix("id:"),
              DropboxStorageResolver.validProviderID(target.objectID),
              DropboxStorageResolver.validNamespaceID(namespace), Self.validToken(token) else {
            throw CloudConnection.failure("cloud_invalid")
        }
        struct Tag: Decodable {
            let value: String
            enum CodingKeys: String, CodingKey { case value = ".tag" }
        }
        struct LinkPermissions: Decodable {
            let effective_audience: Tag?, resolved_visibility: Tag?, link_access_level: Tag?
            let require_password: Bool?
        }
        struct Link: Decodable {
            let id: String?, url: String, link_permissions: LinkPermissions
            let tag: String
            enum CodingKeys: String, CodingKey { case id, url, link_permissions, tag = ".tag" }
        }
        func confirmedURL(_ link: Link) -> URL? {
            let rights = link.link_permissions
            let audience = rights.effective_audience?.value ?? rights.resolved_visibility?.value
            guard link.id == target.objectID, link.tag == (target.isDirectory ? "folder" : "file"),
                  audience == "public", rights.link_access_level?.value == "viewer",
                  rights.require_password != true else { return nil }
            return CloudConnection.trustedSharingURL(link.url, kind: "dropbox")
        }
        let receipt: Data
        do {
            let body = try JSONSerialization.data(withJSONObject: [
                "path": target.objectID, "settings": ["audience": "public", "access": "viewer"]
            ])
            let request = try dropboxRequest(token: token, resource: "sharing/create_shared_link_with_settings", body: body, namespace: namespace)
            receipt = try perform(request, check: check, didLaunch: didLaunch)
        } catch DropboxShareConflict.existingLink {
            // Repeating a share can return a conflict without a receipt.
            // Look up directly attached links by the same ID without mutating.
            struct Existing: Decodable { let links: [Link]; let has_more: Bool }
            let body = try JSONSerialization.data(withJSONObject: ["path": target.objectID, "direct_only": true] as [String: Any])
            let request = try dropboxRequest(token: token, resource: "sharing/list_shared_links", body: body, namespace: namespace)
            let existing = try JSONDecoder().decode(Existing.self, from: perform(request, check: check))
            let valid = existing.links.compactMap(confirmedURL)
            guard !existing.has_more, valid.count == 1 else { throw CloudConnection.failure("cloud_request_failed") }
            return valid[0]
        }
        guard let link = try? JSONDecoder().decode(Link.self, from: receipt), let url = confirmedURL(link) else {
            throw CloudConnection.failure("cloud_request_failed")
        }
        return url
    }

    /// The Drive v2 file resource exposes an ETag for native documents and
    /// enforces If-Match on a metadata PATCH. Drive v3 may ignore that header.
    func googleNativeDocument(token: String, id: String, directory: Bool = false,
                              check: () throws -> Void) throws -> GoogleNativeDocumentRevision {
        let request = try googleDocumentRequest(token: token, id: id)
        return try GoogleNativeDocumentRevision.decode(perform(request, check: check), id: id, directory: directory)
    }

    func renameGoogleNativeDocument(token: String, revision: GoogleNativeDocumentRevision, title: String, directory: Bool = false,
                                    destinationParent: String? = nil,
                                    check: () throws -> Void) throws -> GoogleNativeDocumentRevision {
        try revision.validate(id: revision.id, directory: directory)
        guard GoogleNativeDocumentRevision.validTitle(title), !revision.labels.trashed,
              !directory || (revision.modifiedDate != nil &&
                (destinationParent.map { $0 != revision.parents[0].id } ?? (title != revision.title))) else {
            throw CloudConnection.failure("cloud_invalid")
        }
        var request = try googleDocumentRequest(token: token, id: revision.id)
        guard let url = request.url, var address = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw CloudConnection.failure("cloud_invalid")
        }
        var query = address.queryItems ?? []
        if revision.modifiedDate != nil { query.append(URLQueryItem(name: "modifiedDateBehavior", value: "noChange")) }
        let parents: [GoogleNativeDocumentRevision.Parent]
        if let destinationParent, destinationParent != revision.parents[0].id {
            guard GoogleNativeDocumentRevision.validID(destinationParent) else { throw CloudConnection.failure("cloud_invalid") }
            query += [URLQueryItem(name: "addParents", value: destinationParent),
                URLQueryItem(name: "removeParents", value: revision.parents[0].id)]
            parents = [.init(id: destinationParent)]
        } else {
            parents = revision.parents
        }
        address.queryItems = query
        request.url = address.url
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(revision.etag, forHTTPHeaderField: "If-Match")
        request.httpBody = directory && title == revision.title ? Data("{}".utf8) : try JSONEncoder().encode(["title": title])
        let result = try GoogleNativeDocumentRevision.decode(perform(request, check: check), id: revision.id, directory: directory)
        // Drive can keep the strong ETag for a parent-only PATCH when the
        // modification time is preserved. Require the exact next version
        // and both the unchanged content timestamp and requested parent.
        let parentOnly = title == revision.title && parents != revision.parents
        let confirmedParentOnly = parentOnly && revision.modifiedDate != nil && result.isNextVersion(after: revision)
        guard result.title == title, result.mimeType == revision.mimeType, result.parents == parents,
              !result.labels.trashed,
              revision.modifiedDate.map({ result.modifiedDate == $0 }) != false,
              directory ? result.isNextVersion(after: revision) : (title == revision.title && parents == revision.parents) ||
                (result.version != revision.version && (result.etag != revision.etag || confirmedParentOnly)) else {
            throw CloudConnection.failure("cloud_changed")
        }
        return result
    }

    private func googleDocumentRequest(token: String, id: String) throws -> URLRequest {
        guard provider == .google, GoogleNativeDocumentRevision.validID(id), !token.isEmpty,
              token.utf8.count <= 16_384, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw CloudConnection.failure("cloud_invalid")
        }
        var address = URLComponents(string: "https://www.googleapis.com/drive/v2/files/" + id)!
        address.queryItems = [URLQueryItem(name: "fields", value: "id,title,mimeType,etag,version,parents(id),labels(trashed),modifiedDate"),
                              URLQueryItem(name: "supportsAllDrives", value: "true")]
        guard let url = address.url else { throw CloudConnection.failure("cloud_invalid") }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        return request
    }
    static func validDropboxRead(resource: String, body: Data, namespace: String?) -> Bool {
        guard body.count <= 16384 else { return false }
        if resource == "users/get_current_account" { return body == Data("null".utf8) && namespace == nil }
        guard let value = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return false }
        switch resource {
        case "sharing/list_folders":
            return namespace == nil && Set(value.keys) == ["limit"] && (value["limit"] as? Int).map { (1...1000).contains($0) } == true
        case "sharing/list_folders/continue":
            return namespace == nil && Set(value.keys) == ["cursor"] && (value["cursor"] as? String).map { !$0.isEmpty && $0.utf8.count <= 8192 && !$0.contains("\0") } == true
        case "files/get_metadata":
            guard let namespace, DropboxStorageResolver.validNamespaceID(namespace), Set(value.keys) == ["path", "include_deleted"],
                  value["include_deleted"] as? Bool == false, let path = value["path"] as? String, !path.contains("\0") else { return false }
            if path.hasPrefix("id:") { return path.utf8.count > 3 && path.utf8.count <= 512 }
            return path.hasPrefix("/") && path.utf8.count <= 8192 && CloudConnection.validRelative(String(path.dropFirst()))
        case "files/list_folder":
            return namespace.map(DropboxStorageResolver.validNamespaceID) == true &&
                Set(value.keys) == ["path", "recursive", "limit", "include_deleted"] && value["path"] as? String == "" &&
                value["recursive"] as? Bool == false && value["limit"] as? Int == 1 && value["include_deleted"] as? Bool == false
        default: return false
        }
    }
    func readDropbox(token: String, resource: String, body: Data, namespace: String?, check: () throws -> Void) throws -> Data {
        guard provider == .dropbox, Self.validDropboxRead(resource: resource, body: body, namespace: namespace),
              Self.validToken(token) else { throw CloudConnection.failure("cloud_invalid") }
        let request = try dropboxRequest(token: token, resource: resource, body: body, namespace: namespace)
        return try perform(request, check: check)
    }
    private static func validToken(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.count <= 16384 && token.utf8.allSatisfy { (33...126).contains($0) }
    }
    private func dropboxRequest(token: String, resource: String, body: Data, namespace: String?) throws -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.dropboxapi.com/2/" + resource)!)
        request.httpMethod = "POST"; request.httpBody = body; request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let namespace {
            let root = try JSONSerialization.data(withJSONObject: [".tag": "namespace_id", "namespace_id": namespace], options: [.sortedKeys])
            request.setValue(String(decoding: root, as: UTF8.self), forHTTPHeaderField: "Dropbox-API-Path-Root")
        }
        return request
    }
    private func perform(_ request: URLRequest, check: () throws -> Void, didLaunch: () -> Void = {}) throws -> Data {
        guard let url = request.url else { throw CloudConnection.failure("cloud_invalid") }
        try check()
        let result = ResponseBox(), done = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: request) { data, response, error in
            result.set((data, response, error)); done.signal()
        }
        defer { task.cancel() }
        didLaunch()
        task.resume()
        let deadline = ProcessInfo.processInfo.systemUptime + 31
        while done.wait(timeout: .now() + 0.05) == .timedOut {
            try check()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CloudProviderErrors.temporary("cloud_timeout") }
        }
        try check()
        guard let (data, response, error) = result.get() else { throw CloudConnection.failure("cloud_request_failed") }
        if let error {
            throw CloudProviderErrors.temporaryTransportFailure(error) ?? CloudConnection.failure("cloud_request_failed")
        }
        guard let http = response as? HTTPURLResponse, http.url == url else { throw CloudConnection.failure("cloud_request_failed") }
        let graphShare = provider == .oneDrive && request.httpMethod == "POST" && url.path.hasSuffix("/createLink")
        guard http.statusCode == 200 || (graphShare && http.statusCode == 201) else {
            if provider == .oneDrive, http.statusCode == 404,
               url.path.contains("/items/"), url.path.contains(":/"), let data, data.count <= 1024 * 1024,
               let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = body["error"] as? [String: Any], (error["code"] as? String)?.lowercased() == "itemnotfound" {
                throw OneDriveStorageResolver.LookupMissing.notFound
            }
            if provider == .dropbox, http.statusCode == 409,
               url.path == "/2/files/get_metadata", let data, data.count <= 1024 * 1024,
               let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = body["error"] as? [String: Any], error[".tag"] as? String == "path",
               let path = error["path"] as? [String: Any], path[".tag"] as? String == "not_found" {
                throw DropboxStorageResolver.LookupMissing.notFound
            }
            if provider == .dropbox, http.statusCode == 409, url.path == "/2/sharing/create_shared_link_with_settings",
               let data, data.count <= 1024 * 1024,
               let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = body["error"] as? [String: Any], error[".tag"] as? String == "shared_link_already_exists" {
                throw DropboxShareConflict.existingLink
            }
            if graphShare && http.statusCode == 403 { throw CloudConnection.failure("cloud_share_permission_denied") }
            let failure: NSError
            switch http.statusCode {
            case 401:
                failure = CloudConnection.failure(provider == .google ? "cloud_google_login_expired" : "cloud_session_expired")
            case 412 where provider == .google && request.httpMethod == "PATCH":
                failure = CloudConnection.failure("cloud_changed")
            case 429, 408, 500, 502, 503, 504:
                let retry = CloudProviderErrors.retryAfter(http.value(forHTTPHeaderField: "Retry-After"))
                let key = http.statusCode == 429 ? "cloud_rate_limited" : "cloud_temporarily_unavailable"
                failure = CloudProviderErrors.temporary(key, cooldown: retry)
            default:
                failure = CloudConnection.failure("cloud_request_failed")
            }
            var info = failure.userInfo; info[CloudStorageAccessTokenPolicy.statusKey] = http.statusCode
            throw NSError(domain: failure.domain, code: failure.code, userInfo: info)
        }
        guard let data, data.count <= 1024 * 1024 else { throw CloudConnection.failure("cloud_limit") }
        return data
    }
}

typealias GoogleDriveMetadataHTTP = CloudStorageMetadataHTTP
#endif
