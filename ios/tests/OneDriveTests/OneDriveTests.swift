import Foundation

final class MemoryTokens: OneDriveTokenStore {
    var value: String? = "fixture-refresh"
    var beforeLogin: (() throws -> Void)?
    var beforeWrite: ((String?) throws -> Void)?
    func prepareForLogin() throws { try beforeLogin?() }
    func read(clientID: String) throws -> String? { value }
    func write(_ token: String?, clientID: String) throws {
        try beforeWrite?(token)
        value = token
    }
}

final class MockMicrosoft: URLProtocol {
    static var headers: [String: String] = [:]
    static var handler: ((URLRequest) throws -> (Int, String))!
    static var stall: ((URLRequest) -> Bool)?
    static var deferResponse: ((URLRequest, @escaping () -> Void) -> Bool)?
    static var didStop: ((URLRequest) -> Void)?
    static var sendDownloadInTwoParts = false
    private let stateLock = NSLock()
    private var stopped = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if Self.stall?(request) == true { return }
        if Self.deferResponse?(request, { [weak self] in self?.sendResponse() }) == true { return }
        sendResponse()
    }
    private func sendResponse() {
        guard !stateLock.withLock({ stopped }) else { return }
        do {
            let (status, json) = try Self.handler(request)
            let data = Data(json.utf8)
            let sendInParts = Self.sendDownloadInTwoParts && request.url?.host == "download.example"
            var headers = Self.headers.merging(["Content-Type": "application/json"]) { _, new in new }
            if sendInParts { headers["Content-Length"] = String(data.count) }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if sendInParts {
                let half = data.count / 2
                client?.urlProtocol(self, didLoad: data.prefix(half))
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(750)) {
                    guard !self.stateLock.withLock({ self.stopped }) else { return }
                    self.client?.urlProtocol(self, didLoad: data.suffix(from: half))
                    self.client?.urlProtocolDidFinishLoading(self)
                }
                return
            }
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {
        stateLock.withLock { stopped = true }
        Self.didStop?(request)
    }
}

@main struct OneDriveTests {
    static func body(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var result = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            result.append(contentsOf: buffer.prefix(count))
        }
        return result
    }
    static func check(_ condition: @autoclosure () -> Bool, _ label: String) {
        if !condition() { fatalError("FAIL: " + label) }
    }
    @MainActor static func testUploadRejection(_ status: Int, _ api: OneDriveClient, small: URL, large: URL) async throws {
        let information = status == 403 ? ("OpenCommander.Cloud", 403, "history_error_permission", "accessDenied")
            : (NSPOSIXErrorDomain, Int(EDQUOT), "history_error_space", "insufficientStorage")
        for (source, acceptSession) in [(small, false), (large, false), (large, true)] {
            var quotaRequests: [URLRequest] = []
            MockMicrosoft.handler = { request in
                quotaRequests.append(request)
                if acceptSession, request.url?.host == "graph.microsoft.com" {
                    return (200, #"{"uploadUrl":"https://upload.example/quota-fixture"}"#)
                }
                return (status, """
                    {"error":{"code":"\(information.3)","message":"fixture-sensitive-provider-detail"}}
                    """)
            }
            let originalSource = try OneDriveClient.localSnapshot(source)
            do {
                try await api.upload(source, parent: nil)
                fatalError("A denied upload falsely completed")
            } catch {
                let saved = try JSONEncoder().encode(HistoryFailure(error))
                let failure = try JSONDecoder().decode(HistoryFailure.self, from: saved)
                check(failure.domain == information.0 && failure.code == information.1 &&
                      failure.message == L10n.get(information.2), "HTTP \(status) lost the localized reason")
                check(!String(decoding: saved, as: UTF8.self).contains("fixture-sensitive-provider-detail"),
                      "Upload history retained the provider message")
            }
            check(quotaRequests.count == (acceptSession ? 2 : 1), "The rejection caused another write")
            let retainedSource = try OneDriveClient.localSnapshot(source)
            check(retainedSource == originalSource, "Rejection changed source identity or content")
            if acceptSession {
                check(quotaRequests.last?.value(forHTTPHeaderField: "Authorization") == nil,
                      "Quota response from upload host must not involve the Graph bearer")
            }
        }
        print("PASS OneDrive HTTP \(status) stops both upload sizes and preserves the source")
    }
    @MainActor static func streamedDownloadProgress() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        MockMicrosoft.headers = [:]
        MockMicrosoft.sendDownloadInTwoParts = true
        defer {
            MockMicrosoft.sendDownloadInTwoParts = false
            session.invalidateAndCancel()
        }
        let expected = String(repeating: "owned-progress\n", count: 64 * 1024)
        let length = Int64(expected.utf8.count)
        MockMicrosoft.handler = { request in
            if request.url!.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600}"#)
            }
            if request.url!.host == "download.example" {
                check(request.value(forHTTPHeaderField: "Authorization") == nil, "Download leaked Graph bearer")
                return (200, expected)
            }
            return (200, """
                {"id":"progress","name":"Progress.txt","size":\(length),"eTag":"fixed","@microsoft.graph.downloadUrl":"https://download.example/progress"}
                """)
        }
        let native = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens())
        let selection = OneDriveItem(id: "progress", name: "Progress.txt", size: length, folder: nil, lastModifiedDateTime: nil, eTag: "fixed")
        var observations = [Int64]()
        native.transferProgress = { _, bytes, total in
            check(total == length, "The native stream changed the expected byte count")
            observations.append(bytes)
        }
        let result = try await native.download(selection)
        defer { try? FileManager.default.removeItem(at: result.deletingLastPathComponent()) }
        let bytes = try Data(contentsOf: result)
        guard observations.first == 0, observations.last == length,
              observations.dropFirst().dropLast().contains(where: { $0 > 0 && $0 < length }) else {
            throw NSError(domain: "Expected native progress during the content download before verification", code: 1)
        }
        check(observations == observations.sorted() && bytes == Data(expected.utf8), "Native progress or downloaded content differed")
        print("PASS OneDrive URLSession streamed bytes are reported before verified completion")

        observations.removeAll()
        let cancelled = Task { try await native.download(selection) }
        for _ in 0..<55 where !observations.contains(where: { $0 > 0 }) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let wasReading = observations.last.map { $0 > 0 && $0 < length } == true
        cancelled.cancel()
        do {
            let unintended = try await cancelled.value
            try? FileManager.default.removeItem(at: unintended.deletingLastPathComponent())
            throw NSError(domain: "Cancelled native stream produced a staged result", code: 1)
        } catch let error as URLError where error.code == .cancelled {}
        guard wasReading, !observations.contains(length) else {
            throw NSError(domain: "Cancelled native stream lacked intermediate progress or reported completion", code: 1)
        }
        print("PASS cancelling an in-flight OneDrive download reports no verified result")

        let progress = AsyncStream<Int64>.makeStream()
        var limits = OnlinePreviewLimits(maximumBytes: length, timeout: 4, stallTimeout: 2)
        limits.reportProgress = { bytes, total in
            check(total == length, "Preview progress changed the expected byte count")
            progress.continuation.yield(bytes)
        }
        let preview = Task {
            defer { progress.continuation.finish() }
            return try await native.downloadPreview(selection, limits: limits)
        }
        var intermediate = false
        for await bytes in progress.stream where bytes > 0 && bytes < length - 1 {
            intermediate = true
        }
        let finished = try await preview.value
        defer { try? FileManager.default.removeItem(at: finished.deletingLastPathComponent()) }
        let previewBytes = try Data(contentsOf: finished)
        check(intermediate && previewBytes == Data(expected.utf8), "Native preview omitted intermediate progress or changed bytes")
        print("PASS OneDrive preview reports intermediate URLSession progress and preserves verified bytes")
    }
    @MainActor static func listingFacetCase() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let api = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens())
        var projected = Set<String>()
        MockMicrosoft.handler = { request in
            if request.url!.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600}"#)
            }
            if request.url!.path.hasSuffix("/items/own-file") {
                return (200, #"{"id":"own-file","name":"Own.txt","size":54,"file":{"mimeType":"text/plain"},"createdDateTime":"2023-11-14T22:13:20Z","lastModifiedDateTime":"2023-11-15T00:00:00Z"}"#)
            }
            projected = Set((URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "$select" }?.value ?? "").split(separator: ",").map(String.init))
            let rows: [[String: Any]] = [
                ["id": "own-file", "name": "Own.txt", "file": [:], "size": 54, "parentReference": ["id": "own-parent", "driveId": "own-drive"]],
                ["id": "own-folder", "name": "Folder", "folder": [:], "parentReference": ["id": "own-parent", "driveId": "own-drive"]]
            ]
            let data = try JSONSerialization.data(withJSONObject: ["value": rows.map { $0.filter { projected.contains($0.key) } }])
            return (200, String(decoding: data, as: UTF8.self))
        }
        let rows = try await api.children()
        guard let file = rows.first(where: { $0.id == "own-file" }), file.file != nil, !file.isFolder,
              file.parentReference?.id == "own-parent", rows.first(where: { $0.id == "own-folder" })?.isFolder == true,
              Set(["file", "folder", "root", "deleted", "remoteItem", "parentReference"]).isSubset(of: projected) else {
            throw NSError(domain: "Native listing omitted required typed file or safety facets; durable UI admission is bypassed", code: 1)
        }
        print("PASS native listing projection preserves typed file/folder, parent and safety facets for queued UI admission")
        let properties = try await api.metadata(file.id)
        check(properties.file?.mimeType == "text/plain" &&
              properties.createdDateTime == "2023-11-14T22:13:20Z" &&
              properties.lastModifiedDateTime == "2023-11-15T00:00:00Z" &&
              file.file?.mimeType == nil && file.createdDateTime == nil,
              "fresh properties preserve provider MIME and distinct dates; absent metadata stays unknown")
        print("PASS native properties decode fresh content type, creation and modification dates")
    }
    @MainActor static func snapshotListingCase() async throws {
        for count in [20, 40, 200] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [MockMicrosoft.self]
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            let api = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens())
            var requests = 0, revision = 1, missingTag = false, foreignChild = false
            func row(_ id: String, folder: Bool, tag: Bool = true) -> [String: Any] {
                var value: [String: Any] = ["id": id, "name": id, folder ? "folder" : "file": [:]]
                if tag { value["eTag"] = "v" + String(id == "leaf-0" ? revision : 1) }
                return value
            }
            MockMicrosoft.handler = { request in
                if request.url!.host == "login.microsoftonline.com" { return (200, #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600}"#) }
                requests += 1
                guard request.httpMethod == "GET" else { throw NSError(domain: "Snapshot mutated provider", code: 1) }
                let path = request.url!.path
                let response: [String: Any]
                if path.hasSuffix("/source/children") { response = ["value": [row("branch", folder: true)]] }
                else if path.hasSuffix("/branch/children") {
                    var rows = (0..<count).map { row("leaf-" + String($0), folder: false, tag: !(missingTag && $0 == 0)) }
                    if foreignChild { rows[0] = row("replacement-id", folder: false) }
                    response = ["value": rows]
                } else if path.hasSuffix("/source") { response = row("source", folder: true) }
                else if path.hasSuffix("/branch") { response = row("branch", folder: true) }
                else if let name = path.split(separator: "/").last { response = row(String(name), folder: false) }
                else { throw NSError(domain: "Unexpected snapshot path", code: 1) }
                return (200, String(decoding: try JSONSerialization.data(withJSONObject: response), as: UTF8.self))
            }
            let selected = try JSONDecoder().decode(OneDriveItem.self, from: JSONSerialization.data(withJSONObject: row("source", folder: true)))
            let first = try await api.remoteSnapshot(selected)
            guard first.count == count + 2, requests <= 3 else { throw NSError(domain: "Wide native snapshot redundantly fetched child metadata: \(requests) requests for \(count) files", code: 1) }
            revision = 2
            let edited = try await api.remoteSnapshot(selected)
            guard edited["leaf-0"] != first["leaf-0"] else { throw NSError(domain: "Fresh listed child revision ignored", code: 1) }
            missingTag = true; let before = requests
            guard try await api.remoteSnapshot(selected) == edited, requests - before == 4 else { throw NSError(domain: "Missing listed tag did not use fresh metadata fallback", code: 1) }
            foreignChild = true
            let substituted = try await api.remoteSnapshot(selected)
            guard substituted["leaf-0"] == nil, substituted["replacement-id"] != nil else { throw NSError(domain: "Substituted child raw ID was lost", code: 1) }
            print("PASS native revision-map wide \(count): bounded listing requests, fresh child edit/substitution and missing-tag metadata fallback; no mutations/downloads")
        }
    }
    @MainActor static func monotonicDeadlineCase() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel(); MockMicrosoft.headers = [:] }
        var elapsed: TimeInterval = 100
        var reads = 0
        let api = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens(),
            retrySleep: { _ in elapsed += 31 }, monotonicNow: { elapsed })
        MockMicrosoft.headers = ["Retry-After": "2"]
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture-access","expires_in":3600}"#)
            }
            reads += 1
            return reads == 1 ? (503, "{}") : (200, #"{"value":[]}"#)
        }
        var refused = false
        do { _ = try await api.children() } catch { refused = true }
        guard refused && reads == 1 else {
            throw NSError(domain: "OneDriveDeadlineTest", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Read continued beyond elapsed 30-second budget: \(reads) Graph requests"])
        }
        print("PASS OneDrive elapsed retry budget refuses another Graph request after 31 seconds")

        reads = 0
        MockMicrosoft.handler = { _ in
            reads += 1; elapsed += 31
            return (200, #"{"value":[]}"#)
        }
        refused = false
        do { _ = try await api.children() } catch { refused = true }
        check(refused && reads == 1, "Late successful read escaped its elapsed budget")
        print("PASS late Graph success is not published after the read budget expires")

        reads = 0
        var pageTimeouts: [TimeInterval] = []
        MockMicrosoft.handler = { request in
            reads += 1
            pageTimeouts.append(request.timeoutInterval)
            if reads == 1 {
                elapsed += 20
                return (200, #"{"value":[{"id":"first","name":"First.txt"}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/me/drive/root/children?$skiptoken=next"}"#)
            }
            elapsed += 11
            return (200, #"{"value":[{"id":"second","name":"Second.txt"}]}"#)
        }
        refused = false
        do { _ = try await api.children() }
        catch { refused = (error as NSError).localizedDescription == "cloud_timeout" }
        guard refused && pageTimeouts == [30, 10] else {
            throw NSError(domain: "OneDriveDeadlineTest", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Continuation exceeded the folder deadline; page timeouts: \(pageTimeouts)"])
        }
        print("PASS Graph continuation uses the remaining folder budget and refuses an incomplete late listing")

        let lateListing = MockMicrosoft.handler!
        MockMicrosoft.handler = { _ in (200, #"{"value":[{"id":"cached","name":"Cached.txt"}]}"#) }
        _ = try await api.browserListing(of: "paged")
        MockMicrosoft.handler = lateListing
        reads = 0
        let cached = try await api.browserListing(of: "paged")
        check(cached.items.map(\.id) == ["cached"] && cached.cachedAt != nil &&
              cached.retryAfter == 10 && reads == 2, "Late page displaced the last complete cached folder")
        _ = try await api.browserListing(of: "paged")
        check(reads == 2, "Refresh during the folder timeout cooldown repeated network calls")
        elapsed += 10
        MockMicrosoft.handler = { _ in (200, #"{"value":[{"id":"fresh","name":"Fresh.txt"}]}"#) }
        let updated = try await api.browserListing(of: "paged")
        check(updated.items.map(\.id) == ["fresh"] && updated.cachedAt == nil,
              "A new complete listing did not replace the fallback after its cooldown")
        print("PASS paged Graph timeout preserves only the previous complete listing and recovers after cooldown")

        MockMicrosoft.handler = { _ in
            elapsed += 29.75
            return (200, #"{"value":[],"@odata.nextLink":"https://graph.microsoft.com/v1.0/me/drive/root/children?$skiptoken=stall"}"#)
        }
        MockMicrosoft.stall = { $0.url?.query == "$skiptoken=stall" }
        let began = ProcessInfo.processInfo.systemUptime
        refused = false
        do { _ = try await api.children() }
        catch { refused = (error as NSError).localizedDescription == "cloud_timeout" }
        MockMicrosoft.stall = nil
        check(refused && ProcessInfo.processInfo.systemUptime - began < 2,
              "A stalled Graph response was not actively cancelled at the folder deadline")
        print("PASS Graph watchdog cancels a stalled continuation within its remaining quarter second")

        // A worker must inherit the same timing domain, not silently return to
        // calendar deadlines when browsing hands an operation to a transfer.
        reads = 0
        MockMicrosoft.handler = { _ in
            reads += 1
            return reads == 1 ? (503, "{}") : (200, #"{"value":[]}"#)
        }
        refused = false
        do { _ = try await api.independentTransferClient().children() } catch { refused = true }
        check(refused && reads == 1, "Independent worker lost the monotonic timing domain")
        print("PASS independent transfer client retains the elapsed retry budget")

        var waits: [TimeInterval] = [], timeouts: [TimeInterval] = []
        let listingAPI = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens(),
            retrySleep: { waits.append($0); elapsed += $0 }, monotonicNow: { elapsed })
        MockMicrosoft.headers = ["Retry-After": "7"]
        reads = 0
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture-access","expires_in":3600}"#)
            }
            reads += 1; timeouts.append(request.timeoutInterval)
            return reads < 3 ? (503, "{}") : (200, #"{"value":[{"id":"old","name":"Old.txt"}]}"#)
        }
        let original = try await listingAPI.browserListing(of: "warm")
        check(waits == [7, 7] && timeouts == [30, 23, 16], "Graph attempt timeouts do not share one elapsed budget")
        MockMicrosoft.headers = ["Retry-After": "47"]
        MockMicrosoft.handler = { _ in reads += 1; return (503, "{}") }
        let warm = try await listingAPI.browserListing(of: "warm")
        let firstFailureReads = reads
        elapsed += 43
        let remaining = try await listingAPI.browserListing(of: "warm")
        check(remaining.retryAfter == 4 && remaining.cachedAt == warm.cachedAt && remaining.items.map(\.id) == ["old"] &&
              remaining.warning?.contains("HTTP 503") == true && reads == firstFailureReads,
              "Elapsed warm cooldown reset its status, timestamp, request count or deadline")
        elapsed += 4
        MockMicrosoft.handler = { _ in reads += 1; return (200, #"{"value":[{"id":"new","name":"New.txt"}]}"#) }
        let fresh = try await listingAPI.browserListing(of: "warm")
        check(fresh.cachedAt == nil && fresh.items.map(\.id) == ["new"] && reads == firstFailureReads + 1 && original.cachedAt == nil,
              "Warm folder failed to recover at its original elapsed deadline")
        print("PASS elapsed warm cooldown preserves HTTP503, cache timestamp and remaining wait; exact deadline recovers")

        MockMicrosoft.handler = { _ in reads += 1; return (503, "{}") }
        let beforeCold = reads
        for expectedWait: TimeInterval in [47, 4] {
            var observed = false
            do { _ = try await listingAPI.browserListing(of: "cold") }
            catch OneDriveFailure.temporarilyUnavailable(let status, let delay) {
                observed = status == 503 && delay == expectedWait
            }
            check(observed, "Cold elapsed cooldown changed HTTP503 or remaining wait")
            if expectedWait == 47 { elapsed += 43 }
        }
        check(reads == beforeCold + 1, "Cold refresh sent another request during cooldown")
        elapsed += 300
        var expiredCacheRefused = false
        do { _ = try await listingAPI.browserListing(of: "warm") }
        catch OneDriveFailure.temporarilyUnavailable { expiredCacheRefused = true }
        check(expiredCacheRefused, "Cache older than 300 elapsed seconds was still exposed")
        print("PASS elapsed cold cooldown sends one request; expired warm cache cannot hide a new outage")

        MockMicrosoft.handler = { _ in reads += 1; return (200, #"{"value":[{"id":"before","name":"Before.txt"}]}"#) }
        _ = try await listingAPI.browserListing(of: "long-outage")
        let beforeOutage = reads
        var retryBudget = DirectoryListingRetry()
        MockMicrosoft.handler = { _ in reads += 1; return (503, "{}") }
        for round in 0...3 {
            let listing = try await listingAPI.browserListing(of: "long-outage")
            check(listing.cachedAt != nil && listing.items.map(\.id) == ["before"] &&
                  reads == beforeOutage + round + 1, "Each permitted retry must send one request and retain the marked listing")
            let wait = retryBudget.nextDelay(providerDelay: listing.retryAfter ?? 0)
            check(wait == (round < 3 ? 47 : nil), "Automatic retry did not honor the server delay and request limit")
            elapsed += wait ?? 0
        }
        elapsed += 47
        MockMicrosoft.handler = { _ in reads += 1; return (200, #"{"value":[{"id":"after","name":"After.txt"}]}"#) }
        let recovered = try await listingAPI.browserListing(of: "long-outage")
        check(recovered.cachedAt == nil && recovered.items.map(\.id) == ["after"] && reads == beforeOutage + 5,
              "Manual retry after the budget is exhausted must recover the fresh listing")
        print("PASS repeated Graph HTTP503 stops after three scheduled retries; explicit refresh recovers")

        MockMicrosoft.headers = [:]
        MockMicrosoft.handler = { _ in
            reads += 1
            return (200, #"{"value":[{"id":"initial-500","name":"Initial.txt"}]}"#)
        }
        _ = try await listingAPI.browserListing(of: "http500")

        MockMicrosoft.headers = ["Retry-After": "47"]
        let beforeCooldown500 = reads
        MockMicrosoft.handler = { _ in reads += 1; return (500, "{}") }
        let fallback500 = try await listingAPI.browserListing(of: "http500")
        elapsed += 43
        let remaining500 = try await listingAPI.browserListing(of: "http500")
        check(fallback500.cachedAt != nil && fallback500.retryAfter == 47, "Missing Graph HTTP500 cache date or cooldown")
        check(remaining500.cachedAt == fallback500.cachedAt && remaining500.retryAfter == 4, "Graph HTTP500 cooldown changed")
        check(remaining500.warning?.contains("HTTP 500") == true, "Missing Graph HTTP500 warning")
        check(remaining500.items.map(\.id) == ["initial-500"] && reads == beforeCooldown500 + 1,
              "Graph HTTP500 fallback must keep its rows without another request")
        do {
            _ = try await listingAPI.browserListing(of: "http500-cold")
            fatalError("Graph HTTP500 returned a listing without a cache")
        } catch OneDriveFailure.temporarilyUnavailable(let status, let delay) {
            check(status == 500 && delay == 47 && reads == beforeCooldown500 + 2,
                  "Cold Graph HTTP500 must retain the retry status and delay")
        }
        elapsed += 4
        MockMicrosoft.handler = { _ in reads += 1; return (200, #"{"value":[{"id":"new-500","name":"Fresh.txt"}]}"#) }
        let fresh500 = try await listingAPI.browserListing(of: "http500")
        check(fresh500.cachedAt == nil && fresh500.retryAfter == nil &&
              fresh500.items.map(\.id) == ["new-500"] && reads == beforeCooldown500 + 3,
              "Graph HTTP500 recovery did not replace the dated list")
        print("PASS Graph HTTP500 preserves marked warm cache and gives cold readers a bounded error")
    }

    @MainActor static func deviceLoginErrors() async throws {
        let originalLanguage = L10n.currentLanguage
        L10n.currentLanguage = "de"
        defer { L10n.currentLanguage = originalLanguage }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let store = MemoryTokens()
        let savedToken = store.value
        let api = OneDriveClient(clientID: UUID().uuidString, session: session, store: store)
        let fixture = "private-test-field"
        let invalidCode = "Der Microsoft-Anmeldecode ist ungültig oder abgelaufen. Starte die Anmeldung erneut."
        let cases = [
            ("authorization_declined", L10n.get("cloud_oauth_denied")),
            ("expired_token", invalidCode),
            ("bad_verification_code", invalidCode),
            ("invalid_client", L10n.get("cloud_oauth_client_invalid")),
            (fixture, L10n.get("cloud_request_failed")),
        ]
        for (responseCode, expected) in cases {
            let response = try JSONSerialization.data(withJSONObject: [
                "error": responseCode, "error_description": fixture
            ])
            MockMicrosoft.handler = { request in
                if request.url?.path.hasSuffix("/devicecode") == true, responseCode != "invalid_client" {
                    return (200, #"{"device_code":"test-attempt","user_code":"TEST","verification_uri":"https://microsoft.com/devicelogin","expires_in":30,"interval":1}"#)
                }
                return (400, String(decoding: response, as: UTF8.self))
            }
            do {
                let attempt = try await api.beginLogin()
                try await api.completeLogin(attempt)
                throw NSError(domain: "Device login unexpectedly succeeded", code: 1)
            } catch {
                guard HistoryFailure.presentation(error) == expected &&
                      HistoryFailure(error).accountAction == nil &&
                      !(error as NSError).localizedDescription.contains(fixture) else {
                    throw NSError(domain: "Device login rejection did not produce the expected safe German message", code: 1)
                }
            }
            check(store.value == savedToken, "Failed sign-in must preserve the existing refresh token")
        }
        let expired = OneDriveDeviceCode(device_code: "expired", user_code: "EXPIRED",
            verification_uri: "https://microsoft.com/devicelogin", expires_in: 0, interval: 1)
        MockMicrosoft.handler = { _ in fatalError("Expired device code must not contact Microsoft") }
        do {
            try await api.completeLogin(expired)
            throw NSError(domain: "The expired device code was accepted", code: 1)
        } catch {
            check(HistoryFailure.presentation(error) == invalidCode && HistoryFailure(error).accountAction == nil,
                  "A locally expired device code must provide sign-in guidance")
        }
        MockMicrosoft.handler = { request in
            if request.url?.path.hasSuffix("/devicecode") == true {
                return (200, #"{"device_code":"short-lived","user_code":"TEST","verification_uri":"https://microsoft.com/devicelogin","expires_in":2,"interval":1}"#)
            }
            return (200, #"{"access_token":"late-access","refresh_token":"late-refresh","expires_in":3600}"#)
        }
        let pollLock = NSLock()
        var tokenPollStarted = false
        MockMicrosoft.deferResponse = { request, reply in
            guard request.url?.path.hasSuffix("/token") == true else { return false }
            pollLock.withLock { tokenPollStarted = true }
            DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: DispatchWorkItem(block: reply))
            return true
        }
        defer { MockMicrosoft.deferResponse = nil }
        let shortLived = try await api.beginLogin()
        let started = ContinuousClock.now
        do {
            try await api.completeLogin(shortLived)
            throw NSError(domain: "A token response arriving after its attempt expired was accepted", code: 1)
        } catch {
            guard HistoryFailure.presentation(error) == invalidCode else { throw error }
        }
        check(pollLock.withLock { tokenPollStarted }, "The delayed reply test did not reach the token endpoint")
        check(started.duration(to: .now) < .seconds(3), "A stalled token poll outlived its device-code deadline")
        check(store.value == savedToken, "A response arriving after device-code expiry replaced the saved login")

        MockMicrosoft.deferResponse = nil
        MockMicrosoft.handler = { request in
            guard request.url?.path.hasSuffix("/devicecode") == true else {
                fatalError("A device code that expired before polling must not contact the token endpoint")
            }
            return (200, #"{"device_code":"unopened","user_code":"TEST","verification_uri":"https://microsoft.com/devicelogin","expires_in":2,"interval":1}"#)
        }
        let unopened = try await api.beginLogin()
        try await Task.sleep(for: .milliseconds(2_100))
        do {
            try await api.completeLogin(unopened)
            throw NSError(domain: "Waiting before opening the browser renewed the device-code lifetime", code: 1)
        } catch {
            guard HistoryFailure.presentation(error) == invalidCode else { throw error }
        }
        check(store.value == savedToken, "An expired unopened device code replaced the saved login")
        print("PASS device login denial, expiry and invalid registration are localized; unknown detail stays private and saved login survives")
    }

    @MainActor static func previewDeadlineIndependentOfTransport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-PreviewDeadline-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let originalDirectory = root.appendingPathComponent("Original")
        let replacementDirectory = root.appendingPathComponent("Replacement")
        try FileManager.default.createDirectory(at: originalDirectory, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: replacementDirectory, withIntermediateDirectories: false)
        let lateURL = originalDirectory.appendingPathComponent("Old.txt")
        let nextURL = replacementDirectory.appendingPathComponent("New.txt")
        let control = root.appendingPathComponent("Keep.txt")
        let expected = Data("preview control".utf8)
        try expected.write(to: control)
        try expected.write(to: nextURL)
        for cancel in [false, true] {
            if !FileManager.default.fileExists(atPath: originalDirectory.path) {
                try FileManager.default.createDirectory(at: originalDirectory, withIntermediateDirectories: false)
            }
            try expected.write(to: lateURL)
            let limits = OnlinePreviewLimits(maximumBytes: 1024, timeout: cancel ? 10 : 0.08, stallTimeout: 1)
            var reply: CheckedContinuation<URL, Never>?
            var received: Result<URL, Error>?
            let pending = Task { @MainActor in
                do {
                    let result = try await limits.run { _ in await withCheckedContinuation { reply = $0 } }
                    received = .success(result)
                } catch { received = .failure(error) }
            }
            while reply == nil && received == nil { try await Task.sleep(for: .milliseconds(5)) }
            guard let reply else { throw NSError(domain: "Preview test provider never started", code: 1) }
            if cancel { pending.cancel() }
            let readyBy = ContinuousClock.now.advanced(by: .seconds(0.75))
            while received == nil && ContinuousClock.now < readyBy { try await Task.sleep(for: .milliseconds(5)) }
            let finishedBeforeReply = received != nil
            let next = try await OnlinePreviewLimits(maximumBytes: 1024, timeout: 1, stallTimeout: 1).run { _ in nextURL }
            reply.resume(returning: lateURL)
            await pending.value
            guard finishedBeforeReply else {
                throw NSError(domain: "Preview timeout or cancellation waited for a provider that did not acknowledge cancellation", code: 1)
            }
            guard case .failure(let failure)? = received,
                  cancel ? failure is CancellationError : failure.localizedDescription == L10n.get("preview_timeout") else {
                throw NSError(domain: "Preview did not report the expected cancellation or timeout", code: 1)
            }
            let cleanupBy = ContinuousClock.now.advanced(by: .seconds(1))
            while FileManager.default.fileExists(atPath: originalDirectory.path) && ContinuousClock.now < cleanupBy {
                try await Task.sleep(for: .milliseconds(5))
            }
            check(!FileManager.default.fileExists(atPath: originalDirectory.path) && next == nextURL,
                  "Late preview remained or replaced the next preview")
            let nextContents = try Data(contentsOf: next), controlContents = try Data(contentsOf: control)
            check(nextContents == expected && controlContents == expected, "Late preview cleanup affected another file")
        }
        print("PASS preview timeout and cancellation return before transport acknowledgement, next preview succeeds, late staging is discarded")
    }

    @MainActor static func previewWatchdogFailsBeforeTransportReply() async throws {
        let dateOnly = try JSONDecoder().decode(OneDriveItem.self, from: Data(#"{"id":"image","name":"Fixture.png","size":3,"lastModifiedDateTime":"2026-01-01T00:00:00Z"}"#.utf8))
        let tagged = try JSONDecoder().decode(OneDriveItem.self, from: Data(#"{"id":"image","name":"Fixture.png","size":3,"eTag":"provider-version"}"#.utf8))
        check(dateOnly.thumbnailCacheVersion == nil && tagged.thumbnailCacheVersion == "provider-version",
              "Thumbnail caching must distinguish provider revisions from timestamps")
        let profile = RemoteConnection(id: UUID().uuidString, name: "Versioned thumbnail fixture", scheme: "ftp",
                                       host: "fixture.invalid", port: 21, user: "fixture", root: "/", keyPath: "")
        let modification = "2026-01-01T00:00:00Z"
        var providerRevision = "revision-one"
        let versionedClient = RemoteFileClient(profile, transport: { _, _, _, _, _, _, _, reply in
            let row = RemoteDirectoryItem(name: "Fixture.png", directory: false, size: 3, modified: modification,
                fingerprint: providerRevision, providerID: "fixed-id", hasContentHash: false, providerRevision: providerRevision)
            do { reply(try JSONEncoder().encode([row]), nil) } catch { reply(nil, error as NSError) }
        }, password: { nil })
        let firstVersion = try await versionedClient.children(of: nil)[0]
        let sameVersion = try await versionedClient.children(of: nil)[0]
        providerRevision = "revision-two"
        let newVersion = try await versionedClient.children(of: nil)[0]
        check(firstVersion.thumbnailCacheVersion == "revision-one" &&
              firstVersion.thumbnailCacheVersion == sameVersion.thumbnailCacheVersion,
              "A stable provider revision must cache repeated reads")
        check(firstVersion.id == newVersion.id && firstVersion.size == newVersion.size &&
              firstVersion.lastModifiedDateTime == newVersion.lastModifiedDateTime,
              "The fixture must change only the provider revision")
        check(newVersion.thumbnailCacheVersion == "revision-two",
              "A changed provider revision must invalidate the cached thumbnail")
        let listing = try JSONEncoder().encode([
            RemoteDirectoryItem(name: "Fixture.png", directory: false, size: 3, modified: "2026-01-01T00:00:00Z")
        ])
        for (oversized, thumbnail) in [(false, false), (true, false), (false, true)] {
            let profile = RemoteConnection(id: UUID().uuidString, name: "Preview watchdog test", scheme: "ftp",
                                           host: "fixture.invalid", port: 21, user: "fixture", root: "/", keyPath: "")
            var reply: ((Data?, NSError?) -> Void)?
            var output: URL?
            var cancelledIDs: [String] = []
            var requestID: String?
            let client = RemoteFileClient(profile, transport: { id, _, _, operation, _, _, url, completion in
                if operation == "list" {
                    completion(listing, nil)
                } else if operation == "download", let url {
                    if oversized {
                        do { try Data(repeating: 65, count: 1024).write(to: url) }
                        catch { completion(nil, error as NSError); return }
                    }
                    requestID = id
                    output = url
                    reply = completion
                } else {
                    completion(nil, NSError(domain: "Unexpected preview test operation", code: 1))
                }
            }, cancel: { id in Task { @MainActor in cancelledIDs.append(id) } }, password: { nil })
            let item = try await client.children(of: nil)[0]
            check(item.thumbnailVersion != nil && item.thumbnailCacheVersion == nil,
                  "A synthetic revision must still verify a download without caching its thumbnail")
            let limits = OnlinePreviewLimits(maximumBytes: 3, timeout: 10, stallTimeout: oversized ? 5 : 0.05,
                                             isThumbnail: thumbnail)
            var received: Result<URL, Error>?
            let pending = Task { @MainActor in
                do { received = .success(try await client.downloadPreview(item, limits: limits)) }
                catch { received = .failure(error) }
            }
            let requestBy = ContinuousClock.now.advanced(by: .seconds(1))
            while reply == nil && received == nil && ContinuousClock.now < requestBy {
                try await Task.sleep(for: .milliseconds(5))
            }
            guard let reply, let output, let requestID else {
                pending.cancel()
                throw NSError(domain: "Preview fixture did not start an owned download", code: 1)
            }
            let directory = output.deletingLastPathComponent()
            let alertBy = ContinuousClock.now.advanced(by: .seconds(0.75))
            while (thumbnail || received == nil || cancelledIDs.isEmpty) && ContinuousClock.now < alertBy {
                try await Task.sleep(for: .milliseconds(5))
            }
            let reportedBeforeReply = received != nil
            let retainedWhileWriting = FileManager.default.fileExists(atPath: directory.path)
            reply(Data(), nil)
            await pending.value
            let cleanupBy = ContinuousClock.now.advanced(by: .seconds(1))
            while FileManager.default.fileExists(atPath: directory.path) && ContinuousClock.now < cleanupBy {
                try await Task.sleep(for: .milliseconds(5))
            }
            guard reportedBeforeReply != thumbnail else {
                let reason = thumbnail ? "Thumbnail released its slot before transport acknowledgement"
                    : "Preview stall or size error waited for the download transport"
                throw NSError(domain: reason, code: 1)
            }
            let expected = oversized ? L10n.get("preview_size_limit", Int64(0)) : L10n.get("preview_timeout")
            guard case .failure(let error)? = received, error.localizedDescription == expected else {
                throw NSError(domain: "Preview watchdog lost the actual error", code: 1)
            }
            check(retainedWhileWriting && !FileManager.default.fileExists(atPath: directory.path) &&
                  cancelledIDs == [requestID], "Preview watchdog did not keep staging until the only cancelled request returned")
        }
        print("PASS preview stall and size checks report before transport reply, cancel only that request and clean up after its acknowledgement")
        print("PASS thumbnails retain the shared slot until the same cancelled transport has stopped")
    }

    @MainActor static func nativePreviewCancellation() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let id = "00000000-0000-0000-0000-000000000001"
        let contentURL = URL(string: "https://download.example/preview-cancel")!
        let observation = NSLock()
        var started = false
        var stopped = false
        MockMicrosoft.stall = { request in
            guard request.url == contentURL else { return false }
            check(request.value(forHTTPHeaderField: "Authorization") == nil,
                  "Preview download URL must not receive Graph bearer")
            observation.withLock { started = true }
            return true
        }
        MockMicrosoft.didStop = { request in
            if request.url == contentURL { observation.withLock { stopped = true } }
        }
        defer {
            MockMicrosoft.stall = nil
            MockMicrosoft.didStop = nil
        }
        MockMicrosoft.handler = { request in
            if request.url!.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600}"#)
            }
            return (200, #"{"id":"cancel-preview","name":"Cancel.png","size":3,"eTag":"same","@microsoft.graph.downloadUrl":"https://download.example/preview-cancel"}"#)
        }
        let reader = OneDriveClient(clientID: id, session: session, store: MemoryTokens())
        let item = OneDriveItem(id: "cancel-preview", name: "Cancel.png", size: 3, folder: nil,
                                lastModifiedDateTime: nil, eTag: "same")
        let preview = Task {
            try await reader.downloadPreview(item, limits: .init(maximumBytes: 3, timeout: 15, stallTimeout: 10))
        }
        defer { preview.cancel() }
        let startBy = ContinuousClock.now.advanced(by: .seconds(3))
        while !observation.withLock({ started }) && ContinuousClock.now < startBy {
            try await Task.sleep(for: .milliseconds(10))
        }
        check(observation.withLock { started && !stopped }, "URLSession preview did not start and stall")
        preview.cancel()
        do {
            let downloaded = try await preview.value
            try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent())
            fatalError("A cancelled URLSession preview published a file")
        } catch {
            check(error is CancellationError, "Foreground preview cancellation returned the wrong failure")
        }
        let stopBy = ContinuousClock.now.advanced(by: .seconds(2))
        while !observation.withLock({ stopped }) && ContinuousClock.now < stopBy {
            try await Task.sleep(for: .milliseconds(10))
        }
        check(observation.withLock { stopped }, "Cancelling the foreground preview did not stop URLSession")
        print("PASS cancelling a stalled OneDrive preview stops the native URLSession content task")
    }

    @MainActor static func nativeRootAliasesShareListing() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let lock = NSLock()
        var replies: [() -> Void] = []
        MockMicrosoft.deferResponse = { request, reply in
            guard request.url?.path.hasSuffix("/children") == true else { return false }
            lock.withLock { replies.append(reply) }
            return true
        }
        defer { MockMicrosoft.deferResponse = nil }
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600}"#)
            }
            if request.url?.path.hasSuffix("/children") == true {
                return (200, #"{"value":[{"id":"item","name":"Test.txt","size":5,"parentReference":{"id":"verified-root","driveId":"test-drive"}}]}"#)
            }
            return (200, #"{"id":"verified-root","name":"root","folder":{},"root":{},"parentReference":{"driveId":"test-drive"}}"#)
        }
        let tokens = MemoryTokens()
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: tokens)
        let root = try await client.metadata()
        let a = Task { try await client.browserListing(of: nil) }
        let b = Task { try await client.browserListing(of: root.id) }
        defer { a.cancel(); b.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while lock.withLock({ replies.isEmpty }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        // Keep the response open while the other waiter may join its request.
        try await Task.sleep(for: .milliseconds(100))
        let pending = lock.withLock { replies }
        for reply in pending { reply() }
        guard pending.count == 1 else {
            throw OneDriveFailure.message("Expected one Graph root children request, got \(pending.count)")
        }
        let (first, second) = try await (a.value, b.value)
        check(first.items.map(\.id) == ["item"] && second.items.map(\.id) == ["item"],
              "Different root references must return the same children")
        print("PASS native OneDrive root references share one Graph request")

        try client.disconnect()
        tokens.value = "new-session-fixture"
        MockMicrosoft.deferResponse = nil
        var requestPaths = [String]()
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"new-session-access","expires_in":3600}"#)
            }
            if let path = request.url?.path { lock.withLock { requestPaths.append(path) } }
            return (200, #"{"value":[]}"#)
        }
        _ = try await client.browserListing(of: root.id)
        check(lock.withLock { requestPaths == ["/v1.0/me/drive/items/verified-root/children"] },
              "A root identity from a previous login must not rewrite a request for an explicit item")
        print("PASS native OneDrive root alias expires with its authenticated session")
    }

    @MainActor static func nativeRootAliasLearnedDuringListing() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        let lock = NSLock()
        var heldReads: [(String, () -> Void)] = []
        MockMicrosoft.deferResponse = { request, reply in
            guard let path = request.url?.path, path.hasSuffix("/children") else { return false }
            lock.withLock { heldReads.append((path, reply)) }
            return true
        }
        defer {
            MockMicrosoft.deferResponse = nil
            session.invalidateAndCancel()
        }
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture-access","expires_in":3600}"#)
            }
            if request.url?.path.hasSuffix("/children") == true {
                return (200, #"{"value":[{"id":"item","name":"Test.txt","size":5,"parentReference":{"id":"verified-root","driveId":"test-drive"}}]}"#)
            }
            return (200, #"{"id":"verified-root","name":"root","folder":{},"root":{},"parentReference":{"driveId":"test-drive"}}"#)
        }
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens())
        let explicit = Task { try await client.browserListing(of: "verified-root") }
        defer { explicit.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while lock.withLock({ heldReads.isEmpty }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        check(lock.withLock { heldReads.map(\.0) } == ["/v1.0/me/drive/items/verified-root/children"],
              "The explicit root ID must already have a pending request")
        _ = try await client.metadata()
        let root = Task { try await client.browserListing(of: nil) }
        defer { root.cancel() }
        try await Task.sleep(for: .milliseconds(150))
        let pending = lock.withLock { heldReads }
        guard pending.count == 1 else {
            throw OneDriveFailure.message("Root alias discovery duplicated a pending request (\(pending.count) requests)")
        }
        explicit.cancel()
        do {
            _ = try await explicit.value
            fatalError("A departed pane received the shared root listing")
        } catch is CancellationError {}
        for (_, reply) in pending { reply() }
        let listing = try await root.value
        check(listing.cachedAt == nil && listing.items.map(\.id) == ["item"],
              "Root pane did not receive the pending provider reply after the explicit pane left")
        print("PASS root discovery joins the pending explicit Graph read and keeps the remaining pane subscribed")
    }

    @MainActor static func nativeRootOutageAfterAliasDiscovery() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let lock = NSLock()
        var paths: [String] = []
        var offline = false
        var recovered = false
        MockMicrosoft.handler = { request in
            let url = request.url!
            if url.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture-access","expires_in":3600}"#)
            }
            if url.path.hasSuffix("/children") {
                return try lock.withLock {
                    paths.append(url.path)
                    if offline { throw URLError(.networkConnectionLost) }
                    return recovered
                        ? (200, #"{"value":[{"id":"fresh","name":"New.txt","parentReference":{"id":"verified-root"}}]}"#)
                        : (200, #"{"value":[{"id":"warm","name":"Old.txt","parentReference":{"id":"verified-root"}}]}"#)
                }
            }
            return (200, #"{"id":"verified-root","name":"root","folder":{},"root":{},"parentReference":{"driveId":"test-drive"}}"#)
        }
        var elapsed: TimeInterval = 0
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens(),
                                    monotonicNow: { elapsed })
        _ = try await client.browserListing(of: "verified-root")
        lock.withLock { offline = true }
        let explicit = try await client.browserListing(of: "verified-root")
        _ = try await client.metadata()
        let canonical = try await client.browserListing(of: nil)
        check(canonical.items.map(\.id) == ["warm"] && canonical.cachedAt == explicit.cachedAt &&
              canonical.warningKey == "cloud_request_failed" && canonical.retryAfter == explicit.retryAfter,
              "Verified aliases must share the existing stale snapshot and its retry deadline")
        let duringOutage = lock.withLock { paths }
        check(duringOutage == Array(repeating: "/v1.0/me/drive/items/verified-root/children", count: 2),
              "Root alias discovery sent a duplicate request during cooldown")

        elapsed += 11
        lock.withLock { offline = false; recovered = true }
        let fresh = try await client.browserListing(of: nil)
        check(fresh.items.map(\.id) == ["fresh"] && fresh.cachedAt == nil && fresh.warningKey == nil,
              "Reconnection must replace the stale root snapshot")
        check(lock.withLock { paths.dropFirst(2) == ["/v1.0/me/drive/root/children"] },
              "Restored root sent more than one canonical request")
        print("PASS OneDrive root alias preserves its stale snapshot and retry deadline, then returns fresh data")
    }

    @MainActor static func nativeRootListingRejectsMixedParents() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        MockMicrosoft.handler = { request in
            let url = request.url!
            if url.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture-access","expires_in":3600}"#)
            }
            if url.path.hasSuffix("/children"), url.query?.contains("$skiptoken=owned-fixture") == true {
                return (200, #"{"value":[{"id":"foreign","name":"WrongParent.txt","parentReference":{"id":"other-folder"}}]}"#)
            }
            if url.path.hasSuffix("/children") {
                return (200, #"{"value":[{"id":"local","name":"OwnFile.txt","parentReference":{"id":"verified-root"}}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/me/drive/root/children?$skiptoken=owned-fixture"}"#)
            }
            return (200, #"{"id":"verified-root","name":"root","folder":{},"root":{},"parentReference":{"driveId":"test-drive"}}"#)
        }
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens())
        func expectRejection(_ id: String?) async throws {
            do { _ = try await client.browserListing(of: id) }
            catch let error as NSError where error.domain == "OpenCommander.Cloud" && error.localizedDescription == "cloud_invalid_listing" { return }
            throw OneDriveFailure.message("Graph root listing accepted children from two different parents")
        }
        try await expectRejection(nil)
        let root = try await client.metadata()
        try await expectRejection(root.id)

        MockMicrosoft.handler = { _ in
            (200, #"{"value":[{"id":"foreign","name":"WrongParent.txt","parentReference":{"id":"other-folder"}}]}"#)
        }
        try await expectRejection(nil)
        print("PASS native Graph root rejects mixed pagination parents and a wrong parent under either root reference")
    }

    @MainActor static func largeChildOrdering() async throws {
        let range = 1...100_000
        let items = range.reversed().map { number in
            OneDriveItem(id: String(number), name: "Grüsse-日本語-\(number)", size: nil,
                         folder: number.isMultiple(of: 5) ? .init(childCount: nil) : nil,
                         lastModifiedDateTime: nil, eTag: nil)
        }
        var finished = false
        let ordering = Task {
            defer { finished = true }
            return try await OneDriveClient.sortChildren(items)
        }
        var mainActorTicks = 0
        while !finished {
            try await Task.sleep(for: .milliseconds(15))
            if !finished { mainActorTicks += 1 }
        }
        let sorted = try await ordering.value
        let expected = range.filter { $0.isMultiple(of: 5) } + range.filter { !$0.isMultiple(of: 5) }
        check(sorted.map(\.id) == expected.map(String.init), "Large Graph listing lost folder-first natural ordering")
        check(mainActorTicks > 0, "Large Graph ordering blocked the main actor")
        var started = false
        let cancelled = Task {
            started = true
            return try await OneDriveClient.sortChildren(items)
        }
        while !started { await Task.yield() }
        cancelled.cancel()
        do { _ = try await cancelled.value; fatalError("Cancelled Graph ordering returned a list") }
        catch is CancellationError {}
        print("PASS 100000 OneDrive entries sort naturally while the main actor advances (\(mainActorTicks) ticks); cancelled ordering returns no listing")
    }

    @MainActor static func productionPreviewSizeLimits() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let clientID = "00000000-0000-0000-0000-000000000001"
        let contentURL = "https://download.example/size-boundary"

        for (name, maximumMiB) in [("Budget.png", Int64(128)), ("Budget.mp4", Int64(2048))] {
            let limits = OnlinePreviewLimits.forName(name)
            let maximumBytes = maximumMiB * 1024 * 1024
            check(limits.maximumBytes == maximumBytes, "Unexpected production preview limit for \(name)")
            try limits.validate(maximumBytes)
            var metadataReads = 0
            var downloads = 0
            MockMicrosoft.handler = { request in
                if request.url!.host == "login.microsoftonline.com" {
                    return (200, #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600}"#)
                }
                metadataReads += 1
                return (200, "{\"id\":\"boundary\",\"name\":\"\(name)\",\"size\":\(maximumBytes + 1),\"eTag\":\"same\",\"@microsoft.graph.downloadUrl\":\"\(contentURL)\"}")
            }
            let reader = OneDriveClient(clientID: clientID, session: session, store: MemoryTokens(), downloadFile: { _ in
                downloads += 1
                throw URLError(.resourceUnavailable)
            })
            let expected = L10n.get("preview_size_limit", maximumMiB)
            for (listedSize, expectedMetadataReads) in [(maximumBytes + 1, 0), (maximumBytes, 1)] {
                let item = OneDriveItem(id: "boundary", name: name, size: listedSize, folder: nil,
                                        lastModifiedDateTime: nil, eTag: "same")
                do {
                    _ = try await reader.downloadPreview(item, limits: limits)
                    fatalError("Oversized preview accepted for \(name)")
                } catch {
                    check(HistoryFailure.presentation(error) == expected, "Preview reported the wrong error for \(name)")
                }
                check(metadataReads == expectedMetadataReads && downloads == 0,
                      "Preview read content despite oversized metadata for \(name)")
            }
        }
        print("PASS OneDrive production 128 MiB image and 2 GiB video preview boundaries; oversized list and refreshed metadata request no content")
    }

    @MainActor static func checkCapacity() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture","refresh_token":"fixture","expires_in":3600}"#)
            }
            check(request.httpMethod == "GET" && request.url?.path == "/v1.0/me/drive" &&
                  request.url?.query == "$select=quota", "Expected just the quota")
            return (200, #"{"quota":{"remaining":0,"used":55,"total":55}}"#)
        }
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens())
        let quota = try await client.capacity()
        check(quota.free == 0 && quota.used == 55 && quota.total == 55, "OneDrive full quota")
        print("PASS native OneDrive account capacity")
    }
    @MainActor static func main() async throws {
        try await checkCapacity()
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--file-confirmation-only"]) {
            let filenames = (1...500).map { "Fixture \($0) " + String(repeating: "界", count: 60) + "\nchild.txt" }
            let summary = FileConfirmationSummary.message(for: filenames, name: { $0 })
            let lines = summary.components(separatedBy: "\n")
            check(lines.count == 6 && lines.first?.contains("500") == true && lines.last == "… (+497)",
                  "Batch confirmation lost the total or expanded beyond three examples")
            check(lines[2...4].allSatisfy { $0.unicodeScalars.count <= 48 && $0.hasSuffix(" child.txt") },
                  "Long filenames lost their extension or introduced extra lines")
            check(FileConfirmationSummary.message(for: ["Grüsse.txt"], name: { $0 }) == "Grüsse.txt",
                  "Single ordinary filename should remain readable")
            print("PASS file confirmation stays compact for 500 long Unicode filenames and preserves count and suffixes")
            if CommandLine.arguments.count == 2 { return }
        }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--production-preview-size-limits-only"]) {
            try await productionPreviewSizeLimits()
            if CommandLine.arguments.count == 2 { return }
        }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--large-child-ordering-only"]) {
            try await largeChildOrdering()
            if CommandLine.arguments.count == 2 { return }
        }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--native-root-aliases-only"]) {
            try await nativeRootAliasesShareListing()
            try await nativeRootAliasLearnedDuringListing()
            try await nativeRootOutageAfterAliasDiscovery()
            try await nativeRootListingRejectsMixedParents()
            if CommandLine.arguments.count == 2 { return }
        }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--native-preview-cancel-only"]) {
            try await nativePreviewCancellation()
            if CommandLine.arguments.count == 2 { return }
        }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--background-auth-loss-only"]) {
            try await backgroundAuthorizationLoss()
            if CommandLine.arguments.count == 2 { return }
        }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--upload-outage-only"]) {
            do { try await OneDriveUploadOutageTest.run() }
            catch { fputs("FAIL upload outage: \(error)\n", stderr); exit(1) }
            if CommandLine.arguments.count == 2 { return }
        }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--auth-read-deadline-only"]) {
            do { try await bearerDeadlineCase() }
            catch { fputs("FAIL \(error)\n", stderr); exit(1) }
            if CommandLine.arguments.count == 2 { return }
        }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--stale-authorization-only"]) {
            do { try await outdatedGraphAuthorization() }
            catch { fputs("FAIL delayed authorization: \(error)\n", stderr); exit(1) }
            if CommandLine.arguments.count == 2 { return }
        }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--preview-watchdog-only"]) {
            do { try await previewWatchdogFailsBeforeTransportReply() }
            catch { fputs("FAIL \(error)\n", stderr); exit(1) }
            if CommandLine.arguments.count == 2 { return }
        }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--preview-deadline-only"]) {
            do { try await previewDeadlineIndependentOfTransport() }
            catch { fputs("FAIL \(error)\n", stderr); exit(1) }
            if CommandLine.arguments.count == 2 { return }
        }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--device-login-errors-only"]) {
            do { try await deviceLoginErrors() }
            catch { fputs("FAIL \(error)\n", stderr); exit(1) }
            if CommandLine.arguments.count == 2 { return }
        }
        if CommandLine.arguments.count == 1 || CommandLine.arguments.dropFirst().elementsEqual(["--streamed-progress-only"]) {
            do { try await streamedDownloadProgress() }
            catch { fputs("FAIL \(error)\n", stderr); exit(1) }
            if CommandLine.arguments.count == 2 { return }
        }
        var listingRetries = DirectoryListingRetry()
        check(listingRetries.nextDelay(providerDelay: .infinity) == nil &&
              listingRetries.nextDelay(providerDelay: 1e100) == nil &&
              listingRetries.nextDelay(providerDelay: -1) == nil,
              "Invalid or impractically long cooldown must not schedule a retry")
        check(listingRetries.nextDelay(providerDelay: 0) == 10 &&
              listingRetries.nextDelay(providerDelay: 47) == 47 &&
              listingRetries.nextDelay(providerDelay: 1) == 30 &&
              listingRetries.nextDelay(providerDelay: 1) == nil,
              "Three automatic retries per load, with Linux backoff and provider cooldown")
        listingRetries = DirectoryListingRetry()
        check(listingRetries.nextDelay(providerDelay: 10) == 10, "New directory read starts a new retry budget")
        print("PASS bounded directory retries honor provider cooldown and explicit restart")
        if CommandLine.arguments == [CommandLine.arguments[0], "--monotonic-deadline-only"] {
            do { try await monotonicDeadlineCase() }
            catch { fputs("FAIL \(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        do { try await monotonicDeadlineCase(); try await snapshotListingCase() }
        catch { fputs("FAIL \(error)\n", stderr); exit(1) }
        if CommandLine.arguments.contains("--snapshot-scaling-only") { return }
        if CommandLine.arguments == [CommandLine.arguments[0], "--listing-facets-only"] {
            do { try await listingFacetCase() }
            catch { fputs("FAIL \(error)\n", stderr); exit(1) }
            return
        }
        if CommandLine.arguments == [CommandLine.arguments[0], "--credential-race-only"] {
            do { try await credentialRaceCases() }
            catch { fputs("FAIL \(error)\n", stderr); exit(1) }
            return
        }
        if CommandLine.arguments == [CommandLine.arguments[0], "--share-account-change-only"] {
            try await shareAccountChange()
            return
        }
        try await shareAccountChange()
        try await listingFacetCase()
        try await OwnedFolderQA.run()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let store = MemoryTokens()
        let id = "00000000-0000-0000-0000-000000000001"
        let api = OneDriveClient(clientID: id, session: session, store: store)
        let requests = RequestLog()
        let file = try await listingAndMutationCases(api, store: store, session: session, requests: requests)
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-OneDriveTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let versioned = try await uploadAndMoveCases(api, id: id, session: session, fixture: fixture, file: file, requests: requests)
        try await downloadAndPreviewCases(api, store: store, id: id, session: session, fixture: fixture,
                                          file: file, versioned: versioned, requests: requests)
        try await deviceCodeAndToolCases(id: id, session: session)
        try await retryAndCacheCases(id: id, session: session, file: file)
        try await sharedReadAndCredentialCases(id: id, session: session)
    }

    final class RequestLog {
        var entries: [URLRequest] = []
    }

    @MainActor static func shareAccountChange() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let store = MemoryTokens(), lock = NSLock(), release = DispatchSemaphore(value: 0)
        let api = OneDriveClient(clientID: UUID().uuidString, session: session, store: store)
        let peer = api.independentTransferClient()
        var codeStarted = false, graphReads = 0, shareCalls = 0, tokenRequests = 0
        MockMicrosoft.handler = { request in
            if request.url?.path.hasSuffix("/devicecode") == true {
                lock.withLock { codeStarted = true }
                _ = release.wait(timeout: .now() + 3)
                return (200, #"{"device_code":"owned-switch","user_code":"FIXTURE","verification_uri":"https://microsoft.com/devicelogin","expires_in":30,"interval":1}"#)
            }
            if request.url?.host == "login.microsoftonline.com" {
                let number = lock.withLock { tokenRequests += 1; return tokenRequests }
                if number == 1 { return (200, #"{"access_token":"owned-old-access","refresh_token":"owned-old-refresh","expires_in":3600}"#) }
                return (200, #"{"access_token":"owned-new-access","refresh_token":"owned-new-refresh","expires_in":3600}"#)
            }
            if request.httpMethod == "POST" {
                lock.withLock { shareCalls += 1 }
                return (201, #"{"link":{"type":"view","scope":"anonymous","webUrl":"https://1drv.ms/fixture"}}"#)
            }
            lock.withLock { graphReads += 1 }
            let name = request.value(forHTTPHeaderField: "Authorization") == "Bearer owned-new-access" ? "new.txt" : "old.txt"
            if request.url?.path.hasSuffix("/drive/root") == true {
                return (200, #"{"id":"\#(name)-root","name":"Root","folder":{}}"#)
            }
            return (200, #"{"id":"owned-file","name":"\#(name)","eTag":"same-test-version","file":{},"parentReference":{"id":"\#(name)-root","driveId":"\#(name)-drive"}}"#)
        }
        let old = try await api.metadata("owned-file")
        let previousAccount = try await api.accountIdentity()
        let signIn = Task { try await api.beginLogin() }
        defer { release.signal(); signIn.cancel() }
        for _ in 0..<200 where !lock.withLock({ codeStarted }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        check(lock.withLock { codeStarted }, "Device-code fixture did not start")
        do { _ = try await peer.createReadOnlyShareLink(old, confirmedAccount: previousAccount); fatalError("Share crossed pending sign-in") } catch {}
        check(lock.withLock { graphReads == 2 && shareCalls == 0 }, "Pending device-code call allowed old-account Graph traffic")
        release.signal()
        let code = try await signIn.value
        try await api.completeLogin(code)
        check(store.value == "owned-new-refresh", "Successful sign-in did not install the new account")
        do { try await api.completeLogin(code); fatalError("Completed login code was reused") } catch is CancellationError {}
        check(lock.withLock { tokenRequests == 2 }, "Reused device code contacted the token endpoint")
        let current = try await peer.metadata("owned-file")
        check(current.name == "new.txt", "Peer client did not switch to the new account")
        do { _ = try await peer.createReadOnlyShareLink(old, confirmedAccount: previousAccount); fatalError("Old selection shared after account change") } catch {}
        check(lock.withLock { shareCalls == 0 }, "Stale selection mutated sharing on the new account")
        // Use current, matching metadata to ensure the old confirmation is
        // refused by account identity rather than a changed file name/version.
        do {
            _ = try await peer.createReadOnlyShareLink(current, confirmedAccount: previousAccount)
            fatalError("A matching file used a confirmation from the previous account")
        } catch { check((error as NSError).localizedDescription == "cloud_config_changed", "Stale confirmation did not report account change") }
        check(lock.withLock { shareCalls == 0 }, "Old confirmation sent a mutation under the new account")
        let confirmedAccount = try await peer.accountIdentity()
        let link = try await peer.createReadOnlyShareLink(current, confirmedAccount: confirmedAccount)
        check(link.host == "1drv.ms" && lock.withLock { shareCalls == 1 }, "Explicit new-account sharing failed")
        MockMicrosoft.handler = { request in
            if request.url?.path.hasSuffix("/devicecode") == true { throw URLError(.notConnectedToInternet) }
            return (200, #"{"id":"owned-file","name":"new.txt","eTag":"same-test-version","file":{}}"#)
        }
        do { _ = try await api.beginLogin(); fatalError("Failed device-code request succeeded") } catch is URLError {}
        let restored = try await peer.metadata("owned-file")
        check(restored.name == "new.txt", "Failed sign-in left the current account inaccessible")
        print("PASS shared OneDrive clients reject pending sign-in and a previous account confirmation for matching metadata, and recover from setup failure")
    }
    @MainActor static func credentialRaceCases() async throws {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        var failures: [String] = []
        for mode in ["peer-disconnect", "peer-replaced", "invalid-grant-replaced", "invalid-grant-cleared", "normal-refresh", "normal-invalid-grant"] {
            let store = MemoryTokens(), id = UUID().uuidString, lock = NSLock()
            let reader = OneDriveClient(clientID: id, session: session, store: store)
            let peer = OneDriveClient(clientID: id, session: session, store: store)
            var started = false, graph = 0, refreshes = 0
            MockMicrosoft.handler = { request in
                if request.url?.host == "login.microsoftonline.com" {
                    lock.withLock { started = true; refreshes += 1 }
                    Thread.sleep(forTimeInterval: 0.1)
                    if mode.hasPrefix("invalid-grant") || mode == "normal-invalid-grant" { return (400, #"{"error":"invalid_grant"}"#) }
                    return (200, #"{"access_token":"OWNED_OLD_ACCOUNT_ACCESS","refresh_token":"OWNED_STALE_ROTATION","expires_in":3600}"#)
                }
                lock.withLock { graph += 1 }; return (200, #"{"value":[]}"#)
            }
            let read = Task { try await reader.children() }
            while !lock.withLock({ started }) { await Task.yield() }
            if mode == "peer-disconnect" || mode == "invalid-grant-cleared" { try peer.disconnect() }
            if mode == "peer-replaced" || mode == "invalid-grant-replaced" { try store.write("OWNED_NEW_ACCOUNT_REFRESH", clientID: id) }
            var succeeded = false
            do { _ = try await read.value; succeeded = true } catch { }
            let expected: String? = mode.hasSuffix("replaced") ? "OWNED_NEW_ACCOUNT_REFRESH" : (mode == "normal-refresh" ? "OWNED_STALE_ROTATION" : nil)
            let normal = mode == "normal-refresh"
            let valid = store.value == expected && succeeded == normal && lock.withLock { graph == (normal ? 1 : 0) && refreshes == 1 }
            if valid { print("PASS credential race \(mode): saved identity preserved, stale response cannot reach Graph; fake store/HTTPS only") }
            else { failures.append(mode); print("MEASURE credential race refused invariant mode=\(mode) savedCredentialMatches=\(store.value == expected) graphRequests=\(lock.withLock { graph }) succeeded=\(succeeded)") }
        }
        if !failures.isEmpty { throw NSError(domain: "Stale refresh changed a peer credential: " + failures.joined(separator: ","), code: 1) }
    }
    @MainActor static func storageIdentityCases(_ session: URLSession) async throws {
        let lock = NSLock(), driveID = "b!OwnedStorage42"
        var mode = "normal", roots = 0, drives = 0, refreshes = 0
        let store = MemoryTokens(), id = UUID().uuidString
        let api = OneDriveClient(clientID: id, session: session, store: store)
        MockMicrosoft.handler = { request in
            guard request.url?.host != "login.microsoftonline.com" else {
                lock.withLock { refreshes += 1 }
                return (200, #"{"access_token":"owned-root-access","refresh_token":"owned-root-refresh","expires_in":3600}"#)
            }
            check(request.httpMethod == "GET", "Storage resolution attempted mutation")
            let path = request.url!.path
            if path == "/v1.0/me/drive/root" {
                let current = lock.withLock { () -> (String, Int) in roots += 1; return (mode, roots) }
                var root: [String: Any] = ["id": "owned-root", "name": "root", "folder": [:], "root": [:], "parentReference": ["driveId": driveID]]
                switch current.0 {
                case "rootChanged": if current.1 >= 3 { root["id"] = "other-root" }
                case "missingDrive": root["parentReference"] = [:]
                case "notRoot": root.removeValue(forKey: "root")
                case "notFolder": root.removeValue(forKey: "folder")
                case "rootParent": root["parentReference"] = ["driveId": driveID, "id": "not-a-root"]
                case "deleted": root["deleted"] = [:]
                case "remote": root["remoteItem"] = [:]
                default: break
                }
                return (200, String(data: try JSONSerialization.data(withJSONObject: root), encoding: .utf8)!)
            }
            check(path == "/v1.0/drives/" + driveID, "Unexpected storage API resource")
            let current = lock.withLock { () -> (String, Int) in drives += 1; return (mode, drives) }
            if current.0 == "large" { return (200, String(repeating: "x", count: 1024 * 1024 + 1)) }
            let value = current.0 == "wrongDrive" || (current.0 == "driveChanged" && current.1 >= 2) ? "different-drive" : driveID
            return (200, String(data: try JSONSerialization.data(withJSONObject: ["id": value]), encoding: .utf8)!)
        }
        let first = try await api.storageRoot()
        check(first.configurationIdentity == id + ":owned-root" && first.components.isEmpty, "Native root not account bound")
        check(refreshes == 1 && store.value == "owned-root-refresh", "Storage resolution lost normal persisted refresh")
        let expected = try OneDriveStorageResolver.makeRoot(configurationIdentity: "configured-backend", driveID: driveID, components: [])
        check(first.namespace == expected.namespace, "Native/configured OneDrive namespaces disagree")
        let alias = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens())
        let second = try await alias.storageRoot()
        check(first.namespace == second.namespace && first.configurationIdentity != second.configurationIdentity, "OAuth client IDs defined storage")
        print("PASS native Microsoft storage resolution binds account and actual Graph drive; OAuth aliases/backend share namespace and saved refresh persists")
        for failure in ["rootChanged", "missingDrive", "notRoot", "notFolder", "rootParent", "deleted", "remote", "wrongDrive", "driveChanged", "large"] {
            lock.withLock { mode = failure; roots = 0; drives = 0 }
            do { _ = try await api.storageRoot(); fatalError("Invalid native storage root accepted: " + failure) } catch {}
        }
        check(store.value == "owned-root-refresh", "Metadata refusal removed saved login")
        print("PASS native storage root/drive changes, missing identity, nonroot/nonfolder/remote/deleted facets and oversized metadata refuse without dropping login")
    }
    @MainActor static func storageEntryCases(_ session: URLSession) async throws {
        let drive = "b!Native_42", lock = NSLock()
        var mode = "normal", calls = 0, rootReads = 0
        func node(_ id: String, _ name: String, parent: String?, folder: Bool = true, root: Bool = false) -> [String: Any] {
            var reference: [String: Any] = ["driveId": drive]
            if let parent { reference["id"] = parent }
            var value: [String: Any] = ["id": id, "name": name, folder ? "folder" : "file": [:], "parentReference": reference]
            if root { value["root"] = [:] }
            return value
        }
        var nodes = ["home": node("home", "root", parent: nil, root: true), "a!1": node("a!1", "Projects", parent: "home"),
                     "b!2": node("b!2", "Reports", parent: "a!1"), "f!4": node("f!4", "Report.txt", parent: "b!2", folder: false)]
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" { return (200, #"{"access_token":"entry-access","refresh_token":"entry-refresh","expires_in":3600}"#) }
            check(request.url?.host == "graph.microsoft.com" && request.httpMethod == "GET", "Native entry authority attempted provider mutation or changed recipient")
            check(request.value(forHTTPHeaderField: "Authorization") == "Bearer entry-access", "Native entry token leaked or changed")
            return try lock.withLock {
                calls += 1
                let path = request.url!.path.removingPercentEncoding!
                let resource = String(path.dropFirst("/v1.0/".count)), parts = resource.split(separator: "/").map(String.init)
                var value: [String: Any]
                if resource == "me/drive/root" {
                    rootReads += 1; value = nodes["home"]!
                    if mode == "accountChanged" && rootReads > 1 { value["id"] = "otherRoot" }
                } else if parts.count == 2 { value = ["id": drive] }
                else if parts.count == 3 { value = nodes["home"]! }
                else if parts.count == 4 {
                    guard let found = nodes[parts[3]] else { return (404, #"{"error":{"code":"itemNotFound"}}"#) }; value = found
                } else {
                    let parent = String(parts[3].dropLast()), name = parts[4]
                    let found = nodes.values.first { item in
                        (item["parentReference"] as? [String: Any])?["id"] as? String == parent &&
                        OneDriveStorageResolver.nameKey(item["name"] as! String) == OneDriveStorageResolver.nameKey(name)
                    }
                    if mode == "permission" { return (403, #"{"error":{"code":"itemNotFound"}}"#) }
                    if mode == "notFoundDenied" { return (404, #"{"error":{"code":"accessDenied"}}"#) }
                    guard let found else { return (404, #"{"error":{"code":"itemNotFound"}}"#) }; value = found
                }
                return (200, String(data: try JSONSerialization.data(withJSONObject: value), encoding: .utf8)!)
            }
        }
        let store = MemoryTokens(), api = OneDriveClient(clientID: UUID().uuidString, session: session, store: store)
        let file = try await api.storageEntry("Projects/Reports/Report.txt")
        check(file.entryProviderID == "f!4" && file.entryParentProviderID == "b!2" && file.directoryProviderID == nil,
              "Native Graph file proof lost actual item or parent")
        let canonicalFile = try await api.canonicalPath("f!4"), canonicalParent = try await api.canonicalPath("b!2"), canonicalRoot = try await api.canonicalPath(nil)
        check(canonicalFile == "/Projects/Reports/Report.txt" && canonicalParent == "/Projects/Reports" && canonicalRoot == "/",
              "Native stable IDs did not resolve canonical journal paths")

        var listedFile = nodes["f!4"]!
        listedFile["eTag"] = "listed-version"
        let selection = try JSONDecoder().decode(OneDriveItem.self, from: JSONSerialization.data(withJSONObject: listedFile))
        let deletion = try await api.deletionStorage(selection)
        let access = try deletion.scopes(relative: "").map {
            CommanderTransferCoordinator.Remote(namespace: $0.namespace, components: $0.components, writing: true)
        }
        let pool = CommanderTransferCoordinator(limit: 2)
        pool.register(.local, wake: {})
        pool.register(.cloud, wake: {})
        let failedDownload = UUID()
        let deleteKey = CommanderTransferCoordinator.Key(owner: .cloud, id: UUID())
        let claim = CommanderTransferCoordinator.Claim(local: .init(), remote: access)
        func publishFailedDownload(_ components: [String]) {
            // The old fixture has ended. A suspended real job retains its
            // original reservation when published again under the same ID.
            pool.publish(.cloud, claims: [:])
            pool.publish(.cloud, claims: [failedDownload: .init(local: .init(), remote: [
                .init(namespace: deletion.namespace, components: components, writing: false)
            ])])
        }
        publishFailedDownload(["Projects", "Reports", "Other.txt"])
        check(pool.acquire(deleteKey, claim: claim), "Unrelated failed download blocked OneDrive deletion")
        pool.release(deleteKey)
        publishFailedDownload(["Projects", "Reports", "Report.txt"])
        check(!pool.acquire(deleteKey, claim: claim), "OneDrive deletion bypassed a failed download of the same item")
        print("PASS scoped OneDrive deletion permits a sibling of a reserved download and protects the reserved item")
        let folderIDs = (1...5).map { "folder-\($0)" }
        for id in folderIDs {
            nodes[id] = node(id, id, parent: "b!2")
            nodes[id]?["eTag"] = "version-" + id
        }
        var deletes: [String] = []
        let readHandler = MockMicrosoft.handler!
        MockMicrosoft.handler = { request in
            guard request.httpMethod == "DELETE" else { return try readHandler(request) }
            let id = request.url!.lastPathComponent
            check(folderIDs.contains(id) && request.value(forHTTPHeaderField: "If-Match") == "version-" + id,
                  "A folder recycle did not retain the selected ID and version")
            lock.withLock { deletes.append(id) }
            return (204, "")
        }
        var reserved = false
        for id in folderIDs {
            let item = try JSONDecoder().decode(OneDriveItem.self, from: JSONSerialization.data(withJSONObject: nodes[id]!))
            let proof = try await api.deletionStorage(item)
            check(proof.entryProviderID == id && proof.entryParentProviderID == "b!2" &&
                  proof.entryIsDirectory == true && proof.components == ["Projects", "Reports", id],
                  "OneDrive folder deletion did not prove the selected subtree")
            let scopes = try proof.scopes(relative: "")
            let folderClaim = CommanderTransferCoordinator.Claim(local: .init(), remote: scopes.map {
                .init(namespace: $0.namespace, components: $0.components, writing: true)
            })
            if id == folderIDs[0] {
                publishFailedDownload(proof.components + ["child.txt"])
                reserved = !pool.acquire(deleteKey, claim: folderClaim)
                publishFailedDownload(["Projects", "Reports", "Other.txt"])
            }
            check(pool.acquire(deleteKey, claim: folderClaim), "An unrelated reservation blocked a selected folder")
            defer { pool.release(deleteKey) }
            try await api.recycle(item)
        }
        check(reserved && lock.withLock { deletes == folderIDs },
              "Folder subtree protection or five conditional recycle requests regressed")
        MockMicrosoft.handler = readHandler
        print("PASS five OneDrive folders recycle with exact ID/version and respect descendant reservations")
        let absent = try await api.storageEntry("Projects/Reports/New.txt")
        check(absent.entryExists == false && absent.entryProviderID == nil && absent.entryParentProviderID == "b!2", "Native explicit absence invented an ID")
        check(store.value == "entry-refresh", "Native authority lost saved login")
        print("PASS native asynchronous Graph terminal/file/parent/root authority and canonical ID paths use saved refresh; typed repeated absence is not an invented object")
        for failure in ["permission", "notFoundDenied", "accountChanged"] {
            lock.withLock { mode = failure; rootReads = 0 }
            do { _ = try await api.storageEntry("Projects/Reports/New.txt"); fatalError("Native failure became absence: " + failure) } catch {}
        }
        lock.withLock { mode = "normal" }
        let before = lock.withLock { calls }
        for path in ["../escape", "/absolute", "a//b"] {
            do { _ = try await api.storageEntry(path); fatalError("Unsafe native entry path reached Graph") } catch {}
        }
        check(lock.withLock { calls } == before && store.value == "entry-refresh", "Unsafe native path made requests or erased saved login")
        print("PASS native permission/404-denied/account-change refusals preserve login; unsafe traversal refuses before Graph I/O")
        lock.withLock {
            nodes["b!2"]!["name"] = "Old reports"
            nodes["replacement"] = node("replacement", "Reports", parent: "a!1")
            nodes["f!4"]!["parentReference"] = ["driveId": drive, "id": "replacement"]
        }
        let changed = try await api.storageEntry("Projects/Reports/Report.txt")
        check(changed.components == file.components && changed.namespace == file.namespace && changed.entryParentProviderID != file.entryParentProviderID,
              "Native equal-path parent replacement was invisible")
        print("PASS native Graph resolver distinguishes equal-name replaced directory using actual parent ID")
    }

}
