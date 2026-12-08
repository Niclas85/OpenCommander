import Foundation

private final class GoogleShareFixture: URLProtocol {
    static var metadata = Metadata()
    static var posted: [String] = []
    static var receipt = #"{"id":"anyoneWithLink","type":"anyone","role":"reader","allowFileDiscovery":false}"#
    static var status = 200
    static var replaceBeforeWrite = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        require(url.host == "www.googleapis.com" && url.path.hasPrefix("/drive/v3/"), "Share escaped its provider")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []
        let status: Int, response: Data
        if request.httpMethod == "POST" {
            Self.posted.append(url.path)
            require(request.value(forHTTPHeaderField: "X-Goog-Drive-Resource-Keys") == "payload/0-Resource_key",
                    "Permission request lost the resource key")
            require(query.contains(.init(name: "supportsAllDrives", value: "true")), "Share did not support shared drives")
            let json = try! JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
            require(Set(json.keys) == ["type", "role", "allowFileDiscovery"] &&
                    json["type"] as? String == "anyone" && json["role"] as? String == "reader" &&
                    json["allowFileDiscovery"] as? Bool == false, "Share changed access scope")
            status = Self.status
            response = Data(Self.receipt.utf8)
        } else {
            require(request.httpMethod == "GET", "Unexpected Drive mutation")
            status = 200
            response = try! Self.metadata.get(String(url.path.dropFirst("/drive/v3/".count)), query)
            if Self.replaceBeforeWrite && query.contains(where: { $0.value?.contains("resourceKey") == true }) {
                Self.metadata.nodes["payload"]?["name"] = "Renamed.txt"
                Self.metadata.childIDs["b"] = ["replacement"]
            }
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func testGoogleShareIdentity(profile: CloudConnection, state: URL) throws {
    let lease = try CloudConfigurationLease(profile, root: state)
    let metadata = Metadata()
    metadata.nodes["payload"] = node("payload", "Proof.txt", parent: "b")
    metadata.nodes["payload"]?["mimeType"] = "text/plain"
    metadata.nodes["payload"]?["resourceKey"] = "0-Resource_key"
    metadata.nodes["replacement"] = node("replacement", "Proof.txt", parent: "b")
    metadata.nodes["replacement"]?["mimeType"] = "text/plain"
    metadata.childIDs["b"] = ["replacement"]
    GoogleShareFixture.metadata = metadata
    let http = GoogleDriveMetadataHTTP()
    defer { http.close() }
    http.testProtocolClasses = [GoogleShareFixture.self]
    let target = CloudShareTarget(configurationIdentity: lease.identity, objectID: "payload", isDirectory: false)
    var launches = 0
    func share(_ target: CloudShareTarget, path: String = "Proof.txt", check: @escaping () throws -> Void = {}) throws -> URL {
        try lease.createShare(path: path, target: target, http: http, check: check, didLaunch: { launches += 1 })
    }
    rejects { _ = try share(.init(configurationIdentity: "stale", objectID: "payload", isDirectory: false)) }
    rejects { _ = try share(.init(configurationIdentity: lease.identity, objectID: "../replacement", isDirectory: false)) }
    rejects { _ = try share(target, path: "") }
    rejects { _ = try share(target) }
    require(launches == 0 && GoogleShareFixture.posted.isEmpty, "Rejected selections sent a permission mutation")

    metadata.childIDs["b"] = ["payload"]
    rejects { _ = try share(target, check: { throw CancellationError() }) }
    require(launches == 0, "Cancelled preflight created a permission")
    GoogleShareFixture.replaceBeforeWrite = true
    let link = try share(target)
    require(link.absoluteString == "https://drive.google.com/open?id=payload&resourcekey=0-Resource_key",
            "Link lost the selected ID or resource key")
    require(metadata.childIDs["b"] == ["replacement"] &&
            GoogleShareFixture.posted == ["/drive/v3/files/payload/permissions"] && launches == 1,
            "Replacement at the selected path silently redirected the permission")

    GoogleShareFixture.replaceBeforeWrite = false
    metadata.nodes["payload"]?["name"] = "Proof.txt"
    metadata.childIDs["b"] = ["payload"]
    GoogleShareFixture.receipt = #"{"id":"anyoneWithLink","type":"anyone","role":"writer","allowFileDiscovery":false}"#
    rejects { _ = try share(target) }
    GoogleShareFixture.status = 503
    rejects { _ = try share(target) }
    require(launches == 3 && GoogleShareFixture.posted == Array(repeating: "/drive/v3/files/payload/permissions", count: 3),
            "Unexpected or transient permission response retried or switched objects")
    print("PASS Google public link is bound to the confirmed ID across same-name replacement and uses a single reader-only permission POST")
}

func testGoogleEntries() throws {
    func fixture(file: Bool = true) -> Metadata {
        let f = Metadata()
        var value = node("payload", "Proof.txt", parent: "b")
        if file { value["mimeType"] = "text/plain" }
        f.nodes["payload"] = value; f.childIDs["b"] = ["payload"]
        return f
    }
    func entry(_ f: Metadata, _ path: String = "Reports/Proof.txt") throws -> CloudStorageRoot {
        try GoogleDriveStorageResolver.resolve(configurationIdentity: "owned-entry", section: ["type": "drive", "root_folder_id": "a"], root: path, terminalEntry: true, get: f.get)
    }
    let regular = try entry(fixture()), directory = try entry(fixture(file: false))
    require(regular.components == directory.components && regular.components == ["Projects", "Reports", "Proof.txt"] && regular.entryIsDirectory == false && directory.entryIsDirectory == true, "Existing file/folder target did not resolve actual ancestry/type")
    rejects { _ = try GoogleDriveStorageResolver.resolve(configurationIdentity: "owned-entry", section: ["type": "drive", "root_folder_id": "a"], root: "Reports/Proof.txt", get: fixture().get) }
    let missing = fixture(); missing.childIDs["b"] = []
    let absent = try entry(missing)
    let absentScopes = try absent.scopes(relative: ""), regularScopes = try regular.scopes(relative: "")
    require(absentScopes == regularScopes && absent.entryExists == false && regular.entryExists == true, "Absent final name changed physical path identity or lost existence metadata")
    let lookups = missing.queries.filter { $0.contains { $0.name == "q" && $0.value?.hasPrefix("'b' in parents") == true } }
    require(lookups.count == 2 && lookups.allSatisfy { $0.contains { $0.name == "q" && $0.value?.contains("name = 'Proof.txt'") == true } }, "Absent final name not revalidated by bounded exact-name lookup")
    require(directory.directoryProviderID == "payload" && regular.directoryProviderID == nil && absent.directoryProviderID == nil && regular.entryParentProviderID == "b", "Directory or leaf-parent authority was conflated with the target's own identity")
    let recreated = fixture()
    recreated.nodes["replacement-b"] = node("replacement-b", "Reports", parent: "a")
    recreated.childIDs["a"] = ["replacement-b"]
    recreated.nodes["payload"]?["parents"] = ["replacement-b"]
    recreated.childIDs["replacement-b"] = ["payload"]
    let changedParent = try entry(recreated)
    require(changedParent.components == regular.components && changedParent.namespace == regular.namespace && changedParent.entryParentProviderID != regular.entryParentProviderID,
            "Equal names hid a replaced actual parent directory")
    let replacementRoot = try GoogleDriveStorageResolver.resolve(configurationIdentity: "owned-entry", section: ["type": "drive", "root_folder_id": "a"], root: "Reports", get: recreated.get)
    require(replacementRoot.directoryProviderID == "replacement-b", "Configured directory root ID was not retained")
    var forged = regular; forged.directoryProviderID = "payload"
    rejects { try forged.validate() }
    var absentDirectory = absent; absentDirectory.directoryProviderID = "b"
    rejects { try absentDirectory.validate() }
    print("PASS Google equal-name directory replacement changes parent/configured-root authority; files and absent leaves cannot claim directory IDs")
    print("PASS Google entry resolves actual file/folder ancestry and revalidated absent final names without inventing an object ID; folder-root resolver remains strict")

    let missingParent = fixture(); missingParent.childIDs["a"] = []
    rejects { _ = try entry(missingParent) }
    for flag in ["incompleteSearch", "nextPageToken"] {
        let f = fixture(); f.childIDs["b"] = []
        f.listMutation = { value in
            if (value["files"] as? [[String: Any]])?.isEmpty == true { value[flag] = flag == "incompleteSearch" ? true : "more" }
        }
        rejects { _ = try entry(f) }
    }
    let duplicate = fixture(); duplicate.childIDs["b"] = ["payload", "payload"]
    rejects { _ = try entry(duplicate) }
    let appeared = fixture(); appeared.childIDs["b"] = []
    appeared.mutateRead = { id, count, _ in if id == "home" && count == 2 { appeared.childIDs["b"] = ["payload"] } }
    rejects { _ = try entry(appeared) }
    print("PASS Google missing ancestor, ambiguous/incomplete/paginated absence and newly appeared target refuse before admission")

    for field in ["name", "parents", "mimeType", "trashed"] {
        let f = fixture()
        f.mutateRead = { id, _, value in
            guard id == "payload" else { return }
            switch field {
            case "name": value[field] = "Changed.txt"
            case "parents": value[field] = ["c"]
            case "mimeType": value[field] = "application/vnd.google-apps.shortcut"
            default: value[field] = true
            }
        }
        rejects { _ = try entry(f) }
    }
    let shortcut = fixture(); shortcut.nodes["payload"]?["mimeType"] = "application/vnd.google-apps.shortcut"
    rejects { _ = try entry(shortcut) }
    let shortcutParent = fixture(); shortcutParent.nodes["b"]?["mimeType"] = "application/vnd.google-apps.shortcut"
    rejects { _ = try entry(shortcutParent) }
    let parentFile = fixture(); parentFile.nodes["b"]?["mimeType"] = "text/plain"
    rejects { _ = try entry(parentFile) }
    for scope in ["drive.appfolder", "drive, drive.appfolder", "https://www.googleapis.com/auth/drive.appfolder", "drive.appfolder drive"] {
        let f = fixture()
        rejects { _ = try GoogleDriveStorageResolver.resolve(configurationIdentity: "owned", section: ["type": "drive", "scope": scope], root: "Proof.txt", terminalEntry: true, get: f.get) }
        require(f.queries.isEmpty, "App-data root projection reached ordinary Drive metadata")
    }
    print("PASS Google changed/deleted target, nonfolder ancestor and unresolved leaf/ancestor shortcuts never authorize an assumed storage path")

    func backend(_ name: String, id: String, directory: Bool = false) -> [String: Any] {
        ["Name": name, "Path": name, "Size": 0, "IsDir": directory, "ID": id]
    }
    let parentBytes = try JSONSerialization.data(withJSONObject: backend("Reports", id: "b", directory: true))
    let listing = try JSONSerialization.data(withJSONObject: [backend("Proof.txt", id: "payload")])
    try GoogleEntryBackendProof.validate(regular, path: "Reports/Proof.txt", parent: parentBytes, listing: listing)
    try GoogleEntryBackendProof.validate(absent, path: "Reports/Proof.txt", parent: parentBytes, listing: Data("[]".utf8))
    rejects { try GoogleEntryBackendProof.validate(absent, path: "Reports/Proof.txt", parent: parentBytes, listing: listing) }
    for wrong in [backend("Proof.txt", id: "other"), backend("Proof.txt", id: "payload", directory: true), backend("proof.TXT", id: "payload")] {
        let data = try JSONSerialization.data(withJSONObject: [wrong])
        rejects { try GoogleEntryBackendProof.validate(regular, path: "Reports/Proof.txt", parent: parentBytes, listing: data) }
    }
    let otherParent = try JSONSerialization.data(withJSONObject: backend("Reports", id: "different-parent", directory: true))
    rejects { try GoogleEntryBackendProof.validate(regular, path: "Reports/Proof.txt", parent: otherParent, listing: listing) }
    let virtualParent = try JSONSerialization.data(withJSONObject: ["Name": "", "Path": "", "Size": -1, "IsDir": true] as [String: Any])
    try GoogleEntryBackendProof.validate(regular, path: "Reports/Proof.txt", parent: virtualParent, listing: listing)
    let unexplainedMissingID = try JSONSerialization.data(withJSONObject: ["Name": "Reports", "Path": "Reports", "Size": -1, "IsDir": true] as [String: Any])
    rejects { try GoogleEntryBackendProof.validate(regular, path: "Reports/Proof.txt", parent: unexplainedMissingID, listing: listing) }
    let duplicateBackend = try JSONSerialization.data(withJSONObject: [backend("Proof.txt", id: "payload"), backend("PROOF.TXT", id: "other")])
    rejects { try GoogleEntryBackendProof.validate(regular, path: "Reports/Proof.txt", parent: parentBytes, listing: duplicateBackend) }
    var malformed = regular; malformed.entryParentProviderID = nil
    rejects { try malformed.validate() }
    var falseID = absent; falseID.entryProviderID = "payload"
    rejects { try falseID.validate() }
    print("PASS Google backend/API proof requires same parent, entry ID, exact name and kind; export aliases, apparent absence, duplicate/case projections and incomplete identity refuse")

    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("OpenCommander-GoogleEntry-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let config = root.appendingPathComponent("owned.conf")
    let text = "[owned]\ntype = drive\nroot_folder_id = a\ntoken = {\"access_token\":\"OWNED_ENTRY_TOKEN\"}\n"
    try Data(text.utf8).write(to: config); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
    let profile = CloudConnection(name: "Owned entry", kind: "drive", remote: "owned", root: "Reports", configPath: config.path)
    let lease = try CloudConfigurationLease(profile, root: root.appendingPathComponent("Pins"))
    let f = fixture()
    let value = try lease.storageRoot(entryPath: "Proof.txt", get: { token, resource, query in
        require(token == "OWNED_ENTRY_TOKEN", "Entry proof used different credential")
        return try f.get(resource, query)
    })
    require(value.components == regular.components && value.configurationIdentity == lease.identity, "Profile prefix or saved account pin lost in entry proof")
    let unchanged = try Data(contentsOf: config)
    require(unchanged == Data(text.utf8), "Read-only entry resolver altered saved configuration")
    var reads = 0
    for path in ["../Proof.txt", "/Proof.txt", "x//Proof.txt"] {
        rejects { _ = try lease.storageRoot(entryPath: path, get: { _, _, _ in reads += 1; return Data() }) }
    }
    require(reads == 0, "Unsafe entry path reached metadata transport")
    print("PASS Google native lease composes configured folder prefix with verified entry, retains saved identity and refuses traversal before metadata reads")
}
