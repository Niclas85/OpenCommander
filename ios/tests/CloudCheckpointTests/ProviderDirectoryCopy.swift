import Foundation
import Darwin

/// Linux transfer-queue parity for a whole directory between known providers.
/// Exercises the application queue against controlled known-provider transports.
@MainActor enum ProviderDirectoryCopyQA {
    static func run() async throws {
        for mode in ["copy", "pause-reopen", "frozen-source-changed", "frozen-source-removed", "lost-publication-reply", "foreign-child-undo", "process-kill", "pause-upload", "mid-verification-child-swap", "cancel-final-publication", "cancel-final-target-substituted", "cancel-final-source-account-changed", "completed-proof-process-kill"] {
            try await scenario(mode)
        }
        try await resumeFolderBasedStaging()
        try await resumeFolderBasedStaging(migratingAbandonedRoot: true)
        try await resumeLegacySubdirectory(leafLayout: 3, loseMoveReply: true)
        try await resumeLegacySubdirectory(leafLayout: 2)
        try await scenario("lost-root-mkdir-reply")
        try await scenario("lost-child-mkdir-reply")
        try await scenario("lost-root-hidden-mkdir-reply")
        try await scenario("lost-child-hidden-mkdir-reply")
        try await scenario("lost-child-rename-reply")
    }
    private static func resumeLegacySubdirectory(leafLayout: Int, loseMoveReply: Bool = false) async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-ProviderDirectoryCopy-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let target = try Backend(root.appendingPathComponent("Target"), kind: "drive")
        let input = root.appendingPathComponent("LegacyNested")
        try fm.createDirectory(at: input.appendingPathComponent("Nested"), withIntermediateDirectories: true)
        let finishedBytes = Data("Already verified before the interruption.".utf8)
        try finishedBytes.write(to: input.appendingPathComponent("A.txt"))
        try Data("Complete in the resumed upload.".utf8).write(to: input.appendingPathComponent("Nested/Grüße.txt"))
        let client = target.client(), jobs = root.appendingPathComponent("Uploads")
        let job = try await PendingCloudUpload.prepare(input, source: input.path, client: client, parent: nil,
            account: client.accountIdentity(), providerTreePublication: true, root: jobs)
        let oldName = ".OpenCommander-Tree-" + job.id.uuidString
        try await client.createFolder(oldName, parent: nil)
        guard let stage = try await client.children(of: nil).first(where: { $0.name == oldName }),
              let stageID = try CommanderProviderObjectID.capture(stage, client: client) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let helperName = ".OpenCommander-Tree-Files-" + job.id.uuidString
        var helper: OneDriveItem?
        let helperMarker = target.root.appendingPathComponent(helperName).appendingPathComponent("Keep.txt")
        if leafLayout == 2 {
            try await client.createFolder(helperName, parent: nil)
            guard let folder = try await client.children(of: nil).first(where: { $0.name == helperName }) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            helper = folder
            try Data("Retained by the previous file staging format.".utf8).write(to: helperMarker)
        }
        let owner = leafLayout == 3 ? job.id : nil
        let leafPrefix = owner.map(CloudTreeUploadNames.leafPrefix) ?? "leaf-"
        let stagedLeaf = root.appendingPathComponent(leafPrefix + UUID().uuidString)
        try finishedBytes.write(to: stagedLeaf)
        let filesRoot = PendingCloudUpload.folder(job, root: jobs).appendingPathComponent("provider-tree-files")
        let childJob = try await PendingCloudUpload.prepare(stagedLeaf, source: job.source, client: client, parent: helper?.id,
            account: job.account, providerTreeOwner: owner, root: filesRoot)
        guard let completed = try await PendingCloudUpload.resume(childJob, client: client, root: filesRoot),
              let firstID = completed.current.providerID,
              let leaf = try await client.children(of: helper?.id).first(where: { $0.name == childJob.name }) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        try await client.publishOwnedUpload(leaf, parent: stage.id, name: "A.txt")
        // Seed the precise durable state from an older build. The accepted
        // file receipt and IDs are real, but the nested mkdir has no receipt.
        try await client.createFolder("Nested", parent: stage.id)
        let marker = target.root.appendingPathComponent(oldName).appendingPathComponent("Nested/Keep.txt")
        let markerBytes = Data("Independently added to the unacknowledged directory.".utf8)
        try markerBytes.write(to: marker)
        let storage = try await client.storageEntry("")
        var state: [String: Any] = ["version": 1, "job": job.id.uuidString, "endpoint": job.endpoint, "account": job.account,
            "name": job.name, "content": job.content, "parent": try JSONSerialization.jsonObject(with: JSONEncoder().encode(storage)),
            "ids": ["": stageID, "A.txt": firstID], "files": try JSONSerialization.jsonObject(with: JSONEncoder().encode(["A.txt": childJob])),
            "leafLayout": leafLayout]
        if let helper { state["fileStagingID"] = try CommanderProviderObjectID.capture(helper, client: client) }
        do {
            let store = try CommanderPrivateStore(PendingCloudUpload.folder(job, root: jobs))
            try store.write(try JSONSerialization.data(withJSONObject: state), name: "provider-tree-publication-v1.json", maximum: 32 * 1024 * 1024)
        }
        if loseMoveReply {
            var interrupted = false
            target.afterRename = {
                guard target.mutations.last?.hasPrefix("rename:" + oldName + "/A.txt->") == true else { return }
                target.afterRename = nil
                interrupted = true
                throw CloudConnection.failure("remote_network")
            }
            do {
                _ = try await PendingCloudUpload.resume(job, client: target.client(), root: jobs)
                throw CloudConnection.failure("cloud_undo_changed")
            } catch {
                try NativeTreeReplacementQA.require(interrupted, "Legacy recovery did not reach the committed file move")
            }
        }
        let uploadCount = target.mutations.filter { $0.hasPrefix("upload:") }.count
        let reopened = target.client()
        guard let undo = try await PendingCloudUpload.resume(job, client: reopened, root: jobs),
              let final = try await reopened.children(of: nil).first(where: { $0.name == job.name }),
              let finished = try await reopened.children(of: final.id).first(where: { $0.name == "A.txt" }) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        try CommanderProviderObjectID.verify(firstID, item: finished, client: reopened)
        let result = try await RemoteContent.snapshotAsync(target.root.appendingPathComponent(job.name))
        let expectedRetained = helper == nil ? ["/" + oldName] : ["/" + oldName, "/" + helperName].sorted()
        try NativeTreeReplacementQA.require(result == job.content && undo.retainedUploadPaths == expectedRetained &&
            target.mutations.filter { $0.hasPrefix("upload:") }.count == uploadCount + 1 &&
            (try Data(contentsOf: marker)) == markerBytes, "Legacy recovery repeated a verified upload or changed the abandoned child")
        _ = try await PersistentOnlineUndo.undo(undo, client: target.client())
        try NativeTreeReplacementQA.require((try Data(contentsOf: marker)) == markerBytes &&
            !fm.fileExists(atPath: target.root.appendingPathComponent(job.name).path), "Undo changed the retained legacy directory")
        if helper != nil {
            try NativeTreeReplacementQA.require((try Data(contentsOf: helperMarker)) == Data("Retained by the previous file staging format.".utf8),
                "Undo modified an unacknowledged file in the older staging folder")
        }
        print("PASS legacy child recovery for leaf layout \(leafLayout): verified old file ID reused without upload and unacknowledged contents retained; own fixture \(root.path)")
    }
    private static func resumeFolderBasedStaging(migratingAbandonedRoot: Bool = false) async throws {
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-ProviderDirectoryCopy-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let target = try Backend(root.appendingPathComponent("Target"), kind: "drive")
        let input = root.appendingPathComponent("Legacy")
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: false)
        try Data("checkpoint contents".utf8).write(to: input.appendingPathComponent("File.txt"))
        let client = target.client(), jobs = root.appendingPathComponent("Uploads")
        let job = try await PendingCloudUpload.prepare(input, source: input.path, client: client, parent: nil,
            account: client.accountIdentity(), providerTreePublication: true, root: jobs)
        let helperName = migratingAbandonedRoot ? ".OpenCommander-Tree-" + job.id.uuidString :
            ".OpenCommander-Tree-Files-" + job.id.uuidString
        try await client.createFolder(helperName, parent: nil)
        guard let helper = try await client.children(of: nil).first(where: { $0.name == helperName }),
              let id = try CommanderProviderObjectID.capture(helper, client: client) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let unknown = target.root.appendingPathComponent(helperName).appendingPathComponent(".opencommander-" + UUID().uuidString)
        let unknownBytes = Data("unacknowledged legacy upload".utf8)
        try unknownBytes.write(to: unknown)
        let storage = try await client.storageEntry("")
        var state: [String: Any] = ["version": 1, "job": job.id.uuidString, "endpoint": job.endpoint, "account": job.account,
            "name": job.name, "content": job.content, "parent": try JSONSerialization.jsonObject(with: JSONEncoder().encode(storage)),
            "ids": [String: String](), "files": [String: String](), "leafLayout": migratingAbandonedRoot ? 3 : 2]
        if !migratingAbandonedRoot {
            // Older journals acknowledged the tree root before creating the
            // separate leaf-staging folder.
            let rootName = ".OpenCommander-Tree-" + job.id.uuidString
            try await client.createFolder(rootName, parent: nil)
            guard let privateRoot = try await client.children(of: nil).first(where: { $0.name == rootName }),
                  let rootID = try CommanderProviderObjectID.capture(privateRoot, client: client) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            state["ids"] = ["": rootID]
            state["fileStagingID"] = id
        }
        do {
            let store = try CommanderPrivateStore(PendingCloudUpload.folder(job, root: jobs))
            try store.write(try JSONSerialization.data(withJSONObject: state), name: "provider-tree-publication-v1.json", maximum: 32 * 1024 * 1024)
        }
        guard let undo = try await PendingCloudUpload.resume(job, client: target.client(), root: jobs) else {
            throw CloudConnection.failure("cloud_undo_changed")
        }
        let published = target.root.appendingPathComponent("Legacy")
        let content = try await RemoteContent.snapshotAsync(published)
        try NativeTreeReplacementQA.require(content == job.content && undo.retainedUploadPaths == ["/" + helperName],
            "Earlier provider-directory checkpoint did not complete with its existing retained path")
        _ = try await PersistentOnlineUndo.undo(undo, client: target.client())
        let actual = try Data(contentsOf: unknown)
        try NativeTreeReplacementQA.require(actual == unknownBytes && !FileManager.default.fileExists(atPath: published.path),
            "Undo on the earlier layout modified the unacknowledged file")
        let earlierStage = migratingAbandonedRoot ? "Unacknowledged root" : "Folder-based leaf staging"
        print("PASS \(earlierStage) resumes on upgrade, reports the original directory and preserves unknown contents through Undo; own fixture \(root.path)")
    }
    private struct Context: Codable { let source: CloudConnection; let target: CloudConnection; var killAfterExecution: Bool? = nil }
    static func child(_ root: URL) async throws {
        guard root.deletingLastPathComponent().path == "/private/tmp", root.lastPathComponent.hasPrefix("OpenCommander-ProviderDirectoryCopy-") else { throw CloudConnection.failure("cloud_invalid") }
        let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff"))
        guard let data = try store.read("context.json", maximum: 32 * 1024) else { throw CloudConnection.failure("cloud_invalid") }
        let context = try JSONDecoder().decode(Context.self, from: data)
        let source = try Backend(root.appendingPathComponent("Source"), profile: context.source)
        let target = try Backend(root.appendingPathComponent("Target"), profile: context.target)
        let factory = CommanderTransferClientFactory(clouds: { [source.profile, target.profile] }, remotes: { [] }, nativeID: { "" },
            cloudBrowser: { $0.id == source.profile.id ? source.client() : target.client() })
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        target.afterRename = {
            if context.killAfterExecution != true, FileManager.default.fileExists(atPath: target.root.appendingPathComponent("Incoming").path) {
                try store.write(Data("final-publication-committed".utf8), name: "killed.json", maximum: 100)
                kill(getpid(), SIGKILL)
            }
        }
        let queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress, reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: { request, progress in
            let result = try await adapter.execute(request, progress: progress)
            if context.killAfterExecution == true {
                try store.write(Data("completed-proof-before-queue-receipt".utf8), name: "killed.json", maximum: 100)
                kill(getpid(), SIGKILL)
            }
            return result
        })
        guard let id = queue.snapshot().first?.id else { throw CloudConnection.failure("cloud_invalid") }
        try queue.resume(id)
        for _ in 0..<1200 {
            if [.failed, .completed].contains(queue.snapshot()[0].state) { throw CloudConnection.failure("cloud_undo_changed") }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw CloudConnection.failure("remote_network")
    }
    private static func scenario(_ mode: String) async throws {
        let fm = FileManager.default
        let processDeath = mode == "process-kill" || mode == "completed-proof-process-kill"
        let lateCancellation = mode.hasPrefix("cancel-final-")
        let lostMkdir = mode.hasSuffix("-mkdir-reply")
        let lostChildRename = mode == "lost-child-rename-reply"
        let root = URL(fileURLWithPath: "/private/tmp/OpenCommander-ProviderDirectoryCopy-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        print("PROVIDER_DIRECTORY_CASE \(mode) \(root.path)")
        let source = try Backend(root.appendingPathComponent("Source"), kind: "drive")
        let target = try Backend(root.appendingPathComponent("Target"), kind: "dropbox")
        let original = source.root.appendingPathComponent("Incoming")
        try fm.createDirectory(at: original.appendingPathComponent("Nested/Empty"), withIntermediateDirectories: true)
        try Data("queued provider directory Grüße".utf8).write(to: original.appendingPathComponent("Nested/Grüße.txt"))
        try Data("hidden".utf8).write(to: original.appendingPathComponent(".hidden"))
        let foreignArtifact = target.root.appendingPathComponent(
            CloudTreeUploadNames.temporaryPrefix(UUID()) + UUID().uuidString)
        let foreignArtifactBytes = Data("another job's unacknowledged payload".utf8)
        if mode == "pause-upload" { try foreignArtifactBytes.write(to: foreignArtifact) }
        let content = try await RemoteContent.snapshotAsync(original)
        let sourceClient = source.client(), targetClient = target.client()
        let item = try await sourceClient.children(of: nil).first { $0.name == "Incoming" }!
        var roots = CloudTransferCheckpoints.Roots(); roots.crossMoves = root.appendingPathComponent("Cross")
        let job: PendingCrossCloudMove.Job
        do {
            job = try await PendingCrossCloudMove.prepare(item, source: sourceClient, target: targetClient,
                parent: nil, name: item.name, sourceLocation: "OwnedSource:/Incoming", destinationLocation: "OwnedTarget:/Incoming",
                move: false, root: roots.crossMoves)
        } catch {
            let preserved = try await RemoteContent.snapshotAsync(original)
            try NativeTreeReplacementQA.require(preserved == content && source.mutations.isEmpty && target.mutations.isEmpty,
                "Rejected directory preparation changed source or target")
            print("PARITY_GAP known-provider directory copy cannot prepare its durable queue intent; source/target unchanged; own fixture \(root.path)")
            throw error
        }
        let factory = CommanderTransferClientFactory(clouds: { [source.profile, target.profile] }, remotes: { [] }, nativeID: { "" },
            cloudBrowser: { $0.id == source.profile.id ? source.client() : target.client() })
        try NativeTreeReplacementQA.require(CloudTransferCheckpoints.queueRecoveryEligible(.crossMove(job), roots: roots, client: factory.client),
            "PARITY_GAP provider directory copy is not recoverable through the app queue")
        let adapter = CloudTransferCheckpoints(roots: roots, client: factory.client, reservation: factory.storageReservations)
        var queue: CloudTransferQueue?
        var queuedID: UUID?
        var committedWrites: Int?
        let heldCommittedTree = root.appendingPathComponent("HeldCommittedTree")
        var abandonedDirectory: String?
        var lostDirectoryMove = false
        let unconfirmedBytes = Data("independent change in unacknowledged directory".utf8)
        if lostMkdir {
            let directoryNumber = mode.hasPrefix("lost-root-") ? 1 : 2
            target.afterMkdir = { path in
                if target.mutations.filter({ $0.hasPrefix("mkdir:") }).count == directoryNumber {
                    target.afterMkdir = nil
                    abandonedDirectory = path
                    let file = target.root.appendingPathComponent(path).appendingPathComponent("Do not touch.txt")
                    try unconfirmedBytes.write(to: file)
                    throw CloudConnection.failure("remote_network")
                }
            }
        }
        if lostChildRename {
            target.afterRename = {
                guard let mutation = target.mutations.last,
                      mutation.hasPrefix("rename:.OpenCommander-Tree-Directory-"), mutation.hasSuffix("/Nested") else { return }
                target.afterRename = nil
                lostDirectoryMove = true
                throw CloudConnection.failure("remote_network")
            }
        }
        let pausing = mode == "pause-reopen" || mode == "pause-upload" || mode.hasPrefix("frozen-source")
        if pausing { target.held = true; target.heldOperation = mode == "pause-upload" ? "upload" : "rename" }
        if mode == "lost-publication-reply" {
            target.afterRename = {
                if fm.fileExists(atPath: target.root.appendingPathComponent("Incoming").path) {
                    target.afterRename = nil; throw CloudConnection.failure("remote_network")
                }
            }
        }
        if lateCancellation {
            target.afterRename = {
                if fm.fileExists(atPath: target.root.appendingPathComponent("Incoming").path) {
                    target.afterRename = nil
                    guard let queuedID, let queue else { throw CloudConnection.failure("cloud_invalid") }
                    committedWrites = target.mutations.count
                    if mode == "cancel-final-target-substituted" {
                        let final = target.root.appendingPathComponent("Incoming")
                        try fm.moveItem(at: final, to: heldCommittedTree); try fm.copyItem(at: heldCommittedTree, to: final)
                    }
                    if mode == "cancel-final-source-account-changed" { source.account = "changed-account" }
                    try queue.control(queuedID, .cancel)
                }
            }
        }
        queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress, reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
        let id = try queue!.enqueue(await adapter.request(.crossMove(job)))
        queuedID = id
        if processDeath {
            try queue!.control(id, .pause)
            try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }
            queue = nil
            try NativeTreeReplacementQA.require(source.mutations.isEmpty && target.mutations.isEmpty, "Parent mutated provider before child test")
            do {
                let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff"))
                try store.write(JSONEncoder().encode(Context(source: source.profile, target: target.profile, killAfterExecution: mode == "completed-proof-process-kill" ? true : nil)), name: "context.json", maximum: 32 * 1024)
            }
            let process = Process(); process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            process.arguments = ["--provider-directory-child", root.path]; try process.run()
            for _ in 0..<1200 { if !process.isRunning { break }; try await Task.sleep(nanoseconds: 100_000_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit(); throw CloudConnection.failure("remote_network") }
            process.waitUntilExit()
            try NativeTreeReplacementQA.require(process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL, "Provider directory child missed real process-death boundary")
            do {
                let store = try CommanderPrivateStore(root.appendingPathComponent("Handoff"))
                let expected = mode == "completed-proof-process-kill" ? "completed-proof-before-queue-receipt" : "final-publication-committed"
                try NativeTreeReplacementQA.require(try store.read("killed.json", maximum: 100) == Data(expected.utf8), "Publication death marker missing")
            }
            let reads = source.listRequests + target.listRequests
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress, reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].state == .paused && source.listRequests + target.listRequests == reads,
                "Reopening after actual child death auto-started or contacted provider")
            try queue!.resume(id)
        }
        if pausing {
            try await NativeTreeReplacementQA.wait { !target.callbacks.isEmpty || queue!.snapshot()[0].state == .failed }
            try NativeTreeReplacementQA.require(!target.callbacks.isEmpty, "Provider directory failed before pause boundary")
            try queue!.control(id, .pause)
            try await NativeTreeReplacementQA.wait { queue!.snapshot()[0].state == .paused }
            target.held = false
            if mode == "frozen-source-changed" { try Data("new source version".utf8).write(to: original.appendingPathComponent("Nested/Grüße.txt")) }
            if mode == "frozen-source-removed" { try fm.removeItem(at: original) }
            queue = nil
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress, reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id && queue!.snapshot()[0].state == .paused, "Provider directory queue reopen lost original paused intent")
            try queue!.resume(id)
        }
        try await NativeTreeReplacementQA.wait { [.completed, .failed, .cancelled].contains(queue!.snapshot()[0].state) }
        if lostMkdir || lostChildRename {
            try NativeTreeReplacementQA.require((abandonedDirectory != nil || lostDirectoryMove) && queue!.snapshot()[0].state == .failed &&
                (try queue!.result(id)) == nil && !fm.fileExists(atPath: target.root.appendingPathComponent("Incoming").path),
                "Unacknowledged directory was incorrectly published")
            if mode.contains("-hidden-"), let previous = abandonedDirectory {
                // Model a provider listing that does not show the committed
                // directory until after a new mkdir is sent on retry.
                let original = target.root.appendingPathComponent(previous)
                let hidden = root.appendingPathComponent("NotVisibleYet")
                try fm.moveItem(at: original, to: hidden)
                target.afterMkdir = { path in
                    target.afterMkdir = nil
                    try NativeTreeReplacementQA.require(path != previous, "An unacknowledged name was reused after a stale listing")
                    try fm.moveItem(at: hidden, to: original)
                }
            }
            queue = nil
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress,
                reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].id == id, "Queue reopen lost the original directory upload")
            try queue!.resume(id)
            try await NativeTreeReplacementQA.wait { [.completed, .failed, .cancelled].contains(queue!.snapshot()[0].state) }
        }
        if mode == "lost-publication-reply" {
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed, "Lost publication reply did not reach durable failed boundary")
            let writes = target.mutations.count
            queue = nil
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress, reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try queue!.resume(id)
            try await NativeTreeReplacementQA.wait { [.completed, .failed, .cancelled].contains(queue!.snapshot()[0].state) }
            try NativeTreeReplacementQA.require(target.mutations.count == writes, "Publication reconciliation repeated provider writes")
        }
        if mode == "cancel-final-target-substituted" || mode == "cancel-final-source-account-changed" {
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .failed && queue!.snapshot()[0].cancellationRecoveryRequired == true && queue!.snapshot()[0].holdsReservation,
                "Unverifiable late copy cancellation discarded its capability/reservation")
            let preservedSource = try await RemoteContent.snapshotAsync(original)
            let preservedTarget = try await RemoteContent.snapshotAsync(target.root.appendingPathComponent("Incoming"))
            try NativeTreeReplacementQA.require(preservedSource == content && preservedTarget == content && target.mutations.count == committedWrites && source.mutations.isEmpty,
                "Failed copy cancellation changed provider data")
            var refusedForget = false, refusedCancel = false
            do { try queue!.forget(id) } catch { refusedForget = true }
            do { try queue!.control(id, .cancel) } catch { refusedCancel = true }
            try NativeTreeReplacementQA.require(refusedForget && refusedCancel, "Unresolved committed copy could be forgotten/cancelled again")
            queue = nil
            queue = try CloudTransferQueue(directory: root.appendingPathComponent("Queue"), recoverProgress: adapter.recoverProgress, reconcileCancellation: adapter.reconcileCancellation, validateBindings: adapter.validateBindings, execute: adapter.execute)
            try NativeTreeReplacementQA.require(queue!.snapshot()[0].cancellationRecoveryRequired == true && queue!.snapshot()[0].holdsReservation, "Reopen dropped unresolved copy ownership")
            if mode == "cancel-final-target-substituted" {
                let final = target.root.appendingPathComponent("Incoming")
                try fm.removeItem(at: final); try fm.moveItem(at: heldCommittedTree, to: final)
            } else { source.account = "synthetic-account" }
            try queue!.resume(id)
            try await NativeTreeReplacementQA.wait { [.completed, .failed].contains(queue!.snapshot()[0].state) }
        }
        if lateCancellation {
            try NativeTreeReplacementQA.require(target.mutations.count == committedWrites && source.mutations.isEmpty,
                "Late copy reconciliation or retry performed new provider writes")
        }
        if mode == "cancel-final-publication", queue!.snapshot()[0].state != .completed {
            let originalAfter = try await RemoteContent.snapshotAsync(original)
            let targetAfter = try await RemoteContent.snapshotAsync(target.root.appendingPathComponent("Incoming"))
            try NativeTreeReplacementQA.require(originalAfter == content && targetAfter == content, "Late cancellation lost source or committed copy")
            print("PARITY_GAP late cancel after final directory publication left committed copy without completed History receipt; state \(queue!.snapshot()[0].state); own fixture \(root.path)")
        }
        if processDeath { try NativeTreeReplacementQA.require(target.mutations.isEmpty, "Process recovery repeated provider writes") }
        try NativeTreeReplacementQA.require(queue!.snapshot()[0].state == .completed, "Provider directory queue copy failed: " + String(describing: queue!.snapshot()[0].failure))
        let sourceExpected = fm.fileExists(atPath: original.path) ? try await RemoteContent.snapshotAsync(original) : nil
        let targetAfter = try await RemoteContent.snapshotAsync(target.root.appendingPathComponent("Incoming"))
        try NativeTreeReplacementQA.require((mode.hasPrefix("frozen-source") || sourceExpected == content) && targetAfter == content, "Provider directory copy lost complete source/target tree")
        guard case .cloud(let record) = try queue!.result(id)?.operations.first, let undo = record.undo else { throw CloudConnection.failure("cloud_undo_unavailable") }
        if mode == "copy" || mode == "mid-verification-child-swap" {
            let checking = target.client(), item = try await checking.restoreReference(undo.current.id, path: undo.current.path)
            guard let proof = undo.current.providerDirectoryIdentity else { throw CloudConnection.failure("cloud_undo_changed") }
            let scopes = target.storageEntryRequests, reads = target.listRequests, writes = target.mutations.count
            let child = target.root.appendingPathComponent("Incoming/Nested/Grüße.txt"), held = root.appendingPathComponent("MidpointOwnChild")
            var swapped = false
            if mode == "mid-verification-child-swap" {
                // Root metadata first, then its first descendant list. Swap
                // after that listing was encoded, before the second ID walk.
                target.afterList = {
                    if target.listRequests == reads + 3 {
                        target.afterList = nil; swapped = true
                        try fm.moveItem(at: child, to: held); try fm.copyItem(at: held, to: child)
                    }
                }
            }
            var refused = false
            do { _ = try await CommanderProviderSourceIdentity.verify(proof, item: item, client: checking, originalVersion: true) } catch { refused = true }
            if mode == "copy" {
                try NativeTreeReplacementQA.require(!refused && target.storageEntryRequests - scopes == 2 && target.mutations.count == writes,
                    "Stable directory verification repeated ancestry resolution or changed provider")
            } else {
                target.afterList = nil
                try NativeTreeReplacementQA.require(swapped && refused && target.mutations.count == writes,
                    "Mid-verification child replacement acquired the earlier directory capability")
                try fm.removeItem(at: child); try fm.moveItem(at: held, to: child)
            }
        }
        var retainedArtifact: (URL, [String: String])?
        let entries = try fm.contentsOfDirectory(atPath: target.root.path)
        try NativeTreeReplacementQA.require(!entries.contains(where: { $0.hasPrefix(".OpenCommander-Tree-Files-") }),
            "Directory upload left a separate working directory at the target")
        if mode == "pause-upload" {
            guard let paths = undo.retainedUploadPaths, paths.count == 1 else { throw CloudConnection.failure("cloud_undo_changed") }
            let path = target.root.appendingPathComponent(String(paths[0].dropFirst()))
            let content = try await RemoteContent.snapshotAsync(path)
            try NativeTreeReplacementQA.require(content[""]?.hasPrefix("sha256:") == true,
                "The exact ambiguous upload file was lost or silently adopted")
            retainedArtifact = (path, content)
        } else {
            try NativeTreeReplacementQA.require(!entries.contains(where: { $0.hasPrefix(".OpenCommander-Tree-Upload-") || $0.hasPrefix(".OpenCommander-Tree-Leaf-") }),
                "An uninterrupted copy left a working file in the destination")
            let directoryArtifacts = entries.filter { $0.hasPrefix(".OpenCommander-Tree-Directory-") }
            try NativeTreeReplacementQA.require(directoryArtifacts == (abandonedDirectory.map { [$0] } ?? []),
                "The destination retained an unexpected staging directory")
        }
        try await adapter.commitCompleted(queue!, id: id) { _, _ in }
        if mode == "foreign-child-undo" {
            let child = target.root.appendingPathComponent("Incoming/Nested/Grüße.txt"), held = root.appendingPathComponent("OwnHeldChild")
            try fm.moveItem(at: child, to: held); try fm.copyItem(at: held, to: child)
            let writes = target.mutations.count
            var refused = false
            do { _ = try await PersistentOnlineUndo.undo(undo, client: target.client()) } catch { refused = true }
            try NativeTreeReplacementQA.require(refused && target.mutations.count == writes, "Same-byte foreign child acquired directory Undo authority")
            try fm.removeItem(at: child); try fm.moveItem(at: held, to: child)
        }
        _ = try await PersistentOnlineUndo.undo(undo, client: target.client())
        if let path = abandonedDirectory {
            let preserved = target.root.appendingPathComponent(path).appendingPathComponent("Do not touch.txt")
            try NativeTreeReplacementQA.require(undo.retainedUploadPaths == ["/" + path] &&
                (try Data(contentsOf: preserved)) == unconfirmedBytes,
                "Unacknowledged directory was changed or omitted from History")
        }
        if let (path, content) = retainedArtifact {
            let afterUndo = try await RemoteContent.snapshotAsync(path)
            let foreignBytes = try Data(contentsOf: foreignArtifact)
            try NativeTreeReplacementQA.require(afterUndo == content && foreignBytes == foreignArtifactBytes,
                "Directory Undo modified its unacknowledged upload or another job's artifact")
        }
        let preserved = fm.fileExists(atPath: original.path) ? try await RemoteContent.snapshotAsync(original) : nil
        try NativeTreeReplacementQA.require(preserved == sourceExpected && !fm.fileExists(atPath: target.root.appendingPathComponent("Incoming").path),
            "Provider directory copy Undo changed source or failed to retire target")
        print("PASS queued provider directory \(mode): complete hidden/Unicode/empty tree, application queue, History cleanup and destination-only Undo; own fixture \(root.path)")
    }
}
