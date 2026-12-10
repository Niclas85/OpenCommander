import Foundation

extension OneDriveTests {
    @MainActor static func listingAndMutationCases(_ api: OneDriveClient, store: MemoryTokens,
                                                   session: URLSession, requests: RequestLog) async throws -> OneDriveItem {
        MockMicrosoft.handler = { request in
            requests.entries.append(request)
            if request.url!.host == "login.microsoftonline.com" {
                check(request.value(forHTTPHeaderField: "Authorization") == nil, "Graph token must not reach OAuth endpoint")
                return (200, #"{"access_token":"fixture-access","refresh_token":"rotated-refresh","expires_in":3600}"#)
            }
            check(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-access", "Graph receives access token")
            if request.url!.query == "page=2" { return (200, #"{"value":[{"id":"2","name":"Alpha","folder":{"childCount":0}}]}"#) }
            return (200, #"{"value":[{"id":"1","name":"Grüsse.txt","size":42}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/me/drive/root/children?page=2"}"#)
        }
        let listing = try await api.children()
        check(listing.count == 2 && listing.first?.isFolder == true, "Pagination and folder-first sorting")
        check(listing.last?.name == "Grüsse.txt", "Unicode filenames")
        check(store.value == "rotated-refresh", "Refresh rotation is persisted")
        check(requests.entries.count == 3, "Exactly one refresh and two listing pages")
        _ = try await api.children()
        check(requests.entries.count == 5, "Unexpired access token reused")
        print("PASS refresh, rotation, pagination, Unicode, token reuse")

        requests.entries = []
        MockMicrosoft.handler = { request in
            requests.entries.append(request)
            return (200, #"{"value":[],"@odata.nextLink":"https://untrusted.example/v1.0/steal"}"#)
        }
        do { _ = try await api.children(); fatalError("Unexpected foreign page accepted") }
        catch { check(requests.entries.count == 1, "Untrusted pagination never requested") }
        check(!OneDriveClient.safeGraphURL(URL(string: "http://graph.microsoft.com/v1.0/me/drive")!), "Reject HTTP")
        check(!OneDriveClient.safeGraphURL(URL(string: "https://graph.microsoft.com:8443/v1.0/me/drive")!), "Reject alternate port")
        check(!OneDriveClient.safeGraphURL(URL(string: "https://graph.microsoft.com.attacker.example/v1.0/me/drive")!), "Reject lookalike host")
        check(!OneDriveClient.allowedRedirect(from: URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/token"), to: URL(string: "https://untrusted.example/token")), "OAuth body cannot follow a foreign redirect")
        check(!OneDriveClient.allowedRedirect(from: URL(string: "https://graph.microsoft.com/v1.0/me/drive"), to: URL(string: "https://untrusted.example/")), "Bearer request cannot follow a foreign redirect")
        let graphRead = URL(string: "https://graph.microsoft.com/v1.0/me/drive/root")!
        let shareWrite = URL(string: "https://graph.microsoft.com/v1.0/drives/owned-drive/items/owned-item/createLink")!
        let sameHost = URL(string: "https://graph.microsoft.com/v1.0/drives/owned-drive/items/another-item/createLink")!
        check(OneDriveClient.allowedRedirect(from: graphRead, to: graphRead), "Regular Graph read redirect policy changed")
        check(!OneDriveClient.allowedRedirect(from: shareWrite, to: sameHost) &&
              !OneDriveClient.allowedRedirect(from: shareWrite, to: shareWrite),
              "An explicit share confirmation must authorize exactly one request to the verified object")
        check(!OneDriveClient.allowedRedirect(from: URL(string: "https://download.example/file"), to: URL(string: "http://download.example/file")), "Download cannot downgrade TLS")
        print("PASS unexpected pagination URL and insecure API addresses refused")

        MockMicrosoft.handler = { _ in (200, #"{"value":[],"@odata.nextLink":"https://graph.microsoft.com/v1.0/me/drive/root/children"}"#) }
        do { _ = try await api.children(); fatalError("Repeated page accepted") } catch { }
        print("PASS pagination loop detection")

        var emptyPages = 0
        MockMicrosoft.handler = { _ in
            emptyPages += 1
            return (200, """
            {"value":[],"@odata.nextLink":"https://graph.microsoft.com/v1.0/me/drive/root/children?page=\(emptyPages)"}
            """)
        }
        do { _ = try await api.children(); fatalError("Unbounded unique empty pagination accepted") }
        catch { check(error.localizedDescription == "cloud_invalid_listing" && emptyPages == 1_000, "Unique empty pages ignored the request cap") }

        let entry = #"{"id":"capacity-fixture","name":"Entry.txt"}"#
        let entries = Array(repeating: entry, count: 100_001).joined(separator: ",")
        MockMicrosoft.handler = { _ in (200, "{\"value\":[\(entries)]}") }
        do { _ = try await api.children(); fatalError("Oversized listing accepted") }
        catch { check(error.localizedDescription == "cloud_invalid_listing", "Oversized listing must report the listing error") }
        print("PASS unique empty Graph pagination and oversized entry lists are bounded")

        var listingPages = 0
        MockMicrosoft.handler = { _ in
            listingPages += 1
            if listingPages == 1 {
                return (200, #"{"value":[{"id":"same","name":"First.txt"}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/drives/fixture/items/folder/children?$skiptoken=opaque"}"#)
            }
            return (200, #"{"value":[{"id":"same","name":"Second.txt"}]}"#)
        }
        do { _ = try await api.children(of: "folder"); fatalError("Duplicate child accepted across pages") }
        catch { check(error.localizedDescription == "cloud_invalid_listing" && listingPages == 2, "Duplicate response not detected or canonical continuation rejected") }
        MockMicrosoft.handler = { _ in
            (200, #"{"value":[{"id":"child","name":"WrongParent.txt","parentReference":{"id":"another-folder"}}]}"#)
        }
        do { _ = try await api.children(of: "folder"); fatalError("Child from a different parent accepted") }
        catch { check(error.localizedDescription == "cloud_invalid_listing", "Unexpected parent must report the listing error") }
        print("PASS Graph pagination follows canonical continuation URLs and rejects duplicate IDs and mismatched parents")

        for suffix in [#", "remoteItem":{}"#, #", "deleted":{}"#] {
            MockMicrosoft.handler = { _ in (200, """
            {"value":[{"id":"fixture","name":"Saved folder","folder":{}\(suffix)}]}
            """) }
            do { _ = try await api.savedFolder(named: "Saved folder", under: nil); fatalError("Saved navigation reopened a shortcut or deleted folder") }
            catch { check(error.localizedDescription == "cloud_saved_folder_missing", "Saved navigation returned the wrong refusal") }
        }
        MockMicrosoft.handler = { _ in (200, #"{"value":[{"id":"fixture","name":"Saved folder","folder":{}}]}"#) }
        let savedFolder = try await api.savedFolder(named: "Saved folder", under: nil)
        check(savedFolder.folder.id == "fixture", "Saved navigation lost a valid folder")
        print("PASS saved cloud navigation refuses shortcut and deleted folders while reopening ordinary directories")

        let savedPathClient = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens())
        let savedPathLock = NSLock()
        var savedPathReads = 0
        MockMicrosoft.handler = { request in
            if request.url?.host == "login.microsoftonline.com" {
                return (200, #"{"access_token":"fixture-access","expires_in":3600}"#)
            }
            savedPathLock.withLock { savedPathReads += 1 }
            Thread.sleep(forTimeInterval: 0.15)
            return (200, #"{"value":[{"id":"fixture","name":"Saved folder","folder":{}},{"id":"sibling","name":"Sibling.txt"}]}"#)
        }
        async let resolvedPath = savedPathClient.savedFolder(named: "Saved folder", under: nil)
        async let refreshedRoot = savedPathClient.browserListing(of: nil)
        let (restored, refreshed) = try await (resolvedPath, refreshedRoot)
        let expectedSiblingIDs = ["fixture", "sibling"]
        check(restored.folder.id == "fixture" && restored.siblings.map(\.id) == expectedSiblingIDs &&
              refreshed.items.map(\.id) == expectedSiblingIDs, "both navigation waiters use the live root and keep its sibling rows")
        check(savedPathLock.withLock { savedPathReads } == 1, "saved path and simultaneous pane refresh duplicated the same Graph read")
        print("PASS saved navigation and a simultaneous pane refresh share one fresh root request")

        MockMicrosoft.headers = ["Retry-After": "47"]
        MockMicrosoft.handler = { _ in (429, "{}") }
        do {
            _ = try await savedPathClient.savedFolder(named: "Saved folder", under: nil)
            fatalError("Saved navigation resolved a folder using cached rows")
        } catch OneDriveFailure.temporarilyUnavailable(let status, let delay) {
            check(status == 429 && delay >= 46, "saved navigation preserves the provider error and cooldown")
        }
        let fallbackRoot = try await savedPathClient.browserListing(of: nil)
        check(fallbackRoot.cachedAt != nil && fallbackRoot.items.map(\.id) == expectedSiblingIDs,
              "refusing cached rows for saved navigation does not discard them for an already open folder")
        MockMicrosoft.headers = [:]
        print("PASS saved path resolution refuses cached rows while an open pane retains a dated listing")

        let file = try JSONDecoder().decode(OneDriveItem.self, from: Data(#"{"id":"fixture-id","name":"fixture.txt","size":7,"eTag":"fixture-v1"}"#.utf8))
        requests.entries = []
        MockMicrosoft.handler = { request in
            requests.entries.append(request)
            if request.httpMethod == "POST" || request.httpMethod == "PATCH" { return (201, "{}") }
            if request.httpMethod == "DELETE" { return (204, "") }
            return (409, #"{"error":{"code":"nameAlreadyExists"}}"#)
        }
        try await api.createFolder("Grüsse", parent: nil)
        try await api.rename(file, to: "Renamed.txt")
        try await api.recycle(file)
        check(requests.entries.map(\.httpMethod) == ["POST", "PATCH", "DELETE"], "Correct mutation methods")
        check(requests.entries[1].value(forHTTPHeaderField: "If-Match") == "fixture-v1", "Rename and undo protect against concurrent changes")
        let renameBody = try JSONSerialization.jsonObject(with: body(requests.entries[1])) as! [String: Any]
        check(renameBody["@microsoft.graph.conflictBehavior"] as? String == "fail", "Rename never replaces a destination")
        let before = requests.entries.count
        for invalid in ["../escape", "bad\\name", "bad:name", "trailing.", "", "..", "\n"] {
            do { try await api.createFolder(invalid, parent: nil); fatalError("Invalid name accepted") } catch { }
        }
        check(requests.entries.count == before, "Invalid names cause no requests")
        print("PASS create/rename/recycle requests and invalid name protection")

        do {
            let previousHandler = MockMicrosoft.handler
            defer { MockMicrosoft.handler = previousHandler }
            var recycleClock: TimeInterval = 0
            let recycleClient = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens(),
                                              monotonicNow: { recycleClock })
            let recyclePeer = recycleClient.independentTransferClient()
            let stillListed = #"{"value":[{"id":"fixture-id","name":"fixture.txt"},{"id":"another-id","name":"fixture.txt"}]}"#
            MockMicrosoft.handler = { request in
                if request.url!.host == "login.microsoftonline.com" {
                    return (200, #"{"access_token":"fixture-access","expires_in":3600}"#)
                }
                if request.httpMethod == "DELETE" { return (403, "{}") }
                return (200, stillListed)
            }
            do { try await recyclePeer.recycle(file); fatalError("Rejected delete succeeded") } catch { }
            let afterFailedDelete = try await recycleClient.browserListing(of: nil)
            check(Set(afterFailedDelete.items.map(\.id)) == ["fixture-id", "another-id"],
                  "Rejected delete must keep both entries")
            MockMicrosoft.handler = { request in
                if request.httpMethod == "DELETE" { return (204, "") }
                return (200, stillListed)
            }
            try await recyclePeer.recycle(file)
            let afterDelete = try await recycleClient.browserListing(of: nil)
            check(afterDelete.items.map(\.id) == ["another-id"],
                  "A delayed provider listing must not restore the recycled ID or hide a same-named entry")
            recycleClock += 31
            let eventuallyRestored = try await recycleClient.browserListing(of: nil)
            check(eventuallyRestored.items.count == 2, "Provider restore must become visible after the brief reconciliation window")
            print("PASS OneDrive recycled ID is hidden despite delayed provider listing, with failure and restore coverage")
        }

        check(OneDriveConflictNames.available("Photo.JPG", folder: false, existing: ["photo.jpg", "PHOTO (2).jpg"]) == "Photo (3).JPG", "Keep both is case insensitive and preserves extension")
        check(OneDriveConflictNames.available("Grüsse.txt", folder: false, existing: ["Gru\u{0308}sse.txt"]) == "Grüsse (2).txt", "Canonically equivalent Unicode names conflict")
        check(OneDriveConflictNames.available("Folder.v1", folder: true, existing: ["Folder.v1"]) == "Folder.v1 (2)", "Folder dots are not extensions")
        check(OneDriveConflictNames.available(".env", folder: false, existing: [".env"]) == ".env (2)", "Extensionless dotfiles retain their name")
        check(OneDriveConflictNames.available("new.txt", folder: false, existing: []) == "new.txt", "No conflict keeps original name")
        let longName = String(repeating: "x", count: 251) + ".txt"
        check(OneDriveClient.validName(OneDriveConflictNames.available(longName, folder: false, existing: [longName])), "Numbered name stays within name limit")
        let longExtension = "x." + String(repeating: "e", count: 253)
        check(OneDriveClient.validName(OneDriveConflictNames.available(longExtension, folder: false, existing: [longExtension])), "Extreme extension cannot exceed numbered name limit")
        print("PASS safe conflict names, case/Unicode equivalence, folders, extensions and length limit")
        return file
    }

    @MainActor static func uploadAndMoveCases(_ api: OneDriveClient, id: String, session: URLSession,
                                              fixture: URL, file: OneDriveItem,
                                              requests: RequestLog) async throws -> OneDriveItem {
        let local = fixture.appendingPathComponent("Grüsse.txt")
        try Data("fixture".utf8).write(to: local)
        do { try await api.upload(local, parent: nil); fatalError("Failed upload falsely succeeded") } catch { }
        check(requests.entries.last?.httpMethod == "PUT", "Upload uses PUT")
        check(requests.entries.last?.url?.query?.contains("conflictBehavior=fail") == true, "Upload explicitly refuses replacement")
        check(requests.entries.last?.url?.path.contains("Grüsse.txt") == true, "Upload preserves Unicode after URL decoding")
        let large = fixture.appendingPathComponent("large.bin")
        try Data().write(to: large)
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: 20 * 1024 * 1024 + 1); try handle.close()
        let count = requests.entries.count
        do { try await api.upload(large, parent: nil); fatalError("Failed session accepted") } catch { }
        check(count + 1 == requests.entries.count && requests.entries.last?.url?.path.hasSuffix("createUploadSession") == true, "Large upload uses a session")
        print("PASS failed upload propagates, collision refusal, encoding, upload-session failure")

        try await testUploadRejection(403, api, small: local, large: large)
        try await testUploadRejection(507, api, small: local, large: large)

        let emptyFile = fixture.appendingPathComponent("Leere Grüße.txt")
        try Data().write(to: emptyFile)
        MockMicrosoft.handler = { request in
            check(request.httpMethod == "PUT" && body(request).isEmpty, "New File must upload an exact zero-byte body")
            check(request.url?.query?.contains("conflictBehavior=fail") == true, "Empty upload must refuse replacement")
            return (201, #"{"id":"empty-file","name":"Leere Grüße.txt","size":0,"file":{}}"#)
        }
        try await api.upload(emptyFile, parent: nil)
        MockMicrosoft.handler = { _ in (409, #"{"error":{"code":"nameAlreadyExists"}}"#) }
        do { try await api.upload(emptyFile, parent: nil); fatalError("Existing empty file treated as New File success") }
        catch OneDriveFailure.nameConflict { }
        catch { fatalError("Wrong empty-file conflict: \(error)") }
        check((try? Data(contentsOf: emptyFile).isEmpty) == true, "Empty-file conflict removed source")
        print("PASS empty Unicode file uses exclusive zero-byte PUT; Graph409 is a typed name conflict and retains local source")

        var offset = 0
        let total = 20 * 1024 * 1024 + 1
        MockMicrosoft.handler = { request in
            if request.url!.host == "graph.microsoft.com" {
                check(request.httpMethod == "POST", "Session creation uses POST")
                check(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-access", "Only session creation receives Graph token")
                return (200, #"{"uploadUrl":"https://upload.example/fixture"}"#)
            }
            check(request.value(forHTTPHeaderField: "Authorization") == nil, "Upload chunks never contain a Graph bearer")
            let bytes = body(request).count
            check(request.value(forHTTPHeaderField: "Content-Range") == "bytes \(offset)-\(offset + bytes - 1)/\(total)", "Contiguous byte ranges")
            offset += bytes
            if offset == total { return (201, "{\"id\":\"large\",\"name\":\"large.bin\",\"size\":\(total)}") }
            check(bytes % 327_680 == 0, "Intermediate chunk multiple of 320 KiB")
            return (202, "{\"nextExpectedRanges\":[\"\(offset)-\"]}")
        }
        try await api.upload(large, parent: nil)
        check(offset == total, "All large-file bytes sent")
        MockMicrosoft.handler = { request in
            if request.url!.host == "graph.microsoft.com" { return (200, #"{"uploadUrl":"https://upload.example/fixture"}"#) }
            return (202, #"{"nextExpectedRanges":["0-"]}"#)
        }
        do { try await api.upload(large, parent: nil); fatalError("Unexpected chunk offset accepted") } catch { }
        check(FileManager.default.fileExists(atPath: large.path), "Failed chunk upload retains the source")
        check(OneDriveClient.nextUploadOffset(["3276800-12582911"], size: 12582912) == 3276800, "Bounded remaining suffix accepted")
        for ranges in [["0-8"], ["0-9", "4-9"], ["-1-9"], ["10-"], ["+1-"], ["1-10"], ["1-2-9"]] {
            check(OneDriveClient.nextUploadOffset(ranges, size: 10) == nil, "Malformed or partial suffix rejected")
        }
        let checkpointRoot = fixture.appendingPathComponent("upload-sessions")
        api.uploadRecoveryAccount = "fixture-account"
        api.uploadSessionDirectory = checkpointRoot
        var accepted = 0
        var interrupted = false
        MockMicrosoft.handler = { request in
            if request.url!.host == "graph.microsoft.com" { return (200, #"{"uploadUrl":"https://upload.example/restart"}"#) }
            check(request.value(forHTTPHeaderField: "Authorization") == nil, "Preauthenticated fragments have no Graph token")
            if accepted > 0 { interrupted = true; throw URLError(.networkConnectionLost) }
            accepted += body(request).count
            return (202, "{\"nextExpectedRanges\":[\"\(accepted)-\"]}")
        }
        do { try await api.upload(large, parent: nil); fatalError("Interrupted chunk upload reported success") } catch {}
        check(interrupted && accepted == 10 * 327_680, "One fragment persisted before connection loss")
        let relaunched = OneDriveClient(clientID: id, session: session, store: MemoryTokens())
        relaunched.uploadRecoveryAccount = "fixture-account"
        relaunched.uploadSessionDirectory = checkpointRoot
        let savedSessions = try FileManager.default.contentsOfDirectory(at: checkpointRoot, includingPropertiesForKeys: nil)
        check(savedSessions.count == 1, "Interrupted upload retains one checkpoint")
        let originalCheckpoint = try Data(contentsOf: savedSessions[0])
        var quotaStatusReads = 0
        MockMicrosoft.handler = { request in
            check(request.url?.host == "upload.example" && request.httpMethod == "GET" &&
                  request.value(forHTTPHeaderField: "Authorization") == nil, "Quota recovery may only read the saved session")
            quotaStatusReads += 1
            return (507, #"{"error":{"code":"insufficientStorage"}}"#)
        }
        do {
            _ = try await relaunched.resumePendingUpload(large, parent: nil)
            fatalError("Storage quota was reported as a resumed upload")
        } catch {
            let failure = HistoryFailure(error)
            check(failure.domain == NSPOSIXErrorDomain && failure.code == Int(EDQUOT), "Lost the quota error during session recovery")
        }
        let retainedCheckpoint = try Data(contentsOf: savedSessions[0])
        check(quotaStatusReads == 1 && retainedCheckpoint == originalCheckpoint, "Quota recovery changed the checkpoint")
        print("PASS OneDrive storage quota during checkpoint lookup preserves the checkpoint")
        var statusReads = 0
        MockMicrosoft.handler = { request in
            check(request.url!.host == "upload.example", "Resume reuses existing session, no new upload session")
            check(request.value(forHTTPHeaderField: "Authorization") == nil, "Status query and resumed fragments carry no Graph token")
            if request.httpMethod == "GET" {
                statusReads += 1
                return (200, "{\"nextExpectedRanges\":[\"\(accepted)-\(total - 1)\"]}")
            }
            let bytes = body(request).count
            check(request.value(forHTTPHeaderField: "Content-Range") == "bytes \(accepted)-\(accepted + bytes - 1)/\(total)", "Resumed range begins at server-verified byte offset")
            accepted += bytes
            return accepted == total ? (201, "{\"id\":\"large\",\"name\":\"large.bin\",\"size\":\(total)}")
                : (202, "{\"nextExpectedRanges\":[\"\(accepted)-\(total - 1)\"]}")
        }
        let resumedSession = try await relaunched.resumePendingUpload(large, parent: nil)
        check(resumedSession, "Existing session can finish its visible incomplete placeholder")
        check(statusReads == 1 && accepted == total, "New client resumes all remaining bytes")
        let remainingSessions = try FileManager.default.contentsOfDirectory(atPath: checkpointRoot.path)
        check(remainingSessions.isEmpty, "Successful upload removes capability checkpoint")
        let absentSession = try await relaunched.resumePendingUpload(large, parent: nil)
        check(!absentSession, "No stored session cannot overwrite a same-name file")
        MockMicrosoft.handler = { request in
            if request.url!.host == "graph.microsoft.com" { return (200, #"{"uploadUrl":"https://upload.example/changed-source"}"#) }
            throw URLError(.networkConnectionLost)
        }
        do { try await api.upload(large, parent: nil); fatalError("Interrupted fixture upload succeeded") } catch {}
        let changedHandle = try FileHandle(forWritingTo: large)
        try changedHandle.write(contentsOf: Data([0x7f])); try changedHandle.close()
        var changedSourceRequests = 0
        MockMicrosoft.handler = { _ in changedSourceRequests += 1; throw URLError(.badServerResponse) }
        do { try await relaunched.upload(large, parent: nil); fatalError("Changed source resumed old session") } catch {}
        check(changedSourceRequests == 0, "Changed source refuses resume before any session request")
        api.uploadRecoveryAccount = nil
        print("PASS durable large-file upload session: new client verifies server offset, avoids duplicate chunks, removes checkpoint, rejects changed source and never forwards bearer token")
        let beforeSnapshot = try OneDriveClient.localSnapshot(local)
        try Data("changed".utf8).write(to: local)
        let afterSnapshot = try OneDriveClient.localSnapshot(local)
        check(afterSnapshot != beforeSnapshot, "Same-size edits change source fingerprint")
        let link = fixture.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: local)
        do {
            _ = try OneDriveClient.localSnapshot(link)
            fatalError("Link followed while creating an upload fingerprint")
        } catch {
            check((error as NSError).localizedDescription == "remote_unsupported_item", "Wrong link source error")
        }
        var linkUploadRequests = 0
        MockMicrosoft.handler = { _ in
            linkUploadRequests += 1
            return (500, "{}")
        }
        do {
            try await api.upload(link, parent: nil)
            fatalError("Symbolic link uploaded")
        } catch {
            let value = error as NSError
            check(value.domain == "OpenCommander.Remote" && value.localizedDescription == "remote_unsupported_item",
                  "The native upload did not identify the unsupported link")
        }
        check(linkUploadRequests == 0, "An unsupported link reached the provider")
        print("PASS large-file streaming, byte ranges, credential separation, fingerprints, links")

        requests.entries = []
        MockMicrosoft.handler = { request in
            requests.entries.append(request)
            if request.httpMethod == "GET" { return (200, #"{"id":"actual-root","name":"root","folder":{}}"#) }
            let object = try JSONSerialization.jsonObject(with: body(request)) as! [String: Any]
            check((object["parentReference"] as? [String: String])?["id"] == "actual-root", "Move to root uses actual ID")
            check(object["@microsoft.graph.conflictBehavior"] as? String == "fail", "Move refuses name conflicts")
            return (200, "{}")
        }
        try await api.move(file, parent: nil)
        check(requests.entries.map(\.httpMethod) == ["GET", "PATCH"], "Root lookup then server-side move")
        requests.entries = []
        MockMicrosoft.handler = { request in
            requests.entries.append(request)
            let object = try JSONSerialization.jsonObject(with: body(request)) as! [String: Any]
            check(object["name"] as? String == "Grüsse (2).txt", "Keep Both name sent atomically with move")
            check((object["parentReference"] as? [String: String])?["id"] == "target", "Move and rename share one request")
            check(request.value(forHTTPHeaderField: "If-Match") == file.eTag, "Conflict-safe move retains version condition")
            return (200, "{}")
        }
        try await api.move(file, parent: "target", name: "Grüsse (2).txt")
        check(requests.entries.count == 1, "No source rename before successful move")
        MockMicrosoft.handler = { _ in (409, #"{"error":{"code":"nameAlreadyExists"}}"#) }
        do { try await api.move(file, parent: "target"); fatalError("Name collision falsely succeeded") }
        catch OneDriveFailure.nameConflict { }
        print("PASS atomic conflict-name moves and typed 409 failures")
        MockMicrosoft.handler = { _ in (403, #"{"error":{"code":"accessDenied","message":"PRIVATE_PROVIDER_BODY_MUST_NOT_APPEAR"}}"#) }
        do { _ = try await api.children(); fatalError("Denied native listing succeeded") }
        catch {
            let value = error as NSError
            check(value.domain == "OpenCommander.Cloud" && value.code == 403 && value.localizedDescription == "history_error_permission", "Native HTTP failure lost stable key or diagnostic status")
            let oldLanguage = L10n.currentLanguage; defer { L10n.currentLanguage = oldLanguage }
            L10n.currentLanguage = "de"
            let text = HistoryFailure.presentation(error)
            check(text == L10n.get("history_error_permission") && !text.contains("PRIVATE_PROVIDER_BODY"), "Native HTTP alert leaks provider body or host-language text")
        }
        print("PASS native Graph denied request retains HTTP status and selected-language alert without provider body")
        do {
            let oldLanguage = L10n.currentLanguage; defer { L10n.currentLanguage = oldLanguage }
            L10n.currentLanguage = "de"
            check(OneDriveFailure.nameConflict.localizedDescription.contains("vorhanden") && OneDriveFailure.temporarilyUnavailable(429).localizedDescription.contains("begrenzt"), "Typed native errors ignored selected app language")
            L10n.currentLanguage = "en"
            check(OneDriveFailure.nameConflict.localizedDescription.contains("An item") && OneDriveFailure.temporarilyUnavailable(429).localizedDescription.contains("temporarily"), "Typed native errors did not follow later language change")
        }
        print("PASS typed native conflict/rate-limit alerts follow current app language without changing system preferences")
        do {
            let oldLanguage = L10n.currentLanguage; defer { L10n.currentLanguage = oldLanguage }
            let errors: [OneDriveFailure] = [.signInRequired, .temporarilyUnavailable(429), .temporarilyUnavailable(503),
                                            .listingConnection(retryAfter: 10), .message("PRIVATE_PROVIDER_BODY")]
            let saved = try JSONEncoder().encode(errors.map(HistoryFailure.init))
            check(!String(decoding: saved, as: UTF8.self).contains("PRIVATE_PROVIDER_BODY"), "provider message stored in history")
            let failures = try JSONDecoder().decode([HistoryFailure].self, from: saved)
            check(failures.map(\.code) == [401, 429, 503, NSURLErrorNotConnectedToInternet, 0] &&
                  failures.allSatisfy { $0.domain == HistoryFailure.oneDriveDomain } &&
                  failures.map(\.accountAction) == [.signIn, nil, nil, nil, nil],
                  "persisted provider failures lost their specific recovery action")
            L10n.currentLanguage = "de"
            check(failures[0].message.contains("Melde dich erneut an") && failures[1].message == L10n.get("cloud_rate_limited") &&
                  failures[2].message == L10n.get("cloud_temporarily_unavailable") && failures[2].message == failures[3].message,
                  "saved OneDrive failures did not distinguish sign-in, rate limiting and connection")
            L10n.currentLanguage = "en"
            check(failures[0].message.contains("Sign in again") && failures[4].message == L10n.get("history_error_generic"),
                  "saved OneDrive failure used stale language or exposed an unrecognized message")
        }
        print("PASS persisted OneDrive failure separates sign-in, rate limit and connection without provider payload")


        let folder = try JSONDecoder().decode(OneDriveItem.self, from: Data(#"{"id":"folder","name":"Folder","folder":{},"eTag":"v1"}"#.utf8))
        MockMicrosoft.handler = { request in
            if request.url!.path.hasSuffix("child") { return (200, #"{"id":"child","parentReference":{"id":"folder"}}"#) }
            fatalError("Descendant check must stop before traversing the source")
        }
        do { try await api.validateDestination("child", excluding: "folder"); fatalError("Descendant destination accepted") } catch { }
        print("PASS server-side move, real root ID, collisions, descendant protection")

        let nested = fixture.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try Data("abc".utf8).write(to: nested.appendingPathComponent("child.txt"))
        requests.entries = []
        MockMicrosoft.handler = { request in
            requests.entries.append(request)
            if request.httpMethod == "GET" { return (200, #"{"id":"owned-root","name":"root","root":{},"folder":{},"parentReference":{"driveId":"owned-drive"}}"#) }
            if request.httpMethod == "POST" { return (201, #"{"id":"new-folder","name":"Nested","folder":{},"parentReference":{"id":"owned-root","driveId":"owned-drive"}}"#) }
            check(request.url!.path.contains("new-folder:/child.txt:/content"), "Child uploaded into created directory")
            return (201, #"{"id":"new-child","name":"child.txt","size":3}"#)
        }
        try await api.uploadTree(nested, parent: nil)
        check(requests.entries.filter { $0.httpMethod != "GET" }.map(\.httpMethod) == ["POST", "PUT"], "Folder and child upload")
        var version = "v1"
        var deletes = 0
        let versioned = try JSONDecoder().decode(OneDriveItem.self, from: Data(#"{"id":"versioned","name":"test.txt","size":3,"eTag":"v1"}"#.utf8))
        MockMicrosoft.handler = { request in
            if request.httpMethod == "DELETE" {
                deletes += 1
                check(request.value(forHTTPHeaderField: "If-Match") == "v1", "Move deletion is conditional on source version")
                return (412, "{}")
            }
            return (200, "{\"id\":\"versioned\",\"name\":\"test.txt\",\"size\":3,\"eTag\":\"\(version)\"}")
        }
        let manifest = try await api.remoteSnapshot(versioned)
        version = "v2"
        do { try await api.recycleUnchanged(versioned, snapshot: manifest); fatalError("Changed source removed") } catch { }
        check(deletes == 0, "Changed remote source never deleted")
        version = "v1"
        do { try await api.recycleUnchanged(versioned, snapshot: manifest); fatalError("Failed conditional removal accepted") } catch { }
        check(deletes == 1, "Conditional failure propagates")
        MockMicrosoft.handler = { request in
            if request.url!.path.hasSuffix("children") { return (200, #"{"value":[]}"#) }
            check(request.httpMethod != "DELETE", "Folder must never be recursively deleted by a cross-storage move")
            return (200, #"{"id":"folder","name":"Folder","folder":{},"eTag":"v1"}"#)
        }
        let folderManifest = try await api.remoteSnapshot(folder)
        do { try await api.recycleUnchanged(folder, snapshot: folderManifest); fatalError("Folder source removed without an atomic descendant guard") } catch { }
        print("PASS folder upload, source-change protection, conditional deletion failure")
        return versioned
    }

    @MainActor static func downloadAndPreviewCases(_ api: OneDriveClient, store: MemoryTokens, id: String,
                                                   session: URLSession, fixture: URL, file: OneDriveItem,
                                                   versioned: OneDriveItem, requests: RequestLog) async throws {
        @MainActor func checkDownload(before: String, after: String, contentBefore: String?, contentAfter: String?,
                                     succeeds: Bool, archiveSelection: OneDriveItem? = nil,
                                     expectedMetadataReads: Int = 2, extractsArchive: Bool = false) async throws {
            var reads = 0
            var temporary: URL?
            MockMicrosoft.handler = { request in
                if request.url!.host == "login.microsoftonline.com" {
                    return (200, #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600}"#)
                }
                check(request.httpMethod == "GET", "Copy download never mutates its source")
                reads += 1
                var metadata: [String: Any] = ["id": "versioned", "name": "test.txt", "size": 3,
                    "eTag": reads == 1 ? before : after,
                    "@microsoft.graph.downloadUrl": "https://download.example/test"]
                if let tag = reads == 1 ? contentBefore : contentAfter { metadata["cTag"] = tag }
                return (200, String(data: try JSONSerialization.data(withJSONObject: metadata), encoding: .utf8)!)
            }
            let reader = OneDriveClient(clientID: id, session: session, store: MemoryTokens(), downloadFile: { url in
                check(url.host == "download.example", "Only metadata-provided download URL used")
                let staged = fixture.appendingPathComponent("download-" + UUID().uuidString)
                temporary = staged
                try Data("abc".utf8).write(to: staged)
                return (staged, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            })
            do {
                // `versioned` was selected with an older v1 eTag. Reads must
                // fetch a fresh version rather than rejecting that stale list.
                let downloaded: URL
                if let archiveSelection, extractsArchive {
                    downloaded = try await reader.downloadListedVersion(archiveSelection)
                } else if let archiveSelection {
                    downloaded = try await reader.downloadPreview(archiveSelection, limits: .init(
                        maximumBytes: 3, timeout: 3, stallTimeout: 1, requiresListedVersion: true))
                } else {
                    downloaded = try await reader.download(versioned)
                }
                check(succeeds, "Changed content must not be published")
                let content = try String(contentsOf: downloaded, encoding: .utf8)
                check(content == "abc", "Complete current content copied")
                try FileManager.default.removeItem(at: downloaded.deletingLastPathComponent())
            } catch {
                if succeeds { throw error }
                let value = error as NSError
                check(value.domain == "OpenCommander.Cloud" && value.localizedDescription == "cloud_changed", "Changed download lost stable localization identity")
                let oldLanguage = L10n.currentLanguage; defer { L10n.currentLanguage = oldLanguage }
                L10n.currentLanguage = "en"
                let saved = try JSONEncoder().encode(HistoryFailure(error))
                L10n.currentLanguage = "de"
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: saved)
                check(restored.message == L10n.get("cloud_changed") && HistoryFailure.presentation(error) == L10n.get("cloud_changed"), "Native verification failure stayed in the old or host language")
            }
            check(reads == expectedMetadataReads, "Expected version checks occurred")
            check((temporary != nil) == (expectedMetadataReads == 2), "Changed archive listing must stop before reading its contents")
            if let temporary { check(!FileManager.default.fileExists(atPath: temporary.path), "Downloaded staging cleaned on success/failure") }
        }
        try await checkDownload(before: "fresh-v2", after: "fresh-v2", contentBefore: nil, contentAfter: nil, succeeds: true)
        try await checkDownload(before: "fresh-v2", after: "metadata-v3", contentBefore: "content-v2", contentAfter: "content-v2", succeeds: true)
        try await checkDownload(before: "fresh-v2", after: "edited-v3", contentBefore: "content-v2", contentAfter: "content-v3", succeeds: false)
        try await checkDownload(before: "fresh-v2", after: "edited-v3", contentBefore: nil, contentAfter: nil, succeeds: false)
        try await checkDownload(before: "fresh-v2", after: "metadata-v3", contentBefore: "content-v2", contentAfter: nil, succeeds: false)
        print("PASS fresh download snapshots, stale-list recovery, metadata-only changes and concurrent-content protection")
        var listedArchive = versioned
        listedArchive.cTag = "listed-content"
        try await checkDownload(before: "fresh-v2", after: "fresh-v2", contentBefore: "replaced-content",
                                contentAfter: "replaced-content", succeeds: false,
                                archiveSelection: listedArchive, expectedMetadataReads: 1)
        try await checkDownload(before: "fresh-v2", after: "metadata-v3", contentBefore: "listed-content",
                                contentAfter: "listed-content", succeeds: true, archiveSelection: listedArchive)
        try await checkDownload(before: "fresh-v2", after: "edited-v3", contentBefore: "listed-content",
                                contentAfter: "edited-content", succeeds: false, archiveSelection: listedArchive)
        print("PASS opened OneDrive archives pin listed content, tolerate metadata-only edits and refuse changed bytes")
        try await checkDownload(before: "fresh-v2", after: "fresh-v2", contentBefore: "replaced-content",
                                contentAfter: "replaced-content", succeeds: false, archiveSelection: listedArchive,
                                expectedMetadataReads: 1, extractsArchive: true)
        try await checkDownload(before: "fresh-v2", after: "metadata-v3", contentBefore: "listed-content",
                                contentAfter: "listed-content", succeeds: true, archiveSelection: listedArchive,
                                extractsArchive: true)
        try await checkDownload(before: "fresh-v2", after: "edited-v3", contentBefore: "listed-content",
                                contentAfter: "edited-content", succeeds: false, archiveSelection: listedArchive,
                                extractsArchive: true)
        print("PASS direct OneDrive archive extraction checks the listed version and refuses replacement")

        do {
            let limits = OnlinePreviewLimits(maximumBytes: 2, timeout: 2, stallTimeout: 1)
            var metadataReads = 0, downloads = 0
            var reportedSize = 3
            var staged: URL?
            MockMicrosoft.handler = { request in
                if request.url!.host == "login.microsoftonline.com" {
                    return (200, #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600}"#)
                }
                metadataReads += 1
                return (200, "{\"id\":\"budget\",\"name\":\"Budget.png\",\"size\":\(reportedSize),\"eTag\":\"same\",\"@microsoft.graph.downloadUrl\":\"https://download.example/test\"}")
            }
            let reader = OneDriveClient(clientID: id, session: session, store: MemoryTokens(), downloadFile: { url in
                downloads += 1
                let file = fixture.appendingPathComponent("preview-budget-" + UUID().uuidString)
                staged = file; try Data("abc".utf8).write(to: file)
                return (file, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
            })
            let known = OneDriveItem(id: "budget", name: "Budget.png", size: 3, folder: nil, lastModifiedDateTime: nil, eTag: nil)
            do { _ = try await reader.downloadPreview(known, limits: limits); fatalError("Known oversized preview accepted") } catch {}
            check(metadataReads == 0 && downloads == 0, "Known preview size refused before network")
            let stale = OneDriveItem(id: "budget", name: "Budget.png", size: 1, folder: nil, lastModifiedDateTime: nil, eTag: nil)
            do { _ = try await reader.downloadPreview(stale, limits: limits); fatalError("Fresh oversized metadata accepted") } catch {}
            check(metadataReads == 1 && downloads == 0, "Fresh metadata rechecked before bytes")
            reportedSize = 1
            do { _ = try await reader.downloadPreview(stale, limits: limits); fatalError("Oversized response accepted") } catch {}
            check(downloads == 1 && staged != nil && !FileManager.default.fileExists(atPath: staged!.path), "Oversized response staging removed")
            let staleThumbnail = OneDriveItem(id: "budget", name: "Budget.png", size: 1, folder: nil,
                                              lastModifiedDateTime: nil, eTag: "old")
            let thumbnailLimits = OnlinePreviewLimits(maximumBytes: 2, timeout: 2, stallTimeout: 1, isThumbnail: true)
            do {
                _ = try await reader.downloadPreview(staleThumbnail, limits: thumbnailLimits)
                fatalError("Thumbnail accepted different listing version")
            } catch {
                check((error as NSError).localizedDescription == "cloud_changed" && downloads == 1,
                      "Changed thumbnail refused before media bytes were fetched")
            }
            print("PASS thumbnails refuse changed listing versions before reading media")
            var transportCancelled = false
            let slow = OneDriveClient(clientID: id, session: session, store: MemoryTokens(), downloadFile: { _ in
                do { try await Task.sleep(nanoseconds: 5_000_000_000) }
                catch { transportCancelled = true; throw error }
                fatalError("Preview timeout did not cancel transport")
            })
            do {
                _ = try await slow.downloadPreview(stale, limits: .init(maximumBytes: 2, timeout: 0.03, stallTimeout: 1))
                fatalError("Stalled preview accepted")
            } catch {}
            let cancellationDeadline = ContinuousClock.now.advanced(by: .seconds(1))
            while !transportCancelled && ContinuousClock.now < cancellationDeadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            check(transportCancelled, "Overall preview deadline cancels in-flight download")
            let inactive = OneDriveClient(clientID: id, session: session, store: MemoryTokens(), downloadFile: { _ in
                throw URLError(.timedOut)
            })
            do {
                _ = try await inactive.downloadPreview(stale, limits: limits)
                fatalError("A stalled OneDrive transport produced a preview")
            } catch {
                check((error as NSError).localizedDescription == L10n.get("preview_timeout"),
                      "OneDrive transport timeout must use the localized preview message")
            }
            print("PASS OneDrive transport inactivity uses the localized preview timeout")
            reportedSize = 3
            var foregroundEvents = 0
            reader.transferProgress = { _, _, _ in foregroundEvents += 1 }
            let current = OneDriveItem(id: "budget", name: "Budget.png", size: 3, folder: nil,
                                       lastModifiedDateTime: nil, eTag: "same")
            let thumbnail = try await reader.downloadPreview(current, limits: .init(maximumBytes: 3, timeout: 2, stallTimeout: 1, isThumbnail: true))
            let thumbnailDirectory = thumbnail.deletingLastPathComponent()
            let permissions = try FileManager.default.attributesOfItem(atPath: thumbnailDirectory.path)[.posixPermissions] as? NSNumber
            check(foregroundEvents == 0 && permissions?.intValue == 0o700, "Thumbnail interrupted foreground progress or used nonprivate staging")
            try FileManager.default.removeItem(at: thumbnailDirectory)
            let preview = try await reader.downloadPreview(current, limits: .init(maximumBytes: 3, timeout: 2, stallTimeout: 1))
            check(foregroundEvents == 2, "Foreground preview lost its start or verified completion")
            try FileManager.default.removeItem(at: preview.deletingLastPathComponent())
            print("PASS OneDrive thumbnails preserve foreground progress and verified previews use private staging")
            check(OnlinePreviewLimits.forName("X.PNG").maximumBytes == 128 * 1024 * 1024, "Raster budget case insensitive")
            check(OnlinePreviewLimits.forName("X.HEIF").maximumBytes == 128 * 1024 * 1024, "HEIF uses the image budget")
            check(OnlinePreviewLimits.forName("Movie.mp4").maximumBytes == 2 * 1024 * 1024 * 1024, "Media budget2GiB")
            print("PASS preview budgets: preflight, fresh metadata, oversized response cleanup and cancellable overall deadline")
        }

        // Exercise the real URLSession download path and per-task delegate,
        // not the injected downloadFile closure used by the policy fixtures.
        for (body, limit, succeeds) in [("abc", Int64(3), true), ("abcdef", Int64(4), false)] {
            MockMicrosoft.headers = [:]
            MockMicrosoft.handler = { request in
                if request.url!.host == "login.microsoftonline.com" {
                    return (200, #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600}"#)
                }
                if request.url!.host == "download.example" {
                    check(request.value(forHTTPHeaderField: "Authorization") == nil, "Preview download URL must not receive Graph bearer")
                    return (200, body)
                }
                return (200, #"{"id":"native-budget","name":"Budget.png","size":3,"eTag":"same","@microsoft.graph.downloadUrl":"https://download.example/body"}"#)
            }
            let nativeReader = OneDriveClient(clientID: id, session: session, store: MemoryTokens())
            let selected = OneDriveItem(id: "native-budget", name: "Budget.png", size: 3, folder: nil, lastModifiedDateTime: nil, eTag: nil)
            do {
                let downloaded = try await nativeReader.downloadPreview(selected, limits: .init(maximumBytes: limit, timeout: 3, stallTimeout: 1))
                defer { try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent()) }
                check(succeeds, "URLSession over-budget body must not publish")
                let actual = try Data(contentsOf: downloaded)
                check(actual == Data("abc".utf8), "Real URLSession delegate preserves exact successful bytes")
            } catch { if succeeds { throw error } }
        }
        print("PASS real URLSession preview download/delegate: exact success, over-budget refusal and no bearer forwarding via isolated HTTPS URLProtocol")

        do {
            var contentRequests = 0
            MockMicrosoft.handler = { request in
                if request.url!.host == "login.microsoftonline.com" {
                    return (200, #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600}"#)
                }
                if request.url!.host == "download.example" {
                    contentRequests += 1
                    throw URLError(.timedOut)
                }
                return (200, #"{"id":"idle","name":"Idle.mp4","size":3,"eTag":"stable","@microsoft.graph.downloadUrl":"https://download.example/idle"}"#)
            }
            let reader = OneDriveClient(clientID: id, session: session, store: MemoryTokens())
            let item = OneDriveItem(id: "idle", name: "Idle.mp4", size: 3, folder: nil, lastModifiedDateTime: nil, eTag: nil)
            do {
                _ = try await reader.downloadPreview(item, limits: .init(maximumBytes: 3, timeout: 3, stallTimeout: 1))
                fatalError("A timed-out URLSession preview was published")
            } catch {
                check((error as NSError).localizedDescription == L10n.get("preview_timeout"),
                      "URLSession inactivity must report the preview timeout")
            }
            do {
                _ = try await reader.download(item)
                fatalError("A timed-out ordinary download was published")
            } catch {
                check((error as? URLError)?.code == .timedOut, "Ordinary download must retain the original timeout")
            }
            check(contentRequests == 2, "Preview and ordinary download must each reach the content transport once")
            print("PASS real URLSession OneDrive inactivity maps to preview timeout without changing ordinary download")
        }

        do {
            let name = "D3-Over-Limit.mp4"
            let limits = OnlinePreviewLimits.forName(name)
            let tooLarge = limits.maximumBytes + 1
            var metadataReads = 0
            var downloadRequests = 0
            MockMicrosoft.handler = { request in
                if request.url!.host == "login.microsoftonline.com" {
                    return (200, #"{"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600}"#)
                }
                if request.url!.host == "download.example" {
                    downloadRequests += 1
                    return (200, "unexpected transfer body")
                }
                metadataReads += 1
                return (200, "{\"id\":\"d3-video\",\"name\":\"\(name)\",\"size\":\(tooLarge),\"eTag\":\"same\",\"@microsoft.graph.downloadUrl\":\"https://download.example/d3\"}")
            }
            let reader = OneDriveClient(clientID: id, session: session, store: MemoryTokens())
            let expected = String(format: L10n.get("preview_size_limit"), limits.maximumBytes / (1024 * 1024))
            for (listedSize, expectedMetadataReads) in [(tooLarge, 0), (limits.maximumBytes, 1)] {
                let selected = OneDriveItem(id: "d3-video", name: name, size: listedSize, folder: nil, lastModifiedDateTime: nil, eTag: nil)
                do {
                    _ = try await reader.downloadPreview(selected, limits: limits)
                    fatalError("A video larger than 2 GiB was staged for preview")
                } catch {
                    check((error as NSError).localizedDescription == expected, "The video limit must produce the size-specific error")
                }
                check(metadataReads == expectedMetadataReads && downloadRequests == 0, "An oversized video must never request the content URL")
            }
            print("PASS OneDrive D3 video exceeding 2 GiB by one byte: known size and refreshed metadata refuse before any content request")
        }

        MockMicrosoft.handler = { request in
            check(request.url!.query == nil, "Default metadata requested for download annotation")
            let metadata: [String: Any] = ["id": file.id, "name": file.name, "eTag": "fresh", "size": 3,
                "@microsoft.graph.downloadUrl": "http://unsafe.example/fixture"]
            return (200, String(data: try JSONSerialization.data(withJSONObject: metadata), encoding: .utf8)!)
        }
        do { _ = try await api.download(file); fatalError("HTTP download URL accepted") } catch { }
        try api.disconnect(); check(store.value == nil, "Disconnect removes credential")
        let disconnectedCount = requests.entries.count
        do { _ = try await api.children(); fatalError("Disconnected account used") } catch { }
        check(disconnectedCount == requests.entries.count, "No account request after disconnect")
        print("PASS secure download URL guard and disconnect")
    }
}
