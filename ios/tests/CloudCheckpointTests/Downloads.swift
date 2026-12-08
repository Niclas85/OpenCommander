import Foundation
import CryptoKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

private struct DownloadFailure: Error { let text: String }
private final class DownloadTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<[OperationType], Error>?
    func set(_ value: Task<[OperationType], Error>) { lock.lock(); task = value; lock.unlock() }
    func cancel() { lock.lock(); let value = task; lock.unlock(); value?.cancel() }
}
private final class DownloadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var first = true
    var pending: Bool { lock.lock(); defer { lock.unlock() }; return first }
    func take() -> Bool { lock.lock(); defer { lock.unlock() }; let value = first; first = false; return value }
}
private final class DownloadSteps: @unchecked Sendable {
    private let lock = NSLock()
    private let proceed = DispatchSemaphore(value: 0)
    private var reached = 0
    private var released = false
    var count: Int { lock.lock(); defer { lock.unlock() }; return reached }
    func stop() {
        lock.lock()
        guard !released else { lock.unlock(); return }
        reached += 1
        lock.unlock()
        _ = proceed.wait(timeout: .now() + 10)
    }
    func advance() { proceed.signal() }
    func release() {
        lock.lock(); released = true; lock.unlock()
        advance()
    }
}
@MainActor enum DownloadPublicationQA {
    private static func check(_ value: @autoclosure () throws -> Bool, _ text: String) throws {
        if try !value() { throw DownloadFailure(text: text) }
    }
    private static func wait(_ value: () -> Bool) async throws {
        for _ in 0..<1500 { if value() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        throw DownloadFailure(text: "download queue timed out")
    }
    private static func area(_ name: String) throws -> URL {
        let value = URL(fileURLWithPath: "/private/tmp/OpenCommander-CloudDownload-" + name + "-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: value, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return value
    }
    static func removableImageRemount(_ root: URL, device: String, exFAT: Bool) async throws {
        let mount = root.appendingNativePath("mount", isDirectory: true)
        let filesystem = exFAT ? "ExFAT" : "NTFS"
        let anchorPrefix = exFAT ? "exfat:" : "ntfs:"
        try check(root.deletingLastPathComponent().path == "/private/tmp" &&
                  root.lastPathComponent.hasPrefix("OpenCommander-" + filesystem + "-CloudDownload-") &&
                  device.range(of: #"^/dev/disk[0-9]+$"#, options: .regularExpression) != nil &&
                  (exFAT ? NASExclusiveCopy.isExFAT(mount) : NASExclusiveCopy.isFSKitNTFS(mount)), "isolated image missing")
        var fs = statfs()
        try check(statfs(mount.path, &fs) == 0 && withUnsafeBytes(of: fs.f_mntfromname) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) == device
        }, "test device does not match the mounted image")
        let diskImages = Process(), output = Pipe()
        diskImages.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        diskImages.arguments = ["info", "-plist"]
        diskImages.standardOutput = output
        try diskImages.run()
        let imageInfo = output.fileHandleForReading.readDataToEndOfFile()
        diskImages.waitUntilExit()
        let attachments = try PropertyListSerialization.propertyList(from: imageInfo, format: nil) as? [String: Any]
        let image = root.appendingNativePath(exFAT ? "fixture.exfat" : "fixture.ntfs")
        try check(diskImages.terminationStatus == 0 && (attachments?["images"] as? [[String: Any]])?.contains { entry in
            entry["image-path"] as? String == image.path &&
                (entry["system-entities"] as? [[String: Any]])?.contains { $0["dev-entry"] as? String == device } == true
        } == true, "test may only unmount its owned disk image")
        func run(_ executable: String, _ arguments: [String]) throws {
            let command = Process()
            command.executableURL = URL(fileURLWithPath: executable)
            command.arguments = arguments
            try command.run()
            command.waitUntilExit()
            try check(command.terminationStatus == 0, "image command failed")
        }
        let backend = try Backend(root.appendingNativePath("SyntheticCloud"))
        let client = backend.client()
        let plans = root.appendingNativePath("plans", isDirectory: true)
        let previous = Data("Original removable target".utf8)
        for replace in [false, true] {
            let name = replace ? "Replacement.txt" : "New.txt"
            let bytes = Data(repeating: replace ? 57 : 41, count: 4101)
            let cloud = backend.root.appendingNativePath(name), local = mount.appendingNativePath(name)
            try bytes.write(to: cloud, options: .withoutOverwriting)
            if replace { try previous.write(to: local, options: .withoutOverwriting) }
            guard let item = try await client.children(of: nil).first(where: { $0.name == name }) else {
                throw DownloadFailure(text: "synthetic source missing")
            }
            let plan = try await CloudDownloadPublication.prepare(item, client: client, destination: mount,
                replace: replace, source: "Synthetic:/" + name, root: plans)
            try check(plan.exclusive == true && plan.download.targetAnchor?.volume.hasPrefix(anchorPrefix) == true,
                "download did not retain an exclusive publication plan and volume identity")
            func openQueue() throws -> CloudTransferQueue {
                try CloudTransferQueue(directory: root.appendingNativePath("queue-" + name), validateBindings: { _ in }) { _, progress in
                    guard let saved = try CloudDownloadPublication.load(plan.id, root: plans) else {
                        throw DownloadFailure(text: "persisted download plan missing")
                    }
                    return .init(operations: try await CloudDownloadPublication.resume(saved, client: client, root: plans, progress: progress))
                }
            }
            let request = CloudTransferQueue.Request(kind: .download, checkpoint: plan.id,
                bindings: [.init(endpoint: plan.download.endpoint, account: plan.download.account)],
                source: plan.source, destination: plan.target.path,
                remote: [.init(namespace: "owned-ntfs-download", components: [name], writing: false)],
                local: [try .init(local, writing: true)])
            let reads = backend.downloadRequests
            try run("/usr/sbin/diskutil", ["unmount", device])
            var queue: CloudTransferQueue? = try openQueue()
            let id = try queue!.enqueue(request)
            try await wait { queue!.snapshot().first?.state == .paused }
            try check(queue!.snapshot()[0].failure?.providerKey == "transfer_volume_reconnect" &&
                      backend.downloadRequests == reads && FileManager.default.contentsOfDirectory(atPath: mount.path).isEmpty,
                      "missing image performed source IO or wrote under the mountpoint")
            queue = nil
            if exFAT {
                try run("/usr/sbin/diskutil", ["mount", "-mountOptions", "nosuid,nodev,noowners", "-mountPoint", mount.path, device])
            } else {
                try run("/sbin/mount", ["-F", "-t", "openntfs2", "-o", "nosuid,nodev,noowners", device, mount.path])
            }
            queue = try openQueue()
            try check(queue!.snapshot()[0].id == id && backend.downloadRequests == reads, "reopen changed the paused download")
            try queue!.resume(id)
            try await wait { queue!.snapshot()[0].state == .completed }
            guard case .copy(let records) = try queue!.result(id)?.operations.first, records.count == 1 else {
                throw DownloadFailure(text: "verified copy receipt missing")
            }
            if exFAT {
                let statePath = CloudDownloadPublication.folder(plan, root: plans).appendingNativePath("publication.json")
                let state = try JSONSerialization.jsonObject(with: Data(contentsOf: statePath)) as? [String: Any]
                guard let path = state?["staging"] as? String else { throw DownloadFailure(text: "missing exFAT stage") }
                let stage = URL.nativeFileURL(path)
                let journal = try NASExclusiveCopy.inspect(stage)
                let privateParent = root.appendingNativePath("plans-TransferJournals").appendingNativePath(plan.id.uuidString)
                try check(stage.deletingLastPathComponent().path == privateParent.path &&
                          journal.privateExFATJournalParent == privateParent.path, "exFAT journal was not stored on APFS")
            }
            try check(Data(contentsOf: local) == bytes && backend.mutations.isEmpty, "download changed source or local bytes")
            try CloudDownloadPublication.finish(plan, root: plans)
            try records[0].undo(move: false)
            try check((try? Data(contentsOf: local)) == (replace ? previous : nil) &&
                      Data(contentsOf: cloud) == bytes, "Undo did not preserve both originals")
            print("PASS detached \(filesystem) download waits, resumes the same job and verifies Undo (replace: \(replace))")
        }
    }
    static func legacyRemovableImage(_ root: URL, exFAT: Bool,
                                     setMounted: ((Bool) throws -> Void)? = nil, cancelling: Bool = false,
                                     setSubstituteMounted: ((Bool) throws -> Void)? = nil) async throws {
        struct InterruptedPublication: Error {}
        let mount = root.appendingNativePath("mount", isDirectory: true)
        let filesystem = exFAT ? "ExFAT" : "NTFS"
        try check(root.deletingLastPathComponent().path == "/private/tmp" &&
                  root.lastPathComponent.hasPrefix("OpenCommander-" + filesystem + "-CloudDownload-") &&
                  (exFAT ? NASExclusiveCopy.isExFAT(mount) : NASExclusiveCopy.isFSKitNTFS(mount)),
                  "isolated removable fixture missing")
        let backend = try Backend(root.appendingNativePath("LegacyCloud"))
        let client = backend.client()
        let plans = root.appendingNativePath("legacy-plans", isDirectory: true)
        let original = Data("previous local file".utf8)
        for replace in [false, true] {
            let name = replace ? "Legacy replacement.txt" : "Legacy new.txt"
            let local = mount.appendingNativePath(name), cloud = backend.root.appendingNativePath(name)
            let bytes = Data(repeating: 17, count: 4101)
            try bytes.write(to: cloud, options: .withoutOverwriting)
            if replace { try original.write(to: local, options: .withoutOverwriting) }
            guard let item = try await client.children(of: nil).first(where: { $0.name == name }) else {
                throw DownloadFailure(text: "synthetic source missing")
            }
            let id = UUID()
            let container = plans.appendingNativePath(id.uuidString, isDirectory: true)
            _ = try CommanderPrivateStore(container)
            let nested = container.appendingNativePath("download", isDirectory: true)
            let download = try await PendingCloudDownload.prepare(item, client: client, destination: mount,
                root: nested, readOnlyCopy: true)
            let previous = replace ? try DurableTreeTransfer.rootFingerprint(local) : nil
            let job = CloudDownloadPublication.Job(id: id, created: Date(), download: download, name: name,
                replace: replace, previous: previous, source: "Synthetic:/" + name)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let plan = try encoder.encode(job)
            try CommanderPrivateStore(container).write(plan, name: "plan.json", maximum: 32 * 1024 * 1024)
            _ = try await PendingCloudDownload.resume(download, client: client, root: nested)
            let payload = PendingCloudDownload.folder(download, root: nested).appendingNativePath("payload")
            let stage = try DurableTreeTransfer.create(source: payload, destination: local, move: false, replace: replace)
            do {
                _ = try DurableTreeTransfer.resume(stage)
                throw DownloadFailure(text: "legacy engine unexpectedly published on the test image")
            } catch DurableFileCopy.Failure.exclusivePublicationUnavailable {}
            catch let error as NSError where exFAT && error.domain == NSPOSIXErrorDomain && error.code == Int(ENOTSUP) {}
            let state: [String: Any] = ["version": 1, "plan": Data(SHA256.hash(data: plan)).base64EncodedString(),
                "sourceFingerprint": try DurableTreeTransfer.rootFingerprint(payload).base64EncodedString(),
                "content": try RemoteContent.snapshot(payload), "staging": stage.path]
            try CommanderPrivateStore(container).write(try JSONSerialization.data(withJSONObject: state),
                name: "publication.json", maximum: 32 * 1024 * 1024)
            let reads = backend.downloadRequests
            let privateParent = exFAT ? root.appendingNativePath("legacy-plans-TransferJournals").appendingNativePath(id.uuidString) : nil
            // Model a process exit after preparing the successor and before
            // saving its pointer in the outer publication state.
            if replace {
                if let privateParent { _ = try CommanderPrivateStore(privateParent) }
                try check(DurableTreeTransfer.prepareLegacyRemovableTree(stage, source: payload, destination: local,
                    move: false, replace: true, replacementStageID: id,
                    privateExFATJournalParent: privateParent, check: {}) != nil, "successor plan missing")
            }
            let rows: [OperationType]
            if let setMounted {
                do {
                    _ = try await CloudDownloadPublication.resume(job, client: client, root: plans, progress: { _ in },
                        nasFault: { if $0 == (cancelling ? .wroteUncheckpointedBytes : .readSourceBlock) { throw InterruptedPublication() } })
                    throw DownloadFailure(text: "expected cloud publication interruption")
                } catch is InterruptedPublication {}
                let interrupted = try CommanderPrivateStore(container).read("publication.json", maximum: 32 * 1024 * 1024)
                guard var saved = try JSONSerialization.jsonObject(with: interrupted ?? Data()) as? [String: Any],
                      var migration = saved["legacyNTFS"] as? [String: Any], saved["exclusivePlan"] != nil else {
                    throw DownloadFailure(text: "migration proof missing before detach")
                }
                if replace && !cancelling {
                    // Earlier migrated states did not have a mount root.
                    migration.removeValue(forKey: "mountRoot")
                    saved["legacyNTFS"] = migration
                    try CommanderPrivateStore(container).write(try JSONSerialization.data(withJSONObject: saved),
                        name: "publication.json", maximum: 32 * 1024 * 1024)
                    do {
                        _ = try await CloudDownloadPublication.resume(job, client: client, root: plans, progress: { _ in },
                            nasFault: { if $0 == .readSourceBlock { throw InterruptedPublication() } })
                        throw DownloadFailure(text: "expected interruption after adding the mount root")
                    } catch is InterruptedPublication {}
                }
                var before = stat(), after = stat()
                try check(stat(mount.path, &before) == 0, "mount missing before detach")
                let request = CloudTransferQueue.Request(kind: .download, checkpoint: job.id,
                    bindings: [.init(endpoint: download.endpoint, account: download.account)],
                    source: job.source, destination: job.target.path,
                    remote: [.init(namespace: "owned-legacy-download", components: [name], writing: false)],
                    local: [try .init(local, writing: true)])
                var executions = 0
                var cancellationReads = 0
                func openQueue() throws -> CloudTransferQueue {
                    try CloudTransferQueue(directory: root.appendingNativePath("legacy-queue-" + name),
                        reconcileCancellation: { _ in
                            cancellationReads += 1
                            return try await CloudDownloadPublication.reconcileCancellation(job, root: plans) { _ in
                                throw DownloadFailure(text: "copy cancellation attempted cloud retirement")
                            }
                        }, validateBindings: { _ in }) { _, progress in
                        executions += 1
                        guard let saved = try CloudDownloadPublication.load(job.id, root: plans) else {
                            throw DownloadFailure(text: "legacy job missing")
                        }
                        return .init(operations: try await CloudDownloadPublication.resume(saved, client: client, root: plans, progress: progress))
                    }
                }
                try setMounted(false)
                do {
                    try await CloudDownloadPublication.checkTargetMount(job, root: plans)
                    throw DownloadFailure(text: "detached legacy mount passed preflight")
                } catch {
                    try check(HistoryFailure(error).providerKey == "transfer_volume_reconnect", "preflight did not report a missing volume")
                }
                var queue: CloudTransferQueue? = try openQueue()
                let queueID = try queue!.enqueue(request)
                try await wait { queue!.snapshot().first.map { [.paused, .failed].contains($0.state) } == true }
                try check(queue!.snapshot()[0].state == .paused &&
                          queue!.snapshot()[0].failure?.providerKey == "transfer_volume_reconnect" &&
                          backend.downloadRequests == reads && FileManager.default.contentsOfDirectory(atPath: mount.path).isEmpty,
                          "detached legacy job did not wait without fetching data or writing to the local mountpoint")
                if cancelling {
                    try queue!.control(queueID, .cancel)
                    try await wait { queue!.snapshot().first.map { [.paused, .failed, .cancelled].contains($0.state) } == true }
                    let job = queue!.snapshot()[0]
                    try check(job.state == .paused && job.coldCancellationRecovery == true && !job.canForget &&
                              job.failure?.providerKey == "transfer_volume_reconnect" && cancellationReads == 1,
                              "detached cancellation lost its pending cleanup or reservation")
                }
                if let setSubstituteMounted {
                    try setSubstituteMounted(true)
                    let control = mount.appendingNativePath(name)
                    let controlBytes = Data("unrelated test volume".utf8)
                    try controlBytes.write(to: control, options: .withoutOverwriting)
                    func inventory() throws -> [String] {
                        let housekeeping = [".fseventsd", ".Spotlight-V100", ".Trashes"]
                        return try FileManager.default.contentsOfDirectory(atPath: mount.path)
                            .filter { !housekeeping.contains($0) }.sorted()
                    }
                    let expectedInventory = try inventory()
                    queue = nil
                    queue = try openQueue()
                    try queue!.resume(queueID)
                    try await wait { queue!.snapshot().first.map { [.paused, .failed, .cancelled, .completed].contains($0.state) } == true }
                    let waiting = queue!.snapshot()[0]
                    try check(waiting.id == queueID && waiting.state == .paused && waiting.coldCancellationRecovery == true &&
                              waiting.holdsReservation && !waiting.canForget && waiting.failure?.providerKey == "transfer_volume_reconnect" &&
                              executions == 1 && cancellationReads == 2 && queue!.result(queueID) == nil,
                              "another volume consumed the pending cancellation")
                    try check(Data(contentsOf: control) == controlBytes, "cancellation changed bytes on substitute media")
                    let currentInventory = try inventory()
                    try check(currentInventory == expectedInventory,
                              "unexpected files on substitute media: \(currentInventory) instead of \(expectedInventory)")
                    try check(backend.downloadRequests == reads && backend.mutations.isEmpty,
                              "cancellation accessed cloud payload or mutated cloud source")
                    try setSubstituteMounted(false)
                }
                queue = nil
                try setMounted(true)
                try check(stat(mount.path, &after) == 0 && before.st_dev != after.st_dev && before.st_ino == after.st_ino,
                          "remount did not assign a different device to the same directory")
                queue = try openQueue()
                try check(queue!.snapshot().first?.id == queueID, "reopen changed the detached legacy queue ID")
                try queue!.resume(queueID)
                if cancelling {
                    try await wait { queue!.snapshot().first.map { [.failed, .completed, .cancelled].contains($0.state) } == true }
                    guard let successor = saved["staging"] as? String else { throw DownloadFailure(text: "missing successor checkpoint") }
                    try check(queue!.snapshot()[0].state == .cancelled && queue!.result(queueID) == nil &&
                              cancellationReads == (setSubstituteMounted == nil ? 2 : 3) && executions == 1 &&
                              NASExclusiveCopy.inspect(URL.nativeFileURL(successor)).cancelCleanupDone == true,
                              "saved Cancel replayed the transfer or discarded unverified cleanup")
                    try check((try? Data(contentsOf: local)) == (replace ? original : nil) &&
                              Data(contentsOf: cloud) == bytes && backend.mutations.isEmpty && backend.downloadRequests == reads,
                              "cancellation did not restore the local selection and preserve the cloud source")
                    print("PASS legacy \(filesystem) cancellation survives detach, queue reopen and verified cleanup (replace: \(replace))")
                    continue
                }
                try await wait { queue!.snapshot().first?.state == .completed }
                guard let result = try queue!.result(queueID) else { throw DownloadFailure(text: "legacy queue receipt missing") }
                rows = result.operations
                print("PASS legacy \(filesystem) cloud queue waits through detach and resumes the same job (replace: \(replace))")
            } else {
                rows = try await CloudDownloadPublication.resume(job, client: client, root: plans, progress: { _ in })
            }
            guard case .copy(let records) = rows.first, records.count == 1 else { throw DownloadFailure(text: "copy receipt missing") }
            let counters = try CloudDownloadPublication.completedProgress(job, root: plans)
            let settled = try await CloudDownloadPublication.reconcileCancellation(job, root: plans) { _ in
                throw DownloadFailure(text: "copy attempted cloud retirement")
            }
            let savedPlan = try CommanderPrivateStore(container).read("plan.json", maximum: 32 * 1024 * 1024)
            try check(counters.bytes == Int64(bytes.count) && settled?.operations.count == 1, "receipt counters or cancellation proof differs")
            try check(Data(contentsOf: local) == bytes && backend.mutations.isEmpty, "migration changed source or target bytes")
            try check(backend.downloadRequests == reads, "migration fetched the saved payload again")
            try check(savedPlan == plan && SafeFileOperations.exists(stage), "migration changed the saved plan or discarded its former stage")
            if let privateParent {
                let successor = privateParent.appendingNativePath(".OpenCommanderExclusive-" + id.uuidString)
                try check(NASExclusiveCopy.inspect(successor).privateExFATJournalParent == privateParent.path,
                          "migrated exFAT job did not keep its journal on APFS")
            }
            try CloudDownloadPublication.finish(job, root: plans)
            try records[0].undo(move: false)
            try check((try? Data(contentsOf: local)) == (replace ? original : nil) && Data(contentsOf: cloud) == bytes,
                      "migrated receipt did not undo exactly")
            print("PASS legacy \(filesystem) cloud publication retains its plan and Undo (replace: \(replace))")
        }
    }
    static func ntfsMoveSourceSafety(_ root: URL) async throws {
        let mount = root.appendingNativePath("mount", isDirectory: true)
        try check(root.deletingLastPathComponent().path == "/private/tmp" &&
                  root.lastPathComponent.hasPrefix("OpenCommander-NTFS-CloudDownload-") &&
                  NASExclusiveCopy.isFSKitNTFS(mount), "isolated NTFS fixture missing")
        let backend = try Backend(root.appendingNativePath("MoveCloud"))
        let client = backend.client()
        let plans = root.appendingNativePath("move-plans", isDirectory: true)
        let previous = Data("previous NTFS destination".utf8)
        let foreign = Data("independent edit during transfer".utf8)
        for replace in [false, true] {
            let name = replace ? "MoveReplace.txt" : "MoveNew.txt"
            let cloud = backend.root.appendingNativePath(name), local = mount.appendingNativePath(name)
            let savedLocal = mount.appendingNativePath("Parked-" + name)
            let bytes = Data(repeating: 83, count: 4101)
            try bytes.write(to: cloud, options: .withoutOverwriting)
            let originalID = try FileManager.default.attributesOfItem(atPath: cloud.path)[.systemFileNumber] as? NSNumber
            if replace { try previous.write(to: local, options: .withoutOverwriting) }
            guard let item = try await client.children(of: nil).first(where: { $0.name == name }) else {
                throw DownloadFailure(text: "synthetic move source missing")
            }
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: mount,
                replace: replace, move: true, source: "Synthetic:/" + name, root: plans)
            let writes = backend.mutations.count
            var changedTarget = false, completedWhileChanging = false
            do {
                _ = try await CloudDownloadPublication.resume(job, client: client, root: plans, progress: { _ in },
                    validateAuthority: {
                        guard !changedTarget else { return }
                        try check(Data(contentsOf: local) == bytes && !SafeFileOperations.exists(savedLocal),
                                  "source retirement reached before verifying the local copy")
                        guard rename(local.path, savedLocal.path) == 0 else { throw POSIXError(.EIO) }
                        try foreign.write(to: local, options: .withoutOverwriting)
                        changedTarget = true
                    })
                completedWhileChanging = true
            } catch {
                guard changedTarget else { throw error }
            }
            try check(changedTarget && !completedWhileChanging && backend.mutations.count == writes &&
                      Data(contentsOf: cloud) == bytes && Data(contentsOf: local) == foreign,
                      "changed NTFS destination retired the cloud source")
            guard unlink(local.path) == 0, rename(savedLocal.path, local.path) == 0 else { throw POSIXError(.EIO) }
            let reopened = backend.client()
            guard let saved = try CloudDownloadPublication.load(job.id, root: plans) else {
                throw DownloadFailure(text: "move plan missing after refusal")
            }
            var lostReply = false
            backend.afterRename = {
                guard !lostReply else { return }
                lostReply = true
                throw URLError(.networkConnectionLost)
            }
            do {
                _ = try await CloudDownloadPublication.resume(saved, client: reopened, root: plans, progress: { _ in })
            } catch {
                guard lostReply else { throw error }
            }
            backend.afterRename = nil
            let acceptedWrites = backend.mutations
            try check(lostReply && !SafeFileOperations.exists(cloud) && Data(contentsOf: local) == bytes &&
                      acceptedWrites.dropFirst(writes).filter { $0.hasPrefix("rename:") }.count == 1,
                      "lost reply did not leave one verified retained source")
            let rows = try await CloudDownloadPublication.resume(saved, client: backend.client(), root: plans, progress: { _ in })
            guard case .cloud(let record) = rows.first, let undo = record.undo, undo.kind == "downloadMove" else {
                throw DownloadFailure(text: "move receipt missing after lost reply")
            }
            try check(backend.mutations == acceptedWrites, "resume repeated a provider write")
            try CloudDownloadPublication.finish(saved, root: plans)
            _ = try await PersistentOnlineUndo.undo(undo, client: backend.client(), persistDownloadUndo: { _ in })
            try check(Data(contentsOf: cloud) == bytes && originalID != nil &&
                      FileManager.default.attributesOfItem(atPath: cloud.path)[.systemFileNumber] as? NSNumber == originalID &&
                      (try? Data(contentsOf: local)) == (replace ? previous : nil), "move Undo lost one of the originals")
            print("PASS NTFS cloud Move refuses changed target, recovers one rename and undoes exactly (replace: \(replace))")
        }
    }
    static func providerMoveUndoAfterRestore() async throws {
        let fm = FileManager.default
        for kind in ["drive", "dropbox"] {
            let root = try area("provider-move-undo")
            defer { try? fm.removeItem(at: root) }
            let backend = try Backend(root.appendingPathComponent("Online"), kind: kind)
            let client = backend.client()
            let name = "Replacement.txt"
            let cloudOriginal = backend.root.appendingPathComponent(name)
            let target = root.appendingPathComponent(name)
            let backup = root.appendingPathComponent("Previous")
            let originalBytes = Data(("Online content from " + kind).utf8)
            let previousBytes = Data("Previous local version".utf8)
            try originalBytes.write(to: cloudOriginal)
            try originalBytes.write(to: target)
            try previousBytes.write(to: backup)
            let local = FileUndoRecord(source: target, destination: target, replacedBackup: backup)
            guard let item = try await client.children(of: nil).first else { throw DownloadFailure(text: "Missing source") }
            let moveRoot = root.appendingPathComponent("Move")
            let move = try await PendingOnlineMove.prepare(client, item: item, content: RemoteContent.snapshotAsync(target),
                local: local, sourceLocation: "Owned online source", destinationLocation: target.path, root: moveRoot)
            let undo = try await PendingOnlineMove.resume(move, client: client)
            let retained = backend.root.appendingPathComponent(undo.current.name)
            let held = root.appendingPathComponent("Held online source")
            // Model a committed provider-side restoration whose response was
            // lost when the app quit, leaving the old in-memory path alias.
            try fm.moveItem(at: retained, to: cloudOriginal)
            let reopened = backend.client()
            guard let restored = try await reopened.children(of: nil).first(where: { $0.name == name }) else {
                throw DownloadFailure(text: "Missing restored object")
            }
            try check(restored.id != undo.current.id && restored.providerID == undo.current.providerID,
                      "The restored object must have a different logical ID and the same provider ID")
            let saved = root.appendingPathComponent("Undo.json")
            func save(_ state: CloudUndoPayload) throws {
                try JSONEncoder().encode(state).write(to: saved, options: .atomic)
            }
            let writes = backend.mutations
            do {
                _ = try await PersistentOnlineUndo.undo(undo, client: reopened, persistDownloadUndo: { checkpoint in
                    try save(checkpoint)
                    throw POSIXError(.ENOSPC)
                })
                throw DownloadFailure(text: "Undo ignored the failed persistence acknowledgement")
            } catch let failure as POSIXError where failure.code == .ENOSPC {}
            try check(Data(contentsOf: target) == originalBytes, "A failed checkpoint acknowledgement displaced the local file")
            let checkpoint = try JSONDecoder().decode(CloudUndoPayload.self, from: Data(contentsOf: saved))
            try fm.moveItem(at: cloudOriginal, to: held)
            try fm.copyItem(at: held, to: cloudOriginal)
            do {
                _ = try await PersistentOnlineUndo.undo(checkpoint, client: reopened, persistDownloadUndo: save)
                throw DownloadFailure(text: "Equal bytes from a different provider object authorized Undo")
            } catch let error as NSError where error.domain == "OpenCommander.Cloud" && error.localizedDescription == "cloud_undo_changed" {}
            try check(Data(contentsOf: target) == originalBytes && backend.mutations == writes,
                      "Refusing a foreign source changed local or provider data")
            try fm.removeItem(at: cloudOriginal)
            try fm.moveItem(at: held, to: cloudOriginal)
            _ = try await PersistentOnlineUndo.undo(checkpoint, client: reopened, persistDownloadUndo: save)
            try check(Data(contentsOf: target) == previousBytes && Data(contentsOf: cloudOriginal) == originalBytes &&
                      backend.mutations == writes, "Resumed Undo changed the provider or lost the previous local file")
            print("PASS \(kind) download Move Undo uses stable provider identity after the logical ID changes, rejects a same-byte substitute, and restores local bytes without repeating provider writes")
        }
    }
    static func repeatSelectedDownload() async throws {
        try await repeatSelectedDownload(move: false)
        try await repeatSelectedDownload(move: true)
    }

    private static func repeatSelectedDownload(move: Bool) async throws {
        let fm = FileManager.default
        let root = try area("repeat-selection")
        defer { try? fm.removeItem(at: root) }
        let backend = try Backend(root.appendingPathComponent("remote"), kind: "dropbox")
        let target = root.appendingPathComponent("target", isDirectory: true)
        let other = root.appendingPathComponent("other", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        let original = target.appendingPathComponent("Prüfung.txt")
        let payload = Data("Exact cloud payload".utf8), existing = Data("Existing local file".utf8)
        try existing.write(to: original)
        try payload.write(to: backend.root.appendingPathComponent("Prüfung.txt"))
        try Data("Unrelated cloud file".utf8).write(to: backend.root.appendingPathComponent("Anders.txt"))
        let initialClient = backend.client()
        let items = try await initialClient.children(of: nil)
        guard let initialItem = items.first(where: { $0.name == "Prüfung.txt" }),
              let binding = FileDropDestination(target), let otherBinding = FileDropDestination(other) else {
            throw DownloadFailure(text: "download fixture unavailable")
        }
        let checkpoints = adapter(backend, root: root)
        let queueDirectory = root.appendingPathComponent("queue")
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
        var blocked = true
        func open() throws -> CommanderCloudTransferSession {
            try CommanderCloudTransferSession(directory: queueDirectory, checkpoints: checkpoints, peerConflict: { _ in blocked }) {
                id, operations in _ = try history.acceptCloud(id: id, operations: operations)
            }
        }
        var first: CommanderCloudTransferSession? = try open()
        let plan = try await CloudDownloadPublication.prepare(initialItem, client: initialClient, destination: target,
            name: move ? "Prüfung.txt" : "Prüfung (2).txt", replace: move, move: move, source: "Synthetic:/Prüfung.txt", root: root.appendingPathComponent("plans"))
        let id = try await first!.admit(.download(plan))
        try first!.queue.control(id, .pause)
        try check(first!.queue.snapshot().first?.state == .paused, "fixture failed to pause")
        first = nil
        let reopened = try open()
        RemoteFileClient.resetPathRegistryForTest(profileID: backend.profile.id)
        let client = backend.client()
        let reloaded = try await client.children(of: nil)
        guard let item = reloaded.first(where: { $0.name == initialItem.name }),
              let different = reloaded.first(where: { $0.id != item.id }),
              let path = try client.persistentPath(item.id) else {
            throw DownloadFailure(text: "reopened download fixture unavailable")
        }
        try check(item.id != initialItem.id && item.providerID != nil && item.providerID == initialItem.providerID,
                  "fixture did not change the browser ID while retaining the provider object")
        var substitute = item
        substitute.providerID = "substituted-object"
        var legacy = plan.download
        legacy.selectionProviderID = nil
        try check(plan.download.selectionProviderID == initialItem.providerID &&
                  legacy.matchesSelection(item, path: path) == !move && !legacy.matchesSelection(substitute, path: path),
                  "legacy jobs used a path without matching provider identity and revision")
        let replacedSource = try await reopened.continueDownloads([substitute], client: client, destination: target, binding: binding, move: move)
        let wrongSource = try await reopened.continueDownloads([different], client: client, destination: target, binding: binding, move: move)
        let wrongMode = try await reopened.continueDownloads([item], client: client, destination: target, binding: binding, move: !move)
        let wrongTarget = try await reopened.continueDownloads([item], client: client, destination: other, binding: otherBinding, move: move)
        let mixed = try await reopened.continueDownloads([item, different], client: client, destination: target, binding: binding, move: move)
        let originalAccount = backend.account
        backend.account = "another-account"
        let wrongAccount = try await reopened.continueDownloads([item], client: backend.client(), destination: target, binding: binding, move: move)
        backend.account = originalAccount
        try check(replacedSource == nil && wrongSource == nil && wrongMode == nil && wrongTarget == nil && wrongAccount == nil && mixed == nil &&
            reopened.queue.snapshot().first?.state == .paused, "a different selection, account, mode or target reused the saved job")
        let moved = root.appendingPathComponent("original-target")
        try fm.moveItem(at: target, to: moved)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        guard let exchanged = FileDropDestination(target) else { throw DownloadFailure(text: "replacement target is missing") }
        var refused = false
        do {
            _ = try await reopened.continueDownloads([item], client: client, destination: target, binding: exchanged, move: move)
        } catch { refused = true }
        try check(refused && reopened.queue.snapshot().first?.state == .paused, "replacement directory resumed the original transfer")
        try fm.removeItem(at: target)
        try fm.moveItem(at: moved, to: target)
        let before = backend.downloadRequests
        let same = try await reopened.continueDownloads([item], client: client, destination: target, binding: binding, move: move)
        let repeated = try await reopened.continueDownloads([item], client: client, destination: target, binding: binding, move: move)
        try check(same == id && repeated == id && reopened.queue.snapshot().count == 1 && backend.downloadRequests == before,
                  "repeat did not retain the queued job: expected \(id), got \(String(describing: same)) and \(String(describing: repeated))")
        blocked = false
        reopened.refresh()
        try await complete(reopened.queue, id: id)
        try await wait { reopened.queue.snapshot().first?.historyCommitted == true }
        let remote = backend.root.appendingPathComponent(item.name)
        try check(try Data(contentsOf: plan.target) == payload && reopened.queue.snapshot().count == 1,
                  "reuse lost the saved destination or bytes")
        if move {
            try check(!fm.fileExists(atPath: remote.path) && !backend.mutations.isEmpty, "move did not retire the original")
        } else {
            try check(try Data(contentsOf: original) == existing && backend.mutations.isEmpty,
                      "Keep Both changed the original local or online file")
        }
        let afterCompletion = try await reopened.continueDownloads([item], client: client, destination: target, binding: binding, move: move)
        try check(afterCompletion == nil, "a fresh command incorrectly reused completed work")
        try await undo(reopened.queue, id: id, backend: backend)
        try check(try Data(contentsOf: original) == existing && Data(contentsOf: remote) == payload,
                  "Undo failed to restore original bytes")
        if !move { try check(!fm.fileExists(atPath: plan.target.path), "Undo left the copy behind") }
        let mode = move ? "move/Replace" : "copy/Keep Both"
        print("PASS repeated cloud-to-local \(mode) after browser ID reset retains the queue ID and destination; identity rejection and Undo verified")
    }

    static func admissionRejectsReplacedTarget() async throws {
        let fm = FileManager.default
        for queued in [true, false] {
            let root = try area("admission-target-exchange")
            defer { try? fm.removeItem(at: root) }
            let backend = try Backend(root.appendingPathComponent("remote"))
            let target = root.appendingPathComponent("target")
            let original = root.appendingPathComponent("original")
            let plans = root.appendingPathComponent("plans")
            let source = backend.root.appendingPathComponent("Proof.txt")
            let payload = Data("Owned cloud download bytes".utf8)
            let marker = Data("Independent replacement".utf8)
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            try payload.write(to: source, options: .withoutOverwriting)
            try payload.write(to: target.appendingPathComponent("Original.txt"), options: .withoutOverwriting)
            guard let binding = FileDropDestination(target) else { throw DownloadFailure(text: "target was not bound") }
            let client = backend.client()
            let item = try await client.children(of: nil)[0]
            var exchanged = false
            backend.afterDownload = { _ in
                guard !exchanged else { return }
                try fm.moveItem(at: target, to: original)
                try fm.createDirectory(at: target, withIntermediateDirectories: false)
                try marker.write(to: target.appendingPathComponent("Replacement.txt"), options: .withoutOverwriting)
                exchanged = true
            }
            do {
                if queued {
                    _ = try await CloudDownloadPublication.prepare(item, client: client, destination: target, move: true,
                        source: "Synthetic:/Proof.txt", root: plans, useExclusivePublication: true, targetBinding: binding)
                } else {
                    _ = try await PendingCloudDownload.prepare(item, client: client, destination: target, move: true,
                        root: plans, usePersistentDestination: true, targetBinding: binding)
                }
                throw DownloadFailure(text: "cloud download admitted a replaced target")
            } catch CommanderArchiveFailure.destinationChanged {}
            try check(exchanged && !binding.isCurrent && backend.mutations.isEmpty, "target exchange did not stop admission")
            try check(try Set(fm.contentsOfDirectory(atPath: target.path)) == ["Replacement.txt"] &&
                      Set(fm.contentsOfDirectory(atPath: original.path)) == ["Original.txt"],
                      "unexpected staging or marker under either target")
            try check(try Data(contentsOf: target.appendingPathComponent("Replacement.txt")) == marker &&
                      Data(contentsOf: original.appendingPathComponent("Original.txt")) == payload &&
                      Data(contentsOf: source) == payload, "cloud or local control bytes changed")
            if queued {
                try check(try CloudDownloadPublication.pending(root: plans).isEmpty, "failed download left an admissible queued plan")
            } else {
                try check(try PendingCloudDownload.pending(root: plans).isEmpty, "failed download left an admissible pending plan")
            }
            print("PASS \(queued ? "queued" : "foreground") cloud download rejects target exchanged during provider snapshot")
        }
    }
    static func recoveredFolderReadingProgress() async throws {
        let root = try area("reading-receipt")
        defer { try? FileManager.default.removeItem(at: root) }
        for (phase, expectedBytes, expectedFiles) in [("retain", Int64(5), 1), ("restore", Int64(12), 2)] {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["--download-reading-receipt-child", root.path, phase]
            try child.run()
            for _ in 0..<300 {
                if !child.isRunning { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            if child.isRunning {
                kill(child.processIdentifier, SIGKILL)
                child.waitUntilExit()
                throw DownloadFailure(text: "reading receipt child timed out")
            }
            child.waitUntilExit()
            try check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL,
                      "reading receipt child did not terminate at its checkpoint")
            let store = try CommanderPrivateStore(root)
            let progress = try CloudFolderDownloadCheckpoint.persistedProgress(store, entryCount: 3, finalizedFile: false)
            let actual = "bytes=\(progress?.bytes ?? -1) files=\(progress?.files ?? -1)"
            try check(progress?.bytes == expectedBytes && progress?.files == expectedFiles,
                      "incorrect reading receipt after \(phase): \(actual)")
            try check(try Data(contentsOf: root.appendingPathComponent("payload/First.bin")) == Data(repeating: 0x41, count: 5),
                      "first verified bytes changed")
            try check(try Data(contentsOf: root.appendingPathComponent("payload/Second.bin")) == Data(repeating: 0x42, count: 7),
                      "second verified bytes changed")
        }
        print("PASS folder reading receipt after two SIGKILLs advances to the two reverified local files without downloading again")
    }

    static func readingReceiptChild(_ root: URL, phase: String) async throws {
        let prefix = "OpenCommander-CloudDownload-reading-receipt-"
        guard root.deletingLastPathComponent().path == "/private/tmp", root.lastPathComponent.hasPrefix(prefix),
              UUID(uuidString: String(root.lastPathComponent.dropFirst(prefix.count))) != nil else {
            throw DownloadFailure(text: "invalid owned receipt fixture")
        }
        var interruptWrite = false
        func terminate() -> Never {
            guard Darwin.kill(getpid(), SIGKILL) == 0 else { _exit(98) }
            while true { _ = Darwin.pause() }
        }
        let store = try CommanderPrivateStore(root, checkpoint: { event in
            if interruptWrite, event == "file-synced" { terminate() }
        })
        let checkpoint = try CloudFolderDownloadCheckpoint(container: root, store: store,
            versions: ["": "directory version", "First.bin": "version-a", "Second.bin": "version-b"])
        try checkpoint.visitDirectory(checkpoint.payload, path: "")
        let files: [(String, Int, UInt8)] = [("First.bin", 5, 0x41), ("Second.bin", 7, 0x42)]
        for (name, count, byte) in files {
            let target = checkpoint.payload.appendingPathComponent(name)
            if phase == "retain" {
                let input = root.appendingPathComponent(name)
                try Data(repeating: byte, count: count).write(to: input, options: .withoutOverwriting)
                interruptWrite = name == "Second.bin"
                _ = try await checkpoint.retainFile(input, at: target, path: name)
            } else {
                let restored = try await checkpoint.restoreFile(target, path: name)
                try check(restored == Int64(count), "verified payload was not reused")
            }
        }
        if phase == "restore" { terminate() }
        throw DownloadFailure(text: "seed did not lose the second progress update")
    }

    private static func adapter(_ backend: Backend, root: URL,
                                checkpoint: (@Sendable (String) -> Void)? = nil,
                                nasFault: (@Sendable (NASExclusiveCopy.Checkpoint) throws -> Void)? = nil) -> CloudTransferCheckpoints {
        var roots = CloudTransferCheckpoints.Roots(); roots.downloads = root.appendingPathComponent("plans")
        return CloudTransferCheckpoints(roots: roots, client: { endpoint in
            guard endpoint == backend.endpoint else { throw DownloadFailure(text: "unexpected account endpoint") }
            return backend.client()
        }, reservation: { binding, path, writing in
            [.init(namespace: binding.endpoint + ":" + binding.account, components: path?.split(separator: "/").map(String.init) ?? [], writing: writing)]
        }, downloadCheckpoint: checkpoint, downloadNASFault: nasFault)
    }
    private static func enqueue(_ job: CloudDownloadPublication.Job, backend: Backend, root: URL,
                                checkpoint: (@Sendable (String) -> Void)? = nil) async throws -> (CloudTransferQueue, CloudTransferCheckpoints, UUID) {
        let executor = adapter(backend, root: root, checkpoint: checkpoint)
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"), validateBindings: executor.validateBindings, execute: executor.execute)
        let id = try queue.enqueue(await executor.request(.download(job)))
        return (queue, executor, id)
    }
    private static func complete(_ queue: CloudTransferQueue, id: UUID) async throws {
        try await wait { [.completed, .failed, .cancelled].contains(queue.snapshot().first { $0.id == id }!.state) }
        let result = queue.snapshot().first { $0.id == id }!
        guard result.state == .completed else { throw DownloadFailure(text: "download did not complete: " + result.state.rawValue + " " + (result.failure?.message ?? "")) }
    }
    private static func undo(_ queue: CloudTransferQueue, id: UUID, backend: Backend) async throws {
        let operations = try queue.result(id)!.operations
        for operation in operations.reversed() {
            switch operation {
            case .copy(let files): for file in files.reversed() { try file.undo(move: false) }
            case .cloud(let record):
                guard let payload = record.undo else { throw DownloadFailure(text: "move Undo missing") }
                _ = try await PersistentOnlineUndo.undo(payload, client: backend.client())
            default: throw DownloadFailure(text: "unexpected download operation")
            }
        }
    }
    static func runLoopbackDestination(_ root: URL, replace: Bool = false) async throws {
        let fm = FileManager.default
        let target = root.appendingPathComponent("Mount", isDirectory: true)
        try check(root.deletingLastPathComponent().path == "/private/tmp" &&
            root.lastPathComponent.hasPrefix("OpenCommander-CloudLoopbackQA-") &&
            NASExclusiveCopy.isLoopbackNFS(target), "isolated NFS export unavailable")
        let backend = try Backend(root.appendingPathComponent("SyntheticCloud"))
        let bytes = Data(repeating: 0x24, count: 256 * 1024)
        let source = backend.root.appendingPathComponent("Reference.bin")
        try bytes.write(to: source, options: .withoutOverwriting)
        let client = backend.client()
        guard let item = try await client.children(of: nil).first(where: { $0.name == source.lastPathComponent }) else {
            throw DownloadFailure(text: "isolated cloud source missing")
        }
        let plans = root.appendingPathComponent("plans")
        let previous = Data("Original retained writeback destination\n".utf8)
        let visible = target.appendingPathComponent("Reference.bin")
        let before = try? Data(contentsOf: visible)
        try check(replace ? before == previous : before == nil, "unexpected starting target")
        do {
            _ = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
                replace: replace, move: true, source: "Synthetic:/Reference.bin", root: plans)
            throw DownloadFailure(text: "externally synchronized mount admitted cloud source retirement")
        } catch let error as NSError where HistoryFailure(error).providerKey == "cloud_move_target_sync_unverified" {}
        try check(!fm.fileExists(atPath: plans.path) && backend.mutations.isEmpty &&
            (try? Data(contentsOf: visible)) == before, "rejected move touched either endpoint")

        let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
            replace: replace, source: "Synthetic:/Reference.bin", root: plans)
        try check(job.exclusive == true, "loopback NFS did not select exclusive publication")
        let (queue, executor, id) = try await enqueue(job, backend: backend, root: root)
        try await complete(queue, id: id)
        try check(queue.snapshot()[0].progress.externalSynchronizationUnverified == true &&
            Data(contentsOf: job.target) == bytes &&
            (try? Data(contentsOf: root.appendingPathComponent("Backend/Reference.bin"))) != bytes,
            "local bytes or external writeback gap was not verified")
        let publication = CloudDownloadPublication.folder(job, root: plans).appendingPathComponent("publication.json")
        let state = try JSONSerialization.jsonObject(with: Data(contentsOf: publication)) as? [String: Any]
        guard let path = state?["staging"] as? String else { throw DownloadFailure(text: "saved journal missing") }
        let privateParent = root.appendingPathComponent("plans-TransferJournals").appendingPathComponent(job.id.uuidString)
        let stage = URL(fileURLWithPath: path)
        let journal = try NASExclusiveCopy.inspect(stage)
        try check(stage.deletingLastPathComponent().path == privateParent.path &&
                  journal.privateExFATJournalParent == privateParent.path &&
                  !(try fm.contentsOfDirectory(atPath: target.path)).contains { $0.contains(".OpenCommanderExclusive-") },
                  "download wrote its private journal to the NFS export")
        if replace {
            let result = try await CloudDownloadPublication.resume(job, client: backend.client(), root: plans, progress: { _ in })
            let recovered = try await CloudDownloadPublication.reconcileCancellation(job, root: plans, reconcileRetirement: { _ in
                throw DownloadFailure(text: "a completed copy must never retire its cloud source")
            })
            let savedBackup = NASExclusiveCopy.replacementBackup(journal, stage: stage)
            func withExactBackup(_ operations: [OperationType]) throws -> Bool {
                guard operations.count == 1, case .copy(let files) = operations.first, files.count == 1 else { return false }
                return try files[0].replacedBackup?.path == savedBackup.path && Data(contentsOf: savedBackup) == previous
            }
            try check(withExactBackup(result) && withExactBackup(recovered?.operations ?? []),
                      "resume and cancellation must both verify the prior version at its NFS recovery path")
            print("PASS settled NFS replacement after receipt reopens with the same verified publication and backup")
        }
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
        try await executor.commitCompleted(queue, id: id) { key, operations in
            _ = try history.acceptCloud(id: key, operations: operations)
        }
        let records = try history.snapshot().history
        guard records.count == 1, case .copy(let files) = records.first, files.count == 1 else {
            throw DownloadFailure(text: "local result was not recorded once")
        }
        do {
            try files[0].undo(move: false)
            throw DownloadFailure(text: "Undo changed an unverified cached target")
        } catch let failure as NSError where HistoryFailure(failure).message == L10n.get("undo_external_sync_unverified") {}
        try check(try Data(contentsOf: source) == bytes && Data(contentsOf: job.target) == bytes && backend.mutations.isEmpty,
            "the refused operations changed source or destination")
        if replace {
            let savedBackup = NASExclusiveCopy.replacementBackup(journal, stage: stage)
            try files[0].verifyRecovery()
            let attribute = "com.opencommander.qa-replacement-metadata"
            let changed = Data("External metadata edit".utf8)
            try check(changed.withUnsafeBytes {
                setxattr(savedBackup.path, attribute, $0.baseAddress, $0.count, 0, XATTR_CREATE)
            } == 0, "could not edit the owned backup's metadata")
            do {
                try files[0].verifyRecovery()
                throw DownloadFailure(text: "the replacement receipt accepted unrelated metadata changes")
            } catch NASExclusiveCopy.Failure.changedTarget {}
            try check(removexattr(savedBackup.path, attribute, 0) == 0,
                      "could not restore metadata of the owned backup")
            try files[0].verifyRecovery()
            print("PASS unrelated backup metadata changes invalidate the recovery proof")
        }
        print("PASS loopback NFS cloud copy, pending synchronization notice and safe Move/Undo refusal")
    }

    static func runSMBImages() async throws {
        let fm = FileManager.default
        let share = URL(fileURLWithPath: "/Volumes/Public", isDirectory: true)
        try check(NASExclusiveCopy.isSMB(share), "SMB fixture share is unavailable")
        let target = share.appendingPathComponent("OpenCommander-LiveQA-CloudImages-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        let root = try area("smb-images")
        let backend = try Backend(root.appendingPathComponent("remote"))
        guard let webp = Data(base64Encoded: "UklGRh4AAABXRUJQVlA4TBEAAAAvAUAAAAdQqKoUr/+BiOh/AAA="),
              let webpSource = CGImageSourceCreateWithData(webp as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(webpSource, 0, nil) else {
            throw DownloadFailure(text: "Invalid WebP fixture")
        }
        let jpeg = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw DownloadFailure(text: "Could not create JPEG encoder")
        }
        CGImageDestinationAddImage(encoder, image, nil)
        try check(CGImageDestinationFinalize(encoder), "Could not encode JPEG fixture")
        let plans = root.appendingPathComponent("plans")
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
        let fixtures = [
            ("Grüße.jpg", jpeg as Data, false, false, false),
            ("日本語.webp", webp, false, true, false),
            ("Legacy.jpg", jpeg as Data, false, false, true),
            ("Move.webp", webp, true, true, false)
        ]
        for (index, fixture) in fixtures.enumerated() {
            let (name, original, moving, unsupportedDates, legacyPlan) = fixture
            let source = backend.root.appendingPathComponent(name)
            try original.write(to: source, options: .withoutOverwriting)
            let originalDate = Date(timeIntervalSince1970: 1_600_000_000)
            try fm.setAttributes([.creationDate: originalDate, .modificationDate: originalDate], ofItemAtPath: source.path)
            let client = backend.client()
            guard let item = try await client.children(of: nil).first(where: { $0.name == name }) else {
                throw DownloadFailure(text: "Owned fixture missing from provider listing")
            }
            var job = try await CloudDownloadPublication.prepare(item, client: client, destination: target, move: moving,
                source: "Synthetic:/" + name, root: plans)
            try check(job.exclusive == true, "Real SMB did not select exclusive publication")
            if legacyPlan {
                job.externalTarget = nil
                let store = try CommanderPrivateStore(CloudDownloadPublication.folder(job, root: plans))
                try store.write(JSONEncoder().encode(job), name: "plan.json", maximum: 32 * 1024 * 1024)
            }
            let nasFault: (@Sendable (NASExclusiveCopy.Checkpoint) throws -> Void)?
            if unsupportedDates {
                nasFault = { event in
                    if event == .flushingTargetPayload { throw POSIXError(.ENOTSUP) }
                    guard event == .writingTargetDates else { return }
                    errno = ENOTSUP
                    try NASExclusiveCopy.writeMetadata { -1 }
                }
            } else { nasFault = nil }
            let executor = adapter(backend, root: root, nasFault: nasFault)
            let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue-\(index)"),
                                               validateBindings: executor.validateBindings, execute: executor.execute)
            let id = try queue.enqueue(await executor.request(.download(job)))
            if moving {
                try await wait { queue.snapshot().first?.state == .failed || queue.snapshot().first?.state == .completed }
                let failed = queue.snapshot().first
                try check(failed?.state == .failed && failed?.failure?.domain == NSPOSIXErrorDomain &&
                          failed?.failure?.code == Int(ENOTSUP) && (try queue.result(id)) == nil,
                          "Cloud move accepted an unsupported destination payload flush")
                try check(try Data(contentsOf: source) == original && backend.mutations.isEmpty &&
                          history.snapshot().history.count == index, "Cloud move retired the original or published History")
                print("PASS synthetic cloud → real SMB move refuses unsupported flush and keeps remote source")
                continue
            }
            try await complete(queue, id: id)
            let saved = queue.snapshot().first { $0.id == id }
            try check((saved?.progress.timestampsNotPreserved == true) == unsupportedDates && saved?.progress.bytes == Int64(original.count),
                      "Completion did not report the verified bytes and timestamp limitation")
            try check(saved?.progress.externalSynchronizationUnverified == true,
                      "SMB completion lost the external sync notice")
            let persisted = try queue.result(id)?.completedProgress
            try check((persisted?.timestampsNotPreserved == true) == unsupportedDates && persisted?.externalSynchronizationUnverified == true,
                      "Durable receipt lost an SMB publication notice")
            try check(try Data(contentsOf: job.target) == original, "SMB image bytes differ")
            let decoded = CGImageSourceCreateWithURL(job.target as CFURL, nil)
                .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            try check(decoded?.width == 2 && decoded?.height == 2, "SMB image cannot be decoded")
            try await executor.commitCompleted(queue, id: id) { key, operations in
                _ = try history.acceptCloud(id: key, operations: operations)
            }
            let savedHistory = try history.snapshot().history
            guard savedHistory.count == index + 1,
                  let publication = savedHistory.compactMap({ operation -> FileUndoRecord? in
                      guard case .copy(let records) = operation else { return nil }
                      return records.first { $0.destination == job.target }
                  }).first else { throw DownloadFailure(text: "SMB image History entry missing") }
            try check(publication.hasUnpreservedDates == unsupportedDates && publication.hasUnconfirmedPayloadFlush == unsupportedDates, "Restored History lost the timestamp limitation")
            try publication.undo(move: false)
            try check(try !fm.fileExists(atPath: job.target.path) && Data(contentsOf: source) == original,
                      "SMB image Undo changed source or retained the copy")
            let details = unsupportedDates ? ", injected ENOTSUP and durable timestamp notice" : ""
            print("PASS synthetic cloud → real SMB \(name): equal bytes, image decode, decoded History and Undo\(details)")
        }
        print("Owned image fixtures: \(root.path), \(target.path)")
    }
    static func runLoopbackRemount(_ root: URL, action: String, phase: String, directory: Bool = false) async throws {
        let fm = FileManager.default
        let mount = root.appendingPathComponent("Mount", isDirectory: true)
        try check(root.deletingLastPathComponent().path == "/private/tmp" &&
            root.lastPathComponent.hasPrefix("OpenCommander-CloudLoopbackQA-"), "unexpected remount fixture")
        let state = root.appendingPathComponent(action, isDirectory: true)
        let target = mount.appendingPathComponent(action, isDirectory: true)
        let name = directory ? "Prüfordner" : "Reference.bin"
        let output = target.appendingPathComponent(name)
        let endpoint = state.appendingPathComponent("Cloud")
        let profileURL = state.appendingPathComponent("Profile.json")
        let expected = Data(repeating: 0x63, count: 384 * 1024)
        let source = endpoint.appendingPathComponent(name)
        let second = Data("Zweite geprüfte Cloud-Datei.\n".utf8)
        func verify(_ url: URL) throws -> Bool {
            if !directory { return try Data(contentsOf: url) == expected }
            return try Data(contentsOf: url.appendingPathComponent("Alpha.bin")) == expected &&
                Data(contentsOf: url.appendingPathComponent("Zweite Grüße.txt")) == second &&
                fm.contentsOfDirectory(atPath: url.appendingPathComponent("Leer").path).isEmpty &&
                Set(fm.contentsOfDirectory(atPath: url.path)) == ["Alpha.bin", "Zweite Grüße.txt", "Leer"]
        }
        if phase == "seed" {
            try check(NASExclusiveCopy.isLoopbackNFS(mount), "loopback mount missing at seed")
            try fm.createDirectory(at: state, withIntermediateDirectories: false)
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let backend = try Backend(endpoint)
            try JSONEncoder().encode(backend.profile).write(to: profileURL, options: .withoutOverwriting)
            if directory {
                try fm.createDirectory(at: source.appendingPathComponent("Leer"), withIntermediateDirectories: true)
                try expected.write(to: source.appendingPathComponent("Alpha.bin"), options: .withoutOverwriting)
                try second.write(to: source.appendingPathComponent("Zweite Grüße.txt"), options: .withoutOverwriting)
            } else {
                try expected.write(to: source, options: .withoutOverwriting)
            }
            let interruptReading = directory && action == "resume"
            if interruptReading {
                backend.listInNameOrder = true
                backend.afterDownload = { _ in
                    if backend.downloadRequests == 2 { _ = Darwin.kill(getpid(), SIGKILL) }
                }
            }
            let client = backend.client()
            guard let item = try await client.children(of: nil).first else { throw DownloadFailure(text: "fixture source absent") }
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
                source: "Synthetic:/" + name, root: state.appendingPathComponent("plans"))
            let (queue, _, id) = try await enqueue(job, backend: backend, root: state) { event in
                if !interruptReading, event == "copy-receipt-saved" { _ = Darwin.kill(getpid(), SIGKILL) }
            }
            try await complete(queue, id: id)
            throw DownloadFailure(text: "seed process survived its checkpoint")
        }
        let profile = try JSONDecoder().decode(CloudConnection.self, from: Data(contentsOf: profileURL))
        let backend = try Backend(endpoint, profile: profile)
        let executor = adapter(backend, root: state)
        let queue = try CloudTransferQueue(directory: state.appendingPathComponent("queue"),
            recoverProgress: executor.recoverProgress, reconcileCancellation: executor.reconcileCancellation,
            validateBindings: executor.validateBindings, execute: executor.execute)
        guard let job = queue.snapshot().first, job.state == .paused else {
            throw DownloadFailure(text: "original job was not paused at cold reopen")
        }
        if phase == "offline" {
            try check(!NASExclusiveCopy.isLoopbackNFS(mount), "target never detached")
            if directory, action == "resume" {
                try check(job.progress.phase == .reading && job.progress.bytes == Int64(expected.count) &&
                          job.progress.files == 1 && job.fraction < 1 && backend.downloadRequests == 0,
                          "cold reopen counted an unverified file or accessed the detached target")
            }
            if action == "cancel" { try queue.control(job.id, .cancel) }
            else { try queue.resume(job.id) }
            try await wait { queue.snapshot().first?.failure != nil }
            guard let paused = queue.snapshot().first else { throw DownloadFailure(text: "detached job disappeared") }
            try check(paused.id == job.id && paused.state == .paused &&
                paused.failure?.providerKey == "transfer_nas_reconnect" && paused.holdsReservation &&
                (paused.coldCancellationRecovery == true) == (action == "cancel") && queue.result(job.id) == nil &&
                fm.contentsOfDirectory(atPath: mount.path).isEmpty,
                "detached \(action) lost its checkpoint: \(paused.state.rawValue) \(paused.failure?.providerKey ?? "")")
            print("PASS detached cloud \(action) remains paused and preserves its exact reservation and bare mount")
        } else {
            try check(NASExclusiveCopy.isLoopbackNFS(mount), "loopback was not remounted")
            try queue.resume(job.id)
            try await complete(queue, id: job.id)
            let history = try CommanderHistoryStore(directory: state.appendingPathComponent("history"))
            for _ in 0..<2 {
                try await executor.commitCompleted(queue, id: job.id) { receipt, operations in
                    _ = try history.acceptCloud(id: receipt, operations: operations)
                }
            }
            try check(try verify(output) && history.snapshot().history.count == 1 &&
                queue.snapshot().first?.id == job.id, "remount lost exact copy, job or receipt")
            if directory {
                try check(backend.downloadRequests == (action == "resume" ? 1 : 0),
                          "recovery fetched a verified file again")
                let progress = queue.snapshot().first?.progress
                try check(progress?.bytes == Int64(expected.count + second.count) && progress?.files == 2,
                          "folder remount completion has incorrect verified counts")
            }
            print("PASS same NFS export reconciles cloud \(action) with exact bytes and one receipt")
        }
        try check(try verify(source) && backend.mutations.isEmpty, "cloud source changed")
    }
    private static func resumeVerifiedCloudLeaves() async throws {
        let fm = FileManager.default
        let root = try area("verified-leaf-resume")
        let backend = try Backend(root.appendingPathComponent("remote"), kind: "dropbox")
        let target = root.appendingPathComponent("target")
        let source = backend.root.appendingPathComponent("Ordner")
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        try fm.createDirectory(at: source.appendingPathComponent("Leer"), withIntermediateDirectories: true)
        try Data("Confirmed at the first attempt.".utf8).write(to: source.appendingPathComponent("Grüße.txt"))
        try Data("The interrupted download's independent sibling.".utf8).write(to: source.appendingPathComponent(".zweite.txt"))
        let expected = try await RemoteContent.snapshotAsync(source)
        let client = backend.client()
        guard let item = try await client.children(of: nil).first else { throw DownloadFailure(text: "missing fixture") }
        let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
            source: "Synthetic:/Ordner", root: root.appendingPathComponent("plans"))
        var firstPath: String?
        backend.afterDownload = { path in
            if backend.downloadRequests == 1 { firstPath = path }
            if backend.downloadRequests == 2 { throw CloudConnection.failure("remote_network") }
        }
        let executor = adapter(backend, root: root)
        let queueRoot = root.appendingPathComponent("queue")
        let id: UUID
        do {
            let queue = try CloudTransferQueue(directory: queueRoot, validateBindings: executor.validateBindings, execute: executor.execute)
            id = try queue.enqueue(await executor.request(.download(job)))
            try await wait { queue.snapshot().first?.state == .failed }
            try check(backend.downloadRequests == 2 && queue.result(id) == nil &&
                !fm.fileExists(atPath: job.target.path), "An interrupted child produced a public copy or success receipt")
        }
        backend.afterDownload = nil
        let reopened = try CloudTransferQueue(directory: queueRoot, validateBindings: executor.validateBindings, execute: executor.execute)
        try check(reopened.snapshot().first?.id == id, "The original directory download was not restored")
        guard let firstPath else { throw DownloadFailure(text: "First download not observed") }
        let staged = PendingCloudDownload.folder(job.download,
            root: CloudDownloadPublication.folder(job, root: root.appendingPathComponent("plans")).appendingPathComponent("download"))
        let cached = staged.appendingPathComponent("payload").appendingPathComponent((firstPath as NSString).lastPathComponent)
        let verified = try Data(contentsOf: cached)
        try Data(repeating: 0, count: verified.count).write(to: cached)
        try reopened.resume(id)
        try await wait { reopened.snapshot().first?.state == .failed }
        try check(backend.downloadRequests == 2 && reopened.result(id) == nil && !fm.fileExists(atPath: job.target.path),
            "A corrupt verified file was reused or overwritten on resume")
        try verified.write(to: cached)
        let remoteFirst = backend.root.appendingPathComponent(firstPath)
        let savedRemote = root.appendingPathComponent("HeldRemoteFile")
        try fm.moveItem(at: remoteFirst, to: savedRemote)
        try verified.write(to: remoteFirst)
        try reopened.resume(id)
        try await wait { reopened.snapshot().first?.state == .failed }
        try check(backend.downloadRequests == 2 && reopened.result(id) == nil, "A replaced remote object reused the old local receipt")
        try fm.removeItem(at: remoteFirst)
        try fm.moveItem(at: savedRemote, to: remoteFirst)
        try reopened.resume(id)
        try await complete(reopened, id: id)
        try check(backend.downloadRequests == 3, "Resume fetched an already verified child again")
        let result = try await RemoteContent.snapshotAsync(job.target)
        try check(result == expected, "Resumed directory bytes or paths differ")
        try await undo(reopened, id: id, backend: backend)
        let original = try await RemoteContent.snapshotAsync(source)
        try check(original == expected && backend.mutations.isEmpty && !fm.fileExists(atPath: job.target.path),
            "Read-only download Undo modified the source")
        print("PASS cloud folder resume fetched only the unfinished child, refusing corrupt cached bytes and a same-byte provider replacement; own fixture \(root.path)")
    }

    static func resumeVerifiedGraphLeaves() async throws {
        let fm = FileManager.default
        let root = try area("graph-leaf-resume")
        let target = root.appendingPathComponent("target")
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        let graph = GraphQueueState()
        graph.reportedFolderSizes["b"] = 0
        let files = ["first": ("Grüße.txt", Data("Confirmed Graph file".utf8)),
                     "second": ("zweite.txt", Data("Interrupted Graph file".utf8))]
        graph.nodes["empty"] = .init(id: "empty", name: "Leer", parent: "b")
        for (id, file) in files { graph.nodes[id] = .init(id: id, name: file.0, parent: "b", data: file.1) }
        GraphQueueProtocol.state = graph
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GraphQueueProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let clientID = UUID().uuidString
        var requested: [String] = []
        let browser = OneDriveClient(clientID: clientID, session: session, store: GraphQueueTokens(), downloadFile: { url in
            requested.append(url.lastPathComponent)
            if requested.count == 2 { throw URLError(.networkConnectionLost) }
            return try graph.download(url, below: root)
        })
        let factory = CommanderTransferClientFactory(clouds: { [] }, remotes: { [] }, nativeID: { clientID }, nativeBrowser: { _ in browser })
        var roots = CloudTransferCheckpoints.Roots()
        roots.downloads = root.appendingPathComponent("plans")
        let executor = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        let item = try await browser.metadata("b")
        let job = try await CloudDownloadPublication.prepare(item, client: browser, destination: target,
            source: "OneDrive Online:/Projects/Reports", root: roots.downloads)
        let queueRoot = root.appendingPathComponent("queue")
        let id: UUID
        do {
            let queue = try CloudTransferQueue(directory: queueRoot, validateBindings: executor.validateBindings, execute: executor.execute)
            id = try queue.enqueue(await executor.request(.download(job)))
            try await wait { queue.snapshot().first?.state == .failed }
            try check(requested.count == 2 && queue.result(id) == nil && !SafeFileOperations.exists(job.target),
                "Graph network failure reported a completed folder")
        }
        let queue = try CloudTransferQueue(directory: queueRoot, validateBindings: executor.validateBindings, execute: executor.execute)
        try check(queue.snapshot().first?.id == id, "Graph queue did not reopen the original job")
        let firstID = requested[0]
        let firstFile = files[firstID]!
        graph.lock.withLock { graph.reportedFolderSizes["b"] = Int64(files.values.reduce(0) { $0 + $1.1.count }) }
        // A revised folder must still stop the already-admitted transfer.
        graph.lock.withLock { graph.nodes["b"]!.version += 1 }
        try queue.resume(id)
        try await wait { queue.snapshot().first?.state == .failed }
        try check(requested.count == 2 && queue.result(id) == nil && !SafeFileOperations.exists(job.target),
                  "A changed folder eTag was accepted along with the settled size")
        graph.lock.withLock { graph.nodes["b"]!.version -= 1 }
        let stage = PendingCloudDownload.folder(job.download,
            root: CloudDownloadPublication.folder(job, root: roots.downloads).appendingPathComponent("download"))
        let cached = stage.appendingPathComponent("payload").appendingPathComponent(firstFile.0)
        if SafeFileOperations.exists(cached) {
            try check(try Data(contentsOf: cached) == firstFile.1, "Graph staged the wrong bytes")
            try Data(repeating: 0, count: firstFile.1.count).write(to: cached)
            try queue.resume(id)
            try await wait { queue.snapshot().first?.state == .failed }
            try check(requested.count == 2 && queue.result(id) == nil, "Graph accepted or re-fetched a corrupt cached leaf")
            try firstFile.1.write(to: cached)
            let original = graph.lock.withLock { graph.nodes.removeValue(forKey: firstID)! }
            graph.lock.withLock { graph.nodes["foreign"] = .init(id: "foreign", name: original.name, parent: original.parent, data: original.data) }
            try queue.resume(id)
            try await wait { queue.snapshot().first?.state == .failed }
            try check(requested.count == 2 && queue.result(id) == nil, "Graph reused a receipt for a same-byte replacement ID")
            graph.lock.withLock { graph.nodes.removeValue(forKey: "foreign"); graph.nodes[firstID] = original }
        }
        try queue.resume(id)
        try await complete(queue, id: id)
        try check(requested.count == 3 && requested[1] == requested[2],
            "Graph resumed the folder by fetching its already verified file again")
        let entries = try fm.contentsOfDirectory(atPath: job.target.path).map { $0.precomposedStringWithCanonicalMapping }
        try check(entries.count == 3 && Set(entries) == Set(files.values.map { $0.0 } + ["Leer"]), "Resumed Graph tree has the wrong entries")
        let expected = try await RemoteContent.snapshotAsync(job.target)
        for file in files.values {
            try check(try Data(contentsOf: job.target.appendingPathComponent(file.0)) == file.1, "Resumed Graph file differs")
        }
        let historyRoot = root.appendingPathComponent("history")
        do {
            let history = try CommanderHistoryStore(directory: historyRoot)
            for _ in 0..<2 {
                try await executor.commitCompleted(queue, id: id) { receipt, operations in
                    _ = try history.acceptCloud(id: receipt, operations: operations)
                }
            }
        }
        let saved = try CommanderHistoryStore(directory: historyRoot).snapshot().history
        guard saved.count == 1, case .copy(let records) = saved[0], records.count == 1 else {
            throw DownloadFailure(text: "Graph retry did not persist exactly one copy receipt")
        }
        try records[0].undo(move: false)
        try check(!SafeFileOperations.exists(job.target) && graph.writes.isEmpty &&
            graph.lock.withLock { files.allSatisfy { graph.nodes[$0.key]?.data == $0.value.1 } },
            "Graph Copy Undo did not preserve the original files")
        print("PASS Graph folder resume accepted a settled aggregate size, rejected a changed folder eTag, corrupted bytes and a same-byte replacement ID, and saved one undoable copy; own fixture \(root.path)")

        let legacyRoot = root.appendingPathComponent("legacy")
        let legacy = try await PendingCloudDownload.prepare(item, client: browser, destination: target, root: legacyRoot)
        try check(legacy.copyVersionFormat == nil && Set(legacy.version.keys) == Set(["b", "empty"] + Array(files.keys)),
            "Legacy fixture did not use the original ID-based manifest")
        let legacyStage = PendingCloudDownload.folder(legacy, root: legacyRoot).appendingPathComponent("payload")
        let legacyManifest = legacyStage.deletingLastPathComponent().appendingPathComponent("job.json")
        try check(chmod(legacyManifest.path, 0o644) == 0, "Could not reproduce the legacy manifest permissions")
        try fm.createDirectory(at: legacyStage, withIntermediateDirectories: false)
        try Data("Unverified pre-upgrade staging".utf8).write(to: legacyStage.appendingPathComponent("unproved.txt"))
        requested.removeAll()
        do {
            _ = try await PendingCloudDownload.resume(legacy, client: browser, root: legacyRoot)
            throw DownloadFailure(text: "Legacy Graph interruption did not fire")
        } catch let error as URLError where error.code == .networkConnectionLost {}
        guard let persisted = try PendingCloudDownload.pending(root: legacyRoot).first,
              persisted.id == legacy.id else { throw DownloadFailure(text: "Legacy Graph job did not reopen") }
        let resumed = try await PendingCloudDownload.resume(persisted, client: browser, root: legacyRoot)
        let legacyContent = try await RemoteContent.snapshotAsync(resumed)
        let savedMode = try fm.attributesOfItem(atPath: legacyManifest.path)[.posixPermissions] as? NSNumber
        try check(legacyContent == expected && requested.count == 3 && requested[1] == requested[2] && graph.writes.isEmpty &&
            savedMode?.intValue == 0o600,
            "Legacy OneDrive resume did not preserve the complete original version and cached file")
        print("PASS legacy OneDrive folder job resumed using its original object IDs and eTags, with exact tree and no duplicate fetch")

        let singleFile = try await browser.metadata(firstID)
        let single = try await CloudDownloadPublication.prepare(singleFile, client: browser, destination: target,
            source: "OneDrive Online:/Projects/Reports/" + firstFile.0, root: roots.downloads)
        var progress: [CloudTransferQueue.Progress] = []
        let result = try await executor.execute(await executor.request(.download(single))) { progress.append($0) }
        let byteCount = Int64(firstFile.1.count)
        try check(progress.contains(where: {
            $0.phase == .reading && $0.bytes == 0 && $0.total == byteCount && $0.files == 0 && $0.fileTotal == 1
        }), "The native OneDrive transfer card had no total while reading a known-size file")
        try check(try Data(contentsOf: single.target) == firstFile.1 &&
            result.completedProgress?.files == 1 && result.completedProgress?.bytes == byteCount,
            "Native OneDrive single-file progress did not end at the verified total")
        print("PASS OneDrive file transfer publishes known byte and file totals to the queue while reading")
    }

    private static func recoverVerifiedFolderProgress() async throws {
        let fm = FileManager.default
        let root = try area("kill")
        let backend = try Backend(root.appendingPathComponent("remote"))
        let folder = backend.root.appendingPathComponent("Folder")
        let target = root.appendingPathComponent("target")
        let first = Data(repeating: 42, count: 4096)
        let middle = Data(repeating: 63, count: 2048)
        let second = Data(repeating: 87, count: 8192)
        let confirmedBytes = Int64(first.count + middle.count)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        try first.write(to: folder.appendingPathComponent("aa-first.txt"))
        try middle.write(to: folder.appendingPathComponent("ab-verified.txt"))
        try second.write(to: folder.appendingPathComponent("zz-second.txt"))
        let client = backend.client()
        let item = try await client.children(of: nil)[0]
        let plans = root.appendingPathComponent("plans")
        let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
            source: "Synthetic:/Folder", root: plans)
        try JSONEncoder().encode(backend.profile).write(to: root.appendingPathComponent("backend.json"))
        try JSONEncoder().encode(job.id).write(to: root.appendingPathComponent("job-id.json"))
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--download-child", root.path, "reading-second-file"]
        try child.run()
        for _ in 0..<300 {
            if !child.isRunning { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit(); throw DownloadFailure(text: "folder download child timed out") }
        child.waitUntilExit()
        try check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL &&
            (try String(contentsOf: root.appendingPathComponent("kill-marker.txt"), encoding: .utf8)) == "reading-second-file",
            "Folder worker did not die while reading its second file")
        let staging = PendingCloudDownload.folder(job.download,
            root: CloudDownloadPublication.folder(job, root: plans).appendingPathComponent("download")).appendingPathComponent("payload")
        try check(try Data(contentsOf: staging.appendingPathComponent("aa-first.txt")) == first &&
            Data(contentsOf: staging.appendingPathComponent("ab-verified.txt")) == middle &&
            !SafeFileOperations.exists(staging.appendingPathComponent("zz-second.txt")),
            "Child did not leave the two verified files ready to reuse")
        let queueRoot = root.appendingPathComponent("queue")
        let index = queueRoot.appendingPathComponent("queue-v1.json")
        var data = try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as! [String: Any]
        var jobs = data["jobs"] as! [[String: Any]]
        try check(jobs.count == 1 && jobs[0]["state"] as? String == "running" && !SafeFileOperations.exists(job.target),
            "Folder worker had already reported a successful copy")
        // Model a persisted non-terminal byte sample taken after the second
        // response began but before any of its bytes became resumable.
        jobs[0]["progress"] = ["phase": "reading", "bytes": confirmedBytes + 512, "files": 2]
        data["jobs"] = jobs
        try JSONSerialization.data(withJSONObject: data).write(to: index)
        let clientsBeforeRecovery = backend.clients
        let listsBeforeRecovery = backend.listRequests
        let storageChecksBeforeRecovery = backend.storageEntryRequests
        let reading = DownloadGate()
        let executor = adapter(backend, root: root, checkpoint: { event in
            if event == "download-payload-verified" { _ = reading.take() }
        })
        var resumedReading: [CloudTransferQueue.Progress] = []
        let queue = try CloudTransferQueue(directory: queueRoot, recoverProgress: executor.recoverProgress,
            validateBindings: executor.validateBindings, execute: { request, progress in
                try await executor.execute(request) { value in
                    if reading.pending {
                        resumedReading.append(value)
                    }
                    progress(value)
                }
            })
        let recovered = queue.snapshot()[0]
        try check(recovered.state == .paused && recovered.progress.phase == .reading &&
            recovered.progress.bytes == confirmedBytes && recovered.progress.files == 2 &&
            recovered.progress.total == nil && recovered.fraction < 1 &&
            backend.clients == clientsBeforeRecovery && backend.listRequests == listsBeforeRecovery &&
            backend.storageEntryRequests == storageChecksBeforeRecovery && backend.downloadRequests == 0 &&
            (try queue.result(recovered.id)) == nil,
            "Cold folder progress did not restore the verified prefix without a provider call: \(recovered.progress)")
        try queue.resume(recovered.id)
        try await complete(queue, id: recovered.id)
        try check(!resumedReading.isEmpty && resumedReading.allSatisfy {
            $0.phase == .reading && ($0.files ?? 0) >= 2 && $0.bytes >= confirmedBytes
        }, "Resuming a folder download temporarily erased its verified reading progress: " +
            resumedReading.map { "\($0.phase.rawValue)/\($0.files ?? 0)/\($0.bytes)" }.joined(separator: ", "))
        try check(try backend.downloadRequests == 1 &&
            Data(contentsOf: job.target.appendingPathComponent("aa-first.txt")) == first &&
            Data(contentsOf: job.target.appendingPathComponent("ab-verified.txt")) == middle &&
            Data(contentsOf: job.target.appendingPathComponent("zz-second.txt")) == second,
            "Progress reconstruction changed the original resume or its exact files")
        print("PASS cold folder download kept both verified file counts and bytes throughout resume and fetched only the unfinished file")
    }

    private static func reportFolderPublicationFileProgress() async throws {
        for exclusive in [false, true] {
            let root = try area("publication-file-progress")
            let fm = FileManager.default
            let backend = try Backend(root.appendingPathComponent("remote"))
            let folder = backend.root.appendingPathComponent("Bundle")
            let target = root.appendingPathComponent("target")
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let files = ["aa-first.txt": Data(repeating: 31, count: 4096),
                         "zz-second.txt": Data(repeating: 42, count: 4 * 1024 * 1024)]
            for (name, bytes) in files { try bytes.write(to: folder.appendingPathComponent(name)) }
            let client = backend.client()
            let item = try await client.children(of: nil).first { $0.name == "Bundle" }!
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
                source: "Synthetic:/Bundle", root: root.appendingPathComponent("plans"), useExclusivePublication: exclusive)
            let steps = DownloadSteps()
            let checkingGate = DownloadGate()
            let checkingSignal = DispatchSemaphore(value: 0)
            let stagedFirstSize = Int64(files["aa-first.txt"]!.count)
            let totalSize = files.values.reduce(Int64(0)) { $0 + Int64($1.count) }
            let executor = adapter(backend, root: root, checkpoint: { event in
                if event == "copy-progress" { steps.stop() }
                if event == "local-destination-check-progress", checkingGate.take() {
                    _ = checkingSignal.wait(timeout: .now() + 12)
                }
            })
            let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"),
                validateBindings: executor.validateBindings, execute: executor.execute)
            let id = try queue.enqueue(await executor.request(.download(job)))
            defer { steps.release(); checkingSignal.signal() }
            for step in 1...8 {
                try await wait { steps.count >= step }
                try await Task.sleep(nanoseconds: 250_000_000)
                let progress = queue.snapshot()[0].progress
                if progress.bytes > stagedFirstSize, progress.bytes < totalSize, progress.total == totalSize { break }
                steps.advance()
            }
            let running = queue.snapshot()[0]
            try check(running.state == .running && running.progress.destinationWork?.phase == .writing &&
                running.progress.bytes > stagedFirstSize && running.progress.bytes < totalSize && running.progress.total == totalSize,
                "Fixture did not hold the second local file (exclusive=\(exclusive)): \(running.progress)")
            try check(running.progress.files == 1 && running.progress.fileTotal == 2 && running.fraction < 1,
                "Local publication lost the verified file counter (exclusive=\(exclusive)): \(running.progress)")
            try queue.control(id, .pause)
            steps.release()
            try await wait { queue.snapshot()[0].state == .paused }
            try check(queue.snapshot()[0].progress.files == 1 && (try queue.result(id)) == nil,
                "Pause changed the verified file count or completed the transfer")
            let reads = backend.downloadRequests
            try queue.resume(id)
            try await wait {
                guard let work = queue.snapshot()[0].progress.destinationWork else { return false }
                return work.phase == .verifying && !work.countsEntries && work.checked > 0 && work.checked < work.total
            }
            let verifying = queue.snapshot()[0]
            try check(verifying.state == .running && verifying.progress.files == 1 && verifying.progress.fileTotal == 2 &&
                verifying.progress.bytes == totalSize && verifying.fraction < 1 && (try queue.result(id)) == nil,
                "Local verification replaced the writing counters or reported completion (exclusive=\(exclusive))")
            checkingSignal.signal()
            try await complete(queue, id: id)
            try check(backend.downloadRequests == reads && queue.snapshot()[0].progress.files == 2 && queue.snapshot()[0].fraction == 1,
                "Resume did not finish the original local publication without re-downloading")
            for (name, bytes) in files {
                try check(try Data(contentsOf: job.target.appendingPathComponent(name)) == bytes &&
                    Data(contentsOf: folder.appendingPathComponent(name)) == bytes, "Local publication changed a fixture file")
            }
            print("PASS cloud folder publication reports one verified local file out of two, pauses and resumes exactly (exclusive=\(exclusive))")
            print("PASS cloud destination reports partial verification separately from all written bytes (exclusive=\(exclusive))")
        }
    }

    private static func retainDestinationReadbackFailure() async throws {
        let root = try area("destination-readback")
        let fm = FileManager.default
        let backend = try Backend(root.appendingPathComponent("remote"))
        let folder = backend.root.appendingPathComponent("Bundle")
        let target = root.appendingPathComponent("target")
        let leaf = "Nested/Grüße.bin"
        let sourceFile = folder.appendingPathComponent(leaf)
        let sourceSibling = folder.appendingPathComponent("Control.txt")
        let targetControl = target.appendingPathComponent("Separate.txt")
        try fm.createDirectory(at: sourceFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        let sourceBytes = Data(repeating: 0x63, count: 128 * 1024)
        let controlBytes = Data("unrelated test data".utf8)
        try sourceBytes.write(to: sourceFile)
        try controlBytes.write(to: sourceSibling)
        try controlBytes.write(to: targetControl)
        let client = backend.client()
        let item = try await client.children(of: nil).first { $0.name == "Bundle" }!
        let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
            source: "Synthetic:/Bundle", root: root.appendingPathComponent("plans"), useExclusivePublication: true)
        let output = job.target.appendingPathComponent(leaf)
        let sibling = job.target.appendingPathComponent("Control.txt")
        let gate = DownloadGate()
        let executor = adapter(backend, root: root, nasFault: { event in
            if event == .wroteUncheckpointedBytes, SafeFileOperations.exists(output), gate.take() {
                let writer = try FileHandle(forWritingTo: output)
                defer { try? writer.close() }
                try writer.seek(toOffset: 1230)
                try writer.write(contentsOf: Data([0x61]))
                try writer.synchronize()
            }
        })
        let queuePath = root.appendingPathComponent("queue")
        var queue: CloudTransferQueue? = try CloudTransferQueue(directory: queuePath,
            recoverProgress: executor.recoverProgress, validateBindings: executor.validateBindings, execute: executor.execute)
        let id = try queue!.enqueue(await executor.request(.download(job)))
        try await wait { queue!.snapshot().first?.state == .failed }
        let failed = queue!.snapshot()[0]
        try check(failed.failedTargetReadbackPath == output.path,
            "Cloud readback failure lost the exact nested destination: \(failed.failure?.message ?? "unknown")")
        try check(failed.failure?.domain == NASExclusiveCopy.Failure.errorDomain &&
            failed.failure?.code == NASExclusiveCopy.Failure.changedTarget.rawValue && failed.holdsReservation &&
            (try queue!.result(id)) == nil, "Readback conflict became an apparent completion")
        let modified = try Data(contentsOf: output)
        try check(modified[1230] == 0x61 && (try Data(contentsOf: sourceFile)) == sourceBytes,
            "Failure changed the source or rewrote its reported target")
        let siblingID = try fm.attributesOfItem(atPath: sibling.path)[.systemFileNumber] as? NSNumber
        queue = nil

        let clean = adapter(backend, root: root)
        let reopened = try CloudTransferQueue(directory: queuePath, recoverProgress: clean.recoverProgress,
            validateBindings: clean.validateBindings, execute: clean.execute)
        try check(reopened.snapshot()[0].id == id && reopened.snapshot()[0].failedTargetReadbackPath == output.path,
            "The saved job lost its readback diagnostic on cold reopen")
        let reads = backend.downloadRequests
        try reopened.resume(id)
        try await wait { reopened.snapshot()[0].state == .failed }
        try check(reopened.snapshot()[0].failedTargetReadbackPath == output.path &&
            (try Data(contentsOf: output)) == modified && (try reopened.result(id)) == nil,
            "Retry rewrote the changed destination or lost its diagnostic")

        // Repair only the independently changed byte in this disposable fixture.
        let repair = try FileHandle(forWritingTo: output)
        try repair.seek(toOffset: 1230)
        try repair.write(contentsOf: Data([sourceBytes[1230]]))
        try repair.synchronize()
        try repair.close()
        try reopened.resume(id)
        try await complete(reopened, id: id)
        try check(reopened.snapshot()[0].failedTargetReadbackPath == nil &&
            backend.downloadRequests == reads && (try Data(contentsOf: output)) == sourceBytes &&
            (try Data(contentsOf: sibling)) == controlBytes && siblingID != nil &&
            (try fm.attributesOfItem(atPath: sibling.path)[.systemFileNumber] as? NSNumber) == siblingID,
            "The same job did not recover without re-downloading or rewriting a verified sibling")
        let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
        try await clean.commitCompleted(reopened, id: id) { key, operations in
            _ = try history.acceptCloud(id: key, operations: operations)
        }
        try check(try history.snapshot().history.count == 1, "The retried job did not create one History entry")
        try await undo(reopened, id: id, backend: backend)
        try check(!SafeFileOperations.exists(job.target) && (try Data(contentsOf: targetControl)) == controlBytes &&
            (try Data(contentsOf: sourceFile)) == sourceBytes && backend.mutations.isEmpty,
            "Undo affected files outside the owned cloud copy")
        print("PASS cloud destination readback names the failed nested leaf across reopen/retry and preserves both versions until controlled repair; same job completes and undoes exactly")
    }

    static func run() async throws {
        try await providerMoveUndoAfterRestore()
        try await admissionRejectsReplacedTarget()
        try await repeatSelectedDownload()
        try await recoveredFolderReadingProgress()
        try await recoverVerifiedFolderProgress()
        try await reportFolderPublicationFileProgress()
        try await retainDestinationReadbackFailure()
        try await resumeVerifiedGraphLeaves()
        try await resumeVerifiedCloudLeaves()
        try await cancelPublishedCopies()
        try await cancelExclusivePartialCopies()
        let fm = FileManager.default
        var count = 0
        func pass(_ name: String) { count += 1; print("PASS " + name) }
        do {
            let root = try area("tree-revision-resume")
            let backend = try Backend(root.appendingPathComponent("remote"), kind: "dropbox")
            let target = root.appendingPathComponent("target")
            let folder = backend.root.appendingPathComponent("Ordner")
            let leaf = folder.appendingPathComponent("Grüße.txt")
            let second = folder.appendingPathComponent("Zweite.txt")
            let bytes = Data("A revision-bound leaf\n".utf8)
            let secondBytes = Data("Second leaf\n".utf8)
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try bytes.write(to: leaf)
            try secondBytes.write(to: second)
            let client = backend.client()
            let item = try await client.children(of: nil).first { $0.name == "Ordner" }!
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
                source: "Synthetic:/Ordner", root: root.appendingPathComponent("plans"), useExclusivePublication: true)
            try check(job.download.copyVersionFormat == 1 && backend.downloadRequests == 0,
                      "Read-only folder preparation downloaded payload bytes")
            let original = root.appendingPathComponent("original"), substitute = root.appendingPathComponent("substitute")
            let secondOriginal = root.appendingPathComponent("second-original")
            let secondSubstitute = root.appendingPathComponent("second-substitute")
            try fm.moveItem(at: leaf, to: original)
            try fm.moveItem(at: second, to: secondOriginal)
            try bytes.write(to: leaf)
            try secondBytes.write(to: second)
            do {
                _ = try await client.downloadTree(item, matching: job.download.version)
                throw DownloadFailure(text: "Folder read accepted a same-bytes replacement")
            } catch let error as NSError where error.domain == "OpenCommander.Cloud" && error.localizedDescription == "cloud_undo_changed" {
                try check(backend.downloadRequests == 0, "Folder reader downloaded a leaf with the wrong object ID")
            }
            try fm.moveItem(at: leaf, to: substitute)
            try fm.moveItem(at: second, to: secondSubstitute)
            try fm.moveItem(at: original, to: leaf)
            try fm.moveItem(at: secondOriginal, to: second)
            let marker = root.appendingPathComponent("planning-held"), release = DispatchSemaphore(value: 0), gate = DownloadGate()
            let executor = adapter(backend, root: root, checkpoint: { event in
                if event == "before-stage-planning", gate.take() {
                    try? Data().write(to: marker, options: .withoutOverwriting)
                    _ = release.wait(timeout: .now() + 10)
                }
            })
            let directory = root.appendingPathComponent("queue")
            var queue: CloudTransferQueue? = try CloudTransferQueue(directory: directory,
                validateBindings: executor.validateBindings, execute: executor.execute)
            var reading: [CloudTransferQueue.Progress] = []
            queue!.changed = { jobs, _, _ in
                if let progress = jobs.first?.progress, progress.phase == .reading {
                    reading.append(progress)
                }
            }
            let id = try queue!.enqueue(await executor.request(.download(job)))
            try await wait { fm.fileExists(atPath: marker.path) }
            let total = Int64(bytes.count + secondBytes.count)
            let leafSizes = [Int64(bytes.count), Int64(secondBytes.count)]
            try check(reading.contains { $0.files == 1 && leafSizes.contains($0.bytes) } &&
                      reading.last?.bytes == total && reading.last?.files == 2 &&
                      reading.allSatisfy { $0.total == nil && $0.fileTotal == nil } &&
                      zip(reading, reading.dropFirst()).allSatisfy { $0.0.bytes <= $0.1.bytes },
                      "Folder reading progress reset at a file boundary or reported a premature total")
            try queue!.pauseAll()
            release.signal()
            try await wait { queue!.snapshot().first?.state == .paused }
            try check(backend.downloadRequests == 2, "Folder transfer fetched more than the two verified leaves")
            queue = nil
            let reopened = try CloudTransferQueue(directory: directory,
                validateBindings: executor.validateBindings, execute: executor.execute)
            try check(reopened.snapshot().first?.id == id && reopened.snapshot().first?.state == .paused,
                      "Paused folder download lost its saved job identity")
            try reopened.resume(id)
            try await complete(reopened, id: id)
            try check(try backend.downloadRequests == 2 &&
                      Data(contentsOf: job.target.appendingPathComponent(leaf.lastPathComponent)) == bytes &&
                      Data(contentsOf: job.target.appendingPathComponent(second.lastPathComponent)) == secondBytes,
                      "Cold folder Resume fetched the staged payload again or changed the bytes")
            try await undo(reopened, id: id, backend: backend)
            try check(try !fm.fileExists(atPath: job.target.path) && Data(contentsOf: leaf) == bytes && backend.mutations.isEmpty,
                      "Read-only folder Undo changed the cloud source")
            pass("read-only folder checks exact listed object identity, downloads once and cold-resumes staged bytes")
            pass("folder reading totals advance across verified files without resetting for the next leaf")
        }
        for exclusive in [false, true] {
            let root = try area("pause-planning"), backend = try Backend(root.appendingPathComponent("remote"))
            let target = root.appendingPathComponent("target"), source = backend.root.appendingPathComponent("Plan.txt")
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let original = Data(repeating: 45, count: 2 * 1024 * 1024)
            try original.write(to: source)
            let client = backend.client(), item = try await client.children(of: nil).first { $0.name == "Plan.txt" }!
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
                source: "Synthetic:/Plan.txt", root: root.appendingPathComponent("plans"), useExclusivePublication: exclusive)
            let admittedTargetContents = Set(try fm.contentsOfDirectory(atPath: target.path))
            let marker = root.appendingPathComponent("planning-held"), release = DispatchSemaphore(value: 0), gate = DownloadGate()
            let executor = adapter(backend, root: root, checkpoint: { event in
                if event == "before-stage-planning", gate.take() {
                    try? Data().write(to: marker, options: .withoutOverwriting)
                    _ = release.wait(timeout: .now() + 10)
                }
            })
            let directory = root.appendingPathComponent("queue")
            var queue: CloudTransferQueue? = try CloudTransferQueue(directory: directory,
                validateBindings: executor.validateBindings, execute: executor.execute)
            let id = try queue!.enqueue(await executor.request(.download(job)))
            try await wait { fm.fileExists(atPath: marker.path) }
            try queue!.pauseAll()
            release.signal()
            try await wait { queue!.snapshot().first?.state == .paused }
            try check(try Set(fm.contentsOfDirectory(atPath: target.path)) == admittedTargetContents &&
                      !fm.fileExists(atPath: job.target.path), "Pause during cloud planning created a private engine stage or destination")
            try check(try queue!.result(id) == nil && Data(contentsOf: source) == original, "Paused planning fabricated completion or altered source")
            queue = nil
            let reopened = try CloudTransferQueue(directory: directory,
                validateBindings: executor.validateBindings, execute: executor.execute)
            try check(reopened.snapshot().first?.id == id && reopened.snapshot().first?.state == .paused,
                      "Reopening lost or started the paused cloud job")
            try reopened.resume(id); try await complete(reopened, id: id)
            try check(try Data(contentsOf: job.target) == original && Data(contentsOf: source) == original,
                      "Cold retry did not publish the original cloud bytes")
            try await undo(reopened, id: id, backend: backend)
            try check(try !fm.fileExists(atPath: job.target.path) && Data(contentsOf: source) == original, "Undo lost the original cloud source")
            pass((exclusive ? "exclusive" : "private") + " cloud planning Pause creates no stage; cold same-job Resume and Undo preserve exact bytes")
        }
        for exclusive in [false, true] {
        for scenario in ["file", "tree", "replacement", "keep-both", "move", "replacement-move"] {
            let root = try area((exclusive ? "exclusive-" : "") + scenario), remote = root.appendingPathComponent("remote"), backend = try Backend(remote)
            let target = root.appendingPathComponent("target"); try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let tree = scenario == "tree", name = tree ? "Ordner" : "Prüfung.txt", source = remote.appendingPathComponent(name)
            let original = Data("Synthetic cloud download original\n".utf8), previous = Data("Existing local data retained\n".utf8)
            if tree {
                try fm.createDirectory(at: source.appendingPathComponent("Unterordner/Leer"), withIntermediateDirectories: true)
                try original.write(to: source.appendingPathComponent("Unterordner/Grüße.txt"))
                try Data().write(to: source.appendingPathComponent("Empty.txt"))
            } else { try original.write(to: source) }
            let replacement = scenario.contains("replacement"), keep = scenario == "keep-both", move = scenario.contains("move")
            if replacement || keep { try previous.write(to: target.appendingPathComponent(name)) }
            let client = backend.client(), item = try await client.children(of: nil).first { $0.name == name }!
            let output = keep ? "Prüfung (2).txt" : name
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target, name: output,
                replace: replacement, move: move, source: "Synthetic:/" + name, root: root.appendingPathComponent("plans"), useExclusivePublication: exclusive)
            let (queue, executor, id) = try await enqueue(job, backend: backend, root: root)
            var progress: [CloudTransferQueue.Progress] = []
            if move {
                queue.changed = { jobs, _, _ in
                    if let job = jobs.first(where: { $0.id == id && $0.state == .running }) { progress.append(job.progress) }
                }
            }
            try await complete(queue, id: id)
            if move {
                guard let retaining = progress.firstIndex(where: { $0.phase == .retaining }) else {
                    throw DownloadFailure(text: "published download never reported source retention")
                }
                try check(progress[retaining...].allSatisfy {
                    ($0.phase == .retaining || $0.phase == .verifying) &&
                        $0.bytes == Int64(original.count) && $0.total == Int64(original.count) &&
                        $0.files == 1 && $0.fileTotal == 1
                }, "source retention reset the published download's phase or counters: " + scenario)
                pass("published download retains its exact counters throughout source retention")
            }
            let counters = queue.snapshot().first { $0.id == id }!.progress
            try check(counters.bytes == Int64(original.count) && counters.total == Int64(original.count) &&
                      counters.files == (tree ? 2 : 1) && counters.fileTotal == (tree ? 2 : 1),
                      "completed download lost exact payload/file counters: " + scenario)
            let expected = tree ? job.target.appendingPathComponent("Unterordner/Grüße.txt") : job.target
            try check(try Data(contentsOf: expected) == original, "download bytes differ: " + scenario)
            if tree { try check(fm.fileExists(atPath: job.target.appendingPathComponent("Unterordner/Leer").path), "empty tree directory missing") }
            try check(fm.fileExists(atPath: source.path) != move, "source lifetime incorrect: " + scenario)
            if keep { try check(try Data(contentsOf: target.appendingPathComponent(name)) == previous, "keep-both overwrote existing version") }
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
            try await executor.commitCompleted(queue, id: id) { key, operations in _ = try history.acceptCloud(id: key, operations: operations) }
            try check(try CloudDownloadPublication.load(job.id, root: root.appendingPathComponent("plans")) == nil, "acknowledged download journal not retired")
            try check(try history.snapshot().history.count == 1, "download receipt/history mismatch")
            try await undo(queue, id: id, backend: backend)
            if replacement { try check(try Data(contentsOf: job.target) == previous, "Undo did not restore original local version") }
            else { try check(!fm.fileExists(atPath: job.target.path), "Undo left copied destination") }
            if move { try check(try Data(contentsOf: source) == original, "move Undo did not restore remote source") }
            pass("durable cloud " + (exclusive ? "exclusive " : "") + scenario + " publication, exact content, History acknowledgement and Undo; " + root.path)
        }
        }
        for exclusive in [false, true] {
            let root = try area(exclusive ? "exclusive-changed-target" : "changed-target"), backend = try Backend(root.appendingPathComponent("remote"))
            let source = backend.root.appendingPathComponent("Source.txt"), target = root.appendingPathComponent("target")
            try fm.createDirectory(at: target, withIntermediateDirectories: false); try Data("source".utf8).write(to: source)
            let destination = target.appendingPathComponent("Source.txt")
            try Data("approved old version".utf8).write(to: destination)
            let client = backend.client(), item = try await client.children(of: nil).first { $0.name == "Source.txt" }!
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target, replace: true,
                source: "Synthetic:/Source.txt", root: root.appendingPathComponent("plans"), useExclusivePublication: exclusive)
            let changed = Data("new external occupant".utf8); try changed.write(to: destination)
            let (queue, _, id) = try await enqueue(job, backend: backend, root: root)
            try await wait { queue.snapshot()[0].state == .failed }
            try check(try Data(contentsOf: destination) == changed, "download replaced changed local destination")
            try check(try queue.result(id) == nil, "failed destination conflict invented success")
            pass((exclusive ? "exclusive " : "native ") + "confirmed replacement refuses destination changed after admission, retaining external bytes and checkpoint")
        }
        for exclusive in [false, true] {
            let root = try area(exclusive ? "exclusive-pause" : "pause"), backend = try Backend(root.appendingPathComponent("remote")), target = root.appendingPathComponent("target")
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let original = Data(repeating: 61, count: 4 * 1024 * 1024), source = backend.root.appendingPathComponent("Pause.txt")
            try original.write(to: source)
            let client = backend.client(), item = try await client.children(of: nil).first { $0.name == "Pause.txt" }!
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
                source: "Synthetic:/Pause.txt", root: root.appendingPathComponent("plans"), useExclusivePublication: exclusive)
            let marker = root.appendingPathComponent("paused-block.txt"), signal = DispatchSemaphore(value: 0), gate = DownloadGate()
            let (queue, _, id) = try await enqueue(job, backend: backend, root: root, checkpoint: { event in
                if event == "copy-progress" && gate.take() {
                    try? Data("held inside local byte copy".utf8).write(to: marker)
                    _ = signal.wait(timeout: .now() + 10)
                }
            })
            try await wait { fm.fileExists(atPath: marker.path) }
            try queue.control(id, .pause); signal.signal()
            try await wait { queue.snapshot()[0].state == .paused }
            if exclusive {
                let partial = try Data(contentsOf: job.target)
                try check(!partial.isEmpty && partial.count < original.count && original.starts(with: partial), "exclusive Pause lost its visible owned prefix")
            } else { try check(!fm.fileExists(atPath: job.target.path), "paused private copy was published early") }
            try check(try Data(contentsOf: source) == original, "pause changed cloud source")
            try queue.resume(id); try await complete(queue, id: id)
            try check(try Data(contentsOf: job.target) == original, "interactive paused byte copy did not resume exactly")
            pass((exclusive ? "exclusive visible owned prefix: " : "native private partial: ") + "real queue Pause stops local worker; same job resumes exact bytes")
        }
        for exclusive in [false, true] {
        for moving in [false, true] {
            let root = try area(exclusive ? "exclusive-late-cancel" : "late-cancel"), backend = try Backend(root.appendingPathComponent("remote")), target = root.appendingPathComponent("target")
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let original = Data("late cancellation source".utf8), source = backend.root.appendingPathComponent("Cancel.txt")
            try original.write(to: source)
            let client = backend.client(), item = try await client.children(of: nil).first { $0.name == "Cancel.txt" }!
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target, move: moving,
                source: "Synthetic:/Cancel.txt", root: root.appendingPathComponent("plans"), useExclusivePublication: exclusive)
            let box = DownloadTaskBox()
            let task = Task { @MainActor in
                try await CloudDownloadPublication.resume(job, client: backend.client(), root: root.appendingPathComponent("plans"), progress: { _ in },
                    checkpoint: { event in if event == "copy-receipt-saved" { box.cancel() } })
            }
            box.set(task)
            var operations: [OperationType]
            if moving {
                do { _ = try await task.value; throw DownloadFailure(text: "cancelled move removed source") }
                catch is CancellationError { }
                try check(try Data(contentsOf: source) == original, "late cancel changed remote source")
                try check(try Data(contentsOf: job.target) == original, "late cancel lost verified local copy")
                operations = try await CloudDownloadPublication.resume(job, client: backend.client(), root: root.appendingPathComponent("plans"), progress: { _ in })
            } else {
                operations = try await task.value
                try check(task.isCancelled, "late-copy cancellation hook did not run")
            }
            try check(operations.count == 1, "late cancel/retry lost ownership receipt")
            if moving {
                guard case .cloud(let record) = operations[0], let undo = record.undo else { throw DownloadFailure(text: "retried move Undo absent") }
                _ = try await PersistentOnlineUndo.undo(undo, client: backend.client())
                try check(try Data(contentsOf: source) == original, "retried move Undo lost source")
            }
            pass((exclusive ? "exclusive " : "native ") + (moving ? "late move cancellation retains both copies and durable receipt; explicit retry and Undo restore exact source" : "verified copy completion wins a real late cancellation after its durable ownership receipt"))
        }
        }
        for phase in ["download-payload-verified", "tampered:download-payload-verified", "legacy:download-payload-verified", "download-verified", "engine-created", "stage-saved", "copy-progress", "before-publication", "published-before-engine-receipt", "local-published", "copy-receipt-saved", "source-retained", "exclusive:engine-created", "exclusive:stage-saved", "exclusive:nas-wrote-uncheckpointed", "exclusive:nas-retained-previous", "exclusive:local-published", "exclusive:copy-receipt-saved", "exclusive:source-retained", "tree:copy-receipt-saved", "exclusive:tree:copy-receipt-saved", "tree:replace:copy-receipt-saved", "exclusive:tree:replace:copy-receipt-saved"] {
            let root = try area("kill"), backend = try Backend(root.appendingPathComponent("remote"))
            let target = root.appendingPathComponent("target"); try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let original = Data(repeating: 73, count: 4 * 1024 * 1024), previous = Data("original local version".utf8)
            let tree = phase.split(separator: ":").contains("tree")
            let name = tree ? "Killed Folder" : "Killed.txt"
            let source = backend.root.appendingPathComponent(name)
            if tree {
                try fm.createDirectory(at: source, withIntermediateDirectories: false)
                try original.write(to: source.appendingPathComponent("Grüße.txt"))
                try Data().write(to: source.appendingPathComponent("Empty.txt"))
            } else {
                try original.write(to: source)
            }
            let replacing = phase.split(separator: ":").contains("replace") ||
                ["before-publication", "published-before-engine-receipt", "exclusive:nas-retained-previous"].contains(phase)
            let moving = phase == "source-retained" || phase == "exclusive:source-retained"
            let output = target.appendingPathComponent(name)
            let previousFile = tree ? output.appendingPathComponent("Original.txt") : output
            if replacing {
                if tree { try fm.createDirectory(at: output, withIntermediateDirectories: false) }
                try previous.write(to: previousFile)
            }
            let client = backend.client(), item = try await client.children(of: nil).first { $0.name == name }!
            let plans = root.appendingPathComponent("plans")
            var job = try await CloudDownloadPublication.prepare(item, client: client, destination: target, replace: replacing, move: moving,
                source: "Synthetic:/" + name, root: plans, useExclusivePublication: phase.hasPrefix("exclusive:"))
            let legacy = phase.hasPrefix("legacy:")
            if legacy {
                var descriptor = try JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as! [String: Any]
                var download = descriptor["download"] as! [String: Any]
                download.removeValue(forKey: "copyVersionFormat")
                download["version"] = try await client.remoteSnapshot(item)
                descriptor["download"] = download
                job = try JSONDecoder().decode(CloudDownloadPublication.Job.self,
                    from: JSONSerialization.data(withJSONObject: descriptor))
                let outer = CloudDownloadPublication.folder(job, root: plans)
                let manifest = PendingCloudDownload.folder(job.download, root: outer.appendingPathComponent("download")).appendingPathComponent("job.json")
                try JSONEncoder().encode(job.download).write(to: manifest)
                try check(chmod(manifest.path, 0o644) == 0, "Could not reproduce the older digest-only manifest")
                let plan = outer.appendingPathComponent("plan.json")
                try JSONEncoder().encode(job).write(to: plan)
                try check(chmod(plan.path, 0o600) == 0, "Could not persist owned older queue plan")
            }
            try JSONEncoder().encode(backend.profile).write(to: root.appendingPathComponent("backend.json"))
            try JSONEncoder().encode(job.id).write(to: root.appendingPathComponent("job-id.json"))
            let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--download-child", root.path, phase]
            try child.run()
            for _ in 0..<600 { if !child.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
            if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit(); throw DownloadFailure(text: "child phase timed out: " + phase) }
            child.waitUntilExit()
            try check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "download child was not killed: reason=\(child.terminationReason.rawValue), status=\(child.terminationStatus)")
            try check(try String(contentsOf: root.appendingPathComponent("kill-marker.txt"), encoding: .utf8) == phase, "wrong child kill phase")
            let executor = adapter(backend, root: root), queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"),
                recoverProgress: executor.recoverProgress, validateBindings: executor.validateBindings, execute: executor.execute)
            try check(queue.snapshot().count == 1 && queue.snapshot()[0].state == .paused && queue.snapshot()[0].request.checkpoint == job.id,
                      "crash did not restore original paused queue checkpoint")
            let id = queue.snapshot()[0].id
            let hasNestedReceipt = phase.hasSuffix("download-payload-verified")
            if hasNestedReceipt {
                let reading = queue.snapshot()[0]
                try check(reading.progress.phase == .reading && reading.progress.bytes == Int64(original.count) &&
                    reading.progress.total == Int64(original.count) && reading.progress.files == 0 && reading.progress.fileTotal == 1 &&
                    reading.fraction < 1, "Cold single-file reading progress overclaimed local publication")
                let outer = CloudDownloadPublication.folder(job, root: root.appendingPathComponent("plans"))
                let nested = PendingCloudDownload.folder(job.download, root: outer.appendingPathComponent("download"))
                let manifest = nested.appendingPathComponent("job.json"), payload = nested.appendingPathComponent("payload")
                let saved = try Data(contentsOf: manifest)
                let savedJob = try JSONDecoder().decode(PendingCloudDownload.Job.self, from: saved)
                try check(savedJob.content != nil && !fm.fileExists(atPath: outer.appendingPathComponent("publication.json").path) &&
                          !fm.fileExists(atPath: job.target.path), "Child died outside the exact verified-payload boundary")
                try check(try Data(contentsOf: payload) == original, "Child did not retain the verified bytes")
                if phase.hasPrefix("tampered:") {
                    let changed = Data(repeating: 91, count: original.count)
                    try changed.write(to: payload)
                    try queue.resume(id)
                    try await wait { queue.snapshot()[0].state == .failed }
                    try check(try queue.result(id) == nil && Data(contentsOf: payload) == changed,
                              "Tampered verified payload was overwritten or published")
                    try original.write(to: payload)
                    var substituted = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
                    substituted["account"] = "foreign-owned-test-account"
                    try JSONSerialization.data(withJSONObject: substituted).write(to: manifest)
                    try queue.resume(id)
                    try await wait { queue.snapshot()[0].state == .failed }
                    try check(try queue.result(id) == nil && backend.downloadRequests == 0 &&
                              !fm.fileExists(atPath: job.target.path),
                              "Foreign verified payload manifest is not authority to resume or re-download")
                    try saved.write(to: manifest)
                    print("PASS verified cloud payload rejects tampered local bytes and a substituted account manifest")
                }
            }
            let priorRequests = backend.downloadRequests
            try queue.resume(id); try await complete(queue, id: id)
            if hasNestedReceipt {
                let verificationReads = legacy ? 1 : 0
                try check(backend.downloadRequests == priorRequests + verificationReads,
                    "Crash recovery re-downloaded the already verified cloud payload")
            }
            let counters = queue.snapshot()[0].progress
            let expectedFiles = tree ? 2 : 1
            try check(counters.bytes == Int64(original.count) && counters.total == Int64(original.count) && counters.files == expectedFiles && counters.fileTotal == expectedFiles,
                      "recovered download lost exact counters: " + phase)
            let restoredFile = tree ? job.target.appendingPathComponent("Grüße.txt") : job.target
            try check(try Data(contentsOf: restoredFile) == original, "crash recovery downloaded different bytes: " + phase)
            if tree {
                try check(try Data(contentsOf: job.target.appendingPathComponent("Empty.txt")).isEmpty,
                          "crash recovery lost the empty file: " + phase)
            }
            try check(fm.fileExists(atPath: source.path) != moving, "crash recovery source lifetime wrong")
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
            try await executor.commitCompleted(queue, id: id) { key, operations in _ = try history.acceptCloud(id: key, operations: operations) }
            try await executor.commitCompleted(queue, id: id) { key, operations in _ = try history.acceptCloud(id: key, operations: operations) }
            try check(try history.snapshot().history.count == 1, "recovered publication duplicated History")
            try await undo(queue, id: id, backend: backend)
            if replacing { try check(try Data(contentsOf: previousFile) == previous, "crash recovery lost prior local target") }
            else { try check(!fm.fileExists(atPath: job.target.path), "recovered copy Undo left destination") }
            if moving { try check(try Data(contentsOf: source) == original, "recovered move Undo lost source") }
            pass("actual owned child SIGKILL at " + phase + ": same paused job resumes, exact publication, one History record and Undo; " + root.path)
        }
        for scenario in ["stale-kernel-identity", "legacy-stale-identity", "missing-anchor", "changed-anchor", "anchor-symlink", "anchor-hardlink", "wrong-volume", "replaced-directory"] {
            let root = try area("destination-anchor"), backend = try Backend(root.appendingPathComponent("remote"))
            let target = root.appendingPathComponent("target"), source = backend.root.appendingPathComponent("Anchor.txt")
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let original = Data("owned destination anchor fixture".utf8); try original.write(to: source)
            let client = backend.client(), item = try await client.children(of: nil)[0]
            let legacy = scenario == "legacy-stale-identity"
            let prepared = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
                source: "Synthetic:/Anchor.txt", root: root.appendingPathComponent("plans"), useExclusivePublication: !legacy)
            var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(prepared)) as! [String: Any]
            var download = object["download"] as! [String: Any]
            if scenario == "stale-kernel-identity" || legacy {
                download["device"] = (download["device"] as! NSNumber).uint64Value &+ 1000
                download["inode"] = (download["inode"] as! NSNumber).uint64Value &+ 1000
            }
            if scenario == "wrong-volume" {
                var anchor = download["targetAnchor"] as! [String: Any]
                anchor["volume"] = "smb://different-owned-fixture/other-share"
                download["targetAnchor"] = anchor
            }
            object["download"] = download
            let bytes = try JSONSerialization.data(withJSONObject: object)
            let job = try JSONDecoder().decode(CloudDownloadPublication.Job.self, from: bytes)
            let plan = CloudDownloadPublication.folder(job, root: root.appendingPathComponent("plans")).appendingPathComponent("plan.json")
            try JSONEncoder().encode(job).write(to: plan, options: .atomic); chmod(plan.path, 0o600)
            if scenario == "stale-kernel-identity" || legacy || scenario == "wrong-volume" {
                let nested = PendingCloudDownload.folder(job.download, root: plan.deletingLastPathComponent().appendingPathComponent("download"))
                let manifest = nested.appendingPathComponent("job.json")
                try JSONEncoder().encode(job.download).write(to: manifest, options: .atomic)
                chmod(manifest.path, 0o600)
            }
            let marker = target.appendingPathComponent(".OpenCommander-CloudTarget-" + job.download.id.uuidString)
            if scenario == "missing-anchor" { try fm.removeItem(at: marker) }
            if scenario == "changed-anchor" { try Data("different marker".utf8).write(to: marker) }
            if scenario == "anchor-symlink" {
                let held = root.appendingPathComponent("held-marker")
                try fm.moveItem(at: marker, to: held)
                try fm.createSymbolicLink(at: marker, withDestinationURL: held)
            }
            if scenario == "anchor-hardlink" { try fm.linkItem(at: marker, to: root.appendingPathComponent("held-marker")) }
            if scenario == "replaced-directory" {
                try fm.moveItem(at: target, to: root.appendingPathComponent("original-target"))
                try fm.createDirectory(at: target, withIntermediateDirectories: false)
            }
            let (queue, executor, id) = try await enqueue(job, backend: backend, root: root, checkpoint: { event in
                guard scenario == "stale-kernel-identity", event == "stage-saved" else { return }
                // Simulate a journal's old mount device number as well as the
                // old Pending directory numbers, without changing any intent.
                do {
                    let stateURL = root.appendingPathComponent("plans/" + job.id.uuidString + "/publication.json")
                    let state = try JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as! [String: Any]
                    let stage = URL(fileURLWithPath: state["staging"] as! String)
                    let journalURL = stage.appendingPathComponent("exclusive.json")
                    var value = try JSONSerialization.jsonObject(with: Data(contentsOf: journalURL)) as! [String: Any]
                    value["device"] = (value["device"] as! NSNumber).int32Value &+ 1000
                    try JSONSerialization.data(withJSONObject: value).write(to: journalURL, options: .atomic); chmod(journalURL.path, 0o600)
                } catch { fatalError("owned stale-device fixture failed: \(error)") }
            })
            if scenario == "stale-kernel-identity" {
                try await complete(queue, id: id)
                try check(try Data(contentsOf: job.target) == original, "valid anchor failed stale-device publication")
                let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
                try await executor.commitCompleted(queue, id: id) { key, operations in _ = try history.acceptCloud(id: key, operations: operations) }
                try check(!fm.fileExists(atPath: marker.path), "acknowledged anchor was not removed")
                try PendingCloudDownload.finish(job.download, root: root.appendingPathComponent("plans/" + job.id.uuidString + "/download"))
                guard case .copy(let files) = try history.snapshot().history[0], let record = files.first else { throw DownloadFailure(text: "anchored History receipt absent") }
                var saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
                saved["snapshot"] = Data(repeating: 0, count: 32).base64EncodedString()
                let reopened = try JSONDecoder().decode(FileUndoRecord.self, from: JSONSerialization.data(withJSONObject: saved))
                try reopened.verifyUnchangedDestination(); try reopened.undo(move: false)
                try check(!fm.fileExists(atPath: job.target.path), "exclusive ownership did not permit Undo with stale inode snapshot")
            } else {
                try await wait { queue.snapshot()[0].state == .failed }
                try check(try queue.result(id) == nil && !fm.fileExists(atPath: job.target.path), "invalid destination anchor published or invented success")
                if scenario == "replaced-directory" {
                    try check(try fm.contentsOfDirectory(atPath: target.path).isEmpty, "replacement directory was modified")
                }
            }
            try check(try Data(contentsOf: source) == original, "destination identity case changed cloud source")
            pass("destination identity " + scenario + ": proved remount equivalence or refused safely; own simulated kernel metadata, no actual remount; " + root.path)
        }
        do {
            let root = try area("anchor-prepare-failure"), backend = try Backend(root.appendingPathComponent("remote"))
            let target = root.appendingPathComponent("target"), blockedRoot = root.appendingPathComponent("blocked-journal-root")
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let bytes = Data("owned prepare failure sentinel".utf8), source = backend.root.appendingPathComponent("Failure.txt")
            try bytes.write(to: source)
            var sawCreatedAnchor = false
            let client = backend.client(), item = try await client.children(of: nil)[0]
            do {
                _ = try await PendingCloudDownload.prepare(item, client: client, destination: target, root: blockedRoot, usePersistentDestination: true, afterTargetAnchor: {
                    sawCreatedAnchor = try fm.contentsOfDirectory(atPath: target.path).contains { $0.hasPrefix(".OpenCommander-CloudTarget-") }
                    try bytes.write(to: blockedRoot)
                })
                throw DownloadFailure(text: "failed journal admission returned success")
            } catch let failure as DownloadFailure { throw failure }
            catch { }
            try check(sawCreatedAnchor, "fixture did not reach real anchor creation")
            try check(try fm.contentsOfDirectory(atPath: target.path).isEmpty, "failed preparation leaked its newly created anchor")
            try check(try Data(contentsOf: blockedRoot) == bytes, "failed preparation removed pre-existing blocker")
            try check(try Data(contentsOf: source) == bytes, "failed preparation changed cloud source")
            pass("failed private checkpoint admission removes only the new destination anchor; pre-existing blocker/source preserved; " + root.path)
        }
        for scenario in ["target-attributes", "backup-attributes", "ownership-marker", "journal-plan"] {
            let root = try area("exclusive-tamper"), backend = try Backend(root.appendingPathComponent("remote"))
            let target = root.appendingPathComponent("target"), source = backend.root.appendingPathComponent("Proof.txt")
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let original = Data("exclusive synthetic source".utf8), previous = Data("previous synthetic local file".utf8)
            try original.write(to: source); try previous.write(to: target.appendingPathComponent("Proof.txt"))
            let client = backend.client(), item = try await client.children(of: nil)[0]
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target, replace: true,
                source: "Synthetic:/Proof.txt", root: root.appendingPathComponent("plans"), useExclusivePublication: true)
            let (queue, executor, id) = try await enqueue(job, backend: backend, root: root)
            try await complete(queue, id: id)
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
            try await executor.commitCompleted(queue, id: id) { key, operations in _ = try history.acceptCloud(id: key, operations: operations) }
            guard case .copy(let files) = try history.snapshot().history[0], let record = files.first, let backup = record.replacedBackup else { throw DownloadFailure(text: "exclusive durable Undo absent") }
            let stage = backup.deletingLastPathComponent(), journalURL = stage.appendingPathComponent("exclusive.json")
            let journal = try Data(contentsOf: journalURL)
            let changed = scenario == "backup-attributes" ? backup : job.target
            let attr = scenario == "ownership-marker" ? "com.opencommander.exclusive-copy" : "com.opencommander.fixture-attribute"
            if scenario == "journal-plan" {
                var object = try JSONSerialization.jsonObject(with: journal) as! [String: Any]
                object["source"] = (object["source"] as! String) + ".tampered"
                try JSONSerialization.data(withJSONObject: object).write(to: journalURL, options: .atomic); chmod(journalURL.path, 0o600)
            } else if scenario == "ownership-marker" {
                try check(removexattr(changed.path, attr, 0) == 0, "could not remove own marker")
            } else {
                let bytes = Data("external synthetic metadata edit".utf8)
                try check(bytes.withUnsafeBytes { setxattr(changed.path, attr, $0.baseAddress, $0.count, 0, 0) } == 0, "could not edit own test attribute")
            }
            do { try record.undo(move: false); throw DownloadFailure(text: "NAS Undo accepted " + scenario) }
            catch let error as DownloadFailure { throw error }
            catch { }
            try check(try Data(contentsOf: job.target) == original, "refused Undo changed visible target")
            try check(try Data(contentsOf: backup) == previous, "refused Undo changed recovery backup")
            if scenario == "journal-plan" {
                try journal.write(to: journalURL, options: .atomic); chmod(journalURL.path, 0o600)
            } else if scenario == "ownership-marker" {
                let token = Data(try NASExclusiveCopy.inspect(stage).id.utf8)
                try check(token.withUnsafeBytes { setxattr(changed.path, attr, $0.baseAddress, $0.count, 0, 0) } == 0, "could not restore own marker")
            } else { try check(removexattr(changed.path, attr, 0) == 0, "could not restore own attribute baseline") }
            try record.undo(move: false)
            try check(try Data(contentsOf: job.target) == previous, "restored proof did not permit exact Undo")
            try check(try Data(contentsOf: source) == original, "metadata Undo test changed cloud source")
            pass("persisted exclusive History Undo refuses " + scenario + " without touching destination/backup; restoring owned baseline permits Undo; " + root.path)
        }
        for scenario in ["receipt-stage-changed", "published-target-changed", "remote-source-changed"] {
            let root = try area("kill"), backend = try Backend(root.appendingPathComponent("remote"))
            let target = root.appendingPathComponent("target"); try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let original = Data(repeating: 81, count: 4 * 1024 * 1024), old = Data("unchanged previous local version".utf8)
            let source = backend.root.appendingPathComponent("Guarded.txt"); try original.write(to: source)
            let sourceChange = scenario == "remote-source-changed"
            if sourceChange { try old.write(to: target.appendingPathComponent("Guarded.txt")) }
            let client = backend.client(), item = try await client.children(of: nil).first { $0.name == "Guarded.txt" }!
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target, replace: sourceChange,
                source: "Synthetic:/Guarded.txt", root: root.appendingPathComponent("plans"))
            try JSONEncoder().encode(backend.profile).write(to: root.appendingPathComponent("backend.json"))
            try JSONEncoder().encode(job.id).write(to: root.appendingPathComponent("job-id.json"))
            let phase = sourceChange ? "copy-progress" : "copy-receipt-saved"
            let child = Process(); child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]); child.arguments = ["--download-child", root.path, phase]
            try child.run()
            for _ in 0..<600 { if !child.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
            if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit(); throw DownloadFailure(text: "guard child timed out") }
            child.waitUntilExit()
            try check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "guard child was not actually killed")
            try check(try String(contentsOf: root.appendingPathComponent("kill-marker.txt"), encoding: .utf8) == phase, "guard kill point absent")
            let copyReceipt = CloudDownloadPublication.folder(job, root: root.appendingPathComponent("plans")).appendingPathComponent("copy-receipt.json")
            var savedReceipt: Data?
            let changed = Data("external changed data must survive".utf8)
            if scenario == "receipt-stage-changed" {
                savedReceipt = try Data(contentsOf: copyReceipt)
                var json = try JSONSerialization.jsonObject(with: savedReceipt!) as! [String: Any]
                json["staging"] = root.appendingPathComponent("not-the-owned-stage").path
                try JSONSerialization.data(withJSONObject: json).write(to: copyReceipt)
                chmod(copyReceipt.path, 0o600)
            } else if sourceChange { try changed.write(to: source) }
            else { try changed.write(to: job.target) }
            let executor = adapter(backend, root: root), queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"), validateBindings: executor.validateBindings, execute: executor.execute)
            let id = queue.snapshot()[0].id; try queue.resume(id)
            try await wait { queue.snapshot()[0].state == .failed }
            try check(try queue.result(id) == nil, "changed recovery invented verified completion")
            if sourceChange {
                try check(try Data(contentsOf: source) == changed, "changed source was removed/overwritten")
                try check(try Data(contentsOf: job.target) == old, "source refusal damaged previous local target")
            } else {
                try check(try Data(contentsOf: source) == original, "refusal changed cloud source")
                try check(try Data(contentsOf: job.target) == (savedReceipt == nil ? changed : original), "refusal changed visible destination")
            }
            if let saved = savedReceipt {
                try saved.write(to: copyReceipt); chmod(copyReceipt.path, 0o600)
                try queue.resume(id); try await complete(queue, id: id)
                try check(try Data(contentsOf: job.target) == original, "restored owned receipt did not resume same target")
            }
            pass("after actual kill " + scenario + " blocks unsafe resume, preserves source/target and does not invent success; " + root.path)
        }
        print("PASS CLOUD_DOWNLOAD_TOTAL \(count); synthetic transport and own files only; no real account or device touched")
    }
    static func cancelPublishedCopies() async throws {
        let fm = FileManager.default
        let scenarios = [
            (point: "local-published", exclusive: false, change: false, move: false),
            (point: "published-before-engine-receipt", exclusive: false, change: false, move: false),
            (point: "local-published", exclusive: true, change: false, move: false),
            (point: "local-published", exclusive: false, change: true, move: false),
            (point: "local-published", exclusive: false, change: false, move: true),
            (point: "before-source-retention", exclusive: false, change: false, move: true),
            (point: "source-retained", exclusive: false, change: false, move: true),
            (point: "source-retained", exclusive: true, change: false, move: true),
            (point: "source-retained", exclusive: false, change: true, move: true)
        ]
        for caseInfo in scenarios {
            let root = try area("kill")
            let backend = try Backend(root.appendingPathComponent("remote"))
            let target = root.appendingPathComponent("target")
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let expected = Data("original online departure bytes".utf8)
            let previous = Data("original local replacement".utf8)
            let foreign = Data("independent later local edit".utf8)
            let source = backend.root.appendingPathComponent("Cancel.txt")
            let marker = target.appendingPathComponent("Keep.txt")
            try expected.write(to: source, options: .withoutOverwriting)
            try previous.write(to: target.appendingPathComponent("Cancel.txt"), options: .withoutOverwriting)
            try foreign.write(to: marker, options: .withoutOverwriting)
            let client = backend.client()
            guard let item = try await client.children(of: nil).first(where: { $0.name == "Cancel.txt" }) else {
                throw DownloadFailure(text: "missing isolated source")
            }
            let plans = root.appendingPathComponent("plans")
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target, replace: true,
                move: caseInfo.move, source: "Synthetic:/Cancel.txt", root: plans, useExclusivePublication: caseInfo.exclusive)
            try JSONEncoder().encode(backend.profile).write(to: root.appendingPathComponent("backend.json"))
            try JSONEncoder().encode(job.id).write(to: root.appendingPathComponent("job-id.json"))
            let phase = caseInfo.exclusive ? "exclusive:" + caseInfo.point : caseInfo.point
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["--download-child", root.path, phase]
            try child.run()
            try await wait { !child.isRunning }
            child.waitUntilExit()
            try check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "test child did not stop by SIGKILL")
            let retained = caseInfo.point == "source-retained"
            let online: URL
            if retained {
                guard let saved = try fm.contentsOfDirectory(at: backend.root, includingPropertiesForKeys: nil)
                    .first(where: { $0.lastPathComponent.hasPrefix(".OpenCommander-Moved-") }) else {
                    throw DownloadFailure(text: "test did not reach source retention")
                }
                online = saved
            } else {
                online = source
            }
            try check(try Data(contentsOf: job.target) == expected && Data(contentsOf: online) == expected &&
                      fm.fileExists(atPath: source.path) != retained, "test reached the wrong move boundary")
            if caseInfo.change { try foreign.write(to: job.target) }
            let executor = adapter(backend, root: root)
            let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"),
                reconcileCancellation: executor.reconcileCancellation, validateBindings: executor.validateBindings, execute: executor.execute)
            guard let paused = queue.snapshot().first, paused.state == .paused else { throw DownloadFailure(text: "missing original paused job") }
            try queue.control(paused.id, .cancel)
            try await wait { [.completed, .failed, .cancelled].contains(queue.snapshot()[0].state) }
            let result = queue.snapshot()[0]
            try check(result.id == paused.id && result.request.checkpoint == job.id, "Cancel substituted another download job")
            try check(backend.mutations.isEmpty && Data(contentsOf: online) == expected &&
                      fm.fileExists(atPath: source.path) != retained, "Cancel changed the online source")
            if caseInfo.change {
                try check(result.state == .failed && result.cancellationRecoveryRequired == true &&
                          queue.result(paused.id) == nil && Data(contentsOf: job.target) == foreign,
                          "Cancel accepted an edited destination or discarded its recovery proof")
                print("PASS stopped download Cancel preserves a changed destination and its recovery checkpoint")
                continue
            }
            try check(result.state == .completed, "Verified publication lost during Cancel after \(phase): \(result.state.rawValue) \(result.failure?.message ?? "")")
            try check(result.progress.externalSynchronizationUnverified != true, "Local publication acquired an external sync warning")
            let history = try CommanderHistoryStore(directory: root.appendingPathComponent("history"))
            for _ in 0..<2 {
                try await executor.commitCompleted(queue, id: paused.id) { id, records in
                    _ = try history.acceptCloud(id: id, operations: records)
                }
            }
            let records = try history.snapshot().history
            try check(records.count == 1 && queue.snapshot()[0].historyCommitted == true,
                      "Offline Cancel failed to preserve one verified copy record")
            switch records[0] {
            case .cloud(let record) where retained:
                guard let payload = record.undo, record.actionKey == "move" else {
                    throw DownloadFailure(text: "Cancelled committed move lost its two-sided Undo")
                }
                _ = try await PersistentOnlineUndo.undo(payload, client: backend.client())
            case .copy(let files) where !retained && files.count == 1:
                try files[0].undo(move: false)
            default:
                throw DownloadFailure(text: "Cancel recorded the wrong committed outcome")
            }
            try check(try Data(contentsOf: job.target) == previous && Data(contentsOf: marker) == foreign && Data(contentsOf: source) == expected,
                      "Cancel recovery did not restore original target or preserve neighbours")
            print("PASS stopped download Cancel reconciles the committed \(retained ? "move" : "copy") and Undo (\(phase), move=\(caseInfo.move))")
        }
    }
    static func cancelExclusivePartialCopies(onSMB: Bool = false) async throws {
        let fm = FileManager.default
        let share = URL(fileURLWithPath: "/Volumes/Public", isDirectory: true)
        try check(!onSMB || NASExclusiveCopy.isSMB(share), "isolated SMB target unavailable")
        let scenarios: [(replace: Bool, foreign: Bool)] = onSMB ? [(false, false), (true, false)] :
            [(false, false), (true, false), (false, true)]
        for scenario in scenarios {
            let root = try area("kill")
            let backend = try Backend(root.appendingPathComponent("remote"))
            let target = onSMB
                ? share.appendingPathComponent("OpenCommander-LiveQA-PartialCancel-" + UUID().uuidString, isDirectory: true)
                : root.appendingPathComponent("target", isDirectory: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let expected = Data(repeating: 0x63, count: 4 * 1024 * 1024)
            let prior = Data("previous replacement file".utf8)
            let unrelated = Data("unrelated test data".utf8)
            let source = backend.root.appendingPathComponent("Pending.bin")
            let output = target.appendingPathComponent(source.lastPathComponent)
            let marker = target.appendingPathComponent("Sentinel.txt")
            try expected.write(to: source, options: .withoutOverwriting)
            try unrelated.write(to: marker, options: .withoutOverwriting)
            if scenario.replace { try prior.write(to: output, options: .withoutOverwriting) }
            let client = backend.client()
            guard let item = try await client.children(of: nil).first(where: { $0.name == source.lastPathComponent }) else {
                throw DownloadFailure(text: "isolated source missing")
            }
            let plans = root.appendingPathComponent("plans")
            let job = try await CloudDownloadPublication.prepare(item, client: client, destination: target,
                replace: scenario.replace, source: "Synthetic:/Pending.bin", root: plans, useExclusivePublication: true)
            try JSONEncoder().encode(backend.profile).write(to: root.appendingPathComponent("backend.json"))
            try JSONEncoder().encode(job.id).write(to: root.appendingPathComponent("job-id.json"))
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["--download-child", root.path, "exclusive:copy-progress"]
            try child.run()
            try await wait { !child.isRunning }
            child.waitUntilExit()
            try check(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL,
                "child did not stop during an exclusive copy")
            let partial = try Data(contentsOf: output)
            try check(!partial.isEmpty && partial.count < expected.count && expected.starts(with: partial),
                "fixture did not capture the owned visible prefix")
            if scenario.foreign { try unrelated.write(to: output, options: .atomic) }
            let executor = adapter(backend, root: root)
            let queue = try CloudTransferQueue(directory: root.appendingPathComponent("queue"),
                reconcileCancellation: executor.reconcileCancellation, validateBindings: executor.validateBindings, execute: executor.execute)
            guard let paused = queue.snapshot().first, paused.state == .paused else {
                throw DownloadFailure(text: "original job did not reopen")
            }
            try queue.control(paused.id, .cancel)
            try await wait { [.completed, .failed, .cancelled].contains(queue.snapshot()[0].state) }
            let result = queue.snapshot()[0]
            try check(result.id == paused.id && queue.result(paused.id) == nil && backend.mutations.isEmpty &&
                Data(contentsOf: source) == expected && Data(contentsOf: marker) == unrelated,
                "Cancel changed the source, neighbour or completion receipt")
            if scenario.foreign {
                try check(result.state == .failed && result.cancellationRecoveryRequired == true &&
                    Data(contentsOf: output) == unrelated, "Cancel removed a foreign destination")
            } else {
                try check(result.state == .cancelled && result.cancellationRecoveryRequired != true,
                    "Cancel left the owned partial unresolved: \(result.state.rawValue) \(result.failure?.providerKey ?? "")")
                if scenario.replace {
                    try check(try Data(contentsOf: output) == prior, "Cancel did not restore the earlier target")
                } else {
                    try check(!fm.fileExists(atPath: output.path), "Cancel left the owned public partial visible")
                }
            }
            print("PASS cold exclusive Cancel reconciles partial copy (SMB=\(onSMB), replace=\(scenario.replace), foreign=\(scenario.foreign))")
        }
    }

    static func child(_ root: URL, phase: String) async throws {
        guard root.path.hasPrefix("/private/tmp/OpenCommander-CloudDownload-kill-"),
              UUID(uuidString: String(root.lastPathComponent.dropFirst("OpenCommander-CloudDownload-kill-".count))) != nil else { throw DownloadFailure(text: "invalid owned download child root") }
        let profile = try JSONDecoder().decode(CloudConnection.self, from: Data(contentsOf: root.appendingPathComponent("backend.json")))
        let backend = try Backend(root.appendingPathComponent("remote"), profile: profile)
        let id = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: root.appendingPathComponent("job-id.json")))
        guard let job = try CloudDownloadPublication.load(id, root: root.appendingPathComponent("plans")) else { throw DownloadFailure(text: "owned child checkpoint absent") }
        let stop: @Sendable () -> Never = {
            try? Data(phase.utf8).write(to: root.appendingPathComponent("kill-marker.txt"), options: .atomic)
            guard Darwin.kill(getpid(), SIGKILL) == 0 else { _exit(98) }
            while true { _ = Darwin.pause() }
        }
        if phase == "reading-second-file" {
            backend.listInNameOrder = true
            backend.afterDownload = { path in
                if path == "Folder/zz-second.txt" { stop() }
            }
        }
        let (queue, _, _) = try await enqueue(job, backend: backend, root: root, checkpoint: { event in
            if event == phase.split(separator: ":").last.map(String.init) {
                stop()
            }
        })
        while true {
            if queue.snapshot().first?.state == .failed { throw DownloadFailure(text: "child failed before requested boundary") }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}
