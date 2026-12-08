import Foundation
import Darwin
import CryptoKit

/// Explicit live backend acceptance, never an automatic unit test. Navigation
/// metadata references existing credentials; no credential data is printed.
/// The adapter uses the production runner/command plan/configuration lease,
/// without loading the AppKit bridge (whose init starts NTFS auto-mounting).
private final class LiveTransport: @unchecked Sendable {
    let runner = RcloneProcessRunner(argumentHelper: URL(fileURLWithPath:
        "/Applications/OpenCommander.app/Contents/MacOS/OpenCommanderCloudArguments"))
    let localRoot: URL
    let crashTargetRoot: String?
    let cancelTargetRoot: String?
    let unavailableRoot: String?
    static let cancellationFile = "CancelUpload.txt"
    private let traceLock = NSLock()
    private func trace(_ id: String, _ operation: String, _ phase: String, error: NSError? = nil) {
        // Timing only: never record credentials, command arguments, provider
        // responses or paths from an account's root listing.
        traceLock.lock(); defer { traceLock.unlock() }
        var event: [String: Any] = ["epoch": Date().timeIntervalSince1970, "id": id, "operation": operation, "phase": phase]
        if let error { event["errorDomain"] = error.domain; event["errorCode"] = error.code }
        guard let data = try? JSONSerialization.data(withJSONObject: event) else { return }
        let url = localRoot.appendingPathComponent("TransportTrace.jsonl")
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return }
        }
        guard let file = try? FileHandle(forWritingTo: url) else { return }
        defer { try? file.close() }
        do { try file.seekToEnd(); try file.write(contentsOf: data + Data([10])) } catch {}
    }
    init(_ root: URL, crashTargetRoot: String? = nil, cancelTargetRoot: String? = nil,
         unavailableRoot: String? = nil) {
        localRoot = root; self.crashTargetRoot = crashTargetRoot; self.cancelTargetRoot = cancelTargetRoot
        self.unavailableRoot = unavailableRoot
    }
    private func allowsLocal(_ local: URL?, operation: String) -> Bool {
        guard let local else { return true }
        func physical(_ url: URL) -> String? {
            guard let raw = realpath(url.path, nil) else { return nil }
            defer { free(raw) }
            return String(cString: raw)
        }
        guard let parent = physical(local.deletingLastPathComponent()),
              let own = physical(localRoot) else { return false }
        let file = parent + "/" + local.lastPathComponent
        if file.hasPrefix(own + "/") { return true }
        guard ["download", "export"].contains(operation),
              let temp = physical(FileManager.default.temporaryDirectory),
              file.hasPrefix(temp + "/") else { return false }
        let first = file.dropFirst(temp.count + 1).split(separator: "/").first.map(String.init) ?? ""
        return ["OpenCommander-Remote-", "OpenCommander-Verify-"].contains { prefix in
            first.hasPrefix(prefix) && UUID(uuidString: String(first.dropFirst(prefix.count))) != nil
        }
    }
    func identity(_ profile: CloudConnection) async throws -> String {
        // Real account token rotation must advance the same protected pin as
        // the app, not a separate QA anchor that would invalidate its binding.
        try await Task.detached { try CloudConfigurationLease(profile).identity }.value
    }
    private func storageProof(_ lease: CloudConfigurationLease, id: String, binary: URL,
                              entryPath: String?) throws -> CloudStorageRoot {
        let profile = lease.profile
        guard ["drive", "dropbox"].contains(profile.kind) else { throw CloudConnection.failure("cloud_invalid") }
        try lease.validateStorageConfiguration()
        let http = CloudStorageMetadataHTTP(provider: profile.kind == "drive" ? .google : .dropbox)
        defer { http.close() }
        let deadline = ProcessInfo.processInfo.systemUptime + 120
        func check() throws {
            try runner.check(id)
            try lease.checkSource()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CloudConnection.failure("cloud_timeout") }
        }
        func read(_ op: String, _ path: String) throws -> Data {
            try check()
            let args = try RcloneCommandPlan.arguments(profile: profile, operation: op, path: path)
            return try runner.run(binary, args, id: id, timeout: 60, maximumOutput: 32 * 1024 * 1024)
        }
        func resolve() throws -> CloudStorageRoot {
            try lease.storageRoot(entryPath: entryPath, get: { token, resource, query in
                try http.get(token: token, resource: resource, query: query, check: check)
            }, readDropbox: { token, resource, body, namespace in
                try http.readDropbox(token: token, resource: resource, body: body, namespace: namespace, check: check)
            }, check: check)
        }
        let proof = try CloudStorageAccessTokenPolicy.resolve(refreshInitially: lease.storageTokenNeedsRefresh(),
            refresh: { _ = try read("stat", "") }, read: resolve)
        if let path = entryPath, !path.isEmpty {
            let parent = (path as NSString).deletingLastPathComponent
            let metadata = try read("stat", parent), listing = try read("list", parent)
            if profile.kind == "drive" { try GoogleEntryBackendProof.validate(proof, path: path, parent: metadata, listing: listing) }
            else { try DropboxEntryBackendProof.validate(proof, path: path, parent: metadata, listing: listing) }
            guard try resolve() == proof else { throw CloudConnection.failure("cloud_changed") }
        }
        return proof
    }
    func perform(_ id: String, connection: Data, operation: String, path: String,
                 destination: String?, local: URL?, completion: @escaping (Data?, NSError?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            self.trace(id, operation, "begin")
            defer { self.runner.finish(id) }
            var lease: CloudConfigurationLease?
            var output = Data()
            var requestFailure: NSError?
            var committedRoot: String?
            do {
                guard UUID(uuidString: id) != nil,
                      ["list", "download", "export", "upload", "mkdir", "rename", "copy", "deletefile", "rmdir", "storage", "storage-entry"].contains(operation),
                      self.allowsLocal(local, operation: operation)
                else { throw CloudConnection.failure("cloud_invalid") }
                let original = try JSONDecoder().decode(CloudConnection.self, from: connection)
                if original.root == self.unavailableRoot {
                    throw NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
                }
                let selected = try CloudConfigurationLease(original, check: { try self.runner.check(id) })
                lease = selected
                self.trace(id, operation, "lease-ready")
                let profile = selected.profile
                let binary = try RcloneRuntime(runner: self.runner).executable(id: id)
                if operation == "storage" || operation == "storage-entry" {
                    let entry = operation == "storage-entry"
                    guard local == nil, destination == nil, entry ? CloudConnection.validRelative(path) && path.utf8.count <= 4096 : path.isEmpty
                    else { throw CloudConnection.failure("cloud_invalid") }
                    let proof = try self.storageProof(selected, id: id, binary: binary, entryPath: entry ? path : nil)
                    self.trace(id, operation, "storage-proof-ready")
                    try selected.commit()
                    self.trace(id, operation, "success")
                    let data = try JSONEncoder().encode(proof)
                    DispatchQueue.main.async { completion(data, nil) }
                    return
                }
                var opcode = operation
                try selected.checkSource()
                if ["copy", "rename"].contains(operation) {
                    let data = try self.runner.run(binary, RcloneCommandPlan.arguments(profile: profile, operation: "stat", path: path), id: id)
                    let item = try JSONDecoder().decode(RcloneListingItem.self, from: data)
                    if item.IsDir { opcode += "tree" }
                }
                let args = try RcloneCommandPlan.arguments(profile: profile, operation: opcode, path: path, destination: destination, local: local)
                if ["download", "export"].contains(operation) {
                    guard let local, CloudConfigurationLease.permitsNewDownloadDestination(local) else {
                        throw CloudConnection.failure("cloud_invalid")
                    }
                }
                try selected.checkSource()
                self.trace(id, operation, "backend-start")
                output = try self.runner.run(binary, args, id: id, timeout: 120)
                self.trace(id, operation, "backend-finished")
                try selected.commit()
                committedRoot = original.root
            } catch {
                var failure = error
                do { try lease?.commit() } catch { failure = error }
                requestFailure = failure as NSError
            }
            // Close/remove the private credential lease before the deliberate
            // process death. The server mutation is committed but unacknowledged.
            lease = nil
            let temporaryName = (path as NSString).lastPathComponent
            let temporaryPrefix = ".opencommander-"
            let publicationMarker = self.localRoot.appendingPathComponent("UploadCommitted.txt")
            if requestFailure == nil, let cancelTargetRoot = self.cancelTargetRoot,
               committedRoot == cancelTargetRoot, operation == "rename", destination == Self.cancellationFile,
               temporaryName.hasPrefix(temporaryPrefix),
               UUID(uuidString: String(temporaryName.dropFirst(temporaryPrefix.count))) != nil,
               !FileManager.default.fileExists(atPath: publicationMarker.path) {
                do {
                    try Data("owned upload committed before callback\n".utf8)
                        .write(to: publicationMarker, options: .withoutOverwriting)
                    requestFailure = CloudConnection.failure("cloud_timeout") as NSError
                } catch { requestFailure = error as NSError }
            }
            if requestFailure == nil, let crashTargetRoot = self.crashTargetRoot,
               committedRoot == crashTargetRoot, operation == "rename", destination == "CrossMove.txt" {
                do {
                    try Data("owned target publication committed before callback\n".utf8)
                        .write(to: self.localRoot.appendingPathComponent("PublicationCommitted.txt"), options: .withoutOverwriting)
                } catch { let failure = error as NSError; DispatchQueue.main.async { completion(nil, failure) }; return }
                print("EXPECTED_KILL own live test process after server publication, before callback")
                fflush(stdout)
                guard kill(getpid(), SIGKILL) == 0 else {
                    let failure = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    DispatchQueue.main.async { completion(nil, failure) }; return
                }
                // Delivery may follow the successful syscall by a few
                // instructions. Do not race SIGKILL with a synthetic trap.
                while true { pause() }
            }
            let data = output, failure = requestFailure
            self.trace(id, operation, failure == nil ? "success" : "failure", error: failure)
            DispatchQueue.main.async { completion(failure == nil ? data : nil, failure) }
        }
    }
    @MainActor func client(_ profile: CloudConnection) -> CloudFileClient {
        CloudFileClient(profile, transport: { id, connection, operation, path, destination, local, completion in
            self.perform(id, connection: connection, operation: operation, path: path, destination: destination, local: local, completion: completion)
        }, cancel: { self.runner.cancel($0) }, configurationIdentity: { try await self.identity(profile) })
    }
}

@main private struct LiveCloudAcceptance {
    @MainActor private static func cancelPublishedUpload(_ profile: CloudConnection, fixture: String, root: URL,
                                                        replacing: Bool) async throws {
        let prefix = "OpenCommander-LiveQA-20261027-"
        guard fixture.hasPrefix(prefix), UUID(uuidString: String(fixture.dropFirst(prefix.count))) != nil,
              profile.root.split(separator: "/").last.map(String.init) == fixture,
              ["drive", "dropbox"].contains(profile.kind) else { throw CloudConnection.failure("cloud_invalid") }
        let transport = LiveTransport(root, cancelTargetRoot: profile.root)
        defer { transport.runner.shutdown() }
        let client = transport.client(profile)
        let source = root.appendingPathComponent(LiveTransport.cancellationFile)
        let bytes = Data("Own live cloud cancellation fixture — Grüße 日本語 — \(fixture)\n".utf8)
        try bytes.write(to: source, options: .withoutOverwriting)
        var roots = CloudTransferCheckpoints.Roots()
        roots.uploads = root.appendingPathComponent("CancellationUploads")
        roots.replacements = root.appendingPathComponent("CancellationReplacements")
        func makeAdapter(_ client: CloudFileClient) -> CloudTransferCheckpoints {
            let factory = CommanderTransferClientFactory(clouds: { [profile] }, remotes: { [] }, nativeID: { "" }, cloudBrowser: { _ in client })
            return CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        }
        let adapter = makeAdapter(client)
        let queueRoot = root.appendingPathComponent("CancellationQueue")
        func openQueue(_ adapter: CloudTransferCheckpoints) throws -> CloudTransferQueue {
            try CloudTransferQueue(directory: queueRoot, reconcileCancellation: adapter.reconcileCancellation,
                validateBindings: adapter.validateBindings, execute: adapter.execute)
        }
        func waitForWorker(_ queue: CloudTransferQueue, id: UUID) async throws -> CloudTransferQueue.Job {
            let deadline = ProcessInfo.processInfo.systemUptime + 240
            while let job = queue.snapshot().first(where: { $0.id == id }) {
                if job.state != .queued, job.state != .running { return job }
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw CloudConnection.failure("cloud_timeout") }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
            throw CloudConnection.failure("cloud_changed")
        }
        func writeCount() throws -> Int {
            let writes = ["upload", "mkdir", "rename", "copy", "deletefile", "rmdir"]
            return try String(contentsOf: root.appendingPathComponent("TransportTrace.jsonl"), encoding: .utf8)
                .split(separator: "\n").filter { line in
                    guard let event = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                          let operation = event["operation"] as? String else { throw CloudConnection.failure("cloud_invalid") }
                    return event["phase"] as? String == "backend-start" && writes.contains(operation)
                }.count
        }
        let priorBytes = Data("Previous owned target — \(fixture)\n".utf8)
        let destination = "Live QA/" + source.lastPathComponent
        let checkpoint: CloudTransferCheckpoints.Checkpoint
        let previousID: String?
        if replacing {
            let online = LiveTransport(root)
            defer { online.runner.shutdown() }
            let seedClient = online.client(profile)
            let seedDirectory = root.appendingPathComponent("Previous")
            try FileManager.default.createDirectory(at: seedDirectory, withIntermediateDirectories: false)
            let seed = seedDirectory.appendingPathComponent(source.lastPathComponent)
            try priorBytes.write(to: seed, options: .withoutOverwriting)
            try await seedClient.upload(seed, parent: nil)
            guard let prior = try await seedClient.children(of: nil).first(where: { $0.name == source.lastPathComponent }),
                  let id = try CommanderProviderObjectID.capture(prior, client: seedClient),
                  try Data(contentsOf: await seedClient.download(prior)) == priorBytes else { throw CloudConnection.failure("cloud_changed") }
            previousID = id
            let existing = try await client.restoreReference(nil, path: "/" + source.lastPathComponent)
            checkpoint = .replacement(try await PendingCloudReplacement.prepare(source, sourceLocation: source.path,
                existing: existing, client: client, parent: nil, moveOriginal: source, moveDestination: destination, root: roots.replacements))
        } else {
            previousID = nil
            checkpoint = .upload(try await PendingCloudUpload.prepare(source, source: source.path, client: client, parent: nil,
                account: client.accountIdentity(), moveOriginal: source, moveDestination: destination, root: roots.uploads))
        }
        let request = try await adapter.request(checkpoint)
        let id: UUID
        do {
            let queue = try openQueue(adapter)
            id = try queue.enqueue(request)
            let failed = try await waitForWorker(queue, id: id)
            guard failed.state == .failed, try queue.result(id) == nil,
                  FileManager.default.fileExists(atPath: root.appendingPathComponent("UploadCommitted.txt").path),
                  try Data(contentsOf: source) == bytes else { throw CloudConnection.failure("cloud_changed") }
            print("STEP \(profile.kind): server publication committed, reply suppressed, original local file intact")
        }
        let writes = try writeCount()
        if replacing {
            let offline = LiveTransport(root, unavailableRoot: profile.root)
            defer { offline.runner.shutdown() }
            let queue = try openQueue(makeAdapter(offline.client(profile)))
            try queue.control(id, .cancel)
            let stopped = try await waitForWorker(queue, id: id)
            guard stopped.state == .failed, stopped.cancellationRecoveryRequired == true,
                  stopped.coldCancellationRecovery == true, stopped.holdsReservation, !stopped.canForget,
                  stopped.failure?.domain == NSURLErrorDomain, try queue.result(id) == nil, try writeCount() == writes,
                  try Data(contentsOf: source) == bytes else { throw CloudConnection.failure("cloud_changed") }
            print("STEP \(profile.kind): injected offline Cancel retained the durable reservation and wrote nothing")
        }
        let queue = try openQueue(adapter)
        if replacing {
            guard queue.snapshot().first?.coldCancellationRecovery == true else { throw CloudConnection.failure("cloud_changed") }
            try queue.resume(id)
        } else { try queue.control(id, .cancel) }
        let completed = try await waitForWorker(queue, id: id)
        guard completed.state == .completed, try writeCount() == writes,
              case .cloud(let receipt) = try queue.result(id)?.operations.first,
              receipt.actionKey == "copy", receipt.undo?.localSourceRestore == nil,
              try Data(contentsOf: source) == bytes else { throw CloudConnection.failure("cloud_changed") }
        let historyRoot = root.appendingPathComponent("CancellationHistory")
        do {
            let history = try CommanderHistoryStore(directory: historyRoot)
            try await adapter.commitCompleted(queue, id: id) { receipt, operations in
                _ = try history.acceptCloud(id: receipt, operations: operations)
            }
        }
        let history = try CommanderHistoryStore(directory: historyRoot).snapshot().history
        let verifier = transport.client(profile)
        guard history.count == 1, case .cloud(let entry) = history.first, let undo = entry.undo,
              entry.actionKey == "copy", let published = try await verifier.children(of: nil).first(where: { $0.name == source.lastPathComponent }),
              try Data(contentsOf: await verifier.download(published)) == bytes else { throw CloudConnection.failure("cloud_changed") }
        if let previousID {
            guard undo.previous?.providerID == previousID else { throw CloudConnection.failure("cloud_changed") }
        }
        _ = try await PersistentOnlineUndo.undo(undo, client: verifier)
        let restored = try await verifier.children(of: nil).filter { $0.name == source.lastPathComponent }
        if let previousID {
            guard restored.count == 1, let item = restored.first,
                  try CommanderProviderObjectID.capture(item, client: verifier) == previousID,
                  try Data(contentsOf: await verifier.download(item)) == priorBytes else { throw CloudConnection.failure("cloud_changed") }
        } else if !restored.isEmpty { throw CloudConnection.failure("cloud_changed") }
        guard try Data(contentsOf: source) == bytes else { throw CloudConnection.failure("cloud_changed") }
        print("PASS \(profile.kind): live lost reply, read-only Cancel after queue reopen, persisted Copy History and exact Undo")
    }
    private struct ReplacementContext: Codable {
        let profile: CloudConnection
        let fixture: String
        let original: Data
        let replacement: Data
        let undo: CloudUndoPayload
    }
    private struct IndependentDeletionContext: Codable {
        let profile: CloudConnection
        let fixture: String
        let name: String
        let bytes: Data
    }
    private struct GoogleDeletionContext: Codable {
        let profile: CloudConnection
        let fixture: String
        let bytes: Data
        let providerID: String
        let undo: CloudUndoPayload
    }
    private struct CrossContext: Codable {
        let source: CloudConnection
        let target: CloudConnection
        let fixture: String
        let name: String
        let bytes: Data
        var replacement: CrossReplacement?
    }
    private struct CrossReplacement: Codable {
        let checkpoint: UUID
        let sourceID: String
        let previousID: String
        let previousBytes: Data
    }
    private static let queuedReplacementPhases = [
        "--crash-owned-cross-queued-replace", "--resume-owned-cross-queued-replace",
        "--retry-owned-cross-queued-replace", "--undo-owned-cross-queued-replace"
    ]
    @MainActor private static func queuedReplacement(_ mode: String, root: URL, transport: LiveTransport,
                                                      context: CrossContext, replacement: CrossReplacement) async throws {
        guard Set([context.source.kind, context.target.kind]) == Set(["drive", "dropbox"]),
              context.source.id != context.target.id, context.bytes.count <= 4096,
              replacement.previousBytes.count <= 4096 else { throw CloudConnection.failure("cloud_invalid") }
        let source = transport.client(context.source), target = transport.client(context.target)
        let factory = CommanderTransferClientFactory(clouds: { [context.source, context.target] }, remotes: { [] },
            nativeID: { "" }, cloudBrowser: { $0.id == context.source.id ? source : target })
        var roots = CloudTransferCheckpoints.Roots()
        roots.crossMoves = root.appendingPathComponent("CrossJournal")
        let marker = root.appendingPathComponent("CrossQueuePublication.txt")
        let verifiedPublication = root.appendingPathComponent("CrossQueueVerifiedPublication.txt")
        let crash = mode == "--crash-owned-cross-queued-replace"
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations,
            crossCheckpoint: { point in
                guard crash, point == "source-verifying" else { return }
                do { try Data("published before source retention\n".utf8).write(to: marker, options: .withoutOverwriting) }
                catch { return }
                print("EXPECTED_KILL own queued replacement after publication, before source retention")
                fflush(stdout)
                if kill(getpid(), SIGKILL) == 0 { while true { pause() } }
            })
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("CrossQueue"),
            reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        let historyRoot = root.appendingPathComponent("CrossHistory")
        let history = try CommanderHistoryStore(directory: historyRoot)
        func exact(_ client: CloudFileClient, _ bytes: Data, id: String? = nil) async throws -> String {
            let found = try await client.children(of: nil).filter { $0.name == context.name }
            guard found.count == 1, let item = found.first, let actual = try CommanderProviderObjectID.capture(item, client: client),
                  id == nil || id == actual, try Data(contentsOf: await client.download(item)) == bytes
            else { throw CloudConnection.failure("cloud_changed") }
            return actual
        }
        if mode == "--undo-owned-cross-queued-replace" {
            let entries = try history.snapshot().history
            guard entries.count == 1, case .cloud(let entry) = entries.first, entry.actionKey == "move",
                  let undo = entry.undo, undo.previous?.providerID == replacement.previousID, undo.sourceRestore != nil
            else { throw CloudConnection.failure("cloud_changed") }
            _ = try await PersistentOnlineUndo.undo(undo, client: target, sourceClient: source)
            _ = try await exact(source, context.bytes, id: replacement.sourceID)
            _ = try await exact(target, replacement.previousBytes, id: replacement.previousID)
            guard try PendingCrossCloudMove.pending(root: roots.crossMoves).isEmpty else { throw CloudConnection.failure("cloud_changed") }
            print("PASS separate live Undo process restored both original provider IDs and exact bytes")
            return
        }
        let pending = try PendingCrossCloudMove.pending(root: roots.crossMoves)
        guard pending.count == 1, let job = pending.first, job.id == replacement.checkpoint,
              job.replacing != nil, job.copyOnly != true, try history.snapshot().history.isEmpty else {
            throw CloudConnection.failure("cloud_changed")
        }
        let id: UUID
        let publishedID: String?
        if crash {
            guard queue.snapshot().isEmpty else { throw CloudConnection.failure("cloud_changed") }
            id = try queue.enqueue(await adapter.request(.crossMove(job)))
            publishedID = nil
        } else {
            let saved = queue.snapshot()
            guard saved.count == 1, let item = saved.first, item.request.checkpoint == replacement.checkpoint,
                  try queue.result(item.id) == nil, FileManager.default.fileExists(atPath: marker.path)
            else { throw CloudConnection.failure("cloud_changed") }
            if mode == "--retry-owned-cross-queued-replace" {
                guard item.state == .failed, let failure = item.failure,
                      failure.domain == "OpenCommander.Cloud", failure.code == 2 else {
                    throw CloudConnection.failure("cloud_changed")
                }
            } else if item.state != .paused {
                throw CloudConnection.failure("cloud_changed")
            }
            _ = try await exact(source, context.bytes, id: replacement.sourceID)
            let observedID = try await exact(target, context.bytes)
            if mode == "--retry-owned-cross-queued-replace" {
                guard try Data(contentsOf: verifiedPublication) == Data(observedID.utf8) else {
                    throw CloudConnection.failure("cloud_changed")
                }
            } else {
                try Data(observedID.utf8).write(to: verifiedPublication, options: .withoutOverwriting)
            }
            publishedID = observedID
            print("PASS fresh process found same \(item.state) queue job, original source and committed replacement; no success receipt")
            id = item.id
            try queue.resume(id)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 900
        while let item = queue.snapshot().first(where: { $0.id == id }), [.queued, .running].contains(item.state) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CloudConnection.failure("cloud_timeout") }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        if let failure = queue.snapshot().first(where: { $0.id == id })?.failure {
            let transientKeys = ["cloud_google_quota", "cloud_rate_limited", "cloud_temporarily_unavailable", "cloud_timeout"]
            let diagnostic = transientKeys
                .first { $0 == failure.providerKey } ?? "unclassified"
            print("OPEN queue failure (\(failure.domain), \(failure.code), \(diagnostic))")
        }
        guard !crash, let publishedID, queue.snapshot().first?.state == .completed,
              case .cloud(let operation) = try queue.result(id)?.operations.first,
              operation.undo?.previous?.providerID == replacement.previousID,
              operation.undo?.sourceRestore != nil,
              !(try await source.children(of: nil)).contains(where: { $0.name == context.name })
        else { throw CloudConnection.failure("cloud_changed") }
        _ = try await exact(target, context.bytes, id: publishedID)
        try await adapter.commitCompleted(queue, id: id) { receipt, operations in
            _ = try history.acceptCloud(id: receipt, operations: operations)
        }
        guard try history.snapshot().history.count == 1 else { throw CloudConnection.failure("cloud_changed") }
        print("PASS same live queue job resumed, kept the published object ID, retained source and saved one move receipt")
    }
    @MainActor private static func cross(_ mode: String, root: URL, transport: LiveTransport) async throws {
        let contextFile = root.appendingPathComponent("CrossContext.json")
        let context = try JSONDecoder().decode(CrossContext.self, from: Data(contentsOf: contextFile))
        guard context.fixture.hasPrefix("OpenCommander-LiveQA-20261027-"),
              UUID(uuidString: String(context.fixture.dropFirst("OpenCommander-LiveQA-20261027-".count))) != nil,
              [context.source, context.target].allSatisfy({ $0.root.split(separator: "/").last.map(String.init) == context.fixture }),
              context.name == "CrossMove.txt" else { throw CloudConnection.failure("cloud_invalid") }
        if queuedReplacementPhases.contains(mode), let replacement = context.replacement {
            try await queuedReplacement(mode, root: root, transport: transport, context: context, replacement: replacement)
            return
        }
        guard !queuedReplacementPhases.contains(mode), context.replacement == nil else { throw CloudConnection.failure("cloud_invalid") }
        let activeTransport = mode == "--crash-owned-cross" ? LiveTransport(root, crashTargetRoot: context.target.root) : transport
        defer { if activeTransport !== transport { activeTransport.runner.shutdown() } }
        let source = activeTransport.client(context.source), target = activeTransport.client(context.target)
        let journals = root.appendingPathComponent("CrossJournal")
        if mode == "--verify-owned-cross-publication" {
            guard FileManager.default.fileExists(atPath: root.appendingPathComponent("PublicationCommitted.txt").path),
                  !FileManager.default.fileExists(atPath: root.appendingPathComponent("CrossUndo.json").path),
                  try PendingCrossCloudMove.pending(root: journals).count == 1,
                  let original = try await source.children(of: nil).first(where: { $0.name == context.name }),
                  let published = try await target.children(of: nil).first(where: { $0.name == context.name }),
                  try Data(contentsOf: await source.download(original)) == context.bytes,
                  try Data(contentsOf: await target.download(published)) == context.bytes
            else { throw CloudConnection.failure("cloud_changed") }
            print("PASS live publication before recovery: source and target exact, one pending journal and no Undo receipt")
        } else if ["--resume-owned-cross", "--crash-owned-cross"].contains(mode) {
            let pending = try PendingCrossCloudMove.pending(root: journals)
            guard pending.count == 1, let job = pending.first else { throw CloudConnection.failure("cloud_changed") }
            let undo = try await PendingCrossCloudMove.resume(job, source: source, target: target, root: journals)
            guard !(try await source.children(of: nil)).contains(where: { $0.name == context.name }),
                  let destination = try await target.children(of: nil).first(where: { $0.name == context.name }),
                  try Data(contentsOf: await target.download(destination)) == context.bytes else { throw CloudConnection.failure("cloud_changed") }
            try JSONEncoder().encode(undo).write(to: root.appendingPathComponent("CrossUndo.json"), options: .withoutOverwriting)
            try PendingCrossCloudMove.finish(job, root: journals)
            print("PASS live cross-cloud journal reopened in new process; source retained recoverably, destination exact")
        } else {
            let receipt = try JSONDecoder().decode(CloudUndoPayload.self, from: Data(contentsOf: root.appendingPathComponent("CrossUndo.json")))
            _ = try await PersistentOnlineUndo.undo(receipt, client: target, sourceClient: source)
            guard let original = try await source.children(of: nil).first(where: { $0.name == context.name }),
                  try Data(contentsOf: await source.download(original)) == context.bytes,
                  !(try await target.children(of: nil)).contains(where: { $0.name == context.name }),
                  try PendingCrossCloudMove.pending(root: journals).isEmpty else { throw CloudConnection.failure("cloud_changed") }
            print("PASS live cross-cloud Undo reopened in another process; original restored exactly and destination absent")
        }
    }
    @MainActor private static func verifyParallelLists(root: URL, transport: LiveTransport) async throws {
        struct Event: Decodable { let operation: String; let phase: String }
        let files = FileManager.default
        let trace = root.appendingPathComponent("TransportTrace.jsonl")
        func listStarts() throws -> Int {
            guard files.fileExists(atPath: trace.path) else { return 0 }
            return try String(contentsOf: trace, encoding: .utf8).split(separator: "\n").reduce(into: 0) { total, line in
                let event = try JSONDecoder().decode(Event.self, from: Data(line.utf8))
                if event.operation == "list", event.phase == "begin" { total += 1 }
            }
        }
        func entries(_ items: [OneDriveItem]) -> [[String?]] {
            items.map { [$0.name, $0.providerID, $0.eTag, $0.size.map(String.init), $0.isFolder ? "folder" : "file"] }
        }
        let data = try Data(contentsOf: root.appendingPathComponent("OwnedProfiles.json"))
        guard data.count <= 64 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
        let profiles = try JSONDecoder().decode([String: CloudConnection].self, from: data)
        guard !profiles.isEmpty, profiles.keys.allSatisfy({ ["drive", "dropbox"].contains($0) }) else {
            throw CloudConnection.failure("cloud_invalid")
        }
        print("SCOPE owned parallel listing: " + profiles.keys.sorted().joined(separator: ", "))
        let prefix = "OpenCommander-LiveQA-20261027-"
        for (kind, profile) in profiles.sorted(by: { $0.key < $1.key }) {
            let fixture = profile.root.split(separator: "/").last.map(String.init) ?? ""
            guard profile.kind == kind, fixture.hasPrefix(prefix),
                  UUID(uuidString: String(fixture.dropFirst(prefix.count))) != nil else { throw CloudConnection.failure("cloud_invalid") }
            let browser = CloudFileClient.browserClient(profile) { transport.client(profile) }
            let secondPane = CloudFileClient.browserClient(profile)
            let before = try listStarts()
            async let left = browser.browserListing(of: nil)
            async let right = secondPane.browserListing(of: nil)
            let (first, second) = try await (left, right)
            let sharedCalls = try listStarts() - before
            print("STEP \(kind): browser readers completed after \(sharedCalls) provider listing operations")
            guard sharedCalls == 1 else { throw CloudConnection.failure("fixture_parallel_list_not_shared") }
            guard first.cachedAt == nil, second.cachedAt == nil, !first.items.isEmpty, first.items.count <= 32,
                  entries(first.items) == entries(second.items) else { throw CloudConnection.failure("fixture_parallel_list_mismatch") }
            let independentlyRead = try await transport.client(profile).children(of: nil)
            guard try listStarts() == before + 2,
                  entries(first.items) == entries(independentlyRead) else { throw CloudConnection.failure("fixture_independent_list_mismatch") }
            print("PASS \(kind): two live browser readers shared one provider listing; an independent fresh list matched")
        }
    }
    @MainActor static func main() async {
        setbuf(stdout, nil)
        var arguments = CommandLine.arguments
        if arguments.dropFirst().first == "--verify-owned-parallel-list",
           let selection = try? CommanderProfile.selection.get() {
            arguments = [arguments[0]] + selection.remainingArguments
        }
        let uploadCancellationModes = ["--run-owned-upload-cancel-dropbox", "--run-owned-upload-cancel-drive",
                                       "--run-owned-replacement-cancel-dropbox", "--run-owned-replacement-cancel-drive"]
        let queuedReplacementModes = ["--run-owned-cross-queued-replace-drive-dropbox", "--run-owned-cross-queued-replace-dropbox-drive"]
        let modes = ["--check-only", "--confirm-existing-drive-binding", "--run-owned-fixtures", "--inspect-owned-fixture", "--verify-owned-parallel-list", "--resume-owned-replacements", "--run-owned-replacement-roundtrip", "--undo-owned-replacements", "--run-owned-cross-drive-dropbox", "--run-owned-cross-dropbox-drive", "--run-owned-cross-kill-drive-dropbox", "--run-owned-cross-kill-dropbox-drive", "--crash-owned-cross", "--verify-owned-cross-publication", "--resume-owned-cross", "--undo-owned-cross", "--prepare-owned-dropbox-delete", "--verify-owned-dropbox-deleted", "--verify-owned-dropbox-restored", "--run-owned-google-delete-undo", "--undo-owned-google-deletion"] + uploadCancellationModes + queuedReplacementModes + queuedReplacementPhases
        guard arguments.count == 3, modes.contains(arguments[1]),
              arguments[2].hasPrefix("/private/tmp/OpenCommander-LiveCloudQA-"),
              FileManager.default.fileExists(atPath: arguments[2]) else {
            print("Usage: live-cloud-tests --check-only|--run-owned-fixtures /private/tmp/OpenCommander-LiveCloudQA-...")
            exit(2)
        }
        let root = URL(fileURLWithPath: arguments[2]).standardizedFileURL
        let transport = LiveTransport(root)
        defer { transport.runner.shutdown() }
        if arguments[1] == "--undo-owned-google-deletion" {
            do {
                let data = try Data(contentsOf: root.appendingPathComponent("GoogleDeletionContext.json"))
                guard data.count <= 64 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
                let context = try JSONDecoder().decode(GoogleDeletionContext.self, from: data)
                let prefix = "OpenCommander-LiveQA-20261027-"
                guard context.profile.kind == "drive", context.fixture.hasPrefix(prefix),
                      UUID(uuidString: String(context.fixture.dropFirst(prefix.count))) != nil,
                      context.profile.root.split(separator: "/").last.map(String.init) == context.fixture,
                      context.bytes.count <= 4096 else { throw CloudConnection.failure("cloud_invalid") }
                try context.undo.validate()
                let client = transport.client(context.profile)
                guard let folder = try await client.children(of: nil).first(where: { $0.name == "Moved" && $0.isFolder }),
                      let parentPath = try client.persistentPath(folder.id),
                      context.undo.kind == "relocate", context.undo.originalName == "Renamed.txt",
                      context.undo.originalParentPath == parentPath,
                      context.undo.current.name.hasPrefix(".OpenCommander-Recovery-"),
                      context.undo.current.path == parentPath + "/" + context.undo.current.name,
                      context.undo.current.providerID == context.providerID,
                      !(try await client.children(of: folder.id)).contains(where: { $0.name == "Renamed.txt" }) else {
                    throw CloudConnection.failure("cloud_changed")
                }
                _ = try await PersistentOnlineUndo.undo(context.undo, client: client)
                guard let restored = try await client.children(of: folder.id).first(where: { $0.name == "Renamed.txt" }),
                      restored.providerID == context.providerID,
                      try Data(contentsOf: await client.download(restored)) == context.bytes else {
                    throw CloudConnection.failure("cloud_changed")
                }
                print("PASS drive: fresh process restored the deleted file by Undo with the same provider ID and exact bytes")
                return
            } catch {
                let issue = error as NSError
                print("FAIL owned Google deletion Undo (\(issue.domain), \(issue.code)); fixture retained")
                exit(1)
            }
        }
        if arguments[1] == "--verify-owned-parallel-list" {
            do { try await verifyParallelLists(root: root, transport: transport) }
            catch {
                let failure = error as NSError
                let key = failure.localizedDescription.range(of: #"^[a-z_]+$"#, options: .regularExpression) != nil
                    ? failure.localizedDescription : "redacted"
                print("FAIL owned parallel listing (\(failure.domain), \(failure.code), \(key))")
                exit(1)
            }
            return
        }
        if arguments[1] == "--resume-owned-replacements" {
            do {
                let data = try Data(contentsOf: root.appendingPathComponent("OwnedProfiles.json"))
                guard data.count <= 64 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
                let profiles = try JSONDecoder().decode([String: CloudConnection].self, from: data)
                guard !profiles.isEmpty, profiles.count <= 2 else { throw CloudConnection.failure("cloud_invalid") }
                var contexts = [ReplacementContext]()
                let receiptFile = root.appendingPathComponent("ReplacementContexts.json")
                guard !FileManager.default.fileExists(atPath: receiptFile.path) else { throw CloudConnection.failure("cloud_changed") }
                for (kind, profile) in profiles.sorted(by: { $0.key < $1.key }) {
                    let prefix = "OpenCommander-LiveQA-20261027-"
                    let fixture = profile.root.split(separator: "/").last.map(String.init) ?? ""
                    guard ["drive", "dropbox"].contains(kind), profile.kind == kind, fixture.hasPrefix(prefix),
                          UUID(uuidString: String(fixture.dropFirst(prefix.count))) != nil else { throw CloudConnection.failure("cloud_invalid") }
                    let journals = root.appendingPathComponent(kind + "-replacement-journal")
                    let pending = try PendingCloudReplacement.pending(root: journals)
                    if pending.isEmpty { continue }
                    guard pending.count == 1, let job = pending.first,
                          job.upload.endpoint == "cloud:" + profile.id, job.upload.name == "Renamed.txt"
                    else { throw CloudConnection.failure("cloud_changed") }
                    let original = try Data(contentsOf: root.appendingPathComponent(kind + "-local/Grüsse 日本語.txt"))
                    let replacement = try Data(contentsOf: root.appendingPathComponent(kind + "-local/Renamed.txt"))
                    guard original.count <= 4096, replacement.count <= 4096 else { throw CloudConnection.failure("cloud_limit") }
                    let client = transport.client(profile)
                    print("STEP \(kind): explicit recovery of the same saved replacement ID")
                    let result = try await PendingCloudReplacement.resume(job, client: client, root: journals)
                    let undo = try await PersistentOnlineUndo.replacement(client, record: result, account: client.accountIdentity())
                    guard let folder = try await client.children(of: nil).first(where: { $0.name == "Moved" && $0.isFolder }),
                          let published = try await client.children(of: folder.id).first(where: { $0.name == "Renamed.txt" }),
                          try Data(contentsOf: await client.download(published)) == replacement
                    else { throw CloudConnection.failure("cloud_changed") }
                    contexts.append(.init(profile: profile, fixture: fixture, original: original, replacement: replacement, undo: undo))
                    try JSONEncoder().encode(contexts).write(to: receiptFile, options: .atomic)
                    try PendingCloudReplacement.finish(job, root: journals)
                    print("PASS \(kind): same replacement recovered after actual timeout; exact new bytes and persistent Undo receipt")
                }
                guard !contexts.isEmpty else { throw CloudConnection.failure("cloud_invalid") }
                return
            } catch {
                let error = error as NSError
                let key = error.localizedDescription.range(of: #"^[a-z_]+$"#, options: .regularExpression) != nil ? error.localizedDescription : "redacted"
                print("FAIL owned replacement recovery (\(error.domain), \(error.code), \(key)); all journals retained")
                exit(1)
            }
        }
        if arguments[1] == "--inspect-owned-fixture" {
            do {
                let data = try Data(contentsOf: root.appendingPathComponent("OwnedProfiles.json"))
                guard data.count <= 64 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
                let profiles = try JSONDecoder().decode([String: CloudConnection].self, from: data)
                guard !profiles.isEmpty, profiles.count <= 2 else { throw CloudConnection.failure("cloud_invalid") }
                var report = [[String: String]]()
                for (kind, profile) in profiles.sorted(by: { $0.key < $1.key }) {
                    let prefix = "OpenCommander-LiveQA-20261027-"
                    let fixture = profile.root.split(separator: "/").last.map(String.init) ?? ""
                    guard ["drive", "dropbox"].contains(kind), profile.kind == kind, fixture.hasPrefix(prefix),
                          UUID(uuidString: String(fixture.dropFirst(prefix.count))) != nil else { throw CloudConnection.failure("cloud_invalid") }
                    let client = transport.client(profile)
                    let items = try await client.children(of: nil)
                    guard items.count <= 32 else { throw CloudConnection.failure("cloud_limit") }
                    var entries: [(String, OneDriveItem)] = items.map { ($0.name, $0) }
                    for folder in items where folder.isFolder && folder.name == "Moved" {
                        let children = try await client.children(of: folder.id)
                        guard children.count <= 32 else { throw CloudConnection.failure("cloud_limit") }
                        entries += children.map { ("Moved/" + $0.name, $0) }
                    }
                    for (path, item) in entries {
                        var entry = ["provider": kind, "path": path, "type": item.isFolder ? "directory" : "file"]
                        if !item.isFolder {
                            guard let size = item.size, size >= 0, size <= 4096 else { throw CloudConnection.failure("cloud_limit") }
                            let url = try await client.download(item), bytes = try Data(contentsOf: url)
                            entry["bytes"] = String(bytes.count)
                            entry["sha256"] = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                        }
                        report.append(entry)
                    }
                    print("PASS \(kind): owned fixture inspected read-only; no mutation retried")
                }
                try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: root.appendingPathComponent("OwnedInspection.json"), options: .atomic)
                return
            } catch {
                let failure = error as NSError
                print("FAIL read-only owned inspection (\(failure.domain), \(failure.code)); no mutation attempted")
                exit(1)
            }
        }
        if arguments[1] == "--undo-owned-replacements" {
            do {
                let file = root.appendingPathComponent("ReplacementContexts.json")
                let data = try Data(contentsOf: file)
                guard data.count <= 1024 * 1024 else { throw CloudConnection.failure("cloud_invalid") }
                let contexts = try JSONDecoder().decode([ReplacementContext].self, from: data)
                guard !contexts.isEmpty, contexts.count <= 2,
                      Set(contexts.map { $0.profile.kind }).count == contexts.count else { throw CloudConnection.failure("cloud_invalid") }
                for context in contexts {
                    let prefix = "OpenCommander-LiveQA-20261027-"
                    guard ["drive", "dropbox"].contains(context.profile.kind), context.fixture.hasPrefix(prefix),
                          UUID(uuidString: String(context.fixture.dropFirst(prefix.count))) != nil,
                          context.profile.root.split(separator: "/").last.map(String.init) == context.fixture,
                          context.original.count <= 4096, context.replacement.count <= 4096,
                          context.undo.current.name == "Renamed.txt" else { throw CloudConnection.failure("cloud_invalid") }
                    try context.undo.validate()
                    let client = transport.client(context.profile)
                    guard let folder = try await client.children(of: nil).first(where: { $0.name == "Moved" && $0.isFolder }),
                          let replaced = try await client.children(of: folder.id).first(where: { $0.name == "Renamed.txt" }),
                          try Data(contentsOf: await client.download(replaced)) == context.replacement
                    else { throw CloudConnection.failure("cloud_changed") }
                    print("PASS \(context.profile.kind): replacement survives a separate test process; new bytes exact")
                    _ = try await PersistentOnlineUndo.undo(context.undo, client: client)
                    guard let restored = try await client.children(of: folder.id).first(where: { $0.name == "Renamed.txt" }),
                          try Data(contentsOf: await client.download(restored)) == context.original
                    else { throw CloudConnection.failure("cloud_changed") }
                    print("PASS \(context.profile.kind): persisted replacement Undo restores exact original in a new process")
                }
                return
            } catch {
                let error = error as NSError
                let key = error.localizedDescription.range(of: #"^[a-z_]+$"#, options: .regularExpression) != nil ? error.localizedDescription : "redacted"
                print("FAIL owned replacement Undo (\(error.domain), \(error.code), \(key)); owned fixtures retained")
                exit(1)
            }
        }
        if ["--verify-owned-dropbox-deleted", "--verify-owned-dropbox-restored"].contains(arguments[1]) {
            do {
                let context = try JSONDecoder().decode(IndependentDeletionContext.self,
                    from: Data(contentsOf: root.appendingPathComponent("IndependentDeletionContext.json")))
                guard context.profile.kind == "dropbox", context.name == "DeleteDuringCopy.txt",
                      context.fixture.hasPrefix("OpenCommander-LiveQA-Delete-20261028-"),
                      UUID(uuidString: String(context.fixture.dropFirst("OpenCommander-LiveQA-Delete-20261028-".count))) != nil,
                      context.profile.root.split(separator: "/").last.map(String.init) == context.fixture,
                      context.bytes.count <= 4096 else { throw CloudConnection.failure("cloud_invalid") }
                let client = transport.client(context.profile)
                let listing = try await client.browserListing(of: nil)
                guard listing.cachedAt == nil else { throw CloudConnection.failure("cloud_changed") }
                let found = listing.items.first { $0.name == context.name }
                let prefix = ".OpenCommander-Recovery-"
                let retained = listing.items.filter {
                    $0.name.hasPrefix(prefix) && UUID(uuidString: String($0.name.dropFirst(prefix.count))) != nil
                }
                if arguments[1] == "--verify-owned-dropbox-deleted" {
                    guard found == nil, listing.items.count == 1, let recovery = retained.first,
                          try Data(contentsOf: await client.download(recovery)) == context.bytes else {
                        throw CloudConnection.failure("cloud_changed")
                    }
                    print("PASS fresh independent Dropbox listing: original absent and sole recovery object has exact test bytes")
                } else {
                    guard let found, retained.count <= 1, listing.items.count == 1 + retained.count,
                          try Data(contentsOf: await client.download(found)) == context.bytes else {
                        throw CloudConnection.failure("cloud_changed")
                    }
                    if let safetyCopy = retained.first {
                        guard try Data(contentsOf: await client.download(safetyCopy)) == context.bytes else {
                            throw CloudConnection.failure("cloud_changed")
                        }
                        print("OBSERVED Undo retained one additional exact safety copy")
                    }
                    print("PASS fresh independent Dropbox read: native Undo restored exact owned test bytes")
                }
                return
            } catch {
                let failure = error as NSError
                print("FAIL owned Dropbox verification (\(failure.domain), \(failure.code)); fixture retained")
                exit(1)
            }
        }
        if (["--resume-owned-cross", "--crash-owned-cross", "--verify-owned-cross-publication", "--undo-owned-cross"] + queuedReplacementPhases).contains(arguments[1]) {
            do { try await cross(arguments[1], root: root, transport: transport); return }
            catch {
                let error = error as NSError
                let key = error.localizedDescription.range(of: #"^[a-z_]+$"#, options: .regularExpression) != nil ? error.localizedDescription : "redacted"
                print("FAIL live cross-cloud phase (\(error.domain), \(error.code), \(key)); owned files/journals retained")
                exit(1)
            }
        }
        guard let defaults = UserDefaults(suiteName: "com.github.niklaus85.OpenCommander"),
              let data = defaults.data(forKey: CloudConnection.defaultsKey),
              let profiles = try? JSONDecoder().decode([CloudConnection].self, from: data) else {
            print("OPEN no existing direct-cloud navigation profiles"); exit(3)
        }
        if arguments[1] == "--prepare-owned-dropbox-delete" {
            do {
                let candidates = profiles.filter { $0.kind == "dropbox" }
                guard candidates.count == 1, let original = candidates.first else { throw CloudConnection.failure("cloud_invalid") }
                let fixture = "OpenCommander-LiveQA-Delete-20261028-" + UUID().uuidString
                let base = transport.client(original)
                guard !(try await base.children(of: nil)).contains(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(fixture) })
                else { throw CloudConnection.failure("cloud_changed") }
                try await base.createFolder(fixture, parent: nil)
                var profile = original
                profile.id = UUID().uuidString
                profile.root = [original.root, fixture].filter { !$0.isEmpty }.joined(separator: "/")
                let client = transport.client(profile)
                guard try await client.children(of: nil).isEmpty else { throw CloudConnection.failure("cloud_changed") }
                let name = "DeleteDuringCopy.txt"
                let bytes = Data("Owned independent Dropbox deletion fixture — Grüße 日本語 — \(fixture)\n".utf8)
                let source = root.appendingPathComponent(name)
                try bytes.write(to: source, options: .withoutOverwriting)
                try await client.upload(source, parent: nil)
                guard let item = try await client.children(of: nil).first(where: { $0.name == name }),
                      try Data(contentsOf: await client.download(item)) == bytes else { throw CloudConnection.failure("cloud_changed") }
                let context = IndependentDeletionContext(profile: profile, fixture: fixture, name: name, bytes: bytes)
                try JSONEncoder().encode(context).write(to: root.appendingPathComponent("IndependentDeletionContext.json"), options: .withoutOverwriting)
                print("PREPARED_OWNED_DROPBOX_DELETE " + fixture)
                print("PASS newly created Dropbox fixture uploaded and independently read exactly; no deletion yet")
                return
            } catch {
                let failure = error as NSError
                print("FAIL prepare owned Dropbox deletion (\(failure.domain), \(failure.code)); fixture retained")
                exit(1)
            }
        }
        if arguments[1] == "--confirm-existing-drive-binding" {
            // Explicit operator-only action following scoped human consent.
            // Never call from check-only or from any transfer test. Refuse an
            // ambiguous account selection rather than choosing the first one.
            let candidates = profiles.filter { $0.kind == "drive" }
            guard candidates.count == 1, let profile = candidates.first else {
                print("OPEN explicit confirmation requires exactly one existing Drive connection"); exit(3)
            }
            do {
                let before = try Data(contentsOf: URL(fileURLWithPath: profile.configPath))
                let preview = try CloudConfigurationLease.previewRebind(profile)
                let identity = try CloudConfigurationLease.confirmRebind(profile, preview: preview)
                guard try Data(contentsOf: URL(fileURLWithPath: profile.configPath)) == before,
                      try CloudConfigurationLease(profile).identity == identity else {
                    throw CloudConnection.failure("cloud_config_changed")
                }
                print("PASS explicitly authorized existing Drive binding confirmed; credentials unchanged, prior identities not reassigned")
                return
            } catch {
                let failure = error as NSError
                let key = failure.localizedDescription.range(of: #"^[a-z_]+$"#, options: .regularExpression) != nil ? failure.localizedDescription : "redacted"
                print("FAIL explicit binding confirmation (\(failure.domain), \(failure.code), \(key))"); exit(1)
            }
        }
        var available: [(String, CloudConnection)] = []
        var failures = 0
        var unavailable = 0
        let requestedProvider = ProcessInfo.processInfo.environment["OPENCOMMANDER_LIVE_REPLACEMENT_PROVIDER"] ?? "all"
        guard ["all", "drive", "dropbox"].contains(requestedProvider) else {
            print("Invalid explicitly selected live replacement provider"); exit(2)
        }
        let uploadCancellation = uploadCancellationModes.contains(arguments[1])
        let googleDeleteUndo = arguments[1] == "--run-owned-google-delete-undo"
        let selectedProvider: String
        if googleDeleteUndo { selectedProvider = "drive" }
        else if uploadCancellation { selectedProvider = arguments[1].hasSuffix("-drive") ? "drive" : "dropbox" }
        else { selectedProvider = arguments[1] == "--run-owned-replacement-roundtrip" ? requestedProvider : "all" }
        if selectedProvider != "all" { print("SCOPE " + selectedProvider + " only") }
        for kind in ["drive", "dropbox", "iclouddrive"] {
            if selectedProvider != "all" && kind != selectedProvider { continue }
            guard let profile = profiles.first(where: { $0.kind == kind }) else {
                print("OPEN \(kind): no configured direct connection"); continue
            }
            do {
                try profile.validate()
                let listing = try await transport.client(profile).browserListing(of: nil)
                guard listing.cachedAt == nil else { throw CloudConnection.failure("cloud_changed") }
                print("PASS \(kind): fresh existing-account listing; no new login")
                available.append((kind, profile))
            } catch {
                unavailable += 1
                let error = error as NSError
                let key = error.localizedDescription.range(of: #"^[a-z_]+$"#, options: .regularExpression) != nil ? error.localizedDescription : "redacted"
                print("OPEN \(kind): existing connection refused (\(error.domain), \(error.code), \(key)); no login attempted")
            }
        }
        guard !available.isEmpty else { exit(3) }
        guard unavailable == 0 else {
            print("OPEN configured account unavailable; no owned write tests started")
            exit(3)
        }
        guard arguments[1] != "--check-only" else { return }
        let crossMode = arguments[1].hasPrefix("--run-owned-cross-")
        if crossMode, !(available.contains(where: { $0.0 == "drive" }) && available.contains(where: { $0.0 == "dropbox" })) {
            print("OPEN live cross-cloud test needs both configured accounts"); exit(3)
        }
        let fixtureName = "OpenCommander-LiveQA-20261027-" + UUID().uuidString
        print("OWNED_REMOTE_FIXTURE " + fixtureName)
        var scoped: [String: CloudConnection] = [:]
        var replacements: [ReplacementContext] = []
        for (kind, original) in available {
            if crossMode && !["drive", "dropbox"].contains(kind) { continue }
            if arguments[1] == "--run-owned-replacement-roundtrip" && !["drive", "dropbox"].contains(kind) { continue }
            do {
                let base = transport.client(original)
                // A UUID name must not adopt an existing folder as our fixture.
                guard !(try await base.children(of: nil)).contains(where: { OneDriveConflictNames.key($0.name) == OneDriveConflictNames.key(fixtureName) })
                else { throw CloudConnection.failure("cloud_changed") }
                try await base.createFolder(fixtureName, parent: nil)
                var profile = original
                profile.id = UUID().uuidString
                profile.root = [original.root, fixtureName].filter { !$0.isEmpty }.joined(separator: "/")
                let client = transport.client(profile)
                guard try await client.children(of: nil).isEmpty else { throw CloudConnection.failure("cloud_changed") }
                print("STEP \(kind): new empty owned fixture ready")
                scoped[kind] = profile
                try JSONEncoder().encode(scoped).write(to: root.appendingPathComponent("OwnedProfiles.json"), options: .atomic)
                if uploadCancellation {
                    try await cancelPublishedUpload(profile, fixture: fixtureName, root: root,
                        replacing: arguments[1].hasPrefix("--run-owned-replacement-cancel-"))
                    continue
                }
                if crossMode { continue }
                let source = root.appendingPathComponent(kind + "-local", isDirectory: true)
                try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
                let file = source.appendingPathComponent("Grüsse 日本語.txt")
                let bytes = Data("OpenCommander owned live fixture — Grüße 日本語 👋\n".utf8)
                try bytes.write(to: file, options: .withoutOverwriting)
                try await client.upload(file, parent: nil)
                var items = try await client.children(of: nil)
                guard items.count == 1, let item = items.first, item.name == file.lastPathComponent else { throw CloudConnection.failure("cloud_changed") }
                let downloaded = try await client.download(item)
                guard try Data(contentsOf: downloaded) == bytes else { throw CloudConnection.failure("cloud_changed") }
                print("PASS \(kind): upload, fresh listing and exact Unicode download")
                try await client.createFolder("Moved", parent: nil)
                let folder = try await client.children(of: nil).first(where: { $0.name == "Moved" && $0.isFolder })
                guard let folder else { throw CloudConnection.failure("cloud_changed") }
                try await client.move(item, parent: folder.id, name: "Renamed.txt")
                items = try await client.children(of: folder.id)
                guard items.count == 1, let moved = items.first, moved.name == "Renamed.txt",
                      !(try await client.children(of: nil)).contains(where: { $0.name == file.lastPathComponent }) else { throw CloudConnection.failure("cloud_changed") }
                let movedDownload = try await client.download(moved)
                guard try Data(contentsOf: movedDownload) == bytes else { throw CloudConnection.failure("cloud_changed") }
                print("PASS \(kind): same-provider move/rename and exact read-back; owned fixture retained")
                if googleDeleteUndo {
                    guard let providerID = moved.providerID else { throw CloudConnection.failure("cloud_changed") }
                    let undo = try await PersistentOnlineUndo.cloudRecoveryDelete(client, item: moved)
                    let context = GoogleDeletionContext(profile: profile, fixture: fixtureName, bytes: bytes,
                                                        providerID: providerID, undo: undo)
                    try JSONEncoder().encode(context).write(to: root.appendingPathComponent("GoogleDeletionContext.json"),
                                                             options: .withoutOverwriting)
                    guard !(try await client.children(of: folder.id)).contains(where: { $0.name == "Renamed.txt" }) else {
                        throw CloudConnection.failure("cloud_changed")
                    }
                    print("PASS drive: Delete removed the visible name and saved the recovery receipt")
                }
                if arguments[1] == "--run-owned-replacement-roundtrip" {
                    let replacement = Data("New owned replacement — Grüße 日本語 👋\n".utf8)
                    let replacementSource = source.appendingPathComponent("Renamed.txt")
                    try replacement.write(to: replacementSource, options: .withoutOverwriting)
                    let journals = root.appendingPathComponent(kind + "-replacement-journal")
                    let job = try await PendingCloudReplacement.prepare(replacementSource, sourceLocation: replacementSource.path,
                        existing: moved, client: client, parent: folder.id, root: journals)
                    let saved = try PendingCloudReplacement.pending(root: journals)
                    guard saved.count == 1, saved[0].id == job.id else { throw CloudConnection.failure("cloud_changed") }
                    print("STEP \(kind): durable replacement intent saved for own file")
                    let result = try await PendingCloudReplacement.resume(saved[0], client: client, root: journals)
                    let undo = try await PersistentOnlineUndo.replacement(client, record: result, account: client.accountIdentity())
                    guard let published = try await client.children(of: folder.id).first(where: { $0.name == "Renamed.txt" }),
                          try Data(contentsOf: await client.download(published)) == replacement,
                          try Data(contentsOf: replacementSource) == replacement else { throw CloudConnection.failure("cloud_changed") }
                    replacements.append(.init(profile: profile, fixture: fixtureName, original: bytes, replacement: replacement, undo: undo))
                    try JSONEncoder().encode(replacements).write(to: root.appendingPathComponent("ReplacementContexts.json"), options: .atomic)
                    try PendingCloudReplacement.finish(saved[0], root: journals)
                    guard try PendingCloudReplacement.pending(root: journals).isEmpty else { throw CloudConnection.failure("cloud_changed") }
                    print("PASS \(kind): own existing file replaced exactly; original recovery and Undo receipt persisted")
                }
            } catch {
                failures += 1
                let error = error as NSError
                let key = error.localizedDescription.range(of: #"^[a-z_]+$"#, options: .regularExpression) != nil ? error.localizedDescription : "redacted"
                print("FAIL \(kind): owned fixture test (\(error.domain), \(error.code), \(key)); retained for diagnosis")
            }
        }
        if available.isEmpty { exit(3) }
        if failures > 0 { exit(1) }
        if crossMode {
            do {
                let reverse = arguments[1].hasSuffix("-dropbox-drive")
                guard let sourceProfile = scoped[reverse ? "dropbox" : "drive"],
                      let targetProfile = scoped[reverse ? "drive" : "dropbox"] else { throw CloudConnection.failure("cloud_invalid") }
                let bytes = Data("Own cross-cloud restart fixture — Grüße 日本語 👋\n".utf8)
                var context = CrossContext(source: sourceProfile, target: targetProfile, fixture: fixtureName, name: "CrossMove.txt", bytes: bytes)
                let local = root.appendingPathComponent(context.name)
                try bytes.write(to: local, options: .withoutOverwriting)
                let source = transport.client(sourceProfile), target = transport.client(targetProfile)
                try await source.upload(local, parent: nil)
                guard let item = try await source.children(of: nil).first(where: { $0.name == context.name }) else { throw CloudConnection.failure("cloud_changed") }
                guard try await target.children(of: nil).isEmpty,
                      try Data(contentsOf: await source.download(item)) == bytes else { throw CloudConnection.failure("cloud_changed") }
                let journals = root.appendingPathComponent("CrossJournal")
                if queuedReplacementModes.contains(arguments[1]) {
                    let previousBytes = Data("Previous owned cross-cloud target — \(fixtureName)\n".utf8)
                    let previousDirectory = root.appendingPathComponent("Previous")
                    try FileManager.default.createDirectory(at: previousDirectory, withIntermediateDirectories: false)
                    let previousLocal = previousDirectory.appendingPathComponent(context.name)
                    try previousBytes.write(to: previousLocal, options: .withoutOverwriting)
                    try await target.upload(previousLocal, parent: nil)
                    guard let previous = try await target.children(of: nil).first(where: { $0.name == context.name }),
                          let previousID = try CommanderProviderObjectID.capture(previous, client: target),
                          let sourceID = try CommanderProviderObjectID.capture(item, client: source),
                          try Data(contentsOf: await target.download(previous)) == previousBytes
                    else { throw CloudConnection.failure("cloud_changed") }
                    let job = try await PendingCrossCloudMove.prepare(item, source: source, target: target, parent: nil, name: context.name,
                        sourceLocation: "Live QA source", destinationLocation: "Live QA target", replacing: previous, root: journals)
                    context.replacement = .init(checkpoint: job.id, sourceID: sourceID, previousID: previousID, previousBytes: previousBytes)
                    print("PASS live queued replacement intent persisted; both original provider IDs and bytes verified")
                } else {
                    _ = try await PendingCrossCloudMove.prepare(item, source: source, target: target, parent: nil, name: context.name,
                        sourceLocation: "Live QA source", destinationLocation: "Live QA target", root: journals)
                    print("PASS live cross-cloud intent persisted; original exact and destination empty before process exit")
                }
                try JSONEncoder().encode(context).write(to: root.appendingPathComponent("CrossContext.json"), options: .withoutOverwriting)
            } catch {
                let error = error as NSError
                let key = error.localizedDescription.range(of: #"^[a-z_]+$"#, options: .regularExpression) != nil ? error.localizedDescription : "redacted"
                print("FAIL live cross-cloud prepare (\(error.domain), \(error.code), \(key)); owned fixtures retained")
                exit(1)
            }
        }
    }
}
