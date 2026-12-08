import Foundation

private func graphNode(_ id: String, _ name: String, parent: String? = nil, drive: String = "b!OwnedDrive_42", root: Bool = false) -> [String: Any] {
    var reference: [String: Any] = ["driveId": drive]
    if let parent { reference["id"] = parent }
    var value: [String: Any] = ["id": id, "name": name, "folder": [:], "parentReference": reference]
    if root { value["root"] = [:] }
    return value
}
private final class GraphMetadata {
    var nodes = ["home": graphNode("home", "root", root: true),
                 "a!1": graphNode("a!1", "Projects", parent: "home"),
                 "b!2": graphNode("b!2", "Reports", parent: "a!1"),
                 "c!3": graphNode("c!3", "Other", parent: "home")]
    var reads: [String: Int] = [:]
    var resources: [String] = []
    var onMissing: ((String) -> Void)?
    var mutate: ((String, Int, inout [String: Any]) -> Void)?
    func get(_ resource: String, _ query: [URLQueryItem]) throws -> Data {
        require(CloudStorageMetadataHTTP.validGraphResource(resource), "Resolver generated an unsafe Graph resource")
        require(query.count == 1 && query[0].name == "$select", "Unbounded Graph metadata fields")
        resources.append(resource)
        let parts = resource.removingPercentEncoding!.split(separator: "/").map(String.init)
        var value: [String: Any], key: String
        if parts.count == 2 { value = ["id": parts[1]]; key = "drive" }
        else {
            if parts.count == 3 { key = "home" }
            else if parts.count == 5 {
                let parent = String(parts[3].dropLast()), name = parts[4]
                let candidates = nodes.filter { _, n in
                    (n["parentReference"] as? [String: Any])?["id"] as? String == parent &&
                    OneDriveStorageResolver.nameKey(n["name"] as! String) == OneDriveStorageResolver.nameKey(name)
                }
                if candidates.isEmpty { onMissing?(resource); throw OneDriveStorageResolver.LookupMissing.notFound }
                guard candidates.count == 1, let found = candidates.first else { throw CloudConnection.failure("cloud_invalid_listing") }
                key = found.key
            } else { key = parts[3] }
            guard let node = nodes[key] else { throw CloudConnection.failure("cloud_request_failed") }
            value = node
        }
        reads[key, default: 0] += 1; mutate?(key, reads[key]!, &value)
        return try JSONSerialization.data(withJSONObject: value)
    }
}
func testOneDriveStorage() throws {
    let section = ["type": "onedrive", "drive_id": "b!OwnedDrive_42"]
    func resolve(_ f: GraphMetadata, section: [String: String], root: String = "", identity: String = "owned-binding") throws -> CloudStorageRoot {
        try OneDriveStorageResolver.resolve(configurationIdentity: identity, section: section, root: root, get: f.get)
    }
    let first = try resolve(GraphMetadata(), section: section.merging(["root_folder_id": "b!2"]) { _, n in n })
    let fixture = GraphMetadata()
    let second = try resolve(fixture, section: section.merging(["root_folder_id": "a!1"]) { _, n in n }, root: "reports", identity: "different-profile")
    require(first.namespace == second.namespace && first.components == ["Projects", "Reports"] && first.components == second.components, "OneDrive aliases failed")
    require(fixture.resources.contains { $0.contains("a%211:/reports") }, "Opaque IDs were not percent-encoded")
    let native = try OneDriveStorageResolver.makeRoot(configurationIdentity: "native-login", driveID: "b!OwnedDrive_42", components: [])
    require(native.namespace == first.namespace && native.components.isEmpty, "Native/backend storage identity diverged")
    print("PASS OneDrive root-folder/path/case aliases and native/backend roots share actual drive storage")

    let other = try OneDriveStorageResolver.makeRoot(configurationIdentity: "same-account", driveID: "b!OtherDrive_43", components: [])
    require(other.namespace != first.namespace, "Distinct drives with same item IDs were conflated")
    let sibling = try resolve(GraphMetadata(), section: section.merging(["root_folder_id": "c!3"]) { _, n in n })
    require(sibling.namespace == first.namespace && sibling.components == ["Other"], "OneDrive sibling identity incorrect")
    print("PASS OneDrive drive ID distinguishes drives even when folder/item IDs are identical")

    for bad in [["type": "drive", "drive_id": "x"], ["type": "onedrive"], section.merging(["drive_id": "../x"]) { _, n in n },
                section.merging(["region": "cn"]) { _, n in n }, section.merging(["encoding": "Slash"]) { _, n in n },
                section.merging(["client_credentials": "true"]) { _, n in n }] {
        rejects { _ = try resolve(GraphMetadata(), section: bad) }
    }
    for path in ["../x", "/x", "x//y", "x/", "x\0y"] { rejects { _ = try resolve(GraphMetadata(), section: section, root: path) } }
    print("PASS unsupported OneDrive regions/auth/projections, missing IDs and unsafe paths refuse")

    for change in ["drive", "folder", "parent", "root", "remote", "deleted", "orphan", "cycle"] {
        let f = GraphMetadata()
        switch change {
        case "drive": f.nodes["b!2"]!["parentReference"] = ["driveId": "other", "id": "a!1"]
        case "folder": f.nodes["b!2"]!.removeValue(forKey: "folder")
        case "parent": f.nodes["b!2"]!["parentReference"] = ["driveId": "b!OwnedDrive_42", "id": "missing"]
        case "root": f.nodes["b!2"]!["root"] = [:]
        case "remote": f.nodes["b!2"]!["remoteItem"] = [:]
        case "deleted": f.nodes["b!2"]!["deleted"] = [:]
        case "orphan": f.nodes["b!2"]!["parentReference"] = ["driveId": "b!OwnedDrive_42"]
        default: f.nodes["a!1"]!["parentReference"] = ["driveId": "b!OwnedDrive_42", "id": "b!2"]
        }
        rejects { _ = try resolve(f, section: section.merging(["root_folder_id": "b!2"]) { _, n in n }) }
    }
    print("PASS OneDrive wrong-drive, nonfolder, deleted, remote/shortcut, orphan and cyclic ancestry refuse")

    for change in ["name", "parentReference", "id"] {
        let f = GraphMetadata()
        f.mutate = { id, count, value in
            if id == "b!2" && count == 2 {
                if change == "name" { value[change] = "Changed" }
                else if change == "id" { value[change] = "replacement" }
                else { value[change] = ["driveId": "b!OwnedDrive_42", "id": "c!3"] }
            }
        }
        rejects { _ = try resolve(f, section: section.merging(["root_folder_id": "b!2"]) { _, n in n }) }
    }
    let changedDrive = GraphMetadata()
    changedDrive.mutate = { id, count, value in if id == "drive" && count == 2 { value["id"] = "another-drive" } }
    rejects { _ = try resolve(changedDrive, section: section) }
    print("PASS OneDrive metadata revalidation refuses renamed/reparented/replaced folders and changed drive")

    var checks = 0
    rejects { _ = try OneDriveStorageResolver.resolve(configurationIdentity: "pin", section: section, root: "", get: GraphMetadata().get, check: {
        checks += 1; if checks == 2 { throw CancellationError() }
    }) }
    rejects { _ = try OneDriveStorageResolver.resolve(configurationIdentity: "pin", section: section, root: "", get: { _, _ in Data(repeating: 0, count: 1024 * 1024 + 1) }) }
    rejects { _ = try OneDriveStorageResolver.resolve(configurationIdentity: "pin", section: section, root: "", get: { _, _ in Data("bad-json-SYNTHETIC-SECRET".utf8) }) }
    print("PASS OneDrive cancellation, bounded metadata and malformed provider replies refuse")

    for resource in ["drives/b%21OwnedDrive_42", "drives/b%21OwnedDrive_42/root", "drives/b%21OwnedDrive_42/items/a%211", "drives/b%21OwnedDrive_42/items/a%211:/Report%20A"] {
        require(CloudStorageMetadataHTTP.validGraphResource(resource), "Valid fixed Graph resource refused")
    }
    let http = CloudStorageMetadataHTTP(provider: .oneDrive); defer { http.close() }
    for resource in ["https://evil.invalid/", "files/root", "drives/../root", "drives/x/items/%2E%2E", "drives/x/items/y:/%2Fescape", "drives/x/items/y:/..", "drives/x/items/y?token=secret", "me/drive"] {
        rejects { _ = try http.get(token: "OWNED_SYNTHETIC_TOKEN", resource: resource, query: [.init(name: "$select", value: "id")], check: {}) }
    }
    rejects { _ = try http.get(token: "OWNED_SYNTHETIC_TOKEN", resource: "drives/x", query: [.init(name: "access_token", value: "secret")], check: {}) }
    print("PASS OneDrive fixed Graph API/encoded resource policy refuses endpoint, query and traversal injection without network")

    let owned = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("OpenCommander-OneDriveStorage-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: owned) }
    let config = owned.appendingPathComponent("rclone.conf"), secret = "OWNED_ONEDRIVE_ACCESS_TOKEN"
    let text = "[fixture]\ntype = onedrive\ndrive_id = b!OwnedDrive_42\ndrive_type = personal\nroot_folder_id = b!2\ntoken = {\"access_token\":\"" + secret + "\"}\n"
    try Data(text.utf8).write(to: config)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
    let profile = CloudConnection(name: "Owned OneDrive lease", kind: "onedrive", remote: "fixture", configPath: config.path)
    var identity = ""
    do {
        let lease = try CloudConfigurationLease(profile, root: owned.appendingPathComponent("Pins"))
        identity = lease.identity
        var calls = 0
        rejects { _ = try lease.googleStorageRoot(get: { _, _, _ in calls += 1; return Data() }) }
        require(calls == 0, "OneDrive credential could reach Google resolver")
        let refreshed = text.replacingOccurrences(of: secret, with: "OWNED_REFRESHED_ONEDRIVE_ACCESS")
        try Data(refreshed.utf8).write(to: URL(fileURLWithPath: lease.profile.configPath))
        let f = GraphMetadata()
        let value = try lease.storageRoot(get: { token, resource, query in
            require(token == "OWNED_REFRESHED_ONEDRIVE_ACCESS", "OneDrive resolver did not use private refreshed token")
            return try f.get(resource, query)
        })
        require(value.namespace == first.namespace && value.components == first.components && value.configurationIdentity == identity, "OneDrive lease root incorrect")
        let json = String(data: try JSONEncoder().encode(value), encoding: .utf8)!
        require(!json.contains("OWNED_REFRESHED") && !json.contains(profile.id) && !json.contains(config.path), "Credential/profile leaked into storage proof")
        try lease.commit()
    }
    do {
        let reopened = try CloudConfigurationLease(profile, root: owned.appendingPathComponent("Pins"))
        require(reopened.identity == identity, "OneDrive refresh lost persistent account pin")
    }
    print("PASS OneDrive private lease uses refreshed token without Google handoff or credential output and preserves account across reopen")
}

func testOneDriveEntries() throws {
    let section = ["type": "onedrive", "drive_id": "b!OwnedDrive_42"]
    func fixture() -> GraphMetadata {
        let f = GraphMetadata()
        var file = graphNode("f!4", "Report.txt", parent: "b!2")
        file.removeValue(forKey: "folder"); file["file"] = [:]
        f.nodes["f!4"] = file; return f
    }
    func entry(_ f: GraphMetadata, _ path: String = "Projects/Reports/Report.txt") throws -> CloudStorageRoot {
        try OneDriveStorageResolver.resolve(configurationIdentity: "owned", section: section, root: path, terminalEntry: true, get: f.get)
    }
    let regular = try entry(fixture())
    require(regular.entryExists == true && regular.entryProviderID == "f!4" && regular.entryParentProviderID == "b!2" &&
        regular.entryIsDirectory == false && regular.directoryProviderID == nil && regular.components == ["Projects", "Reports", "Report.txt"], "OneDrive file entry authority incorrect")
    let casing = try entry(fixture(), "projects/reports/REPORT.txt")
    require(casing.components == regular.components && casing.entryProviderID == regular.entryProviderID, "OneDrive case alias changed actual file")
    let absent = try entry(GraphMetadata())
    require(absent.entryExists == false && absent.entryProviderID == nil && absent.entryParentProviderID == "b!2" &&
        absent.components == regular.components && absent.directoryProviderID == nil, "OneDrive absence invented an object ID")
    let directory = try entry(fixture(), "Projects/Reports")
    require(directory.directoryProviderID == "b!2" && directory.entryProviderID == "b!2" && directory.entryParentProviderID == "a!1", "OneDrive folder entry identity missing")
    let configured = try OneDriveStorageResolver.resolve(configurationIdentity: "owned", section: section, root: "Projects/Reports", get: fixture().get)
    require(configured.directoryProviderID == "b!2" && configured.entryExists == nil, "OneDrive configured directory identity missing")
    print("PASS OneDrive file, case alias, actual directory and revalidated absent terminal entry retain canonical drive/parent identities")

    rejects { _ = try entry(GraphMetadata(), "Projects/Missing/Report.txt") }
    let appeared = GraphMetadata()
    appeared.onMissing = { _ in appeared.nodes["f!4"] = fixture().nodes["f!4"] }
    rejects { _ = try entry(appeared) }
    for facet in ["remoteItem", "deleted", "folder"] {
        let f = fixture(); f.nodes["f!4"]![facet] = [:]
        rejects { _ = try entry(f) }
    }
    let nonfolder = fixture(); nonfolder.nodes["b!2"]!.removeValue(forKey: "folder"); nonfolder.nodes["b!2"]!["file"] = [:]
    rejects { _ = try entry(nonfolder) }
    let changed = fixture()
    changed.mutate = { id, count, value in if id == "f!4" && count >= 2 { value["name"] = "Changed.txt" } }
    rejects { _ = try entry(changed) }
    let wrongDrive = fixture(); wrongDrive.nodes["f!4"]!["parentReference"] = ["driveId": "other", "id": "b!2"]
    rejects { _ = try entry(wrongDrive) }
    print("PASS OneDrive missing ancestor, appeared target, changed file, ambiguous file/folder kind, remote/deleted item and wrong-drive entry refuse")

    let replaced = fixture(); replaced.nodes["b!2"]!["name"] = "Old reports"
    replaced.nodes["replacement"] = graphNode("replacement", "Reports", parent: "a!1")
    replaced.nodes["f!4"]!["parentReference"] = ["driveId": "b!OwnedDrive_42", "id": "replacement"]
    let replacement = try entry(replaced)
    require(replacement.components == regular.components && replacement.namespace == regular.namespace && replacement.entryParentProviderID != regular.entryParentProviderID,
        "OneDrive same-name replacement concealed actual directory change")
    var forged = absent; forged.directoryProviderID = "b!2"; rejects { try forged.validate() }
    forged = regular; forged.entryParentProviderID = "bad#foreign"; rejects { try forged.validate() }
    print("PASS OneDrive equal-path replaced parent changes authority; absent/file entries cannot forge directory IDs")

    func backend(_ name: String, _ id: String, directory: Bool = false) -> [String: Any] {
        ["Name": name, "Path": name, "Size": 4, "IsDir": directory, "ID": id]
    }
    let parent = try JSONSerialization.data(withJSONObject: backend("Reports", "b!OwnedDrive_42#b!2", directory: true))
    let listing = try JSONSerialization.data(withJSONObject: [backend("Report.txt", "b!OwnedDrive_42#f!4")])
    try OneDriveEntryBackendProof.validate(regular, path: "Projects/Reports/Report.txt", parent: parent, listing: listing)
    try OneDriveEntryBackendProof.validate(casing, path: "projects/reports/REPORT.txt", parent: parent, listing: listing)
    try OneDriveEntryBackendProof.validate(absent, path: "Projects/Reports/Report.txt", parent: parent, listing: Data("[]".utf8))
    rejects { try OneDriveEntryBackendProof.validate(absent, path: "Projects/Reports/Report.txt", parent: parent, listing: listing) }
    for id in ["other#f!4", "f!4", "#f!4", "b!OwnedDrive_42#wrong", "b!OwnedDrive_42#f!4#extra"] {
        let bad = try JSONSerialization.data(withJSONObject: [backend("Report.txt", id)])
        rejects { try OneDriveEntryBackendProof.validate(regular, path: "Projects/Reports/Report.txt", parent: parent, listing: bad) }
    }
    let wrongParent = try JSONSerialization.data(withJSONObject: backend("Reports", "other#b!2", directory: true))
    rejects { try OneDriveEntryBackendProof.validate(regular, path: "Projects/Reports/Report.txt", parent: wrongParent, listing: listing) }
    let duplicate = try JSONSerialization.data(withJSONObject: [backend("Report.txt", "b!OwnedDrive_42#f!4"),backend("REPORT.txt", "b!OwnedDrive_42#another")])
    rejects { try OneDriveEntryBackendProof.validate(regular, path: "Projects/Reports/Report.txt", parent: parent, listing: duplicate) }
    print("PASS OneDrive backend proof verifies normalized drive#item IDs, actual parent, canonical name and kind; raw/foreign IDs, apparent absence and duplicates refuse")

    let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-OneDriveEntry-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let config = root.appendingPathComponent("owned.conf")
    try Data("[owned]\ntype = onedrive\ndrive_id = b!OwnedDrive_42\ndrive_type = personal\ntoken = {\"access_token\":\"OWNED_GRAPH_ENTRY_TOKEN\"}\n".utf8).write(to: config)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
    let profile = CloudConnection(name: "Owned Graph entry", kind: "onedrive", remote: "owned", root: "Projects/Reports", configPath: config.path)
    let lease = try CloudConfigurationLease(profile, root: root.appendingPathComponent("Pins"))
    let f = fixture()
    let proof = try lease.storageRoot(entryPath: "Report.txt", get: { token, resource, query in
        require(token == "OWNED_GRAPH_ENTRY_TOKEN", "Graph entry proof changed credential recipient")
        return try f.get(resource, query)
    })
    require(proof.components == regular.components && proof.entryProviderID == "f!4" && proof.configurationIdentity == lease.identity,
        "Configured prefix or pinned identity lost in OneDrive entry proof")
    var calls = 0
    rejects { _ = try lease.storageRoot(entryPath: "../escape", get: { _, _, _ in calls += 1; return Data() }) }
    require(calls == 0, "Unsafe Graph path reached metadata")
    print("PASS OneDrive private lease composes configured root and terminal entry without credentials in proof; unsafe paths refuse before transport")
}

private final class GraphLookupFixture: URLProtocol {
    static var status = 404, payload = #"{"error":{"code":"itemNotFound"}}"#
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        require(request.url?.host == "graph.microsoft.com" && request.httpMethod == "GET", "Graph lookup escaped read-only fixed API")
        require(request.value(forHTTPHeaderField: "Authorization") == "Bearer OWNED_GRAPH_LOOKUP", "Graph lookup changed token recipient")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.payload.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
func testGraphLookupTransport() throws {
    let http = CloudStorageMetadataHTTP(provider: .oneDrive); http.testProtocolClasses = [GraphLookupFixture.self]
    defer { http.close() }
    let path = "drives/b%21OwnedDrive/items/parent:/New.txt"
    func request(_ resource: String) throws -> Data {
        try http.get(token: "OWNED_GRAPH_LOOKUP", resource: resource, query: [.init(name: "$select", value: "id,name,folder,file,parentReference")], check: {})
    }
    do { _ = try request(path); fatalError("Typed absent Graph child was accepted as existing") }
    catch OneDriveStorageResolver.LookupMissing.notFound { }
    for (status, payload, resource) in [
        (403, #"{"error":{"code":"itemNotFound"}}"#, path),
        (401, #"{"error":{"code":"itemNotFound"}}"#, path),
        (404, #"{"error":{"code":"accessDenied"}}"#, path),
        (404, "not-json", path),
        (500, #"{"error":{"code":"itemNotFound"}}"#, path),
        (404, #"{"error":{"code":"itemNotFound"}}"#, "drives/b%21OwnedDrive"),
        (404, #"{"error":{"code":"itemNotFound"}}"#, "drives/b%21OwnedDrive/root"),
        (404, #"{"error":{"code":"itemNotFound"}}"#, "drives/b%21OwnedDrive/items/parent")
    ] {
        GraphLookupFixture.status = status; GraphLookupFixture.payload = payload
        do { _ = try request(resource); fatalError("Failed Graph reply accepted") }
        catch is OneDriveStorageResolver.LookupMissing { fatalError("Denied/unknown/drive/root/item-ID failure became terminal absence") }
        catch { }
    }
    print("PASS actual Graph metadata URLSession maps only typed404 child lookup to absence; denied/auth/server/malformed and drive/root/ID failures refuse")
}

private final class GraphShareFixture: URLProtocol {
    static let metadata = GraphMetadata()
    static var writes: [String] = []
    static var status = 201
    static var payload = #"{"id":"owned-permission","link":{"type":"view","scope":"anonymous","webUrl":"https://1drv.ms/u/synthetic"}}"#

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        require(url.host == "graph.microsoft.com" && url.path.hasPrefix("/v1.0/"), "Graph sharing escaped fixed API")
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let resource = String(parts.percentEncodedPath.dropFirst("/v1.0/".count))
        let status: Int, data: Data
        if request.httpMethod == "POST" {
            Self.writes.append(resource)
            let json = try! JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
            require(Set(json.keys) == ["type", "scope", "retainInheritedPermissions"] &&
                    json["type"] as? String == "view" && json["scope"] as? String == "anonymous" &&
                    json["retainInheritedPermissions"] as? Bool == true, "Graph share changed requested permissions")
            status = Self.status
            data = Data(Self.payload.utf8)
        } else {
            require(request.httpMethod == "GET", "Unexpected Graph sharing method")
            status = 200
            data = try! Self.metadata.get(resource, parts.queryItems ?? [])
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func testGraphShareIdentity(state: URL) throws {
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let path = state.appendingPathComponent("graph.conf")
    let config = "[fixture]\ntype = onedrive\ndrive_type = personal\ndrive_id = b!OwnedDrive_42\ntoken = {\"access_token\":\"OWNED_GRAPH_SHARE\"}\n"
    try Data(config.utf8).write(to: path)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    let profile = CloudConnection(name: "Owned Graph", kind: "onedrive", remote: "fixture", root: "Projects", configPath: path.path)
    let lease = try CloudConfigurationLease(profile, root: state.appendingPathComponent("Pins"))
    let http = CloudStorageMetadataHTTP(provider: .oneDrive)
    http.testProtocolClasses = [GraphShareFixture.self]
    defer { http.close() }
    let target = CloudShareTarget(configurationIdentity: lease.identity, objectID: "b!2", isDirectory: true)
    var launches = 0
    func createShare(_ beforePost: () -> Void = {}) throws -> URL {
        try lease.createShare(path: "Reports", target: target, http: http, check: {}, didLaunch: {
            launches += 1; beforePost()
        })
    }
    let fixture = GraphShareFixture.metadata
    fixture.nodes["replacement"] = graphNode("replacement", "Replacement", parent: "a!1")
    let link = try createShare {
        fixture.nodes["b!2"]?["name"] = "Renamed"
        fixture.nodes["replacement"]?["name"] = "Reports"
    }
    require(link.host == "1drv.ms" && launches == 1, "Graph 201 receipt did not complete")
    rejects { _ = try createShare() }
    require(launches == 1, "Graph replacement visible at preflight was allowed to publish")
    fixture.nodes["b!2"]?["name"] = "Reports"
    fixture.nodes["replacement"]?["name"] = "Replacement"
    GraphShareFixture.status = 200
    let existing = try createShare()
    require(existing == link, "Existing exact Graph view link was refused")
    GraphShareFixture.status = 403
    do { _ = try createShare(); fatalError("Graph policy denial returned a link") }
    catch { require(error.localizedDescription == "cloud_share_permission_denied", "Graph policy denial lost its reason") }
    GraphShareFixture.status = 503
    rejects { _ = try createShare() }
    require(launches == 4 && GraphShareFixture.writes == Array(repeating: "drives/b%21OwnedDrive_42/items/b%212/createLink", count: 4),
            "Graph request lost its pinned drive/item ID or replayed after failure")
    print("PASS rclone-backed OneDrive shares by exact drive and item ID, preserves inherited permissions, accepts 200/201 and never resubmits a failed write")
}
