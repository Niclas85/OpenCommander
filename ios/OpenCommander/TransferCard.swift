#if os(macOS) || targetEnvironment(macCatalyst)
import Foundation

/// Presentation only. Domain-qualified identities dispatch controls to the
/// original queue; this projection is never admitted to a local file engine.
@MainActor @dynamicMemberLookup struct CommanderTransferCard {
    enum Identity: Hashable {
        case local(UUID), cloud(UUID)
        var value: String {
            switch self { case .local(let id): return id.uuidString; case .cloud(let id): return "cloud-" + id.uuidString }
        }
    }
    let identity: Identity
    let presentation: DurableTransferQueue.Job
    private let cloud: CloudTransferQueue.Job?
    private let capturedAt: TimeInterval
    var id: String { identity.value }
    var online: Bool { cloud != nil }
    var hasKnownTotal: Bool {
        cloud.map { $0.progress.total != nil } ??
            (presentation.total > 0 || (presentation.workPhase != .planning && presentation.filesTotal != nil))
    }
    private var hasKnownProgress: Bool {
        hasKnownTotal || ((presentation.filesTotal ?? 0) > 0 && presentation.filesDone != nil)
    }
    var indeterminate: Bool {
        presentation.state == .running &&
            (!hasKnownProgress || presentation.workPhase == .planning || presentation.workPhase == .publishing)
    }
    var progressPercentage: String? {
        guard !indeterminate, hasKnownProgress || presentation.state == .completed else { return nil }
        return "\(Int(progressFraction * 100))%"
    }
    var progressDescription: String {
        guard let progressPercentage else { return "—" }
        return showsOverallProgress ? L10n.get("transfer_overall") + ": " + progressPercentage : progressPercentage
    }
    var showsOverallProgress: Bool { cloud?.progress.destinationWork != nil || presentation.showsOverallProgress }
    var isChecking: Bool { presentation.isChecking && (!online || cloud?.progress.destinationWork != nil) }
    var checkingQuantityDescription: String {
        let total = max(0, presentation.checkingTotal ?? 0)
        let done = max(0, min(presentation.checkedBytes ?? 0, total))
        if presentation.checkingEntries == true { return "\(done) / \(total)" }
        return L10n.fileSize(done) + " / " + L10n.fileSize(total)
    }
    func directoryCheckDescription(uptime: TimeInterval) -> String? {
        guard presentation.state == .running, let check = presentation.directoryCheck else { return nil }
        let key = check.side == .source ? "transfer_check_source_directory" : "transfer_check_destination_directory"
        let path = L10n.get(key, check.relativePath.isEmpty ? "/" : check.relativePath)
        guard let start = presentation.directoryCheckUptime else { return path }
        let elapsed = uptime - start
        guard elapsed.isFinite, elapsed >= 1 else { return path }
        return path + " · " + L10n.get("transfer_control_wait") + ": " +
            CommanderDuration.format(elapsed, german: L10n.currentLanguage.hasPrefix("de"))
    }
    var canForget: Bool { cloud?.canForget ?? presentation.canForget }
    var destinationToOpen: URL? {
        guard presentation.state == .completed, !presentation.isDeletion,
              presentation.destination.hasPrefix("/") else { return nil }
        return URL.nativeFileURL(presentation.destination)
    }
    var failedTargetReadbackPath: String? { cloud?.failedTargetReadbackPath ?? presentation.failedTargetReadbackPath }
    var errorMessage: String? {
        if let path = cloud?.failedTargetReadbackPath {
            return L10n.get("transfer_target_readback_failed") + "\n" + path
        }
        return presentation.errorMessage ?? cloud?.previousFailure?.transferMessage
    }
    var canCancel: Bool {
        guard let cloud else { return true }
        return (cloud.cancellationRecoveryRequired != true && cloud.coldCancellationRecovery != true) || cloud.state == .running
    }
    var progressFraction: Float { cloud?.fraction ?? presentation.progressFraction }
    var displayName: String {
        guard cloud != nil else { return presentation.displayName }
        let component = presentation.source.split(separator: "/").last.map(String.init) ?? presentation.source
        return component.isEmpty ? presentation.source : component
    }
    func pathBlockers(in cards: [Self]) -> (names: String, awaitsIntervention: Bool)? {
        guard presentation.state == .queued, let ids = presentation.blockingTransferIDs, !ids.isEmpty else { return nil }
        var awaitsIntervention = false
        let names = ids.map { id in
            let rawID = id.hasPrefix("cloud-") ? String(id.dropFirst("cloud-".count)) : id
            let shortID = String(rawID.prefix(8))
            guard let owner = cards.first(where: { $0.id == id }) else { return shortID }
            awaitsIntervention = awaitsIntervention || owner.state == .paused || owner.state == .failed
            return owner.displayName + " [" + shortID + "]"
        }
        return (names.joined(separator: ", "), awaitsIntervention)
    }
    var awaitsExternalSyncConfirmation: Bool {
        presentation.state == .completed && presentation.externalSynchronizationUnverified == true
    }
    var statusKey: String {
        if awaitsExternalSyncConfirmation { return "transfer_sync_unconfirmed" }
        guard let job = cloud else { return presentation.statusKey }
        if job.coldCancellationRecovery == true { return "transfer_cancel_recovery" }
        if job.state == .queued && job.waitingForPaths { return "transfer_waiting_paths" }
        if job.state == .running, let request = job.requested { return request == .pause ? "transfer_pausing" : "transfer_cancelling" }
        guard job.state == .running else { return "transfer_" + job.state.rawValue }
        if let work = job.progress.destinationWork {
            switch work.phase {
            case .writing: return "transfer_running"
            case .checkingPartial: return "transfer_phase_checking_data"
            case .verifying: return "transfer_phase_verifying_data"
            case .publishing: return "transfer_phase_publishing"
            }
        }
        switch job.progress.phase {
        case .preparing: return "transfer_preparing_paths"
        case .reading: return "remote_download_phase"
        case .uploading: return "remote_upload_phase"
        case .verifying: return "transfer_phase_verifying_data"
        case .publishing: return "transfer_phase_publishing"
        case .retaining: return "transfer_phase_moving"
        }
    }
    var rateObservation: DurableTransferQueue.Job? {
        guard !online || hasKnownTotal else { return nil }
        return presentation
    }
    var writingCloudDestination: Bool { cloud?.progress.destinationWork?.phase == .writing }
    func activeElapsed(uptime: TimeInterval) -> TimeInterval {
        if let cloud { return cloud.elapsed + (cloud.state == .running ? max(0, uptime - capturedAt) : 0) }
        let elapsed = presentation.elapsed ?? 0
        guard presentation.state == .running, let start = presentation.activeWorkerUptime else { return elapsed }
        return elapsed + max(0, uptime - start)
    }
    subscript<T>(dynamicMember key: KeyPath<DurableTransferQueue.Job, T>) -> T { presentation[keyPath: key] }
    init(local: DurableTransferQueue.Job, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        identity = .local(local.id); presentation = local; cloud = nil; capturedAt = uptime
    }
    init(cloud: CloudTransferQueue.Job, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        identity = .cloud(cloud.id); self.cloud = cloud; capturedAt = uptime
        var value = DurableTransferQueue.Job(source: cloud.request.source, destination: cloud.request.destination)
        value.id = cloud.id; value.created = cloud.created
        value.state = DurableTransferQueue.State(rawValue: cloud.state.rawValue)!
        value.bytes = cloud.progress.bytes; value.total = cloud.progress.total ?? 0
        value.filesDone = cloud.progress.files; value.filesTotal = cloud.progress.fileTotal
        value.timestampsNotPreserved = cloud.progress.timestampsNotPreserved
        value.externalSynchronizationUnverified = cloud.progress.externalSynchronizationUnverified
        value.elapsed = cloud.elapsed; value.compact = cloud.compact ?? true
        value.requestedControl = cloud.requested?.rawValue; value.failure = cloud.failure
        if cloud.failure?.providerKey == "transfer_nas_reconnect" { value.errorKey = "transfer_nas_reconnect" }
        value.engine = "cloud"; value.waitingForReservedPaths = cloud.waitingForPaths
        value.blockingTransferIDs = cloud.blockingTransferIDs
        // Estimator generation only. A resumed worker must discard samples
        // from the previous run, even when this card was offscreen at Pause.
        value.activeSince = cloud.workerStartedAt.map(Date.init(timeIntervalSinceReferenceDate:))
        switch cloud.progress.phase {
        case .preparing: value.workPhase = .planning
        case .reading, .uploading: value.workPhase = .copying
        case .verifying: value.workPhase = .verifying
        case .publishing: value.workPhase = .publishing
        case .retaining: value.workPhase = .moving
        }
        if let work = cloud.progress.destinationWork {
            switch work.phase {
            case .writing: value.workPhase = .copying
            case .checkingPartial: value.workPhase = .checkingPartial
            case .verifying: value.workPhase = .verifying
            case .publishing: value.workPhase = .publishing
            }
            value.checkedBytes = work.checked
            value.checkingTotal = work.total
            value.checkingEntries = work.countsEntries
        }
        presentation = value
    }
    static func merge(local: [DurableTransferQueue.Job], cloud: [CloudTransferQueue.Job], uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [Self] {
        let values = local.map { Self(local: $0, uptime: uptime) } + cloud.map { Self(cloud: $0, uptime: uptime) }
        return values.enumerated().sorted {
            $0.element.created == $1.element.created ? $0.offset < $1.offset : $0.element.created < $1.element.created
        }.map(\.element)
    }
    struct Page { let jobs: [CommanderTransferCard]; let index: Int; let count: Int }
    static func page(_ jobs: [Self], index: Int) -> Page {
        let count = max(1, (jobs.count + 49) / 50), index = max(0, min(index, max(1, (jobs.count + 49) / 50) - 1))
        return Page(jobs: Array(jobs.reversed().dropFirst(index * 50).prefix(50)), index: index, count: count)
    }
}
#endif
