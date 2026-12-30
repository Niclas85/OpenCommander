import Foundation
import CryptoKit
import Darwin

/// Navigation only. Credentials and session-local provider IDs never belong here.
struct OnlinePaneSession: Codable, Equatable {
    let location: String
    let components: [String]
    static func key(_ pane: String) -> String { "online_pane_session_v1_" + pane }
    var valid: Bool {
        (location == "onedrive-online" || ["cloud://", "remote://"].contains { prefix in
            location.hasPrefix(prefix) && UUID(uuidString: String(location.dropFirst(prefix.count))) != nil
        }) && components.count <= 100 && components.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 &&
            !$0.contains(where: { $0 == "/" || $0 == "\\" || $0.asciiValue.map { $0 < 32 || $0 == 127 } == true })
        }
    }
    static func load(_ pane: String, defaults: UserDefaults = .commander) -> Self? {
        guard let data = defaults.data(forKey: key(pane)), data.count <= 128 * 1024,
              let value = try? JSONDecoder().decode(Self.self, from: data), value.valid else { return nil }
        return value
    }
    func save(_ pane: String, defaults: UserDefaults = .commander) {
        guard valid, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key(pane))
    }
    static func discard(_ pane: String, forLocation location: String, defaults: UserDefaults = .commander) {
        guard load(pane, defaults: defaults)?.location == location else { return }
        defaults.removeObject(forKey: key(pane))
    }
}

/// Remove only the private config of an attempt the setup wizard just created.
/// The caller waits for the backend to finish before discarding the attempt.
enum CloudSetupConfiguration {
    static func discard(_ profile: CloudConnection, in root: URL) {
        guard let id = UUID(uuidString: profile.id), id.uuidString == profile.id,
              profile.remote == "oc_" + id.uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
              profile.configPath == root.appendingPathComponent(id.uuidString).appendingPathComponent("rclone.conf").path,
              CloudConfigurationValidator.hasPhysicalSpelling(root) else { return }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let rootFD = open(root.path, flags)
        guard rootFD >= 0 else { return }
        defer { close(rootFD) }
        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0, rootInfo.st_uid == geteuid(), rootInfo.st_mode & 0o077 == 0 else { return }
        let directoryFD = openat(rootFD, id.uuidString, flags)
        guard directoryFD >= 0 else { return }
        defer { close(directoryFD) }
        var directory = stat()
        guard fstat(directoryFD, &directory) == 0, directory.st_uid == geteuid(), directory.st_mode & 0o077 == 0 else { return }
        var config = stat()
        if fstatat(directoryFD, "rclone.conf", &config, AT_SYMLINK_NOFOLLOW) == 0 {
            guard config.st_mode & S_IFMT == S_IFREG, config.st_uid == geteuid(),
                  config.st_mode & 0o077 == 0, config.st_nlink == 1,
                  unlinkat(directoryFD, "rclone.conf", 0) == 0 else { return }
        } else if errno != ENOENT {
            return
        }
        var current = stat()
        if fstatat(rootFD, id.uuidString, &current, AT_SYMLINK_NOFOLLOW) == 0,
           current.st_dev == directory.st_dev, current.st_ino == directory.st_ino {
            _ = unlinkat(rootFD, id.uuidString, AT_REMOVEDIR)
        }
    }
}

/// References an explicitly chosen rclone remote; credentials stay in its
/// private config and never enter location preferences or history.
struct CloudConnection: Codable, Equatable {
    var id = UUID().uuidString
    var name: String
    var kind: String
    var remote: String
    var root: String = ""
    var configPath: String
    var locationPath: String { "cloud://" + id }
    var providerDisplayName: String { Self.displayName(for: kind) }
    var providerIconName: String? { Self.iconName(for: kind) }
    var readableSubtitle: String {
        let trimmedRoot = root.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return trimmedRoot.isEmpty ? providerDisplayName : "\(providerDisplayName) · /\(trimmedRoot)"
    }
    static func displayName(for kind: String) -> String {
        switch kind {
        case "drive": return "Google Drive"
        case "onedrive": return "OneDrive"
        case "dropbox": return "Dropbox"
        case "pcloud": return "pCloud"
        case "iclouddrive": return "iCloud Drive"
        default: return kind
        }
    }
    static func iconName(for kind: String) -> String? {
        switch kind {
        case "drive": return "ProviderDrive"
        case "onedrive": return "ProviderOneDrive"
        case "dropbox": return "ProviderDropbox"
        case "iclouddrive": return "ProviderICloud"
        default: return nil
        }
    }
    func isNameOnlyChange(from previous: Self) -> Bool {
        var renamed = previous
        renamed.name = name
        return name != previous.name && self == renamed
    }
    static let defaultsKey = "cloud_connections_v1"
    static let iCloudRuntimeExecutableName = "OpenCommanderICloudRclone"
    static let kinds = ["drive", "onedrive", "dropbox", "iclouddrive", "pcloud"]
    private struct StoredRecord {
        let value: Any
        let id: UUID?
        let profile: CloudConnection?

        init(_ value: Any) {
            self.value = value
            let fields = value as? [String: Any]
            id = (fields?["id"] as? String).flatMap(UUID.init(uuidString:))
            if let fields, let data = try? JSONSerialization.data(withJSONObject: fields),
               let connection = try? JSONDecoder().decode(CloudConnection.self, from: data),
               (try? connection.validate()) != nil {
                profile = connection
            } else {
                profile = nil
            }
        }
    }

    private static func storedRecords(in defaults: UserDefaults) throws -> [StoredRecord] {
        guard let value = defaults.object(forKey: defaultsKey) else { return [] }
        guard let data = value as? Data, data.count <= 1024 * 1024,
              let records = (try? JSONSerialization.jsonObject(with: data)) as? [Any],
              records.count <= 100 else { throw failure("cloud_invalid") }
        let decoded = records.map(StoredRecord.init)
        let ids = decoded.compactMap(\.id)
        guard Set(ids).count == ids.count else { throw failure("cloud_invalid") }
        return decoded
    }

    static func load() -> [CloudConnection] { load(defaults: .commander) }

    static func load(defaults: UserDefaults) -> [CloudConnection] {
        (try? storedRecords(in: defaults).compactMap(\.profile)) ?? []
    }

    static func save(_ values: [CloudConnection], defaults: UserDefaults = .commander) throws {
        // A damaged record must neither erase its neighbors nor silently
        // widen its scope by substituting the drive root.
        let unavailable = try storedRecords(in: defaults).filter { $0.profile == nil }
        let ids = values.compactMap { UUID(uuidString: $0.id) } + unavailable.compactMap(\.id)
        guard values.count + unavailable.count <= 100, Set(ids).count == ids.count else { throw failure("cloud_invalid") }
        for value in values { try value.validate() }
        let encoded = try JSONEncoder().encode(values)
        guard let records = try JSONSerialization.jsonObject(with: encoded) as? [Any] else { throw failure("cloud_invalid") }
        let data = try JSONSerialization.data(withJSONObject: records + unavailable.map(\.value))
        guard data.count <= 1024 * 1024 else { throw failure("cloud_invalid") }
        defaults.set(data, forKey: defaultsKey)
    }
    static func validRelative(_ path: String) -> Bool {
        !path.hasPrefix("/") && !path.contains("\0") &&
        (path.isEmpty || path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." })
    }
    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
    func validate() throws {
        guard UUID(uuidString: id) != nil, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.utf8.count <= 512, Self.kinds.contains(kind), !remote.isEmpty, remote.utf8.count <= 255, !remote.hasPrefix("-"),
              !remote.contains(where: { $0 == ":" || $0 == "/" || $0 == "\\" || $0 == "\0" || $0.isNewline }),
              Self.validRelative(root), root.utf8.count <= 4096, configPath.hasPrefix("/"), configPath.utf8.count <= 4096, !configPath.contains("\0"),
              !configPath.split(separator: "/").contains("..") else { throw Self.failure("cloud_invalid") }
    }
    func address(_ relative: String) throws -> String {
        try validate(); guard Self.validRelative(relative) else { throw Self.failure("cloud_invalid") }
        let path = [root, relative].filter { !$0.isEmpty }.joined(separator: "/")
        // iCloud listings can return decomposed names, while its path lookup
        // accepts the composed spelling. Normalize only this backend's wire
        // path; preserve literal names for providers that distinguish them.
        return remote + ":" + (kind == "iclouddrive" ? path.precomposedStringWithCanonicalMapping : path)
    }
    var website: URL? {
        Self.website(for: kind)
    }
    static func website(for kind: String) -> URL? {
        let sites = ["drive": "https://drive.google.com/drive/my-drive", "onedrive": "https://onedrive.live.com/",
                     "dropbox": "https://www.dropbox.com/home", "pcloud": "https://my.pcloud.com/", "iclouddrive": "https://www.icloud.com/iclouddrive/"]
        return sites[kind].flatMap(URL.init(string:))
    }
    static func trustedSharingURL(_ address: String, kind: String) -> URL? {
        guard address.utf8.count <= 8192,
              !address.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let url = URL(string: address), url.scheme == "https", url.user == nil,
              url.password == nil, url.port == nil, let host = url.host?.lowercased() else { return nil }
        switch kind {
        case "drive": return ["drive.google.com", "docs.google.com"].contains(host) ? url : nil
        case "dropbox": return ["dropbox.com", "www.dropbox.com"].contains(host) ? url : nil
        case "onedrive":
            let allowed = ["1drv.ms", "onedrive.live.com"].contains(host) ||
                (host.hasSuffix(".sharepoint.com") && host.count > ".sharepoint.com".count)
            return allowed ? url : nil
        default: return nil
        }
    }
    static func failure(_ key: String) -> NSError {
        NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: key])
    }
}

/// Opaque, credential-free compare-and-swap proof for an explicitly confirmed
/// configuration rebind. Captures both config and prior binding, not tokens.
struct CloudBindingPreview: Codable {
    var version = 1
    let binding: String
    let configuration: String
    let previousPin: String?
}

/// Identifies the exact cloud object confirmed by the user, independently of
/// the path used to display it in the file browser.
struct CloudShareTarget: Codable {
    let configurationIdentity: String
    let objectID: String
    let isDirectory: Bool
}

enum OneDrivePublicShare {
    static func body() throws -> Data {
        try JSONSerialization.data(withJSONObject: ["type": "view", "scope": "anonymous", "retainInheritedPermissions": true] as [String: Any])
    }
    static func url(_ data: Data) -> URL? {
        guard data.count <= 1024 * 1024,
              let permission = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let link = permission["link"] as? [String: Any], link["type"] as? String == "view",
              link["scope"] as? String == "anonymous", permission["hasPassword"] as? Bool != true,
              let address = link["webUrl"] as? String else { return nil }
        return CloudConnection.trustedSharingURL(address, kind: "onedrive")
    }
}

/// Provider storage identity is separate from a saved-location/account binding.
/// It contains no token, email address, configuration path or display alias.
struct CloudStorageRoot: Codable, Equatable {
    struct Alias: Codable, Equatable {
        let namespace: String
        let components: [String]
        /// Mount path relative to this configured root. An ancestor request
        /// reserves the mounted subtree; a descendant maps inside that scope.
        let relative: [String]
    }
    struct Scope: Equatable { let namespace: String; let components: [String] }
    let configurationIdentity: String
    let namespace: String
    let components: [String]
    var aliases: [Alias]? = nil
    /// Informational metadata for an explicitly resolved terminal entry. It
    /// does not change its physical reservation when an upload creates it.
    var entryExists: Bool? = nil
    var entryProviderID: String? = nil
    var entryParentProviderID: String? = nil
    var entryIsDirectory: Bool? = nil
    /// Actual resolved directory, including a configured root with no terminal
    /// entry. Names alone cannot distinguish a deleted/recreated destination.
    var directoryProviderID: String? = nil
    var entryRevision: String? = nil
    private static func validNamespace(_ value: String) -> Bool {
        value.range(of: #"\A(gdrive|onedrive|dropbox|icloud):[a-f0-9]{64}\z"#, options: .regularExpression) != nil
    }
    private static func validComponents(_ value: [String]) -> Bool {
        value.count <= 100 && value.allSatisfy { CloudConnection.validName($0) && $0.utf8.count <= 4096 }
    }
    private static func keys(_ value: [String]) -> [String] {
        value.map { $0.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")) }
    }
    func validate() throws {
        func validProviderID(_ value: String) -> Bool {
            if namespace.hasPrefix("gdrive:") { return GoogleDriveStorageResolver.validID(value) }
            if namespace.hasPrefix("onedrive:") { return OneDriveStorageResolver.validID(value) }
            if namespace.hasPrefix("dropbox:") { return DropboxStorageResolver.validProviderID(value) }
            if namespace.hasPrefix("icloud:") { return ICloudBackendPathProof.validID(value) }
            return false
        }
        if namespace.hasPrefix("icloud:") {
            guard (aliases ?? []).isEmpty,
                  directoryProviderID.map({ ICloudBackendPathProof.validID($0, directory: true) }) != false,
                  entryParentProviderID.map({ ICloudBackendPathProof.validID($0, directory: true) }) != false else {
                throw CloudConnection.failure("cloud_invalid")
            }
            if let entryExists {
                guard entryExists, let entryProviderID, let entryIsDirectory, let entryRevision,
                      ICloudBackendPathProof.validID(entryProviderID, directory: entryIsDirectory),
                      ICloudBackendPathProof.validRevision(entryRevision) else { throw CloudConnection.failure("cloud_invalid") }
            } else if directoryProviderID == nil || entryRevision != nil {
                throw CloudConnection.failure("cloud_invalid")
            }
        } else if entryRevision != nil {
            throw CloudConnection.failure("cloud_invalid")
        }
        if let directoryProviderID {
            guard validProviderID(directoryProviderID),
                  entryExists == nil || (entryExists == true && entryIsDirectory == true && entryProviderID == directoryProviderID)
            else { throw CloudConnection.failure("cloud_invalid") }
        }
        if let exists = entryExists {
            guard entryParentProviderID.map(validProviderID) == true,
                  exists ? (entryProviderID.map(validProviderID) == true && entryIsDirectory != nil) :
                    (entryProviderID == nil && entryIsDirectory == nil) else { throw CloudConnection.failure("cloud_invalid") }
        } else {
            guard entryProviderID == nil, entryParentProviderID == nil, entryIsDirectory == nil else { throw CloudConnection.failure("cloud_invalid") }
        }
        guard !configurationIdentity.isEmpty, configurationIdentity.utf8.count <= 8192,
              !configurationIdentity.contains("\0"),
              Self.validNamespace(namespace), Self.validComponents(components), (aliases?.count ?? 0) <= 4096,
              (aliases ?? []).allSatisfy({ alias in
                  Self.validNamespace(alias.namespace) && alias.namespace.split(separator: ":").first == namespace.split(separator: ":").first &&
                  Self.validComponents(alias.components) && Self.validComponents(alias.relative)
              }) else { throw CloudConnection.failure("cloud_invalid") }
    }
    func scopes(relative: String?) throws -> [Scope] {
        try validate()
        var result: [Scope] = []
        func append(_ scope: Scope) throws {
            guard Self.validComponents(scope.components) else { throw CloudConnection.failure("cloud_limit") }
            let path = Self.keys(scope.components)
            if result.contains(where: { $0.namespace == scope.namespace && path.starts(with: Self.keys($0.components)) }) { return }
            result.removeAll { $0.namespace == scope.namespace && Self.keys($0.components).starts(with: path) }
            result.append(scope)
            guard result.count <= 1024 else { throw CloudConnection.failure("cloud_limit") }
        }
        if let relative {
            guard CloudConnection.validRelative(relative), relative.utf8.count <= 8192 else { throw CloudConnection.failure("cloud_invalid") }
            let parts = relative.split(separator: "/").map(String.init), path = Self.keys(parts)
            try append(.init(namespace: namespace, components: components + parts))
            for alias in aliases ?? [] {
                let mount = Self.keys(alias.relative)
                if path.starts(with: mount) {
                    try append(.init(namespace: alias.namespace, components: alias.components + Array(parts.dropFirst(mount.count))))
                } else if mount.starts(with: path) {
                    try append(.init(namespace: alias.namespace, components: alias.components))
                }
            }
        } else {
            // An old/opaque checkpoint cannot prove a narrower path. Retain all
            // affected storage namespaces, including mounted shared subtrees.
            try append(.init(namespace: namespace, components: []))
            for alias in aliases ?? [] { try append(.init(namespace: alias.namespace, components: [])) }
        }
        return result.sorted {
            if $0.namespace != $1.namespace { return $0.namespace < $1.namespace }
            return Self.keys($0.components).lexicographicallyPrecedes(Self.keys($1.components))
        }
    }
}

/// Dropbox can expose a mounted shared folder through several account roots.
/// Its read-only metadata catalog supplies all corresponding storage scopes.
enum DropboxStorageResolver {
    typealias Read = (String, Data, String?) throws -> Data
    enum LookupMissing: Error { case notFound }
    private struct RootInfo: Decodable, Equatable {
        let tag: String, root_namespace_id: String, home_namespace_id: String
        var home_path: String? = nil
        enum CodingKeys: String, CodingKey { case tag = ".tag", root_namespace_id, home_namespace_id, home_path }
    }
    private struct Account: Decodable, Equatable { let account_id: String; let root_info: RootInfo }
    private struct SharedFolder: Decodable, Equatable {
        let shared_folder_id: String
        var folder_id: String? = nil
        var path_lower: String? = nil
    }
    private struct SharedPage: Decodable { let entries: [SharedFolder]; var cursor: String? = nil }
    private struct Sharing: Decodable, Equatable { var shared_folder_id: String? = nil; var parent_shared_folder_id: String? = nil }
    private struct Folder: Decodable, Equatable {
        let tag: String, id: String, name: String
        var path_lower: String? = nil
        var sharing_info: Sharing? = nil
        enum CodingKeys: String, CodingKey { case tag = ".tag", id, name, path_lower, sharing_info }
    }
    private struct Probe: Decodable {
        struct Entry: Decodable { let tag: String; enum CodingKeys: String, CodingKey { case tag = ".tag" } }
        let entries: [Entry]; let cursor: String; let has_more: Bool
    }
    static func validProviderID(_ value: String) -> Bool {
        if value.hasPrefix("ns:") { return validNamespaceID(String(value.dropFirst(3))) }
        return value.hasPrefix("id:") && value.utf8.count > 3 && value.utf8.count <= 512 &&
            !value.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "/" || $0 == "\0" })
    }
    /// Retain the complete shared-namespace proof of the actual parent. Resolve
    /// the terminal object separately so a missing upload name is not confused
    /// with a missing parent, permission failure, export or shared mount.
    static func resolveEntry(configurationIdentity: String, section: [String: String], root: String,
                             read: Read, check: () throws -> Void = {}, resolvedNamespace: (String) -> Void = { _ in }) throws -> CloudStorageRoot {
        try validateConfiguration(section, root: root)
        if root.isEmpty { return try resolve(configurationIdentity: configurationIdentity, section: section, root: root, read: read, check: check) }
        let names = root.split(separator: "/").map(String.init)
        let parentPath = names.dropLast().joined(separator: "/"), name = names.last!
        struct Entry: Decodable, Equatable {
            let tag: String, id: String, name: String, path_lower: String
            var symlink_info: [String: String]? = nil
            var is_downloadable: Bool? = nil
            enum CodingKeys: String, CodingKey { case tag = ".tag", id, name, path_lower, symlink_info, is_downloadable }
        }
        func entry(_ lookup: String, namespace selected: String) throws -> Entry? {
            try check()
            let payload = try JSONSerialization.data(withJSONObject: ["path": lookup, "include_deleted": false])
            let data: Data
            do { data = try read("files/get_metadata", payload, selected) }
            catch is LookupMissing { try check(); return nil }
            try check(); guard data.count <= 1024 * 1024 else { throw CloudConnection.failure("cloud_limit") }
            let value = try JSONDecoder().decode(Entry.self, from: data)
            guard ["file", "folder"].contains(value.tag), value.id.hasPrefix("id:"), validProviderID(value.id),
                  CloudConnection.validName(value.name), value.symlink_info == nil, value.is_downloadable != false,
                  try path(value.path_lower) == path("/" + root),
                  OneDriveStorageResolver.nameKey(value.name) == OneDriveStorageResolver.nameKey(name),
                  !lookup.hasPrefix("id:") || lookup == value.id else { throw CloudConnection.failure("cloud_invalid_listing") }
            return value
        }
        var terminal: Entry?
        var entryNamespace: String?
        let base = try resolve(configurationIdentity: configurationIdentity, section: section, root: parentPath,
            read: read, check: check, observeTerminal: { selected in
                let first = try entry("/" + root, namespace: selected)
                if let first, try entry(first.id, namespace: selected) != first {
                    throw CloudConnection.failure("cloud_changed")
                }
                guard try entry("/" + root, namespace: selected) == first else { throw CloudConnection.failure("cloud_changed") }
                terminal = first
                entryNamespace = selected
                return true
            })
        guard let parentID = base.directoryProviderID else { throw CloudConnection.failure("cloud_changed") }
        let scopes = try base.scopes(relative: name)
        let canonical = terminal?.name ?? name
        let components = base.components + [canonical]
        let aliases = scopes.filter { $0.namespace != base.namespace || $0.components != components }.map {
            CloudStorageRoot.Alias(namespace: $0.namespace, components: $0.components, relative: [])
        }
        var result = CloudStorageRoot(configurationIdentity: configurationIdentity, namespace: base.namespace,
            components: components, aliases: aliases.isEmpty ? nil : aliases)
        result.entryExists = terminal != nil; result.entryProviderID = terminal?.id
        result.entryParentProviderID = parentID; result.entryIsDirectory = terminal.map { $0.tag == "folder" }
        if terminal?.tag == "folder" { result.directoryProviderID = terminal?.id }
        try result.validate()
        if let entryNamespace { resolvedNamespace(entryNamespace) }
        return result
    }
    static func validNamespaceID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 64 && value.utf8.allSatisfy { (48...57).contains($0) }
    }
    static func validateConfiguration(_ section: [String: String], root: String) throws {
        guard section["type"] == "dropbox", CloudConnection.validRelative(root), root.utf8.count <= 4096,
              ["impersonate", "impersonate_admin", "encoding"].allSatisfy({ section[$0]?.isEmpty != false }),
              ["shared_files", "shared_folders"].allSatisfy({ [nil, "", "false", "0"].contains(section[$0]?.lowercased()) }),
              section["root_namespace"].map({ $0.isEmpty || validNamespaceID($0) }) != false else { throw CloudConnection.failure("cloud_invalid") }
    }
    private static func path(_ value: String) throws -> [String] {
        guard value.hasPrefix("/"), value.utf8.count <= 8192 else { throw CloudConnection.failure("cloud_invalid_listing") }
        if value == "/" { return [] }
        let relative = String(value.dropFirst())
        guard CloudConnection.validRelative(relative) else { throw CloudConnection.failure("cloud_invalid_listing") }
        let components = relative.split(separator: "/").map(String.init)
        guard components.count <= 100, components.allSatisfy({ $0.utf8.count <= 4096 }) else { throw CloudConnection.failure("cloud_limit") }
        return components.map { $0.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")) }
    }
    static func namespace(_ id: String) -> String {
        "dropbox:" + SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func resolve(configurationIdentity: String, section: [String: String], root: String,
                        read: Read, check: () throws -> Void = {}) throws -> CloudStorageRoot {
        try resolve(configurationIdentity: configurationIdentity, section: section, root: root,
                    read: read, check: check, observeTerminal: { _ in false })
    }
    private static func resolve(configurationIdentity: String, section: [String: String], root: String,
                                read: Read, check: () throws -> Void,
                                observeTerminal: (String) throws -> Bool) throws -> CloudStorageRoot {
        try validateConfiguration(section, root: root)
        func decode<T: Decodable>(_ type: T.Type, _ resource: String, _ body: [String: Any]?, namespace: String? = nil) throws -> T {
            try check()
            let payload = try body.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) } ?? Data("null".utf8)
            let data = try read(resource, payload, namespace); try check()
            guard data.count <= 1024 * 1024 else { throw CloudConnection.failure("cloud_limit") }
            do { return try JSONDecoder().decode(type, from: data) }
            catch { throw CloudConnection.failure("cloud_invalid_listing") }
        }
        func account() throws -> Account {
            let value = try decode(Account.self, "users/get_current_account", nil)
            guard value.account_id.hasPrefix("dbid:"), value.account_id.utf8.count <= 256, !value.account_id.contains("\0"),
                  ["user", "team"].contains(value.root_info.tag), validNamespaceID(value.root_info.root_namespace_id),
                  validNamespaceID(value.root_info.home_namespace_id) else { throw CloudConnection.failure("cloud_invalid_listing") }
            return value
        }
        let owner = try account(), rootID = owner.root_info.root_namespace_id, homeID = owner.root_info.home_namespace_id
        let home: [String]
        if rootID == homeID {
            guard owner.root_info.home_path == nil || owner.root_info.home_path == "" || owner.root_info.home_path == "/" else { throw CloudConnection.failure("cloud_invalid_listing") }
            home = []
        } else {
            guard owner.root_info.tag == "team", let value = owner.root_info.home_path else { throw CloudConnection.failure("cloud_invalid_listing") }
            home = try path(value); guard !home.isEmpty else { throw CloudConnection.failure("cloud_invalid_listing") }
        }
        func catalog() throws -> [String: SharedFolder] {
            var entries: [String: SharedFolder] = [:], seen = Set<String>(), cursor: String?
            repeat {
                let page = try decode(SharedPage.self, cursor == nil ? "sharing/list_folders" : "sharing/list_folders/continue",
                    cursor.map { ["cursor": $0] } ?? ["limit": 100])
                guard page.entries.count <= 1000 else { throw CloudConnection.failure("cloud_limit") }
                for entry in page.entries {
                    guard validNamespaceID(entry.shared_folder_id), entries[entry.shared_folder_id] == nil,
                          entry.folder_id.map({ $0.hasPrefix("id:") && $0.utf8.count > 3 && $0.utf8.count <= 512 && !$0.contains("\0") }) != false else { throw CloudConnection.failure("cloud_invalid_listing") }
                    if let value = entry.path_lower { _ = try path(value) }
                    entries[entry.shared_folder_id] = entry
                }
                guard entries.count <= 1000 else { throw CloudConnection.failure("cloud_limit") }
                cursor = page.cursor
                if let cursor {
                    guard !cursor.isEmpty, cursor.utf8.count <= 8192, !cursor.contains("\0"), seen.insert(cursor).inserted, seen.count <= 100 else { throw CloudConnection.failure("cloud_invalid_listing") }
                }
            } while cursor != nil
            return entries
        }
        // This endpoint also establishes full-Dropbox capability: Dropbox does
        // not offer sharing/list_folders to App Folder permission tokens.
        let folders = try catalog()
        let selected = section["root_namespace"].flatMap { $0.isEmpty ? nil : $0 } ?? homeID
        guard selected == rootID || selected == homeID || folders[selected] != nil else { throw CloudConnection.failure("cloud_invalid_listing") }
        var observations: [String: (ns: String, lookup: String, value: Folder?)] = [:]
        func fetch(_ lookup: String, namespace: String) throws -> Folder? {
            let value: Folder
            do { value = try decode(Folder.self, "files/get_metadata", ["path": lookup, "include_deleted": false], namespace: namespace) }
            catch is LookupMissing { return nil }
            guard value.tag == "folder", value.id.hasPrefix("id:"), value.id.utf8.count > 3, value.id.utf8.count <= 512, !value.id.contains("\0"),
                  CloudConnection.validName(value.name), value.name.utf8.count <= 4096,
                  !lookup.hasPrefix("id:") || lookup == value.id,
                  value.sharing_info?.shared_folder_id.map(validNamespaceID) != false,
                  value.sharing_info?.parent_shared_folder_id.map(validNamespaceID) != false else { throw CloudConnection.failure("cloud_invalid_listing") }
            if let location = value.path_lower {
                guard let last = try path(location).last, OneDriveStorageResolver.nameKey(last) == OneDriveStorageResolver.nameKey(value.name) else { throw CloudConnection.failure("cloud_invalid_listing") }
            }
            return value
        }
        func folder(_ lookup: String, namespace: String) throws -> Folder? {
            let key = namespace + "\0" + lookup
            if let old = observations[key] { return old.value }
            let value = try fetch(lookup, namespace: namespace)
            observations[key] = (namespace, lookup, value)
            guard observations.count <= 4096 else { throw CloudConnection.failure("cloud_limit") }
            return value
        }
        func provenPaths(_ entry: SharedFolder, context: String, homeAnchors: [[String]]) throws -> [[String]] {
            var candidates: [[String]] = [], verified: [[String]] = []
            func candidate(_ value: [String]) {
                if !value.isEmpty && !candidates.contains(value) { candidates.append(value) }
            }
            if let id = entry.folder_id, let value = try folder(id, namespace: context) {
                guard value.sharing_info?.shared_folder_id == entry.shared_folder_id else { throw CloudConnection.failure("cloud_changed") }
                if let location = value.path_lower { candidate(try path(location)) }
            }
            if let location = entry.path_lower {
                let userPath = try path(location)
                if context == homeID { candidate(userPath) }
                else if context == rootID { candidate(home + userPath) }
                else {
                    for anchor in homeAnchors where userPath.starts(with: anchor) { candidate(Array(userPath.dropFirst(anchor.count))) }
                }
            } else if entry.folder_id == nil && context != homeID {
                // An old catalog without an ID cannot prove whether this
                // unmounted-home entry is reachable in another namespace.
                throw CloudConnection.failure("cloud_invalid_listing")
            }
            var index = 0
            while index < candidates.count {
                guard candidates.count <= 16 else { throw CloudConnection.failure("cloud_limit") }
                let lookup = candidates[index]; index += 1
                guard let value = try folder("/" + lookup.joined(separator: "/"), namespace: context) else { continue }
                guard value.sharing_info?.shared_folder_id == entry.shared_folder_id else { throw CloudConnection.failure("cloud_changed") }
                if !verified.contains(lookup) { verified.append(lookup) }
                if let location = value.path_lower { candidate(try path(location)) }
            }
            return verified.sorted { $0.lexicographicallyPrecedes($1) }
        }
        // get_metadata does not support a namespace root. A bounded read-only
        // root listing verifies that this exact namespace is accessible instead.
        func verifyNamespaceAccess() throws {
            let probe = try decode(Probe.self, "files/list_folder", ["path": "", "recursive": false, "limit": 1, "include_deleted": false], namespace: selected)
            guard probe.entries.count <= 1, !probe.cursor.isEmpty, probe.cursor.utf8.count <= 8192,
                  probe.entries.allSatisfy({ ["file", "folder"].contains($0.tag) }) else { throw CloudConnection.failure("cloud_invalid_listing") }
        }
        try verifyNamespaceAccess()
        let relative = root.isEmpty ? [] : try path("/" + root)
        var rootFolder: Folder?
        if !root.isEmpty {
            guard let value = try folder("/" + root, namespace: selected), value.path_lower != nil else { throw CloudConnection.failure("cloud_changed") }
            rootFolder = value
        }
        var aliases: [CloudStorageRoot.Alias] = []
        func mapping(_ ns: String, current: [String], target: [String]) {
            let value: CloudStorageRoot.Alias
            if relative.starts(with: current) {
                value = .init(namespace: namespace(ns), components: target + Array(relative.dropFirst(current.count)), relative: [])
            } else if current.starts(with: relative) {
                value = .init(namespace: namespace(ns), components: target, relative: Array(current.dropFirst(relative.count)))
            } else { return }
            if !aliases.contains(value) { aliases.append(value) }
        }
        if rootID != homeID {
            if selected == homeID { mapping(rootID, current: [], target: home) }
            else if selected == rootID { mapping(homeID, current: home, target: []) }
        }
        var homeAnchors: [[String]] = []
        if selected != homeID && selected != rootID, let entry = folders[selected] {
            homeAnchors = try provenPaths(entry, context: homeID, homeAnchors: [])
            for anchor in homeAnchors {
                // Reverse parent aliases are useful for ancestor operations;
                // child object identity must agree when a sub-root is selected.
                if let rootFolder {
                    guard let other = try folder("/" + (anchor + relative).joined(separator: "/"), namespace: homeID), other.id == rootFolder.id else { throw CloudConnection.failure("cloud_changed") }
                }
                mapping(homeID, current: [], target: anchor)
            }
            if rootID != homeID {
                for anchor in try provenPaths(entry, context: rootID, homeAnchors: []) {
                    if let rootFolder {
                        guard let other = try folder("/" + (anchor + relative).joined(separator: "/"), namespace: rootID), other.id == rootFolder.id else { throw CloudConnection.failure("cloud_changed") }
                    }
                    mapping(rootID, current: [], target: anchor)
                }
            }
        }
        for id in folders.keys.sorted() where id != selected && id != rootID && id != homeID {
            for mounted in try provenPaths(folders[id]!, context: selected, homeAnchors: homeAnchors) {
                mapping(id, current: mounted, target: [])
            }
        }
        if let id = rootFolder?.sharing_info?.shared_folder_id ?? rootFolder?.sharing_info?.parent_shared_folder_id,
           id != selected, !aliases.contains(where: { $0.namespace == namespace(id) && $0.relative.isEmpty }) {
            throw CloudConnection.failure("cloud_invalid_listing")
        }
        // Bracket the terminal reads with the parent proof and its revalidation.
        // This keeps fresh authority on both sides of the read without resolving
        // and revalidating the entire parent twice.
        let observedTerminal = try observeTerminal(selected)
        if observedTerminal { try verifyNamespaceAccess() }
        // Revalidate the complete catalog and observed mappings; ordering and
        // irrelevant account display fields do not define operation authority.
        guard try account() == owner, try catalog() == folders else { throw CloudConnection.failure("cloud_changed") }
        for key in observations.keys.sorted() {
            let old = observations[key]!
            guard try fetch(old.lookup, namespace: old.ns) == old.value else { throw CloudConnection.failure("cloud_changed") }
        }
        if observedTerminal, try account() != owner { throw CloudConnection.failure("cloud_changed") }
        var result = CloudStorageRoot(configurationIdentity: configurationIdentity, namespace: namespace(selected), components: relative, aliases: aliases.isEmpty ? nil : aliases)
        result.directoryProviderID = rootFolder?.id ?? "ns:" + selected
        try result.validate(); return result
    }
}

/// OneDrive/SharePoint storage is identified by the Graph drive ID, shared by
/// native Microsoft login and configured backend profiles. Item IDs alone are
/// only unique inside a drive. Display aliases never define a storage scope.
enum OneDriveStorageResolver {
    typealias Get = (String, [URLQueryItem]) throws -> Data
    enum LookupMissing: Error { case notFound }
    private struct Facet: Decodable, Equatable {}
    private struct Parent: Decodable, Equatable { let driveId: String; var id: String? = nil }
    private struct Node: Decodable, Equatable {
        let id: String
        let name: String
        var folder: Facet? = nil
        var file: Facet? = nil
        var root: Facet? = nil
        var deleted: Facet? = nil
        var remoteItem: Facet? = nil
        let parentReference: Parent
        func validate(drive: String, allowFile: Bool = false) throws {
            guard validID(id), CloudConnection.validName(name), name.utf8.count <= 4096,
                  (folder != nil || (allowFile && file != nil)), !(folder != nil && file != nil), deleted == nil, remoteItem == nil,
                  parentReference.driveId == drive, parentReference.id.map(validID) != false else {
                throw CloudConnection.failure("cloud_invalid_listing")
            }
        }
    }
    private struct Drive: Decodable { let id: String }
    private static let fields = "id,name,folder,file,root,parentReference,deleted,remoteItem"
    static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 512 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 95, 46, 33].contains($0)
        } && value != "." && value != ".."
    }
    static func component(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"))!
    }
    static func validGraphResource(_ resource: String) -> Bool {
        let parts = resource.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        func id(_ value: String) -> Bool {
            guard let decoded = value.removingPercentEncoding else { return false }
            return OneDriveStorageResolver.validID(decoded) && OneDriveStorageResolver.component(decoded) == value
        }
        guard (2...5).contains(parts.count), parts[0] == "drives", id(parts[1]) else { return false }
        if parts.count == 2 { return true }
        if parts.count == 3 { return parts[2] == "root" }
        guard parts[2] == "items" else { return false }
        if parts.count == 4 { return id(parts[3]) }
        guard parts[3].hasSuffix(":"), id(String(parts[3].dropLast())),
              let name = parts[4].removingPercentEncoding, CloudConnection.validName(name), name.utf8.count <= 4096 else { return false }
        return OneDriveStorageResolver.component(name) == parts[4]
    }
    static func nameKey(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }
    static func makeRoot(configurationIdentity: String, driveID: String, components: [String], directoryProviderID: String? = nil) throws -> CloudStorageRoot {
        guard validID(driveID) else { throw CloudConnection.failure("cloud_invalid") }
        let digest = SHA256.hash(data: Data(driveID.utf8)).map { String(format: "%02x", $0) }.joined()
        var result = CloudStorageRoot(configurationIdentity: configurationIdentity, namespace: "onedrive:" + digest, components: components)
        result.directoryProviderID = directoryProviderID
        try result.validate(); return result
    }
    static func validateConfiguration(_ section: [String: String], root: String) throws {
        guard section["type"] == "onedrive", let driveID = section["drive_id"], validID(driveID),
              CloudConnection.validRelative(root), root.utf8.count <= 4096,
              [nil, "", "global"].contains(section["region"]),
              [nil, ""].contains(section["encoding"]),
              [nil, "", "false", "0"].contains(section["client_credentials"]?.lowercased()) else {
            throw CloudConnection.failure("cloud_invalid")
        }
    }
    static func resolve(configurationIdentity: String, section: [String: String], root: String, terminalEntry: Bool = false,
                        get: Get, check: () throws -> Void = {}) throws -> CloudStorageRoot {
        try validateConfiguration(section, root: root)
        let driveID = section["drive_id"]!
        let base = "drives/" + component(driveID)
        func decode<T: Decodable>(_ type: T.Type, _ resource: String, fields: String) throws -> T {
            try check(); let data = try get(resource, [.init(name: "$select", value: fields)]); try check()
            guard data.count <= 1024 * 1024 else { throw CloudConnection.failure("cloud_limit") }
            do { return try JSONDecoder().decode(type, from: data) }
            catch { throw CloudConnection.failure("cloud_invalid_listing") }
        }
        let drive = try decode(Drive.self, base, fields: "id")
        guard drive.id == driveID else { throw CloudConnection.failure("cloud_changed") }
        func item(_ id: String?, allowFile: Bool = false) throws -> Node {
            guard id.map(validID) != false else { throw CloudConnection.failure("cloud_invalid") }
            let value = try decode(Node.self, id.map { base + "/items/" + component($0) } ?? base + "/root", fields: fields)
            try value.validate(drive: driveID, allowFile: allowFile)
            guard id == nil || value.id == id else { throw CloudConnection.failure("cloud_changed") }
            return value
        }
        var observations: [String: Node] = [:]
        func observe(_ value: Node) throws {
            if let old = observations[value.id], old != value { throw CloudConnection.failure("cloud_changed") }
            observations[value.id] = value
            guard observations.count <= 100 else { throw CloudConnection.failure("cloud_limit") }
        }
        let driveRoot = try item(nil)
        guard driveRoot.root != nil, driveRoot.parentReference.id == nil else { throw CloudConnection.failure("cloud_invalid_listing") }
        try observe(driveRoot)
        let selected = section["root_folder_id"].flatMap { $0.isEmpty ? nil : $0 }
        var current = try selected.map { try item($0) } ?? driveRoot
        try observe(current)
        let parts = root.split(separator: "/").map(String.init)
        var terminalParent: Node?, terminalResource: String?, absentName: String?
        for (index, name) in parts.enumerated() {
            guard CloudConnection.validName(name) else { throw CloudConnection.failure("cloud_invalid") }
            let terminal = terminalEntry && index == parts.count - 1
            let resource = base + "/items/" + component(current.id) + ":/" + component(name)
            let child: Node
            do { child = try decode(Node.self, resource, fields: fields) }
            catch is LookupMissing {
                guard terminal else { throw CloudConnection.failure("cloud_invalid_listing") }
                terminalParent = current; terminalResource = resource; absentName = name; break
            }
            try child.validate(drive: driveID, allowFile: terminal)
            guard nameKey(child.name) == nameKey(name), child.parentReference.id == current.id, child.root == nil else { throw CloudConnection.failure("cloud_changed") }
            if terminal { terminalParent = current; terminalResource = resource }
            current = child; try observe(current)
        }
        let resolved = current
        var names: [String] = absentName.map { [$0] } ?? [], visited = Set<String>()
        if resolved.file != nil {
            guard let parent = terminalParent else { throw CloudConnection.failure("cloud_invalid_listing") }
            names.append(resolved.name); current = parent
        }
        while current.id != driveRoot.id {
            guard visited.insert(current.id).inserted, visited.count <= 100, current.root == nil,
                  let parent = current.parentReference.id else { throw CloudConnection.failure("cloud_invalid_listing") }
            names.append(current.name); current = try item(parent); try observe(current)
        }
        for id in observations.keys.sorted() {
            guard try item(id, allowFile: observations[id]?.file != nil) == observations[id] else { throw CloudConnection.failure("cloud_changed") }
        }
        if let resource = terminalResource {
            if absentName != nil {
                do {
                    _ = try decode(Node.self, resource, fields: fields)
                    throw CloudConnection.failure("cloud_changed")
                } catch is LookupMissing { /* Explicitly absent on both reads. */ }
            } else {
                guard try decode(Node.self, resource, fields: fields) == resolved else { throw CloudConnection.failure("cloud_changed") }
            }
        }
        guard try decode(Drive.self, base, fields: "id").id == driveID else { throw CloudConnection.failure("cloud_changed") }
        var result = try makeRoot(configurationIdentity: configurationIdentity, driveID: driveID, components: Array(names.reversed()))
        if terminalEntry && !parts.isEmpty {
            guard let parent = terminalParent else { throw CloudConnection.failure("cloud_invalid_listing") }
            result.entryExists = absentName == nil; result.entryParentProviderID = parent.id
            if absentName == nil {
                result.entryProviderID = resolved.id; result.entryIsDirectory = resolved.folder != nil
                if resolved.folder != nil { result.directoryProviderID = resolved.id }
            }
        } else { result.directoryProviderID = resolved.id }
        try result.validate(); return result
    }
    /// Same bounded Graph traversal for the native asynchronous transport.
    static func resolveAsync(configurationIdentity: String, section: [String: String], root: String, terminalEntry: Bool = false, referenceID: String? = nil,
                        get: (String, [URLQueryItem]) async throws -> Data, check: () throws -> Void = {}) async throws -> CloudStorageRoot {
        try validateConfiguration(section, root: root)
        let driveID = section["drive_id"]!
        let base = "drives/" + component(driveID)
        func decode<T: Decodable>(_ type: T.Type, _ resource: String, fields: String) async throws -> T {
            try check(); let data = try await get(resource, [.init(name: "$select", value: fields)]); try check()
            guard data.count <= 1024 * 1024 else { throw CloudConnection.failure("cloud_limit") }
            do { return try JSONDecoder().decode(type, from: data) }
            catch { throw CloudConnection.failure("cloud_invalid_listing") }
        }
        let drive = try await decode(Drive.self, base, fields: "id")
        guard drive.id == driveID else { throw CloudConnection.failure("cloud_changed") }
        func item(_ id: String?, allowFile: Bool = false) async throws -> Node {
            guard id.map(validID) != false else { throw CloudConnection.failure("cloud_invalid") }
            let value = try await decode(Node.self, id.map { base + "/items/" + component($0) } ?? base + "/root", fields: fields)
            try value.validate(drive: driveID, allowFile: allowFile)
            guard id == nil || value.id == id else { throw CloudConnection.failure("cloud_changed") }
            return value
        }
        var observations: [String: Node] = [:]
        func observe(_ value: Node) throws {
            if let old = observations[value.id], old != value { throw CloudConnection.failure("cloud_changed") }
            observations[value.id] = value
            guard observations.count <= 100 else { throw CloudConnection.failure("cloud_limit") }
        }
        let driveRoot = try await item(nil)
        guard driveRoot.root != nil, driveRoot.parentReference.id == nil else { throw CloudConnection.failure("cloud_invalid_listing") }
        try observe(driveRoot)
        let selected = section["root_folder_id"].flatMap { $0.isEmpty ? nil : $0 }
        guard referenceID == nil || (root.isEmpty && selected == nil && referenceID.map(validID) == true) else { throw CloudConnection.failure("cloud_invalid") }
        var current: Node
        if let referenceID { current = try await item(referenceID, allowFile: true) }
        else if let selected { current = try await item(selected) }
        else { current = driveRoot }
        try observe(current)
        let parts = root.split(separator: "/").map(String.init)
        var terminalParent: Node?, terminalResource: String?, absentName: String?
        if referenceID != nil && (current.file != nil || terminalEntry) {
            guard let parentID = current.parentReference.id else { throw CloudConnection.failure("cloud_invalid_listing") }
            terminalParent = try await item(parentID); try observe(terminalParent!)
        }
        for (index, name) in parts.enumerated() {
            guard CloudConnection.validName(name) else { throw CloudConnection.failure("cloud_invalid") }
            let terminal = terminalEntry && index == parts.count - 1
            let resource = base + "/items/" + component(current.id) + ":/" + component(name)
            let child: Node
            do { child = try await decode(Node.self, resource, fields: fields) }
            catch is LookupMissing {
                guard terminal else { throw CloudConnection.failure("cloud_invalid_listing") }
                terminalParent = current; terminalResource = resource; absentName = name; break
            }
            try child.validate(drive: driveID, allowFile: terminal)
            guard nameKey(child.name) == nameKey(name), child.parentReference.id == current.id, child.root == nil else { throw CloudConnection.failure("cloud_changed") }
            if terminal { terminalParent = current; terminalResource = resource }
            current = child; try observe(current)
        }
        let resolved = current
        var names: [String] = absentName.map { [$0] } ?? [], visited = Set<String>()
        if resolved.file != nil {
            guard let parent = terminalParent else { throw CloudConnection.failure("cloud_invalid_listing") }
            names.append(resolved.name); current = parent
        }
        while current.id != driveRoot.id {
            guard visited.insert(current.id).inserted, visited.count <= 100, current.root == nil,
                  let parent = current.parentReference.id else { throw CloudConnection.failure("cloud_invalid_listing") }
            names.append(current.name); current = try await item(parent); try observe(current)
        }
        for id in observations.keys.sorted() {
            guard try await item(id, allowFile: observations[id]?.file != nil) == observations[id] else { throw CloudConnection.failure("cloud_changed") }
        }
        if let resource = terminalResource {
            if absentName != nil {
                do {
                    _ = try await decode(Node.self, resource, fields: fields)
                    throw CloudConnection.failure("cloud_changed")
                } catch is LookupMissing { /* Explicitly absent on both reads. */ }
            } else {
                guard try await decode(Node.self, resource, fields: fields) == resolved else { throw CloudConnection.failure("cloud_changed") }
            }
        }
        guard try await decode(Drive.self, base, fields: "id").id == driveID else { throw CloudConnection.failure("cloud_changed") }
        var result = try makeRoot(configurationIdentity: configurationIdentity, driveID: driveID, components: Array(names.reversed()))
        if (terminalEntry && !parts.isEmpty) || (referenceID != nil && (resolved.file != nil || terminalEntry)) {
            guard let parent = terminalParent else { throw CloudConnection.failure("cloud_invalid_listing") }
            result.entryExists = absentName == nil; result.entryParentProviderID = parent.id
            if absentName == nil {
                result.entryProviderID = resolved.id; result.entryIsDirectory = resolved.folder != nil
                if resolved.folder != nil { result.directoryProviderID = resolved.id }
            }
        } else { result.directoryProviderID = resolved.id }
        try result.validate(); return result
    }
}

/// Read-only Google metadata resolution. The caller supplies authenticated GET;
/// credentials never enter this model or its returned/persisted value. No cache:
/// admission and execution must independently confirm the same canonical path.
enum GoogleDriveStorageResolver {
    typealias Get = (String, [URLQueryItem]) throws -> Data
    private struct Node: Decodable, Equatable {
        let id: String
        let name: String
        let mimeType: String
        var parents: [String]? = nil
        var driveId: String? = nil
        var trashed: Bool? = nil
        func validate(allowFile: Bool = false) throws {
            guard validID(id), CloudConnection.validName(name), name.utf8.count <= 4096,
                  (mimeType == "application/vnd.google-apps.folder" ||
                   (allowFile && !mimeType.isEmpty && mimeType.utf8.count <= 512 && mimeType != "application/vnd.google-apps.shortcut")), trashed != true,
                  (parents ?? []).count <= 1,
                  (parents ?? []).allSatisfy(validID), driveId.map(validID) != false else {
                throw CloudConnection.failure("cloud_invalid_listing")
            }
        }
    }
    private struct Listing: Decodable { let files: [Node]; var nextPageToken: String? = nil; var incompleteSearch: Bool? = nil }
    private struct Drive: Decodable { let id: String }
    private static let fields = "id,name,mimeType,parents,driveId,trashed"
    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 256 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
    static func validateConfiguration(_ section: [String: String], root: String) throws {
        guard CloudConnection.validRelative(root), root.utf8.count <= 4096,
              section["type"] == "drive" else { throw CloudConnection.failure("cloud_invalid") }
        guard !(section["scope"] ?? "").lowercased().contains("drive.appfolder") else { throw CloudConnection.failure("cloud_invalid") }
        // These are projections, not an ordinary folder rooted at My Drive.
        for key in ["shared_with_me", "trashed_only", "starred_only", "auth_owner_only", "env_auth"] {
            guard [nil, "", "false", "0"].contains(section[key]?.lowercased()) else { throw CloudConnection.failure("cloud_invalid") }
        }
        guard [nil, "", "drive"].contains(section["spaces"]),
              [nil, ""].contains(section["encoding"]),
              ["service_account_file", "service_account_credentials", "impersonate"].allSatisfy({ section[$0]?.isEmpty != false }) else {
            throw CloudConnection.failure("cloud_invalid")
        }
    }
    static func resolve(configurationIdentity: String, section: [String: String], root: String, terminalEntry: Bool = false,
                        get: Get, check: () throws -> Void = {}) throws -> CloudStorageRoot {
        try validateConfiguration(section, root: root)
        func decode<T: Decodable>(_ type: T.Type, resource: String, query: [URLQueryItem]) throws -> T {
            try check()
            let bytes = try get(resource, query)
            try check()
            guard bytes.count <= 1024 * 1024 else { throw CloudConnection.failure("cloud_limit") }
            do { return try JSONDecoder().decode(type, from: bytes) }
            catch { throw CloudConnection.failure("cloud_invalid_listing") }
        }
        func node(_ id: String, allowFile: Bool = false) throws -> Node {
            guard validID(id) else { throw CloudConnection.failure("cloud_invalid") }
            let value = try decode(Node.self, resource: "files/" + id, query: [
                .init(name: "fields", value: fields), .init(name: "supportsAllDrives", value: "true")])
            try value.validate(allowFile: allowFile)
            guard id == "root" || value.id == id else { throw CloudConnection.failure("cloud_changed") }
            return value
        }
        var observations: [String: Node] = [:]
        func observe(_ value: Node) throws {
            if let old = observations[value.id], old != value { throw CloudConnection.failure("cloud_changed") }
            observations[value.id] = value
            guard observations.count <= 100 else { throw CloudConnection.failure("cloud_limit") }
        }
        let myRoot = try node("root")
        guard (myRoot.parents ?? []).isEmpty, myRoot.driveId == nil else { throw CloudConnection.failure("cloud_invalid_listing") }
        try observe(myRoot)
        let team = section["team_drive"].flatMap { $0.isEmpty ? nil : $0 }
        if let team {
            guard validID(team) else { throw CloudConnection.failure("cloud_invalid") }
            let drive = try decode(Drive.self, resource: "drives/" + team, query: [.init(name: "fields", value: "id")])
            guard drive.id == team else { throw CloudConnection.failure("cloud_changed") }
        }
        let configured = section["root_folder_id"].flatMap { $0.isEmpty ? nil : $0 } ?? team ?? myRoot.id
        var current = configured == myRoot.id ? myRoot : try node(configured)
        try observe(current)
        let names = root.split(separator: "/").map(String.init)
        var terminalID: String?, terminalParent: String?, terminalDirectory: Bool?, absentName: String?, absentQuery: [URLQueryItem]?
        for (index, name) in names.enumerated() {
            guard CloudConnection.validName(name) else { throw CloudConnection.failure("cloud_invalid") }
            func quote(_ value: String) -> String { value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") }
            var query: [URLQueryItem] = [
                .init(name: "q", value: "'" + current.id + "' in parents and name = '" + quote(name) + "' and trashed = false"),
                .init(name: "fields", value: "files(" + fields + "),nextPageToken,incompleteSearch"),
                .init(name: "pageSize", value: "2"), .init(name: "supportsAllDrives", value: "true"),
                .init(name: "includeItemsFromAllDrives", value: "true")]
            if let drive = current.driveId ?? (current.id == team ? team : nil) {
                query += [.init(name: "corpora", value: "drive"), .init(name: "driveId", value: drive)]
            }
            let list = try decode(Listing.self, resource: "files", query: query)
            if terminalEntry, index == names.count - 1, list.files.isEmpty,
               list.nextPageToken == nil, list.incompleteSearch != true {
                absentName = name; absentQuery = query; terminalParent = current.id; break
            }
            guard list.files.count == 1, list.nextPageToken == nil, list.incompleteSearch != true,
                  let child = list.files.first else { throw CloudConnection.failure("cloud_ambiguous_names_hidden") }
            let allowFile = terminalEntry && index == names.count - 1
            try child.validate(allowFile: allowFile)
            guard child.name == name, child.parents == [current.id] else { throw CloudConnection.failure("cloud_changed") }
            if allowFile {
                terminalID = child.id; terminalParent = current.id
                terminalDirectory = child.mimeType == "application/vnd.google-apps.folder"
            }
            current = child; try observe(current)
        }
        let resolvedNode = current
        var reversedNames: [String] = [], visited = Set<String>(), storageID: String?
        while true {
            guard visited.insert(current.id).inserted, visited.count <= 100 else { throw CloudConnection.failure("cloud_invalid_listing") }
            if current.id == myRoot.id { storageID = current.id; break }
            if current.id == current.driveId || current.id == team {
                guard (current.parents ?? []).isEmpty else { throw CloudConnection.failure("cloud_invalid_listing") }
                let drive = try decode(Drive.self, resource: "drives/" + current.id, query: [.init(name: "fields", value: "id")])
                guard drive.id == current.id else { throw CloudConnection.failure("cloud_changed") }
                storageID = current.id; break
            }
            reversedNames.append(current.name)
            guard let parent = current.parents?.first else { throw CloudConnection.failure("cloud_invalid_listing") }
            current = try node(parent); try observe(current)
        }
        // Parent/name changes during traversal must not become a trusted alias.
        for id in observations.keys.sorted() {
            guard try node(id, allowFile: id == terminalID) == observations[id] else { throw CloudConnection.failure("cloud_changed") }
        }
        if let absentQuery {
            let again = try decode(Listing.self, resource: "files", query: absentQuery)
            guard again.files.isEmpty, again.nextPageToken == nil, again.incompleteSearch != true else { throw CloudConnection.failure("cloud_changed") }
        }
        guard let storageID else { throw CloudConnection.failure("cloud_invalid_listing") }
        guard team == nil || team == storageID else { throw CloudConnection.failure("cloud_invalid_listing") }
        let digest = SHA256.hash(data: Data(storageID.utf8)).map { String(format: "%02x", $0) }.joined()
        var result = CloudStorageRoot(configurationIdentity: configurationIdentity, namespace: "gdrive:" + digest,
                                      components: Array(reversedNames.reversed()) + (absentName.map { [$0] } ?? []))
        if terminalEntry && !names.isEmpty {
            result.entryExists = absentName == nil
            result.entryProviderID = terminalID; result.entryParentProviderID = terminalParent
            result.entryIsDirectory = terminalDirectory
        }
        if !terminalEntry || names.isEmpty || (absentName == nil && terminalDirectory == true) {
            result.directoryProviderID = resolvedNode.id
        }
        try result.validate(); return result
    }
}

#if DEBUG && targetEnvironment(macCatalyst)
extension CloudConnection {
    static func bindingAcceptanceFixture(_ root: URL) -> Self {
        .init(id: "5D096C52-392C-4E7E-A00A-E78576A764E6", name: "Binding fixture", kind: "drive", remote: "fixture",
              configPath: root.appendingPathComponent("binding.conf").path)
    }
}
#endif

/// CLI arguments are structured and bounded. No user command strings, mounts,
/// deletes of directory trees, automatic retries or plaintext credential arguments.
struct GoogleNativeDocumentRevision: Codable, Equatable {
    static let folderMIMEType = "application/vnd.google-apps.folder"

    struct Parent: Codable, Equatable { let id: String }
    struct Labels: Codable, Equatable { let trashed: Bool }
    let id: String
    let title: String
    let mimeType: String
    let etag: String
    let version: String
    let parents: [Parent]
    let labels: Labels
    var modifiedDate: String? = nil

    func matchesServerRevision(_ observed: Self) -> Bool {
        var actual = observed
        if modifiedDate == nil { actual.modifiedDate = nil } // Older receipts did not store it.
        return self == actual
    }

    func isNextVersion(after previous: Self) -> Bool {
        guard let version = UInt64(previous.version), version < UInt64.max else { return false }
        return UInt64(self.version) == version + 1
    }

    /// A version-only change is an occasion to verify the export again.
    /// This comparison alone never authorizes a write.
    func sameExportMetadata(as other: Self) -> Bool {
        guard let modifiedDate, !modifiedDate.isEmpty, modifiedDate == other.modifiedDate else { return false }
        return id == other.id && title == other.title && mimeType == other.mimeType &&
            etag == other.etag && parents == other.parents && labels == other.labels
    }

    static func validID(_ value: String) -> Bool {
        (1...256).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func validTitle(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 1024 && !value.contains("/") &&
            !value.utf8.contains(where: { $0 < 32 || $0 == 127 })
    }

    static func decode(_ bytes: Data, id: String, directory: Bool = false) throws -> Self {
        guard let revision = try? JSONDecoder().decode(Self.self, from: bytes) else {
            throw CloudConnection.failure("cloud_changed")
        }
        try revision.validate(id: id, directory: directory)
        return revision
    }

    func validate(id expectedID: String, directory: Bool = false) throws {
        let tag = etag.utf8
        let matchesMIMEType = directory ? mimeType == Self.folderMIMEType :
            ["application/vnd.google-apps.document", "application/vnd.google-apps.spreadsheet",
             "application/vnd.google-apps.presentation", "application/vnd.google-apps.drawing"].contains(mimeType)
        guard id == expectedID, Self.validID(id), Self.validTitle(title),
              matchesMIMEType,
              (3...1024).contains(tag.count), tag.first == 34, tag.last == 34,
              tag.dropFirst().dropLast().allSatisfy({ (33...126).contains($0) && $0 != 34 }),
              (1...24).contains(version.utf8.count), version.utf8.allSatisfy({ (48...57).contains($0) }),
              parents.count == 1, parents.allSatisfy({ Self.validID($0.id) }),
              modifiedDate.map({ !$0.isEmpty && $0.utf8.count <= 64 && $0.utf8.allSatisfy { (33...126).contains($0) } }) != false else {
            throw CloudConnection.failure("cloud_changed")
        }
    }
}

struct GoogleNativeDocumentRename: Codable {
    let configurationIdentity: String
    let objectID: String
    let destinationName: String
    let listingVersion: String?
    let expectedRevision: GoogleNativeDocumentRevision?
    struct FolderMove: Codable {
        let sourceParentID: String
        let destinationParentID: String
        let destinationParentPath: String
    }
    var folderMove: FolderMove? = nil
    var observationOnly: Bool? = nil
    var directory: Bool? = nil

    func validate() throws {
        guard (1...1024).contains(configurationIdentity.utf8.count), !configurationIdentity.contains("\0"),
              GoogleNativeDocumentRevision.validID(objectID), CloudConnection.validName(destinationName),
              GoogleNativeDocumentRevision.validTitle(destinationName),
              listingVersion != nil || expectedRevision != nil,
              listingVersion.map({ Data(base64Encoded: $0)?.count == 32 }) != false,
              observationOnly != true || (folderMove == nil && listingVersion != nil && expectedRevision == nil) else {
            throw CloudConnection.failure("cloud_invalid")
        }
        try expectedRevision?.validate(id: objectID, directory: directory == true)
        if directory == true, observationOnly != true {
            guard let expectedRevision, listingVersion != nil, expectedRevision.modifiedDate != nil,
                  folderMove.map({ $0.sourceParentID == expectedRevision.parents.first?.id })
                    ?? (destinationName != expectedRevision.title) else { throw CloudConnection.failure("cloud_invalid") }
        }
        if let folderMove {
            guard GoogleNativeDocumentRevision.validID(folderMove.sourceParentID),
                  GoogleNativeDocumentRevision.validID(folderMove.destinationParentID),
                  folderMove.sourceParentID != folderMove.destinationParentID,
                  CloudConnection.validRelative(folderMove.destinationParentPath),
                  folderMove.destinationParentPath.utf8.count <= 4096 else { throw CloudConnection.failure("cloud_invalid") }
        }
    }
}

struct CloudTrashSelection: Codable {
    let configurationIdentity: String
    let providerID: String
    let version: String
    let directory: Bool

    static func validProviderID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 1024 && value.utf8.allSatisfy { $0 >= 32 && $0 != 127 }
    }

    func validate(in data: Data, name: String, kind: String) throws {
        guard data.count <= 32 * 1024 * 1024, CloudConnection.validName(name),
              Self.validProviderID(providerID), !version.isEmpty else { throw CloudConnection.failure("cloud_invalid") }
        let entries = try JSONDecoder().decode([RcloneListingItem].self, from: data)
        guard entries.count <= 100_000 else { throw CloudConnection.failure("cloud_limit") }
        let key = OneDriveStorageResolver.nameKey(name)
        let candidates = entries.filter { OneDriveStorageResolver.nameKey($0.Name) == key }
        guard candidates.count == 1, let item = candidates.first, item.Name == name, item.Path == name,
              item.ID == providerID, item.IsDir == directory,
              try item.listingVersion(includeICloudRevision: kind == "iclouddrive") == version else {
            throw CloudConnection.failure("cloud_changed")
        }
        try item.validate()
    }
}

/// Account quota only. Missing values and unlimited provider quotas are not zero.
struct CloudCapacity: Decodable {
    let total: Int64?
    let free: Int64?
    let used: Int64?

    private enum CodingKeys: String, CodingKey { case total, free, remaining, used }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys) -> Int64? {
            guard let n = try? fields.decode(Int64.self, forKey: key), n >= 0 else { return nil }
            return n
        }
        total = value(.total)
        used = value(.used)
        free = value(.free) ?? value(.remaining)
    }
}

enum RcloneCommandPlan {
    static let downloadOperations: Set<String> = ["download", "export", "preview-download", "preview-export"]

    static func arguments(profile: CloudConnection, operation: String, path: String,
                          destination: String? = nil, local: URL? = nil) throws -> [String] {
        try profile.validate()
        guard CloudConnection.validRelative(path), path.utf8.count <= 4096,
              destination.map({ CloudConnection.validRelative($0) && $0.utf8.count <= 4096 }) != false else { throw CloudConnection.failure("cloud_invalid") }
        // lsjson --stat can report the only failure diagnostic at NOTICE.
        let logLevel = operation == "stat" ? "NOTICE" : "ERROR"
        // Let the preview's 30-second inactivity monitor report the reason
        // and cancel its own child before rclone's socket deadline can win.
        let socketTimeout = operation.hasPrefix("preview-") ? "60s" : "30s"
        var global = ["--config", profile.configPath, "--ask-password=false", "--retries", "1", "--low-level-retries", "1",
            "--contimeout", "15s", "--timeout", socketTimeout, "--log-level", logLevel]
        if profile.kind == "dropbox" {
            // Dropbox namespace commits can reject concurrent server-side
            // copies, even for tiny files. Serialize files inside each command
            // and require synchronous upload completion before verification.
            global += ["--transfers", "1", "--checkers", "1", "--dropbox-batch-mode", "sync"]
        }
        if operation == "trash-file" || operation == "trash-folder" {
            // Override imported remotes that would otherwise permanently delete.
            if profile.kind == "drive" { global += ["--drive-use-trash=true"] }
            if profile.kind == "onedrive" { global += ["--onedrive-hard-delete=false"] }
        }
        let address = try profile.address(path)
        let listingMetadata = profile.kind == "iclouddrive" ? ["--metadata"] : []
        func localPath() throws -> String {
            guard let local, local.isFileURL, local.path.hasPrefix("/"), !local.path.contains("\0"),
                local.path.utf8.count <= 4096 else { throw CloudConnection.failure("cloud_invalid") }
            return local.path
        }
        switch operation {
        case "profiles": return ["listremotes", "--json", "--source", "file"] + global
        case "icloud-path-proof", "icloud-tree-proof":
            guard profile.kind == "iclouddrive", destination == nil, local == nil,
                  !profile.remote.contains(","), !profile.remote.contains("="),
                  let separator = address.firstIndex(of: ":") else { throw CloudConnection.failure("cloud_invalid") }
            let fullPath = String(address[address.index(after: separator)...])
            let tree = operation == "icloud-tree-proof"
            guard ICloudBackendPathProof.validPath(fullPath), !tree || !fullPath.isEmpty else { throw CloudConnection.failure("cloud_invalid") }
            let command = tree ? "opencommander-tree-proof" : "opencommander-path-proof"
            return ["backend", command, "--json"] + global + ["--", profile.remote + ":", fullPath]
        case "capacity":
            guard path.isEmpty, destination == nil, local == nil else { throw CloudConnection.failure("cloud_invalid") }
            return ["about", "--json"] + global + ["--", profile.remote + ":"]
        case "list": return ["lsjson", "--hash"] + listingMetadata + global + ["--", address]
        case "stat": return ["lsjson", "--stat", "--hash"] + listingMetadata + global + ["--", address]
        case "mkdir", "rmdir", "deletefile":
            guard !path.isEmpty else { throw CloudConnection.failure("cloud_invalid") }
            return [operation] + global + ["--", address]
        case "trash-file", "trash-folder":
            guard !path.isEmpty, destination == nil, local == nil,
                  !profile.remote.contains(","), !profile.remote.contains("=") else { throw CloudConnection.failure("cloud_invalid") }
            if operation == "trash-file" { return ["deletefile"] + global + ["--", address] }
            // Keep the directory relative to a real backend root so rclone
            // can use the provider's folder operation (notably on iCloud).
            let relative = profile.kind == "iclouddrive" ? path.precomposedStringWithCanonicalMapping : path
            return ["rc", "--loopback"] + global + ["--", "operations/purge", "fs=" + (try profile.address("")), "remote=" + relative]
        case "download", "preview-download":
            // Drive can resolve a vanished binary path to a native document
            // with the same export name. Only the explicit export may do so.
            let flags = profile.kind == "drive" ? ["--drive-skip-gdocs"] : []
            return ["copyto", "--immutable"] + flags + global + ["--", address, try localPath()]
        case "export", "preview-export":
            guard profile.kind == "drive", !path.isEmpty else { throw CloudConnection.failure("cloud_invalid") }
            return ["copyto", "--immutable", "--max-transfer", "256Mi", "--cutoff-mode", "HARD"] + global + ["--", address, try localPath()]
        case "upload":
            guard !path.isEmpty else { throw CloudConnection.failure("cloud_invalid") }
            return ["copyto", "--immutable"] + global + ["--", try localPath(), address]
        case "copy", "rename", "copytree", "renametree":
            guard !path.isEmpty, let destination, !destination.isEmpty, path != destination,
                !destination.hasPrefix(path + "/"), !path.hasPrefix(destination + "/") else { throw CloudConnection.failure("cloud_invalid") }
            let command = ["copy": "copyto", "rename": "moveto", "copytree": "copy", "renametree": "move"][operation]!
            var flags = operation == "copytree" ? ["--create-empty-src-dirs"] : operation == "renametree" ? ["--create-empty-src-dirs", "--delete-empty-src-dirs"] : []
            if profile.kind == "dropbox", operation == "copy" || operation == "copytree" {
                // Dropbox server-side Copy can reject namespace commits even
                // sequentially. Stream the copy with synchronous upload
                // completion instead; independent content verification remains.
                flags += ["--disable", "Copy"]
            }
            return [command, "--immutable"] + flags + global + ["--", address, try profile.address(destination)]
        default: throw CloudConnection.failure("cloud_invalid")
        }
    }
}

struct ICloudBackendPathProof: Codable, Equatable {
    static let rootID = "FOLDER::com.apple.CloudDocs::root"
    let version: Int
    let namespace: String
    let components: [String]
    let itemID: String
    let parentID: String?
    let directory: Bool
    let etag: String?

    private static func validText(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= limit && value.utf8.allSatisfy { $0 >= 32 && $0 != 127 }
    }
    private static func validName(_ value: String) -> Bool {
        CloudConnection.validName(value) && validText(value, limit: 4096) && !value.contains("\\")
    }
    static func validPath(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        return value.isEmpty || (value.utf8.count <= 4096 && parts.count <= 100 && parts.allSatisfy { validName(String($0)) })
    }
    static func validID(_ value: String, directory: Bool? = nil) -> Bool {
        let folder = "FOLDER::com.apple.CloudDocs::", file = "FILE::com.apple.CloudDocs::"
        guard validText(value, limit: 1024), !value.contains("#") else { return false }
        return (directory != false && value.hasPrefix(folder) && value != folder) ||
               (directory != true && value.hasPrefix(file) && value != file)
    }
    static func validRevision(_ value: String) -> Bool { validText(value, limit: 1024) }
    private static func sameName(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")) == .orderedSame
    }
    static func resolve(profile: CloudConnection, path: String, configurationIdentity: String, entry: Bool,
                        read: ([String], Int) throws -> Data) throws -> CloudStorageRoot {
        let arguments = try RcloneCommandPlan.arguments(profile: profile, operation: "icloud-path-proof", path: path)
        guard let fullPath = arguments.last else { throw CloudConnection.failure("cloud_invalid") }
        func pathProof() throws -> Self {
            try decode(read(arguments, 64 * 1024), requestedPath: fullPath)
        }
        let proof = try pathProof()
        if !fullPath.isEmpty {
            var unrooted = profile
            unrooted.root = ""
            let parent = fullPath.split(separator: "/").dropLast().joined(separator: "/")
            let listing = try RcloneCommandPlan.arguments(profile: unrooted, operation: "list", path: parent)
            try proof.validateListing(read(listing, 32 * 1024 * 1024))
            guard try pathProof() == proof else { throw CloudConnection.failure("cloud_changed") }
        }
        return try proof.storageRoot(configurationIdentity: configurationIdentity, entry: entry)
    }
    static func decode(_ data: Data, requestedPath: String) throws -> Self {
        guard data.count <= 64 * 1024, let proof = try? JSONDecoder().decode(Self.self, from: data) else {
            throw CloudConnection.failure("cloud_invalid_listing")
        }
        try proof.validate(requestedPath: requestedPath)
        return proof
    }
    func validate(requestedPath: String) throws {
        guard Self.validPath(requestedPath), version == 1,
              namespace.range(of: #"\Aicloud:[a-f0-9]{64}\z"#, options: .regularExpression) != nil,
              Self.validID(itemID, directory: directory) else { throw CloudConnection.failure("cloud_invalid_listing") }
        let requested = requestedPath.split(separator: "/").map(String.init)
        guard requested.count == components.count,
              zip(requested, components).allSatisfy({ Self.validName($1) && Self.sameName($0, $1) }),
              requested.isEmpty ? (itemID == Self.rootID && parentID == nil && etag == nil) :
                (itemID != Self.rootID && parentID != itemID && etag.map(Self.validRevision) == true &&
                 parentID.map { Self.validID($0, directory: true) && ($0 == Self.rootID) == (requested.count == 1) } == true)
        else { throw CloudConnection.failure("cloud_invalid_listing") }
    }
    func validateListing(_ data: Data) throws {
        guard let name = components.last, let etag, data.count <= 32 * 1024 * 1024 else {
            throw CloudConnection.failure("cloud_invalid_listing")
        }
        let candidates = try JSONDecoder().decode([RcloneListingItem].self, from: data)
        guard candidates.count <= 100_000 else { throw CloudConnection.failure("cloud_limit") }
        let matches = candidates.filter { Self.sameName($0.Name, name) }
        guard matches.count == 1, let item = matches.first else { throw CloudConnection.failure("cloud_changed") }
        try item.validate()
        guard item.Path == item.Name, item.IsDir == directory,
              directory ? item.ID == itemID + "#" + etag : (item.ID == itemID && item.Metadata?.iCloudETag == etag) else {
            throw CloudConnection.failure("cloud_changed")
        }
    }
    func storageRoot(configurationIdentity: String, entry: Bool) throws -> CloudStorageRoot {
        guard directory || entry else { throw CloudConnection.failure("cloud_invalid_listing") }
        var root = CloudStorageRoot(configurationIdentity: configurationIdentity, namespace: namespace, components: components)
        if directory { root.directoryProviderID = itemID }
        if entry, let parentID {
            root.entryExists = true
            root.entryProviderID = itemID
            root.entryParentProviderID = parentID
            root.entryIsDirectory = directory
            root.entryRevision = etag
        }
        try root.validate()
        return root
    }
}

struct ICloudBackendTreeProof: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let path: String
        let itemID: String
        let parentID: String
        let directory: Bool
        let etag: String
    }
    struct Bound: Codable, Equatable {
        let configurationIdentity: String
        let tree: ICloudBackendTreeProof
    }
    static let maximumOutput = 16 * 1024 * 1024
    let version: Int
    let root: ICloudBackendPathProof
    let entries: [Entry]

    static func resolve(profile: CloudConnection, path: String, configurationIdentity: String,
                        read: ([String], Int) throws -> Data) throws -> Bound {
        let command = try RcloneCommandPlan.arguments(profile: profile, operation: "icloud-tree-proof", path: path)
        guard let fullPath = command.last else { throw CloudConnection.failure("cloud_invalid") }
        let tree = try decode(read(command, maximumOutput), requestedPath: fullPath)
        var unrooted = profile
        unrooted.root = ""
        let parent = fullPath.split(separator: "/").dropLast().joined(separator: "/")
        let listing = try RcloneCommandPlan.arguments(profile: unrooted, operation: "list", path: parent)
        try tree.root.validateListing(read(listing, 32 * 1024 * 1024))
        return Bound(configurationIdentity: configurationIdentity, tree: tree)
    }

    static func decode(_ data: Data, requestedPath: String) throws -> Self {
        guard data.count <= maximumOutput, let proof = try? JSONDecoder().decode(Self.self, from: data) else {
            throw CloudConnection.failure("cloud_invalid_listing")
        }
        try proof.validate(requestedPath: requestedPath)
        return proof
    }

    func validate(requestedPath: String) throws {
        try root.validate(requestedPath: requestedPath)
        guard version == 1, root.directory, let rootParent = root.parentID,
              entries.count <= 100_000 else { throw CloudConnection.failure("cloud_invalid_listing") }
        let prefix = root.components.joined(separator: "/") + "/"
        var ids = Set([ICloudBackendPathProof.rootID, root.itemID, rootParent])
        var paths = Set<String>()
        var directories = ["": root.itemID]
        let locale = Locale(identifier: "en_US_POSIX")
        for entry in entries {
            try Task.checkCancellation()
            guard !entry.path.isEmpty, ICloudBackendPathProof.validPath(prefix + entry.path),
                  ICloudBackendPathProof.validID(entry.itemID, directory: entry.directory),
                  ICloudBackendPathProof.validRevision(entry.etag), ids.insert(entry.itemID).inserted,
                  paths.insert(entry.path.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: locale)).inserted else {
                throw CloudConnection.failure("cloud_invalid_listing")
            }
            if entry.directory { directories[entry.path] = entry.itemID }
        }
        for entry in entries {
            try Task.checkCancellation()
            let parent = entry.path.split(separator: "/").dropLast().joined(separator: "/")
            guard directories[parent] == entry.parentID else { throw CloudConnection.failure("cloud_invalid_listing") }
        }
    }
}

struct RcloneListingItem: Decodable {
    struct ProviderMetadata: Decodable {
        let iCloudETag: String?
        enum CodingKeys: String, CodingKey { case iCloudETag = "icloud-etag" }
    }

    let Name: String
    let Path: String
    let Size: Int64
    let IsDir: Bool
    let ModTime: String?
    let ID: String?
    let Hashes: [String: String]?
    let Metadata: ProviderMetadata?
    func validate(root: Bool = false) throws {
        guard (root && Name.isEmpty) || CloudConnection.validName(Name),
              CloudConnection.validRelative(Path), Size >= -1 else { throw CloudConnection.failure("cloud_invalid_listing") }
    }
    func listingVersion(includeICloudRevision: Bool = false) throws -> String {
        var facts = [Name, String(IsDir), String(Size), ModTime ?? "", ID ?? ""] +
            (Hashes ?? [:]).sorted { $0.key < $1.key }.map { $0.key + ":" + $0.value }
        if includeICloudRevision, !IsDir, let revision = Metadata?.iCloudETag {
            guard ID?.isEmpty == false, !revision.isEmpty, revision.utf8.count <= 1024,
                  revision.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }) else {
                throw CloudConnection.failure("cloud_invalid_listing")
            }
            facts.append(contentsOf: ["icloud-etag", revision])
        }
        return Data(SHA256.hash(data: try JSONEncoder().encode(facts))).base64EncodedString()
    }
}

/// A backend export name is not necessarily a provider filename (for example
/// Google documents). Bind the backend's view to the actual API parent/object
/// before its path can become a queue reservation.
enum GoogleEntryBackendProof {
    static func validate(_ proof: CloudStorageRoot, path: String, parent: Data, listing: Data) throws {
        try proof.validate()
        guard CloudConnection.validRelative(path), !path.isEmpty, let exists = proof.entryExists,
              parent.count <= 1024 * 1024, listing.count <= 32 * 1024 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
        let directory = try JSONDecoder().decode(RcloneListingItem.self, from: parent)
        try directory.validate(root: true)
        // lsjson --stat creates an ID-less virtual directory for the opened
        // backend root. Its identity comes from the pinned configuration and
        // the API-resolved complete parent path, not this synthesized item.
        // A real returned directory ID must still match; arbitrary missing
        // directory metadata is not accepted as a virtual root.
        let virtualRoot = directory.ID == nil && directory.Name.isEmpty && directory.Path.isEmpty && directory.Size == -1
        guard directory.IsDir, directory.ID == proof.entryParentProviderID || virtualRoot else { throw CloudConnection.failure("cloud_changed") }
        let entries = try JSONDecoder().decode([RcloneListingItem].self, from: listing)
        guard entries.count <= 100_000 else { throw CloudConnection.failure("cloud_limit") }
        for item in entries {
            try item.validate()
            guard item.Path == item.Name else { throw CloudConnection.failure("cloud_invalid_listing") }
        }
        let name = String(path.split(separator: "/").last!)
        let matches = entries.filter { OneDriveStorageResolver.nameKey($0.Name) == OneDriveStorageResolver.nameKey(name) }
        if exists {
            guard matches.count == 1, let item = matches.first, item.Name == name,
                  item.ID == proof.entryProviderID, item.IsDir == proof.entryIsDirectory else { throw CloudConnection.failure("cloud_changed") }
        } else {
            guard matches.isEmpty else { throw CloudConnection.failure("cloud_changed") }
        }
    }
}

enum DropboxEntryBackendProof {
    static func validate(_ proof: CloudStorageRoot, path: String, parent: Data, listing: Data) throws {
        try proof.validate()
        guard proof.namespace.hasPrefix("dropbox:") else { throw CloudConnection.failure("cloud_invalid") }
        guard CloudConnection.validRelative(path), !path.isEmpty, let exists = proof.entryExists,
              parent.count <= 1024 * 1024, listing.count <= 32 * 1024 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
        let directory = try JSONDecoder().decode(RcloneListingItem.self, from: parent)
        try directory.validate(root: true)
        // lsjson --stat creates an ID-less virtual directory for the opened
        // backend root. Its identity comes from the pinned configuration and
        // the API-resolved complete parent path, not this synthesized item.
        // A real returned directory ID must still match; arbitrary missing
        // directory metadata is not accepted as a virtual root.
        let virtualRoot = directory.ID == nil && directory.Name.isEmpty && directory.Path.isEmpty && directory.Size == -1
        guard directory.IsDir, directory.ID == proof.entryParentProviderID || virtualRoot else { throw CloudConnection.failure("cloud_changed") }
        let entries = try JSONDecoder().decode([RcloneListingItem].self, from: listing)
        guard entries.count <= 100_000 else { throw CloudConnection.failure("cloud_limit") }
        for item in entries {
            try item.validate()
            guard item.Path == item.Name else { throw CloudConnection.failure("cloud_invalid_listing") }
        }
        let name = String(path.split(separator: "/").last!)
        let matches = entries.filter { OneDriveStorageResolver.nameKey($0.Name) == OneDriveStorageResolver.nameKey(name) }
        if exists {
            guard matches.count == 1, let item = matches.first, item.Name == proof.components.last,
                  item.ID == proof.entryProviderID, item.IsDir == proof.entryIsDirectory else { throw CloudConnection.failure("cloud_changed") }
        } else {
            guard matches.isEmpty else { throw CloudConnection.failure("cloud_changed") }
        }
    }
}

/// Rclone OneDrive IDs include their drive namespace. Never strip that prefix
/// and accidentally accept an item with the same local ID in another drive.
enum OneDriveEntryBackendProof {
    static func itemID(_ value: String?, proof: CloudStorageRoot) throws -> String {
        guard let value else { throw CloudConnection.failure("cloud_changed") }
        let parts = value.split(separator: "#", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, OneDriveStorageResolver.validID(parts[0]), OneDriveStorageResolver.validID(parts[1]),
              try OneDriveStorageResolver.makeRoot(configurationIdentity: proof.configurationIdentity,
                  driveID: parts[0], components: []).namespace == proof.namespace else { throw CloudConnection.failure("cloud_changed") }
        return parts[1]
    }
    static func validate(_ proof: CloudStorageRoot, path: String, parent: Data, listing: Data) throws {
        try proof.validate()
        guard proof.namespace.hasPrefix("onedrive:"), CloudConnection.validRelative(path), !path.isEmpty,
              let exists = proof.entryExists, let canonicalName = proof.components.last,
              parent.count <= 1024 * 1024, listing.count <= 32 * 1024 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
        let directory = try JSONDecoder().decode(RcloneListingItem.self, from: parent)
        try directory.validate(root: true)
        let virtualRoot = directory.ID == nil && directory.Name.isEmpty && directory.Path.isEmpty && directory.Size == -1
        guard directory.IsDir else { throw CloudConnection.failure("cloud_changed") }
        if !virtualRoot { guard try itemID(directory.ID, proof: proof) == proof.entryParentProviderID else { throw CloudConnection.failure("cloud_changed") } }
        let entries = try JSONDecoder().decode([RcloneListingItem].self, from: listing)
        guard entries.count <= 100_000 else { throw CloudConnection.failure("cloud_limit") }
        for item in entries {
            try item.validate()
            guard item.Path == item.Name else { throw CloudConnection.failure("cloud_invalid_listing") }
        }
        let name = String(path.split(separator: "/").last!)
        let matches = entries.filter { OneDriveStorageResolver.nameKey($0.Name) == OneDriveStorageResolver.nameKey(name) }
        if exists {
            guard matches.count == 1, let item = matches.first, item.Name == canonicalName,
                  try itemID(item.ID, proof: proof) == proof.entryProviderID,
                  item.IsDir == proof.entryIsDirectory else { throw CloudConnection.failure("cloud_changed") }
        } else { guard matches.isEmpty else { throw CloudConnection.failure("cloud_changed") } }
    }
}

struct RcloneRemoteInfo: Codable {
    let name: String
    let type: String
    let source: String
    let description: String?
}

struct CloudSetupQuestion: Codable {
    struct Field: Codable {
        struct Choice: Codable { let Value: String; let Help: String? }
        let Name: String
        let IsPassword: Bool?
        let Required: Bool?
        let DefaultStr: String?
        let Examples: [Choice]?
    }
    struct DriveSelection {
        let choices: [Field.Choice]
        let suggestedValue: String?
    }
    let State: String?
    let Option: Field?
    let Error: String?
    var complete: Bool { (State ?? "").isEmpty && (Error ?? "").isEmpty }
    func oneDriveSelection(kind: String, personalTitle: String) -> DriveSelection? {
        guard kind == "onedrive", Option?.Name == "config_driveid",
              let offered = Option?.Examples, !offered.isEmpty else { return nil }
        var personal: [Field.Choice] = [], business: [Field.Choice] = [], other: [Field.Choice] = []
        // rclone offers a provider ID and a display label of the form name (type).
        // A personal type alone does not distinguish the account's OneDrive
        // from other containers returned with the same type.
        for choice in offered {
            let label = choice.Help?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch label {
            case "onedrive (personal)":
                personal.append(.init(Value: choice.Value, Help: personalTitle))
            case "onedrive (business)": business.append(choice)
            default: other.append(choice)
            }
        }
        let preferred = personal.isEmpty ? business : personal
        let preferredIDs = Set(preferred.map(\.Value))
        let suggested: String? = preferredIDs.count == 1
            ? preferredIDs.first.flatMap { OneDriveStorageResolver.validID($0) ? $0 : nil }
            : nil
        var seen = Set<String>()
        let ordered = (personal + business + other).filter {
            OneDriveStorageResolver.validID($0.Value) && seen.insert($0.Value).inserted
        }
        func label(_ choice: Field.Choice) -> String {
            let help = choice.Help?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return help.isEmpty ? choice.Value : help
        }
        func suffix(_ choice: Field.Choice) -> String { String(choice.Value.suffix(8)) }
        let groups = Dictionary(grouping: ordered) { OneDriveStorageResolver.nameKey(label($0)) }
        let choices = ordered.map { choice -> Field.Choice in
            let title = label(choice)
            guard let group = groups[OneDriveStorageResolver.nameKey(title)], group.count > 1 else { return choice }
            let sameSuffix = group.filter { suffix($0).lowercased() == suffix(choice).lowercased() }
            let number = sameSuffix.count > 1 ? sameSuffix.firstIndex { $0.Value == choice.Value }.map { " (\($0 + 1))" } : nil
            return .init(Value: choice.Value, Help: title + " — …" + suffix(choice) + (number ?? ""))
        }
        return DriveSelection(choices: choices, suggestedValue: suggested)
    }
    var isSensitiveAnswer: Bool {
        guard let option = Option else { return false }
        let name = option.Name.lowercased()
        return option.IsPassword == true || ["token", "secret", "pass", "2fa"].contains(where: name.contains)
    }
    func obscuresPassword(kind: String) -> Bool {
        Option?.IsPassword == true || (kind == "iclouddrive" && Option?.Name == "password")
    }
    func isICloudPhoneSelection(kind: String) -> Bool {
        kind == "iclouddrive" && State == "2fa_sms_select" && Option?.Name == "config_2fa_phone"
    }
    func initialChoiceValue(kind: String, choices: [Field.Choice]) -> String {
        // Selecting a trusted number sends a code. Never silently choose one.
        if isICloudPhoneSelection(kind: kind) { return "" }
        if kind == "drive", Option?.Name == "config_shared_client_id" {
            return choices.first { $0.Value == "true" }?.Value ?? ""
        }
        return choices.first?.Value ?? ""
    }
    func acceptsICloudPhoneSelection(_ value: String) -> Bool {
        !value.isEmpty && Option?.Examples?.contains { $0.Value == value } == true
    }
    func supportsICloudSMS(kind: String) -> Bool {
        guard kind == "iclouddrive", let state = State else { return false }
        switch Option?.Name {
        case "config_2fa": return state == "2fa_do"
        case "config_2fa_sms":
            return state.range(of: #"\A2fa_sms_[0-9]+_(sms|voice)\z"#, options: .regularExpression) != nil
        default: return false
        }
    }
    func startsICloudSMSCooldown(kind: String, replacing previous: Self?) -> Bool {
        Option?.Name == "config_2fa_sms" && Error?.isEmpty != false && supportsICloudSMS(kind: kind) &&
            (previous?.Option?.Name != Option?.Name || previous?.State != State)
    }
    func hasRetryQuestion(kind: String) -> Bool {
        guard kind == "iclouddrive", Error?.isEmpty == false, let state = State, !state.isEmpty else { return false }
        switch Option?.Name {
        case "apple_id", "password": return state.hasPrefix("*all-set,")
        case "config_2fa_phone": return state == "2fa_sms_select"
        default: return supportsICloudSMS(kind: kind)
        }
    }
    static func retryRejectedICloudCode(kind: String, state: String?, detail: String) -> Self? {
        guard kind == "iclouddrive", let state else { return nil }
        let field = state == "2fa_do" ? "config_2fa" : "config_2fa_sms"
        let retry = Self(State: state,
            Option: Field(Name: field, IsPassword: false, Required: true, DefaultStr: nil, Examples: nil),
            Error: "cloud_setup_answer_rejected")
        guard retry.supportsICloudSMS(kind: kind) else { return nil }
        let diagnostic = detail.prefix(16384).lowercased()
        let endpoint = field == "config_2fa" ? "validate2facode failed:" : "validatesmscode:"
        guard let endpointRange = diagnostic.range(of: endpoint) else { return nil }
        let response = diagnostic[endpointRange.upperBound...].trimmingCharacters(in: .whitespaces)
        // Only the verification endpoint can reject this input. Trust, session
        // recovery and throttling errors must still leave the previous path intact.
        guard !["session expired", "expired session", "invalid session", "token expired",
                "too many", "rate limit", "try again later"].contains(where: response.contains) else { return nil }
        if response.range(of: #"\Ahttp(?: error| status)?[ :]+(?:400|401)\b"#, options: .regularExpression) != nil {
            return retry
        }
        let explicitRejection = #"\Ahttp(?: error| status)?[ :]+(?:403|409)\b[^\n]*(?:-21669\b|(?:incorrect|invalid) (?:verification|security) code)"#
        return response.range(of: explicitRejection, options: .regularExpression) != nil ? retry : nil
    }
    static func requiresNewLogin(kind: String, error: NSError) -> Bool {
        guard error.domain == "OpenCommander.Cloud", error.code == 1 else { return false }
        if ["cloud_login_incomplete", "cloud_session_expired"].contains(error.localizedDescription) { return true }
        if kind == "drive", error.localizedDescription == "cloud_google_login_expired" { return true }
        guard kind == "iclouddrive" else { return false }
        return ["cloud_icloud_verification", "cloud_icloud_web_access", "cloud_icloud_login_denied",
                "cloud_icloud_credentials_incorrect", "cloud_icloud_incomplete",
                "cloud_icloud_signin_failed"].contains(error.localizedDescription)
    }
    @MainActor static func verifyFirstListing(
        retryGoogleQuota: Bool,
        read: () async throws -> Void,
        waitForQuota: (TimeInterval) async throws -> Void
    ) async throws {
        do {
            try await read()
        } catch {
            let failure = error as NSError
            guard retryGoogleQuota, failure.domain == "OpenCommander.Cloud",
                  failure.localizedDescription == "cloud_google_quota",
                  CloudProviderErrors.hasProviderCooldown(failure),
                  let delay = CloudProviderErrors.cooldown(failure, minimum: 0),
                  delay > 0, delay <= 120 else { throw error }
            try Task.checkCancellation()
            try await waitForQuota(delay)
            try Task.checkCancellation()
            try await read()
        }
    }
    func automaticAnswer(kind: String, preferGoogleBrowser: Bool = false) -> String? {
        guard Error?.isEmpty != false, let option = Option else { return nil }
        switch option.Name {
        case "config_shared_client_id" where kind == "drive" && preferGoogleBrowser:
            guard State?.isEmpty == false,
                  option.Examples?.isEmpty != false || option.Examples?.contains(where: { $0.Value == "true" }) == true
            else { return nil }
            return "true"
        case "config_is_local", "config_refresh_token": return "true"
        case "config_change_team_drive" where kind == "drive": return "false"
        case "service" where kind == "iclouddrive": return "drive"
        case "config_advanced", "config_fs_advanced", "client_id", "client_secret", "region", "encoding",
             "root_folder_id", "team_drive", "chunk_size", "upload_cutoff", "list_chunk", "pacer_min_sleep", "pacer_burst", "use_trash":
            return option.DefaultStr ?? ""
        default: return nil
        }
    }
    static func decode(_ data: Data, kind: String) throws -> Self {
        guard data.count <= 256 * 1024 else { throw CloudConnection.failure("cloud_limit") }
        let question = try JSONDecoder().decode(Self.self, from: data)
        let retry = question.hasRetryQuestion(kind: kind)
        if let error = question.Error, !error.isEmpty {
            let failure = loginFailure(kind: kind, detail: error)
            // A pending Apple question can accompany an account failure or a
            // provider cooldown. Keep the question only for an input retry.
            if !retry || CloudProviderErrors.cooldown(failure) != nil ||
                ["cloud_icloud_credentials_incorrect", "cloud_icloud_web_access"].contains(failure.localizedDescription) ||
                CloudProviderErrors.classify(Data(error.utf8)).localizedDescription == "cloud_icloud_verification" {
                throw failure
            }
        }
        guard (question.State?.utf8.count ?? 0) <= 8192,
            question.State?.contains("\0") != true,
            question.complete || question.Option != nil else { throw CloudConnection.failure("cloud_login_incomplete") }
        if let option = question.Option {
            guard option.Name.range(of: #"^[A-Za-z0-9_]{1,100}$"#, options: .regularExpression) != nil,
                (option.DefaultStr?.utf8.count ?? 0) <= 16384, (option.Examples?.count ?? 0) <= 1000,
                option.Examples?.allSatisfy({ $0.Value.utf8.count <= 8192 && ($0.Help?.utf8.count ?? 0) <= 4096 }) != false else {
                throw CloudConnection.failure("cloud_limit")
            }
            if question.isICloudPhoneSelection(kind: kind), option.Examples?.isEmpty != false {
                throw CloudConnection.failure("cloud_login_incomplete")
            }
        }
        if retry {
            return .init(State: question.State, Option: question.Option, Error: "cloud_setup_answer_rejected")
        }
        return question
    }
    static func browserURL(_ data: Data) -> URL? {
        let text = String(decoding: data.prefix(16384), as: UTF8.self)
        guard let range = text.range(of: #"http://127\.0\.0\.1:53682/auth\?state=[A-Za-z0-9_-]{22}(?=\s|$)"#, options: .regularExpression) else { return nil }
        return URL(string: String(text[range]))
    }
    private static let oauthCallbackResult = try! NSRegularExpression(
        pattern: #"(?m)^description:[ \t]*no code returned by remote server:[ \t]*(access_denied|expired_token)(?=:[ \t]|[ \t]*\r?$)"#)
    static func loginFailure(kind: String, detail: String) -> NSError {
        let value = detail.prefix(16384).lowercased()
        if ["drive", "dropbox", "onedrive", "pcloud"].contains(kind) {
            // rclone's callback error carries the browser's reason separately
            // from arbitrary error descriptions that can include credentials.
            let object = (try? JSONSerialization.jsonObject(with: Data(value.utf8))) as? [String: Any]
            let callback = oauthCallbackResult.firstMatch(in: value, range: NSRange(value.startIndex..., in: value))
                .flatMap { Range($0.range(at: 1), in: value) }.map { String(value[$0]) }
            switch callback ?? (object?["error"] as? String) ?? value.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "access_denied": return CloudConnection.failure("cloud_oauth_denied")
            case "expired_token": return CloudConnection.failure("cloud_setup_expired")
            default: break
            }
        }
        let classified = CloudProviderErrors.classify(Data(value.utf8))
        let temporary = CloudProviderErrors.cooldown(classified) != nil
        if kind == "drive" {
            // Never display raw backend replies: they can contain credentials.
            // Authentication takes precedence over an incidental quota mention.
            if classified.localizedDescription == "cloud_login_incomplete" {
                return CloudConnection.failure("cloud_google_login_expired")
            }
            if value.contains("shared") && ["retired", "quota", "ratelimit", "rate limit"].contains(where: value.contains) {
                return CloudConnection.failure("cloud_google_shared_unavailable")
            }
            if ["quota", "ratelimit", "rate limit"].contains(where: value.contains) { return CloudConnection.failure("cloud_rate_limited") }
        }
        if kind == "iclouddrive" {
            if value.contains("apple id or password was incorrect") || value.contains("apple account or password was incorrect") ||
                value.contains("incorrect password") || value.contains("invalid username/password") ||
                value.range(of: #"(?:error.?code|errcode|code)[\"':=\s]+-20101\b"#, options: .regularExpression) != nil {
                return CloudConnection.failure("cloud_icloud_credentials_incorrect")
            }
            if ["cloud_icloud_web_access", "cloud_icloud_verification"].contains(classified.localizedDescription) {
                return classified
            }
            if temporary { return classified }
            if value.contains("requestpcs:") { return CloudConnection.failure("cloud_icloud_web_access") }
            if value.contains("verification") || value.contains("2fa") || value.contains("security code") || value.contains("trusted device") {
                return CloudConnection.failure("cloud_icloud_verification")
            }
            if classified.localizedDescription == "cloud_login_incomplete" { return CloudConnection.failure("cloud_icloud_login_denied") }
            return CloudConnection.failure("cloud_icloud_signin_failed")
        }
        return temporary ? classified : CloudConnection.failure("cloud_login_incomplete")
    }
}

/// Inspect only the explicitly chosen section. Never expose credential values
/// through errors, preferences, History or diagnostics.
enum CloudConfigurationValidator {
    /// Use the same filesystem spelling as POSIX open/lstat. Catalyst's URL
    /// symlink resolver can rewrite an existing /private/tmp to /tmp; comparing
    /// that URL with a correctly canonical private directory falsely refuses it.
    /// Missing descendants are allowed for readonly preview, but every existing
    /// ancestor must already have its physical spelling (no symlink aliases).
    static func hasPhysicalSpelling(_ url: URL) -> Bool {
        var probe = url.path
        var info = stat()
        while lstat(probe, &info) != 0 {
            guard errno == ENOENT, probe != "/" else { return false }
            probe = (probe as NSString).deletingLastPathComponent
        }
        guard let physical = realpath(probe, nil) else { return false }
        defer { free(physical) }
        // Foundation's public temporary-directory API itself returns /var,
        // while POSIX returns /private/var. Accept only these fixed macOS
        // system aliases, never arbitrary user-created symlink components.
        let expected = (probe == "/var" || probe.hasPrefix("/var/") ||
                        probe == "/tmp" || probe.hasPrefix("/tmp/")) ? "/private" + probe : probe
        return String(cString: physical) == expected
    }

    static func identity(_ profile: CloudConnection) throws -> String {
        let data = try readPrivateConfiguration(profile)
        try validate(data, profile: profile)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func readPrivateConfiguration(_ profile: CloudConnection) throws -> Data {
        try profile.validate()
        let descriptor = open(profile.configPath, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CloudConnection.failure("cloud_config_private") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var initial = stat(), final = stat()
        guard fstat(descriptor, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG,
            initial.st_uid == geteuid(), initial.st_mode & 0o077 == 0,
            initial.st_size > 0, initial.st_size <= 1024 * 1024 else { throw CloudConnection.failure("cloud_config_private") }
        let data = try handle.read(upToCount: 1024 * 1024 + 1) ?? Data()
        guard data.count == initial.st_size, fstat(descriptor, &final) == 0,
            initial.st_dev == final.st_dev, initial.st_ino == final.st_ino,
            initial.st_size == final.st_size, initial.st_mtimespec.tv_sec == final.st_mtimespec.tv_sec,
            initial.st_mtimespec.tv_nsec == final.st_mtimespec.tv_nsec,
            initial.st_ctimespec.tv_sec == final.st_ctimespec.tv_sec,
            initial.st_ctimespec.tv_nsec == final.st_ctimespec.tv_nsec else { throw CloudConnection.failure("cloud_config_changed") }
        return data
    }
    static func selectedSection(_ data: Data, profile: CloudConnection) throws -> [String: String] {
        try profile.validate()
        guard data.count <= 1024 * 1024, let text = String(data: data, encoding: .utf8),
              !text.hasPrefix("RCLONE_ENCRYPT_V") else { throw CloudConnection.failure("cloud_config_unreadable") }
        var current: String?, selected: [String: String] = [:], sections = Set<String>()
        for raw in text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}")).split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, sections.insert(name).inserted, sections.count <= 1000 else {
                    throw CloudConnection.failure("cloud_config_unreadable")
                }
                current = name
            } else if current == profile.remote, let separator = line.firstIndex(of: "=") {
                let key = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty, selected[key] == nil else { throw CloudConnection.failure("cloud_config_unreadable") }
                selected[key] = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        guard selected["type"] == profile.kind else { throw CloudConnection.failure("cloud_config_changed") }
        return selected
    }

    static func validate(_ data: Data, profile: CloudConnection) throws {
        let selected = try selectedSection(data, profile: profile)
        func present(_ key: String) -> Bool { selected[key]?.isEmpty == false }
        if ["drive", "onedrive", "dropbox", "pcloud"].contains(profile.kind) {
            if profile.kind == "pcloud" {
                let host = selected["hostname"] ?? ""
                guard ["", "api.pcloud.com", "eapi.pcloud.com"].contains(host),
                      !present("auth_url"), !present("token_url"),
                      !present("username"), !present("password"),
                      ["", "false"].contains(selected["client_credentials"] ?? "") else {
                    throw CloudConnection.failure("cloud_invalid")
                }
            }
            guard let encoded = selected["token"], let json = encoded.data(using: .utf8),
                  let token = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
                  let access = token["access_token"] as? String, !access.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CloudConnection.failure("cloud_login_incomplete")
            }
            if profile.kind == "onedrive", !(present("drive_id") && present("drive_type")) {
                throw CloudConnection.failure("cloud_drive_incomplete")
            }
        } else if profile.kind == "iclouddrive" {
            guard selected["service"].map({ $0 == "drive" }) != false else {
                throw CloudConnection.failure("cloud_icloud_drive_required")
            }
            guard present("apple_id"), let password = selected["password"], obscured(password) else {
                throw CloudConnection.failure("cloud_icloud_incomplete")
            }
            guard present("trust_token"), present("cookies") else { throw CloudConnection.failure("cloud_icloud_verification") }
        }
    }
    static func obscured(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 64 * 1024,
              value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-=").contains($0) }) else { return false }
        var base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        return (Data(base64Encoded: base64)?.count ?? 0) >= 16
    }
}

enum CloudProviderErrors {
    private static let storageQuotaDiagnostic = try! NSRegularExpression(pattern: #"""
        (?x)
          \b (?: http (?: /[0-9.]+ )? (?: \s+status (?: \s+code )? )? | status (?: \s+code )? ) ["':=\s]+ 507 \b
        | \b http \s+ error \s+ 413 \b [^\r\n]*? \b returned \s+ body : \s* "? \{
          [^{}]*? \\? " (?: error_code | servererrorcode ) \\? " \s* : \s* \\? "quota_exceeded \\? "
        | "reason" \s* : \s* "storagequotaexceeded"
        | , \s* storagequotaexceeded \b
        | "\.tag" \s* : \s* "insufficient_space"
        | (?: ^ | : \s+ | "error_summary" \s* : \s* " ) path/ (?: reason/ )? insufficient_space (?= $ | [/\s"',}] )
        """#)

    private static let permissionDeniedDiagnostic = try! NSRegularExpression(pattern: #"""
        (?x)
          "reason" \s* : \s* "insufficientfilepermissions"
        | , \s* insufficientfilepermissions (?= $ | [\s"',}] )
        | "code" \s* : \s* "accessdenied"
        | "\.tag" \s* : \s* "no_write_permission"
        | (?: ^ | : \s+ | "error_summary" \s* : \s* " ) path/ (?: reason/ )? no_write_permission (?= $ | [/\s"',}] )
        """#)

    // Go's HTTP client can end a failed request with a reason phrase or EOF
    // without an HTTP status. Require the method and URL to distinguish it
    // from a file or folder called EOF.
    private static let transportFailureDiagnostic = try! NSRegularExpression(
        pattern: #"(?:^|:[ \t]+)(?:get|head|post|put|patch|delete|options) "https?://[^"\r\n]+": (?:bad gateway|service unavailable|gateway timeout|internal server error|(?:unexpected )?eof)[ \t]*$"#,
        options: [.anchorsMatchLines])

    static let sharingMayRemainKey = "OpenCommanderSharingMayRemain"
    private static let accessTokenRejectedKey = "OpenCommanderAccessTokenRejected"
    private static let refreshTokenRejection = try! NSRegularExpression(
        pattern: #"(?:^|:[ \t]+|"(?:error|error_summary|\.tag)"[ \t]*:[ \t]*)"?(?:invalid_grant|invalid_refresh_token|expired_refresh_token)(?=$|[/\s"',}])"#,
        options: [.anchorsMatchLines])

    // An authorization error from a file request can concern only the short-lived
    // access token. The refresh endpoint has to reject the grant to demand a login.
    static func savedSessionFailure(_ data: Data) -> NSError {
        let text = String(decoding: data.prefix(16 * 1024), as: UTF8.self).lowercased()
        let failure = CloudConnection.failure("cloud_session_expired")
        guard refreshTokenRejection.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil else {
            return failure
        }
        var info = failure.userInfo
        info[accessTokenRejectedKey] = true
        return NSError(domain: failure.domain, code: failure.code, userInfo: info)
    }

    static func rejectedAccessToken(_ error: Error) -> Bool {
        (error as NSError).userInfo[accessTokenRejectedKey] as? Bool == true
    }

    static func savedSessionRecovery(_ error: Error, renewable: Bool) -> Error {
        guard renewable, rejectedAccessToken(error) else { return error }
        return temporary("cloud_temporarily_unavailable")
    }

    private static let httpStatus = try! NSRegularExpression(
        pattern: #"\b(?:http(?:/[0-9.]+)?(?:\s+status(?:\s+code)?)?|(?:status|error)(?:[ _-]?code)?)["':=\s]+(401|429|500|502|503|504)\b"#)
    private static let appleSessionRefusal = try! NSRegularExpression(
        pattern: #"""
            (?:^|:[ \t]+)validatesession failed:[ \t]+http (?:error[ \t]+)?421\b
            """# + "|" + #"""
            \bhttp error 421\b[^\r\n]*?\breturned body:\s*"?\{[^{}]*?\\?"reason\\?"\s*:\s*\\?"invalid global session\\?"
            """#,
        options: [.anchorsMatchLines])
    private static let dropboxAuthorization = try! NSRegularExpression(
        pattern: #"(?:^|:\s+|"(?:\.tag|error_summary)"\s*:\s*")(?:invalid_access_token|expired_access_token)(?:/\.*)?(?=$|[\s"',}])"#,
        options: [.anchorsMatchLines])
    // rclone prefixes object errors with the filename. Require a complete
    // diagnostic so a file named "Unauthorized report.txt" cannot sign out a pane.
    private static let unauthorizedDiagnostic = try! NSRegularExpression(
        pattern: #"(?:^|:[ \t]+|"(?:error|message|error_description)"[ \t]*:[ \t]*")(?:401[ \t]+)?unauthorized(?:[ \t]+access)?[.!]?(?=[ \t]*$|"[ \t]*[,}])"#,
        options: [.anchorsMatchLines])

    static func retryAfter(_ header: String?, now: Date = Date()) -> TimeInterval? {
        guard let header, header.utf8.count <= 128 else { return nil }
        let value = header.trimmingCharacters(in: .whitespaces)
        if let seconds = TimeInterval(value), seconds.isFinite, seconds >= 0 { return seconds }

        var calendar = Calendar(identifier: .gregorian)
        let zone = TimeZone(secondsFromGMT: 0)!
        calendar.timeZone = zone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = zone
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: value) { return max(0, date.timeIntervalSince(now)) }

        // HTTP recipients also accept the two historical date representations.
        // For a two-digit year, resolve dates over 50 years ahead to the past.
        formatter.dateFormat = "EEEE, dd-MMM-yy HH:mm:ss 'GMT'"
        formatter.twoDigitStartDate = calendar.date(byAdding: .year, value: -49, to: now)
        if let date = formatter.date(from: value), let limit = calendar.date(byAdding: .year, value: 50, to: now) {
            let resolved = date > limit ? calendar.date(byAdding: .year, value: -100, to: date) ?? date : date
            return max(0, resolved.timeIntervalSince(now))
        }
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
    }

    static func temporary(_ key: String, cooldown: TimeInterval? = nil) -> NSError {
        var info: [String: Any] = [NSLocalizedDescriptionKey: key]
        if let cooldown, cooldown.isFinite, cooldown >= 0 { info["retryAfter"] = cooldown }
        return NSError(domain: "OpenCommander.Cloud", code: 2, userInfo: info)
    }
    static func temporaryTransportFailure(_ error: Error) -> NSError? {
        let failure = error as NSError
        guard failure.domain == NSURLErrorDomain else { return nil }
        switch failure.code {
        case NSURLErrorTimedOut: return temporary("cloud_timeout")
        case NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorCannotConnectToHost,
             NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return temporary("cloud_temporarily_unavailable")
        default: return nil
        }
    }
    static func hasProviderCooldown(_ error: NSError) -> Bool {
        error.userInfo["retryAfter"] is TimeInterval
    }
    static func sharingFailure(_ error: Error, afterLaunch: Bool) -> NSError {
        let failure = error as NSError
        guard afterLaunch else { return failure }
        if failure.domain == "OpenCommander.Cloud",
           ["cloud_login_incomplete", "cloud_session_expired", "cloud_google_login_expired", "cloud_google_quota", "cloud_rate_limited",
            "cloud_share_permission_denied"].contains(failure.localizedDescription) {
            return failure
        }
        var info = failure.userInfo
        info[sharingMayRemainKey] = true
        return NSError(domain: failure.domain, code: failure.code, userInfo: info)
    }
    static func cooldown(_ error: Error, minimum: TimeInterval = 10) -> TimeInterval? {
        let value = error as NSError
        guard value.domain == "OpenCommander.Cloud", value.code == 2 else { return nil }
        let interval = value.userInfo["retryAfter"] as? TimeInterval ?? 10
        return interval.isFinite ? max(minimum, interval) : 10
    }
    static func classify(_ data: Data) -> NSError {
        let text = String(decoding: data.prefix(16 * 1024), as: UTF8.self).lowercased()
        let diagnosticRange = NSRange(text.startIndex..., in: text)
        // These backend diagnostics also occur when opening a saved iCloud
        // location. Preserve the account recovery action outside the wizard.
        if text.contains("trust token expired, please reauth") ||
            appleSessionRefusal.firstMatch(in: text, range: diagnosticRange) != nil {
            return CloudConnection.failure("cloud_icloud_verification")
        }
        let requestsWebAccess = text.contains("requestpcs(") || text.contains("requestpcs:")
        if text.contains("missing pcs cookies") ||
            (requestsWebAccess && ["missing x-apple-webauth-token cookie",
                "cookies still missing", "timed out waiting for device approval"].contains(where: text.contains)) {
            return CloudConnection.failure("cloud_icloud_web_access")
        }
        // Numbers in a path, endpoint or request ID aren't HTTP statuses.
        let statuses = httpStatus.matches(in: text, range: diagnosticRange).compactMap {
            Range($0.range(at: 1), in: text).map { text[$0] }
        }
        if statuses.contains("401") || dropboxAuthorization.firstMatch(in: text, range: diagnosticRange) != nil ||
            unauthorizedDiagnostic.firstMatch(in: text, range: diagnosticRange) != nil ||
            refreshTokenRejection.firstMatch(in: text, range: diagnosticRange) != nil ||
            ["invalid_grant", "token expired", "invalid credentials", "invalid session", "couldn't decrypt password"].contains(where: text.contains) {
            return CloudConnection.failure("cloud_login_incomplete")
        }
        // Destination storage is user-actionable, whereas request quota
        // belongs to the read retry and cache policy below.
        if storageQuotaDiagnostic.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            return POSIXError(.EDQUOT) as NSError
        }
        if permissionDeniedDiagnostic.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            return POSIXError(.EACCES) as NSError
        }
        if text.contains("defaultperminuteperproject") { return temporary("cloud_google_quota", cooldown: 60) }
        if statuses.contains("429") || ["ratelimitexceeded", "rate_limit_exceeded", "userratelimitexceeded", "quota exceeded", "too many requests", "too_many_write_operations", "too_many_requests"].contains(where: text.contains) {
            return temporary("cloud_rate_limited", cooldown: text.contains("too_many_") ? 15 : 10)
        }
        if statuses.contains(where: ["500", "502", "503", "504"].contains) ||
            transportFailureDiagnostic.firstMatch(in: text, range: diagnosticRange) != nil ||
            ["timeout", "timed out", "temporary failure", "connection reset", "connection refused", "network is unreachable", "no such host", "server error", "503 service", "502 bad gateway", "504 gateway", "500 internal"].contains(where: text.contains) {
            return temporary("cloud_temporarily_unavailable")
        }
        // Credential-bearing provider output is never included in this error.
        return CloudConnection.failure("cloud_request_failed")
    }
}
