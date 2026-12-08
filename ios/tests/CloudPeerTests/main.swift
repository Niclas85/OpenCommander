import Foundation
import Darwin

private struct Failure: Error { let message: String }
@MainActor private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw Failure(message: message) }
}
@MainActor private func rejects(_ body: () async throws -> Void, _ message: String) async throws {
    do { try await body() } catch { return }; throw Failure(message: message)
}
private final class MemoryTokens: OneDriveTokenStore {
    func read(clientID: String) throws -> String? { nil }
    func write(_ token: String?, clientID: String) throws {}
}
@MainActor private final class Backend {
    var names = ["Original.txt"]
    var unavailable = false
    var cooldown: TimeInterval = 60
    var delayed = false
    var pending: [(Data?, NSError?) -> Void] = []
    var reads = 0
    var now = Date(timeIntervalSince1970: 1_700_000_000)
    var downloads: [String: (URL, (Data?, NSError?) -> Void)] = [:]
    var cancelled: [String] = []
    func listing() throws -> Data {
        try JSONSerialization.data(withJSONObject: names.map {
            ["Name": $0, "Path": $0, "Size": 1, "IsDir": false, "ModTime": "2026-10-30T00:00:00Z", "ID": "fixture-" + $0] as [String: Any]
        })
    }
    func client(_ profile: CloudConnection, clock: (() -> Date)? = nil,
                identity: (() async throws -> String)? = nil) -> CloudFileClient {
        CloudFileClient(profile, transport: { [self] id, _, operation, path, _, local, complete in
            do {
                switch operation {
                case "list":
                    reads += 1
                    if unavailable { throw CloudProviderErrors.temporary("cloud_rate_limited", cooldown: cooldown) }
                    if delayed { pending.append(complete); return }
                    complete(try listing(), nil)
                case "mkdir": names.append(path); complete(Data(), nil)
                case "download":
                    guard let local else { throw Failure(message: "missing own download target") }
                    downloads[id] = (local, complete)
                default: throw Failure(message: "unexpected operation " + operation)
                }
            } catch { complete(nil, error as NSError) }
        }, cancel: { [self] id in
            Task { @MainActor in
                cancelled.append(id)
                downloads.removeValue(forKey: id)?.1(nil, NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
            }
        }, clock: clock ?? { self.now }, monotonicNow: { self.now.timeIntervalSinceReferenceDate }, wait: { _ in },
           configurationIdentity: identity ?? { "synthetic-binding:" + profile.root })
    }
}
@main private struct Main {
    @MainActor static func main() async {
        setbuf(stdout, nil)
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) {
            fputs("FAIL cloud peer test exceeded30 seconds\n", stderr); exit(1)
        }
        do { try await run() }
        catch { fputs("FAIL \(error)\n", stderr); exit(1) }
    }
    @MainActor static func run() async throws {
        var passed = 0
        func pass(_ text: String) { passed += 1; print("PASS " + text) }
        do {
            let profile = CloudConnection(name: "Google revision fixture", kind: "drive", remote: "fixture",
                                          configPath: "/private/tmp/unused-google-revision.conf")
            let before = GoogleNativeDocumentRevision(id: "owned_document", title: "Original",
                mimeType: "application/vnd.google-apps.document", etag: "\"original\"", version: "1",
                parents: [.init(id: "fixture_parent")], labels: .init(trashed: false))
            let after = GoogleNativeDocumentRevision(id: before.id, title: "Renamed",
                mimeType: before.mimeType, etag: "\"renamed\"", version: "2",
                parents: before.parents, labels: before.labels)
            var observations = 0, writes = 0
            let client = CloudFileClient(profile, transport: { _, _, operation, _, raw, _, complete in
                do {
                    if operation == "list" {
                        complete(try JSONSerialization.data(withJSONObject: [
                            ["Name": "Original.docx", "Path": "Original.docx", "Size": -1, "IsDir": false, "ID": before.id]
                        ]), nil)
                        return
                    }
                    try check(operation == "google-native-rename", "Unexpected Google fixture operation")
                    guard let raw else { throw Failure(message: "Missing Google metadata request") }
                    let request = try JSONDecoder().decode(GoogleNativeDocumentRename.self, from: Data(raw.utf8))
                    try check(request.configurationIdentity == "fixture-binding" && request.objectID == before.id,
                              "Google revision proof used the wrong account or object")
                    if request.observationOnly == true {
                        observations += 1
                        complete(try JSONEncoder().encode(before), nil)
                    } else {
                        try check(observations == 1 && request.expectedRevision == before && request.listingVersion != nil,
                                  "Relocation did not submit the exact observed revision")
                        writes += 1
                        complete(try JSONEncoder().encode(after), nil)
                    }
                } catch { complete(nil, error as NSError) }
            }, cancel: { _ in }, configurationIdentity: { "fixture-binding" })
            let items = try await client.children(of: nil)
            guard let item = items.first else { throw Failure(message: "Missing native fixture document") }
            var listingAnnouncements = 0
            let observer = NotificationCenter.default.addObserver(forName: OneDriveClient.listingChanged, object: nil, queue: nil) { note in
                MainActor.assumeIsolated {
                    if note.object as? String == client.clientID { listingAnnouncements += 1 }
                }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            let intent = try await client.prepareGoogleNativeRelocation(item, to: "Renamed.docx", parentPath: nil,
                                                                        expectedParentID: nil)
            try check(observations == 1 && writes == 0, "Preparing a Google relocation sent a mutation")
            try check(listingAnnouncements == 0, "Read-only Google metadata verification invalidated peer listings")
            let saved = try JSONEncoder().encode(intent)
            let reopened = try JSONDecoder().decode(CloudFileClient.GoogleNativeRelocationIntent.self, from: saved)
            let wrongBinding = CloudFileClient.GoogleNativeRelocationIntent(endpoint: reopened.endpoint,
                account: "foreign-account", sourcePath: reopened.sourcePath, sourceReference: reopened.sourceReference,
                request: reopened.request)
            try await rejects({ _ = try await client.executeGoogleNativeRelocation(wrongBinding) },
                              "Saved relocation with a different account reached the mutation")
            try check(writes == 0, "Refusing a different saved account wrote to Google Drive")
            let undo = try await client.executeGoogleNativeRelocation(reopened)
            try check(undo.current.providerID == before.id && observations == 1 && writes == 1,
                      "Pinned Google revision changed the existing rename or Undo contract")
            try check(listingAnnouncements > 0, "A Google mutation did not invalidate peer listings")
            pass("read-only Google metadata verification keeps peer listings while mutations invalidate them")
            pass("native Google relocation submits the exact observed object revision under the same configuration")
        }
        for kind in ["drive", "dropbox", "onedrive", "iclouddrive"] {
            let profile = CloudConnection(name: "Synthetic cooldown", kind: kind, remote: "fixture", configPath: "/private/tmp/unused-peer.conf")
            let warmBackend = Backend(), coldBackend = Backend()
            let warm = warmBackend.client(profile), cold = coldBackend.client(profile)
            _ = try await warm.browserListing(of: nil)
            warmBackend.unavailable = true
            let initial = try await warm.browserListing(of: nil)
            coldBackend.unavailable = true
            try await rejects({ _ = try await cold.browserListing(of: nil) }, "cold cooldown returned fabricated rows")
            warmBackend.now.addTimeInterval(57)
            coldBackend.now.addTimeInterval(57)
            let cached = try await warm.browserListing(of: nil)
            try check(cached.retryAfter == 3 && cached.cachedAt == initial.cachedAt &&
                      cached.items.map(\.name) == ["Original.txt"],
                      "\(kind): warm refresh extended the retry deadline")
            do {
                _ = try await cold.browserListing(of: nil)
                throw Failure(message: "\(kind): cold cooldown returned fabricated rows")
            } catch let failure as NSError where failure.domain == "OpenCommander.Cloud" {
                try check(failure.localizedDescription == "cloud_rate_limited" &&
                          CloudProviderErrors.cooldown(failure, minimum: 0) == 3,
                          "\(kind): cold refresh extended the retry deadline")
            }
            try check(warmBackend.reads == 2 && coldBackend.reads == 1, "\(kind): cooldown triggered another provider read")
            warmBackend.now.addTimeInterval(3)
            coldBackend.now.addTimeInterval(3)
            warmBackend.unavailable = false
            coldBackend.unavailable = false
            warmBackend.names = ["Fresh.txt"]
            let refreshedWarm = try await warm.browserListing(of: nil)
            let refreshedCold = try await cold.browserListing(of: nil)
            try check(refreshedWarm.cachedAt == nil && refreshedWarm.items.map(\.name) == ["Fresh.txt"] &&
                      refreshedCold.cachedAt == nil && warmBackend.reads == 3 && coldBackend.reads == 2,
                      "\(kind): fresh read did not resume at the original deadline")
            pass("\(kind) warm and cold manual refresh preserve the same absolute cooldown")
        }
        do {
            let profile = CloudConnection(name: "Synthetic adjusted clock", kind: "dropbox", remote: "fixture", configPath: "/private/tmp/unused-peer.conf")
            let backend = Backend()
            var adjustment: TimeInterval = 0
            let client = backend.client(profile, clock: { backend.now.addingTimeInterval(adjustment) })
            _ = try await client.browserListing(of: nil)
            backend.unavailable = true
            let initial = try await client.browserListing(of: nil)
            backend.unavailable = false
            backend.names = ["AfterCooldown.txt"]
            backend.now.addTimeInterval(12)
            adjustment = 3600
            let forward = try await client.browserListing(of: nil)
            try check(forward.retryAfter == 48 && forward.cachedAt == initial.cachedAt && backend.reads == 2,
                      "moving the wall clock forward bypassed the cooldown or expired the cached listing")
            adjustment = -3600
            let backward = try await client.browserListing(of: nil)
            try check(backward.retryAfter == 48 && backward.cachedAt == initial.cachedAt && backend.reads == 2,
                      "moving the wall clock backward extended the cooldown")
            backend.now.addTimeInterval(48)
            let fresh = try await client.browserListing(of: nil)
            try check(fresh.items.map(\.name) == ["AfterCooldown.txt"] && fresh.cachedAt == nil && backend.reads == 3,
                      "adjusting the wall clock prevented recovery at the monotonic deadline")
            pass("wall clock corrections cannot bypass or extend a cloud listing cooldown; the visible cache timestamp survives")
        }
        do {
            let profile = CloudConnection(name: "Dropbox short cooldown", kind: "dropbox", remote: "fixture", configPath: "/private/tmp/unused-peer.conf")
            let backend = Backend()
            let client = backend.client(profile)
            backend.cooldown = 7
            backend.unavailable = true
            try await rejects({ _ = try await client.browserListing(of: nil) }, "Cold failure returned fabricated rows")
            backend.now.addTimeInterval(9)
            backend.unavailable = false
            try await rejects({ _ = try await client.browserListing(of: nil) }, "Refresh bypassed the cooldown floor")
            try check(backend.reads == 1, "A short provider cooldown triggered an early request")
            backend.now.addTimeInterval(1)
            _ = try await client.browserListing(of: nil)
            try check(backend.reads == 2, "Listing did not recover after the cooldown")
            pass("Dropbox cold listing respects a short explicit provider cooldown before any second request")
        }
        do {
            let profile = CloudConnection(name: "Dropbox long cooldown", kind: "dropbox", remote: "fixture", configPath: "/private/tmp/unused-peer.conf")
            let backend = Backend()
            let client = backend.client(profile)
            _ = try await client.browserListing(of: nil)
            backend.cooldown = 600
            backend.unavailable = true
            let cached = try await client.browserListing(of: nil)
            try check(cached.cachedAt != nil && cached.retryAfter == 600, "Provider delay was shortened in the listing")
            backend.now.addTimeInterval(301)
            backend.unavailable = false
            do {
                _ = try await client.browserListing(of: nil)
                throw Failure(message: "Expired cache bypassed the provider delay")
            } catch let failure as NSError where failure.domain == "OpenCommander.Cloud" {
                try check(CloudProviderErrors.cooldown(failure, minimum: 0) == 299 && backend.reads == 2,
                          "Cache expiry changed the provider deadline or caused a new request")
            }
            backend.now.addTimeInterval(299)
            let refreshed = try await client.browserListing(of: nil)
            try check(refreshed.cachedAt == nil && backend.reads == 3, "Listing did not retry at the provider deadline")
            pass("Dropbox 600-second cooldown outlives the five-minute listing cache and prevents early requests")
        }
        do {
            let profile = CloudConnection(name: "Synthetic expired listing", kind: "drive", remote: "fixture",
                                          configPath: "/private/tmp/unused-peer.conf")
            var elapsed: TimeInterval = 0
            var requests = 0
            var delays: [TimeInterval] = []
            let original = Data(#"[{"Name":"Old.txt","Path":"Old.txt","Size":1,"IsDir":false,"ID":"old"}]"#.utf8)
            let current = Data(#"[{"Name":"New.txt","Path":"New.txt","Size":2,"IsDir":false,"ID":"new"}]"#.utf8)
            let client = CloudFileClient(profile, transport: { _, _, operation, _, _, _, reply in
                precondition(operation == "list")
                requests += 1
                switch requests {
                case 1: reply(original, nil)
                case 2...4: reply(nil, CloudProviderErrors.temporary("cloud_temporarily_unavailable"))
                default: reply(current, nil)
                }
            }, monotonicNow: { elapsed }, wait: { delays.append($0) })
            _ = try await client.browserListing(of: nil)
            elapsed = 299
            let stale = try await client.browserListing(of: nil)
            try check(stale.items.map(\.name) == ["Old.txt"] && stale.cachedAt != nil &&
                      stale.retryAfter == 10 && requests == 2 && delays.isEmpty,
                      "a still-valid cached list should bridge a transient failure without retries")
            elapsed = 309
            let fresh: OnlineBrowserListing
            do { fresh = try await client.browserListing(of: nil) }
            catch { throw Failure(message: "an expired cache suppressed the bounded retries after a transient failure") }
            try check(fresh.items.map(\.name) == ["New.txt"] && fresh.cachedAt == nil &&
                      requests == 5 && delays == [2, 4],
                      "expired cached rows or an unexpected retry policy after a transient failure")
            pass("usable cached listing bridges transient failure; expired cache permits bounded retries and returns only fresh rows")
        }
        do {
            let backend = Backend(), profile = CloudConnection(name: "Synthetic peer", kind: "drive", remote: "fixture", configPath: "/private/tmp/unused-peer.conf")
            let browser = CloudFileClient.browserClient(profile, make: { backend.client(profile) })
            let a = browser.independentTransferClient(), b = browser.independentTransferClient()
            try check(a !== b && a !== browser && b !== browser, "a transfer reused browser or peer state")
            var browserProgress = 0, aProgress = 0, bProgress = 0
            browser.transferProgress = { _, _, _ in browserProgress += 1 }
            a.transferProgress = { _, _, _ in aProgress += 1 }
            b.transferProgress = { _, _, _ in bProgress += 1 }
            a.transferProgress?("upload", 1, 2)
            b.transferProgress?("download", 1, 2)
            try check(browserProgress == 0 && aProgress == 1 && bProgress == 1, "progress callback leaked between independent jobs")
            let initial = try await browser.browserListing(of: nil)
            try check(initial.items.map(\.name) == ["Original.txt"], "initial listing wrong")
            backend.unavailable = true
            let cached = try await browser.browserListing(of: nil)
            try check(cached.cachedAt != nil, "fixture did not establish cached rate-limit fallback")
            backend.unavailable = false
            try await a.createFolder("NewFolder", parent: nil)
            backend.unavailable = true
            try await rejects({ _ = try await browser.browserListing(of: nil) }, "peer mutation returned pre-write cached listing")
            backend.unavailable = false; backend.now.addTimeInterval(61)
            let refreshed = try await browser.browserListing(of: nil)
            try check(Set(refreshed.items.map(\.name)) == ["Original.txt", "NewFolder"] && refreshed.cachedAt == nil, "browser did not show peer mutation")
            pass("independent client objects/progress callbacks; actual peer mkdir invalidates browser's cached rate-limit fallback and reloads new entry")
        }
        do {
            let backend = Backend(), profile = CloudConnection(name: "Synthetic cancellation", kind: "dropbox", remote: "fixture", configPath: "/private/tmp/unused-peer.conf")
            let browser = CloudFileClient.browserClient(profile, make: { backend.client(profile) })
            let a = browser.independentTransferClient(), b = browser.independentTransferClient()
            let item = try await browser.children(of: nil)[0]
            var browserProgress = 0, aProgress = 0, bProgress = 0
            browser.transferProgress = { _, _, _ in browserProgress += 1 }
            a.transferProgress = { _, _, _ in aProgress += 1 }
            b.transferProgress = { _, _, _ in bProgress += 1 }
            let taskA = Task { try await a.download(item) }
            let taskB = Task { try await b.download(item) }
            for _ in 0..<200 {
                if backend.downloads.count == 2 { break }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            try check(backend.downloads.count == 2, "two real client downloads did not reach transport independently")
            taskA.cancel()
            try await rejects({ _ = try await taskA.value }, "cancelled peer download succeeded")
            try check(backend.cancelled.count == 1 && backend.downloads.count == 1 && !taskB.isCancelled, "one job cancelled the other transport")
            let pending = backend.downloads.removeValue(forKey: backend.downloads.keys.first!)!
            try check(pending.0.deletingLastPathComponent().lastPathComponent.hasPrefix("OpenCommander-Remote-"), "download target is not own synthetic staging")
            try Data([66]).write(to: pending.0)
            pending.1(Data(), nil)
            let result = try await taskB.value
            try check(try Data(contentsOf: result) == Data([66]), "surviving peer download bytes wrong")
            try check(browserProgress == 0 && aProgress > 0 && bProgress > 0, "real downloads mixed browser/job progress callbacks")
            try FileManager.default.removeItem(at: result.deletingLastPathComponent())
            pass("two actual client downloads: cancel one request only, other completes verified bytes, progress remains job-local; only own staging removed")
        }
        do {
            let backend = Backend(), profile = CloudConnection(name: "Synthetic in-flight", kind: "dropbox", remote: "fixture", configPath: "/private/tmp/unused-peer.conf")
            let browser = CloudFileClient.browserClient(profile, make: { backend.client(profile) }), peer = browser.independentTransferClient()
            backend.delayed = true
            let task = Task { try await browser.browserListing(of: nil) }
            for _ in 0..<200 {
                if backend.pending.count == 1 { break }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            try check(backend.pending.count == 1, "read did not actually reach transport")
            let old = try backend.listing()
            backend.delayed = false
            try await peer.createFolder("ChangedDuringRead", parent: nil)
            backend.delayed = false
            backend.pending.removeFirst()(old, nil)
            try await rejects({ _ = try await task.value }, "in-flight old response survived a peer mutation")
            let fresh = try await browser.browserListing(of: nil)
            try check(fresh.items.contains { $0.name == "ChangedDuringRead" }, "fresh listing after invalidated read failed")
            pass("in-flight pre-mutation response is refused after another transfer mutates the same endpoint")
        }
        do {
            let backend = Backend()
            let profile = CloudConnection(name: "Synthetic shared identity", kind: "dropbox", remote: "fixture", configPath: "/private/tmp/unused-peer.conf")
            var identityReads = 0
            let browser = backend.client(profile, identity: {
                identityReads += 1
                return "same account"
            })
            backend.delayed = true
            let first = Task { try await browser.browserListing(of: nil) }
            for _ in 0..<200 {
                if !backend.pending.isEmpty { break }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            try check(backend.pending.count == 1 && identityReads == 1, "first pane did not reach the provider")
            var secondStarted = false
            let second = Task {
                secondStarted = true
                return try await browser.browserListing(of: nil)
            }
            for _ in 0..<200 {
                if secondStarted { break }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            try check(secondStarted && identityReads == 1 && backend.pending.count == 1,
                "second pane performed a separate preflight while the provider held the configuration lease")
            backend.pending.removeFirst()(try backend.listing(), nil)
            let a = try await first.value, b = try await second.value
            try check(a.items.map(\.name) == ["Original.txt"] && b.items.map(\.name) == ["Original.txt"] &&
                backend.reads == 1 && identityReads == 2, "concurrent readers did not share both proofs and the provider request")
            pass("a second pane joins before configuration preflight; exactly two identity proofs and one provider list")
        }
        do {
            let backend = Backend()
            let profile = CloudConnection(name: "Synthetic list delivery", kind: "dropbox", remote: "fixture", configPath: "/private/tmp/unused-peer.conf")
            var invalidateAtDelivery: (() -> Void)?
            let browser = backend.client(profile, clock: {
                // Invalidate when the returned provider list is timestamped.
                // The number of clock reads before dispatch is an implementation detail.
                if backend.reads == 1, let invalidate = invalidateAtDelivery {
                    invalidateAtDelivery = nil
                    invalidate()
                }
                return backend.now
            })
            let peer = browser.independentTransferClient()
            var invalidated = false
            invalidateAtDelivery = {
                backend.names = ["AfterChange.txt"]
                invalidated = (try? peer.disconnect()) != nil
            }
            do {
                _ = try await browser.browserListing(of: nil)
                throw Failure(message: "completed old response reached the pane after a peer invalidated it")
            } catch is CancellationError {}
            try check(invalidated && backend.reads == 1, "list did not reach the delivery boundary")
            backend.unavailable = true
            do {
                _ = try await browser.browserListing(of: nil)
                throw Failure(message: "invalidated list returned as a cached fallback")
            } catch let failure as NSError where failure.domain == "OpenCommander.Cloud" {
                try check(failure.localizedDescription == "cloud_rate_limited",
                    "the next request did not report its provider rate limit")
            }
            backend.unavailable = false
            backend.now.addTimeInterval(backend.cooldown)
            let fresh = try await browser.browserListing(of: nil)
            try check(fresh.items.map(\.name) == ["AfterChange.txt"] && backend.reads == 3,
                "a fresh read did not replace the invalidated listing")
            pass("peer invalidation at list delivery rejects the stale result and prevents a stale fallback before fresh read recovery")
        }
        do {
            let backend = Backend()
            var profile = CloudConnection(name: "Synthetic reopened", kind: "drive", remote: "fixture", configPath: "/private/tmp/unused-peer.conf")
            var browser: CloudFileClient? = CloudFileClient.browserClient(profile, make: { backend.client(profile) })
            weak let old = browser
            let peer = browser!.independentTransferClient()
            browser = nil
            try check(old == nil, "weak family registry retained closed browser")
            profile.name = "Renamed synthetic location"
            let reopened = CloudFileClient.browserClient(profile, make: { backend.client(profile) })
            _ = try await reopened.browserListing(of: nil)
            backend.unavailable = true
            _ = try await reopened.browserListing(of: nil)
            backend.unavailable = false
            try await peer.createFolder("FromSurvivingJob", parent: nil)
            backend.unavailable = true
            try await rejects({ _ = try await reopened.browserListing(of: nil) }, "reopened browser lost the surviving job's read epoch")
            backend.unavailable = false; backend.now.addTimeInterval(61)
            let refreshed = try await reopened.browserListing(of: nil)
            try check(refreshed.items.contains { $0.name == "FromSurvivingJob" }, "reopened browser did not refresh")
            pass("closing browser releases it; reopening after a location rename still shares the surviving transfer's weak invalidation epoch")
        }
        do {
            let backend = Backend(), profile = CloudConnection(name: "Synthetic isolated", kind: "drive", remote: "fixture", configPath: "/private/tmp/unused-peer.conf")
            let independent = backend.client(profile)
            _ = try await independent.browserListing(of: nil)
            backend.unavailable = true
            _ = try await independent.browserListing(of: nil)
            let browser = CloudFileClient.browserClient(profile, make: { backend.client(profile) })
            backend.unavailable = false
            try await browser.independentTransferClient().createFolder("OtherFamily", parent: nil)
            backend.unavailable = true
            let ownCache = try await independent.browserListing(of: nil)
            try check(ownCache.cachedAt != nil && ownCache.items.map(\.name) == ["Original.txt"], "injected direct client unexpectedly joined global family")
            pass("direct dependency-injected clients remain isolated from browser-family global state")
        }
        do {
            let backend = Backend()
            var profile = CloudConnection(name: "Synthetic factory", kind: "drive", remote: "fixture", configPath: "/private/tmp/unused-peer.conf")
            var clouds = [profile], remotes = [RemoteConnection(name: "Synthetic SSH", scheme: "sftp", host: "127.0.0.1", port: 22, user: "fixture", root: "/fixture", keyPath: "/private/tmp/unused-key")]
            var nativeID = "215df982-ff55-4272-9125-beacc651b2c3"
            let tokens = MemoryTokens()
            let factory = CommanderTransferClientFactory(clouds: { clouds }, remotes: { remotes }, nativeID: { nativeID },
                cloudBrowser: { p in CloudFileClient.browserClient(p, make: { backend.client(p) }) },
                nativeBrowser: { id in OneDriveClient.browserClient(clientID: id, make: { OneDriveClient(clientID: id, store: tokens) }) })
            let endpoint = "cloud:" + profile.id
            let first = try factory.client(endpoint), second = try factory.client(endpoint)
            try check(first !== second && first.clientID == endpoint, "factory reused transfer client")
            profile.root = "DifferentRoot"; clouds = [profile]
            let updated = try factory.client(endpoint) as! CloudFileClient
            try check(updated.profile.root == "DifferentRoot" && (first as! CloudFileClient).profile.root.isEmpty, "factory reused stale changed settings")
            clouds = [profile, profile]
            try await rejects({ _ = try factory.client(endpoint) }, "duplicate endpoint settings accepted")
            clouds = []
            try await rejects({ _ = try factory.client(endpoint) }, "removed cloud endpoint still resolved")
            let remoteEndpoint = "remote:" + remotes[0].id
            let remoteA = try factory.client(remoteEndpoint), remoteB = try factory.client(remoteEndpoint)
            try check(remoteA !== remoteB && remoteA.clientID == remoteEndpoint, "remote transfer instances not independent")
            remotes = []
            try await rejects({ _ = try factory.client(remoteEndpoint) }, "removed remote endpoint still resolved")
            let nativeA = try factory.client(nativeID), nativeB = try factory.client(nativeID)
            try check(nativeA !== nativeB && (try nativeA.hasSavedLogin()) == false, "native clients not independent or touched real credentials")
            let oldID = nativeID; nativeID = UUID().uuidString
            try await rejects({ _ = try factory.client(oldID) }, "old native endpoint bypassed changed settings")
            try await rejects({ _ = try factory.client("cloud:" + UUID().uuidString) }, "unknown endpoint accepted")
            pass("fresh factory settings on every resolution; independent cloud/remote/native clients; duplicate/removed/unknown/changed native endpoints refused; no real token store")
        }
        print("PASS CLOUD_PEER_TOTAL \(passed); synthetic transport and MemoryTokens only; no network/config/Keychain/personal files")
    }
}
