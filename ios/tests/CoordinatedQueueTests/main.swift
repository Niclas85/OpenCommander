import Foundation
import Darwin

private struct Failure: Error { let message: String }
private func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
    if !value() { throw Failure(message: message) }
}
@MainActor private func wait(timeout: TimeInterval = 10, line: UInt = #line, _ predicate: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if predicate() { return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    throw Failure(message: "timed out at line \(line) after \(timeout) seconds")
}
private final class Gate {
    private let condition = NSCondition()
    private var opened = false
    private var arrived = false
    var entered: Bool { condition.lock(); defer { condition.unlock() }; return arrived }
    func block() {
        condition.lock(); arrived = true
        while !opened { condition.wait() }
        condition.unlock()
    }
    func release() { condition.lock(); opened = true; condition.broadcast(); condition.unlock() }
}
private final class ResolutionCounts {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    func hit(_ path: String) { lock.lock(); counts[path, default: 0] += 1; lock.unlock() }
    func count(_ path: String) -> Int { lock.lock(); defer { lock.unlock() }; return counts[path] ?? 0 }
}
private final class PublicationFault {
    private let lock = NSLock()
    private var enabled = false
    func set(_ value: Bool) { lock.lock(); enabled = value; lock.unlock() }
    func check() throws {
        lock.lock(); defer { lock.unlock() }
        if enabled { throw POSIXError(.ENOSPC) }
    }
}
@MainActor private final class CloudHarness {
    var started: [UUID] = []
    var pending: [UUID: CheckedContinuation<CloudTransferQueue.Result, Error>] = [:]
    func run(_ request: CloudTransferQueue.Request, _ report: @escaping @MainActor (CloudTransferQueue.Progress) -> Void) async throws -> CloudTransferQueue.Result {
        started.append(request.checkpoint)
        return try await withCheckedThrowingContinuation { pending[request.checkpoint] = $0 }
    }
    func complete(_ request: CloudTransferQueue.Request) {
        pending.removeValue(forKey: request.checkpoint)?.resume(returning: .init(operations: [
            .cloud(record: .init(action: "copy", source: request.source, destination: request.destination))]))
    }
    func stop(_ request: CloudTransferQueue.Request) {
        pending.removeValue(forKey: request.checkpoint)?.resume(throwing: CancellationError())
    }
}
@MainActor private func request(_ name: String, writing: [URL] = []) throws -> CloudTransferQueue.Request {
    .init(kind: .upload, checkpoint: UUID(), bindings: [.init(endpoint: "fixture", account: "fixture-account")],
          source: "synthetic:/" + name, destination: "synthetic:/target/" + name,
          remote: [.init(namespace: "fixture-storage", components: [name], writing: true)],
          local: try writing.map { try .init($0, writing: true) })
}
@main private struct Main {
    @MainActor static func main() async {
        setbuf(stdout, nil)
        do { try await run() }
        catch { fputs("FAIL \(error)\n", stderr); exit(1) }
    }
    @MainActor static func run() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-CoordinatedQueue-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        print("COORDINATED_QUEUE_FIXTURE \(root.path)")
        var passed = 0
        func pass(_ text: String) { passed += 1; print("PASS " + text) }
        if let path = ProcessInfo.processInfo.environment["OPENCOMMANDER_WEBDAV_TEST_MOUNT"] {
            let mount = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            let marker = try Data(contentsOf: mount.appendingPathComponent("WebDAV-Fixture.txt"))
            try check((mount.path.hasPrefix("/private/tmp/oc-webdav-final.") || mount.path.hasPrefix("/tmp/oc-webdav-final.")) &&
                      NASExclusiveCopy.isWebDAV(mount) && marker == Data("WebDAV local test\n".utf8),
                      "Expected an isolated WebDAV test mount")
            let folder = mount.appendingPathComponent("Queue-" + UUID().uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: folder) }
            let source = folder.appendingPathComponent("Test.txt")
            let original = Data("recoverable WebDAV file".utf8)
            let occupant = Data("independent new file".utf8)
            try original.write(to: source)
            let queue = DurableTransferQueue(directory: root.appendingPathComponent("webdav-queue"))
            var jobs: [DurableTransferQueue.Job] = []
            queue.changed = { rows, _, _ in jobs = rows }
            queue.enqueueDeletion(source: source, toTrash: false)
            try await wait(timeout: 20) { jobs.first.map { [.completed, .failed].contains($0.state) } == true }
            try check(jobs[0].state == .completed, "WebDAV deletion failed: \(jobs[0].errorKey ?? "unknown")")
            guard let undo = try DurableTransferQueue.completion(jobs[0]) else { throw Failure(message: "Missing WebDAV undo receipt") }
            let retained = try Data(contentsOf: undo.destination)
            try check(!SafeFileOperations.exists(source) && retained == original, "WebDAV delete lost the original")
            try occupant.write(to: source)
            guard case .failure = Result(catching: { try undo.undo(move: true) }) else {
                throw Failure(message: "WebDAV undo replaced a new file")
            }
            let unchanged = try Data(contentsOf: source)
            try check(unchanged == occupant, "WebDAV undo changed an independent file")
            try fm.removeItem(at: source)
            try undo.undo(move: true)
            let restored = try Data(contentsOf: source)
            try check(restored == original, "WebDAV undo did not restore the original bytes")
            pass("generic WebDAV queued deletion and undo preserve file bytes and refuse a name conflict")
        }
        do {
            let pool = CommanderTransferCoordinator(limit: 3)
            pool.register(.cloud, wake: {})
            pool.register(.local, wake: {})
            let mount = root.appendingPathComponent("pCloud mount")
            let other = root.appendingPathComponent("Unrelated provider")
            let transfer = CommanderTransferCoordinator.Key(owner: .cloud, id: UUID())
            let trash = CommanderTransferCoordinator.Key(owner: .cloud, id: UUID())
            let overlapping = CommanderTransferCoordinator.Key(owner: .local, id: UUID())
            let localRead = CommanderTransferCoordinator.Claim(local: .init(reading: [mount.appendingPathComponent("file.txt")]))
            let pCloudTrash = CommanderTransferCoordinator.Claim(local: .init(writing: [mount]))
            try check(pool.acquire(transfer, claim: .init(local: .init(writing: [other]))),
                      "Failed to start unrelated cloud transfer")
            try check(pool.acquire(overlapping, claim: localRead) && !pool.acquire(trash, claim: pCloudTrash),
                      "Online trash was admitted while a mounted alias was in use")
            pool.release(overlapping)
            try check(pool.acquire(trash, claim: pCloudTrash) && !pool.acquire(overlapping, claim: localRead),
                      "Online trash did not run beside unrelated work or protect the mounted alias")
            pool.release(trash)
            pool.release(transfer)
            pass("pCloud trash can coexist with unrelated cloud work while protecting locally mounted aliases")
        }
        do {
            let target = root.appendingPathComponent("Prepared target", isDirectory: true)
            let retained = root.appendingPathComponent("Original target", isDirectory: true)
            let source = root.appendingPathComponent("Prepared source.txt")
            let destination = target.appendingPathComponent(source.lastPathComponent)
            let bytes = Data("original content".utf8)
            let untouched = Data("unrelated destination occupant".utf8)
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            try bytes.write(to: source)
            let chosen = try DurableTransferQueue.DestinationDirectory(at: target)
            try fm.moveItem(at: target, to: retained)
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            try untouched.write(to: destination)
            let queue = DurableTransferQueue(directory: root.appendingPathComponent("Prepared target queue"))
            var jobs: [DurableTransferQueue.Job] = []
            queue.changed = { rows, _, _ in jobs = rows }
            queue.enqueue(source: source, destination: destination, move: true, replace: true, preparedDirectory: chosen)
            try await wait { jobs.first?.state == .failed }
            let prior = jobs[0]
            try check(prior.errorKey == "transfer_destination_changed" && prior.completionRecord == nil,
                      "The prepared destination was rebound to the replacement")
            let unchanged = try Data(contentsOf: destination)
            let keptSource = try Data(contentsOf: source)
            try check(unchanged == untouched && keptSource == bytes, "A rejected move changed a file")
            let other = root.appendingPathComponent("Replacement target", isDirectory: true)
            try fm.moveItem(at: target, to: other)
            try fm.moveItem(at: retained, to: target)
            queue.control(prior.id, .proceed)
            try await wait { jobs.first?.state == .completed }
            let final = jobs[0]
            let moved = try Data(contentsOf: destination)
            let otherBytes = try Data(contentsOf: other.appendingPathComponent(source.lastPathComponent))
            try check(final.id == prior.id && final.completionRecord != nil && moved == bytes && otherBytes == untouched,
                      "Retry did not preserve the prepared target and the independent occupant")
            pass("prepared directory rejects a replaced destination and the same move resumes on the original")
        }
        do {
            let base = root.appendingPathComponent("local-tree-planning")
            let source = base.appendingPathComponent("Source"), target = base.appendingPathComponent("Target")
            try fm.createDirectory(at: source, withIntermediateDirectories: true)
            let bytes = Data("planning fixture".utf8)
            for index in 0..<16 { try bytes.write(to: source.appendingPathComponent("\(index).txt")) }
            let journal = base.appendingPathComponent("queue")
            let persistedPlanning = DispatchSemaphore(value: 0)
            let queue = DurableTransferQueue(directory: journal, storePublicationCheckpoint: {
                let pending = try fm.contentsOfDirectory(at: journal, includingPropertiesForKeys: nil)
                    .first { $0.lastPathComponent.hasPrefix(".jobs-") && $0.pathExtension == "tmp" }
                guard let pending,
                      let snapshot = try JSONSerialization.jsonObject(with: Data(contentsOf: pending)) as? [String: Any],
                      let job = (snapshot["jobs"] as? [[String: Any]])?.first,
                      job["workPhase"] as? String == "planning", job["staging"] == nil,
                      (job["plannedFiles"] as? Int ?? 0) > 0,
                      (job["activeElapsedCheckpoint"] as? Double ?? 0) > 0 else { return }
                persistedPlanning.signal()
            })
            var observedPlanning = false
            var state: DurableTransferQueue.State?
            queue.changed = { jobs, _, _ in
                guard let job = jobs.first else { return }
                if job.state == .running, job.workPhase == .planning, (job.plannedFiles ?? 0) > 0 {
                    observedPlanning = true
                }
                state = job.state
            }
            // A fresh APFS copy can clone before the first planning callback.
            // A move always inventories the tree before staging on every volume.
            queue.enqueue(source: source, destination: target, move: true)
            try await wait { state == .completed || state == .failed }
            try check(state == .completed && observedPlanning, "the queue did not publish planning progress for the local tree")
            try check(persistedPlanning.wait(timeout: .now()) == .success,
                      "planning elapsed time was not checkpointed before creating a copy stage")
            let copied = try Data(contentsOf: target.appendingPathComponent("15.txt"))
            try check(copied == bytes, "the queue did not copy the planned tree")
            pass("local tree queue saves elapsed planning progress before creating a copy stage, then copies exact bytes")
        }
        do {
            let base = root.appendingPathComponent("mixed")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt"), destination = base.appendingPathComponent("Target.txt")
            try Data(repeating: 65, count: 128 * 1024).write(to: source)
            let pool = CommanderTransferCoordinator(limit: 2), gate = Gate(), harness = CloudHarness()
            let local = DurableTransferQueue(directory: base.appendingPathComponent("local"), coordinator: pool,
                                             controlCheckpoint: { _ in gate.block() })
            var jobs: [DurableTransferQueue.Job] = []
            local.changed = { value, _, _ in jobs = value }
            local.enqueue(source: source, destination: destination)
            try await wait { jobs.count == 1 }
            try check(!gate.entered && pool.activeCount == 0, "local started before cloud restored ownership")
            let cloud = try CloudTransferQueue(directory: base.appendingPathComponent("cloud"), limit: 4,
                                               coordinator: pool, validateBindings: { _ in }, execute: harness.run)
            try await wait { gate.entered && pool.activeCount == 1 }
            let a = try request("A"), conflict = try request("B", writing: [source]), bypass = try request("C")
            let aID = try cloud.enqueue(a), bID = try cloud.enqueue(conflict), cID = try cloud.enqueue(bypass)
            try await wait { harness.started == [a.checkpoint] && pool.activeCount == 2 }
            try cloud.control(aID, .pause)
            try await Task.sleep(nanoseconds: 50_000_000)
            try check(pool.activeCount == 2 && harness.started == [a.checkpoint], "Pause freed a live worker slot")
            harness.stop(a)
            try await wait { harness.started == [a.checkpoint, bypass.checkpoint] }
            try check(cloud.snapshot().first { $0.id == bID }?.waitingForPaths == true, "cross-queue source conflict not displayed")
            try check(cloud.snapshot().first { $0.id == bID }?.blockingTransferIDs == [jobs[0].id.uuidString], "cloud wait did not identify exact local worker")
            try check(cloud.snapshot().first { $0.id == cID }?.blockingTransferIDs == [], "running independent job retained wait owner")
            try check(pool.activeCount == 2, "independent bypass exceeded common limit")
            pool.setLimit(1)
            try check(pool.activeCount == 2, "limit reduction falsely ended a worker")
            harness.complete(bypass)
            try await wait { cloud.snapshot().first { $0.id == cID }?.state == .completed }
            try check(pool.activeCount == 1 && !harness.started.contains(conflict.checkpoint), "blocked cloud writer started against local reader")
            gate.release()
            try await wait { jobs.first?.state == .completed && harness.started.contains(conflict.checkpoint) }
            try check(pool.activeCount == 1 && (try? Data(contentsOf: destination)) == (try? Data(contentsOf: source)), "copy failed or shared cap lost")
            harness.complete(conflict)
            try await wait { cloud.snapshot().first { $0.id == bID }?.state == .completed && pool.activeCount == 0 }
            try cloud.resume(aID)
            try await wait { harness.started.filter { $0 == a.checkpoint }.count == 2 }
            try cloud.control(aID, .cancel)
            try check(pool.activeCount == 1, "Cancel freed a live cloud worker")
            harness.stop(a)
            try await wait { pool.activeCount == 0 && cloud.snapshot().first { $0.id == aID }?.state == .cancelled }
            pass("actual local/cloud queues: restore barrier, hard combined cap, Pause/Cancel acknowledged by real worker, path conflict and independent bypass, reduced limit drains safely")
        }
        do {
            let base = root.appendingPathComponent("live-parallelism")
            let localState = base.appendingPathComponent("local"), cloudState = base.appendingPathComponent("cloud")
            let harness = CloudHarness()
            do {
                let legacy = try CloudTransferQueue(directory: cloudState, validateBindings: { _ in }, execute: harness.run)
                try legacy.setLimit(1)
            }
            do {
                let pool = CommanderTransferCoordinator(limit: 2)
                let local = DurableTransferQueue(directory: localState, coordinator: pool)
                let cloud = try CloudTransferQueue(directory: cloudState, coordinator: pool, validateBindings: { _ in }, execute: harness.run)
                var displayedLimit = 0
                cloud.changed = { _, limit, _ in displayedLimit = limit }
                local.setLimit(1)
                try await wait { pool.limit == 1 }
                let requests = try (1...5).map { try request("Parallel-\($0)") }
                for job in requests { try cloud.enqueue(job) }
                try await wait { harness.started.count == 1 }
                try check(pool.activeCount == 1 && displayedLimit == 1, "Shared limit of one not applied")
                local.setLimit(4)
                try await wait { harness.started.count == 4 }
                try check(pool.activeCount == 4 && displayedLimit == 4,
                          "Old cloud queue limit prevented the new shared selection")
                local.setLimit(2)
                try await wait { pool.limit == 2 }
                try check(pool.activeCount == 4, "Lowering the shared limit interrupted running jobs")
                for job in requests.prefix(2) { harness.complete(job) }
                try await wait { pool.activeCount == 2 }
                try check(harness.started.count == 4, "A fifth job started before a slot became available")
                harness.complete(requests[2])
                try await wait { harness.started.count == 5 }
                harness.complete(requests[3]); harness.complete(requests[4])
                try await wait { pool.activeCount == 0 }
            }
            let restoredPool = CommanderTransferCoordinator(limit: 4)
            let restoredLocal = DurableTransferQueue(directory: localState, coordinator: restoredPool)
            let restoredCloud = try CloudTransferQueue(directory: cloudState, coordinator: restoredPool, validateBindings: { _ in }, execute: harness.run)
            withExtendedLifetime((restoredLocal, restoredCloud)) {
                precondition(restoredPool.limit == 2)
            }
            pass("shared selector drives 1 → 4 → 2 workers despite a legacy cloud limit; running jobs drain and restart retains the shared selection")
        }
        do {
            let base = root.appendingPathComponent("local-pause-all-overlap")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt"), middle = base.appendingPathComponent("Middle.txt")
            let target = base.appendingPathComponent("Target.txt"), state = base.appendingPathComponent("queue")
            let bytes = Data("paused copy source and dependent copy".utf8), gate = Gate()
            try bytes.write(to: source)
            func open() -> DurableTransferQueue {
                .init(directory: state, coordinator: CommanderTransferCoordinator(limit: 1, owners: [.local]),
                      controlCheckpoint: { _ in gate.block() })
            }
            var local: DurableTransferQueue? = open()
            var jobs: [DurableTransferQueue.Job] = []
            local!.changed = { value, _, error in precondition(error == nil); jobs = value }
            local!.enqueue(source: source, destination: middle)
            try await wait { gate.entered }
            local!.enqueue(source: middle, destination: target)
            try await wait { jobs.count == 2 }
            local!.controlAll(.pause)
            try await wait { jobs[0].requestedControl == "pause" && jobs[1].state == .paused }
            gate.release()
            try await wait { jobs.allSatisfy { $0.state == .paused } }
            try check(jobs[0].retainsRecoveryPaths && !jobs[1].retainsRecoveryPaths,
                      "Pause all reserved a path for a never-started local copy")
            local = nil; local = open()
            local!.changed = { value, _, error in precondition(error == nil); jobs = value }
            jobs = []; local!.refresh()
            try await wait { jobs.count == 2 && jobs.allSatisfy { $0.state == .paused } }
            try check(jobs[0].retainsRecoveryPaths && !jobs[1].retainsRecoveryPaths, "Local queue reopen changed path ownership")
            local!.controlAll(.proceed)
            try await wait { jobs.allSatisfy { $0.state == .completed } }
            try check((try? Data(contentsOf: middle)) == bytes && (try? Data(contentsOf: target)) == bytes,
                      "Resumed local copies lost bytes or ran before the source was available")
            pass("Pause all and cold Resume all serialize overlapping local copies, with exact final bytes")
        }
        do {
            let base = root.appendingPathComponent("local-full-slots")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt")
            let active = base.appendingPathComponent("Active.txt")
            let independent = base.appendingPathComponent("Independent.txt")
            let dependent = base.appendingPathComponent("Dependent.txt")
            let bytes = Data("owned throughput-slot fixture".utf8), gate = Gate()
            try bytes.write(to: source)
            let pool = CommanderTransferCoordinator(limit: 1, owners: [.local])
            let local = DurableTransferQueue(directory: base.appendingPathComponent("queue"), coordinator: pool,
                                             controlCheckpoint: { _ in gate.block() })
            var jobs: [DurableTransferQueue.Job] = []
            local.changed = { jobs = $0; precondition($2 == nil) }
            local.setLimit(1)
            local.enqueue(source: source, destination: active)
            try await wait { gate.entered && jobs.first?.state == .running }
            local.enqueue(source: source, destination: independent)
            local.enqueue(source: active, destination: dependent)
            try await wait { jobs.count == 3 }
            try check(jobs[1].state == .queued && jobs[1].statusKey == "transfer_queued" &&
                      jobs[1].blockingTransferIDs?.isEmpty == true && jobs[1].reservationSnapshot == nil,
                      "unresolved independent job falsely named path blockers while the only slot was full")
            try check(jobs[2].state == .queued && jobs[2].statusKey == "transfer_waiting_paths" &&
                      jobs[2].blockingTransferIDs == [jobs[0].id.uuidString], "known lexical overlap stopped naming its blocker")
            gate.release()
            try await wait { jobs.allSatisfy { $0.state == .completed } }
            try check((try? Data(contentsOf: independent)) == bytes && (try? Data(contentsOf: dependent)) == bytes,
                      "slot and dependency test did not preserve both destinations")
            pass("full slots display independent waiting while known path overlap keeps its blocker; both copies complete")
        }
        do {
            let base = root.appendingPathComponent("paused")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt"), target = base.appendingPathComponent("Target.txt")
            try Data(repeating: 66, count: 32 * 1024).write(to: source)
            let pool = CommanderTransferCoordinator(limit: 2), gate = Gate(), harness = CloudHarness()
            let local = DurableTransferQueue(directory: base.appendingPathComponent("local"), coordinator: pool, controlCheckpoint: { _ in gate.block() })
            let cloud = try CloudTransferQueue(directory: base.appendingPathComponent("cloud"), coordinator: pool, validateBindings: { _ in }, execute: harness.run)
            var jobs: [DurableTransferQueue.Job] = []
            local.changed = { value, _, _ in jobs = value }
            local.enqueue(source: source, destination: target)
            try await wait { gate.entered && jobs.first?.state == .running }
            let id = jobs[0].id
            local.control(id, .pause); gate.release()
            try await wait { jobs.first?.state == .paused && pool.activeCount == 0 }
            let r = try request("blocked-paused", writing: [target])
            let cloudID = try cloud.enqueue(r)
            try check(cloud.snapshot().first?.waitingForPaths == true && harness.started.isEmpty, "paused local released its paths")
            local.control(id, .cancel)
            try await wait { harness.started == [r.checkpoint] }
            harness.complete(r)
            try await wait { cloud.snapshot().first { $0.id == cloudID }?.state == .completed && pool.activeCount == 0 }
            try check((try? Data(contentsOf: source)) == Data(repeating: 66, count: 32 * 1024), "paused/cancelled copy changed source")
            pass("paused local checkpoint reserves destination without slot; explicit Cancel releases path and wakes cloud peer")
        }
        do {
            let base = root.appendingPathComponent("delete-proof")
            let directory = base.appendingPathComponent("Folder"), child = directory.appendingPathComponent("Child.txt")
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("own delete-proof fixture".utf8).write(to: child)
            let pool = CommanderTransferCoordinator(limit: 2), gate = Gate(), harness = CloudHarness()
            let local = DurableTransferQueue(directory: base.appendingPathComponent("local"), coordinator: pool, controlCheckpoint: { _ in gate.block() })
            let cloud = try CloudTransferQueue(directory: base.appendingPathComponent("cloud"), coordinator: pool, validateBindings: { _ in }, execute: harness.run)
            var jobs: [DurableTransferQueue.Job] = []
            local.changed = { value, _, _ in jobs = value }
            local.enqueueDeletion(source: directory, toTrash: false)
            try await wait { gate.entered && jobs.count == 1 }
            let r = try request("delete-conflict", writing: [child])
            let id = try cloud.enqueue(r)
            try check(pool.activeCount == 1 && harness.started.isEmpty, "directory proof did not reserve subtree")
            local.control(jobs[0].id, .cancel)
            try await wait { jobs.first?.state == .cancelled }
            try check(pool.activeCount == 1 && harness.started.isEmpty, "cancelling queued deletion released still-running proof")
            gate.release()
            try await wait { harness.started == [r.checkpoint] }
            harness.complete(r)
            try await wait { cloud.snapshot().first { $0.id == id }?.state == .completed && pool.activeCount == 0 }
            try check((try? Data(contentsOf: child)) == Data("own delete-proof fixture".utf8), "cancelled proof deleted fixture")
            pass("actual directory deletion proof owns slot and subtree until returned, including after queued deletion cancellation")
        }
        do {
            let base = root.appendingPathComponent("corrupt-local")
            try fm.createDirectory(at: base, withIntermediateDirectories: true)
            try Data("broken".utf8).write(to: base.appendingPathComponent("copy-jobs-v1.json"))
            let pool = CommanderTransferCoordinator(limit: 2), harness = CloudHarness()
            let local = DurableTransferQueue(directory: base, coordinator: pool)
            let cloud = try CloudTransferQueue(directory: root.appendingPathComponent("cloud-blocked"), coordinator: pool, validateBindings: { _ in }, execute: harness.run)
            _ = try cloud.enqueue(request("cannot-ignore-corrupt-peer"))
            try await Task.sleep(nanoseconds: 50_000_000)
            try check(harness.started.isEmpty && pool.activeCount == 0, "cloud started before corrupt peer reservations were known")
            withExtendedLifetime(local) {}
            pass("corrupt local store never opens startup barrier for peer cloud mutations")
        }
        do {
            let base = root.appendingPathComponent("restored-failure")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt"), target = base.appendingPathComponent("Target.txt")
            try Data("own restored reservation".utf8).write(to: source)
            let r = try request("failed-restored", writing: [target]), store = base.appendingPathComponent("cloud")
            var first: CloudTransferQueue? = try .init(directory: store, validateBindings: { _ in }, execute: { _, _ in
                throw Failure(message: "synthetic provider interruption")
            })
            let id = try first!.enqueue(r)
            try await wait { first!.snapshot().first?.state == .failed }
            first = nil
            let pool = CommanderTransferCoordinator(limit: 2), harness = CloudHarness()
            let local = DurableTransferQueue(directory: base.appendingPathComponent("local"), coordinator: pool)
            var jobs: [DurableTransferQueue.Job] = []
            local.changed = { value, _, _ in jobs = value }
            local.enqueue(source: source, destination: target)
            try await wait { jobs.count == 1 }
            let cloud = try CloudTransferQueue(directory: store, coordinator: pool, validateBindings: { _ in }, execute: harness.run)
            try await Task.sleep(nanoseconds: 50_000_000)
            try check(cloud.snapshot().first?.state == .failed && jobs.first?.state == .queued && pool.activeCount == 0 && !fm.fileExists(atPath: target.path), "restored failed cloud checkpoint lost its path before local admission")
            try cloud.control(id, .cancel)
            try await wait { jobs.first?.state == .completed }
            try check((try? Data(contentsOf: source)) == (try? Data(contentsOf: target)) && harness.started.isEmpty, "explicit cancel replayed failed cloud operation")
            pass("fresh queue restoration registers failed cloud paths before admitting local work; explicit Cancel releases without provider replay")
        }
        do {
            let base = root.appendingPathComponent("matching-retry")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt"), target = base.appendingPathComponent("Target.txt")
            let bytes = Data(repeating: 79, count: 2 * 1024 * 1024); try bytes.write(to: source)
            let gate = Gate(), queue = DurableTransferQueue(directory: base.appendingPathComponent("queue"), controlCheckpoint: { _ in gate.block() })
            var jobs: [DurableTransferQueue.Job] = [], selected: UUID?
            queue.changed = { value, _, _ in jobs = value }
            queue.enqueue(source: source, destination: target)
            try await wait { gate.entered && jobs.first?.state == .running }
            let id = jobs[0].id
            queue.control(id, .pause); gate.release()
            try await wait { jobs.first?.state == .paused }
            let stage = jobs[0].staging
            try check(stage != nil, "paused retry fixture has no durable stage")
            let unmatched = base.appendingPathComponent("Unmatched.txt")
            let directory = try DurableTransferQueue.DestinationDirectory(at: base)
            var checkedMixedSelection = false
            queue.resumeMatchingIntents(sources: [source, unmatched], destinationParent: base,
                                        directory: directory, move: false) { id in
                selected = id
                checkedMixedSelection = true
            }
            try await wait { checkedMixedSelection }
            try check(selected == nil && jobs.count == 1 && jobs.first?.state == .paused,
                      "a mixed selection resumed the paused job before resolving the new conflict")
            queue.enqueue(source: source, destination: base.appendingPathComponent("DifferentName.txt"), move: true, resumeMatchingIntent: true)
            try await wait { jobs.count == 2 }
            try check(jobs.first { $0.id == id }?.state == .paused, "Move request silently resumed a Copy intent")
            let moveID = jobs.first { $0.id != id }!.id
            queue.control(moveID, .cancel)
            try await wait { jobs.first { $0.id == moveID }?.state == .cancelled }
            queue.resumeMatchingIntents(sources: [source], destinationParent: base,
                                        directory: directory, move: false) { selected = $0 }
            try await wait { selected == id && jobs.first { $0.id == id }?.state == .completed }
            try check(jobs.count == 2 && jobs.first { $0.id == id }?.staging == stage, "retry created another job/stage")
            try check((try? Data(contentsOf: target)) == bytes && (try? Data(contentsOf: source)) == bytes,
                      "retry lost source or target bytes")
            try check(!fm.fileExists(atPath: base.appendingPathComponent("Target (2).txt").path), "retry created another KeepBoth file")
            pass("Linux retry parity: repeated UI intent resumes same paused Copy ID/stage, selects its card, preserves bytes; Move remains a distinct intent")
        }
        do {
            let base = root.appendingPathComponent("matching-replaced-directory")
            let parent = base.appendingPathComponent("Destination")
            let parked = base.appendingPathComponent("OriginalDestination")
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let source = base.appendingPathComponent("Source.txt")
            let target = parent.appendingPathComponent("Source.txt")
            let bytes = Data(repeating: 67, count: 2 * 1024 * 1024)
            let occupant = Data("Own replacement-directory occupant".utf8)
            try bytes.write(to: source)
            let gate = Gate()
            let queue = DurableTransferQueue(directory: base.appendingPathComponent("queue"),
                                             controlCheckpoint: { _ in gate.block() })
            var jobs: [DurableTransferQueue.Job] = [], selected: UUID?
            queue.changed = { value, _, _ in jobs = value }
            queue.enqueue(source: source, destination: target)
            try await wait { gate.entered && jobs.first?.state == .running }
            let originalID = jobs[0].id
            queue.control(originalID, .pause)
            gate.release()
            try await wait { jobs.first?.state == .paused }
            let originalStage = jobs[0].staging

            try fm.moveItem(at: parent, to: parked)
            try fm.createDirectory(at: parent, withIntermediateDirectories: false)
            try occupant.write(to: target)
            let replacement = try DurableTransferQueue.DestinationDirectory(at: parent)
            var checkedReplacement = false
            queue.resumeMatchingIntents(sources: [source], destinationParent: parent,
                                        directory: replacement, move: false) { id in
                selected = id
                checkedReplacement = true
            }
            try await wait { checkedReplacement }
            try check(selected == nil && jobs.first?.state == .paused && jobs.first?.staging == originalStage,
                      "conflict preflight selected the old job in a different directory at the same path")
            try check((try? Data(contentsOf: target)) == occupant, "conflict preflight changed the new directory")

            let alternate = parent.appendingPathComponent("Source (2).txt")
            queue.enqueue(source: source, destination: alternate, resumeMatchingIntent: true,
                          preparedDirectory: replacement, existingSelected: { selected = $0 })
            try await wait { jobs.count == 2 }
            try check(selected == nil && jobs[0].id == originalID && jobs[0].state == .paused &&
                      jobs[0].staging == originalStage && jobs[1].destinationDirectory?.describesSameEntry(as: replacement) == true &&
                      (try? Data(contentsOf: target)) == occupant,
                      "new Copy intent resumed the old directory or changed the occupied target")
            let replacementID = jobs[1].id
            queue.control(replacementID, .cancel)
            try await wait { jobs.first { $0.id == replacementID }?.state == .cancelled }

            try fm.moveItem(at: parent, to: base.appendingPathComponent("ReplacementDestination"))
            try fm.moveItem(at: parked, to: parent)
            let restored = try DurableTransferQueue.DestinationDirectory(at: parent)
            queue.resumeMatchingIntents(sources: [source], destinationParent: parent,
                                        directory: restored, move: false) { selected = $0 }
            try await wait { selected == originalID && jobs[0].state == .completed }
            try check((try? Data(contentsOf: source)) == bytes && (try? Data(contentsOf: target)) == bytes,
                      "returning the original directory did not resume its original Copy safely")
            pass("same path with a replaced directory starts a distinct Copy; returning the original directory resumes its saved job")
        }
        do {
            let base = root.appendingPathComponent("matching-publication-collision")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt"), target = base.appendingPathComponent("Target.txt")
            let bytes = Data(repeating: 83, count: 2 * 1024 * 1024)
            let occupant = Data("Own competing target; never overwrite\n".utf8)
            try bytes.write(to: source)
            let gate = Gate()
            let queue = DurableTransferQueue(directory: base.appendingPathComponent("queue"),
                activityCheckpoint: { _, activity in if activity.phase == .publishing { gate.block() } })
            var jobs: [DurableTransferQueue.Job] = [], selected: UUID?
            queue.changed = { value, _, _ in jobs = value }
            queue.enqueue(source: source, destination: target)
            try await wait { gate.entered && jobs.first?.state == .running }
            try occupant.write(to: target, options: .withoutOverwriting)
            gate.release()
            try await wait { jobs.first?.state == .failed }
            let id = jobs[0].id
            guard let stage = jobs[0].staging else { throw Failure(message: "publication failure lost stage") }
            let payload = URL(fileURLWithPath: stage).appendingPathComponent("payload")
            try check((try? Data(contentsOf: target)) == occupant && (try? Data(contentsOf: payload)) == bytes,
                      "publication failure changed occupant or lost complete staged bytes")
            let inode = try fm.attributesOfItem(atPath: payload.path)[.systemFileNumber] as? NSNumber
            try check(inode != nil, "publication fixture missing payload inode")
            try fm.removeItem(at: target) // only this fixture's own competing file
            queue.enqueue(source: source, destination: base.appendingPathComponent("Target (2).txt"),
                resumeMatchingIntent: true, existingSelected: { selected = $0 })
            try await wait { selected == id && jobs.first?.state == .completed }
            let finalInode = try fm.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber
            try check(jobs.count == 1 && jobs[0].staging == stage && finalInode == inode,
                      "publication retry recreated job/stage or rewrote the complete payload")
            try check((try? Data(contentsOf: source)) == bytes && (try? Data(contentsOf: target)) == bytes &&
                      !fm.fileExists(atPath: base.appendingPathComponent("Target (2).txt").path),
                      "publication retry changed bytes or created a duplicate")
            pass("late publication collision preserves occupant and full stage; same Copy intent reuses payload inode after conflict removal")
        }
        do {
            let base = root.appendingPathComponent("matching-failed-completion")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt"), target = base.appendingPathComponent("Target.txt")
            let bytes = Data("Owned failed-completion retry — Grüße\n".utf8)
            try bytes.write(to: source)
            let fault = PublicationFault(); fault.set(true)
            let queue = DurableTransferQueue(directory: base.appendingPathComponent("queue"),
                completionCheckpoint: { _ in try fault.check() })
            var jobs: [DurableTransferQueue.Job] = [], selected: UUID?
            queue.changed = { value, _, _ in jobs = value }
            queue.enqueue(source: source, destination: target)
            try await wait { jobs.first?.state == .failed }
            let id = jobs[0].id, stage = jobs[0].staging
            try check((try? Data(contentsOf: target)) == bytes, "failure fixture did not publish exact bytes")
            let inode = try fm.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber
            fault.set(false)
            queue.enqueue(source: source, destination: base.appendingPathComponent("Target (2).txt"),
                resumeMatchingIntent: true, existingSelected: { selected = $0 })
            try await wait { selected == id && jobs.first?.state == .completed }
            try check(jobs.count == 1 && jobs[0].staging == stage, "failed completion retry created another job/stage")
            let resumedInode = try fm.attributesOfItem(atPath: target.path)[.systemFileNumber] as? NSNumber
            try check(resumedInode == inode,
                      "failed completion retry rewrote the published target")
            try check((try? Data(contentsOf: source)) == bytes && (try? Data(contentsOf: target)) == bytes &&
                      !fm.fileExists(atPath: base.appendingPathComponent("Target (2).txt").path),
                      "failed completion retry duplicated or changed original bytes")
            pass("repeated Copy after failed completion resumes same ID/stage and published inode without another KeepBoth target")
        }
        do {
            let base = root.appendingPathComponent("matching-replaced-source")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt")
            let original = base.appendingPathComponent("Original.txt")
            let target = base.appendingPathComponent("Target.txt")
            let alternate = base.appendingPathComponent("Target (2).txt")
            let firstBytes = Data("Original selected source".utf8)
            let secondBytes = Data("Replacement at the same path".utf8)
            try firstBytes.write(to: source)
            let directory = try DurableTransferQueue.DestinationDirectory(at: base)
            let firstIdentity = try SelectedFileIdentity(at: source)
            let fault = PublicationFault()
            fault.set(true)
            let queue = DurableTransferQueue(directory: base.appendingPathComponent("queue"),
                                             completionCheckpoint: { _ in try fault.check() })
            var jobs: [DurableTransferQueue.Job] = []
            var selected: UUID?
            queue.changed = { value, _, _ in jobs = value }
            queue.enqueue(source: source, destination: target, selectedSource: firstIdentity)
            try await wait { jobs.first?.state == .failed }
            let originalID = jobs[0].id
            let originalStage = jobs[0].staging
            let oldTarget = try Data(contentsOf: target)
            try check(originalStage != nil && oldTarget == firstBytes, "fixture needs an unacknowledged old publication")

            try fm.moveItem(at: source, to: original)
            try secondBytes.write(to: source)
            let secondIdentity = try SelectedFileIdentity(at: source)
            fault.set(false)
            var checkedReplacement = false
            queue.resumeMatchingIntents(sources: [source], destinationParent: base, directory: directory, move: false,
                                        selectedSources: [secondIdentity]) { id in
                selected = id
                checkedReplacement = true
            }
            try await wait { checkedReplacement }
            try check(selected == nil && jobs[0].state == .failed && jobs[0].completionRecord == nil,
                      "new source reclassified the earlier publication as success")
            queue.enqueue(source: source, destination: alternate, resumeMatchingIntent: true,
                          selectedSource: secondIdentity, existingSelected: { selected = $0 })
            try await wait { jobs.count == 2 }
            let replacementID = jobs[1].id
            try check(selected == nil && jobs[1].selectedSource == secondIdentity && jobs[0].staging == originalStage,
                      "new source reused the old job or its stage")

            queue.control(originalID, .proceed)
            try await wait { jobs[0].state == .completed && jobs[1].state == .completed }
            let verifiedBytes = try Data(contentsOf: target)
            let copiedBytes = try Data(contentsOf: alternate)
            let currentSource = try Data(contentsOf: source)
            try check(jobs[0].id == originalID && jobs[1].id == replacementID &&
                      verifiedBytes == firstBytes && copiedBytes == secondBytes && currentSource == secondBytes,
                      "explicit old reconciliation and the new copy did not preserve both contents")
            pass("replacement source does not acknowledge an old publication; old reconciliation and new Copy retain separate IDs and exact bytes")
        }
        do {
            let base = root.appendingPathComponent("bulk-retry-failed-completion")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt")
            let good = base.appendingPathComponent("Good.txt"), changed = base.appendingPathComponent("Changed.txt")
            let original = Data("Owned completed copy awaiting its receipt".utf8)
            let foreign = Data("Replacement bytes written separately".utf8)
            try original.write(to: source)
            let fault = PublicationFault(); fault.set(true)
            let queue = DurableTransferQueue(directory: base.appendingPathComponent("queue"),
                completionCheckpoint: { _ in try fault.check() })
            var jobs: [DurableTransferQueue.Job] = [], changedRan = false
            queue.changed = { value, _, _ in
                jobs = value
                if value.count == 2 && [.queued, .running].contains(value[1].state) { changedRan = true }
            }
            queue.enqueue(source: source, destination: good)
            queue.enqueue(source: source, destination: changed)
            try await wait { jobs.count == 2 && jobs.allSatisfy { $0.state == .failed } }
            let firstContents = try Data(contentsOf: good), secondContents = try Data(contentsOf: changed)
            try check(firstContents == original && secondContents == original,
                      "failed copies did not create the verified publication fixture")
            let ids = jobs.map(\.id), stages = jobs.map(\.staging)
            let goodInode = try fm.attributesOfItem(atPath: good.path)[.systemFileNumber] as? NSNumber
            try foreign.write(to: changed, options: .atomic)
            changedRan = false
            fault.set(false)
            queue.controlAll(.proceed)
            try await wait { changedRan && jobs[0].state == .completed && jobs[1].state == .failed }
            try check(jobs.map(\.id) == ids && jobs.map(\.staging) == stages && jobs[1].completionRecord == nil,
                      "bulk retry changed job ownership or committed a replacement")
            let sourceContents = try Data(contentsOf: source), foreignContents = try Data(contentsOf: changed)
            let verifiedContents = try Data(contentsOf: good)
            let reopenedInode = try fm.attributesOfItem(atPath: good.path)[.systemFileNumber] as? NSNumber
            try check(sourceContents == original && foreignContents == foreign && verifiedContents == original && reopenedInode == goodInode,
                      "bulk retry rewrote verified or unrelated bytes")
            pass("Resume all resumes failed local IDs atomically and refuses a replaced target without rewriting either target")
        }
        do {
            let base = root.appendingPathComponent("matching-full")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt"), target = base.appendingPathComponent("Target.txt"), store = base.appendingPathComponent("queue")
            try Data("existing full queue retry".utf8).write(to: source)
            try fm.createDirectory(at: store, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var saved = (0..<1000).map { index -> DurableTransferQueue.Job in
                var job = DurableTransferQueue.Job(source: "/synthetic/paused-\(index)", destination: base.appendingPathComponent("Other-\(index)").path)
                job.state = .paused; return job
            }
            saved[0].source = source.path; saved[0].destination = target.path
            let id = saved[0].id
            let values = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved))
            let file = store.appendingPathComponent("copy-jobs-v1.json")
            try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 1, "jobs": values]).write(to: file); chmod(file.path, 0o600)
            let queue = DurableTransferQueue(directory: store)
            var jobs: [DurableTransferQueue.Job] = [], selected: UUID?, error: String?
            queue.changed = { value, _, failure in jobs = value; error = failure }
            queue.enqueue(source: source, destination: target, resumeMatchingIntent: true, existingSelected: { selected = $0 })
            try await wait { selected == id && jobs.first { $0.id == id }?.state == .completed }
            try check(jobs.count == 1000 && jobs.filter { $0.state == .paused }.count == 999 && error == nil,
                      "full queue rejected existing intent or resumed unrelated jobs")
            let directory = try DurableTransferQueue.DestinationDirectory(at: base)
            try check(jobs.first { $0.id == id }?.destinationDirectory?.describesSameEntry(as: directory) == true,
                      "legacy retry did not save the selected directory binding")
            try check((try? Data(contentsOf: source)) == (try? Data(contentsOf: target)), "full queue retry bytes mismatch")
            pass("matching UI retry works at1000-card capacity before admission-full check;999 other paused intents remain unchanged")
        }
        do {
            let base = root.appendingPathComponent("alias-retention")
            let old = base.appendingPathComponent("Old"), next = base.appendingPathComponent("New"), link = base.appendingPathComponent("Alias")
            try fm.createDirectory(at: old, withIntermediateDirectories: true)
            try fm.createDirectory(at: next, withIntermediateDirectories: false)
            try fm.createSymbolicLink(at: link, withDestinationURL: old)
            let pool = CommanderTransferCoordinator(limit: 2)
            pool.register(.local, wake: {}); pool.register(.cloud, wake: {})
            let key = CommanderTransferCoordinator.Key(owner: .local, id: UUID())
            let first = CommanderTransferCoordinator.Claim(local: .init(writing: [link.appendingPathComponent("Target.txt")]))
            try check(pool.acquire(key, claim: first), "initial alias claim refused")
            try fm.removeItem(at: link)
            try fm.createSymbolicLink(at: link, withDestinationURL: next)
            let changed = CommanderTransferCoordinator.Claim(local: .init(writing: [link.appendingPathComponent("Target.txt")]))
            pool.release(key, retaining: changed)
            pool.publish(.local, claims: [:], queued: [key.id])
            let peer = CommanderTransferCoordinator.Key(owner: .cloud, id: UUID())
            let previousPath = CommanderTransferCoordinator.Claim(local: .init(writing: [old.appendingPathComponent("Target.txt")]))
            try check(!pool.acquire(peer, claim: previousPath), "Pause/Resume lost original physical alias")
            try check(pool.acquire(key, claim: changed), "resumed owner could not reacquire original paths")
            try check(!pool.acquire(peer, claim: previousPath), "resumed worker released original alias")
            pool.release(key)
            try check(pool.acquire(peer, claim: previousPath), "completion did not release old alias")
            pool.release(peer)
            pass("symlink-parent retarget during Pause/Resume never releases the original immutable physical reservation")
        }
        do {
            let pool = CommanderTransferCoordinator(limit: 4)
            pool.register(.local, wake: {}); pool.register(.cloud, wake: {})
            let group = DispatchGroup(), collection = NSLock()
            var winners: [CommanderTransferCoordinator.Key] = []
            for index in 0..<64 {
                group.enter()
                DispatchQueue.global().async {
                    let key = CommanderTransferCoordinator.Key(owner: index % 2 == 0 ? .local : .cloud, id: UUID())
                    let claim = CommanderTransferCoordinator.Claim(local: .init(), remote: [
                        .init(namespace: "same-provider-storage", components: index % 2 == 0 ? ["Folder"] : ["folder", "Child.txt"], writing: true)])
                    if pool.acquire(key, claim: claim) { collection.lock(); winners.append(key); collection.unlock() }
                    group.leave()
                }
            }
            group.wait()
            try check(winners.count == 1 && pool.activeCount == 1, "concurrent local/cloud acquisitions both won a remote subtree")
            winners.forEach { pool.release($0) }
            try check(pool.activeCount == 0, "stress lease leaked")
            pass("64 concurrent acquisitions: exactly one writer owns a case-equivalent remote ancestor/descendant")
        }
        do {
            let base = root.appendingPathComponent("paused-claim-republish")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt"), target = base.appendingPathComponent("Target.txt")
            try Data("immutable paused claim".utf8).write(to: source)
            let queueRoot = base.appendingPathComponent("queue")
            try fm.createDirectory(at: queueRoot, withIntermediateDirectories: false)
            var saved = DurableTransferQueue.Job(source: source.path, destination: target.path); saved.state = .paused
            let envelope: [String: Any] = ["version": 1, "limit": 2,
                "jobs": try JSONSerialization.jsonObject(with: JSONEncoder().encode([saved]))]
            try JSONSerialization.data(withJSONObject: envelope).write(to: queueRoot.appendingPathComponent("copy-jobs-v1.json"))
            let lock = NSLock(); var resolutions = 0
            let coordinator = CommanderTransferCoordinator(limit: 2, owners: [.local])
            let local = DurableTransferQueue(directory: queueRoot, coordinator: coordinator, claimResolutionCheckpoint: { job in
                if job.id == saved.id { lock.lock(); resolutions += 1; lock.unlock() }
            })
            var jobs: [DurableTransferQueue.Job] = []
            local.changed = { current, _, error in precondition(error == nil); jobs = current }
            local.refresh(); try await wait { jobs.count == 1 && jobs[0].reservationSnapshot != nil }
            lock.lock(); let initial = resolutions; lock.unlock()
            try check(initial == 1, "initial immutable paused claim was resolved repeatedly")
            let other = base.appendingPathComponent("Other.txt"), otherTarget = base.appendingPathComponent("OtherTarget.txt")
            try Data("independent work".utf8).write(to: other)
            local.enqueue(source: other, destination: otherTarget)
            try await wait { jobs.count == 2 && jobs[1].state == .completed }
            lock.lock(); let after = resolutions; lock.unlock()
            try check(after == initial && jobs[0].state == .paused, "independent admission/control re-probed paused filesystem")
            try check((try? Data(contentsOf: otherTarget)) == Data("independent work".utf8), "independent copy failed")
            local.control(saved.id, .proceed)
            try await wait { jobs[0].state == .completed }
            lock.lock(); let resumed = resolutions; lock.unlock()
            try check(resumed > after && (try? Data(contentsOf: target)) == Data("immutable paused claim".utf8), "resume skipped fresh physical claim check")
            pass("paused claim resolved once while unrelated local work completes; explicit resume revalidates physical paths before acquiring execution")
        }
        do {
            let base = root.appendingPathComponent("blocked-preparation")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let blocked = base.appendingPathComponent("Blocked.txt"), target = base.appendingPathComponent("Target.txt")
            let independent = base.appendingPathComponent("Independent.txt"), independentTarget = base.appendingPathComponent("IndependentTarget.txt")
            let replacement = base.appendingPathComponent("Replacement.txt")
            try Data("blocked original".utf8).write(to: blocked)
            try Data("independent original".utf8).write(to: independent)
            try Data("explicit replacement after cancellation".utf8).write(to: replacement)
            let pool = CommanderTransferCoordinator(limit: 2, owners: [.local]), gate = Gate()
            let local = DurableTransferQueue(directory: base.appendingPathComponent("queue"), coordinator: pool,
                claimResolutionCheckpoint: { job in if job.source == blocked.path { gate.block() } })
            var jobs: [DurableTransferQueue.Job] = []; var changes = 0
            local.changed = { current, _, error in precondition(error == nil); jobs = current; changes += 1 }
            local.enqueue(source: blocked, destination: target)
            try await wait { gate.entered && jobs.count == 1 && jobs[0].preparingPaths == true }
            let blockedID = jobs[0].id
            try check(jobs[0].state == .queued && pool.activeCount == 0, "metadata wait consumed a copy slot or started an unchecked worker")
            local.enqueue(source: independent, destination: independentTarget)
            try await wait { jobs.count == 2 && jobs[1].state == .completed }
            try check((try? Data(contentsOf: independentTarget)) == Data("independent original".utf8) && !fm.fileExists(atPath: target.path), "blocked metadata stalled independent work or published unchecked target")
            local.control(blockedID, .pause)
            try await wait { jobs.first?.state == .paused }
            local.control(blockedID, .cancel)
            try await wait { jobs.first?.state == .cancelled }
            local.forget(blockedID); try await wait { jobs.count == 1 }
            local.enqueue(source: replacement, destination: target)
            try await wait { jobs.count == 2 && jobs[1].state == .completed }
            let baseline = changes; local.refresh(); try await wait { changes > baseline }
            let drained = changes; gate.release(); try await wait { changes > drained }
            try check(jobs.count == 2 && !jobs.contains { $0.id == blockedID }, "late metadata resurrected a removed/cancelled job")
            try check((try? Data(contentsOf: target)) == Data("explicit replacement after cancellation".utf8) &&
                (try? Data(contentsOf: blocked)) == Data("blocked original".utf8), "stale metadata wrote over a new job or changed cancelled source")
            pass("blocked path preparation leaves scheduler/controls/copy slots responsive; unrelated copy succeeds; cancel/forget prevents late result from replacing a new target")
        }
        do {
            let base = root.appendingPathComponent("cold-prepared-claim")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt"), target = base.appendingPathComponent("Target.txt")
            try Data("offline paused source".utf8).write(to: source)
            let queueRoot = base.appendingPathComponent("queue")
            try fm.createDirectory(at: queueRoot, withIntermediateDirectories: false)
            var saved = DurableTransferQueue.Job(source: source.path, destination: target.path); saved.state = .paused
            try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 2,
                "jobs": try JSONSerialization.jsonObject(with: JSONEncoder().encode([saved]))]).write(to: queueRoot.appendingPathComponent("copy-jobs-v1.json"))
            var first: DurableTransferQueue? = .init(directory: queueRoot, coordinator: CommanderTransferCoordinator(limit: 2, owners: [.local]))
            var firstJobs: [DurableTransferQueue.Job] = []
            first!.changed = { current, _, error in precondition(error == nil); firstJobs = current }
            first!.refresh(); try await wait { firstJobs.count == 1 && firstJobs[0].reservationSnapshot != nil }
            first!.changed = nil; first = nil
            try fm.moveItem(at: source, to: base.appendingPathComponent("OfflineSource.txt"))
            let pool = CommanderTransferCoordinator(limit: 2, owners: [.local]), unexpected = Gate()
            let reopened = DurableTransferQueue(directory: queueRoot, coordinator: pool,
                claimResolutionCheckpoint: { job in if job.id == saved.id { unexpected.block() } })
            var jobs: [DurableTransferQueue.Job] = []
            reopened.changed = { current, _, error in precondition(error == nil); jobs = current }
            reopened.refresh(); try await wait { jobs.count == 1 }
            let other = base.appendingPathComponent("Other.txt"), otherTarget = base.appendingPathComponent("OtherTarget.txt")
            try Data("cold independent".utf8).write(to: other)
            reopened.enqueue(source: other, destination: otherTarget)
            try await wait { jobs.count == 2 && jobs[1].state == .completed }
            try check(!unexpected.entered && jobs[0].state == .paused, "cold prepared claim re-read unavailable source or auto-resumed")
            let peer = CommanderTransferCoordinator.Key(owner: .cloud, id: UUID())
            try check(!pool.acquire(peer, claim: .init(local: .init(writing: [source]))), "cold snapshot lost original source reservation")
            reopened.control(saved.id, .cancel); try await wait { jobs[0].state == .cancelled }
            try check(pool.acquire(peer, claim: .init(local: .init(writing: [source]))), "explicit cancellation did not release saved reservation")
            pool.release(peer); unexpected.release()
            pass("cold prepared reservation survives missing source without re-probing; independent work succeeds, original paths stay held until explicit Cancel")
        }
        do {
            let pool = CommanderTransferCoordinator(limit: 1, owners: [.local])
            pool.register(.local) { }
            let first = CommanderTransferCoordinator.Key(owner: .local, id: UUID()), peer = CommanderTransferCoordinator.Key(owner: .cloud, id: UUID())
            pool.publish(.local, claims: [first.id: .init(local: .unresolved)])
            let known = CommanderTransferCoordinator.Claim(local: .init(writing: [root.appendingPathComponent("known")]))
            try check(!pool.acquire(peer, claim: known), "unknown legacy reservation failed open")
            try check(!pool.acquire(first, claim: known), "unpublished known claim bypassed its unknown barrier")
            pool.publish(.local, claims: [first.id: known])
            try check(pool.acquire(first, claim: known), "verified published claim left permanent unknown barrier")
            pool.release(first)
            let invalid = CommanderTransferCoordinator.Claim(local: .unresolved)
            try check(!pool.acquire(first, claim: invalid), "invalid fresh claim acquired an execution slot")
            do { _ = try JSONEncoder().encode(CommanderLocalReservation.unresolved); throw Failure(message: "unknown reservation was persisted as prepared") }
            catch is EncodingError { }
            let encoded = try JSONSerialization.data(withJSONObject: ["accesses": [], "isValid": false, "awaitingResolution": true])
            do { _ = try JSONDecoder().decode(CommanderLocalReservation.self, from: encoded); throw Failure(message: "unknown claim accepted as durable prepared authority") }
            catch is DecodingError { }
            pass("legacy unknown claims fail closed; verified publication clears only the pending barrier; invalid execution and persisted unknown claims are refused")
        }
        do {
            let base = root.appendingPathComponent("async-alias-union")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let old = base.appendingPathComponent("Old", isDirectory: true), new = base.appendingPathComponent("New", isDirectory: true)
            try fm.createDirectory(at: old, withIntermediateDirectories: false); try fm.createDirectory(at: new, withIntermediateDirectories: false)
            let alias = base.appendingPathComponent("Alias", isDirectory: true)
            try fm.createSymbolicLink(at: alias, withDestinationURL: old)
            let source = base.appendingPathComponent("Source.txt"), target = alias.appendingPathComponent("Target.txt")
            try Data("source remains exact".utf8).write(to: source)
            let queueRoot = base.appendingPathComponent("queue"); try fm.createDirectory(at: queueRoot, withIntermediateDirectories: false)
            var saved = DurableTransferQueue.Job(source: source.path, destination: target.path); saved.state = .paused
            try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 2,
                "jobs": try JSONSerialization.jsonObject(with: JSONEncoder().encode([saved]))]).write(to: queueRoot.appendingPathComponent("copy-jobs-v1.json"))
            let pool = CommanderTransferCoordinator(limit: 2, owners: [.local])
            let local = DurableTransferQueue(directory: queueRoot, coordinator: pool)
            var jobs: [DurableTransferQueue.Job] = []
            local.changed = { current, _, error in precondition(error == nil); jobs = current }
            local.refresh(); try await wait { jobs.count == 1 && jobs[0].reservationSnapshot != nil }
            let oldClaim = CommanderTransferCoordinator.Claim(local: .init(writing: [old.appendingPathComponent("Target.txt")]))
            let newClaim = CommanderTransferCoordinator.Claim(local: .init(writing: [new.appendingPathComponent("Target.txt")]))
            let blocker = CommanderTransferCoordinator.Key(owner: .cloud, id: UUID()), probe = CommanderTransferCoordinator.Key(owner: .cloud, id: UUID())
            try check(pool.acquire(blocker, claim: newClaim), "unrelated new physical path unexpectedly held")
            try fm.removeItem(at: alias); try fm.createSymbolicLink(at: alias, withDestinationURL: new)
            local.control(saved.id, .proceed)
            try await wait { jobs[0].state == .queued && jobs[0].waitingForReservedPaths == true && jobs[0].blockingTransferIDs?.contains(blocker.presentationID) == true }
            try check(!pool.acquire(probe, claim: oldClaim), "async resume released original physical alias")
            local.control(saved.id, .pause); try await wait { jobs[0].state == .paused }
            pool.release(blocker)
            try check(!pool.acquire(probe, claim: newClaim) && !pool.acquire(probe, claim: oldClaim), "paused revalidated intent failed to retain both physical paths")
            local.control(saved.id, .cancel); try await wait { jobs[0].state == .cancelled }
            try check(pool.acquire(probe, claim: oldClaim), "cancel failed to release original alias")
            pool.release(probe); try check(pool.acquire(probe, claim: newClaim), "cancel failed to release new alias"); pool.release(probe)
            try check(!fm.fileExists(atPath: old.appendingPathComponent("Target.txt").path) && !fm.fileExists(atPath: new.appendingPathComponent("Target.txt").path), "blocked/cancelled alias admission modified a target")
            pass("real async queue revalidates retargeted symlink before grant, blocks new physical writer, retains old/new paths through Pause, releases only on Cancel")
        }
        do {
            let base = root.appendingPathComponent("prepared-corruption")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt"), target = base.appendingPathComponent("Target.txt")
            try Data("corruption sentinel".utf8).write(to: source)
            let queueRoot = base.appendingPathComponent("seed"); try fm.createDirectory(at: queueRoot, withIntermediateDirectories: false)
            var saved = DurableTransferQueue.Job(source: source.path, destination: target.path); saved.state = .paused
            try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 2,
                "jobs": try JSONSerialization.jsonObject(with: JSONEncoder().encode([saved]))]).write(to: queueRoot.appendingPathComponent("copy-jobs-v1.json"))
            var first: DurableTransferQueue? = .init(directory: queueRoot, coordinator: CommanderTransferCoordinator(limit: 1, owners: [.local]))
            var observed: [DurableTransferQueue.Job] = []
            first!.changed = { current, _, error in precondition(error == nil); observed = current }
            first!.refresh(); try await wait { observed.count == 1 && observed[0].reservationSnapshot != nil }
            let seed = try JSONSerialization.jsonObject(with: Data(contentsOf: queueRoot.appendingPathComponent("copy-jobs-v1.json"))) as! [String: Any]
            first!.changed = nil; first = nil
            for scenario in ["route", "relative", "pending", "oversize", "unrelated", "read-only", "source-nul"] {
                let area = base.appendingPathComponent(scenario); try fm.createDirectory(at: area, withIntermediateDirectories: false)
                var envelope = seed, entries = envelope["jobs"] as! [[String: Any]]
                var metadata = try JSONSerialization.jsonObject(with: Data(base64Encoded: entries[0]["reservationSnapshot"] as! String)!) as! [String: Any]
                if scenario == "route" { metadata["source"] = "/synthetic/changed" }
                if scenario == "relative" {
                    var local = metadata["local"] as! [String: Any], accesses = local["accesses"] as! [[String: Any]]
                    accesses[0]["path"] = "relative/path"; local["accesses"] = accesses; metadata["local"] = local
                }
                if scenario == "pending" { var local = metadata["local"] as! [String: Any]; local["awaitingResolution"] = true; metadata["local"] = local }
                if scenario == "unrelated" { var local = metadata["local"] as! [String: Any]; local["accesses"] = []; metadata["local"] = local }
                if scenario == "read-only" {
                    var local = metadata["local"] as! [String: Any], accesses = local["accesses"] as! [[String: Any]]
                    for i in accesses.indices { accesses[i]["writing"] = false }; local["accesses"] = accesses; metadata["local"] = local
                }
                if scenario == "source-nul" { entries[0]["source"] = "/synthetic/\0invalid"; metadata["source"] = "/synthetic/\0invalid" }
                let payload = scenario == "oversize" ? Data(repeating: 0, count: 512 * 1024 + 1) : try JSONSerialization.data(withJSONObject: metadata)
                entries[0]["reservationSnapshot"] = payload.base64EncodedString(); envelope["jobs"] = entries
                let raw = try JSONSerialization.data(withJSONObject: envelope), file = area.appendingPathComponent("copy-jobs-v1.json")
                try raw.write(to: file)
                let pool = CommanderTransferCoordinator(limit: 1, owners: [.local])
                let invalid = DurableTransferQueue(directory: area, coordinator: pool)
                var refused = false
                invalid.changed = { _, _, error in refused = error == "transfer_store_error" }
                invalid.refresh(); try await wait { refused }
                try check((try? Data(contentsOf: file)) == raw && !pool.acquire(.init(owner: .cloud, id: UUID()), claim: .init(local: .init())), "invalid prepared snapshot rewrote evidence or opened startup barrier: " + scenario)
            }
            try check((try? Data(contentsOf: source)) == Data("corruption sentinel".utf8) && !fm.fileExists(atPath: target.path), "invalid prepared metadata changed original files")
            pass("persisted reservation route mismatch, unrelated/read-only access, NUL source, pending authority and oversize all fail closed without rewriting original journal/source")
        }
        do {
            let base = root.appendingPathComponent("fresh-after-slot-wait")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let sourceA = base.appendingPathComponent("SourceA.txt"), targetA = base.appendingPathComponent("TargetA.txt")
            let sourceB = base.appendingPathComponent("SourceB.txt")
            try Data("first copy".utf8).write(to: sourceA); try Data("second copy".utf8).write(to: sourceB)
            let old = base.appendingPathComponent("Old", isDirectory: true), new = base.appendingPathComponent("New", isDirectory: true)
            try fm.createDirectory(at: old, withIntermediateDirectories: false); try fm.createDirectory(at: new, withIntermediateDirectories: false)
            let alias = base.appendingPathComponent("Alias", isDirectory: true); try fm.createSymbolicLink(at: alias, withDestinationURL: old)
            let metaA = Gate(), metaB = Gate(), workerA = Gate(), counts = ResolutionCounts()
            defer { metaA.release(); metaB.release(); workerA.release() }
            let local = DurableTransferQueue(directory: base.appendingPathComponent("queue"),
                coordinator: CommanderTransferCoordinator(limit: 1, owners: [.local]),
                controlCheckpoint: { job in if job.source == sourceA.path { workerA.block() } },
                claimResolutionCheckpoint: { job in
                    counts.hit(job.source)
                    if job.source == sourceA.path { metaA.block() } else if job.source == sourceB.path { metaB.block() }
                })
            var jobs: [DurableTransferQueue.Job] = []
            local.changed = { current, _, error in precondition(error == nil); jobs = current }
            local.setLimit(1)
            local.enqueue(source: sourceA, destination: targetA)
            local.enqueue(source: sourceB, destination: alias.appendingPathComponent("TargetB.txt"))
            try await wait { metaA.entered && metaB.entered }
            metaA.release(); try await wait { workerA.entered && jobs.first?.state == .running }
            metaB.release(); try await wait { jobs.count == 2 && jobs[1].reservationSnapshot != nil && jobs[1].preparingPaths != true }
            try check(jobs[1].state == .queued && counts.count(sourceB.path) == 1, "waiting metadata unexpectedly ran a worker")
            try fm.removeItem(at: alias); try fm.createSymbolicLink(at: alias, withDestinationURL: new)
            workerA.release(); try await wait { jobs[0].state == .completed && jobs[1].state == .failed }
            try check(counts.count(sourceB.path) >= 2, "prepared paths were reused stale after waiting for a copy slot")
            let metadata = try JSONSerialization.jsonObject(with: jobs[1].reservationSnapshot!) as! [String: Any]
            let localData = try JSONSerialization.data(withJSONObject: metadata["local"]!)
            let intent = try JSONDecoder().decode(CommanderLocalReservation.self, from: localData)
            try check(intent.conflicts(writing: [old.appendingPathComponent("TargetB.txt")]) && intent.conflicts(writing: [new.appendingPathComponent("TargetB.txt")]), "fresh post-slot intent failed to preserve original/new physical alias")
            try check(jobs[1].failure?.domain == "OpenCommander.DurableFileCopy" && jobs[1].failure?.code == 0 &&
                (try? Data(contentsOf: sourceB)) == Data("second copy".utf8) &&
                !fm.fileExists(atPath: new.appendingPathComponent("TargetB.txt").path) && !fm.fileExists(atPath: old.appendingPathComponent("TargetB.txt").path),
                "post-slot fresh claim bypassed the engine's existing symlink-parent refusal or changed original/targets")
            pass("metadata waiting for a copy slot is discarded; post-release fresh check retains old/new alias intent; engine still refuses symlink parent without changing either target")
        }
        do {
            let base = root.appendingPathComponent("blocked-claims-no-spin")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let sourceA = base.appendingPathComponent("A.txt"), sourceB = base.appendingPathComponent("B.txt")
            let targetA = base.appendingPathComponent("TargetA.txt"), targetB = base.appendingPathComponent("TargetB.txt")
            try Data("A".utf8).write(to: sourceA); try Data("B".utf8).write(to: sourceB)
            let pool = CommanderTransferCoordinator(limit: 2, owners: [.local]), counts = ResolutionCounts()
            let local = DurableTransferQueue(directory: base.appendingPathComponent("queue"), coordinator: pool,
                claimResolutionCheckpoint: { counts.hit($0.source) })
            var jobs: [DurableTransferQueue.Job] = []; var changes = 0
            local.changed = { current, _, error in precondition(error == nil); jobs = current; changes += 1 }
            let blocker = CommanderTransferCoordinator.Key(owner: .cloud, id: UUID())
            try check(pool.acquire(blocker, claim: .init(local: .init(writing: [targetA, targetB]))), "could not own blocker paths")
            local.enqueue(source: sourceA, destination: targetA); local.enqueue(source: sourceB, destination: targetB)
            try await wait { jobs.count == 2 && jobs.allSatisfy { $0.state == .queued && $0.waitingForReservedPaths == true && $0.preparingPaths != true && $0.reservationSnapshot != nil } }
            let countA = counts.count(sourceA.path), countB = counts.count(sourceB.path), before = changes
            for _ in 0..<4 { local.compact(jobs[0].id) }
            try await wait { changes >= before + 4 }
            try check(counts.count(sourceA.path) == countA && counts.count(sourceB.path) == countB, "blocked jobs spin in reciprocal metadata preparation after unrelated UI changes")
            pool.release(blocker); try await wait { jobs.allSatisfy { $0.state == .completed } }
            try check(counts.count(sourceA.path) > countA && counts.count(sourceB.path) > countB, "ownership change failed to revalidate blocked execution claims")
            try check((try? Data(contentsOf: targetA)) == Data("A".utf8) && (try? Data(contentsOf: targetB)) == Data("B".utf8), "blocked claims failed to resume exact independent contents")
            pass("two blocked jobs do not spin/re-probe on each other's completion or card changes; real ownership release triggers fresh checks and exact copies")
        }
        do {
            let base = root.appendingPathComponent("metadata-size-bound")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let sentinel = base.appendingPathComponent("SourceSentinel.txt")
            try Data("untouched queue quota sentinel".utf8).write(to: sentinel)
            let stored: [DurableTransferQueue.Job] = (0..<1000).map { index in
                var job = DurableTransferQueue.Job(source: "/synthetic/" + String(repeating: "s", count: 1400) + "/source-\(index)",
                    destination: "/synthetic/" + String(repeating: "t", count: 1400) + "/target-\(index)")
                job.state = .paused; return job
            }
            let file = base.appendingPathComponent("copy-jobs-v1.json")
            let seed = try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 2,
                "jobs": try JSONSerialization.jsonObject(with: JSONEncoder().encode(stored))])
            try check(seed.count < 4 * 1024 * 1024, "quota fixture was already unreadable before migration")
            try seed.write(to: file)
            let local = DurableTransferQueue(directory: base, coordinator: CommanderTransferCoordinator(limit: 2, owners: [.local]))
            var quotaRefused = false
            local.changed = { _, _, error in if error == "transfer_store_error" { quotaRefused = true } }
            // This boundary case deliberately migrates a near-limit 1000-job
            // journal with durable writes. It is not a ten-second UI latency
            // assertion; the last readable snapshot and every intent below
            // remain mandatory even on a slower local disk.
            local.refresh(); try await wait(timeout: 60) { quotaRefused }
            let retained = try Data(contentsOf: file)
            try check(retained.count <= 4 * 1024 * 1024, "metadata growth published a queue its reader refuses")
            let envelope = try JSONSerialization.jsonObject(with: retained) as! [String: Any]
            let members = try JSONDecoder().decode([DurableTransferQueue.Job].self,
                from: JSONSerialization.data(withJSONObject: envelope["jobs"]!))
            try check(members.count == 1000 && members.allSatisfy { $0.state == .paused } &&
                Set(members.map(\.id)) == Set(stored.map(\.id)), "quota refusal lost or started an original intent")
            try check((try? Data(contentsOf: sentinel)) == Data("untouched queue quota sentinel".utf8), "metadata quota handling touched source contents")
            pass("real1000-job metadata migration stops before the4-MiB reader bound; last complete journal remains decodable with all IDs/pauses and untouched source")
        }
        do {
            let base = root.appendingPathComponent("background-destination")
            try fm.createDirectory(at: base, withIntermediateDirectories: false)
            let source = base.appendingPathComponent("Source.txt")
            let original = base.appendingPathComponent("Same.txt")
            let brokenLink = base.appendingPathComponent("Same (2).txt")
            let chosen = base.appendingPathComponent("Same (3).txt")
            let independent = base.appendingPathComponent("Independent.txt")
            let originalBytes = Data("existing destination".utf8)
            let payload = Data("new contents".utf8)
            try originalBytes.write(to: original)
            try payload.write(to: source)
            try fm.createSymbolicLink(at: brokenLink, withDestinationURL: base.appendingPathComponent("Missing.txt"))
            let gate = Gate()
            let store = base.appendingPathComponent("Queue")
            var queue: DurableTransferQueue? = DurableTransferQueue(directory: store, destinationSelectionCheckpoint: { job in
                if job.destination == original.path { gate.block() }
            })
            var jobs: [DurableTransferQueue.Job] = []
            queue?.changed = { values, _, _ in jobs = values }
            queue?.enqueue(source: source, destination: original)
            try await wait { gate.entered && jobs.count == 1 && jobs[0].preparingPaths == true }
            let id = jobs[0].id
            queue?.enqueue(source: source, destination: independent)
            try await wait { jobs.contains { $0.destination == independent.path && $0.state == .completed } }
            try check((try? Data(contentsOf: independent)) == payload, "Slow name preparation delayed or changed independent copy")
            queue?.control(id, .pause)
            try await wait { jobs.first { $0.id == id }?.state == .paused }
            gate.release()
            try await wait { jobs.first { $0.id == id }?.preparingPaths != true }
            queue = nil
            let reopened = DurableTransferQueue(directory: store)
            reopened.changed = { values, _, _ in jobs = values }
            reopened.refresh()
            try await wait { jobs.first { $0.id == id }?.state == .paused }
            try check(jobs.first { $0.id == id }?.destinationSelectionPending == true && !fm.fileExists(atPath: chosen.path), "Late probe or cold reopen published a pending job")
            reopened.control(id, .proceed)
            try await wait { jobs.first { $0.id == id }?.state == .completed }
            try check(jobs.first { $0.id == id }?.destination == chosen.path && (try? Data(contentsOf: chosen)) == payload, "Resume selected the wrong destination or changed bytes")
            try check((try? Data(contentsOf: original)) == originalBytes, "Original collision was overwritten")
            try check((try? fm.destinationOfSymbolicLink(atPath: brokenLink.path)) == base.appendingPathComponent("Missing.txt").path, "Dangling symlink was overwritten")
            reopened.enqueue(source: source, destination: original)
            reopened.enqueue(source: source, destination: original)
            try await wait { jobs.count == 4 && jobs.allSatisfy { $0.state == .completed } }
            for suffix in [4, 5] {
                try check((try? Data(contentsOf: base.appendingPathComponent("Same (\(suffix)).txt"))) == payload, "Parallel Keep Both job lost its independent name or content")
            }
            pass("blocked destination probe allows independent copy; paused intent survives cold reopen and explicit resume; same-name jobs keep bytes and dangling link")
        }
        for scenario in ["runtime", "replaced", "startup"] {
            let replaceJournal = scenario == "replaced"
            let startupFailure = scenario == "startup"
            let base = root.appendingPathComponent("store-retry-" + scenario)
            try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = base.appendingPathComponent("Source.txt"), destination = base.appendingPathComponent("Target.txt")
            let payload = Data("owned queue recovery payload".utf8)
            try payload.write(to: source)
            var paused = DurableTransferQueue.Job(source: source.path, destination: destination.path)
            paused.state = .paused
            let file = base.appendingPathComponent("copy-jobs-v1.json")
            let serializedJobs = try JSONSerialization.jsonObject(with: JSONEncoder().encode([paused]))
            try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 2, "jobs": serializedJobs]).write(to: file)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            let fault = PublicationFault()
            fault.set(startupFailure)
            let pool = CommanderTransferCoordinator(limit: 2, owners: [.local])
            let preparation = Gate()
            defer { preparation.release() }
            let queue = DurableTransferQueue(directory: base, coordinator: pool, claimResolutionCheckpoint: { _ in
                if startupFailure { preparation.block() }
            }, storePublicationCheckpoint: { try fault.check() })
            var jobs: [DurableTransferQueue.Job] = [], status: String?, updates = 0
            queue.changed = { values, _, error in jobs = values; status = error; updates += 1 }
            queue.refresh()
            if startupFailure { try await wait { status == "transfer_store_space" } }
            else { try await wait { jobs.first?.reservationSnapshot != nil } }
            let original = try Data(contentsOf: file)
            fault.set(true)
            let beforeLimit = updates
            queue.setLimit(1)
            try await wait { updates > beforeLimit && status == "transfer_store_space" }
            try check((try? Data(contentsOf: file)) == original && !fm.fileExists(atPath: destination.path), "Space failure replaced durable state or started a job")
            let files = try fm.contentsOfDirectory(atPath: base.path)
            try check(files.allSatisfy { !$0.hasPrefix(".jobs-") }, "Space failure leaked a temporary queue file")
            let beforeRetry = updates
            queue.retryPersistence()
            try await wait { updates > beforeRetry }
            try check(status == "transfer_store_space" && (try? Data(contentsOf: file)) == original, "Retry during low space changed the existing queue")
            fault.set(false)
            if replaceJournal {
                let different = try JSONSerialization.data(withJSONObject: ["version": 1, "limit": 4, "jobs": serializedJobs])
                try different.write(to: file)
                queue.retryPersistence()
                try await wait { status == "transfer_store_error" }
                queue.control(paused.id, .proceed)
                try await wait { jobs.first?.state == .queued }
                try check((try? Data(contentsOf: file)) == different && !fm.fileExists(atPath: destination.path), "Retry overwrote an independently replaced journal or started a worker")
                pass("space retry refuses an independently replaced valid journal and leaves its exact bytes intact")
            } else {
                queue.retryPersistence()
                try await wait { status == nil && jobs.first?.state == .paused }
                try check(jobs.first?.id == paused.id && pool.limit == 1 && !fm.fileExists(atPath: destination.path), "Save retry restarted a paused copy or missed the saved limit")
                queue.control(paused.id, .proceed)
                if startupFailure {
                    try await wait { preparation.entered && jobs.first?.state == .queued }
                    preparation.release()
                }
                try await wait { jobs.first?.state == .completed }
                try check((try? Data(contentsOf: destination)) == payload && (try? Data(contentsOf: source)) == payload, "Explicit resume after save recovery changed data")
                pass("injected \(scenario) ENOSPC retains old journal; explicit save retry recovers and paused job resumes only on request")
            }
        }
        print("PASS COORDINATED_QUEUE_TOTAL \(passed); owned fixtures retained; synthetic cloud, no network/accounts/personal data")
    }
}
