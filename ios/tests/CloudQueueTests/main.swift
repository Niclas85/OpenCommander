import Foundation
import Darwin

@MainActor private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw TestFailure(message: message) }
}
private struct TestFailure: Error, CustomStringConvertible { let message: String; var description: String { message } }
@MainActor private func rejects(_ body: () throws -> Void, _ message: String) throws {
    do { try body() } catch { return }
    throw TestFailure(message: message)
}
@MainActor private func wait(_ condition: () -> Bool) async throws {
    for _ in 0..<500 {
        if condition() { return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    throw TestFailure(message: "timed out")
}
@MainActor private func success(_ request: CloudTransferQueue.Request) -> CloudTransferQueue.Result {
    .init(operations: [.cloud(record: .init(action: "copy", source: request.source, destination: request.destination))])
}
@MainActor private func request(_ name: String, namespace: String = "storage-a", path: [String]? = nil,
                               writing: Bool = true, local: [CloudTransferQueue.LocalAccess] = [],
                               checkpoint: UUID = UUID()) -> CloudTransferQueue.Request {
    .init(kind: .upload, checkpoint: checkpoint, bindings: [.init(endpoint: "test", account: "account-a")],
          source: "synthetic:/" + name, destination: "synthetic:/destination/" + name,
          remote: [.init(namespace: namespace, components: path ?? [name], writing: writing)], local: local)
}
@MainActor private final class Harness {
    var started: [UUID] = []
    var pending: [UUID: CheckedContinuation<CloudTransferQueue.Result, Error>] = [:]
    var progress: [UUID: @MainActor (CloudTransferQueue.Progress) -> Void] = [:]
    var requests: [UUID: CloudTransferQueue.Request] = [:]
    func execute(_ request: CloudTransferQueue.Request, progress: @escaping @MainActor (CloudTransferQueue.Progress) -> Void) async throws -> CloudTransferQueue.Result {
        started.append(request.checkpoint); requests[request.checkpoint] = request; self.progress[request.checkpoint] = progress
        return try await withCheckedThrowingContinuation { pending[request.checkpoint] = $0 }
    }
    func complete(_ request: CloudTransferQueue.Request, result: CloudTransferQueue.Result? = nil) {
        pending.removeValue(forKey: request.checkpoint)?.resume(returning: result ?? success(request))
    }
    func stop(_ request: CloudTransferQueue.Request, error: Error = CancellationError()) {
        pending.removeValue(forKey: request.checkpoint)?.resume(throwing: error)
    }
}

@main private struct Main {
    @MainActor static func main() async {
        setbuf(stdout, nil)
        do {
            if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--retired-child" {
                let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
                let parent = root.deletingLastPathComponent(), prefix = "OpenCommander-CloudQueue-"
                guard root.lastPathComponent == "retired-crash", parent.deletingLastPathComponent().path == "/private/tmp",
                      parent.lastPathComponent.hasPrefix(prefix), UUID(uuidString: String(parent.lastPathComponent.dropFirst(prefix.count))) != nil else { throw CloudTransferQueue.Failure.invalid }
                let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"), validateBindings: { _ in throw CloudTransferQueue.Failure.invalid }, execute: HarnessProxy.none)
                guard queue.snapshot().count == 1, queue.snapshot()[0].state == .cancelled,
                      queue.snapshot()[0].request.source == "synthetic:/retired-crash" else { throw CloudTransferQueue.Failure.invalid }
                try queue.forget(queue.snapshot()[0].id)
                try CommanderPrivateStore(root).write(Data("forgotten".utf8), name: "ready.txt", maximum: 100)
                print("EXPECTED_KILL own queue child after fsynced cancelled retirement/card removal")
                fflush(stdout); guard kill(getpid(), SIGKILL) == 0 else { throw POSIXError(.EIO) }
                while true { pause() }
            }
            if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--child" {
                let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
                let marker = root.appendingPathComponent("ready.json")
                let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"), validateBindings: { _ in }) { request, _ in
                    try JSONEncoder().encode(request).write(to: marker, options: .atomic)
                    while true { try await Task.sleep(nanoseconds: 1_000_000_000) }
                }
                _ = try queue.enqueue(request("process-death"))
                while true { try await Task.sleep(nanoseconds: 1_000_000_000) }
            }
            try await run()
        } catch { fputs("FAIL \(error)\n", stderr); exit(1) }
    }
    @MainActor static func run() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-CloudQueue-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        print("CLOUD_QUEUE_FIXTURE \(root.path)")
        var passed = 0
        func pass(_ name: String) { passed += 1; print("PASS \(name)") }
        func area(_ name: String) -> URL { root.appendingPathComponent(name, isDirectory: true) }
        for command in ["resume", "cancel"] {
            let directory = area("save-failed-" + command)
            let harness = Harness()
            let intent = request("save-failed-" + command)
            let queue = try CloudTransferQueue(directory: directory, validateBindings: { _ in }, execute: harness.execute)
            let id = try queue.enqueue(intent)
            try await wait { harness.pending[intent.checkpoint] != nil }
            harness.stop(intent, error: URLError(.networkConnectionLost))
            try await wait { queue.snapshot().first?.state == .failed }
            let previous = try JSONEncoder().encode(queue.snapshot())
            let index = directory.appendingPathComponent("queue-v1.json")
            let backup = directory.appendingPathComponent("test-index-backup.json")
            try fm.moveItem(at: index, to: backup)
            try fm.createDirectory(at: index, withIntermediateDirectories: false)
            try rejects({
                if command == "resume" { try queue.resume(id) }
                else { try queue.control(id, .cancel) }
            }, "Unsaved command was accepted")
            try check(queue.storeFailed && harness.started == [intent.checkpoint], "An unsaved command started another worker")
            let before = try JSONDecoder().decode([CloudTransferQueue.Job].self, from: previous)[0]
            let after = queue.snapshot()[0]
            try check(after.state == before.state && after.requested == before.requested &&
                      after.failure == before.failure && after.previousFailure == before.previousFailure &&
                      after.holdsReservation, "Unsaved command changed the visible failure or released its reservation")
            try fm.removeItem(at: index)
            try fm.moveItem(at: backup, to: index)
        }
        pass("unsaved cloud Resume and Cancel preserve failed state, diagnostics and reservations without replaying the worker")
        for size: Int64 in [0, 87] {
            let path = area("download-counts-\(size)")
            let request = CloudTransferQueue.Request(kind: .download, checkpoint: UUID(), bindings: [.init(endpoint: "test", account: "account-a")],
                source: "synthetic:/Source", destination: "synthetic:/Target", remote: [.init(namespace: "owned", components: ["Source"], writing: false)], local: [])
            let counts = CloudTransferQueue.Progress(phase: .verifying, bytes: size, total: size, files: size == 0 ? 0 : 2, fileTotal: size == 0 ? 0 : 2)
            var result = success(request); result.completedProgress = counts
            var queue: CloudTransferQueue? = try CloudTransferQueue(directory: path, validateBindings: { _ in }) { _, progress in
                progress(.init(phase: .reading)) // periodic UI tick may be stale
                return result
            }
            let id = try queue!.enqueue(request)
            let interrupted = try Data(contentsOf: path.appendingPathComponent("queue-v1.json"))
            try await wait { queue!.snapshot()[0].state == .completed }
            try check(queue!.snapshot()[0].progress == counts, "Verified download counters were replaced by stale meter state")
            queue = nil
            try interrupted.write(to: path.appendingPathComponent("queue-v1.json"), options: .atomic)
            let reopened = try CloudTransferQueue(directory: path, validateBindings: { _ in throw CloudTransferQueue.Failure.invalid }, execute: { _, _ in throw CloudTransferQueue.Failure.invalid })
            try check(reopened.snapshot()[0].id == id && reopened.snapshot()[0].state == .completed && reopened.snapshot()[0].progress == counts,
                      "Receipt-before-index reopen lost download counters or contacted provider")
            pass("download receipt restores exact completed counters after interrupted index, without provider access; bytes=\(size)")
        }
        do {
            for mode in ["unknown-total", "negative", "files", "phase", "wrong-kind"] {
                var request = request("bad-download-counts")
                if mode != "wrong-kind" {
                    request = .init(kind: .download, checkpoint: request.checkpoint, bindings: request.bindings,
                                    source: request.source, destination: request.destination, remote: request.remote, local: [])
                }
                var result = success(request)
                var counts = CloudTransferQueue.Progress(phase: .verifying, bytes: 7, total: 7, files: 1, fileTotal: 1)
                if mode == "unknown-total" { counts.total = nil }
                if mode == "negative" { counts.bytes = -1 }
                if mode == "files" { counts.fileTotal = 2 }
                if mode == "phase" { counts.phase = .reading }
                result.completedProgress = counts
                let queue = try CloudTransferQueue(directory: area("invalid-download-\(mode)"), validateBindings: { _ in }, execute: { _, _ in result })
                let id = try queue.enqueue(request)
                try await wait { queue.snapshot()[0].state == .failed }
                try check(try queue.result(id) == nil, "Malformed or non-download counters became a completion receipt")
            }
            pass("unknown/negative/incomplete/wrong-phase/non-download completion counters cannot create a success receipt")
        }
        do {
            let object = CloudUndoPayload.Object(id: "original-file", name: "New.txt", path: nil, parent: "new-parent", parentPath: nil, content: ["": "file"])
            var file = CloudUndoPayload(endpoint: "native", account: "native:root", kind: "nativeMove", current: object,
                originalName: "Old.txt", originalParent: "original-parent")
            file.nativeAtomicMove = .init(nonce: UUID(), drive: "owned-drive")
            file.nativeAtomicMove?.version = 2; file.nativeAtomicMove?.isDirectory = false
            try file.validate()
            let decoded = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(file)); try decoded.validate()
            try check(decoded == file, "Typed metadata file move changed through JSON")
            var missing = file; missing.nativeAtomicMove = nil
            var legacy = file; legacy.nativeAtomicMove?.version = 1
            var ambiguous = file; ambiguous.nativeAtomicMove?.isDirectory = nil
            var folder = file; folder.nativeAtomicMove?.isDirectory = true
            var alias = file; alias.originalParentPath = "/unbound"
            let generic = CloudUndoPayload(endpoint: file.endpoint, account: file.account, kind: "remove", current: object)
            for bad in [missing, legacy, ambiguous, folder, alias, generic] {
                try rejects({ try bad.validate() }, "Metadata-only file marker escaped its raw-ID move format")
            }
            pass("native metadata-file format2 roundtrips; literal file marker cannot grant generic remove/copy, old-format, directory or alias authority")
        }
        do {
            let path = area("metadata-file-progress")
            let request = CloudTransferQueue.Request(kind: .crossMove, checkpoint: UUID(), bindings: [.init(endpoint: "native", account: "native:root")],
                source: "native:/Old.txt", destination: "native:/New.txt", remote: [.init(namespace: "owned", components: ["New.txt"], writing: true)], local: [])
            var undo = CloudUndoPayload(endpoint: "native", account: "native:root", kind: "nativeMove",
                current: .init(id: "original-file", name: "New.txt", path: nil, parent: "new-parent", parentPath: nil, content: ["": "file"]),
                originalName: "Old.txt", originalParent: "original-parent")
            undo.nativeAtomicMove = .init(nonce: request.checkpoint, drive: "owned-drive"); undo.nativeAtomicMove?.version = 2; undo.nativeAtomicMove?.isDirectory = false
            let result = CloudTransferQueue.Result(operations: [.cloud(record: .init(action: "Move", source: request.source, destination: request.destination, actionKey: "move", undo: undo))])
            var q: CloudTransferQueue? = try CloudTransferQueue(directory: path, validateBindings: { _ in }, execute: { _, _ in result })
            let id = try q!.enqueue(request)
            let interruptedIndex = try Data(contentsOf: path.appendingPathComponent("queue-v1.json"))
            try await wait { q!.snapshot()[0].state == .completed }
            try check(q!.snapshot()[0].progress.files == 1 && q!.snapshot()[0].progress.fileTotal == 1 && q!.snapshot()[0].progress.bytes == 0 && q!.snapshot()[0].progress.total == nil, "Metadata completion retained zero/unknown file count or invented bytes")
            q = nil
            try interruptedIndex.write(to: path.appendingPathComponent("queue-v1.json"), options: .atomic)
            let reopened = try CloudTransferQueue(directory: path, validateBindings: { _ in throw CloudTransferQueue.Failure.invalid }, execute: { _, _ in throw CloudTransferQueue.Failure.invalid })
            try check(reopened.snapshot()[0].id == id && reopened.snapshot()[0].state == .completed && reopened.snapshot()[0].progress.files == 1 && reopened.snapshot()[0].progress.fileTotal == 1 && reopened.snapshot()[0].progress.bytes == 0 && reopened.snapshot()[0].progress.total == nil,
                "Durable metadata receipt failed to recover truthful completed file progress")
            pass("committed native metadata-file receipt normalizes one file/zero payload bytes, including controlled receipt-before-index cold recovery")
        }
        for mode in ["move", "copy", "directory"] {
            let path = area("cross-recovery-progress-\(mode)"), harness = Harness()
            let isMove = mode == "move", isDirectory = mode == "directory"
            let request = CloudTransferQueue.Request(kind: isMove ? .crossMove : .crossCopy, checkpoint: UUID(),
                bindings: [.init(endpoint: "source", account: "source-account"), .init(endpoint: "target", account: "target-account")],
                source: "source:/Original.txt", destination: "target:/Result.txt",
                remote: [.init(namespace: "target", components: ["Result.txt"], writing: true)], local: [])
            let digest = "sha256:" + Data(repeating: 7, count: 32).base64EncodedString()
            let content = isDirectory ? ["": "directory", "Nested.txt": digest] : ["": digest]
            let target = CloudUndoPayload.Object(id: "new-target", name: "Result.txt", path: "/Result.txt", parent: nil, parentPath: "/", content: content)
            var undo = CloudUndoPayload(endpoint: "target", account: "target-account", kind: isMove ? "crossMove" : "remove", current: target)
            if isMove {
                let recoveryName = ".OpenCommander-Moved-" + UUID().uuidString
                let recovery = CloudUndoPayload.Object(id: "source-object", name: recoveryName, path: "/" + recoveryName, parent: nil, parentPath: "/", content: content)
                undo.sourceRestore = .init(endpoint: "source", account: "source-account", recovery: recovery,
                    name: "Original.txt", parent: nil, parentPath: "/")
            }
            let result = CloudTransferQueue.Result(operations: [.cloud(record: .init(action: mode, source: request.source,
                destination: request.destination, actionKey: isMove ? "move" : "copy", undo: undo))])
            let saved = CloudTransferQueue.Progress(phase: .verifying, bytes: 37, total: isMove ? 87 : nil,
                files: 0, fileTotal: isDirectory ? 3 : 1)
            var queue: CloudTransferQueue? = try .init(directory: path, validateBindings: { _ in }, execute: harness.execute)
            let id = try queue!.enqueue(request)
            try await wait { harness.pending[request.checkpoint] != nil }
            harness.progress[request.checkpoint]?(saved)
            try queue!.control(id, .pause)
            harness.stop(request)
            try await wait { queue!.snapshot()[0].state == .paused }
            queue = nil
            let index = path.appendingPathComponent("queue-v1.json")
            let staleIndex = try Data(contentsOf: index)

            var reads = 0
            queue = try .init(directory: path, reconcileCancellation: { _ in reads += 1; return result },
                validateBindings: { _ in }, execute: HarnessProxy.none)
            try queue!.control(id, .cancel)
            try await wait { queue!.snapshot()[0].state == .completed || queue!.snapshot()[0].state == .failed }
            let expected: CloudTransferQueue.Progress = isDirectory ? saved : .init(phase: .verifying,
                bytes: saved.total ?? saved.bytes, total: saved.total, files: 1, fileTotal: 1)
            try check(queue!.snapshot()[0].state == .completed && reads == 1 && queue!.snapshot()[0].progress == expected,
                "Cold Cancel failed to restore verified completion counters for \(mode)")
            queue = nil
            try staleIndex.write(to: index, options: .atomic)
            let reopened = try CloudTransferQueue(directory: path, validateBindings: { _ in throw CloudTransferQueue.Failure.invalid }, execute: HarnessProxy.none)
            try check(reopened.snapshot()[0].id == id && reopened.snapshot()[0].state == .completed &&
                reopened.snapshot()[0].progress == expected, "Reopening a stale index lost cross-cloud progress for \(mode)")
        }
        pass("cross-cloud cold Cancel and stale-index reopen report one verified file, retain known and unknown byte totals, and preserve directory counters")
        do {
            let path = area("retirement"), original = request("retired"), h = Harness()
            var q: CloudTransferQueue? = try CloudTransferQueue(directory: path, validateBindings: { _ in throw CloudTransferQueue.Failure.invalid }, execute: h.execute)
            let id = try q!.enqueue(original); try q!.control(id, .cancel)
            try await wait { q!.snapshot()[0].state == .cancelled }
            let oldIndex = try Data(contentsOf: path.appendingPathComponent("queue-v1.json"))
            try q!.forget(id)
            try check(q!.snapshot().isEmpty && q!.ownsCheckpoint(original.checkpoint) && h.started.isEmpty, "Forgotten Cancel lost checkpoint ownership")
            let bytes = try Data(contentsOf: path.appendingPathComponent("queue-v1.json"))
            let index = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
            try check(index["version"] as? Int == 2 && index["retiredFormat"] as? Int == 2 && index["retiredCount"] as? Int == 1, "Retirement remains readable by old index-v1 readers or lost marker count")
            try rejects({ _ = try q!.enqueue(original) }, "Retired intent admitted again")
            var changed = CloudTransferQueue.Request(kind: .crossCopy, checkpoint: original.checkpoint, bindings: original.bindings,
                source: original.source, destination: original.destination, remote: original.remote, local: original.local)
            changed.intent = original.intent
            try rejects({ _ = try q!.enqueue(changed) }, "Retired UUID admitted under another kind")
            let fresh = request("retired"), freshID = try q!.enqueue(fresh)
            try q!.control(freshID, .cancel); try await wait { q!.snapshot()[0].state == .cancelled }; try q!.forget(freshID)
            try check(q!.ownsCheckpoint(fresh.checkpoint) && q!.snapshot().isEmpty, "Retirement blocked a newly requested operation at the same path")
            q = nil
            var legacy = try JSONSerialization.jsonObject(with: Data(contentsOf: path.appendingPathComponent("queue-v1.json"))) as! [String: Any]
            legacy["retiredFormat"] = 1; legacy.removeValue(forKey: "retiredCount")
            try JSONSerialization.data(withJSONObject: legacy).write(to: path.appendingPathComponent("queue-v1.json"), options: .atomic)
            q = try CloudTransferQueue(directory: path, validateBindings: { _ in throw CloudTransferQueue.Failure.invalid }, execute: h.execute)
            try check(q!.snapshot().isEmpty && q!.ownsCheckpoint(original.checkpoint) && h.started.isEmpty, "Retired ownership lost on cold reopen")
            q = nil
            // Controlled saved-index crash state: marker fsynced, old cancelled
            // index still present. No provider action may be inferred/replayed.
            try oldIndex.write(to: path.appendingPathComponent("queue-v1.json"), options: .atomic)
            q = try CloudTransferQueue(directory: path, validateBindings: { _ in throw CloudTransferQueue.Failure.invalid }, execute: h.execute)
            try check(q!.snapshot()[0].state == .cancelled && q!.ownsCheckpoint(original.checkpoint), "Marker-before-index crash lost Cancel")
            try q!.forget(id); try check(q!.snapshot().isEmpty && q!.isRetired(original.checkpoint), "Retrying interrupted forget lost retirement")
            pass("cancelled forget retains durable checkpoint ownership, refuses UUID/kind replay, upgrades index to v2 and survives controlled marker-before-index crash")
        }
        do {
            let path = area("retired-corruption"), original = request("retired-corruption")
            let q = try CloudTransferQueue(directory: path, validateBindings: { _ in throw CloudTransferQueue.Failure.invalid }, execute: HarnessProxy.none)
            let id = try q.enqueue(original); try q.control(id, .cancel); try await wait { q.snapshot()[0].state == .cancelled }; try q.forget(id)
            let marker = path.appendingPathComponent("RetiredCheckpoints").appendingPathComponent(original.checkpoint.uuidString + ".json")
            var record = try JSONSerialization.jsonObject(with: Data(contentsOf: marker)) as! [String: Any]; record["version"] = 2
            try JSONSerialization.data(withJSONObject: record).write(to: marker, options: .atomic)
            try check(q.isRetired(original.checkpoint) && q.storeFailed && q.ownsCheckpoint(UUID()), "Malformed retirement marker released ownership instead of failing closed")
            try rejects({ _ = try q.enqueue(request("unrelated")) }, "Failed retirement store admitted new provider work")
            pass("malformed retirement marker fails closed, preserves ownership and blocks further provider work")
        }
        do {
            let path = area("retired-missing"), original = request("retired-missing")
            var q: CloudTransferQueue? = try CloudTransferQueue(directory: path, validateBindings: { _ in throw CloudTransferQueue.Failure.invalid }, execute: HarnessProxy.none)
            let id = try q!.enqueue(original); try q!.control(id, .cancel); try await wait { q!.snapshot()[0].state == .cancelled }; try q!.forget(id); q = nil
            let directory = path.appendingPathComponent("RetiredCheckpoints")
            try fm.moveItem(at: directory, to: path.appendingPathComponent("RetiredKept"))
            try rejects({ _ = try CloudTransferQueue(directory: path, validateBindings: { _ in }, execute: HarnessProxy.none) }, "Missing v2 retirement directory silently recreated")
            try check(!fm.fileExists(atPath: directory.path), "Invalid retirement store was recreated")
            pass("v2 queue refuses missing retirement directory without recreating an empty ownership ledger")
        }
        do {
            let path = area("retired-file-missing"), original = request("retired-file-missing")
            var q: CloudTransferQueue? = try CloudTransferQueue(directory: path, validateBindings: { _ in throw CloudTransferQueue.Failure.invalid }, execute: HarnessProxy.none)
            let id = try q!.enqueue(original); try q!.control(id, .cancel); try await wait { q!.snapshot()[0].state == .cancelled }; try q!.forget(id)
            let marker = path.appendingPathComponent("RetiredCheckpoints").appendingPathComponent(original.checkpoint.uuidString + ".json")
            try fm.moveItem(at: marker, to: path.appendingPathComponent("KeptMarker.json"))
            try check(q!.ownsCheckpoint(original.checkpoint) && q!.storeFailed, "Missing retirement marker released cancelled checkpoint ownership")
            q = nil
            try rejects({ _ = try CloudTransferQueue(directory: path, validateBindings: { _ in }, execute: HarnessProxy.none) }, "Missing retirement marker was accepted on cold reopen")
            try check(!fm.fileExists(atPath: marker.path), "Missing retirement marker was silently recreated")
            pass("missing individual retirement marker fails closed both live and after restart; deliberately moved own marker preserved")
        }
        do {
            let path = area("retired-crash"), original = request("retired-crash"), h = Harness()
            var q: CloudTransferQueue? = try CloudTransferQueue(directory: path.appendingPathComponent("queue"), validateBindings: { _ in throw CloudTransferQueue.Failure.invalid }, execute: h.execute)
            let id = try q!.enqueue(original); try q!.control(id, .cancel); try await wait { q!.snapshot()[0].state == .cancelled }; q = nil
            let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--retired-child", path.path]; try child.run()
            defer { if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit() } }
            try await wait { !child.isRunning }
            child.waitUntilExit()
            try check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL && (try Data(contentsOf: path.appendingPathComponent("ready.txt"))) == Data("forgotten".utf8), "Retirement child missed exact SIGKILL boundary")
            q = try CloudTransferQueue(directory: path.appendingPathComponent("queue"), validateBindings: { _ in throw CloudTransferQueue.Failure.invalid }, execute: h.execute)
            try check(q!.snapshot().isEmpty && q!.ownsCheckpoint(original.checkpoint) && h.started.isEmpty, "Real process death revived removed Cancel")
            try rejects({ _ = try q!.enqueue(original) }, "Real retired intent re-admitted after SIGKILL")
            pass("actual owned child SIGKILL after fsynced forget preserves cancelled ownership with no card, execution or re-admission")
        }
        do {
            let a = request("first", path: ["Prüfung", "A.txt"])
            let b = request("second", path: ["PRU\u{308}FUNG"])
            try check(a.conflicts(b), "case/NFC ancestor not reserved")
            try check(!a.conflicts(request("sibling", path: ["Prüfung2"])), "string-prefix sibling falsely blocked")
            try check(!a.conflicts(request("different-account", namespace: "storage-b", path: [])), "separate storage blocked")
            try check(!request("r", path: [], writing: false).conflicts(request("r2", writing: false)), "read/read conflict")
            try check(a.conflicts(request("root", path: [])), "root write did not reserve descendants")
            try rejects({ try request("bad", path: [".."]).validate() }, "dotdot accepted")
            try rejects({ try request("bad", path: ["a/b"]).validate() }, "slash accepted")
            pass("remote account namespace, Unicode/case, ancestor and read/read reservations; malformed paths refused")
        }
        do {
            let h = Harness(), shared = "actual-shared-namespace"
            let a = CloudTransferQueue.Request(kind: .upload, checkpoint: UUID(), bindings: [.init(endpoint: "home-profile", account: "owned-a")],
                source: "synthetic:/home", destination: "synthetic:/home/Share/Proof.txt", remote: [
                    .init(namespace: "home-namespace", components: ["Share", "Proof.txt"], writing: true),
                    .init(namespace: shared, components: ["Proof.txt"], writing: true)], local: [])
            let b = request("direct-alias", namespace: shared, path: ["Proof.txt"])
            let c = request("independent", namespace: shared, path: ["Other.txt"])
            let q = try CloudTransferQueue(directory: area("multiple-scopes"), limit: 2, validateBindings: { _ in }, execute: h.execute)
            let ai = try q.enqueue(a), bi = try q.enqueue(b), ci = try q.enqueue(c)
            try await wait { h.started.count == 2 }
            try check(h.started.contains(a.checkpoint) && h.started.contains(c.checkpoint) && !h.started.contains(b.checkpoint), "Secondary namespace claim ignored or sibling serialized")
            try check(q.snapshot().first { $0.id == bi }?.blockingTransferIDs.contains("cloud-" + ai.uuidString) == true, "Alias blocker not reported")
            h.complete(c); try await wait { q.snapshot().first { $0.id == ci }?.state == .completed }
            try check(!h.started.contains(b.checkpoint), "Free slot bypassed secondary alias reservation")
            h.complete(a); try await wait { q.snapshot().first { $0.id == ai }?.state == .completed }
            try check(!h.started.contains(b.checkpoint), "Verified receipt released alias before History/cleanup acknowledgement")
            try q.acknowledgeHistory(ai); try await wait { h.started.contains(b.checkpoint) }
            h.complete(b); try await wait { q.snapshot().allSatisfy { $0.state == .completed } }
            let retained = q.snapshot().first { $0.id == ai }!.request
            try check(retained.remote == a.remote, "Queue dropped an admitted physical scope")
            pass("actual scheduler honors secondary shared namespace aliases, runs independent siblings and retains every claim")
        }
        do {
            func many(_ prefix: String, extra: Bool = false) -> CloudTransferQueue.Request {
                .init(kind: .upload, checkpoint: UUID(), bindings: [.init(endpoint: "owned", account: "owned")],
                      source: "synthetic:/many", destination: "synthetic:/many-target", remote: (0..<(extra ? 2049 : 2048)).map {
                    .init(namespace: prefix + String($0), components: ["Prüfung", "Proof.txt"], writing: true)
                }, local: [])
            }
            let a = many("namespace-"), b = many("different-")
            try a.validate(); try b.validate()
            try rejects({ try many("too-many-", extra: true).validate() }, "Unbounded multi-storage request accepted")
            let start = ProcessInfo.processInfo.systemUptime
            for _ in 0..<20 {
                try check(!a.conflicts(b), "Unrelated large namespace sets conflict")
                try check(!a.coordinatedClaim.conflicts(b.coordinatedClaim), "Coordinator conflated unrelated namespace sets")
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            try check(elapsed < 5, "Large alias comparison stalls the scheduler")
            let match = request("matching", namespace: "namespace-2047", path: ["PRU\u{308}FUNG", "Proof.txt", "child"])
            try check(a.conflicts(match) && a.coordinatedClaim.conflicts(match.coordinatedClaim), "Last physical namespace lost Unicode/ancestor protection")
            pass("2048-scope bound, Unicode/ancestor protection and indexed queue/coordinator comparisons (20 batches, \(elapsed)s)")
        }
        do {
            let target = area("physical"), alias = area("alias")
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            try fm.createSymbolicLink(at: alias, withDestinationURL: target)
            let old = try CloudTransferQueue.LocalAccess(alias.appendingPathComponent("entry"), writing: true)
            try fm.removeItem(at: alias)
            try fm.createDirectory(at: alias, withIntermediateDirectories: false)
            let one = request("a", namespace: "a", local: [old])
            let two = request("b", namespace: "b", local: [try .init(target.appendingPathComponent("entry/child"), writing: false)])
            try check(one.conflicts(two), "symlink parent retarget released physical reservation")
            pass("local reservations retain original physical parent after symlink retarget")
        }
        do {
            let h = Harness()
            let q = try CloudTransferQueue(directory: area("schedule"), limit: 2, validateBindings: { _ in }, execute: h.execute)
            let a = request("a", path: ["Shared"]), b = request("b", path: ["shared", "child"]), c = request("c"), d = request("d")
            let ai = try q.enqueue(a), bi = try q.enqueue(b), ci = try q.enqueue(c), di = try q.enqueue(d)
            try await wait { h.started.count == 2 }
            try check(Set(h.started) == Set([a.checkpoint, c.checkpoint]), "blocked first candidate prevented independent job")
            try check(q.snapshot().first { $0.id == bi }?.waitingForPaths == true, "path waiting missing")
            try q.setLimit(1); h.complete(a)
            try await wait { q.snapshot().first { $0.id == ai }?.state == .completed }
            try check(h.started.count == 2, "lowered limit cancelled or overstarted work")
            try q.acknowledgeHistory(ai)
            h.complete(c); try await wait { h.started.count == 3 }
            try check(h.started.last == b.checkpoint, "FIFO newly unblocked job not run")
            try q.setLimit(2); try await wait { h.started.count == 4 }
            h.complete(b); h.complete(d)
            try await wait { q.snapshot().allSatisfy { $0.state == .completed } }
            try check([ai, bi, ci, di].allSatisfy { id in q.snapshot().contains { $0.id == id && $0.fraction == 1 } }, "completion meters not exact")
            pass("bounded concurrency, conflicting FIFO wait, independent bypass, limit shrink and expansion")
        }
        do {
            let path = area("pause-all-overlapping")
            let h = Harness(), a = request("batch-a", path: ["Shared"]), b = request("batch-b", path: ["Shared", "Child"])
            func open() throws -> CloudTransferQueue {
                try .init(directory: path, limit: 1, coordinator: CommanderTransferCoordinator(limit: 1, owners: [.cloud]),
                          validateBindings: { _ in }, execute: h.execute)
            }
            var q: CloudTransferQueue? = try open()
            let ai = try q!.enqueue(a), bi = try q!.enqueue(b)
            try await wait { h.started == [a.checkpoint] }
            try q!.pauseAll(); h.stop(a)
            try await wait { q!.snapshot().allSatisfy { $0.state == .paused } }
            try check(q!.snapshot().first { $0.id == ai }?.holdsReservation == true &&
                      q!.snapshot().first { $0.id == bi }?.holdsReservation == false,
                      "Pause all reserved a path for a job that had never started")
            q = nil; q = try open()
            try check(h.started.count == 1 && q!.snapshot().first { $0.id == bi }?.holdsReservation == false,
                      "Queue reopen granted a path reservation to a never-started job")
            try q!.resumeAll()
            try await wait { h.started == [a.checkpoint, a.checkpoint] }
            try check(q!.snapshot().first { $0.id == bi }?.waitingForPaths == true, "Conflicting job passed the original reservation")
            h.complete(a); try await wait { q!.snapshot().first { $0.id == ai }?.state == .completed }
            try q!.acknowledgeHistory(ai)
            try await wait { h.started == [a.checkpoint, a.checkpoint, b.checkpoint] }
            h.complete(b); try await wait { q!.snapshot().allSatisfy { $0.state == .completed } }
            pass("Pause all and cold Resume all serialize overlapping cloud jobs without a never-started reservation deadlock")
        }
        do {
            let h = Harness(), a = request("pause"), b = request("pause-child", path: ["pause", "child"])
            let q = try CloudTransferQueue(directory: area("pause"), limit: 1, validateBindings: { _ in }, execute: h.execute)
            let ai = try q.enqueue(a), bi = try q.enqueue(b)
            try await wait { h.started.count == 1 }
            try q.control(ai, .pause)
            try check(q.snapshot().first { $0.id == ai }?.state == .running && h.started.count == 1, "pause released still-running worker")
            h.stop(a); try await wait { q.snapshot().first { $0.id == ai }?.state == .paused }
            try check(q.snapshot().first { $0.id == bi }?.waitingForPaths == true, "paused source released destination")
            try q.control(ai, .cancel); try await wait { h.started.count == 2 }
            h.complete(b); try await wait { q.snapshot().last?.state == .completed }
            try check(q.snapshot().first?.state == .cancelled, "cancelled paused job state incorrect")
            pass("pause retains live worker slot and paths; explicit cancellation releases settled reservation")
        }
        do {
            let h = Harness(), a = request("cancel"), b = request("other")
            let q = try CloudTransferQueue(directory: area("cancel"), limit: 1, validateBindings: { _ in }, execute: h.execute)
            let ai = try q.enqueue(a); _ = try q.enqueue(b)
            try await wait { h.started.count == 1 }
            try q.control(ai, .cancel); try q.control(ai, .pause)
            try check(q.snapshot().first?.requested == .cancel && h.started.count == 1, "late pause changed cancellation/slot")
            h.stop(a); try await wait { h.started.count == 2 }; h.complete(b)
            try await wait { q.snapshot().last?.state == .completed }
            pass("cancel cannot be changed by delayed pause; next job waits for actual worker exit")
        }
        do {
            let h = Harness(), a = request("failed"), b = request("dependent", path: ["failed", "child"])
            let q = try CloudTransferQueue(directory: area("failed"), validateBindings: { _ in }, execute: h.execute)
            let ai = try q.enqueue(a); _ = try q.enqueue(b)
            try await wait { h.started.count == 1 }; h.stop(a, error: POSIXError(.ENETDOWN))
            try await wait { q.snapshot().first?.state == .failed }
            try check(h.started.count == 1 && q.snapshot().last?.waitingForPaths == true, "failed recovery paths released")
            try q.resume(ai); try await wait { h.started.count == 2 }; h.complete(a)
            try await wait { q.snapshot().first { $0.id == ai }?.state == .completed }
            try check(h.started.count == 2, "Retry released completed receipt before ownership acknowledgement")
            try q.acknowledgeHistory(ai)
            try await wait { h.started.count == 3 }; h.complete(b)
            try await wait { q.snapshot().allSatisfy { $0.state == .completed } }
            pass("failed checkpoint keeps reserved paths until same-job retry succeeds")
        }
        do {
            let h = Harness(), a = request("peer")
            var busy = true
            let q = try CloudTransferQueue(directory: area("peer"), peerConflict: { _ in busy }, validateBindings: { _ in }, execute: h.execute)
            let id = try q.enqueue(a)
            await Task.yield()
            try check(h.started.isEmpty && q.snapshot()[0].waitingForPaths, "peer reservation not respected")
            busy = false; q.reconsider(); try await wait { h.started.count == 1 }; h.complete(a)
            try await wait { q.snapshot()[0].state == .completed }
            try check(q.snapshot()[0].id == id, "reconsider replaced job")
            pass("external local-queue reservation blocks cloud start until explicit authoritative reconsideration")
        }
        do {
            let h = Harness(), a = request("cancel-validation")
            var gate: CheckedContinuation<Void, Never>?
            let q = try CloudTransferQueue(directory: area("cancel-validation"), validateBindings: { _ in
                await withCheckedContinuation { gate = $0 }
            }, execute: h.execute)
            let id = try q.enqueue(a); try await wait { gate != nil }
            try q.control(id, .cancel); gate?.resume(); gate = nil
            try await wait { q.snapshot()[0].state == .cancelled }
            try check(h.started.isEmpty, "cancelled account check entered provider executor")
            pass("cancellation during noncooperative account validation never starts a provider mutation")
        }
        do {
            let worker = Harness(), original = request("cancel-rejected-binding")
            let path = area("cancel-rejected-binding")
            var validation: CheckedContinuation<Void, Error>?
            var reads = 0
            let recover: CloudTransferQueue.CancellationRecovery = { request in
                reads += 1; return success(request)
            }
            var queue: CloudTransferQueue? = try .init(directory: path, reconcileCancellation: recover,
                validateBindings: { _ in try await withCheckedThrowingContinuation { validation = $0 } }, execute: worker.execute)
            let id = try queue!.enqueue(original)
            try await wait { validation != nil }
            try queue!.control(id, .cancel)
            validation?.resume(throwing: NSError(domain: "OpenCommander.Cloud", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "cloud_google_login_expired"]))
            validation = nil
            try await wait { queue!.snapshot()[0].state == .failed }
            try check(reads == 0 && worker.started.isEmpty && queue!.snapshot()[0].holdsReservation &&
                      queue!.snapshot()[0].coldCancellationRecovery == true && !queue!.snapshot()[0].canForget,
                      "Rejected binding let Cancel inspect the wrong account or drop its reservation")
            queue = nil
            queue = try .init(directory: path, reconcileCancellation: recover, validateBindings: { _ in }, execute: worker.execute)
            try check(queue!.snapshot()[0].state == .paused && reads == 0, "Reopen did not preserve a passive Cancel")
            try queue!.resume(id)
            try await wait { queue!.snapshot()[0].state == .completed }
            try check(reads == 1 && worker.started.isEmpty && (try queue!.result(id)) != nil,
                      "Restored binding replayed a transfer or lost the original receipt")
            pass("Cancel during rejected account validation persists without a provider read until the bound account is restored")
        }
        do {
            let path = area("descriptor-flags")
            let q = try CloudTransferQueue(directory: path, validateBindings: { _ in }, execute: HarnessProxy.none)
            var matches = 0
            for descriptor: Int32 in 0..<1024 {
                var bytes = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                if fcntl(descriptor, F_GETPATH, &bytes) == 0 && String(cString: bytes).hasPrefix(path.path) {
                    try check(fcntl(descriptor, F_GETFD) & FD_CLOEXEC != 0, "queue lease descriptor leaks through exec")
                    matches += 1
                }
            }
            try check(matches >= 2 && q.snapshot().isEmpty, "private directory/lease descriptors not inspected")
            pass("queue directory and lease descriptors close on exec, preventing child-process lock inheritance")
        }
        do {
            let h = Harness(), a = request("binding"), b = request("dependent-binding", path: ["binding", "child"])
            var account = "account-a", checks = 0
            let q = try CloudTransferQueue(directory: area("binding"), validateBindings: { bindings in
                checks += 1
                guard bindings.allSatisfy({ $0.account == account }) else { throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_account"]) }
            }, execute: h.execute)
            let id = try q.enqueue(a); _ = try q.enqueue(b)
            try await wait { h.started.count == 1 }
            try q.control(id, .pause); h.stop(a)
            try await wait { q.snapshot()[0].state == .paused }
            account = "different-account"
            try q.resume(id); try await wait { q.snapshot()[0].state == .failed }
            try check(h.started.count == 1 && checks == 2 && q.snapshot().last?.waitingForPaths == true,
                      "changed account executed old checkpoint or released paths")
            try check(q.snapshot()[0].request.bindings[0].account == "account-a", "account binding silently reassigned")
            guard let failure = q.snapshot()[0].failure else { throw TestFailure(message: "Account mismatch lost its error") }
            let restored = try JSONDecoder().decode(HistoryFailure.self, from: JSONEncoder().encode(failure))
            try check(restored.transferMessage == L10n.get("cloud_transfer_original_connection") &&
                      restored.undoMessage == L10n.get("cloud_undo_account") &&
                      EarlierTransferFailure(failure: restored).message == restored.transferMessage,
                      "Persisted transfer mismatch rendered as an Undo error")
            account = "account-a"
            try q.resume(id); try await wait { h.started.count == 2 }; h.complete(a)
            try await wait { q.snapshot()[0].state == .completed }
            try q.acknowledgeHistory(id)
            try await wait { h.started.count == 3 }; h.complete(b)
            try await wait { q.snapshot().allSatisfy { $0.state == .completed } }
            pass("fresh account validation precedes each execution/retry; changed identity never inherits old job")
        }
        do {
            var clock: TimeInterval = 10
            let h = Harness(), a = request("clock")
            var q: CloudTransferQueue? = try .init(directory: area("clock"), uptime: { clock }, validateBindings: { _ in }, execute: h.execute)
            let id = try q!.enqueue(a); try await wait { h.started.count == 1 }
            clock = 17
            h.progress[a.checkpoint]?(.init(phase: .verifying, bytes: 100, total: 100, files: 1, fileTotal: 1))
            try check(q!.snapshot()[0].fraction == 0.99 && q!.snapshot()[0].elapsed == 7, "progress falsely complete or wrong elapsed")
            h.progress[a.checkpoint]?(.init(bytes: -1, total: 100))
            try check(q!.snapshot()[0].progress.bytes == 100, "invalid progress adopted")
            try q!.control(id, .pause); h.stop(a); try await wait { q!.snapshot()[0].state == .paused }
            q = nil; await Task.yield(); clock = 1000
            q = try .init(directory: area("clock"), uptime: { clock }, validateBindings: { _ in }, execute: h.execute)
            try check(q!.snapshot()[0].elapsed == 7 && q!.snapshot()[0].state == .paused && h.started.count == 1, "reopen auto-ran or counted closed time")
            try q!.resume(id); try await wait { h.started.count == 2 }; clock = 1003; h.complete(a)
            try await wait { q!.snapshot()[0].state == .completed }
            try check(q!.snapshot()[0].elapsed == 10, "resume elapsed not cumulative")
            pass("separate verified completion, invalid progress ignored, active-only elapsed survives reopen")
        }
        do {
            let h = Harness(), a = request("late-success")
            let q = try CloudTransferQueue(directory: area("late-success"), validateBindings: { _ in }, execute: h.execute)
            let id = try q.enqueue(a); try await wait { h.started.count == 1 }; try q.control(id, .cancel)
            h.complete(a); try await wait { q.snapshot()[0].state == .completed }
            try check(try q.result(id) != nil, "verified result missing")
            let receipt = area("late-success").appendingPathComponent(id.uuidString + ".receipt.json")
            try rejects({ try q.forget(id) }, "unacknowledged completion was removed before History")
            try q.forgetCompleted()
            try check(q.snapshot().count == 1 && !q.snapshot()[0].canForget, "bulk removal lost unacknowledged completion")
            var history: CommanderHistoryStore? = try .init(directory: area("late-success-history"))
            _ = try history!.acceptCloud(id: id, operations: q.result(id)!.operations)
            try q.acknowledgeHistory(id)
            try q.forget(id)
            history = nil
            let reopened = try CommanderHistoryStore(directory: area("late-success-history"))
            try check(try reopened.snapshot().history.count == 1, "removed card lost durable History")
            try check(q.snapshot().isEmpty && fm.fileExists(atPath: receipt.path), "card removal deleted undo receipt")
            pass("verified receipt wins late cancellation; single/bulk removal wait for actual fsynced History acknowledgement; card removal preserves receipt and History")
        }
        do {
            let h = Harness(), a = request("wrong-account")
            let q = try CloudTransferQueue(directory: area("wrong-account"), validateBindings: { _ in }, execute: h.execute)
            let id = try q.enqueue(a); try await wait { h.started.count == 1 }
            let object = CloudUndoPayload.Object(id: "id", name: "a", path: "/a", parent: nil, parentPath: nil,
                                                content: ["a": "sha256:" + String(repeating: "A", count: 44)])
            let undo = CloudUndoPayload(endpoint: "test", account: "OTHER", kind: "remove", current: object)
            h.complete(a, result: .init(operations: [.cloud(record: .init(action: "copy", source: a.source, destination: a.destination, undo: undo))]))
            try await wait { q.snapshot()[0].state == .failed }
            try check(try q.result(id) == nil, "foreign account received completion receipt")
            pass("foreign-account Undo result refused before completion receipt")
        }
        do {
            let allowed = area("allowed"), outside = area("outside.txt")
            try fm.createDirectory(at: allowed, withIntermediateDirectories: false); try Data("owned".utf8).write(to: outside)
            let h = Harness(), a = request("outside-copy", local: [try .init(allowed, writing: true)])
            let q = try CloudTransferQueue(directory: area("outside-copy"), validateBindings: { _ in }, execute: h.execute)
            _ = try q.enqueue(a); try await wait { h.started.count == 1 }
            h.complete(a, result: .init(operations: [.copy(files: [FileUndoRecord(source: outside, destination: outside, replacedBackup: nil)])]))
            try await wait { q.snapshot()[0].state == .failed }
            try check(try Data(contentsOf: outside) == Data("owned".utf8), "validation modified outside fixture")
            pass("local Undo destination outside admitted write scope refused without modification")
        }
        do {
            let h = Harness(), a = request("duplicate")
            let q = try CloudTransferQueue(directory: area("duplicate"), validateBindings: { _ in }, execute: h.execute)
            _ = try q.enqueue(a)
            try rejects({ _ = try q.enqueue(a) }, "same checkpoint admitted twice")
            try rejects({ _ = try CloudTransferQueue(directory: area("duplicate"), validateBindings: { _ in }, execute: h.execute) }, "second store owner accepted")
            try await wait { h.started.count == 1 }; h.complete(a)
            try await wait { q.snapshot()[0].state == .completed }
            pass("checkpoint uniqueness and exclusive process-owner lease")
        }
        for corruption in ["symlink", "hardlink", "permissions", "malformed"] {
            let path = area("index-" + corruption), outside = root.appendingPathComponent("index-outside-" + corruption)
            try fm.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try Data("owned sentinel".utf8).write(to: outside); try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: outside.path)
            let index = path.appendingPathComponent("queue-v1.json")
            switch corruption {
            case "symlink": try fm.createSymbolicLink(at: index, withDestinationURL: outside)
            case "hardlink": try fm.linkItem(at: outside, to: index)
            default:
                try Data("invalid".utf8).write(to: index)
                try fm.setAttributes([.posixPermissions: corruption == "permissions" ? 0o644 : 0o600], ofItemAtPath: index.path)
            }
            try rejects({ _ = try CloudTransferQueue(directory: path, validateBindings: { _ in }, execute: HarnessProxy.none) }, "bad index accepted: " + corruption)
            try check(try Data(contentsOf: outside) == Data("owned sentinel".utf8), "bad index touched external link target")
            pass("refuses " + corruption + " index without overwriting corruption or linked file")
        }
        do {
            let outside = area("safe-link-target"), alias = area("unsafe-parent")
            try fm.createDirectory(at: outside, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try fm.createSymbolicLink(at: alias, withDestinationURL: outside)
            try rejects({ _ = try CloudTransferQueue(directory: alias.appendingPathComponent("new"), validateBindings: { _ in }, execute: HarnessProxy.none) }, "symlink ancestor followed")
            try check(!fm.fileExists(atPath: outside.appendingPathComponent("new").path), "symlink parent created directory outside")
            pass("symlink directory ancestors refused before creation or publication")
        }
        do {
            let h = Harness(), a = request("storage-loss"), path = area("storage-loss")
            let q = try CloudTransferQueue(directory: path, validateBindings: { _ in }, execute: h.execute)
            _ = try q.enqueue(a); try await wait { h.started.count == 1 }
            try fm.moveItem(at: path, to: area("moved-store"))
            try fm.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            h.progress[a.checkpoint]?(.init(bytes: 1, total: 100))
            try check(q.storeFailed, "replaced root did not close scheduler")
            try rejects({ _ = try q.enqueue(request("must-not-start")) }, "storage failure admitted another job")
            h.stop(a); try await wait { q.snapshot()[0].state == .paused }
            try check(!fm.fileExists(atPath: path.appendingPathComponent("queue-v1.json").path), "replacement root was written")
            pass("store-root replacement stops admission, cancels worker and never writes replacement directory")
        }
        do {
            let path = area("display-recovery"), h = Harness(), a = request("display-first"), b = request("display-second")
            var q: CloudTransferQueue? = try .init(directory: path, limit: 1, validateBindings: { _ in }, execute: h.execute)
            let ai = try q!.enqueue(a), bi = try q!.enqueue(b)
            try await wait { h.started.count == 1 }
            let index = path.appendingPathComponent("queue-v1.json"), interrupted = try Data(contentsOf: index)
            try q!.control(bi, .pause); try q!.control(ai, .pause); h.stop(a)
            try await wait { q!.snapshot().allSatisfy { $0.state == .paused } }
            q = nil; await Task.yield()
            for mode in ["valid", "throwing", "invalid"] {
                try interrupted.write(to: index); try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path)
                var recovered: [UUID] = [], validations = 0
                q = try .init(directory: path, recoverProgress: { req in
                    recovered.append(req.checkpoint)
                    if req.checkpoint == a.checkpoint {
                        if mode == "throwing" { throw TestFailure(message: "own changed checkpoint") }
                        if mode == "invalid" { return .init(bytes: -1, total: 100) }
                    }
                    return .init(bytes: 40, total: 100, files: 1, fileTotal: 2)
                }, validateBindings: { _ in validations += 1 }, execute: h.execute)
                let rows = q!.snapshot()
                try check(Set(recovered) == Set([a.checkpoint, b.checkpoint]) && recovered.count == 2 && validations == 0 && h.started.count == 1,
                    "Display-only crash recovery contacted provider, restarted work or scanned a row twice")
                try check(rows[1].state == .paused && rows[1].progress.bytes == 40 && rows[1].request == b,
                    "One bad recovered checkpoint damaged another paused row")
                try check(rows[0].state == (mode == "valid" ? .paused : .failed) && rows[0].request == a,
                    "Invalid recovered progress was accepted or immutable request changed")
                if mode == "valid" { try check(rows[0].progress.bytes == 40, "Durable display hint was discarded") }
                q = nil; await Task.yield()
            }
            pass("crash display recovery is local, bounded per row and never auto-runs; invalid/throwing hints fail only their own unchanged job")
        }
        do {
            let path = area("receipt-recovery"), h = Harness(), a = request("receipt-recovery")
            var q: CloudTransferQueue? = try .init(directory: path, validateBindings: { _ in }, execute: h.execute)
            let id = try q!.enqueue(a); try await wait { h.started.count == 1 }
            let index = path.appendingPathComponent("queue-v1.json"), running = try Data(contentsOf: index)
            h.complete(a); try await wait { q!.snapshot()[0].state == .completed }
            q = nil; await Task.yield()
            // Reconstruct the exact crash boundary: durable receipt with the
            // earlier running index. No cloud operation is executed on reopen.
            try running.write(to: index); try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path)
            q = try .init(directory: path, validateBindings: { _ in }, execute: h.execute)
            try check(q!.snapshot()[0].state == .completed && h.started.count == 1, "receipt recovery replayed provider")
            try check(try q!.result(id) != nil, "recovered receipt unreadable")
            q = nil; await Task.yield()
            let receipt = path.appendingPathComponent(id.uuidString + ".receipt.json")
            var json = try JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as! [String: Any]
            json["request"] = Data(repeating: 1, count: 32).base64EncodedString()
            try JSONSerialization.data(withJSONObject: json).write(to: receipt)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: receipt.path)
            try rejects({ _ = try CloudTransferQueue(directory: path, validateBindings: { _ in }, execute: h.execute) }, "receipt fingerprint mismatch accepted")
            pass("verified receipt recovers stale running index without replay; mismatched request receipt refused")
        }
        do {
            let path = area("missing-receipt"), h = Harness(), a = request("missing-receipt")
            var q: CloudTransferQueue? = try .init(directory: path, validateBindings: { _ in }, execute: h.execute)
            let id = try q!.enqueue(a); try await wait { h.started.count == 1 }; h.complete(a)
            try await wait { q!.snapshot()[0].state == .completed }; q = nil; await Task.yield()
            try fm.removeItem(at: path.appendingPathComponent(id.uuidString + ".receipt.json"))
            try rejects({ _ = try CloudTransferQueue(directory: path, validateBindings: { _ in }, execute: h.execute) }, "completed without receipt accepted")
            pass("completed index without verified receipt fails closed")
        }
        for mode in ["completed", "untouched", "partial", "offline", "unavailable-provider", "missing-reconciler", "wrong-account"] {
            let path = area("cold-cancel-" + mode), initial = Harness(), original = request("cold-cancel-" + mode)
            var prior: CloudTransferQueue? = try .init(directory: path, validateBindings: { _ in }, execute: initial.execute)
            let id = try prior!.enqueue(original); try await wait { initial.started.count == 1 }
            try prior!.control(id, .pause); initial.stop(original)
            try await wait { prior!.snapshot()[0].state == .paused }; prior = nil; await Task.yield()
            // A stopped, owned fixture is changed into the index state saved
            // immediately before a process dies during accepted Cancel. Actual
            // SIGKILL/client proof is covered by ProviderDirectoryProcessQA.
            do {
                let store = try CommanderPrivateStore(path)
                guard let data = try store.read("queue-v1.json", maximum: 4 * 1024 * 1024) else { throw TestFailure(message: "missing own index") }
                var index = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                var jobs = index["jobs"] as! [[String: Any]]
                jobs[0]["state"] = "running"; jobs[0]["requested"] = "cancel"; index["jobs"] = jobs
                try store.write(JSONSerialization.data(withJSONObject: index), name: "queue-v1.json", maximum: 4 * 1024 * 1024)
            }
            let resumed = Harness(); var reads = 0, allowedAccount = mode != "wrong-account"
            var available = false
            let recovery: CloudTransferQueue.CancellationRecovery? = mode == "missing-reconciler" ? nil : { request in
                reads += 1
                if mode == "partial" { throw NSError(domain: "OpenCommander.Cloud", code: 1, userInfo: [NSLocalizedDescriptionKey: "cloud_undo_changed"]) }
                if mode == "offline", !available { throw URLError(.networkConnectionLost) }
                if mode == "unavailable-provider", !available {
                    throw CloudTransferQueue.CancellationReadUnavailable(underlying: TestFailure(message: "provider unavailable"))
                }
                return mode == "untouched" ? nil : success(request)
            }
            let queue = try CloudTransferQueue(directory: path, reconcileCancellation: recovery, validateBindings: { _ in
                if !allowedAccount { throw NSError(domain: NSURLErrorDomain, code: NSURLErrorUserAuthenticationRequired) }
            }, execute: resumed.execute)
            try check(queue.snapshot()[0].id == id && queue.snapshot()[0].request == original && queue.snapshot()[0].state == .paused &&
                queue.snapshot()[0].coldCancellationRecovery == true && queue.snapshot()[0].holdsReservation && !queue.snapshot()[0].canForget &&
                reads == 0 && resumed.started.isEmpty, "Cold Cancel lost identity, auto-ran or released ownership")
            try queue.resume(id)
            try await wait { [.completed, .cancelled, .failed].contains(queue.snapshot()[0].state) }
            try check(resumed.started.isEmpty, "Cold cancellation recovery invoked normal transfer executor")
            if mode == "completed" {
                try check(queue.snapshot()[0].state == .completed && reads == 1 && queue.snapshot()[0].coldCancellationRecovery == nil,
                    "Verified Cancel receipt was not reconciled")
            } else if mode == "untouched" {
                try check(queue.snapshot()[0].state == .cancelled && reads == 1 && !queue.snapshot()[0].holdsReservation &&
                    queue.snapshot()[0].canForget && (try queue.result(id)) == nil, "No-op cold Cancel fabricated a success receipt or retained unnecessary paths")
            } else {
                try check(queue.snapshot()[0].state == .failed && queue.snapshot()[0].cancellationRecoveryRequired == true &&
                    queue.snapshot()[0].holdsReservation && !queue.snapshot()[0].canForget && (try queue.result(id)) == nil,
                    "Unresolved cold Cancel released recovery or fabricated success")
                if mode == "partial" {
                    try check(reads == 1 && queue.snapshot()[0].coldCancellationRecovery == nil, "Confirmed partial Cancel did not expose explicit transfer retry")
                    try queue.resume(id); try await wait { resumed.started.count == 1 }; resumed.complete(original)
                    try await wait { queue.snapshot()[0].state == .completed }
                } else if mode == "offline" || mode == "unavailable-provider" {
                    try check(reads == 1 && queue.snapshot()[0].coldCancellationRecovery == true,
                        "Unavailable reconciliation discarded saved Cancel intent")
                    try queue.resume(id)
                    try await wait { queue.snapshot()[0].state == .failed }
                    try check(reads == 2 && resumed.started.isEmpty, "Second unavailable retry entered the ordinary transfer")
                    available = true
                    try queue.resume(id)
                    try await wait { queue.snapshot()[0].state == .completed }
                    try check(reads == 3 && resumed.started.isEmpty, "Reconnect did not reconcile the saved cancellation")
                } else {
                    try check(queue.snapshot()[0].coldCancellationRecovery == true, "Account/unavailable-reader failure discarded saved Cancel intent")
                    if mode == "wrong-account" {
                        try check(reads == 0, "Wrong account entered cancellation reader")
                        allowedAccount = true; try queue.resume(id)
                        try await wait { queue.snapshot()[0].state == .completed }
                        try check(reads == 1 && resumed.started.isEmpty, "Restored binding resumed source mutation instead of saved Cancel")
                    }
                }
            }
            pass("controlled cold-Cancel saved index \(mode): passive reopen, bound read-only first retry, no ordinary executor until explicit partial retry")
        }
        for initialState in [CloudTransferQueue.State.paused, .failed] {
            let fixture = "stopped-cancel-" + initialState.rawValue
            let worker = Harness(), original = request(fixture)
            var reads = 0, allowed = true
            let queue = try CloudTransferQueue(directory: area(fixture), reconcileCancellation: { request in
                reads += 1
                return success(request)
            }, validateBindings: { _ in
                if !allowed { throw URLError(.userAuthenticationRequired) }
            }, execute: worker.execute)
            let id = try queue.enqueue(original)
            try await wait { worker.started.count == 1 }
            if initialState == .paused { try queue.control(id, .pause) }
            worker.stop(original, error: URLError(.networkConnectionLost))
            try await wait { queue.snapshot()[0].state == initialState }
            allowed = false
            try queue.control(id, .cancel)
            try await wait { queue.snapshot()[0].state == .failed }
            try check(reads == 0 && queue.snapshot()[0].coldCancellationRecovery == true &&
                      queue.snapshot()[0].holdsReservation && !queue.snapshot()[0].canForget,
                      "Paused Cancel read an unverified account or released unresolved paths")
            allowed = true
            try queue.resume(id)
            try await wait { queue.snapshot()[0].state == .completed }
            try check(reads == 1 && worker.started.count == 1 && (try queue.result(id)) != nil,
                      "Paused Cancel lost a verified receipt or replayed the transfer")
            pass("\(initialState.rawValue) Cancel preserves binding and reservations, then records an already committed operation without replay")
        }
        do {
            let worker = Harness(), original = request("pause-cancel-recovery"), path = area("pause-cancel-recovery")
            var reads = 0, available = false
            let recover: CloudTransferQueue.CancellationRecovery = { _ in
                reads += 1
                if reads == 1 { throw URLError(.notConnectedToInternet) }
                if !available { try await Task.sleep(nanoseconds: 30_000_000_000) }
                return nil
            }
            var queue: CloudTransferQueue? = try .init(directory: path, reconcileCancellation: recover,
                validateBindings: { _ in }, execute: worker.execute)
            let id = try queue!.enqueue(original)
            try await wait { worker.started.count == 1 }
            try queue!.control(id, .cancel); worker.stop(original)
            try await wait { queue!.snapshot()[0].state == .failed }
            try queue!.resume(id)
            try await wait { reads == 2 }
            try queue!.pauseAll()
            try await wait { !queue!.hasWindowCloseWork }
            let paused = queue!.snapshot()[0]
            try check(paused.state == .paused && paused.failure == nil && paused.holdsReservation &&
                paused.coldCancellationRecovery == true && !paused.canForget, "Pausing recovery lost the saved cancellation or reported a provider failure")
            queue = nil
            queue = try .init(directory: path, reconcileCancellation: recover, validateBindings: { _ in }, execute: worker.execute)
            try check(queue!.snapshot()[0].id == id && queue!.snapshot()[0].state == .paused && reads == 2,
                "Reopening after Pause ran the interrupted recovery automatically")
            available = true
            try queue!.resume(id)
            try await wait { queue!.snapshot()[0].state == .cancelled }
            try check(reads == 3 && worker.started.count == 1 && (try queue!.result(id)) == nil,
                "Resuming the interrupted recovery replayed the transfer or fabricated a receipt")
            pass("Pause All interrupts a stalled cancellation read and the saved Cancel survives reopen without replay")
        }
        do {
            let worker = Harness(), original = request("queued-retry-cancel")
            var blocked = false, reads = 0
            let queue = try CloudTransferQueue(directory: area("queued-retry-cancel"), peerConflict: { _ in blocked },
                reconcileCancellation: { request in reads += 1; return success(request) },
                validateBindings: { _ in }, execute: worker.execute)
            let id = try queue.enqueue(original)
            try await wait { worker.started.count == 1 }
            try queue.control(id, .pause); worker.stop(original)
            try await wait { queue.snapshot()[0].state == .paused }
            blocked = true
            try queue.resumeAll()
            try check(queue.snapshot()[0].state == .queued && queue.snapshot()[0].waitingForPaths, "Retry did not wait for its path")
            try queue.control(id, .cancel)
            try check(queue.snapshot()[0].holdsReservation && !queue.snapshot()[0].canForget && reads == 0,
                      "Cancel of a queued retry dropped recovery before its path was available")
            blocked = false; queue.reconsider()
            try await wait { queue.snapshot()[0].state == .completed }
            try check(reads == 1 && worker.started.count == 1, "Queued retry Cancel replayed a transfer")
            pass("a queued retry blocked on another path retains Cancel and reconciles without replay")
        }
        for phase in ["waiting-for-path", "stopping-transfer", "reading-outcome"] {
            let path = area("suspend-cancel-" + phase), worker = Harness(), original = request("suspend-cancel-" + phase)
            var blocked = false, available = false, reads = 0
            let recover: CloudTransferQueue.CancellationRecovery = { _ in
                reads += 1
                if !available { try await Task.sleep(nanoseconds: 30_000_000_000) }
                return nil
            }
            func open() throws -> CloudTransferQueue {
                try .init(directory: path, peerConflict: { _ in blocked }, reconcileCancellation: recover,
                          validateBindings: { _ in }, execute: worker.execute)
            }
            var queue: CloudTransferQueue? = try open()
            let id = try queue!.enqueue(original)
            try await wait { worker.started.count == 1 }
            if phase == "waiting-for-path" {
                try queue!.control(id, .pause); worker.stop(original)
                try await wait { queue!.snapshot()[0].state == .paused }
                blocked = true
            }
            try queue!.control(id, .cancel)
            if phase == "reading-outcome" {
                worker.stop(original)
                try await wait { reads == 1 }
            }
            try queue!.pauseAll()
            if phase == "stopping-transfer" { worker.stop(original) }
            try await wait { !queue!.hasWindowCloseWork }
            blocked = false; queue!.reconsider()
            let paused = queue!.snapshot()[0]
            let readsBeforeResume = phase == "reading-outcome" ? 1 : 0
            try check(paused.state == .paused && paused.failure == nil && paused.holdsReservation &&
                paused.coldCancellationRecovery == true && !paused.canForget && reads == readsBeforeResume,
                "Suspension lost Cancel or started a read while closing: \(phase)")
            queue = nil
            queue = try open()
            try check(queue!.snapshot()[0].id == id && queue!.snapshot()[0].state == .paused && reads == readsBeforeResume,
                "Reopen started the suspended Cancel: \(phase)")
            available = true
            try queue!.resume(id)
            try await wait { queue!.snapshot()[0].state == .cancelled }
            try check(reads == readsBeforeResume + 1 && worker.started.count == 1 && (try queue!.result(id)) == nil,
                "Explicit recovery replayed the transfer or published an unverified receipt: \(phase)")
            pass("Pause All suspends accepted Cancel at \(phase) and preserves its reservation across reopen")
        }
        do {
            let worker = Harness(), original = request("suspend-cancel-with-receipt")
            var pendingResult: CheckedContinuation<CloudTransferQueue.Result?, Never>?
            let queue = try CloudTransferQueue(directory: area("suspend-cancel-with-receipt"), reconcileCancellation: { _ in
                await withCheckedContinuation { pendingResult = $0 }
            }, validateBindings: { _ in }, execute: worker.execute)
            let id = try queue.enqueue(original)
            try await wait { worker.started.count == 1 }
            try queue.control(id, .cancel); worker.stop(original)
            try await wait { pendingResult != nil }
            try queue.pauseAll()
            pendingResult?.resume(returning: success(original)); pendingResult = nil
            try await wait { !queue.hasWindowCloseWork }
            let job = queue.snapshot()[0]
            try check(job.state == .completed && job.coldCancellationRecovery != true && !job.canForget &&
                worker.started.count == 1 && (try queue.result(id)) != nil,
                "Pause during reconciliation discarded the verified completion or bypassed History")
            pass("verified Cancel receipt wins a concurrent Pause All and still requires History acknowledgement")
        }
        for cold in [false, true] {
            let path = area("late-empty-cancel-\(cold)"), worker = Harness()
            let original = CloudTransferQueue.Request(kind: .crossMove, checkpoint: UUID(),
                bindings: [.init(endpoint: "source", account: "account-a"), .init(endpoint: "target", account: "account-b")],
                source: "synthetic:/source/Owned.txt", destination: "synthetic:/target/Owned.txt",
                remote: [.init(namespace: "owned-source", components: ["Owned.txt"], writing: true),
                         .init(namespace: "owned-target", components: ["Owned.txt"], writing: true)], local: [])
            var reads = 0, available = false
            var pendingResult: CheckedContinuation<CloudTransferQueue.Result?, Never>?
            func open() throws -> CloudTransferQueue {
                try CloudTransferQueue(directory: path, reconcileCancellation: { _ in
                    reads += 1
                    if cold && reads == 1 { throw URLError(.notConnectedToInternet) }
                    if available { return nil }
                    return await withCheckedContinuation { pendingResult = $0 }
                }, validateBindings: { _ in }, execute: worker.execute)
            }
            var queue: CloudTransferQueue? = try open()
            let id = try queue!.enqueue(original)
            try await wait { worker.started.count == 1 }
            try queue!.control(id, .cancel)
            worker.stop(original)
            if cold {
                try await wait { queue!.snapshot()[0].state == .failed }
                try queue!.resume(id)
            }
            try await wait { pendingResult != nil }
            try queue!.pauseAll()
            pendingResult?.resume(returning: nil)
            pendingResult = nil
            try await wait { !queue!.hasWindowCloseWork }
            let paused = queue!.snapshot()[0]
            try check(paused.state == .paused && paused.coldCancellationRecovery == true &&
                paused.holdsReservation && !paused.canForget && (try queue!.result(id)) == nil,
                "Late empty reply settled a suspended Cancel (cold: \(cold))")
            let readsAtPause = reads
            queue = nil
            queue = try open()
            try check(queue!.snapshot()[0].id == id && queue!.snapshot()[0].state == .paused && reads == readsAtPause,
                "Reopen changed the suspended Cancel")
            available = true
            try queue!.resume(id)
            try await wait { queue!.snapshot()[0].state == .cancelled }
            try check(worker.started == [original.checkpoint] && reads == readsAtPause + 1 && (try queue!.result(id)) == nil,
                "Explicit retry replayed a cross-cloud move or created an unverified receipt")
            pass("Pause All keeps a cross-cloud Cancel when the reader sends a late empty reply (cold: \(cold))")
        }
        do {
            for error in [CommanderPrivateStore.Failure.store, .spaceBeforePublication] {
                let saved = try JSONEncoder().encode(HistoryFailure(error))
                let restored = try JSONDecoder().decode(HistoryFailure.self, from: saved)
                let expected = L10n.get("history_recovery_store_error")
                try check(restored.domain == "OpenCommander.CommanderPrivateStore.Failure" &&
                          HistoryFailure.presentation(error) == expected && restored.transferMessage == expected,
                          "Local recovery error exposed a generic system message")
            }
            pass("private recovery storage errors provide actionable guidance in alerts and persisted transfers")
        }
        let interruptedCancellation: [(String, Error)] = [
            ("offline", URLError(.notConnectedToInternet)),
            ("google-expired", NSError(domain: "OpenCommander.Cloud", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "cloud_google_login_expired"])),
            ("onedrive-expired", NSError(domain: HistoryFailure.oneDriveDomain, code: 401)),
            ("onedrive-throttled", NSError(domain: HistoryFailure.oneDriveDomain, code: 429)),
            ("onedrive-unavailable", NSError(domain: HistoryFailure.oneDriveDomain, code: 503)),
            ("local-source-disconnected", POSIXError(.ENOTCONN)),
            ("local-device-disappeared", POSIXError(.ENXIO)),
            ("provider-forbidden", NSError(domain: "OpenCommander.Cloud", code: 403)),
            ("provider-timeout", NSError(domain: "OpenCommander.Cloud", code: 408)),
            ("provider-throttled", NSError(domain: "OpenCommander.Cloud", code: 429)),
            ("provider-server-failure", NSError(domain: "OpenCommander.Cloud", code: 500)),
            ("legacy-onedrive-error", NSError(domain: "OpenCommander.OneDriveFailure", code: 1))
        ]
        for (name, interruption) in interruptedCancellation {
            let mode = "live-cancel-" + name
            let path = area(mode), worker = Harness(), original = request(mode)
            var reads = 0, available = false
            let recovery: CloudTransferQueue.CancellationRecovery = { _ in
                reads += 1
                if !available { throw interruption }
                return nil
            }
            var queue: CloudTransferQueue? = try .init(directory: path, reconcileCancellation: recovery,
                validateBindings: { _ in }, execute: worker.execute)
            let id = try queue!.enqueue(original)
            try await wait { worker.started.count == 1 }
            try queue!.control(id, .cancel); worker.stop(original)
            try await wait { queue!.snapshot()[0].state == .failed }
            try check(reads == 1 && queue!.snapshot()[0].coldCancellationRecovery == true &&
                !queue!.snapshot()[0].canForget && queue!.snapshot()[0].holdsReservation, "Offline live Cancel lost durable intent")
            queue = nil
            // Older indexes could retain the network failure but lose the
            // marker that requires read-only reconciliation.
            do {
                let store = try CommanderPrivateStore(path)
                guard let data = try store.read("queue-v1.json", maximum: 4 * 1024 * 1024) else {
                    throw TestFailure(message: "missing own offline Cancel index")
                }
                var index = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                var jobs = index["jobs"] as! [[String: Any]]
                jobs[0].removeValue(forKey: "coldCancellationRecovery")
                index["jobs"] = jobs
                try store.write(JSONSerialization.data(withJSONObject: index), name: "queue-v1.json", maximum: 4 * 1024 * 1024)
            }
            queue = try .init(directory: path, reconcileCancellation: recovery, validateBindings: { _ in }, execute: worker.execute)
            try check(queue!.snapshot()[0].state == .paused && queue!.snapshot()[0].coldCancellationRecovery == true && reads == 1,
                "Reopened legacy offline Cancel lost its saved intent or called the provider")
            available = true
            try queue!.resume(id)
            try await wait { queue!.snapshot()[0].state == .cancelled }
            try check(reads == 2 && worker.started.count == 1 && queue!.snapshot()[0].canForget &&
                (try queue!.result(id)) == nil, "Reconnected Cancel re-executed transfer or fabricated a receipt")
            pass("\(mode) survives legacy queue reopen and reconciles without ordinary transfer execution")
        }
        do {
            let path = area("real-process-death")
            try fm.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let process = Process(); process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            process.arguments = ["--child", path.path]; try process.run()
            defer { if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() } }
            let marker = path.appendingPathComponent("ready.json")
            try await wait { fm.fileExists(atPath: marker.path) }
            let original = try JSONDecoder().decode(CloudTransferQueue.Request.self, from: Data(contentsOf: marker))
            let saved = try Data(contentsOf: path.appendingPathComponent("queue/queue-v1.json"))
            let prior = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
            let priorID = ((prior["jobs"] as! [[String: Any]])[0]["id"] as! String)
            kill(process.processIdentifier, SIGKILL); process.waitUntilExit()
            try check(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL, "child was not actually killed")
            let h = Harness(), q = try CloudTransferQueue(directory: path.appendingPathComponent("queue"), validateBindings: { _ in }, execute: h.execute)
            try check(q.snapshot()[0].id.uuidString == priorID && q.snapshot()[0].request == original && q.snapshot()[0].state == .paused && h.started.isEmpty,
                      "process death lost identity, changed endpoint or auto-resumed")
            try q.resume(q.snapshot()[0].id); try await wait { h.started.count == 1 }; h.complete(original)
            try await wait { q.snapshot()[0].state == .completed }
            pass("actual owned child SIGKILL preserves checkpoint/UUID/account, releases lease, requires explicit resume")
        }
        do {
            let id = "owned-root", helper = "/.OpenCommander-Tree-Files-" + UUID().uuidString
            var object = CloudUndoPayload.Object(id: "path-reference", name: "Copy", path: "/Copy", parent: nil, parentPath: "/", content: ["": "directory"])
            object.providerID = id
            object.providerDirectoryIdentity = .init(provider: "drive", id: id, rootVersion: "revision", namespace: "owned-storage",
                parentID: "owned-parent", entryID: id, childVersionsSHA256: Data(repeating: 1, count: 32))
            var payload = CloudUndoPayload(endpoint: "test", account: "owned-account", kind: "remove", current: object)
            payload.retainedUploadPaths = [helper]
            try payload.validate()
            let restored = try JSONDecoder().decode(CloudUndoPayload.self, from: JSONEncoder().encode(payload))
            try restored.validate(); try check(restored == payload, "Retained upload discovery path was lost in durable receipt")
            for paths in [[String](), [helper, helper], ["/Other" + helper], ["/.." + helper], ["/wrong-name"], ["/" + helper], [helper + "\0"]] {
                var malformed = payload; malformed.retainedUploadPaths = paths
                try rejects({ try malformed.validate() }, "Unbound/malformed upload recovery path was accepted")
            }
            var row = CloudOperationRecord(action: "copy", source: "owned:/Source", destination: "owned:/Copy", undo: restored)
            row.markUndoCompleted()
            var history: CommanderHistoryStore? = try CommanderHistoryStore(directory: area("retained-upload-history"))
            try history!.replace(history: [.cloud(record: row)], transferIDs: [])
            history = nil
            let reopenedHistory = try CommanderHistoryStore(directory: area("retained-upload-history"))
            guard case .cloud(let completedRow) = try reopenedHistory.snapshot().history.first else { throw TestFailure(message: "Retained artifact history row disappeared") }
            try check(completedRow.undo == nil && completedRow.status == "undone" && completedRow.retainedUploadPaths == [helper],
                "Completing Undo lost retained-upload discovery paths or preserved destructive authority")
            var unrelated = object; unrelated.providerDirectoryIdentity = nil
            var unproved = CloudUndoPayload(endpoint: "test", account: "owned-account", kind: "remove", current: unrelated)
            unproved.retainedUploadPaths = [helper]
            try rejects({ try unproved.validate() }, "Unproved target accepted upload recovery paths")
            pass("retained upload paths survive durable JSON and stay bound to the typed target parent; malformed/duplicate/traversal paths refused without cloud SDK dependency")
        }
        print("PASS CLOUD_QUEUE_TOTAL \(passed); fixture retained; no credentials, network or personal files used")
    }
}
@MainActor private enum HarnessProxy {
    static func none(_ request: CloudTransferQueue.Request, progress: @escaping @MainActor (CloudTransferQueue.Progress) -> Void) async throws -> CloudTransferQueue.Result { success(request) }
}
