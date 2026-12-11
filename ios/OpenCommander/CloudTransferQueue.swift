#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation
import CryptoKit
import Darwin

/// Durable admission/scheduling of existing account-bound recovery checkpoints.
/// This layer never stores credentials, creates logins, invents success from a
/// progress callback, or discards a cancelled operation's recovery checkpoint.
@MainActor final class CloudTransferQueue {
    enum Kind: String, Codable { case upload, download, replacement, relocation, localMove, crossMove, crossCopy }
    enum State: String, Codable { case queued, running, paused, cancelled, failed, completed }
    enum Command: String, Codable { case pause, cancel }
    struct Binding: Codable, Equatable {
        let endpoint: String
        let account: String
    }
    struct RemoteAccess: Codable, Equatable {
        // Account/storage namespace, not a UI pane or transient item ID.
        let namespace: String
        let components: [String]
        let writing: Bool
        var parentProviderID: String? = nil
        var directoryProviderID: String? = nil
        private var keys: [String] {
            components.map { $0.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")) }
        }
        func conflicts(_ other: Self) -> Bool {
            guard namespace == other.namespace, writing || other.writing else { return false }
            let a = keys, b = other.keys
            return Array(a.prefix(min(a.count, b.count))) == Array(b.prefix(min(a.count, b.count)))
        }
    }
    struct LocalAccess: Codable, Equatable {
        let path: String
        let physical: String
        let writing: Bool
        init(_ url: URL, writing: Bool) throws {
            guard url.isFileURL, url.path.hasPrefix("/"), !url.path.contains("\0") else { throw Failure.invalid }
            path = url.standardizedFileURL.path
            physical = url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).standardizedFileURL.path
            self.writing = writing
        }
    }
    struct Request: Codable, Equatable {
        let kind: Kind
        let checkpoint: UUID
        var intent: Data? = nil
        let bindings: [Binding]
        let source: String
        let destination: String
        let remote: [RemoteAccess]
        let local: [LocalAccess]
        func validate() throws {
            func bounded(_ value: String, _ size: Int = 8192) -> Bool {
                !value.isEmpty && value.utf8.count <= size && !value.contains("\0")
            }
            guard intent.map({ $0.count == 32 }) != false, (1...2).contains(bindings.count), Set(bindings.map { $0.endpoint + "\0" + $0.account }).count == bindings.count,
                  bindings.allSatisfy({ bounded($0.endpoint, 512) && bounded($0.account) }),
                  bounded(source, 16384), bounded(destination, 16384),
                  (1...2048).contains(remote.count), local.count <= 32,
                  remote.allSatisfy({ access in bounded(access.namespace) && access.components.count <= 100 &&
                      [access.parentProviderID, access.directoryProviderID].allSatisfy { $0.map { bounded($0, 4096) } != false } &&
                      access.components.allSatisfy { bounded($0, 4096) && $0 != "." && $0 != ".." && !$0.contains("/") } }),
                  local.allSatisfy({ [$0.path, $0.physical].allSatisfy { bounded($0) && $0.hasPrefix("/") && !$0.split(separator: "/").contains("..") } })
            else { throw Failure.invalid }
        }
        var localReservation: CommanderLocalReservation {
            let reads = local.filter { !$0.writing }.flatMap { [$0.path, $0.physical] }.map { URL(fileURLWithPath: $0) }
            let writes = local.filter(\.writing).flatMap { [$0.path, $0.physical] }.map { URL(fileURLWithPath: $0) }
            return CommanderLocalReservation(reading: reads, writing: writes)
        }
        var coordinatedClaim: CommanderTransferCoordinator.Claim {
            .init(local: localReservation, remote: remote.map {
                .init(namespace: $0.namespace, components: $0.components, writing: $0.writing)
            })
        }
        func conflicts(_ other: Self) -> Bool {
            if localReservation.conflicts(with: other.localReservation) { return true }
            let namespaces = Dictionary(grouping: other.remote, by: \.namespace)
            return remote.contains { a in namespaces[a.namespace]?.contains { a.conflicts($0) } == true }
        }
        fileprivate func fingerprint() throws -> Data {
            let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
            return Data(SHA256.hash(data: try encoder.encode(self)))
        }
    }
    struct Progress: Codable, Equatable {
        enum Phase: String, Codable { case preparing, reading, uploading, verifying, publishing, retaining }
        struct DestinationWork: Codable, Equatable {
            enum Phase: String, Codable { case writing, checkingPartial, verifying, publishing }
            var phase: Phase
            var checked: Int64 = 0
            var total: Int64 = 0
            var countsEntries = false
            var valid: Bool {
                guard checked >= 0, checked <= total else { return false }
                return phase == .checkingPartial || phase == .verifying || (total == 0 && !countsEntries)
            }
        }
        var phase: Phase = .preparing
        var bytes: Int64 = 0
        var total: Int64?
        var files: Int?
        var fileTotal: Int?
        var timestampsNotPreserved: Bool?
        var externalSynchronizationUnverified: Bool?
        var destinationWork: DestinationWork?
        var valid: Bool {
            bytes >= 0 && total.map { $0 >= 0 && bytes <= $0 } != false &&
                files.map { $0 >= 0 } != false && fileTotal.map { $0 >= 0 && (files ?? 0) <= $0 } != false &&
                destinationWork?.valid != false
        }
    }
    struct Job: Codable {
        let id: UUID
        let request: Request
        let created: Date
        var state: State
        var progress = Progress()
        var elapsed: TimeInterval = 0
        var requested: Command?
        var failure: HistoryFailure?
        var previousFailure: HistoryFailure?
        var targetReadbackFailurePath: String?
        var compact: Bool?
        var historyCommitted: Bool?
        var cancellationRecoveryRequired: Bool?
        // A persisted Cancel whose outcome could not be checked yet.
        // Explicit retry must reconcile before the transfer can run again.
        var coldCancellationRecovery: Bool?
        // Older indexes lack this distinction and are treated conservatively.
        var mayHaveStarted: Bool?
        // Presentation-only. Never encoded or used to authorize execution.
        var waitingForPaths = false
        var blockingTransferIDs: [String] = []
        var workerStartedAt: TimeInterval?
        enum CodingKeys: String, CodingKey { case id, request, created, state, progress, elapsed, requested, failure, previousFailure, targetReadbackFailurePath, compact, historyCommitted, cancellationRecoveryRequired, coldCancellationRecovery, mayHaveStarted }
        mutating func archiveFailure() {
            if let failure { previousFailure = failure }
            failure = nil
            targetReadbackFailurePath = nil
        }
        var failedTargetReadbackPath: String? {
            guard state == .failed, request.kind == .download, request.destination.hasPrefix("/") else { return nil }
            return TransferTargetReadbackFailure.failedPath(targetReadbackFailurePath, in: request.destination)
        }
        var canForget: Bool { coldCancellationRecovery != true && cancellationRecoveryRequired != true && (state == .cancelled || (state == .completed && historyCommitted == true)) }
        var holdsReservation: Bool {
            coldCancellationRecovery == true || cancellationRecoveryRequired == true ||
                (mayHaveStarted != false && [.paused, .failed].contains(state)) ||
                (state == .completed && historyCommitted != true)
        }
        var fraction: Float {
            if state == .completed { return 1 }
            let byteFraction = progress.total.flatMap { $0 > 0 ? Float(progress.bytes) / Float($0) : nil }
            let fileFraction = progress.fileTotal.flatMap { total in
                total > 0 ? progress.files.map { Float($0) / Float(total) } : nil
            }
            // A large file can account for nearly all bytes while many
            // smaller files still need copying or provider verification.
            // Use the same scale as the tree alternates between these phases.
            if progress.destinationWork == nil, (progress.fileTotal ?? 0) > 1, let fileFraction {
                return min(0.99, fileFraction, byteFraction ?? fileFraction)
            }
            return min(0.99, byteFraction ?? fileFraction ?? 0)
        }
    }
    struct Result: Codable {
        let operations: [OperationType]
        // Display-only counts from a verified local download publication.
        // Optional for existing receipts; never grants transfer/Undo authority.
        var completedProgress: Progress? = nil
    }
    private struct Receipt: Codable {
        let version: Int
        let id: UUID
        let request: Data
        let result: Result
    }
    private struct Index: Codable { let version: Int; let limit: Int; let jobs: [Job]; var retiredFormat: Int? = nil; var retiredCount: Int? = nil }
    private struct Retired: Codable, Equatable {
        let version: Int
        let checkpoint: UUID
        let kind: Kind
        let request: Data
    }
    enum Failure: Error { case invalid, store, busy, duplicate, missing }
    struct CancellationRecoveryRequired: Error { let underlying: Error }
    struct CancellationReadUnavailable: Error { let underlying: Error }
    typealias BindingValidator = @MainActor ([Binding]) async throws -> Void
    typealias Executor = @MainActor (Request, @escaping @MainActor (Progress) -> Void) async throws -> Result
    typealias ProgressRecovery = @MainActor (Request) throws -> Progress?
    typealias CancellationRecovery = @MainActor (Request) async throws -> Result?
    private struct Worker {
        let task: Task<Void, Never>
        let started: TimeInterval
        let elapsed: TimeInterval
        var suspendCancellation = false
        var cancellationRead: Task<Result?, Error>?
    }
    private let storage: CommanderPrivateStore
    private var retiredStorage: CommanderPrivateStore?
    private let retirementDirectory: URL
    private var retirementCount = 0
    private var retirementEnabled = false
    private let validateBindings: BindingValidator
    private let execute: Executor
    private let reconcileCancellation: CancellationRecovery?
    private let peerConflict: (Request) -> Bool
    private let coordinator: CommanderTransferCoordinator?
    private var coordinatorRegistered = false
    private let uptime: () -> TimeInterval
    private var jobs: [Job]
    private var workers: [UUID: Worker] = [:]
    private(set) var limit: Int
    // A coordinated desktop uses the durable local queue's setting.
    private var effectiveLimit: Int { coordinator?.limit ?? limit }
    private(set) var storeFailed = false
    private(set) var storeSpaceRetryable = false
    var canRetryPersistence: Bool { storeSpaceRetryable && workers.isEmpty }
    private var publishedIndexDigest: SHA256.Digest?
    private var pendingLimitAfterStoreFailure: Int?
    private var lastProgressSave: TimeInterval = 0
    var changed: (([Job], Int, Bool) -> Void)?

    init(directory: URL, limit: Int = 2, uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         coordinator: CommanderTransferCoordinator? = nil,
         peerConflict: @escaping (Request) -> Bool = { _ in false },
         recoverProgress: ProgressRecovery = { _ in nil },
         reconcileCancellation: CancellationRecovery? = nil,
         validateBindings: @escaping BindingValidator, execute: @escaping Executor) throws {
        guard (1...4).contains(limit) else { throw Failure.invalid }
        self.storage = try CommanderPrivateStore(directory)
        let retiredDirectory = directory.appendingPathComponent("RetiredCheckpoints", isDirectory: true)
        self.retirementDirectory = retiredDirectory
        self.coordinator = coordinator
        self.uptime = uptime; self.peerConflict = peerConflict; self.validateBindings = validateBindings; self.execute = execute
        self.reconcileCancellation = reconcileCancellation
        let savedBytes = try storage.read("queue-v1.json", maximum: 4 * 1024 * 1024)
        if let bytes = savedBytes {
            publishedIndexDigest = SHA256.hash(data: bytes)
            let saved = try JSONDecoder().decode(Index.self, from: bytes)
            guard (saved.version == 1 && saved.retiredFormat == nil && saved.retiredCount == nil) ||
                    (saved.version == 2 && saved.retiredFormat == 1 && saved.retiredCount == nil) ||
                    (saved.version == 2 && saved.retiredFormat == 2 && saved.retiredCount.map({ $0 > 0 }) == true) else { throw Failure.invalid }
            if saved.version == 2 {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: retiredDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw Failure.invalid }
            }
            guard (1...4).contains(saved.limit), saved.jobs.count <= 1000,
                  Set(saved.jobs.map(\.id)).count == saved.jobs.count,
                  Set(saved.jobs.map { $0.request.kind.rawValue + $0.request.checkpoint.uuidString }).count == saved.jobs.count else { throw Failure.invalid }
            jobs = saved.jobs; self.limit = saved.limit
            retirementCount = saved.version == 2 ? saved.retiredCount ?? 1 : 0
            for index in jobs.indices {
                try jobs[index].request.validate()
                guard jobs[index].progress.valid, jobs[index].elapsed.isFinite, jobs[index].elapsed >= 0,
                      jobs[index].created.timeIntervalSinceReferenceDate.isFinite else { throw Failure.invalid }
                if let result = try loadReceipt(jobs[index]) {
                    jobs[index].state = .completed; jobs[index].cancellationRecoveryRequired = nil; jobs[index].coldCancellationRecovery = nil
                    if let progress = Self.receiptProgress(result, for: jobs[index]) { jobs[index].progress = progress }
                }
                else if jobs[index].state == .completed { throw Failure.invalid }
                else if jobs[index].requested == .cancel || jobs[index].coldCancellationRecovery == true ||
                    (jobs[index].cancellationRecoveryRequired == true &&
                     jobs[index].failure.map(Self.cancellationReadUnavailable) == true) {
                    // Keep the accepted Cancel across process loss. Local-only
                    // initialization must not contact a provider or continue a
                    // source move whose destination-only copy already committed.
                    jobs[index].state = .paused; jobs[index].coldCancellationRecovery = true
                    jobs[index].cancellationRecoveryRequired = true
                }
                else if jobs[index].cancellationRecoveryRequired == true && jobs[index].state == .cancelled { jobs[index].state = .failed }
                else if [.running, .queued].contains(jobs[index].state) {
                    jobs[index].state = .paused
                    // The queue throttles display writes; a backend checkpoint
                    // may have a newer fsynced byte/file hint after process loss.
                    // Recovery is local/display-only and never starts a worker.
                    do {
                        if let value = try recoverProgress(jobs[index].request) {
                            guard value.valid else { throw Failure.invalid }
                            jobs[index].progress = value
                        }
                    } catch {
                        jobs[index].state = .failed; jobs[index].failure = HistoryFailure(error)
                    }
                }
                jobs[index].requested = nil; jobs[index].waitingForPaths = false
            }
        } else {
            jobs = []; self.limit = limit
        }
        do {
            try prepareRetirementStorage()
            if savedBytes != nil || retirementEnabled { try persist() }
        } catch CommanderPrivateStore.Failure.spaceBeforePublication {
            storeFailed = true; storeSpaceRetryable = true
        }
        // A queue with an unverified retirement store cannot admit either
        // coordinated worker. The Save Retry action verifies it first.
        if retiredStorage != nil { registerCoordinatorIfNeeded() }
    }
    private func registerCoordinatorIfNeeded() {
        guard let coordinator, !coordinatorRegistered else { return }
        publishReservations()
        coordinatorRegistered = true
        coordinator.register(.cloud) { [weak self] in
            Task { @MainActor [weak self] in self?.reconsider() }
        }
    }
    deinit { if coordinatorRegistered { coordinator?.unregister(.cloud) } }
    private func prepareRetirementStorage() throws {
        if retiredStorage == nil {
            retiredStorage = try CommanderPrivateStore(retirementDirectory, reportSpaceBeforePublication: true)
        }
        retirementCount = try checkedRetirementCount(minimum: retirementCount)
        retirementEnabled = retirementCount > 0
    }
    private func publishReservations() {
        guard retiredStorage != nil else { return }
        coordinator?.publish(.cloud, claims: Dictionary(uniqueKeysWithValues: jobs.filter {
            $0.holdsReservation
        }.map { ($0.id, $0.request.coordinatedClaim) }), queued: Set(jobs.filter { $0.state == .queued }.map(\.id)))
    }
    func snapshot() -> [Job] {
        jobs.map { original in
            var job = original
            if let worker = workers[job.id] {
                job.elapsed = worker.elapsed + max(0, uptime() - worker.started)
                job.workerStartedAt = worker.started
            }
            job.waitingForPaths = job.state == .queued && reserved(job)
            if job.waitingForPaths {
                let coordinated = coordinator?.blockers(.init(owner: .cloud, id: job.id), claim: job.request.coordinatedClaim).map(\.presentationID) ?? []
                let peers = jobs.filter { other in
                    other.id != job.id && (workers[other.id] != nil || other.holdsReservation) && job.request.conflicts(other.request)
                }.map { "cloud-" + $0.id.uuidString }
                job.blockingTransferIDs = Array(Set(coordinated + peers)).sorted()
            } else { job.blockingTransferIDs = [] }
            return job
        }
    }
    var hasWindowCloseWork: Bool {
        !workers.isEmpty || jobs.contains { $0.state == .running || $0.state == .queued }
    }
    private func marker(_ checkpoint: UUID) throws -> Retired? {
        guard let retiredStorage else { throw Failure.store }
        guard let bytes = try retiredStorage.read(checkpoint.uuidString + ".json", maximum: 8192) else { return nil }
        let record = try JSONDecoder().decode(Retired.self, from: bytes)
        guard record.version == 1, record.checkpoint == checkpoint, record.request.count == 32 else { throw Failure.invalid }
        return record
    }
    private func checkedRetirementCount(minimum: Int) throws -> Int {
        guard let retiredStorage else { throw Failure.store }
        try retiredStorage.validateRoot()
        var count = 0
        for name in try FileManager.default.contentsOfDirectory(atPath: retirementDirectory.path) {
            guard name.hasSuffix(".json"), let id = UUID(uuidString: String(name.dropLast(5))) else { continue }
            guard name == id.uuidString + ".json", try marker(id) != nil else { throw Failure.invalid }
            count += 1
        }
        try retiredStorage.validateRoot()
        guard count >= minimum else { throw Failure.invalid }
        return count
    }
    private func retired(_ checkpoint: UUID) throws -> Retired? {
        let record = try marker(checkpoint)
        if record == nil && retirementCount > 0 {
            // Absence is not evidence that an old cancellation never existed:
            // reject lost/renamed/malformed marker files before re-offering work.
            _ = try checkedRetirementCount(minimum: retirementCount)
        }
        return record
    }
    func isRetired(_ checkpoint: UUID) -> Bool {
        guard !storeFailed else { return true }
        do { return try retired(checkpoint) != nil }
        catch { failStore(); return true }
    }
    func ownsCheckpoint(_ checkpoint: UUID) -> Bool {
        storeFailed || jobs.contains { $0.request.checkpoint == checkpoint } || isRetired(checkpoint)
    }
    func conflictsLocal(reading: [URL] = [], writing: [URL] = []) -> Bool {
        conflictsLocal(with: CommanderLocalReservation(reading: reading, writing: writing))
    }
    func conflictsLocal(with requested: CommanderLocalReservation) -> Bool {
        return jobs.contains {
            ([.queued, .running, .paused].contains($0.state) || $0.holdsReservation) && requested.conflicts(with: $0.request.localReservation)
        }
    }
    @discardableResult func enqueue(_ request: Request, recovering: Bool = false) throws -> UUID {
        try request.validate()
        guard !storeFailed, jobs.count < 1000 else { throw Failure.store }
        guard !isRetired(request.checkpoint) else { throw storeFailed ? Failure.store : Failure.duplicate }
        guard !jobs.contains(where: { $0.request.checkpoint == request.checkpoint && $0.request.kind == request.kind }) else { throw Failure.duplicate }
        let job = Job(id: UUID(), request: request, created: Date(), state: .queued, mayHaveStarted: recovering)
        jobs.append(job)
        do { try persist() } catch { jobs.removeLast(); failStore(error); throw error }
        schedule(); return job.id
    }
    func setLimit(_ value: Int) throws {
        guard coordinator == nil, (1...4).contains(value), !storeFailed else { throw Failure.invalid }
        let previous = limit; limit = value
        do { try persist() } catch {
            limit = previous
            if (error as? CommanderPrivateStore.Failure) == .spaceBeforePublication { pendingLimitAfterStoreFailure = value }
            failStore(error)
            throw error
        }
        schedule()
    }
    func retryPersistence() {
        guard canRetryPersistence else { return }
        let oldJobs = jobs, oldLimit = limit
        do {
            let current = try storage.read("queue-v1.json", maximum: 4 * 1024 * 1024)
            guard current.map({ SHA256.hash(data: $0) }) == publishedIndexDigest else { throw Failure.store }
            try prepareRetirementStorage()
            for index in jobs.indices where jobs[index].state == .queued { jobs[index].state = .paused }
            if let pendingLimitAfterStoreFailure { limit = pendingLimitAfterStoreFailure }
            try persist()
            pendingLimitAfterStoreFailure = nil
            storeSpaceRetryable = false; storeFailed = false
            registerCoordinatorIfNeeded()
            schedule()
        } catch {
            jobs = oldJobs; limit = oldLimit
            failStore(error)
        }
    }
    func resume(_ id: UUID) throws {
        guard !storeFailed, let index = jobs.firstIndex(where: { $0.id == id }),
              [.paused, .failed].contains(jobs[index].state), workers[id] == nil else { throw Failure.busy }
        guard !isRetired(jobs[index].request.checkpoint) else { throw storeFailed ? Failure.store : Failure.duplicate }
        let previous = jobs[index]
        jobs[index].state = .queued; jobs[index].requested = nil; jobs[index].archiveFailure()
        do { try persist() } catch { jobs[index] = previous; failStore(error); throw error }
        schedule()
    }
    func control(_ id: UUID, _ command: Command) throws {
        guard !storeFailed, let index = jobs.firstIndex(where: { $0.id == id }),
              ![.completed, .cancelled].contains(jobs[index].state) else { throw Failure.missing }
        // A repeated/delayed Pause cannot turn accepted cancellation into Pause.
        if jobs[index].requested == .cancel { return }
        if command == .cancel, workers[id] == nil, jobs[index].cancellationRecoveryRequired == true { throw Failure.busy }
        let previous = jobs[index]
        if workers[id] != nil { jobs[index].requested = command }
        else if command == .cancel, reconcileCancellation != nil, jobs[index].mayHaveStarted != false {
            // A stopped worker may have lost the response to a committed change.
            // Keep the reservation and use only the cancellation reconciler.
            jobs[index].state = .queued
            jobs[index].requested = .cancel
            jobs[index].cancellationRecoveryRequired = true
            jobs[index].coldCancellationRecovery = true
            jobs[index].archiveFailure()
        }
        else { jobs[index].state = command == .pause ? .paused : .cancelled; jobs[index].requested = nil }
        do { try persist() } catch { jobs[index] = previous; failStore(error); throw error }
        workers[id]?.task.cancel(); emit(); schedule()
    }
    func forget(_ id: UUID) throws {
        guard !storeFailed, let index = jobs.firstIndex(where: { $0.id == id }), workers[id] == nil,
              jobs[index].canForget else { throw Failure.busy }
        if jobs[index].state == .cancelled {
            let request = jobs[index].request
            guard !jobs.contains(where: { $0.id != id && $0.request.checkpoint == request.checkpoint }) else { throw Failure.busy }
            let record = Retired(version: 1, checkpoint: request.checkpoint, kind: request.kind, request: try request.fingerprint())
            do {
                let added: Bool
                if let existing = try retired(request.checkpoint) {
                    guard existing == record else { throw Failure.invalid }
                    added = false
                } else {
                    // Fsync the accepted cancellation BEFORE removing its
                    // card. A crash leaves either the cancelled card or this
                    // durable ownership marker; never an unowned old intent.
                    guard let retiredStorage else { throw Failure.store }
                    try retiredStorage.write(JSONEncoder().encode(record), name: request.checkpoint.uuidString + ".json", maximum: 8192)
                    added = true
                }
                retirementCount = try checkedRetirementCount(minimum: retirementCount + (added ? 1 : 0))
                retirementEnabled = true
            } catch { failStore(); throw error }
        }
        let previous = jobs; jobs.remove(at: index)
        do { try persist() } catch { jobs = previous; failStore(error); throw error }
        // Card removal never deletes provider checkpoints or Undo receipts.
        // Retired cancelled checkpoints remain owned and cannot be re-admitted.
        emit()
    }
    func toggleCompact(_ id: UUID) throws {
        guard !storeFailed, let index = jobs.firstIndex(where: { $0.id == id }) else { throw Failure.missing }
        let previous = jobs[index].compact
        jobs[index].compact = !(previous ?? true)
        do { try persist() } catch { jobs[index].compact = previous; failStore(error); throw error }
        emit()
    }
    /// The host calls this only after its History store has fsynced the same
    /// verified receipt. Until then completed cards remain discoverable after
    /// restart and cannot be removed before their Undo/history is recoverable.
    func acknowledgeHistory(_ id: UUID) throws {
        guard !storeFailed, let index = jobs.firstIndex(where: { $0.id == id }),
              jobs[index].state == .completed, try loadReceipt(jobs[index]) != nil else { throw Failure.busy }
        if jobs[index].historyCommitted == true { return }
        jobs[index].historyCommitted = true
        do { try persist() } catch { jobs[index].historyCommitted = nil; failStore(error); throw error }
        schedule()
    }
    /// Apply the complete batch before scheduling. Iterating resume(id) here
    /// would start jobs between individual Pause/Resume-all state changes.
    func pauseAll() throws {
        guard !storeFailed else { throw Failure.store }
        let previous = jobs
        var stopping: [UUID] = []
        var suspendingCancellation: [UUID] = []
        for index in jobs.indices where [.queued, .running].contains(jobs[index].state) {
            let id = jobs[index].id
            switch jobs[index].requested {
            case .cancel where reconcileCancellation != nil:
                // Pause the reconciliation, retaining the accepted Cancel.
                if workers[id] != nil { suspendingCancellation.append(id) }
                else {
                    jobs[index].state = .paused; jobs[index].requested = nil
                    jobs[index].coldCancellationRecovery = true
                    jobs[index].cancellationRecoveryRequired = true
                }
            case nil:
                if workers[id] != nil { jobs[index].requested = .pause; stopping.append(id) }
                else { jobs[index].state = .paused }
            default: break
            }
        }
        do { try persist() } catch { jobs = previous; failStore(error); throw error }
        stopping.forEach { workers[$0]?.task.cancel() }
        for id in suspendingCancellation {
            workers[id]?.suspendCancellation = true
            workers[id]?.task.cancel()
            workers[id]?.cancellationRead?.cancel()
        }
        schedule()
    }
    func resumeAll() throws {
        guard !storeFailed else { throw Failure.store }
        let stopped = jobs.indices.filter { index in
            let job = jobs[index]
            return [.paused, .failed].contains(job.state) && workers[job.id] == nil && !isRetired(job.request.checkpoint)
        }
        guard !storeFailed else { throw Failure.store }
        let previous = jobs
        for index in stopped {
            jobs[index].state = .queued; jobs[index].requested = nil; jobs[index].archiveFailure()
        }
        do { try persist() } catch { jobs = previous; failStore(error); throw error }
        schedule()
    }
    func forgetCompleted() throws {
        guard !storeFailed else { throw Failure.store }
        let previous = jobs
        jobs.removeAll { $0.state == .completed && $0.canForget && workers[$0.id] == nil }
        do { try persist() } catch { jobs = previous; failStore(error); throw error }
        // Verified receipt files survive card removal and History replay.
        schedule()
    }
    func result(_ id: UUID) throws -> Result? {
        guard let job = jobs.first(where: { $0.id == id }) else { throw Failure.missing }
        return try loadReceipt(job)
    }
    func reconsider() { schedule() }
    private func reserved(_ candidate: Job) -> Bool {
        (coordinator?.conflicts(.init(owner: .cloud, id: candidate.id), claim: candidate.request.coordinatedClaim) == true) || peerConflict(candidate.request) || jobs.contains { other in
            other.id != candidate.id && (workers[other.id] != nil || other.holdsReservation) && candidate.request.conflicts(other.request)
        }
    }
    private func schedule() {
        publishReservations()
        guard !storeFailed else { emit(); return }
        for id in jobs.filter({ $0.state == .queued }).map(\.id) {
            guard workers.count < effectiveLimit else { break }
            guard let index = jobs.firstIndex(where: { $0.id == id }), !reserved(jobs[index]) else { continue }
            let key = CommanderTransferCoordinator.Key(owner: .cloud, id: id)
            let claim = jobs[index].request.coordinatedClaim
            guard coordinator?.acquire(key, claim: claim) != false else { continue }
            let previous = jobs[index]
            jobs[index].state = .running
            jobs[index].mayHaveStarted = true
            do { try persist() } catch {
                jobs[index] = previous; coordinator?.release(key, retaining: claim)
                failStore(error); return
            }
            let request = jobs[index].request, elapsed = jobs[index].elapsed, started = uptime()
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try Task.checkCancellation()
                    // Fresh account checks on every start/retry, including
                    // after app restart. The transport must additionally pin
                    // its account during every actual provider mutation.
                    do {
                        try await self.validateBindings(request.bindings)
                    } catch {
                        if self.reconcileCancellation != nil, self.jobs.first(where: { $0.id == id })?.requested == .cancel {
                            // A rejected binding cannot authorize even a read
                            // to settle the outcome of an earlier attempt.
                            self.failedCancellationRead(id, CancellationReadUnavailable(underlying: error)); return
                        }
                        throw error
                    }
                    try Task.checkCancellation()
                    if self.jobs.first(where: { $0.id == id })?.coldCancellationRecovery == true {
                        guard let reconcile = self.reconcileCancellation else {
                            throw CancellationRecoveryRequired(underlying: Failure.invalid)
                        }
                        do {
                            // This explicit retry has its own worker. Let Pause
                            // interrupt the read instead of waiting on a separate task.
                            let result = try await reconcile(request)
                            if let result { try self.finish(id, result); return }
                            if self.suspendCancellationIfRequested(id) { return }
                            if let index = self.jobs.firstIndex(where: { $0.id == id }) {
                                self.jobs[index].coldCancellationRecovery = nil
                                self.jobs[index].cancellationRecoveryRequired = nil
                                self.jobs[index].requested = .cancel
                            }
                            self.stopped(id, CancellationError()); return
                        } catch {
                            self.failedCancellationRead(id, error); return
                        }
                    }
                    let result = try await self.execute(request) { [weak self] value in self?.report(id, value) }
                    try self.finish(id, result)
                } catch {
                    if self.jobs.first(where: { $0.id == id })?.coldCancellationRecovery == true {
                        self.failedCancellationRead(id, CancellationReadUnavailable(underlying: error)); return
                    }
                    // Only an endpoint-specific read-only reconciler may
                    // accept a source mutation already committed before
                    // Cancel. It must never resume incomplete publication.
                    if self.jobs.first(where: { $0.id == id })?.requested == .cancel,
                       let reconcile = self.reconcileCancellation {
                        if self.suspendCancellationIfRequested(id) { return }
                        // The original transfer task is already cancelled. Give
                        // reconciliation its own task so it can read, and let
                        // Pause All stop that task separately.
                        let read = Task { @MainActor in try await reconcile(request) }
                        self.workers[id]?.cancellationRead = read
                        do {
                            let result = try await read.value
                            if let result { try self.finish(id, result); return }
                            if self.suspendCancellationIfRequested(id) { return }
                            if let index = self.jobs.firstIndex(where: { $0.id == id }) { self.jobs[index].cancellationRecoveryRequired = nil }
                        } catch {
                            self.failedCancellationRead(id, error); return
                        }
                    }
                    self.stopped(id, error)
                }
            }
            workers[id] = Worker(task: task, started: started, elapsed: elapsed)
        }
        emit()
    }
    private func report(_ id: UUID, _ progress: Progress) {
        guard progress.valid, let index = jobs.firstIndex(where: { $0.id == id }), workers[id] != nil else { return }
        jobs[index].progress = progress
        if uptime() - lastProgressSave >= 1 {
            lastProgressSave = uptime()
            do { try persist() } catch { failStore(error); return }
        }
        emit()
    }
    private static func needsReconnect(_ failure: HistoryFailure?) -> Bool {
        failure?.providerKey == "transfer_nas_reconnect" || failure?.providerKey == "transfer_volume_reconnect"
    }
    private static func cancellationReadUnavailable(_ failure: HistoryFailure) -> Bool {
        if failure.domain == NSURLErrorDomain { return true }
        if FilesystemConnectionFailure.matches(domain: failure.domain, code: failure.code) { return true }
        if failure.accountAction != nil { return true }
        if failure.domain == HistoryFailure.oneDriveDomain {
            return failure.code == 429 || (500...599).contains(failure.code) ||
                failure.code == NSURLErrorNotConnectedToInternet
        }
        // Old queues stored the compiler-generated OneDrive enum domain.
        // The old ordinal does not safely identify what the provider proved.
        if failure.domain.hasSuffix(".OneDriveFailure") { return true }
        guard failure.domain == "OpenCommander.Cloud" else { return false }
        return needsReconnect(failure) || [2, 403, 408, 429].contains(failure.code) || (500...599).contains(failure.code) || [
            "cloud_timeout", "cloud_request_failed", "cloud_drive_incomplete", "cloud_undo_account",
        ].contains(failure.providerKey ?? "")
    }
    private func failedCancellationRead(_ id: UUID, _ error: Error) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        let unavailable = error as? CancellationReadUnavailable
        let underlying = unavailable?.underlying ?? error
        let mustReconcile = unavailable != nil || error is CancellationError ||
            (error as? Failure) == .busy || Self.cancellationReadUnavailable(HistoryFailure(underlying))
        // A partial/changed outcome can still be repaired by explicit Resume.
        // An unavailable read has established no outcome at all.
        jobs[index].coldCancellationRecovery = mustReconcile ? true : nil
        if mustReconcile, suspendCancellationIfRequested(id) { return }
        stopped(id, CancellationRecoveryRequired(underlying: underlying))
    }
    private func suspendCancellationIfRequested(_ id: UUID) -> Bool {
        guard workers[id]?.suspendCancellation == true ||
            (Task.isCancelled && jobs.first(where: { $0.id == id })?.requested == .pause) else { return false }
        pauseCancellation(id)
        return true
    }
    private func pauseCancellation(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].coldCancellationRecovery = true
        jobs[index].cancellationRecoveryRequired = true
        jobs[index].requested = .pause
        stopped(id, CancellationError())
    }
    private static func receiptProgress(_ result: Result, for job: Job) -> Progress? {
        if let progress = result.completedProgress { return progress }
        guard result.operations.count == 1, case .cloud(let record) = result.operations[0], let undo = record.undo else { return nil }
        if ["nativeMove", "nativeReplaceMove"].contains(undo.kind), undo.nativeAtomicMove?.version == 2,
           undo.nativeAtomicMove?.isDirectory == false, undo.current.content == ["": "file"] {
            // A metadata move completes one file without transferring a payload.
            return .init(phase: .verifying, bytes: 0, total: nil, files: 1, fileTotal: 1)
        }
        guard [.crossMove, .crossCopy].contains(job.request.kind),
              undo.current.content.count == 1, undo.current.content[""]?.hasPrefix("sha256:") == true else { return nil }
        // Reconciliation can return a verified receipt without an independent
        // progress tick. The receipt proves one file. Keep unknown byte totals.
        var progress = job.progress
        progress.phase = .verifying
        progress.bytes = progress.total ?? progress.bytes
        progress.files = 1
        progress.fileTotal = 1
        progress.destinationWork = nil
        return progress
    }
    private func finish(_ id: UUID, _ result: Result) throws {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { throw Failure.invalid }
        try validate(result, for: jobs[index].request)
        let receipt = Receipt(version: 1, id: id, request: try jobs[index].request.fingerprint(), result: result)
        do {
            try storage.write(try JSONEncoder().encode(receipt), name: id.uuidString + ".receipt.json",
                              maximum: 32 * 1024 * 1024, reportSpaceBeforePublication: true)
        } catch CommanderPrivateStore.Failure.spaceBeforePublication {
            failStore(CommanderPrivateStore.Failure.spaceBeforePublication)
            throw CommanderPrivateStore.Failure.spaceBeforePublication
        }
        if let progress = Self.receiptProgress(result, for: jobs[index]) { jobs[index].progress = progress }
        stopClock(index); jobs[index].state = .completed; jobs[index].requested = nil; jobs[index].archiveFailure()
        jobs[index].cancellationRecoveryRequired = nil; jobs[index].coldCancellationRecovery = nil
        if !storeFailed {
            do { try persist() } catch { failStore(error); throw error }
        }
        workers.removeValue(forKey: id)
        coordinator?.release(.init(owner: .cloud, id: id), retaining: jobs[index].request.coordinatedClaim)
        schedule()
    }
    private func stopped(_ id: UUID, _ error: Error) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        // A persisted verified receipt wins over a late cancellation or an
        // interrupted index update; no provider operation is replayed here.
        if let result = try? loadReceipt(jobs[index]) {
            stopClock(index); jobs[index].state = .completed; jobs[index].requested = nil
            jobs[index].archiveFailure()
            jobs[index].cancellationRecoveryRequired = nil; jobs[index].coldCancellationRecovery = nil
            if let progress = Self.receiptProgress(result, for: jobs[index]) { jobs[index].progress = progress }
        } else {
            stopClock(index)
            let command = jobs[index].requested
            if let recovery = error as? CancellationRecoveryRequired {
                let failure = HistoryFailure(recovery.underlying)
                jobs[index].state = Self.needsReconnect(failure) ? .paused : .failed
                jobs[index].cancellationRecoveryRequired = true
                jobs[index].failure = failure
            } else {
                let readback = error as? TransferTargetReadbackFailure
                let failure = error is CancellationError ? nil : HistoryFailure(readback?.underlying ?? error)
                let paused = command == .pause || storeFailed || Self.needsReconnect(failure)
                jobs[index].state = command == .cancel ? .cancelled : paused ? .paused : .failed
                jobs[index].failure = failure
                jobs[index].targetReadbackFailurePath = jobs[index].state == .failed ? readback?.relativePath : nil
            }
            jobs[index].requested = nil
        }
        workers.removeValue(forKey: id)
        coordinator?.release(.init(owner: .cloud, id: id), retaining:
            jobs[index].holdsReservation ? jobs[index].request.coordinatedClaim : nil)
        guard !storeFailed else { emit(); return }
        do { try persist() } catch { failStore(error); return }
        schedule()
    }
    private func stopClock(_ index: Int) {
        if let worker = workers[jobs[index].id] { jobs[index].elapsed = worker.elapsed + max(0, uptime() - worker.started) }
    }
    private func loadReceipt(_ job: Job) throws -> Result? {
        guard let data = try storage.read(job.id.uuidString + ".receipt.json", maximum: 32 * 1024 * 1024) else { return nil }
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.version == 1, receipt.id == job.id, receipt.request == (try job.request.fingerprint()),
              receipt.result.operations.count <= 1000 else { throw Failure.invalid }
        try validate(receipt.result, for: job.request)
        return receipt.result
    }
    /// Receipts are authorization-bearing history. Check their account and
    /// local destinations both before publication and on every reopen/read.
    /// Other operation kinds belong to the local queue and cannot be smuggled
    /// into a cloud checkpoint through a damaged or mismatched receipt.
    private func validate(_ result: Result, for request: Request) throws {
        guard !result.operations.isEmpty, result.operations.count <= 1000 else { throw Failure.invalid }
        if let progress = result.completedProgress {
            guard request.kind == .download, progress.valid, progress.phase == .verifying,
                  let total = progress.total, progress.bytes == total,
                  let files = progress.files, progress.fileTotal == files else { throw Failure.invalid }
        }
        func bound(_ endpoint: String, _ account: String) -> Bool {
            request.bindings.contains { $0.endpoint == endpoint && $0.account == account }
        }
        func writable(_ path: String) -> Bool {
            guard path.hasPrefix("/"), path != "/", !path.contains("\0"), !path.split(separator: "/").contains("..") else { return false }
            func canonical(_ raw: String) -> String {
                var value = raw
                for alias in ["/private/tmp", "/private/var", "/private/etc"] {
                    if value == alias || value.hasPrefix(alias + "/") { value = String(value.dropFirst("/private".count)); break }
                }
                while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
                return value.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            }
            let target = canonical(path)
            return request.local.filter(\.writing).contains { access in
                [access.path, access.physical].contains { raw in
                    let scope = canonical(raw)
                    return target == scope || target.hasPrefix(scope == "/" ? "/" : scope + "/")
                }
            }
        }
        func local(_ record: FileUndoRecord) throws {
            guard record.destination.isFileURL, writable(record.destination.path), record.quarantinedSource == nil,
                  record.replacedBackup.map({ $0.isFileURL && $0.path != "/" && record.hasVerifiedRecoveryProof }) != false
            else { throw Failure.invalid }
        }
        for operation in result.operations {
            switch operation {
            case .cloud(let record):
                guard record.createdAt.timeIntervalSinceReferenceDate.isFinite, record.failure == nil, record.failureKey == nil,
                      record.earlierTransferFailure == nil, record.status == nil else { throw Failure.invalid }
                if let undo = record.undo {
                    try undo.validate()
                    guard bound(undo.endpoint, undo.account) else { throw Failure.invalid }
                    if let source = undo.sourceRestore { guard bound(source.endpoint, source.account) else { throw Failure.invalid } }
                    if let source = undo.localSourceRestore { guard writable(source.original) else { throw Failure.invalid } }
                    if let copy = undo.localCopyUndo { try local(JSONDecoder().decode(FileUndoRecord.self, from: copy)) }
                }
            case .copy(let records):
                guard !records.isEmpty, records.count <= 1000 else { throw Failure.invalid }
                for record in records { try local(record) }
            default: throw Failure.invalid
            }
        }
    }
    private func persist() throws {
        // Keep the existing filename so old readers fail closed on version2,
        // rather than create a new empty queue and rediscover cancelled jobs.
        let data = try JSONEncoder().encode(Index(version: retirementEnabled ? 2 : 1, limit: limit, jobs: snapshot(),
            retiredFormat: retirementEnabled ? 2 : nil, retiredCount: retirementEnabled ? retirementCount : nil))
        try storage.write(data, name: "queue-v1.json", maximum: 4 * 1024 * 1024, reportSpaceBeforePublication: true)
        publishedIndexDigest = SHA256.hash(data: data)
    }
    private func emit() { changed?(snapshot(), effectiveLimit, storeFailed) }
    private func failStore(_ error: Error? = nil) {
        storeFailed = true
        storeSpaceRetryable = (error as? CommanderPrivateStore.Failure) == .spaceBeforePublication
        for id in workers.keys {
            if let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].requested != .cancel { jobs[index].requested = .pause }
            workers[id]?.task.cancel()
            workers[id]?.cancellationRead?.cancel()
        }
        emit()
    }
}

#endif
