import Foundation
import CryptoKit
import Darwin

final class GraphQueueTokens: OneDriveTokenStore {
    private let lock = NSLock()
    private var token: String? = "OWNED_QUEUE_REFRESH"
    func read(clientID: String) throws -> String? { lock.withLock { token } }
    func write(_ token: String?, clientID: String) throws { lock.withLock { self.token = token } }
}
final class GraphQueueState: @unchecked Sendable {
    struct Node: Codable { var id, name: String; var parent: String?; var data: Data?; var version = 1 }
    struct Upload: Codable { let parent, name, fileID: String; var bytes = Data(); var size: Int?; var starts: [Int] = [] }
    private struct Persisted: Codable { let nodes: [String: Node]; let writes: [String]; var uploads: [String: Upload]? = nil; var downloadRequests: Int? = nil }
    var uploads: [String: Upload] = [:], expiredUploads = Set<String>()
    var sessionPlaceholder = false, holdFragmentNumber: Int?, holdFinalFragment = false, crashFragmentNumber: Int?
    var replaceCompletedChunkWithIdenticalFile = false
    var fragmentRequests = 0, queriedUploadOffsets: [Int] = []
    var swapParentAfterFragment: Int?
    var providerStore: CommanderPrivateStore?
    var crashItemID: String?
    var crashRename: String?
    var crashPhase: String?
    func persist(_ renamed: String? = nil) throws {
        guard let providerStore else { return }
        try providerStore.write(JSONEncoder().encode(Persisted(nodes: nodes, writes: writes, uploads: uploads, downloadRequests: downloadRequests)), name: "provider.json", maximum: 32 * 1024 * 1024)
        if let crashRename, renamed == crashRename, let crashPhase, crashItemID.map({ nodes[$0]?.name == renamed }) != false {
            let original = CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--native-tree-crash-child" &&
                CommandLine.arguments[3] == crashPhase && ["publication", "undo"].contains(crashPhase)
            let replacement = CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--native-tree-replacement-child" &&
                CommandLine.arguments[2].hasPrefix("/private/tmp/OpenCommander-NativeTreeReplacement-") &&
                CommandLine.arguments[3] == "rollback" && crashPhase == "rollback"
            let cross = CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--native-cross-directory-child" &&
                CommandLine.arguments[2].hasPrefix("/private/tmp/OpenCommander-NativeCrossReplacement-") &&
                CommandLine.arguments[3] == "replacement" && crashPhase == "cross-publication"
            let queuedCopy = CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--native-directory-queue-child" &&
                CommandLine.arguments[2].hasPrefix("/private/tmp/OpenCommander-NativeQueuedCopy-") &&
                ["copy", "replace"].contains(CommandLine.arguments[3]) && crashPhase == "queued-copy-publication"
            let atomic = CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--native-atomic-directory-child" &&
                CommandLine.arguments[2].hasPrefix("/private/tmp/OpenCommander-NativeAtomicDirectory-") &&
                ["backup", "source", "undo-source", "undo-old"].contains(CommandLine.arguments[3]) && crashPhase == "native-atomic-" + CommandLine.arguments[3]
            let relocation = CommandLine.arguments.count == 4 && CommandLine.arguments[1] == "--native-relocation-child" &&
                CommandLine.arguments[2].hasPrefix("/private/tmp/OpenCommander-NativeRelocation-") &&
                ["source", "undo"].contains(CommandLine.arguments[3]) && crashPhase == "native-relocation-" + CommandLine.arguments[3]
            guard original || replacement || cross || queuedCopy || atomic || relocation else { throw CloudConnection.failure("cloud_invalid") }
            try providerStore.write(Data(crashPhase.utf8), name: crashPhase + "-committed.txt", maximum: 100)
            print("EXPECTED_KILL native tree own child after persisted simulated server " + crashPhase + ", before callback")
            fflush(stdout)
            guard kill(getpid(), SIGKILL) == 0 else { throw POSIXError(.EIO) }
            while true { pause() }
        }
    }
    static func reopen(_ root: URL) throws -> GraphQueueState {
        let store = try CommanderPrivateStore(root.appendingPathComponent("provider"))
        guard let data = try store.read("provider.json", maximum: 32 * 1024 * 1024) else { throw CloudConnection.failure("cloud_changed") }
        let saved = try JSONDecoder().decode(Persisted.self, from: data)
        let state = GraphQueueState(); state.nodes = saved.nodes; state.writes = saved.writes; state.uploads = saved.uploads ?? [:]; state.providerStore = store
        state.downloadRequests = saved.downloadRequests ?? 0
        return state
    }
    let lock = NSLock(), drive = "b!QueueNativeDrive"
    var nodes: [String: Node] = ["home": .init(id: "home", name: "root"), "a": .init(id: "a", name: "Projects", parent: "home"), "b": .init(id: "b", name: "Reports", parent: "a")]
    var writes: [String] = [], holdUpload = false, swapParentAfterUpload = false, holdAuthorityAfterUpload = false
    var graphRequests = 0, listedEntries = 0, downloadRequests = 0
    var reportedFolderSizes: [String: Int64] = [:]
    var omitsContentTags = false
    var readsUnavailable = false
    var afterDownload: (() throws -> Void)?
    var lookupErrorCode: String?, lookupFacet: String?
    var plainMetadataWrongIDFor: String?
    var foreignAfterUploadNumber: Int?
    var occupyUploadNameOnPut: String?
    var replaceFileAfterRename: String?
    var replacedForTest: Node?
    var heldRenameName: String?
    var holdReplacementBackupRename = false
    var holdSourceRetentionRename = false
    var holdReadsAfterLocalRetention: URL?
    var holdReadsAfterUploadReceipt: URL?
    var failRenameName: String?, failRenameCount = 0
    var holdPrivateRootCreation = false
    var holdUploadNumber: Int?
    var addChildDuringRetirement = false
    var occupyUndoOriginal = false
    var rotateChildTagsOnStagingRename = false
    private var holding: [ObjectIdentifier: GraphQueueProtocol] = [:]
    func dictionary(_ n: Node) -> [String: Any] {
        var parent: [String: Any] = ["driveId": drive]
        if let id = n.parent { parent["id"] = id }
        var value: [String: Any] = ["id": n.id, "name": n.name, "parentReference": parent, "eTag": "v\(n.version)"]
        if let data = n.data {
            value["file"] = [:]; value["size"] = data.count
            if !omitsContentTags { value["cTag"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
            value["@microsoft.graph.downloadUrl"] = "https://owned-download.invalid/" + n.id
        } else {
            value["folder"] = [:]
            value["size"] = reportedFolderSizes[n.id]
        }
        if n.id == "home" { value["root"] = [:] }
        return value
    }
    func countHeld() -> Int { lock.withLock { holding.count } }
    func remove(_ sender: GraphQueueProtocol) { lock.withLock { _ = holding.removeValue(forKey: ObjectIdentifier(sender)) } }
    func restoreParent() { lock.withLock { nodes.removeValue(forKey: "replacement"); nodes["b"]!.name = "Reports"; swapParentAfterUpload = false } }
    func bytes(_ name: String, parent: String = "b") -> Data? { lock.withLock { nodes.values.first { $0.name == name && $0.parent == parent }?.data } }
    func download(_ url: URL, below root: URL) throws -> (URL, URLResponse) {
        guard url.host == "owned-download.invalid", let id = url.path.split(separator: "/").last.map(String.init),
              let bytes = lock.withLock({ nodes[id]?.data }) else { throw CloudConnection.failure("cloud_changed") }
        lock.withLock { downloadRequests += 1 }
        let file = root.appendingPathComponent(UUID().uuidString + ".download")
        try bytes.write(to: file)
        try afterDownload?()
        return (file, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
    private func requestBody(_ request: URLRequest, maximum: Int = 1024 * 1024) -> Data {
        if let body = request.httpBody { precondition(body.count <= maximum); return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var bytes = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; bytes.append(contentsOf: buffer.prefix(count)); precondition(bytes.count <= maximum) }
        precondition(bytes.count <= maximum)
        return bytes
    }
    func response(_ sender: GraphQueueProtocol, request: URLRequest) throws -> (Int, Data)? {
        try lock.withLock {
            func result(_ status: Int, _ value: Any) throws -> (Int, Data) { (status, try JSONSerialization.data(withJSONObject: value)) }
            if request.url?.host == "owned-upload.invalid" {
                precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
                let id = request.url!.lastPathComponent, method = request.httpMethod ?? "GET"
                guard var upload = uploads[id], !expiredUploads.contains(id) else { return try result(410, ["error": ["code": "uploadSessionNotFound"]]) }
                if method == "GET" {
                    queriedUploadOffsets.append(upload.bytes.count)
                    return try result(200, ["nextExpectedRanges": ["\(upload.bytes.count)-"]])
                }
                precondition(method == "PUT")
                let range = request.value(forHTTPHeaderField: "Content-Range") ?? ""
                let parts = range.dropFirst("bytes ".count).split(separator: "/")
                guard range.hasPrefix("bytes "), parts.count == 2, let size = Int(parts[1]) else { throw CloudConnection.failure("cloud_invalid") }
                let ends = parts[0].split(separator: "-")
                guard ends.count == 2, let start = Int(ends[0]), let end = Int(ends[1]), start == upload.bytes.count,
                      size > 0, end >= start, end < size, upload.size == nil || upload.size == size else { throw CloudConnection.failure("cloud_changed") }
                let bytes = requestBody(request, maximum: 4 * 1024 * 1024)
                guard bytes.count == end - start + 1, request.value(forHTTPHeaderField: "Content-Length") == String(bytes.count),
                      end == size - 1 || bytes.count % 327_680 == 0 else { throw CloudConnection.failure("cloud_invalid") }
                upload.size = size; upload.starts.append(start); upload.bytes.append(bytes); uploads[id] = upload
                fragmentRequests += 1; writes.append("fragment")
                if swapParentAfterFragment == fragmentRequests {
                    nodes["b"]!.name = "Old reports"
                    nodes["replacement"] = .init(id: "replacement", name: "Reports", parent: "a")
                }
                let complete = upload.bytes.count == size
                if complete {
                    var node = nodes[upload.fileID] ?? Node(id: upload.fileID, name: upload.name, parent: upload.parent, data: Data())
                    node.data = upload.bytes; node.version += 1; nodes[node.id] = node; writes.append("upload")
                }
                try persist()
                if crashFragmentNumber == fragmentRequests {
                    guard CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--native-chunk-child",
                          CommandLine.arguments[2].hasPrefix("/private/tmp/OpenCommander-NativeChunkCrash-"), let providerStore else { throw CloudConnection.failure("cloud_invalid") }
                    try providerStore.write(Data(String(upload.bytes.count).utf8), name: "chunk-committed.txt", maximum: 100)
                    print("EXPECTED_KILL own native chunk child after persisted accepted fragment, before reply"); fflush(stdout)
                    guard kill(getpid(), SIGKILL) == 0 else { throw POSIXError(.EIO) }; while true { pause() }
                }
                if holdFragmentNumber == fragmentRequests || (holdFinalFragment && complete) { holding[ObjectIdentifier(sender)] = sender; return nil }
                if complete {
                    let response = try result(201, dictionary(nodes[upload.fileID]!))
                    if replaceCompletedChunkWithIdenticalFile {
                        nodes.removeValue(forKey: upload.fileID)
                        let foreign = "same-bytes-foreign-file"
                        nodes[foreign] = .init(id: foreign, name: upload.name, parent: upload.parent, data: upload.bytes)
                    }
                    return response
                }
                return try result(202, ["nextExpectedRanges": ["\(upload.bytes.count)-"]])
            }
            if request.url?.host == "login.microsoftonline.com" {
                precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
                return try result(200, ["access_token": "OWNED_QUEUE_ACCESS", "refresh_token": "OWNED_QUEUE_ROTATED", "expires_in": 3600])
            }
            precondition(request.url?.host == "graph.microsoft.com" && request.value(forHTTPHeaderField: "Authorization") == "Bearer OWNED_QUEUE_ACCESS")
            graphRequests += 1
            // URL.path already decodes one level. A literal %23 in a valid name
            // must not be decoded a second time into a different '#'-name.
            let path = request.url!.path, method = request.httpMethod ?? "GET"
            if method == "GET", readsUnavailable { return try result(503, [:]) }
            if method == "GET", let receipt = holdReadsAfterUploadReceipt,
               FileManager.default.fileExists(atPath: receipt.path) {
                holding[ObjectIdentifier(sender)] = sender; return nil
            }
            if method == "GET", let root = holdReadsAfterLocalRetention {
                guard root.path.hasPrefix("/private/tmp/OpenCommander-NativeLocalCancel-") else { throw CloudConnection.failure("cloud_invalid") }
                if try FileManager.default.contentsOfDirectory(atPath: root.path).contains(where: { $0.hasPrefix(".OpenCommander-Moved-") }) {
                    holding[ObjectIdentifier(sender)] = sender; return nil
                }
            }
            let parts = String(path.dropFirst("/v1.0/".count)).split(separator: "/").map(String.init)
            if parts.count == 2 && parts[0] == "drives" { return try result(200, ["id": drive]) }
            var parent = "home", index = 0
            if parts.starts(with: ["me", "drive", "root"]) { index = 3 }
            else if parts.count >= 4 && (parts.starts(with: ["me", "drive", "items"]) || parts[0] == "drives") {
                parent = parts[3]; index = 4
                if parent.hasSuffix(":") { parent.removeLast() }
            } else if parts.count == 3 && parts[0] == "drives" && parts[2] == "root" { index = 3 }
            else { throw CloudConnection.failure("cloud_invalid") }
            if index == parts.count {
                guard var node = nodes[parent] else { return try result(404, ["error": ["code": "itemNotFound"]]) }
                if let expected = request.value(forHTTPHeaderField: "If-Match"), expected != "v\(node.version)" {
                    return try result(412, ["error": ["code": "preconditionFailed"]])
                }
                if method == "PATCH" {
                    let originalName = node.name
                    let body = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
                    if let name = body["name"] as? String, name == failRenameName, failRenameCount > 0 {
                        failRenameCount -= 1
                        return try result(500, ["error": ["code": "internalServerError"]])
                    }
                    if let name = body["name"] as? String { node.name = name }
                    if let reference = body["parentReference"] as? [String: Any], let id = reference["id"] as? String { node.parent = id }
                    if nodes.values.contains(where: { $0.id != node.id && $0.parent == node.parent && OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(node.name) }) {
                        return try result(409, ["error": ["code": "nameAlreadyExists"]])
                    }
                    node.version += 1; nodes[parent] = node; writes.append("rename")
                    if rotateChildTagsOnStagingRename, node.data == nil, node.name != originalName,
                       originalName.hasPrefix(".OpenCommander-") {
                        for id in Array(nodes.keys) where nodes[id]?.data != nil {
                            var ancestor = nodes[id]?.parent
                            while let candidate = ancestor, candidate != node.id {
                                ancestor = nodes[candidate]?.parent
                            }
                            if ancestor == node.id { nodes[id]!.version += 1 }
                        }
                    }
                    if replaceFileAfterRename == node.name {
                        replaceFileAfterRename = nil
                        let original = nodes.values.first { $0.data != nil }!
                        replacedForTest = original; nodes.removeValue(forKey: original.id)
                        nodes["late-foreign-file"] = .init(id: "late-foreign-file", name: original.name, parent: original.parent, data: original.data)
                    }
                    if addChildDuringRetirement && node.name.hasPrefix(".OpenCommander-Undo-") {
                        addChildDuringRetirement = false
                        nodes["late-undo-child"] = .init(id: "late-undo-child", name: "Late.txt", parent: node.id, data: Data("concurrent child must survive".utf8))
                        if occupyUndoOriginal {
                            occupyUndoOriginal = false
                            nodes["foreign-original-name"] = .init(id: "foreign-original-name", name: originalName, parent: node.parent, data: Data("foreign original name must survive".utf8))
                        }
                    }
                    try persist(node.name)
                    if heldRenameName == node.name || (holdSourceRetentionRename && node.name.hasPrefix(".OpenCommander-Moved-")) ||
                        (holdReplacementBackupRename && node.name.hasPrefix(".OpenCommander-Replaced-")) {
                        holding[ObjectIdentifier(sender)] = sender; return nil
                    }
                } else if method == "DELETE" { nodes.removeValue(forKey: parent); writes.append("delete"); try persist(); return (204, Data()) }
                else { precondition(method == "GET") }
                var value = dictionary(node)
                if method == "GET", parent == plainMetadataWrongIDFor, request.url?.query == nil { value["id"] = "foreign-parent" }
                return try result(200, value)
            }
            if parts[index] == "children" {
                if method == "POST" {
                    let body = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
                    guard let name = body["name"] as? String, body["folder"] is [String: Any], body["@microsoft.graph.conflictBehavior"] as? String == "fail" else { throw CloudConnection.failure("cloud_invalid") }
                    guard !nodes.values.contains(where: { $0.parent == parent && OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(name) }) else { return try result(409, ["error": ["code": "nameAlreadyExists"]]) }
                    let node = Node(id: "folder-" + UUID().uuidString, name: name, parent: parent)
                    nodes[node.id] = node; writes.append("mkdir")
                    try persist()
                    if holdPrivateRootCreation && name.hasPrefix(".OpenCommander-Tree-") { holding[ObjectIdentifier(sender)] = sender; return nil }
                    return try result(201, dictionary(node))
                }
                // Model Graph's projection instead of silently returning fields
                // the real API would omit. Missing parent/facets broke saved Undo.
                let selected = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
                    .first(where: { $0.name == "$select" })?.value.map { Set($0.split(separator: ",").map(String.init)) }
                let values = nodes.values.filter { $0.parent == parent }.map { node in
                    let value = dictionary(node)
                    return selected.map { fields in value.filter { fields.contains($0.key) } } ?? value
                }
                listedEntries += values.count
                return try result(200, ["value": values])
            }
            let name = parts[index].hasSuffix(":") ? String(parts[index].dropLast()) : parts[index]
            if method == "GET" && parts[0] == "drives" && holdAuthorityAfterUpload && writes.contains("upload") {
                holding[ObjectIdentifier(sender)] = sender; return nil
            }
            if method == "POST", parts.last == "createUploadSession" {
                let body = try JSONSerialization.jsonObject(with: requestBody(request)) as! [String: Any]
                guard let item = body["item"] as? [String: Any], item["name"] as? String == name,
                      item["@microsoft.graph.conflictBehavior"] as? String == "fail",
                      !nodes.values.contains(where: { $0.parent == parent && OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(name) }) else {
                    return try result(409, ["error": ["code": "nameAlreadyExists"]])
                }
                let id = UUID().uuidString, fileID = "chunk-file-" + UUID().uuidString
                uploads[id] = Upload(parent: parent, name: name, fileID: fileID)
                if sessionPlaceholder { nodes[fileID] = .init(id: fileID, name: name, parent: parent, data: Data()) }
                writes.append("session"); try persist()
                return try result(200, ["uploadUrl": "https://owned-upload.invalid/" + id])
            }
            if method == "PUT" {
                precondition(parts.last == "content")
                if occupyUploadNameOnPut == name {
                    occupyUploadNameOnPut = nil
                    nodes["competing-upload"] = .init(id: "competing-upload", name: name, parent: parent,
                                                     data: requestBody(request))
                }
                if nodes.values.contains(where: { $0.parent == parent && OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(name) }) {
                    return try result(409, ["error": ["code": "nameAlreadyExists"]])
                }
                let item = Node(id: "file-" + UUID().uuidString, name: name, parent: parent, data: requestBody(request))
                nodes[item.id] = item; writes.append("upload")
                if foreignAfterUploadNumber == writes.filter({ $0 == "upload" }).count {
                    foreignAfterUploadNumber = nil
                    nodes["mid-upload-foreign"] = .init(id: "mid-upload-foreign", name: "Foreign.txt", parent: parent, data: Data("foreign child must remain".utf8))
                }
                try persist()
                if swapParentAfterUpload { nodes["b"]!.name = "Old reports"; nodes["replacement"] = .init(id: "replacement", name: "Reports", parent: "a") }
                if holdUpload || holdUploadNumber == writes.filter({ $0 == "upload" }).count { holding[ObjectIdentifier(sender)] = sender; return nil }
                return try result(201, dictionary(item))
            }
            precondition(method == "GET")
            if let lookupErrorCode { return try result(404, ["error": ["code": lookupErrorCode]]) }
            guard let item = nodes.values.first(where: { $0.parent == parent && OneDriveStorageResolver.nameKey($0.name) == OneDriveStorageResolver.nameKey(name) })
            else { return try result(404, ["error": ["code": "itemNotFound"]]) }
            var value = dictionary(item)
            if let lookupFacet { value[lookupFacet] = [:] }
            return try result(200, value)
        }
    }
}
final class GraphQueueProtocol: URLProtocol {
    static var state: GraphQueueState!
    private var owner: GraphQueueState?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        owner = Self.state
        do {
            guard let (status, data) = try owner!.response(self, request: request) else { return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { owner?.remove(self) }
}
@MainActor enum NativeGraphQueueQA {
    static func createdFolderUndo() async throws {
        func check(_ condition: Bool, _ message: String) throws {
            guard condition else { throw NSError(domain: message, code: 1) }
        }
        let state = GraphQueueState()
        GraphQueueProtocol.state = state
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens())
        let account = try await client.accountIdentity()
        guard let payload = try await PersistentOnlineUndo.createNativeFolder("New empty folder", parent: nil, client: client, account: account) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let restored = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(payload))
        try check(restored.current.folderRetirement != nil, "New folder must retain its provider identity for Undo")
        let retiredName = try await PersistentOnlineUndo.undo(restored, client: client)
        let retired = try await client.metadata(restored.current.id)
        try check(retiredName == restored.current.folderRetirement?.name && retired.name == retiredName,
                  "Undo must retain the newly created folder by its original provider ID")

        guard let changed = try await PersistentOnlineUndo.createNativeFolder("Folder edited after creation", parent: nil, client: client, account: account) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        state.lock.withLock {
            state.nodes["concurrent-child"] = .init(id: "concurrent-child", name: "Keep.txt",
                parent: changed.current.id, data: Data("Concurrent content".utf8))
        }
        let writes = state.lock.withLock { state.writes }
        do {
            _ = try await PersistentOnlineUndo.undo(changed, client: client)
            fatalError("Undo accepted a child added after folder creation")
        } catch {
            try check(state.lock.withLock { state.writes == writes }, "Refused Undo must not mutate the edited folder")
        }
        let children = try await client.toolChildren(of: changed.current.id)
        try check(children.map(\.id) == ["concurrent-child"], "Undo lost the concurrently added child")
        print("PASS OneDrive new-folder Undo restores its saved receipt and preserves later children")
    }
    static func latePublicationRace() async throws { try await runTrees(only: ["final-same-byte-child-swap"]) }
    static func scaling() async throws { try await runTreeScaling() }
    static func queuedScaling() async throws { try await runTreeScaling(queued: true) }
    static func treeProcessRecovery() async throws { try await runTreeProcessCrash() }
    static func treeReadbackBudget() async throws {
        for omitsContentTags in [false, true] {
            try await runTreeScaling(counts: [4, 8], expectedReadsPerFile: omitsContentTags ? 5 : 4,
                                     omitsContentTags: omitsContentTags)
        }
    }
    static func crashChild(_ root: URL, phase: String) async throws { try await nativeCrashChild(root, phase: phase) }
    static func keepBothRace() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("OpenCommander-GraphKeepBoth-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let state = GraphQueueState()
        GraphQueueProtocol.state = state
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let id = UUID().uuidString
        let browser = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(),
                                     downloadFile: { try state.download($0, below: root) })
        let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { id },
                                                     nativeBrowser: { _ in browser })
        var roots = CloudTransferCheckpoints.Roots()
        roots.uploads = root.appendingPathComponent("uploads")
        let bound = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"),
                                           validateBindings: bound.validateBindings, execute: bound.execute)
        let name = "Grüsse.txt"
        let originalBytes = Data("pre-existing provider file".utf8)
        let copyBytes = Data("owned local file to copy".utf8)
        let original = root.appendingPathComponent(name)
        try copyBytes.write(to: original, options: .withoutOverwriting)
        state.lock.withLock {
            state.nodes["original-file"] = .init(id: "original-file", name: name, parent: "b", data: originalBytes)
        }
        func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !value() { throw NSError(domain: message, code: 1) }
        }
        var acknowledged = Set<UUID>()
        func waitForResult(_ id: UUID) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while !queue.snapshot().contains(where: { $0.id == id && [.completed, .failed].contains($0.state) }) {
                try require(ContinuousClock.now < deadline, "Keep Both upload did not settle")
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        for number in 2...5 {
            let listing = try await browser.children(of: "b")
            let chosen = OneDriveConflictNames.available(name, folder: false, existing: listing.map(\.name))
            try require(chosen == "Grüsse (\(number)).txt", "Keep Both used an occupied or stale name")
            let prepared = root.appendingPathComponent(chosen)
            try fm.copyItem(at: original, to: prepared)
            let job = try await PendingCloudUpload.prepare(prepared, source: original.path, client: browser, parent: "b",
                account: browser.accountIdentity(), root: roots.uploads)
            let request = try await bound.request(.upload(job))
            state.lock.withLock {
                if number == 3 {
                    state.nodes["competing-before-put"] = .init(id: "competing-before-put", name: chosen, parent: "b", data: copyBytes)
                } else if number == 4 { state.occupyUploadNameOnPut = chosen }
            }
            let queueID = try queue.enqueue(request)
            try await waitForResult(queueID)
            if number == 3 || number == 4 {
                func requireConflict(_ phase: String) throws {
                    let failed = queue.snapshot().first { $0.id == queueID }
                    try require(failed?.state == .failed && failed?.historyCommitted != true && (try queue.result(queueID)) == nil,
                                "OneDrive adopted identical foreign bytes \(phase)")
                    try require(state.bytes(chosen) == copyBytes, "Late conflict overwrote or removed the competing object")
                }
                try requireConflict(number == 3 ? "before the first upload" : "after the rejected PUT")
                if number == 4 {
                    try queue.resume(queueID)
                    try await waitForResult(queueID)
                    try requireConflict("after retrying a definitive 409")
                }
            } else {
                try require(state.bytes(chosen) == copyBytes && (try queue.result(queueID)) != nil, "Copy used wrong name or bytes")
                try await bound.commitCompleted(queue, id: queueID) { id, _ in _ = acknowledged.insert(id) }
            }
        }
        let final = try await browser.children(of: "b")
        try require(acknowledged.count == 2 && final.count == 5 &&
                    final.contains { $0.name == name && $0.id == "original-file" } &&
                    final.contains { $0.name == "Grüsse (3).txt" && $0.id == "competing-before-put" } &&
                    final.contains { $0.name == "Grüsse (4).txt" && $0.id == "competing-upload" } &&
                    state.bytes(name) == originalBytes && state.bytes("Grüsse (2).txt") == copyBytes &&
                    state.bytes("Grüsse (5).txt") == copyBytes && Data(contentsOf: original) == copyBytes,
                    "Native OneDrive copy sequence lost source data, identity or History")
        print("PASS native Graph Keep Both refuses identical foreign bytes on first upload and after 409 Retry; verified copies and receipts stay distinct")
    }
    static func run() async throws {
        try await keepBothRace()
        let fm = FileManager.default
        func require(_ value: @autoclosure () throws -> Bool, _ reason: String) throws { if try !value() { throw NSError(domain: reason, code: 1) } }
        func wait(_ value: () -> Bool) async throws {
            for _ in 0..<1500 { if value() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
            throw NSError(domain: "Native Graph queue timeout", code: 1)
        }
        for mode in ["copy-restart", "legacy-copy-restart", "move-and-undo", "parent-swap", "cancel-authority"] {
            let restartsCopy = mode == "copy-restart" || mode == "legacy-copy-restart"
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeGraphQueue-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let store = GraphQueueTokens(), id = UUID().uuidString
            let browser = OneDriveClient(clientID: id, session: session, store: store, downloadFile: { try state.download($0, below: root) })
            let selectedFolder = try await browser.children(of: "a").first { $0.id == "b" }
            try require(selectedFolder?.parentReference?.id == "a" && selectedFolder?.parentReference?.driveId == state.drive,
                        "Graph listing projection lost the actual parent needed by durable Undo")
            var browserProgressEvents = 0
            browser.transferProgress = { _, _, _ in browserProgressEvents += 1 }
            browser.uploadSessionDirectory = root.appendingPathComponent("native-upload-sessions")
            let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { id }, nativeBrowser: { _ in browser })
            var roots = CloudTransferCheckpoints.Roots(); roots.uploads = root.appendingPathComponent("uploads")
            let bound = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let original = root.appendingPathComponent("NativeGraph-" + mode + ".txt"), bytes = Data(("actual native Graph queue " + mode).utf8)
            try bytes.write(to: original)
            var job = try await PendingCloudUpload.prepare(original, source: original.path, client: browser, parent: "b", account: browser.accountIdentity(),
                moveOriginal: restartsCopy ? nil : original, moveDestination: restartsCopy ? nil : "OwnedGraph:/" + original.lastPathComponent, root: roots.uploads)
            try require(job.parentPath == "/Projects/Reports", "Native journal lost canonical parent")
            if mode == "legacy-copy-restart" {
                job.nativeFlatAttemptTracking = nil
                let journal = try CommanderPrivateStore(PendingCloudUpload.folder(job, root: roots.uploads))
                let oldFormat = try JSONEncoder().encode(job)
                try require(!(try JSONSerialization.jsonObject(with: oldFormat) as? [String: Any] ?? [:]).keys.contains("nativeFlatAttemptTracking"),
                            "Legacy fixture unexpectedly encodes the new upload attempt format")
                try journal.write(oldFormat, name: "job.json", maximum: 32 * 1024 * 1024)
            }
            let attempt = PendingCloudUpload.folder(job, root: roots.uploads).appendingPathComponent("native-upload-attempt")
            try require(CloudTransferCheckpoints.queueRecoveryEligible(.upload(job), roots: roots, client: factory.client),
                "Prepared native flat upload recovery would bypass durable admission")
            if mode == "copy-restart" {
                let staged = PendingCloudUpload.folder(job, root: roots.uploads).appendingPathComponent("data").appendingPathComponent(job.name)
                let saved = staged.deletingLastPathComponent().appendingPathComponent("saved-original")
                try fm.moveItem(at: staged, to: saved)
                try fm.createSymbolicLink(at: staged, withDestinationURL: saved)
                try require(!CloudTransferCheckpoints.queueRecoveryEligible(.upload(job), roots: roots, client: factory.client), "Symlink staging selected automatic queued recovery")
                try fm.removeItem(at: staged)
                try fm.createDirectory(at: staged, withIntermediateDirectories: false)
                try require(!CloudTransferCheckpoints.queueRecoveryEligible(.upload(job), roots: roots, client: factory.client), "Directory staging selected flat queued recovery")
                try fm.removeItem(at: staged); try fm.moveItem(at: saved, to: staged)
                try require(!CloudTransferCheckpoints.queueRecoveryEligible(.upload(job), roots: roots, client: { _ in throw CloudConnection.failure("cloud_undo_account") }), "Missing account selected queued recovery")
                try require(CloudTransferCheckpoints.queueRecoveryEligible(.upload(job), roots: roots, client: factory.client), "Restored original staging did not permit queue recovery")
            }
            let request = try await bound.request(.upload(job))
            try require(request.remote.count == 1 && request.remote[0].namespace.hasPrefix("onedrive:") && request.remote[0].parentProviderID == "b" && request.remote[0].components == ["Projects", "Reports", original.lastPathComponent], "Native queue invented/missed actual target identity")
            state.lock.withLock { state.holdUpload = restartsCopy; state.swapParentAfterUpload = mode == "parent-swap"; state.holdAuthorityAfterUpload = mode == "cancel-authority" }
            let queueRoot = root.appendingPathComponent("queue")
            var q: CloudTransferQueue? = try .init(directory: queueRoot, validateBindings: bound.validateBindings, execute: bound.execute)
            let queueID = try q!.enqueue(request)
            if restartsCopy {
                try await wait { state.countHeld() > 0 }; try q!.control(queueID, .pause)
                try await wait { q!.snapshot()[0].state == .paused }
                try require(fm.fileExists(atPath: attempt.path) == (mode == "copy-restart"),
                            "Upload attempt marker does not match journal format")
                q = nil
                state.lock.withLock { state.holdUpload = false }
                q = try .init(directory: queueRoot, validateBindings: bound.validateBindings, execute: bound.execute)
                try require(q!.snapshot()[0].id == queueID && q!.snapshot()[0].state == .paused, "Native paused queue identity lost on reopen")
                try q!.resume(queueID)
            }
            if mode == "cancel-authority" {
                try await wait { state.countHeld() > 0 }
                let began = Date(); try q!.control(queueID, .cancel)
                try await wait { q!.snapshot()[0].state == .cancelled }
                try require(Date().timeIntervalSince(began) < 2 && (try q!.result(queueID)) == nil && Data(contentsOf: original) == bytes && state.bytes(original.lastPathComponent) == bytes,
                    "Cancel before native source retention failed to stop authority I/O or lost either exact file")
                print("PASS native Graph Cancel interrupts held directory authority before source retention; source/copy exact, no success receipt")
                continue
            }
            try await wait { [.completed, .failed].contains(q!.snapshot()[0].state) }
            if mode == "parent-swap" {
                try require(q!.snapshot()[0].state == .failed && (try q!.result(queueID)) == nil && Data(contentsOf: original) == bytes,
                    "Native changed-parent move retained source or published success")
                try require(state.bytes(original.lastPathComponent) == bytes, "Native ID-targeted upload lost original actual folder bytes")
                state.restoreParent(); try q!.resume(queueID)
                try await wait { [.completed, .failed].contains(q!.snapshot()[0].state) }
            }
            try require(q!.snapshot()[0].state == .completed && state.bytes(original.lastPathComponent) == bytes, "Native queue did not verify final bytes")
            try require(q!.snapshot()[0].progress.total == Int64(bytes.count) && q!.snapshot()[0].progress.bytes == Int64(bytes.count) &&
                q!.snapshot()[0].progress.fileTotal == 1 && q!.snapshot()[0].progress.files == 1 && browserProgressEvents == 0,
                "Native progress lost total/file counters or leaked into browser callback")
            guard case .cloud(let record) = try q!.result(queueID)!.operations[0] else { throw NSError(domain: "Missing native cloud result", code: 1) }
            var acknowledgments = 0
            try await bound.commitCompleted(q!, id: queueID) { _, _ in acknowledgments += 1 }
            try require(acknowledgments == 1 && q!.snapshot()[0].historyCommitted == true, "Native completion was not acknowledged")
            if restartsCopy {
                try require(try Data(contentsOf: original) == bytes && record.undo == nil, "Ambiguous committed native copy invented destructive Undo/source cleanup")
                try require(state.lock.withLock { state.writes == ["upload"] }, "Resumed copy replayed a Graph mutation")
            } else {
                try require(!fm.fileExists(atPath: original.path), "Native move left visible original")
                guard let undo = record.undo else { throw NSError(domain: "Missing native move Undo", code: 1) }
                _ = try await PersistentOnlineUndo.undo(undo, client: browser)
                try require(try Data(contentsOf: original) == bytes && state.bytes(original.lastPathComponent) == nil, "Native two-sided local move Undo lost source/target state")
            }
            print("PASS native Graph actual client/factory \(mode): canonical parent/leaf claims, exact data, durable acknowledgment and safe recovery; own fixture \(root.path)")
        }
        for moving in [true, false] {
        for direction in ["graph-to-google", "google-to-graph", "graph-to-dropbox", "dropbox-to-graph"] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeGraphCross-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let id = UUID().uuidString, browser = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            let backendKind = direction.contains("dropbox") ? "dropbox" : "drive"
            let backendNamespace = backendKind == "dropbox" ? "dropbox:" : "gdrive:"
            let google = try Backend(root.appendingPathComponent("Provider"), kind: backendKind)
            let factory = CommanderTransferClientFactory(clouds: { [google.profile] }, remotes: { [] }, nativeID: { id },
                cloudBrowser: { _ in google.client() }, nativeBrowser: { _ in browser })
            var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("cross")
            roots.uploads = root.appendingPathComponent("sibling-uploads")
            var resolutionPasses = 0
            let bound = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: { binding, path, writing in
                resolutionPasses += 1
                return try await factory.storageReservations(binding, path: path, writing: writing)
            })
            let name = "Cross-" + direction + ".txt", bytes = Data(("native/provider boundary " + direction).utf8)
            let source: any CommanderOnlineClient, target: any CommanderOnlineClient
            let sourceParent: String?, targetParent: String?
            if direction.hasPrefix("graph-to-") {
                state.lock.withLock { state.nodes["source-file"] = .init(id: "source-file", name: name, parent: "b", data: bytes) }
                source = browser; target = google.client(); sourceParent = "b"; targetParent = nil
            } else {
                try bytes.write(to: google.root.appendingPathComponent(name))
                source = google.client(); target = browser; sourceParent = nil; targetParent = "b"
            }
            let item = try await source.children(of: sourceParent).first { $0.name == name }!
            var job = try await PendingCrossCloudMove.prepare(item, source: source, target: target, parent: targetParent, name: name,
                sourceLocation: "OwnedSource:/" + name, destinationLocation: "OwnedTarget:/" + name, move: moving, root: roots.crossMoves)
            if !moving && direction == "graph-to-dropbox" {
                // Persist the pre-optimization shape, including omission of the
                // new optional flag, to verify an actual old journal can run.
                job.copySourceLeafOnly = nil
                let manifest = PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("job.json")
                try JSONEncoder().encode(job).write(to: manifest, options: .atomic)
            }
            let narrow = job.copySourceLeafOnly == true && !moving
            let beforeResolution = resolutionPasses
            let request = try await bound.request(.crossMove(job))
            try require(resolutionPasses - beforeResolution == (narrow ? 3 : 4), "Copy did not reduce storage resolution passes or changed legacy/move admission")
            try require(request.kind == (moving ? .crossMove : .crossCopy), "Copy lost its distinct durable request kind")
            let sourceNamespace = direction.hasPrefix("graph-to-") ? "onedrive:" : backendNamespace
            try require(request.remote.filter { $0.namespace.hasPrefix(sourceNamespace) }.allSatisfy { $0.writing == moving }, "Copy requested destructive source authority")
            try require(CloudTransferCheckpoints.queueRecoveryEligible(.crossMove(job), roots: roots, client: factory.client),
                "Prepared supported cross move recovery would bypass durable admission")
            try require(job.singleFile == true && request.bindings.count == 2 && request.remote.count == (narrow ? 3 : 4) &&
                request.remote.contains { $0.namespace.hasPrefix("onedrive:") && $0.components.starts(with: ["Projects", "Reports"]) } &&
                request.remote.contains { $0.namespace.hasPrefix(backendNamespace) }, "Hybrid cross move lost provider/entry identities")
            if !moving {
                let sourceClaims = request.remote.filter { $0.namespace.hasPrefix(sourceNamespace) }
                let file = sourceClaims.first { $0.components.last == name }!
                let sibling = CloudTransferQueue.RemoteAccess(namespace: file.namespace, components: Array(file.components.dropLast()) + ["Independent-" + name], writing: true)
                let parent = CloudTransferQueue.RemoteAccess(namespace: file.namespace, components: Array(file.components.dropLast()), writing: true)
                try require(sourceClaims.contains { $0.conflicts(parent) }, "Copy lost its source ancestor-write protection")
                try require(sourceClaims.contains { $0.conflicts(sibling) } != narrow, "Copy/legacy sibling reservation scope is incorrect")
            }
            var siblingDestination: URL?
            let siblingBytes = Data("independent sibling upload".utf8)
            let queueRoot = root.appendingPathComponent("queue")
            let interruptedCopy = !moving && direction == "google-to-graph"
            var sourceAfter = bytes
            state.lock.withLock { state.holdUpload = interruptedCopy }
            var q: CloudTransferQueue? = try .init(directory: queueRoot, validateBindings: bound.validateBindings, execute: bound.execute)
            let queueID = try q!.enqueue(request)
            if interruptedCopy {
                try await wait { state.countHeld() > 0 }; try q!.control(queueID, .pause)
                try await wait { q!.snapshot()[0].state == .paused }; q = nil
                sourceAfter = Data("later source version must survive copy Undo".utf8)
                try sourceAfter.write(to: google.root.appendingPathComponent(name))
                state.lock.withLock { state.holdUpload = false }
                q = try .init(directory: queueRoot, validateBindings: bound.validateBindings, execute: bound.execute)
                try require(q!.snapshot()[0].id == queueID && q!.snapshot()[0].state == .paused, "Cross copy restart lost its paused identity")
                let siblingName = "Independent-" + name, stagedSibling = root.appendingPathComponent("Independent-" + name)
                try siblingBytes.write(to: stagedSibling)
                let sibling = try await PendingCloudUpload.prepare(stagedSibling, source: stagedSibling.path, client: source, parent: sourceParent,
                    account: source.accountIdentity(), root: roots.uploads)
                let siblingID = try q!.enqueue(await bound.request(.upload(sibling)))
                try await wait { q!.snapshot().first { $0.id == siblingID }?.state == .completed }
                try require(q!.snapshot()[0].state == .paused && Data(contentsOf: google.root.appendingPathComponent(siblingName)) == siblingBytes,
                    "Paused source-file copy blocked unrelated claimed sibling upload")
                try await bound.commitCompleted(q!, id: siblingID) { _, _ in }
                siblingDestination = google.root.appendingPathComponent(siblingName)
                let downloadsRoot = PendingCrossCloudMove.folder(job, root: roots.crossMoves).appendingPathComponent("download")
                let frozenDownloads = try PendingCloudDownload.pending(root: downloadsRoot)
                try require(frozenDownloads.count == 1, "Copy lost its frozen download")
                let manifest = PendingCloudDownload.folder(frozenDownloads[0], root: downloadsRoot).appendingPathComponent("job.json")
                let originalManifest = try Data(contentsOf: manifest)
                var corrupted = try JSONSerialization.jsonObject(with: originalManifest) as! [String: Any]
                corrupted["content"] = ["": "sha256:" + Data(repeating: 7, count: 32).base64EncodedString()]
                try JSONSerialization.data(withJSONObject: corrupted).write(to: manifest, options: .atomic)
                let writesBefore = state.lock.withLock { state.writes.count }
                try q!.resume(queueID)
                try await wait { [.completed, .failed].contains(q!.snapshot()[0].state) }
                try require(q!.snapshot()[0].state == .failed && (try q!.result(queueID)) == nil &&
                    state.lock.withLock { state.writes.count } == writesBefore && Data(contentsOf: google.root.appendingPathComponent(name)) == sourceAfter,
                    "Changed frozen-download proof published target data or lost the later source")
                try originalManifest.write(to: manifest, options: .atomic)
                try q!.resume(queueID)
            }
            try await wait { [.completed, .failed].contains(q!.snapshot()[0].state) }
            try require(q!.snapshot()[0].state == .completed && q!.snapshot()[0].progress.total == Int64(bytes.count) &&
                q!.snapshot()[0].progress.bytes == Int64(bytes.count) && q!.snapshot()[0].progress.files == 1 && q!.snapshot()[0].progress.fileTotal == 1,
                "Hybrid cross move did not complete with actual staged-byte/file totals")
            guard case .cloud(let record) = try q!.result(queueID)!.operations[0], let undo = record.undo else { throw NSError(domain: "Hybrid cross Undo missing", code: 1) }
            if direction.hasPrefix("graph-to-") {
                try require(state.bytes(name) == (moving ? nil : sourceAfter) && Data(contentsOf: google.root.appendingPathComponent(name)) == bytes, "Graph-to-Google data/retention incorrect")
            } else { try require(state.bytes(name) == bytes && (moving ? !fm.fileExists(atPath: google.root.appendingPathComponent(name).path) : (try Data(contentsOf: google.root.appendingPathComponent(name))) == sourceAfter), "Google-to-Graph data/retention incorrect") }
            try require(moving || undo.sourceRestore == nil, "Copy Undo unexpectedly owns the original source")
            try await bound.commitCompleted(q!, id: queueID) { _, _ in }
            _ = try await PersistentOnlineUndo.undo(undo, client: target, sourceClient: source)
            if direction.hasPrefix("graph-to-") {
                try require(state.bytes(name) == bytes && !fm.fileExists(atPath: google.root.appendingPathComponent(name).path), "Graph-to-Google two-sided Undo failed")
            } else { try require(state.bytes(name) == nil && Data(contentsOf: google.root.appendingPathComponent(name)) == sourceAfter, "Google-to-Graph two-sided Undo failed") }
            if let siblingDestination { try require(Data(contentsOf: siblingDestination) == siblingBytes, "Copy retry/Undo changed independent sibling data") }
            print("PASS actual factory hybrid \(moving ? "move" : "copy") \(direction): both provider namespaces, canonical paths, exact data, learned staged-byte totals and two-sided Undo; own fixture \(root.path)")
        }
        }
        for move in [false, true] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeGraphDownload-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let destination = root.appendingPathComponent("Destination")
            try fm.createDirectory(at: destination, withIntermediateDirectories: false)
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            let name = "Download.txt", bytes = Data("owned native download replacement".utf8), previous = Data("previous local content".utf8)
            state.lock.withLock { state.nodes["download-source"] = .init(id: "download-source", name: name, parent: "b", data: bytes) }
            let target = destination.appendingPathComponent(name); try previous.write(to: target)
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let id = UUID().uuidString, browser = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            browser.uploadSessionDirectory = root.appendingPathComponent("native-upload-sessions")
            let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { id }, nativeBrowser: { _ in browser })
            var roots = CloudTransferCheckpoints.Roots(); roots.downloads = root.appendingPathComponent("downloads")
            let bound = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let item = try await browser.metadata("download-source")
            let job = try await CloudDownloadPublication.prepare(item, client: browser, destination: destination, replace: true,
                move: move, source: "OwnedGraph:/Projects/Reports/" + name, root: roots.downloads)
            // Simulate stopping/failing between the durable intent and queue
            // admission. Local discovery must preserve the immutable decision
            // without downloading, publishing or retaining the remote source.
            let interruptedPreparation = roots.downloads.appendingPathComponent(UUID().uuidString, isDirectory: true)
            _ = try CommanderPrivateStore(interruptedPreparation)
            let discovered = try CloudDownloadPublication.pending(root: roots.downloads)
            try require(discovered.count == 1 && discovered[0].id == job.id && discovered[0].replace,
                "Prepared but unadmitted publication is not discoverable")
            let refusing = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: { _, _, _ in
                throw CloudConnection.failure("cloud_request_failed")
            })
            let failedSession = try CommanderCloudTransferSession(directory: root.appendingPathComponent("unadmitted-queue"), checkpoints: refusing, history: { _, _ in })
            do {
                _ = try await failedSession.admit(.download(discovered[0]))
                throw NSError(domain: "Unexpected admission under failed authority", code: 1)
            } catch {
                try require((error as NSError).domain == "OpenCommander.Cloud", "Admission failed for an unexpected reason")
            }
            try require(failedSession.queue.snapshot().isEmpty && !failedSession.owns(job.id) &&
                CloudDownloadPublication.pending(root: roots.downloads).count == 1 && Data(contentsOf: target) == previous &&
                state.bytes(name) == bytes && state.lock.withLock { state.writes.isEmpty },
                "Failed admission mutated files or lost its recoverable publication")
            let request = try await bound.request(.download(job))
            try require(job.download.itemPath == "/Projects/Reports/Download.txt" && request.remote.count == (move ? 2 : 1) &&
                request.remote.contains { $0.components == ["Projects", "Reports", name] && $0.parentProviderID == "b" }, "Native download lost canonical source/parent authority")
            let queueRoot = root.appendingPathComponent("queue")
            var q: CloudTransferQueue? = try .init(directory: queueRoot, validateBindings: bound.validateBindings, execute: bound.execute)
            let queueID = try q!.enqueue(request)
            try await wait { [.completed, .failed].contains(q!.snapshot()[0].state) }
            try require(q!.snapshot()[0].state == .completed && Data(contentsOf: target) == bytes &&
                state.bytes(name) == (move ? nil : bytes), "Native download replacement failed or source retention incorrect")
            q = nil
            q = try .init(directory: queueRoot, validateBindings: bound.validateBindings, execute: bound.execute)
            try require(q!.snapshot()[0].id == queueID && q!.snapshot()[0].state == .completed, "Native download completion lost on reopen")
            let operations = try q!.result(queueID)!.operations
            try await bound.commitCompleted(q!, id: queueID) { _, _ in }
            for operation in operations.reversed() {
                switch operation {
                case .copy(let files): for file in files.reversed() { try file.undo(move: false) }
                case .cloud(let record):
                    guard let undo = record.undo else { throw NSError(domain: "Native download Undo missing", code: 1) }
                    guard undo.kind == "downloadMove" else {
                        throw NSError(domain: "Replacement download Undo missing its local record", code: 1)
                    }
                    let savedCheckpoint = root.appendingPathComponent("InterruptedUndo.json")
                    func save(_ payload: CloudUndoPayload) throws {
                        try JSONEncoder().encode(payload).write(to: savedCheckpoint, options: .atomic)
                    }
                    // Simulate a lost acknowledgement from the local History
                    // store after writing the intent but before displacement.
                    do {
                        _ = try await PersistentOnlineUndo.undo(undo, client: browser, persistDownloadUndo: { updated in
                            try save(updated)
                            throw POSIXError(.ENOSPC)
                        })
                        throw NSError(domain: "Undo ignored a failed History checkpoint acknowledgement", code: 1)
                    } catch let error as POSIXError where error.code == .ENOSPC {}
                    try require(Data(contentsOf: target) == bytes && state.bytes(name) == bytes,
                                "An unacknowledged local checkpoint displaced the visible file")
                    let saved = try JSONDecoder().decode(CloudUndoPayload.self, from: Data(contentsOf: savedCheckpoint))
                    guard let localData = saved.localCopyUndo else { throw CloudConnection.failure("cloud_undo_changed") }
                    let local = try JSONDecoder().decode(FileUndoRecord.self, from: localData)
                    try require(local.hasLocalReplacementUndoCheckpoint, "Cloud History did not persist the local restore intent")
                    // Interrupt the exact saved local intent just after
                    // retiring the downloaded copy, as if the app exited.
                    do {
                        try local.undo(move: false, checkCancellation: {
                            if !SafeFileOperations.exists(target) { throw CocoaError(.userCancelled) }
                        }, persistReplacementUndo: {
                            var checkpoint = saved
                            checkpoint.localCopyUndo = try JSONEncoder().encode(local)
                            try save(checkpoint)
                        })
                        throw NSError(domain: "The test missed the local interruption boundary", code: 1)
                    } catch let error as CocoaError where error.code == .userCancelled {}
                    let checkpoint = try JSONDecoder().decode(CloudUndoPayload.self, from: Data(contentsOf: savedCheckpoint))
                    try require(!SafeFileOperations.exists(target) && state.bytes(name) == bytes,
                                "Interrupted replacement lost its expected partial state")
                    let writes = state.lock.withLock { state.writes }
                    let restored = state.lock.withLock { state.nodes["download-source"] }
                    state.lock.withLock { state.nodes["download-source"]?.name = undo.current.name }
                    do {
                        _ = try await PersistentOnlineUndo.undo(checkpoint, client: browser, persistDownloadUndo: save)
                        throw NSError(domain: "Retry accepted a remote source removed from its original name", code: 1)
                    } catch let error as NSError where error.domain == "OpenCommander.Cloud" &&
                        error.localizedDescription == "cloud_undo_changed" {}
                    try require(!SafeFileOperations.exists(target) && state.lock.withLock { state.writes } == writes,
                                "Interrupted Undo repeated a provider mutation or changed the local target")
                    state.lock.withLock { state.nodes["download-source"] = restored }
                    _ = try await PersistentOnlineUndo.undo(checkpoint, client: browser, persistDownloadUndo: save)
                    // Reopen again before the success flag is saved. Both
                    // published versions can be recognized without a write.
                    _ = try await PersistentOnlineUndo.undo(checkpoint, client: browser, persistDownloadUndo: save)
                    try require(state.lock.withLock { state.writes } == writes,
                                "Continuing local Undo repeated a provider mutation")
                    print("PASS native Graph download replacement Undo persists before displacing, resumes exact cloud and local versions, and refuses a removed cloud source without repeating its rename")
                default: throw NSError(domain: "Unexpected native download receipt", code: 1)
                }
            }
            try require(Data(contentsOf: target) == previous && state.bytes(name) == bytes, "Native download Undo lost previous destination or original source")
            print("PASS native Graph download \(move ? "move" : "copy"): canonical leaf/parent claims, replacement publication, completed reopen and exact two-sided Undo; own fixture \(root.path)")
        }
        try await runTrees()
        try await runTreeMoves()
        try await runTreeProcessCrash()
        try await runChildLookups()
        print("PASS NATIVE_GRAPH_QUEUE_TOTAL 14 flat/download plus native tree groups; native client and actual factory with synthetic URLSession/file bytes; no real accounts touched")
    }
}

@MainActor private extension NativeGraphQueueQA {
    static func runChildLookups() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeChildLookup-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let state = GraphQueueState(); GraphQueueProtocol.state = state
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        let name = "Literal%23#é 日本語.txt"
        state.nodes["owned-lookup"] = .init(id: "owned-lookup", name: name, parent: "b", data: Data("lookup".utf8))
        let found = try await client.child(named: name, parent: "b", drive: state.drive)
        guard found?.id == "owned-lookup", found?.name == name else { throw NSError(domain: "Child lookup double-decoded or lost actual ID", code: 1) }
        guard try await client.child(named: "Absent.txt", parent: "b", drive: state.drive) == nil else { throw CloudConnection.failure("cloud_changed") }
        for mode in ["bad-name", "missing-parent", "file-parent", "wrong-drive", "denied-404", "remoteItem", "deleted", "root", "case-alias"] {
            state.lookupErrorCode = mode == "denied-404" ? "accessDenied" : nil
            state.lookupFacet = ["remoteItem", "deleted", "root"].contains(mode) ? mode : nil
            let before = state.graphRequests
            var refused = false
            do {
                _ = try await client.child(named: mode == "bad-name" ? "../escape" : mode == "case-alias" ? name.lowercased() : name,
                    parent: mode == "missing-parent" ? "gone" : mode == "file-parent" ? "owned-lookup" : "b",
                    drive: mode == "wrong-drive" ? "foreign-drive" : state.drive)
            } catch { refused = true }
            guard refused, state.writes.isEmpty, mode != "bad-name" || state.graphRequests == before else { throw NSError(domain: "Child lookup accepted unsafe " + mode, code: 1) }
        }
        print("PASS native child lookup: actual provider ID/parent/drive, literal percent/hash/Unicode, typed absence, permission/alias/facet/parent refusals without mutations; own fixture \(root.path)")
    }
    static func runTreeScaling(queued: Bool = false, counts: [Int] = [100, 200],
                               expectedReadsPerFile: Int? = nil, omitsContentTags: Bool = false) async throws {
        var measured: [(files: Int, requests: Int, listed: Int)] = []
        for count in counts {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeTreeScaling-" + UUID().uuidString)
            let fm = FileManager.default
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { if expectedReadsPerFile != nil { try? fm.removeItem(at: root) } }
            let source = root.appendingPathComponent("TreeScale-\(count)")
            try fm.createDirectory(at: source, withIntermediateDirectories: false)
            for index in 0..<count { try Data("exact scaling bytes \(index)".utf8).write(to: source.appendingPathComponent(String(format: "File-%04d.txt", index))) }
            let content = try await RemoteContent.snapshotAsync(source)
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            state.omitsContentTags = omitsContentTags
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            client.uploadSessionDirectory = root.appendingPathComponent("sessions")
            let journals = root.appendingPathComponent("uploads")
            let job = try await PendingCloudUpload.prepare(source, source: source.path, client: client, parent: "b", account: client.accountIdentity(), nativeTreePublication: true, root: journals)
            let start = Date()
            let receipt: CloudUndoPayload
            if queued {
                let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { client.clientID }, nativeBrowser: { _ in client })
                var roots = CloudTransferCheckpoints.Roots(); roots.uploads = journals
                let executor = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
                let request = try await executor.request(.upload(job))
                let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"), validateBindings: executor.validateBindings, execute: executor.execute)
                let id = try queue.enqueue(request)
                for _ in 0..<12000 {
                    if [.completed, .failed].contains(queue.snapshot()[0].state) { break }
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                guard queue.snapshot()[0].state == .completed,
                      case .cloud(let record) = try queue.result(id)!.operations[0], let undo = record.undo else { throw NSError(domain: "Queued scaling did not complete: " + String(describing: queue.snapshot()[0].failure), code: 1) }
                let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
                try await executor.commitCompleted(queue, id: id) { key, operations in _ = try history.acceptCloud(id: key, operations: operations) }
                guard try history.snapshot().history.count == 1, queue.snapshot()[0].historyCommitted == true else { throw CloudConnection.failure("cloud_changed") }
                receipt = undo
            } else {
                guard let undo = try await PendingCloudUpload.resume(job, client: client, root: journals) else { throw CloudConnection.failure("cloud_changed") }
                receipt = undo
            }
            let actual = try await CommanderOnlineTools.contentSnapshot(client, item: client.metadata(receipt.current.id))
            let original = try await RemoteContent.snapshotAsync(source)
            guard actual == content, original == content, receipt.current.folderRetirement != nil else { throw NSError(domain: "Scaling proof lost exact source/destination ownership", code: 1) }
            let metrics = state.lock.withLock { (state.graphRequests, state.listedEntries) }
            if let expectedReadsPerFile {
                let reads = state.lock.withLock { state.downloadRequests }
                guard reads == expectedReadsPerFile * count else {
                    throw NSError(domain: "Unexpected number of file reads: \(reads)", code: 1)
                }
                print("PASS native tree file reads: \(reads) for \(count) files, file cTag omitted: \(omitsContentTags)")
            }
            measured.append((count, metrics.0, metrics.1))
            print("MEASURE native tree mode=\(queued ? "application-queue" : "direct") files=\(count) GraphRequests=\(metrics.0) listedEntries=\(metrics.1) elapsedSeconds=\(Date().timeIntervalSince(start)) ownFixture=\(root.path)")
        }
        guard measured.count == 2,
              measured[1].requests <= measured[0].requests * 3,
              measured[1].listed <= measured[0].listed * 3,
              measured.allSatisfy({ $0.requests <= 250 * $0.files + 400 && $0.listed <= 80 * $0.files + 200 }) else {
            throw NSError(domain: "Native tree repeated sibling/metadata walks exceed linear request scope", code: 1)
        }
        print("PASS native tree scaling \(queued ? "application-queue" : "direct") \(counts.map(String.init).joined(separator: "/")) files: bounded request and listing amplification with exact source/destination/ownership proof; synthetic HTTPS only, not live throughput")
    }
    struct NativeCrashIntent: Codable { let clientID: String; let checkpoint: UUID }
    static func nativeCrashIntent(_ root: URL) throws -> NativeCrashIntent {
        let prefix = "OpenCommander-NativeTreeCrash-"
        guard root.path.hasPrefix("/private/tmp/" + prefix),
              UUID(uuidString: String(root.lastPathComponent.dropFirst(prefix.count))) != nil else { throw CloudConnection.failure("cloud_invalid") }
        let store = try CommanderPrivateStore(root.appendingPathComponent("context"))
        guard let data = try store.read("intent.json", maximum: 4096) else { throw CloudConnection.failure("cloud_invalid") }
        let intent = try JSONDecoder().decode(NativeCrashIntent.self, from: data)
        guard UUID(uuidString: intent.clientID) != nil else { throw CloudConnection.failure("cloud_invalid") }
        return intent
    }
    static func nativeCrashChild(_ root: URL, phase: String) async throws {
        let intent = try nativeCrashIntent(root)
        guard ["publication", "undo"].contains(phase) else { throw CloudConnection.failure("cloud_invalid") }
        let state = try GraphQueueState.reopen(root); GraphQueueProtocol.state = state
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let client = OneDriveClient(clientID: intent.clientID, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        client.uploadSessionDirectory = root.appendingPathComponent("sessions")
        state.crashPhase = phase
        if phase == "publication" {
            let jobs = try PendingCloudUpload.pending(root: root.appendingPathComponent("uploads"))
            guard jobs.count == 1, let job = jobs.first, job.id == intent.checkpoint, job.endpoint == intent.clientID,
                  job.nativeTreePublication == 1, job.name == "Original", job.parent == "b",
                  job.moveIntent?.original == root.appendingPathComponent("Original").path else { throw CloudConnection.failure("cloud_invalid") }
            state.crashRename = job.name
            _ = try await PendingCloudUpload.resumeMove(job, client: client, root: root.appendingPathComponent("uploads"))
        } else {
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
            let entries = try history.snapshot().history
            guard entries.count == 1, case .cloud(let record) = entries[0], let undo = record.undo,
                  undo.endpoint == intent.clientID, undo.kind == "localMove", undo.current.name == "Original",
                  undo.localSourceRestore?.original == root.appendingPathComponent("Original").path,
                  let retained = undo.localSourceRestore?.recovery,
                  URL(fileURLWithPath: retained).deletingLastPathComponent().path == root.path,
                  let proof = undo.current.folderRetirement else { throw CloudConnection.failure("cloud_invalid") }
            state.crashRename = proof.name
            _ = try await PersistentOnlineUndo.undo(undo, client: client)
        }
        throw NSError(domain: "Native tree crash boundary not reached", code: 1)
    }
    static func runTreeProcessCrash() async throws {
        func require(_ value: @autoclosure () throws -> Bool, _ reason: String) throws { if try !value() { throw NSError(domain: reason, code: 1) } }
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeTreeCrash-" + UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let source = root.appendingPathComponent("Original")
        try fm.createDirectory(at: source.appendingPathComponent("Unicode 日本語/Empty"), withIntermediateDirectories: true)
        try Data("persisted native tree process-crash bytes 👋".utf8).write(to: source.appendingPathComponent("Unicode 日本語/Proof.txt"))
        let content = try await RemoteContent.snapshotAsync(source)
        let initial = GraphQueueState(); GraphQueueProtocol.state = initial
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let id = UUID().uuidString
        let client = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(), downloadFile: { try initial.download($0, below: root) })
        let journals = root.appendingPathComponent("uploads")
        let job = try await PendingCloudUpload.prepare(source, source: source.path, client: client, parent: "b", account: client.accountIdentity(),
            moveOriginal: source, moveDestination: "OwnedGraph:/Original", nativeTreePublication: true, root: journals)
        do {
            let store = try CommanderPrivateStore(root.appendingPathComponent("context"))
            try store.write(JSONEncoder().encode(NativeCrashIntent(clientID: id, checkpoint: job.id)), name: "intent.json", maximum: 4096)
            initial.providerStore = try CommanderPrivateStore(root.appendingPathComponent("provider"))
            try initial.persist(); initial.providerStore = nil
        }
        func killChild(_ phase: String) async throws {
            let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["--native-tree-crash-child", root.path, phase]
            try child.run()
            for _ in 0..<600 { if !child.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
            if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit(); throw NSError(domain: "Native tree child timeout " + phase, code: 1) }
            child.waitUntilExit()
            try require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "Native tree child did not reach expected SIGKILL " + phase)
            let store = try CommanderPrivateStore(root.appendingPathComponent("provider"))
            try require(try store.read(phase + "-committed.txt", maximum: 100) == Data(phase.utf8), "Native tree child did not persist expected committed boundary")
        }
        try await killChild("publication")
        let beforeRetention = try await RemoteContent.snapshotAsync(source)
        try require(beforeRetention == content, "Native publication crash removed original source")
        var provider: GraphQueueState? = try GraphQueueState.reopen(root); GraphQueueProtocol.state = provider
        let uploadedNode = provider!.lock.withLock { provider!.nodes.values.first { $0.parent == "b" && $0.name == "Original" } }
        try require(uploadedNode != nil, "Native publication crash did not leave final simulated server tree")
        let before = provider!.writes.count
        var reopened: OneDriveClient? = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(), downloadFile: { url in
            guard let provider else { throw CloudConnection.failure("cloud_invalid") }; return try provider.download(url, below: root)
        }, retrySleep: { _ in })
        reopened!.uploadSessionDirectory = root.appendingPathComponent("sessions")
        let pending = try PendingCloudUpload.pending(root: journals)
        try require(pending.count == 1 && pending[0].id == job.id, "Native restart lost original checkpoint")
        provider!.readsUnavailable = true
        do {
            _ = try await reopened!.children(of: "b")
            throw NSError(domain: "Offline folder listing appeared successful", code: 1)
        } catch OneDriveFailure.temporarilyUnavailable(let status, _) where status == 503 {}
        do {
            _ = try await PendingCloudUpload.resumeMove(pending[0], client: reopened!, root: journals)
            throw NSError(domain: "Offline native move appeared successful", code: 1)
        } catch OneDriveFailure.temporarilyUnavailable(let status, _) where status == 503 {}
        let localControl = root.appendingPathComponent("Offline control.txt")
        let controlBytes = Data("Local write during isolated OneDrive outage".utf8)
        try controlBytes.write(to: localControl, options: .withoutOverwriting)
        try require(try Data(contentsOf: localControl) == controlBytes, "Local file operations did not remain available")
        try require(try PendingCloudUpload.pending(root: journals).map(\.id) == [job.id] && provider!.writes.count == before,
                    "Offline recovery changed the original checkpoint or repeated provider writes")
        let offlineSourceContent = try await RemoteContent.snapshotAsync(source)
        try require(offlineSourceContent == content, "Offline recovery changed the original source")
        provider!.readsUnavailable = false
        print("PASS isolated Graph outage: listing and move recovery refused with HTTP 503, local control bytes and original checkpoint intact")
        let undo = try await PendingCloudUpload.resumeMove(pending[0], client: reopened!, root: journals)
        try require(provider!.writes.count == before && undo.current.id == uploadedNode?.id && !fm.fileExists(atPath: source.path), "Native restart repeated publication or failed source retention")
        guard let local = undo.localSourceRestore, let proof = undo.current.folderRetirement else { throw CloudConnection.failure("cloud_invalid") }
        let retainedContent = try await RemoteContent.snapshotAsync(URL(fileURLWithPath: local.recovery))
        try require(retainedContent == content, "Restarted native tree move lost retained source bytes")
        do {
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
            let record = CloudOperationRecord(action: "move", source: source.path, destination: "OwnedGraph:/Original", actionKey: "move", undo: undo)
            _ = try history.acceptCloud(id: job.id, operations: [.cloud(record: record)])
        }
        provider!.providerStore = nil; reopened = nil; provider = nil
        try await killChild("undo")
        let restoredAfterKill = try await RemoteContent.snapshotAsync(source)
        try require(restoredAfterKill == content, "Native Undo crash retired destination before restoring original")
        provider = try GraphQueueState.reopen(root); GraphQueueProtocol.state = provider
        reopened = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(), downloadFile: { url in
            guard let provider else { throw CloudConnection.failure("cloud_invalid") }; return try provider.download(url, below: root)
        })
        let beforeReplay = provider!.writes.count
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
        guard case .cloud(let saved) = try history.snapshot().history[0], let persistedUndo = saved.undo else { throw CloudConnection.failure("cloud_invalid") }
        _ = try await PersistentOnlineUndo.undo(persistedUndo, client: reopened!)
        let retired = try await reopened!.metadata(undo.current.id)
        let remoteContent = try await CommanderOnlineTools.contentSnapshot(reopened!, item: retired)
        try require(provider!.writes.count == beforeReplay && retired.name == proof.name && retired.id == undo.current.id && remoteContent == content && history.snapshot().history.count == 1,
            "Native Undo process reopen repeated mutation, adopted another folder or duplicated History")
        try require(!provider!.writes.contains("delete"), "Native tree crash acceptance deleted a folder")
        print("PASS native tree actual own-process SIGKILL after publication and Undo rename: persisted simulated provider, original job reopen, zero-repeat publication/retirement, exact local source/recovery/cloud bytes and one reopened History row; own fixture \(root.path)")
    }
    static func runTreeMoves() async throws {
        func require(_ value: @autoclosure () throws -> Bool, _ reason: String) throws { if try !value() { throw NSError(domain: reason, code: 1) } }
        for mode in ["move-and-undo", "late-forward-foreign-child", "changed-before-undo", "lost-undo-reply"] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeTreeMove-" + UUID().uuidString)
            let fm = FileManager.default
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = root.appendingPathComponent("Original", isDirectory: true)
            try fm.createDirectory(at: source.appendingPathComponent("Grüsse/Empty"), withIntermediateDirectories: true)
            try Data("native tree move 日本語 👋".utf8).write(to: source.appendingPathComponent("Grüsse/File.txt"))
            let content = try await RemoteContent.snapshotAsync(source)
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let client = OneDriveClient(clientID: UUID().uuidString, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            client.uploadSessionDirectory = root.appendingPathComponent("sessions")
            let journals = root.appendingPathComponent("uploads")
            let job = try await PendingCloudUpload.prepare(source, source: source.path, client: client, parent: "b", account: client.accountIdentity(),
                moveOriginal: source, moveDestination: "OwnedGraph:/Original", nativeTreePublication: true, root: journals)
            let uploaded: CloudUndoPayload
            if mode == "late-forward-foreign-child" {
                var injected = false, refused = false
                do {
                    _ = try await PendingCloudUpload.resumeMove(job, client: client, root: journals, validateDestination: {
                        if !injected, fm.fileExists(atPath: PendingCloudUpload.folder(job, root: journals).appendingPathComponent("receipt.json").path) {
                            injected = true
                            state.lock.withLock {
                                let original = state.nodes.values.first { $0.data != nil }!
                                state.replacedForTest = original; state.nodes.removeValue(forKey: original.id)
                                state.nodes["late-foreign-file"] = .init(id: "late-foreign-file", name: original.name, parent: original.parent, data: original.data)
                            }
                        }
                    })
                } catch { refused = true }
                try require(injected && refused && fm.fileExists(atPath: source.path), "Same-byte foreign child authorized local source retention")
                let original = try await RemoteContent.snapshotAsync(source)
                let intents = try PendingLocalCloudMove.pending(root: PendingCloudUpload.folder(job, root: journals).appendingPathComponent("move"))
                try require(original == content && intents.count == 1 && !fm.fileExists(atPath: intents[0].recovery.path), "Late destination refusal changed source or created a recovery retention")
                state.lock.withLock { let original = state.replacedForTest!; state.nodes.removeValue(forKey: "late-foreign-file"); state.nodes[original.id] = original }
                uploaded = try await PendingCloudUpload.resumeMove(job, client: client, root: journals)
            } else { uploaded = try await PendingCloudUpload.resumeMove(job, client: client, root: journals) }
            guard let local = uploaded.localSourceRestore, let proof = uploaded.current.folderRetirement else { throw NSError(domain: "Native tree move lost local/remote recovery proof", code: 1) }
            let retained = URL(fileURLWithPath: local.recovery)
            let localBytes = try await RemoteContent.snapshotAsync(retained)
            try require(uploaded.kind == "localMove" && !fm.fileExists(atPath: source.path) && localBytes == content, "Native tree move removed source without exact recoverable bytes")
            let historyRoot = root.appendingPathComponent("history")
            var history: CommanderHistoryStore? = try .init(directory: historyRoot)
            let operation = OperationType.cloud(record: .init(action: "move", source: source.path, destination: "OwnedGraph:/Original", actionKey: "move", undo: uploaded))
            _ = try history!.acceptCloud(id: job.id, operations: [operation]); history = nil
            history = try .init(directory: historyRoot)
            guard case .cloud(let record) = try history!.snapshot().history[0], let undo = record.undo else { throw NSError(domain: "Tree move History reopen lost Undo", code: 1) }
            if mode == "changed-before-undo" {
                state.lock.withLock { state.nodes["foreign-child"] = .init(id: "foreign-child", name: "Foreign.txt", parent: undo.current.id, data: Data()) }
                let before = state.lock.withLock { state.writes.count }
                var refused = false
                do { _ = try await PersistentOnlineUndo.undo(undo, client: client.independentTransferClient()) } catch { refused = true }
                try require(refused && !fm.fileExists(atPath: source.path) && state.lock.withLock { state.writes.count } == before, "Changed native tree Undo restored a source before remote preflight")
                _ = state.lock.withLock { state.nodes.removeValue(forKey: "foreign-child") }
            }
            if mode == "lost-undo-reply" {
                state.lock.withLock { state.heldRenameName = proof.name }
                let task = Task { try await PersistentOnlineUndo.undo(undo, client: client.independentTransferClient()) }
                for _ in 0..<2000 { if state.countHeld() > 0 { break }; try await Task.sleep(nanoseconds: 10_000_000) }
                try require(state.countHeld() > 0, "Native tree move Undo did not reach committed rename")
                task.cancel()
                do { _ = try await task.value; throw NSError(domain: "Held move Undo reply completed unexpectedly", code: 1) } catch is CancellationError {} catch let error as URLError where error.code == .cancelled {}
                let restored = try await RemoteContent.snapshotAsync(source)
                try require(restored == content, "Move Undo retired cloud folder before restoring exact source bytes")
                state.lock.withLock { state.heldRenameName = nil }
            }
            _ = try await PersistentOnlineUndo.undo(undo, client: client.independentTransferClient())
            let restored = try await RemoteContent.snapshotAsync(source), recoveryBytes = try await RemoteContent.snapshotAsync(retained)
            let remote = try await client.metadata(undo.current.id)
            let remoteBytes = try await CommanderOnlineTools.contentSnapshot(client, item: remote)
            try require(restored == content && recoveryBytes == content && remoteBytes == content && remote.name == proof.name && remote.parentReference?.id == "b" && state.lock.withLock { !state.writes.contains("delete") }, "Tree move Undo lost source, recovery or remote descendants")
            let writes = state.lock.withLock { state.writes.count }
            _ = try await PersistentOnlineUndo.undo(undo, client: client.independentTransferClient())
            try require(state.lock.withLock { state.writes.count } == writes, "Tree move Undo replay repeated a provider mutation")
            print("PASS native tree move \(mode): actual local retention, durable History reopen, preflight refusal, exact source restoration and same-ID non-destructive cloud retirement/replay; own fixture \(root.path)")
        }
    }
    static func runTrees(only: Set<String>? = nil) async throws {
        let fm = FileManager.default
        func require(_ value: @autoclosure () throws -> Bool, _ reason: String) throws { if try !value() { throw NSError(domain: reason, code: 1) } }
        func wait(_ value: () -> Bool) async throws {
            for _ in 0..<2000 { if value() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
            throw NSError(domain: "Native tree queue timeout", code: 1)
        }
        for mode in ["zero-byte-only", "pause-after-first-file", "copy-reserved-name", "copy", "empty", "pause-private-upload", "extra-child", "mid-upload-extra-child", "final-same-byte-child-swap", "changed-partial", "journal-corrupt", "publication-response-lost", "publication-legacy-metadata", "publication-changed-content", "publication-replaced-child", "root-response-lost", "data-anchor-alias", "cache-anchor-alias"] where only?.contains(mode) != false {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeTree-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = root.appendingPathComponent(mode == "copy-reserved-name" ? "store.lock" : "Tree-" + mode, isDirectory: true)
            try fm.createDirectory(at: source, withIntermediateDirectories: false)
            if mode == "zero-byte-only" {
                try Data().write(to: source.appendingPathComponent("zero.txt"))
            } else if mode != "empty" {
                try fm.createDirectory(at: source.appendingPathComponent("Grüsse/Empty"), withIntermediateDirectories: true)
                try Data("hidden exact bytes".utf8).write(to: source.appendingPathComponent(".hidden"))
                try Data("recursive 日本語 bytes".utf8).write(to: source.appendingPathComponent("Grüsse/日本語.txt"))
                try Data().write(to: source.appendingPathComponent("Grüsse/Leer.txt"))
            }
            let content = try await RemoteContent.snapshotAsync(source)
            let filePaths = content.filter { $0.value != "directory" }.map(\.key)
            let expectedBytes = try filePaths.reduce(Int64(0)) { $0 + Int64(try Data(contentsOf: source.appendingPathComponent($1)).count) }
            var observations: [CloudTransferQueue.Progress] = []
            var resumedStart: Int?
            func observe(_ queue: CloudTransferQueue) {
                queue.changed = { jobs, _, _ in
                    if let value = jobs.first?.progress, value.total != nil { observations.append(value) }
                }
            }
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let id = UUID().uuidString, browser = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            browser.uploadSessionDirectory = root.appendingPathComponent("native-upload-sessions")
            let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { id }, nativeBrowser: { _ in browser })
            var roots = CloudTransferCheckpoints.Roots(); roots.uploads = root.appendingPathComponent("uploads")
            let executor = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let peer = try factory.client(id) as! OneDriveClient
            try require(peer.uploadSessionDirectory == browser.uploadSessionDirectory, "Independent worker lost isolated persistent session scope")
            let job = try await PendingCloudUpload.prepare(source, source: source.path, client: browser, parent: "b", account: browser.accountIdentity(), nativeTreePublication: true, root: roots.uploads)
            try require(job.nativeTreePublication == 1 && CloudTransferCheckpoints.queueRecoveryEligible(.upload(job), roots: roots, client: factory.client), "Typed native tree did not select owned queue recovery")
            let request = try await executor.request(.upload(job))
            let jobFolder = PendingCloudUpload.folder(job, root: roots.uploads)
            let dataAnchor = jobFolder.appendingPathComponent("data"), savedData = jobFolder.appendingPathComponent("saved-data")
            let cacheAnchor = jobFolder.appendingPathComponent("tree-payloads")
            if mode == "data-anchor-alias" {
                try fm.moveItem(at: dataAnchor, to: savedData); try fm.createSymbolicLink(at: dataAnchor, withDestinationURL: savedData)
            }
            if mode == "cache-anchor-alias" { try fm.createSymbolicLink(at: cacheAnchor, withDestinationURL: source) }
            try require(request.remote.count == 2 && request.remote.contains { $0.components == ["Projects", "Reports"] && $0.writing && $0.directoryProviderID == "b" }, "Private tree root sibling lacked parent reservation")
            state.lock.withLock {
                state.holdUpload = !["zero-byte-only", "pause-after-first-file", "copy-reserved-name", "copy", "empty", "mid-upload-extra-child", "final-same-byte-child-swap", "root-response-lost", "data-anchor-alias", "cache-anchor-alias"].contains(mode) && !mode.hasPrefix("publication-")
                state.foreignAfterUploadNumber = mode == "mid-upload-extra-child" ? 1 : nil
                state.replaceFileAfterRename = mode == "final-same-byte-child-swap" ? source.lastPathComponent : nil
                state.rotateChildTagsOnStagingRename = mode == "copy"
                state.holdUploadNumber = mode == "pause-after-first-file" ? 2 : nil
                state.holdPrivateRootCreation = mode == "root-response-lost"
                if mode.hasPrefix("publication-") { state.heldRenameName = source.lastPathComponent }
            }
            let queueRoot = root.appendingPathComponent("queue")
            var queue: CloudTransferQueue? = try .init(directory: queueRoot, validateBindings: executor.validateBindings, execute: executor.execute)
            observe(queue!)
            let queueID = try queue!.enqueue(request)
            if mode == "final-same-byte-child-swap" {
                try await wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
                let original = try await RemoteContent.snapshotAsync(source)
                try require(queue!.snapshot()[0].state == .failed && original == content && !fm.fileExists(atPath: jobFolder.appendingPathComponent("receipt.json").path), "Late same-byte foreign child acquired verified tree ownership")
                let writes = state.lock.withLock { state.writes.count }
                let preserved = state.lock.withLock { state.nodes["late-foreign-file"]?.data == state.replacedForTest?.data && !state.writes.contains("delete") }
                try require(preserved, "Late foreign replacement was removed")
                state.lock.withLock { let original = state.replacedForTest!; state.nodes.removeValue(forKey: "late-foreign-file"); state.nodes[original.id] = original }
                try queue!.resume(queueID)
                try await wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
                try require(queue!.snapshot()[0].state == .completed && state.lock.withLock { state.writes.count } == writes, "Restored owned tree could not reconcile publication without mutation")
            }
            if mode == "mid-upload-extra-child" {
                try await wait { queue!.snapshot()[0].state == .failed }
                let original = try await RemoteContent.snapshotAsync(source)
                try require(original == content && state.lock.withLock { state.nodes["mid-upload-foreign"]?.data == Data("foreign child must remain".utf8) && !state.writes.contains("delete") && !state.nodes.values.contains { $0.parent == "b" && $0.name == source.lastPathComponent } }, "Late foreign child was removed or escaped final tree proof")
                _ = state.lock.withLock { state.nodes.removeValue(forKey: "mid-upload-foreign") }
                try queue!.resume(queueID)
            }
            if mode.hasSuffix("anchor-alias") {
                try await wait { queue!.snapshot()[0].state == .failed }
                try require(state.lock.withLock { state.writes.isEmpty }, "Invalid private anchor created provider data")
                if mode == "data-anchor-alias" { try fm.removeItem(at: dataAnchor); try fm.moveItem(at: savedData, to: dataAnchor) }
                else { try fm.removeItem(at: cacheAnchor) }
                try queue!.resume(queueID)
            }
            if !["zero-byte-only", "copy-reserved-name", "copy", "empty", "mid-upload-extra-child", "final-same-byte-child-swap", "data-anchor-alias", "cache-anchor-alias"].contains(mode) {
                try await wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
                try require(queue!.snapshot()[0].state != .failed, "Tree failed before interruption: " + String(describing: queue!.snapshot()[0].failure))
                try queue!.control(queueID, .pause)
                try await wait { queue!.snapshot()[0].state == .paused }
                if mode == "pause-after-first-file" {
                    let first = Int64(try Data(contentsOf: source.appendingPathComponent(".hidden")).count)
                    let value = queue!.snapshot()[0].progress
                    try require(value.total == expectedBytes && value.fileTotal == filePaths.count && value.bytes == first && value.files == 1,
                        "Paused tree lost completed-file bytes or reported the current file as complete")
                }
                let jobFolder = PendingCloudUpload.folder(job, root: roots.uploads)
                let header = try JSONSerialization.jsonObject(with: Data(contentsOf: jobFolder.appendingPathComponent("tree.json"))) as! [String: Any]
                if mode == "root-response-lost" {
                    try require(header["root"] == nil, "Unconfirmed root was adopted")
                    let writes = state.lock.withLock { state.writes.count }
                    queue = nil; state.lock.withLock { state.holdPrivateRootCreation = false }
                    queue = try .init(directory: queueRoot, validateBindings: executor.validateBindings, execute: executor.execute)
                observe(queue!)
                    try queue!.resume(queueID)
                    try await wait { queue!.snapshot()[0].state == .failed }
                    let retained = try await RemoteContent.snapshotAsync(source)
                    try require(state.lock.withLock { state.writes.count } == writes && retained == content && queue!.snapshot()[0].historyCommitted != true,
                        "Lost creation response replayed root mutation, changed original or invented completion")
                    print("PASS native tree root-response-lost: unconfirmed creation refuses name-only adoption, no replay/receipt/source mutation; own fixture \(root.path)")
                    continue
                }
                let remoteRoot = header["root"] as! String
                try require(mode.hasPrefix("publication-") || !state.lock.withLock { state.nodes.values.contains { $0.parent == "b" && $0.name == source.lastPathComponent } }, "Paused tree appeared as final destination")
                var originalPartial: GraphQueueState.Node?
                var replacedChildID: String?
                var originalNodeBytes: Data?
                let nodeFile = jobFolder.appendingPathComponent("tree-node-0.json")
                if mode == "extra-child" { state.lock.withLock { state.nodes["foreign-child"] = .init(id: "foreign-child", name: "Foreign.txt", parent: remoteRoot, data: Data("do not touch".utf8)) } }
                if mode == "changed-partial" || mode == "publication-changed-content" {
                    state.lock.withLock {
                        let existing = state.nodes.values.first {
                            $0.data != nil && (mode == "publication-changed-content" || $0.parent == remoteRoot)
                        }!
                        originalPartial = existing
                        var changed = existing; changed.data = Data("foreign changed bytes".utf8); changed.version += 1; state.nodes[existing.id] = changed
                    }
                }
                if mode == "publication-replaced-child" {
                    state.lock.withLock {
                        let existing = state.nodes.values.first { $0.data != nil }!
                        originalPartial = existing
                        var replacement = existing; replacement.id = "same-byte-replacement"
                        state.nodes.removeValue(forKey: existing.id); state.nodes[replacement.id] = replacement; replacedChildID = replacement.id
                    }
                }
                if mode == "publication-legacy-metadata" {
                    for file in try fm.contentsOfDirectory(at: jobFolder, includingPropertiesForKeys: nil)
                    where file.lastPathComponent.hasPrefix("tree-node-") {
                        var value = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
                        if value.removeValue(forKey: "contentTag") != nil {
                            try JSONSerialization.data(withJSONObject: value).write(to: file)
                        }
                    }
                    state.lock.withLock {
                        for id in Array(state.nodes.keys) where state.nodes[id]?.data != nil {
                            state.nodes[id]!.version += 1
                        }
                    }
                }
                if mode == "journal-corrupt" {
                    originalNodeBytes = try Data(contentsOf: nodeFile)
                    var value = try JSONSerialization.jsonObject(with: originalNodeBytes!) as! [String: Any]; value["path"] = "../outside"
                    try JSONSerialization.data(withJSONObject: value).write(to: nodeFile)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: nodeFile.path)
                }
                queue = nil
                state.lock.withLock { state.holdUpload = false; state.heldRenameName = nil; state.holdUploadNumber = nil }
                queue = try .init(directory: queueRoot, validateBindings: executor.validateBindings, execute: executor.execute)
                observe(queue!)
                try require(queue!.snapshot()[0].id == queueID && queue!.snapshot()[0].state == .paused, "Reopen replayed tree or changed queue ID")
                let before = state.lock.withLock { state.writes.count }
                if mode == "pause-after-first-file" { resumedStart = observations.count }
                try queue!.resume(queueID)
                try await wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
                if ["extra-child", "changed-partial", "journal-corrupt", "publication-replaced-child", "publication-changed-content"].contains(mode) {
                    try require(queue!.snapshot()[0].state == .failed && state.lock.withLock { state.writes.count } == before, "Damaged private tree mutated provider or reported success")
                    if mode == "extra-child" { _ = state.lock.withLock { state.nodes.removeValue(forKey: "foreign-child") } }
                    if let replacedChildID { _ = state.lock.withLock { state.nodes.removeValue(forKey: replacedChildID) } }
                    if let originalPartial { state.lock.withLock { state.nodes[originalPartial.id] = originalPartial } }
                    if let originalNodeBytes { try originalNodeBytes.write(to: nodeFile); try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: nodeFile.path) }
                    try queue!.resume(queueID)
                } else if mode == "publication-response-lost" || mode == "publication-legacy-metadata" {
                    try require(state.lock.withLock { state.writes.count } == before, "Publication recovery repeated provider mutation")
                }
            }
            try await wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
            try require(queue!.snapshot()[0].state == .completed, "Native tree completion failed: " + String(describing: queue!.snapshot()[0].failure))
            let destination = try await browser.children(of: "b").first { $0.name == source.lastPathComponent }!
            let targetContent = try await CommanderOnlineTools.contentSnapshot(browser, item: destination)
            let retainedSource = try await RemoteContent.snapshotAsync(source)
            try require(targetContent == content, "Native tree recursive byte proof differs")
            try require(retainedSource == content, "Native tree upload changed original")
            guard case .cloud(let record) = try queue!.result(queueID)!.operations[0], let undo = record.undo else { throw NSError(domain: "Missing native tree receipt/Undo data", code: 1) }
            try require(undo.current.id == destination.id && undo.current.content == content, "Tree receipt adopted a different root")
            let finalProgress = queue!.snapshot()[0].progress
            try require(finalProgress.total == expectedBytes && finalProgress.bytes == expectedBytes && finalProgress.files == filePaths.count && finalProgress.fileTotal == filePaths.count,
                "Tree completion lost aggregate byte/file totals")
            try require(!observations.isEmpty && observations.allSatisfy { $0.valid && $0.total == expectedBytes && $0.fileTotal == filePaths.count },
                "Per-file sizes or verification reads replaced aggregate tree totals")
            try require(observations.contains { $0.phase == .publishing }, "Tree publication phase never appeared")
            if let resumedStart {
                let first = Int64(try Data(contentsOf: source.appendingPathComponent(".hidden")).count)
                try require(observations.dropFirst(resumedStart).allSatisfy { $0.bytes >= first && ($0.files ?? 0) >= 1 }, "Reopen reset completed-file counters")
            }
            var replay: [CloudTransferQueue.Progress] = []
            let writesBeforeReplay = state.lock.withLock { state.writes.count }
            _ = try await executor.execute(request) { replay.append($0) }
            try require(state.lock.withLock { state.writes.count } == writesBeforeReplay && !replay.isEmpty &&
                replay.allSatisfy { $0.valid && $0.total == expectedBytes && $0.bytes == expectedBytes && $0.files == filePaths.count && $0.fileTotal == filePaths.count },
                "Verified receipt replay lost known totals or repeated provider mutation")
            let historyRoot = root.appendingPathComponent("history")
            var history: CommanderHistoryStore? = try CommanderHistoryStore(directory: historyRoot)
            try await executor.commitCompleted(queue!, id: queueID) { id, operations in _ = try history!.acceptCloud(id: id, operations: operations) }
            try require(try history!.snapshot().history.count == 1 && queue!.snapshot()[0].historyCommitted == true && !fm.fileExists(atPath: PendingCloudUpload.folder(job, root: roots.uploads).path), "Tree checkpoint removed before History acknowledgment")
            history = nil; queue = nil
            history = try CommanderHistoryStore(directory: historyRoot)
            queue = try .init(directory: queueRoot, validateBindings: executor.validateBindings, execute: executor.execute)
                observe(queue!)
            try await executor.commitCompleted(queue!, id: queueID) { id, operations in _ = try history!.acceptCloud(id: id, operations: operations) }
            let operations = try queue!.result(queueID)!.operations
            var conflictRefused = false
            do { _ = try history!.acceptCloud(id: queueID, operations: operations + operations) } catch { conflictRefused = true }
            try require(try history!.snapshot().history.count == 1 && conflictRefused && queue!.snapshot()[0].state == .completed, "Reopen duplicated or lost durable tree History")
            guard case .cloud(let savedRecord) = try history!.snapshot().history[0], let savedUndo = savedRecord.undo,
                  let proof = savedUndo.current.folderRetirement else { throw NSError(domain: "Native tree lost persistent folder retirement proof", code: 1) }
            try require(savedUndo.current.parent == "b" && savedUndo.current.id == destination.id, "Native tree saved the wrong actual parent/object for Undo")
            let savedNodes = state.lock.withLock { state.nodes }
            if mode == "copy" {
                let generic = try await PersistentOnlineUndo.uploaded(browser, parent: "b", name: destination.name, content: content, account: browser.accountIdentity())
                try require(generic.current.folderRetirement == nil, "Generic name/content discovery granted native folder retirement")
                let genericBefore = state.lock.withLock { state.writes.count }
                var genericRefused = false
                do { _ = try await PersistentOnlineUndo.undo(generic, client: browser.independentTransferClient()) } catch { genericRefused = true }
                try require(genericRefused && state.lock.withLock { state.writes.count } == genericBefore, "Generic native folder receipt acquired destructive/retirement authority")
                for malformed in ["legacy-no-proof", "unknown-format", "empty-root-version", "wrong-root-version", "wrong-drive", "wrong-child-digest", "missing-parent"] {
                    var payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(savedUndo)) as! [String: Any]
                    var object = payload["current"] as! [String: Any]
                    var retirement = object["folderRetirement"] as! [String: Any]
                    switch malformed {
                    case "legacy-no-proof": object.removeValue(forKey: "folderRetirement")
                    case "unknown-format": retirement["version"] = 2
                    case "empty-root-version": retirement["rootVersion"] = ""
                    case "wrong-root-version": retirement["rootVersion"] = "never-owned-version"
                    case "wrong-drive": retirement["drive"] = "foreign-drive"
                    case "wrong-child-digest": retirement["childVersionsSHA256"] = Data(repeating: 0, count: 32).base64EncodedString()
                    default: object["parent"] = NSNull()
                    }
                    if malformed != "legacy-no-proof" { object["folderRetirement"] = retirement }
                    payload["current"] = object
                    let before = state.lock.withLock { state.writes.count }
                    var refused = false
                    do {
                        let changed = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONSerialization.data(withJSONObject: payload))
                        _ = try await PersistentOnlineUndo.undo(changed, client: browser.independentTransferClient())
                    } catch { refused = true }
                    try require(refused && state.lock.withLock { state.writes.count } == before, "Malformed/legacy folder proof acquired retirement authority: " + malformed)
                }
                for damage in ["child-id", "child-version", "extra-child", "parent", "root-version", "root-id", "recovery-collision"] {
                    state.lock.withLock {
                        state.nodes = savedNodes
                        switch damage {
                        case "child-id":
                            let node = state.nodes.values.first { $0.data != nil }!
                            state.nodes.removeValue(forKey: node.id)
                            state.nodes["foreign-same-bytes"] = .init(id: "foreign-same-bytes", name: node.name, parent: node.parent, data: node.data)
                        case "child-version":
                            let id = state.nodes.values.first { $0.data != nil }!.id
                            state.nodes[id]!.version += 1
                        case "extra-child": state.nodes["foreign-extra"] = .init(id: "foreign-extra", name: "Foreign.txt", parent: destination.id, data: Data())
                        case "parent": state.nodes[destination.id]!.parent = "a"
                        case "root-version": state.nodes[destination.id]!.version += 1
                        case "root-id":
                            let node = state.nodes.removeValue(forKey: destination.id)!
                            state.nodes["foreign-root"] = .init(id: "foreign-root", name: node.name, parent: node.parent)
                            for id in Array(state.nodes.keys) where state.nodes[id]?.parent == destination.id { state.nodes[id]!.parent = "foreign-root" }
                        default: state.nodes["foreign-recovery"] = .init(id: "foreign-recovery", name: proof.name, parent: "b")
                        }
                    }
                    let before = state.lock.withLock { state.writes.count }
                    var refused = false
                    do { _ = try await PersistentOnlineUndo.undo(savedUndo, client: browser.independentTransferClient()) } catch { refused = true }
                    try require(refused && state.lock.withLock { state.writes.count } == before, "Native folder Undo mutated changed/foreign " + damage)
                }
                state.lock.withLock { state.nodes = savedNodes; state.addChildDuringRetirement = true }
                var raced = false
                do { _ = try await PersistentOnlineUndo.undo(savedUndo, client: browser.independentTransferClient()) } catch { raced = true }
                try require(raced && state.lock.withLock { state.nodes[destination.id]?.name == destination.name && state.nodes["late-undo-child"]?.data == Data("concurrent child must survive".utf8) && !state.writes.contains("delete") }, "Concurrent child edit was deleted or rollback lost the original folder name")
                let afterRollback = state.lock.withLock { state.writes.count }
                var retryRefused = false
                do { _ = try await PersistentOnlineUndo.undo(savedUndo, client: browser.independentTransferClient()) } catch { retryRefused = true }
                try require(retryRefused && state.lock.withLock { state.writes.count } == afterRollback, "Undo retried a changed post-rollback tree")
                state.lock.withLock { state.nodes = savedNodes; state.addChildDuringRetirement = true; state.occupyUndoOriginal = true }
                var collisionRefused = false
                var savedRecoveryFailure: HistoryFailure?
                do { _ = try await PersistentOnlineUndo.undo(savedUndo, client: browser.independentTransferClient()) } catch {
                    collisionRefused = true
                    savedRecoveryFailure = try JSONDecoder().decode(HistoryFailure.self, from: JSONEncoder().encode(HistoryFailure(error)))
                }
                try require(collisionRefused && state.lock.withLock { state.nodes[destination.id]?.name == proof.name && state.nodes["late-undo-child"]?.data == Data("concurrent child must survive".utf8) && state.nodes["foreign-original-name"]?.data == Data("foreign original name must survive".utf8) && !state.writes.contains("delete") }, "Failed rollback overwrote a foreign original name or deleted concurrent content")
                try require(savedRecoveryFailure?.recoveryName == proof.name && savedRecoveryFailure?.message.contains(proof.name) == true,
                    "Persisted folder Undo failure lost the verified recovery name")
                state.lock.withLock { state.nodes = savedNodes; state.heldRenameName = proof.name }
                let lostReply = Task { try await PersistentOnlineUndo.undo(savedUndo, client: browser.independentTransferClient()) }
                try await wait { state.countHeld() > 0 }
                lostReply.cancel()
                do { _ = try await lostReply.value; throw NSError(domain: "Held Undo response unexpectedly completed", code: 1) } catch is CancellationError {} catch let error as URLError where error.code == .cancelled {}
                state.lock.withLock { state.heldRenameName = nil }
            }
            let beforeUndo = state.lock.withLock { state.writes.count }
            let recovery = try await PersistentOnlineUndo.undo(savedUndo, client: browser.independentTransferClient())
            let retired = try await browser.metadata(destination.id)
            let retiredContent = try await CommanderOnlineTools.contentSnapshot(browser, item: retired)
            try require(recovery == proof.name && retired.id == destination.id && retired.name == proof.name && retired.parentReference?.id == "b" && retiredContent == content,
                "Native folder Undo did not retain the same exact tree recoverably")
            try require(state.lock.withLock { !state.writes.contains("delete") && state.writes.count == beforeUndo + (mode == "copy" ? 0 : 1) }, "Native folder Undo deleted data or replayed an ambiguous rename")
            let afterUndo = state.lock.withLock { state.writes.count }
            _ = try await PersistentOnlineUndo.undo(savedUndo, client: browser.independentTransferClient())
            try require(state.lock.withLock { state.writes.count } == afterUndo, "Reopened native folder Undo repeated a provider mutation")
            print("PASS native tree queue \(mode): private provider-ID publication, exact Unicode/empty/hidden content, stable reopen, refusal/retry, one durable completion and non-destructive persisted folder Undo/replay; own fixture \(root.path)")
        }
    }
}
