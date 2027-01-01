import Foundation
import CryptoKit
import Darwin

@MainActor private final class RecoverableSessionClient: CommanderOnlineClient {
    let base: any CommanderOnlineClient
    let resume: (URL, String?) async throws -> Bool
    var toolsListing: ((String?) async throws -> [OneDriveItem])?
    init(_ base: any CommanderOnlineClient, resume: @escaping (URL, String?) async throws -> Bool) { self.base = base; self.resume = resume }
    var clientID: String { base.clientID }
    func accountIdentity() async throws -> String { try await base.accountIdentity() }
    func persistentPath(_ id: String?) throws -> String? { try base.persistentPath(id) }
    func restoreReference(_ id: String?, path: String?) async throws -> OneDriveItem { try await base.restoreReference(id, path: path) }
    func children(of id: String?) async throws -> [OneDriveItem] { try await base.children(of: id) }
    func toolChildren(of id: String?) async throws -> [OneDriveItem] {
        if let toolsListing { return try await toolsListing(id) }
        return try await base.toolChildren(of: id)
    }
    func metadata(_ id: String?) async throws -> OneDriveItem { try await base.metadata(id) }
    func createFolder(_ name: String, parent: String?) async throws { try await base.createFolder(name, parent: parent) }
    func rename(_ item: OneDriveItem, to name: String) async throws { try await base.rename(item, to: name) }
    func move(_ item: OneDriveItem, parent: String?, name: String?) async throws { try await base.move(item, parent: parent, name: name) }
    func recycle(_ item: OneDriveItem) async throws { try await base.recycle(item) }
    func validateDestination(_ parent: String?, excluding itemID: String) async throws { try await base.validateDestination(parent, excluding: itemID) }
    func upload(_ url: URL, parent: String?) async throws { try await base.upload(url, parent: parent) }
    func uploadTree(_ url: URL, parent: String?) async throws { try await base.uploadTree(url, parent: parent) }
    func resumePendingUpload(_ url: URL, parent: String?) async throws -> Bool { try await resume(url, parent) }
    func download(_ item: OneDriveItem) async throws -> URL { try await base.download(item) }
    func downloadTree(_ item: OneDriveItem) async throws -> URL { try await base.downloadTree(item) }
    func remoteSnapshot(_ item: OneDriveItem) async throws -> [String: String] { try await base.remoteSnapshot(item) }
    func recycleUnchanged(_ item: OneDriveItem, snapshot: [String: String]) async throws { try await base.recycleUnchanged(item, snapshot: snapshot) }
    func hasSavedLogin() throws -> Bool { try base.hasSavedLogin() }
    func beginLogin() async throws -> OneDriveDeviceCode { try await base.beginLogin() }
    func completeLogin(_ code: OneDriveDeviceCode) async throws { try await base.completeLogin(code) }
    func disconnect() throws { try base.disconnect() }
}

@main struct CloudClientTests {
    @MainActor static func capacityChecks() async throws {
        for kind in CloudConnection.kinds {
            let profile = CloudConnection(name: kind, kind: kind, remote: "fixture", root: "Test root", configPath: "/private/tmp/test.conf")
            let client = CloudFileClient(profile, transport: { _, _, operation, path, destination, local, reply in
                precondition(operation == "capacity" && path.isEmpty && destination == nil && local == nil)
                reply(Data(#"{"total":9000000000,"free":0,"used":-1}"#.utf8), nil)
            }, configurationIdentity: { "fixture" })
            let quota = try await client.capacity()
            precondition(quota.total == 9000000000 && quota.free == 0 && quota.used == nil)
            let args = try RcloneCommandPlan.arguments(profile: profile, operation: "capacity", path: "")
            precondition(args.prefix(2).elementsEqual(["about", "--json"]) && args.last == "fixture:")
            precondition((try? RcloneCommandPlan.arguments(profile: profile, operation: "capacity", path: "folder")) == nil)
            print("PASS account quota without file listing: " + kind)
        }
        let missing = try JSONDecoder().decode(CloudCapacity.self, from: Data(#"{"free":true,"used":"bad"}"#.utf8))
        precondition(missing.total == nil && missing.free == nil && missing.used == nil)
    }

    @MainActor static func providerTrash() async throws {
        let listing = Data(#"[{"Name":"Ordner","Path":"Ordner","Size":-1,"IsDir":true,"ID":"folder-id"},{"Name":"Datei.txt","Path":"Datei.txt","Size":3,"IsDir":false,"ID":"file-id"}]"#.utf8)
        let replacement = Data(String(decoding: listing, as: UTF8.self).replacingOccurrences(of: "file-id", with: "new-file-id").utf8)
        let ambiguous = Data(#"[{"Name":"Datei.txt","Path":"Datei.txt","Size":3,"IsDir":false,"ID":"file-id"},{"Name":"DATEI.TXT","Path":"DATEI.TXT","Size":3,"IsDir":false,"ID":"other-id"}]"#.utf8)
        for kind in CloudConnection.kinds {
            let profile = CloudConnection(name: kind, kind: kind, remote: "fixture", root: "Test root", configPath: "/private/tmp/test.conf")
            var current = listing
            var executed = [[String]]()
            let client = CloudFileClient(profile, transport: { _, _, operation, path, proof, local, reply in
                do {
                    if operation == "list" {
                        precondition(path.isEmpty && local == nil)
                        reply(current, nil); return
                    }
                    precondition(operation == "provider-trash" && local == nil, "Unexpected operation or local staging")
                    let selection = try JSONDecoder().decode(CloudTrashSelection.self, from: Data(proof!.utf8))
                    precondition(selection.configurationIdentity == "fixture-account")
                    try selection.validate(in: current, name: path, kind: kind)
                    executed.append(try RcloneCommandPlan.arguments(profile: profile,
                        operation: selection.directory ? "trash-folder" : "trash-file", path: path))
                    reply(nil, nil)
                } catch { reply(nil, error as NSError) }
            }, configurationIdentity: { "fixture-account" })
            let items = try await client.children(of: nil)
            let file = items.first { !$0.isFolder }!
            let folder = items.first(where: \.isFolder)!
            if kind == "pcloud" {
                do {
                    _ = try await client.storageRoot()
                    fatalError("pCloud unexpectedly admitted to the durable cloud queue")
                } catch { precondition(error.localizedDescription == "cloud_invalid") }
            }
            try await client.moveToProviderTrash(file)
            try await client.moveToProviderTrash(folder)
            precondition(executed.count == 2 && executed[0].first == "deletefile" &&
                         executed[0].last == "fixture:Test root/Datei.txt")
            precondition(executed[1].first == "rc" && executed[1].contains("--loopback") &&
                         Array(executed[1].suffix(3)) == ["operations/purge", "fs=fixture:Test root", "remote=Ordner"])
            if kind == "drive" { precondition(executed.allSatisfy { $0.contains("--drive-use-trash=true") }) }
            if kind == "onedrive" { precondition(executed.allSatisfy { $0.contains("--onedrive-hard-delete=false") }) }
            for changed in [replacement, ambiguous] {
                current = changed
                do { try await client.moveToProviderTrash(file); fatalError("Unverified selection was deleted") }
                catch { precondition(error.localizedDescription == "cloud_changed") }
            }
            precondition(executed.count == 2)
            for operation in ["trash-file", "trash-folder"] {
                do {
                    _ = try RcloneCommandPlan.arguments(profile: profile, operation: operation, path: "")
                    fatalError("Storage root accepted as a trash target")
                } catch { precondition(error.localizedDescription == "cloud_invalid") }
                var ambiguousRemote = profile
                ambiguousRemote.remote = "fixture,option"
                do {
                    _ = try RcloneCommandPlan.arguments(profile: ambiguousRemote, operation: operation, path: "Datei.txt")
                    fatalError("Inline remote options accepted for a trash operation")
                } catch { precondition(error.localizedDescription == "cloud_invalid") }
            }
            do {
                try await client.moveToProviderTrash(file, expectedConfiguration: "other-account")
                fatalError("Changed account accepted for a trash operation")
            } catch { precondition(error.localizedDescription == "cloud_config_changed") }
            print("PASS \(kind): provider trash for files and folders, no download or recovery copy, replaced and ambiguous entries refused")
        }
    }

    @MainActor static func main() async throws {
        // Preserve completed case diagnostics if a later asynchronous test traps.
        setbuf(stdout, nil)
        try await capacityChecks()
        do {
            let profile = CloudConnection(name: "drive", kind: "drive", remote: "fixture", configPath: "/private/tmp/test.conf")
            var names = ["Same", "same", "Safe"]
            let client = CloudFileClient(profile, transport: { _, _, op, _, _, _, reply in
                precondition(op == "list")
                let rows = names.map { ["Name": $0, "Path": $0, "Size": 0, "IsDir": true] as [String: Any] }
                reply(try! JSONSerialization.data(withJSONObject: rows), nil)
            })
            let granted = try await client.mcpGrantRoot(named: "Safe")
            precondition(granted.name == "Safe")
            do { _ = try await client.toolChildren(of: nil); fatalError("partial tool listing") } catch {}
            for name in ["Same", "same", "SAFE", "missing"] {
                do { _ = try await client.mcpGrantRoot(named: name); fatalError("unsafe root") } catch {}
            }
            names.append("Safe")
            do { _ = try await client.mcpGrantRoot(named: "Safe"); fatalError("stale grant") } catch {}
            print("PASS Drive MCP root ignores unrelated collisions and rejects ambiguous or stale selections")
        }
        if CommandLine.arguments.contains("--provider-trash-only") {
            try await providerTrash()
            return
        }
        let listingScaleOnly = CommandLine.arguments.contains("--listing-scale-only")
        if listingScaleOnly || ProcessInfo.processInfo.environment["OPENCOMMANDER_RESTART_PHASE"] == nil {
            try await CloudListingScaleQA.run()
            if listingScaleOnly { return }
            try await providerTrash()
            try await CloudListingScaleQA.runCancellation()
            try await CloudListingScaleQA.runBackgroundAuthorizationLoss()
            try await CloudListingScaleQA.runIdentityTimeout()
            try await CloudListingScaleQA.runBrowserListingLateReply()
            try await CloudListingScaleQA.runFolderSizeLateReply()
            try await CloudFileProofQA.run()
        }
        let fm = FileManager.default
        let restartPhase = ProcessInfo.processInfo.environment["OPENCOMMANDER_RESTART_PHASE"]
        let restartRoot = ProcessInfo.processInfo.environment["OPENCOMMANDER_RESTART_ROOT"]
        let fixture = URL(fileURLWithPath: restartRoot ?? "/private/tmp/OpenCommander-CloudTests-" + UUID().uuidString)
        if restartPhase != nil {
            guard fixture.path.hasPrefix("/private/tmp/OpenCommander-CloudRestart-"),
                  try fixture.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { fatalError("Invalid isolated restart fixture") }
        }
        try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { if restartPhase == nil { try? fm.removeItem(at: fixture) } }
        let remote = fixture.appendingPathComponent("remote"), local = fixture.appendingPathComponent("local")
        try fm.createDirectory(at: remote, withIntermediateDirectories: true)
        try fm.createDirectory(at: local, withIntermediateDirectories: true)
        var requests = [String]()
        var storageEntryPaths = [String]()
        var changedShareIdentity = false
        var shareFailure: NSError?
        var unknownNames = Set<String>()
        var failUploads = false
        var failAfterUpload = false
        var failAfterRename = false
        var replaceAcknowledgedCrossTarget = false
        var substitutePrivateUpload: (uploadRoot: URL, name: String, original: URL)?
        var failBeforeUploadPublication = false
        var interruptPrivateUploadVerification = false
        var changeDuringExport = false
        var failExports = false
        var exportOutputs = [URL]()
        let profileFile = fixture.appendingPathComponent("profile.json")
        let profile = fm.fileExists(atPath: profileFile.path)
            ? try JSONDecoder().decode(CloudConnection.self, from: Data(contentsOf: profileFile))
            : CloudConnection(name: "Test Drive", kind: "drive", remote: "synthetic", configPath: "/private/tmp/test.conf")
        if restartPhase != nil { try JSONEncoder().encode(profile).write(to: profileFile, options: .atomic) }
        let secondRemote = fixture.appendingPathComponent("second-account")
        try fm.createDirectory(at: secondRemote, withIntermediateDirectories: true)
        var googleDirectoryVersions: [String: Int] = [:]
        var googleDirectoryWrites = 0
        func fixtureID(_ url: URL) throws -> String {
            guard let inode = try fm.attributesOfItem(atPath: url.path)[.systemFileNumber] else {
                throw CloudConnection.failure("cloud_invalid_listing")
            }
            return String(describing: inode)
        }
        func googleDirectoryRevision(_ url: URL) throws -> GoogleNativeDocumentRevision {
            let id = try fixtureID(url)
            let version = googleDirectoryVersions[id, default: 1]
            return .init(id: id, title: url.lastPathComponent, mimeType: GoogleNativeDocumentRevision.folderMIMEType,
                etag: "\"fixture-\(version)\"", version: String(version),
                parents: [.init(id: try fixtureID(url.deletingLastPathComponent()))], labels: .init(trashed: false),
                modifiedDate: "2026-10-12T10:20:00Z")
        }
        let transport: CloudFileClient.Transport = { _, data, operation, path, destination, localURL, callback in
            do {
                let selected = try JSONDecoder().decode(CloudConnection.self, from: data)
                // Storage resolution is an internal read protocol rather than
                // an rclone command. Model actual stable provider IDs too.
                if operation == "link" {
                    guard localURL == nil, !path.isEmpty, CloudConnection.validRelative(path) else { throw CloudConnection.failure("cloud_invalid") }
                } else if operation == "google-native-rename" {
                    guard selected.kind == "drive", localURL == nil, destination != nil,
                          !path.isEmpty, CloudConnection.validRelative(path) else { throw CloudConnection.failure("cloud_invalid") }
                } else if operation != "storage-entry" && operation != "storage" {
                    _ = try RcloneCommandPlan.arguments(profile: selected, operation: operation, path: path,
                                                        destination: destination, local: localURL)
                } else { guard destination == nil, localURL == nil, CloudConnection.validRelative(path) else { throw CloudConnection.failure("cloud_invalid") } }
                requests.append(operation)
                let backend = selected.id == profile.id ? remote : secondRemote
                let source = path.isEmpty ? backend : backend.appendingPathComponent(path)
                var response = Data()
                switch operation {
                case "storage-entry", "storage":
                    guard operation != "storage" || path.isEmpty else { throw CloudConnection.failure("cloud_invalid") }
                    storageEntryPaths.append(path)
                    let namespace = "gdrive:" + SHA256.hash(data: Data(backend.path.utf8)).map { String(format: "%02x", $0) }.joined()
                    var proof = CloudStorageRoot(configurationIdentity: "injected:" + selected.id, namespace: namespace,
                        components: path.split(separator: "/").map(String.init))
                    let attributes = try fm.attributesOfItem(atPath: source.path)
                    if path.isEmpty { proof.directoryProviderID = String(describing: attributes[.systemFileNumber]!) }
                    else {
                        proof.entryExists = true
                        proof.entryProviderID = changedShareIdentity ? "other-provider-object" : String(describing: attributes[.systemFileNumber]!)
                        proof.entryParentProviderID = String(describing: try fm.attributesOfItem(atPath: source.deletingLastPathComponent().path)[.systemFileNumber]!)
                        proof.entryIsDirectory = attributes[.type] as? FileAttributeType == .typeDirectory
                        if proof.entryIsDirectory == true { proof.directoryProviderID = proof.entryProviderID }
                    }
                    try proof.validate()
                    response = try JSONEncoder().encode(proof)
                case "google-native-rename":
                    guard let destination else { throw CloudConnection.failure("cloud_invalid") }
                    let request = try JSONDecoder().decode(GoogleNativeDocumentRename.self, from: Data(destination.utf8))
                    try request.validate()
                    let current = try googleDirectoryRevision(source)
                    guard request.directory == true, request.configurationIdentity == "injected:" + selected.id,
                          request.objectID == current.id else { throw CloudConnection.failure("cloud_changed") }
                    if request.observationOnly == true {
                        response = try JSONEncoder().encode(current)
                    } else {
                        guard request.expectedRevision == current else { throw CloudConnection.failure("cloud_changed") }
                        var parent = source.deletingLastPathComponent()
                        if let move = request.folderMove {
                            parent = backend.appendingPathComponent(move.destinationParentPath, isDirectory: true)
                            guard current.parents.map(\.id) == [move.sourceParentID],
                                  try fixtureID(parent) == move.destinationParentID else {
                                throw CloudConnection.failure("cloud_changed")
                            }
                        }
                        let renamed = parent.appendingPathComponent(request.destinationName, isDirectory: true)
                        try fm.moveItem(at: source, to: renamed)
                        googleDirectoryVersions[current.id, default: 1] += 1
                        googleDirectoryWrites += 1
                        response = try JSONEncoder().encode(googleDirectoryRevision(renamed))
                    }
                case "list":
                    if let swap = substitutePrivateUpload, selected.id != profile.id, path.isEmpty,
                       fm.fileExists(atPath: swap.uploadRoot.path),
                       try fm.contentsOfDirectory(at: swap.uploadRoot, includingPropertiesForKeys: nil)
                        .contains(where: { fm.fileExists(atPath: $0.appendingPathComponent("receipt.json").path) }) {
                        let published = backend.appendingPathComponent(swap.name)
                        try fm.moveItem(at: published, to: swap.original)
                        try fm.copyItem(at: swap.original, to: published)
                        substitutePrivateUpload = nil
                    }
                    let list = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil).map { url -> [String: Any] in
                        let attributes = try fm.attributesOfItem(atPath: url.path)
                        let directory = attributes[.type] as? FileAttributeType == .typeDirectory
                        let contents = directory ? Data() : try Data(contentsOf: url)
                        let hash = Data(SHA256.hash(data: contents)).base64EncodedString()
                        return ["Name": url.lastPathComponent, "Path": url.lastPathComponent, "Size": unknownNames.contains(url.lastPathComponent) ? -1 : directory ? 0 : contents.count,
                            "IsDir": directory, "ID": String(describing: attributes[.systemFileNumber]!),
                            "ModTime": "2026-10-12T10:20:00Z", "Hashes": ["sha256": hash]]
                    }
                    response = try JSONSerialization.data(withJSONObject: list)
                case "mkdir": try fm.createDirectory(at: source, withIntermediateDirectories: false)
                case "download", "preview-download":
                    if interruptPrivateUploadVerification && source.lastPathComponent.hasPrefix(".opencommander-") {
                        throw CancellationError()
                    }
                    try fm.copyItem(at: source, to: localURL!)
                case "export", "preview-export":
                    exportOutputs.append(localURL!)
                    try fm.copyItem(at: source, to: localURL!)
                    if changeDuringExport { try Data("changed native document".utf8).write(to: source) }
                    if failExports { throw CancellationError() }
                case "upload":
                    if failUploads { throw CloudConnection.failure("cloud_request_failed") }
                    try fm.copyItem(at: localURL!, to: source)
                case "rename":
                    if failBeforeUploadPublication && source.lastPathComponent.hasPrefix(".opencommander-") {
                        throw CloudConnection.failure("cloud_request_failed")
                    }
                    try fm.moveItem(at: source, to: backend.appendingPathComponent(destination!))
                    if replaceAcknowledgedCrossTarget, selected.id != profile.id, destination == "cross-swap-final.txt" {
                        let published = backend.appendingPathComponent(destination!)
                        let original = backend.appendingPathComponent("cross-swap-original.txt")
                        try fm.moveItem(at: published, to: original)
                        try fm.copyItem(at: original, to: published)
                    }
                    // Real abrupt process loss after the backend committed but
                    // before its callback acknowledged the mutation. Strictly
                    // limited to this runner's disposable restart fixture.
                    if restartPhase == "cross-kill-crash",
                       let boundary = ProcessInfo.processInfo.environment["OPENCOMMANDER_KILL_BOUNDARY"],
                       (boundary == "publication" && selected.id != profile.id && destination == "kill-target.txt") ||
                       (boundary == "retention" && selected.id == profile.id && (destination! as NSString).lastPathComponent.hasPrefix(".OpenCommander-Moved-")) {
                        try Data(boundary.utf8).write(to: fixture.appendingPathComponent("kill-boundary-reached"), options: .atomic)
                        Darwin.kill(getpid(), SIGKILL)
                        _exit(99)
                    }
                    if restartPhase == "cross-replace-undo-kill", selected.id != profile.id,
                       path == "cross-replace.txt", let destination, destination.hasPrefix(".OpenCommander-Undo-") {
                        try Data(destination.utf8).write(to: fixture.appendingPathComponent("undo-retired-name"), options: .withoutOverwriting)
                        Darwin.kill(getpid(), SIGKILL)
                        _exit(99)
                    }
                    if failAfterUpload && (destination! as NSString).lastPathComponent.hasPrefix(".OpenCommander-Cross-") {
                        throw CloudConnection.failure("cloud_request_failed")
                    }
                    if failAfterRename && selected.id != profile.id { throw CloudConnection.failure("cloud_request_failed") }
                case "copy", "copytree": try fm.copyItem(at: source, to: backend.appendingPathComponent(destination!))
                case "link":
                    let selection = try JSONDecoder().decode(CloudShareTarget.self, from: Data((destination ?? "").utf8))
                    let attributes = try fm.attributesOfItem(atPath: source.path)
                    require(selection.configurationIdentity == "injected:" + selected.id && localURL == nil &&
                            selection.objectID == String(describing: attributes[.systemFileNumber]!) &&
                            !selection.isDirectory, "Share did not carry its checked configuration and object identity")
                    if let shareFailure { throw shareFailure }
                    response = Data("https://drive.google.com/file/d/synthetic/view\n".utf8)
                default: throw CloudConnection.failure("cloud_invalid")
                }
                callback(response, nil)
            } catch { callback(nil, error as NSError) }
        }
        let client = CloudFileClient(profile, transport: transport)
        func require(_ value: Bool, _ text: String) { if !value { fatalError(text) } }
        if restartPhase == nil {
            let size: Int64 = 2 * 1024 * 1024 * 1024 + 1
            let names = ["Large.txt", "Large.mp4"]
            let listing = try JSONSerialization.data(withJSONObject: names.map { name in
                ["Name": name, "Path": name, "Size": size, "IsDir": false, "ID": name] as [String: Any]
            })
            var reads: [String] = []
            let start = Data("OpenCommander sparse fixture\n".utf8)
            let end = Data("verified tail\n".utf8)
            let opening = CloudFileClient(profile, transport: { _, _, operation, path, _, destination, callback in
                do {
                    if operation == "list", path.isEmpty { callback(listing, nil); return }
                    guard operation == "download", names.contains(path), let destination,
                          destination.lastPathComponent == path,
                          destination.deletingLastPathComponent().lastPathComponent.hasPrefix("OpenCommander-Remote-") else {
                        throw CloudConnection.failure("cloud_invalid")
                    }
                    reads.append(path)
                    guard fm.createFile(atPath: destination.path, contents: start) else { throw CocoaError(.fileWriteUnknown) }
                    let handle = try FileHandle(forWritingTo: destination)
                    defer { try? handle.close() }
                    try handle.seek(toOffset: UInt64(size) - UInt64(end.count))
                    try handle.write(contentsOf: end)
                    callback(Data(), nil)
                } catch { callback(nil, error as NSError) }
            })
            let items = try await opening.children()
            for (name, intent) in [("Large.txt", OnlineFileOpenIntent.preview), ("Large.mp4", .open)] {
                let item = items.first { $0.name == name }!
                do {
                    _ = try await intent.download(item, using: opening, previewLimits: .forName(name))
                    fatalError("An oversized integrated preview started")
                } catch {
                    require(error.localizedDescription.contains("2048"), "The preview did not explain its size limit")
                }
            }
            require(reads.isEmpty, "Integrated previews contacted the payload transport over their size limit")
            for (name, intent) in [("Large.txt", OnlineFileOpenIntent.open), ("Large.mp4", .chooseApplication)] {
                let item = items.first { $0.name == name }!
                require(intent.opensSavedCopy(item), "The downloaded file would bypass the save sheet")
                let url = try await intent.download(item, using: opening, previewLimits: .forName(name))
                defer { try? fm.removeItem(at: url.deletingLastPathComponent()) }
                require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(size), "The full file length was not verified")
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                require(try handle.read(upToCount: start.count) == start, "The source header was not preserved")
                try handle.seek(toOffset: UInt64(size) - UInt64(end.count))
                require(try handle.read(upToCount: end.count) == end, "The save copy lost bytes beyond the preview limit")
            }
            require(reads == names, "Opening did not use exactly one full download per selection")
            print("PASS ordinary cloud Open and Open With stage entire sparse files beyond 2048 MiB while integrated preview refuses before calling the transport")
        }
        if restartPhase == nil {
            let source = remote.appendingPathComponent("PreviewBudget.png")
            let bytes = Data("abc".utf8); try bytes.write(to: source)
            let budgetClient = CloudFileClient(profile, transport: transport)
            let item = try await budgetClient.children().first { $0.name == source.lastPathComponent }!
            let beforeDownloads = requests.filter(RcloneCommandPlan.downloadOperations.contains).count
            do {
                _ = try await budgetClient.downloadPreview(item, limits: .init(maximumBytes: 2, timeout: 2, stallTimeout: 1))
                fatalError("Cloud oversized preview accepted")
            } catch {}
            require(requests.filter(RcloneCommandPlan.downloadOperations.contains).count == beforeDownloads, "Oversized preview must not download")
            let destination = local.appendingPathComponent(source.lastPathComponent)
            for (ordinary, preview) in [("download", "preview-download"), ("export", "preview-export")] {
                let normal = try RcloneCommandPlan.arguments(profile: profile, operation: ordinary, path: source.lastPathComponent, local: destination)
                let previewPlan = try RcloneCommandPlan.arguments(profile: profile, operation: preview, path: source.lastPathComponent, local: destination)
                let timeout = normal.firstIndex(of: "--timeout")! + 1
                var expected = normal
                require(normal[timeout] == "30s", "Ordinary transfers keep the default socket timeout")
                expected[timeout] = "60s"
                require(previewPlan == expected, "Preview must keep the complete ordinary command except for its socket timeout")
            }
            let exact = try await budgetClient.downloadPreview(item, limits: .init(maximumBytes: 3, timeout: 2, stallTimeout: 1))
            require(try Data(contentsOf: exact) == bytes, "Exact-limit preview")
            require(requests.lastIndex(of: "preview-download") != nil, "Preview must reach the dedicated read transport")
            require(!requests.contains("download"), "Preview must not use the ordinary transfer transport")
            try fm.removeItem(at: exact.deletingLastPathComponent())
            var progress: [Int64] = []
            let atomic = CloudFileClient(profile, transport: { id, data, operation, path, destination, localURL, callback in
                guard operation == "preview-download", let localURL else {
                    transport(id, data, operation, path, destination, localURL, callback)
                    return
                }
                let folder = localURL.deletingLastPathComponent()
                let partial = folder.appendingPathComponent(localURL.lastPathComponent + ".abcdef12.partial")
                try! Data(bytes.prefix(1)).write(to: partial)
                try! Data(repeating: 65, count: 8192).write(to: folder.appendingPathComponent("unrelated.abcdef12.partial"))
                Task { @MainActor in
                    try await Task.sleep(nanoseconds: 250_000_000)
                    try bytes.write(to: partial)
                    try fm.moveItem(at: partial, to: localURL)
                    callback(nil, nil)
                }
            })
            atomic.transferProgress = { _, done, _ in progress.append(done) }
            let atomicItem = try await atomic.children().first { $0.name == source.lastPathComponent }!
            let published = try await atomic.downloadPreview(atomicItem, limits: .init(maximumBytes: 3, timeout: 2, stallTimeout: 1))
            let publishedBytes = try Data(contentsOf: published)
            require(progress.contains(1) && progress.last == 3 && publishedBytes == bytes,
                    "Cloud preview did not report the owned atomic partial before verifying publication")
            try fm.removeItem(at: published.deletingLastPathComponent())
            for shape in ["stalled", "direct", "partial"] {
                var waiting: [String: (Data?, NSError?) -> Void] = [:]
                var output: URL?
                var cancellations = 0
                let delayed = CloudFileClient(profile, transport: { id, data, operation, path, destination, localURL, callback in
                    if operation == "preview-download" {
                        output = localURL; waiting[id] = callback
                        if shape != "stalled", let localURL {
                            let path = shape == "partial" ? URL(fileURLWithPath: localURL.path + ".abcdef12.partial") : localURL
                            try! Data(repeating: 65, count: 8192).write(to: path)
                        }
                    } else { transport(id, data, operation, path, destination, localURL, callback) }
                }, cancel: { id in
                    cancellations += 1
                    if let callback = waiting.removeValue(forKey: id) { callback(nil, CancellationError() as NSError) }
                })
                let selected = try await delayed.children().first { $0.name == source.lastPathComponent }!
                do {
                    _ = try await delayed.downloadPreview(selected, limits: .init(maximumBytes: 3, timeout: 2, stallTimeout: 0.03))
                    fatalError("Cloud stalled/growing preview accepted")
                } catch {}
                let cleanupDeadline = ContinuousClock.now.advanced(by: .seconds(1))
                while ContinuousClock.now < cleanupDeadline {
                    if let output, !fm.fileExists(atPath: output.deletingLastPathComponent().path) { break }
                    try await Task.sleep(for: .milliseconds(5))
                }
                require(cancellations == 1 && waiting.isEmpty, "Preview cancels exact transport once")
                require(output != nil && !fm.fileExists(atPath: output!.deletingLastPathComponent().path), "Preview staging root cleaned")
                require(try Data(contentsOf: source) == bytes, "Preview source unchanged")
            }
            try fm.removeItem(at: source)
            requests.removeAll()
            print("PASS cloud preview budgets and progress include the owned rclone partial, ignore sibling names and clean staging on size/stall cancellation")
        }
        if restartPhase == nil {
            let cancelledListing = RecoverableSessionClient(client, resume: { _, _ in false })
            cancelledListing.toolsListing = { _ in
                // Simulate a provider completing an empty response concurrently
                // with cancellation; transports may still acknowledge success.
                withUnsafeCurrentTask { $0?.cancel() }
                return []
            }
            let emptyScan = Task { @MainActor in
                try await CommanderOnlineTools.scan(cancelledListing, ancestors: [], hidden: false)
            }
            do { _ = try await emptyScan.value; fatalError("cancelled empty online scan reported complete") }
            catch is CancellationError { }
            let emptyContent = Task { @MainActor in
                try await CommanderOnlineTools.content(cancelledListing, ancestors: [], hidden: false)
            }
            do { _ = try await emptyContent.value; fatalError("cancelled empty online comparison reported equality") }
            catch is CancellationError { }
            print("PASS cancellation concurrent with empty online listing cannot publish complete scan or equality")
            let sizingProfile = CloudConnection(name: "Dropbox size fixture", kind: "dropbox", remote: "size", configPath: "/private/tmp/size.conf")
            var unknownSize = false, denied = false, huge = false, slow = false, unsafeRows = false
            var linkRows = false
            var sizingWrites = 0
            var sizingCancelled = false
            var slowSizeMetadata = false
            var replacementDuringScan = false
            var rootObjectID = "original-folder"
            var sizeDescendantReads = 0
            var heldSizeListing: (id: String, reply: (Data?, NSError?) -> Void)?
            let sizing = CloudFileClient(sizingProfile, transport: { id, _, operation, path, _, _, callback in
                guard operation == "list" else { sizingWrites += 1; callback(nil, CloudConnection.failure("cloud_invalid")); return }
                if !path.isEmpty { sizeDescendantReads += 1 }
                if denied && path == "Root/Sub" { callback(nil, CloudConnection.failure("cloud_request_failed")); return }
                if (slow && path == "Root/Sub") || (slowSizeMetadata && path.isEmpty) {
                    heldSizeListing = (id, callback)
                    Task { @MainActor in
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                        guard let pending = heldSizeListing, pending.id == id else { return }
                        heldSizeListing = nil
                        pending.reply(nil, CloudConnection.failure("cloud_request_failed"))
                    }
                    return
                }
                let nodes: [(String, Int64, Bool)]
                switch path {
                case "": nodes = [("Root", 99999, true)]
                case "Root": nodes = [("a.bin", huge ? Int64.max : 5, false), ("Sub", 123, true), (".OpenCommanderMoved-DB68BA5F-A947-473E-8865-FCBEF42BF73E", 0, true), (".OpenCommanderMoved-DB68BA5F-A947-473E-8865-FCBEF42BF73F", 99999, false)]
                case "Root/Sub": nodes = [("b.bin", unknownSize ? -1 : 7, false)]
                default: nodes = [("recovery.bin", 400, false)]
                }
                var rows: [[String: Any]] = nodes.map { ["Name": $0.0, "Path": $0.0, "Size": $0.1, "IsDir": $0.2] }
                if path.isEmpty { rows[0]["ID"] = rootObjectID }
                if path == "Root/Sub", replacementDuringScan { rootObjectID = "replacement-folder" }
                if unsafeRows && path == "Root" {
                    rows += ["Clash", "clash"].map { ["Name": $0, "Path": $0, "Size": 500, "IsDir": false] }
                }
                if linkRows && path == "Root" {
                    rows.append(["Name": "Alias.rclonelink", "Path": "Alias.rclonelink", "Size": 500, "IsDir": false])
                    rows.append(["Name": "AliasFolder", "Path": "AliasFolder", "Size": 0,
                                 "IsDir": true, "ID": "target\tshortcut"])
                }
                callback(try! JSONSerialization.data(withJSONObject: rows), nil)
            }, cancel: { id in
                Task { @MainActor in
                    guard let pending = heldSizeListing, pending.id == id else { return }
                    heldSizeListing = nil
                    sizingCancelled = true
                    pending.reply(nil, NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
                }
            })
            let folder = try await sizing.children(of: nil)[0]
            slowSizeMetadata = true
            let beforeMetadataDeadline = sizeDescendantReads
            let metadataDeadline = try await CommanderOnlineTools.verifiedFolderSize(sizing, selected: folder, timeout: 0.25)
            require(metadataDeadline.item.id == folder.id && metadataDeadline.report.entries == 0 &&
                metadataDeadline.report.limit == "folder_size_time_limit" && !metadataDeadline.report.complete &&
                sizingCancelled && heldSizeListing == nil && sizeDescendantReads == beforeMetadataDeadline,
                "the folder size deadline cancels metadata preflight without a descendant scan")
            slowSizeMetadata = false
            sizingCancelled = false
            let retrySize = try await CommanderOnlineTools.verifiedFolderSize(sizing, selected: folder)
            require(retrySize.report.complete && retrySize.report.bytes == 12 && retrySize.report.files == 2,
                "retry after stalled metadata starts a verified fresh folder size")
            print("PASS folder-size deadline bounds the metadata preflight and the same selection can retry")
            replacementDuringScan = true
            do {
                _ = try await CommanderOnlineTools.verifiedFolderSize(sizing, selected: folder)
                fatalError("The size of a replaced cloud folder was presented")
            } catch {
                require(HistoryFailure(error).providerKey == "remote_changed", "Folder replacement did not report a changed selection")
            }
            replacementDuringScan = false
            let afterReplacement = try await sizing.children(of: nil)[0]
            let replacementSize = try await CommanderOnlineTools.verifiedFolderSize(sizing, selected: afterReplacement)
            require(replacementSize.report.complete && replacementSize.report.bytes == 12,
                "Fresh selection did not calculate the replacement folder")
            print("PASS replaced cloud folder invalidates a pending size result and can be selected again")
            let complete = try await CommanderOnlineTools.folderSize(sizing, root: folder)
            require(complete.complete && complete.bytes == 12 && complete.entries == 5 &&
                    complete.files == 2 && complete.subfolders == 1,
                    "online totals exclude the root, provider folder sizes and private recovery entries")
            linkRows = true
            let beforeLinkScan = sizeDescendantReads
            let withLinks = try await CommanderOnlineTools.folderSize(sizing, root: folder)
            require(withLinks.complete && withLinks.bytes == 12 && withLinks.entries == 7 &&
                    withLinks.files == 2 && withLinks.subfolders == 1 && sizeDescendantReads == beforeLinkScan + 2,
                    "known links are excluded without inflating totals, reading the target or reporting an error")
            unsafeRows = true
            let beforeMixed = sizeDescendantReads
            let mixed = try await CommanderOnlineTools.folderSize(sizing, root: folder)
            require(mixed.bytes == 12 && mixed.entries == 9 && mixed.errors == 2 &&
                    mixed.files == 2 && mixed.subfolders == 1 && sizeDescendantReads == beforeMixed + 2,
                    "only the ambiguous rows make the total partial alongside skipped links")
            let aliases = try await sizing.children(of: folder.id)
            let shortcut = aliases.first { $0.name == "AliasFolder" }!
            let beforeShortcut = sizeDescendantReads
            do {
                _ = try await CommanderOnlineTools.verifiedFolderSize(sizing, selected: shortcut)
                fatalError("An explicit shortcut size scan was admitted")
            } catch {
                require(HistoryFailure(error).providerKey == "remote_changed" && sizeDescendantReads == beforeShortcut,
                        "A shortcut size scan must be refused before listing the target")
            }
            do { _ = try await sizing.toolChildren(of: folder.id); fatalError("strict traversal accepted ambiguous rows") } catch {}
            unsafeRows = false
            linkRows = false
            unknownSize = true
            let unknown = try await CommanderOnlineTools.folderSize(sizing, root: folder)
            require(!unknown.complete && unknown.bytes == 5 && unknown.errors == 1 &&
                    unknown.files == 2 && unknown.subfolders == 1,
                    "an online document with unknown export size is counted but its bytes remain unknown")
            unknownSize = false; denied = true
            let inaccessible = try await CommanderOnlineTools.folderSize(sizing, root: folder)
            require(!inaccessible.complete && inaccessible.bytes == 5 && inaccessible.errors == 1, "inaccessible online subfolder must be partial")
            denied = false
            let bounded = try await CommanderOnlineTools.folderSize(sizing, root: folder, maximumEntries: 1)
            require(!bounded.complete && bounded.limit == "folder_size_entry_limit", "online size entry bound")
            let timed = try await CommanderOnlineTools.folderSize(sizing, root: folder, timeout: 0)
            require(timed.limit == "folder_size_time_limit", "online size time bound")
            slow = true
            let timedDuringRead = try await CommanderOnlineTools.folderSize(sizing, root: folder, timeout: 0.25)
            require(sizingCancelled && heldSizeListing == nil && timedDuringRead.bytes == 5 &&
                timedDuringRead.errors == 0 && timedDuringRead.limit == "folder_size_time_limit",
                "online size deadline must cancel a pending provider list and preserve the accumulated partial result")
            slow = false
            huge = true
            let overflow = try await CommanderOnlineTools.folderSize(sizing, root: folder)
            require(overflow.limit == "folder_size_overflow", "online size overflow must not wrap")
            let cancelled = Task { @MainActor in
                withUnsafeCurrentTask { $0?.cancel() }
                return try await CommanderOnlineTools.folderSize(sizing, root: folder)
            }
            do { _ = try await cancelled.value; fatalError("online size ignored cancellation") } catch is CancellationError { }
            require(sizingWrites == 0, "properties scan performed a mutation")
            print("PASS online folder size: recursive exact bytes, recovery exclusion, unknown/denied partial results, pending provider deadline, entry/time/overflow bounds and cancellation")
            print("PASS online folder size retains safe siblings beside ambiguous names and ignores link payloads; strict traversal still refuses")
            let deepListing = RecoverableSessionClient(sizing, resume: { _, _ in false })
            let sibling = OneDriveItem(id: "sibling", name: "Sibling", size: nil, folder: .init(childCount: 1),
                                       lastModifiedDateTime: nil, eTag: nil)
            var deepReads: [String] = []
            deepListing.toolsListing = { id in
                let current = id ?? ""
                deepReads.append(current)
                if current == sibling.id {
                    return [OneDriveItem(id: "leaf", name: "leaf.bin", size: 23, folder: nil,
                                         lastModifiedDateTime: nil, eTag: nil)]
                }
                let depth = current == folder.id ? 1 : (Int(current) ?? 0) + 1
                let child = OneDriveItem(id: String(depth), name: "Deep", size: nil, folder: .init(childCount: 1),
                                         lastModifiedDateTime: nil, eTag: nil)
                return current == folder.id ? [sibling, child] : [child]
            }
            let depthLimited = try await CommanderOnlineTools.folderSize(deepListing, root: folder)
            require(depthLimited.limit == "folder_size_entry_limit" && !depthLimited.complete &&
                    depthLimited.files == 1 && depthLimited.bytes == 23 && deepReads.count == 101 &&
                    deepReads.last == sibling.id && !deepReads.contains("100"),
                    "a depth-limited branch must not discard shallower siblings")
            print("PASS online folder size caps one branch and still counts the shallower sibling")
            var collisionWrites = 0
            var collisionNames = ["duplicate.txt", "duplicate.txt", "Case.txt", "case.txt", "Safe"]
            var collisionError: NSError?
            var collisionTime: TimeInterval = 0
            let collisions = CloudFileClient(profile, transport: { _, _, operation, _, _, _, callback in
                if operation == "list" {
                    if let collisionError { callback(nil, collisionError); return }
                    let rows = collisionNames.map { ["Name": $0, "Path": $0, "Size": 0, "IsDir": true] as [String: Any] }
                    callback(try! JSONSerialization.data(withJSONObject: rows), nil)
                } else { collisionWrites += 1; callback(Data(), nil) }
            }, monotonicNow: { collisionTime })
            let displayed = try await collisions.browserListing(of: nil)
            require(displayed.items.map(\.name) == ["Safe"] && displayed.warningKey == "cloud_ambiguous_names_hidden", "duplicate listing must show safe items with warning")
            collisionError = CloudProviderErrors.temporary("cloud_google_quota", cooldown: 60)
            let stale = try await collisions.browserListing(of: nil)
            require(stale.cachedAt != nil && stale.items.map(\.id) == displayed.items.map(\.id) &&
                    stale.displayWarning == [L10n.get("cloud_google_quota"), L10n.get("cloud_ambiguous_names_hidden")].joined(separator: "\n"),
                    "cached listing hid the reason it was incomplete")
            collisionError = nil
            collisionTime = 61
            do { _ = try await collisions.toolChildren(of: nil); fatalError("partial recursive traversal accepted") } catch {}
            do { try await collisions.createFolder("DUPLICATE.txt", parent: nil); fatalError("ambiguous destination accepted") } catch {}
            require(collisionWrites == 0, "collision caused a write")
            try await collisions.createFolder("Unique QA", parent: nil)
            require(collisionWrites == 1, "unrelated unique destination blocked")
            collisionNames = ["Safe"]
            let resolved = try await collisions.browserListing(of: nil)
            require(resolved.displayWarning == nil, "resolved duplicate warning persisted")
            print("PASS ambiguous cloud names excluded with warning; recursive tools and collisions blocked; unique destinations usable")
        }
        func runRestartPhase(_ restartPhase: String) async throws {
            let journal = fixture.appendingPathComponent("journal")
            let source = local.appendingPathComponent("Restart folder")
            let bytes = Data("Cloud restart: Grüsse, exact bytes\n".utf8)
            if restartPhase.hasPrefix("file-undo-kill-") {
                let original = remote.appendingPathComponent("undo-crash.txt")
                let receipt = fixture.appendingPathComponent("file-undo.json")
                if restartPhase == "file-undo-kill-prepare" {
                    try bytes.write(to: original)
                    let item = try await client.children(of: nil).first { $0.name == original.lastPathComponent }!
                    let content = try await client.remoteSnapshot(item)
                    let payload = CloudUndoPayload(endpoint: client.clientID, account: try await client.accountIdentity(),
                        kind: "remove", current: try PersistentOnlineUndo.object(client, item: item, content: content))
                    try JSONEncoder().encode(payload).write(to: receipt, options: .atomic)
                    print("PASS saved single-file Undo before interrupted provider rename")
                    return
                }
                let payload = try JSONDecoder().decode(CloudUndoPayload.self, from: Data(contentsOf: receipt))
                if restartPhase == "file-undo-kill-crash" {
                    let interrupted = CloudFileClient(profile, transport: { id, data, operation, path, destination, localURL, reply in
                        if operation == "download" && (path.hasPrefix(".OpenCommander-Undo-") || path.hasPrefix(".OpenCommander-Recovery-")) {
                            kill(getpid(), SIGKILL)
                        }
                        transport(id, data, operation, path, destination, localURL, reply)
                    })
                    _ = try await PersistentOnlineUndo.undo(payload, client: interrupted)
                    fatalError("single-file Undo did not reach the post-rename verification boundary")
                }
                require(restartPhase == "file-undo-kill-resume", "unknown single-file Undo restart phase")
                let retained = try await client.toolChildren(of: nil)
                require(retained.count == 1 && retained[0].providerID == payload.current.providerID &&
                        !fm.fileExists(atPath: original.path), "process loss did not leave the exact renamed object")
                let backup = remote.appendingPathComponent(retained[0].name)
                require(try Data(contentsOf: backup) == bytes, "process loss changed the retained bytes")
                let renameCount = requests.filter { $0 == "rename" }.count
                let occupant = Data("new independent occupant".utf8)
                try occupant.write(to: original)
                do { _ = try await PersistentOnlineUndo.undo(payload, client: client); fatalError("occupied original accepted") } catch {}
                require(try Data(contentsOf: original) == occupant, "recovery changed the original-name occupant")
                try fm.removeItem(at: original)
                let held = remote.appendingPathComponent("original-owned-object.txt")
                try fm.moveItem(at: backup, to: held)
                try bytes.write(to: backup)
                do { _ = try await PersistentOnlineUndo.undo(payload, client: client); fatalError("same-byte foreign recovery accepted") } catch {}
                require(try Data(contentsOf: backup) == bytes && Data(contentsOf: held) == bytes, "recovery changed a foreign object")
                try fm.removeItem(at: backup)
                try fm.moveItem(at: held, to: backup)
                let result = try await PersistentOnlineUndo.undo(payload, client: client)
                require(result == retained[0].name && requests.filter { $0 == "rename" }.count == renameCount,
                        "a fresh process did not reconcile the owned rename without a write")
                print("PASS single-file Undo recovers after SIGKILL, rejects occupied and foreign names, and sends no second rename")
                return
            }
            if restartPhase.hasPrefix("cross-kill-") {
                let targetFile = fixture.appendingPathComponent("kill-target-profile.json")
                let targetProfile: CloudConnection
                if fm.fileExists(atPath: targetFile.path) {
                    targetProfile = try JSONDecoder().decode(CloudConnection.self, from: Data(contentsOf: targetFile))
                } else {
                    targetProfile = CloudConnection(name: "Kill target", kind: "drive", remote: "kill-target", configPath: "/private/tmp/synthetic-kill.conf")
                    try JSONEncoder().encode(targetProfile).write(to: targetFile, options: .atomic)
                }
                let target = CloudFileClient(targetProfile, transport: transport)
                let killJournal = fixture.appendingPathComponent("kill-journal")
                let original = remote.appendingPathComponent("kill-source.txt")
                let destination = secondRemote.appendingPathComponent("kill-target.txt")
                let old = Data("previous kill-test destination\n".utf8)
                let replacing = ProcessInfo.processInfo.environment["OPENCOMMANDER_KILL_REPLACE"] == "1"
                if restartPhase == "cross-kill-prepare" {
                    try bytes.write(to: original)
                    if replacing { try old.write(to: destination) }
                    let item = try await client.children(of: nil).first { $0.name == "kill-source.txt" }!
                    let previous = try await target.children(of: nil).first { $0.name == "kill-target.txt" }
                    _ = try await PendingCrossCloudMove.prepare(item, source: client, target: target, parent: nil,
                        name: "kill-target.txt", sourceLocation: "synthetic:/kill-source.txt", destinationLocation: "synthetic:/kill-target.txt",
                        replacing: previous, root: killJournal)
                    print("PASS abrupt-loss fixture intent persisted before mutation")
                } else {
                    let jobs = try PendingCrossCloudMove.pending(root: killJournal)
                    require(jobs.count == 1, "abrupt loss lost/duplicated move intent")
                    let job = jobs[0]
                    if restartPhase == "cross-kill-crash" {
                        _ = try await PendingCrossCloudMove.resume(job, source: client, target: target, root: killJournal)
                        fatalError("kill boundary was not reached")
                    }
                    require(fm.fileExists(atPath: fixture.appendingPathComponent("kill-boundary-reached").path), "no actual kill boundary evidence")
                    require(try Data(contentsOf: destination) == bytes, "committed target lost after kill")
                    if restartPhase == "cross-kill-tamper" {
                        let sourceObject: URL
                        if fm.fileExists(atPath: original.path) { sourceObject = original }
                        else {
                            let recovery = try fm.contentsOfDirectory(at: remote, includingPropertiesForKeys: nil)
                                .filter { $0.lastPathComponent.hasPrefix(".OpenCommander-Moved-") }
                            require(recovery.count == 1, "ambiguous source recovery in isolated kill fixture")
                            sourceObject = recovery[0]
                        }
                        let changed = Data("externally changed after actual process loss\n".utf8)
                        try changed.write(to: sourceObject)
                        do {
                            _ = try await PendingCrossCloudMove.resume(job, source: client, target: target, root: killJournal)
                            fatalError("changed source accepted during abrupt-loss cleanup")
                        } catch {}
                        require(try Data(contentsOf: sourceObject) == changed, "changed source overwritten or removed")
                        require(try Data(contentsOf: destination) == bytes, "refused cleanup changed verified target")
                        require(try PendingCrossCloudMove.pending(root: killJournal).count == 1, "refused cleanup lost intent")
                        // Restore only this synthetic fixture's bytes for the
                        // following separate-process positive recovery test.
                        try bytes.write(to: sourceObject)
                        print("PASS after actual kill changed visible/retained source blocks cleanup; verified target and pending intent preserved")
                        return
                    }
                    let undo = try await PendingCrossCloudMove.resume(job, source: client, target: target, root: killJournal)
                    require(try Data(contentsOf: destination) == bytes, "resume changed published bytes")
                    require(!fm.fileExists(atPath: original.path), "resume did not retain source")
                    require(try fm.contentsOfDirectory(atPath: remote.path).filter { $0.hasPrefix(".OpenCommander-Moved-") }.count == 1,
                        "resume duplicated source retention")
                    if restartPhase == "cross-kill-resume" {
                        print("PASS fresh process reconciles actual SIGKILL after committed mutation without duplicate retention")
                    } else if restartPhase == "cross-kill-undo" {
                        _ = try await PersistentOnlineUndo.undo(undo, client: target, sourceClient: client)
                        require(try Data(contentsOf: original) == bytes, "kill recovery Undo lost original source")
                        if replacing { require(try Data(contentsOf: destination) == old, "kill recovery Undo lost previous target") }
                        else { require(!fm.fileExists(atPath: destination.path), "kill recovery Undo left published target") }
                        try PendingCrossCloudMove.finish(job, root: killJournal)
                        require(try PendingCrossCloudMove.pending(root: killJournal).isEmpty, "kill recovery journal not finished")
                        print("PASS actual-kill recovery two-sided Undo and explicit journal cleanup")
                    } else { fatalError("unknown kill phase") }
                }
                return
            }
            if restartPhase.hasPrefix("cross-") && restartPhase != "cross-undo-confirm" {
                let profileURL = fixture.appendingPathComponent("cross-target.json")
                let targetProfile: CloudConnection
                if fm.fileExists(atPath: profileURL.path) { targetProfile = try JSONDecoder().decode(CloudConnection.self, from: Data(contentsOf: profileURL)) }
                else {
                    targetProfile = CloudConnection(name: "Restart target", kind: "drive", remote: "second", configPath: "/private/tmp/second.conf")
                    try JSONEncoder().encode(targetProfile).write(to: profileURL, options: .atomic)
                }
                let target = CloudFileClient(targetProfile, transport: transport)
                let crossJournal = fixture.appendingPathComponent("cross-journal")
                if restartPhase == "cross-replace-prepare" {
                    try bytes.write(to: remote.appendingPathComponent("cross-replace.txt"))
                    try Data("old cross target".utf8).write(to: secondRemote.appendingPathComponent("cross-replace.txt"))
                    let item = try await client.children(of: nil).first { $0.name == "cross-replace.txt" }!
                    let existing = try await target.children(of: nil).first { $0.name == item.name }!
                    _ = try await PendingCrossCloudMove.prepare(item, source: client, target: target, parent: nil, name: item.name,
                        sourceLocation: "source:/" + item.name, destinationLocation: "target:/" + item.name, replacing: existing, root: crossJournal)
                    print("PASS cross replacement intent persists both provider versions before mutation")
                } else if restartPhase == "cross-prepare" {
                    try bytes.write(to: remote.appendingPathComponent("cross-process.txt"))
                    let item = try await client.children(of: nil).first { $0.name == "cross-process.txt" }!
                    _ = try await PendingCrossCloudMove.prepare(item, source: client, target: target, parent: nil,
                        name: "cross-target.txt", sourceLocation: "source:/cross-process.txt", destinationLocation: "target:/cross-target.txt", root: crossJournal)
                    print("PASS process 19 cross-cloud intent before download")
                } else {
                    let job = try PendingCrossCloudMove.pending(root: crossJournal).first!
                    if restartPhase == "cross-replace-fail" {
                        failUploads = true
                        do { _ = try await PendingCrossCloudMove.resume(job, source: client, target: target, root: crossJournal); fatalError("replacement ignored failed upload") } catch {}
                        require(try Data(contentsOf: remote.appendingPathComponent(job.sourceName)) == bytes, "failed replacement retired cloud source")
                        print("PASS interrupted cross replacement retains source and old-target recovery")
                    } else if restartPhase == "cross-replace-resume" {
                        _ = try await PendingCrossCloudMove.resume(job, source: client, target: target, root: crossJournal)
                        require(try Data(contentsOf: secondRemote.appendingPathComponent(job.name)) == bytes, "cross replacement target mismatch")
                        require(!fm.fileExists(atPath: remote.appendingPathComponent(job.sourceName).path), "cross replacement source still visible")
                        print("PASS cross replacement resumes after process loss")
                    } else if ["cross-replace-undo", "cross-replace-undo-kill"].contains(restartPhase) {
                        let undo = try await PendingCrossCloudMove.resume(job, source: client, target: target, root: crossJournal)
                        try JSONEncoder().encode(undo).write(to: fixture.appendingPathComponent("cross-replace-undo.json"), options: .atomic)
                        _ = try await PersistentOnlineUndo.undo(undo, client: target, sourceClient: client)
                        require(restartPhase != "cross-replace-undo-kill", "missing Undo retirement boundary")
                        require(try Data(contentsOf: remote.appendingPathComponent(job.sourceName)) == bytes, "cross replacement Undo source mismatch")
                        require(try Data(contentsOf: secondRemote.appendingPathComponent(job.name)) == Data("old cross target".utf8), "cross replacement Undo lost target")
                        try PendingCrossCloudMove.finish(job, root: crossJournal)
                        print("PASS cross replacement restart reconciliation restores both originals")
                    } else if restartPhase == "cross-replace-undo-resume" {
                        let undo = try JSONDecoder().decode(CloudUndoPayload.self,
                            from: Data(contentsOf: fixture.appendingPathComponent("cross-replace-undo.json")))
                        let name = try String(contentsOf: fixture.appendingPathComponent("undo-retired-name"), encoding: .utf8)
                        guard let sourceProof = undo.sourceRestore?.recovery, let previous = undo.previous else {
                            fatalError("Missing both original provider identities")
                        }
                        let restored = try await client.children(of: nil).first { $0.name == job.sourceName }
                        let targetItems = try await target.children(of: nil)
                        require(restored?.providerID == sourceProof.providerID && !targetItems.contains { $0.name == job.name },
                                "Undo process loss did not preserve its exact boundary")
                        require(targetItems.contains { $0.name == name && $0.providerID == undo.current.providerID },
                                "Undo process loss did not retain the same published target")
                        require(targetItems.contains { $0.providerID == previous.providerID }, "Undo process loss discarded the previous target")
                        let writes = requests.filter { $0 == "rename" }.count
                        let retained = try await PersistentOnlineUndo.undo(undo, client: target, sourceClient: client)
                        require(retained == name && requests.filter { $0 == "rename" }.count == writes + 1,
                                "Retry repeated a committed rename or failed to restore the previous target")
                        let sourceAfter = try await client.children(of: nil).first { $0.name == job.sourceName }
                        let targetAfter = try await target.children(of: nil).first { $0.name == job.name }
                        let sourceBytes = try Data(contentsOf: remote.appendingPathComponent(job.sourceName))
                        let targetBytes = try Data(contentsOf: secondRemote.appendingPathComponent(job.name))
                        require(sourceAfter?.providerID == sourceProof.providerID && targetAfter?.providerID == previous.providerID &&
                                sourceBytes == bytes && targetBytes == Data("old cross target".utf8),
                                "Retry did not restore both original IDs and contents")
                        try PendingCrossCloudMove.finish(job, root: crossJournal)
                        print("PASS cross replacement Undo after actual SIGKILL restores both original IDs and bytes with only one unfinished rename")
                    } else if restartPhase == "cross-fail" {
                        failUploads = true
                        do { _ = try await PendingCrossCloudMove.resume(job, source: client, target: target, root: crossJournal); fatalError("cross-process upload failure accepted") } catch {}
                        require(try Data(contentsOf: remote.appendingPathComponent(job.sourceName)) == bytes, "interrupted cross move lost source")
                        print("PASS process 20 cross-cloud upload failure preserves source and staging")
                    } else if restartPhase == "cross-resume" {
                        _ = try await PendingCrossCloudMove.resume(job, source: client, target: target, root: crossJournal)
                        require(try Data(contentsOf: secondRemote.appendingPathComponent(job.name)) == bytes, "cross restart target mismatch")
                        print("PASS process 21 cross-cloud resume publishes target and retains source")
                    } else if restartPhase == "cross-undo" {
                        let undo = try await PendingCrossCloudMove.resume(job, source: client, target: target, root: crossJournal)
                        _ = try await PersistentOnlineUndo.undo(undo, client: target, sourceClient: client)
                        require(try Data(contentsOf: remote.appendingPathComponent(job.sourceName)) == bytes, "cross restart Undo mismatch")
                        try PendingCrossCloudMove.finish(job, root: crossJournal)
                        print("PASS process 22 cross-cloud retained source reconciliation and Undo")
                    } else { fatalError("Unknown cross restart phase") }
                }
                return
            }
            if restartPhase == "replacement-undo-confirm" || restartPhase == "cross-undo-confirm" {
                let cross = restartPhase == "cross-undo-confirm"
                let file = fixture.appendingPathComponent(cross ? "cross-replace-undo.json" : "replacement-move-undo.json")
                let undo = try JSONDecoder().decode(CloudUndoPayload.self, from: Data(contentsOf: file))
                let target: CloudFileClient
                if cross {
                    let targetProfile = try JSONDecoder().decode(CloudConnection.self, from: Data(contentsOf: fixture.appendingPathComponent("cross-target.json")))
                    target = CloudFileClient(targetProfile, transport: transport)
                } else { target = client }
                let writes = requests.filter { !["list", "download", "storage-entry"].contains($0) }.count
                _ = try await PersistentOnlineUndo.undo(undo, client: target, sourceClient: cross ? client : nil)
                require(requests.filter { !["list", "download", "storage-entry"].contains($0) }.count == writes, "completed replacement Undo replayed mutation after restart")
                print("PASS completed replacement Undo reconciles after process loss with zero writes")
            } else if restartPhase == "prepare" {
                try fm.createDirectory(at: source.appendingPathComponent("nested"), withIntermediateDirectories: true)
                try bytes.write(to: source.appendingPathComponent("done.txt"))
                try bytes.write(to: source.appendingPathComponent("nested/pending.txt"))
                let job = try await PendingCloudUpload.prepare(source, source: source.path, client: client,
                    parent: nil, account: client.accountIdentity(), root: journal)
                try await client.createFolder(job.name, parent: nil)
                let target = try await client.children(of: nil).first { $0.name == job.name }!
                try await client.uploadTree(source.appendingPathComponent("done.txt"), parent: target.id)
                let done = remote.appendingPathComponent("Restart folder/done.txt")
                let completedInode = try fm.attributesOfItem(atPath: done.path)[.systemFileNumber] as! NSNumber
                try Data(completedInode.stringValue.utf8).write(to: fixture.appendingPathComponent("completed-inode.txt"))
                try fm.removeItem(at: source)
                print("PASS process 1 persisted partially uploaded folder; original source removed")
            } else if restartPhase == "resume" {
                let jobs = try PendingCloudUpload.pending(root: journal)
                require(jobs.count == 1, "restart lost journal")
                let undo = try await PendingCloudUpload.resume(jobs[0], client: client, root: journal)
                require(undo == nil, "partial recovery claimed destructive ownership")
                require(try Data(contentsOf: remote.appendingPathComponent("Restart folder/nested/pending.txt")) == bytes, "restart bytes differ")
                let done = remote.appendingPathComponent("Restart folder/done.txt")
                require(try Data(contentsOf: done) == bytes, "completed bytes changed")
                let completedInode = try fm.attributesOfItem(atPath: done.path)[.systemFileNumber] as! NSNumber
                require(completedInode.stringValue == (try String(contentsOf: fixture.appendingPathComponent("completed-inode.txt"), encoding: .utf8)),
                    "resuming a folder replaced a previously completed file")
                // Leave the journal intentionally: next process models termination
                // after remote success but before local checkpoint cleanup.
                print("PASS process 2 resumed missing descendants without replacing the completed file")
            } else if restartPhase == "reconcile" {
                let job = try PendingCloudUpload.pending(root: journal).first!
                require(try await PendingCloudUpload.resume(job, client: client, root: journal) == nil, "ambiguous success acquired Undo")
                try PendingCloudUpload.finish(job, root: journal)
                require(try PendingCloudUpload.pending(root: journal).isEmpty, "completed journal remains")
                print("PASS process 3 reconciled remote success after restart without duplicate writes")
            } else if restartPhase == "download-prepare" {
                let target = fixture.appendingPathComponent("download-target")
                try fm.createDirectory(at: target, withIntermediateDirectories: false)
                let item = try await client.children(of: nil).first { $0.name == "Restart folder" }!
                let job = try await PendingCloudDownload.prepare(item, client: client, destination: target, root: journal)
                let oldAttributes = try fm.attributesOfItem(atPath: target.path)
                require(job.device == (oldAttributes[.systemNumber] as? NSNumber)?.uint64Value &&
                    job.inode == (oldAttributes[.systemFileNumber] as? NSNumber)?.uint64Value,
                    "download target identity changed from the saved format")
                let incomplete = PendingCloudDownload.folder(job, root: journal).appendingPathComponent("payload/nested")
                try fm.createDirectory(at: incomplete, withIntermediateDirectories: true)
                try Data(bytes.prefix(7)).write(to: incomplete.appendingPathComponent("pending.txt"))
                try Data("must not be published".utf8).write(to: incomplete.appendingPathComponent("stale.txt"))
                print("PASS process 4 persisted download intent and simulated an uncommitted partial payload")
            } else if restartPhase == "download-resume" {
                let job = try PendingCloudDownload.pending(root: journal).first!
                let freshItem = try await client.restoreReference(job.itemID, path: job.itemPath)
                let reused = try await PendingCloudDownload.prepare(freshItem, client: client, destination: PendingCloudDownload.destination(job), root: journal)
                let pendingCount = try PendingCloudDownload.pending(root: journal).count
                require(reused.id == job.id && pendingCount == 1, "restart with session-local IDs duplicated download journal")
                let downloaded = try await PendingCloudDownload.resume(job, client: client, root: journal)
                require(try Data(contentsOf: downloaded.appendingPathComponent("nested/pending.txt")) == bytes, "resumed download differs")
                require(!fm.fileExists(atPath: downloaded.appendingPathComponent("nested/stale.txt").path),
                    "resuming merged uncommitted contents into the verified payload")
                require(try fm.contentsOfDirectory(atPath: job.directory).isEmpty, "staging modified the final destination")
                print("PASS process 5 restarted uncommitted payload without append or merge and saved exact verified bytes")
            } else if restartPhase == "download-reconcile" {
                let job = try PendingCloudDownload.pending(root: journal).first!
                let current = try await client.restoreReference(job.itemID, path: job.itemPath)
                _ = try await client.remoteSnapshot(current)
                let verificationDownloads = requests.filter { $0 == "download" }.count
                requests.removeAll()
                let downloaded = try await PendingCloudDownload.resume(job, client: client, root: journal)
                require(requests.filter { $0 == "download" }.count == verificationDownloads, "completed staging downloaded beyond source verification")
                require(try Data(contentsOf: downloaded.appendingPathComponent("nested/pending.txt")) == bytes, "retained download differs")
                try Data("changed source".utf8).write(to: remote.appendingPathComponent("Restart folder/done.txt"))
                do { _ = try await PendingCloudDownload.resume(job, client: client, root: journal); fatalError("changed remote source accepted") } catch {}
                try bytes.write(to: remote.appendingPathComponent("Restart folder/done.txt"))
                try Data("tampered staging".utf8).write(to: downloaded.appendingPathComponent("done.txt"))
                do { _ = try await PendingCloudDownload.resume(job, client: client, root: journal); fatalError("tampered staged content accepted") } catch {}
                let destination = URL(fileURLWithPath: job.directory)
                let originalTarget = fixture.appendingPathComponent("original-download-target")
                try fm.moveItem(at: destination, to: originalTarget)
                try fm.createSymbolicLink(at: destination, withDestinationURL: originalTarget)
                do { _ = try PendingCloudDownload.destination(job); fatalError("symlink to original destination accepted") } catch {}
                try fm.removeItem(at: destination)
                try fm.createDirectory(at: destination, withIntermediateDirectories: false)
                do { _ = try PendingCloudDownload.destination(job); fatalError("replacement destination directory accepted") } catch {}
                try PendingCloudDownload.finish(job, root: journal)
                print("PASS process 6 reused verified payload; changed source, staging and destination refused")
            } else if restartPhase == "move-prepare" {
                let source = local.appendingPathComponent("restart-local-move.txt")
                try bytes.write(to: source)
                try await client.upload(source, parent: nil)
                let proof = try await PersistentOnlineUndo.uploaded(client, parent: nil, name: source.lastPathComponent,
                    content: RemoteContent.snapshotAsync(source), account: client.accountIdentity())
                _ = try await PendingLocalCloudMove.prepare(source, uploaded: proof, destinationLocation: "cloud:/restart-local-move.txt",
                    root: fixture.appendingPathComponent("local-moves"))
                let item = try await client.children(of: nil).first { $0.name == source.lastPathComponent }!
                let target = local.appendingPathComponent("restart-online-move.txt")
                try bytes.write(to: target)
                _ = try await PendingOnlineMove.prepare(client, item: item, content: RemoteContent.snapshotAsync(source),
                    local: FileUndoRecord(source: source, destination: target, replacedBackup: nil),
                    sourceLocation: "cloud:/restart-local-move.txt", destinationLocation: target.path,
                    root: fixture.appendingPathComponent("online-moves"))
                print("PASS process 7 published independent local and online source-retention intents")
            } else if restartPhase == "move-rename" {
                let localJob = try PendingLocalCloudMove.pending(root: fixture.appendingPathComponent("local-moves")).first!
                try fm.moveItem(at: URL(fileURLWithPath: localJob.original), to: localJob.recovery)
                let onlineJob = try PendingOnlineMove.pending(root: fixture.appendingPathComponent("online-moves")).first!
                let item = try await client.restoreReference(onlineJob.source.id, path: onlineJob.source.path)
                try await client.move(item, parent: nil, name: onlineJob.recoveryName)
                print("PASS process 8 retained sources without saving completion, simulating abrupt termination")
            } else if restartPhase == "move-resume" {
                let onlineRoot = fixture.appendingPathComponent("online-moves")
                let onlineJob = try PendingOnlineMove.pending(root: onlineRoot).first!
                let undo = try await PendingOnlineMove.resume(onlineJob, client: client)
                require(!requests.contains("rename"), "move restart replayed completed online rename")
                _ = try await PersistentOnlineUndo.undo(undo, client: client)
                try PendingOnlineMove.finish(onlineJob, root: onlineRoot)
                let localRoot = fixture.appendingPathComponent("local-moves")
                let localJob = try PendingLocalCloudMove.pending(root: localRoot).first!
                let localUndo = try await PendingLocalCloudMove.resume(localJob, client: client)
                _ = try await PersistentOnlineUndo.undo(localUndo, client: client)
                require(try Data(contentsOf: URL(fileURLWithPath: localJob.original)) == bytes, "move restart lost original bytes")
                try PendingLocalCloudMove.finish(localJob, root: localRoot)
                print("PASS process 9 reconciled both source retentions and verified durable Undo")
            } else if restartPhase == "receipt-prepare" {
                let source = local.appendingPathComponent("receipt-restart.txt")
                try bytes.write(to: source)
                let job = try await PendingCloudUpload.prepare(source, source: source.path, client: client,
                    parent: nil, account: client.accountIdentity(), root: journal)
                let proof = try await PendingCloudUpload.resume(job, client: client, root: journal)
                require(proof != nil, "completed upload has no receipt")
                try fm.removeItem(at: source)
                print("PASS process 10 saved verified upload receipt before history completion")
            } else if restartPhase == "receipt-resume" {
                let job = try PendingCloudUpload.pending(root: journal).first!
                let proof = try await PendingCloudUpload.resume(job, client: client, root: journal)
                require(proof != nil, "process restart lost verified upload ownership")
                require(!requests.contains("upload"), "receipt recovery uploaded again")
                require(try Data(contentsOf: remote.appendingPathComponent(job.name)) == bytes, "receipt recovery changed bytes")
                _ = try await PersistentOnlineUndo.undo(proof!, client: client)
                require(!fm.fileExists(atPath: remote.appendingPathComponent(job.name).path), "recovered Undo did not retire target")
                try PendingCloudUpload.finish(job, root: journal)
                print("PASS process 11 recovered verified ownership and Undo without source or duplicate upload")
            } else if restartPhase == "early-move-prepare" {
                let source = local.appendingPathComponent("early-process-move.txt")
                try bytes.write(to: source)
                _ = try await PendingCloudUpload.prepare(source, source: source.path, client: client,
                    parent: nil, account: client.accountIdentity(), moveOriginal: source,
                    moveDestination: "cloud:/early-process-move.txt", root: journal)
                require(!fm.fileExists(atPath: remote.appendingPathComponent(source.lastPathComponent).path), "preparation published destination")
                print("PASS process 12 persisted move intent before any upload")
            } else if restartPhase == "early-move-upload" {
                let job = try PendingCloudUpload.pending(root: journal).first!
                _ = try await PendingCloudUpload.resume(job, client: client, root: journal)
                require(fm.fileExists(atPath: job.moveIntent!.original), "upload receipt removed original")
                print("PASS process 13 uploaded after restart without retiring source")
            } else if restartPhase == "early-move-retain" {
                let job = try PendingCloudUpload.pending(root: journal).first!
                _ = try await PendingCloudUpload.resumeMove(job, client: client, root: journal)
                require(!fm.fileExists(atPath: job.moveIntent!.original), "move did not retain source")
                print("PASS process 14 resumed move from durable upload receipt")
            } else if restartPhase == "early-move-undo" {
                let job = try PendingCloudUpload.pending(root: journal).first!
                let undo = try await PendingCloudUpload.resumeMove(job, client: client, root: journal)
                _ = try await PersistentOnlineUndo.undo(undo, client: client)
                require(try Data(contentsOf: URL(fileURLWithPath: job.moveIntent!.original)) == bytes, "cross-process move Undo lost source")
                try PendingCloudUpload.finish(job, root: journal)
                print("PASS process 15 reconciled source retention and restored original via Undo")
            } else if restartPhase == "replacement-move-prepare" {
                let seed = local.appendingPathComponent("replacement-process.txt")
                try Data("previous cloud destination".utf8).write(to: seed)
                try await client.upload(seed, parent: nil)
                let existing = try await client.children(of: nil).first { $0.name == seed.lastPathComponent }!
                try bytes.write(to: seed)
                _ = try await PendingCloudReplacement.prepare(seed, sourceLocation: seed.path, existing: existing, client: client,
                    parent: nil, moveOriginal: seed, moveDestination: "cloud:/replacement-process.txt", root: journal)
                print("PASS persisted replacement move intent before target displacement")
            } else if restartPhase == "replacement-move-resume" {
                let job = try PendingCloudReplacement.pending(root: journal).first!
                _ = try await PendingCloudReplacement.resumeMove(job, client: client, root: journal)
                require(!fm.fileExists(atPath: job.moveIntent!.original), "replacement move left visible local source")
                require(try Data(contentsOf: remote.appendingPathComponent(job.upload.name)) == bytes, "replacement move published wrong bytes")
                print("PASS replacement move resumed after process restart")
            } else if restartPhase == "replacement-move-undo" {
                let job = try PendingCloudReplacement.pending(root: journal).first!
                let undo = try await PendingCloudReplacement.resumeMove(job, client: client, root: journal)
                try JSONEncoder().encode(undo).write(to: fixture.appendingPathComponent("replacement-move-undo.json"), options: .atomic)
                _ = try await PersistentOnlineUndo.undo(undo, client: client)
                require(try Data(contentsOf: URL(fileURLWithPath: job.moveIntent!.original)) == bytes, "replacement move Undo lost local original")
                require(try Data(contentsOf: remote.appendingPathComponent(job.upload.name)) == Data("previous cloud destination".utf8), "replacement move Undo lost cloud destination")
                try PendingCloudReplacement.finish(job, root: journal)
                print("PASS replacement move restart reconciliation and two-sided Undo")
            } else if restartPhase == "early-download-prepare" {
                let source = local.appendingPathComponent("early-process-download.txt")
                try bytes.write(to: source)
                try await client.upload(source, parent: nil)
                let item = try await client.children(of: nil).first { $0.name == source.lastPathComponent }!
                let target = fixture.appendingPathComponent("move-download-target")
                try fm.createDirectory(at: target, withIntermediateDirectories: false)
                try Data("previous destination".utf8).write(to: target.appendingPathComponent(source.lastPathComponent))
                _ = try await PendingCloudDownload.prepare(item, client: client, destination: target, move: true, root: journal)
                print("PASS process 16 persisted cloud-local move before download")
            } else if restartPhase == "early-download-publish" {
                let job = try PendingCloudDownload.pending(root: journal).first!
                let payload = try await PendingCloudDownload.resume(job, client: client, root: journal)
                let target = try PendingCloudDownload.destination(job).appendingPathComponent(job.name)
                let backup = try SafeFileOperations.copyReplacing(source: payload, destination: target, replace: true)
                let record = FileUndoRecord(source: payload, destination: target, replacedBackup: backup)
                _ = try await PendingCloudDownload.completeMove(job, client: client, record: record,
                    sourceLocation: "cloud:/" + job.name, root: journal)
                print("PASS process 17 resumed download, published local copy and retained cloud original")
            } else if restartPhase == "early-download-undo" {
                let job = try PendingCloudDownload.pending(root: journal).first!
                let undo = try await PendingCloudDownload.completeMove(job, client: client,
                    sourceLocation: "cloud:/" + job.name, root: journal)
                _ = try await PersistentOnlineUndo.undo(undo, client: client)
                require(try Data(contentsOf: remote.appendingPathComponent(job.name)) == bytes, "download restart Undo lost original")
                require(try Data(contentsOf: PendingCloudDownload.destination(job).appendingPathComponent(job.name)) == Data("previous destination".utf8), "restart replacement Undo lost previous local target")
                try PendingCloudDownload.finish(job, root: journal)
                print("PASS process 18 reconciled published download move and restored cloud original")
            } else { fatalError("Unknown restart phase") }
        }
        if let restartPhase { try await runRestartPhase(restartPhase); return }
        func testUnicodeAndBatch() async throws {
            var unicodeName = "Prüfung.txt".precomposedStringWithCanonicalMapping
            let unicodeProfile = CloudConnection(name: "Unicode fixture", kind: "drive", remote: "synthetic", configPath: "/private/tmp/test.conf")
            let unicodeClient = CloudFileClient(unicodeProfile, transport: { _, _, operation, path, _, localURL, callback in
                do {
                    if operation == "list" {
                        callback(try JSONSerialization.data(withJSONObject: [["Name": unicodeName, "Path": unicodeName, "Size": 3, "IsDir": false, "ID": "unicode-fixture"]]), nil)
                    } else if operation == "download" {
                        require(Array(path.utf8) == Array(unicodeName.utf8), "download did not use provider-exact Unicode spelling")
                        try Data("abc".utf8).write(to: localURL!)
                        callback(Data(), nil)
                    } else { fatalError("unexpected Unicode fixture operation") }
                } catch { callback(nil, error as NSError) }
            })
            let unicodeBefore = try await unicodeClient.children(of: nil)[0]
            unicodeName = unicodeName.decomposedStringWithCanonicalMapping
            let unicodeAfter = try await unicodeClient.children(of: nil)[0]
            require(unicodeBefore.id == unicodeAfter.id, "Unicode spelling refresh changed stable reference")
            let unicodeDownload = try await unicodeClient.download(unicodeBefore)
            require(try Data(contentsOf: unicodeDownload) == Data("abc".utf8), "Unicode download content mismatch")
            try fm.removeItem(at: unicodeDownload.deletingLastPathComponent())
            print("PASS provider-exact Unicode spelling refresh with stable reference and verified download")
            var batchAttempts: [Int] = [], batchFailures: [Int] = []
            let failedCount = try await OnlineBatch.run([1, 2, 3, 4], operation: { value in
                batchAttempts.append(value)
                if value == 2 || value == 4 { throw CocoaError(.fileReadNoSuchFile) }
            }, failed: { value, _ in batchFailures.append(value) })
            require(batchAttempts == [1, 2, 3, 4] && batchFailures == [2, 4] && failedCount == 2,
                    "batch must identify failures exactly and continue independent items without replay")
            for cancellation in [CancellationError() as Error, URLError(.cancelled), CocoaError(.userCancelled)] {
                batchAttempts = []; batchFailures = []
                do {
                    _ = try await OnlineBatch.run([1, 2, 3], operation: { value in
                        batchAttempts.append(value)
                        if value == 2 { throw cancellation }
                    }, failed: { value, _ in batchFailures.append(value) })
                    fatalError("batch swallowed cancellation")
                } catch is CancellationError {} catch { fatalError("batch did not normalize cancellation") }
                require(batchAttempts == [1, 2] && batchFailures.isEmpty, "cancelled batch continued or reported duplicate failure")
            }
            let emptyFailures = try await OnlineBatch.run([Int](), operation: { _ in fatalError("empty batch ran") }, failed: { _, _ in fatalError("empty batch failed") })
            require(emptyFailures == 0, "empty batch failure count")
            print("PASS independent batch exact per-item failures, no replay, continuation and Swift/URL/Cocoa cancellation")
        }
        try await testUnicodeAndBatch()
        func testCancelAfterArchiveRename(occupiedOriginal: Bool) async throws {
            let source = remote.appendingPathComponent("cancelled-undo.txt")
            let content = Data("Owned cancellation fixture".utf8)
            try content.write(to: source)
            var held: (id: String, complete: (Data?, NSError?) -> Void)?
            var hold = true
            let interrupted = CloudFileClient(profile, transport: { id, data, operation, path, destination, localURL, reply in
                if hold && operation == "download" && path.hasPrefix(".OpenCommander-Undo-") {
                    hold = false
                    held = (id, reply)
                } else {
                    transport(id, data, operation, path, destination, localURL, reply)
                }
            }, cancel: { id in
                guard let request = held, request.id == id else { return }
                held = nil
                request.complete(nil, URLError(.cancelled) as NSError)
            })
            let item = try await interrupted.children(of: nil).first { $0.name == source.lastPathComponent }!
            let contentProof = try await interrupted.remoteSnapshot(item)
            let payload = CloudUndoPayload(endpoint: interrupted.clientID, account: try await interrupted.accountIdentity(),
                kind: "remove", current: try PersistentOnlineUndo.object(interrupted, item: item, content: contentProof))
            let saved = try JSONEncoder().encode(payload)
            let undo = Task { try await PersistentOnlineUndo.undo(payload, client: interrupted) }
            for _ in 0..<500 where held == nil { try await Task.sleep(nanoseconds: 2_000_000) }
            require(held != nil && !fm.fileExists(atPath: source.path), "Undo did not reach verification after archive rename")
            let occupant = Data("Another file now occupies the original name".utf8)
            if occupiedOriginal { try occupant.write(to: source) }
            undo.cancel()
            do { _ = try await undo.value; fatalError("cancelled Undo reported success") } catch {}
            if occupiedOriginal {
                require(try Data(contentsOf: source) == occupant, "late Undo rollback overwrote a new occupant")
                let retained = try fm.contentsOfDirectory(at: remote, includingPropertiesForKeys: nil)
                    .filter { $0.lastPathComponent.hasPrefix(".OpenCommander-Undo-") }
                let exact = try retained.filter { try Data(contentsOf: $0) == content }
                require(exact.count == 1 && interrupted.moveBackupLocation?.hasSuffix(exact[0].lastPathComponent) == true,
                        "blocked rollback did not retain the exact recovery copy")
                try fm.removeItem(at: source)
                try fm.removeItem(at: exact[0])
                print("PASS late Undo cancellation preserves a new occupant and the exact retained cloud object")
                return
            }
            require(fm.fileExists(atPath: source.path), "late Undo cancellation stranded the original cloud name")
            require(try Data(contentsOf: source) == content, "late Undo rollback changed the original bytes")
            let reopened = CloudFileClient(profile, transport: transport)
            let restored = try await reopened.children(of: nil).first { $0.name == item.name }
            require(restored?.providerID == item.providerID, "late Undo rollback changed the provider ID")
            let persisted = try JSONDecoder().decode(CloudUndoPayload.self, from: saved)
            _ = try await PersistentOnlineUndo.undo(persisted, client: reopened)
            require(!fm.fileExists(atPath: source.path), "reopened Undo did not retire the restored source")
            let retained = try fm.contentsOfDirectory(at: remote, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(".OpenCommander-Undo-") }
            let exact = try retained.filter { try Data(contentsOf: $0) == content }
            require(exact.count == 1, "reopened Undo did not keep one exact recovery copy")
            try fm.removeItem(at: exact[0])
            print("PASS cancellation after cloud Undo rename restores original ID and bytes, and a reopened Undo completes")
        }
        try await testCancelAfterArchiveRename(occupiedOriginal: false)
        try await testCancelAfterArchiveRename(occupiedOriginal: true)

        enum FlatReplacementOperation: String { case copy, localMove, crossMove }
        func testFlatReplacementUndoAfterCommittedRename(_ operation: FlatReplacementOperation, legacyAlias: Bool = false) async throws {
            let name = "flat-undo-\(operation.rawValue).txt"
            let previousName = ".OpenCommander-Replaced-" + UUID().uuidString
            let published = remote.appendingPathComponent(name)
            let previous = remote.appendingPathComponent(previousName)
            let newData = Data("verified new destination".utf8)
            let oldData = Data("verified displaced destination".utf8)
            try newData.write(to: published)
            try oldData.write(to: previous)
            defer {
                try? fm.removeItem(at: published)
                try? fm.removeItem(at: previous)
            }
            let items = try await client.children(of: nil)
            let newItem = items.first { $0.name == name }!
            let oldItem = items.first { $0.name == previousName }!
            let replacement = try await PersistentOnlineUndo.replacement(client, record: .init(
                previous: oldItem, replacement: newItem, parent: nil, name: name,
                previousContent: client.remoteSnapshot(oldItem), replacementContent: client.remoteSnapshot(newItem)),
                account: client.accountIdentity())
            let originalSource: URL?
            let sourceRecovery: URL?
            let origin: CloudFileClient?
            let payload: CloudUndoPayload
            switch operation {
            case .copy:
                originalSource = nil; sourceRecovery = nil; origin = nil
                payload = replacement
            case .localMove:
                let source = local.appendingPathComponent(name)
                let recovery = local.appendingPathComponent("retained-" + name)
                try newData.write(to: recovery)
                originalSource = source; sourceRecovery = recovery; origin = nil
                payload = try await PersistentOnlineUndo.localMove(replacement, original: source, recovery: recovery)
            case .crossMove:
                let source = secondRemote.appendingPathComponent(name)
                let recovery = secondRemote.appendingPathComponent(".OpenCommander-Moved-" + UUID().uuidString)
                try newData.write(to: recovery)
                let peer = CloudFileClient(CloudConnection(name: "Flat Undo source", kind: "drive", remote: "second",
                                                          configPath: "/private/tmp/second.conf"), transport: transport)
                let item = try await peer.children(of: nil).first { $0.name == recovery.lastPathComponent }!
                let proof = try await PersistentOnlineUndo.object(peer, item: item, content: peer.remoteSnapshot(item))
                let restore = CloudUndoPayload.SourceRestore(endpoint: peer.clientID, account: try await peer.accountIdentity(),
                    recovery: proof, name: name, parent: item.parentReference?.id, parentPath: try peer.persistentPath(item.parentReference?.id))
                originalSource = source; sourceRecovery = recovery; origin = peer
                payload = try PersistentOnlineUndo.crossMove(replacement, source: restore)
            }
            defer {
                if let originalSource { try? fm.removeItem(at: originalSource) }
                if let sourceRecovery { try? fm.removeItem(at: sourceRecovery) }
            }
            let stored = try JSONEncoder().encode(payload)
            var held: (id: String, complete: (Data?, NSError?) -> Void)?
            var retainedName: String?
            let interrupted = CloudFileClient(profile, transport: { id, data, operation, path, destination, localURL, reply in
                if operation == "download", path.hasPrefix(".OpenCommander-Undo-"), retainedName == nil {
                    retainedName = path
                    held = (id, reply)
                } else {
                    transport(id, data, operation, path, destination, localURL, reply)
                }
            }, cancel: { id in
                guard let request = held, request.id == id else { return }
                held = nil
                request.complete(nil, URLError(.cancelled) as NSError)
            })
            let undo = Task { try await PersistentOnlineUndo.undo(payload, client: interrupted, sourceClient: origin) }
            for _ in 0..<500 where held == nil { try await Task.sleep(nanoseconds: 2_000_000) }
            guard let retainedName, held != nil else { fatalError("Replacement Undo did not start verifying the retained target") }
            let savedName = legacyAlias ? ".OpenCommander-Undo-" + UUID().uuidString : retainedName
            let cancelledTarget = remote.appendingPathComponent(retainedName)
            let retained = remote.appendingPathComponent(savedName)
            defer {
                try? fm.removeItem(at: cancelledTarget)
                if legacyAlias { try? fm.removeItem(at: retained) }
            }
            undo.cancel()
            do { _ = try await undo.value; fatalError("Cancelled replacement Undo reported success") } catch {}
            require(try !fm.fileExists(atPath: published.path) &&
                    Data(contentsOf: cancelledTarget) == newData &&
                    Data(contentsOf: previous) == oldData, "Cancelled flat replacement lost a provider object")
            if let originalSource {
                require(try Data(contentsOf: originalSource) == newData, "Cancel after destination rename lost the restored source")
            }
            if legacyAlias { try fm.moveItem(at: cancelledTarget, to: retained) }
            let reopened = CloudFileClient(profile, transport: transport)
            let persisted = try JSONDecoder().decode(CloudUndoPayload.self, from: stored)
            let occupant = Data("different new file occupies the original path".utf8)
            try occupant.write(to: published, options: .withoutOverwriting)
            do { _ = try await PersistentOnlineUndo.undo(persisted, client: reopened, sourceClient: origin); fatalError("Occupied original path was accepted") } catch {}
            require(try Data(contentsOf: published) == occupant && Data(contentsOf: retained) == newData &&
                    Data(contentsOf: previous) == oldData, "Conflicted flat replacement Undo changed data")
            try fm.removeItem(at: published)
            if let originalSource {
                try occupant.write(to: originalSource)
                do { _ = try await PersistentOnlineUndo.undo(persisted, client: reopened, sourceClient: origin); fatalError("Changed restored source was accepted") } catch {}
                require(try Data(contentsOf: originalSource) == occupant && !fm.fileExists(atPath: published.path) &&
                        Data(contentsOf: retained) == newData && Data(contentsOf: previous) == oldData,
                        "Undo mutated the destination after an external source edit")
                try newData.write(to: originalSource)
            }
            let reported = try await PersistentOnlineUndo.undo(persisted, client: reopened, sourceClient: origin)
            let after = try await reopened.children(of: nil)
            let reportedPath = operation == .localMove ? sourceRecovery?.path : savedName
            require(try reported == reportedPath &&
                    after.first(where: { $0.name == name })?.providerID == oldItem.providerID &&
                    after.first(where: { $0.name == savedName })?.providerID == newItem.providerID &&
                    Data(contentsOf: published) == oldData &&
                    Data(contentsOf: retained) == newData, "Reopened Undo lost the exact replacement or original provider identity")
            if let originalSource {
                require(try Data(contentsOf: originalSource) == newData, "Reopened Undo lost the exact source")
            }
            print("PASS flat provider replacement Undo resumes after cancellation during post-rename verification; operation: \(operation.rawValue), legacy alias: \(legacyAlias)")
        }
        try await testFlatReplacementUndoAfterCommittedRename(.copy)
        try await testFlatReplacementUndoAfterCommittedRename(.copy, legacyAlias: true)
        try await testFlatReplacementUndoAfterCommittedRename(.localMove)
        try await testFlatReplacementUndoAfterCommittedRename(.crossMove)

        let content = Data("synthetic data, not personal cloud content".utf8)
        func testFileOperations() async throws -> OneDriveItem {
            let file = local.appendingPathComponent("Grüsse: Drive\\Name.txt")
            try content.write(to: file)
            try await client.uploadTree(file, parent: nil)
            let listing = try await client.children(of: nil)
            require(listing.count == 1 && listing[0].name == file.lastPathComponent, "cloud names or upload publication changed")
            let item = listing[0]
            require(!requests.contains("link"), "listing or upload changed sharing without an explicit request")
            let confirmedAccount = try await client.accountIdentity()
            let shareRoot = try await client.metadata(nil)
            do { _ = try await client.createPublicShareLink(shareRoot, confirmedAccount: confirmedAccount); fatalError("Cloud root was shared") } catch {}
            var shortcut = item
            shortcut.providerID = "owned-target\towned-shortcut"
            let beforeShortcut = requests.count
            require(!shortcut.canShareFromMenu(selectedIDs: [shortcut.id]), "Drive shortcut exposed the sharing action")
            do {
                _ = try await client.createPublicShareLink(shortcut, confirmedAccount: confirmedAccount)
                fatalError("Drive shortcut was shared")
            } catch {
                require(error.localizedDescription == "cloud_share_selection" && requests.count == beforeShortcut,
                        "Drive shortcut reached the provider")
            }
            let beforeUnconfirmedShare = requests.count
            do { _ = try await client.createPublicShareLink(item, confirmedAccount: ""); fatalError("Unconfirmed sharing accepted") }
            catch { require(error.localizedDescription == "cloud_share_selection" && requests.count == beforeUnconfirmedShare, "Unconfirmed sharing accessed provider") }
            changedShareIdentity = true
            do { _ = try await client.createPublicShareLink(item, confirmedAccount: confirmedAccount); fatalError("Different provider identity was shared") } catch {}
            changedShareIdentity = false
            require(!requests.contains("link"), "Root or changed identity sent a link mutation")
            let beforeStaleShare = requests.count
            do {
                _ = try await client.createPublicShareLink(item, confirmedAccount: "previous-account")
                fatalError("Same file was shared under an unconfirmed account")
            } catch { require((error as NSError).localizedDescription == "cloud_config_changed", "Stale confirmation lost its account error") }
            require(requests.count == beforeStaleShare, "Stale confirmation contacted the file provider")
            let sharingURL = try await client.createPublicShareLink(item, confirmedAccount: confirmedAccount)
            require(sharingURL.host == "drive.google.com" && requests.filter { $0 == "link" }.count == 1, "explicit link request was not bounded to one mutation")
            for value in ["http://drive.google.com/test", "https://drive.google.com.evil.invalid/test", "https://user:password@drive.google.com/test", "file:///tmp/test", String(repeating: "x", count: 8193)] {
                do { _ = try CloudFileClient.sharingURL(Data(value.utf8), kind: "drive"); fatalError("unsafe sharing response accepted") } catch {}
            }
            require(try CloudFileClient.sharingURL(Data("https://www.dropbox.com/scl/fi/synthetic/test".utf8), kind: "dropbox").host == "www.dropbox.com", "Dropbox sharing URL refused")
            require(try CloudFileClient.sharingURL(Data("https://example.sharepoint.com/:u:/synthetic".utf8), kind: "onedrive").host == "example.sharepoint.com", "OneDrive business sharing URL refused")
            for kind in ["drive", "onedrive", "dropbox", "iclouddrive"] {
                var location = profile; location.kind = kind
                do {
                    _ = try RcloneCommandPlan.arguments(profile: location, operation: "link", path: "file.txt")
                    fatalError("Unbound path-based link command was accepted")
                } catch {}
            }
            print("PASS explicit-only cloud public-link request, bounded HTTPS provider URL validation and no path-based rclone fallback")
            let previousLinkRequests = requests.filter { $0 == "link" }.count
            shareFailure = CloudProviderErrors.sharingFailure(CloudProviderErrors.temporary("cloud_timeout"), afterLaunch: true)
            do {
                _ = try await client.createPublicShareLink(item, confirmedAccount: confirmedAccount)
                fatalError("a failed link command returned a URL")
            } catch {
                let failure = error as NSError
                require(failure.localizedDescription == "cloud_timeout" &&
                        failure.userInfo[CloudProviderErrors.sharingMayRemainKey] as? Bool == true,
                        "cloud file client lost a potential live share after the backend stopped responding")
            }
            shareFailure = nil
            require(requests.filter { $0 == "link" }.count == previousLinkRequests + 1,
                    "a link request with an unknown outcome was retried")
            require(try Data(contentsOf: remote.appendingPathComponent(item.name)) == content,
                    "a failed share altered the test file")
            print("PASS cloud public-link timeout preserves single-request uncertainty and exact source bytes")
            let downloaded = try await client.download(item)
            defer { try? fm.removeItem(at: downloaded.deletingLastPathComponent()) }
            let copied = try Data(contentsOf: downloaded)
            require(copied == content, "cloud download differs")
            print("PASS cloud transport adapter: Unicode/colon/backslash names, upload readback, publication and verified download")
            try await client.createFolder("Ziel", parent: nil)
            let destination = try await client.children(of: nil).first { $0.name == "Ziel" }!
            try await client.move(item, parent: destination.id, name: "Neu.txt")
            require(!fm.fileExists(atPath: remote.appendingPathComponent(file.lastPathComponent).path), "cloud move left original visible")
            require(fm.fileExists(atPath: remote.appendingPathComponent("Ziel/Neu.txt").path), "cloud move destination missing")
            let saved = try fm.contentsOfDirectory(at: remote, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix(".OpenCommander-Recovery-") }!
            require(try Data(contentsOf: saved) == content, "cloud move backup differs")
            require(client.moveBackupLocation?.contains(saved.lastPathComponent) == true, "cloud recovery location unavailable")
            print("PASS cloud move keeps and verifies original recovery copy before reporting success")
            let folderName = "Empty folders move fixture"
            let treeSource = remote.appendingPathComponent(folderName, isDirectory: true)
            try fm.createDirectory(at: treeSource.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
            guard let tree = try await client.children(of: nil).first(where: { $0.name == folderName }) else {
                fatalError("Missing cloud move tree fixture")
            }
            let startTreeRequests = requests.count
            try await client.move(tree, parent: nil, name: "Moved empty folders fixture")
            let treeRequests = requests.dropFirst(startTreeRequests)
            require(treeRequests.contains("copytree") && !treeRequests.contains("copy"),
                    "Folder move used a backup command that omits empty directories")
            guard let backupPath = client.moveBackupLocation else { fatalError("Missing cloud directory recovery path") }
            let backupTree = remote.appendingPathComponent((backupPath as NSString).lastPathComponent)
            let movedTree = remote.appendingPathComponent("Moved empty folders fixture")
            require(fm.fileExists(atPath: backupTree.appendingPathComponent("Nested/Empty").path) &&
                    fm.fileExists(atPath: movedTree.appendingPathComponent("Nested/Empty").path) &&
                    !fm.fileExists(atPath: treeSource.path),
                    "Folder move failed to retain the empty descendants in its recovery copy")
            try fm.removeItem(at: backupTree)
            try fm.removeItem(at: movedTree)
            print("PASS cloud folder move uses recursive recovery copy and preserves nested empty directories")
            do {
                let name = "Empty directory restore fixture"
                let original = remote.appendingPathComponent(name, isDirectory: true)
                try fm.createDirectory(at: original, withIntermediateDirectories: false)
                var iCloudProfile = profile
                iCloudProfile.kind = "iclouddrive"
                var restoreRequests: [String] = []
                let iCloud = CloudFileClient(iCloudProfile, transport: { id, config, operation, path, destination, local, reply in
                    restoreRequests.append(operation)
                    if operation == "copytree" {
                        // Reproduce the iCloud backend reporting success without copying an empty root.
                        reply(Data(), nil)
                    } else {
                        transport(id, config, operation, path, destination, local, reply)
                    }
                })
                guard let item = try await iCloud.children(of: nil).first(where: { $0.name == name }) else {
                    fatalError("Missing empty iCloud directory fixture")
                }
                let receipt = try await PersistentOnlineUndo.cloudRecoveryDelete(iCloud, item: item)
                require(!fm.fileExists(atPath: original.path), "iCloud deletion left the original name visible")
                restoreRequests.removeAll()
                let backup = try await PersistentOnlineUndo.undo(receipt, client: iCloud)
                require(restoreRequests.contains("mkdir") && !restoreRequests.contains("copytree"),
                        "iCloud Undo relied on an empty copy instead of creating its backup directory")
                require(try fm.contentsOfDirectory(atPath: original.path).isEmpty,
                        "iCloud Undo lost the empty source directory")
                guard let backupName = backup.map({ ($0 as NSString).lastPathComponent }) else {
                    fatalError("iCloud Undo omitted its empty recovery copy")
                }
                let retained = remote.appendingPathComponent(backupName, isDirectory: true)
                require(try fm.contentsOfDirectory(atPath: retained.path).isEmpty,
                        "The new iCloud recovery directory was not verified")
                try fm.removeItem(at: retained)
                try fm.removeItem(at: original)
                print("PASS iCloud Undo explicitly creates a recovery directory before restoring an empty folder")
            }
            do {
                var dropboxProfile = profile
                dropboxProfile.kind = "dropbox"
                let original = remote.appendingPathComponent("Dropbox-identity-source.txt")
                let destination = remote.appendingPathComponent("Dropbox-identity-target.txt")
                let held = remote.appendingPathComponent("Dropbox-identity-held.txt")
                let bytes = Data("same bytes with distinct identities".utf8)
                try bytes.write(to: original, options: .withoutOverwriting)
                let dropbox = CloudFileClient(dropboxProfile, transport: { id, config, operation, path, name, local, reply in
                    transport(id, config, operation, path, name, local) { data, error in
                        do {
                            if error == nil, operation == "rename", name == destination.lastPathComponent {
                                try fm.moveItem(at: destination, to: held)
                                try fm.copyItem(at: held, to: destination)
                            }
                            reply(data, error)
                        } catch { reply(nil, error as NSError) }
                    }
                })
                guard let selected = try await dropbox.children(of: nil).first(where: { $0.name == original.lastPathComponent }) else {
                    fatalError("Missing Dropbox identity fixture")
                }
                do {
                    try await dropbox.move(selected, parent: nil, name: destination.lastPathComponent)
                    fatalError("Dropbox move accepted a byte-identical object with a different ID")
                } catch let error as NSError {
                    require(error.domain == "OpenCommander.Cloud" && error.localizedDescription == "cloud_changed",
                            "Dropbox destination substitution was not classified as a changed object")
                }
                guard let recovered = dropbox.moveBackupLocation else { fatalError("Verified recovery copy lost") }
                let copy = remote.appendingPathComponent((recovered as NSString).lastPathComponent)
                require(try Data(contentsOf: copy) == bytes && Data(contentsOf: held) == bytes &&
                        Data(contentsOf: destination) == bytes && !fm.fileExists(atPath: original.path),
                        "Dropbox substitution altered an object or discarded the recovery copy")
                for url in [copy, held, destination] { try fm.removeItem(at: url) }
                print("PASS Dropbox move refuses a different provider ID with identical bytes and preserves the recovery copy")
            }
            let changed = try await client.children(of: destination.id)[0]
            try Data("changed".utf8).write(to: remote.appendingPathComponent("Ziel/Neu.txt"))
            let before = requests.count
            do { try await client.move(changed, parent: nil, name: "stale.txt"); fatalError("stale move accepted") } catch {}
            require(!requests.dropFirst(before).contains("rename"), "stale source was renamed")
            require(!fm.fileExists(atPath: remote.appendingPathComponent("stale.txt").path), "stale move target published")
            let fresh = try await client.children(of: destination.id).first { $0.name == "Neu.txt" }!
            let deletionUndo = try await PersistentOnlineUndo.cloudRecoveryDelete(client, item: fresh)
            require(!fm.fileExists(atPath: remote.appendingPathComponent("Ziel/Neu.txt").path), "recycle did not remove original name")
            let recovered = try fm.contentsOfDirectory(atPath: remote.appendingPathComponent("Ziel").path)
            require(recovered.count == 1 && recovered[0].hasPrefix(".OpenCommander-Recovery-"), "recycle did not retain data")
            print("PASS stale version refuses rename; cloud removal retains recoverable original")
            let savedDeletionUndo = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(deletionUndo))
            let reopenedDeletionClient = CloudFileClient(profile, transport: transport)
            let deletedOriginal = remote.appendingPathComponent("Ziel/Neu.txt")
            try Data("later file at original name".utf8).write(to: deletedOriginal)
            do { _ = try await PersistentOnlineUndo.undo(savedDeletionUndo, client: reopenedDeletionClient); fatalError("delete Undo overwrote an occupied original") } catch {}
            require(try Data(contentsOf: deletedOriginal) == Data("later file at original name".utf8), "delete Undo changed collision")
            try fm.removeItem(at: deletedOriginal)
            let undoRecovery = try await PersistentOnlineUndo.undo(savedDeletionUndo, client: reopenedDeletionClient)
            require(try Data(contentsOf: deletedOriginal) == Data("changed".utf8), "restart delete Undo lost original bytes")
            let undoCopies = try fm.contentsOfDirectory(at: deletedOriginal.deletingLastPathComponent(), includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix(".OpenCommander-Recovery-") }
            require(undoCopies.count == 1 && undoCopies[0].lastPathComponent != recovered[0], "delete Undo did not retain the expected recovery copy")
            require(undoRecovery == profile.name + ":/Ziel/" + undoCopies[0].lastPathComponent,
                    "delete Undo must report the exact new recovery copy for History")
            require(try Data(contentsOf: undoCopies[0]) == Data("changed".utf8), "reported delete Undo recovery copy differs")
            print("PASS recoverable cloud deletion Undo survives new client/reference serialization and refuses an occupied original")
            let nativeURL = remote.appendingPathComponent("NativeDocument.docx")
            try content.write(to: nativeURL); unknownNames.insert(nativeURL.lastPathComponent)
            let native = try await client.children(of: nil).first { $0.name == nativeURL.lastPathComponent }!
            require(native.size == nil, "unknown export was presented as empty content")
            let exported = try await client.download(native)
            require(try Data(contentsOf: exported) == content, "Google native document export differs")
            try fm.removeItem(at: exported.deletingLastPathComponent())
            require(requests.last == "list" && requests.contains("export"), "native export did not verify source version")
            let exportPlan = try RcloneCommandPlan.arguments(profile: profile, operation: "export", path: native.name, local: local.appendingPathComponent(native.name))
            require(exportPlan.contains("--max-transfer") && exportPlan.contains("256Mi") && exportPlan.contains("HARD"), "native export must be bounded")
            var nonGoogle = profile; nonGoogle.kind = "onedrive"
            do { _ = try RcloneCommandPlan.arguments(profile: nonGoogle, operation: "export", path: native.name, local: exported); fatalError("other provider treated as native Google export") } catch {}
            let unknownBefore = requests.count
            do { try await client.move(native, parent: destination.id, name: "converted.docx"); fatalError("unknown move accepted") } catch {}
            do { try await client.recycle(native); fatalError("unknown removal accepted") } catch {}
            require(!requests.dropFirst(unknownBefore).contains { ["download", "copy", "rename", "upload"].contains($0) }, "unknown export caused a content change")
            require(try Data(contentsOf: nativeURL) == content, "native document changed")
            changeDuringExport = true
            do { _ = try await client.download(native); fatalError("changed native document was exported successfully") } catch {}
            require(!fm.fileExists(atPath: exportOutputs.last!.deletingLastPathComponent().path), "changed export left private staging behind")
            changeDuringExport = false
            try content.write(to: nativeURL)
            failExports = true
            do { _ = try await client.download(native); fatalError("cancelled native export succeeded") } catch {}
            require(!fm.fileExists(atPath: exportOutputs.last!.deletingLastPathComponent().path), "cancelled export left staging behind")
            failExports = false
            try await client.createFolder("Native Folder", parent: nil)
            let nativeFolder = try await client.children(of: nil).first { $0.name == "Native Folder" }!
            let nativeChild = remote.appendingPathComponent("Native Folder/Sheet.xlsx")
            try content.write(to: nativeChild); unknownNames.insert("Sheet.xlsx")
            let exportedFolder = try await client.downloadTree(nativeFolder)
            require(try Data(contentsOf: exportedFolder.appendingPathComponent("Sheet.xlsx")) == content, "recursive native export differs")
            try fm.removeItem(at: exportedFolder.deletingLastPathComponent())
            let beforeFolderMove = requests.count
            do { try await client.move(nativeFolder, parent: destination.id, name: "Moved Native Folder"); fatalError("folder containing native original was destructively moved") } catch {}
            require(!requests.dropFirst(beforeFolderMove).contains { ["copy", "rename", "upload"].contains($0) }, "native folder move mutated original")
            let invalidData = try JSONSerialization.data(withJSONObject: ["Name": "invalid", "Path": "invalid", "Size": -2, "IsDir": false])
            do { try JSONDecoder().decode(RcloneListingItem.self, from: invalidData).validate(); fatalError("invalid negative size accepted") } catch {}
            print("PASS Google native document bounded export; other providers refused; original protected from destructive move/removal")
            return destination
        }
        let destination = try await testFileOperations()

        let secondProfile = CloudConnection(name: "Second Test Account", kind: "drive", remote: "second", configPath: "/private/tmp/second.conf")
        let secondClient = CloudFileClient(secondProfile, transport: transport)
        func testMoveRecovery() async throws -> URL {
            let crossFile = local.appendingPathComponent("CrossAccount.txt")
            try content.write(to: crossFile)
            try await client.upload(crossFile, parent: nil)
            let crossSource = try await client.children(of: nil).first { $0.name == crossFile.lastPathComponent }!
            let crossContent = try await CommanderOnlineTools.contentSnapshot(client, item: crossSource)
            try await secondClient.upload(crossFile, parent: nil)
            let targetUndo = try await PersistentOnlineUndo.uploaded(secondClient, parent: nil, name: crossSource.name, content: crossContent, account: secondClient.accountIdentity())
            let retainedSource = try await PersistentOnlineUndo.retainMoveSource(client, item: crossSource, content: crossContent, account: client.accountIdentity())
            let crossUndo = try PersistentOnlineUndo.crossMove(targetUndo, source: retainedSource)
            let savedCrossUndo = try JSONEncoder().encode(crossUndo)
            let restoredCrossUndo = try JSONDecoder().decode(CloudUndoPayload.self, from: savedCrossUndo)
            do { _ = try await PersistentOnlineUndo.undo(restoredCrossUndo, client: secondClient, sourceClient: secondClient); fatalError("cross-account undo accepted wrong source account") } catch {}
            require(fm.fileExists(atPath: secondRemote.appendingPathComponent(crossSource.name).path), "wrong account damaged target")
            try Data("occupied".utf8).write(to: remote.appendingPathComponent(crossSource.name))
            do { _ = try await PersistentOnlineUndo.undo(restoredCrossUndo, client: secondClient, sourceClient: client); fatalError("cross-account undo overwrote source collision") } catch {}
            require(try Data(contentsOf: secondRemote.appendingPathComponent(crossSource.name)) == content, "source collision damaged target")
            try fm.removeItem(at: remote.appendingPathComponent(crossSource.name))
            _ = try await PersistentOnlineUndo.undo(restoredCrossUndo, client: secondClient, sourceClient: client)
            require(try Data(contentsOf: remote.appendingPathComponent(crossSource.name)) == content, "cross-account undo did not restore source")
            require(!fm.fileExists(atPath: secondRemote.appendingPathComponent(crossSource.name).path), "cross-account undo left target visible")
            print("PASS persistent cross-account move Undo restores source, retains destination recovery, refuses wrong accounts and occupied source names")
            let localMoveSource = local.appendingPathComponent("local-move-proof.txt")
            let localRecovery = local.appendingPathComponent("retained-local-move-proof.txt")
            try content.write(to: localMoveSource)
            try await client.uploadTree(localMoveSource, parent: nil)
            let uploadedLocalMove = try await PersistentOnlineUndo.uploaded(client, parent: nil, name: localMoveSource.lastPathComponent,
                content: RemoteContent.snapshotAsync(localMoveSource), account: client.accountIdentity())
            try fm.moveItem(at: localMoveSource, to: localRecovery)
            let localMoveUndo = try await PersistentOnlineUndo.localMove(uploadedLocalMove, original: localMoveSource, recovery: localRecovery)
            let reloadedLocalUndo = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(localMoveUndo))
            try Data("occupied local path".utf8).write(to: localMoveSource)
            do { _ = try await PersistentOnlineUndo.undo(reloadedLocalUndo, client: client); fatalError("local move Undo overwrote occupied source") } catch {}
            require(fm.fileExists(atPath: remote.appendingPathComponent(localMoveSource.lastPathComponent).path), "failed local restore removed cloud copy")
            try fm.removeItem(at: localMoveSource)
            try Data("changed recovery".utf8).write(to: localRecovery)
            do { _ = try await PersistentOnlineUndo.undo(reloadedLocalUndo, client: client); fatalError("local move Undo accepted changed recovery") } catch {}
            try content.write(to: localRecovery)
            _ = try await PersistentOnlineUndo.undo(reloadedLocalUndo, client: client)
            require(try Data(contentsOf: localMoveSource) == content, "local move Undo did not restore bytes")
            require(fm.fileExists(atPath: localRecovery.path), "local move Undo discarded recovery")
            require(!fm.fileExists(atPath: remote.appendingPathComponent(localMoveSource.lastPathComponent).path), "local move Undo left cloud target visible")
            print("PASS persistent local-to-cloud move Undo restores source first; collision and changed recovery preserve cloud copy")
            let onlineMoveSeed = local.appendingPathComponent("online-move-seed.txt")
            let downloadedMove = local.appendingPathComponent("online-move-downloaded.txt")
            try content.write(to: onlineMoveSeed)
            try await client.uploadTree(onlineMoveSeed, parent: nil)
            let onlineMoveItem = try await client.children(of: nil).first { $0.name == onlineMoveSeed.lastPathComponent }!
            try fm.copyItem(at: onlineMoveSeed, to: downloadedMove)
            let copiedRecord = FileUndoRecord(source: onlineMoveSeed, destination: downloadedMove, replacedBackup: nil)
            let movedProof = try await PersistentOnlineUndo.retainMoveSource(client, item: onlineMoveItem,
                content: RemoteContent.snapshotAsync(onlineMoveSeed), account: client.accountIdentity())
            let downloadUndo = try PersistentOnlineUndo.downloadMove(movedProof, local: copiedRecord)
            let restoredDownloadUndo = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(downloadUndo))
            try Data("occupied online name".utf8).write(to: remote.appendingPathComponent(onlineMoveSeed.lastPathComponent))
            do { _ = try await PersistentOnlineUndo.undo(restoredDownloadUndo, client: client); fatalError("download move Undo overwrote online collision") } catch {}
            require(try Data(contentsOf: downloadedMove) == content, "failed remote restoration displaced local copy")
            try fm.removeItem(at: remote.appendingPathComponent(onlineMoveSeed.lastPathComponent))
            _ = try await PersistentOnlineUndo.undo(restoredDownloadUndo, client: client)
            require(try Data(contentsOf: remote.appendingPathComponent(onlineMoveSeed.lastPathComponent)) == content, "download move Undo lost online source")
            require(!fm.fileExists(atPath: downloadedMove.path), "download move Undo retained visible local copy")
            print("PASS persistent cloud-to-local move Undo restores online source before guarded local recovery; collision preserves both copies")
            let moveJournal = local.appendingPathComponent("move-journal")
            let cleanupSeed = local.appendingPathComponent("move-cleanup.txt")
            try content.write(to: cleanupSeed)
            try await client.upload(cleanupSeed, parent: nil)
            try await secondClient.upload(cleanupSeed, parent: nil)
            let cleanupSource = try await client.children(of: nil).first { $0.name == cleanupSeed.lastPathComponent }!
            let cleanupContent = try await RemoteContent.snapshotAsync(cleanupSeed)
            let cleanupTarget = try await PersistentOnlineUndo.uploaded(secondClient, parent: nil, name: cleanupSource.name,
                content: cleanupContent, account: secondClient.accountIdentity())
            let cleanupJob = try await PendingOnlineMove.prepare(client, item: cleanupSource, content: cleanupContent,
                uploaded: cleanupTarget, sourceLocation: "source:/move-cleanup.txt", destinationLocation: "target:/move-cleanup.txt", root: moveJournal)
            let cleanupReloaded = try PendingOnlineMove.pending(root: moveJournal).first!
            require(cleanupReloaded.id == cleanupJob.id, "move cleanup intent lost on reload")
            let proofRequestOffset = requests.count
            _ = try await CommanderProviderSourceIdentity.verify(cleanupJob.providerSource!, item: cleanupSource,
                client: client, originalVersion: true)
            let leafProofRequests = requests.dropFirst(proofRequestOffset)
            require(leafProofRequests.filter { $0 == "list" }.count == 2 &&
                leafProofRequests.filter { $0 == "storage-entry" }.count == 2,
                "Regular-file proof must bracket both storage reads without a descendant-only listing")
            print("PASS regular-file move authority retains two metadata and two namespace reads")
            do { _ = try await PendingOnlineMove.resume(cleanupReloaded, client: secondClient, targetClient: secondClient); fatalError("move cleanup accepted wrong source account") } catch {}
            try Data("changed target".utf8).write(to: secondRemote.appendingPathComponent(cleanupSource.name))
            do { _ = try await PendingOnlineMove.resume(cleanupReloaded, client: client, targetClient: secondClient); fatalError("move cleanup accepted changed target") } catch {}
            require(fm.fileExists(atPath: remote.appendingPathComponent(cleanupSource.name).path), "changed target removed original source")
            try content.write(to: secondRemote.appendingPathComponent(cleanupSource.name))
            // Simulate a server-side rename that succeeded just before process loss.
            try await client.move(cleanupSource, parent: nil, name: cleanupJob.recoveryName)
            let beforeCleanupRetry = requests.filter { $0 == "rename" }.count
            let beforeStorageReads = storageEntryPaths.count
            let cleanupUndo = try await PendingOnlineMove.resume(cleanupReloaded, client: client, targetClient: secondClient)
            let retainedReads = storageEntryPaths.dropFirst(beforeStorageReads).filter { $0 == cleanupJob.recoveryName }
            let retainedProof = cleanupUndo.sourceRestore?.recovery.providerSourceIdentity
            require(retainedReads.count == 4 && retainedProof != nil && retainedProof?.id == cleanupJob.providerSource?.id,
                    "move recovery must save the final provider proof without repeating its namespace bracket")
            print("PASS move recovery stores the final retained-source proof with one namespace bracket per validation")
            _ = try await PendingOnlineMove.resume(cleanupReloaded, client: client, targetClient: secondClient)
            require(requests.filter { $0 == "rename" }.count == beforeCleanupRetry, "move recovery replayed completed rename")
            _ = try await PersistentOnlineUndo.undo(cleanupUndo, client: secondClient, sourceClient: client)
            require(try Data(contentsOf: remote.appendingPathComponent(cleanupSource.name)) == content, "recovered move Undo lost original")
            try PendingOnlineMove.finish(cleanupReloaded, root: moveJournal)
            require(try PendingOnlineMove.pending(root: moveJournal).isEmpty, "finished move journal retained")
            let localTarget = local.appendingPathComponent("download-cleanup.txt")
            try content.write(to: localTarget)
            let localRecord = FileUndoRecord(source: cleanupSeed, destination: localTarget, replacedBackup: nil)
            let freshCleanupSource = try await client.children(of: nil).first { $0.name == cleanupSource.name }!
            let localCleanup = try await PendingOnlineMove.prepare(client, item: freshCleanupSource, content: cleanupContent,
                local: localRecord, sourceLocation: "source:/move-cleanup.txt", destinationLocation: localTarget.path, root: moveJournal)
            try Data("changed local copy".utf8).write(to: localTarget)
            do { _ = try await PendingOnlineMove.resume(localCleanup, client: client); fatalError("move cleanup accepted changed local destination") } catch {}
            require(fm.fileExists(atPath: remote.appendingPathComponent(cleanupSource.name).path), "changed local target removed source")
            try content.write(to: localTarget)
            do { _ = try await PendingOnlineMove.resume(localCleanup, client: client); fatalError("changed destination metadata accepted") } catch {}
            try PendingOnlineMove.finish(localCleanup, root: moveJournal)
            let freshRecord = FileUndoRecord(source: cleanupSeed, destination: localTarget, replacedBackup: nil)
            let freshLocalCleanup = try await PendingOnlineMove.prepare(client, item: freshCleanupSource, content: cleanupContent,
                local: freshRecord, sourceLocation: "source:/move-cleanup.txt", destinationLocation: localTarget.path, root: moveJournal)
            let localCleanupUndo = try await PendingOnlineMove.resume(freshLocalCleanup, client: client)
            _ = try await PersistentOnlineUndo.undo(localCleanupUndo, client: client)
            require(try Data(contentsOf: remote.appendingPathComponent(cleanupSource.name)) == content, "download cleanup Undo lost source")
            try PendingOnlineMove.finish(freshLocalCleanup, root: moveJournal)
            print("PASS durable online move cleanup reload, wrong account/changed destinations refusal, ambiguous rename reconciliation without replay and cloud/local Undo")
            try await client.upload(cleanupSeed, parent: destination.id)
            var sparseRow = try await client.children(of: destination.id).first { $0.name == cleanupSeed.lastPathComponent }!
            sparseRow.parentReference = nil // Graph children rows may omit it.
            let nestedLocal = local.appendingPathComponent("nested-move-download.txt")
            try content.write(to: nestedLocal)
            let nestedJob = try await PendingOnlineMove.prepare(client, item: sparseRow, content: cleanupContent,
                local: FileUndoRecord(source: cleanupSeed, destination: nestedLocal, replacedBackup: nil),
                sourceLocation: "source:/Ziel/move-cleanup.txt", destinationLocation: nestedLocal.path, root: moveJournal)
            require(nestedJob.source.parent == destination.id, "sparse listing treated nested source as root")
            let nestedMoveUndo = try await PendingOnlineMove.resume(nestedJob, client: client)
            _ = try await PersistentOnlineUndo.undo(nestedMoveUndo, client: client)
            require(try Data(contentsOf: remote.appendingPathComponent("Ziel/move-cleanup.txt")) == content, "nested source restored to wrong parent")
            try PendingOnlineMove.finish(nestedJob, root: moveJournal)
            print("PASS sparse listing source parent resolved from fresh metadata; nested move recovery and Undo retain original folder")
            let localCloudJournal = local.appendingPathComponent("local-cloud-move-journal")
            let localCloudSource = local.appendingPathComponent("local-cloud-restart.txt")
            try content.write(to: localCloudSource)
            try await client.upload(localCloudSource, parent: nil)
            let localCloudTarget = try await PersistentOnlineUndo.uploaded(client, parent: nil, name: localCloudSource.lastPathComponent,
                content: RemoteContent.snapshotAsync(localCloudSource), account: client.accountIdentity())
            let localCloudJob = try await PendingLocalCloudMove.prepare(localCloudSource, uploaded: localCloudTarget,
                destinationLocation: "cloud:/local-cloud-restart.txt", root: localCloudJournal)
            let localCloudReloaded = try PendingLocalCloudMove.pending(root: localCloudJournal).first!
            do { _ = try await PendingLocalCloudMove.resume(localCloudReloaded, client: secondClient); fatalError("local move accepted wrong account") } catch {}
            try Data("changed destination".utf8).write(to: remote.appendingPathComponent(localCloudSource.lastPathComponent))
            do { _ = try await PendingLocalCloudMove.resume(localCloudReloaded, client: client); fatalError("local move accepted changed destination") } catch {}
            require(fm.fileExists(atPath: localCloudSource.path), "changed destination removed local source")
            try content.write(to: remote.appendingPathComponent(localCloudSource.lastPathComponent))
            // Rename completed, then process died before recording History.
            try fm.moveItem(at: localCloudSource, to: localCloudJob.recovery)
            let localCloudUndo = try await PendingLocalCloudMove.resume(localCloudReloaded, client: client)
            _ = try await PendingLocalCloudMove.resume(localCloudReloaded, client: client)
            require(try Data(contentsOf: localCloudJob.recovery) == content, "local move reconciliation lost recovery")
            _ = try await PersistentOnlineUndo.undo(localCloudUndo, client: client)
            require(try Data(contentsOf: localCloudSource) == content, "local move restart Undo lost source")
            try PendingLocalCloudMove.finish(localCloudReloaded, root: localCloudJournal)
            require(try PendingLocalCloudMove.pending(root: localCloudJournal).isEmpty, "local move journal not finished")
            print("PASS durable local-to-cloud move cleanup, destination/account guards, completed rename reconciliation and Undo")
            return localCloudSource
        }
        let localCloudSource = try await testMoveRecovery()

        do {
            let staged = local.appendingPathComponent("keep-both-identical (3).txt")
            let competing = remote.appendingPathComponent(staged.lastPathComponent)
            let journal = local.appendingPathComponent("keep-both-conflict-journal")
            try content.write(to: staged, options: .withoutOverwriting)
            let prepared = try await PendingCloudUpload.prepare(staged, source: staged.path, client: client,
                parent: nil, account: client.accountIdentity(), root: journal)
            try content.write(to: competing, options: .withoutOverwriting)
            let persisted = try PendingCloudUpload.pending(root: journal).first!
            require(persisted.id == prepared.id && persisted.providerFlatPublication == 1, "provider publication format was not persisted")
            let before = requests.count
            for _ in 0..<2 {
                do {
                    _ = try await PendingCloudUpload.resume(persisted, client: client, root: journal)
                    fatalError("provider treated an identical competing file as a completed upload")
                } catch OneDriveFailure.nameConflict {}
            }
            require(requests.dropFirst(before).allSatisfy { $0 == "list" }, "competing file was mutated or adopted")
            require(try Data(contentsOf: competing) == content, "competing file changed")
            var legacy = persisted
            legacy.providerFlatPublication = nil
            let legacyOutcome = try await PendingCloudUpload.resume(legacy, client: client, root: journal)
            require(legacyOutcome == nil, "a legacy ambiguous upload must not gain Undo ownership")
            try PendingCloudUpload.finish(persisted, root: journal)
            try fm.removeItem(at: competing)
            print("PASS direct-cloud queued Keep Both refuses an identical competing upload before writes and preserves legacy recovery")
        }

        func testEarlyMoves() async throws {
        let earlyMoveRoot = local.appendingPathComponent("early-move-journal")
        let earlySource = local.appendingPathComponent("early-move.txt")
        try content.write(to: earlySource)
        let earlyJob = try await PendingCloudUpload.prepare(earlySource, source: earlySource.path, client: client,
            parent: nil, account: client.accountIdentity(), moveOriginal: earlySource,
            moveDestination: "cloud:/early-move.txt", root: earlyMoveRoot)
        failUploads = true
        do { _ = try await PendingCloudUpload.resumeMove(earlyJob, client: client, root: earlyMoveRoot); fatalError("failed move upload succeeded") } catch {}
        failUploads = false
        require(try Data(contentsOf: earlySource) == content, "interrupted upload removed source")
        let earlyReloaded = try PendingCloudUpload.pending(root: earlyMoveRoot).first!
        do { _ = try await PendingCloudUpload.resumeMove(earlyReloaded, client: secondClient, root: earlyMoveRoot); fatalError("early move accepted wrong account") } catch {}
        try Data("changed source".utf8).write(to: earlySource)
        do { _ = try await PendingCloudUpload.resumeMove(earlyReloaded, client: client, root: earlyMoveRoot); fatalError("early move accepted changed source") } catch {}
        try content.write(to: earlySource)
        // Rewriting changes the fingerprint: resume must still refuse it.
        do { _ = try await PendingCloudUpload.resumeMove(earlyReloaded, client: client, root: earlyMoveRoot); fatalError("early move ignored source metadata change") } catch {}
        try PendingCloudUpload.finish(earlyReloaded, root: earlyMoveRoot)
        let freshMove = try await PendingCloudUpload.prepare(earlySource, source: earlySource.path, client: client,
            parent: nil, account: client.accountIdentity(), moveOriginal: earlySource,
            moveDestination: "cloud:/early-move.txt", root: earlyMoveRoot)
        let earlyUndo = try await PendingCloudUpload.resumeMove(freshMove, client: client, root: earlyMoveRoot)
        require(!fm.fileExists(atPath: earlySource.path), "successful move retained visible source")
        _ = try await PendingCloudUpload.resumeMove(freshMove, client: client, root: earlyMoveRoot)
        _ = try await PersistentOnlineUndo.undo(earlyUndo, client: client)
        require(try Data(contentsOf: earlySource) == content, "early move Undo lost original")
        try PendingCloudUpload.finish(freshMove, root: earlyMoveRoot)
        print("PASS early local-cloud move interruption, source/account guards, retention reconciliation and Undo")
        let downMoveRoot = local.appendingPathComponent("early-download-move-journal")
        let downMoveTarget = local.appendingPathComponent("early-download-target")
        try fm.createDirectory(at: downMoveTarget, withIntermediateDirectories: false)
        let downMoveSeed = local.appendingPathComponent("early-download-move.txt")
        try content.write(to: downMoveSeed)
        try await client.upload(downMoveSeed, parent: nil)
        let downMoveItem = try await client.children(of: nil).first { $0.name == downMoveSeed.lastPathComponent }!
        _ = try await PendingCloudDownload.prepare(downMoveItem, client: client, destination: downMoveTarget, move: true, root: downMoveRoot)
        let downMoveJob = try PendingCloudDownload.pending(root: downMoveRoot).first!
        require(downMoveJob.move == true, "download restart lost move intent")
        let downPayload = try await PendingCloudDownload.resume(downMoveJob, client: client, root: downMoveRoot)
        let downPublished = downMoveTarget.appendingPathComponent(downMoveItem.name)
        try fm.copyItem(at: downPayload, to: downPublished)
        let downRecord = FileUndoRecord(source: downPayload, destination: downPublished, replacedBackup: nil)
        let downUndo = try await PendingCloudDownload.completeMove(downMoveJob, client: client, record: downRecord,
            sourceLocation: "cloud:/early-download-move.txt", root: downMoveRoot)
        require(PendingCloudDownload.hasMovePublication(downMoveJob, root: downMoveRoot), "missing durable local publication")
        _ = try await PendingCloudDownload.completeMove(downMoveJob, client: client,
            sourceLocation: "cloud:/early-download-move.txt", root: downMoveRoot)
        _ = try await PersistentOnlineUndo.undo(downUndo, client: client)
        require(try Data(contentsOf: remote.appendingPathComponent(downMoveItem.name)) == content, "download move Undo lost cloud original")
        try PendingCloudDownload.finish(downMoveJob, root: downMoveRoot)
        print("PASS early cloud-local move intent, retained payload, publication recovery and Undo")
        }
        try await testEarlyMoves()
        func testDownloadMoveReplacement() async throws {
            let root = local.appendingPathComponent("replacement-download-journal")
            let target = local.appendingPathComponent("replacement-download-target")
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let seed = local.appendingPathComponent("replacement-download.txt")
            try content.write(to: seed)
            try await client.upload(seed, parent: nil)
            let item = try await client.children(of: nil).first { $0.name == seed.lastPathComponent }!
            let job = try await PendingCloudDownload.prepare(item, client: client, destination: target, move: true, root: root)
            let payload = try await PendingCloudDownload.resume(job, client: client, root: root)
            let published = target.appendingPathComponent(item.name)
            let old = Data("old local destination".utf8)
            try old.write(to: published)
            let backup = try SafeFileOperations.copyReplacing(source: payload, destination: published, replace: true)!
            let record = FileUndoRecord(source: payload, destination: published, replacedBackup: backup)
            var legacyData = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
            legacyData.removeValue(forKey: "backupSnapshot")
            legacyData.removeValue(forKey: "backupVerificationRequired")
            let unverified = try JSONDecoder().decode(FileUndoRecord.self, from: JSONSerialization.data(withJSONObject: legacyData))
            do {
                _ = try await PendingCloudDownload.completeMove(job, client: client, record: unverified, sourceLocation: "cloud:/" + item.name, root: root)
                fatalError("move accepted unverified legacy destination backup")
            } catch {}
            require(fm.fileExists(atPath: remote.appendingPathComponent(item.name).path), "missing backup proof retired cloud source")
            try Data("tampered backup".utf8).write(to: backup)
            do {
                _ = try await PendingCloudDownload.completeMove(job, client: client, record: record, sourceLocation: "cloud:/" + item.name, root: root)
                fatalError("move accepted changed destination backup")
            } catch {}
            require(fm.fileExists(atPath: remote.appendingPathComponent(item.name).path), "invalid backup retired cloud source")
            try old.write(to: backup)
            let undo = try await PendingCloudDownload.completeMove(job, client: client, record: record, sourceLocation: "cloud:/" + item.name, root: root)
            require(!fm.fileExists(atPath: remote.appendingPathComponent(item.name).path), "replacement move left visible source")
            try Data("tampered backup".utf8).write(to: backup)
            do { _ = try await PersistentOnlineUndo.undo(undo, client: client); fatalError("Undo accepted changed backup") } catch {}
            require(!fm.fileExists(atPath: remote.appendingPathComponent(item.name).path), "failed preflight restored cloud source")
            require(try Data(contentsOf: published) == content, "failed Undo displaced current destination")
            try old.write(to: backup)
            _ = try await PersistentOnlineUndo.undo(undo, client: client)
            require(try Data(contentsOf: published) == old, "Undo lost previous local destination")
            require(try Data(contentsOf: remote.appendingPathComponent(item.name)) == content, "Undo lost cloud original")
            try PendingCloudDownload.finish(job, root: root)
            print("PASS cloud-local replacement move, recovery-backup preflight, source retention and full Undo")
        }
        try await testDownloadMoveReplacement()
        func testSameProviderReplacementMove() async throws {
            let label = "same-provider-replace"
            try await client.createFolder(label, parent: nil)
            let parent = try await client.children(of: nil).first { $0.name == label }!
            let staging = local.appendingPathComponent("same-provider-stage")
            let seed = staging.appendingPathComponent("Clash")
            try fm.createDirectory(at: seed.appendingPathComponent("Empty"), withIntermediateDirectories: true)
            try content.write(to: seed.appendingPathComponent("new.txt"))
            try await client.uploadTree(seed, parent: nil)
            let item = try await client.children(of: nil).first { $0.name == "Clash" }!
            let oldStage = local.appendingPathComponent("same-provider-old/Clash")
            try fm.createDirectory(at: oldStage, withIntermediateDirectories: true)
            let old = Data("old folder content".utf8)
            try old.write(to: oldStage.appendingPathComponent("old.txt"))
            try await client.uploadTree(oldStage, parent: parent.id)
            let existing = try await client.children(of: parent.id).first { $0.name == "Clash" }!
            let root = local.appendingPathComponent("same-provider-replace-journal")
            let writesBeforeMove = googleDirectoryWrites
            let job = try await PendingCrossCloudMove.prepare(item, source: client, target: client, parent: parent.id,
                name: item.name, sourceLocation: "cloud:/Clash", destinationLocation: "cloud:/" + label + "/Clash", replacing: existing, root: root)
            let undo = try await PendingCrossCloudMove.resume(job, source: client, target: client, root: root)
            require(!fm.fileExists(atPath: remote.appendingPathComponent("Clash").path), "same-provider replacement left visible source")
            require(try RemoteContent.snapshot(remote.appendingPathComponent(label + "/Clash")) == RemoteContent.snapshot(seed), "folder replacement merged or lost empty directory")
            guard undo.current.providerID == item.providerID,
                  let displaced = undo.googleDisplacedDirectory?.first?.current,
                  displaced.providerID == existing.providerID, let path = displaced.path else {
                fatalError("Same-provider replacement did not retain both original Google object IDs")
            }
            require(googleDirectoryWrites == writesBeforeMove + 2, "Folder replacement sent an unexpected mutation")
            let backup = remote.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            try Data("tampered".utf8).write(to: backup.appendingPathComponent("old.txt"))
            do { _ = try await PersistentOnlineUndo.undo(undo, client: client, sourceClient: client); fatalError("cross Undo accepted modified old target") } catch {}
            require(!fm.fileExists(atPath: remote.appendingPathComponent("Clash").path), "preflight failure restored source prematurely")
            try old.write(to: backup.appendingPathComponent("old.txt"))
            _ = try await PersistentOnlineUndo.undo(undo, client: client, sourceClient: client)
            require(try RemoteContent.snapshot(remote.appendingPathComponent("Clash")) == RemoteContent.snapshot(seed), "same-provider Undo lost source folder")
            require(try RemoteContent.snapshot(remote.appendingPathComponent(label + "/Clash")) == RemoteContent.snapshot(oldStage), "same-provider Undo lost previous target")
            let writes = googleDirectoryWrites
            require(writes == writesBeforeMove + 4, "Undo did not restore both Google directories exactly once")
            _ = try await PersistentOnlineUndo.undo(undo, client: client, sourceClient: client)
            require(googleDirectoryWrites == writes, "same-provider completed Undo replayed writes")
            try PendingCrossCloudMove.finish(job, root: root)
            print("PASS same-provider folder replacement move, no merging, empty folder, tampered recovery refusal and two-sided Undo")
        }
        try await testSameProviderReplacementMove()
        func testCrossMoveRecovery() async throws {
            let journal = local.appendingPathComponent("cross-early-journal")
            let seed = local.appendingPathComponent("cross-early.txt")
            try content.write(to: seed)
            try await client.upload(seed, parent: nil)
            let item = try await client.children(of: nil).first { $0.name == seed.lastPathComponent }!
            let job = try await PendingCrossCloudMove.prepare(item, source: client, target: secondClient,
                parent: nil, name: "cross-renamed.txt", sourceLocation: "source:/cross-early.txt",
                destinationLocation: "target:/cross-renamed.txt", root: journal)
            require(!fm.fileExists(atPath: secondRemote.appendingPathComponent(job.name).path), "intent uploaded before resume")
            failUploads = true
            do { _ = try await PendingCrossCloudMove.resume(job, source: client, target: secondClient, root: journal); fatalError("cross move ignored upload failure") } catch {}
            failUploads = false
            require(try Data(contentsOf: remote.appendingPathComponent(item.name)) == content, "failed cross move removed source")
            let reloaded = try PendingCrossCloudMove.pending(root: journal).first!
            do { _ = try await PendingCrossCloudMove.resume(reloaded, source: secondClient, target: client, root: journal); fatalError("cross move accepted wrong accounts") } catch {}
            try Data("changed".utf8).write(to: remote.appendingPathComponent(item.name))
            do { _ = try await PendingCrossCloudMove.resume(reloaded, source: client, target: secondClient, root: journal); fatalError("cross move ignored changed source") } catch {}
            try content.write(to: remote.appendingPathComponent(item.name))
            let writesBeforePublication = requests.filter { $0 == "copy" }.count
            let undo = try await PendingCrossCloudMove.resume(reloaded, source: client, target: secondClient, root: journal)
            require(requests.filter { $0 == "copy" }.count == writesBeforePublication + 1,
                "Owned destination publication must not copy a backup; the source backup remains required")
            require(!fm.fileExists(atPath: remote.appendingPathComponent(item.name).path), "cross move left visible source")
            require(try Data(contentsOf: secondRemote.appendingPathComponent(job.name)) == content, "cross move changed bytes")
            // New provider objects have new session-local item IDs.
            let newSource = CloudFileClient(profile, transport: transport)
            let newTarget = CloudFileClient(secondProfile, transport: transport)
            _ = try await PendingCrossCloudMove.resume(reloaded, source: newSource, target: newTarget, root: journal)
            _ = try await PersistentOnlineUndo.undo(undo, client: secondClient, sourceClient: client)
            require(try Data(contentsOf: remote.appendingPathComponent(item.name)) == content, "cross move Undo lost source")
            try PendingCrossCloudMove.finish(reloaded, root: journal)
            require(try PendingCrossCloudMove.pending(root: journal).isEmpty, "cross move checkpoint not finished")
            print("PASS early cross-cloud failure, durable staging, account/source guards, new-session reconciliation and Undo")
            let nonceSeed = remote.appendingPathComponent("cross-nonce.txt")
            try content.write(to: nonceSeed)
            let nonceItem = try await client.children(of: nil).first { $0.name == nonceSeed.lastPathComponent }!
            let nonceJob = try await PendingCrossCloudMove.prepare(nonceItem, source: client, target: secondClient,
                parent: nil, name: "cross-nonce-final.txt", sourceLocation: "source:/cross-nonce.txt",
                destinationLocation: "target:/cross-nonce-final.txt", root: journal)
            failAfterUpload = true
            do { _ = try await PendingCrossCloudMove.resume(nonceJob, source: client, target: secondClient, root: journal); fatalError("lost upload response reported success") } catch {}
            failAfterUpload = false
            require(try Data(contentsOf: nonceSeed) == content, "lost upload response changed source")
            require(fm.fileExists(atPath: secondRemote.appendingPathComponent(nonceJob.privateUploadName!).path), "missing private upload")
            // Same bytes at the final path still do not authorize overwriting.
            let occupied = secondRemote.appendingPathComponent(nonceJob.name)
            try content.write(to: occupied)
            do { _ = try await PendingCrossCloudMove.resume(nonceJob, source: client, target: secondClient, root: journal); fatalError("foreign equal-content final adopted") } catch {}
            try fm.removeItem(at: occupied)
            failAfterRename = true
            do { _ = try await PendingCrossCloudMove.resume(nonceJob, source: client, target: secondClient, root: journal); fatalError("lost rename response reported success") } catch {}
            failAfterRename = false
            require(try Data(contentsOf: nonceSeed) == content, "lost rename response changed source")
            let restoredSource = CloudFileClient(profile, transport: transport)
            let restoredTarget = CloudFileClient(secondProfile, transport: transport)
            let nonceUndo = try await PendingCrossCloudMove.resume(nonceJob, source: restoredSource, target: restoredTarget, root: journal)
            require(try Data(contentsOf: occupied) == content, "nonce publication changed bytes")
            _ = try await PersistentOnlineUndo.undo(nonceUndo, client: restoredTarget, sourceClient: restoredSource)
            require(try Data(contentsOf: nonceSeed) == content, "nonce move Undo lost source")
            try PendingCrossCloudMove.finish(nonceJob, root: journal)
            print("PASS cross-cloud lost upload and rename responses, private ownership, foreign final collision, server-identity recovery and Undo")

            let swapSource = remote.appendingPathComponent("cross-swap-source.txt")
            let swapTarget = secondRemote.appendingPathComponent("cross-swap-final.txt")
            let ownedTarget = secondRemote.appendingPathComponent("cross-swap-original.txt")
            try content.write(to: swapSource)
            let swapItem = try await client.children(of: nil).first { $0.name == swapSource.lastPathComponent }!
            let swapJob = try await PendingCrossCloudMove.prepare(swapItem, source: client, target: secondClient,
                parent: nil, name: swapTarget.lastPathComponent, sourceLocation: "source:/cross-swap-source.txt",
                destinationLocation: "target:/cross-swap-final.txt", root: journal)
            replaceAcknowledgedCrossTarget = true
            do {
                _ = try await PendingCrossCloudMove.resume(swapJob, source: client, target: secondClient, root: journal)
                fatalError("Cross move adopted an equal-byte substitute after acknowledged publication")
            } catch {}
            replaceAcknowledgedCrossTarget = false
            require(try Data(contentsOf: swapSource) == content && Data(contentsOf: swapTarget) == content &&
                Data(contentsOf: ownedTarget) == content, "Publication refusal lost source or either target object")
            let reloadedSwap = try PendingCrossCloudMove.pending(root: journal).first!
            let reopenSource = CloudFileClient(profile, transport: transport)
            let reopenTarget = CloudFileClient(secondProfile, transport: transport)
            let beforeRetry = requests.count
            do {
                _ = try await PendingCrossCloudMove.resume(reloadedSwap, source: reopenSource, target: reopenTarget, root: journal)
                fatalError("Cold cross move accepted the foreign substitute")
            } catch {}
            require(!requests.dropFirst(beforeRetry).contains { ["rename", "upload", "deletefile", "rmdir"].contains($0) },
                    "Cold refusal issued provider writes")
            // Restore only the controlled fixture, then reconcile the original job.
            try fm.moveItem(at: swapTarget, to: secondRemote.appendingPathComponent("cross-swap-foreign.txt"))
            try fm.moveItem(at: ownedTarget, to: swapTarget)
            let swapUndo = try await PendingCrossCloudMove.resume(reloadedSwap, source: reopenSource, target: reopenTarget, root: journal)
            _ = try await PersistentOnlineUndo.undo(swapUndo, client: reopenTarget, sourceClient: reopenSource)
            require(try Data(contentsOf: swapSource) == content && !fm.fileExists(atPath: swapTarget.path),
                    "Recovered cross move Undo did not restore the original state")
            try PendingCrossCloudMove.finish(reloadedSwap, root: journal)
            print("PASS acknowledged cross-cloud publication rejects same-byte target substitution, including cold retry, and safely recovers original job")

            let privateSource = remote.appendingPathComponent("cross-private-source.txt")
            let privateOriginal = secondRemote.appendingPathComponent("cross-private-original.txt")
            try content.write(to: privateSource)
            let privateItem = try await client.children(of: nil).first { $0.name == privateSource.lastPathComponent }!
            let privateJob = try await PendingCrossCloudMove.prepare(privateItem, source: client, target: secondClient,
                parent: nil, name: "cross-private-final.txt", sourceLocation: "source:/cross-private-source.txt",
                destinationLocation: "target:/cross-private-final.txt", root: journal)
            let privateRoot = journal.appendingPathComponent(privateJob.id.uuidString).appendingPathComponent("upload")
            let privateName = privateJob.privateUploadName!
            let privateStaged = secondRemote.appendingPathComponent(privateName)
            let privateFinal = secondRemote.appendingPathComponent(privateJob.name)
            substitutePrivateUpload = (privateRoot, privateName, privateOriginal)
            do {
                _ = try await PendingCrossCloudMove.resume(privateJob, source: client, target: secondClient, root: journal)
                fatalError("Cross move adopted a same-byte private upload substitute")
            } catch {}
            require(try substitutePrivateUpload == nil && !fm.fileExists(atPath: privateFinal.path) &&
                Data(contentsOf: privateSource) == content && Data(contentsOf: privateStaged) == content &&
                Data(contentsOf: privateOriginal) == content, "Private upload substitution was not safely refused")
            try fm.moveItem(at: privateStaged, to: secondRemote.appendingPathComponent("cross-private-foreign.txt"))
            try fm.moveItem(at: privateOriginal, to: privateStaged)
            let privateUndo = try await PendingCrossCloudMove.resume(privateJob, source: reopenSource, target: reopenTarget, root: journal)
            _ = try await PersistentOnlineUndo.undo(privateUndo, client: reopenTarget, sourceClient: reopenSource)
            require(try Data(contentsOf: privateSource) == content && !fm.fileExists(atPath: privateFinal.path),
                    "Private upload recovery lost source or left a visible target")
            try PendingCrossCloudMove.finish(privateJob, root: journal)
            print("PASS cross-cloud publication uses the owned private upload receipt, refuses equal-byte substitution, and resumes")
        }
        try await testCrossMoveRecovery()
        func testUploadRecovery() async throws {
            let generatedRoot = local.appendingPathComponent("generated-upload-journal")
            for action in ["zip", "extract_archive", "duplicate"] {
                let generated = local.appendingPathComponent("generated-" + action + ".txt")
                try content.write(to: generated)
                let generatedJob = try await PendingCloudUpload.prepare(generated, source: "cloud:/synthetic-source",
                    client: client, parent: nil, account: client.accountIdentity(), actionKey: action, root: generatedRoot)
                failUploads = true
                do { _ = try await PendingCloudUpload.resume(generatedJob, client: client, root: generatedRoot); fatalError("generated upload failure reported success") } catch {}
                failUploads = false
                try fm.removeItem(at: generated)
                let reloaded = try PendingCloudUpload.pending(root: generatedRoot).first!
                require(reloaded.actionKey == action, "recovered generated operation lost History action")
                let generatedUndo = try await PendingCloudUpload.resume(reloaded, client: client, root: generatedRoot)
                require(try Data(contentsOf: remote.appendingPathComponent(generated.lastPathComponent)) == content, "generated result lost after staging cleanup")
                require(generatedUndo != nil, "resumed generated upload lost Undo")
                try PendingCloudUpload.finish(reloaded, root: generatedRoot)
            }
            do {
                _ = try await PendingCloudUpload.prepare(localCloudSource, source: "synthetic", client: client,
                    parent: nil, account: client.accountIdentity(), actionKey: "unsupported", root: generatedRoot)
                fatalError("unsupported journal action accepted")
            } catch {}
            print("PASS generated ZIP/extraction/duplicate results survive upload failure and staging removal with correct persisted action and Undo")
            let recoveryRoot = local.appendingPathComponent("upload-journal")
            let recoveryFile = local.appendingPathComponent("restart-proof.txt")
            try content.write(to: recoveryFile)
            let recoveryJob = try await PendingCloudUpload.prepare(recoveryFile, source: recoveryFile.path, client: client,
                parent: nil, account: client.accountIdentity(), root: recoveryRoot)
            let reloadedJob = try PendingCloudUpload.pending(root: recoveryRoot).first!
            require(reloadedJob.id == recoveryJob.id, "upload checkpoint did not survive reload")
            try fm.removeItem(at: recoveryFile)
            do { _ = try await PendingCloudUpload.resume(reloadedJob, client: secondClient, root: recoveryRoot); fatalError("recovery accepted another account") } catch {}
            let resumedUndo = try await PendingCloudUpload.resume(reloadedJob, client: client, root: recoveryRoot)
            require(resumedUndo != nil, "fresh recovered upload lost Undo")
            require(try Data(contentsOf: remote.appendingPathComponent(reloadedJob.name)) == content, "resumed upload differs")
            let reconciled = try await PendingCloudUpload.resume(reloadedJob, client: client, root: recoveryRoot)
            require(reconciled == resumedUndo, "verified completion receipt lost Undo after reload")
            let receiptURL = PendingCloudUpload.folder(reloadedJob, root: recoveryRoot).appendingPathComponent("receipt.json")
            let receipt = try Data(contentsOf: receiptURL)
            try Data("invalid receipt".utf8).write(to: receiptURL)
            do { _ = try await PendingCloudUpload.resume(reloadedJob, client: client, root: recoveryRoot); fatalError("corrupt receipt accepted") } catch {}
            try receipt.write(to: receiptURL)
            try Data("other bytes".utf8).write(to: remote.appendingPathComponent(reloadedJob.name))
            do { _ = try await PendingCloudUpload.resume(reloadedJob, client: client, root: recoveryRoot); fatalError("resume overwrote conflict") } catch {}
            require(try Data(contentsOf: remote.appendingPathComponent(reloadedJob.name)) == Data("other bytes".utf8), "conflicting target changed")
            try content.write(to: remote.appendingPathComponent(reloadedJob.name))
            try fm.removeItem(at: receiptURL)
            let publicationURL = PendingCloudUpload.folder(reloadedJob, root: recoveryRoot)
                .appendingPathComponent("provider-file-publication-v1.json")
            let publication = try Data(contentsOf: publicationURL)
            try Data("invalid publication".utf8).write(to: publicationURL)
            do { _ = try await PendingCloudUpload.resume(reloadedJob, client: client, root: recoveryRoot); fatalError("corrupt publication proof accepted") } catch {}
            try publication.write(to: publicationURL)
            let recoveredPublication = try await PendingCloudUpload.resume(reloadedJob, client: client, root: recoveryRoot)
            require(recoveredPublication == resumedUndo, "durable publication proof did not recover owned upload Undo")
            try fm.removeItem(at: receiptURL)
            let publishedFile = remote.appendingPathComponent(reloadedJob.name)
            let heldPublication = remote.appendingPathComponent("held-owned-publication.txt")
            try fm.moveItem(at: publishedFile, to: heldPublication)
            try content.write(to: publishedFile)
            do { _ = try await PendingCloudUpload.resume(reloadedJob, client: client, root: recoveryRoot); fatalError("publication proof adopted same-byte foreign file") } catch {}
            require(!fm.fileExists(atPath: receiptURL.path), "foreign publication received a completion receipt")
            require(try Data(contentsOf: publishedFile) == content && Data(contentsOf: heldPublication) == content,
                    "uncertain publication changed owned or foreign bytes")
            try fm.removeItem(at: publishedFile)
            try fm.moveItem(at: heldPublication, to: publishedFile)
            require(try await PendingCloudUpload.resume(reloadedJob, client: client, root: recoveryRoot) == resumedUndo,
                    "restoring owned publication did not recover Undo")
            try fm.removeItem(at: receiptURL)
            try fm.removeItem(at: publicationURL)
            do {
                _ = try await PendingCloudUpload.resume(reloadedJob, client: client, root: recoveryRoot)
                fatalError("current upload completed without receipt or publication proof")
            } catch OneDriveFailure.nameConflict {}
            require(try Data(contentsOf: publishedFile) == content, "proof-loss refusal changed the published file")
            try PendingCloudUpload.finish(reloadedJob, root: recoveryRoot)
            require(try PendingCloudUpload.pending(root: recoveryRoot).isEmpty, "completed upload journal retained")
            print("PASS durable upload journal reload, source-independent resume, wrong account, collision and missing proof refusal")
            let privateRecoveryFile = local.appendingPathComponent("private-publication.txt")
            try content.write(to: privateRecoveryFile)
            let privateJob = try await PendingCloudUpload.prepare(privateRecoveryFile, source: privateRecoveryFile.path,
                client: client, parent: nil, account: client.accountIdentity(), root: recoveryRoot)
            failBeforeUploadPublication = true
            do { _ = try await PendingCloudUpload.resume(privateJob, client: client, root: recoveryRoot); fatalError("unpublished upload reported success") } catch {}
            failBeforeUploadPublication = false
            let privateNames = try fm.contentsOfDirectory(atPath: remote.path).sorted()
            require(!privateNames.contains(privateJob.name), "failed publication created final path")
            let independentPublicationClient = CloudFileClient(profile, transport: transport)
            let privateUndo = try await PendingCloudUpload.resume(privateJob, client: independentPublicationClient, root: recoveryRoot)
            require(privateUndo != nil, "private owned publication did not recover Undo")
            let finalNames = try fm.contentsOfDirectory(atPath: remote.path).sorted()
            let privateOnly = Set(privateNames).subtracting(finalNames)
            require(privateOnly.count == 1 && privateOnly.first!.hasPrefix(".opencommander-"), "recovery lost an unrelated object")
            require(Set(finalNames).subtracting(privateNames) == [privateJob.name], "recovery created redundant provider backups")
            require(try Data(contentsOf: remote.appendingPathComponent(privateJob.name)) == content, "private publication recovery changed bytes")
            try PendingCloudUpload.finish(privateJob, root: recoveryRoot)
            print("PASS private provider publication resumes with original owned ID and bytes, without redundant recovery copies")
            let interruptedFile = local.appendingPathComponent("interrupted-private-verification.txt")
            try content.write(to: interruptedFile)
            let interrupted = try await PendingCloudUpload.prepare(interruptedFile, source: interruptedFile.path,
                client: client, parent: nil, account: client.accountIdentity(), root: recoveryRoot)
            let priorNames = Set(try fm.contentsOfDirectory(atPath: remote.path))
            interruptPrivateUploadVerification = true
            do {
                _ = try await PendingCloudUpload.resume(interrupted, client: client, root: recoveryRoot)
                fatalError("interrupted verification published the upload")
            } catch is CancellationError {}
            interruptPrivateUploadVerification = false
            let stoppedNames = Set(try fm.contentsOfDirectory(atPath: remote.path))
            let privateNamesAfterInterruption = stoppedNames.subtracting(priorNames)
            require(privateNamesAfterInterruption.count == 1 && !stoppedNames.contains(interrupted.name),
                    "interrupted verification did not retain exactly one private file")
            let retainedPrivate = remote.appendingPathComponent(privateNamesAfterInterruption.first!)
            let retainedIdentity = try fm.attributesOfItem(atPath: retainedPrivate.path)[.systemFileNumber] as? NSNumber
            require(retainedIdentity != nil, "fixture provider identity unavailable")
            let journal = PendingCloudUpload.folder(interrupted, root: recoveryRoot)
            require(fm.fileExists(atPath: journal.appendingPathComponent("provider-file-publication-v1.json").path),
                    "acknowledged upload identity was not saved before the first verification download")
            let independent = CloudFileClient(profile, transport: transport)
            let uploadCount = requests.filter { $0 == "upload" }.count
            let resumed = try PendingCloudUpload.pending(root: recoveryRoot).first { $0.id == interrupted.id }!
            let restoredUndo = try await PendingCloudUpload.resume(resumed, client: independent, root: recoveryRoot)
            let final = remote.appendingPathComponent(interrupted.name)
            let finalIdentity = try fm.attributesOfItem(atPath: final.path)[.systemFileNumber] as? NSNumber
            let finalBytes = try Data(contentsOf: final)
            require(restoredUndo != nil && requests.filter { $0 == "upload" }.count == uploadCount &&
                    finalIdentity == retainedIdentity && finalBytes == content &&
                    !fm.fileExists(atPath: retainedPrivate.path),
                    "resume did not verify and publish the same provider object")
            try PendingCloudUpload.finish(interrupted, root: recoveryRoot)
            print("PASS interrupted private upload verification reopens the same provider ID without retransmission")
            let recoveryTree = local.appendingPathComponent("restart-tree")
            try fm.createDirectory(at: recoveryTree.appendingPathComponent("nested"), withIntermediateDirectories: true)
            try content.write(to: recoveryTree.appendingPathComponent("done.txt"))
            try content.write(to: recoveryTree.appendingPathComponent("nested/pending.txt"))
            let treeJob = try await PendingCloudUpload.prepare(recoveryTree, source: recoveryTree.path, client: client,
                parent: nil, account: client.accountIdentity(), root: recoveryRoot)
            try await client.createFolder(treeJob.name, parent: nil)
            let partialTree = try await client.children(of: nil).first { $0.name == treeJob.name }!
            try await client.uploadTree(recoveryTree.appendingPathComponent("done.txt"), parent: partialTree.id)
            _ = try await PendingCloudUpload.resume(PendingCloudUpload.pending(root: recoveryRoot).first!, client: client, root: recoveryRoot)
            require(try await CommanderOnlineTools.contentSnapshot(client, item: partialTree) == treeJob.content, "partial folder did not resume")
            let nestedPlaceholder = remote.appendingPathComponent("restart-tree/nested/pending.txt")
            try Data("incomplete upload".utf8).write(to: nestedPlaceholder)
            do { _ = try await PendingCloudUpload.resume(treeJob, client: client, root: recoveryRoot); fatalError("foreign nested conflict overwritten") } catch {}
            require(try Data(contentsOf: nestedPlaceholder) == Data("incomplete upload".utf8), "foreign conflict bytes changed")
            var sessionResumes = 0
            let sessionClient = RecoverableSessionClient(client) { staged, parent in
                let nested = try await client.children(of: partialTree.id).first { $0.name == "nested" }!
                guard staged.lastPathComponent == "pending.txt", parent == nested.id else { return false }
                sessionResumes += 1
                try Data(contentsOf: staged).write(to: nestedPlaceholder)
                return true
            }
            let extra = remote.appendingPathComponent("restart-tree/foreign.txt")
            try Data("foreign".utf8).write(to: extra)
            do { _ = try await PendingCloudUpload.resume(treeJob, client: sessionClient, root: recoveryRoot); fatalError("extra foreign path accepted") } catch {}
            require(sessionResumes == 0, "mutated before foreign path preflight")
            try fm.removeItem(at: extra)
            let nestedUndo = try await PendingCloudUpload.resume(treeJob, client: sessionClient, root: recoveryRoot)
            require(sessionResumes == 1 && nestedUndo == nil, "nested session did not reconcile safely")
            require(try await CommanderOnlineTools.contentSnapshot(client, item: partialTree) == treeJob.content, "nested resumed bytes differ")
            try PendingCloudUpload.finish(treeJob, root: recoveryRoot)
            print("PASS partially published cloud folder resumes missing descendants without replacing completed files")
            print("PASS nested upload placeholder resumes only its saved session; foreign conflicts and extra paths preserve bytes")
        }
        try await testUploadRecovery()

        func testReplacementAndHistory() async throws {
            let replacementRoot = local.appendingPathComponent("replacement-journal")
            let replacementSource = local.appendingPathComponent("restart-replace.txt")
            let oldReplacementBytes = Data("old replacement bytes".utf8)
            try oldReplacementBytes.write(to: replacementSource)
            try await client.upload(replacementSource, parent: nil)
            let replacementOriginal = try await client.children(of: nil).first { $0.name == replacementSource.lastPathComponent }!
            try content.write(to: replacementSource)
            let replacementJob = try await PendingCloudReplacement.prepare(replacementSource, sourceLocation: replacementSource.path,
                existing: replacementOriginal, client: client, parent: nil, root: replacementRoot)
            let replacementReloaded = try PendingCloudReplacement.pending(root: replacementRoot).first!
            require(replacementReloaded.id == replacementJob.id, "replacement intent lost on reload")
            let unpublished = replacementRoot.appendingPathComponent(".preparing-" + UUID().uuidString)
            try fm.createDirectory(at: unpublished, withIntermediateDirectories: false)
            try Data("incomplete private preparation".utf8).write(to: unpublished.appendingPathComponent("job.json"))
            require(try PendingCloudReplacement.pending(root: replacementRoot).count == 1, "unpublished preparation blocked valid recovery")
            do { _ = try await PendingCloudReplacement.resume(replacementReloaded, client: secondClient, root: replacementRoot); fatalError("replacement accepted another account") } catch {}
            try fm.removeItem(at: replacementSource)
            // Simulate process loss after displacement but before upload publication.
            try await client.move(replacementOriginal, parent: nil, name: replacementJob.recoveryName)
            failUploads = true
            do { _ = try await PendingCloudReplacement.resume(replacementReloaded, client: client, root: replacementRoot); fatalError("failed replacement upload succeeded") } catch {}
            require(try Data(contentsOf: remote.appendingPathComponent(replacementJob.recoveryName)) == oldReplacementBytes, "interrupted replacement lost old bytes")
            failUploads = false
            let unexpectedReplacement = remote.appendingPathComponent("restart-replace.txt")
            try Data("foreign destination".utf8).write(to: unexpectedReplacement)
            do { _ = try await PendingCloudReplacement.resume(replacementReloaded, client: client, root: replacementRoot); fatalError("replacement overwrote unexpected destination") } catch {}
            require(try Data(contentsOf: unexpectedReplacement) == Data("foreign destination".utf8), "replacement changed foreign destination")
            try fm.removeItem(at: unexpectedReplacement)
            let replacementResult = try await PendingCloudReplacement.resume(replacementReloaded, client: client, root: replacementRoot)
            require(try Data(contentsOf: remote.appendingPathComponent("restart-replace.txt")) == content, "replacement restart lost new bytes")
            // A second restart after remote completion must reconcile, not upload again.
            let uploadsBeforeReconcile = requests.filter { $0 == "upload" }.count
            _ = try await PendingCloudReplacement.resume(replacementReloaded, client: client, root: replacementRoot)
            require(requests.filter { $0 == "upload" }.count == uploadsBeforeReconcile, "completed replacement replayed upload")
            let replacementUndo = try await PersistentOnlineUndo.replacement(client, record: replacementResult, account: client.accountIdentity())
            try PendingCloudReplacement.finish(replacementReloaded, root: replacementRoot)
            _ = try await PersistentOnlineUndo.undo(replacementUndo, client: client)
            require(try Data(contentsOf: remote.appendingPathComponent("restart-replace.txt")) == oldReplacementBytes, "recovered replacement Undo lost original")
            require(try PendingCloudReplacement.pending(root: replacementRoot).isEmpty, "finished replacement retained checkpoint")
            print("PASS durable replacement resumes after displacement and upload failure without source, reconciles completion without replay and preserves Undo")
            let aliasSource = local.appendingPathComponent("AliasSource.txt"), aliasTarget = local.appendingPathComponent("AliasTarget.txt")
            try content.write(to: aliasSource); try content.write(to: aliasTarget)
            try await client.upload(aliasSource, parent: nil); try await client.upload(aliasTarget, parent: nil)
            let aliasListing = try await client.children(of: nil)
            let aliasItem = aliasListing.first { $0.name == aliasSource.lastPathComponent }!
            let oldAlias = aliasListing.first { $0.name == aliasTarget.lastPathComponent }!
            try fm.removeItem(at: remote.appendingPathComponent(aliasTarget.lastPathComponent))
            try await client.move(aliasItem, parent: nil, name: aliasTarget.lastPathComponent)
            for reference in [aliasItem.id, oldAlias.id] {
                let resolved = try await client.metadata(reference)
                require(resolved.id == reference && resolved.name == aliasTarget.lastPathComponent, "logical path alias lost after external deletion and move")
            }
            print("PASS remote logical aliases resolve deterministically after external deletion and name reuse")
            let oldContent = Data("old replacement content".utf8), newContent = Data("new replacement content".utf8)
            let remoteReplacement = remote.appendingPathComponent("Replace.txt"), localReplacement = local.appendingPathComponent("Replace.txt")
            try oldContent.write(to: remoteReplacement); try newContent.write(to: localReplacement)
            let old = try await client.children(of: nil).first { $0.name == "Replace.txt" }!
            let replacement = try await CommanderOnlineTools.replace(client, existing: old, with: localReplacement, parent: nil)
            require(try Data(contentsOf: remoteReplacement) == newContent, "replacement data differs")
            require(try Data(contentsOf: remote.appendingPathComponent(replacement.previous.name)) == oldContent, "previous content not retained")
            let account = try await client.accountIdentity()
            let persistedUndo = try PersistentOnlineUndo.replacement(client, record: replacement, account: account)
            let retainedNewName = try await PersistentOnlineUndo.undo(persistedUndo, client: client)
            let retainedNew = try await client.children(of: nil).first { $0.name == retainedNewName! }!
            require(try Data(contentsOf: remoteReplacement) == oldContent, "Undo did not restore previous data")
            require(try Data(contentsOf: remote.appendingPathComponent(retainedNew.name)) == newContent, "Undo discarded replacement data")
            print("PASS verified online replacement retains old content; Undo restores it and keeps new content recoverable")
            let undoLocal = local.appendingPathComponent("PersistentUndo.txt")
            try Data("persistent online undo".utf8).write(to: undoLocal)
            try await client.uploadTree(undoLocal, parent: nil)
            let undoItem = try await client.children(of: nil).first { $0.name == undoLocal.lastPathComponent }!
            let undoContent = try await CommanderOnlineTools.contentSnapshot(client, item: undoItem)
            try await client.rename(undoItem, to: "PersistentUndo-Renamed.txt")
            let renamedUndoItem = try await client.metadata(undoItem.id)
            let relocation = try PersistentOnlineUndo.relocation(client, current: renamedUndoItem, content: undoContent,
                parent: nil, parentPath: nil, name: undoLocal.lastPathComponent, account: account)
            _ = try await PersistentOnlineUndo.undo(relocation, client: client)
            require(try await client.children(of: nil).contains { $0.name == undoLocal.lastPathComponent },
                "persistent relocation Undo did not restore the original name")
            let removal = try await PersistentOnlineUndo.uploaded(client, parent: nil, name: undoLocal.lastPathComponent,
                content: undoContent, account: account)
            let mismatchedAccount = CloudUndoPayload(endpoint: removal.endpoint, account: "another-account", kind: removal.kind,
                current: removal.current, previous: removal.previous, originalName: removal.originalName,
                originalParent: removal.originalParent, originalParentPath: removal.originalParentPath)
            let writesBeforeAccountRefusal = requests.count
            do { _ = try await PersistentOnlineUndo.undo(mismatchedAccount, client: client); fatalError("Undo crossed account boundary") } catch {}
            require(requests.count == writesBeforeAccountRefusal, "wrong-account Undo issued a cloud request")
            _ = try await PersistentOnlineUndo.undo(removal, client: client)
            require(!(try await client.children(of: nil)).contains { $0.name == undoLocal.lastPathComponent },
                "persistent upload Undo left the new item in its original location")
            print("PASS persistent online rename/remove Undo, reference round-trip and account mismatch refusal")
            try await client.createFolder("Created Empty Folder", parent: nil)
            let createdFolderUndo = try await PersistentOnlineUndo.uploaded(client, parent: nil, name: "Created Empty Folder",
                content: ["": "directory"], account: account)
            let restoredFolderUndo = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(createdFolderUndo))
            _ = try await PersistentOnlineUndo.undo(restoredFolderUndo, client: client)
            require(!(try await client.children(of: nil)).contains { $0.name == "Created Empty Folder" }, "created empty folder Undo failed after serialization")
            try await client.createFolder("Created Changed Folder", parent: nil)
            let changedFolderUndo = try await PersistentOnlineUndo.uploaded(client, parent: nil, name: "Created Changed Folder",
                content: ["": "directory"], account: account)
            let laterChild = remote.appendingPathComponent("Created Changed Folder/Later.txt")
            try Data("Added after folder creation".utf8).write(to: laterChild)
            do { _ = try await PersistentOnlineUndo.undo(changedFolderUndo, client: client); fatalError("created cloud folder Undo removed later content") } catch {}
            require(try Data(contentsOf: laterChild) == Data("Added after folder creation".utf8), "later cloud folder contents changed")
            print("PASS created cloud folder Undo survives serialization; later child additions refuse removal and retain bytes")
            failUploads = true
            let beforeFailure = try await client.children(of: nil).first { $0.name == "Replace.txt" }!
            do { _ = try await CommanderOnlineTools.replace(client, existing: beforeFailure, with: localReplacement, parent: nil); fatalError("failed upload reported success") } catch {}
            failUploads = false
            require(try Data(contentsOf: remoteReplacement) == oldContent, "failed replacement did not restore previous target")
            require(try Data(contentsOf: localReplacement) == newContent, "failed replacement changed source")
            print("PASS failed replacement upload restores verified old target and leaves source intact")
            let beforeChanged = try await client.children(of: nil).first { $0.name == "Replace.txt" }!
            let changedRecord = try await CommanderOnlineTools.replace(client, existing: beforeChanged, with: localReplacement, parent: nil)
            try content.write(to: remoteReplacement)
            let writesBeforeUndo = requests.count
            do { _ = try await CommanderOnlineTools.undoReplacement(client, record: changedRecord); fatalError("changed target Undo accepted") } catch {}
            require(!requests.dropFirst(writesBeforeUndo).contains { ["rename", "copy", "upload"].contains($0) }, "changed Undo mutated content")
            require(try Data(contentsOf: remoteReplacement) == content, "changed content lost")
            print("PASS changed online replacement refuses Undo before writes, retaining both versions")
            let oldDirectory = remote.appendingPathComponent("ReplaceDirectory"), newDirectory = local.appendingPathComponent("ReplaceDirectory")
            try fm.createDirectory(at: oldDirectory, withIntermediateDirectories: false)
            try oldContent.write(to: oldDirectory.appendingPathComponent("Old.txt"))
            try fm.createDirectory(at: newDirectory.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
            try newContent.write(to: newDirectory.appendingPathComponent("Nested/New.txt"))
            let oldFolder = try await client.children(of: nil).first { $0.name == "ReplaceDirectory" }!
            let folderReplacement = try await CommanderOnlineTools.replace(client, existing: oldFolder, with: newDirectory, parent: nil)
            require(!fm.fileExists(atPath: oldDirectory.appendingPathComponent("Old.txt").path), "folder replacement accidentally merged old entries")
            require(try Data(contentsOf: oldDirectory.appendingPathComponent("Nested/New.txt")) == newContent, "folder replacement data differs")
            require(fm.fileExists(atPath: oldDirectory.appendingPathComponent("Nested/Empty").path), "empty folder lost")
            _ = try await CommanderOnlineTools.undoReplacement(client, record: folderReplacement)
            require(try Data(contentsOf: oldDirectory.appendingPathComponent("Old.txt")) == oldContent, "folder Undo did not restore old directory")
            print("PASS whole-folder replacement, empty descendants, no accidental merge and verified Undo")
        }
        try await testReplacementAndHistory()


        func testListingLifecycle() async throws {
            var displayProfile = profile; displayProfile.id = UUID().uuidString
            var now = Date(timeIntervalSince1970: 1_000_000), count = 0
            var displayError: NSError?
            var delays: [TimeInterval] = []
            let display = CloudFileClient(displayProfile, transport: { _, _, operation, _, _, _, callback in
                require(operation == "list", "display test wrote data")
                count += 1; callback(displayError == nil ? Data("[]".utf8) : nil, displayError)
            }, clock: { now }, monotonicNow: { now.timeIntervalSinceReferenceDate },
               wait: { seconds in delays.append(seconds); now = now.addingTimeInterval(seconds) })
            _ = try await display.browserListing(of: nil)
            displayError = CloudProviderErrors.temporary("cloud_google_quota", cooldown: 60)
            let stale = try await display.browserListing(of: nil)
            require(stale.cachedAt != nil && stale.warningKey == "cloud_google_quota" && stale.retryAfter == 60, "quota fallback must be explicit and localized")
            let countAfterQuota = count
            _ = try await display.browserListing(of: nil)
            require(count == countAfterQuota && delays.isEmpty, "Google application quota immediately queried again")
            do { _ = try await display.toolChildren(of: nil); fatalError("tool used cached listing") } catch {}
            require(count == countAfterQuota + 1, "tools must request fresh authoritative data")
            now = now.addingTimeInterval(61); displayError = CloudConnection.failure("cloud_google_login_expired")
            do { _ = try await display.browserListing(of: nil); fatalError("invalid login exposed cached data") } catch {}
            require(delays.isEmpty, "login failure retried")
            require(HistoryFailure(displayError!).accountAction == .signIn &&
                    HistoryFailure(CloudConnection.failure("cloud_config_changed")).accountAction == .rebind &&
                    HistoryFailure(CloudProviderErrors.temporary("cloud_timeout")).accountAction == nil,
                    "browser login recovery treats expiry, changed binding or network failure as interchangeable")
            displayError = nil
            let freshDisplay = try await display.browserListing(of: nil)
            require(freshDisplay.cachedAt == nil && freshDisplay.warningKey == nil, "restored access not fresh")
            print("PASS direct-cloud quota cooldown, explicit localized stale cache, fresh tools and authentication cache refusal")

            for diagnostic in [
                "googleapi: Error 403: The user's Drive storage quota has been exceeded., storageQuotaExceeded",
                #"{"error":{"errors":[{"reason":"storageQuotaExceeded"}],"code":403}}"#,
                #"{"error_summary":"path/insufficient_space/..","error":{".tag":"path"}}"#,
                "upload returned HTTP 507"
            ] {
                let diagnosticWithDetail = diagnostic + "\nfixture-sensitive-provider-detail"
                let storageFull = CloudProviderErrors.classify(Data(diagnosticWithDetail.utf8))
                let failure = HistoryFailure(storageFull)
                let saved = try JSONEncoder().encode(failure)
                require(failure.domain == NSPOSIXErrorDomain && failure.code == Int(EDQUOT) &&
                        failure.message == L10n.get("history_error_space") &&
                        CloudProviderErrors.cooldown(storageFull) == nil, "destination storage quota was not classified")
                require(!String(decoding: saved, as: UTF8.self).contains("fixture-sensitive-provider-detail"),
                        "raw provider diagnostic was persisted")
            }
            for path in ["/tests/storageQuotaExceeded.txt", "/tests/path/insufficient_space.txt", "/tests/507/a.txt"] {
                let missingFile = CloudProviderErrors.classify(Data("could not open \(path), item missing".utf8))
                require(missingFile.domain != NSPOSIXErrorDomain, "a filename was mistaken for a provider storage quota")
            }
            let rateLimit = CloudProviderErrors.classify(Data("HTTP 429: Request quota exceeded".utf8))
            require(CloudProviderErrors.cooldown(rateLimit) != nil, "request quota lost its cooldown")
            print("PASS provider storage quota, persistence, and request cooldown are distinct")

            for diagnostic in [
                "googleapi: Error 403: User does not have sufficient permissions for file, insufficientFilePermissions",
                #"{"error":{"errors":[{"reason":"insufficientFilePermissions"}],"code":403}}"#,
                #"{"error":{"code":"accessDenied","message":"fixture-only-provider-detail"}}"#,
                #"{"error_summary":"path/no_write_permission/..","error":{".tag":"path"}}"#
            ] {
                let denial = CloudProviderErrors.classify(Data(diagnostic.utf8))
                let stored = try JSONEncoder().encode(HistoryFailure(denial))
                let failure = try JSONDecoder().decode(HistoryFailure.self, from: stored)
                require(failure.domain == NSPOSIXErrorDomain && failure.code == Int(EACCES) &&
                        failure.message == L10n.get("history_error_permission") &&
                        CloudProviderErrors.cooldown(denial) == nil, "provider permission denial was not classified")
                require(!String(decoding: stored, as: UTF8.self).contains("fixture-only-provider-detail"),
                        "permission failure persisted provider details")
            }
            let filename = CloudProviderErrors.classify(Data("could not read /tests/path/no_write_permission.txt".utf8))
            require(filename.domain != NSPOSIXErrorDomain, "a filename was mistaken for a provider permission denial")
            let nearbyQuota = CloudProviderErrors.classify(Data("googleapi: Error 403: Rate Limit Exceeded, rateLimitExceeded".utf8))
            require(CloudProviderErrors.cooldown(nearbyQuota) != nil, "A request quota response became a permission denial")
            print("PASS provider permission denial is distinct from request quota and safe to persist")

            let backendTimeout = CloudProviderErrors.classify(Data("dial tcp 127.0.0.1:40123: i/o timeout".utf8))
            require(CloudProviderErrors.cooldown(backendTimeout) == 10, "rclone timeout should be retryable")
            for diagnostic in ["HTTP 500: unknownError", "HTTP/1.1 502: upstream error",
                               "HTTP 503: serviceNotAvailable", "status code: 504"] {
                let failure = CloudProviderErrors.classify(Data(diagnostic.utf8))
                require(failure.localizedDescription == "cloud_temporarily_unavailable" &&
                        CloudProviderErrors.cooldown(failure) == 10,
                        "explicit server failure did not trigger the listing retry policy: \(diagnostic)")
            }
            let missing = CloudProviderErrors.classify(Data("object /Docs/503/report-500.txt returned HTTP 404".utf8))
            require(CloudProviderErrors.cooldown(missing) == nil, "numeric path became an HTTP status")
            let proxyFailure = CloudProviderErrors.classify(Data(#"""
                ERROR : error listing: Post "https://api.dropboxapi.com/2/files/list_folder": Service Unavailable
                NOTICE: Failed to lsjson with 2 errors: last error was: error in ListJSON: Post "https://api.dropboxapi.com/2/files/list_folder": Service Unavailable
                """#.utf8))
            require(proxyFailure.localizedDescription == "cloud_temporarily_unavailable" &&
                    CloudProviderErrors.cooldown(proxyFailure) == 10,
                    "a rejected proxy CONNECT without a status number was not recognized as transient")
            let statFailure = CloudProviderErrors.classify(Data(
                #"NOTICE: Failed to lsjson: Post "https://api.dropboxapi.com/2/files/list_folder": Service Unavailable"#.utf8))
            let diagnosticProfile = CloudConnection(name: "Diagnostic fixture", kind: "dropbox", remote: "fixture",
                                                    configPath: "/private/tmp/owned-diagnostic.conf")
            let statCommand = try RcloneCommandPlan.arguments(profile: diagnosticProfile, operation: "stat", path: "File")
            let listCommand = try RcloneCommandPlan.arguments(profile: diagnosticProfile, operation: "list", path: "")
            func logLevel(_ arguments: [String]) -> String? {
                zip(arguments, arguments.dropFirst()).first { $0.0 == "--log-level" }?.1
            }
            require(statFailure.localizedDescription == "cloud_temporarily_unavailable" &&
                    logLevel(statCommand) == "NOTICE" && logLevel(listCommand) == "ERROR",
                    "stat lost its proxy failure diagnostic or changed the listing log level")
            for diagnostic in [#"Failed to open "https://example.invalid/Service Unavailable": not found"#,
                               #"Failed to open file "Service Unavailable": not found"#,
                               #"Could not stat post "https://example.invalid/": Service Unavailable.txt"#] {
                require(CloudProviderErrors.cooldown(CloudProviderErrors.classify(Data(diagnostic.utf8))) == nil,
                        "a filename or URL became a proxy failure")
            }
            print("PASS rejected HTTPS proxy CONNECT is transient without matching filenames or URLs")
            print("PASS explicit HTTP 500/502/503/504 diagnostics invoke the existing transient read policy")
            displayError = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
            let offline = try await display.browserListing(of: nil)
            require(offline.cachedAt != nil && offline.warningKey == "cloud_temporarily_unavailable" &&
                    offline.retryAfter == 10, "network loss did not preserve a dated retryable listing")
            let offlineCount = count
            displayError = nil
            _ = try await display.browserListing(of: nil)
            require(count == offlineCount, "reconnect bypassed the retry cooldown")
            now = now.addingTimeInterval(10)
            let reconnected = try await display.browserListing(of: nil)
            require(count == offlineCount + 1 && reconnected.cachedAt == nil && reconnected.warningKey == nil,
                    "reconnect did not replace the stale listing with one fresh read")
            print("PASS transport disconnect preserves dated listing and reconnect replaces it with one fresh read")

            var attempts = 0, retryDelays: [TimeInterval] = []
            let retry = CloudFileClient(displayProfile, transport: { _, _, _, _, _, _, callback in
                attempts += 1
                callback(attempts < 3 ? nil : Data("[]".utf8), attempts < 3 ? CloudProviderErrors.temporary("cloud_rate_limited") : nil)
            }, wait: { retryDelays.append($0) })
            _ = try await retry.browserListing(of: nil)
            require(attempts == 3 && retryDelays == [2, 4], "display retries not bounded to three with 2/4-second waits")
            var writeCalls: [String] = []
            let writer = CloudFileClient(displayProfile, transport: { _, _, operation, _, _, _, callback in
                writeCalls.append(operation)
                callback(operation == "list" ? Data("[]".utf8) : nil,
                    operation == "mkdir" ? CloudProviderErrors.temporary("cloud_rate_limited") : nil)
            })
            do { try await writer.createFolder("Synthetic", parent: nil); fatalError("failed mkdir reported success") } catch {}
            require(writeCalls.filter { $0 == "mkdir" }.count == 1, "cloud write was replayed")
            print("PASS bounded display-only retries; mutation requests are never automatically replayed")

            var pending: [(Data?, NSError?) -> Void] = []
            let shared = CloudFileClient(displayProfile, transport: { _, _, _, _, _, _, callback in pending.append(callback) })
            let rootReference = try await shared.metadata(nil)
            let cancelledWaiter = Task { try await shared.browserListing(of: nil) }
            let liveWaiter = Task { try await shared.browserListing(of: rootReference.id) }
            for _ in 0..<1000 { if pending.count == 1 { break }; await Task.yield() }
            require(pending.count == 1, "shared display request not coalesced")
            cancelledWaiter.cancel(); pending[0](Data("[]".utf8), nil)
            do { _ = try await cancelledWaiter.value; fatalError("cancelled waiter succeeded") } catch {}
            _ = try await liveWaiter.value
            require(pending.count == 1, "cancelling one pane repeated another pane's request")
            pending.removeAll()
            let obsolete = Task { try await shared.browserListing(of: nil) }
            for _ in 0..<1000 { if pending.count == 1 { break }; await Task.yield() }
            require(pending.count == 1, "invalidation fixture did not start")
            try shared.disconnect(); pending[0](Data("[]".utf8), nil)
            do { _ = try await obsolete.value; fatalError("disconnected request reused old account data") } catch {}
            print("PASS direct-cloud root aliases share one read, with independent waiter cancellation and disconnect/in-flight invalidation")

            var configurationReads = 0
            var resolvingSharedConfiguration: CheckedContinuation<String, Never>?
            var liveReplies: [(Data?, NSError?) -> Void] = []
            var cancelledRequests = 0
            let preflight = CloudFileClient(displayProfile, transport: { _, _, _, _, _, _, callback in
                liveReplies.append(callback)
            }, cancel: { _ in cancelledRequests += 1 }, configurationIdentity: {
                configurationReads += 1
                if configurationReads == 1 {
                    return await withCheckedContinuation { resolvingSharedConfiguration = $0 }
                }
                return "shared-configuration"
            })
            let firstPane = Task { try await preflight.browserListing(of: nil) }
            for _ in 0..<1000 { if resolvingSharedConfiguration != nil { break }; await Task.yield() }
            require(resolvingSharedConfiguration != nil && liveReplies.isEmpty, "shared configuration preflight did not start before the list")
            var secondPaneStarted = false
            let secondPane = Task {
                secondPaneStarted = true
                return try await preflight.browserListing(of: nil)
            }
            for _ in 0..<1000 { if secondPaneStarted { break }; await Task.yield() }
            require(secondPaneStarted && configurationReads == 1 && liveReplies.isEmpty, "second pane did not share the configuration preflight")
            secondPane.cancel()
            do { _ = try await secondPane.value; fatalError("cancelled preflight returned a listing") } catch is CancellationError {}
            resolvingSharedConfiguration?.resume(returning: "shared-configuration")
            for _ in 0..<1000 { if liveReplies.count == 1 { break }; await Task.yield() }
            require(liveReplies.count == 1, "surviving pane did not reach the provider")
            let reply = Data(#"[{"Name":"Live.txt","Path":"Live.txt","Size":3,"IsDir":false,"ID":"own"}]"#.utf8)
            liveReplies[0](reply, nil)
            let remainingPane = try await firstPane.value
            require(remainingPane.items.map(\.name) == ["Live.txt"] && cancelledRequests == 0 &&
                    liveReplies.count == 1 && configurationReads == 2,
                    "cancelled preflight invalidated the other pane")
            print("PASS cancelling a pane during shared configuration preflight preserves the other pane's listing")

            var slowBindingChecks = true
            var deadlineLists = 0
            let displayDeadline = CloudFileClient(displayProfile, transport: { _, _, _, _, _, _, callback in
                deadlineLists += 1
                callback(reply, nil)
            }, listingTimeout: 1, configurationIdentity: {
                if slowBindingChecks { try await Task.sleep(for: .milliseconds(650)) }
                return "same-account"
            })
            do {
                _ = try await displayDeadline.browserListing(of: nil)
                fatalError("Two individually bounded configuration checks exceeded the shared display deadline")
            } catch {
                require(HistoryFailure(error).providerKey == "cloud_timeout" && deadlineLists == 1,
                    "The display deadline should discard the unverified list without retrying")
            }
            slowBindingChecks = false
            let retriedListing = try await displayDeadline.browserListing(of: nil)
            require(retriedListing.items.map(\.name) == ["Live.txt"] && retriedListing.cachedAt == nil && deadlineLists == 2,
                "Explicit refresh after timeout did not reach the provider")
            print("PASS cloud display uses one deadline across both configuration checks and retries fresh")

            var binding = "synthetic-account-a", bindingRequests = 0, changeDuringRead = false
            var bindingNow = Date(timeIntervalSince1970: 2_000_000)
            var bindingError: NSError?
            let bound = CloudFileClient(displayProfile, transport: { _, _, _, _, _, _, callback in
                bindingRequests += 1
                if changeDuringRead { binding = "synthetic-account-b" }
                callback(bindingError == nil ? Data("[]".utf8) : nil, bindingError)
            }, clock: { bindingNow }, monotonicNow: { bindingNow.timeIntervalSinceReferenceDate },
               configurationIdentity: { binding })
            _ = try await bound.browserListing(of: nil)
            binding = "synthetic-account-b"; bindingError = CloudProviderErrors.temporary("cloud_google_quota", cooldown: 60)
            do { _ = try await bound.browserListing(of: nil); fatalError("changed configuration reused previous account cache") } catch {}
            require(bindingRequests == 2, "changed configuration kept the old cooldown/data")
            bindingNow = bindingNow.addingTimeInterval(61)
            bindingError = nil; _ = try await bound.browserListing(of: nil)
            binding = "synthetic-account-a"; changeDuringRead = true
            do { _ = try await bound.browserListing(of: nil); fatalError("in-flight configuration swap accepted as current data") } catch {}
            print("PASS configuration-bound display cache clears on account/config change and rejects in-flight source changes")
        }
        try await testListingLifecycle()
        let rejectedSignIns: [(kind: String, failure: NSError)] = [
            ("drive", CloudConnection.failure("cloud_google_login_expired")),
            ("dropbox", CloudProviderErrors.classify(Data("Failed to lsjson: invalid_access_token/...".utf8)))
        ]
        for rejection in rejectedSignIns {
            var profile = profile
            profile.id = UUID().uuidString
            profile.kind = rejection.kind
            var failure: NSError?
            let display = CloudFileClient(profile, transport: { _, _, operation, path, _, _, reply in
                require(operation == "list", "authentication cache test issued a mutation")
                let listing = path.isEmpty || path == "/" ?
                    #"[{"Name":"Sibling","Path":"Sibling","Size":-1,"IsDir":true}]"# :
                    #"[{"Name":"Owned.txt","Path":"Owned.txt","Size":7,"IsDir":false}]"#
                reply(failure == nil ? Data(listing.utf8) : nil, failure)
            }, wait: { _ in })
            let root = try await display.browserListing(of: nil)
            let sibling = root.items.first!.id
            require(try await display.browserListing(of: sibling).items.first?.name == "Owned.txt", "missing warm sibling listing")
            failure = rejection.failure
            do {
                _ = try await display.browserListing(of: nil)
                fatalError("expired sign-in returned a listing")
            } catch {
                require(HistoryFailure(error).accountAction == .signIn, "expired sign-in was misclassified")
            }
            failure = CloudProviderErrors.temporary("cloud_temporarily_unavailable", cooldown: 10)
            do {
                _ = try await display.browserListing(of: sibling)
                fatalError("expired sign-in retained cached sibling data during outage")
            } catch {
                require(HistoryFailure(error).accountAction == nil && CloudProviderErrors.cooldown(error) != nil,
                        "offline sibling was mistaken for sign-in expiry")
            }
            print("PASS expired \(rejection.kind) sign-in invalidates sibling cache; later outage cannot expose its old rows")
        }

    }
}
