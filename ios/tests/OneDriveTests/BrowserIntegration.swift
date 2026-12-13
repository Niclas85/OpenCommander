import Foundation
import CFNetwork

extension OneDriveTests {
    @MainActor static func keychainRecovery(id: String, session: URLSession) async throws {
        let unavailable = CloudProviderErrors.temporary("cloud_keychain_waiting")
        let store = MemoryTokens()
        store.value = nil
        var deviceRequests = 0
        var tokenRequests = 0
        MockMicrosoft.handler = { request in
            if request.url!.path.hasSuffix("/devicecode") {
                deviceRequests += 1
                return (200, #"{"device_code":"fixture","user_code":"STORE","verification_uri":"https://microsoft.com/devicelogin","expires_in":30,"interval":1}"#)
            }
            if request.url!.path.hasSuffix("/token") {
                tokenRequests += 1
                return tokenRequests == 1
                    ? (200, #"{"access_token":"signed-in","refresh_token":"saved-login","expires_in":3600}"#)
                    : (200, #"{"access_token":"renewed","refresh_token":"rotated-login","expires_in":3600}"#)
            }
            return (200, #"{"value":[{"id":"fixture","name":"Example.txt"}]}"#)
        }
        let login = OneDriveClient(clientID: id, session: session, store: store, retrySleep: { _ in })
        store.beforeLogin = { throw unavailable }
        do { _ = try await login.beginLogin(); fatalError("Sign-in started without credential storage") }
        catch { check(deviceRequests == 0, "No device code requested when credential storage is unavailable") }
        store.beforeLogin = nil

        var writeAttempts = 0
        store.beforeWrite = { _ in
            writeAttempts += 1
            if !writeAttempts.isMultiple(of: 3) { throw unavailable }
        }
        let code = try await login.beginLogin()
        try await login.completeLogin(code)
        check(deviceRequests == 1 && tokenRequests == 1 && writeAttempts == 3 && store.value == "saved-login",
              "Transient Keychain failure must reuse the accepted Microsoft sign-in")

        let restarted = OneDriveClient(clientID: id, session: session, store: store, retrySleep: { _ in })
        let listing = try await restarted.browserListing(of: nil)
        check(listing.items.map(\.id) == ["fixture"] && deviceRequests == 1 && tokenRequests == 2 &&
              writeAttempts == 6 && store.value == "rotated-login",
              "A cold launch must renew the saved sign-in despite a transient Keychain write failure")

        let changedAccount = OneDriveClient(clientID: id, session: session, store: store,
            retrySleep: { _ in store.value = "another-account" })
        writeAttempts = 0
        do { _ = try await changedAccount.children(); fatalError("A stale refresh replaced another account") }
        catch is CancellationError { }
        check(store.value == "another-account" && writeAttempts == 1,
              "A Keychain retry must recheck the credential before saving a rotation")
        print("PASS OneDrive Keychain preflight, browser completion, restart renewal and account replacement")
    }

    @MainActor static func deviceCodeAndToolCases(id: String, session: URLSession) async throws {
        try await keychainRecovery(id: id, session: session)
        let loginStore = MemoryTokens(); loginStore.value = nil
        let login = OneDriveClient(clientID: id, session: session, store: loginStore)
        var polls = 0
        MockMicrosoft.handler = { request in
            if request.url!.path.hasSuffix("devicecode") {
                return (200, #"{"device_code":"fixture-device","user_code":"FIXTURE","verification_uri":"https://microsoft.com/devicelogin","expires_in":30,"interval":1}"#)
            }
            polls += 1
            if polls == 1 { return (400, #"{"error":"authorization_pending"}"#) }
            return (200, #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600}"#)
        }
        let code = try await login.beginLogin()
        check(code.verificationURL?.absoluteString == "https://microsoft.com/devicelogin", "Microsoft verification URL rejected")
        for url in ["https://www.microsoft.com/link", "https://login.microsoft.com/devicelogin"] {
            let candidate = OneDriveDeviceCode(device_code: "fixture", user_code: "FIXTURE", verification_uri: url, expires_in: 30, interval: 1)
            check(candidate.verificationURL != nil, "Valid Microsoft HTTPS verification host rejected")
        }
        for url in ["http://microsoft.com/devicelogin", "https://microsoft.com.example.org/devicelogin",
                    "https://microsoft.com@example.org/devicelogin", "https://name@microsoft.com/devicelogin",
                    "https://microsoft.com:8443/devicelogin", "https://microsoft.com/devicelogin#foreign"] {
            let candidate = OneDriveDeviceCode(device_code: "fixture", user_code: "FIXTURE", verification_uri: url, expires_in: 30, interval: 1)
            check(candidate.verificationURL == nil, "Unsafe device sign-in destination accepted")
        }
        try await login.completeLogin(code)
        check(polls == 2 && loginStore.value == "fixture-refresh", "Device polling persists authorized credential")
        let cancelled = Task { try await login.completeLogin(code) }
        cancelled.cancel()
        do { try await cancelled.value; fatalError("Cancelled login continued") } catch is CancellationError { }
        check(polls == 2, "Cancelled login makes no requests")
        let expired = OneDriveDeviceCode(device_code: "expired", user_code: "EXPIRED", verification_uri: "https://microsoft.com/devicelogin", expires_in: 0, interval: 1)
        do { try await login.completeLogin(expired); fatalError("Expired device code accepted") } catch { }
        check(polls == 2, "Expired code makes no token requests")
        print("PASS device-code pending/success and cancellation")

        var transportPolls = 0
        let retryCode = OneDriveDeviceCode(device_code: "retry-fixture", user_code: "RETRY",
            verification_uri: "https://microsoft.com/devicelogin", expires_in: 30, interval: 1)
        MockMicrosoft.handler = { _ in
            transportPolls += 1
            if transportPolls == 1 { throw URLError(.networkConnectionLost) }
            return (200, #"{"access_token":"fixture-access","refresh_token":"recovered-refresh","expires_in":3600}"#)
        }
        try await login.completeLogin(retryCode)
        check(transportPolls == 2 && loginStore.value == "recovered-refresh", "Device login survives a transient network loss")
        transportPolls = 0
        MockMicrosoft.handler = { _ in transportPolls += 1; throw URLError(.networkConnectionLost) }
        do { try await login.completeLogin(retryCode); fatalError("Unbounded device login retry") }
        catch { check((error as NSError).code == NSURLErrorNetworkConnectionLost, "Original transport failure is retained") }
        check(transportPolls == 4, "Device login transport retry budget is bounded")
        transportPolls = 0
        MockMicrosoft.handler = { _ in transportPolls += 1; throw URLError(.serverCertificateUntrusted) }
        do { try await login.completeLogin(retryCode); fatalError("Invalid certificate accepted") } catch { }
        check(transportPolls == 1, "Certificate failures are not retried")
        print("PASS device-code transient network recovery, retry limit and certificate refusal")

        let deniedStore = MemoryTokens()
        let denied = OneDriveClient(clientID: id, session: session, store: deniedStore)
        MockMicrosoft.handler = { _ in (400, #"{"error":"invalid_grant","error_description":"sensitive fixture"}"#) }
        do { _ = try await denied.children(); fatalError("Expired refresh accepted") }
        catch OneDriveFailure.signInRequired { }
        check(deniedStore.value == nil, "Revoked refresh token removed")
        do { _ = try await denied.children(); fatalError("Missing refresh accepted") }
        catch OneDriveFailure.signInRequired { }
        print("PASS revoked credential and sanitized OAuth errors")

        let restartStore = MemoryTokens()
        let restarted = OneDriveClient(clientID: id, session: session, store: restartStore)
        MockMicrosoft.handler = { request in
            if request.url!.host == "login.microsoftonline.com" {
                return restartStore.value == "fixture-refresh"
                    ? (200, #"{"access_token":"rejected-on-restart","refresh_token":"rotated","expires_in":3600}"#)
                    : (200, #"{"access_token":"recovered-after-refresh","refresh_token":"persisted","expires_in":3600}"#)
            }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer rejected-on-restart" {
                return (401, "{}")
            }
            check(request.value(forHTTPHeaderField: "Authorization") == "Bearer recovered-after-refresh",
                  "The rejected access token must be replaced")
            return (200, #"{"value":[{"id":"restored","name":"Existing.txt"}]}"#)
        }
        let restoredListing = try await restarted.browserListing(of: nil)
        check(restoredListing.items.map(\.id) == ["restored"] && restartStore.value == "persisted",
              "A cold OneDrive session should reopen with the saved account and persist rotated credentials")
        print("PASS OneDrive cold launch recovers from a rejected access token using the saved account")

        let outageStore = MemoryTokens()
        var outageClock: TimeInterval = 0
        let restored = OneDriveClient(clientID: id, session: session, store: outageStore,
                                      monotonicNow: { outageClock })
        let secondPane = restored.independentTransferClient()
        var refreshCalls = 0
        MockMicrosoft.headers = ["Retry-After": "26"]
        MockMicrosoft.handler = { request in
            check(request.url?.host == "login.microsoftonline.com", "Graph must wait for a valid bearer")
            refreshCalls += 1
            return (503, "{}")
        }
        for (client, folder) in [(restored, "left"), (secondPane, "right")] {
            do {
                _ = try await client.browserListing(of: folder)
                fatalError("Cold OAuth outage accepted as a live connection")
            } catch OneDriveFailure.temporarilyUnavailable(let status, let delay) {
                check(status == 503 && delay == 26, "OAuth restart cooldown was lost")
            }
        }
        check(refreshCalls == 1 && outageStore.value == "fixture-refresh",
              "Different panes bypassed the shared refresh cooldown or lost the saved credential")
        outageClock += 27
        MockMicrosoft.headers = [:]
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                refreshCalls += 1
                return (200, #"{"access_token":"after-outage","refresh_token":"stored-after-outage","expires_in":3600}"#)
            }
            return (200, #"{"value":[{"id":"after-outage","name":"Online.txt"}]}"#)
        }
        let afterOutage = try await secondPane.browserListing(of: "right")
        check(afterOutage.items.map(\.id) == ["after-outage"] && outageStore.value == "stored-after-outage" && refreshCalls == 2,
              "Cold launch did not resume the saved session after Microsoft recovered")
        print("PASS OneDrive cold OAuth outage preserves the login, shares Retry-After across panes and resumes")

        var toolName = "Kind.txt", toolTag = "v1"
        let toolClient = OneDriveClient(clientID: id, session: session, store: MemoryTokens(), downloadFile: { url in
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data("abc".utf8).write(to: file)
            return (file, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        MockMicrosoft.handler = { request in
            if request.url!.host == "login.microsoftonline.com" { return (200, #"{"access_token":"fixture-access","expires_in":3600}"#) }
            let path = request.url!.path
            if request.httpMethod == "PATCH" {
                check(request.value(forHTTPHeaderField: "If-Match") == toolTag, "Online tool rename must pin version")
                toolName = (try JSONSerialization.jsonObject(with: body(request)) as! [String: Any])["name"] as! String
                toolTag = "v2"
            }
            let item: [String: Any] = ["id": "tool-file", "name": toolName, "size": 3, "eTag": toolTag,
                "parentReference": ["id": "tool-folder"], "@microsoft.graph.downloadUrl": "https://download.example/fixture"]
            let object: [String: Any]
            if path.hasSuffix("root/children") {
                object = ["value": [["id": "tool-folder", "name": "Ordner", "folder": ["childCount": 1], "eTag": "folder-v1"]]]
            } else if path.hasSuffix("children") { object = ["value": [item]] }
            else { object = item }
            return (200, String(data: try JSONSerialization.data(withJSONObject: object), encoding: .utf8)!)
        }
        let parents = try await CommanderOnlineTools.resolve("/Ordner", client: toolClient)
        let found = try await CommanderOnlineTools.scan(toolClient, ancestors: [], hidden: false)
        check(found.contains { $0.path == "Ordner/Kind.txt" }, "Graph recursive tool search")
        let content = try await CommanderOnlineTools.content(toolClient, ancestors: parents, hidden: false)
        check(content["Kind.txt"]?.hasPrefix("sha256:") == true, "Graph content comparison")
        let onlineItem = try await toolClient.children(of: parents.last!.id).first!
        let rename = try await CommanderOnlineTools.renamePlan(toolClient, parent: parents.last!.id, selected: [onlineItem], fields: ["Test-[C][E]", "", "", "1", "3"])
        var toolAudit = 0
        let renamed = try await CommanderOnlineTools.rename(toolClient, plan: rename) { _ in toolAudit += 1 }
        check(renamed == 1 && toolAudit == 1 && toolName == "Test-001.txt", "Graph tool preview/apply/audit")
        print("PASS OneDrive online tools: recursive search, editable path, content comparison and conditional multi-rename")

        MockMicrosoft.handler = { request in
            let path = request.url!.path
            check(request.httpMethod == "GET" && path.hasSuffix("/tool-folder/children"), "size scan must never follow a shared or deleted folder")
            return (200, #"{"value":[{"id":"plain","name":"Known.txt","size":5},{"id":"shared","name":"Shared","folder":{},"remoteItem":{}},{"id":"deleted","name":"Deleted","folder":{},"deleted":{}}]}"#)
        }
        let size = try await CommanderOnlineTools.folderSize(toolClient, root: parents.last!)
        check(size.bytes == 5 && size.entries == 3 && size.files == 1 && size.subfolders == 0 && size.errors == 1,
              "Graph folder size must count the own file, skip the shared link and report the deleted row")
        let sharedRoot = try JSONDecoder().decode(OneDriveItem.self, from: Data(#"{"id":"shared","name":"Shared","folder":{},"remoteItem":{}}"#.utf8))
        let skipped = try await CommanderOnlineTools.folderSize(toolClient, root: sharedRoot)
        check(skipped.bytes == 0 && skipped.entries == 0 && skipped.errors == 1, "shared root must be refused before a listing")
        print("PASS OneDrive folder size never enters shared or deleted folders and preserves own sibling bytes")
    }

    @MainActor static func retryAndCacheCases(id: String, session: URLSession, file: OneDriveItem) async throws {
        var retryCalls = 0, delays: [TimeInterval] = []
        let retryAPI = OneDriveClient(clientID: id, session: session, store: MemoryTokens(), retrySleep: { delays.append($0) })
        MockMicrosoft.handler = { request in
            if request.url!.host == "login.microsoftonline.com" { return (200, #"{"access_token":"fixture-access","expires_in":3600}"#) }
            retryCalls += 1
            return retryCalls < 3 ? (429, "{}") : (200, #"{"value":[]}"#)
        }
        _ = try await retryAPI.children()
        check(retryCalls == 3 && delays == [2, 4], "Read retries are bounded with exponential backoff")
        retryCalls = 0; delays = []; MockMicrosoft.headers = ["Retry-After": "7"]
        _ = try await retryAPI.children()
        check(delays == [7, 7], "Server Retry-After respected")
        retryCalls = 0; delays = []; MockMicrosoft.headers = ["Retry-After": "3600"]
        do { _ = try await retryAPI.children(); fatalError("Long rate limit accepted") } catch { }
        check(retryCalls == 1 && delays.isEmpty, "Long Retry-After does not exceed time budget or retry early")
        MockMicrosoft.headers = [:]; retryCalls = 0; delays = []
        MockMicrosoft.handler = { _ in
            retryCalls += 1
            return retryCalls < 3 ? (500, "{}") : (200, #"{"value":[]}"#)
        }
        _ = try await retryAPI.children()
        check(retryCalls == 3 && delays == [2, 4], "Graph HTTP500 must recover with bounded read retries")
        retryCalls = 0; delays = []
        MockMicrosoft.handler = { _ in retryCalls += 1; return (500, "{}") }
        do { try await retryAPI.createFolder("NeverReplay500", parent: nil); fatalError("Failed HTTP500 mutation accepted") } catch {}
        check(retryCalls == 1 && delays.isEmpty, "Graph HTTP500 must not replay a mutation")
        print("PASS Graph HTTP500 retries only reads with bounded backoff")
        retryCalls = 0
        MockMicrosoft.handler = { _ in retryCalls += 1; return (503, "{}") }
        do { try await retryAPI.createFolder("NeverReplay", parent: nil); fatalError("Failed mutation accepted") } catch { }
        check(retryCalls == 1 && delays.isEmpty, "Mutations are never replayed")
        retryCalls = 0
        MockMicrosoft.handler = { _ in retryCalls += 1; return (403, "{}") }
        do { _ = try await retryAPI.children(); fatalError("Denied read accepted") } catch { }
        check(retryCalls == 1, "Permission failures are never retried")
        retryCalls = 0
        MockMicrosoft.handler = { request in
            if request.url!.host == "login.microsoftonline.com" { return (200, #"{"access_token":"fixture-access","expires_in":3600}"#) }
            retryCalls += 1; return (429, "{}")
        }
        let cancelAPI = OneDriveClient(clientID: id, session: session, store: MemoryTokens(), retrySleep: { _ in throw CancellationError() })
        do { _ = try await cancelAPI.children(); fatalError("Cancelled retry continued") } catch is CancellationError { }
        // One OAuth request followed by one Graph read; no second read after cancellation.
        check(retryCalls <= 2, "Cancellation stops retries")
        print("PASS read-only throttling retries, Retry-After, bounded deadline, mutation/permission safety and cancellation")

        try await sharingAndSelectionCases(retryAPI, file: file)
        try await shareCancellationCases()

        MockMicrosoft.handler = { _ in (200, #"{"value":[{"id":"cached","name":"Cache.txt","size":3}]}"#) }
        let fresh = try await retryAPI.browserListing(of: "cache-folder")
        check(fresh.cachedAt == nil && fresh.items.count == 1, "Successful browser listing is fresh")
        retryCalls = 0
        MockMicrosoft.handler = { _ in retryCalls += 1; return (429, "{}") }
        let cached = try await retryAPI.browserListing(of: "cache-folder")
        check(cached.cachedAt != nil && cached.warning != nil && cached.items.first?.id == "cached", "Stale browser listing explicitly marked")
        let cachedRequestCount = retryCalls
        _ = try await retryAPI.browserListing(of: "cache-folder")
        check(retryCalls == cachedRequestCount, "Rate-limited browser requests honor cooldown")
        do { _ = try await retryAPI.children(of: "cache-folder"); fatalError("Mutation/tool listing used stale cache") } catch { }
        check(retryCalls == cachedRequestCount + 3, "Regular children always request fresh data")
        MockMicrosoft.handler = { _ in (200, #"{"value":[]}"#) }
        try await retryAPI.createFolder("InvalidateCache", parent: nil)
        retryCalls = 0; MockMicrosoft.handler = { _ in retryCalls += 1; return (429, "{}") }
        do { _ = try await retryAPI.browserListing(of: "cache-folder"); fatalError("Cache survived mutation") } catch { }
        MockMicrosoft.handler = { _ in (200, #"{"value":[{"id":"private","name":"Private.txt"}]}"#) }
        _ = try await retryAPI.browserListing(of: "private-folder")
        MockMicrosoft.handler = { _ in (403, "{}") }
        do { _ = try await retryAPI.browserListing(of: "private-folder"); fatalError("Permission failure revealed cache") } catch { }
        print("PASS explicit browser-only cache, cooldown, fresh mutation/tool reads, mutation invalidation and permission refusal")

        MockMicrosoft.handler = { _ in (200, #"{"value":[{"id":"warm","name":"Warm.txt"}]}"#) }
        _ = try await retryAPI.browserListing(of: "service-warm")
        MockMicrosoft.headers = ["Retry-After": "47"]
        retryCalls = 0
        MockMicrosoft.handler = { _ in retryCalls += 1; return (503, "{}") }
        let firstWarm = try await retryAPI.browserListing(of: "service-warm")
        let refreshedWarm = try await retryAPI.browserListing(of: "service-warm")
        check(firstWarm.items.map(\.id) == refreshedWarm.items.map(\.id) && firstWarm.cachedAt == refreshedWarm.cachedAt,
              "Warm retry changed the cached listing or its age")
        check(refreshedWarm.warning?.contains("HTTP 503") == true && (46...47).contains(refreshedWarm.retryAfter ?? 0),
              "Warm retry must preserve the server status and remaining Retry-After")
        for _ in 0..<2 {
            do { _ = try await retryAPI.browserListing(of: "service-cold"); fatalError("Cold outage returned a listing") }
            catch OneDriveFailure.temporarilyUnavailable(let status, let delay) {
                check(status == 503 && (46...47).contains(delay),
                      "Cold retry must preserve the server status and remaining Retry-After")
            }
        }
        check(retryCalls == 2, "Repeated warm and cold refreshes must not send requests during cooldown")
        MockMicrosoft.headers = [:]
        print("PASS OneDrive warm and cold folder refresh preserve HTTP 503 and server retry deadline")

        MockMicrosoft.handler = { _ in (200, #"{"value":[{"id":"offline-last-good","name":"Last good.txt"}]}"#) }
        _ = try await retryAPI.browserListing(of: "offline-warm")
        retryCalls = 0
        MockMicrosoft.handler = { _ in retryCalls += 1; throw URLError(.networkConnectionLost) }
        let offline = try await retryAPI.browserListing(of: "offline-warm")
        check(offline.cachedAt != nil && offline.warningKey == "cloud_request_failed" &&
              offline.items.map(\.id) == ["offline-last-good"], "Connection loss should keep only a marked last-good listing")
        _ = try await retryAPI.browserListing(of: "offline-warm")
        for _ in 0..<2 {
            do { _ = try await retryAPI.browserListing(of: "offline-cold"); fatalError("Cold offline folder fabricated a listing") }
            catch OneDriveFailure.listingConnection(let delay) {
                check(delay > 0 && delay <= 10, "Cold offline folder exposes bounded retry")
            }
        }
        check(retryCalls == 2, "Repeated offline refreshes should not hit the network")
        MockMicrosoft.handler = { _ in retryCalls += 1; return (200, #"{"value":[{"id":"after-reconnect","name":"Fresh.txt"}]}"#) }
        try await Task.sleep(nanoseconds: 10_100_000_000)
        let reconnected = try await retryAPI.browserListing(of: "offline-warm")
        check(reconnected.cachedAt == nil && reconnected.warningKey == nil &&
              reconnected.items.map(\.id) == ["after-reconnect"] && retryCalls == 3,
              "Restored connection should replace stale rows once without duplicates")
        MockMicrosoft.handler = { _ in throw URLError(.serverCertificateUntrusted) }
        do { _ = try await retryAPI.browserListing(of: "offline-warm"); fatalError("Certificate failure returned cached rows") }
        catch let error as URLError {
            check(error.code == .serverCertificateUntrusted, "Certificate failure must not become a retryable outage")
        }
        print("PASS OneDrive display-only network loss, bounded retry, fresh reconnect and certificate refusal")

        let proxyAuth = Int(CFNetworkErrors.cfErrorHTTPBadProxyCredentials.rawValue)
        let proxyConnection = Int(CFNetworkErrors.cfErrorHTTPSProxyConnectionFailure.rawValue)
        let proxyDomain = kCFErrorDomainCFNetwork as String
        var proxyClock = ProcessInfo.processInfo.systemUptime
        let proxyAPI = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens(),
                                     monotonicNow: { proxyClock })
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture-access","expires_in":3600}"#)
            }
            return (200, #"{"value":[{"id":"before-proxy-outage","name":"Last good.txt"}]}"#)
        }
        _ = try await proxyAPI.browserListing(of: "proxy-warm")
        var proxyRequests = 0
        MockMicrosoft.handler = { _ in
            proxyRequests += 1
            throw NSError(domain: proxyDomain, code: proxyConnection)
        }
        let proxyCached = try await proxyAPI.browserListing(of: "proxy-warm")
        check(proxyCached.cachedAt != nil && proxyCached.warningKey == "cloud_request_failed" &&
              proxyCached.items.map(\.id) == ["before-proxy-outage"], "HTTPS proxy outage should keep only marked cache")
        _ = try await proxyAPI.browserListing(of: "proxy-warm")
        check(proxyRequests == 1, "HTTPS proxy cooldown must suppress duplicate requests")
        proxyClock += 11
        MockMicrosoft.handler = { _ in (200, #"{"value":[{"id":"after-proxy-outage","name":"Fresh.txt"}]}"#) }
        let proxyReconnected = try await proxyAPI.browserListing(of: "proxy-warm")
        check(proxyReconnected.cachedAt == nil && proxyReconnected.items.map(\.id) == ["after-proxy-outage"],
              "Proxy recovery must replace the dated list")
        MockMicrosoft.handler = { _ in throw NSError(domain: proxyDomain, code: proxyAuth) }
        do { _ = try await proxyAPI.browserListing(of: "proxy-warm"); fatalError("Proxy authentication failure returned cached rows") }
        catch let error as NSError { check(error.domain == proxyDomain && error.code == proxyAuth, "Proxy authentication failure changed classification") }
        print("PASS OneDrive HTTPS proxy outage cache, cooldown, recovery and proxy authentication refusal")

        MockMicrosoft.handler = { _ in (200, #"{"value":[{"id":"old","name":"Old.txt"}]}"#) }
        _ = try await retryAPI.browserListing(of: "old-auth-cache")
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"also-rejected","expires_in":3600}"#)
            }
            return (401, "{}")
        }
        do { _ = try await retryAPI.browserListing(of: "expired-auth"); fatalError("Expired Graph access accepted") }
        catch let error as NSError {
            check(error.localizedDescription == "cloud_onedrive_session_waiting", "Graph rejection should not request sign-in")
        }
        MockMicrosoft.handler = { request in
            if request.url!.host == "login.microsoftonline.com" { return (200, #"{"access_token":"fixture-access","expires_in":3600}"#) }
            return (503, "{}")
        }
        do { _ = try await retryAPI.browserListing(of: "old-auth-cache"); fatalError("Authorization failure retained another folder's cache") }
        catch OneDriveFailure.temporarilyUnavailable { }
        print("PASS expired Graph authorization discards cached listings across folders")

        MockMicrosoft.handler = { _ in (200, #"{"value":[{"id":"peer-old","name":"PeerOld.txt"}]}"#) }
        _ = try await retryAPI.browserListing(of: "peer-auth-cache")
        let authenticationPeer = retryAPI.independentTransferClient()
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"also-rejected","expires_in":3600}"#)
            }
            return (401, "{}")
        }
        do { _ = try await authenticationPeer.metadata("probe"); fatalError("Expired Graph metadata request accepted") }
        catch let error as NSError {
            check(error.localizedDescription == "cloud_onedrive_session_waiting", "Graph metadata rejection should not request sign-in")
        }
        MockMicrosoft.handler = { request in
            if request.url!.host == "login.microsoftonline.com" { return (200, #"{"access_token":"fixture-after-peer-expiry","expires_in":3600}"#) }
            return (503, "{}")
        }
        do {
            _ = try await retryAPI.browserListing(of: "peer-auth-cache")
            fatalError("Metadata authorization failure retained a sibling browser's cached rows")
        } catch OneDriveFailure.temporarilyUnavailable { }
        print("PASS Graph metadata authorization refusal invalidates the browser cache shared with a transfer peer")

        let cancellationFolder = "cancelled-navigation"
        MockMicrosoft.handler = { _ in (200, #"{"value":[{"id":"good","name":"Good.txt","size":3}]}"#) }
        _ = try await retryAPI.browserListing(of: cancellationFolder)
        let navigationRefreshLock = NSLock()
        var navigationRefreshStarted = false
        let finishNavigationRefresh = DispatchSemaphore(value: 0)
        MockMicrosoft.handler = { _ in
            navigationRefreshLock.withLock { navigationRefreshStarted = true }
            _ = finishNavigationRefresh.wait(timeout: .now() + 5)
            return (200, #"{"value":[]}"#)
        }
        let cancelledNavigation = Task { try await retryAPI.browserListing(of: cancellationFolder) }
        let refreshDeadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !navigationRefreshLock.withLock({ navigationRefreshStarted }) {
            check(ContinuousClock.now < refreshDeadline, "navigation refresh did not start")
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        cancelledNavigation.cancel()
        finishNavigationRefresh.signal()
        do { _ = try await cancelledNavigation.value; fatalError("Cancelled navigation returned data") } catch is CancellationError {}
        MockMicrosoft.handler = { _ in (429, "{}") }
        let afterCancellation = try await retryAPI.browserListing(of: cancellationFolder)
        check(afterCancellation.cachedAt != nil && afterCancellation.items.map(\.id) == ["good"], "Cancelled refresh discarded the last good listing")
        print("PASS cancelled OneDrive pane refresh keeps the prior listing available during later cooldown")

        MockMicrosoft.handler = { _ in (200, #"{"value":[{"id":"bounded","name":"Bounded.txt"}]}"#) }
        for index in 0..<33 { _ = try await retryAPI.browserListing(of: "bounded-\(index)") }
        MockMicrosoft.handler = { _ in (429, "{}") }
        do { _ = try await retryAPI.browserListing(of: "bounded-0"); fatalError("Cache exceeded 32 entries") } catch { }
        let newestCache = try await retryAPI.browserListing(of: "bounded-32")
        check(newestCache.cachedAt != nil, "Newest cached folder survives eviction")
        try retryAPI.disconnect()
        do { _ = try await retryAPI.browserListing(of: "bounded-32"); fatalError("Disconnected account revealed cached content") } catch { }
        print("PASS cache capacity, oldest eviction and disconnect clearing")
        check(!OnlineDisplayPolicy.visible(".hidden", hidden: false), "Online hidden entries respect global preference")
        check(OnlineDisplayPolicy.visible(".hidden", hidden: true) && OnlineDisplayPolicy.visible("Visible.txt", hidden: false), "Hidden toggle preserves ordinary entries")
        check(OnlineDisplayPolicy.modifiedDate("bad timestamp") == "—" && OnlineDisplayPolicy.modifiedDate(nil) == "—", "Malformed provider dates are not displayed as dates")
        check(OnlineDisplayPolicy.modifiedDate("2026-10-12T12:30:00Z") != "—" && OnlineDisplayPolicy.modifiedDate("2026-10-12T12:30:00.123Z") != "—", "Provider dates support both ISO precision variants")
        let sameDate = ISO8601DateFormatter().date(from: "2026-10-12T12:30:00Z")!
        check(OnlineDisplayPolicy.modifiedDate("2026-10-12T12:30:00Z") == OnlineDisplayPolicy.localDate(sameDate), "Local and online columns use the same timestamp format")
        check(OnlineDisplayPolicy.modifiedDate(String(repeating: "1", count: 65)) == "—", "Oversized provider date rejected")
        print("PASS online visibility policy and robust provider timestamps")
    }

    @MainActor static func sharedReadAndCredentialCases(id: String, session: URLSession) async throws {
        let reads = SharedDirectoryReads<Int>()
        var sharedLoads = 0
        let firstWaiter = Task { try await reads.value(for: "folder") {
            sharedLoads += 1; try await Task.sleep(nanoseconds: 100_000_000); return 42
        } }
        while sharedLoads == 0 { await Task.yield() }
        let secondWaiter = Task { try await reads.value(for: "folder") { sharedLoads += 1; return -1 } }
        await Task.yield()
        firstWaiter.cancel()
        do { _ = try await firstWaiter.value; fatalError("Cancelled waiter returned a listing") } catch is CancellationError {} catch { fatalError("Wrong cancellation error") }
        let sharedValue = try await secondWaiter.value
        check(sharedValue == 42 && sharedLoads == 1, "One cancelled pane does not cancel another pane or duplicate I/O")
        var pendingStarted = false
        let invalidatedWaiter = Task { try await reads.value(for: "invalidated") {
            pendingStarted = true; try await Task.sleep(nanoseconds: 10_000_000_000); return 1
        } }
        while !pendingStarted { await Task.yield() }
        reads.invalidate()
        do { _ = try await invalidatedWaiter.value; fatalError("Invalidated listing survived account/mutation change") } catch is CancellationError {} catch { fatalError("Wrong invalidation error") }
        let afterInvalidation = try await reads.value(for: "invalidated") { 7 }
        check(afterInvalidation == 7, "Fresh load after invalidation is not overwritten by old task")
        print("PASS shared display reads, per-waiter cancellation and mutation/account invalidation")

        for fails in [false, true] {
            var replyRaceWaiter: Task<Int, Error>?
            replyRaceWaiter = Task {
                try await reads.value(for: "reply-cancellation") {
                    replyRaceWaiter?.cancel()
                    if fails { throw URLError(.cannotConnectToHost) }
                    return 42
                }
            }
            do {
                _ = try await replyRaceWaiter!.value
                fatalError("Cancellation before returned reply was ignored")
            } catch is CancellationError {}
        }
        print("PASS cancelled display waiter discards success and failure racing its cancellation handler")

        let concurrentStore = MemoryTokens()
        let concurrentAPI = OneDriveClient(clientID: id, session: session, store: concurrentStore)
        let counterLock = NSLock()
        var refreshCount = 0
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                counterLock.lock(); refreshCount += 1; counterLock.unlock()
                Thread.sleep(forTimeInterval: 0.05)
                return (200, #"{"access_token":"shared-access","refresh_token":"shared-refresh","expires_in":3600}"#)
            }
            return (200, #"{"value":[]}"#)
        }
        async let concurrentLeft = concurrentAPI.children(of: "left")
        async let concurrentRight = concurrentAPI.children(of: "right")
        _ = try await (concurrentLeft, concurrentRight)
        check(refreshCount == 1, "Concurrent directory reads share one credential refresh")
        let pooledStore = MemoryTokens(), browser = OneDriveClient(clientID: id, session: session, store: pooledStore, retrySleep: { _ in })
        let transferA = browser.independentTransferClient(), transferB = browser.independentTransferClient()
        check(transferA !== browser && transferA !== transferB, "Transfer instances are independent")
        transferA.uploadRecoveryAccount = "synthetic-a"; transferB.uploadRecoveryAccount = "synthetic-b"
        check(browser.uploadRecoveryAccount == nil && transferA.uploadRecoveryAccount != transferB.uploadRecoveryAccount, "Recovery accounts remain per job")
        var pooledRefreshes = 0
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                counterLock.withLock { pooledRefreshes += 1 }
                Thread.sleep(forTimeInterval: 0.05)
                return (200, #"{"access_token":"pooled-access","refresh_token":"pooled-refresh","expires_in":3600}"#)
            }
            return (200, #"{"value":[]}"#)
        }
        async let pooledA = transferA.children(of: "job-a")
        async let pooledB = transferB.children(of: "job-b")
        async let pooledBrowser = browser.children(of: "visible")
        _ = try await (pooledA, pooledB, pooledBrowser)
        check(pooledRefreshes == 1 && pooledStore.value == "pooled-refresh", "Browser and transfers share one rotated refresh")
        _ = try await browser.browserListing(of: "shared-cache")
        MockMicrosoft.handler = { request in
            if request.httpMethod == "POST" { return (201, "{}") }
            return (429, "{}")
        }
        let priorHeaders = MockMicrosoft.headers; MockMicrosoft.headers = ["Retry-After": "0"]
        try await transferA.createFolder("New folder", parent: nil)
        do { _ = try await browser.browserListing(of: "shared-cache"); fatalError("Peer mutation left a stale cached browser listing actionable") }
        catch OneDriveFailure.temporarilyUnavailable { }
        MockMicrosoft.headers = priorHeaders
        print("PASS independent transfer mutation invalidates peer browser cache and cooldown without sharing job callbacks")
        try transferA.disconnect()
        check(pooledStore.value == nil, "Disconnect removes the shared credential")
        do { _ = try await transferB.children(); fatalError("Peer transfer survived shared disconnect") } catch {}
        print("PASS independent transfer clients keep job recovery isolated, share one authentication refresh and honor shared disconnect")
        let cancelStore = MemoryTokens(), cancelBrowser = OneDriveClient(clientID: id, session: session, store: cancelStore)
        let cancelledTransfer = cancelBrowser.independentTransferClient(), survivingTransfer = cancelBrowser.independentTransferClient()
        var pooledRefreshStarted = false, cancelRefreshes = 0
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                counterLock.withLock { pooledRefreshStarted = true; cancelRefreshes += 1 }
                Thread.sleep(forTimeInterval: 0.1)
                return (200, #"{"access_token":"remaining-access","refresh_token":"remaining-refresh","expires_in":3600}"#)
            }
            return (200, #"{"value":[]}"#)
        }
        let cancelledRead = Task { try await cancelledTransfer.children(of: "cancelled") }
        while !counterLock.withLock({ pooledRefreshStarted }) { await Task.yield() }
        let survivingRead = Task { try await survivingTransfer.children(of: "surviving") }
        cancelledRead.cancel()
        do { _ = try await cancelledRead.value; fatalError("Cancelled transfer completed read") } catch {}
        _ = try await survivingRead.value
        check(cancelRefreshes == 1 && cancelStore.value == "remaining-refresh", "One cancelled transfer must not cancel shared login refresh")
        print("PASS cancelling one transfer during token refresh preserves the other transfer and persisted rotated login")
        let detachedStore = MemoryTokens(), detachedID = UUID().uuidString
        var visibleClient: OneDriveClient? = OneDriveClient.browserClient(clientID: detachedID, make: {
            OneDriveClient(clientID: detachedID, session: session, store: detachedStore)
        })
        weak var releasedBrowser = visibleClient
        let detachedTransfer = visibleClient!.independentTransferClient()
        visibleClient = nil
        check(releasedBrowser == nil, "Transfer must not retain the closed browser client")
        let reopenedBrowser = OneDriveClient.browserClient(clientID: detachedID, make: {
            OneDriveClient(clientID: detachedID, session: session, store: detachedStore)
        })
        var detachedRefreshes = 0
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                counterLock.withLock { detachedRefreshes += 1 }
                Thread.sleep(forTimeInterval: 0.05)
                return (200, #"{"access_token":"detached-access","refresh_token":"detached-refresh","expires_in":3600}"#)
            }
            return (200, #"{"value":[]}"#)
        }
        async let detachedRead = detachedTransfer.children(of: "detached-job")
        async let reopenedRead = reopenedBrowser.children(of: "reopened-pane")
        _ = try await (detachedRead, reopenedRead)
        check(detachedRefreshes == 1 && detachedStore.value == "detached-refresh", "Closing/reopening pane must not create a second authentication owner")
        print("PASS weak browser lifetime and reopened pane share active transfer authentication without retaining the closed view client")
        let revokedStore = MemoryTokens()
        let revokedAPI = OneDriveClient(clientID: id, session: session, store: revokedStore)
        var refreshStarted = false
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                counterLock.lock(); refreshStarted = true; counterLock.unlock()
                Thread.sleep(forTimeInterval: 0.05)
                return (200, #"{"access_token":"old-access","refresh_token":"old-refresh","expires_in":3600}"#)
            }
            return (200, #"{"value":[]}"#)
        }
        let revokedRead = Task { try await revokedAPI.children() }
        while true {
            let started = counterLock.withLock { refreshStarted }
            if started { break }; await Task.yield()
        }
        try revokedAPI.disconnect()
        do { _ = try await revokedRead.value; fatalError("Read survived disconnect") } catch {}
        check(revokedStore.value == nil, "An in-flight refresh cannot restore a disconnected account")
        print("PASS shared token refresh and disconnect generation guard preserve account isolation")
        try await credentialRaceCases()
        try await storageIdentityCases(session)
        try await storageEntryCases(session)
    }

    @MainActor static func sharingAndSelectionCases(_ retryAPI: OneDriveClient, file: OneDriveItem) async throws {
        var shareRequests = 0
        var shareFile = file
        shareFile.parentReference = .init(id: "share-root", driveId: "owned-share-drive")
        var shareMetadata = #"{"id":"fixture-id","name":"fixture.txt","size":7,"eTag":"fixture-v1","file":{},"parentReference":{"id":"share-root","driveId":"owned-share-drive"}}"#
        var shareReply = (201, #"{"link":{"type":"view","scope":"anonymous","webUrl":"https://1drv.ms/fixture"}}"#)
        var shareTransportError: URLError?
        MockMicrosoft.handler = { request in
            if request.httpMethod == "GET" {
                if request.url!.path.hasSuffix("/me/drive/root") { return (200, #"{"id":"share-root","name":"root","folder":{},"root":{}}"#) }
                check(request.url!.path.hasSuffix("/items/fixture-id"), "Share verifies the exact selected object")
                return (200, shareMetadata)
            }
            shareRequests += 1
            check(request.httpMethod == "POST" && request.url!.path == "/v1.0/drives/owned-share-drive/items/fixture-id/createLink", "Share did not use the verified drive and object IDs")
            let payload = try JSONSerialization.jsonObject(with: body(request)) as! [String: Any]
            check(payload["type"] as? String == "view" && payload["scope"] as? String == "anonymous", "Share grants read-only access")
            check(payload["retainInheritedPermissions"] as? Bool == true, "Existing permissions retained")
            if let shareTransportError { throw shareTransportError }
            return shareReply
        }
        var rootShare = shareFile; rootShare.root = [:]
        var shortcutShare = shareFile; shortcutShare.remoteItem = .init()
        check(file.canShareFromMenu(selectedIDs: [file.id]) &&
              !file.canShareFromMenu(selectedIDs: [file.id, "second"]) &&
              !file.canShareFromMenu(selectedIDs: ["second"]) &&
              !file.canShareFromMenu(selectedIDs: []) &&
              !rootShare.canShare && !shortcutShare.canShare, "Sharing menu policy accepted an invalid selection")
        let dropRows = try JSONDecoder().decode([OneDriveItem].self, from: Data(#"""
            [{"id":"folder","name":"Ordner","folder":{}},
             {"id":"shortcut","name":"Verknüpfung","folder":{},"remoteItem":{}},
             {"id":"deleted","name":"Gelöscht","folder":{},"deleted":{}},
             {"id":"file","name":"Datei","file":{}}]
            """#.utf8))
        check(dropRows.map(\.canReceiveDrop) == [true, false, false, false],
              "Only an ordinary directory can become the online drop target")
        print("PASS online drop destination excludes shortcut and deleted folders")
        do {
            let selected = OneDriveItem(id: "logical", name: "Prüfung.txt", size: 1, folder: nil,
                lastModifiedDateTime: nil, eTag: "old", parentReference: .init(id: "parent", driveId: "drive"), providerID: "owned")
            let fresh = OneDriveItem(id: selected.id, name: selected.name, size: 9, folder: nil,
                lastModifiedDateTime: "2026-11-12T06:00:00Z", eTag: "new",
                parentReference: selected.parentReference, providerID: "owned")
            var replacement = fresh; replacement.providerID = "foreign"
            var moved = fresh; moved.parentReference = .init(id: "other", driveId: "drive")
            var changedDrive = fresh; changedDrive.parentReference = .init(id: "parent", driveId: "other")
            var deleted = fresh; deleted.deleted = .init()
            check(selected.matchesPropertiesEntry(fresh) && !selected.matchesPropertiesEntry(replacement) &&
                  !selected.matchesPropertiesEntry(moved) && !selected.matchesPropertiesEntry(changedDrive) &&
                  !selected.matchesPropertiesEntry(deleted) && !selected.matchesPropertiesEntry(dropRows[0]),
                  "Properties adopted a replacement/moved/deleted object or discarded fresh metadata")
            print("PASS clicked properties refresh the same object and refuse same-name replacements, moves and deleted entries")
        }
        for invalid in [rootShare, shortcutShare, file] {
            do { _ = try await retryAPI.createReadOnlyShareLink(invalid, confirmedAccount: "fixture"); fatalError("Root or shortcut was shared") } catch { }
        }
        do { _ = try await retryAPI.createReadOnlyShareLink(shareFile, confirmedAccount: ""); fatalError("Unconfirmed share accepted") }
        catch { check(error.localizedDescription == "cloud_share_selection", "Missing confirmation lost its selection error") }
        check(shareRequests == 0, "Invalid selection sent a share mutation")
        let shareAccount = try await retryAPI.accountIdentity()
        let validMetadata = shareMetadata
        shareMetadata = shareMetadata.replacingOccurrences(of: "fixture-v1", with: "changed")
        do { _ = try await retryAPI.createReadOnlyShareLink(shareFile, confirmedAccount: shareAccount); fatalError("Changed sharing target accepted") } catch { }
        check(shareRequests == 0, "Changed target sent a share mutation")
        shareMetadata = validMetadata.replacingOccurrences(of: "owned-share-drive", with: "foreign-drive")
        do { _ = try await retryAPI.createReadOnlyShareLink(shareFile, confirmedAccount: shareAccount); fatalError("Changed sharing drive accepted") } catch { }
        shareMetadata = validMetadata.replacingOccurrences(of: "share-root", with: "different-parent")
        do { _ = try await retryAPI.createReadOnlyShareLink(shareFile, confirmedAccount: shareAccount); fatalError("Changed sharing parent accepted") } catch { }
        check(shareRequests == 0, "Changed sharing drive or parent sent a mutation")
        print("PASS OneDrive sharing requires a verified drive and parent and never writes to a changed location")
        shareMetadata = validMetadata
        let shared = try await retryAPI.createReadOnlyShareLink(shareFile, confirmedAccount: shareAccount)
        check(shared.absoluteString == "https://1drv.ms/fixture" && shareRequests == 1, "Sharing link returned without automatic copy/open")
        shareReply = (503, "{}")
        do { _ = try await retryAPI.createReadOnlyShareLink(shareFile, confirmedAccount: shareAccount); fatalError("Failed share accepted") } catch { }
        check(shareRequests == 2, "Sharing mutation never replayed")
        shareReply = (200, #"{"link":{"type":"view","scope":"anonymous","webUrl":"https://contoso-my.sharepoint.com/fixture"}}"#)
        let existing = try await retryAPI.createReadOnlyShareLink(shareFile, confirmedAccount: shareAccount)
        check(existing.host == "contoso-my.sharepoint.com" && shareRequests == 3, "Existing SharePoint read-only link refused")
        let refusedLinks = [
            #"{"link":{"type":"view","scope":"anonymous","webUrl":"https://attacker.example/fixture"}}"#,
            #"{"link":{"type":"view","scope":"anonymous","webUrl":"https://contoso.sharepoint.com.attacker.example/fixture"}}"#,
            #"{"link":{"type":"view","scope":"anonymous","webUrl":"http://1drv.ms/fixture"}}"#,
            #"{"link":{"type":"view","scope":"anonymous","webUrl":"https://1drv.ms:1234/fixture"}}"#,
            #"{"link":{"type":"view","scope":"anonymous","webUrl":"https://login@1drv.ms/fixture"}}"#,
            #"{"link":{"type":"edit","scope":"anonymous","webUrl":"https://1drv.ms/fixture"}}"#,
            #"{"link":{"type":"view","scope":"organization","webUrl":"https://1drv.ms/fixture"}}"#,
            #"{"link":{"webUrl":"https://1drv.ms/fixture"}}"#,
            #"{"hasPassword":true,"link":{"type":"view","scope":"anonymous","webUrl":"https://1drv.ms/fixture"}}"#,
            "invalid JSON",
        ]
        for response in refusedLinks {
            shareReply = (201, response)
            do { _ = try await retryAPI.createReadOnlyShareLink(shareFile, confirmedAccount: shareAccount); fatalError("Untrusted share response accepted") }
            catch OneDriveFailure.message(let message) {
                check(message.contains(L10n.get("cloud_share_cancel_warning")), "Share may already exist without a warning")
            }
        }
        check(shareRequests == 3 + refusedLinks.count, "Malformed receipt replayed share mutation")
        print("PASS read-only sharing, retained permissions, no replay, trusted provider links and scope validation")
        let beforeDeniedShare = shareRequests
        shareReply = (403, #"{"error":{"code":"accessDenied","message":"Synthetic provider detail"}} "#)
        do {
            _ = try await retryAPI.createReadOnlyShareLink(shareFile, confirmedAccount: shareAccount)
            fatalError("Permission-denied share accepted")
        } catch {
            check((error as NSError).localizedDescription == "cloud_share_permission_denied",
                  "Provider denial did not explain the public-link permission requirement")
        }
        check(shareRequests == beforeDeniedShare + 1, "Permission denial retried the link request")
        check(HistoryFailure.presentation(CloudConnection.failure("cloud_share_permission_denied")) ==
              L10n.get("cloud_share_permission_denied"), "Share denial is not presented as localized text")
        print("PASS permission-denied OneDrive share shows a localized explanation without retrying")

        let beforeUncertainShare = shareRequests
        shareTransportError = URLError(.networkConnectionLost)
        do {
            _ = try await retryAPI.createReadOnlyShareLink(shareFile, confirmedAccount: shareAccount)
            fatalError("A sharing link was reported without a provider reply")
        } catch {
            check(HistoryFailure.presentation(error).contains(L10n.get("cloud_share_cancel_warning")),
                  "Lost OneDrive sharing response did not warn about a possibly active link")
        }
        shareTransportError = nil
        for status in [307, 308, 408, 503] {
            shareReply = (status, "{}")
            do {
                _ = try await retryAPI.createReadOnlyShareLink(shareFile, confirmedAccount: shareAccount)
                fatalError("A sharing link was reported after HTTP \(status)")
            } catch {
                check(HistoryFailure.presentation(error).contains(L10n.get("cloud_share_cancel_warning")),
                      "HTTP \(status) did not warn about a possibly active link")
            }
        }
        shareReply = (429, "{}")
        do {
            _ = try await retryAPI.createReadOnlyShareLink(shareFile, confirmedAccount: shareAccount)
            fatalError("Throttled sharing request reported success")
        } catch OneDriveFailure.temporarilyUnavailable(let code, _) {
            check(code == 429, "Definite rejection lost its OneDrive retry status")
        }
        check(shareRequests == beforeUncertainShare + 6, "A failed sharing request sent multiple mutations")
        print("PASS OneDrive sharing stops redirects, warns after uncertain replies, preserves definite rejection and sends no second mutation")
    }

    @MainActor private static func shareCancellationCases() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            MockMicrosoft.deferResponse = nil
            MockMicrosoft.didStop = nil
        }
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens())
        let metadata = #"{"id":"owned-item","name":"Owned.txt","size":4,"eTag":"v1","file":{},"parentReference":{"id":"root-id","driveId":"owned-drive"}}"#
        let selected = try JSONDecoder().decode(OneDriveItem.self, from: Data(metadata.utf8))
        let lock = NSLock()
        var posts = 0
        var stopped = false
        var deliver: (() -> Void)?
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture-access","expires_in":3600}"#)
            }
            if request.url?.path == "/v1.0/me/drive/root" {
                return (200, #"{"id":"root-id","name":"Root","folder":{},"root":{}}"#)
            }
            if request.url?.path.hasSuffix("/children") == true { return (200, #"{"value":[]}"#) }
            if request.httpMethod == "POST" {
                check(request.url?.path == "/v1.0/drives/owned-drive/items/owned-item/createLink", "Wrong public link endpoint")
                return (201, #"{"link":{"type":"view","scope":"anonymous","webUrl":"https://1drv.ms/synthetic"}}"#)
            }
            check(request.url?.path == "/v1.0/me/drive/items/owned-item", "Unexpected sharing preflight request")
            return (200, metadata)
        }
        let account = try await client.accountIdentity()

        for cancelsAfterSubmission in [false, true] {
            lock.withLock { deliver = nil; stopped = false }
            MockMicrosoft.deferResponse = { request, finish in
                lock.withLock {
                    if request.httpMethod == "POST" { posts += 1 }
                    let deferRequest = cancelsAfterSubmission ? request.httpMethod == "POST"
                        : request.url?.path == "/v1.0/me/drive/items/owned-item"
                    if deferRequest { deliver = finish }
                    return deferRequest
                }
            }
            MockMicrosoft.didStop = { request in
                let expected = cancelsAfterSubmission ? request.httpMethod == "POST"
                    : request.url?.path == "/v1.0/me/drive/items/owned-item"
                if expected { lock.withLock { stopped = true } }
            }

            let share = Task { try await client.createReadOnlyShareLink(selected, confirmedAccount: account) }
            let requestDeadline = ProcessInfo.processInfo.systemUptime + 4
            while lock.withLock({ deliver == nil }) && ProcessInfo.processInfo.systemUptime < requestDeadline {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            guard let lateReply = lock.withLock({ deliver }) else {
                share.cancel()
                fatalError("Share request did not reach the expected cancellation boundary")
            }
            share.cancel()
            let acknowledgementDeadline = ProcessInfo.processInfo.systemUptime + 4
            while !lock.withLock({ stopped }) && ProcessInfo.processInfo.systemUptime < acknowledgementDeadline {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            check(lock.withLock { stopped }, "The cancelled share continued using the transport")
            lateReply()
            do {
                _ = try await share.value
                fatalError("A cancelled OneDrive request reported a public link")
            } catch is CancellationError {
                // Cancellation may arrive during the API's own checks or the underlying request.
            } catch let error as URLError {
                check(error.code == .cancelled, "The cancelled request reported an unrelated network failure")
            }
            check(lock.withLock { posts } == (cancelsAfterSubmission ? 1 : 0), "A cancelled share started or replayed a mutation")
        }
        MockMicrosoft.deferResponse = nil
        let listing = try await client.children()
        check(listing.isEmpty, "A cancelled share affected the next independent list request")
        print("PASS OneDrive cancels before submission without a POST and after submission without replay or displaying a late link")
    }
}
