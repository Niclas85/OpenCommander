import Foundation
import CryptoKit
import Darwin

private struct DownloadFailure: Error { let text: String }

@MainActor private final class ICloudFixture {
    let root: URL
    let profile: CloudConnection
    let account = "synthetic-config-identity"
    let revision = "synthetic-apple-etag"
    var storageNamespaceSeed = "owned-backend-root"
    var iCloudStorageParent: String?
    var iCloudStorageRevision: String?
    var revisedTreeLeaf: String?
    var afterDownload: ((String) throws -> Void)?
    var downloadRequests = 0
    var downloadPaths: [String] = []
    var mutations: [String] = []

    init(_ root: URL, profile: CloudConnection) throws {
        self.root = root; self.profile = profile
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    var endpoint: String { "cloud:" + profile.id }
    private func providerID(_ url: URL, directory: Bool) throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let inode = attributes[.systemFileNumber] else { throw DownloadFailure(text: "missing fixture inode") }
        return (directory ? "FOLDER" : "FILE") + "::com.apple.CloudDocs::" + String(describing: inode)
    }
    private func itemRevision(_ url: URL) -> String {
        url.path == revisedTreeLeaf ? "changed-tree-leaf" : revision
    }
    private func entry(_ url: URL) throws -> [String: Any] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let folder = attributes[.type] as? FileAttributeType == .typeDirectory
        var value: [String: Any] = ["Name": url.lastPathComponent, "Path": url.lastPathComponent,
            "Size": folder ? 0 : (attributes[.size] as? NSNumber)?.int64Value ?? -1, "IsDir": folder,
            "ID": try providerID(url, directory: folder), "ModTime": "2026-12-01T12:00:00Z"]
        if folder { value["ID"] = try providerID(url, directory: true) + "#" + itemRevision(url) }
        else { value["Metadata"] = ["icloud-etag": itemRevision(url)] }
        return value
    }
    private func proof(_ url: URL, path: String) throws -> Data {
        let digest = SHA256.hash(data: Data(storageNamespaceSeed.utf8)).map { String(format: "%02x", $0) }.joined()
        var proof = CloudStorageRoot(configurationIdentity: account, namespace: "icloud:" + digest,
            components: path.split(separator: "/").map(String.init))
        proof.entryExists = true; proof.entryIsDirectory = false
        proof.entryProviderID = try providerID(url, directory: false)
        proof.entryParentProviderID = try iCloudStorageParent ?? providerID(url.deletingLastPathComponent(), directory: true)
        proof.entryRevision = iCloudStorageRevision ?? revision
        return try JSONEncoder().encode(proof)
    }
    private func treeProof(_ url: URL, path: String) throws -> Data {
        let digest = SHA256.hash(data: Data(storageNamespaceSeed.utf8)).map { String(format: "%02x", $0) }.joined()
        let parent = url.deletingLastPathComponent()
        let parentID = parent.path == root.path ? ICloudBackendPathProof.rootID : try providerID(parent, directory: true)
        let proof = ICloudBackendPathProof(version: 1, namespace: "icloud:" + digest,
            components: path.split(separator: "/").map(String.init), itemID: try providerID(url, directory: true),
            parentID: parentID, directory: true, etag: itemRevision(url))
        var entries: [ICloudBackendTreeProof.Entry] = []
        func visit(_ folder: URL, _ prefix: String) throws {
            for child in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) {
                let relative = prefix + child.lastPathComponent
                let directory = try child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                entries.append(.init(path: relative, itemID: try providerID(child, directory: directory),
                    parentID: try providerID(folder, directory: true), directory: directory, etag: itemRevision(child)))
                if directory { try visit(child, relative + "/") }
            }
        }
        try visit(url, "")
        let tree = ICloudBackendTreeProof(version: 1, root: proof, entries: entries.sorted { $0.path < $1.path })
        return try JSONEncoder().encode(ICloudBackendTreeProof.Bound(configurationIdentity: account, tree: tree))
    }
    func client() -> CloudFileClient {
        CloudFileClient(profile, transport: { [self] _, _, operation, path, _, local, reply in
            do {
                let source = root.appendingPathComponent(path)
                switch operation {
                case "storage-entry": reply(try proof(source, path: path), nil)
                case "storage-tree": reply(try treeProof(source, path: path), nil)
                case "list":
                    let urls = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
                        .sorted { $0.lastPathComponent < $1.lastPathComponent }
                    reply(try JSONSerialization.data(withJSONObject: urls.map(entry)), nil)
                case "download":
                    guard let local else { throw DownloadFailure(text: "missing private download path") }
                    downloadRequests += 1
                    downloadPaths.append(path)
                    try FileManager.default.copyItem(at: source, to: local)
                    try afterDownload?(path)
                    reply(Data(), nil)
                default:
                    mutations.append(operation)
                    throw DownloadFailure(text: "unexpected transport operation: " + operation)
                }
            } catch { reply(nil, error as NSError) }
        }, configurationIdentity: { [account] in account })
    }
}

@main @MainActor private enum ICloudDownloadQA {
    static func main() async {
        do {
            let args = CommandLine.arguments
            if args.count == 3 {
                let root = URL(fileURLWithPath: args[1], isDirectory: true)
                if args[2].hasPrefix("tree-") { try await iCloudTreeChild(root, seed: args[2] == "tree-interrupt") }
                else { try await iCloudCopyChild(root, phase: args[2]) }
            } else {
                try await iCloudCopyRecovery()
                try await iCloudCopyRecovery(tree: true)
            }
        } catch {
            print("FAIL iCloud download: \(error)")
            exit(1)
        }
    }
    static func check(_ value: @autoclosure () throws -> Bool, _ reason: String) throws {
        if try !value() { throw DownloadFailure(text: reason) }
    }
    static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<1500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw DownloadFailure(text: "timed out")
    }
    static func adapter(_ backend: ICloudFixture, root: URL) -> CloudTransferCheckpoints {
        var roots = CloudTransferCheckpoints.Roots(); roots.downloads = root.appendingPathComponent("plans")
        return CloudTransferCheckpoints(roots: roots, client: { endpoint in
            guard endpoint == backend.endpoint else { throw DownloadFailure(text: "unexpected endpoint") }
            return backend.client()
        }, reservation: { _, _, _ in throw DownloadFailure(text: "iCloud request did not use its saved proof") })
    }
    static func iCloudCopyRecovery(tree: Bool = false) async throws {
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-CloudDownload-icloud-queue-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        for phase in ["interrupt", "resume"] {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = [root.path, tree ? "tree-" + phase : phase]
            try child.run()
            do { try await wait { !child.isRunning } }
            catch { if child.isRunning { child.terminate() }; throw error }
            try check(child.terminationStatus == 0, "iCloud queue child failed: " + phase)
        }
    }
    static func iCloudCopyChild(_ root: URL, phase: String) async throws {
        try check(root.deletingLastPathComponent().path == "/private/tmp" &&
                  root.lastPathComponent.hasPrefix("OpenCommander-CloudDownload-icloud-queue-"), "isolated iCloud fixture required")
        let remote = root.appendingPathComponent("remote"), target = root.appendingPathComponent("target")
        let plans = root.appendingPathComponent("plans"), name = "Prüfung.txt"
        let source = remote.appendingPathComponent("Ordner").appendingPathComponent(name), output = target.appendingPathComponent(name)
        let original = Data("source from iCloud".utf8), previous = Data("previous target".utf8)
        let profile = CloudConnection(id: "581969B1-98A5-4BD6-B877-5AA62496AD83", name: "Test iCloud", kind: "iclouddrive",
            remote: "test", configPath: remote.appendingPathComponent("NOT-A-REAL-CONFIG").path)
        let backend = try ICloudFixture(remote, profile: profile)
        if phase == "interrupt" {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: false)
            try original.write(to: source); try previous.write(to: output)
            let client = backend.client(), folders = try await client.children(of: nil)
            guard let folder = folders.first, let item = try await client.children(of: folder.id).first else {
                throw DownloadFailure(text: "no source item")
            }
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
                replace: true, source: "iCloud:/Ordner/" + name, root: plans)
            try check(job.download.iCloudSource?.entryRevision == "synthetic-apple-etag" && backend.downloadRequests == 0,
                      "iCloud preparation read bytes or omitted the identity proof")
            backend.afterDownload = { _ in throw CloudProviderErrors.temporary("cloud_temporarily_unavailable") }
            let executor = adapter(backend, root: root)
            let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"), validateBindings: executor.validateBindings, execute: executor.execute)
            let id = try queue.enqueue(await executor.request(.download(job)))
            try await wait { queue.snapshot().first?.failure != nil }
            let request = queue.snapshot().first!.request
            try check(request.remote.count == 1 && request.remote[0].namespace == job.download.iCloudSource?.namespace &&
                      request.remote[0].components == ["Ordner", name] && !request.remote[0].writing &&
                      backend.downloadRequests == 1 && Data(contentsOf: output) == previous && queue.result(id) == nil,
                      "interrupted iCloud copy lost the previous target or issued an unverified receipt")
            try Data(id.uuidString.utf8).write(to: root.appendingPathComponent("queue-id"), options: .withoutOverwriting)
            print("PASS iCloud metadata-only admission persists an exact read reservation and holds a failed download without publication")
            return
        }
        try check(phase == "resume", "unknown iCloud test phase")
        let executor = adapter(backend, root: root)
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress,
            reconcileCancellation: executor.reconcileCancellation, validateBindings: executor.validateBindings, execute: executor.execute)
        guard let job = queue.snapshot().first,
              job.id.uuidString == (try String(contentsOf: root.appendingPathComponent("queue-id"), encoding: .utf8)) else {
            throw DownloadFailure(text: "cold reopen did not restore the original iCloud queue ID")
        }
        for fault in ["account", "parent", "revision"] {
            backend.storageNamespaceSeed = fault == "account" ? "changed-account" : "owned-backend-root"
            backend.iCloudStorageParent = fault == "parent" ? "FOLDER::com.apple.CloudDocs::changed-parent" : nil
            backend.iCloudStorageRevision = fault == "revision" ? "changed-revision" : nil
            try queue.resume(job.id)
            try await wait { queue.snapshot().first?.failure != nil }
            try check(queue.snapshot().first?.failure?.providerKey == "cloud_undo_changed" &&
                      backend.downloadRequests == 0 && Data(contentsOf: output) == previous && queue.result(job.id) == nil,
                      "iCloud recovery accepted changed " + fault)
        }
        backend.iCloudStorageRevision = nil
        try queue.resume(job.id)
        try await wait { [.completed, .failed, .cancelled].contains(queue.snapshot().first!.state) }
        try check(queue.snapshot().first?.state == .completed, "iCloud resume failed: " + (queue.snapshot().first?.failure?.message ?? ""))
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
        for _ in 0..<2 {
            try await executor.commitCompleted(queue, id: job.id) { id, operations in
                _ = try history.acceptCloud(id: id, operations: operations)
            }
        }
        try check(backend.downloadRequests == 1 && Data(contentsOf: output) == original && (try history.snapshot()).history.count == 1,
                  "iCloud resume did not produce one verified publication and history entry")
        guard let result = try queue.result(job.id), result.operations.count == 1,
              case .copy(let files) = result.operations[0], files.count == 1 else {
            throw DownloadFailure(text: "iCloud copy did not produce one Undo record")
        }
        try files[0].undo(move: false)
        try check(try Data(contentsOf: output) == previous && Data(contentsOf: source) == original && backend.mutations.isEmpty,
                  "iCloud Undo did not restore only the local target")
        print("PASS iCloud cold reopen rejects changed account, parent and ETag; one resume, one History entry and exact replacement Undo")
    }
    static func iCloudTreeChild(_ root: URL, seed: Bool) async throws {
        try check(root.deletingLastPathComponent().path == "/private/tmp" &&
                  root.lastPathComponent.hasPrefix("OpenCommander-CloudDownload-icloud-queue-"), "isolated iCloud fixture required")
        let fm = FileManager.default
        let remote = root.appendingPathComponent("remote"), target = root.appendingPathComponent("target")
        let plans = root.appendingPathComponent("plans"), name = "Prüfung"
        let source = remote.appendingPathComponent(name), output = target.appendingPathComponent(name)
        let first = name + "/Anfang.txt", last = name + "/Unterordner/Zweite.txt"
        let profile = CloudConnection(id: "581969B1-98A5-4BD6-B877-5AA62496AD83", name: "Test iCloud", kind: "iclouddrive",
            remote: "test", configPath: remote.appendingPathComponent("NOT-A-REAL-CONFIG").path)
        let backend = try ICloudFixture(remote, profile: profile)
        let executor = adapter(backend, root: root)
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress,
            reconcileCancellation: executor.reconcileCancellation, validateBindings: executor.validateBindings, execute: executor.execute)
        if seed {
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            try fm.createDirectory(at: source.appendingPathComponent("Leer"), withIntermediateDirectories: true)
            try fm.createDirectory(at: source.appendingPathComponent("Unterordner"), withIntermediateDirectories: false)
            try Data("First independently verified file".utf8).write(to: remote.appendingPathComponent(first))
            try Data("Second downloaded after restart".utf8).write(to: remote.appendingPathComponent(last))
            let client = backend.client()
            guard let item = try await client.children(of: nil).first, item.isFolder else { throw DownloadFailure(text: "missing folder fixture") }
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target, source: "iCloud:/" + name, root: plans)
            try check(job.download.iCloudTreeFingerprint?.count == 32 && job.download.version.count == 5 && backend.downloadPaths.isEmpty,
                      "iCloud folder admission read bytes or omitted the full proof")
            backend.afterDownload = { path in
                if path == last { throw CloudProviderErrors.temporary("cloud_temporarily_unavailable") }
            }
            let id = try queue.enqueue(await executor.request(.download(job)))
            try await wait { queue.snapshot().first?.failure != nil }
            let saved = queue.snapshot().first!
            try check(saved.request.remote.count == 1 && saved.request.remote[0].components == [name] &&
                      saved.request.remote[0].directoryProviderID == job.download.iCloudSource?.directoryProviderID &&
                      !saved.request.remote[0].writing && saved.progress.files == 1 && backend.downloadPaths == [first, last] &&
                      !fm.fileExists(atPath: output.path) && queue.result(id) == nil, "iCloud folder published or lost verified progress")
            try Data(id.uuidString.utf8).write(to: root.appendingPathComponent("queue-id"), options: .withoutOverwriting)
            print("PASS iCloud folder outage retained the first verified file and kept the destination private")
            return
        }
        guard let job = queue.snapshot().first,
              job.id.uuidString == (try String(contentsOf: root.appendingPathComponent("queue-id"), encoding: .utf8)),
              job.progress.files == 1 else { throw DownloadFailure(text: "folder queue lost ID or verified progress at cold launch") }
        backend.revisedTreeLeaf = remote.appendingPathComponent(last).path
        try queue.resume(job.id)
        try await wait { queue.snapshot().first?.failure != nil }
        try check(queue.snapshot().first?.failure?.providerKey == "cloud_undo_changed" && backend.downloadPaths.isEmpty &&
                  !fm.fileExists(atPath: output.path) && queue.result(job.id) == nil, "changed descendant authorized folder recovery")
        backend.revisedTreeLeaf = nil
        try queue.resume(job.id)
        try await wait { [.completed, .failed, .cancelled].contains(queue.snapshot().first!.state) }
        try check(queue.snapshot().first?.state == .completed, "iCloud folder resume failed: " + (queue.snapshot().first?.failure?.message ?? ""))
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
        for _ in 0..<2 {
            try await executor.commitCompleted(queue, id: job.id) { id, operations in _ = try history.acceptCloud(id: id, operations: operations) }
        }
        let expected = try RemoteContent.snapshot(source)
        try check(backend.downloadPaths == [last] && RemoteContent.snapshot(output) == expected &&
                  fm.fileExists(atPath: output.appendingPathComponent("Leer").path) &&
                  history.snapshot().history.count == 1, "iCloud folder re-read a verified file or lost bytes or empty directories")
        guard let result = try queue.result(job.id), result.operations.count == 1,
              case .copy(let files) = result.operations[0], files.count == 1 else { throw DownloadFailure(text: "folder Undo receipt missing") }
        try files[0].undo(move: false)
        try check(!fm.fileExists(atPath: output.path) && RemoteContent.snapshot(source) == expected && backend.mutations.isEmpty,
                  "iCloud folder Undo modified its source or left the output")
        print("PASS iCloud folder cold reopen rejected a changed descendant, reused verified bytes, completed once and undid the copy")
    }
}
