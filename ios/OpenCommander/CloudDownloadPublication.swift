#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import CryptoKit
import Darwin

/// A cloud download is not complete while it exists only in private staging.
/// This outer intent journals the chosen local conflict decision and binds the
/// restartable download to the existing durable local publication engine.
@MainActor enum CloudDownloadPublication {
    struct Job: Codable {
        let id: UUID
        let created: Date
        let download: PendingCloudDownload.Job
        let name: String
        let replace: Bool
        let previous: Data?
        let source: String
        var exclusive: Bool? = nil
        var externalTarget: Bool? = nil
        var target: URL { URL(fileURLWithPath: download.directory, isDirectory: true).appendingPathComponent(name) }
    }
    private struct State: Codable {
        struct LegacyRemovable: Codable {
            let treeStage: String
            let previous: Data?
            var mountRoot: String? = nil
            var volume: String? = nil
        }
        let version: Int
        let plan: Data
        let content: [String: String]
        let sourceFingerprint: Data
        var staging: String?
        var exclusivePlan: Data?
        var legacyRemovable: LegacyRemovable?

        private enum CodingKeys: String, CodingKey {
            case version, plan, content, sourceFingerprint, staging, exclusivePlan
            case legacyRemovable = "legacyNTFS"
        }
        func usesExclusive(_ job: Job) -> Bool { job.exclusive == true || legacyRemovable != nil }
        func exclusivePrevious(_ job: Job) -> Data? {
            if let legacyRemovable { return legacyRemovable.previous }
            return job.previous
        }
    }
    private struct Receipt: Codable { let version: Int; let plan: Data; let staging: String; let record: FileUndoRecord }
    nonisolated static var directory: URL {
        PendingCloudDownload.directory.deletingLastPathComponent().appendingPathComponent("QueuedCloudDownloads", isDirectory: true)
    }
    static func folder(_ job: Job, root: URL) -> URL { root.appendingPathComponent(job.id.uuidString, isDirectory: true) }
    private static func proof(_ job: Job) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return Data(SHA256.hash(data: try encoder.encode(job)))
    }
    static func load(_ id: UUID, root: URL = directory) throws -> Job? {
        let container = root.appendingPathComponent(id.uuidString, isDirectory: true)
        guard FileManager.default.fileExists(atPath: container.path) else { return nil }
        let store = try CommanderPrivateStore(container)
        guard let bytes = try store.read("plan.json", maximum: 32 * 1024 * 1024) else { return nil }
        let job = try JSONDecoder().decode(Job.self, from: bytes)
        try validate(job); guard job.id == id else { throw CloudTransferQueue.Failure.invalid }; return job
    }
    /// A process can stop after preparing the publication but before the queue
    /// atomically admits it. Enumerate those intents locally; the browser still
    /// requires explicit Resume and fresh provider/local authority to admit.
    static func pending(root: URL = directory) throws -> [Job] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        _ = try CommanderPrivateStore(root)
        let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != "store.lock" }
        guard entries.count <= 1000 else { throw CloudTransferQueue.Failure.invalid }
        var result: [Job] = []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let id = UUID(uuidString: entry.lastPathComponent) else { throw CloudTransferQueue.Failure.invalid }
            // A stopped preparation may not yet have an outer plan. Preserve
            // that private staging directory without blocking complete plans.
            if let job = try load(id, root: root) { result.append(job) }
        }
        return result.sorted { $0.created < $1.created }
    }
    private static func validate(_ job: Job) throws {
        try job.download.validateICloudSource()
        guard OneDriveClient.validName(job.name), job.name.utf8.count <= 255,
              job.created.timeIntervalSinceReferenceDate.isFinite, !job.source.isEmpty, job.source.utf8.count <= 16384,
              !job.source.contains("\0"), job.download.content == nil,
              job.download.directory.hasPrefix("/"), !job.download.directory.split(separator: "/").contains(".."),
              job.previous == nil || job.replace,
              job.download.copyVersionFormat == nil ||
                (job.download.copyVersionFormat == 1 && job.download.move != true) else { throw CloudTransferQueue.Failure.invalid }
    }
    static func prepare(_ item: OneDriveItem, client: any CommanderOnlineClient, destination: URL,
                        name: String? = nil, replace: Bool = false, move: Bool = false,
                        source: String, root: URL = directory, useExclusivePublication: Bool = false,
                        targetBinding: FileDropDestination? = nil) async throws -> Job {
        let outputName = name ?? item.name
        guard OneDriveClient.validName(outputName), outputName.utf8.count <= 255 else { throw CloudTransferQueue.Failure.invalid }
        let (parent, binding, exclusive, previous, externalTarget) = try await cancellableInspection {
            guard let binding = targetBinding ?? FileDropDestination(destination), binding.isCurrent else {
                throw CommanderArchiveFailure.destinationChanged
            }
            guard destination.isFileURL, let resolved = realpath(destination.path, nil) else { throw CloudTransferQueue.Failure.invalid }
            defer { free(resolved) }
            let parent = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            let loopback = NASExclusiveCopy.isLoopbackNFS(parent)
            // The mount can acknowledge local publication before its provider
            // receives the payload. It cannot authorize retiring a cloud source.
            guard !move || !loopback else { throw CloudConnection.failure("cloud_move_target_sync_unverified") }
            let exclusive = NASExclusiveCopy.isSMB(parent) || loopback ||
                NASExclusiveCopy.isFSKitNTFS(parent) || NASExclusiveCopy.isExFAT(parent) || useExclusivePublication
            let target = parent.appendingPathComponent(outputName)
            let previous = SafeFileOperations.exists(target) ? try fingerprint(target, exclusive: exclusive) : nil
            guard binding.isCurrent, binding.matchesDirectory(parent) else { throw CommanderArchiveFailure.destinationChanged }
            return (parent, binding, exclusive, previous, SafeFileOperations.maySynchronizeExternally(target))
        }
        guard previous == nil || replace else { throw SafeFileOperations.conflict(parent.appendingPathComponent(outputName)) }
        try Task.checkCancellation()
        let id = UUID(), container = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let store = try CommanderPrivateStore(container)
        let providerCopy = CommanderProviderSourceIdentity.supported(client)
        let iCloudCopy = PendingCloudDownload.iCloudCopyClient(item, client: client, move: move) != nil
        let readOnlyCopy = !move && (client is OneDriveClient || providerCopy != nil || iCloudCopy) &&
            (item.isFolder || (item.size.map { $0 >= 0 } == true && providerCopy?.isGoogleNativeDocument(item) != true))
        let download = try await PendingCloudDownload.prepare(item, client: client, destination: parent,
            move: move, root: container.appendingPathComponent("download", isDirectory: true), usePersistentDestination: exclusive,
            readOnlyCopy: readOnlyCopy, targetBinding: binding)
        try Task.checkCancellation()
        var job = Job(id: id, created: Date(), download: download, name: outputName, replace: replace, previous: previous, source: source)
        if exclusive { job.exclusive = true }
        job.externalTarget = externalTarget
        try validate(job)
        try store.write(try JSONEncoder().encode(job), name: "plan.json", maximum: 32 * 1024 * 1024)
        return job
    }
    private nonisolated static func fingerprint(_ url: URL, exclusive: Bool) throws -> Data {
        try exclusive ? NASExclusiveCopy.rootFingerprint(url, checkCancellation: { try Task.checkCancellation() }) :
            DurableTreeTransfer.rootFingerprint(url, checkCancellation: { try Task.checkCancellation() })
    }
    private nonisolated static func cancellableInspection<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let worker = Task.detached { try operation() }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
    private nonisolated static func completed(_ job: Job, state: State, stage: URL) -> Bool {
        if state.usesExclusive(job) { return (try? NASExclusiveCopy.inspect(stage).state) == .completed }
        return (try? DurableTreeTransfer.inspect(stage).phase) == .completed
    }
    static func recoverReadingProgress(_ job: Job, root: URL) throws -> CloudTransferQueue.Progress? {
        let container = folder(job, root: root)
        // Once local publication has begun, its progress is a different
        // phase. A cached provider read must not replace that counter.
        guard !SafeFileOperations.exists(container.appendingPathComponent("publication.json")) else { return nil }
        return try PendingCloudDownload.recoverReadingProgress(job.download, root: container.appendingPathComponent("download"))
    }
    private nonisolated static func journalDirectory(for job: Job, root: URL) -> URL {
        // The download directory is deleted after publication. A journal
        // referenced by History needs to outlive it.
        root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-TransferJournals", isDirectory: true)
            .appendingPathComponent(job.id.uuidString, isDirectory: true)
    }
    @discardableResult
    private nonisolated static func validateExclusive(_ job: Job, stage: URL, state: State, payload: URL,
                                                      root: URL) throws -> NASExclusiveCopy.Journal {
        let journal = try NASExclusiveCopy.inspect(stage)
        let parent = stage.deletingLastPathComponent().path
        let targetParent = job.target.deletingLastPathComponent()
        let locallyStored = journal.privateExFATJournalParent == parent &&
            parent == journalDirectory(for: job, root: root).path
        guard parent == targetParent.path || locallyStored,
              journal.source == payload.path, journal.target == job.target.path, journal.move != true,
              (journal.previousProof != nil) == (job.previous != nil),
              state.exclusivePlan == (try NASExclusiveCopy.planFingerprint(stage)) else { throw CloudConnection.failure("cloud_undo_changed") }
        if let legacy = state.legacyRemovable {
            let oldStage = URL.nativeFileURL(legacy.treeStage)
            let old = try verifiedTreeStage(oldStage, job: job, state: state, payload: payload)
            guard job.exclusive != true, journal.id == job.id.uuidString,
                  let token = old.targetVolume, journal.targetVolume == token,
                  locallyStored ? NASExclusiveCopy.isExFAT(targetParent) : token.hasPrefix("ntfs:"),
                  journal.previousMetadataProof == legacy.previous,
                  (legacy.previous != nil) == (job.previous != nil) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
        }
        return journal
    }
    private nonisolated static func verifiedTreeStage(_ stage: URL, job: Job, state: State,
                                                      payload: URL) throws -> DurableTreeTransfer.Journal {
        let journal = try DurableTreeTransfer.inspect(stage)
        guard journal.source == payload.path, journal.destination == job.target.path, !journal.move,
              journal.replace == job.replace, journal.previousFingerprint == job.previous,
              journal.sourceFingerprint == state.sourceFingerprint else { throw CloudConnection.failure("cloud_undo_changed") }
        return journal
    }
    private nonisolated static func migratedVolume(_ job: Job, state: State, payload: URL, root: URL) throws -> String? {
        guard state.legacyRemovable != nil, let path = state.staging else { return nil }
        let parent = job.target.deletingLastPathComponent()
        guard NASExclusiveCopy.isExFAT(parent) || NASExclusiveCopy.isFSKitNTFS(parent) else {
            throw DurableFileCopy.Failure.targetVolumeChanged
        }
        return try validateExclusive(job, stage: URL.nativeFileURL(path), state: state, payload: payload, root: root).targetVolume
    }
    private nonisolated static func migratedMount(_ job: Job, state: State, payload: URL, root: URL) throws -> (root: String, volume: String) {
        let parent = job.target.deletingLastPathComponent()
        let roots = NASExclusiveCopy.localDriveMountRoots(at: parent)
        guard let mountRoot = roots.ntfs ?? roots.exFAT,
              let volume = try migratedVolume(job, state: state, payload: payload, root: root),
              try NASExclusiveCopy.volume(parent, matching: volume) == volume else {
            throw DurableFileCopy.Failure.targetVolumeChanged
        }
        return (mountRoot, volume)
    }
    private static func readState(_ store: CommanderPrivateStore, plan: Data) throws -> State? {
        guard let bytes = try store.read("publication.json", maximum: 32 * 1024 * 1024) else { return nil }
        let state = try JSONDecoder().decode(State.self, from: bytes)
        guard state.version == 1, state.plan == plan else { throw CloudConnection.failure("cloud_undo_changed") }
        return state
    }
    private static func checkTargetMount(_ job: Job, state: State?) async throws {
        let migration = state?.legacyRemovable
        try PendingCloudDownload.checkTargetMount(job.download, legacyRemovableRoot: migration?.mountRoot)
        guard let root = migration?.mountRoot, let volume = migration?.volume else { return }
        try await cancellableInspection {
            let url = URL.nativeFileURL(root, isDirectory: true)
            let mounts = NASExclusiveCopy.localDriveMountRoots(at: url)
            guard (mounts.ntfs ?? mounts.exFAT) == root,
                  (try? NASExclusiveCopy.volume(url, matching: volume)) == volume else {
                // A substitute volume does not settle pending cancellation.
                throw CloudConnection.failure("transfer_volume_reconnect")
            }
        }
    }
    static func checkTargetMount(_ job: Job, root: URL = directory) async throws {
        try PendingCloudDownload.checkTargetMount(job.download)
        guard job.download.targetAnchor == nil else { return }
        let container = folder(job, root: root)
        guard SafeFileOperations.exists(container.appendingPathComponent("publication.json")) else { return }
        let store = try CommanderPrivateStore(container)
        let state = try readState(store, plan: proof(job))
        try await checkTargetMount(job, state: state)
    }
    private final class Meter: @unchecked Sendable {
        private let lock = NSLock()
        private let copyPhase: CloudTransferQueue.Progress.Phase
        private var value = CloudTransferQueue.Progress(phase: .preparing)
        init(copyPhase: CloudTransferQueue.Progress.Phase) { self.copyPhase = copyPhase }
        func copy(_ done: Int64, _ total: Int64) { lock.lock(); value.bytes = done; value.total = total; lock.unlock() }
        func files(_ done: Int, _ total: Int) {
            lock.lock(); defer { lock.unlock() }
            value.files = done
            value.fileTotal = total
        }
        func phase(_ input: DurableFileCopy.Activity) {
            lock.lock(); defer { lock.unlock() }
            switch input.phase {
            case .planning:
                value.phase = .preparing
                value.destinationWork = nil
            case .copying:
                value.phase = copyPhase
                value.destinationWork = .init(phase: .writing)
            case .publishing:
                value.phase = .publishing
                value.destinationWork = .init(phase: .publishing)
            case .checkingPartial, .verifying:
                value.phase = .verifying
                value.destinationWork = .init(phase: input.phase == .checkingPartial ? .checkingPartial : .verifying,
                    checked: input.done, total: input.total, countsEntries: input.countsEntries)
            case .moving:
                value.phase = .retaining
                value.destinationWork = nil
            }
        }
        func get() -> CloudTransferQueue.Progress { lock.lock(); defer { lock.unlock() }; return value }
    }
    /// Read only after resume has verified the local publication. The durable
    /// receipt carries these counters across receipt-before-index crashes and
    /// cleanup; a fast copy need not wait for the periodic meter to fire.
    static func completedProgress(_ job: Job, root: URL = directory) throws -> CloudTransferQueue.Progress {
        let store = try CommanderPrivateStore(folder(job, root: root)), plan = try proof(job)
        return try completedProgress(job, store: store, plan: plan)
    }
    private static func completedProgress(_ job: Job, store: CommanderPrivateStore,
                                          plan: Data) throws -> CloudTransferQueue.Progress {
        guard let bytes = try store.read("copy-receipt.json", maximum: 32 * 1024 * 1024) else { throw CloudTransferQueue.Failure.missing }
        let receipt = try JSONDecoder().decode(Receipt.self, from: bytes)
        // Foundation can add a directory slash after the target appears.
        // The journal and the persisted receipt bind the same filesystem path.
        guard receipt.version == 1, receipt.plan == plan, receipt.record.destination.isFileURL,
              receipt.record.destination.path == job.target.path else { throw CloudTransferQueue.Failure.invalid }
        let stage = URL(fileURLWithPath: receipt.staging)
        guard let saved = try store.read("publication.json", maximum: 32 * 1024 * 1024) else {
            throw CloudTransferQueue.Failure.invalid
        }
        let state = try JSONDecoder().decode(State.self, from: saved)
        guard state.version == 1, state.plan == plan, state.staging == receipt.staging else {
            throw CloudTransferQueue.Failure.invalid
        }
        let sizes: [Int64]
        if state.usesExclusive(job) {
            let journal = try NASExclusiveCopy.inspect(stage)
            guard journal.state == .completed, journal.target == job.target.path,
                  journal.source == receipt.record.source.path else { throw CloudTransferQueue.Failure.invalid }
            sizes = journal.entries.filter { !$0.directory }.map(\.size)
        } else {
            let journal = try DurableTreeTransfer.inspect(stage)
            guard journal.phase == .completed, journal.destination == job.target.path,
                  journal.source == receipt.record.source.path else { throw CloudTransferQueue.Failure.invalid }
            sizes = journal.entries.filter { $0.kind == FileAttributeType.typeRegular.rawValue }.map(\.size)
        }
        var total: Int64 = 0
        for size in sizes {
            let sum = total.addingReportingOverflow(size)
            guard size >= 0, !sum.overflow else { throw CloudTransferQueue.Failure.invalid }
            total = sum.partialValue
        }
        let externalTarget = job.externalTarget ?? SafeFileOperations.maySynchronizeExternally(job.target)
        return .init(phase: .verifying, bytes: total, total: total, files: sizes.count, fileTotal: sizes.count,
                     timestampsNotPreserved: receipt.record.hasUnpreservedDates ? true : nil,
                     externalSynchronizationUnverified: externalTarget || receipt.record.hasUnconfirmedPayloadFlush ? true : nil)
    }
    static func resume(_ job: Job, client: any CommanderOnlineClient, root: URL = directory,
                       progress: @escaping @MainActor (CloudTransferQueue.Progress) -> Void,
                       checkpoint: (@Sendable (String) -> Void)? = nil,
                       validateAuthority: () async throws -> Void = {},
                       nasFault: (@Sendable (NASExclusiveCopy.Checkpoint) throws -> Void)? = nil) async throws -> [OperationType] {
        try validate(job)
        let container = folder(job, root: root), store = try CommanderPrivateStore(container), plan = try proof(job)
        guard let bytes = try store.read("plan.json", maximum: 32 * 1024 * 1024),
              try proof(JSONDecoder().decode(Job.self, from: bytes)) == plan,
              client.clientID == job.download.endpoint else { throw CloudConnection.failure("cloud_undo_account") }
        let nestedRoot = container.appendingPathComponent("download", isDirectory: true)
        let payload = PendingCloudDownload.folder(job.download, root: nestedRoot).appendingPathComponent("payload")
        let legacyState = job.download.targetAnchor == nil ? try readState(store, plan: plan) : nil
        try await checkTargetMount(job, state: legacyState)
        guard try await client.accountIdentity() == job.download.account else { throw CloudConnection.failure("cloud_undo_account") }
        func savedMigratedVolume() throws -> String? {
            guard let state = try readState(store, plan: plan) else { return nil }
            return try migratedVolume(job, state: state, payload: payload, root: root)
        }
        _ = try PendingCloudDownload.destination(job.download, legacyVolume: savedMigratedVolume)
        if var state = legacyState, let legacy = state.legacyRemovable, legacy.mountRoot == nil || legacy.volume == nil {
            let oldState = state
            let mount = try await cancellableInspection {
                try migratedMount(job, state: oldState, payload: payload, root: root)
            }
            state.legacyRemovable?.mountRoot = mount.root
            state.legacyRemovable?.volume = mount.volume
            try store.write(try JSONEncoder().encode(state), name: "publication.json", maximum: 32 * 1024 * 1024)
        }
        var localRecord: FileUndoRecord
        if let bytes = try store.read("copy-receipt.json", maximum: 32 * 1024 * 1024) {
            let receipt = try JSONDecoder().decode(Receipt.self, from: bytes)
            guard receipt.version == 1, receipt.plan == plan, receipt.record.destination.isFileURL,
                  receipt.record.destination.path == job.target.path, receipt.record.source.isFileURL,
                  receipt.record.source.path == payload.path, receipt.record.quarantinedSource == nil,
                  let saved = try store.read("publication.json", maximum: 32 * 1024 * 1024) else { throw CloudConnection.failure("cloud_undo_changed") }
            let state = try JSONDecoder().decode(State.self, from: saved)
            guard state.version == 1, state.plan == plan, state.staging == receipt.staging else { throw CloudConnection.failure("cloud_undo_changed") }
            try await Task.detached {
                let stage = URL(fileURLWithPath: receipt.staging)
                guard receipt.record.replacedBackup?.isFileURL != false else { throw CloudConnection.failure("cloud_undo_changed") }
                if state.usesExclusive(job) {
                    try validateExclusive(job, stage: stage, state: state, payload: payload, root: root)
                    let verified = try NASExclusiveCopy.verifiedCopyUndo(stage, previousFingerprint: state.exclusivePrevious(job), displaySource: job.source)
                    guard verified.hasUnconfirmedPayloadFlush == receipt.record.hasUnconfirmedPayloadFlush,
                          verified.replacedBackup?.path == receipt.record.replacedBackup?.path else {
                        throw CloudConnection.failure("cloud_undo_changed")
                    }
                } else {
                    let expectedBackup = job.previous.map { _ in stage.appendingPathComponent("previous").path }
                    let journal = try DurableTreeTransfer.inspect(stage)
                    guard receipt.record.replacedBackup?.path == expectedBackup,
                          journal.source == payload.path, journal.destination == job.target.path, !journal.move,
                          journal.replace == job.replace, journal.previousFingerprint == job.previous,
                          journal.sourceFingerprint == state.sourceFingerprint, journal.phase == .completed,
                          let fingerprint = journal.publishedFingerprint,
                          try DurableTreeTransfer.rootFingerprint(job.target) == fingerprint
                    else { throw CloudConnection.failure("cloud_undo_changed") }
                }
                try receipt.record.verifyUnchangedDestination(); try receipt.record.verifyRecovery()
            }.value
            localRecord = receipt.record
        } else {
            var state: State
            if let bytes = try store.read("publication.json", maximum: 32 * 1024 * 1024) {
                state = try JSONDecoder().decode(State.self, from: bytes)
                guard state.version == 1, state.plan == plan else { throw CloudConnection.failure("cloud_undo_changed") }
                // Before local publication, require the original remote version.
                // After a completed copy, the engine's final proof owns recovery;
                // a later source edit cannot erase that historical copy.
                if state.staging == nil || !completed(job, state: state, stage: URL(fileURLWithPath: state.staging!)) {
                    let item = try await client.restoreReference(job.download.itemID, path: job.download.itemPath)
                    try await PendingCloudDownload.verifySource(item, for: job.download, client: client)
                }
            } else {
                let confirmed = try PendingCloudDownload.recoverReadingProgress(job.download, root: nestedRoot)
                let confirmedBytes = confirmed?.bytes ?? 0
                let confirmedFiles = confirmed?.files ?? 0
                if let confirmed, confirmedBytes > 0 || confirmedFiles > 0 {
                    progress(confirmed)
                }
                _ = try await PendingCloudDownload.resume(job.download, client: client, root: nestedRoot,
                    treeProgress: { bytes, files in
                        // A fresh traversal revisits the confirmed files before
                        // it can report any new bytes.
                        guard files >= confirmedFiles, bytes >= confirmedBytes else { return }
                        progress(.init(phase: .reading, bytes: bytes, files: files))
                    },
                    fileProgress: { bytes, total in progress(.init(phase: .reading, bytes: bytes, total: total, files: 0, fileTotal: 1)) })
                checkpoint?("download-payload-verified")
                let content = try await RemoteContent.snapshotAsync(payload)
                let fingerprint = try await cancellableInspection { try Self.fingerprint(payload, exclusive: false) }
                state = State(version: 1, plan: plan, content: content, sourceFingerprint: fingerprint)
                try store.write(try JSONEncoder().encode(state), name: "publication.json", maximum: 32 * 1024 * 1024)
                checkpoint?("download-verified")
            }
            if state.staging == nil {
                try Task.checkCancellation()
                let expected = state
                let stage = try await cancellableInspection { () throws -> URL in
                    checkpoint?("before-stage-planning")
                    try Task.checkCancellation()
                    _ = try PendingCloudDownload.destination(job.download)
                    guard try fingerprint(payload, exclusive: false) == expected.sourceFingerprint,
                          try RemoteContent.snapshot(payload) == expected.content else { throw CloudConnection.failure("cloud_undo_changed") }
                    let parent = job.target.deletingLastPathComponent()
                    let privateLoopbackJournal = job.exclusive == true &&
                        NASExclusiveCopy.usesPrivateLoopbackNFSJournal(from: payload.deletingLastPathComponent(), to: parent, move: false)
                    let privateExFATJournal = job.exclusive == true && NASExclusiveCopy.isExFAT(parent)
                    let privateJournal = privateLoopbackJournal || privateExFATJournal
                    let journalParent = privateJournal ? journalDirectory(for: job, root: root) : parent
                    if privateJournal { _ = try CommanderPrivateStore(journalParent) }
                    // Recover a create() that completed just before its outer
                    // pointer was saved. Only an exact, untouched initial plan
                    // may be adopted; unrelated stages are never used/deleted.
                    let scanParents = privateJournal ? [journalParent, parent] : [parent]
                    let candidates = try scanParents.flatMap {
                        try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
                    }.filter {
                        try Task.checkCancellation()
                        if job.exclusive == true {
                            return $0.lastPathComponent.hasPrefix(".OpenCommanderExclusive-") &&
                                (try? NASExclusiveCopy.matchesInitialCopy($0, source: payload, target: job.target,
                                    previousFingerprint: job.previous, checkCancellation: { try Task.checkCancellation() })) == true
                        }
                        guard $0.lastPathComponent.hasPrefix(".OpenCommanderJob-"), let journal = try? DurableTreeTransfer.inspect($0) else { return false }
                        return journal.source == payload.path && journal.destination == job.target.path && !journal.move &&
                            journal.replace == job.replace && journal.phase == .copying &&
                            journal.sourceFingerprint == expected.sourceFingerprint && journal.previousFingerprint == job.previous &&
                            journal.entries.allSatisfy { $0.stage == nil && $0.output == nil && $0.directoryInode == nil }
                    }
                    try Task.checkCancellation()
                    guard candidates.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
                    if let candidate = candidates.first { return candidate }
                    let previous = SafeFileOperations.exists(job.target) ? try fingerprint(job.target, exclusive: job.exclusive == true) : nil
                    guard previous == job.previous else { throw SafeFileOperations.conflict(job.target) }
                    if job.exclusive == true {
                        let stage = try NASExclusiveCopy.create(source: payload, target: job.target, journalParent: journalParent,
                            replace: job.replace, privateExFATJournal: privateExFATJournal,
                            privateLoopbackNFSJournal: privateLoopbackJournal, check: { try Task.checkCancellation() })
                        guard try NASExclusiveCopy.matchesInitialCopy(stage, source: payload, target: job.target,
                            previousFingerprint: job.previous, checkCancellation: { try Task.checkCancellation() }) else { throw CloudConnection.failure("cloud_undo_changed") }
                        return stage
                    }
                    return try DurableTreeTransfer.create(source: payload, destination: job.target, move: false,
                        replace: job.replace, check: { try Task.checkCancellation() })
                }
                checkpoint?("engine-created")
                state.staging = stage.path
                if job.exclusive == true { state.exclusivePlan = try NASExclusiveCopy.planFingerprint(stage) }
                try store.write(try JSONEncoder().encode(state), name: "publication.json", maximum: 32 * 1024 * 1024)
                checkpoint?("stage-saved")
            }
            if !state.usesExclusive(job), let oldPath = state.staging {
                let oldState = state, oldStage = URL.nativeFileURL(oldPath)
                let upgraded = try await cancellableInspection { () throws -> State? in
                    let parent = job.target.deletingLastPathComponent()
                    let exFAT = NASExclusiveCopy.isExFAT(parent)
                    guard exFAT || NASExclusiveCopy.isFSKitNTFS(parent) else { return nil }
                    _ = try PendingCloudDownload.destination(job.download)
                    let old = try verifiedTreeStage(oldStage, job: job, state: oldState, payload: payload)
                    guard old.phase != .completed,
                          try RemoteContent.snapshot(payload) == oldState.content else { return nil }
                    let privateParent = exFAT ? journalDirectory(for: job, root: root) : nil
                    if let privateParent { _ = try CommanderPrivateStore(privateParent) }
                    guard let next = try DurableTreeTransfer.prepareLegacyRemovableTree(oldStage,
                              source: payload, destination: job.target, move: false, replace: job.replace,
                              replacementStageID: job.id, privateExFATJournalParent: privateParent,
                              check: { try Task.checkCancellation() }) else { return nil }
                    var updated = oldState
                    updated.staging = next.path
                    updated.exclusivePlan = try NASExclusiveCopy.planFingerprint(next)
                    updated.legacyRemovable = .init(treeStage: oldPath, previous: try NASExclusiveCopy.inspect(next).previousMetadataProof)
                    let mount = try migratedMount(job, state: updated, payload: payload, root: root)
                    updated.legacyRemovable?.mountRoot = mount.root
                    updated.legacyRemovable?.volume = mount.volume
                    return updated
                }
                if let upgraded {
                    checkpoint?("legacy-removable-engine-created")
                    try store.write(try JSONEncoder().encode(upgraded), name: "publication.json", maximum: 32 * 1024 * 1024)
                    state = upgraded
                    checkpoint?("legacy-removable-engine-saved")
                }
            }
            guard let path = state.staging else { throw CloudConnection.failure("cloud_undo_changed") }
            try Task.checkCancellation()
            let stage = URL(fileURLWithPath: path), frozen = state
            // The cloud read and the write to the chosen destination measure
            // different bytes. A fresh destination counter is a new phase.
            let meter = Meter(copyPhase: job.download.copyVersionFormat == 1 ? .publishing : .reading)
            let monitor = Task { @MainActor in
                while !Task.isCancelled { progress(meter.get()); try? await Task.sleep(nanoseconds: 100_000_000) }
            }
            defer { monitor.cancel() }
            let worker = Task.detached { () throws -> Bool in
                let activity: (DurableFileCopy.Activity) -> Void = { value in
                    meter.phase(value)
                    if let checkpoint, value.phase == .verifying, value.done > 0, value.done < value.total {
                        let copy = meter.get()
                        if copy.total == copy.bytes { checkpoint("local-destination-check-progress") }
                    }
                }
                _ = try PendingCloudDownload.destination(job.download) {
                    try migratedVolume(job, state: frozen, payload: payload, root: root)
                }
                if frozen.usesExclusive(job) {
                    try validateExclusive(job, stage: stage, state: frozen, payload: payload, root: root)
                    if completed(job, state: frozen, stage: stage) { return true }
                    guard try fingerprint(payload, exclusive: false) == frozen.sourceFingerprint,
                          try RemoteContent.snapshot(payload) == frozen.content else { throw CloudConnection.failure("cloud_undo_changed") }
                    let total = try NASExclusiveCopy.summary(stage).total
                    meter.phase(.init(phase: .copying))
                    var failedPath: String?
                    do {
                        let result = try NASExclusiveCopy.resume(stage, control: { Task.isCancelled ? .pause : .proceed },
                            progress: { done in
                                meter.copy(done, total)
                                if done > 0 && done < total { checkpoint?("copy-progress") }
                            }, fileProgress: meter.files, fault: { event in
                                if event == .wroteUncheckpointedBytes { checkpoint?("nas-wrote-uncheckpointed") }
                                if event == .retainedPrevious { checkpoint?("nas-retained-previous") }
                                try nasFault?(event)
                            }, activity: activity, allowUnpreservedDates: job.download.move != true,
                            allowUnconfirmedPayloadFlush: job.download.move != true,
                            targetReadbackFailure: { failedPath = $0 })
                        return result == .completed
                    } catch {
                        if error as? NASExclusiveCopy.Failure == .changedTarget, let failedPath {
                            throw TransferTargetReadbackFailure(relativePath: failedPath, underlying: error)
                        }
                        throw error
                    }
                }
                _ = try verifiedTreeStage(stage, job: job, state: frozen, payload: payload)
                let result = try DurableTreeTransfer.resume(stage, control: { Task.isCancelled ? .pause : .proceed },
                    progress: { done, total in
                        meter.copy(done, total)
                        if done > 0 && done < total { checkpoint?("copy-progress") }
                    }, fileProgress: meter.files, activity: activity, publish: { from, to in
                        checkpoint?("before-publication")
                        guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                        checkpoint?("published-before-engine-receipt")
                    })
                return result.state == .completed
            }
            let outcome: Bool
            do { outcome = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() }) }
            catch { if Task.isCancelled { throw CancellationError() }; throw error }
            guard outcome else { throw CancellationError() }
            _ = try PendingCloudDownload.destination(job.download) {
                try migratedVolume(job, state: frozen, payload: payload, root: root)
            }
            checkpoint?("local-published")
            // Finalize already verified local publication even if Cancel arrived
            // just after rename. It must never lose its ownership/Undo receipt.
            let capture = Task.detached {
                if frozen.usesExclusive(job) {
                    return try NASExclusiveCopy.verifiedCopyUndo(stage, previousFingerprint: frozen.exclusivePrevious(job), displaySource: job.source)
                }
                return try DurableTreeTransfer.verifiedCopyUndo(stage, displaySource: job.source)
            }
            localRecord = try await capture.value
            let receipt = Receipt(version: 1, plan: plan, staging: path, record: localRecord)
            try store.write(try JSONEncoder().encode(receipt), name: "copy-receipt.json", maximum: 32 * 1024 * 1024)
            checkpoint?("copy-receipt-saved")
        }
        if job.download.move == true {
            // Older checkpoints may already contain a locally verified copy
            // whose server flush was never confirmed. Keep the remote source.
            guard !localRecord.hasUnconfirmedPayloadFlush else { throw POSIXError(.ENOTSUP) }
            guard !NASExclusiveCopy.isLoopbackNFS(job.target.deletingLastPathComponent()) else {
                throw CloudConnection.failure("cloud_move_target_sync_unverified")
            }
            // Give an already-issued UI cancellation its turn before starting
            // source retention, while the verified local receipt stays durable.
            await Task.yield()
            try Task.checkCancellation()
            var published = try completedProgress(job, store: store, plan: plan)
            published.phase = .retaining
            progress(published)
            let undo = try await PendingCloudDownload.completeMove(job.download, client: client, record: localRecord,
                sourceLocation: job.source, root: nestedRoot, legacyVolume: savedMigratedVolume, validateAuthority: {
                    try await validateAuthority()
                    checkpoint?("before-source-retention")
                })
            checkpoint?("source-retained")
            var record = CloudOperationRecord(action: L10n.get("move"), source: job.source, destination: job.target.path,
                                              createdAt: job.created, actionKey: "move", identifier: job.id.uuidString, undo: undo)
            record.status = nil
            return [.cloud(record: record)]
        }
        return [.copy(files: [localRecord])]
    }
    /// Resolve a committed local rename or remove this job's owned partial.
    /// Cancellation never downloads again or retires a remote source.
    static func reconcileCancellation(_ job: Job, root: URL = directory,
                                      reconcileRetirement: (PendingOnlineMove.Job) async throws -> CloudUndoPayload?) async throws -> CloudTransferQueue.Result? {
        try validate(job)
        let container = folder(job, root: root)
        let store = try CommanderPrivateStore(container), plan = try proof(job)
        guard let data = try store.read("plan.json", maximum: 32 * 1024 * 1024),
              try proof(JSONDecoder().decode(Job.self, from: data)) == plan else { throw CloudTransferQueue.Failure.invalid }
        let receipt = try store.read("copy-receipt.json", maximum: 32 * 1024 * 1024)
            .map { try JSONDecoder().decode(Receipt.self, from: $0) }
        guard let saved = try store.read("publication.json", maximum: 32 * 1024 * 1024) else {
            guard receipt == nil else { throw CloudTransferQueue.Failure.invalid }
            return nil
        }
        let state = try JSONDecoder().decode(State.self, from: saved)
        guard state.version == 1, state.plan == plan else { throw CloudTransferQueue.Failure.invalid }
        try await checkTargetMount(job, state: state)
        guard let path = state.staging else {
            guard receipt == nil else { throw CloudTransferQueue.Failure.invalid }
            return nil
        }
        let stage = URL(fileURLWithPath: path)
        let nestedRoot = container.appendingPathComponent("download", isDirectory: true)
        let nested = PendingCloudDownload.folder(job.download, root: nestedRoot)
        let payload = nested.appendingPathComponent("payload")
        let retirements = job.download.move == true
            ? try PendingOnlineMove.pending(root: nested.appendingPathComponent("move")) : []
        guard retirements.count <= 1 else { throw CloudConnection.failure("cloud_undo_changed") }
        let captured = try await cancellableInspection { () throws -> FileUndoRecord? in
            _ = try PendingCloudDownload.destination(job.download) {
                try migratedVolume(job, state: state, payload: payload, root: root)
            }
            let expectedBackup: String?
            if state.usesExclusive(job) {
                let journal = try validateExclusive(job, stage: stage, state: state, payload: payload, root: root)
                expectedBackup = job.previous == nil ? nil : NASExclusiveCopy.replacementBackup(journal, stage: stage).path
                guard journal.state == .completed else {
                    guard receipt == nil, retirements.isEmpty else {
                        throw CloudConnection.failure("cloud_undo_changed")
                    }
                    let hasLocalWork = journal.previousProof != nil || journal.entries.contains(where: \.owned) ||
                        SafeFileOperations.exists(stage.appendingPathComponent("previous"))
                    if hasLocalWork {
                        // A cached NFS view cannot authorize removing a
                        // possibly newer object on its provider.
                        guard !NASExclusiveCopy.isLoopbackNFS(job.target.deletingLastPathComponent()) else {
                            throw CloudConnection.failure("cloud_undo_changed")
                        }
                        try Task.checkCancellation()
                        let result = try NASExclusiveCopy.resume(stage, control: { Task.isCancelled ? .pause : .cancel },
                            fault: { _ in try Task.checkCancellation() }, discardCancelledPayload: true)
                        try Task.checkCancellation()
                        guard result == .cancelled, try NASExclusiveCopy.inspect(stage).cancelCleanupDone == true else {
                            throw CloudConnection.failure("cloud_undo_changed")
                        }
                    }
                    return nil
                }
            } else {
                guard stage.deletingLastPathComponent().path == job.target.deletingLastPathComponent().path else {
                    throw CloudTransferQueue.Failure.invalid
                }
                let journal = try DurableTreeTransfer.inspect(stage)
                guard journal.source == payload.path, journal.destination == job.target.path, !journal.move,
                      journal.replace == job.replace, journal.previousFingerprint == job.previous,
                      journal.sourceFingerprint == state.sourceFingerprint else { throw CloudTransferQueue.Failure.invalid }
                expectedBackup = job.previous.map { _ in stage.appendingPathComponent("previous").path }
                switch journal.phase {
                case .completed: break
                case .published, .publishing:
                    guard let expected = journal.publishedFingerprint, SafeFileOperations.exists(job.target),
                          !SafeFileOperations.exists(stage.appendingPathComponent("payload")),
                          try fingerprint(job.target, exclusive: false) == expected else {
                        throw CloudConnection.failure("cloud_undo_changed")
                    }
                    // The rename is already visible. Finish only its local
                    // proof. The closure forbids a new rename if it disappears.
                    let result = try DurableTreeTransfer.resume(stage, control: { Task.isCancelled ? .pause : .proceed },
                        publish: { _, _ in throw DurableFileCopy.Failure.uncertainPublication })
                    guard result.state == .completed else { throw CancellationError() }
                case .copying, .paused, .cancelled:
                    guard receipt == nil else { throw CloudTransferQueue.Failure.invalid }
                    return nil
                case .displacing, .moving, .reverting:
                    throw CloudConnection.failure("cloud_undo_changed")
                }
            }
            if let receipt {
                guard receipt.version == 1, receipt.plan == plan, receipt.staging == path,
                      receipt.record.source.isFileURL, receipt.record.source.path == payload.path,
                      receipt.record.destination.isFileURL, receipt.record.destination.path == job.target.path,
                      receipt.record.replacedBackup?.path == expectedBackup,
                      receipt.record.quarantinedSource == nil else { throw CloudTransferQueue.Failure.invalid }
                try receipt.record.verifyUnchangedDestination()
                try receipt.record.verifyRecovery()
            }
            if state.usesExclusive(job) {
                return try NASExclusiveCopy.verifiedCopyUndo(stage, previousFingerprint: state.exclusivePrevious(job), displaySource: job.source)
            }
            return try DurableTreeTransfer.verifiedCopyUndo(stage, displaySource: job.source)
        }
        guard let captured else {
            guard retirements.isEmpty else { throw CloudConnection.failure("cloud_undo_changed") }
            return nil
        }
        if receipt == nil {
            guard retirements.isEmpty else { throw CloudConnection.failure("cloud_undo_changed") }
            let recovered = Receipt(version: 1, plan: plan, staging: path, record: captured)
            try store.write(try JSONEncoder().encode(recovered), name: "copy-receipt.json", maximum: 32 * 1024 * 1024)
        }
        let completed = try completedProgress(job, store: store, plan: plan)
        if let retirement = retirements.first {
            guard let receipt, let bytes = retirement.local, bytes.count <= 32 * 1024 * 1024,
                  retirement.uploaded == nil, retirement.endpoint == job.download.endpoint, retirement.account == job.download.account,
                  retirement.source.name == job.download.name, retirement.source.content == state.content,
                  retirement.sourceLocation == job.source, retirement.destinationLocation == job.target.path,
                  job.download.itemPath.map({ retirement.source.path == $0 }) ?? (retirement.source.id == job.download.itemID),
                  retirement.nativeSource.map({ $0.versions == job.download.version }) ?? true else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            let savedCopy = try JSONDecoder().decode(FileUndoRecord.self, from: bytes)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            guard try encoder.encode(savedCopy) == encoder.encode(receipt.record) else {
                throw CloudConnection.failure("cloud_undo_changed")
            }
            if let undo = try await reconcileRetirement(retirement) {
                let record = CloudOperationRecord(action: L10n.get("move"), source: job.source, destination: job.target.path,
                    createdAt: job.created, actionKey: "move", identifier: job.id.uuidString, undo: undo)
                return .init(operations: [.cloud(record: record)], completedProgress: completed)
            }
        }
        return .init(operations: [.copy(files: [receipt?.record ?? captured])], completedProgress: completed)
    }

    static func finish(_ job: Job, root: URL = directory) throws {
        guard let actual = try load(job.id, root: root), try proof(actual) == proof(job) else { throw CloudConnection.failure("cloud_undo_changed") }
        // Only private downloaded data/journals go away. The target-side stage
        // and previous version remain where the durable Undo record expects them.
        try PendingCloudDownload.finish(job.download, root: folder(job, root: root).appendingPathComponent("download", isDirectory: true))
        try FileManager.default.removeItem(at: folder(job, root: root))
    }
}
#endif
