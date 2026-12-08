import Foundation
import CryptoKit
import Darwin

/// Actual native SDK/queue/session checkpoints with a controlled HTTPS provider.
/// No credentials, personal files or real account requests enter this driver.
@MainActor enum NativeChunkQueueQA {
    static let fragment = 10 * 327_680
    static let largeSize = 11 * 1024 * 1024
    static func require(_ value: @autoclosure () throws -> Bool, _ reason: String) throws {
        if try !value() { throw NSError(domain: reason, code: 1) }
    }
    static func wait(_ value: () -> Bool) async throws {
        for _ in 0..<12000 { if value() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        throw NSError(domain: "Native chunk test timeout", code: 1)
    }
    static func source(_ root: URL) throws -> URL {
        let source = root.appendingPathComponent("Original")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        try Data("small".utf8).write(to: source.appendingPathComponent(".done.txt"), options: .withoutOverwriting)
        let large = source.appendingPathComponent("Large.bin")
        guard FileManager.default.createFile(atPath: large.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let handle = try FileHandle(forWritingTo: large); defer { try? handle.close() }
        let block = Data((0..<65536).map { UInt8($0 % 251) })
        for _ in 0..<(largeSize / block.count) { try handle.write(contentsOf: block) }
        try handle.synchronize()
        return source
    }
    private struct CrashContext: Codable { let clientID: String; let checkpoint, queueID: UUID }
    private static func context(_ root: URL) throws -> CrashContext {
        let prefix = "OpenCommander-NativeChunkCrash-"
        guard root.path.hasPrefix("/private/tmp/" + prefix), UUID(uuidString: String(root.lastPathComponent.dropFirst(prefix.count))) != nil else { throw CloudConnection.failure("cloud_invalid") }
        let store = try CommanderPrivateStore(root.appendingPathComponent("context"))
        guard let data = try store.read("intent.json", maximum: 4096) else { throw CloudConnection.failure("cloud_invalid") }
        let value = try JSONDecoder().decode(CrashContext.self, from: data)
        guard UUID(uuidString: value.clientID) != nil else { throw CloudConnection.failure("cloud_invalid") }
        return value
    }
    static func child(_ root: URL) async throws {
        let value = try context(root), state = try GraphQueueState.reopen(root)
        GraphQueueProtocol.state = state; state.sessionPlaceholder = true; state.crashFragmentNumber = 2
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let client = OneDriveClient(clientID: value.clientID, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        client.uploadSessionDirectory = root.appendingPathComponent("sessions")
        let jobs = try PendingCloudUpload.pending(root: root.appendingPathComponent("uploads"))
        guard jobs.count == 1, let job = jobs.first, job.id == value.checkpoint, job.endpoint == value.clientID,
              job.name == "Original", job.source == root.appendingPathComponent("Original").path,
              job.parent == "b", job.nativeTreePublication == 1, job.moveIntent == nil else { throw CloudConnection.failure("cloud_invalid") }
        let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { value.clientID }, nativeBrowser: { _ in client })
        var roots = CloudTransferCheckpoints.Roots(); roots.uploads = root.appendingPathComponent("uploads")
        let executor = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"), recoverProgress: executor.recoverProgress, validateBindings: executor.validateBindings, execute: executor.execute)
        try require(queue.snapshot().count == 1 && queue.snapshot()[0].id == value.queueID && queue.snapshot()[0].request.checkpoint == job.id && queue.snapshot()[0].state == .paused, "Chunk child did not load original paused job")
        try queue.resume(value.queueID)
        try await wait { [.completed, .failed].contains(queue.snapshot()[0].state) }
        throw NSError(domain: "Chunk child did not reach committed fragment SIGKILL: " + String(describing: queue.snapshot()[0].failure), code: 1)
    }
    static func processCrash() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeChunkCrash-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let original = try source(root), content = try await RemoteContent.snapshotAsync(original)
        let initial = GraphQueueState(); GraphQueueProtocol.state = initial
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let id = UUID().uuidString
        let browser = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(), downloadFile: { try initial.download($0, below: root) })
        browser.uploadSessionDirectory = root.appendingPathComponent("sessions")
        let journals = root.appendingPathComponent("uploads")
        let job = try await PendingCloudUpload.prepare(original, source: original.path, client: browser, parent: "b", account: browser.accountIdentity(), nativeTreePublication: true, root: journals)
        let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { id }, nativeBrowser: { _ in browser })
        var roots = CloudTransferCheckpoints.Roots(); roots.uploads = journals
        let executor = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let request = try await executor.request(.upload(job)), queueRoot = root.appendingPathComponent("queue")
        var queue: CloudTransferQueue? = try .init(directory: queueRoot, validateBindings: executor.validateBindings, execute: executor.execute)
        let queueID = try queue!.enqueue(request)
        try queue!.control(queueID, .pause); try await wait { queue!.snapshot()[0].state == .paused }
        try require(initial.writes.isEmpty, "Chunk fixture mutated provider before child start")
        queue = nil
        do {
            let store = try CommanderPrivateStore(root.appendingPathComponent("context"))
            try store.write(JSONEncoder().encode(CrashContext(clientID: id, checkpoint: job.id, queueID: queueID)), name: "intent.json", maximum: 4096)
            initial.providerStore = try CommanderPrivateStore(root.appendingPathComponent("provider"))
            try initial.persist(); initial.providerStore = nil
        }
        let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--native-chunk-child", root.path]
        try child.run()
        for _ in 0..<1200 { if !child.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
        if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit(); throw NSError(domain: "Native chunk child timeout", code: 1) }
        child.waitUntilExit()
        try require(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "Native chunk child did not terminate at expected own SIGKILL")
        let state = try GraphQueueState.reopen(root); GraphQueueProtocol.state = state
        try require(try state.providerStore!.read("chunk-committed.txt", maximum: 100) == Data(String(2 * fragment).utf8), "Native chunk child did not persist accepted server offset")
        try require(state.uploads.count == 1 && state.uploads.values.first?.bytes.count == 2 * fragment, "Native chunk persisted server session lost accepted bytes")
        let frozen = try PendingCloudUpload.treeProgressSnapshot(job, root: journals)!
        try require(frozen.bytes == Int64(fragment + 5) && frozen.files == 1, "Actual chunk crash lost last acknowledged display hint")
        let cache = PendingCloudUpload.folder(job, root: journals).appendingPathComponent("tree-payloads")
        let cached = try fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.fileSizeKey]).first { (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) == largeSize }!
        let inode = (try fm.attributesOfItem(atPath: cached.path)[.systemFileNumber] as! NSNumber).uint64Value
        try fm.removeItem(at: cached)
        let fresh = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
        fresh.uploadSessionDirectory = root.appendingPathComponent("sessions")
        let restoredFactory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { id }, nativeBrowser: { _ in fresh })
        let restored = CloudTransferCheckpoints(roots: roots, client: restoredFactory.client, reservation: restoredFactory.storageReservations)
        queue = try .init(directory: queueRoot, recoverProgress: restored.recoverProgress, validateBindings: restored.validateBindings, execute: restored.execute)
        try require(queue!.snapshot()[0].state == .paused && queue!.snapshot()[0].id == queueID && queue!.snapshot()[0].progress.bytes >= frozen.bytes, "Actual chunk crash auto-restarted, changed job identity or lost durable progress")
        var minimum = Int64.max
        queue!.changed = { jobs, _, _ in if let value = jobs.first?.progress, value.total != nil { minimum = min(minimum, value.bytes) } }
        try queue!.resume(queueID); try await wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        try require(queue!.snapshot()[0].state == .completed, "Actual chunk crash recovery failed: " + String(describing: queue!.snapshot()[0].failure))
        print("MEASURE native chunk crash sessions=\(state.uploads.count) queriedOffsets=\(state.queriedUploadOffsets) minimumBytes=\(minimum) savedHint=\(frozen.bytes)")
        try require(state.uploads.count == 1 && state.queriedUploadOffsets.contains(2 * fragment) && minimum >= Int64(fragment + 5), "Actual chunk recovery restarted a session, ignored server range or reset progress")
        let relinked = (try fm.attributesOfItem(atPath: cached.path)[.systemFileNumber] as! NSNumber).uint64Value
        try require(relinked == inode, "Actual chunk cache recreation changed source fingerprint")
        let starts = state.uploads.values.first!.starts
        try require(starts == [0, fragment, 2 * fragment, 3 * fragment], "Actual chunk recovery replayed accepted fragments")
        guard case .cloud(let record) = try queue!.result(queueID)!.operations[0], let undo = record.undo else { throw CloudConnection.failure("cloud_changed") }
        let originalBytes = try await RemoteContent.snapshotAsync(original), remote = try await CommanderOnlineTools.contentSnapshot(fresh, item: fresh.metadata(undo.current.id))
        try require(originalBytes == content && remote == content, "Actual chunk crash changed source/destination bytes")
        let leftovers = try fm.contentsOfDirectory(at: fresh.uploadSessionDirectory!, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        try require(leftovers.isEmpty, "Actual chunk completion left capability checkpoint")
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
        try await restored.commitCompleted(queue!, id: queueID) { key, operations in _ = try history.acceptCloud(id: key, operations: operations) }
        try await restored.commitCompleted(queue!, id: queueID) { key, operations in _ = try history.acceptCloud(id: key, operations: operations) }
        _ = try await PersistentOnlineUndo.undo(undo, client: fresh.independentTransferClient())
        let retained = try await CommanderOnlineTools.contentSnapshot(fresh, item: fresh.metadata(undo.current.id))
        try require(retained == content && history.snapshot().history.count == 1 && !state.writes.contains("delete"), "Actual chunk recovery duplicated History or lost Undo bytes")
        print("PASS native large actual own-process SIGKILL after second accepted fragment: same paused queue job, saved progress, restored cache inode, one persisted server session, no duplicate ranges, exact11MiB source/destination/Undo and one History row; own fixture \(root.path)")
    }
    static func run() async throws {
        let fm = FileManager.default
        var displayFailures: [String] = [], sessionFailures: [String] = []
        for mode in ["pause-no-placeholder", "pause-placeholder", "missing-cache", "final-reply-lost", "expired-no-placeholder", "parent-swap-fragment"] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeChunks-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = try source(root), content = try await RemoteContent.snapshotAsync(source)
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            state.sessionPlaceholder = ["pause-placeholder", "missing-cache"].contains(mode)
            state.holdFragmentNumber = mode == "final-reply-lost" ? nil : 2
            state.holdFinalFragment = mode == "final-reply-lost"
            if mode == "parent-swap-fragment" { state.holdFragmentNumber = nil; state.swapParentAfterFragment = 1 }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let id = UUID().uuidString
            let browser = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(), downloadFile: { try state.download($0, below: root) })
            let sessionRoot = root.appendingPathComponent("sessions"); browser.uploadSessionDirectory = sessionRoot
            let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { id }, nativeBrowser: { _ in browser })
            var roots = CloudTransferCheckpoints.Roots(); roots.uploads = root.appendingPathComponent("uploads")
            let executor = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let job = try await PendingCloudUpload.prepare(source, source: source.path, client: browser, parent: "b", account: browser.accountIdentity(), nativeTreePublication: true, root: roots.uploads)
            let request = try await executor.request(.upload(job)), queueRoot = root.appendingPathComponent("queue")
            var queue: CloudTransferQueue? = try .init(directory: queueRoot, validateBindings: executor.validateBindings, execute: executor.execute)
            let queueID = try queue!.enqueue(request)
            try await wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
            if mode == "parent-swap-fragment" {
                try require(queue!.snapshot()[0].state == .failed && state.fragmentRequests == 1 && state.uploads.count == 1,
                    "Changed parent allowed another chunk or final publication")
                let unchanged = try await RemoteContent.snapshotAsync(source)
                try require(queue!.result(queueID) == nil && unchanged == content,
                    "Changed parent created completion evidence or changed source")
                state.restoreParent(); state.swapParentAfterFragment = nil
            } else {
                try require(state.countHeld() > 0, "Native large upload failed before fragment hold: " + String(describing: queue!.snapshot()[0].failure))
                try queue!.control(queueID, .pause); try await wait { queue!.snapshot()[0].state == .paused }
            }
            let paused = queue!.snapshot()[0].progress
            try require(paused.bytes >= Int64(fragment + 5) && paused.files == 1 && paused.fileTotal == 2 && paused.total == Int64(largeSize + 5), "Native chunk progress lost acknowledged or completed-file bytes")
            let frozen = try PendingCloudUpload.treeProgressSnapshot(job, root: roots.uploads)!
            if frozen.bytes < paused.bytes { displayFailures.append(mode) }
            let cache = PendingCloudUpload.folder(job, root: roots.uploads).appendingPathComponent("tree-payloads")
            let cached = try fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.fileSizeKey]).first { (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) == largeSize }!
            let inode = (try fm.attributesOfItem(atPath: cached.path)[.systemFileNumber] as! NSNumber).uint64Value
            if mode == "missing-cache" { try fm.removeItem(at: cached) }
            if mode == "expired-no-placeholder" { state.lock.withLock { state.expiredUploads.formUnion(state.uploads.keys) } }
            state.lock.withLock { state.holdFragmentNumber = nil; state.holdFinalFragment = false }
            queue = nil
            queue = try .init(directory: queueRoot, validateBindings: executor.validateBindings, execute: executor.execute)
            try require(queue!.snapshot()[0].id == queueID && queue!.snapshot()[0].state == (mode == "parent-swap-fragment" ? .failed : .paused), "Native chunk reopen changed job or restarted automatically")
            var minimum = Int64.max
            queue!.changed = { jobs, _, _ in
                if let progress = jobs.first?.progress, progress.total != nil { minimum = min(minimum, progress.bytes) }
            }
            try queue!.resume(queueID)
            try await wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
            try require(queue!.snapshot()[0].state == .completed, "Native chunk recovery failed: " + String(describing: queue!.snapshot()[0].failure))
            if mode != "expired-no-placeholder", minimum < paused.bytes { displayFailures.append(mode + "-during-resume") }
            let expectedSessions = mode == "expired-no-placeholder" ? 2 : 1
            try require(state.lock.withLock { state.uploads.count } == expectedSessions, "Native chunk resume created an unexpected session")
            if mode != "final-reply-lost" && mode != "expired-no-placeholder" {
                try require(state.lock.withLock { state.queriedUploadOffsets.contains((mode == "parent-swap-fragment" ? 1 : 2) * fragment) }, "Native chunk resume ignored server-confirmed offset")
            }
            if mode == "missing-cache" {
                let restored = (try fm.attributesOfItem(atPath: cached.path)[.systemFileNumber] as! NSNumber).uint64Value
                try require(inode == restored, "Recreated payload link changed session source fingerprint")
            }
            let final = queue!.snapshot()[0].progress
            try require(final.bytes == Int64(largeSize + 5) && final.total == final.bytes && final.files == 2 && final.fileTotal == 2, "Native chunk completion lost tree totals")
            guard case .cloud(let record) = try queue!.result(queueID)!.operations[0], let undo = record.undo else { throw CloudConnection.failure("cloud_changed") }
            let original = try await RemoteContent.snapshotAsync(source)
            let actual = try await CommanderOnlineTools.contentSnapshot(browser, item: browser.metadata(undo.current.id))
            try require(original == content && actual == content && undo.current.folderRetirement != nil, "Native large folder recovery changed source/destination bytes or lost ownership")
            let checkpoints = try fm.contentsOfDirectory(at: sessionRoot, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
            if !checkpoints.isEmpty { sessionFailures.append(mode) }
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
            try await executor.commitCompleted(queue!, id: queueID) { key, operations in _ = try history.acceptCloud(id: key, operations: operations) }
            _ = try await PersistentOnlineUndo.undo(undo, client: browser.independentTransferClient())
            let retired = try await browser.metadata(undo.current.id)
            let retained = try await CommanderOnlineTools.contentSnapshot(browser, item: retired)
            try require(retained == content && history.snapshot().history.count == 1 && state.lock.withLock { !state.writes.contains("delete") }, "Native large folder Undo lost bytes or duplicated History")
            print("MEASURE native large mode=\(mode) acknowledgedBytes=\(paused.bytes) savedDisplayBytes=\(frozen.bytes) resumedMinimum=\(minimum) sessionFilesAfterCommit=\(checkpoints.count)")
            print("PASS native large data \(mode):11MiB actual SDK chunks, server-range reconciliation, same queued job, exact source/destination, durable History and recoverable folder Undo; own fixture \(root.path)")
        }
        try require(displayFailures.isEmpty, "Native large progress lost persisted fragment bytes: " + displayFailures.joined(separator: ","))
        try require(sessionFailures.isEmpty, "Completed native upload left session capability checkpoints: " + sessionFailures.joined(separator: ","))
        try await processCrash()
        try await flatUploadReceipt()
        print("PASS native large progress/session lifecycle; simulated provider only, no real account")
    }

    static func flatUploadReceipt() async throws {
        let fm = FileManager.default
        for mode in ["fresh", "verify-retry", "verify-cancel", "verify-replacement",
                     "verify-metadata-revision", "verify-legacy-revision", "verify-content-revision",
                     "confirmed", "same-bytes-replacement", "expired", "final-reply-lost"] {
            let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-NativeFlatUpload-" + UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: root) }
            let original = try source(root).appendingPathComponent("Large.bin")
            let expected = try await RemoteContent.snapshotAsync(original)
            let state = GraphQueueState(); GraphQueueProtocol.state = state
            let verificationInterrupted = mode.hasPrefix("verify-")
            state.sessionPlaceholder = true
            state.holdFinalFragment = mode == "final-reply-lost"
            if mode != "fresh", !verificationInterrupted, !state.holdFinalFragment { state.holdFragmentNumber = 2 }
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [GraphQueueProtocol.self]
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            let id = UUID().uuidString
            let client = OneDriveClient(clientID: id, session: session, store: GraphQueueTokens(),
                downloadFile: { try state.download($0, below: root) })
            client.uploadSessionDirectory = root.appendingPathComponent("sessions")
            let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { id }, nativeBrowser: { _ in client })
            var roots = CloudTransferCheckpoints.Roots()
            roots.uploads = root.appendingPathComponent("uploads")
            let executor = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
            let job = try await PendingCloudUpload.prepare(original, source: original.path, client: client, parent: "b",
                account: client.accountIdentity(), root: roots.uploads)
            let request = try await executor.request(.upload(job))
            let journal = PendingCloudUpload.folder(job, root: roots.uploads)
            let acknowledgement = journal.appendingPathComponent("native-upload-confirmed.json")
            let receipt = journal.appendingPathComponent("receipt.json")
            if verificationInterrupted {
                state.afterDownload = { throw URLError(.timedOut) }
            }
            let queueRoot = root.appendingPathComponent("queue")
            var queue: CloudTransferQueue? = try .init(directory: queueRoot, reconcileCancellation: executor.reconcileCancellation,
                validateBindings: executor.validateBindings, execute: executor.execute)
            let jobID = try queue!.enqueue(request)
            if verificationInterrupted {
                try await wait { queue!.snapshot()[0].state == .failed }
                let sourceSize = try original.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)
                let acknowledgedSize = try PendingCloudUpload.acknowledgedFileSize(job, root: roots.uploads)
                try require(state.lock.withLock { state.downloadRequests } == 1 &&
                            fm.fileExists(atPath: acknowledgement.path) && !fm.fileExists(atPath: receipt.path) &&
                            acknowledgedSize == sourceSize,
                            "Expected only an acknowledgement after the readback timed out")
                let before = try await client.children(of: "b").filter { $0.name == original.lastPathComponent }
                try require(before.count == 1, "Upload must already be published before verification retry")
                queue = nil
                state.afterDownload = nil
                if ["verify-metadata-revision", "verify-legacy-revision", "verify-content-revision"].contains(mode) {
                    state.lock.withLock {
                        state.nodes[before[0].id]!.version += 1
                        if mode == "verify-content-revision" { state.nodes[before[0].id]!.data![0] ^= 1 }
                    }
                }
                if mode == "verify-legacy-revision" {
                    let store = try CommanderPrivateStore(journal)
                    var old = try JSONSerialization.jsonObject(with: Data(contentsOf: acknowledgement)) as! [String: Any]
                    old.removeValue(forKey: "contentRevision")
                    try store.write(JSONSerialization.data(withJSONObject: old), name: acknowledgement.lastPathComponent, maximum: 8192)
                }
                if mode == "verify-replacement" {
                    state.lock.withLock {
                        let published = state.nodes.removeValue(forKey: before[0].id)!
                        state.nodes["foreign-after-readback"] = .init(id: "foreign-after-readback", name: published.name,
                            parent: published.parent, data: published.data)
                    }
                }
                let reopened = try CloudTransferQueue(directory: queueRoot, reconcileCancellation: executor.reconcileCancellation,
                    validateBindings: executor.validateBindings, execute: executor.execute)
                if mode == "verify-cancel" { try reopened.control(jobID, .cancel) }
                else { try reopened.resume(jobID) }
                try await wait { [.completed, .failed, .cancelled].contains(reopened.snapshot()[0].state) }
                let after = try await client.children(of: "b").filter { $0.name == original.lastPathComponent }
                let result = try reopened.result(jobID)
                let retained = try await RemoteContent.snapshotAsync(original)
                try require(after.count == 1 && reopened.snapshot()[0].id == jobID && state.uploads.count == 1 &&
                            state.writes.filter({ $0 == "delete" }).isEmpty && retained == expected,
                            "Verification recovery must retain the source and never upload or remove a target")
                if mode == "verify-replacement" {
                    try require(result == nil && after[0].id == "foreign-after-readback" && state.downloadRequests == 1,
                                "Recovery must reject a same-byte replacement before reading it")
                } else if mode == "verify-content-revision" {
                    try require(result == nil && after[0].id == before[0].id && state.downloadRequests == 1,
                                "Recovery must refuse a changed content revision")
                } else if mode == "verify-legacy-revision" {
                    guard let result, case .cloud(let record) = result.operations.first else {
                        throw NSError(domain: "Legacy unchanged copy did not settle", code: 1)
                    }
                    try require(after[0].id == before[0].id && record.undo == nil && state.downloadRequests == 2,
                                "Legacy mismatched item revision can prove bytes but cannot authorize Undo")
                } else {
                    guard let result, case .cloud(let record) = result.operations.first, let undo = record.undo else {
                        throw NSError(domain: "Saved OneDrive acknowledgement did not recover Undo", code: 1)
                    }
                    try require(undo.current.id == before[0].id && after[0].id == before[0].id && undo.current.content == expected &&
                                state.downloadRequests == 2, "Recovery must verify the original object exactly once")
                }
                print("PASS native acknowledged flat Graph upload \(mode)")
                continue
            }
            if mode == "fresh" {
                try await wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
                let result = try queue!.result(jobID)
                let files = try await client.children(of: "b").filter { $0.name == original.lastPathComponent }
                guard let result, case .cloud(let record) = result.operations.first, let undo = record.undo else {
                    throw NSError(domain: "Fresh Graph upload has no Undo", code: 1)
                }
                try require(files.count == 1 && undo.current.id == files[0].id && undo.current.content == expected &&
                            state.lock.withLock { state.downloadRequests } == 1,
                            "Fresh upload must produce exactly one confirmed file, one readback, and one matching Undo")
                print("PASS native fresh flat Graph upload verifies its bytes once")
                continue
            }
            try await wait { state.countHeld() > 0 || queue!.snapshot()[0].state == .failed }
            try require(state.countHeld() == 1, "Flat upload never reached its held fragment")
            try queue!.control(jobID, .pause)
            try await wait { queue!.snapshot()[0].state == .paused }
            queue = nil
            state.lock.withLock {
                state.holdFragmentNumber = nil
                state.holdFinalFragment = false
                state.replaceCompletedChunkWithIdenticalFile = mode == "same-bytes-replacement"
                if mode == "expired" { state.expiredUploads.formUnion(state.uploads.keys) }
            }
            let resumed = try CloudTransferQueue(directory: queueRoot, validateBindings: executor.validateBindings, execute: executor.execute)
            try resumed.resume(jobID)
            try await wait { [.completed, .failed].contains(resumed.snapshot()[0].state) }
            let result = try resumed.result(jobID)
            try require(resumed.snapshot()[0].id == jobID && state.uploads.count == 1, "Flat recovery changed either the job or the upload session")
            let observed = try await client.children(of: "b").filter { $0.name == original.lastPathComponent }
            try require(observed.count == 1, "Flat recovery changed the number of visible files")
            let originalAfter = try await RemoteContent.snapshotAsync(original)
            try require(originalAfter == expected, "Flat upload changed the original")
            switch mode {
            case "confirmed":
                guard let result, case .cloud(let record) = result.operations.first, let undo = record.undo else {
                    throw NSError(domain: "Confirmed resumed upload has no Undo", code: 1)
                }
                try require(state.queriedUploadOffsets.contains(2 * fragment) && undo.current.id == observed[0].id,
                    "Resume offset or verified final object ID was lost")
                try require(state.lock.withLock { state.downloadRequests } == 2,
                    "Expected one placeholder read and one complete read of the confirmed upload")
                let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
                try await executor.commitCompleted(resumed, id: jobID) { key, operations in
                    _ = try history.acceptCloud(id: key, operations: operations)
                }
                let readback = try await CommanderOnlineTools.contentSnapshot(client, item: observed[0])
                let beforeUndo = state.lock.withLock { state.downloadRequests }
                _ = try await PersistentOnlineUndo.undo(undo, client: client.independentTransferClient())
                let remaining = try await client.children(of: "b")
                let afterUndo = try await RemoteContent.snapshotAsync(original)
                try require(history.snapshot().history.count == 1 && readback == expected && state.downloadRequests == beforeUndo + 1 &&
                            afterUndo == expected && state.writes.filter({ $0 == "delete" }).count == 1 &&
                            !remaining.contains(where: { $0.id == undo.current.id || $0.name == original.lastPathComponent }),
                    "Undo lost the file or failed to retire the owned destination")
            case "same-bytes-replacement":
                let remote = try await CommanderOnlineTools.contentSnapshot(client, item: observed[0])
                try require(result == nil && observed[0].id == "same-bytes-foreign-file" && remote == expected,
                    "Readback adopted or changed the same-byte foreign replacement")
            case "expired":
                try require(result == nil && state.fragmentRequests == 2 && observed[0].size == 0,
                    "Expired session replaced or claimed the visible placeholder")
            default:
                guard let result, case .cloud(let record) = result.operations.first else {
                    throw NSError(domain: "Lost final response could not reconcile completed bytes", code: 1)
                }
                let remote = try await CommanderOnlineTools.contentSnapshot(client, item: observed[0])
                try require(record.undo == nil && remote == expected, "Lost final response granted an unproven Undo")
            }
            print("PASS native resumed flat Graph upload \(mode)")
        }
    }
}
