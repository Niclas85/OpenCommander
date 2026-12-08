#if targetEnvironment(macCatalyst)
import Foundation

#if DEBUG
/// Intercepts every request of one explicitly selected QA session. No request
/// can fall through to a real account, token store or network connection.
final class NativeGraphThrottleFixture: URLProtocol {
    private enum DeviceOutcome: String {
        case pending, denied, expired, localExpiry, confirmed

        var tokenReply: (Int, String) {
            switch self {
            case .pending, .localExpiry: return (400, #"{"error":"authorization_pending"}"#)
            case .denied: return (400, #"{"error":"authorization_declined","error_description":"Synthetic private provider detail"}"#)
            case .expired: return (400, #"{"error":"expired_token","error_description":"Synthetic private provider detail"}"#)
            case .confirmed: return (200, #"{"access_token":"own-fixture-access","refresh_token":"own-fixture-refresh","expires_in":3600}"#)
            }
        }
    }

    static var root: URL?
    static func hasDeviceFixture(at root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent("NativeGraphDeviceScenario.txt").path)
    }
    private static let traceLock = NSLock()
    private static var staleReadRefreshes = 0
    private static func trace(_ fields: [String: Any], at root: URL) {
        traceLock.withLock {
            guard let data = try? JSONSerialization.data(withJSONObject: fields) else { return }
            let file = root.appendingPathComponent("NativeGraphRequests.jsonl")
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            if let handle = try? FileHandle(forWritingTo: file) {
                _ = try? handle.seekToEnd(); try? handle.write(contentsOf: data + Data([10])); try? handle.close()
            }
        }
    }
    private var delayedReply: DispatchWorkItem?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let root = Self.root, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        let path = url.path, method = request.httpMethod ?? "GET"
        let children = url.host == "graph.microsoft.com" && method == "GET" && path.hasSuffix("/children")
        let tokenRequest = url.host == "login.microsoftonline.com" && method == "POST" && path.hasSuffix("/token")
        let deviceRequest = url.host == "login.microsoftonline.com" && method == "POST" && path.hasSuffix("/devicecode")
        let deviceOutcome = (try? String(contentsOf: root.appendingPathComponent("NativeGraphDeviceScenario.txt"), encoding: .utf8))
            .flatMap { DeviceOutcome(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let slowRefresh = tokenRequest && FileManager.default.fileExists(atPath: root.appendingPathComponent("NativeGraphSlowRefresh.txt").path)
        let expiringToken = tokenRequest && FileManager.default.fileExists(atPath: root.appendingPathComponent("NativeGraphExpiringToken.txt").path)
        let recovered = children && FileManager.default.fileExists(atPath: root.appendingPathComponent("NativeGraphRefreshRecovered.txt").path)
        let revoked = FileManager.default.fileExists(atPath: root.appendingPathComponent("NativeGraphRevoked.txt").path)
        let unavailable = children && FileManager.default.fileExists(atPath: root.appendingPathComponent("NativeGraphUnavailable.txt").path)
        let rateLimited = children && FileManager.default.fileExists(atPath: root.appendingPathComponent("NativeGraphRateLimited.txt").path)
        let pagedStall = children && FileManager.default.fileExists(atPath: root.appendingPathComponent("NativeGraphPagedStall.txt").path)
        let stalled = pagedStall && url.query == "$skiptoken=stalled"
        let slowRoot = children && path.hasSuffix("/root/children") &&
            FileManager.default.fileExists(atPath: root.appendingPathComponent("NativeGraphSlowRoot.txt").path)
        let staleRead = FileManager.default.fileExists(atPath: root.appendingPathComponent("NativeGraphStaleRead.txt").path)
        let generation = request.value(forHTTPHeaderField: "Authorization") == "Bearer own-stale-access" ? 1 : 2
        let heldReply = staleRead && children && path.hasSuffix("/items/stale-held/children") && generation == 1 &&
            FileManager.default.fileExists(atPath: root.appendingPathComponent("NativeGraphHoldOlder.txt").path)
        let status: Int
        var headers = ["Content-Type": "application/json"]
        let body: String
        if deviceRequest, let deviceOutcome {
            status = 200
            let expiration = deviceOutcome == .localExpiry ? 1 : 30
            body = """
            {"device_code":"own-fixture-device-\(deviceOutcome.rawValue)","user_code":"TEST-ONLY","verification_uri":"https://microsoft.com/devicelogin","expires_in":\(expiration),"interval":1}
            """
        } else if tokenRequest, let deviceOutcome {
            let reply = deviceOutcome.tokenReply
            status = reply.0
            body = reply.1
        } else if staleRead && tokenRequest {
            status = 200
            let first = Self.traceLock.withLock {
                Self.staleReadRefreshes += 1
                return Self.staleReadRefreshes == 1
            }
            body = first
                ? #"{"access_token":"own-stale-access","refresh_token":"own-stale-refresh","expires_in":80}"#
                : #"{"access_token":"own-fresh-access","refresh_token":"own-fresh-refresh","expires_in":3600}"#
        } else if staleRead && children {
            if heldReply {
                status = 401
                body = #"{"error":{"code":"InvalidAuthenticationToken"}}"#
            } else if path.hasSuffix("/root/children") {
                status = 200
                body = #"{"value":[{"id":"stale-held","name":"Held folder","folder":{}},{"id":"stale-peer","name":"Peer folder","folder":{}}]}"#
            } else {
                status = 200
                let held = path.hasSuffix("/items/stale-held/children")
                let name = held ? (generation == 1 ? "Held original.txt" : "Held refreshed.txt")
                                : (generation == 1 ? "Peer original.txt" : "Peer refreshed.txt")
                body = """
                {"value":[{"id":"\(held ? "held" : "peer")-file","name":"\(name)","file":{},"size":32}]}
                """
            }
        } else if tokenRequest && revoked {
            status = 400
            body = #"{"error":"invalid_grant","error_description":"Isolated revoked credential fixture"}"#
        } else if tokenRequest {
            status = 200
            body = expiringToken
                ? #"{"access_token":"own-fixture-access","refresh_token":"own-fixture-refresh","expires_in":1}"#
                : #"{"access_token":"own-fixture-access","refresh_token":"own-fixture-refresh","expires_in":3600}"#
        } else if children {
            if revoked {
                status = 401
                body = #"{"error":{"code":"InvalidAuthenticationToken","message":"Isolated revoked credential fixture"}}"#
            } else if rateLimited || unavailable {
                status = rateLimited ? 429 : 503
                headers["Retry-After"] = "47"
                body = rateLimited
                    ? #"{"error":{"code":"tooManyRequests","message":"Isolated HTTP429 fixture"}}"#
                    : #"{"error":{"code":"serviceNotAvailable","message":"Isolated HTTP503 fixture"}}"#
            } else if pagedStall {
                status = 200
                body = #"{"value":[{"id":"incomplete","name":"Incomplete.txt","size":1,"file":{}}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/me/drive/root/children?$skiptoken=stalled"}"#
            } else if slowRoot || recovered {
                status = 200
                body = #"{"value":[{"id":"fixture-proof","name":"Proof refreshed.txt","size":32,"file":{},"eTag":"fixture-v2","parentReference":{"id":"fixture-root","driveId":"fixture-drive"}}]}"#
            } else {
                status = 200
                body = #"{"value":[{"id":"fixture-proof","name":"Proof.txt","size":32,"file":{},"eTag":"fixture-v1","parentReference":{"id":"fixture-root","driveId":"fixture-drive"}}]}"#
            }
        } else if url.host == "graph.microsoft.com", method == "GET", path.hasSuffix("/root") {
            status = 200
            body = #"{"id":"fixture-root","name":"Fixture","folder":{},"root":{},"eTag":"fixture-root-v1","parentReference":{"driveId":"fixture-drive"}}"#
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        Self.trace(["uptime": ProcessInfo.processInfo.systemUptime,
            "children": children, "status": status, "path": path, "stalled": stalled && status == 200,
            "slowRefresh": slowRefresh && status == 200, "deviceOutcome": deviceOutcome?.rawValue ?? "",
            "generation": staleRead && children ? generation : 0, "held": heldReply], at: root)
        if stalled && status == 200 { return }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        let reply = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if heldReply {
                Self.trace(["uptime": ProcessInfo.processInfo.systemUptime, "deliveredHeldFailure": true], at: root)
            }
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(body.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if heldReply {
            delayedReply = reply
            DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: reply)
        } else if (slowRoot || slowRefresh) && status == 200 {
            delayedReply = reply
            DispatchQueue.main.asyncAfter(deadline: .now() + (slowRefresh ? 45 : 12), execute: reply)
        } else {
            reply.perform()
        }
    }
    override func stopLoading() { delayedReply?.cancel() }
}

final class NativeGraphFixtureTokens: OneDriveTokenStore {
    private var token: String?
    init(ready: Bool) { token = ready ? "own-fixture-refresh" : nil }
    func read(clientID: String) throws -> String? { token }
    func write(_ value: String?, clientID: String) throws { token = value }
}
#endif
#endif
