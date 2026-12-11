import Foundation
import Darwin
import Security

func check(_ value: Bool, _ message: String) {
    if !value { fatalError(message) }
}

private final class FixturePasswordKeychain: OneDriveTokenStore {
    var values: [String: String] = [:]
    var unavailable = false
    func read(clientID: String) throws -> String? {
        if unavailable { throw POSIXError(.EACCES) }
        return values[clientID]
    }
    func write(_ token: String?, clientID: String) throws {
        if unavailable { throw POSIXError(.EACCES) }
        values[clientID] = token
    }
}

/// Only used by the opt-in macOS runner. Each Security query explicitly
/// targets a disposable file keychain, never the user's default keychain.
private final class LockedPasswordFixture: OneDriveTokenStore {
    let keychain: SecKeychain
    private let service = "OpenCommander.LockedFixture." + UUID().uuidString
    private(set) var lastReadStatus: OSStatus = errSecSuccess
    private(set) var lastWriteStatus: OSStatus = errSecSuccess

    init(keychain: SecKeychain) { self.keychain = keychain }

    private func attributes(_ clientID: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: clientID]
    }

    func read(clientID: String) throws -> String? {
        var query = attributes(clientID)
        query[kSecMatchSearchList as String] = [keychain]
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        lastReadStatus = SecItemCopyMatching(query as CFDictionary, &value)
        if lastReadStatus == errSecItemNotFound { return nil }
        guard lastReadStatus == errSecSuccess, let data = value as? Data,
              let password = String(data: data, encoding: .utf8) else { throw POSIXError(.EACCES) }
        return password
    }

    func write(_ token: String?, clientID: String) throws {
        var query = attributes(clientID)
        if let token {
            query[kSecUseKeychain as String] = keychain
            query[kSecValueData as String] = Data(token.utf8)
            lastWriteStatus = SecItemAdd(query as CFDictionary, nil)
        } else {
            query[kSecMatchSearchList as String] = [keychain]
            lastWriteStatus = SecItemDelete(query as CFDictionary)
            if lastWriteStatus == errSecItemNotFound { return }
        }
        guard lastWriteStatus == errSecSuccess else { throw POSIXError(.EACCES) }
    }

    @MainActor static func run() async throws {
        func require(_ value: Bool, _ message: String) throws {
            guard value else { throw NSError(domain: "OpenCommander.LockedFixture", code: 1,
                                             userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        let directory = URL(fileURLWithPath: "/private/tmp/OpenCommander-LockedKeychain-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("fixture.keychain").path
        let protection = Data(UUID().uuidString.utf8)
        var temporary: SecKeychain?
        let created = protection.withUnsafeBytes {
            SecKeychainCreate(path, UInt32($0.count), $0.baseAddress, false, nil, &temporary)
        }
        guard created == errSecSuccess, let temporary else { throw POSIXError(.EIO) }
        defer { _ = SecKeychainDelete(temporary) }
        var interaction: DarwinBoolean = false
        try require(SecKeychainGetUserInteractionAllowed(&interaction) == errSecSuccess, "could not read process interaction mode")
        try require(SecKeychainSetUserInteractionAllowed(false) == errSecSuccess, "could not disable prompts in fixture process")
        defer { _ = SecKeychainSetUserInteractionAllowed(interaction.boolValue) }

        let fixture = LockedPasswordFixture(keychain: temporary)
        let store = RemotePasswordStore(keychain: fixture)
        let secret = UUID().uuidString
        var profile = RemoteConnection(name: "Locked fixture", scheme: "ftps", host: "127.0.0.1",
                                       port: 21, user: "fixture", root: "/", keyPath: "")
        try store.update(&profile, previous: nil, password: secret, remember: true)
        try require(try store.password(for: profile) == secret, "unlocked fixture baseline")
        try require(SecKeychainLock(temporary) == errSecSuccess, "only disposable keychain must lock")
        var status: SecKeychainStatus = 0
        try require(SecKeychainGetStatus(temporary, &status) == errSecSuccess && (status & UInt32(kSecUnlockStateStatus)) == 0, "fixture was not locked")
        var requests = 0
        let savedProfile = profile
        let client = RemoteFileClient(savedProfile, transport: { _, _, password, _, _, _, _, completion in
            requests += 1
            if password == "explicit own session retry" {
                completion(Data("[]".utf8), nil)
            } else {
                completion(nil, RemoteConnection.failure("remote_invalid"))
            }
        }, password: { try store.password(for: savedProfile) })
        do {
            _ = try await client.children()
            try require(false, "locked Keychain unexpectedly returned saved password")
        } catch {
            try require((error as NSError).localizedDescription == "remote_keychain_failed", "locked Keychain lost stable error")
        }
        let deniedStatuses = [errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled, errSecNotAvailable]
        try require(requests == 0 && deniedStatuses.contains(fixture.lastReadStatus),
                    "locked Keychain made \(requests) transport calls and returned read status \(fixture.lastReadStatus)")
        var other = RemoteConnection(name: "Locked save", scheme: "ftps", host: "127.0.0.1",
                                     port: 21, user: "fixture", root: "/", keyPath: "", rememberPassword: false)
        do {
            try store.update(&other, previous: nil, password: secret, remember: true)
            try require(false, "locked Keychain unexpectedly saved password")
        } catch {
            try require((error as NSError).localizedDescription == "remote_keychain_failed", "locked save lost stable error")
        }
        let fallback = try store.password(for: other)
        try require(other.rememberPassword == false && fallback == nil &&
                    deniedStatuses.contains(fixture.lastWriteStatus),
                    "locked save fell back or returned an unexpected OS status \(fixture.lastWriteStatus)")
        let readDenied = fixture.lastReadStatus, writeDenied = fixture.lastWriteStatus
        try store.setSessionPassword("explicit own session retry", for: savedProfile)
        _ = try await client.children()
        try require(requests == 1, "explicit password could not be used during lock")
        let unlocked = protection.withUnsafeBytes { SecKeychainUnlock(temporary, UInt32($0.count), $0.baseAddress, true) }
        try require(unlocked == errSecSuccess, "fixture unlock failed")
        try require(try RemotePasswordStore(keychain: fixture).password(for: savedProfile) == secret, "locked failure or session override changed saved credential")
        print("PASS actual locked disposable macOS Keychain: read \(readDenied), write \(writeDenied), no transport or implicit session fallback, explicit retry, original restored after unlock")
    }
}

@main struct RemoteTests {
    @MainActor static func main() async throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--webdav-fixture" {
            try await runWebDAVFixture(CommandLine.arguments[2])
            return
        }
        let shortcut = RemoteConnection.desktopShareURL("  files.example.invalid/Public/Übung 01  ")
        check(shortcut?.scheme == "smb" && shortcut?.host == "files.example.invalid" &&
              shortcut?.path == "/Public/Übung 01", "SMB shortcut lost its share or Unicode start folder")
        let ipv6 = RemoteConnection.desktopShareURL("smb://[::1]:445/Public/Foo%20Bar")
        check(ipv6?.host == "::1" && ipv6?.port == 445 && ipv6?.path == "/Public/Foo Bar",
              "SMB IPv6 address, port or escaped folder changed")
        let unicodeShare = shortcut.flatMap(RemoteConnection.desktopSMBMount)
        check(unicodeShare?.root.path == "/Public" && unicodeShare?.directory == ["Übung 01"],
              "SMB share root and Unicode start directory were not kept separate")
        let escapedShare = RemoteConnection.desktopShareURL("smb://user@[::1]:1445/Public%20Share/Foo%252FBar/Nested")
            .flatMap(RemoteConnection.desktopSMBMount)
        check(escapedShare?.root.host == "::1" && escapedShare?.root.port == 1445 &&
              escapedShare?.root.user == "user" && escapedShare?.root.path == "/Public Share" &&
              escapedShare?.directory == ["Foo%2FBar", "Nested"],
              "SMB mount URL or single-decoding start path changed")
        for (address, server) in [("192.168.0.22", "smb://192.168.0.22"), ("  nas.local  ", "smb://nas.local"),
                                  ("smb://nas.local/", "smb://nas.local"), ("[::1]:1445", "smb://[::1]:1445")] {
            let browse = RemoteConnection.desktopShareURL(address).flatMap(RemoteConnection.desktopSMBMount)
            check(browse?.root.absoluteString == server && browse?.directory.isEmpty == true,
                  "Server-only SMB address did not reach NetFS without a share")
        }
        for tail in ["//", "/Public/.", "/Public/%2e%2e", "/Public/Foo%2fBar", "/Public/Foo%5cBar", "/Public/%00"] {
            check(RemoteConnection.desktopShareURL("smb://host" + tail).flatMap(RemoteConnection.desktopSMBMount) == nil,
                  "Unsafe SMB path was treated as a mountable share")
        }
        check(RemoteConnection.savedSMBLocationURL("  NAS.local/  ")?.absoluteString == "smb://nas.local" &&
              RemoteConnection.savedSMBLocationURL("[::1]:1445")?.absoluteString == "smb://[::1]:1445" &&
              RemoteConnection.savedSMBLocationURL("192.168.0.22/Public/Übung")?.path == "/Public/Übung",
              "Saved SMB place lost host normalization, IPv6 or Unicode subfolder")
        let savedShare = RemoteConnection.savedSMBLocationURL("smb://nas.local/Public/Übung 01")
        check(savedShare == RemoteConnection.savedSMBLocationURL("smb://NAS.local/Public//%C3%9Cbung%2001/"),
              "Equivalent saved SMB locations did not get the same address")
        check(RemoteConnection.savedSMBLocationURL("smb://nas.local/Public/Foo%252FBar/")?.absoluteString ==
              "smb://nas.local/Public/Foo%252FBar",
              "Saved SMB folder with a literal percent-escape was decoded more than once")
        for address in ["smb://user@nas.local", "smb://user:secret@nas.local", "smb://nas.local/Public?x=y",
                        "smb://nas.local/Public#part", "smb://nas.local/Public/%2e%2e", "nfs://nas.local/Public"] {
            check(RemoteConnection.savedSMBLocationURL(address) == nil, "Unsafe or non-SMB saved network place accepted")
        }
        print("PASS saved SMB locations validate address and preserve the folder without saving authentication data")
        check(RemoteConnection.serverAddress("192.168.0.22", scheme: "smb")?.absoluteString == "smb://192.168.0.22" &&
              RemoteConnection.serverAddress("nas.local/Public/Übung", scheme: "smb")?.path == "/Public/Übung" &&
              RemoteConnection.serverAddress("sftp://files.example.invalid:2222/home/user", scheme: "sftp")?.port == 2222 &&
              RemoteConnection.serverAddress("2001:db8::1", scheme: "smb")?.absoluteString == "smb://[2001:db8::1]",
              "Server setup did not accept host-only, Unicode share, explicit port or bare IPv6")
        for address in ["smb://user:password@nas.local/Public", "ftp://nas.local/Public",
                        "smb://nas.local:65536/Public", "nas.local/Public?option=value"] {
            check(RemoteConnection.serverAddress(address, scheme: "smb") == nil,
                  "Server setup accepted credentials, a different protocol or an invalid port/query")
        }
        let mounted = RemoteConnection.smbMountSource("//user@NAS.local/Public%20Share")
        let shareSettings = RemoteConnection.savedSMBLocationURL("nas.local/Public%20Share/Folder")
        let anotherShare = RemoteConnection.savedSMBLocationURL("nas.local/Other")
        check(mounted?.absoluteString == "smb://nas.local/Public%20Share" &&
              mounted.flatMap { mounted in shareSettings.map { RemoteConnection.matchesSMBMount(mounted, requested: $0) } } == true &&
              mounted.flatMap { mounted in anotherShare.map { RemoteConnection.matchesSMBMount(mounted, requested: $0) } } == false,
              "SMB mount status retained credentials or matched a different share")
        let sameRoot = URL(string: "smb://NAS.local:445/public%20share")!
        let hostOnly = URL(string: "smb://nas.local")!
        let otherSMBPort = URL(string: "smb://nas.local:1445/Public%20Share")!
        check(RemoteConnection.matchesSavedSMBShareRoot(mounted!, requested: sameRoot) &&
              !RemoteConnection.matchesSavedSMBShareRoot(mounted!, requested: shareSettings!) &&
              !RemoteConnection.matchesSavedSMBShareRoot(mounted!, requested: hostOnly) &&
              !RemoteConnection.matchesSavedSMBShareRoot(mounted!, requested: otherSMBPort),
              "Mounted SMB grouping merged a saved subfolder, host picker or different server port")
        print("PASS mounted SMB and saved share root match without merging subfolders, host pickers or ports")
        print("PASS unified server addresses and credential-free SMB mount identification")
        check(RemoteConnection.webDAVAddress(" ewebdav.pcloud.com ")?.absoluteString == "https://ewebdav.pcloud.com" &&
              RemoteConnection.webDAVAddress("https://nas.local:5006/Übung")?.path == "/Übung" &&
              RemoteConnection.webDAVAddress("http://127.0.0.1:8080/dav")?.scheme == "http",
              "WebDAV setup rejected a host, HTTPS share or explicit loopback test address")
        for invalid in ["", "ftp://nas.local/dav", "http://nas.local/dav", "https://user:secret@nas.local/dav",
                        "https://nas.local/dav?token=test", "https://nas.local/dav#fragment",
                        "https://nas.local/%2e%2e", "https://nas.local/%00"] {
            check(RemoteConnection.webDAVAddress(invalid) == nil, "WebDAV accepted an unsafe address")
        }
        let mountParent = "/private/tmp/OpenCommander-WebDAV-\(UUID().uuidString)"
        let davShare = RemoteConnection.webDAVAddress("https://nas.local/dav/")!
        check(RemoteConnection.matchesWebDAVMount("https://NAS.local:443/dav", address: davShare) &&
              !RemoteConnection.matchesWebDAVMount("https://nas.local/dav/sub", address: davShare) &&
              !RemoteConnection.matchesWebDAVMount("https://nas.local:8443/dav", address: davShare) &&
              !RemoteConnection.matchesWebDAVMount("https://nas.local/Dav", address: davShare) &&
              !RemoteConnection.matchesWebDAVMount("https://nas.local/dav//", address: davShare),
              "WebDAV duplicate detection split an alias or merged another share")
        check(RemoteConnection.webDAVMountRequiresProviderTrash("https://ewebdav.pcloud.com/") &&
              RemoteConnection.webDAVMountRequiresProviderTrash("https://webdav.pcloud.com./Folder") &&
              RemoteConnection.webDAVMountRequiresProviderTrash("unresolved mount source") &&
              !RemoteConnection.webDAVMountRequiresProviderTrash("https://nas.local/dav"),
              "WebDAV trash protection did not distinguish generic and pCloud mounts")
        check(RemoteConnection.webDAVMountParent(mountParent + "/nas.local") == mountParent &&
              RemoteConnection.webDAVMountParent(String(mountParent.dropFirst("/private".count)) + "/nas.local") == mountParent &&
              RemoteConnection.webDAVMountParent(mountParent + "/nas.local/child") == nil &&
              RemoteConnection.webDAVMountParent("/tmp/OpenCommander-WebDAV-unmanaged/nas.local") == nil,
              "WebDAV mount recognition accepted a foreign or non-root location")
        print("PASS WebDAV URL policy and managed mount identity")
        check(RemoteConnection.desktopShareURL("afp://user@files.example.invalid/Public")?.user == "user" &&
              RemoteConnection.desktopShareURL("nfs://files.example.invalid/export")?.path == "/export",
              "Native AFP and NFS handoff routes changed")
        for invalid in ["", "smb://", "smb:///Public", "smb://%20/Public", "smb://host:99999/Public",
                        "smb://host:0/Public", "file:///tmp", "https://example.invalid/"] {
            check(RemoteConnection.desktopShareURL(invalid) == nil, "Malformed native share accepted")
        }
        print("PASS host-only SMB browsing, direct Unicode share and folder routing, IPv6, and native AFP/NFS handoff")
        let timeout = RemoteConnection.desktopSMBFailureMessageKey(ETIMEDOUT)
        let authentication = RemoteConnection.desktopSMBFailureMessageKey(EAUTH)
        check(timeout == "server_connection_timeout" &&
              authentication == "smb_auth_failed" &&
              RemoteConnection.desktopSMBFailureMessageKey(EACCES) == "history_error_permission" &&
              RemoteConnection.desktopSMBFailureMessageKey(ENOENT) == "server_connection_failed",
              "SMB timeout must be distinct from access and other mount errors")
        L10n.currentLanguage = "de"
        check(L10n.get(timeout).contains("Zeitlimit"), "SMB timeout missing its German translation")
        check(L10n.get(authentication).contains("Benutzernamen und Passwort"), "SMB authentication missing its German guidance")
        L10n.currentLanguage = "en"
        check(L10n.get(timeout).contains("ran out of time"), "SMB timeout missing its English translation")
        check(L10n.get(authentication).contains("username and password"), "SMB authentication missing its English guidance")
        print("PASS macOS SMB timeout, authentication and file access failures stay distinct with localized guidance")
        var profile = RemoteConnection(name: "QA", scheme: "ftp", host: "127.0.0.1", port: 21, user: "fixture", root: "/", keyPath: "")
        try profile.validate()
        check(profile.contains("/folder/file"), "absolute remote path")
        check(!profile.contains("/folder/../escape"), "traversal refused")
        profile.root = "/base"
        check(profile.contains("/base/a") && !profile.contains("/base2/a"), "path boundary")
        profile.host = "-oProxyCommand=evil"
        do { try profile.validate(); fatalError("option injection accepted") } catch { }
        let parsed = try RemoteDirectoryItem.mlsd("type=file;size=4;modify=20261008010101; Grüße x.txt\r\ntype=dir; Ordner\r\ntype=pdir; ..\r\n")
        check(parsed.count == 2 && parsed[0].name == "Grüße x.txt", "MLSD Unicode and spaces")
        let ssh = try RemoteDirectoryItem.sftp("sftp> ls -ln \"/\"\n-rw-r--r-- 1 1000 1000 4 Oct 8 12:00 /Grüße x.txt\ndrwxr-xr-x 2 1000 1000 0 Oct 8 12:00 /Ordner\n")
        check(ssh.count == 2 && ssh[0].name == "Grüße x.txt", "SFTP listing Unicode and spaces")
        print("PASS profiles, traversal/option rejection, MLSD and SFTP parsing")
        check(try CommanderOnlineTools.matches("Grüße.TXT", query: "grÜße.*", caseSensitive: false), "online Unicode/glob search")
        check(try !CommanderOnlineTools.matches("Grüße.TXT", query: "grüße.*", caseSensitive: true), "online match-case option")
        fflush(stdout)
        func expects(_ key: String, _ action: () throws -> Void) {
            do { try action(); fatalError("expected refusal: \(key)") }
            catch { check((error as NSError).domain == "OpenCommander.Remote" && (error as NSError).localizedDescription == key, "wrong specific refusal for \(key)") }
        }
        do {
            let files = FileManager.default
            let fixture = files.temporaryDirectory.appendingPathComponent("OpenCommander-RemoteSource-" + UUID().uuidString)
            try files.createDirectory(at: fixture, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: fixture) }
            let control = fixture.appendingPathComponent("regular.txt")
            let bytes = Data("owned source control".utf8)
            try bytes.write(to: control)
            let valid = try RemoteContent.snapshot(fixture)
            check(valid["regular.txt"]?.hasPrefix("sha256:") == true, "regular transfer sources must remain supported")
            let link = fixture.appendingPathComponent("link")
            try files.createSymbolicLink(at: link, withDestinationURL: control)
            expects("remote_unsupported_item") { _ = try RemoteContent.snapshot(fixture) }
            try files.removeItem(at: link)
            let fifo = fixture.appendingPathComponent("special")
            check(mkfifo(fifo.path, 0o600) == 0, "named pipe fixture creation failed")
            expects("remote_unsupported_item") { _ = try RemoteContent.snapshot(fixture) }
            check(try Data(contentsOf: control) == bytes, "source refusal modified the regular file")
            print("PASS symbolic links and special files are refused with a source-specific transfer error")
        }
        let keychain = FixturePasswordKeychain()
        let store = RemotePasswordStore(keychain: keychain)
        let secret = "own-synthetic-password"
        var credentials = RemoteConnection(name: "Session", scheme: "ftps", host: "127.0.0.1", port: 21, user: "fixture", root: "/", keyPath: "")
        try store.update(&credentials, previous: nil, password: secret, remember: false)
        check(try store.password(for: credentials) == secret && keychain.values.isEmpty, "session password escaped process memory")
        let restarted = RemotePasswordStore(keychain: keychain)
        check(try restarted.password(for: credentials) == nil, "session password survived new process store")
        let sessionProfile = credentials
        let sessionIdentity = try await RemoteFileClient(sessionProfile).accountIdentity()
        try store.update(&credentials, previous: sessionProfile, password: nil, remember: true)
        check(try restarted.password(for: credentials) == secret, "explicit Keychain selection did not persist")
        let savedIdentity = try await RemoteFileClient(credentials).accountIdentity()
        check(savedIdentity == sessionIdentity, "storage preference changed remote account identity")
        let profileJSON = try JSONEncoder().encode(credentials)
        check(!String(decoding: profileJSON, as: UTF8.self).contains(secret), "profile serialized password")
        var renamed = credentials; renamed.name = "Renamed"
        try store.update(&renamed, previous: credentials, password: nil, remember: nil)
        check(try restarted.password(for: renamed) == secret, "renaming lost password")
        var otherUser = credentials; otherUser.user = "other"
        check(try restarted.password(for: otherUser) == nil, "saved password sent to another user")
        var otherPort = credentials; otherPort.port += 1
        check(try restarted.password(for: otherPort) == nil, "saved password sent to another port")
        keychain.unavailable = true
        expects("remote_keychain_failed") { _ = try restarted.password(for: credentials) }
        check(try restarted.password(for: sessionProfile) == nil, "session-only profile consulted unavailable Keychain")
        try restarted.setSessionPassword("explicit retry", for: credentials)
        check(try restarted.password(for: credentials) == "explicit retry", "explicit session retry did not work with unavailable Keychain")
        var another = sessionProfile; another.id = UUID().uuidString
        expects("remote_keychain_failed") { try restarted.update(&another, previous: nil, password: secret, remember: true) }
        check(try restarted.password(for: another) == nil, "failed Keychain save fell back to a session secret")
        keychain.unavailable = false
        try store.update(&otherUser, previous: credentials, password: nil, remember: nil)
        check(try restarted.password(for: otherUser) == nil && keychain.values.isEmpty, "endpoint edit retained old stored password")
        var legacy = sessionProfile; legacy.rememberPassword = nil
        keychain.values["remote:" + legacy.id] = secret
        check(try store.password(for: legacy) == secret, "existing profile lost stored password")
        var migrated = legacy
        try store.update(&migrated, previous: legacy, password: nil, remember: true)
        check(try store.password(for: migrated) == secret && keychain.values["remote:" + legacy.id] == nil, "legacy credential did not migrate to a bound record")
        var downgraded = migrated
        try store.update(&downgraded, previous: migrated, password: nil, remember: false)
        let afterDowngradeRestart = RemotePasswordStore(keychain: keychain)
        check(try store.password(for: downgraded) == secret && keychain.values.isEmpty && afterDowngradeRestart.password(for: downgraded) == nil, "session conversion kept persistent storage")
        print("PASS session-only and optional Keychain storage, account binding, legacy compatibility, fail-closed Keychain errors")
        fflush(stdout)
        if ProcessInfo.processInfo.environment["OPENCOMMANDER_TEST_LOCKED_KEYCHAIN"] == "1" {
            try await LockedPasswordFixture.run()
        }
        var valid = RemoteConnection(name: "own-validation", scheme: "sftp", host: "127.0.0.1", port: 22, user: "fixture", root: "/", keyPath: "")
        for port in [-1, 0, 65536] {
            var bad = valid; bad.port = port
            expects("remote_invalid_port") { try bad.validate() }
        }
        for host in ["sftp://127.0.0.1", "host/path", "-oProxyCommand=bad", ""] {
            var bad = valid; bad.host = host
            expects("remote_invalid_host") { try bad.validate() }
        }
        let keyRoot = URL(fileURLWithPath: "/private/tmp/OpenCommander-KeyValidation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: keyRoot, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: keyRoot) }
        let keyFile = keyRoot.appendingPathComponent("own-key")
        func putKey(_ text: String) throws {
            try Data(text.utf8).write(to: keyFile)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile.path)
            valid.keyPath = keyFile.path
        }
        valid.keyPath = keyFile.path
        expects("remote_key_unreadable") { try valid.validatePrivateKey() }
        valid.keyPath = keyRoot.path
        expects("remote_key_unreadable") { try valid.validatePrivateKey() }
        let fifo = keyRoot.appendingPathComponent("own-fifo")
        check(mkfifo(fifo.path, 0o600) == 0, "own FIFO fixture")
        valid.keyPath = fifo.path
        expects("remote_key_unreadable") { try valid.validatePrivateKey() }
        for text in ["PuTTY-User-Key-File-2: ssh-rsa\n", "PuTTY-User-Key-File-3: ssh-ed25519\n", "ssh-rsa AAAA own-public-key\n", "not a private key\n", ""] {
            try putKey(text); expects("remote_key_format") { try valid.validatePrivateKey() }
        }
        for format in ["OPENSSH", "RSA", "DSA", "EC", "ENCRYPTED", ""] {
            let prefix = format.isEmpty ? "" : format + " "
            try putKey("-----BEGIN \(prefix)PRIVATE KEY-----\nonly-own-header-fixture\n")
            let before = try Data(contentsOf: keyFile)
            try valid.validatePrivateKey()
            check(try Data(contentsOf: keyFile) == before, "preflight rewrote private key")
        }
        let alias = keyRoot.appendingPathComponent("own-key-alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: keyFile)
        valid.keyPath = alias.path; try valid.validatePrivateKey()
        valid.keyPath = keyFile.path
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: keyFile.path)
        expects("remote_key_permissions") { try valid.validatePrivateKey() }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile.path)
        try Data(repeating: 65, count: 1024 * 1024 + 1).write(to: keyFile)
        expects("remote_key_format") { try valid.validatePrivateKey() }
        valid.passwordAuthentication = true
        valid.keyPath = keyRoot.appendingPathComponent("missing-ignored-key").path
        try valid.validatePrivateKey() // Password mode must not inspect an unused key.
        check(RemoteConnection.transportFailure(scheme: "ftp", status: 67).localizedDescription == "remote_auth_failed", "curl denied login")
        for code: Int32 in [35, 58, 59, 60, 64, 77, 82, 83] {
            check(RemoteConnection.transportFailure(scheme: "ftps", status: code).localizedDescription == "remote_tls_failed", "TLS error identity")
        }
        check(RemoteConnection.transportFailure(scheme: "ftp", status: 9).localizedDescription == "remote_ftp_failed", "path permission refusal is not a login failure")
        let privateDiagnostic = "private-name@private-host: Permission denied (publickey,password). private-path-marker"
        let denied = RemoteConnection.transportFailure(scheme: "sftp", status: 255, diagnostic: Data(privateDiagnostic.utf8))
        check(denied.localizedDescription == "remote_auth_failed", "SSH denied authentication")
        let changedHost = Data("WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!\nHost key verification failed.".utf8)
        check(RemoteConnection.transportFailure(scheme: "sftp", status: 255, diagnostic: changedHost).localizedDescription == "remote_host_key_changed", "SSH changed key must take precedence")
        let unverifiedHost = Data("Host key verification failed.".utf8)
        check(RemoteConnection.transportFailure(scheme: "sftp", status: 255, diagnostic: unverifiedHost).localizedDescription == "remote_host_key_unverified", "SSH unverified key hint")
        check(!String(decoding: try JSONEncoder().encode(HistoryFailure(denied)), as: UTF8.self).contains("private-"), "raw SSH diagnostic leaked to History")
        check(RemoteConnection.transportFailure(scheme: "sftp", status: 255, diagnostic: Data("Load key \"private-path\": invalid format".utf8)).localizedDescription == "remote_key_format", "SSH key format hint")
        check(RemoteConnection.transportFailure(scheme: "sftp", status: 255, diagnostic: Data("WARNING: UNPROTECTED PRIVATE KEY FILE!".utf8)).localizedDescription == "remote_key_permissions", "SSH key permission hint")
        var bounded = Data(repeating: 65, count: 8192); bounded.append(Data(privateDiagnostic.utf8))
        check(RemoteConnection.transportFailure(scheme: "sftp", status: 255, diagnostic: bounded).localizedDescription == "remote_ssh_failed", "diagnostic parser reads only bounded private prefix")
        print("PASS specific host/port/key/PPK/public-key/permission/FIFO refusals, key/agent compatibility, stable auth/TLS errors and private bounded diagnostics")
        guard CommandLine.arguments.count == 4 else { return }
        let python = CommandLine.arguments[1], directory = URL(fileURLWithPath: CommandLine.arguments[2])
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = Process(), pipe = Pipe(), input = Pipe()
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw CocoaError(.fileWriteUnknown) }
        fixture.executableURL = URL(fileURLWithPath: python)
        fixture.arguments = ["ios/tests/RemoteTests/fixture.py", directory.appendingPathComponent("server").path]
        fixture.standardOutput = pipe; fixture.standardInput = input; fixture.standardError = FileHandle.nullDevice
        try fixture.run()
        defer {
            if fixture.isRunning { try? input.fileHandleForWriting.write(contentsOf: Data("stop\n".utf8)) }
            try? input.fileHandleForWriting.close()
            if fixture.isRunning { fixture.terminate() }
        }
        var data = Data()
        while let byte = try pipe.fileHandleForReading.read(upToCount: 1), !byte.isEmpty {
            if byte == Data([10]) { break }; data.append(byte)
        }
        guard !data.isEmpty else { throw NSError(domain: "OpenCommander.Test", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "The loopback server fixture exited before startup. Check Python fixture dependencies."]) }
        let settings = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let bridge = DesktopBridge()
        bridge.sshAskPassURL = URL(fileURLWithPath: CommandLine.arguments[3])
        for mode in ["ftp", "ftps", "sftp", "sftp-password"] {
            let scheme = mode == "sftp-password" ? "sftp" : mode
            print("Testing live \(scheme)"); fflush(stdout)
            let connection = RemoteConnection(name: scheme, scheme: scheme, host: "127.0.0.1", port: settings[scheme] as! Int,
                user: mode == "sftp-password" ? "password" : "fixture", root: "/", keyPath: scheme == "sftp" ? settings["key"] as! String : "",
                trustedHostKeys: scheme == "sftp" ? settings["hostKeys"] as? String : nil,
                passwordAuthentication: mode == "sftp-password", tlsCAPath: scheme == "ftps" ? settings["ca"] as? String : nil)
            if scheme == "sftp" {
                let encoded = try JSONEncoder().encode(connection)
                let keys: String = try await withCheckedThrowingContinuation { continuation in
                    bridge.remoteHostKeys(encoded) { keys, error in
                        if let error { continuation.resume(throwing: error) }
                        else { continuation.resume(returning: keys ?? "") }
                    }
                }
                check(try RemoteConnection.fingerprints(keys) == RemoteConnection.fingerprints(connection.trustedHostKeys!), "in-app host-key scan")
            }
            let client = RemoteFileClient(connection, transport: { id, connection, password, operation, path, destination, local, completion in
                bridge.remoteOperation(id, connection: connection, password: password, operation: operation, path: path,
                    destination: destination, localURL: local, completion: completion)
            }, cancel: { bridge.cancelRemoteOperation($0) }, password: { "test-only-password" })
            if mode != "sftp" {
                var refused = connection; refused.id = UUID().uuidString
                let wrongPassword = RemoteFileClient(refused, transport: { id, data, password, operation, path, destination, local, completion in
                    bridge.remoteOperation(id, connection: data, password: password, operation: operation, path: path,
                        destination: destination, localURL: local, completion: completion)
                }, password: { "own-deliberately-wrong-password" })
                do { _ = try await wrongPassword.children(); fatalError("wrong password connected") }
                catch { check((error as NSError).localizedDescription == "remote_auth_failed", "real incorrect-password error for \(mode)") }
                print("PASS real \(mode) incorrect-password refusal has specific stable identity")
            }
            if mode == "ftps" {
                var refused = connection; refused.id = UUID().uuidString; refused.tlsCAPath = nil
                let untrusted = RemoteFileClient(refused, transport: { id, data, password, operation, path, destination, local, completion in
                    bridge.remoteOperation(id, connection: data, password: password, operation: operation, path: path,
                        destination: destination, localURL: local, completion: completion)
                }, password: { "test-only-password" })
                do { _ = try await untrusted.children(); fatalError("untrusted TLS certificate connected") }
                catch { check((error as NSError).localizedDescription == "remote_tls_failed", "real invalid TLS error") }
                print("PASS real untrusted FTPS certificate refused with specific stable TLS identity")
            }
            let listing = try await client.children()
            if mode != "sftp-password" {
                let name = "Drop-rename.txt"
                let recovery = ".OpenCommander-Recovery-" + UUID().uuidString
                let server = directory.appendingPathComponent("server")
                let source = server.appendingPathComponent(name)
                let backup = server.appendingPathComponent(recovery)
                let data = Data("SFTP rename acknowledgement test\n".utf8)
                try data.write(to: source, options: .withoutOverwriting)
                try Data(("/" + name).utf8).write(to: directory.appendingPathComponent("Drop-rename.once"), options: .withoutOverwriting)
                let item = try await client.children().first { $0.name == name }!
                let snapshot = try await client.remoteSnapshot(item)
                let retained: OneDriveItem
                do {
                    retained = try await client.retainUnchanged(item, snapshot: snapshot, recoveryName: recovery)
                } catch {
                    check(fm.fileExists(atPath: directory.appendingPathComponent("Drop-rename.committed").path)
                          && !fm.fileExists(atPath: source.path) && (try? Data(contentsOf: backup)) == data,
                          "fixture must confirm exact server rename before closing the \(mode) connection")
                    check(false, "\(mode) recovery must reconcile a committed rename whose response was lost")
                    throw error
                }
                check(retained.id == item.id && retained.name == recovery && client.moveBackupLocation != nil,
                      "verified retained object keeps its logical identity and recovery location")
                check(fm.fileExists(atPath: directory.appendingPathComponent("Drop-rename.committed").path),
                      "\(mode) fixture committed rename and closed connection")
                check(try !fm.fileExists(atPath: source.path) && Data(contentsOf: backup) == data,
                      "acknowledgement loss never replays rename or alters bytes")
                try await client.rename(retained, to: name)
                check((try Data(contentsOf: source)) == data && !fm.fileExists(atPath: backup.path),
                      "verified retained item can be restored")
                try fm.removeItem(at: source)
                print("PASS \(mode) server commits recovery rename, drops acknowledgement, and exact bytes can be restored")
                for scenario in (mode == "sftp" ? ["reuse", "damage"] : []) {
                    let name = "Drop-rename-\(scenario).txt"
                    let recovery = ".OpenCommander-Recovery-" + UUID().uuidString
                    let source = server.appendingPathComponent(name)
                    let backup = server.appendingPathComponent(recovery)
                    let committed = directory.appendingPathComponent("Drop-rename.committed")
                    try fm.removeItem(at: committed)
                    try data.write(to: source, options: .withoutOverwriting)
                    try Data(("/" + name + "\n" + scenario).utf8).write(
                        to: directory.appendingPathComponent("Drop-rename.once"), options: .withoutOverwriting)
                    let item = try await client.children().first { $0.name == name }!
                    let snapshot = try await client.remoteSnapshot(item)
                    do {
                        _ = try await client.retainUnchanged(item, snapshot: snapshot, recoveryName: recovery)
                        fatalError("unproven SFTP recovery was accepted")
                    } catch {
                        check((error as NSError).localizedDescription == "remote_ssh_failed", "preserve the original transport failure")
                    }
                    check(try fm.fileExists(atPath: committed.path) && client.moveBackupLocation == nil
                          && client.logicalPath(item.id) == "/" + name, "unproven recovery must not alter the logical reference")
                    if scenario == "reuse" {
                        check(try Data(contentsOf: source) == Data("Independent file at original name\n".utf8), "reused source is preserved")
                        check(try Data(contentsOf: backup) == data, "retained file is not replayed or removed")
                        try fm.removeItem(at: source)
                    } else {
                        var damaged = data
                        damaged[0] = 88
                        check(try !fm.fileExists(atPath: source.path) && Data(contentsOf: backup) == damaged,
                              "unproven bytes are untouched")
                    }
                    try fm.removeItem(at: backup)
                    print("PASS SFTP recovery acknowledgement loss refuses \(scenario) without mutating either name")
                }
                try fm.removeItem(at: directory.appendingPathComponent("Drop-rename.committed"))
            }
            var progressEvents: [(String, Int64, Int64)] = []
            client.transferProgress = { progressEvents.append(($0, $1, $2)) }
            check(listing.contains { $0.name == "Grüsse mit Leerzeichen.txt" }, "live listing")
            let original = listing.first { !$0.isFolder }!
            let downloaded = try await client.download(original)
            check(try String(contentsOf: downloaded, encoding: .utf8) == "OpenCommander FTP/SFTP fixture\n", "download integrity")
            try? fm.removeItem(at: downloaded.deletingLastPathComponent())
            do { _ = try await CommanderOnlineTools.resolve("/../escape", client: client); fatalError("unsafe tool path accepted") } catch { }
            do { _ = try await CommanderOnlineTools.renamePlan(client, parent: nil, selected: [original], fields: ["Ordner", "", "", "1", "3"]); fatalError("occupied tool rename accepted") } catch { }
            let hiddenFile = directory.appendingPathComponent("server/.Hidden-QA")
            try Data("hidden".utf8).write(to: hiddenFile)
            check(!(try await CommanderOnlineTools.scan(client, ancestors: [], hidden: false)).contains { $0.item.name == ".Hidden-QA" }, "online hidden filter")
            check((try await CommanderOnlineTools.scan(client, ancestors: [], hidden: true)).contains { $0.item.name == ".Hidden-QA" }, "online hidden inclusion")
            try fm.removeItem(at: hiddenFile)
            if scheme == "sftp" {
                let link = directory.appendingPathComponent("server/Unsafe-link")
                try fm.createSymbolicLink(at: link, withDestinationURL: directory.appendingPathComponent("server/Ordner"))
                do { _ = try await CommanderOnlineTools.scan(client, ancestors: [], hidden: true); fatalError("unsafe tool listing accepted") } catch { }
                try fm.removeItem(at: link)
            }
            try await client.createFolder("QA-" + scheme, parent: nil)
            let folder = try await client.children().first { $0.name == "QA-" + scheme }!
            let nested = directory.appendingPathComponent("Tree-" + scheme)
            try fm.createDirectory(at: nested.appendingPathComponent("Child"), withIntermediateDirectories: true)
            try Data("recursive fixture".utf8).write(to: nested.appendingPathComponent("Child/Nested.txt"))
            try await client.uploadTree(nested, parent: folder.id)
            let remoteTree = try await client.children(of: folder.id).first { $0.name == nested.lastPathComponent }!
            let treeCopy = try await client.downloadTree(remoteTree)
            check(try Data(contentsOf: treeCopy.appendingPathComponent("Child/Nested.txt")) == Data("recursive fixture".utf8), "recursive folder roundtrip")
            try? fm.removeItem(at: treeCopy.deletingLastPathComponent())
            let scan = try await CommanderOnlineTools.scan(client, ancestors: [folder], hidden: false)
            check(scan.contains { $0.path == nested.lastPathComponent + "/Child/Nested.txt" && $0.ancestors.count == 3 }, "recursive online search paths")
            let resolved = try await CommanderOnlineTools.resolve("/" + folder.name + "/" + remoteTree.name, client: client)
            check(resolved.last?.id == remoteTree.id, "editable search path")
            var expectedContent = try RemoteContent.snapshot(nested); expectedContent.removeValue(forKey: "")
            check(try await CommanderOnlineTools.content(client, ancestors: resolved, hidden: false) == expectedContent, "online content comparison manifest")
            do { try await client.move(remoteTree, parent: remoteTree.id, name: nil); fatalError("cycle allowed") } catch { }
            do { try await client.recycle(remoteTree); fatalError("nonempty folder was removed") } catch { }
            let treeSnapshot = try await client.remoteSnapshot(remoteTree)
            try await client.recycleUnchanged(remoteTree, snapshot: treeSnapshot)
            check(try await client.remoteSnapshot(client.metadata(remoteTree.id)) == treeSnapshot, "recoverable whole-folder move")
            let child = try await client.children(of: remoteTree.id).first!
            let leaf = try await client.children(of: child.id).first!
            try await client.recycle(leaf)
            try await client.recycle(client.metadata(child.id))
            try await client.recycle(client.metadata(remoteTree.id))
            let local = directory.appendingPathComponent("Unicode ä file-" + scheme + ".txt")
            try Data("uploaded data \(scheme)\n".utf8).write(to: local)
            try await client.upload(local, parent: folder.id)
            var uploaded = try await client.children(of: folder.id).first!
            let verified = try await client.download(uploaded)
            check(try Data(contentsOf: verified) == Data(contentsOf: local), "upload readback")
            try? fm.removeItem(at: verified.deletingLastPathComponent())
            do { try await client.upload(local, parent: folder.id); fatalError("collision was overwritten") } catch { }
            let rule = ["Tool-[C][E]", "", "", "1", "3"]
            let toolPlan = try await CommanderOnlineTools.renamePlan(client, parent: folder.id, selected: [uploaded], fields: rule)
            check(toolPlan.first?.name == "Tool-001.txt", "online multi-rename preview")
            let renameSource = directory.appendingPathComponent("server/" + folder.name + "/" + uploaded.name)
            let renameBytes = try Data(contentsOf: renameSource)
            try (renameBytes + Data([65])).write(to: renameSource)
            do { _ = try await CommanderOnlineTools.rename(client, plan: toolPlan, didRename: { _ in fatalError("stale rename logged") }); fatalError("stale preview applied") } catch { }
            try renameBytes.write(to: renameSource)
            uploaded = try await client.metadata(uploaded.id)
            let freshPlan = try await CommanderOnlineTools.renamePlan(client, parent: folder.id, selected: [uploaded], fields: rule)
            var notified = 0
            check(try await CommanderOnlineTools.rename(client, plan: freshPlan, didRename: { _ in notified += 1 }) == 1 && notified == 1, "online multi-rename and audit callback")
            try await client.rename(client.metadata(uploaded.id), to: uploaded.name)
            let noOp = try await CommanderOnlineTools.renamePlan(client, parent: folder.id, selected: [try await client.metadata(uploaded.id)], fields: ["[N][E]", "", "", "1", "3"])
            check(try await CommanderOnlineTools.rename(client, plan: noOp, didRename: { _ in fatalError("no-op audited as mutation") }) == 0, "online no-op rename")
            try await client.rename(uploaded, to: "Renamed ä.txt")
            let renamed = try await client.metadata(uploaded.id)
            check(renamed.name == "Renamed ä.txt", "stable identity after rename")
            let second = RemoteFileClient(connection, transport: { id, connection, password, operation, path, destination, local, completion in
                bridge.remoteOperation(id, connection: connection, password: password, operation: operation, path: path,
                    destination: destination, localURL: local, completion: completion)
            }, password: { "test-only-password" })
            try await second.move(renamed, parent: nil, name: "Moved-" + scheme + ".txt")
            let moved = try await client.metadata(uploaded.id)
            check(moved.name == "Moved-" + scheme + ".txt", "cross-pane rename identity")
            let snapshot = try await client.remoteSnapshot(moved)
            let sourceOnServer = directory.appendingPathComponent("server").appendingPathComponent(moved.name)
            let originalBytes = try Data(contentsOf: sourceOnServer)
            try Data(originalBytes.reversed()).write(to: sourceOnServer)
            do { try await client.recycleUnchanged(moved, snapshot: snapshot); fatalError("changed source removed") } catch { }
            check(fm.fileExists(atPath: sourceOnServer.path), "changed source retained")
            try originalBytes.write(to: sourceOnServer)
            // Writing the original bytes back can still change the server's
            // revision. The next case starts from that freshly listed revision.
            let restoredSource = try await client.metadata(moved.id)
            check(try await client.remoteSnapshot(restoredSource) == snapshot, "restored source contents")
            var failVerification = true
            let interrupted = RemoteFileClient(connection, transport: { id, connection, password, operation, path, destination, local, completion in
                if failVerification && operation == "download" && path.contains(".OpenCommander-Recovery-") {
                    failVerification = false
                    completion(nil, RemoteConnection.failure("remote_unavailable")); return
                }
                bridge.remoteOperation(id, connection: connection, password: password, operation: operation, path: path, destination: destination, localURL: local, completion: completion)
            }, password: { "test-only-password" })
            do { try await interrupted.recycleUnchanged(restoredSource, snapshot: snapshot); fatalError("failed verification reported success") } catch { }
            check(!failVerification, "test reached the post-rename verification fault")
            check(fm.fileExists(atPath: sourceOnServer.path), "failed archive verification restores source path")
            check(try Data(contentsOf: sourceOnServer) == originalBytes, "rollback preserves original content")
            let targetProfile = RemoteConnection(name: "Cross-server", scheme: "ftp", host: "127.0.0.1", port: settings["ftp"] as! Int,
                user: "fixture", root: "/Ordner", keyPath: "")
            let target = RemoteFileClient(targetProfile, transport: { id, connection, password, operation, path, destination, local, completion in
                bridge.remoteOperation(id, connection: connection, password: password, operation: operation, path: path, destination: destination, localURL: local, completion: completion)
            }, password: { "test-only-password" })
            let sourceAfterRollback = try await client.metadata(restoredSource.id)
            let crossSource = try await client.downloadTree(sourceAfterRollback)
            defer { try? fm.removeItem(at: crossSource.deletingLastPathComponent()) }
            try await target.uploadTree(crossSource, parent: nil)
            let crossItem = try await target.children().first { $0.name == moved.name }!
            check(try await target.remoteSnapshot(crossItem) == snapshot, "cross-connection destination hash")
            print("Verified source snapshot \(mode)"); fflush(stdout)
            try await client.recycleUnchanged(sourceAfterRollback, snapshot: snapshot)
            print("Quarantined source \(mode)"); fflush(stdout)
            check(client.moveBackupLocation != nil, "recoverable source move")
            check(!(try await client.children()).contains { $0.name == moved.name }, "original path removed")
            let backup = try await client.metadata(moved.id)
            let backupFile = try await client.download(backup)
            check(try RemoteContent.snapshot(backupFile) == snapshot, "backup content unchanged")
            try? fm.removeItem(at: backupFile.deletingLastPathComponent())
            try await client.recycle(backup)
            try await target.recycle(crossItem)
            try await client.recycle(client.metadata(folder.id))
            check(progressEvents.contains { $0.0 == "remote_download_phase" && $0.1 == $0.2 && $0.2 > 0 }, "download byte progress completed after verification")
            check(progressEvents.contains { $0.0 == "remote_verify_phase" && $0.1 == $0.2 && $0.2 > 0 }, "upload verification byte progress")
            if scheme == "sftp" {
                var bad = connection
                bad.trustedHostKeys = settings["wrongHostKeys"] as? String
                do {
                    let encoded = try JSONEncoder().encode(bad)
                    let _: Data = try await withCheckedThrowingContinuation { continuation in
                        bridge.remoteOperation(UUID().uuidString, connection: encoded,
                            password: mode == "sftp-password" ? "test-only-password" : nil,
                            operation: "list", path: "/", destination: nil, localURL: nil) { data, error in
                            if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: data ?? Data()) }
                        }
                    }
                    fatalError("changed SSH host key accepted")
                } catch {
                    check((error as NSError).localizedDescription == "remote_host_key_changed", "real host key mismatch lost its error identity")
                }
                if mode == "sftp-password" {
                    let wrongPassword = RemoteFileClient(connection, transport: { id, connection, password, operation, path, destination, local, completion in
                        bridge.remoteOperation(id, connection: connection, password: password, operation: operation, path: path, destination: destination, localURL: local, completion: completion)
                    }, password: { "wrong-password" })
                    do { _ = try await wrongPassword.children(); fatalError("wrong password accepted") } catch { }
                }
                let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                try? fm.removeItem(at: support.appendingPathComponent("OpenCommander/SSH/" + connection.id + "-known_hosts"))
            }
            if scheme == "ftps" {
                for invalid in ["untrusted", "hostname", "downgrade"] {
                    var bad = connection
                    if invalid == "untrusted" { bad.tlsCAPath = nil }
                    if invalid == "hostname" { bad.host = "localhost" }
                    if invalid == "downgrade" { bad.port = settings["ftp"] as! Int }
                    let rejected = RemoteFileClient(bad, transport: { id, connection, password, operation, path, destination, local, completion in
                        bridge.remoteOperation(id, connection: connection, password: password, operation: operation, path: path, destination: destination, localURL: local, completion: completion)
                    }, password: { "test-only-password" })
                    do { _ = try await rejected.children(); fatalError("TLS \(invalid) accepted") } catch { }
                }
            }
            let cancelledClient = RemoteFileClient(connection, transport: { id, connection, password, operation, path, destination, local, completion in
                bridge.cancelRemoteOperation(id)
                bridge.remoteOperation(id, connection: connection, password: password, operation: operation, path: path, destination: destination, localURL: local, completion: completion)
            }, password: { "test-only-password" })
            do { _ = try await cancelledClient.children(); fatalError("cancelled operation executed") }
            catch is CancellationError { }
            catch { fatalError("cancellation lost: \(error)") }
            if scheme == "sftp" {
                let dropped = directory.appendingPathComponent("server/Drop-transfer.txt")
                let droppedBytes = Data(repeating: 71, count: 1024 * 1024 + 17)
                try droppedBytes.write(to: dropped)
                let droppedItem = try await client.children().first { $0.name == "Drop-transfer.txt" }!
                try Data("drop one connection".utf8).write(to: directory.appendingPathComponent("server/Drop-transfer.once"))
                do { _ = try await client.download(droppedItem); fatalError("broken TCP transfer reported success") }
                catch is CancellationError { fatalError("network loss misreported as user cancellation") }
                catch { }
                check(try Data(contentsOf: dropped) == droppedBytes, "TCP failure changed server source")
                let retriedDownload = try await client.download(droppedItem)
                check(try Data(contentsOf: retriedDownload) == droppedBytes, "explicit retry after TCP loss corrupted bytes")
                try fm.removeItem(at: retriedDownload.deletingLastPathComponent())
                try fm.removeItem(at: dropped)
                print("PASS live \(mode): real loopback TCP loss reports failure, preserves source and explicit retry returns exact bytes")
                let slow = directory.appendingPathComponent("server/Cancel-transfer.txt")
                try Data(repeating: 65, count: 1024 * 1024).write(to: slow)
                let slowItem = try await client.children().first { $0.name == "Cancel-transfer.txt" }!
                let transfer = Task { try await client.download(slowItem) }
                try await Task.sleep(nanoseconds: 300_000_000)
                transfer.cancel()
                do { _ = try await transfer.value; fatalError("in-flight transfer did not cancel") }
                catch is CancellationError { }
                catch { fatalError("in-flight cancellation lost: \(error)") }
                check(try Data(contentsOf: slow).count == 1024 * 1024, "cancel retains server source")
                try fm.removeItem(at: slow)
            }
            print("PASS live \(mode): transfers, byte progress, recursive search/path/case, content comparison, multi-rename preview/staleness/audit, recovery moves, rollback, cancellation and authentication protection")
        }
        // A private agent/socket, never the user's agent or personal keychain.
        // sockaddr_un on macOS has a short path limit; the compiler's temporary
        // directory under /var/folders is too long for an agent socket.
        let agentRoot = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("OpenCommander-Agent-" + UUID().uuidString)
        try fm.createDirectory(at: agentRoot, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: agentRoot) }
        let agentSocket = agentRoot.appendingPathComponent("agent.sock").path
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-agent")
        agent.arguments = ["-D", "-a", agentSocket]
        agent.standardInput = FileHandle.nullDevice; agent.standardOutput = FileHandle.nullDevice; agent.standardError = FileHandle.nullDevice
        try agent.run()
        defer { if agent.isRunning { agent.terminate(); agent.waitUntilExit() } }
        for _ in 0..<100 {
            if fm.fileExists(atPath: agentSocket) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        check(fm.fileExists(atPath: agentSocket), "private agent did not start")
        let previousAgent = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
        setenv("SSH_AUTH_SOCK", agentSocket, 1)
        check(ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] == agentSocket, "test process did not select its private agent")
        defer { if let previousAgent { setenv("SSH_AUTH_SOCK", previousAgent, 1) } else { unsetenv("SSH_AUTH_SOCK") } }
        let encryptedPath = settings["encryptedKey"] as! String
        let encryptedBefore = try Data(contentsOf: URL(fileURLWithPath: encryptedPath))
        let agentProfile = RemoteConnection(name: "QA private agent", scheme: "sftp", host: "127.0.0.1",
            port: settings["sftp"] as! Int, user: "fixture", root: "/", keyPath: encryptedPath,
            trustedHostKeys: settings["hostKeys"] as? String)
        let agentClient = RemoteFileClient(agentProfile, transport: { id, connection, password, operation, path, destination, local, completion in
            bridge.remoteOperation(id, connection: connection, password: password, operation: operation, path: path, destination: destination, localURL: local, completion: completion)
        }, password: { nil })
        func agentListMustFail() async throws {
            do { _ = try await agentClient.children(); fatalError("locked/expired encrypted key authenticated") }
            catch { check((error as NSError).domain == "OpenCommander.Remote", "agent failure lost safe classification") }
        }
        try await agentListMustFail()
        print("Private agent: locked encrypted-key refusal verified"); fflush(stdout)
        func loadAgentKey(seconds: Int) throws {
            let add = Process()
            add.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-add")
            add.arguments = ["-t", String(seconds), encryptedPath]
            var environment = ProcessInfo.processInfo.environment
            environment["SSH_AUTH_SOCK"] = agentSocket
            environment["SSH_ASKPASS"] = settings["agentAskpass"] as? String
            environment["SSH_ASKPASS_REQUIRE"] = "force"; environment["DISPLAY"] = "OpenCommander-QA"
            add.environment = environment
            add.standardInput = FileHandle.nullDevice; add.standardOutput = FileHandle.nullDevice; add.standardError = FileHandle.nullDevice
            try add.run(); add.waitUntilExit()
            check(add.terminationStatus == 0, "synthetic encrypted key not loaded into private agent")
        }
        try loadAgentKey(seconds: 10)
        print("Private agent: encrypted OpenSSH key loaded with ten-second expiry"); fflush(stdout)
        check(try await agentClient.children().contains { $0.name == "Grüsse mit Leerzeichen.txt" }, "agent listing failed")
        try await Task.sleep(nanoseconds: 11_000_000_000)
        try await agentListMustFail()
        print("Private agent: actual timed expiry refusal verified"); fflush(stdout)
        try loadAgentKey(seconds: 60)
        let restoredItems = try await agentClient.children()
        let restoredItem = restoredItems.first { $0.name == "Grüsse mit Leerzeichen.txt" }!
        let restoredDownload = try await agentClient.download(restoredItem)
        check(try String(contentsOf: restoredDownload, encoding: .utf8) == "OpenCommander FTP/SFTP fixture\n", "agent reconnect byte mismatch")
        try fm.removeItem(at: restoredDownload.deletingLastPathComponent())
        check(try Data(contentsOf: URL(fileURLWithPath: encryptedPath)) == encryptedBefore, "encrypted private key rewritten")
        check((try fm.attributesOfItem(atPath: encryptedPath)[.posixPermissions] as? NSNumber)?.intValue == 0o600, "private key permissions changed")
        print("PASS encrypted SFTP key: isolated agent, locked refusal, timed expiry, explicit unlock/reconnect and unchanged encrypted key")
    }

    @MainActor private static func runWebDAVFixture(_ address: String) async throws {
        guard let url = RemoteConnection.webDAVAddress(address), url.scheme == "http",
              url.host == "127.0.0.1", url.port != nil else {
            throw RemoteConnection.failure("remote_webdav_invalid")
        }
        let bridge = DesktopBridge()
        let authenticated = ProcessInfo.processInfo.environment["OPENCOMMANDER_WEBDAV_FIXTURE_AUTH"] == "1"
        func mount(_ address: URL, user: String?, password: String?) async throws -> URL {
            try await withCheckedThrowingContinuation { continuation in
                bridge.mountWebDAVShare(address, user: user, password: password) { root, error in
                    if let root { continuation.resume(returning: root) }
                    else { continuation.resume(throwing: error ?? POSIXError(.EIO)) }
                }
            }
        }
        let fixtureUser: String? = authenticated ? "oc-webdav-fixture" : nil
        if authenticated {
            do {
                _ = try await mount(url, user: fixtureUser, password: "invalid-test-password")
                throw POSIXError(.EINVAL)
            } catch let error as NSError {
                guard error.domain == "OpenCommander.Remote", error.localizedDescription == "remote_webdav_auth" else { throw error }
            }
        }
        var alias = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let path = alias.percentEncodedPath
        alias.percentEncodedPath = path.hasSuffix("/") ? String(path.dropLast()) : path + "/"
        guard let alternate = alias.url else { throw POSIXError(.EINVAL) }
        let root = try await mount(url, user: fixtureUser, password: authenticated ? "dedicated-test-only" : nil)
        let reopened: Result<URL, Error>
        do { reopened = .success(try await mount(alternate, user: nil, password: nil)) }
        catch { reopened = .failure(error) }
        let result = Result {
            let entries = try HostFileSystem.directoryContents(at: root, showHidden: false)
            let expected = Data("WebDAV local test\n".utf8)
            let places = HostFileSystem.mountedStorageLocations(in: URL(fileURLWithPath: "/Volumes", isDirectory: true),
                                                                includeUserMountedDisks: true)
            guard let marker = entries.first(where: { $0.lastPathComponent == "WebDAV-Fixture.txt" }),
                  try Data(contentsOf: marker) == expected, !HostFileSystem.needsOnlineTrash(marker),
                  HostFileSystem.usesPrivateWebDAVTrash(marker),
                  try reopened.get().path == root.path,
                  bridge.isEjectableVolume(root),
                  places.contains(where: { $0.kind == .networkShare && $0.url.lastPathComponent == root.lastPathComponent &&
                      RemoteConnection.webDAVMountParent($0.url.path) == RemoteConnection.webDAVMountParent(root.path) }) else {
                throw POSIXError(.EINVAL)
            }
            let name = "OpenCommander-E2E-" + UUID().uuidString
            let upload = root.appendingPathComponent(name + ".txt")
            let renamed = root.appendingPathComponent(name + "-renamed.txt")
            let local = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: local, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: local) }
            let source = local.appendingPathComponent("upload.txt")
            let download = local.appendingPathComponent("download.txt")
            try expected.write(to: source, options: .withoutOverwriting)
            try FileOperationCancellation().copy(source, upload)
            defer { try? FileManager.default.removeItem(at: upload); try? FileManager.default.removeItem(at: renamed) }
            try FileManager.default.moveItem(at: upload, to: renamed)
            try FileOperationCancellation().copy(renamed, download)
            guard try Data(contentsOf: download) == expected else { throw POSIXError(.EIO) }
            try FileManager.default.removeItem(at: renamed)
        }
        let _: Void = try await withCheckedThrowingContinuation { continuation in
            bridge.ejectVolume(root, refusal: { _ in nil }) { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
        try result.get()
        if authenticated { print("PASS invalid WebDAV credentials rejected, valid credentials connected through the protected descriptor") }
        print("PASS WebDAV mount, slash-alias reuse, generic WebDAV trash policy, listing, byte-exact copy, rename, delete and eject")
    }
}
