import Foundation
import CryptoKit
import Darwin

/// Connection settings contain no passwords. Paths are absolute and never shell commands.
struct RemoteConnection: Codable, Equatable {
    var id = UUID().uuidString
    var name: String
    var scheme: String
    var host: String
    var port: Int
    var user: String
    var root: String
    var keyPath: String
    var trustedHostKeys: String? = nil
    var passwordAuthentication: Bool? = nil
    var tlsCAPath: String? = nil
    // Nil identifies a profile that predates the storage choice.
    var rememberPassword: Bool? = nil
    var usesPassword: Bool { scheme != "sftp" || passwordAuthentication == true }
    var passwordScope: String {
        [scheme, host.lowercased(), String(port), user].joined(separator: "\0")
    }
    var locationPath: String { "remote://" + id }
    var displayAddress: String { "\(scheme)://\(user)@\(host):\(port)\(root)" }
    static let defaultsKey = "remote_connections_v1"
    static func load() -> [RemoteConnection] {
        guard let data = UserDefaults.commander.data(forKey: defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }
    static func save(_ values: [Self]) throws {
        UserDefaults.commander.set(try JSONEncoder().encode(values), forKey: defaultsKey)
    }
    /// For shares opened by macOS. Leave the share path and authentication
    /// parameters intact so the system can handle the actual connection.
    static func desktopShareURL(_ input: String) -> URL? {
        let address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalidHostCharacters = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard let url = URL(string: address.contains("://") ? address : "smb://" + address),
              let scheme = url.scheme?.lowercased(), ["smb", "afp", "nfs"].contains(scheme),
              let host = url.host, !host.isEmpty, host.rangeOfCharacter(from: invalidHostCharacters) == nil,
              url.port.map({ (1...65535).contains($0) }) != false else { return nil }
        return url
    }

    /// The server form accepts a host, IP or URL. Credentials are collected
    /// in dedicated fields and never accepted as part of the stored address.
    static func serverAddress(_ input: String, scheme: String) -> URL? {
        var address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.contains("://") {
            if !address.hasPrefix("["), !address.contains("/"), address.filter({ $0 == ":" }).count > 1 {
                address = "[" + address + "]"
            }
            address = scheme + "://" + address
        }
        guard let components = URLComponents(string: address),
              components.scheme?.lowercased() == scheme,
              let host = components.host, !host.isEmpty,
              host.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              components.port.map({ (1...65535).contains($0) }) != false,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil else { return nil }
        return components.url
    }

    /// WebDAV uses HTTPS by default. Cleartext is restricted to local tests.
    /// Pass only a credential-free URL to the macOS mount tool.
    static func webDAVAddress(_ input: String) -> URL? {
        let address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, address.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let scheme = URLComponents(string: address)?.scheme?.lowercased()
        if scheme == "http" {
            guard let url = serverAddress(address, scheme: "http"),
                  let host = url.host?.lowercased(), ["127.0.0.1", "[::1]", "::1"].contains(host),
                  validPath(url.path.isEmpty ? "/" : url.path) else { return nil }
            return url
        }
        guard let url = serverAddress(address, scheme: "https"),
              validPath(url.path.isEmpty ? "/" : url.path) else { return nil }
        return url
    }

    static let webDAVMountPrefix = "OpenCommander-WebDAV-"

    static func matchesWebDAVMount(_ source: String, address: URL) -> Bool {
        guard let mounted = webDAVAddress(source), mounted.scheme == address.scheme,
              mounted.host?.lowercased() == address.host?.lowercased() else { return false }
        let defaultPort = address.scheme == "https" ? 443 : 80
        guard (mounted.port ?? defaultPort) == (address.port ?? defaultPort) else { return false }
        func directoryPath(_ url: URL) -> String {
            let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
            return path.hasSuffix("/") ? String(path.dropLast()) : path
        }
        return directoryPath(mounted).utf8.elementsEqual(directoryPath(address).utf8)
    }

    static func webDAVMountRequiresProviderTrash(_ source: String) -> Bool {
        guard let host = webDAVAddress(source)?.host?.lowercased() else { return true }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        return ["webdav.pcloud.com", "ewebdav.pcloud.com"].contains(name)
    }

    static func validWebDAVCredentials(user: String?, password: String?) -> Bool {
        if user == nil && password == nil { return true }
        guard let user, let password, !user.isEmpty, !password.isEmpty,
              user.utf8.count < 256, password.utf8.count < 256,
              user.rangeOfCharacter(from: .controlCharacters) == nil, !password.contains("\0") else { return false }
        return true
    }

    /// Identify the app's private two-component mount location lexically.
    static func webDAVMountParent(_ path: String) -> String? {
        let parts = path.split(separator: "/")
        let prefix = Array(parts.dropLast(2))
        guard path.hasPrefix("/"), prefix == ["private", "tmp"] || prefix == ["tmp"],
              parts.count == prefix.count + 2,
              let directory = parts.dropLast().last, directory.hasPrefix(webDAVMountPrefix),
              UUID(uuidString: String(directory.dropFirst(webDAVMountPrefix.count))) != nil,
              let name = parts.last, validName(String(name)) else { return nil }
        return "/private/tmp/" + directory
    }

    /// Kernel SMB sources have the form //user@host/share. Drop all user
    /// information before retaining or presenting mount metadata.
    static func smbMountSource(_ source: String) -> URL? {
        guard source.hasPrefix("//"),
              var components = URLComponents(string: "smb:" + source) else { return nil }
        components.user = nil
        components.password = nil
        guard let url = components.url else { return nil }
        return savedSMBLocationURL(url.absoluteString)
    }

    static func matchesSMBMount(_ mounted: URL, requested: URL) -> Bool {
        guard mounted.host?.lowercased() == requested.host?.lowercased(),
              (mounted.port ?? 445) == (requested.port ?? 445) else { return false }
        let share = requested.pathComponents.dropFirst().first
        return share == nil || mounted.pathComponents.dropFirst().first?.lowercased() == share?.lowercased()
    }

    static func matchesSavedSMBShareRoot(_ mounted: URL, requested: URL) -> Bool {
        guard let share = desktopSMBMount(requested), share.directory.isEmpty,
              share.root.pathComponents.count > 1 else { return false }
        return matchesSMBMount(mounted, requested: requested)
    }

    /// NetFS offers its share picker for a server URL without a share.
    /// For a named share, keep the requested folder relative to the mount.
    static func desktopSMBMount(_ url: URL) -> (root: URL, directory: [String])? {
        guard url.scheme?.lowercased() == "smb",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let encoded = components.percentEncodedPath.split(separator: "/")
        guard let share = encoded.first else {
            guard components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/" else { return nil }
            components.percentEncodedPath = ""
            return components.url.map { ($0, []) }
        }
        var directory: [String] = []
        for part in encoded {
            guard let name = part.removingPercentEncoding, name != ".", name != "..",
                  !name.contains("/"), !name.contains("\\"),
                  name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            directory.append(name)
        }
        components.percentEncodedPath = "/" + share
        guard let root = components.url else { return nil }
        return (root, Array(directory.dropFirst()))
    }

    static func savedSMBLocationURL(_ input: String) -> URL? {
        guard let url = desktopShareURL(input), let mount = desktopSMBMount(url),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil else { return nil }
        components.scheme = "smb"
        components.host = components.host?.lowercased()
        components.path = ([mount.root.path] + mount.directory).joined(separator: "/")
        return components.url
    }

    static func desktopSMBFailureMessageKey(_ status: Int32) -> String {
        switch status {
        case ETIMEDOUT: return "server_connection_timeout"
        case EAUTH: return "smb_auth_failed"
        case EACCES, EPERM: return "history_error_permission"
        default: return "server_connection_failed"
        }
    }

    func validate() throws {
        guard (1...65535).contains(port) else { throw Self.failure("remote_invalid_port") }
        guard !host.isEmpty, host.range(of: "^[A-Za-z0-9.:-]+$", options: .regularExpression) != nil,
              !host.hasPrefix("-") else { throw Self.failure("remote_invalid_host") }
        guard UUID(uuidString: id) != nil, ["ftp", "ftps", "sftp"].contains(scheme),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !user.isEmpty,
              user.range(of: "^[A-Za-z0-9_.@-]+$", options: .regularExpression) != nil,
              !user.hasPrefix("-"), Self.validPath(root),
              keyPath.isEmpty || Self.validPath(keyPath),
              tlsCAPath == nil || Self.validPath(tlsCAPath!) else { throw Self.failure("remote_invalid") }
    }
    /// Preflight on the transport worker, never on the UI thread. It neither
    /// modifies a private key nor reads special files or an unbounded payload.
    func validatePrivateKey() throws {
        guard scheme == "sftp", passwordAuthentication != true, !keyPath.isEmpty else { return }
        var before = stat()
        guard stat(keyPath, &before) == 0, before.st_mode & S_IFMT == S_IFREG else {
            throw Self.failure("remote_key_unreadable")
        }
        let fd = open(keyPath, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Self.failure("remote_key_unreadable") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw Self.failure("remote_key_unreadable")
        }
        if info.st_uid == geteuid(), info.st_mode & 0o077 != 0 { throw Self.failure("remote_key_permissions") }
        guard info.st_size > 0, info.st_size <= 1024 * 1024 else { throw Self.failure("remote_key_format") }
        var header = [UInt8](repeating: 0, count: 1024)
        let count = pread(fd, &header, header.count, 0)
        guard count > 0 else { throw Self.failure("remote_key_unreadable") }
        let lines = String(decoding: header.prefix(count), as: UTF8.self).components(separatedBy: .newlines)
        let supported = ["OPENSSH", "RSA", "DSA", "EC", "ENCRYPTED"].reduce(into: Set(["-----BEGIN PRIVATE KEY-----"])) {
            $0.insert("-----BEGIN \($1) PRIVATE KEY-----")
        }
        guard !lines.contains(where: { $0.hasPrefix("PuTTY-User-Key-File-") }),
              lines.contains(where: { supported.contains($0.trimmingCharacters(in: .whitespaces)) }) else {
            throw Self.failure("remote_key_format")
        }
    }
    static func transportFailure(scheme: String, status: Int32, diagnostic: Data = Data()) -> NSError {
        if scheme != "sftp" {
            if status == 67 { return failure("remote_auth_failed") }
            if [35, 58, 59, 60, 64, 77, 82, 83].contains(status) { return failure("remote_tls_failed") }
            return failure("remote_ftp_failed")
        }
        // Classify only a bounded private diagnostic. Never return its contents
        // (which may include server banners, names or paths) to UI or History.
        let text = String(decoding: diagnostic.prefix(8192), as: UTF8.self).lowercased()
        if text.contains("remote host identification has changed") { return failure("remote_host_key_changed") }
        if text.contains("host key verification failed") { return failure("remote_host_key_unverified") }
        if text.contains("permission denied (") || text.contains("authentication failed") { return failure("remote_auth_failed") }
        if text.contains("unprotected private key file") || text.contains("bad permissions") { return failure("remote_key_permissions") }
        if text.contains("load key \""), text.contains("invalid format") || text.contains("error in libcrypto") { return failure("remote_key_format") }
        return failure("remote_ssh_failed")
    }
    static func fingerprints(_ keys: String) throws -> String {
        var result: [String] = []
        for line in keys.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let parts = line.split(separator: " ")
            guard parts.count == 3, ["ssh-ed25519", "ecdsa-sha2-nistp256", "ssh-rsa"].contains(String(parts[1])),
                  let bytes = Data(base64Encoded: String(parts[2])), bytes.count > 16 else { throw failure("remote_invalid") }
            result.append(String(parts[1]) + " SHA256:" + Data(SHA256.hash(data: bytes)).base64EncodedString().replacingOccurrences(of: "=", with: ""))
        }
        guard !result.isEmpty else { throw failure("remote_ssh_failed") }
        return result.joined(separator: "\n")
    }
    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255 &&
        !name.contains(where: { $0 == "/" || $0 == "\\" || $0.asciiValue.map { $0 < 32 || $0 == 127 } == true })
    }
    static func validPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains(where: { $0 == "\\" || $0.asciiValue.map { $0 < 32 || $0 == 127 } == true }) &&
        !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
    }
    func contains(_ path: String) -> Bool {
        let base = root == "/" ? "/" : root.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return Self.validPath(path) && (root == "/" || path == "/" + base || path.hasPrefix("/" + base + "/"))
    }
    static func failure(_ key: String) -> NSError {
        NSError(domain: "OpenCommander.Remote", code: 1, userInfo: [NSLocalizedDescriptionKey: key])
    }
}

struct RemoteDirectoryItem: Codable, Sendable {
    var name: String
    var directory: Bool
    var size: Int64
    var modified: String
    var unsafe: Bool = false
    var fingerprint: String? = nil
    // Only a validated cloud name collision may coexist with unrelated writes.
    // Unknown/unsafe FTP entries still block destination checks entirely.
    var nameCollision: Bool? = nil
    var providerID: String? = nil
    var hasContentHash: Bool? = nil
    var providerRevision: String? = nil
    var version: String { fingerprint ?? "\(directory):\(size):\(modified)" }

    /// RFC 3659 MLSD avoids locale-dependent FTP LIST parsing. Never follow links.
    static func mlsd(_ listing: String) throws -> [Self] {
        var result: [Self] = []
        for raw in listing.components(separatedBy: "\n") {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            if line.isEmpty { continue }
            guard let separator = line.firstIndex(of: " ") else { throw RemoteConnection.failure("remote_listing") }
            let name = String(line[line.index(after: separator)...])
            var facts: [String: String] = [:]
            for pair in line[..<separator].split(separator: ";") {
                let parts = pair.split(separator: "=", maxSplits: 1)
                if parts.count == 2 { facts[String(parts[0]).lowercased()] = String(parts[1]) }
            }
            let type = facts["type"]?.lowercased()
            if type == "cdir" || type == "pdir" { continue }
            guard RemoteConnection.validName(name) else { throw RemoteConnection.failure("remote_listing") }
            result.append(Self(name: name, directory: type == "dir", size: Int64(facts["size"] ?? "0") ?? 0,
                               modified: facts["modify"] ?? "", unsafe: type != "dir" && type != "file"))
            guard result.count <= 100_000 else { throw RemoteConnection.failure("remote_limit") }
        }
        return result
    }

    static func sftp(_ listing: String) throws -> [Self] {
        let pattern = try NSRegularExpression(pattern: "^([d-][rwxStTs-]{9})\\s+[0-9?]+\\s+\\S+\\s+\\S+\\s+(\\d+)\\s+(\\S+\\s+\\d+\\s+\\S+)\\s(.+)$")
        var result: [Self] = []
        for line in listing.components(separatedBy: .newlines) where !line.isEmpty {
            if line.hasPrefix("sftp> ") || line.hasPrefix("total ") { continue }
            if line.hasPrefix("l") {
                // Preserve presence for collision checks, but never navigate or materialize links.
                result.append(Self(name: "", directory: false, size: 0, modified: "", unsafe: true)); continue
            }
            guard let match = pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else {
                throw RemoteConnection.failure("remote_listing")
            }
            func part(_ i: Int) -> String { String(line[Range(match.range(at: i), in: line)!]) }
            let raw = part(4), name = (raw as NSString).lastPathComponent
            if name == "." || name == ".." { continue }
            guard RemoteConnection.validName(name) else { throw RemoteConnection.failure("remote_listing") }
            result.append(Self(name: name, directory: part(1).hasPrefix("d"), size: Int64(part(2)) ?? 0, modified: part(3)))
            guard result.count <= 100_000 else { throw RemoteConnection.failure("remote_limit") }
        }
        return result
    }
}

enum RemoteContent {
    static func snapshotAsync(_ root: URL, hidden: Bool = true) async throws -> [String: String] {
        let worker = Task.detached { try snapshot(root, hidden: hidden) }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
    /// Content-only manifest, independent of local inode numbers or remote IDs.
    static func snapshot(_ root: URL, hidden: Bool = true) throws -> [String: String] {
        var result: [String: String] = [:]
        func visit(_ url: URL, relative: String, depth: Int) throws {
            try Task.checkCancellation()
            guard depth < 100, result.count < 100_000 else { throw RemoteConnection.failure("remote_limit") }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw RemoteConnection.failure("remote_unsupported_item") }
            if values.isDirectory == true {
                result[relative] = "directory"
                for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                    if !hidden && child.lastPathComponent.hasPrefix(".") { continue }
                    guard CloudConnection.validName(child.lastPathComponent) else { throw RemoteConnection.failure("remote_invalid") }
                    try visit(child, relative: relative.isEmpty ? child.lastPathComponent : relative + "/" + child.lastPathComponent, depth: depth + 1)
                }
            } else {
                guard values.isRegularFile == true else { throw RemoteConnection.failure("remote_unsupported_item") }
                let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
                var digest = SHA256()
                while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty { try Task.checkCancellation(); digest.update(data: data) }
                result[relative] = "sha256:" + Data(digest.finalize()).base64EncodedString()
            }
        }
        try visit(root, relative: "", depth: 0); return result
    }
}
