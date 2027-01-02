import Foundation

@MainActor enum CloudFileProofQA {
    static func run() async throws {
        try await verifyNativeFolderCreation()
        let name = "Owned proof.txt"
        let bytes = Data("owned file proof".utf8)
        let profile = CloudConnection(name: "File proof", kind: "drive", remote: "synthetic",
                                      configPath: "/private/tmp/test.conf")
        var staging: URL?
        var requests: [String] = []
        var size = bytes.count
        var providerID = "owned-file"
        var changeAfterDownload = false
        let client = CloudFileClient(profile, transport: { _, _, operation, _, _, output, reply in
            requests.append(operation)
            do {
                switch operation {
                case "list":
                    reply(try JSONSerialization.data(withJSONObject: [
                        ["Name": name, "Path": name, "Size": size, "IsDir": false, "ID": providerID]
                    ]), nil)
                case "download":
                    guard let output else { fatalError("missing test download destination") }
                    staging = output
                    try bytes.write(to: output, options: .withoutOverwriting)
                    if changeAfterDownload { providerID = "substituted-file" }
                    reply(Data(), nil)
                default:
                    fatalError("unexpected provider operation: \(operation)")
                }
            } catch { reply(nil, error as NSError) }
        })
        let item = try await client.children(of: nil)[0]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-FileProof-" + UUID().uuidString)
        try bytes.write(to: file, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: file) }
        let expected = try await RemoteContent.snapshotAsync(file)

        let scanned = try await CommanderOnlineTools.scan(client, ancestors: [], hidden: false, skipLinks: true)
        precondition(scanned.count == 1)
        let candidate = DuplicateSearch.online(scanned[0].item, client: client, location: profile.locationPath,
                                               path: scanned[0].path, reveal: {})
        let reference = try DuplicateSearch.local(file, reveal: {})!
        requests.removeAll()
        let matches = try await DuplicateSearch.find(.init(files: [candidate]), reference: reference) { _,_ in }
        precondition(matches.groups.first?.count == 2 && matches.warnings.isEmpty)
        precondition(requests.filter { $0 == "download" }.count == 1)
        precondition(staging != nil && !FileManager.default.fileExists(atPath: staging!.deletingLastPathComponent().path))
        print("PASS local reference matched cloud file, single version-checked download and cleanup")

        requests.removeAll()
        let proof = try await client.remoteSnapshot(item)
        precondition(proof == expected)
        precondition(requests == ["list", "download", "list"], "expected a single bracketed download")

        size = -1
        requests.removeAll()
        do {
            _ = try await client.remoteSnapshot(item)
            fatalError("a file that changed into a native export was accepted")
        } catch {}
        precondition(requests == ["list"], "changed file was downloaded or exported")

        size = bytes.count
        changeAfterDownload = true
        requests.removeAll()
        do {
            _ = try await client.remoteSnapshot(item)
            fatalError("same-byte provider substitution during the download was accepted")
        } catch {}
        precondition(requests == ["list", "download", "list"], "post-download identity was not verified")
        print("PASS one bracketed download; changed export and same-byte provider substitution refused")

        changeAfterDownload = false
        providerID = "owned-file"
        let listed = try await client.children(of: nil)[0]
        requests.removeAll()
        let (verified, listedProof) = try await client.verifiedListedFileSnapshot(listed)
        precondition(verified.providerID == listed.providerID && listedProof == expected)
        precondition(requests == ["download", "list"], "fresh listing was repeated before the download")

        changeAfterDownload = true
        requests.removeAll()
        do {
            _ = try await client.verifiedListedFileSnapshot(listed)
            fatalError("same-byte substitution after a fresh listing was accepted")
        } catch {}
        precondition(requests == ["download", "list"], "fresh listing did not retain the post-download identity check")
        print("PASS fresh provider entry avoids duplicate listing and still refuses same-byte substitution")

        let documentName = "Native.docx"
        let download = try RcloneCommandPlan.arguments(profile: profile, operation: "download", path: documentName, local: file)
        let export = try RcloneCommandPlan.arguments(profile: profile, operation: "export", path: documentName, local: file)
        var other = profile
        other.kind = "dropbox"
        let otherDownload = try RcloneCommandPlan.arguments(profile: other, operation: "download", path: documentName, local: file)
        precondition(download.contains("--drive-skip-gdocs"), "ordinary Google Drive downloads permit native export")
        precondition(!export.contains("--drive-skip-gdocs") && export.contains("--max-transfer"),
                     "explicit Google Drive export must remain available and bounded")
        precondition(!otherDownload.contains("--drive-skip-gdocs"), "Drive-only flag leaked to another provider")
        print("PASS ordinary Drive downloads disable implicit Google document export")

        try await directoryProof()
        try await renameProof()
        try await shareReceipt(kind: "drive", namespace: "gdrive", host: "drive.google.com", idPrefix: "")
        try await shareReceipt(kind: "dropbox", namespace: "dropbox", host: "www.dropbox.com", idPrefix: "id:")
        let graphNamespace = try OneDriveStorageResolver.makeRoot(configurationIdentity: "owned-graph",
            driveID: "b!OwnedDrive", components: []).namespace
        try await shareReceipt(kind: "onedrive", namespace: graphNamespace, host: "1drv.ms", idPrefix: "")
        try await configurationCallbackDeadline()
        try await configurationGenerationRollover()
    }

    private static func configurationGenerationRollover() async throws {
        for discovery in ["preflight", "postflight"] {
            let profile = CloudConnection(name: "Configuration rollover", kind: "drive", remote: "owned",
                                          configPath: "/private/tmp/synthetic.conf")
            var identity = "original"
            var cancelled = Set<String>()
            var counts: [String: Int] = [:]
            typealias Reply = (Data?, NSError?) -> Void
            var held: [String: (request: String, reply: Reply)] = [:]
            func response(_ name: String) -> Data {
                Data(#"[{"Name":"\#(name)","Path":"\#(name)","Size":3,"IsDir":false,"ID":"owned"}]"#.utf8)
            }
            let client = CloudFileClient(profile, transport: { id, _, operation, path, _, _, reply in
                precondition(operation == "list")
                counts[path, default: 0] += 1
                switch path {
                case "":
                    reply(Data(#"[{"Name":"Left","Path":"Left","Size":-1,"IsDir":true,"ID":"leaf-l"},{"Name":"Right","Path":"Right","Size":-1,"IsDir":true,"ID":"leaf-r"}]"#.utf8), nil)
                case _ where counts[path] == 1:
                    held[path] = (id, reply)
                default:
                    reply(response("New.txt"), nil)
                }
            }, cancel: { _ = cancelled.insert($0) }, configurationIdentity: { identity })
            let folders = try await client.browserListing(of: nil)
            let leftID = folders.items.first { $0.name == "Left" }!.id
            let rightID = folders.items.first { $0.name == "Right" }!.id
            func waitUntil(_ condition: () -> Bool) async throws {
                let deadline = ContinuousClock.now.advanced(by: .seconds(3))
                while !condition(), ContinuousClock.now < deadline {
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
            }
            var oldWasCancelled = false
            let old = Task {
                do {
                    _ = try await client.browserListing(of: leftID)
                    fatalError("Obsolete listing returned data")
                } catch is CancellationError {
                    oldWasCancelled = true
                }
            }
            try await waitUntil { held["Left"] != nil }
            guard let stale = held["Left"] else { fatalError("Old left request did not start") }
            if discovery == "preflight" { identity = "updated" }
            let discovering = Task { try await client.browserListing(of: rightID) }
            try await waitUntil { held["Right"] != nil }
            guard let right = held["Right"] else { fatalError("Right request did not start") }
            if discovery == "postflight" {
                identity = "updated"
                right.reply(response("StaleRight.txt"), nil)
                do {
                    _ = try await discovering.value
                    fatalError("Unverified right listing returned data")
                } catch {
                    precondition(error.localizedDescription == "cloud_config_changed")
                }
            }
            let current = Task { try await client.browserListing(of: leftID) }
            try await waitUntil { counts["Left"] == 2 && oldWasCancelled && cancelled.contains(stale.request) }
            guard counts["Left"] == 2, oldWasCancelled, cancelled.contains(stale.request) else {
                stale.reply(response("Late.txt"), nil)
                if discovery == "preflight" { right.reply(response("NewRight.txt"), nil) }
                fatalError("Fresh left request joined an obsolete generation during \(discovery)")
            }
            let confirmed = try await current.value
            precondition(confirmed.items.map(\.name) == ["New.txt"] && confirmed.cachedAt == nil)
            if discovery == "preflight" {
                var peerStarted = false
                let peer = Task {
                    peerStarted = true
                    return try await client.browserListing(of: rightID)
                }
                try await waitUntil { peerStarted }
                right.reply(response("NewRight.txt"), nil)
                let established = try await discovering.value
                let joined = try await peer.value
                precondition(established.items.map(\.name) == ["NewRight.txt"] &&
                             joined.items.map(\.name) == ["NewRight.txt"] && counts["Right"] == 1,
                             "The listing that established the current configuration lost its waiters")
            }
            stale.reply(response("Late.txt"), nil)
            try await old.value
            let afterLate = try await client.browserListing(of: leftID)
            precondition(afterLate.items.map(\.name) == ["New.txt"] && counts["Left"] == 3)
            print("PASS cloud account rollover during \(discovery) retires other folder reads without delaying the new generation")
        }
    }

    private static func configurationCallbackDeadline() async throws {
        for (suspendedCheck, phase) in [(3, "preflight"), (4, "postflight")] {
            let profile = CloudConnection(name: "Delayed configuration", kind: "drive", remote: "owned",
                                          configPath: "/private/tmp/synthetic.conf")
            var checks = 0
            var requests = 0
            var name = "Cached.txt"
            var pending: CheckedContinuation<String, Never>?
            let client = CloudFileClient(profile, transport: { _, _, operation, _, _, _, reply in
                precondition(operation == "list")
                requests += 1
                let items: [[String: Any]] = [["Name": name, "Path": name, "Size": 3, "IsDir": false, "ID": "owned"]]
                reply(try! JSONSerialization.data(withJSONObject: items), nil)
            }, listingTimeout: 2, configurationIdentity: {
                checks += 1
                if checks == suspendedCheck {
                    return await withCheckedContinuation { pending = $0 }
                }
                return "owned-configuration"
            })
            let cached = try await client.browserListing(of: nil)
            precondition(cached.items.map(\.name) == ["Cached.txt"])
            name = "Unverified.txt"
            var deliveries: [String] = []
            func read() async {
                do {
                    _ = try await client.browserListing(of: nil)
                    deliveries.append("unexpected listing")
                } catch {
                    deliveries.append(error.localizedDescription)
                }
            }
            let first = Task { await read() }
            let deadline = ContinuousClock.now.advanced(by: .seconds(6))
            while pending == nil, ContinuousClock.now < deadline { await Task.yield() }
            guard let pending else { fatalError("Delayed \(phase) identity was never requested") }
            let second = Task { await read() }
            while deliveries.count < 2, ContinuousClock.now < deadline {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            guard deliveries == ["cloud_timeout", "cloud_timeout"] else {
                pending.resume(returning: "obsolete-configuration")
                fatalError("Both panes must return a timeout before the stalled \(phase) replies")
            }
            await first.value
            await second.value
            let suspendedRequests = phase == "preflight" ? 1 : 2
            precondition(checks == suspendedCheck && requests == suspendedRequests,
                         "Both panes must share one timed configuration check")
            name = "Fresh.txt"
            let recovered = try await client.browserListing(of: nil)
            precondition(recovered.items.map(\.name) == ["Fresh.txt"] && recovered.cachedAt == nil &&
                         requests == suspendedRequests + 1, "Retry did not deliver a newly verified listing")
            pending.resume(returning: "obsolete-configuration")
            let afterLateReply = try await client.browserListing(of: nil)
            precondition(afterLateReply.items.map(\.name) == ["Fresh.txt"] && afterLateReply.cachedAt == nil,
                         "Late configuration reply replaced newly verified data")
            print("PASS two panes time out a stalled cloud configuration \(phase) and recover before the stale reply")
        }
    }

    private static func directoryProof() async throws {
        let profile = CloudConnection(name: "Directory proof", kind: "drive", remote: "synthetic",
                                      configPath: "/private/tmp/test.conf")
        let bytes = Data("owned directory leaf".utf8)
        var requests: [String] = []
        var directoryLists = 0
        var substituteFromList: Int?

        func row(_ name: String, folder: Bool = false, size: Int? = nil, id: String) -> [String: Any] {
            ["Name": name, "Path": name, "Size": size ?? (folder ? -1 : bytes.count), "IsDir": folder, "ID": id]
        }
        let client = CloudFileClient(profile, transport: { _, _, operation, path, _, output, reply in
            requests.append(operation + ":" + path)
            do {
                switch (operation, path) {
                case ("list", ""):
                    reply(try JSONSerialization.data(withJSONObject: [row("Bundle", folder: true, id: "root")]), nil)
                case ("list", "Bundle"):
                    directoryLists += 1
                    let substituted = substituteFromList.map { directoryLists >= $0 } ?? false
                    reply(try JSONSerialization.data(withJSONObject: [
                        row("First.txt", size: substituted ? -1 : bytes.count, id: "first"),
                        row("Second.txt", id: "second"), row("Empty", folder: true, id: "empty")
                    ]), nil)
                case ("list", "Bundle/Empty"):
                    reply(Data("[]".utf8), nil)
                case ("download", "Bundle/First.txt"), ("download", "Bundle/Second.txt"), ("export", "Bundle/First.txt"):
                    guard let output else { fatalError("missing directory fixture download destination") }
                    try bytes.write(to: output, options: .withoutOverwriting)
                    reply(Data(), nil)
                default:
                    fatalError("unexpected directory proof request")
                }
            } catch { reply(nil, error as NSError) }
        })
        let bundle = try await client.children(of: nil)[0]
        for listing in [2, 3] {
            substituteFromList = listing
            directoryLists = 0
            requests.removeAll()
            do {
                _ = try await client.remoteSnapshot(bundle)
                fatalError("a substituted native child was accepted in the directory content proof")
            } catch {}
            precondition(!requests.contains("export:Bundle/First.txt"), "mutation proof downloaded a native export")
        }

        substituteFromList = nil
        directoryLists = 0
        requests.removeAll()
        let proof = try await client.remoteSnapshot(bundle)
        precondition(proof[""] == "directory" && proof["Empty"] == "directory" &&
                     proof["First.txt"]?.hasPrefix("sha256:") == true && proof["Second.txt"] == proof["First.txt"])
        precondition(directoryLists == 4 && requests.filter { $0 == "list:Bundle/Empty" }.count == 2,
                     "directory proof did not use its fresh per-directory preflight and per-file post-read checks")
        print("PASS directory mutation proof refuses native substitution and avoids repeated preflight listings")
    }

    private static func renameProof() async throws {
        let original = "Original.txt", renamed = "Restored.txt"
        let profile = CloudConnection(name: "Rename proof", kind: "drive", remote: "synthetic",
                                      configPath: "/private/tmp/test.conf")
        var name = original, providerID = "original-file"
        var collision = false
        var requests: [String] = []
        let client = CloudFileClient(profile, transport: { _, _, operation, path, target, _, reply in
            requests.append(operation)
            do {
                switch operation {
                case "list":
                    var rows: [[String: Any]] = [["Name": name, "Path": name, "Size": 8, "IsDir": false, "ID": providerID]]
                    if collision {
                        rows.append(["Name": renamed.uppercased(), "Path": renamed.uppercased(), "Size": 8, "IsDir": false, "ID": "other-file"])
                    }
                    reply(try JSONSerialization.data(withJSONObject: rows), nil)
                case "rename":
                    precondition(path == original && target == renamed)
                    name = renamed
                    reply(Data(), nil)
                default:
                    fatalError("unexpected rename proof operation: \(operation)")
                }
            } catch { reply(nil, error as NSError) }
        })
        let item = try await client.children(of: nil)[0]
        for occupied in [true, false] {
            requests.removeAll()
            collision = occupied
            providerID = occupied ? "original-file" : "substituted-file"
            do {
                try await client.publishOwnedUpload(item, parent: nil, name: renamed)
                fatalError("rename accepted a collision or a substituted source")
            } catch {}
            precondition(requests == ["list"], "failed preflight mutated the provider")
        }
        providerID = "original-file"
        requests.removeAll()
        try await client.publishOwnedUpload(item, parent: nil, name: renamed)
        precondition(requests == ["list", "rename"] && name == renamed,
                     "same-folder rename needs one fresh list and one mutation")
        print("PASS same-folder rename uses one listing and refuses folded-name collisions and provider substitutions")
    }

    private static func shareReceipt(kind: String, namespace: String, host: String, idPrefix: String) async throws {
        let name = "Owned sharing fixture.txt"
        let profile = CloudConnection(name: "Share receipt", kind: kind, remote: "synthetic",
                                      configPath: "/private/tmp/test.conf")
        let objectID = idPrefix + "owned-share-id"
        let backendID = kind == "onedrive" ? "b!OwnedDrive#" + objectID : objectID
        let storageNamespace = kind == "onedrive" ? namespace : namespace + ":" + String(repeating: "0", count: 64)
        var requests = 0
        var links = 0
        var response = Data("https://\(host).evil.invalid/fixture\n".utf8)
        var deferReply = false
        var pending: ((Data?, NSError?) -> Void)?
        let client = CloudFileClient(profile, transport: { _, _, operation, path, identity, _, reply in
            requests += 1
            do {
                switch operation {
                case "list":
                    reply(try JSONSerialization.data(withJSONObject: [
                        ["Name": name, "Path": name, "Size": 8, "IsDir": false, "ID": backendID]
                    ]), nil)
                case "storage-entry":
                    precondition(path == name)
                    let proof = CloudStorageRoot(configurationIdentity: "injected:" + profile.id,
                        namespace: storageNamespace, components: [name],
                        entryExists: true, entryProviderID: objectID, entryParentProviderID: idPrefix + "owned-root",
                        entryIsDirectory: false)
                    reply(try JSONEncoder().encode(proof), nil)
                case "link":
                    precondition(path == name)
                    let selection = try JSONDecoder().decode(CloudShareTarget.self, from: Data((identity ?? "").utf8))
                    precondition(selection.configurationIdentity == "injected:" + profile.id &&
                                 selection.objectID == objectID && !selection.isDirectory)
                    links += 1
                    if deferReply { pending = reply }
                    else { reply(response, nil) }
                default: fatalError("unexpected sharing fixture operation: \(operation)")
                }
            } catch { reply(nil, error as NSError) }
        })
        let selected = try await client.children(of: nil)[0]
        let account = try await client.accountIdentity()
        precondition(links == 0)
        precondition(client.supportsSharingLink(for: selected))
        let beforeUnverifiedSelection = requests
        for providerID: String? in [nil, ""] {
            var unverified = selected
            unverified.providerID = providerID
            precondition(!client.supportsSharingLink(for: unverified))
            do {
                _ = try await client.createPublicShareLink(unverified, confirmedAccount: account)
                fatalError("An item without a provider ID was accepted for sharing")
            } catch {
                precondition(error.localizedDescription == "cloud_share_selection" && requests == beforeUnverifiedSelection)
            }
        }
        print("PASS \(kind) unverified items hide public sharing and send no provider request")
        do {
            _ = try await client.createPublicShareLink(selected, confirmedAccount: account)
            fatalError("untrusted provider receipt was returned")
        } catch {
            precondition(HistoryFailure.presentation(error).contains(L10n.get("cloud_share_cancel_warning")),
                         "an ambiguous mutation needs a sharing warning")
        }
        precondition(links == 1, "ambiguous receipt replayed the mutation")
        let validPath = kind == "drive" ? "/file/d/fixture/view" : "/scl/fi/synthetic/fixture"
        response = Data("informational output\nhttps://\(host)\(validPath)\n".utf8)
        let valid = try await client.createPublicShareLink(selected, confirmedAccount: account)
        precondition(valid.host == host && links == 2)
        print("PASS \(kind) invalid confirmed share receipt warns of a possibly active link without replay")
        let early = Task { try await client.createPublicShareLink(selected, confirmedAccount: account) }
        early.cancel()
        do {
            _ = try await early.value
            fatalError("cancelled preflight submitted a share")
        } catch is CancellationError {}
        precondition(links == 2)
        deferReply = true
        let late = Task { try await client.createPublicShareLink(selected, confirmedAccount: account) }
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while pending == nil, ProcessInfo.processInfo.systemUptime < deadline { await Task.yield() }
        guard let pending else { fatalError("confirmed sharing did not reach the fixture") }
        late.cancel()
        pending(response, nil)
        do {
            _ = try await late.value
            fatalError("late acknowledgement returned a link to the cancelled caller")
        } catch is CancellationError {}
        precondition(links == 3)
        print("PASS \(kind) preflight cancellation sends no link mutation and late cancellation discards the reply without replay")
    }
}

private final class FolderProofTokens: OneDriveTokenStore {
    private var token: String? = "test-refresh"

    func read(clientID: String) throws -> String? { token }
    func write(_ token: String?, clientID: String) throws { self.token = token }
}

private final class FolderProofGraph: URLProtocol {
    static var respond: ((URLRequest) throws -> (Int, [String: Any]))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let (status, json) = try Self.respond!(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            let data = try JSONSerialization.data(withJSONObject: json)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

extension CloudFileProofQA {
    private static func verifyNativeFolderCreation() async throws {
        for mode in ["stable", "changed-version", "nonempty", "foreign-parent", "missing-tag", "read-error",
                     "post-create-root-outage", "strict-root-outage", "cancelled-read-back", "wrong-account", "conflict"] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [FolderProofGraph.self]
            let session = URLSession(configuration: configuration)
            defer {
                session.invalidateAndCancel()
                FolderProofGraph.respond = nil
            }
            let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: FolderProofTokens())
            let lock = NSLock()
            var posts = 0, reads = 0
            let folderName = "Own test folder"
            FolderProofGraph.respond = { request in
                try lock.withLock {
                    guard let url = request.url else { fatalError("Missing request URL") }
                    if url.host == "login.microsoftonline.com" {
                        return (200, ["access_token": "test-access", "refresh_token": "test-refresh", "expires_in": 3600])
                    }
                    precondition(url.host == "graph.microsoft.com")
                    var folder: [String: Any] = ["id": "new-folder", "name": folderName, "folder": [:],
                                                 "parentReference": ["id": "test-root", "driveId": "test-drive"]]
                    switch (request.httpMethod, url.path) {
                    case ("POST", "/v1.0/me/drive/root/children"):
                        posts += 1
                        if mode == "conflict" { return (409, ["error": ["code": "nameAlreadyExists"]]) }
                        folder["eTag"] = "create-tag"
                        return (201, folder)
                    case ("GET", "/v1.0/me/drive/items/new-folder"):
                        reads += 1
                        if mode == "cancelled-read-back" { throw CancellationError() }
                        if mode == "read-error" { return (404, ["error": ["code": "itemNotFound"]]) }
                        if mode != "missing-tag" { folder["eTag"] = mode == "changed-version" && reads > 1 ? "later-tag" : "stable-tag" }
                        if mode == "foreign-parent" { folder["parentReference"] = ["id": "other-root", "driveId": "test-drive"] }
                        return (200, folder)
                    case ("GET", "/v1.0/me/drive/items/new-folder/children"):
                        let child: [String: Any] = ["id": "child", "name": "Own file.txt", "size": 1,
                                                    "parentReference": ["id": "new-folder", "driveId": "test-drive"]]
                        return (200, ["value": mode == "nonempty" ? [child] : []])
                    case ("GET", "/v1.0/me/drive/root"):
                        if (mode == "post-create-root-outage" || mode == "strict-root-outage"), posts > 0 {
                            return (403, ["error": ["code": "accessDenied"]])
                        }
                        return (200, ["id": "test-root", "name": "root", "folder": [:], "root": [:],
                                      "parentReference": ["driveId": "test-drive"]])
                    default:
                        fatalError("Unexpected Graph request: \(request.httpMethod ?? "") \(url.path)")
                    }
                }
            }
            let account = mode == "wrong-account" ? "wrong-account" : try await client.accountIdentity()
            let refuses = ["conflict", "wrong-account", "strict-root-outage"].contains(mode)
            do {
                let undo: CloudUndoPayload?
                if mode == "strict-root-outage" {
                    _ = try await client.createOwnedFolder(folderName, parent: nil)
                    undo = nil
                } else {
                    undo = try await PersistentOnlineUndo.createNativeFolder(folderName, parent: nil, client: client, account: account)
                }
                precondition(!refuses, "Refused creation was reported as successful")
                if mode == "stable" {
                    precondition(undo?.current.folderRetirement?.rootVersion == "stable-tag")
                    precondition(lock.withLock { reads } == 2)
                } else {
                    precondition(undo == nil, "Unsafe Undo proof for \(mode)")
                }
            } catch {
                guard refuses else { throw error }
                precondition(lock.withLock { reads } == 0, "Read-back started after a refused creation")
            }
            let expectedPosts = mode == "wrong-account" ? 0 : 1
            precondition(lock.withLock { posts } == expectedPosts, "Unexpected POST count for \(mode)")
            print("PASS native folder creation and Undo proof: \(mode)")
        }
    }
}
