import Foundation
import Darwin
func require(_ condition: Bool, _ message: String) { if !condition { fatalError(message) } }
func rejects(_ body: () throws -> Void, key: String? = nil) {
    do { try body(); fatalError("unsafe input accepted") }
    catch { if let key { require((error as NSError).localizedDescription == key, "unsanitized/wrong error") } }
}
func json(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
let id = "00000000-1111-2222-3333-444444444444"
let microsoft = try PublicCloudOAuth.decode(json(["client_id": id, "flow": "pkce"]), kind: "onedrive")
let dropbox = try PublicCloudOAuth.decode(json(["client_id": "synthetic123456", "flow": "pkce"]), kind: "dropbox")
let google = try PublicCloudOAuth.decode(json(["installed": ["client_id": "synthetic.apps.googleusercontent.com", "client_secret": "synthetic-desktop"]]), kind: "drive")
require(microsoft.pkce && dropbox.pkce && !google.pkce, "public client flow lost")
require(try PublicCloudOAuth.decode(google.encoded(), kind: "drive") == google, "Google wire schema differs")
for value: [String: Any] in [["client_id": id, "flow": "pkce", "client_secret": "SYNTHETIC_SERVER_SECRET"],
                             ["client_id": id, "flow": "pkce", "token": "SYNTHETIC_TOKEN"],
                             ["client_id": id, "flow": "implicit"], ["client_id": "invalid", "flow": "pkce"],
                             ["client_id": id + "\n", "flow": "pkce"]] {
    rejects({ _ = try PublicCloudOAuth.decode(json(value), kind: "onedrive") }, key: "cloud_oauth_client_invalid")
}
for value: [String: Any] in [["web": ["client_id": "synthetic.apps.googleusercontent.com", "client_secret": "server"]],
                             ["client_id": "synthetic.apps.googleusercontent.com", "client_secret": "x\nmalicious"],
                             ["installed": ["client_id": "synthetic.apps.googleusercontent.com", "client_secret": "synthetic"], "access_token": "SYNTHETIC"]] {
    rejects({ _ = try PublicCloudOAuth.decode(json(value), kind: "drive") }, key: "cloud_oauth_client_invalid")
}
rejects({ _ = try PublicCloudOAuth.decode(Data(repeating: 65, count: 16385), kind: "onedrive") }, key: "cloud_oauth_client_invalid")
print("PASS publisher schema matches Linux: desktop Google, secret-free Microsoft/Dropbox, tokens/server credentials/oversize rejected")

do {
    let manager = FileManager.default
    let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-OAuthDiscard-" + UUID().uuidString)
    try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: root) }
    func attempt() throws -> (CloudConnection, URL) {
        let id = UUID().uuidString
        let directory = root.appendingPathComponent(id)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let config = directory.appendingPathComponent("rclone.conf")
        let remote = "oc_" + id.replacingOccurrences(of: "-", with: "").lowercased()
        return (CloudConnection(id: id, name: "QA", kind: "dropbox", remote: remote, configPath: config.path), config)
    }
    let fixture = Data("synthetic private config".utf8)
    func write(_ path: URL) throws {
        try fixture.write(to: path)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    }
    let (cancelled, cancelledFile) = try attempt()
    let (saved, savedFile) = try attempt()
    try write(cancelledFile); try write(savedFile)
    var wrongPath = cancelled
    wrongPath.configPath = saved.configPath
    CloudSetupConfiguration.discard(wrongPath, in: root)
    require(try Data(contentsOf: savedFile) == fixture, "foreign setup configuration touched")
    CloudSetupConfiguration.discard(cancelled, in: root)
    CloudSetupConfiguration.discard(cancelled, in: root)
    require(!manager.fileExists(atPath: cancelledFile.deletingLastPathComponent().path), "cancelled setup not removed")
    let (aliased, aliasFile) = try attempt()
    try manager.createSymbolicLink(at: aliasFile, withDestinationURL: savedFile)
    CloudSetupConfiguration.discard(aliased, in: root)
    require(manager.fileExists(atPath: aliasFile.path), "aliased setup path was modified")
    let (hardLinked, linkedFile) = try attempt()
    try manager.linkItem(at: savedFile, to: linkedFile)
    CloudSetupConfiguration.discard(hardLinked, in: root)
    require(manager.fileExists(atPath: linkedFile.path), "hard-linked setup path was modified")
    var wrongRemote = saved
    wrongRemote.remote = "unexpected"
    CloudSetupConfiguration.discard(wrongRemote, in: root)
    require(try Data(contentsOf: savedFile) == fixture, "existing setup bytes changed")
    let (mixed, mixedFile) = try attempt()
    try write(mixedFile)
    let sibling = mixedFile.deletingLastPathComponent().appendingPathComponent("unknown")
    try write(sibling)
    CloudSetupConfiguration.discard(mixed, in: root)
    let siblingBytes = try Data(contentsOf: sibling)
    require(!manager.fileExists(atPath: mixedFile.path) && siblingBytes == fixture,
            "cleanup recursed into unknown files")
    print("PASS discarded private OAuth config removal preserves other connections, aliases and unknown files")
}

do {
    let bundleRoot = URL(fileURLWithPath: "/private/tmp/OpenCommander-OAuthSelection-" + UUID().uuidString + ".bundle")
    let contents = bundleRoot.appendingPathComponent("Contents", isDirectory: true)
    let resources = contents.appendingPathComponent("Resources", isDirectory: true)
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: bundleRoot) }
    let info: [String: String] = ["CFBundleIdentifier": "org.opencommander.tests.oauth-" + UUID().uuidString,
                                 "CFBundlePackageType": "BNDL"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    let publisher = ["client_id": "publisher-fixture.apps.googleusercontent.com", "client_secret": "publisher-fixture"]
    try json(publisher).write(to: resources.appendingPathComponent("google-oauth.json"))
    let bundle = Bundle(url: bundleRoot)!
    let builtIn = try PublicCloudOAuth.decode(json(publisher), kind: "drive")
    let customID = "synthetic.apps.googleusercontent.com"
    for missingSecret in ["", "   ", "\u{00a0}", " leading", "trailing ", "split\u{2028}line"] {
        rejects({
            _ = try PublicCloudOAuth.setupClient(kind: "drive", useCustomClient: true, clientID: customID,
                                                 clientSecret: missingSecret, bundle: bundle)
        }, key: "cloud_oauth_client_invalid")
    }
    require(try PublicCloudOAuth.setupClient(kind: "drive", useCustomClient: true, clientID: " " + customID + " ",
                                           clientSecret: google.clientSecret, bundle: bundle) == google,
            "valid explicit pair lost to the publisher client")
    require(try PublicCloudOAuth.setupClient(kind: "drive", useCustomClient: false, clientID: customID,
                                           clientSecret: google.clientSecret, bundle: bundle) == builtIn,
            "disabled expert values still override the publisher client")
    require(try PublicCloudOAuth.setupClient(kind: "drive", useCustomClient: false, clientID: "", clientSecret: "",
                                           bundle: bundle) == builtIn, "empty inactive fields overwrote the publisher client")
    let config = bundleRoot.appendingPathComponent("private-fixture.conf")
    let previous = CloudConnection(name: "Google reconnect fixture", kind: "drive", remote: "existing", configPath: config.path)
    let original = Data("""
        [other]
        type = drive
        client_id = other.apps.googleusercontent.com
        client_secret = unrelated-fixture
        [existing]
        type = drive
        client_id = \(google.clientID)
        client_secret = \(google.clientSecret)
        token = {"access_token":"old-synthetic-token"}
        """.utf8)
    try original.write(to: config)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
    require(try PublicCloudOAuth.setupClient(kind: "drive", useCustomClient: false, clientID: "", clientSecret: "",
                                            reconnecting: previous, bundle: bundle) == google,
            "repair lost the existing Google client and switched to the bundled client")
    require(try PublicCloudOAuth.setupClient(kind: "drive", useCustomClient: true, clientID: builtIn.clientID,
                                            clientSecret: builtIn.clientSecret, reconnecting: previous, bundle: bundle) == builtIn,
            "repair refused an explicitly chosen replacement client")
    require(try Data(contentsOf: config) == original, "client selection changed the previous connection")
    try Data("[existing]\ntype = drive\nclient_id = \(google.clientID)\n".utf8).write(to: config)
    rejects({
        _ = try PublicCloudOAuth.setupClient(kind: "drive", useCustomClient: false, clientID: "", clientSecret: "",
                                             reconnecting: previous, bundle: bundle)
    }, key: "cloud_oauth_client_invalid")
    try Data("[existing]\ntype = drive\n".utf8).write(to: config)
    require(try PublicCloudOAuth.setupClient(kind: "drive", useCustomClient: false, clientID: "", clientSecret: "",
                                            reconnecting: previous, bundle: bundle) == builtIn,
            "backend-default connection stopped preferring the bundled client")
    print("PASS Google reconnect preserves its saved app registration and only switches to an explicitly chosen pair")
    let switched = try PublicCloudOAuth.setupClient(kind: "drive", useCustomClient: true,
        clientID: "second-fixture.apps.googleusercontent.com", clientSecret: "second-fixture", bundle: bundle)
    require(switched?.clientID == "second-fixture.apps.googleusercontent.com" && switched != google,
            "new explicit pair reused the old client")
    require(try PublicCloudOAuth.setupClient(kind: "drive", useCustomClient: false, clientID: customID,
                                           clientSecret: google.clientSecret) == PublicCloudOAuth.bundled(kind: "drive"),
            "disabled hidden values ignored even without a publisher fixture")
    print("PASS setup chooses the complete explicit Google pair only when enabled; blank and disabled fields retain the default")
}

// RFC 7636 reference vector: verify S256 rather than silently falling back to plain.
require(NativeCloudOAuth.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", "S256 vector")
let randomA = NativeCloudOAuth.random(64), randomB = NativeCloudOAuth.random(64)
require(randomA != randomB && randomA.count == 86 && !randomA.contains("="), "verifiers not fresh/base64url")
for (kind, client) in [("onedrive", microsoft), ("dropbox", dropbox)] {
    let url = try NativeCloudOAuth.authorizationURL(kind: kind, client: client, state: "synthetic-state", verifier: randomA)
    let query = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
    require(url.scheme == "https" && query["code_challenge_method"] == "S256" && query["redirect_uri"] == "http://localhost:53682/", "OAuth contract")
    require(query["client_secret"] == nil && query["code_verifier"] == nil && query["response_type"] == "code", "authorization exposed secret/verifier")
    require(query["scope"] == (try NativeCloudOAuth.scope(kind: kind)), "different Linux scopes")
    if kind == "dropbox" { require(query["token_access_type"] == "offline", "missing offline access") }
}
let body = String(decoding: NativeCloudOAuth.form(["code": "a&b+c=ä", "client_id": id]), as: UTF8.self)
require(body.contains("a%26b%2Bc%3D%C3%A4"), "form injection")
print("PASS fresh PKCE/state, RFC S256 vector, official endpoints, offline scopes, loopback redirect and bounded form encoding")

let receiver = try OAuthLoopbackReceiver(state: "expected-state", port: 0)
func callback(_ target: String, host: String? = nil, extra: String = "") -> Data {
    Data("GET \(target) HTTP/1.1\r\nHost: \(host ?? "localhost:\(receiver.port)")\r\n\(extra)\r\n".utf8)
}
func invalid(_ data: Data) { if case .invalid = receiver.parse(data) {} else { fatalError("callback bypass") } }
invalid(callback("/?state=wrong&code=synthetic"))
invalid(callback("/?state=expected-state&state=expected-state&code=synthetic"))
invalid(callback("/?state=expected-state&code=one&code=two"))
invalid(callback("/?state=expected-state&code=synthetic", host: "attacker.example"))
invalid(callback("/?state=expected-state&code=synthetic", extra: "Host: localhost:\(receiver.port)\r\n"))
invalid(callback("/other?state=expected-state&code=synthetic"))
invalid(callback("/?state=expected-state&code=synthetic#fragment"))
invalid(callback("/?state=expected-state&code=%00"))
invalid(callback("/?state=expected-state&error"))
invalid(callback("/?state=expected-state&error="))
invalid(callback("/?state=expected-state&error=%00"))
invalid(callback("/?state=expected-state&error=access_denied&error=server_error"))
invalid(callback("/?state=expected-state&error=access_denied&code=synthetic"))
invalid(Data(repeating: 65, count: 16385))
if case .denied = receiver.parse(callback("/?state=expected-state&error=access_denied")) {} else { fatalError("denial not propagated") }
if case .code(let code) = receiver.parse(callback("/?state=expected-state&code=a%2Bb")) { require(code == "a+b", "code decoding") } else { fatalError("valid callback refused") }
rejects({ _ = try OAuthLoopbackReceiver(state: "other", port: receiver.port) }, key: "cloud_oauth_port_busy")
rejects { _ = try receiver.wait(timeout: 1) { throw CancellationError() } }
rejects({ _ = try receiver.wait(timeout: 0.05) {} }, key: "cloud_timeout")
print("PASS callback Host/state/duplicate/path/fragment/code bounds, denial, port conflict, cancellation and timeout")

// Actual loopback socket, no browser/account, no external service.
DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
    let peer = socket(AF_INET, SOCK_STREAM, 0); defer { close(peer) }
    var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1"); address.sin_port = receiver.port.bigEndian
    let connected = withUnsafePointer(to: &address) { ptr in ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(peer, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    require(connected == 0, "loopback test couldn't connect")
    let request = callback("/?state=expected-state&code=SYNTHETIC_CODE")
    _ = request.withUnsafeBytes { send(peer, $0.baseAddress, $0.count, 0) }
    var response = [UInt8](repeating: 0, count: 4096); let count = recv(peer, &response, response.count, 0)
    let text = String(decoding: response.prefix(max(0, count)), as: UTF8.self)
    require(text.contains("Cache-Control: no-store") && !text.contains("SYNTHETIC_CODE"), "callback leaks auth code")
}
require(try receiver.wait(timeout: 2) {} == "SYNTHETIC_CODE", "loopback didn't deliver code")
receiver.closeListener()
print("PASS real loopback callback receives code and returns no-store response without echoing credentials")

// Exercise the real listener across failed attempts, not just its URL parser.
// The retry deliberately reuses the port so a delayed old callback reaches the
// new listener and must still be refused by the new state.
func sendOwnedCallback(port: UInt16, query: String, expectReply: Bool = true, expectedMessage: String? = nil) {
    let peer = socket(AF_INET, SOCK_STREAM, 0); defer { close(peer) }
    var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET); address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = port.bigEndian
    let connected = withUnsafePointer(to: &address) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(peer, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    require(connected == 0, "owned retry callback could not connect")
    let request = Data("GET /?\(query) HTTP/1.1\r\nHost: localhost:\(port)\r\n\r\n".utf8)
    _ = request.withUnsafeBytes { send(peer, $0.baseAddress, $0.count, 0) }
    guard expectReply else { return }
    var bytes = [UInt8](repeating: 0, count: 4096)
    let count = recv(peer, &bytes, bytes.count, 0)
    let response = String(decoding: bytes.prefix(max(0, count)), as: UTF8.self)
    require(response.contains("Cache-Control: no-store") && !response.contains("SYNTHETIC_"), "retry callback response leaked synthetic credential")
    if let expectedMessage { require(response.contains(expectedMessage), "wrong callback outcome in the browser") }
}
do {
    let listener = try OAuthLoopbackReceiver(state: "SYNTHETIC_EXPIRING_STATE", port: 0)
    sendOwnedCallback(port: listener.port, query: "state=SYNTHETIC_EXPIRING_STATE&code=SYNTHETIC_LATE_CODE", expectReply: false)
    var checks = 0
    do {
        _ = try listener.wait(timeout: 0.25) {
            checks += 1
            if checks == 2 { Thread.sleep(forTimeInterval: 0.3) }
        }
        fatalError("A queued callback completed sign-in after its deadline")
    } catch {
        require((error as NSError).localizedDescription == "cloud_timeout", "wrong error for expired queued callback")
    }
    require(checks >= 2, "test did not delay an accepted connection across the deadline")
    print("PASS a queued callback cannot complete sign-in after the loopback deadline")
}
for failure in ["denied", "cancelled", "timeout"] {
    let old = try OAuthLoopbackReceiver(state: "SYNTHETIC_OLD_STATE", port: 0)
    let port = old.port
    if failure == "denied" {
        let receivedBrowserReply = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            sendOwnedCallback(port: port, query: "state=SYNTHETIC_OLD_STATE&error=access_denied&code=SYNTHETIC_CONFLICT",
                              expectedMessage: "400 Bad Request")
            sendOwnedCallback(port: port, query: "state=SYNTHETIC_OLD_STATE&error=access_denied&error_description=SYNTHETIC_PRIVATE_TEXT",
                              expectedMessage: "Sign-in could not be completed.")
            receivedBrowserReply.signal()
        }
        rejects({ _ = try old.wait(timeout: 2) {} }, key: "cloud_oauth_denied")
        require(receivedBrowserReply.wait(timeout: .now() + 2) == .success, "browser did not receive the denial")
    } else if failure == "cancelled" {
        rejects { _ = try old.wait(timeout: 1) { throw CancellationError() } }
    } else {
        rejects({ _ = try old.wait(timeout: 0.05) {} }, key: "cloud_timeout")
    }
    old.closeListener()
    let next = try OAuthLoopbackReceiver(state: "SYNTHETIC_NEW_STATE", port: port)
    DispatchQueue.global().async {
        sendOwnedCallback(port: port, query: "state=SYNTHETIC_OLD_STATE&code=SYNTHETIC_STALE_CODE")
        sendOwnedCallback(port: port, query: "state=SYNTHETIC_NEW_STATE&code=SYNTHETIC_FRESH_CODE")
    }
    require(try next.wait(timeout: 2) {} == "SYNTHETIC_FRESH_CODE", "old callback completed a new sign-in")
    next.closeListener()
    print("PASS real OAuth \(failure) then same-port retry rejects old callback and accepts only fresh state")
}

let validToken: [String: Any] = ["access_token": "SYNTHETIC_ACCESS", "refresh_token": "SYNTHETIC_REFRESH", "token_type": "Bearer", "expires_in": 3600]
let token = try NativeCloudOAuth.tokenData(json(validToken), now: Date(timeIntervalSince1970: 0))
let decoded = try JSONSerialization.jsonObject(with: token) as! [String: Any]
require(decoded["expiry"] as? String == "1970-01-01T01:00:00Z", "expiry differs")
for (key, value): (String, Any) in [("refresh_token", ""), ("access_token", ""), ("access_token", "synthetic\0token"), ("token_type", "Basic"), ("expires_in", true), ("expires_in", 0), ("expires_in", 1.5), ("expires_in", 999999999)] {
    var bad = validToken; bad[key] = value
    rejects({ _ = try NativeCloudOAuth.tokenData(json(bad)) }, key: "cloud_oauth_token_failed")
}
rejects({ _ = try NativeCloudOAuth.tokenData(Data(repeating: 65, count: 65537)) }, key: "cloud_oauth_token_failed")
print("PASS token exchange schema: refresh required, bounded Bearer tokens, valid integral expiry, no raw errors")

final class SyntheticTokenProtocol: URLProtocol {
    static var body = Data(), status = 200
    static var transportError: URLError?
    static var headers: [String: String]?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if let error = Self.transportError {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: Self.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [SyntheticTokenProtocol.self]
let request = URLRequest(url: try NativeCloudOAuth.endpoint(kind: "onedrive", token: true))
SyntheticTokenProtocol.body = try json(validToken)
require(try NativeCloudOAuth.exchangeToken(request, check: {}, configuration: config) == SyntheticTokenProtocol.body, "exchange lost data")
SyntheticTokenProtocol.body = Data(repeating: 65, count: 65537)
rejects({ _ = try NativeCloudOAuth.exchangeToken(request, check: {}, configuration: config) }, key: "cloud_oauth_token_failed")
SyntheticTokenProtocol.status = 400; SyntheticTokenProtocol.body = Data("SYNTHETIC_SECRET_IN_SERVER_ERROR".utf8)
rejects({ _ = try NativeCloudOAuth.exchangeToken(request, check: {}, configuration: config) }, key: "cloud_oauth_token_failed")
SyntheticTokenProtocol.status = 503
rejects({ _ = try NativeCloudOAuth.exchangeToken(request, check: {}, configuration: config) }, key: "cloud_temporarily_unavailable")
SyntheticTokenProtocol.status = 429
SyntheticTokenProtocol.headers = ["Retry-After": "42"]
do {
    _ = try NativeCloudOAuth.exchangeToken(request, check: {}, configuration: config)
    fatalError("throttled token exchange reported success")
} catch {
    require((error as NSError).localizedDescription == "cloud_rate_limited" &&
            CloudProviderErrors.cooldown(error) == 42, "throttle response lost its retry delay")
}
let retryDate = Date().addingTimeInterval(90)
let retryHeader = DateFormatter()
retryHeader.locale = Locale(identifier: "en_US_POSIX")
retryHeader.timeZone = TimeZone(secondsFromGMT: 0)
retryHeader.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
SyntheticTokenProtocol.headers = ["Retry-After": retryHeader.string(from: retryDate)]
for (status, key) in [(429, "cloud_rate_limited"), (503, "cloud_temporarily_unavailable")] {
    SyntheticTokenProtocol.status = status
    do {
        _ = try NativeCloudOAuth.exchangeToken(request, check: {}, configuration: config)
        fatalError("temporarily unavailable token exchange reported success")
    } catch {
        let failure = error as NSError
        let delay = CloudProviderErrors.cooldown(failure) ?? -1
        require(failure.localizedDescription == key && CloudProviderErrors.hasProviderCooldown(failure) &&
                abs(delay - retryDate.timeIntervalSinceNow) < 2,
                "token exchange lost the server's HTTP date for status \(status)")
    }
}
print("PASS token exchange preserves HTTP-date retry instructions on throttle and temporary outage")
SyntheticTokenProtocol.headers = nil
SyntheticTokenProtocol.transportError = URLError(.networkConnectionLost)
rejects({ _ = try NativeCloudOAuth.exchangeToken(request, check: {}, configuration: config) }, key: "cloud_temporarily_unavailable")
SyntheticTokenProtocol.transportError = URLError(.timedOut)
rejects({ _ = try NativeCloudOAuth.exchangeToken(request, check: {}, configuration: config) }, key: "cloud_timeout")
SyntheticTokenProtocol.transportError = nil
SyntheticTokenProtocol.status = 200; SyntheticTokenProtocol.body = try json(validToken)
require(try NativeCloudOAuth.exchangeToken(request, check: {}, configuration: config) == SyntheticTokenProtocol.body,
        "fresh token exchange could not recover after connectivity returned")
print("PASS bounded HTTP token exchange and sanitized failure via isolated mock transport (no provider account)")
print("PASS token exchange distinguishes offline, timeout, HTTP 503 and throttling, then accepts one fresh attempt")

let root = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-OAuth-" + UUID().uuidString)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
defer { try? FileManager.default.removeItem(at: root) }
let path = root.appendingPathComponent("rclone.conf")
try Data().write(to: path, options: .withoutOverwriting); chmod(path.path, 0o600)
let profile = CloudConnection(name: "Synthetic", kind: "onedrive", remote: "oc_test", configPath: path.path)
try NativeCloudOAuth.seed(profile: profile, client: microsoft, token: token)
let original = try Data(contentsOf: path)
require(String(decoding: original, as: UTF8.self).contains("oc_oauth_flow = pkce"), "missing backend flow identity")
rejects({ try NativeCloudOAuth.seed(profile: profile, client: microsoft, token: token) }, key: "cloud_config_changed")
require(try Data(contentsOf: path) == original, "existing account changed")
let linked = root.appendingPathComponent("linked"); try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: path)
var symlinkProfile = profile; symlinkProfile.configPath = linked.path
rejects({ try NativeCloudOAuth.seed(profile: symlinkProfile, client: microsoft, token: token) }, key: "cloud_config_private")
let googlePath = root.appendingPathComponent("google.conf"); try Data().write(to: googlePath); chmod(googlePath.path, 0o600)
var googleProfile = profile; googleProfile.kind = "drive"; googleProfile.configPath = googlePath.path
try NativeCloudOAuth.seedGoogle(profile: googleProfile, client: google)
require(try String(contentsOf: googlePath, encoding: .utf8).contains("client_secret = synthetic-desktop"), "desktop identity not preserved for refresh")
print("PASS private new configuration seed, existing account unchanged, symlink refusal, Google desktop identity persists outside arguments")
