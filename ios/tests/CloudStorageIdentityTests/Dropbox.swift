import Foundation

private final class DBXMetadata {
    var team = false
    var rootID: String { team ? "20" : "10" }
    var home: [String] { team ? ["member"] : [] }
    var calls: [String: Int] = [:]
    var trace: [(String, String?)] = []
    var mutate: ((String, Int, inout [String: Any]) -> Void)?
    var pages: [[String: Any]]?
    var omitFolderID = false
    var unmounted = false
    var dualTeamView = false
    var capabilityDenied = false
    private func record(_ id: String, context: String? = nil) -> (String, [String], String?, String?)? {
        let base = dualTeamView ? (context == "10" ? home + ["personal-alias"] : ["team-project"]) : home + ["shared"]
        switch id {
        case "id:shared": return (dualTeamView ? (context == "10" ? "Personal-Alias" : "Team-Project") : "Shared", base, "30", nil)
        case "id:nested": return ("Nested", base + ["nested"], "40", "30")
        case "id:sub": return ("Sub", base + ["sub"], nil, "30")
        case "id:projects": return ("Projects", home + ["projects"], nil, nil)
        case "id:proof": return ("Proof.txt", home + ["projects", "proof.txt"], nil, nil)
        case "id:sharedproof": return ("Proof.txt", base + ["sub", "proof.txt"], nil, "30")
        default: return nil
        }
    }
    func read(_ resource: String, _ body: Data, _ namespace: String?) throws -> Data {
        require(CloudStorageMetadataHTTP.validDropboxRead(resource: resource, body: body, namespace: namespace), "Resolver generated unsafe Dropbox RPC")
        trace.append((resource, namespace))
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let key: String
        var result: [String: Any]
        switch resource {
        case "users/get_current_account":
            var info: [String: Any] = [".tag": team ? "team" : "user", "root_namespace_id": rootID, "home_namespace_id": "10"]
            if team { info["home_path"] = "/Member" }
            result = ["account_id": "dbid:OWNED_ACCOUNT", "root_info": info]; key = "account"
        case "sharing/list_folders", "sharing/list_folders/continue":
            if capabilityDenied { throw CloudConnection.failure("cloud_request_failed") }
            if let pages {
                let index = resource == "sharing/list_folders" ? 0 : Int(object["cursor"] as! String) ?? 0
                result = pages[min(index, pages.count - 1)]
            } else {
                var shared: [String: Any] = ["shared_folder_id": "30"]
                var nested: [String: Any] = ["shared_folder_id": "40", "path_lower": "/Shared/Nested", "folder_id": "id:nested"]
                if !unmounted { shared["path_lower"] = "/Shared" }
                else { nested.removeValue(forKey: "path_lower") }
                if dualTeamView { shared["path_lower"] = "/Personal-Alias"; nested["path_lower"] = "/Personal-Alias/Nested" }
                if !omitFolderID { shared["folder_id"] = "id:shared" }
                result = ["entries": [shared, nested]]
            }
            key = "catalog"
        case "files/list_folder":
            result = ["entries": [], "cursor": "owned-root-probe", "has_more": false]; key = "probe"
        default:
            guard resource == "files/get_metadata", let ns = namespace else { throw CloudConnection.failure("cloud_invalid") }
            let anchor: [String]
            if ns == rootID { anchor = [] }
            else if ns == "10" { anchor = home }
            else if ns == "30" { anchor = dualTeamView ? ["team-project"] : home + ["shared"] }
            else if ns == "40" { anchor = (dualTeamView ? ["team-project"] : home + ["shared"]) + ["nested"] }
            else { throw DropboxStorageResolver.LookupMissing.notFound }
            let lookup = object["path"] as! String
            let id: String
            if lookup.hasPrefix("id:") { id = lookup }
            else {
                var target = anchor + lookup.split(separator: "/").map { OneDriveStorageResolver.nameKey(String($0)) }
                if dualTeamView && ns == "20" && target.starts(with: ["member", "personal-alias"]) { target = ["team-project"] + target.dropFirst(2) }
                guard let found = ["id:shared", "id:nested", "id:sub", "id:projects", "id:proof", "id:sharedproof"].first(where: { record($0, context: ns)?.1 == target }) else { throw DropboxStorageResolver.LookupMissing.notFound }
                id = found
            }
            guard let (name, location, sharing, parentSharing) = record(id, context: ns), location.starts(with: anchor) else { throw DropboxStorageResolver.LookupMissing.notFound }
            let relative = Array(location.dropFirst(anchor.count))
            guard !relative.isEmpty else { throw DropboxStorageResolver.LookupMissing.notFound }
            result = [".tag": "folder", "id": id, "name": name, "path_lower": "/" + relative.joined(separator: "/")]
            if ["id:proof", "id:sharedproof"].contains(id) { result[".tag"] = "file"; result["is_downloadable"] = true }
            if unmounted && (ns == "10" || ns == rootID) {
                if !lookup.hasPrefix("id:") { throw DropboxStorageResolver.LookupMissing.notFound }
                result.removeValue(forKey: "path_lower")
            }
            var info: [String: Any] = [:]
            if let sharing { info["shared_folder_id"] = sharing }
            if let parentSharing { info["parent_shared_folder_id"] = parentSharing }
            if !info.isEmpty { result["sharing_info"] = info }
            key = "metadata:" + ns + ":" + lookup
        }
        calls[key, default: 0] += 1; mutate?(key, calls[key]!, &result)
        return try JSONSerialization.data(withJSONObject: result)
    }
}
private func dbxKeys(_ scopes: [CloudStorageRoot.Scope]) -> Set<String> {
    Set(scopes.map { $0.namespace + ":" + $0.components.map(OneDriveStorageResolver.nameKey).joined(separator: "/") })
}

private final class DropboxShareFixture: URLProtocol {
    static let metadata = DBXMetadata()
    static var status = 200
    static var fallbackLookups = 0
    static var writes: [String] = []
    static var receipt = #"{"id":"id:sharedproof",".tag":"file","url":"https://www.dropbox.com/scl/fi/fixture","link_permissions":{"effective_audience":{".tag":"public"},"link_access_level":{".tag":"viewer"}}}"#

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        require(url.host == "api.dropboxapi.com" && request.httpMethod == "POST" &&
                request.value(forHTTPHeaderField: "Authorization") == "Bearer OWNED_DROPBOX_SHARE", "Dropbox RPC escaped its provider")
        let body = requestBody(request)
        let namespace = request.value(forHTTPHeaderField: "Dropbox-API-Path-Root").flatMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String])?["namespace_id"]
        }
        let resource = String(url.path.dropFirst("/2/".count))
        let status: Int, response: Data
        switch resource {
        case "sharing/create_shared_link_with_settings":
            let args = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
            require(namespace == "30" && args["settings"] as? [String: String] == ["audience": "public", "access": "viewer"],
                    "Dropbox did not use confirmed namespace and reader scope")
            Self.writes.append(args["path"] as! String)
            status = Self.status
            response = Data((status == 409 ? #"{"error":{".tag":"shared_link_already_exists"}}"# : Self.receipt).utf8)
        case "sharing/list_shared_links":
            let args = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
            require(namespace == "30" && args["path"] as? String == "id:sharedproof" &&
                    args["direct_only"] as? Bool == true, "Existing Dropbox link lookup was not bound to the exact ID")
            Self.fallbackLookups += 1
            status = 200
            response = Data(("{\"links\":[" + Self.receipt + "],\"has_more\":false}").utf8)
        default:
            do {
                response = try Self.metadata.read(resource, body, namespace)
                status = 200
            } catch {
                response = Data(#"{"error":{".tag":"path","path":{".tag":"not_found"}}}"#.utf8)
                status = 409
            }
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func testDropboxShareIdentity(state: URL) throws {
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let path = state.appendingPathComponent("dropbox.conf")
    let config = "[fixture]\ntype = dropbox\nroot_namespace = 30\ntoken = {\"access_token\":\"OWNED_DROPBOX_SHARE\"}\n"
    try Data(config.utf8).write(to: path)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    let profile = CloudConnection(name: "Owned Dropbox", kind: "dropbox", remote: "fixture", root: "Sub", configPath: path.path)
    let lease = try CloudConfigurationLease(profile, root: state.appendingPathComponent("Pins"))
    let http = CloudStorageMetadataHTTP(provider: .dropbox)
    http.testProtocolClasses = [DropboxShareFixture.self]
    defer { http.close() }
    let target = CloudShareTarget(configurationIdentity: lease.identity, objectID: "id:sharedproof", isDirectory: false)
    var launches = 0
    func createShare() throws -> URL {
        try lease.createShare(path: "Proof.txt", target: target, http: http, check: {}, didLaunch: { launches += 1 })
    }
    let first = try createShare()
    require(first.host == "www.dropbox.com", "Exact Dropbox reader receipt was rejected")
    DropboxShareFixture.status = 409
    let existing = try createShare()
    require(existing == first, "Existing Dropbox reader link could not be reused")
    let good = DropboxShareFixture.receipt
    for (old, new) in [("id:sharedproof", "id:other"), ("\"viewer\"", "\"editor\""), ("\"public\"", "\"team\"")] {
        DropboxShareFixture.receipt = good.replacingOccurrences(of: old, with: new)
        rejects { _ = try createShare() }
    }
    DropboxShareFixture.status = 503
    rejects { _ = try createShare() }
    require(launches == 6 && DropboxShareFixture.writes == Array(repeating: "id:sharedproof", count: 6) &&
            DropboxShareFixture.fallbackLookups == 4, "Dropbox changed IDs, retried a write or performed an unconfirmed lookup")
    print("PASS Dropbox creation and existing-link lookup stay within the confirmed namespace and item ID; mismatched or broader links are refused")
}

func testDropboxStorage() throws {
    try testDropboxTransport()
    func resolve(_ f: DBXMetadata, root: String = "", extra: [String: String] = [:]) throws -> CloudStorageRoot {
        try DropboxStorageResolver.resolve(configurationIdentity: "owned-binding", section: ["type": "dropbox"].merging(extra) { _, n in n }, root: root, read: f.read)
    }
    func terminal(_ f: DBXMetadata, _ root: String, extra: [String: String] = [:]) throws -> CloudStorageRoot {
        try DropboxStorageResolver.resolveEntry(configurationIdentity: "owned-binding", section: ["type": "dropbox"].merging(extra) { _, n in n }, root: root, read: f.read)
    }
    let observedFile = DBXMetadata()
    let file = try terminal(observedFile, "Projects/Proof.txt")
    require(file.entryExists == true && file.entryProviderID == "id:proof" && file.entryParentProviderID == "id:projects" &&
        file.entryIsDirectory == false && file.directoryProviderID == nil, "Dropbox file lost actual parent/entry identity")
    require(observedFile.calls["account"] == 3 && observedFile.calls["catalog"] == 2 &&
        observedFile.calls["probe"] == 2 && observedFile.calls["metadata:10:/Projects"] == 2 &&
        observedFile.calls["metadata:10:/Projects/Proof.txt"] == 2 && observedFile.calls["metadata:10:id:proof"] == 1,
        "Dropbox terminal lookup did not share one bracketed parent proof")
    print("PASS Dropbox terminal lookup shares one bracketed parent proof with fresh account, catalog, namespace and folder rechecks")
    let absent = try terminal(DBXMetadata(), "Projects/New.txt")
    require(absent.entryExists == false && absent.entryParentProviderID == "id:projects" && absent.entryProviderID == nil, "Dropbox missing leaf invented identity")
    let absentRoot = try terminal(DBXMetadata(), "New.txt")
    require(absentRoot.entryExists == false && absentRoot.entryParentProviderID == "ns:10", "Dropbox namespace root invented a folder ID")
    let folder = try terminal(DBXMetadata(), "Projects")
    require(folder.entryExists == true && folder.entryIsDirectory == true && folder.directoryProviderID == "id:projects", "Dropbox folder authority missing")
    let mountedFile = try terminal(DBXMetadata(), "Shared/Sub/Proof.txt")
    let directFile = try terminal(DBXMetadata(), "Sub/Proof.txt", extra: ["root_namespace": "30"])
    let mountedScopes = try mountedFile.scopes(relative: ""), directEntryScopes = try directFile.scopes(relative: "")
    require(dbxKeys(mountedScopes) == dbxKeys(directEntryScopes) &&
        mountedFile.entryProviderID == directFile.entryProviderID, "Dropbox terminal shared namespace aliases diverged")
    print("PASS Dropbox terminal file/folder/absent entry binds actual parent or namespace root and preserves mounted/direct shared aliases")
    rejects { _ = try terminal(DBXMetadata(), "Missing/Proof.txt") }
    rejects { _ = try terminal(DBXMetadata(), "Projects/Proof.txt/Child.txt") }
    for field in ["symlink_info", "is_downloadable", "path_lower", "id", ".tag"] {
        let f = DBXMetadata()
        f.mutate = { key, _, value in
            if key.contains("proof") {
                switch field {
                case "symlink_info": value[field] = ["target": "/other"]
                case "is_downloadable": value[field] = false
                case "path_lower": value[field] = "/Other/Proof.txt"
                case "id": value[field] = "id:switched"
                default: value[field] = "deleted"
                }
            }
        }
        rejects { _ = try terminal(f, "Projects/Proof.txt") }
    }
    let changedParent = DBXMetadata()
    changedParent.mutate = { key, count, value in
        if key == "metadata:10:/Projects" && count > 1 { value["id"] = "id:replacement-parent" }
    }
    rejects { _ = try terminal(changedParent, "Projects/Proof.txt") }
    let changedCatalog = DBXMetadata()
    changedCatalog.mutate = { key, count, value in
        if key == "catalog" && count == 2 { value["entries"] = [] as [[String: Any]] }
    }
    rejects { _ = try terminal(changedCatalog, "Projects/Proof.txt") }
    require(changedCatalog.calls["metadata:10:id:proof"] == 1, "catalog-change test never reached the terminal read")
    let changedAccount = DBXMetadata()
    changedAccount.mutate = { key, count, value in
        if key == "account" && count == 3 { value["account_id"] = "dbid:OTHER_ACCOUNT" }
    }
    rejects { _ = try terminal(changedAccount, "Projects/Proof.txt") }
    require(changedAccount.calls["metadata:10:id:proof"] == 1, "account-change test never reached the terminal read")
    let changedEntry = DBXMetadata()
    changedEntry.mutate = { key, count, value in
        if key == "metadata:10:/Projects/Proof.txt" && count > 1 { value["id"] = "id:replacement-file" }
    }
    rejects { _ = try terminal(changedEntry, "Projects/Proof.txt") }
    var absentReads = 0
    rejects {
        _ = try DropboxStorageResolver.resolveEntry(configurationIdentity: "owned-binding", section: ["type": "dropbox"], root: "Projects/New.txt", read: { resource, body, namespace in
            let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            if resource == "files/get_metadata", object?["path"] as? String == "/Projects/New.txt" {
                absentReads += 1
                if absentReads == 1 { throw DropboxStorageResolver.LookupMissing.notFound }
                return try JSONSerialization.data(withJSONObject: [".tag": "file", "id": "id:arrived", "name": "New.txt", "path_lower": "/projects/new.txt", "is_downloadable": true])
            }
            return try DBXMetadata().read(resource, body, namespace)
        })
    }
    let denied = DBXMetadata()
    rejects {
        _ = try DropboxStorageResolver.resolveEntry(configurationIdentity: "owned-binding", section: ["type": "dropbox"], root: "Projects/New.txt", read: { resource, body, namespace in
            let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            if object?["path"] as? String == "/Projects/New.txt" { throw CloudConnection.failure("cloud_request_failed") }
            return try denied.read(resource, body, namespace)
        })
    }
    require(absentReads == 2, "Dropbox apparent absence was not rechecked")
    print("PASS Dropbox terminal missing/nonfolder parent, symlink/export/deleted leaf, switched path/ID and replaced parent/file refuse")
    func row(_ name: String, _ id: String, folder: Bool) -> [String: Any] {
        ["Name": name, "Path": name, "ID": id, "IsDir": folder, "Size": folder ? -1 : 12, "ModTime": "2026-10-30T00:00:00Z"]
    }
    let parentData = try JSONSerialization.data(withJSONObject: row("Projects", "id:projects", folder: true))
    let listingData = try JSONSerialization.data(withJSONObject: [row("Proof.txt", "id:proof", folder: false)])
    try DropboxEntryBackendProof.validate(file, path: "Projects/Proof.txt", parent: parentData, listing: listingData)
    rejects { try DropboxEntryBackendProof.validate(file, path: "Projects/Proof.txt", parent: parentData,
        listing: JSONSerialization.data(withJSONObject: [row("Proof.txt", "id:wrong", folder: false)])) }
    rejects { try DropboxEntryBackendProof.validate(absent, path: "Projects/New.txt", parent: parentData,
        listing: JSONSerialization.data(withJSONObject: [row("new.txt", "id:new", folder: false)])) }
    print("PASS Dropbox backend terminal proof cross-checks exact canonical file ID/kind and rejects mismatched IDs or case-colliding apparent absence")
    let personal = DBXMetadata(), normal = try resolve(personal)
    require(normal.namespace == DropboxStorageResolver.namespace("10") && normal.components.isEmpty, "Dropbox home namespace incorrect")
    let root = try normal.scopes(relative: "Shared/Sub/Proof.txt")
    let direct = try resolve(DBXMetadata(), extra: ["root_namespace": "30"])
    let directScopes = try direct.scopes(relative: "Sub/Proof.txt")
    require(dbxKeys(root) == dbxKeys(directScopes), "Direct/shared mount aliases diverged")
    let nested = try normal.scopes(relative: "Shared/Nested/Proof.txt")
    require(nested.count == 3, "Nested sharing scope omitted")
    let sibling = try normal.scopes(relative: "Projects/Proof.txt")
    require(sibling.count == 1, "Unrelated sibling was serialized against a share")
    print("PASS Dropbox personal, direct namespace and nested mounted aliases share physical scopes without blocking unrelated folders")

    let team = DBXMetadata(); team.team = true
    let member = try resolve(team), explicitHome = try resolve(team, extra: ["root_namespace": "10"])
    require(member.namespace == DropboxStorageResolver.namespace("10") && member.components.isEmpty && member == explicitHome, "Team member/home mapping incorrect")
    let teamRoot = try resolve(team, extra: ["root_namespace": "20"])
    let teamFile = try teamRoot.scopes(relative: "Member/Shared/Sub/Proof.txt")
    let memberFile = try member.scopes(relative: "Shared/Sub/Proof.txt")
    let teamShare = try resolve(team, extra: ["root_namespace": "30"])
    let sharedFile = try teamShare.scopes(relative: "Sub/Proof.txt")
    require(dbxKeys(teamFile) == dbxKeys(memberFile) && dbxKeys(memberFile) == dbxKeys(sharedFile), "Team root/home/shared namespace aliases do not converge")
    print("PASS Dropbox team root, member home and explicit shared namespace converge through verified root info and mount metadata")

    let dual = DBXMetadata(); dual.team = true; dual.dualTeamView = true
    let dualHome = try resolve(dual), dualTeam = try resolve(dual, extra: ["root_namespace": "20"])
    let dualDirect = try resolve(dual, extra: ["root_namespace": "30"])
    let namespace30 = DropboxStorageResolver.namespace("30")
    for scopes in [try dualHome.scopes(relative: "Personal-Alias/Sub/Proof.txt"),
                   try dualTeam.scopes(relative: "Team-Project/Sub/Proof.txt"),
                   try dualTeam.scopes(relative: "Member/Personal-Alias/Sub/Proof.txt"),
                   try dualDirect.scopes(relative: "Sub/Proof.txt")] {
        require(scopes.contains(.init(namespace: namespace30, components: ["Sub", "Proof.txt"])), "Team view alias lost physical shared namespace")
    }
    let dualSibling = try dualTeam.scopes(relative: "Independent/Proof.txt")
    require(!dualSibling.contains { $0.namespace == namespace30 }, "Independent team sibling reserved shared namespace")
    print("PASS Dropbox different team-root and personal mount paths retain the same physical namespace; independent siblings stay separate")

    let within = try resolve(team, root: "sUb", extra: ["root_namespace": "30"])
    let throughHome = try resolve(team, root: "Shared/Sub")
    let withinScopes = try within.scopes(relative: "Proof.txt"), homeScopes = try throughHome.scopes(relative: "Proof.txt")
    require(dbxKeys(withinScopes) == dbxKeys(homeScopes), "Configured subfolder aliases diverged")
    let withoutIDs = DBXMetadata(); withoutIDs.omitFolderID = true
    let oldCatalog = try resolve(withoutIDs)
    let oldScopes = try oldCatalog.scopes(relative: "Shared/Sub/Proof.txt")
    require(dbxKeys(oldScopes) == dbxKeys(root), "Legacy catalog without object ID not verified correctly")
    print("PASS Dropbox configured subfolder/case aliases and older sharing catalogs resolve through verified object metadata")

    for extra in [["shared_files": "true"], ["shared_folders": "true"], ["impersonate": "owned@example.invalid"],
                  ["impersonate_admin": "dbmid:OWNED"], ["encoding": "Slash"], ["root_namespace": "10\r\nheader"]] {
        let f = DBXMetadata(); rejects { _ = try resolve(f, extra: extra) }
        require(f.trace.isEmpty, "Unsafe projection/impersonation reached Dropbox API")
    }
    let capability = DBXMetadata(); capability.capabilityDenied = true
    rejects { _ = try resolve(capability) }
    require(!capability.trace.contains { $0.0.hasPrefix("files/") }, "Failed full-Dropbox capability still queried files")
    let unmounted = DBXMetadata(); unmounted.unmounted = true
    let unmountedRoot = try resolve(unmounted, extra: ["root_namespace": "30"])
    let unmountedScopes = try unmountedRoot.scopes(relative: "Nested/Proof.txt")
    require(unmountedScopes.count == 2 && unmountedScopes.contains(.init(namespace: DropboxStorageResolver.namespace("40"), components: ["Proof.txt"])), "Accessible unmounted namespace lost nested scope")
    rejects { _ = try resolve(DBXMetadata(), extra: ["root_namespace": "999"]) }
    print("PASS Dropbox accessible unmounted namespaces retain nested claims; unsafe projections, impersonation, invalid namespaces and absent capability refuse")

    for mutation in ["account", "root", "catalog", "folder", "sharing", "path"] {
        let f = DBXMetadata()
        f.mutate = { key, count, value in
            switch mutation {
            case "account": if key == "account" && count == 2 { value["account_id"] = "dbid:OTHER" }
            case "root": if key == "account" && count == 2 { value["root_info"] = [".tag": "user", "root_namespace_id": "99", "home_namespace_id": "99"] }
            case "catalog": if key == "catalog" && count == 2 { value["entries"] = [] }
            case "folder": if key == "metadata:10:id:shared" && count == 2 { value["id"] = "id:replacement" }
            case "sharing": if key == "metadata:10:id:shared" && count == 2 { value["sharing_info"] = ["shared_folder_id": "99"] }
            default: if key == "metadata:10:id:shared" && count == 2 { value["path_lower"] = "/changed" }
            }
        }
        rejects { _ = try resolve(f) }
    }
    let remounted = DBXMetadata(); remounted.unmounted = true
    remounted.mutate = { key, count, _ in if key == "account" && count == 2 { remounted.unmounted = false } }
    rejects { _ = try resolve(remounted, extra: ["root_namespace": "30"]) }
    print("PASS Dropbox account/root/catalog/folder/path/shared-namespace changes during resolution refuse")

    let duplicate = DBXMetadata()
    duplicate.pages = [["entries": [["shared_folder_id": "30"], ["shared_folder_id": "30"]]]]
    rejects { _ = try resolve(duplicate) }
    let loop = DBXMetadata(); loop.pages = [["entries": [], "cursor": "0"]]
    rejects { _ = try resolve(loop) }
    let pages = DBXMetadata(); pages.pages = [["entries": [], "cursor": "1"], ["entries": []]]
    _ = try resolve(pages)
    let tooMany = DBXMetadata(); tooMany.pages = [["entries": (0...1000).map { ["shared_folder_id": String(1000 + $0)] }]]
    rejects { _ = try resolve(tooMany) }
    var checks = 0
    rejects { _ = try DropboxStorageResolver.resolve(configurationIdentity: "pin", section: ["type": "dropbox"], root: "", read: DBXMetadata().read, check: { checks += 1; if checks == 2 { throw CancellationError() } }) }
    rejects { _ = try DropboxStorageResolver.resolve(configurationIdentity: "pin", section: ["type": "dropbox"], root: "", read: { _, _, _ in Data(repeating: 0, count: 1024 * 1024 + 1) }) }
    print("PASS Dropbox pagination completes, repeats/duplicates/limits refuse and cancellation/response bounds are preserved")

    let rpc = CloudStorageMetadataHTTP(provider: .dropbox); defer { rpc.close() }
    for resource in ["files/delete_v2", "files/move_v2", "sharing/create_shared_link_with_settings", "sharing/mount_folder", "https://evil.invalid/"] {
        rejects { _ = try rpc.readDropbox(token: "OWNED_TOKEN", resource: resource, body: Data("{}".utf8), namespace: nil, check: {}) }
    }
    rejects { _ = try rpc.get(token: "OWNED_TOKEN", resource: "files", query: [], check: {}) }
    rejects { _ = try rpc.readDropbox(token: "OWNED_TOKEN", resource: "files/list_folder", body: Data(#"{"path":"","recursive":true,"limit":1,"include_deleted":false}"#.utf8), namespace: "10", check: {}) }
    rejects { _ = try rpc.readDropbox(token: "OWNED_TOKEN", resource: "files/get_metadata", body: Data(#"{"path":"/x","include_deleted":false}"#.utf8), namespace: "10\r\nheader", check: {}) }
    print("PASS Dropbox RPC permits only fixed read endpoints and bounded root probe; mutation/endpoint/header injection refuses without network")

    let owned = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("OpenCommander-DropboxStorage-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: owned) }
    let config = owned.appendingPathComponent("rclone.conf")
    let text = "[fixture]\ntype = dropbox\ntoken = {\"access_token\":\"OWNED_DROPBOX_TOKEN\"}\n"
    try Data(text.utf8).write(to: config); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
    let profile = CloudConnection(name: "Owned Dropbox lease", kind: "dropbox", remote: "fixture", configPath: config.path)
    var identity = ""
    do {
        let lease = try CloudConfigurationLease(profile, root: owned.appendingPathComponent("Pins"))
        identity = lease.identity; try lease.validateStorageConfiguration()
        try Data(text.replacingOccurrences(of: "OWNED_DROPBOX_TOKEN", with: "OWNED_ROTATED_DROPBOX_TOKEN").utf8).write(to: URL(fileURLWithPath: lease.profile.configPath))
        let f = DBXMetadata()
        let value = try lease.storageRoot(get: { _, _, _ in fatalError("Dropbox token entered GET provider transport") }, readDropbox: { token, resource, body, namespace in
            require(token == "OWNED_ROTATED_DROPBOX_TOKEN", "Private rotated Dropbox token not used")
            return try f.read(resource, body, namespace)
        })
        let terminal = try lease.storageRoot(entryPath: "Projects/Proof.txt", get: { _, _, _ in fatalError("Dropbox terminal entered GET transport") }, readDropbox: { token, resource, body, namespace in
            require(token == "OWNED_ROTATED_DROPBOX_TOKEN", "Dropbox terminal leaked or changed its private refreshed token")
            return try f.read(resource, body, namespace)
        })
        require(terminal.entryProviderID == "id:proof" && terminal.entryParentProviderID == "id:projects" && terminal.configurationIdentity == identity,
            "Dropbox private lease failed to compose/preserve terminal identity")
        let encoded = String(data: try JSONEncoder().encode(value), encoding: .utf8)!
        require(!encoded.contains("OWNED_ROTATED") && !encoded.contains(config.path) && !encoded.contains("dbid:"), "Private Dropbox state leaked into proof")
        try lease.commit()
    }
    do {
        let lease = try CloudConfigurationLease(profile, root: owned.appendingPathComponent("Pins"))
        require(lease.identity == identity, "Dropbox refresh changed persistent account pin")
        let rotated = text.replacingOccurrences(of: "OWNED_DROPBOX_TOKEN", with: "OWNED_FAILURE_ROTATED_TOKEN")
        try Data(rotated.utf8).write(to: URL(fileURLWithPath: lease.profile.configPath))
        rejects {
            _ = try lease.storageRoot(get: { _, _, _ in fatalError("Dropbox entered GET transport") }, readDropbox: { _, _, _, _ in throw CloudConnection.failure("cloud_request_failed") })
        }
        // Same bridge failure-finalization contract: a metadata failure does
        // not discard a legitimate refresh already performed by the backend.
        try lease.commit()
    }
    let rebound = text.replacingOccurrences(of: "OWNED_DROPBOX_TOKEN", with: "OWNED_OTHER_ACCOUNT_TOKEN")
    do {
        let lease = try CloudConfigurationLease(profile, root: owned.appendingPathComponent("Pins"))
        require(lease.identity == identity, "Metadata failure invalidated saved account pin")
        let bytes = try Data(contentsOf: URL(fileURLWithPath: lease.profile.configPath))
        require(String(decoding: bytes, as: UTF8.self).contains("OWNED_FAILURE_ROTATED_TOKEN"), "Refresh discarded after metadata failure")
        try lease.validateShare(path: "Projects/Proof.txt", confirmedIdentity: identity)
        rejects { try lease.validateShare(path: "Projects/Proof.txt", confirmedIdentity: nil) }
        try Data(rebound.utf8).write(to: config)
        rejects { try lease.validateShare(path: "Projects/Proof.txt", confirmedIdentity: identity) }
    }
    let pins = owned.appendingPathComponent("Pins")
    let preview = try CloudConfigurationLease.previewRebind(profile, root: pins)
    let newIdentity = try CloudConfigurationLease.confirmRebind(profile, preview: preview, root: pins)
    require(newIdentity != identity, "Fixture rebind did not change the account identity")
    do {
        let lease = try CloudConfigurationLease(profile, root: pins)
        rejects { try lease.validateShare(path: "Projects/Proof.txt", confirmedIdentity: identity) }
        try lease.validateShare(path: "Projects/Proof.txt", confirmedIdentity: newIdentity)
    }
    print("PASS Dropbox account rebind between confirmation and native command preparation refuses the stale share")
    let unsafe = text + "shared_folders = true\n"
    let unsafeConfig = owned.appendingPathComponent("unsafe.conf")
    try Data(unsafe.utf8).write(to: unsafeConfig); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unsafeConfig.path)
    var unsafeProfile = profile; unsafeProfile.configPath = unsafeConfig.path
    do {
        let lease = try CloudConfigurationLease(unsafeProfile, root: owned.appendingPathComponent("UnsafePins"))
        rejects { try lease.validateStorageConfiguration() }
    }
    print("PASS Dropbox private lease separates provider credentials, preserves rotated login/pin and preflight refuses automatic-mount configuration")
}
