import Foundation
import Darwin
import CryptoKit
#if os(macOS) || targetEnvironment(macCatalyst)

/// Durable local transfers; online providers keep their coordinated adapters.
final class DurableTransferQueue {
    enum State: String, Codable { case queued, running, paused, cancelled, failed, completed }
    enum DeletionCheckpoint { case afterRelocationBeforeProof, afterMutationBeforeReceipt, afterReceipt }
    private struct DestinationDirectoryChanged: Error {}

    struct DestinationDirectory: Codable, Sendable {
        let volume: String?
        let ntfsMount: String?
        let exFATMount: String?
        let device: dev_t
        let inode: ino_t
        let birthSeconds: Int
        let birthNanoseconds: Int

        var supportsQueuedRename: Bool {
            volume?.hasPrefix("ntfs:") == true || volume?.hasPrefix("smb:") == true
        }

        init(at url: URL, matching expectedVolume: String? = nil) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { throw DurableFileCopy.Failure.unsafePath }
            let identity = try NASExclusiveCopy.volume(url, matching: expectedVolume)
            let driveMounts = NASExclusiveCopy.localDriveMountRoots(at: url)
            volume = identity
            ntfsMount = identity?.hasPrefix("ntfs:") == true ? driveMounts.ntfs : nil
            exFATMount = driveMounts.exFAT
            device = info.st_dev
            inode = info.st_ino
            birthSeconds = info.st_birthtimespec.tv_sec
            birthNanoseconds = info.st_birthtimespec.tv_nsec
        }

        func verify(at url: URL) throws {
            let current = try Self(at: url, matching: volume)
            guard describesSameEntry(as: current) else { throw DestinationDirectoryChanged() }
        }

        func describesSameEntry(as other: Self) -> Bool {
            inode == other.inode && birthSeconds == other.birthSeconds &&
                birthNanoseconds == other.birthNanoseconds &&
                volume == other.volume && (volume != nil || device == other.device)
        }
    }

    struct DeletionIdentity: Codable, Equatable {
        let device: UInt64, inode: UInt64, kind: UInt32
        let size: Int64, seconds: Int64, nanoseconds: Int64
        func matchesAfterICloudDownload(_ other: Self) -> Bool {
            kind == UInt32(S_IFREG) && other.kind == kind &&
                DurableFileCopy.Identity(device: device, inode: inode, size: size, seconds: seconds, nanoseconds: nanoseconds)
                .matchesExceptForRoundedTimestamp(.init(device: other.device, inode: other.inode, size: other.size,
                                                        seconds: other.seconds, nanoseconds: other.nanoseconds))
        }
        static func read(_ info: stat) throws -> Self {
            let kind = UInt32(info.st_mode & S_IFMT)
            guard [UInt32(S_IFREG), UInt32(S_IFDIR), UInt32(S_IFLNK)].contains(kind) else { throw CocoaError(.fileWriteInvalidFileName) }
            return Self(device: UInt64(info.st_dev), inode: UInt64(info.st_ino), kind: kind, size: info.st_size,
                        seconds: Int64(info.st_mtimespec.tv_sec), nanoseconds: Int64(info.st_mtimespec.tv_nsec))
        }
        static func read(_ url: URL) throws -> Self {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return try read(info)
        }
    }
    static let extraNTFSChecksKey = "OpenCommander.extraNTFSChecks"

    struct Job: Codable {
        var extraNTFSChecks: Bool?
        var id = UUID()
        var source: String
        var destination: String
        var destinationDirectory: DestinationDirectory?
        var smbReplacementAlias: String?
        var selectedSource: SelectedFileIdentity?
        var staging: String?
        var supersededNTFSCheckpoint: String?
        var state: State = .queued
        var mayHaveStarted: Bool?
        var retainsRecoveryPaths: Bool {
            [.paused, .failed].contains(state) && (mayHaveStarted != false || staging != nil || cancellationPending)
        }
        var reservesDestinationName: Bool {
            switch state {
            case .completed, .cancelled: return false
            case .failed: return retainsRecoveryPaths
            default: return true
            }
        }
        var bytes: Int64 = 0
        var total: Int64 = 0
        // Optional for pre-existing queues; unknown is distinct from zero.
        var filesDone: Int?
        var filesTotal: Int?
        var created = Date()
        var compact = true
        var error: String?
        var failure: HistoryFailure?
        var errorKey: String?
        var targetReadbackFailurePath: String?
        var recoveryPath: String?
        var externalSynchronizationUnverified: Bool?
        var timestampsNotPreserved: Bool?
        var completionNotice: String? {
            guard state == .completed else { return nil }
            var notices: [String] = []
            if timestampsNotPreserved == true { notices.append(L10n.get("transfer_timestamps_not_preserved")) }
            if externalSynchronizationUnverified == true { notices.append(L10n.get("transfer_external_sync_unverified")) }
            if let supersededNTFSCheckpoint { notices.append(L10n.get("recovery_retained", supersededNTFSCheckpoint)) }
            return notices.isEmpty ? nil : notices.joined(separator: "\n")
        }
        var errorMessage: String? {
            // Keep persisted prior-attempt evidence, but do not present it as
            // a current failure after an explicit retry completed successfully.
            guard state != .completed else { return nil }
            if needsReconnect, state != .paused, state != .failed { return nil }
            let localizedError = errorKey.flatMap { key in
                L10n.strings["en"]?[key] == nil ? nil : L10n.get(key)
            }
            let legacyMessage = (errorKey != nil || error != nil) ? L10n.get("history_error_legacy") : nil
            let readOnlyDeletion = isDeletion && failure?.isReadOnlyFileSystem == true
            let transferFailure = failure?.transferMessage
            guard var message = (readOnlyDeletion ? transferFailure : localizedError) ?? transferFailure ?? legacyMessage else {
                return nil
            }
            if let path = failedTargetReadbackPath {
                if failure?.domain == NASExclusiveCopy.Failure.errorDomain,
                   failure?.code == NASExclusiveCopy.Failure.changedTarget.rawValue {
                    message = L10n.get("transfer_target_readback_failed")
                }
                message += "\n" + path
            }
            return recoveryPath.map { message + "\n" + L10n.get("recovery_retained", $0) } ?? message
        }
        var failedTargetReadbackPath: String? {
            guard state == .failed || (state == .paused && cancellationPending),
                  engine == "nas-exclusive", !needsReconnect else { return nil }
            return TransferTargetReadbackFailure.failedPath(targetReadbackFailurePath, in: destination)
        }
        var needsReconnect: Bool {
            errorKey == "transfer_nas_reconnect" || errorKey == "transfer_volume_reconnect"
        }
        var move: Bool?
        var replace: Bool?
        var renamesEntry: Bool?
        var retainedPublishedCopy: Bool?
        var engine: String?
        var backup: String?
        var quarantine: String?
        var elapsed: TimeInterval?
        var activeElapsedCheckpoint: TimeInterval?
        // Only set on UI snapshots. Never reuse a process uptime after reopening.
        var activeWorkerUptime: TimeInterval?
        var activeSince: Date?
        var lastActivity: Date?
        var workPhase: DurableFileCopy.WorkPhase?
        var plannedFiles: Int?
        var nasPlanningVolumes: NASExclusiveCopy.PlanningVolumes?
        var ntfsSourceMount: String?
        var ntfsTargetMount: String?
        var exFATSourceMount: String?
        var exFATTargetMount: String?
        var apfsOrHFSSourceMount: String?
        var apfsOrHFSTargetMount: String?
        var smbSourceMount: String?
        var smbTargetMount: String?
        var nfsSourceMount: String?
        var nfsTargetMount: String?
        fileprivate var localDriveMounts: [String] {
            [ntfsSourceMount, ntfsTargetMount, exFATSourceMount, exFATTargetMount,
             apfsOrHFSSourceMount, apfsOrHFSTargetMount].compactMap { $0 }
        }
        fileprivate var hasRecordedMount: Bool {
            !localDriveMounts.isEmpty ||
                smbSourceMount != nil || smbTargetMount != nil || nfsSourceMount != nil || nfsTargetMount != nil
        }
        var checkedBytes: Int64?
        var checkingTotal: Int64?
        var checkingEntries: Bool?
        var checkingReceipt: Bool?
        var directoryCheck: TransferDirectoryCheck?
        // Live presentation only. This uptime belongs to the current worker.
        var directoryCheckUptime: TimeInterval?
        // A cancelled NAS operation can have a committed, unacknowledged move.
        // Keep this intent retryable until its engine verifies the final fate.
        var nasCancelPending: Bool?
        // Keep the established persisted keys for private stages. They now
        // also cover directory transactions that have not published a target.
        var fileCancelPending: Bool?
        var filePayloadDiscarded: Bool?
        var cancellationPending: Bool { nasCancelPending == true || fileCancelPending == true }
        var canReconcileCancellation: Bool { staging != nil && ["nas-exclusive", "file", "tree"].contains(engine ?? "") }
        mutating func markCancellationPending() {
            if engine == "nas-exclusive" { nasCancelPending = true }
            if engine == "file" || engine == "tree" { fileCancelPending = true }
        }
        var requestedControl: String?
        var controlRequestedAt: Date?
        // Presentation-only annotation, recalculated from the authoritative
        // queue on each emission. Never a source of scheduler decisions.
        var completionRecord: Data?
        var historyCommitted: Bool?
        var waitingForReservedPaths: Bool?
        var blockingTransferIDs: [String]?
        var reservationSnapshot: Data?
        var preparingPaths: Bool?
        var destinationSelectionPending: Bool?
        var deletionBatchID: UUID?
        var deleteToTrash: Bool?
        // Missing on pre-731 jobs. Never relocate or reinterpret an existing stage.
        var centralizedDeletion: Bool?
        var deletionIdentity: DeletionIdentity?
        var forgetLocationAfterDeletion: Bool?
        var deletionProof: Data?
        var deletionRelocationProof: Data?
        var deletionProofUsesSMBIdentity: Bool?
        var deletionProofPending: Bool?
        var isDeletion: Bool { deleteToTrash != nil }
        var displayName: String {
            (isDeletion ? L10n.get("transfer_delete_title") + ": " : "") + URL.nativeFileURL(source).lastPathComponent
        }
        var routeDescription: String {
            let route = source + " → " + (isDeletion && state != .completed ? L10n.get(deleteToTrash == true ? "trash" : "transfer_delete_recovery") : destination)
            if state == .cancelled, let recoveryPath {
                return route + "\n" + L10n.get("recovery_retained", recoveryPath)
            }
            return route
        }
        var canForget: Bool {
            [.completed, .cancelled].contains(state) && !(engine == "nas-exclusive" && state != .completed && filePayloadDiscarded != true) &&
                (state != .completed || historyCommitted == true)
        }
        var isChecking: Bool { state == .running && (workPhase == .checkingPartial || workPhase == .verifying) }
        // A saved prefix is only part of a copy. Its verification percentage
        // belongs in Details, just like a tree's per-file verification.
        private var verifiesIndividualEntries: Bool { engine == "tree" || engine == "nas-exclusive" }
        var showsOverallProgress: Bool { verifiesIndividualEntries || (isChecking && workPhase == .checkingPartial) }
        var checkingFraction: Float {
            let expected = checkingTotal ?? 0
            return expected > 0 ? Float(max(0, min(checkedBytes ?? 0, expected))) / Float(expected) : 0
        }
        var progressFraction: Float {
            if state == .completed { return 1 }
            let fraction: Float
            if isChecking && !showsOverallProgress {
                fraction = checkingFraction
            } else if total > 0 {
                fraction = Float(max(0, min(bytes, total))) / Float(total)
            } else if let filesDone, let filesTotal, filesTotal > 0 {
                fraction = Float(max(0, min(filesDone, filesTotal))) / Float(filesTotal)
            } else {
                fraction = 0
            }
            // The card reserves 100% for completion. Details can still
            // report that every byte in the verification phase was checked.
            return min(0.99, fraction)
        }
        var statusKey: String {
            if cancellationPending, state == .paused || state == .failed { return "transfer_cancel_recovery" }
            if state == .queued, waitingForReservedPaths == true { return "transfer_waiting_paths" }
            if state == .queued, preparingPaths == true { return "transfer_preparing_paths" }
            if state == .queued, deletionProofPending == true { return "transfer_delete_preparing" }
            if state == .cancelled, (filePayloadDiscarded == true && recoveryPath == nil) ||
                (staging == nil && recoveryPath == nil && backup == nil && quarantine == nil) {
                return "transfer_cancelled_no_data"
            }
            if state == .running, let requestedControl { return requestedControl == "pause" ? "transfer_pausing" : "transfer_cancelling" }
            if state == .running, isDeletion { return "transfer_deleting" }
            if isChecking && checkingReceipt == true { return "transfer_phase_verifying_receipt" }
            if isChecking && verifiesIndividualEntries { return "transfer_phase_" + (workPhase == .verifying ? "verifying_data" : "checking_data") }
            if state == .running, let workPhase, workPhase != .copying { return "transfer_phase_" + workPhase.rawValue }
            if state == .running && renamesEntry == true { return "rename_title" }
            return state == .running && move == true ? "transfer_moving" : "transfer_" + state.rawValue
        }
    }
    private struct Store: Codable { var version = 1; var limit: Int; var jobs: [Job] }
    private final class Signal {
        let startedAt: TimeInterval
        var directoryCheckUptime: TimeInterval? // Transfer queue only.
        private let lock = NSLock()
        private var value = DurableFileCopy.Control.proceed
        private let checkpoint: (() -> Void)?
        init(startedAt: TimeInterval, checkpoint: (() -> Void)? = nil) {
            self.startedAt = startedAt; self.checkpoint = checkpoint
        }
        func set(_ value: DurableFileCopy.Control) {
            lock.lock(); defer { lock.unlock() }
            // Cancellation is terminal for this worker. A delayed UI action
            // must never turn an accepted cancellation back into copying.
            guard self.value != .cancel else { return }
            self.value = value
        }
        func get() -> DurableFileCopy.Control {
            lock.lock(); defer { lock.unlock() }; return value
        }
        func atCheckpoint() -> DurableFileCopy.Control {
            checkpoint?()
            return get()
        }
    }
    private let serial = DispatchQueue(label: "OpenCommander.DurableTransferQueue")
    private let workers = DispatchQueue(label: "OpenCommander.DurableTransferWorkers", qos: .utility, attributes: .concurrent)
    private let storeURL: URL
    private let uptime: () -> TimeInterval
    private var privateStageDirectory: URL? { physicalDirectory(storeURL.deletingLastPathComponent()) }

    private func physicalDirectory(_ url: URL) -> URL? {
        // Foundation can rewrite /private/tmp to /tmp, a symlink that the journal rejects.
        guard url.isFileURL, let path = realpath(url.path, nil) else { return nil }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }

    func supportsSyncedDestination(_ target: URL) -> Bool {
        syncedStage(for: target) != nil
    }

    private func syncedStage(for target: URL) -> URL? {
        guard let stage = privateStageDirectory, let target = physicalDirectory(target),
              DurableTreeTransfer.supportsPrivateStage(at: stage, targetParent: target) else { return nil }
        return stage
    }
    private var jobs: [Job] = []
    private struct ClaimSnapshot: Codable {
        let source: String
        let destination: String
        let moving: Bool
        let deleting: Bool
        let local: CommanderLocalReservation
        var claim: CommanderTransferCoordinator.Claim { .init(local: local) }
        init(job: Job, claim: CommanderTransferCoordinator.Claim) {
            source = job.source; destination = job.destination; moving = job.move == true
            deleting = job.isDeletion; local = claim.local
        }
        func matches(_ job: Job) -> Bool {
            source == job.source && destination == job.destination && moving == (job.move == true) && deleting == job.isDeletion &&
                local.coversLexical(reading: moving || deleting ? [] : [source], writing: moving || deleting ? [source, destination] : [destination])
        }
    }
    private var claimSnapshots: [UUID: ClaimSnapshot] = [:]
    private struct ClaimPreparation { let token: UUID; let job: Job; let execution: Bool }
    private var claimPreparations: [UUID: ClaimPreparation] = [:]
    private var destinationPreparations: [UUID: UUID] = [:]
    private var executionClaimsReady = Set<UUID>()
    private var claimsAwaitingCoordinatorChange = Set<UUID>()
    private let claimWorkers = DispatchQueue(label: "OpenCommander.PathPreparation", qos: .utility, attributes: .concurrent)
    private var signals: [UUID: Signal] = [:]
    private var deletionProofSignals: [UUID: Signal] = [:]
    private let deletionProofWorker = DispatchQueue(label: "OpenCommander.DeletionProofs", qos: .utility)
    private var limit = 2
    private var pendingLimit: Int?
    private let coordinator: CommanderTransferCoordinator?
    private var coordinatorRegistered = false
    private var storeFailure: Error?
    private var publishedStoreDigest: Data?
    private struct StoreWriteFailure: Error, CustomNSError {
        let code: POSIXErrorCode
        init(_ code: Int32) { self.code = POSIXErrorCode(rawValue: code) ?? .EIO }
        static var errorDomain: String { NSPOSIXErrorDomain }
        var errorCode: Int { Int(code.rawValue) }
        var retryable: Bool { code == .ENOSPC || code == .EDQUOT }
    }
    private var admissionFailure: String?
    private var foregroundOperationActive = false
    private var foregroundIndependentDeletions: CommanderLocalReservation?
    private let claimResolutionCheckpoint: ((Job) -> Void)?
    private let destinationSelectionCheckpoint: ((Job) -> Void)?
    private let storePublicationCheckpoint: (() throws -> Void)?
    private let controlCheckpoint: ((Job) -> Void)?
    private let activityCheckpoint: ((Job, DurableFileCopy.Activity) -> Void)?
    private let sourceRetainedCheckpoint: ((Job) -> Void)?
    private let completionCheckpoint: ((Job) throws -> Void)?
    private let receiptVerifiedCheckpoint: ((Job) -> Void)?
    private let deletionHandler: ((URL, Bool, UUID) throws -> URL)?
    private let deletionCheckpoint: ((Job, DeletionCheckpoint) -> Void)?
    // The first UI snapshot includes historical failures. Seed from the journal
    // before scheduling so even a new failure in the first callback is reported.
    struct FailureTracker {
        private var failed = Set<UUID>()

        mutating func observe(_ jobs: [Job]) -> Job? {
            let first = jobs.first { $0.state == .failed && !failed.contains($0.id) }
            failed = Set(jobs.lazy.filter { $0.state == .failed }.map(\.id))
            return first
        }
    }
    private(set) var initialFailureTracker = FailureTracker()

    var changed: (([Job], Int, String?) -> Void)?

    init(directory: URL, coordinator: CommanderTransferCoordinator? = nil, controlCheckpoint: ((Job) -> Void)? = nil,
         deletionHandler: ((URL, Bool, UUID) throws -> URL)? = nil,
         deletionCheckpoint: ((Job, DeletionCheckpoint) -> Void)? = nil,
         activityCheckpoint: ((Job, DurableFileCopy.Activity) -> Void)? = nil,
         sourceRetainedCheckpoint: ((Job) -> Void)? = nil,
         completionCheckpoint: ((Job) throws -> Void)? = nil,
         claimResolutionCheckpoint: ((Job) -> Void)? = nil,
         destinationSelectionCheckpoint: ((Job) -> Void)? = nil,
         storePublicationCheckpoint: (() throws -> Void)? = nil,
         receiptVerifiedCheckpoint: ((Job) -> Void)? = nil,
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
        self.coordinator = coordinator
        self.claimResolutionCheckpoint = claimResolutionCheckpoint
        self.destinationSelectionCheckpoint = destinationSelectionCheckpoint
        self.storePublicationCheckpoint = storePublicationCheckpoint
        self.controlCheckpoint = controlCheckpoint
        self.activityCheckpoint = activityCheckpoint
        self.sourceRetainedCheckpoint = sourceRetainedCheckpoint
        self.completionCheckpoint = completionCheckpoint
        self.receiptVerifiedCheckpoint = receiptVerifiedCheckpoint
        self.deletionHandler = deletionHandler
        self.deletionCheckpoint = deletionCheckpoint
        storeURL = directory.appendingPathComponent("copy-jobs-v1.json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            if FileManager.default.fileExists(atPath: storeURL.path) {
                let data = try Data(contentsOf: storeURL)
                guard data.count <= 4 * 1024 * 1024 else { throw DurableFileCopy.Failure.invalidJournal }
                let stored = try JSONDecoder().decode(Store.self, from: data)
                guard stored.version == 1, (1...4).contains(stored.limit), stored.jobs.count <= 1000,
                    Set(stored.jobs.map(\.id)).count == stored.jobs.count,
                    stored.jobs.allSatisfy({ job in
                        guard job.source.hasPrefix("/"), job.destination.hasPrefix("/"),
                              !job.source.contains("\0"), !job.destination.contains("\0") else { return false }
                        if let alias = job.smbReplacementAlias {
                            guard job.replace == true, !job.isDeletion,
                                  job.destinationDirectory?.volume?.hasPrefix("smb:") == true,
                                  NASExclusiveCopy.matchesSMBReplacementAlias(alias, targetName: URL.nativeFileURL(job.destination).lastPathComponent) else { return false }
                        }
                        if job.renamesEntry == true {
                            guard job.move == true, job.replace != true, !job.isDeletion,
                                  job.selectedSource != nil, job.destinationSelectionPending != true,
                                  job.destinationDirectory?.supportsQueuedRename == true,
                                  SafeFileOperations.distinctNamesInSameDirectory(URL.nativeFileURL(job.source),
                                                                    URL.nativeFileURL(job.destination)) else { return false }
                        }
                        if let old = job.supersededNTFSCheckpoint {
                            let path = URL.nativeFileURL(old)
                            let destination = URL.nativeFileURL(job.destination)
                            let name = path.lastPathComponent
                            guard job.engine == "nas-exclusive", job.staging != nil, job.ntfsTargetMount != nil,
                                  ((job.move != true && job.replace != true) || name.hasPrefix(".OpenCommanderJob-")),
                                  !job.isDeletion, old.hasPrefix("/"), !old.contains("\0"),
                                  [".OpenCommanderTransfer-", ".OpenCommanderJob-"].contains(where: { prefix in
                                      name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
                                  }),
                                  path.deletingLastPathComponent().path == destination.deletingLastPathComponent().path else {
                                return false
                            }
                        }
                        if let planningVolumes = job.nasPlanningVolumes {
                            guard planningVolumes.usesSMB, job.staging == nil, !job.isDeletion,
                                  job.destinationSelectionPending != true else { return false }
                        }
                        guard [job.ntfsSourceMount, job.exFATSourceMount, job.apfsOrHFSSourceMount].compactMap({ $0 }).count <= 1,
                              [job.ntfsTargetMount, job.exFATTargetMount, job.apfsOrHFSTargetMount].compactMap({ $0 }).count <= 1
                        else { return false }
                        // NTFS and exFAT endpoints can be pinned on admission, before
                        // Keep Both has necessarily selected the destination name.
                        let pendingNTFSTargetIsBound = job.ntfsTargetMount != nil &&
                            job.ntfsTargetMount == job.destinationDirectory?.ntfsMount &&
                            job.destinationDirectory?.volume?.hasPrefix("ntfs:") == true
                        let pendingExFATTargetIsBound = job.exFATTargetMount != nil &&
                            job.exFATTargetMount == job.destinationDirectory?.exFATMount
                        let localDriveEndpoints = [(job.ntfsSourceMount, job.source, job.selectedSource != nil),
                                                   (job.ntfsTargetMount, job.destination, pendingNTFSTargetIsBound),
                                                   (job.exFATSourceMount, job.source, false),
                                                   (job.exFATTargetMount, job.destination, pendingExFATTargetIsBound),
                                                   (job.apfsOrHFSSourceMount, job.source, false),
                                                   (job.apfsOrHFSTargetMount, job.destination, false)]
                        for (mount, endpoint, boundBeforeSelection) in localDriveEndpoints {
                            guard let mount else { continue }
                            guard !job.isDeletion, job.destinationSelectionPending != true || boundBeforeSelection,
                                  job.staging == nil || ["file", "tree", "nas-exclusive"].contains(job.engine ?? ""),
                                  mount.hasPrefix("/"), mount != "/", !mount.contains("\0"),
                                  !mount.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                                  Self.reservationPath(endpoint).hasPrefix(Self.reservationPath(mount) + "/") else { return false }
                        }
                        for (mount, endpoint) in [(job.nfsSourceMount, job.source), (job.nfsTargetMount, job.destination)] {
                            guard let mount else { continue }
                            guard job.engine == "nas-exclusive", job.staging != nil, mount.hasPrefix("/"),
                                  mount != "/", !mount.contains("\0"),
                                  Self.reservationPath(endpoint).hasPrefix(Self.reservationPath(mount) + "/") else { return false }
                        }
                        for (mount, endpoint) in [(job.smbSourceMount, job.source), (job.smbTargetMount, job.destination)] {
                            guard let mount else { continue }
                            guard !job.isDeletion, job.destinationSelectionPending != true,
                                  job.staging == nil || job.engine == "nas-exclusive", mount.hasPrefix("/"),
                                  mount != "/", !mount.contains("\0"), mount.utf8.count <= 4096,
                                  !mount.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                                  Self.reservationPath(endpoint).hasPrefix(Self.reservationPath(mount) + "/") else { return false }
                        }
                        return job.destinationSelectionPending != true ||
                            (job.staging == nil && job.engine == nil && !job.isDeletion && job.replace != true &&
                             job.state != .running && job.state != .completed)
                    }) else { throw DurableFileCopy.Failure.invalidJournal }
                for job in stored.jobs {
                    if let data = job.reservationSnapshot {
                        guard data.count <= 512 * 1024 else { throw DurableFileCopy.Failure.invalidJournal }
                        let claim = try JSONDecoder().decode(ClaimSnapshot.self, from: data)
                        guard claim.matches(job) else { throw DurableFileCopy.Failure.invalidJournal }
                        claimSnapshots[job.id] = claim
                    }
                }
                publishedStoreDigest = Data(SHA256.hash(data: data))
                limit = stored.limit
                _ = initialFailureTracker.observe(stored.jobs)
                jobs = stored.jobs.map { job in
                    var recovered = job
                    if [.running, .queued].contains(job.state) {
                        recovered.state = .paused
                        let previousInterval = job.activeElapsedCheckpoint ?? job.activeSince.map {
                            (job.lastActivity ?? $0).timeIntervalSince($0)
                        }
                        if let previousInterval, previousInterval.isFinite {
                            recovered.elapsed = (job.elapsed ?? 0) + max(0, previousInterval)
                        }
                        recovered.activeSince = nil
                        recovered.plannedFiles = nil
                    }
                    recovered.activeElapsedCheckpoint = nil
                    recovered.activeWorkerUptime = nil
                    // A transfer worker persists its stage before copying or
                    // publishing data. Preserve Cancel if it stopped earlier.
                    if job.state == .running, job.requestedControl == "cancel", !job.isDeletion,
                       job.staging == nil, job.engine == nil, job.bytes == 0, job.completionRecord == nil,
                       !job.cancellationPending, job.recoveryPath == nil, job.backup == nil, job.quarantine == nil {
                        recovered.state = .cancelled
                    }
                    if recovered.engine == "nas-exclusive", recovered.staging != nil,
                       (job.state == .running && job.requestedControl == "cancel") ||
                       (recovered.move == true && recovered.state == .cancelled && recovered.nasCancelPending == nil) {
                        recovered.state = .paused; recovered.nasCancelPending = true
                    }
                    if recovered.engine == "file" || recovered.engine == "tree", recovered.staging != nil,
                       job.state == .running, job.requestedControl == "cancel" {
                        recovered.state = .paused; recovered.fileCancelPending = true
                    }
                    recovered.requestedControl = nil; recovered.controlRequestedAt = nil; recovered.preparingPaths = nil
                    recovered.workPhase = nil; recovered.checkedBytes = nil; recovered.checkingTotal = nil; recovered.checkingEntries = nil; recovered.checkingReceipt = nil
                    recovered.directoryCheck = nil; recovered.directoryCheckUptime = nil
                    if recovered.isDeletion, recovered.deletionProof == nil, recovered.staging == nil,
                       ![.completed, .cancelled].contains(recovered.state) { recovered.deletionProofPending = true }
                    return recovered
                }
                try persist()
            }
        } catch { storeFailure = error }
        publishReservations()
        coordinator?.setLimit(limit)
        if storeFailure == nil { registerCoordinatorIfNeeded() }
    }
    deinit { coordinator?.unregister(.local) }
    private func registerCoordinatorIfNeeded() {
        guard let coordinator, !coordinatorRegistered else { return }
        coordinatorRegistered = true
        coordinator.register(.local) { [weak self] in self?.reconsider() }
    }
    func reconsider() { serial.async {
        self.claimsAwaitingCoordinatorChange.removeAll()
        self.schedule(); self.emit()
    } }
    func windowCloseStatus(_ completion: @escaping (_ active: Bool, _ saveFailed: Bool) -> Void) {
        serial.async {
            let active = !self.signals.isEmpty || !self.deletionProofSignals.isEmpty ||
                self.jobs.contains { $0.state == .running || $0.state == .queued }
            let saveFailed = self.storeFailure != nil
            DispatchQueue.main.async { completion(active, saveFailed) }
        }
    }
    private func coordinatedClaim(_ job: Job) -> CommanderTransferCoordinator.Claim {
        guard let snapshot = claimSnapshots[job.id], snapshot.matches(job) else { return .init(local: .unresolved) }
        return snapshot.claim
    }
    private static func resolveClaim(_ job: Job) -> CommanderTransferCoordinator.Claim {
        let source = URL(fileURLWithPath: job.source, isDirectory: false)
        let destination = URL(fileURLWithPath: job.destination, isDirectory: false)
        return .init(local: CommanderLocalReservation(
            reading: job.move == true || job.isDeletion ? [] : [source],
            writing: job.move == true || job.isDeletion ? [source, destination] : [destination]))
    }
    private static func reconnectReason(_ job: Job, mountedRoots: Set<String>?) -> String? {
        guard let mountedRoots, job.hasRecordedMount else { return nil }
        if job.localDriveMounts.contains(where: { !mountedRoots.contains($0) }) {
            return "transfer_volume_reconnect"
        }
        let network = [job.smbSourceMount, job.smbTargetMount, job.nfsSourceMount, job.nfsTargetMount]
        if network.compactMap({ $0 }).contains(where: { !mountedRoots.contains($0) }) {
            return "transfer_nas_reconnect"
        }
        return nil
    }
    private func prepareClaim(_ job: Job, execution: Bool) {
        guard coordinator != nil, claimPreparations[job.id] == nil,
              claimPreparations.count + destinationPreparations.count < 32 else { return }
        let preparation = ClaimPreparation(token: UUID(), job: job, execution: execution)
        claimPreparations[job.id] = preparation
        let checkpoint = claimResolutionCheckpoint
        // No filesystem calls on the scheduler or UI thread. Keep at most32
        // metadata preparations, separate from the global copy-worker slots.
        claimWorkers.async { [weak self] in
            checkpoint?(job)
            let resolved = Self.resolveClaim(job)
            self?.serial.async { [weak self] in
                guard let self, self.claimPreparations[job.id]?.token == preparation.token else { return }
                self.claimPreparations.removeValue(forKey: job.id)
                guard let index = self.jobs.firstIndex(where: { $0.id == job.id }),
                      ![.completed, .cancelled].contains(self.jobs[index].state),
                      ClaimSnapshot(job: job, claim: resolved).matches(self.jobs[index]) else {
                    self.schedule(); self.emit(); return
                }
                if self.jobs[index].hasRecordedMount,
                   Self.reconnectReason(self.jobs[index], mountedRoots: NASExclusiveCopy.cachedMountRoots()) != nil {
                    // A disappearing mount can expose a bare local path
                    // while an outstanding alias lookup is still returning.
                    self.schedule(); self.emit(); return
                }
                let claim = self.claimSnapshots[job.id].map { $0.claim.merging(resolved) } ?? resolved
                let snapshot = ClaimSnapshot(job: self.jobs[index], claim: claim)
                do {
                    let data = try JSONEncoder().encode(snapshot)
                    guard data.count <= 512 * 1024 else { throw DurableFileCopy.Failure.invalidJournal }
                    self.claimSnapshots[job.id] = snapshot
                    self.jobs[index].reservationSnapshot = data
                    // A pause/cancel that arrived during stat never starts a
                    // worker. A queued continuation still needs the current
                    // coordinator grant; a refused grant consumes this result.
                    if preparation.execution, self.jobs[index].state == .queued {
                        self.executionClaimsReady.insert(job.id)
                    }
                    self.commitAndSchedule()
                } catch { self.storeFailure = error; self.emit() }
            }
        }
    }
    private func acquirePreparedClaim(_ job: Job) -> Bool {
        guard let coordinator else { return true }
        guard !claimsAwaitingCoordinatorChange.contains(job.id), coordinator.activeCount < coordinator.limit else { return false }
        guard executionClaimsReady.remove(job.id) != nil else { prepareClaim(job, execution: true); return false }
        let acquired = coordinator.acquire(.init(owner: .local, id: job.id), claim: coordinatedClaim(job))
        if !acquired { claimsAwaitingCoordinatorChange.insert(job.id) }
        return acquired
    }
    private func publishReservations() {
        let live = Set(jobs.map(\.id))
        claimSnapshots = claimSnapshots.filter { live.contains($0.key) }
        claimsAwaitingCoordinatorChange = claimsAwaitingCoordinatorChange.intersection(live)
        executionClaimsReady = executionClaimsReady.filter { id in jobs.contains { $0.id == id && $0.state == .queued } }
        let queued = jobs.filter { $0.state == .queued }
        let prepared = queued.compactMap { job -> (UUID, CommanderTransferCoordinator.Claim)? in
            guard let snapshot = claimSnapshots[job.id], snapshot.matches(job) else { return nil }
            return (job.id, snapshot.claim)
        }
        coordinator?.publish(.local, claims: Dictionary(uniqueKeysWithValues: jobs.filter(\.retainsRecoveryPaths)
            .map { ($0.id, coordinatedClaim($0)) }), queued: Set(queued.map(\.id)),
            preparedQueued: Dictionary(uniqueKeysWithValues: prepared))
    }
    private func releaseCoordinatedWorker(_ id: UUID) {
        let retained = jobs.first { $0.id == id && $0.retainsRecoveryPaths }.map { coordinatedClaim($0) }
        coordinator?.release(.init(owner: .local, id: id), retaining: retained)
    }
    private func workerEnded(_ id: UUID) {
        signals.removeValue(forKey: id)
        releaseCoordinatedWorker(id)
    }
    func refresh() { serial.async { self.emit() } }
    /// Retry a temporary space failure against the same private queue file.
    /// Invalid startup data and a replaced journal remain closed to writes.
    func retryPersistence() {
        serial.async {
            guard (self.storeFailure as? StoreWriteFailure)?.retryable == true else { self.emit(); return }
            let previousLimit = self.limit
            do {
                guard try self.currentStoreDigest() == self.publishedStoreDigest else {
                    throw DurableFileCopy.Failure.invalidJournal
                }
                self.limit = self.pendingLimit ?? previousLimit
                try self.persist(retrying: true)
                self.pendingLimit = nil
                self.storeFailure = nil
                self.coordinator?.setLimit(self.limit)
                self.registerCoordinatorIfNeeded()
                self.schedule()
            } catch { self.limit = previousLimit; self.storeFailure = error }
            self.emit()
        }
    }

    private func currentStoreDigest() throws -> Data? {
        let fd = open(storeURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw DurableFileCopy.Failure.invalidJournal }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_mode & 0o077 == 0, info.st_size >= 0, info.st_size <= 4 * 1024 * 1024,
              let bytes = try handle.read(upToCount: Int(info.st_size) + 1), bytes.count == Int(info.st_size) else {
            throw DurableFileCopy.Failure.invalidJournal
        }
        return Data(SHA256.hash(data: bytes))
    }
    /// A foreground action has already checked the running queue's paths. Keep
    /// paused/new jobs from starting underneath it via the still-visible panel.
    /// Existing independent workers continue; release schedules queued work.
    func setForegroundOperationActive(_ active: Bool, independentDeletions: CommanderLocalReservation? = nil) {
        serial.async {
            self.foregroundOperationActive = active
            self.foregroundIndependentDeletions = active ? independentDeletions : nil
            self.commitAndSchedule()
        }
    }
    /// UI mutations must not invalidate an active queued copy or move. Check
    /// against the authoritative queue, not a delayed display snapshot.
    func conflicts(reading: [URL] = [], writing: [URL] = []) -> Bool {
        func path(_ url: URL) -> String {
            url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).standardizedFileURL.path
        }
        let requests = reading.map { (path($0), false) } + writing.map { (path($0), true) }
        return serial.sync {
            jobs.contains { job in
                requests.contains { requested, write in Self.pathConflicts(requested: requested, writing: write, job: job) }
            }
        }
    }
    func conflicts(with reservation: CommanderLocalReservation) -> Bool {
        serial.sync {
            reservation.conflicts { path, writing in
                jobs.contains { Self.pathConflicts(requested: path, writing: writing, job: $0) }
            }
        }
    }
    static func pathConflicts(requested: String, writing: Bool, job: Job) -> Bool {
        guard job.state == .running || job.state == .queued || job.retainsRecoveryPaths else { return false }
        let requested = CommanderLocalReservation.normalized(reservationPath(requested))
        func family(_ path: String) -> String {
            path.replacingOccurrences(of: #"(?: \([0-9]+\))+(?=\.[^./]+$|$)"#, with: "", options: .regularExpression)
        }
        func related(_ a: String, _ b: String) -> Bool { a == b || a == "/" || b == "/" || a.hasPrefix(b + "/") || b.hasPrefix(a + "/") }
        return [(job.source, job.move == true), (job.destination, true)].contains { reserved, otherWrite in
            let reserved = CommanderLocalReservation.normalized(reservationPath(reserved))
            return (writing || otherWrite) && (related(requested, reserved) || related(family(requested), family(reserved)))
        }
    }
    /// Comparison only: never rewrite stored file identities/journal paths.
    /// Catalyst can standardize a live URL to /tmp while its persisted queue
    /// path remains /private/tmp. Both spellings reserve the same object.
    static func reservationPath(_ raw: String) -> String {
        var path = raw
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        for alias in ["/private/tmp", "/private/var", "/private/etc"] {
            if path == alias || path.hasPrefix(alias + "/") { return String(path.dropFirst("/private".count)) }
        }
        return path
    }
    func setLimit(_ value: Int) {
        serial.async {
            guard (1...4).contains(value) else { return }
            let previousLimit = self.limit
            do {
                if let failure = self.storeFailure { throw failure }
                guard value != previousLimit else { self.emit(); return }
                self.limit = value
                try self.persist()
                self.coordinator?.setLimit(value)
                self.schedule()
            } catch {
                self.limit = previousLimit
                self.storeFailure = error
                if (error as? StoreWriteFailure)?.retryable == true { self.pendingLimit = value }
            }
            self.emit()
        }
    }
    func enqueue(source: URL, destination: URL, move: Bool = false, replace: Bool = false, renamesEntry: Bool = false,
                 resumeMatchingIntent: Bool = false, selectedSource: SelectedFileIdentity? = nil,
                 preparedDirectory: DestinationDirectory? = nil,
                 existingSelected: ((UUID) -> Void)? = nil) {
        let capturedDirectory = preparedDirectory ?? (try? DestinationDirectory(
            at: destination.deletingLastPathComponent().resolvingSymlinksInPath()))
        let replacementDestination: Result<(URL, String?), Error> = Result {
            guard replace, let volume = capturedDirectory?.volume else { return (destination, nil) }
            if volume.hasPrefix("ntfs:") { return (try Self.exactNTFSReplacementDestination(destination), nil) }
            if volume.hasPrefix("smb:") { return try Self.exactSMBReplacementDestination(destination) }
            return (destination, nil)
        }
        let ntfsMount = selectedSource == nil ? nil : NASExclusiveCopy.ntfsMountRoot(at: source.deletingLastPathComponent())
        let boundSource = ntfsMount == nil ? selectedSource : selectedSource?.bindingNTFSVolume(at: source)
        serial.async {
            guard self.storeFailure == nil else { self.emit(); return }
            // Repeating Copy/Move is a retry of the same unfinished intent,
            // not another KeepBoth copy queued behind its own partial stage.
            // Match the destination directory, since a prior KeepBoth decision
            // may already have selected a different final leaf name.
            if resumeMatchingIntent, let capturedDirectory, let index = self.matchingIntent(source: source,
                destinationParent: destination.deletingLastPathComponent(), directory: capturedDirectory,
                move: move, selectedSource: boundSource) {
                let id = self.resumeIntents(at: [index], binding: capturedDirectory, sources: [boundSource])[0]
                DispatchQueue.main.async { existingSelected?(id) }
                return
            }
            guard self.jobs.count < 1000 else {
                self.admissionFailure = "transfer_queue_full"; self.emit(); return
            }
            guard let destinationDirectory = capturedDirectory else {
                self.admissionFailure = "target_not_writable"
                self.emit()
                return
            }
            if renamesEntry {
                guard move, !replace, !resumeMatchingIntent, boundSource != nil,
                      destinationDirectory.supportsQueuedRename,
                      SafeFileOperations.distinctNamesInSameDirectory(source, destination) else {
                    self.admissionFailure = "rename_invalid_name"
                    self.emit()
                    return
                }
            }
            let resolved: (url: URL, alias: String?)
            do { resolved = try replacementDestination.get() }
            catch { self.admissionFailure = HistoryFailure(error).message; self.emit(); return }
            let admittedDestination = resolved.url
            var job = Job(source: source.path, destination: admittedDestination.path, destinationDirectory: destinationDirectory,
                          selectedSource: boundSource, mayHaveStarted: false, move: move, replace: replace)
            job.extraNTFSChecks = UserDefaults.standard.bool(forKey: Self.extraNTFSChecksKey)
            job.ntfsSourceMount = ntfsMount
            if let targetMount = destinationDirectory.ntfsMount,
               Self.reservationPath(admittedDestination.path).hasPrefix(Self.reservationPath(targetMount) + "/") {
                job.ntfsTargetMount = targetMount
            }
            if let targetMount = destinationDirectory.exFATMount,
               Self.reservationPath(admittedDestination.path).hasPrefix(Self.reservationPath(targetMount) + "/") {
                job.exFATTargetMount = targetMount
            }
            job.smbReplacementAlias = resolved.alias
            job.renamesEntry = renamesEntry ? true : nil
            if !replace && !renamesEntry { job.destinationSelectionPending = true }
            self.admissionFailure = nil
            self.jobs.append(job)
            self.commitAndSchedule()
        }
    }

    private static func exactSMBReplacementDestination(_ requested: URL) throws -> (URL, String?) {
        let directory = requested.deletingLastPathComponent()
        let basename = requested.lastPathComponent
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        let names = try NativeDirectoryContents.names(in: fd, maximumCount: nil)
        if names.contains(where: { $0.utf8.elementsEqual(basename.utf8) }) { return (requested, nil) }
        let candidates = names.filter { NASExclusiveCopy.matchesSMBReplacementAlias(basename, targetName: $0) }
        var selected = stat()
        var lookupName = basename
        if fstatat(fd, lookupName, &selected, AT_SYMLINK_NOFOLLOW) != 0 {
            let initialError = errno
            guard initialError == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: initialError) ?? .EIO) }
            // The requested name may be composed on the source volume. SMB
            // can expose only its decomposed spelling to the macOS client.
            lookupName = basename.decomposedStringWithCanonicalMapping
            guard !lookupName.utf8.elementsEqual(basename.utf8) else { return (requested, nil) }
        }
        if fstatat(fd, lookupName, &selected, AT_SYMLINK_NOFOLLOW) != 0 {
            let code = errno
            if code == ENOENT { return (requested, nil) }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        guard candidates.count == 1, let name = candidates.first else { throw NASExclusiveCopy.Failure.changedTarget }
        let destination = directory.appendingNativePath(name)
        var canonical = stat(), rechecked = stat()
        // Keep this a metadata-only lookup. Opening an alternate SMB spelling
        // can create a second vnode and make the server-side rename fail.
        guard fstatat(fd, name, &canonical, AT_SYMLINK_NOFOLLOW) == 0,
              fstatat(fd, lookupName, &rechecked, AT_SYMLINK_NOFOLLOW) == 0,
              selected.st_dev == rechecked.st_dev, selected.st_ino == rechecked.st_ino else {
            throw NASExclusiveCopy.Failure.changedTarget
        }
        guard selected.st_dev == canonical.st_dev,
              selected.st_mode & S_IFMT == canonical.st_mode & S_IFMT else {
            throw NASExclusiveCopy.Failure.changedTarget
        }
        // Distinct SMB vnodes can still route to one server file. In that
        // case the engine must verify its replacement claim through both names.
        return (destination, selected.st_ino == canonical.st_ino ? nil : lookupName)
    }

    private static func exactNTFSReplacementDestination(_ requested: URL) throws -> URL {
        // Looking up a case alias with realpath can return the requested name.
        // Read the driver's own name, then prove it resolves to the same entry.
        var selected = stat()
        if lstat(requested.path, &selected) != 0 {
            let code = errno
            if code == ENOENT { return requested }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_NAME)
        var storage = [UInt64](repeating: 0, count: 256)
        let name = try storage.withUnsafeMutableBytes { bytes -> String in
            guard getattrlist(requested.path, &attributes, bytes.baseAddress!, bytes.count, UInt32(FSOPT_NOFOLLOW)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let header = MemoryLayout<UInt32>.size
            let reference = bytes.loadUnaligned(fromByteOffset: header, as: attrreference_t.self)
            let start = header + Int(reference.attr_dataoffset), size = Int(reference.attr_length)
            let written = Int(bytes.loadUnaligned(as: UInt32.self))
            guard written <= bytes.count, start >= header + MemoryLayout<attrreference_t>.size,
                  size > 1, start <= written - size, bytes[start + size - 1] == 0,
                  let value = String(bytes: bytes[start..<(start + size - 1)], encoding: .utf8),
                  !value.contains("/"), !value.contains("\0"), value != ".", value != ".." else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return value
        }
        let destination = requested.deletingLastPathComponent().appendingNativePath(name)
        var current = stat(), canonical = stat()
        guard lstat(requested.path, &current) == 0, lstat(destination.path, &canonical) == 0,
              selected.st_dev == current.st_dev, selected.st_ino == current.st_ino,
              selected.st_dev == canonical.st_dev, selected.st_ino == canonical.st_ino else {
            throw NASExclusiveCopy.Failure.changedTarget
        }
        return destination
    }

    /// A new conflict in a mixed selection still needs a decision before any
    /// paused job in that selection starts again.
    func resumeMatchingIntents(sources: [URL], destinationParent: URL, directory: DestinationDirectory, move: Bool,
                               selectedSources: [SelectedFileIdentity?]? = nil,
                               completion: @escaping (UUID?) -> Void) {
        serial.async {
            guard selectedSources == nil || selectedSources?.count == sources.count else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let indices = sources.enumerated().compactMap { offset, source in
                self.matchingIntent(source: source, destinationParent: destinationParent, directory: directory,
                                    move: move, selectedSource: selectedSources?[offset])
            }
            guard indices.count == sources.count, !indices.isEmpty else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let first = self.resumeIntents(at: indices, binding: directory, sources: selectedSources)[0]
            DispatchQueue.main.async { completion(first) }
        }
    }

    private func matchingIntent(source: URL, destinationParent: URL, directory: DestinationDirectory, move: Bool,
                                selectedSource: SelectedFileIdentity?) -> Int? {
        let sourcePath = Self.reservationPath(source.path)
        let targetPath = Self.reservationPath(destinationParent.path)
        return jobs.firstIndex { job in
            let unstarted = job.staging == nil && job.mayHaveStarted != true && [.paused, .queued].contains(job.state)
            if let previousDirectory = job.destinationDirectory {
                guard directory.describesSameEntry(as: previousDirectory) else { return false }
            } else {
                // A legacy request without staged work can use the directory
                // selected by this explicit retry.
                guard unstarted else { return false }
            }
            if let selectedSource {
                if let previous = job.selectedSource {
                    guard selectedSource.describesSameEntry(as: previous) else { return false }
                } else {
                    guard unstarted else { return false }
                }
            }
            return !job.isDeletion && job.renamesEntry != true && ![.completed, .cancelled].contains(job.state) && job.requestedControl != "cancel" &&
                (job.move == true) == move && Self.reservationPath(job.source) == sourcePath &&
                Self.reservationPath(URL(fileURLWithPath: job.destination, isDirectory: false).deletingLastPathComponent().path) == targetPath
        }
    }

    private func resumeIntents(at indices: [Int], binding: DestinationDirectory? = nil,
                               sources: [SelectedFileIdentity?]? = nil) -> [UUID] {
        let ids = indices.map { jobs[$0].id }
        admissionFailure = nil
        var resumed = false
        if storeFailure == nil {
            for (offset, index) in indices.enumerated() {
                let id = ids[offset]
                if let binding, jobs[index].destinationDirectory == nil {
                    jobs[index].destinationDirectory = binding
                    resumed = true
                }
                if let source = sources?[offset], jobs[index].selectedSource == nil {
                    jobs[index].selectedSource = source
                    resumed = true
                }
                guard [.paused, .failed].contains(jobs[index].state) &&
                    jobs[index].requestedControl != "cancel" && signals[id] == nil else { continue }
                jobs[index].state = .queued
                claimsAwaitingCoordinatorChange.remove(id)
                executionClaimsReady.remove(id)
                jobs[index].requestedControl = nil
                jobs[index].controlRequestedAt = nil
                resumed = true
            }
        }
        if resumed { commitAndSchedule() }
        else { emit() }
        return ids
    }

    private func prepareDestination(_ job: Job, index: Int) {
        guard destinationPreparations[job.id] == nil, claimPreparations.count + destinationPreparations.count < 32 else { return }
        let foldsCase = job.ntfsTargetMount != nil || job.exFATTargetMount != nil ||
            job.destinationDirectory?.volume?.hasPrefix("ntfs:") == true
        // A not-yet-published filename has no inode to check. Use the same
        // case comparison as the path reservation on these volumes.
        func nameKey(_ path: String) -> String {
            let lexical = Self.reservationPath(path)
            return foldsCase ? CommanderLocalReservation.normalized(lexical) : lexical
        }
        let requested = nameKey(job.destination)
        guard !jobs[..<index].contains(where: {
            $0.destinationSelectionPending == true && $0.reservesDestinationName &&
                nameKey($0.destination) == requested
        }) else { return }
        let occupied = Set(jobs.filter {
            $0.id != job.id && $0.destinationSelectionPending != true && $0.reservesDestinationName
        }.map { nameKey($0.destination) })
        let token = UUID()
        destinationPreparations[job.id] = token
        let checkpoint = destinationSelectionCheckpoint
        let hasRetainedClaim = claimSnapshots[job.id] != nil
        claimWorkers.async { [weak self] in
            checkpoint?(job)
            let result = Result { () throws -> (String, CommanderTransferCoordinator.Claim?) in
                // A different drive can appear at the same mount path while
                // the original is offline. Do not use it to choose a suffix.
                let boundDirectory = job.ntfsTargetMount != nil || job.exFATTargetMount != nil
                    ? job.destinationDirectory : nil
                let parent = URL.nativeFileURL(job.destination).deletingLastPathComponent()
                try boundDirectory?.verify(at: parent)
                let path = try Self.availableDestination(job.destination, occupied: occupied, nameKey: nameKey) { [weak self] in
                    guard let self, self.serial.sync(execute: {
                        self.destinationPreparations[job.id] == token && self.jobs.contains { $0.id == job.id && $0.state == .queued }
                    }) else { throw CancellationError() }
                }
                try boundDirectory?.verify(at: parent)
                guard hasRetainedClaim, path != job.destination else { return (path, nil) }
                var renamed = job
                renamed.destination = path
                return (path, Self.resolveClaim(renamed))
            }
            self?.serial.async { [weak self] in
                guard let self, self.destinationPreparations[job.id] == token else { return }
                self.destinationPreparations.removeValue(forKey: job.id)
                guard let index = self.jobs.firstIndex(where: { $0.id == job.id }),
                      self.jobs[index].state == .queued, self.jobs[index].destination == job.destination,
                      self.jobs[index].destinationSelectionPending == true else {
                    self.schedule(); self.emit(); return
                }
                if job.hasRecordedMount,
                   Self.reconnectReason(job, mountedRoots: NASExclusiveCopy.cachedMountRoots()) != nil {
                    // The completed lookup may describe the local folder
                    // underneath the missing drive. Retry selection on reconnect.
                    self.schedule(); self.emit(); return
                }
                switch result {
                case .success(let (path, resolved)):
                    let selectedName = nameKey(path)
                    if self.jobs.contains(where: {
                        $0.id != job.id && $0.destinationSelectionPending != true && $0.reservesDestinationName &&
                            nameKey($0.destination) == selectedName
                    }) { self.schedule(); self.emit(); return }
                    var selected = self.jobs[index]
                    selected.destination = path
                    if let previous = self.claimSnapshots[job.id], path != job.destination {
                        guard let resolved else { self.schedule(); self.emit(); return }
                        let snapshot = ClaimSnapshot(job: selected, claim: previous.claim.merging(resolved))
                        do {
                            let data = try JSONEncoder().encode(snapshot)
                            guard data.count <= 512 * 1024 else { throw DurableFileCopy.Failure.invalidJournal }
                            selected.reservationSnapshot = data
                            self.claimSnapshots[job.id] = snapshot
                        } catch { self.storeFailure = error; self.emit(); return }
                    }
                    self.jobs[index] = selected
                    self.jobs[index].destinationSelectionPending = nil
                    if self.jobs[index].needsReconnect {
                        self.jobs[index].errorKey = nil
                    }
                    self.claimsAwaitingCoordinatorChange.remove(job.id)
                case .failure(let error):
                    if error is CancellationError { self.schedule(); self.emit(); return }
                    let disconnected = NASExclusiveCopy.isConnectionFailure(error)
                    self.jobs[index].errorKey = disconnected ? "transfer_nas_reconnect" :
                        error is DestinationDirectoryChanged ? "transfer_destination_changed" : nil
                    self.jobs[index].failure = disconnected ? nil : HistoryFailure(error)
                    self.jobs[index].state = disconnected ? .paused : .failed
                }
                self.commitAndSchedule()
            }
        }
    }

    private static func availableDestination(_ path: String, occupied: Set<String>, nameKey: (String) -> String,
                                             check: () throws -> Void) throws -> String {
        let url = URL(fileURLWithPath: path, isDirectory: false)
        let parent = url.deletingLastPathComponent()
        let name = url.lastPathComponent as NSString
        let extensionSuffix = name.pathExtension.isEmpty ? "" : "." + name.pathExtension
        let stem = name.deletingPathExtension
        let isExFAT = NASExclusiveCopy.isExFAT(parent)
        for suffix in 1..<Int.max {
            try check()
            let candidate: String
            if suffix == 1 {
                // Leave room for macOS's AppleDouble sidecar for ownership and metadata.
                if isExFAT, url.lastPathComponent.utf16.count > NASExclusiveCopy.exFATMetadataNameLimit { continue }
                candidate = path
            } else {
                let number = " (\(suffix))"
                let alternateName = isExFAT
                    ? exFATConflictName(stem: stem, number: number, extensionSuffix: extensionSuffix)
                    : stem + number + extensionSuffix
                candidate = parent.appendingPathComponent(alternateName, isDirectory: false).path
            }
            if occupied.contains(nameKey(candidate)) { continue }
            var info = stat()
            if lstat(candidate, &info) == 0 { continue }
            let savedError = errno
            if savedError == ENOENT { return candidate }
            throw POSIXError(POSIXErrorCode(rawValue: savedError) ?? .EIO)
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private static func exFATConflictName(stem: String, number: String, extensionSuffix: String) -> String {
        // exFAT allows 255 UTF-16 code units, including the sidecar's "._".
        // Reserve room for the counter and extension before adding the stem.
        func prefix(_ value: String, fitting budget: Int) -> String {
            var remaining = budget
            return String(value.prefix(while: { character in
                let length = String(character).utf16.count
                guard length <= remaining else { return false }
                remaining -= length
                return true
            }))
        }
        let budget = NASExclusiveCopy.exFATMetadataNameLimit - number.utf16.count
        let ext = prefix(extensionSuffix, fitting: budget - 1)
        return prefix(stem, fitting: budget - ext.utf16.count) + number + (ext == "." ? "" : ext)
    }
    /// Admission captures the selected entry, not just a path that may point at
    /// a different file by the time an earlier reservation is released.
    func enqueueDeletion(source: URL, toTrash: Bool, batchID: UUID? = nil, expectedIdentity: DeletionIdentity? = nil,
                         forgetLocationAfterDeletion: Bool = false, centralized: Bool = false,
                         admitted: ((UUID?) -> Void)? = nil) {
        serial.async {
            func admission(_ id: UUID?) { DispatchQueue.main.async { admitted?(id) } }
            guard self.storeFailure == nil else { self.emit(); admission(nil); return }
            guard self.jobs.count < 1000 else { self.admissionFailure = "transfer_queue_full"; self.emit(); admission(nil); return }
            do {
                guard source.isFileURL, let parent = realpath(source.deletingLastPathComponent().path, nil) else { throw CocoaError(.fileWriteInvalidFileName) }
                defer { free(parent) }
                let canonical = URL(fileURLWithPath: String(cString: parent)).appendingPathComponent(source.lastPathComponent)
                guard !self.jobs.contains(where: { $0.isDeletion && ![.completed, .cancelled].contains($0.state) &&
                    Self.reservationPath($0.source) == Self.reservationPath(canonical.path) }) else {
                    self.admissionFailure = "transfer_delete_already_queued"; self.emit(); admission(nil); return
                }
                let identity = try DeletionIdentity.read(canonical)
                guard expectedIdentity == nil || expectedIdentity == identity else { throw DurableFileCopy.Failure.changedSource }
                var job = Job(source: canonical.path, destination: canonical.path, mayHaveStarted: false, move: true)
                job.centralizedDeletion = centralized ? true : nil
                job.deletionBatchID = batchID
                job.deleteToTrash = toTrash; job.deletionIdentity = identity; job.engine = "delete"
                job.forgetLocationAfterDeletion = forgetLocationAfterDeletion ? true : nil
                job.deletionProofPending = true
                self.admissionFailure = nil
                self.jobs.append(job); self.commitAndSchedule(); admission(self.storeFailure == nil ? job.id : nil)
            } catch { self.admissionFailure = "transfer_delete_admission_failed"; self.emit(); admission(nil) }
        }
    }
    static func performDeletion(_ source: URL, toTrash: Bool, id: UUID) throws -> URL {
        let fm = FileManager.default
        if toTrash {
            var result: NSURL?
            try fm.trashItem(at: source, resultingItemURL: &result)
            guard let target = result as URL? else { throw CocoaError(.fileWriteUnknown) }
            return target
        }
        // The queue already moved this exact entry into its journaled private
        // recovery directory. "Delete" remains reversible, as foreground Delete.
        return source
    }
    /// A copied native file's immutable publication proof is captured by the
    /// worker, before releasing its path/slot. Never capture a later occupant.
    static func completion(_ job: Job) throws -> FileUndoRecord? {
        guard let data = job.completionRecord else { return nil }
        guard job.state == .completed, data.count <= 1024 * 1024,
              job.isDeletion == (job.engine == "delete"),
              ["file", "tree", "nas-exclusive", "delete"].contains(job.engine ?? ""), job.engine != "file" || job.move != true else { throw DurableFileCopy.Failure.invalidJournal }
        let record = try JSONDecoder().decode(FileUndoRecord.self, from: data)
        guard record.source.path == job.source, record.destination.path == job.destination,
              record.replacedBackup?.path == job.backup, record.quarantinedSource?.path == job.quarantine,
              record.createdDirectory != true, record.createdFile != true,
              record.deletionBatchID == job.deletionBatchID,
              record.deletionToSystemTrash == (job.deletionBatchID == nil ? nil : job.deleteToTrash) else { throw DurableFileCopy.Failure.invalidJournal }
        return record
    }
    static func historyOperation(_ job: Job) throws -> OperationType {
        guard job.state == .completed else { throw DurableFileCopy.Failure.invalidJournal }
        let reason = job.errorKey.flatMap(EarlierTransferFailure.Reason.init(rawValue:)) ??
            (job.error == nil && job.errorKey == nil ? nil : .legacy)
        let earlier = (job.failure != nil || reason != nil) ? EarlierTransferFailure(failure: job.failure, reason: reason) : nil
        if job.retainedPublishedCopy == true {
            guard job.engine == "tree", job.move == true, !job.isDeletion,
                  let record = try completion(job), record.quarantinedSource == nil else {
                throw DurableFileCopy.Failure.invalidJournal
            }
            record.earlierTransferFailure = earlier
            return .copy(files: [record])
        }
        if let record = try completion(job) {
            record.earlierTransferFailure = earlier
            if job.renamesEntry == true { return .rename(record: record) }
            return job.isDeletion ? .delete(files: [record]) : job.move == true ? .move(files: [record]) : .copy(files: [record])
        }
        // An old completed card is still an audit event, but its current target
        // can no longer prove which version the old worker published. Do not
        // fabricate destructive Undo from a newly scanned occupant.
        let key = job.isDeletion ? "delete" : job.renamesEntry == true ? "rename" : job.move == true ? "move" : "copy"
        var audit = CloudOperationRecord(action: key, source: job.source, destination: job.destination, actionKey: key)
        audit.createdAt = job.created; audit.identifier = job.id.uuidString
        audit.earlierTransferFailure = earlier
        return .cloud(record: audit)
    }
    func acknowledgeHistory(_ id: UUID) {
        serial.async {
            guard let index = self.jobs.firstIndex(where: { $0.id == id }),
                  self.jobs[index].state == .completed, self.jobs[index].historyCommitted != true else { return }
            do {
                _ = try Self.historyOperation(self.jobs[index])
                self.jobs[index].historyCommitted = true
                self.commitAndSchedule()
            } catch { self.storeFailure = error; self.emit() }
        }
    }
    func forget(_ id: UUID) {
        serial.async {
            self.jobs.removeAll { $0.id == id && $0.canForget }
            if self.jobs.count < 1000 { self.admissionFailure = nil }
            self.commitAndSchedule()
        }
    }
    /// Remove cards only, never transferred files, recovery data or unfinished work.
    func forgetCompleted() {
        serial.async {
            self.jobs.removeAll { $0.state == .completed && $0.canForget }
            if self.jobs.count < 1000 { self.admissionFailure = nil }
            self.commitAndSchedule()
        }
    }
    static func shouldRefreshPanes(previous: [Job], current: [Job]) -> Bool {
        let currentByID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        return previous.contains { old in
            guard let updated = currentByID[old.id] else { return old.canForget }
            // Some NAS copies have a visible partial destination. Refresh
            // only after the worker has actually reconciled its removal.
            guard old.state != .cancelled, updated.state == .cancelled else { return false }
            return (old.engine == "nas-exclusive" && updated.filePayloadDiscarded == true) ||
                (old.engine == "tree" && updated.recoveryPath != nil)
        }
    }
    struct CardPage { let jobs: [Job]; let index: Int; let count: Int }
    static func cardPage(_ jobs: [Job], index: Int) -> CardPage {
        let size = 50
        let count = max(1, (jobs.count + size - 1) / size)
        let index = max(0, min(index, count - 1))
        return CardPage(jobs: Array(jobs.reversed().dropFirst(index * size).prefix(size)), index: index, count: count)
    }
    func control(_ id: UUID, _ command: DurableFileCopy.Control) {
        serial.async {
            guard let index = self.jobs.firstIndex(where: { $0.id == id }) else { return }
            let job = self.jobs[index]
            guard ![.completed, .cancelled].contains(job.state), job.requestedControl != "cancel" else { return }
            switch command {
            case .proceed:
                guard [.paused, .failed].contains(job.state) else { return }
            case .pause:
                guard [.queued, .running].contains(job.state), job.requestedControl == nil else { return }
            case .cancel: break
            }
            if self.jobs.count < 1000 { self.admissionFailure = nil }
            self.claimsAwaitingCoordinatorChange.remove(id); self.executionClaimsReady.remove(id)
            if let proof = self.deletionProofSignals[id], command != .proceed { proof.set(command) }
            if let signal = self.signals[id] {
                signal.set(command)
                if command == .cancel, job.canReconcileCancellation {
                    self.jobs[index].markCancellationPending()
                }
                let requested = command == .pause ? "pause" : command == .cancel ? "cancel" : nil
                if self.jobs[index].requestedControl != requested { self.jobs[index].controlRequestedAt = requested == nil ? nil : Date() }
                self.jobs[index].requestedControl = requested
                do { try self.persist() } catch { self.storeFailure = error }
                self.emit(); return
            }
            if command == .cancel, job.canReconcileCancellation {
                self.jobs[index].markCancellationPending()
                self.jobs[index].state = .queued
            } else {
                self.jobs[index].state = command == .proceed ? .queued : command == .pause ? .paused : .cancelled
            }
            self.jobs[index].requestedControl = nil; self.jobs[index].controlRequestedAt = nil
            self.commitAndSchedule()
        }
    }
    /// Change the whole snapshot before scheduling, so pausing queued jobs
    /// cannot accidentally start another worker between individual requests.
    func controlAll(_ command: DurableFileCopy.Control) {
        serial.async {
            if command == .proceed {
                let stopped = self.jobs.indices.filter { [.paused, .failed].contains(self.jobs[$0].state) }
                _ = self.resumeIntents(at: stopped)
                return
            }
            if self.jobs.count < 1000 { self.admissionFailure = nil }
            if command == .pause {
                for index in self.jobs.indices {
                    let job = self.jobs[index]
                    guard [.queued, .running].contains(job.state), job.requestedControl == nil else { continue }
                    self.deletionProofSignals[job.id]?.set(.pause)
                    if let signal = self.signals[job.id] {
                        signal.set(.pause)
                        self.jobs[index].requestedControl = "pause"
                        self.jobs[index].controlRequestedAt = Date()
                    } else { self.jobs[index].state = .paused }
                }
            }
            self.commitAndSchedule()
        }
    }
    func compact(_ id: UUID) {
        serial.async {
            guard let index = self.jobs.firstIndex(where: { $0.id == id }) else { return }
            self.jobs[index].compact.toggle()
            self.commitAndSchedule()
        }
    }
    private func emit() {
        // Expose stable localization keys, never a Foundation decoder message
        // or an already translated value that cannot follow language changes.
        var snapshot = Self.presentationSnapshot(jobs)
        for index in snapshot.indices {
            let id = snapshot[index].id
            if snapshot[index].state == .running, let worker = signals[id] {
                snapshot[index].activeWorkerUptime = worker.startedAt
                snapshot[index].directoryCheckUptime = worker.directoryCheckUptime
            }
            snapshot[index].preparingPaths = claimPreparations[id] != nil || destinationPreparations[id] != nil
        }
        if let coordinator {
            for index in snapshot.indices where snapshot[index].state == .queued {
                let claim = coordinatedClaim(snapshot[index])
                // A job waiting for a slot may not have resolved its physical
                // paths yet. Only a resolved claim can name concrete blockers.
                guard claim.local.isValid else { continue }
                let blockers = coordinator.blockers(.init(owner: .local, id: snapshot[index].id), claim: claim)
                if !blockers.isEmpty {
                    snapshot[index].waitingForReservedPaths = true
                    snapshot[index].blockingTransferIDs = Array(Set((snapshot[index].blockingTransferIDs ?? []) + blockers.map(\.presentationID))).sorted()
                }
            }
        }
        if foregroundOperationActive, let scope = foregroundIndependentDeletions {
            for index in snapshot.indices where snapshot[index].state == .queued && snapshot[index].isDeletion {
                if scope.conflicts(writing: [URL(fileURLWithPath: snapshot[index].source)]) {
                    snapshot[index].waitingForReservedPaths = true
                }
            }
        }
        let parallelism = limit
        let error = storeFailure == nil ? admissionFailure :
            ((storeFailure as? StoreWriteFailure)?.retryable == true ? "transfer_store_space" : "transfer_store_error")
        let displayed = snapshot
        DispatchQueue.main.async { [weak self] in self?.changed?(displayed, parallelism, error) }
    }
    static func presentationSnapshot(_ jobs: [Job]) -> [Job] {
        jobs.map { job in
            var displayed = job
            let blockers = job.state == .queued ? jobs.filter {
                $0.id != job.id && ($0.state == .running || $0.retainsRecoveryPaths) && overlaps(job, $0)
            }.map { $0.id.uuidString }.sorted() : []
            displayed.blockingTransferIDs = blockers
            displayed.waitingForReservedPaths = !blockers.isEmpty
            return displayed
        }
    }
    private func persist(retrying: Bool = false) throws {
        if let storeFailure, !retrying { throw storeFailure }
        for index in jobs.indices where jobs[index].reservationSnapshot != nil {
            if claimSnapshots[jobs[index].id]?.matches(jobs[index]) != true { jobs[index].reservationSnapshot = nil }
        }
        var savedJobs = jobs
        let now = uptime()
        for index in savedJobs.indices where savedJobs[index].state == .running {
            if let worker = signals[savedJobs[index].id] {
                savedJobs[index].activeElapsedCheckpoint = max(0, now - worker.startedAt)
            }
        }
        let data = try JSONEncoder().encode(Store(limit: limit, jobs: savedJobs))
        // Match the cold-reader bound. A larger metadata snapshot must never
        // replace the last readable queue, even when every job is valid alone.
        guard data.count <= 4 * 1024 * 1024 else { throw DurableFileCopy.Failure.invalidJournal }
        let pending = storeURL.deletingLastPathComponent().appendingPathComponent(".jobs-\(UUID().uuidString).tmp")
        let fd = open(pending.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StoreWriteFailure(errno) }
        var published = false
        defer {
            close(fd)
            if !published { unlink(pending.path) }
        }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 {
                    let savedError = errno
                    if savedError == EINTR { continue }
                    throw StoreWriteFailure(savedError)
                }
                guard count > 0 else { throw StoreWriteFailure(EIO) }
                offset += count
            }
        }
        try Self.syncStore(fd)
        do { try storePublicationCheckpoint?() }
        catch let error as POSIXError { throw StoreWriteFailure(error.code.rawValue) }
        guard rename(pending.path, storeURL.path) == 0 else { throw StoreWriteFailure(errno) }
        published = true
        publishedStoreDigest = Data(SHA256.hash(data: data))
        let directory = open(storeURL.deletingLastPathComponent().path, O_RDONLY | O_NOFOLLOW)
        guard directory >= 0 else { throw StoreWriteFailure(errno) }
        defer { close(directory) }
        try Self.syncStore(directory)
    }
    private static func syncStore(_ fd: Int32) throws {
        while fsync(fd) != 0 {
            let savedError = errno
            if savedError == EINTR { continue }
            throw StoreWriteFailure(savedError)
        }
    }
    private func commitAndSchedule() {
        publishReservations()
        do { guard storeFailure == nil else { emit(); return }; try persist(); schedule() }
        catch { storeFailure = error }
        emit()
    }
    static func overlaps(_ a: Job, _ b: Job) -> Bool {
        func family(_ path: String) -> String {
            path.replacingOccurrences(of: #"(?: \([0-9]+\))+(?=\.[^./]+$|$)"#, with: "", options: .regularExpression)
        }
        let left = [(reservationPath(a.source), a.move == true), (reservationPath(a.destination), true)]
        let right = [(reservationPath(b.source), b.move == true), (reservationPath(b.destination), true)]
        func related(_ a: String, _ b: String) -> Bool { a == b || a == "/" || b == "/" || a.hasPrefix(b + "/") || b.hasPrefix(a + "/") }
        return left.contains { path, write in right.contains { other, otherWrite in
            (write || otherWrite) && (related(path, other) || related(family(path), family(other)))
        } }
    }
    private func schedule() {
        // Prepared paths may wait for global copy slots or other reservations.
        // Do not reuse that result hours later: grant it in this scheduling
        // pass or prepare again after the next ownership/explicit retry event.
        defer { executionClaimsReady.removeAll() }
        let mountedRoots = jobs.contains(where: { $0.hasRecordedMount && ($0.state == .queued || $0.retainsRecoveryPaths) })
            ? NASExclusiveCopy.cachedMountRoots() : nil
        for job in jobs where job.retainsRecoveryPaths && claimSnapshots[job.id]?.matches(job) != true &&
            Self.reconnectReason(job, mountedRoots: mountedRoots) == nil {
            prepareClaim(job, execution: false)
        }
        publishReservations()
        guard storeFailure == nil else { return }
        for job in jobs where job.state == .queued && job.deletionProofPending == true && permitsForegroundOverlap(job) { startDeletionProof(job) }
        for index in jobs.indices where jobs[index].state == .queued {
            guard jobs[index].deletionProofPending != true else { continue }
            guard permitsForegroundOverlap(jobs[index]) else { continue }
            guard signals.count < limit else { break }
            let candidate = jobs[index]
            if let reason = Self.reconnectReason(candidate, mountedRoots: mountedRoots) {
                // Keep the saved job and recovery reservation without
                // resolving paths under a bare mount or taking a worker slot.
                jobs[index].state = .paused
                jobs[index].errorKey = reason
                jobs[index].failure = nil
                jobs[index].error = nil
                do { try persist() } catch { storeFailure = error; return }
                publishReservations()
                continue
            }
            if candidate.destinationSelectionPending == true {
                prepareDestination(candidate, index: index)
                continue
            }
            if jobs.contains(where: {
                $0.id != candidate.id && (signals[$0.id] != nil || $0.retainsRecoveryPaths) && Self.overlaps(candidate, $0)
            }) { continue }
            guard acquirePreparedClaim(candidate) else { continue }
            let signal = Signal(startedAt: uptime(), checkpoint: controlCheckpoint.map { handler in { handler(candidate) } })
            if candidate.cancellationPending { signal.set(.cancel) }
            signals[candidate.id] = signal
            jobs[index].state = .running
            jobs[index].mayHaveStarted = true
            // A restored exclusive journal already has its complete inventory.
            // Show validation while the journal and its recovery proofs are read.
            jobs[index].workPhase = candidate.engine == "nas-exclusive" && candidate.staging != nil
                ? .verifying : .planning
            jobs[index].plannedFiles = nil
            jobs[index].checkedBytes = nil; jobs[index].checkingTotal = nil; jobs[index].checkingEntries = nil; jobs[index].checkingReceipt = nil
            jobs[index].directoryCheck = nil
            jobs[index].requestedControl = candidate.cancellationPending ? "cancel" : nil
            jobs[index].controlRequestedAt = nil
            jobs[index].activeSince = Date(); jobs[index].lastActivity = Date()
            do { try persist() } catch {
                jobs[index].state = .paused; jobs[index].activeSince = nil
                workerEnded(candidate.id); storeFailure = error; return
            }
            workers.async { self.run(candidate, signal: signal) }
        }
    }
    private func permitsForegroundOverlap(_ job: Job) -> Bool {
        guard foregroundOperationActive else { return true }
        // A scoped foreground cloud transfer may coexist with an independent
        // durable deletion, not with unreserved copy/move/rename jobs. Legacy
        // foreground actions without a complete declared intent still block all.
        guard job.isDeletion, let scope = foregroundIndependentDeletions, scope.isValid else { return false }
        return !scope.conflicts(writing: [URL(fileURLWithPath: job.source)])
    }
    private func startDeletionProof(_ job: Job) {
        guard deletionProofSignals[job.id] == nil else { return }
        guard acquirePreparedClaim(job) else { return }
        let signal = Signal(startedAt: uptime(), checkpoint: controlCheckpoint.map { handler in { handler(job) } })
        deletionProofSignals[job.id] = signal
        deletionProofWorker.async {
            do {
                let source = URL(fileURLWithPath: job.source)
                let portable = job.deleteToTrash == false && NASExclusiveCopy.isSMB(source.deletingLastPathComponent())
                func checkCancellation() throws {
                    guard signal.atCheckpoint() == .proceed else { throw DurableFileCopy.Failure.interrupted }
                }
                guard let selected = job.deletionIdentity, try DeletionIdentity.read(source) == selected else {
                    throw DurableFileCopy.Failure.changedSource
                }
                let downloaded = try SafeFileOperations.prepareICloudSource(source, recursively: true, check: checkCancellation)
                let materialized = try DeletionIdentity.read(source)
                // Only the same regular entry may adopt iCloud's rounded time
                // after a download requested by this worker. The seal and the
                // later destructive step still require the exact identity.
                guard materialized == selected || (downloaded && selected.matchesAfterICloudDownload(materialized)) else {
                    throw DurableFileCopy.Failure.changedSource
                }
                let sealed = try portable ? SafeFileOperations.smbDeletionSnapshots(source, comparison: .relocation,
                                                                                   checkCancellation: checkCancellation) : nil
                let proof = try sealed?.portable ?? SafeFileOperations.snapshot(source, checkCancellation: checkCancellation)
                guard try DeletionIdentity.read(source) == materialized else { throw DurableFileCopy.Failure.changedSource }
                self.serial.async {
                    self.deletionProofSignals.removeValue(forKey: job.id)
                    if let index = self.jobs.firstIndex(where: { $0.id == job.id }), self.jobs[index].state != .cancelled {
                        self.jobs[index].deletionIdentity = materialized
                        self.jobs[index].deletionProof = proof
                        self.jobs[index].deletionRelocationProof = sealed?.comparison
                        self.jobs[index].deletionProofUsesSMBIdentity = portable ? true : nil
                        self.jobs[index].deletionProofPending = false
                    }
                    self.releaseCoordinatedWorker(job.id)
                    self.commitAndSchedule()
                }
            } catch {
                let command = signal.atCheckpoint()
                self.serial.async {
                    self.deletionProofSignals.removeValue(forKey: job.id)
                    if let index = self.jobs.firstIndex(where: { $0.id == job.id }),
                       ![.cancelled, .paused].contains(self.jobs[index].state), command == .proceed {
                        self.jobs[index].state = .failed
                        self.jobs[index].errorKey = "transfer_delete_changed"
                        self.jobs[index].failure = HistoryFailure(error)
                    }
                    self.releaseCoordinatedWorker(job.id)
                    self.commitAndSchedule()
                }
            }
        }
    }
    private func run(_ job: Job, signal: Signal) {
        if job.isDeletion { runDeletion(job, signal: signal); return }
        var freshCopyProof: Data?
        var staging = job.staging.map { URL(fileURLWithPath: $0) }
        let earlyExFAT = NASExclusiveCopy.EarlyExFAT()
        defer { earlyExFAT.discard() }
        var planningNAS = false
        var ntfsSourceMount = job.ntfsSourceMount
        var ntfsTargetMount = job.ntfsTargetMount
        var exFATSourceMount = job.exFATSourceMount
        var exFATTargetMount = job.exFATTargetMount
        var apfsOrHFSSourceMount = job.apfsOrHFSSourceMount
        var apfsOrHFSTargetMount = job.apfsOrHFSTargetMount
        var smbSourceMount = job.smbSourceMount
        var smbTargetMount = job.smbTargetMount
        var nfsSourceMount = job.nfsSourceMount
        var nfsTargetMount = job.nfsTargetMount
        var targetReadbackFailurePath: String?
        var validatingExt4Paths = false
        func localDriveDisconnected() -> Bool {
            [ntfsSourceMount, ntfsTargetMount, exFATSourceMount, exFATTargetMount,
             apfsOrHFSSourceMount, apfsOrHFSTargetMount].compactMap { $0 }
                .contains(where: NASExclusiveCopy.isMissingMount)
        }
        do {
            if localDriveDisconnected() ||
                [smbSourceMount, smbTargetMount, nfsSourceMount, nfsTargetMount]
                    .compactMap({ $0 }).contains(where: NASExclusiveCopy.isMissingMount) {
                throw POSIXError(.ENOTCONN)
            }
            let source = URL.nativeFileURL(job.source), destination = URL.nativeFileURL(job.destination)
            validatingExt4Paths = true
            try NativeDirectoryContents.validateExt4Path(source)
            try NativeDirectoryContents.validateExt4Path(destination)
            validatingExt4Paths = false
            let type = try? FileManager.default.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType
            let sourceParent = source.deletingLastPathComponent()
            let destinationParent = destination.deletingLastPathComponent()
            // A replacement volume usually has no staging directory. Check the
            // saved volume before opening that directory so a missing checkpoint
            // on another volume is reported as the actual identity mismatch.
            if staging != nil,
               job.engine == "tree" || job.engine == "file" || (job.engine == "nas-exclusive" && ntfsTargetMount != nil),
               let expectedVolume = job.destinationDirectory?.volume {
                let recordedMount = ntfsTargetMount ?? exFATTargetMount ?? apfsOrHFSTargetMount
                let probe = SafeFileOperations.exists(destinationParent)
                    ? destinationParent : recordedMount.map { URL.nativeFileURL($0) }
                if let probe, try NASExclusiveCopy.volume(probe, matching: expectedVolume) != expectedVolume {
                    throw DurableFileCopy.Failure.targetVolumeChanged
                }
            }
            if ntfsSourceMount == nil, exFATSourceMount == nil, apfsOrHFSSourceMount == nil {
                (ntfsSourceMount, exFATSourceMount, apfsOrHFSSourceMount) = NASExclusiveCopy.localDriveMountRoots(at: sourceParent)
            }
            if ntfsTargetMount == nil, exFATTargetMount == nil, apfsOrHFSTargetMount == nil {
                (ntfsTargetMount, exFATTargetMount, apfsOrHFSTargetMount) = NASExclusiveCopy.localDriveMountRoots(at: destinationParent)
            }
            if ntfsSourceMount != job.ntfsSourceMount || ntfsTargetMount != job.ntfsTargetMount ||
                exFATSourceMount != job.exFATSourceMount || exFATTargetMount != job.exFATTargetMount ||
                apfsOrHFSSourceMount != job.apfsOrHFSSourceMount || apfsOrHFSTargetMount != job.apfsOrHFSTargetMount {
                try serial.sync {
                    guard let index = jobs.firstIndex(where: { $0.id == job.id }) else {
                        throw DurableFileCopy.Failure.invalidJournal
                    }
                    jobs[index].ntfsSourceMount = ntfsSourceMount
                    jobs[index].ntfsTargetMount = ntfsTargetMount
                    jobs[index].exFATSourceMount = exFATSourceMount
                    jobs[index].exFATTargetMount = exFATTargetMount
                    jobs[index].apfsOrHFSSourceMount = apfsOrHFSSourceMount
                    jobs[index].apfsOrHFSTargetMount = apfsOrHFSTargetMount
                    try persist()
                }
            }
            if localDriveDisconnected() {
                throw POSIXError(.ENOTCONN)
            }
            let privateProviderStage = staging == nil && SafeFileOperations.providerLocation(destination)
            let providerStage = privateProviderStage ? syncedStage(for: destinationParent) : nil
            if privateProviderStage && (type != .typeRegular || !SafeFileOperations.providerLocation(source) ||
                                        providerStage == nil) {
                throw DurableFileCopy.Failure.unsafePath
            }
            let privateExFATJournal = staging == nil &&
                (type == .typeRegular || type == .typeDirectory) &&
                NASExclusiveCopy.usesPrivateExFATJournal(from: source.deletingLastPathComponent(),
                                                        to: destinationParent, move: job.move == true,
                                                        replace: job.replace == true)
            let loopbackNFSTransfer = staging == nil &&
                (type == .typeRegular || type == .typeDirectory) &&
                NASExclusiveCopy.usesLoopbackNFSTransfer(from: source.deletingLastPathComponent(), to: destinationParent,
                                                        move: job.move == true)
            let privateLoopbackNFSJournal = loopbackNFSTransfer &&
                NASExclusiveCopy.usesPrivateLoopbackNFSJournal(from: sourceParent, to: destinationParent, move: job.move == true)
            let sourceSMB = smbSourceMount ?? NASExclusiveCopy.smbMountRoot(at: sourceParent)
            let targetSMB = smbTargetMount ?? NASExclusiveCopy.smbMountRoot(at: destinationParent)
            let usesFSKitNTFS = (type == .typeRegular || type == .typeDirectory ||
                                 (type == .typeSymbolicLink && job.move != true && job.replace != true)) &&
                (NASExclusiveCopy.isFSKitNTFS(destinationParent) ||
                 (job.move == true && NASExclusiveCopy.isFSKitNTFS(sourceParent)))
            // Ext4Kit rejects no-replace directory renames. The exclusive
            // engine claims each entry and verifies ownership before resuming.
            let usesExt4DirectoryCopy = type == .typeDirectory && job.move != true &&
                CommanderFileProperties.isLocalExt4(at: destinationParent)
            var supersededNTFSCheckpoint = job.supersededNTFSCheckpoint.map { URL.nativeFileURL($0) }
            var migratedLegacyTransfer = false
            let preparedLegacyTransfer: URL?
            if let old = staging, signal.get() == .proceed,
               usesFSKitNTFS, ntfsTargetMount != nil {
                func checkMigration() throws {
                    guard signal.atCheckpoint() == .proceed else { throw DurableFileCopy.Failure.interrupted }
                }
                switch job.engine {
                case "file" where job.move != true && job.replace != true:
                    preparedLegacyTransfer = try DurableFileCopy.prepareLegacyNTFSCopy(old, source: source,
                        destination: destination, check: checkMigration)
                case "tree":
                    preparedLegacyTransfer = try DurableTreeTransfer.prepareLegacyRemovableTree(old, source: source,
                        destination: destination, move: job.move == true, replace: job.replace == true, check: checkMigration)
                default:
                    preparedLegacyTransfer = nil
                }
            } else { preparedLegacyTransfer = nil }
            if let old = staging, let next = preparedLegacyTransfer {
                try serial.sync {
                    guard let index = jobs.firstIndex(where: { $0.id == job.id }) else {
                        throw DurableFileCopy.Failure.invalidJournal
                    }
                    let previous = jobs[index]
                    jobs[index].staging = next.path
                    jobs[index].engine = "nas-exclusive"
                    jobs[index].supersededNTFSCheckpoint = old.path
                    do { try persist() }
                    catch { jobs[index] = previous; throw error }
                }
                staging = next
                supersededNTFSCheckpoint = old
                migratedLegacyTransfer = true
            }
            var nas = migratedLegacyTransfer || job.engine == "nas-exclusive" || (staging == nil && !privateProviderStage &&
                (job.nasPlanningVolumes != nil || privateExFATJournal || loopbackNFSTransfer ||
                 sourceSMB != nil || targetSMB != nil || usesFSKitNTFS || usesExt4DirectoryCopy))
            if nas {
                smbSourceMount = sourceSMB
                smbTargetMount = targetSMB
                if smbSourceMount != job.smbSourceMount || smbTargetMount != job.smbTargetMount {
                    try serial.sync {
                        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else {
                            throw DurableFileCopy.Failure.invalidJournal
                        }
                        jobs[index].smbSourceMount = smbSourceMount
                        jobs[index].smbTargetMount = smbTargetMount
                        try persist()
                    }
                }
                if [smbSourceMount, smbTargetMount].compactMap({ $0 }).contains(where: NASExclusiveCopy.isMissingMount) {
                    throw POSIXError(.ENOTCONN)
                }
            }
            var tree = job.engine == "tree" || (staging == nil && (privateProviderStage || job.move == true ||
                job.replace == true || type == .typeDirectory || type == .typeSymbolicLink))
            if staging == nil {
                planningNAS = nas
                try job.destinationDirectory?.verify(at: destinationParent)
                try job.selectedSource?.verify(at: source)
                var lastPlanReport: TimeInterval?
                var lastEarlyReport = -Double.infinity
                func reportEarlyCopy(_ bytes: Int64) {
                    let now = self.uptime()
                    guard bytes > 0, now - lastEarlyReport >= 0.2 else { return }
                    lastEarlyReport = now
                    self.serial.async {
                        guard let index = self.jobs.firstIndex(where: { $0.id == job.id }) else { return }
                        self.jobs[index].workPhase = .copying
                        self.jobs[index].bytes = bytes
                        self.jobs[index].lastActivity = Date()
                        self.emitProgressIfDue()
                    }
                }
                func reportPlanning(_ count: Int) {
                    let now = self.uptime()
                    guard lastPlanReport.map({ now - $0 >= 0.25 }) ?? true else { return }
                    lastPlanReport = now
                    self.serial.async {
                        guard let index = self.jobs.firstIndex(where: { $0.id == job.id }),
                              self.jobs[index].workPhase == .planning else { return }
                        self.jobs[index].plannedFiles = count
                        self.jobs[index].lastActivity = Date()
                        self.saveMetricsIfDue(at: self.uptime())
                        self.emitProgressIfDue()
                    }
                }
                func checkPlanning() throws {
                    guard signal.atCheckpoint() == .proceed else { throw DurableFileCopy.Failure.interrupted }
                }
                if nas {
                    nfsSourceMount = NASExclusiveCopy.loopbackNFSMountRoot(at: sourceParent)
                    nfsTargetMount = NASExclusiveCopy.loopbackNFSMountRoot(at: destinationParent)
                    // An NFS writeback mount can upload its contents to an
                    // external provider. Keep the transfer journal on APFS.
                    let journalParent = privateExFATJournal || privateLoopbackNFSJournal
                        ? storeURL.deletingLastPathComponent() : destinationParent
                    do {
                        staging = try NASExclusiveCopy.create(source: source, target: destination,
                            journalParent: journalParent, replace: job.replace == true, move: job.move == true,
                            privateExFATJournal: privateExFATJournal, privateLoopbackNFSJournal: privateLoopbackNFSJournal,
                            allowLocalTreeCopy: true, selectedSource: job.selectedSource, check: checkPlanning,
                            expectedPlanningVolumes: job.nasPlanningVolumes, smbReplacementAlias: job.smbReplacementAlias,
                            requiredSMBEndpoints: (smbSourceMount != nil, smbTargetMount != nil), bindPlanningVolumes: { volumes in
                                guard job.nasPlanningVolumes == nil else { return }
                                try serial.sync {
                                    guard let index = jobs.firstIndex(where: { $0.id == job.id }) else {
                                        throw DurableFileCopy.Failure.invalidJournal
                                    }
                                    jobs[index].nasPlanningVolumes = volumes
                                    try persist()
                                }
                            }, extraNTFSChecks: job.extraNTFSChecks ?? true,
                            earlyProgress: reportEarlyCopy, earlyExFAT: earlyExFAT, planningProgress: reportPlanning)
                    } catch let redirect as NASExclusiveCopy.NeedsLocalTreeCopy {
                        try job.destinationDirectory?.verify(at: destinationParent)
                        try redirect.volumes.verify(source: NASExclusiveCopy.volume(sourceParent, matching: redirect.volumes.source),
                            target: NASExclusiveCopy.volume(destinationParent, matching: redirect.volumes.target))
                        nas = false
                        tree = true
                        planningNAS = false
                    }
                }
                if !nas {
                    if tree {
                        staging = try DurableTreeTransfer.create(source: source, destination: destination,
                            move: job.move == true, replace: job.replace == true,
                            privateStageParent: providerStage, selectedSource: job.selectedSource, check: checkPlanning,
                            freshCopyProof: { freshCopyProof = $0 }, earlyProgress: reportEarlyCopy,
                            planningProgress: reportPlanning)
                    } else {
                        staging = try DurableFileCopy.create(source: source, destination: destination,
                            selectedSource: job.selectedSource, check: checkPlanning)
                    }
                }
                try serial.sync {
                    guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { throw DurableFileCopy.Failure.invalidJournal }
                    jobs[index].staging = staging!.path
                    jobs[index].engine = nas ? "nas-exclusive" : tree ? "tree" : "file"
                    jobs[index].nasPlanningVolumes = nil
                    jobs[index].nfsSourceMount = nfsSourceMount
                    jobs[index].nfsTargetMount = nfsTargetMount
                    if jobs[index].canReconcileCancellation, jobs[index].requestedControl == "cancel" {
                        jobs[index].markCancellationPending()
                    }
                    try persist()
                }
            }
            // The engine journal owns recovery state, but may never broaden the
            // paths reserved by this outer queue entry. Check before resuming:
            // even a valid stage for another job must not publish at that target.
            if nas {
                let saved = try NASExclusiveCopy.inspect(staging!)
                guard saved.source == source.path, saved.target == destination.path,
                      (saved.move == true) == (job.move == true),
                      saved.privateExFATJournalParent == nil ||
                        saved.privateExFATJournalParent == storeURL.deletingLastPathComponent().path,
                      saved.previousProof == nil || job.replace == true else {
                    throw DurableFileCopy.Failure.invalidJournal
                }
            } else if tree {
                let saved = try DurableTreeTransfer.inspect(staging!)
                guard saved.source == source.path, saved.destination == destination.path,
                      saved.privateStageParent == nil || saved.privateStageParent == privateStageDirectory?.path,
                      saved.move == (job.move == true), saved.replace == (job.replace == true) else {
                    throw DurableFileCopy.Failure.invalidJournal
                }
            } else {
                let saved = try DurableFileCopy.inspect(staging!)
                guard saved.source == source.path, saved.destination == destination.path,
                      job.move != true, job.replace != true else {
                    throw DurableFileCopy.Failure.invalidJournal
                }
            }
            // Classify the bound destination before copying or issuing the
            // receipt. A detached mount can expose a local directory at the
            // same path after the file system has committed the copy.
            // Native SMB publication verifies the mounted destination and records
            // an unconfirmed flush separately. Keep the provider writeback caveat.
            let verifiesNativeSMBTarget = nas && smbTargetMount != nil && !SafeFileOperations.providerLocation(destination)
            let externalDestination = !verifiesNativeSMBTarget && (nfsTargetMount != nil ||
                SafeFileOperations.maySynchronizeExternally(destination))
            let report: (Int64, Int64) -> Void = { bytes, total in
                // Checkpoints are already durable in the engine. UI updates are
                // coalesced to four per second rather than emitting every block.
                self.serial.async {
                    guard let index = self.jobs.firstIndex(where: { $0.id == job.id }) else { return }
                    self.jobs[index].bytes = bytes; self.jobs[index].total = total
                    self.jobs[index].lastActivity = Date()
                    self.saveMetricsIfDue(at: self.uptime())
                    self.emitProgressIfDue()
                }
            }
            let fileProgress: (Int, Int) -> Void = { done, total in
                self.serial.async {
                    guard let index = self.jobs.firstIndex(where: { $0.id == job.id }) else { return }
                    self.jobs[index].filesDone = done; self.jobs[index].filesTotal = total
                    self.emitProgressIfDue()
                }
            }
            let state: DurableFileCopy.State, bytes: Int64, backup: String?, quarantine: String?
            var lastActivityUpdate = -Double.infinity
            var lastPhase: DurableFileCopy.WorkPhase?
            var lastCountsEntries = false
            var lastChecksReceipt = false
            var lastDirectoryCheck: TransferDirectoryCheck?
            let activity: (DurableFileCopy.Activity) -> Void = { value in
                let enteringReceiptCheck = value.checksReceipt && !lastChecksReceipt
                let directoryChanged = lastDirectoryCheck != value.directoryCheck
                let now = self.uptime()
                guard lastPhase != value.phase || lastCountsEntries != value.countsEntries || lastChecksReceipt != value.checksReceipt ||
                    directoryChanged || now - lastActivityUpdate >= 0.1 || value.done == value.total else { return }
                lastPhase = value.phase; lastCountsEntries = value.countsEntries; lastActivityUpdate = now
                lastChecksReceipt = value.checksReceipt
                lastDirectoryCheck = value.directoryCheck
                let directoryStartedAt = now
                self.serial.async {
                    guard self.signals[job.id] === signal,
                          let index = self.jobs.firstIndex(where: { $0.id == job.id }) else { return }
                    self.jobs[index].workPhase = value.phase
                    self.jobs[index].checkedBytes = value.done; self.jobs[index].checkingTotal = value.total
                    self.jobs[index].checkingEntries = value.countsEntries ? true : nil
                    self.jobs[index].checkingReceipt = value.checksReceipt ? true : nil
                    self.jobs[index].directoryCheck = value.directoryCheck
                    if directoryChanged { signal.directoryCheckUptime = value.directoryCheck == nil ? nil : directoryStartedAt }
                    self.jobs[index].lastActivity = Date()
                    let now = self.uptime()
                    self.saveMetricsIfDue(at: now)
                    if enteringReceiptCheck || directoryChanged {
                        // Publish the active operation before a potentially blocking directory read.
                        self.lastProgress = now
                        self.emit()
                    } else {
                        self.emitProgressIfDue()
                    }
                }
                self.activityCheckpoint?(job, value)
            }
            var completionRecord: Data?
            var timestampsNotPreserved = false
            var discardedPrivatePayload = false
            var cancelledRecovery: String?
            var retainedPublishedCopy = false
            var payloadFlushUnconfirmed = false
            if nas {
                let stage = staging!
                let endpoints = (source: source, target: destination, moving: job.move == true)
                let planned = try NASExclusiveCopy.summary(stage, matching: endpoints)
                report(planned.bytes, planned.total)
                let outcome: NASExclusiveCopy.State
                var result = planned
                if planned.committedPublication {
                    // The file journal committed but the queue can still be
                    // missing its receipt after a pause or process exit.
                    outcome = .completed
                    fileProgress(planned.files, planned.files)
                } else {
                    activity(.init(phase: .copying))
                    outcome = try NASExclusiveCopy.resume(stage, earlyExFAT: earlyExFAT, control: {
                        switch signal.atCheckpoint() { case .proceed: return .proceed; case .pause: return .pause; case .cancel: return .cancel }
                    }, progress: { report($0, planned.total) }, fileProgress: fileProgress, activity: activity,
                        discardCancelledPayload: true, allowUnpreservedDates: true,
                        targetReadbackFailure: { targetReadbackFailurePath = $0 })
                    result = try NASExclusiveCopy.summary(stage, matching: endpoints)
                }
                discardedPrivatePayload = result.cancelledPayloadDiscarded
                cancelledRecovery = result.cancelledRecovery?.path
                state = outcome == .completed ? .completed : outcome == .cancelled ? .cancelled : .paused
                bytes = result.bytes; backup = result.backup?.path; quarantine = result.quarantine?.path
                if outcome == .completed {
                    try completionCheckpoint?(job)
                    // The NAS journal is already committed. Pause can defer the
                    // readback; Cancel must reconcile the committed result.
                    let record = try NASExclusiveCopy.verifiedUndo(stage, checkCancellation: {
                        if signal.atCheckpoint() == .pause { throw DurableFileCopy.Failure.interrupted }
                    }, activity: activity, targetReadbackFailure: { targetReadbackFailurePath = $0 })
                    guard record.source.path == source.path, record.destination.path == destination.path,
                          record.replacedBackup?.path == result.backup?.path,
                          record.quarantinedSource?.path == result.quarantine?.path else {
                        throw DurableFileCopy.Failure.invalidJournal
                    }
                    timestampsNotPreserved = record.hasUnpreservedDates
                    payloadFlushUnconfirmed = record.hasUnconfirmedPayloadFlush
                    completionRecord = try JSONEncoder().encode(record)
                }
            } else if tree {
                let sourceRetained = sourceRetainedCheckpoint.map { checkpoint in { checkpoint(job) } }
                let result = try DurableTreeTransfer.resume(staging!, freshCopyProof: freshCopyProof, control: signal.atCheckpoint, progress: report, fileProgress: fileProgress,
                                                            activity: activity, discardCancelledPayload: true, sourceRetained: sourceRetained)
                discardedPrivatePayload = result.payloadDiscarded
                cancelledRecovery = result.retainedPrevious?.path
                retainedPublishedCopy = result.retainedPublishedCopy
                state = result.state; bytes = result.bytes; backup = result.backup?.path; quarantine = result.quarantine?.path
                if result.state == .completed {
                    try completionCheckpoint?(job)
                    completionRecord = try JSONEncoder().encode(DurableTreeTransfer.verifiedUndo(staging!))
                }
            } else {
                fileProgress(0, 1)
                let result = try DurableFileCopy.resume(staging!, control: signal.atCheckpoint, progress: report, activity: activity,
                    discardCancelledPayload: true,
                    publicationProof: { payload, target in
                        try SafeFileOperations.snapshot(payload, rootName: target.lastPathComponent,
                                                        providerIdentity: SafeFileOperations.providerLocation(target))
                    })
                discardedPrivatePayload = result.payloadDiscarded
                if result.state == .completed {
                    try completionCheckpoint?(job)
                    let saved = try DurableFileCopy.inspect(staging!)
                    guard let proof = saved.publicationProof, proof.count == 32 else { throw DurableFileCopy.Failure.uncertainPublication }
                    let record = FileUndoRecord(source: source, destination: destination, replacedBackup: nil,
                                                expectedPublicationSnapshot: proof)
                    try record.verifyUnchangedDestination()
                    completionRecord = try JSONEncoder().encode(record)
                    fileProgress(1, 1)
                }
                state = result.state; bytes = result.bytes; backup = nil; quarantine = nil
            }
            var retiredLegacyCheckpoint = false
            if let old = supersededNTFSCheckpoint, nas, state == .completed || state == .cancelled {
                // Retire redundant bytes only after the new journal has a
                // verified result (or a reconciled cancellation). A failed
                // cleanup leaves the old checkpoint available for recovery.
                if old.lastPathComponent.hasPrefix(".OpenCommanderJob-"), let saved = try? DurableTreeTransfer.inspect(old),
                   saved.source == source.path, saved.destination == destination.path,
                   saved.move == (job.move == true), saved.replace == (job.replace == true),
                   !SafeFileOperations.exists(old.appendingNativePath("previous")),
                   ([.copying, .paused, .cancelled].contains(saved.phase) ||
                    (!saved.replace && saved.phase == .publishing && saved.previousFingerprint == nil)) {
                    let retired = try? DurableTreeTransfer.resume(old, control: { .cancel }, discardCancelledPayload: true)
                    retiredLegacyCheckpoint = retired?.payloadDiscarded == true
                } else if let saved = try? DurableFileCopy.inspect(old), saved.source == source.path,
                          saved.destination == destination.path, saved.state == .paused || saved.state == .cancelled {
                    let retired = try? DurableFileCopy.resume(old, control: { .cancel }, discardCancelledPayload: true)
                    retiredLegacyCheckpoint = retired?.payloadDiscarded == true
                }
            }
            let didRetireLegacyCheckpoint = retiredLegacyCheckpoint
            let retainedLegacyCheckpoint = didRetireLegacyCheckpoint ? nil : supersededNTFSCheckpoint?.path
            let receipt = completionRecord
            let lostDates = timestampsNotPreserved
            let payloadDiscarded = discardedPrivatePayload
            let retainedPartial = cancelledRecovery
            let keptCopy = retainedPublishedCopy
            if state == .completed, receipt != nil { receiptVerifiedCheckpoint?(job) }
            let externalSync = state == .completed && (payloadFlushUnconfirmed || externalDestination)
            serial.async {
                if let index = self.jobs.firstIndex(where: { $0.id == job.id }) {
                    self.jobs[index].completionRecord = receipt
                    if didRetireLegacyCheckpoint { self.jobs[index].supersededNTFSCheckpoint = nil }
                    self.jobs[index].retainedPublishedCopy = keptCopy ? true : nil
                    self.jobs[index].externalSynchronizationUnverified = externalSync ? true : nil
                    self.jobs[index].timestampsNotPreserved = lostDates ? true : nil
                    if nas, state == .cancelled {
                        // Distinguish reconciled cancellations from old cards
                        // with no durable indication of their outcome.
                        self.jobs[index].nasCancelPending = false
                    } else if state != .paused {
                        self.jobs[index].nasCancelPending = nil
                    }
                    if state != .paused { self.jobs[index].fileCancelPending = nil }
                    if payloadDiscarded {
                        self.jobs[index].filePayloadDiscarded = true
                        self.jobs[index].recoveryPath = retainedPartial ?? retainedLegacyCheckpoint
                    } else if let retainedPartial {
                        self.jobs[index].recoveryPath = retainedPartial
                    }
                    self.jobs[index].bytes = bytes
                    self.jobs[index].backup = backup; self.jobs[index].quarantine = quarantine
                    self.finishElapsed(index)
                    self.jobs[index].state = state == .completed ? .completed : state == .cancelled ? .cancelled : .paused
                    if tree, state == .cancelled, retainedPartial != nil {
                        self.jobs[index].errorKey = nil
                        self.jobs[index].error = nil
                        self.jobs[index].failure = nil
                    }
                    if state == .paused, self.jobs[index].needsReconnect {
                        // The worker validated the original endpoints and
                        // returned a normal pause. A reconnect from an earlier
                        // attempt is no longer the reason for stopping.
                        self.jobs[index].errorKey = nil
                    }
                }
                self.workerEnded(job.id)
                self.commitAndSchedule()
            }
        } catch {
            let driveDetached = localDriveDisconnected()
            let networkMounts = [smbSourceMount, smbTargetMount, nfsSourceMount, nfsTargetMount].compactMap { $0 }
            let usesNASRecovery = planningNAS || !networkMounts.isEmpty ||
                staging?.lastPathComponent.hasPrefix(".OpenCommanderExclusive-") == true
            let networkInterrupted = !driveDetached &&
                ((!networkMounts.isEmpty && NASExclusiveCopy.isConnectionFailure(error)) ||
                 networkMounts.contains(where: NASExclusiveCopy.isMissingMount) ||
                 (usesNASRecovery && (NASExclusiveCopy.isMissingMountedVolume(job.source) ||
                                      NASExclusiveCopy.isMissingMountedVolume(job.destination))))
            let failedPath = targetReadbackFailurePath
            let rejectedBeforeFirstTransfer = validatingExt4Paths && job.mayHaveStarted == false && staging == nil
            serial.async {
                if let index = self.jobs.firstIndex(where: { $0.id == job.id }) {
                    let command = signal.get()
                    let uncertainCancel = command == .cancel && self.jobs[index].canReconcileCancellation
                    if uncertainCancel { self.jobs[index].markCancellationPending() }
                    self.jobs[index].state = uncertainCancel ? .paused : command == .pause ? .paused : command == .cancel ? .cancelled : (driveDetached || networkInterrupted) ? .paused : .failed
                    if command == .proceed || uncertainCancel || (command == .pause && (driveDetached || networkInterrupted)) {
                        let detail = error as NSError
                        let isExt4NameConflict = detail.domain == "OpenCommander.FileSafety" &&
                            detail.code == NativeDirectoryContents.ext4NameConflictCode
                        if isExt4NameConflict, rejectedBeforeFirstTransfer, self.jobs[index].state == .failed {
                            // Initial name validation cannot have created anything to recover.
                            self.jobs[index].mayHaveStarted = false
                            if job.replace != true, job.renamesEntry != true {
                                self.jobs[index].destinationSelectionPending = true
                            }
                        }
                        // FileSafety is also used by Copy/Move verification;
                        // its general Undo wording is inappropriate here.
                        self.jobs[index].errorKey = driveDetached ? "transfer_volume_reconnect" :
                            networkInterrupted ? "transfer_nas_reconnect" :
                            error is DestinationDirectoryChanged ? "transfer_destination_changed" :
                            error is SelectedFileIdentity.Mismatch ? "remote_changed" :
                            isExt4NameConflict ? "ext4_ambiguous_name" :
                            detail.domain == "OpenCommander.FileSafety" ? "transfer_integrity_changed" : nil
                        self.jobs[index].failure = driveDetached || networkInterrupted ? nil : HistoryFailure(error)
                        self.jobs[index].targetReadbackFailurePath = failedPath
                        self.jobs[index].error = nil
                        self.jobs[index].recoveryPath = staging.flatMap { stage in
                            let name = stage.lastPathComponent
                            if name.hasPrefix(".OpenCommanderExclusive-") { return stage.path }
                            if job.move == true, name.hasPrefix(".OpenCommanderJob-"),
                               let failure = error as? DurableFileCopy.Failure,
                               failure == .changedSource || failure == .sourceVolumeChanged { return stage.path }
                            return nil
                        }
                    }
                    self.jobs[index].staging = staging?.path
                    self.finishElapsed(index)
                }
                self.workerEnded(job.id)
                self.commitAndSchedule()
            }
        }
    }
    private func runDeletion(_ job: Job, signal: Signal) {
        var deletionAttempted = false
        var rollbackPayload: URL?
        do {
            let command = signal.atCheckpoint()
            guard command == .proceed else {
                serial.async {
                    if let index = self.jobs.firstIndex(where: { $0.id == job.id }) {
                        self.jobs[index].state = command == .cancel ? .cancelled : .paused
                        self.finishElapsed(index)
                    }
                    self.workerEnded(job.id); self.commitAndSchedule()
                }
                return
            }
            let source = URL.nativeFileURL(job.source)
            try NativeDirectoryContents.validateExt4Path(source)
            guard let expected = job.deletionIdentity else { throw CocoaError(.fileReadCorruptFile) }
            var proof = job.deletionProof
            var relocationProof = job.deletionRelocationProof
            var portable = job.deletionProofUsesSMBIdentity == true
            func checkDeletionCancellation() throws {
                guard signal.atCheckpoint() == .proceed else { throw DurableFileCopy.Failure.interrupted }
            }
            func verifyContents(_ url: URL, cancellable: Bool) throws {
                guard let proof, job.deletionProofPending != true else { throw CocoaError(.fileReadCorruptFile) }
                let actual = try SafeFileOperations.snapshot(url, rootName: source.lastPathComponent, providerIdentity: portable, checkCancellation: {
                    if cancellable { try checkDeletionCancellation() }
                })
                guard actual == proof else { throw DurableFileCopy.Failure.changedSource }
            }
            func relocatedIdentity(_ url: URL) throws -> DeletionIdentity {
                let actual = try DeletionIdentity.read(url)
                guard actual == expected || (portable && actual.device == expected.device &&
                    actual.kind == expected.kind && actual.size == expected.size &&
                    actual.seconds == expected.seconds && actual.nanoseconds == expected.nanoseconds) else {
                    throw DurableFileCopy.Failure.changedSource
                }
                return actual
            }
            let parent = source.deletingLastPathComponent()
            let base = job.centralizedDeletion == true
                ? try Self.deletionRoot(for: source, device: expected.device, create: job.staging == nil)
                : parent
            let stage = base.appendingPathComponent(".OpenCommanderUndo-" + job.id.uuidString)
            if job.staging == nil {
                guard try DeletionIdentity.read(source) == expected else { throw DurableFileCopy.Failure.changedSource }
                try verifyContents(source, cancellable: true)
                if CommanderFileProperties.isReadOnlyFileSystem(at: parent) { throw POSIXError(.EROFS) }
            }
            if let saved = job.staging {
                guard Self.reservationPath(saved) == Self.reservationPath(stage.path) else { throw CocoaError(.fileReadCorruptFile) }
            } else {
                guard !SafeFileOperations.exists(stage) else { throw CocoaError(.fileWriteFileExists) }
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                try FileManager.default.createDirectory(at: stage.appendingPathComponent("items"), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                try serial.sync {
                    guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { throw CocoaError(.fileReadCorruptFile) }
                    jobs[index].staging = stage.path
                    try persist() // Write-ahead location, before removing any visible entry.
                }
            }
            let items = stage.appendingPathComponent("items")
            try Self.validateDeletionDirectory(stage, device: expected.device)
            try Self.validateDeletionDirectory(items, device: expected.device)
            let privateSMBDeletion = job.deleteToTrash == false && NASExclusiveCopy.isSMB(items)
            let privateWebDAVDeletion = job.deleteToTrash == false && NASExclusiveCopy.isWebDAV(items)
            guard !portable || privateSMBDeletion else { throw DurableFileCopy.Failure.changedSource }
            let lock = try VolumeIdentity.openVerifiedStageLock(stage, named: "deletion-worker.lock") { info in
                guard UInt64(info.st_dev) == expected.device, NASExclusiveCopy.privateDirectory(info, at: stage) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            defer { close(lock) }
            guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EBUSY) }
            let payload = items.appendingPathComponent(source.lastPathComponent)
            rollbackPayload = payload
            let receipt = stage.appendingPathComponent("deletion-receipt.json")
            let reference = stage.appendingPathComponent("selected-bookmark.json")
            // A queued deletion from an older build can have the original
            // inode-based seal but an empty staging directory after ENOTSUP.
            // Translate that seal only while the exact original is still there.
            if !portable, privateSMBDeletion,
               !SafeFileOperations.exists(payload), !SafeFileOperations.exists(receipt) {
                guard try DeletionIdentity.read(source) == expected else { throw DurableFileCopy.Failure.changedSource }
                try verifyContents(source, cancellable: true)
                let updated = try SafeFileOperations.smbDeletionSnapshots(source, comparison: .relocation,
                                                                          checkCancellation: checkDeletionCancellation)
                try verifyContents(source, cancellable: true)
                guard try DeletionIdentity.read(source) == expected else { throw DurableFileCopy.Failure.changedSource }
                try serial.sync {
                    guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { throw CocoaError(.fileReadCorruptFile) }
                    jobs[index].deletionProof = updated.portable
                    jobs[index].deletionRelocationProof = updated.comparison
                    jobs[index].deletionProofUsesSMBIdentity = true
                    try persist()
                }
                proof = updated.portable
                relocationProof = updated.comparison
                portable = true
            }
            func verifyRelocatedPayload() throws {
                _ = try relocatedIdentity(payload)
                guard portable, let relocationProofBeforeMove = relocationProof, relocationProofBeforeMove.count == 32,
                      payload.lastPathComponent.utf8.elementsEqual(source.lastPathComponent.utf8) else {
                    try verifyContents(payload, cancellable: !portable)
                    return
                }
                var retries = 2
                while true {
                    do {
                        let staged = try SafeFileOperations.smbDeletionSnapshots(payload, comparison: .relocation)
                        guard staged.comparison == relocationProofBeforeMove else { throw DurableFileCopy.Failure.changedSource }
                        return
                    } catch let error as NSError where error.domain == "OpenCommander.FileSafety" && error.code == 1 && retries > 0 {
                        // SMB can update cached attributes while reading the
                        // relocated entry. Retry the read, never a seal mismatch.
                        retries -= 1
                        Thread.sleep(forTimeInterval: 0.25)
                        _ = try relocatedIdentity(payload)
                    }
                }
            }
            let destination: URL
            if SafeFileOperations.exists(receipt) {
                deletionAttempted = true // A prior OS mutation may already be complete; never claim a no-effect cancellation.
                let saved = try JSONDecoder().decode(DeletionReceipt.self, from: Self.readDeletionData(receipt, limit: 16 * 1024))
                destination = URL(fileURLWithPath: saved.destination)
                guard saved.id == job.id, (!portable || destination == payload),
                      saved.identity == (try relocatedIdentity(destination)) else { throw CocoaError(.fileReadCorruptFile) }
                if portable { try verifyRelocatedPayload() }
                else { try verifyContents(destination, cancellable: true) }
            } else {
                var recoveredTrash: URL?
                if job.deleteToTrash == true, !SafeFileOperations.exists(payload), SafeFileOperations.exists(reference) {
                    deletionAttempted = true // An interrupted OS action may have completed already.
                    let saved = try JSONDecoder().decode(DeletionReference.self, from: Self.readDeletionData(reference, limit: 1024 * 1024))
                    guard saved.id == job.id, saved.identity == expected else { throw CocoaError(.fileReadCorruptFile) }
                    let candidate = try Self.resolveDeletionReference(saved, check: {
                        guard signal.atCheckpoint() == .proceed else { throw DurableFileCopy.Failure.interrupted }
                    })
                    if try Self.isDeletionInTrash(candidate) {
                        deletionAttempted = true
                        recoveredTrash = candidate
                    } else {
                        // A cooperative pause may have restored the exact entry
                        // before the OS action. Never act on another location.
                        guard Self.reservationPath(candidate.path) == Self.reservationPath(source.path) else { throw CocoaError(.fileReadCorruptFile) }
                        deletionAttempted = false
                    }
                }
                if let recoveredTrash {
                    destination = recoveredTrash
                    try verifyContents(destination, cancellable: true)
                } else {
                if !SafeFileOperations.exists(payload) {
                    guard expected == (try DeletionIdentity.read(source)) else { throw CocoaError(.fileReadCorruptFile) }
                    if job.staging != nil { try verifyContents(source, cancellable: true) }
                    // No-follow atomic rename closes the gap between validating
                    // the path and acting on it. Validate again after rename.
                    try Self.renameIntoPrivateDeletionDirectory(source, to: payload, expected: expected)
                    if portable || privateWebDAVDeletion { deletionAttempted = true }
                    deletionCheckpoint?(job, .afterRelocationBeforeProof)
                    do {
                        try verifyRelocatedPayload()
                    } catch {
                        // Never overwrite a newly appeared source on rollback.
                        _ = renamex_np(payload.path, source.path, UInt32(RENAME_EXCL))
                        throw error
                    }
                    try Self.syncDeletionDirectory(source.deletingLastPathComponent())
                    try Self.syncDeletionDirectory(items)
                } else {
                    if portable || privateWebDAVDeletion { deletionAttempted = true }
                    try verifyRelocatedPayload()
                }
                if job.deleteToTrash == true {
                    if !SafeFileOperations.exists(reference) {
                        let data = try payload.bookmarkData(options: [.minimalBookmark, .withoutImplicitSecurityScope],
                            includingResourceValuesForKeys: [.fileResourceIdentifierKey, .volumeIdentifierKey], relativeTo: nil)
                        let proof = try SafeFileOperations.snapshot(payload, rootName: source.lastPathComponent, checkCancellation: {
                            guard signal.atCheckpoint() == .proceed else { throw DurableFileCopy.Failure.interrupted }
                        })
                        let saved = DeletionReference(id: job.id, identity: expected, bookmark: data, proof: proof, rootName: source.lastPathComponent)
                        try Self.saveDeletionData(JSONEncoder().encode(saved), to: reference, stage: stage)
                    }
                    let saved = try JSONDecoder().decode(DeletionReference.self, from: Self.readDeletionData(reference, limit: 1024 * 1024))
                    guard saved.id == job.id, saved.identity == expected else { throw CocoaError(.fileReadCorruptFile) }
                    let selected = try Self.resolveDeletionReference(saved, check: {
                        guard signal.atCheckpoint() == .proceed else { throw DurableFileCopy.Failure.interrupted }
                    })
                    guard Self.reservationPath(selected.path) == Self.reservationPath(payload.path) else { throw CocoaError(.fileReadCorruptFile) }
                }
                guard deletionAttempted || signal.atCheckpoint() == .proceed else {
                    // Proof reads can take time. Honour control before the OS
                    // deletion action and restore the selected entry if possible.
                    _ = renamex_np(payload.path, source.path, UInt32(RENAME_EXCL))
                    throw DurableFileCopy.Failure.interrupted
                }
                deletionAttempted = true
                destination = try (deletionHandler ?? Self.performDeletion)(payload, job.deleteToTrash == true, job.id)
                deletionCheckpoint?(job, .afterMutationBeforeReceipt)
                if portable {
                    guard destination == payload else { throw DurableFileCopy.Failure.changedSource }
                    // The default private deletion does not move the verified
                    // payload again. Callbacks may change it before the receipt.
                    if deletionHandler != nil || deletionCheckpoint != nil { try verifyRelocatedPayload() }
                } else {
                    _ = try relocatedIdentity(destination)
                    try verifyContents(destination, cancellable: false)
                }
                }
                let data = try JSONEncoder().encode(DeletionReceipt(id: job.id, destination: destination.path, identity: relocatedIdentity(destination)))
                try Self.saveDeletionData(data, to: receipt, stage: stage)
                deletionCheckpoint?(job, .afterReceipt)
            }
            var completed = job; completed.destination = destination.path
            try completionCheckpoint?(completed)
            let finalIdentity = try relocatedIdentity(destination)
            // Private SMB deletion survives path-dependent inodes during the
            // move. Undo still needs the exact identity of the recovery path.
            // Compute both proofs from the same final verified readback.
            let recoveryProof: Data?
            if portable && destination.lastPathComponent.utf8.elementsEqual(source.lastPathComponent.utf8) {
                let seals = try SafeFileOperations.smbDeletionSnapshots(destination, comparison: .recoveryInode)
                // The private rename may still reconcile cached child dates
                // during receipt creation. Freeze the exact final attributes
                // once this verified entry is ready for Undo.
                guard seals.portable == proof || (relocationProof != nil && seals.relocation == relocationProof) else {
                    throw DurableFileCopy.Failure.changedSource
                }
                proof = seals.portable
                recoveryProof = SafeFileOperations.providerLocation(destination) ? seals.portable : seals.comparison
            } else {
                try verifyContents(destination, cancellable: false)
                recoveryProof = nil
            }
            let record = FileUndoRecord(source: source, destination: destination, replacedBackup: nil,
                expectedPublicationSnapshot: recoveryProof,
                deletionBatchID: job.deletionBatchID, deletionToSystemTrash: job.deletionBatchID == nil ? nil : job.deleteToTrash)
            guard try DeletionIdentity.read(destination) == finalIdentity else { throw DurableFileCopy.Failure.changedSource }
            if recoveryProof == nil {
                try verifyContents(destination, cancellable: false)
                try record.verifyUnchangedDestination()
            }
            let immutable = try JSONEncoder().encode(record)
            let finalProof = proof
            serial.async {
                if let index = self.jobs.firstIndex(where: { $0.id == job.id }) {
                    self.jobs[index].completionRecord = immutable
                    self.jobs[index].destination = destination.path
                    self.jobs[index].deletionProof = finalProof
                    self.jobs[index].deletionRelocationProof = nil
                    // The atomic filesystem action already happened; a late
                    // Cancel must not falsely report that nothing was removed.
                    self.jobs[index].state = .completed; self.finishElapsed(index)
                }
                self.workerEnded(job.id); self.commitAndSchedule()
            }
        } catch {
            let command = signal.atCheckpoint()
            if !deletionAttempted, command != .proceed, let expected = job.deletionIdentity, let payload = rollbackPayload {
                let source = URL(fileURLWithPath: job.source)
                if let actual = try? DeletionIdentity.read(payload), actual.device == expected.device,
                   actual.inode == expected.inode, actual.kind == expected.kind {
                    _ = renamex_np(payload.path, source.path, UInt32(RENAME_EXCL))
                }
            }
            let state: State = !deletionAttempted && command != .proceed ? (command == .cancel ? .cancelled : .paused) : .failed
            serial.async {
                if let index = self.jobs.firstIndex(where: { $0.id == job.id }) {
                    self.jobs[index].state = state
                    if state == .failed {
                        let failure = HistoryFailure(error)
                        self.jobs[index].errorKey = failure.isReadOnlyFileSystem ? nil : "transfer_delete_changed"
                        self.jobs[index].failure = failure
                        self.jobs[index].recoveryPath = self.jobs[index].staging
                    } else if state == .cancelled,
                              SafeFileOperations.exists(URL(fileURLWithPath: job.source)),
                              let stage = self.jobs[index].staging,
                              !SafeFileOperations.exists(URL(fileURLWithPath: stage).appendingPathComponent("items/" + URL(fileURLWithPath: job.source).lastPathComponent)) {
                        self.jobs[index].staging = nil // Only empty bookkeeping remains, not retained user data.
                    }
                    self.finishElapsed(index)
                }
                self.workerEnded(job.id); self.commitAndSchedule()
            }
        }
    }
    private struct DeletionReceipt: Codable { let id: UUID; let destination: String; let identity: DeletionIdentity }
    // Anchor private recovery on the same filesystem. A missing or unsuitable
    // mount must never silently turn a trash operation into a permanent delete.
    static func deletionRoot(for source: URL, device: UInt64, create: Bool) throws -> URL {
        let parent = source.deletingLastPathComponent()
        var fs = statfs()
        guard statfs(parent.path, &fs) == 0 else { throw POSIXError(.ENODEV) }
        let mount = withUnsafeBytes(of: &fs.f_mntonname) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        guard mount.hasPrefix("/") else { throw POSIXError(.ENODEV) }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        var info = stat()
        let local = stat(home.path, &info) == 0 && UInt64(info.st_dev) == device
        let base = local ? home : URL(fileURLWithPath: mount, isDirectory: true)
        let root = base.appendingPathComponent(".OpenCommanderTrash-" + String(getuid()), isDirectory: true)
        let src = source.standardizedFileURL.path, dst = root.standardizedFileURL.path
        guard src != "/", src != dst, !src.hasPrefix(dst + "/"), !dst.hasPrefix(src + "/"),
              stat(base.path, &info) == 0, UInt64(info.st_dev) == device else { throw POSIXError(.EPERM) }
        if create, mkdir(root.path, 0o700) != 0, errno != EEXIST {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try validateDeletionDirectory(root, device: device)
        return root
    }

    // Explicit clean-up only. No recursive removal or discovery by filename:
    // require a committed job, its matching receipt, an empty payload and lock.
    static func emptyTrashStage(_ job: Job, remove: Bool) throws -> Bool {
        guard job.isDeletion, job.state == .completed, job.historyCommitted == true,
              let saved = job.staging, let identity = job.deletionIdentity else { return false }
        let source = URL.nativeFileURL(job.source)
        let base = job.centralizedDeletion == true
            ? try deletionRoot(for: source, device: identity.device, create: false)
            : source.deletingLastPathComponent()
        let stage = base.appendingPathComponent(".OpenCommanderUndo-" + job.id.uuidString, isDirectory: true)
        guard saved == stage.path, !stage.pathComponents.contains("..") else { return false }
        // exFAT may return a different spelling when resolving a mounted path.
        // Check each ancestor for links without requiring a textual round trip.
        var parent = stage.deletingLastPathComponent()
        while parent.path != "/" {
            var info = stat()
            guard lstat(parent.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
            parent.deleteLastPathComponent()
        }
        let items = stage.appendingPathComponent("items", isDirectory: true)
        try validateDeletionDirectory(stage, device: identity.device)
        try validateDeletionDirectory(items, device: identity.device)
        let lockName = "deletion-worker.lock"
        let fd = open(stage.appendingPathComponent(lockName).path, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        let fm = FileManager.default
        let names = Set(try NativeDirectoryContents.children(of: stage, check: {}).map(\.lastPathComponent))
        let receiptName = "deletion-receipt.json"
        guard names.isSubset(of: [lockName, "items", receiptName, "selected-bookmark.json"]),
              try fm.contentsOfDirectory(atPath: items.path).isEmpty else { return false }
        let receipt = try JSONDecoder().decode(DeletionReceipt.self,
             from: readDeletionData(stage.appendingPathComponent(receiptName), limit: 1024 * 1024))
        guard receipt.id == job.id, receipt.destination == job.destination else { return false }
        if names.contains("selected-bookmark.json") {
            let ref = try JSONDecoder().decode(DeletionReference.self,
                from: readDeletionData(stage.appendingPathComponent("selected-bookmark.json"), limit: 1024 * 1024))
            guard ref.id == job.id else { return false }
        }
        guard remove else { return true }
        guard rmdir(items.path) == 0 else { throw POSIXError(.ENOTEMPTY) }
        for name in ["selected-bookmark.json", receiptName, lockName] where names.contains(name) {
            guard unlink(stage.appendingPathComponent(name).path) == 0 else { throw POSIXError(.EIO) }
        }
        guard rmdir(stage.path) == 0 else { throw POSIXError(.ENOTEMPTY) }
        return true
    }

    private static func validateDeletionDirectory(_ url: URL, device: UInt64) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              UInt64(info.st_dev) == device else { throw CocoaError(.fileReadCorruptFile) }
#if OPENCOMMANDER_NAS || targetEnvironment(macCatalyst)
        let owned = NASExclusiveCopy.privateDirectory(info, at: url)
#else
        let owned = info.st_uid == getuid() && info.st_mode & 0o077 == 0
#endif
        guard owned else { throw CocoaError(.fileReadCorruptFile) }
    }
    private struct DeletionReference: Codable {
        let id: UUID; let identity: DeletionIdentity; let bookmark: Data; let proof: Data; let rootName: String
    }
    private static func readDeletionData(_ url: URL, limit: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadCorruptFile) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= limit,
              let data = try handle.read(upToCount: Int(info.st_size) + 1),
              data.count == info.st_size else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }
    private static func saveDeletionData(_ data: Data, to url: URL, stage: URL) throws {
        let pending = stage.appendingPathComponent(".metadata-" + UUID().uuidString)
        let fd = open(pending.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data); try handle.synchronize(); try handle.close()
        try renameIntoPrivateDeletionDirectory(pending, to: url, expected: DeletionIdentity.read(pending))
        try syncDeletionDirectory(stage)
    }

    private static func renameIntoPrivateDeletionDirectory(_ source: URL, to destination: URL,
                                                           expected: DeletionIdentity) throws {
        let parent = destination.deletingLastPathComponent()
        let from = open(source.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard from >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(from) }
        let to = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard to >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(to) }
        let originalName = source.lastPathComponent, pendingName = destination.lastPathComponent
        var item = stat(), opened = stat(), current = stat()
        guard fstatat(from, originalName, &item, AT_SYMLINK_NOFOLLOW) == 0,
              try DeletionIdentity.read(item) == expected else { throw DurableFileCopy.Failure.changedSource }
        if renameatx_np(from, originalName, to, pendingName, UInt32(RENAME_EXCL)) == 0 { return }
        let renameError = errno
        // Some SMB, WebDAV and FSKit mounts lack RENAME_EXCL. This fallback can only
        // write inside the locked recovery directory, never onto a public name.
        guard renameError == ENOTSUP,
              NASExclusiveCopy.isSMB(parent) || NASExclusiveCopy.isFSKitNTFS(parent) || NASExclusiveCopy.isWebDAV(parent) || NASExclusiveCopy.isExFAT(parent),
              fstat(to, &opened) == 0, UInt64(opened.st_dev) == expected.device,
              NASExclusiveCopy.privateDirectory(opened, at: parent),
              lstat(parent.path, &current) == 0, current.st_dev == opened.st_dev, current.st_ino == opened.st_ino
        else { throw POSIXError(POSIXErrorCode(rawValue: renameError) ?? .EIO) }
        guard fstatat(to, pendingName, &item, AT_SYMLINK_NOFOLLOW) != 0 else { throw POSIXError(.EEXIST) }
        guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard fstatat(from, originalName, &item, AT_SYMLINK_NOFOLLOW) == 0,
              try DeletionIdentity.read(item) == expected else { throw DurableFileCopy.Failure.changedSource }
        guard renameat(from, originalName, to, pendingName) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
    private static func resolveDeletionReference(_ saved: DeletionReference, check: () throws -> Void = {}) throws -> URL {
        guard saved.proof.count == 32, !saved.rootName.isEmpty, !saved.rootName.contains("/") else { throw CocoaError(.fileReadCorruptFile) }
        var stale = false
        let url = try URL(resolvingBookmarkData: saved.bookmark, options: [.withoutUI, .withoutMounting, .withoutImplicitStartAccessing], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard try DeletionIdentity.read(url) == saved.identity,
              try SafeFileOperations.snapshot(url, rootName: saved.rootName, checkCancellation: check) == saved.proof else { throw CocoaError(.fileReadCorruptFile) }
        return url
    }
    static func isDeletionInTrash(_ url: URL) throws -> Bool {
        let trash = try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false)
        let root = trash.resolvingSymlinksInPath().standardizedFileURL.path
        // Do not follow a selected symlink itself outside Trash.
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        return parent == root || parent.hasPrefix(root + "/")
    }
    private static func syncDeletionDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    private var lastProgress = -Double.infinity
    private var lastMetricsSave = -Double.infinity
    private func saveMetricsIfDue(at now: TimeInterval) {
        guard now - lastMetricsSave >= 1 else { return }
        lastMetricsSave = now
        do { try persist() } catch { storeFailure = error }
    }
    private func finishElapsed(_ index: Int) {
        if let worker = signals[jobs[index].id] {
            jobs[index].elapsed = (jobs[index].elapsed ?? 0) + max(0, uptime() - worker.startedAt)
        }
        jobs[index].activeSince = nil; jobs[index].lastActivity = Date()
        jobs[index].directoryCheck = nil
        jobs[index].requestedControl = nil; jobs[index].controlRequestedAt = nil
    }
    private func emitProgressIfDue() {
        let now = uptime()
        guard now - lastProgress >= 0.25 else { return }
        lastProgress = now; emit()
    }
}

/// Presentation-only, monotonic rolling throughput. Never persisted or used to
/// decide whether data is valid, a job may resume, or publication succeeded.
/// A UI owner receives one result only after admission and durable History, not
/// when the queue merely accepts an intent. Pause/cancel/failure is not success.
@MainActor final class CommanderDeletionBatch {
    private var admissions: Int
    private var pending = Set<UUID>()
    private var succeeded = true
    private var finished = false
    private let completion: (Bool) -> Void
    init(count: Int, completion: @escaping (Bool) -> Void) {
        precondition(count > 0); admissions = count; self.completion = completion
    }
    func admitted(_ id: UUID?) {
        guard !finished, admissions > 0 else { return }
        admissions -= 1
        if let id {
            if !pending.insert(id).inserted { succeeded = false }
        } else { succeeded = false }
        completeIfReady()
    }
    func observe(_ jobs: [DurableTransferQueue.Job]) {
        guard !finished else { return }
        for job in jobs where pending.contains(job.id) {
            if !job.isDeletion { pending.remove(job.id); succeeded = false }
            else if job.state == .completed && job.historyCommitted == true { pending.remove(job.id) }
            else if [.failed, .cancelled, .paused].contains(job.state) { pending.remove(job.id); succeeded = false }
        }
        completeIfReady()
    }
    private func completeIfReady() {
        guard !finished, admissions == 0, pending.isEmpty else { return }
        finished = true; completion(succeeded)
    }
}

struct TransferRateEstimator {
    struct Estimate { let bytesPerSecond: Double; let remaining: TimeInterval? }
    private struct Sample {
        let time: TimeInterval
        let bytes: Int64
        let files: Int?
        let fileTotal: Int?
    }
    private var samples: [Sample] = []
    private var generation: TimeInterval?
    private var writingCloudDestination = false
    private var lastIncrease: TimeInterval?
    mutating func observe(_ job: DurableTransferQueue.Job, uptime: TimeInterval,
                          writingCloudDestination: Bool = false) -> Estimate? {
        let localTree = (job.engine == "tree" || job.engine == "nas-exclusive") && (job.filesTotal ?? 0) > 1
        // Interleaved leaf validation is part of the time it takes a tree to
        // deliver bytes. Sample only copied bytes, and stop at final verification.
        let verifyingLeaf = localTree && job.workPhase == .verifying && job.checkingReceipt != true &&
            (job.filesDone ?? 0) < (job.filesTotal ?? 0)
        guard uptime.isFinite, job.state == .running, job.workPhase == .copying || verifyingLeaf,
              !job.isDeletion, job.requestedControl == nil, job.bytes >= 0, job.total >= job.bytes else {
            samples.removeAll(); generation = nil; lastIncrease = nil; return nil
        }
        let workerStart = job.activeWorkerUptime ?? job.activeSince?.timeIntervalSinceReferenceDate
        if generation != workerStart || self.writingCloudDestination != writingCloudDestination ||
            samples.last.map({ uptime <= $0.time || job.bytes < $0.bytes ||
                job.filesTotal != $0.fileTotal || (job.filesDone ?? 0) < ($0.files ?? 0) }) == true {
            samples.removeAll(); lastIncrease = nil
        }
        generation = workerStart
        self.writingCloudDestination = writingCloudDestination
        if let last = samples.last, job.bytes > last.bytes { lastIncrease = uptime }
        samples.append(.init(time: uptime, bytes: job.bytes, files: job.filesDone, fileTotal: job.filesTotal))
        // Keep one sample just outside the five-second window for a stable
        // slope, with bounded storage even when the UI refreshes very often.
        while samples.count > 2 && samples[1].time < uptime - 5 { samples.removeFirst() }
        if samples.count > 128 { samples.removeFirst(samples.count - 128) }
        guard let first = samples.first, let lastIncrease, uptime - lastIncrease < 3,
              uptime - first.time >= 0.25, job.bytes > first.bytes else { return nil }
        let rate = Double(job.bytes - first.bytes) / (uptime - first.time)
        guard rate.isFinite, rate > 0 else { return nil }
        return Estimate(bytesPerSecond: rate, remaining: remainingTime(job, since: first, uptime: uptime, rate: rate))
    }
    private func remainingTime(_ job: DurableTransferQueue.Job, since first: Sample, uptime: TimeInterval,
                               rate: Double) -> TimeInterval? {
        guard job.workPhase == .copying, job.total > job.bytes else { return nil }
        let byBytes = Double(job.total - job.bytes) / rate
        guard byBytes.isFinite else { return nil }
        guard let total = job.filesTotal, total > 1 else { return byBytes }
        // A run of tiny files predicts little about large files that follow,
        // or vice versa. Show a tree estimate only when both rates agree.
        let duration = uptime - first.time
        guard duration >= 1, let start = first.files, let done = job.filesDone,
              start >= 0, done >= start, done - start >= 2, done < total else { return nil }
        let byFiles = Double(total - done) / Double(done - start) * duration
        let slower = max(byBytes, byFiles)
        guard slower.isFinite, slower <= min(byBytes, byFiles) * 2 else { return nil }
        return slower
    }
}
#endif
