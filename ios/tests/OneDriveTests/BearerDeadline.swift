import Foundation

private final class HeldMicrosoftRefresh {
    private let lock = NSLock()
    private var count = 0
    private var pending: (() -> Void)?
    private var graphHeaders: [String] = []

    var refreshCount: Int { lock.withLock { count } }
    var replyIsPending: Bool { lock.withLock { pending != nil } }
    var authorizations: [String] { lock.withLock { graphHeaders } }

    func hold(_ request: URLRequest, reply: @escaping () -> Void) -> Bool {
        guard request.url?.host == "login.microsoftonline.com" else { return false }
        return lock.withLock { () -> Bool in
            count += 1
            guard count == 2 else { return false }
            pending = reply
            return true
        }
    }

    func release() {
        let reply: (() -> Void)? = lock.withLock {
            let saved = pending
            pending = nil
            return saved
        }
        reply?()
    }

    func respond(_ request: URLRequest) -> (Int, String) {
        if request.url?.host == "login.microsoftonline.com" {
            if refreshCount == 1 {
                return (200, #"{"access_token":"initial","refresh_token":"initial-refresh","expires_in":1}"#)
            }
            return (200, #"{"access_token":"rotated","refresh_token":"rotated-refresh","expires_in":3600}"#)
        }
        let header = request.value(forHTTPHeaderField: "Authorization") ?? ""
        lock.withLock { graphHeaders.append(header) }
        let name = header == "Bearer rotated" ? "Fresh.txt" : "Warm.txt"
        return (200, #"{"value":[{"id":"fixture-row","name":"\#(name)"}]}"#)
    }
}

extension OneDriveTests {
    @MainActor static func backgroundAuthorizationLoss() async throws {
        final class Notices: @unchecked Sendable {
            private let lock = NSLock()
            private var identifiers: [String] = []
            func append(_ identifier: String) { lock.withLock { identifiers.append(identifier) } }
            var value: [String] { lock.withLock { identifiers } }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        let oldHandler = MockMicrosoft.handler
        let notices = Notices()
        let observer = NotificationCenter.default.addObserver(forName: OneDriveClient.listingChanged, object: nil, queue: nil) { event in
            guard let identifier = event.object as? String, let error = event.userInfo?["accessError"] as? Error,
                  HistoryFailure(error).accountAction == .signIn else { return }
            notices.append(identifier)
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
            session.invalidateAndCancel()
            MockMicrosoft.handler = oldHandler
        }
        let tokens = MemoryTokens()
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: tokens, retrySleep: { _ in })
        let transfer = client.independentTransferClient()
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"owned-access","expires_in":3600}"#)
            }
            return (200, #"{"value":[{"id":"owned-row","name":"Warm.txt"}]}"#)
        }
        for folder in ["left", "right"] {
            let listing = try await client.browserListing(of: folder)
            check(listing.items.map(\.name) == ["Warm.txt"], "independent pane fixture did not warm")
        }
        for status in [403, 503] {
            MockMicrosoft.handler = { _ in (status, "{}") }
            do { _ = try await transfer.metadata("owned-file"); fatalError("rejected read succeeded") } catch { }
            check(notices.value.isEmpty, "permission or outage was announced as account expiry")
        }
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"also-rejected","expires_in":3600}"#)
            }
            return (401, "{}")
        }
        do { _ = try await transfer.metadata("owned-file"); fatalError("unauthorized read succeeded") }
        catch let error as NSError {
            check(error.localizedDescription == "cloud_onedrive_session_waiting" &&
                  CloudProviderErrors.cooldown(error) != nil, "Graph rejection lost its temporary diagnosis")
        }
        check(notices.value.isEmpty && tokens.value == "fixture-refresh",
              "Graph bearer rejection prompted sign-in or discarded the refresh token")
        MockMicrosoft.handler = { request in
            request.url?.host == "login.microsoftonline.com" ? (400, #"{"error":"invalid_grant"}"#) : (503, "{}")
        }
        do { _ = try await transfer.metadata("owned-file"); fatalError("revoked refresh succeeded") }
        catch OneDriveFailure.signInRequired { }
        check(notices.value == [client.clientID] && tokens.value == nil,
              "revoked refresh did not announce its own account and clear its token")
        for folder in ["left", "right"] {
            do { _ = try await client.browserListing(of: folder); fatalError("pane returned an old listing after revocation") }
            catch OneDriveFailure.signInRequired { }
        }
        check(notices.value.count == 1, "foreground reads duplicated their own error notification")
        print("PASS OneDrive background authorization loss notifies only its account, invalidates both warm lists and excludes outages and permission errors")
    }

    @MainActor static func outdatedGraphAuthorization() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        let oldHandler = MockMicrosoft.handler
        let oldDefer = MockMicrosoft.deferResponse
        defer {
            session.invalidateAndCancel()
            MockMicrosoft.handler = oldHandler
            MockMicrosoft.deferResponse = oldDefer
        }
        for method in ["GET", "POST"] {
            let state = NSLock()
            var pending: (() -> Void)?
            var refreshes = 0
            var heldRequestCount = 0
            func isHeldRequest(_ request: URLRequest) -> Bool {
                request.url?.path.contains("/items/held/children") == true
            }
            MockMicrosoft.deferResponse = { request, reply in
                guard isHeldRequest(request), request.value(forHTTPHeaderField: "Authorization") == "Bearer older" else { return false }
                return state.withLock {
                    pending = reply
                    return true
                }
            }
            MockMicrosoft.handler = { request in
                if request.url?.host == "login.microsoftonline.com" {
                    return state.withLock {
                        refreshes += 1
                        return refreshes == 1
                            ? (200, #"{"access_token":"older","refresh_token":"older-refresh","expires_in":1}"#)
                            : (200, #"{"access_token":"fresh","refresh_token":"fresh-refresh","expires_in":3600}"#)
                    }
                }
                if isHeldRequest(request) { state.withLock { heldRequestCount += 1 } }
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer older" { return (401, "{}") }
                return (200, #"{"value":[{"id":"confirmed","name":"Fresh.txt"}]}"#)
            }

            let tokens = MemoryTokens()
            let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: tokens, readTimeout: 5)
            let peer = client.independentTransferClient()
            let first = Task { @MainActor () throws -> [String] in
                if method == "GET" { return try await client.browserListing(of: "held").items.map(\.name) }
                try await client.createFolder("Own fixture", parent: "held")
                return []
            }
            defer { first.cancel() }
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !state.withLock({ pending != nil }) {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(10))
            }
            let fresh = try await peer.children(of: "after-refresh")
            check(fresh.map(\.name) == ["Fresh.txt"], "peer could not use the rotated credential")
            let reply = state.withLock {
                let callback = pending
                pending = nil
                return callback
            }
            reply?()
            if method == "GET" {
                let rows = try await first.value
                check(rows == ["Fresh.txt"], "delayed old Graph 401 should retry with the already refreshed bearer")
            } else {
                do {
                    _ = try await first.value
                    fatalError("FAIL: delayed old Graph mutation was replayed")
                } catch let error as NSError {
                    check(error.domain == "OpenCommander.Cloud" && error.localizedDescription == "cloud_request_failed",
                          "old 401 unnecessarily asked the user to sign in again")
                }
            }
            let next = try await peer.children(of: "remaining")
            check(next.map(\.name) == ["Fresh.txt"] && tokens.value == "fresh-refresh", "old 401 affected the saved account")
            check(state.withLock { refreshes == 2 && heldRequestCount == (method == "GET" ? 2 : 1) },
                  "old 401 discarded the fresh credential or replayed a mutation")
        }
        print("PASS delayed OneDrive 401 preserves a fresh bearer, retries a read and never replays a mutation")
    }

    @MainActor static func bearerDeadlineCase() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        let fixture = HeldMicrosoftRefresh()
        let oldHandler = MockMicrosoft.handler
        let oldDefer = MockMicrosoft.deferResponse
        MockMicrosoft.deferResponse = { request, reply in fixture.hold(request, reply: reply) }
        MockMicrosoft.handler = { request in fixture.respond(request) }
        defer {
            session.invalidateAndCancel()
            MockMicrosoft.handler = oldHandler
            MockMicrosoft.deferResponse = oldDefer
        }

        let tokens = MemoryTokens()
        var offset: TimeInterval = 0
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: tokens,
            monotonicNow: { ProcessInfo.processInfo.systemUptime + offset }, readTimeout: 0.6)
        let peer = client.independentTransferClient()
        let warmed = try await client.browserListing(of: "warm")
        check(warmed.items.map(\.name) == ["Warm.txt"], "warm listing was not populated")
        check(warmed.cachedAt == nil, "initial listing should be fresh")

        // An unfixed listing can still finish after the simulated provider replies.
        let fallback = Task<Void, Error> { @MainActor in
            try await Task.sleep(for: .seconds(3))
            fixture.release()
        }
        defer { fallback.cancel(); fixture.release() }
        let started = ContinuousClock.now
        let first = Task<OnlineBrowserListing, Error> { @MainActor in try await client.browserListing(of: "warm") }
        let second = Task<OnlineBrowserListing, Error> { @MainActor in try await client.browserListing(of: "warm") }
        let cold = Task<OnlineBrowserListing, Error> { @MainActor in try await peer.browserListing(of: "cold") }
        for waiter in [first, second] {
            let saved = try await waiter.value
            check(saved.items.map(\.name) == ["Warm.txt"], "warm listing lost its previous contents")
            check(saved.cachedAt != nil, "warm timeout should show the cache date")
            check(saved.retryAfter != nil, "warm timeout should retain the retry delay")
        }
        do {
            _ = try await cold.value
            fatalError("FAIL: a cold listing reported success while refresh was held")
        } catch OneDriveFailure.listingConnection { }
        let elapsed = started.duration(to: ContinuousClock.now)
        guard elapsed < Duration.seconds(2) else {
            throw NSError(domain: "Listing waited longer than its deadline for Microsoft refresh", code: 1)
        }
        check(fixture.replyIsPending, "listing needs to return before Microsoft's reply")
        check(fixture.refreshCount == 2, "timed-out waiters must not start another refresh")
        check(fixture.authorizations == ["Bearer initial"], "timed-out waiters must not call Graph")
        check(tokens.value == "initial-refresh", "an unfinished refresh must not change the saved token")

        let next = Task<[OneDriveItem], Error> { @MainActor in try await peer.children(of: "fresh") }
        fixture.release()
        let fresh = try await next.value
        check(fresh.map(\.name) == ["Fresh.txt"], "another reader could not use the shared refresh")
        check(tokens.value == "rotated-refresh", "late rotation did not persist the new token")
        offset += 11
        let retried = try await client.browserListing(of: "warm")
        check(retried.items.map(\.name) == ["Fresh.txt"], "retry did not replace stale contents")
        check(retried.cachedAt == nil, "retry did not return a fresh listing")
        check(fixture.refreshCount == 2, "the refresh was replayed")
        let expectedHeaders = ["Bearer initial", "Bearer rotated", "Bearer rotated"]
        check(fixture.authorizations == expectedHeaders, "an abandoned waiter sent a Graph request")
        print("PASS OneDrive cold and shared warm lists stop at their read deadline during refresh; one late token rotation survives and retry is fresh")
    }
}
