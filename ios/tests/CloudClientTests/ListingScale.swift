import Foundation

/// Measures actual logical-reference generation without a provider, credentials,
/// fixture files or UI timing. Kept separate from the long-running client test.
@MainActor enum CloudListingScaleQA {
    static func runBackgroundAuthorizationLoss() async throws {
        let expiredKeys = ["drive": "cloud_google_login_expired", "dropbox": "cloud_login_incomplete",
                           "iclouddrive": "cloud_icloud_verification", "onedrive": "cloud_login_incomplete"]
        let listing = Data(#"[{"Name":"Warm.txt","Path":"Warm.txt","Size":3,"IsDir":false,"ID":"owned-row"}]"#.utf8)
        for (kind, key) in expiredKeys.sorted(by: { $0.key < $1.key }) {
            let profile = CloudConnection(name: "Background auth fixture", kind: kind, remote: "fixture",
                                          configPath: "/private/tmp/unused-background-auth.conf")
            var error: NSError?
            var hold = false
            var pending: (String, (Data?, NSError?) -> Void)?
            var cancelled: String?
            let client = CloudFileClient(profile, transport: { id, _, operation, _, _, _, reply in
                if operation == "mkdir" { reply(Data(), nil); return }
                if hold {
                    hold = false
                    pending = (id, reply)
                } else if let error {
                    reply(nil, error)
                } else {
                    reply(listing, nil)
                }
            }, cancel: { cancelled = $0 }, wait: { _ in })
            let worker = client.independentTransferClient()
            var notices: [String] = []
            let observer = NotificationCenter.default.addObserver(forName: OneDriveClient.listingChanged, object: nil, queue: nil) { event in
                MainActor.assumeIsolated {
                    guard let id = event.object as? String, let error = event.userInfo?["accessError"] as? Error,
                          HistoryFailure(error).accountAction == .signIn else { return }
                    notices.append(id)
                }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            let warm = try await client.browserListing(of: nil)
            guard warm.items.map(\.name) == ["Warm.txt"] else { fatalError("Warm fixture missing") }
            for allowed in [CloudProviderErrors.classify(Data("HTTP 403".utf8)),
                            CloudProviderErrors.temporary("cloud_timeout")] {
                error = allowed
                do { _ = try await worker.children(of: nil); fatalError("Failed list returned a result") } catch { }
                guard notices.isEmpty else { fatalError("An outage or file denial reset the account") }
            }
            error = nil
            for cancel in [true, false] {
                hold = true
                let task = Task { try await worker.children(of: nil) }
                let deadline = ContinuousClock.now.advanced(by: .seconds(2))
                while pending == nil, ContinuousClock.now < deadline { await Task.yield() }
                guard let reply = pending else { fatalError("The delayed provider request never started") }
                if cancel {
                    task.cancel()
                    guard cancelled == reply.0 else { fatalError("The held request was not cancelled") }
                } else {
                    try await client.createFolder("Superseding revision", parent: nil)
                }
                pending = nil
                reply.1(nil, CloudConnection.failure(key))
                do { _ = try await task.value; fatalError("Expired list returned a result") } catch { }
                guard notices.isEmpty else { fatalError("A cancelled or superseded request reset the account") }
            }
            error = nil
            _ = try await client.browserListing(of: nil)
            error = CloudConnection.failure(key)
            do { _ = try await worker.children(of: nil); fatalError("Expired account returned a result") } catch {
                guard HistoryFailure(error).accountAction == .signIn else { throw error }
            }
            guard notices == [client.clientID] else { fatalError("Background expiry missed the owning account") }
            error = CloudProviderErrors.temporary("cloud_timeout")
            do { _ = try await client.browserListing(of: nil); fatalError("An old list survived background expiry") }
            catch { guard CloudProviderErrors.cooldown(error) != nil else { throw error } }
        }
        print("PASS rclone background expiry across four providers invalidates only the owning account and discards cancelled or obsolete replies")
    }

    static func runBrowserListingLateReply() async throws {
        let profile = CloudConnection(name: "Listing deadline QA", kind: "drive", remote: "fixture",
                                      configPath: "/private/tmp/unused-listing.conf")
        let old = Data(#"[{"Name":"Old.txt","Path":"Old.txt","Size":3,"IsDir":false,"ID":"old"}]"#.utf8)
        let fresh = Data(#"[{"Name":"New.txt","Path":"New.txt","Size":5,"IsDir":false,"ID":"new"}]"#.utf8)
        let late = Data(#"[{"Name":"Late.txt","Path":"Late.txt","Size":7,"IsDir":false,"ID":"late"}]"#.utf8)
        var now = Date(), response = old, requests = 0
        var hold = false
        var cancelled: String?
        var waiting: (String, (Data?, NSError?) -> Void)?
        let transport: CloudFileClient.Transport = { id, _, _, _, _, _, reply in
            requests += 1
            if hold {
                hold = false
                waiting = (id, reply)
            } else {
                reply(response, nil)
            }
        }
        func makeClient(listingTimeout: TimeInterval = 0.15) -> CloudFileClient {
            CloudFileClient(profile, transport: transport, cancel: { cancelled = $0 },
                            clock: { now }, monotonicNow: { now.timeIntervalSinceReferenceDate },
                            wait: { _ in fatalError("An expired read budget must never schedule another backend attempt") },
                            listingTimeout: listingTimeout)
        }
        let client = makeClient()
        let warm = try await client.browserListing(of: nil)
        guard warm.items.map(\.name) == ["Old.txt"], warm.cachedAt == nil else {
            fatalError("Missing fresh test listing")
        }

        hold = true
        var completed = 0
        let waiters = (0..<2).map { _ in
            Task {
                defer { completed += 1 }
                return try await client.browserListing(of: nil)
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        while completed < waiters.count, ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard let held = waiting else { fatalError("The test transport received no held request") }
        guard completed == waiters.count, cancelled == held.0 else {
            held.1(nil, NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
            for task in waiters { _ = await task.result }
            fatalError("Cloud listing stayed busy waiting for cancellation acknowledgement")
        }
        defer {
            if waiting?.0 == held.0 { waiting = nil; held.1(late, nil) }
        }
        for task in waiters {
            let cached = try await task.value
            guard cached.items.map(\.name) == ["Old.txt"], cached.cachedAt == now,
                  cached.warningKey == "cloud_timeout", (cached.retryAfter ?? 0) > 0 else {
                fatalError("The timed-out listing did not return the dated snapshot with a retry hint")
            }
        }
        let cooldown = try await client.browserListing(of: nil)
        guard cooldown.cachedAt == now, requests == 2 else {
            fatalError("The waiters or cooldown started an extra provider request")
        }
        now = now.addingTimeInterval(cooldown.retryAfter ?? 0)
        response = fresh
        let retry = try await client.browserListing(of: nil)
        held.1(late, nil)
        waiting = nil
        let subsequent = try await client.browserListing(of: nil)
        for view in [retry, subsequent] {
            guard view.items.map(\.name) == ["New.txt"], view.cachedAt == nil, view.warningKey == nil else {
                fatalError("The late response affected the fresh listing")
            }
        }
        print("PASS cloud listing deadline returns one timed snapshot to two waiters before a late callback")

        // A frozen wall clock must not leave enough time for the first two-second
        // retry after the elapsed read deadline.
        let cold = makeClient(listingTimeout: 2.25)
        hold = true
        let before = requests
        var finished = false
        let firstVisit = Task {
            defer { finished = true }
            return try await cold.browserListing(of: nil)
        }
        let coldDeadline = ProcessInfo.processInfo.systemUptime + 4
        while !finished, ProcessInfo.processInfo.systemUptime < coldDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard let heldCold = waiting else { fatalError("The cold listing never reached the test transport") }
        defer {
            if waiting?.0 == heldCold.0 { waiting = nil; heldCold.1(late, nil) }
        }
        guard finished, cancelled == heldCold.0,
              case .failure(let error) = await firstVisit.result else {
            fatalError("First visit failed to return a retryable timeout before its provider callback")
        }
        let timeout = error as NSError
        guard timeout.localizedDescription == "cloud_timeout",
              let delay = timeout.userInfo["retryAfter"] as? TimeInterval, delay > 0 else {
            fatalError("First visit did not supply the retry interval")
        }
        do {
            _ = try await cold.browserListing(of: nil)
            fatalError("A first visit returned cached entries that had never been fetched")
        } catch {
            guard (error as NSError).localizedDescription == "cloud_timeout", requests == before + 1 else {
                fatalError("First visit's cooldown issued another request or threw the wrong error")
            }
        }
        now = now.addingTimeInterval(delay)
        let firstFresh = try await cold.browserListing(of: nil)
        heldCold.1(late, nil)
        waiting = nil
        let afterLate = try await cold.browserListing(of: nil)
        guard requests == before + 3 else { fatalError("Retry issued an unexpected request count") }
        for view in [firstFresh, afterLate] {
            guard view.items.map(\.name) == ["New.txt"], view.cachedAt == nil, view.warningKey == nil else {
                fatalError("The first successful listing did not survive the late callback")
            }
        }
        print("PASS cold cloud listing times out without fabricating cached entries and retries after cooldown")
    }

    static func runFolderSizeLateReply() async throws {
        let profile = CloudConnection(name: "Folder-size QA", kind: "drive", remote: "fixture",
                                      configPath: "/private/tmp/unused-size.conf")
        let root = Data(#"[{"Name":"Folder","Path":"Folder","Size":-1,"IsDir":true,"ID":"folder"}]"#.utf8)
        let children = Data(#"[{"Name":"First.txt","Path":"First.txt","Size":5,"IsDir":false,"ID":"first"},{"Name":"Nested","Path":"Nested","Size":-1,"IsDir":true,"ID":"nested"}]"#.utf8)
        let fresh = Data(#"[{"Name":"Second.txt","Path":"Second.txt","Size":7,"IsDir":false,"ID":"second"}]"#.utf8)
        let late = Data(#"[{"Name":"Übrig.txt","Path":"Übrig.txt","Size":1000,"IsDir":false,"ID":"late"},{"Name":"ÜBRIG.TXT","Path":"ÜBRIG.TXT","Size":1000,"IsDir":false,"ID":"other"}]"#.utf8)
        var hold: String?, cancelled: String?
        var waiting: (String, (Data?, NSError?) -> Void)?
        let client = CloudFileClient(profile, transport: { id, _, _, path, _, _, reply in
            if hold == path {
                hold = nil
                waiting = (id, reply)
            } else {
                switch path {
                case "": reply(root, nil)
                case "Folder": reply(children, nil)
                default: reply(fresh, nil)
                }
            }
        }, cancel: { cancelled = $0 })
        guard let folder = try await client.children(of: nil).first else { fatalError("Missing test folder") }
        for (path, bytes) in [("", Int64(0)), ("Folder/Nested", Int64(5))] {
            hold = path
            var outcome: BoundedFolderSize.Report?
            let task = Task {
                // Allow the simulated scan to time out while leaving enough
                // time for the final identity check on a busy CI runner.
                let report = try await CommanderOnlineTools.verifiedFolderSize(client, selected: folder, timeout: 2).report
                outcome = report
                return report
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 6
            while outcome == nil, ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            guard let held = waiting else { fatalError("The test transport did not receive the held read") }
            let finishedWithoutReply = outcome != nil && cancelled == held.0
            if !finishedWithoutReply {
                held.1(nil, NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
                _ = try await task.value
                fatalError("Folder size stayed busy waiting for cancellation acknowledgement")
            }
            let report = try await task.value
            guard report.bytes == bytes && report.limit == "folder_size_time_limit" && !report.complete else {
                fatalError("Folder-size timeout at \(path): expected \(bytes) bytes, got \(report)")
            }
            let retry = try await CommanderOnlineTools.verifiedFolderSize(client, selected: folder)
            held.1(late, nil)
            waiting = nil; cancelled = nil
            let nested = try await client.children(of: folder.id).first(where: \.isFolder)
            guard let nested else { fatalError("Missing nested test folder") }
            let display = try await client.browserListing(of: nested.id)
            guard retry.report.complete, retry.report.bytes == 12, report.bytes == bytes,
                  display.items.map(\.name) == ["Second.txt"], display.warningKey == nil else {
                fatalError("A late response changed the retry's verified data or the current listing")
            }
        }
        print("PASS folder-size deadline returns partial bytes before a late provider callback and retry stays fresh")
    }

    static func runIdentityTimeout() async throws {
        let profile = CloudConnection(name: "Identity lock QA", kind: "drive", remote: "fixture",
                                      configPath: "/private/tmp/unused-identity.conf")
        var listing = Data(#"[{"Name":"Old.txt","Path":"Old.txt","Size":3,"IsDir":false,"ID":"old"}]"#.utf8)
        var timedOut = false
        var providerReads = 0
        let client = CloudFileClient(profile, transport: { _, _, _, _, _, _, reply in
            providerReads += 1
            reply(listing, nil)
        }, configurationIdentity: {
            if timedOut { throw CloudProviderErrors.temporary("cloud_timeout") }
            return "same-test-account"
        })
        let first = try await client.browserListing(of: nil)
        guard first.items.map(\.name) == ["Old.txt"] else { fatalError("Initial listing did not warm the cache") }
        var refreshAnnouncements = 0
        let observer = NotificationCenter.default.addObserver(forName: OneDriveClient.listingChanged, object: nil, queue: nil) { note in
            MainActor.assumeIsolated {
                if note.object as? String == client.clientID { refreshAnnouncements += 1 }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        timedOut = true
        do {
            _ = try await client.browserListing(of: nil)
            fatalError("Identity timeout delivered an unverified listing")
        } catch {
            guard CloudProviderErrors.cooldown(error) != nil, HistoryFailure(error).accountAction == nil else { throw error }
        }
        guard providerReads == 1, refreshAnnouncements == 0 else {
            fatalError("Identity timeout requested an immediate refresh outside the retry budget")
        }
        timedOut = false
        listing = Data(#"[{"Name":"New.txt","Path":"New.txt","Size":3,"IsDir":false,"ID":"new"}]"#.utf8)
        let retry = try await client.browserListing(of: nil)
        guard providerReads == 2, retry.cachedAt == nil, retry.items.map(\.name) == ["New.txt"] else {
            fatalError("Retry did not fetch the current folder after identity contention")
        }
        print("PASS identity timeout is retryable, publishes no refresh notification and the next request reads fresh data")
    }

    static func runCancellation() async throws {
        let rootListing = Data(#"[{"Name":"Folder","Path":"Folder","Size":-1,"IsDir":true,"ID":"folder"},{"Name":"Warm.txt","Path":"Warm.txt","Size":3,"IsDir":false,"ID":"warm"}]"#.utf8)
        for lateError in [false, true] {
            let profile = CloudConnection(name: "Cancellation QA", kind: "drive", remote: "fixture", configPath: "/private/tmp/unused.conf")
            var holdNextCheck = false, quota = false
            var pending: CheckedContinuation<String, Error>?
            let client = CloudFileClient(profile, transport: { _, _, _, path, _, _, reply in
                if path == "Folder" {
                    holdNextCheck = true
                    reply(Data("[]".utf8), nil)
                } else {
                    reply(quota ? nil : rootListing, quota ? CloudProviderErrors.temporary("cloud_google_quota", cooldown: 60) : nil)
                }
            }, configurationIdentity: {
                guard holdNextCheck else { return "current-account" }
                holdNextCheck = false
                return try await withCheckedThrowingContinuation { pending = $0 }
            })
            let original = try await client.browserListing(of: nil)
            guard let folder = original.items.first(where: \.isFolder) else { fatalError("Fixture folder missing") }
            let leaving = Task { try await client.browserListing(of: folder.id) }
            let deadline = Date().addingTimeInterval(3)
            while pending == nil, Date() < deadline { await Task.yield() }
            guard let pending else { fatalError("Postflight was not reached") }
            leaving.cancel()
            do { _ = try await leaving.value; fatalError("Cancelled listing completed") } catch is CancellationError {}
            if lateError { pending.resume(throwing: CloudConnection.failure("cloud_config_changed")) }
            else { pending.resume(returning: "obsolete-account") }
            // Allow the abandoned loader to process its reply before the peer
            // asks for its last known list while the provider is rate-limiting.
            for _ in 0..<100 { await Task.yield() }
            quota = true
            let peer = try await client.browserListing(of: nil)
            guard peer.cachedAt != nil, peer.items.map(\.id) == original.items.map(\.id) else {
                fatalError("Abandoned postflight changed the peer listing")
            }
            print("PASS cancelled cloud postflight preserves peer cache after late \(lateError ? "error" : "obsolete identity")")
        }
    }

    static func run() async throws {
        for count in [5_000, 10_000, 20_000] {
            let profile = RemoteConnection(name: "Listing scale QA", scheme: "ftp", host: "fixture.invalid",
                port: 21, user: "fixture", root: "/", keyPath: "")
            var entries = (0..<count).map {
                RemoteDirectoryItem(name: "Grüsse-\($0).txt", directory: false, size: 7,
                    modified: "2026-10-30T00:00:00Z", unsafe: false, fingerprint: "fixed-\($0)")
            }
            var bytes = try JSONEncoder().encode(entries)
            let transport: RemoteFileClient.Transport = { _, _, _, operation, path, _, _, reply in
                guard operation == "list", path == "/" else {
                    reply(nil, RemoteConnection.failure("remote_invalid")); return
                }
                reply(bytes, nil)
            }
            let client = RemoteFileClient(profile, transport: transport, password: { nil })
            let start = ProcessInfo.processInfo.systemUptime
            let first = try await client.children(of: nil)
            let cold = ProcessInfo.processInfo.systemUptime - start
            let expected = Dictionary(uniqueKeysWithValues: first.map { ($0.name, $0.id) })
            let peer = RemoteFileClient(profile, transport: transport, password: { nil })
            let warmStart = ProcessInfo.processInfo.systemUptime
            let second = try await peer.children(of: nil)
            let warm = ProcessInfo.processInfo.systemUptime - warmStart
            guard first.count == count, second.count == count,
                  second.allSatisfy({ expected[$0.name] == $0.id }),
                  Set(first.map(\.id)).count == count else { fatalError("Listing lost entries or stable references") }
            for item in [first[0], first[count / 2], first[count - 1]] {
                guard try peer.persistentPath(item.id) == "/" + item.name else { fatalError("Peer lost original reference") }
            }
            // Provider-exact spelling changes must retain the stable alias.
            entries[0] = RemoteDirectoryItem(name: "Gru\u{308}sse-0.txt", directory: false, size: 7,
                modified: "2026-10-30T00:00:00Z", unsafe: false, fingerprint: "fixed-0")
            bytes = try JSONEncoder().encode(entries)
            let refreshed = try await peer.children(of: nil)
            guard refreshed[0].id == first[0].id,
                  Array(try client.persistentPath(first[0].id)!.utf8) == Array(("/" + entries[0].name).utf8) else {
                fatalError("Unicode provider spelling changed reference identity")
            }
            print("PASS listing-scale count=\(count) coldSeconds=\(cold) warmSeconds=\(warm) stablePeerIDs=true exactUnicode=true")
        }
        try await relocatedAliases()
        try await providerListing()
        try await cancelledDirectoryDecoder()
    }

    private static func providerListing() async throws {
        let count = 20_000
        let profile = CloudConnection(name: "Provider listing scale QA", kind: "drive", remote: "fixture",
                                      configPath: "/private/tmp/unused-listing-scale.conf")
        let payload = try JSONSerialization.data(withJSONObject: (0..<count).map { index -> [String: Any] in
            let name = "Prüfung-\(index)-日本語.txt"
            return ["Name": name, "Path": name, "Size": 3, "IsDir": false, "ID": "entry-\(index)"]
        })
        var reads = 0
        let client = CloudFileClient(profile, transport: { _, _, operation, path, _, _, reply in
            guard operation == "list", path.isEmpty else {
                reply(nil, CloudConnection.failure("cloud_invalid")); return
            }
            reads += 1
            reply(payload, nil)
        }, configurationIdentity: { "owned-listing-scale" })
        let browser = CloudFileClient.browserClient(profile, make: { client })
        let peer = CloudFileClient.browserClient(profile)
        let started = ProcessInfo.processInfo.systemUptime
        var lastTick = started
        var longestGap: TimeInterval = 0
        let monitor = Task { @MainActor in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                let now = ProcessInfo.processInfo.systemUptime
                longestGap = max(longestGap, now - lastTick)
                lastTick = now
            }
        }
        defer { monitor.cancel() }
        async let first = browser.browserListing(of: nil)
        async let second = peer.browserListing(of: nil)
        let (left, right) = try await (first, second)
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        longestGap = max(longestGap, ProcessInfo.processInfo.systemUptime - lastTick)
        guard left.items.count == count, right.items.count == count, reads == 1,
              Set(left.items.map(\.id)).count == count, left.items.map(\.id) == right.items.map(\.id),
              left.items.allSatisfy({ $0.name.hasSuffix("-日本語.txt") }) else {
            fatalError("Large listing mismatch: left \(left.items.count), right \(right.items.count), requests \(reads)")
        }
        print("PASS provider listing-scale count=\(count) peers=2 requests=\(reads) seconds=\(elapsed) mainActorLongestGap=\(longestGap)")
    }

    private static func cancelledDirectoryDecoder() async throws {
        let profile = RemoteConnection(name: "Decode cancellation QA", scheme: "ftp", host: "fixture.invalid",
                                       port: 21, user: "fixture", root: "/", keyPath: "")
        let gate = DispatchSemaphore(value: 0)
        let (events, continuation) = AsyncStream<Bool>.makeStream()
        let client = RemoteFileClient(profile, transport: { _, _, _, _, _, _, _, respond in respond(Data(), nil) },
            password: { nil }, decodeDirectory: { _ in
                continuation.yield(false)
                let released = gate.wait(timeout: .now() + 5)
                continuation.yield(released == .success && Task.isCancelled)
                continuation.finish()
                return []
            })
        let reader = Task { try await client.children(of: nil) }
        var results = events.makeAsyncIterator()
        let began = await results.next()
        guard began == false else { fatalError("Directory decoder did not start") }
        reader.cancel()
        gate.signal()
        let cancelled = await results.next()
        guard cancelled == true else { fatalError("Cancellation did not reach the directory decoder") }
        do { _ = try await reader.value; fatalError("Cancelled directory decoder delivered an obsolete list") }
        catch is CancellationError {}
        print("PASS cancelled directory decoder terminates without delivering an obsolete listing")
    }

    private static func relocatedAliases() async throws {
        let profile = RemoteConnection(name: "Alias QA", scheme: "ftp", host: "fixture.invalid",
            port: 21, user: "fixture", root: "/", keyPath: "")
        func folder(_ name: String) -> RemoteDirectoryItem {
            .init(name: name, directory: true, size: 0, modified: "fixed", fingerprint: "folder-" + name)
        }
        let child = RemoteDirectoryItem(name: "Child.txt", directory: false, size: 7, modified: "fixed", fingerprint: "child")
        var tree = ["/": [folder("Folder"), folder("Vacant")], "/Folder": [child], "/Vacant": [child]]
        let transport: RemoteFileClient.Transport = { _, _, _, operation, path, destination, _, reply in
            do {
                if operation == "list", let entries = tree[path] {
                    reply(try JSONEncoder().encode(entries), nil)
                } else if operation == "rename", path == "/Folder", destination == "/Vacant" {
                    tree["/"] = [folder("Vacant")]
                    tree["/Vacant"] = tree.removeValue(forKey: "/Folder")
                    reply(Data(), nil)
                } else { throw RemoteConnection.failure("remote_invalid") }
            } catch { reply(nil, error as NSError) }
        }
        let first = RemoteFileClient(profile, transport: transport, password: { nil })
        let root = try await first.children(of: nil)
        let source = root.first { $0.name == "Folder" }!
        let staleTarget = root.first { $0.name == "Vacant" }!
        let sourceChild = try await first.children(of: source.id)[0]
        let staleChild = try await first.children(of: staleTarget.id)[0]
        // External removal leaves existing UI/History references alive. A move
        // into that now-vacant name must retain every alias, across client peers.
        tree["/"] = [folder("Folder")]; tree.removeValue(forKey: "/Vacant")
        let peer = RemoteFileClient(profile, transport: transport, password: { nil })
        try await peer.rename(source, to: "Vacant")
        for (id, path) in [(source.id, "/Vacant"), (staleTarget.id, "/Vacant"),
                           (sourceChild.id, "/Vacant/Child.txt"), (staleChild.id, "/Vacant/Child.txt")] {
            guard try first.persistentPath(id) == path, try peer.persistentPath(id) == path else {
                fatalError("Relocation discarded a live shared alias")
            }
        }
        for id in [source.id, staleTarget.id] {
            let current = try await peer.metadata(id)
            guard current.id == id, current.name == "Vacant", current.isFolder else { fatalError("Alias metadata mismatch") }
        }
        let listing = try await first.children(of: source.id)
        guard listing.count == 1, listing[0].name == child.name,
              try peer.persistentPath(listing[0].id) == "/Vacant/Child.txt" else { fatalError("Reverse index stale after relocation") }
        print("PASS shared folder/descendant aliases survive relocation into externally vacated destination; metadata retains caller IDs")
    }
}
