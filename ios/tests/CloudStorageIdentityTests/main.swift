import Foundation
import CryptoKit
import Darwin

func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
}
func rejects(_ body: () throws -> Void) {
    do { try body(); fatalError("Expected refusal") } catch { }
}
func requestBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { fatalError("Fixture request has no body") }
    stream.open()
    defer { stream.close() }
    var buffer = [UInt8](repeating: 0, count: 4096)
    let count = stream.read(&buffer, maxLength: buffer.count)
    require((1..<buffer.count).contains(count), "Unexpected fixture body size")
    return Data(buffer.prefix(count))
}
let folder = "application/vnd.google-apps.folder"
func node(_ id: String, _ name: String, parent: String? = nil, drive: String? = nil) -> [String: Any] {
    var result: [String: Any] = ["id": id, "name": name, "mimeType": folder, "trashed": false]
    if let parent { result["parents"] = [parent] }
    if let drive { result["driveId"] = drive }
    return result
}
final class Metadata {
    var nodes = ["home": node("home", "My Drive"), "a": node("a", "Projects", parent: "home"),
                 "b": node("b", "Reports", parent: "a"), "c": node("c", "Other", parent: "home")]
    var childIDs = ["a": ["b"]]
    var reads: [String: Int] = [:]
    var listMutation: ((inout [String: Any]) -> Void)?
    var mutateRead: ((String, Int, inout [String: Any]) -> Void)?
    var queries: [[URLQueryItem]] = []
    func get(_ resource: String, _ query: [URLQueryItem]) throws -> Data {
        queries.append(query)
        require(query.contains { $0.name == "fields" }, "Unbounded field request")
        var value: [String: Any]
        if resource == "files" {
            let q = query.first { $0.name == "q" }?.value ?? ""
            let matches = childIDs.keys.filter { q.hasPrefix("'" + $0 + "' in parents") }
            guard matches.count == 1, let parent = matches.first else { throw CloudConnection.failure("cloud_invalid") }
            value = ["files": (childIDs[parent] ?? []).compactMap { nodes[$0] }]
            listMutation?(&value)
        } else if resource.hasPrefix("drives/") {
            value = ["id": String(resource.dropFirst(7))]
        } else {
            let id = resource == "files/root" ? "home" : String(resource.dropFirst(6))
            guard let item = nodes[id] else { throw CloudConnection.failure("cloud_request_failed") }
            reads[id, default: 0] += 1; value = item
            mutateRead?(id, reads[id]!, &value)
        }
        return try JSONSerialization.data(withJSONObject: value)
    }
}
func resolve(_ fixture: Metadata, section: [String: String] = ["type": "drive"], root: String = "", identity: String = "owned-binding") throws -> CloudStorageRoot {
    try GoogleDriveStorageResolver.resolve(configurationIdentity: identity, section: section, root: root, get: fixture.get)
}
let direct = try resolve(Metadata(), section: ["type": "drive", "root_folder_id": "b"])
let viaPath = try resolve(Metadata(), section: ["type": "drive", "root_folder_id": "a"], root: "Reports", identity: "another-binding")
require(direct.namespace == viaPath.namespace && direct.components == ["Projects", "Reports"] && direct.components == viaPath.components,
        "Two root aliases did not resolve to identical storage/path")
require(direct.configurationIdentity != viaPath.configurationIdentity, "Account pin was conflated with storage")
require(direct.directoryProviderID == "b" && viaPath.directoryProviderID == "b", "Configured root directory ID was lost behind its name")
let other = try resolve(Metadata(), section: ["type": "drive", "root_folder_id": "c"])
require(other.namespace == direct.namespace && other.components == ["Other"], "Sibling path not canonical")
print("PASS actual-root IDs unify location aliases and retain disjoint sibling paths")

let shared = Metadata()
shared.nodes["team"] = node("team", "Shared drive", drive: "team")
shared.nodes["sharedchild"] = node("sharedchild", "Reports", parent: "team", drive: "team")
let team = try resolve(shared, section: ["type": "drive", "team_drive": "team", "root_folder_id": "sharedchild"])
require(team.namespace != direct.namespace && team.components == ["Reports"], "Shared drive mistaken for My Drive")
let alias = try resolve(shared, section: ["type": "drive", "root_folder_id": "sharedchild"])
require(team.namespace == alias.namespace && team.components == alias.components, "Shared drive alias mismatch")
shared.childIDs["team"] = ["sharedchild"]
_ = try resolve(shared, section: ["type": "drive", "team_drive": "team"], root: "Reports")
require(shared.queries.contains { q in q.contains { $0.name == "corpora" && $0.value == "drive" } && q.contains { $0.name == "driveId" && $0.value == "team" } }, "Shared-drive list did not constrain its actual drive")
print("PASS verified shared-drive IDs and aliases have the same independent storage namespace")

let encoded = String(data: try JSONEncoder().encode(direct), encoding: .utf8)!
require(!encoded.contains("home") && !encoded.contains("root_folder_id") && !encoded.contains("token"), "Provider/config data leaked to root proof")
for key in ["shared_with_me", "trashed_only", "starred_only", "auth_owner_only", "env_auth"] {
    rejects { _ = try resolve(Metadata(), section: ["type": "drive", key: "true"]) }
}
for section in [["type": "dropbox"], ["type": "drive", "spaces": "appDataFolder"], ["type": "drive", "encoding": "Slash"],
                ["type": "drive", "root_folder_id": "bad/id"], ["type": "drive", "team_drive": "bad?x=y"],
                ["type": "drive", "service_account_file": "/owned/service.json"], ["type": "drive", "service_account_credentials": "synthetic"],
                ["type": "drive", "impersonate": "synthetic-account"]] {
    rejects { _ = try resolve(Metadata(), section: section) }
}
for path in ["../x", "/x", "a//b", "a/", "a\0b"] { rejects { _ = try resolve(Metadata(), root: path) } }
print("PASS projections, unsupported providers, invalid resource IDs and unsafe paths refuse")
rejects { _ = try resolve(shared, section: ["type": "drive", "team_drive": "team", "root_folder_id": "b"]) }
let escaped = Metadata()
escaped.nodes["quoted"] = node("quoted", "A'B\\C", parent: "a")
escaped.childIDs["a"] = ["quoted"]
let escapedRoot = try resolve(escaped, section: ["type": "drive", "root_folder_id": "a"], root: "A'B\\C")
require(escapedRoot.components == ["Projects", "A'B\\C"], "Literal provider name was changed")
require(escaped.queries.contains { $0.contains { $0.name == "q" && $0.value?.contains("name = 'A\\'B\\\\C'") == true } }, "Provider query was not escaped")
print("PASS configured shared-drive mismatch refuses and literal query names are escaped")

for mutate in [
    { (v: inout [String: Any]) in v["files"] = [] },
    { (v: inout [String: Any]) in v["files"] = [node("b", "Reports", parent: "a"), node("c", "Reports", parent: "a")] },
    { (v: inout [String: Any]) in v["nextPageToken"] = "another-page" },
    { (v: inout [String: Any]) in v["incompleteSearch"] = true },
    { (v: inout [String: Any]) in v["files"] = [node("b", "Different", parent: "a")] },
    { (v: inout [String: Any]) in v["files"] = [node("b", "Reports", parent: "c")] },
    { (v: inout [String: Any]) in var n = node("b", "Reports", parent: "a"); n["mimeType"] = "application/vnd.google-apps.shortcut"; v["files"] = [n] }
] {
    let f = Metadata(); f.listMutation = mutate
    rejects { _ = try resolve(f, section: ["type": "drive", "root_folder_id": "a"], root: "Reports") }
}
print("PASS absent/duplicate/paginated roots, wrong parent/name and shortcuts refuse")

for field in ["name", "parents", "trashed", "id", "mimeType", "driveId"] {
    let f = Metadata()
    f.mutateRead = { id, count, value in
        if id == "b" && count == 2 {
            let changes: [String: Any] = ["name": "Changed", "parents": ["c"], "trashed": true,
                                          "id": "replacement", "mimeType": "text/plain", "driveId": "team"]
            value[field] = changes[field]!
        }
    }
    rejects { _ = try resolve(f, section: ["type": "drive", "root_folder_id": "b"]) }
}
let cycle = Metadata(); cycle.nodes["a"] = node("a", "Projects", parent: "b")
rejects { _ = try resolve(cycle, section: ["type": "drive", "root_folder_id": "b"]) }
let orphan = Metadata(); orphan.nodes["a"] = node("a", "Projects")
rejects { _ = try resolve(orphan, section: ["type": "drive", "root_folder_id": "b"]) }
print("PASS mutation during resolution, cycles and unproven/inaccessible ancestry refuse")

var checked = 0
rejects {
    _ = try GoogleDriveStorageResolver.resolve(configurationIdentity: "pin", section: ["type": "drive"], root: "", get: Metadata().get, check: {
        checked += 1; if checked == 2 { throw CancellationError() }
    })
}
rejects { _ = try GoogleDriveStorageResolver.resolve(configurationIdentity: "pin", section: ["type": "drive"], root: "", get: { _, _ in Data(repeating: 0, count: 1024 * 1024 + 1) }) }
rejects { _ = try GoogleDriveStorageResolver.resolve(configurationIdentity: "pin", section: ["type": "drive"], root: "", get: { _, _ in Data("{secret:bad-json}".utf8) }) }
for root in [CloudStorageRoot(configurationIdentity: "", namespace: direct.namespace, components: []),
             .init(configurationIdentity: "pin", namespace: "profile:UUID", components: []),
             .init(configurationIdentity: "pin", namespace: direct.namespace, components: [".."])] {
    rejects { try root.validate() }
}
print("PASS cancellation, response bounds and malformed/untrusted root proofs refuse")

let owned = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("OpenCommander-StorageIdentity-" + UUID().uuidString)
try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
defer { try? FileManager.default.removeItem(at: owned) }
let config = owned.appendingPathComponent("rclone.conf")
let secret = "OWNED_SYNTHETIC_TOKEN_NOT_A_CREDENTIAL"
let configText = "[fixture]\ntype = drive\nroot_folder_id = b\ntoken = {\"access_token\":\"" + secret + "\",\"token_type\":\"Bearer\"}\n"
try Data(configText.utf8).write(to: config); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
let profile = CloudConnection(name: "Owned test", kind: "drive", remote: "fixture", configPath: config.path)
do {
    let lease = try CloudConfigurationLease(profile, root: owned.appendingPathComponent("Pins"))
    let f = Metadata()
    let proof = try lease.googleStorageRoot(get: { token, resource, query in
        require(token == secret, "Wrong private token supplied")
        return try f.get(resource, query)
    })
    require(proof.namespace == direct.namespace && proof.components == direct.components, "Lease root differs")
    let value = String(data: try JSONEncoder().encode(proof), encoding: .utf8)!
    require(!value.contains(secret) && !value.contains(config.path) && !value.contains(profile.id), "Credential/profile path leaked")
    let unchangedConfig = try Data(contentsOf: config)
    require(unchangedConfig == Data(configText.utf8), "Read-only resolution modified config")
    var calls = 0
    rejects {
        _ = try lease.googleStorageRoot(get: { token, resource, query in
            calls += 1
            if calls == 1 { try Data((configText + "# external edit\n").utf8).write(to: config) }
            return try f.get(resource, query)
        })
    }
}
print("PASS native private lease keeps token bridge-local, leaves config unchanged and detects external edits")

try Data(configText.utf8).write(to: config)
var stableIdentity = ""
do {
    let lease = try CloudConfigurationLease(profile, root: owned.appendingPathComponent("Pins"))
    stableIdentity = lease.identity
    let rotated = configText.replacingOccurrences(of: secret, with: "OWNED_ROTATED_ACCESS_TOKEN")
    try Data(rotated.utf8).write(to: URL(fileURLWithPath: lease.profile.configPath))
    let proof = try lease.googleStorageRoot(get: { token, resource, query in
        require(token == "OWNED_ROTATED_ACCESS_TOKEN", "Resolver used expired original token")
        return try Metadata().get(resource, query)
    })
    let originalBeforeCommit = try Data(contentsOf: config)
    require(proof.configurationIdentity == stableIdentity && originalBeforeCommit == Data(configText.utf8), "Private refresh changed binding or published early")
    try lease.commit()
}
do {
    let lease = try CloudConfigurationLease(profile, root: owned.appendingPathComponent("Pins"))
    require(lease.identity == stableIdentity, "Normal token refresh broke persistent binding")
    let drift = String(decoding: try Data(contentsOf: URL(fileURLWithPath: lease.profile.configPath)), as: UTF8.self)
        .replacingOccurrences(of: "root_folder_id = b", with: "root_folder_id = a")
    try Data(drift.utf8).write(to: URL(fileURLWithPath: lease.profile.configPath))
    var requests = 0
    rejects { _ = try lease.googleStorageRoot(get: { _, _, _ in requests += 1; return Data() }) }
    require(requests == 0, "Immutable private-config drift reached provider API")
}
print("PASS normal backend access-token rotation stays private until commit, preserves persistent binding and immutable drift refuses before network")

let http = GoogleDriveMetadataHTTP(); defer { http.close() }
for resource in ["https://evil.invalid/", "../files", "files/a?token=x", "files/a/b", "other/a"] {
    rejects { _ = try http.get(token: secret, resource: resource, query: [], check: {}) }
}
rejects { _ = try http.get(token: "bad\r\nheader", resource: "files", query: [], check: {}) }
rejects { _ = try http.get(token: secret, resource: "files", query: [.init(name: "access_token", value: secret)], check: {}) }
var redirect: URLRequest? = URLRequest(url: URL(string: "https://evil.invalid/")!)
let session = URLSession(configuration: .ephemeral); defer { session.invalidateAndCancel() }
let request = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files")!)
let task = session.dataTask(with: request); defer { task.cancel() }
http.urlSession(session, task: task, willPerformHTTPRedirection: HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil, headerFields: nil)!,
                newRequest: redirect!, completionHandler: { redirect = $0 })
require(redirect == nil, "Redirect could forward token")
print("PASS fixed API resource/header/query policy and redirect refusal without network traffic")

final class GoogleNativeDocumentFixture: URLProtocol {
    enum ObservationChange { case none, version, modifiedDate, etag, missingDate, parent }
    static var requests: [(String, String?)] = []
    static var simulateLostMoveReply = false
    static var committedParent: String?
    static var appliedMoves = 0
    static var returnedModificationDate: String?
    static var unchangedETagVersion: String?
    static var observationReads = 0
    static var observationChange = ObservationChange.none
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let method = request.httpMethod ?? ""
        if request.value(forHTTPHeaderField: "Authorization") == "Bearer OWNED_ROTATED_ACCESS_TOKEN" {
            require(method == "GET", "Read-only document observation attempted a mutation")
            let path = request.url!.path
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let value: Data
            if path == "/drive/v2/files/owned_document" {
                Self.observationReads += 1
                let change = Self.observationReads == 2 ? Self.observationChange : .none
                var metadata: [String: Any] = [
                    "id": "owned_document", "mimeType": "application/vnd.google-apps.document",
                    "title": "Old title", "etag": change == .etag ? "\"changed\"" : "\"current\"",
                    "version": change == .none ? "22" : "23",
                    "parents": [["id": change == .parent ? "other_parent" : "b"]], "labels": ["trashed": false]
                ]
                if Self.observationChange != .missingDate {
                    metadata["modifiedDate"] = change == .modifiedDate ? "2026-11-18T12:01:00Z" : "2026-11-18T12:00:00Z"
                }
                value = try! JSONSerialization.data(withJSONObject: metadata)
            } else {
                require(path.hasPrefix("/drive/v3/"), "Observation escaped its Google storage scope")
                value = try! Metadata().get(String(path.dropFirst("/drive/v3/".count)), query)
            }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: value)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let tag = request.value(forHTTPHeaderField: "If-Match")
        Self.requests.append((method, tag))
        require(request.url?.host == "www.googleapis.com" && request.url?.path == "/drive/v2/files/owned_document",
                "native document request escaped its pinned file resource")
        require(request.value(forHTTPHeaderField: "Authorization") == "Bearer OWNED_NATIVE_GOOGLE_TOKEN",
                "native document credential header changed")
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let destinationParent = query.first { $0.name == "addParents" }?.value
        require(query.first { $0.name == "removeParents" }?.value == (destinationParent == nil ? nil : "owned_parent"),
                "native document relocation did not conditionally replace its original parent")
        if Self.simulateLostMoveReply, method == "PATCH", Self.committedParent == nil {
            require(tag == "\"current\"" && destinationParent == "new_parent", "Unexpected first move request")
            Self.committedParent = destinationParent
            Self.appliedMoves += 1
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let status = method == "GET" || (tag == "\"current\"" && Self.committedParent == nil) ? 200 : 412
        let changed = method == "PATCH" || Self.committedParent != nil
        var response: [String: Any] = [
            "id": "owned_document", "mimeType": "application/vnd.google-apps.document",
            "title": changed ? "New title" : "Old title",
            "etag": changed ? "\"after\"" : "\"current\"", "version": changed ? "23" : "22",
            "parents": [["id": destinationParent ?? Self.committedParent ?? "owned_parent"]], "labels": ["trashed": false]
        ]
        if let date = Self.returnedModificationDate {
            require(query.first(where: { $0.name == "modifiedDateBehavior" })?.value == "noChange",
                    "Metadata-only relocation failed to request preservation of the modification date")
            response["modifiedDate"] = date
        }
        if let version = Self.unchangedETagVersion {
            response["etag"] = "\"current\""
            response["version"] = version
            response["title"] = "Old title"
        }
        let bytes = try! JSONSerialization.data(withJSONObject: response)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
            httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
let nativeDocumentHTTP = GoogleDriveMetadataHTTP(); defer { nativeDocumentHTTP.close() }
nativeDocumentHTTP.testProtocolClasses = [GoogleNativeDocumentFixture.self]
let nativeToken = "OWNED_NATIVE_GOOGLE_TOKEN"
rejects { _ = try nativeDocumentHTTP.googleNativeDocument(token: nativeToken, id: "../owned_document", check: {}) }
let nativeDocument = try nativeDocumentHTTP.googleNativeDocument(token: nativeToken, id: "owned_document", check: {})
require(nativeDocument.title == "Old title" && nativeDocument.version == "22", "native revision did not decode")
rejects { _ = try nativeDocumentHTTP.renameGoogleNativeDocument(token: nativeToken, revision: nativeDocument,
    title: "escape/other", check: {}) }
let renamedDocument = try nativeDocumentHTTP.renameGoogleNativeDocument(token: nativeToken,
    revision: nativeDocument, title: "New title", check: {})
require(renamedDocument.id == nativeDocument.id && renamedDocument.parents == nativeDocument.parents &&
        renamedDocument.version == "23" && renamedDocument.etag != nativeDocument.etag, "native rename lost object identity or revision")
let staleDocument = GoogleNativeDocumentRevision(id: nativeDocument.id, title: nativeDocument.title,
    mimeType: nativeDocument.mimeType, etag: "\"stale\"", version: "19", parents: nativeDocument.parents, labels: nativeDocument.labels)
do {
    _ = try nativeDocumentHTTP.renameGoogleNativeDocument(token: nativeToken, revision: staleDocument,
        title: "New title", check: {})
    fatalError("stale native document rename returned success")
} catch {
    require((error as NSError).localizedDescription == "cloud_changed", "conditional conflict was not exposed")
}
rejects { _ = try nativeDocumentHTTP.renameGoogleNativeDocument(token: nativeToken, revision: nativeDocument,
    title: "New title", destinationParent: "../wrong-parent", check: {}) }
let movedDocument = try nativeDocumentHTTP.renameGoogleNativeDocument(token: nativeToken, revision: nativeDocument,
    title: "New title", destinationParent: "new_parent", check: {})
require(movedDocument.id == nativeDocument.id && movedDocument.parents.map(\.id) == ["new_parent"],
        "native document relocation lost its original ID or returned the wrong parent")
require(GoogleNativeDocumentFixture.requests.map { $0.0 } == ["GET", "PATCH", "PATCH", "PATCH"] &&
    GoogleNativeDocumentFixture.requests.map { $0.1 } == [nil, "\"current\"", "\"stale\"", "\"current\""],
    "conditional metadata transport attempted an unexpected request or retry")
print("PASS native Google document metadata transport enforces strong If-Match and exposes a stale revision without retry")

do {
    var dated = nativeDocument
    dated.modifiedDate = "2026-11-21T12:00:00Z"
    GoogleNativeDocumentFixture.returnedModificationDate = dated.modifiedDate
    defer { GoogleNativeDocumentFixture.returnedModificationDate = nil }
    let moved = try nativeDocumentHTTP.renameGoogleNativeDocument(token: nativeToken, revision: dated,
        title: "New title", destinationParent: "new_parent", check: {})
    require(moved.modifiedDate == dated.modifiedDate, "Relocation did not preserve the source modification date")
    GoogleNativeDocumentFixture.returnedModificationDate = "2026-11-21T12:05:00Z"
    rejects {
        _ = try nativeDocumentHTTP.renameGoogleNativeDocument(token: nativeToken, revision: dated,
            title: "New title", destinationParent: "new_parent", check: {})
    }
    print("PASS native Google metadata-only move preserves its modification date and refuses a mismatched response")
}

do {
    var dated = nativeDocument
    dated.modifiedDate = "2026-11-21T12:00:00Z"
    GoogleNativeDocumentFixture.returnedModificationDate = dated.modifiedDate
    GoogleNativeDocumentFixture.unchangedETagVersion = "23"
    defer {
        GoogleNativeDocumentFixture.returnedModificationDate = nil
        GoogleNativeDocumentFixture.unchangedETagVersion = nil
    }
    let current = try nativeDocumentHTTP.renameGoogleNativeDocument(token: nativeToken, revision: dated,
        title: dated.title, destinationParent: "new_parent", check: {})
    require(current.etag == dated.etag && current.version == "23" && current.parents.map(\.id) == ["new_parent"],
            "An exact parent-only change with the original ETag was rejected")
    GoogleNativeDocumentFixture.unchangedETagVersion = "24"
    rejects {
        _ = try nativeDocumentHTTP.renameGoogleNativeDocument(token: nativeToken, revision: dated,
            title: dated.title, destinationParent: "new_parent", check: {})
    }
    print("PASS native Google parent-only move accepts a stable ETag at the exact next revision")
}

do {
    let lease = try CloudConfigurationLease(profile, root: owned.appendingPathComponent("Pins"))
    let alias = "Old title.docx"
    let bytes = try JSONSerialization.data(withJSONObject: [
        ["Name": alias, "Path": alias, "Size": -1, "IsDir": false, "ID": "owned_document"]
    ])
    let listing = try JSONDecoder().decode([RcloneListingItem].self, from: bytes)
    let tag = try listing[0].listingVersion()
    var request = GoogleNativeDocumentRename(configurationIdentity: lease.identity, objectID: "owned_document",
        destinationName: alias, listingVersion: tag, expectedRevision: nil)
    request.observationOnly = true
    func observe(_ request: GoogleNativeDocumentRename, path: String) throws -> GoogleNativeDocumentRevision {
        try lease.renameGoogleNativeDocument(path: path, request: request, http: nativeDocumentHTTP,
            listing: { parent in require(parent.isEmpty, "Wrong observation parent"); return bytes }, check: {})
    }
    let confirmed = try observe(request, path: alias)
    require(confirmed.id == "owned_document" && confirmed.parents.map(\.id) == ["b"] &&
            GoogleNativeDocumentFixture.observationReads == 2, "Observation did not confirm the original native revision")
    rejects { _ = try observe(request, path: "Foreign.docx") }
    require(GoogleNativeDocumentFixture.observationReads == 2, "An alias mismatch reached the native API")
    GoogleNativeDocumentFixture.observationReads = 0
    GoogleNativeDocumentFixture.observationChange = .version
    let refreshed = try observe(request, path: alias)
    require(refreshed.version == "23" && refreshed.sameExportMetadata(as: confirmed) &&
            !confirmed.matchesServerRevision(refreshed) && GoogleNativeDocumentFixture.observationReads == 2,
            "Version drift must return the fresh observation without matching the older mutation revision")
    for change in [GoogleNativeDocumentFixture.ObservationChange.modifiedDate, .etag, .missingDate] {
        GoogleNativeDocumentFixture.observationReads = 0
        GoogleNativeDocumentFixture.observationChange = change
        rejects { _ = try observe(request, path: alias) }
        require(GoogleNativeDocumentFixture.observationReads == 2, "Observation allowed an unproved native revision change")
    }
    GoogleNativeDocumentFixture.observationChange = .none
    GoogleNativeDocumentFixture.observationReads = 0
    var writeChecks = 0
    let staleListing = Data(repeating: 0xef, count: 32).base64EncodedString()
    require(staleListing != tag, "Stale fixture matched the current listing")
    let replacedAlias = GoogleNativeDocumentRename(configurationIdentity: lease.identity, objectID: confirmed.id,
        destinationName: "New title.docx", listingVersion: staleListing, expectedRevision: confirmed)
    rejects {
        _ = try lease.renameGoogleNativeDocument(path: alias, request: replacedAlias, http: nativeDocumentHTTP,
            listing: { _ in writeChecks += 1; return bytes }, check: {})
    }
    require(writeChecks == 1 && GoogleNativeDocumentFixture.observationReads == 1,
            "Changed alias listing did not stop after checking the exact object revision")
    let edited = GoogleNativeDocumentRename(configurationIdentity: lease.identity, objectID: confirmed.id,
        destinationName: "New title.docx", listingVersion: tag, expectedRevision: refreshed)
    rejects {
        _ = try lease.renameGoogleNativeDocument(path: alias, request: edited, http: nativeDocumentHTTP,
            listing: { _ in writeChecks += 1; return bytes }, check: {})
    }
    require(writeChecks == 1 && GoogleNativeDocumentFixture.observationReads == 2,
            "Changed object revision reached the listing or a mutation")
    print("PASS native Google mutation refuses independent revision and listing drift before PATCH")
    GoogleNativeDocumentFixture.observationReads = 0
    GoogleNativeDocumentFixture.observationChange = .parent
    let displaced = GoogleNativeDocumentRename(configurationIdentity: lease.identity, objectID: confirmed.id,
        destinationName: "New title.docx", listingVersion: tag, expectedRevision: confirmed)
    rejects {
        _ = try lease.renameGoogleNativeDocument(path: alias, request: displaced, http: nativeDocumentHTTP,
            listing: { _ in writeChecks += 1; return bytes }, check: {})
    }
    require(writeChecks == 2 && GoogleNativeDocumentFixture.observationReads == 2,
            "A parent change with the original ETag was not observed before PATCH")
    GoogleNativeDocumentFixture.observationChange = .none
    print("PASS native Google mutation refuses a late parent change with an unchanged ETag")
}
print("PASS native Google observation binds parent and alias, returns fresh version-only drift, and rejects changed or missing content metadata")

final class GoogleDirectoryMoveFixture: URLProtocol {
    static var metadataReads = 0
    static var patches = 0
    static var parentChangesBeforeWrite = false
    static var renamedTitle: String?
    static var renameInPlace = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        require(url.host == "www.googleapis.com", "Folder verification left the pinned Google host")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value: Data
        if url.path == "/drive/v2/files/owned_folder" {
            let moving = request.httpMethod == "PATCH"
            if moving {
                Self.patches += 1
                let body = requestBody(request)
                let expectedBody = Self.renamedTitle.map { ["title": $0] } ?? [:]
                require(Self.metadataReads == 2 && request.value(forHTTPHeaderField: "If-Match") == "\"stable\"" &&
                        (try? JSONDecoder().decode([String: String].self, from: body)) == expectedBody,
                        "Unexpected folder metadata write")
                let expectedParent = Self.renameInPlace ? [] : [("addParents", "target"), ("removeParents", "b")]
                if Self.renameInPlace {
                    require(!query.contains { ["addParents", "removeParents"].contains($0.name) }, "A folder rename changed its parent")
                }
                for (name, expected) in expectedParent + [("modifiedDateBehavior", "noChange")] {
                    require(query.first { $0.name == name }?.value == expected, "Wrong conditional move query")
                }
            } else {
                require(request.httpMethod == "GET", "Unexpected folder API method")
                Self.metadataReads += 1
            }
            let displaced = Self.parentChangesBeforeWrite && Self.metadataReads >= 2
            value = try! JSONSerialization.data(withJSONObject: [
                "id": "owned_folder", "title": moving ? Self.renamedTitle ?? "Box" : "Box", "mimeType": folder, "etag": "\"stable\"",
                "version": moving || displaced ? "23" : "22",
                "parents": [["id": (moving && !Self.renameInPlace) || displaced ? "target" : "b"]],
                "labels": ["trashed": false], "modifiedDate": "2026-11-18T12:00:00Z"
            ])
        } else {
            require(request.httpMethod == "GET" && url.path.hasPrefix("/drive/v3/"), "Unexpected folder proof request")
            let backend = Metadata()
            backend.nodes["target"] = node("target", "Target", parent: "b")
            backend.childIDs["b"] = ["target"]
            value = try! backend.get(String(url.path.dropFirst("/drive/v3/".count)), query)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: value)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

do {
    let lease = try CloudConfigurationLease(profile, root: owned.appendingPathComponent("Pins"))
    let transport = GoogleDriveMetadataHTTP(); defer { transport.close() }
    transport.testProtocolClasses = [GoogleDirectoryMoveFixture.self]
    let listing = Data(#"[{"Name":"Box","Path":"Box","Size":-1,"IsDir":true,"ID":"owned_folder"}]"#.utf8)
    let tag = try JSONDecoder().decode([RcloneListingItem].self, from: listing)[0].listingVersion()
    let revision = try transport.googleNativeDocument(token: nativeToken, id: "owned_folder", directory: true, check: {})
    rejects { try revision.validate(id: revision.id) }
    var request = GoogleNativeDocumentRename(configurationIdentity: lease.identity, objectID: revision.id,
        destinationName: revision.title, listingVersion: tag, expectedRevision: revision)
    request.directory = true
    rejects { try request.validate() }
    request.folderMove = .init(sourceParentID: "b", destinationParentID: "target", destinationParentPath: "Box/Nested")
    func move(_ request: GoogleNativeDocumentRename) throws -> GoogleNativeDocumentRevision {
        try lease.renameGoogleNativeDocument(path: "Box", request: request, http: transport,
            listing: { $0.isEmpty ? listing : Data("[]".utf8) }, check: {})
    }
    GoogleDirectoryMoveFixture.metadataReads = 0
    rejects { _ = try move(request) }
    require(GoogleDirectoryMoveFixture.metadataReads == 0, "A folder move into its subtree reached the provider")
    request.folderMove = .init(sourceParentID: "b", destinationParentID: "target", destinationParentPath: "Target")

    GoogleDirectoryMoveFixture.parentChangesBeforeWrite = true
    rejects { _ = try move(request) }
    require(GoogleDirectoryMoveFixture.metadataReads == 2 && GoogleDirectoryMoveFixture.patches == 0,
            "Folder parent drift with a preserved ETag reached the write")
    GoogleDirectoryMoveFixture.metadataReads = 0
    GoogleDirectoryMoveFixture.parentChangesBeforeWrite = false
    let moved = try move(request)
    require(moved.id == revision.id && moved.parents.map(\.id) == ["target"] &&
            moved.etag == revision.etag && moved.isNextVersion(after: revision) && GoogleDirectoryMoveFixture.patches == 1,
            "A supported folder relocation failed to preserve its original ID")
    print("PASS Google folder transport rejects a cycle and late parent drift, then verifies one ID-preserving move")
    GoogleDirectoryMoveFixture.metadataReads = 0
    GoogleDirectoryMoveFixture.renamedTitle = "Box (1)"
    var keepBoth = GoogleNativeDocumentRename(configurationIdentity: lease.identity, objectID: revision.id,
        destinationName: "Box (1)", listingVersion: tag, expectedRevision: revision)
    keepBoth.directory = true
    keepBoth.folderMove = request.folderMove
    let renamed = try move(keepBoth)
    require(renamed.id == revision.id && renamed.title == "Box (1)" && renamed.parents.map(\.id) == ["target"] &&
            renamed.etag == revision.etag && renamed.isNextVersion(after: revision) && GoogleDirectoryMoveFixture.patches == 2,
            "A folder move with a fresh name did not preserve its original ID")
    print("PASS Google folder transport conditionally changes title and parent with the same ID and ETag")
    GoogleDirectoryMoveFixture.metadataReads = 0
    GoogleDirectoryMoveFixture.renamedTitle = "bOX"
    GoogleDirectoryMoveFixture.renameInPlace = true
    var rename = GoogleNativeDocumentRename(configurationIdentity: lease.identity, objectID: revision.id,
        destinationName: "bOX", listingVersion: tag, expectedRevision: revision)
    rename.directory = true
    let caseRenamed = try move(rename)
    require(caseRenamed.id == revision.id && caseRenamed.title == "bOX" && caseRenamed.parents == revision.parents &&
            caseRenamed.isNextVersion(after: revision) && GoogleDirectoryMoveFixture.patches == 3,
            "A case-only folder rename changed the original ID or parent")
    print("PASS Google folder transport conditionally changes case without a parent mutation")
}

do {
    GoogleNativeDocumentFixture.simulateLostMoveReply = true
    GoogleNativeDocumentFixture.requests = []
    rejects {
        _ = try nativeDocumentHTTP.renameGoogleNativeDocument(token: nativeToken, revision: nativeDocument,
            title: "New title", destinationParent: "new_parent", check: {})
    }
    require(GoogleNativeDocumentFixture.appliedMoves == 1 && GoogleNativeDocumentFixture.requests.map { $0.0 } == ["PATCH"],
            "A lost reply triggered a second mutation or reported false success")
    let reopenedHTTP = GoogleDriveMetadataHTTP()
    defer { reopenedHTTP.close() }
    reopenedHTTP.testProtocolClasses = [GoogleNativeDocumentFixture.self]
    let current = try reopenedHTTP.googleNativeDocument(token: nativeToken, id: nativeDocument.id, check: {})
    require(current.id == nativeDocument.id && current.parents.map(\.id) == ["new_parent"] &&
            current.title == "New title" && current.etag != nativeDocument.etag,
            "An independent client did not observe the committed move by original ID")
    rejects {
        _ = try reopenedHTTP.renameGoogleNativeDocument(token: nativeToken, revision: nativeDocument,
            title: "New title", destinationParent: "new_parent", check: {})
    }
    require(GoogleNativeDocumentFixture.appliedMoves == 1 &&
            GoogleNativeDocumentFixture.requests.map { $0.0 } == ["PATCH", "GET", "PATCH"],
            "Stale retry changed the committed document again")
    print("PASS native Google document lost reply leaves one provider move visible by original ID; stale replay cannot mutate")
}

private final class RejectedStorageCredentialFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        require(request.value(forHTTPHeaderField: "Authorization") == "Bearer OWNED_REJECTED_CREDENTIAL",
                "Storage authentication fixture expected a synthetic credential")
        require(["www.googleapis.com", "graph.microsoft.com", "api.dropboxapi.com"].contains(url.host ?? ""),
                "Storage authentication fixture escaped the provider endpoints")
        let response = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("PRIVATE_PROVIDER_DIAGNOSTIC".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

do {
    let token = "OWNED_REJECTED_CREDENTIAL"
    let providers: [(CloudStorageMetadataHTTP.Provider, String)] = [(.dropbox, "dropbox"), (.oneDrive, "onedrive"), (.google, "drive")]
    for (provider, kind) in providers {
        let http = CloudStorageMetadataHTTP(provider: provider)
        defer { http.close() }
        http.testProtocolClasses = [RejectedStorageCredentialFixture.self]
        var reads = 0
        var refreshes = 0
        do {
            _ = try CloudStorageAccessTokenPolicy.resolve(refreshInitially: false, refresh: { refreshes += 1 }, read: {
                reads += 1
                switch provider {
                case .dropbox:
                    return try http.readDropbox(token: token, resource: "users/get_current_account",
                                                body: Data("null".utf8), namespace: nil, check: {})
                case .oneDrive:
                    return try http.get(token: token, resource: "drives/owned-test",
                                        query: [.init(name: "$select", value: "id")], check: {})
                case .google:
                    return try http.get(token: token, resource: "files/root",
                                        query: [.init(name: "fields", value: "id")], check: {})
                }
            })
            fatalError("Repeated metadata 401 was accepted")
        } catch {
            let failure = error as NSError
            let key = provider == .google ? "cloud_google_login_expired" : "cloud_session_expired"
            require(reads == 2 && refreshes == 1, "Expected exactly one credential refresh")
            require(failure.userInfo[CloudStorageAccessTokenPolicy.statusKey] as? Int == 401 &&
                    CloudSetupQuestion.requiresNewLogin(kind: kind, error: failure) &&
                    failure.localizedDescription == key && !failure.description.contains("PRIVATE_PROVIDER_DIAGNOSTIC"),
                    "The second metadata 401 did not provide a safe sign-in error")
            require(CloudProviderErrors.sharingFailure(failure, afterLaunch: true)
                .userInfo[CloudProviderErrors.sharingMayRemainKey] == nil,
                "An explicit HTTP 401 was incorrectly reported as ambiguous publication")
        }
    }
    print("PASS Dropbox, OneDrive and Google storage HTTP 401 retry once, then report sign-in without provider diagnostics")
}

try testOneDriveStorage()
try testOneDriveEntries()
try testGraphLookupTransport()
try testGraphShareIdentity(state: owned.appendingPathComponent("GraphShare"))
try testStorageAliases()
try testDropboxStorage()
try testGoogleEntries()
try testGoogleShareIdentity(profile: profile, state: owned.appendingPathComponent("GoogleSharePins"))
try testDropboxShareIdentity(state: owned.appendingPathComponent("DropboxShare"))
