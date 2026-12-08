import Foundation

private final class DropboxRPCFixture: URLProtocol {
    static var status = 200
    static var payload = "{}"
    static var retryAfter: String?
    static var calls = 0
    static var transportError: URLError.Code?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.calls += 1
        require(request.url?.host == "api.dropboxapi.com" && request.httpMethod == "POST", "Dropbox RPC left fixed API")
        require(request.value(forHTTPHeaderField: "Authorization") == "Bearer OWNED_RPC_TOKEN", "RPC token not scoped to provider")
        require(request.value(forHTTPHeaderField: "Cookie") == nil, "RPC forwarded cookies")
        if let code = Self.transportError {
            client?.urlProtocol(self, didFailWithError: URLError(code, userInfo: [NSLocalizedDescriptionKey: "OWNED_RPC_TOKEN"]))
            return
        }
        var headers = ["Content-Type": "application/json"]
        headers["Retry-After"] = Self.retryAfter
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func testDropboxTransport() throws {
    let http = CloudStorageMetadataHTTP(provider: .dropbox)
    http.testProtocolClasses = [DropboxRPCFixture.self]
    defer { http.close() }
    func request(_ resource: String = "files/get_metadata") throws -> Data {
        try http.readDropbox(token: "OWNED_RPC_TOKEN", resource: resource,
            body: Data((resource == "files/get_metadata" ? #"{"path":"/Owned","include_deleted":false}"# : #"{"limit":100}"#).utf8),
            namespace: resource == "files/get_metadata" ? "10" : nil, check: {})
    }
    DropboxRPCFixture.payload = #"{"owned":true}"#
    let exact = try request()
    require(exact == Data(DropboxRPCFixture.payload.utf8), "Successful RPC bytes changed")
    let missing = #"{"error":{".tag":"path","path":{".tag":"not_found"}}}"#
    DropboxRPCFixture.status = 409; DropboxRPCFixture.payload = missing
    do { _ = try request(); fatalError("Missing path accepted as folder") }
    catch DropboxStorageResolver.LookupMissing.notFound { }
    catch { fatalError("Typed not-found response lost") }
    for (status, payload, resource) in [
        (403, missing, "files/get_metadata"), (401, missing, "files/get_metadata"),
        (409, #"{"error":{".tag":"path","path":{".tag":"no_permission"}}}"#, "files/get_metadata"),
        (409, #"{"error_summary":"path/not_found/"}"#, "files/get_metadata"),
        (409, missing, "sharing/list_folders"), (503, "unavailable", "files/get_metadata"),
        (429, "rate limit", "files/get_metadata")
    ] {
        DropboxRPCFixture.status = status; DropboxRPCFixture.payload = payload
        DropboxRPCFixture.retryAfter = status == 429 ? "42" : nil
        do { _ = try request(resource); fatalError("Failed RPC accepted") }
        catch is DropboxStorageResolver.LookupMissing { fatalError("Permission/server/other endpoint failure mistaken for absent mount") }
        catch {
            let failure = error as NSError
            require(failure.userInfo[CloudStorageAccessTokenPolicy.statusKey] as? Int == status, "Metadata status was lost before bounded refresh decision")
            if status == 429 || status == 503 {
                require(failure.localizedDescription == (status == 429 ? "cloud_rate_limited" : "cloud_temporarily_unavailable") &&
                    CloudProviderErrors.cooldown(failure) == (status == 429 ? 42 : 10), "Transient HTTP failure lost its retry classification")
            } else { require(CloudProviderErrors.cooldown(failure) == nil, "Permission or unknown absence became retryable") }
            require(!String(describing: error).contains("OWNED_RPC_TOKEN"), "Metadata error exposed a bearer token")
        }
    }
    for status in [429, 503] {
        DropboxRPCFixture.status = status
        DropboxRPCFixture.retryAfter = "600"
        do { _ = try request(); fatalError("Retryable HTTP failure returned metadata") }
        catch { require(CloudProviderErrors.cooldown(error) == 600, "Provider delay was shortened") }
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    let retryDate = Date(timeIntervalSinceNow: 600)
    for (status, format) in [(429, "EEE, dd MMM yyyy HH:mm:ss 'GMT'"),
                             (503, "EEEE, dd-MMM-yy HH:mm:ss 'GMT'"),
                             (503, "EEE MMM d HH:mm:ss yyyy")] {
        formatter.dateFormat = format
        DropboxRPCFixture.status = status
        DropboxRPCFixture.retryAfter = formatter.string(from: retryDate)
        let calls = DropboxRPCFixture.calls
        do { _ = try request(); fatalError("Retryable HTTP failure returned metadata") }
        catch {
            let remaining = retryDate.timeIntervalSinceNow
            let delay = CloudProviderErrors.cooldown(error)
            require(delay.map { (remaining - 1...remaining + 2).contains($0) } == true,
                    "Absolute Retry-After date was ignored or shortened")
            require(DropboxRPCFixture.calls == calls + 1, "Metadata adapter repeated a throttled request")
        }
    }
    for (code, key, transient) in [(URLError.timedOut, "cloud_timeout", true),
                                  (.networkConnectionLost, "cloud_temporarily_unavailable", true),
                                  (.serverCertificateUntrusted, "cloud_request_failed", false)] {
        DropboxRPCFixture.transportError = code
        do { _ = try request(); fatalError("Transport error returned metadata") }
        catch {
            require((error as NSError).localizedDescription == key &&
                (CloudProviderErrors.cooldown(error) != nil) == transient, "Transport failure was misclassified")
            require(!String(describing: error).contains("OWNED_RPC_TOKEN"), "Transport error exposed a bearer token")
        }
    }
    DropboxRPCFixture.transportError = nil
    require(DropboxRPCFixture.calls == 17, "RPC retried failed operation")
    print("PASS metadata HTTP 429/503 honors numeric and absolute Retry-After without replay")
    print("PASS Dropbox actual URLSession RPC: exact success and typed path absence; permission/auth/server/malformed/other endpoint failures never erase a mount or retry")
}
