import Foundation

/// Actual native Graph client against isolated HTTPS URLProtocol responses.
/// No account, network, token persistence or private credential access.
@MainActor enum OwnedFolderQA {
    private final class State: @unchecked Sendable {
        let lock = NSLock(), mode: String
        var posts = 0, puts = 0, calls = 0
        let rootID = "owned-root", drive = "owned-drive", name = "Grüsse 日本語"
        init(_ mode: String) { self.mode = mode }
        func response(_ request: URLRequest) throws -> (Int, String) {
            try lock.withLock {
                calls += 1
                func encode(_ status: Int, _ value: [String: Any]) throws -> (Int, String) {
                    (status, String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self))
                }
                if request.url?.host == "login.microsoftonline.com" {
                    return try encode(200, ["access_token": "OWNED_FOLDER_ACCESS", "refresh_token": "OWNED_FOLDER_REFRESH", "expires_in": 3600])
                }
                precondition(request.url?.host == "graph.microsoft.com")
                if request.httpMethod == "PUT" {
                    puts += 1
                    return try encode(201, ["id": "created-child", "name": "child.txt", "size": OneDriveTests.body(request).count])
                }
                if request.httpMethod == "POST" {
                    posts += 1
                    let body = try JSONSerialization.jsonObject(with: OneDriveTests.body(request)) as! [String: Any]
                    precondition(body["name"] as? String == name && body["folder"] is [String: Any] && body["@microsoft.graph.conflictBehavior"] as? String == "fail")
                    let parent = mode == "success-parent" || mode.hasPrefix("parent-") ? "b!parent" : rootID
                    precondition(request.url!.path.contains(parent == rootID ? "/root/children" : "/items/b!parent/children"))
                    if mode == "conflict" { return try encode(409, ["error": ["code": "nameAlreadyExists"]]) }
                    if mode == "transient" { return (503, "{}") }
                    if mode == "timeout" { throw URLError(.networkConnectionLost) }
                    if mode == "empty" { return (201, "{}") }
                    if mode == "malformed" { return (201, "{") }
                    var item: [String: Any] = ["id": "created-folder", "name": name, "folder": [:], "parentReference": ["id": parent, "driveId": drive]]
                    switch mode {
                    case "file": item.removeValue(forKey: "folder"); item["size"] = 0
                    case "renamed": item["name"] = "Grüsse 日本語 (2)"
                    case "normalized-name": item["name"] = name.decomposedStringWithCanonicalMapping
                    case "case-changed": item["name"] = name.lowercased()
                    case "wrong-parent": item["parentReference"] = ["id": "foreign-parent", "driveId": drive]
                    case "wrong-drive": item["parentReference"] = ["id": parent, "driveId": "foreign-drive"]
                    case "missing-parent": item.removeValue(forKey: "parentReference")
                    case "deleted": item["deleted"] = [:]
                    case "shortcut": item["remoteItem"] = [:]
                    case "root-item": item["root"] = [:]
                    case "parent-as-child": item["id"] = parent
                    case "invalid-id": item["id"] = "../outside"
                    default: break
                    }
                    return try encode(mode == "status200" ? 200 : 201, item)
                }
                precondition(request.httpMethod == "GET")
                if request.url!.path.contains("/items/") {
                    var parent: [String: Any] = ["id": "b!parent", "name": "Selected", "folder": [:], "parentReference": ["id": rootID, "driveId": drive]]
                    if mode == "parent-shortcut" { parent["remoteItem"] = [:] }
                    if mode == "parent-file" { parent.removeValue(forKey: "folder") }
                    if mode == "parent-identity" { parent["id"] = "different-parent" }
                    if mode == "parent-drive" { parent["parentReference"] = ["id": rootID, "driveId": "foreign-drive"] }
                    return try encode(200, parent)
                }
                var root: [String: Any] = ["id": mode == "account-change" && posts > 0 ? "different-root" : rootID,
                    "name": "root", "folder": [:], "root": [:], "parentReference": ["driveId": drive]]
                if mode == "bad-root" { root.removeValue(forKey: "root") }
                if mode == "root-shortcut" { root["remoteItem"] = [:] }
                return try encode(200, root)
            }
        }
    }
    static func run() async throws {
        let modes = ["success", "success-parent", "status200", "empty", "malformed", "file", "renamed", "normalized-name", "case-changed",
            "wrong-parent", "wrong-drive", "missing-parent", "deleted", "shortcut", "root-item", "parent-as-child",
            "invalid-id", "account-change", "parent-shortcut", "parent-file", "parent-identity", "parent-drive",
            "bad-root", "root-shortcut", "conflict", "transient", "timeout"]
        for mode in modes {
            let state = State(mode)
            MockMicrosoft.headers = [:]; MockMicrosoft.handler = state.response
            let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [MockMicrosoft.self]
            let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
            let tokens = MemoryTokens()
            let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: tokens)
            let parent = mode == "success-parent" || mode.hasPrefix("parent-") ? "b!parent" : nil
            var created: OneDriveItem?
            do { created = try await client.createOwnedFolder(state.name, parent: parent) }
            catch { if mode.hasPrefix("success") || mode == "normalized-name" { throw error } }
            let shouldSucceed = mode.hasPrefix("success") || mode == "normalized-name"
            precondition((created != nil) == shouldSucceed, "Unproven folder creation accepted: " + mode)
            if let created { precondition(created.id == "created-folder" && created.isFolder && created.name == state.name) }
            let preflightRefusal = mode.hasPrefix("parent-") && mode != "parent-as-child" || ["bad-root", "root-shortcut"].contains(mode)
            precondition(state.lock.withLock { state.posts } == (preflightRefusal ? 0 : 1), "Mutation replay or invalid-parent write: " + mode)
            precondition(tokens.value != nil, "Folder failure erased saved login")
            print("PASS owned Graph folder creation \(mode): exact provider receipt or refusal; mutation never replayed")
        }
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("OpenCommander-OwnedFolder-" + UUID().uuidString)
        let local = fixture.appendingPathComponent("Grüsse 日本語", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let payload = Data("owned recursive upload proof".utf8)
        let childFile = local.appendingPathComponent("child.txt")
        try payload.write(to: childFile)
        for mode in ["status200", "wrong-parent", "wrong-drive", "shortcut", "renamed", "case-changed", "empty"] {
            let state = State(mode); MockMicrosoft.handler = state.response
            let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [MockMicrosoft.self]
            let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
            let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens())
            do { try await client.uploadTree(local, parent: nil); fatalError("Recursive upload used an unproved directory: " + mode) } catch {}
            precondition(state.lock.withLock { state.posts == 1 && state.puts == 0 }, "A descendant was uploaded through an unproved directory")
            let retained = try Data(contentsOf: childFile)
            precondition(retained == payload, "Local source changed on folder refusal")
            print("PASS recursive Graph upload rejects \(mode) folder receipt before any child upload; original retained")
        }
        let state = State("success"); MockMicrosoft.handler = state.response
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [MockMicrosoft.self]
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: MemoryTokens())
        for name in ["", "..", "../escape", "trailing.", "bad\\name"] {
            do { _ = try await client.createOwnedFolder(name, parent: nil); fatalError("Invalid folder name accepted") } catch {}
        }
        do { _ = try await client.createOwnedFolder(state.name, parent: "../outside"); fatalError("Invalid parent accepted") } catch {}
        precondition(state.lock.withLock { state.calls } == 0)
        print("PASS owned Graph folder rejects invalid names and parent IDs before authentication or API I/O")
    }
}
